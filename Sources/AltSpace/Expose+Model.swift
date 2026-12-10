// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import ApplicationServices
import Observation
import SwiftUI

// MARK: - Mode

/// What Exposé shows.
enum ExposeMode: Equatable {
    /// App Exposé: every window of one app (the frontmost when nil), on every Space and display.
    case application(pid_t?)
    /// Mission-Control-style spread of the windows on the current Space of each display.
    case currentSpace
    /// Every window everywhere, grouped by Space.
    case allWindows

    /// Same kind of mode, ignoring which app.
    func sameKind(as other: ExposeMode) -> Bool {
        switch (self, other) {
        case (.application, .application), (.currentSpace, .currentSpace), (.allWindows, .allWindows): return true
        default: return false
        }
    }

    /// The three views, in the order of the header's mode control and of ⌘1 / ⌘2 / ⌘3.
    static let switchable: [ExposeMode] = [.application(nil), .currentSpace, .allWindows]

    /// ⌘1 / ⌘2 / ⌘3 (virtual key codes 18, 19, 20) → the mode in that slot; nil for any other key.
    static func forCommandDigit(keyCode: UInt16) -> ExposeMode? {
        switch keyCode {
        case 18: return switchable[0]
        case 19: return switchable[1]
        case 20: return switchable[2]
        default: return nil
        }
    }

    /// The segment label in the header. "Active Desktops" says what `.currentSpace` really is: the
    /// current Space of EVERY display, not just this one.
    var switcherTitle: String {
        switch self {
        case .application: return String(localized: "This App")
        case .currentSpace: return String(localized: "Active Desktops")
        case .allWindows: return String(localized: "All Windows")
        }
    }

    var switcherShortcut: String {
        switch self {
        case .application: return "⌘1"
        case .currentSpace: return "⌘2"
        case .allWindows: return "⌘3"
        }
    }

    init?(debugName: String) {
        switch debugName.lowercased() {
        case "app", "application": self = .application(nil)
        case "space", "current", "currentspace": self = .currentSpace
        case "all", "allwindows": self = .allWindows
        default: return nil
        }
    }
}

// MARK: - Window record

/// One window as Exposé needs it: where it lives and whether it is really on screen.
struct ExposeWindow: Identifiable, Equatable {
    enum Shelf: Equatable { case minimized, hidden }

    let info: WindowInfo
    let displayUUID: String
    let space: SpaceRef?
    let isOnCurrentSpace: Bool
    /// Visible right now (current Space, not minimized, app not hidden): the entrance animation
    /// starts from its real frame.
    let isOnScreen: Bool
    let shelf: Shelf?
    /// "Desktop 3" or the custom name, only when the window is not on the current Space.
    let spaceLabel: String?

    var id: CGWindowID { info.id }
    var pid: pid_t { info.pid }
    var app: String { info.app }
    var title: String { info.title }
    var displayTitle: String { info.title.isEmpty ? info.app : info.title }

    /// The same window without its "Desktop 3" badge: while a display browses one Space, every tile
    /// on it comes from that Space and the title already names it.
    func withoutSpaceLabel() -> ExposeWindow {
        guard spaceLabel != nil else { return self }
        return ExposeWindow(info: info, displayUUID: displayUUID, space: space, isOnCurrentSpace: isOnCurrentSpace,
                            isOnScreen: isOnScreen, shelf: shelf, spaceLabel: nil)
    }
}

// MARK: - Snapshot

enum ExposeSnapshot {
    /// Every window the mode wants, already resolved to a display and a Space. Main thread.
    /// - Parameter browsing: Spaces some display is browsing from its chips. `.currentSpace` keeps
    ///   their windows too (the other modes already have every Space); they are not on screen, so
    ///   their tiles show the cached capture or the ghost, like `.allWindows` does.
    static func collect(mode: ExposeMode, pid: pid_t?, browsing: Set<CGSSpaceID> = []) -> [ExposeWindow] {
        let model = SpacesModel.shared
        let spaces = model.spaces
        let currentByDisplay = Dictionary(uniqueKeysWithValues: model.displays.map { ($0.uuid, $0.currentSpaceID) })
        let currentIDs = Set(currentByDisplay.values)
        let onScreen = onScreenWindowIDs()
        let minimized = ExposeAX.minimizedCache
        let hiddenPIDs = Set(NSWorkspace.shared.runningApplications.filter(\.isHidden).map(\.processIdentifier))
        let fallbackDisplay = model.displays.first?.uuid ?? ""

        var infos = model.windows
        // Minimized windows can be missing from every Space's list; AX found them, add them back.
        let known = Set(infos.map(\.id))
        let missing = minimized.keys.filter { !known.contains($0) }
        if !missing.isEmpty { infos += describe(Array(missing)) }

        var out: [ExposeWindow] = []
        for info in infos {
            if let pid, info.pid != pid { continue }
            let target = CGS.targetSpace(for: info, spaces: spaces)
            let displayUUID = target?.displayUUID
                ?? CGS.shared.display(containing: info.frame)?.uuid
                ?? fallbackDisplay
            let isCurrent = target.map { currentIDs.contains($0.id) } ?? false
            let isHidden = hiddenPIDs.contains(info.pid)
            let isMinimized = minimized[info.id] != nil || (isCurrent && !isHidden && !onScreen.contains(info.id))
            let shelf: ExposeWindow.Shelf? = isHidden ? .hidden : (isMinimized ? .minimized : nil)

            switch mode {
            case .currentSpace:
                // Minimized windows have no Space of their own; show them on the shelf anyway.
                guard isCurrent || target == nil || target.map({ browsing.contains($0.id) }) == true else { continue }
            case .application, .allWindows:
                break
            }
            let label: String? = (isCurrent || target == nil) ? nil : target.map { Store.shared.name(for: $0) }
            out.append(ExposeWindow(info: info, displayUUID: displayUUID, space: target,
                                    isOnCurrentSpace: isCurrent,
                                    isOnScreen: isCurrent && shelf == nil && onScreen.contains(info.id),
                                    shelf: shelf, spaceLabel: label))
        }
        return out
    }

    /// Ids of the layer-0 windows the WindowServer is drawing right now.
    static func onScreenWindowIDs() -> Set<CGWindowID> {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var ids = Set<CGWindowID>()
        for window in raw where (window[kCGWindowLayer as String] as? Int) == 0 {
            if let wid = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value { ids.insert(wid) }
        }
        return ids
    }

    /// Front-to-back pids of on-screen windows: a cheap proxy for "recently used".
    static func zOrderPIDs() -> [pid_t] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var seen = Set<pid_t>()
        var out: [pid_t] = []
        for window in raw where (window[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, !seen.contains(pid) else { continue }
            seen.insert(pid)
            out.append(pid)
        }
        return out
    }

    private static func describe(_ ids: [CGWindowID]) -> [WindowInfo] {
        let array = ids.map { NSNumber(value: $0) } as CFArray
        let raw = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] ?? []
        return raw.compactMap { window in
            guard let wid = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return WindowInfo(id: wid, pid: pid,
                              app: window[kCGWindowOwnerName as String] as? String ?? "?",
                              title: window[kCGWindowName as String] as? String ?? "",
                              frame: frame, spaceIDs: [])
        }
    }
}

// MARK: - Recent apps

/// Most-recently-activated apps, newest first. Seeded from the window stacking order.
final class ExposeRecency {
    static let shared = ExposeRecency()
    private(set) var order: [pid_t] = []
    private var observer: NSObjectProtocol?

    private init() {
        order = ExposeSnapshot.zOrderPIDs()
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.touch(app.processIdentifier)
        }
    }

    func touch(_ pid: pid_t) {
        guard pid != ProcessInfo.processInfo.processIdentifier else { return }
        order.removeAll { $0 == pid }
        order.insert(pid, at: 0)
        if order.count > 64 { order.removeLast(order.count - 64) }
    }

    /// `pids` sorted by recency; unknown ones keep their relative order at the end.
    func sorted(_ pids: [pid_t]) -> [pid_t] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return pids.enumerated().sorted { a, b in
            let ra = rank[a.element] ?? Int.max, rb = rank[b.element] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    /// The app App Exposé should show when none was given: the frontmost one, never ourselves.
    func frontmostPID() -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != me { return front }
        return order.first { $0 != me }
    }
}

// MARK: - Accessibility

/// Close, minimize, restore and the minimized-window scan. All AX calls are bounded by a short
/// messaging timeout so a hung app cannot freeze Exposé.
enum ExposeAX {
    /// Minimized window ids → pid, from the last background scan. Main thread only.
    private(set) static var minimizedCache: [CGWindowID: pid_t] = [:]
    private static let queue = DispatchQueue(label: "app.altspace.expose.ax", qos: .userInitiated)

    /// Rescans every regular app off the main thread; calls back on main with whether it changed.
    static func refreshMinimized(completion: @escaping (Bool) -> Void) {
        let pids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map(\.processIdentifier)
        queue.async {
            var found: [CGWindowID: pid_t] = [:]
            for pid in pids {
                for (wid, element) in windows(of: pid) {
                    var value: CFTypeRef?
                    if AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value) == .success,
                       (value as? Bool) == true {
                        found[wid] = pid
                    }
                }
            }
            DispatchQueue.main.async {
                let changed = found != minimizedCache
                minimizedCache = found
                completion(changed)
            }
        }
    }

    /// Presses the window's close button. Off the main thread; result on main.
    /// Through `SwitcherAX`, which also reaches windows on Spaces that are not on screen (a browsed
    /// desktop's tiles): `kAXWindows` lists only the visible Spaces' windows.
    static func close(_ window: WindowInfo, completion: @escaping (Bool) -> Void) {
        SwitcherAX.shared.perform(.close, windowID: window.id, pid: window.pid, completion: completion)
    }

    static func setMinimized(_ window: WindowInfo, _ minimized: Bool, completion: @escaping (Bool) -> Void) {
        SwitcherAX.shared.perform(minimized ? .minimize : .unminimize, windowID: window.id, pid: window.pid) { ok in
            if ok {
                if minimized { minimizedCache[window.id] = window.pid } else { minimizedCache[window.id] = nil }
            }
            completion(ok)
        }
    }

    private static func windows(of pid: pid_t) -> [(CGWindowID, AXUIElement)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list.compactMap { element in
            var wid: CGWindowID = 0
            guard ExposeAXGetWindow(element, &wid) == .success, wid != 0 else { return nil }
            return (wid, element)
        }
    }
}

@_silgen_name("_AXUIElementGetWindow")
private func ExposeAXGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

// MARK: - Thumbnails

/// Tiles read `Thumbnails.shared` (one cache for every surface: only real pictures of windows that
/// were on screen, nil otherwise → ghost tile). This is only the Space-bar preview's full-size
/// picture, captured while the window is on screen; a window on a hidden Space would come back as
/// a black slab, so it gets nil and the preview keeps the cached picture or the ghost.
enum ExposeCapture {
    private static let queue = DispatchQueue(label: "app.altspace.expose.preview", qos: .userInitiated)

    static func full(_ id: CGWindowID, completion: @escaping (CGImage?) -> Void) {
        queue.async {
            let image = Thumbnails.onScreenWindowIDs().contains(id) ? CGS.shared.captureLegacy(windowID: id) : nil
            DispatchQueue.main.async { completion(image) }
        }
    }
}
