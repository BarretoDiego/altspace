// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics

// MARK: - Triggers, styles, settings

/// What a switcher session lists. One engine, three entry points.
enum SwitcherTrigger: String {
    /// ⌥Tab: every window, most recently used first, across every Space and display.
    case windows
    /// ⌘Tab: one tile per app, most recently used first; ↓ or ` expands the app into its windows.
    case apps
    /// ⌥`: the windows of the app in front.
    case sameApp

    /// The modifier a hold session waits for when the caller does not say which one it used.
    var defaultHoldFlags: CGEventFlags {
        switch self {
        case .windows, .sameApp: return .maskAlternate
        case .apps: return .maskCommand
        }
    }
}

/// How tiles are drawn. Persisted under `switcher.style`.
enum SwitcherStyle: String, CaseIterable, Identifiable {
    case thumbnails
    case icons
    case titles

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thumbnails: return String(localized: "Thumbnails")
        case .icons: return String(localized: "App icons")
        case .titles: return String(localized: "Title list")
        }
    }

    static let defaultsKey = "switcher.style"

    /// The style Settings shows and the switcher opens with.
    static var current: SwitcherStyle {
        get { SwitcherStyle(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .thumbnails }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// Which display the panel opens on. Persisted under `switcher.screen`.
enum SwitcherScreenChoice: String, CaseIterable, Identifiable {
    /// The display under the mouse pointer (default).
    case mouse
    /// The display holding the focused window.
    case active

    var id: String { rawValue }
    var title: String {
        self == .mouse ? String(localized: "Display with the pointer") : String(localized: "Display with the active window")
    }
}

/// Every switcher preference in one place, so Settings binds to the same keys the switcher reads.
enum SwitcherSettings {
    static let previewKey = "switcher.preview"
    static let screenKey = "switcher.screen"
    static let excludedKey = "switcher.excludedBundleIDs"
    static let showDelayKey = "switcher.showDelayMs"

    /// Ghost of the selected window at its real place on screen. Default on.
    static var preview: Bool {
        get { UserDefaults.standard.object(forKey: previewKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: previewKey) }
    }

    static var screen: SwitcherScreenChoice {
        get { SwitcherScreenChoice(rawValue: UserDefaults.standard.string(forKey: screenKey) ?? "") ?? .mouse }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: screenKey) }
    }

    /// Bundle identifiers whose windows never appear in the switcher.
    static var excludedBundleIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: excludedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: excludedKey) }
    }

    /// How long a held shortcut waits before painting the panel. A release inside this window
    /// switches without any flash. 110 ms by default, clamped to 0…400.
    static var showDelay: TimeInterval {
        let raw = UserDefaults.standard.object(forKey: showDelayKey) as? Double ?? 110
        return min(max(raw, 0), 400) / 1000
    }
}

// MARK: - Windows

/// A window as the switcher sees it: WindowServer facts plus the states that need AX.
struct SwitcherWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String?
    var title: String
    /// Global Quartz coordinates (top-left origin of the primary display).
    var frame: CGRect
    var spaceIDs: [CGSSpaceID]
    var isMinimized: Bool
    var isHidden: Bool
    var isFullscreen: Bool
    var isOnscreen: Bool
    /// Display the window mostly sits on.
    var displayUUID: String?
    /// Position in the WindowServer's front-to-back order when the snapshot was taken.
    var zIndex: Int

    var displayTitle: String { title.isEmpty ? appName : title }
}

/// One tile: a window, or (⌘Tab) an app with its windows.
struct SwitcherEntry: Identifiable, Equatable {
    enum Kind: Equatable { case window, app }

    let id: String
    let kind: Kind
    let pid: pid_t
    let appName: String
    let bundleID: String?
    /// Window entries: that window. App entries: every window of the app, most recent first.
    let windows: [SwitcherWindow]
    let badges: [SwitcherBadge]

    var window: SwitcherWindow? { windows.first }

    var title: String {
        switch kind {
        case .window: return window?.displayTitle ?? appName
        case .app: return appName
        }
    }

    /// Window entries put the app name second; app entries put the front window's title second.
    var subtitle: String {
        switch kind {
        case .window: return appName
        case .app:
            if windows.isEmpty { return String(localized: "No open windows") }
            return windows.count == 1 ? (window?.title ?? "") : String(localized: "\(windows.count) windows")
        }
    }

    static func == (lhs: SwitcherEntry, rhs: SwitcherEntry) -> Bool {
        lhs.id == rhs.id && lhs.windows == rhs.windows && lhs.badges == rhs.badges
    }
}

/// Small state markers drawn on a tile.
enum SwitcherBadge: Equatable, Hashable {
    case minimized
    case hidden
    case fullscreen
    case allSpaces
    case otherSpace(String)
    case otherDisplay(String)
    case windowCount(Int)

    var symbol: String {
        switch self {
        case .minimized: return "minus.circle.fill"
        case .hidden: return "eye.slash.circle.fill"
        case .fullscreen: return "arrow.up.left.and.arrow.down.right.circle.fill"
        case .allSpaces: return "star.circle.fill"
        case .otherSpace: return "square.stack.3d.up.fill"
        case .otherDisplay: return "display"
        case .windowCount: return ""
        }
    }

    var help: String {
        switch self {
        case .minimized: return String(localized: "Minimized")
        case .hidden: return String(localized: "App is hidden")
        case .fullscreen: return String(localized: "Full screen")
        case .allSpaces: return String(localized: "On every Space")
        case .otherSpace(let name): return name
        case .otherDisplay(let name): return name
        case .windowCount(let count): return String(localized: "\(count) windows")
        }
    }
}

// MARK: - Snapshot

/// Everything a session needs, read from the WindowServer in one pass on the main thread
/// (NSScreen is involved). Measured at a few milliseconds; AX facts are merged later, off main.
struct SwitcherSnapshot {
    var windows: [SwitcherWindow]
    var spaces: [SpaceRef]
    var displays: [DisplaySpaces]
    /// The window that has focus right now, if any.
    var frontWindowID: CGWindowID?
    var frontPID: pid_t?
    /// Running regular apps, for ⌘Tab tiles of apps without windows.
    var regularApps: [NSRunningApplication]

    private static let systemOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "Notification Center", "Spotlight",
        "SystemUIServer", "TextInputMenuAgent", "Wallpaper", "AirPlayUIAgent",
        "universalAccessAuthWarn", "Screenshot", "loginwindow", "AltSpace",
    ]
    /// Apps that keep invisible, untitled helper windows on layer 0.
    private static let quietOwners: Set<String> = ["Finder", "Safari", "Google Chrome"]

    static func capture() -> SwitcherSnapshot {
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let myPID = ProcessInfo.processInfo.processIdentifier
        let excluded = Set(SwitcherSettings.excludedBundleIDs)
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fullscreenSpaces = Set(spaces.filter(\.isFullscreen).map(\.id))

        let screens: [(uuid: String, bounds: CGRect)] = NSScreen.screens.compactMap { screen in
            guard let uuid = screen.displayUUID,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return (uuid, CGDisplayBounds(CGDirectDisplayID(truncating: number)))
        }
        func display(for rect: CGRect) -> String? {
            var best: (String, CGFloat)?
            for screen in screens {
                let overlap = screen.bounds.intersection(rect)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > (best?.1 ?? 0) { best = (screen.uuid, area) }
            }
            return best?.0 ?? screens.first?.uuid
        }

        var apps: [pid_t: NSRunningApplication?] = [:]
        func app(_ pid: pid_t) -> NSRunningApplication? {
            if let cached = apps[pid] { return cached }
            let found = NSRunningApplication(processIdentifier: pid)
            apps[pid] = found
            return found
        }

        var out: [SwitcherWindow] = []
        var frontWindowID: CGWindowID?
        for (z, info) in raw.enumerated() {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != myPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.width >= 50, frame.height >= 50
            else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard alpha > 0.01 else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
            guard !systemOwners.contains(owner) else { continue }
            let title = info[kCGWindowName as String] as? String ?? ""
            guard !(title.isEmpty && quietOwners.contains(owner)) else { continue }
            guard let spaceIDs = map[wid], !spaceIDs.isEmpty else { continue }
            guard let running = app(pid) else { continue }
            switch running.activationPolicy {
            case .regular: break
            case .accessory:
                // Menu-bar utilities: only their real, titled windows.
                guard !title.isEmpty, frame.width >= 200, frame.height >= 120 else { continue }
            default: continue
            }
            if let bundle = running.bundleIdentifier, excluded.contains(bundle) { continue }
            let onscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let window = SwitcherWindow(
                id: wid, pid: pid, appName: running.localizedName ?? owner,
                bundleID: running.bundleIdentifier, title: title, frame: frame,
                spaceIDs: spaceIDs, isMinimized: false, isHidden: running.isHidden,
                isFullscreen: spaceIDs.contains { fullscreenSpaces.contains($0) },
                isOnscreen: onscreen, displayUUID: display(for: frame), zIndex: z)
            if frontWindowID == nil, onscreen, pid == frontPID { frontWindowID = wid }
            out.append(window)
        }

        let regular = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != myPID
                && !excluded.contains($0.bundleIdentifier ?? "")
        }
        return SwitcherSnapshot(windows: out, spaces: spaces, displays: displays,
                                frontWindowID: frontWindowID, frontPID: frontPID, regularApps: regular)
    }

    func currentSpaceID(on displayUUID: String?) -> CGSSpaceID? {
        guard let displayUUID else { return nil }
        return displays.first { $0.uuid == displayUUID }?.currentSpaceID
    }

    /// The Space the window should be reached on: the one on its own display.
    func homeSpace(of window: SwitcherWindow) -> SpaceRef? {
        let candidates = spaces.filter { window.spaceIDs.contains($0.id) }
        return candidates.first { $0.displayUUID == window.displayUUID } ?? candidates.first
    }

    func isOnVisibleSpace(_ window: SwitcherWindow) -> Bool {
        let visible = Set(displays.map(\.currentSpaceID))
        return window.spaceIDs.contains { visible.contains($0) }
    }
}

