// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics

/// Pure window-spread layout for Exposé. No AppKit, no state: frames in, slots out.
///
/// The packing keeps every window's aspect ratio, scales all of them by ONE factor (never above
/// `maxScale`), never overlaps, and keeps the original arrangement readable: windows are ordered
/// into rows by their original centre, and inside the free space each row and each window drifts
/// towards where it really sits on screen.
enum ExposeLayout {
    struct Item: Equatable {
        let id: UInt32
        /// Any coordinate system with y growing in one direction; only relative geometry matters.
        let frame: CGRect
    }

    struct Options: Equatable {
        var gutter: CGFloat = 28
        var maxScale: CGFloat = 1.0
    }

    /// Slots inside `bounds`, keyed by item id. Empty input or empty bounds give an empty result.
    static func layout(_ items: [Item], in bounds: CGRect, options: Options = Options()) -> [UInt32: CGRect] {
        guard !items.isEmpty, bounds.width > 1, bounds.height > 1 else { return [:] }
        let clean = items.map { item -> Item in
            let w = max(item.frame.width, 1), h = max(item.frame.height, 1)
            return Item(id: item.id, frame: CGRect(x: item.frame.minX, y: item.frame.minY, width: w, height: h))
        }
        let byY = clean.sorted {
            $0.frame.midY != $1.frame.midY ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX
        }

        var best: (rows: [[Item]], scale: CGFloat, gutter: CGFloat)?
        for rowCount in 1...byY.count {
            for rows in partitions(byY, rows: rowCount) {
                let (scale, gutter) = fit(rows, in: bounds.size, gutter: options.gutter, maxScale: options.maxScale)
                // Prefer the bigger scale; on a tie (capped at maxScale) prefer fewer rows.
                if best == nil || scale > best!.scale + 0.0005 {
                    best = (rows, scale, gutter)
                }
            }
        }
        guard let chosen = best else { return [:] }
        return place(chosen.rows, scale: chosen.scale, gutter: chosen.gutter, in: bounds, all: clean)
    }

    // MARK: - Partitioning

    /// Two ways to cut the y-sorted list into `rows` rows: equal counts, and balanced by width.
    private static func partitions(_ sorted: [Item], rows: Int) -> [[[Item]]] {
        var out: [[[Item]]] = []
        let n = sorted.count
        // Equal counts.
        var equal: [[Item]] = []
        let per = Int((Double(n) / Double(rows)).rounded(.up))
        var index = 0
        while index < n {
            equal.append(Array(sorted[index..<min(n, index + per)]))
            index += per
        }
        out.append(equal.map(sortedByX))

        // Balanced by cumulative width.
        let total = sorted.reduce(0) { $0 + $1.frame.width }
        var balanced = Array(repeating: [Item](), count: rows)
        var running: CGFloat = 0
        for item in sorted {
            let centre = running + item.frame.width / 2
            let row = min(rows - 1, Int(centre / total * CGFloat(rows)))
            balanced[row].append(item)
            running += item.frame.width
        }
        let filtered = balanced.filter { !$0.isEmpty }
        if filtered.count != equal.count || filtered.map(\.count) != equal.map(\.count) {
            out.append(filtered.map(sortedByX))
        }
        return out
    }

    private static func sortedByX(_ row: [Item]) -> [Item] {
        row.sorted { $0.frame.midX < $1.frame.midX }
    }

    /// Largest uniform scale for these rows, and the gutter actually usable (shrunk when the
    /// bounds are so small that the nominal gutter alone would not fit).
    private static func fit(_ rows: [[Item]], in size: CGSize, gutter: CGFloat, maxScale: CGFloat) -> (CGFloat, CGFloat) {
        let maxCount = rows.map(\.count).max() ?? 1
        let g = min(gutter, size.width / CGFloat(maxCount * 4), size.height / CGFloat(rows.count * 4))
        var scale = maxScale
        for row in rows {
            let sumW = row.reduce(0) { $0 + $1.frame.width }
            scale = min(scale, (size.width - g * CGFloat(row.count - 1)) / sumW)
        }
        let sumH = rows.reduce(0) { $0 + rowHeight($1) }
        scale = min(scale, (size.height - g * CGFloat(rows.count - 1)) / sumH)
        return (max(scale, 0.0001), g)
    }

    private static func rowHeight(_ row: [Item]) -> CGFloat {
        row.map(\.frame.height).max() ?? 0
    }

    // MARK: - Placement

    private static func place(_ rows: [[Item]], scale s: CGFloat, gutter g: CGFloat,
                              in bounds: CGRect, all: [Item]) -> [UInt32: CGRect] {
        // Where each original centre would land if the whole original arrangement were fitted
        // into the bounds. Rows and windows are pulled towards those points.
        let union = all.reduce(CGRect.null) { $0.union($1.frame) }
        let mapScale = min(bounds.width / max(union.width, 1), bounds.height / max(union.height, 1))
        let mapped: (CGPoint) -> CGPoint = { p in
            CGPoint(x: bounds.midX + (p.x - union.midX) * mapScale,
                    y: bounds.midY + (p.y - union.midY) * mapScale)
        }

        let heights = rows.map { rowHeight($0) * s }
        let desiredRowCentres = rows.map { row -> CGFloat in
            row.reduce(0) { $0 + mapped(CGPoint(x: $1.frame.midX, y: $1.frame.midY)).y } / CGFloat(row.count)
        }
        let rowStarts = spread(desired: zip(desiredRowCentres, heights).map { $0 - $1 / 2 },
                               lengths: heights, gap: g, lo: bounds.minY, hi: bounds.maxY)

        var out: [UInt32: CGRect] = [:]
        for (r, row) in rows.enumerated() {
            let widths = row.map { $0.frame.width * s }
            let desired = row.enumerated().map { i, item in
                mapped(CGPoint(x: item.frame.midX, y: item.frame.midY)).x - widths[i] / 2
            }
            let xs = spread(desired: desired, lengths: widths, gap: g, lo: bounds.minX, hi: bounds.maxX)
            for (i, item) in row.enumerated() {
                let h = item.frame.height * s
                let y = rowStarts[r] + (heights[r] - h) / 2
                out[item.id] = CGRect(x: xs[i], y: y, width: widths[i], height: h)
            }
        }
        return out
    }

