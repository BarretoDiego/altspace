import SwiftUI
import AppKit

final class AltPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Creates the three floating panels and owns the key handling they share.
final class Panels {
    static let shared = Panels()

    enum Mode { case overview, quickSwitch, switcher, setup }
    private(set) var mode: Mode?
    private var windows: [Mode: AltPanel] = [:]
    /// Overview runs one panel per display, so each screen keeps its own geometry.
    private var overviewPanels: [String: AltPanel] = [:]
    private var switcherAppFilter: pid_t?
    private var monitor: Any?

    /// Our own bookkeeping, not `NSWindow.isVisible`: a panel at the screen-saver level can
    /// report false while it is still on screen, which made the toggle reopen instead of close.
    var isVisible: Bool { !windows.isEmpty || !overviewPanels.isEmpty }

    /// True while a shortcut is being held open (AltTab-style cycling).
    private(set) var isHolding = false
    private(set) var holdMode: Mode?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, let mode = self.mode else { return event }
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
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        showSwitcher(appFilter: pid)
    }

    func toggleOverview() {
        if !overviewPanels.isEmpty { closeAll(); return }
        showOverview()
    }

    /// One surface per display. The grid groups Spaces by display, so a single window spanning
    /// two screens would lay every group out against the combined width and look wrong.
    private func showOverview() {
        closeAll()
        let model = SpacesModel.shared
        model.refresh()
        model.filter = ""
        model.selection = 0
        Thumbnails.shared.clear()
        mode = .overview

        let native = UserDefaults.standard.bool(forKey: "Overview.nativeMode")
        let currentUUID = model.currentSpace?.displayUUID
        var keyPanel: AltPanel?

        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID else { continue }
            let panel = makePanel()
            overviewPanels[uuid] = panel
            panel.level = .screenSaver
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.contentView = NSHostingView(rootView: OverviewView(displayUUID: uuid, nativeMode: native))
            panel.contentView?.wantsLayer = true
            panel.setFrame(screen.frame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
            if uuid == currentUUID { keyPanel = panel }
        }
        NSApp.activate(ignoringOtherApps: true)
        (keyPanel ?? overviewPanels.values.first)?.makeKeyAndOrderFront(nil)
        HotkeyLog.write("showOverview: \(overviewPanels.count) panels")
        model.prefetchThumbnails()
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
        if windows[.quickSwitch] != nil { closeAll(); return }
        show(.quickSwitch, size: NSSize(width: 460, height: 380), level: .popUpMenu)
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
        case .switcher: present(.switcher, size: NSSize(width: 940, height: 600))
        case .quickSwitch: present(.quickSwitch, size: NSSize(width: 460, height: 380))
        case .setup: present(.setup, size: NSSize(width: 460, height: 430))
        }
        isHolding = true
        holdMode = mode
    }

    private func advanceHold() {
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
        case .switcher:
            guard let panel = windows[mode] else { closeAll(); return }
            let rows = SpacesModel.shared.filteredWindows()
            let index = SpacesModel.shared.selection
            panel.orderOut(nil)
            self.mode = nil
            if rows.indices.contains(index) { SpacesModel.shared.focus(rows[index]) }
        case .quickSwitch, .setup:
            closeAll()
        }
    }

    func cancelHold() {
        isHolding = false
        holdMode = nil
        closeAll()
    }

    func showSetup() {
        if let existing = windows[.setup] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        show(.setup, size: NSSize(width: 460, height: 430), level: .floating)
    }

    func toggleSwitcher() {
        if windows[.switcher] != nil { closeAll(); return }
        showSwitcher(appFilter: nil)
    }

    private func showSwitcher(appFilter: pid_t?) {
        switcherAppFilter = appFilter
        show(.switcher, size: NSSize(width: 940, height: 600), level: .popUpMenu)
    }

    private func present(_ mode: Mode, size: NSSize?) {
        let level: NSWindow.Level = mode == .overview ? .screenSaver : .popUpMenu
        show(mode, size: size, level: level)
    }

    private func show(_ mode: Mode, size: NSSize?, level: NSWindow.Level) {
        closeAll()
        let model = SpacesModel.shared
        model.refresh()
        model.filter = ""
        model.selection = 0
        Thumbnails.shared.clear()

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

        let screen = NSScreen.screens.first { $0.displayUUID == model.currentSpace?.displayUUID } ?? NSScreen.main
        let screenFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Overlays sit over live content: a light scrim washes out previews and text. Keep the
        // app's dark glass identity regardless of the system appearance, like Mission Control.
        // Set on every show, because panels are reused.
        if mode != .setup {
            panel.appearance = NSAppearance(named: .darkAqua)
        }

        switch mode {
        case .overview:
            panel.level = .screenSaver
            panel.contentView = NSHostingView(rootView: OverviewView())
        case .quickSwitch:
            panel.level = .popUpMenu
            panel.contentView = NSHostingView(rootView: QuickSwitchView())
        case .switcher:
            panel.level = .popUpMenu
            panel.contentView = NSHostingView(rootView: WindowSwitcherView(appFilter: switcherAppFilter))
        case .setup:
            panel.level = .floating
            panel.contentView = NSHostingView(rootView: SetupView(openOverview: { [weak self] in
                self?.closeAll()
                self?.toggleOverview()
            }, close: { [weak self] in
                self?.closeAll()
            }))
        }

        var frame: NSRect
        if mode == .overview {
            let native = UserDefaults.standard.bool(forKey: "Overview.nativeMode")
            if native {
                // Native style is a per-display experience, like Mission Control: one strip and
                // one big preview on the display you are looking at.
                frame = screenFrame
            } else {
                // The grid groups Spaces per display, so it covers every screen at once.
                frame = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
                if frame.isNull { frame = screenFrame }
            }
        } else {
            var resolved = size ?? NSSize(width: 500, height: 400)
            // Setup carries a variable number of rows: measure the content instead of
            // guessing a height that ends up cutting the buttons off.
            if mode == .setup, let hosting = panel.contentView {
                let fit = hosting.fittingSize
                resolved = NSSize(width: max(460, min(fit.width, 560)),
                                  height: min(fit.height, screenFrame.height - 120))
            }
            frame = NSRect(x: screenFrame.midX - resolved.width / 2,
                           y: screenFrame.midY - resolved.height / 2 + screenFrame.height * 0.06,
                           width: resolved.width, height: resolved.height)
        }
        panel.setFrame(frame, display: true)
        panel.contentView?.wantsLayer = true
        panel.contentView?.autoresizingMask = [.width, .height]
        panel.contentView?.layer?.cornerRadius = mode == .overview ? 0 : Design.panelRadius
        panel.contentView?.layer?.masksToBounds = true

        panel.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.mode = mode

        if HotKeys.shared.isTrusted == false { HotKeys.shared.requestAccess() }
        if mode == .overview { SpacesModel.shared.prefetchThumbnails() }
    }

    func closeAll(animated: Bool = true) {
        // Panels are ordered out immediately. Window-level alpha animations on borderless
        // accessory-app windows proved unreliable (they left panels on screen), and the
        // SpaceTransition overlay already carries the animation that matters.
        _ = animated
        let visible = windows.values.filter { $0.isVisible } + overviewPanels.values.filter { $0.isVisible }
        overviewPanels.removeAll()
        mode = nil
        isHolding = false
        holdMode = nil
        HotkeyLog.write("closeAll: \(visible.count) visible, \(overviewPanels.count) overview after clear")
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
        switch event.keyCode {
        case 53: // esc
            closeAll()
            // If we opened on top of Mission Control, leaving it open underneath would look
            // like the panel vanished into a frozen screen.
            MissionControlOverlay.shared.dismissNativeIfVisible()
            return true
        case 36, 76: // return / enter
            if mode == .overview {
                let visible = model.visibleSpaces
                if visible.indices.contains(model.selection) { model.switchTo(visible[model.selection]) }
                return true
            }
            if mode == .switcher {
                let rows = model.filteredWindows()
                if rows.indices.contains(model.selection) { model.focus(rows[model.selection]) }
                return true
            }
            return false
        case 48: // tab
            step(by: event.modifierFlags.contains(.shift) ? -1 : 1, mode: mode)
            return true
        case 125: // down
            step(by: mode == .switcher ? 4 : 1, mode: mode)
            return true
        case 126: // up
            step(by: mode == .switcher ? -4 : -1, mode: mode)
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
        case .overview, .quickSwitch, .setup: count = model.visibleSpaces.count
        case .switcher: count = model.filteredWindows().count
        }
        guard count > 0 else { return }
        model.selection = min(max(0, model.selection + delta), count - 1)
    }
}
