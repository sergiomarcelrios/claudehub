import AppKit
import SwiftUI

/// Debug aid: `ClaudeHub --snapshot <dir>` renders the popover (dark + light) and the menu bar
/// states to PNGs offscreen, then exits. Used to verify the UI without screen-recording access.
@MainActor
enum Snapshot {
    static func run(model: HubModel, dir: String) {
        if AppSettings.demo { model.loadDemo() } else { model.start() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (AppSettings.demo ? 1 : 6)) {
            let url = URL(fileURLWithPath: dir)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let original = model.settings.theme
            for (name, theme) in [("popover-dark", ThemeChoice.dark), ("popover-light", ThemeChoice.light)] {
                model.settings.theme = theme
                let view = PopoverView(model: model, close: {}, openSettings: {})
                render(view, appearance: StatusItemController.appearance(for: theme), to: url.appendingPathComponent(name + ".png"))
            }
            model.settings.theme = original
            if AppSettings.demo {
                // Extra scenes for the README: weekly metric in the bar, and a quiet afternoon.
                model.settings.theme = .dark
                model.loadDemo(quiet: true)
                render(PopoverView(model: model, close: {}, openSettings: {}), appearance: NSAppearance(named: .darkAqua),
                       to: url.appendingPathComponent("popover-quiet.png"))
                model.loadDemo()
                model.settings.showHidden = true
                render(PopoverView(model: model, close: {}, openSettings: {}), appearance: NSAppearance(named: .darkAqua),
                       to: url.appendingPathComponent("popover-hidden.png"))
                model.settings.showHidden = false
                model.settings.theme = original
            }
            render(SettingsView(model: model), appearance: NSAppearance(named: .darkAqua),
                   to: url.appendingPathComponent("settings.png"))
            // Menu bar states
            let states: [(String, NSColor?, Int)] = [("bar-idle", nil, 0), ("bar-working", BarColors.amber, 0), ("bar-needs", BarColors.red, 2)]
            for (name, tint, badge) in states {
                let img = StatusItemController.burstImage(tint: tint, badge: badge)
                let big = NSImage(size: NSSize(width: img.size.width * 4, height: img.size.height * 4), flipped: false) { r in
                    NSColor(white: 0.85, alpha: 1).setFill(); r.fill()
                    img.draw(in: r)
                    return true
                }
                write(big, to: url.appendingPathComponent(name + ".png"))
            }
            print("snapshot written to \(dir)")
            NSApp.terminate(nil)
        }
    }

    private static func render<V: View>(_ view: V, appearance: NSAppearance?, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let final = host.fittingSize
        host.frame = NSRect(origin: .zero, size: final)
        window.setContentSize(final)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func write(_ img: NSImage, to url: URL) {
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
