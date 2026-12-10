import SwiftUI
import AppKit

private let exposeSpace = "expose"

/// One display's Exposé. Everything is absolutely positioned from the controller's layout, so
/// tiles can spring between their real window frames and their slots.
struct ExposeDisplayView: View {
    let uuid: String
    let state: ExposeState
    let drag: ExposeDragState
    let controller: ExposeController
    /// The host scopes this root to `.expose` and its screen (`ExposeController.open`).
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let phase = state.phase
        let shown = phase == .shown
        let reduceMotion = style.motion.reduceMotion
        ZStack(alignment: .topLeading) {
            ExposeScrim(style: style)
                .opacity(phase == .shown ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture { controller.backgroundClicked() }

            if let display = state.displays[uuid] {
                ExposeTopBar(display: display, mode: state.mode, appPID: state.appPID,
                             appName: state.appName, query: state.query,
                             windowCount: display.tiles.count + display.shelf.count)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -10)

                ForEach(display.chips) { chip in
                    ExposeChipView(chip: chip, isDropTarget: state.dropTarget == chip.id,
                                   isDragging: drag.id != nil) {
                        controller.switchToSpace(chip.space)
                    }
                    .frame(width: chip.rect.width, height: chip.rect.height)
                    .position(x: chip.rect.midX, y: chip.rect.midY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -12)
                }

                ForEach(display.headers) { header in
                    ExposeSectionHeader(header: header)
                        .frame(width: header.rect.width, height: header.rect.height, alignment: .leading)
                        .position(x: header.rect.midX, y: header.rect.midY)
                        .opacity(shown ? 1 : 0)
                }

                if let shelf = display.shelfRect {
                    ExposeShelfBackground(minimized: display.shelf.contains { $0.window.shelf == .minimized },
                                          hidden: display.shelf.contains { $0.window.shelf == .hidden })
                        .frame(width: shelf.width, height: shelf.height)
                        .position(x: shelf.midX, y: shelf.midY)
                        .opacity(shown ? 1 : 0)
                }

                ForEach(display.tiles + display.shelf) { tile in
                    let geometry = geometry(for: tile, phase: phase)
                    ExposeTileView(tile: tile, rect: geometry.rect, opacity: geometry.opacity,
                                   scale: geometry.scale, isSelected: state.selectedID == tile.id,
                                   chrome: shown && state.leaving[tile.id] == nil,
                                   isMoving: state.moving.contains(tile.id),
                                   atOrigin: phase != .shown && tile.origin != nil && geometry.rect == tile.origin,
                                   thumb: ExposeThumbnails.shared.box(for: tile.id),
                                   drag: drag, uuid: uuid, controller: controller)
                        .equatable()
                        .zIndex(drag.id == tile.id ? 3000 : geometry.z)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                }

                if let empty = display.empty {
                    ExposeEmptyView(empty: empty, isApp: { if case .application = state.mode { return true } else { return false } }())
                        .position(x: display.size.width / 2, y: display.size.height / 2)
                        .opacity(shown ? 1 : 0)
                        .scaleEffect(shown ? 1 : style.motion.scale(0.96))
                }

                if let error = state.errors[uuid] {
                    ExposeErrorView(message: error)
                        .position(x: display.size.width / 2, y: 90 + style.screen.safeArea.top)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .zIndex(4000)
                }

                if let preview = state.preview, preview.displayUUID == uuid,
                   let tile = (display.tiles + display.shelf).first(where: { $0.id == preview.id }) {
                    ExposePreviewView(preview: preview, window: tile.window, size: display.size) {
                        controller.togglePreview()
                    }
                    .transition(.opacity)
                    .zIndex(5000)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: exposeSpace)
        .ignoresSafeArea()
    }

    private func geometry(for tile: ExposeTileModel, phase: ExposeState.Phase) -> (rect: CGRect, opacity: Double, scale: CGFloat, z: Double) {
        let z = tile.isShelf ? 1 : 2 + tile.z
        if let leaving = state.leaving[tile.id] {
            return (leaving, 0.92, 1, 1000)
        }
        switch phase {
        case .entering:
            return (tile.origin ?? tile.slot, tile.origin == nil ? 0 : 1, tile.origin == nil ? 0.9 : 1, z)
        case .shown:
            return (tile.slot, 1, 1, state.selectedID == tile.id ? 900 : z)
        case .exiting:
            if let chosen = state.commitID {
                if chosen == tile.id {
                    return (tile.origin ?? tile.slot, tile.origin == nil ? 0 : 1, tile.origin == nil ? 1.08 : 1, 1000)
                }
                return (tile.slot, 0, 0.94, z)
            }
            return (tile.origin ?? tile.slot, tile.origin == nil ? 0 : 1, tile.origin == nil ? 0.92 : 1, z)
        }
    }
}

// MARK: - Background

/// The themed full-screen surface (one material layer, scrim, wash), like every other overlay.
private struct ExposeScrim: View {
    let style: SurfaceStyle

