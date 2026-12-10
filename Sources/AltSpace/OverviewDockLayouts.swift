// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices
import SwiftUI

// MARK: - Catalog (pure)

/// A whole-desktop arrangement offered under a desktop's dock: one unit rectangle per window, in
/// dock order (the first icon takes the first slot). Unit rects are fractions of the display's
/// usable frame, top-left origin like `SnapGeometry`.
struct OverviewDockLayout: Identifiable, Equatable {
    let id: String
    let title: String
    let slots: [CGRect]
    /// A free-floating window (Centered): its rect is not a tile, so Snap's tile gaps do not apply.
    var floats: Bool = false
}

/// The layouts the dock's arrange button offers, chosen by how many windows the desktop holds.
enum OverviewDockLayouts {
    /// Past this many windows a tiled desktop is a wall of slivers that apps refuse (minimum sizes).
    static let maxWindows = 9

    static func options(for count: Int) -> [OverviewDockLayout] {
        let third = 1.0 / 3
        switch count {
        case 1:
            return [
                OverviewDockLayout(id: "fill", title: String(localized: "Fill"), slots: [CGRect(x: 0, y: 0, width: 1, height: 1)]),
                // The catalog's own "Centered" rectangle, so it matches the Snap preset of that name.
                OverviewDockLayout(id: "center", title: String(localized: "Center"), slots: [CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)],
                                   floats: true),
            ]
        case 2:
            return [
                OverviewDockLayout(id: "halves", title: String(localized: "Side by Side"), slots: columns(2)),
                OverviewDockLayout(id: "stacked", title: String(localized: "Stacked"), slots: rows(2, in: CGRect(x: 0, y: 0, width: 1, height: 1))),
                OverviewDockLayout(id: "main-side", title: String(localized: "Main + Side"),
                                   slots: [CGRect(x: 0, y: 0, width: 2 * third, height: 1),
                                           CGRect(x: 2 * third, y: 0, width: third, height: 1)]),
            ]
        case 3:
            return [
                mainAndStack(count: 3),
                OverviewDockLayout(id: "columns", title: String(localized: "Thirds"), slots: columns(3)),
                // Main window in the middle third-and-a-half: the ultrawide favourite.
                OverviewDockLayout(id: "center-stage", title: String(localized: "Center Stage"),
                                   slots: [CGRect(x: 0.25, y: 0, width: 0.5, height: 1),
                                           CGRect(x: 0, y: 0, width: 0.25, height: 1),
                                           CGRect(x: 0.75, y: 0, width: 0.25, height: 1)]),
            ]
        case 4:
            return [grid(count: 4), mainAndStack(count: 4),
                    OverviewDockLayout(id: "columns", title: String(localized: "Columns"), slots: columns(4))]
        case 5...maxWindows:
            var result = [grid(count: count), mainAndStack(count: count)]
            if count <= 6 { result.append(OverviewDockLayout(id: "columns", title: String(localized: "Columns"), slots: columns(count))) }
            return result
        default:
            return []
        }
    }

    /// First window on the left half, the others stacked on the right.
    private static func mainAndStack(count: Int) -> OverviewDockLayout {
        let main = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let stack = rows(count - 1, in: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        return OverviewDockLayout(id: "main-stack", title: String(localized: "Main + Stack"), slots: [main] + stack)
    }

    /// Near-square grid; a short last row stretches across, so the whole screen is used.
    private static func grid(count: Int) -> OverviewDockLayout {
        let columns = Int(Double(count).squareRoot().rounded(.up))
        let rowCount = Int((Double(count) / Double(columns)).rounded(.up))
        var slots: [CGRect] = []
        for row in 0..<rowCount {
            let inRow = min(columns, count - row * columns)
            for column in 0..<inRow {
                slots.append(CGRect(x: Double(column) / Double(inRow), y: Double(row) / Double(rowCount),
                                    width: 1 / Double(inRow), height: 1 / Double(rowCount)))
            }
        }
        return OverviewDockLayout(id: "grid", title: String(localized: "Grid"), slots: slots)
    }

    private static func columns(_ count: Int) -> [CGRect] {
        (0..<count).map { CGRect(x: Double($0) / Double(count), y: 0, width: 1 / Double(count), height: 1) }
    }

    private static func rows(_ count: Int, in box: CGRect) -> [CGRect] {
        (0..<count).map {
            CGRect(x: box.minX, y: box.minY + box.height * Double($0) / Double(count),
                   width: box.width, height: box.height / Double(count))
        }
    }

    /// The point frame for one slot on a display whose Snap usable frame is `visible`, through
    /// Snap's own geometry: tiles keep the person's gaps exactly like a Snap shortcut would.
    static func frame(for slot: CGRect, floats: Bool, visible: CGRect, gaps: SnapGaps) -> CGRect {
        floats ? SnapGeometry.frame(unit: slot, in: SnapGeometry.container(visible, gaps: gaps))
               : SnapGeometry.frame(unit: slot, in: visible, gaps: gaps)
    }
}

