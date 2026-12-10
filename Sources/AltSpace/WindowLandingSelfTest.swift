// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// The placement planner's pure cases, run by `--overview-selftest` (no flag of its own, so no
/// companion entry in `SingleInstance`). Reads and writes nothing.
enum WindowLandingSelfTest {
    static func checks() -> [(name: String, ok: Bool, detail: String)] {
        var out: [(String, Bool, String)] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            out.append(("placement: " + name, ok, ok ? "" : detail()))
        }
        typealias P = WindowLandingPlanner
        // A 1920×1080 display under a 25 pt menu bar and a 60 pt Dock; a 1440×900 one to its left.
        let big = CGRect(x: 0, y: 25, width: 1920, height: 995)
        let small = CGRect(x: -1440, y: 25, width: 1440, height: 810)
        let gaps = SnapGaps(inner: 8, top: 0, left: 0, bottom: 0, right: 0)
        func inside(_ rect: CGRect, _ bounds: CGRect) -> Bool { bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect) }

        // Edges and corners of the drop point.
        check("edge: left", P.edgeAction(at: CGPoint(x: 0.05, y: 0.5)) == .leftHalf)
        check("edge: right", P.edgeAction(at: CGPoint(x: 0.95, y: 0.5)) == .rightHalf)
        check("edge: top", P.edgeAction(at: CGPoint(x: 0.5, y: 0.04)) == .topHalf)
        check("edge: bottom", P.edgeAction(at: CGPoint(x: 0.5, y: 0.97)) == .bottomHalf)
        check("corner: top left", P.edgeAction(at: CGPoint(x: 0.05, y: 0.1)) == .topLeft)
        check("corner: along the right edge low", P.edgeAction(at: CGPoint(x: 0.97, y: 0.85)) == .bottomRight)
        check("middle: no edge", P.edgeAction(at: CGPoint(x: 0.5, y: 0.5)) == nil)
        check("near but outside the band: no edge", P.edgeAction(at: CGPoint(x: 0.2, y: 0.5)) == nil)

        // 1. A drop on the left edge with Snap on: Snap's own left half, gaps included.
        let window = CGRect(x: 600, y: 200, width: 800, height: 600)
        let snapped = P.plan(.init(visible: big, frame: window, hint: CGPoint(x: 0.03, y: 0.5), snapEnabled: true, gaps: gaps))
        let half = SnapGeometry.frame(for: .leftHalf, in: big, current: window, gaps: gaps)
        check("snap: left edge → left half", snapped?.frame == half.map(SnapGeometry.rounded) && snapped?.reason == .snapped(.leftHalf),
              "\(String(describing: snapped)) vs \(String(describing: half))")
        let cornered = P.plan(.init(visible: big, frame: window, hint: CGPoint(x: 0.96, y: 0.06), snapEnabled: true))
        check("snap: corner → quarter", cornered?.reason == .snapped(.topRight), "\(String(describing: cornered))")
        // Snap off: the edge means nothing; the window goes where it was dropped, on screen.
        let unsnapped = P.plan(.init(visible: big, frame: window, hint: CGPoint(x: 0.03, y: 0.5), snapEnabled: false))
        check("snap off: no half, kept on screen", unsnapped.map { $0.reason == .kept && inside($0.frame, big) && $0.frame.size == window.size } == true,
              "\(String(describing: unsnapped))")

        // 2. Empty desktop, same display, already fine: nothing moves.
        check("no-op: empty desktop, already on screen", P.plan(.init(visible: big, frame: window)) == nil)
        check("no-op: a 3 pt nudge is not worth it",
              P.plan(.init(visible: big, frame: window, hint: CGPoint(x: (window.midX + 3) / 1920, y: (window.midY - 25) / 995))) == nil)
        // Partly off screen (under the Dock): slid back, same size.
        let low = CGRect(x: 1500, y: 700, width: 700, height: 500)
        let slid = P.plan(.init(visible: big, frame: low))
        check("on screen: slid back inside, size kept", slid.map { inside($0.frame, big) && $0.frame.size == low.size } == true,
              "\(String(describing: slid))")

        // Crossing to a smaller display: scaled proportionally, relative position kept.
        let onBig = CGRect(x: 960, y: 300, width: 1200, height: 700)    // spans to the right edge
        let crossed = P.plan(.init(visible: small, frame: onBig, origin: onBig, source: big))
        if let frame = crossed?.frame {
            let ratio = (onBig.width / onBig.height) / (frame.width / frame.height)
            check("cross: fits the smaller display", inside(frame, small), "\(frame)")
            check("cross: aspect kept", abs(ratio - 1) < 0.02, "ratio \(ratio)")
            check("cross: scaled by the display ratio", abs(frame.width - onBig.width * 0.75) < 2, "\(frame.width)")
            check("cross: right side stays right", frame.midX > small.midX, "\(frame)")
        } else {
            check("cross: planned", false, "nil")
        }
        // Crossing to a larger display: same size, mapped position.
        let onSmall = CGRect(x: -1300, y: 100, width: 600, height: 400)
        let grown = P.plan(.init(visible: big, frame: onSmall, origin: onSmall, source: small))
        check("cross: larger display keeps the size", grown.map { $0.frame.size == onSmall.size && inside($0.frame, big) } == true,
              "\(String(describing: grown))")
        // Bigger than the destination itself: shrunk uniformly to fit.
        let huge = CGRect(x: 0, y: 25, width: 1900, height: 990)
        let fitted = P.plan(.init(visible: small, frame: huge.offsetBy(dx: -1440, dy: 0)))
        check("fit: larger than the screen shrinks to fit", fitted.map { inside($0.frame, small) } == true, "\(String(describing: fitted))")
        // Nowhere near the destination and nothing to map from: centred.
        let lost = CGRect(x: 5000, y: 3000, width: 800, height: 600)
        let centred = P.plan(.init(visible: big, frame: lost))
        check("empty: lost window is centred", centred.map { abs($0.frame.midX - big.midX) < 1 && abs($0.frame.midY - big.midY) < 1 } == true,
              "\(String(describing: centred))")

        // 3. Overlap: the left half is taken; a window dropped on it goes to the free right half.
        let occupant = CGRect(x: 0, y: 25, width: 960, height: 995)
        let onTop = CGRect(x: 100, y: 200, width: 800, height: 600)
        let avoided = P.plan(.init(visible: big, frame: onTop, others: [occupant]))
        if let plan = avoided {
            check("overlap: moved off the occupied half", P.covered(plan.frame, by: [occupant]) <= P.freeEnough, "\(plan)")
            check("overlap: full size kept when it fits", plan.frame.size == onTop.size, "\(plan)")
            check("overlap: on screen", inside(plan.frame, big), "\(plan)")
        } else {
            check("overlap: planned", false, "nil")
        }
        // Only room for a smaller window: shrunk, but not below the minimum.
        let wall = [CGRect(x: 0, y: 25, width: 1300, height: 995)]
        let squeezed = P.plan(.init(visible: big, frame: CGRect(x: 200, y: 100, width: 1000, height: 800), others: wall))
        if let plan = squeezed {
            check("shrink: smaller and mostly free", plan.frame.width < 1000 && P.covered(plan.frame, by: wall) <= 0.2, "\(plan)")
            check("shrink: not below the minimum", plan.frame.width >= 480 - 0.5 && plan.frame.height >= 320 - 0.5, "\(plan)")
        } else {
            check("shrink: planned", false, "nil")
        }
        // A light overlap is not worth a move.
        let corner = [CGRect(x: 0, y: 25, width: 300, height: 300)]
        check("overlap: light overlap stays put", P.plan(.init(visible: big, frame: CGRect(x: 200, y: 200, width: 800, height: 600), others: corner)) == nil)
        // Fully tiled desktop: nowhere better, so it stays (no jumpy move).
        let tiled = [CGRect(x: 0, y: 25, width: 960, height: 995), CGRect(x: 960, y: 25, width: 960, height: 995)]
        check("overlap: nothing better, nothing moves", P.plan(.init(visible: big, frame: window, others: tiled)) == nil)
        // Overlap is counted once however many windows pile up on one spot.
        let pile = Array(repeating: CGRect(x: 0, y: 0, width: 100, height: 100), count: 4)
        check("union: stacked windows count once", abs(P.covered(CGRect(x: 0, y: 0, width: 100, height: 200), by: P.union(of: pile)) - 0.5) < 0.001)
        // A drop point in the free half pulls the window there.
        let pulled = P.plan(.init(visible: big, frame: onTop, others: [occupant], hint: CGPoint(x: 0.75, y: 0.5)))
        check("hint: lands around the drop point", pulled.map { $0.frame.midX > 960 && P.covered($0.frame, by: [occupant]) <= P.freeEnough } == true,
              "\(String(describing: pulled))")
        return out
    }
}
