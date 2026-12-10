// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import Observation

/// Where every tile sits, computed once per list change. Rows drive arrow-key navigation;
/// the sizes drive the SwiftUI grid, so keyboard and screen always agree.
struct SwitcherLayout: Equatable {
    struct Tile: Equatable {
        let id: String
        /// Outer tile size, padding included.
        let size: CGSize
    }

    var style: SwitcherStyle = .thumbnails
    var rows: [[Tile]] = []
    /// Thumbnail height (thumbnails), icon size (icons) or row height (titles).
    var metric: CGFloat = 0
    var contentSize: CGSize = .zero
    /// Height of the scrolling area; smaller than `contentSize.height` when rows overflow.
    var viewportHeight: CGFloat = 0
    var panelSize: CGSize = .zero

    static let outerPadding: CGFloat = 18
    static let gap: CGFloat = 10
    static let headerHeight: CGFloat = 50
    static let footerHeight: CGFloat = 32
    static let tilePadding: CGFloat = 8
    /// Two caption lines (title, then Space · app) so a repeated title still reads distinctly.
    static let titleHeight: CGFloat = 38
    /// Narrower tiles cannot hold a readable caption (portrait windows, small thumbnails).
    static let minThumbnailTileWidth: CGFloat = 150
    /// An ultrawide display must not get a 2500 pt switcher you have to turn your head to read.
    static let maxPanelContentWidth: CGFloat = 1800
    static let maxThumbnail: CGFloat = 220
    /// App tiles (⌘Tab) fan up to three windows in a card `metric × 1.9` wide, `metric × 1.25`
    /// tall, with the name (one 12 pt line) under it.
    static let appCardWidthFactor: CGFloat = 1.9
    static let appCardHeightFactor: CGFloat = 1.25
    static let appNameHeight: CGFloat = 16

    /// The scrolling grid in the panel's top-left coordinates (what the tap may hit-test).
    var viewportRect: CGRect {
        CGRect(x: 0, y: Self.headerHeight, width: panelSize.width, height: viewportHeight)
    }

    /// Tiles in the rows that fit the viewport (plus the row cut by its edge).
    var visibleTileCount: Int {
        var height: CGFloat = 0
        var count = 0
        for row in rows {
            count += row.count
            height += (row.first?.size.height ?? 0) + Self.gap
            if height >= viewportHeight { break }
        }
        return count
    }

    /// Capture size for the biggest tile on screen, in pixels; never above the 900 px the cache
    /// used to keep for everything.
    func captureLongestSide(scale: CGFloat) -> CGFloat {
        let longest = rows.joined().map { max($0.size.width, $0.size.height) }.max() ?? 300
        return min(900, max(256, (longest * scale).rounded()))
    }

