// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import Combine
import CoreGraphics

// MARK: - State

/// Where a dragged window can land outside the desk: a Space tile, or a display's "+" tile
/// (create a Space there, then move the window to it). Every display's bar takes part.
enum MissionControlDropSlot: Hashable {
    case space(CGSSpaceID)
    case add(display: String)
}

/// A window tile being dragged. It lands on the desk (reposition/snap the real window), on a Space
/// tile of any display (hand the window to that Space) or on a "+" tile. `pointer` is in the
/// origin panel's view points; everything else is global Quartz.
struct MissionControlWindowDrag: Equatable {
    /// The window as it was when the drag began (the card draws it on any display).
    let window: WindowInfo
    /// Its Space is on screen, so the card can show the real capture instead of a ghost.
    let isLive: Bool
    /// Display whose desk the drag started on (snap previews draw only there).
    let displayUUID: String
    /// The real frame when the drag began, in Quartz.
    let originalFrame: CGRect
    /// Where the dragged outline is now, unclamped, in Quartz.
    let freeFrame: CGRect
    /// Pointer position in the origin panel's coordinate space (top-left, points).
    let pointer: CGPoint
    /// Pointer in global Quartz, so the panel of another display can draw the card.
    let pointerGlobal: CGPoint
    /// Pointer offset inside the tile that started the drag, for the floating card.
    let grab: CGSize
    /// Drop slot (any display) under the pointer, if any.
    let slot: MissionControlDropSlot?
    let inDesk: Bool
    /// Snap destination chosen for the current outline center.
    let target: MissionControlSnap.Target?
    /// Every zone of the active modifier layer, drawn faintly behind the target.
    let zones: [MissionControlSnap.Zone]
    /// Last center at which the snap zone changed — the anti-flicker dead band.
    let lastSnapCenter: CGPoint?
}

/// What the open surface is doing, shared by the panels of every display: a hover on one screen
/// must not leave a stale preview on another, and the keyboard drives the display under the pointer.
final class MissionControlState: ObservableObject {
    enum Focus: Equatable { case bar, desk }

    struct Message: Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    /// Space chosen with the keyboard (←/→). `↵` opens it. A click opens directly.
    @Published var selectedID: CGSSpaceID?
    /// Space under the pointer (after a short dwell): the desk shows it without switching.
    @Published var previewID: CGSSpaceID?
    /// Slot a window is being dragged over; that tile lights up, on whichever display it is.
    @Published var dropTarget: MissionControlDropSlot?
    @Published var selectedWindowID: CGWindowID?
    @Published var windowDrag: MissionControlWindowDrag?
    /// Esc during a drag: stop previewing and never apply, even if the mouse keeps moving.
    @Published var dragCancelled = false
    /// Inline status ("Moving…", a move error). Clears itself.
    @Published private(set) var message: Message?
    /// Keyboard focus: the Spaces bar or the windows on the desk (Tab / ↓ / ↑ move between them).
    @Published var focus: Focus = .bar
    /// Display the keyboard drives: the one under the pointer.
    @Published var keyDisplayUUID: String?
    /// Snap layer from the held modifiers, updated on `.flagsChanged` so a still pointer follows.
    @Published var layer: MissionControlSnap.Layer = .edges

    /// Drop slots of every display in global Quartz. Written by the views from their layout,
    /// read at hit-test time; not published (a layout pass must not re-render every panel).
    var dropSlots: [String: [MissionControlDropSlot: CGRect]] = [:]

    private var dismiss: DispatchWorkItem?
    private var hoverWork: DispatchWorkItem?
    private var hoveredID: CGSSpaceID?

    /// Dwell before a hovered tile takes over the desk: sweeping the pointer across the bar on
    /// the way to the desk must not flip through every Space.
    static let hoverDelay: TimeInterval = 0.12

    func reset(selected: CGSSpaceID?, keyDisplay: String?) {
        dismiss?.cancel()
        dismiss = nil
        hoverWork?.cancel()
        hoverWork = nil
        hoveredID = nil
        selectedID = selected
        previewID = nil
        dropTarget = nil
        selectedWindowID = nil
        windowDrag = nil
        dragCancelled = false
        message = nil
        focus = .bar
        keyDisplayUUID = keyDisplay
        layer = .edges
        dropSlots = [:]
    }

    /// Esc pressed mid-drag: the window keeps its frame, the floating card disappears.
    func cancelDrag() {
        guard windowDrag != nil else { return }
        dragCancelled = true
        windowDrag = nil
        dropTarget = nil
    }

    func say(_ text: String, isError: Bool = false, for seconds: TimeInterval = 3.2) {
        dismiss?.cancel()
        message = Message(text: loc(text), isError: isError)
        let work = DispatchWorkItem { [weak self] in self?.message = nil }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Hover preview

    /// The pointer entered a Space tile: show it on the desk after `hoverDelay`.
    func hoverEntered(_ id: CGSSpaceID) {
        guard windowDrag == nil else { return }
        hoveredID = id
        hoverWork?.cancel()
        guard previewID != id else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoveredID == id, self.windowDrag == nil else { return }
            self.previewID = id
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    /// The pointer left a tile. The preview stays: the person is usually heading for the desk to
    /// look at (or drag) those windows. It ends on the header/footer, outside the panel, or when
    /// another tile wins the dwell.
    func hoverExited(_ id: CGSSpaceID) {
        guard hoveredID == id else { return }
        hoveredID = nil
        hoverWork?.cancel()
        hoverWork = nil
    }

    func clearPreview() {
        hoverWork?.cancel()
        hoverWork = nil
        hoveredID = nil
        if previewID != nil { previewID = nil }
    }

    /// The drop slot under a global Quartz point, on any display.
    func slot(at point: CGPoint) -> MissionControlDropSlot? {
        for (_, slots) in dropSlots {
            if let hit = slots.first(where: { $0.value.insetBy(dx: -6, dy: -8).contains(point) }) {
                return hit.key
            }
        }
        return nil
    }
}

/// Closures the views call instead of reaching for the controller, so the hosting view never
/// holds the singleton (no retain cycle while a panel is on screen) and offscreen renders can pass
/// inert ones.
struct MissionControlActions {
    var close: () -> Void
    /// Go to the Space (animated transition) and close.
    var open: (SpaceRef) -> Void
    /// Raise the window (switching Space when needed) and close.
    var focus: (WindowInfo) -> Void
    /// Hand a window to a Space of any display.
    var move: (CGWindowID, CGSSpaceID) -> Void
    /// Reposition/snap a window on the current Space. `label` names the snap for the footer.
    var reposition: (WindowInfo, CGRect, String?) -> Void
    /// Add a Space to a display; with a window, move it there once the Space exists.
    var create: (String, CGWindowID?) -> Void
    /// First step of a removal (asks first when the Space holds windows).
    var remove: (SpaceRef) -> Void
    var confirmRemove: (SpaceRef) -> Void
    var cancelRemove: () -> Void
    /// The pointer is over this display's panel: the keyboard follows it.
    var activateDisplay: (String) -> Void

    static let inert = MissionControlActions(
        close: {}, open: { _ in }, focus: { _ in }, move: { _, _ in }, reposition: { _, _, _ in },
        create: { _, _ in }, remove: { _ in }, confirmRemove: { _ in }, cancelRemove: {},
        activateDisplay: { _ in })
}

// MARK: - Content

/// Everything one display's surface draws, as plain values. The live surface builds it from
/// `SpacesModel` and `Store`; offscreen renders build it from sample data, so the views never
/// reach for a global that reads or writes the person's files.
struct MissionControlContent {
    struct Space: Identifiable, Equatable {
        let ref: SpaceRef
        let name: String
        let color: Color
        /// Windows drawn on the desk, front-most first.
        let windows: [WindowInfo]
        /// The few windows the bar miniature draws.
        let miniature: [WindowInfo]
        var id: CGSSpaceID { ref.id }
    }

    var displayUUID: String
    var displayLabel: String
    var spaces: [Space]
    var currentID: CGSSpaceID?
    /// Full display, Quartz. The bar miniatures and the global hit-test use it.
    var bounds: CGRect
    /// Usable frame (menu bar and Dock removed), Quartz. The desk draws it.
    var visible: CGRect
    /// Usable frame Snap computes targets in (Stage Manager strip removed too), Quartz.
    var snapVisible: CGRect
    var gaps: SnapGaps = .none
    var snapOptions: SnapGeometryOptions = .default
    /// "Its 3 windows move to Desktop 2." for the Space being confirmed for removal, if on here.
    var removalDetail: String?

    /// Width / height of the display, for tiles that look like it (ultrawide included).
    var aspect: CGFloat {
        guard bounds.height > 0 else { return Design.cardAspect }
        return min(3.6, max(1.2, bounds.width / bounds.height))
    }

    var canAddSpace: Bool { spaces.count < SpaceLifecycle.maxSpacesPerDisplay }

    func space(_ id: CGSSpaceID?) -> Space? {
        guard let id else { return nil }
        return spaces.first { $0.id == id }
    }

    var current: Space? { space(currentID) ?? spaces.first }

    /// The Space the desk draws: hover preview first, then the keyboard selection, then the one
    /// really current on this display. Ids of other displays are ignored.
    func shown(preview: CGSSpaceID?, selected: CGSSpaceID?) -> Space? {
        space(preview) ?? space(selected) ?? current
    }

    /// The Space ←/→ and ↵ act on.
    func selected(_ id: CGSSpaceID?) -> Space? { space(id) ?? current }

    /// Windows of a Space that can be drawn on a display: real clients inside the display, without
    /// the exact duplicates tabbed apps keep stacked under the top window. Empty captures are NOT
    /// filtered: on a hidden Space the pixels are black and the tile draws a ghost instead.
    static func drawable(_ windows: [WindowInfo], in bounds: CGRect?) -> [WindowInfo] {
        var seen = Set<String>()
        return windows.filter { window in
            if let bounds, !window.frame.intersects(bounds.insetBy(dx: -2, dy: -2)) { return false }
            return seen.insert("\(window.pid)|\(window.frame.integral)").inserted
        }
    }

    /// Reads the live topology. Main thread.
    static func live(displayUUID: String) -> MissionControlContent {
        let model = SpacesModel.shared
        let store = Store.shared
        let display = model.displays.first { $0.uuid == displayUUID }
        let index = model.displays.firstIndex { $0.uuid == displayUUID }
        let bounds = CGS.shared.displayBounds(uuid: displayUUID)
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = visibleFrame(of: displayUUID) ?? bounds
        let snapVisible = SnapSettings.shared.screens()
            .first { $0.frame == bounds }?.visible ?? visible
        let spaces = model.spaces.filter { $0.displayUUID == displayUUID }.map { ref in
            let windows = drawable(model.windows(on: ref), in: bounds)
            return Space(ref: ref, name: store.name(for: ref), color: store.color(for: ref),
                         windows: windows, miniature: Array(windows.prefix(6)))
        }
        let label: String = {
            guard let display, let index else { return String(localized: "Display") }
            return String(localized: "Display \(index + 1) · \(Design.cleanDisplayName(display.name))")
        }()
        let settings = SnapSettings.shared.data
        var detail: String?
        if let confirming = SpaceLifecycleUI.shared.confirming,
           let ref = spaces.first(where: { $0.id == confirming })?.ref {
            detail = OverviewSpaceControls.consequence(of: ref)
        }
        return MissionControlContent(
            displayUUID: displayUUID, displayLabel: label, spaces: spaces,
            currentID: display?.currentSpaceID, bounds: bounds, visible: visible,
            snapVisible: snapVisible, gaps: settings.gaps, snapOptions: settings.geometryOptions,
            removalDetail: detail)
    }

    /// The screen's usable frame converted from AppKit (bottom-left) to Quartz (top-left).
    private static func visibleFrame(of uuid: String) -> CGRect? {
        guard let screen = NSScreen.screens.first(where: { $0.displayUUID == uuid }) else { return nil }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? screen.frame.height
        let visible = screen.visibleFrame
        return CGRect(x: visible.minX, y: primaryHeight - visible.maxY,
                      width: max(visible.width, 1), height: max(visible.height, 1))
    }
}

// MARK: - Surface

/// Mission-Control-shaped overview with a different idea: the Spaces bar and the windows of the
/// Space you are looking at are on screen at the same time, a window can be dragged straight onto
/// a Space (of any display) or snapped in place, and Spaces are added and removed right there.
///
/// Public API (main thread):
///   `MissionControlSurface.shared.toggle()` — shortcut / menu entry
///   `MissionControlSurface.shared.show()`   — idempotent, safe from a detector loop
///   `MissionControlSurface.shared.close()`
///   `MissionControlSurface.shared.isVisible`
///   `MissionControlSurface.shared.restoreKeyFocus()` — after something else took the keyboard
///
/// One borderless `NSPanel` per display, created on show and destroyed on close, exactly like
/// `Panels` does for the overview. The panel owns the window-level frost; `Panels.frosted(hosting)`
/// is reused because an `NSVisualEffectView` inside the hosting view does not sample the desktop.
final class MissionControlSurface {
    static let shared = MissionControlSurface()

    let state = MissionControlState()

    /// Same panel contract as `AltPanel`: key-capable (it takes the keyboard), never "adjusted"
    /// by AppKit (a full-screen overlay must sit exactly on its screen).
    private final class MCPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private var panels: [String: MCPanel] = [:]
    /// Display whose Spaces the keyboard drives.
    private var keyUUID: String?
    private var keyMonitor: Any?
    private var flagsMonitors: [Any] = []
    private var refreshTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var subscriptions = Set<AnyCancellable>()
    /// A move that needs the real window (titlebar drag) hides our panels for its duration.
    private var passThrough = false
    /// Our live-thumbnail request is running and must end on close (only ours: the loop is
    /// shared per owner).
    private var ownsLive = false
    private static let liveOwner = "mission-control"

    /// Our own bookkeeping: `NSWindow.isVisible` is unreliable at the screen-saver level.
    var isVisible: Bool { !panels.isEmpty }

    private init() {}

    // MARK: - Show / close

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        guard panels.isEmpty else { return }
        // One surface at a time. The overview, Exposé, the switcher and Launchpad all own key
        // monitors; stacking this on top of any of them fights over Esc.
        Panels.shared.closeAllSurfaces(keeping: .missionControl)

        let model = SpacesModel.shared
        model.refresh()
        model.filter = ""
        // The keyboard drives the display under the pointer, not "the first display's Space".
        let pointerUUID = Self.displayUnderPointer()
        let keyDisplay = model.displays.first { $0.uuid == pointerUUID }?.uuid ?? model.displays.first?.uuid
        let keyCurrent = model.displays.first { $0.uuid == keyDisplay }?.currentSpaceID
        state.reset(selected: keyCurrent, keyDisplay: keyDisplay)
        #if DEBUG
        applySnapshotHooks()
        #endif

        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID,
                  model.displays.contains(where: { $0.uuid == uuid }) else { continue }
            let panel = makePanel()
            panels[uuid] = panel
            panel.setFrame(screen.frame, display: false)
            // Theme the surface to this screen; the store is observable, so a settings change
            // re-renders an open surface. The frost lives on the window, not inside the view.
            let root = MissionControlLiveRoot(displayUUID: uuid, state: state, actions: actions)
                .appearanceScope(.overview, nsScreen: screen)
                .environment(\.appearanceHostFrosts, true)
            let hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = Panels.frosted(hosting)
            panel.contentView?.wantsLayer = true
            panel.contentView?.autoresizingMask = [.width, .height]
            AppearanceWindowStyler.apply(to: panel, surface: .overview, screen: screen)
            panel.setFrame(screen.frame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
            if panel.frame != screen.frame { panel.setFrame(screen.frame, display: true) }
        }

        guard !panels.isEmpty else { state.say(String(localized: "No Spaces found."), isError: true); return }

        keyUUID = (keyDisplay.flatMap { panels[$0] } != nil) ? keyDisplay : panels.keys.first
        state.keyDisplayUUID = keyUUID
        NSApp.activate(ignoringOtherApps: true)
        keyPanel?.makeKeyAndOrderFront(nil)

        installMonitors()
        observeScreenChanges()
        observeLifecycle()
        refreshThumbnails()
        // The topology can change while the surface is up (a window closed, a Space added).
        // While a window is being dragged, leave the model alone: republishing the window list
        // recreates the tiles and can drop the gesture mid-drag.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.isVisible, !self.passThrough, self.state.windowDrag == nil else { return }
            SpacesModel.shared.refresh()
            self.refreshThumbnails()
        }
        HotkeyLog.write("mission-control: open displays=\(panels.count) spaces=\(model.spaces.count) windows=\(model.windows.count) key=\(keyUUID?.prefix(8) ?? "-")")
    }

