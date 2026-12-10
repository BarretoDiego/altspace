// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine

/// On/off switches for the two window modules — Snap (Rectangle-style tiling) and Drag
/// (Swift Shift-style modifier drag).
///
/// Snap defaults ON: tiling is the module people expect to work out of the box, and a first
/// launch that does nothing reads as broken. On that first launch Rectangle's preferences are
/// imported (read-only — Rectangle's own defaults are never written) so the person keeps their
/// shortcuts, gaps and snap areas. Drag still defaults OFF.
///
/// Never two window managers at once: while Rectangle (Snap) or Swift Shift (Drag) runs, the
/// matching module does not act. Turning it on is refused (the Modules page offers to quit the
/// other app); a module that is already on — or comes on at launch — is *paused*: no hot keys,
/// no drag tracking, no event tap, until the other app quits, then it resumes by itself. The
/// pause is never stored: the saved flag stays the person's choice.
///
/// Lead wiring: call `WindowModules.shared.start()` once at launch (after Accessibility is
/// known), and set `SnapModule.onChange` to re-register Carbon hot keys.
final class WindowModules: ObservableObject {
    static let shared = WindowModules()

    static let snapKey = "modules.snap.enabled"
    static let dragKey = "modules.drag.enabled"
    private static let rectangleImportedKey = "modules.snap.importedRectangle"
    private static let swiftShiftImportedKey = "modules.drag.importedSwiftShift"

    static let rectangleBundleID = "com.knollsoft.Rectangle"
    /// Rectangle Pro: same shortcuts and drags as Rectangle.
    static let rectangleProBundleID = "com.knollsoft.Hookshot"
    static let swiftShiftBundleID = "com.pablopunk.Swift-Shift"

    enum Module: String, Identifiable {
        case snap, drag
        var id: String { rawValue }
        var competitorName: String { self == .snap ? "Rectangle" : "Swift Shift" }
        var competitorBundleID: String {
            self == .snap ? WindowModules.rectangleBundleID : WindowModules.swiftShiftBundleID
        }
        /// Every app that answers the same keys and drags (detection only; import reads Rectangle).
        var competitorBundleIDs: [String] {
            self == .snap ? [WindowModules.rectangleBundleID, WindowModules.rectangleProBundleID]
                          : [WindowModules.swiftShiftBundleID]
        }
    }

    /// What a module does right now, from the saved switch and whether its competitor runs.
    enum RunState: Equatable {
        case off, on, paused

        static func of(enabled: Bool, competitorRunning: Bool) -> RunState {
            guard enabled else { return .off }
            return competitorRunning ? .paused : .on
        }

        /// Turning a module on is refused while its competitor runs.
        static func canTurnOn(competitorRunning: Bool) -> Bool { !competitorRunning }
    }

    /// The person's switches (saved). What actually runs is `snapActive` / `dragActive`.
    @Published private(set) var snapEnabled: Bool
    @Published private(set) var dragEnabled: Bool
    /// Modules whose competitor is running now (kept current from the running-apps list).
    @Published private(set) var competitorsRunning: Set<Module> = []
    /// macOS tiling as last read (at launch, per Snap drag, when Settings asks).
    @Published private(set) var nativeTiling = NativeTiling.State.allOff

    var snapActive: Bool { runState(.snap) == .on }
    var dragActive: Bool { runState(.drag) == .on }

    func runState(_ module: Module) -> RunState {
        RunState.of(enabled: module == .snap ? snapEnabled : dragEnabled,
                    competitorRunning: competitorsRunning.contains(module))
    }
    /// Summary of the most recent automatic or manual import, for the settings view.
    @Published var lastImportSummary: String?
    /// Imported Rectangle shortcuts that use a combination AltSpace itself also uses (stock
    /// Rectangle ⌃⌥←/→ against Space switching, for example). Snap wins by default; the settings
    /// page offers to give those keys back to AltSpace instead.
    @Published var lastImportCollisions: [SnapRectangleImport.Collision] = []

