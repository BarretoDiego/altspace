// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import Combine
import QuartzCore

/// Panel that never takes keyboard focus: the switcher reads keys through its own event tap,
/// so the app you are switching from keeps focus until you commit, and Esc leaves it untouched.
final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// AltTab-grade app and window switching.
///
/// State machine (hold sessions, see `SwitcherHold`):
///   idle --begin(key press flags)--> armed (list built, panel built but not on screen, selection on
///                                    the previous window/app, windowless apps skipped)
///   armed --showDelay, still held--> visible
///   armed|visible --advance/arrows/hover--> same state, selection moves (by id, never by index)
///   armed|visible --hold modifier up--> commit (a release while armed switches with no panel flash)
///   armed|visible --Esc/click outside--> idle, nothing changes
///   typing a letter --> searching: releasing the modifier no longer commits; Return does
///
/// Toggle sessions (menu, deep links) skip the hold part: visible at once, Return commits.
///
/// Threading: the event tap runs on `EventTapThread`. It decides pass/swallow from `TapState`
/// (lock-protected, written here on main) and hops to main for everything else.
final class SwitcherController: NSObject {
    static let shared = SwitcherController()

    private(set) var session: SwitcherSession?
    var isActive: Bool { session != nil }

    private var panel: SwitcherPanel?
    private var hosting: NSView?
    private var panelShown = false
    private var showWork: DispatchWorkItem?
    private var hold: SwitcherHold?
    private var releaseTimer: Timer?
    private var beganAt: CFTimeInterval = 0
    private let preview = SwitcherPreview()
    private var thumbsObserver: AnyCancellable?
    private var lastPreviewID: CGWindowID?
    private var hoverGate: SwitcherHoverGate?
    /// Windows a capture proved fully transparent, as last applied to the list.
    private var transparentIDs: Set<CGWindowID> = []

    // Event tap (runs on EventTapThread)
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private let tapState = TapState()

    /// What the tap thread needs to decide synchronously. Everything else stays on main.
    private final class TapState {
        let lock = NSLock()
        var active = false
        /// Panel frame in Quartz coordinates while it is on screen.
        var panelFrame: CGRect?
        /// Keys whose keyDown we swallowed, so their keyUp is swallowed too.
        var swallowed: Set<CGKeyCode> = []
        var mouseDownSwallowed = false
        /// Latest pointer location not yet handled on main (moves are coalesced).
        var pendingMove: CGPoint?
    }

    private var isHolding: Bool { hold?.isHolding == true }

