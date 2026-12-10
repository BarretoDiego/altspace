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
/// State machine (hold sessions):
///   idle --begin--> armed (list built, panel built but not on screen, selection on the 2nd tile)
///   armed --showDelay--> visible
///   armed|visible --advance/arrows/hover--> same state, selection moves (by id, never by index)
///   armed|visible --hold modifier up--> commit (a release while armed switches with no panel flash)
///   armed|visible --Esc/click outside--> idle, nothing changes
///   typing a letter --> searching: releasing the modifier no longer commits; Return does
///
/// Toggle sessions (menu, deep links, App Exposé) skip the hold part: visible at once, Return commits.
final class SwitcherController: NSObject {
    static let shared = SwitcherController()

    private(set) var session: SwitcherSession?
    var isActive: Bool { session != nil }

    private var panel: SwitcherPanel?
    private var hosting: NSView?
    private var panelShown = false
    private var showWork: DispatchWorkItem?
    private var isHold = false
    private var holdFlags: CGEventFlags = []
    private var sawHoldDown = false
    private var releaseTimer: Timer?
    private var beganAt: CFTimeInterval = 0
    private let preview = SwitcherPreview()
    private var thumbsObserver: AnyCancellable?
    private var lastPreviewID: CGWindowID?
    private var mouseDownSwallowed = false

    // Event tap
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var swallowedKeys: Set<CGKeyCode> = []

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

    /// A hold shortcut fired (⌥Tab, ⌘Tab, ⌥`). Opens the switcher on the second tile, or steps it
    /// if a session of the same trigger is already open. `holdModifiers` is the modifier set to
    /// wait for; when nil it is read from the keyboard (falling back to the trigger's default).
    func begin(_ trigger: SwitcherTrigger, reverse: Bool = false, holdModifiers: CGEventFlags? = nil) {
        if let session {
            if session.trigger == trigger || (trigger == .apps && session.expandedPID != nil) {
                advance(reverse: reverse)
                return
            }
            teardown()
        }
        let current = Self.currentModifiers()
        var flags = holdModifiers ?? current.subtracting(.maskShift)
        if flags.isEmpty { flags = trigger.defaultHoldFlags }
        start(trigger, appFilter: nil, hold: true, reverse: reverse)
        holdFlags = flags
        sawHoldDown = current.isSuperset(of: flags)
        startReleaseWatch()
    }

    /// Next (or previous) tile. Wraps around.
    func advance(reverse: Bool = false) {
        guard let session else { return }
        session.step(reverse ? -1 : 1)
        selectionChanged()
    }

    /// The hold modifier went up. Commits, unless the person started typing a search.
    func modifierReleased() {
        guard let session, isHold else { return }
        if session.isSearching {
            // Search sessions stay open after release; Return commits, Esc closes.
            isHold = false
            stopReleaseWatch()
            showNow()
            return
        }
        commit()
    }

    /// Close without switching.
    func cancel() {
        guard isActive else { return }
        HotkeyLog.write("switcher cancel")
        teardown()
    }

