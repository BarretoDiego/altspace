// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// ⌃⌥Space: a compact list of Spaces. Type a few letters, press Return, you are there.
///
/// The root names its surface and screen for the appearance system; the host may pass the screen
/// it put the panel on, otherwise the current Space's display is used.
struct QuickSwitchView: View {
    var screen: AppearanceScreen? = nil

    static let maxRows = 8

    var body: some View {
        QuickSwitchContent()
            .appearanceScope(.quickSwitch,
                             screen: screen ?? AppearanceScreen.display(SpacesModel.shared.currentSpace?.displayUUID))
    }

    /// Panel size for a theme: the rows that actually exist, capped at eight, so four Spaces do not
    /// open a panel with four empty rows at the bottom.
    static func idealSize(for style: SurfaceStyle) -> CGSize {
        let row = QuickSwitchContent.rowHeight(style)
        let rows = min(max(SpacesModel.shared.spaces.count, 1), QuickSwitchContent.maxRows)
        let height = 54 + 1 + 12 + row * CGFloat(rows) + 35
        return CGSize(width: max(460, (460 * style.type.scale).rounded()), height: height.rounded())
    }
}

private struct QuickSwitchContent: View {
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @FocusState private var focused: Bool
    @State private var appeared = false
    /// Hover only steers the selection after the panel has been up for a beat, so opening it
    /// under the pointer does not yank the selection off the current Space.
    @State private var acceptsHover = false
    /// What we picked on open, so a late Space refresh can move it to the real current Space
    /// without fighting a selection the person already made.
    @State private var openedSelection = 0
    @Environment(\.colorScheme) private var scheme
    @SurfaceTokens(.quickSwitch) private var style

    /// Two lines per row: the Space name, then what is actually on it.
    static func rowHeight(_ style: SurfaceStyle) -> CGFloat { max(46, style.type.size(13) + 31) + 1 }

    /// "Dia, Slack · 3 windows" — the point of the list is knowing where things are.
    private func contents(for space: SpaceRef) -> String {
        let windows = model.windows(on: space)
        guard !windows.isEmpty else { return String(localized: "Empty") }
        var names: [String] = []
        for window in windows where !names.contains(window.app) {
            names.append(window.app)
            if names.count == 3 { break }
        }
        let apps = names.joined(separator: ", ")
        let count = windows.count
        return "\(apps) · " + String(localized: "\(count) windows")
    }

    static let maxRows = QuickSwitchView.maxRows

    /// Spotlight-like: prefix matches first ("mai" → Mail before Gmail), then word prefixes,
    /// then substrings; a Space's own name outranks its apps, notes and window titles.
    private var allMatches: [SpaceRef] {
        model.rankedSpaces(for: model.filter)
    }

    private var matches: [SpaceRef] {
        Array(allMatches.prefix(Self.maxRows))
    }

    var body: some View {
        VStack(spacing: 0) {
            search

            Hairline()

            if matches.isEmpty {
                emptyState
            } else {
                VStack(spacing: 1) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, space in
                        row(space, index: index)
                    }
                }
                .padding(6)
            }

