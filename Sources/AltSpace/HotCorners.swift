// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Hot corners, kept working but pointed at AltSpace.
///
/// The Dock owns the corners, so the only way to change what one does is to clear it and watch
/// the pointer ourselves. Clearing and restoring is `NativeTakeover`'s job (area `hotCorners`:
/// snapshot, ledger, watchdog, per-module gating, the Settings toggle). This class only watches:
/// `NativeTakeover` hands it the corners it currently owns, with the value the Dock had.
///
/// - top-left opens the Spaces overview (the Spaces corner, whatever the Dock had there);
/// - elsewhere 2 (Mission Control) opens the overview, 3 (Application windows) opens Exposé.
///
/// A corner fires once per visit: the pointer has to rest there (`dwell`), and after firing it
/// has to leave every corner before the next one can fire. Nothing fires while any AltSpace
/// surface is up, and a visit that began while one was up is spent — closing the overview with
/// the pointer parked in the corner must not reopen it.
///
/// Watching pauses while the screens sleep, the session is switched away from and the screen is
/// locked (a corner must never open anything behind the lock screen); on resume a pointer already
/// parked in a corner does not count as a visit.
final class HotCorners {
    static let shared = HotCorners()

    enum Surface: String, Codable {
        case overview
        case appExpose
    }

    struct Corner: Equatable {
        /// "tl", "tr", "bl" or "br".
        var position: String
        var surface: Surface
    }

    /// Which surface a corner opens, from its position and the Dock's original action
    /// (2 Mission Control, 3 Application windows). Nil for actions we do not reproduce.
    static func surface(position: String, original: Int) -> Surface? {
        guard original == 2 || original == 3 else { return nil }
        if position == "tl" { return .overview }
        return original == 2 ? .overview : .appExpose
    }

    /// One stay of the pointer in a corner. Pure, so `--takeover-selftest` drives it.
    struct Visit {
        /// The pointer has to rest in the corner: a fast swipe across it must not open anything.
        static let dwell: TimeInterval = 0.18
        private(set) var corner: String?
        private var since: TimeInterval = 0
        /// This visit already fired, or began/continued while one of ours was up.
        private var spent = false

        /// Feeds one pointer sample (`hit`: the owned corner under the pointer, if any) and
        /// returns the corner to fire now. `modifierHeld` is asked only once the dwell is over.
        mutating func sample(_ hit: String?, now: TimeInterval, oursVisible: Bool,
                             modifierHeld: (String) -> Bool = { _ in true }) -> String? {
            guard let hit else {
                corner = nil
                spent = false
                return nil
            }
            if corner != hit {
                corner = hit
                since = now
                spent = false
            }
            if spent { return nil }
            if oursVisible {
                spent = true                         // no reopen once ours closes
                return nil
            }
            guard now - since >= Self.dwell, modifierHeld(hit) else { return nil }
            spent = true
            return hit
        }

        /// Watching (re)starts with the pointer already resting in `corner` (wake, unlock,
        /// launch): that stay was not a move into the corner and must not fire.
        mutating func begin(parkedIn corner: String?) {
            self.corner = corner
            spent = corner != nil
        }
    }

    private(set) var corners: [Corner] = []
    private var timer: Timer?
    private var visit = Visit()
    /// Why watching is paused now: "asleep", "session", "locked".
    private var pausedBy: Set<String> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, reason, paused) in [(NSWorkspace.screensDidSleepNotification, "asleep", true),
                                       (NSWorkspace.screensDidWakeNotification, "asleep", false),
                                       (NSWorkspace.sessionDidResignActiveNotification, "session", true),
                                       (NSWorkspace.sessionDidBecomeActiveNotification, "session", false)] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.setPaused(reason, paused)
            }))
        }
        let distributed = DistributedNotificationCenter.default()
        for (name, paused) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observers.append((distributed, distributed.addObserver(forName: Notification.Name(name), object: nil,
                                                                   queue: .main) { [weak self] _ in
                self?.setPaused("locked", paused)
            }))
        }
        if Self.screenLocked { pausedBy.insert("locked") }
    }

    /// Called by `NativeTakeover` after every apply/restore with the corners it owns now.
    func update(_ owned: [Corner]) {
        guard owned != corners else { return }
        corners = owned
        updateTimer()
        HotkeyLog.write("hot corners: watching \(corners.map { "\($0.position)=\($0.surface.rawValue)" }.joined(separator: " "))")
    }

    private func setPaused(_ reason: String, _ paused: Bool) {
        let changed = paused ? pausedBy.insert(reason).inserted : pausedBy.remove(reason) != nil
        guard changed else { return }
        HotkeyLog.write("hot corners: \(paused ? "paused" : "resumed") (\(reason))")
        updateTimer()
    }

    /// The pointer is sampled only while some corner is owned and nothing pauses it.
    private func updateTimer() {
        let needed = !corners.isEmpty && pausedBy.isEmpty
        if needed, timer == nil {
            visit = Visit()
            visit.begin(parkedIn: cornerUnderPointer())
            // Global `.mouseMoved` monitors proved unreliable here, so the pointer is sampled:
            // `NSEvent.mouseLocation` needs no permission and costs nothing.
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.sample() }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !needed, timer != nil {
            timer?.invalidate()
            timer = nil
            visit = Visit()
        }
    }

    /// The login window's lock screen is up (fast user switching, ⌃⌘Q, screen saver lock).
    private static var screenLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    // MARK: - Watching the pointer

    private func sample() {
        let hit = cornerUnderPointer()
        guard hit != nil || visit.corner != nil else { return }
        let fired = visit.sample(hit, now: ProcessInfo.processInfo.systemUptime,
                                 oursVisible: hit != nil && AltSpaceSurfaces.anyVisible,
                                 modifierHeld: { self.modifierHeld(Self.dockModifier($0)) })
        guard let fired, let corner = corners.first(where: { $0.position == fired }) else { return }
        // Last guard, in case a lock notification was missed: nothing behind the lock screen.
        guard !Self.screenLocked else { return }
        HotkeyLog.write("hot corner \(fired) → \(corner.surface.rawValue)")
        switch corner.surface {
        case .overview:
            guard FeatureModule.overview.isEnabled else { return }
            Panels.shared.ensureOverview()
        case .appExpose:
            guard FeatureModule.expose.isEnabled else { return }
            ExposeController.shared.ensure(.application(nil))
        }
    }

    /// The owned corner the pointer is in (3 points deep, like the system's trigger area).
    private func cornerUnderPointer() -> String? {
        let point = NSEvent.mouseLocation
        let radius: CGFloat = 3
        for screen in NSScreen.screens {
            let frame = screen.frame
            guard point.x >= frame.minX, point.x <= frame.maxX,
                  point.y >= frame.minY, point.y <= frame.maxY else { continue }
            let left = point.x <= frame.minX + radius, right = point.x >= frame.maxX - radius
            let top = point.y >= frame.maxY - radius, bottom = point.y <= frame.minY + radius
            let hit: String?
            switch (left, right, top, bottom) {
            case (true, _, true, _): hit = "tl"
            case (_, true, true, _): hit = "tr"
            case (true, _, _, true): hit = "bl"
            case (_, true, _, true): hit = "br"
            default: hit = nil
            }
            // A point on the seam between two displays belongs to both frames: try the next one.
            if let hit, corners.contains(where: { $0.position == hit }) { return hit }
        }
        return nil
    }

    /// The Dock's modifier for a corner (`wvous-<pos>-modifier`, NSEvent flags, 0 = none). We
    /// never change it, so it is read live.
    private static func dockModifier(_ position: String) -> Int {
        let value = CFPreferencesCopyAppValue("wvous-\(position)-modifier" as CFString, "com.apple.dock" as CFString)
        return (value as? NSNumber)?.intValue ?? 0
    }

    private func modifierHeld(_ mask: Int) -> Bool {
        guard mask != 0 else { return true }
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
        return flags & UInt(mask) == UInt(mask)
    }
}
