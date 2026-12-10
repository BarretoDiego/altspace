import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var retryTimer: Timer?
    private let model = SpacesModel.shared

    func applicationWillTerminate(_ notification: Notification) {
        AppearanceStore.shared.saveNow()
        NativeTakeover.restore()
        DisplayLayoutKeeper.shared.stop()
        MissionControlOverlay.shared.stop()
        TimeTracker.shared.stop()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        StatusItemController.shared.onOpenSettings = { SettingsWindow.shared.show() }
        EnvironmentMenu.shared.onOpenSettings = { SettingsWindow.shared.show(section: "environments") }
        StatusItemController.shared.start()
        CommandRouter.shared.install()
        WindowModules.shared.start()
        registerHotKeys()

        // Editing a shortcut must take effect immediately, without a relaunch.
        ShortcutStore.shared.onChange = { [weak self] in self?.registerHotKeys() }
        SnapModule.onChange = { [weak self] in self?.registerHotKeys() }
        FeatureModules.onChange = { [weak self] in self?.registerHotKeys() }

        // Show setup on every launch while something is missing, not only the first time:
        // a rebuild can reset the grants, and silence there looks like a broken app.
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
                WindowModules.shared.start()
                self?.registerHotKeys()
                self?.retryTimer?.invalidate()
                self?.retryTimer = nil
            }
        }

        HotCorners.shared.reconcile()
        NativeTakeover.reconcileOnLaunch()
        TimeTracker.shared.start()
        MissionControlOverlay.shared.start()
        DisplayLayoutKeeper.shared.start()
        writeHealth()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.writeHealth() }
        _ = ExposeController.shared
        SpaceTransition.shared.prewarm()
        OverviewSpaceControls.hostRoutesKeys = true
        SpaceLifecycle.suppressNativeReplacement = { MissionControlOverlay.shared.suppress(for: $0) }
        MissionControlOverlay.onNativeMissionControl = {
            if FeatureModule.overview.isEnabled { Panels.shared.ensureOverview() }
        }
        MissionControlOverlay.onNativeAppExpose = {
            if FeatureModule.expose.isEnabled { ExposeController.shared.ensure(.application(nil)) }
        }

        // Development hook: open a panel straight away so the layout can be checked.
        let arguments = CommandLine.arguments
        if arguments.contains("--overview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Panels.shared.toggleOverview() }
        } else if arguments.contains("--switcher") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { SwitcherController.shared.toggle(.windows) }
        } else if arguments.contains("--quick") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Panels.shared.toggleQuickSwitch() }
        } else if arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { SettingsWindow.shared.show() }
        }
        _ = SwitcherController.shared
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

    /// Used by --doctor: registration happens before the run loop in that mode.
    func registerShortcutsForDiagnostics() { registerHotKeys() }

    /// Everything global comes from `ShortcutStore`, so the settings window and the running
    /// app can never disagree about what is bound to what.
    private func registerHotKeys() {
        // Snap (Rectangle) bindings come first; where one collides with an AltSpace default,
        // the person's Rectangle binding wins and the AltSpace one is not registered.
        var carbon: [CarbonHotKeys.Binding] = SnapModule.carbonBindings()
        carbon.append(contentsOf: SnapModule.customBindings())
        var tap: [HotKeys.Binding] = []
        let overridden = SnapModule.overriddenAltSpaceShortcutIDs()

        for shortcut in ShortcutStore.shared.items where shortcut.enabled && !overridden.contains(shortcut.id)
            && FeatureModules.allows(shortcutID: shortcut.id) {
            let keyCode = shortcut.keyCode
            switch shortcut.id {
            case "switcher":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    SwitcherController.shared.begin(.windows)
                })
            case "switcherCommand":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    SwitcherController.shared.begin(.apps)
                })
            case "switcherCommandReverse":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    SwitcherController.shared.begin(.apps, reverse: true)
                })
            case "switcherSameApp":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    SwitcherController.shared.begin(.sameApp)
                })
            case "overviewControl":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    Panels.shared.beginOrAdvanceHold(.overview)
                })
            case "overview":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                                 allowsRepeat: true) {
                    Panels.shared.beginOrAdvanceHold(.overview)
                })
            case "quickSwitch":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id) {
                    Panels.shared.toggleQuickSwitch()
                })
            case "appExpose":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id) {
                    ExposeController.shared.toggle(.application(nil))
                })
            case "exposeSpace":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    ExposeController.shared.toggle(.currentSpace)
                })
            case "exposeAll":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    ExposeController.shared.toggle(.allWindows)
                })
            case "spaceNext":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) { [weak self] in
                    self?.model.step(by: 1)
                })
            case "spacePrevious":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) { [weak self] in
                    self?.model.step(by: -1)
                })
            case "spaceBack":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) { [weak self] in
                    self?.model.goBack()
                })
            case "missionControlF3", "missionControlUp":
                tap.append(.init(keyCode: CGKeyCode(keyCode), flags: shortcut.cgFlags, id: shortcut.id) {
                    if MissionControlOverlay.replaceNative { Panels.shared.toggleOverview() }
                })
            case "overviewO":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    Panels.shared.toggleOverview()
                })
            case "findWindow":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    SwitcherController.shared.toggle(.windows)
                })
            default:
                if shortcut.id.hasPrefix("jump") {
                    let number = Self.spaceNumber(from: shortcut.id)
                    carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) { [weak self] in
                        self?.model.switchTo(number: number)
                    })
                } else if shortcut.id.hasPrefix("send") {
                    let number = Self.spaceNumber(from: shortcut.id)
                    carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) { [weak self] in
                        guard let self, let space = self.model.spaces.first(where: { $0.number == number }) else { return }
                        if !self.model.moveFrontWindow(to: space) { self.warnWindowMove() }
                    })
                }
            }
        }

        CarbonHotKeys.shared.install(carbon)

        HotKeys.shared.onFlagsChanged = { flags in
            // Modifier released with the Spaces overview held open: commit the highlighted Space.
            // The window switcher watches its own modifier inside SwitcherController.
            if !flags.contains(.maskAlternate), !flags.contains(.maskControl), Panels.shared.isHolding {
                Panels.shared.commitHold()
            }
        }
        // While the switcher session owns the keyboard, its own tap handles Tab/⇧Tab/arrows;
        // our Escape that dismisses native Mission Control must never trigger a binding either.
        HotKeys.shared.shouldBypass = { event in
            SwitcherController.shared.isActive
                || event.getIntegerValueField(.eventSourceUserData) == MissionControlOverlay.syntheticEventTag
        }
        HotKeys.shared.start(tap)
    }

    /// "jump3" → 3, "jump0" → 10 (the tenth Space lives on the 0 key, like Spacepal).
    private static func spaceNumber(from id: String) -> Int {
        let digits = id.drop(while: { !$0.isNumber })
        guard let value = Int(digits) else { return 1 }
        return value == 0 ? 10 : value
    }

    private func warnWindowMove() {
        guard HotKeys.shared.isTrusted else { return }
        let alert = NSAlert()
        alert.messageText = "This macOS build refused the window move"
        alert.informativeText = "AltSpace asked the WindowServer to hand the front window to another Space and it returned an error. The rest of the app is unaffected."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

NativeTakeover.runWatchdogIfRequested()

// One instance per machine. `LSMultipleInstancesProhibited` handles the double-click, the lock
// file handles everything else (a second copy of the binary, `open -n`, a stripped bundle).
// A second copy cannot own the same global shortcuts and would add a second menu-bar item,
// which is exactly what reads as "the shortcuts stopped working".
if let other = SingleInstance.otherInstance() {
    HotkeyLog.write("second instance refused before start: pid \(other)")
    FileHandle.standardError.write(Data("AltSpace is already running (pid \(other)).\n".utf8))
    exit(0)
}

if !SingleInstance.acquire() {
    if let bundleID = Bundle.main.bundleIdentifier,
       let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
        running.activate()
    }
    HotkeyLog.write("second instance refused; owner pid \(SingleInstance.ownerPID ?? -1)")
    FileHandle.standardError.write(Data("AltSpace is already running (pid \(SingleInstance.ownerPID ?? -1)).\n".utf8))
    exit(0)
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

if let index = CommandLine.arguments.firstIndex(of: "--appearance-snapshots") {
    let arguments = CommandLine.arguments
    let directory = URL(fileURLWithPath: arguments.count > index + 1 ? arguments[index + 1] : "/tmp/altspace-appearance")
    let result = MainActor.assumeIsolated { AppearanceSnapshots.render(to: directory) }
    print("files:", result.files.count, "failures:", result.failures)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--environments-selftest") {
    let result = MainActor.assumeIsolated { EnvironmentCore.selfTest() }
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--windows-selftest") {
    let result = MainActor.assumeIsolated { SnapGeometry.selfTest() }
    print(result.report)
    exit(result.failures.isEmpty ? 0 : 1)
}

if CommandLine.arguments.contains("--expose-selftest") {
    let result = ExposeLayout.selfTest()
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--selftest") {
    let model = SpacesModel.shared
    model.refresh()
    print("spaces:", model.spaces.count, "windows:", model.windows.count, "displays:", model.displays.count)
    let geometry = TransitionGeometry.selfCheck()
    print("transition geometry: \(geometry.checks) checks, \(geometry.failures.count) failures")
    geometry.failures.forEach { print("  FAIL \($0)") }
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
