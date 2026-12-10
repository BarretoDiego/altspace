// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

// MARK: - Actions

/// Every Snap action. The raw values are the identifiers Rectangle uses in its preferences, so
/// "Import from Rectangle" can map its shortcuts by name.
enum SnapAction: String, CaseIterable, Codable, Identifiable {
    case leftHalf, rightHalf, centerHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird
    case firstTwoThirds, centerTwoThirds, lastTwoThirds
    case firstFourth, secondFourth, thirdFourth, lastFourth, firstThreeFourths, lastThreeFourths
    case topLeftSixth, topCenterSixth, topRightSixth, bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case topLeftEighth, topCenterLeftEighth, topCenterRightEighth, topRightEighth
    case bottomLeftEighth, bottomCenterLeftEighth, bottomCenterRightEighth, bottomRightEighth
    case maximize, almostMaximize, maximizeHeight, larger, smaller, center, restore
    case nextDisplay, previousDisplay
    case moveLeft, moveRight, moveUp, moveDown

    var id: String { rawValue }

    /// The raw value is the English name and the catalog key: show it with `loc(group.rawValue)`.
    enum Group: String, CaseIterable {
        case halves = "Halves"
        case corners = "Corners"
        case thirds = "Thirds"
        case fourths = "Fourths"
        case sixths = "Sixths"
        case eighths = "Eighths"
        case size = "Size"
        case move = "Move to Edge"
        case display = "Displays"
    }

    var group: Group {
        switch self {
        case .leftHalf, .rightHalf, .centerHalf, .topHalf, .bottomHalf: return .halves
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .corners
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .centerTwoThirds, .lastTwoThirds: return .thirds
        case .firstFourth, .secondFourth, .thirdFourth, .lastFourth, .firstThreeFourths, .lastThreeFourths: return .fourths
        case .topLeftSixth, .topCenterSixth, .topRightSixth, .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth: return .sixths
        case .topLeftEighth, .topCenterLeftEighth, .topCenterRightEighth, .topRightEighth,
             .bottomLeftEighth, .bottomCenterLeftEighth, .bottomCenterRightEighth, .bottomRightEighth: return .eighths
        case .maximize, .almostMaximize, .maximizeHeight, .larger, .smaller, .center, .restore: return .size
        case .moveLeft, .moveRight, .moveUp, .moveDown: return .move
        case .nextDisplay, .previousDisplay: return .display
        }
    }

