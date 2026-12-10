// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import CoreGraphics
import UniformTypeIdentifiers

// MARK: - State

/// What the open surface is doing, shared by the panels of every display. One object, because a
/// hover on one screen must not leave a stale preview on another and the keyboard drives only the
/// display that owns the current Space.
final class MissionControlState: ObservableObject {
    /// Space chosen in the bar (click or ←/→). `↵` opens it.
    @Published var selectedID: CGSSpaceID?
    /// Space under the pointer: shown as the main area's content without switching anything.
    @Published var previewID: CGSSpaceID?
    /// Space a window is being dragged over; the tile lights up.
    @Published var dropTargetID: CGSSpaceID?
    @Published var selectedWindowID: CGWindowID?
    /// Inline status ("Moving…", a move error). Clears itself.
    @Published private(set) var message: String?

    private var dismiss: DispatchWorkItem?

    func reset(selected: CGSSpaceID?) {
        dismiss?.cancel()
        dismiss = nil
        selectedID = selected
        previewID = nil
        dropTargetID = nil
        selectedWindowID = nil
        message = nil
    }

    func say(_ text: String, for seconds: TimeInterval = 3.2) {
        dismiss?.cancel()
        message = text
        let work = DispatchWorkItem { [weak self] in self?.message = nil }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

/// Closures the views call instead of reaching for the controller, so the hosting view never
/// holds the singleton (no retain cycle while a panel is on screen).
struct MissionControlActions {
    var close: () -> Void
    var open: (SpaceRef) -> Void
    var move: (WindowInfo, SpaceRef) -> Void
    var focus: (WindowInfo) -> Void
}

// MARK: - Surface

/// Mission-Control-shaped overview with a different idea: the Spaces bar and the windows of the
/// Space you are looking at are on screen at the same time, and a window can be dragged straight
/// onto another Space.
///
/// Public API (main thread):
///   `MissionControlSurface.shared.toggle()` — shortcut / menu entry
///   `MissionControlSurface.shared.show()`   — idempotent, safe from a detector loop
///   `MissionControlSurface.shared.close()`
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
    private var monitor: Any?
    private var refreshTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    /// A move that needs the real window (titlebar drag) hides our panels for its duration.
    private var passThrough = false

    /// Our own bookkeeping: `NSWindow.isVisible` is unreliable at the screen-saver level.
    var isVisible: Bool { !panels.isEmpty }

    private init() {}

    // MARK: - Show / close

    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        guard panels.isEmpty else { return }
        // One surface at a time. The overview, Exposé and the switcher all own key monitors and a
        // Space transition; stacking this on top of any of them fights over Esc.
        if Panels.shared.isVisible { Panels.shared.closeAll(animated: false) }
        if ExposeController.shared.isVisible { ExposeController.shared.close(animated: false) }
        if SwitcherController.shared.isActive { SwitcherController.shared.cancel() }

        let model = SpacesModel.shared
        model.refresh()
        model.filter = ""
        state.reset(selected: model.currentSpace?.id)
        #if DEBUG
        applySnapshotHooks()
        #endif

        let currentUUID = model.currentSpace?.displayUUID
        var keyPanel: MCPanel?

        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID,
                  model.displays.contains(where: { $0.uuid == uuid }) else { continue }
            let panel = makePanel()
            panels[uuid] = panel
            panel.setFrame(screen.frame, display: false)
            // Theme the surface to this screen; the store is observable, so a settings change
            // re-renders an open surface. The frost lives on the window, not inside the view.
            let root = MissionControlView(displayUUID: uuid, state: state, actions: actions)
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
            if uuid == currentUUID { keyPanel = panel }
        }

        guard !panels.isEmpty else { state.say("No Spaces found."); return }

        NSApp.activate(ignoringOtherApps: true)
        (keyPanel ?? panels.values.first)?.makeKeyAndOrderFront(nil)
        keyUUID = currentUUID ?? panels.keys.first