            Spacer(minLength: 0)

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                // The same floor the window switcher has: even a very translucent theme stays
                // readable over a bright window behind the panel.
                RoundedRectangle(cornerRadius: style.panelRadius, style: .continuous)
                    .fill(style.isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.55))
                PanelSurface(accent: currentColor)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.panelRadius, style: .continuous)
                .strokeBorder(style.border, lineWidth: style.borderWidth)
        )
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : style.motion.scale(0.985))
        .animation(style.motion.ease(0.2), value: appeared)
        .onChange(of: model.filter) { _, _ in
            // Return always means "the best match" right after typing.
            model.selection = 0
        }
        .onAppear {
            model.refresh()
            model.filter = ""
            // Start on the Space you are in, not on the first row of the list.
            model.selection = currentMatchIndex()
            openedSelection = model.selection
            withAnimation(style.motion.ease(0.2)) { appeared = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { acceptsHover = true }
            // The Space switch that opened this panel can land a beat after the first read.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard model.filter.isEmpty, model.selection == openedSelection else { return }
                model.selection = currentMatchIndex()
                openedSelection = model.selection
            }
        }
    }

    private func currentMatchIndex() -> Int {
        guard let current = model.currentSpace,
              let index = matches.firstIndex(where: { $0.id == current.id }) else { return 0 }
        return index
    }

    /// Typing something nothing matches used to leave a blank panel and "0 Spaces".
    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: style.scaled(36), weight: .light))
                .foregroundStyle(style.tertiaryText)
            Text("Nothing matches “\(model.filter)”")
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .multilineTextAlignment(.center)
            Text("Search a Space by name, note, app or window title.")
                .font(style.type.font(11.5))
                .foregroundStyle(style.secondaryText)
                .multilineTextAlignment(.center)
            SoftButton(title: "Clear search") { model.filter = "" }
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var currentColor: Color {
        if let space = model.currentSpace { return store.color(for: space) }
        return Store.palette[0]
    }

    // MARK: - Search

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(style.type.font(14, .semibold))
                .foregroundStyle(style.tertiaryText)

            TextField("Go to a Space…", text: $model.filter)
                .textFieldStyle(.plain)
                .font(style.type.font(16))
                .foregroundStyle(style.primaryText)
                .tint(style.accent)
                .focused($focused)
                .onSubmit { commit() }

            if !model.filter.isEmpty {
                Button {
                    model.filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(style.type.font(12))
                        .foregroundStyle(style.quaternaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            KeyCap(text: "esc")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    // MARK: - Rows

    private func row(_ space: SpaceRef, index: Int) -> some View {
        let selected = index == model.selection
        let color = store.color(for: space)

        let radius = style.radius(8)

        return HStack(spacing: 10) {
            if style.labels.spaceNumbers {
                Text("\(space.number)")
                    .font(style.type.number)
                    .foregroundStyle(style.primaryText.opacity(0.92))
                    .frame(minWidth: 24, minHeight: 20)
                    .background(
                        RoundedRectangle(cornerRadius: style.radius(5), style: .continuous)
                            .fill(color.opacity(scheme == .dark ? 0.30 : 0.24))
                    )
            }

            Image(systemName: store.symbol(for: space))
                .font(style.type.font(12, .semibold))
                .foregroundStyle(color)
                .frame(width: style.type.size(17))

            VStack(alignment: .leading, spacing: 1) {
                Text(store.name(for: space))
                    .font(style.type.emphasis)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                Text(contents(for: space))
                    .font(style.type.font(11.5))
                    .foregroundStyle(style.primaryText.opacity(0.92))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if space.id == model.currentSpace?.id && style.labels.currentBadge {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(style.type.font(9.5, .bold))
                        .foregroundStyle(color)
                    Text("here")
                        .font(style.type.font(11, .semibold))
                        .foregroundStyle(style.primaryText.opacity(0.92))
                }
                .padding(.horizontal, 8)
                .frame(height: style.type.size(11) + 10)
            } else {
                Color.clear.frame(width: 42, height: 1)
            }
        }
        .legible(style)
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight(style) - 1)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                // A faint fill plus the colour bar and border: a stronger white fill would
                // drop the white caption under 4.5:1 on a translucent panel.
                .fill(selected ? style.foreground.opacity(style.increasedContrast ? 0.12 : 0.06) : .clear)
        )
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: 18)
                    .padding(.leading, 2)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(selected ? color.opacity(0.5) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.switchTo(space) }
        .onHover { inside in if inside, acceptsHover { model.selection = index } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: space))
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    KeyCap(text: "↑↓")
                    Text("navigate")
                        .font(style.type.font(11))
                        .foregroundStyle(style.primaryText.opacity(0.92))
                }
                HStack(spacing: 5) {
                    KeyCap(text: "↵")
                    Text("go")
                        .font(style.type.font(11))
                        .foregroundStyle(style.primaryText.opacity(0.92))
                }
                Spacer()
                Text(countText)
                    .font(style.type.font(11))
                    .foregroundStyle(style.primaryText.opacity(0.92))
            }
            .legible(style)
            .padding(.horizontal, 14)
            .frame(height: 34)
        }
    }

    private func accessibilityText(for space: SpaceRef) -> String {
        var parts = [store.name(for: space), String(localized: "Desktop \(space.number)")]
        if space.id == model.currentSpace?.id { parts.append(String(localized: "current Space")) }
        return parts.joined(separator: ", ")
    }

    /// Total Spaces, never only the filtered ones: "5 Spaces · 0 matches" tells the truth.
    private var countText: String {
        let total = model.spaces.count
        let spaces = String(localized: "\(total) Spaces")
        let filtered = allMatches.count
        guard !model.filter.isEmpty else { return spaces }
        return "\(spaces) · " + String(localized: "\(filtered) matches")
    }

    private func commit() {
        guard matches.indices.contains(model.selection) else {
            if let first = matches.first { model.switchTo(first) }
            return
        }
        model.switchTo(matches[model.selection])
    }
}