    /// English name, also the catalog key (`resources/Localization/modules.json`): selftests and
    /// `displayTitle(portrait:)` compare and compose it, so screens show it with `loc(title)`.
    var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .centerHalf: return "Center Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .firstTwoThirds: return "First Two Thirds"
        case .centerTwoThirds: return "Center Two Thirds"
        case .lastTwoThirds: return "Last Two Thirds"
        case .firstFourth: return "First Fourth"
        case .secondFourth: return "Second Fourth"
        case .thirdFourth: return "Third Fourth"
        case .lastFourth: return "Last Fourth"
        case .firstThreeFourths: return "First Three Fourths"
        case .lastThreeFourths: return "Last Three Fourths"
        case .topLeftSixth: return "Top Left Sixth"
        case .topCenterSixth: return "Top Center Sixth"
        case .topRightSixth: return "Top Right Sixth"
        case .bottomLeftSixth: return "Bottom Left Sixth"
        case .bottomCenterSixth: return "Bottom Center Sixth"
        case .bottomRightSixth: return "Bottom Right Sixth"
        case .topLeftEighth: return "Top Left Eighth"
        case .topCenterLeftEighth: return "Top Center Left Eighth"
        case .topCenterRightEighth: return "Top Center Right Eighth"
        case .topRightEighth: return "Top Right Eighth"
        case .bottomLeftEighth: return "Bottom Left Eighth"
        case .bottomCenterLeftEighth: return "Bottom Center Left Eighth"
        case .bottomCenterRightEighth: return "Bottom Center Right Eighth"
        case .bottomRightEighth: return "Bottom Right Eighth"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .maximizeHeight: return "Maximize Height"
        case .larger: return "Larger"
        case .smaller: return "Smaller"
        case .center: return "Move to Center"
        case .restore: return "Restore"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        case .moveLeft: return "Move to Left Edge"
        case .moveRight: return "Move to Right Edge"
        case .moveUp: return "Move to Top Edge"
        case .moveDown: return "Move to Bottom Edge"
        }
    }

    /// Unit-space tile (top-left origin) on a landscape screen; nil for actions that do not map
    /// to a fixed tile (size, move, display, restore).
    var landscapeTile: CGRect? {
        let third: CGFloat = 1.0 / 3.0
        switch self {
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .centerHalf: return CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .firstThird: return CGRect(x: 0, y: 0, width: third, height: 1)
        case .centerThird: return CGRect(x: third, y: 0, width: third, height: 1)
        case .lastThird: return CGRect(x: 2 * third, y: 0, width: third, height: 1)
        case .firstTwoThirds: return CGRect(x: 0, y: 0, width: 2 * third, height: 1)
        case .centerTwoThirds: return CGRect(x: third / 2, y: 0, width: 2 * third, height: 1)
        case .lastTwoThirds: return CGRect(x: third, y: 0, width: 2 * third, height: 1)
        case .firstFourth: return CGRect(x: 0, y: 0, width: 0.25, height: 1)
        case .secondFourth: return CGRect(x: 0.25, y: 0, width: 0.25, height: 1)
        case .thirdFourth: return CGRect(x: 0.5, y: 0, width: 0.25, height: 1)
        case .lastFourth: return CGRect(x: 0.75, y: 0, width: 0.25, height: 1)
        case .firstThreeFourths: return CGRect(x: 0, y: 0, width: 0.75, height: 1)
        case .lastThreeFourths: return CGRect(x: 0.25, y: 0, width: 0.75, height: 1)
        case .topLeftSixth: return CGRect(x: 0, y: 0, width: third, height: 0.5)
        case .topCenterSixth: return CGRect(x: third, y: 0, width: third, height: 0.5)
        case .topRightSixth: return CGRect(x: 2 * third, y: 0, width: third, height: 0.5)
        case .bottomLeftSixth: return CGRect(x: 0, y: 0.5, width: third, height: 0.5)
        case .bottomCenterSixth: return CGRect(x: third, y: 0.5, width: third, height: 0.5)
        case .bottomRightSixth: return CGRect(x: 2 * third, y: 0.5, width: third, height: 0.5)
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        default:
            guard let index = Self.eighthsOrder.firstIndex(of: self) else { return nil }
            return CGRect(x: CGFloat(index % 4) * 0.25, y: CGFloat(index / 4) * 0.5, width: 0.25, height: 0.5)
        }
    }

    /// Eighths, row by row: four columns by two rows on a landscape screen.
    static let eighthsOrder: [SnapAction] = [.topLeftEighth, .topCenterLeftEighth, .topCenterRightEighth, .topRightEighth,
                                             .bottomLeftEighth, .bottomCenterLeftEighth, .bottomCenterRightEighth, .bottomRightEighth]

    /// On a portrait screen, columns become rows: thirds/fourths stack top→bottom and sixths
    /// read as a 2×3 grid.
    var portraitTile: CGRect? {
        switch group {
        case .thirds, .fourths:
            guard let tile = landscapeTile else { return nil }
            return CGRect(x: 0, y: tile.minX, width: 1, height: tile.width)
        case .halves where self == .centerHalf:
            return CGRect(x: 0, y: 0.25, width: 1, height: 0.5)
        case .sixths:
            let order: [SnapAction] = [.topLeftSixth, .topCenterSixth, .topRightSixth,
                                       .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
            guard let index = order.firstIndex(of: self) else { return nil }
            let third: CGFloat = 1.0 / 3.0
            return CGRect(x: CGFloat(index % 2) * 0.5, y: CGFloat(index / 2) * third, width: 0.5, height: third)
        case .eighths:
            // Two columns by four rows, read row by row like the landscape order.
            guard let index = Self.eighthsOrder.firstIndex(of: self) else { return nil }
            return CGRect(x: CGFloat(index % 2) * 0.5, y: CGFloat(index / 2) * 0.25, width: 0.5, height: 0.25)
        default:
            return landscapeTile
        }
    }
}

// MARK: - Gaps and options

struct SnapGaps: Codable, Equatable {
    /// Space between two tiled windows (and between a window and the screen edge).
    var inner: CGFloat = 0
    /// Extra space kept free along each screen edge.
    var top: CGFloat = 0
    var left: CGFloat = 0
    var bottom: CGFloat = 0
    var right: CGFloat = 0

    static let none = SnapGaps()
}

struct SnapGeometryOptions: Equatable {
    /// Fraction of the usable frame Almost Maximize covers.
    var almostMaximize = CGSize(width: 0.9, height: 0.9)
    /// Points Larger/Smaller add to or remove from the width and the height (half on each side),
    /// like Rectangle's "size offset".
    var sizeStep: CGFloat = 30
    /// Repeat count for cycling half/corner sizes: 0 → 1/2, 1 → 2/3, 2 → 1/3.
    var cycle: Int = 0
    /// Maximize leaves the inner gap around the window.
    var gapsOnMaximize = true
    /// Smaller never goes below this fraction of the usable frame.
    var minimumFraction: CGFloat = 0.25

    static let `default` = SnapGeometryOptions()
}

// MARK: - Geometry (pure)

/// Pure geometry: no AppKit, no AX. Every rect is Quartz (top-left origin, y down), which is
/// also what AX writes take, and works with negative coordinates (displays left of / above the
/// primary).
enum SnapGeometry {

    static let cycleFractions: [CGFloat] = [0.5, 2.0 / 3.0, 1.0 / 3.0]

