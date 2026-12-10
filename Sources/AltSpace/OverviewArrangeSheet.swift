// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

// MARK: - Geometry (pure)

/// Sizes and rectangles of the Arrange sheet, kept out of the views so the selftest can check them.
enum OverviewArrangeGeometry {
    /// Widest the sheet gets, and its share of the panel.
    static let maxSheetWidth: CGFloat = 760
    static let panelShare: CGFloat = 0.72
    /// Smallest visible gap between two slots in a preview: Snap's real gap shrunk to a preview is
    /// often under a point, and slots that touch read as one block.
    static let minPreviewGap: CGFloat = 3

    static func sheetWidth(panelWidth: CGFloat) -> CGFloat {
        let wanted = min(maxSheetWidth, panelWidth * panelShare)
        // A narrow panel still gets a usable sheet, never wider than the panel minus a margin.
        return max(min(560, panelWidth - 32), wanted).rounded()
    }

    /// Horizontal centre of the sheet: under the card that opened it when there is room, else as
    /// close to it as the panel's margins allow; centred when the card is unknown.
    static func sheetCenterX(cardMidX: CGFloat?, sheetWidth: CGFloat, panelWidth: CGFloat, margin: CGFloat) -> CGFloat {
        let middle = panelWidth / 2
        guard let cardMidX else { return middle }
        let low = sheetWidth / 2 + margin
        let high = panelWidth - sheetWidth / 2 - margin
        guard low <= high else { return middle }
        return min(max(cardMidX, low), high)
    }

    /// One column per layout, at most three (the catalog offers two or three).
    static func columns(for count: Int) -> Int { min(3, max(1, count)) }

    /// A preview of the destination display at its real aspect ratio (the usable frame's),
    /// fitted into `maxWidth` × `maxHeight`.
    static func previewSize(visible: CGRect, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let aspect = visible.height > 0 ? min(3.6, max(0.5, visible.width / visible.height)) : Design.cardAspect
        let width = max(1, min(maxWidth, maxHeight * aspect))
        return CGSize(width: width.rounded(), height: (width / aspect).rounded())
    }

    /// Each slot of `layout` inside a preview of `size`: the frame Snap would really use on
    /// `visible` (gaps included), scaled down, with at least `minGap` between neighbours and a
    /// bezel of the same width, so the picture matches the result.
    static func previewSlots(_ layout: OverviewDockLayout, visible: CGRect, gaps: SnapGaps, size: CGSize,
                             minGap: CGFloat = minPreviewGap) -> [CGRect] {
        guard visible.width > 0, visible.height > 0, size.width > minGap * 2, size.height > minGap * 2 else {
            return layout.slots.map { _ in .zero }
        }
        let box = CGRect(origin: .zero, size: size).insetBy(dx: minGap / 2, dy: minGap / 2)
        let sx = box.width / visible.width
        let sy = box.height / visible.height
        let scaledInner = layout.floats ? minGap : gaps.inner * min(sx, sy)
        let extra = max(0, (minGap - scaledInner) / 2)
        return layout.slots.map { unit in
            let frame = OverviewDockLayouts.frame(for: unit, floats: layout.floats, visible: visible, gaps: gaps)
            let scaled = CGRect(x: box.minX + (frame.minX - visible.minX) * sx, y: box.minY + (frame.minY - visible.minY) * sy,
                                width: frame.width * sx, height: frame.height * sy)
            let inset = scaled.insetBy(dx: extra, dy: extra)
            return inset.width > 1 && inset.height > 1 ? inset : scaled
        }
    }

    /// The layout the windows already sit in, if any: every slot's real frame has a window within
    /// `tolerance` on each edge (any window, since the slot order may differ from the dock's).
    static func currentLayoutID(_ options: [OverviewDockLayout], frames: [CGRect], visible: CGRect, gaps: SnapGaps,
                                tolerance: CGFloat = 12) -> String? {
        options.first { option in
            guard option.slots.count == frames.count else { return false }
            var unused = frames
            for slot in option.slots {
                let target = OverviewDockLayouts.frame(for: slot, floats: option.floats, visible: visible, gaps: gaps)
                guard let match = unused.firstIndex(where: { close($0, target, tolerance) }) else { return false }
                unused.remove(at: match)
            }
            return true
        }?.id
    }

    private static func close(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }
}

/// Arrow-key focus in the layout gallery (pure, for the selftest).
enum OverviewArrangeFocus {
    enum Move { case left, right, up, down, next, previous }

