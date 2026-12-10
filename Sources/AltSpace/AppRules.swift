import Foundation
import AppKit
import ApplicationServices

/// "Space Lock": a bundle id mapped to a Space. When a window of that app is created anywhere
/// else, AltSpace tries to bring it back. Off by default because it changes how the system
/// behaves while enabled.
///
/// A cross-Space move needs a `SpaceMoving` implementation. `WindowMover` will provide one; until
/// then `focusFallback` raises the stray window and switches to its Space instead, so it is not
/// born hidden. Set `focusFallback = false` for silence when no mover is available.
final class AppRules {
    static let shared = AppRules()

    /// Flipping this starts or stops the observers. Defaults to off on every launch.
    static var enabled = false {
        didSet { enabled ? shared.start() : shared.stop() }
    }

    private struct RulesFile: Codable {
        var version = 1
        var rules: [String: String] = [:]
    }

    /// Consecutive window-created events for the same app are ignored for this long. Without it,
    /// apps that restore several windows at once, or a Space switch caused by a previous move,
    /// would make AltSpace fight the person and itself.
    static let debounce: TimeInterval = 2

    let directory: URL
    private let url: URL
    private let queue = DispatchQueue(label: "app.altspace.apprules")

    /// Injected by the lead once `WindowMover` exists. Nil means "no cross-Space moves".
    /// Silent strategies only: a rule fires while the person is using the new window, so it must
    /// never take over the pointer. Multi-window apps fall back to `focusFallback`.
    var mover: SpaceMoving? = WindowMoverAdapter(interactive: false)
    /// See the type comment. Only used when `mover` is nil or refuses the move.
    var focusFallback = true

    /// Set by `EnvironmentEnforcer`: true when the active environment has its own rule for this
    /// bundle id, so the environment's rule wins and the global Space Lock stays out of the way
    /// (two rules pulling one window to different Spaces would loop). Called off the main thread.
    static var isClaimedByEnvironment: ((String) -> Bool)?

    // MARK: - State (queue-owned)

    private var ruleMap: [String: String] = [:]
    private var running = false
    private var workspaceTokens: [NSObjectProtocol] = []
    private var observers: [pid_t: AXObserver] = [:]
    private var lastHandled: [String: Date] = [:]

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AltSpace", isDirectory: true)
    }

    init(directory: URL = AppRules.defaultDirectory) {
        self.directory = directory
        self.url = directory.appendingPathComponent("app-rules.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ruleMap = load()
    }

    deinit {
        for token in workspaceTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
    }

    // MARK: - Rules

    func addRule(bundleID: String, spaceKey: String) {
        let bundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty, !spaceKey.isEmpty else { return }
        queue.sync {
            ruleMap[bundle] = spaceKey
            persistLocked()
            if running { installObserversLocked() }
        }
    }

    func removeRule(bundleID: String) {
        let bundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty else { return }
        queue.sync {
            ruleMap.removeValue(forKey: bundle)
            persistLocked()
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                removeObserverLocked(pid: app.processIdentifier)
            }
        }
    }

    func rules() -> [String: String] {
        queue.sync { ruleMap }
    }

    var isRunning: Bool {
        queue.sync { running }
    }

    // MARK: - Lifecycle

    func start() {
        queue.sync { startLocked() }
    }

    func stop() {
        queue.sync { stopLocked() }
    }

    private func startLocked() {
        guard Self.enabled, !running else { return }
        running = true
        migrateKeysLocked()

        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self?.queue.async { self?.handleLaunchLocked(app) }
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self?.queue.async { self?.removeObserverLocked(pid: app.processIdentifier) }
        })

        installObserversLocked()
    }

    private func stopLocked() {
        guard running else { return }
        running = false
        for token in workspaceTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
        lastHandled.removeAll()
    }

    // MARK: - Observation

    private func handleLaunchLocked(_ app: NSRunningApplication) {
        guard Self.enabled, let bundle = app.bundleIdentifier, ruleMap[bundle] != nil else { return }
        installObserverLocked(pid: app.processIdentifier)
        // Windows are usually created just after the launch notification; two cheap rechecks
        // cover apps that take a moment to restore their windows.
        for delay in [0.6, 1.6] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.evaluateLocked(pid: app.processIdentifier)
            }
        }
    }

    private func installObserversLocked() {
        for app in NSWorkspace.shared.runningApplications {
            guard let bundle = app.bundleIdentifier, ruleMap[bundle] != nil else { continue }
            installObserverLocked(pid: app.processIdentifier)
        }
    }

    private func installObserverLocked(pid: pid_t) {
        guard observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, appRulesAXCallback, &observer) == .success, let observer else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(observer, AXUIElementCreateApplication(pid),
                                        kAXWindowCreatedNotification as CFString, context) == .success
        else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func removeObserverLocked(pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Called from the AXObserver callback on the main run loop.
    fileprivate func windowCreated(pid: pid_t) {
        guard Self.enabled else { return }
        // The window exists before the WindowServer has necessarily placed it on a Space.
        queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.evaluateLocked(pid: pid)
        }
    }

    // MARK: - Bringing a window back

    private func evaluateLocked(pid: pid_t) {
        guard Self.enabled, running,
              let app = NSRunningApplication(processIdentifier: pid),
              let bundle = app.bundleIdentifier,
              let ruleKey = ruleMap[bundle]
        else { return }

        if Self.isClaimedByEnvironment?(bundle) == true { return }
        let now = Date()
        if let last = lastHandled[bundle], now.timeIntervalSince(last) < Self.debounce { return }

        let spaces = CGS.shared.spaces()
        guard let target = spaces.first(where: { $0.key == ruleKey })
                ?? spaces.first(where: { $0.legacyKey == ruleKey }) else { return }
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map).filter { $0.pid == pid }
        guard !windows.isEmpty else { return }

        let strays = windows.filter { !$0.spaceIDs.contains(target.id) }
        guard !strays.isEmpty else { return }
        lastHandled[bundle] = now

        if let mover {
            var moved = 0
            for window in strays where mover.move(windowID: window.id, to: target.id,
                                                  displayUUID: target.displayUUID) {
                moved += 1
            }
            if moved > 0 { return }
        }
        if focusFallback, let first = strays.first {
            // Last resort: make the window visible where it is instead of moving it.
            _ = CGS.shared.focus(window: first, spaces: spaces)
        }
    }

    // MARK: - Persistence

    /// Rules written by earlier builds point at the positional "display#n" key. Rewrite each one
    /// that names a Space present now to that Space's persistent key (`SpaceRef.key`).
    private func migrateKeysLocked() {
        let spaces = CGS.shared.spaces()
        var changed = false
        for (bundle, key) in ruleMap {
            guard let space = spaces.first(where: { $0.legacyKey == key }), space.key != key else { continue }
            ruleMap[bundle] = space.key
            changed = true
        }
        if changed { persistLocked() }
    }

    private func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        guard let decoded = try? JSONDecoder().decode(RulesFile.self, from: data) else {
            let backup = directory.appendingPathComponent(
                "app-rules.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            return [:]
        }
        return decoded.rules
    }

    private func persistLocked() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(RulesFile(rules: ruleMap))
            try data.write(to: url, options: .atomic)
        } catch {
            // Keep the in-memory rules; the next change retries.
        }
    }

    // MARK: - Self check

    static func selfCheck() -> [String] {
        var problems: [String] = []
        if enabled { problems.append("AppRules.enabled must default to false") }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-selfcheck-rules-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let rules = AppRules(directory: directory)
        rules.addRule(bundleID: "com.example.Editor", spaceKey: "D#2")
        rules.addRule(bundleID: "com.apple.Safari", spaceKey: "D#4")
        if rules.rules()["com.example.Editor"] != "D#2" || rules.rules().count != 2 {
            problems.append("rules were not kept in memory")
        }
        rules.start()
        if rules.isRunning {
            problems.append("start() installed observers while AppRules.enabled was false")
        }

        let reopened = AppRules(directory: directory)
        if reopened.rules() != ["com.example.Editor": "D#2", "com.apple.Safari": "D#4"] {
            problems.append("app-rules.json did not round-trip")
        }

        rules.removeRule(bundleID: "com.example.Editor")
        if rules.rules()["com.example.Editor"] != nil {
            problems.append("removeRule did not remove the rule")
        }
        let afterRemoval = AppRules(directory: directory)
        if afterRemoval.rules().count != 1 {
            problems.append("removing a rule did not persist")
        }

        try? Data("not rules".utf8).write(to: directory.appendingPathComponent("app-rules.json"))
        let corrupted = AppRules(directory: directory)
        if !corrupted.rules().isEmpty {
            problems.append("a corrupt app-rules.json was not ignored")
        }

        return problems
    }
}

/// AXObserver callbacks are C function pointers, so this lives at file scope.
private func appRulesAXCallback(observer: AXObserver, element: AXUIElement, notification: CFString,
                                refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let rules = Unmanaged<AppRules>.fromOpaque(refcon).takeUnretainedValue()
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }
    rules.windowCreated(pid: pid)
}
