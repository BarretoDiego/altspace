// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// App icons by pid, cached: `NSRunningApplication.icon` is too slow to call per render.
enum SwitcherIcons {
    private static var cache: [pid_t: NSImage] = [:]

    /// Offscreen renders (`--render-screenshots`): icons for sample pids that belong to no process.
    static var samples: [pid_t: NSImage] = [:]

    /// The app's icon, uncached; nil when no such process (or sample) exists.
    static func runningIcon(_ pid: pid_t) -> NSImage? {
        samples[pid] ?? NSRunningApplication(processIdentifier: pid)?.icon
    }

    static func icon(for pid: pid_t) -> NSImage {
        if let cached = cache[pid] { return cached }
        let icon = runningIcon(pid)
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage()
        cache[pid] = icon
        return icon
    }
}

private let switcherSpace = "switcher"

/// The whole panel: header, tiles, key hints. Drawn on the panel's blur, as one surface.
/// The host's NSVisualEffectView is the frost; this view adds the themed scrim and wash on top
/// (`includesMaterial: false`), so there is still exactly one material layer.
struct SwitcherRootView: View {
    let session: SwitcherSession

    var body: some View {
        SwitcherPanelBody(session: session)
            .appearanceScope(.switcher, screen: AppearanceScreen.display(session.panelDisplayUUID))
    }
}

private struct SwitcherPanelBody: View {
    let session: SwitcherSession
    @Namespace private var selectionSpace
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        let layout = session.layout
        let shape = RoundedRectangle(cornerRadius: style.panelRadius, style: .continuous)
        VStack(spacing: 0) {
            SwitcherHeader(session: session)
                .frame(height: SwitcherLayout.headerHeight)
            SwitcherGrid(session: session, selectionSpace: selectionSpace)
                .frame(height: layout.viewportHeight)
            SwitcherFooter(trigger: session.trigger, expanded: session.expandedPID != nil,
                           searching: session.isSearching, hasQuery: !session.query.isEmpty)
                .frame(height: SwitcherLayout.footerHeight)
        }
        .padding(.horizontal, SwitcherLayout.outerPadding)
        .padding(.bottom, SwitcherLayout.outerPadding * 0.5)
        .frame(width: layout.panelSize.width, height: layout.panelSize.height, alignment: .top)
        .background(
            ZStack {
                // A floor under the theme: even a very translucent theme stays readable over a
                // bright window behind the switcher.
                (style.isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.55))
                PanelSurface(style: style, accent: style.accent, includesMaterial: false)
            }
        )
        .overlay(shape.strokeBorder(style.border, lineWidth: style.borderWidth))
        .clipShape(shape)
        .coordinateSpace(name: switcherSpace)
    }
}

// MARK: - Header and footer

private struct SwitcherHeader: View {
    let session: SwitcherSession
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        let entry = session.selectedEntry
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(session.modeTitle)
                .font(style.type.font(15, .bold, design: .rounded))
                .foregroundStyle(style.secondaryText)
                .fixedSize()
            if let entry {
                Text(headline(for: entry))
                    .font(style.type.font(16, .semibold))
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
            Spacer(minLength: 8)
            if session.isSearching {
                SearchPill(query: session.query)
            }
            Text(countText)
                .font(style.type.font(11, .medium).monospacedDigit())
                .foregroundStyle(style.secondaryText)
                .fixedSize()
        }
        .legible(style)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    private func headline(for entry: SwitcherEntry) -> String {
        switch entry.kind {
        case .window:
            let title = style.labels.windowTitles ? (entry.window?.title ?? "") : ""
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let app = entry.appName
            guard style.labels.appNames else { return clean.isEmpty ? app : clean }
            guard !clean.isEmpty else { return app }
            // "Acme: Acme Chat" already names the app; prefixing it again only repeats it.
            if clean.localizedCaseInsensitiveContains(app) { return clean }
            return "\(app) — \(clean)"
        case .app:
            return entry.subtitle.isEmpty ? entry.appName : "\(entry.appName) — \(entry.subtitle)"
        }
    }