    private override init() {
        super.init()
        SwitcherMRU.shared.start()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(debugAction(_:)),
            name: Notification.Name("app.altspace.switcher.debug"), object: nil,
            suspensionBehavior: .deliverImmediately)
        installTapIfPossible()
        // Pay SwiftUI's first-use cost now, not on the first ⌥Tab.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.prewarm() }
    }

    private func prewarm() {
        guard session == nil else { return }
        let snapshot = SwitcherSnapshot.capture()
        let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let warm = SwitcherSession(trigger: .windows, appFilter: nil, style: SwitcherStyle.current,
                                   snapshot: snapshot, screenFrame: screen, panelDisplayUUID: nil)
        let host = NSHostingView(rootView: SwitcherRootView(session: warm))
        host.frame = NSRect(origin: .zero, size: warm.layout.panelSize)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
    }

    // MARK: - Public API

    /// Thread-safe: true while a session owns the keyboard. The shortcut tap reads it on the tap
    /// thread to step aside.
    var ownsKeyboard: Bool { tapState.lock.withLock { tapState.active } }

    /// A hold shortcut fired (⌥Tab, ⌘Tab, ⌥`). Opens the switcher on the previous window/app, or
    /// steps it if a session of the same trigger is already open.
    ///
    /// - Parameters:
    ///   - holdModifiers: the modifiers to wait for. Pass the flags of the key press itself: by the
    ///     time main runs this, a fast tap has already released them. nil reads the keyboard.
    ///   - modifiersDown: true when the caller saw the modifiers down (a key press carried them),
    ///     so a release already in the past commits at once instead of leaving the panel up.
    func begin(_ trigger: SwitcherTrigger, reverse: Bool = false, holdModifiers: CGEventFlags? = nil,
               modifiersDown: Bool = false) {
        if let session {
            if session.trigger == trigger || (trigger == .apps && session.expandedPID != nil) {
                advance(reverse: reverse)
                return
            }
            teardown()
        }
        let current = SwitcherHold.currentModifiers()
        let wanted = holdModifiers ?? current.subtracting(.maskShift)
        start(trigger, appFilter: nil, hold: true, reverse: reverse)
        let state = SwitcherHold(holdFlags: wanted, fallback: trigger.defaultHoldFlags,
                                 modifiersDown: modifiersDown, now: beganAt,
                                 showDelay: SwitcherSettings.showDelay)
        hold = state
        startReleaseWatch()
        // The release may already have happened (fast tap): commit now, no panel.
        checkModifiers(current)
    }

    /// Next (or previous) tile. Wraps around; windowless apps are walked past.
    func advance(reverse: Bool = false) {
        guard let session else { return }
        session.step(reverse ? -1 : 1)
        selectionChanged()
    }

    /// The hold modifier went up (debug hook). Commits, unless the person started typing a search.
    func modifierReleased() {
        guard let session, isHolding else { return }
        hold = nil
        stopReleaseWatch()
        if session.isSearching { showNow() } else { commit() }
    }

    /// Close without switching.
    func cancel() {
        guard isActive else { return }
        HotkeyLog.write("switcher cancel")
        teardown()
    }

    /// Non-hold open (menu, deep link): visible at once, typing filters, Return commits.
    /// Calling it again while open closes it.
    func toggle(_ trigger: SwitcherTrigger, appFilter: pid_t? = nil) {
        if isActive { cancel(); return }
        start(trigger, appFilter: appFilter, hold: false, reverse: false)
        session?.beginSearch()
        showNow()
    }

    /// Focus what is selected and close.
    func commit() {
        guard let session, let entry = session.selectedEntry else { cancel(); return }
        let snapshot = session.snapshot
        let elapsed = Int((CACurrentMediaTime() - beganAt) * 1000)
        HotkeyLog.write("switcher commit \(entry.id) after \(elapsed)ms shown=\(panelShown)")
        teardown()
        DispatchQueue.main.async { Self.activate(entry, snapshot: snapshot) }
    }

    // MARK: - Session lifecycle

    /// One surface at a time: the switcher opened under Exposé / the overview / Mission Control /
    /// Launchpad, and committing left them up. Their own `show` closes an open switcher in turn.
    private func closeOtherSurfaces() {
        Panels.shared.closeAllSurfaces(keeping: .switcher)
    }

    private func start(_ trigger: SwitcherTrigger, appFilter: pid_t?, hold: Bool, reverse: Bool) {
        beganAt = CACurrentMediaTime()
        closeOtherSurfaces()
        installTapIfPossible()
        var snapshot = SwitcherSnapshot.capture()
        let snapshotMs = Int((CACurrentMediaTime() - beganAt) * 1000)
        if let front = snapshot.frontWindowID { SwitcherMRU.shared.touch(window: front) }
        if let pid = snapshot.frontPID { SwitcherMRU.shared.touch(app: pid) }
        if trigger == .sameApp, appFilter == nil, snapshot.frontPID == nil {
            snapshot.frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        let (screen, uuid) = Self.panelScreen(snapshot: snapshot)
        let session = SwitcherSession(trigger: trigger, appFilter: appFilter, style: SwitcherStyle.current,
                                      snapshot: snapshot, screenFrame: screen, panelDisplayUUID: uuid)
        session.selectDefault(reverse: reverse)
        let sessionMs = Int((CACurrentMediaTime() - beganAt) * 1000)
        self.session = session
        self.hold = nil
        panelShown = false
        lastPreviewID = nil
        hoverGate = nil
        transparentIDs = session.transparentWindowIDs
        buildPanel(for: session)
        let built = Int((CACurrentMediaTime() - beganAt) * 1000)
        HotkeyLog.write("switcher begin \(trigger.rawValue) hold=\(hold) entries=\(session.entries.count) snapshot=\(snapshotMs)ms session=\(sessionMs)ms built=\(built)ms")

        tapState.lock.withLock {
            tapState.active = true
            tapState.panelFrame = nil
            // A keyUp lost while no session ran (tap disabled) must not survive into this one.
            tapState.swallowed.removeAll()
            tapState.mouseDownSwallowed = false
            tapState.pendingMove = nil
        }
        enableTap(true)
        requestThumbnails(prioritised: true)
        enrich(session)
        // Captures land in batches; coalesce them so the list is rebuilt a few times per open,
        // not once per batch (the panel jumped while it filled in).
        thumbsObserver = Thumbnails.shared.$revision
            .dropFirst()
            .throttle(for: .milliseconds(60), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.thumbnailsLanded() }

        if hold {
            let work = DispatchWorkItem { [weak self] in
                guard let self, let hold = self.hold, hold.shouldShow(now: CACurrentMediaTime()) else { return }
                self.showNow()
            }
            showWork = work
            // The delay counts from the key press, not from when the list was ready.
            let remaining = max(0, SwitcherSettings.showDelay - (CACurrentMediaTime() - beganAt))
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        }
    }

    /// AX facts (minimized windows, real titles, helper windows). The apps with windows first so
    /// the common case lands fast; then every other running app, whose windows may all be
    /// minimized (they looked windowless in ⌘Tab).
    private func enrich(_ session: SwitcherSession) {
        let withWindows = Set(session.snapshot.windows.map(\.pid))
        let others = Set(session.snapshot.regularApps.map(\.processIdentifier)).subtracting(withWindows)
        for pids in [withWindows, others] where !pids.isEmpty {
            SwitcherAX.shared.enrich(pids: Array(pids)) { [weak self, weak session] info in
                guard let self, let session, self.session === session else { return }
                session.applyAX(info)
                self.listChanged()
                self.requestThumbnails(prioritised: false)
            }
        }
    }

    /// Everything a session created goes away here, and only here.
    private func teardown() {
        showWork?.cancel()
        showWork = nil
        stopReleaseWatch()
        thumbsObserver = nil
        preview.hide()
        preview.purge()
        lastPreviewID = nil
        if let panel {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panel = nil
        hosting = nil
        panelShown = false
        session = nil
        hold = nil
        hoverGate = nil
        tapState.lock.withLock {
            tapState.active = false
            tapState.panelFrame = nil
            tapState.pendingMove = nil
        }
        enableTap(false)
        // The tap stays on only while a swallowed key is still down. If its keyUp never arrives
        // (tap disabled meanwhile), stop waiting for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.isActive else { return }
            self.tapState.lock.withLock {
                self.tapState.swallowed.removeAll()
                self.tapState.mouseDownSwallowed = false
            }
            self.enableTap(false)
        }
    }

    // MARK: - Panel

    private func buildPanel(for session: SwitcherSession) {
        let panel = SwitcherPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isMovable = false

        // One surface: the blur is the content view itself, masked to the rounded shape, so the
        // window shadow follows the corners and nothing else paints a second rectangle behind it.
        let host = NSHostingView(rootView: SwitcherRootView(session: session)
            .environment(\.appearanceHostFrosts, true))
        host.autoresizingMask = [.width, .height]
        let effect = Panels.frosted(host)
        panel.contentView = effect
        // Material, frost opacity, dark/light appearance, corner mask and shadow follow the theme
        // (and stay in sync while the panel lives); hidden when the theme has no frost.
        let screen = NSScreen.screens.first { $0.displayUUID == session.panelDisplayUUID }
        AppearanceWindowStyler.apply(to: effect, in: panel, surface: .switcher, screen: screen)
        self.panel = panel
        self.hosting = host
        layoutPanel()
    }

    /// Size and centre the panel for the current list.
    private func layoutPanel() {
        guard let panel, let session else { return }
        let size = session.layout.panelSize
        let screen = session.screenFrame
        let frame = NSRect(x: (screen.midX - size.width / 2).rounded(),
                           y: (screen.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        if panel.frame != frame {
            panel.setFrame(frame, display: panelShown)
            hosting?.frame = NSRect(origin: .zero, size: size)
        }
        publishPanelFrame()
    }

    /// The tap thread hit-tests clicks against this; it cannot ask AppKit.
    private func publishPanelFrame() {
        let quartz: CGRect? = {
            guard panelShown, let panel else { return nil }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let frame = panel.frame
            return CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        }()
        tapState.lock.withLock { tapState.panelFrame = quartz }
    }

    private func showNow() {
        showWork?.cancel()
        showWork = nil
        guard let panel, !panelShown, session != nil else { return }
        panelShown = true
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        publishPanelFrame()
        hoverGate = SwitcherHoverGate(origin: Self.quartzPoint(NSEvent.mouseLocation), shownAt: CACurrentMediaTime())
        let elapsed = Int((CACurrentMediaTime() - beganAt) * 1000)
        HotkeyLog.write("switcher shown after \(elapsed)ms")
        updatePreview()
        requestThumbnails(prioritised: false)
    }

    /// Cocoa frame and display UUID of the screen the panel should open on.
    private static func panelScreen(snapshot: SwitcherSnapshot) -> (CGRect, String?) {
        var screen: NSScreen?
        switch SwitcherSettings.screen {
        case .mouse:
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        case .active:
            if let front = snapshot.windows.first(where: { $0.id == snapshot.frontWindowID }),
               let uuid = front.displayUUID {
                screen = NSScreen.screens.first { $0.displayUUID == uuid }
            }
        }
        let chosen = screen ?? NSScreen.main ?? NSScreen.screens.first
        return (chosen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900), chosen?.displayUUID)
    }

    // MARK: - Reacting to changes

    /// Called after anything moved the selection.
    func selectionChanged() {
        updatePreview()
        requestThumbnails(prioritised: true)
    }

    private func listChanged() {
        layoutPanel()
        updatePreview()
    }

    /// Throttled. Rebuilds the list only when a capture changed which windows are invisible
    /// (fully transparent windows drop out); otherwise the tiles update themselves.
    private func thumbnailsLanded() {
        guard let session else { return }
        let transparent = session.transparentWindowIDs
        if transparent != transparentIDs {
            transparentIDs = transparent
            let before = session.entries.count
            session.rebuild(keepSelection: true)
            if session.entries.count != before { layoutPanel() }
        }
        updatePreview()
    }

    private func updatePreview() {
        guard panelShown, SwitcherSettings.preview, let session, let window = session.selectedWindow,
              !window.isMinimized, Thumbnails.shared.entry(for: window.id)?.isTransparent != true
        else {
            preview.hide()
            lastPreviewID = nil
            return
        }
        guard let level = panel?.level else { return }
        let fadeIn = lastPreviewID == nil && !session.reduceMotion
        // Real-size pixels when we have them; the tile thumbnail meanwhile.
        if let full = preview.fullResolution(for: window.id) {
            lastPreviewID = window.id
            preview.show(image: full, content: CGRect(x: 0, y: 0, width: 1, height: 1),
                         windowFrame: window.frame, below: level, fade: fadeIn)
        } else if let entry = Thumbnails.shared.entry(for: window.id) {
            lastPreviewID = window.id
            preview.show(image: entry.image, content: entry.content, windowFrame: window.frame,
                         below: level, fade: fadeIn)
        } else if lastPreviewID != window.id {
            // Never leave the previous window's ghost standing in for this one.
            preview.hide()
            lastPreviewID = nil
        }
        // A window on another Space captures as black; its real pixels are not reachable.
        guard session.snapshot.isOnVisibleSpace(window) else { return }
        preview.captureFullResolution(window.id) { [weak self] id in
            guard let self, self.session?.selectedWindow?.id == id else { return }
            self.updatePreview()
        }
    }

    /// Thumbnails for what is (about to be) on screen, nearest the selection first, in small
    /// batches so the first tiles land before the last ones are captured. Captures run off main.
    ///
    /// Only windows whose pixels can be read: on a Space that is on screen, or minimized. A
    /// window on another Space captures as a black rectangle; its tile keeps the last good image
    /// (captured while it was visible) or draws the ghost tile.
    private func requestThumbnails(prioritised: Bool) {
        // App tiles draw their windows even in the icon style, so they need captures too.
        guard let session else { return }
        let showsWindowPreviews = session.effectiveStyle == .thumbnails
            || SwitcherSettings.preview
            || session.entries.contains { $0.kind == .app && !$0.windows.isEmpty }
        guard showsWindowPreviews else { return }
        let entries = session.entries
        guard !entries.isEmpty else { return }
        let center = session.selectedIndex ?? 0
        let ordered = entries.indices.sorted { abs($0 - center) < abs($1 - center) }
        let limit = prioritised ? 6 : max(6, session.layout.visibleTileCount)
        let snapshot = session.snapshot
        // App tiles show up to three windows each, so warm all of them, not just the front one.
        let ids = ordered.prefix(limit).flatMap { index in
            entries[index].windows.prefix(3).filter { $0.isMinimized || snapshot.isOnVisibleSpace($0) }.map(\.id)
        }
        let scale = NSScreen.screens.first { $0.displayUUID == session.panelDisplayUUID }?.backingScaleFactor ?? 2
        SwitcherThumbs.shared.request(ids, maxPixels: session.layout.captureLongestSide(scale: scale))
    }

    // MARK: - Actions on the selection

    typealias TileAction = SwitcherKeyCommand.Action

    func perform(_ action: TileAction, on entryID: String? = nil) {
        guard let session else { return }
        let id = entryID ?? session.selectedID
        guard let entry = session.entries.first(where: { $0.id == id }) else { return }
        let window = entry.windows.first { !$0.isMinimized } ?? entry.windows.first
        let app = NSRunningApplication(processIdentifier: entry.pid)
        HotkeyLog.write("switcher action \(action) on \(entry.id)")
        switch action {
        case .close:
            guard let window else { return }
            SwitcherAX.shared.perform(.close, windowID: window.id, pid: window.pid) { [weak self] _ in
                self?.refreshSoon()
            }
        case .minimize:
            guard let window else { return }
            SwitcherAX.shared.perform(.toggleMinimize, windowID: window.id, pid: window.pid) { [weak self] _ in
                self?.refreshSoon()
            }
        case .hide:
            if app?.isHidden == true { app?.unhide() } else { app?.hide() }
            refreshSoon()
        case .quit:
            app?.terminate()
            refreshSoon(delays: [0.3, 1.0])
        case .fullscreen:
            // Full screen moves the window to its own Space: focus it, then flip the state.
            guard let window else { return }
            let snapshot = session.snapshot
            teardown()
            Self.activate(windowEntry(window, in: entry), snapshot: snapshot)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                SwitcherAX.shared.perform(.toggleFullscreen, windowID: window.id, pid: window.pid)
            }
        }
    }

    private func windowEntry(_ window: SwitcherWindow, in entry: SwitcherEntry) -> SwitcherEntry {
        SwitcherEntry(id: "w\(window.id)", kind: .window, pid: window.pid, appName: window.appName,
                      bundleID: window.bundleID, windows: [window], badges: [])
    }

    /// Re-read the WindowServer after an action, keeping the selection on the same window.
    private func refreshSoon(delays: [TimeInterval] = [0.15]) {
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let session = self.session else { return }
                session.replaceSnapshot(SwitcherSnapshot.capture())
                self.enrich(session)
                if session.entries.isEmpty { self.cancel(); return }
                self.listChanged()
            }
        }
    }

    /// ⌘Return: move the selected window to the Space on screen where the panel is, then focus it.
    func bringHere() {
        guard let session, let window = session.selectedWindow,
              let currentID = session.snapshot.currentSpaceID(on: session.panelDisplayUUID),
              let space = session.snapshot.spaces.first(where: { $0.id == currentID })
        else { commit(); return }
        let snapshot = session.snapshot
        let entry = windowEntry(window, in: session.selectedEntry ?? windowEntry(window, in: session.entries[0]))
        teardown()
        if window.spaceIDs.contains(space.id) {
            Self.activate(entry, snapshot: snapshot)
            return
        }
        Self.moveWindow(window, to: space) { ok in
            HotkeyLog.write("switcher bring-here wid=\(window.id) to space \(space.number) ok=\(ok)")
            var moved = window
            if ok { moved.spaceIDs = [space.id] }
            let refreshed = SwitcherSnapshot.capture()
            SpacesModel.shared.refresh()
            Self.activate(SwitcherEntry(id: entry.id, kind: .window, pid: window.pid, appName: window.appName,
                                        bundleID: window.bundleID, windows: [moved], badges: []),
                          snapshot: refreshed)
        }
    }

    /// The single place that moves a window between Spaces. `WindowMover` runs the move on its
    /// own serial queue (never on main); `completion` comes back on main.
    static func moveWindow(_ window: SwitcherWindow, to space: SpaceRef, completion: @escaping (Bool) -> Void) {
        let info = WindowInfo(id: window.id, pid: window.pid, app: window.appName, title: window.title,
                              frame: window.frame, spaceIDs: window.spaceIDs)
        WindowMover.move(info, to: space) { result in
            if case .failure(let error) = result { HotkeyLog.write("switcher move failed: \(error)") }
            if case .success = result { completion(true) } else { completion(false) }
        }
    }

    // MARK: - Focusing

    /// Bring an entry forward: unhide/unminimize as needed, switch Space, raise the exact window.
    static func activate(_ entry: SwitcherEntry, snapshot: SwitcherSnapshot) {
        let app = NSRunningApplication(processIdentifier: entry.pid)
        if app?.isHidden == true { app?.unhide() }
        SwitcherMRU.shared.touch(app: entry.pid)

        guard let window = entry.windows.first(where: { !$0.isMinimized }) ?? entry.windows.first else {
            // An app without windows: bring it forward, like the system ⌘Tab. Asking it to reopen
            // (what a Dock click does) made apps open a new window nobody asked for.
            app?.activate()
            return
        }
        SwitcherMRU.shared.touch(window: window.id)
        if window.isMinimized {
            SwitcherAX.shared.perform(.unminimize, windowID: window.id, pid: window.pid) { _ in
                focusWindow(window, onVisibleSpace: snapshot.isOnVisibleSpace(window))
            }
            return
        }
        focusWindow(window, onVisibleSpace: snapshot.isOnVisibleSpace(window))
    }

    /// THE single place the switcher changes Space and raises a window. Wrap this (e.g. with
    /// `SpaceTransition.shared.perform(from:to:_:)`) to animate commits to another Space.
    static func focusWindow(_ window: SwitcherWindow, onVisibleSpace: Bool) {
        let info = WindowInfo(id: window.id, pid: window.pid, app: window.appName, title: window.title,
                              frame: window.frame, spaceIDs: window.spaceIDs)
        SpacesModel.shared.focus(info)
        // The WindowServer fronts the process; AX makes sure this window, not a sibling, is on top.
        // Skipped for other-Space windows: AXRaise there can trigger a second Space jump.
        if onVisibleSpace || window.spaceIDs.isEmpty {
            SwitcherAX.shared.perform(.raise, windowID: window.id, pid: window.pid)
        }
    }

    // MARK: - Hold modifier watch

    /// Safety net for a lost flagsChanged event: poll the real modifier state while holding.
    private func startReleaseWatch() {
        stopReleaseWatch()
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            self?.checkModifiers(SwitcherHold.currentModifiers())
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer
    }

    private func stopReleaseWatch() {
        releaseTimer?.invalidate()
        releaseTimer = nil
    }

    private func checkModifiers(_ flags: CGEventFlags) {
        guard let session, var state = hold, state.isHolding else { return }
        let effect = state.modifiersChanged(flags, searching: session.isSearching)
        hold = state
        switch effect {
        case .none:
            return
        case .commit:
            stopReleaseWatch()
            commit()
        case .keepOpen:
            // Search sessions stay open after release; Return commits, Esc closes.
            stopReleaseWatch()
            showNow()
        }
    }

    // MARK: - Event tap

    private func installTapIfPossible() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved,
                                     .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<SwitcherController>.fromOpaque(context).takeUnretainedValue()
            return controller.handleTap(type: type, event: event)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: mask,
                                              callback: callback, userInfo: userInfo),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        else {
            HotkeyLog.write("switcher: event tap could not be created")
            return
        }
        CGEvent.tapEnable(tap: created, enable: false)
        tap = created
        tapSource = source
        EventTapThread.shared.add(source)
    }

    /// Accessibility was revoked: close any session and take the tap down for good. The next
    /// session installs a fresh one once the permission is back (`start` → `installTapIfPossible`).
    /// Main thread.
    func dropTap() {
        if isActive { teardown() }
        tapState.lock.withLock {
            tapState.swallowed.removeAll()
            tapState.mouseDownSwallowed = false
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let tapSource { CFRunLoopSourceInvalidate(tapSource) }
        tap = nil
        tapSource = nil
    }

    /// Any thread.
    private func enableTap(_ on: Bool) {
        guard let tap else { return }
        // Stay on while keys we swallowed are still down, so their keyUp does not leak.
        let pending = tapState.lock.withLock { !tapState.swallowed.isEmpty || tapState.mouseDownSwallowed }
        CGEvent.tapEnable(tap: tap, enable: on || pending)
    }

    private static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// Tap thread. Decides pass/swallow from `tapState` alone and never blocks: no AppKit, no
    /// logging, no waiting on main. The work itself is posted to main.
    private func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap, ownsKeyboard { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        let state = tapState
        let now = ProcessInfo.processInfo.systemUptime
        MainHeartbeat.shared.ping(now: now)
        // Main frozen with a session open: every key would be eaten with nothing answering. Past
        // `sessionStall` keys and clicks go to the system until main is back (NAT-11).
        let frozen = MainHeartbeat.shared.stall(now: now) > MainHeartbeat.sessionStall
        switch type {
        case .keyUp:
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let (removed, idle) = state.lock.withLock {
                (state.swallowed.remove(code) != nil, !state.active && state.swallowed.isEmpty && !state.mouseDownSwallowed)
            }
            guard removed else { return pass }
            if idle, let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            return nil
        case .flagsChanged:
            let flags = event.flags.intersection(Self.modifierMask)
            DispatchQueue.main.async { [weak self] in self?.checkModifiers(flags) }
            return pass
        case .keyDown:
            if frozen { return pass }
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let owned = state.lock.withLock { () -> Bool in
                guard state.active else { return false }
                state.swallowed.insert(code)
                return true
            }
            guard owned, let copy = event.copy() else { return pass }
            DispatchQueue.main.async { [weak self] in self?.keyDown(copy) }
            return nil
        case .mouseMoved, .leftMouseDragged:
            let location = event.location
            let schedule = state.lock.withLock { () -> Bool in
                guard state.active, state.panelFrame != nil else { return false }
                let idle = state.pendingMove == nil
                state.pendingMove = location
                return idle
            }
            if schedule { DispatchQueue.main.async { [weak self] in self?.pointerMoved() } }
            return pass
        case .leftMouseDown, .rightMouseDown:
            if frozen { return pass }
            let location = event.location
            let (active, inside) = state.lock.withLock { () -> (Bool, Bool) in
                let inside = state.panelFrame?.contains(location) == true
                if state.active && inside { state.mouseDownSwallowed = true }
                return (state.active, inside)
            }
            guard active else { return pass }
            guard inside else {
                // A click anywhere else closes the switcher and goes through to its target.
                DispatchQueue.main.async { [weak self] in self?.cancel() }
                return pass
            }
            if type == .leftMouseDown {
                DispatchQueue.main.async { [weak self] in self?.click(at: location) }
            }
            return nil
        case .leftMouseUp:
            let swallowed = state.lock.withLock { () -> Bool in
                defer { state.mouseDownSwallowed = false }
                return state.mouseDownSwallowed
            }
            return swallowed ? nil : pass
        default:
            return pass
        }
    }

    // MARK: - Pointer (main)

    private func pointerMoved() {
        guard let location = tapState.lock.withLock({ () -> CGPoint? in
            defer { tapState.pendingMove = nil }
            return tapState.pendingMove
        }), let session, panelShown else { return }
        guard hoverGate?.accepts(location, now: CACurrentMediaTime()) == true else { return }
        let hit = hitTest(location)
        if let id = hit, id.hasPrefix("w") || id.hasPrefix("a") {
            if session.hoveredID != id { session.hoveredID = id }
            if session.selectedID != id {
                session.selectedID = id
                selectionChanged()
            }
        } else if hit == nil, session.hoveredID != nil {
            session.hoveredID = nil
        }
    }

    private func click(at location: CGPoint) {
        guard let id = hitTest(location) else { return }
        if id.hasPrefix("close:") {
            perform(.close, on: String(id.dropFirst(6)))
        } else if id.hasPrefix("min:") {
            perform(.minimize, on: String(id.dropFirst(4)))
        } else {
            session?.selectedID = id
            commit()
        }
    }

    /// Cocoa (bottom-left) → Quartz (top-left, primary display).
    private static func quartzPoint(_ cocoa: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y)
    }

    /// Which tile or tile button is under a global Quartz point. Buttons win over their tile.
    /// Only the visible part of the scrolling grid counts: a tile scrolled out of view keeps its
    /// recorded frame, which used to sit under the header or footer.
    private func hitTest(_ quartz: CGPoint) -> String? {
        guard let panel, let session else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoa = CGPoint(x: quartz.x, y: primaryHeight - quartz.y)
        guard panel.frame.contains(cocoa) else { return nil }
        let local = CGPoint(x: cocoa.x - panel.frame.minX, y: panel.frame.maxY - cocoa.y)
        guard session.layout.viewportRect.contains(local) else { return nil }
        let frames = session.hitFrames
        if let hovered = session.hoveredID {
            for key in ["close:\(hovered)", "min:\(hovered)"] where frames[key]?.contains(local) == true {
                return key
            }
        }
        let ids = Set(session.entries.map(\.id))
        return frames.first { ids.contains($0.key) && $0.value.contains(local) }?.key
    }

    // MARK: - Keys (main)

    private func keyDown(_ event: CGEvent) {
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection(Self.modifierMask)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
        handleKey(code: code, flags: flags, characters: characters, isRepeat: isRepeat)
    }

    private func handleKey(code: CGKeyCode, flags: CGEventFlags, characters: String, isRepeat: Bool = false) {
        guard let session else { return }
        let command = SwitcherKeyCommand.classify(
            code: code, flags: flags, holdFlags: hold?.holdFlags ?? [], characters: characters,
            isRepeat: isRepeat, appsSession: session.trigger == .apps && session.expandedPID == nil)
        switch command {
        case .ignore:
            return
        case .next(let reverse):
            advance(reverse: reverse)
        case .grave(let reverse):
            // ⌘` / ⌘~ in ⌘Tab: open the selected app's windows, then cycle them.
            if session.trigger == .apps, session.expandedPID == nil, let entry = session.selectedEntry {
                expand(entry.pid, reverse: reverse)
            } else {
                advance(reverse: reverse)
            }
        case .escape:
            if !session.query.isEmpty {
                session.setQuery("")
                listChanged()
                selectionChanged()
            } else {
                cancel()
            }
        case .commit:
            commit()
        case .bringHere:
            bringHere()
        case .left:
            session.step(-1); selectionChanged()
        case .right:
            session.step(1); selectionChanged()
        case .up, .down:
            let down = command == .down
            if session.trigger == .apps, session.expandedPID == nil, let entry = session.selectedEntry {
                // Native ⌘Tab: ↑ or ↓ shows the selected app's windows.
                expand(entry.pid, reverse: false)
            } else if !down, session.expandedPID != nil,
                      session.layout.rows.first?.contains(where: { $0.id == session.selectedID }) == true {
                session.collapse()
                listChanged()
                selectionChanged()
            } else {
                session.stepRow(down ? 1 : -1)
                selectionChanged()
            }
        case .home:
            session.selectEdge(last: false); selectionChanged()
        case .end:
            session.selectEdge(last: true); selectionChanged()
        case .deleteBackward:
            if !session.query.isEmpty {
                session.setQuery(String(session.query.dropLast()))
                listChanged()
                selectionChanged()
            }
        case .action(let action):
            perform(action)
        case .filter(let text):
            typeFilter(text)
        }
    }

    private func typeFilter(_ text: String) {
        guard let session else { return }
        session.setQuery(session.query + text)
        showNow()
        listChanged()
        selectionChanged()
    }

    private func expand(_ pid: pid_t, reverse: Bool) {
        guard let session else { return }
        session.expand(pid)
        if reverse { session.selectEdge(last: true) }
        listChanged()
        selectionChanged()
        requestThumbnails(prioritised: false)
    }

    // MARK: - Debug hook

    /// `app.altspace.switcher.debug` distributed notification, userInfo["action"]:
    /// begin-windows | begin-apps | begin-sameapp | advance | advance-back | release | cancel |
    /// toggle-windows | expand | type:<text> | key:<keycode> | style:<thumbnails|icons|titles>
    @objc private func debugAction(_ note: Notification) {
        guard let action = note.userInfo?["action"] as? String else { return }
        HotkeyLog.write("switcher debug \(action)")
        switch action {
        case "begin-windows": begin(.windows, holdModifiers: .maskAlternate)
        case "begin-apps": begin(.apps, holdModifiers: .maskCommand)
        case "begin-sameapp": begin(.sameApp, holdModifiers: .maskAlternate)
        case "advance": advance()
        case "advance-back": advance(reverse: true)
        case "release": modifierReleased()
        case "cancel": cancel()
        case "toggle-windows": toggle(.windows)
        case "expand": handleKey(code: SwitcherKeyCommand.Key.down, flags: [], characters: "")
        case "grave": handleKey(code: SwitcherKeyCommand.Key.grave, flags: hold?.holdFlags ?? [], characters: "")
        default:
            if action.hasPrefix("type:") {
                session?.beginSearch()
                typeFilter(String(action.dropFirst(5)).lowercased())
            } else if action.hasPrefix("key:"), let code = UInt16(action.dropFirst(4)) {
                handleKey(code: code, flags: hold?.holdFlags ?? [], characters: "")
            } else if action.hasPrefix("style:"), let style = SwitcherStyle(rawValue: String(action.dropFirst(6))) {
                SwitcherStyle.current = style
            }
        }
        // A debug session has no physical modifier to release; never let one linger and eat typing.
        if action.hasPrefix("begin") || action.hasPrefix("toggle"), let opened = session {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak opened] in
                guard let self, let opened, self.session === opened else { return }
                HotkeyLog.write("switcher debug session expired")
                self.cancel()
            }
        }
    }
}

