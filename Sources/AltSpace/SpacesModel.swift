import Foundation
import AppKit
import SwiftUI

/// Everything the three panels read: the Space topology, the windows on each Space,
/// and the metadata the user gave each Space.
final class SpacesModel: ObservableObject {
    static let shared = SpacesModel()

    @Published private(set) var displays: [DisplaySpaces] = []
    @Published private(set) var spaces: [SpaceRef] = [] { didSet { visibleCache = nil } }
    @Published private(set) var windows: [WindowInfo] = [] { didSet { visibleCache = nil } }
    @Published var filter: String = "" { didSet { if filter != oldValue { visibleCache = nil } } }
    @Published var selection: Int = 0

    /// `visibleSpaces` is read once per card per render; memoise it per (filter, topology).
    private var visibleCache: [SpaceRef]?

    private var windowSpaceMap: [CGWindowID: [CGSSpaceID]] = [:]
    private var timer: Timer?
    /// Spaces visited before the current one, most recent last.
    private var history: [SpaceRef] = []
    private var lastWrittenAt: Date = .distantPast

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard Panels.shared.isVisible else { return }
            self?.refresh()
            self?.prefetchThumbnails()
        }
    }

    // MARK: - State

    var currentSpace: SpaceRef? {
        for display in displays {
            if let space = spaces.first(where: { $0.id == display.currentSpaceID }) { return space }
        }
        return nil
    }

    func windows(on space: SpaceRef) -> [WindowInfo] {
        windows.filter { $0.spaceIDs.contains(space.id) }
    }

    /// Spaces matching `filter` (name, note, number, app, window title), in Mission Control order.
    var visibleSpaces: [SpaceRef] {
        if let visibleCache { return visibleCache }
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let result = query.isEmpty ? spaces : spaces.filter { matchScore(for: $0, query: query) != nil }
        visibleCache = result
        return result
    }

    /// Spotlight-style relevance of a Space for a query (see `OverviewSearch`); nil is no match.
    func matchScore(for space: SpaceRef, query: String) -> Int? {
        let list = windows(on: space)
        return OverviewSearch.score(query: query, number: space.number, name: Store.shared.name(for: space),
                                    apps: Array(Set(list.map(\.app))), note: Store.shared.meta(for: space).note ?? "",
                                    titles: list.map(\.title))
    }

    /// Spaces ranked by relevance for `query` (ties keep Mission Control order). Quick switch list.
    func rankedSpaces(for query: String) -> [SpaceRef] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return spaces }
        return OverviewSearch.rank(spaces) { matchScore(for: $0, query: query) }
    }

    /// Index in `visibleSpaces` of the most relevant match, for the overview's selection.
    func bestVisibleIndex() -> Int {
        let visible = visibleSpaces
        guard let best = rankedSpaces(for: filter).first, let index = visible.firstIndex(of: best) else { return 0 }
        return index
    }

    func filteredWindows() -> [WindowInfo] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return windows }
        return windows.filter {
            $0.title.lowercased().contains(query) || $0.app.lowercased().contains(query)
        }
    }

    // MARK: - Refresh

    func refresh() {
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map)
        // Publish only what changed: the 3-second refresh would otherwise re-render every card.
        if displays != self.displays { self.displays = displays }
        if spaces != self.spaces { self.spaces = spaces }
        self.windowSpaceMap = map
        if windows != self.windows { self.windows = windows }
        if selection >= visibleSpaces.count { selection = max(0, visibleSpaces.count - 1) }
        writeStateFile()
    }

    /// Metadata changed outside a refresh; make the mirror on disk tell the truth now.
    func invalidateState() {
        lastWrittenAt = .distantPast
        writeStateFile()
    }

    // MARK: - State file

    /// Mirror of what the app knows, for the MCP server, Shortcuts and scripts.
    /// Cheap enough to rewrite on every refresh, but throttled to twice a second.
    private func writeStateFile() {
        let now = Date()
        guard now.timeIntervalSince(lastWrittenAt) > 0.5 else { return }
        lastWrittenAt = now
        let payload: [String: Any] = [
            "current": currentSpace.map { Store.shared.name(for: $0) } ?? "",
            "displays": displays.map { display in
                [
                    "uuid": display.uuid,
                    "name": display.name,
                    "spaces": spaces.filter { $0.displayUUID == display.uuid }.map { space in
                        [
                            "id": space.id,
                            "number": space.number,
                            "name": Store.shared.name(for: space),
                            "symbol": Store.shared.symbol(for: space),
                            "color": Store.shared.meta(for: space).color ?? "",
                            "note": Store.shared.meta(for: space).note ?? "",
                            "isCurrent": space.id == display.currentSpaceID,
                            "isFullscreen": space.isFullscreen,
                            "apps": Array(Set(windows(on: space).map(\WindowInfo.app))).sorted(),
                            "windows": windows(on: space).map { window in
                                ["pid": window.pid, "app": window.app, "title": window.title]
                            },
                        ] as [String: Any]
                    },
                ] as [String: Any]
            },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/state.json")
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Actions

    func switchTo(_ space: SpaceRef, follow: Bool = false) {
        if let current = currentSpace, current.id != space.id {
            history.append(current)
            if history.count > 20 { history.removeFirst() }
        }
        let from = currentSpace
        // Our own panels must be out of the frame before the transition captures the screen.
        Panels.shared.closeAll(animated: false)

        var result: Int32 = 0
        SpaceTransition.shared.perform(from: from, to: space) {
            result = CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID)
            // The WindowServer occasionally drops a switch issued while a panel is animating out;
            // verify against the real state instead of trusting the return code.
            if CGS.shared.currentSpaceID(on: space.displayUUID) != space.id {
                result = CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID)
            }
        }
        HotkeyLog.write("switch to=\(space.number) display=\(space.displayUUID.prefix(8)) result=\(result) landed=\(CGS.shared.currentSpaceID(on: space.displayUUID) == space.id)")
        refresh()
    }

    func switchTo(number: Int) {
        guard let space = spaces.first(where: { $0.number == number }) else {
            HotkeyLog.write("jump \(number): no space (have \(spaces.count))")
            return
        }
        HotkeyLog.write("jump \(number): id=\(space.id) display=\(space.displayUUID) current=\(currentSpace?.number ?? -1)")
        switchTo(space)
    }

    /// Go to the Space the window lives on, then raise it. If the window is already on the
    /// visible Space, only raise it — never jump to another Space that also lists it.
    func focus(_ window: WindowInfo) {
        Panels.shared.closeAll()
        guard let target = CGS.targetSpace(for: window, spaces: spaces) else {
            CGS.shared.focus(window: window, spaces: spaces)
            return
        }
        guard CGS.shared.currentSpaceID(on: target.displayUUID) != target.id else {
            CGS.shared.focus(window: window, spaces: spaces)
            return
        }
        switchSpaceForFocus(to: target)
        waitForSpace(target, attempts: 0) { [weak self] in
            guard let self else { return }
            CGS.shared.focus(window: window, spaces: self.spaces)
        }
    }

    /// TRANSITION HOOK — the single place where focusing a window changes Space. The Space
    /// transition owner can wrap this call (e.g. `SpaceTransition.shared.perform(from:to:)`).
    private func switchSpaceForFocus(to target: SpaceRef) {
        Panels.shared.closeAll(animated: false)
        SpaceTransition.shared.perform(from: nil, to: target) {
            _ = CGS.shared.switchTo(spaceID: target.id, on: target.displayUUID)
        }
    }

    /// The switch is synchronous on this macOS, but the WindowServer settles a beat later;
    /// poll the real state instead of guessing with a fixed delay.
    private func waitForSpace(_ target: SpaceRef, attempts: Int, then action: @escaping () -> Void) {
        if CGS.shared.currentSpaceID(on: target.displayUUID) == target.id || attempts >= 12 {
            action()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForSpace(target, attempts: attempts + 1, then: action)
        }
    }

    /// Steps the highlighted card, clamped, for hold-to-cycle.
    func advanceSelection(by delta: Int) {
        let count = visibleSpaces.count
        guard count > 0 else { return }
        // Rotative: past the last item comes the first one, so ⌃Tab/⌥Tab never dead-ends.
        selection = ((selection + delta) % count + count) % count
    }

    /// Selection rotation over an arbitrary list length (used by the window switcher, whose
    /// list is not `visibleSpaces`).
    func advanceSelection(by delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = ((selection + delta) % count + count) % count
    }

    /// Move through the Spaces in Mission Control order, staying on the current display.
    func step(by delta: Int) {
        let order = spaces.filter { $0.displayUUID == currentSpace?.displayUUID }
        guard !order.isEmpty else { return }
        let index = order.firstIndex { $0.id == currentSpace?.id } ?? 0
        let next = (index + delta + order.count) % order.count
        switchTo(order[next])
    }

    /// Back to the Space you were on before, like ⌃⌥Tab in Spacepal.
    func goBack() {
        guard let previous = history.popLast() else { return }
        // Goes through switchTo so the jump animates and the Space we leave becomes the next
        // "back" target: pressing it twice flips between the two.
        switchTo(previous)
    }

    /// Opens a link in a brand-new window, so it lands on the Space shown now instead of
    /// on whichever Space holds the browser's last used window.
    func openInNewWindow(_ url: URL) {
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            NSWorkspace.shared.open(url)
            return
        }
        let name = browser.deletingPathExtension().lastPathComponent
        let chromiumLike = ["Chrome", "Chromium", "Brave", "Edge", "Vivaldi", "Opera", "Arc", "Dia", "Comet", "Thorium"]
        if chromiumLike.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = ["--new-window", url.absoluteString]
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: configuration)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Hands the front window to another Space. `WindowMover` knows the two doors that still
    /// exist on this macOS: a process-wide assignment when the app owns one window, and a real
    /// titlebar drag otherwise.
    func moveFrontWindow(to space: SpaceRef) -> Bool {
        guard let window = CGS.shared.frontWindow() else { return false }
        let result = WindowMover.move(window.id, to: space.id, displayUUID: space.displayUUID)
        refresh()
        if case .success = result { return true }
        HotkeyLog.write("move window failed: \(result)")
        return false
    }

    // MARK: - Thumbnails

    /// The windows worth showing on a Space card: top-most first, only the ones that actually
    /// intersect that Space's display (an app can own windows on two screens), without the
    /// invisible helper windows a capture proved fully transparent, and without exact duplicates
    /// stacked under the window on top (tabbed apps keep one window per tab at the same frame).
    func cardWindows(for space: SpaceRef, limit: Int = 8) -> [WindowInfo] {
        let bounds = CGS.shared.displayBounds(uuid: space.displayUUID)
        var seen: Set<String> = []
        let list = windows(on: space).filter { window in
            if let bounds, !window.frame.intersects(bounds.insetBy(dx: -2, dy: -2)) { return false }
            if Thumbnails.shared.entry(for: window.id)?.isTransparent == true { return false }
            let key = "\(window.pid)|\(window.frame.integral)"
            return seen.insert(key).inserted
        }
        return Array(list.prefix(limit))
    }

    /// The rectangle a card should normalise against, in Quartz coordinates.
    func canvas(for space: SpaceRef) -> CGRect? {
        CGS.shared.displayBounds(uuid: space.displayUUID)
    }

    func prefetchThumbnails(maxPixels: CGFloat = 900) {
        let ids = spaces.flatMap { cardWindows(for: $0).map(\.id) }
        // Tiles observe their own thumbnail slot; only a window that turned out to be invisible
        // changes the card layout, so republish only in that case.
        // A panel is on screen: keep these windows live, so a playing video moves instead of
        // turning into a slideshow. Closed panels fall back to the cheap cache.
        if Panels.shared.isVisible {
            Thumbnails.shared.startLive(ids)
        }
        let before = Set(ids.filter { Thumbnails.shared.entry(for: $0)?.isTransparent == true })
        Thumbnails.shared.refresh(ids, maxPixels: maxPixels) { [weak self] in
            let after = Set(ids.filter { Thumbnails.shared.entry(for: $0)?.isTransparent == true })
            if after != before { self?.objectWillChange.send() }
        }
    }
}
