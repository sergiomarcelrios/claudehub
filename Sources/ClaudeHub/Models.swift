import Foundation
import SwiftUI

enum SessionState: String, Codable {
    case working, needs_input, done, idle

    var label: String {
        switch self {
        case .working: return "Working"
        case .needs_input: return "Needs you"
        case .done: return "Done"
        case .idle: return "Idle"
        }
    }
}

/// One Claude Code session, as written by hooks/claudehub-hook.sh.
struct Session: Codable, Identifiable, Equatable {
    var session_id: String
    var cwd: String
    var project: String
    var title: String?
    var tty: String
    var pid: Int32
    var state: SessionState
    var reason: String
    var message: String
    var updated_at: String

    var id: String { session_id }
    /// Same name Claude Code shows in the Terminal tab; falls back to the folder name.
    var displayName: String {
        let t = (title ?? "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? project : t
    }
    var updatedDate: Date { ISO8601.parse(updated_at) ?? .distantPast }
}

/// A Claude Desktop row: either from the notification DB (auto) or user-pinned.
struct DesktopThread: Identifiable, Equatable {
    var id: String
    var title: String
    var subtitle: String
    var state: SessionState
    var date: Date
    var url: String?
    var pinned: Bool
    /// claude.ai conversation UUID; opens the exact thread via claude://claude.ai/chat/<uuid>.
    var chatID: String? = nil
}

struct PinnedThread: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var url: String
    var added: Date = Date()
    var chatID: String? = nil
}

/// One weekly usage window with pace projection.
struct UsageWindow: Equatable {
    var key: String
    var label: String
    var utilization: Double      // 0...100
    var resetsAt: Date?

    static let windowLength: TimeInterval = 7 * 24 * 3600

    /// Fraction of the window elapsed, clamped to 0.01...1.
    func elapsed(now: Date = Date()) -> Double {
        guard let resetsAt else { return 1 }
        let start = resetsAt.addingTimeInterval(-Self.windowLength)
        return min(max(now.timeIntervalSince(start) / Self.windowLength, 0.01), 1)
    }

    func projected(now: Date = Date()) -> Double { utilization / elapsed(now: now) }

    func dayNumber(now: Date = Date()) -> Int { max(1, min(7, Int(ceil(elapsed(now: now) * 7)))) }
}

struct PeriodStats: Equatable {
    var tokens: Int = 0
    var cost: Double = 0
    var sessions: Int = 0
    var hasUnknownModel = false
}

/// A row in the popover, unified across sources.
struct HubRow: Identifiable, Equatable {
    enum Source: Equatable { case terminal, desktop }
    var id: String
    var source: Source
    var title: String
    var subtitle: String
    var state: SessionState
    var date: Date
    var hideKey: String
    var session: Session?
    var thread: DesktopThread?
}

enum MenuBarMetric: String, CaseIterable, Identifiable {
    case model, weekly, iconOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .model: return "Fable"
        case .weekly: return "Weekly"
        case .iconOnly: return "Icon only"
        }
    }
}

enum ThemeChoice: String, CaseIterable, Identifiable {
    case auto, dark, light
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum SoundChoice: String, CaseIterable, Identifiable {
    case ping = "Ping", glass = "Glass", none = "None"
    var id: String { rawValue }
}

/// UserDefaults-backed settings, observable from SwiftUI.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    /// `--demo` keeps settings in their own suite so screenshots never touch real preferences.
    static var demo = false
    private let d: UserDefaults = AppSettings.demo ? UserDefaults(suiteName: "claudehub-demo")! : .standard

    @Published var menuBarMetric: MenuBarMetric { didSet { d.set(menuBarMetric.rawValue, forKey: "menuBarMetric") } }
    @Published var theme: ThemeChoice { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var notifyNeedsInput: Bool { didSet { d.set(notifyNeedsInput, forKey: "notifyNeedsInput") } }
    @Published var notifyDone: Bool { didSet { d.set(notifyDone, forKey: "notifyDone") } }
    @Published var sound: SoundChoice { didSet { d.set(sound.rawValue, forKey: "sound") } }
    @Published var mirrorDesktop: Bool { didSet { d.set(mirrorDesktop, forKey: "mirrorDesktop") } }
    @Published var hidden: Set<String> { didSet { d.set(Array(hidden), forKey: "hiddenKeys") } }
    @Published var showHidden: Bool = false
    @Published var pinned: [PinnedThread] {
        didSet { d.set(try? JSONEncoder().encode(pinned), forKey: "pinnedThreads") }
    }

    private init() {
        menuBarMetric = MenuBarMetric(rawValue: d.string(forKey: "menuBarMetric") ?? "") ?? .model
        theme = ThemeChoice(rawValue: d.string(forKey: "theme") ?? "") ?? .auto
        notifyNeedsInput = d.object(forKey: "notifyNeedsInput") as? Bool ?? true
        notifyDone = d.object(forKey: "notifyDone") as? Bool ?? true
        sound = SoundChoice(rawValue: d.string(forKey: "sound") ?? "") ?? .ping
        mirrorDesktop = d.object(forKey: "mirrorDesktop") as? Bool ?? false
        hidden = Set(d.stringArray(forKey: "hiddenKeys") ?? [])
        if let data = d.data(forKey: "pinnedThreads"),
           let p = try? JSONDecoder().decode([PinnedThread].self, from: data) {
            pinned = p
        } else {
            pinned = []
        }
    }

    func isHidden(_ key: String) -> Bool { hidden.contains(key) }
}

enum ISO8601 {
    private static let frac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ s: String) -> Date? {
        if let d = frac.date(from: s) ?? plain.date(from: s) { return d }
        // Microsecond precision ("...00.453025+00:00") — trim to milliseconds.
        if let dot = s.firstIndex(of: ".") {
            let rest = s[s.index(after: dot)...]
            let digits = rest.prefix(while: { $0.isNumber })
            let tz = rest.dropFirst(digits.count)
            let ms = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
            return frac.date(from: s[..<dot] + "." + ms + tz)
        }
        return nil
    }
}

enum Fmt {
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 45 { return "now" }
        if s < 3600 { return "\(max(1, s / 60))m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    static func tokens(_ n: Int) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: "%.1fB", d / 1e9) }
        if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
        if d >= 1e3 { return String(format: "%.0fK", d / 1e3) }
        return "\(n)"
    }

    static func cost(_ c: Double) -> String {
        c >= 100 ? String(format: "$%.0f", c) : String(format: "$%.2f", c)
    }

    static func resets(_ date: Date?) -> String {
        guard let date else { return "" }
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return "Resets " + f.string(from: date)
    }
}

/// View-local state holder. Used instead of `@State`, whose macro plugin ships only with full Xcode
/// (this project builds with Command Line Tools only).
final class Box<T>: ObservableObject {
    @Published var v: T
    init(_ v: T) { self.v = v }
}