    /// Non-hold open (menu, deep link, App Exposé): visible at once, typing filters, Return commits.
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
        HotkeyLog.write("switcher commit \(entry.id) \(entry.appName) after \(elapsed)ms shown=\(panelShown)")
        teardown()
        DispatchQueue.main.async { Self.activate(entry, snapshot: snapshot) }
    }

    // MARK: - Session lifecycle

    private func start(_ trigger: SwitcherTrigger, appFilter: pid_t?, hold: Bool, reverse: Bool) {
        beganAt = CACurrentMediaTime()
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
        isHold = hold
        panelShown = false
        lastPreviewID = nil
        buildPanel(for: session)
        let built = Int((CACurrentMediaTime() - beganAt) * 1000)
        HotkeyLog.write("switcher begin \(trigger.rawValue) hold=\(hold) entries=\(session.entries.count) snapshot=\(snapshotMs)ms session=\(sessionMs)ms built=\(built)ms")

        enableTap(true)
        requestThumbnails(prioritised: true)
        SwitcherAX.shared.enrich(pids: Array(Set(snapshot.windows.map(\.pid)))) { [weak self, weak session] info in
            guard let self, let session, self.session === session else { return }
            session.applyAX(info)
            self.listChanged()
        }
        thumbsObserver = Thumbnails.shared.$revision
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.thumbnailsLanded() }

        if hold {
            let work = DispatchWorkItem { [weak self] in self?.showNow() }
            showWork = work
            // The delay counts from the key press, not from when the list was ready.
            let remaining = max(0, SwitcherSettings.showDelay - (CACurrentMediaTime() - beganAt))
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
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
        isHold = false
        holdFlags = []
        sawHoldDown = false
        mouseDownSwallowed = false
        enableTap(false)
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
    }

    private func showNow() {
        showWork?.cancel()
        showWork = nil
        guard let panel, !panelShown, session != nil else { return }
        panelShown = true
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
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

    private func thumbnailsLanded() {
        guard session != nil else { return }
        // A window that turned out to be fully transparent drops out of the list.
        let before = session?.entries.count
        session?.rebuild(keepSelection: true)
        if session?.entries.count != before { layoutPanel() }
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
        preview.captureFullResolution(window.id) { [weak self] id in
            guard let self, self.session?.selectedWindow?.id == id else { return }
            self.updatePreview()
        }
    }

    /// Thumbnails for what is (about to be) on screen, nearest the selection first, in small
    /// batches so the first tiles land before the last ones are captured. Captures run off main.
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
        let limit = prioritised ? 6 : 60
        // App tiles show up to three windows each, so warm all of them, not just the front one.
        let ids = ordered.prefix(limit).flatMap { entries[$0].windows.prefix(3).map(\.id) }
        SwitcherThumbs.shared.request(ids)
    }

    // MARK: - Actions on the selection

    enum TileAction { case close, minimize, hide, quit, fullscreen }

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
                SwitcherAX.shared.enrich(pids: Array(Set(session.snapshot.windows.map(\.pid)))) { [weak self, weak session] info in
                    guard let self, let session, self.session === session else { return }
                    session.applyAX(info)
                    self.listChanged()
                }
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
            // An app without windows: ask it to reopen, which is what the Dock and ⌘Tab do.
            if let url = app?.bundleURL {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            } else {
                app?.activate()
            }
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

    private static func currentModifiers() -> CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
    }

    /// Safety net for a lost flagsChanged event: poll the real modifier state while holding.
    private func startReleaseWatch() {
        stopReleaseWatch()
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            self?.checkModifiers(Self.currentModifiers())
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer
    }

    private func stopReleaseWatch() {
        releaseTimer?.invalidate()
        releaseTimer = nil
    }

    private func checkModifiers(_ flags: CGEventFlags) {
        guard isActive, isHold, !holdFlags.isEmpty else { return }
        if flags.isSuperset(of: holdFlags) {
            sawHoldDown = true
        } else if sawHoldDown {
            modifierReleased()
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
                                              callback: callback, userInfo: userInfo)
        else {
            HotkeyLog.write("switcher: event tap could not be created")
            return
        }
        tap = created
        tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: created, enable: false)
    }

    private func enableTap(_ on: Bool) {
        guard let tap else { return }
        // Stay on while keys we swallowed are still down, so their keyUp does not leak.
        CGEvent.tapEnable(tap: tap, enable: on || !swallowedKeys.isEmpty)
    }

    /// Runs on the main thread (the tap's source is on the main run loop). Decides synchronously
    /// whether to swallow; anything heavy is deferred so the tap never times out.
    private func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap, isActive { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyUp:
            if swallowedKeys.remove(code) != nil {
                if !isActive, swallowedKeys.isEmpty { enableTap(false) }
                return nil
            }
            return Unmanaged.passUnretained(event)
        case .flagsChanged:
            checkModifiers(event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]))
            return Unmanaged.passUnretained(event)
        case .keyDown:
            guard isActive else { return Unmanaged.passUnretained(event) }
            swallowedKeys.insert(code)
            let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
            let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
            handleKey(code: code, flags: flags, characters: characters)
            return nil
        case .mouseMoved, .leftMouseDragged:
            guard isActive, panelShown else { return Unmanaged.passUnretained(event) }
            if let id = hitTest(event.location), id.hasPrefix("w") || id.hasPrefix("a") {
                if session?.hoveredID != id { session?.hoveredID = id }
                if session?.selectedID != id {
                    session?.selectedID = id
                    selectionChanged()
                }
            } else if session?.hoveredID != nil, hitTest(event.location) == nil {
                session?.hoveredID = nil
            }
            return Unmanaged.passUnretained(event)
        case .leftMouseDown, .rightMouseDown:
            guard isActive else { return Unmanaged.passUnretained(event) }
            guard panelShown, let panel, panel.frame.contains(Self.cocoaPoint(event.location)) else {
                // A click anywhere else closes the switcher and goes through to its target.
                DispatchQueue.main.async { [weak self] in self?.cancel() }
                return Unmanaged.passUnretained(event)
            }
            mouseDownSwallowed = true
            if type == .leftMouseDown, let id = hitTest(event.location) {
                DispatchQueue.main.async { [weak self] in self?.click(id) }
            }
            return nil
        case .leftMouseUp:
            if mouseDownSwallowed {
                mouseDownSwallowed = false
                return nil
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func click(_ id: String) {
        if id.hasPrefix("close:") {
            perform(.close, on: String(id.dropFirst(6)))
        } else if id.hasPrefix("min:") {
            perform(.minimize, on: String(id.dropFirst(4)))
        } else {
            session?.selectedID = id
            commit()
        }
    }

    /// Quartz (top-left, primary display) → Cocoa (bottom-left), using the PRIMARY screen height.
    private static func cocoaPoint(_ quartz: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: quartz.x, y: primaryHeight - quartz.y)
    }

    /// Which tile or tile button is under a global Quartz point. Buttons win over their tile.
    private func hitTest(_ quartz: CGPoint) -> String? {
        guard let panel, let session else { return nil }
        let cocoa = Self.cocoaPoint(quartz)
        guard panel.frame.contains(cocoa) else { return nil }
        let local = CGPoint(x: cocoa.x - panel.frame.minX, y: panel.frame.maxY - cocoa.y)
        let frames = session.hitFrames
        if let hovered = session.hoveredID {
            for key in ["close:\(hovered)", "min:\(hovered)"] where frames[key]?.contains(local) == true {
                return key
            }
        }
        let ids = Set(session.entries.map(\.id))
        return frames.first { ids.contains($0.key) && $0.value.contains(local) }?.key
    }

    // MARK: - Keys

    private enum Key {
        static let tab: CGKeyCode = 48, grave: CGKeyCode = 50, escape: CGKeyCode = 53
        static let returnKey: CGKeyCode = 36, enter: CGKeyCode = 76, delete: CGKeyCode = 51
        static let left: CGKeyCode = 123, right: CGKeyCode = 124, down: CGKeyCode = 125, up: CGKeyCode = 126
        static let home: CGKeyCode = 115, end: CGKeyCode = 119, space: CGKeyCode = 49
        static let w: CGKeyCode = 13, m: CGKeyCode = 46, h: CGKeyCode = 4, q: CGKeyCode = 12
        static let f: CGKeyCode = 3, s: CGKeyCode = 1
    }

    private func handleKey(code: CGKeyCode, flags: CGEventFlags, characters: String) {
        guard let session else { return }
        let shift = flags.contains(.maskShift)
        // Modifiers beyond the held one (⌘W while holding ⌥) mark an explicit action.
        let extra = flags.subtracting(holdFlags).subtracting(.maskShift)
        switch code {
        case Key.tab:
            advance(reverse: shift)
        case Key.grave:
            // ⌘` / ⌘~ in ⌘Tab: open the selected app's windows, then cycle them.
            if session.trigger == .apps, session.expandedPID == nil, let entry = session.selectedEntry {
                expand(entry.pid, reverse: shift)
            } else {
                advance(reverse: shift)
            }
        case Key.escape:
            if !session.query.isEmpty {
                session.setQuery("")
                listChanged()
                selectionChanged()
            } else {
                cancel()
            }
        case Key.returnKey, Key.enter:
            // ⌘↵ brings the window here; with ⌘ as the hold key (⌘Tab) that is ⌘⌥↵.
            if extra.contains(.maskCommand) || (holdFlags.contains(.maskCommand) && extra.contains(.maskAlternate)) {
                bringHere()
            } else {
                commit()
            }
        case Key.left:
            session.step(-1); selectionChanged()
        case Key.right:
            session.step(1); selectionChanged()
        case Key.down, Key.up:
            if session.trigger == .apps, session.expandedPID == nil, let entry = session.selectedEntry {
                // Native ⌘Tab: ↑ or ↓ shows the selected app's windows.
                expand(entry.pid, reverse: false)
            } else if code == Key.up, session.expandedPID != nil,
                      session.layout.rows.first?.contains(where: { $0.id == session.selectedID }) == true {
                session.collapse()
                listChanged()
                selectionChanged()
            } else {
                session.stepRow(code == Key.down ? 1 : -1)
                selectionChanged()
            }
        case Key.home:
            session.select(index: 0); selectionChanged()
        case Key.end:
            session.select(index: session.entries.count - 1); selectionChanged()
        case Key.delete:
            if !session.query.isEmpty {
                session.setQuery(String(session.query.dropLast()))
                listChanged()
                selectionChanged()
            }
        default:
            handleCharacter(code: code, characters: characters, extra: extra)
        }
    }

    private func expand(_ pid: pid_t, reverse: Bool) {
        guard let session else { return }
        session.expand(pid)
        if reverse { session.select(index: session.entries.count - 1) }
        listChanged()
        selectionChanged()
        requestThumbnails(prioritised: false)
    }

    private func handleCharacter(code: CGKeyCode, characters: String, extra: CGEventFlags) {
        guard let session else { return }
        let explicitAction = extra.contains(.maskCommand) || extra.contains(.maskControl)
        // While holding and not yet searching, single letters are tile actions (AltTab's defaults).
        if (!session.isSearching && isHold) || explicitAction {
            switch code {
            case Key.w: perform(.close); return
            case Key.m: perform(.minimize); return
            case Key.h: perform(.hide); return
            case Key.q: perform(.quit); return
            case Key.f: perform(.fullscreen); return
            case Key.s where !explicitAction:
                session.beginSearch()
                showNow()
                return
            default:
                if explicitAction { return }
            }
        }
        let typed = characters.filter { $0.isLetter || $0.isNumber || $0.isPunctuation || $0 == " " }
        guard !typed.isEmpty else { return }
        session.setQuery(session.query + typed.lowercased())
        showNow()
        listChanged()
        selectionChanged()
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
        case "expand": handleKey(code: Key.down, flags: [], characters: "")
        case "grave": handleKey(code: Key.grave, flags: holdFlags, characters: "")
        default:
            if action.hasPrefix("type:") {
                session?.beginSearch()
                for char in action.dropFirst(5) {
                    handleCharacter(code: 0xFFFF, characters: String(char), extra: [])
                }
            } else if action.hasPrefix("key:"), let code = UInt16(action.dropFirst(4)) {
                handleKey(code: code, flags: holdFlags, characters: "")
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

    func request(_ ids: [CGWindowID]) {
        var seen = Set<CGWindowID>()
        let unique = ids.filter { seen.insert($0).inserted }
        stride(from: 0, to: unique.count, by: 4).forEach { start in
            let chunk = Array(unique[start..<min(start + 4, unique.count)])
            Thumbnails.shared.refresh(chunk, maxPixels: 900) {}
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
