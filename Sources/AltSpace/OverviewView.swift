import SwiftUI
import AppKit
import ApplicationServices

struct OverviewView: View {
    /// When set, this panel draws only the Spaces of that display (one panel per screen).
    var displayUUID: String? = nil
    var nativeMode: Bool = false

    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @FocusState private var filterFocused: Bool
    @State private var renaming: String?
    @State private var appeared = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if nativeMode {
                NativeModeView(
                    spaces: localSpaces,
                    windows: { model.windows(on: $0) },
                    name: { store.name(for: $0) },
                    color: { store.color(for: $0) },
                    symbol: { store.symbol(for: $0) },
                    currentID: model.currentSpace?.id,
                    selection: localSelection,
                    onSelect: { local in
                        guard localSpaces.indices.contains(local) else { return }
                        let space = localSpaces[local]
                        if let global = model.visibleSpaces.firstIndex(of: space) { model.selection = global }
                    },
                    onCommit: { switchToSelected() },
                    canvas: { model.canvas(for: $0) }
                )
                .onAppear { model.prefetchThumbnails() }
            } else {
                gridBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gridBody: some View {
        ZStack {
            PanelSurface(accent: store.color(for: model.currentSpace ?? placeholderSpace))

            VStack(spacing: 0) {
                header
                Hairline()
                if showPermissionNotice {
                    PermissionBanner(needsAccessibility: !AXIsProcessTrusted(), needsScreen: !CGPreflightScreenCaptureAccess()) {
                        if !AXIsProcessTrusted() { Permissions.shared.requestAccessibility() }
                        if !CGPreflightScreenCaptureAccess() { Permissions.shared.requestScreenRecording() }
                    }
                    .padding(.horizontal, Design.inset)
                    .padding(.top, 14)
                }
                content
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.985)
        .animation(.easeOut(duration: 0.22), value: appeared)
        .onAppear {
            model.filter = ""
            model.selection = 0
            model.refresh()
            model.prefetchThumbnails()
            withAnimation(.easeOut(duration: 0.22)) { appeared = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { filterFocused = true }
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            HStack(spacing: 8) {
                Text("Spaces")
                    .font(Design.Typeface.display)
                    .foregroundStyle(.primary)
                Spacer()
                currentDisplayChip
            }

            searchField
        }
        .padding(.horizontal, Design.inset)
        .frame(height: 76)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(filterFocused ? 0.7 : 0.45))

            TextField("Search Spaces, apps or window titles", text: $model.filter)
                .textFieldStyle(.plain)
                .font(Design.Typeface.body)
                .tint(Color.accentColor)
                .focused($filterFocused)
                .onSubmit { switchToSelected() }

            if !model.filter.isEmpty {
                Button {
                    model.filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 360, height: 34)
        .background(
            RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.07 : 0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous)
                .strokeBorder(filterFocused ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.09),
                              lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.15), value: filterFocused)
    }

    @ViewBuilder
    private var currentDisplayChip: some View {
        if let display = currentDisplay {
            HStack(spacing: 7) {
                Image(systemName: "display")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.45))
                Text(displayLabel(for: display))
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.58))
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.04))
            )
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: - Content

    private var content: some View {
        GeometryReader { geo in
            let groups = groupedDisplays
            let layout = CardLayout(counts: groups.map(\.spaces.count),
                                    usableWidth: geo.size.width - Design.inset * 2)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: Design.sectionGap) {
                        if groups.isEmpty {
                            emptySearch
                        } else {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                section(group, index: index, layout: layout)
                            }
                        }
                    }
                    .padding(.horizontal, Design.inset)
                    .padding(.vertical, 26)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geo.size.height, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selection) { _, newValue in
                    let visible = model.visibleSpaces
                    guard visible.indices.contains(newValue) else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(visible[newValue].id, anchor: nil)
                    }
                }
            }
        }
    }

    private func section(_ group: DisplayGroup, index: Int, layout: CardLayout) -> some View {
        let columns = layout.columns.indices.contains(index) ? layout.columns[index] : 1
        let rows = chunk(group.spaces, size: max(1, columns))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "display")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.42))
                Text("Display \(index + 1)")
                    .font(Design.Typeface.caps)
                    .kerning(0.7)
                    .foregroundStyle(.primary.opacity(0.70))
                Text("·")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.30))
                Text(Design.cleanDisplayName(group.name))
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.58))
                Spacer(minLength: 12)
                Text(group.spaces.count == 1 ? "1 Space" : "\(group.spaces.count) Spaces")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.48))
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 9)
            .overlay(alignment: .bottom) { Hairline() }

            VStack(spacing: Design.rowGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: Design.gap) {
                        ForEach(row) { space in
                            card(for: space)
                                .frame(width: layout.cardWidth,
                                       height: layout.cardWidth / Design.cardAspect)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.top, 4)
        }
    }

    private func card(for space: SpaceRef) -> some View {
        let index = model.visibleSpaces.firstIndex(of: space)
        return SpaceCard(
            space: space,
            isCurrent: space.id == model.currentSpace?.id,
            isSelected: index == model.selection,
            windows: cardWindows(for: space),
            name: store.name(for: space),
            color: store.color(for: space),
            symbol: store.symbol(for: space),
            canvas: model.canvas(for: space),
            renaming: $renaming
        )
        .id(space.id)
        .onTapGesture { model.switchTo(space) }
        .onHover { inside in
            if inside, let index { model.selection = index }
        }
        .contextMenu {
            Button("Switch to this Space") { model.switchTo(space) }
            Button("Send the front window here") { _ = model.moveFrontWindow(to: space) }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 14) {
                Text(summary)
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.55))

                Spacer(minLength: 16)

                hint(keys: "⌥Tab", text: "hold to browse")
                hint(keys: "↵", text: "open")
                hint(keys: "esc", text: "close")
            }
            .padding(.horizontal, Design.inset)
            .frame(height: 44)
        }
    }

    private func hint(keys: String, text: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: keys)
            Text(text)
                .font(Design.Typeface.caption)
                .foregroundStyle(.primary.opacity(0.52))
        }
    }

    // MARK: - Data shaping

    private struct DisplayGroup: Identifiable {
        let id: String
        let name: String
        let spaces: [SpaceRef]
    }

    /// Selection expressed inside this panel's list, so a per-display strip highlights the right card.
    private var localSelection: Int {
        guard displayUUID != nil,
              model.visibleSpaces.indices.contains(model.selection),
              let local = localSpaces.firstIndex(of: model.visibleSpaces[model.selection])
        else { return model.selection }
        return local
    }

    /// Spaces of this panel's display (all of them when the panel is not per-display).
    private var localSpaces: [SpaceRef] {
        guard let displayUUID else { return model.visibleSpaces }
        return model.visibleSpaces.filter { $0.displayUUID == displayUUID }
    }

    private var groupedDisplays: [DisplayGroup] {
        let visible = localSpaces
        var displays = displayUUID.map { uuid in model.displays.filter { $0.uuid == uuid } } ?? model.displays
        #if DEBUG
        if ProcessInfo.processInfo.environment["ALTSPACE_UI_ONE_DISPLAY"] == "1" {
            displays = Array(displays.prefix(1))
        }
        #endif
        return displays.compactMap { display in
            let spaces = visible.filter { $0.displayUUID == display.uuid }
            guard !spaces.isEmpty else { return nil }
            return DisplayGroup(id: display.uuid, name: display.name, spaces: spaces)
        }
    }

    private func cardWindows(for space: SpaceRef) -> [WindowInfo] {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ALTSPACE_UI_EMPTY"] == "1",
           space.id == model.spaces.last?.id {
            return []
        }
        #endif
        return model.cardWindows(for: space)
    }

    private var showPermissionNotice: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ALTSPACE_UI_BANNER"] == "1" { return true }
        #endif
        return !CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted()
    }

    private var currentDisplay: DisplaySpaces? {
        guard let space = model.currentSpace else { return model.displays.first }
        return model.displays.first { $0.uuid == space.displayUUID } ?? model.displays.first
    }

    private func displayLabel(for display: DisplaySpaces) -> String {
        guard let index = model.displays.firstIndex(where: { $0.uuid == display.uuid }) else {
            return Design.cleanDisplayName(display.name)
        }
        return "Display \(index + 1) · \(Design.cleanDisplayName(display.name))"
    }

    private var summary: String {
        let spaces = model.spaces.count
        let windows = model.windows.count
        let displays = model.displays.count
        let spaceText = spaces == 1 ? "1 Space" : "\(spaces) Spaces"
        let windowText = windows == 1 ? "1 window" : "\(windows) windows"
        let displayText = displays == 1 ? "1 display" : "\(displays) displays"
        return "\(spaceText) · \(windowText) · \(displayText)"
    }

    private var emptySearch: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.06)).frame(width: 52, height: 52)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.42))
            }
            Text("No Space matches “\(model.filter)”")
                .font(Design.Typeface.title)
                .foregroundStyle(.primary)
            Text("Try a Space name, an app or part of a window title.")
                .font(Design.Typeface.body)
                .foregroundStyle(.primary.opacity(0.58))
            SoftButton(title: "Clear search") { model.filter = "" }
                .padding(.top, 4)
        }
        .padding(.vertical, 90)
        .frame(maxWidth: .infinity)
    }

    private var placeholderSpace: SpaceRef {
        SpaceRef(id: 0, index: 1, displayUUID: "", displayName: "", isFullscreen: false, localNumber: 1)
    }

    private func chunk(_ spaces: [SpaceRef], size: Int) -> [[SpaceRef]] {
        guard size > 0 else { return [spaces] }
        return stride(from: 0, to: spaces.count, by: size).map {
            Array(spaces[$0..<min($0 + size, spaces.count)])
        }
    }

    private func switchToSelected() {
        let visible = model.visibleSpaces
        guard visible.indices.contains(model.selection) else { return }
        model.switchTo(visible[model.selection])
    }
}

