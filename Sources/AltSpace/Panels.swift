import SwiftUI
import AppKit

final class AltPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Creates the three floating panels and owns the key handling they share.
final class Panels {
    static let shared = Panels()

    enum Mode { case overview, quickSwitch, switcher }
    private(set) var mode: Mode?
    private var windows: [Mode: AltPanel] = [:]
    private var monitor: Any?

    var isVisible: Bool { windows.values.contains { $0.isVisible } }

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

    func toggleSwitcher() {
        if windows[.switcher]?.isVisible == true { closeAll(); return }
        show(.switcher, size: NSSize(width: 940, height: 600), level: .popUpMenu)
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
        }

        var frame: NSRect
        if mode == .overview {
            frame = screenFrame
        } else {
            let size = size ?? NSSize(width: 500, height: 400)
            frame = NSRect(x: screenFrame.midX - size.width / 2,
                           y: screenFrame.midY - size.height / 2 + screenFrame.height * 0.12,
                           width: size.width, height: size.height)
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
        case .overview, .quickSwitch: count = model.visibleSpaces.count
        case .switcher: count = model.filteredWindows().count
        }
        guard count > 0 else { return }
        model.selection = min(max(0, model.selection + delta), count - 1)
    }
}
