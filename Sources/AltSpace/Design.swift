// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// One set of measurements, one type scale, two surfaces. Everything the panels draw
/// comes from here so the overview, the quick switch and setup feel like one app.
enum Design {
    // Geometry
    static let panelRadius: CGFloat = 20
    static let cardRadius: CGFloat = 16
    static let controlRadius: CGFloat = 10
    static let gap: CGFloat = 20
    static let rowGap: CGFloat = 20
    static let sectionGap: CGFloat = 30
    static let inset: CGFloat = 32
    static let minCardWidth: CGFloat = 300
    static let maxCardWidth: CGFloat = 820
    /// Cards are 16:10, like the screens they describe.
    static let cardAspect: CGFloat = 1.6

    // Type scale: 22 / 15 / 13 / 11 / 10.5 / 10
    enum Typeface {
        static let display = Font.system(size: 22, weight: .semibold)
        static let title = Font.system(size: 15, weight: .semibold)
        static let body = Font.system(size: 13, weight: .regular)
        static let emphasis = Font.system(size: 13, weight: .medium)
        static let label = Font.system(size: 11, weight: .medium)
        static let caps = Font.system(size: 10.5, weight: .semibold)
        static let caption = Font.system(size: 10, weight: .medium)
        static let key = Font.system(size: 10, weight: .semibold, design: .rounded)
        static let number = Font.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit()
        static let largeNumber = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
    }

    /// The shared AppKit material. Panels put a scheme-appropriate scrim on top of it.
    static var backdrop: some View {
        VisualEffect(material: .hudWindow, blending: .behindWindow)
    }

    /// `LG FULL HD` reads like a part number; `LG Full HD` reads like a monitor.
    static func cleanDisplayName(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The WindowServer's fallback name ("Display") is ours to translate; real names are the system's.
        guard !name.isEmpty, name != "Display" else { return String(localized: "Display") }
        let acronyms: Set<String> = ["HD", "FHD", "QHD", "UHD", "4K", "5K", "IPS", "LED", "LCD", "OLED", "HDR"]
        let words = name.split(separator: " ").map { word -> String in
            let token = String(word)
            let isAllCaps = token == token.uppercased() && token != token.lowercased()
            guard isAllCaps, token.count > 3,
                  !acronyms.contains(token),
                  token.rangeOfCharacter(from: .decimalDigits) == nil
            else { return token }
            return token.prefix(1).uppercased() + token.dropFirst().lowercased()
        }
        return words.joined(separator: " ")
    }
}

/// The one translucent surface every overlay sits on: the behind-window blur, a single scrim and
/// a faint accent wash. Exactly one material layer — stacking Liquid Glass on top of the blur drew
/// a second, differently tinted sheet (the dark rectangle seen at panel corners and the seam
/// across ultrawide overviews).
///
/// Themed: inside an `.appearanceScope(...)` (or with an explicit `style:`) every layer comes from
/// the appearance settings, live. Outside a scope (Setup) it keeps the fixed dark overlay look.
/// The Settings window does not use it: it is ordinary app chrome (`SettingsPalette`) and follows
/// the system's Light/Dark appearance like any other Mac window.
struct PanelSurface: View {
    /// The contextual colour for a `TintSource.space` wash (the display's / selected Space's colour).
    var accent: Color?
    /// Opacity of the dark scrim for the unthemed look. Ignored when themed.
    var scrim: Double = 0.62
    /// Explicit tokens; `nil` = resolve from the environment scope.
    var style: SurfaceStyle?
    /// False when the host window frosts with its own NSVisualEffectView.
    var includesMaterial: Bool = true

    @Environment(\.appearance) private var store
    @Environment(\.appearanceScope) private var scope
    @Environment(\.appearanceScreen) private var screen

    init(accent: Color? = nil, scrim: Double = 0.62) {
        self.accent = accent
        self.scrim = scrim
    }

