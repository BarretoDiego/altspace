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
                .onTapGesture { controller.backgroundClicked(on: uuid) }

            if let display = state.displays[uuid] {
                ExposeTitleBlock(display: display, mode: state.mode, appPID: state.appPID,
                                 appName: state.appName, query: state.query,
                                 windowCount: display.tiles.count + display.shelf.count)
                    .frame(width: display.titleRect.width, height: display.titleRect.height, alignment: .leading)
                    .position(x: display.titleRect.midX, y: display.titleRect.midY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -10)

                ExposeModeBar(mode: state.mode) { controller.selectMode($0) }
                    .frame(width: display.modesRect.width, height: display.modesRect.height, alignment: .leading)
                    .position(x: display.modesRect.midX, y: display.modesRect.midY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -10)

                ForEach(display.chips) { chip in
                    ExposeChipView(chip: chip, isDropTarget: state.dropTarget == chip.id,
                                   isDragging: drag.id != nil, isConfirming: state.confirming == chip.id,
                                   action: { controller.chipClicked(chip) },
                                   enter: { controller.switchToSpace(chip.space) },
                                   remove: { controller.requestRemove(chip.space) })
                    .frame(width: chip.rect.width, height: chip.rect.height)
                    .position(x: chip.rect.midX, y: chip.rect.midY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -12)
                    // A new Desktop's chip grows in; a removed one's shrinks away.
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
                }

                if let add = display.add {
                    ExposeAddChipView(add: add, isDropTarget: state.dropNew == uuid, isDragging: drag.id != nil) {
                        controller.addSpace(on: uuid)
                    }
                    .frame(width: add.rect.width, height: add.rect.height)
                    .position(x: add.rect.midX, y: add.rect.midY)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : -12)
                }

                ExposeHintBar(mode: state.mode, searching: !state.query.isEmpty,
                              browsing: !state.browsing.isEmpty, confirming: state.confirming != nil)
                    .frame(width: display.hintsRect.width, height: display.hintsRect.height)
                    .position(x: display.hintsRect.midX, y: display.hintsRect.midY)
                    .opacity(shown ? 1 : 0)

                // All Windows: the browsed Space's section, and the section a dragged window would
                // move to. Behind the headers and tiles (declared before them, default zIndex), never
                // in the way of a click.
                let dragSpace = draggedSpace
                ForEach(display.headers) { header in
                    let isTarget = drag.id != nil && state.dropTarget == header.spaceID && header.spaceID != dragSpace
                    if isTarget || header.isBrowsed {
                        ExposeLaneHighlight(isDropTarget: isTarget)
                            .frame(width: header.lane.width + 20, height: header.lane.height + 8)
                            .position(x: header.lane.midX, y: header.lane.midY)
                            .opacity(shown ? 1 : 0)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }

                ForEach(display.headers) { header in
                    ExposeSectionHeader(header: header)
                        .frame(width: header.rect.width, height: header.rect.height, alignment: .leading)
                        .position(x: header.rect.midX, y: header.rect.midY)
                        .opacity(shown ? 1 : 0)
                }

                // The header's hover area: its "×" (remove this Desktop) at the right end. A click
                // anywhere else on it stays a click on the background.
                ForEach(display.headers.filter { $0.space != nil }) { header in
                    ExposeHeaderControls(header: header, isConfirming: state.confirming == header.spaceID,
                                         isDragging: drag.id != nil,
                                         remove: { header.space.map { controller.requestRemove($0, fromHeader: true) } },
                                         background: { controller.backgroundClicked(on: uuid) })
                        .frame(width: header.rect.width, height: header.rect.height)
                        .position(x: header.rect.midX, y: header.rect.midY)
                        .opacity(shown ? 1 : 0)
                }

                if let lane = display.newLane {
                    ExposeNewLaneView(isDropTarget: state.dropNew == uuid, isDragging: drag.id != nil,
                                      isBusy: display.add?.isBusy == true) {
                        controller.addSpace(on: uuid)
                    }
                    .frame(width: lane.width, height: lane.height)
                    .position(x: lane.midX, y: lane.midY)
                    .opacity(shown ? 1 : 0)
                    .transition(.opacity)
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
                    ExposeEmptyView(empty: empty)
                        .position(x: display.area.midX, y: display.area.midY)
                        .opacity(shown ? 1 : 0)
                        .scaleEffect(shown ? 1 : style.motion.scale(0.96))
                }

                if let confirm = display.confirm {
                    ExposeRemoveConfirmView(confirm: confirm, size: display.size,
                                            cancel: { controller.cancelRemove() },
                                            remove: { controller.confirmRemove() })
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                        .zIndex(4500)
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

    /// The Space of the window being dragged (from any display): its own section is no target.
    private var draggedSpace: CGSSpaceID? {
        guard let id = drag.id else { return nil }
        for display in state.displays.values {
            if let tile = display.tiles.first(where: { $0.id == id }) { return tile.window.space?.id }
        }
        return nil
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
                        Text(verbatim: "· " + String(localized: "\(windowCount) matches"))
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

    /// The app's own icon in App Exposé; for a Desktop, its number in the same badge the chips
    /// use (accent when it is the display's current one); otherwise the mode's glyph on a tile
    /// shaped like the chips and the mode control, so the header reads as one family.
    @ViewBuilder private var icon: some View {
        let side = style.scaled(34)
        let shape = RoundedRectangle(cornerRadius: style.radius(9), style: .continuous)
        if case .application = mode, let appPID, let icon = SwitcherIcons.runningIcon(appPID) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
        } else if case .currentSpace = mode, let chip = shownChip {
            Text("\(chip.space.localNumber)")
                .font(.system(size: style.type.size(16), weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(chip.isCurrent ? Color.white : style.primaryText)
                .frame(width: side, height: side)
                .background(shape.fill(chip.isCurrent ? style.accent : style.foreground.opacity(0.12)))
                .overlay(shape.strokeBorder(style.hairline, lineWidth: max(1, style.borderWidth)))
                .accessibilityHidden(true)
        } else {
            Image(systemName: modeSymbol)
                .font(.system(size: style.type.size(16), weight: .semibold))
                .foregroundStyle(style.primaryText.opacity(0.85))
                .frame(width: side, height: side)
                .background(shape.fill(style.controlFill))
                .overlay(shape.strokeBorder(style.hairline, lineWidth: max(1, style.borderWidth)))
                .accessibilityHidden(true)
        }
    }

    /// The chip of the Desktop this display shows: the browsed one, else the current one.
    private var shownChip: ExposeChipModel? {
        display.chips.first(where: \.isBrowsed) ?? display.chips.first(where: \.isCurrent)
    }

    private var modeSymbol: String {
        switch mode {
        case .application: return "app.dashed"
        case .currentSpace: return "rectangle.3.group"
        case .allWindows: return "square.grid.3x3"
        }
    }

    /// The desktop this display is browsing from its chips (not where it really is).
    private var browsedTitle: String? { display.chips.first(where: \.isBrowsed)?.title }

    private var title: String {
        switch mode {
        case .application: return appName
        case .currentSpace: return browsedTitle ?? display.chips.first(where: \.isCurrent)?.title ?? String(localized: "This Desktop")
        case .allWindows: return String(localized: "All Windows")
        }
    }

    private var subtitle: String {
        let windows = String(localized: "\(windowCount) windows")
        guard let browsedTitle else { return "\(windows) · \(display.name)" }
        switch mode {
        case .currentSpace: return String(localized: "\(windows) · Click empty space to go there")
        case .application, .allWindows: return String(localized: "\(windows) · Looking at \(browsedTitle)")
        }
    }
}

/// The keyboard model, in one slim bar at the bottom: the same keys work in every mode. The bar
/// drops its less important hints when the screen (or the theme's type size) leaves no room.
private struct ExposeHintBar: View {
    let mode: ExposeMode
    let searching: Bool
    let browsing: Bool
    /// "Remove Desktop N?" is asked: ↩ and Esc answer it.
    let confirming: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        // The Desktop keys only on screens with room to spare: they never push out a hint the
        // three older sizes show.
        // Each density is measured at its ideal (fixed) width and the first that fits the bar's
        // width wins. When none fits (a narrow screen at a large type size) ViewThatFits falls back
        // to its LAST child at the proposed width: that one must be allowed to shrink, or a fixed
        // bar wider than the screen overflows both edges (it is centred) and is cut off.
        ViewThatFits(in: .horizontal) {
            bar(.wide)
            bar(.full)
            bar(.compact)
            bar(.minimal)
            bar(.minimal, shrinks: true)
        }
        .frame(maxWidth: .infinity)
        .legible(style)
        .allowsHitTesting(false)
    }

    private enum Density { case wide, full, compact, minimal }

    @ViewBuilder
    private func bar(_ density: Density, shrinks: Bool = false) -> some View {
        if shrinks {
            hints(density)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .labelPlate(style, in: Capsule())
        } else {
            hints(density)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .labelPlate(style, in: Capsule())
        }
    }

    private func hints(_ density: Density) -> some View {
        HStack(spacing: 16) {
            hint("↩", confirming ? "Remove" : "Open")
            if density != .minimal {
                hint("← →", "Select")
                if case .application = mode { hint("⇥", "Next app") } else { hint("⇥", "Next window") }
                hint("Space", "Preview")
            }
            hint("⌘1 2 3", "View")
            hint("⌘← →", "Desktops")
            if density == .full || density == .wide {
                hint("⌘W", "Close window")
                hint("⌘M", "Minimize")
            }
            if density == .wide {
                hint("⌘N", "New desktop")
                if browsing { hint("⌘⌫", "Remove desktop") }
            }
            if density == .full || density == .wide {
                Text("Type to filter")
                    .font(style.type.caption)
                    .foregroundStyle(style.tertiaryText)
            }
            hint("esc", confirming ? "Cancel" : (searching ? "Clear search" : (browsing ? "Back to current" : "Done")))
        }
        .lineLimit(1)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: key)
            Text(loc(label))
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
    }
}

// MARK: - Mode control

/// "This App · Active Desktops · All Windows": switches Exposé's mode in place (⌘1 / ⌘2 / ⌘3).
/// Themed like the Space chips, so the header reads as one row of controls.
private struct ExposeModeBar: View {
    let mode: ExposeMode
    let select: (ExposeMode) -> Void
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(9), style: .continuous)
        HStack(spacing: 2) {
            ForEach(ExposeMode.switchable, id: \.switcherTitle) { option in
                ExposeModeSegment(option: option, isSelected: option.sameKind(as: mode)) { select(option) }
            }
        }
        .padding(2)
        .frame(maxHeight: .infinity)
        .background(shape.fill(style.controlFill))
        .overlay(shape.strokeBorder(style.hairline, lineWidth: max(1, style.borderWidth)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }
}

private struct ExposeModeSegment: View {
    let option: ExposeMode
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(7), style: .continuous)
        Button(action: action) {
            Text(option.switcherTitle)
                .font(style.type.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? style.primaryText : style.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(isSelected ? style.foreground.opacity(0.22) : .clear, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(style.motion.spring(response: 0.2), value: isSelected)
        .help(Text(verbatim: "\(option.switcherTitle) (\(option.switcherShortcut))"))
        .accessibilityLabel(option.switcherTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fill: Color {
        if isSelected { return style.foreground.opacity(0.18) }
        return hovered ? style.foreground.opacity(0.1) : .clear
    }
}

/// An All Windows section's backdrop: the drop target while a window is dragged over it (accent,
/// like a chip's drop highlight but quieter: it is a big area), or the Space being browsed.
private struct ExposeLaneHighlight: View {
    let isDropTarget: Bool
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(14), style: .continuous)
        shape
            .fill(isDropTarget ? style.accent.opacity(0.14) : style.foreground.opacity(0.04))
            .overlay(shape.strokeBorder(isDropTarget ? style.accent.opacity(0.75) : style.accent.opacity(0.35),
                                        lineWidth: isDropTarget ? 2 : 1))
            .allowsHitTesting(false)
    }
}

// MARK: - Space chips

/// One click browses the Space (shows it here without going there); a double click goes there.
private struct ExposeChipView: View {
    let chip: ExposeChipModel
    let isDropTarget: Bool
    let isDragging: Bool
    /// "Remove this Desktop?" hangs under this chip: its "×" stays.
    let isConfirming: Bool
    let action: () -> Void
    let enter: () -> Void
    let remove: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    /// Hovering a removable chip trades its window count for a "×" (not while dragging or removing).
    private var showsRemove: Bool {
        (hovered || isConfirming) && chip.removal == nil && !isDragging && !chip.isRemoving
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        let removeShown = showsRemove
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
                        .opacity(removeShown || chip.isRemoving ? 0 : 1)
                }
            }
            .padding(.horizontal, chip.compact ? 8 : 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: isDropTarget || chip.isBrowsed ? 2 : max(1, style.borderWidth)))
            .overlay {
                if isDragging && !isDropTarget && !chip.isCurrent {
                    shape.strokeBorder(style.foreground.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // The button already took the first click (browse); the second one goes there.
        .simultaneousGesture(TapGesture(count: 2).onEnded { enter() })
        .help(help)
        // A sibling over the button (never inside its label): its click is its own.
        .overlay(alignment: .trailing) {
            if chip.isRemoving {
                ProgressView().controlSize(.mini)
                    .padding(.trailing, chip.compact ? 6 : 9)
                    .allowsHitTesting(false)
            } else if removeShown {
                ExposeRemoveButton(diameter: max(15, (chip.rect.height * 0.42).rounded()),
                                   help: String(localized: "Remove \(chip.title)"), action: remove)
                    .padding(.trailing, chip.compact ? 5 : 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        // A Space macOS is removing steps back until it is gone.
        .opacity(chip.isRemoving ? 0.45 : 1)
        .scaleEffect(isDropTarget ? style.motion.scale(1.08) : (chip.isRemoving ? style.motion.scale(0.94) : 1))
        .shadow(color: isDropTarget ? style.accent.opacity(0.5) : .clear, radius: 12)
        // On the whole chip, "×" included: moving onto the "×" must not end the hover.
        .onHover { hovered = $0 }
        .animation(style.motion.ease(0.12), value: removeShown)
        .animation(style.motion.ease(0.18), value: chip.isRemoving)
        .accessibilityLabel(accessibilityText)
        .accessibilityAction(named: "Go to \(chip.title)", enter)
        .accessibilityAction(named: "Remove \(chip.title)") { if chip.removal == nil { remove() } }
    }

    private var accessibilityText: String {
        var parts = [chip.title, String(localized: "\(chip.count) windows")]
        if chip.isCurrent { parts.append(String(localized: "current")) }
        if chip.isBrowsed { parts.append(String(localized: "showing")) }
        return parts.joined(separator: ", ")
    }

    private var help: String {
        let base = chip.isCurrent
            ? String(localized: "\(chip.title) (current) — drop a window here to move it")
            : String(localized: "Show \(chip.title) here · double-click to go there · drop a window to move it")
        guard let removal = chip.removal else { return base }
        return base + "\n" + String(localized: "Can’t remove: \(removal)")
    }

    /// Current = where the display is (solid number badge, neutral fill); browsed = what it shows
    /// (accent ring and tint); a drop target outshines both.
    private var fill: Color {
        if isDropTarget { return style.accent.opacity(0.55) }
        if chip.isBrowsed { return style.accent.opacity(0.2) }
        if chip.isCurrent { return style.foreground.opacity(0.18) }
        return hovered ? style.foreground.opacity(0.13) : style.controlFill
    }

    private var stroke: Color {
        if isDropTarget { return style.foreground.opacity(0.9) }
        if chip.isBrowsed { return style.accent }
        return chip.isCurrent ? style.foreground.opacity(0.28) : style.hairline
    }
}

// MARK: - Desktops: add / remove

/// Destructive red, the same in every theme (the overview's "×" turns this colour on hover).
private let exposeDestructive = Color(red: 0.86, green: 0.28, blue: 0.26)

/// The small round "×" on a hovered chip or section header: the scheme's ink on a quiet disc,
/// white on red once the pointer is on it.
private struct ExposeRemoveButton: View {
    let diameter: CGFloat
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: diameter * 0.46, weight: .bold))
                .foregroundStyle(hovered ? Color.white : style.primaryText)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(hovered ? exposeDestructive : style.foreground.opacity(0.16)))
                .overlay(Circle().strokeBorder(style.foreground.opacity(hovered ? 0 : 0.22), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(style.motion.ease(0.12), value: hovered)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// "+" at the end of the chip row: a new Desktop on this display. Spins while macOS adds it,
/// takes a dragged window (new Desktop + move), and says why when the display is full.
private struct ExposeAddChipView: View {
    let add: ExposeAddChipModel
    let isDropTarget: Bool
    let isDragging: Bool
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        let lit = (hovered || isDropTarget) && !add.isFull && !add.isBusy
        // Never `.disabled`: a full "+" still shows its tooltip, and a click says why (the controller
        // reports the limit).
        Button {
            guard !add.isBusy else { return }
            action()
        } label: {
            ZStack {
                if add.isBusy {
                    ProgressView().controlSize(.small)
                        .transition(.opacity)
                } else {
                    Image(systemName: add.isFull ? "nosign" : "plus")
                        .font(.system(size: style.type.size(13), weight: .semibold))
                        .foregroundStyle(add.isFull ? style.quaternaryText : (lit ? style.primaryText : style.secondaryText))
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(isDropTarget ? style.accent.opacity(0.55) : (lit ? style.foreground.opacity(0.13) : style.controlFill)))
            // Dashed like every "New Desktop" target (the overview's tile, the lane below).
            .overlay(shape.strokeBorder(isDropTarget ? style.foreground.opacity(0.9)
                                            : style.foreground.opacity(lit || isDragging ? 0.45 : max(0.22, style.shape.borderOpacity)),
                                        style: StrokeStyle(lineWidth: isDropTarget ? 2 : 1.2, dash: isDropTarget ? [] : [4, 3])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .scaleEffect(isDropTarget ? style.motion.scale(1.1) : 1)
        .shadow(color: isDropTarget ? style.accent.opacity(0.5) : .clear, radius: 12)
        .onHover { hovered = $0 }
        .animation(style.motion.ease(0.15), value: hovered)
        .animation(style.motion.ease(0.18), value: add.isBusy)
        .help(help)
        .accessibilityLabel(add.isFull ? String(localized: "Desktop limit reached")
                                : (add.isBusy ? String(localized: "Adding a Desktop") : String(localized: "New Desktop")))
    }

    private var help: String {
        if add.isFull { return String(localized: "New Desktop — macOS allows \(SpaceLifecycle.maxSpacesPerDisplay) Spaces per display") }
        if add.isBusy { return String(localized: "Adding a Desktop…") }
        return String(localized: "New Desktop (⌘N) · drop a window here to move it to a new Desktop")
    }
}

/// All Windows: the slim dashed lane after the last section. Dropping a window makes a new
/// Desktop for it; a click makes an empty one.
private struct ExposeNewLaneView: View {
    let isDropTarget: Bool
    let isDragging: Bool
    let isBusy: Bool
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        let lit = (hovered || isDragging) && !isBusy
        Button {
            guard !isBusy else { return }
            action()
        } label: {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: style.type.size(12), weight: .semibold))
                }
                Text(isBusy ? String(localized: "Adding a Desktop…")
                         : (isDragging ? String(localized: "Drop here for a new Desktop") : String(localized: "New Desktop")))
                    .font(style.type.label)
                    .lineLimit(1)
            }
            .foregroundStyle(isDropTarget || lit ? style.primaryText : style.tertiaryText)
            .legible(style)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(isDropTarget ? style.accent.opacity(0.14) : (lit ? style.foreground.opacity(0.05) : .clear)))
            .overlay(shape.strokeBorder(isDropTarget ? style.accent.opacity(0.75)
                                            : style.foreground.opacity(lit ? 0.4 : max(0.18, style.shape.borderOpacity)),
                                        style: StrokeStyle(lineWidth: isDropTarget ? 2 : 1.2, dash: isDropTarget ? [] : [7, 6])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(style.motion.ease(0.15), value: hovered)
        .animation(style.motion.ease(0.18), value: isDropTarget)
        .help("New Desktop (⌘N) · drop a window here to move it to a new Desktop")
        .accessibilityLabel("New Desktop")
    }
}

/// An All Windows section header's hover area: "×" at its right end while the pointer is on the
/// header (or while its question is open). Anywhere else on it, a click is a background click.
private struct ExposeHeaderControls: View {
    let header: ExposeHeaderModel
    let isConfirming: Bool
    let isDragging: Bool
    let remove: () -> Void
    let background: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let showsRemove = (hovered || isConfirming) && header.removal == nil && !header.isRemoving && !isDragging
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(perform: background)
            .overlay(alignment: .trailing) {
                if header.isRemoving {
                    ProgressView().controlSize(.small)
                        .allowsHitTesting(false)
                } else if showsRemove {
                    ExposeRemoveButton(diameter: 20, help: String(localized: "Remove \(header.title)"), action: remove)
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .onHover { hovered = $0 }
            .animation(style.motion.ease(0.12), value: showsRemove)
            .help(header.removal.map { String(localized: "Can’t remove \(header.title): \($0)") } ?? "")
    }
}

/// "Remove Desktop 3? Its 4 windows move to Desktop 2." hanging under the chip (or header "×")
/// it was asked from, inside the screen. ↩ removes, Esc or a click elsewhere keeps it.
private struct ExposeRemoveConfirmView: View {
    let confirm: ExposeConfirmModel
    let size: CGSize
    let cancel: () -> Void
    let remove: () -> Void
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let width = style.scaled(300)
        let shape = RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
        let shadow = style.shadow(2)
        let x = min(max(confirm.anchor.midX, width / 2 + 16), size.width - width / 2 - 16)
        // Hangs 10 pt under the anchor; above it when a low section header leaves no room below.
        let above = confirm.anchor.maxY + 10 + style.scaled(150) > size.height - 16
        // Its own size only: the padding around it takes no clicks.
        VStack(alignment: .leading, spacing: 8) {
            Text("Remove \(confirm.title)?")
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail = confirm.detail {
                Text(detail)
                    .font(style.type.body)
                    .foregroundStyle(style.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ExposeConfirmButton(title: "Cancel", key: "esc", destructive: false, action: cancel)
                ExposeConfirmButton(title: "Remove", key: "↩", destructive: true, action: remove)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: width, alignment: .leading)
        .background(shape.fill(style.scrimColor.opacity(0.9)))
        .overlay(shape.strokeBorder(style.border, lineWidth: max(1, style.borderWidth)))
        .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .padding(.leading, x - width / 2)
        .padding(.top, above ? 0 : confirm.anchor.maxY + 10)
        .padding(.bottom, above ? size.height - confirm.anchor.minY + 10 : 0)
        .frame(width: size.width, height: size.height, alignment: above ? .bottomLeading : .topLeading)
        .position(x: size.width / 2, y: size.height / 2)
    }
}

private struct ExposeConfirmButton: View {
    let title: String
    let key: String
    let destructive: Bool
    let action: () -> Void
    @State private var hovered = false
    @SurfaceTokens(.expose) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(8), style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(loc(title))
                    .font(style.type.emphasis)
                Text(key)
                    .font(style.type.caption)
                    .opacity(0.7)
            }
            // White on the destructive red; the scheme's ink on its control fill.
            .foregroundStyle(destructive ? Color.white : style.primaryText)
            .padding(.horizontal, 12)
            .frame(minHeight: style.scaled(28))
            .background(shape.fill(destructive ? exposeDestructive.opacity(hovered ? 1 : 0.88)
                                               : (hovered ? style.foreground.opacity(0.14) : style.controlFill)))
            .overlay(shape.strokeBorder(destructive ? .clear : style.hairline, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(style.motion.ease(0.12), value: hovered)
        .accessibilityLabel(loc(title))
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
                .foregroundStyle(header.isBrowsed ? style.accent : style.primaryText)
            if header.isCurrent && style.labels.currentBadge {
                Text("CURRENT")
                    .font(style.type.caps)
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(style.accent.opacity(0.16)))
            }
            Text(String(localized: "\(header.count) windows"))
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
            Rectangle()
                .fill(style.hairline)
                .frame(height: 1)
                // Room for the hover "×" at the right end (`ExposeHeaderControls`).
                .padding(.trailing, header.space == nil ? 0 : 28)
        }
        .legible(style)
        // A Space macOS is removing steps back until it is gone.
        .opacity(header.isRemoving ? 0.45 : 1)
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
        case (true, true): return String(localized: "Minimized\n& hidden")  // l10n-ignore
        case (false, true): return String(localized: "Hidden")
        default: return String(localized: "Minimized")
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
        let dim = (tile.isShelf || tile.dimmed) && !isHovered && !isSelected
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
           let icon = SwitcherIcons.runningIcon(tile.window.pid) {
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
        .help(loc(help))
        .accessibilityLabel(loc(help))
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
    @SurfaceTokens(.expose) private var style

    var body: some View {
        VStack(spacing: 14) {
            if let pid = empty.pid, let icon = SwitcherIcons.runningIcon(pid) {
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
                if let key = empty.key { KeyCap(text: key) }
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
                    if style.labels.appIcons, let icon = SwitcherIcons.runningIcon(window.pid) {
                        Image(nsImage: icon).resizable().frame(width: style.scaled(22), height: style.scaled(22))
                    }
                    Text(window.displayTitle).font(style.type.title).foregroundStyle(style.primaryText).lineLimit(1)
                    if let label = window.spaceLabel {
                        Text(verbatim: "· \(label)").font(style.type.body).foregroundStyle(style.secondaryText)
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
