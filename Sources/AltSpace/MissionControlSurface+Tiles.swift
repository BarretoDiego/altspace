// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Space tile (bar)

/// One Space in the bar: a miniature shaped like its display, the name underneath, the current
/// one marked with a dot, the shown one outlined in its colour, the keyboard selection ringed in
/// the accent, a drop target lit. One click goes there; hovering shows its windows on the desk;
/// the "×" removes it (asking first when it holds windows).
struct MissionControlSpaceTile: View {
    let space: MissionControlContent.Space
    let size: CGSize
    let labelHeight: CGFloat
    /// The display's full frame (Quartz) the miniature normalises against.
    let reference: CGRect
    let isCurrent: Bool
    let isShown: Bool
    let isSelected: Bool
    let isTarget: Bool
    let isConfirming: Bool
    let isRemoving: Bool
    let canRemove: Bool
    let onHover: (Bool) -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onDropWindow: (CGWindowID) -> Void

    @State private var dropTargeted = false
    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    private var lit: Bool { isTarget || dropTargeted }
    private static let destructive = Color(red: 0.92, green: 0.32, blue: 0.29)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(6, style.radius(10)), style: .continuous)
        VStack(spacing: 6) {
            ZStack {
                shape.fill(Color.black.opacity(0.30))
                MissionControlMiniature(windows: space.miniature, reference: reference,
                                        live: isCurrent, inset: 3)
                if space.windows.isEmpty {
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: max(10, size.height * 0.22), weight: .light))
                        .foregroundStyle(.white.opacity(0.28))
                }
                if isRemoving {
                    shape.fill(Color.black.opacity(0.45))
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
            .overlay {
                // Keyboard selection (what ↵ opens) and drop target: a ring outside the tile.
                if lit || isSelected {
                    RoundedRectangle(cornerRadius: max(8, style.radius(12)), style: .continuous)
                        .strokeBorder(lit ? Color.white.opacity(0.9) : style.accent, lineWidth: lit ? 1.4 : 2)
                        .padding(-4)
                }
            }
            .overlay(alignment: .topLeading) { numberBadge }
            .overlay(alignment: .topTrailing) { removeButton }
            .shadow(color: .black.opacity(lit ? 0.55 : 0.3), radius: lit ? 10 : 4, y: lit ? 3 : 1)
            .shadow(color: space.color.opacity(lit ? 0.55 : 0), radius: 14)
            .brightness(lit ? 0.05 : (hovering ? 0.03 : 0))
            .scaleEffect(style.motion.scale(lit ? 1.06 : (hovering ? 1.025 : 1)))
            .opacity(isRemoving ? 0.6 : 1)

            HStack(spacing: 5) {
                if isCurrent {
                    Circle().fill(space.color).frame(width: 6, height: 6)
                }
                Text(space.name)
                    .font(style.type.label)
                    .foregroundStyle(isShown || isSelected ? style.primaryText : style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: size.width + 8)
            .frame(height: labelHeight)
            .legible(style)
        }
        .animation(style.motion.ease(0.14), value: hovering)
        .animation(style.motion.ease(0.16), value: lit)
        .animation(style.motion.ease(0.16), value: isShown)
        .animation(style.motion.ease(0.16), value: isSelected)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            onHover(inside)
        }
        // One click goes there, with no double-click wait (SP-11).
        .onTapGesture(perform: onOpen)
        .onDrop(of: [OverviewDragPayload.contentType], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                guard let data, let string = OverviewDragPayload.string(from: data),
                      let id = OverviewDragPayload.windowID(from: string) else { return }
                DispatchQueue.main.async { onDropWindow(id) }
            }
            return true
        }
        .help(isCurrent ? String(localized: "“\(space.name)” — current Space")
                        : String(localized: "Go to “\(space.name)” · drop a window here to move it"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(space.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Goes to this Space")
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onOpen() }
        .accessibilityAction(named: "Remove") { if canRemove { onRemove() } }
    }

    private var borderColor: Color {
        if isConfirming { return Self.destructive }
        if lit { return space.color }
        if isShown { return space.color.opacity(0.95) }
        return Color.white.opacity(hovering ? 0.32 : 0.14)
    }

    private var borderWidth: CGFloat {
        if isConfirming || lit { return 2.5 }
        return isShown ? 1.8 : (hovering ? 1.2 : 0.8)
    }

    private var accessibilityValue: String {
        var parts: [String] = []
        if isCurrent { parts.append(String(localized: "current Space")) }
        let count = space.windows.count
        parts.append(count == 0 ? String(localized: "no windows") : String(localized: "\(count) windows"))
        if isConfirming { parts.append(String(localized: "asking to remove")) }
        return parts.joined(separator: ", ")
    }

    private var numberBadge: some View {
        Text("\(space.ref.number)")
            .font(.system(size: max(9, style.type.size(9)), weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 4)
            .frame(minWidth: 15, minHeight: 15)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .padding(4)
            .opacity(isShown || hovering ? 1 : 0.7)
            .accessibilityHidden(true)
    }

    /// The round "×" of the native Mission Control, shown on hover (and while confirming).
    @ViewBuilder
    private var removeButton: some View {
        if canRemove, hovering || isConfirming, !isRemoving {
            MissionControlRemoveButton(diameter: min(24, max(16, size.width * 0.13)),
                                       name: space.name, action: onRemove)
                .padding(4)
                .transition(.opacity)
        }
    }
}

/// Small destructive "×": the scheme's ink on a scrim at rest, white on red under the pointer.
struct MissionControlRemoveButton: View {
    let diameter: CGFloat
    let name: String
    let action: () -> Void

    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: diameter * 0.45, weight: .bold))
                .foregroundStyle(hovering ? Color.white : style.primaryText)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(hovering ? Color(red: 0.86, green: 0.28, blue: 0.26)
                                                   : style.scrimColor.opacity(0.82)))
                .overlay(Circle().strokeBorder(style.foreground.opacity(0.35), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(style.motion.ease(0.12), value: hovering)
        .help("Remove “\(name)” (⌘⌫)")
        .accessibilityLabel("Remove \(name)")
    }
}

// MARK: - Add-Space tile (bar)

/// The "+" at the end of the bar: same footprint as a Space, disabled at macOS' per-display limit
/// and while a creation runs. Click (or ⌘N) adds a Space; dropping a window on it adds a Space
/// and moves the window there.
struct MissionControlAddTile: View {
    let canAdd: Bool
    let busy: Bool
    let isTarget: Bool
    let size: CGSize
    let labelHeight: CGFloat
    let onCreate: () -> Void

    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    private var label: String {
        if !canAdd { return String(localized: "Limit of \(SpaceLifecycle.maxSpacesPerDisplay)") }
        if busy { return String(localized: "Adding…") }
        return isTarget ? String(localized: "Drop to add") : String(localized: "New Space")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(6, style.radius(10)), style: .continuous)
        let icon = min(30, max(12, min(size.width, size.height) * 0.3))
        let lit = (hovering || isTarget) && canAdd && !busy
        VStack(spacing: 6) {
            Button {
                guard !busy, canAdd else { return }
                onCreate()
            } label: {
                ZStack {
                    shape.fill(isTarget ? style.accent.opacity(0.22) : (lit ? style.controlFill : Color.white.opacity(0.035)))
                    shape.strokeBorder(isTarget ? style.accent : style.foreground.opacity(lit ? 0.45 : 0.22),
                                       style: StrokeStyle(lineWidth: isTarget ? 2 : 1.2, dash: [7, 6]))
                    if busy {
                        ProgressView()
                            .controlSize(icon > 24 ? .regular : .small)
                            .transition(.opacity)
                    } else {
                        Image(systemName: canAdd ? "plus" : "nosign")
                            .font(.system(size: icon, weight: .light))
                            .foregroundStyle(!canAdd ? style.quaternaryText
                                                     : (lit ? style.primaryText : style.secondaryText))
                            .scaleEffect(lit ? style.motion.scale(1.1) : 1)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .disabled(busy || !canAdd)
            .onHover { hovering = $0 }
            .scaleEffect(style.motion.scale(isTarget ? 1.06 : 1))

            Text(label)
                .font(style.type.label)
                .foregroundStyle(!canAdd ? style.quaternaryText : (lit ? style.primaryText : style.secondaryText))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: size.width + 8)
                .frame(height: labelHeight)
                .legible(style)
        }
        .frame(width: size.width)
        .animation(style.motion.ease(0.14), value: hovering)
        .animation(style.motion.ease(0.16), value: isTarget)
        .animation(style.motion.ease(0.18), value: busy)
        .help(canAdd ? String(localized: "New Space (⌘N) · drop a window here to give it its own Space")
                     : String(localized: "macOS allows \(SpaceLifecycle.maxSpacesPerDisplay) Spaces per display"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(canAdd ? String(localized: "New Space") : String(localized: "Space limit reached"))
    }
}

// MARK: - Window tile (main area)

/// A window drawn at its real position and proportion. The thumbnail comes from
/// `Thumbnails.shared.box(for:)` (via `OverviewWindowTile`), so a capture landing re-renders only
/// this tile. One click raises it; hover (or keyboard selection) names it, like Mission Control.
struct MissionControlWindowTile: View {
    let window: WindowInfo
    let isSelected: Bool
    let isLive: Bool
    /// The window is being dragged: the floating card takes over, this outline fades in place.
    let isDragging: Bool
    /// Other Spaces of this display, for VoiceOver's "Move to …" actions.
    var moveTargets: [(CGSSpaceID, String)] = []
    let onFocus: () -> Void
    var onMove: (CGSSpaceID) -> Void = { _ in }

    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        MissionControlWindowSkin(window: window, live: isLive, compact: false)
            .overlay {
                if isSelected {
                    shape.strokeBorder(style.accent, lineWidth: 2.5).padding(-2)
                } else if hovering && !isDragging {
                    shape.strokeBorder(Color.white.opacity(0.6), lineWidth: 1.5).padding(-1)
                }
            }
            .overlay(alignment: .bottom) {
                if (hovering || isSelected) && !isDragging { titleChip }
            }
            .shadow(color: .black.opacity(0.35), radius: isDragging ? 10 : 4, y: isDragging ? 4 : 1)
            .opacity(isDragging ? 0.32 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            // One click raises the window, with no double-click wait (SP-11).
            .onTapGesture(perform: onFocus)
            .animation(style.motion.ease(0.12), value: hovering)
            .help(window.title.isEmpty ? window.app : "\(window.app) — \(window.title)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(window.title.isEmpty ? window.app : "\(window.app), \(window.title)")
            .accessibilityHint("Brings this window to the front")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onFocus() }
            .accessibilityActions {
                ForEach(moveTargets, id: \.0) { id, name in
                    Button("Move to \(name)") { onMove(id) }
                }
            }
    }

    private var titleChip: some View {
        HStack(spacing: 5) {
            Text(window.app)
                .fontWeight(.semibold)
            if !window.title.isEmpty, window.title != window.app {
                Text(window.title)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .font(.system(size: max(10, style.type.size(10.5))))
        .foregroundStyle(.white)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.68)))
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .allowsHitTesting(false)
    }
}

/// The picture of one window: a real capture when its Space is on screen, a ghost (app icon on a
/// quiet slab) when it is not — the WindowServer returns black frames for windows on hidden
/// Spaces, and a black rectangle reads as a bug.
struct MissionControlWindowSkin: View {
    let window: WindowInfo
    let live: Bool
    let compact: Bool

    var body: some View {
        if live {
            OverviewWindowTile(window: window, cornerRadius: compact ? 3 : 4, maxIconSize: compact ? 11 : 14)
        } else {
            MissionControlGhostTile(window: window, compact: compact)
        }
    }
}

/// Stand-in for a window whose pixels cannot be captured (hidden Space). Reused by the switcher,
/// Exposé and the overview: keep `init(window:compact:)` stable.
struct MissionControlGhostTile: View {
    let window: WindowInfo
    let compact: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 2 : 4, style: .continuous)
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                // A solid base: on the desk ghosts overlap at their real z-order, and a see-through
                // slab let the window behind read through the one in front.
                shape.fill(Color(white: 0.15).opacity(compact ? 0.55 : 0.94))
                shape.fill(LinearGradient(colors: [Color.white.opacity(0.13), Color.black.opacity(0.30)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: compact ? 0.5 : 0.8)
                VStack(spacing: compact ? 1 : 5) {
                    Image(nsImage: SwitcherIcons.icon(for: window.pid))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: iconSide(size), height: iconSide(size))
                        .opacity(0.92)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    if !compact, size.height > 84, size.width > 90 {
                        Text(window.app)
                            .font(.system(size: min(13, max(9, size.height * 0.07)), weight: .medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                        if size.height > 130, !window.title.isEmpty {
                            Text(window.title)
                                .font(.system(size: min(11, max(8, size.height * 0.05))))
                                .foregroundStyle(.white.opacity(0.44))
                                .lineLimit(1)
                        }
                    }
                }
                .padding(compact ? 1 : 8)
            }
        }
    }

    private func iconSide(_ size: CGSize) -> CGFloat {
        if compact { return max(4, min(20, min(size.width, size.height) * 0.52)) }
        return max(12, min(56, min(size.width, size.height) * 0.30))
    }
}

/// Lays a Space's windows where they really are inside a bar miniature. Live Spaces draw the
/// captured thumbnails; hidden ones draw ghost tiles at the same geometry, so the miniature still
/// tells you what lives there and where.
struct MissionControlMiniature: View {
    let windows: [WindowInfo]
    let reference: CGRect
    let live: Bool
    let inset: CGFloat

    var body: some View {
        GeometryReader { geo in
            let area = CGRect(x: inset, y: inset,
                              width: max(1, geo.size.width - inset * 2),
                              height: max(1, geo.size.height - inset * 2))
            let scale = min(area.width / max(reference.width, 1), area.height / max(reference.height, 1))
            let originX = area.midX - reference.width * scale / 2
            let originY = area.midY - reference.height * scale / 2

            ZStack(alignment: .topLeading) {
                ForEach(windows.reversed(), id: \.id) { window in
                    let width = max(3, window.frame.width * scale)
                    let height = max(2, window.frame.height * scale)
                    MissionControlWindowSkin(window: window, live: live, compact: true)
                        .frame(width: width, height: height)
                        .offset(x: originX + (window.frame.minX - reference.minX) * scale,
                                y: originY + (window.frame.minY - reference.minY) * scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}
