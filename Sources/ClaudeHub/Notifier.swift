import Foundation
import AppKit
import UserNotifications

/// Posts banners for session transitions; clicking a banner jumps to the session.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let center = UNUserNotificationCenter.current()
    private var lastNotified: [String: SessionState] = [:]
    private(set) var authorized = false

    /// Resolves a notification click to a row action; set by AppDelegate.
    var onClick: ((_ kind: String, _ payload: [AnyHashable: Any]) -> Void)?

    func setup() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, err in
            if let err { NSLog("ClaudeHub notification auth error: \(err)") }
            Task { @MainActor in self.authorized = ok }
        }
    }

    func sessionChanged(_ s: Session, settings: AppSettings) {
        guard s.state == .needs_input || s.state == .done else {
            lastNotified[s.session_id] = s.state
            return
        }
        // Debounce: one banner per session per state change.
        if lastNotified[s.session_id] == s.state { return }
        lastNotified[s.session_id] = s.state
        if settings.isHidden(s.session_id) || settings.isHidden("cwd:" + s.cwd) { return }

        let title: String
        if s.state == .needs_input {
            guard settings.notifyNeedsInput else { return }
            switch s.reason {
            case "elicitation_dialog": title = "Question — \(s.displayName)"
            default: title = "Needs approval — \(s.displayName)"
            }
        } else {
            guard settings.notifyDone else { return }
            title = "Finished — \(s.displayName)"
        }
        post(id: "session-\(s.session_id)", title: title, body: s.message,
             info: ["kind": "session", "tty": s.tty, "session_id": s.session_id],
             sound: settings.sound == .none ? nil : (s.state == .done ? "Glass" : settings.sound.rawValue))
    }

    func desktopRecord(_ t: DesktopThread, settings: AppSettings) {
        guard settings.mirrorDesktop, !settings.isHidden("desk:" + t.title) else { return }
        post(id: "desk-\(t.id)", title: "Claude Desktop — \(t.title)", body: t.subtitle,
             info: ["kind": "desktop", "url": t.url ?? "", "title": t.title, "chat_id": t.chatID ?? ""], sound: nil)
    }

    private func post(id: String, title: String, body: String, info: [String: String], sound: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = info
        // Sound is played by us: UNNotificationSound(named:) can't reach /System/Library/Sounds.
        let req = UNNotificationRequest(identifier: id + "-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        center.add(req) { err in
            if let err { NSLog("ClaudeHub notify error: \(err)") } else { NSLog("ClaudeHub posted: \(title)") }
        }
        if let sound { NSSound(named: NSSound.Name(sound))?.play() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String ?? ""
        let sendable = info.reduce(into: [String: String]()) { if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v } }
        Task { @MainActor in self.onClick?(kind, sendable) }
        completionHandler()
    }
}
