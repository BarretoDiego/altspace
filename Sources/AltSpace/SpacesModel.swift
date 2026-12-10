// SPDX-License-Identifier: GPL-3.0-or-later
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
    /// Runs only while a surface is open (`setPolling`); nothing wakes the app every 3 s otherwise.
    private var timer: Timer?
    /// Per display: the Spaces it showed before its current one, most recent last. Fed from every
    /// Space change the refresh sees (our switches, native swipes, ⌃→), pruned of removed Spaces.
    private var history: [String: [CGSSpaceID]] = [:]
    private var lastWrittenAt: Date = .distantPast
    private var activeCache: (uuid: String?, at: CFTimeInterval)?

    /// Offscreen renders and selftests: set before the first `shared` access. The model then reads
    /// nothing from the WindowServer and writes no state file; `loadSample` fills it.
    static var sampleMode = false
    private var sampleBounds: [String: CGRect] = [:]
    private var sampleActiveDisplay: String?

    /// Tile size (pixels) the overview's cards draw windows at; live previews capture at this size.
    var liveTilePixels: CGFloat = 400

    /// Windows a surface asked `WindowMover` to carry, drawn on their destination Space until the
    /// move ends (`endPendingMove`), so the surface shows where the window is going while the real
    /// move runs out of sight underneath.
    private var pendingMoves: [CGWindowID: CGSSpaceID] = [:]

    private init() {
        guard !Self.sampleMode else { return }
        refresh()
        // NSWorkspace posts this on its own centre only; on `.default` it never arrived. The
        // model itself is refreshed on every Space change by `StatusItemController`; this one
        // only matters while a surface shows the cards: the windows on screen changed, so
        // retarget its live previews (refreshed first: observer order is not guaranteed).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, Self.surfaceVisible else { return }
            self.refresh()
            self.prefetchThumbnails()
        }
        // The Space flips a carry made were ignored (`refresh`); read where everything settled.
        NotificationCenter.default.addObserver(forName: WindowMover.drivingEnded, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        // Starts the warm-cache capture of windows as their apps lose focus.
        _ = Thumbnails.shared
    }

    /// A surface that shows Space cards is open: the overview or the Mission Control surface.
    static var surfaceVisible: Bool {
        Panels.shared.isOverviewVisible || MissionControlSurface.shared.isVisible
    }

    /// Refresh the topology every 3 s while a panel is open; stop when it closes.
    func setPolling(_ on: Bool) {
        if on {
            guard timer == nil, !Self.sampleMode else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                self?.refresh()
                self?.prefetchThumbnails()
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    // MARK: - State

    /// The display the person is working on: the one holding our key window (an open surface they
    /// are typing into), else the one holding the frontmost app's front window, else the one under
    /// the pointer. Memoised for 150 ms — it is read by several views in one render pass.
    var activeDisplayUUID: String? {
        if Self.sampleMode { return sampleActiveDisplay ?? displays.first?.uuid }
        guard displays.count > 1 else { return displays.first?.uuid }
        let now = CACurrentMediaTime()
        if let activeCache, now - activeCache.at < 0.15 { return activeCache.uuid }
        let uuid = resolveActiveDisplay()
        activeCache = (uuid, now)
        return uuid
    }

    private func resolveActiveDisplay() -> String? {
        let known = Set(displays.map(\.uuid))
        if let key = NSApp?.keyWindow, key.contentView != nil,
           let uuid = key.screen?.displayUUID, known.contains(uuid) {
            return uuid
        }
        if let front = CGS.shared.frontWindow(),
           let display = CGS.shared.display(containing: front.frame), known.contains(display.uuid) {
            return display.uuid
        }
        let mouse = NSEvent.mouseLocation
        if let uuid = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.displayUUID,
           known.contains(uuid) {
            return uuid
        }
        return displays.first?.uuid
    }

    /// The Space shown on `displayUUID` right now.
    func currentSpace(on displayUUID: String) -> SpaceRef? {
        guard let id = displays.first(where: { $0.uuid == displayUUID })?.currentSpaceID else { return nil }
        return spaces.first { $0.id == id }
    }

    /// The current Space of the active display (`activeDisplayUUID`), so "next", "back", the
    /// overview's focus and every "this Space" command follow the screen the person works on.
    var currentSpace: SpaceRef? {
        if let uuid = activeDisplayUUID, let space = currentSpace(on: uuid) { return space }
        for display in displays {
            if let space = currentSpace(on: display.uuid) { return space }
        }
        return nil
    }

    /// The display's rectangle in Quartz coordinates.
    func displayBounds(uuid: String) -> CGRect? {
        if Self.sampleMode { return sampleBounds[uuid] }
        return CGS.shared.displayBounds(uuid: uuid)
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
        guard !Self.sampleMode else { return }
        // A carry flips the real Spaces and puts them back; reading mid-way would flash the
        // wrong current Space on every surface and push it onto the "back" history.
        guard !WindowMover.isDrivingSpaces else { return }
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = applyingPendingMoves(CGS.shared.windows(spaceMap: map))
        recordHistory(from: self.displays, to: displays, spaces: spaces)
        // Publish only what changed: the 3-second refresh would otherwise re-render every card.
        if displays != self.displays { self.displays = displays }
        if spaces != self.spaces {
            self.spaces = spaces
            Store.shared.assignDefaultColors(to: spaces)
        }
        if map.count != windowSpaceMap.count || windows != self.windows {
            Thumbnails.shared.prune(keeping: Set(map.keys))
        }
        self.windowSpaceMap = map
        if windows != self.windows { self.windows = windows }
        if selection >= visibleSpaces.count { selection = max(0, visibleSpaces.count - 1) }
        writeStateFile()
    }

    // MARK: - Moves in flight

    /// Shows `windowID` on `spaceID` right away (animated by the caller's transaction).
    func beginPendingMove(_ windowID: CGWindowID, to spaceID: CGSSpaceID) {
        pendingMoves[windowID] = spaceID
        let moved = applyingPendingMoves(windows)
        if moved != windows { windows = moved }
    }

    /// The move finished or failed: draw the window where the WindowServer really has it.
    func endPendingMove(_ windowID: CGWindowID) {
        guard pendingMoves.removeValue(forKey: windowID) != nil else { return }
        refresh()
    }

    private func applyingPendingMoves(_ list: [WindowInfo]) -> [WindowInfo] {
        guard !pendingMoves.isEmpty else { return list }
        return list.map { window in
            guard let target = pendingMoves[window.id], window.spaceIDs != [target] else { return window }
            return WindowInfo(id: window.id, pid: window.pid, app: window.app, title: window.title,
                              frame: window.frame, spaceIDs: [target])
        }
    }

    /// Offscreen renders and selftests (`sampleMode`): a fixed topology.
    func loadSample(displays: [DisplaySpaces], spaces: [SpaceRef], windows: [WindowInfo],
                    bounds: [String: CGRect], activeDisplay: String? = nil) {
        recordHistory(from: self.displays, to: displays, spaces: spaces)
        self.displays = displays
        self.spaces = spaces
        self.windows = windows
        sampleBounds = bounds
        sampleActiveDisplay = activeDisplay
        Store.shared.assignDefaultColors(to: spaces)
    }

    /// Every display whose current Space changed since the last refresh pushes the Space it left.
    private func recordHistory(from old: [DisplaySpaces], to new: [DisplaySpaces], spaces: [SpaceRef]) {
        let alive = Set(spaces.map(\.id))
        for display in new {
            var stack = (history[display.uuid] ?? []).filter { alive.contains($0) }
            if let before = old.first(where: { $0.uuid == display.uuid }),
               before.currentSpaceID != display.currentSpaceID, alive.contains(before.currentSpaceID) {
                stack.removeAll { $0 == before.currentSpaceID }
                stack.append(before.currentSpaceID)
                if stack.count > 20 { stack.removeFirst(stack.count - 20) }
            }
            history[display.uuid] = stack
        }
        for uuid in history.keys where !new.contains(where: { $0.uuid == uuid }) { history[uuid] = nil }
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
        guard !Self.sampleMode else { return }
        let now = Date()
        guard now.timeIntervalSince(lastWrittenAt) > 0.5 else { return }
        lastWrittenAt = now
        let payload: [String: Any] = [
            "current": currentSpace.map { Store.shared.apiName(for: $0) } ?? "",
            "displays": displays.map { display in
                [
                    "uuid": display.uuid,
                    "name": display.name,
                    "spaces": spaces.filter { $0.displayUUID == display.uuid }.map { space in
                        [
                            "id": space.id,
                            "number": space.number,
                            "name": Store.shared.apiName(for: space),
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
        // The Space the transition leaves is the one on the target's display, not the first display's.
        let from = currentSpace(on: space.displayUUID)
        // Started from one of our panels: AltSpace holds the keyboard, and a Space change does not
        // hand it on. Focus the top window of the Space we land on once it is there.
        let handFocus = NSApp?.isActive == true
        if let from, from.id != space.id { keepPictureOfFrontWindow(leaving: from) }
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
        if handFocus { focusTopWindow(of: space) }
    }

    /// Switch while one of our full-screen surfaces stays up (it is on every Space): no transition,
    /// no closing and reopening of the surface.
    func switchUnderSurface(to space: SpaceRef) {
        if let from = currentSpace(on: space.displayUUID), from.id != space.id { keepPictureOfFrontWindow(leaving: from) }
        let result = CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID)
        HotkeyLog.write("switch under surface to=\(space.number) result=\(result)")
        refresh()
    }

    /// The window in front on the Space being left goes out of sight; capture it first so the
    /// overview shows its real picture later instead of a ghost.
    private func keepPictureOfFrontWindow(leaving space: SpaceRef) {
        guard let front = cardWindows(for: space, limit: 1).first else { return }
        Thumbnails.shared.captureBeforeHiding(front.id)
    }

    /// Once the switch has landed, raise the top-most window of the Space (only that window).
    private func focusTopWindow(of space: SpaceRef) {
        waitForSpace(space, attempts: 0) { [weak self] in
            guard let self, let top = self.cardWindows(for: space, limit: 1).first else { return }
            CGS.shared.focus(window: top, spaces: self.spaces)
        }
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

    /// Move through the Spaces in Mission Control order, staying on the active display.
    func step(by delta: Int) {
        guard let display = activeDisplayUUID else { return }
        let order = spaces.filter { $0.displayUUID == display }
        guard !order.isEmpty else { return }
        let current = currentSpace(on: display)
        let index = order.firstIndex { $0.id == current?.id } ?? 0
        let next = (index + delta + order.count) % order.count
        switchTo(order[next])
    }

    /// Back to the Space the active display showed before, like ⌃⌥Tab in Spacepal.
    func goBack() {
        guard let display = activeDisplayUUID else { return }
        let current = currentSpace(on: display)?.id
        var stack = history[display] ?? []
        while let id = stack.popLast() {
            guard id != current, let previous = spaces.first(where: { $0.id == id }) else { continue }
            history[display] = stack
            // Goes through switchTo so the jump animates; the refresh after it records the Space we
            // leave, so pressing it twice flips between the two.
            switchTo(previous)
            return
        }
        history[display] = stack
    }

    /// The display's history, oldest first. Selftests.
    func history(on displayUUID: String) -> [CGSSpaceID] { history[displayUUID] ?? [] }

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
        // With one of our panels in front, "the front window" is the one that was in front when it
        // opened, not one of ours (or our Settings window).
        let ours = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        guard let window = ours ? Panels.shared.previousFrontWindow : CGS.shared.frontWindow() else { return false }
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
        let bounds = displayBounds(uuid: space.displayUUID)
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
        displayBounds(uuid: space.displayUUID)
    }

    func prefetchThumbnails(maxPixels: CGFloat = 900) {
        guard !Self.sampleMode else { return }
        let cards = spaces.flatMap { cardWindows(for: $0) }
        let ids = cards.map(\.id)
        // A surface with Space cards is on screen (the overview or the Mission Control surface): keep
        // the windows that are on screen live, so a playing video moves instead of turning into a
        // slideshow. Windows on hidden Spaces keep the last real picture the cache holds.
        if Self.surfaceVisible {
            let current = Set(displays.map(\.currentSpaceID))
            let onScreen = cards.filter { $0.spaceIDs.contains(where: current.contains) }.map(\.id)
            let selected = visibleSpaces[safe: selection].map { cardWindows(for: $0).map(\.id) } ?? []
            Thumbnails.shared.startLive(onScreen, maxPixels: min(900, max(320, liveTilePixels)),
                                        priority: selected.filter(onScreen.contains),
                                        owner: Self.liveOwner, while: { Self.surfaceVisible })
        } else {
            Thumbnails.shared.stopLive(owner: Self.liveOwner)
        }
        // Tiles observe their own thumbnail slot; only a window that turned out to be invisible
        // changes the card layout, so republish only in that case.
        let before = Set(ids.filter { Thumbnails.shared.entry(for: $0)?.isTransparent == true })
        Thumbnails.shared.refresh(ids, maxPixels: maxPixels) { [weak self] in
            let after = Set(ids.filter { Thumbnails.shared.entry(for: $0)?.isTransparent == true })
            if after != before { self?.objectWillChange.send() }
        }
    }

    /// The live-preview request the Space surfaces share (`Thumbnails.startLive(owner:)`).
    static let liveOwner = "spaces"
}
