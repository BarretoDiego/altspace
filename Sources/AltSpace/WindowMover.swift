// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics
import ApplicationServices

/// Moves a window to another Space on macOS 27.3 (26C5056a) with SIP on, no root, no helper.
///
/// What the spike in `_research/move-spike/` proved on this machine (raw logs in
/// `_research/move-spike/logs/`), all verified by re-reading the Space membership map:
///
/// | call | result |
/// |---|---|
/// | `SLSMoveWindowsToManagedSpace` / `CGSMoveWindowsToManagedSpace` | `0xB0000000` (-1342177280), no move |
/// | `SLSSetWindowListWorkspace` / `CGSSetWindowListWorkspace` | `1006` (`kCGErrorNotImplemented`) |
/// | `CGSSpaceCreate` | returns `0`, no Space appears |
/// | `SLPSPostEventRecordTo` "drag to Space" payload | `1000`, no move |
/// | `CGSAddWindowsToSpaces` & co. | return `void`, do nothing |
/// | `SLSProcessAssignToSpace` | `0`, every window of the process moves (same display and across displays) |
///
/// So there are three strategies, chosen per window (`plan(…)`):
///
/// 1. **`processAssign`** — `SLSProcessAssignToSpace` when the app has exactly one normal window
///    (or the caller asked to move the whole app): instant, no animation, no Space switch.
/// 2. **`displayHop`** — the destination is on another display: the window is moved there with
///    Accessibility (`kAXPosition`), which lands it on that display's current Space. If the
///    destination is not current there, that display is switched to it for the duration of the
///    move and switched back. Per-window, no drag.
/// 3. **`titlebarDrag`** — same display, app with several windows: a real titlebar drag while
///    pressing ⌃←/⌃→ (the system "move a Space" shortcuts), which carries the window along.
///    The presses chain into one slide; the person's mouse and keys are held off and the pointer
///    hidden meanwhile (`InputShield`). A grab the window did not follow is retried once, and a
///    window that is not on top is refused rather than grabbed blind. A carry always ends on the
///    destination with the window focused: the Dock follows the presses, and no instant switch
///    puts it back in step afterwards.
///
/// Every move is verified by re-reading the membership map; `.timeout` is reported when the
/// window was not seen on the destination in time. The cursor is always put back; the front app
/// and the active Spaces too, for the strategies that do not carry.
enum WindowMover {
    // MARK: Synthetic input marker

    /// `eventSourceUserData` of every mouse/key event the titlebar strategy posts ("ALTSPACE").
    static let syntheticEventTag: Int64 = 0x414C_5453_5041_4345

    private static let synthesizingLock = NSLock()
    private static var synthesizingDepth = 0

    /// True while the titlebar strategy is driving the mouse. Any thread.
    static var isSynthesizingInput: Bool {
        synthesizingLock.lock()
        defer { synthesizingLock.unlock() }
        return synthesizingDepth > 0
    }

    /// An event this process posted to carry a window (tagged), or any event while it does so.
    static func isSynthetic(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == syntheticEventTag || isSynthesizingInput
    }

    private static func beginSynthesizing() {
        synthesizingLock.lock()
        synthesizingDepth += 1
        synthesizingLock.unlock()
    }

    private static func endSynthesizing() {
        synthesizingLock.lock()
        synthesizingDepth = max(0, synthesizingDepth - 1)
        synthesizingLock.unlock()
    }

    private static var drivingDepth = 0

    /// True while a move flips the real Spaces of a display (titlebar drag, a hop that switches
    /// the destination) and puts them back. Observers of Space changes should ignore what they
    /// see meanwhile: it is the mover's choreography, not the person changing desktops. Any thread.
    static var isDrivingSpaces: Bool {
        synthesizingLock.lock()
        defer { synthesizingLock.unlock() }
        return drivingDepth > 0
    }

    private static func setDriving(_ on: Bool) {
        synthesizingLock.lock()
        drivingDepth = on ? drivingDepth + 1 : max(0, drivingDepth - 1)
        synthesizingLock.unlock()
    }

    enum MoveError: Error, Equatable, LocalizedError {
        /// Source or destination is a fullscreen Space.
        case fullscreen
        /// The screen is locked: synthetic input cannot reach the session.
        case sessionLocked
        /// The per-window strategies need Accessibility.
        case noAccessibility
        /// The window is gone (closed, minimised, or not on any Space).
        case noSuchWindow
        /// The destination Space is not in the current topology.
        case noSuchSpace
        /// Already there. Callers can treat it as success (`isBenign`).
        case sameSpace
        /// The WindowServer, the app, or a disabled system shortcut refused the move.
        case apiRefused(Int32)
        /// The move was attempted but the window was not seen on the destination in time.
        case timeout

        var isBenign: Bool { self == .sameSpace }

