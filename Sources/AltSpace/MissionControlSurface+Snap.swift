// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreGraphics

// MARK: - Snap targets

/// Which Snap area the dragged outline's *center* is over, and the frame it maps to.
///
/// The Snap module's own layers and resolver: no modifier = halves at the edges and quarters in
/// the corners, ⌥ thirds, ⌃ sixths, ⌥⌃ eighths. Modifier zones come from
/// `SnapAreaGeometry.zones(for:…)` / `zoneIndex(at:…)` (shared with drag-to-snap, not a copy), and
/// every frame from `SnapGeometry`, so gaps and portrait variants are exactly Snap's. The window's
/// minimum size, fixed-size windows and "keep it on screen" are applied by `WindowAX.setFrame`.
///
/// The no-modifier layer is region-based on purpose: the miniature desk has no screen edge to push
/// against, so the outline's center picks a region (22 % corners, outer thirds). Stickiness is a
/// dead band in the caller (screen points since the last change), never "stay while inside the
/// previous *destination* rect": a half contains its corners, which made quarters unreachable.
enum MissionControlSnap {
    typealias Layer = SnapZoneLayer
    typealias Zone = SnapZone

    struct Target: Equatable {
        let action: SnapAction
        /// Global Quartz.
        let rect: CGRect
        let title: String
        let layer: Layer
    }

    /// Travel (screen points) a center needs since the last zone change before another zone wins.
    static let deadBand: CGFloat = 14

    static func layer(_ flags: NSEvent.ModifierFlags) -> Layer {
        .layer(option: flags.contains(.option), control: flags.contains(.control))
    }

    /// What the footer says about the layers while `layer` is active.
    static func hint(for layer: Layer) -> String {
        switch layer {
        case .edges: return String(localized: "⌥ thirds · ⌃ sixths · ⌥⌃ eighths")
        case .thirds: return String(localized: "⌥ thirds · add ⌃ for eighths")
        case .sixths: return String(localized: "⌃ sixths · add ⌥ for eighths")
        case .eighths: return String(localized: "⌥⌃ eighths")
        }
    }

    /// Every zone a modifier layer offers, in Quartz. Empty for `.edges`.
    static func zones(for layer: Layer, visible: CGRect, current: CGRect,
                      gaps: SnapGaps, options: SnapGeometryOptions) -> [Zone] {
        SnapAreaGeometry.zones(for: layer, visible: visible, current: current, gaps: gaps, options: options)
    }

    /// The target for an outline centered at `center` (Quartz) on a screen whose usable frame is
    /// `visible`. `previous` (same layer) keeps a modifier zone within Snap's hysteresis. Pure.
    static func target(center: CGPoint, visible: CGRect, current: CGRect, layer: Layer,
                       gaps: SnapGaps, options: SnapGeometryOptions, previous: Target? = nil) -> Target? {
        guard visible.width > 1, visible.height > 1 else { return nil }
        if layer != .edges {
            let zones = zones(for: layer, visible: visible, current: current, gaps: gaps, options: options)
            let previousIndex = previous.flatMap { old in
                old.layer == layer ? zones.firstIndex { $0.rect == old.rect } : nil
            }
            guard let index = SnapAreaGeometry.zoneIndex(at: center, in: zones, previous: previousIndex) else { return nil }
            let zone = zones[index]
            return Target(action: zone.action, rect: zone.rect, title: zone.title, layer: layer)
        }
        guard let action = edgeAction(at: center, in: visible),
              let rect = SnapGeometry.frame(for: action, in: visible, current: current,
                                            gaps: gaps, options: options) else { return nil }
        return Target(action: action, rect: rect, title: action.title, layer: .edges)
    }

    /// No-modifier selection regions: a 22 % box in each corner is a quarter, the outer third of
    /// each side is a half, the middle is a free move.
    static func edgeAction(at center: CGPoint, in visible: CGRect) -> SnapAction? {
        let cornerX = visible.width * 0.22
        let cornerY = visible.height * 0.22
        let left = center.x < visible.minX + cornerX
        let right = center.x > visible.maxX - cornerX
        let top = center.y < visible.minY + cornerY
        let bottom = center.y > visible.maxY - cornerY
        if left, top { return .topLeft }
        if right, top { return .topRight }
        if left, bottom { return .bottomLeft }
        if right, bottom { return .bottomRight }
        if center.x < visible.minX + visible.width / 3 { return .leftHalf }
        if center.x > visible.maxX - visible.width / 3 { return .rightHalf }
        if center.y < visible.minY + visible.height / 3 { return .topHalf }
        if center.y > visible.maxY - visible.height / 3 { return .bottomHalf }
        return nil
    }

