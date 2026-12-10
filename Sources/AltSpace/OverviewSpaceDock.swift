// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

// MARK: - Metrics (pure)

/// Sizes of the dock under each desktop card. The grid reserves `height` in every cell before it
/// picks the card width (`OverviewGridLayout`), so the dock never squeezes the label row.
struct OverviewDockMetrics: Equatable {
    let icon: CGFloat
    let spacing: CGFloat
    let padding: CGFloat
    /// The glass strip itself.
    let strip: CGFloat
    /// Strip plus the gap above it: what a grid cell adds under the card.
    let height: CGFloat
    /// The "+3" pill.
    let pill: CGFloat
    /// The arrange button and the hairline before it.
    let arrange: CGFloat

    init(icon: CGFloat, spacing: CGFloat = 5, padding: CGFloat = 7) {
        self.icon = icon
        self.spacing = spacing
        self.padding = padding
        strip = icon + 10
        height = strip + 6
        pill = (icon * 1.3).rounded()
        arrange = icon + 1 + spacing
    }

    /// Icons follow the screen's size factor (laptop vs ultrawide), never the card width: a dock
    /// whose icons shrink with the grid stops being clickable at 8+ Spaces on a display.
    init(style: SurfaceStyle) {
        self.init(icon: min(28, max(18, style.scaled(20))))
    }

    /// How many icons fit in `width` (the strip's inner width) with `reserved` taken by the
    /// arrange button; the rest go behind a "+k" pill. `shown` can be 0 (only the pill).
    func fit(count: Int, width: CGFloat, reserved: CGFloat) -> (shown: Int, overflow: Int) {
        guard count > 0 else { return (0, 0) }
        let room = max(0, width - reserved)
        func needed(_ icons: Int, pill: Bool) -> CGFloat {
            let items = icons + (pill ? 1 : 0)
            return CGFloat(icons) * icon + (pill ? self.pill : 0) + CGFloat(max(0, items - 1)) * spacing
        }
        if needed(count, pill: false) <= room { return (count, 0) }
        var shown = count - 1
        while shown > 0, needed(shown, pill: true) > room { shown -= 1 }
        return (shown, count - shown)
    }
}

// MARK: - Dock

/// A small Dock under a desktop card: one icon per window on that Space (front-most first, the
/// same set the card draws), the name on hover, click to focus, drag to move it to another
/// desktop. The strip is also a drop target, and ends with the arrange button on every desktop
/// that has windows: one that is not on screen arranges when it is shown (`WindowLanding`). With
/// Snap off the button stays (dimmed) and opens the Arrange sheet on why, with "Turn On Snap".
///
/// One icon per window, not per app: the dock's order is the layout's slot order, and grouping
/// would hide which window lands where. Two windows of one app are told apart by the hover label.
struct OverviewSpaceDock: View {
    let space: SpaceRef
    let windows: [WindowInfo]
    let isCurrent: Bool
    let width: CGFloat
    let snapEnabled: Bool
    /// Shared by every dock of a panel, so an icon glides from one dock to another on a move.
    let iconNamespace: Namespace.ID

    @ObservedObject private var ui = OverviewDockUI.shared
    @ObservedObject private var placement = WindowLanding.shared
    @SurfaceTokens(.overview) private var style
    @State private var hovered: CGWindowID?
    @State private var arrangeHovered = false
    @State private var dropTargeted = false

