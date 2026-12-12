import Foundation

/// Today / this-week token, cost and session totals from ~/.claude/projects/**/*.jsonl.
@MainActor
final class LocalStatsService: ObservableObject {
    @Published private(set) var today = PeriodStats()
    @Published private(set) var week = PeriodStats()
    @Published private(set) var loaded = false

    private let worker = StatsWorker()
    private var timer: Timer?
    private var running = false

    func loadDemo(today: PeriodStats, week: PeriodStats) {
        self.today = today; self.week = week; loaded = true
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !running else { return }
        running = true
        let worker = self.worker
        Task.detached(priority: .utility) {
            let (t, w) = worker.compute()
            await MainActor.run {
                self.today = t
                self.week = w
                self.loaded = true
                self.running = false
            }
        }
    }
}

// MARK: - Pricing (USD per million tokens). Source: Anthropic model table, 2026-11.

struct Price { let input: Double; let output: Double; let cacheRead: Double }

enum Pricing {
    /// Longest matching prefix wins. Cache writes: 5-minute = 1.25× input, 1-hour = 2× input.
    static let table: [String: Price] = [
        "claude-fable-5-2":  Price(input: 8,    output: 40,  cacheRead: 0.20),
        "claude-mythos-5-2": Price(input: 8,    output: 40,  cacheRead: 0.20),
        "claude-fable-5-1":  Price(input: 10,   output: 50,  cacheRead: 1.00),
        "claude-mythos-5-1": Price(input: 10,   output: 50,  cacheRead: 1.00),
        "claude-fable-5":    Price(input: 10,   output: 50,  cacheRead: 1.00),
        "claude-opus-5-5":   Price(input: 4,    output: 20,  cacheRead: 0.20),
        "claude-opus-5":     Price(input: 5,    output: 25,  cacheRead: 0.50),
        "claude-opus-4":     Price(input: 5,    output: 25,  cacheRead: 0.50),
        "claude-sonnet-5-5": Price(input: 2,    output: 10,  cacheRead: 0.10),
        "claude-sonnet-5":   Price(input: 2,    output: 10,  cacheRead: 0.20),
        "claude-sonnet-4":   Price(input: 3,    output: 15,  cacheRead: 0.30),
        "claude-haiku-5-5":  Price(input: 0.10, output: 0.50, cacheRead: 0.01),
        "claude-haiku-4":    Price(input: 1,    output: 5,   cacheRead: 0.10),
    ]
    static let fallback = table["claude-sonnet-5-5"]!

    static func price(for model: String) -> (Price, known: Bool) {
        var best: (String, Price)?
        for (k, v) in table where model.hasPrefix(k) {
            if best == nil || k.count > best!.0.count { best = (k, v) }
        }
        if let best { return (best.1, true) }
        return (fallback, false)
    }
}

// MARK: - Worker (background, caches per file)

struct UsageEntry {
    var ts: Date
    var sessionId: String
    var model: String
    var input = 0, output = 0, cacheWrite5m = 0, cacheWrite1h = 0, cacheRead = 0

    var totalTokens: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }

    func cost() -> (Double, known: Bool) {
        let (p, known) = Pricing.price(for: model)
        let c = Double(input) * p.input + Double(output) * p.output
            + Double(cacheWrite5m) * p.input * 1.25 + Double(cacheWrite1h) * p.input * 2
            + Double(cacheRead) * p.cacheRead
        return (c / 1_000_000, known)
    }
}

final class StatsWorker: @unchecked Sendable {
    private struct FileCache { var offset: UInt64; var mtime: Date; var entries: [String: UsageEntry] }
    private var cache: [String: FileCache] = [:]
    private let lock = NSLock()

    private static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    private static let needle = Data("\"type\":\"assistant\"".utf8)
    private static let usageNeedle = Data("\"usage\"".utf8)

    func compute(now: Date = Date()) -> (PeriodStats, PeriodStats) {
        lock.lock(); defer { lock.unlock() }
        var cal = Calendar.current
        cal.firstWeekday = 2   // Monday
        let dayStart = cal.startOfDay(for: now)
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? dayStart

        let fm = FileManager.default
        var seen = Set<String>()
        if let en = fm.enumerator(at: Self.root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) {
            for case let url as URL in en where url.pathExtension == "jsonl" {
                guard let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = rv.contentModificationDate, mtime >= weekStart else { continue }
                let path = url.path
                seen.insert(path)
                let size = UInt64(rv.fileSize ?? 0)
                var fc = cache[path] ?? FileCache(offset: 0, mtime: .distantPast, entries: [:])
                if fc.mtime == mtime && fc.offset == size { continue }
                if size < fc.offset { fc = FileCache(offset: 0, mtime: .distantPast, entries: [:]) }
                fc.offset = parse(path: path, from: fc.offset, into: &fc.entries)
                fc.mtime = mtime
                cache[path] = fc
            }
        }
        cache = cache.filter { seen.contains($0.key) }

        // Dedupe across files by message.id + requestId.
        var all: [String: UsageEntry] = [:]
        for fc in cache.values { all.merge(fc.entries) { a, _ in a } }

        var t = PeriodStats(), w = PeriodStats()
        var tSessions = Set<String>(), wSessions = Set<String>()
        for e in all.values where e.ts >= weekStart {
            let (c, known) = e.cost()
            w.tokens += e.totalTokens; w.cost += c; wSessions.insert(e.sessionId)
            if !known { w.hasUnknownModel = true }
            if e.ts >= dayStart {
                t.tokens += e.totalTokens; t.cost += c; tSessions.insert(e.sessionId)
                if !known { t.hasUnknownModel = true }
            }
        }
        t.sessions = tSessions.count
        w.sessions = wSessions.count
        return (t, w)
    }

    /// Parses complete lines from `offset`; returns the new offset (just past the last newline).
    private func parse(path: String, from offset: UInt64, into entries: inout [String: UsageEntry]) -> UInt64 {
        guard let fh = FileHandle(forReadingAtPath: path) else { return offset }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return offset }
        guard let lastNL = data.lastIndex(of: 10) else { return offset }
        let complete = data[data.startIndex...lastNL]

        var lineStart = complete.startIndex
        while lineStart < complete.endIndex {
            let nl = complete[lineStart...].firstIndex(of: 10) ?? complete.endIndex
            let line = complete[lineStart..<nl]
            lineStart = nl + 1
            guard line.count > 50,
                  line.range(of: Self.needle) != nil,
                  line.range(of: Self.usageNeedle) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else { continue }
            let model = msg["model"] as? String ?? ""
            if model == "<synthetic>" { continue }
            let key = (msg["id"] as? String ?? UUID().uuidString) + "|" + (obj["requestId"] as? String ?? "")
            guard let tsStr = obj["timestamp"] as? String, let ts = ISO8601.parse(tsStr) else { continue }
            func i(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
            var e = UsageEntry(ts: ts, sessionId: obj["sessionId"] as? String ?? "", model: model)
            e.input = i(usage["input_tokens"])
            e.output = i(usage["output_tokens"])
            e.cacheRead = i(usage["cache_read_input_tokens"])
            let cw = i(usage["cache_creation_input_tokens"])
            if let cc = usage["cache_creation"] as? [String: Any] {
                e.cacheWrite1h = i(cc["ephemeral_1h_input_tokens"])
                e.cacheWrite5m = max(0, cw - e.cacheWrite1h)
            } else {
                e.cacheWrite5m = cw
            }
            entries[key] = e   // later lines of the same message carry the final usage
        }
        return offset + UInt64(complete.count)
    }
}
