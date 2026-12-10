// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// A Launchpad for macOS 27+, where Apple's Dock no longer offers one: every installed app on
/// fixed pages with folders, reordering, search and hide/show.
///
/// Public API (main thread):
///   `LaunchpadSurface.shared.toggle()` — shortcut / menu entry / `altspace://launchpad`
///   `LaunchpadSurface.shared.show()`   — idempotent, safe to call from a detector
///   `LaunchpadSurface.shared.close()`
///   `LaunchpadSurface.shared.onOpenSettings` — wired by the app to
///       `SettingsWindow.shared.show(section: "launchpad")` (the page is `LaunchpadSettingsView`)
///
/// One borderless `NSPanel` on the screen under the pointer, created on show and destroyed on
/// close, exactly like `MissionControlSurface`. The window owns the frost: `Panels.frosted(hosting)`
/// is reused because an `NSVisualEffectView` inside the hosting view does not sample the desktop.
final class LaunchpadSurface {
    static let shared = LaunchpadSurface()

    /// Called by "Launchpad Settings…" (options menu, ⌘,). The lead wires this to the Settings window.
    var onOpenSettings: (() -> Void)?

    /// Same module flag every other feature uses. Off = the shortcut is not registered by the app;
    /// `show()` still refuses, so a stale deep link cannot open a surface the person switched off.
    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "modules.launchpad.enabled") as? Bool ?? true
    }

    /// Internal on purpose: the settings page and the snapshot harness use it. Nothing else should
    /// touch the layout directly.
    let model = LaunchpadModel()

    private final class LaunchpadPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        /// A full-screen overlay must sit exactly on its screen; AppKit must not "adjust" it.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private var panel: LaunchpadPanel?
    private var monitors: [Any] = []

    /// Our own bookkeeping: `NSWindow.isVisible` is unreliable at the screen-saver level.
    var isVisible: Bool { panel != nil }

    private init() {}

    // MARK: - Show / close

    func toggle() {
        if isVisible { close() } else { show() }
    }

    /// `takeKeyboard: false` draws it at once but leaves the keyboard where it is, for the moment a
    /// native Apps panel is still being closed with Escape (`MissionControlOverlay`); that caller
    /// then hands the keyboard over with `takeKeyboard()`.
    func show(takeKeyboard: Bool = true) {
        guard panel == nil else { return }
        guard isEnabled else {
            HotkeyLog.write("launchpad: ignored — module is off")
            return
        }

        // One full-screen surface at a time; stacking would fight over Esc and the keyboard.
        if Panels.shared.isVisible { Panels.shared.closeAll(animated: false) }
        if MissionControlSurface.shared.isVisible { MissionControlSurface.shared.close() }
        if ExposeController.shared.isVisible { ExposeController.shared.close(animated: false) }
        if SwitcherController.shared.isActive { SwitcherController.shared.cancel() }

        guard let screen = presentationScreen() else {
            HotkeyLog.write("launchpad: no screen")
            return
        }
        let frame = screen.frame
        // The same numbers the view computes, set before the first frame so pages never jump.
        let style = AppearanceStore.shared.surface(.overview, screen: AppearanceScreen(screen))
        let metrics = LaunchpadGridMetrics.make(for: frame.size, density: model.density, style: style)
        model.configure(metrics, backingScale: screen.backingScaleFactor)
        model.prepareForPresentation()
        model.refreshCatalog()

        let panel = LaunchpadPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.level = Self.panelLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        // We keep the reference; letting AppKit release it on close double-frees.
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.setFrame(frame, display: false)
        self.panel = panel

        let root = LaunchpadView(model: model, actions: actions)
            .appearanceScope(.overview, nsScreen: screen)
            .environment(\.appearanceHostFrosts, true)
        let hosting = NSHostingView(rootView: root)
        // The SwiftUI ideal size must never move the panel off its screen.
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = Panels.frosted(hosting)
        panel.contentView?.wantsLayer = true
        panel.contentView?.autoresizingMask = [.width, .height]
        // Dark/light window appearance follows the theme for as long as the panel lives.
        AppearanceWindowStyler.apply(to: panel, surface: .overview, screen: screen)

        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        if takeKeyboard {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        if panel.frame != frame {
            HotkeyLog.write("launchpad: frame drift \(panel.frame) != \(frame), fixing")
            panel.setFrame(frame, display: true)
        }
        // Lay the SwiftUI tree out now and put the caret in the search field synchronously, so
        // the keys typed right after the shortcut are not lost while SwiftUI settles its focus.
        hosting.layoutSubtreeIfNeeded()
        if takeKeyboard { focusSearchField() }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = style.motion.duration(0.16)
            panel.animator().alphaValue = 1
        }

        installMonitors()
        HotkeyLog.write("launchpad: open screen=\(screen.localizedName) "
                        + "grid=\(metrics.columns)x\(metrics.rows) icon=\(Int(metrics.iconSize)) "
                        + "apps=\(model.apps.count)")
    }

    /// The second half of `show(takeKeyboard: false)`. Does nothing once it was closed.
    func takeKeyboard() {
        guard let panel, !panel.isKeyWindow else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        focusSearchField()
    }

    func close() {
        guard let panel else { return }
        removeMonitors()

        model.endDrag()
        model.cancelRename()
        model.query = ""

        // Forget the panel now: a reopen during the fade builds a fresh one.
        self.panel = nil
        let duration = AppearanceStore.shared.surface(.overview).motion.duration(0.14)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        })

        // If we opened on top of the native Mission Control, leaving it behind would look like the
        // Launchpad vanished into a frozen screen.
        MissionControlOverlay.shared.dismissNativeIfVisible()
        HotkeyLog.write("launchpad: closed")
    }

    // MARK: - Screen

    private func presentationScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// The drag image lives at `.screenSaver` (1000). A panel exactly there is treated as part of
    /// the drag and never receives `draggingEntered`, so drops silently do nothing. 500 is above
    /// Mission Control (19), the Dock (20) and the menu bar (24) and below the drag image.
    static let panelLevel = NSWindow.Level(rawValue: 500)

    // MARK: - Actions

    private var actions: LaunchpadActions {
        LaunchpadActions(
            open: { [weak self] app, keepOpen in self?.open(app, keepOpen: keepOpen) },
            close: { [weak self] in self?.close() },
            openSettings: { [weak self] in self?.openSettings() }
        )
    }

    /// Clicking an app or pressing ↩ launches it and closes the Launchpad; ⌘↩ leaves it open.
    private func open(_ app: LaunchpadApp, keepOpen: Bool) {
        if !keepOpen { close() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: configuration) { [app] _, error in
            guard let error else { return }
            HotkeyLog.write("launchpad: open \(app.bundleID) failed: \(error.localizedDescription)")
        }
    }

    private func openSettings() {
        close()
        guard let onOpenSettings else {
            HotkeyLog.write("launchpad: settings requested but onOpenSettings is not wired")
            return
        }
        onOpenSettings()
    }

    // MARK: - Focus

    /// The SwiftUI search field's AppKit text field, found by its placeholder.
    private func searchField() -> NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
            let placeholders: Set<String> = ["Search apps", String(localized: "Search apps")]
            if let field = view as? NSTextField, field.isEditable,
               placeholders.contains(field.placeholderString ?? "")
                || placeholders.contains(field.placeholderAttributedString?.string ?? "") {
                return field
            }
            for subview in view.subviews {
                if let found = find(subview) { return found }
            }
            return nil
        }
        return panel?.contentView.flatMap(find)
    }

    /// Makes the search field first responder with the caret at the end (AppKit would otherwise
    /// select everything, and the next key would replace what was already typed).
    @discardableResult
    private func focusSearchField() -> Bool {
        guard let panel, let field = searchField() else { return false }
        if let editor = field.currentEditor(), panel.firstResponder === editor { return true }
        guard panel.makeFirstResponder(field) else { return false }
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        }
        return true
    }

    // MARK: - Monitors

    private func installMonitors() {
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if MissionControlOverlay.isSynthetic(event) { return nil }
            guard let self, self.isVisible, event.window === self.panel else { return event }
            return self.handleKey(event) ? nil : event
        }) { monitors.append(keys) }

        // Wheel and trackpad page the grid (the model leaves search/folder scrolling alone).
        if let wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard let self, self.isVisible, event.window === self.panel else { return event }
            return self.model.handleScroll(event) ? nil : event
        }) { monitors.append(wheel) }

        // A click in another of our windows (Settings, the status item) closes the Launchpad.
        // Menus track their own events and never reach this monitor.
        if let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            guard let self, self.isVisible, let window = event.window, window !== self.panel,
                  !String(describing: type(of: window)).contains("Menu") else { return event }
            self.close()
            return event
        }) { monitors.append(clicks) }

        // A click on another display (or in another app) never reaches our window: close too.
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            guard let self, self.isVisible, !self.model.isDragging else { return }
            self.close()
        }) { monitors.append(outside) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    // MARK: - Keyboard

    private enum Key {
        static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        static let pageUp: UInt16 = 116, pageDown: UInt16 = 121, home: UInt16 = 115, end: UInt16 = 119
        static let comma: UInt16 = 43
    }

    /// True = consumed. Only the keys the Launchpad owns; everything else reaches the search field.
    /// The footer hint names exactly these keys.
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])

        // The folder name field owns typing, but Esc and ↩ are ours.
        if model.isRenaming {
            switch event.keyCode {
            case Key.escape: model.cancelRename(); return true
            case Key.returnKey, Key.enter: model.commitRename(); return true
            default: return false
            }
        }

        switch event.keyCode {
        case Key.escape:
            // Innermost first: the folder, then the search, then the Launchpad.
            if model.openFolderID != nil {
                model.closeFolder()
            } else if !model.query.isEmpty {
                model.clearQuery()
            } else {
                close()
            }
            return true

        case Key.returnKey, Key.enter:
            if case .openApp(let app) = model.activateSelection() {
                open(app, keepOpen: flags.contains(.command))
            }
            return true

        case Key.left, Key.right:
            let direction = event.keyCode == Key.left ? -1 : 1
            if flags.contains(.command) {
                model.turnPage(direction)
            } else {
                model.moveHorizontally(direction)
            }
            return true
        case Key.up:
            model.moveVertically(-1)
            return true
        case Key.down:
            model.moveVertically(1)
            return true
        case Key.pageUp:
            model.turnPage(-1)
            return true
        case Key.pageDown:
            model.turnPage(1)
            return true
        case Key.home, Key.end:
            model.goToFirstOrLastPage(last: event.keyCode == Key.end)
            return true
        case Key.comma where flags == .command:
            openSettings()
            return true
        default:
            break
        }

        // Typing before SwiftUI focused the field (or after a click moved focus away): put the
        // caret in the search field and let this very key land there.
        if flags.isDisjoint(with: [.command, .control]),
           let characters = event.characters, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }),
           !(panel?.firstResponder is NSTextView) {
            if !focusSearchField() {
                // The field is not in the tree yet: keep the key instead of dropping it.
                model.query += characters
                return true
            }
        }
        return false
    }
}
