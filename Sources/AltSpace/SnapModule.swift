// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox

/// Snap (Rectangle-style window tiling): keyboard actions, repeat behaviour, restore memory,
/// drag-to-edge snap areas and the "Window" menu.
///
/// Lead wiring:
/// - `SnapModule.carbonBindings()` → append to the CarbonHotKeys table (empty while Snap is off).
///   Put them BEFORE AltSpace's own bindings and drop `SnapModule.overriddenAltSpaceShortcutIDs()`
///   from AltSpace's list: on a collision the person's Rectangle binding wins.
/// - `SnapModule.onChange` → re-register hot keys / rebuild menus.
/// - `SnapModule.makeMenuItem()` → the "Window" submenu for the status menu.
enum SnapModule {
    /// Set by the lead: called whenever bindings or the enabled flag change.
    static var onChange: (() -> Void)?

    /// On and not paused (Rectangle running): everything Snap does checks this.
    static var isEnabled: Bool { WindowModules.shared.snapActive }

    /// The person's switch, paused or not. Ownership of key combinations follows this, so a
    /// pause never hands Snap's keys to AltSpace's own colliding shortcuts (Rectangle has them).
    static var isSwitchedOn: Bool { WindowModules.shared.snapEnabled }

    /// True while the settings view records a Snap shortcut: bindings are withdrawn so the
    /// typed combination reaches the recorder instead of firing.
    private(set) static var hotKeysSuspended = false

    static func suspendHotKeys(_ suspended: Bool) {
        guard suspended != hotKeysSuspended else { return }
        hotKeysSuspended = suspended
        onChange?()
    }

    /// Hot keys for every enabled, assigned Snap shortcut. Empty while the module is off.
    static func carbonBindings() -> [CarbonHotKeys.Binding] {
        guard isEnabled, !hotKeysSuspended else { return [] }
        return SnapShortcutStore.shared.registrable.compactMap { item in
            guard let code = item.keyCode else { return nil }
            let action = item.action
            return CarbonHotKeys.Binding(keyCode: code, carbonModifiers: item.carbonFlags, id: "snap.\(action.rawValue)") {
                SnapEngine.shared.perform(action)
            }
        }
    }

    /// AltSpace `ShortcutStore` ids whose combination Snap takes over while it is on.
    static func overriddenAltSpaceShortcutIDs() -> Set<String> {
        isSwitchedOn ? SnapShortcutStore.shared.overriddenAltSpaceIDs : []
    }

    /// Run an action on the focused window (also usable from deep links / the MCP server).
    static func perform(_ action: SnapAction) { SnapEngine.shared.perform(action) }

    static func notifyChange() {
        SnapAreaTracker.shared.update()
        onChange?()
    }

    // MARK: Menu

    /// "Window" item with a submenu listing every action with its shortcut and layout glyph.
    /// Build it fresh each time the status menu opens (shortcuts may have changed).
    static func makeMenuItem(title: String = "Window") -> NSMenuItem {
        let item = NSMenuItem(title: loc(title), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
        item.submenu = makeMenu()
        item.isEnabled = isEnabled
        return item
    }

    static func makeMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Window"))
        menu.autoenablesItems = false
        let groupsInline: [SnapAction.Group] = [.halves, .corners, .thirds]
        let groupsSubmenu: [SnapAction.Group] = [.fourths, .sixths, .eighths]
        let groupsAfter: [SnapAction.Group] = [.size, .move, .display]

        func add(_ action: SnapAction, to menu: NSMenu) {
            menu.addItem(menuItem(for: action))
        }
        for group in groupsInline {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            SnapAction.allCases.filter { $0.group == group }.forEach { add($0, to: menu) }
        }
        menu.addItem(.separator())
        for group in groupsSubmenu {
            let sub = NSMenu(title: loc(group.rawValue))
            sub.autoenablesItems = false
            SnapAction.allCases.filter { $0.group == group }.forEach { add($0, to: sub) }
            let parent = NSMenuItem(title: loc(group.rawValue), action: nil, keyEquivalent: "")
            parent.image = SnapGlyphImage.image(for: group == .fourths ? .firstFourth
                                                : group == .sixths ? .topLeftSixth : .topLeftEighth)
            parent.submenu = sub
            menu.addItem(parent)
        }
        for group in groupsAfter {
            menu.addItem(.separator())
            SnapAction.allCases.filter { $0.group == group }.forEach { add($0, to: menu) }
        }
        let customs = SnapCustomPresets.shared.items.filter(\.enabled)
        if !customs.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: String(localized: "Your Presets"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for preset in customs {
                let item = NSMenuItem(title: preset.name, action: #selector(SnapMenuTarget.performPreset(_:)), keyEquivalent: "")
                item.target = SnapMenuTarget.shared
                item.representedObject = preset.id
                if let code = preset.keyCode {
                    item.keyEquivalent = SnapKeys.name(code).lowercased()
                    item.keyEquivalentModifierMask = SnapKeys.cocoa(fromCarbon: preset.carbonFlags)
                }
                menu.addItem(item)
            }
        }
        if !isEnabled {
            menu.items.forEach { $0.isEnabled = false }
        }
        return menu
    }

    private static func menuItem(for action: SnapAction) -> NSMenuItem {
        let item = NSMenuItem(title: loc(action.title), action: #selector(SnapMenuTarget.perform(_:)), keyEquivalent: "")
        item.target = SnapMenuTarget.shared
        item.representedObject = action.rawValue
        item.image = SnapGlyphImage.image(for: action)
        if let shortcut = SnapShortcutStore.shared.item(action), shortcut.enabled,
           let code = shortcut.keyCode, let key = SnapKeys.keyEquivalent(code) {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = SnapKeys.cocoa(fromCarbon: shortcut.carbonFlags)
        }
        item.isEnabled = isEnabled
        return item
    }
}

private final class SnapMenuTarget: NSObject {
    static let shared = SnapMenuTarget()
    @objc func perform(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = SnapAction(rawValue: raw) else { return }
        // Let the menu close first so the previously focused app is front again.
        DispatchQueue.main.async { SnapEngine.shared.perform(action) }
    }

    @objc func performPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        DispatchQueue.main.async { SnapModule.performPreset(id: id) }
    }
}

// MARK: - Glyphs

enum SnapGlyphImage {
    /// SF Symbol for actions that are not a tile.
    static func symbol(for action: SnapAction) -> String? {
        switch action {
        case .larger: return "arrow.up.left.and.arrow.down.right"
        case .smaller: return "arrow.down.right.and.arrow.up.left"
        case .restore: return "arrow.uturn.backward"
        case .nextDisplay: return "rectangle.righthalf.inset.filled.arrow.right"
        case .previousDisplay: return "rectangle.lefthalf.inset.filled.arrow.left"
        case .moveLeft: return "arrow.left.to.line"
        case .moveRight: return "arrow.right.to.line"
        case .moveUp: return "arrow.up.to.line"
        case .moveDown: return "arrow.down.to.line"
        default: return nil
        }
    }

    /// Unit tile drawn inside the screen outline (top-left origin).
    static func tile(for action: SnapAction) -> CGRect? {
        switch action {
        case .almostMaximize: return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        case .maximizeHeight: return CGRect(x: 0.33, y: 0, width: 0.34, height: 1)
        case .center: return CGRect(x: 0.25, y: 0.22, width: 0.5, height: 0.56)
        default: return action.landscapeTile
        }
    }

    private static var cache: [SnapAction: NSImage] = [:]

