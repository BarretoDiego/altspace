// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import CoreGraphics

/// The second way to read the Spaces: a Mission Control–style strip of live thumbnails on top,
/// one large desktop underneath. Pure view — the caller supplies the topology, the metadata and
/// the windows, and receives selection / commit intents. Keyboard handling stays with the owner.
///
/// The grid in `OverviewView` remains the default; this is the optional “native” presentation.
struct NativeModeView: View {
    let spaces: [SpaceRef]
    let windows: (SpaceRef) -> [WindowInfo]
    let name: (SpaceRef) -> String
    let color: (SpaceRef) -> Color
    let symbol: (SpaceRef) -> String
    let currentID: CGSSpaceID?
    let selection: Int
    let onSelect: (Int) -> Void
    let onCommit: () -> Void
    let canvas: (SpaceRef) -> CGRect?

    @Environment(\.colorScheme) private var scheme
    @SurfaceTokens(.overview) private var style
    @State private var hovered: CGSSpaceID?

    init(spaces: [SpaceRef],
         windows: @escaping (SpaceRef) -> [WindowInfo],
         name: @escaping (SpaceRef) -> String,
         color: @escaping (SpaceRef) -> Color,
         symbol: @escaping (SpaceRef) -> String,
         currentID: CGSSpaceID?,
         selection: Int,
         onSelect: @escaping (Int) -> Void,
         onCommit: @escaping () -> Void,
         canvas: @escaping (SpaceRef) -> CGRect?) {
        self.spaces = spaces
        self.windows = windows
        self.name = name
        self.color = color
        self.symbol = symbol
        self.currentID = currentID
        self.selection = selection
        self.onSelect = onSelect
        self.onCommit = onCommit
        self.canvas = canvas
    }

    /// The selected strip item, or -1 when the selection lives on another display.
    private var selectedIndex: Int {
        guard !spaces.isEmpty, spaces.indices.contains(selection) else { return -1 }
        return selection
    }

    /// What the big preview shows: the selection, else this display's current Space.
    private var previewIndex: Int {
        if selectedIndex >= 0 { return selectedIndex }
        return spaces.firstIndex { $0.id == currentID } ?? 0
    }

    /// Display aspect, so strip thumbnails and the big preview are the shape of the real screen.
    private var aspect: CGFloat {
        guard let first = spaces.first, let rect = canvas(first), rect.height > 0 else { return Design.cardAspect }
        return min(3.6, max(1.2, rect.width / rect.height))
    }

    private var selectedSpace: SpaceRef? {
        spaces.indices.contains(previewIndex) ? spaces[previewIndex] : nil
    }

    private var accentColor: Color {
        selectedSpace.map(color) ?? .accentColor
    }

