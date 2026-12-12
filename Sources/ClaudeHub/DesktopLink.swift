import Foundation
import AppKit
import ApplicationServices

/// Finds claude.ai chat UUIDs for Desktop threads and opens them.
enum ChatID {
    private static let regex = try! NSRegularExpression(
        pattern: "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", options: [.caseInsensitive])

    /// First UUID in the text (e.g. "hub-awaiting-<uuid>" or "https://claude.ai/chat/<uuid>").
    static func extract(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return nil }
        return text[r].lowercased()
    }

    static func deepLink(_ id: String) -> URL { URL(string: "claude://claude.ai/chat/\(id)")! }
    static func webLink(_ id: String) -> URL { URL(string: "https://claude.ai/chat/\(id)")! }
}

/// Title → chat UUID, read from Claude Desktop's own "recently visited" list
/// (Session Storage key `…-cmdk-navigation-history`, entries `{href: "/chat/<uuid>", title}`).
enum DesktopHistory {
    nonisolated static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/Session Storage")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: (stamp: Date, map: [String: String]) = (.distantPast, [:])

    static func key(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Chat UUID for a thread title, if Desktop has visited it recently.
    static func chatID(forTitle title: String) -> String? {
        titleMap()[key(title)]
    }

    static func titleMap() -> [String: String] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["log", "ldb"].contains($0.pathExtension) }
        let stamp = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
        lock.lock(); defer { lock.unlock() }
        if stamp <= cache.stamp { return cache.map }
        // Oldest file first so newer snapshots overwrite older ones.
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        var map: [String: String] = [:]
        for f in sorted {
            guard let data = try? Data(contentsOf: f) else { continue }
            for (title, id) in parse(data) where !title.isEmpty { map[key(title)] = id }
        }
        cache = (stamp, map)
        return map
    }

    /// Desktop's latest "recently visited" chats, newest first, plus when that list was written.
    /// Entries without a title are dropped except the first: Desktop fills a title in only after you leave the chat.
    static func recent(limit: Int) -> (entries: [(id: String, title: String)], written: Date) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["log", "ldb"].contains($0.pathExtension) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (f, written) in files {
            guard let data = try? Data(contentsOf: f), let snap = snapshots(data).last else { continue }
            var out: [(id: String, title: String)] = []
            for (i, e) in snap.enumerated() where e.title.isEmpty == false || i == 0 {
                if !out.contains(where: { $0.id == e.id }) { out.append(e) }
                if out.count == limit { break }
            }
            return (out, written)
        }
        return ([], .distantPast)
    }

    /// Each history snapshot in file order; entries newest first, chats only.
    static func snapshots(_ data: Data) -> [[(id: String, title: String)]] {
        let text = String(decoding: data.filter { $0 != 0 }, as: UTF8.self)
        guard let re = try? NSRegularExpression(pattern: "cmdk-navigation-history:[0-9a-f:-]+[^\\[]{0,8}(\\[\\{.*?\\}\\])",
                                                options: [.dotMatchesLineSeparators]) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: text),
                  let arr = try? JSONSerialization.jsonObject(with: Data(text[r].utf8)) as? [[String: Any]] else { return nil }
            return arr.compactMap { e in
                guard let href = e["href"] as? String, href.hasPrefix("/chat/"), let id = ChatID.extract(href) else { return nil }
                return (id, (e["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// Values are stored UTF-16LE; dropping NUL bytes leaves the ASCII JSON readable.
    static func parse(_ data: Data) -> [(String, String)] {
        // Oldest entry first so the most recent one wins on duplicate titles.
        snapshots(data).flatMap { $0.reversed().map { ($0.title, $0.id) } }
    }
}

/// Last-resort path: press the sidebar item whose title matches, via the Accessibility API.
@MainActor
enum DesktopAX {
    static let bundleID = DesktopService.bundleID

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show the Accessibility prompt for ClaudeHub (once per launch).
    private static var prompted = false
    static func requestTrust() {
        guard !prompted else { return }
        prompted = true
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func appElement() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        // Electron only builds its web accessibility tree when asked.
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return el
    }

    /// Presses the first element whose title/description/value equals `title`. Returns true if pressed.
    static func pressSidebarItem(title: String) -> Bool {
        guard trusted else { requestTrust(); return false }
        guard let root = appElement() else { return false }
        let target = DesktopHistory.key(title)
        guard !target.isEmpty, let hit = find(in: root, depth: 0, budget: Budget(), match: { el in
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                .contains { (string(el, $0 as String)).map(DesktopHistory.key) == target }
        }) else { return false }
        var el: AXUIElement? = hit
        // Static text isn't pressable; climb to the nearest link/button/row.
        for _ in 0..<6 {
            guard let cur = el else { break }
            if actions(cur).contains(kAXPressAction as String),
               AXUIElementPerformAction(cur, kAXPressAction as CFString) == .success { return true }
            el = parent(cur)
        }
        return false
    }

    /// URL of Claude's main web view (AXWebArea's AXURL), for verification.
    static func currentURL() -> String? {
        guard trusted, let root = appElement() else { return nil }
        guard let web = find(in: root, depth: 0, budget: Budget(), match: { string($0, kAXRoleAttribute as String) == "AXWebArea" && url($0) != nil })
        else { return nil }
        return url(web)
    }

    // MARK: AX helpers

    final class Budget { var left = 20000 }

    private static func find(in el: AXUIElement, depth: Int, budget: Budget, match: (AXUIElement) -> Bool) -> AXUIElement? {
        budget.left -= 1
        if budget.left < 0 || depth > 60 { return nil }
        if match(el) { return el }
        for child in children(el) {
            if let hit = find(in: child, depth: depth + 1, budget: budget, match: match) { return hit }
        }
        return nil
    }

    private static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private static func string(_ el: AXUIElement, _ name: String) -> String? { attr(el, name) as? String }

    private static func url(_ el: AXUIElement) -> String? {
        if let u = attr(el, kAXURLAttribute as String) as? URL { return u.absoluteString }
        return attr(el, kAXURLAttribute as String) as? String
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    }

    private static func parent(_ el: AXUIElement) -> AXUIElement? {
        guard let v = attr(el, kAXParentAttribute as String), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(el, &names) == .success ? (names as? [String] ?? []) : []
    }
}