        installKeyMonitor()
        observeScreenChanges()
        model.prefetchThumbnails()
        // The topology can change while the surface is up (a window closed, a Space added).
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.isVisible, !self.passThrough else { return }
            let model = SpacesModel.shared
            model.refresh()
            model.prefetchThumbnails()
        }
        HotkeyLog.write("mission-control: open displays=\(panels.count) spaces=\(model.spaces.count) windows=\(model.windows.count)")
    }

    func close() {
        guard isVisible else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for panel in panels.values {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        let count = panels.count
        panels.removeAll()
        keyUUID = nil
        passThrough = false
        state.reset(selected: nil)
        // If we opened over the native Mission Control, leaving it behind would look like the
        // surface vanished into a frozen screen.
        MissionControlOverlay.shared.dismissNativeIfVisible()
        HotkeyLog.write("mission-control: closed panels=\(count)")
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
            move: { [weak self] window, space in self?.move(window, to: space) },
            focus: { [weak self] window in self?.focus(window) }
        )
    }

    // MARK: - Actions

    /// Leaves the surface and goes to the Space. The switch is what `↵` and a double-click do.
    private func open(_ space: SpaceRef) {
        close()
        SpacesModel.shared.switchTo(space)
    }

    /// Double-click: close first, then let the overview's focus path raise the window (it closes
    /// our sibling panels itself; ours must already be gone so the transition captures clean).
    private func focus(_ window: WindowInfo) {
        close()
        DispatchQueue.main.async { SpacesModel.shared.focus(window) }
    }

    /// Drop handler: the single call into `WindowMover`. A strategy that drives the pointer or
    /// flips a real Space needs the desktop clear, so the panels step aside for its duration.
    func move(_ window: WindowInfo, to space: SpaceRef) {
        guard !space.isFullscreen else {
            state.say("Full-screen Spaces can't take windows.")
            return
        }
        guard !window.spaceIDs.contains(space.id) else {
            state.say("\(window.app) is already on “\(Store.shared.name(for: space))”.")
            return
        }
        let name = Store.shared.name(for: space)
        state.say("Moving \(window.app) to “\(name)”…", for: 30)

        // Planning reads the WindowServer topology; keep it off the main thread. The move itself
        // is asynchronous too, so the surface keeps drawing while it runs.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = WindowMover.plan(window, to: space)
            DispatchQueue.main.async {
                guard let self else { return }
                let clearScreen: Bool
                switch plan {
                case .success(let planned): clearScreen = !planned.isSilent
                case .failure(let error):
                    self.state.say(error.localizedDescription)
                    HotkeyLog.write("mission-control move plan failed wid=\(window.id): \(error)")
                    return
                }
                if clearScreen { self.setPassThrough(true) }
                WindowMover.move(window, to: space) { [weak self] result in
                    guard let self else { return }
                    if clearScreen { self.setPassThrough(false) }
                    let model = SpacesModel.shared
                    model.refresh()
                    model.prefetchThumbnails()
                    switch result {
                    case .success:
                        self.state.say("Moved \(window.app) to “\(name)”")
                        HotkeyLog.write("mission-control move wid=\(window.id) → space=\(space.number) ok")
                    case .failure(let error):
                        self.state.say(error.localizedDescription)
                        HotkeyLog.write("mission-control move wid=\(window.id) → space=\(space.number) failed: \(error)")
                    }
                }
            }
        }
    }

    private func setPassThrough(_ on: Bool) {
        passThrough = on
        for panel in panels.values {
            panel.ignoresMouseEvents = on
            panel.alphaValue = on ? 0 : 1
        }
        if !on {
            (keyUUID.flatMap { panels[$0] } ?? panels.values.first)?.makeKey()
        }
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, !self.passThrough else { return event }
            return self.handle(event) ? nil : event
        }
    }

    /// True = consumed. Only the keys on the footer are ours; everything else reaches the app.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // esc
            close()
            return true
        case 36, 76: // return / enter
            openSelected()
            return true
        case 123: // ←
            step(-1)
            return true
        case 124: // →
            step(1)
            return true
        default:
            return false
        }
    }

    private func displaySpaces(for uuid: String?) -> [SpaceRef] {
        guard let uuid else { return SpacesModel.shared.spaces }
        return SpacesModel.shared.spaces.filter { $0.displayUUID == uuid }
    }

    private func step(_ delta: Int) {
        let model = SpacesModel.shared
        let spaces = displaySpaces(for: keyUUID ?? model.currentSpace?.displayUUID)
        guard !spaces.isEmpty else { return }
        let anchor = state.selectedID ?? model.currentSpace?.id
        let index = spaces.firstIndex { $0.id == anchor } ?? 0
        let next = ((index + delta) % spaces.count + spaces.count) % spaces.count
        state.previewID = nil
        state.selectedID = spaces[next].id
        state.selectedWindowID = nil
    }

    private func openSelected() {
        let model = SpacesModel.shared
        let spaces = displaySpaces(for: keyUUID ?? model.currentSpace?.displayUUID)
        guard let id = state.selectedID ?? model.currentSpace?.id,
              let space = spaces.first(where: { $0.id == id }) ?? model.spaces.first(where: { $0.id == id })
        else { close(); return }
        open(space)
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
            state.dropTargetID = space.id
        }
    }
    #endif
}

