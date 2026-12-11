// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Grid cells

/// What one cell of the grid draws. Cells are derived from the layout (and cached until it
/// changes), so a folder's children always follow its saved order.
struct LaunchpadCell: Identifiable, Equatable {
    enum Content: Equatable {
        case app(LaunchpadApp)
        case folder(id: String)
    }

    /// Bundle id for an app, `folder:<id>` for a folder (`LaunchpadItem.cellID`).
    let id: String
    let content: Content
    let title: String
    /// Visible bundle ids inside a folder cell, in the folder's order.
    let children: [String]

    var app: LaunchpadApp? {
        if case .app(let app) = content { return app }
        return nil
    }

    var folderID: String? {
        if case .folder(let id) = content { return id }
        return nil
    }

    var isFolder: Bool { folderID != nil }
}

/// What a drop on the hovered cell will do, shown live while dragging.
struct LaunchpadDropTarget: Equatable {
    enum Mode: Equatable {
        /// Reorder: the dragged item lands before this cell (insertion bar).
        case before
        /// Folder: merge with this app, or add to this folder (ring + lift).
        case into
    }

    let cellID: String
    var mode: Mode
}

/// Where the Scroll layout should scroll next (a row or a section). `nonce` makes a repeated jump
/// to the same place still fire `onChange`.
struct LaunchpadScrollTarget: Equatable {
    let id: String
    /// true = the target's top edge at the top; false = the least scrolling that shows it.
    let top: Bool
    let nonce: Int
}

/// The horizontal pager offset while a trackpad swipe is in flight. Its own object so the 60–120
/// updates a second re-render only the pager's offset, not every cell.
final class LaunchpadSwipe: ObservableObject {
    @Published var offset: CGFloat = 0
}

// MARK: - Model

/// The Launchpad's state: installed apps, the saved layout, folders, hidden apps, search, pages,
/// selection and drag. One instance lives as long as `LaunchpadSurface`, so reopening is instant,
/// the 60 s catalog cache survives between shows and the last page is remembered.
final class LaunchpadModel: ObservableObject {
    // Catalog
    @Published private(set) var apps: [String: LaunchpadApp] = [:] { didSet { rebuild() } }
    @Published private(set) var scanning = false
    /// Bumped when a batch of icons finished rasterising, so cells pick them up.
    @Published private(set) var iconGeneration = 0
    private var lastScan: Date?
    private var scanGeneration = 0

    // Layout (persisted)
    @Published private(set) var items: [LaunchpadItem] = [] { didSet { rebuild() } }
    @Published private(set) var hidden: Set<String> = [] { didSet { rebuild() } }
    /// "My Groups", saved with the layout.
    @Published private(set) var groups: [LaunchpadGroup] = [] { didSet { rebuild() } }

    // Preferences
    private static let agentsKey = "modules.launchpad.showAgents"
    @Published private(set) var showsAgents: Bool =
        UserDefaults.standard.object(forKey: LaunchpadModel.agentsKey) as? Bool ?? false { didSet { rebuild() } }
    @Published private(set) var density: LaunchpadDensity = .current
    @Published private(set) var arrangement: LaunchpadArrangement = .current { didSet { rebuild() } }
    @Published private(set) var layoutStyle: LaunchpadLayoutStyle = .current { didSet { rebuildPlan() } }

    // Derived (recomputed by `rebuild`, never in a view body)
    /// The Manual layout's top level: apps and folders in the saved order.
    private(set) var rootCells: [LaunchpadCell] = []
    private(set) var searchCells: [LaunchpadCell] = []
    /// What the grid shows, section by section (Manual: one section without a header).
    private(set) var sections: [LaunchpadSection] = []
    /// `sections` flattened: the top-level list the keyboard moves through.
    private(set) var displayCells: [LaunchpadCell] = []
    /// Rows, headers and pages for the current grid size and layout.
    @Published private(set) var plan: LaunchpadPlan = .empty
    /// Scrubber / jump bar entries for the current sections.
    private(set) var indexEntries: [LaunchpadIndex.Entry] = []
    private var displayIndex: [String: Int] = [:]

    // Session
    @Published var query: String = "" { didSet { if query != oldValue { queryDidChange() } } }
    /// Index into `cells` (the list on screen: open folder, search results or the top level).
    @Published private(set) var selection: Int = 0
    /// The keyboard highlight is drawn only once the person used the arrows (or is searching, where
    /// ↩ opens the highlighted result). A mouse user never sees a stray selection ring.
    @Published private(set) var showsSelection = false
    @Published private(set) var page: Int = 0
    @Published private(set) var openFolderID: String?
    @Published private(set) var renamingFolderID: String?
    /// The group whose header shows the name field (My Groups).
    @Published private(set) var renamingGroupID: String?
    @Published var renameDraft: String = ""
    @Published private(set) var draggingID: String?
    @Published private(set) var dropTarget: LaunchpadDropTarget?
    /// -1 / +1 while a drag hovers the left / right page edge.
    @Published private(set) var flipEdge: Int?
    /// My Groups: the section a dragged app would join on release (header highlight).
    @Published private(set) var dropSectionID: String?
    /// Scroll layout: the next programmatic scroll (keyboard, scrubber, a new group).
    @Published private(set) var scrollTarget: LaunchpadScrollTarget?
    private var scrollNonce = 0
    /// Scroll layout: how far the list is scrolled (macOS 15+ reports it; not published, so the
    /// 60–120 updates a second re-render nothing).
    var scrollOffset: CGFloat = 0

    let swipe = LaunchpadSwipe()

    /// Set by the view (and by the surface before the first frame) from `LaunchpadGridMetrics`.
    private(set) var metrics: LaunchpadGridMetrics?
    private var iconPixels = 192
    /// The theme's page animation; `nil` under Reduce Motion (pages cut instead of sliding).
    var pageAnimation: Animation? = .spring(response: 0.42, dampingFraction: 0.88)

    private var dropEnteredAt = Date()
    private var dwellTimer: Timer?
    private var edgeTimer: Timer?
    private var outsideFolderTimer: Timer?
    private var dragWatchdog: Timer?
    private var wheelLockedUntil = Date.distantPast
    private var swipeTracking = false

    static let folderDwell: TimeInterval = 0.7
    static let edgeDwell: TimeInterval = 0.6

    init() {
        let layout = LaunchpadStore.load()
        items = layout.items
        hidden = Set(layout.hidden)
        groups = layout.groups
    }

    /// Offscreen renders (`--render-screenshots`): a fixed catalog and layout that never scans,
    /// and never reads or writes the saved layout or the defaults.
    private var isSample = false

    init(sample apps: [LaunchpadApp], items: [LaunchpadItem], groups: [LaunchpadGroup] = [],
         arrangement: LaunchpadArrangement, layoutStyle: LaunchpadLayoutStyle = .pages,
         density: LaunchpadDensity = .auto) {
        isSample = true
        showsAgents = false
        self.items = items
        self.groups = groups
        self.arrangement = arrangement
        self.layoutStyle = layoutStyle
        self.density = density
        self.apps = Dictionary(apps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        lastScan = Date()
        rebuild()
    }

    // MARK: Catalog refresh

    /// Cached for 60 s. Safe to call on every show; only one scan runs at a time and a stale one
    /// never overwrites a newer one.
    func refreshCatalog(force: Bool = false) {
        if !force, let lastScan, Date().timeIntervalSince(lastScan) < 60, !apps.isEmpty { return }
        guard !scanning else { return }
        scanning = true
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scanned = LaunchpadCatalog.scan()
            DispatchQueue.main.async {
                guard let self, self.scanGeneration == generation else { return }
                self.adopt(scanned)
            }
        }
    }

    private func adopt(_ scanned: [LaunchpadApp]) {
        // A scan that found nothing (a volume not mounted yet, a sandbox hiccup) must never wipe
        // the saved layout: `reconcile` would drop every item it cannot see.
        guard !scanned.isEmpty else {
            scanning = false
            HotkeyLog.write("launchpad: scan found no apps, layout kept")
            return
        }
        apps = Dictionary(scanned.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        lastScan = Date()
        scanning = false
        reconcile()
        preloadIcons()
    }

    /// Keeps the saved layout, drops what is gone, adds what is new at the end of the list (so it
    /// lands on the last page) and removes duplicate references.
    private func reconcile() {
        let known = Set(apps.keys)
        var seen = Set<String>()
        var next: [LaunchpadItem] = []

        for item in items {
            switch item.kind {
            case .app:
                guard let id = item.bundleID, known.contains(id), !seen.contains(id) else { continue }
                seen.insert(id)
                next.append(.app(id))
            case .folder:
                var children: [String] = []
                for id in item.children where known.contains(id) && !seen.contains(id) && !children.contains(id) {
                    children.append(id)
                    seen.insert(id)
                }
                guard !children.isEmpty else { continue }
                let name = (item.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                next.append(.folder(name: name ?? String(localized: "Folder"), children: children,
                                    id: item.folderID ?? UUID().uuidString))
            }
        }

        let added = apps.values
            .filter { !seen.contains($0.bundleID) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { LaunchpadItem.app($0.bundleID) }
        next.append(contentsOf: added)

        let hiddenNext = hidden.filter { known.contains($0) }
        let changed = next != items || hiddenNext != hidden
        if next != items { items = next }
        if hiddenNext != hidden { hidden = hiddenNext }
        if changed { save() }
    }

    private func preloadIcons() {
        guard !apps.isEmpty else { return }
        // Current page first (and the apps inside its folders), then everything else in the
        // order the grid shows it.
        let range = plan.pageCells[safe: page] ?? 0..<0
        let current = range.upperBound <= displayCells.count ? displayCells[range] : []
        var ordered: [LaunchpadApp] = []
        var seen = Set<String>()
        func add(_ id: String) {
            guard !seen.contains(id), let app = apps[id] else { return }
            seen.insert(id)
            ordered.append(app)
        }
        for cell in current {
            if let app = cell.app { add(app.bundleID) }
            cell.children.prefix(9).forEach(add)
        }
        for cell in displayCells {
            if let app = cell.app { add(app.bundleID) }
        }
        for item in items {
            if let id = item.bundleID { add(id) }
            item.children.forEach(add)
        }
        LaunchpadIcons.preload(ordered, pixels: iconPixels) { [weak self] in
            self?.iconGeneration &+= 1
        }
    }

    // MARK: Derived cells

    private func isVisible(_ bundleID: String) -> Bool {
        guard let app = apps[bundleID], !hidden.contains(bundleID) else { return false }
        return showsAgents || !app.isAgent
    }

    private func isVisible(_ item: LaunchpadItem) -> Bool {
        switch item.kind {
        case .app: return item.bundleID.map(isVisible) ?? false
        case .folder: return item.children.contains(where: isVisible)
        }
    }

    private func cell(for item: LaunchpadItem) -> LaunchpadCell? {
        switch item.kind {
        case .app:
            guard let id = item.bundleID, let app = apps[id], isVisible(id) else { return nil }
            return LaunchpadCell(id: id, content: .app(app), title: app.name, children: [])
        case .folder:
            let children = item.children.filter(isVisible)
            guard !children.isEmpty, let folderID = item.folderID else { return nil }
            return LaunchpadCell(id: item.cellID, content: .folder(id: folderID),
                                 title: item.name ?? String(localized: "Folder"), children: children)
        }
    }

    private func rebuild() {
        rootCells = items.compactMap(cell(for:))
        sections = computeSections()
        displayCells = sections.flatMap(\.cells)
        displayIndex = Dictionary(displayCells.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        indexEntries = LaunchpadIndex.entries(for: sections, arrangement: arrangement)
        searchCells = computeSearchCells()
        if let id = openFolderID, folderItemIndex(id) == nil { openFolderID = nil }
        if let id = renamingFolderID, folderItemIndex(id) == nil { renamingFolderID = nil }
        if let id = renamingGroupID, !groups.contains(where: { $0.id == id }) { renamingGroupID = nil }
        rebuildPlan()
    }

    /// Every visible app once, folders opened up, in the saved order (the input of the
    /// sectioned arrangements).
    private var flattenedAppCells: [LaunchpadCell] {
        var result: [LaunchpadCell] = []
        var seen = Set<String>()
        func add(_ id: String) {
            guard let app = apps[id], isVisible(id), seen.insert(id).inserted else { return }
            result.append(LaunchpadCell(id: id, content: .app(app), title: app.name, children: []))
        }
        for item in items {
            switch item.kind {
            case .app: item.bundleID.map(add)
            case .folder: item.children.forEach(add)
            }
        }
        return result
    }

    private func computeSections() -> [LaunchpadSection] {
        switch arrangement {
        case .manual:
            return [LaunchpadSection(id: "all", kind: .all, title: "", indexLabel: "", cells: rootCells)]
        case .alphabetical:
            return LaunchpadSections.alphabetical(flattenedAppCells)
        case .category:
            return LaunchpadSections.byCategory(flattenedAppCells) { $0.app?.category }
        case .groups:
            return LaunchpadSections.byGroup(flattenedAppCells, groups: groups)
        }
    }

    /// Plan geometry from the grid metrics (a 5-row stand-in before the first layout).
    private var planGeometry: LaunchpadPlan.Geometry {
        let m = metrics
        let cellHeight = m?.cellHeight ?? 100
        let rowGap = m?.rowGap ?? 0
        return LaunchpadPlan.Geometry(
            columns: columns,
            pageHeight: layoutStyle == .pages ? (m?.pageHeight ?? cellHeight * 5) : nil,
            cellHeight: cellHeight, rowGap: rowGap,
            headerHeight: LaunchpadGridMetrics.sectionHeaderHeight,
            headerGap: LaunchpadGridMetrics.sectionHeaderGap)
    }

    private func rebuildPlan() {
        let inputs = sections.map { LaunchpadPlan.SectionInput(id: $0.id, count: $0.cells.count, showsHeader: $0.showsHeader) }
        let next = LaunchpadPlan.make(sections: inputs, geometry: planGeometry)
        if next != plan { plan = next }
        clampSelection()
    }

    /// Index of a top-level cell in `displayCells`.
    func displayIndex(of cellID: String) -> Int? { displayIndex[cellID] }

    func section(ofCell index: Int) -> LaunchpadSection? {
        plan.section(ofCell: index).flatMap { sections[safe: $0] }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isSearching: Bool { !trimmedQuery.isEmpty }

    private func matches(_ name: String, _ needle: String) -> Bool {
        name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Apps anywhere (top level or inside a folder) and folders by name; names that start with
    /// the query come first, so "sa" puts Safari before Messages… only when it is a word start.
    private func computeSearchCells() -> [LaunchpadCell] {
        let needle = trimmedQuery
        guard !needle.isEmpty else { return [] }
        var prefix: [LaunchpadCell] = []
        var other: [LaunchpadCell] = []
        func place(_ cell: LaunchpadCell) {
            let wordStart = cell.title.split(whereSeparator: { $0 == " " || $0 == "-" })
                .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
            if wordStart { prefix.append(cell) } else { other.append(cell) }
        }
        for item in items {
            switch item.kind {
            case .app:
                guard let cell = cell(for: item), matches(cell.title, needle) else { continue }
                place(cell)
            case .folder:
                guard let folder = cell(for: item) else { continue }
                if matches(folder.title, needle) { place(folder) }
                for id in folder.children {
                    guard let app = apps[id], matches(app.name, needle) else { continue }
                    place(LaunchpadCell(id: id, content: .app(app), title: app.name, children: []))
                }
            }
        }
        return prefix + other
    }

    /// Apps that match the query but are hidden (or are background apps while those are off):
    /// the empty state offers to show them instead of claiming nothing exists.
    var hiddenMatches: [LaunchpadApp] {
        let needle = trimmedQuery
        guard !needle.isEmpty else { return [] }
        return apps.values
            .filter { hidden.contains($0.bundleID) && matches($0.name, needle) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var backgroundMatchCount: Int {
        let needle = trimmedQuery
        guard !needle.isEmpty, !showsAgents else { return 0 }
        return apps.values.filter { $0.isAgent && !hidden.contains($0.bundleID) && matches($0.name, needle) }.count
    }

    var folderCells: [LaunchpadCell] {
        guard let id = openFolderID, let index = folderItemIndex(id) else { return [] }
        return items[index].children.compactMap { childID in
            guard let app = apps[childID], isVisible(childID) else { return nil }
            return LaunchpadCell(id: childID, content: .app(app), title: app.name, children: [])
        }
    }

    /// The list the keyboard moves through: the open folder, search results, or the top level.
    var cells: [LaunchpadCell] {
        if openFolderID != nil { return folderCells }
        if isSearching { return searchCells }
        return displayCells
    }

    func app(_ bundleID: String) -> LaunchpadApp? { apps[bundleID] }

    private func folderItemIndex(_ folderID: String) -> Int? {
        items.firstIndex { $0.kind == .folder && $0.folderID == folderID }
    }

    var openFolderName: String {
        guard let id = openFolderID, let index = folderItemIndex(id) else { return String(localized: "Folder") }
        return items[index].name ?? String(localized: "Folder")
    }

    var isRenaming: Bool { renamingFolderID != nil || renamingGroupID != nil }

    /// Folders the "Add to Folder" menu can target.
    var folderChoices: [(id: String, name: String)] {
        rootCells.compactMap { cell in cell.folderID.map { ($0, cell.title) } }
    }

    func folderID(containing bundleID: String) -> String? {
        items.first { $0.kind == .folder && $0.children.contains(bundleID) }?.folderID
    }

    var hiddenApps: [LaunchpadApp] {
        hidden.compactMap { apps[$0] }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Pages

    var columns: Int { metrics?.columns ?? 8 }
    var rows: Int { metrics?.rows ?? 5 }
    var pageSize: Int { max(1, columns * rows) }

    /// Pages are computed over the visible top-level cells only: hidden apps and apps inside
    /// folders never leave a hole or push a page. With sections, headers take room too (see
    /// `LaunchpadPlan`). The Scroll layout is one page.
    var pageCount: Int { plan.pageCount }

    /// The top-level cells shown on page `index` (snapshot harnesses and previews).
    func cells(onPage index: Int) -> ArraySlice<LaunchpadCell> {
        guard let range = plan.pageCells[safe: index], range.upperBound <= displayCells.count else { return [] }
        return displayCells[range]
    }

        /// Manual + Pages: the classic Launchpad, whose arrows turn pages at the row edges.
    private var isClassicPaging: Bool { arrangement == .manual && layoutStyle == .pages }

    var isScrollLayout: Bool { layoutStyle == .scroll }

    /// Dragging reorders in Manual and assigns to a group in My Groups; elsewhere the order is
    /// derived, so cells do not drag.
    var allowsDrag: Bool { arrangement == .manual || arrangement == .groups }

    /// Columns of the open folder's panel: as many as it needs, up to 7 (never more than a page).
    var folderColumns: Int {
        min(columns, max(3, min(folderCells.count, 7)))
    }

    /// Columns of whatever grid the keyboard is moving through.
    private var activeColumns: Int { openFolderID != nil ? folderColumns : columns }

    /// The grid measurements changed (screen, text size, density). Keeps the page if it still
    /// exists and re-rasterises icons when they got bigger.
    func configure(_ metrics: LaunchpadGridMetrics, backingScale: CGFloat) {
        let pixels = Int((metrics.iconSize * max(1, backingScale)).rounded(.up))
        guard metrics != self.metrics || pixels != iconPixels else { return }
        self.metrics = metrics
        iconPixels = pixels
        rebuildPlan()
        preloadIcons()
    }

    // MARK: Presentation

    /// Called by the surface right before it shows the panel: a reopen never inherits the last
    /// session's folder, search, rename, drag or keyboard highlight. It starts on the first page,
    /// the way the classic Launchpad opens, even if the arrangement changed since the last visit.
    func prepareForPresentation() {
        cancelTimers()
        query = ""
        openFolderID = nil
        renamingFolderID = nil
        renameDraft = ""
        showsSelection = false
        swipe.offset = 0
        swipeTracking = false
        draggingID = nil
        dropTarget = nil
        flipEdge = nil
        dropSectionID = nil
        renamingGroupID = nil
        scrollTarget = nil
        scrollOffset = 0
        page = 0
        selection = plan.firstCell(onPage: page)
    }

    // MARK: Selection and keyboard

    var selectedCell: LaunchpadCell? {
        let all = cells
        return all.indices.contains(selection) ? all[selection] : nil
    }

    func clampSelection() {
        let count = cells.count
        selection = count == 0 ? 0 : min(selection, count - 1)
        if page > pageCount - 1 { page = pageCount - 1 }
    }

    private func select(_ index: Int) {
        let count = cells.count
        guard count > 0 else { selection = 0; return }
        let previous = selection
        selection = min(max(0, index), count - 1)
        guard openFolderID == nil, !isSearching else { return }
        if isScrollLayout {
            requestScroll(toCell: selection, from: previous)
            return
        }
        let target = plan.page(ofCell: selection)
        if target != page { withAnimation(pageAnimation) { setPage(target) } }
    }

    /// Scroll layout: keep the highlighted cell clear of the edges and the pinned header.
    private func requestScroll(toCell index: Int, from previous: Int) {
        guard let anchor = plan.scrollAnchor(for: index, from: previous, sectionIDs: sections.map(\.id)) else { return }
        scrollNonce &+= 1
        scrollTarget = LaunchpadScrollTarget(id: anchor.id, top: anchor.top, nonce: scrollNonce)
    }

    /// Jump bar (Pages) and scrubber (Scroll): show that section. The highlight moves to its
    /// first app so the arrows continue from there.
    func jump(toSection index: Int) {
        guard sections.indices.contains(index), openFolderID == nil, !isSearching else { return }
        let start = plan.sectionStart[safe: index] ?? 0
        if isScrollLayout {
            scrollNonce &+= 1
            scrollTarget = LaunchpadScrollTarget(id: sections[index].id, top: true, nonce: scrollNonce)
            if !sections[index].cells.isEmpty { selection = start }
            return
        }
        let targetPage = plan.sectionPage[safe: index] ?? 0
        if targetPage != page { withAnimation(pageAnimation) { setPage(targetPage) } }
        selection = sections[index].cells.isEmpty ? plan.firstCell(onPage: targetPage) : start
    }

    /// The sections that have something on the current page (the jump bar highlights them).
    var sectionsOnCurrentPage: Set<Int> {
        Set((plan.pages[safe: page] ?? []).map(\.section))
    }

    /// The first arrow press only reveals the highlight where it already is (the first cell of
    /// the page), so it never jumps away from what the person is looking at.
    private func revealSelection() -> Bool {
        guard !showsSelection else { return false }
        showsSelection = true
        if openFolderID == nil, !isSearching {
            if isScrollLayout {
                if scrollOffset > 0 {
                    let headers = arrangement.isSectioned ? LaunchpadGridMetrics.sectionHeaderHeight : 0
                    selection = plan.firstVisibleCell(atOffset: scrollOffset, headerHeight: headers)
                }
                requestScroll(toCell: selection, from: selection)
            } else if plan.page(ofCell: selection) != page {
                selection = plan.firstCell(onPage: page)
            }
        }
        return true
    }

    /// ← / →: one cell. In the classic Manual pages, at the edge of a row it turns the page
    /// (same row, opposite edge), like the classic Launchpad. Everywhere else (search, folders,
    /// sections, Scroll) it follows reading order across rows, sections and pages.
    func moveHorizontally(_ delta: Int) {
        guard !cells.isEmpty, !revealSelection() else { return }
        if openFolderID != nil || isSearching {
            select(selection + delta)
            return
        }
        guard isClassicPaging else {
            if let target = plan.horizontalTarget(from: selection, delta: delta) { select(target) }
            return
        }
        let slot = selection - page * pageSize
        let row = slot / columns
        let column = slot % columns
        if delta < 0, column == 0 {
            guard page > 0 else { return }
            let target = (page - 1) * pageSize + row * columns + (columns - 1)
            select(min(target, rootCells.count - 1))
        } else if delta > 0, column == columns - 1 || selection == rootCells.count - 1 {
            guard page < pageCount - 1 else { return }
            let target = (page + 1) * pageSize + row * columns
            select(min(target, rootCells.count - 1))
        } else {
            select(selection + delta)
        }
    }

    /// ↑ / ↓: one row. Classic Manual pages never leave the page (pages turn sideways); with
    /// sections or in Scroll the next row of cells may be in the next section or on the next
    /// page, which then turns.
    func moveVertically(_ delta: Int) {
        guard !cells.isEmpty, !revealSelection() else { return }
        let width = activeColumns
        let count = cells.count
        let target = selection + delta * width
        if openFolderID == nil, !isSearching, !isClassicPaging {
            if let next = plan.verticalTarget(from: selection, delta: delta) { select(next) }
            return
        }
        if openFolderID != nil || isSearching {
            if target < 0 { return }
            if target >= count {
                // Into a shorter last row: its last cell.
                if (count - 1) / width > selection / width { select(count - 1) }
                return
            }
            select(target)
            return
        }
        let slot = selection - page * pageSize
        let row = slot / columns
        if delta < 0 {
            guard row > 0 else { return }
            select(target)
        } else {
            guard row < rows - 1 else { return }
            let lastOnPage = min((page + 1) * pageSize, count) - 1
            if target <= lastOnPage {
                select(target)
            } else if (lastOnPage - page * pageSize) / columns > row {
                select(lastOnPage)
            }
        }
    }

    /// ⌘← ⌘→ / Page Up / Page Down: the neighbouring page, keeping the highlight's slot. In
    /// Scroll, a screenful of rows.
    func turnPage(_ delta: Int) {
        guard openFolderID == nil, !isSearching else { return }
        if isScrollLayout {
            guard !displayCells.isEmpty else { return }
            showsSelection = true
            var target = selection
            for _ in 0..<max(1, rows - 1) {
                guard let next = plan.verticalTarget(from: target, delta: delta) else { break }
                target = next
            }
            select(target)
            return
        }
        goToPage(page + delta)
    }

    func goToFirstOrLastPage(last: Bool) {
        guard openFolderID == nil, !isSearching else { return }
        if isScrollLayout {
            guard !displayCells.isEmpty else { return }
            showsSelection = true
            select(last ? displayCells.count - 1 : 0)
            return
        }
        goToPage(last ? pageCount - 1 : 0)
    }

    /// Dots, arrows, wheel, swipe, edge dwell and keys all land here.
    @discardableResult
    func goToPage(_ target: Int) -> Bool {
        let clamped = min(max(0, target), pageCount - 1)
        guard clamped != page else { return false }
        let slot = max(0, selection - plan.firstCell(onPage: page))
        withAnimation(pageAnimation) { setPage(clamped) }
        if !displayCells.isEmpty, openFolderID == nil, !isSearching {
            selection = min(plan.firstCell(onPage: clamped) + slot, plan.lastCell(onPage: clamped))
        }
        return true
    }

    private func setPage(_ value: Int) {
        guard value != page else { return }
        page = value
        if pageCount > 1 {
            AccessibilityNotification.Announcement(String(localized: "Page \(value + 1) of \(pageCount)")).post()
        }
    }

    // MARK: Wheel and trackpad

    /// Paging from scroll events (the surface forwards them). Trackpad and Magic Mouse swipes
    /// track the finger and snap; a wheel notch (vertical or horizontal) turns one page.
    /// Returns false when the event belongs to someone else (search results or a long folder
    /// scroll vertically).
    func handleScroll(_ event: NSEvent) -> Bool {
        // The Scroll layout is a real scroll view: let the event through.
        guard openFolderID == nil, !isSearching, draggingID == nil, !isScrollLayout else { return false }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy

        // Momentum after a swipe already decided the page.
        if event.momentumPhase != [] { return true }

        if event.hasPreciseScrollingDeltas, event.phase != [] {
            switch event.phase {
            case .mayBegin, .began:
                swipeTracking = true
                swipe.offset = 0
            case .changed:
                if !swipeTracking { swipeTracking = true; swipe.offset = 0 }
                var step = delta
                let pastStart = page == 0 && swipe.offset + step > 0
                let pastEnd = page >= pageCount - 1 && swipe.offset + step < 0
                if pastStart || pastEnd { step *= 0.3 } // rubber band at the ends
                swipe.offset += step
            case .ended, .cancelled:
                swipeTracking = false
                finishSwipe()
            default:
                break
            }
            return true
        }

        guard abs(delta) >= 0.5, Date() >= wheelLockedUntil else { return true }
        wheelLockedUntil = Date().addingTimeInterval(0.3)
        goToPage(page + (delta < 0 ? 1 : -1))
        return true
    }

    private func finishSwipe() {
        let stride = metrics?.pageStride ?? 1000
        let offset = swipe.offset
        var target = page
        if offset < -stride * 0.12 { target = page + 1 } else if offset > stride * 0.12 { target = page - 1 }
        target = min(max(0, target), pageCount - 1)
        let slot = max(0, selection - plan.firstCell(onPage: page))
        withAnimation(pageAnimation) {
            swipe.offset = 0
            setPage(target)
        }
        if !displayCells.isEmpty {
            selection = min(plan.firstCell(onPage: target) + slot, plan.lastCell(onPage: target))
        }
    }

    // MARK: Activation

    enum Activation { case openApp(LaunchpadApp), none }

    /// ↩: the highlighted cell. Without a visible highlight (mouse user, no search) it does
    /// nothing rather than launching an app the person did not point at.
    func activateSelection() -> Activation {
        guard showsSelection || isSearching, let cell = selectedCell else { return .none }
        return activate(cell)
    }

    func activate(_ cell: LaunchpadCell) -> Activation {
        if let folderID = cell.folderID {
            openFolder(id: folderID)
            return .none
        }
        if let app = cell.app { return .openApp(app) }
        return .none
    }

    // MARK: Folders

    func openFolder(id: String) {
        guard folderItemIndex(id) != nil else { return }
        if !query.isEmpty { query = "" }
        renamingFolderID = nil
        openFolderID = id
        selection = 0
    }

    func closeFolder() {
        guard let id = openFolderID else { return }
        if isRenaming { commitRename() }
        openFolderID = nil
        // Land on the folder again, on its page.
        if let index = displayCells.firstIndex(where: { $0.folderID == id }) { select(index) }
    }

    func beginRename(folderID: String) {
        guard let index = folderItemIndex(folderID) else { return }
        if renamingGroupID != nil { commitRename() }
        if openFolderID != folderID { openFolder(id: folderID) }
        renameDraft = items[index].name ?? String(localized: "Folder")
        renamingFolderID = folderID
    }

    func commitRename() {
        if let groupID = renamingGroupID {
            renamingGroupID = nil
            renameGroup(groupID, to: renameDraft)
            return
        }
        guard let id = renamingFolderID, let index = folderItemIndex(id) else {
            renamingFolderID = nil
            return
        }
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingFolderID = nil
        var list = items
        list[index].name = name.isEmpty ? String(localized: "Folder") : name
        commit(list)
    }

    func cancelRename() {
        renamingFolderID = nil
        renamingGroupID = nil
        renameDraft = ""
    }

    // MARK: Search

    private func queryDidChange() {
        // Typing is always a search, even with a folder open.
        if isSearching, openFolderID != nil {
            if isRenaming { cancelRename() }
            openFolderID = nil
        }
        searchCells = computeSearchCells()
        selection = isSearching ? 0 : plan.firstCell(onPage: page)
    }

    func clearQuery() {
        query = ""
    }

    // MARK: Drag and drop

    static func isFolderToken(_ cellID: String) -> Bool { cellID.hasPrefix("folder:") }

    func beginDrag(_ cell: LaunchpadCell) {
        draggingID = cell.id
        dropTarget = nil
        if isRenaming { commitRename() }
        HotkeyLog.write("launchpad: drag start \(cell.id)")
        // A drag cancelled outside every drop target never calls back: watch the mouse button so
        // the dimmed cell and the page edges never stay on screen.
        dragWatchdog?.invalidate()
        dragWatchdog = schedule(0.25, repeats: true) { [weak self] in
            guard let self, self.draggingID != nil else { return }
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.dragWatchdog?.invalidate()
                // Give a drop that is being delivered right now the chance to run first.
                self.dragWatchdog = self.schedule(0.35, repeats: false) { [weak self] in self?.endDrag() }
            }
        }
    }

    func endDrag() {
        if draggingID != nil { HotkeyLog.write("launchpad: drag end") }
        cancelTimers()
        draggingID = nil
        dropTarget = nil
        dropSectionID = nil
        flipEdge = nil
    }

    private func cancelTimers() {
        dwellTimer?.invalidate(); dwellTimer = nil
        edgeTimer?.invalidate(); edgeTimer = nil
        outsideFolderTimer?.invalidate(); outsideFolderTimer = nil
        dragWatchdog?.invalidate(); dragWatchdog = nil
    }

    /// Timers in `.common` modes: during a drag AppKit runs the loop in event-tracking mode, where
    /// default-mode timers never fire.
    private func schedule(_ interval: TimeInterval, repeats: Bool, _ body: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in body() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    var isDragging: Bool { draggingID != nil }

    /// What a drop on `cell` does right now. ⌥ always reorders; inside a folder only reordering
    /// exists; a folder being dragged can only be reordered (folders do not nest); over a folder
    /// an app goes in; over an app it becomes a folder after a short hold.
    private func desiredMode(for cell: LaunchpadCell) -> LaunchpadDropTarget.Mode {
        guard let source = draggingID else { return .before }
        if NSEvent.modifierFlags.contains(.option) || openFolderID != nil || Self.isFolderToken(source) {
            return .before
        }
        if cell.isFolder { return .into }
        return Date().timeIntervalSince(dropEnteredAt) >= Self.folderDwell ? .into : .before
    }

    /// My Groups at the top level: a drag never reorders, it picks the section to join.
    private var dragAssignsGroups: Bool {
        arrangement == .groups && openFolderID == nil && !isSearching
    }

    func dragEntered(_ cell: LaunchpadCell) {
        if dragAssignsGroups {
            dropTarget = nil
            let id = displayIndex(of: cell.id).flatMap { section(ofCell: $0) }?.id
            if dropSectionID != id { dropSectionID = id }
            return
        }
        guard let source = draggingID, source != cell.id else {
            dropTarget = nil
            return
        }
        dropEnteredAt = Date()
        dropTarget = LaunchpadDropTarget(cellID: cell.id, mode: desiredMode(for: cell))
        dwellTimer?.invalidate()
        dwellTimer = schedule(Self.folderDwell + 0.02, repeats: false) { [weak self] in
            guard let self, self.dropTarget?.cellID == cell.id else { return }
            self.dropTarget?.mode = self.desiredMode(for: cell)
        }
    }

    func dragUpdated(_ cell: LaunchpadCell) {
        guard draggingID != nil else { return }
        if dragAssignsGroups { dragEntered(cell); return }
        guard dropTarget?.cellID == cell.id else { dragEntered(cell); return }
        let mode = desiredMode(for: cell)
        if dropTarget?.mode != mode { dropTarget?.mode = mode }
    }

    func dragExited(_ cell: LaunchpadCell) {
        if dragAssignsGroups {
            // Over the gaps between cells nothing would happen: say so by clearing the header.
            dropSectionID = nil
            return
        }
        guard dropTarget?.cellID == cell.id else { return }
        dropTarget = nil
        dwellTimer?.invalidate()
    }

    func performDrop(on cell: LaunchpadCell) -> Bool {
        guard let source = draggingID else { return false }
        defer { endDrag() }
        if dragAssignsGroups {
            if let section = displayIndex(of: cell.id).flatMap({ section(ofCell: $0) }) {
                assign(source, toSection: section)
            }
            return true
        }
        guard source != cell.id else { return true }
        let mode = dropTarget?.cellID == cell.id ? desiredMode(for: cell) : .before
        HotkeyLog.write("launchpad: drop \(source) on \(cell.id) mode=\(mode)")

        if openFolderID != nil {
            moveInOpenFolder(source, before: cell.id)
            return true
        }
        switch mode {
        case .into:
            if let folderID = cell.folderID {
                add(source, toFolder: folderID)
            } else if let target = cell.app?.bundleID {
                merge(source, onto: target)
            }
        case .before:
            move(source, before: cell.id)
        }
        return true
    }

    /// Drop on the empty part of a page: the item becomes the last cell of that page.
    func performDrop(onPage target: Int) -> Bool {
        guard let source = draggingID else { return false }
        defer { endDrag() }
        if openFolderID != nil {
            moveInOpenFolder(source, before: nil)
        } else if dragAssignsGroups {
            // Between sections: nothing to join. Dropping on a header or an app assigns.
        } else if isScrollLayout {
            moveToEnd(source)
        } else {
            move(source, toEndOfPage: target)
        }
        return true
    }

    // MARK: Group drops (section headers)

    func dragEntered(section id: String) {
        guard draggingID != nil, dragAssignsGroups,
              sections.first(where: { $0.id == id })?.acceptsAppDrop == true else { return }
        if dropSectionID != id { dropSectionID = id }
    }

    func dragExited(section id: String) {
        if dropSectionID == id { dropSectionID = nil }
    }

    func performDrop(onSection id: String) -> Bool {
        guard let source = draggingID else { return false }
        defer { endDrag() }
        guard dragAssignsGroups, let section = sections.first(where: { $0.id == id }) else { return true }
        assign(source, toSection: section)
        return true
    }

    private func assign(_ cellID: String, toSection section: LaunchpadSection) {
        guard !Self.isFolderToken(cellID), apps[cellID] != nil else { return }
        switch section.kind {
        case .group(let groupID): assign(cellID, toGroup: groupID, reveal: false)
        case .ungrouped: assign(cellID, toGroup: nil, reveal: false)
        default: break
        }
    }

    /// Drop on the dimmed area around an open folder, or on the backdrop: out of the folder.
    func performDropOutside() -> Bool {
        guard let source = draggingID else { return false }
        defer { endDrag() }
        if let folderID = openFolderID {
            removeFromFolder(source, folderID: folderID)
        } else if dragAssignsGroups {
            // Dropped on the backdrop: nothing changes.
        } else if isScrollLayout {
            moveToEnd(source)
        } else {
            move(source, toEndOfPage: page)
        }
        return true
    }

    /// Hovering outside an open folder for half a second closes it and keeps the drag going, so
    /// the app can be dropped anywhere on the grid — the classic way to take an app out.
    func dragEnteredOutsideFolder() {
        guard draggingID != nil, openFolderID != nil else { return }
        outsideFolderTimer?.invalidate()
        outsideFolderTimer = schedule(0.5, repeats: false) { [weak self] in
            guard let self, self.draggingID != nil, self.openFolderID != nil else { return }
            withAnimation(self.pageAnimation ?? .easeOut(duration: 0.12)) { self.openFolderID = nil }
        }
    }

    func dragExitedOutsideFolder() {
        outsideFolderTimer?.invalidate()
        outsideFolderTimer = nil
    }

    /// Holding a dragged item at the left/right edge turns the page after 0.6 s, then every
    /// 0.8 s while it stays there.
    func dragEnteredEdge(_ direction: Int) {
        guard draggingID != nil, openFolderID == nil, !isSearching, !isScrollLayout else { return }
        flipEdge = direction
        edgeTimer?.invalidate()
        edgeTimer = schedule(Self.edgeDwell, repeats: false) { [weak self] in self?.edgeTick(direction) }
    }

    private func edgeTick(_ direction: Int) {
        guard flipEdge == direction, draggingID != nil else { return }
        if goToPage(page + direction) {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            edgeTimer = schedule(0.8, repeats: false) { [weak self] in self?.edgeTick(direction) }
        }
    }

    func dragExitedEdge(_ direction: Int) {
        guard flipEdge == direction else { return }
        flipEdge = nil
        edgeTimer?.invalidate()
        edgeTimer = nil
    }

    // MARK: Layout mutations

    /// One assignment per change (one rebuild, one save).
    private func commit(_ list: [LaunchpadItem]) {
        guard list != items else { return }
        items = list
        save()
    }

    /// Removes an app or folder from `list` and returns the item to re-insert. An app taken out of
    /// a folder leaves it; a folder left with one app becomes that app, an empty one disappears.
    private static func extract(_ cellID: String, from list: inout [LaunchpadItem]) -> LaunchpadItem? {
        if let index = list.firstIndex(where: { $0.cellID == cellID }) {
            return list.remove(at: index)
        }
        for index in list.indices where list[index].kind == .folder {
            guard let child = list[index].children.firstIndex(of: cellID) else { continue }
            list[index].children.remove(at: child)
            collapse(at: index, in: &list)
            return .app(cellID)
        }
        return nil
    }

    private static func collapse(at index: Int, in list: inout [LaunchpadItem]) {
        guard list.indices.contains(index), list[index].kind == .folder else { return }
        switch list[index].children.count {
        case 0: list.remove(at: index)
        case 1: list[index] = .app(list[index].children[0])
        default: break
        }
    }

    /// Reorder: `source` lands right before `targetCellID`.
    func move(_ source: String, before targetCellID: String) {
        guard source != targetCellID else { return }
        var list = items
        let originalTarget = list.firstIndex { $0.cellID == targetCellID }
        guard let item = Self.extract(source, from: &list) else { return }
        let index = list.firstIndex { $0.cellID == targetCellID }
            ?? min(originalTarget ?? list.count, list.count)
        list.insert(item, at: index)
        commit(list)
        selectCell(item.cellID)
    }

    /// Drop on a page's empty area: the item becomes that page's last cell (pushing the page's
    /// previous last cell to the next page when it was full).
    func move(_ source: String, toEndOfPage target: Int) {
        var list = items
        guard let item = Self.extract(source, from: &list) else { return }
        let visible = list.indices.filter { isVisible(list[$0]) }
        let slot = (target + 1) * pageSize - 1
        let index = slot < visible.count ? visible[slot] : (visible.last.map { $0 + 1 } ?? list.count)
        list.insert(item, at: min(index, list.count))
        commit(list)
        selectCell(item.cellID)
    }

    /// Scroll layout: a drop on empty space puts the item last.
    func moveToEnd(_ source: String) {
        var list = items
        guard let item = Self.extract(source, from: &list) else { return }
        list.append(item)
        commit(list)
        selectCell(item.cellID)
    }

    /// Two apps become a folder at the target's place, named after their App Store category
    /// when they share one, opened with the name ready to edit.
    func merge(_ source: String, onto target: String) {
        guard source != target, !Self.isFolderToken(source) else { return }
        var list = items
        guard Self.extract(source, from: &list) != nil,
              let index = list.firstIndex(where: { $0.kind == .app && $0.bundleID == target }) else { return }
        let folder = LaunchpadItem.folder(name: suggestedFolderName(target, source), children: [target, source])
        list[index] = folder
        commit(list)
        if let id = folder.folderID {
            openFolder(id: id)
            beginRename(folderID: id)
        }
    }

    func add(_ source: String, toFolder folderID: String) {
        guard !Self.isFolderToken(source) else { return }
        var list = items
        guard let folderIndex = list.firstIndex(where: { $0.folderID == folderID }),
              !list[folderIndex].children.contains(source),
              Self.extract(source, from: &list) != nil,
              let index = list.firstIndex(where: { $0.folderID == folderID }) else { return }
        list[index].children.append(source)
        commit(list)
        selectCell(list[index].cellID)
    }

    /// Context menu "New Folder": the app becomes a folder with itself, name ready to edit.
    func makeFolder(with bundleID: String) {
        var list = items
        guard let index = list.firstIndex(where: { $0.kind == .app && $0.bundleID == bundleID }) else { return }
        let folder = LaunchpadItem.folder(name: suggestedFolderName(bundleID, nil), children: [bundleID])
        list[index] = folder
        commit(list)
        if let id = folder.folderID { beginRename(folderID: id) }
    }

    /// Reorder inside the open folder; `before == nil` = to the end.
    func moveInOpenFolder(_ source: String, before target: String?) {
        guard let folderID = openFolderID else { return }
        var list = items
        guard let index = list.firstIndex(where: { $0.folderID == folderID }),
              let from = list[index].children.firstIndex(of: source) else { return }
        list[index].children.remove(at: from)
        let to = target.flatMap { list[index].children.firstIndex(of: $0) } ?? list[index].children.count
        list[index].children.insert(source, at: to)
        commit(list)
        if let cellIndex = folderCells.firstIndex(where: { $0.id == source }) { selection = cellIndex }
    }

    /// Out of a folder: the app lands right after the folder (or in its place when the folder
    /// dissolves).
    func removeFromFolder(_ bundleID: String, folderID: String) {
        var list = items
        guard let folderIndex = list.firstIndex(where: { $0.folderID == folderID }),
              let child = list[folderIndex].children.firstIndex(of: bundleID) else { return }
        list[folderIndex].children.remove(at: child)
        let before = list.count
        Self.collapse(at: folderIndex, in: &list)
        let index = list.count < before ? folderIndex : folderIndex + 1
        list.insert(.app(bundleID), at: min(index, list.count))
        commit(list)
    }

    /// Ungroup: the children take the folder's place, in order.
    func dissolveFolder(id folderID: String) {
        var list = items
        guard let index = list.firstIndex(where: { $0.folderID == folderID }) else { return }
        let children = list.remove(at: index).children
        list.insert(contentsOf: children.map { LaunchpadItem.app($0) }, at: index)
        commit(list)
    }

    /// Settings → Reset Layout: no folders, every app alphabetical. Hidden apps stay hidden.
    func resetLayout() {
        let ordered = apps.values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { LaunchpadItem.app($0.bundleID) }
        openFolderID = nil
        renamingFolderID = nil
        page = 0
        selection = 0
        if apps.isEmpty {
            items = []
            save()
        } else {
            commit(ordered)
        }
        HotkeyLog.write("launchpad: layout reset")
    }

    private func selectCell(_ cellID: String) {
        if let index = cells.firstIndex(where: { $0.id == cellID }) {
            selection = index
        }
    }

    private func suggestedFolderName(_ first: String, _ second: String?) -> String {
        let a = apps[first].flatMap { Self.categoryName(of: $0) }
        let b = second.flatMap { apps[$0] }.flatMap { Self.categoryName(of: $0) }
        if let a, second == nil || a == b { return a }
        return String(localized: "Folder")
    }

    /// "public.app-category.developer-tools" → "Developer Tools" (read during the scan; the
    /// names live in `LaunchpadSections.categoryName`, shared with the Category arrangement).
    private static func categoryName(of app: LaunchpadApp) -> String? {
        LaunchpadSections.categoryKey(app.category).map(LaunchpadSections.categoryName)
    }

    // MARK: Hide / show, preferences

    func hide(_ bundleID: String) {
        hidden.insert(bundleID)
        save()
    }

    func unhide(_ bundleID: String) {
        hidden.remove(bundleID)
        save()
    }

    func unhide(_ bundleIDs: [String]) {
        hidden.subtract(bundleIDs)
        save()
    }

    func unhideAll() {
        hidden.removeAll()
        save()
    }

    func setShowsAgents(_ on: Bool) {
        guard on != showsAgents else { return }
        showsAgents = on
        UserDefaults.standard.set(on, forKey: Self.agentsKey)
    }

    func setDensity(_ value: LaunchpadDensity) {
        guard value != density else { return }
        density = value
        LaunchpadDensity.current = value
    }

    /// A new arrangement starts at the top: the old page number means nothing in the new order.
    func setArrangement(_ value: LaunchpadArrangement) {
        guard value != arrangement else { return }
        if isRenaming { commitRename() }
        if openFolderID != nil, value != .manual { openFolderID = nil }
        endDrag()
        arrangement = value
        LaunchpadArrangement.current = value
        page = 0
        selection = 0
        scrollToTop()
        preloadIcons()
        HotkeyLog.write("launchpad: arrange by \(value.rawValue)")
    }

    /// Pages ↔ Scroll keeps the highlighted app (and shows its page / scrolls to it).
    func setLayoutStyle(_ value: LaunchpadLayoutStyle) {
        guard value != layoutStyle else { return }
        if isRenaming { commitRename() }
        endDrag()
        swipe.offset = 0
        let keep = isSearching || openFolderID != nil ? 0 : selection
        layoutStyle = value
        LaunchpadLayoutStyle.current = value
        if value == .scroll {
            page = 0
            scrollNonce &+= 1
            let id = plan.rowOfCell.indices.contains(keep) ? plan.cellRows[plan.rowOfCell[keep]].id : nil
            if let id { scrollTarget = LaunchpadScrollTarget(id: id, top: false, nonce: scrollNonce) }
        } else {
            page = plan.page(ofCell: keep)
        }
        HotkeyLog.write("launchpad: layout \(value.rawValue)")
    }

    private func scrollToTop() {
        guard let first = sections.first else { return }
        scrollNonce &+= 1
        scrollTarget = LaunchpadScrollTarget(id: first.id, top: true, nonce: scrollNonce)
    }

    // MARK: My Groups

    func groupID(of bundleID: String) -> String? {
        LaunchpadGroups.groupID(of: bundleID, in: groups)
    }

    /// `reveal`: follow the app to its new place (menu); a drop stays where the person is.
    func assign(_ bundleID: String, toGroup groupID: String?, reveal: Bool = true) {
        let next = LaunchpadGroups.assign(bundleID, to: groupID, in: groups)
        guard next != groups else { return }
        groups = next
        save()
        if let index = displayIndex(of: bundleID), openFolderID == nil, !isSearching, arrangement == .groups {
            guard reveal else {
                selection = index
                return
            }
            selection = index
            if isScrollLayout {
                requestScroll(toCell: index, from: index)
            } else {
                let target = plan.page(ofCell: index)
                if target != page { withAnimation(pageAnimation) { setPage(target) } }
            }
        }
        HotkeyLog.write("launchpad: \(bundleID) → group \(groupID ?? "none")")
    }

    /// "New Group…": a group (with the app, when there is one), its name ready to edit on the
    /// Launchpad (`rename`) or in Settings.
    @discardableResult
    func createGroup(named name: String? = nil, with bundleID: String? = nil, rename: Bool = false) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let group = LaunchpadGroup(name: trimmed.isEmpty ? uniqueGroupName() : trimmed)
        var next = groups + [group]
        if let bundleID { next = LaunchpadGroups.assign(bundleID, to: group.id, in: next) }
        groups = next
        save()
        if rename { beginRename(groupID: group.id) }
        return group.id
    }

    private func uniqueGroupName() -> String {
        let base = String(localized: "New Group")
        let names = Set(groups.map(\.name))
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    func renameGroup(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].name != trimmed else { return }
        groups[index].name = trimmed
        save()
    }

    /// The apps go back to "Ungrouped"; nothing else changes.
    func deleteGroup(_ id: String) {
        guard groups.contains(where: { $0.id == id }) else { return }
        if renamingGroupID == id { renamingGroupID = nil }
        groups.removeAll { $0.id == id }
        save()
    }

    func moveGroup(_ id: String, by delta: Int) {
        let next = LaunchpadGroups.move(id, by: delta, in: groups)
        guard next != groups else { return }
        groups = next
        save()
    }

    /// Shows the group's header (its page, or scrolled into view) with the name field.
    func beginRename(groupID: String) {
        guard let group = groups.first(where: { $0.id == groupID }) else { return }
        if renamingFolderID != nil { commitRename() }
        if openFolderID != nil { openFolderID = nil }
        if !query.isEmpty { query = "" }
        if arrangement == .groups, let index = sections.firstIndex(where: { $0.groupID == groupID }) {
            if isScrollLayout {
                scrollNonce &+= 1
                scrollTarget = LaunchpadScrollTarget(id: sections[index].id, top: true, nonce: scrollNonce)
            } else if let target = plan.sectionPage[safe: index], target != page {
                withAnimation(pageAnimation) { setPage(target) }
            }
        }
        renameDraft = group.name
        renamingGroupID = groupID
    }

    // MARK: Persistence

    func save() {
        guard !isSample else { return }
        LaunchpadStore.save(LaunchpadLayout(version: 1, items: items, hidden: hidden.sorted(), groups: groups))
    }
}
