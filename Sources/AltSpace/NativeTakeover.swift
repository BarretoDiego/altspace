import Foundation
import AppKit

/// Takes the native ways of entering Mission Control / App Exposé away while AltSpace runs, and
/// gives them back — exactly — when it quits.
///
/// Three areas, each with its own toggle (`native.takeOver.<area>`, default on, master switch
/// `native.takeOver`). Only settings AltSpace can actually replace are taken: with the overview
/// module off, Apple's Mission Control entry points stay with the system; same for Exposé.
///
/// | area | domain / key | change |
/// |---|---|---|
/// | `hotCorners` | `com.apple.dock` `wvous-{tl,tr,bl,br}-corner` | only corners set to 2 (Mission Control) or 3 (Application windows) become 0, and only while the matching module is on; lock screen, Quick Note… are left alone |
/// | `gestures` | `com.apple.dock` `showMissionControlGestureEnabled`, `showAppExposeGestureEnabled` | → `false` (these are the keys the Dock binary actually reads), each only while its module is on |
/// | | `com.apple.AppleMultitouchTrackpad`, `com.apple.driver.AppleBluetoothMultitouch.trackpad` `Trackpad{Three,Four}FingerVertSwipeGesture` | non-zero → 0 (vertical swipe is only MC + App Exposé), while either module is on |
/// | | `com.apple.AppleMultitouchMouse`, `com.apple.driver.AppleBluetoothMultitouch.mouse` `MouseTwoFingerDoubleTapGesture` | 3 (Mission Control) → 0, while the overview module is on |
/// | `keyboardShortcuts` | `com.apple.symbolichotkeys` `AppleSymbolicHotKeys` 32/34 (Mission Control ⌃↑, ⌃⇧↑), 33/35 (Application windows ⌃↓, ⌃⇧↓) | `enabled = 0`, so ⌃↑/⌃↓ reach AltSpace's own shortcuts — **only while a module consumes them**: 32/34 while the overview module is on, 33/35 while Exposé is on |
///
/// Show Desktop (36/37), Launchpad and the Space-switching shortcuts (79–82) are never touched.
///
/// Every key is read before it is written; only keys that actually change are recorded, with the
/// original value serialised as a binary property list (or "absent"). Restore puts the original
/// back — or deletes the key when it did not exist — but only when the key still holds what we
/// wrote, so a change the person made in System Settings meanwhile wins.
///
/// Safety nets, in order: `restore()` on a normal quit; a watchdog process (when the lead wires
/// `runWatchdogIfRequested()`) that restores if AltSpace dies and is not relaunched within a few
/// seconds; and `reconcileOnLaunch()`, which re-owns or restores whatever a previous run left.
/// The Dock is restarted only when a Dock key changed, once per apply.
enum NativeTakeover {
    enum Area: String, CaseIterable, Codable {
        case hotCorners, gestures, keyboardShortcuts

        var title: String {
            switch self {
            case .hotCorners: return "Hot corners (Mission Control / Application windows)"
            case .gestures: return "Trackpad and Magic Mouse gestures"
            case .keyboardShortcuts: return "Keyboard shortcuts ⌃↑ / ⌃↓"
            }
        }
    }

    struct Status: Equatable {
        /// A snapshot exists: something is currently owned by AltSpace.
        var isActive: Bool
        /// Areas with at least one key changed.
        var owned: [Area]
        /// Human-readable "domain key" list per area, for Settings / support.
        var keys: [Area: [String]]
        var takenAt: Date?

        var summary: String {
            guard isActive, !owned.isEmpty else { return "Native Mission Control is untouched." }
            return owned.map { "\($0.title): \(keys[$0]?.count ?? 0) setting(s)" }.joined(separator: "; ")
        }
    }

    // MARK: - Preferences

