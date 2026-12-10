// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices
import CoreGraphics

/// Shared Accessibility core for the window modules (Snap and Drag).
///
/// Coordinates: every rect this file returns or accepts is **global Quartz** — top-left origin,
/// y grows downward, (0,0) at the top-left of the primary display. That is what AX position/size
/// and `CGWindowList` speak. NSScreen speaks Cocoa (bottom-left origin); convert with the
/// PRIMARY screen's height, never the current screen's.
enum WindowAX {

    // MARK: - Window handle

    struct Window {
        let element: AXUIElement
        let pid: pid_t
        let windowID: CGWindowID?

        /// Stable key for per-window memory (restore frames, last action).
        var key: String {
            if let windowID { return "w\(windowID)" }
            return "p\(pid)-\(CFHash(element))"
        }

        var bundleID: String? {
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
    }

    // MARK: - Coordinate conversion

    /// Height of the primary display (the one holding the menu bar at (0,0) in Quartz).
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// Cocoa (bottom-left) rect → Quartz (top-left) rect.
    static func quartz(fromCocoa rect: CGRect, primaryHeight: CGFloat = WindowAX.primaryHeight) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Quartz (top-left) rect → Cocoa (bottom-left) rect. The conversion is its own inverse.
    static func cocoa(fromQuartz rect: CGRect, primaryHeight: CGFloat = WindowAX.primaryHeight) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func quartz(fromCocoa point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// The mouse location in Quartz coordinates.
    static var mouseLocation: CGPoint {
        quartz(fromCocoa: NSEvent.mouseLocation)
    }

    // MARK: - Screens

    struct Screen: Equatable {
        /// Full frame, Quartz.
        let frame: CGRect
        /// Usable frame (menu bar, notch, Dock and optionally the Stage Manager strip removed), Quartz.
        let visible: CGRect
        let displayID: CGDirectDisplayID
        var isPortrait: Bool { frame.height > frame.width }
    }

    /// Every screen, ordered left→right then top→bottom (the order next/previous display walks).
    /// `stageInset` leaves room for the Stage Manager strip on the left of every display, or
    /// only of the displays in `onlyOn` when it is given.
    static func screens(stageInset: CGFloat = 0, onlyOn: Set<CGDirectDisplayID>? = nil) -> [Screen] {
        let primary = primaryHeight
        return NSScreen.screens.map { screen -> Screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            var visible = quartz(fromCocoa: screen.visibleFrame, primaryHeight: primary)
            if stageInset > 0, onlyOn?.contains(id) ?? true {
                visible.origin.x += stageInset
                visible.size.width = max(100, visible.width - stageInset)
            }
            return Screen(frame: quartz(fromCocoa: screen.frame, primaryHeight: primary),
                          visible: visible, displayID: id)
        }
        .sorted { lhs, rhs in
            lhs.frame.minX != rhs.frame.minX ? lhs.frame.minX < rhs.frame.minX : lhs.frame.minY < rhs.frame.minY
        }
    }

    /// The screen that holds most of `rect` (falls back to the one under its center, then the first).
    static func screen(for rect: CGRect, in screens: [Screen]) -> Screen? {
        var best: Screen?
        var bestArea: CGFloat = 0
        for screen in screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea { bestArea = area; best = screen }
        }
        if let best { return best }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screens.first { $0.frame.contains(center) } ?? screens.first
    }

    static func screen(containing point: CGPoint, in screens: [Screen]) -> Screen? {
        screens.first { $0.frame.contains(point) }
            ?? screens.min { distance(point, $0.frame) < distance(point, $1.frame) }
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    /// Stage Manager is on (the strip eats the left edge of the active display).
    static var stageManagerEnabled: Bool {
        let value = CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString)
        return (value as? Bool) ?? false
    }

    /// Stage Manager is on and shows its strip of recent apps ("Show recent apps in Stage
    /// Manager" off stores `AutoHide = 1`: the strip only appears when the pointer reaches it,
    /// so windows may use the whole width).
    static var stageStripShown: Bool {
        guard stageManagerEnabled else { return false }
        let hidden = CFPreferencesCopyAppValue("AutoHide" as CFString, "com.apple.WindowManager" as CFString)
        return !((hidden as? Bool) ?? false)
    }

    /// Displays whose Stage Manager strip is on screen now: the strip's thumbnails are windows of
    /// the WindowManager process along the left edge of that display. When none can be seen
    /// (nothing in the strip yet), the display holding the menu bar counts, where the strip
    /// appears first.
    static func displaysShowingStageStrip() -> Set<CGDirectDisplayID> {
        let primary = primaryHeight
        let displays: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            else { return nil }
            return (id, quartz(fromCocoa: screen.frame, primaryHeight: primary))
        }
        var result = Set<CGDirectDisplayID>()
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] {
            for info in list where (info[kCGWindowOwnerName as String] as? String) == "WindowManager" {
                guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: dict), bounds.width > 20, bounds.height > 20 else { continue }
                for (id, frame) in displays where frame.contains(CGPoint(x: bounds.midX, y: bounds.midY))
                    && bounds.midX < frame.minX + frame.width / 4 {
                    result.insert(id)
                }
            }
        }
        if result.isEmpty, let main = displays.first { result.insert(main.0) }
        return result
    }

    // MARK: - Finding windows

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// The focused window of the frontmost app.
    static func frontWindow() -> Window? {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = value as! AXUIElement
            return Window(element: element, pid: app.processIdentifier, windowID: windowID(of: element))
        }
        // Some apps answer only kAXMainWindow.
        if AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = value as! AXUIElement
            return Window(element: element, pid: app.processIdentifier, windowID: windowID(of: element))
        }
        return nil
    }

    /// The window under a Quartz point: hit-test through AX, then climb to the owning window.
    /// Falls back to the CGWindowList stacking order when the hit element has no window.
    /// The hit test asks the app that owns the topmost window under the point, through that app's
    /// own element with its own timeout (a timeout set on the system-wide element would apply to
    /// every Accessibility call AltSpace makes).
    static func window(at point: CGPoint) -> Window? {
        guard isTrusted else { return nil }
        var hit: AXUIElement?
        if let owner = ownerPID(at: point) {
            let app = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(app, 0.3)
            if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) != .success { hit = nil }
        }
        if let hit {
            if let window = owningWindow(of: hit) {
                var pid: pid_t = 0
                AXUIElementGetPid(window, &pid)
                if pid != getpid() {
                    return Window(element: window, pid: pid, windowID: windowID(of: window))
                }
            }
        }
        return windowFromList(at: point)
    }

    /// Pid of the topmost normal window under a Quartz point (CGWindowList, no Accessibility).
    private static func ownerPID(at point: CGPoint) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let me = getpid()
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else { continue }
            return pid
        }
        return nil
    }

    private static func owningWindow(of element: AXUIElement) -> AXUIElement? {
        if role(of: element) == kAXWindowRole as String { return element }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        // Walk up a few parents (sheets, web content).
        var current = element
        for _ in 0..<12 {
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            current = value as! AXUIElement
            if role(of: current) == kAXWindowRole as String { return current }
        }
        return nil
    }

    private static func windowFromList(at point: CGPoint) -> Window? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let me = getpid()
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else { continue }
            if let element = element(pid: pid, windowID: number) {
                return Window(element: element, pid: pid, windowID: number)
            }
            return nil
        }
        return nil
    }

    /// The AX element of a specific CGWindowID inside an app.
    static func element(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { self.windowID(of: $0) == windowID }
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return windowAXGetWindow(element, &id) == .success && id != 0 ? id : nil
    }

    // MARK: - Attributes

    static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func subrole(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Current frame in Quartz coordinates.
    static func frame(of window: Window) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window.element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window.element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    static func isSettable(_ window: Window, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window.element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    static func isResizable(_ window: Window) -> Bool { isSettable(window, kAXSizeAttribute as String) }
    static func isMovable(_ window: Window) -> Bool { isSettable(window, kAXPositionAttribute as String) }

    /// A native full-screen window. `AXFullScreen` when the app answers it; apps that do not
    /// (some games, Java and custom toolkits) are caught by the window living on a full-screen
    /// Space, so Snap and Drag never resize a window macOS keeps full screen.
    static func isFullscreen(_ window: Window) -> Bool {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(window.element, "AXFullScreen" as CFString, &value) == .success {
            return (value as? Bool) ?? false
        }
        guard let id = window.windowID else { return false }
        let fullscreenSpaces = CGS.shared.spaces().filter(\.isFullscreen).map(\.id)
        guard !fullscreenSpaces.isEmpty else { return false }
        return CGS.shared.windowSpaceMap(spaceIDs: fullscreenSpaces)[id] != nil
    }

    /// The native Mission Control or App Exposé is on screen: a display-sized shield of the
    /// WindowManager (macOS 26/27) or Dock (older) process at window level 19. Public window-list
    /// data only (owner, level, bounds); one call, meant for the start and end of a gesture.
    static var nativeOverviewIsUp: Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return false }
        let me = getpid()
        let screens = NSScreen.screens.map(\.frame.size)
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) != me,
                  let owner = info[kCGWindowOwnerName as String] as? String, owner == "WindowManager" || owner == "Dock",
                  (info[kCGWindowLayer as String] as? Int) == 19,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            return screens.contains { rect.width >= $0.width - 1 && rect.height >= $0.height - 1 }
        }
    }

    static func isMinimized(_ window: Window) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window.element, kAXMinimizedAttribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    /// Standard document windows and dialogs; skips sheets, popovers, system UI.
    static func isManageable(_ window: Window) -> Bool {
        guard role(of: window.element) == kAXWindowRole as String else { return false }
        let sub = subrole(of: window.element)
        return sub == nil || sub == kAXStandardWindowSubrole as String || sub == kAXDialogSubrole as String
            || sub == kAXFloatingWindowSubrole as String
    }

    // MARK: - Writing

    @discardableResult
    static func setPosition(_ window: Window, _ point: CGPoint) -> Bool {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    static func setSize(_ window: Window, _ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, value) == .success
    }

    /// Size → position → size: the second size write lands after the window crossed displays
    /// (a window larger than its old display gets clamped there first). While writing, the
    /// app's `AXEnhancedUserInterface` is switched off: with it on (VoiceOver, some utilities)
    /// many apps animate every write and land on the wrong frame.
    @discardableResult
    static func setFrame(_ window: Window, _ frame: CGRect, resize: Bool = true) -> Bool {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let enhanced = enhancedUI(app)
        if enhanced { setEnhancedUI(app, false) }
        defer { if enhanced { setEnhancedUI(app, true) } }

        if resize { setSize(window, frame.size) }
        let moved = setPosition(window, frame.origin)
        if resize { setSize(window, frame.size) }
        return moved
    }

    private static func enhancedUI(_ app: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    private static func setEnhancedUI(_ app: AXUIElement, _ on: Bool) {
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    /// Raise the window and make its app frontmost.
    static func focus(_ window: Window) {
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: window.pid)?.activate()
    }

    // MARK: - Restore memory

    /// Frames a window had before we first snapped it, keyed by `Window.key`.
    /// Main-thread only.
    private static var restoreFrames: [String: CGRect] = [:]

    static func rememberRestoreFrame(_ frame: CGRect, for window: Window) {
        restoreFrames[window.key] = frame
        if restoreFrames.count > 400 { restoreFrames.removeAll() }
    }

    static func restoreFrame(for window: Window) -> CGRect? { restoreFrames[window.key] }
    static func forgetRestoreFrame(for window: Window) { restoreFrames[window.key] = nil }
}