// MARK: - Arrange sheet state

/// Which desktop's Arrange sheet is open, the slot order the person set in it (by reordering the
/// window strip or dropping an icon on a slot), the keyboard focus in its layout gallery and the
/// layout picked for a desktop that is not on screen. Dock order is slot order; while the sheet is
/// open the dock follows it.
///
/// Shared rather than view state: the overview's key monitor (`OverviewArrangeKeys`) drives the
/// same focus and actions as the mouse, and every panel must agree on which sheet is open.
final class OverviewDockUI: ObservableObject {
    static let shared = OverviewDockUI()

    /// What the sheet draws against, read once when it opens: these are system calls (screen
    /// list, Stage Manager preference, the Accessibility trust check), not something to repeat
    /// on every render.
    struct Context: Equatable {
        /// The display's usable frame (Quartz, Snap's own) — previews use its aspect ratio.
        let visible: CGRect
        let gaps: SnapGaps
        let displayName: String
        let trusted: Bool
    }

    /// The desktop the sheet arranges, resolved from the live model on every read.
    struct Target {
        let space: SpaceRef
        /// Slot order.
        let windows: [WindowInfo]
        let isCurrent: Bool
        /// Empty while `unavailable` is set.
        let options: [OverviewDockLayout]
        let unavailable: OverviewDockArranger.Unavailable?
    }

    @Published private(set) var arranging: CGSSpaceID?
    @Published private(set) var order: [CGWindowID] = []
    @Published private(set) var context: Context?
    /// Index into the gallery that the arrow keys move; nil until the keyboard is used.
    @Published var focused: Int?
    /// The layout picked on a desktop that is not on screen, waiting for "Go There & Arrange" or
    /// "Arrange When I Open It".
    @Published private(set) var chosen: String?
    /// The strip item being dragged, so the strip can reorder live as it passes over the others
    /// (a drop target cannot read a drag's payload before the drop).
    var stripDragging: CGWindowID?

    func toggleArrange(_ space: SpaceRef, windows: [WindowInfo]) {
        let opening = arranging != space.id
        let context = opening ? Self.readContext(for: space) : nil
        withAnimation(AppearanceStore.shared.motion.spring(response: 0.3) ?? AppearanceStore.shared.motion.ease(0.14)) {
            arranging = opening ? space.id : nil
            order = opening ? windows.map(\.id) : []
            self.context = context
            focused = nil
            chosen = nil
        }
        stripDragging = nil
    }

    func close() {
        guard arranging != nil else { return }
        withAnimation(AppearanceStore.shared.motion.ease(0.14)) {
            arranging = nil
            order = []
            context = nil
            focused = nil
            chosen = nil
        }
        stripDragging = nil
    }

    /// A new overview opens with the sheet closed (no animation: nothing is on screen yet).
    func reset() {
        if arranging != nil { arranging = nil }
        if !order.isEmpty { order = [] }
        if context != nil { context = nil }
        if focused != nil { focused = nil }
        if chosen != nil { chosen = nil }
        stripDragging = nil
    }

    func ordered(_ windows: [WindowInfo], for space: SpaceRef) -> [WindowInfo] {
        arranging == space.id ? Self.resolved(order, windows: windows) : windows
    }

    /// The open sheet's desktop as the model knows it now; nil when closed or the desktop is gone.
    func target(model: SpacesModel = .shared) -> Target? {
        guard let id = arranging, let space = model.spaces.first(where: { $0.id == id }) else { return nil }
        // Every window up to one past the layout limit (the card draws 8): a ninth window has a
        // layout, a tenth says "too many" instead of being left out.
        let windows = Self.resolved(order, windows: model.cardWindows(for: space, limit: OverviewDockLayouts.maxWindows + 1))
        let isCurrent = model.displays.first { $0.uuid == space.displayUUID }?.currentSpaceID == space.id
        let unavailable = OverviewDockArranger.unavailable(snapSwitchedOn: SnapModule.isSwitchedOn, snapActive: SnapModule.isEnabled,
                                                            trusted: context?.trusted ?? true, isFullscreen: space.isFullscreen,
                                                            windowCount: windows.count)
        return Target(space: space, windows: windows, isCurrent: isCurrent,
                      options: unavailable == nil ? OverviewDockLayouts.options(for: windows.count) : [],
                      unavailable: unavailable)
    }

    /// Re-reads the trust flag (after "Grant Access") without closing the sheet.
    func refreshContext() {
        guard let id = arranging, let space = SpacesModel.shared.spaces.first(where: { $0.id == id }) else { return }
        context = Self.readContext(for: space)
    }

    private static func readContext(for space: SpaceRef) -> Context {
        let bounds = SpacesModel.shared.displayBounds(uuid: space.displayUUID) ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visible = WindowAX.screen(for: bounds, in: SnapSettings.shared.screens())?.visible ?? bounds
        return Context(visible: visible, gaps: SnapSettings.shared.data.gaps,
                       displayName: Design.cleanDisplayName(space.displayName), trusted: WindowAX.isTrusted)
    }

    // MARK: Slot order

    /// An icon dropped on slot `index`: it takes that slot and the window there takes its place.
    /// Returns false for a window that is not on this desktop.
    @discardableResult
    func assign(_ id: CGWindowID, toSlot index: Int, windows: [WindowInfo]) -> Bool {
        let current = Self.resolved(order, windows: windows).map(\.id)
        guard current.contains(id) else { return false }
        let next = Self.assigning(id, toSlot: index, in: current)
        withAnimation(WindowDragMotion.gate(AppearanceStore.shared.motion.spring(response: 0.24))) { order = next }
        return true
    }

    /// The strip's drag: the window moves to `index` and the ones between shift over, like
    /// reordering a Dock (a slot drop swaps instead, since both windows are in view there).
    func move(_ id: CGWindowID, toIndex index: Int, windows: [WindowInfo]) {
        let current = Self.resolved(order, windows: windows).map(\.id)
        let next = Self.moving(id, toIndex: index, in: current)
        guard next != current else { return }
        withAnimation(WindowDragMotion.gate(AppearanceStore.shared.motion.spring(response: 0.24))) { order = next }
    }

    // MARK: Actions (mouse and keyboard share them)

    /// On screen it applies at once and the sheet closes; elsewhere the click picks the layout
    /// (again: unpicks it) and the footer asks when.
    func activate(_ layout: OverviewDockLayout, in target: Target) {
        if let index = target.options.firstIndex(where: { $0.id == layout.id }), focused != nil { focused = index }
        switch OverviewDockArranger.timing(isCurrent: target.isCurrent) {
        case .now:
            close()
            OverviewDockArranger.apply(layout, windows: target.windows, on: target.space)
        case .later:
            withAnimation(AppearanceStore.shared.motion.ease(0.12)) { chosen = chosen == layout.id ? nil : layout.id }
        }
    }

    /// Return: the focused layout, like a click. Off screen, Return on the layout already picked
    /// is the primary action ("Go There & Arrange").
    func activateFocused(in target: Target) {
        guard let index = focused, target.options.indices.contains(index) else {
            if !target.options.isEmpty { focused = 0 }
            return
        }
        let layout = target.options[index]
        if !target.isCurrent, chosen == layout.id {
            goThere(in: target)
        } else {
            activate(layout, in: target)
        }
    }

    func chosenLayout(in target: Target) -> OverviewDockLayout? {
        chosen.flatMap { id in target.options.first { $0.id == id } }
    }

    func goThere(in target: Target) {
        guard let layout = chosenLayout(in: target) else { return }
        close()
        WindowLanding.shared.goAndArrange(layout, windows: target.windows, on: target.space)
    }

    func arrangeOnOpen(in target: Target) {
        guard let layout = chosenLayout(in: target) else { return }
        close()
        WindowLanding.shared.applyOnOpen(layout, windows: target.windows, on: target.space)
    }

    // MARK: Pure (selftest)

    static func assigning(_ id: CGWindowID, toSlot index: Int, in order: [CGWindowID]) -> [CGWindowID] {
        guard let from = order.firstIndex(of: id), order.indices.contains(index), from != index else { return order }
        var result = order
        result.swapAt(from, index)
        return result
    }

    /// `id` taken out and put back at `index`; unknown windows and out-of-range indices change nothing.
    static func moving(_ id: CGWindowID, toIndex index: Int, in order: [CGWindowID]) -> [CGWindowID] {
        guard let from = order.firstIndex(of: id), order.indices.contains(index), from != index else { return order }
        var result = order
        result.remove(at: from)
        result.insert(id, at: index)
        return result
    }

    /// `order` applied to the windows the desktop has now: gone windows drop out, new ones go last.
    static func resolved(_ order: [CGWindowID], windows: [WindowInfo]) -> [WindowInfo] {
        let byID = windows.reduce(into: [CGWindowID: WindowInfo]()) { $0[$1.id] = $0[$1.id] ?? $1 }
        let known = Set(order)
        return order.compactMap { byID[$0] } + windows.filter { !known.contains($0.id) }
    }
}

// MARK: - Arranging

enum OverviewDockArranger {
    /// When a chosen layout runs: at once on a desktop that is on screen; on any other one the
    /// person picks "Go There & Arrange" or "Arrange When I Open It".
    ///
    /// Never a direct write to a desktop that is not on screen: AX frame writes to a window on a
    /// hidden Space are ignored by some apps, pull the window onto the visible Space in others,
    /// and land unseen in the rest. The Mission Control surface refuses it for the same reason
    /// (`endDrag`); `WindowLanding` holds the layout until the desktop is shown.
    enum Timing: Equatable { case now, later }

    static func timing(isCurrent: Bool) -> Timing { isCurrent ? .now : .later }

    /// Why a desktop can't be arranged. The sheet shows it as its empty state; the dock's ⊞
    /// tooltip uses `reason`.
    enum Unavailable: Equatable {
        case snapOff, snapPaused, noAccessibility, fullscreen, empty, tooMany(Int)

        var title: String {
            switch self {
            case .snapOff: return String(localized: "Snap is off")
            case .snapPaused: return String(localized: "Snap is paused")
            case .noAccessibility: return String(localized: "Accessibility is off")
            case .fullscreen: return String(localized: "Full-screen Space")
            case .empty: return String(localized: "No windows")
            case .tooMany: return String(localized: "Too many windows")
            }
        }

        /// One line for the sheet's empty state.
        var detail: String {
            switch self {
            case .snapOff: return String(localized: "Desktop layouts use Snap’s tiles and gaps. Turn Snap on to arrange this desktop.")
            case .snapPaused: return String(localized: "Snap waits while Rectangle runs. Quit Rectangle to arrange desktops here.")
            case .noAccessibility: return String(localized: "AltSpace needs Accessibility access to move and resize other apps’ windows.")
            case .fullscreen: return String(localized: "A full-screen Space holds one app and arranges itself.")
            case .empty: return String(localized: "This desktop has no windows to arrange.")
            case .tooMany(let count):
                return String(localized: "Layouts arrange up to \(OverviewDockLayouts.maxWindows) windows; this desktop has \(count).")
            }
        }

        /// Short form for tooltips and the feedback chip.
        var reason: String {
            switch self {
            case .snapOff: return String(localized: "Turn on Snap in Settings › Windows to arrange desktops.")
            case .snapPaused: return String(localized: "Snap is paused while Rectangle runs.")
            case .noAccessibility: return String(localized: "Accessibility is off — enable it to arrange windows.")
            case .fullscreen: return String(localized: "A full-screen Space arranges itself.")
            case .empty: return String(localized: "No windows to arrange.")
            case .tooMany: return String(localized: "Snap layouts arrange up to \(OverviewDockLayouts.maxWindows) windows.")
            }
        }

        var symbol: String {
            switch self {
            case .snapOff, .snapPaused: return "rectangle.split.2x2"
            case .noAccessibility: return "lock.shield"
            case .fullscreen: return "arrow.up.left.and.arrow.down.right"
            case .empty: return "macwindow"
            case .tooMany: return "square.stack.3d.up"
            }
        }
    }

    static func unavailable(snapSwitchedOn: Bool, snapActive: Bool, trusted: Bool, isFullscreen: Bool,
                            windowCount: Int) -> Unavailable? {
        if !snapActive { return snapSwitchedOn ? .snapPaused : .snapOff }
        if !trusted { return .noAccessibility }
        if isFullscreen { return .fullscreen }
        if windowCount == 0 { return .empty }
        if windowCount > OverviewDockLayouts.maxWindows { return .tooMany(windowCount) }
        return nil
    }

    /// Why the arrange button can't act on this desktop, or nil when it can.
    static func unavailableReason(snapEnabled: Bool, isFullscreen: Bool, windowCount: Int) -> String? {
        unavailable(snapSwitchedOn: snapEnabled, snapActive: snapEnabled, trusted: true,
                    isFullscreen: isFullscreen, windowCount: windowCount)?.reason
    }

    /// AX writes into other apps run here, one arrangement at a time: each window costs a few
    /// round trips with a 1 s timeout, and a busy app must not freeze the overview (the same
    /// reason `SwitcherAX` keeps its IPC off the main thread).
    private static let queue = DispatchQueue(label: "app.altspace.overview.arrange", qos: .userInitiated)

