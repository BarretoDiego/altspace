// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Offscreen evidence for the Mission Control surface: PNGs of the real `MissionControlView` on
/// sample data (no `SpacesModel`, no `Store`, an in-memory appearance), rendered through an
/// `NSHostingView` that is never attached to a window. Nothing is read from or written to the
/// person's Application Support, nothing appears on screen.
///
/// Wire to a launch flag next to `--appearance-snapshots`:
///     `--mission-control-snapshots <dir>`
enum MissionControlSnapshots {
    struct Scenario {
        let name: String
        let screen: AppearanceScreen
        let spaces: Int
        var currentIndex = 0
        var emptyCurrent = false
        var preview: Int?
        var drag: DragKind?
        var confirmRemove: Int?
        var deskFocus = false
        var dropOnAdd = false
    }

    enum DragKind {
        case corner, half, eighths, thirds, overSpace(Int)
    }

    static let notch = AppearanceScreen(size: CGSize(width: 1470, height: 956), backingScale: 2,
                                        safeArea: EdgeInsets(top: 32, leading: 0, bottom: 0, trailing: 0),
                                        notchWidth: 185)
    static let ultrawide = AppearanceScreen(size: CGSize(width: 3440, height: 1440), backingScale: 1)

    static let scenarios: [Scenario] = [
        Scenario(name: "3440x1440-3spaces", screen: ultrawide, spaces: 3),
        Scenario(name: "3440x1440-12spaces", screen: ultrawide, spaces: 12, currentIndex: 4),
        Scenario(name: "3440x1440-16spaces", screen: ultrawide, spaces: 16, currentIndex: 9),
        Scenario(name: "1470x956-3spaces", screen: notch, spaces: 3),
        Scenario(name: "1470x956-12spaces", screen: notch, spaces: 12, currentIndex: 2),
        Scenario(name: "1470x956-16spaces", screen: notch, spaces: 16, currentIndex: 15),
        Scenario(name: "1470x956-drag-corner", screen: notch, spaces: 3, drag: .corner),
        Scenario(name: "1470x956-drag-half", screen: notch, spaces: 3, drag: .half),
        Scenario(name: "3440x1440-drag-eighths", screen: ultrawide, spaces: 3, drag: .eighths),
        Scenario(name: "1470x956-drag-thirds", screen: notch, spaces: 4, drag: .thirds),
        Scenario(name: "1470x956-drag-over-space", screen: notch, spaces: 4, drag: .overSpace(2)),
        Scenario(name: "1470x956-drag-over-add", screen: notch, spaces: 4, dropOnAdd: true),
        Scenario(name: "1470x956-empty-space", screen: notch, spaces: 3, emptyCurrent: true),
        Scenario(name: "1470x956-preview-hidden", screen: notch, spaces: 5, preview: 2),
        Scenario(name: "1470x956-confirm-remove", screen: notch, spaces: 5, confirmRemove: 1),
        Scenario(name: "3440x1440-desk-focus", screen: ultrawide, spaces: 6, deskFocus: true),
    ]

    @MainActor
    @discardableResult
    static func render(to dir: URL) -> (files: [URL], failures: [String]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var files: [URL] = []
        var failures: [String] = []
        let store = AppearanceStore(fileURL: nil, appearance: AppearancePresets.appearance(for: .glass))
        for scenario in scenarios {
            let url = dir.appendingPathComponent("mc-\(scenario.name).png")
            if write(scenario, store: store, to: url) { files.append(url) } else { failures.append(scenario.name) }
        }
        SpaceLifecycleUI.shared.confirming = nil
        return (files, failures)
    }

    // MARK: - Sample data

    private static let display = "SAMPLE-DISPLAY"

    private struct SampleApp {
        let bundle: String
        let name: String
        let title: String
        let tint: NSColor
    }