// MARK: - Root view

struct MissionControlView: View {
    let displayUUID: String
    @ObservedObject var state: MissionControlState
    let actions: MissionControlActions

    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @SurfaceTokens(.overview) private var style

    var body: some View {
        GeometryReader { geo in
            let tileWidth = spaceTileWidth(for: geo.size.width)
            VStack(spacing: 0) {
                header
                ThemedHairline(style: style)
                spaceBar(tileWidth: tileWidth)
                mainArea
                footer
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Data

    private var localSpaces: [SpaceRef] {
        model.spaces.filter { $0.displayUUID == displayUUID }
    }

    private var currentID: CGSSpaceID? {
        model.displays.first { $0.uuid == displayUUID }?.currentSpaceID
    }

    private func localSpace(id: CGSSpaceID?) -> SpaceRef? {
        guard let id else { return nil }
        return localSpaces.first { $0.id == id }
    }

    /// The Space the main area draws: hover preview first, then the bar selection, then the one
    /// that is really current on this display.
    private var shownSpace: SpaceRef? {
        localSpace(id: state.previewID)
            ?? localSpace(id: state.selectedID)
            ?? localSpaces.first { $0.id == currentID }
            ?? localSpaces.first
    }

    private var isPreviewing: Bool { localSpace(id: state.previewID) != nil }

    /// Windows of a Space that can be drawn here: real clients, on this display, without the
    /// exact duplicates tabbed apps keep stacked under the top window.
    private func drawableWindows(on space: SpaceRef?) -> [WindowInfo] {
        guard let space else { return [] }
        let bounds = model.canvas(for: space)
        var seen = Set<String>()
        return model.windows(on: space).filter { window in
            if let bounds, !window.frame.intersects(bounds.insetBy(dx: -2, dy: -2)) { return false }
            if Thumbnails.shared.entry(for: window.id)?.isTransparent == true { return false }
            return seen.insert("\(window.pid)|\(window.frame.integral)").inserted
        }
    }

    /// The window frames are Quartz (top-left of the main display); the panel is AppKit
    /// (bottom-left). Normalise against the screen's *visible* frame, so the Dock and menu bar are
    /// not part of the canvas and windows keep their real relative position and size.
    private var visibleReference: CGRect {
        guard let screen = NSScreen.screens.first(where: { $0.displayUUID == displayUUID }) else {
            return CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? screen.frame.height
        let visible = screen.visibleFrame
        return CGRect(x: visible.minX, y: primaryHeight - visible.maxY,
                      width: max(visible.width, 1), height: max(visible.height, 1))
    }

    private func spaceTileWidth(for total: CGFloat) -> CGFloat {
        let count = max(1, localSpaces.count)
        let gap = style.spacing(12)
        let available = max(320, total - style.inset * 2 - style.spacing(24))
        let fit = (available - gap * CGFloat(count - 1)) / CGFloat(count)
        return min(style.thumbnail(186), max(96, fit))
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Spaces")
                .font(style.type.display)
                .foregroundStyle(style.primaryText)
            Text("drag a window onto a Space")
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
                .lineLimit(1)
            Spacer(minLength: 12)
            displayChip
        }
        .legible(style)
        .padding(.horizontal, style.inset)
        .padding(.top, style.screen.safeArea.top)
        .frame(height: max(64, style.type.size(22) + 38 + style.screen.safeArea.top))
    }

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

    private var displayLabel: String {
        guard let display = model.displays.first(where: { $0.uuid == displayUUID }),
              let index = model.displays.firstIndex(of: display) else { return "Display" }
        return "Display \(index + 1) · \(Design.cleanDisplayName(display.name))"
    }

    // MARK: - Spaces bar (the drop targets)

    private func spaceBar(tileWidth: CGFloat) -> some View {
        let tileHeight = (tileWidth / Design.cardAspect).rounded()
        return GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: style.spacing(12)) {
                    ForEach(localSpaces) { space in
                        MissionControlSpaceTile(
                            space: space,
                            width: tileWidth,
                            name: store.name(for: space),
                            color: store.color(for: space),
                            isCurrent: space.id == currentID,
                            isShown: shownSpace?.id == space.id,
                            isLive: space.id == currentID,
                            forcedTarget: state.dropTargetID == space.id,
                            windows: model.cardWindows(for: space, limit: 5),
                            canvas: model.canvas(for: space),
                            onHover: { inside in
                                if inside {
                                    state.previewID = space.id
                                } else if state.previewID == space.id {
                                    state.previewID = nil
                                }
                            },
                            onSelect: {
                                state.previewID = nil
                                state.selectedID = space.id
                                state.selectedWindowID = nil
                            },
                            onOpen: { actions.open(space) },
                            onDropWindow: { id in
                                guard let window = SpacesModel.shared.windows.first(where: { $0.id == id }) else {
                                    state.say("That window is gone.")
                                    return
                                }
                                actions.move(window, space)
                            }
                        )
                    }
                }
                .frame(minWidth: geo.size.width, alignment: .center)
                .padding(.horizontal, style.inset)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(height: 14 + tileHeight + MissionControlSpaceTile.labelHeight + 12 + 8)
    }

    // MARK: - Main area (real positions)

    private var mainArea: some View {
        GeometryReader { geo in
            let area = CGRect(x: style.inset, y: style.spacing(10),
                              width: max(1, geo.size.width - style.inset * 2),
                              height: max(1, geo.size.height - style.spacing(20)))
            let windows = drawableWindows(on: shownSpace)
            let reference = visibleReference
            let scale = min(area.width / reference.width, area.height / reference.height)
            let deskWidth = reference.width * scale
            let deskHeight = reference.height * scale
            let originX = area.midX - deskWidth / 2
            let originY = area.midY - deskHeight / 2

            ZStack(alignment: .topLeading) {
                // Clicking the empty desktop closes, like Mission Control itself.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { actions.close() }

                RoundedRectangle(cornerRadius: style.radius(18), style: .continuous)
                    .fill(Color.black.opacity(style.isDark ? 0.18 : 0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: style.radius(18), style: .continuous)
                            .strokeBorder(style.hairline, lineWidth: max(0.5, style.borderWidth))
                    )
                    .frame(width: deskWidth, height: deskHeight)
                    .offset(x: originX, y: originY)
                    .allowsHitTesting(false)

                windowLayer(windows, area: area, reference: reference, scale: scale,
                            originX: originX, originY: originY)

                if windows.isEmpty {
                    emptySpace
                        .frame(width: deskWidth, height: deskHeight)
                        .offset(x: originX, y: originY)
                        .allowsHitTesting(false)
                }

                spaceBadge(windows: windows)
                    .offset(x: originX + style.spacing(12), y: originY + style.spacing(10))
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    private func windowLayer(_ windows: [WindowInfo], area: CGRect, reference: CGRect,
                             scale: CGFloat, originX: CGFloat, originY: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Front-most first from the WindowServer; paint back-to-front so the real stacking
            // (z-order) shows through overlapping windows instead of a grid.
            ForEach(windows.reversed()) { window in
                let width = max(30, window.frame.width * scale)
                let height = max(22, window.frame.height * scale)
                MissionControlWindowTile(
                    window: window,
                    isSelected: state.selectedWindowID == window.id,
                    isLive: shownSpace?.id == currentID,
                    onSelect: { state.selectedWindowID = window.id },
                    onFocus: { actions.focus(window) },
                    onDragStart: { HotkeyLog.write("mission-control drag start wid=\(window.id) app=\(window.app)") }
                )
                .frame(width: width, height: height)
                .offset(x: originX + (window.frame.minX - reference.minX) * scale,
                        y: originY + (window.frame.minY - reference.minY) * scale)
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: style.radius(16), style: .continuous))
        .offset(x: area.minX, y: area.minY)
    }

    private var emptySpace: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: style.type.size(26), weight: .light))
                .foregroundStyle(style.tertiaryText)
            Text(isPreviewing ? "Nothing on “\(shownSpace.map { store.name(for: $0) } ?? "")”"
                              : "No windows on this Space")
                .font(style.type.emphasis)
                .foregroundStyle(style.secondaryText)
            Text("Drag a window from another Space onto this one.")
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .legible(style)
    }

    private func spaceBadge(windows: [WindowInfo]) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(shownSpace.map { store.color(for: $0) } ?? Store.palette[0])
                .frame(width: 7, height: 7)
            Text(shownSpace.map { store.name(for: $0) } ?? "—")
                .font(style.type.label)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            Text("· \(windows.count) \(windows.count == 1 ? "window" : "windows")")
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
            if isPreviewing {
                Text("preview")
                    .font(style.type.micro)
                    .foregroundStyle(style.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(style.controlFill))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(style.controlFill.opacity(0.8)))
        .overlay(Capsule().strokeBorder(style.hairline, lineWidth: 1))
        .legible(style)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            ThemedHairline(style: style)
            HStack(spacing: 14) {
                if let message = state.message {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.right.square")
                            .font(.system(size: style.type.size(11), weight: .semibold))
                        Text(message)
                            .font(style.type.caption)
                            .lineLimit(1)
                    }
                    .foregroundStyle(style.primaryText)
                } else {
                    Text(summary)
                        .font(style.type.caption)
                        .foregroundStyle(style.tertiaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 16)

                hint(keys: "←/→", text: "Space")
                hint(keys: "↵", text: "abrir")
                hint(keys: "esc", text: "fechar")
            }
            .legible(style)
            .padding(.horizontal, style.inset)
            .frame(height: max(42, style.type.size(10) + 30))
            .padding(.bottom, style.screen.safeArea.bottom)
        }
        .labelPlate(style, in: Rectangle())
    }

    private var summary: String {
        let spaces = localSpaces.count
        let windows = drawableWindows(on: shownSpace).count
        let spaceText = spaces == 1 ? "1 Space" : "\(spaces) Spaces"
        let windowText = windows == 1 ? "1 window" : "\(windows) windows"
        if isPreviewing {
            return "Previewing “\(shownSpace.map { store.name(for: $0) } ?? "")” · \(windowText) — ↵ opens it"
        }
        return "\(spaceText) · \(windowText) on this display"
    }

    private func hint(keys: String, text: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: keys)
            Text(text)
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
    }
}