    init(style: SurfaceStyle, accent: Color? = nil, includesMaterial: Bool = true) {
        self.style = style
        self.accent = accent
        self.includesMaterial = includesMaterial
    }

    var body: some View {
        Group {
            if let resolved = style ?? scope.map({ store.surface($0, screen: screen ?? .reference) }) {
                ThemedSurfaceBackground(style: resolved, context: accent, includesMaterial: includesMaterial)
            } else {
                legacy
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var legacy: some View {
        ZStack {
            VisualEffect(material: .hudWindow, blending: .behindWindow)
            // Every user of PanelSurface is an overlay on top of live content, so the scrim is
            // always dark: a light sheet over a desktop makes previews and text unreadable.
            Rectangle()
                .fill(Color.black.opacity(scrim))

            if let accent {
                RadialGradient(colors: [accent.opacity(0.16), .clear],
                               center: .topTrailing, startRadius: 30, endRadius: 1150)
                RadialGradient(colors: [Color(red: 0.30, green: 0.52, blue: 1.0).opacity(0.10), .clear],
                               center: .bottomLeading, startRadius: 20, endRadius: 1000)
            }

            LinearGradient(colors: [.white.opacity(0.04), .clear],
                           startPoint: .top, endPoint: .center)
        }
    }
}

/// Liquid Glass on macOS 26+, the frosted material before it. One call site per surface so
/// panels, cards and controls share the same refraction instead of three imitations of it.
extension View {
    @ViewBuilder
    func glassSurface(radius: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let glass: Glass = {
                var glass = Glass.regular
                if let tint { glass = glass.tint(tint) }
                if interactive { glass = glass.interactive() }
                return glass
            }()
            self.glassEffect(glass, in: shape)
        } else {
            self
        }
    }

    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = {
                var glass = Glass.regular
                if let tint { glass = glass.tint(tint) }
                if interactive { glass = glass.interactive() }
                return glass
            }()
            self.glassEffect(glass, in: Capsule())
        } else {
            self
        }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(height: 1)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode
    /// Forces dark/light frost regardless of the window's appearance (themes may differ from it).
    var appearance: NSAppearance? = nil

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        view.appearance = appearance
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        if view.appearance?.name != appearance?.name { view.appearance = appearance }
    }
}

/// Shown while Accessibility or Screen Recording is missing. A quiet notice, not an alarm:
/// the icon carries the colour, the row stays on the panel's own surface.
struct PermissionBanner: View {
    let needsAccessibility: Bool
    let needsScreen: Bool
    let grant: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var title: String {
        needsAccessibility ? String(localized: "Accessibility access is off") : String(localized: "Previews are hidden")
    }

    private var detail: String {
        needsAccessibility
            ? String(localized: "AltSpace can’t answer ⌥Tab or ⌘Tab until macOS trusts it.")
            : String(localized: "Allow Screen Recording to see live previews instead of app icons.")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 0.42, green: 0.66, blue: 1.0))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.66))
                    // Portuguese runs ~30% longer: wrap to a second line rather than cut it off.
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button(action: grant) {
                Text("Grant Access")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.055 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct KeyCap: View {
    /// A key glyph ("⌘", "⇥") or a key name ("Space", "esc"); names go through `loc`.
    let text: String

    @Environment(\.settingsChrome) private var settingsChrome

    var body: some View {
        Text(loc(text))
            .font(settingsChrome ? .system(size: 12, weight: .medium, design: .rounded) : Design.Typeface.key)
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, settingsChrome ? 6 : 5)
            .frame(minWidth: settingsChrome ? 24 : 18, minHeight: settingsChrome ? 22 : 18)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
    }
}

/// A small, habit-forming button used inside cards and setup rows. Inside the Settings window
/// (`settingsChrome`) it is the native bordered push button, so every page — including the
/// ones other modules contribute — shows the same macOS control with 13 pt text.
/// `title` is English source text, shown through `loc` (call sites pass literals).
struct SoftButton: View {
    let title: String
    var prominent: Bool = false
    let action: () -> Void

