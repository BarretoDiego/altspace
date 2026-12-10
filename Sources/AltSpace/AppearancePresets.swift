// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The five starting points. Each is a complete `Appearance`; the settings apply one as a whole
/// and the person tunes from there. Glass is the default.
enum AppearancePresets {
    static func appearance(for id: AppearancePresetID) -> Appearance {
        switch id {
        case .glass: return glass
        case .darkSolid: return darkSolid
        case .light: return light
        case .minimal: return minimal
        case .highContrast: return highContrast
        }
    }

    static func title(_ id: AppearancePresetID) -> String {
        switch id {
        case .glass: return String(localized: "Glass")
        case .darkSolid: return String(localized: "Dark Solid")
        case .light: return String(localized: "Light")
        case .minimal: return String(localized: "Minimal")
        case .highContrast: return String(localized: "High Contrast")
        }
    }

    static func summary(_ id: AppearancePresetID) -> String {
        switch id {
        case .glass: return String(localized: "Thin frost, the desktop shows through.")
        case .darkSolid: return String(localized: "The classic dark overlay.")
        case .light: return String(localized: "Bright frost with dark text.")
        case .minimal: return String(localized: "No wash, no shadows, square-ish.")
        case .highContrast: return String(localized: "Opaque, bold borders, larger text.")
        }
    }

    private static let allLabels = LabelSettings(windowTitles: true, appNames: true, spaceNumbers: true,
                                                 currentBadge: true, appIcons: true)

    private static let standardMotion = MotionSettings(speed: 1, bounciness: 0.25, spaceTransition: .slide,
                                                       honorReduceMotion: true, reduceTransparencyFallback: true)

    /// The new default: much more translucent than the old 0.62–0.70 black scrim.
    static let glass = Appearance(
        basePreset: .glass,
        colorScheme: .dark,
        accentHex: nil,
        tint: TintSettings(source: .space, customHex: .systemBlue, strength: 0.55),
        translucency: TranslucencySettings(material: .regular, backgroundBlur: true, panelOpacity: 1.0,
                                           scrimOpacity: 0.72, wallpaperThrough: true),
        shape: ShapeSettings(cornerScale: 1, borderWidth: 1, borderOpacity: 0.16, shadowStrength: 0.9),
        size: SizeSettings(cardSize: .medium, cardScale: 1, thumbnailScale: 1, spacingScale: 1, fontScale: 1),
        labels: allLabels,
        motion: standardMotion
    )

    /// What AltSpace looked like before themes: heavy frost under a dark veil.
    static let darkSolid = Appearance(
        basePreset: .darkSolid,
        colorScheme: .dark,
        accentHex: nil,
        tint: TintSettings(source: .space, customHex: .systemBlue, strength: 0.4),
        translucency: TranslucencySettings(material: .thick, backgroundBlur: true, panelOpacity: 1,
                                           scrimOpacity: 0.66, wallpaperThrough: false),
        shape: ShapeSettings(cornerScale: 1, borderWidth: 1, borderOpacity: 0.12, shadowStrength: 1),
        size: SizeSettings(cardSize: .medium, cardScale: 1, thumbnailScale: 1, spacingScale: 1, fontScale: 1),
        labels: allLabels,
        motion: standardMotion
    )

    static let light = Appearance(
        basePreset: .light,
        colorScheme: .light,
        accentHex: nil,
        tint: TintSettings(source: .space, customHex: .systemBlue, strength: 0.35),
        translucency: TranslucencySettings(material: .regular, backgroundBlur: true, panelOpacity: 0.9,
                                           scrimOpacity: 0.45, wallpaperThrough: true),
        shape: ShapeSettings(cornerScale: 1, borderWidth: 1, borderOpacity: 0.14, shadowStrength: 0.6),
        size: SizeSettings(cardSize: .medium, cardScale: 1, thumbnailScale: 1, spacingScale: 1, fontScale: 1),
        labels: allLabels,
        motion: standardMotion
    )

    static let minimal = Appearance(
        basePreset: .minimal,
        colorScheme: .system,
        accentHex: nil,
        tint: TintSettings(source: .none, customHex: .systemBlue, strength: 0),
        translucency: TranslucencySettings(material: .ultraThin, backgroundBlur: true, panelOpacity: 0.7,
                                           scrimOpacity: 0.32, wallpaperThrough: false),
        shape: ShapeSettings(cornerScale: 0.55, borderWidth: 0, borderOpacity: 0, shadowStrength: 0),
        size: SizeSettings(cardSize: .medium, cardScale: 1, thumbnailScale: 1, spacingScale: 0.85, fontScale: 1),
        labels: LabelSettings(windowTitles: true, appNames: true, spaceNumbers: false,
                              currentBadge: false, appIcons: false),
        motion: MotionSettings(speed: 1.25, bounciness: 0, spaceTransition: .fade,
                               honorReduceMotion: true, reduceTransparencyFallback: true)
    )

    static let highContrast = Appearance(
        basePreset: .highContrast,
        colorScheme: .dark,
        accentHex: HexColor("#FFD60A")!,
        tint: TintSettings(source: .none, customHex: .systemBlue, strength: 0),
        translucency: TranslucencySettings(material: .none, backgroundBlur: false, panelOpacity: 1,
                                           scrimOpacity: 0.9, wallpaperThrough: false),
        shape: ShapeSettings(cornerScale: 0.8, borderWidth: 2, borderOpacity: 0.85, shadowStrength: 1.2),
        size: SizeSettings(cardSize: .large, cardScale: 1, thumbnailScale: 1.1, spacingScale: 1.1, fontScale: 1.15),
        labels: allLabels,
        motion: MotionSettings(speed: 1, bounciness: 0, spaceTransition: .fade,
                               honorReduceMotion: true, reduceTransparencyFallback: true)
    )
}