        var errorDescription: String? {
            switch self {
            case .fullscreen:
                return String(localized: "Windows in a full-screen Space can’t be moved, and nothing can be moved into one.")
            case .sessionLocked:
                return String(localized: "The screen is locked. Unlock it and try again.")
            case .noAccessibility:
                return String(localized: "AltSpace needs Accessibility to move this window. Grant it in System Settings › Privacy & Security › Accessibility.")
            case .noSuchWindow:
                return String(localized: "That window is no longer open.")
            case .noSuchSpace:
                return String(localized: "That desktop no longer exists.")
            case .sameSpace:
                return String(localized: "The window is already on that desktop.")
            case .apiRefused(let code):
                if code == Self.shortcutsDisabledCode {
                    return String(localized: "Moving one window of an app with several windows needs the “Move left/right a space” shortcuts (⌃← ⌃→) enabled in System Settings › Keyboard › Keyboard Shortcuts › Mission Control.")
                }
                if code == Self.notSilentCode {
                    return String(localized: "Moving this window would take over the pointer or switch desktops, so it was left for a manual move.")
                }
                if code == Self.notOnTopCode {
                    return String(localized: "The window couldn’t be picked up to be moved. Try again with the window visible.")
                }
                return String(localized: "macOS refused to move the window (code \(Int(code))).")
            case .timeout:
                return String(localized: "The window did not arrive on that desktop. It may have stayed where it was.")
            }
        }

        static let shortcutsDisabledCode: Int32 = -2
        static let notOnTopCode: Int32 = -3
        /// `Options.silentOnly` refused a strategy that would drive the cursor or flip Spaces.
        static let notSilentCode: Int32 = -5
    }

    enum Strategy: String { case processAssign, displayHop, titlebarDrag }

    /// Posted on the main thread when a move that drove the Spaces has put everything back.
    static let drivingEnded = Notification.Name("app.altspace.windowmover.drivingEnded")

    struct Options {
        /// Put the user's active Space(s) back afterwards. False = follow the window. A carry
        /// (`titlebarDrag`) always follows; see the type's notes.
        var restoreSpace = true
        /// Re-front the app that was in front before the move.
        var restoreFocus = true
        /// Move every window of the app (always uses `processAssign`).
        var wholeApp = false
        /// Focus the moved window afterwards (used by `bringHere` and `follow`).
        var focusAfter = false
        /// Only strategies that neither drive the cursor nor switch a Space (automatic restores).
        var silentOnly = false

        static let `default` = Options()
        static let follow = Options(restoreSpace: false, restoreFocus: false, wholeApp: false, focusAfter: true)
        static let silent = Options(silentOnly: true)
    }

    /// What a move would do, without doing it.
    struct PlannedMove: CustomStringConvertible {
        let strategy: Strategy
        /// The destination display must be switched to the destination Space during the move.
        let switchesDestination: Bool

        /// No cursor, no keyboard, no visible Space flip.
        var isSilent: Bool {
            strategy == .processAssign || (strategy == .displayHop && !switchesDestination)
        }
        var description: String {
            strategy.rawValue + (strategy == .displayHop && switchesDestination ? " + titlebarDrag on the destination display" : "")
        }

        /// `plan(…) == .titlebarDrag` reads naturally at call sites.
        static func == (lhs: PlannedMove, rhs: Strategy) -> Bool { lhs.strategy == rhs }
    }

    /// Serialises moves: the WindowServer calls are connection-global and two strategies drive
    /// the real cursor/keyboard, so two moves must never interleave.
    private static let queue = DispatchQueue(label: "app.altspace.windowmover", qos: .userInitiated)
    private static let queueKey = DispatchSpecificKey<Bool>()
    private static let queueTagged: Bool = {
        queue.setSpecific(key: queueKey, value: true)
        return true
    }()

    // MARK: - Public API (asynchronous)

    /// Moves a window off the main thread; `completion` runs on the main thread.
    static func move(_ window: WindowInfo, to space: SpaceRef, options: Options = .default,
                     completion: @escaping (Result<Void, MoveError>) -> Void) {
        move(window.id, to: space.id, displayUUID: space.displayUUID, options: options, completion: completion)
    }

    static func move(_ windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String,
                     options: Options = .default, completion: @escaping (Result<Void, MoveError>) -> Void) {
        _ = queueTagged
        queue.async {
            let result = perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: options)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Moves the window to the current Space of the display under the mouse, then focuses it.
    static func bringHere(_ window: WindowInfo, completion: ((Result<Void, MoveError>) -> Void)? = nil) {
        _ = queueTagged
        let mouse = CGEvent(source: nil)?.location ?? .zero
        queue.async {
            let result: Result<Void, MoveError>
            if let display = displayUUID(at: mouse),
               let current = topology().first(where: { $0.uuid == display })?.current {
                var options = Options.follow
                options.restoreSpace = true   // the target is already the visible Space
                let moved = perform(windowID: window.id, spaceID: current, displayUUID: display, options: options)
                if case .failure(.sameSpace) = moved {
                    focus(windowID: window.id, pid: window.pid)
                    result = .success(())
                } else {
                    result = moved
                }
            } else {
                result = .failure(.noSuchSpace)
            }
            log("bringHere \(window.id) → \(result)")
            DispatchQueue.main.async { completion?(result) }
        }
    }

    /// Moves the front window (resolved on the calling thread, usually main). `follow` switches
    /// to the destination and keeps the window focused; otherwise everything is put back.
    static func moveFrontWindow(to space: SpaceRef, follow: Bool,
                                completion: ((Result<Void, MoveError>) -> Void)? = nil) {
        guard let window = CGS.shared.frontWindow() else {
            completion?(.failure(.noSuchWindow))
            return
        }
        move(window, to: space, options: follow ? .follow : .default) { result in
            if follow, case .success = result {
                _ = CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID)
            }
            completion?(result)
        }
    }

    // MARK: - Public API (blocking — kept for existing callers)