    static func image(for action: SnapAction) -> NSImage? {
        if let cached = cache[action] { return cached }
        let image: NSImage?
        if let name = symbol(for: action) {
            image = NSImage(systemSymbolName: name, accessibilityDescription: loc(action.title))?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        } else if let tile = tile(for: action) {
            image = NSImage(size: NSSize(width: 18, height: 13), flipped: true) { bounds in
                let outer = bounds.insetBy(dx: 0.75, dy: 0.75)
                let outline = NSBezierPath(roundedRect: outer, xRadius: 2.2, yRadius: 2.2)
                NSColor.black.setStroke()
                outline.lineWidth = 1.2
                outline.stroke()
                let inner = outer.insetBy(dx: 1.6, dy: 1.6)
                let fill = NSRect(x: inner.minX + tile.minX * inner.width, y: inner.minY + tile.minY * inner.height,
                                  width: tile.width * inner.width, height: tile.height * inner.height)
                    .insetBy(dx: 0.35, dy: 0.35)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: fill, xRadius: 1, yRadius: 1).fill()
                return true
            }
            image?.accessibilityDescription = loc(action.title)
        } else {
            image = nil
        }
        image?.isTemplate = true
        if let image { cache[action] = image }
        return image
    }
}

// MARK: - Engine

/// Executes actions on the focused (or a given) window. Main thread only.
final class SnapEngine {
    static let shared = SnapEngine()

    /// Last placement per window: repeat detection, unsnap restore, display hops.
    struct Record {
        /// Action whose geometry the window has now (nil for a drawn preset).
        let action: SnapAction?
        /// Drawn preset's unit rectangle (nil for an action).
        let unit: CGRect?
        /// What the person triggered: an action raw value or "preset:<id>" (repeat detection).
        let trigger: String
        let frame: CGRect
        let cycle: Int
    }

    private(set) var records: [String: Record] = [:]

    private init() {}

    private var settings: SnapSettingsData { SnapSettings.shared.data }

    func perform(_ action: SnapAction) {
        guard SnapModule.isEnabled, WindowAX.isTrusted else { return }
        // A shortcut ends any Drag gesture its modifiers started (⌥⌘ arrows share keys with
        // the Drag defaults some people pick), so the drag cannot pull the window back.
        DragShiftModule.shared.cancelGesture()
        guard let window = WindowAX.frontWindow() else { NSSound.beep(); return }
        perform(action, on: window)
    }

    /// Halves and edge moves that hop to the adjacent display when repeated, and what they
    /// become there (Rectangle: left half twice = right half of the display on the left).
    private static let displayHops: [SnapAction: (forward: Bool, becomes: SnapAction)] = [
        .leftHalf: (false, .rightHalf), .rightHalf: (true, .leftHalf),
        .moveLeft: (false, .moveRight), .moveRight: (true, .moveLeft),
    ]

    func perform(_ action: SnapAction, on window: WindowAX.Window) {
        guard !SnapSettings.shared.isIgnored(bundleID: window.bundleID),
              !WindowAX.isFullscreen(window), !WindowAX.isMinimized(window),
              let current = WindowAX.frame(of: window) else { return }
        AXUIElementSetMessagingTimeout(window.element, 1.0)
        let screens = SnapSettings.shared.screens()
        guard let screen = WindowAX.screen(for: current, in: screens),
              let index = screens.firstIndex(of: screen) else { return }

        let record = records[window.key]
        let snappedNow = record.map { SnapGeometry.approximatelyEqual($0.frame, current) } ?? false
        let repeated = snappedNow && record?.trigger == action.rawValue

        // Restore
        if action == .restore {
            guard let original = WindowAX.restoreFrame(for: window) else { NSSound.beep(); return }
            apply(original, to: window, from: current, visible: nil, record: nil)
            WindowAX.forgetRestoreFrame(for: window)
            records[window.key] = nil
            return
        }

        // Next / previous display
        if action == .nextDisplay || action == .previousDisplay {
            guard screens.count > 1 else { return }
            let targetIndex = SnapGeometry.adjacentIndex(from: index, count: screens.count, forward: action == .nextDisplay)
            hop(window, current: current, to: screens[targetIndex], record: snappedNow ? record : nil)
            return
        }

        var actionToRun = action
        var cycle = 0
        var targetScreen = screen

        if repeated, let record {
            func cycleSizes() {
                switch action.group {
                case .halves where action != .centerHalf, .corners:
                    cycle = record.cycle + 1
                case .thirds:
                    actionToRun = Self.nextThird(after: record.action ?? action)
                default:
                    break
                }
            }
            func hopAdjacent() -> Bool {
                guard screens.count > 1, record.action == action, let hop = Self.displayHops[action] else { return false }
                targetScreen = screens[SnapGeometry.adjacentIndex(from: index, count: screens.count, forward: hop.forward)]
                actionToRun = hop.becomes
                return true
            }
            switch settings.repeatMode {
            case .none:
                break
            case .cycleSizes:
                cycleSizes()
            case .adjacentDisplay:
                _ = hopAdjacent()
            case .adjacentDisplayOrCycle:
                if Self.displayHops[action] == nil { cycleSizes() } else { _ = hopAdjacent() }
            case .cycleDisplays:
                if screens.count > 1, record.action == action, action.landscapeTile != nil {
                    targetScreen = screens[SnapGeometry.adjacentIndex(from: index, count: screens.count, forward: true)]
                }
            }
        }

        HotkeyLog.write("snap perform action=\(actionToRun.rawValue) cycle=\(cycle) screen=\(Int(targetScreen.visible.width))x\(Int(targetScreen.visible.height))")
        var options = settings.geometryOptions
        options.cycle = cycle
        guard let target = SnapGeometry.frame(for: actionToRun, in: targetScreen.visible, current: current,
                                              gaps: settings.gaps, options: options) else { return }
        if !snappedNow || WindowAX.restoreFrame(for: window) == nil {
            WindowAX.rememberRestoreFrame(current, for: window)
        }
        apply(target, to: window, from: current, visible: targetScreen.visible,
              record: Record(action: actionToRun, unit: nil, trigger: action.rawValue, frame: target, cycle: cycle))
    }

