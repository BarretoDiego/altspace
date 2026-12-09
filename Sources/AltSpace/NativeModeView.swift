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
    @State private var hovered: CGSSpaceID?
    @State private var appeared = false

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

    private var selectedIndex: Int {
        guard !spaces.isEmpty else { return 0 }
        return min(max(0, selection), spaces.count - 1)
    }

    private var selectedSpace: SpaceRef? {
        spaces.indices.contains(selectedIndex) ? spaces[selectedIndex] : nil
    }

    private var accentColor: Color {
        selectedSpace.map(color) ?? .accentColor
    }

    var body: some View {
        GeometryReader { geo in
            let thumbWidth = thumbnailWidth(in: geo.size.width)
            ZStack {
                PanelSurface(accent: accentColor)
                topScrim
                VStack(spacing: 0) {
                    strip(thumbWidth: thumbWidth)
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.992)
        .animation(.easeOut(duration: 0.22), value: appeared)
        .onAppear { withAnimation(.easeOut(duration: 0.22)) { appeared = true } }
    }

    // MARK: - Strip

    /// A darker band behind the thumbnails, so the strip reads as a bar instead of floating text.
    private var topScrim: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(scheme == .dark ? 0.30 : 0.05), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 220)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }

    private func thumbnailWidth(in totalWidth: CGFloat) -> CGFloat {
        let count = max(1, spaces.count)
        let usable = max(320, totalWidth - Design.inset * 2)
        let ideal = (usable - CGFloat(count - 1) * Design.gap) / CGFloat(count)
        return min(220, max(150, ideal))
    }

    private func stripHeight(thumbWidth: CGFloat) -> CGFloat {
        thumbWidth / Design.cardAspect + 18 + 9 + 40
    }

    private func strip(thumbWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Design.gap) {
                    if spaces.isEmpty {
                        emptyStrip
                    } else {
                        ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                            SpaceThumbnail(
                                space: space,
                                width: thumbWidth,
                                isSelected: index == selectedIndex,
                                isCurrent: space.id == currentID,
                                isHovered: hovered == space.id,
                                windows: Array(windows(space).prefix(8)),
                                canvas: canvas(space),
                                name: name(space),
                                color: color(space),
                                symbol: symbol(space)
                            )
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
                .padding(.horizontal, Design.inset)
                .padding(.top, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: selection) { _, newValue in
                guard spaces.indices.contains(newValue) else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(spaces[newValue].id, anchor: .center)
                }
            }
            .onAppear {
                guard spaces.indices.contains(selection) else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(spaces[selection].id, anchor: .center)
                }
            }
        }
        .frame(height: stripHeight(thumbWidth: thumbWidth))
    }

    private var emptyStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 12, weight: .semibold))
            Text("No Spaces to show")
                .font(Design.Typeface.title)
        }
        .foregroundStyle(.primary.opacity(0.55))
        .frame(maxWidth: .infinity)
        .frame(height: 160)
    }

    // MARK: - Big preview

    @ViewBuilder
    private var preview: some View {
        if let space = selectedSpace {
            let list = windows(space)
            let reference = PreviewGeometry.reference(canvas: canvas(space), windows: list)

            GeometryReader { geo in
                let available = CGSize(width: max(120, geo.size.width - Design.inset * 2),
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
                    .font(Design.Typeface.display)
                    .foregroundStyle(.primary)
                Text("Create a Space in Mission Control to see it here.")
                    .font(Design.Typeface.body)
                    .foregroundStyle(.primary.opacity(0.55))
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
        let shape = RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
        let tint = color(space)
        let isEmpty = list.isEmpty || reference == nil

        return ZStack(alignment: .topLeading) {
            DesktopWallpaper(tint: tint)

            if isEmpty {
                emptyDesktop(space: space, tint: tint)
            } else if let reference {
                WindowMosaic(windows: list, reference: reference, inset: 0,
                             cornerRadius: 8, minimumSize: CGSize(width: 44, height: 30),
                             maxIconSize: 34)
            }

            previewBadge(space: space, windows: list, tint: tint)
                .padding(18)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.12 : 0.50), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.48 : 0.20), radius: 26, y: 13)
        .shadow(color: tint.opacity(scheme == .dark ? 0.26 : 0.18), radius: 38)
        .contentShape(shape)
        .onTapGesture(count: 2) { onCommit() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: space, windows: list))
        .accessibilityAddTraits(.isButton)
        .animation(.easeOut(duration: 0.22), value: space.id)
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
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(tint)
            }

            Text(name(space))
                .font(Design.Typeface.display)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 520)

            Text("An empty Space, ready for work.")
                .font(Design.Typeface.body)
                .foregroundStyle(.primary.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewBadge(space: SpaceRef, windows list: [WindowInfo], tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(space))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)

            Text(name(space))
                .font(Design.Typeface.title)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 360, alignment: .leading)

            Circle()
                .fill(Color.white.opacity(0.35))
                .frame(width: 3, height: 3)

            Text(list.isEmpty ? "Empty" : (list.count == 1 ? "1 window" : "\(list.count) windows"))
                .font(Design.Typeface.label)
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
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.80))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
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
                            .font(Design.Typeface.caption)
                    }
                    .foregroundStyle(.primary.opacity(0.55))
                }

                Text(summary)
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.55))
                    .lineLimit(1)

                Spacer(minLength: 16)

                hint(keys: "↵", text: "open")
                hint(keys: "esc", text: "close")
            }
            .padding(.horizontal, Design.inset)
            .frame(height: 44)
        }
    }

    private func hint(keys: String, text: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: keys)
            Text(text)
                .font(Design.Typeface.caption)
                .foregroundStyle(.primary.opacity(0.52))
        }
    }

    private var summary: String {
        let spaceText = spaces.count == 1 ? "1 Space" : "\(spaces.count) Spaces"
        let windowCount = spaces.reduce(0) { $0 + windows($1).count }
        let windowText = windowCount == 1 ? "1 window" : "\(windowCount) windows"
        let displayCount = Set(spaces.map(\.displayUUID)).count
        let displayText = displayCount == 1 ? "1 display" : "\(displayCount) displays"
        return "\(spaceText) · \(windowText) · \(displayText)"
    }

    private func accessibilityText(for space: SpaceRef, windows list: [WindowInfo]) -> String {
        var parts = [name(space), "Desktop \(space.number)"]
        parts.append(list.isEmpty ? "empty Space" : "\(list.count) windows")
        if space.id == currentID { parts.append("current Space") }
        if space.isFullscreen { parts.append("fullscreen") }
        parts.append(Design.cleanDisplayName(space.displayName))
        return parts.joined(separator: ", ")
    }
}