    /// `thumbnailScale` is the theme's thumbnail size (`SurfaceStyle.thumbnailMultiplier`): it
    /// scales thumbnails and icons; the fit-to-screen fallback still shrinks them when needed.
    static func compute(entries: [SwitcherEntry], style: SwitcherStyle, screen: CGRect, minWidth: CGFloat = 0,
                        thumbnailScale: CGFloat = 1) -> SwitcherLayout {
        let maxContentWidth = min(screen.width * 0.8, maxPanelContentWidth) - outerPadding * 2
        let maxViewport = screen.height * 0.8 - headerHeight - footerHeight - outerPadding
        var layout = SwitcherLayout(style: style)

        func pack(_ sizes: [(String, CGSize)], maxWidth: CGFloat) -> [[Tile]] {
            var rows: [[Tile]] = []
            var row: [Tile] = []
            var width: CGFloat = 0
            for (id, size) in sizes {
                let extra = row.isEmpty ? size.width : size.width + gap
                if !row.isEmpty, width + extra > maxWidth {
                    rows.append(row)
                    row = []
                    width = 0
                }
                row.append(Tile(id: id, size: size))
                width += row.count == 1 ? size.width : size.width + gap
            }
            if !row.isEmpty { rows.append(row) }
            return rows
        }
        func measure(_ rows: [[Tile]]) -> CGSize {
            let width = rows.map { row in row.reduce(0) { $0 + $1.size.width } + gap * CGFloat(max(row.count - 1, 0)) }.max() ?? 0
            let height = rows.reduce(0) { $0 + ($1.first?.size.height ?? 0) } + gap * CGFloat(max(rows.count - 1, 0))
            return CGSize(width: width, height: height)
        }

        switch style {
        case .thumbnails:
            // Biggest thumbnails that still fit every window on screen; smallest + scroll otherwise.
            let factors: [CGFloat] = [0.19, 0.165, 0.14, 0.12, 0.10, 0.085]
            var chosen: (rows: [[Tile]], metric: CGFloat)?
            for factor in factors {
                let thumb = (min(screen.height * factor, maxThumbnail) * thumbnailScale).rounded()
                let sizes = entries.map { entry -> (String, CGSize) in
                    let frame = entry.window?.frame ?? CGRect(x: 0, y: 0, width: 16, height: 10)
                    let aspect = frame.height > 0 ? frame.width / frame.height : 1.6
                    let width = min(max(aspect * thumb, thumb * 0.8), thumb * 1.9).rounded()
                    return (entry.id, CGSize(width: max(width + tilePadding * 2, minThumbnailTileWidth),
                                             height: thumb + tilePadding * 2 + titleHeight))
                }
                let rows = pack(sizes, maxWidth: maxContentWidth)
                chosen = (rows, thumb)
                if measure(rows).height <= maxViewport { break }
            }
            layout.rows = chosen?.rows ?? []
            layout.metric = chosen?.metric ?? 0
        case .icons:
            let options: [CGFloat] = [92, 76, 62, 50]
            var chosen: (rows: [[Tile]], metric: CGFloat)?
            for base in options {
                let icon = (base * thumbnailScale).rounded()
                // App tiles draw their window cards, which are wider than an icon; sizing them as
                // icons made neighbours overlap and clipped the cards.
                let iconTile = CGSize(width: icon + 46, height: icon + tilePadding * 2 + 40)
                let appTile = CGSize(width: (icon * appCardWidthFactor).rounded() + tilePadding * 2,
                                     height: (icon * appCardHeightFactor).rounded() + 6 + appNameHeight + tilePadding * 2)
                let rows = pack(entries.map { ($0.id, $0.kind == .app ? appTile : iconTile) }, maxWidth: maxContentWidth)
                chosen = (rows, icon)
                if measure(rows).height <= maxViewport { break }
            }
            layout.rows = chosen?.rows ?? []
            layout.metric = chosen?.metric ?? 0
        case .titles:
            let width = min(max(screen.width * 0.42, 560), min(900, maxContentWidth))
            let rowHeight: CGFloat = 40
            layout.rows = entries.map { [Tile(id: $0.id, size: CGSize(width: width, height: rowHeight))] }
            layout.metric = rowHeight
        }

        var content = measure(layout.rows)
        if entries.isEmpty { content = CGSize(width: 420, height: 90) }
        content.width = max(content.width, max(minWidth, 420))
        layout.contentSize = content
        layout.viewportHeight = min(content.height, max(maxViewport, 120))
        layout.panelSize = CGSize(width: (content.width + outerPadding * 2).rounded(),
                                  height: (headerHeight + layout.viewportHeight + footerHeight + outerPadding * 0.5).rounded())
        return layout
    }
}

/// The state of one open switcher: what is listed, what is selected, what is typed.
/// Selection is kept by id, so a refresh, a close or a filter never moves it to another window.
@Observable
final class SwitcherSession {
    let trigger: SwitcherTrigger
    let appFilter: pid_t?
    /// The style the person chose. ⌘Tab's app row always uses icons (native muscle memory);
    /// an expanded app shows its windows as thumbnails unless the list style was chosen.
    let style: SwitcherStyle

