// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments ("Casa", "Trabalho", …): data model.
//
// An environment is a named, editable setup bound to a monitor configuration: which displays,
// how many Spaces each one has (with names, icons, colours, notes), which windows go on which
// Space at which frame, which apps to launch, and per-environment Space Lock rules.
//
// Everything here is plain Codable data. Decoding is tolerant (missing keys take defaults) so
// files written by older or newer builds still open; `EnvironmentSetup.currentVersion` is bumped
// whenever the meaning of a field changes.

import Foundation
import CoreGraphics

// MARK: - Displays

/// One physical display as it was when the environment was captured. Frames are global Quartz
/// points (top-left origin of the primary display, y down) — the space window frames live in.
struct DisplayDescriptor: Codable, Equatable, Hashable, Identifiable {
    /// `CGDisplayCreateUUIDFromDisplayID` at capture time. Stable for a given panel on a given
    /// Mac; also the identifier the WindowServer uses in its Spaces list.
    var uuid: String
    var name: String
    var vendor: UInt32 = 0
    var model: UInt32 = 0
    var serial: UInt32 = 0
    var isBuiltin = false
    var isMain = false
    /// Full frame in points (Quartz).
    var frame: CGRect
    /// Usable frame (menu bar, notch and Dock removed) in points (Quartz).
    var visibleFrame: CGRect
    var pixelWidth = 0
    var pixelHeight = 0
    var scale: Double = 1
    var rotation: Double = 0
    /// True for displays rebuilt from an old layout file, where only the uuid and the windows'
    /// frames were known; geometry is an estimate until "Update from current" refreshes it.
    var approximate = false

    var id: String { uuid }
    /// The name as people read it ("LG Full HD", not "LG FULL HD"); `name` stays as macOS gave it.
    var displayName: String { Design.cleanDisplayName(name) }
    var pointSize: CGSize { frame.size }
    var hasHardwareIdentity: Bool { vendor != 0 || model != 0 }

    /// "3440×1440 pt · 2x" style one-liner for the UI.
    var resolutionLabel: String {
        let points = "\(Int(frame.width))×\(Int(frame.height))"
        // Pixels only when they say something the points do not (a Retina or scaled mode).
        let samePixels = pixelWidth == Int(frame.width) && pixelHeight == Int(frame.height)
        let pixels = pixelWidth > 0 && !samePixels ? " (\(pixelWidth)×\(pixelHeight) px)" : ""
        let rotated = rotation != 0 ? " · \(Int(rotation))°" : ""
        return points + pixels + rotated
    }

    init(uuid: String, name: String, vendor: UInt32 = 0, model: UInt32 = 0, serial: UInt32 = 0,
         isBuiltin: Bool = false, isMain: Bool = false, frame: CGRect, visibleFrame: CGRect? = nil,
         pixelWidth: Int = 0, pixelHeight: Int = 0, scale: Double = 1, rotation: Double = 0,
         approximate: Bool = false) {
        self.uuid = uuid
        self.name = name
        self.vendor = vendor
        self.model = model
        self.serial = serial
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.rotation = rotation
        self.approximate = approximate
    }

    private enum CodingKeys: String, CodingKey {
        case uuid, name, vendor, model, serial, isBuiltin, isMain, frame, visibleFrame
        case pixelWidth, pixelHeight, scale, rotation, approximate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try c.decode(String.self, forKey: .uuid)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Display"
        vendor = try c.decodeIfPresent(UInt32.self, forKey: .vendor) ?? 0
        model = try c.decodeIfPresent(UInt32.self, forKey: .model) ?? 0
        serial = try c.decodeIfPresent(UInt32.self, forKey: .serial) ?? 0
        isBuiltin = try c.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
        frame = try c.decodeIfPresent(CGRect.self, forKey: .frame) ?? .zero
        visibleFrame = try c.decodeIfPresent(CGRect.self, forKey: .visibleFrame) ?? frame
        pixelWidth = try c.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? 0
        pixelHeight = try c.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? 0
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        approximate = try c.decodeIfPresent(Bool.self, forKey: .approximate) ?? false
    }
}

// MARK: - Windows

/// How a saved window is recognised again. Titles change ("Inbox (3)" → "Inbox (5)"), so the
/// pattern is editable; matching always stays inside the same bundle id.
struct TitleMatch: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case exact, contains, prefix, regex, any
        var id: String { rawValue }
        var label: String {
            switch self {
            case .exact: return String(localized: "Exact title")
            case .contains: return String(localized: "Title contains")
            case .prefix: return String(localized: "Title starts with")
            case .regex: return String(localized: "Title matches regex")
            case .any: return String(localized: "Any window of the app")
            }
        }
    }

    var kind: Kind
    var value: String

    static let any = TitleMatch(kind: .any, value: "")

    init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case kind, value }

    /// A kind this build does not know matches any window of the app (the bundle still has to
    /// match), instead of making the whole environment unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(Kind.self, forKey: .kind, missing: .any, unknown: .any)
        value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? ""
    }
}