    /// The usable frame after screen-edge gaps.
    static func container(_ visibleFrame: CGRect, gaps: SnapGaps) -> CGRect {
        CGRect(x: visibleFrame.minX + gaps.left,
               y: visibleFrame.minY + gaps.top,
               width: max(1, visibleFrame.width - gaps.left - gaps.right),
               height: max(1, visibleFrame.height - gaps.top - gaps.bottom))
    }

    /// The point rectangle for a unit rectangle (top-left origin, y down) of `visible`, which is
    /// Quartz too (top-left origin): unit y = 0 is the top of the screen. No gaps; use
    /// `tile(_:in:gap:)` for a tile that keeps the configured gaps.
    static func frame(unit: CGRect, in visible: CGRect) -> CGRect {
        CGRect(x: visible.minX + unit.minX * visible.width,
               y: visible.minY + unit.minY * visible.height,
               width: unit.width * visible.width,
               height: unit.height * visible.height).integral
    }

    /// A drawn preset (or any unit rect) as a tile on `visibleFrame` with the Snap gaps applied
    /// exactly like the built-in tiles.
    static func frame(unit: CGRect, in visibleFrame: CGRect, gaps: SnapGaps) -> CGRect {
        tile(unit, in: container(visibleFrame, gaps: gaps), gap: max(0, gaps.inner))
    }

    /// Target frame for `action` on a screen whose usable frame is `visibleFrame`.
    /// Returns nil for actions that do not compute a frame from one screen
    /// (`restore`, `nextDisplay`, `previousDisplay`).
    static func frame(for action: SnapAction, in visibleFrame: CGRect, current: CGRect,
                      gaps: SnapGaps = .none, options: SnapGeometryOptions = .default) -> CGRect? {
        let box = container(visibleFrame, gaps: gaps)
        let gap = max(0, gaps.inner)
        let portrait = visibleFrame.height > visibleFrame.width

        switch action {
        case .restore, .nextDisplay, .previousDisplay:
            return nil

        case .maximize:
            return options.gapsOnMaximize ? rounded(box.insetBy(dx: gap, dy: gap)) : rounded(box)

        case .almostMaximize:
            let inner = box.insetBy(dx: gap, dy: gap)
            let size = CGSize(width: inner.width * clampFraction(options.almostMaximize.width),
                              height: inner.height * clampFraction(options.almostMaximize.height))
            return rounded(CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2,
                                  width: size.width, height: size.height))

        case .maximizeHeight:
            let inner = box.insetBy(dx: gap, dy: gap)
            let width = min(current.width, inner.width)
            let x = clamp(current.minX, inner.minX, inner.maxX - width)
            return rounded(CGRect(x: x, y: inner.minY, width: width, height: inner.height))

        case .larger, .smaller:
            return rounded(resized(current, larger: action == .larger, in: box.insetBy(dx: gap, dy: gap),
                                   edgeTolerance: gap > 0 ? gap : 5, options: options))

        case .center:
            let inner = box.insetBy(dx: gap, dy: gap)
            let size = CGSize(width: min(current.width, inner.width), height: min(current.height, inner.height))
            return rounded(CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2,
                                  width: size.width, height: size.height))

        case .moveLeft, .moveRight, .moveUp, .moveDown:
            // Rectangle: the window keeps its size, goes to the edge and is centred on the
            // other axis; a window taller (wider) than the screen gets the screen's height (width).
            let inner = box.insetBy(dx: gap, dy: gap)
            var width = min(current.width, inner.width)
            var height = min(current.height, inner.height)
            var x: CGFloat
            var y: CGFloat
            switch action {
            case .moveLeft, .moveRight:
                x = action == .moveLeft ? inner.minX : inner.maxX - width
                y = (inner.minY + (inner.height - height) / 2).rounded()
                if current.height >= inner.height { height = inner.height; y = inner.minY }
            default:
                y = action == .moveUp ? inner.minY : inner.maxY - height
                x = (inner.minX + (inner.width - width) / 2).rounded()
                if current.width >= inner.width { width = inner.width; x = inner.minX }
            }
            return rounded(CGRect(x: x, y: y, width: width, height: height))