    private static let apps: [SampleApp] = [
        SampleApp(bundle: "com.apple.Safari", name: "Safari", title: "Apple Developer Documentation", tint: .systemBlue),  // l10n-ignore
        SampleApp(bundle: "com.apple.dt.Xcode", name: "Xcode", title: "MissionControlSurface.swift", tint: .systemIndigo),  // l10n-ignore
        SampleApp(bundle: "com.apple.Terminal", name: "Terminal", title: "zsh — 120×40", tint: .darkGray),  // l10n-ignore
        SampleApp(bundle: "com.apple.Notes", name: "Notes", title: "Release checklist", tint: .systemYellow),  // l10n-ignore
        SampleApp(bundle: "com.apple.mail", name: "Mail", title: "Inbox — 3 unread", tint: .systemTeal),  // l10n-ignore
        SampleApp(bundle: "com.apple.finder", name: "Finder", title: "Downloads", tint: .systemGray),  // l10n-ignore
        SampleApp(bundle: "com.apple.Music", name: "Music", title: "Recently Added", tint: .systemPink),  // l10n-ignore
    ]

    /// A running app's pid gives the ghost tiles a real icon; when that app is not running, any
    /// regular app's (only its icon is read), else a generic icon.
    private static func pid(for bundle: String) -> pid_t {
        let running = NSWorkspace.shared.runningApplications
        if let app = running.first(where: { $0.bundleIdentifier == bundle }) { return app.processIdentifier }
        let regular = running.filter { $0.activationPolicy == .regular }
        guard !regular.isEmpty else { return -1 }
        return regular[abs(bundle.hashValue) % regular.count].processIdentifier
    }

    private static func content(for scenario: Scenario) -> MissionControlContent {
        let size = scenario.screen.size
        let bounds = CGRect(origin: .zero, size: size)
        let menuBar = max(24, scenario.screen.safeArea.top)
        let visible = CGRect(x: 0, y: menuBar, width: size.width, height: size.height - menuBar - 70)
        var spaces: [MissionControlContent.Space] = []
        var nextWindow: CGWindowID = 9000
        for index in 0..<scenario.spaces {
            let id = CGSSpaceID(100 + index)
            let ref = SpaceRef(id: id, index: index + 1, displayUUID: display, displayName: "Sample",
                               isFullscreen: false, localNumber: index + 1)
            let empty = (index == scenario.currentIndex && scenario.emptyCurrent) || index % 5 == 4
            let count = empty ? 0 : [4, 2, 3, 1, 3][index % 5]
            var windows: [WindowInfo] = []
            for slot in 0..<count {
                let app = apps[(index * 2 + slot) % apps.count]
                let frame = sampleFrame(slot: slot, count: count, in: visible, seed: index)
                windows.append(WindowInfo(id: nextWindow, pid: pid(for: app.bundle), app: app.name,
                                          title: app.title, frame: frame, spaceIDs: [id]))
                installThumbnail(for: nextWindow, app: app, size: frame.size)
                nextWindow += 1
            }
            let names = ["Main", "Code", "Mail & Chat", "Design", "Music", "Research", "Writing",
                         "Admin", "Testing", "Review", "Calls", "Scratch", "Photos", "Finance", "Travel", "Ops"]
            let name = index < 3 ? "Desktop \(index + 1)" : names[index % names.count]
            spaces.append(MissionControlContent.Space(ref: ref, name: name,
                                                      color: Store.palette[index % Store.palette.count],
                                                      windows: windows, miniature: Array(windows.prefix(6))))
        }
        let currentID = spaces[min(scenario.currentIndex, spaces.count - 1)].id
        var content = MissionControlContent(
            displayUUID: display, displayLabel: "Display 1 · \(scenario.screen.size.width > 2000 ? "LG HDR WQHD" : "Built-in Retina Display")",
            spaces: spaces, currentID: currentID, bounds: bounds, visible: visible, snapVisible: visible)
        if let confirm = scenario.confirmRemove {
            content.removalDetail = "Its \(spaces[confirm].windows.count) windows move to \(spaces[max(0, confirm - 1)].name)."
        }
        return content
    }