    func close() {
        guard isVisible else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        flagsMonitors.forEach { NSEvent.removeMonitor($0) }
        flagsMonitors.removeAll()
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        subscriptions.removeAll()
        if ownsLive { Thumbnails.shared.stopLive(owner: Self.liveOwner) }
        ownsLive = false
        for panel in panels.values {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        let count = panels.count
        panels.removeAll()
        keyUUID = nil
        passThrough = false
        if SpaceLifecycleUI.shared.confirming != nil { OverviewSpaceControls.cancelRemove() }
        state.reset(selected: nil, keyDisplay: nil)
        // If we opened over the native Mission Control, leaving it behind would look like the
        // surface vanished into a frozen screen.
        MissionControlOverlay.shared.dismissNativeIfVisible()
        HotkeyLog.write("mission-control: closed panels=\(count)")
    }

    /// Gives the keyboard back to the panel of the display the keyboard drives. For whoever took
    /// it while the surface stayed up (adding/removing a Space drives the native Mission Control).
    func restoreKeyFocus() {
        guard isVisible, !passThrough else { return }
        NSApp.activate(ignoringOtherApps: true)
        keyPanel?.makeKeyAndOrderFront(nil)
    }

    private var keyPanel: MCPanel? {
        keyUUID.flatMap { panels[$0] } ?? panels.values.first
    }

    private static func displayUnderPointer() -> String? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        return screen?.displayUUID
    }