        default:
            guard var unit = portrait ? action.portraitTile : action.landscapeTile else { return nil }
            unit = cycled(unit, action: action, cycle: options.cycle, portrait: portrait)
            return tile(unit, in: box, gap: gap)
        }
    }

    /// Larger / Smaller the way Rectangle does it: the width and the height change by `sizeStep`
    /// in total (half on each side). An edge that touches the usable frame stays on it (the
    /// "curtain"), a window touching every edge shrinks around its centre, and Smaller never goes
    /// below `minimumFraction` of the usable frame (it leaves the window as it is instead).
    static func resized(_ current: CGRect, larger: Bool, in inner: CGRect, edgeTolerance: CGFloat,
                        options: SnapGeometryOptions) -> CGRect {
        let offset = (larger ? 1 : -1) * max(1, options.sizeStep)
        let half = (offset / 2).rounded(.down)
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= edgeTolerance }
        let atLeft = near(current.minX, inner.minX), atRight = near(current.maxX, inner.maxX)
        let atTop = near(current.minY, inner.minY), atBottom = near(current.maxY, inner.maxY)

        var r = current
        r.size.width = current.width + offset
        r.origin.x = current.minX - half
        if atRight {
            r.origin.x = inner.maxX - r.width
            if atLeft { r.size.width = inner.width }
        }
        if atLeft { r.origin.x = inner.minX }
        if r.width >= inner.width { r.size.width = inner.width }

        r.size.height = current.height + offset
        r.origin.y = current.minY - half
        if atTop {
            r.origin.y = inner.minY
            if atBottom { r.size.height = inner.height }
        }
        if atBottom && !atTop { r.origin.y = inner.maxY - r.height }
        if r.height >= inner.height {
            r.size.height = inner.height
            r.origin.y = current.minY
        }

        if atLeft && atRight && atTop && atBottom && offset < 0 {
            r = CGRect(x: current.minX - half, y: current.minY - half,
                       width: current.width + offset, height: current.height + offset)
        }
        if !larger, r.width < inner.width * options.minimumFraction || r.height < inner.height * options.minimumFraction {
            return current
        }
        return keepInside(r, inner)
    }

    /// Halves and corners cycle their width (or height for top/bottom halves) 1/2 → 2/3 → 1/3.
    static func cycled(_ unit: CGRect, action: SnapAction, cycle: Int, portrait: Bool) -> CGRect {
        guard cycle > 0 else { return unit }
        let fraction = cycleFractions[cycle % cycleFractions.count]
        var unit = unit
        switch action {
        case .leftHalf, .topLeft, .bottomLeft:
            unit.size.width = fraction
        case .rightHalf, .topRight, .bottomRight:
            unit.origin.x = 1 - fraction
            unit.size.width = fraction
        case .topHalf:
            unit.size.height = fraction
        case .bottomHalf:
            unit.origin.y = 1 - fraction
            unit.size.height = fraction
        default:
            break
        }
        return unit
    }

    /// Unit tile → points, with `gap` between neighbours and from the container edges.
    static func tile(_ unit: CGRect, in box: CGRect, gap: CGFloat) -> CGRect {
        let epsilon: CGFloat = 0.0001
        var minX = box.minX + unit.minX * box.width
        var maxX = box.minX + unit.maxX * box.width
        var minY = box.minY + unit.minY * box.height
        var maxY = box.minY + unit.maxY * box.height
        // Round the shared boundaries first so neighbours always meet at the same pixel.
        minX = minX.rounded(); maxX = maxX.rounded(); minY = minY.rounded(); maxY = maxY.rounded()
        minX += unit.minX < epsilon ? gap : gap / 2
        maxX -= unit.maxX > 1 - epsilon ? gap : gap / 2
        minY += unit.minY < epsilon ? gap : gap / 2
        maxY -= unit.maxY > 1 - epsilon ? gap : gap / 2
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    /// Next/previous display for a window Snap did not place: Rectangle centres it on the new
    /// usable frame and keeps its size (shrunk to fit when the new screen is smaller).
    static func frame(centering current: CGRect, on target: CGRect) -> CGRect {
        let size = CGSize(width: min(current.width, target.width), height: min(current.height, target.height))
        return rounded(CGRect(x: target.midX - size.width / 2, y: target.midY - size.height / 2,
                              width: size.width, height: size.height))
    }

    /// Keep the window's position and size relative to the usable frame (environments).
    static func frame(mapping current: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return keepInside(current, target) }
        let sx = target.width / source.width
        let sy = target.height / source.height
        let mapped = CGRect(x: target.minX + (current.minX - source.minX) * sx,
                            y: target.minY + (current.minY - source.minY) * sy,
                            width: current.width * sx, height: current.height * sy)
        return rounded(keepInside(mapped, target))
    }

    /// Index of the adjacent display in a left→right ordered list, wrapping around.
    static func adjacentIndex(from index: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return ((index + (forward ? 1 : -1)) % count + count) % count
    }

    /// Where a window of `size` goes when the intended tile is `target`: anchored to the side of
    /// the usable frame the tile hugs (left tile → left edge, right tile → right edge, middle
    /// tile → centered), then kept inside `visible`. Used for fixed-size windows and for windows
    /// whose minimum size beat the requested one.
    static func fit(size: CGSize, into target: CGRect, within visible: CGRect) -> CGRect {
        func axis(_ length: CGFloat, _ tMin: CGFloat, _ tMax: CGFloat, _ vMin: CGFloat, _ vMax: CGFloat) -> CGFloat {
            let tMid = (tMin + tMax) / 2
            let vMid = (vMin + vMax) / 2
            let value: CGFloat
            if abs(tMid - vMid) < 1 { value = tMid - length / 2 }
            else if tMid < vMid { value = tMin }
            else { value = tMax - length }
            if length >= vMax - vMin { return vMin }
            return clamp(value, vMin, vMax - length)
        }
        let x = axis(size.width, target.minX, target.maxX, visible.minX, visible.maxX)
        let y = axis(size.height, target.minY, target.maxY, visible.minY, visible.maxY)
        return rounded(CGRect(origin: CGPoint(x: x, y: y), size: size))
    }

    /// Shift (never resize unless it is larger) `rect` so it lies inside `bounds`.
    static func keepInside(_ rect: CGRect, _ bounds: CGRect) -> CGRect {
        let width = min(rect.width, bounds.width)
        let height = min(rect.height, bounds.height)
        return CGRect(x: clamp(rect.minX, bounds.minX, bounds.maxX - width),
                      y: clamp(rect.minY, bounds.minY, bounds.maxY - height),
                      width: width, height: height)
    }

    /// Two frames are "the same" for repeat detection when every edge is within `tolerance`.
    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        guard high >= low else { return low }
        return min(max(value, low), high)
    }

    private static func clampFraction(_ value: CGFloat) -> CGFloat { min(max(value, 0.3), 1) }

    static func rounded(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
               width: rect.width.rounded(), height: rect.height.rounded())
    }
}

