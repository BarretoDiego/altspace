import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// A window as it was when the layout was saved. `isOnPrimaryDisplay` records whether the frame
/// belonged to the main display, so a restore on a different monitor arrangement can tell which
/// entries were meant to stay on the primary screen.
struct WindowLayoutEntry: Codable, Equatable {
    var spaceKey: String
    var bundleID: String
    var title: String
    var frame: CGRect
    var isOnPrimaryDisplay: Bool
}

struct WindowLayout: Codable, Equatable {
    var version = 1
    var name: String
    var savedAt: Date
    var entries: [WindowLayoutEntry]
}

/// Implemented by `WindowMover` when it lands. Keeping the protocol here means `Layouts` and
/// `AppRules` can move windows across Spaces without depending on a file another agent owns.
protocol SpaceMoving {
    /// Returns true when the WindowServer accepted the move.
    @discardableResult
    func move(windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Bool
}

/// Fallback used while `WindowMover` does not exist: it cannot cross Spaces, so callers apply
/// geometry only and the report says the window stayed where it was.
struct CurrentSpaceOnlyMover: SpaceMoving {
    @discardableResult
    func move(windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Bool { false }
}

/// Bridges the real `WindowMover` (Result-returning, possibly slow on its drag path) to the small
/// `SpaceMoving` protocol these features use. Keeping the protocol means a test can inject a fake
/// and the features do not depend on private WindowServer details.
struct WindowMoverAdapter: SpaceMoving {
    @discardableResult
    func move(windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Bool {
        if case .success = WindowMover.move(windowID, to: spaceID, displayUUID: displayUUID) {
            return true
        }
        return false
    }
}

enum LayoutError: Error, LocalizedError, Equatable {
    case accessibilityNotGranted
    case layoutNotFound(String)
    case invalidLayout(String)
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted:
            return "AltSpace needs Accessibility to move and resize windows. Grant it in System Settings › Privacy & Security › Accessibility, then try again."
        case .layoutNotFound(let name):
            return "There is no saved layout named “\(name)”."
        case .invalidLayout(let name):
            return "The layout “\(name)” is unreadable. Save it again to replace it."
        case .cannotWrite(let reason):
            return "Could not write the layout: \(reason)"
        }
    }
}

struct RestoreIssue: Equatable {
    var spaceKey: String
    var bundleID: String
    var title: String
    var reason: String
}

struct RestoreReport: Equatable {
    /// Windows whose position/size the Accessibility API accepted.
    var applied: Int
    /// Windows handed to a `SpaceMoving` implementation successfully.
    var movedToSpace: Int
    /// Windows restored inside the Space they were already on (no mover available).
    var repositionedOnly: Int
    var issues: [RestoreIssue]

    var summary: String {
        var parts = ["Restored \(applied) window(s)"]
        if movedToSpace > 0 { parts.append("\(movedToSpace) moved to their Space") }
        if repositionedOnly > 0 { parts.append("\(repositionedOnly) stayed in the current Space") }
        if !issues.isEmpty { parts.append("\(issues.count) issue(s)") }
        return parts.joined(separator: ", ") + "."
    }
}

/// A candidate window read back through Accessibility, paired with the WindowServer id only when
/// a cross-Space move is required.
struct LayoutCandidate: Equatable {
    var title: String
    var frame: CGRect
    var windowID: CGWindowID?
}

/// Saves and restores window frames per Space. Matching is always bundle id + window title (frame
/// is the tie-breaker); CGWindowIDs are never persisted because they change with every launch.
final class Layouts {
    static let shared = Layouts()

    let directory: URL

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AltSpace", isDirectory: true)
    }

    init(directory: URL = Layouts.defaultDirectory) {
        self.directory = directory
    }

    // MARK: - Save

    /// Snapshot every visible window of every Space into `layouts/<name>.json`. Returns the count.
    /// Reads the WindowServer, so call it off the main thread.
    @discardableResult
    func save(name: String) throws -> Int {
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map)
        let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        let primary = CGDisplayBounds(CGMainDisplayID())

        var entries: [WindowLayoutEntry] = []
        for window in windows {
            guard let spaceID = window.spaceIDs.first,
                  let space = spacesByID[spaceID],
                  let bundleID = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
            else { continue }
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            entries.append(WindowLayoutEntry(spaceKey: space.key,
                                             bundleID: bundleID,
                                             title: window.title,
                                             frame: window.frame,
                                             isOnPrimaryDisplay: primary.contains(center)))
        }
        entries.sort {
            ($0.spaceKey, $0.bundleID, $0.title) < ($1.spaceKey, $1.bundleID, $1.title)
        }

        let layout = WindowLayout(name: name, savedAt: Date(), entries: entries)
        try write(layout)
        return entries.count
    }

    // MARK: - Restore

    /// Applies a saved layout through Accessibility and, with the default `WindowMoverAdapter`,
    /// hands windows that belong to another Space to `WindowMover` (blocking, possibly seconds per
    /// window). Call it off the main thread. Throws `.accessibilityNotGranted` before doing
    /// anything when the process is not trusted.
    func restore(name: String, mover: SpaceMoving? = WindowMoverAdapter()) throws -> RestoreReport {
        guard AXIsProcessTrusted() else { throw LayoutError.accessibilityNotGranted }
        let layout = try load(name: name)
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map)
        let spacesByKey = Dictionary(uniqueKeysWithValues: spaces.map { ($0.key, $0) })
        let currentByDisplay = Dictionary(uniqueKeysWithValues: CGS.shared.displays().map { ($0.uuid, $0.currentSpaceID) })
        var axCache: [pid_t: [AXUIElement]] = [:]
        var report = RestoreReport(applied: 0, movedToSpace: 0, repositionedOnly: 0, issues: [])

        for entry in layout.entries {
            guard let target = spacesByKey[entry.spaceKey] else {
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title, reason: "that Space no longer exists"))
                continue
            }
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID).first else {
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title, reason: "the app is not running"))
                continue
            }

            let pid = app.processIdentifier
            let elements: [AXUIElement]
            if let cached = axCache[pid] {
                elements = cached
            } else {
                let read = axWindows(pid: pid)
                axCache[pid] = read
                elements = read
            }
            guard !elements.isEmpty else {
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title, reason: "the app exposes no windows to Accessibility"))
                continue
            }

            // The WindowServer records are used only to obtain a CGWindowID for SpaceMoving.
            // Picking the window itself is title/frame based, exactly as the saved entry is.
            let serverWindows = windows.filter { $0.pid == pid }
            let serverCandidates = serverWindows.map {
                LayoutCandidate(title: $0.title, frame: $0.frame, windowID: $0.id)
            }
            var candidates: [LayoutCandidate] = []
            for element in elements {
                let title = axTitle(element)
                let frame = axFrame(element) ?? .zero
                let probe = WindowLayoutEntry(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                              title: title, frame: frame, isOnPrimaryDisplay: true)
                let windowID = Self.bestMatch(for: probe, among: serverCandidates).map { serverWindows[$0].id }
                candidates.append(LayoutCandidate(title: title, frame: frame, windowID: windowID))
            }

            guard let index = Self.bestMatch(for: entry, among: candidates) else {
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title, reason: "no window with that title is open"))
                continue
            }

            let element = elements[index]
            let frame = Self.sanitized(entry.frame)
            if setFrame(frame, on: element) {
                report.applied += 1
            } else {
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title, reason: "Accessibility refused the new frame"))
            }

            let alreadyOnTarget = candidates[index].windowID.flatMap { id in
                windows.first { $0.id == id }?.spaceIDs.contains(target.id)
            } ?? false
            guard !alreadyOnTarget, currentByDisplay[target.displayUUID] != target.id else { continue }

            guard let mover, let windowID = candidates[index].windowID else {
                report.repositionedOnly += 1
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title,
                                                  reason: "no window mover available, so only the frame was restored"))
                continue
            }
            if mover.move(windowID: windowID, to: target.id, displayUUID: target.displayUUID) {
                report.movedToSpace += 1
            } else {
                report.repositionedOnly += 1
                report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                                  title: entry.title,
                                                  reason: "the WindowServer refused the move; only the frame was restored"))
            }
        }

        return report
    }

    // MARK: - Library

    func list() -> [String] {
        layouts().map(\.name)
    }

    func layouts() -> [WindowLayout] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let decoded = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> WindowLayout? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                guard let layout = try? decoder.decode(WindowLayout.self, from: data) else { return nil }
                return layout
            }
        return decoded.sorted { $0.savedAt > $1.savedAt }
    }

    func delete(name: String) throws {
        let url = layoutURL(name: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LayoutError.layoutNotFound(name)
        }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - Matching (internal, covered by selfCheck)

    /// Exact title, then a looser contains match, then nearest frame for untitled windows.
    /// Every path breaks ties by frame distance, which is what makes duplicate titles safe.
    static func bestMatch(for entry: WindowLayoutEntry, among candidates: [LayoutCandidate]) -> Int? {
        guard !candidates.isEmpty else { return nil }
        let wanted = normalized(entry.title)
        if !wanted.isEmpty {
            let exact = candidates.indices.filter { normalized(candidates[$0].title) == wanted }
            if let index = nearest(entry.frame, exact, candidates) { return index }
            let loose = candidates.indices.filter {
                let title = normalized(candidates[$0].title)
                return !title.isEmpty && (title.contains(wanted) || wanted.contains(title))
            }
            if let index = nearest(entry.frame, loose, candidates) { return index }
            // Single-window app whose title changed (a renamed document): there is no ambiguity.
            return candidates.count == 1 ? 0 : nil
        }
        return nearest(entry.frame, Array(candidates.indices), candidates, maxDistance: 600)
    }

    static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.origin.x - b.origin.x) + abs(a.origin.y - b.origin.y)
            + abs(a.width - b.width) + abs(a.height - b.height)
    }

    private static func nearest(_ frame: CGRect, _ indices: [Int], _ candidates: [LayoutCandidate],
                                maxDistance: CGFloat = .greatestFiniteMagnitude) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for index in indices {
            let value = distance(frame, candidates[index].frame)
            guard value <= maxDistance else { continue }
            if best == nil || value < best!.distance { best = (index, value) }
        }
        return best?.index
    }

    static func normalized(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    // MARK: - Frames

    /// Saved frames can point at a monitor that is gone. Anything that no longer shows at least a
    /// readable strip of itself is centred on the primary display instead of being applied
    /// off-screen (which would make the window impossible to reach).
    static func sanitized(_ frame: CGRect) -> CGRect {
        let screens = visibleDisplays()
        guard !screens.isEmpty else { return frame }
        let visible = screens.contains { screen in
            let overlap = screen.intersection(frame)
            return !overlap.isNull && overlap.width >= 80 && overlap.height >= 40
        }
        if visible { return frame }
        let main = CGDisplayBounds(CGMainDisplayID())
        let size = CGSize(width: min(max(frame.width, 200), main.width),
                          height: min(max(frame.height, 120), main.height))
        return CGRect(x: main.midX - size.width / 2,
                      y: main.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func visibleDisplays() -> [CGRect] {
        var count: UInt32 = 0
        if CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            if CGGetActiveDisplayList(count, &ids, &count) == .success {
                return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
            }
        }
        // Some non-GUI contexts (selfCheck, a daemon) report no active list; the main display
        // still has usable bounds and is a better answer than "no screen at all".
        let main = CGDisplayBounds(CGMainDisplayID())
        return main.width > 0 && main.height > 0 ? [main] : []
    }

    // MARK: - Accessibility

    private func axWindows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }

    private func axTitle(_ element: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value) == .success,
              let title = value as? String else { return "" }
        return title
    }

    private func axFrame(_ element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionValue = positionRef, CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue = sizeRef, CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    private func setFrame(_ frame: CGRect, on element: AXUIElement) -> Bool {
        var position = frame.origin
        var size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else { return false }

        let positionResult = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
        let sizeResult = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        if positionResult == .success && sizeResult == .success { return true }

        // Some apps only accept a size change before the position change.
        let sizeRetry = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        let positionRetry = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
        return sizeRetry == .success && positionRetry == .success
    }

    // MARK: - Persistence (internal for selfCheck)

    func layoutURL(name: String) -> URL {
        directory.appendingPathComponent(Self.slug(name)).appendingPathExtension("json")
    }

    func write(_ layout: WindowLayout) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(layout)
            try data.write(to: layoutURL(name: layout.name), options: .atomic)
        } catch {
            throw LayoutError.cannotWrite(error.localizedDescription)
        }
    }

    func load(name: String) throws -> WindowLayout {
        let url = layoutURL(name: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LayoutError.layoutNotFound(name)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw LayoutError.invalidLayout(name)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let layout = try? decoder.decode(WindowLayout.self, from: data) else {
            throw LayoutError.invalidLayout(name)
        }
        return layout
    }

    // MARK: - Helpers

    private static func slug(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let scalars = name.lowercased().unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let raw = String(scalars).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "-")
        return raw.isEmpty ? "layout" : raw
    }

    // MARK: - Self check

    static func selfCheck() -> [String] {
        var problems: [String] = []
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-selfcheck-layouts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let layouts = Layouts(directory: directory)

        let entries = [
            WindowLayoutEntry(spaceKey: "D#1", bundleID: "com.apple.Safari", title: "Docs",
                              frame: CGRect(x: 10, y: 20, width: 800, height: 600), isOnPrimaryDisplay: true),
            WindowLayoutEntry(spaceKey: "D#2", bundleID: "com.example.Editor", title: "main.swift",
                              frame: CGRect(x: 900, y: 0, width: 500, height: 400), isOnPrimaryDisplay: false),
        ]
        let layout = WindowLayout(name: "Self check", savedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                  entries: entries)
        do {
            try layouts.write(layout)
            let loaded = try layouts.load(name: "Self check")
            if loaded.entries != entries { problems.append("layout entries did not round-trip") }
            if loaded.name != "Self check" { problems.append("layout name did not round-trip") }
            if loaded.savedAt != layout.savedAt { problems.append("layout date did not round-trip") }
            let data = try Data(contentsOf: layouts.layoutURL(name: "Self check"))
            if (try? JSONSerialization.jsonObject(with: data)) == nil {
                problems.append("layout file is not valid JSON")
            }
            if !layouts.list().contains("Self check") {
                problems.append("a saved layout is missing from list()")
            }
        } catch {
            problems.append("layout write/read failed: \(error.localizedDescription)")
        }

        let candidates = [
            LayoutCandidate(title: "Docs", frame: CGRect(x: 0, y: 0, width: 100, height: 100), windowID: 7),
            LayoutCandidate(title: "docs", frame: CGRect(x: 500, y: 500, width: 100, height: 100), windowID: 8),
            LayoutCandidate(title: "", frame: CGRect(x: 900, y: 0, width: 500, height: 400), windowID: 9),
        ]
        if Layouts.bestMatch(for: entries[0], among: candidates) != 0 {
            problems.append("title matching picked the wrong duplicate")
        }
        let untitled = WindowLayoutEntry(spaceKey: "D#2", bundleID: "com.example.Editor", title: "",
                                         frame: CGRect(x: 900, y: 0, width: 500, height: 400),
                                         isOnPrimaryDisplay: false)
        if Layouts.bestMatch(for: untitled, among: candidates) != 2 {
            problems.append("untitled windows are not matched by proximity")
        }
        let missing = WindowLayoutEntry(spaceKey: "D#1", bundleID: "x", title: "No such window",
                                        frame: .zero, isOnPrimaryDisplay: true)
        if Layouts.bestMatch(for: missing, among: candidates) != nil {
            problems.append("a window that is not open was matched anyway")
        }

        let offScreen = CGRect(x: 50_000, y: 50_000, width: 400, height: 300)
        if Layouts.sanitized(offScreen) == offScreen {
            problems.append("an off-screen frame was not clamped")
        }

        try? Data("not a layout".utf8).write(to: layouts.layoutURL(name: "Broken"))
        if (try? layouts.load(name: "Broken")) != nil {
            problems.append("a corrupt layout decoded instead of reporting invalidLayout")
        }
        if layouts.list().contains("Broken") {
            problems.append("a corrupt layout leaked into list()")
        }

        return problems
    }
}