    private static func nextThird(after action: SnapAction) -> SnapAction {
        switch action {
        case .firstThird: return .centerThird
        case .centerThird: return .lastThird
        case .lastThird: return .firstThird
        case .firstTwoThirds: return .centerTwoThirds
        case .centerTwoThirds: return .lastTwoThirds
        case .lastTwoThirds: return .firstTwoThirds
        default: return action
        }
    }

    /// Move to another display: re-run the snapped action (or drawn preset) there; a window Snap
    /// did not place is centred keeping its size, like Rectangle.
    private func hop(_ window: WindowAX.Window, current: CGRect, to target: WindowAX.Screen, record: Record?) {
        var options = settings.geometryOptions
        var frame = SnapGeometry.frame(centering: current, on: target.visible)
        if let record, let action = record.action, action.landscapeTile != nil || action == .almostMaximize {
            options.cycle = record.cycle
            frame = SnapGeometry.frame(for: action, in: target.visible, current: current,
                                       gaps: settings.gaps, options: options) ?? frame
        } else if let record, let unit = record.unit {
            frame = SnapGeometry.frame(unit: unit, in: target.visible, gaps: settings.gaps)
        }
        apply(frame, to: window, from: current, visible: target.visible,
              record: record.map { Record(action: $0.action, unit: $0.unit, trigger: $0.trigger, frame: frame, cycle: $0.cycle) })
    }

    private func apply(_ target: CGRect, to window: WindowAX.Window, from current: CGRect,
                       visible: CGRect?, record: Record?) {
        HotkeyLog.write("snap apply target=\(Int(target.origin.x)),\(Int(target.origin.y)) \(Int(target.width))x\(Int(target.height)) from=\(Int(current.width))x\(Int(current.height))")
        SnapFootprint.shared.flash(from: current, to: target)
        let actual = WindowAX.apply(target, to: window, visible: visible) ?? target
        if let record {
            remember(Record(action: record.action, unit: record.unit, trigger: record.trigger, frame: actual, cycle: record.cycle),
                     for: window)
        }
    }

    private func remember(_ record: Record, for window: WindowAX.Window) {
        records[window.key] = record
        if records.count > 400 { records.removeAll() }
    }

    /// A drawn preset: tiled with the Snap gaps, remembered like an action (Restore, unsnap by
    /// dragging, and a repeat that moves it to the next display in the display repeat modes).
    func applyPreset(id: String, unit: CGRect, to window: WindowAX.Window) {
        guard !SnapSettings.shared.isIgnored(bundleID: window.bundleID),
              !WindowAX.isFullscreen(window), !WindowAX.isMinimized(window),
              let current = WindowAX.frame(of: window) else { NSSound.beep(); return }
        AXUIElementSetMessagingTimeout(window.element, 1.0)
        let screens = SnapSettings.shared.screens()
        guard let screen = WindowAX.screen(for: current, in: screens),
              let index = screens.firstIndex(of: screen) else { return }
        let trigger = "preset:\(id)"
        let record = records[window.key]
        let snappedNow = record.map { SnapGeometry.approximatelyEqual($0.frame, current) } ?? false
        var targetScreen = screen
        if snappedNow, record?.trigger == trigger, screens.count > 1,
           [.adjacentDisplay, .cycleDisplays, .adjacentDisplayOrCycle].contains(settings.repeatMode) {
            targetScreen = screens[SnapGeometry.adjacentIndex(from: index, count: screens.count, forward: true)]
        }
        let target = SnapGeometry.frame(unit: unit, in: targetScreen.visible, gaps: settings.gaps)
        if !snappedNow || WindowAX.restoreFrame(for: window) == nil {
            WindowAX.rememberRestoreFrame(current, for: window)
        }
        apply(target, to: window, from: current, visible: targetScreen.visible,
              record: Record(action: nil, unit: unit, trigger: trigger, frame: target, cycle: 0))
    }

    /// Snap areas: apply a dropped action and remember the pre-drag frame for Restore/unsnap.
    func applyDropped(_ action: SnapAction, to window: WindowAX.Window, preDragFrame: CGRect, target: CGRect,
                      visible: CGRect) {
        if WindowAX.restoreFrame(for: window) == nil || records[window.key] == nil {
            WindowAX.rememberRestoreFrame(preDragFrame, for: window)
        }
        let actual = WindowAX.apply(target, to: window, visible: visible) ?? target
        remember(Record(action: action, unit: nil, trigger: action.rawValue, frame: actual, cycle: 0), for: window)
    }

    /// The window was snapped by us and still has that size.
    func snappedRecord(for window: WindowAX.Window, size: CGSize) -> Record? {
        guard let record = records[window.key],
              abs(record.frame.width - size.width) <= 4, abs(record.frame.height - size.height) <= 4 else { return nil }
        return record
    }

    func forget(_ window: WindowAX.Window) {
        records[window.key] = nil
        WindowAX.forgetRestoreFrame(for: window)
    }
}

// MARK: - Deep-link names (`altspace://snap/…`)

extension SnapAction {
    /// Resolves the names people and scripts actually write: the raw value (`leftHalf`),
    /// `left-half`, `left_half`, `Left Half`, and the short forms `docs/PARITY.md` documents
    /// (`left`, `top-right`, `left-third`, `maximize`, `center`, `restore`…). Anything else
    /// returns nil so the router can say so instead of doing nothing.
    static func linkName(_ raw: String) -> SnapAction? {
        let key = linkKey(raw)
        guard !key.isEmpty else { return nil }
        if let exact = allCases.first(where: { linkKey($0.rawValue) == key }) { return exact }
        return linkAliases[key]
    }