    private var started = false
    private var runningAppsObservation: NSKeyValueObservation?

    private init() {
        let defaults = UserDefaults.standard
        snapEnabled = Self.initialSnapEnabled(defaults)
        dragEnabled = defaults.bool(forKey: Self.dragKey)
        competitorsRunning = Self.readCompetitors()
        // KVO on the running-apps list also covers menu-bar-only apps such as Rectangle, which
        // launch/terminate notifications do not reliably report.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshCompetitors() }
        }
    }

    private static func readCompetitors() -> Set<Module> {
        Set([Module.snap, .drag].filter { module in
            module.competitorBundleIDs.contains { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
            }
        })
    }

    /// Re-reads which competitors run; pauses or resumes the affected modules.
    func refreshCompetitors() {
        let now = Self.readCompetitors()
        guard now != competitorsRunning else { return }
        let before = (snap: snapActive, drag: dragActive)
        competitorsRunning = now
        guard started, before != (snap: snapActive, drag: dragActive) else { return }
        if before.snap != snapActive {
            NSLog("AltSpace: Snap \(snapActive ? "resumed" : "paused while Rectangle runs")")
        }
        if before.drag != dragActive {
            NSLog("AltSpace: Drag \(dragActive ? "resumed" : "paused while Swift Shift runs")")
        }
        start()
        SnapModule.notifyChange()
    }

    /// Publishes the tiling state Snap just read (only when it changed).
    func noteNativeTiling(_ state: NativeTiling.State) {
        if state != nativeTiling { nativeTiling = state }
    }

    func refreshNativeTiling() { noteNativeTiling(NativeTiling.read()) }

    /// Snap is on unless the person turned it off. On a machine that never ran AltSpace there is
    /// no stored flag: it starts on when Rectangle's preferences can be inherited or when no
    /// other snapping app is live, and stays off only for the one bad case — Rectangle running
    /// right now with nothing to import — where two apps would act on the same drag.
    private static func initialSnapEnabled(_ defaults: UserDefaults) -> Bool {
        if let saved = defaults.object(forKey: snapKey) as? Bool { return saved }
        if defaults.bool(forKey: rectangleImportedKey) || SnapRectangleImport.preferencesExist { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: rectangleBundleID).isEmpty
    }

    /// Apply the saved flags: install snap-area monitors and the drag event tap as needed.
    /// Idempotent; safe to call again after Accessibility is granted.
    func start() {
        if !started {
            started = true
            SnapShortcutStore.shared.onChange = { SnapModule.notifyChange() }
            SnapSettings.shared.onChange = {
                SnapAreaTracker.shared.update()
            }
            DragShiftSettings.shared.onChange = { DragShiftModule.shared.update() }
            importRectanglePreferencesIfNeeded()
            refreshNativeTiling()
        }
        SnapAreaTracker.shared.update()
        DragShiftModule.shared.update()
    }

    /// First launch with Snap on: carry Rectangle's shortcuts/settings over, once. Reads
    /// Rectangle's domain, writes only AltSpace's own files.
    private func importRectanglePreferencesIfNeeded() {
        let defaults = UserDefaults.standard
        guard snapEnabled, !defaults.bool(forKey: Self.rectangleImportedKey),
              SnapRectangleImport.preferencesExist else { return }
        let report = SnapRectangleImport.run()
        defaults.set(true, forKey: Self.rectangleImportedKey)
        noteImport(report)
    }

    /// Shows an import's outcome (summary and key collisions) on the settings page.
    func noteImport(_ report: SnapRectangleImport.Report) {
        lastImportSummary = report.summary
        lastImportCollisions = report.collisions
    }

    /// Resolves import collisions in AltSpace's favour: the colliding Snap shortcuts are
    /// left unassigned (they can be given other keys on the Shortcuts page).
    func giveCollidingKeysToAltSpace() {
        let actions = Set(lastImportCollisions.map(\.action))
        let items = SnapShortcutStore.shared.items.map { item -> SnapShortcut in
            guard actions.contains(item.action) else { return item }
            return SnapShortcut(action: item.action, keyCode: nil, carbonFlags: 0, enabled: item.enabled)
        }
        SnapShortcutStore.shared.replaceAll(items)
        lastImportCollisions = []
    }

    // MARK: Toggling

    /// Turn Snap on/off. The first time it is turned on and Rectangle's preferences exist, they
    /// are imported automatically (shortcuts, gaps, repeat mode, snap areas, ignored apps…).
    /// Refused while Rectangle runs: `snapEnabled` stays false and the caller offers to quit it.
    func setSnap(_ on: Bool) {
        guard on != snapEnabled else { return }
        if on {
            refreshCompetitors()
            guard RunState.canTurnOn(competitorRunning: competitorsRunning.contains(.snap)) else { return }
            importRectanglePreferencesIfNeeded()
        }
        snapEnabled = on
        UserDefaults.standard.set(on, forKey: Self.snapKey)
        start()
        SnapModule.notifyChange()
    }

    /// Turn Drag on/off; the first time, Swift Shift's preferences are imported when present.
    /// Refused while Swift Shift runs, like `setSnap`.
    func setDrag(_ on: Bool) {
        guard on != dragEnabled else { return }
        if on {
            refreshCompetitors()
            guard RunState.canTurnOn(competitorRunning: competitorsRunning.contains(.drag)) else { return }
        }
        if on, !UserDefaults.standard.bool(forKey: Self.swiftShiftImportedKey), DragShiftImport.preferencesExist {
            let report = DragShiftImport.run()
            UserDefaults.standard.set(true, forKey: Self.swiftShiftImportedKey)
            lastImportSummary = report
        }
        dragEnabled = on
        UserDefaults.standard.set(on, forKey: Self.dragKey)
        start()
        SnapModule.onChange?()
    }

    // MARK: Competitors

    func runningCompetitor(for module: Module) -> NSRunningApplication? {
        module.competitorBundleIDs.lazy
            .compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated } }
            .first
    }

    func competitorInstalled(for module: Module) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: module.competitorBundleID) != nil
    }

    /// Ask the other app to quit (only ever on an explicit click).
    func quitCompetitor(for module: Module) {
        runningCompetitor(for: module)?.terminate()
    }
}

