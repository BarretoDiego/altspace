// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// Turns the persisted `Appearance` into the concrete values a view draws with.
//
// Resolution order, per value: surface override → global setting → preset default (the decoder
// already filled missing keys from the base preset). Then the screen the surface is on scales
// sizes and type, and finally the system accessibility settings win: Reduce Transparency makes
// the surface opaque, Increase Contrast thickens borders and text, Reduce Motion drops movement.

// MARK: - Screen

/// The screen a surface is drawn on, in points. Sizes are relative to it so a 13" notched laptop,
/// a 1080p monitor, an ultrawide and a portrait display all get a proportionate overlay.
struct AppearanceScreen: Equatable {
    var size: CGSize
    var backingScale: CGFloat
    /// The notch / menu-bar safe area (`NSScreen.safeAreaInsets`).
    var safeArea: EdgeInsets
    /// Width of the camera housing, 0 without a notch.
    var notchWidth: CGFloat

    /// 1920×1080 @1x: the size every base token in `Design` was tuned on.
    static let reference = AppearanceScreen(size: CGSize(width: 1920, height: 1080), backingScale: 1,
                                            safeArea: EdgeInsets(), notchWidth: 0)

    init(size: CGSize, backingScale: CGFloat = 2, safeArea: EdgeInsets = EdgeInsets(), notchWidth: CGFloat = 0) {
        self.size = size
        self.backingScale = backingScale
        self.safeArea = safeArea
        self.notchWidth = notchWidth
    }

    init(_ screen: NSScreen) {
        let insets = screen.safeAreaInsets
        var notch: CGFloat = 0
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = max(0, right.minX - left.maxX)
        }
        self.init(size: screen.frame.size, backingScale: screen.backingScaleFactor,
                  safeArea: EdgeInsets(top: insets.top, leading: insets.left,
                                       bottom: insets.bottom, trailing: insets.right),
                  notchWidth: notch)
    }

    /// The screen showing a display UUID, for hosts that know the display but not the `NSScreen`.
    static func display(_ uuid: String?) -> AppearanceScreen? {
        guard let uuid, let screen = NSScreen.screens.first(where: { $0.displayUUID == uuid }) else { return nil }
        return AppearanceScreen(screen)
    }

    var shortSide: CGFloat { min(size.width, size.height) }
    var isPortrait: Bool { size.height > size.width }
    var hasNotch: Bool { notchWidth > 0 || safeArea.top > 0 }

    /// Geometry multiplier: 0.8 on a 13" laptop's short side, 1 at 1080p, up to 1.6 on 6K.
    var sizeFactor: CGFloat { (shortSide / 1080).clamped(0.8, 1.6) }
    /// Type grows at half the rate of geometry, and never below 0.92.
    var fontFactor: CGFloat { (1 + (sizeFactor - 1) * 0.5).clamped(0.92, 1.25) }
    /// Gaps and margins grow a bit slower than cards.
    var spacingFactor: CGFloat { (1 + (sizeFactor - 1) * 0.6).clamped(0.85, 1.4) }
}

// MARK: - System accessibility

struct SystemAccessibility: Equatable {
    var reduceTransparency = false
    var increaseContrast = false
    var reduceMotion = false
    /// Only used when the theme's colour scheme is `.system`.
    var prefersDark = true

    static let none = SystemAccessibility()

    static func current() -> SystemAccessibility {
        let workspace = NSWorkspace.shared
        return SystemAccessibility(
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
            prefersDark: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        )
    }
}

// MARK: - Type scale

/// `Design.Typeface`, scaled by the person's font scale and the screen, never below a readable
/// size (10 pt for anything that was ≥ 10 pt; smaller badge text is never shrunk further).
struct TypeScale: Equatable {
    let scale: CGFloat

    func size(_ base: CGFloat) -> CGFloat {
        let scaled = base * scale
        return max(scaled, min(base, 10)).rounded(toPlaces: 1)
    }