    var effectiveStyle: SwitcherStyle {
        if trigger == .apps && expandedPID == nil { return .icons }
        if expandedPID != nil && style == .icons { return .thumbnails }
        return style
    }

    /// ⌘Tab's app row names only the selected app, like the system switcher.
    var namesOnlySelection: Bool { trigger == .apps && expandedPID == nil }
    /// Cocoa frame of the display the panel lives on.
    let screenFrame: CGRect
    let panelDisplayUUID: String?
    let reduceMotion: Bool

    private(set) var snapshot: SwitcherSnapshot
    private(set) var entries: [SwitcherEntry] = []
    private(set) var layout = SwitcherLayout()
    var selectedID: String?
    var hoveredID: String?
    private(set) var query = ""
    private(set) var isSearching = false
    /// ⌘Tab: the app whose windows are shown instead of the app list.
    private(set) var expandedPID: pid_t?

    /// Tile and button rectangles in the panel's top-left coordinate space, for the event tap's
    /// mouse hit-testing. Written by the views; never drives rendering.
    @ObservationIgnored var hitFrames: [String: CGRect] = [:]
    @ObservationIgnored private var ax: [pid_t: [SwitcherAXWindow]] = [:]
    /// Width of the first layout, so typing does not make the panel jump around.
    @ObservationIgnored private var firstWidth: CGFloat = 0

    init(trigger: SwitcherTrigger, appFilter: pid_t?, style: SwitcherStyle, snapshot: SwitcherSnapshot,
         screenFrame: CGRect, panelDisplayUUID: String?) {
        self.trigger = trigger
        self.appFilter = appFilter
        self.style = style
        self.snapshot = snapshot
        self.screenFrame = screenFrame
        self.panelDisplayUUID = panelDisplayUUID
        self.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        rebuild(keepSelection: false)
    }

    // MARK: - Derived