    /// Master switch (existing key, shared with `Preferences.takeOverNative`). This is the *only*
    /// switch behind "AltSpace owns the native Mission Control": `MissionControlOverlay.replaceNative`
    /// reads it instead of keeping a second key that could disagree.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "native.takeOver") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "native.takeOver")
            lastMaster = newValue
        }
    }

    /// Last value the takeover acted on. A write from outside (`Preferences.takeOverNative`,
    /// `defaults write`) is picked up by `observeMasterSwitch()` so the shortcuts are re-registered
    /// instead of staying swallowed by a tap that no longer has an action.
    private static var lastMaster = UserDefaults.standard.object(forKey: "native.takeOver") as? Bool ?? true
    private static var masterObserver: NSObjectProtocol?

    /// Called on the main thread after any path flips the switch, so surfaces that read it
    /// (the Mission Control probe) re-evaluate.
    static var onMasterChange: (() -> Void)?

    /// The one way to flip the switch: writes it, applies or undoes the takeover right away and
    /// re-registers the shortcuts. Idempotent.
    static func setMaster(_ on: Bool) {
        let changed = on != isEnabled
        isEnabled = on
        if changed {
            if on { takeOver() } else { restore() }
        }
        onMasterChange?()
        FeatureModules.onChange?()
    }

    /// Picks up a write that did not go through `setMaster` — Ajustes › General writes both
    /// `Preferences.takeOverNative` and the key, and a `defaults write` is legitimate too.
    /// Installed by `reconcileOnLaunch()`, which the app already calls at launch.
    static func observeMasterSwitch() {
        guard masterObserver == nil else { return }
        lastMaster = isEnabled
        masterObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            let now = isEnabled
            guard now != lastMaster else { return }
            lastMaster = now
            if now { takeOver() } else { restore() }
            onMasterChange?()
            FeatureModules.onChange?()
            HotkeyLog.write("native takeover: master switch changed outside the app → \(now)")
        }
    }

    static func isAreaEnabled(_ area: Area) -> Bool {
        UserDefaults.standard.object(forKey: "native.takeOver.\(area.rawValue)") as? Bool ?? true
    }

    /// Persists the per-area toggle and applies it right away when the takeover is on.
    static func setArea(_ area: Area, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "native.takeOver.\(area.rawValue)")
        if isEnabled { takeOver() }
    }

    // MARK: - Snapshot

    struct Entry: Codable, Equatable {
        var area: Area
        var domain: String
        var key: String
        /// Child of a dictionary-valued key (`AppleSymbolicHotKeys` → "32").
        var subkey: String?
        /// Binary plist of `["v": original]`; nil means the key did not exist.
        var original: Data?
        /// Binary plist of `["v": written]`.
        var written: Data
        var needsDock: Bool

        var label: String { subkey.map { "\(domain) \(key).\($0)" } ?? "\(domain) \(key)" }
    }

    struct Snapshot: Codable {
        var version = 2
        var entries: [Entry]
        var takenAt: Date
        var ownerPID: Int32
    }

    /// The pre-v2 format: corners as ints and the bogus `show*GestureKey` keys.
    private struct LegacySnapshot: Codable {
        var corners: [String: Int]
        var gestures: [String: Bool]
        var takenAt: Date
    }

    static var snapshotURL: URL {
        if let path = ProcessInfo.processInfo.environment["ALTSPACE_TAKEOVER_SNAPSHOT"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/native-takeover.json")
    }

    /// True while a snapshot exists (something is owned).
    static var isActive: Bool { FileManager.default.fileExists(atPath: snapshotURL.path) }

    static var status: Status {
        guard let snapshot = loadSnapshot() else {
            return Status(isActive: isActive, owned: [], keys: [:], takenAt: nil)
        }
        var keys: [Area: [String]] = [:]
        for entry in snapshot.entries { keys[entry.area, default: []].append(entry.label) }
        let owned = Area.allCases.filter { keys[$0] != nil }
        return Status(isActive: true, owned: owned, keys: keys, takenAt: snapshot.takenAt)
    }

    // MARK: - Apply

    /// Brings the system in line with the toggles: owns every enabled area, gives back every
    /// disabled one. Idempotent — a second call with nothing to change writes nothing and does
    /// not restart the Dock.
    @discardableResult
    static func takeOver() -> Bool {
        // Corners are disabled below, but they must keep *working*: HotCorners reads the original
        // values now, before they are cleared, and drives AltSpace's surface from them.
        HotCorners.shared.takeOver()
        guard isEnabled else {
            restore()
            return true
        }
        var effects = Effects()
        migrateLegacySnapshot(&effects)

        var snapshot = loadSnapshot() ?? Snapshot(entries: [], takenAt: Date(), ownerPID: getpid())
        snapshot.ownerPID = getpid()

        // Give back areas that were switched off, and settings nobody consumes any more (⌃↑ after
        // the overview module was turned off): the system must get its key back.
        let disabled = Set(Area.allCases.filter { !isAreaEnabled($0) })
        let giveBack = snapshot.entries.filter { disabled.contains($0.area) || !isStillWanted($0) }
        for entry in giveBack { restoreEntry(entry, &effects) }
        snapshot.entries.removeAll { entry in
            disabled.contains(entry.area) || !isStillWanted(entry)
        }

        // Own what is enabled and not owned yet (also re-asserts a value someone put back).
        for change in desiredChanges() where !disabled.contains(change.area) {
            if let index = snapshot.entries.firstIndex(where: { $0.domain == change.domain && $0.key == change.key && $0.subkey == change.subkey }) {
                // Already owned: if the value was changed back behind our back, keep the person's
                // choice — they changed it deliberately — and stop owning it.
                let current = readValue(change.domain, change.key, change.subkey)
                if !isEqual(current, decode(snapshot.entries[index].written)) {
                    snapshot.entries.remove(at: index)
                }
                continue
            }
            let original = readValue(change.domain, change.key, change.subkey)
            guard !isEqual(original, change.value) else { continue }
            guard let written = encode(change.value) else { continue }
            let entry = Entry(area: change.area, domain: change.domain, key: change.key, subkey: change.subkey,
                              original: original.flatMap(encode), written: written, needsDock: change.needsDock)
            // Snapshot first, then write: a crash between the two leaves a restorable record.
            snapshot.entries.append(entry)
            saveSnapshot(snapshot)
            writeValue(change.value, change.domain, change.key, change.subkey)
            effects.note(entry)
            HotkeyLog.write("native takeover: \(entry.label) \(describe(original)) → \(describe(change.value))")
        }

        if snapshot.entries.isEmpty {
            try? FileManager.default.removeItem(at: snapshotURL)
        } else {
            saveSnapshot(snapshot)
            spawnWatchdogIfPossible()
        }
        effects.apply()
        return true
    }

    /// Puts every owned key back the way it was and forgets the snapshot. Idempotent.
    static func restore() {
        var effects = Effects()
        if loadSnapshot() == nil {
            // Nothing recorded (an older build disabled things without a snapshot): give the
            // system its own entry points back instead of leaving them dead forever.
            restoreSystemDefaults(&effects)
            effects.apply()
            HotkeyLog.write("native takeover: no snapshot, restored macOS defaults")
            return
        }
        migrateLegacySnapshot(&effects)
        if let snapshot = loadSnapshot() {
            for entry in snapshot.entries.reversed() { restoreEntry(entry, &effects) }
            HotkeyLog.write("native takeover: restored \(snapshot.entries.count) setting(s)")
        }
        try? FileManager.default.removeItem(at: snapshotURL)
        effects.apply()
    }

    /// Called at launch: claim what a previous run left (crash, kill, reinstall) or give it back.
    static func reconcileOnLaunch() {
        observeMasterSwitch()
        if isEnabled {
            takeOver()
        } else if isActive {
            restore()
        }
    }

    // MARK: - What we want to change

    private struct Change {
        var area: Area
        var domain: String
        var key: String
        var subkey: String?
        var value: Any
        var needsDock: Bool
    }

    private static let dock = "com.apple.dock"
    /// Re-enables the entry points AltSpace disables, using Apple's own defaults.
    private static func restoreSystemDefaults(_ effects: inout Effects) {
        for id in ["32", "33", "34", "35"] {
            writeValue(true, symbolic, "AppleSymbolicHotKeys", id + ".enabled")
        }
        writeValue(true, dock, "showMissionControlGestureEnabled", nil)
        writeValue(true, dock, "showAppExposeGestureEnabled", nil)
        effects.dock = true
        effects.activate = true
    }

    private static let symbolic = "com.apple.symbolichotkeys"
    private static let trackpadDomains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
    private static let mouseDomains = ["com.apple.AppleMultitouchMouse", "com.apple.driver.AppleBluetoothMultitouch.mouse"]

    /// Factory parameters of the symbolic hotkeys, used when the entry does not exist yet
    /// (macOS then applies these defaults implicitly).
    private static let symbolicDefaults: [String: [Int]] = [
        "32": [65535, 126, 8_650_752],   // Mission Control ⌃↑
        "34": [65535, 126, 8_781_824],   // Mission Control (slow) ⌃⇧↑
        "33": [65535, 125, 8_650_752],   // Application windows ⌃↓
        "35": [65535, 125, 8_781_824],   // Application windows (slow) ⌃⇧↓
    ]

    private static func desiredChanges() -> [Change] {
        var changes: [Change] = []

        // Only what AltSpace can replace is taken away. With the module that shows the overview
        // (or Exposé) off, Apple's own entry points stay reachable instead of dying in a gesture
        // that opens nothing.
        let overviewOn = FeatureModule.overview.isEnabled
        let exposeOn = FeatureModule.expose.isEnabled
        let anyOverview = overviewOn || exposeOn
        func consumer(missionControl: Bool) -> Bool { missionControl ? overviewOn : exposeOn }

        for corner in ["tl", "tr", "bl", "br"] {
            let key = "wvous-\(corner)-corner"
            guard let value = readValue(dock, key, nil) as? NSNumber,
                  [2, 3].contains(value.intValue),
                  consumer(missionControl: value.intValue == 2) else { continue }
            changes.append(Change(area: .hotCorners, domain: dock, key: key, value: NSNumber(value: 0), needsDock: true))
        }

        for (key, missionControl) in [("showMissionControlGestureEnabled", true),
                                      ("showAppExposeGestureEnabled", false)] {
            guard consumer(missionControl: missionControl) else { continue }
            changes.append(Change(area: .gestures, domain: dock, key: key, value: kCFBooleanFalse as Any, needsDock: true))
        }
        if anyOverview {
            for domain in trackpadDomains {
                for key in ["TrackpadThreeFingerVertSwipeGesture", "TrackpadFourFingerVertSwipeGesture"] {
                    if let value = readValue(domain, key, nil) as? NSNumber, value.intValue != 0 {
                        changes.append(Change(area: .gestures, domain: domain, key: key, value: NSNumber(value: 0), needsDock: false))
                    }
                }
            }
        }
        if overviewOn {
            for domain in mouseDomains {
                let key = "MouseTwoFingerDoubleTapGesture"
                if let value = readValue(domain, key, nil) as? NSNumber, value.intValue == 3 {
                    changes.append(Change(area: .gestures, domain: domain, key: key, value: NSNumber(value: 0), needsDock: false))
                }
            }
        }

        // ⌃↑/⌃⇧↑ (32/34) are only worth taking while the overview module answers them; ⌃↓/⌃⇧↓
        // (33/35) while Exposé does. With those modules off, Apple's own Mission Control / App
        // Exposé stay reachable instead of the keys dying in our event tap.
        var symbolicIDs: [String] = []
        if FeatureModule.overview.isEnabled { symbolicIDs += ["32", "34"] }
        if FeatureModule.expose.isEnabled { symbolicIDs += ["33", "35"] }
        for id in symbolicIDs {
            let current = readValue(symbolic, "AppleSymbolicHotKeys", id) as? NSDictionary
            let disabled: NSMutableDictionary
            if let current {
                disabled = current.mutableCopy() as! NSMutableDictionary
            } else {
                disabled = ["value": ["parameters": symbolicDefaults[id]!.map { NSNumber(value: $0) },
                                      "type": "standard"] as NSDictionary]
            }
            disabled["enabled"] = kCFBooleanFalse
            changes.append(Change(area: .keyboardShortcuts, domain: symbolic, key: "AppleSymbolicHotKeys",
                                  subkey: id, value: disabled.copy(), needsDock: false))
        }
        return changes
    }

    /// Whether an owned setting still has a consumer. A module switched off takes its entry points
    /// back to the system even though the takeover (and its area) is still on.
    private static func isStillWanted(_ entry: Entry) -> Bool {
        switch entry.area {
        case .keyboardShortcuts:
            switch entry.subkey {
            case "32", "34": return FeatureModule.overview.isEnabled
            case "33", "35": return FeatureModule.expose.isEnabled
            default: return true
            }
        case .hotCorners:
            // The corner's original value says which surface it opened: 2 Mission Control,
            // 3 Application windows (Exposé).
            guard let original = entry.original.flatMap(decode) as? NSNumber else { return true }
            return original.intValue == 2 ? FeatureModule.overview.isEnabled : FeatureModule.expose.isEnabled
        case .gestures:
            switch entry.key {
            case "showMissionControlGestureEnabled": return FeatureModule.overview.isEnabled
            case "showAppExposeGestureEnabled": return FeatureModule.expose.isEnabled
            case "TrackpadThreeFingerVertSwipeGesture", "TrackpadFourFingerVertSwipeGesture":
                return FeatureModule.overview.isEnabled || FeatureModule.expose.isEnabled
            case "MouseTwoFingerDoubleTapGesture": return FeatureModule.overview.isEnabled
            default: return true
            }
        }
    }

    // MARK: - Restore plumbing

    private static func restoreEntry(_ entry: Entry, _ effects: inout Effects) {
        let current = readValue(entry.domain, entry.key, entry.subkey)
        guard isEqual(current, decode(entry.written)) else {
            HotkeyLog.write("native takeover: \(entry.label) was changed meanwhile (\(describe(current))); left as is")
            return
        }
        let original = entry.original.flatMap(decode)
        writeValue(original, entry.domain, entry.key, entry.subkey)
        effects.note(entry)
    }

    /// v1 zeroed every corner and wrote four `show*GestureKey` keys the Dock never reads.
    /// Give the corners back and delete those keys, then continue with a v2 snapshot.
    private static func migrateLegacySnapshot(_ effects: inout Effects) {
        guard let data = try? Data(contentsOf: snapshotURL),
              (try? JSONDecoder().decode(Snapshot.self, from: data)) == nil,
              let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: data)
        else { return }
        for (key, value) in legacy.corners {
            writeValue(NSNumber(value: value), dock, key, nil)
        }
        for key in ["showMissionControlGestureKey", "showAppExposeGestureKey",
                    "showDesktopGestureKey", "showLaunchpadGestureKey"] {
            writeValue(nil, dock, key, nil)
        }
        effects.dock = true
        try? FileManager.default.removeItem(at: snapshotURL)
        HotkeyLog.write("native takeover: migrated v1 snapshot, corners back to \(legacy.corners)")
    }

    // MARK: - Side effects (Dock restart / activateSettings), batched

    private struct Effects {
        var dock = false
        var activate = false

        mutating func note(_ entry: Entry) {
            if entry.needsDock { dock = true } else { activate = true }
        }

        func apply() {
            for domain in [NativeTakeover.dock, NativeTakeover.symbolic] + NativeTakeover.trackpadDomains + NativeTakeover.mouseDomains {
                CFPreferencesAppSynchronize(domain as CFString)
            }
            if activate { NativeTakeover.activateSettings() }
            if dock { NativeTakeover.restartDock() }
        }
    }

    private static let activateSettingsPath =
        "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"

    /// Makes symbolic hotkeys and trackpad/mouse settings take effect without logging out.
    private static func activateSettings() {
        guard FileManager.default.isExecutableFile(atPath: activateSettingsPath) else {
            HotkeyLog.write("native takeover: activateSettings missing; shortcuts apply after logout")
            return
        }
        run(activateSettingsPath, ["-u"], wait: 0)
    }

    /// The Dock reads its gesture and corner keys at launch; there is no live notification.
    /// Called at most once per apply/restore.
    private static func restartDock() {
        run("/usr/bin/killall", ["Dock"], wait: 0)
    }

    private static func run(_ path: String, _ arguments: [String], wait: TimeInterval) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return }
        guard wait > 0 else { return }
        let deadline = Date().addingTimeInterval(wait)
        while process.isRunning && Date() < deadline { usleep(50_000) }
    }

    // MARK: - Preferences I/O (CFPreferences: goes through cfprefsd, like System Settings)

    private static func readValue(_ domain: String, _ key: String, _ subkey: String?) -> Any? {
        let value = CFPreferencesCopyValue(key as CFString, domain as CFString,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let subkey else { return value }
        return (value as? NSDictionary)?[subkey]
    }

    private static func writeValue(_ value: Any?, _ domain: String, _ key: String, _ subkey: String?) {
        var stored: Any? = value
        if let subkey {
            let parent = (readValue(domain, key, nil) as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
                ?? NSMutableDictionary()
            if let value { parent[subkey] = value } else { parent.removeObject(forKey: subkey) }
            stored = parent.copy()
        }
        CFPreferencesSetValue(key as CFString, stored as CFPropertyList?, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func encode(_ value: Any) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: ["v": value], format: .binary, options: 0)
    }

    private static func decode(_ data: Data) -> Any? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])?["v"]
    }

    private static func isEqual(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return (a as AnyObject).isEqual(b)
        default: return false
        }
    }

    private static func describe(_ value: Any?) -> String {
        guard let value else { return "absent" }
        return String(describing: value).replacingOccurrences(of: "\n", with: " ")
    }

    private static func loadSnapshot() -> Snapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private static func saveSnapshot(_ snapshot: Snapshot) {
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: snapshotURL, options: .atomic)
    }

    // MARK: - Watchdog

    private static let watchdogFlag = "--native-takeover-watchdog"
    private static var watchdogEntryInstalled = false
    private static var watchdogSpawned = false

    /// Call first thing in `main.swift`, before `NSApplication` starts. In the watchdog process it
    /// never returns (it waits for the parent to die, restores if nobody re-owned the snapshot
    /// within 4 s, and exits). In the normal app it only records that the entry point exists, which
    /// is what allows `takeOver()` to spawn a watchdog at all.
    static func runWatchdogIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: watchdogFlag) else {
            watchdogEntryInstalled = true
            return
        }
        guard arguments.count > index + 1, let parent = Int32(arguments[index + 1]) else { exit(2) }
        while kill(parent, 0) == 0 || errno == EPERM { sleep(1) }
        // Give a relaunch (install.sh, login item, crash reporter restart) a moment to claim it.
        sleep(4)
        if let snapshot = loadSnapshot(), snapshot.ownerPID == parent {
            HotkeyLog.write("native takeover watchdog: AltSpace \(parent) is gone, restoring")
            restore()
        }
        exit(0)
    }

    private static func spawnWatchdogIfPossible() {
        guard watchdogEntryInstalled, !watchdogSpawned,
              let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = [watchdogFlag, String(getpid())]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil { watchdogSpawned = true }
    }
}
