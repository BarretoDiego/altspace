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
        let passed = failures.isEmpty
        let report = passed
            ? "ExposeLayout selftest PASS iterations=\(iterations) worstAspectDrift=\(worstAspect) minScale=\(String(format: "%.3f", minScale))"
            : "ExposeLayout selftest FAIL (\(failures.count)):\n" + failures.prefix(10).joined(separator: "\n")
        return (passed, report)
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