    /// Plausible, overlapping window frames inside the usable area.
    private static func sampleFrame(slot: Int, count: Int, in visible: CGRect, seed: Int) -> CGRect {
        let w = visible.width, h = visible.height
        let layouts: [[CGRect]] = [
            [CGRect(x: 0.04, y: 0.05, width: 0.55, height: 0.78), CGRect(x: 0.42, y: 0.18, width: 0.52, height: 0.70),
             CGRect(x: 0.62, y: 0.04, width: 0.30, height: 0.40), CGRect(x: 0.18, y: 0.48, width: 0.34, height: 0.46)],
            [CGRect(x: 0.02, y: 0.02, width: 0.48, height: 0.96), CGRect(x: 0.5, y: 0.02, width: 0.48, height: 0.96)],
            [CGRect(x: 0.08, y: 0.08, width: 0.62, height: 0.72), CGRect(x: 0.55, y: 0.30, width: 0.40, height: 0.62),
             CGRect(x: 0.03, y: 0.55, width: 0.30, height: 0.40)],
        ]
        let fitting = layouts.filter { $0.count >= count }
        let layout = fitting[seed % fitting.count]
        let unit = layout[slot % layout.count]
        return CGRect(x: visible.minX + unit.minX * w, y: visible.minY + unit.minY * h,
                      width: unit.width * w, height: unit.height * h).integral
    }

