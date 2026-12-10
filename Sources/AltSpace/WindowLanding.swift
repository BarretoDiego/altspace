// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices
import Combine
import SwiftUI

// MARK: - Planner (pure)

/// Where a window the person just moved to another desktop should land on it. Pure: no AppKit,
/// no AX, no WindowServer; every rect is global Quartz (top-left origin, y down), like
/// `SnapGeometry`, so negative coordinates (displays left of / above the primary) just work.
///
/// The rules, in order:
/// 1. Dropped near an edge or a corner of a desktop miniature with Snap on: that half or quarter,
///    through Snap's own geometry (so its gaps apply).
/// 2. Otherwise the window keeps its size and relative position (scaled down proportionally when
///    it crosses to a smaller display), centred on the drop point when there is one, and always
///    fully inside the usable frame.
/// 3. If that spot is mostly covered by the windows already there, the free spot with the least
///    overlap wins — at full size first, then shrinking step by step to a sensible minimum.
/// 4. When the result is (nearly) the frame the window already has, nothing moves: no jumpy nudges.
enum WindowLandingPlanner {
    struct Input {
        /// Usable frame of the destination display (menu bar, Dock, Stage Manager strip removed).
        var visible: CGRect
        /// The window's frame now (after the move).
        var frame: CGRect
        /// The frame it had before the move, and the usable frame of the display it was on. Only
        /// used when that display is not the destination, to carry the window across proportionally.
        var origin: CGRect? = nil
        var source: CGRect? = nil
        /// Frames of the windows already on the destination desktop (the moved one excluded).
        var others: [CGRect] = []
        /// Where it was dropped, as a unit point (0…1) of `visible`. Nil when unknown.
        var hint: CGPoint? = nil
        var snapEnabled = false
        var gaps: SnapGaps = .none
    }

    enum Reason: Equatable, CustomStringConvertible {
        case snapped(SnapAction)
        /// Moved to a spot with (much) less overlap, possibly smaller.
        case freeSpot(scale: CGFloat)
        /// Kept its relative position: mapped across displays, put on the drop point and/or kept on screen.
        case kept

        var description: String {
            switch self {
            case .snapped(let action): return "snapped(\(action.rawValue))"
            case .freeSpot(let scale): return String(format: "freeSpot(%.2f)", scale)
            case .kept: return "kept"
            }
        }
    }

    struct Plan: Equatable {
        let frame: CGRect
        let reason: Reason
    }

    /// Unit band along each edge of a desktop miniature that means "snap to that side".
    static let edgeBand: CGFloat = 0.14
    /// How far along an edge counts as its corner (with the band on the other axis).
    static let cornerReach: CGFloat = 0.26
    /// Above this fraction covered by other windows, the spot is worth leaving.
    static let heavyOverlap: CGFloat = 0.3
    /// At or below this fraction covered, a spot counts as free.
    static let freeEnough: CGFloat = 0.08
    /// A shrink never goes below this (or the window's own size, if smaller)…
    static let minimumSize = CGSize(width: 480, height: 320)
    /// …nor below this fraction of the usable frame.
    static let minimumFraction: CGFloat = 0.3
    /// Uniform shrink steps tried when no free spot fits the full size.
    static let shrinkSteps: [CGFloat] = [0.85, 0.72, 0.6, 0.5]
    /// Moves smaller than this (every edge, points) are not worth doing.
    static let stillTolerance: CGFloat = 6

    static func plan(_ input: Input) -> Plan? {
        let visible = input.visible
        guard visible.width > 40, visible.height > 40, input.frame.width > 1, input.frame.height > 1 else { return nil }

        // 1. An explicit drop on an edge or corner.
        if input.snapEnabled, let hint = input.hint, let action = edgeAction(at: hint),
           let rect = SnapGeometry.frame(for: action, in: visible, current: input.frame, gaps: input.gaps) {
            return settle(rect, current: input.frame, reason: .snapped(action))
        }

        // 2. Size and relative position, on screen.
        var base = carried(input)
        var desired = CGPoint(x: base.midX, y: base.midY)
        if let hint = input.hint {
            desired = point(hint, in: visible)
            base = SnapGeometry.keepInside(base.offsetBy(dx: desired.x - base.midX, dy: desired.y - base.midY), visible)
        }

        // 3. Away from the windows already there.
        let obstacles = Self.union(of: input.others.compactMap { other -> CGRect? in
            let clipped = other.intersection(visible)
            return clipped.isNull || clipped.width < 40 || clipped.height < 40 ? nil : clipped
        })
        let coverage = covered(base, by: obstacles)
        if coverage > heavyOverlap,
           let spot = freeSpot(size: base.size, near: desired, in: visible, obstacles: obstacles,
                               gap: max(0, input.gaps.inner), current: coverage) {
            return settle(spot.frame, current: input.frame, reason: .freeSpot(scale: spot.scale))
        }
        return settle(base, current: input.frame, reason: .kept)
    }

    // MARK: Pieces (internal for the selftest)

    /// The half or quarter a unit drop point asks for, or nil in the middle.
    static func edgeAction(at point: CGPoint, band: CGFloat = edgeBand) -> SnapAction? {
        let left = point.x < band, right = point.x > 1 - band
        let top = point.y < band, bottom = point.y > 1 - band
        let nearLeft = point.x < cornerReach, nearRight = point.x > 1 - cornerReach
        let nearTop = point.y < cornerReach, nearBottom = point.y > 1 - cornerReach
        if (left || top) && nearLeft && nearTop { return .topLeft }
        if (right || top) && nearRight && nearTop { return .topRight }
        if (left || bottom) && nearLeft && nearBottom { return .bottomLeft }
        if (right || bottom) && nearRight && nearBottom { return .bottomRight }
        if left { return .leftHalf }
        if right { return .rightHalf }
        if top { return .topHalf }
        if bottom { return .bottomHalf }
        return nil
    }

    /// The window with its size and relative position on the destination: mapped proportionally
    /// from another display (never grown, shrunk only by how much smaller the destination is),
    /// kept where it is on the same display, centred when it is nowhere near the destination.
    /// Always shrunk uniformly to fit and kept inside `visible`.
    static func carried(_ input: Input) -> CGRect {
        let visible = input.visible
        var rect = input.frame
        if let origin = input.origin, let source = input.source, source.width > 0, source.height > 0,
           !SnapGeometry.approximatelyEqual(source, visible, tolerance: 1) {
            let scale = min(1, visible.width / source.width, visible.height / source.height)
            let size = CGSize(width: origin.width * scale, height: origin.height * scale)
            let center = CGPoint(x: visible.minX + (origin.midX - source.minX) / source.width * visible.width,
                                 y: visible.minY + (origin.midY - source.minY) / source.height * visible.height)
            rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        } else if area(rect.intersection(visible)) < area(rect) * 0.5 {
            // Mostly off this display and nothing to map from: the middle is the honest answer.
            rect = CGRect(x: visible.midX - rect.width / 2, y: visible.midY - rect.height / 2,
                          width: rect.width, height: rect.height)
        }
        let fit = min(1, visible.width / rect.width, visible.height / rect.height)
        if fit < 1 {
            rect = CGRect(x: rect.midX - rect.width * fit / 2, y: rect.midY - rect.height * fit / 2,
                          width: rect.width * fit, height: rect.height * fit)
        }
        return SnapGeometry.keepInside(rect, visible)
    }

    /// Fraction of `rect` covered by `obstacles` (disjoint rects, see `union(of:)`).
    static func covered(_ rect: CGRect, by obstacles: [CGRect]) -> CGFloat {
        let total = area(rect)
        guard total > 0 else { return 0 }
        return min(1, obstacles.reduce(0) { $0 + area($1.intersection(rect)) } / total)
    }

    /// The area covered by `rects` as disjoint rectangles (coordinate compression, then each row's
    /// covered cells merged), so overlap is counted once however many windows pile up there.
    static func union(of rects: [CGRect]) -> [CGRect] {
        let rects = rects.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard rects.count > 1 else { return rects }
        let xs = Array(Set(rects.flatMap { [$0.minX, $0.maxX] })).sorted()
        let ys = Array(Set(rects.flatMap { [$0.minY, $0.maxY] })).sorted()
        var cells: [CGRect] = []
        for row in 0..<(ys.count - 1) {
            let y0 = ys[row], y1 = ys[row + 1]
            var start: CGFloat?
            for column in 0..<(xs.count - 1) {
                let mid = CGPoint(x: (xs[column] + xs[column + 1]) / 2, y: (y0 + y1) / 2)
                let inside = rects.contains { $0.contains(mid) }
                if inside, start == nil { start = xs[column] }
                if !inside, let from = start {
                    cells.append(CGRect(x: from, y: y0, width: xs[column] - from, height: y1 - y0))
                    start = nil
                }
            }
            if let from = start, let last = xs.last {
                cells.append(CGRect(x: from, y: y0, width: last - from, height: y1 - y0))
            }
        }
        return cells
    }

    /// The least covered spot for a window of `size` (or a uniformly smaller one) near `desired`.
    /// Full size wins when it is free enough; otherwise the first shrink that is; otherwise the
    /// least covered candidate overall, but only if it is clearly better than staying (`current`).
    static func freeSpot(size: CGSize, near desired: CGPoint, in visible: CGRect, obstacles: [CGRect],
                         gap: CGFloat, current: CGFloat) -> (frame: CGRect, scale: CGFloat)? {
        let minWidth = min(size.width, max(minimumSize.width, visible.width * minimumFraction))
        let minHeight = min(size.height, max(minimumSize.height, visible.height * minimumFraction))
        var best: (frame: CGRect, scale: CGFloat, coverage: CGFloat)?
        for scale in [1] + shrinkSteps {
            let candidate = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            if scale < 1, candidate.width < minWidth || candidate.height < minHeight { break }
            guard let spot = bestSpot(size: candidate, near: desired, in: visible, obstacles: obstacles, gap: gap) else { continue }
            if spot.coverage <= freeEnough { return (spot.frame, scale) }
            // A smaller window has to earn it: only clearly less covered than the bigger one.
            if best == nil || spot.coverage < best!.coverage - 0.1 { best = (spot.frame, scale, spot.coverage) }
        }
        guard let best, best.coverage <= current - 0.25 else { return nil }
        return (best.frame, best.scale)
    }

    /// Candidates on a grid over the usable frame plus every position flush against an obstacle
    /// (and the screen edges); the least covered one wins, the nearest to `desired` on a tie.
    private static func bestSpot(size: CGSize, near desired: CGPoint, in visible: CGRect,
                                 obstacles: [CGRect], gap: CGFloat) -> (frame: CGRect, coverage: CGFloat)? {
        guard size.width <= visible.width + 0.5, size.height <= visible.height + 0.5 else { return nil }
        func positions(_ low: CGFloat, _ high: CGFloat, _ length: CGFloat, _ edges: [(CGFloat, CGFloat)]) -> [CGFloat] {
            let last = high - length
            guard last > low else { return [low] }
            var values = (0...12).map { low + (last - low) * CGFloat($0) / 12 }
            for (minEdge, maxEdge) in edges {
                values.append(maxEdge + gap)
                values.append(minEdge - gap - length)
            }
            return Array(Set(values.filter { $0 >= low - 0.5 && $0 <= last + 0.5 }.map { min(max($0, low), last).rounded() }))
        }
        let xs = positions(visible.minX, visible.maxX, size.width, obstacles.map { ($0.minX, $0.maxX) })
        let ys = positions(visible.minY, visible.maxY, size.height, obstacles.map { ($0.minY, $0.maxY) })
        let diagonal = max(1, hypot(visible.width, visible.height))
        var best: (frame: CGRect, coverage: CGFloat, score: CGFloat)?
        for x in xs {
            for y in ys {
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
                let coverage = covered(frame, by: obstacles)
                // Coverage dominates; distance only breaks near-ties (5 % of the diagonal ≈ 1 % cover).
                let distance = hypot(frame.midX - desired.x, frame.midY - desired.y) / diagonal
                let score = coverage + distance * 0.2
                if best == nil || score < best!.score { best = (frame, coverage, score) }
            }
        }
        return best.map { ($0.frame, $0.coverage) }
    }

    static func point(_ unit: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + min(max(unit.x, 0), 1) * rect.width, y: rect.minY + min(max(unit.y, 0), 1) * rect.height)
    }

    private static func settle(_ target: CGRect, current: CGRect, reason: Reason) -> Plan? {
        let rounded = SnapGeometry.rounded(target)
        guard !SnapGeometry.approximatelyEqual(rounded, current, tolerance: stillTolerance) else { return nil }
        return Plan(frame: rounded, reason: reason)
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : max(0, rect.width) * max(0, rect.height)
    }
}

// MARK: - Engine

/// Puts windows the person moved to another desktop somewhere sensible on it, and runs desktop
/// layouts chosen for a desktop that is not on screen once it is.
///
/// Only surfaces call `arrived` — the overview, the Mission Control surface, Exposé — and only
/// after a move the person made. Environments, layout restores and launch-time restores move
/// windows through `WindowMover` directly and never come here.
///
/// AX frame writes only happen on a desktop that is on screen: on a hidden Space some apps ignore
/// them and others pull the window onto the visible Space (the reason the Mission Control surface
/// and the dock refuse them too). A window that landed on a hidden desktop waits here until that
/// desktop is shown, and is placed then only if nobody touched it meanwhile.
final class WindowLanding: ObservableObject {
    static let shared = WindowLanding()

    /// Off with `defaults write app.altspace.AltSpace Placement.enabled -bool NO`.
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: "Placement.enabled") as? Bool ?? true }

    /// A placement waiting longer than this is forgotten: the person has moved on.
    static let placementExpiry: TimeInterval = 20 * 60
    /// "Apply when I open it" lasts a working day.
    static let layoutExpiry: TimeInterval = 12 * 60 * 60
    /// "Go there and arrange" gives the switch this long to land.
    static let goThereExpiry: TimeInterval = 20
    /// After a desktop appears (or a carry ends) AX needs a beat before its windows answer.
    static let settleDelay: TimeInterval = 0.3

    struct PendingPlacement {
        let windowID: CGWindowID
        let pid: pid_t
        let spaceID: CGSSpaceID
        let displayUUID: String
        /// Unit point of the destination display (the desktop miniature it was dropped on).
        let hint: CGPoint?
        let origin: CGRect?
        /// Window-server frame right after the move; a different one later means the person (or an
        /// app) moved it, and then we leave it alone.
        let frameAtArrival: CGRect
        let queuedAt: Date
    }

    /// A desktop layout chosen for a desktop that was not on screen.
    struct PendingLayout: Equatable {
        let spaceID: CGSSpaceID
        let displayUUID: String
        let layoutID: String
        let title: String
        /// Slot order when it was chosen; windows gone by then drop out, new ones go last.
        let order: [CGWindowID]
        let queuedAt: Date
        /// "Go there and arrange": transient, no badge.
        let goingThere: Bool
    }

    /// Shown as "Layout on open" on the card and the dock.
    @Published private(set) var pendingLayouts: [CGSSpaceID: PendingLayout] = [:]
    private var placements: [CGWindowID: PendingPlacement] = [:]
    private var observers: [Any] = []
    private var displaysSink: AnyCancellable?
    private var check: DispatchWorkItem?

    private init() {}

    // MARK: Entry points

    /// A window the person moved landed on `spaceID` (of `displayUUID`). `hint`: where it was
    /// dropped, as a unit point (0…1) of the destination display — overview cards are miniatures
    /// of the desktop, so a drop point inside one means something; nil when unknown. `origin`: the
    /// window's frame before the move, so a hop to a smaller display can scale it proportionally.
    /// Main thread. Call only after a successful, user-initiated move.
    func arrived(windowID: CGWindowID, spaceID: CGSSpaceID, displayUUID: String,
                 hint: CGPoint?, origin: CGRect? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard Self.isEnabled, !SpacesModel.sampleMode else { return }
        guard let info = Self.windowServerInfo(windowID) else {
            HotkeyLog.write("placement wid=\(windowID): not in the window list, skipped")
            return
        }
        let pending = PendingPlacement(windowID: windowID, pid: info.pid, spaceID: spaceID, displayUUID: displayUUID,
                                       hint: hint, origin: origin, frameAtArrival: info.frame, queuedAt: Date())
        placements[windowID] = pending
        if CGS.shared.currentSpaceID(on: displayUUID) == spaceID {
            HotkeyLog.write("placement wid=\(windowID): on screen, placing after settle")
        } else {
            HotkeyLog.write("placement wid=\(windowID): space \(spaceID) hidden, queued until it is shown")
        }
        startObserving()
        scheduleCheck()
    }

    /// "Apply when I open it": `layout` runs on `space` the next time it is on screen.
    func applyOnOpen(_ layout: OverviewDockLayout, windows: [WindowInfo], on space: SpaceRef) {
        queue(layout, windows: windows, on: space, goingThere: false)
        OverviewFeedback.shared.show(String(localized: "\(layout.title) will be applied when you open \(Store.shared.name(for: space))"), isError: false)
    }

    /// "Go there and arrange": switches to `space` (closing the overview) and applies `layout` once
    /// it has landed.
    func goAndArrange(_ layout: OverviewDockLayout, windows: [WindowInfo], on space: SpaceRef) {
        queue(layout, windows: windows, on: space, goingThere: true)
        SpacesModel.shared.switchTo(space)
        scheduleCheck()
    }

    func pendingLayout(for spaceID: CGSSpaceID) -> PendingLayout? {
        guard let pending = pendingLayouts[spaceID], !pending.goingThere,
              Date().timeIntervalSince(pending.queuedAt) < Self.layoutExpiry else { return nil }
        return pending
    }

    func cancelLayout(for spaceID: CGSSpaceID) {
        guard pendingLayouts[spaceID] != nil else { return }
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) { _ = pendingLayouts.removeValue(forKey: spaceID) }
        HotkeyLog.write("placement layout on open cancelled space=\(spaceID)")
    }

    private func queue(_ layout: OverviewDockLayout, windows: [WindowInfo], on space: SpaceRef, goingThere: Bool) {
        let pending = PendingLayout(spaceID: space.id, displayUUID: space.displayUUID, layoutID: layout.id,
                                    title: layout.title, order: windows.map(\.id), queuedAt: Date(), goingThere: goingThere)
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) { pendingLayouts[space.id] = pending }
        HotkeyLog.write("placement layout \(layout.id) queued space=\(space.number) goingThere=\(goingThere) windows=\(windows.count)")
        startObserving()
    }

    // MARK: Watching for desktops to appear

    /// Space changes come from the workspace notification; the model's display list catches the
    /// ones made on a secondary display or by us while that notification is late. Both funnel
    /// into one coalesced check.
    private func startObserving() {
        guard observers.isEmpty else { return }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleCheck() })
        observers.append(NotificationCenter.default.addObserver(
            forName: WindowMover.drivingEnded, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleCheck() })
        displaysSink = SpacesModel.shared.$displays
            .map { $0.map(\.currentSpaceID) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleCheck() }
    }

    private func stopObservingIfIdle() {
        guard placements.isEmpty, pendingLayouts.isEmpty else { return }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        displaysSink = nil
    }

    private func scheduleCheck() {
        check?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runCheck() }
        check = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private func runCheck() {
        let now = Date()
        // Expired first, whatever their desktop.
        for (id, pending) in placements where now.timeIntervalSince(pending.queuedAt) > Self.placementExpiry {
            placements[id] = nil
            HotkeyLog.write("placement wid=\(id): expired")
        }
        for (id, pending) in pendingLayouts
        where now.timeIntervalSince(pending.queuedAt) > (pending.goingThere ? Self.goThereExpiry : Self.layoutExpiry) {
            // A "go there" whose switch never landed must not fire hours later, unannounced.
            pendingLayouts[id] = nil
            HotkeyLog.write("placement layout \(pending.layoutID) space=\(id): expired")
        }
        // A move that is still driving the Spaces settles first; `drivingEnded` brings us back.
        guard !WindowMover.isDrivingSpaces else { return }

        var current: [String: CGSSpaceID] = [:]
        func isShown(_ spaceID: CGSSpaceID, on display: String) -> Bool {
            if current[display] == nil { current[display] = CGS.shared.currentSpaceID(on: display) ?? 0 }
            return current[display] == spaceID
        }
        let ready = placements.values.filter { isShown($0.spaceID, on: $0.displayUUID) }
        let layouts = pendingLayouts.values.filter { isShown($0.spaceID, on: $0.displayUUID) }
        if !ready.isEmpty || !layouts.isEmpty { SpacesModel.shared.refresh() }
        for pending in ready.sorted(by: { $0.queuedAt < $1.queuedAt }) {
            placements[pending.windowID] = nil
            place(pending)
        }
        for pending in layouts {
            pendingLayouts[pending.spaceID] = nil
            runLayout(pending)
        }
        stopObservingIfIdle()
    }

    // MARK: Applying

    private func place(_ pending: PendingPlacement) {
        let tag = "placement wid=\(pending.windowID)"
        // Still where the person put it, untouched since.
        guard CGS.shared.windowSpaceMap(spaceIDs: [pending.spaceID])[pending.windowID] != nil else {
            HotkeyLog.write("\(tag): no longer on space \(pending.spaceID), left alone")
            return
        }
        guard let now = Self.windowServerInfo(pending.windowID)?.frame,
              SnapGeometry.approximatelyEqual(now, pending.frameAtArrival, tolerance: 2) else {
            HotkeyLog.write("\(tag): moved since it arrived, left alone")
            return
        }
        guard WindowAX.isTrusted, let element = WindowAX.element(pid: pending.pid, windowID: pending.windowID) else {
            HotkeyLog.write("\(tag): no accessibility element")
            return
        }
        let handle = WindowAX.Window(element: element, pid: pending.pid, windowID: pending.windowID)
        guard !SnapSettings.shared.isIgnored(bundleID: handle.bundleID) else {
            HotkeyLog.write("\(tag): app ignored by Snap")
            return
        }
        guard WindowAX.isManageable(handle), !WindowAX.isMinimized(handle), !WindowAX.isFullscreen(handle) else {
            HotkeyLog.write("\(tag): not a managed window")
            return
        }
        AXUIElementSetMessagingTimeout(element, 1.0)
        guard let current = WindowAX.frame(of: handle),
              let bounds = SpacesModel.shared.displayBounds(uuid: pending.displayUUID) else { return }

        let screens = SnapSettings.shared.screens()
        let destination = WindowAX.screen(for: bounds, in: screens)
        let visible = destination?.visible ?? bounds
        var source: CGRect?
        if let origin = pending.origin, let from = WindowAX.screen(for: origin, in: screens), from.frame != destination?.frame {
            source = from.visible
        }
        let model = SpacesModel.shared
        let others = model.spaces.first { $0.id == pending.spaceID }
            .map { model.cardWindows(for: $0, limit: 40).filter { $0.id != pending.windowID }.map(\.frame) } ?? []
        // The hint is a unit point of the whole display (the card); the planner wants one of the
        // usable frame.
        let hint = pending.hint.map { unit -> CGPoint in
            let point = WindowLandingPlanner.point(unit, in: bounds)
            return CGPoint(x: (point.x - visible.minX) / max(1, visible.width), y: (point.y - visible.minY) / max(1, visible.height))
        }
        let snap = SnapModule.isEnabled
        let input = WindowLandingPlanner.Input(visible: visible, frame: current, origin: pending.origin, source: source,
                                                 others: others, hint: hint, snapEnabled: snap,
                                                 gaps: snap ? SnapSettings.shared.data.gaps : .none)
        guard let plan = WindowLandingPlanner.plan(input) else {
            HotkeyLog.write("\(tag): already well placed \(current.integral) (\(others.count) others)")
            return
        }
        guard let actual = WindowAX.apply(plan.frame, to: handle, visible: visible) else {
            HotkeyLog.write("\(tag): refused \(plan.frame.integral)")
            return
        }
        // Snap's Restore brings back the frame it had before we placed it.
        WindowAX.rememberRestoreFrame(current, for: handle)
        HotkeyLog.write("\(tag): \(plan.reason) \(current.integral) → \(plan.frame.integral) actual=\(actual.integral) others=\(others.count) hint=\(hint.map { "\($0)" } ?? "nil")")
        model.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            model.refresh()
            Thumbnails.shared.refresh([pending.windowID], maxPixels: 900) {}
        }
    }

    private func runLayout(_ pending: PendingLayout) {
        let model = SpacesModel.shared
        guard let space = model.spaces.first(where: { $0.id == pending.spaceID }) else { return }
        let windows = OverviewDockUI.resolved(pending.order,
                                              windows: model.cardWindows(for: space, limit: OverviewDockLayouts.maxWindows + 1))
        // The count may have changed since it was chosen: the layout of the same kind for the new
        // count ("Grid" stays a grid), or nothing.
        guard let layout = OverviewDockLayouts.options(for: windows.count).first(where: { $0.id == pending.layoutID }) else {
            HotkeyLog.write("placement layout \(pending.layoutID) on open space=\(space.number): no such layout for \(windows.count) windows")
            OverviewFeedback.shared.show(String(localized: "\(pending.title) doesn’t fit \(windows.count) windows on \(Store.shared.name(for: space))."))
            return
        }
        HotkeyLog.write("placement layout \(layout.id) on open space=\(space.number) windows=\(windows.count)")
        OverviewDockArranger.apply(layout, windows: windows, on: space)
    }

    // MARK: Window server

    /// Owner and frame of one window from the public window list (works for hidden Spaces too).
    static func windowServerInfo(_ windowID: CGWindowID) -> (pid: pid_t, frame: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: dict) else { return nil }
        return (pid, frame)
    }
}