    var body: some View {
        ZStack {
            PanelSurface(style: style)
            // PanelSurface never takes clicks; this layer does (click on the background = close).
            Color.clear.contentShape(Rectangle())
        }
        .ignoresSafeArea()
    }
}

// MARK: - Top bar

private struct ExposeTopBar: View {
    let display: ExposeDisplayModel
    let mode: ExposeMode
    let appPID: pid_t?
    let appName: String
    let query: String
    let windowCount: Int
    @SurfaceTokens(.expose) private var style

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .center, spacing: 12) {
                titleBlock
                Spacer(minLength: 0)
            }
            .padding(.leading, 32)
            .frame(width: display.size.width, height: 92, alignment: .leading)

            HStack(spacing: 14) {
                Spacer(minLength: 0)
                hints
            }
            .padding(.trailing, 32)
            .frame(width: display.size.width, height: 92, alignment: .trailing)
        }
        .frame(width: display.size.width, height: 92, alignment: .top)
        .legible(style)
        // Below the camera housing on a notched display (the chips move down by the same inset).
        .padding(.top, style.screen.safeArea.top)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var titleBlock: some View {
        if case .application = mode, let appPID, let icon = NSRunningApplication(processIdentifier: appPID)?.icon {
            Image(nsImage: icon).resizable().frame(width: style.scaled(34), height: style.scaled(34))
        } else {
            Image(systemName: modeSymbol)
                .font(.system(size: style.type.size(18), weight: .semibold))
                .foregroundStyle(style.primaryText.opacity(0.85))
                .frame(width: style.scaled(34), height: style.scaled(34))
                .background(Circle().fill(style.controlFill))
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            HStack(spacing: 6) {
                if query.isEmpty {
                    Text(subtitle)
                        .font(style.type.label)
                        .foregroundStyle(style.secondaryText)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: style.type.size(10), weight: .bold))
                    Text(query)
                        .font(style.type.emphasis)
                    Text("· \(windowCount) match\(windowCount == 1 ? "" : "es")")
                        .font(style.type.label)
                        .foregroundStyle(style.secondaryText)
                }
            }
            .foregroundStyle(style.primaryText)
            .lineLimit(1)
        }
        .frame(maxWidth: max(120, display.chips.first.map { $0.rect.minX - 100 } ?? 300), alignment: .leading)
    }

    private var modeSymbol: String {
        switch mode {
        case .application: return "app.dashed"
        case .currentSpace: return "rectangle.3.group"
        case .allWindows: return "square.grid.3x3"
        }
    }

    private var title: String {
        switch mode {
        case .application: return appName
        case .currentSpace: return display.chips.first(where: \.isCurrent)?.title ?? "This Desktop"
        case .allWindows: return "All Windows"
        }
    }

    private var subtitle: String {
        let windows = "\(windowCount) window\(windowCount == 1 ? "" : "s")"
        return "\(windows) · \(display.name)"
    }

    @ViewBuilder private var hints: some View {
        if case .application = mode { hint("⇥", "Next app") }
        hint("Space", "Preview")
        hint("⌘W", "Close")
        hint("esc", "Done")
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: key)
            Text(label)
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
    }
}

// MARK: - Space chips

