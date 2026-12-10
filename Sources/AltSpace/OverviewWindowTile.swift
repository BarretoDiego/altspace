// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One window drawn inside a Space preview, at the size of its real outline.
///
/// The thumbnail is aspect-fit and centred inside the part of the window that actually has pixels
/// (`Thumbnails.Entry.content`), so overlay-style windows with a small opaque area no longer show a
/// big empty frame with a tiny picture in one corner. Fully transparent windows draw nothing; a
/// window with no real picture yet (never seen on screen) draws a ghost tile, never a black slab.
/// The tile observes only its own `ThumbBox`, and live frames go straight to a layer
/// (`ThumbnailLayer`), so a playing video does not re-render SwiftUI on every frame.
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
            if box.entry != nil {
                shape.fill(Color.black.opacity(0.32))
                ThumbnailLayer(box: box)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else {
                MissionControlGhostTile(window: window, compact: size.width < 90 || size.height < 64)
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

}

/// A window's thumbnail as a layer's contents. SwiftUI builds it once per tile; every later frame is
/// set on the layer directly from the `ThumbBox`, without invalidating any view.
struct ThumbnailLayer: NSViewRepresentable {
    let box: ThumbBox

    func makeNSView(context: Context) -> ThumbnailLayerView { ThumbnailLayerView() }

    func updateNSView(_ view: ThumbnailLayerView, context: Context) { view.attach(box) }

    static func dismantleNSView(_ view: ThumbnailLayerView, coordinator: ()) { view.attach(nil) }
}

final class ThumbnailLayerView: NSView {
    private var box: ThumbBox?
    private var sink: UUID?
    private var image: CGImage?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resizeAspect
        layer?.minificationFilter = .linear
        layer?.magnificationFilter = .linear
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let sink { box?.removeSink(sink) }
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    /// Clicks, drags and context menus belong to the SwiftUI tile around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.contents = image
    }

    /// Only for `cacheDisplay` (offscreen renders); on screen the layer shows `contents`.
    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let fit = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        let rect = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                          width: size.width, height: size.height)
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    func attach(_ box: ThumbBox?) {
        if box !== self.box {
            if let sink { self.box?.removeSink(sink) }
            sink = nil
            self.box = box
            sink = box?.addSink { [weak self] image in self?.show(image) }
        }
        show(box?.latest?.image)
    }

    private func show(_ image: CGImage?) {
        guard image !== self.image else { return }
        self.image = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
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
/// person sees follows the drag. The question is asked on the target card (an `NSAlert` would open
/// under the overview, which sits at the screen-saver level), Return confirms and Esc cancels.
enum OverviewSpaceActions {
    /// A card was dropped on another: ask on the target card.
    static func requestSwap(ofSpace number: Int, with target: SpaceRef) {
        let model = SpacesModel.shared
        guard let source = model.spaces.first(where: { $0.number == number }), source.id != target.id else { return }
        guard !source.isFullscreen, !target.isFullscreen else {
            OverviewFeedback.shared.show(String(localized: "Full-screen Spaces can't be swapped."))
            return
        }
        let ui = SpaceLifecycleUI.shared
        withAnimation(AppearanceStore.shared.motion.spring(response: 0.28)) {
            ui.confirming = nil
            ui.swapping = SpaceSwapRequest(source: source.id, target: target.id)
        }
        if let index = model.visibleSpaces.firstIndex(of: target) { model.selection = index }
    }

    static func cancelSwap() {
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) { SpaceLifecycleUI.shared.swapping = nil }
    }

    /// Confirmed. The overview stays open; it steps aside (`setOverviewPassThrough`) only while a
    /// move needs the real windows, and comes back with its selection and filter.
    static func confirmSwap() {
        let ui = SpaceLifecycleUI.shared
        guard let request = ui.swapping else { return }
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) { ui.swapping = nil }
        let model = SpacesModel.shared
        guard let source = model.spaces.first(where: { $0.id == request.source }),
              let target = model.spaces.first(where: { $0.id == request.target }) else {
            OverviewFeedback.shared.show(String(localized: "That Space is gone."))
            return
        }
        let sourceName = Store.shared.name(for: source)
        let targetName = Store.shared.name(for: target)
        // Windows shown on every Space stay where they are.
        let sourceWindows = model.windows.filter { $0.spaceIDs == [source.id] }
        let targetWindows = model.windows.filter { $0.spaceIDs == [target.id] }
        OverviewFeedback.shared.show(String(localized: "Swapping “\(sourceName)” and “\(targetName)”…"), isError: false, sticky: true)

        DispatchQueue.global(qos: .userInitiated).async {
            let moves = sourceWindows.map { ($0, target) } + targetWindows.map { ($0, source) }
            let clearScreen = moves.contains { window, space in
                guard case .success(let plan) = WindowMover.plan(window, to: space) else { return false }
                return !plan.isSilent
            }
            if clearScreen { DispatchQueue.main.sync { Panels.shared.setOverviewPassThrough(true) } }
            let failed = moves.filter { window, space in
                if case .success = WindowMover.move(window, to: space) { return false }
                return true
            }.count
            DispatchQueue.main.async {
                if clearScreen { Panels.shared.setOverviewPassThrough(false) }
                Store.shared.swap(source, target)
                model.refresh()
                model.prefetchThumbnails()
                if failed == 0 {
                    OverviewFeedback.shared.show(String(localized: "“\(sourceName)” ↔ “\(targetName)” swapped"), isError: false)
                } else {
                    OverviewFeedback.shared.show(String(localized: "Swapped, but \(failed) windows didn’t move."))
                }
                HotkeyLog.write("overview swap \(source.number)↔\(target.number) windows=\(sourceWindows.count)/\(targetWindows.count) failed=\(failed) clearScreen=\(clearScreen)")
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
                let title = "\(space.number) · \(Store.shared.name(for: space))"
                Button(title) {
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
    /// Where on the destination desktop a drop at `location` (in the modified view, whose size is
    /// given) means, as a unit point of the display — for views that are a miniature of the
    /// desktop (the grid card). Nil elsewhere: the window then keeps its relative position.
    var hint: ((_ location: CGPoint, _ size: CGSize) -> CGPoint?)? = nil

    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onDrop(of: [OverviewDragPayload.contentType], isTargeted: $isTargeted) { providers, location in
                guard let provider = providers.first else { return false }
                let unit = hint?(location, size)
                _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                    guard let data, let string = OverviewDragPayload.string(from: data) else { return }
                    DispatchQueue.main.async {
                        if let id = OverviewDragPayload.windowID(from: string) {
                            guard let window = SpacesModel.shared.windows.first(where: { $0.id == id }) else {
                                OverviewFeedback.shared.show(String(localized: "That window is gone."))
                                return
                            }
                            HotkeyLog.write("overview drop wid=\(id) on space=\(space.number) hint=\(unit.map { "\($0)" } ?? "nil")")
                            OverviewWindowActions.move(window, to: space, hint: unit)
                            return
                        }
                        if let number = OverviewDragPayload.spaceNumber(from: string) {
                            OverviewSpaceActions.requestSwap(ofSpace: number, with: space)
                        }
                    }
                }
                return true
            }
    }
}
