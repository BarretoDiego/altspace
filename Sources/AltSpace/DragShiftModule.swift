// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices

/// Drag (Swift Shift-style): hold a modifier combination and move the mouse — the window under
/// the cursor follows (move) or resizes from its nearest edge/corner (resize), no click needed.
///
/// Threading: the event tap runs on the shared `EventTapThread` (with the other AltSpace taps),
/// so a busy main thread never makes macOS disable it. The tap only records state under a lock
/// (modifiers, the mouse buttons it owns, a key press that cancels) and tells the main thread
/// when the wanted gesture changes. A 60 Hz timer on main, running only during a gesture, reads
/// the cursor, checks the real keyboard/mouse state (so a missed key-up after sleep, a tap
/// timeout or Secure Input can never leave a window following the mouse) and turns it into a
/// frame. AX writes go to a serial queue with coalescing: at most one write in flight.
///
/// The tap is listen-only unless a trigger needs a mouse button; only then does it swallow
/// clicks, and only the clicks it started itself (a drag that began before the modifiers were
/// pressed is never cut in half).
final class DragShiftModule {
    static let shared = DragShiftModule()

    enum Kind { case move, resize }

    // MARK: State shared with the tap thread (guarded by `lock`)

    private struct TapState {
        var move = DragShiftTrigger(modifiers: 0)
        var resize = DragShiftTrigger(modifiers: 0)
        var flags: CGEventFlags = []
        /// Buttons whose down event the tap swallowed for a gesture (their drags/ups follow).
        var ownedLeft = false
        var ownedRight = false
        /// A key was typed with the combination held: no gesture until the modifiers change.
        var keyBlocked = false
        /// One of AltSpace's surfaces or the native Mission Control / App Exposé is up (refreshed
        /// on main when a button trigger's modifiers go down): clicks then belong to that surface.
        var surfaceBlocked = false
        var wanted: Kind?
    }

    private let lock = NSLock()
    private var state = TapState()

    private static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    // Tap (its source runs on the shared `EventTapThread`)
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var installedSwallowing = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // Gesture (main thread)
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
    private var pending: (WindowAX.Window, CGRect, Kind, DragShiftGeometry.Anchor)?

    private init() {}

    private var settings: DragShiftSettingsData { DragShiftSettings.shared.data }

    // MARK: Install / remove (idempotent, main thread)

    func update() {
        // `dragActive`: on, and Swift Shift is not running (it would answer the same drags).
        let want = WindowModules.shared.dragActive && WindowAX.isTrusted
        let data = settings
        lock.lock()
        state.move = data.move
        state.resize = data.resize
        lock.unlock()
        let swallowing = [data.move, data.resize].contains { $0.enabled && $0.mouseButton != .none }
        if tap != nil && (!want || swallowing != installedSwallowing) { removeTap() }
        if want && tap == nil { installTap(swallowing: swallowing) }
    }

    /// Ends a running gesture and ignores the held combination until the modifiers change.
    /// Snap calls this before it moves a window, so Drag cannot pull the window back.
    func cancelGesture() {
        lock.lock()
        state.keyBlocked = true
        state.wanted = nil
        lock.unlock()
        end()
    }

    private func installTap(swallowing: Bool) {
        var types: [CGEventType] = [.flagsChanged, .keyDown]
        let buttons = [settings.move, settings.resize].filter { $0.enabled }.map(\.mouseButton)
        if buttons.contains(where: { $0 == .left || $0 == .either }) {
            types += [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        }
        if buttons.contains(where: { $0 == .right || $0 == .either }) {
            types += [.rightMouseDown, .rightMouseUp, .rightMouseDragged]
        }
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let module = Unmanaged<DragShiftModule>.fromOpaque(context).takeUnretainedValue()
            return module.handle(type, event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: swallowing ? .defaultTap : .listenOnly,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            NSLog("AltSpace: Drag event tap unavailable (Accessibility?)")
            return
        }
        self.tap = tap
        installedSwallowing = swallowing
        resyncFromHardware()

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        tapSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        if let source { EventTapThread.shared.add(source) }

        // Sleep, a session switch or a display change can swallow key-ups: start clean.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reset()
            }))
        }
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                     object: nil, queue: .main) { [weak self] _ in self?.reset() }))
    }

    private func removeTap() {
        end()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        // Invalidating the source takes it off the tap thread's run loop.
        if let tapSource { CFRunLoopSourceInvalidate(tapSource) }
        tap = nil
        tapSource = nil
    }

    /// Ends any gesture, forgets owned buttons, re-reads the real modifier state and makes sure
    /// the tap is enabled.
    private func reset() {
        end()
        resyncFromHardware()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private func resyncFromHardware() {
        lock.lock()
        state.flags = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifierMask)
        state.ownedLeft = false
        state.ownedRight = false
        state.keyBlocked = false
        state.wanted = nil
        lock.unlock()
    }

    // MARK: Tap (tap thread; records only)

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // `reset` (main) re-enables the tap; `tap` itself is only touched on main.
            DispatchQueue.main.async { [weak self] in self?.reset() }
            return Unmanaged.passUnretained(event)
        }
        // AltSpace's own synthetic title-bar drags (moving a window to another Space).
        if WindowMover.isSynthetic(event) { return Unmanaged.passUnretained(event) }

        lock.lock()
        state.flags = event.flags.intersection(Self.modifierMask)
        var swallow = false
        switch type {
        case .flagsChanged:
            state.keyBlocked = false
            if Self.isButtonCombination(state) {
                DispatchQueue.main.async { [weak self] in self?.refreshSurfaceBlock() }
            }
        case .keyDown:
            state.keyBlocked = true
        case .leftMouseDown, .rightMouseDown:
            let left = type == .leftMouseDown
            if !state.keyBlocked, !state.surfaceBlocked, Self.buttonTrigger(in: state, left: left) != nil {
                if left { state.ownedLeft = true } else { state.ownedRight = true }
                swallow = true
            }
        case .leftMouseDragged:
            swallow = state.ownedLeft
        case .rightMouseDragged:
            swallow = state.ownedRight
        case .leftMouseUp:
            swallow = state.ownedLeft
            state.ownedLeft = false
        case .rightMouseUp:
            swallow = state.ownedRight
            state.ownedRight = false
        default:
            break
        }
        let wanted = Self.wantedKind(in: state)
        let changed = wanted != state.wanted
        state.wanted = wanted
        lock.unlock()

        if changed {
            DispatchQueue.main.async { [weak self] in self?.setActive(wanted) }
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// The held modifiers are those of a trigger that takes a mouse button.
    private static func isButtonCombination(_ state: TapState) -> Bool {
        [state.move, state.resize].contains {
            $0.enabled && $0.modifiers != 0 && $0.mouseButton != .none && state.flags == $0.cgFlags
        }
    }

    /// Main thread: whether a click now would land on a surface that owns the mouse.
    private func refreshSurfaceBlock() {
        let blocked = Self.surfaceIsUp
        lock.lock()
        state.surfaceBlocked = blocked
        lock.unlock()
    }

    /// One of AltSpace's surfaces, or the native Mission Control / App Exposé, is on screen.
    private static var surfaceIsUp: Bool { AltSpaceSurfaces.anyVisible || WindowAX.nativeOverviewIsUp }

    /// A trigger that needs this button and whose modifiers are held right now.
    private static func buttonTrigger(in state: TapState, left: Bool) -> Kind? {
        for (kind, trigger) in [(Kind.resize, state.resize), (.move, state.move)] {
            guard trigger.enabled, trigger.modifiers != 0, state.flags == trigger.cgFlags else { continue }
            switch trigger.mouseButton {
            case .left where left, .right where !left, .either: return kind
            default: continue
            }
        }
        return nil
    }

    /// The gesture the recorded state asks for. A button trigger counts only for a press the tap
    /// itself took with the modifiers already held.
    static func wantedKind(flags: CGEventFlags, ownedLeft: Bool, ownedRight: Bool, keyBlocked: Bool,
                           move: DragShiftTrigger, resize: DragShiftTrigger) -> Kind? {
        guard !keyBlocked else { return nil }
        func matches(_ trigger: DragShiftTrigger) -> Bool {
            guard trigger.enabled, trigger.modifiers != 0, flags == trigger.cgFlags else { return false }
            switch trigger.mouseButton {
            case .none: return true
            case .left: return ownedLeft
            case .right: return ownedRight
            case .either: return ownedLeft || ownedRight
            }
        }
        if matches(resize) { return .resize }
        if matches(move) { return .move }
        return nil
    }

    private static func wantedKind(in state: TapState) -> Kind? {
        wantedKind(flags: state.flags, ownedLeft: state.ownedLeft, ownedRight: state.ownedRight,
                   keyBlocked: state.keyBlocked, move: state.move, resize: state.resize)
    }

    // MARK: Gesture (main thread)

    private func trigger(_ kind: Kind) -> DragShiftTrigger { kind == .move ? settings.move : settings.resize }

    /// Follows the tap's latest wish (a later event may already have superseded `_`).
    private func setActive(_: Kind?) {
        lock.lock()
        let target = state.wanted
        lock.unlock()
        guard target != active else { return }
        if active != nil { end() }
        guard let target else { return }
        active = target
        activationPoint = WindowAX.mouseLocation
        sessionFailed = false
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        active = nil
        if session?.lastGuides.isEmpty == false { SnapFootprint.shared.hide() }
        session = nil
    }

    /// The real keyboard and mouse still hold the combination (the tap can miss a key-up).
    private func stillHeld(_ kind: Kind) -> Bool {
        let t = trigger(kind)
        let flags = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifierMask)
        guard t.enabled, flags == t.cgFlags else { return false }
        let left = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let right = CGEventSource.buttonState(.combinedSessionState, button: .right)
        switch t.mouseButton {
        case .none: return true
        case .left: return left
        case .right: return right
        case .either: return left || right
        }
    }

    // MARK: Frame loop

    private func tick() {
        guard let kind = active else { return }
        guard stillHeld(kind) else {
            end()
            resyncFromHardware()
            return
        }
        let cursor = WindowAX.mouseLocation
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
            write(session.window, frame, kind, session.anchor)
        }
        self.session = session
    }

    private func begin(_ kind: Kind, at point: CGPoint) -> Session? {
        // Never under an overview (ours or the native one), never a native full-screen window.
        guard !Self.surfaceIsUp, let window = WindowAX.window(at: point), WindowAX.isManageable(window),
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
        let screens = SnapSettings.shared.screens().map(\.visible)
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

    private func write(_ window: WindowAX.Window, _ frame: CGRect, _ kind: Kind, _ anchor: DragShiftGeometry.Anchor) {
        if writing { pending = (window, frame, kind, anchor); return }
        writing = true
        writer.async { [weak self] in
            if kind == .move {
                WindowAX.setPosition(window, frame.origin)
            } else {
                WindowAX.setSize(window, frame.size)
                // An app with a minimum (or stepped) size may refuse the size: keep the edge
                // opposite the one being dragged where it was instead of letting the window drift.
                var origin = frame.origin
                if anchor.horizontal < 0 || anchor.vertical < 0, let actual = WindowAX.frame(of: window)?.size {
                    origin = DragShiftGeometry.origin(for: frame, actualSize: actual, anchor: anchor)
                }
                WindowAX.setPosition(window, origin)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.writing = false
                if let next = self.pending {
                    self.pending = nil
                    self.write(next.0, next.1, next.2, next.3)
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

    /// Where a resized window goes when the app gave it `actualSize` instead of the asked size:
    /// the edges not being dragged stay put.
    static func origin(for wanted: CGRect, actualSize: CGSize, anchor: Anchor) -> CGPoint {
        CGPoint(x: anchor.horizontal < 0 ? wanted.maxX - actualSize.width : wanted.minX,
                y: anchor.vertical < 0 ? wanted.maxY - actualSize.height : wanted.minY)
    }

    static func rounded(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
    }
}
