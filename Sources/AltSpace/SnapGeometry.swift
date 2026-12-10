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
    case maximize, almostMaximize, maximizeHeight, larger, smaller, center, restore
    case nextDisplay, previousDisplay
    case moveLeft, moveRight, moveUp, moveDown

    var id: String { rawValue }

    enum Group: String, CaseIterable {
        case halves = "Halves"
        case corners = "Corners"
        case thirds = "Thirds"
        case fourths = "Fourths"
        case sixths = "Sixths"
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
        case .maximize, .almostMaximize, .maximizeHeight, .larger, .smaller, .center, .restore: return .size
        case .moveLeft, .moveRight, .moveUp, .moveDown: return .move
        case .nextDisplay, .previousDisplay: return .display
        }
    }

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
        default: return nil
        }
    }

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
    /// Pixels Larger/Smaller add or remove on each side.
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

    /// The pixel rectangle for a unit rectangle of the visible frame. Origin is top-left, the way
    /// the drawing editor thinks, while AppKit hands us a bottom-left visible frame.
    static func frame(unit: CGRect, in visible: CGRect) -> CGRect {
        let x = visible.minX + unit.minX * visible.width
        let width = unit.width * visible.width
        let height = unit.height * visible.height
        let y = visible.minY + (1 - unit.minY - unit.height) * visible.height
        return CGRect(x: x, y: y, width: width, height: height).integral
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
            let inner = box.insetBy(dx: gap, dy: gap)
            let delta = (action == .larger ? 1 : -1) * max(1, options.sizeStep)
            let minW = inner.width * options.minimumFraction
            let minH = inner.height * options.minimumFraction
            var width = current.width + 2 * delta
            var height = current.height + 2 * delta
            if action == .larger {
                width = min(width, inner.width)
                height = min(height, inner.height)
            } else {
                width = max(min(width, current.width), min(minW, current.width))
                height = max(min(height, current.height), min(minH, current.height))
            }
            let resized = CGRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height)
            return rounded(keepInside(resized, inner))

        case .center:
            let inner = box.insetBy(dx: gap, dy: gap)
            let size = CGSize(width: min(current.width, inner.width), height: min(current.height, inner.height))
            return rounded(CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2,
                                  width: size.width, height: size.height))

        case .moveLeft, .moveRight, .moveUp, .moveDown:
            let inner = box.insetBy(dx: gap, dy: gap)
            let width = min(current.width, inner.width)
            let height = min(current.height, inner.height)
            var x = clamp(current.minX, inner.minX, inner.maxX - width)
            var y = clamp(current.minY, inner.minY, inner.maxY - height)
            switch action {
            case .moveLeft: x = inner.minX
            case .moveRight: x = inner.maxX - width
            case .moveUp: y = inner.minY
            default: y = inner.maxY - height
            }
            return rounded(CGRect(x: x, y: y, width: width, height: height))

        default:
            guard var unit = portrait ? action.portraitTile : action.landscapeTile else { return nil }
            unit = cycled(unit, action: action, cycle: options.cycle, portrait: portrait)
            return tile(unit, in: box, gap: gap)
        }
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

    /// Next/previous display: keep the window's position and size relative to the usable frame.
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

