// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The real Settings window: one normal, resizable macOS window that is created once and
/// reused. The menu bar only has to call `SettingsWindow.shared.show()`.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    static let selectSection = Notification.Name("altspace.settings.selectSection")

    /// Bring the window forward, creating it on first use. `section` is a page id such as
    /// "environments", "launchpad", "windows" or "permissions" (old ids such as "layout" still
    /// resolve, see `SettingsSection.resolve`); nil keeps the page that was open.
    func show(section: String? = nil) {
        let window = self.window ?? makeWindow()
        if let section {
            // After the hosting view exists, so a freshly made window also switches.
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.selectSection, object: section)
            }
        }
        if !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // Activation is cooperative: from a deep link or a refused second launch there is no
        // event of ours behind it and macOS may keep the other app active. Still bring the
        // window on top of it, so the request visibly lands; a click then makes it key.
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let window = SettingsNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "AltSpace Settings")
        // Like System Settings: a unified toolbar row holds the traffic lights over the sidebar and
        // the page title over the content (drawn by SettingsView), so the title text is hidden.
        let toolbar = NSToolbar(identifier: "altspace.settings.toolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.identifier = NSUserInterfaceItemIdentifier("altspace.settings")
        window.minSize = NSSize(width: 700, height: 520)
        window.backgroundColor = .windowBackgroundColor
        window.setFrameAutosaveName("AltSpaceSettings")
        window.delegate = self

        let hosting = NSHostingView(rootView: SettingsView())
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        if !window.setFrameUsingName("AltSpaceSettings") {
            window.setContentSize(NSSize(width: 760, height: 560))
            window.center()
        }

        self.window = window
        return window
    }
}

/// Key equivalents an accessory app has no main menu for: ⌘W closes, ⌘M minimizes, ⌘1…⌘9
/// pick the first nine pages in sidebar order, and the Edit commands (⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z)
/// reach the focused text field. ⌘, and ⌘Q are handled app-wide by `AppCommands`.
private final class SettingsNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        if flags == [.command, .shift], key == "z" {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self) || super.performKeyEquivalent(with: event)
        }
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        let edit: [String: Selector] = [
            "x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)),
            "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:)),
            "z": Selector(("undo:")),
        ]
        if let action = edit[key], NSApp.sendAction(action, to: nil, from: self) {
            return true
        }
        switch key {
        case "w":
            performClose(nil)
            return true
        case "m":
            miniaturize(nil)
            return true
        default:
            if let digit = Int(key), (1...9).contains(digit), digit <= SettingsSection.keyboardOrder.count {
                NotificationCenter.default.post(name: SettingsWindow.selectSection,
                                                object: SettingsSection.keyboardOrder[digit - 1].rawValue)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}