    func font(_ base: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size(base), weight: weight, design: design)
    }

    var display: Font { font(22, .semibold) }
    var title: Font { font(15, .semibold) }
    var headline: Font { font(16, .semibold) }
    var body: Font { font(13) }
    var emphasis: Font { font(13, .medium) }
    var label: Font { font(11, .medium) }
    var caps: Font { font(10.5, .semibold) }
    var caption: Font { font(10, .medium) }
    var micro: Font { font(9.5, .bold) }
    var key: Font { font(10, .semibold, design: .rounded) }
    var number: Font { font(11, .semibold, design: .rounded).monospacedDigit() }
    var largeNumber: Font { font(13, .semibold, design: .rounded).monospacedDigit() }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}

// MARK: - Motion

struct MotionTokens: Equatable {
    let speed: Double
    let bounciness: Double
    let spaceTransition: SpaceTransitionStyle
    /// System Reduce Motion is on and the theme honours it.
    let reduceMotion: Bool

    func duration(_ base: Double) -> Double { reduceMotion ? min(base, 0.12) : base / speed }

    /// A plain ease for fades and colour changes. Kept (shortened) under Reduce Motion: fades are fine.
    func ease(_ base: Double = 0.18) -> Animation { .easeOut(duration: duration(base)) }

    /// A spring for anything that moves or scales. `nil` under Reduce Motion — callers snap.
    func spring(response base: Double = 0.3) -> Animation? {
        guard !reduceMotion else { return nil }
        return .spring(response: base / speed, dampingFraction: 1 - bounciness * 0.45)
    }

    /// Scale effects (hover lift, appear zoom) are motion; skip them under Reduce Motion.
    func scale(_ value: CGFloat) -> CGFloat { reduceMotion ? 1 : value }
}

/// What the AppKit Space-change animation reads (`SpaceTransition` does not run SwiftUI).
struct SpaceTransitionSpec: Equatable {
    let style: SpaceTransitionStyle
    let duration: TimeInterval
    /// Overshoot for the slide (0 = ease-out cubic).
    let bounce: Double

    /// Eased progress for `t` in 0…1.
    func progress(_ t: Double) -> Double {
        let t = t.clamped(0, 1)
        let cubic = 1 - pow(1 - t, 3)
        guard bounce > 0.01, style == .slide else { return cubic }
        // easeOutBack: a small, bounded overshoot.
        let c1 = 1.70158 * bounce, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }
}

// MARK: - Resolved style

/// Every value a surface draws with, already resolved. Read it in views with
/// `@SurfaceTokens private var style` (or `appearance.surface(_:screen:)`).
struct SurfaceStyle: Equatable {
    let surface: AppearanceSurface
    let scheme: ColorScheme
    let accent: Color
    let translucency: TranslucencySettings
    let tint: TintSettings
    let shape: ShapeSettings
    let size: SizeSettings
    let labels: LabelSettings
    let motion: MotionTokens
    let screen: AppearanceScreen
    /// System Reduce Transparency forced the surface opaque.
    let isOpaqueFallback: Bool
    /// System Increase Contrast is on.
    let increasedContrast: Bool
    let type: TypeScale

    var isDark: Bool { scheme == .dark }

    // MARK: Shape

    func radius(_ base: CGFloat) -> CGFloat { (base * shape.cornerScale).rounded() }
    var panelRadius: CGFloat { radius(Design.panelRadius) }
    var cardRadius: CGFloat { radius(Design.cardRadius) }
    var controlRadius: CGFloat { radius(Design.controlRadius) }
    var borderWidth: CGFloat { CGFloat(shape.borderWidth) }
    var border: Color { foreground.opacity(shape.borderOpacity) }