// MARK: - Snap areas (pure)

/// Edge or corner of a screen a dragged window can be dropped on.
enum SnapEdge: Int, CaseIterable, Codable, Identifiable {
    // Raw values match Rectangle's `Directional` so its snap-area config imports directly.
    case topLeft = 1, top = 2, topRight = 3, left = 4, right = 5, bottomLeft = 6, bottom = 7, bottomRight = 8

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .topLeft: return "Top Left Corner"
        case .top: return "Top Edge"
        case .topRight: return "Top Right Corner"
        case .left: return "Left Edge"
        case .right: return "Right Edge"
        case .bottomLeft: return "Bottom Left Corner"
        case .bottom: return "Bottom Edge"
        case .bottomRight: return "Bottom Right Corner"
        }
    }
}

/// Edge behaviours that pick an action from where along the edge the cursor is. The negative
/// raw values are Rectangle's compound snap areas (so its snap-area config imports with the same
/// meaning); values below -100 are AltSpace's own.
enum SnapCompound: Int, CaseIterable, Codable, Identifiable {
    case leftTopBottomHalf = -2       // left half; top/bottom half near the corners
    case rightTopBottomHalf = -3
    case thirds = -4                  // first/center/last third; toward center: two thirds
    case portraitThirdsSide = -5      // portrait sides: halves near corners, thirds elsewhere
    case halves = -6                  // left or right half by cursor x
    case topSixths = -7               // from a top corner: sixths along the edge; else maximize
    case bottomSixths = -8            // from a bottom corner: sixths along the edge; else thirds
    case fourths = -9                 // fourth under the cursor
    case portraitTopBottomHalves = -10 // top or bottom half by cursor y
    case topEighths = -11             // from a top corner: eighths along the edge; else maximize
    case bottomEighths = -12          // from a bottom corner: eighths along the edge; else thirds
    case leftHalfCornerQuarters = -102  // AltSpace: left half; quarter near the corners
    case rightHalfCornerQuarters = -103

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .leftTopBottomHalf: return "Left half · top/bottom half near corners"
        case .rightTopBottomHalf: return "Right half · top/bottom half near corners"
        case .thirds: return "Thirds · two thirds toward center"
        case .portraitThirdsSide: return "Thirds · top/bottom half near corners"
        case .halves: return "Left or right half"
        case .topSixths: return "Top sixths from corners · maximize"
        case .bottomSixths: return "Bottom sixths from corners · thirds"
        case .fourths: return "Fourths"
        case .portraitTopBottomHalves: return "Top or bottom half"
        case .topEighths: return "Top eighths from corners · maximize"
        case .bottomEighths: return "Bottom eighths from corners · thirds"
        case .leftHalfCornerQuarters: return "Left half · quarter near corners"
        case .rightHalfCornerQuarters: return "Right half · quarter near corners"
        }
    }

    /// True for the behaviours Rectangle has too (they import and export with Rectangle).
    var isRectangleCompound: Bool { rawValue > -100 }
}

/// What dropping on an edge does: a fixed action or a compound behaviour (or nothing).
struct SnapAreaChoice: Codable, Equatable, Hashable {
    var action: SnapAction?
    var compound: SnapCompound?

    static let none = SnapAreaChoice(action: nil, compound: nil)
    static func act(_ action: SnapAction) -> SnapAreaChoice { SnapAreaChoice(action: action, compound: nil) }
    static func compound(_ compound: SnapCompound) -> SnapAreaChoice { SnapAreaChoice(action: nil, compound: compound) }

    var isNone: Bool { action == nil && compound == nil }
    var title: String { action?.title ?? compound?.title ?? "Nothing" }
}

enum SnapAreaGeometry {
    /// Extra travel the pointer needs before the area it is in changes to a neighbouring one, so
    /// resting on the boundary between a corner and an edge does not flip the preview (and the
    /// haptic) on every mouse event.
    static let hysteresis: CGFloat = 6

    /// Which edge/corner the cursor is in. `margin` is how close to the edge counts ("snap before
    /// reaching edges"); `corner` is how far along an edge a corner reaches. `screens` are the
    /// frames of every display: the part of an edge another display continues past is not a snap
    /// edge (the pointer just crosses it). `previous` is the area shown now; it is kept while the
    /// pointer stays within `hysteresis` of it.
    static func edge(at point: CGPoint, screenFrame f: CGRect, margin: CGFloat, corner: CGFloat,
                     screens: [CGRect] = [], previous: SnapEdge? = nil) -> SnapEdge? {
        let shared = SharedEdges(point: point, frame: f, screens: screens)
        let fresh = region(at: point, frame: f, margin: margin, corner: corner, shared: shared)
        guard let previous, fresh != previous else { return fresh }
        return contains(previous, point: point, frame: f, margin: margin + hysteresis,
                        corner: corner, slack: hysteresis, shared: shared) ? previous : fresh
    }

    /// Which edges of `frame` another display continues at `point` (Quartz).
    struct SharedEdges {
        var left = false, right = false, top = false, bottom = false

        init(point: CGPoint, frame f: CGRect, screens: [CGRect]) {
            for s in screens where s != f {
                if abs(s.maxX - f.minX) <= 1, point.y >= s.minY, point.y <= s.maxY { left = true }
                if abs(s.minX - f.maxX) <= 1, point.y >= s.minY, point.y <= s.maxY { right = true }
                if abs(s.maxY - f.minY) <= 1, point.x >= s.minX, point.x <= s.maxX { top = true }
                if abs(s.minY - f.maxY) <= 1, point.x >= s.minX, point.x <= s.maxX { bottom = true }
            }
        }
    }

    private static func region(at point: CGPoint, frame f: CGRect, margin: CGFloat, corner: CGFloat,
                               shared: SharedEdges) -> SnapEdge? {
        let nearLeft = !shared.left && point.x <= f.minX + margin
        let nearRight = !shared.right && point.x >= f.maxX - margin - 1
        let nearTop = !shared.top && point.y <= f.minY + margin
        let nearBottom = !shared.bottom && point.y >= f.maxY - margin - 1
        let inLeftBand = point.x <= f.minX + corner
        let inRightBand = point.x >= f.maxX - corner - 1
        let inTopBand = point.y <= f.minY + corner
        let inBottomBand = point.y >= f.maxY - corner - 1

        if (nearLeft && inTopBand) || (nearTop && inLeftBand) { return .topLeft }
        if (nearRight && inTopBand) || (nearTop && inRightBand) { return .topRight }
        if (nearLeft && inBottomBand) || (nearBottom && inLeftBand) { return .bottomLeft }
        if (nearRight && inBottomBand) || (nearBottom && inRightBand) { return .bottomRight }
        if nearLeft { return .left }
        if nearRight { return .right }
        if nearTop { return .top }
        if nearBottom { return .bottom }
        return nil
    }

    /// `point` is still inside `edge`'s area grown by `slack` (corners grow along both edges;
    /// an edge gives up its ends to the corners only once the pointer is `slack` inside them).
    private static func contains(_ edge: SnapEdge, point: CGPoint, frame f: CGRect, margin: CGFloat,
                                 corner: CGFloat, slack: CGFloat, shared: SharedEdges) -> Bool {
        let nearLeft = !shared.left && point.x <= f.minX + margin
        let nearRight = !shared.right && point.x >= f.maxX - margin - 1
        let nearTop = !shared.top && point.y <= f.minY + margin
        let nearBottom = !shared.bottom && point.y >= f.maxY - margin - 1
        let grown = corner + slack, shrunk = max(0, corner - slack)
        func band(_ value: CGFloat, low: CGFloat, high: CGFloat, size: CGFloat) -> (low: Bool, high: Bool) {
            (value <= low + size, value >= high - size - 1)
        }
        let xGrown = band(point.x, low: f.minX, high: f.maxX, size: grown)
        let yGrown = band(point.y, low: f.minY, high: f.maxY, size: grown)
        let xShrunk = band(point.x, low: f.minX, high: f.maxX, size: shrunk)
        let yShrunk = band(point.y, low: f.minY, high: f.maxY, size: shrunk)
        switch edge {
        case .topLeft: return (nearLeft && yGrown.low) || (nearTop && xGrown.low)
        case .topRight: return (nearRight && yGrown.low) || (nearTop && xGrown.high)
        case .bottomLeft: return (nearLeft && yGrown.high) || (nearBottom && xGrown.low)
        case .bottomRight: return (nearRight && yGrown.high) || (nearBottom && xGrown.high)
        case .left: return nearLeft && !yShrunk.low && !yShrunk.high
        case .right: return nearRight && !yShrunk.low && !yShrunk.high
        case .top: return nearTop && !xShrunk.low && !xShrunk.high
        case .bottom: return nearBottom && !xShrunk.low && !xShrunk.high
        }
    }

    /// Resolve a choice to an action for the cursor position, the way Rectangle's compound
    /// snap areas do (translated to Quartz, y down). `prior` is the action currently previewed:
    /// dragging from a third toward the center widens it to two thirds, and the sixths/eighths
    /// along the top or bottom edge are reached by entering from a corner and sliding along.
    /// `margin` is the snap margin (the near-corner band of the side compounds starts at it).
    static func action(for choice: SnapAreaChoice, at point: CGPoint, screenFrame f: CGRect,
                       shortEdge: CGFloat, prior: SnapAction?, margin: CGFloat = 0) -> SnapAction? {
        if let action = choice.action { return action }
        guard let compound = choice.compound else { return nil }
        let third = (f.width / 3).rounded(.down)
        let thirdH = (f.height / 3).rounded(.down)
        let quarter = (f.width / 4).rounded(.down)
        let nearTop = point.y <= f.minY + margin + shortEdge
        let nearBottom = point.y >= f.maxY - margin - shortEdge

        func thirds() -> SnapAction {
            if point.x <= f.minX + third { return .firstThird }
            if point.x >= f.maxX - third { return .lastThird }
            switch prior {
            case .firstThird?, .firstTwoThirds?: return .firstTwoThirds
            case .lastThird?, .lastTwoThirds?: return .lastTwoThirds
            default: return .centerThird
            }
        }

        switch compound {
        case .leftTopBottomHalf, .rightTopBottomHalf:
            if nearBottom { return .bottomHalf }
            if nearTop { return .topHalf }
            return compound == .leftTopBottomHalf ? .leftHalf : .rightHalf
        case .leftHalfCornerQuarters, .rightHalfCornerQuarters:
            let left = compound == .leftHalfCornerQuarters
            if nearTop { return left ? .topLeft : .topRight }
            if nearBottom { return left ? .bottomLeft : .bottomRight }
            return left ? .leftHalf : .rightHalf
        case .thirds:
            return thirds()
        case .portraitThirdsSide:
            if nearBottom { return .bottomHalf }
            if nearTop { return .topHalf }
            if point.y <= f.minY + thirdH { return .firstThird }
            if point.y >= f.maxY - thirdH { return .lastThird }
            switch prior {
            case .firstThird?, .firstTwoThirds?: return .firstTwoThirds
            case .lastThird?, .lastTwoThirds?: return .lastTwoThirds
            default: return .centerThird
            }
        case .halves:
            return point.x < f.midX ? .leftHalf : .rightHalf
        case .portraitTopBottomHalves:
            if nearBottom { return .bottomHalf }
            if nearTop { return .topHalf }
            return point.y < f.midY ? .topHalf : .bottomHalf
        case .fourths:
            let index = Int(((point.x - f.minX) / max(1, f.width / 4)).rounded(.down))
            return [.firstFourth, .secondFourth, .thirdFourth, .lastFourth][min(max(index, 0), 3)]
        case .topSixths:
            guard let prior else { return .maximize }
            if point.x <= f.minX + third, [.topLeft, .topLeftSixth, .topCenterSixth].contains(prior) { return .topLeftSixth }
            if point.x >= f.maxX - third, [.topRight, .topRightSixth, .topCenterSixth].contains(prior) { return .topRightSixth }
            return [.topLeftSixth, .topRightSixth, .topCenterSixth].contains(prior) ? .topCenterSixth : .maximize
        case .bottomSixths:
            guard let prior else { return thirds() }
            if point.x <= f.minX + third, [.bottomLeft, .bottomLeftSixth, .bottomCenterSixth].contains(prior) {
                return .bottomLeftSixth
            }
            if point.x >= f.minX + third, point.x <= f.maxX - third,
               [.bottomRightSixth, .bottomLeftSixth, .bottomCenterSixth].contains(prior) {
                return .bottomCenterSixth
            }
            if point.x >= f.minX + third, [.bottomRight, .bottomRightSixth, .bottomCenterSixth].contains(prior) {
                return .bottomRightSixth
            }
            return thirds()
        case .topEighths, .bottomEighths:
            let top = compound == .topEighths
            let row: [SnapAction] = top
                ? [.topLeftEighth, .topCenterLeftEighth, .topCenterRightEighth, .topRightEighth]
                : [.bottomLeftEighth, .bottomCenterLeftEighth, .bottomCenterRightEighth, .bottomRightEighth]
            let corners: (SnapAction, SnapAction) = top ? (.topLeft, .topRight) : (.bottomLeft, .bottomRight)
            guard let prior else { return top ? .maximize : thirds() }
            if point.x <= f.minX + quarter, [corners.0, row[0], row[1]].contains(prior) { return row[0] }
            if point.x >= f.minX + quarter, point.x <= f.midX, [row[0], row[1], row[2]].contains(prior) { return row[1] }
            if point.x >= f.midX, point.x <= f.maxX - quarter, [row[1], row[2], row[3]].contains(prior) { return row[2] }
            if point.x >= f.maxX - quarter, [corners.1, row[3], row[2]].contains(prior) { return row[3] }
            return top ? .maximize : thirds()
        }
    }
}

