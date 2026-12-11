// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Bridge to the surface

/// Closures the grid calls instead of reaching for `LaunchpadSurface`, so the hosting view never
/// holds the singleton.
struct LaunchpadActions {
    /// `keepOpen` = ⌘↩ / "Open and Keep Launchpad Open".
    var open: (LaunchpadApp, Bool) -> Void
    var close: () -> Void
    var openSettings: () -> Void
}

// MARK: - Root view

/// The whole Launchpad: backdrop, card, search, real pages of `columns × rows` that slide
/// sideways, search results, the folder overlay and the footer.
struct LaunchpadView: View {
    @ObservedObject var model: LaunchpadModel
    let actions: LaunchpadActions

    @SurfaceTokens(.overview) private var style
    @FocusState private var searchFocused: Bool
    @FocusState private var renameFocused: Bool
    @State private var appeared: Bool

    /// `animatesEntrance: false` for offscreen renders, which never run the appear animation.
    /// The flag only seeds `appeared` once; it is not meant to change afterwards.
    init(model: LaunchpadModel, actions: LaunchpadActions, animatesEntrance: Bool = true) {
        self.model = model
        self.actions = actions
        _appeared = State(initialValue: !animatesEntrance)
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = LaunchpadGridMetrics.make(for: proxy.size, density: model.density, style: style)
            content(metrics)
                .onAppear {
                    configure(metrics)
                    searchFocused = true
                    guard !appeared else { return }
                    withAnimation(style.motion.spring(response: 0.34) ?? .easeOut(duration: 0.12)) {
                        appeared = true
                    }
                }
                .onChange(of: metrics) { _, value in configure(value) }
        }
        .ignoresSafeArea()
        .onChange(of: model.renamingFolderID) { _, id in
            if id != nil {
                DispatchQueue.main.async { renameFocused = true }
            } else {
                searchFocused = true
            }
        }
        .onChange(of: model.renamingGroupID) { _, id in
            if id != nil {
                // The header with the field may only appear after the page turned.
                DispatchQueue.main.async { renameFocused = true }
            } else if !model.isRenaming {
                searchFocused = true
            }
        }
        .onChange(of: renameFocused) { _, focused in
            // Clicking away from the name field keeps what was typed, like Finder.
            if !focused, model.isRenaming { model.commitRename() }
        }
        .onChange(of: model.openFolderID) { _, id in
            if id == nil, !model.isRenaming { searchFocused = true }
        }
    }

    private func configure(_ metrics: LaunchpadGridMetrics) {
        model.pageAnimation = style.motion.spring(response: 0.42)
        model.configure(metrics, backingScale: style.screen.backingScale)
    }

    private func content(_ m: LaunchpadGridMetrics) -> some View {
        ZStack {
            backdrop
            card(m)
                .padding(.top, style.screen.safeArea.top)
                .scaleEffect(appeared ? 1 : style.motion.scale(1.035))
                .opacity(appeared ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Backdrop

    /// The full-screen scrim. A click closes the open folder, or the Launchpad when none is open,
    /// like clicking the desktop around the classic Launchpad.
    private var backdrop: some View {
        ZStack {
            PanelSurface(style: style, accent: style.accent, includesMaterial: false)
            Color.clear.contentShape(Rectangle())
        }
        .ignoresSafeArea()
        .onTapGesture {
            if model.openFolderID != nil { model.closeFolder() } else { actions.close() }
        }
        .onDrop(of: LaunchpadDragPayload.types, delegate: LaunchpadOutsideDropDelegate(model: model))
        .accessibilityHidden(true)
    }

    // MARK: Card

    private func card(_ m: LaunchpadGridMetrics) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.panelRadius, style: .continuous)
        let shadow = style.shadow(2)
        return VStack(spacing: 0) {
            header(m)
                .frame(height: LaunchpadGridMetrics.headerHeight)
            gridArea(m)
                .frame(width: m.cardWidth, height: m.pageHeight)
                .padding(.top, LaunchpadGridMetrics.headerGap)
            footer(m)
                .frame(height: LaunchpadGridMetrics.footerHeight)
                .padding(.top, LaunchpadGridMetrics.footerGap)
                .padding(.horizontal, m.sideInset)
        }
        .padding(.vertical, LaunchpadGridMetrics.verticalPadding)
        .frame(width: m.cardWidth, height: m.cardHeight)
        .background {
            ZStack {
                // A floor under the theme: the grid must stay readable over a white window even
                // when the person picked a very translucent theme.
                (style.isDark ? Color.black.opacity(0.55) : Color.white.opacity(0.72))
                PanelSurface(style: style, accent: style.accent, includesMaterial: false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(style.border, lineWidth: style.borderWidth))
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
        .contentShape(shape)
    }

    // MARK: Header

    private func header(_ m: LaunchpadGridMetrics) -> some View {
        HStack(spacing: 10) {
            searchField(m)
            optionsButton
        }
        .frame(maxWidth: .infinity)
    }

    private func searchField(_ m: LaunchpadGridMetrics) -> some View {
        HStack(spacing: 8) {
            IconView(.search, size: style.type.size(12), weight: .semibold, color: style.secondaryText)
            TextField("Search apps", text: $model.query)
                .textFieldStyle(.plain)
                .font(style.type.font(14))
                .foregroundStyle(style.primaryText)
                .focused($searchFocused)
                .accessibilityLabel("Search apps")
            if !model.query.isEmpty {
                Button {
                    model.clearQuery()
                    searchFocused = true
                } label: {
                    IconView(.clear, size: style.type.size(12), weight: .semibold, color: style.tertiaryText)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13)
        .frame(width: m.searchWidth, height: 34)
        .background(Capsule().fill(style.controlFill))
        .overlay(Capsule().strokeBorder(searchFocused ? style.accent.opacity(0.7) : style.border.opacity(0.65),
                                        lineWidth: searchFocused ? 1.5 : 1))
    }

    private var optionsButton: some View {
        Menu {
            optionsMenu
        } label: {
            IconView(.more, size: 13, weight: .semibold, color: style.secondaryText)
                .frame(width: 34, height: 34)
                .background(Circle().fill(style.controlFill))
                .overlay(Circle().strokeBorder(style.border.opacity(0.65), lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Launchpad options")
        .accessibilityLabel("Launchpad options")
    }

    /// Switching the arrangement or the layout cross-fades the grid (a plain fade under Reduce
    /// Motion).
    private var modeAnimation: Animation {
        style.motion.spring(response: 0.36) ?? style.motion.ease(0.12)
    }

    private var arrangementBinding: Binding<LaunchpadArrangement> {
        Binding(get: { model.arrangement },
                set: { value in withAnimation(modeAnimation) { model.setArrangement(value) } })
    }

    private var layoutBinding: Binding<LaunchpadLayoutStyle> {
        Binding(get: { model.layoutStyle },
                set: { value in withAnimation(modeAnimation) { model.setLayoutStyle(value) } })
    }

    @ViewBuilder
    private var optionsMenu: some View {
        Picker("Arrange By", selection: arrangementBinding) {
            ForEach(LaunchpadArrangement.allCases) { arrangement in
                Label(arrangement.title, systemImage: arrangement.symbol).tag(arrangement)
            }
        }
        Picker("Layout", selection: layoutBinding) {
            ForEach(LaunchpadLayoutStyle.allCases) { style in
                Label(style.title, systemImage: style.symbol).tag(style)
            }
        }
        if model.arrangement == .groups {
            Button("New Group…") { model.createGroup(rename: true) }
        }
        Divider()
        Toggle("Show Background Apps", isOn: Binding(
            get: { model.showsAgents },
            set: { model.setShowsAgents($0) }
        ))
        Picker("Density", selection: Binding(
            get: { model.density },
            set: { model.setDensity($0) }
        )) {
            ForEach(LaunchpadDensity.allCases) { density in
                Text(density.title).tag(density)
            }
        }
        let hiddenApps = model.hiddenApps
        if !hiddenApps.isEmpty {
            Menu("Hidden Apps (\(hiddenApps.count))") {
                ForEach(hiddenApps) { app in
                    Button("Show “\(app.name)”") { model.unhide(app.bundleID) }
                }
                Divider()
                Button("Show All") { model.unhideAll() }
            }
        }
        Divider()
        Button("Launchpad Settings…") { actions.openSettings() }
    }

    // MARK: Grid area

    private var folderOpen: Bool { model.openFolderID != nil }

    private func gridArea(_ m: LaunchpadGridMetrics) -> some View {
        ZStack {
            if model.isSearching {
                searchResults(m)
            } else {
                topLevel(m)
                    .blur(radius: folderOpen ? 10 : 0)
                    .opacity(folderOpen ? 0.28 : 1)
                    .allowsHitTesting(!folderOpen)
                    .accessibilityHidden(folderOpen)
                if !folderOpen, !model.isScrollLayout {
                    pageEdges(m)
                }
                if showsEmptyState {
                    emptyState
                }
            }
            if folderOpen {
                folderLayer(m)
            }
        }
        .frame(width: m.cardWidth, height: m.pageHeight)
        .clipped()
        .animation(style.motion.spring(response: 0.3) ?? style.motion.ease(0.14), value: model.openFolderID)
    }

    /// Nothing to show — but empty groups still draw their headers (they are drop targets).
    private var showsEmptyState: Bool {
        model.displayCells.isEmpty && !(model.arrangement == .groups && !model.sections.isEmpty)
    }

    /// The arrangement and layout as one identity: a switch rebuilds (and cross-fades) the grid.
    private var modeKey: String { "\(model.arrangement.rawValue).\(model.layoutStyle.rawValue)" }

    private func topLevel(_ m: LaunchpadGridMetrics) -> some View {
        Group {
            if model.isScrollLayout {
                scrollGrid(m)
            } else {
                pager(m)
            }
        }
        .id(modeKey)
        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: style.motion.scale(0.985))),
                                removal: .opacity))
    }

    // MARK: Pages

    private func gridColumns(_ m: LaunchpadGridMetrics, count: Int) -> [GridItem] {
        Array(repeating: GridItem(.fixed(m.cellWidth), spacing: m.columnGap, alignment: .top), count: count)
    }

    private func pager(_ m: LaunchpadGridMetrics) -> some View {
        LaunchpadPager(swipe: model.swipe,
                       baseOffset: m.sideInset - CGFloat(model.page) * m.pageStride) {
            HStack(alignment: .top, spacing: m.sideInset * 2) {
                ForEach(0..<model.pageCount, id: \.self) { index in
                    pageView(index, m)
                }
            }
            .fixedSize()
        }
        .frame(width: m.cardWidth, height: m.pageHeight, alignment: .topLeading)
    }

    private func pageView(_ index: Int, _ m: LaunchpadGridMetrics) -> some View {
        Group {
            // Only the visible page and its neighbours carry cells; the rest are empty frames
            // until the person gets near them.
            if abs(index - model.page) <= 1, let rows = model.plan.pages[safe: index] {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        planRow(row, m: m, pinned: false)
                    }
                }
            } else {
                Color.clear
            }
        }
        .frame(width: m.pageWidth, height: m.pageHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onDrop(of: LaunchpadDragPayload.types, delegate: LaunchpadPageDropDelegate(model: model, page: index))
        .contextMenu { optionsMenu }
    }

    /// One row of the plan: a section header, or a row of cells (`m.columns` wide at most).
    @ViewBuilder
    private func planRow(_ row: LaunchpadPlan.Row, m: LaunchpadGridMetrics, pinned: Bool) -> some View {
        switch row.kind {
        case .header(let continued):
            if let section = model.sections[safe: row.section] {
                sectionHeader(section, continued: continued, pinned: pinned)
                    .frame(width: m.pageWidth)
                    .padding(.bottom, LaunchpadGridMetrics.sectionHeaderGap)
            }
        case .cells(let start, let count):
            let end = min(start + count, model.displayCells.count)
            HStack(alignment: .top, spacing: m.columnGap) {
                if start < end {
                    ForEach(Array(zip(start..<end, model.displayCells[start..<end])), id: \.1.id) { index, cell in
                        cellView(cell, index: index, m: m, context: .page)
                    }
                }
            }
            .frame(width: m.pageWidth, height: m.cellHeight, alignment: .topLeading)
            .padding(.bottom, m.rowGap)
        }
    }

    private func sectionHeader(_ section: LaunchpadSection, continued: Bool, pinned: Bool) -> some View {
        let groupID = section.groupID
        let renaming = !continued && groupID != nil && model.renamingGroupID == groupID
        return LaunchpadSectionHeader(
            title: section.title,
            count: section.cells.count,
            continued: continued,
            highlighted: model.isDragging && model.dropSectionID == section.id,
            showsDropHint: section.cells.isEmpty && groupID != nil,
            pinned: pinned,
            renameDraft: renaming ? $model.renameDraft : nil,
            renameFocus: $renameFocused,
            onCommitRename: { model.commitRename() })
        .modifier(LaunchpadSectionDrop(model: model, sectionID: section.id, enabled: section.acceptsAppDrop))
        .contextMenu { sectionMenu(section) }
    }

    @ViewBuilder
    private func sectionMenu(_ section: LaunchpadSection) -> some View {
        if let groupID = section.groupID {
            Button("Rename…") { model.beginRename(groupID: groupID) }
            Button("Move Up") { model.moveGroup(groupID, by: -1) }
                .disabled(model.groups.first?.id == groupID)
            Button("Move Down") { model.moveGroup(groupID, by: 1) }
                .disabled(model.groups.last?.id == groupID)
            Divider()
            Button("Delete Group", role: .destructive) { model.deleteGroup(groupID) }
            Divider()
        }
        if model.arrangement == .groups {
            Button("New Group…") { model.createGroup(rename: true) }
            Divider()
        }
        optionsMenu
    }

    // MARK: Scroll layout

    /// One continuous vertical list: pinned section headers, the section index on the trailing
    /// edge (sectioned arrangements), the keyboard highlight kept in view.
    private func scrollGrid(_ m: LaunchpadGridMetrics) -> some View {
        let showsIndex = model.arrangement.isSectioned && model.indexEntries.count > 1
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: !showsIndex) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                        Section {
                            ForEach(model.plan.sectionRows[safe: index] ?? []) { row in
                                planRow(row, m: m, pinned: false)
                            }
                        } header: {
                            if section.showsHeader {
                                sectionHeader(section, continued: false, pinned: true)
                                    // Its backing reaches a little past the columns; the
                                    // reported width stays the grid's.
                                    .frame(width: m.pageWidth + 20)
                                    .padding(.horizontal, -10)
                                    .padding(.bottom, LaunchpadGridMetrics.sectionHeaderGap)
                            }
                        }
                    }
                }
                .padding(.horizontal, m.sideInset)
                .padding(.vertical, 4)
            }
            .frame(width: m.cardWidth, height: m.pageHeight)
            .modifier(LaunchpadScrollOffsetReader(model: model))
            .overlay(alignment: .trailing) {
                if showsIndex {
                    LaunchpadScrubber(entries: model.indexEntries,
                                      letters: model.arrangement == .alphabetical,
                                      current: model.showsSelection ? model.plan.section(ofCell: model.selection) : nil,
                                      onJump: { model.jump(toSection: $0) })
                        .frame(width: m.sideInset + 140, height: m.pageHeight)
                        .padding(.trailing, 6)
                }
            }
            .onDrop(of: LaunchpadDragPayload.types, delegate: LaunchpadPageDropDelegate(model: model, page: 0))
            .contextMenu { optionsMenu }
            .onChange(of: model.scrollTarget) { _, target in
                guard let target else { return }
                scroll(proxy, to: target)
            }
            .onAppear {
                guard let target = model.scrollTarget else { return }
                DispatchQueue.main.async { proxy.scrollTo(target.id, anchor: target.top ? .top : nil) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to target: LaunchpadScrollTarget) {
        withAnimation(style.motion.spring(response: 0.3) ?? style.motion.ease(0.1)) {
            proxy.scrollTo(target.id, anchor: target.top ? .top : nil)
        }
    }

    /// Page arrows, and while dragging the hold-to-turn edges. They live in the card's side
    /// insets, so they never cover the first or last column.
    private func pageEdges(_ m: LaunchpadGridMetrics) -> some View {
        HStack(spacing: 0) {
            pageEdge(-1, m)
            Spacer(minLength: 0)
            pageEdge(1, m)
        }
        .frame(width: m.cardWidth, height: m.pageHeight)
    }

    private func pageEdge(_ direction: Int, _ m: LaunchpadGridMetrics) -> some View {
        let available = direction < 0 ? model.page > 0 : model.page < model.pageCount - 1
        let active = model.flipEdge == direction
        let glow = active ? 0.30 : (model.isDragging && available ? 0.10 : 0)
        return ZStack {
            RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                .fill(LinearGradient(colors: [style.accent.opacity(glow), .clear],
                                     startPoint: direction < 0 ? .leading : .trailing,
                                     endPoint: direction < 0 ? .trailing : .leading))
                .padding(.vertical, 6)
            if available {
                LaunchpadPageArrow(direction: direction, highlighted: active) {
                    model.goToPage(model.page + direction)
                }
            }
        }
        .frame(width: m.sideInset, height: m.pageHeight)
        .contentShape(Rectangle())
        .onDrop(of: LaunchpadDragPayload.types,
                delegate: LaunchpadEdgeDropDelegate(model: model, direction: direction))
        .animation(style.motion.ease(0.12), value: active)
    }

    // MARK: Search results

    private func searchResults(_ m: LaunchpadGridMetrics) -> some View {
        let cells = model.searchCells
        return Group {
            if cells.isEmpty {
                emptyState
            } else {
                LaunchpadFlatGrid(cells: cells, columns: gridColumns(m, count: m.columns), metrics: m,
                                  maxRows: m.rows, selection: model.selection) { cell, index in
                    cellView(cell, index: index, m: m, context: .search)
                }
            }
        }
        .frame(width: m.cardWidth, height: m.pageHeight, alignment: .top)
    }

    // MARK: Folder overlay

    private func folderLayer(_ m: LaunchpadGridMetrics) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.closeFolder() }
                .onDrop(of: LaunchpadDragPayload.types, delegate: LaunchpadOutsideDropDelegate(model: model))
                .accessibilityHidden(true)
            folderPanel(m)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }

    private func folderPanel(_ m: LaunchpadGridMetrics) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(24), style: .continuous)
        let count = model.folderColumns
        let shadow = style.shadow(2)
        return VStack(spacing: 14) {
            folderTitle
            LaunchpadFlatGrid(cells: model.folderCells, columns: gridColumns(m, count: count), metrics: m,
                              maxRows: max(1, m.rows - 1), selection: model.selection) { cell, index in
                cellView(cell, index: index, m: m, context: .folder)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(minWidth: 380)
        .background(shape.fill(style.opaqueBackground.opacity(style.isDark ? 0.90 : 0.94)))
        .overlay(shape.strokeBorder(style.border, lineWidth: max(1, style.borderWidth)))
        .clipShape(shape)
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
        .contentShape(shape)
        .onDrop(of: LaunchpadDragPayload.types, delegate: LaunchpadPageDropDelegate(model: model, page: 0))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("\(model.openFolderName) folder")
    }

    @ViewBuilder
    private var folderTitle: some View {
        if model.isRenaming {
            TextField("Folder name", text: $model.renameDraft)
                .textFieldStyle(.plain)
                .font(style.type.font(20, .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(style.primaryText)
                .focused($renameFocused)
                .onSubmit { model.commitRename() }
                .frame(width: 300, height: 36)
                .background(RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
                    .fill(style.controlFill))
                .overlay(RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
                    .strokeBorder(style.accent.opacity(0.8), lineWidth: 1.5))
                .accessibilityLabel("Folder name")
        } else {
            Button {
                if let id = model.openFolderID { model.beginRename(folderID: id) }
            } label: {
                Text(model.openFolderName)
                    .font(style.type.font(20, .semibold))
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Rename folder")
            .accessibilityHint("Renames the folder")
        }
    }

    // MARK: Cells

    private func cellView(_ cell: LaunchpadCell, index: Int, m: LaunchpadGridMetrics,
                          context: LaunchpadCellContext) -> some View {
        let live: Bool
        switch context {
        case .page: live = !folderOpen && !model.isSearching
        case .folder: live = folderOpen
        case .search: live = model.isSearching && !folderOpen
        }
        let isSelected = live && !model.isDragging && (model.showsSelection || model.isSearching)
            && model.selection == index
        let dropMode = model.dropTarget?.cellID == cell.id ? model.dropTarget?.mode : nil
        let icon = cell.app.flatMap { LaunchpadIcons.cached($0.bundleID) }
        let childIcons = cell.children.prefix(9).map { LaunchpadIcons.cached($0) }

        return LaunchpadCellView(cell: cell, metrics: m, icon: icon, childIcons: childIcons,
                                 isSelected: isSelected, isDragged: model.draggingID == cell.id,
                                 dropMode: dropMode)
            .contentShape(Rectangle())
            .onTapGesture { activate(cell) }
            .modifier(LaunchpadCellDragDrop(model: model, cell: cell,
                                            enabled: context != .search && (context == .folder || model.allowsDrag),
                                            preview: LaunchpadDragPreview(cell: cell, icon: icon,
                                                                          childIcons: childIcons,
                                                                          size: m.iconSize)))
            .contextMenu { cellMenu(cell, context: context) }
            .help(cell.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(cell.isFolder ? String(localized: "\(cell.title), folder, \(cell.children.count) apps") : cell.title)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityHint(cell.isFolder ? String(localized: "Opens the folder") : String(localized: "Opens the app"))
            .accessibilityAction { activate(cell) }
            .accessibilityActions {
                if let app = cell.app {
                    Button("Open and Keep Launchpad Open") { actions.open(app, true) }
                }
            }
    }

    private func activate(_ cell: LaunchpadCell) {
        if case .openApp(let app) = model.activate(cell) {
            actions.open(app, false)
        }
    }

    @ViewBuilder
    private func cellMenu(_ cell: LaunchpadCell, context: LaunchpadCellContext) -> some View {
        if let app = cell.app {
            Button("Open") { actions.open(app, false) }
            Button("Open and Keep Launchpad Open") { actions.open(app, true) }
            Button("Show in Finder") {
                actions.close()
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            }
            Divider()
            if model.arrangement != .manual {
                groupMenu(app)
            }
            if context == .folder, let folderID = model.openFolderID {
                Button("Remove from Folder") { model.removeFromFolder(app.bundleID, folderID: folderID) }
            } else if context == .page, model.arrangement == .manual {
                Menu("Add to Folder") {
                    ForEach(model.folderChoices, id: \.id) { choice in
                        Button(choice.name) { model.add(app.bundleID, toFolder: choice.id) }
                    }
                    if !model.folderChoices.isEmpty { Divider() }
                    Button("New Folder") { model.makeFolder(with: app.bundleID) }
                }
            } else if context == .search, let owner = model.folderID(containing: app.bundleID) {
                Button("Remove from Folder") { model.removeFromFolder(app.bundleID, folderID: owner) }
            }
            Button("Hide") { model.hide(app.bundleID) }
        } else if let folderID = cell.folderID {
            Button("Open") { model.openFolder(id: folderID) }
            Button("Rename…") { model.beginRename(folderID: folderID) }
            Button("Ungroup") { model.dissolveFolder(id: folderID) }
        }
    }

    /// "Move to Group ▸": the groups (a check on the app's own), out of its group, a new one.
    @ViewBuilder
    private func groupMenu(_ app: LaunchpadApp) -> some View {
        let current = model.groupID(of: app.bundleID)
        Menu("Move to Group") {
            ForEach(model.groups) { group in
                Toggle(group.name, isOn: Binding(
                    get: { current == group.id },
                    set: { _ in model.assign(app.bundleID, toGroup: group.id) }))
            }
            if !model.groups.isEmpty { Divider() }
            if current != nil {
                Button("Remove from Group") { model.assign(app.bundleID, toGroup: nil) }
            }
            Button("New Group…") {
                if model.arrangement != .groups { model.setArrangement(.groups) }
                model.createGroup(with: app.bundleID, rename: true)
            }
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            if model.scanning, model.apps.isEmpty {
                ProgressView().controlSize(.small)
                Text("Loading apps…")
                    .font(style.type.emphasis)
                    .foregroundStyle(style.secondaryText)
            } else if model.isSearching {
                IconView(.search, size: 24, weight: .regular, color: style.tertiaryText)
                Text("No apps match “\(model.query.trimmingCharacters(in: .whitespaces))”")
                    .font(style.type.title)
                    .foregroundStyle(style.secondaryText)
                let hiddenMatches = model.hiddenMatches
                if !hiddenMatches.isEmpty {
                    pillButton(hiddenMatches.count == 1
                               ? String(localized: "Show the hidden app “\(hiddenMatches[0].name)”")
                               : String(localized: "Show \(hiddenMatches.count) hidden apps that match")) {
                        model.unhide(hiddenMatches.map(\.bundleID))
                    }
                }
                if model.backgroundMatchCount > 0 {
                    pillButton(String(localized: "Include \(model.backgroundMatchCount) background apps")) {
                        model.setShowsAgents(true)
                    }
                }
            } else {
                IconView(.modules, size: 24, weight: .regular, color: style.tertiaryText)
                Text(model.hidden.isEmpty ? String(localized: "No apps found") : String(localized: "Every app is hidden"))
                    .font(style.type.title)
                    .foregroundStyle(style.secondaryText)
                if !model.hidden.isEmpty {
                    pillButton(String(localized: "Show All Hidden Apps")) { model.unhideAll() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(style.type.font(12, .medium))
                .foregroundStyle(style.primaryText)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(Capsule().fill(style.controlFill))
                .overlay(Capsule().strokeBorder(style.border.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Footer

    /// Sectioned Pages: a row of letters / section chips takes the place of the page dots.
    private var showsJumpBar: Bool {
        !model.isSearching && !model.isScrollLayout && model.arrangement.isSectioned && model.indexEntries.count > 1
    }

    private var showsDots: Bool {
        model.pageCount > 1 && !model.isSearching && !model.isScrollLayout && !showsJumpBar
    }

    private func footer(_ m: LaunchpadGridMetrics) -> some View {
        let letters = model.arrangement == .alphabetical
        let available = m.cardWidth - m.sideInset * 2
        let barWidth = showsJumpBar
            // At most about half the footer, so the hint on the left stays readable; chips that
            // do not fit scroll sideways.
            ? min(LaunchpadJumpBar.idealWidth(for: model.indexEntries, letters: letters), max(160, (available * 0.52).rounded()))
            : 0
        let dotsWidth = showsDots ? CGFloat(model.pageCount) * 24 + 18 : barWidth
        let hintWidth = max(120, (available - dotsWidth) / 2 - 12)
        return ZStack {
            HStack(spacing: 10) {
                Text(hint)
                    .font(.system(size: m.hintSize))
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: hintWidth, alignment: .leading)
                Spacer(minLength: 8)
                if let status {
                    Text(status)
                        .font(.system(size: m.hintSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(style.secondaryText)
                        .fixedSize()
                }
            }
            if showsDots {
                pageDots
                    .opacity(folderOpen ? 0.3 : 1)
                    .allowsHitTesting(!folderOpen)
            } else if showsJumpBar {
                LaunchpadJumpBar(entries: model.indexEntries, letters: letters,
                                 highlighted: model.sectionsOnCurrentPage, width: barWidth,
                                 onJump: { model.jump(toSection: $0) })
                    .opacity(folderOpen ? 0.3 : 1)
                    .allowsHitTesting(!folderOpen)
            }
        }
    }

    private var status: String? {
        if model.isSearching {
            let count = model.searchCells.count
            return String(localized: "\(count) results")
        }
        if model.isScrollLayout {
            let count = model.displayCells.count
            return count > 0 ? String(localized: "\(count) apps") : nil
        }
        if model.pageCount > 1 { return String(localized: "\(model.page + 1) of \(model.pageCount)") }
        return nil
    }

    private var pageDots: some View {
        HStack(spacing: 2) {
            ForEach(0..<model.pageCount, id: \.self) { index in
                let current = index == model.page
                Button {
                    model.goToPage(index)
                } label: {
                    Capsule()
                        .fill(current ? style.primaryText.opacity(0.9) : style.secondaryText.opacity(0.45))
                        .frame(width: current ? 18 : 7, height: 7)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Page \(index + 1)")
                .accessibilityLabel("Page \(index + 1) of \(model.pageCount)")
                .accessibilityAddTraits(current ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .animation(style.motion.ease(0.16), value: model.page)
    }

    /// Every key named here is handled by `LaunchpadSurface.handleKey`.
    private var hint: String {
        if model.isDragging, model.arrangement == .groups, !folderOpen {
            return String(localized: "Drop on a group or its header to move the app there")
        }
        if model.isDragging, model.isScrollLayout, !folderOpen {
            return String(localized: "Hold over an app to make a folder  ·  ⌥ reorders only")
        }
        if model.isDragging {
            if folderOpen { return String(localized: "Drop between apps to reorder  ·  Hold outside the folder to take the app out") }
            return String(localized: "Hold over an app to make a folder  ·  ⌥ reorders only  ·  Hold at a side edge to turn the page")
        }
        if folderOpen {
            if model.isRenaming { return String(localized: "↩ saves the name  ·  Esc cancels") }
            return String(localized: "Esc closes the folder  ·  Click the name to rename  ·  Drag an app out to remove it")
        }
        if model.isSearching {
            return String(localized: "↑↓←→ select  ·  ↩ opens  ·  ⌘↩ keeps Launchpad open  ·  Esc clears")
        }
        if model.isScrollLayout, model.arrangement.isSectioned {
            return String(localized: "Type to search  ·  Arrows select  ·  ↩ opens  ·  Click or drag the index to jump")
        }
        if model.isScrollLayout {
            return String(localized: "Type to search  ·  Arrows select  ·  ↩ opens  ·  Scroll for more")
        }
        if model.pageCount > 1 {
            return String(localized: "Type to search  ·  Arrows select  ·  ⌘← ⌘→ or scroll to turn pages  ·  ↩ opens")
        }
        return String(localized: "Type to search  ·  Arrows select  ·  ↩ opens  ·  Drag an app onto another to make a folder")
    }
}

// MARK: - Pieces

enum LaunchpadCellContext: Equatable { case page, folder, search }

/// Applies the page offset plus the live swipe offset. Only this view observes the swipe, so a
/// trackpad gesture re-renders one `offset`, not the cells.
private struct LaunchpadPager<Content: View>: View {
    @ObservedObject var swipe: LaunchpadSwipe
    let baseOffset: CGFloat
    let content: Content

    init(swipe: LaunchpadSwipe, baseOffset: CGFloat, @ViewBuilder content: () -> Content) {
        self.swipe = swipe
        self.baseOffset = baseOffset
        self.content = content()
    }

    var body: some View {
        content.offset(x: baseOffset + swipe.offset)
    }
}

/// A grid that is not paged (search results, an open folder). It scrolls vertically only when
/// it has more rows than fit, and keeps the keyboard selection in view.
private struct LaunchpadFlatGrid<Cell: View>: View {
    let cells: [LaunchpadCell]
    let columns: [GridItem]
    let metrics: LaunchpadGridMetrics
    let maxRows: Int
    let selection: Int
    @ViewBuilder let cell: (LaunchpadCell, Int) -> Cell

    var body: some View {
        let count = columns.count
        let rowsNeeded = max(1, (cells.count + count - 1) / count)
        let width = CGFloat(count) * metrics.cellWidth + CGFloat(count - 1) * metrics.columnGap
        let grid = LazyVGrid(columns: columns, alignment: .leading, spacing: metrics.rowGap) {
            ForEach(Array(cells.enumerated()), id: \.element.id) { index, item in
                cell(item, index)
            }
        }
        .frame(width: width, alignment: .leading)

        if rowsNeeded <= maxRows {
            grid
        } else {
            let height = CGFloat(maxRows) * metrics.cellHeight + CGFloat(maxRows - 1) * metrics.rowGap
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    grid.padding(.vertical, 2)
                }
                .frame(width: width + 16, height: height)
                .onChange(of: selection) { _, value in
                    guard cells.indices.contains(value) else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(cells[value].id) }
                }
            }
        }
    }
}

/// Drag source (apps and folders; not search results) and drop target for one cell.
private struct LaunchpadCellDragDrop<Preview: View>: ViewModifier {
    let model: LaunchpadModel
    let cell: LaunchpadCell
    let enabled: Bool
    let preview: Preview

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag {
                    model.beginDrag(cell)
                    return LaunchpadDragPayload.provider(for: cell.id)
                } preview: {
                    preview
                }
                .onDrop(of: LaunchpadDragPayload.types,
                        delegate: LaunchpadCellDropDelegate(model: model, cell: cell))
        } else {
            content
        }
    }
}

/// Tells the model how far the Scroll layout is scrolled (macOS 15+; older systems start the
/// keyboard highlight at the first app instead of the first visible one).
private struct LaunchpadScrollOffsetReader: ViewModifier {
    let model: LaunchpadModel

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, value in
                model.scrollOffset = max(0, value - 4)
            }
        } else {
            content
        }
    }
}

/// A section header that takes app drops (My Groups); a plain header otherwise.
private struct LaunchpadSectionDrop: ViewModifier {
    let model: LaunchpadModel
    let sectionID: String
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: LaunchpadDragPayload.types,
                           delegate: LaunchpadSectionDropDelegate(model: model, sectionID: sectionID))
        } else {
            content
        }
    }
}

/// What follows the pointer: the icon alone, at the size it has in the grid.
private struct LaunchpadDragPreview: View {
    let cell: LaunchpadCell
    let icon: NSImage?
    let childIcons: [NSImage?]
    let size: CGFloat

    @SurfaceTokens(.overview) private var style

    var body: some View {
        Group {
            if cell.isFolder {
                LaunchpadFolderIcon(icons: childIcons, size: size, style: style)
            } else {
                LaunchpadIconImage(image: icon, size: size, style: style)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct LaunchpadPageArrow: View {
    let direction: Int
    let highlighted: Bool
    let action: () -> Void

    @SurfaceTokens(.overview) private var style
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(style.secondaryText)
                .frame(width: 32, height: 32)
                .background(Circle().fill(style.controlFill))
                .overlay(Circle().strokeBorder(style.border.opacity(0.6), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(hovering || highlighted ? 1 : 0.6)
        .onHover { hovering = $0 }
        .help(direction < 0 ? String(localized: "Previous page") : String(localized: "Next page"))
        .accessibilityLabel(direction < 0 ? String(localized: "Previous page") : String(localized: "Next page"))
    }
}

// MARK: - Cells

private struct LaunchpadCellView: View {
    let cell: LaunchpadCell
    let metrics: LaunchpadGridMetrics
    let icon: NSImage?
    let childIcons: [NSImage?]
    let isSelected: Bool
    let isDragged: Bool
    let dropMode: LaunchpadDropTarget.Mode?

    @SurfaceTokens(.overview) private var style
    @State private var hovering = false

    var body: some View {
        let size = metrics.iconSize
        let line = (metrics.labelSize * 1.24).rounded(.up)
        let into = dropMode == .into
        VStack(spacing: 8) {
            Group {
                if cell.isFolder {
                    LaunchpadFolderIcon(icons: childIcons, size: size, style: style)
                } else {
                    LaunchpadIconImage(image: icon, size: size, style: style)
                }
            }
            .frame(width: size, height: size)
            .overlay {
                if into {
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .strokeBorder(style.accent, lineWidth: 3)
                        .padding(-6)
                }
            }
            .scaleEffect(into ? style.motion.scale(1.08) : 1)
            .shadow(color: .black.opacity(style.isDark ? 0.30 : 0.18), radius: 5, y: 3)

            Text(cell.title)
                .font(.system(size: metrics.labelSize, weight: .medium))
                .foregroundStyle(style.primaryText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: metrics.cellWidth - 6, height: line * 2, alignment: .top)
                .legible(style)
        }
        .padding(.top, 3)
        .frame(width: metrics.cellWidth, height: metrics.cellHeight, alignment: .top)
        .background(highlight)
        .opacity(isDragged ? 0.35 : 1)
        .overlay(alignment: .topLeading) {
            if dropMode == .before {
                // Insertion bar in the gutter before this cell: "lands here".
                Capsule()
                    .fill(style.accent)
                    .frame(width: 4, height: size)
                    .offset(x: -(metrics.columnGap / 2) - 2, y: 3)
                    .shadow(color: style.accent.opacity(0.5), radius: 4)
            }
        }
        .animation(style.motion.spring(response: 0.24) ?? style.motion.ease(0.1), value: dropMode)
        .animation(style.motion.ease(0.12), value: isDragged)
        .onHover { hovering = $0 }
    }

    private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
        return shape
            .fill(isSelected ? style.selectedFill : (hovering ? style.hoverFill : Color.clear))
            .overlay(shape.strokeBorder(isSelected ? style.accent.opacity(0.75) : .clear, lineWidth: 1.5))
    }
}

/// An app icon, or a soft tile while its bitmap is still being rasterised.
private struct LaunchpadIconImage: View {
    let image: NSImage?
    let size: CGFloat
    let style: SurfaceStyle

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 0.94, height: size * 0.94)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(style.controlFill)
                .padding(size * 0.08)
                .frame(width: size, height: size)
        }
    }
}

/// The current app icons, 3×3, on a rounded tile drawn with the theme's fill and border tokens,
/// so it reads as a folder on a light theme as well as on a dark one.
struct LaunchpadFolderIcon: View {
    let icons: [NSImage?]
    let size: CGFloat
    let style: SurfaceStyle

    var body: some View {
        // The 3×3 grid used to reach into the rounded corners, which clipped the corner icons.
        // A wider margin (and a slightly smaller mini icon) keeps every icon whole and gives the
        // square the breathing room it needs at any size.
        let mini = (size * 0.20).rounded()
        let gap = (size * 0.06).rounded()
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        ZStack {
            shape.fill(style.selectedFill)
            shape.strokeBorder(style.foreground.opacity(style.isDark ? 0.18 : 0.14), lineWidth: 1)
            Grid(horizontalSpacing: gap, verticalSpacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let index = row * 3 + column
                            if index < icons.count {
                                LaunchpadIconImage(image: icons[index], size: mini, style: style)
                            } else {
                                Color.clear.frame(width: mini, height: mini)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
    }
}
