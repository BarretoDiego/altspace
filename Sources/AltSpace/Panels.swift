// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

final class AltPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Never let AppKit nudge an overlay "onto the screen": it shifted the overview below the
    /// menu-bar line on one display and left a strip uncovered on the other.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Creates the three floating panels and owns the key handling they share.
final class Panels {
    static let shared = Panels()

    /// The window switcher is `SwitcherController` (its own panel); Exposé is `ExposeController`.
    enum Mode { case overview, quickSwitch, setup }
    private(set) var mode: Mode?
    private var windows: [Mode: AltPanel] = [:]
    /// Overview runs one panel per display, so each screen keeps its own geometry.
    private var overviewPanels: [String: AltPanel] = [:]
    /// Overview panels playing their close animation; destroyed when it ends or by `closeAll`.
    private var fadingPanels: [AltPanel] = []
    private var monitor: Any?

    /// Our own bookkeeping, not `NSWindow.isVisible`: a panel at the screen-saver level can
    /// report false while it is still on screen, which made the toggle reopen instead of close.
    var isVisible: Bool { !windows.isEmpty || !overviewPanels.isEmpty }
    var isOverviewVisible: Bool { !overviewPanels.isEmpty }

    /// The display whose overview panel took the keyboard when it opened (the active display).
    private(set) var keyDisplayUUID: String?
    /// The app and window that were in front before a panel took the keyboard. A cancelled panel
    /// gives focus back to them; "Send the front window here" moves that window.
    private(set) var previousApp: NSRunningApplication?
    private(set) var previousFrontWindow: WindowInfo?
    /// A move that needs the real windows (a titlebar drag) hides the overview for its duration.
    private(set) var isPassThrough = false