    /// A drop shadow scaled by the shadow strength. `level` 1 = a card at rest, 2 = lifted.
    func shadow(_ level: Double = 1) -> (color: Color, radius: CGFloat, y: CGFloat) {
        let strength = shape.shadowStrength
        let opacity = (isDark ? 0.32 : 0.16) * strength * (level > 1 ? 1.5 : 1)
        let radius = CGFloat((level > 1 ? 18 : 10) * max(strength, 0.0001))
        return (Color.black.opacity(min(opacity, 0.85)), radius, CGFloat(level > 1 ? 8 : 4) * CGFloat(min(strength, 1.2)))
    }

    // MARK: Size

    var gap: CGFloat { (Design.gap * size.spacingScale * screen.spacingFactor).rounded() }
    var rowGap: CGFloat { (Design.rowGap * size.spacingScale * screen.spacingFactor).rounded() }
    var sectionGap: CGFloat { (Design.sectionGap * size.spacingScale * screen.spacingFactor).rounded() }
    var inset: CGFloat { (Design.inset * size.spacingScale * screen.spacingFactor).rounded() }
    func spacing(_ base: CGFloat) -> CGFloat { (base * size.spacingScale * screen.spacingFactor).rounded() }

    /// Overall multiplier for cards: S/M/L/XL × fine-tune × screen.
    var cardScale: CGFloat { CGFloat(size.cardSize.factor * size.cardScale) * screen.sizeFactor }
    /// Grid card width bounds, on this screen.
    var cardWidthRange: ClosedRange<CGFloat> {
        let low = (Design.minCardWidth * cardScale).rounded()
        let high = max(low + 1, min(Design.maxCardWidth * cardScale, screen.size.width * 0.9).rounded())
        return low...high
    }
    /// Multiplier for thumbnails in the switcher and Exposé. Those layouts already size from the
    /// screen height, so this is the person's setting only; use `thumbnail(_:)` for a fixed base.
    var thumbnailMultiplier: CGFloat { CGFloat(size.thumbnailScale) }
    /// A fixed-size thumbnail/icon base on this screen with the person's setting.
    func thumbnail(_ base: CGFloat) -> CGFloat { (base * CGFloat(size.thumbnailScale) * screen.sizeFactor).rounded() }
    /// Generic geometry (icon sizes, badge sizes) on this screen.
    func scaled(_ base: CGFloat) -> CGFloat { (base * screen.sizeFactor).rounded() }
    /// Pixels to request from a capture for a thumbnail drawn at `points`.
    func capturePixels(forPoints points: CGFloat) -> Int { Int((points * screen.backingScale).rounded()) }

    /// Margins for a full-screen surface: the inset plus the notch / menu-bar safe area.
    var fullScreenInsets: EdgeInsets {
        EdgeInsets(top: inset + screen.safeArea.top, leading: inset + screen.safeArea.leading,
                   bottom: inset + screen.safeArea.bottom, trailing: inset + screen.safeArea.trailing)
    }

    // MARK: Colour

    /// The ink colour of this scheme (white on dark, black on light).
    var foreground: Color { isDark ? .white : .black }
    var primaryText: Color { foreground.opacity(isDark ? 1 : 0.88) }
    var secondaryText: Color { foreground.opacity(textOpacity(isDark ? 0.70 : 0.62)) }
    var tertiaryText: Color { foreground.opacity(textOpacity(isDark ? 0.50 : 0.46)) }
    var quaternaryText: Color { foreground.opacity(textOpacity(isDark ? 0.36 : 0.32)) }
    var hairline: Color { foreground.opacity(increasedContrast ? 0.28 : 0.09) }
    var controlFill: Color { foreground.opacity(increasedContrast ? 0.16 : 0.08) }
    var hoverFill: Color { foreground.opacity(increasedContrast ? 0.14 : 0.06) }
    var selectedFill: Color { foreground.opacity(increasedContrast ? 0.24 : (isDark ? 0.15 : 0.09)) }
    /// Dark veil on dark, white veil on light.
    var scrimColor: Color { isDark ? .black : .white }
    /// The solid background used when Reduce Transparency is on (or the material is none and opacity is 1).
    var opaqueBackground: Color { isDark ? Color(white: 0.115) : Color(white: 0.955) }