    private var countText: String {
        let count = session.entries.count
        switch session.trigger {
        case .apps where session.expandedPID == nil: return String(localized: "\(count) apps")
        default: return String(localized: "\(count) windows")
        }
    }
}

private struct SearchPill: View {
    let query: String
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(style.type.font(11, .semibold))
            Text(query.isEmpty ? String(localized: "Type to filter") : query)
                .font(style.type.font(13, query.isEmpty ? .regular : .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(query.isEmpty ? style.secondaryText : style.primaryText)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(style.controlFill, in: Capsule())
        .frame(maxWidth: 260)
    }
}

/// Only keys that work in the current state (`SwitcherKeyCommand.classify` is the source of truth):
/// letters always filter, window actions need ⌘ on top of the held key, and ⌘Tab keeps the
/// system's bare Q (quit) and H (hide).
private struct SwitcherFooter: View {
    let trigger: SwitcherTrigger
    let expanded: Bool
    let searching: Bool
    let hasQuery: Bool

    private var appsRow: Bool { trigger == .apps && !expanded }

    var body: some View {
        // The last child is what ViewThatFits shows when nothing fits: it shrinks instead of
        // overflowing the panel.
        ViewThatFits(in: .horizontal) {
            hints(full: true).fixedSize()
            hints(full: false).fixedSize()
            hints(full: false).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func hints(full: Bool) -> some View {
        HStack(spacing: 12) {
            Hint(keys: "⇥", text: "next")
            Hint(keys: "↵", text: "open")
            if appsRow { Hint(keys: "↓", text: "windows") }
            if trigger == .apps && expanded { Hint(keys: "↑", text: "apps") }
            if !appsRow { Hint(keys: trigger == .apps ? "⌘⌥↵" : "⌘↵", text: "bring here") }
            if full {
                if appsRow {
                    Hint(keys: "Q", text: "quit")
                    Hint(keys: "H", text: "hide")
                } else if trigger != .apps {
                    Hint(keys: "⌘W", text: "close")
                    Hint(keys: "⌘M", text: "minimize")
                    Hint(keys: "⌘Q", text: "quit")
                }
                if !hasQuery { Hint(keys: "a–z", text: "filter") }
            }
            Hint(keys: "esc", text: hasQuery ? "clear search" : "close panel")
        }
        .lineLimit(1)
    }
}

private struct Hint: View {
    let keys: String
    let text: String
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(style.type.font(11, .semibold, design: .rounded))
                .foregroundStyle(style.primaryText.opacity(0.95))
                .padding(.horizontal, 4)
                .frame(minWidth: 18, minHeight: 18)
                .background(style.controlFill, in: RoundedRectangle(cornerRadius: style.radius(4), style: .continuous))
            Text(loc(text))
                .font(style.type.font(11.5, .semibold))
                .foregroundStyle(style.primaryText.opacity(0.90))
        }
        .legible(style)
    }
}

// MARK: - Grid

private struct SwitcherGrid: View {
    let session: SwitcherSession
    let selectionSpace: Namespace.ID
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        let layout = session.layout
        let selected = session.selectedID
        let hovered = session.hoveredID
        let overflow = layout.contentSize.height > layout.viewportHeight + 1
        let byID = Dictionary(session.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Two windows can share a title ("Acme: Acme Chat" twice). Number them so the
        // label says which one is which instead of relying on the thumbnail.
        let ordinals: [String: Int] = {
            var counts: [String: Int] = [:]
            for entry in session.entries { counts[entry.title, default: 0] += 1 }
            var seen: [String: Int] = [:]
            var out: [String: Int] = [:]
            for entry in session.entries where (counts[entry.title] ?? 0) > 1 {
                seen[entry.title, default: 0] += 1
                out[entry.id] = seen[entry.title]
            }
            return out
        }()
        let animation: Animation? = session.reduceMotion ? nil : style.motion.spring(response: 0.24)

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: overflow) {
                VStack(spacing: SwitcherLayout.gap) {
                    ForEach(layout.rows, id: \.first?.id) { row in
                        HStack(spacing: SwitcherLayout.gap) {
                            ForEach(row, id: \.id) { tile in
                                if let entry = byID[tile.id] {
                                    SwitcherTile(entry: entry, size: tile.size, style: layout.style,
                                                 metric: layout.metric, isSelected: entry.id == selected,
                                                 isHovered: entry.id == hovered, selectionSpace: selectionSpace,
                                                 session: session, ordinal: ordinals[entry.id])
                                        .id(entry.id)
                                }
                            }
                        }
                    }
                    if session.entries.isEmpty {
                        EmptyState(query: session.query)
                    }
                }
                .frame(width: layout.contentSize.width)
                .frame(maxWidth: .infinity)
                .animation(animation, value: selected)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selected) { _, id in
                guard overflow, let id else { return }
                if let animation {
                    withAnimation(animation) { proxy.scrollTo(id) }
                } else {
                    proxy.scrollTo(id)
                }
            }
        }
    }
}