    /// Lowercase alphanumerics only: `left-half`, `left_half`, `leftHalf` and `Left Half` all
    /// collapse to `lefthalf`.
    static func linkKey(_ raw: String) -> String {
        raw.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    /// Short names for the actions whose raw value is not what a script would guess.
    private static let linkAliases: [String: SnapAction] = {
        var map: [String: SnapAction] = [:]
        func add(_ action: SnapAction, _ names: String...) {
            for name in names { map[linkKey(name)] = action }
        }
        add(.leftHalf, "left", "half-left", "lefthalf-screen")
        add(.rightHalf, "right", "half-right")
        add(.topHalf, "top", "half-top", "upperhalf")
        add(.bottomHalf, "bottom", "half-bottom", "lowerhalf")
        add(.centerHalf, "middlehalf", "center-half-screen")
        add(.topLeft, "top-left-quarter", "nw", "upperleft")
        add(.topRight, "top-right-quarter", "ne", "upperright")
        add(.bottomLeft, "bottom-left-quarter", "sw", "lowerleft")
        add(.bottomRight, "bottom-right-quarter", "se", "lowerright")
        add(.firstThird, "left-third", "third1", "third-left", "first-third")
        add(.centerThird, "middle-third", "third2", "center-third-screen")
        add(.lastThird, "right-third", "third3", "third-right", "last-third")
        add(.firstTwoThirds, "left-two-thirds", "two-thirds-left")
        add(.centerTwoThirds, "center-two-thirds", "middle-two-thirds")
        add(.lastTwoThirds, "right-two-thirds", "two-thirds-right")
        add(.firstFourth, "first-quarter", "quarter1", "left-quarter")
        add(.secondFourth, "second-quarter", "quarter2")
        add(.thirdFourth, "third-quarter", "quarter3")
        add(.lastFourth, "fourth-quarter", "last-quarter", "quarter4", "right-quarter")
        add(.firstThreeFourths, "left-three-fourths", "three-fourths-left")
        add(.lastThreeFourths, "right-three-fourths", "three-fourths-right")
        add(.maximize, "max", "full", "fullscreen", "full-size", "fill")
        add(.almostMaximize, "almost", "almost-full", "almost-full-screen")
        add(.maximizeHeight, "max-height", "full-height")
        add(.center, "centre", "middle", "middle-screen", "move-to-center")
        add(.restore, "unsnap", "undo", "original")
        add(.larger, "bigger", "grow")
        add(.smaller, "shrink", "reduce")
        add(.nextDisplay, "next-display", "display-next", "next-monitor", "next-screen")
        add(.previousDisplay, "previous-display", "display-previous", "previous-monitor", "previous-screen")
        add(.moveLeft, "left-edge", "edge-left", "move-to-left-edge")
        add(.moveRight, "right-edge", "edge-right", "move-to-right-edge")
        add(.moveUp, "top-edge", "edge-top", "move-to-top-edge")
        add(.moveDown, "bottom-edge", "edge-bottom", "move-to-bottom-edge")
        return map
    }()
}


// MARK: - Snap areas (drag a window to an edge)

/// Watches left-button drags system-wide. Only the window under the cursor is read, once when a
/// drag starts and a few times until it is clear the window itself is moving; after that every
/// mouse event is pure arithmetic (edge test + footprint update).
///
/// Layers while a window is dragged: no modifier = the edge areas (halves at the edges, quarters
/// at the corners, as configured); ⌥ thirds; ⌃ sixths; ⌥⌃ eighths. Pressing or releasing a
/// modifier mid-drag switches the layer at once, without waiting for the mouse to move.
///
/// Living with macOS: the parts of a drag that macOS's own tiling answers (side edges and
/// corners, the top edge, ⌥) are left to it (`SnapDragGate`), read once per drag. Nothing is
/// done while one of AltSpace's surfaces or the native Mission Control / App Exposé is up, on a
/// native full-screen window, or when the drop lands while the native overview is open.
final class SnapAreaTracker {
    static let shared = SnapAreaTracker()

    private var monitors: [Any] = []

    private enum Phase { case idle, pending, probing, tracking, ignored }
    private var phase: Phase = .idle
    private var downPoint: CGPoint = .zero
    private var window: WindowAX.Window?
    private var startFrame: CGRect = .zero
    private var lastProbe: TimeInterval = 0
    private var probes = 0
    private var screens: [WindowAX.Screen] = []
    private var currentAction: SnapAction?
    private var currentTarget: CGRect?
    private var currentVisible: CGRect = .zero
    private var currentEdge: SnapEdge?
    /// Modifier layer shown now (`.edges` when none), and its highlighted zone.
    private var layer: SnapZoneLayer = .edges
    private var layerScreen: CGRect = .null
    private var activeZone: Int?
    /// macOS tiling as read when this drag started tracking.
    private var native = NativeTiling.State.allOff

    private init() {}