// MARK: - Space tile (bar)

/// One Space in the bar: a 16:10 miniature of what lives there, its name underneath, the current
/// one marked, and the drop target lit. Hover shows that Space's windows in the main area.
struct MissionControlSpaceTile: View {
    static let labelHeight: CGFloat = 22

    let space: SpaceRef
    let width: CGFloat
    let name: String
    let color: Color
    let isCurrent: Bool
    let isShown: Bool
    /// Set from the outside for snapshots; real drags come through `targeted`.
    let forcedTarget: Bool
    let windows: [WindowInfo]
    let canvas: CGRect?
    let onHover: (Bool) -> Void
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onDropWindow: (CGWindowID) -> Void

    @State private var targeted = false
    @SurfaceTokens(.overview) private var style

    private var isTarget: Bool { targeted || forcedTarget }

    var body: some View {
        let height = (width / Design.cardAspect).rounded()
        let shape = RoundedRectangle(cornerRadius: max(6, style.radius(10)), style: .continuous)
        VStack(spacing: 6) {
            ZStack {
                shape.fill(Color.black.opacity(0.30))
                OverviewWindowMosaic(
                    windows: windows,
                    reference: canvas ?? CGRect(x: 0, y: 0, width: 1600, height: 1000),
                    inset: 4,
                    cornerRadius: 3,
                    minimumSize: CGSize(width: 3, height: 2),
                    maxIconSize: 11,
                    interactive: false
                )
                if windows.isEmpty {
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: max(10, height * 0.18), weight: .light))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(isTarget ? color : (isShown ? color.opacity(0.9) : Color.white.opacity(0.14)),
                                   lineWidth: isTarget ? 2.5 : (isShown ? 1.6 : 0.8))
            )
            .overlay(alignment: .topLeading) {
                Text("\(space.number)")
                    .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 4)
                    .frame(minWidth: 13, minHeight: 13)
                    .background(Circle().fill(Color.black.opacity(0.5)))
                    .padding(5)
                    .opacity(isShown ? 1 : 0.7)
            }
            .shadow(color: .black.opacity(isTarget ? 0.55 : 0.3), radius: isTarget ? 10 : 4, y: isTarget ? 3 : 1)
            .scaleEffect(isTarget ? 1.045 : (isShown ? 1.01 : 1))
            .animation(style.motion.ease(0.16), value: isTarget)
            .animation(style.motion.ease(0.16), value: isShown)

