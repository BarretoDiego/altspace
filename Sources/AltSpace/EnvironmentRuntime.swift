// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: runtime (capture, apply, automatic apply, pending placements).
//
// Apply order: add missing Spaces → Space metadata → launch missing apps → place windows
// (move to Space, then frame). Automatic applies (launch, display change, wake) are silent:
// `WindowMover` runs with `.silent`, nothing activates, no Space is switched; a window that
// would need a titlebar drag, or a frame on a Space that is not visible, is queued and placed
// when the person lands on that Space.

import AppKit
import Combine

enum ApplyTrigger: Equatable {
    /// The person asked (menu, settings, deep link, notification button).
    case manual(String)
    /// Launch, display change, wake.
    case automatic(String)

    var isManual: Bool { if case .manual = self { return true } else { return false } }
    var reason: String {
        switch self {
        case .manual(let reason), .automatic(let reason): return reason
        }
    }
}

struct EnvironmentApplyItem: Identifiable, Equatable {
    let id: String
    let appName: String
    let title: String
    let spaceLabel: String
    var outcome: PlacementOutcome
}

struct EnvironmentApplyReport: Equatable {
    var environmentID: String
    var name: String
    var trigger: String
    var date = Date()
    var quality: MatchQuality = .none
    var spacesCreated = 0
    var spacesMissing = 0
    var metadataApplied = 0
    var appsLaunched: [String] = []
    var appFailures: [String] = []
    var items: [EnvironmentApplyItem] = []
    var error: String?

    var placed: Int { items.filter { $0.outcome.isSuccess }.count }
    var pending: Int { items.filter { $0.outcome.isPending }.count }
    var skipped: Int { items.count - placed - pending }

    var summary: String {
        if let error { return error }
        let windows = String(localized: "\(items.count) windows")
        var parts = [String(localized: "\(placed) of \(windows) in place")]
        if pending > 0 { parts.append(String(localized: "\(pending) pending")) }
        if skipped > 0 { parts.append(String(localized: "\(skipped) skipped")) }
        if spacesCreated > 0 { parts.append(String(localized: "\(spacesCreated) Spaces added")) }
        if spacesMissing > 0 { parts.append(String(localized: "\(spacesMissing) Spaces missing")) }
        if metadataApplied > 0 { parts.append(String(localized: "\(metadataApplied) Space names set")) }
        if !appsLaunched.isEmpty {
            let apps = appsLaunched.joined(separator: ", ")
            parts.append(String(localized: "launched \(apps)"))
        }
        if !appFailures.isEmpty { parts.append(appFailures.joined(separator: "; ")) }
        return parts.joined(separator: " · ")
    }
}

/// Something AltSpace would like the person to confirm (shown in the menu and in Settings, and
/// as a notification when notifications are available).
struct EnvironmentSuggestion: Equatable {
    enum Kind: Equatable {
        case apply(MatchQuality)
        case update(placementID: String, windowID: CGWindowID, appName: String)
    }
    var environmentID: String
    var name: String
    var kind: Kind

    var text: String {
        switch kind {
        case .apply(let quality): return String(localized: "Apply “\(name)”? (\(quality.label.lowercased()))")
        case .update(_, _, let app): return String(localized: "You moved \(app). Update “\(name)”?")
        }
    }
}

/// What to capture for "Save current setup as environment…".
struct EnvironmentCaptureOptions: Equatable {
    /// Nil = every connected display.
    var displayUUIDs: Set<String>?
    var includeWindows = true
    var includeMetadata = true
    var excludedBundleIDs: Set<String> = []
    /// Apps to launch when the environment is applied and they are not running.
    var launchBundleIDs: Set<String> = []
}

/// One apply in flight.
///
/// An apply takes seconds (add Spaces, launch apps, wait for windows, move them), and the person
/// can delete or edit the environment while it runs. The session keeps the copy the apply works
/// from and a token that says whether its result may still be written back: a deleted
/// environment is not resurrected, an edited one keeps the person's edit, and no window is
/// touched after the cancel.
final class EnvironmentApplySession {
    enum Resolution: Equatable {
        /// Nothing changed: `lastAppliedAt` may be written and the environment may become the
        /// active (enforced) one.
        case commit
        /// The environment no longer exists. Write nothing, activate nothing.
        case deleted
        /// The environment was edited while the apply ran. The person's edit wins; the copy the
        /// apply holds is stale and must not be written over it.
        case edited
        /// Cancelled without an edit or a delete (the module was turned off, AltSpace stopped).
        case cancelled

        var isAbandoned: Bool { self != .commit }

        func message(environment name: String) -> String {
            switch self {
            case .commit: return ""
            case .deleted: return String(localized: "“\(name)” was deleted while it was being applied; nothing was written back.")
            case .edited: return String(localized: "“\(name)” was edited while it was being applied; the result was discarded so your edit stays.")
            case .cancelled: return String(localized: "Applying “\(name)” was interrupted; nothing was written back.")
            }
        }
    }

    let token: Int
    let environment: EnvironmentSetup
    private let lock = NSLock()
    private var cancelled = false

    init(token: Int, environment: EnvironmentSetup) {
        self.token = token
        self.environment = environment
    }

    /// Any thread. Set by `delete`, `save`, `reload` and `stop`; a running apply stops at the
    /// next window instead of writing back what the person just changed.
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Main thread, when the apply ends. Identity is the id plus `updatedAt`; `save` always bumps
    /// `updatedAt`, and a file written under us changes it too (see `EnvironmentManager.reload`).
    func resolve(in environments: [EnvironmentSetup]) -> Resolution {
        guard let current = environments.first(where: { $0.id == environment.id }) else { return .deleted }
        if current.updatedAt != environment.updatedAt { return .edited }
        return isCancelled ? .cancelled : .commit
    }
}

/// A placement that needs the person to visit a Space.
struct PendingPlacement: Equatable {
    enum Kind: Equatable { case frame, move }
    var kind: Kind
    var environmentID: String
    var placementID: String
    var window: LiveWindow
    var targetSpace: LiveSpace
    var frame: CGRect?
    /// The Space that has to be visible for this to run (target Space for a frame, the window's
    /// current Space for a drag move).
    var actOnSpaceID: CGSSpaceID
    var attempts = 0
    var created = Date()
}

final class EnvironmentManager: ObservableObject {
    /// Offscreen renders (`--render-screenshots`): set before the first `shared` access. The shared
    /// manager then reads this store and reports these monitors instead of the connected ones.
    static var sample: (store: EnvironmentStore, displays: [DisplayDescriptor])?
    static let shared = EnvironmentManager(store: sample?.store ?? EnvironmentStore())

