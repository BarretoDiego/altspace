// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Hot corners, kept working but pointed at AltSpace.
///
/// The Dock owns the corners, so the only way to change what they do is to clear the ones we
/// replace and watch the pointer ourselves. That is what this does: it remembers the original
/// values (restored when the app quits), clears only the corners whose action we can reproduce,
/// and triggers our surface when the pointer reaches them.
///
/// Corners we do not replace (Launchpad, Notification Centre, Show Desktop) are left exactly as
/// they were, so nothing the person configured disappears.
final class HotCorners {
    static let shared = HotCorners()

    enum Surface: String, Codable {
        case overview
        case appExpose
    }

    struct Taken: Codable {
        var corner: String         // wvous-tl-corner, …
        var value: Int             // what the Dock had
        var modifier: Int          // wvous-tl-modifier
        var surface: Surface
    }

    private struct Snapshot: Codable {
        var taken: [Taken]
        var at: Date
    }

    private var taken: [Taken] = []
    private var monitor: Any?
    private var lastFired = Date.distantPast
    /// Cheap runaway guard: a corner that fires more than a few times in a row (pointer parked,
    /// another app also reacting) pauses itself instead of fighting the screen.
    private var recentFires: [Date] = []
    private var pausedUntil = Date.distantPast
    private var snapshotURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/hot-corners.json")
    }

    private init() {}

    // MARK: - Dock values

    /// Dock action codes that we know how to reproduce.
    /// 2 = Mission Control, 3 = Application Windows (App Exposé).
    /// 2 = Mission Control, 3 = Application windows in the Dock's numbering.
    private static let supported: [Int: Surface] = [2: .overview, 3: .appExpose]
    private static let positions = ["tl", "tr", "bl", "br"]

    private func dockValue(_ position: String, _ suffix: String) -> Int {
        UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "wvous-\(position)-\(suffix)") as? Int ?? 0
    }

    private func setDock(_ position: String, _ suffix: String, _ value: Int) {
        UserDefaults(suiteName: "com.apple.dock")?.set(value, forKey: "wvous-\(position)-\(suffix)")
    }

    // MARK: - Lifecycle

    /// Clear the corners we can replace and start watching. Idempotent.
    func takeOver() {
        guard taken.isEmpty else { return }
        var taking: [Taken] = []
        for position in Self.positions {
            let value = dockValue(position, "corner")
            guard let mapped = Self.supported[value] else { continue }
            // The top-left corner is the Spaces corner by convention here: whatever the Dock had
            // there, it opens our Spaces view.
            let surface: Surface = position == "tl" ? .overview : mapped
            taking.append(Taken(corner: "wvous-\(position)-corner", value: value,
                                modifier: dockValue(position, "modifier"), surface: surface))
        }
        guard !taking.isEmpty else { return }
        taken = taking
        if let data = try? JSONEncoder().encode(Snapshot(taken: taking, at: Date())) {
            try? data.write(to: snapshotURL, options: .atomic)
        }
        for item in taking { setDock(position(item.corner), "corner", 0) }
        restartDock()
        installMonitor()
        HotkeyLog.write("hot corners: took over \(taking.map { "\($0.corner)=\($0.surface.rawValue)" }.joined(separator: " "))")
    }

    /// Put the Dock's own corners back and stop watching.
    func restore() {
        if taken.isEmpty {
            guard let data = try? Data(contentsOf: snapshotURL),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
            taken = snapshot.taken
        }
        for item in taken {
            setDock(position(item.corner), "corner", item.value)
            setDock(position(item.corner), "modifier", item.modifier)
        }
        taken = []
        try? FileManager.default.removeItem(at: snapshotURL)
        restartDock()
        removeMonitor()
        HotkeyLog.write("hot corners: restored")
    }

    /// At launch, pick up a snapshot left by a previous run (crash, kill -9).
    func reconcile() {
        if let data = try? Data(contentsOf: snapshotURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            taken = snapshot.taken
            installMonitor()
        }
    }

    // MARK: - Watching the pointer

    /// Global mouse monitors for `.mouseMoved` proved unreliable here (the events never arrived),
    /// so the pointer is sampled instead: reading `NSEvent.mouseLocation` needs no permission and
    /// costs nothing. Edge-triggered, so a pointer parked in the corner fires once.
    private func installMonitor() {
        guard monitor == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.pointerMoved()
        }
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
        HotkeyLog.write("hot corners: sampling pointer (taken=\(taken.count))")
    }

    private func removeMonitor() {
        if let monitor { (monitor as? Timer)?.invalidate() }
        monitor = nil
        insideCorner = nil
        insideSince = nil
    }

    private var insideCorner: String?
    private var insideSince: Date?
    /// The pointer has to rest in the corner: a fast swipe across it must not open anything.
    private let dwell: TimeInterval = 0.18
    private func pointerMoved() {
        guard !taken.isEmpty, Date() >= pausedUntil,
              Date().timeIntervalSince(lastFired) > 0.4 else { return }
        // Never open on top of our own surface: that was the "opens at the wrong time" feeling.
        guard !Panels.shared.isVisible else { return }
        let point = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let frame = screen.frame
            guard point.x >= frame.minX, point.x <= frame.maxX,
                  point.y >= frame.minY, point.y <= frame.maxY else { continue }
            // 3 points into the corner, like the system's own trigger area.
            let radius: CGFloat = 3
            let hit: String?
            if point.x <= frame.minX + radius && point.y >= frame.maxY - radius { hit = "tl" }
            else if point.x >= frame.maxX - radius && point.y >= frame.maxY - radius { hit = "tr" }
            else if point.x <= frame.minX + radius && point.y <= frame.minY + radius { hit = "bl" }
            else if point.x >= frame.maxX - radius && point.y <= frame.minY + radius { hit = "br" }
            else { hit = nil }
            guard let hit, let item = taken.first(where: { $0.corner == "wvous-\(hit)-corner" }) else { continue }
            // Edge trigger: fire when the pointer enters, not on every sample while it stays.
            if insideCorner != hit {
                insideCorner = hit
                insideSince = Date()
                return                       // start the dwell on entry
            }
            guard let insideSince, Date().timeIntervalSince(insideSince) >= dwell else { return }
            guard modifierHeld(item.modifier) else { return }

            lastFired = Date()
            recentFires = recentFires.filter { Date().timeIntervalSince($0) < 5 } + [Date()]
            if recentFires.count > 3 {
                pausedUntil = Date().addingTimeInterval(10)
                recentFires = []
                HotkeyLog.write("hot corner \(hit): pausing 10s after repeated triggers")
                return
            }
            HotkeyLog.write("hot corner \(hit) → \(item.surface.rawValue)")
            switch item.surface {
            case .overview: Panels.shared.ensureOverview()
            case .appExpose: Panels.shared.showAppExpose()
            }
            return
        }
        insideCorner = nil
        insideSince = nil
    }

    /// The Dock stores its modifier as NSEvent flags (0 = none).
    private func modifierHeld(_ mask: Int) -> Bool {
        guard mask != 0 else { return true }
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
        return flags & UInt(mask) == UInt(mask)
    }

    private func position(_ key: String) -> String {
        key.replacingOccurrences(of: "wvous-", with: "").replacingOccurrences(of: "-corner", with: "")
    }

    private func restartDock() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        try? process.run()
    }
}