/// Column count and one shared card width, so two displays never look like two apps.
private struct CardLayout {
    let columns: [Int]
    let cardWidth: CGFloat

    init(counts: [Int], usableWidth: CGFloat) {
        let width = max(usableWidth, 320)
        let maximum = max(1, min(4, Int(floor((width + Design.gap) / (Design.minCardWidth + Design.gap)))))
        var columns: [Int] = []
        for count in counts where count > 0 {
            columns.append(Self.bestColumns(for: count, maximum: maximum))
        }
        var cardWidth = Design.maxCardWidth
        for columnCount in columns {
            let candidate = (width - CGFloat(columnCount - 1) * Design.gap) / CGFloat(columnCount)
            cardWidth = min(cardWidth, candidate)
        }
        self.columns = columns
        self.cardWidth = max(220, cardWidth)
    }

    /// Prefer a column count that divides evenly, so a group never ends in a lonely card.
    private static func bestColumns(for count: Int, maximum: Int) -> Int {
        let maxColumns = max(1, min(maximum, count))
        guard count > maxColumns else { return count }
        let rows = Int(ceil(Double(count) / Double(maxColumns)))
        let minimum = max(1, Int(ceil(Double(count) / Double(rows))))
        var best = maxColumns
        var bestWaste = Int.max
        for candidate in minimum...maxColumns {
            let usedRows = Int(ceil(Double(count) / Double(candidate)))
            let waste = candidate * usedRows - count
            if waste < bestWaste {
                bestWaste = waste
                best = candidate
            }
        }
        return best
    }
}
