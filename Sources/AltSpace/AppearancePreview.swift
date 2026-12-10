// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// Miniatures of AltSpace's surfaces drawn only from `SurfaceStyle` tokens and fake data, for the
// settings' live preview, the preset gallery and the offscreen snapshots. They never touch the
// Spaces model, the window list or the capture pipeline.

// MARK: - Fake data

struct PreviewWindow: Identifiable {
    let id: Int
    /// Normalised frame inside the desktop (0…1).
    let frame: CGRect
    let color: Color
    let symbol: String
    let app: String
    let title: String
}

enum PreviewData {
    static let windows: [PreviewWindow] = [
        PreviewWindow(id: 1, frame: CGRect(x: 0.06, y: 0.10, width: 0.52, height: 0.62),
                      color: Color(red: 0.36, green: 0.62, blue: 1.0), symbol: "safari", app: "Safari",
                      title: String(localized: "Release notes")),
        PreviewWindow(id: 2, frame: CGRect(x: 0.44, y: 0.30, width: 0.48, height: 0.56),
                      color: Color(red: 0.98, green: 0.60, blue: 0.24), symbol: "terminal", app: "Terminal",
                      title: "~/Developer"),
        PreviewWindow(id: 3, frame: CGRect(x: 0.14, y: 0.62, width: 0.30, height: 0.30),
                      color: Color(red: 0.42, green: 0.82, blue: 0.56), symbol: "music.note", app: "Music",
                      title: String(localized: "Now playing")),
    ]

    static let spaceColors: [Color] = [
        Color(red: 0.36, green: 0.62, blue: 1.00), Color(red: 0.98, green: 0.60, blue: 0.24),
        Color(red: 0.42, green: 0.82, blue: 0.56), Color(red: 0.80, green: 0.45, blue: 0.95),
        Color(red: 0.95, green: 0.38, blue: 0.48), Color(red: 0.35, green: 0.80, blue: 0.86),
    ]
    /// Sample Space names the person reads in the preview (not theirs), so they are translated.
    static let spaceNames = [String(localized: "Work"), String(localized: "Code"), String(localized: "Music"),
                             String(localized: "Design"), String(localized: "Mail"), String(localized: "Research")]
    static let spaceSymbols = ["briefcase", "chevron.left.forwardslash.chevron.right", "music.note",
                               "paintbrush", "envelope", "books.vertical"]
}

/// A desktop picture we can draw anywhere: bright and dark regions so translucency and the
/// contrast plates are tested against both extremes.
struct PreviewWallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.98, green: 0.72, blue: 0.42), Color(red: 0.45, green: 0.32, blue: 0.85),
                                    Color(red: 0.08, green: 0.12, blue: 0.30)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.95), .clear], center: UnitPoint(x: 0.72, y: 0.30),
                           startRadius: 0, endRadius: 260)
            RadialGradient(colors: [Color(red: 0.2, green: 0.85, blue: 0.75).opacity(0.7), .clear],
                           center: UnitPoint(x: 0.12, y: 0.85), startRadius: 0, endRadius: 300)
        }
    }
}

// MARK: - Building blocks

