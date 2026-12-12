import SwiftUI

struct FooterView: View {
    @ObservedObject var model: HubModel
    var openSettings: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                StatColumn(title: "TODAY", stats: model.stats.today, loaded: model.stats.loaded)
                StatColumn(title: "THIS WEEK", stats: model.stats.week, loaded: model.stats.loaded)
            }
            HStack(spacing: 10) {
                Button {
                    let all = MenuBarMetric.allCases
                    let i = all.firstIndex(of: model.settings.menuBarMetric) ?? 0
                    model.settings.menuBarMetric = all[(i + 1) % all.count]
                } label: {
                    Text("Menu bar shows: \(model.settings.menuBarMetric.label)")
                }
                .buttonStyle(LinkStyle())
                .help("Click to cycle")
                Spacer()
                Button("Settings", action: openSettings).buttonStyle(LinkStyle())
                Text("·").font(.system(size: 10.5)).foregroundStyle(theme.tertiary)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(LinkStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

private struct StatColumn: View {
    var title: String
    var stats: PeriodStats
    var loaded: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(theme.tertiary)
            Text(loaded ? line : "Counting…")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var line: String {
        let star = stats.hasUnknownModel ? "*" : ""
        let s = stats.sessions == 1 ? "session" : "sessions"
        return "\(Fmt.tokens(stats.tokens)) tok · \(Fmt.cost(stats.cost))\(star) · \(stats.sessions) \(s)"
    }
}