/// Edge behaviours that pick an action from where along the edge the cursor is.
/// Raw values match Rectangle's compound snap areas.
enum SnapCompound: Int, CaseIterable, Codable, Identifiable {
    case sideHalfWithCornerQuarters = -2   // left: half; near the corners: quarter
    case rightHalfWithCornerQuarters = -3
    case thirds = -4                        // first/center/last third; toward center: two thirds
    case portraitThirdsSide = -5            // portrait sides: halves near corners, thirds elsewhere
    case halves = -6                        // left or right half by cursor x
    case topSixths = -7                     // sixths near corners, maximize in the middle
    case bottomSixths = -8                  // sixths near corners, thirds elsewhere
    case fourths = -9                       // fourth under the cursor
    case portraitTopBottomHalves = -10      // top or bottom half by cursor y

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .sideHalfWithCornerQuarters: return "Left half · quarter near corners"
        case .rightHalfWithCornerQuarters: return "Right half · quarter near corners"
        case .thirds: return "Thirds · two thirds toward center"
        case .portraitThirdsSide: return "Thirds · halves near corners"
        case .halves: return "Left or right half"
        case .topSixths: return "Sixths near corners · maximize"
        case .bottomSixths: return "Sixths near corners · thirds"
        case .fourths: return "Fourths"
        case .portraitTopBottomHalves: return "Top or bottom half"
        }
    }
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
    /// Which edge/corner the cursor is in. `margin` is how close to the edge counts
    /// ("snap before reaching edges"); `corner` is how far along an edge a corner reaches.
    static func edge(at point: CGPoint, screenFrame f: CGRect, margin: CGFloat, corner: CGFloat) -> SnapEdge? {
        let nearLeft = point.x <= f.minX + margin
        let nearRight = point.x >= f.maxX - margin - 1
        let nearTop = point.y <= f.minY + margin
        let nearBottom = point.y >= f.maxY - margin - 1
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

    /// Resolve a choice to an action for the cursor position. `prior` is the action currently
    /// previewed (dragging from a third toward the center widens it to two thirds).
    static func action(for choice: SnapAreaChoice, at point: CGPoint, screenFrame f: CGRect,
                       shortEdge: CGFloat, prior: SnapAction?) -> SnapAction? {
        if let action = choice.action { return action }
        guard let compound = choice.compound else { return nil }
        let third = f.width / 3
        let thirdH = f.height / 3
        switch compound {
        case .sideHalfWithCornerQuarters, .rightHalfWithCornerQuarters:
            let left = compound == .sideHalfWithCornerQuarters
            if point.y <= f.minY + shortEdge { return left ? .topLeft : .topRight }
            if point.y >= f.maxY - shortEdge { return left ? .bottomLeft : .bottomRight }
            return left ? .leftHalf : .rightHalf
        case .thirds:
            if point.x < f.minX + third { return .firstThird }
            if point.x > f.maxX - third { return .lastThird }
            switch prior {
            case .firstThird?, .firstTwoThirds?: return .firstTwoThirds
            case .lastThird?, .lastTwoThirds?: return .lastTwoThirds
            default: return .centerThird
            }
        case .portraitThirdsSide:
            if point.y <= f.minY + shortEdge { return .topHalf }
            if point.y >= f.maxY - shortEdge { return .bottomHalf }
            if point.y < f.minY + thirdH { return .firstThird }
            if point.y > f.maxY - thirdH { return .lastThird }
            switch prior {
            case .firstThird?, .firstTwoThirds?: return .firstTwoThirds
            case .lastThird?, .lastTwoThirds?: return .lastTwoThirds
            default: return .centerThird
            }
        case .halves:
            return point.x < f.midX ? .leftHalf : .rightHalf
        case .portraitTopBottomHalves:
            return point.y < f.midY ? .topHalf : .bottomHalf
        case .fourths:
            let index = Int(((point.x - f.minX) / max(1, f.width / 4)).rounded(.down))
            return [.firstFourth, .secondFourth, .thirdFourth, .lastFourth][min(max(index, 0), 3)]
        case .topSixths:
            if point.x <= f.minX + shortEdge { return .topLeftSixth }
            if point.x >= f.maxX - shortEdge { return .topRightSixth }
            return .maximize
        case .bottomSixths:
            if point.x <= f.minX + shortEdge { return .bottomLeftSixth }
            if point.x >= f.maxX - shortEdge { return .bottomRightSixth }
            return action(for: .compound(.thirds), at: point, screenFrame: f, shortEdge: shortEdge, prior: prior)
        }
    }
}
