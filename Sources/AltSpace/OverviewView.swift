// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import ApplicationServices

/// The Spaces overview. `Panels` puts one of these on every display, each showing only that
/// display's Spaces, sized to that screen. Keyboard handling lives in `OverviewKeyboard`.
struct OverviewView: View {
    /// When set, this panel draws only the Spaces of that display (one panel per screen).
    var displayUUID: String? = nil
    var nativeMode: Bool = false

    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @ObservedObject private var presentation = OverviewPresentation.shared
    @FocusState private var filterFocused: Bool
    @State private var renaming: String?
    /// Cards keep their identity across rows, so adding/removing a Space reflows smoothly.
    @Namespace private var lifecycleGrid
    /// Dock icons share one namespace per panel, so a moved window's icon glides between docks.
    @Namespace private var dockIcons
    /// Read once per open: these are system calls, not something to repeat on every render.
    /// Sample renders (`SpacesModel.sampleMode`) never show the permission banner.
    @State private var needsAccessibility = !SpacesModel.sampleMode && !AXIsProcessTrusted()
    @State private var needsScreen = !SpacesModel.sampleMode && !CGPreflightScreenCaptureAccess()
    /// Theme tokens for this panel's screen (`Panels` scopes the root to `.overview` + screen).
    @SurfaceTokens(.overview) private var style

    var body: some View {
        Group {
            if nativeMode {
                NativeModeView(
                    spaces: localSpaces,
                    windows: { model.cardWindows(for: $0) },
                    name: { store.name(for: $0) },
                    color: { store.color(for: $0) },
                    symbol: { store.symbol(for: $0) },
                    currentID: currentIDOnThisDisplay,
                    selection: localSelection,
                    onSelect: { local in
                        guard localSpaces.indices.contains(local) else { return }
                        let space = localSpaces[local]
                        if let global = model.visibleSpaces.firstIndex(of: space) { model.selection = global }
                    },
                    onCommit: { switchToSelected() },
                    canvas: { model.canvas(for: $0) }
                )
            } else {
                gridBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(presentation.isShown ? 1 : 0)
        .scaleEffect(presentation.isShown ? 1 : style.motion.scale(0.975))
        .onAppear {
            presentation.appeared(display: displayUUID ?? "all")
            OverviewSpaceControls.installKeyMonitorIfNeeded()
            OverviewDockUI.shared.reset()
            if let displayUUID, nativeMode { OverviewGrid.columns[displayUUID] = max(1, localSpaces.count) }
        }
        .onChange(of: model.filter) { _, _ in
            // Spotlight-like: the most relevant match is selected as you type.
            model.selection = model.bestVisibleIndex()
        }
    }

    // MARK: - Grid

    private var gridBody: some View {
        ZStack {
            PanelSurface(style: style, accent: thisDisplayColor)
            SpaceLifecycleVeil(style: style)
            // A click on empty space closes, like clicking the desktop in Mission Control.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { Panels.shared.cancelOverview() }

            VStack(spacing: 0) {
                header
                ThemedHairline(style: style)
                if needsAccessibility || needsScreen || forceBanner {
                    PermissionBanner(needsAccessibility: needsAccessibility, needsScreen: needsScreen) {
                        if needsAccessibility { Permissions.shared.requestAccessibility() }
                        if needsScreen { Permissions.shared.requestScreenRecording() }
                    }
                    .padding(.horizontal, style.inset)
                    .padding(.top, 14)
                }
                content
                footer
            }
            // The notch / menu-bar inset is applied explicitly from the theme's screen (below),
            // so it is never counted twice when the host also reports a safe area.
            .ignoresSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The Arrange sheet sits over the whole panel (header and footer included) and opens
        // from the card that asked for it; the grid below never reflows for it.
        .overlayPreferenceValue(OverviewCardBoundsKey.self) { anchors in
            OverviewArrangeLayer(displayUUID: displayUUID, cardAnchors: anchors)
        }
        .onAppear {
            DispatchQueue.main.async { if isKeyDisplay { filterFocused = true } }
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            HStack(spacing: 8) {
                Text("Spaces")
                    .font(style.type.display)
                    .foregroundStyle(style.primaryText)
                Spacer()
                displayChip
            }
            searchField
        }
        .legible(style)
        .padding(.horizontal, style.inset)
        .frame(height: max(64, style.type.size(22) + 38))
        // Below the camera housing on a notched display.
        .padding(.top, style.screen.safeArea.top)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: style.type.size(12), weight: .semibold))
                .foregroundStyle(filterFocused ? style.secondaryText : style.tertiaryText)

            TextField("Type to filter Spaces, apps or windows", text: $model.filter)
                .textFieldStyle(.plain)
                .font(style.type.body)
                .foregroundStyle(style.primaryText)
                .focused($filterFocused)
                .onSubmit { switchToSelected() }

            if !model.filter.isEmpty {
                Button {
                    model.filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: style.type.size(12)))
                        .foregroundStyle(style.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: (380 * max(1, style.type.scale)).rounded(), height: max(32, style.type.size(13) + 19))
        .background(
            RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
                .fill(style.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
                .strokeBorder(filterFocused ? style.accent.opacity(0.75) : style.hairline,
                              lineWidth: max(1, style.borderWidth))
        )
        .animation(style.motion.ease(0.15), value: filterFocused)
    }

    /// Names the display this panel is on, numbered in Mission Control's display order.
    private var displayChip: some View {
        HStack(spacing: 7) {
            Image(systemName: "display")
                .font(.system(size: style.type.size(10), weight: .medium))
                .foregroundStyle(style.tertiaryText)
            Text(displayLabel)
                .font(style.type.label)
                .foregroundStyle(style.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: max(26, style.type.size(11) + 14))
        .background(Capsule().fill(style.controlFill))
        .overlay(Capsule().strokeBorder(style.hairline, lineWidth: 1))
    }

    // MARK: - Content

    private var content: some View {
        GeometryReader { geo in
            let groups = groupedDisplays
            let padding = style.spacing(28)
            let available = CGSize(width: geo.size.width - style.inset * 2,
                                   height: geo.size.height - padding * 2 - CGFloat(groups.count - 1) * 44
                                       - (groups.count > 1 ? CGFloat(groups.count) * 30 : 0))

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: style.sectionGap) {
                        if groups.isEmpty {
                            emptySearch
                        } else {
                            ForEach(groups) { group in
                                section(group, available: available, showHeader: groups.count > 1)
                            }
                        }
                    }
                    .padding(.horizontal, style.inset)
                    .padding(.vertical, padding)
                    .frame(maxWidth: .infinity)
                    // Empty space inside the scroll view still counts as "outside the windows":
                    // clicking it closes the overview, like clicking the desktop in Mission Control.
                    .background(
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { Panels.shared.cancelOverview() }
                    )
                    .frame(minHeight: geo.size.height, alignment: groups.count == 1 ? .center : .top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selection) { _, newValue in
                    let visible = model.visibleSpaces
                    guard visible.indices.contains(newValue) else { return }
                    withAnimation(style.motion.ease(0.18)) {
                        proxy.scrollTo(visible[newValue].id, anchor: nil)
                    }
                }
            }
        }
    }

    private func section(_ group: DisplayGroup, available: CGSize, showHeader: Bool) -> some View {
        let aspect = displayAspect(group.id)
        let labelHeight = SpaceCard.labelHeight(for: style)
        // The dock under each card is part of the cell: the layout fits it before choosing the
        // card width, so 1…4+ Spaces per display still fit the screen without scrolling.
        let dockHeight = OverviewDockMetrics(style: style).height
        // The "+" tile takes a cell of its own, so the layout counts it.
        let showsAdd = OverviewSpaceControls.showsAddTile(filter: model.filter)
        let layout = OverviewGridLayout(count: group.spaces.count + (showsAdd ? 1 : 0), available: available,
                                        aspect: aspect, labelHeight: labelHeight + dockHeight,
                                        gap: style.gap, rowGap: style.rowGap,
                                        cardWidthRange: style.cardWidthRange)
        OverviewGrid.columns[group.id] = layout.columns
        // Live previews capture at the size the largest window tile is drawn (pixels).
        model.liveTilePixels = max(model.liveTilePixels, layout.cardWidth * style.screen.backingScale)
        let rows = chunk(group.spaces, size: layout.columns)
        let cardSize = CGSize(width: layout.cardWidth, height: layout.cardWidth / aspect + labelHeight)
        let cell = CGSize(width: cardSize.width, height: cardSize.height + dockHeight)
        let selectedID = model.visibleSpaces[safe: model.selection]?.id
        let tileOnOwnRow = showsAdd && group.spaces.count % layout.columns == 0
        let snapEnabled = SnapModule.isEnabled

        return VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                HStack(spacing: 8) {
                    Image(systemName: "display")
                        .font(.system(size: style.type.size(9), weight: .semibold))
                        .foregroundStyle(style.tertiaryText)
                    Text(label(forDisplay: group.id, name: group.name))
                        .font(style.type.caps)
                        .foregroundStyle(style.secondaryText)
                    Spacer(minLength: 12)
                }
                .legible(style)
            }
            VStack(spacing: style.rowGap) {
                ForEach(rows, id: \.first?.id) { row in
                    HStack(spacing: style.gap) {
                        ForEach(row) { space in
                            spaceCell(for: space, aspect: aspect, cardSize: cardSize, cell: cell,
                                      isSelected: space.id == selectedID, snapEnabled: snapEnabled)
                        }
                        if showsAdd, !tileOnOwnRow, row.last?.id == group.spaces.last?.id {
                            addTile(group, cardSize: cardSize, dockHeight: dockHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                if tileOnOwnRow {
                    addTile(group, cardSize: cardSize, dockHeight: dockHeight)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    /// The "+" tile keeps a card's footprint; the dock row under it stays empty.
    private func addTile(_ group: DisplayGroup, cardSize: CGSize, dockHeight: CGFloat) -> some View {
        AddSpaceTile(displayUUID: group.id, spaceCount: group.spaces.count,
                     size: cardSize, namespace: lifecycleGrid)
            .padding(.bottom, dockHeight)
    }

    /// A desktop card, its "Layout on open" badge, its dock and its lifecycle chrome (the "×" and
    /// the layout button on the selected card). The card reports its bounds so the Arrange sheet
    /// can open from it.
    private func spaceCell(for space: SpaceRef, aspect: CGFloat, cardSize: CGSize, cell: CGSize,
                           isSelected: Bool, snapEnabled: Bool) -> some View {
        let windows = cardWindows(for: space)
        // The dock and the layouts take every window up to one past the layout limit (the card
        // draws 8): a ninth window has a layout, a tenth says "too many" instead of being left out.
        let arranged = windows.isEmpty ? windows
            : model.cardWindows(for: space, limit: OverviewDockLayouts.maxWindows + 1)
        let isCurrent = space.id == currentID(on: space.displayUUID)
        let labelHeight = SpaceCard.labelHeight(for: style)
        return VStack(spacing: 0) {
            card(for: space, aspect: aspect, windows: windows, isCurrent: isCurrent)
                .frame(width: cardSize.width, height: cardSize.height)
                .overlay(alignment: .bottomLeading) {
                    PendingLayoutBadge(space: space)
                        .padding(.leading, 8)
                        .padding(.bottom, labelHeight + 8)
                }
                .anchorPreference(key: OverviewCardBoundsKey.self, value: .bounds) { [space.id: $0] }
            OverviewSpaceDock(space: space, windows: arranged, isCurrent: isCurrent, width: cardSize.width,
                              snapEnabled: snapEnabled, iconNamespace: dockIcons)
        }
        .frame(width: cell.width, height: cell.height)
        .modifier(SpaceCardLifecycle(space: space, isSelected: isSelected, size: cell, namespace: lifecycleGrid,
                                     arrangeWindows: arranged, snapEnabled: snapEnabled))
    }

    private func card(for space: SpaceRef, aspect: CGFloat, windows: [WindowInfo], isCurrent: Bool) -> some View {
        let index = model.visibleSpaces.firstIndex(of: space)
        return SpaceCard(
            space: space,
            isCurrent: isCurrent,
            isSelected: index == model.selection,
            windows: windows,
            name: store.name(for: space),
            color: store.color(for: space),
            symbol: store.symbol(for: space),
            canvas: model.canvas(for: space),
            aspect: aspect,
            isRenaming: renaming == space.key,
            renaming: $renaming
        )
        .equatable()
        .id(space.id)
        // Dragging a card onto another swaps their contents; dragging a window thumbnail is
        // handled by the mosaic, which sits above this gesture.
        .onDrag {
            OverviewDragPayload.provider(for: OverviewDragPayload.string(for: space))
        }
        .onHover { inside in
            if inside, let index, model.selection != index { model.selection = index }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            ThemedHairline(style: style)
            HStack(spacing: 14) {
                Text(summary)
                    .font(style.type.caption)
                    .foregroundStyle(style.tertiaryText)
                    .lineLimit(1)

                Spacer(minLength: 16)

                // Fewer hints on a narrow screen instead of every label cut to "…".
                ViewThatFits(in: .horizontal) {
                    hints(compact: false).fixedSize()
                    hints(compact: true).fixedSize()
                    hint(keys: "esc", text: model.filter.isEmpty ? "close" : "clear").fixedSize()
                }
            }
            .legible(style)
            .padding(.horizontal, style.inset)
            .frame(height: max(42, style.type.size(10) + 30))
            .padding(.bottom, style.screen.safeArea.bottom)
        }
        // Only as opaque as the worst-case wallpaper needs; invisible on solid themes.
        .labelPlate(style, in: Rectangle())
        .overlay(alignment: .top) {
            OverviewFeedbackChip().offset(y: -46)
        }
    }

    private func hints(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if !compact { hint(keys: "1…0", text: "jump") }
            hint(keys: "←↑↓→", text: "select")
            hint(keys: "↵", text: "open")
            if !compact { hint(keys: "drag", text: "move window") }
            hint(keys: "esc", text: model.filter.isEmpty ? "close" : "clear")
        }
    }

    private func hint(keys: String, text: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: keys)
            Text(loc(text))
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
    }

    // MARK: - Data shaping

    private struct DisplayGroup: Identifiable {
        let id: String
        let name: String
        let spaces: [SpaceRef]
    }

    /// Selection expressed inside this panel's list, so a per-display strip highlights the right card.
    /// -1 when the selection is on another display.
    private var localSelection: Int {
        let visible = model.visibleSpaces
        guard visible.indices.contains(model.selection) else { return displayUUID == nil ? model.selection : -1 }
        return localSpaces.firstIndex(of: visible[model.selection]) ?? -1
    }

    /// Spaces of this panel's display (all of them when the panel is not per-display).
    private var localSpaces: [SpaceRef] {
        guard let displayUUID else { return model.visibleSpaces }
        return model.visibleSpaces.filter { $0.displayUUID == displayUUID }
    }

    private var groupedDisplays: [DisplayGroup] {
        let visible = localSpaces
        let displays = displayUUID.map { uuid in model.displays.filter { $0.uuid == uuid } } ?? model.displays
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

    private var forceBanner: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["ALTSPACE_UI_BANNER"] == "1"
        #else
        return false
        #endif
    }

    private func currentID(on display: String) -> CGSSpaceID? {
        model.displays.first { $0.uuid == display }?.currentSpaceID
    }

    private var currentIDOnThisDisplay: CGSSpaceID? {
        currentID(on: displayUUID ?? model.currentSpace?.displayUUID ?? "")
    }

    /// The panel that owns the keyboard focus: the active display's (chosen by `Panels` at open).
    private var isKeyDisplay: Bool {
        guard let displayUUID else { return true }
        return displayUUID == (Panels.shared.keyDisplayUUID ?? model.currentSpace?.displayUUID ?? displayUUID)
    }

    private var thisDisplayColor: Color {
        let id = currentIDOnThisDisplay
        if let space = model.spaces.first(where: { $0.id == id }) { return store.color(for: space) }
        return Store.palette[0]
    }

    private var displayLabel: String {
        if let displayUUID, let display = model.displays.first(where: { $0.uuid == displayUUID }) {
            return label(forDisplay: displayUUID, name: display.name)
        }
        return String(localized: "\(model.displays.count) displays")
    }

    /// "Display 2 · LF27T35", numbered by the global display order, not by this panel's groups.
    private func label(forDisplay uuid: String, name: String) -> String {
        guard let index = model.displays.firstIndex(where: { $0.uuid == uuid }) else {
            return Design.cleanDisplayName(name)
        }
        return String(localized: "Display \(index + 1) · \(Design.cleanDisplayName(name))")
    }

    private func displayAspect(_ uuid: String) -> CGFloat {
        guard let bounds = model.displayBounds(uuid: uuid), bounds.height > 0 else { return Design.cardAspect }
        return min(3.6, max(1.2, bounds.width / bounds.height))
    }

    private var summary: String {
        let spaces = localSpaces
        let windows = spaces.reduce(0) { $0 + model.cardWindows(for: $1).count }
        let spaceText = String(localized: "\(spaces.count) Spaces")
        let windowText = String(localized: "\(windows) windows")
        return displayUUID == nil ? "\(spaceText) · \(windowText)" : String(localized: "\(spaceText) · \(windowText) on this display")
    }

    private var emptySearch: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(style.controlFill).frame(width: style.scaled(52), height: style.scaled(52))
                Image(systemName: "magnifyingglass")
                    .font(.system(size: style.type.size(20), weight: .medium))
                    .foregroundStyle(style.tertiaryText)
            }
            Text(model.filter.isEmpty ? String(localized: "No Spaces on this display")
                                      : String(localized: "No Space here matches “\(model.filter)”"))
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
            Text(elsewhereHint)
                .font(style.type.body)
                .foregroundStyle(style.secondaryText)
            if !model.filter.isEmpty {
                SoftButton(title: "Clear search") { model.filter = "" }
                    .padding(.top, 4)
            }
        }
        .legible(style)
        .padding(.vertical, 90)
        .frame(maxWidth: .infinity)
    }

    /// When the filter matched Spaces on another display, say where they are.
    private var elsewhereHint: String {
        let others = model.visibleSpaces.filter { $0.displayUUID != displayUUID }
        guard displayUUID != nil, let first = others.first,
              let display = model.displays.first(where: { $0.uuid == first.displayUUID })
        else { return String(localized: "Try a Space name, an app or part of a window title.") }
        let count = String(localized: "\(others.count) matches")
        return String(localized: "\(count) on \(label(forDisplay: display.uuid, name: display.name)) — Return opens it.")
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

/// Picks the column count that gives the biggest cards that still fit the screen without
/// scrolling, with the display's own aspect ratio. The theme's card size caps the width
/// (`SurfaceStyle.cardWidthRange`); fitting the screen always wins over its lower bound.
struct OverviewGridLayout {
    let columns: Int
    let cardWidth: CGFloat

    init(count: Int, available: CGSize, aspect: CGFloat, labelHeight: CGFloat,
         gap: CGFloat = Design.gap, rowGap: CGFloat = Design.rowGap,
         cardWidthRange: ClosedRange<CGFloat>? = nil) {
        let count = max(1, count)
        let width = max(available.width, 320)
        let height = max(available.height, 200)
        let themeMax = cardWidthRange?.upperBound ?? .greatestFiniteMagnitude
        var best = (columns: 1, width: CGFloat(0))
        for columns in 1...min(count, 8) {
            let rows = Int(ceil(Double(count) / Double(columns)))
            let byWidth = (width - CGFloat(columns - 1) * gap) / CGFloat(columns)
            let rowHeight = (height - CGFloat(rows - 1) * rowGap) / CGFloat(rows)
            let byHeight = (rowHeight - labelHeight) * aspect
            let candidate = min(byWidth, byHeight, themeMax)
            if candidate > best.width + 0.5 { best = (columns, candidate) }
        }
        // One or two Spaces should not become a wall-sized card.
        let cap = min(width * (count == 1 ? 0.62 : 0.48), 1400, themeMax)
        columns = best.columns
        let floor = min(cardWidthRange?.lowerBound ?? 200, best.width)
        cardWidth = max(200, max(floor, min(best.width, cap)))
    }
}