    /// Install or remove the mouse monitors to match the settings (idempotent).
    func update() {
        let want = SnapModule.isEnabled && SnapSettings.shared.data.dragToSnap
        if want && monitors.isEmpty {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] in self?.mouseDown($0) }) { monitors.append(m) }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged], handler: { [weak self] _ in self?.mouseDragged() }) { monitors.append(m) }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in self?.mouseUp() }) { monitors.append(m) }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged], handler: { [weak self] _ in self?.flagsChanged() }) { monitors.append(m) }
        } else if !want && !monitors.isEmpty {
            monitors.forEach { NSEvent.removeMonitor($0) }
            monitors.removeAll()
            reset()
        }
    }

    private func reset() {
        if currentAction != nil || layer != .edges { SnapFootprint.shared.hide() }
        layer = .edges
        layerScreen = .null
        activeZone = nil
        phase = .idle
        window = nil
        currentAction = nil
        currentTarget = nil
        currentEdge = nil
        probes = 0
    }

    private func mouseDown(_ event: NSEvent) {
        reset()
        // WindowMover carries windows between Spaces by dragging their title bar: that drag is
        // AltSpace's own and must not unsnap, resize or preview anything.
        if let cg = event.cgEvent, WindowMover.isSynthetic(cg) { phase = .ignored; return }
        // A click inside one of our surfaces (overview, Mission Control, switcher…) is theirs.
        if AltSpaceSurfaces.anyVisible { phase = .ignored; return }
        downPoint = WindowAX.mouseLocation
        phase = .pending
    }

    private func flagsChanged() {
        guard phase == .tracking else { return }
        updateArea(at: WindowAX.mouseLocation)
    }

    private func mouseDragged() {
        if WindowMover.isSynthesizingInput { phase = .ignored }
        let point = WindowAX.mouseLocation
        switch phase {
        case .idle, .ignored:
            return
        case .pending:
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 3 else { return }
            guard !AltSpaceSurfaces.anyVisible, !WindowAX.nativeOverviewIsUp,
                  let hit = WindowAX.window(at: downPoint), WindowAX.isManageable(hit),
                  !SnapSettings.shared.isIgnored(bundleID: hit.bundleID),
                  !WindowAX.isFullscreen(hit), let frame = WindowAX.frame(of: hit) else {
                phase = .ignored
                return
            }
            window = hit
            startFrame = frame
            lastProbe = ProcessInfo.processInfo.systemUptime
            probes = 0
            phase = .probing
        case .probing:
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastProbe > 0.05, let window else { return }
            lastProbe = now
            probes += 1
            guard let frame = WindowAX.frame(of: window) else { phase = .ignored; return }
            let moved = frame.origin != startFrame.origin
            let sameSize = abs(frame.width - startFrame.width) < 1 && abs(frame.height - startFrame.height) < 1
            if moved && sameSize {
                beginTracking(window, frame: frame, cursor: point)
            } else if !sameSize || probes > 8 {
                phase = .ignored // a resize, a text selection, or a drag inside the window
            }
        case .tracking:
            updateArea(at: point)
        }
    }

    private func beginTracking(_ window: WindowAX.Window, frame: CGRect, cursor: CGPoint) {
        phase = .tracking
        screens = SnapSettings.shared.screens()
        native = NativeTiling.read()
        WindowModules.shared.noteNativeTiling(native)
        // Dragging a window we snapped gives it back its earlier size, under the cursor.
        if SnapSettings.shared.data.restoreSizeOnUnsnap,
           SnapEngine.shared.snappedRecord(for: window, size: frame.size) != nil,
           let original = WindowAX.restoreFrame(for: window), WindowAX.isResizable(window) {
            let ratio = frame.width > 0 ? (cursor.x - frame.minX) / frame.width : 0.5
            let origin = CGPoint(x: cursor.x - original.width * ratio, y: frame.minY)
            WindowAX.setFrame(window, CGRect(origin: origin, size: original.size), resize: true)
            startFrame = CGRect(origin: startFrame.origin, size: original.size)
            SnapEngine.shared.forget(window)
        }
        updateArea(at: cursor)
    }

    private func updateArea(at point: CGPoint) {
        let settings = SnapSettings.shared.data
        guard let screen = WindowAX.screen(containing: point, in: screens) else { return }
        let flags = NSEvent.modifierFlags
        // ⌥ with macOS's ⌥ accelerator on: the system's zones are showing; stay out entirely.
        if SnapDragGate.inert(option: flags.contains(.option), native: native) {
            clearArea()
            return
        }
        let wanted = SnapZoneLayer.layer(option: flags.contains(.option), control: flags.contains(.control))

        // Modifier layers work anywhere on the screen, not only at edges.
        if wanted != .edges, SnapDragGate.allowsLayer(wanted, native: native) {
            let zones = SnapAreaGeometry.zones(for: wanted, visible: screen.visible, current: startFrame,
                                               gaps: settings.gaps, options: settings.geometryOptions)
            let previous = wanted == layer && screen.frame == layerScreen ? activeZone : nil
            if let index = SnapAreaGeometry.zoneIndex(at: point, in: zones, previous: previous) {
                let changed = index != activeZone || wanted != layer || screen.frame != layerScreen
                layer = wanted
                layerScreen = screen.frame
                activeZone = index
                currentEdge = nil
                currentAction = zones[index].action
                currentTarget = zones[index].rect
                currentVisible = screen.visible
                if changed {
                    if settings.hapticFeedback {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    SnapFootprint.shared.showZones(zones.map(\.rect), active: index, titles: zones.map(\.title))
                }
                return
            }
        }
        if layer != .edges {
            layer = .edges
            layerScreen = .null
            activeZone = nil
            currentAction = nil
            currentTarget = nil
            SnapFootprint.shared.hide()
        }

        guard let edge = SnapAreaGeometry.edge(at: point, screenFrame: screen.frame,
                                               margin: CGFloat(settings.snapMargin),
                                               corner: CGFloat(settings.cornerSize),
                                               screens: screens.map(\.frame), previous: currentEdge),
              SnapDragGate.allowsEdge(edge, native: native) else {
            currentEdge = nil
            if currentAction != nil {
                currentAction = nil
                currentTarget = nil
                SnapFootprint.shared.hide()
            }
            return
        }
        currentEdge = edge
        let choice = settings.choice(for: edge, portrait: screen.isPortrait)
        guard let action = SnapAreaGeometry.action(for: choice, at: point, screenFrame: screen.frame,
                                                   shortEdge: CGFloat(settings.shortEdgeSize), prior: currentAction,
                                                   margin: CGFloat(settings.snapMargin)),
              let target = SnapGeometry.frame(for: action, in: screen.visible, current: startFrame,
                                              gaps: settings.gaps, options: settings.geometryOptions) else {
            if currentAction != nil { currentAction = nil; currentTarget = nil; SnapFootprint.shared.hide() }
            return
        }
        guard action != currentAction || target != currentTarget else { return }
        currentAction = action
        currentTarget = target
        currentVisible = screen.visible
        if settings.hapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        SnapFootprint.shared.show(target)
    }

    /// Drops whatever area or layer is showing (the drag goes on).
    private func clearArea() {
        if currentAction != nil || layer != .edges { SnapFootprint.shared.hide() }
        layer = .edges
        layerScreen = .null
        activeZone = nil
        currentEdge = nil
        currentAction = nil
        currentTarget = nil
    }

    private func mouseUp() {
        defer { reset() }
        guard phase == .tracking, let window, let target = currentTarget, let action = currentAction else { return }
        // The drop opened (or landed in) Mission Control / App Exposé, or one of our surfaces:
        // the window is being moved by the system, not snapped.
        if WindowAX.nativeOverviewIsUp || AltSpaceSurfaces.anyVisible {
            SnapFootprint.shared.hide()
            return
        }
        let visible = currentVisible
        let preDrag = startFrame
        SnapFootprint.shared.hide()
        currentAction = nil
        layer = .edges
        // Let the window server finish the drag before writing the frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            SnapEngine.shared.applyDropped(action, to: window, preDragFrame: preDrag, target: target, visible: visible)
        }
    }
}