    var body: some View {
        let metrics = OverviewDockMetrics(style: style)
        let ordered = ui.ordered(windows, for: space)
        let showsArrange = !ordered.isEmpty
        let inner = width - metrics.padding * 2
        let fit = metrics.fit(count: ordered.count, width: inner, reserved: showsArrange ? metrics.arrange + metrics.spacing : 0)
        let shown = Array(ordered.prefix(fit.shown))
        let hidden = Array(ordered.dropFirst(fit.shown))

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if !ordered.isEmpty || dropTargeted {
                HStack(spacing: metrics.spacing) {
                    if ordered.isEmpty {
                        Label("Move here", systemImage: "arrow.down.to.line")
                            .font(style.type.caption)
                            .foregroundStyle(style.primaryText)
                            .padding(.horizontal, 4)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, window in
                        OverviewDockIcon(window: window, side: metrics.icon,
                                         isHovered: hovered == window.id,
                                         tooltipAlignment: Self.tooltipAlignment(index: index, of: shown.count),
                                         namespace: window.spaceIDs.count == 1 ? iconNamespace : nil)
                            .onHover { inside in
                                if inside { hovered = window.id } else if hovered == window.id { hovered = nil }
                            }
                            .zIndex(hovered == window.id ? 1 : 0)
                    }
                    if !hidden.isEmpty {
                        overflow(hidden, metrics: metrics)
                    }
                    if showsArrange {
                        Rectangle()
                            .fill(style.hairline)
                            .frame(width: 1, height: metrics.icon * 0.7)
                        arrangeButton(metrics: metrics, count: ordered.count)
                    }
                }
                .padding(.horizontal, metrics.padding)
                .frame(height: metrics.strip)
                .background(Capsule().fill(dropTargeted ? style.accent.opacity(0.24) : style.controlFill))
                .labelPlate(style, in: Capsule())
                .glassCapsule(interactive: false)
                .overlay(Capsule().strokeBorder(dropTargeted ? style.accent : style.hairline,
                                                style: StrokeStyle(lineWidth: dropTargeted ? 1.5 : max(0.5, style.borderWidth),
                                                                   dash: dropTargeted ? [5, 4] : [])))
                .transition(.opacity)
            }
        }
        .frame(width: width, height: metrics.height)
        // The whole row under the card takes drops, not only the strip: an easier target.
        .contentShape(Rectangle())
        .modifier(OverviewSpaceDrop(space: space, isTargeted: $dropTargeted))
        .onHover { inside in
            // Like the card: hovering a desktop's dock selects that desktop.
            let model = SpacesModel.shared
            if inside, let index = model.visibleSpaces.firstIndex(of: space), model.selection != index {
                model.selection = index
            }
        }
        .animation(style.motion.ease(0.12), value: hovered)
        .animation(style.motion.ease(0.15), value: dropTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Windows on \(Store.shared.name(for: space))")
    }

    /// The first icons open their label to the right, the last ones to the left, so a long title
    /// stays inside the card's column instead of running under the neighbouring card.
    static func tooltipAlignment(index: Int, of count: Int) -> Alignment {
        guard count > 2 else { return .top }
        if index < count / 3 { return .topLeading }
        if index >= count - count / 3 { return .topTrailing }
        return .top
    }

