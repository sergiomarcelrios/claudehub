import Foundation
import AppKit

/// Brings the right window forward for a row.
@MainActor
enum Jumper {
    static func jump(to row: HubRow) {
        if let s = row.session { jumpToTerminal(tty: s.tty) }
        else if let t = row.thread { openDesktop(t) }
    }

    /// Selects the Terminal.app tab whose tty matches; falls back to just activating Terminal.
    static func jumpToTerminal(tty: String) {
        let safe = tty.replacingOccurrences(of: "\"", with: "")
        let source = """
        tell application "Terminal"
          repeat with w in windows
            repeat with t in tabs of w
              if tty of t is "\(safe)" then
                set wid to id of w
                set selected tab of w to t
                activate
                set index of window id wid to 1
                set frontmost of window id wid to true
                return "ok"
              end if
            end repeat
          end repeat
          activate
          return "none"
        end tell
        """
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err {
            NSLog("ClaudeHub jump error: \(err)")
            activate(bundleID: "com.apple.Terminal")
        } else if result?.stringValue != "ok" {
            NSLog("ClaudeHub jump: no Terminal tab with tty \(tty)")
        }
    }

    /// Opens the exact Desktop thread. Order: chat UUID deep link → pinned link → Accessibility sidebar press → just activate.
    static func openDesktop(_ t: DesktopThread) {
        let id = t.chatID ?? ChatID.extract(t.url) ?? (t.title.isEmpty ? nil : DesktopHistory.chatID(forTitle: t.title))
        if let id {
            openChat(id, title: t.title)
            return
        }
        if let s = t.url, !s.isEmpty, let u = URL(string: s) {
            NSWorkspace.shared.open(u)
            return
        }
        activateAndPress(title: t.title)
    }

    /// `claude://claude.ai/chat/<uuid>` (handled by Desktop's open-url route); if macOS can't open it,
    /// hand the https link to the Claude app; if that fails too, use the sidebar.
    static func openChat(_ id: String, title: String) {
        NSWorkspace.shared.open(ChatID.deepLink(id), configuration: NSWorkspace.OpenConfiguration()) { _, err in
            guard let err else { return }
            NSLog("ClaudeHub: claude:// open failed (\(err)); trying https with Claude app")
            Task { @MainActor in
                guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DesktopService.bundleID) else {
                    activateAndPress(title: title); return
                }
                NSWorkspace.shared.open([ChatID.webLink(id)], withApplicationAt: app,
                                        configuration: NSWorkspace.OpenConfiguration()) { _, err in
                    if err != nil { Task { @MainActor in activateAndPress(title: title) } }
                }
            }
        }
    }

    /// Brings Claude forward, then presses the sidebar item named `title` (needs Accessibility).
    static func activateAndPress(title: String) {
        activate(bundleID: DesktopService.bundleID)
        if NSRunningApplication.runningApplications(withBundleIdentifier: DesktopService.bundleID).isEmpty,
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DesktopService.bundleID) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        guard !title.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !DesktopAX.pressSidebarItem(title: title) {
                NSLog("ClaudeHub: no sidebar item pressed for \"\(title)\" (AX trusted: \(DesktopAX.trusted))")
            }
        }
    }

    /// Debug aid (`--probe-claude <file> [db|title]`): opens a row and records Claude's web view URL before/after.
    static func probe(to path: String, open id: String?) {
        var out = "axTrusted=\(DesktopAX.trusted)\nbefore=\(DesktopAX.currentURL() ?? "nil")\n"
        out += "historyTitles=\(DesktopHistory.titleMap().count)\n"
        guard let id else {
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
            NSApp.terminate(nil); return
        }
        // "db" = newest notification row from the DB; anything else = a thread title (resolved via history).
        var t = DesktopThread(id: "probe", title: id, subtitle: "", state: .done, date: Date(), url: nil, pinned: false)
        if id == "db", case .success(let rows) = DesktopService.readDB(), let first = rows.first?.1 { t = first }
        out += "row title=\(t.title) chatID=\(t.chatID ?? "nil") historyID=\(DesktopHistory.chatID(forTitle: t.title) ?? "nil")\n"
        openDesktop(t)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            out += "after=\(DesktopAX.currentURL() ?? "nil")\n"
            try? out.write(toFile: path, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    private static func activate(bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
    }
}