    var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return entries.firstIndex { $0.id == selectedID }
    }

    var selectedEntry: SwitcherEntry? {
        selectedIndex.map { entries[$0] }
    }

    /// The window an action or a preview applies to.
    var selectedWindow: SwitcherWindow? {
        guard let entry = selectedEntry else { return nil }
        return entry.windows.first { !$0.isMinimized } ?? entry.windows.first
    }

    var modeTitle: String {
        if let expandedPID, let entry = entries.first(where: { $0.pid == expandedPID }) { return entry.appName }
        switch trigger {
        case .windows: return appFilter == nil ? String(localized: "Windows") : (entries.first?.appName ?? String(localized: "Windows"))
        case .apps: return String(localized: "Apps")
        case .sameApp: return entries.first?.appName ?? String(localized: "This app")
        }
    }

    // MARK: - Inputs

    func replaceSnapshot(_ snapshot: SwitcherSnapshot) {
        self.snapshot = snapshot
        rebuild(keepSelection: true)
    }

    func applyAX(_ info: [pid_t: [SwitcherAXWindow]]) {
        ax.merge(info) { _, new in new }
        rebuild(keepSelection: true)
    }

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        isSearching = true
        rebuild(keepSelection: false)
    }

    func beginSearch() { isSearching = true }

    func expand(_ pid: pid_t) {
        guard trigger == .apps, expandedPID == nil else { return }
        expandedPID = pid
        firstWidth = 0
        rebuild(keepSelection: false)
        // In the app you are already in, the window you want is the previous one.
        if pid == snapshot.frontPID, entries.count > 1 {
            let next = entries.dropFirst().first(where: isSelectable) ?? entries[1]
            selectedID = next.id
        }
    }

    func collapse() {
        guard let pid = expandedPID else { return }
        expandedPID = nil
        firstWidth = 0
        rebuild(keepSelection: false)
        selectedID = entries.first { $0.pid == pid }?.id ?? selectedID
    }

    // MARK: - Selection

    func select(index: Int) {
        guard !entries.isEmpty else { selectedID = nil; return }
        let wrapped = ((index % entries.count) + entries.count) % entries.count
        selectedID = entries[wrapped].id
    }

    /// An entry the keyboard lands on: a window, or an app that has at least one. Apps without
    /// windows stay visible (and clickable) but Tab, arrows, Home/End and the opening selection
    /// walk past them, so a fast ⌘Tab never strands you on an app with nothing to show.
    private func isSelectable(_ entry: SwitcherEntry) -> Bool {
        entry.kind == .window || !entry.windows.isEmpty
    }

    private var selectable: [Bool] { entries.map(isSelectable) }

    /// Tab, arrows and Home/End reach every tile, windowless apps included (as with the system's
    /// ⌘Tab: Finder with no window open is still a place to go). Only the tile a session opens
    /// on, and the replacement for a vanished one, prefer apps that have windows.
    private var reachable: [Bool] { entries.map { _ in true } }

    func step(_ delta: Int) {
        if let index = SwitcherSelection.step(from: selectedIndex, delta: delta, selectable: reachable) {
            select(index: index)
        }
    }

    /// Home/End.
    func selectEdge(last: Bool) {
        if let index = SwitcherSelection.edge(last: last, selectable: reachable) { select(index: index) }
    }

    /// Up/down through the grid: the tile in the next row whose centre is nearest.
    func stepRow(_ delta: Int) {
        let rows = layout.rows
        guard !rows.isEmpty, let selectedID else { step(delta); return }
        guard let rowIndex = rows.firstIndex(where: { $0.contains { $0.id == selectedID } }) else { return }
        let target = rowIndex + delta
        guard rows.indices.contains(target) else {
            // Wrap to the first/last row, like the linear Tab order does.
            let wrapped = delta > 0 ? 0 : rows.count - 1
            guard wrapped != rowIndex else { return }
            self.selectedID = nearest(in: rows[wrapped], to: center(of: selectedID, in: rows[rowIndex]))
            return
        }
        self.selectedID = nearest(in: rows[target], to: center(of: selectedID, in: rows[rowIndex]))
    }

    private func center(of id: String, in row: [SwitcherLayout.Tile]) -> CGFloat {
        let total = row.reduce(0) { $0 + $1.size.width } + SwitcherLayout.gap * CGFloat(row.count - 1)
        var x = -total / 2
        for tile in row {
            if tile.id == id { return x + tile.size.width / 2 }
            x += tile.size.width + SwitcherLayout.gap
        }
        return 0
    }

    private func nearest(in row: [SwitcherLayout.Tile], to x: CGFloat) -> String? {
        let total = row.reduce(0) { $0 + $1.size.width } + SwitcherLayout.gap * CGFloat(row.count - 1)
        var cursor = -total / 2
        var best: (String, CGFloat)?
        for tile in row {
            let distance = abs(cursor + tile.size.width / 2 - x)
            if distance < (best?.1 ?? .infinity) { best = (tile.id, distance) }
            cursor += tile.size.width + SwitcherLayout.gap
        }
        return best?.0
    }

    // MARK: - Building the list

    /// On-screen windows whose capture came back fully transparent (invisible helper windows).
    var transparentWindowIDs: Set<CGWindowID> {
        Set(snapshot.windows.lazy
            .filter { $0.isOnscreen && Thumbnails.shared.entry(for: $0.id)?.isTransparent == true }
            .map(\.id))
    }

    /// Windows after AX facts: minimized ones added, invisible helpers removed.
    private func mergedWindows() -> [SwitcherWindow] {
        var windows = snapshot.windows
        let known = Set(windows.map(\.id))
        let visibleSpaces = Set(snapshot.displays.map(\.currentSpaceID))
        for (pid, axWindows) in ax where !axWindows.isEmpty {
            let axByID = Dictionary(axWindows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for index in windows.indices where windows[index].pid == pid {
                if let info = axByID[windows[index].id] {
                    windows[index].isMinimized = info.isMinimized
                    windows[index].isFullscreen = windows[index].isFullscreen || info.isFullscreen
                    if windows[index].title.isEmpty, let title = info.title { windows[index].title = title }
                }
            }
            // On-screen windows the app does not list as windows are helpers and overlays.
            windows.removeAll { window in
                window.pid == pid && window.isOnscreen && !window.isHidden
                    && window.spaceIDs.contains(where: { visibleSpaces.contains($0) })
                    && axByID[window.id] == nil
            }
            windows.removeAll { window in
                window.pid == pid && (axByID[window.id]?.subrole == "AXUnknown")
            }
            // Minimized windows belong to no Space, so the snapshot never saw them.
            for info in axWindows where info.isMinimized && !known.contains(info.id) {
                guard let base = snapshot.windows.first(where: { $0.pid == pid })
                        ?? snapshot.regularApps.first(where: { $0.processIdentifier == pid }).map({ app in
                            SwitcherWindow(id: 0, pid: pid, appName: app.localizedName ?? "?",
                                           bundleID: app.bundleIdentifier, title: "", frame: .zero, spaceIDs: [],
                                           isMinimized: true, isHidden: app.isHidden, isFullscreen: false,
                                           isOnscreen: false, displayUUID: nil, zIndex: Int.max / 2)
                        })
                else { continue }
                let frame = info.frame ?? CGRect(x: 0, y: 0, width: 800, height: 500)
                guard frame.width >= 50, frame.height >= 50 else { continue }
                windows.append(SwitcherWindow(
                    id: info.id, pid: pid, appName: base.appName, bundleID: base.bundleID,
                    title: info.title ?? "", frame: frame, spaceIDs: [], isMinimized: true,
                    isHidden: base.isHidden, isFullscreen: false, isOnscreen: false,
                    displayUUID: CGS.shared.display(containing: frame)?.uuid, zIndex: Int.max / 2))
            }
        }
        // Windows a capture proved fully transparent are not windows anyone can see. Only on-screen
        // windows count: a window on another Space or a hidden app captures empty while real.
        let transparent = transparentWindowIDs
        windows.removeAll { transparent.contains($0.id) }
        let ranks = SwitcherMRU.shared.windowRanks()
        return windows.sorted { lhs, rhs in
            let l = ranks[lhs.id] ?? (100_000 + min(lhs.zIndex, 1_000_000))
            let r = ranks[rhs.id] ?? (100_000 + min(rhs.zIndex, 1_000_000))
            return l < r
        }
    }

    private func badges(for window: SwitcherWindow) -> [SwitcherBadge] {
        var out: [SwitcherBadge] = []
        if window.isMinimized { out.append(.minimized) }
        if window.isHidden { out.append(.hidden) }
        if window.isFullscreen { out.append(.fullscreen) }
        if window.spaceIDs.count > 1 {
            out.append(.allSpaces)
        } else if !window.isFullscreen, !window.isMinimized, !snapshot.isOnVisibleSpace(window),
                  let space = snapshot.homeSpace(of: window) {
            out.append(.otherSpace(Store.shared.name(for: space)))
        }
        if snapshot.displays.count > 1, let uuid = window.displayUUID, uuid != panelDisplayUUID,
           let display = snapshot.displays.first(where: { $0.uuid == uuid }) {
            out.append(.otherDisplay(Design.cleanDisplayName(display.name)))
        }
        return out
    }

    private func windowEntry(_ window: SwitcherWindow) -> SwitcherEntry {
        SwitcherEntry(id: "w\(window.id)", kind: .window, pid: window.pid, appName: window.appName,
                      bundleID: window.bundleID, windows: [window], badges: badges(for: window))
    }

    private func buildEntries() -> [SwitcherEntry] {
        let windows = mergedWindows()
        if let expandedPID {
            return windows.filter { $0.pid == expandedPID }.map(windowEntry)
        }
        switch trigger {
        case .windows:
            let list = appFilter.map { pid in windows.filter { $0.pid == pid } } ?? windows
            return list.map(windowEntry)
        case .sameApp:
            guard let pid = appFilter ?? snapshot.frontPID else { return [] }
            return windows.filter { $0.pid == pid }.map(windowEntry)
        case .apps:
            var byPID: [pid_t: [SwitcherWindow]] = [:]
            var order: [pid_t] = []
            for window in windows {
                if byPID[window.pid] == nil { order.append(window.pid) }
                byPID[window.pid, default: []].append(window)
            }
            for app in snapshot.regularApps where byPID[app.processIdentifier] == nil {
                order.append(app.processIdentifier)
                byPID[app.processIdentifier] = []
            }
            let appRanks = SwitcherMRU.shared.appRanks()
            let firstSeen = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            let sorted = order.sorted { lhs, rhs in
                let l = appRanks[lhs] ?? (10_000 + (firstSeen[lhs] ?? 0))
                let r = appRanks[rhs] ?? (10_000 + (firstSeen[rhs] ?? 0))
                return l < r
            }
            return sorted.compactMap { pid -> SwitcherEntry? in
                let list = byPID[pid] ?? []
                let app = snapshot.regularApps.first { $0.processIdentifier == pid }
                let name = list.first?.appName ?? app?.localizedName ?? "?"
                let hidden = list.first?.isHidden ?? app?.isHidden ?? false
                var badges: [SwitcherBadge] = []
                if !list.isEmpty { badges.append(.windowCount(list.count)) }
                if hidden { badges.append(.hidden) }
                if !list.isEmpty, list.allSatisfy(\.isMinimized) { badges.append(.minimized) }
                return SwitcherEntry(id: "a\(pid)", kind: .app, pid: pid, appName: name,
                                     bundleID: list.first?.bundleID ?? app?.bundleIdentifier,
                                     windows: list, badges: badges)
            }
        }
    }

    /// Rebuild entries and layout. With `keepSelection` the selected window stays selected;
    /// if it vanished, the tile now at its old index is selected instead.
    func rebuild(keepSelection: Bool) {
        let previousID = selectedID
        let previousIndex = selectedIndex
        var list = buildEntries()

        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            list = list.enumerated()
                .compactMap { offset, entry in SwitcherSearch.score(entry: entry, query: trimmed).map { (entry, $0, offset) } }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
                .map(\.0)
        }
        if list != entries { entries = list }
        // Same surface + screen the panel's views resolve, so the cached style is shared.
        let theme = AppearanceStore.shared.surface(.switcher, screen: AppearanceScreen.display(panelDisplayUUID) ?? .reference)
        let next = SwitcherLayout.compute(entries: list, style: effectiveStyle, screen: screenFrame,
                                          minWidth: isSearching ? firstWidth : 0,
                                          thumbnailScale: theme.thumbnailMultiplier)
        if firstWidth == 0 { firstWidth = next.contentSize.width }
        if next != layout { layout = next }

        if keepSelection, let previousID, list.contains(where: { $0.id == previousID }) {
            return
        }
        if keepSelection, let previousIndex, !list.isEmpty {
            let index = SwitcherSelection.replacement(near: previousIndex, selectable: list.map(isSelectable))
            selectedID = index.map { list[$0].id }
            return
        }
        if !trimmed.isEmpty {
            // The best match, even an app without windows: typing its name is asking for it.
            selectedID = list.first?.id
            return
        }
        selectedID = SwitcherSelection.edge(last: false, selectable: list.map(isSelectable)).map { list[$0].id }
            ?? list.first?.id
    }

    /// Hold sessions open on the second tile: the window (or app) you were in before.
    func selectDefault(reverse: Bool) {
        guard let first = entries.first else { selectedID = nil; return }
        let firstIsCurrent: Bool
        switch first.kind {
        case .window: firstIsCurrent = first.window?.id == snapshot.frontWindowID
        case .app: firstIsCurrent = first.pid == snapshot.frontPID
        }
        let index = SwitcherSelection.defaultIndex(selectable: selectable, firstIsCurrent: firstIsCurrent,
                                                   reverse: reverse)
        selectedID = index.map { entries[$0].id }
    }
}