    /// True while a shortcut is being held open (AltTab-style cycling).
    private(set) var isHolding = false
    private(set) var holdMode: Mode?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Our Escape for the native overlay: never "close my panel" (nor SwiftUI's cancel).
            if MissionControlOverlay.isSynthetic(event) { return nil }
            guard let self, self.isVisible, !self.isPassThrough, let mode = self.mode else { return event }
            return self.handle(event, mode: mode) ? nil : event
        }
    }

    // MARK: - Show

    /// Opens the overview if it is not already open. Safe to call repeatedly.
    func ensureOverview() {
        guard overviewPanels.isEmpty else { return }
        showOverview()
    }

    /// App Exposé: only the windows of the app in front, which is what the MX button asks for.
    func showAppExpose() {
        ExposeController.shared.toggle(.application(nil))
    }

    /// AltSpace's full-screen surfaces, for `closeOtherSurfaces(keeping:)`.
    enum Surface { case panels, expose, switcher, missionControl, launchpad }

    /// Only one of our surfaces at a time: whatever opens closes Exposé, the window switcher, the
    /// Mission Control surface and Launchpad (all but `keep`) instead of stacking on top of them.
    /// The overview/quick switch panels themselves are closed by `closeAllSurfaces`.
    func closeOtherSurfaces(keeping keep: Surface? = nil) {
        if keep != .expose, ExposeController.shared.isVisible { ExposeController.shared.close(animated: false) }
        if keep != .switcher, SwitcherController.shared.isActive { SwitcherController.shared.cancel() }
        if keep != .missionControl, MissionControlSurface.shared.isVisible { MissionControlSurface.shared.close() }
        if keep != .launchpad, LaunchpadSurface.shared.isVisible { LaunchpadSurface.shared.close() }
    }

    /// Every AltSpace surface — these panels included — except `keep`. For a surface that is about
    /// to open (e.g. `SwitcherController.start` passes `.switcher`).
    func closeAllSurfaces(keeping keep: Surface? = nil) {
        if keep != .panels, isVisible { closeAll(animated: false) }
        closeOtherSurfaces(keeping: keep)
    }

    /// Every surface closed as a cancel (nothing committed), keyboard handed back to whoever had
    /// it before ours took it — or, when no panel recorded that (Exposé, Launchpad…), to the next
    /// app macOS picks. Skipped if one of ours opened again in the meantime.
    func cancelAllSurfaces(focusAfter delay: TimeInterval = 0) {
        let app = previousApp
        closeAllSurfaces()
        let handBack = { [weak self] in
            guard !AltSpaceSurfaces.anyVisible else { return }
            self?.giveKeyboardBack(to: app, deactivateIfNone: true)
        }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: handBack)
        } else {
            handBack()
        }
    }

    /// Before a panel takes the keyboard: remember who had it.
    private func rememberFrontmost() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return }
        previousApp = front
        previousFrontWindow = CGS.shared.frontWindow(of: front.processIdentifier)
    }

    /// A panel was cancelled (Esc, a click outside, the toggle): give the keyboard back to the app
    /// that had it. Only when that app's window is still on screen — activating an app whose
    /// windows live on another Space would pull the person there.
    private func restorePreviousApp() {
        let app = previousApp
        previousApp = nil
        previousFrontWindow = nil
        giveKeyboardBack(to: app, deactivateIfNone: false)
    }

    private func giveKeyboardBack(to app: NSRunningApplication?, deactivateIfNone: Bool) {
        guard NSApp.isActive else { return }
        // Our own Settings window took the keyboard meanwhile: leave it there.
        if let key = NSApp.keyWindow, !(key is AltPanel), key.isVisible { return }
        guard let app, !app.isTerminated else {
            if deactivateIfNone { NSApp.deactivate() }
            return
        }
        if CGS.shared.frontWindow(of: app.processIdentifier) != nil {
            app.activate(from: NSRunningApplication.current, options: [])
        } else {
            NSApp.deactivate()
        }
    }

    /// Takes the overview off screen while a move drives the real window (titlebar drag, Space
    /// flip): the synthetic grab only lands when nothing of ours is above the window, even a
    /// click-through panel. Brought back exactly as it was — selection, filter and scroll position.
    func setOverviewPassThrough(_ on: Bool) {
        guard isPassThrough != on else { return }
        isPassThrough = on
        for panel in overviewPanels.values {
            panel.ignoresMouseEvents = on
            if on { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        }
        guard !on, !overviewPanels.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        (keyDisplayUUID.flatMap { overviewPanels[$0] } ?? overviewPanels.values.first)?.makeKeyAndOrderFront(nil)
    }

    func toggleOverview() {
        if !overviewPanels.isEmpty { cancelOverview(); return }
        showOverview()
    }

    /// Esc / click outside / toggle: close and hand the keyboard back. Not while a Space is being
    /// added or removed: the native Mission Control is up under the overview, and closing now would
    /// uncover it, abort the change and send a stray Esc to the app in front.
    func cancelOverview() {
        guard !SpaceLifecycle.shared.isBusy else { return }
        dismissOverview()
        MissionControlOverlay.shared.dismissNativeIfVisible()
    }

    /// Fades and scales the overview out (SwiftUI-driven, ~140 ms), then destroys its panels.
    /// The panels leave our bookkeeping immediately, so a toggle during the fade opens a fresh
    /// overview and `closeAll` still reaps the fading ones: no orphan can survive.
    /// A carry started from the overview ended on its destination with the window focused: the
    /// overview (already off screen) goes away without handing the keyboard back to the app that
    /// was in front when it opened.
    func finishOverviewAfterCarry() {
        previousApp = nil
        previousFrontWindow = nil
        closeAll(animated: false)
    }

    func dismissOverview() {
        guard !overviewPanels.isEmpty else { closeAll(); return }
        let fading = Array(overviewPanels.values)
        overviewPanels.removeAll()
        mode = nil
        isHolding = false
        holdMode = nil
        isPassThrough = false
        keyDisplayUUID = nil
        Thumbnails.shared.stopLive(owner: SpacesModel.liveOwner)
        SpacesModel.shared.setPolling(false)
        restorePreviousApp()
        fadingPanels.append(contentsOf: fading)
        fading.forEach { $0.ignoresMouseEvents = true }
        OverviewPresentation.shared.hide()
        HotkeyLog.write("dismissOverview: fading \(fading.count)")
        DispatchQueue.main.asyncAfter(deadline: .now() + OverviewPresentation.effectiveCloseDuration + 0.03) { [weak self] in
            self?.reap(fading)
        }
    }

    /// Destroys the faded panels only. Live previews were stopped at dismiss; an overview reopened
    /// during the fade owns them again and must keep them.
    private func reap(_ panels: [AltPanel]) {
        for panel in panels {
            guard let index = fadingPanels.firstIndex(where: { $0 === panel }) else { continue }
            fadingPanels.remove(at: index)
            Self.destroy(panel)
        }
    }

    private static func destroy(_ panel: AltPanel) {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// One surface per display. The grid groups Spaces by display, so a single window spanning
    /// two screens would lay every group out against the combined width and look wrong.
    private func showOverview() {
        let started = CACurrentMediaTime()
        let model = SpacesModel.shared
        // Read before anything of ours closes: an open surface's key panel names the active display.
        let activeUUID = model.activeDisplayUUID
        rememberFrontmost()
        let previous = (previousApp, previousFrontWindow)
        closeAll()
        closeOtherSurfaces()
        (previousApp, previousFrontWindow) = previous
        model.refresh()
        model.filter = ""
        model.selection = 0
        OverviewFeedback.shared.clear()
        model.liveTilePixels = 400
        // No Thumbnails.clear(): the warm cache is what lets the first frame carry real previews.
        mode = .overview
        let refreshed = CACurrentMediaTime()

        let native = UserDefaults.standard.bool(forKey: "Overview.nativeMode")
        let currentUUID = activeUUID ?? model.currentSpace?.displayUUID
        keyDisplayUUID = currentUUID
        var keyPanel: AltPanel?
        OverviewPresentation.shared.begin(at: started)

        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID else { continue }
            let panel = makePanel()
            overviewPanels[uuid] = panel
            panel.level = .screenSaver
            // Frame first, content second, and a hosting view that never resizes its window:
            // the SwiftUI ideal size must not move the panel off its screen.
            panel.setFrame(screen.frame, display: false)
            // The theme names the surface and this panel's screen (size factor, notch safe area);
            // the store is observable, so a settings change re-renders the open overview.
            let hosting = NSHostingView(rootView: OverviewView(displayUUID: uuid, nativeMode: native)
                .appearanceScope(.overview, nsScreen: screen)
                .environment(\.appearanceHostFrosts, true))
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = Self.frosted(hosting)
            panel.contentView?.wantsLayer = true
            // Dark/light window appearance follows the theme, live, for as long as the panel lives.
            AppearanceWindowStyler.apply(to: panel, surface: .overview, screen: screen)
            panel.setFrame(screen.frame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
            if panel.frame != screen.frame {
                HotkeyLog.write("showOverview: frame drift on \(screen.localizedName) \(panel.frame) != \(screen.frame), fixing")
                panel.setFrame(screen.frame, display: true)
            }
            if uuid == currentUUID { keyPanel = panel }
        }
        NSApp.activate(ignoringOtherApps: true)
        (keyPanel ?? overviewPanels.values.first)?.makeKeyAndOrderFront(nil)
        let frames = overviewPanels.map { uuid, panel in
            "\(uuid.prefix(8))=\(Int(panel.frame.minX)),\(Int(panel.frame.minY)) \(Int(panel.frame.width))x\(Int(panel.frame.height))"
        }.sorted().joined(separator: " ")
        HotkeyLog.write("showOverview: \(overviewPanels.count) panels refresh=\(Int((refreshed - started) * 1000))ms build=\(Int((CACurrentMediaTime() - refreshed) * 1000))ms \(frames)")
        model.setPolling(true)
        model.prefetchThumbnails()
    }

    /// Wraps a SwiftUI tree over a window-level frost. The effect view must be the window's own
    /// content so `behindWindow` samples the desktop; inside the hosting view it does not.
    private func frosted<Content: View>(_ view: Content) -> NSView {
        let frost = FrostView(material: .hudWindow, appearance: NSAppearance(named: .darkAqua))
        let hosting = NSHostingView(rootView: view
            .environment(\.appearanceHostFrosts, true))
        hosting.frame = frost.bounds
        hosting.autoresizingMask = [.width, .height]
        frost.wantsLayer = true
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        frost.addSubview(hosting)
        return frost
    }

    /// The window owns the blur: `NSVisualEffectView` inside an `NSHostingView` does not reliably
    /// sample the desktop, which is why the panels looked like flat transparent sheets.
    static func frosted(_ hosting: NSView) -> FrostView {
        let frost = FrostView(material: .hudWindow, appearance: NSAppearance(named: .darkAqua))
        frost.autoresizingMask = [.width, .height]
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = frost.bounds
        frost.addSubview(hosting)
        return frost
    }

    private func makePanel() -> AltPanel {
        let panel = AltPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.isReleasedWhenClosed = false
        return panel
    }

    func toggleQuickSwitch() {
        if windows[.quickSwitch] != nil { cancelPanel(); return }
        show(.quickSwitch, size: nil, level: .popUpMenu)
    }

    /// The quick switch / setup panel was cancelled: close it and give the keyboard back.
    private func cancelPanel() {
        // `closeAll` forgets the previous app: read it first.
        let app = previousApp
        closeAll()
        giveKeyboardBack(to: app, deactivateIfNone: false)
    }

    /// ⌥Tab pressed: open the panel, or step through it if it is already held open.
    func beginOrAdvanceHold(_ mode: Mode) {
        if isHolding {
            if holdMode == mode {
                advanceHold()
            } else {
                closeAll()
                beginOrAdvanceHold(mode)
            }
            return
        }
        switch mode {
        case .overview: showOverview()
        case .quickSwitch: present(.quickSwitch, size: nil)
        case .setup: present(.setup, size: NSSize(width: 460, height: 430))
        }
        isHolding = true
        holdMode = mode
    }

    private func advanceHold() {
        // The overview counts Spaces; the window switcher lives in its own controller.
        SpacesModel.shared.advanceSelection(by: 1)
    }

    /// The modifier was released: keep what is selected and act on it.
    func commitHold() {
        guard isHolding else { return }
        isHolding = false
        let mode = holdMode
        holdMode = nil
        guard let mode else { return }

        switch mode {
        case .overview:
            let visible = SpacesModel.shared.visibleSpaces
            let index = SpacesModel.shared.selection
            closeAll()
            if visible.indices.contains(index) { SpacesModel.shared.switchTo(visible[index]) }
        case .quickSwitch, .setup:
            closeAll()
        }
    }

    func cancelHold() {
        let wasOverview = holdMode == .overview
        isHolding = false
        holdMode = nil
        if wasOverview, isOverviewVisible { cancelOverview() } else { cancelPanel() }
    }

    func showSetup() {
        if let existing = windows[.setup] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        show(.setup, size: NSSize(width: 460, height: 430), level: .floating)
    }

    private func present(_ mode: Mode, size: NSSize?) {
        show(mode, size: size, level: .popUpMenu)
    }

    /// The quick switch and setup panels. The overview always goes through `showOverview()`.
    private func show(_ mode: Mode, size: NSSize?, level: NSWindow.Level) {
        guard mode != .overview else { showOverview(); return }
        let model = SpacesModel.shared
        let activeUUID = model.activeDisplayUUID
        if mode == .quickSwitch { rememberFrontmost() }
        let previous = (previousApp, previousFrontWindow)
        closeAll()
        closeOtherSurfaces()
        (previousApp, previousFrontWindow) = previous
        model.refresh()
        model.filter = ""
        model.selection = 0
        // No Thumbnails.clear(): wiping the warm cache made every surface open with ghosts.

        // Panels are created per show and destroyed on close: window levels above Mission
        // Control do not always survive a plain `orderOut`, and a stale panel is a frozen
        // screenshot stuck over the desktop.
        if let existing = windows.removeValue(forKey: mode) {
            existing.orderOut(nil)
            existing.contentView = nil
            existing.close()
        }
        let panel = AltPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        // We keep our own reference; letting AppKit release it on close double-frees.
        panel.isReleasedWhenClosed = false
        windows[mode] = panel

        let screen = NSScreen.screens.first { $0.displayUUID == (activeUUID ?? model.currentSpace?.displayUUID) } ?? NSScreen.main
        let screenFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var size = size

        switch mode {
        case .overview:
            return
        case .quickSwitch:
            panel.level = .popUpMenu
            // Themed: the view scopes itself to this screen; the panel grows with the text size
            // so eight rows always fit.
            let themeScreen = screen.map(AppearanceScreen.init)
            panel.contentView = Self.frosted(NSHostingView(
                rootView: QuickSwitchView(screen: themeScreen)
                    .environment(\.appearanceHostFrosts, true)))
            size = QuickSwitchView.idealSize(for: AppearanceStore.shared.surface(.quickSwitch,
                                                                                screen: themeScreen ?? .reference))
        case .setup:
            // Setup is an app window, not an overlay: it keeps the fixed chrome (no theme scope).
            panel.level = .floating
            panel.contentView = NSHostingView(rootView: SetupView(openOverview: { [weak self] in
                self?.closeAll()
                self?.toggleOverview()
            }, close: { [weak self] in
                self?.closeAll()
            }))
        }

        var resolved = size ?? NSSize(width: 500, height: 400)
        // Setup carries a variable number of rows: measure the content instead of
        // guessing a height that ends up cutting the buttons off.
        if mode == .setup, let hosting = panel.contentView {
            let fit = hosting.fittingSize
            resolved = NSSize(width: max(460, min(fit.width, 560)),
                              height: min(fit.height, screenFrame.height - 120))
        }
        let frame = NSRect(x: screenFrame.midX - resolved.width / 2,
                           y: screenFrame.midY - resolved.height / 2 + screenFrame.height * 0.06,
                           width: resolved.width, height: resolved.height)
        panel.setFrame(frame, display: true)
        panel.contentView?.wantsLayer = true
        panel.contentView?.autoresizingMask = [.width, .height]
        if mode == .quickSwitch {
            // Appearance, shadow and the theme's corner radius, kept in sync while it is open.
            AppearanceWindowStyler.apply(to: panel, surface: .quickSwitch, screen: screen, roundCorners: true)
        } else {
            panel.contentView?.layer?.cornerRadius = Design.panelRadius
            panel.contentView?.layer?.masksToBounds = true
        }

        panel.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.mode = mode

        if HotKeys.shared.isTrusted == false { HotKeys.shared.requestAccess() }
    }

    func closeAll(animated: Bool = true) {
        // Panels are ordered out immediately. Window-level alpha animations on borderless
        // accessory-app windows proved unreliable (they left panels on screen), and the
        // SpaceTransition overlay already carries the animation that matters.
        _ = animated
        // Every panel we own, visible or not: `isVisible` lies above the screen-saver level and
        // a panel skipped here is an orphan frozen over the desktop.
        let visible = Array(windows.values) + Array(overviewPanels.values) + fadingPanels
        fadingPanels.removeAll()
        overviewPanels.removeAll()
        mode = nil
        isHolding = false
        holdMode = nil
        isPassThrough = false
        keyDisplayUUID = nil
        previousApp = nil
        previousFrontWindow = nil
        HotkeyLog.write("closeAll: \(visible.count) visible, \(overviewPanels.count) overview after clear")
        Thumbnails.shared.stopLive(owner: SpacesModel.liveOwner)
        SpacesModel.shared.setPolling(false)
        visible.forEach { panel in
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        windows.removeAll()
    }

    // MARK: - Keys

    private func handle(_ event: NSEvent, mode: Mode) -> Bool {
        let model = SpacesModel.shared
        if mode == .overview {
            return OverviewKeyboard.handle(event, close: { [weak self] in self?.cancelOverview() })
        }
        switch event.keyCode {
        case 53: // esc
            cancelPanel()
            // If we opened on top of Mission Control, leaving it open underneath would look
            // like the panel vanished into a frozen screen.
            MissionControlOverlay.shared.dismissNativeIfVisible()
            return true
        case 36, 76: // return / enter (the quick switch's field submits itself)
            return false
        case 48: // tab
            step(by: event.modifierFlags.contains(.shift) ? -1 : 1, mode: mode)
            return true
        case 125: // down
            step(by: 1, mode: mode)
            return true
        case 126: // up
            step(by: -1, mode: mode)
            return true
        case 123 where model.filter.isEmpty: // left
            step(by: -1, mode: mode)
            return true
        case 124 where model.filter.isEmpty: // right
            step(by: 1, mode: mode)
            return true
        default:
            return false
        }
    }

    private func step(by delta: Int, mode: Mode) {
        let model = SpacesModel.shared
        let count: Int
        switch mode {
        case .overview, .setup: count = model.visibleSpaces.count
        case .quickSwitch: count = min(QuickSwitchView.maxRows, model.rankedSpaces(for: model.filter).count)
        }
        guard count > 0 else { return }
        model.advanceSelection(by: delta, count: count)
    }
}
