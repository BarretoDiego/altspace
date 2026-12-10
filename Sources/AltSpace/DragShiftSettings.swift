// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
import Combine

/// Which mouse button (if any) must be held for a Drag gesture.
enum DragShiftMouseButton: String, Codable, CaseIterable, Identifiable {
    case none, left, right, either
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "No click needed")
        case .left: return String(localized: "Left button")
        case .right: return String(localized: "Right button")
        case .either: return String(localized: "Either button")
        }
    }
}

struct DragShiftTrigger: Codable, Equatable {
    var enabled = true
    /// Carbon modifier mask (⌃⌥⇧⌘) that must be held exactly.
    var modifiers: UInt32
    var mouseButton: DragShiftMouseButton = .none

    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text.isEmpty ? "—" : text
    }

    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        return flags
    }
}

struct DragShiftSettingsData: Codable, Equatable {
    // ⌃⇧ is the one two-key combination that neither Snap's shortcuts (both Rectangle sets and
    // the shipped table) nor AltSpace's own use as modifiers, so holding a shortcut's modifiers
    // never also starts a drag (`--windows-selftest` checks this). Resize is the same keys plus
    // a left-button drag: hold ⌃⇧ and move = move, add the button = resize.
    var move = DragShiftTrigger(modifiers: UInt32(controlKey) | UInt32(shiftKey))
    var resize = DragShiftTrigger(modifiers: UInt32(controlKey) | UInt32(shiftKey), mouseButton: .left)
    /// Resize from the edge/corner nearest the cursor instead of always the bottom-right corner.
    var useQuadrants = true
    /// Edge resistance against other windows and the screen edges.
    var snapToWindows = true
    var snapDistance: Double = 10
    /// Raise and focus the window when a gesture starts.
    var focusOnWindow = true
    /// Show a guide line where an edge snapped (uses the Snap footprint style).
    var showSnapGuides = true
    var ignoredApps: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DragShiftSettingsData()
        move = (try? c.decodeIfPresent(DragShiftTrigger.self, forKey: .move)) ?? d.move
        resize = (try? c.decodeIfPresent(DragShiftTrigger.self, forKey: .resize)) ?? d.resize
        useQuadrants = (try? c.decodeIfPresent(Bool.self, forKey: .useQuadrants)) ?? d.useQuadrants
        snapToWindows = (try? c.decodeIfPresent(Bool.self, forKey: .snapToWindows)) ?? d.snapToWindows
        snapDistance = (try? c.decodeIfPresent(Double.self, forKey: .snapDistance)) ?? d.snapDistance
        focusOnWindow = (try? c.decodeIfPresent(Bool.self, forKey: .focusOnWindow)) ?? d.focusOnWindow
        showSnapGuides = (try? c.decodeIfPresent(Bool.self, forKey: .showSnapGuides)) ?? d.showSnapGuides
        ignoredApps = (try? c.decodeIfPresent([String].self, forKey: .ignoredApps)) ?? d.ignoredApps
    }
}

final class DragShiftSettings: ObservableObject {
    static let shared = DragShiftSettings()
    static let fileName = "drag-settings.json"

    @Published var data: DragShiftSettingsData {
        didSet {
            guard data != oldValue else { return }
            WindowModulesStorage.save(data, to: Self.fileName)
            onChange?()
        }
    }

    var onChange: (() -> Void)?

    private init() {
        data = WindowModulesStorage.load(DragShiftSettingsData.self, from: Self.fileName) ?? DragShiftSettingsData()
    }

    func resetToDefaults() { data = DragShiftSettingsData() }

    func isIgnored(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return data.ignoredApps.contains(bundleID)
    }

    /// Snap and AltSpace shortcuts typed with exactly these modifiers. Typing one ends the drag
    /// (a key press cancels it), but holding the modifiers first moves the window under the
    /// cursor, so the Drag Keys page warns about them.
    static func overlappingShortcuts(modifiers: UInt32) -> [String] {
        guard modifiers != 0 else { return [] }
        let snap = SnapShortcutStore.shared.registrable
            .filter { $0.carbonFlags == modifiers }
            .compactMap { item in item.keyCode.map { SnapKeys.display(keyCode: $0, carbonFlags: item.carbonFlags) + " " + loc(item.action.title) } }
        let own = ShortcutStore.shared.items
            .filter { $0.enabled && $0.carbonFlags == modifiers }
            .map { SnapKeys.display(keyCode: $0.keyCode, carbonFlags: $0.carbonFlags) + " " + loc($0.title) }
        return snap + own
    }
}

// MARK: - Swift Shift import

enum DragShiftImport {
    static var preferencesExist: Bool { ForeignPreferences.read(WindowModules.swiftShiftBundleID) != nil }

    /// Swift Shift keeps each shortcut as JSON data: {"modifierFlagsRawValue": NSEvent flags, ...}.
    private static func modifiers(_ value: Any?) -> (UInt32, hasKey: Bool)? {
        var json: [String: Any]?
        if let data = value as? Data { json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
        if let string = value as? String, let data = string.data(using: .utf8) {
            json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let json, let raw = (json["modifierFlagsRawValue"] as? NSNumber)?.uintValue else { return nil }
        let flags = NSEvent.ModifierFlags(rawValue: raw)
        let hasKey = (json["keyCode"] as? NSNumber) != nil
        return (SnapKeys.carbon(from: flags), hasKey)
    }

    private static func button(_ value: Any?) -> DragShiftMouseButton {
        switch (value as? String)?.lowercased() {
        case "left": return .left
        case "right": return .right
        case "both": return .either
        default: return .none
        }
    }

    static func parse(_ prefs: [String: Any], into settings: inout DragShiftSettingsData) -> [String] {
        var notes: [String] = []
        let requireClick = ForeignPreferences.optionalBool(prefs["requireMouseClick"]) ?? false
        func trigger(_ name: String, current: DragShiftTrigger) -> DragShiftTrigger {
            var result = current
            if let (mods, hasKey) = modifiers(prefs["\(name)_keyboardShortcut"]), mods != 0 {
                result.modifiers = mods
                if hasKey {
                    notes.append(name == "Move" ? String(localized: "Move shortcut key (only its modifiers are used)")
                                                : String(localized: "Resize shortcut key (only its modifiers are used)"))
                }
            }
            let keyboard = ForeignPreferences.optionalBool(prefs["\(name)_keyboardEnabled"]) ?? true
            let mouse = ForeignPreferences.optionalBool(prefs["\(name)_mouseEnabled"]) ?? false
            result.enabled = keyboard || mouse
            result.mouseButton = mouse ? button(prefs["\(name)_mouseButton"]) : .none
            if requireClick && result.mouseButton == .none { result.mouseButton = .left }
            return result
        }
        settings.move = trigger("Move", current: settings.move)
        settings.resize = trigger("Resize", current: settings.resize)
        if let v = ForeignPreferences.optionalBool(prefs["useQuadrants"]) { settings.useQuadrants = v }
        if let v = ForeignPreferences.optionalBool(prefs["snapToWindows"]) { settings.snapToWindows = v }
        if let v = ForeignPreferences.optionalBool(prefs["focusOnApp"]) { settings.focusOnWindow = v }
        if let list = prefs["ignoredApps"] as? [String] {
            settings.ignoredApps = Array(Set(settings.ignoredApps).union(list)).sorted()
        }
        return notes
    }

    /// Import and return a one-line summary.
    @discardableResult
    static func run() -> String {
        guard let prefs = ForeignPreferences.read(WindowModules.swiftShiftBundleID) else {
            return String(localized: "Swift Shift preferences not found.")
        }
        var settings = DragShiftSettings.shared.data
        let notes = parse(prefs, into: &settings)
        DragShiftSettings.shared.data = settings
        let move = settings.move.display, resize = settings.resize.display
        let ignored = String(localized: "\(settings.ignoredApps.count) ignored apps")
        var text = String(localized: "Imported Swift Shift: move \(move), resize \(resize), \(ignored).")
        if !notes.isEmpty {
            let list = notes.joined(separator: ", ")
            text += " " + String(localized: "Not supported here: \(list).")
        }
        return text
    }
}