    @Published private(set) var environments: [EnvironmentSetup] = []
    @Published private(set) var currentDisplays: [DisplayDescriptor] = []
    /// The environment applied last while its monitors are still connected (enforcement target).
    @Published private(set) var activeEnvironmentID: String?
    @Published private(set) var applyingID: String?
    @Published private(set) var lastReport: EnvironmentApplyReport?
    @Published private(set) var suggestion: EnvironmentSuggestion?
    @Published private(set) var pendingCount = 0

    let store: EnvironmentStore
    private var tokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var settleWork: DispatchWorkItem?
    private var spaceWork: DispatchWorkItem?
    private var pending: [PendingPlacement] = [] { didSet { pendingCount = pending.count } }
    private var lastAutomaticApply: [String: Date] = [:]
    private var lastAskedSignature: String?
    /// Monitors (and their arrangement) the last automatic apply was for.
    private var lastAutomaticSignature: String?
    private var busyRetries = 0
    private(set) var isRunning = false
    private let workQueue = DispatchQueue(label: "app.altspace.environments", qos: .userInitiated)
    /// The apply in flight (if any). Main thread.
    private var session: EnvironmentApplySession?
    private var applyToken = 0
    private var lastApplyFinishedAt: Date?
    /// An automatic apply that was due while another one ran; it runs when the first ends.
    private var deferredApply: (id: String, trigger: ApplyTrigger)?
    /// Bumped whenever the pending queue is replaced, so a `runPending` still on the work queue
    /// cannot append follow-ups into a newer apply's queue.
    private var pendingGeneration = 0

    /// How long after an apply ends the windows are still considered mid-move.
    static let settlingGrace: TimeInterval = 2.5

    // MARK: - State for other modules

    /// True while an apply is moving windows. `DisplayLayoutKeeper` must not snapshot the layout
    /// now: it would save the half-applied one.
    var isApplying: Bool { applyingID != nil }

    /// What `DisplayLayoutKeeper` should check in `saveNow` (alongside its own `isRestoring`) and
    /// skip the snapshot while true: an apply is in flight, or one ended a moment ago (a Space
    /// change from the last move arrives after `finish`). Always false for `quit`.
    var suppressesLayoutAutosave: Bool {
        if applyingID != nil { return true }
        guard let finished = lastApplyFinishedAt else { return false }
        return Date().timeIntervalSince(finished) < Self.settlingGrace
    }

    init(store: EnvironmentStore = EnvironmentStore()) {
        self.store = store
    }

    // MARK: - Lifecycle

    /// Loads environments, migrates old layout snapshots once, and starts the automatic hooks
    /// (launch, display change, wake, Space change). Idempotent. Main thread.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isRunning else { return }
        isRunning = true
        store.migrateLegacyLayouts()
        // Repeats of the same monitors left by earlier builds go to `superseded/` (never deleted).
        store.consolidateMigratedDuplicates()
        reload()