// MARK: - Most recently used

/// Focus history for windows and apps. Seeded from the WindowServer's z-order at launch, then fed
/// by app activations and by our own commits. The switcher always refreshes the head with the
/// window that has focus when a session begins, so same-app focus changes are caught too.
final class SwitcherMRU {
    static let shared = SwitcherMRU()

    private(set) var windows: [CGWindowID] = []
    private(set) var apps: [pid_t] = []
    private let cap = 400
    private let probe = DispatchQueue(label: "app.altspace.switcher.mru", qos: .utility)
    private var observer: NSObjectProtocol?
    private var deactivationObserver: NSObjectProtocol?

    private init() {}

    func start() {
        guard observer == nil else { return }
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        windows = raw.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { apps = [front] }

        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return }
            let previous = self.windows.first
            self.touch(app: app.processIdentifier)
            // The new front window settles a beat after activation; read it off the main thread.
            let pid = app.processIdentifier
            self.probe.asyncAfter(deadline: .now() + 0.08) {
                let wid = Self.frontWindow(of: pid)
                DispatchQueue.main.async {
                    if let wid { self.touch(window: wid) }
                    // Keep the windows you just left warm, so the next ⌥Tab paints real pixels.
                    let warm = [previous, wid].compactMap { $0 }
                    if !warm.isEmpty { SwitcherThumbs.shared.request(warm) }
                }
            }
        }
        // Focus moving between windows of one app (⌘`, a click) activates nothing, so the app's
        // front window when it is left is the one that was really used last. Queued on the same
        // serial probe as the activation above, so the newly activated window still ends up first.
        deactivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return }
            let pid = app.processIdentifier
            self.probe.async {
                guard let wid = Self.frontWindow(of: pid) else { return }
                DispatchQueue.main.async { self.touch(window: wid) }
            }
        }
    }

    func touch(window: CGWindowID) {
        windows.removeAll { $0 == window }
        windows.insert(window, at: 0)
        if windows.count > cap { windows.removeLast(windows.count - cap) }
    }

    func touch(app: pid_t) {
        apps.removeAll { $0 == app }
        apps.insert(app, at: 0)
        if apps.count > 120 { apps.removeLast() }
    }

    /// Lower is more recent. Unknown windows rank after every known one, by z-order.
    func windowRanks() -> [CGWindowID: Int] {
        Dictionary(windows.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func appRanks() -> [pid_t: Int] {
        Dictionary(apps.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Front-most on-screen layer-0 window of a process. Thread-safe (CGWindowList only).
    static func frontWindow(of pid: pid_t) -> CGWindowID? {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in raw {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.width >= 50, frame.height >= 50
            else { continue }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        return nil
    }
}

// MARK: - Search

/// Fuzzy-ish matching: whole text, prefix, word prefix, substring, then subsequence.
/// Case and accents are ignored; the app name wins ties against the title (×1.02).
enum SwitcherSearch {
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    /// nil = no match. Higher is better.
    static func score(_ rawText: String, query: String) -> Double? {
        guard !query.isEmpty else { return 0 }
        let text = normalize(rawText)
        let compactText = text.replacingOccurrences(of: " ", with: "")
        if text == query || compactText == query { return 100 }
        if text.hasPrefix(query) || compactText.hasPrefix(query) { return 80 }
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(query) }) { return 65 }
        if text.contains(query) || compactText.contains(query) { return 45 }
        // Acronym-friendly subsequence: "vsc" → "Visual Studio Code". Tighter spans score higher.
        var start: String.Index?
        var index = compactText.startIndex
        var span = 0
        for char in query {
            guard let found = compactText[index...].firstIndex(of: char) else { return nil }
            if start == nil { start = found }
            index = compactText.index(after: found)
        }
        if let start { span = compactText.distance(from: start, to: index) }
        let tightness = Double(query.count) / Double(max(span, 1))
        return 15 + 15 * tightness
    }

    static func score(entry: SwitcherEntry, query: String) -> Double? {
        let q = normalize(query).replacingOccurrences(of: " ", with: "")
        guard !q.isEmpty else { return 0 }
        let app = score(entry.appName, query: q).map { $0 * 1.02 }
        let titles = entry.windows.compactMap { score($0.title, query: q) }
        let best = ([app].compactMap { $0 } + titles).max()
        return best
    }
}