/// One window to place on a Space.
struct WindowPlacement: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var bundleID: String
    var appName: String
    /// Title at capture time (shown in the UI; the matcher uses `titleMatch`).
    var title: String
    var titleMatch: TitleMatch
    /// Position of this window among the app's windows on the same Space at capture (0-based).
    /// Used when no title matches and `fallbackToIndex` is on.
    var windowIndex: Int
    var fallbackToIndex = true
    /// Absolute frame at capture, global Quartz points.
    var frame: CGRect
    /// Frame as fractions of the display's visible frame (x, y, width, height in 0…1), so the
    /// window adapts to another resolution.
    var relative: CGRect
    /// `SnapAction` raw value when the frame was exactly a snap tile ("leftHalf", "firstThird"…):
    /// re-snapped on a screen of a different size instead of being scaled.
    var snapSlot: String?
    var enabled = true

    init(id: String = UUID().uuidString, bundleID: String, appName: String, title: String,
         titleMatch: TitleMatch? = nil, windowIndex: Int = 0, fallbackToIndex: Bool = true,
         frame: CGRect, relative: CGRect, snapSlot: String? = nil, enabled: Bool = true) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.titleMatch = titleMatch ?? TitleMatch(kind: title.isEmpty ? .any : .exact, value: title)
        self.windowIndex = windowIndex
        self.fallbackToIndex = fallbackToIndex
        self.frame = frame
        self.relative = relative
        self.snapSlot = snapSlot
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, bundleID, appName, title, titleMatch, windowIndex, fallbackToIndex, frame, relative, snapSlot, enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        bundleID = try c.decode(String.self, forKey: .bundleID)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? bundleID
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        titleMatch = try c.decodeIfPresent(TitleMatch.self, forKey: .titleMatch)
            ?? TitleMatch(kind: title.isEmpty ? .any : .exact, value: title)
        windowIndex = try c.decodeIfPresent(Int.self, forKey: .windowIndex) ?? 0
        fallbackToIndex = try c.decodeIfPresent(Bool.self, forKey: .fallbackToIndex) ?? true
        frame = try c.decodeIfPresent(CGRect.self, forKey: .frame) ?? .zero
        relative = try c.decodeIfPresent(CGRect.self, forKey: .relative) ?? .zero
        snapSlot = try c.decodeIfPresent(String.self, forKey: .snapSlot)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

// MARK: - Spaces

/// One Space of one display. Found again by the WindowServer's persistent Space uuid first, then
/// by its position on the display (Spaces recreated on another Mac or after a reset get new uuids).
struct EnvironmentSpace: Codable, Equatable, Hashable, Identifiable {
    /// 1-based position on its display (`SpaceRef.localNumber`).
    var position: Int
    /// `SpaceRef.uuid` at capture; empty when unknown.
    var spaceUUID: String
    var name: String?
    var symbol: String?
    var color: String?
    var note: String?
    var windows: [WindowPlacement]

    var id: Int { position }

    init(position: Int, spaceUUID: String = "", name: String? = nil, symbol: String? = nil,
         color: String? = nil, note: String? = nil, windows: [WindowPlacement] = []) {
        self.position = position
        self.spaceUUID = spaceUUID
        self.name = name
        self.symbol = symbol
        self.color = color
        self.note = note
        self.windows = windows
    }

    var hasMetadata: Bool {
        [name, symbol, color, note].contains { ($0 ?? "").isEmpty == false }
    }

    private enum CodingKeys: String, CodingKey { case position, spaceUUID, name, symbol, color, note, windows }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(Int.self, forKey: .position)
        spaceUUID = try c.decodeIfPresent(String.self, forKey: .spaceUUID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        windows = c.lossyArray(WindowPlacement.self, forKey: .windows)
    }
}

struct EnvironmentDisplay: Codable, Equatable, Hashable, Identifiable {
    var descriptor: DisplayDescriptor
    var spaces: [EnvironmentSpace]
    var id: String { descriptor.uuid }

    init(descriptor: DisplayDescriptor, spaces: [EnvironmentSpace]) {
        self.descriptor = descriptor
        self.spaces = spaces
    }