    private func makePanel() -> MCPanel {
        let panel = MCPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        return panel
    }

    private var actions: MissionControlActions {
        MissionControlActions(
            close: { [weak self] in self?.close() },
            open: { [weak self] space in self?.open(space) },
            focus: { [weak self] window in self?.focus(window) },
            move: { [weak self] windowID, spaceID in self?.move(windowID: windowID, to: spaceID) },
            reposition: { [weak self] window, frame, label in
                self?.reposition(window, to: frame, label: label)
            },
            create: { [weak self] display, windowID in self?.createSpace(on: display, moving: windowID) },
            remove: { [weak self] space in self?.requestRemove(space) },
            confirmRemove: { space in OverviewSpaceControls.requestRemove(space, confirmed: true) },
            cancelRemove: { OverviewSpaceControls.cancelRemove() },
            activateDisplay: { [weak self] uuid in self?.activateDisplay(uuid) }
        )
    }

    // MARK: - Actions

    /// Leaves the surface and goes to the Space with the animated transition. The Space already
    /// current on its display just closes.
    private func open(_ space: SpaceRef) {
        let current = SpacesModel.shared.displays.first { $0.uuid == space.displayUUID }?.currentSpaceID
        close()
        guard current != space.id else { return }
        SpacesModel.shared.switchTo(space)
    }