struct PreviewAppIcon: View {
    let color: Color
    let symbol: String
    let side: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
            .fill(LinearGradient(colors: [color, color.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: side * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
    }
}

/// A fake window: a light body with a title bar in the app's colour.
struct PreviewWindowShape: View {
    let window: PreviewWindow
    let style: SurfaceStyle
    var showIcon: Bool

    var body: some View {
        GeometryReader { geo in
            let corner = min(6, min(geo.size.width, geo.size.height) / 5)
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            ZStack(alignment: .top) {
                shape.fill(Color(white: 0.96))
                Rectangle().fill(window.color.opacity(0.85)).frame(height: max(4, geo.size.height * 0.16))
                VStack(alignment: .leading, spacing: max(2, geo.size.height * 0.06)) {
                    ForEach(0..<3, id: \.self) { line in
                        Capsule().fill(Color.black.opacity(0.12))
                            .frame(width: geo.size.width * (line == 2 ? 0.4 : 0.7), height: max(2, geo.size.height * 0.05))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, geo.size.height * 0.28)
                .padding(.horizontal, geo.size.width * 0.1)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3 * style.shape.shadowStrength), radius: 3, y: 1.5)
            .overlay(alignment: .bottomLeading) {
                if showIcon && geo.size.width > 40 {
                    PreviewAppIcon(color: window.color, symbol: window.symbol,
                                   side: min(18, geo.size.width * 0.22)).padding(3)
                }
            }
        }
    }
}

/// The overview card, as `SpaceCard` draws it, from tokens only.
struct PreviewSpaceCard: View {
    let style: SurfaceStyle
    let index: Int
    var isCurrent = false
    var isSelected = false
    var width: CGFloat
    var windows: [PreviewWindow] = PreviewData.windows

    private var color: Color { PreviewData.spaceColors[index % PreviewData.spaceColors.count] }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
        let height = width / Design.cardAspect
        VStack(spacing: 0) {
            ZStack {
                OverviewDesktopBackground(tint: color)
                ForEach(windows) { window in
                    PreviewWindowShape(window: window, style: style, showIcon: style.labels.appIcons)
                        .frame(width: window.frame.width * width, height: window.frame.height * height)
                        .position(x: window.frame.midX * width, y: window.frame.midY * height)
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(style.border, lineWidth: style.borderWidth))
            .overlay(alignment: .topLeading) {
                if isCurrent && style.labels.currentBadge { CurrentBadge(style: style).padding(8) }
            }
            .overlay(alignment: .topTrailing) {
                if style.labels.spaceNumbers { SpaceNumberBadge(style: style, number: index + 1).padding(7) }
            }
            .overlay(
                RoundedRectangle(cornerRadius: style.cardRadius + 5, style: .continuous)
                    .strokeBorder(style.accent, lineWidth: 3)
                    .padding(-6)
                    .opacity(isSelected ? 1 : 0)
            )
            .shadow(color: style.shadow(isSelected ? 2 : 1).color, radius: style.shadow(isSelected ? 2 : 1).radius,
                    y: style.shadow(isSelected ? 2 : 1).y)

            HStack(spacing: 6) {
                Image(systemName: PreviewData.spaceSymbols[index % PreviewData.spaceSymbols.count])
                    .font(style.type.font(11, .semibold))
                    .foregroundStyle(color)
                Text(PreviewData.spaceNames[index % PreviewData.spaceNames.count])
                    .font(isCurrent ? style.type.emphasis : style.type.body)
                    .foregroundStyle(isCurrent ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                Text("\(windows.count) windows")
                    .font(style.type.caption)
                    .foregroundStyle(style.tertiaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .legible(style)
            .padding(.horizontal, 6)
            .frame(height: style.type.size(13) + 14)
            .labelPlate(style, in: RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous))
            .padding(.top, 5)
        }
        .frame(width: width)
    }
}

struct CurrentBadge: View {
    let style: SurfaceStyle

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Color.green).frame(width: 6, height: 6)
            Text("Current")
                .font(style.type.micro)
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .frame(height: style.type.size(9.5) + 10)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .accessibilityLabel("Current Space")
    }
}

struct SpaceNumberBadge: View {
    let style: SurfaceStyle
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(style.type.number)
            .foregroundStyle(.white.opacity(0.9))
            .frame(minWidth: style.type.size(11) + 9, minHeight: style.type.size(11) + 7)
            .background(Capsule().fill(Color.black.opacity(0.42)))
            .accessibilityLabel("Desktop \(number)")
    }
}

/// A switcher tile (thumbnail style), from tokens only.
struct PreviewSwitcherTile: View {
    let style: SurfaceStyle
    let window: PreviewWindow
    var isSelected = false
    var thumbHeight: CGFloat

    var body: some View {
        let radius = style.radius(14)
        VStack(spacing: 6) {
            PreviewWindowShape(window: window, style: style, showIcon: false)
                .aspectRatio(1.5, contentMode: .fit)
                .frame(height: thumbHeight)
            HStack(spacing: 6) {
                if style.labels.appIcons {
                    PreviewAppIcon(color: window.color, symbol: window.symbol, side: style.type.size(16))
                }
                Text(style.labels.windowTitles ? window.title : window.app)
                    .font(style.type.font(13, .semibold))
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .legible(style)
            }
        }
        .padding(8)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(style.selectedFill)
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(style.accent.opacity(0.95), lineWidth: 2.5))
            }
        }
    }
}

// MARK: - Stage

/// The live preview: a desktop, an overview surface with two cards, and a switcher panel on top.
/// Materials are simulated (blurred wallpaper + flat frost) so it renders identically on screen and
/// offscreen.
struct AppearancePreviewStage: View {
    let overview: SurfaceStyle
    let switcher: SurfaceStyle
    /// Scales the whole composition (the gallery uses tiny stages).
    var zoom: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                PreviewWallpaper()
                blurredWallpaper(style: overview)
                ThemedSurfaceBackground(style: overview, context: PreviewData.spaceColors[0])

                VStack(alignment: .leading, spacing: 10 * zoom) {
                    Text("Spaces")
                        .font(overview.type.font(22 * zoom, .semibold))
                        .foregroundStyle(overview.primaryText)
                        .legible(overview)
                    HStack(alignment: .top, spacing: overview.gap * zoom * 0.6) {
                        PreviewSpaceCard(style: overview, index: 0, isCurrent: true, width: 170 * zoom)
                        PreviewSpaceCard(style: overview, index: 1, isSelected: true, width: 170 * zoom,
                                         windows: Array(PreviewData.windows.prefix(1)))
                    }
                }
                .padding(16 * zoom)
                .environment(\.colorScheme, overview.scheme)

                switcherPanel
                    .position(x: size.width - 150 * zoom, y: size.height - 92 * zoom)
                    .environment(\.colorScheme, switcher.scheme)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .environment(\.appearanceSimulatesMaterial, true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the overview and the switcher with the current appearance")
    }

    @ViewBuilder
    private func blurredWallpaper(style: SurfaceStyle) -> some View {
        if style.drawsMaterial {
            PreviewWallpaper()
                .blur(radius: 18 * zoom)
                .opacity(style.translucency.panelOpacity)
        }
    }

    private var switcherPanel: some View {
        let radius = switcher.panelRadius * zoom
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return HStack(spacing: 6 * zoom) {
            PreviewSwitcherTile(style: switcher, window: PreviewData.windows[0], isSelected: true, thumbHeight: 56 * zoom)
            PreviewSwitcherTile(style: switcher, window: PreviewData.windows[1], thumbHeight: 56 * zoom)
        }
        .padding(10 * zoom)
        .frame(width: 280 * zoom)
        .background {
            ZStack {
                if switcher.drawsMaterial {
                    PreviewWallpaper().blur(radius: 16 * zoom)
                }
                ThemedSurfaceBackground(style: switcher, context: switcher.accent)
            }
            .clipShape(shape)
        }
        .surfaceChrome(switcher, radius: radius, level: 2)
    }
}

/// A full-screen miniature of the overview on a given screen: shows how card size, spacing,
/// type and the notch inset resolve on that screen. Used by the snapshots' screen matrix.
struct AppearanceScreenMock: View {
    let overview: SurfaceStyle
    let switcher: SurfaceStyle

    var body: some View {
        let screen = overview.screen
        let insets = overview.fullScreenInsets
        let usable = screen.size.width - insets.leading - insets.trailing
        let range = overview.cardWidthRange
        let gap = overview.gap
        let columns = max(1, min(6, Int((usable + gap) / (range.lowerBound + gap))))
        let cardWidth = min(range.upperBound, (usable - gap * CGFloat(columns - 1)) / CGFloat(columns))

        ZStack(alignment: .topLeading) {
            PreviewWallpaper()
            if overview.drawsMaterial { PreviewWallpaper().blur(radius: 30) }
            ThemedSurfaceBackground(style: overview, context: PreviewData.spaceColors[0])

            if screen.hasNotch {
                // The camera housing, so the safe-area inset is visible in the render.
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                    .fill(Color.black)
                    .frame(width: max(screen.notchWidth, 180), height: screen.safeArea.top)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            VStack(alignment: .leading, spacing: overview.rowGap) {
                HStack {
                    Text("Spaces")
                        .font(overview.type.display)
                        .foregroundStyle(overview.primaryText)
                        .legible(overview)
                    Spacer()
                    Text(verbatim: "\(Int(screen.size.width))×\(Int(screen.size.height)) pt · card \(Int(cardWidth)) pt · type ×\(String(format: "%.2f", overview.type.scale))")
                        .font(overview.type.caption)
                        .foregroundStyle(overview.secondaryText)
                        .legible(overview)
                }
                let rows = stride(from: 0, to: 6, by: columns).map { start in Array(start..<min(6, start + columns)) }
                ForEach(rows, id: \.first) { row in
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(row, id: \.self) { index in
                            PreviewSpaceCard(style: overview, index: index, isCurrent: index == 0,
                                             isSelected: index == 1, width: cardWidth,
                                             windows: Array(PreviewData.windows.prefix(3 - index % 3)))
                        }
                    }
                }
            }
            .padding(insets)
            .environment(\.colorScheme, overview.scheme)
        }
        .frame(width: screen.size.width, height: screen.size.height)
        .clipped()
        .environment(\.appearanceSimulatesMaterial, true)
    }
}
