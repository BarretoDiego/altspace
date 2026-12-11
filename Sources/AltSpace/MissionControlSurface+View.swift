// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Drop slot frames in the panel's named coordinate space, measured by the tiles themselves so a
/// horizontally scrolled bar still hit-tests correctly.
private struct MissionControlBarFramesKey: PreferenceKey {
    static var defaultValue: [MissionControlDropSlot: CGRect] = [:]

    static func reduce(value: inout [MissionControlDropSlot: CGRect],
                       nextValue: () -> [MissionControlDropSlot: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Size of the bar tiles for one display: the display's own aspect (an ultrawide gets wide
/// tiles, not letterboxed 16:10 ones), as large as fits, never taller than ~15 % of the screen.
struct MissionControlBarMetrics: Equatable {
    let tile: CGSize
    let gap: CGFloat
    let labelHeight: CGFloat

    /// Top padding + tile + label + bottom padding.
    var height: CGFloat { 14 + tile.height + 6 + labelHeight + 12 }
}

// MARK: - Root view

/// One display's surface. Pure: everything it draws comes from `content`; everything it does goes
/// through `actions`; the shared `state` carries selection, hover and drag across displays.
struct MissionControlView: View {
    /// One coordinate space for the whole panel, so a drag that started on a window can be
    /// hit-tested against the bar of any display at drop time.
    static let space = "mission-control.surface"

    let content: MissionControlContent
    @ObservedObject var state: MissionControlState
    let actions: MissionControlActions

    @ObservedObject private var lifecycle = SpaceLifecycleUI.shared
    @SurfaceTokens(.overview) private var style
    #if DEBUG
    @State private var layoutLogged = false
    #endif

    var body: some View {
        GeometryReader { geo in
            let metrics = barMetrics(for: geo.size)
            ZStack(alignment: .topLeading) {
                // The panel frost is behind the window; this is the surface itself, so the
                // desktop never reads through the grid.
                PanelSurface(style: style, accent: content.current?.color)
                VStack(spacing: 0) {
                    header
                    ThemedHairline(style: style)
                    spaceBar(metrics)
                    // The desk takes every point the bar and footer do not: without an explicit
                    // flexible frame the geometry collapses and the tiles vanish.
                    mainArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    footer
                }
                dragCard(in: geo.size)
                SpaceLifecycleVeil(style: style)
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(MissionControlBarFramesKey.self) { frames in
                let origin = content.bounds.origin
                state.dropSlots[content.displayUUID] = frames.mapValues { $0.offsetBy(dx: origin.x, dy: origin.y) }
                #if DEBUG
                logLayoutIfNeeded(frames)
                #endif
            }
        }
        .ignoresSafeArea()
        .onHover { inside in
            if inside { actions.activateDisplay(content.displayUUID) } else { state.clearPreview() }
        }
    }

    // MARK: - Derived

    private var shown: MissionControlContent.Space? {
        content.shown(preview: state.previewID, selected: state.selectedID)
    }

    private var isPreviewing: Bool { content.space(state.previewID) != nil }
    private var isKeyDisplay: Bool { state.keyDisplayUUID == content.displayUUID }
    private var shownIsCurrent: Bool { shown?.id == content.currentID }

    private func barMetrics(for size: CGSize) -> MissionControlBarMetrics {
        let cells = CGFloat(content.spaces.count + 1)
        let gap = cells > 10 ? style.spacing(8) : style.spacing(12)
        let available = max(240, size.width - style.inset * 2)
        let maxHeight = min(style.thumbnail(150), max(48, size.height * 0.15))
        let fit = (available - gap * (cells - 1)) / cells
        let width = max(64, min(fit, maxHeight * content.aspect)).rounded(.down)
        let height = (width / content.aspect).rounded()
        return MissionControlBarMetrics(tile: CGSize(width: width, height: height), gap: gap,
                                        labelHeight: max(20, style.type.size(11) + 9))
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Spaces")
                .font(style.type.display)
                .foregroundStyle(style.primaryText)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                Text("Click a Space to go there · drag a window to place it, or onto a Space to move it")
                Text("Click a Space to go there · drag a window onto a Space")
                Text("")
            }
            .font(style.type.caption)
            .foregroundStyle(style.tertiaryText)
            .lineLimit(1)
            Spacer(minLength: 12)
            displayChip
        }
        .legible(style)
        .padding(.horizontal, style.inset)
        .padding(.top, style.screen.safeArea.top)
        .frame(height: max(64, style.type.size(22) + 38 + style.screen.safeArea.top))
        .contentShape(Rectangle())
        .onTapGesture { actions.close() }
        .onHover { if $0 { state.clearPreview() } }
    }

    private var displayChip: some View {
        HStack(spacing: 7) {
            Image(systemName: "display")
                .font(.system(size: style.type.size(10), weight: .medium))
                .foregroundStyle(style.tertiaryText)
            Text(content.displayLabel)
                .font(style.type.label)
                .foregroundStyle(style.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: max(26, style.type.size(11) + 14))
        .background(Capsule().fill(style.controlFill))
        .overlay(Capsule().strokeBorder(style.hairline, lineWidth: 1))
        .overlay(Capsule().strokeBorder(style.accent.opacity(isKeyDisplay && hasManyDisplays ? 0.8 : 0), lineWidth: 1.2))
        .accessibilityElement(children: .combine)
    }

    /// The chip lights on the display the keyboard drives, which only matters with two or more.
    private var hasManyDisplays: Bool { state.dropSlots.count > 1 }

    // MARK: - Spaces bar (the drop targets)

    private func spaceBar(_ metrics: MissionControlBarMetrics) -> some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: metrics.gap) {
                        ForEach(content.spaces) { space in
                            spaceTile(space, metrics: metrics)
                                .id(space.id)
                                .background(slotReader(.space(space.id)))
                        }
                        MissionControlAddTile(
                            canAdd: content.canAddSpace,
                            busy: lifecycle.creatingOn.contains(content.displayUUID),
                            isTarget: state.dropTarget == .add(display: content.displayUUID),
                            size: metrics.tile,
                            labelHeight: metrics.labelHeight,
                            onCreate: { actions.create(content.displayUUID, nil) }
                        )
                        .background(slotReader(.add(display: content.displayUUID)))
                    }
                    // Padding first, then the minimum width: the other order made the bar wider
                    // than the screen, so it sat off-centre and scrolled sideways (SP-09).
                    .padding(.horizontal, style.inset)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .frame(minWidth: geo.size.width, alignment: .center)
                    // The bar's empty background closes, like the rest of the chrome (SP-21).
                    .background(
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { actions.close() }
                    )
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: state.selectedID) { _, id in
                    guard let id, content.space(id) != nil else { return }
                    withAnimation(style.motion.ease(0.22)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(height: metrics.height)
    }

    private func slotReader(_ slot: MissionControlDropSlot) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: MissionControlBarFramesKey.self,
                                   value: [slot: proxy.frame(in: .named(Self.space))])
        }
    }

    private func spaceTile(_ space: MissionControlContent.Space,
                           metrics: MissionControlBarMetrics) -> some View {
        let removable = content.spaces.count > 1 && !space.ref.isFullscreen
        return MissionControlSpaceTile(
            space: space,
            size: metrics.tile,
            labelHeight: metrics.labelHeight,
            reference: content.bounds,
            isCurrent: space.id == content.currentID,
            isShown: shown?.id == space.id,
            isSelected: isKeyDisplay && state.focus == .bar && content.selected(state.selectedID)?.id == space.id,
            isTarget: state.dropTarget == .space(space.id),
            isConfirming: lifecycle.confirming == space.id,
            isRemoving: lifecycle.removing.contains(space.id),
            canRemove: removable,
            onHover: { inside in
                if inside { state.hoverEntered(space.id) } else { state.hoverExited(space.id) }
            },
            onOpen: {
                guard state.windowDrag == nil else { return }
                actions.open(space.ref)
            },
            onRemove: { actions.remove(space.ref) },
            onDropWindow: { id in actions.move(id, space.id) }
        )
    }

    // MARK: - Main area (real positions)

    private var mainArea: some View {
        GeometryReader { geo in
            let frameInRoot = geo.frame(in: .named(Self.space))
            let area = CGRect(x: style.inset, y: style.spacing(10),
                              width: max(1, geo.size.width - style.inset * 2),
                              height: max(1, geo.size.height - style.spacing(20)))
            let reference = content.visible
            let scale = min(area.width / reference.width, area.height / reference.height)
            let desk = CGRect(x: area.midX - reference.width * scale / 2,
                              y: area.midY - reference.height * scale / 2,
                              width: reference.width * scale, height: reference.height * scale)
            let deskInRoot = desk.offsetBy(dx: frameInRoot.minX, dy: frameInRoot.minY)
            let mapper = MissionControlDeskMapper(reference: reference, scale: scale, deskInRoot: deskInRoot)
            let windows = shown?.windows ?? []

            ZStack(alignment: .topLeading) {
                // Clicking around the desk closes, like Mission Control itself.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { actions.close() }

                deskBackground(size: desk.size)
                    .offset(x: desk.minX, y: desk.minY)

                windowLayer(windows, area: area, desk: desk, mapper: mapper)
                    .id(shown?.id)
                    .transition(.opacity)

                if windows.isEmpty {
                    emptySpace
                        .frame(width: desk.width, height: desk.height)
                        .offset(x: desk.minX, y: desk.minY)
                        .allowsHitTesting(false)
                }

                snapPreview(mapper: mapper, origin: desk.origin)

                if state.windowDrag == nil {
                    // A tab on the desk's top edge, centred: it names what the desk shows
                    // without sitting on a window's title bar.
                    spaceBadge(count: windows.count)
                        .frame(width: desk.width)
                        .offset(x: desk.minX, y: desk.minY - badgeHeight / 2)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(style.motion.ease(0.16), value: shown?.id)
            .onChange(of: state.layer) { _, _ in
                // A modifier pressed or released with the pointer still: re-resolve the target.
                guard let drag = state.windowDrag, drag.displayUUID == content.displayUUID,
                      !state.dragCancelled else { return }
                updateDrag(drag.window, live: drag.isLive, pointer: drag.pointer, grab: drag.grab,
                           previous: drag, mapper: mapper)
            }
        }
    }

    /// The desk: clicking an empty part of a *previewed* Space goes there (it is what you are
    /// looking at); on the current Space it closes.
    private func deskBackground(size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radius(18), style: .continuous)
        let goes = isPreviewing && !shownIsCurrent
        return shape
            .fill(Color.black.opacity(style.isDark ? 0.18 : 0.05))
            .overlay(shape.strokeBorder(style.hairline, lineWidth: max(0.5, style.borderWidth)))
            .overlay(shape.strokeBorder((shown?.color ?? .clear).opacity(goes ? 0.55 : 0), lineWidth: 1.5))
            .frame(width: size.width, height: size.height)
            .contentShape(shape)
            .onTapGesture {
                if goes, let shown { actions.open(shown.ref) } else { actions.close() }
            }
            .help(goes ? String(localized: "Go to “\(shown?.name ?? "")”") : "")  // l10n-ignore
            .accessibilityHidden(true)
    }

    /// The destination, drawn in the Snap module's language: dark halo, accent border, a quiet
    /// fill and the zone's name. Modifier layers also show every other zone faintly so the grid
    /// you are aiming into is visible. No animation, so it cannot blink.
    @ViewBuilder
    private func snapPreview(mapper: MissionControlDeskMapper, origin: CGPoint) -> some View {
        if let drag = state.windowDrag, drag.displayUUID == content.displayUUID, drag.inDesk {
            ZStack(alignment: .topLeading) {
                ForEach(Array(drag.zones.enumerated()), id: \.offset) { _, zone in
                    if zone.rect != drag.target?.rect {
                        let rect = mapper.local(zone.rect, origin: origin)
                        RoundedRectangle(cornerRadius: style.radius(8), style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .overlay(RoundedRectangle(cornerRadius: style.radius(8), style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .frame(width: max(1, rect.width - 6), height: max(1, rect.height - 6))
                            .offset(x: rect.minX + 3, y: rect.minY + 3)
                    }
                }
                if let target = drag.target {
                    let rect = mapper.local(target.rect, origin: origin)
                    let shape = RoundedRectangle(cornerRadius: style.radius(10), style: .continuous)
                    ZStack(alignment: .topLeading) {
                        shape.fill(style.accent.opacity(0.16))
                        shape.strokeBorder(Color.black.opacity(0.30), lineWidth: 3)
                        shape.strokeBorder(style.accent, lineWidth: 2)
                        Text(loc(target.title))
                            .font(.system(size: max(11, style.type.size(11)), weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                            .padding(10)
                    }
                    .frame(width: max(1, rect.width - 8), height: max(1, rect.height - 8))
                    .offset(x: rect.minX + 4, y: rect.minY + 4)
                }
            }
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
        }
    }

    private func windowLayer(_ windows: [WindowInfo], area: CGRect, desk: CGRect,
                             mapper: MissionControlDeskMapper) -> some View {
        let live = shownIsCurrent
        let otherSpaces = content.spaces.filter { $0.id != shown?.id }
        return ZStack(alignment: .topLeading) {
            // Front-most first from the WindowServer; paint back-to-front so the real stacking
            // shows through overlapping windows instead of a grid.
            ForEach(windows.reversed(), id: \.id) { window in
                let rect = mapper.local(window.frame, origin: CGPoint(x: desk.minX - area.minX,
                                                                      y: desk.minY - area.minY))
                let dragging = state.windowDrag?.window.id == window.id
                MissionControlWindowTile(
                    window: window,
                    isSelected: isKeyDisplay && state.focus == .desk && state.selectedWindowID == window.id,
                    isLive: live,
                    isDragging: dragging,
                    moveTargets: otherSpaces.map { ($0.id, $0.name) },
                    onFocus: {
                        guard state.windowDrag == nil else { return }
                        actions.focus(window)
                    },
                    onMove: { spaceID in actions.move(window.id, spaceID) }
                )
                .frame(width: max(30, rect.width), height: max(22, rect.height))
                .offset(x: rect.minX, y: rect.minY)
                .zIndex(dragging ? 40 : 0)
                .animation(style.motion.spring(response: 0.32), value: window.frame)
                .gesture(windowDragGesture(for: window, live: live, mapper: mapper))
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: style.radius(16), style: .continuous))
        .offset(x: area.minX, y: area.minY)
    }

    // MARK: - Dragging a window (reposition / snap / move to a Space)

    private func windowDragGesture(for window: WindowInfo, live: Bool,
                                   mapper: MissionControlDeskMapper) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard !state.dragCancelled, mapper.scale > 0 else { return }
                let previous = state.windowDrag?.window.id == window.id ? state.windowDrag : nil
                let grab: CGSize
                if let previous {
                    grab = previous.grab
                } else {
                    // First event: the press began inside this tile. Remember where, so the card
                    // hangs under the same point of the window for the whole drag.
                    let topLeft = mapper.root(window.frame.origin)
                    grab = CGSize(width: value.startLocation.x - topLeft.x,
                                  height: value.startLocation.y - topLeft.y)
                    state.clearPreview()
                    state.selectedWindowID = window.id
                    HotkeyLog.write("mission-control drag start wid=\(window.id) app=\(window.app)")
                }
                updateDrag(window, live: live, pointer: value.location, grab: grab,
                           previous: previous, mapper: mapper)
            }
            .onEnded { value in
                endDrag(window, pointer: value.location, mapper: mapper)
            }
    }

    private func updateDrag(_ window: WindowInfo, live: Bool, pointer: CGPoint, grab: CGSize,
                            previous: MissionControlWindowDrag?, mapper: MissionControlDeskMapper) {
        let cardTopLeft = CGPoint(x: pointer.x - grab.width, y: pointer.y - grab.height)
        let freeOrigin = mapper.quartz(cardTopLeft)
        let free = CGRect(origin: freeOrigin, size: window.frame.size)
        let global = CGPoint(x: content.bounds.minX + pointer.x, y: content.bounds.minY + pointer.y)
        let slot = state.slot(at: global)
        let inDesk = slot == nil && mapper.deskInRoot.insetBy(dx: -6, dy: -6).contains(pointer)
        // Read the keys themselves: a modifier held before the surface opened sends no
        // `.flagsChanged`. Publishing it keeps the footer and a still pointer in sync.
        let layer = MissionControlSnap.layer(NSEvent.modifierFlags)
        if state.layer != layer { state.layer = layer }

        var resolved: MissionControlSnap.Target?
        var zones: [MissionControlSnap.Zone] = []
        var lastCenter = previous?.lastSnapCenter
        // Only the current Space's windows can be placed: snapping a window of a previewed Space
        // would move it on a desktop nobody sees.
        if inDesk, shownIsCurrent {
            // The zone is chosen from the CENTER of the dragged outline, never its corner.
            let center = CGPoint(x: free.midX, y: free.midY)
            zones = MissionControlSnap.zones(for: layer, visible: content.snapVisible, current: window.frame,
                                             gaps: content.gaps, options: content.snapOptions)
            // Anti-flicker dead band inside a layer; a new modifier layer wins at once.
            (resolved, lastCenter) = MissionControlSnap.resolve(
                center: center, visible: content.snapVisible, current: window.frame, layer: layer,
                gaps: content.gaps, options: content.snapOptions,
                previous: previous?.target, lastChange: lastCenter)
        }

        state.windowDrag = MissionControlWindowDrag(
            window: window,
            isLive: live,
            displayUUID: content.displayUUID,
            originalFrame: previous?.originalFrame ?? window.frame,
            freeFrame: free,
            pointer: pointer,
            pointerGlobal: global,
            grab: grab,
            slot: slot,
            inDesk: inDesk,
            target: resolved,
            zones: zones,
            lastSnapCenter: lastCenter
        )
        if state.dropTarget != slot { state.dropTarget = slot }
    }

    private func endDrag(_ window: WindowInfo, pointer: CGPoint, mapper: MissionControlDeskMapper) {
        let drag = state.windowDrag?.window.id == window.id ? state.windowDrag : nil
        let cancelled = state.dragCancelled
        state.windowDrag = nil
        state.dropTarget = nil
        state.dragCancelled = false
        guard !cancelled, let drag else { return }

        // A Space or "+" tile of any display first: that drop means "move this window there",
        // never a reposition.
        let global = CGPoint(x: content.bounds.minX + pointer.x, y: content.bounds.minY + pointer.y)
        let slot = state.slot(at: global)
        HotkeyLog.write("mission-control drag end wid=\(window.id) pointer=\(pointer) slot=\(String(describing: slot)) inDesk=\(drag.inDesk) shownCurrent=\(shownIsCurrent) target=\(drag.target?.title ?? "nil")")
        switch slot {
        case .space(let id):
            state.selectedWindowID = window.id
            actions.move(window.id, id)
            return
        case .add(let display):
            actions.create(display, window.id)
            return
        case nil:
            break
        }

        // Outside the shown Space's desk: nothing happens. This is what keeps a mis-aimed drag
        // from silently moving a window somewhere else.
        guard mapper.deskInRoot.insetBy(dx: -6, dy: -6).contains(pointer) else {
            HotkeyLog.write("mission-control drag ended outside the desk: nothing applied wid=\(window.id)")
            return
        }
        guard shownIsCurrent else {
            let name = shown?.name ?? String(localized: "that Space")
            state.say(String(localized: "Open “\(name)” to rearrange its windows."))
            return
        }
        let target = drag.target?.rect ?? SnapGeometry.keepInside(drag.freeFrame, content.snapVisible)
        actions.reposition(window, target, drag.target?.title)
    }

    // MARK: - Floating card

    /// The card that follows the pointer while a window is dragged — on whichever display the
    /// pointer is, so a drag onto another screen's bar keeps its "you are holding this" cue.
    @ViewBuilder
    private func dragCard(in size: CGSize) -> some View {
        if let drag = state.windowDrag, content.bounds.contains(drag.pointerGlobal) {
            let pointer = CGPoint(x: drag.pointerGlobal.x - content.bounds.minX,
                                  y: drag.pointerGlobal.y - content.bounds.minY)
            let width = min(240, max(150, size.width * 0.14))
            let aspect = max(0.45, min(1.7, drag.window.frame.height / max(drag.window.frame.width, 1)))
            let height = (width * aspect).rounded()
            let x = min(max(8, pointer.x + 16), max(8, size.width - width - 8))
            let y = min(max(8, pointer.y + 18), max(8, size.height - height - 8))
            MissionControlWindowSkin(window: drag.window, live: drag.isLive, compact: false)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style.accent.opacity(0.9), lineWidth: 1.5)
                )
                .overlay(alignment: .bottomTrailing) { dragBadge(drag) }
                .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
                .offset(x: x, y: y)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// "→ Desktop 3" / "+ New Space" on the card while it is over a drop slot.
    @ViewBuilder
    private func dragBadge(_ drag: MissionControlWindowDrag) -> some View {
        let text: String? = {
            switch drag.slot {
            case .space(let id): return SpacesModelLookup.name(id, in: content, state: state).map { "→ \($0)" }
            case .add: return String(localized: "+ New Space")
            case nil: return nil
            }
        }()
        if let text {
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(style.accent))
                .padding(8)
        }
    }

    // MARK: - Desk overlays

    private var emptySpace: some View {
        VStack(spacing: style.spacing(10)) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: style.type.size(30), weight: .light))
                .foregroundStyle(style.tertiaryText)
            Text(shown.map { String(localized: "No windows on “\($0.name)”") } ?? String(localized: "No windows"))
                .font(style.type.title)
                .foregroundStyle(style.secondaryText)
            Text(isPreviewing && !shownIsCurrent
                 ? String(localized: "Click here to go to this Space, or drop a window on its tile above.")
                 : String(localized: "Drag a window here from another Space’s tile, or drop one on a Space above."))
                .font(style.type.body)
                .foregroundStyle(style.tertiaryText)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, style.spacing(24))
        .padding(.vertical, style.spacing(18))
        .labelPlate(style, in: RoundedRectangle(cornerRadius: style.radius(14), style: .continuous))
        .legible(style)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var badgeHeight: CGFloat { max(24, style.type.size(11) + 13) }

    private func spaceBadge(count: Int) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(shown?.color ?? Store.palette[0])
                .frame(width: 7, height: 7)
            Text(shown?.name ?? "—")
                .font(style.type.label)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            Text(verbatim: "· " + String(localized: "\(count) windows"))
                .font(style.type.caption)
                .foregroundStyle(style.secondaryText)
            if isPreviewing && !shownIsCurrent {
                Text("PREVIEW")
                    .font(style.type.micro)
                    .foregroundStyle(style.secondaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(style.controlFill))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: badgeHeight)
        .background(Capsule().fill(style.isDark ? Color(white: 0.13) : Color(white: 0.94)))
        .overlay(Capsule().strokeBorder(style.hairline, lineWidth: 1))
        .legible(style)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            ThemedHairline(style: style)
            HStack(spacing: 14) {
                footerStatus
                    .frame(maxWidth: .infinity, alignment: .leading)
                keyHints
            }
            .legible(style)
            .padding(.horizontal, style.inset)
            .frame(height: max(44, style.type.size(10) + 32))
            .padding(.bottom, style.screen.safeArea.bottom)
        }
        .labelPlate(style, in: Rectangle())
        .contentShape(Rectangle())
        .onTapGesture { actions.close() }
        .onHover { if $0 { state.clearPreview() } }
    }

    @ViewBuilder
    private var footerStatus: some View {
        if let drag = state.windowDrag, drag.displayUUID == content.displayUUID {
            statusLine(icon: dragIcon(drag), text: dragHint(drag), tint: style.primaryText)
        } else if let id = lifecycle.confirming, let space = content.space(id) {
            removalStrip(space)
        } else if let message = state.message {
            statusLine(icon: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle",
                       text: message.text,
                       tint: message.isError ? Color(red: 1, green: 0.62, blue: 0.52) : style.primaryText)
        } else {
            Text(summary)
                .font(style.type.caption)
                .foregroundStyle(style.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Wraps to a second line rather than cutting a Space name or a message short (Portuguese
    /// runs a third longer); the footer is tall enough for two caption lines.
    private func statusLine(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: style.type.size(11), weight: .semibold))
            Text(text)
                .font(style.type.caption)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }

    /// "Remove “Desktop 3”? Its 4 windows move to Desktop 2." with the two buttons — readable at
    /// any tile size, where a confirmation squeezed onto a 70 pt tile would not be.
    private func removalStrip(_ space: MissionControlContent.Space) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "trash")
                .font(.system(size: style.type.size(11), weight: .semibold))
                .foregroundStyle(Color(red: 1, green: 0.5, blue: 0.45))
            Text("Remove “\(space.name)”?")
                .font(style.type.label)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            if let detail = content.removalDetail {
                Text(detail)
                    .font(style.type.caption)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
            }
            SoftButton(title: "Cancel") { actions.cancelRemove() }
            SoftButton(title: "Remove", prominent: true) { actions.confirmRemove(space.ref) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var keyHints: some View {
        let hints: [(String, String)] = state.focus == .desk && isKeyDisplay
            ? [("←→↑↓", "window"), ("↵", "focus"), ("tab", "Spaces"), ("esc", "close")]
            : [("←/→", "Space"), ("↓", "windows"), ("↵", "open"), ("⌘N", "new"), ("⌘⌫", "remove"), ("esc", "close")]
        // No `.fixedSize` around it: a fixed ViewThatFits is proposed no width, so it always took
        // the full row and squeezed the status line beside it to "…". It shares the footer with
        // the status line and drops hints when its share is too narrow.
        ViewThatFits(in: .horizontal) {
            hintRow(hints)
            hintRow(Array(hints.suffix(3)))
            hintRow(Array(hints.suffix(1)))
        }
        .accessibilityHidden(true)
    }

    private func hintRow(_ hints: [(String, String)]) -> some View {
        HStack(spacing: 14) {
            ForEach(hints, id: \.0) { keys, text in
                HStack(spacing: 6) {
                    KeyCap(text: keys)
                    Text(loc(text))
                        .font(style.type.caption)
                        .foregroundStyle(style.secondaryText)
                }
            }
        }
        .fixedSize()
    }

    private var summary: String {
        let spaces = content.spaces.count
        let windows = shown?.windows.count ?? 0
        let spaceText = String(localized: "\(spaces) Spaces")
        let windowText = String(localized: "\(windows) windows")
        let name = shown?.name ?? ""
        if isPreviewing && !shownIsCurrent {
            return String(localized: "Previewing “\(name)” · \(windowText) — click it or press ↵ to go there")
        }
        return String(localized: "\(spaceText) on this display · \(windowText) on “\(name)”")
    }

    private func dragIcon(_ drag: MissionControlWindowDrag) -> String {
        switch drag.slot {
        case .space: return "arrow.right.square"
        case .add: return "plus.square.dashed"
        case nil: break
        }
        if drag.target != nil { return "rectangle.split.2x1" }
        return drag.inDesk ? "arrow.up.left.and.arrow.down.right" : "xmark.circle"
    }

    private func dragHint(_ drag: MissionControlWindowDrag) -> String {
        switch drag.slot {
        case .space(let id):
            let name = SpacesModelLookup.name(id, in: content, state: state) ?? String(localized: "that Space")
            return String(localized: "Drop on “\(name)” to move it there · esc cancels")
        case .add:
            return String(localized: "Drop to add a Space and move it there · esc cancels")
        case nil:
            break
        }
        if !drag.inDesk { return String(localized: "Dropping here does nothing · esc cancels") }
        if !shownIsCurrent {
            let name = shown?.name ?? String(localized: "this Space")
            return String(localized: "Open “\(name)” to rearrange its windows · drop on a Space to move · esc cancels")
        }
        if let target = drag.target {
            return String(localized: "Release for \(loc(target.title)) · \(MissionControlSnap.hint(for: target.layer)) · esc cancels")
        }
        return String(localized: "Drop to place · edges snap halves, corners quarters · \(MissionControlSnap.hint(for: .edges)) · esc cancels")
    }

    // MARK: - Debug layout log

    #if DEBUG
    /// Logs the Quartz position of every drop slot so a script can drive a real pointer drag
    /// against this surface. Debug builds only, opt-in through the environment.
    private func logLayoutIfNeeded(_ frames: [MissionControlDropSlot: CGRect]) {
        guard !layoutLogged, !frames.isEmpty,
              ProcessInfo.processInfo.environment["ALTSPACE_MC_LOG_LAYOUT"] == "1" else { return }
        layoutLogged = true
        let url = URL(fileURLWithPath: "/tmp/altspace-mc-layout.log")
        var lines: [String] = []
        let origin = content.bounds.origin
        for (slot, frame) in frames {
            lines.append("mc-layout: display=\(content.displayUUID.prefix(8)) slot=\(slot) center=\(Int(origin.x + frame.midX)),\(Int(origin.y + frame.midY))")
        }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
    #endif
}

/// Names a Space id that may live on another display (a drag aimed at another screen's bar).
enum SpacesModelLookup {
    static func name(_ id: CGSSpaceID, in content: MissionControlContent, state: MissionControlState) -> String? {
        if let local = content.space(id) { return local.name }
        // Another display: only the live surface can know it; offscreen renders never get here.
        guard MissionControlSurface.shared.isVisible,
              let ref = SpacesModel.shared.spaces.first(where: { $0.id == id }) else { return nil }
        return Store.shared.name(for: ref)
    }
}

/// Maps between the desk (view points, panel root) and the screen (global Quartz).
struct MissionControlDeskMapper {
    let reference: CGRect
    let scale: CGFloat
    let deskInRoot: CGRect

    /// Quartz rect → rect relative to `origin` (a point in the same local space as the desk).
    func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
        CGRect(x: origin.x + (rect.minX - reference.minX) * scale,
               y: origin.y + (rect.minY - reference.minY) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    /// Quartz point → panel root point.
    func root(_ point: CGPoint) -> CGPoint {
        CGPoint(x: deskInRoot.minX + (point.x - reference.minX) * scale,
                y: deskInRoot.minY + (point.y - reference.minY) * scale)
    }

    /// Panel root point → Quartz point.
    func quartz(_ point: CGPoint) -> CGPoint {
        CGPoint(x: reference.minX + (point.x - deskInRoot.minX) / max(scale, 0.0001),
                y: reference.minY + (point.y - deskInRoot.minY) / max(scale, 0.0001))
    }
}