private struct ExposeChipView: View {
    let chip: ExposeChipModel
    let isDropTarget: Bool
    let isDragging: Bool
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        Button(action: action) {
            HStack(spacing: 7) {
                if style.labels.spaceNumbers {
                    Text("\(chip.space.localNumber)")
                        .font(style.type.number)
                        // White on the accent; the scheme's ink otherwise.
                        .foregroundStyle(chip.isCurrent ? Color.white : style.secondaryText)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(
                            RoundedRectangle(cornerRadius: style.radius(6), style: .continuous)
                                .fill(chip.isCurrent ? style.accent : style.foreground.opacity(0.12))
                        )
                }
                Text(chip.title)
                    .font(style.type.label)
                    .foregroundStyle(chip.isCurrent ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if chip.count > 0 {
                    Text("\(chip.count)")
                        .font(style.type.caption.monospacedDigit())
                        .foregroundStyle(style.tertiaryText)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: isDropTarget ? 2 : max(1, style.borderWidth)))
            .overlay {
                if isDragging && !isDropTarget && !chip.isCurrent {
                    shape.strokeBorder(style.foreground.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .scaleEffect(isDropTarget ? style.motion.scale(1.08) : 1)
        .shadow(color: isDropTarget ? style.accent.opacity(0.5) : .clear, radius: 12)
        .onHover { hovered = $0 }
        .help("Go to \(chip.title) — or drop a window here to move it")
        .accessibilityLabel("\(chip.title), \(chip.count) windows\(chip.isCurrent ? ", current" : "")")
    }

    private var fill: Color {
        if isDropTarget { return style.accent.opacity(0.55) }
        if chip.isCurrent { return style.foreground.opacity(0.18) }
        return hovered ? style.foreground.opacity(0.13) : style.controlFill
    }

    private var stroke: Color {
        if isDropTarget { return style.foreground.opacity(0.9) }
        return chip.isCurrent ? style.foreground.opacity(0.28) : style.hairline
    }
}

// MARK: - Section header

private struct ExposeSectionHeader: View {
    let header: ExposeHeaderModel
    @SurfaceTokens(.expose) private var style

    var body: some View {
        HStack(spacing: 8) {
            Text(header.title)
                .font(style.type.emphasis)
                .foregroundStyle(style.primaryText)
            if header.isCurrent && style.labels.currentBadge {
                Text("CURRENT")
                    .font(style.type.caps)
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(style.accent.opacity(0.16)))
            }
            Text("\(header.count) window\(header.count == 1 ? "" : "s")")
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
            Rectangle()
                .fill(style.hairline)
                .frame(height: 1)
        }
        .legible(style)
        .allowsHitTesting(false)
    }
}

// MARK: - Shelf

private struct ExposeShelfBackground: View {
    let minimized: Bool
    let hidden: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: "dock.arrow.down.rectangle")
                    .font(.system(size: style.type.size(14), weight: .semibold))
                    .foregroundStyle(style.secondaryText)
                Text(label)
                    .font(style.type.caps)
                    .foregroundStyle(style.secondaryText)
                    .textCase(.uppercase)
            }
            .legible(style)
            .padding(.leading, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(style.hoverFill))
        .overlay(shape.strokeBorder(style.hairline, lineWidth: max(1, style.borderWidth)))
        .allowsHitTesting(false)
    }

    private var label: String {
        switch (minimized, hidden) {
        case (true, true): return "Minimized\n& hidden"
        case (false, true): return "Hidden"
        default: return "Minimized"
        }
    }
}

// MARK: - Tile

struct ExposeTileView: View, Equatable {
    let tile: ExposeTileModel
    let rect: CGRect
    let opacity: Double
    let scale: CGFloat
    let isSelected: Bool
    let chrome: Bool
    let isMoving: Bool
    /// Sitting exactly on the real window: without a capture yet, draw nothing (the window shows through).
    let atOrigin: Bool
    let thumb: ExposeThumb
    let drag: ExposeDragState
    let uuid: String
    let controller: ExposeController

    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    static func == (a: ExposeTileView, b: ExposeTileView) -> Bool {
        a.tile == b.tile && a.rect == b.rect && a.opacity == b.opacity && a.scale == b.scale
            && a.isSelected == b.isSelected && a.chrome == b.chrome && a.isMoving == b.isMoving
            && a.atOrigin == b.atOrigin
            && a.thumb === b.thumb && a.uuid == b.uuid
    }

