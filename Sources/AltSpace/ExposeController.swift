// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import Observation
import QuartzCore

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
    var id: CGWindowID { window.id }
}

struct ExposeHeaderModel: Identifiable, Equatable {
    let id: String
    let title: String
    let isCurrent: Bool
    let count: Int
    let rect: CGRect
}

struct ExposeChipModel: Identifiable, Equatable {
    let space: SpaceRef
    let title: String
    let isCurrent: Bool
    let count: Int
    let rect: CGRect
    /// Number + count only (too many Spaces for names on this screen); the name is in the tooltip.
    let compact: Bool
    var id: CGSSpaceID { space.id }
}

struct ExposeEmptyModel: Equatable {
    let pid: pid_t?
    let title: String
    let detail: String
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
    var empty: ExposeEmptyModel?
    /// Title block, key-hint bar and spread area (`ExposeLayout.chrome`).
    var titleRect: CGRect = .zero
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
    var dropTarget: CGSSpaceID?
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
        state.leaving = [:]
        state.moving = []
        state.errors = [:]
        drag.id = nil
        drag.sourceUUID = nil
    }

    private func switchMode(_ mode: ExposeMode) {
        SpacesModel.shared.refresh()
        let phase = state.phase
        withAnimation(enterAnimation) {
            resetState(for: mode)
            state.phase = phase == .entering ? .entering : .shown
            rebuild(animated: false)
        }
        prefetchThumbnails()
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
            windows = ExposeSnapshot.collect(mode: state.mode, pid: pid)
        }
        if animated {
            withAnimation(enterAnimation) { relayout() }
        } else {
            relayout()
        }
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

        var result: [String: ExposeDisplayModel] = [:]
        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID else { continue }
            let size = screen.frame.size
            let style = AppearanceStore.shared.surface(.expose, screen: AppearanceScreen(screen))
            // Quartz is top-left of the PRIMARY screen, y down.
            let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
            var display = ExposeDisplayModel(uuid: uuid, name: Design.cleanDisplayName(screen.localizedName),
                                             size: size, quartzOrigin: origin)
            let mine = visible.filter { $0.displayUUID == uuid }
            let main = mine.filter { $0.shelf == nil }
            let shelved = mine.filter { $0.shelf != nil }

            let displaySpaces = model.spaces.filter { $0.displayUUID == uuid }
            let currentID = model.displays.first { $0.uuid == uuid }?.currentSpaceID
            // Title, Space chips, hints, shelf and spread area; below the camera housing on a notch.
            let chrome = ExposeLayout.chrome(size: size, safeTop: style.screen.safeArea.top,
                                             spaces: displaySpaces.count, typeScale: style.type.scale,
                                             hasShelf: !shelved.isEmpty)
            display.titleRect = chrome.title
            display.hintsRect = chrome.hints
            display.area = chrome.area
            display.chips = chips(for: displaySpaces, current: currentID, chrome: chrome)
            if let rect = chrome.shelf {
                display.shelfRect = rect
                display.shelf = shelfTiles(shelved, in: rect)
            }

            let area = chrome.area
            let (tiles, headers) = layoutMain(main, in: area, origin: origin, spaces: displaySpaces, current: currentID,
                                              style: style)
            display.tiles = tiles
            display.headers = headers
            result[uuid] = display
        }

        // Friendly empty state on the display under the pointer.
        let total = result.values.reduce(0) { $0 + $1.tiles.count + $1.shelf.count }
        if total == 0, let uuid = mouseUUID ?? result.keys.first, var display = result[uuid] {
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
        let pointer = Self.quartzMouse()
        let underPointer: CGWindowID? = {
            if state.phase == .entering {
                return visible.first { $0.isOnScreen && $0.info.frame.contains(pointer) }?.id
            }
            for display in result.values {
                let local = CGPoint(x: pointer.x - display.quartzOrigin.x, y: pointer.y - display.quartzOrigin.y)
                if let tile = (display.tiles + display.shelf).first(where: { $0.slot.contains(local) }) { return tile.id }
            }
            return nil
        }()
        let preferred = underPointer.flatMap { id in visible.first { $0.id == id } }
            ?? visible.first { $0.isOnScreen && $0.displayUUID == mouseUUID }
            ?? visible.first { $0.isOnScreen } ?? visible.first { $0.shelf == nil } ?? visible.first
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
            return ExposeEmptyModel(pid: state.appPID, title: "No windows match “\(state.query)”",
                                    detail: "Delete to edit the search · Esc to clear")
        }
        switch state.mode {
        case .application:
            return ExposeEmptyModel(pid: state.appPID, title: "\(state.appName) has no open windows",
                                    detail: "Press Tab to show the next app")
        case .currentSpace:
            return ExposeEmptyModel(pid: nil, title: "This Desktop is empty", detail: "Esc to go back")
        case .allWindows:
            return ExposeEmptyModel(pid: nil, title: "No windows open", detail: "Esc to go back")
        }
    }

    private func chips(for spaces: [SpaceRef], current: CGSSpaceID?, chrome: ExposeLayout.Chrome) -> [ExposeChipModel] {
        let all = SpacesModel.shared
        return zip(spaces, chrome.chips).map { space, rect in
            ExposeChipModel(space: space, title: Store.shared.name(for: space),
                            isCurrent: space.id == current,
                            count: all.windows(on: space).count, rect: rect,
                            compact: chrome.chipStyle == .compact)
        }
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
                            spaces: [SpaceRef], current: CGSSpaceID?,
                            style: SurfaceStyle) -> ([ExposeTileModel], [ExposeHeaderModel]) {
        guard !list.isEmpty else { return ([], []) }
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
            return (list.compactMap { w in slots[w.id].map { tile(w, $0) } }, [])
        }

        // Bands per Space, in Mission Control order; App Exposé puts the current Space first.
        var order = spaces.map(\.id)
        if case .application = state.mode, let current, let i = order.firstIndex(of: current) {
            order.remove(at: i)
            order.insert(current, at: 0)
        }
        var groups: [(id: CGSSpaceID, windows: [ExposeWindow])] = order.compactMap { id in
            let members = list.filter { $0.space?.id == id }
            return members.isEmpty ? nil : (id, members)
        }
        let orphans = list.filter { w in !groups.contains { $0.id == (w.space?.id ?? 0) } }
        if !orphans.isEmpty { groups.append((0, orphans)) }

        let headerHeight: CGFloat = 30
        let bandGap: CGFloat = 22
        let free = area.height - CGFloat(groups.count) * headerHeight - CGFloat(groups.count - 1) * bandGap
        let weights = groups.map { pow(CGFloat($0.windows.count), 0.7) }
        let weightSum = weights.reduce(0, +)
        var y = area.minY
        var tiles: [ExposeTileModel] = []
        var headers: [ExposeHeaderModel] = []
        for (index, group) in groups.enumerated() {
            let bandHeight = max(60, free * weights[index] / weightSum)
            let space = spaces.first { $0.id == group.id }
            let title = space.map { Store.shared.name(for: $0) } ?? "Other"
            headers.append(ExposeHeaderModel(id: "\(group.id)", title: title, isCurrent: group.id == current,
                                             count: group.windows.count,
                                             rect: CGRect(x: area.minX, y: y, width: area.width, height: headerHeight)))
            let band = CGRect(x: area.minX, y: y + headerHeight, width: area.width, height: bandHeight)
            let slots = spread(group.windows, in: band, gutter: 28)
            tiles += group.windows.compactMap { w in slots[w.id].map { tile(w, $0) } }
            y += headerHeight + bandHeight + bandGap
        }
        return (tiles, headers)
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

    /// Clicking a Space chip: go there.
    func switchToSpace(_ space: SpaceRef) {
        close(animated: false)
        SpacesModel.shared.switchTo(space)
    }

    func backgroundClicked() {
        if state.preview != nil { state.preview = nil; return }
        close(animated: true)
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
            guard ok else { self.showError("Couldn’t close “\(window.displayTitle)”", on: window.displayUUID); return }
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
            guard ok else { self.showError("Couldn’t minimize “\(window.displayTitle)”", on: window.displayUUID); return }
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

    // MARK: - Drag to a Space chip

    /// The Space chip under a point given in the source panel's coordinates, on any display: a
    /// drag keeps reporting to the panel it started on even when the pointer is over another one.
    private func chipHit(at location: CGPoint, from uuid: String) -> (chip: ExposeChipModel, uuid: String)? {
        guard let source = state.displays[uuid] else { return nil }
        let global = CGPoint(x: location.x + source.quartzOrigin.x, y: location.y + source.quartzOrigin.y)
        for (key, display) in state.displays {
            let local = CGPoint(x: global.x - display.quartzOrigin.x, y: global.y - display.quartzOrigin.y)
            guard CGRect(origin: .zero, size: display.size).contains(local) else { continue }
            if let chip = display.chips.first(where: { $0.rect.insetBy(dx: -6, dy: -10).contains(local) }) {
                return (chip, key)
            }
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
        let target = chipHit(at: location, from: uuid)?.chip.id
        if state.dropTarget != target {
            withAnimation(spring(0.2)) { state.dropTarget = target }
        }
    }

    func dragEnded(_ id: CGWindowID, uuid: String, location: CGPoint) {
        state.dropTarget = nil
        guard let (chip, chipUUID) = chipHit(at: location, from: uuid),
              let source = state.displays[uuid], let target = state.displays[chipUUID],
              let (tile, _) = tile(id), !tile.isShelf,
              let window = windows.first(where: { $0.id == id })
        else {
            withAnimation(spring(0.3)) { drag.id = nil; drag.sourceUUID = nil }
            return
        }
        if window.space?.id == chip.id {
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
        // The chip in the source panel's coordinates: on another display the tile flies off this
        // screen's edge towards it.
        let dx = target.quartzOrigin.x - source.quartzOrigin.x, dy = target.quartzOrigin.y - source.quartzOrigin.y
        let landing = CGRect(x: chip.rect.midX + dx - 28, y: chip.rect.midY + dy - 16, width: 56, height: 32)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(self.spring(0.32)) {
                self.state.leaving[id] = landing
                self.state.moving.insert(id)
            }
        }
        let gen = generation
        HotkeyLog.write("expose move wid=\(id) → space=\(chip.space.number)")
        runMove(window.info, to: chip.space) { [weak self] error in
            guard let self, self.generation == gen else { return }
            if let error {
                HotkeyLog.write("expose move failed wid=\(id): \(error)")
                withAnimation(self.spring(0.34)) {
                    self.state.leaving[id] = nil
                    self.state.moving.remove(id)
                }
                self.showError(error, on: chipUUID)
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

    /// The one place that calls WindowMover. The plan is read off the main thread; strategies
    /// that drive the real cursor (titlebar drag) need the overlays to step aside (invisible,
    /// click-through) while they run. `completion` gets nil on success or a readable reason.
    private func runMove(_ window: WindowInfo, to space: SpaceRef, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let planned = WindowMover.plan(window, to: space)
            DispatchQueue.main.async {
                guard let self else { return }
                if case .failure(let error) = planned {
                    completion(error.localizedDescription)
                    return
                }
                let silent: Bool = { if case .success(let plan) = planned { return plan.isSilent } else { return true } }()
                if !silent { self.setPassThrough(true) }
                WindowMover.move(window, to: space) { [weak self] result in
                    if !silent { self?.setPassThrough(false) }
                    switch result {
                    case .success: completion(nil)
                    case .failure(let error): completion(error.localizedDescription)
                    }
                }
            }
        }
    }

    private var passThrough = false

    private func setPassThrough(_ on: Bool) {
        passThrough = on
        for panel in panels.values {
            panel.ignoresMouseEvents = on
            panel.alphaValue = on ? 0 : 1
        }
        if !on { (panels[screenUnderMouse()?.displayUUID ?? ""] ?? panels.values.first)?.makeKey() }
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
        if flags.contains(.command) {
            switch event.keyCode {
            // ⌘W / ⌘M act on the selected window only once the person chose it (arrows, Tab,
            // pointer); on the suggestion Exposé opens with they beep instead.
            case 13: closeSelectedWindow()            // ⌘W
            case 46: minimizeSelectedWindow()         // ⌘M
            case 12: close(animated: true)            // ⌘Q closes Exposé, never quits apps
            default: break
            }
            return
        }
        switch event.keyCode {
        case 53: // esc
            if state.preview != nil { togglePreview() } else if !state.query.isEmpty { setQuery("") } else { close(animated: true) }
        case 36, 76: // return
            if let id = state.selectedID { commit(id) }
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
            HotkeyLog.write("expose state visible=\(isVisible) panels=\(panels.count) mode=\(state.mode) selected=\(state.selectedID ?? 0) \(tiles.joined(separator: " | "))")
            // Global Quartz centres, so a script can drive real mouse drags.
            for display in state.displays.values {
                let o = display.quartzOrigin
                for t in display.tiles + display.shelf {
                    HotkeyLog.write("expose tile wid=\(t.id) app=\(t.window.app) shelf=\(t.isShelf) at=\(Int(t.slot.midX + o.x)),\(Int(t.slot.midY + o.y)) size=\(Int(t.slot.width))x\(Int(t.slot.height))")
                }
                for c in display.chips {
                    HotkeyLog.write("expose chip n=\(c.space.number) id=\(c.id) at=\(Int(c.rect.midX + o.x)),\(Int(c.rect.midY + o.y))")
                }
            }
        default: toggle(mode)
        }
    }
}
