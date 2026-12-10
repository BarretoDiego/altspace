// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices

/// Accessibility view of Mission Control's Spaces bar — the only door left for creating and
/// removing Spaces (`CGSSpaceCreate` returns 0 on macOS 27, see `docs/MOVE-WINDOWS.md`).
///
/// Measured on macOS 27.3 with Mission Control open (probe dump kept with the round-1 report):
///
///     WindowManager (AXApplication)            ← the Dock owns none of this any more
///       AXGroup id=mc.display                  one per display, frame = the display (Quartz)
///         AXButton …                           window thumbnails
///         AXGroup id=mc.spaces title="Spaces Bar"
///           AXList id=mc.spaces.list
///             AXButton title="Desktop N" desc="Exit To Desktop N" actions=[AXPress, AXRemoveDesktop]
///           AXButton id=mc.spaces.add desc="Add Desktop" actions=[AXPress]
///
/// The only Desktop on a display has no `AXRemoveDesktop`. The add button's reported position is
/// unreliable (display 1's sits at x=3547, on display 2), so buttons are tied to a display by their
/// ancestor `mc.display` group, never by position. Discovery goes by identifier first and falls back
/// to role + title/description + action names; child indices are never hard-coded.
enum MissionControlAX {
    /// Processes that have owned the Mission Control tree: WindowManager on 26/27, the Dock before.
    static let ownerBundles = ["com.apple.WindowManager", "com.apple.dock"]
    static let removeAction = "AXRemoveDesktop"

    struct DesktopButton {
        let element: AXUIElement
        let title: String
        let actions: [String]
        var isRemovable: Bool { actions.contains(MissionControlAX.removeAction) }
    }

    struct DisplayBar {
        /// The `mc.display` group's frame, Quartz global coordinates.
        let frame: CGRect
        let addButton: AXUIElement?
        let desktops: [DesktopButton]
    }

    // MARK: - Discovery

    /// Every display's Spaces bar, or an empty list when Mission Control is not up.
    static func bars() -> [DisplayBar] {
        var result: [DisplayBar] = []
        for app in ownerApps() {
            for group in descendants(of: app, maxDepth: 3, where: isDisplayGroup) {
                result.append(bar(in: group))
            }
            if !result.isEmpty { break }
        }
        return result
    }

    /// The bar whose `mc.display` group covers the display, by overlap with its Quartz bounds.
    static func bar(for displayUUID: String, in bars: [DisplayBar]) -> DisplayBar? {
        bar(covering: CGS.shared.displayBounds(uuid: displayUUID), in: bars)
    }

    /// Same, with the display's Quartz bounds read beforehand (on main, where NSScreen lives).
    static func bar(covering bounds: CGRect?, in bars: [DisplayBar]) -> DisplayBar? {
        guard let bounds else { return bars.count == 1 ? bars.first : nil }
        let scored = bars.map { bar -> (DisplayBar, CGFloat) in
            let overlap = bar.frame.intersection(bounds)
            return (bar, overlap.isNull ? 0 : overlap.width * overlap.height)
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return best.0
    }

    private static func bar(in group: AXUIElement) -> DisplayBar {
        let spacesGroup = descendants(of: group, maxDepth: 2) { element in
            identifier(element) == "mc.spaces" || (role(element) == kAXGroupRole && string(element, kAXTitleAttribute) == "Spaces Bar")
        }.first ?? group
        let list = descendants(of: spacesGroup, maxDepth: 2) { element in
            identifier(element) == "mc.spaces.list" || role(element) == kAXListRole
        }.first
        let add = descendants(of: spacesGroup, maxDepth: 3, where: isAddButton).first
        let desktops = (list.map(children) ?? []).compactMap { element -> DesktopButton? in
            guard role(element) == kAXButtonRole else { return nil }
            let actions = actionNames(element)
            guard actions.contains(kAXPressAction) else { return nil }
            return DesktopButton(element: element, title: string(element, kAXTitleAttribute), actions: actions)
        }
        return DisplayBar(frame: frame(group) ?? .null, addButton: add, desktops: desktops)
    }

    private static func isDisplayGroup(_ element: AXUIElement) -> Bool {
        identifier(element) == "mc.display"
    }

    private static func isAddButton(_ element: AXUIElement) -> Bool {
        guard role(element) == kAXButtonRole else { return false }
        if identifier(element) == "mc.spaces.add" { return true }
        let text = (string(element, kAXDescriptionAttribute) + " " + string(element, kAXTitleAttribute)).lowercased()
        return text.contains("add desktop") || identifier(element).hasSuffix(".add")
    }

    // MARK: - Actions

    static func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    static func remove(_ button: DesktopButton) -> AXError {
        AXUIElementPerformAction(button.element, removeAction as CFString)
    }

    // MARK: - Support

    /// One line per element of the Mission Control tree (or the top of each owner's tree when
    /// Mission Control is absent), for `HotkeyLog` when discovery fails.
    static func treeSummary(maxLines: Int = 60) -> String {
        var lines: [String] = []
        for app in ownerApps() {
            lines.append("[\(string(app, kAXTitleAttribute))]")
            walk(app, depth: 0, maxDepth: 5) { element, depth in
                guard lines.count < maxLines else { return false }
                let rect = frame(element).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-"
                lines.append(String(repeating: " ", count: depth * 2)
                             + "\(role(element)) id=\(identifier(element)) title=\(string(element, kAXTitleAttribute))"
                             + " desc=\(string(element, kAXDescriptionAttribute)) actions=\(actionNames(element)) @\(rect)")
                // The Dock's own tiles are noise for this purpose.
                return role(element) != "AXList" || identifier(element).hasPrefix("mc.")
            }
        }
        return lines.joined(separator: " | ")
    }

    // MARK: - AX plumbing

    private static func ownerApps() -> [AXUIElement] {
        ownerBundles.flatMap { bundle in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map { app -> AXUIElement in
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.5)
                return element
            }
        }
    }