    /// **Blocking**: up to ~1.5 s on `processAssign`/`displayHop`, ~1.5 s + 1.1 s per Space on
    /// `titlebarDrag`. Prefer the completion-based overload from the main thread.
    static func move(_ windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Result<Void, MoveError> {
        _ = queueTagged
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: .default)
        }
        return queue.sync { perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: .default) }
    }

    /// **Blocking** convenience for the menu/panel layer: the Space carries its own display.
    static func move(_ window: WindowInfo, to space: SpaceRef) -> Result<Void, MoveError> {
        move(window.id, to: space.id, displayUUID: space.displayUUID)
    }

    /// **Blocking**, with options (e.g. `.silent` for automatic restores).
    static func move(_ windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String,
                     options: Options) -> Result<Void, MoveError> {
        _ = queueTagged
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: options)
        }
        return queue.sync { perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: options) }
    }

    /// What a move would do right now (for UI hints, e.g. "this will animate", and dry runs).
    static func plan(_ window: WindowInfo, to space: SpaceRef, options: Options = .default) -> Result<PlannedMove, MoveError> {
        plan(windowID: window.id, to: space.id, displayUUID: space.displayUUID, options: options)
    }

    static func plan(windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String,
                     options: Options = .default) -> Result<PlannedMove, MoveError> {
        plan(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: options, topo: topology())
            .map { PlannedMove(strategy: $0.strategy, switchesDestination: $0.destination.current != spaceID) }
    }

    /// Spaces a window currently lives on, as the WindowServer sees them. `CGSCopySpacesForWindows`
    /// answers nothing on this macOS, so this asks every Space for its window list and inverts it.
    static func spaces(of windowID: CGWindowID) -> [CGSSpaceID] {
        spaces(of: windowID, in: topology())
    }

    /// True when the window can be moved without disturbing the app's other windows and without
    /// animation (the app owns just this one normal window).
    static func canMoveWithoutCollateral(_ windowID: CGWindowID) -> Bool {
        let table = windowTable()
        guard let owner = table[windowID] else { return false }
        return normalWindows(ofPID: owner.pid, in: topology(), table: table).count == 1
    }

    // MARK: - Planning

    private struct Plan {
        var strategy: Strategy
        var record: WindowRecord
        var source: DisplaySnap
        var sourceSpace: CGSSpaceID
        var destination: DisplaySnap
    }

    private static func plan(windowID: CGWindowID, spaceID: CGSSpaceID, displayUUID: String,
                             options: Options, topo: [DisplaySnap]) -> Result<Plan, MoveError> {
        guard let destination = topo.first(where: { $0.uuid == displayUUID }),
              let destSpace = destination.spaces.first(where: { $0.id == spaceID })
        else { return .failure(.noSuchSpace) }
        guard destSpace.type != 4 else { return .failure(.fullscreen) }

        let current = spaces(of: windowID, in: topo)
        guard !current.isEmpty else { return .failure(.noSuchWindow) }
        if current.contains(spaceID) { return .failure(.sameSpace) }
        guard current.count == 1, let sourceSpace = current.first,
              let source = topo.first(where: { $0.spaces.contains { $0.id == sourceSpace } })
        else { return .failure(.apiRefused(-1)) }   // sticky ("all desktops") window
        if source.spaces.first(where: { $0.id == sourceSpace })?.type == 4 { return .failure(.fullscreen) }

        let table = windowTable()
        guard let record = table[windowID] else { return .failure(.noSuchWindow) }

        let strategy: Strategy
        if options.wholeApp || normalWindows(ofPID: record.pid, in: topo, table: table).count <= 1 {
            strategy = .processAssign
        } else if source.uuid != destination.uuid {
            strategy = .displayHop
        } else {
            strategy = .titlebarDrag
        }
        return .success(Plan(strategy: strategy, record: record, source: source,
                             sourceSpace: sourceSpace, destination: destination))
    }

    // MARK: - Implementation

    private static func perform(windowID: CGWindowID, spaceID: CGSSpaceID, displayUUID: String,
                                options: Options) -> Result<Void, MoveError> {
        let started = Date()
        guard !sessionIsLocked() else { return .failure(.sessionLocked) }
        let topo = topology()
        let planned = plan(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID, options: options, topo: topo)
        guard case .success(let plan) = planned else {
            if case .failure(let error) = planned { return .failure(error) }
            return .failure(.noSuchWindow)
        }
        if plan.strategy != .processAssign || plan.source.uuid != plan.destination.uuid {
            guard AXIsProcessTrusted() else { return .failure(.noAccessibility) }
        }
        if options.silentOnly {
            let silent = plan.strategy == .processAssign
                || (plan.strategy == .displayHop && plan.destination.current == spaceID)
            guard silent else { return .failure(.apiRefused(MoveError.notSilentCode)) }
        }

        let front = frontProcess()
        let drives = plan.strategy == .titlebarDrag
            || (plan.strategy == .displayHop && (plan.destination.current != spaceID || plan.source.current != plan.sourceSpace))
        // A carry ends where the window went, focused there: the Dock followed the ⌃←/→ presses
        // and nothing can bring it back in step with an instant switch (`titlebarDrag`).
        var options = options
        if plan.strategy == .titlebarDrag || (plan.strategy == .displayHop && plan.destination.current != spaceID) {
            options.restoreSpace = false
            options.restoreFocus = false
            options.focusAfter = true
        }
        if drives { setDriving(true) }
        defer {
            if drives {
                setDriving(false)
                // Space changes seen while driving were ignored; read the settled topology once.
                DispatchQueue.main.async { NotificationCenter.default.post(name: drivingEnded, object: nil) }
            }
        }
        let result: Result<Void, MoveError>
        switch plan.strategy {
        case .processAssign:
            result = processAssign(windowID: windowID, plan: plan, spaceID: spaceID)
        case .displayHop:
            result = displayHop(windowID: windowID, plan: plan, spaceID: spaceID, options: options)
        case .titlebarDrag:
            result = titlebarDrag(windowID: windowID, plan: plan, spaceID: spaceID, options: options)
        }

        if case .success = result, options.focusAfter {
            focus(windowID: windowID, pid: plan.record.pid)
        } else if options.restoreFocus, var psn = front, plan.strategy != .processAssign {
            _ = Sky.setFrontProcess(&psn, 0, 0x200)
        }
        log(String(format: "move %u (%@) %@ → %llu via %@: %@ in %.2f s", windowID, plan.record.owner,
                   "\(plan.sourceSpace)", spaceID, plan.strategy.rawValue, "\(result)",
                   Date().timeIntervalSince(started)))
        return result
    }

    /// Process-wide assignment: exact when the app has one window. Across displays the frame is
    /// also brought onto the destination display so the window does not sit off its own Space.
    private static func processAssign(windowID: CGWindowID, plan: Plan, spaceID: CGSSpaceID) -> Result<Void, MoveError> {
        let rc = Sky.assignToSpace(connection, plan.record.pid, spaceID)
        guard rc == 0 else { return .failure(.apiRefused(rc)) }
        guard waitForMembership(windowID, spaceID, timeout: 1.5) else { return .failure(.timeout) }
        if plan.source.uuid != plan.destination.uuid, AXIsProcessTrusted(),
           let bounds = displayBounds(uuid: plan.destination.uuid),
           !bounds.contains(CGPoint(x: plan.record.frame.midX, y: plan.record.frame.midY)),
           let element = axElement(pid: plan.record.pid, windowID: windowID) {
            setFrame(of: element, to: mapped(plan.record.frame, from: plan.source.uuid, to: bounds))
        }
        return .success(())
    }

    /// Per-window move to another display with Accessibility. The window joins whatever Space is
    /// current on the destination display, so that display shows the destination meanwhile.
    private static func displayHop(windowID: CGWindowID, plan: Plan, spaceID: CGSSpaceID, options: Options) -> Result<Void, MoveError> {
        guard let bounds = displayBounds(uuid: plan.destination.uuid) else { return .failure(.noSuchSpace) }
        var switchedSource = false
        var element = axElement(pid: plan.record.pid, windowID: windowID)
        if element == nil, plan.source.current != plan.sourceSpace, !options.silentOnly {
            // Some apps only expose windows of visible Spaces to Accessibility.
            _ = Sky.setCurrentSpace(connection, plan.source.uuid as CFString, plan.sourceSpace)
            switchedSource = true
            usleep(250_000)
            element = axElement(pid: plan.record.pid, windowID: windowID)
        }
        defer {
            if switchedSource, options.restoreSpace {
                _ = Sky.setCurrentSpace(connection, plan.source.uuid as CFString, plan.source.current)
            }
        }
        guard let element else { return .failure(.noSuchWindow) }

        // A window moved onto a display joins the Space the Dock considers current there; an
        // instant `SLSManagedDisplaySetCurrentSpace` does not change that (measured: the window
        // landed on the old current Space). So hop to the visible Space first, then, if the
        // destination is another Space of that display, carry it there with a titlebar drag.
        let landing = plan.destination.current
        guard setFrame(of: element, to: mapped(plan.record.frame, from: plan.source.uuid, to: bounds)) else {
            return .failure(.apiRefused(-4))
        }
        guard waitForMembership(windowID, landing, timeout: 1.5) else { return .failure(.timeout) }
        guard landing != spaceID else { return .success(()) }
        // Let the display change settle: a ⌃←/⌃→ sent right after the hop was swallowed.
        usleep(450_000)
        let topo = topology()
        guard case .success(let next) = WindowMover.plan(windowID: windowID, spaceID: spaceID, displayUUID: plan.destination.uuid,
                                             options: options, topo: topo) else { return .failure(.timeout) }
        return next.strategy == .processAssign
            ? processAssign(windowID: windowID, plan: next, spaceID: spaceID)
            : titlebarDrag(windowID: windowID, plan: next, spaceID: spaceID, options: options)
    }

    /// Drags the titlebar while pressing ⌃←/⌃→, which is how a human carries a window between
    /// Spaces. Restores the cursor and (unless following) the active Space when done.
    private static func titlebarDrag(windowID: CGWindowID, plan: Plan, spaceID: CGSSpaceID, options: Options) -> Result<Void, MoveError> {
        let display = plan.source
        guard let sourceIndex = display.spaces.firstIndex(where: { $0.id == plan.sourceSpace }),
              let destIndex = display.spaces.firstIndex(where: { $0.id == spaceID })
        else { return .failure(.noSuchSpace) }
        let movingRight = destIndex > sourceIndex
        guard spaceShortcutEnabled(right: movingRight) else {
            return .failure(.apiRefused(MoveError.shortcutsDisabledCode))
        }

        let previousCursor = CGEvent(source: nil)?.location ?? .zero

        // The person's mouse and keys are held off for the whole carry, and the pointer is
        // hidden: the drag below is the mover's, and a nudge of the real mouse used to drop the
        // window halfway. Lowered with the cursor back where it was.
        //
        // A carry always ends on the destination (see `perform`): putting the old Space back
        // with `SLSManagedDisplaySetCurrentSpace` afterwards left the Dock on the destination
        // and the WindowServer on the source — both Spaces' windows drawn at once, and every
        // later ⌃←/→ counted from the wrong desktop.
        let shield = InputShield()
        shield.raise()
        defer {
            CGWarpMouseCursorPosition(previousCursor)
            shield.lower()
            if shield.dropped > 0 { log("carry held off \(shield.dropped) event(s) of the person's") }
        }

        // The window has to be on screen and on top before the cursor can grab its titlebar.
        // Measured on 27.3: switching instantly to its Space and then raising it, the grab missed
        // every time (at 300 and 700 ms); raising it first (its app frontmost), then switching,
        // the grab held. The Dock sometimes slides there by itself once the app is in front.
        if topology().first(where: { $0.uuid == display.uuid })?.current != plan.sourceSpace {
            focus(windowID: windowID, pid: plan.record.pid)
            if !waitForCurrent(display.uuid, plan.sourceSpace, timeout: 0.3) {
                _ = Sky.setCurrentSpace(connection, display.uuid as CFString, plan.sourceSpace)
                usleep(700_000)
            }
        }
        focus(windowID: windowID, pid: plan.record.pid)

        // Never grab by blind coordinates: ask which window would receive the click.
        let frame = windowTable()[windowID]?.frame ?? plan.record.frame
        let grab = CGPoint(x: frame.midX, y: frame.minY + 12)
        guard windowAt(grab) == windowID else { return .failure(.apiRefused(MoveError.notOnTopCode)) }

        let source = CGEventSource(stateID: .hidSystemState)
        // Snap's drag tracker and the Drag module must not take this drag for the person's.
        source?.userData = syntheticEventTag
        beginSynthesizing()
        defer { endSynthesizing() }
        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        func press(_ code: CGKeyCode) {
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            down?.flags = [.maskControl, .maskSecondaryFn]
            up?.flags = [.maskControl, .maskSecondaryFn]
            down?.post(tap: .cghidEventTap)
            usleep(30_000)
            up?.post(tap: .cghidEventTap)
        }

        let key = CGKeyCode(movingRight ? 124 : 123)   // → or ←
        let held = CGPoint(x: grab.x + 3, y: grab.y + 6)
        // A window being dragged follows the pointer: if it did not move with the first nudge,
        // the grab missed (the click went to something else, or the app was still coming
        // forward) and pressing ⌃←/→ now would switch desktops without it. Let go and grab again.
        var grabbed = false
        for attempt in 0..<2 where !grabbed {
            if attempt > 0 {
                post(.leftMouseUp, grab)
                usleep(150_000)
                focus(windowID: windowID, pid: plan.record.pid)
                guard windowAt(grab) == windowID else { return .failure(.apiRefused(MoveError.notOnTopCode)) }
            }
            CGWarpMouseCursorPosition(grab)
            usleep(60_000)
            post(.leftMouseDown, grab)
            usleep(120_000)
            post(.leftMouseDragged, held)
            usleep(100_000)
            grabbed = windowTable()[windowID].map { abs($0.frame.minX - frame.minX - 3) <= 2 && abs($0.frame.minY - frame.minY - 6) <= 2 } ?? false
            if !grabbed { log("carry grab \(attempt + 1) missed \(windowID)") }
        }
        guard grabbed else {
            post(.leftMouseUp, grab)
            return .failure(.apiRefused(MoveError.notOnTopCode))
        }
        // One press per Space, each sent as soon as the previous one has landed (read back from
        // the topology) instead of after a fixed pause: the carry takes as long as macOS needs.
        let step = movingRight ? 1 : -1
        var index = sourceIndex
        while index != destIndex {
            index += step
            let pressed = Date()
            press(key)
            let arrived = waitForCurrent(display.uuid, display.spaces[index].id, timeout: 1.2)
            log(String(format: "carry step → %llu %@ after %.0f ms", display.spaces[index].id,
                       arrived ? "registered" : "NOT registered", Date().timeIntervalSince(pressed) * 1000))
            usleep(arrived ? stepSettle : 200_000)
            post(.leftMouseDragged, held)                        // keep the drag alive
        }
        // Back onto the grab point before letting go, so the window lands where it was.
        post(.leftMouseDragged, grab)
        usleep(40_000)
        post(.leftMouseUp, grab)
        usleep(120_000)

        return waitForMembership(windowID, spaceID, timeout: 2.5) ? .success(()) : .failure(.timeout)
    }

    /// Pause after a Space switch has registered before the next press or the drop. Short, so
    /// consecutive switches chain into one continuous slide. 27.3: a switch with a window held
    /// registers ~280 ms after the press; 60 ms more kept the window attached on every run.
    private static let stepSettle: useconds_t = 60_000

    private static func waitForCurrent(_ display: String, _ space: CGSSpaceID, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if topology().first(where: { $0.uuid == display })?.current == space { return true }
            usleep(20_000)
        } while Date() < deadline
        return false
    }

    // MARK: - Focus

    private static func focus(windowID: CGWindowID, pid: pid_t) {
        var psn = ProcessSerialNumber()
        if GetProcessForPID(pid, &psn) == noErr {
            _ = Sky.setFrontProcess(&psn, windowID, 0x200)          // kCPSUserGenerated
        }
        usleep(120_000)
        if let element = axElement(pid: pid, windowID: windowID) {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
        usleep(150_000)
    }

    private static func frontProcess() -> ProcessSerialNumber? {
        var psn = ProcessSerialNumber()
        return Sky.getFrontProcess(&psn) == 0 ? psn : nil
    }

    // MARK: - Accessibility

    private static func axElement(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        for element in windows {
            var wid: CGWindowID = 0
            if AXUIElementGetWindowID(element, &wid) == .success, wid == windowID { return element }
        }
        return nil
    }

    @discardableResult
    private static func setFrame(of element: AXUIElement, to frame: CGRect) -> Bool {
        var origin = frame.origin
        var size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return false }
        // Size first so a window larger than the destination is not clamped back by the app.
        _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, extent)
        let moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        return moved == .success
    }

    /// Keeps the window's relative position, clamped inside the destination display.
    private static func mapped(_ frame: CGRect, from sourceUUID: String, to bounds: CGRect) -> CGRect {
        let source = displayBounds(uuid: sourceUUID) ?? frame
        let size = CGSize(width: min(frame.width, bounds.width - 40), height: min(frame.height, bounds.height - 60))
        let rx = source.width > 0 ? (frame.minX - source.minX) / source.width : 0.1
        let ry = source.height > 0 ? (frame.minY - source.minY) / source.height : 0.1
        var x = bounds.minX + rx * bounds.width
        var y = bounds.minY + ry * bounds.height
        x = min(max(x, bounds.minX + 20), bounds.maxX - size.width - 20)
        y = min(max(y, bounds.minY + 30), bounds.maxY - size.height - 20)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // MARK: - Displays (AppKit-free)

    private static func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private static func displayBounds(uuid wanted: String) -> CGRect? {
        activeDisplays().first { uuid(of: $0)?.caseInsensitiveCompare(wanted) == .orderedSame }
            .map { CGDisplayBounds($0) }
    }

    private static func displayUUID(at point: CGPoint) -> String? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0,
              let raw = uuid(of: display) else { return nil }
        // Match the spelling the Spaces topology uses.
        return topology().first { $0.uuid.caseInsensitiveCompare(raw) == .orderedSame }?.uuid ?? raw
    }

    // MARK: - WindowServer plumbing

    private struct SpaceSnap { let id: CGSSpaceID; let type: Int }
    private struct DisplaySnap { let uuid: String; let spaces: [SpaceSnap]; let current: CGSSpaceID }

    private static var connection: CGSConnectionID { Sky.mainConnection() }

    private static func topology() -> [DisplaySnap] {
        let raw = Sky.copyDisplaySpaces(connection) as? [[String: Any]] ?? []
        var out: [DisplaySnap] = []
        for display in raw {
            guard let uuid = display["Display Identifier"] as? String else { continue }
            let spaces = ((display["Spaces"] as? [[String: Any]]) ?? []).compactMap { entry -> SpaceSnap? in
                guard let id = (entry["id64"] as? NSNumber)?.uint64Value else { return nil }
                return SpaceSnap(id: id, type: (entry["type"] as? NSNumber)?.intValue ?? 0)
            }
            guard !spaces.isEmpty else { continue }
            let current = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value
                ?? spaces[0].id
            out.append(DisplaySnap(uuid: uuid, spaces: spaces, current: current))
        }
        return out
    }

    private static func windowIDs(inSpace space: CGSSpaceID) -> [CGWindowID] {
        var setTags = 0, clearTags = 0
        let list = Sky.copyWindowsInSpaces(connection, 0, [NSNumber(value: space)] as CFArray,
                                           7, &setTags, &clearTags) as? [Any] ?? []
        return list.compactMap { ($0 as? NSNumber).map { CGWindowID($0.uint32Value) } }
    }

    private static func spaces(of windowID: CGWindowID, in topo: [DisplaySnap]) -> [CGSSpaceID] {
        topo.flatMap(\.spaces).map(\.id).filter { windowIDs(inSpace: $0).contains(windowID) }
    }

    /// Normal (layer 0, ≥ 60×40) windows of the app placed on any Space. Helper surfaces —
    /// panels, tooltips, invisible 1-pixel windows — do not count: moving them with the process
    /// is harmless, and counting them would push single-window apps onto the drag path.
    private static func normalWindows(ofPID pid: pid_t, in topo: [DisplaySnap],
                                      table: [CGWindowID: WindowRecord]) -> Set<CGWindowID> {
        var owned = Set<CGWindowID>()
        for space in topo.flatMap(\.spaces) {
            for wid in windowIDs(inSpace: space.id) {
                guard let record = table[wid], record.pid == pid, record.layer == 0,
                      record.frame.width >= 60, record.frame.height >= 40 else { continue }
                owned.insert(wid)
            }
        }
        return owned
    }

    private struct WindowRecord { let pid: pid_t; let owner: String; let frame: CGRect; let layer: Int }

    /// One pass over CGWindowListCopyWindowInfo: asking per window is a full copy each time.
    private static func windowTable() -> [CGWindowID: WindowRecord] {
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var out: [CGWindowID: WindowRecord] = [:]
        for info in raw {
            guard let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            out[CGWindowID(wid)] = WindowRecord(pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "?",
                                                frame: frame,
                                                layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
        }
        return out
    }

    /// Front-to-back hit test over normal windows; used to decide whether a drag would really grab
    /// the intended window instead of whatever happens to be on top.
    private static func windowAt(_ point: CGPoint) -> CGWindowID? {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in raw {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(point)
            else { continue }
            return wid
        }
        return nil
    }

    private static func waitForMembership(_ windowID: CGWindowID, _ spaceID: CGSSpaceID, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if spaces(of: windowID) == [spaceID] { return true }
            usleep(80_000)
        } while Date() < deadline
        return false
    }

    private static func sessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// "Move left/right a space" (symbolic hotkeys 79/81). Absent = factory default = on.
    private static func spaceShortcutEnabled(right: Bool) -> Bool {
        let all = CFPreferencesCopyValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString,
                                         kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSDictionary
        guard let entry = all?[right ? "81" : "79"] as? NSDictionary,
              let enabled = entry["enabled"] as? NSNumber else { return true }
        return enabled.boolValue
    }

    private static func log(_ message: String) {
        HotkeyLog.write("mover: \(message)")
    }
}

// MARK: - Input shield

/// Keeps the person's own pointer and keys out of a carry the mover is driving.
///
/// - the pointer is detached from the mouse (`CGAssociateMouseAndMouseCursorPosition(0)`), so
///   moving the mouse does not move the cursor the drag is following;
/// - a HID-level event tap drops every mouse event and key press that is not tagged with
///   `WindowMover.syntheticEventTag` (clicks, scrolls and typing would land on the carried window
///   or cancel the drag); key releases and modifier changes still pass, so nothing sticks;
/// - the cursor is hidden, so the drag happens out of sight under the surface that asked for it.
///
/// The tap runs on its own thread: callers of the blocking `move` may hold the main thread, and a
/// tap whose run loop stalls delays every HID event in the session. A watchdog lowers the shield
/// after `maxHold` seconds whatever happens.
private final class InputShield {
    private static let maxHold: TimeInterval = 10

    fileprivate var tap: CFMachPort?
    /// Events of the person's dropped meanwhile (diagnostics). Written on the tap thread only.
    fileprivate(set) var dropped = 0
    private var runLoop: CFRunLoop?
    private var cursorHidden = false
    private let lock = NSLock()
    private var raised = false

    func raise() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                        .scrollWheel, .keyDown]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            if let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: inputShieldCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()),
               let source = CFMachPortCreateRunLoopSource(nil, tap, 0) {
                self.tap = tap
                self.runLoop = CFRunLoopGetCurrent()
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                ready.signal()
                CFRunLoopRun()
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
            } else {
                ready.signal()
            }
        }
        thread.name = "app.altspace.windowmover.shield"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 1)

        CGAssociateMouseAndMouseCursorPosition(0)
        cursorHidden = Sky.hideCursor()
        lock.lock(); raised = true; lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.maxHold) { [weak self] in self?.lower() }
    }

    func lower() {
        lock.lock()
        guard raised else { lock.unlock(); return }
        raised = false
        lock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tap = nil
        runLoop = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        if cursorHidden { Sky.showCursor() }
        cursorHidden = false
    }

    deinit { lower() }
}

private func inputShieldCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let info, let tap = Unmanaged<InputShield>.fromOpaque(info).takeUnretainedValue().tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }
    if event.getIntegerValueField(.eventSourceUserData) == WindowMover.syntheticEventTag {
        return Unmanaged.passUnretained(event)
    }
    if let info { Unmanaged<InputShield>.fromOpaque(info).takeUnretainedValue().dropped += 1 }
    return nil
}

// MARK: - SkyLight, loaded lazily and once

/// The handful of SkyLight entry points the mover needs. `CGS.swift` owns the app's general bridge;
/// these are kept here because the mover runs off the main thread and must not touch AppKit
/// (CGS.displays() reads NSScreen).
private enum Sky {
    static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)!

    private static func load<T>(_ name: String) -> T {
        guard let symbol = dlsym(handle, name) else { fatalError("SkyLight is missing \(name)") }
        return unsafeBitCast(symbol, to: T.self)
    }

    static let mainConnection: @convention(c) () -> CGSConnectionID = load("SLSMainConnectionID")
    static let copyDisplaySpaces: @convention(c) (CGSConnectionID) -> CFArray = load("CGSCopyManagedDisplaySpaces")
    static let copyWindowsInSpaces: @convention(c) (CGSConnectionID, Int, CFArray, Int,
                                                    UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>) -> CFArray =
        load("CGSCopyWindowsWithOptionsAndTags")
    static let setCurrentSpace: @convention(c) (CGSConnectionID, CFString, CGSSpaceID) -> Int32 =
        load("SLSManagedDisplaySetCurrentSpace")
    static let assignToSpace: @convention(c) (CGSConnectionID, pid_t, CGSSpaceID) -> Int32 =
        load("SLSProcessAssignToSpace")
    static let setFrontProcess: @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32 =
        load("_SLPSSetFrontProcessWithOptions")
    static let getFrontProcess: @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> Int32 =
        load("_SLPSGetFrontProcess")
    static let setConnectionProperty: @convention(c) (CGSConnectionID, CGSConnectionID, CFString, CFTypeRef) -> Int32 =
        load("SLSSetConnectionProperty")

    /// A background app may only hide the cursor once its connection says so.
    static func hideCursor() -> Bool {
        let cid = mainConnection()
        _ = setConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        return CGDisplayHideCursor(CGMainDisplayID()) == .success
    }

    static func showCursor() {
        _ = CGDisplayShowCursor(CGMainDisplayID())
    }
}

// MARK: - Private symbols HIServices marks unavailable

/// `GetProcessForPID` and `_AXUIElementGetWindow` are still exported, just hidden from the SDK.
@_silgen_name("GetProcessForPID")
private func GetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

@_silgen_name("_AXUIElementGetWindow")
private func AXUIElementGetWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError
