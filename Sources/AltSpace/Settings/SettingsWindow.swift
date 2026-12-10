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
    /// "environments" or "windows"; nil keeps the page that was open.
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
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "AltSpace Settings"
        // The sidebar carries the title; the traffic lights sit over the glass like System Settings.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.identifier = NSUserInterfaceItemIdentifier("altspace.settings")
        window.minSize = NSSize(width: 700, height: 520)
        window.backgroundColor = .windowBackgroundColor
        window.delegate = self

        let hosting = NSHostingView(rootView: SettingsView())
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.setContentSize(NSSize(width: 760, height: 560))
        window.center()

        self.window = window
        return window
    }
}
