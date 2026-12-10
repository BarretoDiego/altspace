import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One window drawn inside a Space preview, at the size of its real outline.
///
/// The thumbnail is aspect-fit and centred inside the part of the window that actually has pixels
/// (`Thumbnails.Entry.content`), so overlay-style windows with a small opaque area no longer show a
/// big empty frame with a tiny picture in one corner. Fully transparent windows draw nothing.
/// The tile observes only its own `ThumbBox`: a capture landing re-renders this tile alone, and
/// the image fades in instead of popping.
struct OverviewWindowTile: View {
    let window: WindowInfo
    let cornerRadius: CGFloat
    let maxIconSize: CGFloat
    @ObservedObject var box: ThumbBox
    @SurfaceTokens(.overview) private var style

    init(window: WindowInfo, cornerRadius: CGFloat, maxIconSize: CGFloat) {
        self.window = window
        self.cornerRadius = cornerRadius
        self.maxIconSize = maxIconSize
        self.box = Thumbnails.shared.box(for: window.id)
    }

    var body: some View {
        GeometryReader { geo in
            let content = contentRect(in: geo.size)
            if box.entry?.isTransparent != true {
                tile(size: content.size)
                    .frame(width: content.width, height: content.height)
                    .offset(x: content.minX, y: content.minY)
            }
        }
        .animation(style.motion.ease(0.18), value: box.entry?.content)
    }

    /// The opaque part of the window inside the outline, never smaller than something clickable.
    private func contentRect(in size: CGSize) -> CGRect {
        guard let content = box.entry?.content, content.width > 0, content.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        var rect = CGRect(x: content.minX * size.width, y: content.minY * size.height,
                          width: content.width * size.width, height: content.height * size.height)
        let minSide: CGFloat = 14
        if rect.width < minSide { rect.origin.x -= (minSide - rect.width) / 2; rect.size.width = minSide }
        if rect.height < minSide { rect.origin.y -= (minSide - rect.height) / 2; rect.size.height = minSide }
        return rect
    }

    private func tile(size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(cornerRadius, min(size.width, size.height) / 4),
                                     style: .continuous)
        return ZStack {
            shape.fill(Color.black.opacity(0.32))
            if let image = box.entry?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .transition(.opacity)
            } else {
                placeholderIcon(size: size)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
        .overlay(alignment: .bottomLeading) { appBadge(size: size) }
        .shadow(color: .black.opacity(min(0.8, 0.34 * style.shape.shadowStrength)),
                radius: max(2, cornerRadius * 0.8) * min(1.3, style.shape.shadowStrength), y: 2)
        .animation(style.motion.ease(0.2), value: box.entry != nil)
    }

    /// The app's icon in the tile's corner ("App icons on cards"), only on a real thumbnail big
    /// enough to carry it — placeholders already are the icon.
    @ViewBuilder
    private func appBadge(size: CGSize) -> some View {
        if style.labels.appIcons, box.entry?.image != nil, size.width >= 56, size.height >= 40 {
            let side = min(maxIconSize * 0.75, max(12, min(size.width, size.height) * 0.22))
            Image(nsImage: SwitcherIcons.icon(for: window.pid))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                .padding(3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func placeholderIcon(size: CGSize) -> some View {
        let side = min(maxIconSize, min(size.width, size.height) * 0.62)
        if NSRunningApplication(processIdentifier: window.pid) != nil {
            Image(nsImage: SwitcherIcons.icon(for: window.pid))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: side, height: side)
                .opacity(0.9)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: max(8, side * 0.8), weight: .light))
                .foregroundStyle(.white.opacity(0.38))
        }
    }
}

/// Lays windows out where they really are on the display, back-most first so the front window
/// lands on top. `windows` is front-most first, as the WindowServer reports it.
struct OverviewWindowMosaic: View {
    let windows: [WindowInfo]
    let reference: CGRect
    let inset: CGFloat
    let cornerRadius: CGFloat
    let minimumSize: CGSize
    let maxIconSize: CGFloat
    /// Lets a window be dragged to another Space, clicked to focus, and right-clicked.
    var interactive: Bool = true

