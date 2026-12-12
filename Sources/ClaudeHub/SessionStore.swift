import Foundation
import Darwin

/// Watches ~/.claude/hub/sessions/*.json (written by the hook) and publishes sessions.
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [Session] = []

    /// Called on a state transition (after the first load): (session, previous state or nil).
    var onTransition: ((Session, SessionState?) -> Void)?

    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/hub/sessions", isDirectory: true)

    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var lastStates: [String: SessionState] = [:]
    private var loadedOnce = false
    private var pending = false

    func loadDemo(_ list: [Session]) { sessions = list.sorted { $0.updatedDate > $1.updatedDate } }

    func start() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        reload()
        let fd = open(Self.dir.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
            src.setEventHandler { [weak self] in self?.scheduleReload() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        // Safety net: catches in-place edits the directory watcher misses, prunes dead pids.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.reload() }
    }

    private func scheduleReload() {
        guard !pending else { return }
        pending = true
        // Small delay so the hook's tmp→mv finishes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.pending = false
            self?.reload()
        }
    }

    func reload() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)) ?? []
        var result: [Session] = []
        let decoder = JSONDecoder()
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  var s = try? decoder.decode(Session.self, from: data) else { continue }
            if s.state == .needs_input && s.reason == "idle_prompt" { s.state = .done }
            if s.pid > 0 && !Self.isAlive(s.pid) {
                try? fm.removeItem(at: url)
                continue
            }
            result.append(s)
        }
        result.sort { $0.updatedDate > $1.updatedDate }

        var newStates: [String: SessionState] = [:]
        for s in result {
            newStates[s.session_id] = s.state
            let prev = lastStates[s.session_id]
            if loadedOnce && prev != s.state {
                onTransition?(s, prev)
            }
        }
        lastStates = newStates
        loadedOnce = true
        if result != sessions { sessions = result }
    }

    static func isAlive(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM   // exists but not ours
    }
}
