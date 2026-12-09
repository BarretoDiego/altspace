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
    private var monitor: Any?

    var isVisible: Bool { windows.values.contains { $0.isVisible } }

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

    func toggleOverview() {
        if windows[.overview]?.isVisible == true { closeAll(); return }
        show(.overview, size: nil, level: .screenSaver)
    }

    func toggleQuickSwitch() {
        if windows[.quickSwitch]?.isVisible == true { closeAll(); return }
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
        case .overview: present(.overview, size: nil)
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
        guard let mode, let panel = windows[mode], panel.isVisible else { return }

        switch mode {
        case .overview:
            let visible = SpacesModel.shared.visibleSpaces
            let index = SpacesModel.shared.selection
            panel.orderOut(nil)
            self.mode = nil
            if visible.indices.contains(index) { SpacesModel.shared.switchTo(visible[index]) }
        case .switcher:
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
        if windows[.setup]?.isVisible == true {
            windows[.setup]?.makeKeyAndOrderFront(nil)
            return
        }
        show(.setup, size: NSSize(width: 460, height: 430), level: .floating)
    }

    func toggleSwitcher() {
        if windows[.switcher]?.isVisible == true { closeAll(); return }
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

        let panel: AltPanel
        if let existing = windows[mode] {
            panel = existing
        } else {
            panel = AltPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovableByWindowBackground = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.animationBehavior = .utilityWindow
            windows[mode] = panel
        }

        let screen = NSScreen.screens.first { $0.displayUUID == model.currentSpace?.displayUUID } ?? NSScreen.main
        let screenFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        switch mode {
        case .overview:
            panel.level = .screenSaver
            panel.contentView = NSHostingView(rootView: OverviewView())
        case .quickSwitch:
            panel.level = .popUpMenu
            panel.contentView = NSHostingView(rootView: QuickSwitchView())
        case .switcher:
            panel.level = .popUpMenu
            panel.contentView = NSHostingView(rootView: WindowSwitcherView())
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
            frame = screenFrame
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

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.mode = mode

        if HotKeys.shared.isTrusted == false { HotKeys.shared.requestAccess() }
        if mode == .overview { SpacesModel.shared.prefetchThumbnails() }
    }

    func closeAll() {
        for panel in windows.values where panel.isVisible {
            panel.orderOut(nil)
        }
        mode = nil
        isHolding = false
        holdMode = nil
    }

    // MARK: - Keys

    private func handle(_ event: NSEvent, mode: Mode) -> Bool {
        let model = SpacesModel.shared
        switch event.keyCode {
        case 53: // esc
            closeAll()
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