// MARK: - Stable API for other modules (environments, layouts)

extension WindowAX {
    /// Current frame (global Quartz, top-left origin) of window `windowID` owned by `pid`.
    /// Returns nil without Accessibility permission or when the window is gone. Main thread.
    static func frame(pid: pid_t, windowID: CGWindowID) -> CGRect? {
        guard isTrusted, let element = element(pid: pid, windowID: windowID) else { return nil }
        return frame(of: Window(element: element, pid: pid, windowID: windowID))
    }

    /// Move/resize window `windowID` of `pid` to `frame` (global Quartz). Fullscreen windows are
    /// skipped; fixed-size windows are only moved (anchored like `SnapGeometry.fit`); windows whose
    /// minimum size beat the request are shifted back onto their screen. Returns the frame the
    /// window actually ended with, or nil if nothing could be written. Main thread.
    @discardableResult
    static func setFrame(_ frame: CGRect, pid: pid_t, windowID: CGWindowID) -> CGRect? {
        guard isTrusted, let element = element(pid: pid, windowID: windowID) else { return nil }
        return apply(frame, to: Window(element: element, pid: pid, windowID: windowID))
    }

    /// Writes `target` to `window` with every safety rule (fullscreen skip, fixed size, minimum
    /// size correction) and returns the frame read back afterwards.
    @discardableResult
    static func apply(_ target: CGRect, to window: Window, visible: CGRect? = nil) -> CGRect? {
        guard !isFullscreen(window), isMovable(window) else { return nil }
        let bounds = visible ?? screen(for: target, in: screens())?.visible ?? target
        if isResizable(window) {
            setFrame(window, target, resize: true)
        } else {
            let size = frame(of: window)?.size ?? target.size
            setFrame(window, SnapGeometry.fit(size: size, into: target, within: bounds), resize: false)
        }
        guard let actual = frame(of: window) else { return nil }
        // A minimum size larger than the tile pushes the window off its side; slide it back.
        if !SnapGeometry.approximatelyEqual(actual, target, tolerance: 2), actual.size != target.size {
            let corrected = SnapGeometry.fit(size: actual.size, into: target, within: bounds)
            if !SnapGeometry.approximatelyEqual(corrected, actual, tolerance: 1) {
                setPosition(window, corrected.origin)
                return frame(of: window) ?? corrected
            }
        }
        return actual
    }
}

extension SnapGeometry {
    /// Usable frame of `screen` in global Quartz coordinates (menu bar, notch and Dock removed),
    /// converted with the PRIMARY screen's height. Pass `stageInset` to leave room for the Stage
    /// Manager strip on the left (`SnapSettings.shared.stageInset` gives the configured value).
    static func visibleFrame(for screen: NSScreen, stageInset: CGFloat = 0) -> CGRect {
        var visible = WindowAX.quartz(fromCocoa: screen.visibleFrame)
        if stageInset > 0 {
            visible.origin.x += stageInset
            visible.size.width = max(100, visible.width - stageInset)
        }
        return visible
    }
}

/// `_AXUIElementGetWindow` is exported by HIServices but absent from the SDK headers.
@_silgen_name("_AXUIElementGetWindow")
private func windowAXGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError
