import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var retryTimer: Timer?
    private let model = SpacesModel.shared
    private let store = Store.shared

    func applicationWillTerminate(_ notification: Notification) {
        DisplayLayoutKeeper.shared.stop()
        MissionControlOverlay.shared.stop()
        TimeTracker.shared.stop()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setUpStatusItem()
        CommandRouter.shared.install()
        registerHotKeys()

        // Show setup on every launch while something is missing, not only the first time:
        // a rebuild resets the grants, and silence there looks like a broken app.
        let missing = PermissionAudit.shared.audit().contains { $0.level == .missing }
        if missing || !UserDefaults.standard.bool(forKey: "didShowSetup") {
            UserDefaults.standard.set(true, forKey: "didShowSetup")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { Panels.shared.showSetup() }
        }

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
        TimeTracker.shared.start()
        MissionControlOverlay.shared.start()
        DisplayLayoutKeeper.shared.start()
        writeHealth()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.writeHealth() }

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

    /// What the app itself sees, from the app's own TCC identity. A shell-run `--doctor`
    /// inherits the terminal's grants, so this file is the honest answer for the installed app.
    private func writeHealth() {
        let payload: [String: Any] = [
            "accessibility": HotKeys.shared.isTrusted,
            "eventTap": HotKeys.shared.isInstalled,
            "carbonHotKeys": CarbonHotKeys.shared.registered,
            "screenRecording": CGPreflightScreenCaptureAccess(),
            "captureWorks": (model.windows.first.flatMap { CGS.shared.captureLegacy(windowID: $0.id) }) != nil,
            "signing": PermissionAudit.isAdHoc ? "ad-hoc" : "stable",
            "bundle": Bundle.main.bundlePath,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/health.json")
        try? data.write(to: url, options: .atomic)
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

            let hotkeySummary = NSMenuItem(title: "Shortcuts: \(CarbonHotKeys.shared.registered) system-wide\(HotKeys.shared.isInstalled ? " + ⌥Tab, ⌃Space" : " (⌥Tab/⌃Space need Accessibility)")",
                                       action: nil, keyEquivalent: "")
        hotkeySummary.isEnabled = false
        menu.addItem(hotkeySummary)

        let organise = NSMenuItem(title: "Organise", action: nil, keyEquivalent: "")
        let organiseMenu = NSMenu()
        add(organiseMenu, "Save window layout now", "", #selector(saveLayout))
        add(organiseMenu, "Restore window layout now", "", #selector(restoreLayout))
        let autoRestore = NSMenuItem(title: "Restore layout on launch", action: #selector(toggleRestoreOnLaunch), keyEquivalent: "")
        autoRestore.target = self
        autoRestore.state = Preferences.restoreOnLaunch ? .on : .off
        organiseMenu.addItem(autoRestore)
        let autoDisplays = NSMenuItem(title: "Restore layout when monitors change", action: #selector(toggleRestoreOnDisplays), keyEquivalent: "")
        autoDisplays.target = self
        autoDisplays.state = Preferences.restoreOnDisplayChange ? .on : .off
        organiseMenu.addItem(autoDisplays)
        organiseMenu.addItem(.separator())
        let profileRoot = NSMenuItem(title: "Apply profile", action: nil, keyEquivalent: "")
        let profileMenu = NSMenu()
        for profile in SpaceProfiles.shared.templates() {
            let item = NSMenuItem(title: profile.name, action: #selector(applyProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile
            profileMenu.addItem(item)
        }
        profileMenu.addItem(.separator())
        add(profileMenu, "Capture current as profile…", "now", #selector(captureProfile))
        profileRoot.submenu = profileMenu
        organiseMenu.addItem(profileRoot)
        organiseMenu.addItem(.separator())
        let mission = NSMenuItem(title: "Names in Mission Control", action: #selector(toggleMissionControl), keyEquivalent: "")
        mission.target = self
        mission.state = MissionControlOverlay.shared.isRunning ? .on : .off
        organiseMenu.addItem(mission)
        organise.submenu = organiseMenu
        menu.addItem(organise)

        let timeRoot = NSMenuItem(title: "Time today", action: nil, keyEquivalent: "")
        let timeMenu = NSMenu()
        for space in model.spaces {
            let seconds = TimeTracker.shared.seconds(onSpace: space.key, today: true)
            let item = NSMenuItem(title: "\(store.name(for: space)) — \(TimeTracker.format(seconds))", action: nil, keyEquivalent: "")
            item.isEnabled = false
            timeMenu.addItem(item)
        }
        timeRoot.submenu = timeMenu
        menu.addItem(timeRoot)
        menu.addItem(.separator())

        if !Permissions.shared.conflicts.isEmpty {
            let names = Permissions.shared.conflicts.compactMap { $0.localizedName }.joined(separator: ", ")
            let warning = NSMenuItem(title: "⚠︎ \(names) is holding ⌥Tab and ⌃⌥1–0 — quit it",
                                     action: #selector(quitConflicts), keyEquivalent: "")
            warning.target = self
            menu.addItem(warning)
        }

        let missing = PermissionAudit.shared.audit().filter { $0.level != .granted }.count
        let setup = NSMenuItem(title: missing == 0 ? "Setup and permissions — all granted"
                                                   : "Permissions: \(missing) to review…",
                               action: #selector(openSetup), keyEquivalent: "")
        setup.target = self
        menu.addItem(setup)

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

    @objc private func openSetup() { Panels.shared.showSetup() }

    @objc private func saveLayout() {
        DisplayLayoutKeeper.shared.saveNow(reason: "menu")
        DisplayLayoutKeeper.shared.saveManual()
        notify("Layout saved", "Windows are remembered per Space, per monitor arrangement.")
    }

    @objc private func restoreLayout() {
        DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "menu")
        notify("Restoring layout", "Windows are being put back on the Spaces they were on.")
    }

    @objc private func toggleRestoreOnLaunch() {
        Preferences.restoreOnLaunch.toggle()
    }

    @objc private func toggleRestoreOnDisplays() {
        Preferences.restoreOnDisplayChange.toggle()
    }

    @objc private func applyProfile(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SpaceProfile else { return }
        let report = SpaceProfiles.shared.apply(profile: profile)
        notify("Profile “\(profile.name)”", report.summary)
        updateStatusButton()
    }

    @objc private func captureProfile() {
        let alert = NSAlert()
        alert.messageText = "Capture this setup as a profile"
        alert.informativeText = "Names, icons and colours of every Space are saved under this name."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Profile name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Capture")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            _ = SpaceProfiles.shared.capture(name: field.stringValue)
            notify("Profile captured", "“\(field.stringValue)” is ready to apply.")
        }
    }

    @objc private func toggleMissionControl() {
        if MissionControlOverlay.shared.isRunning {
            MissionControlOverlay.shared.stop()
        } else {
            MissionControlOverlay.shared.start()
        }
    }

    private func notify(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quitConflicts() {
        Permissions.shared.quitConflicts()
        updateStatusButton()
    }

    @objc private func openPermissions() {
        HotKeys.shared.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Hot keys

    /// Used by --doctor: registration happens before the run loop in that mode.
    func registerShortcutsForDiagnostics() { registerHotKeys() }

    private func registerHotKeys() {
        let ctrlOpt = CarbonHotKeys.control | CarbonHotKeys.option
        let ctrlOptShift = ctrlOpt | CarbonHotKeys.shift

        // These work with no permission at all: nothing else uses them.
        var carbon: [CarbonHotKeys.Binding] = [
            .init(keyCode: UInt32(Keys.o), carbonModifiers: ctrlOpt) { Panels.shared.toggleOverview() },
            .init(keyCode: UInt32(Keys.f), carbonModifiers: ctrlOpt) { Panels.shared.toggleSwitcher() },
        ]
        for (offset, keyCode) in Keys.digits.enumerated() {
            let number = offset + 1
            carbon.append(.init(keyCode: UInt32(keyCode), carbonModifiers: ctrlOpt) { [weak self] in
                self?.model.switchTo(number: number)
                self?.updateStatusButton()
            })
            carbon.append(.init(keyCode: UInt32(keyCode), carbonModifiers: ctrlOptShift) { [weak self] in
                guard let self, let space = self.model.spaces.first(where: { $0.number == number }) else { return }
                if !self.model.moveFrontWindow(to: space) { self.warnWindowMove() }
            })
        }
        CarbonHotKeys.shared.install(carbon)

        // System-owned combinations (⌥Tab, ⌃Space) can only be claimed with an event tap,
        // which needs Accessibility. Everything else keeps working without it.
        HotKeys.shared.onFlagsChanged = { flags in
            // ⌥ released with the overview still open: commit the highlighted Space.
            if !flags.contains(.maskAlternate), Panels.shared.isHolding {
                Panels.shared.commitHold()
            }
        }
        HotKeys.shared.start([
            // ⌥Tab is the AltTab gesture: every window, held open until ⌥ is released.
            .init(keyCode: Keys.tab, flags: [.maskAlternate], id: "switcherTab") {
                Panels.shared.beginOrAdvanceHold(.switcher)
            },
            // Mission Control's own gestures now belong to AltSpace.
            .init(keyCode: 99, flags: [], id: "f3") {
                if MissionControlOverlay.replaceNative { Panels.shared.toggleOverview() }
            },
            .init(keyCode: 126, flags: [.maskControl], id: "ctrlUp") {
                if MissionControlOverlay.replaceNative { Panels.shared.toggleOverview() }
            },
            // ⌥⇧Tab is the Spacepal gesture: the Spaces grid.
            .init(keyCode: Keys.tab, flags: [.maskAlternate, .maskShift], id: "overviewTab") {
                Panels.shared.beginOrAdvanceHold(.overview)
            },
            .init(keyCode: Keys.space, flags: [.maskControl], id: "quickSwitch") { Panels.shared.toggleQuickSwitch() },
        ])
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

if CommandLine.arguments.contains("--doctor") {
    NSApp.setActivationPolicy(.accessory)
    // The probe switches a Space to prove the API works; put the person back where they were.
    // `exit()` does not run `defer`, so the restore is explicit at the end of the probe.
    let originalSpaces = CGS.shared.displays().map { ($0.uuid, $0.currentSpaceID) }
    delegate.registerShortcutsForDiagnostics()
    let model = SpacesModel.shared
    model.refresh()
    print("bundle:", Bundle.main.bundlePath)
    print("accessibility:", HotKeys.shared.isTrusted)
    print("screenRecording:", CGPreflightScreenCaptureAccess())
    print("spaces:", model.spaces.count, "windows:", model.windows.count, "displays:", model.displays.count)
    print("eventTapInstalled:", HotKeys.shared.isInstalled)
    print("carbonHotKeys:", CarbonHotKeys.shared.registered)
    for capability in PermissionAudit.shared.auditIncludingAutomation() {
        print("[\(capability.level.rawValue)] \(capability.title): \(capability.proof)")
    }
    print("signing:", PermissionAudit.isAdHoc ? "ad-hoc (grants reset on rebuild)" : "stable identity")
    if let space = model.spaces.first(where: { $0.number != model.currentSpace?.number }) {
        print("switchAPI:", CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID) == 0 ? "ok" : "failed")
    }
    print("captureAPI:", CGS.shared.captureLegacy(windowID: model.windows.first?.id ?? 0) != nil ? "ok" : "denied")
    for (uuid, id) in originalSpaces { _ = CGS.shared.switchTo(spaceID: id, on: uuid) }
    exit(0)
}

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