    /// Places `windows` (slot order) into `layout`'s slots with Snap's gaps and `WindowAX`'s
    /// safety rules (fullscreen skipped, fixed sizes anchored, minimum sizes slid back on screen).
    /// The frame each window had is remembered, so Snap's Restore puts it back.
    ///
    /// Called on main: the checks, the target frames and the feedback stay there; the AX work
    /// runs on `queue` and reports back to main.
    static func apply(_ layout: OverviewDockLayout, windows: [WindowInfo], on space: SpaceRef) {
        dispatchPrecondition(condition: .onQueue(.main))
        let feedback = OverviewFeedback.shared
        let name = Store.shared.name(for: space)
        guard SnapModule.isEnabled else { feedback.show(String(localized: "Snap is off.")); return }
        guard WindowAX.isTrusted else {
            feedback.show(String(localized: "Accessibility is off — enable it to arrange windows."))
            return
        }
        // Re-checked here: the desktop on screen can change while the sheet is open.
        guard CGS.shared.currentSpaceID(on: space.displayUUID) == space.id else {
            feedback.show(String(localized: "Go to \(name) to arrange its windows."))
            return
        }
        guard let bounds = SpacesModel.shared.displayBounds(uuid: space.displayUUID) else {
            feedback.show(String(localized: "That display is gone."))
            return
        }
        let visible = WindowAX.screen(for: bounds, in: SnapSettings.shared.screens())?.visible ?? bounds
        let gaps = SnapSettings.shared.data.gaps
        // Snap's settings are main-thread state: read the ignore list before leaving main.
        let ignored = Set(SnapSettings.shared.data.ignoredApps)
        let jobs = zip(windows, layout.slots).map { window, slot in
            (window: window, target: OverviewDockLayouts.frame(for: slot, floats: layout.floats, visible: visible, gaps: gaps))
        }

        // A slow app can take a second per window: say something is happening meanwhile.
        feedback.show(String(localized: "Arranging \(name)…"), isError: false, sticky: true)
        queue.async {
            var placed: [(handle: WindowAX.Window, before: CGRect?)] = []
            var refused: [String] = []
            for job in jobs {
                let window = job.window
                guard let element = WindowAX.element(pid: window.pid, windowID: window.id) else {
                    refused.append(window.app)
                    continue
                }
                let handle = WindowAX.Window(element: element, pid: window.pid, windowID: window.id)
                guard !(handle.bundleID.map(ignored.contains) ?? false), !WindowAX.isMinimized(handle) else {
                    refused.append(window.app)
                    continue
                }
                AXUIElementSetMessagingTimeout(element, 1.0)
                let before = WindowAX.frame(of: handle)
                guard let actual = WindowAX.apply(job.target, to: handle, visible: visible) else {
                    refused.append(window.app)
                    continue
                }
                placed.append((handle, before))
                HotkeyLog.write("overview arrange wid=\(window.id) app=\(window.app) layout=\(layout.id) target=\(job.target.integral) actual=\(actual.integral)")
            }

            DispatchQueue.main.async {
                // Restore memory is main-thread state.
                for item in placed { if let before = item.before { WindowAX.rememberRestoreFrame(before, for: item.handle) } }
                if refused.isEmpty {
                    feedback.show(String(localized: "Arranged \(name) · \(layout.title)"), isError: false)
                } else {
                    let apps = Array(Set(refused)).sorted().joined(separator: ", ")
                    feedback.show(String(localized: "Arranged \(placed.count) of \(windows.count) — \(apps) didn’t accept a new frame."))
                }
                // AX confirms each write before the WindowServer list republishes it: refresh now
                // and once more a beat later, then recapture at the new sizes.
                let model = SpacesModel.shared
                model.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    model.refresh()
                    Thumbnails.shared.refresh(windows.map(\.id), maxPixels: 900) {}
                    model.prefetchThumbnails()
                }
            }
        }
    }
}

// MARK: - "Layout on open" badge

/// On a card whose desktop has a layout waiting for it ("Apply when I open it"): what will run,
/// and an "×" that drops it.
struct PendingLayoutBadge: View {
    let space: SpaceRef

    @ObservedObject private var placement = WindowLanding.shared
    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    var body: some View {
        ZStack {
            if let pending = placement.pendingLayout(for: space.id) {
                HStack(spacing: 5) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: style.type.size(9), weight: .semibold))
                        .foregroundStyle(style.accent)
                    Text("\(pending.title) on open")
                        .font(style.type.micro)
                        .foregroundStyle(style.primaryText)
                        .lineLimit(1)
                    Button {
                        WindowLanding.shared.cancelLayout(for: space.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: style.type.size(8), weight: .bold))
                            .foregroundStyle(hovering ? style.primaryText : style.secondaryText)
                            .frame(width: style.type.size(9.5) + 6, height: style.type.size(9.5) + 6)
                            .background(Circle().fill(hovering ? style.selectedFill : .clear))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering = $0 }
                    .help("Don’t apply \(pending.title) when \(Store.shared.name(for: space)) opens")
                    .accessibilityLabel("Cancel layout on open")
                }
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: style.type.size(9.5) + 12)
                .hudSurface(style, in: Capsule())
                .transition(style.motion.reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(pending.title) layout applies when this desktop opens")
            }
        }
        .animation(style.motion.ease(0.15), value: placement.pendingLayout(for: space.id))
    }
}