    /// Close first, then let the overview's focus path raise the window (it switches Space when
    /// needed; our panels must already be gone so the transition captures clean).
    private func focus(_ window: WindowInfo) {
        close()
        DispatchQueue.main.async { SpacesModel.shared.focus(window) }
    }

    private func activateDisplay(_ uuid: String) {
        guard isVisible, keyUUID != uuid, let panel = panels[uuid], state.windowDrag == nil else { return }
        keyUUID = uuid
        state.keyDisplayUUID = uuid
        // A selection or window focus on the other display means nothing here.
        if let selected = state.selectedID,
           SpacesModel.shared.spaces.first(where: { $0.id == selected })?.displayUUID != uuid {
            state.selectedID = SpacesModel.shared.displays.first { $0.uuid == uuid }?.currentSpaceID
            state.selectedWindowID = nil
            state.focus = .bar
        }
        if NSApp.isActive { panel.makeKey() }
    }

    private func move(windowID: CGWindowID, to spaceID: CGSSpaceID) {
        let model = SpacesModel.shared
        guard let window = model.windows.first(where: { $0.id == windowID }) else {
            state.say(String(localized: "That window is gone."), isError: true)
            return
        }
        guard let space = model.spaces.first(where: { $0.id == spaceID }) else {
            state.say(String(localized: "That Space is gone."), isError: true)
            return
        }
        move(window, to: space)
    }

    /// Drop handler: the single call into `WindowMover`. A silent move runs under the surface; a
    /// carry (pointer + Space switches) takes the person to the destination with the window.
    func move(_ window: WindowInfo, to space: SpaceRef) {
        guard !space.isFullscreen else {
            state.say(String(localized: "Full-screen Spaces can't take windows."), isError: true)
            return
        }
        guard !window.spaceIDs.contains(space.id) else {
            state.say(String(localized: "\(window.app) is already on “\(Store.shared.name(for: space))”."))
            return
        }
        let name = Store.shared.name(for: space)
        state.say(String(localized: "Moving \(window.app) to “\(name)”…"), for: 30)
        // The window leaves its desk for the destination tile at once: that is "where it goes".
        // A failed move puts it back.
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            SpacesModel.shared.beginPendingMove(window.id, to: space.id)
        }