    @Environment(\.settingsChrome) private var settingsChrome

    var body: some View {
        if settingsChrome {
            if prominent {
                Button(loc(title), action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            } else {
                Button(loc(title), action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        } else {
            Button(action: action) {
                Text(loc(title))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(prominent ? Color.white : Color.primary)
                    .padding(.horizontal, prominent ? 14 : 12)
                    .frame(minHeight: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(prominent ? Color.accentColor : Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(prominent ? 0.0 : 0.12), lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Settings chrome

private struct SettingsChromeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside the Settings window: shared controls (`SoftButton`) switch to the native
    /// AppKit look instead of the overlay look they use on the translucent panels.
    var settingsChrome: Bool {
        get { self[SettingsChromeKey.self] }
        set { self[SettingsChromeKey.self] = newValue }
    }
}

/// Colours of the Settings window. It is a normal Mac window, so it follows the system's Light or
/// Dark appearance (and Increase Contrast) instead of the dark overlay surface the panels use.
///
/// Text tokens are measured, not guessed: on a card (`cardFill` over `windowBackgroundColor`)
/// `secondaryText` is 6.0:1 in Light and 6.4:1 in Dark, where AppKit's `secondaryLabelColor`
/// is only 3.9:1 in Light. The status tints are the text-safe variants (≥ 4.6:1 on a card) and are
/// also used for icons. `tertiary` is for decoration and glyphs, never for text.
enum SettingsPalette {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let primaryText = Color(nsColor: .labelColor)
    static let secondaryText = Color(nsColor: dynamic(light: .init(white: 0, alpha: 0.62),
                                                      dark: .init(white: 1, alpha: 0.62),
                                                      lightContrast: .init(white: 0, alpha: 0.80),
                                                      darkContrast: .init(white: 1, alpha: 0.80)))
    static let tertiary = Color(nsColor: dynamic(light: .init(white: 0, alpha: 0.42),
                                                 dark: .init(white: 1, alpha: 0.40)))
    static let cardFill = Color(nsColor: dynamic(light: .init(white: 0, alpha: 0.035),
                                                 dark: .init(white: 1, alpha: 0.055)))
    static let cardStroke = Color(nsColor: dynamic(light: .init(white: 0, alpha: 0.07),
                                                   dark: .init(white: 1, alpha: 0.08),
                                                   lightContrast: .init(white: 0, alpha: 0.35),
                                                   darkContrast: .init(white: 1, alpha: 0.35)))
    static let green = Color(nsColor: dynamic(light: .init(srgbRed: 0.10, green: 0.50, blue: 0.22, alpha: 1),
                                              dark: .init(srgbRed: 0.36, green: 0.78, blue: 0.52, alpha: 1)))
    static let orange = Color(nsColor: dynamic(light: .init(srgbRed: 0.60, green: 0.36, blue: 0.0, alpha: 1),
                                               dark: .init(srgbRed: 0.95, green: 0.67, blue: 0.30, alpha: 1)))
    static let blue = Color(nsColor: dynamic(light: .init(srgbRed: 0.04, green: 0.36, blue: 0.84, alpha: 1),
                                             dark: .init(srgbRed: 0.42, green: 0.66, blue: 1.0, alpha: 1)))
    static let red = Color(nsColor: dynamic(light: .init(srgbRed: 0.71, green: 0.14, blue: 0.09, alpha: 1),
                                            dark: .init(srgbRed: 1.0, green: 0.42, blue: 0.42, alpha: 1)))

    static let cardRadius: CGFloat = 10

    private static func dynamic(light: NSColor, dark: NSColor,
                                lightContrast: NSColor? = nil, darkContrast: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua,
                                               .accessibilityHighContrastAqua,
                                               .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: return dark
            case .accessibilityHighContrastDarkAqua?: return darkContrast ?? dark
            case .accessibilityHighContrastAqua?: return lightContrast ?? light
            default: return light
            }
        }
    }
}