// MARK: - Modifier layers (pure; shared with the Mission Control surface)

/// The zones offered while a window is dragged with a modifier held: none = the edge areas
/// (halves at the edges, quarters at the corners), ⌥ thirds, ⌃ sixths, ⌥⌃ eighths.
enum SnapZoneLayer: String, CaseIterable, Equatable {
    case edges, thirds, sixths, eighths

    /// ⌥ and ⌃ (⇧ and ⌘ are ignored: ⌘ is how some apps start a drag of their own).
    static func layer(option: Bool, control: Bool) -> SnapZoneLayer {
        switch (option, control) {
        case (true, true): return .eighths
        case (true, false): return .thirds
        case (false, true): return .sixths
        default: return .edges
        }
    }

    var actions: [SnapAction] {
        switch self {
        case .edges: return []
        case .thirds: return [.firstThird, .centerThird, .lastThird]
        case .sixths: return [.topLeftSixth, .topCenterSixth, .topRightSixth,
                              .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
        case .eighths: return SnapAction.eighthsOrder
        }
    }

    var modifierSymbol: String {
        switch self {
        case .edges: return "—"
        case .thirds: return "⌥"
        case .sixths: return "⌃"
        case .eighths: return "⌥⌃"
        }
    }
}

/// One drop target of a modifier layer, global Quartz.
struct SnapZone: Equatable {
    let rect: CGRect
    let title: String
    let action: SnapAction
}

extension SnapAction {
    /// The name of the tile where it actually lands: on a portrait screen thirds stack and sixths
    /// and eighths become two columns, so "Top Center Sixth" is drawn at the top right.
    /// English, like `title` (every combination is in the catalog); shown with `loc(_:)`.
    func displayTitle(portrait: Bool) -> String {
        guard portrait, let tile = portraitTile else { return title }
        switch group {
        case .thirds, .fourths, .sixths, .eighths:
            break
        default:
            return title
        }
        let rows = Int((1 / tile.height).rounded())
        let row = Int((tile.minY / tile.height).rounded())
        let vertical: String
        switch (rows, row) {
        case (3, 0), (4, 0): vertical = "Top"
        case (3, 1): vertical = "Middle"
        case (4, 1): vertical = "Upper Middle"
        case (4, 2): vertical = "Lower Middle"
        default: vertical = "Bottom"
        }
        if tile.width >= 0.99 {
            switch self {
            case .firstTwoThirds, .lastTwoThirds, .centerTwoThirds, .firstThreeFourths, .lastThreeFourths:
                return title.replacingOccurrences(of: "First", with: "Top").replacingOccurrences(of: "Last", with: "Bottom")
            default:
                let noun = group == .thirds ? "Third" : "Fourth"
                return "\(vertical) \(noun)"
            }
        }
        let side = tile.minX < 0.25 ? "Left" : "Right"
        return "\(vertical) \(side) \(group == .sixths ? "Sixth" : "Eighth")"
    }
}

extension SnapAreaGeometry {
    /// Every zone of a modifier layer on a screen whose usable frame is `visible`, with the Snap
    /// gaps applied (the same frames the keyboard actions produce). Empty for `.edges`.
    static func zones(for layer: SnapZoneLayer, visible: CGRect, current: CGRect,
                      gaps: SnapGaps, options: SnapGeometryOptions) -> [SnapZone] {
        let portrait = visible.height > visible.width
        return layer.actions.compactMap { action in
            guard let rect = SnapGeometry.frame(for: action, in: visible, current: current,
                                                gaps: gaps, options: options) else { return nil }
            return SnapZone(rect: rect, title: action.displayTitle(portrait: portrait), action: action)
        }
    }

    /// The zone under `point`: inside one, or the nearest when the point sits in a gap between
    /// zones (the layers cover the whole screen, so the preview never blinks off). `previous`
    /// keeps its zone while the point stays within `hysteresis` of it.
    static func zoneIndex(at point: CGPoint, in zones: [SnapZone], previous: Int?) -> Int? {
        guard !zones.isEmpty else { return nil }
        if let previous, zones.indices.contains(previous),
           zones[previous].rect.insetBy(dx: -hysteresis, dy: -hysteresis).contains(point) {
            return previous
        }
        if let inside = zones.firstIndex(where: { $0.rect.contains(point) }) { return inside }
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return dx * dx + dy * dy
        }
        return zones.indices.min { distance(zones[$0].rect) < distance(zones[$1].rect) }
    }
}