    /// The caller's resolution step, shared by the view and the self-check: resolve, then hold
    /// the previous zone inside the dead band unless the layer changed.
    static func resolve(center: CGPoint, visible: CGRect, current: CGRect, layer: Layer,
                        gaps: SnapGaps, options: SnapGeometryOptions,
                        previous: Target?, lastChange: CGPoint?) -> (target: Target?, lastChange: CGPoint?) {
        var candidate = target(center: center, visible: visible, current: current, layer: layer,
                               gaps: gaps, options: options, previous: previous)
        // No target means the edge layer's free middle (modifier layers always resolve), so
        // "nothing → a half" is held by the dead band too; only a layer change skips it.
        let sameLayer = (previous?.layer ?? .edges) == layer
        if let last = lastChange, sameLayer, candidate != previous,
           hypot(center.x - last.x, center.y - last.y) < deadBand {
            candidate = previous
        }
        let changed = candidate != previous
        return (candidate, changed ? center : lastChange)
    }

    // MARK: - Self-check

    /// Walks the pointer paths the council used to prove SP-02 through the real resolver plus the
    /// dead band, and checks every modifier layer resolves. Pure; safe beside a running app.
    static func selfCheck() -> (report: String, failures: [String]) {
        let visible = CGRect(x: 0, y: 25, width: 1920, height: 1030)
        let current = CGRect(x: 400, y: 200, width: 800, height: 600)
        var failures: [String] = []
        var lines: [String] = []

        func walk(_ name: String, _ points: [CGPoint], layer: Layer = .edges) -> [String] {
            var previous: Target?
            var lastChange: CGPoint?
            var sequence: [String] = []
            for point in points {
                (previous, lastChange) = resolve(center: point, visible: visible, current: current, layer: layer,
                                                 gaps: .none, options: .default,
                                                 previous: previous, lastChange: lastChange)
                let title = previous?.title ?? "none"
                if sequence.last != title { sequence.append(title) }
            }
            lines.append("\(name): \(sequence.joined(separator: " -> "))")
            return sequence
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ n: Int = 200) -> [CGPoint] {
            (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }

        let a = walk("center -> left middle -> top-left corner",
                     line(CGPoint(x: 960, y: 540), CGPoint(x: 100, y: 540)) + line(CGPoint(x: 100, y: 540), CGPoint(x: 60, y: 60)))
        if a.last != SnapAction.topLeft.title { failures.append("quarter reachable from a half (got \(a.last ?? "-"))") }
        let b = walk("top-left corner -> left middle", line(CGPoint(x: 60, y: 60), CGPoint(x: 60, y: 540)))
        if b.last != SnapAction.leftHalf.title { failures.append("half reachable from a quarter (got \(b.last ?? "-"))") }
        let c = walk("top-left -> bottom-left", line(CGPoint(x: 60, y: 60), CGPoint(x: 60, y: 1000)))
        if c.last != SnapAction.bottomLeft.title { failures.append("corner to corner (got \(c.last ?? "-"))") }
        // Jitter on a boundary may cross once, never flicker back and forth.
        let jitter = (0..<60).map { CGPoint(x: 640 + ($0 % 2 == 0 ? -3 : 3), y: 540) }
        let d = walk("jitter on the left-half boundary", line(CGPoint(x: 300, y: 540), CGPoint(x: 637, y: 540), 40) + jitter)
        if d.count > 2 { failures.append("boundary jitter flickers (\(d))") }

        for layer in [Layer.thirds, .sixths, .eighths] {
            let zones = zones(for: layer, visible: visible, current: current, gaps: .none, options: .default)
            let expected = layer == .thirds ? 3 : (layer == .sixths ? 6 : 8)
            if zones.count != expected { failures.append("\(layer) has \(zones.count) zones") }
            let union = zones.reduce(CGRect.null) { $0.union($1.rect) }
            if !SnapGeometry.approximatelyEqual(union, visible, tolerance: 2) {
                failures.append("\(layer) zones do not cover the screen (\(union))")
            }
            let sweep = walk("\(layer) sweep", line(CGPoint(x: 10, y: 300), CGPoint(x: 1910, y: 900)), layer: layer)
            if sweep.contains("none") { failures.append("\(layer) sweep left a hole") }
        }
        // A modifier pressed with the pointer still switches layer at once (no dead band).
        let half = resolve(center: CGPoint(x: 200, y: 540), visible: visible, current: current, layer: .edges,
                           gaps: .none, options: .default, previous: nil, lastChange: nil)
        let third = resolve(center: CGPoint(x: 200, y: 540), visible: visible, current: current, layer: .thirds,
                            gaps: .none, options: .default, previous: half.target, lastChange: half.lastChange)
        if third.target?.layer != .thirds { failures.append("layer change waits for the dead band") }
        if layer([.option, .control]) != .eighths || layer(.control) != .sixths
            || layer(.option) != .thirds || layer([]) != .edges || layer([.command, .shift]) != .edges {
            failures.append("modifier → layer mapping")
        }
        lines.append(failures.isEmpty ? "RESULT: PASS" : "RESULT: FAIL \(failures)")
        return (lines.joined(separator: "\n"), failures)
    }
}
