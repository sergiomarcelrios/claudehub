import SwiftUI

struct UsageHeader: View {
    @ObservedObject var model: HubModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(nsImage: StatusItemController.burstImage(tint: nil, badge: 0))
                    .renderingMode(.template)
                    .foregroundStyle(theme.accent)
                Text("ClaudeHub")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.text)
                Spacer()
                Text(Fmt.resets(model.usage.weeklyWindow?.resetsAt ?? model.usage.modelWindow?.resetsAt))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.tertiary)
            }

            switch model.usage.status {
            case .signIn(let why):
                Hint(text: "Sign in to Claude Code", detail: why)
            case .error(let why):
                Hint(text: "Usage unavailable", detail: why)
            case .loading where model.usage.weeklyWindow == nil:
                Hint(text: "Loading usage…", detail: nil)
            default:
                HStack(alignment: .top, spacing: 18) {
                    UsageBar(window: model.usage.modelWindow, fallbackLabel: "Fable", color: theme.accent, now: model.now)
                    UsageBar(window: model.usage.weeklyWindow, fallbackLabel: "Weekly · all models", color: theme.blue, now: model.now)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }
}

private struct Hint: View {
    var text: String
    var detail: String?
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.text)
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(theme.tertiary).lineLimit(2) }
        }
    }
}

struct UsageBar: View {
    var window: UsageWindow?
    var fallbackLabel: String
    var color: Color
    var now: Date
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                Spacer()
                Text(window.map { "\(Int($0.utilization.rounded()))%" } ?? "–")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.text)
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.track)
                    Capsule().fill(color)
                        .frame(width: w * CGFloat(min(max((window?.utilization ?? 0) / 100, 0), 1)))
                    if let window {
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 1.5, height: 9)
                            .offset(x: w * CGFloat(window.elapsed(now: now)) - 0.75)
                            .shadow(color: .black.opacity(0.25), radius: 0.5)
                    }
                }
            }
            .frame(height: 5)
            HStack {
                Text(window.map { "Day \($0.dayNumber(now: now)) of 7" } ?? " ")
                    .foregroundStyle(theme.tertiary)
                Spacer()
                if let window {
                    let p = window.projected(now: now)
                    Text("→ \(Int(p.rounded()))% at this pace")
                        .foregroundStyle(theme.paceColor(p))
                }
            }
            .font(.system(size: 10.5).monospacedDigit())
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var label: String {
        guard let window else { return fallbackLabel }
        return window.key == "seven_day" || window.key == "weekly_all" ? "Weekly · all models" : window.label
    }
}
