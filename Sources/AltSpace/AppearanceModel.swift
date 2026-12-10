// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI

// The persisted appearance: everything a person can change about how AltSpace's overlays look.
// Pure data. Resolution (screen size, accessibility, per-surface overrides) lives in
// `AppearanceResolve.swift`; storage and live updates in `AppearanceStore.swift`.
//
// Decoding is forgiving on purpose: every field is optional on disk and falls back to the
// preset the file was based on, so a file written by an older build (or edited by hand) never
// resets the whole theme because one key is missing or misspelt.

// MARK: - Enums

/// The overlays AltSpace draws. Each can override translucency, tint and size.
enum AppearanceSurface: String, Codable, CaseIterable, Identifiable, CodingKeyRepresentable {
    case overview, quickSwitch, switcher, expose, hud

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "Overview")
        case .quickSwitch: return String(localized: "Quick Switch")
        case .switcher: return String(localized: "Switcher")
        case .expose: return "Exposé" // l10n-ignore (product name)
        case .hud: return "HUD" // l10n-ignore (product name)
        }
    }
}

enum AppearanceColorScheme: String, Codable, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .dark: return String(localized: "Dark")
        case .light: return String(localized: "Light")
        }
    }
}

/// How much frost sits behind the content. `none` keeps only the colour wash.
enum AppearanceMaterial: String, Codable, CaseIterable, Identifiable {
    case ultraThin, thin, regular, thick, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ultraThin: return String(localized: "Ultra thin")
        case .thin: return String(localized: "Thin")
        case .regular: return String(localized: "Regular")
        case .thick: return String(localized: "Thick")
        case .none: return String(localized: "None")
        }
    }
}

/// Where a surface takes its colour wash from.
enum TintSource: String, Codable, CaseIterable, Identifiable {
    /// No wash.
    case none
    /// The accent colour (system or custom).
    case accent
    /// The colour of the Space being shown (the overview's display, the selected Space…).
    case space
    /// `TintSettings.customHex`.
    case custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "None")
        case .accent: return String(localized: "Accent")
        case .space: return String(localized: "Space colour")
        case .custom: return String(localized: "Custom")
        }
    }
}

enum CardSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large, extraLarge
    var id: String { rawValue }
    var title: String {
        switch self {
        // Size letters read differently per language (pt-BR: P, M, G, GG).
        case .small: return String(localized: "S")
        case .medium: return String(localized: "M")
        case .large: return String(localized: "L")
        case .extraLarge: return String(localized: "XL")
        }
    }
    /// Multiplier on the base card width (`Design.minCardWidth`/`maxCardWidth`).
    var factor: Double {
        switch self {
        case .small: return 0.75
        case .medium: return 1.0
        case .large: return 1.25
        case .extraLarge: return 1.55
        }
    }
}

/// How a Space change is animated.
enum SpaceTransitionStyle: String, Codable, CaseIterable, Identifiable {
    case slide, fade, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .slide: return String(localized: "Slide")
        case .fade: return String(localized: "Fade")
        case .none: return String(localized: "None")
        }
    }
}

// MARK: - Hex colour

