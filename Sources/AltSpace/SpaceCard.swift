// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// One Space in the overview grid: a miniature of its desktop with the real windows where they
/// are, and a label row underneath (so text never sits on top of a preview).
///
/// The card is `Equatable` on what it draws: the grid re-evaluates when the selection or the hover
/// moves, and only the cards whose own inputs changed run their body. Thumbnails update per tile.
struct SpaceCard: View, Equatable {
    let space: SpaceRef
    let isCurrent: Bool
    let isSelected: Bool
    let windows: [WindowInfo]
    let name: String
    let color: Color
    let symbol: String
    /// The display's rectangle in Quartz coordinates. Windows are normalised against it, so a
    /// card reads as the real desktop even when only one small window is open.
    var canvas: CGRect? = nil
    /// Width / height of the preview; the display's own aspect so the desktop fills the card.
    var aspect: CGFloat = Design.cardAspect
    var isRenaming: Bool = false
    @Binding var renaming: String?

    /// Smallest height of the label row.
    static let labelHeight: CGFloat = 34
    /// The label row height for the theme's text size; the grid sizes cells with it, so large text
    /// gets a taller row instead of being clipped.
    static func labelHeight(for style: SurfaceStyle) -> CGFloat { max(labelHeight, style.type.size(13) + 21) }

    @SurfaceTokens(.overview) private var style
    @State private var hovering = false
    @State private var dropTargeted = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    static func == (lhs: SpaceCard, rhs: SpaceCard) -> Bool {
        lhs.space == rhs.space && lhs.isCurrent == rhs.isCurrent && lhs.isSelected == rhs.isSelected
            && lhs.windows == rhs.windows && lhs.name == rhs.name && lhs.color == rhs.color
            && lhs.symbol == rhs.symbol && lhs.canvas == rhs.canvas && lhs.aspect == rhs.aspect
            && lhs.isRenaming == rhs.isRenaming
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
    }

    var body: some View {
        let _ = OverviewRenderTrace.hit("card\(space.number)")
        VStack(spacing: 0) {
            preview
                .aspectRatio(aspect, contentMode: .fit)
            label
                .frame(height: Self.labelHeight(for: style))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(OverviewSpaceDrop(space: space, isTargeted: $dropTargeted, hint: dropHint))
        .animation(style.motion.ease(0.15), value: hovering)
        .animation(style.motion.ease(0.18), value: isSelected)
        .animation(style.motion.ease(0.15), value: dropTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// A drop on the preview is a point on the real desktop (the preview maps the whole display);
    /// a drop on the label row under it says nothing about where.
    private func dropHint(_ location: CGPoint, _ size: CGSize) -> CGPoint? {
        let previewHeight = size.height - Self.labelHeight(for: style)
        guard previewHeight > 1, location.y <= previewHeight else { return nil }
        let previewWidth = min(size.width, previewHeight * aspect)
        let left = (size.width - previewWidth) / 2
        guard previewWidth > 1 else { return nil }
        return CGPoint(x: min(max((location.x - left) / previewWidth, 0), 1),
                       y: min(max(location.y / previewHeight, 0), 1))
    }

    // MARK: - Preview

    private var preview: some View {
        let lifted = hovering || isSelected
        let shadow = style.shadow(lifted ? 2 : 1)
        return ZStack {
            OverviewDesktopBackground(tint: color)
            if windows.isEmpty {
                emptyState
            } else if let reference = OverviewWindowMosaic.reference(canvas: canvas, windows: windows) {
                OverviewWindowMosaic(windows: windows, reference: reference, inset: 0,
                                     cornerRadius: 5, minimumSize: CGSize(width: 26, height: 18),
                                     maxIconSize: 26)
            }
            if dropTargeted { dropOverlay }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(
            style.foreground.opacity(hovering ? max(0.22, style.shape.borderOpacity) : style.shape.borderOpacity),
            lineWidth: hovering ? max(1, style.borderWidth) : style.borderWidth))
        .overlay(alignment: .topLeading) {
            // The selection ring already says "you are here"; showing both competed for the eye.
            if isCurrent && !isSelected && style.labels.currentBadge {
                CurrentBadge(style: style).padding(9)
            }
        }
        .overlay(alignment: .topTrailing) {
            if style.labels.spaceNumbers { SpaceNumberBadge(style: style, number: space.number).padding(8) }
        }
        // Selection is a focus ring drawn outside the card, unmistakable from the "Current" badge.
        .overlay(
            RoundedRectangle(cornerRadius: style.cardRadius + 5, style: .continuous)
                .strokeBorder(style.accent, lineWidth: 3)
                .padding(-6)
                .opacity(isSelected ? 1 : 0)
        )
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
        .scaleEffect(hovering && !isSelected ? style.motion.scale(1.01) : 1)
        .onTapGesture { SpacesModel.shared.switchTo(space) }
        .contextMenu {
            Button("Switch to this Space") { SpacesModel.shared.switchTo(space) }
            // The window that was in front when the overview opened (the overview itself is in front now).
            if let front = Panels.shared.previousFrontWindow {
                Button("Send \(front.app) Window Here") { OverviewWindowActions.moveFrontWindow(to: space) }
                    .disabled(space.isFullscreen)
            }
            Divider()
            Button("Rename…") { startRename() }
        }
    }

    private var dropOverlay: some View {
        ZStack {
            shape.fill(style.accent.opacity(0.22))
            shape.strokeBorder(style.accent, style: StrokeStyle(lineWidth: 2.5, dash: [7, 5]))
            Label("Move here", systemImage: "arrow.down.to.line")
                .font(style.type.title)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(Color.black.opacity(0.55)))
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: style.scaled(22), weight: .light))
                .foregroundStyle(color.opacity(0.9))
            Text("Empty")
                .font(style.type.label)
                .foregroundStyle(.white.opacity(0.55))
        }
        .allowsHitTesting(false)
    }

