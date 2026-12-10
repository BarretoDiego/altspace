// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics

/// Preferences that must survive a restart, in one place.
enum Preferences {
    private static let defaults = UserDefaults.standard

    /// Put every window back where it was when the app starts.
    static var restoreOnLaunch: Bool {
        get { defaults.object(forKey: "layout.restoreOnLaunch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "layout.restoreOnLaunch") }
    }

    /// Put windows back when a monitor is plugged in again or unplugged.
    static var restoreOnDisplayChange: Bool {
        get { defaults.object(forKey: "layout.restoreOnDisplayChange") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "layout.restoreOnDisplayChange") }
    }

    /// How often the current arrangement is snapshotted while the app runs.
    static var autosaveSeconds: TimeInterval {
        get {
            let value = defaults.double(forKey: "layout.autosaveSeconds")
            return value >= 15 ? value : 45
        }
        set { defaults.set(newValue, forKey: "layout.autosaveSeconds") }
    }

    /// Master switch for `NativeTakeover` (hot corners, gestures, ⌃↑/⌃↓ system shortcuts; each
    /// area also has `native.takeOver.<area>`). Same key as `NativeTakeover.isEnabled`.
    static var takeOverNative: Bool {
        get { defaults.object(forKey: "native.takeOver") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "native.takeOver") }
    }

    /// Slide the desktop frame when a Space is changed from AltSpace.
    static var animateSpaceSwitch: Bool {
        get { defaults.object(forKey: "space.animateSwitch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "space.animateSwitch") }
    }

    /// A snapshot older than this is not trusted for an automatic restore.
    static var snapshotMaxAge: TimeInterval {
        get {
            let value = defaults.double(forKey: "layout.snapshotMaxAge")
            return value > 0 ? value : 60 * 60 * 24 * 7
        }
        set { defaults.set(newValue, forKey: "layout.snapshotMaxAge") }
    }
}

/// Keeps one window-layout snapshot per monitor arrangement and puts it back when that exact
/// arrangement returns — after a reboot, after unplugging a display, after waking.
///
/// The identity of an arrangement is its display signature: the sorted display UUIDs. Adding or
/// removing a Space is not a new arrangement (it used to be, and every extra Space produced
/// another snapshot — and, migrated, another "Monitor setup N" environment).
///
/// After a display change or wake macOS shuffles windows before the settle restore runs; while
/// that is pending (`isSettling`) nothing is saved, so the shuffled layout never replaces the
/// good snapshot.
final class DisplayLayoutKeeper {
    static let shared = DisplayLayoutKeeper()

    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var autosave: Timer?
    private var settleWork: DispatchWorkItem?
    private var saveWork: DispatchWorkItem?
    private var lastSignature: String?
    private var lastSaveAt: Date = .distantPast
    private var isRestoring = false
    /// A display change, wake or launch restore is pending: the layout on screen is not the
    /// person's yet. Cleared when that restore finishes or is skipped.
    private var isSettling = false
    private(set) var isRunning = false

    private init() {}

    // MARK: - Identity of an arrangement

    /// e.g. "9F84F0C1…|F5EE2458…" — sorted so the order of connection does not matter.
    static func signature() -> String {
        signature(displayUUIDs: CGS.shared.displays().map(\.uuid))
    }

    static func signature(displayUUIDs: [String]) -> String {
        displayUUIDs.sorted().joined(separator: "|")
    }

    /// The signature snapshots were named by before Space counts were dropped from it, so the
    /// first restore after an update still finds the arrangement's snapshot.
    private static func legacySignature() -> String {
        CGS.shared.displays()
            .map { "\($0.uuid):\($0.spaceIDs.count)" }
            .sorted()
            .joined(separator: "|")
    }

    /// Snapshots live in their own folder, named by a stable 64-bit hash of the arrangement —
    /// readable in a bug report and free of collisions between similar arrangements.
    private let layouts = Layouts(directory: Layouts.defaultDirectory
        .appendingPathComponent("layouts", isDirectory: true))

    private static func snapshotName(for signature: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a
        for byte in signature.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "auto-%016llx", hash)
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastSignature = Self.signature()
        // Environments ride on the same lifecycle (launch, display change, wake): starting them
        // here means main.swift needs no extra wiring.
        if FeatureModule.environments.isEnabled { EnvironmentManager.shared.start() }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.scheduleSettle(reason: "displays changed")
        })
        // NSWorkspace posts these on its own centre only; on `.default` they never arrive.
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            self?.scheduleSettle(reason: "woke up")
        })
        // A window moved by the user is worth keeping even if no display changed.
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            self?.saveSoon()
        })

        let timer = Timer(timeInterval: Preferences.autosaveSeconds, repeats: true) { [weak self] _ in
            self?.saveNow(reason: "autosave")
        }
        RunLoop.main.add(timer, forMode: .common)
        autosave = timer

        if Preferences.restoreOnLaunch {
            // Until the launch restore ran, what is on screen is macOS's guess, not the layout.
            isSettling = true
            // Late enough that the menu bar and the first interaction are settled, and skipped
            // entirely while a panel is open: moving windows under the person is worse than
            // restoring a minute later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self else { return }
                if Panels.shared.isVisible {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                        self.restoreCurrentArrangement(reason: "launch (deferred)")
                    }
                    return
                }
                self.restoreCurrentArrangement(reason: "launch")
            }
        }
        saveNow(reason: "start")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        EnvironmentManager.shared.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        autosave?.invalidate()
        autosave = nil
        settleWork?.cancel()
        saveWork?.cancel()
        saveNow(reason: "quit")
    }

    // MARK: - Save

    /// Debounced: a single display change fires several notifications.
    /// Its own work item: a Space change must not cancel a pending display-change restore.
    private func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow(reason: "change") }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func saveNow(reason: String) {
        guard !isRestoring else { return }
        if reason != "quit", isSettling { return }
        // An Environment apply is moving windows right now: the layout on screen is half-applied
        // and must not overwrite the snapshot of this arrangement.
        if reason != "quit", EnvironmentManager.shared.suppressesLayoutAutosave { return }
        let now = Date()
        guard reason == "quit" || now.timeIntervalSince(lastSaveAt) > 2 else { return }
        lastSaveAt = now

        let signature = Self.signature()
        lastSignature = signature
        let name = Self.snapshotName(for: signature)
        DispatchQueue.global(qos: .utility).async {
            do {
                let count = try self.layouts.save(name: name)
                HotkeyLog.write("layout saved (\(reason)) \(count) windows on \(signature)")
            } catch {
                HotkeyLog.write("layout save failed (\(reason)): \(error)")
            }
        }
    }

    // MARK: - Restore

    /// Wait for the WindowServer to settle after a display change, then put things back.
    private func scheduleSettle(reason: String) {
        settleWork?.cancel()
        isSettling = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let signature = Self.signature()
            let changed = signature != self.lastSignature
            if changed {
                // A new arrangement: snapshot it so the next return to it has something to apply.
                HotkeyLog.write("arrangement changed \(self.lastSignature ?? "-") → \(signature)")
                self.lastSignature = signature
            }
            guard Preferences.restoreOnDisplayChange else { self.isSettling = false; return }
            // Waking up on the same monitors leaves windows where they are, as macOS does; only a
            // monitor change while asleep calls for the saved layout.
            guard changed || reason != "woke up" else { self.isSettling = false; return }
            self.restoreCurrentArrangement(reason: reason)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    /// Applies the snapshot for the current arrangement, if it is recent enough.
    func restoreCurrentArrangement(reason: String) {
        guard !isRestoring else { return }
        var dispatched = false
        // Every way out of here except the restore itself ends the settling period.
        defer { if !dispatched { isSettling = false } }
        // An environment set to apply itself (automatic or ask) owns this monitor configuration:
        // it restores Spaces, apps and windows itself, so the snapshot restore stands down
        // instead of racing it. So does an environment that is active now (applied, its
        // monitors connected): its layout is the one to keep. A restore the person asks for
        // still runs.
        let manual = Self.manualReasons.contains(reason)
        if !manual, EnvironmentManager.shared.claimsCurrentArrangement() {
            HotkeyLog.write("restore skipped (\(reason)): an environment owns this monitor configuration")
            return
        }
        if !manual, EnvironmentManager.shared.activeEnvironmentID != nil {
            HotkeyLog.write("restore skipped (\(reason)): an environment is active")
            return
        }
        let signature = Self.signature()
        var name = Self.snapshotName(for: signature)
        if (try? layouts.load(name: name)) == nil {
            name = Self.snapshotName(for: Self.legacySignature())
        }

        guard let layout = try? layouts.load(name: name) else {
            HotkeyLog.write("restore skipped (\(reason)): no snapshot for \(signature)")
            return
        }
        let age = Date().timeIntervalSince(layout.savedAt)
        guard age < Preferences.snapshotMaxAge else {
            HotkeyLog.write("restore skipped (\(reason)): snapshot is \(Int(age / 3600))h old")
            return
        }
        guard AXIsProcessTrusted() else {
            HotkeyLog.write("restore skipped (\(reason)): no Accessibility")
            return
        }

        isRestoring = true
        dispatched = true
        let layouts = self.layouts
        // Automatic restores (launch, display change, wake) only use the silent strategies: never
        // drag a title bar or flip a Space under the person. A restore they asked for may.
        let interactive = Self.manualReasons.contains(reason)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                DispatchQueue.main.async {
                    self?.isRestoring = false
                    self?.isSettling = false
                }
            }
            do {
                let report = try layouts.restore(name: name, mover: WindowMoverAdapter(interactive: interactive))
                HotkeyLog.write("restored (\(reason)): \(report.summary)")
                for line in report.details.prefix(20) { HotkeyLog.write("  restore \(line)") }
            } catch {
                HotkeyLog.write("restore failed (\(reason)): \(error)")
            }
        }
    }

    /// Reasons that come from a person asking for the restore (menu, settings, URL scheme).
    private static let manualReasons: Set<String> = ["menu", "settings", "url"]

    /// Menu action: remember the current arrangement under a human name.
    func saveManual(name: String = "default") {
        let layouts = self.layouts
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let count = try layouts.save(name: name)
                HotkeyLog.write("layout '\(name)' saved manually: \(count) windows")
            } catch {
                HotkeyLog.write("manual save failed: \(error)")
            }
        }
    }
}
