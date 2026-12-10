// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// Takes the native ways of entering Mission Control / App Exposé away while AltSpace runs, and
/// gives them back — exactly — when it quits.
///
/// Three areas, each with its own toggle (`native.takeOver.<area>`, master switch
/// `native.takeOver`). Only settings AltSpace can actually replace are taken: with the overview
/// module off, Apple's Mission Control entry points stay with the system; same for Exposé.
///
/// | area | domain / key | change |
/// |---|---|---|
/// | `hotCorners` (on) | `com.apple.dock` `wvous-{tl,tr,bl,br}-corner` | 2 (Mission Control) / 3 (Application windows) → 0 while the consumer module is on; `HotCorners` then watches the pointer and opens ours (top-left = Spaces overview). Lock screen, Quick Note… are never touched |
/// | `gestures` (off by default) | `com.apple.dock` `showMissionControlGestureEnabled`, `showAppExposeGestureEnabled`; trackpad `Trackpad{Three,Four}FingerVertSwipeGesture`; mouse `MouseTwoFingerDoubleTapGesture` | → off. Off by default: nothing of ours listens to a trackpad swipe, so the native gesture stays and `MissionControlOverlay` dismisses and replaces what it opens |
/// | `keyboardShortcuts` (on) | `com.apple.symbolichotkeys` `AppleSymbolicHotKeys` 32/34 (⌃↑, ⌃⇧↑), 33/35 (⌃↓, ⌃⇧↓) | nested `enabled = 0` while the overview (32/34) / Exposé (33/35) module is on |
///
/// Show Desktop (36/37), Launchpad and the Space-switching shortcuts (79–82) are never touched.
///
/// Three records make "exactly as it was" survive anything:
/// - the **snapshot** (`native-takeover.json`): every key we changed, original and written value;
/// - the **ledger** (AltSpace default `native.takeOver.ledger`, label → original), written
///   *before* each system write, so a lost snapshot still knows what to give back — and so a
///   key that merely *looks* disabled is never mistaken for ours;
/// - **kept by user** (`native.takeOver.keptByUser`): a key the person changed back while we
///   owned it is theirs; it is not taken again until they turn its area (or the master) on again.
///
/// Restore only writes keys that still hold our value. With no snapshot and an empty ledger it
/// writes nothing and leaves the Dock alone.
///
/// Builds before the ledger disabled keys without recording them. The first run of this build
/// on a Mac where AltSpace ran before adopts every key that holds our "off" value, recording the
/// macOS factory value as its original (corners: the value in the old `hot-corners.json`).
///
/// Safety nets: `restore()` on quit and on SIGTERM (main.swift); a watchdog process that restores
/// if AltSpace dies without relaunching; and `reconcileOnLaunch()`.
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

        /// Gestures stay with the system unless the person asks: nothing of ours answers a
        /// trackpad swipe, so taking it would only kill it.
        var defaultEnabled: Bool { self != .gestures }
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

    /// Master switch (shared with `Preferences.takeOverNative`). The *only* switch behind
    /// "AltSpace owns the native Mission Control": `MissionControlOverlay.replaceNative` reads it.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "native.takeOver") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "native.takeOver")
            lastMaster = newValue
        }
    }

    private static var lastMaster = UserDefaults.standard.object(forKey: "native.takeOver") as? Bool ?? true
    private static var masterObserver: NSObjectProtocol?
    private static var masterTimer: Timer?

    /// Called on the main thread after any path flips the switch.
    static var onMasterChange: (() -> Void)?

    /// The one way to flip the switch: writes it, applies or undoes the takeover right away and
    /// re-registers the shortcuts. Idempotent.
    static func setMaster(_ on: Bool) {
        let changed = on != isEnabled
        isEnabled = on
        if changed {
            if on {
                liveEngine().forgetKeptByUser(area: nil)
                takeOver()
            } else {
                restore()
            }
        }
        onMasterChange?()
        FeatureModules.onChange?()
    }

    /// Picks up writes that did not go through `setMaster`: in-process ones (Ajustes › General)
    /// through the notification, and `defaults write` from outside — which posts nothing in this
    /// process (and the dotted key cannot be KVO-observed) — through a cheap 3 s check.
    static func observeMasterSwitch() {
        guard masterObserver == nil else { return }
        lastMaster = isEnabled
        masterObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in masterMayHaveChanged() }
        let timer = Timer(timeInterval: 3, repeats: true) { _ in masterMayHaveChanged() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        masterTimer = timer
    }

    private static func masterMayHaveChanged() {
        let now = isEnabled
        guard now != lastMaster else { return }
        lastMaster = now
        if now { takeOver() } else { restore() }
        onMasterChange?()
        FeatureModules.onChange?()
        HotkeyLog.write("native takeover: master switch changed outside the app → \(now)")
    }

    static func isAreaEnabled(_ area: Area) -> Bool {
        UserDefaults.standard.object(forKey: "native.takeOver.\(area.rawValue)") as? Bool ?? area.defaultEnabled
    }

    /// Persists the per-area toggle and applies it right away. Turning an area on is the person
    /// asking for it again: keys they had kept for themselves in it are taken again.
    static func setArea(_ area: Area, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "native.takeOver.\(area.rawValue)")
        if enabled { liveEngine().forgetKeptByUser(area: area) }
        takeOver()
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
    fileprivate struct LegacySnapshot: Codable {
        var corners: [String: Int]
        var gestures: [String: Bool]
        var takenAt: Date
    }

    /// `hot-corners.json`, written by builds where `HotCorners` changed the Dock by itself.
    fileprivate struct LegacyCorners: Codable {
        struct Taken: Codable { var corner: String; var value: Int; var modifier: Int }
        var taken: [Taken]
    }

    static var snapshotURL: URL {
        if let path = ProcessInfo.processInfo.environment["ALTSPACE_TAKEOVER_SNAPSHOT"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return supportDirectory.appendingPathComponent("native-takeover.json")
    }

    fileprivate static var supportDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/AltSpace")
    }

    /// True while a snapshot exists (something is owned).
    static var isActive: Bool { FileManager.default.fileExists(atPath: snapshotURL.path) }

    static var status: Status {
        guard let snapshot = liveEngine().loadSnapshot() else {
            return Status(isActive: isActive, owned: [], keys: [:], takenAt: nil)
        }
        var keys: [Area: [String]] = [:]
        for entry in snapshot.entries { keys[entry.area, default: []].append(entry.label) }
        let owned = Area.allCases.filter { keys[$0] != nil }
        return Status(isActive: true, owned: owned, keys: keys, takenAt: snapshot.takenAt)
    }

    // MARK: - Apply

    /// Brings the system in line with the toggles and modules: owns what is wanted, gives back
    /// the rest. Idempotent — a second call with nothing to change writes nothing. The Dock
    /// restart is coalesced (~1 s), so flipping several modules restarts it once.
    @discardableResult
    static func takeOver() -> Bool {
        var engine = liveEngine()
        let effects = engine.apply()
        perform(effects, immediately: false)
        HotCorners.shared.update(engine.ownedCorners())
        if engine.store.snapshotData != nil { spawnWatchdogIfPossible() }
        return true
    }

    /// Puts every owned key back the way it was and forgets the snapshot. Idempotent; with
    /// nothing recorded it writes nothing.
    static func restore() {
        var engine = liveEngine()
        let effects = engine.restoreAll()
        perform(effects, immediately: true)
        HotCorners.shared.update([])
    }

    /// Called first at launch: claim what a previous run left (crash, kill, reinstall), adopt
    /// what an older build left unrecorded, give back what is no longer wanted.
    static func reconcileOnLaunch() {
        _ = LiveStore.shared                 // fixes `ranBefore` before launch writes anything
        observeMasterSwitch()
        takeOver()
    }

    private static func liveEngine() -> Engine {
        Engine(store: LiveStore.shared, context: .live, log: { HotkeyLog.write("native takeover: \($0)") })
    }

    // MARK: - Side effects (Dock restart / activateSettings)

    struct Effects: Equatable {
        var dock = false
        var activate = false

        mutating func note(needsDock: Bool) {
            if needsDock { dock = true } else { activate = true }
        }
    }

    private static var pendingDockRestart: DispatchWorkItem?

    private static func perform(_ effects: Effects, immediately: Bool) {
        for domain in Engine.domains { CFPreferencesAppSynchronize(domain as CFString) }
        if effects.activate { activateSettings() }
        if effects.dock || (immediately && pendingDockRestart != nil) {
            pendingDockRestart?.cancel()
            pendingDockRestart = nil
            if immediately {
                restartDock()
            } else {
                let work = DispatchWorkItem {
                    pendingDockRestart = nil
                    restartDock()
                }
                pendingDockRestart = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
            }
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
        run(activateSettingsPath, ["-u"])
    }

    /// The Dock reads its gesture and corner keys at launch; there is no live notification.
    private static func restartDock() {
        run("/usr/bin/killall", ["Dock"])
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // MARK: - Watchdog

    private static let watchdogFlag = "--native-takeover-watchdog"
    private static var watchdogEntryInstalled = false
    private static var watchdogSpawned = false

    /// Call first thing in `main.swift`. In the watchdog process it never returns (it waits for
    /// the parent to die, restores if nobody re-owned the snapshot within 4 s, and exits). In the
    /// normal app it only records that the entry point exists.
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
        if let snapshot = liveEngine().loadSnapshot(), snapshot.ownerPID == parent {
            HotkeyLog.write("native takeover watchdog: AltSpace \(parent) is gone, restoring")
            restore()
        }
        HotkeyLog.flush()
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

// MARK: - Store

/// Everything the takeover reads and writes, so the logic runs against an in-memory fake in
/// `--takeover-selftest` without touching a real preference.
protocol NativeTakeoverStore: AnyObject {
    /// A system preference (`CFPreferences`, current user, any host).
    func read(_ domain: String, _ key: String) -> Any?
    /// Writes (nil deletes) a system preference and synchronises it.
    func write(_ value: Any?, _ domain: String, _ key: String)
    /// `native-takeover.json`; nil removes it.
    var snapshotData: Data? { get set }
    /// `hot-corners.json` from older builds, if present.
    var legacyCornersData: Data? { get }
    /// Moves `hot-corners.json` aside once it has been folded into the snapshot.
    func retireLegacyCorners()
    /// AltSpace's own defaults (ledger, kept-by-user).
    func own(_ key: String) -> Any?
    func setOwn(_ value: Any?, _ key: String)
    /// Some AltSpace build ran on this Mac before this process started.
    var ranBefore: Bool { get }
}

private final class LiveStore: NativeTakeoverStore {
    static let shared = LiveStore()
    let ranBefore: Bool

    private var legacyCornersURL: URL { NativeTakeover.supportDirectory.appendingPathComponent("hot-corners.json") }

    private init() {
        let defaults = UserDefaults.standard
        let files = FileManager.default
        ranBefore = defaults.object(forKey: "didShowSetup") != nil
            || defaults.object(forKey: "native.takeOver") != nil
            || files.fileExists(atPath: NativeTakeover.snapshotURL.path)
            || files.fileExists(atPath: NativeTakeover.supportDirectory.appendingPathComponent("hot-corners.json").path)
    }

    func read(_ domain: String, _ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    func write(_ value: Any?, _ domain: String, _ key: String) {
        CFPreferencesSetValue(key as CFString, value as CFPropertyList?, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    var snapshotData: Data? {
        get { try? Data(contentsOf: NativeTakeover.snapshotURL) }
        set {
            let url = NativeTakeover.snapshotURL
            guard let newValue else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? newValue.write(to: url, options: .atomic)
        }
    }

    var legacyCornersData: Data? { try? Data(contentsOf: legacyCornersURL) }

    func retireLegacyCorners() {
        let files = FileManager.default
        guard files.fileExists(atPath: legacyCornersURL.path) else { return }
        let aside = legacyCornersURL.appendingPathExtension("migrated")
        try? files.removeItem(at: aside)
        try? files.moveItem(at: legacyCornersURL, to: aside)
    }

    func own(_ key: String) -> Any? { UserDefaults.standard.object(forKey: key) }

    func setOwn(_ value: Any?, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        // The ledger must be on disk before the system write it guards.
        CFPreferencesAppSynchronize((Bundle.main.bundleIdentifier ?? "app.altspace.AltSpace") as CFString)
    }
}

// MARK: - Engine

extension NativeTakeover {
    /// The inputs that decide what is wanted.
    struct Context {
        var master: Bool
        var areas: Set<Area>
        var overview: Bool
        var expose: Bool

        static var live: Context {
            Context(master: NativeTakeover.isEnabled,
                    areas: Set(Area.allCases.filter(NativeTakeover.isAreaEnabled)),
                    overview: FeatureModule.overview.isEnabled,
                    expose: FeatureModule.expose.isEnabled)
        }
    }

    /// One key we know how to take and give back.
    struct Slot {
        enum Kind: Equatable {
            case corner(String)                       // "tl"…
            case dockGesture(missionControl: Bool)
            case trackpad(threeFinger: Bool)
            case mouse
            case symbolic(String)                     // "32"…
        }
        var kind: Kind
        var area: Area
        var domain: String
        var key: String
        var subkey: String?
        var needsDock: Bool

        var label: String { subkey.map { "\(domain) \(key).\($0)" } ?? "\(domain) \(key)" }
    }

    struct Engine {
        let store: NativeTakeoverStore
        var context: Context
        var log: (String) -> Void
        private(set) var effects = Effects()

        init(store: NativeTakeoverStore, context: Context, log: @escaping (String) -> Void) {
            self.store = store
            self.context = context
            self.log = log
        }

        static let dock = "com.apple.dock"
        static let symbolic = "com.apple.symbolichotkeys"
        static let symbolicKey = "AppleSymbolicHotKeys"
        static let trackpadDomains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        static let mouseDomains = ["com.apple.AppleMultitouchMouse", "com.apple.driver.AppleBluetoothMultitouch.mouse"]
        static var domains: [String] { [dock, symbolic] + trackpadDomains + mouseDomains }

        static let ledgerKey = "native.takeOver.ledger"
        static let ledgerVersionKey = "native.takeOver.ledgerVersion"
        static let keptKey = "native.takeOver.keptByUser"

        /// Factory parameters of the symbolic hotkeys, for an entry that does not exist yet.
        static let symbolicDefaults: [String: [Int]] = [
            "32": [65535, 126, 8_650_752],   // Mission Control ⌃↑
            "34": [65535, 126, 8_781_824],   // Mission Control (slow) ⌃⇧↑
            "33": [65535, 125, 8_650_752],   // Application windows ⌃↓
            "35": [65535, 125, 8_781_824],   // Application windows (slow) ⌃⇧↓
        ]

        static let slots: [Slot] = {
            var slots: [Slot] = []
            for corner in ["tl", "tr", "bl", "br"] {
                slots.append(Slot(kind: .corner(corner), area: .hotCorners, domain: dock,
                                  key: "wvous-\(corner)-corner", needsDock: true))
            }
            slots.append(Slot(kind: .dockGesture(missionControl: true), area: .gestures, domain: dock,
                              key: "showMissionControlGestureEnabled", needsDock: true))
            slots.append(Slot(kind: .dockGesture(missionControl: false), area: .gestures, domain: dock,
                              key: "showAppExposeGestureEnabled", needsDock: true))
            for domain in trackpadDomains {
                slots.append(Slot(kind: .trackpad(threeFinger: true), area: .gestures, domain: domain,
                                  key: "TrackpadThreeFingerVertSwipeGesture", needsDock: false))
                slots.append(Slot(kind: .trackpad(threeFinger: false), area: .gestures, domain: domain,
                                  key: "TrackpadFourFingerVertSwipeGesture", needsDock: false))
            }
            for domain in mouseDomains {
                slots.append(Slot(kind: .mouse, area: .gestures, domain: domain,
                                  key: "MouseTwoFingerDoubleTapGesture", needsDock: false))
            }
            for id in ["32", "34", "33", "35"] {
                slots.append(Slot(kind: .symbolic(id), area: .keyboardShortcuts, domain: symbolic,
                                  key: symbolicKey, subkey: id, needsDock: false))
            }
            return slots
        }()

        // MARK: Slot semantics

        /// The key holds the value we write when we take it.
        func isOff(_ slot: Slot, _ value: Any?) -> Bool {
            switch slot.kind {
            case .corner, .trackpad, .mouse: return (value as? NSNumber)?.intValue == 0
            case .dockGesture: return (value as? NSNumber)?.boolValue == false
            case .symbolic: return ((value as? NSDictionary)?["enabled"] as? NSNumber)?.boolValue == false
            }
        }

        /// What we write to take the key, or nil when it is not ours to take (a corner set to
        /// Quick Note, a swipe already off).
        func target(_ slot: Slot, _ current: Any?) -> Any? {
            guard !isOff(slot, current) else { return nil }
            switch slot.kind {
            case .corner:
                guard let value = (current as? NSNumber)?.intValue, value == 2 || value == 3 else { return nil }
                return NSNumber(value: 0)
            case .dockGesture:
                return kCFBooleanFalse as Any
            case .trackpad:
                guard current is NSNumber else { return nil }
                return NSNumber(value: 0)
            case .mouse:
                guard (current as? NSNumber)?.intValue == 3 else { return nil }
                return NSNumber(value: 0)
            case let .symbolic(id):
                let disabled = (current as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
                    ?? ["value": ["parameters": Self.symbolicDefaults[id]!.map { NSNumber(value: $0) },
                                  "type": "standard"] as NSDictionary]
                disabled["enabled"] = kCFBooleanFalse
                return disabled.copy()
            }
        }

        /// The macOS factory value, for a key an older build turned off without recording it.
        /// Nil when unknown (corners: the original only lives in the old `hot-corners.json`).
        func factory(_ slot: Slot, _ current: Any?) -> Any?? {
            switch slot.kind {
            case .corner:
                return nil
            case .dockGesture:
                return .some(kCFBooleanTrue as Any)
            case let .trackpad(threeFinger):
                // With three-finger drag on, macOS moves the vertical swipe to four fingers.
                if threeFinger, (store.read(slot.domain, "TrackpadThreeFingerDrag") as? NSNumber)?.boolValue == true {
                    return .some(NSNumber(value: 0))
                }
                return .some(NSNumber(value: 2))
            case .mouse:
                return .some(NSNumber(value: 3))
            case .symbolic:
                guard let enabled = (current as? NSDictionary)?.mutableCopy() as? NSMutableDictionary else { return nil }
                enabled["enabled"] = kCFBooleanTrue
                return .some(enabled.copy())
            }
        }

        /// Whether the takeover wants this key, judged on the value the system had before us.
        func wants(_ slot: Slot, original: Any?) -> Bool {
            guard context.master, context.areas.contains(slot.area) else { return false }
            switch slot.kind {
            case let .corner(position):
                guard let value = (original as? NSNumber)?.intValue,
                      let surface = HotCorners.surface(position: position, original: value) else { return false }
                return surface == .overview ? context.overview : context.expose
            case let .dockGesture(missionControl):
                return missionControl ? context.overview : context.expose
            case .trackpad:
                return context.overview || context.expose
            case .mouse:
                return context.overview
            case let .symbolic(id):
                return id == "32" || id == "34" ? context.overview : context.expose
            }
        }

        static func slot(for entry: Entry) -> Slot? {
            slots.first { $0.domain == entry.domain && $0.key == entry.key && $0.subkey == entry.subkey }
        }

        // MARK: Public operations

        /// Owns what is wanted, gives back what is not.
        mutating func apply() -> Effects {
            effects = Effects()
            var snapshot = prepare()

            var kept: [Entry] = []
            let keptByUser = self.keptByUser
            for entry in snapshot.entries {
                guard let slot = Self.slot(for: entry) else {
                    giveBack(entry)
                    continue
                }
                let current = read(slot)
                guard isOff(slot, current) else {
                    // Changed back behind our back: the person's choice wins, now and later.
                    log("\(entry.label) changed to \(describe(current)) by the person; theirs now")
                    keep(entry.label)
                    forget(entry.label)
                    continue
                }
                if wants(slot, original: decode(entry.original)) && !keptByUser.contains(entry.label) {
                    kept.append(entry)
                } else {
                    giveBack(entry)
                }
            }
            snapshot.entries = kept

            for slot in Self.slots where !snapshot.entries.contains(where: { $0.label == slot.label }) {
                guard !self.keptByUser.contains(slot.label) else { continue }
                let current = read(slot)
                guard wants(slot, original: current), let value = target(slot, current),
                      let written = encode(value) else { continue }
                let entry = Entry(area: slot.area, domain: slot.domain, key: slot.key, subkey: slot.subkey,
                                  original: current.flatMap(encode), written: written, needsDock: slot.needsDock)
                // Ledger and snapshot first, then the write: a crash in between leaves a record.
                remember(entry)
                snapshot.entries.append(entry)
                snapshot.ownerPID = getpid()
                save(snapshot)
                write(value, slot)
                effects.note(needsDock: slot.needsDock)
                log("\(entry.label) \(describe(current)) → \(describe(value))")
            }

            snapshot.ownerPID = getpid()
            save(snapshot)
            return effects
        }

        /// Gives back everything recorded (snapshot or ledger), whatever the toggles say.
        mutating func restoreAll() -> Effects {
            effects = Effects()
            let snapshot = prepare()
            for entry in snapshot.entries.reversed() { giveBack(entry) }
            if !snapshot.entries.isEmpty { log("restored \(snapshot.entries.count) setting(s)") }
            store.snapshotData = nil
            return effects
        }

        /// Areas switched on again by the person: keys they kept become takeable.
        func forgetKeptByUser(area: Area?) {
            let remaining = keptByUser.filter { label in
                guard let area else { return false }
                return Self.slots.first { $0.label == label }.map { $0.area != area } ?? false
            }
            store.setOwn(remaining.isEmpty ? nil : remaining.sorted(), Self.keptKey)
        }

        func loadSnapshot() -> Snapshot? {
            guard let data = store.snapshotData else { return nil }
            return try? JSONDecoder().decode(Snapshot.self, from: data)
        }

        /// Corners currently owned, for `HotCorners`.
        func ownedCorners() -> [HotCorners.Corner] {
            (loadSnapshot()?.entries ?? []).compactMap { entry in
                guard let slot = Self.slot(for: entry), case let .corner(position) = slot.kind,
                      let original = (decode(entry.original) as? NSNumber)?.intValue,
                      let surface = HotCorners.surface(position: position, original: original) else { return nil }
                return HotCorners.Corner(position: position, surface: surface)
            }
        }

        // MARK: Recovery

        /// Everything recorded, merged: snapshot (v1 migrated), legacy adoption, ledger.
        private mutating func prepare() -> Snapshot {
            migrateLegacySnapshot()
            cleanJunkSymbolicKeys()
            var snapshot = loadSnapshot() ?? Snapshot(entries: [], takenAt: Date(), ownerPID: getpid())
            adoptUnrecorded(&snapshot)
            adoptFromLedger(&snapshot)
            return snapshot
        }

        /// Once per Mac: keys an older build turned off without a record become ours, with the
        /// factory value (corners: `hot-corners.json`) as original — so quitting gives them back.
        private mutating func adoptUnrecorded(_ snapshot: inout Snapshot) {
            guard store.own(Self.ledgerVersionKey) == nil else { return }
            defer {
                store.retireLegacyCorners()
                store.setOwn(1, Self.ledgerVersionKey)
            }
            guard store.ranBefore else { return }

            var originals: [String: Any] = [:]       // label → original value
            if let data = store.legacyCornersData,
               let legacy = try? JSONDecoder().decode(LegacyCorners.self, from: data) {
                for taken in legacy.taken { originals["\(Self.dock) \(taken.corner)"] = NSNumber(value: taken.value) }
            }
            for slot in Self.slots where !snapshot.entries.contains(where: { $0.label == slot.label }) {
                let current = read(slot)
                guard isOff(slot, current) else { continue }
                let original: Any?
                if let recorded = originals[slot.label] {
                    original = recorded
                } else if case let .some(known) = factory(slot, current) {
                    original = known
                } else {
                    continue
                }
                guard !isEqual(original, current), let written = current.flatMap(encode) else { continue }
                let entry = Entry(area: slot.area, domain: slot.domain, key: slot.key, subkey: slot.subkey,
                                  original: original.flatMap(encode), written: written, needsDock: slot.needsDock)
                remember(entry)
                snapshot.entries.append(entry)
                log("adopted \(slot.label) left off by an older build (original \(describe(original)))")
            }
            save(snapshot)
        }

        /// A key in the ledger but missing from the snapshot (snapshot lost in a crash): if it
        /// still holds our value it is ours, with the ledger's original.
        private mutating func adoptFromLedger(_ snapshot: inout Snapshot) {
            let ledger = self.ledger
            guard !ledger.isEmpty else { return }
            var changed = false
            for (label, originalData) in ledger where !snapshot.entries.contains(where: { $0.label == label }) {
                guard let slot = Self.slots.first(where: { $0.label == label }) else {
                    forget(label)
                    continue
                }
                let current = read(slot)
                guard isOff(slot, current), let written = current.flatMap(encode) else {
                    forget(label)                    // no longer holds our value: not ours
                    continue
                }
                snapshot.entries.append(Entry(area: slot.area, domain: slot.domain, key: slot.key, subkey: slot.subkey,
                                              original: originalData.isEmpty ? nil : originalData,
                                              written: written, needsDock: slot.needsDock))
                changed = true
                log("recovered \(label) from the ledger")
            }
            if changed { save(snapshot) }
        }

        /// Puts one key back if it still holds our value.
        private mutating func giveBack(_ entry: Entry) {
            let slot = Self.slot(for: entry)
            let current = slot.map { read($0) } ?? readRaw(entry.domain, entry.key, entry.subkey)
            let ours = slot.map { isOff($0, current) } ?? isEqual(current, decode(entry.written))
            guard ours else {
                log("\(entry.label) was changed meanwhile (\(describe(current))); left as is")
                keep(entry.label)
                forget(entry.label)
                return
            }
            var original = decode(entry.original)
            if let slot {
                // Never "restore" to the off value itself (a record made by an older build).
                if isOff(slot, original), case let .some(known) = factory(slot, current) { original = known }
                // Symbolic hotkeys: only the `enabled` flag is ours; keep the current binding.
                if case .symbolic = slot.kind, let originalDict = original as? NSDictionary,
                   let merged = (current as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
                    merged["enabled"] = originalDict["enabled"] ?? kCFBooleanTrue
                    original = merged.copy()
                }
            }
            if let slot { write(original, slot) } else { writeRaw(original, entry.domain, entry.key, entry.subkey) }
            forget(entry.label)
            effects.note(needsDock: entry.needsDock)
            log("\(entry.label) → \(describe(original))")
        }

        /// v1 zeroed every corner and wrote four `show*GestureKey` keys the Dock never reads.
        private mutating func migrateLegacySnapshot() {
            guard let data = store.snapshotData,
                  (try? JSONDecoder().decode(Snapshot.self, from: data)) == nil,
                  let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: data) else { return }
            for (key, value) in legacy.corners { store.write(NSNumber(value: value), Self.dock, key) }
            for key in ["showMissionControlGestureKey", "showAppExposeGestureKey",
                        "showDesktopGestureKey", "showLaunchpadGestureKey"] {
                store.write(nil, Self.dock, key)
            }
            effects.dock = true
            store.snapshotData = nil
            log("migrated v1 snapshot, corners back to \(legacy.corners)")
        }

        /// An older fallback wrote `AppleSymbolicHotKeys["32.enabled"] = 1` instead of the nested
        /// flag. Those children mean nothing to macOS; remove them.
        private mutating func cleanJunkSymbolicKeys() {
            guard let all = store.read(Self.symbolic, Self.symbolicKey) as? NSDictionary else { return }
            let junk = all.allKeys.compactMap { $0 as? String }.filter { key in
                guard key.hasSuffix(".enabled") else { return false }
                return Int(key.dropLast(".enabled".count)) != nil
            }
            guard !junk.isEmpty, let cleaned = all.mutableCopy() as? NSMutableDictionary else { return }
            cleaned.removeObjects(forKeys: junk)
            store.write(cleaned.copy(), Self.symbolic, Self.symbolicKey)
            effects.activate = true
            log("removed stray \(junk.sorted().joined(separator: ", ")) from \(Self.symbolicKey)")
        }

        // MARK: Ledger / kept-by-user

        private var ledger: [String: Data] {
            (store.own(Self.ledgerKey) as? [String: Data]) ?? [:]
        }

        private func remember(_ entry: Entry) {
            var ledger = self.ledger
            ledger[entry.label] = entry.original ?? Data()
            store.setOwn(ledger, Self.ledgerKey)
        }

        private func forget(_ label: String) {
            var ledger = self.ledger
            guard ledger.removeValue(forKey: label) != nil else { return }
            store.setOwn(ledger.isEmpty ? nil : ledger, Self.ledgerKey)
        }

        var keptByUser: Set<String> {
            Set((store.own(Self.keptKey) as? [String]) ?? [])
        }

        private func keep(_ label: String) {
            var kept = keptByUser
            guard kept.insert(label).inserted else { return }
            store.setOwn(kept.sorted(), Self.keptKey)
        }

        // MARK: I/O helpers

        private func read(_ slot: Slot) -> Any? {
            readRaw(slot.domain, slot.key, slot.subkey)
        }

        private func readRaw(_ domain: String, _ key: String, _ subkey: String?) -> Any? {
            let value = store.read(domain, key)
            guard let subkey else { return value }
            return (value as? NSDictionary)?[subkey]
        }

        private func write(_ value: Any?, _ slot: Slot) {
            writeRaw(value, slot.domain, slot.key, slot.subkey)
        }

        private func writeRaw(_ value: Any?, _ domain: String, _ key: String, _ subkey: String?) {
            guard let subkey else {
                store.write(value, domain, key)
                return
            }
            let parent = (store.read(domain, key) as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
                ?? NSMutableDictionary()
            if let value { parent[subkey] = value } else { parent.removeObject(forKey: subkey) }
            store.write(parent.copy(), domain, key)
        }

        private func save(_ snapshot: Snapshot) {
            guard !snapshot.entries.isEmpty else {
                store.snapshotData = nil
                return
            }
            store.snapshotData = try? JSONEncoder().encode(snapshot)
        }

        private func encode(_ value: Any) -> Data? {
            try? PropertyListSerialization.data(fromPropertyList: ["v": value], format: .binary, options: 0)
        }

        private func decode(_ data: Data?) -> Any? {
            guard let data else { return nil }
            return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])?["v"]
        }

        private func isEqual(_ a: Any?, _ b: Any?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (a?, b?): return (a as AnyObject).isEqual(b)
            default: return false
            }
        }

        private func describe(_ value: Any?) -> String {
            guard let value else { return "absent" }
            return String(describing: value).replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "    ", with: "")
        }
    }
}

// MARK: - Self-test (`--takeover-selftest`)

/// In-memory preferences, snapshot and AltSpace defaults: the self-test never reads or writes a
/// real preference, file or the Dock.
private final class FakeTakeoverStore: NativeTakeoverStore {
    var prefs: [String: [String: Any]]
    var snapshotData: Data?
    var legacyCornersData: Data?
    var ownDefaults: [String: Any] = [:]
    var ranBefore: Bool
    var writes = 0

    init(prefs: [String: [String: Any]], ranBefore: Bool, legacyCorners: String? = nil) {
        self.prefs = prefs
        self.ranBefore = ranBefore
        legacyCornersData = legacyCorners.map { Data($0.utf8) }
    }

    func read(_ domain: String, _ key: String) -> Any? { prefs[domain]?[key] }

    func write(_ value: Any?, _ domain: String, _ key: String) {
        writes += 1
        var bucket = prefs[domain] ?? [:]
        bucket[key] = value
        prefs[domain] = bucket
    }

    func retireLegacyCorners() { legacyCornersData = nil }
    func own(_ key: String) -> Any? { ownDefaults[key] }
    func setOwn(_ value: Any?, _ key: String) { ownDefaults[key] = value }

    var state: NSDictionary { prefs as NSDictionary }
}

extension NativeTakeover {
    struct SelfTestResult {
        var report: String
        var passed: Bool
    }

    static func selfTest() -> SelfTestResult {
        var lines: [String] = []
        var failures = 0
        func check(_ condition: Bool, _ name: String) {
            lines.append("\(condition ? "ok  " : "FAIL") \(name)")
            if !condition { failures += 1 }
        }

        let dock = Engine.dock, symbolic = Engine.symbolic
        let trackpad = Engine.trackpadDomains, mouse = Engine.mouseDomains
        func hotkey(_ id: String, _ enabled: Bool) -> NSDictionary {
            ["enabled": enabled as NSNumber,
             "value": ["parameters": Engine.symbolicDefaults[id]!.map { NSNumber(value: $0) }, "type": "standard"] as NSDictionary]
        }
        func hotkeys(_ enabled: Bool, extra: [String: Any] = [:]) -> NSDictionary {
            var all: [String: Any] = ["36": hotkey("32", true), "79": hotkey("33", true)]
            for id in ["32", "33", "34", "35"] { all[id] = hotkey(id, enabled) }
            for (key, value) in extra { all[key] = value }
            return all as NSDictionary
        }
        /// A Mac as it leaves the factory, with the top-left corner set to Mission Control.
        func factoryMac() -> [String: [String: Any]] {
            var prefs: [String: [String: Any]] = [
                dock: ["wvous-tl-corner": NSNumber(value: 2), "wvous-tl-modifier": NSNumber(value: 0),
                       "wvous-br-corner": NSNumber(value: 14), "wvous-bl-corner": NSNumber(value: 13)],
                symbolic: [Engine.symbolicKey: hotkeys(true)],
            ]
            for domain in trackpad {
                prefs[domain] = ["TrackpadThreeFingerVertSwipeGesture": NSNumber(value: 2),
                                 "TrackpadFourFingerVertSwipeGesture": NSNumber(value: 2),
                                 "TrackpadThreeFingerDrag": NSNumber(value: false)]
            }
            for domain in mouse { prefs[domain] = ["MouseTwoFingerDoubleTapGesture": NSNumber(value: 3)] }
            return prefs
        }
        let defaultAreas = Set(Area.allCases.filter { $0.defaultEnabled })
        func context(overview: Bool = true, expose: Bool = true, master: Bool = true,
                     areas: Set<Area>? = nil) -> Context {
            Context(master: master, areas: areas ?? defaultAreas, overview: overview, expose: expose)
        }
        func engine(_ store: FakeTakeoverStore, _ context: Context) -> Engine {
            Engine(store: store, context: context, log: { _ in })
        }
        func symbolicEnabled(_ store: FakeTakeoverStore, _ id: String) -> Bool? {
            (((store.prefs[symbolic]?[Engine.symbolicKey] as? NSDictionary)?[id] as? NSDictionary)?["enabled"] as? NSNumber)?.boolValue
        }
        func int(_ store: FakeTakeoverStore, _ domain: String, _ key: String) -> Int? {
            (store.prefs[domain]?[key] as? NSNumber)?.intValue
        }

        // 1. Fresh Mac, first run: takes corners + shortcuts (gestures stay: area off by default),
        //    quit gives back exactly what was there.
        do {
            let store = FakeTakeoverStore(prefs: factoryMac(), ranBefore: false)
            let before = store.state.copy() as! NSDictionary
            var e = engine(store, context())
            let effects = e.apply()
            check(int(store, dock, "wvous-tl-corner") == 0, "fresh: top-left corner taken")
            check(symbolicEnabled(store, "32") == false && symbolicEnabled(store, "35") == false, "fresh: ⌃↑/⌃↓ (32–35) disabled")
            check(int(store, trackpad[0], "TrackpadThreeFingerVertSwipeGesture") == 2, "fresh: trackpad swipe left alone (gestures off by default)")
            check(int(store, dock, "wvous-br-corner") == 14, "fresh: Quick Note corner untouched")
            check(effects.dock && effects.activate, "fresh: Dock restart + activateSettings requested")
            check((store.ownDefaults[Engine.ledgerKey] as? [String: Data])?.count == 5, "fresh: ledger records 5 keys before writing")
            check(e.ownedCorners() == [HotCorners.Corner(position: "tl", surface: .overview)], "fresh: corner handed to HotCorners (tl → overview)")
            let writes = store.writes
            var again = engine(store, context())
            let second = again.apply()
            check(store.writes == writes && second == Effects(), "fresh: second apply writes nothing")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(store.state.isEqual(before), "fresh: quit restores every preference exactly")
            check(store.snapshotData == nil && store.ownDefaults[Engine.ledgerKey] == nil, "fresh: snapshot and ledger cleared")
        }

        // 1b. Gestures area on, then off again.
        do {
            let store = FakeTakeoverStore(prefs: factoryMac(), ranBefore: false)
            let before = store.state.copy() as! NSDictionary
            var e = engine(store, context(areas: Set(Area.allCases)))
            _ = e.apply()
            check(int(store, trackpad[1], "TrackpadFourFingerVertSwipeGesture") == 0
                  && int(store, mouse[0], "MouseTwoFingerDoubleTapGesture") == 0
                  && (store.prefs[dock]?["showMissionControlGestureEnabled"] as? NSNumber)?.boolValue == false,
                  "gestures on: swipes, double tap and Dock gesture keys off")
            var off = engine(store, context())
            _ = off.apply()
            check(int(store, trackpad[1], "TrackpadFourFingerVertSwipeGesture") == 2
                  && store.prefs[dock]?["showMissionControlGestureEnabled"] == nil,
                  "gestures off: given back (absent key deleted again)")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(store.state.isEqual(before), "gestures: quit restores exactly")
        }

        // 2. This Mac: an older build left everything off with no snapshot (and stray
        //    "32.enabled" children), the corner's original only in hot-corners.json.
        do {
            var prefs = factoryMac()
            prefs[dock] = ["wvous-tl-corner": NSNumber(value: 0), "wvous-tl-modifier": NSNumber(value: 0),
                           "wvous-br-corner": NSNumber(value: 14), "wvous-bl-corner": NSNumber(value: 13),
                           "showMissionControlGestureEnabled": NSNumber(value: 0),
                           "showAppExposeGestureEnabled": NSNumber(value: 0)]
            prefs[symbolic] = [Engine.symbolicKey: hotkeys(false, extra: ["32.enabled": true as NSNumber, "33.enabled": true as NSNumber])]
            for domain in trackpad {
                prefs[domain] = ["TrackpadThreeFingerVertSwipeGesture": NSNumber(value: 0),
                                 "TrackpadFourFingerVertSwipeGesture": NSNumber(value: 0),
                                 "TrackpadThreeFingerDrag": NSNumber(value: false)]
            }
            for domain in mouse { prefs[domain] = ["MouseTwoFingerDoubleTapGesture": NSNumber(value: 0)] }
            let legacy = #"{"at":818556027.4,"taken":[{"modifier":0,"corner":"wvous-tl-corner","value":2,"surface":"overview"}]}"#
            let store = FakeTakeoverStore(prefs: prefs, ranBefore: true, legacyCorners: legacy)
            var launch = engine(store, context())
            _ = launch.apply()
            let symbols = store.prefs[symbolic]?[Engine.symbolicKey] as? NSDictionary
            check(symbols?["32.enabled"] == nil && symbols?["33.enabled"] == nil, "crippled: stray NN.enabled children removed")
            check(int(store, trackpad[0], "TrackpadThreeFingerVertSwipeGesture") == 2
                  && int(store, trackpad[1], "TrackpadFourFingerVertSwipeGesture") == 2
                  && int(store, mouse[1], "MouseTwoFingerDoubleTapGesture") == 3
                  && (store.prefs[dock]?["showAppExposeGestureEnabled"] as? NSNumber)?.boolValue == true,
                  "crippled: gestures given back at launch (factory 2/2/3, Dock gestures on)")
            check(symbolicEnabled(store, "32") == false && int(store, dock, "wvous-tl-corner") == 0,
                  "crippled: ⌃↑ and top-left still owned while running")
            check(launch.ownedCorners() == [HotCorners.Corner(position: "tl", surface: .overview)],
                  "crippled: top-left keeps working through HotCorners")
            check(store.legacyCornersData == nil, "crippled: hot-corners.json folded in and moved aside")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(["32", "33", "34", "35"].allSatisfy { symbolicEnabled(store, $0) == true },
                  "crippled: quit enables 32–35 (nested enabled)")
            check(int(store, dock, "wvous-tl-corner") == 2, "crippled: quit puts top-left back to 2")
            check((store.prefs[dock]?["showMissionControlGestureEnabled"] as? NSNumber)?.boolValue == true,
                  "crippled: Mission Control gesture on after quit")
            // Next launch on a healthy Mac: no adoption a second time.
            store.prefs[mouse[0]] = ["MouseTwoFingerDoubleTapGesture": NSNumber(value: 0)]   // the person turns it off
            var next = engine(store, context(areas: Set(Area.allCases)))
            _ = next.apply()
            _ = next.restoreAll()
            check(int(store, mouse[0], "MouseTwoFingerDoubleTapGesture") == 0, "crippled: adoption happens once; a later 'off' is the person's")
        }

        // 3. Crash: the watchdog restores from the snapshot; with the snapshot lost, the ledger
        //    still restores the real originals (not factory guesses).
        do {
            let store = FakeTakeoverStore(prefs: factoryMac(), ranBefore: false)
            let before = store.state.copy() as! NSDictionary
            var running = engine(store, context())
            _ = running.apply()
            var watchdog = engine(store, context())
            _ = watchdog.restoreAll()
            check(store.state.isEqual(before), "crash + watchdog: everything restored")

            var again = engine(store, context())
            _ = again.apply()
            store.snapshotData = nil                                        // snapshot lost
            var relaunch = engine(store, context())
            _ = relaunch.apply()
            check(relaunch.loadSnapshot()?.entries.count == 5, "lost snapshot: ledger re-owns 5 keys")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(store.state.isEqual(before), "lost snapshot: quit restores originals from the ledger")
        }

        // 4. The person's change wins, and keeps winning until they turn the area on again.
        do {
            let store = FakeTakeoverStore(prefs: factoryMac(), ranBefore: false)
            var e = engine(store, context())
            _ = e.apply()
            let all = (store.prefs[symbolic]?[Engine.symbolicKey] as! NSDictionary).mutableCopy() as! NSMutableDictionary
            all["32"] = hotkey("32", true)                                  // System Settings ticks ⌃↑ again
            store.prefs[symbolic]?[Engine.symbolicKey] = all.copy()
            var toggle = engine(store, context())
            _ = toggle.apply()
            check(symbolicEnabled(store, "32") == true, "user change: ⌃↑ not taken back")
            check(engine(store, context()).keptByUser.contains("\(symbolic) \(Engine.symbolicKey).32"), "user change: remembered")
            var relaunch = engine(store, context())
            _ = relaunch.apply()
            check(symbolicEnabled(store, "32") == true, "user change: still theirs on the next launch")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(symbolicEnabled(store, "32") == true && symbolicEnabled(store, "33") == true, "user change: quit leaves theirs, restores the rest")
            engine(store, context()).forgetKeptByUser(area: .keyboardShortcuts)
            var areaOn = engine(store, context())
            _ = areaOn.apply()
            check(symbolicEnabled(store, "32") == false, "user change: area switched on again takes it again")
        }

        // 5. A module switched off gives its keys back right away.
        do {
            let store = FakeTakeoverStore(prefs: factoryMac(), ranBefore: false)
            let before = store.state.copy() as! NSDictionary
            var e = engine(store, context())
            _ = e.apply()
            var overviewOff = engine(store, context(overview: false))
            let effects = overviewOff.apply()
            check(symbolicEnabled(store, "32") == true && symbolicEnabled(store, "34") == true, "module off: overview off gives ⌃↑ back")
            check(symbolicEnabled(store, "33") == false, "module off: ⌃↓ stays with Exposé")
            check(int(store, dock, "wvous-tl-corner") == 2 && effects.dock, "module off: top-left corner back to 2, Dock restart")
            check(overviewOff.ownedCorners().isEmpty, "module off: HotCorners stops watching")
            var bothOff = engine(store, context(overview: false, expose: false))
            _ = bothOff.apply()
            check(store.state.isEqual(before) && store.snapshotData == nil, "module off: both off = untouched Mac, no snapshot")
            var masterOff = engine(store, context(master: false))
            let none = masterOff.apply()
            check(none == Effects() && store.state.isEqual(before), "master off: nothing written")
            var restoreNothing = engine(store, context())
            let restoreEffects = restoreNothing.restoreAll()
            check(restoreEffects == Effects() && store.state.isEqual(before), "restore with no record: no writes, no Dock restart")
        }

        // 6. Corners: per-corner consumers, area toggle, exact restore.
        do {
            var prefs = factoryMac()
            prefs[dock]?["wvous-tr-corner"] = NSNumber(value: 3)
            prefs[dock]?["wvous-br-corner"] = NSNumber(value: 2)
            prefs[dock]?["wvous-br-modifier"] = NSNumber(value: 1_048_576)
            let store = FakeTakeoverStore(prefs: prefs, ranBefore: false)
            let before = store.state.copy() as! NSDictionary
            var e = engine(store, context())
            _ = e.apply()
            check(int(store, dock, "wvous-tl-corner") == 0 && int(store, dock, "wvous-tr-corner") == 0
                  && int(store, dock, "wvous-br-corner") == 0 && int(store, dock, "wvous-bl-corner") == 13,
                  "corners: 2/3 taken, lock-screen corner left")
            check(Set(e.ownedCorners().map { "\($0.position)=\($0.surface.rawValue)" }) == ["tl=overview", "tr=appExpose", "br=overview"],
                  "corners: tl → overview, 3 → Exposé, 2 → overview")
            check(int(store, dock, "wvous-br-modifier") == 1_048_576, "corners: modifier never written")
            var exposeOff = engine(store, context(expose: false))
            _ = exposeOff.apply()
            check(int(store, dock, "wvous-tr-corner") == 3, "corners: Exposé off gives the App Exposé corner back")
            var areaOff = engine(store, context(expose: false, areas: [.keyboardShortcuts]))
            _ = areaOff.apply()
            check(int(store, dock, "wvous-tl-corner") == 2 && areaOff.ownedCorners().isEmpty, "corners: area off gives every corner back")
            var quit = engine(store, context())
            _ = quit.restoreAll()
            check(store.state.isEqual(before), "corners: quit restores exactly")
        }

        // 7. Corner visits: dwell, one fire per visit, never over (or right after) ours.
        do {
            var visit = HotCorners.Visit()
            let dwell = HotCorners.Visit.dwell
            check(visit.sample("tl", now: 0, oursVisible: false) == nil
                  && visit.sample("tl", now: dwell / 2, oursVisible: false) == nil, "visit: no fire before the dwell")
            check(visit.sample("tl", now: dwell + 0.01, oursVisible: false) == "tl", "visit: fires after resting")
            let parked = (1...30).allSatisfy { visit.sample("tl", now: dwell + Double($0) * 0.08, oursVisible: $0 < 10) == nil }
            check(parked, "visit: parked pointer never re-fires (also after ours closes)")
            _ = visit.sample(nil, now: 5, oursVisible: false)
            _ = visit.sample("tl", now: 5.1, oursVisible: false)
            check(visit.sample("tl", now: 5.1 + dwell + 0.01, oursVisible: false) == "tl", "visit: leaving and coming back re-arms")
            var over = HotCorners.Visit()
            _ = over.sample("tr", now: 0, oursVisible: true)
            check(over.sample("tr", now: 1, oursVisible: false) == nil, "visit: arriving over our surface spends the visit")
            var swipe = HotCorners.Visit()
            _ = swipe.sample("bl", now: 0, oursVisible: false)
            _ = swipe.sample(nil, now: 0.08, oursVisible: false)
            check(swipe.sample("br", now: 0.16, oursVisible: false) == nil, "visit: a fast swipe through fires nothing")
            var modifier = HotCorners.Visit()
            _ = modifier.sample("tl", now: 0, oursVisible: false, modifierHeld: { _ in false })
            check(modifier.sample("tl", now: 1, oursVisible: false, modifierHeld: { _ in false }) == nil
                  && modifier.sample("tl", now: 1.1, oursVisible: false, modifierHeld: { _ in true }) == "tl",
                  "visit: waits for the corner's modifier while parked")
        }

        lines.append(failures == 0 ? "takeover selftest: all passed" : "takeover selftest: \(failures) failure(s)")
        return SelfTestResult(report: lines.joined(separator: "\n"), passed: failures == 0)
    }
}
