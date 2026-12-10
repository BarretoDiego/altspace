import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

// MARK: - Storage location

enum WindowModulesStorage {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AltSpace", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url(name), options: .atomic)
    }
}

// MARK: - Snap behaviour settings

/// What repeating the same half/corner shortcut does.
enum SnapRepeatMode: Int, Codable, CaseIterable, Identifiable {
    case none = 0
    case cycleSizes = 1
    case adjacentDisplay = 2
    case cycleDisplays = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .none: return "Do nothing"
        case .cycleSizes: return "Cycle sizes: ½ → ⅔ → ⅓"
        case .adjacentDisplay: return "Move to the adjacent display"
        case .cycleDisplays: return "Cycle through displays"
        }
    }
}

/// Leave room for the Stage Manager strip on the left edge.
enum SnapStageMode: Int, Codable, CaseIterable, Identifiable {
    case automatic = 0, always = 1, never = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .automatic: return "When Stage Manager is on"
        case .always: return "Always"
        case .never: return "Never"
        }
    }
}

struct SnapSettingsData: Codable, Equatable {
    var repeatMode: SnapRepeatMode = .cycleSizes
    var gaps = SnapGaps()
    var gapsOnMaximize = true
    var almostMaximizeWidth: Double = 0.9
    var almostMaximizeHeight: Double = 0.9
    var sizeStep: Double = 30
    var stageMode: SnapStageMode = .automatic
    var stageSize: Double = 190

    // Snap areas (drag a window to an edge)
    var dragToSnap = true
    var restoreSizeOnUnsnap = true
    var showFootprint = true
    var animateFootprint = true
    var blurFootprint = false
    /// Fill opacity of the footprint (the border is drawn stronger).
    var footprintOpacity: Double = 0.22
    /// "#RRGGBB"; nil follows the system accent colour.
    var footprintColorHex: String?
    var hapticFeedback = true
    /// "Snap before reaching edges": how close to the edge counts, in points.
    var snapMargin: Double = 5
    /// How far along an edge a corner reaches.
    var cornerSize: Double = 20
    /// Near-corner band on compound edges (quarters near corners).
    var shortEdgeSize: Double = 145
    var landscapeAreas: [String: SnapAreaChoice] = SnapSettingsData.defaultLandscape
    var portraitAreas: [String: SnapAreaChoice] = SnapSettingsData.defaultPortrait

    /// Bundle identifiers Snap leaves alone (shortcuts and dragging).
    var ignoredApps: [String] = []

    static let defaultLandscape: [String: SnapAreaChoice] = [
        key(.topLeft): .act(.topLeft), key(.top): .act(.maximize), key(.topRight): .act(.topRight),
        key(.left): .compound(.sideHalfWithCornerQuarters), key(.right): .compound(.rightHalfWithCornerQuarters),
        key(.bottomLeft): .act(.bottomLeft), key(.bottom): .compound(.thirds), key(.bottomRight): .act(.bottomRight),
    ]

    static let defaultPortrait: [String: SnapAreaChoice] = [
        key(.topLeft): .act(.topLeft), key(.top): .act(.maximize), key(.topRight): .act(.topRight),
        key(.left): .compound(.portraitThirdsSide), key(.right): .compound(.portraitThirdsSide),
        key(.bottomLeft): .act(.bottomLeft), key(.bottom): .compound(.halves), key(.bottomRight): .act(.bottomRight),
    ]

    static func key(_ edge: SnapEdge) -> String { String(edge.rawValue) }

    func choice(for edge: SnapEdge, portrait: Bool) -> SnapAreaChoice {
        (portrait ? portraitAreas : landscapeAreas)[Self.key(edge)] ?? .none
    }

    var geometryOptions: SnapGeometryOptions {
        var options = SnapGeometryOptions()
        options.almostMaximize = CGSize(width: almostMaximizeWidth, height: almostMaximizeHeight)
        options.sizeStep = CGFloat(sizeStep)
        options.gapsOnMaximize = gapsOnMaximize
        return options
    }

    init() {}

    // Tolerant decoding: a field added later never wipes the rest of the file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SnapSettingsData()
        repeatMode = (try? c.decodeIfPresent(SnapRepeatMode.self, forKey: .repeatMode)) ?? d.repeatMode
        gaps = (try? c.decodeIfPresent(SnapGaps.self, forKey: .gaps)) ?? d.gaps
        gapsOnMaximize = (try? c.decodeIfPresent(Bool.self, forKey: .gapsOnMaximize)) ?? d.gapsOnMaximize
        almostMaximizeWidth = (try? c.decodeIfPresent(Double.self, forKey: .almostMaximizeWidth)) ?? d.almostMaximizeWidth
        almostMaximizeHeight = (try? c.decodeIfPresent(Double.self, forKey: .almostMaximizeHeight)) ?? d.almostMaximizeHeight
        sizeStep = (try? c.decodeIfPresent(Double.self, forKey: .sizeStep)) ?? d.sizeStep
        stageMode = (try? c.decodeIfPresent(SnapStageMode.self, forKey: .stageMode)) ?? d.stageMode
        stageSize = (try? c.decodeIfPresent(Double.self, forKey: .stageSize)) ?? d.stageSize
        dragToSnap = (try? c.decodeIfPresent(Bool.self, forKey: .dragToSnap)) ?? d.dragToSnap
        restoreSizeOnUnsnap = (try? c.decodeIfPresent(Bool.self, forKey: .restoreSizeOnUnsnap)) ?? d.restoreSizeOnUnsnap
        showFootprint = (try? c.decodeIfPresent(Bool.self, forKey: .showFootprint)) ?? d.showFootprint
        animateFootprint = (try? c.decodeIfPresent(Bool.self, forKey: .animateFootprint)) ?? d.animateFootprint
        footprintOpacity = (try? c.decodeIfPresent(Double.self, forKey: .footprintOpacity)) ?? d.footprintOpacity
        footprintColorHex = (try? c.decodeIfPresent(String.self, forKey: .footprintColorHex)) ?? d.footprintColorHex
        blurFootprint = (try? c.decodeIfPresent(Bool.self, forKey: .blurFootprint)) ?? d.blurFootprint
        hapticFeedback = (try? c.decodeIfPresent(Bool.self, forKey: .hapticFeedback)) ?? d.hapticFeedback
        snapMargin = (try? c.decodeIfPresent(Double.self, forKey: .snapMargin)) ?? d.snapMargin
        cornerSize = (try? c.decodeIfPresent(Double.self, forKey: .cornerSize)) ?? d.cornerSize
        shortEdgeSize = (try? c.decodeIfPresent(Double.self, forKey: .shortEdgeSize)) ?? d.shortEdgeSize
        landscapeAreas = (try? c.decodeIfPresent([String: SnapAreaChoice].self, forKey: .landscapeAreas)) ?? d.landscapeAreas
        portraitAreas = (try? c.decodeIfPresent([String: SnapAreaChoice].self, forKey: .portraitAreas)) ?? d.portraitAreas
        ignoredApps = (try? c.decodeIfPresent([String].self, forKey: .ignoredApps)) ?? d.ignoredApps
    }
}

final class SnapSettings: ObservableObject {
    static let shared = SnapSettings()
    static let fileName = "snap-settings.json"

    @Published var data: SnapSettingsData {
        didSet {
            guard data != oldValue else { return }
            WindowModulesStorage.save(data, to: Self.fileName)
            onChange?()
        }
    }

    var onChange: (() -> Void)?

    private init() {
        data = WindowModulesStorage.load(SnapSettingsData.self, from: Self.fileName) ?? SnapSettingsData()
    }

    func resetToDefaults() { data = SnapSettingsData() }

    func isIgnored(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return data.ignoredApps.contains(bundleID)
    }

    /// Stage Manager inset to apply right now.
    var stageInset: CGFloat {
        switch data.stageMode {
        case .never: return 0
        case .always: return CGFloat(data.stageSize)
        case .automatic: return WindowAX.stageManagerEnabled ? CGFloat(data.stageSize) : 0
        }
    }
}

// MARK: - Key naming

enum SnapKeys {
    static let names: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
        43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "esc", 76: "⌤", 117: "⌦", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 120: "F2", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static func name(_ code: UInt32) -> String { names[code] ?? "key\(code)" }

    static func display(keyCode: UInt32, carbonFlags: UInt32) -> String {
        var text = ""
        if carbonFlags & UInt32(controlKey) != 0 { text += "⌃" }
        if carbonFlags & UInt32(optionKey) != 0 { text += "⌥" }
        if carbonFlags & UInt32(shiftKey) != 0 { text += "⇧" }
        if carbonFlags & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + name(keyCode)
    }

    static func carbon(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var value: UInt32 = 0
        if flags.contains(.control) { value |= UInt32(controlKey) }
        if flags.contains(.option) { value |= UInt32(optionKey) }
        if flags.contains(.shift) { value |= UInt32(shiftKey) }
        if flags.contains(.command) { value |= UInt32(cmdKey) }
        return value
    }

    static func cocoa(fromCarbon carbon: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbon & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbon & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbon & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    /// NSMenuItem key equivalent for display in the Window menu.
    static func keyEquivalent(_ code: UInt32) -> String? {
        func scalar(_ value: Int) -> String { String(Character(UnicodeScalar(value)!)) }
        switch code {
        case 123: return scalar(NSLeftArrowFunctionKey)
        case 124: return scalar(NSRightArrowFunctionKey)
        case 125: return scalar(NSDownArrowFunctionKey)
        case 126: return scalar(NSUpArrowFunctionKey)
        case 51: return scalar(NSBackspaceCharacter)
        case 117: return scalar(NSDeleteFunctionKey)
        case 36: return "\r"
        case 49: return " "
        default:
            guard let name = names[code], name.count == 1 else { return nil }
            return name.lowercased()
        }
    }
}

// MARK: - Snap shortcuts

struct SnapShortcut: Codable, Equatable, Identifiable {
    var action: SnapAction
    /// nil = no shortcut assigned.
    var keyCode: UInt32?
    var carbonFlags: UInt32
    var enabled: Bool

    var id: String { action.rawValue }
    var isAssigned: Bool { keyCode != nil && carbonFlags != 0 }
    var display: String {
        guard let keyCode else { return "—" }
        return SnapKeys.display(keyCode: keyCode, carbonFlags: carbonFlags)
    }
}

/// The Snap shortcut table, persisted to `snap-shortcuts.json`. Independent from AltSpace's own
/// `ShortcutStore`. When a Snap binding collides with one of AltSpace's own, the Snap binding wins
/// (the person's Rectangle muscle memory is kept); the lead drops the AltSpace side through
/// `SnapModule.overriddenAltSpaceShortcutIDs()`.
final class SnapShortcutStore: ObservableObject {
    static let shared = SnapShortcutStore()
    static let fileName = "snap-shortcuts.json"

    @Published private(set) var items: [SnapShortcut] = []
    var onChange: (() -> Void)?

    private init() {
        items = Self.defaults
        if let saved = WindowModulesStorage.load([SnapShortcut].self, from: Self.fileName) {
            for entry in saved {
                if let index = items.firstIndex(where: { $0.action == entry.action }) { items[index] = entry }
            }
        }
    }

    // ⌃ ⌥ ⇧ ⌘ in Carbon terms
    private static let ctrl = UInt32(controlKey), opt = UInt32(optionKey)
    private static let shift = UInt32(shiftKey), cmd = UInt32(cmdKey)

    /// Rectangle's shortcuts as this Mac's Rectangle had them (Rectangle's "recommended" ⌃⌥
    /// set, with ⌥⌘ arrows for halves and corners: Rectangle's stock ⌃⌥← / ⌃⌥→ would collide
    /// with AltSpace's previous/next Space).
    static let defaultBindings: [SnapAction: (UInt32, UInt32)] = [
        .leftHalf: (123, opt | cmd), .rightHalf: (124, opt | cmd),
        .topHalf: (126, opt | cmd), .bottomHalf: (125, opt | cmd),
        .topLeft: (123, opt | shift | cmd), .topRight: (124, opt | shift | cmd),
        .bottomLeft: (123, ctrl | opt | shift | cmd), .bottomRight: (124, ctrl | opt | shift | cmd),
        .firstThird: (2, ctrl | opt), .centerThird: (3, ctrl | opt), .lastThird: (5, ctrl | opt),
        .firstTwoThirds: (14, ctrl | opt), .lastTwoThirds: (17, ctrl | opt), .centerTwoThirds: (15, ctrl | opt),
        .maximize: (3, opt | cmd), .almostMaximize: (3, ctrl | opt | cmd),
        .maximizeHeight: (126, ctrl | opt | shift),
        .larger: (24, ctrl | opt), .smaller: (27, ctrl | opt),
        .center: (125, ctrl | opt | shift | cmd),
        .restore: (51, ctrl | opt),
        .nextDisplay: (124, ctrl | opt | cmd), .previousDisplay: (123, ctrl | opt | cmd),
    ]

    static var defaults: [SnapShortcut] {
        SnapAction.allCases.map { action in
            if let (code, flags) = defaultBindings[action] {
                return SnapShortcut(action: action, keyCode: code, carbonFlags: flags, enabled: true)
            }
            return SnapShortcut(action: action, keyCode: nil, carbonFlags: 0, enabled: true)
        }
    }

    func item(_ action: SnapAction) -> SnapShortcut? { items.first { $0.action == action } }

    func set(_ action: SnapAction, keyCode: UInt32?, carbonFlags: UInt32) {
        guard let index = items.firstIndex(where: { $0.action == action }) else { return }
        items[index].keyCode = keyCode
        items[index].carbonFlags = keyCode == nil ? 0 : carbonFlags
        commit()
    }

    func setEnabled(_ action: SnapAction, _ enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.action == action }) else { return }
        items[index].enabled = enabled
        commit()
    }

    func reset(_ action: SnapAction) {
        guard let original = Self.defaults.first(where: { $0.action == action }),
              let index = items.firstIndex(where: { $0.action == action }) else { return }
        items[index] = original
        commit()
    }

    func resetAll() {
        items = Self.defaults
        commit()
    }

    func replaceAll(_ entries: [SnapShortcut]) {
        var merged = Self.defaults
        for entry in entries {
            if let index = merged.firstIndex(where: { $0.action == entry.action }) { merged[index] = entry }
        }
        items = merged
        commit()
    }

    private func commit() {
        WindowModulesStorage.save(items, to: Self.fileName)
        onChange?()
    }

    // MARK: Conflicts

    enum Conflict: Equatable {
        case altSpace(title: String)
        case snap(SnapAction)

        var message: String {
            switch self {
            case .altSpace(let title): return "Replaces AltSpace’s “\(title)” while Snap is on."
            case .snap(let action): return "Same as “\(action.title)”."
            }
        }
    }

    /// AltSpace's own shortcut table, or another Snap action, using the same combination.
    func conflict(for action: SnapAction, keyCode: UInt32?, carbonFlags: UInt32) -> Conflict? {
        guard let keyCode, carbonFlags != 0 else { return nil }
        if let own = ShortcutStore.shared.items.first(where: {
            $0.enabled && $0.keyCode == keyCode && $0.carbonFlags == carbonFlags
        }) {
            return .altSpace(title: own.title)
        }
        if let other = items.first(where: {
            $0.action != action && $0.enabled && $0.keyCode == keyCode && $0.carbonFlags == carbonFlags
        }) {
            return .snap(other.action)
        }
        return nil
    }

    func conflict(for item: SnapShortcut) -> Conflict? {
        guard item.enabled else { return nil }
        return conflict(for: item.action, keyCode: item.keyCode, carbonFlags: item.carbonFlags)
    }

    /// Active, assigned entries, one per combination (the first action listed keeps a duplicate).
    /// Collisions with AltSpace's own table are kept: Snap wins.
    var registrable: [SnapShortcut] {
        var seen = Set<String>()
        return items.filter { item in
            guard item.enabled, let code = item.keyCode, item.carbonFlags != 0 else { return false }
            let key = "\(code)-\(item.carbonFlags)"
            return seen.insert(key).inserted
        }
    }

    /// IDs of AltSpace `ShortcutStore` entries whose combination an active Snap binding takes over.
    var overriddenAltSpaceIDs: Set<String> {
        let taken = Set(registrable.compactMap { item -> String? in
            guard let code = item.keyCode else { return nil }
            return "\(code)-\(item.carbonFlags)"
        })
        return Set(ShortcutStore.shared.items.filter { taken.contains("\($0.keyCode)-\($0.carbonFlags)") }.map(\.id))
    }
}