private struct EmptyState: View {
    let query: String
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: query.isEmpty ? "macwindow" : "magnifyingglass")
                .font(.system(size: style.scaled(24), weight: .light))
                .foregroundStyle(style.secondaryText)
            Text(query.isEmpty ? String(localized: "No windows to switch to") : String(localized: "Nothing matches “\(query)”"))
                .font(style.type.font(14, .medium))
                .foregroundStyle(style.primaryText)
            if !query.isEmpty {
                Text("Delete edits the search; esc clears it.")
                    .font(style.type.font(12, .regular))
                    .foregroundStyle(style.secondaryText)
            }
        }
        .legible(style)
        .frame(maxWidth: .infinity, minHeight: 80)
    }
}

// MARK: - Tiles

private struct SwitcherTile: View {
    let entry: SwitcherEntry
    let size: CGSize
    let style: SwitcherStyle
    let metric: CGFloat
    let isSelected: Bool
    let isHovered: Bool
    let selectionSpace: Namespace.ID
    let session: SwitcherSession
    var ordinal: Int? = nil
    @SurfaceTokens(.switcher) private var theme

    var body: some View {
        let radius = theme.radius(14)
        content
            .frame(width: size.width, height: size.height)
            .background {
                if isSelected {
                    // No tinted plate: on a translucent panel a light fill drops the caption below
                    // 4.5:1. The 2.5 pt accent ring (plus the matched geometry) is the selection.
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(theme.accent.opacity(0.95), lineWidth: 2.5)
                        .matchedGeometryEffect(id: "selection", in: selectionSpace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(theme.hoverFill)
                }
            }
            .overlay(alignment: .topLeading) {
                if isHovered && entry.window != nil && style != .titles {
                    HoverButtons(entryID: entry.id, session: session)
                        .padding(5)
                }
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(switcherSpace))
            } action: { frame in
                session.hitFrames[entry.id] = frame
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .thumbnails:
            ThumbnailTileContent(entry: entry, metric: metric, session: session, ordinal: ordinal)
        case .icons:
            if entry.kind == .app {
                AppTileContent(entry: entry, metric: metric,
                               showName: (!session.namesOnlySelection && theme.labels.appNames) || isSelected || isHovered)
            } else {
                IconTileContent(entry: entry, metric: metric,
                                showName: (!session.namesOnlySelection && theme.labels.appNames) || isSelected || isHovered)
            }
        case .titles: TitleRowContent(entry: entry, isHovered: isHovered, session: session, ordinal: ordinal)
        }
    }

    private var accessibilityText: String {
        ([entry.appName, entry.kind == .window ? entry.title : entry.subtitle] + entry.badges.map(\.help))
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

/// Close and minimize, shown on the hovered tile. Clicks arrive through the event tap, which
/// hit-tests the frames recorded here.
private struct HoverButtons: View {
    let entryID: String
    let session: SwitcherSession

    var body: some View {
        HStack(spacing: 5) {
            button(symbol: "xmark", color: Color(red: 1.0, green: 0.37, blue: 0.34), key: "close:\(entryID)")
            button(symbol: "minus", color: Color(red: 1.0, green: 0.74, blue: 0.18), key: "min:\(entryID)")
        }
    }

    private func button(symbol: String, color: Color, key: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 8, weight: .heavy))
            .foregroundStyle(.black.opacity(0.6))
            .frame(width: 16, height: 16)
            .background(color, in: Circle())
            .overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(switcherSpace)).insetBy(dx: -3, dy: -3)
            } action: { frame in
                session.hitFrames[key] = frame
            }
            .accessibilityLabel(symbol == "xmark" ? String(localized: "Close window") : String(localized: "Minimize window"))
    }
}

/// One vocabulary for where a window is: the Space's own name first (the thing people rename),
/// then the display by position (never a monitor part number), then the app when the caption
/// does not already name it, then "window N" when two entries share a title.
///
/// Only places that differ from where you are: a window on the Space you are looking at says
/// nothing, so the line is free for what tells two windows apart.
private func switcherLocation(_ entry: SwitcherEntry, session: SwitcherSession, ordinal: Int?,
                              repeatsApp: Bool) -> String? {
    guard entry.kind == .window, let window = entry.window else { return nil }
    var parts: [String] = []
    if !window.isMinimized, window.spaceIDs.count == 1, !session.snapshot.isOnVisibleSpace(window),
       let space = session.snapshot.homeSpace(of: window) {
        parts.append(Store.shared.name(for: space))
    }
    if let uuid = window.displayUUID, uuid != session.panelDisplayUUID,
       let index = session.snapshot.displays.firstIndex(where: { $0.uuid == uuid }) {
        parts.append(String(localized: "Display \(index + 1)"))
    }
    if repeatsApp { parts.append(entry.appName) }
    if let ordinal { parts.append(String(localized: "window \(ordinal)")) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private extension SwitcherBadge {
    /// Badges that name a place; they belong in the caption, not over the screenshot.
    var isLocation: Bool {
        switch self {
        case .otherSpace, .otherDisplay: return true
        default: return false
        }
    }
}

private struct ThumbnailTileContent: View {
    let entry: SwitcherEntry
    let metric: CGFloat
    let session: SwitcherSession
    var ordinal: Int? = nil
    @ObservedObject private var box: ThumbBox

    @SurfaceTokens(.switcher) private var style

    init(entry: SwitcherEntry, metric: CGFloat, session: SwitcherSession, ordinal: Int? = nil) {
        self.entry = entry
        self.metric = metric
        self.session = session
        self.ordinal = ordinal
        _box = ObservedObject(wrappedValue: Thumbnails.shared.box(for: entry.window?.id ?? 0))
    }

    /// Window title, or the app name when titles are hidden (or the window has none).
    private var caption: String {
        guard entry.kind == .window else { return entry.title }
        let title = entry.window?.title ?? ""
        return style.labels.windowTitles && !title.isEmpty ? entry.title : entry.appName
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let image = box.entry?.image, box.entry?.isTransparent != true, entry.window != nil {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: style.radius(6), style: .continuous))
                        .shadow(color: .black.opacity(min(0.8, 0.35 * style.shape.shadowStrength)), radius: 4, y: 2)
                        .opacity(entry.window?.isMinimized == true ? 0.55 : 1)
                } else if let window = entry.window {
                    // No readable pixels (a window on another Space captures black): the same
                    // stand-in Mission Control and Exposé draw, in the window's own proportions.
                    MissionControlGhostTile(window: window.windowInfo, compact: false)
                        .aspectRatio(window.frame.height > 0 ? window.frame.width / window.frame.height : 1.6,
                                     contentMode: .fit)
                        .opacity(window.isMinimized ? 0.7 : 1)
                } else {
                    RoundedRectangle(cornerRadius: style.radius(8), style: .continuous)
                        .fill(style.foreground.opacity(0.05))
                        .overlay(
                            Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                                .resizable()
                                .frame(width: metric * 0.38, height: metric * 0.38)
                                .opacity(0.9)
                        )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: metric)
            .overlay(alignment: .topTrailing) {
                // Location lives in the caption, not on top of the screenshot: one vocabulary,
                // and the preview stays a picture of the window.
                BadgeRow(badges: entry.badges.filter { !$0.isLocation }).padding(4)
            }
            .padding([.top, .horizontal], SwitcherLayout.tilePadding)

            HStack(spacing: 7) {
                Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                    .resizable()
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(caption)
                        .font(style.type.font(12.5, .semibold))
                        .foregroundStyle(style.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.85)
                    if let context = switcherLocation(entry, session: session, ordinal: ordinal,
                                                      repeatsApp: style.labels.appNames && entry.appName != caption) {
                        Text(context)
                            .font(style.type.font(11, .medium))
                            .foregroundStyle(style.primaryText.opacity(0.88))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .legible(style)
            .padding(.horizontal, SwitcherLayout.tilePadding + 2)
            .frame(height: SwitcherLayout.titleHeight + SwitcherLayout.tilePadding)
        }
    }
}

/// App entries: the windows are the picture, the icon is the badge. Seeing what is open is the
/// whole point of switching by app.
private struct AppTileContent: View {
    let entry: SwitcherEntry
    let metric: CGFloat
    var showName: Bool = true
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                if entry.windows.isEmpty {
                    RoundedRectangle(cornerRadius: style.radius(10), style: .continuous)
                        .fill(style.controlFill)
                        .overlay(
                            VStack(spacing: 3) {
                                Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                                    .resizable().frame(width: metric * 0.55, height: metric * 0.55)
                                    .opacity(0.55)
                                Text("No windows")
                                    .font(style.type.font(10, .medium))
                                    .foregroundStyle(style.tertiaryText)
                            }
                        )
                } else {
                    // Up to three windows fanned to the right, the front one on top.
                    GeometryReader { geo in
                        let shown = Array(entry.windows.prefix(3))
                        let cardWidth = geo.size.width * (shown.count > 1 ? 0.62 : 0.9)
                        let cardHeight = geo.size.height * (shown.count > 1 ? 0.72 : 0.88)
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, window in
                            windowCard(window, width: cardWidth, height: cardHeight)
                                .offset(x: CGFloat(index) * geo.size.width * 0.16,
                                        y: CGFloat(index) * geo.size.height * 0.06)
                                .zIndex(Double(shown.count - index))
                        }
                    }
                    .frame(width: metric * 1.9, height: metric * 1.25)
                }
            }
            .frame(width: metric * 1.9, height: metric * 1.25)
            .overlay(alignment: .bottomTrailing) {
                Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                    .resizable()
                    .frame(width: metric * 0.42, height: metric * 0.42)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: 4, y: 4)
            }
            Text(entry.appName)
                .font(style.type.font(12, .semibold))
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .legible(style)
                .opacity(showName ? 1 : 0)
        }
        .padding(.vertical, SwitcherLayout.tilePadding)
    }

    private func windowCard(_ window: SwitcherWindow, width: CGFloat, height: CGFloat) -> some View {
        AppWindowCard(window: window)
            .frame(width: max(10, width), height: max(10, height))
    }
}

/// One window preview inside an app tile. Observes its own slot, so the frame appears as soon as
/// the capture lands instead of waiting for a redraw of the whole switcher.
private struct AppWindowCard: View {
    let window: SwitcherWindow
    @ObservedObject private var box: ThumbBox

    init(window: SwitcherWindow) {
        self.window = window
        _box = ObservedObject(wrappedValue: Thumbnails.shared.box(for: window.id))
    }

    var body: some View {
        Group {
            if let image = box.entry?.image, box.entry?.isTransparent != true {
                // Fill the card, cropped to it: a bare `.fill` image reports its own (larger)
                // size, so the clip below would follow it and the picture spilled onto the
                // neighbouring tile.
                Color.clear.overlay {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
            } else {
                MissionControlGhostTile(window: window.windowInfo, compact: true)
                    .background(Color.black.opacity(0.35))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }
}

private struct IconTileContent: View {
    let entry: SwitcherEntry
    let metric: CGFloat
    var showName: Bool = true
    @SurfaceTokens(.switcher) private var style

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                .resizable()
                .frame(width: metric, height: metric)
                .opacity(entry.badges.contains(.hidden) || entry.badges.contains(.minimized) ? 0.6 : 1)
                .overlay(alignment: .topTrailing) {
                    if let count = windowCount, count > 1 {
                        Text("\(count)")
                            .font(style.type.font(11, .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(style.accent, in: Capsule())
                            .offset(x: 6, y: -4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    BadgeRow(badges: entry.badges.filter { if case .windowCount = $0 { return false }; return true },
                             compact: true)
                        .offset(x: 6, y: 4)
                }
            Text(entry.kind == .app ? entry.appName : entry.title)
                .font(style.type.font(12, .semibold))
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .legible(style)
                .opacity(showName ? 1 : 0)
        }
        .padding(.vertical, SwitcherLayout.tilePadding)
    }

    private var windowCount: Int? {
        for badge in entry.badges { if case .windowCount(let count) = badge { return count } }
        return nil
    }
}

private struct TitleRowContent: View {
    let entry: SwitcherEntry
    let isHovered: Bool
    let session: SwitcherSession
    var ordinal: Int? = nil
    @SurfaceTokens(.switcher) private var style

    private var mainText: String {
        guard entry.kind == .window else { return entry.title }
        let title = entry.window?.title ?? ""
        return style.labels.windowTitles && !title.isEmpty ? entry.title : entry.appName
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: SwitcherIcons.icon(for: entry.pid))
                .resizable()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(mainText)
                    .font(style.type.font(14, .semibold))
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if entry.kind == .app {
                    Text(entry.subtitle)
                        .font(style.type.font(11.5, .medium))
                        .foregroundStyle(style.secondaryText)
                        .lineLimit(1)
                } else if let context = switcherLocation(entry, session: session, ordinal: ordinal,
                                                         repeatsApp: style.labels.appNames && entry.appName != mainText) {
                    Text(context)
                        .font(style.type.font(11.5, .medium))
                        .foregroundStyle(style.primaryText.opacity(0.88))
                        .lineLimit(1)
                }
            }
            .legible(style)
            Spacer(minLength: 8)
            BadgeRow(badges: entry.badges.filter { !$0.isLocation }, inline: true)
            if isHovered && entry.window != nil {
                HoverButtons(entryID: entry.id, session: session)
            }
        }
        .padding(.horizontal, 12)
    }
}

// MARK: - Badges

private struct BadgeRow: View {
    let badges: [SwitcherBadge]
    var compact: Bool = false
    var inline: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(badges.prefix(compact ? 2 : 4), id: \.self) { badge in
                BadgeView(badge: badge, compact: compact, inline: inline)
            }
        }
    }
}

private struct BadgeView: View {
    let badge: SwitcherBadge
    let compact: Bool
    let inline: Bool

    var body: some View {
        switch badge {
        case .windowCount(let count):
            if inline || !compact {
                Text(String(localized: "\(count) windows"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.6), in: Capsule())
            }
        case .otherSpace(let name), .otherDisplay(let name):
            HStack(spacing: 3) {
                Image(systemName: badge.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                if !compact {
                    Text(name.count > 18 ? name.prefix(17) + "…" : name)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.65), in: Capsule())
            .help(badge.help)
        default:
            Image(systemName: badge.symbol)
                .font(.system(size: 14, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.black.opacity(0.65))
                .help(badge.help)
        }
    }
}

extension SwitcherWindow {
    /// The shape `MissionControlGhostTile` and the Space-moving code take.
    var windowInfo: WindowInfo {
        WindowInfo(id: id, pid: pid, app: appName, title: title, frame: frame, spaceIDs: spaceIDs)
    }
}
