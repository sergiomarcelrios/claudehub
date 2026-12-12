import Foundation

/// Polls the Claude OAuth usage endpoint and exposes the model-specific and all-models weekly windows.
@MainActor
final class UsageService: ObservableObject {
    enum Status: Equatable { case loading, ok, signIn(String), error(String) }

    @Published private(set) var modelWindow: UsageWindow?
    @Published private(set) var weeklyWindow: UsageWindow?
    @Published private(set) var status: Status = .loading
    @Published private(set) var lastUpdated: Date?

    private var timer: Timer?
    private var inFlight = false
    nonisolated static let rawLog = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/hub/usage-last.json")

    /// Polls every 60 s; after a 429 waits longer (2, 4, 8… up to 15 min).
    private var nextAllowed = Date.distantPast
    private var backoff: TimeInterval = 60

    func loadDemo(model: UsageWindow?, weekly: UsageWindow?) {
        modelWindow = model; weeklyWindow = weekly; lastUpdated = Date(); status = .ok
    }

    func start() {
        loadCached()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Shows the last saved response right away, so a restart never starts blank.
    private func loadCached() {
        guard let data = try? Data(contentsOf: Self.rawLog),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let parsed = Self.parse(json)
        modelWindow = parsed.model
        weeklyWindow = parsed.weekly
        if parsed.model != nil || parsed.weekly != nil { status = .ok }
    }

    func refresh() {
        guard !inFlight, Date() >= nextAllowed else { return }
        inFlight = true
        Task.detached(priority: .utility) {
            let result = await Self.fetch()
            await MainActor.run {
                self.inFlight = false
                self.apply(result)
            }
        }
    }

    private enum FetchResult { case ok([String: Any]), signIn(String), error(String), rateLimited(TimeInterval?) }

    private func apply(_ r: FetchResult) {
        switch r {
        case .signIn(let why):
            status = .signIn(why)
        case .error(let why):
            // Keep the last good numbers; only flag the error if we have nothing.
            if modelWindow == nil && weeklyWindow == nil { status = .error(why) }
            NSLog("ClaudeHub usage error: \(why)")
        case .rateLimited(let retryAfter):
            backoff = min(max(backoff * 2, retryAfter ?? 0), 900)
            nextAllowed = Date().addingTimeInterval(backoff)
            NSLog("ClaudeHub usage: 429, next try in \(Int(backoff))s")
            if modelWindow == nil && weeklyWindow == nil { status = .error("Rate limited — retrying in \(Int(backoff / 60) + 1) min") }
        case .ok(let json):
            backoff = 60
            let parsed = Self.parse(json)
            modelWindow = parsed.model
            weeklyWindow = parsed.weekly
            lastUpdated = Date()
            status = .ok
        }
    }

    // MARK: Token

    /// Reads the OAuth token via /usr/bin/security. The Keychain item's ACL trusts `security`
    /// (Claude Code writes it that way), so this avoids a Keychain prompt on every rebuild.
    nonisolated static func readToken() -> (token: String, expiresAt: Date?)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-a", NSUserName(), "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        var exp: Date?
        if let ms = oauth["expiresAt"] as? Double { exp = Date(timeIntervalSince1970: ms / 1000) }
        return (token, exp)
    }

    private nonisolated static func fetch() async -> FetchResult {
        guard var cred = readToken() else { return .signIn("No Claude Code credentials in Keychain") }
        if let exp = cred.expiresAt, exp < Date() {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let again = readToken() else { return .signIn("No Claude Code credentials in Keychain") }
            cred = again
            if let exp2 = cred.expiresAt, exp2 < Date() { return .signIn("Token expired — open Claude Code to refresh") }
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(cred.token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("ClaudeHub/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return .signIn("Usage endpoint returned \(code)") }
            if code == 429 {
                let ra = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                return .rateLimited(ra)
            }
            guard code == 200 else { return .error("HTTP \(code)") }
            try? data.write(to: rawLog, options: .atomic)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .error("Unexpected response")
            }
            return .ok(json)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: Parsing (dynamic: the response shape has changed over time)

    nonisolated static func parse(_ json: [String: Any]) -> (model: UsageWindow?, weekly: UsageWindow?) {
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func date(_ v: Any?) -> Date? { (v as? String).flatMap(ISO8601.parse) }

        // Weekly, all models
        var weekly: UsageWindow?
        if let sd = json["seven_day"] as? [String: Any], let u = num(sd["utilization"]) {
            weekly = UsageWindow(key: "seven_day", label: "Weekly · all models", utilization: u, resetsAt: date(sd["resets_at"]))
        }
        let limits = json["limits"] as? [[String: Any]] ?? []
        if weekly == nil, let l = limits.first(where: { ($0["kind"] as? String) == "weekly_all" }), let p = num(l["percent"]) {
            weekly = UsageWindow(key: "weekly_all", label: "Weekly · all models", utilization: p, resetsAt: date(l["resets_at"]))
        }

        // Model-specific weekly window. Current API: limits[] kind=weekly_scoped with scope.model.display_name.
        var model: UsageWindow?
        let scoped: [(name: String, pct: Double, reset: Date?)] = limits.compactMap { l in
            guard (l["kind"] as? String) == "weekly_scoped",
                  let scope = l["scope"] as? [String: Any],
                  let m = scope["model"] as? [String: Any],
                  let name = (m["display_name"] as? String) ?? (m["id"] as? String),
                  let p = num(l["percent"]) else { return nil }
            return (name, p, date(l["resets_at"]))
        }
        if let s = scoped.first(where: { $0.name.lowercased().contains("fable") }) ?? scoped.first {
            model = UsageWindow(key: "weekly_scoped", label: s.name, utilization: s.pct, resetsAt: s.reset)
        }
        // Legacy keys: seven_day_<model>
        if model == nil {
            let preferred = ["seven_day_fable", "seven_day_opus", "seven_day_sonnet", "seven_day_haiku"]
            let skip: Set<String> = ["seven_day", "seven_day_oauth_apps", "seven_day_cowork", "seven_day_breakdown"]
            let others = json.keys.filter { $0.hasPrefix("seven_day_") && !skip.contains($0) && !preferred.contains($0) }.sorted()
            for key in preferred + others {
                if let w = json[key] as? [String: Any], let u = num(w["utilization"]) {
                    let name = key.replacingOccurrences(of: "seven_day_", with: "").capitalized
                    model = UsageWindow(key: key, label: name, utilization: u, resetsAt: date(w["resets_at"]))
                    break
                }
            }
        }
        return (model, weekly)
    }
}
