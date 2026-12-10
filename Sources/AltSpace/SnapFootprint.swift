// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The translucent "footprint" that shows where a window will land. One controller for every
/// path: drag-to-edge snap areas (`show`/`hide`), keyboard snaps (`flash`), the modifier zone
/// preview (`showZones`) and the Drag module's snap guides (`showGuides`).
///
/// Panel rules (brief, lesson 1/2): the panel is created per use and destroyed when the
/// footprint goes away (`orderOut` + `contentView = nil` + `close()`), `isReleasedWhenClosed`
/// is false, visibility is our own bookkeeping, and every animation runs inside SwiftUI.
final class SnapFootprint {
    static let shared = SnapFootprint()

    private var panel: SnapFootprintPanel?
    private var model: SnapFootprintModel?
    /// Quartz frame of the screen the current panel covers.
    private var panelScreen: CGRect = .null
    /// What the last show/hide asked for. A pending fade-in only runs if this is still true,
    /// so a hide in the same run-loop turn never flashes the panel back.
    private var wantedVisible = false
    /// Bumped by every show/hide; delayed teardowns and pending fades only run if nothing newer
    /// happened.
    private var generation = 0

    private init() {}

    private var style: SnapFootprintStyle { SnapFootprintStyle(SnapSettings.shared.data) }

    // MARK: Public API (main thread)

    /// Show (or move) the footprint to `frame` (Quartz). Animates between successive frames.
    func show(_ frame: CGRect) {
        guard style.enabled else { return }
        generation += 1
        let model = ensurePanel(for: frame)
        model.guides = []
        model.zones = []
        model.zoneTitles = []
        model.activeZone = nil
        model.animated = style.animate
        model.rect = local(frame)
        if !model.visible { setVisible(model, true) }
    }

    /// Fade out and destroy the panel.
    func hide() {
        guard wantedVisible, let model else { return }
        generation += 1
        let token = generation
        wantedVisible = false
        setVisible(model, false)
        DispatchQueue.main.asyncAfter(deadline: .now() + (style.animate ? 0.22 : 0.0)) { [weak self] in
            guard let self, self.generation == token else { return }
            self.destroy()
        }
    }

    /// Keyboard snap: the footprint appears at `from` (when it is on the same screen), springs to
    /// `to` (~180 ms), holds briefly, then fades away.
    func flash(from: CGRect?, to: CGRect) {
        guard style.enabled else { return }
        generation += 1
        let token = generation
        let model = ensurePanel(for: to)
        model.guides = []
        model.zones = []
        model.zoneTitles = []
        model.activeZone = nil
        let start = from.flatMap { panelScreen.intersects($0) ? $0 : nil } ?? to
        model.animated = false
        model.rect = local(start)
        setVisible(model, true)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, let model = self.model else { return }
            model.animated = self.style.animate
            model.rect = self.local(to)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
            guard let self, self.generation == token else { return }
            self.hide()
        }
    }

    /// Drag with a modifier: show every candidate area and highlight the one under the pointer.
    /// `titles` labels the areas ("Left Third"); when it is omitted the labels are derived from
    /// the layout (thirds, sixths, halves, quarters), which covers the modifier previews.
    func showZones(_ zones: [CGRect], active: Int?, titles: [String]? = nil) {
        guard style.enabled, !zones.isEmpty else { return }
        generation += 1
        let model = ensurePanel(for: zones[0])
        model.guides = []
        model.outlineOnly = false
        model.rect = nil
        model.zones = zones.map(local)
        model.zoneTitles = titles ?? SnapZoneTitles.derive(for: zones)
        model.activeZone = active
        if !model.visible { setVisible(model, true) }
    }

    /// Drag module: thin guide lines (Quartz rects, usually 0-width or 0-height) plus an optional
    /// outline of the snapped frame.
    func showGuides(_ lines: [CGRect], frame: CGRect?) {
        guard style.enabled else { return }
        guard !lines.isEmpty || frame != nil else { hide(); return }
        generation += 1
        let anchor = frame ?? lines[0]
        let model = ensurePanel(for: anchor)
        model.guides = lines.map(local)
        model.zones = []
        model.zoneTitles = []
        model.activeZone = nil
        model.outlineOnly = true
        model.rect = frame.map(local)
        if !model.visible { setVisible(model, true) }
    }

    // MARK: Panel lifecycle

    private func ensurePanel(for frame: CGRect) -> SnapFootprintModel {
        let screens = WindowAX.screens()
        let screen = WindowAX.screen(for: frame, in: screens)?.frame ?? frame
        if let model, panel != nil, screen == panelScreen {
            model.style = style
            model.outlineOnly = false
            return model
        }
        destroy()

        let model = SnapFootprintModel(style: style)
        let panel = SnapFootprintPanel(contentRect: WindowAX.cocoa(fromQuartz: screen),
                                       styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Above normal and floating windows (the drag preview must win over the window being
        // dragged), still below the menu bar, alerts and menus.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        let hosting = NSHostingView(rootView: SnapFootprintView(model: model))
        hosting.frame = NSRect(origin: .zero, size: screen.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(WindowAX.cocoa(fromQuartz: screen), display: false)
        panel.orderFrontRegardless()

        self.panel = panel
        self.model = model
        self.panelScreen = screen
        return model
    }

    private func setVisible(_ model: SnapFootprintModel, _ visible: Bool) {
        wantedVisible = visible
        if visible {
            // Next turn of the run loop, so a freshly created view renders hidden first and fades
            // in. `generation` and `wantedVisible` make a same-tick hide cancel it (no flashing).
            let token = generation
            DispatchQueue.main.async { [weak self, weak model] in
                guard let self, self.generation == token, self.wantedVisible else { return }
                model?.visible = true
            }
        } else {
            model.visible = false
        }
    }

    private func destroy() {
        if let panel {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panel = nil
        model = nil
        panelScreen = .null
        wantedVisible = false
    }

    private func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -panelScreen.minX, dy: -panelScreen.minY)
    }
}

private final class SnapFootprintPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Style

struct SnapFootprintStyle: Equatable {
    var enabled: Bool
    var animate: Bool
    var blur: Bool
    var opacity: Double
    var colorHex: String?

    init(_ data: SnapSettingsData) {
        enabled = data.showFootprint
        animate = data.animateFootprint
        blur = data.blurFootprint
        opacity = data.footprintOpacity
        colorHex = data.footprintColorHex
    }

    var color: Color {
        guard let hex = colorHex, let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
        else { return Color.accentColor }
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

// MARK: - Zone labels

/// Names for the modifier preview when the caller does not send its own titles. Positions come
/// from the rectangles, so a portrait display ("Top Third") reads right too.
/// English names (catalog keys); `SnapZoneShape` shows them with `loc(_:)`.
enum SnapZoneTitles {
    static func derive(for zones: [CGRect]) -> [String] {
        guard zones.count >= 2, zones.count <= 6 else { return [] }
        let ordered = zones.enumerated().sorted { lhs, rhs in
            abs(lhs.element.minY - rhs.element.minY) > 2
                ? lhs.element.minY < rhs.element.minY
                : lhs.element.minX < rhs.element.minX
        }.map(\.offset)
        var titles = [String](repeating: "", count: zones.count)

        // Distinct rows by minY, left to right inside each row.
        var rows: [[Int]] = []
        for index in ordered {
            let y = zones[index].minY
            if let last = rows.last, let firstIndex = last.first, abs(zones[firstIndex].minY - y) <= 2 {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        let sortedRows = rows.map { $0.sorted { zones[$0].minX < zones[$1].minX } }

        // One zone per row: a column (portrait display, stacked thirds/halves).
        if sortedRows.allSatisfy({ $0.count == 1 }) {
            let names: [String]
            switch sortedRows.count {
            case 2: names = ["Top Half", "Bottom Half"]
            case 3: names = ["Top Third", "Middle Third", "Bottom Third"]
            case 4: names = ["Top", "Upper Middle", "Lower Middle", "Bottom"]
            default: names = []
            }
            for (rowIndex, row) in sortedRows.enumerated() where rowIndex < names.count { titles[row[0]] = names[rowIndex] }
            return titles
        }

        if sortedRows.count == 1 {
            let names = horizontalNames(sortedRows[0].count)
            for (position, index) in sortedRows[0].enumerated() where position < names.count { titles[index] = names[position] }
        } else {
            let vertical = sortedRows.count == 2 ? ["Top", "Bottom"] : ["Top", "Middle", "Bottom"]
            let columnNames: [String]
            switch sortedRows.map(\.count).max() ?? 1 {
            case 3: columnNames = ["Left", "Center", "Right"]
            case 2: columnNames = ["Left", "Right"]
            default: columnNames = []
            }
            for (rowIndex, row) in sortedRows.enumerated() {
                let rowName = rowIndex < vertical.count ? vertical[rowIndex] : ""
                for (position, index) in row.enumerated() where position < columnNames.count {
                    titles[index] = rowName.isEmpty ? columnNames[position] : "\(rowName) \(columnNames[position])"
                }
            }
        }
        return titles
    }

    private static func horizontalNames(_ count: Int) -> [String] {
        switch count {
        case 1: return ["Full"]
        case 2: return ["Left", "Right"]
        case 3: return ["Left Third", "Center Third", "Right Third"]
        case 4: return ["Left Quarter", "Second Quarter", "Third Quarter", "Right Quarter"]
        default: return []
        }
    }
}

// MARK: - SwiftUI

final class SnapFootprintModel: ObservableObject {
    @Published var rect: CGRect?
    @Published var guides: [CGRect] = []
    /// Drag zones (thirds/sixths): every candidate at once, with the one under the cursor active.
    @Published var zones: [CGRect] = []
    @Published var zoneTitles: [String] = []
    @Published var activeZone: Int?
    @Published var visible = false
    @Published var outlineOnly = false
    @Published var style: SnapFootprintStyle
    var animated = true

    init(style: SnapFootprintStyle) { self.style = style }
}

private struct SnapFootprintView: View {
    @ObservedObject var model: SnapFootprintModel

    private var motion: Animation? {
        guard model.style.animate, model.animated else { return nil }
        return .spring(response: 0.18, dampingFraction: 0.86)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(model.zones.enumerated()), id: \.offset) { index, zone in
                SnapZoneShape(active: model.activeZone == index,
                              accent: model.style.color,
                              title: index < model.zoneTitles.count ? model.zoneTitles[index] : nil)
                    .frame(width: max(1, zone.width - 8), height: max(1, zone.height - 8))
                    .offset(x: zone.minX + 4, y: zone.minY + 4)
            }
            if let rect = model.rect {
                SnapFootprintShape(style: model.style, outlineOnly: model.outlineOnly)
                    .frame(width: max(1, rect.width), height: max(1, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
                    .scaleEffect(model.visible ? 1 : 0.97, anchor: .center)
            }
            ForEach(Array(model.guides.enumerated()), id: \.offset) { _, line in
                Rectangle()
                    .fill(model.style.color.opacity(0.9))
                    .frame(width: max(2, line.width), height: max(2, line.height))
                    .offset(x: line.minX - (line.width < 2 ? 1 : 0), y: line.minY - (line.height < 2 ? 1 : 0))
            }
        }
        .opacity(model.visible ? 1 : 0)
        .animation(motion, value: model.rect)
        .animation(model.style.animate ? .easeOut(duration: 0.12) : nil, value: model.activeZone)
        .animation(model.style.animate ? .easeOut(duration: 0.16) : nil, value: model.visible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One candidate area in the modifier preview: the whole area reads as "the window will cover
/// this", the active one gets a 2 px accent border and its label. A thin dark halo keeps the
/// edge visible over light wallpapers without a blur.
private struct SnapZoneShape: View {
    let active: Bool
    let accent: Color
    let title: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(Color.black.opacity(active ? 0.10 : 0.16))
            shape.strokeBorder(Color.black.opacity(0.30), lineWidth: active ? 3 : 2)
            shape.strokeBorder(active ? accent : Color.white.opacity(0.55), lineWidth: active ? 2 : 1)
            if let title, !title.isEmpty {
                Text(loc(title))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(active ? 1 : 0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(active ? 0.55 : 0.32)))
                    .padding(10)
            }
        }
    }
}

private struct SnapFootprintShape: View {
    let style: SnapFootprintStyle
    let outlineOnly: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            if style.blur && !outlineOnly {
                SnapBlurView().clipShape(shape)
            }
            if !outlineOnly {
                shape.fill(style.color.opacity(style.opacity))
            }
            shape.strokeBorder(style.color.opacity(min(1, style.opacity + 0.45)), lineWidth: outlineOnly ? 2 : 2.5)
        }
    }
}

private struct SnapBlurView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
