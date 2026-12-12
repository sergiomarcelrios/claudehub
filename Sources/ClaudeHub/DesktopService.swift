import Foundation
import SQLite3
import AppKit

/// Claude Desktop threads: (1) recent notifications from the macOS notification DB, (2) user-pinned threads.
@MainActor
final class DesktopService: ObservableObject {
    @Published private(set) var autoThreads: [DesktopThread] = []
    /// Threads Desktop visited recently (its own history), so threads that never notified still show up.
    @Published private(set) var recentThreads: [DesktopThread] = []
    /// When each recent chat was first seen at the top of Desktop's history (≈ when it was opened).
    private var openedAt: [String: Date] = [:]
    @Published private(set) var dbReadable = true
    @Published private(set) var dbError: String?

    /// New notification records seen after the first load (for optional mirroring).
    var onNewRecord: ((DesktopThread) -> Void)?

    nonisolated static let bundleID = "com.anthropic.claudefordesktop"
    nonisolated static let dbPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db").path

    private var timer: Timer?
    private var maxSeenID: Int64 = -1

    func loadDemo(auto: [DesktopThread], recent: [DesktopThread]) {
        autoThreads = auto; recentThreads = recent; dbReadable = true; dbError = nil
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        Task.detached(priority: .utility) {
            let result = Self.readDB()
            let recent = DesktopHistory.recent(limit: 6)
            await MainActor.run {
                self.apply(result)
                self.applyRecent(recent)
            }
        }
    }

    private func apply(_ result: Result<[(Int64, DesktopThread)], DBError>) {
        switch result {
        case .failure(let e):
            dbReadable = !e.isPermission
            dbError = e.message
            autoThreads = []
        case .success(let rows):
            dbReadable = true
            dbError = nil
            if maxSeenID >= 0 {
                for (id, t) in rows where id > maxSeenID { onNewRecord?(t) }
            }
            maxSeenID = max(maxSeenID, rows.map(\.0).max() ?? 0)
            // One row per title (thread), newest first.
            var byTitle: [String: DesktopThread] = [:]
            for (_, t) in rows where (byTitle[t.title]?.date ?? .distantPast) < t.date {
                var t = t
                if t.chatID == nil { t.chatID = byTitle[t.title]?.chatID }
                byTitle[t.title] = t
            }
            let threads = byTitle.values.sorted { $0.date > $1.date }
            if threads != autoThreads { autoThreads = threads }
        }
    }

    private func applyRecent(_ recent: (entries: [(id: String, title: String)], written: Date)) {
        if let top = recent.entries.first, openedAt[top.id] == nil || recentThreads.first?.chatID != top.id {
            openedAt[top.id] = recent.written
        }
        let threads = recent.entries.enumerated().map { i, e in
            DesktopThread(id: "recent-" + e.id,
                          title: e.title.isEmpty ? "Current Desktop chat" : e.title,
                          subtitle: i == 0 ? "Last opened in Claude" : "Recent",
                          state: .idle, date: openedAt[e.id] ?? .distantPast, url: nil, pinned: false, chatID: e.id)
        }
        if threads != recentThreads { recentThreads = threads }
    }

    struct DBError: Error {
        var message: String
        var isPermission: Bool
    }

    nonisolated static func readDB() -> Result<[(Int64, DesktopThread)], DBError> {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        if rc != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(db))
            return .failure(DBError(message: msg, isPermission: isPermissionError(rc, msg)))
        }
        let sql = """
            SELECT r.rec_id, r.data, r.delivered_date FROM record r
            JOIN app a ON a.app_id = r.app_id
            WHERE a.identifier = ? AND r.delivered_date > ?
            ORDER BY r.delivered_date DESC LIMIT 200
            """
        var stmt: OpaquePointer?
        let prc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        if prc != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(db))
            return .failure(DBError(message: msg, isPermission: isPermissionError(prc, msg)))
        }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, Date().timeIntervalSinceReferenceDate - 86400)

        var rows: [(Int64, DesktopThread)] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            if step != SQLITE_ROW {
                let msg = String(cString: sqlite3_errmsg(db))
                return .failure(DBError(message: msg, isPermission: isPermissionError(step, msg)))
            }
            let recID = sqlite3_column_int64(stmt, 0)
            let delivered = sqlite3_column_double(stmt, 2)
            guard let blob = sqlite3_column_blob(stmt, 1) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            let req = plist["req"] as? [String: Any] ?? [:]
            let title = (req["titl"] as? String) ?? "Claude"
            let body = (req["body"] as? String) ?? (req["subt"] as? String) ?? ""
            var date = Date(timeIntervalSinceReferenceDate: delivered)
            if let d = plist["date"] as? Double { date = Date(timeIntervalSinceReferenceDate: d) }
            // Desktop's notification id is "hub-awaiting-<conversation uuid>"; userInfo carries no id.
            let chatID = ChatID.extract(req["iden"] as? String)
            let needs = body.range(of: "approv|permission|input|waiting", options: [.regularExpression, .caseInsensitive]) != nil
            rows.append((recID, DesktopThread(id: "desk-\(recID)", title: title, subtitle: body,
                                              state: needs ? .needs_input : .done, date: date, url: nil, pinned: false,
                                              chatID: chatID)))
        }
        return .success(rows)
    }

    /// Debug aid (`--dump-desktop <file>`): writes the full decoded plist of recent Claude notification records.
    nonisolated static func dumpRecords(to path: String) {
        var out = ""
        var db: OpaquePointer?
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
            var stmt: OpaquePointer?
            let sql = "SELECT r.rec_id, r.data, r.delivered_date, r.presented, r.style FROM record r JOIN app a ON a.app_id = r.app_id WHERE a.identifier = '\(bundleID)' ORDER BY r.delivered_date DESC LIMIT 15"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let blob = sqlite3_column_blob(stmt, 1) else { continue }
                    let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
                    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    out += "rec \(sqlite3_column_int64(stmt, 0)) delivered=\(sqlite3_column_double(stmt, 2)) now=\(Date().timeIntervalSinceReferenceDate): \(String(describing: plist))\n"
                    if let usda = ((plist as? [String: Any])?["req"] as? [String: Any])?["usda"] as? Data {
                        out += "usda: \(String(describing: try? PropertyListSerialization.propertyList(from: usda, format: nil)))\n"
                    }
                    out += "---\n"
                }
            } else { out += "prepare failed: \(String(cString: sqlite3_errmsg(db)))\n" }
            sqlite3_finalize(stmt)
        } else { out += "open failed: \(String(cString: sqlite3_errmsg(db)))\n" }
        sqlite3_close(db)
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }

    nonisolated private static func isPermissionError(_ rc: Int32, _ msg: String) -> Bool {
        rc == SQLITE_AUTH || rc == SQLITE_CANTOPEN || rc == SQLITE_PERM
            || msg.localizedCaseInsensitiveContains("authorization") || msg.localizedCaseInsensitiveContains("unable to open")
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
