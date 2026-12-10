// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// A window as it was when the layout was saved. `isOnPrimaryDisplay` records whether the frame
/// belonged to the main display, so a restore on a different monitor arrangement can tell which
/// entries were meant to stay on the primary screen.
struct WindowLayoutEntry: Codable, Equatable {
    /// `SpaceRef.key` at save time: "space:<uuid>" (persistent) or, in files written by earlier
    /// builds, the positional "display#n" key.
    var spaceKey: String
    var bundleID: String
    var title: String
    var frame: CGRect
    var isOnPrimaryDisplay: Bool
    /// The Space's positional key ("display#n") at save time, so a Space whose uuid is gone
    /// (Spaces recreated after a reset) can still be found by display + position.
    var positionKey: String? = nil
}

struct WindowLayout: Codable, Equatable {
    var version = 1
    var name: String
    var savedAt: Date
    var entries: [WindowLayoutEntry]
}

/// Implemented by `WindowMover`. Keeping the protocol here means `Layouts` can move windows
/// across Spaces without depending on `WindowMover` directly (and tests can pass a fake).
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
    /// False for automatic restores (launch, display change, wake): only the silent strategies
    /// are allowed (process assignment, or a display hop onto an already visible Space). Never
    /// take over the cursor or flip Spaces while the person is working.
    var interactive = true

    @discardableResult
    func move(windowID: CGWindowID, to spaceID: CGSSpaceID, displayUUID: String) -> Bool {
        switch WindowMover.move(windowID, to: spaceID, displayUUID: displayUUID,
                                options: interactive ? .default : .silent) {
        case .success: return true
        case .failure(let error): return error.isBenign
        }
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
            return String(localized: "AltSpace needs Accessibility to move and resize windows. Grant it in System Settings › Privacy & Security › Accessibility, then try again.")
        case .layoutNotFound(let name):
            return String(localized: "There is no saved layout named “\(name)”.")
        case .invalidLayout(let name):
            return String(localized: "The layout “\(name)” is unreadable. Save it again to replace it.")
        case .cannotWrite(let reason):
            return String(localized: "Could not write the layout: \(reason)")
        }
    }
}

struct RestoreIssue: Equatable {
    var spaceKey: String
    var bundleID: String
    var title: String
    var reason: String
    /// Expected outcomes (app not running yet, Space removed since the save) are not failures.
    var expected = false
}

struct RestoreReport: Equatable {
    /// Windows whose position/size the Accessibility API accepted (or that were already there).
    var applied: Int
    /// Windows handed to a `SpaceMoving` implementation successfully.
    var movedToSpace: Int
    /// Windows restored inside the Space they were already on (the move was refused or skipped).
    var repositionedOnly: Int
    var issues: [RestoreIssue]

    var skipped: Int { issues.filter(\.expected).count }
    var failures: [RestoreIssue] { issues.filter { !$0.expected } }

    var summary: String {
        var parts = [String(localized: "Restored \(applied) windows")]
        if movedToSpace > 0 { parts.append(String(localized: "\(movedToSpace) moved to their Space")) }
        if repositionedOnly > 0 { parts.append(String(localized: "\(repositionedOnly) stayed in the current Space")) }
        if skipped > 0 { parts.append(String(localized: "\(skipped) skipped (app not running / Space gone)")) }
        if !failures.isEmpty { parts.append(String(localized: "\(failures.count) issues")) }
        return parts.joined(separator: ", ") + "."
    }

    /// One line per issue, for the log (English, like every log line).
    var details: [String] {
        issues.map { "\($0.expected ? "skip" : "issue") \($0.bundleID) “\($0.title)” @\($0.spaceKey.suffix(6)): \($0.reason)" }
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
                                             isOnPrimaryDisplay: primary.contains(center),
                                             positionKey: space.legacyKey))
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
    func restore(name: String, mover: SpaceMoving? = WindowMoverAdapter(), dryRun: Bool = false) throws -> RestoreReport {
        guard AXIsProcessTrusted() else { throw LayoutError.accessibilityNotGranted }
        let layout = try load(name: name)
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map)
        var axCache: [pid_t: [AXUIElement]] = [:]
        /// Live windows already claimed by an earlier entry: two saved entries with the same title
        /// ("New Tab" ×2) must land on two different windows, not move one window twice.
        var claimedServer = Set<CGWindowID>()
        var claimedAX = Set<String>()
        var report = RestoreReport(applied: 0, movedToSpace: 0, repositionedOnly: 0, issues: [])

        func issue(_ entry: WindowLayoutEntry, _ reason: String, expected: Bool = false) {
            report.issues.append(RestoreIssue(spaceKey: entry.spaceKey, bundleID: entry.bundleID,
                                              title: entry.title, reason: reason, expected: expected))
        }

        for entry in layout.entries {
            guard let target = Self.resolveSpace(for: entry, in: spaces) else {
                issue(entry, "that Space no longer exists", expected: true)
                continue
            }
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID).first else {
                issue(entry, "the app is not running", expected: true)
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

            // The WindowServer sees windows on every Space; Accessibility often only those of the
            // visible Spaces. Match against the server list first (it is the truth for "is it open"),
            // then find its AX element for the frame.
            let serverWindows = windows.filter { $0.pid == pid && !claimedServer.contains($0.id) }
            let serverCandidates = serverWindows.map { LayoutCandidate(title: $0.title, frame: $0.frame, windowID: $0.id) }
            let allowSingle = windows.filter { $0.pid == pid }.count == 1
            guard let serverIndex = Self.bestMatch(for: entry, among: serverCandidates, allowSingleFallback: allowSingle) else {
                issue(entry, serverWindows.isEmpty && windows.contains(where: { $0.pid == pid })
                      ? "matched windows already taken by other entries" : "no window with that title is open")
                continue
            }
            let live = serverWindows[serverIndex]
            claimedServer.insert(live.id)
            // These moves are AltSpace's, not the person's: an active environment must not read
            // them as "the person moved this window" (offer to update, or put it back).
            if !dryRun { EnvironmentEnforcer.shared.noteOwnWrite(live.id) }

            var element: AXUIElement?
            for (index, candidate) in elements.enumerated() where !claimedAX.contains("\(pid):\(index)") {
                var wid: CGWindowID = 0
                if _AXUIElementGetWindow(candidate, &wid) == .success, wid == live.id {
                    element = candidate
                    claimedAX.insert("\(pid):\(index)")
                    break
                }
            }

            let frame = Self.sanitized(entry.frame)
            if Self.distance(frame, live.frame) < 2 {
                report.applied += 1                      // already where it belongs
            } else if let element {
                if dryRun || setFrame(frame, on: element) {
                    report.applied += 1
                } else {
                    issue(entry, "Accessibility refused the new frame")
                }
            } else {
                issue(entry, "the window is open but not reachable through Accessibility (other Space); frame left as is")
            }

            guard !live.spaceIDs.contains(target.id) else { continue }
            guard let mover else {
                report.repositionedOnly += 1
                issue(entry, "no window mover available, so only the frame was restored")
                continue
            }
            if dryRun {
                let plan = (try? WindowMover.plan(windowID: live.id, to: target.id, displayUUID: target.displayUUID).get())
                issue(entry, "would move to its Space via \(plan.map { "\($0)" } ?? "nothing (refused)")", expected: true)
                continue
            }
            EnvironmentEnforcer.shared.noteOwnWrite(live.id)
            if mover.move(windowID: live.id, to: target.id, displayUUID: target.displayUUID) {
                report.movedToSpace += 1
            } else {
                report.repositionedOnly += 1
                issue(entry, "the window could not be moved to its Space without disturbing the person (several windows of the app share it); only the frame was restored")
            }
        }

        return report
    }

    /// The live Space an entry belongs to: its persistent key first, then the positional key
    /// (files from earlier builds stored "display#n" as `spaceKey`; newer ones keep it in
    /// `positionKey` for Spaces whose uuid no longer exists).
    static func resolveSpace(for entry: WindowLayoutEntry, in spaces: [SpaceRef]) -> SpaceRef? {
        if let space = spaces.first(where: { $0.key == entry.spaceKey }) { return space }
        if let space = spaces.first(where: { $0.legacyKey == entry.spaceKey }) { return space }
        guard let position = entry.positionKey else { return nil }
        return spaces.first { $0.legacyKey == position }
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
    static func bestMatch(for entry: WindowLayoutEntry, among candidates: [LayoutCandidate],
                          allowSingleFallback: Bool = true) -> Int? {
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
            return allowSingleFallback && candidates.count == 1 ? 0 : nil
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
        let missing = WindowLayoutEntry(spaceKey: "D#1", bundleID: "x", title: "No such window",  // l10n-ignore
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

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError
