import AppKit
import SwiftUI
import Combine
import ServiceManagement

@main
struct ClaudeHubMain {
    static func main() {
        if CommandLine.arguments.contains("--demo") {
            AppSettings.demo = true
            UserDefaults.standard.removePersistentDomain(forName: "claudehub-demo")
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// Shared state for the popover: merges sessions + desktop threads into sections.
@MainActor
final class HubModel: ObservableObject {
    let settings = AppSettings.shared
    let sessions = SessionStore()
    let usage = UsageService()
    let stats = LocalStatsService()
    let desktop = DesktopService()

    @Published var now = Date()
    private var bag = Set<AnyCancellable>()
    private var clock: Timer?

    init() {
        // Re-publish child changes so one @ObservedObject drives the whole popover.
        for pub in [sessions.objectWillChange.eraseToAnyPublisher(),
                    usage.objectWillChange.eraseToAnyPublisher(),
                    stats.objectWillChange.eraseToAnyPublisher(),
                    desktop.objectWillChange.eraseToAnyPublisher(),
                    settings.objectWillChange.eraseToAnyPublisher()] {
            pub.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        }
    }

    func start() {
        sessions.onTransition = { [weak self] s, _ in
            guard let self else { return }
            Notifier.shared.sessionChanged(s, settings: self.settings)
        }
        desktop.onNewRecord = { [weak self] t in
            guard let self else { return }
            Notifier.shared.desktopRecord(t, settings: self.settings)
        }
        sessions.start()
        usage.start()
        stats.start()
        desktop.start()
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    func popoverOpened() {
        now = Date()
        sessions.reload()
        usage.refresh()
        stats.refresh()
        desktop.refresh()
    }

    // MARK: Rows

    private var sessionRows: [HubRow] {
        sessions.sessions.map { s in
            let msg = s.message.isEmpty ? "" : " · " + s.message
            let folder = s.displayName == s.project ? "" : s.project + " · "
            return HubRow(id: "s-" + s.session_id, source: .terminal, title: s.displayName,
                          subtitle: folder + s.state.label + msg, state: s.state, date: s.updatedDate,
                          hideKey: s.session_id, session: s, thread: nil)
        }
    }

    private var desktopRows: [HubRow] {
        let auto = desktop.autoThreads.map { t in
            HubRow(id: t.id, source: .desktop, title: t.title,
                   subtitle: t.state.label + (t.subtitle.isEmpty ? "" : " · " + t.subtitle),
                   state: t.state, date: t.date, hideKey: "desk:" + t.title, session: nil, thread: t)
        }
        let pinned = settings.pinned.map { p in
            let t = DesktopThread(id: "pin-" + p.id, title: p.name, subtitle: p.url.isEmpty ? "Pinned" : p.url,
                                  state: .idle, date: p.added, url: p.url, pinned: true, chatID: p.chatID)
            return HubRow(id: t.id, source: .desktop, title: p.name, subtitle: "Pinned" + (p.url.isEmpty ? "" : " · " + p.url),
                          state: .idle, date: p.added, hideKey: "pin:" + p.id, session: nil, thread: t)
        }
        // Recent history rows, minus threads already shown from notifications or pins.
        let known = Set((desktop.autoThreads.map(\.chatID) + settings.pinned.map(\.chatID)).compactMap { $0 })
        let knownTitles = Set(desktop.autoThreads.map(\.title) + settings.pinned.map(\.name))
        let recent = desktop.recentThreads
            .filter { !known.contains($0.chatID ?? "") && !knownTitles.contains($0.title) }
            .map { t in
                HubRow(id: t.id, source: .desktop, title: t.title, subtitle: t.subtitle, state: .idle, date: t.date,
                       hideKey: "desk:" + t.title, session: nil, thread: t)
            }
        return auto + recent + pinned
    }

    private func visible(_ r: HubRow) -> Bool { settings.showHidden || !settings.isHidden(r.hideKey) }

    var needsYou: [HubRow] {
        (sessionRows + desktopRows).filter { $0.state == .needs_input && !settings.isHidden($0.hideKey) }
            .sorted { $0.date > $1.date }
    }

    var terminal: [HubRow] {
        sessionRows.filter { $0.state != .needs_input && visible($0) }
    }

    var terminalHiddenCount: Int {
        sessionRows.filter { settings.isHidden($0.hideKey) }.count
    }

    var desktopSection: [HubRow] {
        desktopRows.filter { $0.state != .needs_input && visible($0) }
    }

    var activeCount: Int { sessions.sessions.filter { $0.state == .working }.count }
    var needsCount: Int { needsYou.count }

    func hide(_ r: HubRow) {
        if r.thread?.pinned == true, let id = r.thread?.id.replacingOccurrences(of: "pin-", with: "") {
            settings.pinned.removeAll { $0.id == id }
            return
        }
        if settings.hidden.contains(r.hideKey) { settings.hidden.remove(r.hideKey) }
        else { settings.hidden.insert(r.hideKey) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = HubModel()
    var statusController: StatusItemController!
    var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(model: model, dir: args[i + 1])
            return
        }
        if let i = args.firstIndex(of: "--probe-claude"), i + 1 < args.count {
            Jumper.probe(to: args[i + 1], open: i + 2 < args.count ? args[i + 2] : nil)
            return
        }
        if let i = args.firstIndex(of: "--dump-desktop"), i + 1 < args.count {
            DesktopService.dumpRecords(to: args[i + 1])
            NSApp.terminate(nil)
            return
        }
        Notifier.shared.setup()
        Notifier.shared.onClick = { [weak self] kind, info in
            guard let self else { return }
            if kind == "session", let tty = info["tty"] as? String, !tty.isEmpty {
                Jumper.jumpToTerminal(tty: tty)
            } else if kind == "desktop" {
                let id = (info["chat_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                Jumper.openDesktop(DesktopThread(id: "notif", title: info["title"] as? String ?? "", subtitle: "",
                                                 state: .done, date: Date(), url: info["url"] as? String,
                                                 pinned: false, chatID: id))
            } else {
                self.statusController.showPopover()
            }
        }
        if AppSettings.demo { model.loadDemo() } else { model.start() }
        statusController = StatusItemController(model: model, openSettings: { [weak self] in self?.showSettings() })
        registerLoginItemOnce()
    }

    private func registerLoginItemOnce() {
        let key = "didRegisterLoginItem"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            NSLog("ClaudeHub login item registration failed: \(error)")
        }
    }

    func showSettings() {
        statusController.closePopover()
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(model: model))
            let w = NSWindow(contentViewController: host)
            w.title = "ClaudeHub Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        settingsWindow?.appearance = StatusItemController.appearance(for: model.settings.theme)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