    var body: some View {
        GeometryReader { geo in
            let thumbWidth = thumbnailWidth(in: geo.size.width)
            ZStack {
                PanelSurface(accent: accentColor, scrim: 0.66)
                topScrim
                VStack(spacing: 0) {
                    strip(thumbWidth: thumbWidth, width: geo.size.width)
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Embedded in OverviewView: keep the panel's scope if the host set one (with its screen).
        .appearanceDefaultScope(.overview)
    }

    // MARK: - Strip

    /// A darker band behind the thumbnails, so the strip reads as a bar instead of floating text.
    private var topScrim: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(scheme == .dark ? 0.30 * style.translucency.panelOpacity : 0.05), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 220 + style.screen.safeArea.top)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }

    private func thumbnailWidth(in totalWidth: CGFloat) -> CGFloat {
        let count = max(1, spaces.count)
        let usable = max(320, totalWidth - style.inset * 2)
        let ideal = (usable - CGFloat(count - 1) * style.gap) / CGFloat(count)
        let scale = style.cardScale
        return min(260 * scale, max(150 * scale, ideal)).rounded()
    }

    private func stripHeight(thumbWidth: CGFloat) -> CGFloat {
        thumbWidth / aspect + style.type.size(13) + 5 + 9 + 40 + style.screen.safeArea.top
    }

    private func strip(thumbWidth: CGFloat, width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: style.gap) {
                    if spaces.isEmpty {
                        emptyStrip
                    } else {
                        ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                            SpaceThumbnail(
                                space: space,
                                width: thumbWidth,
                                aspect: aspect,
                                isSelected: index == selectedIndex,
                                isCurrent: space.id == currentID,
                                isHovered: hovered == space.id,
                                windows: Array(windows(space).prefix(8)),
                                canvas: canvas(space),
                                name: name(space),
                                color: color(space),
                                symbol: symbol(space)
                            )
                            .equatable()
                            .id(space.id)
                            // Mission Control's rule: one click on a thumbnail takes you there.
                            .onTapGesture {
                                onSelect(index)
                                onCommit()
                            }
                            .onHover { inside in
                                if inside {
                                    hovered = space.id
                                } else if hovered == space.id {
                                    hovered = nil
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, style.inset)
                // Below the notch / menu bar on laptops.
                .padding(.top, 20 + style.screen.safeArea.top)
                .padding(.bottom, 20)
                // A horizontal scroll view proposes no width, so `maxWidth: .infinity` left a short
                // strip pinned to the left; at least the panel's width centres it.
                .frame(minWidth: width, alignment: .center)
            }
            .onChange(of: selection) { _, newValue in
                guard spaces.indices.contains(newValue) else { return }
                withAnimation(style.motion.ease(0.18)) {
                    proxy.scrollTo(spaces[newValue].id, anchor: .center)
                }
            }
            .onAppear {
                guard spaces.indices.contains(previewIndex) else { return }
                let id = spaces[previewIndex].id
                DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: stripHeight(thumbWidth: thumbWidth))
    }

    private var emptyStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 12, weight: .semibold))
            Text("No Spaces to show")
                .font(style.type.title)
        }
        .foregroundStyle(style.secondaryText)
        .frame(maxWidth: .infinity)
        .frame(height: 160)
    }

    // MARK: - Big preview

    @ViewBuilder
    private var preview: some View {
        if let space = selectedSpace {
            let list = windows(space)
            let reference = OverviewWindowMosaic.reference(canvas: canvas(space), windows: list)

            GeometryReader { geo in
                let available = CGSize(width: max(120, geo.size.width - style.inset * 2),
                                       height: max(120, geo.size.height - 28))
                let size = fittedSize(reference: reference, available: available)

                ZStack {
                    desktopCard(space: space, windows: list, reference: reference, size: size)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.primary.opacity(0.35))
                Text("No Spaces")
                    .font(style.type.display)
                    .foregroundStyle(style.primaryText)
                Text("Create a Space in Mission Control to see it here.")
                    .font(style.type.body)
                    .foregroundStyle(style.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func fittedSize(reference: CGRect?, available: CGSize) -> CGSize {
        let aspect = reference.map { $0.width / max(1, $0.height) } ?? Design.cardAspect
        var width = available.width
        var height = width / aspect
        if height > available.height {
            height = available.height
            width = height * aspect
        }
        return CGSize(width: max(160, width), height: max(100, height))
    }

    private func desktopCard(space: SpaceRef, windows list: [WindowInfo],
                             reference: CGRect?, size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
        let tint = color(space)
        let isEmpty = list.isEmpty || reference == nil
        let shadow = style.shadow(2)

        return ZStack(alignment: .topLeading) {
            DesktopWallpaper(tint: tint)
                .onTapGesture(count: 2) { onCommit() }

            if isEmpty {
                emptyDesktop(space: space, tint: tint)
                    .allowsHitTesting(false)
            } else if let reference {
                OverviewWindowMosaic(windows: list, reference: reference, inset: 0,
                                     cornerRadius: 8, minimumSize: CGSize(width: 44, height: 30),
                                     maxIconSize: 34)
            }

            previewBadge(space: space, windows: list, tint: tint)
                .padding(18)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? max(0.12, style.shape.borderOpacity) : 0.50),
                               lineWidth: max(0.8, style.borderWidth))
        )
        .shadow(color: shadow.color, radius: shadow.radius * 1.45, y: shadow.y * 1.6)
        .shadow(color: tint.opacity((scheme == .dark ? 0.26 : 0.18) * min(1, style.shape.shadowStrength)), radius: 38)
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText(for: space, windows: list))
        .accessibilityAddTraits(.isButton)
        .animation(style.motion.ease(0.22), value: space.id)
    }

    private func emptyDesktop(space: SpaceRef, tint: Color) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.05))
                    .frame(width: 88, height: 88)
                Circle()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    .frame(width: 88, height: 88)
                Image(systemName: symbol(space))
                    .font(.system(size: style.scaled(34), weight: .light))
                    .foregroundStyle(tint)
            }

            Text(name(space))
                .font(style.type.display)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 520)

            Text("An empty Space, ready for work.")
                .font(style.type.body)
                .foregroundStyle(style.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewBadge(space: SpaceRef, windows list: [WindowInfo], tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(space))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)

            Text(name(space))
                .font(style.type.title)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 360, alignment: .leading)

            Circle()
                .fill(Color.white.opacity(0.35))
                .frame(width: 3, height: 3)

            Text(list.isEmpty ? String(localized: "Empty") : String(localized: "\(list.count) windows"))
                .font(style.type.label)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)

            if space.isFullscreen {
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: 12)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.80))
                Text("Fullscreen")
                    .font(style.type.font(9.5, .semibold))
                    .foregroundStyle(.white.opacity(0.80))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: style.type.size(15) + 15)
        .background(Capsule().fill(Color.black.opacity(0.36)))
        .glassCapsule(tint: tint.opacity(0.22), interactive: false)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                if !CGPreflightScreenCaptureAccess() {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Previews hidden")
                            .font(style.type.caption)
                    }
                    .foregroundStyle(style.secondaryText)
                }

                Text(summary)
                    .font(style.type.caption)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)

                if !SpacesModel.shared.filter.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 9, weight: .semibold))
                        Text(verbatim: "“\(SpacesModel.shared.filter)”")
                            .font(style.type.label)
                    }
                    .foregroundStyle(style.primaryText.opacity(0.8))
                    .padding(.horizontal, 8)
                    .frame(height: style.type.size(11) + 9)
                    .background(Capsule().fill(style.controlFill))
                }

                Spacer(minLength: 16)

                hint(keys: "1…0", text: "jump")
                hint(keys: "←→", text: "select")
                hint(keys: "↵", text: "open")
                hint(keys: "drag", text: "move window")
                hint(keys: "esc", text: SpacesModel.shared.filter.isEmpty ? "close" : "clear")
            }
            .legible(style)
            .padding(.horizontal, style.inset)
            .frame(height: max(44, style.type.size(10) + 30))
            .labelPlate(style, in: Rectangle())
        }
        .overlay(alignment: .top) {
            OverviewFeedbackChip().offset(y: -46)
        }
    }

    private func hint(keys: String, text: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: keys)
            Text(loc(text))
                .font(style.type.caption)
                .foregroundStyle(style.secondaryText)
        }
    }

    private var summary: String {
        let spaceText = String(localized: "\(spaces.count) Spaces")
        let windowCount = spaces.reduce(0) { $0 + windows($1).count }
        let windowText = String(localized: "\(windowCount) windows")
        let displayCount = Set(spaces.map(\.displayUUID)).count
        let displayText = String(localized: "\(displayCount) displays")
        return "\(spaceText) · \(windowText) · \(displayText)"
    }

    private func accessibilityText(for space: SpaceRef, windows list: [WindowInfo]) -> String {
        var parts = [name(space), String(localized: "Desktop \(space.number)")]
        parts.append(list.isEmpty ? String(localized: "empty Space") : String(localized: "\(list.count) windows"))
        if space.id == currentID { parts.append(String(localized: "current Space")) }
        if space.isFullscreen { parts.append(String(localized: "fullscreen")) }
        parts.append(Design.cleanDisplayName(space.displayName))
        return parts.joined(separator: ", ")
    }
}

