import SwiftUI

struct StatusDot: View {
    var state: SessionState
    @Environment(\.theme) private var theme

    var body: some View {
        let c = theme.color(for: state)
        Group {
            if state == .working {
                Circle().strokeBorder(c, lineWidth: 1.6)
            } else {
                Circle().fill(c)
            }
        }
        .frame(width: 8, height: 8)
    }
}

struct SessionRow: View {
    var row: HubRow
    var now: Date
    var tinted: Bool
    var isHidden: Bool
    var onTap: () -> Void
    var onHide: () -> Void

    @Environment(\.theme) private var theme
    @StateObject private var hover = Box(false)
    private var hovering: Bool { hover.v }

    var body: some View {
        HStack(spacing: 9) {
            StatusDot(state: row.state)
            Image(systemName: row.source == .terminal ? "terminal" : "bubble.left")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(theme.secondary)
                .frame(width: 15, height: 15)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHidden ? theme.tertiary : theme.text)
                    .lineLimit(1)
                Text(row.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            ZStack(alignment: .trailing) {
                Text(row.date == .distantPast ? "" : Fmt.relative(row.date, now: now))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.tertiary)
                    .opacity(hovering ? 0 : 1)
                if hovering {
                    Button(action: onHide) {
                        Image(systemName: isHidden ? "eye" : "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(theme.secondary)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(theme.track))
                    }
                    .buttonStyle(.plain)
                    .help(row.thread?.pinned == true ? "Remove pinned thread" : (isHidden ? "Unhide" : "Hide (also silences notifications)"))
                }
            }
            .frame(width: 28, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(hovering ? theme.hoverRow : (tinted ? theme.needsTint : Color.clear))
                .padding(.horizontal, 6)
        )
        .contentShape(Rectangle())
        .onHover { hover.v = $0 }
        .onTapGesture(perform: onTap)
    }
}