// MARK: - Strip item

/// One miniature in the top strip: a 16:10 live thumbnail, a 2 px ring when selected, the Space
/// number, a fullscreen badge and the name underneath (the current Space marked with a dot).
private struct SpaceThumbnail: View {
    let space: SpaceRef
    let width: CGFloat
    let isSelected: Bool
    let isCurrent: Bool
    let isHovered: Bool
    let windows: [WindowInfo]
    let canvas: CGRect?
    let name: String
    let color: Color
    let symbol: String

    @Environment(\.colorScheme) private var scheme

    private var height: CGFloat { width / Design.cardAspect }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous)
    }

    private var reference: CGRect? {
        PreviewGeometry.reference(canvas: canvas, windows: windows)
    }

    private var ringColor: Color {
        if isSelected { return color }
        if isHovered { return color.opacity(0.62) }
        if isCurrent { return color.opacity(0.46) }
        return Color.primary.opacity(0.12)
    }

    private var ringWidth: CGFloat {
        if isSelected { return 2 }
        if isHovered { return 1.5 }
        return 1
    }

    var body: some View {
        VStack(spacing: 9) {
            thumbnail
            nameRow
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.18), value: isHovered)
        .animation(.easeOut(duration: 0.22), value: isSelected)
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
                WindowMosaic(windows: windows, reference: reference, inset: 10,
                             cornerRadius: 5, minimumSize: CGSize(width: 24, height: 15),
                             maxIconSize: 16)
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
            Text("\(space.number)")
                .font(Design.Typeface.number)
                .foregroundStyle(.white.opacity(0.90))
                .frame(minWidth: 20, minHeight: 18)
                .background(Capsule().fill(Color.black.opacity(0.34)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .padding(8)
        }
        .overlay(shape.strokeBorder(ringColor, lineWidth: ringWidth))
        .overlay(
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.06 : 0.34), lineWidth: 0.5)
                .padding(0.5)
                .opacity(isSelected ? 0 : 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? (isSelected || isHovered ? 0.40 : 0.24) : 0.16),
                radius: isSelected ? 16 : 9,
                y: isSelected ? 8 : 4)
        .shadow(color: isSelected ? color.opacity(0.40) : .clear, radius: 14)
        .scaleEffect(isSelected ? 1.03 : (isHovered ? 1.018 : 1))
    }

    /// A single soft highlight at the top edge: enough to read as glass, not a fake screenshot.
    private var gloss: some View {
        RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous)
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
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.90))
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Capsule().fill(Color.black.opacity(0.38)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    private var nameRow: some View {
        HStack(spacing: 6) {
            if isCurrent {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
            }

            Text(name)
                .font(isSelected || isCurrent ? Design.Typeface.emphasis : Design.Typeface.body)
                .foregroundStyle(
                    isSelected || isCurrent
                        ? Color.primary
                        : Color.primary.opacity(isHovered ? 0.82 : 0.58)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.92)
        }
        .frame(height: 18)
        .frame(maxWidth: .infinity)
    }

    private var accessibilityText: String {
        var parts = [name, "Desktop \(space.number)"]
        parts.append(windows.isEmpty ? "empty Space" : "\(windows.count) windows")
        if isCurrent { parts.append("current Space") }
        if isSelected { parts.append("selected") }
        if space.isFullscreen { parts.append("fullscreen") }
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

/// Draws windows where they really are on the display. Front-most first in the data, so the
/// drawing order is reversed: the back window is painted first and the front window lands on top.
private struct WindowMosaic: View {
    let windows: [WindowInfo]
    let reference: CGRect
    let inset: CGFloat
    let cornerRadius: CGFloat
    let minimumSize: CGSize
    let maxIconSize: CGFloat

    @ObservedObject private var thumbs = Thumbnails.shared

    var body: some View {
        GeometryReader { geo in
            let area = CGRect(x: inset, y: inset,
                              width: max(1, geo.size.width - inset * 2),
                              height: max(1, geo.size.height - inset * 2))
            let scale = min(area.width / reference.width, area.height / reference.height)
            let drawnWidth = reference.width * scale
            let drawnHeight = reference.height * scale
            let originX = area.midX - drawnWidth / 2
            let originY = area.midY - drawnHeight / 2

            ZStack(alignment: .topLeading) {
                ForEach(Array(windows.reversed())) { window in
                    WindowTile(window: window,
                               image: thumbs.image(for: window.id),
                               cornerRadius: cornerRadius,
                               maxIconSize: maxIconSize)
                        .frame(width: max(minimumSize.width, window.frame.width * scale),
                               height: max(minimumSize.height, window.frame.height * scale))
                        .offset(x: originX + (window.frame.minX - reference.minX) * scale,
                                y: originY + (window.frame.minY - reference.minY) * scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }
}

private struct WindowTile: View {
    let window: WindowInfo
    let image: CGImage?
    let cornerRadius: CGFloat
    let maxIconSize: CGFloat

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let iconSide = min(maxIconSize, min(geo.size.width, geo.size.height) * 0.62)

            ZStack {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    shape.fill(Color.black.opacity(scheme == .dark ? 0.38 : 0.30))

                    if let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: iconSide, height: iconSide)
                            .opacity(0.92)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: max(8, iconSide * 0.8), weight: .light))
                            .foregroundStyle(.white.opacity(0.38))
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.36), radius: max(2, cornerRadius * 0.8), y: 2)
        }
    }
}

private enum PreviewGeometry {
    /// Prefer the display's own rectangle; the union of windows is the fallback when the caller
    /// has no canvas. Either way windows keep their real proportions instead of being stretched.
    static func reference(canvas: CGRect?, windows: [WindowInfo]) -> CGRect? {
        if let canvas, canvas.width > 2, canvas.height > 2 { return canvas }
        let union = windows.reduce(CGRect.null) { $0.union($1.frame) }
        guard !union.isNull, union.width > 2, union.height > 2 else { return nil }
        return union
    }
}
