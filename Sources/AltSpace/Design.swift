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
        guard !name.isEmpty, name != "Display" else { return "Display" }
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
/// the appearance settings, live. Outside a scope (Settings, Setup) it keeps the fixed chrome look,
/// so app windows do not turn into see-through overlays when the person picks a glassy theme.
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
        needsAccessibility ? "Accessibility access is off" : "Previews are hidden"
    }

    private var detail: String {
        needsAccessibility
            ? "AltSpace can’t answer ⌥Tab or ⌃Space until macOS trusts it."
            : "Allow Screen Recording to see live previews instead of app icons."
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
                    .lineLimit(1)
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
        .frame(height: 52)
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
    let text: String

    var body: some View {
        Text(text)
            .font(Design.Typeface.key)
            .foregroundStyle(.primary.opacity(0.82))
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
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

/// A small, habit-forming button used inside cards and setup rows.
struct SoftButton: View {
    let title: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, prominent ? 14 : 11)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(prominent ? Color.accentColor : Color.primary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(prominent ? 0.0 : 0.12), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