    /// 1-D: ordered segments with preferred starts → non-overlapping starts inside [lo, hi],
    /// each as close to its preference as the neighbours allow. Assumes the segments fit.
    static func spread(desired: [CGFloat], lengths: [CGFloat], gap: CGFloat, lo: CGFloat, hi: CGFloat) -> [CGFloat] {
        guard !desired.isEmpty else { return [] }
        var starts = desired
        // Forward: no overlap with the previous one, never before lo.
        var previousEnd = lo - gap
        for i in starts.indices {
            starts[i] = max(starts[i], previousEnd + gap, lo)
            previousEnd = starts[i] + lengths[i]
        }
        // Backward: never past hi, keep the gap to the next one.
        var nextStart = hi + gap
        for i in starts.indices.reversed() {
            starts[i] = min(starts[i], nextStart - gap - lengths[i])
            nextStart = starts[i]
        }
        // If the content is wider than the range (it should not be), centre the overflow.
        if let first = starts.first, first < lo - 0.01 {
            let total = (starts.last! + lengths.last!) - first
            let shift = lo + ((hi - lo) - total) / 2 - first
            starts = starts.map { $0 + shift }
        }
        return starts
    }

    // MARK: - Chrome (title, Space chips, hints, shelf, spread area)

    /// Where everything around the window spread goes on one display. Panel coordinates, top-left
    /// origin. The title sits top-left, the Space chips share its row (centred on the screen when
    /// they fit there), the key hints sit in a slim bar at the bottom, the minimized/hidden shelf
    /// just above them, and the spread takes everything in between.
    struct Chrome: Equatable {
        enum ChipStyle: String { case full, compact }
        var title: CGRect
        /// The mode control ("This App · Active Desktops · All Windows"), under the title.
        var modes: CGRect
        var chips: [CGRect]
        /// The "+" chip (new Desktop) at the end of the chip row: after the last chip, on its row.
        var add: CGRect?
        var chipStyle: ChipStyle
        var chipRows: Int
        var area: CGRect
        var shelf: CGRect?
        var hints: CGRect
    }

    static let chromeMargin: CGFloat = 32
    static let chipGap: CGFloat = 8

    /// Widest chip worth showing number + name + count; below it chips go compact (number + count).
    static func fullChipMinWidth(_ typeScale: CGFloat) -> CGFloat { (132 * typeScale).rounded() }
    static func fullChipMaxWidth(_ typeScale: CGFloat) -> CGFloat { (172 * typeScale).rounded() }
    static func compactChipWidth(_ typeScale: CGFloat) -> CGFloat { (58 * typeScale).rounded() }
    static func chipHeight(_ typeScale: CGFloat) -> CGFloat { max(34, (38 * typeScale).rounded()) }
    /// The "+" chip is square: a glyph, no label (the tooltip names it).
    static func addChipWidth(_ typeScale: CGFloat) -> CGFloat { chipHeight(typeScale) }
    /// The mode control sits under the title, inside the title's column: the chips (which can wrap
    /// to a second row) start right of that column, so the two never meet. The column is at least
    /// this wide so the three labels fit.
    static func modeBarWidth(_ typeScale: CGFloat) -> CGFloat { (260 * typeScale).rounded() }
    static func modeBarHeight(_ typeScale: CGFloat) -> CGFloat { max(24, (28 * typeScale).rounded()) }

    /// - Parameters:
    ///   - safeTop: the camera-housing inset of a notched display (0 elsewhere).
    ///   - spaces: how many Space chips this display shows (0…16).
    ///   - typeScale: the theme's type scale; chips and the title grow with it.
    ///   - addChip: reserve the "+" chip at the end of the row (every mode shows it).
    static func chrome(size: CGSize, safeTop: CGFloat, spaces: Int, typeScale: CGFloat, hasShelf: Bool,
                       addChip: Bool = true) -> Chrome {
        let ts = max(0.7, typeScale)
        let margin = chromeMargin
        let top = safeTop + 18
        let titleHeight = (44 * ts).rounded()
        let modes = CGRect(x: margin, y: top + titleHeight + 6, width: modeBarWidth(ts), height: modeBarHeight(ts))
        // One chip row sits level with the title, clear of the mode control below it, so the title
        // column keeps its width. Chips that wrap reach down beside the mode control: then the
        // column widens to the control and the chips are laid out again right of it.
        let natural = min(380 * ts, max(220 * ts, size.width * 0.17)).rounded()
        var titleWidth = natural
        var row = chipRow(size: size, top: top, titleWidth: natural, titleHeight: titleHeight,
                          spaces: spaces, addChip: addChip, ts: ts)
        // The "+" chip costs the row a chip's height: where names only just fitted (8 Desktops on
        // a 14" notched screen), the title column gives up its slack rather than the chips
        // dropping to bare numbers.
        let narrow = (220 * ts).rounded()
        if addChip, row.style == .compact, narrow < natural {
            let tighter = chipRow(size: size, top: top, titleWidth: narrow, titleHeight: titleHeight,
                                  spaces: spaces, addChip: addChip, ts: ts)
            if tighter.style == .full { titleWidth = narrow; row = tighter }
        }
        if modes.maxX > titleWidth + margin,
           (row.chips + [row.add].compactMap { $0 }).contains(where: { $0.intersects(modes.insetBy(dx: -8, dy: -4)) }) {
            row = chipRow(size: size, top: top, titleWidth: max(titleWidth, modes.width),
                          titleHeight: titleHeight, spaces: spaces, addChip: addChip, ts: ts)
        }
        let (title, chips, style, rows) = (row.title, row.chips, row.style, row.rows)

        let headerBottom = max(modes.maxY, (chips + [row.add].compactMap { $0 }).map(\.maxY).max() ?? 0)
        let hintHeight: CGFloat = (26 * ts).rounded()
        let hints = CGRect(x: margin, y: size.height - 14 - hintHeight, width: size.width - 2 * margin, height: hintHeight)
        let shelfHeight: CGFloat = 100
        let shelf: CGRect? = hasShelf
            ? CGRect(x: 72, y: hints.minY - 10 - shelfHeight, width: size.width - 144, height: shelfHeight)
            : nil
        let areaTop = headerBottom + 28
        let areaBottom = (shelf?.minY ?? hints.minY) - 20
        let area = CGRect(x: 64, y: areaTop, width: size.width - 128, height: max(1, areaBottom - areaTop))
        return Chrome(title: title, modes: modes, chips: chips, add: row.add, chipStyle: style, chipRows: rows,
                      area: area, shelf: shelf, hints: hints)
    }

    private struct ChipRow {
        var title: CGRect
        var chips: [CGRect]
        var add: CGRect?
        var style: Chrome.ChipStyle
        var rows: Int
    }

    /// The title block and the Space chips in the free part of its row (wrapping when needed).
    /// The "+" chip follows the last chip on the last row; its width (plus a gap) is kept free on
    /// every row, so it never pushes the row off screen or onto a row of its own.
    private static func chipRow(size: CGSize, top: CGFloat, titleWidth: CGFloat, titleHeight: CGFloat, spaces: Int,
                                addChip: Bool, ts: CGFloat) -> ChipRow {
        let margin = chromeMargin
        let title = CGRect(x: margin, y: top, width: titleWidth, height: titleHeight)

        // Chips: in the row's free part, to the right of the title.
        let regionMin = title.maxX + 24
        let regionMax = size.width - margin
        let regionWidth = max(0, regionMax - regionMin)
        let gap = chipGap
        let chipH = chipHeight(ts)
        let addWidth = addChipWidth(ts)
        let reserve = addChip ? addWidth + gap : 0
        let room = max(0, regionWidth - reserve)
        var chips: [CGRect] = []
        var add: CGRect?
        var style = Chrome.ChipStyle.full
        var rows = 0
        if spaces > 0 {
            let n = CGFloat(spaces)
            let fullMin = fullChipMinWidth(ts)
            let compact = compactChipWidth(ts)
            var perRow = spaces
            var width: CGFloat
            if n * fullMin + (n - 1) * gap <= room {
                width = min(fullChipMaxWidth(ts), ((room - (n - 1) * gap) / n).rounded(.down))
            } else {
                style = .compact
                width = compact
                if n * compact + (n - 1) * gap > room {
                    // Wrap: as many rows as needed, balanced so the last row is not a lone chip.
                    let fit = max(1, Int(((room + gap) / (compact + gap)).rounded(.down)))
                    let rowCount = Int((Double(spaces) / Double(fit)).rounded(.up))
                    perRow = Int((Double(spaces) / Double(rowCount)).rounded(.up))
                }
            }
            width = max(1, width)
            rows = Int((Double(spaces) / Double(perRow)).rounded(.up))
            let lastCount = spaces - (rows - 1) * perRow
            let rowWidth = CGFloat(perRow) * width + CGFloat(perRow - 1) * gap
            // The block (rows plus the "+" after the last chip) is centred as one piece.
            let span = max(rowWidth, CGFloat(lastCount) * width + CGFloat(lastCount - 1) * gap + reserve)
            // Centred on the screen when that clears the title, else as far left as the title allows.
            let startX = min(max((size.width - span) / 2, regionMin), max(regionMin, regionMax - span))
            let firstY = rows == 1 ? (title.midY - chipH / 2).rounded() : top
            for i in 0..<spaces {
                let row = i / perRow, column = i % perRow
                chips.append(CGRect(x: startX + CGFloat(column) * (width + gap),
                                    y: firstY + CGFloat(row) * (chipH + gap), width: width, height: chipH))
            }
            if addChip, let last = chips.last {
                add = CGRect(x: last.maxX + gap, y: last.minY, width: addWidth, height: chipH)
            }
        }
        return ChipRow(title: title, chips: chips, add: add, style: style, rows: rows)
    }

    /// The three screens AltSpace must be perfect on, plus a small one, × 1–16 Spaces × type
    /// scales × shelf: chips never overlap each other or the title, stay on screen and below the
    /// notch, keep their minimum width, and the spread area stays clear of all chrome.
    static func chromeSelfTest() -> (passed: Bool, report: String) {
        let screens: [(CGSize, CGFloat)] = [(CGSize(width: 3440, height: 1440), 0), (CGSize(width: 1920, height: 1080), 0),
                                            (CGSize(width: 1470, height: 956), 32), (CGSize(width: 1280, height: 800), 0)]
        var failures: [String] = []
        var cases = 0
        var summary: [String] = []
        for (size, safeTop) in screens {
            for ts in [CGFloat(1), 1.15, 1.3] {
                var modes: [String] = []
                for n in 1...16 {
                    // Every combination of shelf and "+" chip (the legacy row without it must hold too).
                    for (shelf, withAdd) in [(false, true), (true, true), (false, false), (true, false)] {
                        cases += 1
                        let c = chrome(size: size, safeTop: safeTop, spaces: n, typeScale: ts, hasShelf: shelf,
                                       addChip: withAdd)
                        let tag = "\(Int(size.width))x\(Int(size.height)) ts=\(ts) n=\(n) shelf=\(shelf) add=\(withAdd)"
                        func fail(_ m: String) { failures.append("\(tag): \(m)") }
                        let screen = CGRect(origin: .zero, size: size)
                        if c.chips.count != n { fail("chips \(c.chips.count)") }
                        let minWidth = c.chipStyle == .full ? fullChipMinWidth(ts) : compactChipWidth(ts)
                        for (i, r) in c.chips.enumerated() {
                            if !screen.contains(r) { fail("chip \(i) off screen \(r)") }
                            if r.minY < safeTop + 4 { fail("chip \(i) under the notch") }
                            if r.width + 0.5 < minWidth { fail("chip \(i) narrower than \(minWidth)") }
                            if r.intersects(c.title.insetBy(dx: -8, dy: 0)) { fail("chip \(i) hits the title") }
                            if r.intersects(c.modes.insetBy(dx: -8, dy: -4)) { fail("chip \(i) hits the mode control") }
                            for j in (i + 1)..<c.chips.count where r.insetBy(dx: -3, dy: -3).intersects(c.chips[j]) {
                                fail("chips \(i)/\(j) overlap")
                            }
                        }
                        // The "+" chip: present, square, right after the last chip on its row, clear
                        // of the title, the mode control and every chip, on screen, below the notch.
                        if withAdd {
                            if let a = c.add, let last = c.chips.last {
                                if !screen.contains(a) { fail("+ off screen \(a)") }
                                if a.minY < safeTop + 4 { fail("+ under the notch") }
                                if a.width + 0.5 < addChipWidth(ts) { fail("+ too narrow") }
                                if abs(a.minY - last.minY) > 0.5 || a.minX < last.maxX + chipGap - 0.5 { fail("+ not after the last chip") }
                                if a.intersects(c.title.insetBy(dx: -8, dy: 0)) { fail("+ hits the title") }
                                if a.intersects(c.modes.insetBy(dx: -8, dy: -4)) { fail("+ hits the mode control") }
                                if c.chips.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(a) }) { fail("+ overlaps a chip") }
                            } else { fail("no + chip") }
                        } else if c.add != nil { fail("+ chip without addChip") }
                        let headerBottom = max(c.modes.maxY, (c.chips + [c.add].compactMap { $0 }).map(\.maxY).max() ?? 0)
                        if c.area.minY < headerBottom + 8 { fail("area under the header") }
                        if c.modes.minY < c.title.maxY { fail("mode control overlaps the title") }
                        if c.modes.width < modeBarWidth(ts) - 0.5 { fail("mode control too narrow") }
                        if !screen.contains(c.modes) { fail("mode control off screen") }
                        if c.area.height < 240 { fail("area only \(Int(c.area.height)) tall") }
                        if let s = c.shelf {
                            if s.intersects(c.hints) { fail("shelf hits hints") }
                            if c.area.maxY > s.minY { fail("area runs into shelf") }
                        } else if c.area.maxY > c.hints.minY { fail("area runs into hints") }
                        if !screen.contains(c.hints) || !screen.contains(c.title) { fail("chrome off screen") }
                        if !shelf, withAdd { modes.append("\(n):\(c.chipStyle == .full ? "F" : "C")\(c.chipRows > 1 ? "\(c.chipRows)r" : "")") }
                    }
                }
                if ts == 1 { summary.append("\(Int(size.width))x\(Int(size.height)) [\(modes.joined(separator: " "))]") }
            }
        }
        // Regression from council-switch SW-14: 8 Spaces on the 1470 pt notched screen were truncated.
        // Both hold with the "+" chip at the end of the row (the default).
        let notch8 = chrome(size: CGSize(width: 1470, height: 956), safeTop: 32, spaces: 8, typeScale: 1, hasShelf: false)
        if notch8.chipStyle != .full { failures.append("1470 n=8 should show full chips") }
        let notch16 = chrome(size: CGSize(width: 1470, height: 956), safeTop: 32, spaces: 16, typeScale: 1, hasShelf: false)
        if notch16.chipRows != 1 { failures.append("1470 n=16 should fit one compact row") }
        if notch16.add == nil { failures.append("1470 n=16 should still show the + chip (disabled at the limit)") }
        let passed = failures.isEmpty
        let report = passed
            ? "ExposeLayout chrome selftest PASS cases=\(cases)\n  " + summary.joined(separator: "\n  ")
            : "ExposeLayout chrome selftest FAIL (\(failures.count)):\n" + failures.prefix(12).joined(separator: "\n")
        return (passed, report)
    }

    // MARK: - Sections and browsing (All Windows lanes, chip browsing)

    /// Heights of the per-Space bands in All Windows / multi-Space App Exposé: shares by window
    /// count (softened, so one busy Space does not squeeze the others flat), every band at least
    /// `minimum`, and never more than `free` in total when that is possible at all. An `emphasized`
    /// band (the Space a display is browsing) takes at least 60% of the room (less only when the
    /// other bands' minimums need it), even when it holds no window yet.
    static func bandHeights(counts: [Int], free: CGFloat, minimum: CGFloat, emphasized: Int? = nil) -> [CGFloat] {
        let n = counts.count
        guard n > 0 else { return [] }
        guard free > CGFloat(n) * minimum else { return Array(repeating: max(1, free / CGFloat(n)), count: n) }
        let weights = counts.map { pow(CGFloat(max($0, 0)), 0.7) }
        var heights = Array(repeating: minimum, count: n)
        // Water-filling: bands that would fall below the minimum are pinned to it, the rest share
        // what is left by weight (equally when none has a weight).
        func fill(_ indices: [Int], room: CGFloat) {
            var pinned = Set<Int>()
            while true {
                let flexible = indices.filter { !pinned.contains($0) }
                guard !flexible.isEmpty else { return }
                let left = room - CGFloat(pinned.count) * minimum
                let sum = flexible.reduce(0) { $0 + weights[$1] }
                var changed = false
                for i in flexible {
                    let h = sum > 0 ? left * weights[i] / sum : left / CGFloat(flexible.count)
                    if h < minimum { pinned.insert(i); changed = true } else { heights[i] = h }
                }
                if !changed { return }
                for i in pinned { heights[i] = minimum }
            }
        }
        guard let e = emphasized, heights.indices.contains(e), n > 1 else {
            fill(Array(0..<n), room: free)
            return heights
        }
        let others = (0..<n).filter { $0 != e }
        let otherWeight = others.reduce(0) { $0 + weights[$1] }
        let natural = otherWeight > 0 ? free * weights[e] / (weights[e] + otherWeight) : free
        heights[e] = min(max(free * 0.6, natural), free - CGFloat(n - 1) * minimum)
        fill(others, room: free - heights[e])
        return heights
    }

    /// One Space's section in All Windows: its header plus its row of tiles.
    struct Lane: Equatable {
        let space: UInt64
        let rect: CGRect
    }

    /// How far around a Space chip a drop still counts (the chips are small targets).
    static func chipDropRect(_ chip: CGRect) -> CGRect { chip.insetBy(dx: -6, dy: -10) }

    /// The section a dragged window would move to in All Windows. A point on a Space chip belongs
    /// to the chip (chips win); then the lane that contains the point, then the nearest lane within
    /// `slop` (the gaps between sections must not flicker). Never the window's own Space (`own`:
    /// dropping there snaps back) and never the "Other" bucket (id 0, not a Space).
    static func laneHit(at point: CGPoint, lanes: [Lane], chips: [CGRect], own: UInt64?, slop: CGFloat = 11) -> UInt64? {
        if chips.contains(where: { chipDropRect($0).contains(point) }) { return nil }
        let hit = lanes.first { $0.rect.contains(point) }
            ?? lanes.filter { $0.rect.insetBy(dx: -slop, dy: -slop).contains(point) }
                .min { distance(point, $0.rect) < distance(point, $1.rect) }
        guard let hit, hit.space != 0, hit.space != own else { return nil }
        return hit.space
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// ⌘← / ⌘→ on one display: the Space to browse next, from its Spaces in Mission Control order.
    /// Stops at the ends. nil = the current Space (= not browsing).
    static func browseStep(spaces: [UInt64], current: UInt64?, viewed: UInt64?, delta: Int) -> UInt64? {
        guard let from = viewed ?? current, let index = spaces.firstIndex(of: from) else { return viewed }
        let next = spaces[min(max(index + delta, 0), spaces.count - 1)]
        return next == current ? nil : next
    }

    /// Clicking a chip: the current Space's chip, or the chip already browsed, goes back to the
    /// current Space (nil); any other chip browses that Space.
    static func browseTarget(clicked: UInt64, current: UInt64?, browsed: UInt64?) -> UInt64? {
        clicked == current || clicked == browsed ? nil : clicked
    }

    // MARK: - Desktops: add and remove

    /// The id `laneHit` reports for the slim "New Desktop" lane after the last All Windows
    /// section: dropping there makes a Desktop for the window. Never a real Space id.
    static let newSpaceLane: UInt64 = .max
    static let newLaneHeight: CGFloat = 44

    /// Whether the "New Desktop" lane fits under `bands` sections sharing `free` points. Only when
    /// every section still gets half again its minimum after the lane and its gap took their share:
    /// the lane is an extra, it must never squeeze the windows to slivers.
    static func newLaneFits(free: CGFloat, bands: Int, minimum: CGFloat, lane: CGFloat = newLaneHeight,
                            gap: CGFloat) -> Bool {
        bands > 0 && free - lane - gap >= CGFloat(bands) * minimum * 1.5
    }

    /// Desktop keys. While "Remove Desktop N?" is asked, Return (or ⌘⌫ again, as in the overview)
    /// confirms and Esc cancels before anything else gets them. ⌘N adds a Desktop; ⌘⌫ / ⌘⌦ removes
    /// the browsed one, or, while a filter is typed, clears it (its text-editing meaning).
    enum SpaceKey: Equatable { case add, remove, confirm, cancel, clearSearch }

    static func spaceKey(keyCode: UInt16, command: Bool, confirming: Bool, searching: Bool) -> SpaceKey? {
        if confirming {
            switch keyCode {
            case 53: return .cancel                       // esc
            case 36, 76: return .confirm                  // return, enter
            case 51 where command, 117 where command: return .confirm   // ⌘⌫ again
            default: break
            }
        }
        guard command else { return nil }
        switch keyCode {
        case 45: return .add                              // N
        case 51, 117: return searching ? .clearSearch : .remove
        default: return nil
        }
    }

    /// ⌘⌫ removes the Desktop the display under the pointer is browsing; with the pointer on a
    /// display that browses nothing, the one desktop browsed anywhere. Never the current Space by
    /// keyboard (nil = nothing to remove).
    static func removalTarget(underPointer: UInt64?, browsing: [UInt64]) -> UInt64? {
        underPointer ?? (browsing.count == 1 ? browsing[0] : nil)
    }

    /// The pure rules behind the mode control, chip browsing and lane drops.
    static func interactionSelfTest() -> (passed: Bool, report: String) {
        var failures: [String] = []
        var checks = 0
        func expect(_ ok: Bool, _ message: @autoclosure () -> String) {
            checks += 1
            if !ok { failures.append(message()) }
        }

        // Mode control: ⌘1/⌘2/⌘3 → the three modes in segment order; nothing else maps.
        expect(ExposeMode.forCommandDigit(keyCode: 18) == .application(nil), "⌘1 → This App")
        expect(ExposeMode.forCommandDigit(keyCode: 19) == .currentSpace, "⌘2 → Active Desktops")
        expect(ExposeMode.forCommandDigit(keyCode: 20) == .allWindows, "⌘3 → All Windows")
        for code: UInt16 in [13, 46, 12, 21, 123, 124] { expect(ExposeMode.forCommandDigit(keyCode: code) == nil, "key \(code) must not switch modes") }
        expect(ExposeMode.switchable.map(\.switcherTitle) == ["This App", "Active Desktops", "All Windows"], "segment titles")
        expect(ExposeMode.application(42).sameKind(as: .application(nil)), "app modes are one segment")

        // Browsing: chip clicks and ⌘← / ⌘→.
        let spaces: [UInt64] = [11, 12, 13, 14]
        expect(browseTarget(clicked: 13, current: 11, browsed: nil) == 13, "click other chip browses it")
        expect(browseTarget(clicked: 13, current: 11, browsed: 13) == nil, "click browsed chip returns")
        expect(browseTarget(clicked: 11, current: 11, browsed: 13) == nil, "click current chip returns")
        expect(browseTarget(clicked: 14, current: 11, browsed: 13) == 14, "click third chip moves browse")
        expect(browseStep(spaces: spaces, current: 12, viewed: nil, delta: 1) == 13, "⌘→ from current")
        expect(browseStep(spaces: spaces, current: 12, viewed: nil, delta: -1) == 11, "⌘← from current")
        expect(browseStep(spaces: spaces, current: 12, viewed: 13, delta: -1) == nil, "⌘← back onto current = not browsing")
        expect(browseStep(spaces: spaces, current: 12, viewed: 14, delta: 1) == 14, "⌘→ stops at the last Space")
        expect(browseStep(spaces: spaces, current: 11, viewed: nil, delta: -1) == nil, "⌘← stops at the first Space")
        expect(browseStep(spaces: [11], current: 11, viewed: nil, delta: 1) == nil, "one Space: nothing to browse")
        expect(browseStep(spaces: spaces, current: 99, viewed: nil, delta: 1) == nil, "unknown current: stay")

        // Lane hit test: header y 100–130 + band 130–330 for Space 11, gap 22, then Space 12 352–600.
        let lanes = [Lane(space: 11, rect: CGRect(x: 64, y: 100, width: 1000, height: 230)),
                     Lane(space: 12, rect: CGRect(x: 64, y: 352, width: 1000, height: 248)),
                     Lane(space: 0, rect: CGRect(x: 64, y: 622, width: 1000, height: 100))]
        let chipRects = [CGRect(x: 400, y: 20, width: 140, height: 38), CGRect(x: 548, y: 20, width: 140, height: 38),
                         // A (pathological) chip reaching into the first lane: chips still win.
                         CGRect(x: 900, y: 90, width: 140, height: 38)]
        expect(laneHit(at: CGPoint(x: 300, y: 200), lanes: lanes, chips: chipRects, own: 12) == 11, "inside lane 11")
        expect(laneHit(at: CGPoint(x: 300, y: 110), lanes: lanes, chips: chipRects, own: 12) == 11, "on lane 11's header")
        expect(laneHit(at: CGPoint(x: 300, y: 400), lanes: lanes, chips: chipRects, own: 11) == 12, "inside lane 12")
        expect(laneHit(at: CGPoint(x: 300, y: 400), lanes: lanes, chips: chipRects, own: 12) == nil, "own lane snaps back")
        expect(laneHit(at: CGPoint(x: 300, y: 650), lanes: lanes, chips: chipRects, own: 11) == nil, "'Other' is no Space")
        expect(laneHit(at: CGPoint(x: 300, y: 338), lanes: lanes, chips: chipRects, own: 99) == 11, "gap, nearer lane 11")
        expect(laneHit(at: CGPoint(x: 300, y: 346), lanes: lanes, chips: chipRects, own: 99) == 12, "gap, nearer lane 12")
        expect(laneHit(at: CGPoint(x: 300, y: 60), lanes: lanes, chips: chipRects, own: 99) == nil, "above every lane")
        expect(laneHit(at: CGPoint(x: 20, y: 200), lanes: lanes, chips: chipRects, own: 99) == nil, "left of the lanes")
        expect(laneHit(at: CGPoint(x: 470, y: 40), lanes: lanes, chips: chipRects, own: 99) == nil, "on a chip: the chip's drop")
        expect(laneHit(at: CGPoint(x: 950, y: 120), lanes: lanes, chips: chipRects, own: 99) == nil, "chip over a lane wins")
        expect(laneHit(at: CGPoint(x: 300, y: 200), lanes: [], chips: [], own: nil) == nil, "no lanes")

        // Band heights: fit, minimums, emphasis.
        var rng = SplitMix(seed: 0xB0A5)
        for i in 0..<300 {
            let n = Int(rng.next() % 9) + 1
            let counts = (0..<n).map { _ in Int(rng.next() % 12) }
            let free = 200 + CGFloat(rng.next() % 1200)
            let minimum: CGFloat = 60
            let emphasized: Int? = rng.next() % 2 == 0 ? Int(rng.next() % UInt64(n)) : nil
            let h = bandHeights(counts: counts, free: free, minimum: minimum, emphasized: emphasized)
            let tag = "bands#\(i) n=\(n) free=\(Int(free)) e=\(emphasized.map(String.init) ?? "-")"
            expect(h.count == n, "\(tag): count")
            guard free > CGFloat(n) * minimum else { continue }
            expect(h.reduce(0, +) <= free + 0.5, "\(tag): \(Int(h.reduce(0, +))) overflows")
            expect(h.allSatisfy { $0 >= minimum - 0.01 }, "\(tag): under the minimum")
            if let e = emphasized {
                expect(h.enumerated().allSatisfy { $0.offset == e || $0.element <= h[e] + 0.01 }, "\(tag): emphasis not largest")
                if free - CGFloat(n - 1) * minimum >= free * 0.6 {
                    expect(h[e] >= free * 0.6 - 0.5, "\(tag): emphasis only \(Int(h[e]))")
                }
            }
        }
        let plain = bandHeights(counts: [4, 4], free: 600, minimum: 60)
        expect(abs(plain[0] - 300) < 0.01 && abs(plain[1] - 300) < 0.01, "equal counts split evenly")
        let emptyBrowsed = bandHeights(counts: [5, 0, 3], free: 700, minimum: 60, emphasized: 1)
        expect(emptyBrowsed[1] >= 420 - 0.5, "an empty browsed Space still gets its lane")

        // The "New Desktop" lane: Space 11 100–330, Space 12 352–600, gap 22, new lane 622–666.
        let withNew = [Lane(space: 11, rect: CGRect(x: 64, y: 100, width: 1000, height: 230)),
                       Lane(space: 12, rect: CGRect(x: 64, y: 352, width: 1000, height: 248)),
                       Lane(space: newSpaceLane, rect: CGRect(x: 64, y: 622, width: 1000, height: newLaneHeight))]
        let addChip = CGRect(x: 696, y: 20, width: 38, height: 38)
        expect(laneHit(at: CGPoint(x: 300, y: 640), lanes: withNew, chips: chipRects, own: 11) == newSpaceLane, "inside the new lane")
        expect(laneHit(at: CGPoint(x: 300, y: 640), lanes: withNew, chips: chipRects, own: 12) == newSpaceLane, "new lane is never 'own'")
        expect(laneHit(at: CGPoint(x: 300, y: 607), lanes: withNew, chips: chipRects, own: 11) == 12, "gap, nearer lane 12")
        expect(laneHit(at: CGPoint(x: 300, y: 615), lanes: withNew, chips: chipRects, own: 11) == newSpaceLane, "gap, nearer the new lane")
        expect(laneHit(at: CGPoint(x: 300, y: 680), lanes: withNew, chips: chipRects, own: 11) == nil, "below the new lane, past the slop")
        expect(laneHit(at: CGPoint(x: 715, y: 39), lanes: withNew, chips: chipRects + [addChip], own: 11) == nil, "the + chip is a chip: its own drop")
        expect(newSpaceLane != 0, "the new lane is not the 'Other' bucket")

        // Room for the new lane: only when every section keeps 1.5× its minimum.
        expect(newLaneFits(free: 600, bands: 3, minimum: 60, gap: 22), "3 sections in 600 pt take the lane")
        expect(!newLaneFits(free: 300, bands: 3, minimum: 60, gap: 22), "3 sections in 300 pt: no lane")
        expect(!newLaneFits(free: 900, bands: 0, minimum: 60, gap: 22), "no sections: no lane")
        for i in 0..<200 {
            let n = Int(rng.next() % 9) + 1
            let free = 150 + CGFloat(rng.next() % 1200)
            let counts = (0..<n).map { _ in Int(rng.next() % 12) }
            let emphasized: Int? = rng.next() % 2 == 0 ? Int(rng.next() % UInt64(n)) : nil
            guard newLaneFits(free: free, bands: n, minimum: 60, gap: 22) else { continue }
            let left = free - newLaneHeight - 22
            let h = bandHeights(counts: counts, free: left, minimum: 60, emphasized: emphasized)
            expect(h.reduce(0, +) <= left + 0.5, "lane#\(i): sections overflow into the new lane")
            expect(h.allSatisfy { $0 >= 60 - 0.01 }, "lane#\(i): a section under its minimum")
        }

        // Desktop keys.
        expect(spaceKey(keyCode: 45, command: true, confirming: false, searching: false) == .add, "⌘N adds")
        expect(spaceKey(keyCode: 45, command: true, confirming: true, searching: false) == .add, "⌘N adds while asking")
        expect(spaceKey(keyCode: 51, command: true, confirming: false, searching: false) == .remove, "⌘⌫ removes")
        expect(spaceKey(keyCode: 117, command: true, confirming: false, searching: false) == .remove, "⌘⌦ removes")
        expect(spaceKey(keyCode: 51, command: true, confirming: false, searching: true) == .clearSearch, "⌘⌫ clears a filter")
        expect(spaceKey(keyCode: 51, command: true, confirming: true, searching: false) == .confirm, "⌘⌫ again confirms")
        expect(spaceKey(keyCode: 36, command: false, confirming: true, searching: false) == .confirm, "↩ confirms")
        expect(spaceKey(keyCode: 76, command: false, confirming: true, searching: true) == .confirm, "enter confirms")
        expect(spaceKey(keyCode: 53, command: false, confirming: true, searching: true) == .cancel, "esc cancels the question first")
        expect(spaceKey(keyCode: 53, command: false, confirming: false, searching: false) == nil, "esc without a question: Exposé's own")
        expect(spaceKey(keyCode: 36, command: false, confirming: false, searching: false) == nil, "↩ without a question opens")
        expect(spaceKey(keyCode: 51, command: false, confirming: true, searching: true) == nil, "⌫ edits the filter")
        expect(spaceKey(keyCode: 45, command: false, confirming: false, searching: false) == nil, "N types")
        for code: UInt16 in [13, 46, 12, 18, 19, 20, 123, 124] {
            expect(spaceKey(keyCode: code, command: true, confirming: false, searching: false) == nil, "⌘ key \(code) is not a Desktop key")
        }
        expect(ExposeMode.forCommandDigit(keyCode: 45) == nil, "⌘N does not switch modes")
        expect(removalTarget(underPointer: 13, browsing: [13, 21]) == 13, "⌘⌫: the pointer's browsed desktop")
        expect(removalTarget(underPointer: nil, browsing: [21]) == 21, "⌘⌫: the only browsed desktop")
        expect(removalTarget(underPointer: nil, browsing: [13, 21]) == nil, "⌘⌫: ambiguous, nothing")
        expect(removalTarget(underPointer: nil, browsing: []) == nil, "⌘⌫: not browsing, nothing")

        let passed = failures.isEmpty
        let report = passed
            ? "ExposeLayout interaction selftest PASS checks=\(checks)"
            : "ExposeLayout interaction selftest FAIL (\(failures.count)):\n" + failures.prefix(12).joined(separator: "\n")
        return (passed, report)
    }

    // MARK: - Self-check

    /// Random inputs, hard assertions: every slot inside the bounds, no overlaps, aspect ratio
    /// kept, one uniform scale ≤ maxScale, every id present. Returns (passed, report).
    /// Call from a dev flag, e.g. `--expose-selftest`.
    @discardableResult
    static func selfTest(iterations: Int = 400, seed: UInt64 = 0xA17_5EED) -> (passed: Bool, report: String) {
        var rng = SplitMix(seed: seed)
        var failures: [String] = []
        var worstAspect: CGFloat = 0
        var minScale: CGFloat = .greatestFiniteMagnitude
        for iteration in 0..<iterations {
            let count = Int(rng.next() % 30) + 1
            let screen = CGSize(width: 1280 + CGFloat(rng.next() % 1300), height: 720 + CGFloat(rng.next() % 800))
            var items: [Item] = []
            for i in 0..<count {
                let w = 120 + CGFloat(rng.next() % UInt64(screen.width - 100))
                let h = 90 + CGFloat(rng.next() % UInt64(screen.height - 80))
                let x = CGFloat(rng.next() % UInt64(screen.width)) - w / 3
                let y = CGFloat(rng.next() % UInt64(screen.height)) - h / 3
                items.append(Item(id: UInt32(i + 1), frame: CGRect(x: x, y: y, width: w, height: h)))
            }
            let bounds = CGRect(x: CGFloat(rng.next() % 200), y: CGFloat(rng.next() % 200),
                                width: 300 + CGFloat(rng.next() % 1800), height: 200 + CGFloat(rng.next() % 1000))
            let options = Options(gutter: 12 + CGFloat(rng.next() % 40), maxScale: 1.0)
            let slots = layout(items, in: bounds, options: options)

            func fail(_ message: String) { failures.append("#\(iteration) n=\(count): \(message)") }
            if slots.count != items.count { fail("missing ids \(slots.count)/\(items.count)") }
            var scales: [CGFloat] = []
            for item in items {
                guard let slot = slots[item.id] else { continue }
                let original = item.frame.width / item.frame.height
                let placed = slot.width / slot.height
                let drift = abs(original - placed) / original
                worstAspect = max(worstAspect, drift)
                if drift > 1e-6 { fail("aspect drift \(drift) id=\(item.id)") }
                let scale = slot.width / item.frame.width
                scales.append(scale)
                if scale > options.maxScale + 1e-9 { fail("upscaled \(scale)") }
                if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(slot) { fail("outside bounds id=\(item.id) \(slot) in \(bounds)") }
            }
            if let lo = scales.min(), let hi = scales.max() {
                minScale = min(minScale, lo)
                if hi - lo > 1e-9 { fail("non-uniform scale \(lo)…\(hi)") }
            }
            let rects = Array(slots.values)
            for a in 0..<rects.count {
                for b in (a + 1)..<rects.count {
                    let overlap = rects[a].insetBy(dx: 0.25, dy: 0.25).intersection(rects[b].insetBy(dx: 0.25, dy: 0.25))
                    if !overlap.isNull && overlap.width > 0 && overlap.height > 0 {
                        fail("overlap \(rects[a]) × \(rects[b])")
                    }
                }
            }
            if failures.count > 10 { break }
        }
        let chrome = chromeSelfTest()
        let interaction = interactionSelfTest()
        let passed = failures.isEmpty && chrome.passed && interaction.passed
        let spread = failures.isEmpty
            ? "ExposeLayout selftest PASS iterations=\(iterations) worstAspectDrift=\(worstAspect) minScale=\(String(format: "%.3f", minScale))"
            : "ExposeLayout selftest FAIL (\(failures.count)):\n" + failures.prefix(10).joined(separator: "\n")
        return (passed, spread + "\n" + chrome.report + "\n" + interaction.report)
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