            HStack(spacing: 5) {
                if isCurrent {
                    Circle().fill(color).frame(width: 5, height: 5)
                }
                Text(name)
                    .font(style.type.label)
                    .foregroundStyle(isShown ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(height: Self.labelHeight)
            .padding(.horizontal, 4)
            .legible(style)
        }
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(count: 2, perform: onOpen)
        .onTapGesture(perform: onSelect)
        .onDrop(of: [OverviewDragPayload.contentType], isTargeted: $targeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                guard let data, let string = OverviewDragPayload.string(from: data),
                      let id = OverviewDragPayload.windowID(from: string) else { return }
                DispatchQueue.main.async { onDropWindow(id) }
            }
            return true
        }
        .help(isCurrent ? "Current Space" : "Drag a window here to move it to “\(name)”")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name)\(isCurrent ? ", current Space" : "")")
    }
}

// MARK: - Window tile (main area)

/// A window drawn at its real position and proportion. The thumbnail comes from
/// `Thumbnails.shared.box(for:)` (via `OverviewWindowTile`), so a capture landing re-renders only
/// this tile.
struct MissionControlWindowTile: View {
    let window: WindowInfo
    let isSelected: Bool
    let onSelect: () -> Void
    let onFocus: () -> Void
    let onDragStart: () -> Void

    var body: some View {
        OverviewWindowTile(window: window, cornerRadius: 4, maxIconSize: 14)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
            }
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onFocus)
            .onTapGesture(perform: onSelect)
            .onDrag {
                onDragStart()
                return OverviewDragPayload.provider(for: OverviewDragPayload.string(for: window))
            }
            .help(window.title.isEmpty ? window.app : "\(window.app) — \(window.title)")
    }
}