// MARK: - Thumbnails

/// Feeds `Thumbnails` in small, prioritised batches. Captures themselves run off main there.
final class SwitcherThumbs {
    static let shared = SwitcherThumbs()
    private init() {}

    /// `maxPixels`: the longest side to keep, sized to the tiles that show it (a 2× capture of
    /// every window at 900 px was most of the cost of opening the switcher).
    func request(_ ids: [CGWindowID], maxPixels: CGFloat = 600) {
        var seen = Set<CGWindowID>()
        let unique = ids.filter { seen.insert($0).inserted }
        stride(from: 0, to: unique.count, by: 4).forEach { start in
            let chunk = Array(unique[start..<min(start + 4, unique.count)])
            Thumbnails.shared.refresh(chunk, maxPixels: maxPixels) {}
        }
    }
}

// MARK: - Preview ghost

/// The selected window drawn at its real place and size, just under the switcher panel.
/// A click-through panel that never becomes key; created per session, destroyed on hide.
final class SwitcherPreview {
    private var panel: SwitcherPanel?
    private var imageLayer: CALayer?
    /// Full-size captures of recently selected windows (small LRU, emptied when the session ends).
    private var fullCache: [(id: CGWindowID, image: CGImage)] = []
    private var capturing: Set<CGWindowID> = []
    private var generation = 0
    private let captureQueue = DispatchQueue(label: "app.altspace.switcher.preview", qos: .userInitiated)

    func fullResolution(for id: CGWindowID) -> CGImage? {
        fullCache.first { $0.id == id }?.image
    }

    /// Captures one window at full size off the main thread; `done` runs on main with its id.
    func captureFullResolution(_ id: CGWindowID, done: @escaping (CGWindowID) -> Void) {
        guard fullResolution(for: id) == nil, !capturing.contains(id) else { return }
        capturing.insert(id)
        let started = generation
        captureQueue.async { [weak self] in
            let image = CGS.shared.captureLegacy(windowID: id)
            DispatchQueue.main.async {
                guard let self else { return }
                self.capturing.remove(id)
                guard let image, self.generation == started else { return }
                self.fullCache.removeAll { $0.id == id }
                self.fullCache.insert((id, image), at: 0)
                if self.fullCache.count > 8 { self.fullCache.removeLast() }
                done(id)
            }
        }
    }

    /// Drop every full-size capture (end of session).
    func purge() {
        generation += 1
        capturing.removeAll()
        fullCache.removeAll()
    }

    func show(image: CGImage, content: CGRect, windowFrame: CGRect, below level: NSWindow.Level, fade: Bool) {
        // The capture may be cropped to the window's opaque part; place it where that part is.
        let quartz = CGRect(x: windowFrame.minX + content.minX * windowFrame.width,
                            y: windowFrame.minY + content.minY * windowFrame.height,
                            width: max(content.width, 0.01) * windowFrame.width,
                            height: max(content.height, 0.01) * windowFrame.height)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)

        let panel = self.panel ?? makePanel()
        panel.level = NSWindow.Level(rawValue: level.rawValue - 1)
        panel.setFrame(frame, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer?.contents = image
        imageLayer?.frame = panel.contentView?.bounds ?? .zero
        CATransaction.commit()
        if self.panel == nil {
            self.panel = panel
            panel.orderFrontRegardless()
        }
        if fade, let layer = panel.contentView?.layer {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0
            animation.toValue = 1
            animation.duration = 0.18
            layer.add(animation, forKey: "fade")
        }
    }

    func hide() {
        guard let panel else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        self.panel = nil
        imageLayer = nil
    }

    private func makePanel() -> SwitcherPanel {
        let panel = SwitcherPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        view.layer?.masksToBounds = true
        view.layer?.opacity = 1
        let layer = CALayer()
        layer.contentsGravity = .resize
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.opacity = 0.96
        view.layer?.addSublayer(layer)
        panel.contentView = view
        imageLayer = layer
        return panel
    }
}