    /// The first arrow press focuses the first layout; after that arrows walk the grid and stop at
    /// its edges (Tab wraps). A shorter last row: ↓ lands on its last item.
    static func moved(_ current: Int?, _ move: Move, count: Int, columns: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return 0 }
        let columns = max(1, columns)
        switch move {
        case .left: return max(0, current - 1)
        case .right: return min(count - 1, current + 1)
        case .next: return (current + 1) % count
        case .previous: return (current - 1 + count) % count
        case .up: return current - columns >= 0 ? current - columns : current
        case .down:
            if current + columns < count { return current + columns }
            let lastRowStart = (count - 1) / columns * columns
            return current < lastRowStart ? count - 1 : current
        }
    }
}

// MARK: - Keys

/// Keys while the Arrange sheet is open: it is modal, so nothing reaches the overview behind it.
/// ←→↑↓ move the focus, Tab steps, 1…9 pick, Return applies the focused layout, Esc closes.
enum OverviewArrangeKeys {
    static func handle(_ event: NSEvent) -> Bool {
        let ui = OverviewDockUI.shared
        // Menu-style shortcuts (⌘Q, ⌘W…) keep their meaning.
        if event.modifierFlags.contains(.command) { return false }
        guard let target = ui.target() else {
            ui.close()
            return true
        }
        if event.keyCode == 53 { // esc
            ui.close()
            return true
        }
        let count = target.options.count
        let columns = OverviewArrangeGeometry.columns(for: count)
        func focus(_ move: OverviewArrangeFocus.Move) {
            let next = OverviewArrangeFocus.moved(ui.focused, move, count: count, columns: columns)
            withAnimation(AppearanceStore.shared.motion.ease(0.1)) { ui.focused = next }
        }
        switch event.keyCode {
        case 123: focus(.left)
        case 124: focus(.right)
        case 125: focus(.down)
        case 126: focus(.up)
        case 48: focus(event.modifierFlags.contains(.shift) ? .previous : .next)
        case 36, 76: ui.activateFocused(in: target)
        default:
            if let number = OverviewKeyboard.digitKeys[event.keyCode], number <= count {
                ui.focused = number - 1
                ui.activate(target.options[number - 1], in: target)
            }
        }
        return true
    }
}

// MARK: - Card anchors

