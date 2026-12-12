import SwiftUI

struct PopoverView: View {
    @ObservedObject var model: HubModel
    var close: () -> Void
    var openSettings: () -> Void
    @Environment(\.colorScheme) private var systemScheme

    private var scheme: ColorScheme {
        switch model.settings.theme {
        case .auto: return systemScheme
        case .dark: return .dark
        case .light: return .light
        }
    }

    var body: some View {
        let theme = Theme.of(scheme)
        PopoverContent(model: model, close: close, openSettings: openSettings)
            .environment(\.theme, theme)
            .environment(\.colorScheme, scheme)
            .frame(width: 380)
            .background(theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.border, lineWidth: 1))
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct PopoverContent: View {
    @ObservedObject var model: HubModel
    var close: () -> Void
    var openSettings: () -> Void
    @Environment(\.theme) private var theme
    @StateObject private var height = Box<CGFloat>(120)
    @StateObject private var adding = Box(false)
    private var listHeight: CGFloat { height.v }
    private var addingThread: Bool { adding.v }

    // Header + footer take ~200pt; the list scrolls past 680pt total.
    private let maxListHeight: CGFloat = 470

    var body: some View {
        VStack(spacing: 0) {
            UsageHeader(model: model)
            theme.divider.frame(height: 1)
            ScrollView(.vertical, showsIndicators: listHeight > maxListHeight) {
                sections
                    .background(GeometryReader { g in Color.clear.preference(key: ContentHeightKey.self, value: g.size.height) })
            }
            .frame(height: min(max(listHeight, 40), maxListHeight))
            .onPreferenceChange(ContentHeightKey.self) { h in height.v = h }
            theme.divider.frame(height: 1)
            FooterView(model: model, openSettings: openSettings)
        }
    }

    @ViewBuilder private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            let needs = model.needsYou
            if !needs.isEmpty {
                SectionHeader(title: "NEEDS YOU", count: needs.count, color: theme.red)
                ForEach(needs) { row in rowView(row, tinted: true) }
            }

            let term = model.terminal
            SectionHeader(title: "TERMINAL", count: term.count, color: theme.tertiary) {
                let hidden = model.terminalHiddenCount
                if hidden > 0 {
                    Button(model.settings.showHidden ? "\(hidden) hidden · hide" : "\(hidden) hidden · show") {
                        model.settings.showHidden.toggle()
                    }
                    .buttonStyle(LinkStyle())
                }
            }
            if term.isEmpty {
                EmptyLine(text: "No Claude Code sessions running")
            }
            ForEach(term) { row in rowView(row, tinted: false) }

            let desk = model.desktopSection
            SectionHeader(title: "CLAUDE DESKTOP", count: desk.count, color: theme.tertiary) {
                Button("+ add thread") { adding.v.toggle() }.buttonStyle(LinkStyle())
            }
            if addingThread {
                AddThreadForm(model: model, done: { adding.v = false })
            }
            if !model.desktop.dbReadable {
                FDAHint()
            }
            if desk.isEmpty && model.desktop.dbReadable && !addingThread {
                EmptyLine(text: "No recent Claude Desktop threads")
            }
            ForEach(desk) { row in rowView(row, tinted: false) }
        }
        .padding(.bottom, 8)
    }

    private func rowView(_ row: HubRow, tinted: Bool) -> some View {
        SessionRow(row: row, now: model.now, tinted: tinted,
                   isHidden: model.settings.isHidden(row.hideKey),
                   onTap: { close(); Jumper.jump(to: row) },
                   onHide: { model.hide(row) })
    }
}

struct SectionHeader<Accessory: View>: View {
    var title: String
    var count: Int
    var color: Color
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.theme) private var theme

    init(title: String, count: Int, color: Color, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.title = title
        self.count = count
        self.color = color
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("\(title) · \(count)")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(color)
            Spacer()
            accessory()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

struct LinkStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(configuration.isPressed ? theme.text : theme.secondary)
            .contentShape(Rectangle())
    }
}

private struct EmptyLine: View {
    var text: String
    @Environment(\.theme) private var theme
    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(theme.tertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }
}

private struct FDAHint: View {
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Text("Grant Full Disk Access to ClaudeHub for Desktop notifications")
                .font(.system(size: 11))
                .foregroundStyle(theme.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("Open") { DesktopService.openFullDiskAccessSettings() }
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

private struct AddThreadForm: View {
    @ObservedObject var model: HubModel
    var done: () -> Void
    @StateObject private var text = Box("")
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("Thread name as in Claude's sidebar (+ link, optional)", text: $text.v)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onSubmit(add)
                .onExitCommand(perform: done)
            Text("Return to add · Esc to cancel. Desktop threads that notify you appear automatically.")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    /// "Fantasy draft https://claude.ai/chat/…" → name + link. A bare link gets a short name.
    private func add() {
        var name = "", link = ""
        for word in text.v.split(separator: " ") {
            if word.hasPrefix("http://") || word.hasPrefix("https://") || word.hasPrefix("claude://") { link = String(word) }
            else { name += (name.isEmpty ? "" : " ") + word }
        }
        if name.isEmpty, !link.isEmpty { name = "Chat " + String(link.split(separator: "/").last?.prefix(8) ?? "") }
        guard !name.isEmpty else { return }
        // Resolve the chat UUID now (from the link, else Desktop's recent history) so the row opens that exact thread.
        let id = ChatID.extract(link) ?? DesktopHistory.chatID(forTitle: name)
        model.settings.pinned.append(PinnedThread(name: name, url: link, chatID: id))
        done()
    }
}
