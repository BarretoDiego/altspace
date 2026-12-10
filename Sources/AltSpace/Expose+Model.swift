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
}

// MARK: - Snapshot

enum ExposeSnapshot {
    /// Every window the mode wants, already resolved to a display and a Space. Main thread.
    static func collect(mode: ExposeMode, pid: pid_t?) -> [ExposeWindow] {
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
                guard isCurrent || target == nil else { continue }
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
    static func close(_ window: WindowInfo, completion: @escaping (Bool) -> Void) {
        queue.async {
            var ok = false
            if let element = element(for: window) {
                var button: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
                   let button, CFGetTypeID(button) == AXUIElementGetTypeID() {
                    ok = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
                }
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    static func setMinimized(_ window: WindowInfo, _ minimized: Bool, completion: @escaping (Bool) -> Void) {
        queue.async {
            var ok = false
            if let element = element(for: window) {
                ok = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString,
                                                  (minimized ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
            }
            DispatchQueue.main.async {
                if ok {
                    if minimized { minimizedCache[window.id] = window.pid } else { minimizedCache[window.id] = nil }
                }
                completion(ok)
            }
        }
    }

    private static func element(for window: WindowInfo) -> AXUIElement? {
        windows(of: window.pid).first { $0.0 == window.id }?.1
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

/// One tile's picture. Observable on its own so an arriving capture redraws one tile only.
@Observable
final class ExposeThumb {
    var image: CGImage?
    init(image: CGImage? = nil) { self.image = image }
}

/// Exposé's own capture cache: captures and downscales on a background queue (never on main),
/// keeps the last picture across opens so a warm open shows real content on the first frame.
final class ExposeThumbnails {
    static let shared = ExposeThumbnails()

    private var boxes: [CGWindowID: ExposeThumb] = [:]
    private var capturedAt: [CGWindowID: Date] = [:]
    private var inFlight: Set<CGWindowID> = []
    private let queue = DispatchQueue(label: "app.altspace.expose.thumbs", qos: .userInitiated)
    private let maxPixels: CGFloat = 960

    private init() {}

    /// Main thread. Seeds from the app-wide cache when we have nothing yet.
    func box(for id: CGWindowID) -> ExposeThumb {
        if let box = boxes[id] { return box }
        let box = ExposeThumb(image: Thumbnails.shared.image(for: id))
        boxes[id] = box
        return box
    }

    /// Captures `ids` (in order: put the on-screen ones first) unless captured in the last
    /// `maxAge` seconds. Each image is delivered on main as soon as it is ready.
    func refresh(_ ids: [CGWindowID], maxAge: TimeInterval = 1.0) {
        let now = Date()
        let wanted = ids.filter { id in
            !inFlight.contains(id) && (capturedAt[id].map { now.timeIntervalSince($0) > maxAge } ?? true)
        }
        guard !wanted.isEmpty else { return }
        wanted.forEach { inFlight.insert($0) }
        let limit = maxPixels
        queue.async { [weak self] in
            for id in wanted {
                let image = CGS.shared.captureLegacy(windowID: id).flatMap { Self.downscale($0, maxPixels: limit) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.inFlight.remove(id)
                    self.capturedAt[id] = Date()
                    guard let image else { return }
                    let box = self.box(for: id)
                    let first = box.image == nil
                    if first {
                        withAnimation(AppearanceStore.shared.motion.ease(0.18)) { box.image = image }
                    } else {
                        box.image = image
                    }
                }
            }
        }
    }

    /// Full-resolution capture for the Space-bar preview. Off main; result on main.
    func captureFull(_ id: CGWindowID, completion: @escaping (CGImage?) -> Void) {
        queue.async {
            let image = CGS.shared.captureLegacy(windowID: id)
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// Drop pictures of windows that no longer exist.
    func prune(keeping ids: Set<CGWindowID>) {
        for id in boxes.keys where !ids.contains(id) && !inFlight.contains(id) {
            boxes[id] = nil
            capturedAt[id] = nil
        }
    }

    private static func downscale(_ image: CGImage, maxPixels: CGFloat) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 2, h > 2 else { return nil }
        let scale = min(1, maxPixels / max(w, h))
        if scale >= 0.999 { return image }
        let size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage() ?? image
    }
}