// MARK: - Strip item

/// One miniature in the top strip: a 16:10 live thumbnail, a 2 px ring when selected, the Space
/// number, a fullscreen badge and the name underneath (the current Space marked with a dot).
private struct SpaceThumbnail: View, Equatable {
    let space: SpaceRef
    let width: CGFloat
    var aspect: CGFloat = Design.cardAspect
    let isSelected: Bool
    let isCurrent: Bool
    let isHovered: Bool
    let windows: [WindowInfo]
    let canvas: CGRect?
    let name: String
    let color: Color
    let symbol: String

    @Environment(\.colorScheme) private var scheme
    @SurfaceTokens(.overview) private var style
    @State private var dropTargeted = false

    static func == (lhs: SpaceThumbnail, rhs: SpaceThumbnail) -> Bool {
        lhs.space == rhs.space && lhs.width == rhs.width && lhs.aspect == rhs.aspect
            && lhs.isSelected == rhs.isSelected && lhs.isCurrent == rhs.isCurrent
            && lhs.isHovered == rhs.isHovered && lhs.windows == rhs.windows && lhs.canvas == rhs.canvas
            && lhs.name == rhs.name && lhs.color == rhs.color && lhs.symbol == rhs.symbol
    }

    private var height: CGFloat { width / aspect }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
    }

    private var reference: CGRect? {
        OverviewWindowMosaic.reference(canvas: canvas, windows: windows)
    }

    private var ringColor: Color {
        if isHovered { return color.opacity(0.62) }
        if isCurrent { return color.opacity(0.46) }
        return style.foreground.opacity(max(0.12, style.shape.borderOpacity))
    }

    private var ringWidth: CGFloat {
        if isSelected { return 2 }
        if isHovered { return 1.5 }
        return max(style.borderWidth, style.shape.borderOpacity > 0 ? 1 : 0)
    }

    var body: some View {
        let _ = OverviewRenderTrace.hit("strip\(space.number)")
        VStack(spacing: 9) {
            thumbnail
            nameRow
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .modifier(OverviewSpaceDrop(space: space, isTargeted: $dropTargeted))
        .animation(style.motion.ease(0.15), value: dropTargeted)
        .animation(style.motion.ease(0.18), value: isHovered)
        .animation(style.motion.spring(response: 0.26) ?? style.motion.ease(0.12), value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var thumbnail: some View {
        ZStack {
            DesktopWallpaper(tint: color)

            if windows.isEmpty || reference == nil {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(color.opacity(0.90))
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
            } else if let reference {
                OverviewWindowMosaic(windows: windows, reference: reference, inset: 6,
                                     cornerRadius: 4, minimumSize: CGSize(width: 18, height: 12),
                                     maxIconSize: 16, interactive: false)
            }
            if dropTargeted {
                shape.fill(style.accent.opacity(0.25))
                shape.strokeBorder(style.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(gloss)
        .overlay(alignment: .topLeading) {
            if space.isFullscreen {
                fullscreenBadge.padding(8)
            }
        }
        .overlay(alignment: .topTrailing) {
            if style.labels.spaceNumbers {
                SpaceNumberBadge(style: style, number: space.number).padding(8)
            }
        }
        .overlay(shape.strokeBorder(ringColor, lineWidth: ringWidth))
        .overlay(
            RoundedRectangle(cornerRadius: style.controlRadius + 4, style: .continuous)
                .strokeBorder(style.accent, lineWidth: 3)
                .padding(-5)
                .opacity(isSelected ? 1 : 0)
        )
        .overlay(
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.06 : 0.34), lineWidth: 0.5)
                .padding(0.5)
                .opacity(isSelected ? 0 : 1)
        )
        .shadow(color: style.shadow(isSelected || isHovered ? 2 : 1).color,
                radius: style.shadow(isSelected ? 2 : 1).radius,
                y: style.shadow(isSelected ? 2 : 1).y)
        .shadow(color: isSelected ? color.opacity(0.40 * min(1, style.shape.shadowStrength)) : .clear, radius: 14)
        .scaleEffect(isSelected ? style.motion.scale(1.03) : (isHovered ? style.motion.scale(1.018) : 1))
    }

    /// A single soft highlight at the top edge: enough to read as glass, not a fake screenshot.
    private var gloss: some View {
        RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
            .fill(
                LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.11 : 0.22), .clear],
                               startPoint: .top, endPoint: .center)
            )
            .allowsHitTesting(false)
    }

    private var fullscreenBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 8, weight: .semibold))
            Text("Fullscreen")
                .font(style.type.font(9, .semibold))
        }
        .foregroundStyle(.white.opacity(0.90))
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Capsule().fill(Color.black.opacity(0.38)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    private var nameRow: some View {
        HStack(spacing: 6) {
            if isCurrent && style.labels.currentBadge {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
            }

            Text(name)
                .font(isSelected || isCurrent ? style.type.emphasis : style.type.body)
                .foregroundStyle(
                    isSelected || isCurrent
                        ? style.primaryText
                        : (isHovered ? style.primaryText.opacity(0.85) : style.secondaryText)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
        }
        .legible(style)
        .padding(.horizontal, 6)
        .frame(height: style.type.size(13) + 5)
        .labelPlate(style, in: Capsule())
        .frame(maxWidth: .infinity)
    }

    private var accessibilityText: String {
        var parts = [name, String(localized: "Desktop \(space.number)")]
        parts.append(windows.isEmpty ? String(localized: "empty Space") : String(localized: "\(windows.count) windows"))
        if isCurrent { parts.append(String(localized: "current Space")) }
        if isSelected { parts.append(String(localized: "selected")) }
        if space.isFullscreen { parts.append(String(localized: "fullscreen")) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Desktop rendering

/// The wallpaper we can honestly draw: the Space's own colour as a soft, scheme-aware gradient.
/// No fake menu bar, no fake dock — only the windows are real.
private struct DesktopWallpaper: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [tint.opacity(0.34), tint.opacity(0.12), Color.black.opacity(0.62)]
                    : [tint.opacity(0.26), tint.opacity(0.10), Color.white.opacity(0.66)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )

            RadialGradient(colors: [tint.opacity(scheme == .dark ? 0.26 : 0.18), .clear],
                           center: .topTrailing, startRadius: 10, endRadius: 900)

            RadialGradient(colors: [Color(red: 0.30, green: 0.52, blue: 1.0)
                                        .opacity(scheme == .dark ? 0.12 : 0.08), .clear],
                           center: .bottomLeading, startRadius: 10, endRadius: 700)

            RadialGradient(colors: [.clear, Color.black.opacity(scheme == .dark ? 0.28 : 0.06)],
                           center: .center, startRadius: 80, endRadius: 900)
        }
        .allowsHitTesting(false)
    }
}
