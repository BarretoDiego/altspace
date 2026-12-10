// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics
import SwiftUI

/// `--overview-selftest`: the desktop dock's pure logic (icon fitting and overflow, the layout
/// catalog, slot assignment, when arranging is allowed, the drag-motion switch) and the placement
/// planner for moved windows. Reads and writes nothing; safe beside a running app.
enum OverviewDockSelfTest {
    static func run() -> (report: String, passed: Bool) {
        var lines: [String] = []
        var failures: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            lines.append("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : " — \(detail())")")
            if !ok { failures.append(name) }
        }

        // Fitting: 20 pt icons, 5 pt spacing, 26 pt pill.
        let metrics = OverviewDockMetrics(icon: 20)
        check("fit: no windows", metrics.fit(count: 0, width: 300, reserved: 0) == (0, 0))
        let all = metrics.fit(count: 5, width: 5 * 20 + 4 * 5, reserved: 0)
        check("fit: exact width shows all", all == (5, 0), "\(all)")
        let tight = metrics.fit(count: 10, width: 120, reserved: 0)
        let tightWidth = CGFloat(tight.shown) * 20 + metrics.pill + CGFloat(tight.shown) * 5
        check("fit: overflow fits with its pill", tight.overflow > 0 && tight.shown + tight.overflow == 10 && tightWidth <= 120,
              "\(tight) needs \(tightWidth)")
        let reserved = metrics.fit(count: 5, width: 5 * 20 + 4 * 5, reserved: metrics.arrange + metrics.spacing)
        check("fit: arrange button takes room", reserved.overflow > 0, "\(reserved)")
        let speck = metrics.fit(count: 3, width: 10, reserved: 0)
        check("fit: tiny width shows only the pill", speck == (0, 3), "\(speck)")
        check("tooltip edges open inward",
              OverviewSpaceDock.tooltipAlignment(index: 0, of: 6) == .topLeading
                && OverviewSpaceDock.tooltipAlignment(index: 5, of: 6) == .topTrailing
                && OverviewSpaceDock.tooltipAlignment(index: 0, of: 2) == .top)

        // Catalog: every option has one slot per window, inside the screen, and tiles cover it.
        for count in 1...OverviewDockLayouts.maxWindows {
            let options = OverviewDockLayouts.options(for: count)
            check("layouts(\(count)): offered", !options.isEmpty)
            check("layouts(\(count)): unique ids", Set(options.map(\.id)).count == options.count)
            for option in options {
                let name = "layouts(\(count)) \(option.id)"
                check("\(name): \(count) slots", option.slots.count == count, "\(option.slots.count)")
                let unit = CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -0.0001, dy: -0.0001)
                check("\(name): inside the screen", option.slots.allSatisfy { unit.contains($0) })
                guard !option.floats else { continue }
                let area = option.slots.reduce(0) { $0 + $1.width * $1.height }
                check("\(name): covers the screen", abs(area - 1) < 0.001, "area \(area)")
                var overlap = false
                for i in option.slots.indices {
                    for j in option.slots.indices where j > i {
                        let shared = option.slots[i].intersection(option.slots[j])
                        if !shared.isNull, shared.width * shared.height > 0.0001 { overlap = true }
                    }
                }
                check("\(name): no overlap", !overlap)
            }
        }
        check("layouts: none past the limit", OverviewDockLayouts.options(for: OverviewDockLayouts.maxWindows + 1).isEmpty)
        check("layouts: none for an empty desktop", OverviewDockLayouts.options(for: 0).isEmpty)

        // Through Snap's geometry with gaps: neighbours keep the inner gap, nothing leaves the screen.
        let visible = CGRect(x: -1920, y: 25, width: 1920, height: 1030)
        let gaps = SnapGaps(inner: 10, top: 4, left: 4, bottom: 4, right: 4)
        for option in OverviewDockLayouts.options(for: 4) + OverviewDockLayouts.options(for: 3) + OverviewDockLayouts.options(for: 1) {
            let frames = option.slots.map {
                OverviewDockLayouts.frame(for: $0, floats: option.floats, visible: visible, gaps: gaps)
            }
            check("frames \(option.id)×\(frames.count): inside the usable frame",
                  frames.allSatisfy { visible.contains($0) }, "\(frames)")
            var touching = false
            for i in frames.indices {
                for j in frames.indices where j > i && frames[i].intersects(frames[j]) { touching = true }
            }
            check("frames \(option.id)×\(frames.count): gaps between tiles", !touching)
        }

        // Slot assignment: a drop swaps; unknown windows and out-of-range slots change nothing.
        check("assign: swap", OverviewDockUI.assigning(3, toSlot: 0, in: [1, 2, 3]) == [3, 2, 1])
        check("assign: same slot", OverviewDockUI.assigning(2, toSlot: 1, in: [1, 2, 3]) == [1, 2, 3])
        check("assign: foreign window", OverviewDockUI.assigning(9, toSlot: 0, in: [1, 2, 3]) == [1, 2, 3])
        check("assign: slot out of range", OverviewDockUI.assigning(1, toSlot: 7, in: [1, 2, 3]) == [1, 2, 3])
        let sample = [1, 2, 4].map {
            WindowInfo(id: CGWindowID($0), pid: 1, app: "App", title: "\($0)", frame: .zero, spaceIDs: [1])
        }
        let resolved = OverviewDockUI.resolved([4, 3, 1], windows: sample).map(\.id)
        check("order: gone windows drop, new ones go last", resolved == [4, 1, 2], "\(resolved)")

        // Strip reorder: a drag moves one window and shifts the others (a slot drop swaps).
        typealias UI = OverviewDockUI
        check("strip: move to front", UI.moving(3, toIndex: 0, in: [1, 2, 3]) == [3, 1, 2])
        check("strip: move to end", UI.moving(1, toIndex: 2, in: [1, 2, 3]) == [2, 3, 1])
        check("strip: move one later", UI.moving(1, toIndex: 1, in: [1, 2, 3, 4]) == [2, 1, 3, 4])
        check("strip: same place", UI.moving(2, toIndex: 1, in: [1, 2, 3]) == [1, 2, 3])
        check("strip: foreign window", UI.moving(9, toIndex: 0, in: [1, 2, 3]) == [1, 2, 3])
        check("strip: index out of range", UI.moving(1, toIndex: 3, in: [1, 2, 3]) == [1, 2, 3]
                && UI.moving(1, toIndex: -1, in: [1, 2, 3]) == [1, 2, 3])

        // Arrange sheet geometry.
        typealias G = OverviewArrangeGeometry
        check("sheet: 760 max on a wide panel", G.sheetWidth(panelWidth: 2560) == 760)
        check("sheet: 72% of a laptop panel", G.sheetWidth(panelWidth: 1000) == 720)
        check("sheet: usable on a narrow panel", G.sheetWidth(panelWidth: 700) == 560 && G.sheetWidth(panelWidth: 500) == 468)
        check("sheet: centred without a card", G.sheetCenterX(cardMidX: nil, sheetWidth: 760, panelWidth: 1920, margin: 28) == 960)
        check("sheet: follows the card", G.sheetCenterX(cardMidX: 700, sheetWidth: 760, panelWidth: 1920, margin: 28) == 700)
        let leftEdge = G.sheetCenterX(cardMidX: 120, sheetWidth: 760, panelWidth: 1920, margin: 28)
        let rightEdge = G.sheetCenterX(cardMidX: 1900, sheetWidth: 760, panelWidth: 1920, margin: 28)
        check("sheet: stays inside the margins", leftEdge - 380 == 28 && rightEdge + 380 == 1920 - 28, "\(leftEdge) \(rightEdge)")
        check("gallery: columns", G.columns(for: 2) == 2 && G.columns(for: 3) == 3 && G.columns(for: 0) == 1)

        let wide = CGRect(x: 0, y: 25, width: 1920, height: 1030)
        let preview = G.previewSize(visible: wide, maxWidth: 210, maxHeight: 200)
        check("preview: display aspect", abs(preview.width / preview.height - 1920 / 1030) < 0.02 && preview.width == 210,
              "\(preview)")
        let tall = G.previewSize(visible: CGRect(x: 0, y: 0, width: 1080, height: 1890), maxWidth: 210, maxHeight: 150)
        check("preview: portrait fits the height", tall.height <= 150 && tall.width < tall.height, "\(tall)")
        let ultrawide = G.previewSize(visible: CGRect(x: 0, y: 0, width: 3440, height: 1415), maxWidth: 210, maxHeight: 200)
        check("preview: ultrawide keeps its shape", abs(ultrawide.width / ultrawide.height - 3440.0 / 1415) < 0.03, "\(ultrawide)")
        for gaps in [SnapGaps.none, SnapGaps(inner: 10, top: 6, left: 6, bottom: 6, right: 6)] {
            for count in 1...OverviewDockLayouts.maxWindows {
                for option in OverviewDockLayouts.options(for: count) {
                    let rects = G.previewSlots(option, visible: wide, gaps: gaps, size: preview)
                    let name = "preview slots \(option.id)×\(count) gap \(Int(gaps.inner))"
                    let canvas = CGRect(origin: .zero, size: preview).insetBy(dx: -0.01, dy: -0.01)
                    check("\(name): one per slot, inside", rects.count == count && rects.allSatisfy { canvas.contains($0) && $0.width > 1 && $0.height > 1 },
                          "\(rects)")
                    var apart = true
                    for i in rects.indices {
                        for j in rects.indices where j > i {
                            let shared = rects[i].intersection(rects[j])
                            if !shared.isNull, shared.width > 0.01, shared.height > 0.01 { apart = false }
                        }
                    }
                    check("\(name): slots apart", apart)
                }
            }
        }
        // Gaps follow Snap's: a wider inner gap draws a wider gap between the halves.
        let halves = OverviewDockLayouts.options(for: 2)[0]
        let narrowGap = G.previewSlots(halves, visible: wide, gaps: .none, size: CGSize(width: 1920, height: 1030), minGap: 0)
        let wideGap = G.previewSlots(halves, visible: wide, gaps: SnapGaps(inner: 40), size: CGSize(width: 1920, height: 1030), minGap: 0)
        check("preview: gaps proportional to Snap's",
              abs(narrowGap[1].minX - narrowGap[0].maxX) < 0.5 && abs((wideGap[1].minX - wideGap[0].maxX) - 40) < 1,
              "\(narrowGap) \(wideGap)")

        // "Current": the windows already sit in a layout, in any order.
        let current = OverviewDockLayouts.options(for: 2)
        let gaps8 = SnapGaps(inner: 8)
        let sideBySide = current[0].slots.map { OverviewDockLayouts.frame(for: $0, floats: false, visible: wide, gaps: gaps8) }
        check("current: matches", G.currentLayoutID(current, frames: sideBySide, visible: wide, gaps: gaps8) == current[0].id)
        check("current: any order", G.currentLayoutID(current, frames: sideBySide.reversed(), visible: wide, gaps: gaps8) == current[0].id)
        check("current: a few points off still counts",
              G.currentLayoutID(current, frames: sideBySide.map { $0.insetBy(dx: 3, dy: 2) }, visible: wide, gaps: gaps8) == current[0].id)
        check("current: moved window doesn't",
              G.currentLayoutID(current, frames: [sideBySide[0], sideBySide[1].offsetBy(dx: -200, dy: 0)], visible: wide, gaps: gaps8) == nil)
        check("current: count mismatch", G.currentLayoutID(current, frames: [sideBySide[0]], visible: wide, gaps: gaps8) == nil)

        // Keyboard focus in the gallery.
        typealias F = OverviewArrangeFocus
        check("focus: first arrow focuses the first", F.moved(nil, .right, count: 3, columns: 3) == 0
                && F.moved(nil, .left, count: 3, columns: 3) == 0)
        check("focus: nothing to focus", F.moved(nil, .right, count: 0, columns: 1) == nil)
        check("focus: right / left", F.moved(0, .right, count: 3, columns: 3) == 1 && F.moved(2, .left, count: 3, columns: 3) == 1)
        check("focus: stops at the edges", F.moved(2, .right, count: 3, columns: 3) == 2 && F.moved(0, .left, count: 3, columns: 3) == 0)
        check("focus: tab wraps", F.moved(2, .next, count: 3, columns: 3) == 0 && F.moved(0, .previous, count: 3, columns: 3) == 2)
        check("focus: up/down in one row stay", F.moved(1, .down, count: 3, columns: 3) == 1 && F.moved(1, .up, count: 3, columns: 3) == 1)
        check("focus: down a row", F.moved(1, .down, count: 6, columns: 3) == 4 && F.moved(4, .up, count: 6, columns: 3) == 1)
        check("focus: short last row", F.moved(2, .down, count: 4, columns: 3) == 3)
        check("focus: stale index resets", F.moved(7, .right, count: 3, columns: 3) == 0)

        // When arranging is offered. Any desktop, on screen or not: one that is not on screen gets
        // "Go there and arrange" / "Apply when I open it" instead of a refusal.
        typealias A = OverviewDockArranger
        check("arrange: desktop on screen", A.unavailableReason(snapEnabled: true, isFullscreen: false, windowCount: 3) == nil)
        check("arrange: Snap off refused", A.unavailableReason(snapEnabled: false, isFullscreen: false, windowCount: 3) != nil)
        check("arrange: full screen refused", A.unavailableReason(snapEnabled: true, isFullscreen: true, windowCount: 1) != nil)
        check("arrange: too many refused", A.unavailableReason(snapEnabled: true, isFullscreen: false,
                                                                windowCount: OverviewDockLayouts.maxWindows + 1) != nil)
        check("arrange: empty refused", A.unavailableReason(snapEnabled: true, isFullscreen: false, windowCount: 0) != nil)
        typealias U = OverviewDockArranger.Unavailable
        check("arrange: Snap paused by Rectangle", A.unavailable(snapSwitchedOn: true, snapActive: false, trusted: true,
                                                                  isFullscreen: false, windowCount: 2) == U.snapPaused)
        check("arrange: Snap off first", A.unavailable(snapSwitchedOn: false, snapActive: false, trusted: false,
                                                        isFullscreen: true, windowCount: 2) == U.snapOff)
        check("arrange: no Accessibility", A.unavailable(snapSwitchedOn: true, snapActive: true, trusted: false,
                                                          isFullscreen: false, windowCount: 2) == U.noAccessibility)
        check("arrange: too many says how many", A.unavailable(snapSwitchedOn: true, snapActive: true, trusted: true,
                                                                isFullscreen: false, windowCount: 12) == U.tooMany(12))
        check("arrange: every state explains itself", [U.snapOff, .snapPaused, .noAccessibility, .fullscreen, .empty, .tooMany(10)]
                .allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty && !$0.reason.isEmpty })
        check("arrange: on screen applies now", A.timing(isCurrent: true) == .now)
        check("arrange: elsewhere asks when", A.timing(isCurrent: false) == .later)
        // Pending layouts pick the same kind of layout when the window count changed.
        check("layout kinds survive a count change", ["grid", "main-stack"].allSatisfy { id in
            (4...6).allSatisfy { count in OverviewDockLayouts.options(for: count).contains { $0.id == id } }
        })

        // Where a moved window lands.
        for item in WindowLandingSelfTest.checks() { check(item.name, item.ok, item.detail) }

        // "Animate window drag".
        check("motion off: no spring", WindowDragMotion.moveAnimation(enabled: false, reduceMotion: false) == nil)
        check("motion on + Reduce Motion: no spring", WindowDragMotion.moveAnimation(enabled: true, reduceMotion: true) == nil)
        check("motion on: spring", WindowDragMotion.moveAnimation(enabled: true, reduceMotion: false) != nil)
        check("motion off: no carry pause", WindowDragMotion.carryLead(enabled: false) == 0)
        check("motion on: carry pause", WindowDragMotion.carryLead(enabled: true) > 0)

        lines.append(failures.isEmpty ? "RESULT: PASS (\(lines.count) checks)" : "RESULT: FAIL \(failures)")
        return (lines.joined(separator: "\n"), failures.isEmpty)
    }
}