    /// Less translucent surfaces need less boost; very translucent ones raise secondary text.
    private func textOpacity(_ base: Double) -> Double {
        var value = base
        if increasedContrast { value = min(1, base + 0.22) }
        let deficit = max(0, 0.75 - coverage)
        return min(1, value + deficit * 0.35)
    }

    /// The colour wash for a surface. `context` is the Space colour where the surface has one.
    func wash(context: Color?) -> Color? {
        guard tint.strength > 0.01 else { return nil }
        switch tint.source {
        case .none: return nil
        case .accent: return accent
        case .space: return context ?? accent
        case .custom: return tint.customHex.color
        }
    }

    // MARK: Translucency

    /// How strongly the frost covers what is behind (0 none … 1 opaque), before opacity.
    private var materialCoverage: Double {
        guard translucency.backgroundBlur else { return 0 }
        switch translucency.material {
        case .ultraThin: return 0.30
        case .thin: return 0.45
        case .regular: return 0.60
        case .thick: return 0.75
        case .none: return 0
        }
    }

    /// Opacity applied to the frost view itself (thin materials are the same frost, less of it).
    var materialStrength: Double {
        switch translucency.material {
        case .ultraThin: return 0.45
        case .thin: return 0.65
        case .regular: return 0.85
        case .thick: return 1
        case .none: return 0
        }
    }

    var drawsMaterial: Bool { !isOpaqueFallback && translucency.backgroundBlur && translucency.material != .none }
    /// A neutral veil that hides the wallpaper's colour when "wallpaper through" is off.
    var neutralVeil: Double { translucency.wallpaperThrough ? 0 : 0.18 }

    /// Fraction of the backdrop hidden by the surface (material, veil, scrim) times panel opacity.
    var coverage: Double {
        if isOpaqueFallback { return 1 }
        let hidden = 1 - (1 - materialCoverage) * (1 - neutralVeil) * (1 - translucency.scrimOpacity)
        return hidden * translucency.panelOpacity
    }

    /// Worst-case backdrop luminance behind text: a white wallpaper under dark ink-on-dark, a
    /// black one under light. Linear approximation; good enough to decide when to add a plate.
    private func worstBackdropLuminance(extraCover: Double = 0) -> Double {
        let covered = 1 - (1 - coverage) * (1 - extraCover)
        return isDark ? (1 - covered) : covered
    }

    /// WCAG contrast of primary text against the worst-case backdrop, with an optional plate.
    func worstCaseContrast(plate: Double = 0) -> Double {
        let backdrop = worstBackdropLuminance(extraCover: plate)
        return isDark ? 1.05 / (backdrop + 0.05) : (backdrop + 0.05) / 0.05
    }

    /// Opacity of a scheme-coloured plate behind labels so primary text reaches `target` contrast
    /// on the worst wallpaper (3:1 = WCAG large/bold text, what our labels are). 0 when not needed.
    func labelPlateOpacity(target: Double = 3) -> Double {
        guard !isOpaqueFallback else { return 0 }
        let current = worstCaseContrast()
        if current >= target { return increasedContrast ? 0.35 : 0 }
        let exposed = 1 - coverage
        guard exposed > 0 else { return 0 }
        let needed: Double
        if isDark {
            // 1.05 / (L + 0.05) = target → L = 1.05 / target − 0.05; L = exposed × (1 − p)
            let maxLum = 1.05 / target - 0.05
            needed = 1 - maxLum / exposed
        } else {
            // (L + 0.05) / 0.05 = target → L = 0.05 × target − 0.05; L = 1 − exposed × (1 − p)
            let minLum = 0.05 * target - 0.05
            needed = 1 - (1 - minLum) / exposed
        }
        return max(increasedContrast ? 0.35 : 0, needed).clamped(0, 0.85)
    }

