// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func switcherAXWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func switcherAXCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

/// What AX knows about one window that the WindowServer does not tell us.
struct SwitcherAXWindow {
    let id: CGWindowID
    let element: AXUIElement
    let isMinimized: Bool
    let isFullscreen: Bool
    let subrole: String?
    let title: String?
    /// Quartz coordinates, from AX position + size.
    let frame: CGRect?
}

/// Accessibility reads and window actions. Every call here is IPC into another process and can
/// stall on a busy app, so all of it runs on `queue`, never on the main thread, with short timeouts.
final class SwitcherAX {
    static let shared = SwitcherAX()

    let queue = DispatchQueue(label: "app.altspace.switcher.ax", qos: .userInitiated)
    /// Elements found so far, by window id. Only touched on `queue`.
    private var elements: [CGWindowID: AXUIElement] = [:]
    private var lastScan: [pid_t: (at: Date, windows: [SwitcherAXWindow])] = [:]

    private init() {}

    // MARK: - Reading

    /// The windows an app lists in `kAXWindows` (its windows on the visible Spaces, plus minimized
    /// ones). nil when the app did not answer in time.
    private func scan(pid: pid_t) -> [SwitcherAXWindow]? {
        if let cached = lastScan[pid], Date().timeIntervalSince(cached.at) < 1.5 { return cached.windows }
        guard let windows = Self.scanUncached(pid: pid) else { return nil }
        lastScan[pid] = (Date(), windows)
        for window in windows { elements[window.id] = window.element }
        return windows
    }

    /// AX facts for several apps at once, delivered on the main thread. Apps are scanned in
    /// parallel; a hung app costs its own timeout, not everyone's.
    func enrich(pids: [pid_t], completion: @escaping ([pid_t: [SwitcherAXWindow]]) -> Void) {
        queue.async {
            var map: [pid_t: [SwitcherAXWindow]] = [:]
            var stale: [pid_t] = []
            // Rapid re-opens reuse a scan younger than a second instead of queueing more IPC.
            for pid in Set(pids) {
                if let cached = self.lastScan[pid], Date().timeIntervalSince(cached.at) < 1.0 {
                    map[pid] = cached.windows
                } else {
                    stale.append(pid)
                }
            }
            let lock = NSLock()
            var fetched: [(pid_t, [SwitcherAXWindow]?)] = []
            DispatchQueue.concurrentPerform(iterations: stale.count) { index in
                let windows = Self.scanUncached(pid: stale[index])
                lock.lock(); fetched.append((stale[index], windows)); lock.unlock()
            }
            for (pid, windows) in fetched {
                guard let windows else { continue }
                map[pid] = windows
                self.lastScan[pid] = (Date(), windows)
                for window in windows { self.elements[window.id] = window.element }
            }
            DispatchQueue.main.async { completion(map) }
        }
    }

    private static func scanUncached(pid: pid_t) -> [SwitcherAXWindow]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement]
        else { return nil }
        return list.compactMap { element in
            AXUIElementSetMessagingTimeout(element, 0.15)
            var wid: CGWindowID = 0
            guard switcherAXWindowID(element, &wid) == .success, wid != 0 else { return nil }
            return SwitcherAXWindow(
                id: wid, element: element,
                isMinimized: bool(element, kAXMinimizedAttribute) ?? false,
                isFullscreen: bool(element, "AXFullScreen") ?? false,
                subrole: string(element, kAXSubroleAttribute),
                title: string(element, kAXTitleAttribute),
                frame: frame(element))
        }
    }

    /// The element for a window, including windows on other Spaces that `kAXWindows` omits.
    /// Those are reached by walking the app's element ids through a remote token, capped by time.
    private func element(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        if let known = elements[windowID] { return known }
        if let found = scan(pid: pid)?.first(where: { $0.id == windowID }) { return found.element }
        guard let token = CFDataCreateMutable(kCFAllocatorDefault, 20) else { return nil }
        CFDataSetLength(token, 20)
        guard let bytes = CFDataGetMutableBytePtr(token) else { return nil }
        memset(bytes, 0, 20)
        var pidField = pid
        memcpy(bytes, &pidField, 4)
        var magic = Int32(0x636f636f)
        memcpy(bytes + 8, &magic, 4)
        let deadline = CACurrentMediaTime() + 0.3
        var elementID: UInt64 = 0
        while CACurrentMediaTime() < deadline, elementID < 100_000 {
            var idField = elementID
            memcpy(bytes + 12, &idField, 8)
            elementID += 1
            guard let candidate = switcherAXCreateWithRemoteToken(token)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(candidate, 0.05)
            var wid: CGWindowID = 0
            guard switcherAXWindowID(candidate, &wid) == .success, wid == windowID else { continue }
            // Children report their window's id too; only the window itself will do.
            guard Self.string(candidate, kAXRoleAttribute) == (kAXWindowRole as String) else { continue }
            elements[windowID] = candidate
            return candidate
        }
        return nil
    }

    // MARK: - Actions

    enum Action: String { case close, minimize, unminimize, toggleMinimize, toggleFullscreen, raise }

    /// Runs an AX action on a window off the main thread; `completion` comes back on main with
    /// whether the app accepted it.
    func perform(_ action: Action, windowID: CGWindowID, pid: pid_t, completion: ((Bool) -> Void)? = nil) {
        queue.async {
            var ok = false
            if let element = self.element(for: windowID, pid: pid) {
                switch action {
                case .close:
                    var button: CFTypeRef?
                    if AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
                       let button, CFGetTypeID(button) == AXUIElementGetTypeID() {
                        // swiftlint:disable:next force_cast
                        ok = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
                    }
                case .minimize:
                    ok = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
                case .unminimize:
                    ok = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
                case .toggleMinimize:
                    let now = Self.bool(element, kAXMinimizedAttribute) ?? false
                    ok = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString,
                                                      (now ? kCFBooleanFalse : kCFBooleanTrue) as CFTypeRef) == .success
                case .toggleFullscreen:
                    let now = Self.bool(element, "AXFullScreen") ?? false
                    ok = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString,
                                                      (now ? kCFBooleanFalse : kCFBooleanTrue) as CFTypeRef) == .success
                case .raise:
                    ok = AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
                }
                self.lastScan[pid] = nil
            }
            HotkeyLog.write("switcher ax \(action.rawValue) wid=\(windowID) ok=\(ok)")
            if let completion { DispatchQueue.main.async { completion(ok) } }
        }
    }

    // MARK: - Attribute helpers

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              CFGetTypeID(positionRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        // swiftlint:disable:next force_cast
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &point)
        // swiftlint:disable:next force_cast
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}
