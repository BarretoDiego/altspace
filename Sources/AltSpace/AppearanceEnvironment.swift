// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import ObjectiveC

// How views get the theme: the store travels in the environment, each panel root names its
// surface and screen once (`.appearanceScope(.switcher, screen: …)`), and leaf views read the
// resolved tokens with `@SurfaceTokens private var style`. No leaf view touches a global.

extension EnvironmentValues {
    /// The theme store. Defaults to the app's shared store; previews and snapshots inject their own.
    @Entry var appearance: AppearanceStore = AppearanceStore.shared
    /// Which surface this subtree belongs to. `nil` outside a themed panel (Settings, Setup).
    @Entry var appearanceScope: AppearanceSurface? = nil
    /// The screen this subtree is drawn on. `nil` = the 1920×1080 reference.
    @Entry var appearanceScreen: AppearanceScreen? = nil
    /// Offscreen renders and the settings preview cannot sample the desktop: draw materials flat.
    @Entry var appearanceSimulatesMaterial: Bool = false
}

/// The resolved tokens for the surface this view lives in, live.
///
///     @SurfaceTokens(.overview) private var style
///     Text(name).font(style.type.title).foregroundStyle(style.primaryText)
///
/// The argument is the fallback surface when no `.appearanceScope` is set above the view.
@propertyWrapper
struct SurfaceTokens: DynamicProperty {
    @Environment(\.appearance) private var store
    @Environment(\.appearanceScope) private var scope
    @Environment(\.appearanceScreen) private var screen
    private let fallback: AppearanceSurface

    init(_ fallback: AppearanceSurface = .overview) {
        self.fallback = fallback
    }

    var wrappedValue: SurfaceStyle {
        store.surface(scope ?? fallback, screen: screen ?? .reference)
    }
}

// MARK: - Scope

extension View {
    /// Marks a panel root: names its surface, records its screen, and applies the theme's colour
    /// scheme and accent to everything inside.
    func appearanceScope(_ surface: AppearanceSurface, screen: AppearanceScreen? = nil) -> some View {
        modifier(AppearanceScopeModifier(surface: surface, screen: screen, onlyIfUnset: false))
    }

    func appearanceScope(_ surface: AppearanceSurface, nsScreen: NSScreen?) -> some View {
        appearanceScope(surface, screen: nsScreen.map(AppearanceScreen.init))
    }

    /// Same, but keeps a scope an ancestor already set (for views that are sometimes a root and
    /// sometimes embedded, like the native-mode overview).
    func appearanceDefaultScope(_ surface: AppearanceSurface, screen: AppearanceScreen? = nil) -> some View {
        modifier(AppearanceScopeModifier(surface: surface, screen: screen, onlyIfUnset: true))
    }
}

private struct AppearanceScopeModifier: ViewModifier {
    let surface: AppearanceSurface
    let screen: AppearanceScreen?
    let onlyIfUnset: Bool

    @Environment(\.appearance) private var store
    @Environment(\.appearanceScope) private var inheritedScope
    @Environment(\.appearanceScreen) private var inheritedScreen

    func body(content: Content) -> some View {
        let scope = onlyIfUnset ? (inheritedScope ?? surface) : surface
        let resolvedScreen = screen ?? inheritedScreen
        let style = store.surface(scope, screen: resolvedScreen ?? .reference)
        content
            .environment(\.appearanceScope, scope)
            .environment(\.appearanceScreen, resolvedScreen)
            .environment(\.colorScheme, style.scheme)
            .tint(style.accent)
    }
}

// MARK: - Legibility

extension View {
    /// Text on a translucent surface: a soft shadow when the backdrop may be bright.
    func legible(_ style: SurfaceStyle) -> some View {
        shadow(color: .black.opacity(style.textShadowOpacity), radius: style.textShadowOpacity > 0 ? 2.5 : 0, y: 0.5)
    }

    /// A contrast plate behind a group of labels, only as opaque as the worst-case wallpaper
    /// needs (`SurfaceStyle.labelPlateOpacity`). Invisible on solid themes.
    func labelPlate<S: InsettableShape>(_ style: SurfaceStyle, in shape: S, target: Double = 3) -> some View {
        background(shape.fill(style.scrimColor.opacity(style.labelPlateOpacity(target: target))))
    }

    /// A small floating chip/HUD (feedback toasts, the Mission Control ribbon, transition HUDs):
    /// themed background clipped to `shape`, border and shadow. Use with `@SurfaceTokens(.hud)`.
    func hudSurface<S: InsettableShape>(_ style: SurfaceStyle, in shape: S, context: Color? = nil) -> some View {
        let shadow = style.shadow(2)
        return background(ThemedSurfaceBackground(style: style, context: context).clipShape(shape))
            .overlay(shape.strokeBorder(style.border, lineWidth: max(0.5, style.borderWidth)))
            .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
    }

    /// Hairline border and drop shadow of a free-standing panel or card.
    func surfaceChrome(_ style: SurfaceStyle, radius: CGFloat, level: Double = 1) -> some View {
        let shadow = style.shadow(level)
        return overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(style.border, lineWidth: style.borderWidth)
        )
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
    }
}

// MARK: - Themed background

/// The layered background of a themed surface: frost, neutral veil, scrim, colour wash, sheen —
/// all at the panel opacity. One material layer only (see `PanelSurface`).
struct ThemedSurfaceBackground: View {
    let style: SurfaceStyle
    /// The Space colour for `TintSource.space`.
    var context: Color?
    /// False when the host window already provides the frost (the switcher's NSVisualEffectView).
    var includesMaterial: Bool = true

    @Environment(\.appearanceSimulatesMaterial) private var simulate
    @Environment(\.appearanceHostFrosts) private var hostFrosts

    var body: some View {
        ZStack {
            if style.isOpaqueFallback {
                style.opaqueBackground
            } else {
                if includesMaterial && style.drawsMaterial && !hostFrosts {
                    if simulate {
                        style.simulatedMaterial
                    } else {
                        VisualEffect(material: style.nsMaterial, blending: .behindWindow,
                                     appearance: style.nsAppearance)
                            .opacity(style.materialStrength)
                    }
                }
                if style.neutralVeil > 0 {
                    (style.isDark ? Color(white: 0.2) : Color(white: 0.9)).opacity(style.neutralVeil)
                }
                Rectangle().fill(style.scrimColor.opacity(style.translucency.scrimOpacity))
            }

            if let wash = style.wash(context: context) {
                let strength = style.tint.strength
                RadialGradient(colors: [wash.opacity(0.30 * strength), .clear],
                               center: .topTrailing, startRadius: 30, endRadius: 1150)
                RadialGradient(colors: [wash.opacity(0.16 * strength), .clear],
                               center: .bottomLeading, startRadius: 20, endRadius: 1000)
            }

            // Depth: a dark-to-darker veil so the surface reads as a slab, not a wash.
            LinearGradient(colors: [style.scrimColor.opacity(style.isDark ? 0.30 : 0.10), .clear],
                           startPoint: .top, endPoint: .center)

            GlassTexture(isDark: style.isDark, cornerRadius: 0)
        }
        .opacity(style.isOpaqueFallback ? 1 : style.translucency.panelOpacity)
        .allowsHitTesting(false)
    }
}

// MARK: - Window styling (AppKit)

/// The window-level half of the theme, for code that owns NSPanels.
///
///     AppearanceWindowStyler.apply(to: panel, surface: .quickSwitch, screen: screen)
///
/// Sets the panel's appearance (dark/light, so AppKit materials and text match the theme),
/// its shadow and corner radius, and keeps them in sync while the panel lives.
enum AppearanceWindowStyler {
    /// Styles the panel now and re-styles it on every theme change until the panel is deallocated.
    /// `roundCorners` = mask the content view to the theme's panel radius (small panels; not
    /// full-screen overlays).
    static func apply(to panel: NSWindow, surface: AppearanceSurface, screen: NSScreen?,
                      roundCorners: Bool = false, store: AppearanceStore = .shared) {
        let binding = Binding(panel: panel, effect: nil, surface: surface,
                              screen: screen.map(AppearanceScreen.init) ?? .reference,
                              roundCorners: roundCorners, store: store)
        binding.start()
        objc_setAssociatedObject(panel, &bindingKey, binding, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// For a host that frosts with its own NSVisualEffectView (the switcher): material, opacity,
    /// appearance and corner mask follow the theme. Hidden when the theme has no frost.
    static func apply(to effect: NSVisualEffectView, in panel: NSWindow, surface: AppearanceSurface,
                      screen: NSScreen?, store: AppearanceStore = .shared) {
        let binding = Binding(panel: panel, effect: effect, surface: surface,
                              screen: screen.map(AppearanceScreen.init) ?? .reference,
                              roundCorners: true, store: store)
        binding.start()
        objc_setAssociatedObject(panel, &bindingKey, binding, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// One-shot styling without live updates.
    static func style(_ panel: NSWindow, with style: SurfaceStyle, roundCorners: Bool) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = style.nsAppearance
        panel.hasShadow = roundCorners && style.shape.shadowStrength > 0.05
        if roundCorners, let content = panel.contentView {
            content.wantsLayer = true
            content.layer?.cornerRadius = style.panelRadius
            content.layer?.cornerCurve = .continuous
            content.layer?.masksToBounds = true
        }
        panel.invalidateShadow()
    }

    static func style(_ effect: NSVisualEffectView, with style: SurfaceStyle) {
        effect.material = style.nsMaterial
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = style.nsAppearance
        // Never fade the effect view: `alphaValue` applies to the whole container, content
        // included, which is what made the switcher panels see-through and hard to read.
        // Legibility comes from the scrim drawn on top, not from thinning the frost.
        effect.isHidden = false
        effect.alphaValue = 1
        effect.maskImage = roundedMask(radius: style.panelRadius)
    }

    /// A stretchable rounded-rect mask for an NSVisualEffectView.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let radius = max(radius, 1)
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private static var bindingKey: UInt8 = 0

    /// Re-applies the style whenever anything it read changes (Observation), for as long as the
    /// panel keeps it alive.
    private final class Binding: @unchecked Sendable {
        weak var panel: NSWindow?
        weak var effect: NSVisualEffectView?
        let surface: AppearanceSurface
        let screen: AppearanceScreen
        let roundCorners: Bool
        let store: AppearanceStore

        init(panel: NSWindow, effect: NSVisualEffectView?, surface: AppearanceSurface,
             screen: AppearanceScreen, roundCorners: Bool, store: AppearanceStore) {
            self.panel = panel
            self.effect = effect
            self.surface = surface
            self.screen = screen
            self.roundCorners = roundCorners
            self.store = store
        }

        func start() {
            guard panel != nil else { return }
            let resolved = withObservationTracking {
                store.surface(surface, screen: screen)
            } onChange: { [weak self] in
                DispatchQueue.main.async { self?.start() }
            }
            if let panel { AppearanceWindowStyler.style(panel, with: resolved, roundCorners: roundCorners) }
            if let effect { AppearanceWindowStyler.style(effect, with: resolved) }
        }
    }
}