// MARK: - Reading another app's preferences

enum ForeignPreferences {
    /// Every key/value in another app's preferences domain (non-sandboxed apps only).
    static func read(_ domain: String) -> [String: Any]? {
        let id = domain as CFString
        CFPreferencesAppSynchronize(id)
        guard let keys = CFPreferencesCopyKeyList(id, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String],
              !keys.isEmpty,
              let values = CFPreferencesCopyMultiple(keys as CFArray, id, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                as? [String: Any] else { return nil }
        return values
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    /// Rectangle's tri-state bools are stored as 0 (unset) / 1 (on) / 2 (off); plain bools too.
    static func optionalBool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            switch number.intValue {
            case 1: return true
            case 2: return false
            default: return nil
            }
        }
        return nil
    }
}

// MARK: - Rectangle import

enum SnapRectangleImport {
    struct Report {
        var shortcuts = 0
        var cleared: [String] = []
        var settings: [String] = []
        var unsupported: [String] = []
        /// Imported shortcuts whose combination AltSpace's own table also uses.
        var collisions: [Collision] = []

        var summary: String {
            var parts = [String(localized: "Imported \(shortcuts) Rectangle shortcuts")]
            if !cleared.isEmpty { parts.append(String(localized: "\(cleared.count) left unassigned as in Rectangle")) }
            if !settings.isEmpty {
                let list = settings.joined(separator: ", ")
                parts.append(String(localized: "settings: \(list)"))
            }
            var text = parts.joined(separator: "; ") + "."
            if !unsupported.isEmpty {
                let list = unsupported.sorted().joined(separator: ", ")
                text += " " + String(localized: "Not supported here: \(list).")
            }
            if !collisions.isEmpty {
                text += " " + String(localized: "\(collisions.count) shortcuts also used by AltSpace (Snap’s key wins while Snap is on).")
            }
            return text
        }
    }

    struct Collision: Equatable, Identifiable {
        let action: SnapAction
        let altSpaceTitle: String
        let keys: String
        var id: String { action.rawValue }
    }

    static var preferencesExist: Bool { ForeignPreferences.read(WindowModules.rectangleBundleID) != nil }

    // ⌃ ⌥ ⇧ ⌘ in Carbon terms
    private static let ctrl = UInt32(1 << 12), opt = UInt32(1 << 11), shift = UInt32(1 << 9), cmd = UInt32(1 << 8)

    /// Rectangle's built-in defaults, used for actions the person never touched (Rectangle
    /// stores only changed shortcuts). Two sets: "recommended" (⌃⌥) and Spectacle-style (⌥⌘).
    static func stockDefaults(recommended: Bool) -> [SnapAction: (UInt32, UInt32)] {
        if recommended {
            return [
                .leftHalf: (123, ctrl | opt), .rightHalf: (124, ctrl | opt),
                .bottomHalf: (125, ctrl | opt), .topHalf: (126, ctrl | opt),
                .bottomLeft: (38, ctrl | opt), .bottomRight: (40, ctrl | opt),
                .topLeft: (32, ctrl | opt), .topRight: (34, ctrl | opt),
                .maximize: (36, ctrl | opt), .maximizeHeight: (126, ctrl | opt | shift),
                .previousDisplay: (123, ctrl | opt | cmd), .nextDisplay: (124, ctrl | opt | cmd),
                .larger: (24, ctrl | opt), .smaller: (27, ctrl | opt),
                .center: (8, ctrl | opt), .restore: (51, ctrl | opt),
                .firstThird: (2, ctrl | opt), .firstTwoThirds: (14, ctrl | opt), .centerThird: (3, ctrl | opt),
                .lastTwoThirds: (17, ctrl | opt), .lastThird: (5, ctrl | opt), .centerTwoThirds: (15, ctrl | opt),
            ]
        }
        return [
            .leftHalf: (123, opt | cmd), .rightHalf: (124, opt | cmd),
            .maximize: (3, opt | cmd), .maximizeHeight: (126, ctrl | opt | shift),
            .previousDisplay: (123, ctrl | opt | cmd), .nextDisplay: (124, ctrl | opt | cmd),
            .larger: (124, ctrl | opt | shift), .smaller: (123, ctrl | opt | shift),
            .bottomHalf: (125, opt | cmd), .topHalf: (126, opt | cmd), .center: (8, opt | cmd),
            .bottomLeft: (123, ctrl | shift | cmd), .bottomRight: (124, ctrl | shift | cmd),
            .topLeft: (123, ctrl | cmd), .topRight: (124, ctrl | cmd),
            .restore: (51, ctrl | opt),
        ]
    }

    /// Rectangle's numeric action ids (used inside its snap-area config).
    static let actionByNumber: [Int: SnapAction] = [
        0: .leftHalf, 1: .rightHalf, 2: .maximize, 3: .maximizeHeight, 4: .previousDisplay, 5: .nextDisplay,
        8: .larger, 9: .smaller, 10: .bottomHalf, 11: .topHalf, 12: .center, 13: .bottomLeft, 14: .bottomRight,
        15: .topLeft, 16: .topRight, 19: .restore, 20: .firstThird, 21: .firstTwoThirds, 22: .centerThird,
        23: .lastTwoThirds, 24: .lastThird, 25: .moveLeft, 26: .moveRight, 27: .moveUp, 28: .moveDown,
        29: .almostMaximize, 30: .centerHalf, 31: .firstFourth, 32: .secondFourth, 33: .thirdFourth,
        34: .lastFourth, 35: .firstThreeFourths, 36: .lastThreeFourths, 37: .topLeftSixth, 38: .topCenterSixth,
        39: .topRightSixth, 40: .bottomLeftSixth, 41: .bottomCenterSixth, 42: .bottomRightSixth,
        58: .topLeftEighth, 59: .topCenterLeftEighth, 60: .topCenterRightEighth, 61: .topRightEighth,
        62: .bottomLeftEighth, 63: .bottomCenterLeftEighth, 64: .bottomCenterRightEighth, 65: .bottomRightEighth,
        84: .centerTwoThirds,
    ]

    private static func carbon(fromCocoa raw: Int) -> UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(raw))
        return SnapKeys.carbon(from: flags)
    }

    /// Parse Rectangle's preferences into our shortcut table and settings, without writing.
    static func parse(_ prefs: [String: Any], into settings: inout SnapSettingsData,
                      shortcuts: inout [SnapShortcut]) -> Report {
        var report = Report()
        let recommended = ForeignPreferences.optionalBool(prefs["alternateDefaultShortcuts"]) ?? true
        let stock = stockDefaults(recommended: recommended)

        // Shortcuts
        var table = [SnapAction: SnapShortcut]()
        for action in SnapAction.allCases {
            if let entry = prefs[action.rawValue] as? [String: Any] {
                if let code = (entry["keyCode"] as? NSNumber)?.uint32Value,
                   let mods = (entry["modifierFlags"] as? NSNumber)?.intValue {
                    table[action] = SnapShortcut(action: action, keyCode: code, carbonFlags: carbon(fromCocoa: mods), enabled: true)
                    report.shortcuts += 1
                } else {
                    // Present but empty: the person cleared it in Rectangle. Keep it cleared.
                    table[action] = SnapShortcut(action: action, keyCode: nil, carbonFlags: 0, enabled: true)
                    report.cleared.append(action.title)
                }
            } else if let (code, flags) = stock[action] {
                table[action] = SnapShortcut(action: action, keyCode: code, carbonFlags: flags, enabled: true)
                report.shortcuts += 1
            } else {
                table[action] = SnapShortcut(action: action, keyCode: nil, carbonFlags: 0, enabled: true)
            }
        }
        shortcuts = SnapAction.allCases.compactMap { table[$0] }

        // Shortcut-shaped keys for features we do not have (Todo mode, ninths, eighths, tiling…).
        let ours = Set(SnapAction.allCases.map(\.rawValue))
        for (key, value) in prefs where !ours.contains(key) {
            if let dict = value as? [String: Any],
               let code = (dict["keyCode"] as? NSNumber)?.uint32Value,
               let mods = (dict["modifierFlags"] as? NSNumber)?.intValue {
                report.unsupported.append("\(key) (\(SnapKeys.display(keyCode: code, carbonFlags: carbon(fromCocoa: mods))))")
            }
        }

        // Behaviour
        if let mode = (prefs["subsequentExecutionMode"] as? NSNumber)?.intValue {
            switch mode {
            case 0: settings.repeatMode = .cycleSizes
            case 1: settings.repeatMode = .adjacentDisplay
            case 2: settings.repeatMode = .none
            case 3: settings.repeatMode = .adjacentDisplayOrCycle
            case 4: settings.repeatMode = .cycleDisplays
            case 5:
                settings.repeatMode = .cycleSizes
                report.unsupported.append(String(localized: "repeated commands mode \(mode) (using “cycle sizes”)"))
            case 6:
                settings.repeatMode = .none
                report.unsupported.append(String(localized: "repeated commands mode \(mode) (using “do nothing”)"))
            default:
                report.unsupported.append(String(localized: "repeated commands mode \(mode) (kept AltSpace’s setting)"))
            }
            report.settings.append(String(localized: "repeated commands"))
        }
        if let gap = ForeignPreferences.double(prefs["gapSize"]) {
            settings.gaps.inner = CGFloat(max(0, gap)); report.settings.append(String(localized: "gaps"))
        }
        if let v = ForeignPreferences.double(prefs["screenEdgeGapTop"]) { settings.gaps.top = CGFloat(v) }
        if let v = ForeignPreferences.double(prefs["screenEdgeGapBottom"]) { settings.gaps.bottom = CGFloat(v) }
        if let v = ForeignPreferences.double(prefs["screenEdgeGapLeft"]) { settings.gaps.left = CGFloat(v) }
        if let v = ForeignPreferences.double(prefs["screenEdgeGapRight"]) { settings.gaps.right = CGFloat(v) }
        if let v = ForeignPreferences.optionalBool(prefs["applyGapsToMaximize"]) { settings.gapsOnMaximize = v }
        if let w = ForeignPreferences.double(prefs["almostMaximizeWidth"]), w > 0, w <= 1 {
            settings.almostMaximizeWidth = w; report.settings.append(String(localized: "almost-maximize size"))
        }
        if let h = ForeignPreferences.double(prefs["almostMaximizeHeight"]), h > 0, h <= 1 { settings.almostMaximizeHeight = h }
        if let step = ForeignPreferences.double(prefs["sizeOffset"]), step > 0 {
            settings.sizeStep = step; report.settings.append(String(localized: "size step"))
        } else if let step = ForeignPreferences.double(prefs["widthStepSize"]), step > 0 {
            settings.sizeStep = step; report.settings.append(String(localized: "size step"))
        }
        if let stage = ForeignPreferences.double(prefs["stageSize"]), stage > 0 { settings.stageSize = stage }
        if let always = ForeignPreferences.optionalBool(prefs["alwaysAccountForStage"]), always { settings.stageMode = .always }

        // Snap areas
        if let snapping = ForeignPreferences.optionalBool(prefs["windowSnapping"]) {
            settings.dragToSnap = snapping; report.settings.append(String(localized: "snap by dragging"))
        }
        if let v = ForeignPreferences.optionalBool(prefs["unsnapRestore"]) { settings.restoreSizeOnUnsnap = v }
        if let v = ForeignPreferences.optionalBool(prefs["footprintFade"]) { settings.animateFootprint = v }
        if let v = ForeignPreferences.double(prefs["footprintAnimationDurationMultiplier"]), v > 0 {
            settings.animateFootprint = true
        }
        if let v = prefs["footprintBlur"] as? NSNumber { settings.blurFootprint = v.boolValue }
        if let v = ForeignPreferences.double(prefs["footprintAlpha"]), v > 0, v <= 1 { settings.footprintOpacity = v }
        if let v = ForeignPreferences.optionalBool(prefs["hapticFeedbackOnSnap"]) { settings.hapticFeedback = v }
        if let v = ForeignPreferences.double(prefs["snapEdgeMarginTop"]) { settings.snapMargin = max(1, v) }
        if let v = ForeignPreferences.double(prefs["cornerSnapAreaSize"]), v > 0 { settings.cornerSize = v }
        if let v = ForeignPreferences.double(prefs["shortEdgeSnapAreaSize"]), v > 0 { settings.shortEdgeSize = v }
        if let landscape = snapAreas(prefs["landscapeSnapAreas"], dropped: &report.unsupported, label: String(localized: "landscape")) {
            settings.landscapeAreas = landscape; report.settings.append(String(localized: "snap areas"))
        }
        if let portrait = snapAreas(prefs["portraitSnapAreas"], dropped: &report.unsupported, label: String(localized: "portrait")) {
            settings.portraitAreas = portrait
        }

        // Ignored apps
        var ignored = Set(settings.ignoredApps)
        if let json = prefs["disabledApps"] as? String, let data = json.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            ignored.formUnion(list)
        } else if let list = prefs["disabledApps"] as? [String] {
            ignored.formUnion(list)
        }
        if let json = prefs["fullIgnoreBundleIds"] as? String, let data = json.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            ignored.formUnion(list)
        }
        if ignored.count != settings.ignoredApps.count {
            settings.ignoredApps = ignored.sorted(); report.settings.append(String(localized: "ignored apps"))
        }

        // Features not built here
        if ForeignPreferences.optionalBool(prefs["todo"]) == true || prefs["todoMode"] != nil {
            report.unsupported.append(String(localized: "Todo mode"))
        }
        return report
    }

    /// Rectangle stores snap areas as a JSON array alternating edge number and {action|compound}.
    /// Areas whose action or compound has no counterpart here are left empty and named in
    /// `dropped`, so nothing disappears silently.
    static func snapAreas(_ value: Any?, dropped: inout [String], label: String) -> [String: SnapAreaChoice]? {
        guard let json = value as? String, json != "null", let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count >= 2 else { return nil }
        var result: [String: SnapAreaChoice] = [:]
        for edge in SnapEdge.allCases { result[SnapSettingsData.key(edge)] = SnapAreaChoice.none }
        var index = 0
        while index + 1 < array.count {
            defer { index += 2 }
            guard let edgeNumber = (array[index] as? NSNumber)?.intValue, let edge = SnapEdge(rawValue: edgeNumber),
                  let config = array[index + 1] as? [String: Any] else { continue }
            let name = loc(edge.title).lowercased()
            if let number = (config["action"] as? NSNumber)?.intValue {
                if let action = actionByNumber[number] {
                    result[SnapSettingsData.key(edge)] = .act(action)
                } else {
                    dropped.append(String(localized: "\(label) \(name) snap area (action \(number))"))
                }
            } else if let number = (config["compound"] as? NSNumber)?.intValue {
                if let compound = SnapCompound(rawValue: number), compound.isRectangleCompound {
                    result[SnapSettingsData.key(edge)] = .compound(compound)
                } else {
                    dropped.append(String(localized: "\(label) \(name) snap area (compound \(number))"))
                }
            }
        }
        return result
    }

    /// Imported shortcuts that use a combination AltSpace's own table also uses.
    static func collisions(in shortcuts: [SnapShortcut], against altSpace: [Shortcut]) -> [Collision] {
        shortcuts.compactMap { item in
            guard item.enabled, let code = item.keyCode, item.carbonFlags != 0,
                  let own = altSpace.first(where: {
                      $0.enabled && $0.keyCode == code && $0.carbonFlags == item.carbonFlags
                  }) else { return nil }
            return Collision(action: item.action, altSpaceTitle: own.title,
                             keys: SnapKeys.display(keyCode: code, carbonFlags: item.carbonFlags))
        }
    }

    /// Read Rectangle's preferences and write them into Snap's settings and shortcut table.
    @discardableResult
    static func run() -> Report {
        guard let prefs = ForeignPreferences.read(WindowModules.rectangleBundleID) else {
            return Report(unsupported: [String(localized: "Rectangle preferences not found")])
        }
        var settings = SnapSettings.shared.data
        var shortcuts = SnapShortcutStore.shared.items
        var report = parse(prefs, into: &settings, shortcuts: &shortcuts)
        report.collisions = collisions(in: shortcuts, against: ShortcutStore.shared.items)
        SnapSettings.shared.data = settings
        SnapShortcutStore.shared.replaceAll(shortcuts)
        return report
    }
}

// MARK: - Export / import of AltSpace's own window-module config

struct WindowModulesConfigFile: Codable {
    var version = 1
    var snap: SnapSettingsData
    var shortcuts: [SnapShortcut]
    var drag: DragShiftSettingsData

    static func current() -> WindowModulesConfigFile {
        WindowModulesConfigFile(snap: SnapSettings.shared.data, shortcuts: SnapShortcutStore.shared.items,
                                drag: DragShiftSettings.shared.data)
    }

    func apply() {
        SnapSettings.shared.data = snap
        SnapShortcutStore.shared.replaceAll(shortcuts)
        DragShiftSettings.shared.data = drag
    }

    static func export(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(current()).write(to: url, options: .atomic)
    }

    static func load(from url: URL) throws -> WindowModulesConfigFile {
        try JSONDecoder().decode(WindowModulesConfigFile.self, from: Data(contentsOf: url))
    }
}