        // Planning reads the WindowServer topology; keep it off the main thread. The move itself
        // is asynchronous too, so the surface keeps drawing while it runs.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = WindowMover.plan(window, to: space)
            DispatchQueue.main.async {
                guard let self else { return }
                let covers: Bool
                switch plan {
                case .success(let planned): covers = !planned.isSilent
                case .failure(let error):
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        SpacesModel.shared.endPendingMove(window.id)
                    }
                    self.state.say(error.localizedDescription, isError: true)
                    HotkeyLog.write("mission-control move plan failed wid=\(window.id): \(error)")
                    return
                }
                let report: (Result<Void, WindowMover.MoveError>) -> Void = { [weak self] result in
                    guard let self else { return }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        SpacesModel.shared.endPendingMove(window.id)
                    }
                    self.refreshThumbnails()
                    switch result {
                    case .success:
                        self.state.say(String(localized: "Moved \(window.app) to “\(name)”"))
                        HotkeyLog.write("mission-control move wid=\(window.id) → space=\(space.number) ok")
                        // The person moved it: a good spot on its new desktop (now or when shown).
                        WindowLanding.shared.arrived(windowID: window.id, spaceID: space.id, displayUUID: space.displayUUID,
                                                     hint: nil, origin: window.frame)
                    case .failure(let error):
                        self.state.say(error.localizedDescription, isError: true)
                        HotkeyLog.write("mission-control move wid=\(window.id) → space=\(space.number) failed: \(error)")
                    }
                }
                guard covers else {
                    WindowMover.move(window, to: space, completion: report)
                    return
                }
                // A carry: once the tile has landed on its destination, the surface steps off
                // screen (nothing of ours may sit above the window being grabbed) and the window is
                // carried straight to that desktop, pointer hidden and the person's mouse held off,
                // where it ends focused. The surface comes back only to say why, if it failed.
                DispatchQueue.main.asyncAfter(deadline: .now() + WindowDragMotion.carryLead) { [weak self] in
                    guard let self, self.isVisible else {
                        SpacesModel.shared.endPendingMove(window.id)
                        return
                    }
                    self.setPassThrough(true)
                    WindowMover.move(window, to: space, options: .follow) { [weak self] result in
                        guard let self else { return }
                        if case .success = result {
                            SpacesModel.shared.endPendingMove(window.id)
                            HotkeyLog.write("mission-control move wid=\(window.id) → space=\(space.number) ok (carried)")
                            self.close()
                            WindowLanding.shared.arrived(windowID: window.id, spaceID: space.id, displayUUID: space.displayUUID,
                                                         hint: nil, origin: window.frame)
                        } else {
                            self.setPassThrough(false)
                            report(result)
                        }
                    }
                }
            }
        }
    }

    /// Takes the panels off screen while a carry drives the real window (the synthetic grab only
    /// lands when nothing of ours is above it, even a click-through panel), or brings them back.
    private func setPassThrough(_ on: Bool) {
        passThrough = on
        for panel in panels.values {
            panel.ignoresMouseEvents = on
            if on { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        }
        if !on {
            NSApp.activate(ignoringOtherApps: true)
            keyPanel?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Spaces: add / remove

    /// "+" (click, ⌘N, or a window dropped on it). With a window, the new Space receives it.
    private func createSpace(on displayUUID: String, moving windowID: CGWindowID?) {
        guard !SpaceLifecycleUI.shared.creatingOn.contains(displayUUID) else { return }
        guard WindowAX.isTrusted else {
            state.say(String(localized: "Accessibility is off — enable it to add a Space."), isError: true)
            return
        }
        let count = SpacesModel.shared.spaces.filter { $0.displayUUID == displayUUID }.count
        guard count < SpaceLifecycle.maxSpacesPerDisplay else {
            state.say(String(localized: "macOS allows \(SpaceLifecycle.maxSpacesPerDisplay) Spaces per display."), isError: true)
            return
        }
        state.say(windowID == nil ? String(localized: "Adding a Space…") : String(localized: "Adding a Space for the window…"), for: 30)
        OverviewSpaceControls.create(on: displayUUID) { [weak self] created in
            guard let self, self.isVisible else { return }
            self.state.clearPreview()
            if self.keyUUID == created.displayUUID {
                self.state.selectedID = created.id
                self.state.selectedWindowID = nil
                self.state.focus = .bar
            }
            self.state.say(String(localized: "“\(Store.shared.name(for: created))” added"), for: 2.2)
            if let windowID { self.move(windowID: windowID, to: created.id) }
        }
    }

    private func requestRemove(_ space: SpaceRef) {
        if let reason = SpaceLifecycle.shared.removability(of: space) {
            state.say(reason.errorDescription ?? String(localized: "That Space can’t be removed."), isError: true)
            return
        }
        OverviewSpaceControls.requestRemove(space, confirmed: SpaceLifecycleUI.shared.confirming == space.id)
    }

    // MARK: - Thumbnails

    /// Only windows of each display's *current* Space have real pixels (a hidden Space captures
    /// black and draws as ghost tiles), so those are the only ones refreshed and kept live. The
    /// surface owns the shared live loop while it is up; nothing here stops it mid-session.
    private func refreshThumbnails() {
        var ids: [CGWindowID] = []
        for uuid in panels.keys {
            let content = MissionControlContent.live(displayUUID: uuid)
            ids += content.space(content.currentID)?.windows.map(\.id) ?? []
        }
        guard !ids.isEmpty else { return }
        Thumbnails.shared.refresh(ids, maxPixels: 900) {}
        Thumbnails.shared.startLive(ids, interval: 0.1, maxPixels: 800, owner: Self.liveOwner,
                                    while: { [weak self] in self?.isVisible == true })
        ownsLive = true
    }

    // MARK: - Reposition / snap

    /// Applies a snap (or a free move) to a window on the current Space. `WindowAX` owns every
    /// safety rule — fullscreen, fixed-size windows, the app's minimum size — and returns the frame
    /// it actually landed on. The model is refreshed right away so the tile follows. Main thread.
    /// Internal so the out-of-repo harness can drive the exact apply path.
    func reposition(_ window: WindowInfo, to frame: CGRect, label: String?) {
        guard WindowAX.isTrusted else {
            state.say(String(localized: "Accessibility is off — enable it to move windows."), isError: true)
            HotkeyLog.write("mission-control reposition wid=\(window.id) blocked: no accessibility")
            return
        }
        let requested = frame.integral
        guard let actual = WindowAX.setFrame(requested, pid: window.pid, windowID: window.id) else {
            state.say(String(localized: "\(window.app) didn’t accept the new frame."), isError: true)
            HotkeyLog.write("mission-control reposition wid=\(window.id) refused requested=\(requested)")
            return
        }
        SpacesModel.shared.refresh()
        state.say(label.map { String(localized: "Snapped to \(loc($0))") } ?? String(localized: "Moved \(window.app)"), for: 2.2)
        HotkeyLog.write("mission-control reposition wid=\(window.id) requested=\(requested) actual=\(actual) label=\(label ?? "free")")
        // AX confirms the write before the WindowServer list republishes it; refresh once more and
        // recapture at the new aspect. The live loop keeps running (it is the whole surface's).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            SpacesModel.shared.refresh()
            Thumbnails.shared.refresh([window.id], maxPixels: 900) {}
            self?.refreshThumbnails()
        }
    }

    // MARK: - Keyboard

    private func installMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if MissionControlOverlay.isSynthetic(event) { return nil }
            guard let self, self.isVisible, !self.passThrough else { return event }
            return self.handle(event) ? nil : event
        }
        // A modifier pressed while the pointer is still must switch the snap layer at once. Local
        // while one of our panels is key; global as a fallback when something else took the keys.
        flagsMonitors.forEach { NSEvent.removeMonitor($0) }
        flagsMonitors.removeAll()
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.flagsChanged(event.modifierFlags)
            return event
        }) { flagsMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.flagsChanged(event.modifierFlags)
        }) { flagsMonitors.append(global) }
    }

    private func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        let layer = MissionControlSnap.layer(flags)
        if state.layer != layer { state.layer = layer }
    }

    private enum Key {
        static let escape: UInt16 = 53, tab: UInt16 = 48, returnKey: UInt16 = 36, enter: UInt16 = 76
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        static let delete: UInt16 = 51, forwardDelete: UInt16 = 117, n: UInt16 = 45
    }

    /// True = consumed. Keys we do not own reach the app (and the system).
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Esc during a drag cancels the drag, it does not close the surface.
        if event.keyCode == Key.escape, state.windowDrag != nil {
            state.cancelDrag()
            HotkeyLog.write("mission-control drag cancelled with esc")
            return true
        }
        let lifecycle = SpaceLifecycleUI.shared
        if let confirming = lifecycle.confirming {
            switch event.keyCode {
            case Key.escape:
                OverviewSpaceControls.cancelRemove()
                return true
            case Key.returnKey, Key.enter:
                if let space = SpacesModel.shared.spaces.first(where: { $0.id == confirming }) {
                    OverviewSpaceControls.requestRemove(space, confirmed: true)
                }
                return true
            default: break
            }
        }
        // Adding/removing a Space drives the native Mission Control and dismisses it with Escape;
        // that Escape (or an impatient one) must not close us mid-operation.
        if event.keyCode == Key.escape, SpaceLifecycle.shared.isBusy { return true }

        let content = keyContent
        if flags == .command {
            switch event.keyCode {
            case Key.n:
                if let uuid = content?.displayUUID { createSpace(on: uuid, moving: nil) }
                return true
            case Key.delete, Key.forwardDelete:
                if let space = content?.selected(state.selectedID)?.ref { requestRemove(space) }
                return true
            default:
                return false
            }
        }
        guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }

        switch event.keyCode {
        case Key.escape:
            close()
            return true
        case Key.tab:
            toggleFocus(content, backwards: flags.contains(.shift))
            return true
        case Key.returnKey, Key.enter:
            activateSelection(content)
            return true
        case Key.left, Key.right:
            let delta = event.keyCode == Key.left ? -1 : 1
            if state.focus == .desk { stepWindow(content, horizontal: delta) } else { step(content, delta) }
            return true
        case Key.down:
            if state.focus == .bar { enterDesk(content) } else { stepWindow(content, vertical: 1) }
            return true
        case Key.up:
            if state.focus == .desk { stepWindow(content, vertical: -1) }
            return true
        default:
            return false
        }
    }

    private var keyContent: MissionControlContent? {
        guard let uuid = keyUUID ?? panels.keys.first else { return nil }
        return MissionControlContent.live(displayUUID: uuid)
    }

    private func step(_ content: MissionControlContent?, _ delta: Int) {
        guard let content, !content.spaces.isEmpty else { return }
        let anchor = content.selected(state.selectedID)?.id
        let index = content.spaces.firstIndex { $0.id == anchor } ?? 0
        let next = ((index + delta) % content.spaces.count + content.spaces.count) % content.spaces.count
        state.clearPreview()
        state.selectedID = content.spaces[next].id
        state.selectedWindowID = nil
        state.focus = .bar
    }

    /// Windows of the Space the desk shows, in reading order (the order Tab/←/→ walk).
    private func deskWindows(_ content: MissionControlContent?) -> [WindowInfo] {
        guard let content, let shown = content.shown(preview: state.previewID, selected: state.selectedID)
        else { return [] }
        return shown.windows.sorted {
            abs($0.frame.minY - $1.frame.minY) > 40 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX
        }
    }

    private func enterDesk(_ content: MissionControlContent?) {
        let windows = deskWindows(content)
        guard !windows.isEmpty else { return }
        // Pin what the desk shows: the preview becomes the selection, so moving the pointer off
        // the bar cannot swap the windows under the keyboard.
        if let previewed = content?.space(state.previewID) {
            state.selectedID = previewed.id
            state.clearPreview()
        }
        if state.selectedWindowID == nil || !windows.contains(where: { $0.id == state.selectedWindowID }) {
            // The front-most window first: it is the one the person was just using.
            let front = content?.shown(preview: nil, selected: state.selectedID)?.windows.first
            state.selectedWindowID = front?.id ?? windows.first?.id
        }
        state.focus = .desk
    }

    private func toggleFocus(_ content: MissionControlContent?, backwards: Bool) {
        // Two areas, so Tab and ⇧Tab both swap them.
        _ = backwards
        if state.focus == .desk { state.focus = .bar } else { enterDesk(content) }
    }

    private func stepWindow(_ content: MissionControlContent?, horizontal delta: Int) {
        let windows = deskWindows(content)
        guard !windows.isEmpty else { return }
        let index = windows.firstIndex { $0.id == state.selectedWindowID } ?? 0
        let next = ((index + delta) % windows.count + windows.count) % windows.count
        state.selectedWindowID = windows[next].id
    }

    /// ↑/↓ on the desk: the nearest window whose center lies that way; ↑ past the top returns to
    /// the bar.
    private func stepWindow(_ content: MissionControlContent?, vertical direction: Int) {
        let windows = deskWindows(content)
        guard let current = windows.first(where: { $0.id == state.selectedWindowID }) else {
            if direction < 0 { state.focus = .bar }
            return
        }
        let origin = CGPoint(x: current.frame.midX, y: current.frame.midY)
        let candidates = windows.filter { window in
            window.id != current.id && (CGFloat(direction) * (window.frame.midY - origin.y)) > 8
        }
        guard let best = candidates.min(by: { lhs, rhs in
            let l = abs(lhs.frame.midY - origin.y) + abs(lhs.frame.midX - origin.x) * 0.6
            let r = abs(rhs.frame.midY - origin.y) + abs(rhs.frame.midX - origin.x) * 0.6
            return l < r
        }) else {
            if direction < 0 { state.focus = .bar }
            return
        }
        state.selectedWindowID = best.id
    }

    private func activateSelection(_ content: MissionControlContent?) {
        if state.focus == .desk,
           let id = state.selectedWindowID,
           let window = SpacesModel.shared.windows.first(where: { $0.id == id }) {
            focus(window)
            return
        }
        guard let content else { close(); return }
        // A hover preview is what the person is looking at; ↵ goes there.
        if let shown = content.space(state.previewID) {
            open(shown.ref)
        } else if let selected = content.selected(state.selectedID) {
            open(selected.ref)
        } else {
            close()
        }
    }

    // MARK: - Lifecycle observers

    private func observeScreenChanges() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible, !self.passThrough else { return }
            // Geometry changed under the panels: close and let the person reopen on the new layout.
            self.close()
        }
    }

    /// Adding/removing a Space runs through the native Mission Control, which takes the keyboard;
    /// when it ends, take it back. The overview's feedback toasts are mirrored into the footer,
    /// since that chip only lives in the overview.
    private func observeLifecycle() {
        subscriptions.removeAll()
        let ui = SpaceLifecycleUI.shared
        ui.$creatingOn.combineLatest(ui.$removing)
            .map { $0.isEmpty && $1.isEmpty }
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard let self, self.isVisible else { return }
                    SpacesModel.shared.refresh()
                    self.refreshThumbnails()
                    self.restoreKeyFocus()
                }
            }
            .store(in: &subscriptions)
        OverviewFeedback.shared.$message
            .dropFirst()
            .compactMap { $0 }
            .sink { [weak self] message in
                guard let self, self.isVisible else { return }
                self.state.say(message.text, isError: message.isError, for: message.isError ? 4 : 2.4)
            }
            .store(in: &subscriptions)
    }

    // MARK: - Snapshot hooks

    #if DEBUG
    /// Render an open surface in a known state for screenshots: a forced preview and a forced
    /// drop target, addressed by global Space number. Debug builds only; production never reads it.
    private func applySnapshotHooks() {
        let env = ProcessInfo.processInfo.environment
        let spaces = SpacesModel.shared.spaces
        if let raw = env["ALTSPACE_MC_PREVIEW"], let number = Int(raw),
           let space = spaces.first(where: { $0.number == number }) {
            state.previewID = space.id
        }
        if let raw = env["ALTSPACE_MC_DROP"], let number = Int(raw),
           let space = spaces.first(where: { $0.number == number }) {
            state.dropTarget = .space(space.id)
        }
    }
    #endif
}

/// Observes the live model and hands the view plain values. Only this wrapper touches the shared
/// model and store; `MissionControlView` renders whatever content it is given.
struct MissionControlLiveRoot: View {
    let displayUUID: String
    /// Not observed here: the view below observes it. Observing it here would rebuild the content
    /// (window filtering, screen lookups) on every pointer move of a drag.
    let state: MissionControlState
    let actions: MissionControlActions

    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @ObservedObject private var lifecycle = SpaceLifecycleUI.shared

    var body: some View {
        MissionControlView(content: .live(displayUUID: displayUUID), state: state, actions: actions)
    }
}
