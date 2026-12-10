// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import Observation
import QuartzCore
import Combine

// MARK: - View state

struct ExposeTileModel: Identifiable, Equatable {
    let window: ExposeWindow
    /// Panel-local SwiftUI coordinates (top-left origin).
    var slot: CGRect
    /// The real on-screen frame in the same coordinates, when the window is visible right now.
    let origin: CGRect?
    let isShelf: Bool
    /// Stacking of the real windows (front-most highest), used while tiles sit on real frames.
    var z: Double = 0
    /// All Windows while the display browses another Space: this tile's section is not the one
    /// being looked at, so it steps back.
    var dimmed = false
    var id: CGWindowID { window.id }
}

struct ExposeHeaderModel: Identifiable, Equatable {
    let id: String
    /// 0 for the "Other" bucket (windows without a Space).
    let spaceID: CGSSpaceID
    /// nil for the "Other" bucket.
    let space: SpaceRef?
    let title: String
    let isCurrent: Bool
    /// The Space this display is browsing from its chips.
    let isBrowsed: Bool
    let count: Int
    let rect: CGRect
    /// Header plus its band of tiles: the section's drop target and highlight.
    let lane: CGRect
    /// Why this Space can't be removed (`SpaceLifecycle.removability`); nil = its "×" may show.
    var removal: String?
    /// macOS is removing it right now: the section dims.
    var isRemoving = false
}

struct ExposeChipModel: Identifiable, Equatable {
    let space: SpaceRef
    let title: String
    /// Where the display really is.
    let isCurrent: Bool
    /// What the display shows right now without having gone there (`ExposeState.browsing`).
    let isBrowsed: Bool
    let count: Int
    let rect: CGRect
    /// Number + count only (too many Spaces for names on this screen); the name is in the tooltip.
    let compact: Bool
    /// Why this Space can't be removed (`SpaceLifecycle.removability`); nil = hovering shows "×".
    var removal: String?
    /// macOS is removing it right now: the chip dims.
    var isRemoving = false
    var id: CGSSpaceID { space.id }
}

/// The "+" chip at the end of a display's chip row: a new Desktop on that display.
struct ExposeAddChipModel: Equatable {
    let rect: CGRect
    /// At `SpaceLifecycle.maxSpacesPerDisplay`: drawn disabled, with the reason.
    let isFull: Bool
    /// A Desktop is being added on this display (the chip spins).
    let isBusy: Bool
}

/// "Remove Desktop 3? Its 4 windows move to Desktop 2.", hanging under the chip (or All Windows
/// section header) it was asked from.
struct ExposeConfirmModel: Equatable {
    let space: SpaceRef
    let title: String
    let detail: String?
    /// What it hangs under, panel coordinates.
    let anchor: CGRect
}

struct ExposeEmptyModel: Equatable {
    let pid: pid_t?
    let title: String
    let detail: String
    /// A key drawn before the detail (⇥ for the next app, ↩ to enter a browsed desktop).
    var key: String?
}

struct ExposeDisplayModel: Equatable {
    let uuid: String
    let name: String
    let size: CGSize
    /// Top-left of this screen in global Quartz coordinates.
    let quartzOrigin: CGPoint
    var tiles: [ExposeTileModel] = []
    var shelf: [ExposeTileModel] = []
    var shelfRect: CGRect?
    var headers: [ExposeHeaderModel] = []
    var chips: [ExposeChipModel] = []
    var add: ExposeAddChipModel?
    /// All Windows: the slim "New Desktop" lane after the last section (a drop target).
    var newLane: CGRect?
    var confirm: ExposeConfirmModel?
    var empty: ExposeEmptyModel?
    /// Title block, mode control, key-hint bar and spread area (`ExposeLayout.chrome`).
    var titleRect: CGRect = .zero
    var modesRect: CGRect = .zero
    var hintsRect: CGRect = .zero
    var area: CGRect = .zero
}

struct ExposePreview: Equatable {
    let id: CGWindowID
    let displayUUID: String
    var image: CGImage?
    static func == (a: ExposePreview, b: ExposePreview) -> Bool {
        a.id == b.id && a.displayUUID == b.displayUUID && a.image === b.image
    }
}

@Observable
final class ExposeState {
    enum Phase: Equatable { case entering, shown, exiting }

    var mode: ExposeMode = .currentSpace
    var appPID: pid_t?
    var appName: String = ""
    var displays: [String: ExposeDisplayModel] = [:]
    var phase: Phase = .entering
    /// The tile that was chosen; during `.exiting` it flies back to its window.
    var commitID: CGWindowID?
    var selectedID: CGWindowID?
    /// The tile under the pointer (close/minimize buttons, lift). Hovering also selects.
    var hoveredID: CGWindowID?
    /// The person picked the selection (arrows, Tab, pointer), so ⌘W/⌘M may act on it. The
    /// selection Exposé seeds on open is only a suggestion and never closes anything.
    var selectionIsDeliberate = false
    var query = ""
    var preview: ExposePreview?
    /// The Space a drag would move the window to: a chip, or a section in All Windows.
    var dropTarget: CGSSpaceID?
    /// The display whose "+" chip (or All Windows "New Desktop" lane) a drag would make a new
    /// Desktop on, for the window.
    var dropNew: String?
    /// The Space asking "Remove Desktop N?" (mirrors `SpaceLifecycleUI.confirming`).
    var confirming: CGSSpaceID?
    /// Per display: the Space looked at from its chips without going there (absent = the display's
    /// current Space). Only picking a window, the empty background or ↩ actually goes there.
    var browsing: [String: CGSSpaceID] = [:]
    /// Tiles flying into a Space chip: overriding rect.
    var leaving: [CGWindowID: CGRect] = [:]
    var moving: Set<CGWindowID> = []
    /// Inline error per display.
    var errors: [String: String] = [:]
}

/// Drag position lives apart from everything else so moving the pointer redraws one tile.
@Observable
final class ExposeDragState {
    var id: CGWindowID?
    /// Pointer position in the source panel's coordinates while dragging.
    var location: CGPoint = .zero
    /// The display the drag started on, and the pointer in global Quartz coordinates, so the
    /// display under the pointer can draw the window and offer its Space chips as drop targets.
    var sourceUUID: String?
    var global: CGPoint = .zero

    /// While dragged, a tile shrinks to at most this width and hangs just below the pointer,
    /// so the Space chip under the pointer (and its drop highlight) stays visible.
    static let maxWidth: CGFloat = 220
    static func draggedRect(for slot: CGRect, at location: CGPoint) -> CGRect {
        let scale = min(1, maxWidth / max(slot.width, 1))
        let size = CGSize(width: slot.width * scale, height: slot.height * scale)
        return CGRect(x: location.x - size.width / 2, y: location.y + 16, width: size.width, height: size.height)
    }
}

// MARK: - Panel

final class ExposePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Never let AppKit nudge a full-screen overlay below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class ExposeHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Controller

/// Our own Exposé: App Exposé, current-Space spread and all-windows, one overlay per display.
///
/// Public API (main thread):
///   `ExposeController.shared.ensure(.application(nil))` — idempotent, safe from a detector loop
///   `ExposeController.shared.toggle(.currentSpace)`     — for hotkeys
///   `ExposeController.shared.close(animated: true)`
///   `ExposeController.shared.isVisible`                 — own bookkeeping
/// Debug: `DistributedNotificationCenter` "app.altspace.expose", userInfo
///   `mode`: app|space|all, `action`: toggle|ensure|close|selftest (default toggle).
final class ExposeController {
    static let shared = ExposeController()

    let state = ExposeState()
    let drag = ExposeDragState()

    private var panels: [String: ExposePanel] = [:]
    private var keyMonitor: Any?
    private var liveTimer: Timer?
    private var generation = 0
    private var windows: [ExposeWindow] = []
    private(set) var isClosing = false

    // Desktops added or removed from Exposé (see "Desktops: add / remove").
    private var lifecycleSubscriptions: Set<AnyCancellable> = []
    /// The display of the add/remove Exposé started last: an error reported for it lands there.
    private var lifecycleUUID: String?
    /// The question was asked from an All Windows section header: it hangs there, not under the chip.
    private var confirmFromHeader = false
    /// Current Spaces Exposé is about to remove: it steps onto the neighbour first (dimmed meanwhile).
    private var removalPending: Set<CGSSpaceID> = []
    /// A tile dropped on "+" (or the New Desktop lane) waits in the chip for its new Desktop.
    private var pendingCreateMove: (id: CGWindowID, window: WindowInfo, uuid: String)?

    /// True from open until the panels are destroyed (including the exit animation).
    var isVisible: Bool { !panels.isEmpty }

    // Motion follows the theme (speed, bounce); `nil` under Reduce Motion = the change snaps.
    private var enterAnimation: Animation? { spring(0.27) }
    private var exitAnimation: Animation? { spring(0.22) }
    /// Teardown waits for the exit animation at the theme's speed.
    private var exitDuration: TimeInterval { AppearanceStore.shared.motion.duration(0.21) }

    private func spring(_ response: Double) -> Animation? {
        AppearanceStore.shared.motion.spring(response: response)
    }