    private func overflow(_ hidden: [WindowInfo], metrics: OverviewDockMetrics) -> some View {
        Menu {
            ForEach(hidden) { window in
                Button(OverviewDockIcon.label(for: window)) { SpacesModel.shared.focus(window) }
            }
        } label: {
            Text("+\(hidden.count)")
                .font(style.type.caption.monospacedDigit())
                .foregroundStyle(style.secondaryText)
                .frame(width: metrics.pill, height: metrics.icon * 0.8)
                .background(Capsule().fill(style.controlFill))
                .overlay(Capsule().strokeBorder(style.hairline, lineWidth: 1))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "\(hidden.count) more windows"))
    }

    private func arrangeButton(metrics: OverviewDockMetrics, count: Int) -> some View {
        let name = Store.shared.name(for: space)
        let reason = OverviewDockArranger.unavailableReason(snapEnabled: snapEnabled, isFullscreen: space.isFullscreen,
                                                            windowCount: count)
        let open = ui.arranging == space.id
        let pending = placement.pendingLayout(for: space.id)
        let tip = reason ?? pending.map { String(localized: "\($0.title) on open · click to change") }
            ?? (isCurrent ? String(localized: "Arrange windows") : String(localized: "Arrange \(name)’s windows"))
        // Opens the sheet even when arranging is unavailable: it says why, and offers the fix.
        return Button {
            ui.toggleArrange(space, windows: windows)
        } label: {
            Image(systemName: "rectangle.split.2x2")
                .font(.system(size: metrics.icon * 0.55, weight: .medium))
                .foregroundStyle(open || pending != nil ? style.accent : (reason == nil ? style.secondaryText : style.quaternaryText))
                .frame(width: metrics.icon, height: metrics.icon)
                .background(Circle().fill(open || (arrangeHovered && reason == nil) ? style.selectedFill : .clear))
                // "Layout on open" is waiting for this desktop.
                .overlay(alignment: .topTrailing) {
                    if pending != nil {
                        Circle().fill(style.accent)
                            .frame(width: max(5, metrics.icon * 0.26), height: max(5, metrics.icon * 0.26))
                            .offset(x: 1, y: -1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { arrangeHovered = $0 }
        .overlay(alignment: .topTrailing) {
            if arrangeHovered, !open {
                OverviewDockTooltip(text: tip, style: style)
                    .offset(y: -(OverviewDockTooltip.height(style) + 6))
                    .transition(.opacity)
            }
        }
        .zIndex(arrangeHovered ? 1 : 0)
        .animation(style.motion.ease(0.12), value: arrangeHovered)
        .accessibilityLabel("Arrange \(name)")
        .accessibilityHint(reason ?? (pending.map { String(localized: "\($0.title) applies when \(name) opens") }
                                      ?? String(localized: "Opens the Arrange sheet for this desktop's windows")))
    }
}

// MARK: - Icon

struct OverviewDockIcon: View {
    let window: WindowInfo
    let side: CGFloat
    let isHovered: Bool
    let tooltipAlignment: Alignment
    let namespace: Namespace.ID?

    @SurfaceTokens(.overview) private var style

    static func label(for window: WindowInfo) -> String {
        window.title.isEmpty ? window.app : "\(window.app) — \(window.title)"
    }

    var body: some View {
        let lift = style.motion.scale(1.25)
        Image(nsImage: SwitcherIcons.icon(for: window.pid))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(isHovered ? 0.35 : 0.2), radius: isHovered ? 3 : 1.5, y: 1)
            .scaleEffect(isHovered ? lift : 1, anchor: .bottom)
            .animation(style.motion.spring(response: 0.22), value: isHovered)
            .overlay(alignment: tooltipAlignment) {
                if isHovered {
                    OverviewDockTooltip(text: Self.label(for: window), style: style)
                        // Above the magnified icon.
                        .offset(y: -(OverviewDockTooltip.height(style) + 5 + side * (lift - 1)))
                        .transition(.opacity)
                }
            }
            .modifier(OverviewDockMatch(id: window.id, namespace: namespace))
            .contentShape(Rectangle())
            .onTapGesture { SpacesModel.shared.focus(window) }
            .onDrag {
                HotkeyLog.write("overview dock drag start wid=\(window.id) app=\(window.app)")
                return OverviewDragPayload.provider(for: OverviewDragPayload.string(for: window))
            }
            .contextMenu { OverviewWindowMenu(window: window) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.label(for: window))
            .accessibilityHint("Focuses the window. Drag to another desktop to move it there.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { SpacesModel.shared.focus(window) }
    }
}

/// The glide between docks: only for windows on exactly one Space, since a window shown on every
/// Space appears in several docks at once and a matched group must have a single source.
private struct OverviewDockMatch: ViewModifier {
    let id: CGWindowID
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedGeometryEffect(id: "dock-\(id)", in: namespace)
        } else {
            content
        }
    }
}

// MARK: - Tooltip

/// The hover label, drawn by us instead of `.help`: it shows at once (the system tooltip waits a
/// second) and takes the theme's colours.
struct OverviewDockTooltip: View {
    let text: String
    let style: SurfaceStyle

    static func height(_ style: SurfaceStyle) -> CGFloat { style.type.size(11) + 11 }

    var body: some View {
        Text(text)
            .font(style.type.label)
            .foregroundStyle(style.primaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 9)
            .frame(maxWidth: 280)
            .fixedSize()
            .frame(height: Self.height(style))
            .hudSurface(style, in: Capsule())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