        EnvironmentNotifier.shared.onApply = { [weak self] id in self?.apply(id: id, trigger: .manual("notification")) }
        EnvironmentNotifier.shared.onUpdate = { [weak self] id, placementID, windowID in
            self?.updatePlacementFromLive(environmentID: id, placementID: placementID, windowID: windowID)
        }
        EnvironmentNotifier.shared.configure()

        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            self?.scheduleEvaluation(reason: "displays changed", delay: 2.5)
        })
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            self?.scheduleEvaluation(reason: "woke up", delay: 3)
        })
        workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            self?.scheduleSpaceChange()
        })

        // Same delay as the layout keeper's launch restore: menu bar settled, first interaction done.
        scheduleEvaluation(reason: "launch", delay: 8)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tokens.forEach(NotificationCenter.default.removeObserver)
        workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens.removeAll()
        workspaceTokens.removeAll()
        settleWork?.cancel()
        spaceWork?.cancel()
        session?.cancel()
        deferredApply = nil
        EnvironmentEnforcer.shared.deactivate()
    }

    func reload() {
        environments = store.loadAll()
        currentDisplays = Self.sample?.displays ?? EnvironmentPlatform.displays()
        // An apply in flight holds the copy it started with. If the file changed under it (edited
        // by another path or by hand), stop it: its result must not be written back.
        if let session, environments.first(where: { $0.id == session.environment.id })?.updatedAt != session.environment.updatedAt {
            session.cancel()
        }
        if let active = activeEnvironmentID, !environments.contains(where: { $0.id == active }) {
            activeEnvironmentID = nil
            EnvironmentEnforcer.shared.deactivate()
        }
    }

    // MARK: - Queries

    func environment(_ id: String) -> EnvironmentSetup? { environments.first { $0.id == id } }

    /// By id, then by name (case and accent insensitive) — what deep links use.
    func environment(named value: String) -> EnvironmentSetup? {
        if let byID = environment(value) { return byID }
        let wanted = EnvironmentCore.normalized(value)
        return environments.first { EnvironmentCore.normalized($0.name) == wanted }
    }

    func match(for environment: EnvironmentSetup) -> DisplayMatch {
        EnvironmentCore.match(saved: environment.fingerprint, current: currentDisplays)
    }

    /// The environment that fits the connected monitors best (any apply mode).
    func bestMatch() -> (environment: EnvironmentSetup, match: DisplayMatch)? {
        let candidates = environments.map { (id: $0.id, displays: $0.fingerprint, lastApplied: $0.lastAppliedAt) }
        guard let best = EnvironmentCore.best(candidates, current: currentDisplays),
              let environment = environment(best.id) else { return nil }
        return (environment, best.match)
    }

    /// True when an environment that applies itself (automatic or ask) owns the connected
    /// monitors. `DisplayLayoutKeeper` then skips its own automatic snapshot restore so the two
    /// never fight over the same windows. False while the module is turned off (it is not
    /// applying anything) and true while an apply runs.
    func claimsCurrentArrangement() -> Bool {
        let displays = Thread.isMainThread ? EnvironmentPlatform.displays() : currentDisplays
        return Self.claims(environments, displays: displays, isRunning: isRunning, isApplying: applyingID != nil)
    }

    /// The rule behind `claimsCurrentArrangement`, without touching the screen (testable).
    static func claims(_ environments: [EnvironmentSetup], displays: [DisplayDescriptor],
                       isRunning: Bool, isApplying: Bool = false) -> Bool {
        guard isRunning else { return false }
        if isApplying { return true }
        return environments.contains { environment in
            environment.applyMode != .never
                && EnvironmentCore.match(saved: environment.fingerprint, current: displays).quality.allowsAutomaticApply
        }
    }

    // MARK: - Editing

    /// Writes the environment and makes it the in-memory copy. Returns false (and writes nothing)
    /// when the file was written by a newer build: rewriting it would drop the fields this build
    /// does not know (and `EnvironmentStore.save` would stamp the old version over it).
    @discardableResult
    func save(_ environment: EnvironmentSetup) -> Bool {
        guard !environment.isFromNewerBuild else {
            EnvironmentPlatform.log("not saving “\(environment.name)”: the file was written by a newer AltSpace")
            return false
        }
        // The person edited the environment while an apply of it was running: the edit wins, the
        // apply stops instead of finishing over it.
        if applyingID == environment.id { session?.cancel() }
        var copy = environment
        copy.updatedAt = Date()
        do {
            try store.save(copy)
        } catch {
            EnvironmentPlatform.log("save failed: \(error.localizedDescription)")
        }
        if let index = environments.firstIndex(where: { $0.id == copy.id }) {
            environments[index] = copy
        } else {
            environments.append(copy)
            environments.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        if activeEnvironmentID == copy.id { EnvironmentEnforcer.shared.activate(copy) }
        return true
    }

    func delete(id: String) {
        if applyingID == id { session?.cancel() }
        store.delete(id: id)
        environments.removeAll { $0.id == id }
        pending.removeAll { $0.environmentID == id }
        if activeEnvironmentID == id {
            activeEnvironmentID = nil
            EnvironmentEnforcer.shared.deactivate()
        }
        if suggestion?.environmentID == id { suggestion = nil }
        if deferredApply?.id == id { deferredApply = nil }
    }

    @discardableResult
    func duplicate(id: String) -> EnvironmentSetup? {
        guard var copy = environment(id) else { return nil }
        copy.id = UUID().uuidString
        copy.name = EnvironmentStore.uniqueName(String(localized: "\(copy.name) copy"), existing: environments.map(\.name))
        copy.createdAt = Date()
        copy.lastAppliedAt = nil
        copy.source = nil
        save(copy)
        return copy
    }

    func exportEnvironment(id: String, to url: URL) throws {
        guard let environment = environment(id) else { return }
        try store.export(environment, to: url)
    }

    @discardableResult
    func importEnvironment(from url: URL) throws -> EnvironmentSetup {
        let imported = try store.importEnvironment(from: url, existingNames: environments.map(\.name))
        environments.append(imported)
        environments.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return imported
    }

    /// Environments for the same monitors, for the "Merge duplicates" control.
    var duplicateGroups: [[EnvironmentSetup]] { EnvironmentConsolidation.duplicateGroups(environments) }

    /// Keeps `id` and moves the other environments for the same monitors into
    /// `environments/superseded/` (nothing is deleted). Returns how many were moved.
    @discardableResult
    func mergeDuplicates(keeping id: String) -> Int {
        let moved = store.mergeDuplicates(keeping: id)
        if moved > 0 { reload() }
        return moved
    }

    /// Imports layout snapshots that appeared after the first migration (new arrangements).
    @discardableResult
    func importOldLayouts() -> Int {
        let created = store.migrateLegacyLayouts(manual: true)
        if !created.isEmpty { reload() }
        return created.count
    }

    // MARK: - Capture

    /// Reads the current setup. Not saved: Settings shows it as a preview first. With
    /// `previous`, keeps its identity (name, icon, modes, rules, apps), its edited title patterns
    /// and turned-off windows, and the displays that are not connected right now. Main thread.
    func capture(name: String, options: EnvironmentCaptureOptions = EnvironmentCaptureOptions(),
                 previous: EnvironmentSetup? = nil) -> EnvironmentSetup {
        let topology = EnvironmentPlatform.topology()
        currentDisplays = topology.displays
        let windows = options.includeWindows ? EnvironmentPlatform.liveWindows(topology: topology) : []
        var oldPlacements: [WindowPlacement] = previous?.displays.flatMap { $0.spaces.flatMap(\.windows) } ?? []

        var displays: [EnvironmentDisplay] = []
        for descriptor in EnvironmentCore.sortedForCapture(topology.displays) {
            if let only = options.displayUUIDs, !only.contains(descriptor.uuid) { continue }
            var spaces: [EnvironmentSpace] = []
            for space in topology.desktops(on: descriptor.uuid) {
                let meta = options.includeMetadata ? EnvironmentPlatform.metadata(of: space) : nil
                let onSpace = windows
                    .filter { $0.spaceIDs == [space.id] && !options.excludedBundleIDs.contains($0.bundleID)
                        && $0.frame.width >= 80 && $0.frame.height >= 60 }
                    .sorted { ($0.bundleID, $0.id) < ($1.bundleID, $1.id) }
                var indexByBundle: [String: Int] = [:]
                var placements: [WindowPlacement] = []
                for window in onSpace {
                    let index = indexByBundle[window.bundleID, default: 0]
                    indexByBundle[window.bundleID] = index + 1
                    var placement = WindowPlacement(bundleID: window.bundleID, appName: window.appName, title: window.title,
                                                    windowIndex: index, frame: window.frame,
                                                    relative: EnvironmentCore.relative(window.frame, in: descriptor.visibleFrame),
                                                    snapSlot: EnvironmentCore.detectSlot(window.frame, in: descriptor.visibleFrame))
                    if let old = oldPlacements.firstIndex(where: {
                        $0.bundleID == window.bundleID && EnvironmentCore.titleMatches($0.titleMatch, window.title)
                    }) {
                        let kept = oldPlacements.remove(at: old)
                        placement.id = kept.id
                        placement.titleMatch = kept.titleMatch.kind == .exact
                            ? TitleMatch(kind: .exact, value: window.title) : kept.titleMatch
                        placement.fallbackToIndex = kept.fallbackToIndex
                        placement.enabled = kept.enabled
                    }
                    placements.append(placement)
                }
                spaces.append(EnvironmentSpace(position: space.position, spaceUUID: space.uuid,
                                               name: meta?.name, symbol: meta?.symbol, color: meta?.color,
                                               note: meta?.note, windows: placements))
            }
            displays.append(EnvironmentDisplay(descriptor: descriptor, spaces: spaces))
        }

        guard var environment = previous else {
            let apps = options.launchBundleIDs.sorted().map {
                LaunchApp(bundleID: $0, name: EnvironmentPlatform.appName(bundleID: $0))
            }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return EnvironmentSetup(name: EnvironmentStore.uniqueName(trimmed.isEmpty ? String(localized: "Environment") : trimmed,
                                                                      existing: environments.map(\.name)),
                                    icon: Self.suggestedIcon(for: topology.displays), displays: displays, apps: apps,
                                    source: "captured")
        }
        // Keep the displays of `previous` that are not connected now (an update made at a partial
        // match must not erase the other monitor's Spaces).
        let match = EnvironmentCore.match(saved: environment.fingerprint, current: topology.displays)
        let kept = environment.displays.filter { match.mapping[$0.descriptor.uuid] == nil }
        // Rules pointing at a mapped display follow it to its current uuid.
        for index in environment.rules.indices {
            if let mapped = match.mapping[environment.rules[index].displayUUID] { environment.rules[index].displayUUID = mapped }
        }
        environment.displays = displays + kept
        environment.updatedAt = Date()
        return environment
    }

    @discardableResult
    func saveCurrentAsNew(name: String, options: EnvironmentCaptureOptions = EnvironmentCaptureOptions()) -> EnvironmentSetup {
        let environment = capture(name: name, options: options)
        save(environment)
        markActive(id: environment.id)
        EnvironmentPlatform.log("saved “\(environment.name)”: \(environment.displays.count) displays, \(environment.spaceCount) Spaces, \(environment.windowCount) windows")
        return environment
    }

    @discardableResult
    func updateFromCurrent(id: String) -> EnvironmentSetup? {
        guard let previous = environment(id) else { return nil }
        let updated = capture(name: previous.name, previous: previous)
        save(updated)
        if suggestion?.environmentID == id, case .update = suggestion?.kind { suggestion = nil }
        EnvironmentPlatform.log("updated “\(updated.name)” from current: \(updated.windowCount) windows")
        return updated
    }

    /// Makes an environment the active one (enforcement target) without moving anything — used
    /// right after saving the current setup, which by definition is already in place.
    func markActive(id: String) {
        guard let environment = environment(id) else { return }
        activeEnvironmentID = id
        EnvironmentEnforcer.shared.activate(environment)
    }

    private static func suggestedIcon(for displays: [DisplayDescriptor]) -> String {
        if displays.count == 1, displays.first?.isBuiltin == true { return "laptopcomputer" }
        return displays.count > 1 ? "display.2" : "desktopcomputer"
    }

    // MARK: - Apply

    /// Applies an environment. Manual triggers may add Spaces, launch-and-activate apps, drag
    /// windows across Spaces and fall back to another display for a missing one; automatic
    /// triggers stay silent and queue what they cannot do silently. Main thread.
    func apply(id: String, trigger: ApplyTrigger, completion: ((EnvironmentApplyReport) -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let environment = environment(id) else { return }
        var report = EnvironmentApplyReport(environmentID: id, name: environment.name, trigger: trigger.reason)
        guard applyingID == nil else {
            if !trigger.isManual, deferredApply == nil {
                // A monitor came back while another environment was being applied: run it when
                // that one ends instead of dropping it until the next display change.
                deferredApply = (id, trigger)
                EnvironmentPlatform.log("apply “\(environment.name)” queued (\(trigger.reason)): another apply is running")
            } else {
                EnvironmentPlatform.log("apply “\(environment.name)” ignored (\(trigger.reason)): another apply is running")
            }
            return
        }
        guard EnvironmentPlatform.isTrusted else {
            report.error = String(localized: "AltSpace needs Accessibility to place windows.")
            finish(report, session: nil, trigger: trigger, completion: completion)
            return
        }

        let session = beginApply(environment)
        pendingGeneration += 1
        pending.removeAll()
        EnvironmentEnforcer.shared.suspend()
        let manual = trigger.isManual
        EnvironmentPlatform.log("apply “\(environment.name)” (\(trigger.reason), \(manual ? "manual" : "silent"))")

        let first = plan(environment, allowFallback: manual)
        report.quality = first.plan.match.quality
        let mayCreate = manual || environment.createSpacesAutomatically
        if !mayCreate { report.spacesMissing = first.plan.spacesToCreate.values.reduce(0, +) }

        createSpaces(mayCreate ? first.plan.spacesToCreate : [:], session: session) { [weak self] created, failed in
            guard let self else { return }
            report.spacesCreated = created
            report.spacesMissing += failed
            // The environment may be gone by now: do not launch apps or move windows for it.
            guard !session.isCancelled else {
                return self.finish(report, session: session, trigger: trigger, completion: completion)
            }

            let second = self.plan(environment, allowFallback: manual)
            report.metadataApplied = second.plan.metadata.filter { EnvironmentPlatform.applyMetadata($0) }.count
            if report.metadataApplied > 0 { SpacesModel.shared.invalidateState() }

            self.launch(second.plan.appsToLaunch, activate: manual) { launched, failures in
                report.appsLaunched = launched.map(\.name)
                report.appFailures = failures
                guard !session.isCancelled else {
                    return self.finish(report, session: session, trigger: trigger, completion: completion)
                }
                let placedBundles = Set(environment.displays.flatMap { $0.spaces.flatMap { $0.windows.map(\.bundleID) } })
                let waitFor = Set(launched.map(\.bundleID)).intersection(placedBundles)
                self.waitForWindows(of: waitFor, timeout: 10) {
                    guard !session.isCancelled else {
                        return self.finish(report, session: session, trigger: trigger, completion: completion)
                    }
                    let final = self.plan(environment, allowFallback: manual)
                    self.place(final.plan, topology: final.topology, session: session, silent: !manual) { items, queued in
                        report.items = items
                        self.pending = queued
                        self.finish(report, session: session, trigger: trigger, completion: completion)
                    }
                }
            }
        }
    }

    /// Marks an environment as being applied and returns the session that decides, at the end,
    /// whether the result may be written back. Main thread.
    func beginApply(_ environment: EnvironmentSetup) -> EnvironmentApplySession {
        applyToken += 1
        let session = EnvironmentApplySession(token: applyToken, environment: environment)
        self.session = session
        applyingID = environment.id
        return session
    }

    private func plan(_ environment: EnvironmentSetup, allowFallback: Bool) -> (plan: ApplyPlan, topology: LiveTopology) {
        let topology = EnvironmentPlatform.topology()
        currentDisplays = topology.displays
        let windows = EnvironmentPlatform.liveWindows(topology: topology)
        let plan = EnvironmentCore.plan(environment, topology: topology, windows: windows,
                                        runningBundleIDs: EnvironmentPlatform.runningBundleIDs(),
                                        allowFallback: allowFallback)
        return (plan, topology)
    }

    /// Ends an apply. The result is written back only when the environment is still the exact
    /// copy the apply started with: a delete or an edit during the 10–25 s it takes wins over it.
    /// Internal so `runtimeSelfTest` can exercise the whole write-back path.
    func finish(_ report: EnvironmentApplyReport, session: EnvironmentApplySession?, trigger: ApplyTrigger,
                completion: ((EnvironmentApplyReport) -> Void)?) {
        var report = report
        // A late callback from an apply that was abandoned must not end a newer one.
        if let session, let running = self.session, running.token != session.token { return }
        applyingID = nil
        self.session = nil
        lastApplyFinishedAt = Date()
        let resolution = session?.resolve(in: environments) ?? .cancelled

        if report.error == nil, let environment = session?.environment, !resolution.isAbandoned {
            var updated = environment
            updated.lastAppliedAt = Date()
            // A file from a newer build is never rewritten (it would lose the newer fields).
            if !updated.isFromNewerBuild { try? store.save(updated) }
            if let index = environments.firstIndex(where: { $0.id == updated.id }) { environments[index] = updated }
            activeEnvironmentID = updated.id
            if !trigger.isManual { lastAutomaticApply[updated.id] = Date() }
            if suggestion?.environmentID == updated.id, case .apply = suggestion?.kind { suggestion = nil }
            EnvironmentEnforcer.shared.activate(updated)
            EnvironmentPlatform.log("applied “\(updated.name)” (\(trigger.reason)): \(report.summary)")
        } else {
            if report.error == nil { report.error = resolution.message(environment: report.name) }
            // Whatever the apply queued belongs to a plan nobody is applying any more.
            pendingGeneration += 1
            pending.removeAll()
            if environment(report.environmentID) != nil { EnvironmentEnforcer.shared.resume() }
            EnvironmentPlatform.log("apply “\(report.name)” (\(trigger.reason)) discarded: \(report.error ?? "")")
        }
        lastReport = report
        for item in report.items where !item.outcome.isSuccess {
            EnvironmentPlatform.log("  \(item.appName) “\(item.title)” → \(item.spaceLabel): \(item.outcome.label)")
        }
        if isRunning { SpacesModel.shared.refresh() }
        completion?(report)
        runDeferredApply()
    }

    /// Runs the automatic apply that became due while this one was running (P2-4).
    private func runDeferredApply() {
        guard let deferred = deferredApply else { return }
        deferredApply = nil
        guard isRunning else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.applyingID == nil else { return }
            self.apply(id: deferred.id, trigger: deferred.trigger)
        }
    }

    /// One desktop at a time (Mission Control is driven for each), at most 8 per apply; stops when
    /// the apply is abandoned (the environment deleted or edited meanwhile).
    private func createSpaces(_ wanted: [String: Int], session: EnvironmentApplySession,
                              completion: @escaping (Int, Int) -> Void) {
        EnvironmentCore.createSpacesSequentially(
            wanted, isCancelled: { session.isCancelled },
            create: { display, done in EnvironmentPlatform.createSpace(on: display, completion: done) },
            schedule: { step in DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: step) },
            log: { EnvironmentPlatform.log($0) },
            completion: completion)
    }

    private func launch(_ apps: [LaunchApp], activate: Bool, completion: @escaping ([LaunchApp], [String]) -> Void) {
        guard !apps.isEmpty else { return completion([], []) }
        var launched: [LaunchApp] = []
        var failures: [String] = []
        let group = DispatchGroup()
        for app in apps {
            group.enter()
            EnvironmentPlatform.launch(app, activate: activate) { error in
                if let error { failures.append(error) } else { launched.append(app) }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(launched, failures) }
    }

    private func waitForWindows(of bundleIDs: Set<String>, timeout: TimeInterval, then: @escaping () -> Void) {
        guard !bundleIDs.isEmpty else { return then() }
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            let have = Set(EnvironmentPlatform.liveWindows(topology: EnvironmentPlatform.topology()).map(\.bundleID))
            if bundleIDs.isSubset(of: have) || Date() > deadline {
                // Apps restore their windows over a moment; let them settle before matching.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: then)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: poll)
            }
        }
        poll()
    }

    /// Human label per Space id ("Code — Desktop 2 on LC27T55"), computed on main.
    private func spaceLabels(_ topology: LiveTopology) -> [CGSSpaceID: String] {
        var labels: [CGSSpaceID: String] = [:]
        let refs = CGS.shared.spaces()
        for space in topology.spaces {
            guard let ref = refs.first(where: { $0.id == space.id }) else { continue }
            let display = topology.display(space.displayUUID)?.name ?? ref.displayName
            labels[space.id] = String(localized: "\(Store.shared.name(for: ref)) on \(display)")
        }
        return labels
    }

    private func place(_ plan: ApplyPlan, topology: LiveTopology, session: EnvironmentApplySession, silent: Bool,
                       completion: @escaping ([EnvironmentApplyItem], [PendingPlacement]) -> Void) {
        let labels = spaceLabels(topology)
        workQueue.async { [weak self] in
            guard let self else { return }
            let result = self.runPlacements(plan, session: session, labels: labels) { planned in
                self.execute(planned, topology: topology, session: session, silent: silent, labels: labels)
            }
            DispatchQueue.main.async { completion(result.items, result.queued) }
        }
    }

    /// The placement loop, on `workQueue`. `perform` is the only thing that touches a window, so
    /// the loop can be exercised without a screen (see `runtimeSelfTest`). It stops at the first
    /// placement after the apply was cancelled: an environment deleted or edited mid-apply must
    /// not keep moving windows.
    func runPlacements(_ plan: ApplyPlan, session: EnvironmentApplySession, labels: [CGSSpaceID: String],
                       perform: (PlannedPlacement) -> (outcome: PlacementOutcome, pending: PendingPlacement?))
        -> (items: [EnvironmentApplyItem], queued: [PendingPlacement]) {
        var items: [EnvironmentApplyItem] = []
        var queued: [PendingPlacement] = []
        for planned in plan.placements {
            guard !session.isCancelled else {
                EnvironmentPlatform.log("apply “\(session.environment.name)” stopped: the environment changed while it was being applied")
                break
            }
            let outcome: PlacementOutcome
            if let decided = planned.decided {
                outcome = decided
            } else {
                let result = perform(planned)
                outcome = result.outcome
                if let pending = result.pending { queued.append(pending) }
            }
            let label = planned.targetSpace.flatMap { labels[$0.id] }
                ?? String(localized: "Desktop \(planned.savedPosition) of a display that is not connected")
            items.append(EnvironmentApplyItem(id: planned.placement.id, appName: planned.placement.appName,
                                              title: planned.placement.title, spaceLabel: label, outcome: outcome))
        }
        return (items, queued)
    }

    /// One placement, on `workQueue` (moves block; AX writes hop to main).
    private func execute(_ planned: PlannedPlacement, topology: LiveTopology, session: EnvironmentApplySession,
                         silent: Bool, labels: [CGSSpaceID: String])
        -> (outcome: PlacementOutcome, pending: PendingPlacement?) {
        if let decided = planned.decided { return (decided, nil) }
        guard let window = planned.window, let space = planned.targetSpace else { return (.skipped(.noMatchingWindow), nil) }

        var frame = planned.targetFrame
        if let slot = planned.placement.snapSlot, let visible = topology.display(space.displayUUID)?.visibleFrame {
            frame = DispatchQueue.main.sync { EnvironmentPlatform.snapFrame(slot: slot, visible: visible, current: window.frame) } ?? frame
        }
        let needsFrame = frame.map { EnvironmentCore.distance(window.frame, $0) >= EnvironmentCore.frameTolerance } ?? false
        let needsMove = !window.spaceIDs.contains(space.id)
        guard needsMove || needsFrame else { return (.alreadyThere, nil) }
        // The environment may have been deleted or edited while the previous window was moving.
        guard !session.isCancelled else { return (.skipped(.cancelled), nil) }

        EnvironmentEnforcer.shared.noteOwnWrite(window.id)
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let windowDisplay = topology.displays.first { $0.frame.contains(center) }?.uuid
        let windowVisible = !Set(window.spaceIDs).isDisjoint(with: topology.currentSpaceIDs)
        var frameDone = !needsFrame

        // Same display: set the frame while the window is still reachable, then carry it over
        // (process assignment keeps the frame). Another display: the move itself repositions it.
        if needsMove, needsFrame, windowVisible, windowDisplay == space.displayUUID, let frame {
            frameDone = DispatchQueue.main.sync { EnvironmentPlatform.setFrame(frame, of: window) }
        }

        if needsMove {
            switch EnvironmentPlatform.move(window, to: space, silent: silent) {
            case .success:
                break
            case .failure(let error) where error.isBenign:
                break
            case .failure(.fullscreen):
                return (.skipped(.fullscreen), nil)
            case .failure(let error) where EnvironmentPlatform.isNotSilentRefusal(error):
                let here = window.spaceIDs.first ?? space.id
                let destination = labels[here] ?? String(localized: "its Space")
                return (.pendingVisit(String(localized: "needs a drag; placed when you visit \(destination)")),
                        PendingPlacement(kind: .move, environmentID: session.environment.id,
                                         placementID: planned.placement.id, window: window, targetSpace: space,
                                         frame: frameDone ? nil : frame, actOnSpaceID: here))
            case .failure(let error):
                EnvironmentPlatform.log("move \(window.appName) “\(window.title)” refused: \(error.localizedDescription)")
                return (.skipped(.moveRefused), nil)
            }
        }

        if !frameDone, let frame {
            // The move may have taken seconds (titlebar drag): check again before writing.
            guard !session.isCancelled else { return (.skipped(.cancelled), nil) }
            EnvironmentEnforcer.shared.noteOwnWrite(window.id)
            if DispatchQueue.main.sync(execute: { EnvironmentPlatform.setFrame(frame, of: window) }) {
                frameDone = true
            } else if topology.currentSpaceIDs.contains(space.id) && !needsMove {
                return (.skipped(.frameRefused), nil)
            } else {
                let destination = labels[space.id] ?? String(localized: "its Space")
                return (.pendingVisit(String(localized: "frame set when you open \(destination)")),
                        PendingPlacement(kind: .frame, environmentID: session.environment.id,
                                         placementID: planned.placement.id, window: window, targetSpace: space,
                                         frame: frame, actOnSpaceID: space.id))
            }
        }
        return (.placed, nil)
    }

    // MARK: - Pending placements

    private func scheduleSpaceChange() {
        guard !pending.isEmpty else { return }
        spaceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runPending() }
        spaceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    /// Runs the queued placements whose Space is visible now. Never while the person is
    /// dragging or an AltSpace panel is open (it retries a little later).
    private func runPending() {
        pending.removeAll { Date().timeIntervalSince($0.created) > 30 * 60 || $0.attempts >= 3 }
        guard !pending.isEmpty, applyingID == nil else { return }
        if EnvironmentPlatform.personIsBusy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.runPending() }
            return
        }
        let visible = Set(CGS.shared.displays().map(\.currentSpaceID))
        let due = pending.filter { visible.contains($0.actOnSpaceID) }
        guard !due.isEmpty else { return }
        pending.removeAll { item in due.contains(item) }

        var retry: [PendingPlacement] = []
        for var item in due where item.kind == .frame {
            guard let frame = item.frame else { continue }
            EnvironmentEnforcer.shared.noteOwnWrite(item.window.id)
            if EnvironmentPlatform.setFrame(frame, of: item.window) {
                EnvironmentPlatform.log("pending frame placed: \(item.window.appName) “\(item.window.title)”")
            } else {
                item.attempts += 1
                retry.append(item)
            }
        }
        pending.append(contentsOf: retry)

        let moves = due.filter { $0.kind == .move }
        guard !moves.isEmpty else { return }
        // If an apply starts while these moves run, its queue replaces the pending list; the
        // follow-ups of this older generation must not be appended into it.
        let generation = pendingGeneration
        workQueue.async { [weak self] in
            var followUps: [PendingPlacement] = []
            for var item in moves {
                EnvironmentEnforcer.shared.noteOwnWrite(item.window.id)
                // The person is on the window's Space now: the drag strategy is allowed, and the
                // mover puts their Space back afterwards.
                switch EnvironmentPlatform.move(item.window, to: item.targetSpace, silent: false) {
                case .success, .failure(.sameSpace):
                    EnvironmentPlatform.log("pending move placed: \(item.window.appName) “\(item.window.title)”")
                    if let frame = item.frame {
                        followUps.append(PendingPlacement(kind: .frame, environmentID: item.environmentID,
                                                          placementID: item.placementID, window: item.window,
                                                          targetSpace: item.targetSpace, frame: frame,
                                                          actOnSpaceID: item.targetSpace.id))
                    }
                case .failure(.noSuchWindow):
                    break
                case .failure(let error):
                    EnvironmentPlatform.log("pending move failed: \(item.window.appName): \(error.localizedDescription)")
                    item.attempts += 1
                    followUps.append(item)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingGeneration == generation else { return }
                self.pending.append(contentsOf: followUps)
            }
        }
    }

    // MARK: - Automatic apply

    private func scheduleEvaluation(reason: String, delay: TimeInterval) {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.evaluateDisplays(reason: reason) }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func signature(_ displays: [DisplayDescriptor]) -> String {
        displays.map { "\($0.uuid)@\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width))x\(Int($0.frame.height))" }
            .sorted().joined(separator: "|")
    }

    /// Looks at the connected monitors and acts per the matching environment's mode.
    func evaluateDisplays(reason: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        currentDisplays = EnvironmentPlatform.displays()
        let signature = Self.signature(currentDisplays)

        // Enforcement only while the active environment's monitors are connected.
        if let active = activeEnvironmentID.flatMap({ environment($0) }), !match(for: active).quality.allowsAutomaticApply {
            EnvironmentPlatform.log("“\(active.name)” is no longer connected; enforcement paused")
            activeEnvironmentID = nil
            EnvironmentEnforcer.shared.deactivate()
        }
        pending.removeAll { item in !currentDisplays.contains { $0.uuid == item.targetSpace.displayUUID } }

        let candidates = environments.filter { $0.applyMode != .never }
            .map { (id: $0.id, displays: $0.fingerprint, lastApplied: $0.lastAppliedAt) }
        guard let best = EnvironmentCore.best(candidates, current: currentDisplays),
              best.match.quality.allowsAutomaticApply,
              let environment = environment(best.id) else {
            if case .apply = suggestion?.kind { suggestion = nil }
            return
        }

        switch environment.applyMode {
        case .automatic:
            if let last = lastAutomaticApply[environment.id], Date().timeIntervalSince(last) < 20 { return }
            guard EnvironmentCore.shouldReapply(reason: reason, signature: signature, lastSignature: lastAutomaticSignature,
                                                activeID: activeEnvironmentID, candidateID: environment.id) else { return }
            if EnvironmentPlatform.personIsBusy, busyRetries < 6 {
                busyRetries += 1
                scheduleEvaluation(reason: reason, delay: 3)
                return
            }
            busyRetries = 0
            lastAutomaticSignature = signature
            apply(id: environment.id, trigger: .automatic(reason))
        case .ask:
            // Waking with the same monitors is not news; a new arrangement is.
            if lastAskedSignature == signature, activeEnvironmentID == environment.id || reason == "woke up" { return }
            lastAskedSignature = signature
            suggestion = EnvironmentSuggestion(environmentID: environment.id, name: environment.name,
                                               kind: .apply(best.match.quality))
            EnvironmentNotifier.shared.askToApply(environment, quality: best.match.quality)
            EnvironmentPlatform.log("asking to apply “\(environment.name)” (\(reason), \(best.match.quality.label))")
        case .never:
            break
        }
    }

    // MARK: - Suggestions

    func acceptSuggestion() {
        guard let suggestion else { return }
        self.suggestion = nil
        switch suggestion.kind {
        case .apply:
            apply(id: suggestion.environmentID, trigger: .manual("suggestion"))
        case .update(let placementID, let windowID, _):
            updatePlacementFromLive(environmentID: suggestion.environmentID, placementID: placementID, windowID: windowID)
        }
    }

    func dismissSuggestion() { suggestion = nil }

    /// Called by the enforcer when the person moved a placed window (policy `.offerUpdate`).
    func offerUpdate(environment: EnvironmentSetup, placement: WindowPlacement, windowID: CGWindowID) {
        suggestion = EnvironmentSuggestion(environmentID: environment.id, name: environment.name,
                                           kind: .update(placementID: placement.id, windowID: windowID, appName: placement.appName))
        EnvironmentNotifier.shared.offerUpdate(environment, placement: placement, windowID: windowID)
    }

    /// Re-records one placement from where its window is now (frame, Space, display).
    func updatePlacementFromLive(environmentID: String, placementID: String, windowID: CGWindowID) {
        guard var environment = environment(environmentID) else { return }
        let topology = EnvironmentPlatform.topology()
        guard let window = EnvironmentPlatform.liveWindows(topology: topology).first(where: { $0.id == windowID }),
              let spaceID = window.spaceIDs.first, let space = topology.space(id: spaceID),
              let currentDisplay = topology.display(space.displayUUID) else { return }
        let match = EnvironmentCore.match(saved: environment.fingerprint, current: topology.displays)
        guard let savedDisplayUUID = match.mapping.first(where: { $0.value == currentDisplay.uuid })?.key,
              let displayIndex = environment.displays.firstIndex(where: { $0.descriptor.uuid == savedDisplayUUID }) else { return }

        var placement: WindowPlacement?
        for d in environment.displays.indices {
            for s in environment.displays[d].spaces.indices {
                if let w = environment.displays[d].spaces[s].windows.firstIndex(where: { $0.id == placementID }) {
                    placement = environment.displays[d].spaces[s].windows.remove(at: w)
                }
            }
        }
        guard var updated = placement else { return }
        updated.frame = window.frame
        updated.relative = EnvironmentCore.relative(window.frame, in: currentDisplay.visibleFrame)
        updated.snapSlot = EnvironmentCore.detectSlot(window.frame, in: currentDisplay.visibleFrame)
        // The saved display's geometry follows the monitor as it is now.
        environment.displays[displayIndex].descriptor.frame = currentDisplay.frame
        environment.displays[displayIndex].descriptor.visibleFrame = currentDisplay.visibleFrame
        if let s = environment.displays[displayIndex].spaces.firstIndex(where: { $0.position == space.position }) {
            environment.displays[displayIndex].spaces[s].windows.append(updated)
        } else {
            environment.displays[displayIndex].spaces.append(EnvironmentSpace(position: space.position, spaceUUID: space.uuid,
                                                                              windows: [updated]))
            environment.displays[displayIndex].spaces.sort { $0.position < $1.position }
        }
        save(environment)
        EnvironmentPlatform.log("updated “\(environment.name)”: \(updated.appName) “\(updated.title)” now at \(window.frame)")
    }
}

// MARK: - Self test (runtime rules, no screen and no Accessibility needed)

extension EnvironmentManager {

    /// What cannot be checked from pure types: that an apply whose environment is deleted or
    /// edited mid-flight writes nothing back and touches no window, that building the menu has no
    /// side effect, that a file from a newer build is not downgraded, and the keeper's guards.
    /// Called from `EnvironmentCore.selfTest()` (`--environments-selftest`).
    static func runtimeSelfTest() -> [(passed: Bool, name: String, detail: String)] {
        var results: [(passed: Bool, name: String, detail: String)] = []
        func check(_ passed: Bool, _ name: String, _ detail: String = "") {
            results.append((passed, name, detail))
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-environments-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = EnvironmentStore(directory: root.appendingPathComponent("environments"))
        let manager = EnvironmentManager(store: store)
        manager.reload()

        // A one-display environment with two windows, and the same windows on another Space now:
        // applying it has to move both.
        let display = DisplayDescriptor(uuid: "ST-1", name: "Self-test display",
                                        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                        visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
        func environment(_ name: String, mode: AutoApplyMode = .never) -> EnvironmentSetup {
            EnvironmentSetup(name: name, displays: [
                EnvironmentDisplay(descriptor: display, spaces: [
                    EnvironmentSpace(position: 1, spaceUUID: "s-1", windows: [
                        WindowPlacement(id: "W1", bundleID: "com.example.app", appName: "Example", title: "Doc",  // l10n-ignore
                                        frame: CGRect(x: 0, y: 25, width: 700, height: 800), relative: .zero),
                        WindowPlacement(id: "W2", bundleID: "com.example.app", appName: "Example", title: "Sheet",  // l10n-ignore
                                        windowIndex: 1, frame: CGRect(x: 720, y: 25, width: 700, height: 800),
                                        relative: .zero),
                    ]),
                ]),
            ], applyMode: mode)
        }
        let target: CGSSpaceID = 7
        let elsewhere: CGSSpaceID = 9
        let topology = LiveTopology(
            displays: [display],
            spaces: [LiveSpace(id: target, uuid: "s-1", displayUUID: "ST-1", position: 1, isFullscreen: false,
                               key: "space:s-1"),
                     LiveSpace(id: elsewhere, uuid: "s-2", displayUUID: "ST-1", position: 2, isFullscreen: false,
                               key: "space:s-2")],
            currentSpaceIDs: [target])
        let liveWindows = [
            LiveWindow(id: 42, pid: 100, bundleID: "com.example.app", appName: "Example", title: "Doc",  // l10n-ignore
                       frame: CGRect(x: 0, y: 25, width: 700, height: 800), spaceIDs: [elsewhere]),
            LiveWindow(id: 43, pid: 100, bundleID: "com.example.app", appName: "Example", title: "Sheet",  // l10n-ignore
                       frame: CGRect(x: 720, y: 25, width: 700, height: 800), spaceIDs: [elsewhere]),
        ]
        func plan(for environment: EnvironmentSetup) -> ApplyPlan {
            EnvironmentCore.plan(environment, topology: topology, windows: liveWindows,
                                 runningBundleIDs: ["com.example.app"], allowFallback: false)
        }

        // 1) Deleted while it is being applied ------------------------------------------------
        let doomed = environment("Apagar durante o apply")
        manager.save(doomed)
        let started = manager.environment(doomed.id) ?? doomed
        let file = store.url(for: doomed.id)
        check(FileManager.default.fileExists(atPath: file.path), "apply: the environment is on disk before it starts")

        let doomedPlan = plan(for: started)
        check(doomedPlan.placements.count == 2 && doomedPlan.placements.allSatisfy { $0.decided == nil },
              "apply: the self-test plan has two windows to move", "\(doomedPlan.placements.map(\.decided))")

        let session = manager.beginApply(started)
        check(manager.isApplying && manager.suppressesLayoutAutosave,
              "apply: isApplying and the keeper's autosave are on while it runs")

        var touched: [String] = []
        let run = manager.runPlacements(doomedPlan, session: session, labels: [:]) { planned in
            touched.append(planned.placement.title)
            // The person deletes the environment (Settings, confirmed) while the first window moves.
            if touched.count == 1 { manager.delete(id: started.id) }
            return (.placed, nil)
        }
        check(touched == ["Doc"], "apply: no window is touched after the environment is deleted", "\(touched)")
        check(run.items.count == 1 && run.queued.isEmpty, "apply: the loop stops at the deletion", "\(run.items.count)")
        check(!FileManager.default.fileExists(atPath: file.path), "apply: deleting during an apply removes the file")
        check(session.isCancelled, "apply: deleting cancels the in-flight apply")
        check(session.resolve(in: manager.environments) == .deleted, "apply: the result resolves to discarded/deleted")

        var report = EnvironmentApplyReport(environmentID: started.id, name: started.name, trigger: "selftest")
        report.items = run.items
        manager.finish(report, session: session, trigger: .manual("selftest"), completion: nil)
        check(!FileManager.default.fileExists(atPath: file.path),
              "apply: finishing does not resurrect the deleted environment")
        check(manager.applyingID == nil, "apply: the apply is over")
        check(manager.activeEnvironmentID == nil, "apply: a deleted environment is not made active")
        check(manager.pendingCount == 0, "apply: a discarded apply leaves no pending window")
        check(manager.lastReport?.error?.contains("deleted") == true,
              "apply: the report says the result was discarded", manager.lastReport?.error ?? "nil")
        check(!manager.isApplying && manager.suppressesLayoutAutosave,
              "apply: autosave stays suppressed for the settling grace right after it")

        // 2) Edited while it is being applied --------------------------------------------------
        let edited = environment("Editado durante o apply")
        manager.save(edited)
        let base = manager.environment(edited.id) ?? edited
        let editSession = manager.beginApply(base)
        var personEdit = base
        personEdit.name = "Nome que a pessoa salvou"
        manager.save(personEdit)
        check(editSession.isCancelled, "apply: editing during an apply cancels it")
        check(editSession.resolve(in: manager.environments) == .edited, "apply: the stale copy resolves to edited")
        manager.finish(EnvironmentApplyReport(environmentID: base.id, name: base.name, trigger: "selftest"),
                       session: editSession, trigger: .manual("selftest"), completion: nil)
        let saved = store.loadAll().first { $0.id == base.id }
        check(saved?.name == "Nome que a pessoa salvou", "apply: the edit made during the apply survives",
              saved?.name ?? "missing")
        check(saved?.lastAppliedAt == nil, "apply: a discarded apply does not stamp lastAppliedAt")
        check(manager.activeEnvironmentID == nil, "apply: a discarded apply does not become active")

        // 3) The keeper's guard (module off, apply in flight) ----------------------------------
        let auto = environment("Auto", mode: .automatic)
        let ask = environment("Perguntar", mode: .ask)
        let manual = environment("Manual", mode: .never)
        check(!Self.claims([auto], displays: [display], isRunning: false),
              "keeper: a matching environment does not claim the arrangement with the module off")
        check(Self.claims([auto], displays: [display], isRunning: true),
              "keeper: with the module on it stands down for an environment that applies itself")
        check(Self.claims([ask], displays: [display], isRunning: true), "keeper: “ask” also owns the arrangement")
        check(!Self.claims([manual], displays: [display], isRunning: true),
              "keeper: “only when I ask” never claims the arrangement")
        check(!Self.claims([auto], displays: [], isRunning: true), "keeper: nothing connected → no claim")
        check(Self.claims([], displays: [display], isRunning: true, isApplying: true),
              "keeper: an apply in flight stands the keeper down")

        // 4) Building the menu is a read -------------------------------------------------------
        let menuStore = EnvironmentStore(directory: root.appendingPathComponent("menu"))
        let menuManager = EnvironmentManager(store: menuStore)
        _ = try? menuStore.save(environment("Na memória"))
        menuManager.reload()
        _ = try? menuStore.save(environment("Só no disco"))    // appears on disk after the manager loaded
        let inMemory = menuManager.environments.map(\.name)
        let menu = EnvironmentMenu(manager: menuManager).makeMenu()
        check(inMemory == ["Na memória"] && menuManager.environments.map(\.name) == inMemory,
              "menu: building it does not reload the manager", "\(menuManager.environments.map(\.name))")
        check(!menu.items.contains { $0.title.contains("Só no disco") },
              "menu: it lists the manager's environments, not the disk's")
        check(menuManager.applyingID == nil && menuManager.activeEnvironmentID == nil && menuManager.pendingCount == 0,
              "menu: opening it changes no apply/active/pending state")

        // 5) A file from a newer build is never rewritten -------------------------------------
        var newer = environment("De uma build nova")
        newer.version = EnvironmentSetup.currentVersion + 1
        let fileURL = store.url(for: newer.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        _ = try? encoder.encode(newer).write(to: fileURL)
        let decoded = store.loadAll().first { $0.id == newer.id }
        check(decoded?.isFromNewerBuild == true, "version: a file from a newer build is recognised")
        let before = try? Data(contentsOf: fileURL)
        if let decoded {
            manager.reload()
            check(manager.save(decoded) == false, "version: this build refuses to save it")
        }
        let after = try? Data(contentsOf: fileURL)
        check(before != nil && before == after, "version: the file on disk is untouched (no downgrade to v1)")

        return results
    }
}