    // MARK: - Label

    private var label: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(style.type.font(11, .semibold))
                .foregroundStyle(color)

            if isRenaming {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(style.type.emphasis)
                    .foregroundStyle(style.primaryText)
                    .frame(maxWidth: 220)
                    .focused($nameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
                    .onAppear { draft = name; nameFocused = true }
            } else {
                Text(name)
                    .font(isSelected || isCurrent ? style.type.emphasis : style.type.body)
                    .foregroundStyle(isSelected || isCurrent ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                    .onTapGesture(count: 2) { startRename() }
            }

            Text(windows.isEmpty ? "" : String(localized: "\(windows.count) windows"))
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
                .lineLimit(1)
                .layoutPriority(-1)
            Spacer(minLength: 0)
        }
        .legible(style)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .labelPlate(style, in: RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous))
        .padding(.top, 5)
    }

    private var accessibilityText: String {
        var parts = [name, String(localized: "Desktop \(space.number)")]
        parts.append(windows.isEmpty ? String(localized: "empty Space") : String(localized: "\(windows.count) windows"))
        if isCurrent { parts.append(String(localized: "current Space")) }
        parts.append(Design.cleanDisplayName(space.displayName))
        return parts.joined(separator: ", ")
    }

    private func startRename() {
        draft = name
        renaming = space.key
    }

    private func commitRename() {
        Store.shared.rename(space, to: draft)
        renaming = nil
    }
}

/// The wallpaper we can honestly draw: the Space's own colour as a soft gradient.
/// No fake menu bar, no fake dock — only the windows are real.
struct OverviewDesktopBackground: View {
    let tint: Color

    var body: some View {
        ZStack {
            LinearGradient(colors: [tint.opacity(0.34), tint.opacity(0.12), Color.black.opacity(0.62)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [tint.opacity(0.24), .clear],
                           center: .topTrailing, startRadius: 10, endRadius: 700)
            Color.black.opacity(0.12)
        }
        .allowsHitTesting(false)
    }
}