// MARK: - Self-test (layout)

extension SwitcherSelfTest {
    /// Tile geometry against what the views draw, with synthetic windows (no WindowServer).
    static func layoutChecks() -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let pad = SwitcherLayout.tilePadding
        func window(_ id: CGWindowID, _ width: CGFloat, _ height: CGFloat) -> SwitcherWindow {
            SwitcherWindow(id: id, pid: 100 + pid_t(id), appName: "App \(id)", bundleID: nil, title: "Window \(id)",  // l10n-ignore
                           frame: CGRect(x: 0, y: 0, width: width, height: height), spaceIDs: [1],
                           isMinimized: false, isHidden: false, isFullscreen: false, isOnscreen: true,
                           displayUUID: nil, zIndex: Int(id))
        }
        let apps = (1...20).map { index -> SwitcherEntry in
            let windows = index % 3 == 0 ? [] : [window(CGWindowID(index), 1200, 800)]
            return SwitcherEntry(id: "a\(index)", kind: .app, pid: pid_t(index), appName: "App \(index)",
                                 bundleID: nil, windows: windows, badges: [])
        }
        for screen in [CGRect(x: 0, y: 0, width: 1470, height: 956), CGRect(x: 0, y: 0, width: 1280, height: 800)] {
            let layout = SwitcherLayout.compute(entries: apps, style: .icons, screen: screen)
            let metric = layout.metric
            let tiles = layout.rows.joined()
            // AppTileContent draws a card metric × 1.9 wide and metric × 1.25 tall, the 6 pt gap,
            // the 12 pt name, inside the vertical padding.
            let fits = tiles.allSatisfy {
                $0.size.width >= (metric * SwitcherLayout.appCardWidthFactor).rounded() + 2 * pad
                    && $0.size.height >= (metric * SwitcherLayout.appCardHeightFactor).rounded() + 6
                        + SwitcherLayout.appNameHeight + 2 * pad
            }
            checks.append(("⌘Tab app tiles hold their window cards at \(Int(screen.width)) pt", fits))
            let rowWidths = layout.rows.map { row in row.reduce(0) { $0 + $1.size.width } + SwitcherLayout.gap * CGFloat(row.count - 1) }
            checks.append(("⌘Tab rows fit the panel at \(Int(screen.width)) pt",
                           rowWidths.allSatisfy { $0 <= layout.contentSize.width + 0.5 }
                           && layout.panelSize.width <= screen.width))
        }
        let ultrawide = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let many = (1...12).map { index -> SwitcherEntry in
            let w = window(CGWindowID(index), 1600, 1000)
            return SwitcherEntry(id: "w\(index)", kind: .window, pid: w.pid, appName: w.appName, bundleID: nil,
                                 windows: [w], badges: [])
        }
        let wide = SwitcherLayout.compute(entries: many, style: .thumbnails, screen: ultrawide)
        checks.append(("ultrawide: panel capped", wide.panelSize.width <= SwitcherLayout.maxPanelContentWidth + 1))
        checks.append(("ultrawide: thumbnails capped", wide.metric <= SwitcherLayout.maxThumbnail))
        let portrait = [window(1, 600, 1400)].map {
            SwitcherEntry(id: "w1", kind: .window, pid: $0.pid, appName: $0.appName, bundleID: nil, windows: [$0], badges: [])
        }
        let narrow = SwitcherLayout.compute(entries: portrait, style: .thumbnails,
                                            screen: CGRect(x: 0, y: 0, width: 1280, height: 720))
        checks.append(("portrait window tile wide enough for a caption",
                       (narrow.rows.first?.first?.size.width ?? 0) >= SwitcherLayout.minThumbnailTileWidth))
        checks.append(("hit-test viewport sits between header and footer",
                       narrow.viewportRect.minY == SwitcherLayout.headerHeight
                       && narrow.viewportRect.height == narrow.viewportHeight))
        return checks
    }
}