    var body: some View {
        GeometryReader { geo in
            let area = CGRect(x: inset, y: inset,
                              width: max(1, geo.size.width - inset * 2),
                              height: max(1, geo.size.height - inset * 2))
            let scale = min(area.width / reference.width, area.height / reference.height)
            let originX = area.midX - reference.width * scale / 2
            let originY = area.midY - reference.height * scale / 2

            ZStack(alignment: .topLeading) {
                ForEach(windows.reversed()) { window in
                    let width = max(minimumSize.width, window.frame.width * scale)
                    let height = max(minimumSize.height, window.frame.height * scale)
                    OverviewWindowTile(window: window, cornerRadius: cornerRadius, maxIconSize: maxIconSize)
                        .frame(width: width, height: height)
                        .modifier(OverviewWindowInteractions(window: window, enabled: interactive))
                        .offset(x: originX + (window.frame.minX - reference.minX) * scale,
                                y: originY + (window.frame.minY - reference.minY) * scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    /// Prefer the display's rectangle; the union of windows is the fallback.
    static func reference(canvas: CGRect?, windows: [WindowInfo]) -> CGRect? {
        if let canvas, canvas.width > 2, canvas.height > 2 { return canvas }
        let union = windows.reduce(CGRect.null) { $0.union($1.frame) }
        guard !union.isNull, union.width > 2, union.height > 2 else { return nil }
        return union
    }
}

// MARK: - Drag, click, context menu

/// Pasteboard payload for a window dragged out of a Space preview.
enum OverviewDragPayload {
    /// A private type, so dragging a card never hands "altspace-space:1" to another app as a URL.
    static let contentType = UTType(exportedAs: "app.altspace.overview-item")
    static let typeIdentifier = contentType.identifier
    static let prefix = "altspace-window:"
    static let spacePrefix = "altspace-space:"

    static func provider(for string: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { completion in
            completion(Data(string.utf8), nil)
            return nil
        }
        return provider
    }

    static func string(from data: Data) -> String? {
        String(data: data, encoding: .utf8)
    }

    static func string(for space: SpaceRef) -> String { "\(spacePrefix)\(space.number)" }
    static func spaceNumber(from string: String) -> Int? {
        guard string.hasPrefix(spacePrefix) else { return nil }
        return Int(string.dropFirst(spacePrefix.count))
    }
    static func string(for window: WindowInfo) -> String { "\(prefix)\(window.id)" }
    static func windowID(from string: String) -> CGWindowID? {
        guard string.hasPrefix(prefix) else { return nil }
        return CGWindowID(string.dropFirst(prefix.count))
    }
}

struct OverviewWindowInteractions: ViewModifier {
    let window: WindowInfo
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Rectangle())
                .onTapGesture { SpacesModel.shared.focus(window) }
                .onDrag {
                    HotkeyLog.write("overview drag start wid=\(window.id) app=\(window.app)")
                    return OverviewDragPayload.provider(for: OverviewDragPayload.string(for: window))
                }
                .contextMenu { OverviewWindowMenu(window: window) }
                .help(window.title.isEmpty ? window.app : "\(window.app) — \(window.title)")
        } else {
            content.allowsHitTesting(false)
        }
    }
}

/// Reordering as this macOS allows: the OS keeps its own Space order, so a drag between two
/// cards exchanges their contents — every window and the name/icon/colour — and the layout the
/// person sees follows the drag.
enum OverviewSpaceActions {
    static func swapContents(ofSpace number: Int, with target: SpaceRef) {
        let model = SpacesModel.shared
        guard let source = model.spaces.first(where: { $0.number == number }) else { return }
        guard source.id != target.id else { return }
        guard !source.isFullscreen, !target.isFullscreen else {
            OverviewFeedback.shared.show("Full-screen Spaces can't be swapped.")
            return
        }

        let sourceName = Store.shared.name(for: source)
        let targetName = Store.shared.name(for: target)
        let alert = NSAlert()
        alert.messageText = "Swap “\(sourceName)” and “\(targetName)”?"
        alert.informativeText = "Their windows and their name, icon and colour change places. macOS keeps the desktop order; what is on each one follows the drag."
        alert.addButton(withTitle: "Swap")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Panels.shared.closeAll(animated: false)
        let sourceWindows = model.windows.filter { $0.spaceIDs.contains(source.id) }
        let targetWindows = model.windows.filter { $0.spaceIDs.contains(target.id) }

        DispatchQueue.global(qos: .userInitiated).async {
            for window in sourceWindows { _ = WindowMover.move(window, to: target) }
            for window in targetWindows { _ = WindowMover.move(window, to: source) }
            DispatchQueue.main.async {
                Store.shared.swap(source, target)
                model.refresh()
                OverviewFeedback.shared.show("“\(sourceName)” ↔ “\(targetName)” swapped")
                HotkeyLog.write("overview swap \(number)↔\(target.number) windows=\(sourceWindows.count)/\(targetWindows.count)")
            }
        }
    }
}

struct OverviewWindowMenu: View {
    let window: WindowInfo

    var body: some View {
        let model = SpacesModel.shared
        Menu("Move to") {
            ForEach(model.spaces) { space in
                Button("\(space.number) · \(Store.shared.name(for: space))") {
                    OverviewWindowActions.move(window, to: space)
                }
                .disabled(window.spaceIDs.contains(space.id) || space.isFullscreen)
            }
        }
        Divider()
        Button("Focus window") { model.focus(window) }
        Button("Close window") { OverviewWindowActions.close(window) }
    }
}

/// Drop target behaviour shared by grid cards and the native strip.
struct OverviewSpaceDrop: ViewModifier {
    let space: SpaceRef
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        content.onDrop(of: [OverviewDragPayload.contentType], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                guard let data, let string = OverviewDragPayload.string(from: data) else { return }
                DispatchQueue.main.async {
                    if let id = OverviewDragPayload.windowID(from: string) {
                        guard let window = SpacesModel.shared.windows.first(where: { $0.id == id }) else {
                            OverviewFeedback.shared.show("That window is gone.")
                            return
                        }
                        HotkeyLog.write("overview drop wid=\(id) on space=\(space.number)")
                        OverviewWindowActions.move(window, to: space)
                        return
                    }
                    if let number = OverviewDragPayload.spaceNumber(from: string) {
                        OverviewSpaceActions.swapContents(ofSpace: number, with: space)
                    }
                }
            }
            return true
        }
    }
}
