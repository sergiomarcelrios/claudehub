import Foundation

/// `--demo`: fills the popover with made-up sessions, threads and usage so the app can be
/// shown (or snapshotted with `--snapshot <dir> --demo`) without reading anything on this Mac.
@MainActor
extension HubModel {
    func loadDemo(quiet: Bool = false) {
        let now = Date()
        func ago(_ m: Double) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-m * 60)) }
        func s(_ id: String, _ project: String, _ title: String?, _ state: SessionState, _ msg: String, _ m: Double) -> Session {
            Session(session_id: id, cwd: "/Users/demo/code/" + project, project: project, title: title,
                    tty: "", pid: 0, state: state, reason: "", message: msg, updated_at: ago(m))
        }
        let list: [Session] = quiet ? [
            s("d1", "weather-cli", nil, .done, "Tests pass, 42 of 42", 38),
            s("d2", "recipe-box", "Recipe box: search", .idle, "", 95),
        ] : [
            s("d1", "weather-cli", "Weather CLI: radar tiles", .needs_input, "Claude needs your permission to use Bash", 1),
            s("d2", "recipe-box", "Recipe box: search", .working, "", 0.3),
            s("d3", "garden-planner", nil, .working, "", 2),
            s("d4", "budget-sheet", "Budget import fix", .done, "Fixed the CSV date parser", 14),
            s("d5", "portfolio-site", nil, .idle, "", 52),
            s("d6", "scratch", "Old experiment", .idle, "", 300),
        ]
        sessions.loadDemo(list)
        let auto: [DesktopThread] = quiet ? [] : [
            DesktopThread(id: "a1", title: "Trip plan: Lisbon in May", subtitle: "Claude is waiting for your answer",
                          state: .needs_input, date: now.addingTimeInterval(-240), url: nil, pinned: false, chatID: "demo-1"),
            DesktopThread(id: "a2", title: "Rewrite the onboarding email", subtitle: "Finished",
                          state: .done, date: now.addingTimeInterval(-1500), url: nil, pinned: false, chatID: "demo-2"),
        ]
        let recent: [DesktopThread] = [
            DesktopThread(id: "r1", title: "Sourdough schedule", subtitle: "Last opened in Claude", state: .idle,
                          date: now.addingTimeInterval(-3 * 3600), url: nil, pinned: false, chatID: "demo-3"),
            DesktopThread(id: "r2", title: "Explain Swift actors", subtitle: "Recent", state: .idle,
                          date: .distantPast, url: nil, pinned: false, chatID: "demo-4"),
        ]
        desktop.loadDemo(auto: auto, recent: recent)
        let reset = now.addingTimeInterval(3.2 * 86400)
        usage.loadDemo(model: UsageWindow(key: "weekly_scoped", label: "Fable", utilization: quiet ? 22 : 41, resetsAt: reset),
                       weekly: UsageWindow(key: "seven_day", label: "Weekly · all models", utilization: quiet ? 18 : 33, resetsAt: reset))
        stats.loadDemo(today: PeriodStats(tokens: quiet ? 2_100_000 : 18_400_000, cost: quiet ? 3.12 : 27.85, sessions: quiet ? 3 : 9),
                       week: PeriodStats(tokens: 96_300_000, cost: 141.20, sessions: 47))
        settings.hidden = quiet ? [] : ["d6"]
        self.now = now
    }
}
