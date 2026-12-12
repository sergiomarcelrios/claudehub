import AppKit
import SwiftUI
import Combine

/// Menu bar icon + text, popover toggling, and the right-click menu.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: HubModel
    private let openSettings: () -> Void
    private var bag = Set<AnyCancellable>()

    init(model: HubModel, openSettings: @escaping () -> Void) {
        self.model = model
        self.openSettings = openSettings
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: PopoverView(model: model, close: { [weak self] in self?.closePopover() },
                                                              openSettings: openSettings))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host

        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeft
        }
        model.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.updateButton() }
            .store(in: &bag)
        updateButton()
    }

    static func appearance(for theme: ThemeChoice) -> NSAppearance? {
        switch theme {
        case .auto: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }

    // MARK: Button

    func updateButton() {
        guard let button = item.button else { return }
        let needs = model.needsCount
        let active = model.activeCount
        let tint: NSColor? = needs > 0 ? BarColors.red : (active > 0 ? BarColors.amber : nil)
        button.image = Self.burstImage(tint: tint, badge: needs)

        let title = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        var pct: Double?
        switch model.settings.menuBarMetric {
        case .model: pct = model.usage.modelWindow?.utilization
        case .weekly: pct = model.usage.weeklyWindow?.utilization
        case .iconOnly: pct = nil
        }
        if model.settings.menuBarMetric != .iconOnly {
            let text = pct.map { " \(Int($0.rounded()))%" } ?? " –"
            title.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        if active > 0 {
            title.append(NSAttributedString(string: (title.length == 0 ? " " : "") + "·\(active)",
                                            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                                                         .foregroundColor: BarColors.amber,
                                                         .baselineOffset: 0.5]))
        }
        button.attributedTitle = title
        button.toolTip = "ClaudeHub"
    }

    /// 8-point burst; template (follows menu bar) when untinted. Optional red count badge.
    static func burstImage(tint: NSColor?, badge: Int) -> NSImage {
        let size = NSSize(width: badge > 0 ? 25 : 16, height: 16)
        let img = NSImage(size: size, flipped: false) { _ in
            let c = NSPoint(x: 8, y: 8)
            let path = NSBezierPath()
            for i in 0..<4 {
                let a = CGFloat(i) * .pi / 4
                let r: CGFloat = 6.6
                path.move(to: NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r))
                path.line(to: NSPoint(x: c.x - cos(a) * r, y: c.y - sin(a) * r))
            }
            path.lineWidth = 2
            path.lineCapStyle = .round
            (tint ?? .black).setStroke()
            path.stroke()
            if badge > 0 {
                let rect = NSRect(x: 14.5, y: 6, width: 10.5, height: 10.5)
                BarColors.red.setFill()
                NSBezierPath(ovalIn: rect).fill()
                let s = badge > 9 ? "9+" : "\(badge)"
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: badge > 9 ? 6 : 7.5, weight: .bold),
                                                            .foregroundColor: NSColor.white]
                let ts = (s as NSString).size(withAttributes: attrs)
                (s as NSString).draw(at: NSPoint(x: rect.midX - ts.width / 2, y: rect.midY - ts.height / 2), withAttributes: attrs)
            }
            return true
        }
        img.isTemplate = (tint == nil && badge == 0)
        return img
    }

    // MARK: Clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard let button = item.button else { return }
        popover.appearance = Self.appearance(for: model.settings.theme)
        model.popoverOpened()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    func closePopover() { popover.performClose(nil) }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClaudeHub", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func refresh() { model.popoverOpened() }
    @objc private func settings() { openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