    private init() {
        _ = ExposeRecency.shared
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("app.altspace.expose"), object: nil, queue: .main
        ) { [weak self] note in
            self?.handleDebug(note.userInfo)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.close(animated: false)
        }
        HotkeyLog.write("expose: controller ready")
    }

    // MARK: - Public API

    /// Opens `mode` unless it is already showing. Calling it every 120 ms is a no-op.
    /// While the exit animation runs it does nothing (the user just closed it).
    func ensure(_ mode: ExposeMode) {
        if isClosing { return }
        if isVisible {
            if matches(mode) { return }
            switchMode(mode)
            return
        }
        open(mode)
    }

    func toggle(_ mode: ExposeMode) {
        if isClosing {
            teardown()
            open(mode)
            return
        }
        if isVisible {
            if matches(mode) { close(animated: true) } else { switchMode(mode) }
            return
        }
        open(mode)
    }

    func close(animated: Bool = true) {
        guard isVisible else { return }
        if !animated { teardown(); return }
        guard !isClosing else { return }
        isClosing = true
        state.commitID = nil
        state.preview = nil
        withAnimation(exitAnimation) { state.phase = .exiting }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.teardown()
        }
    }

    private func matches(_ mode: ExposeMode) -> Bool {
        switch (mode, state.mode) {
        case (.application(nil), .application): return true
        case let (.application(a?), .application(_)): return a == state.appPID
        default: return mode == state.mode
        }
    }

    // MARK: - Open / close

    private func open(_ mode: ExposeMode) {
        let t0 = CACurrentMediaTime()
        // One overlay at a time: two key monitors fighting over Esc/Return is a trap. This also
        // cancels an open window switcher, which would otherwise sit under the overlay.
        Panels.shared.closeAllSurfaces(keeping: .expose)
        generation += 1
        let gen = generation

        SpacesModel.shared.refresh()
        let tRefresh = CACurrentMediaTime()
        // A "Remove Desktop?" left over from another surface is not this one's question.
        if SpaceLifecycleUI.shared.confirming != nil { OverviewSpaceControls.cancelRemove() }
        removalPending = []
        pendingCreateMove = nil
        lifecycleUUID = nil
        resetState(for: mode)
        rebuild(animated: false)
        let tLayout = CACurrentMediaTime()

        let keyUUID = screenUnderMouse()?.displayUUID
        var keyPanel: ExposePanel?
        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID else { continue }
            let panel = makePanel()
            panels[uuid] = panel
            panel.setFrame(screen.frame, display: false)
            // Themed per screen (size factor, notch); the store is observable, so the open
            // overlay re-renders when a setting changes (layout follows via `observeTheme`).
            // The frost lives on the window (`Panels.frosted`); the view must not add a second one.
            let root = ExposeDisplayView(uuid: uuid, state: state, drag: drag, controller: self)
                .appearanceScope(.expose, nsScreen: screen)
                .environment(\.appearanceHostFrosts, true)
            let hosting = ExposeHostingView(rootView: root)
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = Panels.frosted(hosting)
            AppearanceWindowStyler.apply(to: panel, surface: .expose, screen: screen)
            panel.orderFrontRegardless()
            if uuid == keyUUID { keyPanel = panel }
        }
        (keyPanel ?? panels.values.first)?.makeKey()
        panels.values.forEach { $0.displayIfNeeded() }
        let tShown = CACurrentMediaTime()
        installKeyMonitor()
        observeTheme(gen)
        observeLifecycle(gen)

        // Next run-loop turn = after the first frame was committed at the real window frames.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen else { return }
            let tFrame = CACurrentMediaTime()
            withAnimation(self.enterAnimation) { self.state.phase = .shown }
            HotkeyLog.write(String(format: "expose open mode=%@ tiles=%d panels=%d refresh=%.1fms layout=%.1fms shown=%.1fms firstFrame=%.1fms",
                                   "\(mode)", self.windows.count, self.panels.count,
                                   (tRefresh - t0) * 1000, (tLayout - tRefresh) * 1000,
                                   (tShown - t0) * 1000, (tFrame - t0) * 1000))
        }

        prefetchThumbnails()
        ExposeAX.refreshMinimized { [weak self] changed in
            guard let self, changed, self.generation == gen, !self.isClosing else { return }
            self.rebuild(animated: true)
        }
        // Keep what is on screen fresh. Windows on hidden Spaces are never re-captured (they would
        // come back black): their last real picture, or a ghost tile, stays.
        liveTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.generation == gen, !self.isClosing else { return }
            self.prefetchThumbnails(onScreenOnly: true)
        }
        rereadAfterNativeOverlay(gen, since: t0)
    }

    /// Opened in place of a native App Exposé / Mission Control that is still animating out: until
    /// it has fully left, the WindowServer leaves out or shrinks the windows of other Spaces and
    /// every capture comes back black. The shield goes first and the window list settles about
    /// 150 ms later (measured), so read again a little after it is gone, and once more to be sure.
    private func rereadAfterNativeOverlay(_ gen: Int, since start: CFTimeInterval) {
        guard MissionControlOverlay.shared.nativeOverlayKind() != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.generation == gen, !self.isClosing else { return }
            if MissionControlOverlay.shared.nativeOverlayKind() != nil, CACurrentMediaTime() - start < 1.5 {
                self.rereadAfterNativeOverlay(gen, since: start)
                return
            }
            for delay in [0.25, 0.7] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.generation == gen, !self.isClosing else { return }
                    SpacesModel.shared.refresh()
                    self.rebuild(animated: true)
                    self.prefetchThumbnails()
                    HotkeyLog.write(String(format: "expose re-read after the native overlay left: %d windows (+%.0fms)",
                                           self.windows.count, (CACurrentMediaTime() - start) * 1000))
                }
            }
        }
    }

    private func resetState(for mode: ExposeMode) {
        var resolved = mode
        if case .application(nil) = mode { resolved = .application(ExposeRecency.shared.frontmostPID()) }
        state.mode = resolved
        if case let .application(pid) = resolved {
            state.appPID = pid
            state.appName = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "App"
        } else {
            state.appPID = nil
            state.appName = ""
        }
        state.phase = .entering
        state.commitID = nil
        state.selectedID = nil
        state.hoveredID = nil
        state.selectionIsDeliberate = false
        pointerAnchor = NSEvent.mouseLocation
        state.query = ""
        state.preview = nil
        state.dropTarget = nil
        state.dropNew = nil
        state.browsing = [:]
        state.leaving = [:]
        state.moving = []
        state.errors = [:]
        drag.id = nil
        drag.sourceUUID = nil
    }

    /// A browsed desktop survives a mode change: looking at Desktop 3 and pressing ⌘1 shows the
    /// app's windows on Desktop 3.
    private func switchMode(_ mode: ExposeMode) {
        SpacesModel.shared.refresh()
        let phase = state.phase
        let browsing = state.browsing
        withAnimation(enterAnimation) {
            resetState(for: mode)
            state.browsing = browsing
            state.phase = phase == .entering ? .entering : .shown
            rebuild(animated: false)
        }
        prefetchThumbnails()
    }

    /// The header's mode control and ⌘1 / ⌘2 / ⌘3. "This App" is the app of the window the person
    /// picked (pointer, arrows), else the frontmost app, like App Exposé from the hotkey.
    func selectMode(_ kind: ExposeMode) {
        guard !isClosing, isVisible, !state.mode.sameKind(as: kind) else { return }
        var target = kind
        if case .application = kind, state.selectionIsDeliberate, let id = state.selectedID,
           let window = windows.first(where: { $0.id == id }) {
            target = .application(window.pid)
        }
        HotkeyLog.write("expose mode → \(target)")
        switchMode(target)
    }

    private func makePanel() -> ExposePanel {
        let panel = ExposePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        return panel
    }

    /// Destroys every panel. Idempotent.
    private func teardown() {
        generation += 1
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        liveTimer?.invalidate()
        liveTimer = nil
        lifecycleSubscriptions.removeAll()
        // A question still asked when Exposé goes is dropped; a change already running finishes.
        if SpaceLifecycleUI.shared.confirming != nil { OverviewSpaceControls.cancelRemove() }
        removalPending = []
        pendingCreateMove = nil
        lifecycleUUID = nil
        confirmFromHeader = false
        state.confirming = nil
        state.dropNew = nil
        let count = panels.count
        for panel in panels.values {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        isClosing = false
        state.phase = .entering
        state.preview = nil
        state.leaving = [:]
        state.moving = []
        drag.id = nil
        drag.sourceUUID = nil
        if count > 0 { HotkeyLog.write("expose closed panels=\(count)") }
    }

    private func screenUnderMouse() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
    }

    /// Re-lays the open overlay out when the theme changes (thumbnail size, spacing, notch), for
    /// as long as this open lasts. Views re-render on their own; slots live here.
    private func observeTheme(_ gen: Int) {
        let store = AppearanceStore.shared
        withObservationTracking {
            _ = store.appearance
            _ = store.system
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == gen, self.isVisible, !self.isClosing else { return }
                withAnimation(self.enterAnimation) { self.relayout() }
                self.observeTheme(gen)
            }
        }
    }

    // MARK: - Model → layout

    /// Re-reads the windows and lays every display out again.
    func rebuild(animated: Bool) {
        let pid: pid_t? = { if case let .application(p) = state.mode { return p } else { return nil } }()
        if case .application = state.mode, pid == nil {
            windows = []
        } else {
            windows = ExposeSnapshot.collect(mode: state.mode, pid: pid, browsing: Set(state.browsing.values))
        }
        if animated {
            withAnimation(enterAnimation) { relayout() }
        } else {
            relayout()
        }
    }

    private var isAllWindows: Bool {
        if case .allWindows = state.mode { return true }
        return false
    }

    /// The first tile in reading order on a display (only `space`'s section when given), then its shelf.
    private static func firstID(on display: ExposeDisplayModel, space: CGSSpaceID?) -> CGWindowID? {
        let tiles = space.map { id in display.tiles.filter { $0.window.space?.id == id } } ?? display.tiles
        return (readingOrder(tiles) + readingOrder(display.shelf)).first
    }

    private func relayout() {
        let query = state.query.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = query.isEmpty ? windows : windows.filter {
            $0.title.lowercased().contains(query) || $0.app.lowercased().contains(query)
                || ($0.spaceLabel?.lowercased().contains(query) ?? false)
        }
        guard let primary = NSScreen.screens.first else { return }
        let primaryHeight = primary.frame.height
        let model = SpacesModel.shared
        let mouseUUID = screenUnderMouse()?.displayUUID
        // Desktops being added / removed / asked about: drawn from this model, mirrored from the
        // shared lifecycle state (`observeLifecycle` re-lays out when it changes).
        let lifecycle = SpaceLifecycleUI.shared
        let removing = lifecycle.removing.union(removalPending)
        state.confirming = lifecycle.confirming

        var result: [String: ExposeDisplayModel] = [:]
        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID else { continue }
            let size = screen.frame.size
            let style = AppearanceStore.shared.surface(.expose, screen: AppearanceScreen(screen))
            // Quartz is top-left of the PRIMARY screen, y down.
            let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
            var display = ExposeDisplayModel(uuid: uuid, name: Design.cleanDisplayName(screen.localizedName),
                                             size: size, quartzOrigin: origin)
            let displaySpaces = model.spaces.filter { $0.displayUUID == uuid }
            let currentID = model.displays.first { $0.uuid == uuid }?.currentSpaceID
            // A browsed Space that went away, or became the current one, ends the browse.
            if let browsed = state.browsing[uuid], browsed == currentID || !displaySpaces.contains(where: { $0.id == browsed }) {
                state.browsing[uuid] = nil
            }
            let browsed = state.browsing[uuid]
            var mine = visible.filter { $0.displayUUID == uuid }
            switch state.mode {
            case .currentSpace:
                // The snapshot also holds the windows of browsed Spaces: each display shows one Space.
                if let viewed = browsed ?? currentID { mine = mine.filter { $0.space == nil || $0.space?.id == viewed } }
            case .application:
                if let browsed { mine = mine.filter { $0.space == nil || $0.space?.id == browsed } }
            case .allWindows:
                // Every section stays (they are drop targets); the browsed one is emphasised.
                break
            }
            if browsed != nil, !isAllWindows { mine = mine.map { $0.withoutSpaceLabel() } }
            let main = mine.filter { $0.shelf == nil }
            let shelved = mine.filter { $0.shelf != nil }

            // Title, Space chips, hints, shelf and spread area; below the camera housing on a notch.
            let chrome = ExposeLayout.chrome(size: size, safeTop: style.screen.safeArea.top,
                                             spaces: displaySpaces.count, typeScale: style.type.scale,
                                             hasShelf: !shelved.isEmpty)
            display.titleRect = chrome.title
            display.modesRect = chrome.modes
            display.hintsRect = chrome.hints
            display.area = chrome.area
            display.chips = chips(for: displaySpaces, current: currentID, browsed: browsed, chrome: chrome,
                                  removing: removing)
            let full = displaySpaces.count >= SpaceLifecycle.maxSpacesPerDisplay
            if let rect = chrome.add {
                display.add = ExposeAddChipModel(rect: rect, isFull: full,
                                                 isBusy: lifecycle.creatingOn.contains(uuid))
            }
            if let rect = chrome.shelf {
                display.shelfRect = rect
                display.shelf = shelfTiles(shelved, in: rect)
            }

            let area = chrome.area
            var (tiles, headers, newLane) = layoutMain(main, in: area, origin: origin, spaces: displaySpaces,
                                                       current: currentID, browsed: browsed, style: style,
                                                       offerNewLane: isAllWindows && !full, removing: removing)
            // A Space macOS is removing steps back, whichever way its windows are shown.
            if !removing.isEmpty {
                tiles = tiles.map { tile in
                    guard let id = tile.window.space?.id, removing.contains(id) else { return tile }
                    var t = tile
                    t.dimmed = true
                    return t
                }
            }
            display.tiles = tiles
            display.headers = headers
            display.newLane = newLane
            display.confirm = confirmModel(for: lifecycle.confirming, spaces: displaySpaces,
                                           chips: display.chips, headers: headers)
            // Browsing a desktop with nothing (of this app) on it: say so, and how to go there.
            if browsed != nil, !isAllWindows, tiles.isEmpty, display.shelf.isEmpty,
               let chip = display.chips.first(where: \.isBrowsed) {
                display.empty = browseEmptyModel(chip.title, query: query)
            }
            result[uuid] = display
        }

        // Friendly empty state on the display under the pointer.
        let total = result.values.reduce(0) { $0 + $1.tiles.count + $1.shelf.count }
        if total == 0, let uuid = mouseUUID ?? result.keys.first, var display = result[uuid], display.empty == nil {
            display.empty = emptyModel(query: query)
            result[uuid] = display
        }
        state.displays = result

        // Keep the selection valid. Otherwise suggest the window under the pointer (the real window
        // while entering, the tile once shown), then the front-most one on the pointer's display.
        let ids = result.values.flatMap { $0.tiles.map(\.id) + $0.shelf.map(\.id) }
        if let hovered = state.hoveredID, !ids.contains(hovered) { state.hoveredID = nil }
        if let selected = state.selectedID, ids.contains(selected) { return }
        state.selectionIsDeliberate = false
        // The pointer's display is browsing: suggest the first window of what it shows, or nothing,
        // so ↩ enters the browsed desktop instead of opening a window on another display.
        if let uuid = mouseUUID, let browsed = state.browsing[uuid], let display = result[uuid] {
            state.selectedID = Self.firstID(on: display, space: isAllWindows ? browsed : nil)
            return
        }
        let shownIDs = Set(ids)
        // Only windows that got a tile (browsing filters some out on their display).
        let shown = visible.filter { shownIDs.contains($0.id) }
        let pointer = Self.quartzMouse()
        let underPointer: CGWindowID? = {
            if state.phase == .entering {
                return shown.first { $0.isOnScreen && $0.info.frame.contains(pointer) }?.id
            }
            for display in result.values {
                let local = CGPoint(x: pointer.x - display.quartzOrigin.x, y: pointer.y - display.quartzOrigin.y)
                if let tile = (display.tiles + display.shelf).first(where: { $0.slot.contains(local) }) { return tile.id }
            }
            return nil
        }()
        let preferred = underPointer.flatMap { id in shown.first { $0.id == id } }
            ?? shown.first { $0.isOnScreen && $0.displayUUID == mouseUUID }
            ?? shown.first { $0.isOnScreen } ?? shown.first { $0.shelf == nil } ?? shown.first
        state.selectedID = preferred?.id
    }

    /// The pointer in global Quartz coordinates (top-left of the primary screen, y down).
    private static func quartzMouse() -> CGPoint {
        let p = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    private func emptyModel(query: String) -> ExposeEmptyModel {
        if !query.isEmpty {
            return ExposeEmptyModel(pid: state.appPID, title: String(localized: "No windows match “\(state.query)”"),
                                    detail: String(localized: "Delete to edit the search · Esc to clear"))
        }
        switch state.mode {
        case .application:
            return ExposeEmptyModel(pid: state.appPID, title: String(localized: "\(state.appName) has no open windows"),
                                    detail: String(localized: "Press Tab to show the next app"), key: "⇥")
        case .currentSpace:
            return ExposeEmptyModel(pid: nil, title: String(localized: "This Desktop is empty"), detail: String(localized: "Esc to go back"))
        case .allWindows:
            return ExposeEmptyModel(pid: nil, title: String(localized: "No windows open"), detail: String(localized: "Esc to go back"))
        }
    }

    private func browseEmptyModel(_ spaceTitle: String, query: String) -> ExposeEmptyModel {
        if !query.isEmpty {
            return ExposeEmptyModel(pid: state.appPID, title: String(localized: "No windows on \(spaceTitle) match “\(state.query)”"),
                                    detail: String(localized: "Delete to edit the search · Esc to clear"))
        }
        let title: String = {
            if case .application = state.mode { return String(localized: "No \(state.appName) windows on \(spaceTitle)") }
            return String(localized: "\(spaceTitle) is empty")
        }()
        return ExposeEmptyModel(pid: state.appPID, title: title,
                                detail: String(localized: "Go there — or click the background · Esc to go back"), key: "↩")
    }

    private func chips(for spaces: [SpaceRef], current: CGSSpaceID?, browsed: CGSSpaceID?,
                       chrome: ExposeLayout.Chrome, removing: Set<CGSSpaceID>) -> [ExposeChipModel] {
        let all = SpacesModel.shared
        return zip(spaces, chrome.chips).map { space, rect in
            ExposeChipModel(space: space, title: Store.shared.name(for: space),
                            isCurrent: space.id == current, isBrowsed: space.id == browsed,
                            count: all.windows(on: space).count, rect: rect,
                            compact: chrome.chipStyle == .compact,
                            removal: Self.removalReason(space),
                            isRemoving: removing.contains(space.id))
        }
    }

    /// Why `space` can't be removed, in the words the overview uses; nil when it can.
    private static func removalReason(_ space: SpaceRef) -> String? {
        SpaceLifecycle.shared.removability(of: space).map { $0.errorDescription ?? String(localized: "macOS won’t remove it.") }
    }

    /// The open "Remove Desktop N?" on this display: under the section header's "×" when it was
    /// asked there (All Windows), else under the Space's chip (always on screen).
    private func confirmModel(for confirming: CGSSpaceID?, spaces: [SpaceRef], chips: [ExposeChipModel],
                              headers: [ExposeHeaderModel]) -> ExposeConfirmModel? {
        guard let confirming, let space = spaces.first(where: { $0.id == confirming }) else { return nil }
        let headerAnchor = confirmFromHeader
            ? headers.first { $0.spaceID == confirming }.map { CGRect(x: $0.rect.maxX - 30, y: $0.rect.minY, width: 30, height: $0.rect.height) }
            : nil
        guard let anchor = headerAnchor ?? chips.first(where: { $0.id == confirming })?.rect else { return nil }
        return ExposeConfirmModel(space: space, title: Store.shared.name(for: space),
                                  detail: OverviewSpaceControls.consequence(of: space), anchor: anchor)
    }

    private func shelfTiles(_ list: [ExposeWindow], in rect: CGRect) -> [ExposeTileModel] {
        let height: CGFloat = min(72, rect.height - 22)
        let labelWidth: CGFloat = 120
        var widths = list.map { min(150, max(64, height * $0.info.frame.width / max($0.info.frame.height, 1))) }
        let gap: CGFloat = 14
        let room = rect.width - labelWidth
        let needed = widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1))
        if needed > room { widths = widths.map { $0 * room / needed } }
        let total = min(room, needed)
        var x = rect.minX + labelWidth + (room - total) / 2
        return zip(list, widths).map { window, w in
            let h = min(height, w * max(window.info.frame.height, 1) / max(window.info.frame.width, 1))
            let slot = CGRect(x: x, y: rect.minY + 6 + (height - h) / 2, width: w, height: h)
            x += w + gap
            return ExposeTileModel(window: window, slot: slot, origin: nil, isShelf: true)
        }
    }

    private func layoutMain(_ list: [ExposeWindow], in area: CGRect, origin: CGPoint,
                            spaces: [SpaceRef], current: CGSSpaceID?, browsed: CGSSpaceID?,
                            style: SurfaceStyle, offerNewLane: Bool,
                            removing: Set<CGSSpaceID>) -> ([ExposeTileModel], [ExposeHeaderModel], CGRect?) {
        // All Windows keeps a lane for a browsed desktop even when it is empty (it can take drops).
        let emptyBrowsedLane = isAllWindows && browsed != nil
        guard !list.isEmpty || emptyBrowsedLane else { return ([], [], nil) }
        // The theme's thumbnail size: above 1 lets windows grow towards their real size where
        // there is room; below 1 shrinks every slot around its centre (never overlaps).
        let multiplier = style.thumbnailMultiplier
        let spacing = CGFloat(style.size.spacingScale)
        func spread(_ group: [ExposeWindow], in bounds: CGRect, gutter: CGFloat) -> [UInt32: CGRect] {
            let options = ExposeLayout.Options(gutter: (gutter * spacing).rounded(),
                                               maxScale: min(1, 0.8 * max(1, multiplier)))
            let slots = ExposeLayout.layout(items(group), in: bounds, options: options)
            guard multiplier < 0.999 else { return slots }
            return slots.mapValues { slot in
                let w = slot.width * multiplier, h = slot.height * multiplier
                return CGRect(x: slot.midX - w / 2, y: slot.midY - h / 2, width: w, height: h)
            }
        }
        // `windows` comes front-most first from the WindowServer.
        let stacking = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        func tile(_ window: ExposeWindow, _ slot: CGRect) -> ExposeTileModel {
            let real = window.isOnScreen ? window.info.frame.offsetBy(dx: -origin.x, dy: -origin.y) : nil
            let rank = Double(stacking[window.id] ?? list.count)
            return ExposeTileModel(window: window, slot: slot, origin: real, isShelf: false,
                                   z: 1 - rank / Double(list.count + 1))
        }
        let items = { (group: [ExposeWindow]) in
            group.map { ExposeLayout.Item(id: $0.id, frame: $0.info.frame) }
        }

        let distinctSpaces = Set(list.map { $0.space?.id ?? 0 })
        let grouped: Bool = {
            switch state.mode {
            case .allWindows: return true
            case .application: return distinctSpaces.count > 1
            case .currentSpace: return false
            }
        }()
        guard grouped else {
            let slots = spread(list, in: area, gutter: 36)
            return (list.compactMap { w in slots[w.id].map { tile(w, $0) } }, [], nil)
        }

        // Bands per Space, in Mission Control order; App Exposé puts the current Space first.
        var order = spaces.map(\.id)
        if case .application = state.mode, let current, let i = order.firstIndex(of: current) {
            order.remove(at: i)
            order.insert(current, at: 0)
        }
        var groups: [(id: CGSSpaceID, windows: [ExposeWindow])] = order.compactMap { id in
            let members = list.filter { $0.space?.id == id }
            return members.isEmpty && !(emptyBrowsedLane && id == browsed) ? nil : (id, members)
        }
        let orphans = list.filter { w in !groups.contains { $0.id == (w.space?.id ?? 0) } }
        if !orphans.isEmpty { groups.append((0, orphans)) }

        let headerHeight: CGFloat = 30
        let bandGap: CGFloat = 22
        var free = area.height - CGFloat(groups.count) * headerHeight - CGFloat(groups.count - 1) * bandGap
        // All Windows: a slim "New Desktop" lane after the last section takes a window to a new
        // Desktop; only when the sections keep room to breathe without that height.
        let laneHeight = ExposeLayout.newLaneHeight
        let withNewLane = offerNewLane
            && ExposeLayout.newLaneFits(free: free, bands: groups.count, minimum: 60, lane: laneHeight, gap: bandGap)
        if withNewLane { free -= laneHeight + bandGap }
        // Browsing in All Windows gives that Space's lane most of the height; the others stay, smaller.
        let emphasized = isAllWindows ? groups.firstIndex { $0.id == browsed } : nil
        let bands = ExposeLayout.bandHeights(counts: groups.map(\.windows.count), free: free, minimum: 60,
                                             emphasized: emphasized)
        var y = area.minY
        var tiles: [ExposeTileModel] = []
        var headers: [ExposeHeaderModel] = []
        for (index, group) in groups.enumerated() {
            let bandHeight = bands[index]
            let space = spaces.first { $0.id == group.id }
            let title = space.map { Store.shared.name(for: $0) } ?? String(localized: "Other")
            let header = CGRect(x: area.minX, y: y, width: area.width, height: headerHeight)
            let band = CGRect(x: area.minX, y: y + headerHeight, width: area.width, height: bandHeight)
            headers.append(ExposeHeaderModel(id: "\(group.id)", spaceID: group.id, space: space, title: title,
                                             isCurrent: group.id == current, isBrowsed: emphasized == index,
                                             count: group.windows.count, rect: header, lane: header.union(band),
                                             removal: space.flatMap(Self.removalReason),
                                             isRemoving: removing.contains(group.id)))
            let slots = spread(group.windows, in: band, gutter: 28)
            let dimmed = emphasized != nil && emphasized != index
            tiles += group.windows.compactMap { w in
                slots[w.id].map { slot in
                    var t = tile(w, slot)
                    t.dimmed = dimmed
                    return t
                }
            }
            y += headerHeight + bandHeight + bandGap
        }
        let newLane = withNewLane ? CGRect(x: area.minX, y: y, width: area.width, height: laneHeight) : nil
        return (tiles, headers, newLane)
    }

    /// One cache for every surface (`Thumbnails.shared`): it only ever captures windows that are on
    /// screen right now, at 1×, off the main thread, and never replaces a real picture with the
    /// black slab a hidden Space returns. Tiles without a picture draw a ghost.
    private func prefetchThumbnails(onScreenOnly: Bool = false) {
        // On-screen windows first: those are the ones the entrance animation starts from.
        let onScreen = windows.filter(\.isOnScreen).map(\.id)
        let ordered = onScreenOnly ? onScreen : onScreen + windows.filter { !$0.isOnScreen }.map(\.id)
        guard !ordered.isEmpty else { return }
        // Big enough for the largest tile at 1 px/pt, never more than a 1× capture gives.
        let largest = state.displays.values.flatMap(\.tiles).map { max($0.slot.width, $0.slot.height) }.max() ?? 900
        Thumbnails.shared.refresh(ordered, maxPixels: min(1600, max(900, largest.rounded(.up)))) {}
    }

    // MARK: - Lookup

    private func tile(_ id: CGWindowID) -> (ExposeTileModel, String)? {
        for (uuid, display) in state.displays {
            if let t = display.tiles.first(where: { $0.id == id }) ?? display.shelf.first(where: { $0.id == id }) {
                return (t, uuid)
            }
        }
        return nil
    }

    // MARK: - Actions

    /// Focus a window and close. The chosen tile flies back to its real frame.
    func commit(_ id: CGWindowID) {
        guard !isClosing, let window = windows.first(where: { $0.id == id }) else { return }
        isClosing = true
        state.preview = nil
        state.selectedID = id
        state.commitID = id
        withAnimation(exitAnimation) { state.phase = .exiting }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.teardown()
            Self.bringForward(window)
        }
    }

    private static func bringForward(_ window: ExposeWindow) {
        HotkeyLog.write("expose focus wid=\(window.id) app=\(window.app) shelf=\(String(describing: window.shelf))")
        switch window.shelf {
        case .hidden?:
            NSRunningApplication(processIdentifier: window.pid)?.unhide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { SpacesModel.shared.focus(window.info) }
        case .minimized?:
            ExposeAX.setMinimized(window.info, false) { _ in SpacesModel.shared.focus(window.info) }
        case nil:
            SpacesModel.shared.focus(window.info)
        }
    }

    /// Go to a desktop and close: double-clicking a chip, or entering a browsed desktop.
    func switchToSpace(_ space: SpaceRef) {
        HotkeyLog.write("expose enter space=\(space.number)")
        close(animated: false)
        SpacesModel.shared.switchTo(space)
    }

    /// The empty background of a display. While that display browses another desktop this is
    /// "enter the empty desktop"; otherwise it closes, as before.
    func backgroundClicked(on uuid: String) {
        if state.preview != nil { state.preview = nil; return }
        // A click away from "Remove Desktop N?" answers no.
        if state.confirming != nil { cancelRemove(); return }
        if enterBrowsedSpace(on: uuid) { return }
        close(animated: true)
    }

    // MARK: - Browsing a desktop from its chips

    /// Single click on a chip: show that Space on its display without going there. The current
    /// Space's chip, or the browsed chip again, goes back to the current Space.
    func chipClicked(_ chip: ExposeChipModel) {
        let current = state.displays[chip.space.displayUUID]?.chips.first(where: \.isCurrent)?.id
        browse(chip.space.displayUUID, to: ExposeLayout.browseTarget(clicked: chip.id, current: current,
                                                                     browsed: state.browsing[chip.space.displayUUID]))
    }

    /// ⌘← / ⌘→: the previous / next Space of the display under the pointer (the one the keyboard
    /// drives: chips are clicked there, and that is where the person is looking). Stops at the ends.
    func browseStep(_ delta: Int) {
        guard let uuid = screenUnderMouse()?.displayUUID, let display = state.displays[uuid] else { return }
        let next = ExposeLayout.browseStep(spaces: display.chips.map(\.id),
                                           current: display.chips.first(where: \.isCurrent)?.id,
                                           viewed: state.browsing[uuid], delta: delta)
        browse(uuid, to: next)
    }

    /// Esc with a browse open: every display back to its current Space.
    func stopBrowsing() {
        guard !state.browsing.isEmpty else { return }
        applyBrowse { $0.browsing = [:] }
    }

    private func browse(_ uuid: String, to space: CGSSpaceID?) {
        // isVisible: a chip's double click may close Exposé before its second single click lands.
        guard !isClosing, isVisible, state.browsing[uuid] != space else { return }
        HotkeyLog.write("expose browse display=\(uuid.prefix(8)) space=\(space.map(String.init) ?? "current")")
        applyBrowse { $0.browsing[uuid] = space }
    }

    /// The snapshot depends on what is browsed (`.currentSpace` only collects those Spaces), so a
    /// browse re-reads it. The selection restarts from what the pointer's display now shows.
    private func applyBrowse(_ change: (ExposeState) -> Void) {
        state.preview = nil
        pointerAnchor = NSEvent.mouseLocation
        withAnimation(enterAnimation) {
            change(state)
            state.selectedID = nil
            rebuild(animated: false)
        }
        // Hidden Spaces are never captured: their tiles show the cached picture or the ghost.
        prefetchThumbnails()
    }

    /// Goes to the Space the display (default: under the pointer) is browsing; false when it browses nothing.
    @discardableResult
    func enterBrowsedSpace(on uuid: String? = nil) -> Bool {
        guard !isClosing, let uuid = uuid ?? screenUnderMouse()?.displayUUID, let id = state.browsing[uuid],
              let space = SpacesModel.shared.spaces.first(where: { $0.id == id }) else { return false }
        switchToSpace(space)
        return true
    }

    func togglePreview() {
        if state.preview != nil {
            withAnimation(spring(0.25)) { state.preview = nil }
            return
        }
        guard let id = state.selectedID, let (_, uuid) = tile(id) else { return }
        withAnimation(spring(0.28)) {
            state.preview = ExposePreview(id: id, displayUUID: uuid, image: Thumbnails.shared.image(for: id))
        }
        ExposeCapture.full(id) { [weak self] image in
            guard let self, let image, self.state.preview?.id == id else { return }
            self.state.preview?.image = image
        }
    }

    /// ⌘W / ⌘M act on the selection only when the person chose it; the suggestion Exposé opens
    /// with never closes a window by accident.
    func closeSelectedWindow() {
        guard let id = state.selectedID, state.selectionIsDeliberate else { NSSound.beep(); return }
        closeWindow(id)
    }

    func minimizeSelectedWindow() {
        guard let id = state.selectedID, state.selectionIsDeliberate else { NSSound.beep(); return }
        minimizeWindow(id)
    }

    /// The tile's close button, or ⌘W on a chosen selection.
    func closeWindow(_ id: CGWindowID) {
        guard !isClosing, let window = windows.first(where: { $0.id == id }) else { return }
        let gen = generation
        ExposeAX.close(window.info) { [weak self] ok in
            guard let self, self.generation == gen else { return }
            guard ok else { self.showError(String(localized: "Couldn’t close “\(window.displayTitle)”"), on: window.displayUUID); return }
            withAnimation(self.enterAnimation) {
                self.windows.removeAll { $0.id == id }
                self.relayout()
            }
            // An app may ask "Save changes?" instead of closing: re-read the truth shortly after.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.generation == gen, !self.isClosing else { return }
                SpacesModel.shared.refresh()
                self.rebuild(animated: true)
            }
        }
    }

    /// The tile's minimize button, or ⌘M on a chosen selection.
    func minimizeWindow(_ id: CGWindowID) {
        guard !isClosing, let window = windows.first(where: { $0.id == id }), window.shelf == nil else { return }
        let gen = generation
        ExposeAX.setMinimized(window.info, true) { [weak self] ok in
            guard let self, self.generation == gen else { return }
            guard ok else { self.showError(String(localized: "Couldn’t minimize “\(window.displayTitle)”"), on: window.displayUUID); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.generation == gen, !self.isClosing else { return }
                SpacesModel.shared.refresh()
                self.rebuild(animated: true)
            }
        }
    }

    /// Tab / ⇧Tab in App Exposé: next app (by recent use) that has windows.
    func cycleApp(_ delta: Int) {
        guard case .application = state.mode else { return }
        var pids: [pid_t] = []
        for w in SpacesModel.shared.windows where !pids.contains(w.pid) { pids.append(w.pid) }
        for pid in ExposeAX.minimizedCache.values where !pids.contains(pid) { pids.append(pid) }
        pids = ExposeRecency.shared.sorted(pids)
        guard !pids.isEmpty else { return }
        let index = state.appPID.flatMap { pids.firstIndex(of: $0) }
        let next: pid_t
        if let index {
            next = pids[(index + delta + pids.count) % pids.count]
        } else {
            next = delta >= 0 ? pids[0] : pids[pids.count - 1]
        }
        withAnimation(enterAnimation) {
            state.mode = .application(next)
            state.appPID = next
            state.appName = NSRunningApplication(processIdentifier: next)?.localizedName ?? "App"
            state.query = ""
            state.selectedID = nil
            state.hoveredID = nil
            state.selectionIsDeliberate = false
            state.preview = nil
            state.phase = .shown
            rebuild(animated: false)
        }
        prefetchThumbnails()
    }

    /// Arrow keys: nearest tile in that direction, across displays (global coordinates).
    func moveSelection(dx: CGFloat, dy: CGFloat) {
        var all: [(CGWindowID, CGRect)] = []
        for display in state.displays.values {
            let o = display.quartzOrigin
            all += (display.tiles + display.shelf).map { ($0.id, $0.slot.offsetBy(dx: o.x, dy: o.y)) }
        }
        guard !all.isEmpty else { return }
        keyboardChoseSelection()
        guard let current = all.first(where: { $0.0 == state.selectedID }) else {
            state.selectedID = all[0].0
            return
        }
        let from = CGPoint(x: current.1.midX, y: current.1.midY)
        var best: (CGWindowID, CGFloat)?
        for (id, rect) in all where id != current.0 {
            let vx = rect.midX - from.x, vy = rect.midY - from.y
            let along = vx * dx + vy * dy
            guard along > 1 else { continue }
            let across = abs(vx * dy - vy * dx)
            let score = along + across * 2.2
            if best == nil || score < best!.1 { best = (id, score) }
        }
        if let best {
            state.selectedID = best.0
            if state.preview != nil { state.preview = nil; togglePreview() }
        }
    }

    /// Tab / ⇧Tab outside App Exposé: next tile in reading order (display, row, left to right), wrapping.
    func cycleSelection(_ delta: Int) {
        var ordered: [CGWindowID] = []
        let screens = NSScreen.screens.compactMap(\.displayUUID)
        let uuids = state.displays.keys.sorted { (screens.firstIndex(of: $0) ?? .max) < (screens.firstIndex(of: $1) ?? .max) }
        for uuid in uuids {
            guard let display = state.displays[uuid] else { continue }
            ordered += Self.readingOrder(display.tiles) + Self.readingOrder(display.shelf)
        }
        guard !ordered.isEmpty else { return }
        keyboardChoseSelection()
        let index = state.selectedID.flatMap { ordered.firstIndex(of: $0) }
        let next = index.map { (($0 + delta) % ordered.count + ordered.count) % ordered.count } ?? (delta >= 0 ? 0 : ordered.count - 1)
        state.selectedID = ordered[next]
        if state.preview != nil { state.preview = nil; togglePreview() }
    }

    /// Rows (tiles whose vertical centres fall inside the first tile's span), each left to right.
    static func readingOrder(_ tiles: [ExposeTileModel]) -> [CGWindowID] {
        var rest = tiles.sorted { $0.slot.minY < $1.slot.minY }
        var out: [CGWindowID] = []
        while let first = rest.first {
            let row = rest.filter { $0.slot.midY <= first.slot.maxY }
            rest.removeAll { t in row.contains { $0.id == t.id } }
            out += row.sorted { $0.slot.minX < $1.slot.minX }.map(\.id)
        }
        return out
    }

    // MARK: - Pointer

    /// Where the pointer was when the keyboard last moved the selection (or Exposé opened). Hover
    /// only takes the selection back once the pointer has really moved: tiles re-laid out under a
    /// still pointer (typing a filter) must not steal what the arrows chose.
    private var pointerAnchor: CGPoint?

    private func keyboardChoseSelection() {
        state.selectionIsDeliberate = true
        pointerAnchor = NSEvent.mouseLocation
    }

    /// Continuous hover over a tile (nil = the pointer left `id`). Hovering selects, like the
    /// window switcher and Mission Control: one highlighted tile, whatever moved it.
    func hover(_ id: CGWindowID, inside: Bool) {
        guard !inside else {
            if state.hoveredID != id { state.hoveredID = id }
            guard state.phase == .shown, !isClosing, drag.id == nil, state.preview == nil else { return }
            if let anchor = pointerAnchor {
                let p = NSEvent.mouseLocation
                guard hypot(p.x - anchor.x, p.y - anchor.y) > 4 else { return }
                pointerAnchor = nil
            }
            if state.selectedID != id { state.selectedID = id }
            if !state.selectionIsDeliberate { state.selectionIsDeliberate = true }
            return
        }
        if state.hoveredID == id { state.hoveredID = nil }
    }

    func setQuery(_ query: String) {
        guard query != state.query else { return }
        withAnimation(enterAnimation) {
            state.query = query
            relayout()
        }
    }

    private func showError(_ message: String, on uuid: String) {
        withAnimation(spring(0.3)) { state.errors[uuid] = message }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.generation == gen, self.state.errors[uuid] == message else { return }
            withAnimation(AppearanceStore.shared.motion.ease(0.25)) { self.state.errors[uuid] = nil }
        }
    }

    // MARK: - Desktops: add / remove

    // Every change goes through the same entry points as the overview and the Mission Control
    // surface (`OverviewSpaceControls` → `SpaceLifecycle`): one limit, one busy state, the same
    // native-Mission-Control suppression, the same question for a Space that holds windows and
    // the same fate for its windows (macOS hands them to the neighbour). Exposé only draws it.

    /// The "+" chip, the New Desktop lane and ⌘N: a Desktop at the end of `uuid`'s row. Once it
    /// exists, the display browses it (empty: ↩ or a click on the background goes there).
    /// False when nothing was started (limit reached, already adding there).
    @discardableResult
    func addSpace(on uuid: String) -> Bool {
        guard !isClosing, isVisible else { return false }
        let count = SpacesModel.shared.spaces.filter { $0.displayUUID == uuid }.count
        guard count < SpaceLifecycle.maxSpacesPerDisplay else {
            showError(LifecycleError.limitReached.errorDescription ?? String(localized: "No room for another Desktop."), on: uuid)
            return false
        }
        guard !SpaceLifecycleUI.shared.creatingOn.contains(uuid) else { return false }
        lifecycleUUID = uuid
        let gen = generation
        HotkeyLog.write("expose add desktop display=\(uuid.prefix(8)) have=\(count)")
        OverviewSpaceControls.create(on: uuid) { [weak self] created in
            guard let self, self.generation == gen, self.isVisible, !self.isClosing else { return }
            self.spaceCreated(created)
        }
        return true
    }

    /// ⌘N: on the display under the pointer (where the person is looking).
    func addSpaceUnderPointer() {
        guard let uuid = screenUnderMouse()?.displayUUID else { return }
        addSpace(on: uuid)
    }

    private func spaceCreated(_ created: SpaceRef) {
        HotkeyLog.write("expose added desktop=\(created.number) id=\(created.id)")
        restoreKeyFocus()
        state.preview = nil
        guard let pending = pendingCreateMove else {
            browseNew(created)
            return
        }
        pendingCreateMove = nil
        // A tile waits in the "+": the new chip arrives first and the tile follows into it. The
        // display browses the new Desktop only once the window is there (browsing it now would
        // filter the waiting tile out of Active Desktops).
        withAnimation(enterAnimation) { rebuild(animated: false) }
        if let (_, sourceUUID) = tile(pending.id), let source = state.displays[sourceUUID],
           let target = state.displays[created.displayUUID],
           let chip = target.chips.first(where: { $0.id == created.id }) {
            let landing = CGRect(x: chip.rect.midX - 28, y: chip.rect.midY - 16, width: 56, height: 32)
                .offsetBy(dx: target.quartzOrigin.x - source.quartzOrigin.x, dy: target.quartzOrigin.y - source.quartzOrigin.y)
            withAnimation(WindowDragMotion.gate(spring(0.3))) { state.leaving[pending.id] = landing }
        }
        // Fresh topology for the plan: the window's Spaces were read before the Desktop existed.
        let window = SpacesModel.shared.windows.first { $0.id == pending.id } ?? pending.window
        let gen = generation
        let finished = moveFinished(pending.id, reportOn: pending.uuid, gen: gen)
        HotkeyLog.write("expose move wid=\(pending.id) → space=\(created.number) (new)")
        runMove(window, to: created) { [weak self] error in
            finished(error)
            guard error == nil, let self, self.generation == gen, self.isVisible, !self.isClosing else { return }
            self.browseNew(created)
        }
    }

    /// The display shows its new, empty Desktop: ↩ or a click on the background goes there.
    private func browseNew(_ created: SpaceRef) {
        pointerAnchor = NSEvent.mouseLocation
        withAnimation(enterAnimation) {
            state.browsing[created.displayUUID] = created.id
            state.selectedID = nil
            rebuild(animated: false)
        }
        prefetchThumbnails()
    }

    /// The chip's or section header's "×", and ⌘⌫. A Space with windows asks first (inline, under
    /// what was clicked); an empty one goes at once. Asking again (second "×", ⌘⌫) confirms.
    func requestRemove(_ space: SpaceRef, fromHeader: Bool = false) {
        guard !isClosing, isVisible else { return }
        if let reason = SpaceLifecycle.shared.removability(of: space) {
            showError(reason.errorDescription ?? String(localized: "That Desktop can’t be removed."), on: space.displayUUID)
            return
        }
        let ui = SpaceLifecycleUI.shared
        guard !ui.removing.contains(space.id), !removalPending.contains(space.id) else { return }
        if OverviewSpaceControls.windowCount(of: space) > 0, ui.confirming != space.id {
            confirmFromHeader = fromHeader
            state.preview = nil
            OverviewSpaceControls.requestRemove(space)
            return
        }
        performRemove(space)
    }

    /// ⌘⌫: the desktop the display under the pointer browses. Never the current one by keyboard.
    func removeBrowsedSpace() {
        let under = screenUnderMouse()?.displayUUID.flatMap { state.browsing[$0] }
        guard let id = ExposeLayout.removalTarget(underPointer: under, browsing: Array(state.browsing.values)),
              let space = SpacesModel.shared.spaces.first(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        requestRemove(space)
    }

    /// The question's Remove button, ↩, or ⌘⌫ again.
    func confirmRemove() {
        guard let id = SpaceLifecycleUI.shared.confirming,
              let space = SpacesModel.shared.spaces.first(where: { $0.id == id }) else {
            cancelRemove()
            return
        }
        performRemove(space)
    }

    /// Cancel, Esc, or a click on the background.
    func cancelRemove() {
        guard SpaceLifecycleUI.shared.confirming != nil else { return }
        OverviewSpaceControls.cancelRemove()
    }

    private func performRemove(_ space: SpaceRef) {
        lifecycleUUID = space.displayUUID
        HotkeyLog.write("expose remove desktop=\(space.number) id=\(space.id)")
        let lifecycle = SpaceLifecycle.shared
        // The Space its display is on: SpaceLifecycle would step onto the neighbour with the
        // animated transition, whose screen capture and overlay sit above Exposé. Step there
        // under Exposé instead (it is on every Space), then remove a Space no longer current.
        guard CGS.shared.currentSpaceID(on: space.displayUUID) == space.id, !lifecycle.isBusy,
              let neighbor = lifecycle.neighbor(of: space) else {
            OverviewSpaceControls.requestRemove(space, confirmed: true)
            return
        }
        cancelRemove()
        let gen = generation
        withAnimation(enterAnimation) {
            removalPending.insert(space.id)
            relayout()
        }
        SpacesModel.shared.switchUnderSurface(to: neighbor)
        waitUntilCurrent(neighbor, attempts: 0) { [weak self] landed in
            guard let self, self.generation == gen else { return }
            self.removalPending.remove(space.id)
            guard landed else {
                self.showError(LifecycleError.timeout.errorDescription ?? String(localized: "macOS didn’t switch Desktops."),
                               on: space.displayUUID)
                self.lifecycleSettled()
                return
            }
            OverviewSpaceControls.requestRemove(space, confirmed: true)
        }
    }

    private func waitUntilCurrent(_ space: SpaceRef, attempts: Int, then done: @escaping (Bool) -> Void) {
        if CGS.shared.currentSpaceID(on: space.displayUUID) == space.id { return done(true) }
        guard attempts < 30 else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitUntilCurrent(space, attempts: attempts + 1, then: done)
        }
    }

    /// For as long as this open lasts: the shared add/remove state (progress, dimming, the
    /// question) is mirrored into Exposé's model, and once nothing runs any more the Spaces are
    /// read again — a new chip slides in, a removed one (and a browse of it) goes.
    private func observeLifecycle(_ gen: Int) {
        lifecycleSubscriptions.removeAll()
        let ui = SpaceLifecycleUI.shared
        // `@Published` fires before the value is stored: read it on the next turn.
        ui.$creatingOn.dropFirst().map { _ in () }
            .merge(with: ui.$removing.dropFirst().map { _ in () }, ui.$confirming.dropFirst().map { _ in () })
            .sink { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == gen, self.isVisible, !self.isClosing else { return }
                    withAnimation(self.enterAnimation) { self.relayout() }
                }
            }
            .store(in: &lifecycleSubscriptions)
        ui.$creatingOn.combineLatest(ui.$removing)
            .map { $0.isEmpty && $1.isEmpty }
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                // After the completion handlers ran (the new Desktop browsed, its tile moving).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard let self, self.generation == gen, self.isVisible, !self.isClosing else { return }
                    self.lifecycleSettled()
                }
            }
            .store(in: &lifecycleSubscriptions)
        // Failures are reported through the overview's status chip; Exposé shows them as its own
        // error, on the display it was changing.
        OverviewFeedback.shared.$message
            .dropFirst()
            .compactMap { $0 }
            .filter(\.isError)
            .sink { [weak self] message in
                guard let self, self.generation == gen, self.isVisible, let uuid = self.lifecycleUUID else { return }
                self.showError(message.text, on: uuid)
            }
            .store(in: &lifecycleSubscriptions)
    }

    private func lifecycleSettled() {
        lifecycleUUID = nil
        // The new Desktop never came: the tile waiting in the "+" goes home.
        if let pending = pendingCreateMove {
            pendingCreateMove = nil
            restoreTile(pending.id)
        }
        SpacesModel.shared.refresh()
        rebuild(animated: true)
        prefetchThumbnails()
        restoreKeyFocus()
    }

    /// Mission Control takes the keyboard while it adds or removes a Desktop; give it back to the
    /// panel under the pointer so Esc, arrows and typing keep working.
    private func restoreKeyFocus() {
        guard isVisible, !isClosing, !passThrough else { return }
        NSApp.activate(ignoringOtherApps: true)
        (panels[screenUnderMouse()?.displayUUID ?? ""] ?? panels.values.first)?.makeKey()
    }

    // MARK: - Drag to a Space chip

    /// What a drop does: move the window to a Space, or make a new Desktop on a display for it.
    private enum DropAction {
        case space(SpaceRef)
        case newSpace(String)
    }

    /// The Space chip (or "+" chip) under a point given in the source panel's coordinates, on any
    /// display: a drag keeps reporting to the panel it started on even when the pointer is over
    /// another one. A "+" that can't add right now (limit, already adding) takes no drop.
    private func chipHit(at location: CGPoint, from uuid: String) -> (action: DropAction, rect: CGRect, uuid: String)? {
        guard let source = state.displays[uuid] else { return nil }
        let global = CGPoint(x: location.x + source.quartzOrigin.x, y: location.y + source.quartzOrigin.y)
        for (key, display) in state.displays {
            let local = CGPoint(x: global.x - display.quartzOrigin.x, y: global.y - display.quartzOrigin.y)
            guard CGRect(origin: .zero, size: display.size).contains(local) else { continue }
            if let chip = display.chips.first(where: { ExposeLayout.chipDropRect($0.rect).contains(local) }) {
                return (.space(chip.space), chip.rect, key)
            }
            if let add = display.add, !add.isFull, !add.isBusy, ExposeLayout.chipDropRect(add.rect).contains(local) {
                return (.newSpace(key), add.rect, key)
            }
        }
        return nil
    }

    /// Where a drop at `location` (source panel coordinates) would take the window: a Space chip or
    /// the "+" chip on any display, or in All Windows another Space's section (header + lane) or
    /// the New Desktop lane. `landing` is where the tile flies, in the coordinates of the display
    /// that was hit.
    private func dropHit(at location: CGPoint, from uuid: String,
                         dragging id: CGWindowID) -> (action: DropAction, landing: CGRect, uuid: String)? {
        if let (action, rect, key) = chipHit(at: location, from: uuid) {
            return (action, CGRect(x: rect.midX - 28, y: rect.midY - 16, width: 56, height: 32), key)
        }
        guard isAllWindows, let source = state.displays[uuid] else { return nil }
        let own = windows.first { $0.id == id }?.space?.id
        let global = CGPoint(x: location.x + source.quartzOrigin.x, y: location.y + source.quartzOrigin.y)
        for (key, display) in state.displays {
            let local = CGPoint(x: global.x - display.quartzOrigin.x, y: global.y - display.quartzOrigin.y)
            guard CGRect(origin: .zero, size: display.size).contains(local) else { continue }
            var lanes = display.headers.map { ExposeLayout.Lane(space: $0.spaceID, rect: $0.lane) }
            if let lane = display.newLane, display.add?.isBusy != true {
                lanes.append(ExposeLayout.Lane(space: ExposeLayout.newSpaceLane, rect: lane))
            }
            let chips = display.chips.map(\.rect) + [display.add?.rect].compactMap { $0 }
            guard let hit = ExposeLayout.laneHit(at: local, lanes: lanes, chips: chips, own: own) else { return nil }
            if hit == ExposeLayout.newSpaceLane, let lane = display.newLane {
                // Into the lane's "+", where the new Desktop's section will start.
                return (.newSpace(key), CGRect(x: lane.minX + 4, y: lane.midY - 16, width: 56, height: 32), key)
            }
            guard let header = display.headers.first(where: { $0.spaceID == hit }),
                  let space = SpacesModel.shared.spaces.first(where: { $0.id == hit }) else { return nil }
            // Into the section's header, next to its title: where the window will be listed.
            return (.space(space), CGRect(x: header.rect.minX + 4, y: header.rect.midY - 16, width: 56, height: 32), key)
        }
        return nil
    }

    func dragChanged(_ id: CGWindowID, uuid: String, location: CGPoint) {
        let origin = state.displays[uuid]?.quartzOrigin ?? .zero
        let global = CGPoint(x: location.x + origin.x, y: location.y + origin.y)
        if drag.id != id {
            withAnimation(spring(0.25)) {
                drag.id = id
                drag.sourceUUID = uuid
                drag.location = location
                drag.global = global
            }
        } else {
            drag.location = location
            drag.global = global
        }
        var target: CGSSpaceID?
        var new: String?
        switch dropHit(at: location, from: uuid, dragging: id)?.action {
        case .space(let space)?: target = space.id
        case .newSpace(let display)?: new = display
        case nil: break
        }
        if state.dropTarget != target || state.dropNew != new {
            withAnimation(spring(0.2)) {
                state.dropTarget = target
                state.dropNew = new
            }
        }
    }

    func dragEnded(_ id: CGWindowID, uuid: String, location: CGPoint) {
        state.dropTarget = nil
        state.dropNew = nil
        guard let hit = dropHit(at: location, from: uuid, dragging: id),
              let source = state.displays[uuid], let target = state.displays[hit.uuid],
              let (tile, _) = tile(id), !tile.isShelf,
              let window = windows.first(where: { $0.id == id })
        else {
            withAnimation(spring(0.3)) { drag.id = nil; drag.sourceUUID = nil }
            return
        }
        let chipUUID = hit.uuid
        if case .space(let destination) = hit.action, window.space?.id == destination.id {
            withAnimation(spring(0.3)) { drag.id = nil; drag.sourceUUID = nil }
            return
        }
        // Hand the dragged position over to `leaving` in the same transaction, then fly into the chip.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            state.leaving[id] = ExposeDragState.draggedRect(for: tile.slot, at: location)
            drag.id = nil
            drag.sourceUUID = nil
        }
        // The chip (or section header) in the source panel's coordinates: on another display the
        // tile flies off this screen's edge towards it.
        let dx = target.quartzOrigin.x - source.quartzOrigin.x, dy = target.quartzOrigin.y - source.quartzOrigin.y
        let landing = hit.landing.offsetBy(dx: dx, dy: dy)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(WindowDragMotion.gate(self.spring(0.32))) {
                self.state.leaving[id] = landing
                self.state.moving.insert(id)
            }
        }
        let destination: SpaceRef
        switch hit.action {
        case .space(let space):
            destination = space
        case .newSpace(let display):
            // Create first, then move, as the overview's "+" tile does: the tile waits in the "+"
            // (spinning) until macOS has made the Desktop, then the move runs through `runMove`.
            HotkeyLog.write("expose move wid=\(id) → new desktop on display=\(display.prefix(8))")
            pendingCreateMove = (id, window.info, chipUUID)
            if !addSpace(on: display) {
                pendingCreateMove = nil
                DispatchQueue.main.async { [weak self] in self?.restoreTile(id) }
            }
            return
        }
        HotkeyLog.write("expose move wid=\(id) → space=\(destination.number)")
        runMove(window.info, to: destination, completion: moveFinished(id, reportOn: chipUUID, gen: generation))
    }

    /// What every Exposé move does once `runMove` answers: on failure the tile flies back home and
    /// the reason shows on `uuid`; on success the window is re-read where it now lives.
    private func moveFinished(_ id: CGWindowID, reportOn uuid: String, gen: Int) -> (String?) -> Void {
        return { [weak self] error in
            guard let self, self.generation == gen else { return }
            if let error {
                HotkeyLog.write("expose move failed wid=\(id): \(error)")
                self.restoreTile(id)
                self.showError(error, on: uuid)
                return
            }
            HotkeyLog.write("expose move ok wid=\(id)")
            SpacesModel.shared.refresh()
            withAnimation(self.enterAnimation) {
                self.state.moving.remove(id)
                self.state.leaving[id] = nil
                self.rebuild(animated: false)
            }
        }
    }

    /// A tile that flew into a chip goes back to its slot (the move or the new Desktop failed).
    private func restoreTile(_ id: CGWindowID) {
        withAnimation(spring(0.34)) {
            state.leaving[id] = nil
            state.moving.remove(id)
        }
    }

    /// The person moved it: a good spot on its new desktop, now or when that desktop is shown.
    private static func landed(_ window: WindowInfo, on space: SpaceRef) {
        WindowLanding.shared.arrived(windowID: window.id, spaceID: space.id, displayUUID: space.displayUUID,
                                     hint: nil, origin: window.frame)
    }

    /// The one place that calls WindowMover. The plan is read off the main thread.
    ///
    /// A silent move (process assignment, a hop to a display that stays put) runs under the open
    /// Exposé. A carry (titlebar drag + Space switches) cannot: the real window has to be grabbed
    /// with nothing above it. So once the tile has flown into its chip, Exposé fades away, the
    /// window is carried straight to the destination desktop (the pointer hidden and the person's
    /// mouse held off) and focused there; Exposé comes back only to say why, if the move failed.
    /// `completion` gets nil on success or a readable reason.
    private func runMove(_ window: WindowInfo, to space: SpaceRef, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let planned = WindowMover.plan(window, to: space)
            DispatchQueue.main.async {
                guard let self else { return }
                let plan: WindowMover.PlannedMove
                switch planned {
                case .failure(let error): completion(error.localizedDescription); return
                case .success(let value): plan = value
                }
                guard !plan.isSilent else {
                    WindowMover.move(window, to: space) { result in
                        if case .failure(let error) = result { completion(error.localizedDescription); return }
                        Self.landed(window, on: space)
                        completion(nil)
                    }
                    return
                }
                let gen = self.generation
                // Let the tile land in its chip first: that is the "where it goes" the person sees
                // (no wait when "Animate window drag" is off).
                DispatchQueue.main.asyncAfter(deadline: .now() + WindowDragMotion.carryLead) { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.stepAside(true) {
                        WindowMover.move(window, to: space, options: .follow) { [weak self] result in
                            guard let self, self.generation == gen else { return }
                            switch result {
                            case .success:
                                // Already out of sight; the person is on the destination now.
                                self.close(animated: false)
                                Self.landed(window, on: space)
                                completion(nil)
                            case .failure(let error):
                                self.stepAside(false) {}
                                completion(error.localizedDescription)
                            }
                        }
                    }
                }
            }
        }
    }

    private var passThrough = false

    /// Plays Exposé's own exit animation and takes the panels out of the window list (nothing may
    /// sit above the window being grabbed) for a carry; or brings them back when it failed.
    /// Window-level alpha animations are avoided: on these borderless panels they proved unreliable.
    private func stepAside(_ on: Bool, then done: @escaping () -> Void) {
        passThrough = on
        guard on else {
            for panel in panels.values {
                panel.ignoresMouseEvents = false
                panel.orderFrontRegardless()
            }
            withAnimation(enterAnimation) { state.phase = .shown }
            NSApp.activate(ignoringOtherApps: true)
            (panels[screenUnderMouse()?.displayUUID ?? ""] ?? panels.values.first)?.makeKeyAndOrderFront(nil)
            done()
            return
        }
        panels.values.forEach { $0.ignoresMouseEvents = true }
        withAnimation(exitAnimation) { state.phase = .exiting }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.panels.values.forEach { $0.orderOut(nil) }
            done()
        }
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Our Escape for the native App Exposé must never close the Exposé that replaced it.
            if MissionControlOverlay.isSynthetic(event) { return nil }
            guard let self, self.isVisible, !self.passThrough else { return event }
            self.handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        guard !isClosing else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Desktop keys first: while "Remove Desktop N?" is asked, ↩ and Esc answer it.
        if let key = ExposeLayout.spaceKey(keyCode: event.keyCode, command: flags.contains(.command),
                                           confirming: SpaceLifecycleUI.shared.confirming != nil,
                                           searching: !state.query.isEmpty) {
            switch key {
            case .add: addSpaceUnderPointer()          // ⌘N
            case .remove: removeBrowsedSpace()         // ⌘⌫ / ⌘⌦
            case .confirm: confirmRemove()
            case .cancel: cancelRemove()
            case .clearSearch: setQuery("")
            }
            return
        }
        if flags.contains(.command) {
            switch event.keyCode {
            // ⌘W / ⌘M act on the selected window only once the person chose it (arrows, Tab,
            // pointer); on the suggestion Exposé opens with they beep instead.
            case 13: closeSelectedWindow()            // ⌘W
            case 46: minimizeSelectedWindow()         // ⌘M
            case 12: close(animated: true)            // ⌘Q closes Exposé, never quits apps
            case 123: browseStep(-1)                  // ⌘← previous desktop (look, don't go)
            case 124: browseStep(1)                   // ⌘→ next desktop
            default:
                // ⌘1 / ⌘2 / ⌘3: This App · Active Desktops · All Windows.
                if let mode = ExposeMode.forCommandDigit(keyCode: event.keyCode) { selectMode(mode) }
            }
            return
        }
        switch event.keyCode {
        case 53: // esc: preview, then search, then a browsed desktop, then Exposé itself
            if state.preview != nil {
                togglePreview()
            } else if !state.query.isEmpty {
                setQuery("")
            } else if !state.browsing.isEmpty {
                stopBrowsing()
            } else {
                close(animated: true)
            }
        case 36, 76: // return: the selected window; with none, the browsed desktop
            if let id = state.selectedID { commit(id) } else { enterBrowsedSpace() }
        case 49 where state.query.isEmpty: // space
            togglePreview()
        case 48: // tab
            if case .application = state.mode {
                cycleApp(flags.contains(.shift) ? -1 : 1)
            } else {
                cycleSelection(flags.contains(.shift) ? -1 : 1)
            }
        case 123: moveSelection(dx: -1, dy: 0)
        case 124: moveSelection(dx: 1, dy: 0)
        case 125: moveSelection(dx: 0, dy: 1)
        case 126: moveSelection(dx: 0, dy: -1)
        case 51: // delete
            if !state.query.isEmpty { setQuery(String(state.query.dropLast())) }
        default:
            guard !flags.contains(.control), let chars = event.characters, !chars.isEmpty else { return }
            let printable = chars.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700
            }
            if printable { setQuery(state.query + chars) }
        }
    }

    // MARK: - Debug trigger

    private func handleDebug(_ info: [AnyHashable: Any]?) {
        var action = (info?["action"] as? String) ?? "toggle"
        // Synthetic keys can close windows: only in debug builds or with the defaults flag
        // `defaults write <bundle id> Expose.debugActions -bool YES`.
        #if !DEBUG
        if (action == "key" || action == "error"), !UserDefaults.standard.bool(forKey: "Expose.debugActions") {
            action = "ignored"
        }
        #endif
        let mode = (info?["mode"] as? String).flatMap(ExposeMode.init(debugName:)) ?? .application(nil)
        HotkeyLog.write("expose debug action=\(action) mode=\(mode)")
        switch action {
        case "ensure": ensure(mode)
        case "close": close(animated: true)
        case "closeNow": close(animated: false)
        case "selftest": HotkeyLog.write(ExposeLayout.selfTest().report)
        case "error":
            if let uuid = screenUnderMouse()?.displayUUID {
                showError(WindowMover.MoveError.fullscreen.localizedDescription, on: uuid)
            }
        case "key":
            // Lets a script drive the keyboard path without focus games: userInfo "key" = keycode.
            if let code = (info?["key"] as? String).flatMap(UInt16.init),
               let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                            modifierFlags: (info?["cmd"] as? String) == "1" ? .command : [],
                                            timestamp: 0, windowNumber: 0, context: nil,
                                            characters: (info?["chars"] as? String) ?? "",
                                            charactersIgnoringModifiers: (info?["chars"] as? String) ?? "",
                                            isARepeat: false, keyCode: code) {
                handle(event)
            }
        case "ignored": break
        case "state":
            let tiles = state.displays.values.map { "\($0.name): tiles=\($0.tiles.count) shelf=\($0.shelf.count) chips=\($0.chips.count)" }
            HotkeyLog.write("expose state visible=\(isVisible) panels=\(panels.count) mode=\(state.mode) selected=\(state.selectedID ?? 0) browsing=\(state.browsing.values.map(String.init)) \(tiles.joined(separator: " | "))")
            // Global Quartz centres, so a script can drive real mouse drags.
            for display in state.displays.values {
                let o = display.quartzOrigin
                for t in display.tiles + display.shelf {
                    HotkeyLog.write("expose tile wid=\(t.id) app=\(t.window.app) shelf=\(t.isShelf) at=\(Int(t.slot.midX + o.x)),\(Int(t.slot.midY + o.y)) size=\(Int(t.slot.width))x\(Int(t.slot.height))")
                }
                for c in display.chips {
                    HotkeyLog.write("expose chip n=\(c.space.number) id=\(c.id) at=\(Int(c.rect.midX + o.x)),\(Int(c.rect.midY + o.y))")
                }
                if let a = display.add {
                    HotkeyLog.write("expose add-chip display=\(display.uuid.prefix(8)) full=\(a.isFull) busy=\(a.isBusy) at=\(Int(a.rect.midX + o.x)),\(Int(a.rect.midY + o.y))")
                }
                if let lane = display.newLane {
                    HotkeyLog.write("expose new-lane display=\(display.uuid.prefix(8)) at=\(Int(lane.midX + o.x)),\(Int(lane.midY + o.y))")
                }
            }
        default: toggle(mode)
        }
    }
}
