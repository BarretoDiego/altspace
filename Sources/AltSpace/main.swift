// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shortcuts left to typing because the layout makes them a dead key (see `DeadKeys`).
    private var accentSkipped: Set<String> = []
    private let model = SpacesModel.shared
    private var signalSources: [DispatchSourceSignal] = []
    private var secondLaunchObserver: NSObjectProtocol?
    /// Last screen-capture probe for health.json: (preflight it ran under, result, when).
    private var captureProbe: (preflight: Bool, works: Bool, at: Date)?

    func applicationWillTerminate(_ notification: Notification) {
        // First: the system's own Mission Control entry points must come back even if anything
        // below misbehaves.
        NativeTakeover.restore()
        AppearanceStore.shared.saveNow()
        DisplayLayoutKeeper.shared.stop()
        MissionControlOverlay.shared.stop()
        TimeTracker.shared.stop()
        HotkeyLog.write("quit: native settings restored")
        HotkeyLog.flush()
    }

    /// `kill`, `pkill`, `launchctl stop`, Ctrl-C in a terminal: quit through the normal path so
    /// `applicationWillTerminate` gives the native settings back. If `terminate` cannot finish
    /// (a modal alert holding it), restore and exit after 3 s anyway.
    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                HotkeyLog.write("signal \(number): quitting")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    NativeTakeover.restore()
                    HotkeyLog.flush()
                    exit(0)
                }
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installSignalHandlers()
        // Before anything writes a default: the takeover's one-time adoption of what older
        // builds left unrecorded needs to know whether AltSpace ran here before.
        NativeTakeover.reconcileOnLaunch()
        // A second launch (Finder, `open -n`, a script) asks this instance to show Settings.
        secondLaunchObserver = SingleInstance.observeSecondLaunch { SettingsWindow.shared.show() }

        StatusItemController.shared.onOpenSettings = { SettingsWindow.shared.show() }
        LaunchpadSurface.shared.onOpenSettings = { SettingsWindow.shared.show(section: "launchpad") }
        // Scan the apps once now (off main), so the first Launchpad never opens on an empty grid.
        if FeatureModule.launchpad.isEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { LaunchpadSurface.shared.model.refreshCatalog() }
        }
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

        if !HotKeys.shared.isTrusted { HotKeys.shared.requestAccess() }
        // Granted after launch, revoked in System Settings, granted again: the taps and the
        // takeover follow the permission instead of staying installed and dead.
        AccessibilityWatch.shared.onChange = { [weak self] trusted in self?.accessibilityChanged(trusted) }
        AccessibilityWatch.shared.start()
        // ⌥` is an accent on some layouts and not on others: switching layouts re-decides it.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(inputSourceChanged(_:)),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            suspensionBehavior: .deliverImmediately)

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
            "captureWorks": captureWorks(),
            "carbonHotKeysRefused": CarbonHotKeys.shared.failures.map { $0.id ?? "key \($0.keyCode)" },
            "signing": PermissionAudit.isAdHoc ? "ad-hoc" : "stable",
            "bundle": Bundle.main.bundlePath,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/health.json")
        try? data.write(to: url, options: .atomic)
    }

    /// Whether a window capture really works. A best-resolution capture is not free, so it is
    /// re-probed only when the Screen Recording preflight flips, or every 2 min while it fails.
    private func captureWorks() -> Bool {
        let preflight = CGPreflightScreenCaptureAccess()
        if let probe = captureProbe, probe.preflight == preflight,
           probe.works || Date().timeIntervalSince(probe.at) < 120 {
            return probe.works
        }
        let works = model.windows.first.flatMap { CGS.shared.captureLegacy(windowID: $0.id) } != nil
        captureProbe = (preflight, works, Date())
        return works
    }

    /// No permission: every tap goes (an untrusted tap is dead, or worse) and the native Mission
    /// Control keys go back to macOS, since nothing of ours could answer ⌃↑/⌃↓ through a tap.
    /// Carbon hot keys need no permission and stay. With it back, everything is retaken.
    private func accessibilityChanged(_ trusted: Bool) {
        if trusted {
            HotkeyLog.write("accessibility granted: taps and the takeover come back")
            HotKeys.shared.stop()          // a tap that lived through the revocation may be dead
            NativeTakeover.takeOver()
        } else {
            HotkeyLog.write("accessibility revoked: taps removed, native Mission Control keys given back")
            HotKeys.shared.stop()
            SwitcherController.shared.dropTap()
            NativeTakeover.restore()
        }
        WindowModules.shared.start()       // Drag's tap follows the grant (DragShiftModule.update)
        registerHotKeys()
    }

    @objc private func inputSourceChanged(_ notification: Notification) {
        let now = currentAccentSkips()
        guard now != accentSkipped else { return }
        HotkeyLog.write("input source changed: shortcuts left to accents now \(now.sorted())")
        registerHotKeys()
    }

    /// Main thread (TIS).
    private func currentAccentSkips() -> Set<String> {
        Set(ShortcutStore.shared.items.filter { $0.enabled && DeadKeys.skipsByDefault($0, isDeadKey: DeadKeys.isDeadKey) }.map(\.id))
    }

    /// Ids registered under another shortcut's module rule (the variants of one feature).
    private static func moduleOwnerID(_ id: String) -> String {
        switch id {
        case "switcherReverse": return "switcher"
        default: return id
        }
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
        accentSkipped = currentAccentSkips()

        /// A tap binding. On one of the system's Mission Control keys (⌃↑ ⌃↓, off while we
        /// hold them) it gets a Carbon twin: with Secure Event Input on (password
        /// fields, Terminal's Secure Keyboard Entry) the tap sees no keyDown and nothing would
        /// answer the key, while a Carbon hot key still fires. The tap sits upstream and eats the
        /// press when it sees it; the twin also checks `firedRecently`, so one press fires once.
        func claim(_ shortcut: Shortcut, repeats: Bool = false, _ action: @escaping (CGEventFlags) -> Void) {
            tap.append(.init(keyCode: CGKeyCode(shortcut.keyCode), flags: shortcut.cgFlags, id: shortcut.id,
                             allowsRepeat: repeats, action: action))
            guard NativeKeys.symbolicSlot(keyCode: shortcut.keyCode, carbonFlags: shortcut.carbonFlags) != nil else { return }
            let id = shortcut.id, flags = shortcut.cgFlags
            carbon.append(.init(keyCode: shortcut.keyCode, carbonModifiers: shortcut.carbonFlags,
                                id: "\(id) (secure input)") {
                guard !HotKeys.shared.firedRecently(id) else { return }
                HotkeyLog.write("carbon twin fired id=\(id) (the tap did not see the press)")
                action(flags)
            })
        }

        for shortcut in ShortcutStore.shared.items where shortcut.enabled && !overridden.contains(shortcut.id)
            && FeatureModules.allows(shortcutID: Self.moduleOwnerID(shortcut.id)) {
            // macOS still answers this key itself (takeover area off, given back, turned on again
            // by the person): taking it too would fire both, or kill theirs.
            guard NativeKeys.mayClaim(keyCode: shortcut.keyCode, carbonFlags: shortcut.carbonFlags,
                                      systemEnabled: NativeKeys.systemEnabled) else { continue }
            if accentSkipped.contains(shortcut.id) {
                HotkeyLog.write("shortcut \(shortcut.id) (\(shortcut.display)) left to typing: an accent key on this layout")
                continue
            }
            let keyCode = shortcut.keyCode
            switch shortcut.id {
            case "switcher":
                claim(shortcut, repeats: true) { flags in
                    SwitcherController.shared.begin(.windows, holdModifiers: flags, modifiersDown: true)
                }
            case "switcherReverse":
                claim(shortcut, repeats: true) { flags in
                    SwitcherController.shared.begin(.windows, reverse: true, holdModifiers: flags, modifiersDown: true)
                }
            case "switcherCommand":
                claim(shortcut, repeats: true) { flags in
                    SwitcherController.shared.begin(.apps, holdModifiers: flags, modifiersDown: true)
                }
            case "switcherCommandReverse":
                claim(shortcut, repeats: true) { flags in
                    SwitcherController.shared.begin(.apps, reverse: true, holdModifiers: flags, modifiersDown: true)
                }
            case "switcherSameApp":
                claim(shortcut, repeats: true) { flags in
                    SwitcherController.shared.begin(.sameApp, holdModifiers: flags, modifiersDown: true)
                }
            case "overviewControl", "overview":
                claim(shortcut, repeats: true) { flags in
                    Panels.shared.beginOrAdvanceHold(.overview)
                    // Commit on release, including a release that happened before main got here.
                    HoldWatch.shared.watch(flags, isHolding: { Panels.shared.isHolding },
                                           onRelease: { Panels.shared.commitHold() })
                }
            case "quickSwitch":
                claim(shortcut) { _ in Panels.shared.toggleQuickSwitch() }
            case "appExpose":
                claim(shortcut) { _ in ExposeController.shared.toggle(.application(nil)) }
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
                claim(shortcut) { _ in
                    if MissionControlOverlay.replaceNative { Panels.shared.toggleOverview() }
                }
            case "launchpad":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    LaunchpadSurface.shared.toggle()
                })
            case "launchpadKey":
                claim(shortcut) { _ in LaunchpadSurface.shared.toggle() }
            case "missionControlSurface":
                carbon.append(.init(keyCode: keyCode, carbonModifiers: shortcut.carbonFlags) {
                    if MissionControlSurface.shared.isVisible { MissionControlSurface.shared.close() }
                    else { MissionControlSurface.shared.show() }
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

        // Main thread. Modifier released with the Spaces overview held open: commit the
        // highlighted Space. The window switcher watches its own modifier inside SwitcherController.
        HotKeys.shared.onFlagsChanged = { flags in
            HoldWatch.shared.flagsChanged(flags)
        }
        // Tap thread: thread-safe reads only. While the switcher session owns the keyboard, its
        // own tap handles Tab/⇧Tab/arrows; our Escape that dismisses native Mission Control must
        // never trigger a binding either.
        let switcher = SwitcherController.shared
        HotKeys.shared.shouldBypass = { event in
            switcher.ownsKeyboard
                || event.getIntegerValueField(.eventSourceUserData) == MissionControlOverlay.syntheticEventTag
                || WindowMover.isSynthetic(event)
        }
        if AccessibilityWatch.shared.isTrusted { HotKeys.shared.start(tap) } else { HotKeys.shared.stop() }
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
        alert.messageText = String(localized: "This macOS build refused the window move")
        alert.informativeText = String(localized: "AltSpace asked the WindowServer to hand the front window to another Space and it returned an error. The rest of the app is unaffected.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}

NativeTakeover.runWatchdogIfRequested()

// One instance per machine. `LSMultipleInstancesProhibited` handles the double-click, the lock
// file handles everything else (a second copy of the binary, `open -n`, a stripped bundle).
// A second copy cannot own the same global shortcuts and would add a second menu-bar item,
// which is exactly what reads as "the shortcuts stopped working".
// Self-tests, `--doctor` and the watchdog are short-lived companions and never compete with the app.
// A refused launch tells the running one to show Settings (so a double-click visibly does
// something) and exits 1, so scripts see that this process did not start the app.
if !SingleInstance.isCompanionMode(CommandLine.arguments) {
    let other = SingleInstance.otherInstance()
    if other != nil || !SingleInstance.acquire() {
        let pid = other ?? SingleInstance.ownerPID ?? -1
        SingleInstance.notifyRunningInstance()
        HotkeyLog.write("second instance refused: pid \(pid) is running; asked it to show Settings")
        HotkeyLog.flush()
        FileHandle.standardError.write(Data("AltSpace is already running (pid \(pid)).\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared

// Marketing screenshots from fixture data, drawn offscreen. Before `AppDelegate`, whose models
// would otherwise read this Mac's real Spaces and windows.
if CommandLine.arguments.contains(ScreenshotRun.flag) {
    exit(MainActor.assumeIsolated { ScreenshotRun.main(CommandLine.arguments) })
}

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

if CommandLine.arguments.contains("--mission-control-selftest") {
    let result = MissionControlSnap.selfCheck()
    print(result.report)
    exit(result.failures.isEmpty ? 0 : 1)
}

if let index = CommandLine.arguments.firstIndex(of: "--mission-control-snapshots") {
    let arguments = CommandLine.arguments
    let directory = URL(fileURLWithPath: arguments.count > index + 1 ? arguments[index + 1] : "/tmp/altspace-mc")
    let result = MainActor.assumeIsolated { MissionControlSnapshots.render(to: directory) }
    print("files:", result.files.count, "failures:", result.failures)
    exit(result.failures.isEmpty ? 0 : 1)
}

if CommandLine.arguments.contains("--environments-selftest") {
    let result = MainActor.assumeIsolated { EnvironmentCore.selfTest() }
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--switcher-selftest") {
    let result = SwitcherSelfTest.run(extra: SwitcherSelfTest.layoutChecks() + NativeCoexistenceSelfTest.checks())
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--windows-selftest") {
    let result = MainActor.assumeIsolated { SnapGeometry.selfTest() }
    print(result.report)
    exit(result.failures.isEmpty ? 0 : 1)
}

if CommandLine.arguments.contains("--takeover-selftest") {
    // In-memory preferences only: never reads or writes a real default, file or the Dock.
    let result = NativeTakeover.selfTest()
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--overview-selftest") {
    let result = OverviewDockSelfTest.run()
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--expose-selftest") {
    let result = ExposeLayout.selfTest()
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--launchpad-selftest") {
    let result = LaunchpadSelfTest.run()
    print(result.report)
    exit(result.passed ? 0 : 1)
}

if CommandLine.arguments.contains("--l10n-selftest") {
    exit(L10nSelfTest.run())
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

// MARK: - Localization self-test (`--l10n-selftest`)

/// Headless: reads the shipped Portuguese strings and checks a few lookups through the same
/// `String(localized:)` path the app uses, plus that every English key has a Portuguese entry.
/// Prefers the bundle's `pt-BR.lproj`; a plain `swift build` binary has none, so it falls back to
/// `build/Localization/pt-BR.lproj` (`swift tools/l10n.swift build build/Localization`), else SKIP.
enum L10nSelfTest {
    static func run() -> Int32 {
        let fm = FileManager.default
        let fallback = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/Localization/pt-BR.lproj").path
        let ptPath: String
        if let bundled = Bundle.main.path(forResource: "pt-BR", ofType: "lproj") {
            ptPath = bundled
        } else if fm.fileExists(atPath: fallback) {
            ptPath = fallback
        } else {
            print("l10n selftest SKIP: no pt-BR.lproj in the bundle or in build/Localization")
            return 0
        }
        let enPath = URL(fileURLWithPath: ptPath).deletingLastPathComponent().appendingPathComponent("en.lproj").path
        print("l10n selftest: \(ptPath)")
        // An .lproj folder read as a flat bundle: its Localizable tables are the only ones, so every
        // lookup answers in that language whatever the system's is.
        guard let pt = Bundle(path: ptPath) else {
            print("FAIL could not open \(ptPath) as a bundle")
            return 1
        }
        let ptBR = Locale(identifier: "pt-BR")
        var failures = 0
        func expect(_ name: String, _ got: String, _ want: String) {
            let ok = got == want
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL") \(name): got \"\(got)\", want \"\(want)\"")
        }
        let three = 3, one = 1, five = 5
        expect("Desktop %lld (3)", String(localized: "Desktop \(three)", bundle: pt, locale: ptBR), "Mesa 3")
        expect("%lld windows (1)", String(localized: "\(one) windows", bundle: pt, locale: ptBR), "1 janela")
        expect("%lld windows (5)", String(localized: "\(five) windows", bundle: pt, locale: ptBR), "5 janelas")
        expect("Language", String(localized: "Language", bundle: pt, locale: ptBR), "Idioma")
        // A plural with other arguments around the count (positional forms in the stringsdict).
        let layout = "Grid", space = "Mesa 2" // l10n-ignore (sample arguments)
        expect("%@ doesn’t fit %lld windows on %@. (1)",
               String(localized: "\(layout) doesn’t fit \(one) windows on \(space).", bundle: pt, locale: ptBR),
               "Grid não comporta 1 janela em Mesa 2.")

        func keys(_ directory: String) -> Set<String>? {
            let strings = NSDictionary(contentsOfFile: directory + "/Localizable.strings") as? [String: String]
            let plurals = NSDictionary(contentsOfFile: directory + "/Localizable.stringsdict") as? [String: Any]
            guard let strings else { return nil }
            return Set(strings.keys).union(plurals?.keys ?? [String: Any]().keys)
        }
        if let en = keys(enPath), let ptKeys = keys(ptPath) {
            let missing = en.subtracting(ptKeys).sorted()
            if missing.isEmpty {
                print("PASS every English key (\(en.count)) has a pt-BR entry")
            } else {
                failures += 1
                print("FAIL \(missing.count) English key(s) missing in pt-BR: \(missing.prefix(10).joined(separator: " | "))")
            }
        } else {
            failures += 1
            print("FAIL could not read Localizable.strings in \(enPath) and \(ptPath)")
        }
        print(failures == 0 ? "l10n selftest: all passed" : "l10n selftest: \(failures) failure(s)")
        return failures == 0 ? 0 : 1
    }
}
