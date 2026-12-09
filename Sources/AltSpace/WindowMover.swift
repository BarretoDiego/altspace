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
/// | `SLSMoveWindowsToManagedSpace` / `CGSMoveWindowsToManagedSpace` | `0xB0000000` (-1342177280), no move — fronted or not, destination active or not |
/// | `SLSSetWindowListWorkspace` / `CGSSetWindowListWorkspace` | `1006` (`kCGErrorNotImplemented`) |
/// | `CGSSpaceCreate` | returns `0`, no Space appears |
/// | `SLPSPostEventRecordTo` "drag to Space" payload | `1000`, no move |
/// | `SLSSpaceSetCompatID` + workspace (yabai's workaround) | `1116467` / `1006`, no move |
/// | `CGSSpaceAddWindowsAndRemoveFromSpaces`, `CGSAddWindowsToSpaces`, `SLSAddWindowsToSpaces` | return `void`, do nothing |
/// | `SLSProcessAssignToSpace` | `0`, the window really moves (same display and across displays), active Space untouched |
///
/// So the WindowServer keeps exactly one working door: process-wide assignment. It is process-wide
/// on purpose ("Assign To: This Desktop"), which is why this type only uses it when the app has a
/// single placed window — then it is indistinguishable from a per-window move. Everything else goes
/// through the only per-window mechanism the OS still honours: a real titlebar drag combined with
/// the "move a Space" shortcut (⌃←/⌃→), which carries the dragged window along.
///
/// Caveats worth knowing:
///  * the drag fallback needs Accessibility, an unlocked session and the window on top of its Space
///    (it fronts the window first, and refuses rather than grabbing whatever is under the cursor);
///  * the drag fallback is animated and steps one Space at a time;
///  * `SLSProcessAssignToSpace` writes no `com.apple.spaces` app-binding, so nothing persists after
///    the process quits (checked during the spike).
enum WindowMover {
    enum MoveError: Error, Equatable {
        /// No Accessibility trust, locked session, or the WindowServer refused the connection.
        case notPermitted
        /// The destination cannot hold this window: fullscreen Space, unknown Space, or an app with
        /// several windows while the drag fallback cannot grab the target.
        case notSupported
        case windowGone
        case unknown(Int32)
    }

    /// Serialises moves: the WindowServer calls are connection-global and the drag path drives the
    /// real cursor, so two moves must never interleave.
    private static let queue = DispatchQueue(label: "app.altspace.windowmover")

    // MARK: - Public API

    /// Move one window to another Space. Safe to call from any thread; blocking (a few ms on the
    /// assignment path, up to a couple of seconds on the drag path).
    static func move(_ windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Result<Void, MoveError> {
        queue.sync { perform(windowID: windowID, spaceID: spaceID, displayUUID: displayUUID) }
    }

    /// Convenience for the menu/panel layer: the Space carries its own display.
    static func move(_ window: WindowInfo, to space: SpaceRef) -> Result<Void, MoveError> {
        move(window.id, to: space.id, displayUUID: space.displayUUID)
    }

    /// Spaces a window currently lives on, as the WindowServer sees them. `CGSCopySpacesForWindows`
    /// answers nothing on this macOS, so this asks every Space for its window list and inverts it.
    static func spaces(of windowID: CGWindowID) -> [CGSSpaceID] {
        let topo = topology()
        return spaces(of: windowID, in: topo)
    }

    /// True when the window can be moved without disturbing the app's other windows.
    static func canMoveWithoutCollateral(_ windowID: CGWindowID) -> Bool {
        let topo = topology()
        guard let owner = windowRecord(windowID) else { return false }
        return placedWindows(ofPID: owner.pid, in: topo, pids: windowPIDs()).count == 1
    }

    // MARK: - Implementation

    private static func perform(windowID: CGWindowID, spaceID: CGSSpaceID, displayUUID: String) -> Result<Void, MoveError> {
        let topo = topology()
        guard let display = topo.first(where: { $0.uuid == displayUUID }),
              let destination = display.spaces.first(where: { $0.id == spaceID })
        else { return .failure(.notSupported) }
        guard destination.type != 4 else { return .failure(.notSupported) }   // fullscreen Space

        guard let current = spaces(of: windowID, in: topo).first else { return .failure(.windowGone) }
        if current == spaceID { return .success(()) }
        guard let record = windowRecord(windowID) else { return .failure(.windowGone) }
        let owner = record

        // Fast path: the app owns exactly one placed window, so assigning the process to the Space is
        // exactly a window move. Verified by re-reading the membership afterwards.
        let pids = windowPIDs()
        if placedWindows(ofPID: owner.pid, in: topo, pids: pids).count == 1 {
            let rc = Sky.assignToSpace(connection, owner.pid, spaceID)
            guard rc == 0 else {
                return .failure(rc == -1342177280 || rc == 1002 ? .notPermitted : .unknown(rc))
            }
            guard waitForMembership(windowID, spaceID, timeout: 1.5) else { return .failure(.unknown(rc)) }
            return .success(())
        }

        // Per-window path: a real drag. The WindowServer has no call for this any more.
        guard let sourceIndex = display.spaces.firstIndex(where: { $0.id == current }),
              let destIndex = display.spaces.firstIndex(where: { $0.id == spaceID })
        else { return .failure(.notSupported) }
        return drag(windowID: windowID, pid: owner.pid, frame: record.frame, display: display,
                    from: sourceIndex, to: destIndex)
    }

    /// Drags the titlebar while pressing ⌃←/⌃→, which is how a human carries a window between
    /// Spaces. Restores the cursor and the active Space when done, success or not.
    private static func drag(windowID: CGWindowID, pid: pid_t, frame: CGRect,
                             display: DisplaySnap, from sourceIndex: Int, to destIndex: Int) -> Result<Void, MoveError> {
        guard !sessionIsLocked() else { return .failure(.notPermitted) }
        guard AXIsProcessTrusted() else { return .failure(.notPermitted) }

        let previousCursor = CGEvent(source: nil)?.location ?? .zero
        let previousSpace = display.current
        defer {
            CGWarpMouseCursorPosition(previousCursor)
            CGAssociateMouseAndMouseCursorPosition(1)
            if topology().first(where: { $0.uuid == display.uuid })?.current != previousSpace {
                _ = Sky.setCurrentSpace(connection, display.uuid as CFString, previousSpace)
            }
        }

        // The window has to be on screen and on top before the cursor can grab its titlebar.
        let sourceSpace = display.spaces[sourceIndex].id
        if topology().first(where: { $0.uuid == display.uuid })?.current != sourceSpace {
            _ = Sky.setCurrentSpace(connection, display.uuid as CFString, sourceSpace)
            usleep(800_000)
        }
        raise(windowID: windowID, pid: pid)

        // Never grab by blind coordinates: ask which window would receive the click.
        let grab = CGPoint(x: frame.midX, y: frame.minY + 12)
        guard windowAt(grab) == windowID else { return .failure(.notSupported) }

        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        func press(_ code: CGKeyCode) {
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            down?.flags = .maskControl
            up?.flags = .maskControl
            down?.post(tap: .cghidEventTap)
            usleep(30_000)
            up?.post(tap: .cghidEventTap)
        }

        let key = CGKeyCode(destIndex > sourceIndex ? 124 : 123)   // → or ←
        CGWarpMouseCursorPosition(grab)
        usleep(120_000)
        post(.leftMouseDown, grab)
        usleep(150_000)
        post(.leftMouseDragged, CGPoint(x: grab.x + 3, y: grab.y + 26))
        usleep(120_000)
        for _ in 0..<abs(destIndex - sourceIndex) {
            press(key)
            usleep(1_100_000)                                      // Space-switch animation
        }
        post(.leftMouseUp, CGPoint(x: grab.x + 3, y: grab.y + 26))
        usleep(400_000)

        let target = display.spaces[destIndex].id
        return waitForMembership(windowID, target, timeout: 1.5) ? .success(()) : .failure(.unknown(-1))
    }

    private static func raise(windowID: CGWindowID, pid: pid_t) {
        var psn = ProcessSerialNumber()
        if GetProcessForPID(pid, &psn) == noErr {
            _ = Sky.setFrontProcess(&psn, windowID, 0x200)          // kCPSUserGenerated
        }
        usleep(150_000)
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for element in windows {
            var wid: CGWindowID = 0
            if AXUIElementGetWindowID(element, &wid) == .success, wid == windowID {
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                break
            }
        }
        usleep(250_000)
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

    private static func spaces(of windowID: CGWindowID, in topo: [DisplaySnap]) -> [CGSSpaceID] {
        var found: [CGSSpaceID] = []
        for display in topo {
            for space in display.spaces {
                var setTags = 0, clearTags = 0
                let list = Sky.copyWindowsInSpaces(connection, 0, [NSNumber(value: space.id)] as CFArray,
                                                  7, &setTags, &clearTags) as? [Any] ?? []
                if list.contains(where: { ($0 as? NSNumber)?.uint32Value == windowID }) {
                    found.append(space.id)
                }
            }
        }
        return found
    }

    private static func placedWindows(ofPID pid: pid_t, in topo: [DisplaySnap],
                                      pids: [CGWindowID: pid_t]) -> [CGWindowID] {
        var owned = Set<CGWindowID>()
        for display in topo {
            for space in display.spaces {
                var setTags = 0, clearTags = 0
                let list = Sky.copyWindowsInSpaces(connection, 0, [NSNumber(value: space.id)] as CFArray,
                                                  7, &setTags, &clearTags) as? [Any] ?? []
                for case let number as NSNumber in list {
                    let wid = CGWindowID(number.uint32Value)
                    if pids[wid] == pid { owned.insert(wid) }
                }
            }
        }
        return Array(owned)
    }

    /// One pass over CGWindowListCopyWindowInfo: asking per window is a full copy each time.
    private static func windowPIDs() -> [CGWindowID: pid_t] {
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var out: [CGWindowID: pid_t] = [:]
        for info in raw {
            guard let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            out[CGWindowID(wid)] = pid
        }
        return out
    }

    private struct WindowRecord { let pid: pid_t; let owner: String; let frame: CGRect }

    private static func windowRecord(_ windowID: CGWindowID) -> WindowRecord? {
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        guard let info = raw.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return WindowRecord(pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "?", frame: frame)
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
            usleep(100_000)
        } while Date() < deadline
        return false
    }

    private static func sessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }
}

// MARK: - SkyLight, loaded lazily and once

/// The handful of SkyLight entry points the mover needs. `CGS.swift` owns the app's general bridge;
/// these are kept here because the mover has to run off the main thread and must not touch AppKit
/// (CGS.displays() reads NSScreen). Fold them into CGS.swift if the two ever diverge.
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
}

// MARK: - Private symbols HIServices marks unavailable

/// `GetProcessForPID` and `_AXUIElementGetWindow` are still exported, just hidden from the SDK.
@_silgen_name("GetProcessForPID")
private func GetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

@_silgen_name("_AXUIElementGetWindow")
private func AXUIElementGetWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError
