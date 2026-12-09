import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var retryTimer: Timer?
    private let model = SpacesModel.shared
    private let store = Store.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setUpStatusItem()
        registerHotKeys()

        if !HotKeys.shared.isTrusted {
            HotKeys.shared.requestAccess()
            // A tap can only be installed once Accessibility is granted.
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard HotKeys.shared.isTrusted else { return }
                self?.registerHotKeys()
                self?.retryTimer?.invalidate()
                self?.retryTimer = nil
            }
        }
        observeSpaceChanges()

        // Previews need Screen Recording; ask lazily from the overview instead of at launch,
        // because requesting it up front makes the WindowServer refuse the no-permission capture path.

        // Development hook: open a panel straight away so the layout can be checked.
        let arguments = CommandLine.arguments
        if arguments.contains("--overview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Panels.shared.toggleOverview() }
        } else if arguments.contains("--switcher") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Panels.shared.toggleSwitcher() }
        } else if arguments.contains("--quick") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Panels.shared.toggleQuickSwitch() }
        }
    }

    // MARK: - Status item

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button, let space = model.currentSpace else { return }
        button.title = " " + store.name(for: space)
        button.font = .systemFont(ofSize: 11, weight: .medium)
        if let image = NSImage(systemSymbolName: store.symbol(for: space), accessibilityDescription: nil) {
            image.isTemplate = true
            button.image = image
        }
    }

    private func observeSpaceChanges() {
        NotificationCenter.default.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.model.refresh()
            self?.updateStatusButton()
            self?.refreshMenuTitle()
        }
    }

    private var menu: NSMenu? { statusItem.menu }

    private func refreshMenuTitle() {
        menu?.items.first?.title = "AltSpace"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refresh()
        updateStatusButton()
        menu.removeAllItems()

        if let current = model.currentSpace {
            let header = NSMenuItem(title: "On \(store.name(for: current))", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
        }

        for display in model.displays {
            if model.displays.count > 1 {
                let header = NSMenuItem(title: display.name, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            for space in model.spaces where space.displayUUID == display.uuid {
                let item = NSMenuItem(title: "\(space.number)  \(store.name(for: space))",
                                      action: #selector(switchToSpace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = space
                item.image = NSImage(systemSymbolName: store.symbol(for: space), accessibilityDescription: nil)
                item.state = space.id == display.currentSpaceID ? .on : .off
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        add(menu, "Overview", "⌥Tab", #selector(showOverview))
        add(menu, "Quick switch", "⌃Space", #selector(showQuickSwitch))
        add(menu, "All windows", "⌃⌥F", #selector(showSwitcher))
        menu.addItem(.separator())

        if let current = model.currentSpace {
            let rename = NSMenuItem(title: "Rename “\(store.name(for: current))”…", action: #selector(renameCurrent), keyEquivalent: "")
            rename.target = self
            menu.addItem(rename)
        }

        let permissions = NSMenuItem(title: HotKeys.shared.isTrusted ? "Permissions granted" : "Grant permissions…",
                                     action: #selector(openPermissions), keyEquivalent: "")
        permissions.target = self
        permissions.isEnabled = !HotKeys.shared.isTrusted
        menu.addItem(permissions)

        let quit = NSMenuItem(title: "Quit AltSpace", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func add(_ menu: NSMenu, _ title: String, _ shortcut: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.title = "\(title)   \(shortcut)"
        menu.addItem(item)
    }

    // MARK: - Actions

    @objc private func switchToSpace(_ sender: NSMenuItem) {
        guard let space = sender.representedObject as? SpaceRef else { return }
        model.switchTo(space)
        updateStatusButton()
    }

    @objc private func showOverview() { Panels.shared.toggleOverview() }
    @objc private func showQuickSwitch() { Panels.shared.toggleQuickSwitch() }
    @objc private func showSwitcher() { Panels.shared.toggleSwitcher() }

    @objc private func renameCurrent() {
        guard let current = model.currentSpace else { return }
        let alert = NSAlert()
        alert.messageText = "Rename this Space"
        alert.informativeText = "The name shows in the menu bar, the overview and the switcher."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = store.name(for: current)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.rename(current, to: field.stringValue)
            updateStatusButton()
        }
    }

    @objc private func openPermissions() {
        HotKeys.shared.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Hot keys

    private func registerHotKeys() {
        var bindings: [HotKeys.Binding] = []

        bindings.append(.init(keyCode: Keys.tab, flags: [.maskAlternate], id: "overview") {
            Panels.shared.toggleOverview()
        })
        bindings.append(.init(keyCode: Keys.space, flags: [.maskControl], id: "quickSwitch") {
            Panels.shared.toggleQuickSwitch()
        })
        bindings.append(.init(keyCode: Keys.o, flags: [.maskControl, .maskAlternate], id: "overview2") {
            Panels.shared.toggleOverview()
        })
        bindings.append(.init(keyCode: Keys.f, flags: [.maskControl, .maskAlternate], id: "find") {
            Panels.shared.toggleSwitcher()
        })

        for (offset, keyCode) in Keys.digits.enumerated() {
            let number = offset + 1
            bindings.append(.init(keyCode: keyCode, flags: [.maskControl, .maskAlternate], id: "jump\(number)") { [weak self] in
                self?.model.switchTo(number: number)
                self?.updateStatusButton()
            })
            bindings.append(.init(keyCode: keyCode, flags: [.maskControl, .maskAlternate, .maskShift], id: "send\(number)") { [weak self] in
                guard let self, let space = self.model.spaces.first(where: { $0.number == number }) else { return }
                let ok = self.model.moveFrontWindow(to: space)
                if !ok { self.warnWindowMove() }
            })
        }

        HotKeys.shared.start(bindings)
    }

    private func warnWindowMove() {
        guard HotKeys.shared.isTrusted else { return }
        let alert = NSAlert()
        alert.messageText = "This macOS build refused the window move"
        alert.informativeText = "AltSpace asks the WindowServer to hand the front window to another Space with SLSMoveWindowsToManagedSpace. It returned an error on this build; the rest of the app is unaffected."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()

if CommandLine.arguments.contains("--selftest") {
    let model = SpacesModel.shared
    model.refresh()
    print("spaces:", model.spaces.count, "windows:", model.windows.count, "displays:", model.displays.count)
    for space in model.spaces {
        print("space", space.number, space.id, "cardWindows:", model.cardWindows(for: space).count)
    }
    for window in model.windows.prefix(4) {
        print("window", window.id, window.app, window.spaceIDs, window.frame)
    }
    if let first = model.windows.first {
        print("legacy capture:", CGS.shared.captureLegacy(windowID: first.id).map { "\($0.width)x\($0.height)" } ?? "nil")
    }
    exit(0)
}

app.delegate = delegate
app.run()
