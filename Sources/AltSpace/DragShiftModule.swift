import AppKit
import ApplicationServices

/// Drag (Swift Shift-style): hold a modifier combination and move the mouse — the window under
/// the cursor follows (move) or resizes from its nearest edge/corner (resize), no click needed.
///
/// Threading: the event tap lives on the main run loop and only records state (flags, buttons,
/// cursor). A 60 Hz timer that runs only while a combination is held turns that state into a
/// frame, and AX writes go to a serial queue with coalescing: while one write is in flight, newer
/// frames replace the pending one instead of queueing up. So at most one AX write per frame, and
/// a slow app never stalls the tap or the main thread.
final class DragShiftModule {
    static let shared = DragShiftModule()

    enum Kind { case move, resize }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    // Recorded by the tap.
    private var flags: CGEventFlags = []
    private var leftDown = false
    private var rightDown = false
    private var cursor: CGPoint = .zero

    // Gesture
    private var active: Kind?
    private var activationPoint: CGPoint = .zero
    private var timer: Timer?
    private var session: Session?
    private var sessionFailed = false

    private struct Session {
        let kind: Kind
        let window: WindowAX.Window
        let startFrame: CGRect
        let startCursor: CGPoint
        let anchor: DragShiftGeometry.Anchor
        let targets: [CGRect]
        let screens: [CGRect]
        var lastSent: CGRect
        var lastGuides: [CGRect] = []
    }

    // Writer
    private let writer = DispatchQueue(label: "app.altspace.dragshift.writer", qos: .userInteractive)
    private var writing = false
    private var pending: (WindowAX.Window, CGRect, Kind)?

    private init() {}

    private var settings: DragShiftSettingsData { DragShiftSettings.shared.data }

    // MARK: Install / remove (idempotent)

    func update() {
        let want = WindowModules.shared.dragEnabled && WindowAX.isTrusted
        if want && tap == nil { installTap() }
        if !want && tap != nil { removeTap() }
    }

    private func installTap() {
        let types: [CGEventType] = [.flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let module = Unmanaged<DragShiftModule>.fromOpaque(context).takeUnretainedValue()
            return module.handle(type, event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            NSLog("AltSpace: Drag event tap unavailable (Accessibility?)")
            return
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeTap() {
        end()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    // MARK: Tap (records only)

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .flagsChanged:
            flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
        case .leftMouseDown: leftDown = true
        case .leftMouseUp: leftDown = false
        case .rightMouseDown: rightDown = true
        case .rightMouseUp: rightDown = false
        default: break
        }
        cursor = event.location
        let before = active
        evaluate()
        // A combination that needs a mouse button swallows that button's events while it runs,
        // so the click does not also reach the app under the cursor.
        if let kind = active ?? before, swallows(type, for: kind) { return nil }
        return Unmanaged.passUnretained(event)
    }

    private func trigger(_ kind: Kind) -> DragShiftTrigger { kind == .move ? settings.move : settings.resize }

    private func swallows(_ type: CGEventType, for kind: Kind) -> Bool {
        let button = trigger(kind).mouseButton
        guard button != .none, flags == trigger(kind).cgFlags else { return false }
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: return button == .left || button == .either
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return button == .right || button == .either
        default: return false
        }
    }

    private func matches(_ kind: Kind) -> Bool {
        let t = trigger(kind)
        guard t.enabled, t.modifiers != 0, flags == t.cgFlags else { return false }
        switch t.mouseButton {
        case .none: return true
        case .left: return leftDown
        case .right: return rightDown
        case .either: return leftDown || rightDown
        }
    }

    private func evaluate() {
        let kind: Kind? = matches(.resize) ? .resize : (matches(.move) ? .move : nil)
        guard kind != active else { return }
        if active != nil { end() }
        guard let kind else { return }
        active = kind
        activationPoint = cursor
        sessionFailed = false
        timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        active = nil
        if session?.lastGuides.isEmpty == false { SnapFootprint.shared.hide() }
        session = nil
    }

    // MARK: Frame loop

    private func tick() {
        guard let kind = active else { return }
        if session == nil {
            guard !sessionFailed, hypot(cursor.x - activationPoint.x, cursor.y - activationPoint.y) >= 2 else { return }
            session = begin(kind, at: activationPoint)
            if session == nil { sessionFailed = true; return }
        }
        guard var session else { return }
        let delta = CGPoint(x: cursor.x - session.startCursor.x, y: cursor.y - session.startCursor.y)
        var frame = kind == .move
            ? session.startFrame.offsetBy(dx: delta.x, dy: delta.y)
            : DragShiftGeometry.resized(session.startFrame, anchor: session.anchor, delta: delta)
        var guides: [CGRect] = []
        if settings.snapToWindows {
            let result = DragShiftGeometry.snap(frame, edges: kind == .move ? .all : session.anchor.edges,
                                                windows: session.targets, screens: session.screens,
                                                threshold: CGFloat(settings.snapDistance), moving: kind == .move)
            frame = result.frame
            guides = result.guides
        }
        frame = DragShiftGeometry.rounded(frame)
        if settings.showSnapGuides, guides != session.lastGuides {
            if guides.isEmpty { SnapFootprint.shared.hide() } else { SnapFootprint.shared.showGuides(guides, frame: nil) }
            session.lastGuides = guides
        }
        if frame != session.lastSent {
            session.lastSent = frame
            write(session.window, frame, kind)
        }
        self.session = session
    }

    private func begin(_ kind: Kind, at point: CGPoint) -> Session? {
        guard let window = WindowAX.window(at: point), WindowAX.isManageable(window),
              !DragShiftSettings.shared.isIgnored(bundleID: window.bundleID),
              !WindowAX.isFullscreen(window),
              let frame = WindowAX.frame(of: window) else { return nil }
        if kind == .resize && !WindowAX.isResizable(window) { return nil }
        if kind == .move && !WindowAX.isMovable(window) { return nil }
        AXUIElementSetMessagingTimeout(window.element, 0.25)
        if settings.focusOnWindow { WindowAX.focus(window) }
        let anchor = settings.useQuadrants
            ? DragShiftGeometry.anchor(for: point, in: frame)
            : DragShiftGeometry.Anchor(horizontal: 1, vertical: 1)
        let screens = WindowAX.screens(stageInset: SnapSettings.shared.stageInset).map(\.visible)
        let targets = settings.snapToWindows ? Self.otherWindowFrames(excluding: window.windowID, near: frame) : []
        return Session(kind: kind, window: window, startFrame: frame, startCursor: point, anchor: anchor,
                       targets: targets, screens: screens, lastSent: frame)
    }

    /// Normal windows on screen (front to back), read once per gesture.
    private static func otherWindowFrames(excluding id: CGWindowID?, near frame: CGRect) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let me = getpid()
        return list.compactMap { info -> CGRect? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != me,
                  (info[kCGWindowNumber as String] as? CGWindowID) != id,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width > 60, rect.height > 40 else { return nil }
            return rect
        }
        .prefix(40).map { $0 }
    }

    // MARK: Coalesced writer

    private func write(_ window: WindowAX.Window, _ frame: CGRect, _ kind: Kind) {
        if writing { pending = (window, frame, kind); return }
        writing = true
        writer.async { [weak self] in
            if kind == .move {
                WindowAX.setPosition(window, frame.origin)
            } else {
                WindowAX.setSize(window, frame.size)
                WindowAX.setPosition(window, frame.origin)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.writing = false
                if let next = self.pending {
                    self.pending = nil
                    self.write(next.0, next.1, next.2)
                }
            }
        }
    }
}

// MARK: - Geometry (pure)

enum DragShiftGeometry {
    /// Which edges a resize moves: -1 = left/top, +1 = right/bottom, 0 = that axis stays.
    struct Anchor: Equatable {
        var horizontal: Int
        var vertical: Int

        var edges: Edges {
            var set: Edges = []
            if horizontal < 0 { set.insert(.left) } else if horizontal > 0 { set.insert(.right) }
            if vertical < 0 { set.insert(.top) } else if vertical > 0 { set.insert(.bottom) }
            return set
        }
    }

    struct Edges: OptionSet, Equatable {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
        static let all: Edges = [.left, .right, .top, .bottom]
    }

    static let minimumSize = CGSize(width: 120, height: 80)

    /// Quadrants: the corner nearest the cursor; the middle third of an axis leaves it alone,
    /// so grabbing near the middle of the right edge resizes only the width.
    static func anchor(for point: CGPoint, in frame: CGRect) -> Anchor {
        func axis(_ value: CGFloat, _ low: CGFloat, _ length: CGFloat) -> Int {
            guard length > 0 else { return 1 }
            let t = (value - low) / length
            if t < 1.0 / 3.0 { return -1 }
            if t > 2.0 / 3.0 { return 1 }
            return 0
        }
        var anchor = Anchor(horizontal: axis(point.x, frame.minX, frame.width),
                            vertical: axis(point.y, frame.minY, frame.height))
        if anchor.horizontal == 0 && anchor.vertical == 0 { anchor = Anchor(horizontal: 1, vertical: 1) }
        return anchor
    }

    static func resized(_ start: CGRect, anchor: Anchor, delta: CGPoint) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if anchor.horizontal < 0 { minX = min(start.minX + delta.x, maxX - minimumSize.width) }
        if anchor.horizontal > 0 { maxX = max(start.maxX + delta.x, minX + minimumSize.width) }
        if anchor.vertical < 0 { minY = min(start.minY + delta.y, maxY - minimumSize.height) }
        if anchor.vertical > 0 { maxY = max(start.maxY + delta.y, minY + minimumSize.height) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    struct SnapResult: Equatable {
        var frame: CGRect
        var guides: [CGRect]
    }

    /// Edge resistance: each moving edge jumps to the nearest window/screen edge within
    /// `threshold`. Windows only count when they overlap the frame on the other axis.
    /// `moving` keeps the size (move); otherwise only the given edges move (resize).
    static func snap(_ frame: CGRect, edges: Edges, windows: [CGRect], screens: [CGRect],
                     threshold: CGFloat, moving: Bool) -> SnapResult {
        guard threshold > 0 else { return SnapResult(frame: frame, guides: []) }

        func bestDelta(_ positions: [(CGFloat, Edges)], _ candidates: [(CGFloat, CGRect)]) -> (CGFloat, CGFloat, CGRect, Edges)? {
            var best: (CGFloat, CGFloat, CGRect, Edges)?
            for (position, edge) in positions {
                for (target, source) in candidates {
                    let d = target - position
                    if abs(d) <= threshold, best == nil || abs(d) < abs(best!.0) { best = (d, target, source, edge) }
                }
            }
            return best
        }

        let near = threshold
        let verticalOverlap = windows.filter { $0.maxY > frame.minY - near && $0.minY < frame.maxY + near }
        let horizontalOverlap = windows.filter { $0.maxX > frame.minX - near && $0.minX < frame.maxX + near }
        var xCandidates: [(CGFloat, CGRect)] = verticalOverlap.flatMap { [($0.minX, $0), ($0.maxX, $0)] }
        var yCandidates: [(CGFloat, CGRect)] = horizontalOverlap.flatMap { [($0.minY, $0), ($0.maxY, $0)] }
        for screen in screens where screen.intersects(frame.insetBy(dx: -near, dy: -near)) {
            xCandidates += [(screen.minX, screen), (screen.maxX, screen)]
            yCandidates += [(screen.minY, screen), (screen.maxY, screen)]
        }

        var xPositions: [(CGFloat, Edges)] = []
        if edges.contains(.left) { xPositions.append((frame.minX, .left)) }
        if edges.contains(.right) { xPositions.append((frame.maxX, .right)) }
        var yPositions: [(CGFloat, Edges)] = []
        if edges.contains(.top) { yPositions.append((frame.minY, .top)) }
        if edges.contains(.bottom) { yPositions.append((frame.maxY, .bottom)) }

        var result = frame
        var guides: [CGRect] = []
        if let (d, x, source, edge) = bestDelta(xPositions, xCandidates) {
            if moving { result.origin.x += d }
            else if edge == .left { result.origin.x += d; result.size.width -= d }
            else { result.size.width += d }
            let top = min(result.minY, source.minY), bottom = max(result.maxY, source.maxY)
            guides.append(CGRect(x: x, y: top, width: 0, height: bottom - top))
        }
        if let (d, y, source, edge) = bestDelta(yPositions, yCandidates) {
            if moving { result.origin.y += d }
            else if edge == .top { result.origin.y += d; result.size.height -= d }
            else { result.size.height += d }
            let left = min(result.minX, source.minX), right = max(result.maxX, source.maxX)
            guides.append(CGRect(x: left, y: y, width: right - left, height: 0))
        }
        return SnapResult(frame: result, guides: guides)
    }

    static func rounded(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
    }
}
