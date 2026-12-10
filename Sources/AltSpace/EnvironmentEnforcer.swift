// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: keeping the active environment respected.
//
// While an environment with enforcement on is active:
//   • a NEW window of a placed or ruled app (just launched, or just created) that lands on the
//     wrong Space or frame is put back — silently (`WindowMover` `.silent`, AX frame writes);
//   • a window the PERSON moves is never snapped back by default: the policy offers once to
//     update the environment (or ignores it, or — opt-in — puts it back);
//   • every correction is debounced, capped per window per minute (and globally), logged, and
//     our own writes are ignored so AltSpace never reacts to itself.

import AppKit
import ApplicationServices

final class EnvironmentEnforcer {
    static let shared = EnvironmentEnforcer()

    /// Main-thread state.
    private(set) var environment: EnvironmentSetup?
    private var suspended = false
    private var installed = false
    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var evaluateWork: [pid_t: DispatchWorkItem] = [:]
    private var userMoveWork: [CGWindowID: DispatchWorkItem] = [:]
    private var corrections: [CGWindowID: [Date]] = [:]
    private var globalCorrections: [Date] = []
    private var gaveUp: Set<CGWindowID> = []
    private var offered: Set<String> = []
    /// Windows (and whole apps, right after launch) that count as "just appeared".
    private var freshWindows: [CGWindowID: Date] = [:]
    private var freshPIDs: [pid_t: Date] = [:]

    /// Shared with the apply queue and the layout keeper's restore queue.
    private let lock = NSLock()
    private var ownWrites: [CGWindowID: Date] = [:]
    private var claimed: Set<String> = []

    static let globalCapPerMinute = 20

    var isActive: Bool { environment?.enforcement.enabled == true && !suspended }

    private init() {}

    // MARK: - Activation (main thread)