/// `#RRGGBB` or `#RRGGBBAA`, stored as text so the JSON stays readable and hand-editable.
struct HexColor: Codable, Hashable, CustomStringConvertible {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red.clamped(0, 1)
        self.green = green.clamped(0, 1)
        self.blue = blue.clamped(0, 1)
        self.alpha = alpha.clamped(0, 1)
    }

    init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        if text.count == 6 {
            self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                      blue: Double(value & 0xFF) / 255)
        } else {
            self.init(red: Double((value >> 24) & 0xFF) / 255, green: Double((value >> 16) & 0xFF) / 255,
                      blue: Double((value >> 8) & 0xFF) / 255, alpha: Double(value & 0xFF) / 255)
        }
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.systemBlue
        self.init(red: Double(ns.redComponent), green: Double(ns.greenComponent),
                  blue: Double(ns.blueComponent), alpha: Double(ns.alphaComponent))
    }

    var description: String {
        let r = Int((red * 255).rounded()), g = Int((green * 255).rounded()), b = Int((blue * 255).rounded())
        if alpha >= 0.999 { return String(format: "#%02X%02X%02X", r, g, b) }
        return String(format: "#%02X%02X%02X%02X", r, g, b, Int((alpha * 255).rounded()))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    /// WCAG relative luminance, for the contrast checks.
    var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = HexColor(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Not a #RRGGBB colour: \(text)"))
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    static let systemBlue = HexColor("#0A84FF")!
}

// MARK: - Groups

struct TranslucencySettings: Codable, Equatable {
    var material: AppearanceMaterial
    /// Blur what is behind the panel. Off = the panel tints but does not frost.
    var backgroundBlur: Bool
    /// Opacity of the panel's own background (material + scrim + wash), 0.2–1. Content stays opaque.
    var panelOpacity: Double
    /// The scheme-coloured veil between the backdrop and the content, 0–0.9.
    var scrimOpacity: Double
    /// Let the wallpaper colour come through (vibrancy). Off = neutral, desaturated frost.
    var wallpaperThrough: Bool

    static let ranges = (panelOpacity: 0.2...1.0, scrimOpacity: 0.0...0.9)

    func sanitized() -> TranslucencySettings {
        var copy = self
        copy.panelOpacity = panelOpacity.clamped(Self.ranges.panelOpacity)
        copy.scrimOpacity = scrimOpacity.clamped(Self.ranges.scrimOpacity)
        return copy
    }
}

struct TintSettings: Codable, Equatable {
    var source: TintSource
    var customHex: HexColor
    /// 0 = no wash, 1 = a strong wash.
    var strength: Double

    func sanitized() -> TintSettings {
        var copy = self
        copy.strength = strength.clamped(0, 1)
        return copy
    }
}

struct ShapeSettings: Codable, Equatable {
    /// Multiplier on every corner radius, 0.4–1.6.
    var cornerScale: Double
    /// Border width in points, 0–3.
    var borderWidth: Double
    /// Border opacity, 0–1.
    var borderOpacity: Double
    /// Shadow strength, 0 (none) – 1.5 (heavy).
    var shadowStrength: Double

    static let ranges = (corner: 0.4...1.6, borderWidth: 0.0...3.0, borderOpacity: 0.0...1.0, shadow: 0.0...1.5)

    func sanitized() -> ShapeSettings {
        ShapeSettings(cornerScale: cornerScale.clamped(Self.ranges.corner),
                      borderWidth: borderWidth.clamped(Self.ranges.borderWidth),
                      borderOpacity: borderOpacity.clamped(Self.ranges.borderOpacity),
                      shadowStrength: shadowStrength.clamped(Self.ranges.shadow))
    }
}

struct SizeSettings: Codable, Equatable {
    var cardSize: CardSize
    /// Fine-tune on top of `cardSize`, 0.8–1.25.
    var cardScale: Double
    /// Thumbnail size in the switcher and Exposé, 0.6–1.6.
    var thumbnailScale: Double
    /// Gaps and margins, 0.6–1.6.
    var spacingScale: Double
    /// Text size, 0.85–1.3.
    var fontScale: Double

    static let ranges = (card: 0.8...1.25, thumbnail: 0.6...1.6, spacing: 0.6...1.6, font: 0.85...1.3)

    func sanitized() -> SizeSettings {
        SizeSettings(cardSize: cardSize,
                     cardScale: cardScale.clamped(Self.ranges.card),
                     thumbnailScale: thumbnailScale.clamped(Self.ranges.thumbnail),
                     spacingScale: spacingScale.clamped(Self.ranges.spacing),
                     fontScale: fontScale.clamped(Self.ranges.font))
    }
}

struct LabelSettings: Codable, Equatable {
    var windowTitles: Bool
    var appNames: Bool
    var spaceNumbers: Bool
    var currentBadge: Bool
    var appIcons: Bool
}

struct MotionSettings: Codable, Equatable {
    /// 0.5 (slow) – 2 (fast). Durations are divided by it.
    var speed: Double
    /// 0 (critically damped) – 1 (playful).
    var bounciness: Double
    var spaceTransition: SpaceTransitionStyle
    /// Follow the system Reduce Motion setting. On by default.
    var honorReduceMotion: Bool
    /// Go opaque when the system Reduce Transparency setting is on. On by default.
    var reduceTransparencyFallback: Bool

    static let ranges = (speed: 0.5...2.0, bounce: 0.0...1.0)

    func sanitized() -> MotionSettings {
        var copy = self
        copy.speed = speed.clamped(Self.ranges.speed)
        copy.bounciness = bounciness.clamped(Self.ranges.bounce)
        return copy
    }
}

/// What one surface changes relative to the global settings. `nil` = inherit.
struct SurfaceOverride: Codable, Equatable {
    var translucency: TranslucencySettings?
    var tint: TintSettings?
    var size: SizeSettings?

    var isEmpty: Bool { translucency == nil && tint == nil && size == nil }
}

// MARK: - Appearance

enum AppearancePresetID: String, Codable, CaseIterable, Identifiable {
    case glass, darkSolid, light, minimal, highContrast
    var id: String { rawValue }
}

struct Appearance: Codable, Equatable {
    static let currentVersion = 5

    var version: Int = Appearance.currentVersion
    /// The preset this theme started from. Missing keys on disk fall back to it.
    var basePreset: AppearancePresetID
    var colorScheme: AppearanceColorScheme
    /// `nil` = the system accent colour.
    var accentHex: HexColor?
    var tint: TintSettings
    var translucency: TranslucencySettings
    var shape: ShapeSettings
    var size: SizeSettings
    var labels: LabelSettings
    var motion: MotionSettings
    var overrides: [AppearanceSurface: SurfaceOverride] = [:]

    static var `default`: Appearance { AppearancePresets.appearance(for: .glass) }

    /// Values clamped to their documented ranges; empty overrides dropped.
    func sanitized() -> Appearance {
        var copy = self
        copy.version = Appearance.currentVersion
        copy.tint = tint.sanitized()
        copy.translucency = translucency.sanitized()
        copy.shape = shape.sanitized()
        copy.size = size.sanitized()
        copy.motion = motion.sanitized()
        copy.overrides = overrides.compactMapValues { override in
            let clean = SurfaceOverride(translucency: override.translucency?.sanitized(),
                                        tint: override.tint?.sanitized(),
                                        size: override.size?.sanitized())
            return clean.isEmpty ? nil : clean
        }
        return copy
    }

    /// True when this theme is exactly its base preset (the settings show "Modified" otherwise).
    var matchesBasePreset: Bool { self == AppearancePresets.appearance(for: basePreset) }

    // MARK: Codable (every key optional, falling back to the base preset)

    private enum CodingKeys: String, CodingKey {
        case version, basePreset, colorScheme, accentHex, tint, translucency, shape, size, labels, motion, overrides
    }

    init(version: Int = Appearance.currentVersion, basePreset: AppearancePresetID,
         colorScheme: AppearanceColorScheme, accentHex: HexColor?, tint: TintSettings,
         translucency: TranslucencySettings, shape: ShapeSettings, size: SizeSettings,
         labels: LabelSettings, motion: MotionSettings, overrides: [AppearanceSurface: SurfaceOverride] = [:]) {
        self.version = version
        self.basePreset = basePreset
        self.colorScheme = colorScheme
        self.accentHex = accentHex
        self.tint = tint
        self.translucency = translucency
        self.shape = shape
        self.size = size
        self.labels = labels
        self.motion = motion
        self.overrides = overrides
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = (try? c.decodeIfPresent(AppearancePresetID.self, forKey: .basePreset)) ?? .glass
        let fallback = AppearancePresets.appearance(for: base)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Appearance.currentVersion
        basePreset = base
        colorScheme = (try? c.decodeIfPresent(AppearanceColorScheme.self, forKey: .colorScheme)) ?? fallback.colorScheme
        accentHex = c.contains(.accentHex) ? (try? c.decodeIfPresent(HexColor.self, forKey: .accentHex)) : fallback.accentHex
        tint = (try? c.decodeIfPresent(TintSettings.self, forKey: .tint)) ?? fallback.tint
        translucency = (try? c.decodeIfPresent(TranslucencySettings.self, forKey: .translucency)) ?? fallback.translucency
        shape = (try? c.decodeIfPresent(ShapeSettings.self, forKey: .shape)) ?? fallback.shape
        size = (try? c.decodeIfPresent(SizeSettings.self, forKey: .size)) ?? fallback.size
        labels = (try? c.decodeIfPresent(LabelSettings.self, forKey: .labels)) ?? fallback.labels
        motion = (try? c.decodeIfPresent(MotionSettings.self, forKey: .motion)) ?? fallback.motion
        overrides = (try? c.decodeIfPresent([AppearanceSurface: SurfaceOverride].self, forKey: .overrides)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(basePreset, forKey: .basePreset)
        try c.encode(colorScheme, forKey: .colorScheme)
        try c.encode(accentHex, forKey: .accentHex)
        try c.encode(tint, forKey: .tint)
        try c.encode(translucency, forKey: .translucency)
        try c.encode(shape, forKey: .shape)
        try c.encode(size, forKey: .size)
        try c.encode(labels, forKey: .labels)
        try c.encode(motion, forKey: .motion)
        try c.encode(overrides, forKey: .overrides)
    }
}

// MARK: - Forgiving nested decoding
//
// Each group decodes key by key, falling back to the Glass preset's value, so a partial group
// (`"shape": {"cornerScale": 0.8}`) keeps every other value instead of failing the whole group.

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private extension KeyedDecodingContainer where K == AnyKey {
    func value<T: Decodable>(_ key: String, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: AnyKey(key))) ?? nil) ?? fallback
    }
}

extension TranslucencySettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).translucency
        self.init(material: c.value("material", d.material),
                  backgroundBlur: c.value("backgroundBlur", d.backgroundBlur),
                  panelOpacity: c.value("panelOpacity", d.panelOpacity),
                  scrimOpacity: c.value("scrimOpacity", d.scrimOpacity),
                  wallpaperThrough: c.value("wallpaperThrough", d.wallpaperThrough))
    }
}

extension TintSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).tint
        self.init(source: c.value("source", d.source), customHex: c.value("customHex", d.customHex),
                  strength: c.value("strength", d.strength))
    }
}

extension ShapeSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).shape
        self.init(cornerScale: c.value("cornerScale", d.cornerScale), borderWidth: c.value("borderWidth", d.borderWidth),
                  borderOpacity: c.value("borderOpacity", d.borderOpacity),
                  shadowStrength: c.value("shadowStrength", d.shadowStrength))
    }
}

extension SizeSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).size
        self.init(cardSize: c.value("cardSize", d.cardSize), cardScale: c.value("cardScale", d.cardScale),
                  thumbnailScale: c.value("thumbnailScale", d.thumbnailScale),
                  spacingScale: c.value("spacingScale", d.spacingScale), fontScale: c.value("fontScale", d.fontScale))
    }
}

extension LabelSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).labels
        self.init(windowTitles: c.value("windowTitles", d.windowTitles), appNames: c.value("appNames", d.appNames),
                  spaceNumbers: c.value("spaceNumbers", d.spaceNumbers),
                  currentBadge: c.value("currentBadge", d.currentBadge), appIcons: c.value("appIcons", d.appIcons))
    }
}

extension MotionSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let d = AppearancePresets.appearance(for: .glass).motion
        self.init(speed: c.value("speed", d.speed), bounciness: c.value("bounciness", d.bounciness),
                  spaceTransition: c.value("spaceTransition", d.spaceTransition),
                  honorReduceMotion: c.value("honorReduceMotion", d.honorReduceMotion),
                  reduceTransparencyFallback: c.value("reduceTransparencyFallback", d.reduceTransparencyFallback))
    }
}

// MARK: - Helpers

extension Comparable {
    func clamped(_ low: Self, _ high: Self) -> Self { min(max(self, low), high) }
    func clamped(_ range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