    var body: some View {
        let dragging = drag.id == tile.id
        let shown = dragging ? ExposeDragState.draggedRect(for: rect, at: drag.location) : rect
        let radius = style.radius(tile.isShelf ? 7 : 10)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dim = tile.isShelf && !hovered && !isSelected
        let shadow = style.shadow(chrome ? 2 : 1)

        ExposeThumbContent(thumb: thumb, pid: tile.window.pid, size: rect.size, placeholder: !atOrigin)
            .frame(width: rect.width, height: rect.height)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(ringColor, lineWidth: isSelected && chrome ? 3 : 1)
            )
            .opacity(dim ? 0.55 : 1)
            .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
            .overlay(alignment: .bottomLeading) { appBadge }
            .overlay(alignment: .topTrailing) { spaceBadge }
            .overlay(alignment: .bottom) { titlePill }
            .overlay {
                if isMoving {
                    ProgressView().controlSize(.small).tint(style.foreground)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .onTapGesture { controller.commit(tile.id) }
            .gesture(tile.isShelf ? nil : dragGesture)
            .scaleEffect(dragging ? shown.width / max(rect.width, 1) : (hovered && chrome && !tile.isShelf ? scale * style.motion.scale(1.015) : scale))
            .opacity(opacity)
            .frame(width: rect.width, height: rect.height)
            .position(x: shown.midX, y: shown.midY)
            .animation(style.motion.spring(response: 0.22), value: hovered)
            .animation(style.motion.spring(response: 0.25), value: dragging)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tile.window.app): \(tile.window.displayTitle)")
            .accessibilityAddTraits(.isButton)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(exposeSpace))
            .onChanged { value in
                controller.dragChanged(tile.id, uuid: uuid, location: value.location)
            }
            .onEnded { value in
                controller.dragEnded(tile.id, uuid: uuid, location: value.location)
            }
    }

    private var ringColor: Color {
        guard chrome else { return style.foreground.opacity(0.06) }
        if isSelected { return style.accent }
        if hovered { return style.foreground.opacity(0.6) }
        return style.foreground.opacity(max(0.12, style.shape.borderOpacity))
    }

    @ViewBuilder private var appBadge: some View {
        if chrome, style.labels.appIcons, !tile.isShelf, rect.width > 90,
           let icon = NSRunningApplication(processIdentifier: tile.window.pid)?.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: style.scaled(34), height: style.scaled(34))
                .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                .offset(x: -8, y: 10)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    @ViewBuilder private var spaceBadge: some View {
        if chrome, style.labels.spaceNumbers, let label = tile.window.spaceLabel, rect.width > 110 {
            // Drawn over the window picture: the scheme's scrim keeps it readable on any capture.
            Text(label)
                .font(style.type.caption)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(style.scrimColor.opacity(0.62)))
                .overlay(Capsule().strokeBorder(style.foreground.opacity(0.18), lineWidth: 1))
                .padding(7)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// Window title, or the app name when titles are off in Appearance; nothing when both are.
    private var pillText: String? {
        if style.labels.windowTitles { return tile.window.displayTitle }
        if style.labels.appNames { return tile.window.app }
        return nil
    }

    @ViewBuilder private var titlePill: some View {
        if chrome, hovered || isSelected, let pillText {
            HStack(spacing: 5) {
                if tile.isShelf {
                    Image(systemName: tile.window.shelf == .hidden ? "eye.slash" : "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: style.type.size(9), weight: .bold))
                }
                Text(pillText)
                    .font(style.type.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // White on the accent; the scheme's ink on the scheme's scrim otherwise.
            .foregroundStyle(isSelected ? Color.white : style.primaryText)
            .padding(.horizontal, 10)
            .frame(height: max(24, style.type.size(11) + 12))
            .background(Capsule().fill(isSelected ? style.accent : style.scrimColor.opacity(0.78)))
            .overlay(Capsule().strokeBorder(style.foreground.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: max(160, rect.width + 60))
            .fixedSize(horizontal: rect.width + 60 > 420 ? false : true, vertical: true)
            .offset(y: 30)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .offset(y: -4)))
        }
    }
}

/// The picture: live capture when we have one (fades in when it arrives), app icon until then.
private struct ExposeThumbContent: View {
    let thumb: ExposeThumb
    let pid: pid_t
    let size: CGSize
    let placeholder: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        ZStack {
            Rectangle().fill(style.isDark ? Color(white: 0.16) : Color(white: 0.86))
                .opacity(thumb.image == nil && !placeholder ? 0 : 1)
            if let image = thumb.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .transition(.opacity)
            } else if placeholder, let icon = NSRunningApplication(processIdentifier: pid)?.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: iconSide, height: iconSide)
                    .opacity(0.9)
                    .transition(.opacity)
            }
        }
    }

    private var iconSide: CGFloat { max(20, min(72, min(size.width, size.height) * 0.4)) }
}

// MARK: - Empty / error / preview

private struct ExposeEmptyView: View {
    let empty: ExposeEmptyModel
    let isApp: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        VStack(spacing: 14) {
            if let pid = empty.pid, let icon = NSRunningApplication(processIdentifier: pid)?.icon {
                Image(nsImage: icon).resizable().frame(width: style.scaled(88), height: style.scaled(88)).opacity(0.9)
            } else {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: style.type.size(44), weight: .light))
                    .foregroundStyle(style.secondaryText)
            }
            Text(empty.title)
                .font(style.type.display)
                .foregroundStyle(style.primaryText)
            HStack(spacing: 6) {
                if isApp { KeyCap(text: "⇥") }
                Text(empty.detail)
                    .font(style.type.body)
                    .foregroundStyle(style.secondaryText)
            }
        }
        .legible(style)
        .padding(36)
        .allowsHitTesting(false)
    }
}

private struct ExposeErrorView: View {
    let message: String
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shadow = style.shadow(2)
        // Semantic, not themed: an error is dark red with white text in every theme.
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(red: 1, green: 0.72, blue: 0.3))
            Text(message)
                .font(style.type.emphasis)
                .foregroundStyle(Color.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 34)
        .background(Capsule().fill(Color(red: 0.42, green: 0.12, blue: 0.12).opacity(0.92)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
        .allowsHitTesting(false)
    }
}

private struct ExposePreviewView: View {
    let preview: ExposePreview
    let window: ExposeWindow
    let size: CGSize
    let dismiss: () -> Void
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let frame = window.info.frame
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        let maxW = size.width * 0.84, maxH = size.height * 0.76
        let scale = min(maxW / max(frame.width, 1), maxH / max(frame.height, 1), 1.6)
        let w = frame.width * scale, h = frame.height * scale
        ZStack {
            style.scrimColor.opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
            VStack(spacing: 14) {
                Group {
                    if let image = preview.image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    } else {
                        Rectangle().fill(style.isDark ? Color(white: 0.16) : Color(white: 0.86))
                    }
                }
                .frame(width: w, height: h)
                .clipShape(shape)
                .overlay(shape.strokeBorder(style.border, lineWidth: max(1, style.borderWidth)))
                .shadow(color: .black.opacity(style.isDark ? 0.6 : 0.3), radius: 30, y: 14)
                HStack(spacing: 8) {
                    if style.labels.appIcons, let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                        Image(nsImage: icon).resizable().frame(width: style.scaled(22), height: style.scaled(22))
                    }
                    Text(window.displayTitle).font(style.type.title).foregroundStyle(style.primaryText).lineLimit(1)
                    if let label = window.spaceLabel {
                        Text("· \(label)").font(style.type.body).foregroundStyle(style.secondaryText)
                    }
                    KeyCap(text: "↩")
                    Text("Open").font(style.type.caption).foregroundStyle(style.tertiaryText)
                    KeyCap(text: "Space")
                    Text("Close preview").font(style.type.caption).foregroundStyle(style.tertiaryText)
                }
                .legible(style)
            }
        }
        .frame(width: size.width, height: size.height)
        .position(x: size.width / 2, y: size.height / 2)
    }
}