    func activate(_ environment: EnvironmentSetup) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.environment = environment
        suspended = false
        offered.removeAll()
        gaveUp.removeAll()
        lock.lock()
        claimed = environment.enforcement.enabled ? Set(environment.rules.map(\.bundleID)) : []
        lock.unlock()
        if environment.enforcement.enabled {
            install()
            EnvironmentPlatform.log("enforcing “\(environment.name)” (\(environment.watchedBundleIDs.count) apps watched)")
        } else {
            uninstall()
        }
    }

    func deactivate() {
        environment = nil
        lock.lock()
        claimed = []
        lock.unlock()
        uninstall()
    }

    /// While an apply runs, nothing is corrected (the apply is the correction).
    func suspend() { suspended = true }
    func resume() { suspended = false }

    /// Any thread: AltSpace is about to move/resize this window; ignore its notifications.
    func noteOwnWrite(_ windowID: CGWindowID) {
        lock.lock()
        let now = Date()
        if ownWrites.count > 200 { ownWrites = ownWrites.filter { $0.value > now } }
        ownWrites[windowID] = now.addingTimeInterval(2.5)
        lock.unlock()
    }

    private func isOwnWrite(_ windowID: CGWindowID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = ownWrites[windowID] else { return false }
        if until < Date() { ownWrites[windowID] = nil; return false }
        return true
    }

    /// Any thread.
    func isClaimed(_ bundleID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed.contains(bundleID)
    }

    // MARK: - Observation

    private func install() {
        guard let environment else { return }
        if !installed {
            installed = true
            let center = NSWorkspace.shared.notificationCenter
            workspaceTokens.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                                      object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.appLaunched(app)
            })
            workspaceTokens.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                      object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.removeObserver(pid: app.processIdentifier)
            })
        }
        let watched = environment.watchedBundleIDs
        for pid in Array(observers.keys) {
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if bundle.map(watched.contains) != true { removeObserver(pid: pid) }
        }
        for app in NSWorkspace.shared.runningApplications {
            guard let bundle = app.bundleIdentifier, watched.contains(bundle) else { continue }
            observe(pid: app.processIdentifier)
        }
    }

    private func uninstall() {
        guard installed || !observers.isEmpty else { return }
        installed = false
        workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceTokens.removeAll()
        for pid in Array(observers.keys) { removeObserver(pid: pid) }
        evaluateWork.values.forEach { $0.cancel() }
        evaluateWork.removeAll()
        userMoveWork.values.forEach { $0.cancel() }
        userMoveWork.removeAll()
    }

    private func appLaunched(_ app: NSRunningApplication) {
        guard isActive, let environment, let bundle = app.bundleIdentifier,
              environment.watchedBundleIDs.contains(bundle) else { return }
        let pid = app.processIdentifier
        freshPIDs[pid] = Date().addingTimeInterval(15)
        observe(pid: pid)
        // Apps restore their windows a moment after the launch notification.
        for delay in [1.0, 2.5, 5.0] { scheduleEvaluate(pid: pid, delay: delay) }
    }

    private func observe(pid: pid_t) {
        guard observers[pid] == nil, AXIsProcessTrusted() else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, environmentEnforcerCallback, &observer) == .success, let observer else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let app = AXUIElementCreateApplication(pid)
        AXObserverAddNotification(observer, app, kAXWindowCreatedNotification as CFString, context)
        AXObserverAddNotification(observer, app, kAXWindowMovedNotification as CFString, context)
        AXObserverAddNotification(observer, app, kAXWindowResizedNotification as CFString, context)
        // Some apps only report moves on the window element itself.
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement] {
            for window in windows { watchWindow(window, observer: observer, context: context) }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func watchWindow(_ element: AXUIElement, observer: AXObserver, context: UnsafeMutableRawPointer) {
        AXObserverAddNotification(observer, element, kAXMovedNotification as CFString, context)
        AXObserverAddNotification(observer, element, kAXResizedNotification as CFString, context)
    }

    private func removeObserver(pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        freshPIDs[pid] = nil
    }

    /// From the AX callback, main run loop.
    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard isActive else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        let windowID = WindowAX.windowID(of: element)
        switch notification {
        case kAXWindowCreatedNotification:
            if let observer = observers[pid] {
                watchWindow(element, observer: observer, context: Unmanaged.passUnretained(self).toOpaque())
            }
            if let windowID {
                freshWindows[windowID] = Date().addingTimeInterval(10)
            } else {
                freshPIDs[pid] = max(freshPIDs[pid] ?? .distantPast, Date().addingTimeInterval(3))
            }
            // The window exists before the WindowServer has put it on a Space.
            scheduleEvaluate(pid: pid, delay: 0.6)
        case kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification, kAXResizedNotification:
            guard let windowID, !isOwnWrite(windowID) else { return }
            // A brand-new window settling into place is the app, not the person.
            if let fresh = freshWindows[windowID], fresh > Date() { return }
            scheduleUserMove(windowID: windowID, pid: pid, attempt: 0)
        default:
            break
        }
    }

    // MARK: - New windows

    private func scheduleEvaluate(pid: pid_t, delay: TimeInterval) {
        evaluateWork[pid]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.evaluate(pid: pid, attempt: 0) }
        evaluateWork[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func isFresh(_ window: LiveWindow, now: Date) -> Bool {
        if let until = freshWindows[window.id], until > now { return true }
        if let until = freshPIDs[window.pid], until > now { return true }
        return false
    }

    private func evaluate(pid: pid_t, attempt: Int) {
        guard isActive, let environment, AXIsProcessTrusted(),
              let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return }
        if EnvironmentPlatform.personIsBusy {
            if attempt < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.evaluate(pid: pid, attempt: attempt + 1) }
            }
            return
        }
        let now = Date()
        freshWindows = freshWindows.filter { $0.value > now }
        let topology = EnvironmentPlatform.topology()
        let windows = EnvironmentPlatform.liveWindows(topology: topology).filter { $0.pid == pid }
        guard windows.contains(where: { isFresh($0, now: now) }) else { return }

        let plan = EnvironmentCore.plan(environment, topology: topology, windows: windows,
                                        runningBundleIDs: [bundle], allowFallback: false)
        var handled = Set<CGWindowID>()
        if environment.enforcement.placeNewWindows {
            for planned in plan.placements where planned.decided == nil {
                guard let window = planned.window, isFresh(window, now: now), let space = planned.targetSpace else { continue }
                handled.insert(window.id)
                var frame = planned.targetFrame
                if let slot = planned.placement.snapSlot, let visible = topology.display(space.displayUUID)?.visibleFrame {
                    frame = EnvironmentPlatform.snapFrame(slot: slot, visible: visible, current: window.frame) ?? frame
                }
                correct(window, to: space, frame: frame, why: "new window of \(planned.placement.appName)", topology: topology)
            }
        }
        // Space Lock rules of this environment: every other fresh window of the app.
        let match = plan.match
        for rule in environment.rules where rule.bundleID == bundle {
            guard let display = match.mapping[rule.displayUUID],
                  let space = EnvironmentCore.resolveSpace(EnvironmentSpace(position: rule.position), on: display, topology: topology)
            else { continue }
            for window in windows where isFresh(window, now: now) && !handled.contains(window.id) && !window.spaceIDs.contains(space.id) {
                handled.insert(window.id)
                correct(window, to: space, frame: nil, why: "rule \(rule.appName) → Desktop \(rule.position)", topology: topology)
            }
        }
        for window in windows where handled.contains(window.id) { freshWindows[window.id] = nil }
    }

    private func allowCorrection(_ windowID: CGWindowID) -> Bool {
        guard let environment else { return false }
        let now = Date()
        globalCorrections = globalCorrections.filter { now.timeIntervalSince($0) < 60 }
        pruneHistory(now: now)
        var recent = (corrections[windowID] ?? []).filter { now.timeIntervalSince($0) < 60 }
        if recent.count >= max(1, environment.enforcement.maxCorrectionsPerMinute) || globalCorrections.count >= Self.globalCapPerMinute {
            if !gaveUp.contains(windowID) {
                gaveUp.insert(windowID)
                EnvironmentPlatform.log("enforce: giving up on window \(windowID) for a minute (correction cap reached)")
            }
            return false
        }
        gaveUp.remove(windowID)
        recent.append(now)
        corrections[windowID] = recent
        globalCorrections.append(now)
        return true
    }

    /// Windows that closed and apps that quit leave entries behind; drop the expired ones so the
    /// tables stay as small as what is on screen (they were never pruned before).
    private func pruneHistory(now: Date) {
        corrections = corrections.filter { $0.value.contains { now.timeIntervalSince($0) < 60 } }
        freshPIDs = freshPIDs.filter { $0.value > now }
    }

    /// Silent only: a move that would need a drag is left alone (and logged).
    private func correct(_ window: LiveWindow, to space: LiveSpace, frame: CGRect?, why: String, topology: LiveTopology) {
        let needsMove = !window.spaceIDs.contains(space.id)
        let needsFrame = frame.map { EnvironmentCore.distance($0, window.frame) >= EnvironmentCore.frameTolerance } ?? false
        guard needsMove || needsFrame, allowCorrection(window.id) else { return }
        noteOwnWrite(window.id)
        let label = "\(window.appName) “\(window.title)”"
        let applyFrame = { [weak self] in
            guard let frame else { return }
            self?.noteOwnWrite(window.id)
            if EnvironmentPlatform.setFrame(frame, of: window) {
                EnvironmentPlatform.log("enforce: \(label) frame → \(frame) (\(why))")
            }
        }
        guard needsMove else { return applyFrame() }
        WindowMover.move(window.id, to: space.id, displayUUID: space.displayUUID, options: .silent) { result in
            switch result {
            case .success, .failure(.sameSpace):
                EnvironmentPlatform.log("enforce: \(label) → Space \(space.position) of \(space.displayUUID.prefix(8)) (\(why))")
                applyFrame()
            case .failure(let error):
                EnvironmentPlatform.log("enforce: \(label) left in place (\(why)): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - The person moved a window

    private func scheduleUserMove(windowID: CGWindowID, pid: pid_t, attempt: Int) {
        userMoveWork[windowID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            // Still dragging: wait for the drop.
            if NSEvent.pressedMouseButtons != 0 {
                if attempt < 30 { self.scheduleUserMove(windowID: windowID, pid: pid, attempt: attempt + 1) }
                return
            }
            self.userMoved(windowID: windowID, pid: pid)
        }
        userMoveWork[windowID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func userMoved(windowID: CGWindowID, pid: pid_t) {
        userMoveWork[windowID] = nil
        guard let environment, environment.enforcement.userMove != .ignore, !isOwnWrite(windowID),
              let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return }
        let topology = EnvironmentPlatform.topology()
        let windows = EnvironmentPlatform.liveWindows(topology: topology).filter { $0.pid == pid }
        let plan = EnvironmentCore.plan(environment, topology: topology, windows: windows,
                                        runningBundleIDs: [bundle], allowFallback: false)
        guard let planned = plan.placements.first(where: { $0.window?.id == windowID }),
              planned.decided == nil, let window = planned.window, let space = planned.targetSpace,
              var frame = planned.targetFrame else { return }
        if let slot = planned.placement.snapSlot, let visible = topology.display(space.displayUUID)?.visibleFrame {
            frame = EnvironmentPlatform.snapFrame(slot: slot, visible: visible, current: window.frame) ?? frame
        }
        guard EnvironmentCore.distance(window.frame, frame) >= EnvironmentCore.frameTolerance else { return }

        switch environment.enforcement.userMove {
        case .offerUpdate:
            guard !offered.contains(planned.placement.id) else { return }
            offered.insert(planned.placement.id)
            EnvironmentPlatform.log("enforce: \(window.appName) moved by the person; offering to update “\(environment.name)”")
            EnvironmentManager.shared.offerUpdate(environment: environment, placement: planned.placement, windowID: windowID)
        case .putBack:
            correct(window, to: space, frame: frame, why: "moved by the person, policy put back", topology: topology)
        case .ignore:
            break
        }
    }
}

/// AXObserver callbacks are C function pointers, so this lives at file scope.
private func environmentEnforcerCallback(observer: AXObserver, element: AXUIElement, notification: CFString,
                                         refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let enforcer = Unmanaged<EnvironmentEnforcer>.fromOpaque(refcon).takeUnretainedValue()
    enforcer.handle(notification as String, element: element)
}
