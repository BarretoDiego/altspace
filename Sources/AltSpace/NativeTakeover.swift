import Foundation
import AppKit

/// Takes the native ways of entering Mission Control away while AltSpace runs, and gives them
/// back when it quits.
///
/// Two mechanisms matter on this macOS:
/// - the Dock's hot corners (`com.apple.dock` `wvous-*-corner`), which are what most people hit;
/// - the trackpad gestures (`showMissionControlGestureKey` and friends).
/// Both live in the Dock's preferences, so applying them needs a Dock restart. The original
/// values are snapshotted first and restored on quit, on demand, or on the next launch after a
/// crash (the snapshot file survives).
enum NativeTakeover {
    private static let cornerKeys = ["wvous-tl-corner", "wvous-tr-corner", "wvous-bl-corner", "wvous-br-corner"]
    private static let gestureKeys = [
        "showMissionControlGestureKey", "showAppExposeGestureKey",
        "showDesktopGestureKey", "showLaunchpadGestureKey",
    ]

    private static var snapshotURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/native-takeover.json")
    }

    struct Snapshot: Codable {
        var corners: [String: Int]
        var gestures: [String: Bool]
        var takenAt: Date
    }

    /// True while the Dock is configured the way we left it.
    static var isActive: Bool { FileManager.default.fileExists(atPath: snapshotURL.path) }

    // MARK: - Apply

    /// Disables the native entry points, remembering exactly what was there.
    @discardableResult
    static func takeOver() -> Bool {
        if isActive { return true }
        let snapshot = Snapshot(corners: readCorners(), gestures: readGestures(), takenAt: Date())
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        try? data.write(to: snapshotURL, options: .atomic)

        for key in cornerKeys { writeDock(key, int: 0) }
        for key in gestureKeys { writeDock(key, bool: false) }
        restartDock()
        HotkeyLog.write("native takeover: disabled hot corners \(snapshot.corners)")
        return true
    }

    /// Puts the Dock back the way it was.
    static func restore() {
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        for (key, value) in snapshot.corners { writeDock(key, int: value) }
        for (key, value) in snapshot.gestures { writeDock(key, bool: value) }
        try? FileManager.default.removeItem(at: snapshotURL)
        restartDock()
        HotkeyLog.write("native takeover: restored \(snapshot.corners)")
    }

    /// Called at launch: if a previous run left the Dock changed, we are still the owner.
    static func reconcileOnLaunch() {
        if Preferences.takeOverNative {
            takeOver()
        } else if isActive {
            restore()
        }
    }

    // MARK: - Dock plumbing

    private static func readCorners() -> [String: Int] {
        var values: [String: Int] = [:]
        for key in cornerKeys {
            if let value = UserDefaults(suiteName: "com.apple.dock")?.object(forKey: key) as? Int {
                values[key] = value
            }
        }
        return values
    }

    private static func readGestures() -> [String: Bool] {
        var values: [String: Bool] = [:]
        for key in gestureKeys {
            if let value = UserDefaults(suiteName: "com.apple.dock")?.object(forKey: key) as? Bool {
                values[key] = value
            }
        }
        return values
    }

    private static func writeDock(_ key: String, int value: Int) {
        UserDefaults(suiteName: "com.apple.dock")?.set(value, forKey: key)
    }

    private static func writeDock(_ key: String, bool value: Bool) {
        UserDefaults(suiteName: "com.apple.dock")?.set(value, forKey: key)
    }

    /// The Dock reads these at launch; there is no live notification for them.
    private static func restartDock() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        try? process.run()
    }
}