/// Each desktop card's bounds, so the sheet can open next to (and grow out of) the card that
/// asked for it.
struct OverviewCardBoundsKey: PreferenceKey {
    static let defaultValue: [CGSSpaceID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [CGSSpaceID: Anchor<CGRect>], nextValue: () -> [CGSSpaceID: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

// MARK: - Layer

/// Drawn over the whole overview panel of the desktop's display: a scrim and the Arrange sheet.
/// A sheet rather than something inside the card: the card is too small for previews at the
/// display's real shape, and its own windows showing through made the picker unreadable. In the
/// overview rather than an `NSPopover`: the overview sits at the screen-saver level, and a
/// popover window would open underneath it.
///
/// The grid underneath is not touched while the sheet is open, so nothing reflows.
struct OverviewArrangeLayer: View {
    /// The panel's display; nil for a panel that shows every display.
    let displayUUID: String?
    let cardAnchors: [CGSSpaceID: Anchor<CGRect>]

    @ObservedObject private var ui = OverviewDockUI.shared
    @SurfaceTokens(.overview) private var style

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let id = ui.arranging, let context = ui.context, belongsHere(id) {
                    scrim
                        .transition(.opacity)
                    sheet(id: id, context: context, proxy: proxy)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(ui.arranging != nil)
    }

    private func belongsHere(_ id: CGSSpaceID) -> Bool {
        guard let displayUUID else { return true }
        return SpacesModel.shared.spaces.first { $0.id == id }?.displayUUID == displayUUID
    }

    private var scrim: some View {
        Rectangle()
            .fill(style.scrimColor.opacity(style.isDark ? 0.5 : 0.38))
            .contentShape(Rectangle())
            .onTapGesture { OverviewDockUI.shared.close() }
            // A drag let go outside the sheet must not fall through to a card ("move here").
            .onDrop(of: [OverviewDragPayload.contentType], isTargeted: nil) { _ in false }
            .accessibilityLabel("Close Arrange")
            .accessibilityAddTraits(.isButton)
    }

    private func sheet(id: CGSSpaceID, context: OverviewDockUI.Context, proxy: GeometryProxy) -> some View {
        let panel = proxy.size
        let margin = max(24, style.spacing(28))
        let width = OverviewArrangeGeometry.sheetWidth(panelWidth: panel.width)
        let card = cardAnchors[id].map { proxy[$0] }
        let center = CGPoint(x: OverviewArrangeGeometry.sheetCenterX(cardMidX: card?.midX, sheetWidth: width,
                                                                     panelWidth: panel.width, margin: margin),
                             y: panel.height / 2)
        // Grows out of the card: starts a little towards it, slightly small, transparent.
        var toward = CGSize.zero
        if let card {
            let dx = card.midX - center.x, dy = card.midY - center.y
            let length = max(1, (dx * dx + dy * dy).squareRoot())
            toward = CGSize(width: dx / length * 28, height: dy / length * 28)
        }
        let animated = !style.motion.reduceMotion && WindowDragMotion.isEnabled
        return OverviewArrangeSheet(context: context, width: width, maxHeight: panel.height - margin * 2)
            .position(center)
            .transition(animated ? .modifier(active: ArrangeSheetEnter(progress: 0, toward: toward),
                                             identity: ArrangeSheetEnter(progress: 1, toward: toward))
                                 : .opacity)
    }
}

/// The sheet's enter/exit: scale 0.96 → 1, a short slide from the card, and a fade.
private struct ArrangeSheetEnter: ViewModifier {
    let progress: CGFloat
    let toward: CGSize

    func body(content: Content) -> some View {
        content
            .scaleEffect(0.96 + 0.04 * progress)
            .offset(x: toward.width * (1 - progress), y: toward.height * (1 - progress))
            .opacity(Double(progress))
    }
}

// MARK: - Sheet

private struct OverviewArrangeSheet: View {
    let context: OverviewDockUI.Context
    let width: CGFloat
    let maxHeight: CGFloat

    @ObservedObject private var ui = OverviewDockUI.shared
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var placement = WindowLanding.shared
    /// "Turn On Snap" flips this; the sheet swaps its empty state for the gallery at once.
    @ObservedObject private var modules = WindowModules.shared
    @SurfaceTokens(.overview) private var style

    private let padding: CGFloat = 20
    private let sectionGap: CGFloat = 18

    var body: some View {
        let radius = min(18, max(14, style.panelRadius - 4))
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let shadow = style.shadow(2)
        Group {
            if let target = ui.target(model: model) {
                content(target)
            } else {
                // The desktop went away while the sheet was open.
                Color.clear.frame(height: 1).onAppear { ui.close() }
            }
        }
        .padding(padding)
        .frame(width: width)
        // Hug the content: the gallery already sizes its previews to fit `maxHeight`, and the
        // panel's full-height proposal would otherwise leave an empty slab above the header.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: maxHeight)
        .background(ArrangeSheetBackground(style: style).clipShape(shape))
        .overlay(shape.strokeBorder(style.border, lineWidth: max(0.5, style.borderWidth)))
        .shadow(color: shadow.color, radius: shadow.radius * 1.6, y: shadow.y * 1.5)
        // Clicks inside the sheet never reach the scrim (which closes it), drops that miss a
        // slot or the strip do nothing.
        .contentShape(shape)
        .onTapGesture {}
        .onDrop(of: [OverviewDragPayload.contentType], isTargeted: nil) { _ in false }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private func content(_ target: OverviewDockUI.Target) -> some View {
        let name = Store.shared.name(for: target.space)
        VStack(alignment: .leading, spacing: sectionGap) {
            header(target, name: name)
            ThemedHairline(style: style)
            if let unavailable = target.unavailable {
                ArrangeEmptyState(kind: unavailable)
            } else {
                strip(target)
                gallery(target)
                if !target.isCurrent { footer(target, name: name) }
            }
        }
        .accessibilityLabel("Arrange \(name)")
    }

    // MARK: Header

    private func header(_ target: OverviewDockUI.Target, name: String) -> some View {
        let count = target.windows.count
        let windowsText = String(localized: "\(count) windows")
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
                    .fill(style.accent.opacity(0.18))
                Image(systemName: "rectangle.split.2x2")
                    .font(.system(size: style.type.size(15), weight: .semibold))
                    .foregroundStyle(style.accent)
            }
            .frame(width: style.type.size(34), height: style.type.size(34))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Arrange \(name)")
                    .font(style.type.headline)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                Text(verbatim: "\(windowsText) · \(context.displayName)")
                    .font(style.type.label)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                if !target.isCurrent, target.unavailable == nil {
                    Label("This desktop isn’t on screen — choose when to arrange it", systemImage: "eye.slash")
                        .font(style.type.label)
                        .foregroundStyle(style.secondaryText)
                        .labelStyle(ArrangeAccentIconLabel(style: style))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.top, 3)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                ArrangeKeyCap(text: "esc", style: style)
                    .accessibilityHidden(true)
                ArrangeCloseButton(style: style)
            }
        }
    }

    // MARK: Window order strip

    private func strip(_ target: OverviewDockUI.Target) -> some View {
        let inner = width - padding * 2
        let spacing: CGFloat = 8
        let count = CGFloat(max(1, target.windows.count))
        let itemWidth = min(style.type.size(104), max(40, (inner - spacing * (count - 1)) / count)).rounded(.down)
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Window Order") {
                Text("Drag to reorder · drop an icon on a slot to swap")
                    .font(style.type.caption)
                    .foregroundStyle(style.tertiaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            HStack(spacing: spacing) {
                ForEach(Array(target.windows.enumerated()), id: \.element.id) { index, window in
                    ArrangeStripItem(window: window, index: index, count: target.windows.count, width: itemWidth,
                                     windows: target.windows, style: style)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Gallery

    private func gallery(_ target: OverviewDockUI.Target) -> some View {
        let options = target.options
        let inner = width - padding * 2
        let gap: CGFloat = 14
        let columns = OverviewArrangeGeometry.columns(for: options.count)
        let cell = min(style.type.size(236), (inner - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let cellPadding: CGFloat = 10
        // What the rest of the sheet needs; the previews get the remaining height, within reason.
        let chrome: CGFloat = 330 + (target.isCurrent ? 0 : 56) + style.type.size(13) * 4
        let previewHeight = min(cell * 0.75, max(56, maxHeight - chrome))
        let preview = OverviewArrangeGeometry.previewSize(visible: context.visible, maxWidth: cell - cellPadding * 2,
                                                          maxHeight: previewHeight)
        let current = OverviewArrangeGeometry.currentLayoutID(options, frames: target.windows.map(\.frame),
                                                              visible: context.visible, gaps: context.gaps)
        let pending = placement.pendingLayout(for: target.space.id)
        let rows = stride(from: 0, to: options.count, by: columns).map { Array(options.indices[$0..<min($0 + columns, options.count)]) }

        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Layouts") {
                HStack(spacing: 10) {
                    keyHint(options.count > 1 ? "1–\(min(9, options.count))" : "1", "choose")
                    keyHint("←→", "move")
                    keyHint("↵", target.isCurrent ? "apply" : "select")
                }
            }
            VStack(spacing: gap) {
                ForEach(rows, id: \.first) { row in
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(row, id: \.self) { index in
                            let layout = options[index]
                            ArrangeOption(layout: layout, index: index, target: target, width: cell, padding: cellPadding,
                                          preview: preview,
                                          slots: OverviewArrangeGeometry.previewSlots(layout, visible: context.visible,
                                                                                      gaps: context.gaps, size: preview),
                                          isFocused: ui.focused == index, isChosen: ui.chosen == layout.id,
                                          isCurrentLayout: current == layout.id, isPending: pending?.layoutID == layout.id,
                                          style: style)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Footer (desktop not on screen)

    private func footer(_ target: OverviewDockUI.Target, name: String) -> some View {
        let chosen = ui.chosenLayout(in: target)
        let pending = placement.pendingLayout(for: target.space.id)
        return HStack(spacing: 10) {
            if let pending {
                HStack(spacing: 6) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: style.type.size(10), weight: .semibold))
                        .foregroundStyle(style.accent)
                    Text("\(pending.title) on open")
                        .font(style.type.label)
                        .foregroundStyle(style.secondaryText)
                        .lineLimit(1)
                    ArrangeTextButton(title: "Cancel scheduled layout", style: style) {
                        WindowLanding.shared.cancelLayout(for: target.space.id)
                    }
                    .help("Don’t apply \(pending.title) when \(name) opens")
                }
            } else {
                Text(chosen.map { String(localized: "\($0.title) selected") } ?? String(localized: "Choose a layout first"))
                    .font(style.type.label)
                    .foregroundStyle(style.tertiaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {
                actions(target, name: name, enabled: chosen != nil, later: "Arrange When I Open It", go: "Go There & Arrange")
                actions(target, name: name, enabled: chosen != nil, later: "On Open", go: "Go & Arrange")
            }
        }
        .padding(.top, 2)
    }

    private func actions(_ target: OverviewDockUI.Target, name: String, enabled: Bool, later: String, go: String) -> some View {
        HStack(spacing: 8) {
            ArrangeActionButton(title: later, systemImage: "clock", prominent: false, enabled: enabled, style: style) {
                OverviewDockUI.shared.arrangeOnOpen(in: target)
            }
            .help("Arrange it the next time \(name) is on screen")
            ArrangeActionButton(title: go, systemImage: "arrow.right", prominent: true, enabled: enabled, style: style) {
                OverviewDockUI.shared.goThere(in: target)
            }
            .help("Switch to \(name) and arrange it")
        }
        .fixedSize()
    }

    // MARK: Pieces

    private func sectionTitle<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(loc(title))
                .font(style.type.caps)
                .foregroundStyle(style.tertiaryText)
                .textCase(.uppercase)
                .tracking(0.4)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func keyHint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            ArrangeKeyCap(text: keys, style: style)
            Text(loc(text))
                .font(style.type.caption)
                .foregroundStyle(style.tertiaryText)
        }
        .accessibilityHidden(true)
    }
}

/// The sheet's own surface: a frost of the overview under it plus the theme's solid sheet colour,
/// mostly opaque, so text keeps real contrast whatever the cards behind it show. The panel's
/// `ThemedSurfaceBackground` blurs *behind the window* (the wallpaper); here the blur is within
/// the window, so the overview reads as blurred content rather than a hole to the desktop.
private struct ArrangeSheetBackground: View {
    let style: SurfaceStyle
    @Environment(\.appearanceSimulatesMaterial) private var simulate

    var body: some View {
        ZStack {
            if style.isOpaqueFallback {
                style.opaqueBackground
            } else {
                if !simulate {
                    VisualEffect(material: style.nsMaterial, blending: .withinWindow, appearance: style.nsAppearance)
                }
                style.opaqueBackground.opacity(style.increasedContrast ? 0.96 : 0.86)
                // The theme's accent, faintly, so the sheet belongs to the panel it sits on.
                RadialGradient(colors: [style.accent.opacity(0.10), .clear], center: .topLeading,
                               startRadius: 10, endRadius: 520)
                LinearGradient(colors: [style.foreground.opacity(0.05), .clear], startPoint: .top, endPoint: .center)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Window strip item

/// One window in the strip, in slot order: icon with its slot number, a short title under it, the
/// full name on hover. Dragged along the strip it changes its slot; dropped on a preview slot it
/// swaps with the window there.
private struct ArrangeStripItem: View {
    let window: WindowInfo
    let index: Int
    let count: Int
    let width: CGFloat
    /// Slot order, for the reorder.
    let windows: [WindowInfo]
    let style: SurfaceStyle

    @State private var hovering = false

    var body: some View {
        let icon = min(style.scaled(30), width - 12)
        let showsTitle = width >= 56
        VStack(spacing: 5) {
            Image(nsImage: SwitcherIcons.icon(for: window.pid))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: icon, height: icon)
                .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                .overlay(alignment: .topLeading) {
                    ArrangeSlotNumber(number: index + 1, style: style)
                        .offset(x: -5, y: -4)
                }
            if showsTitle {
                Text(Self.shortTitle(window))
                    .font(style.type.caption)
                    .foregroundStyle(hovering ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: width - 8)
            }
        }
        .padding(.vertical, 7)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
            .fill(hovering ? style.selectedFill : style.controlFill))
        .overlay(RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous)
            .strokeBorder(style.hairline, lineWidth: 1))
        .overlay(alignment: Self.tooltipAlignment(index: index, of: count)) {
            if hovering {
                OverviewDockTooltip(text: OverviewDockIcon.label(for: window), style: style)
                    .offset(y: -(OverviewDockTooltip.height(style) + 6))
                    .transition(.opacity)
            }
        }
        .zIndex(hovering ? 1 : 0)
        .contentShape(RoundedRectangle(cornerRadius: style.controlRadius, style: .continuous))
        .onHover { hovering = $0 }
        .onDrag {
            OverviewDockUI.shared.stripDragging = window.id
            return OverviewDragPayload.provider(for: OverviewDragPayload.string(for: window))
        }
        .onDrop(of: [OverviewDragPayload.contentType], delegate: ArrangeStripDrop(index: index, windows: windows))
        .animation(style.motion.ease(0.12), value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Slot \(index + 1): \(OverviewDockIcon.label(for: window))")
        .accessibilityHint("Drag along the strip to change its slot, or onto a layout's slot to swap.")
        .accessibilityAction(named: "Move earlier") { move(by: -1) }
        .accessibilityAction(named: "Move later") { move(by: 1) }
    }

    private func move(by delta: Int) {
        OverviewDockUI.shared.move(window.id, toIndex: index + delta, windows: windows)
    }

    static func shortTitle(_ window: WindowInfo) -> String {
        window.title.isEmpty ? window.app : window.title
    }

    /// First items open their label to the right, last ones to the left, so it stays in the sheet.
    private static func tooltipAlignment(index: Int, of count: Int) -> Alignment {
        OverviewSpaceDock.tooltipAlignment(index: index, of: count)
    }
}

/// Live reorder: the dragged item takes each position it passes over.
private struct ArrangeStripDrop: DropDelegate {
    let index: Int
    let windows: [WindowInfo]

    func validateDrop(info: DropInfo) -> Bool {
        OverviewDockUI.shared.stripDragging != nil && info.hasItemsConforming(to: [OverviewDragPayload.contentType])
    }

    func dropEntered(info: DropInfo) {
        guard let id = OverviewDockUI.shared.stripDragging else { return }
        OverviewDockUI.shared.move(id, toIndex: index, windows: windows)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        OverviewDockUI.shared.stripDragging = nil
        return true
    }
}

// MARK: - Layout option

private struct ArrangeOption: View {
    let layout: OverviewDockLayout
    let index: Int
    let target: OverviewDockUI.Target
    let width: CGFloat
    let padding: CGFloat
    let preview: CGSize
    /// Slot rectangles inside the preview, slot order.
    let slots: [CGRect]
    let isFocused: Bool
    /// Picked on a desktop that is not on screen, waiting for the footer's actions.
    let isChosen: Bool
    /// The windows already sit in this layout.
    let isCurrentLayout: Bool
    /// Scheduled with "Arrange When I Open It".
    let isPending: Bool
    let style: SurfaceStyle

    @State private var hovering = false

    var body: some View {
        let radius = style.controlRadius + 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let lit = hovering || isChosen || isFocused
        // A lift by scale, not by offset: an offset moves the hover area away from a pointer
        // resting on the bottom edge, and the option would flicker in and out of hover.
        let lift = hovering ? style.motion.scale(1.02) : 1
        Button {
            OverviewDockUI.shared.activate(layout, in: target)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                screen(lit: lit)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 6) {
                    if index < 9 { ArrangeKeyCap(text: "\(index + 1)", style: style, highlighted: isFocused) }
                    Text(layout.title)
                        .font(style.type.emphasis)
                        .foregroundStyle(lit ? style.primaryText : style.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if isChosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: style.type.size(13), weight: .semibold))
                            .foregroundStyle(style.accent)
                    } else if isCurrentLayout {
                        ArrangeBadge(text: "Current", systemImage: nil, style: style)
                    } else if isPending {
                        ArrangeBadge(text: "On open", systemImage: "clock.fill", style: style)
                    }
                }
            }
            .padding(padding)
            .frame(width: width)
            .background(shape.fill(isChosen ? style.accent.opacity(0.16) : (hovering ? style.selectedFill : style.controlFill)))
            .overlay(shape.strokeBorder(isChosen || isFocused ? style.accent : (hovering ? style.accent.opacity(0.6) : style.hairline),
                                        lineWidth: isFocused ? 2 : (isChosen || hovering ? 1.5 : 1)))
            // Keyboard focus: a second ring outside, so it reads apart from hover and selection.
            .overlay(
                RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
                    .strokeBorder(style.accent.opacity(0.45), lineWidth: 3)
                    .padding(-5)
                    .opacity(isFocused ? 1 : 0)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .scaleEffect(lift)
        .shadow(color: hovering ? style.shadow(2).color.opacity(0.6) : .clear, radius: hovering ? 10 : 0, y: hovering ? 5 : 0)
        .onHover { hovering = $0 }
        .animation(style.motion.spring(response: 0.22) ?? style.motion.ease(0.1), value: hovering)
        .animation(style.motion.ease(0.12), value: isFocused)
        .animation(style.motion.ease(0.12), value: isChosen)
        .accessibilityLabel("\(layout.title) layout")
        .accessibilityValue(isCurrentLayout ? String(localized: "Current") : (isPending ? String(localized: "Applies on open") : ""))
        .accessibilityHint(target.isCurrent ? String(localized: "Arranges the windows now")
                                            : String(localized: "Selects it; then choose when to arrange"))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// The display in miniature, at its real shape, with a slot per window.
    private func screen(lit: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(8, max(4, preview.width * 0.03)), style: .continuous)
        return ZStack(alignment: .topLeading) {
            shape.fill(style.foreground.opacity(lit ? 0.09 : 0.06))
            ForEach(Array(slots.enumerated()), id: \.offset) { slot, rect in
                ArrangeSlot(index: slot, window: target.windows.indices.contains(slot) ? target.windows[slot] : nil,
                            space: target.space, windows: target.windows, frame: rect, lit: lit, style: style)
            }
        }
        .frame(width: preview.width, height: preview.height)
        .overlay(shape.strokeBorder(style.hairline, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            if isCurrentLayout {
                Circle().fill(style.accent).frame(width: 6, height: 6).padding(6)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One slot of a preview: the icon of the window that lands there (and its title when the slot
/// is big enough), its slot number, and a drop target that swaps windows between slots.
private struct ArrangeSlot: View {
    let index: Int
    let window: WindowInfo?
    let space: SpaceRef
    let windows: [WindowInfo]
    let frame: CGRect
    let lit: Bool
    let style: SurfaceStyle

    @State private var targeted = false

    var body: some View {
        let side = min(frame.width, frame.height)
        let icon = min(style.scaled(28), max(10, side * 0.42))
        let showsTitle = frame.width >= 96 && frame.height >= 58
        let radius = min(5, max(2, side * 0.08))
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(targeted ? style.accent.opacity(0.5) : style.foreground.opacity(lit ? 0.2 : 0.14))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(targeted ? style.accent : style.foreground.opacity(0.1), lineWidth: targeted ? 1.5 : 0.5))
            .overlay {
                if let window, frame.width >= 12, frame.height >= 12 {
                    VStack(spacing: 3) {
                        Image(nsImage: SwitcherIcons.icon(for: window.pid))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: icon, height: icon)
                        if showsTitle {
                            Text(ArrangeStripItem.shortTitle(window))
                                .font(style.type.caption)
                                .foregroundStyle(style.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: frame.width - 10)
                        }
                    }
                    .id(window.id)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if frame.width >= 34, frame.height >= 28 {
                    ArrangeSlotNumber(number: index + 1, style: style, compact: true)
                        .padding(3)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .onDrop(of: [OverviewDragPayload.contentType], isTargeted: $targeted) { providers in
                guard let provider = providers.first else { return false }
                OverviewDockUI.shared.stripDragging = nil
                _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                    guard let data, let string = OverviewDragPayload.string(from: data),
                          let id = OverviewDragPayload.windowID(from: string) else { return }
                    DispatchQueue.main.async {
                        if !OverviewDockUI.shared.assign(id, toSlot: index, windows: windows) {
                            OverviewFeedback.shared.show(String(localized: "Only windows of \(Store.shared.name(for: space)) can take a slot here."))
                        }
                    }
                }
                return true
            }
            .animation(style.motion.ease(0.12), value: targeted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(window.map { String(localized: "Slot \(index + 1): \(OverviewDockIcon.label(for: $0))") }
                                ?? String(localized: "Slot \(index + 1)"))
    }
}

// MARK: - Empty state

/// Snap off, no Accessibility, full screen, too many windows: one line on why, and the one
/// thing that fixes it when AltSpace can do it from here.
private struct ArrangeEmptyState: View {
    let kind: OverviewDockArranger.Unavailable
    @SurfaceTokens(.overview) private var style

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(style.controlFill)
                Image(systemName: kind.symbol)
                    .font(.system(size: style.type.size(20), weight: .medium))
                    .foregroundStyle(style.tertiaryText)
            }
            .frame(width: style.type.size(52), height: style.type.size(52))
            .accessibilityHidden(true)
            Text(kind.title)
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
            Text(kind.detail)
                .font(style.type.body)
                .foregroundStyle(style.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)
            switch kind {
            case .snapOff:
                ArrangeActionButton(title: "Turn On Snap", systemImage: "power", prominent: true, enabled: true, style: style) {
                    WindowModules.shared.setSnap(true)
                    // Refused while Rectangle runs (`setSnap` keeps it off): say why.
                    if !SnapModule.isEnabled {
                        OverviewFeedback.shared.show(String(localized: "Quit Rectangle first — Snap can’t run beside it."))
                    }
                }
                .padding(.top, 4)
            case .noAccessibility:
                ArrangeActionButton(title: "Grant Access", systemImage: "lock.open", prominent: true, enabled: true, style: style) {
                    Permissions.shared.requestAccessibility()
                    OverviewDockUI.shared.refreshContext()
                }
                .padding(.top, 4)
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Small controls

private struct ArrangeCloseButton: View {
    let style: SurfaceStyle
    @State private var hovering = false

    var body: some View {
        Button {
            OverviewDockUI.shared.close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: style.type.size(11), weight: .bold))
                .foregroundStyle(hovering ? style.primaryText : style.secondaryText)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? style.selectedFill : style.controlFill))
                .overlay(Circle().strokeBorder(style.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(style.motion.ease(0.1), value: hovering)
        .help("Close (⎋)")
        .accessibilityLabel("Close")
    }
}

/// A themed pill: prominent = the accent, otherwise the control fill. `SoftButton` keeps fixed
/// system colours and type, which ignore the theme and its text size.
private struct ArrangeActionButton: View {
    let title: String
    let systemImage: String
    let prominent: Bool
    let enabled: Bool
    let style: SurfaceStyle
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let lit = hovering && enabled
        Button(action: action) {
            Label(loc(title), systemImage: systemImage)
                .font(style.type.emphasis)
                .foregroundStyle(prominent ? style.primaryText : style.secondaryText)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: max(30, style.type.size(13) + 16))
                .background(Capsule().fill(prominent ? style.accent.opacity(lit ? 0.62 : 0.48)
                                                     : (lit ? style.selectedFill : style.controlFill)))
                .overlay(Capsule().strokeBorder(prominent ? style.accent : style.hairline, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
        .onHover { hovering = $0 }
        .animation(style.motion.ease(0.1), value: hovering)
        .animation(style.motion.ease(0.12), value: enabled)
    }
}

private struct ArrangeTextButton: View {
    let title: String
    let style: SurfaceStyle
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(loc(title))
                .font(style.type.label)
                .foregroundStyle(style.accent)
                .underline(hovering)
                .lineLimit(1)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A key cap at the theme's text size (`KeyCap` uses the fixed type scale).
private struct ArrangeKeyCap: View {
    let text: String
    let style: SurfaceStyle
    var highlighted = false

    var body: some View {
        Text(text)
            .font(style.type.key)
            .foregroundStyle(highlighted ? style.primaryText : style.secondaryText)
            .padding(.horizontal, 5)
            .frame(minWidth: style.type.size(18), minHeight: style.type.size(18))
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(highlighted ? style.accent.opacity(0.35) : style.controlFill))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(highlighted ? style.accent : style.hairline, lineWidth: 1))
    }
}

/// The small round slot number on strip icons and preview slots, so the mapping is obvious.
private struct ArrangeSlotNumber: View {
    let number: Int
    let style: SurfaceStyle
    var compact = false

    var body: some View {
        let side = style.type.size(compact ? 13 : 15)
        Text("\(number)")
            .font(.system(size: style.type.size(compact ? 8.5 : 9.5), weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(style.primaryText)
            .frame(width: side, height: side)
            .background(Circle().fill(style.opaqueBackground.opacity(0.9)))
            .overlay(Circle().strokeBorder(style.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

private struct ArrangeBadge: View {
    let text: String
    let systemImage: String?
    let style: SurfaceStyle

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: style.type.size(8), weight: .semibold))
            }
            Text(loc(text)).font(style.type.micro)
        }
        .foregroundStyle(style.accent)
        .padding(.horizontal, 6)
        .frame(height: style.type.size(9.5) + 7)
        .background(Capsule().fill(style.accent.opacity(0.16)))
        .overlay(Capsule().strokeBorder(style.accent.opacity(0.5), lineWidth: 1))
    }
}

/// A label whose icon takes the accent, for the "not on screen" line.
private struct ArrangeAccentIconLabel: LabelStyle {
    let style: SurfaceStyle

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(style.accent)
            configuration.title
        }
    }
}