    private static func descendants(of root: AXUIElement, maxDepth: Int,
                                     where match: (AXUIElement) -> Bool) -> [AXUIElement] {
        var found: [AXUIElement] = []
        walk(root, depth: 0, maxDepth: maxDepth) { element, depth in
            if depth > 0, match(element) { found.append(element); return false }
            return true
        }
        return found
    }

    /// Depth-first, capped. `visit` returns whether to descend into the element.
    private static func walk(_ element: AXUIElement, depth: Int, maxDepth: Int,
                             visit: (AXUIElement, Int) -> Bool) {
        guard visit(element, depth), depth < maxDepth else { return }
        for child in children(element) { walk(child, depth: depth + 1, maxDepth: maxDepth, visit: visit) }
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return "" }
        return value as? String ?? ""
    }

    private static func role(_ element: AXUIElement) -> String { string(element, kAXRoleAttribute) }
    private static func identifier(_ element: AXUIElement) -> String { string(element, kAXIdentifierAttribute) }

    private static func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}

/// Opens and closes the native Mission Control for the few hundred milliseconds the Spaces bar
/// is needed. Works even when its shortcuts and hot corners are disabled: the launcher app is a
/// toggle, the same one Launchpad-style docks call. Blocking; call off the main thread.
enum MissionControlDriver {
    static let launcherURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")

    static var isOpen: Bool { !MissionControlAX.bars().isEmpty }

    /// Fires the launcher (each launch toggles Mission Control).
    static func toggle() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: launcherURL, configuration: configuration, completionHandler: nil)
    }

    /// Older systems listened to this Dock notification; harmless where it is ignored.
    static func sendCoreDockAwake() {
        typealias Send = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void
        for path in ["/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
                     "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"] {
            guard let handle = dlopen(path, RTLD_LAZY), let symbol = dlsym(handle, "CoreDockSendNotification") else { continue }
            unsafeBitCast(symbol, to: Send.self)("com.apple.expose.awake" as CFString, nil)
            return
        }
    }

    /// Escape through the HID tap, stamped so AltSpace's own event taps let it pass.
    static func postEscape(tag: Int64) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: tag)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Polls `condition` every 30 ms until it holds or `timeout` passes.
    @discardableResult
    static func wait(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.03)
        } while Date() < deadline
        return condition()
    }

    /// Opens Mission Control unless it is already up. Returns the bars and whether we opened it.
    static func open(timeout: TimeInterval = 1.4) -> (bars: [MissionControlAX.DisplayBar], openedByUs: Bool) {
        var bars = MissionControlAX.bars()
        if !bars.isEmpty { return (bars, false) }
        toggle()
        var triedFallback = false
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
            bars = MissionControlAX.bars()
            // The Spaces bar is published a beat after the groups; wait for real buttons.
            if bars.contains(where: { $0.addButton != nil || !$0.desktops.isEmpty }) { return (bars, true) }
            if !triedFallback, Date() > deadline.addingTimeInterval(-timeout / 2) {
                triedFallback = true
                sendCoreDockAwake()
            }
        }
        return (bars, true)
    }

    /// Closes Mission Control we opened: a second toggle, then Escape if it is still up.
    @discardableResult
    static func close(escapeTag: Int64) -> String {
        guard isOpen else { return "already closed" }
        toggle()
        if wait(timeout: 0.7, until: { !isOpen }) { return "toggle" }
        postEscape(tag: escapeTag)
        if wait(timeout: 0.6, until: { !isOpen }) { return "escape" }
        return "still open"
    }
}