    /// A drawn stand-in for a capture: title bar, sidebar, content lines, in the app's tint.
    private static func installThumbnail(for id: CGWindowID, app: SampleApp, size: CGSize) {
        let width = 480
        let height = max(80, Int(CGFloat(width) * size.height / max(size.width, 1)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return }
        let w = CGFloat(width), h = CGFloat(height)
        context.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(NSColor(white: 0.90, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: h - 26, width: w, height: 26))
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: 10 + CGFloat(i) * 16, y: h - 18, width: 10, height: 10))
        }
        context.setFillColor(app.tint.withAlphaComponent(0.22).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: w * 0.24, height: h - 26))
        context.setFillColor(app.tint.withAlphaComponent(0.85).cgColor)
        context.fill(CGRect(x: w * 0.30, y: h - 64, width: w * 0.42, height: 14))
        context.setFillColor(NSColor(white: 0.78, alpha: 1).cgColor)
        var y = h - 92
        var row = 0
        while y > 16 {
            let length = [0.62, 0.55, 0.66, 0.40, 0.58][row % 5]
            context.fill(CGRect(x: w * 0.30, y: y, width: w * length, height: 7))
            y -= 18
            row += 1
        }
        guard let image = context.makeImage() else { return }
        let entry = Thumbnails.Entry(image: image, content: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     coverage: 1, at: Date())
        Thumbnails.shared.box(for: id).update(entry)
    }

    // MARK: - Render

    @MainActor
    private static func write(_ scenario: Scenario, store: AppearanceStore, to url: URL) -> Bool {
        let content = content(for: scenario)
        let state = MissionControlState()
        let current = content.space(content.currentID)
        state.reset(selected: content.currentID, keyDisplay: content.displayUUID)
        SpaceLifecycleUI.shared.confirming = scenario.confirmRemove.map { content.spaces[$0].id }
        if let preview = scenario.preview { state.previewID = content.spaces[preview].id }
        if scenario.deskFocus, let first = current?.windows.first {
            state.focus = .desk
            state.selectedWindowID = first.id
        }
        if let kind = scenario.drag, let window = current?.windows.first {
            state.windowDrag = sampleDrag(kind, window: window, content: content, screen: scenario.screen)
            if case .overSpace(let index) = kind { state.dropTarget = .space(content.spaces[index].id) }
            if case .eighths = kind { state.layer = .eighths }
            if case .thirds = kind { state.layer = .thirds }
        }
        if scenario.dropOnAdd, let window = current?.windows.first {
            let pointer = CGPoint(x: scenario.screen.size.width - 140, y: 150)
            state.windowDrag = MissionControlWindowDrag(
                window: window, isLive: true, displayUUID: content.displayUUID, originalFrame: window.frame,
                freeFrame: window.frame, pointer: pointer, pointerGlobal: pointer, grab: .zero,
                slot: .add(display: content.displayUUID), inDesk: false, target: nil, zones: [], lastSnapCenter: nil)
            state.dropTarget = .add(display: content.displayUUID)
        }

        let size = scenario.screen.size
        let root = ZStack {
            wallpaper
            MissionControlView(content: content, state: state, actions: .inert)
        }
        .frame(width: size.width, height: size.height)
        .appearanceScope(.overview, screen: scenario.screen)
        .environment(\.appearance, store)
        .environment(\.appearanceSimulatesMaterial, true)

        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        // Two passes: preferences (bar frames) and GeometryReaders settle after the first layout.
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return false }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let image = rep.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// A drag seeded at a known pointer, resolved through the real snap resolver.
    private static func sampleDrag(_ kind: DragKind, window: WindowInfo, content: MissionControlContent,
                                   screen: AppearanceScreen) -> MissionControlWindowDrag {
        let visible = content.snapVisible
        let layer: MissionControlSnap.Layer
        let center: CGPoint
        switch kind {
        case .corner:
            layer = .edges
            center = CGPoint(x: visible.minX + visible.width * 0.12, y: visible.minY + visible.height * 0.14)
        case .half:
            layer = .edges
            center = CGPoint(x: visible.maxX - visible.width * 0.2, y: visible.midY)
        case .eighths:
            layer = .eighths
            center = CGPoint(x: visible.minX + visible.width * 0.62, y: visible.minY + visible.height * 0.7)
        case .thirds:
            layer = .thirds
            center = CGPoint(x: visible.midX + 40, y: visible.midY)
        case .overSpace:
            layer = .edges
            center = CGPoint(x: visible.midX, y: visible.midY)
        }
        let zones = MissionControlSnap.zones(for: layer, visible: visible, current: window.frame,
                                             gaps: content.gaps, options: content.snapOptions)
        let target = MissionControlSnap.target(center: center, visible: visible, current: window.frame,
                                               layer: layer, gaps: content.gaps, options: content.snapOptions)
        let free = CGRect(x: center.x - window.frame.width / 2, y: center.y - window.frame.height / 2,
                          width: window.frame.width, height: window.frame.height)
        // Rough panel point for the card: the desk sits under the bar, scaled to ~70 %.
        var pointer = CGPoint(x: center.x * 0.72 + screen.size.width * 0.14, y: center.y * 0.62 + 260)
        var inDesk = true
        var slot: MissionControlDropSlot?
        if case .overSpace(let index) = kind {
            pointer = CGPoint(x: screen.size.width / 2 - 60 + CGFloat(index) * 20, y: 150)
            inDesk = false
            slot = .space(content.spaces[index].id)
        }
        return MissionControlWindowDrag(
            window: window, isLive: true, displayUUID: content.displayUUID, originalFrame: window.frame,
            freeFrame: free, pointer: pointer, pointerGlobal: pointer, grab: CGSize(width: 40, height: 20),
            slot: slot, inDesk: inDesk, target: inDesk ? target : nil, zones: inDesk ? zones : [],
            lastSnapCenter: center)
    }

    /// Stands in for the desktop the frost samples: a dark, colourful wallpaper.
    private static var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.16, blue: 0.32),
                                    Color(red: 0.36, green: 0.18, blue: 0.42),
                                    Color(red: 0.86, green: 0.46, blue: 0.32)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color.white.opacity(0.25), .clear], center: .init(x: 0.7, y: 0.3),
                           startRadius: 10, endRadius: 700)
        }
    }
}