    /// Text drawn straight on a very translucent surface gets a soft shadow (dark scheme only;
    /// a light shadow under dark text reads as blur).
    var textShadowOpacity: Double {
        guard isDark, !isOpaqueFallback else { return 0 }
        return coverage < 0.8 ? 0.55 : 0
    }

    /// What a material looks like when it cannot be sampled (offscreen renders, the settings
    /// preview): a flat, scheme-coloured approximation.
    var simulatedMaterial: Color {
        isDark ? Color(white: 0.10) : Color(white: 0.99)
    }

    /// The AppKit material for this scheme.
    var nsMaterial: NSVisualEffectView.Material { isDark ? .hudWindow : .popover }
    var nsAppearance: NSAppearance? { NSAppearance(named: isDark ? .darkAqua : .aqua) }
}

// MARK: - Resolution

enum AppearanceResolver {
    static func resolve(_ appearance: Appearance, surface: AppearanceSurface,
                        system: SystemAccessibility, screen: AppearanceScreen) -> SurfaceStyle {
        let override = appearance.overrides[surface]
        var translucency = (override?.translucency ?? appearance.translucency).sanitized()
        let tint = (override?.tint ?? appearance.tint).sanitized()
        var shape = appearance.shape.sanitized()
        let size = (override?.size ?? appearance.size).sanitized()
        let motionSettings = appearance.motion.sanitized()

        let scheme: ColorScheme
        switch appearance.colorScheme {
        case .dark: scheme = .dark
        case .light: scheme = .light
        case .system: scheme = system.prefersDark ? .dark : .light
        }

        let opaque = motionSettings.reduceTransparencyFallback && system.reduceTransparency
        if opaque {
            translucency = TranslucencySettings(material: .none, backgroundBlur: false, panelOpacity: 1,
                                                scrimOpacity: 0.9, wallpaperThrough: false)
        }
        if system.increaseContrast {
            shape.borderWidth = max(shape.borderWidth, 1.5)
            shape.borderOpacity = max(shape.borderOpacity, 0.6)
            translucency.scrimOpacity = max(translucency.scrimOpacity, 0.5)
            translucency.panelOpacity = max(translucency.panelOpacity, 0.9)
        }

        let reduceMotion = motionSettings.honorReduceMotion && system.reduceMotion
        var transition = motionSettings.spaceTransition
        if reduceMotion && transition == .slide { transition = .fade }
        let motion = MotionTokens(speed: motionSettings.speed, bounciness: motionSettings.bounciness,
                                  spaceTransition: transition, reduceMotion: reduceMotion)

        let fontScale = CGFloat(size.fontScale) * screen.fontFactor * (system.increaseContrast ? 1.04 : 1)

        return SurfaceStyle(surface: surface, scheme: scheme,
                            accent: appearance.accentHex?.color ?? Color.accentColor,
                            translucency: translucency, tint: tint, shape: shape, size: size,
                            labels: appearance.labels, motion: motion, screen: screen,
                            isOpaqueFallback: opaque, increasedContrast: system.increaseContrast,
                            type: TypeScale(scale: fontScale))
    }

    static func spaceTransition(_ appearance: Appearance, system: SystemAccessibility) -> SpaceTransitionSpec {
        let motion = appearance.motion.sanitized()
        let reduce = motion.honorReduceMotion && system.reduceMotion
        var style = motion.spaceTransition
        if reduce && style == .slide { style = .fade }
        let base: TimeInterval = style == .fade ? 0.18 : 0.24
        let duration = reduce ? min(base, 0.15) : base / motion.speed
        return SpaceTransitionSpec(style: style, duration: style == .none ? 0 : duration,
                                   bounce: reduce ? 0 : motion.bounciness * 0.6)
    }
}