    private enum CodingKeys: String, CodingKey { case descriptor, spaces }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        descriptor = try c.decode(DisplayDescriptor.self, forKey: .descriptor)
        spaces = c.lossyArray(EnvironmentSpace.self, forKey: .spaces)
    }

    var windowCount: Int { spaces.reduce(0) { $0 + $1.windows.count } }
}

// MARK: - Apps and rules

/// An app the environment opens when it is not running (optionally with a URL or arguments).
struct LaunchApp: Codable, Equatable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var bundleID: String
    var name: String
    /// Opened with the app (a document, a folder, a web page). Empty = just launch the app.
    var url: String = ""
    var arguments: [String] = []
    /// Launch hidden (no window brought forward). Automatic applies never activate apps anyway.
    var hidden = false

    private enum CodingKeys: String, CodingKey { case id, bundleID, name, url, arguments, hidden }

    init(id: String = UUID().uuidString, bundleID: String, name: String, url: String = "",
         arguments: [String] = [], hidden: Bool = false) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.url = url
        self.arguments = arguments
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        bundleID = try c.decode(String.self, forKey: .bundleID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? bundleID
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }
}

/// Space Lock scoped to one environment: "app X always on Space N of display D".
struct EnvironmentRule: Codable, Equatable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var bundleID: String
    var appName: String
    /// `DisplayDescriptor.uuid` inside this environment.
    var displayUUID: String
    /// 1-based Space position on that display.
    var position: Int
}

// MARK: - Behaviour

enum AutoApplyMode: String, Codable, CaseIterable, Identifiable {
    /// Apply silently as soon as a matching monitor configuration is connected.
    case automatic
    /// Post a notification with an "Apply" button.
    case ask
    /// Only when asked (menu, settings, deep link).
    case never

    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return String(localized: "Apply automatically")
        case .ask: return String(localized: "Ask with a notification")
        case .never: return String(localized: "Only when I ask")
        }
    }
}

/// What to do when the person moves a window the environment places.
enum UserMovePolicy: String, Codable, CaseIterable, Identifiable {
    /// Leave it, and offer once to update the environment with the new frame.
    case offerUpdate
    /// Leave it and say nothing.
    case ignore
    /// Put it back (still rate limited, never while the mouse button is down).
    case putBack

    var id: String { rawValue }
    var label: String {
        switch self {
        case .offerUpdate: return String(localized: "Offer to update the environment")
        case .ignore: return String(localized: "Leave it alone")
        case .putBack: return String(localized: "Put it back")
        }
    }
}

struct EnforcementSettings: Codable, Equatable, Hashable {
    /// Keep the environment respected while it is active.
    var enabled = false
    /// New windows of placed / ruled apps go to their Space and frame.
    var placeNewWindows = true
    var userMove: UserMovePolicy = .offerUpdate
    /// Corrections allowed per window per minute before AltSpace gives up on it.
    var maxCorrectionsPerMinute = 3

    init(enabled: Bool = false, placeNewWindows: Bool = true, userMove: UserMovePolicy = .offerUpdate,
         maxCorrectionsPerMinute: Int = 3) {
        self.enabled = enabled
        self.placeNewWindows = placeNewWindows
        self.userMove = userMove
        self.maxCorrectionsPerMinute = maxCorrectionsPerMinute
    }

    private enum CodingKeys: String, CodingKey { case enabled, placeNewWindows, userMove, maxCorrectionsPerMinute }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        placeNewWindows = try c.decodeIfPresent(Bool.self, forKey: .placeNewWindows) ?? true
        // Unknown (newer) policy: leave the person's moves alone.
        userMove = c.lenient(UserMovePolicy.self, forKey: .userMove, missing: .offerUpdate, unknown: .ignore)
        maxCorrectionsPerMinute = try c.decodeIfPresent(Int.self, forKey: .maxCorrectionsPerMinute) ?? 3
    }
}

// MARK: - Environment

/// Named `EnvironmentSetup` (not `Environment`) so it never collides with SwiftUI's `@Environment`.
struct EnvironmentSetup: Codable, Equatable, Hashable, Identifiable {
    static let currentVersion = 1

    var version = EnvironmentSetup.currentVersion
    var id: String
    var name: String
    /// SF Symbol.
    var icon: String
    var createdAt: Date
    var updatedAt: Date
    var lastAppliedAt: Date?
    var displays: [EnvironmentDisplay]
    var apps: [LaunchApp]
    var rules: [EnvironmentRule]
    var applyMode: AutoApplyMode
    var enforcement: EnforcementSettings
    /// Automatic applies may add missing Spaces (this briefly drives Mission Control under a
    /// cover). Manual applies always may. Spaces are never removed.
    var createSpacesAutomatically: Bool
    /// Where the environment came from ("migrated:auto-…" for old layout snapshots).
    var source: String?

    init(id: String = UUID().uuidString, name: String, icon: String = "display.2",
         createdAt: Date = Date(), updatedAt: Date = Date(), lastAppliedAt: Date? = nil,
         displays: [EnvironmentDisplay], apps: [LaunchApp] = [], rules: [EnvironmentRule] = [],
         applyMode: AutoApplyMode = .ask, enforcement: EnforcementSettings = EnforcementSettings(),
         createSpacesAutomatically: Bool = false, source: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastAppliedAt = lastAppliedAt
        self.displays = displays
        self.apps = apps
        self.rules = rules
        self.applyMode = applyMode
        self.enforcement = enforcement
        self.createSpacesAutomatically = createSpacesAutomatically
        self.source = source
    }

    var fingerprint: [DisplayDescriptor] { displays.map(\.descriptor) }
    var windowCount: Int { displays.reduce(0) { $0 + $1.windowCount } }
    var spaceCount: Int { displays.reduce(0) { $0 + $1.spaces.count } }

    /// Written by a build that knows more fields than this one. Rewriting it would drop them
    /// (`EnvironmentStore.save` stamps `currentVersion` over `version`), so nothing in this build
    /// writes such a file back.
    var isFromNewerBuild: Bool { version > EnvironmentSetup.currentVersion }

    /// Bundle ids this environment places or rules (what the enforcer watches).
    var watchedBundleIDs: Set<String> {
        var ids = Set(rules.map(\.bundleID))
        for display in displays {
            for space in display.spaces {
                for window in space.windows where window.enabled { ids.insert(window.bundleID) }
            }
        }
        return ids
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, name, icon, createdAt, updatedAt, lastAppliedAt, displays, apps, rules
        case applyMode, enforcement, createSpacesAutomatically, source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Environment"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "display.2"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        lastAppliedAt = try c.decodeIfPresent(Date.self, forKey: .lastAppliedAt)
        // One entry this build cannot read is skipped, not the whole environment
        // (`EnvironmentStore.loadAll` keeps a copy of the original file when that happens).
        displays = c.lossyArray(EnvironmentDisplay.self, forKey: .displays)
        apps = c.lossyArray(LaunchApp.self, forKey: .apps)
        rules = c.lossyArray(EnvironmentRule.self, forKey: .rules)
        // Unknown (newer) mode: never apply on its own.
        applyMode = c.lenient(AutoApplyMode.self, forKey: .applyMode, missing: .ask, unknown: .never)
        enforcement = (try? c.decodeIfPresent(EnforcementSettings.self, forKey: .enforcement)) ?? EnforcementSettings()
        createSpacesAutomatically = try c.decodeIfPresent(Bool.self, forKey: .createSpacesAutomatically) ?? false
        source = try c.decodeIfPresent(String.self, forKey: .source)
    }

    static let iconChoices = [
        "display.2", "house", "building.2", "briefcase", "laptopcomputer", "desktopcomputer",
        "cup.and.saucer", "airplane", "graduationcap", "music.note", "gamecontroller", "sparkles",
    ]

    /// The name a person reads for one of `iconChoices` (tooltips, VoiceOver, the icon picker).
    /// A symbol from a newer build or a hand-edited file gets a neutral name, never its raw id.
    static func iconTitle(_ symbol: String) -> String {
        switch symbol {
        case "display.2": return String(localized: "Monitors")
        case "house": return String(localized: "Home")
        case "building.2": return String(localized: "Office")
        case "briefcase": return String(localized: "Work")
        case "laptopcomputer": return String(localized: "Laptop")
        case "desktopcomputer": return String(localized: "Desktop computer")
        case "cup.and.saucer": return String(localized: "Café")
        case "airplane": return String(localized: "Travel")
        case "graduationcap": return String(localized: "School")
        case "music.note": return String(localized: "Music")
        case "gamecontroller": return String(localized: "Games")
        case "sparkles": return String(localized: "Special")
        default: return String(localized: "Custom icon")
        }
    }
}

// MARK: - Tolerant decoding

extension KeyedDecodingContainer {
    /// An enum value this build does not know becomes `unknown` instead of failing the file;
    /// a missing key becomes `missing`.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key, missing: T, unknown: T) -> T {
        guard contains(key), (try? decodeNil(forKey: key)) != true else { return missing }
        return (try? decode(T.self, forKey: key)) ?? unknown
    }

    /// The readable elements of an array (unreadable ones are skipped); empty when absent.
    func lossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        guard let items = try? decodeIfPresent([LossyElement<T>].self, forKey: key) else { return [] }
        return items.compactMap(\.value)
    }
}
