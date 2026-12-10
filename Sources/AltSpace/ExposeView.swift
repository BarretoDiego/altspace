// SPDX-License-Identifier: GPL-3.0-or-later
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
                ExposeTitleBlock(display: display, mode: state.mode, appPID: state.appPID,
                                 appName: state.appName, query: state.query,
                                 windowCount: display.tiles.count + display.shelf.count)
                    .frame(width: display.titleRect.width, height: display.titleRect.height, alignment: .leading)
                    .position(x: display.titleRect.midX, y: display.titleRect.midY)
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

                ExposeHintBar(mode: state.mode, searching: !state.query.isEmpty)
                    .frame(width: display.hintsRect.width, height: display.hintsRect.height)
                    .position(x: display.hintsRect.midX, y: display.hintsRect.midY)
                    .opacity(shown ? 1 : 0)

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
                                   isHovered: state.hoveredID == tile.id,
                                   chrome: shown && state.leaving[tile.id] == nil,
                                   isMoving: state.moving.contains(tile.id),
                                   atOrigin: phase != .shown && tile.origin != nil && geometry.rect == tile.origin,
                                   thumb: Thumbnails.shared.box(for: tile.id),
                                   drag: drag, uuid: uuid, controller: controller)
                        .equatable()
                        .zIndex(drag.id == tile.id ? 3000 : geometry.z)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                }

                // A window dragged here from another display, over this display's Space chips.
                ExposeDragProxy(uuid: uuid, state: state, drag: drag)
                    .zIndex(3500)

                if let empty = display.empty {
                    ExposeEmptyView(empty: empty, isApp: { if case .application = state.mode { return true } else { return false } }())
                        .position(x: display.area.midX, y: display.area.midY)
                        .opacity(shown ? 1 : 0)
                        .scaleEffect(shown ? 1 : style.motion.scale(0.96))
                }

                if let error = state.errors[uuid] {
                    ExposeErrorView(message: error)
                        .position(x: display.size.width / 2, y: display.area.minY + 4)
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

/// The themed full-screen surface over the window-level frost, on the same guaranteed floor as the
/// window switcher, so titles and chips stay readable over any wallpaper or window behind.
private struct ExposeScrim: View {
    let style: SurfaceStyle

    var body: some View {
        ZStack {
            (style.isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.55))
            PanelSurface(style: style)
            // PanelSurface never takes clicks; this layer does (click on the background = close).
            Color.clear.contentShape(Rectangle())
        }
        .ignoresSafeArea()
    }
}

// MARK: - Title and hints

private struct ExposeTitleBlock: View {
    let display: ExposeDisplayModel
    let mode: ExposeMode
    let appPID: pid_t?
    let appName: String
    let query: String
    let windowCount: Int
    @SurfaceTokens(.expose) private var style

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            icon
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
            Spacer(minLength: 0)
        }
        .legible(style)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var icon: some View {
        if case .application = mode, let appPID, let icon = NSRunningApplication(processIdentifier: appPID)?.icon {
            Image(nsImage: icon).resizable().frame(width: style.scaled(34), height: style.scaled(34))
        } else {
            Image(systemName: modeSymbol)
                .font(.system(size: style.type.size(18), weight: .semibold))
                .foregroundStyle(style.primaryText.opacity(0.85))
                .frame(width: style.scaled(34), height: style.scaled(34))
                .background(Circle().fill(style.controlFill))
        }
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
}

/// The keyboard model, in one slim bar at the bottom: the same keys work in every mode.
private struct ExposeHintBar: View {
    let mode: ExposeMode
    let searching: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        HStack(spacing: 16) {
            hint("↩", "Open")
            hint("← →", "Select")
            if case .application = mode { hint("⇥", "Next app") } else { hint("⇥", "Next window") }
            hint("Space", "Preview")
            hint("⌘W", "Close window")
            hint("⌘M", "Minimize")
            Text("Type to filter")
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
            hint("esc", searching ? "Clear search" : "Done")
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .labelPlate(style, in: Capsule())
        .legible(style)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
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
            HStack(spacing: chip.compact ? 5 : 7) {
                // Compact chips are the number: it is always shown there, whatever the labels setting.
                if style.labels.spaceNumbers || chip.compact {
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
                if !chip.compact {
                    Text(chip.title)
                        .font(style.type.label)
                        .foregroundStyle(chip.isCurrent ? style.primaryText : style.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                if chip.count > 0 {
                    Text("\(chip.count)")
                        .font(style.type.caption.monospacedDigit())
                        .foregroundStyle(style.tertiaryText)
                }
            }
            .padding(.horizontal, chip.compact ? 8 : 10)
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
    let isHovered: Bool
    let chrome: Bool
    let isMoving: Bool
    /// Sitting exactly on the real window: without a capture yet, draw nothing (the window shows through).
    let atOrigin: Bool
    let thumb: ThumbBox
    let drag: ExposeDragState
    let uuid: String
    let controller: ExposeController

    @SurfaceTokens(.expose) private var style

    static func == (a: ExposeTileView, b: ExposeTileView) -> Bool {
        a.tile == b.tile && a.rect == b.rect && a.opacity == b.opacity && a.scale == b.scale
            && a.isSelected == b.isSelected && a.isHovered == b.isHovered && a.chrome == b.chrome
            && a.isMoving == b.isMoving && a.atOrigin == b.atOrigin
            && a.thumb === b.thumb && a.uuid == b.uuid
    }

    var body: some View {
        let dragging = drag.id == tile.id
        let shown = dragging ? ExposeDragState.draggedRect(for: rect, at: drag.location) : rect
        let radius = style.radius(tile.isShelf ? 7 : 10)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dim = tile.isShelf && !isHovered && !isSelected
        let shadow = style.shadow(chrome ? 2 : 1)

        ExposeThumbContent(thumb: thumb, window: tile.window.info, size: rect.size, placeholder: !atOrigin)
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
            .overlay(alignment: .topLeading) { windowButtons }
            .overlay {
                if isMoving {
                    ProgressView().controlSize(.small).tint(style.foreground)
                }
            }
            .contentShape(shape)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active: controller.hover(tile.id, inside: true)
                case .ended: controller.hover(tile.id, inside: false)
                }
            }
            .onTapGesture { controller.commit(tile.id) }
            .gesture(tile.isShelf ? nil : dragGesture)
            .scaleEffect(dragging ? shown.width / max(rect.width, 1) : (isHovered && chrome && !tile.isShelf ? scale * style.motion.scale(1.015) : scale))
            .opacity(opacity)
            .frame(width: rect.width, height: rect.height)
            .position(x: shown.midX, y: shown.midY)
            .animation(style.motion.spring(response: 0.22), value: isHovered)
            .animation(style.motion.spring(response: 0.25), value: dragging)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tile.window.app): \(tile.window.displayTitle)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Close window") { controller.closeWindow(tile.id) }
            .accessibilityAction(named: "Minimize window") { controller.minimizeWindow(tile.id) }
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
        if isHovered { return style.foreground.opacity(0.6) }
        return style.foreground.opacity(max(0.12, style.shape.borderOpacity))
    }

    /// Close and minimize, on the hovered tile only (like a window's own traffic lights).
    @ViewBuilder private var windowButtons: some View {
        if chrome, isHovered, drag.id == nil, rect.width > 70, rect.height > 44 {
            HStack(spacing: 6) {
                ExposeTileButton(symbol: "xmark", help: "Close window") { controller.closeWindow(tile.id) }
                if !tile.isShelf {
                    ExposeTileButton(symbol: "minus", help: "Minimize window") { controller.minimizeWindow(tile.id) }
                }
            }
            .padding(tile.isShelf ? 4 : 7)
            .transition(.opacity)
        }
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

    /// One pill, on the one highlighted tile (hover moves the selection, so they never disagree).
    @ViewBuilder private var titlePill: some View {
        if chrome, isSelected, let pillText {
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
            // White on the accent.
            .foregroundStyle(Color.white)
            .padding(.horizontal, 10)
            .frame(height: max(24, style.type.size(11) + 12))
            .background(Capsule().fill(style.accent))
            .overlay(Capsule().strokeBorder(style.foreground.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: max(160, rect.width + 60))
            .fixedSize(horizontal: rect.width + 60 > 420 ? false : true, vertical: true)
            .offset(y: 30)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .offset(y: -4)))
        }
    }
}

/// A round close/minimize button on a hovered tile: dark disc, white glyph, readable on any capture.
private struct ExposeTileButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.black.opacity(hovered ? 0.85 : 0.62)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The picture: the real capture when there is one (fades in when it arrives), otherwise the
/// same ghost tile Mission Control and the switcher draw (app icon, name, title) — never the
/// black slab a window on a hidden Space would give.
private struct ExposeThumbContent: View {
    @ObservedObject var thumb: ThumbBox
    let window: WindowInfo
    let size: CGSize
    let placeholder: Bool

    var body: some View {
        ZStack {
            if let entry = thumb.entry, !entry.isTransparent {
                // A window with transparent margins was cropped to its opaque part: put that part
                // back where it sits in the window frame.
                let c = entry.content
                Image(decorative: entry.image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: size.width * c.width, height: size.height * c.height)
                    .position(x: size.width * c.midX, y: size.height * c.midY)
                    .transition(.opacity)
            } else if placeholder {
                MissionControlGhostTile(window: window, compact: size.width < 120 || size.height < 80)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// While a tile is dragged from another display, the display under the pointer draws a copy of
/// it hanging below the pointer, so the drop onto this display's Space chips is visible.
private struct ExposeDragProxy: View {
    let uuid: String
    let state: ExposeState
    let drag: ExposeDragState
    @SurfaceTokens(.expose) private var style

    var body: some View {
        if let id = drag.id, let source = drag.sourceUUID, source != uuid,
           let display = state.displays[uuid],
           let tile = state.displays[source]?.tiles.first(where: { $0.id == id }) {
            let local = CGPoint(x: drag.global.x - display.quartzOrigin.x, y: drag.global.y - display.quartzOrigin.y)
            if CGRect(origin: .zero, size: display.size).contains(local) {
                let rect = ExposeDragState.draggedRect(for: tile.slot, at: local)
                let shape = RoundedRectangle(cornerRadius: style.radius(10), style: .continuous)
                ExposeThumbContent(thumb: Thumbnails.shared.box(for: id), window: tile.window.info,
                                   size: rect.size, placeholder: true)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(style.accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            }
        }
    }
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
                        MissionControlGhostTile(window: window.info, compact: false)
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
