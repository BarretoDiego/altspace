// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import CoreGraphics
import QuartzCore

/// Draws the user's Space names over Mission Control.
///
/// Mission Control is not an app you can talk to: macOS 27 draws it with surfaces owned by the
/// `WindowManager` process, and the Dock's `AXExpose*` notifications that used to announce it are
/// gone. So this is an observation, not an announcement — the same route AltTab documents:
///
/// - a screen-sized shield at window level 19 means a window overview is up;
/// - the Spaces bar at level 14 means that overview is Mission Control (not App Exposé);
/// - both together are the only reliable signal, and they are read from `CGWindowListCopyWindowInfo`,
///   which needs no permission (owner, level and bounds are public; we never read window titles).
///
/// While that is true, one transparent, click-through panel per display is ordered in above the
/// shield (`.screenSaver + 2`) with a strip of chips: a colour dot and the Space name, the current
/// Space filled white like the system's own label. The strip sits in the empty band right under the
/// system's “Desktop N” row, inside the Spaces bar — the only part of Mission Control's layout that
/// is not guessed. Thumbnail geometry is private and is deliberately not faked; see
/// `docs/MISSION-CONTROL.md`.
final class MissionControlOverlay {
    static let shared = MissionControlOverlay()

    /// Kill switch. Set `UserDefaults.standard.set(false, forKey:)` or the env var
    /// `ALTSPACE_MC_OVERLAY=0` to keep the panels off.
    static var enabled: Bool {
        get {
            if let raw = ProcessInfo.processInfo.environment["ALTSPACE_MC_OVERLAY"] { return raw != "0" }
            // Off by default: the strip duplicates Mission Control's own captions until the
            // geometry is calibrated. Menu → Organise → Names in Mission Control turns it on.
            return UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            shared.updatePolling()
        }
    }
    private static let enabledKey = "MissionControlOverlay.enabled"

    /// Extra distance below the Spaces bar's top edge, for calibrating the strip on a new macOS.
    /// Exposed as a default so a build does not need to change.
    static var topInset: CGFloat {
        get {
            let value = UserDefaults.standard.double(forKey: "MissionControlOverlay.topInset")
            return value > 0 ? CGFloat(value) : 34
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "MissionControlOverlay.topInset") }
    }

    /// When true, AltSpace replaces Mission Control: the native Mission Control / App Exposé is
    /// dismissed the moment it appears — whatever opened it (a corner, a gesture, a key, the MX
    /// button) — and the hooks below open ours instead, as long as the module that draws ours is
    /// on. The takeover's per-area toggles do not change this: they only decide whether macOS's
    /// own trigger is switched off at the system level (`NativeTakeover`).
    ///
    /// There is exactly one switch behind this: the takeover module (`native.takeOver`), the same
    /// key the Modules page and "Disable native Mission Control" in Ajustes › General write. It
    /// used to be a second key (`MissionControlOverlay.replaceNative`, default true) that could
    /// disagree with the module: with the module off AltSpace kept dismissing Apple's Mission
    /// Control, and with this off the F3/⌃↑ taps stayed registered and swallowed the keys with
    /// nothing to open. The façade below keeps the General row working without a second state.
    static var replaceNative: Bool {
        get {
            if let raw = ProcessInfo.processInfo.environment["ALTSPACE_MC_REPLACE"] { return raw != "0" }
            return NativeTakeover.isEnabled
        }
        set { NativeTakeover.setMaster(newValue) }
    }

    /// Keys this version no longer stores: `false` meant "never replace the native one", which is
    /// now `native.takeOver == false`. `true` adds nothing (the takeover key already defaults to
    /// true), so only the off intent is carried over.
    private static let legacyReplaceKey = "MissionControlOverlay.replaceNative"

    static func migrateLegacyPreferences() {
        guard let legacy = UserDefaults.standard.object(forKey: legacyReplaceKey) as? Bool else { return }
        UserDefaults.standard.removeObject(forKey: legacyReplaceKey)
        guard !legacy, NativeTakeover.isEnabled else { return }
        NativeTakeover.setMaster(false)
        HotkeyLog.write("mission control: migrated replaceNative=false → native.takeOver=false")
    }

    /// F3/⌃↑ belong to AltSpace only while the replacement will actually open something. With the
    /// overview module off the keys must reach the system instead of being swallowed. The
    /// keyboard area does not enter into it: with it off macOS keeps ⌃↑ enabled, and the Mission
    /// Control it would open is replaced anyway, so opening ours directly is the same result
    /// without the flash.
    static var ownsNativeMissionControl: Bool {
        replaceNative && FeatureModule.overview.isEnabled && AccessibilityWatch.shared.isTrusted
    }

    /// Same for ⌃↓: it is only worth taking over when Exposé can open.
    static var ownsNativeAppExpose: Bool {
        replaceNative && FeatureModule.expose.isEnabled && AccessibilityWatch.shared.isTrusted
    }

    /// The Launchpad key and macOS 27's Apps panel (Dock icon, pinch gesture): ours while the
    /// takeover is on and the Launchpad module can open.
    static var ownsNativeLaunchpad: Bool {
        replaceNative && FeatureModule.launchpad.isEnabled && AccessibilityWatch.shared.isTrusted
    }

    private static func hasConsumer(for kind: NativeKind) -> Bool {
        switch kind {
        case .missionControl: return FeatureModule.overview.isEnabled
        case .appExpose: return FeatureModule.expose.isEnabled
        }
    }

    /// Close the native overlay as soon as it is detected (default). When false, ours is drawn on
    /// top and the native one is closed when ours closes (`dismissNativeIfVisible`).
    static var dismissNativeImmediately: Bool {
        get { UserDefaults.standard.object(forKey: "MissionControlOverlay.dismissNative") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "MissionControlOverlay.dismissNative") }
    }

    /// Called on the main thread exactly once per appearance of the native Mission Control
    /// (shield + Spaces bar), after the native one was told to close. Bind it to an idempotent
    /// `ensure…` call. Nil falls back to `Panels.shared.ensureOverview()`.
    static var onNativeMissionControl: (() -> Void)?
    /// Same for native App Exposé (shield without the Spaces bar), e.g. the MX Master
    /// "App Exposé" gesture. Nil falls back to `Panels.shared.showAppExpose()`.
    static var onNativeAppExpose: (() -> Void)?

    /// `eventSourceUserData` stamped on the synthetic Escape that closes the native overlay, so an
    /// event tap can let it through instead of treating it as "close my panel".
    static let syntheticEventTag: Int64 = 0x414C_5453_5043   // "ALTSPC"

    /// One of our own synthetic keys (the Escape meant for the native overlay). Local key
    /// monitors of our surfaces swallow it: it must never close the surface that replaced the
    /// native one, nor reach SwiftUI's cancel action behind the monitor.
    static func isSynthetic(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticEventTag
    }

    /// Minimum time between two replacements, and between a dismissal and the next detection.
    static let debounce: TimeInterval = 0.45

    enum NativeKind: String { case missionControl, appExpose }

    /// What the replacement state machine is doing. One dismissal and one hook call per native
    /// appearance; the next appearance is only accepted after the native overlay was seen gone.
    private enum ReplaceState: Equatable {
        case idle
        case confirming(since: TimeInterval)
        case handled(NativeKind, at: TimeInterval, retried: Bool)
    }
    private var replaceState: ReplaceState = .idle
    /// Until this uptime, native Mission Control is ours on purpose (e.g. creating a Space
    /// through its UI): don't replace it, don't post Escape.
    private var suppressedUntil: TimeInterval = 0

    func suppress(for seconds: TimeInterval) {
        suppressedUntil = max(suppressedUntil, ProcessInfo.processInfo.systemUptime + seconds)
        HotkeyLog.write("mission control replacement suppressed for \(seconds)s")
    }
    private var lastReplacementAt: TimeInterval = 0
    private(set) var isRunning = false
    private var screensAsleep = false

    private var timer: Timer?
    private var panels: [String: NSPanel] = [:]
    private var snapshots: [String: Snapshot] = [:]
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastProbe: Probe?
    private var lastProbeAt: TimeInterval = 0

    private init() {}

    // MARK: - Lifecycle

    /// Starts watching for Mission Control. Idempotent. The 120 ms probe only runs while it is
    /// needed: replacement or the name strip is on, and the screens are awake.
    func start() {
        guard !isRunning else { return }
        Self.migrateLegacyPreferences()
        isRunning = true
        observe()
        updatePolling()
        // Any path that flips the takeover (Modules page, Ajustes › General, a script) must turn
        // the probe on/off with it.
        NativeTakeover.onMasterChange = { [weak self] in self?.updatePolling() }
    }

    /// Stops watching and removes the panels. Call from `applicationWillTerminate` if the app
    /// installs one; the panels belong to this process, so a killed app cannot leave them behind.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        stopTimer()
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        workspaceObservers.removeAll()
        hideAll()
        destroyPanels()
        replaceState = .idle
        leftToSystem = nil
    }

    /// Whether the probe has a reason to run right now.
    var isPolling: Bool { timer != nil }

    /// Re-evaluates whether the probe must run (settings changed, screens slept/woke).
    func updatePolling() {
        let needed = isRunning && !screensAsleep && (Self.replaceNative || Self.enabled)
        if needed, timer == nil {
            let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()
        } else if !needed, timer != nil {
            stopTimer()
            hideAll()
            replaceState = .idle
            leftToSystem = nil
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Native replacement

    /// One step of the replacement state machine. Never calls a hook twice for one appearance and
    /// never posts more than two Escapes for one appearance (one, plus one retry after 1.5 s if
    /// the native overlay ignored it).
    private func handleNative(_ kind: NativeKind?, now: TimeInterval) {
        switch replaceState {
        case .idle:
            guard let kind else {
                leftToSystem = nil
                return
            }
            // A native overlay we left alone is still up, or closing (a closing Mission Control
            // shows its shield without the bar for a frame or two: not an App Exposé).
            guard leftToSystem == nil else { return }
            // Never Escape during a mouse drag: a window dragged to the top of the screen opens
            // Mission Control, and replacing it under the drag would drop the window mid-move.
            // That appearance stays the system's (the person is using it to place the window).
            guard !Self.leftMouseDown else {
                leaveToSystem(kind, because: "seen during a mouse drag")
                return
            }
            // Without Accessibility the Escape cannot be posted: ours would open on top of the
            // native one, which keeps the keyboard.
            guard AccessibilityWatch.shared.isTrusted else {
                leaveToSystem(kind, because: "seen without Accessibility")
                return
            }
            // Never dismiss a native surface we are not going to replace: that is how F3/⌃↑ used
            // to end up dead (`replaceNative` on, the module that shows ours off).
            guard Self.hasConsumer(for: kind) else {
                leaveToSystem(kind)
                return
            }
            guard now - lastReplacementAt >= Self.debounce else { return }
            // Confirm on a second, independent probe 50 ms later (also tells Mission Control from
            // App Exposé: the shield can show up one frame before the Spaces bar).
            replaceState = .confirming(since: now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, case .confirming = self.replaceState else { return }
                self.lastProbeAt = 0
                let confirmed = self.probe()
                let at = ProcessInfo.processInfo.systemUptime
                self.replaceState = .idle
                guard let confirmedKind = Self.classify(first: kind, second: confirmed.kind) else { return }
                guard Self.hasConsumer(for: confirmedKind) else {
                    self.leaveToSystem(confirmedKind)
                    return
                }
                guard !Self.leftMouseDown else {
                    self.leaveToSystem(confirmedKind, because: "seen during a mouse drag")
                    return
                }
                self.respond(to: confirmedKind, now: at)
            }
        case .confirming:
            return
        case let .handled(handledKind, at, retried):
            if kind == nil {
                // The native overlay is gone: the next appearance is a new press.
                if now - at >= Self.debounce { replaceState = .idle }
                return
            }
            // Retry only once none of ours is up: with ours key, the Escape would land on ours.
            // A native overlay left under ours is dismissed here as soon as ours closes.
            if !retried, now - at > 1.5, Self.dismissNativeImmediately, !AltSpaceSurfaces.anyVisible {
                postEscape()
                replaceState = .handled(handledKind, at: at, retried: true)
                HotkeyLog.write("native \(handledKind.rawValue) still up after 1.5 s; Escape retried")
            }
        }
    }

    // MARK: - Apps panel (Launchpad on macOS 27)

    /// macOS 27 has no Launchpad: the Dock's Apps icon, the pinch gesture and the Launchpad key
    /// open Spotlight's "Applications" panel, drawn by the Siri process (Apps.app itself never
    /// runs: measured, no process and no launch notification). It is a mid-size window at
    /// Spotlight's level; the ordinary Spotlight search is a 57 pt bar that turns into a
    /// screen-sized host once results show, so neither ever matches.
    private static let appsPanelOwners: Set<String> = ["Siri", "Spotlight"]
    private static let appsPanelLayer = 23

    /// Pure, for the self-test: the 844×577 Apps panel, not the search bar nor its full-screen host.
    static func isAppsPanel(_ rect: CGRect, screens: [CGRect]) -> Bool {
        guard rect.width >= 700, rect.height >= 400 else { return false }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        // Quartz y runs down from the primary's top; only the sizes matter for this test.
        let screen = screens.first { CGRect(x: $0.minX, y: 0, width: $0.width, height: .infinity).contains(centre) }
            ?? screens.first
        guard let screen else { return false }
        return rect.width < screen.width * 0.9 && rect.height < screen.height * 0.85
    }

    private enum AppsPanelState: Equatable {
        case absent
        case seen
        /// Escape posted; ours opens once every Spotlight surface is gone.
        case dismissing(since: TimeInterval, lastEscape: TimeInterval, escapes: Int)
        /// Ours is open (or the panel was the system's): wait for Spotlight to be gone.
        case done
    }
    private var appsPanelState: AppsPanelState = .absent

    /// Once per appearance: confirmed on two probes (~120 ms), then closed with the tagged
    /// Escape. Measured on macOS 27: an Escape on the Apps panel only steps back to the Spotlight
    /// search bar, and a second one on that bar closes it (its full-screen host lingers ~400 ms).
    /// So exactly one more Escape once the bar shows (never more: a spare one would reach the app
    /// in front), and our Launchpad opens right after it, never before: it must not take the
    /// keyboard from under that Escape. It is drawn at once, though, without the keyboard.
    /// Left alone when ours would not open (module or takeover off, no Accessibility) or under a
    /// mouse drag.
    private func handleAppsPanel(_ probe: Probe, now: TimeInterval) {
        switch appsPanelState {
        case .absent:
            if probe.appsPanel != nil { appsPanelState = .seen }
        case .seen:
            guard let rect = probe.appsPanel else { appsPanelState = .absent; return }
            let size = "\(Int(rect.width))x\(Int(rect.height))"
            guard Self.ownsNativeLaunchpad, !Self.leftMouseDown else {
                appsPanelState = .done
                HotkeyLog.write("native apps panel \(size): left to the system")
                return
            }
            postEscape()
            appsPanelState = .dismissing(since: now, lastEscape: now, escapes: 1)
            HotkeyLog.write("native apps panel \(size) detected → replacing with Launchpad")
            // Drawn at once over the panel; the keyboard stays with Spotlight for the Escapes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { LaunchpadSurface.shared.show(takeKeyboard: false) }
        case let .dismissing(since, lastEscape, escapes):
            // After the second Escape the bar is closing (its host fades for up to ~1 s): ours can
            // open as soon as that Escape has been delivered.
            let closing = escapes == 2 && now - lastEscape >= 0.1
            if !probe.spotlightUp || closing || now - since > 1.5 {
                appsPanelState = .done
                HotkeyLog.write(String(format: "native apps panel %@ after %d Escape(s), %.0f ms → Launchpad takes the keyboard",
                                       probe.spotlightUp ? "closing" : "closed", escapes, (now - since) * 1000))
                LaunchpadSurface.shared.takeKeyboard()
            } else if escapes == 1, probe.spotlightBar {
                postEscape()
                appsPanelState = .dismissing(since: since, lastEscape: now, escapes: 2)
            }
        case .done:
            if probe.appsPanel == nil { appsPanelState = .absent }
        }
    }

    /// The native overlay that is up and not ours to replace (its module is off, or it opened
    /// under a mouse drag). Logged once per appearance; cleared when it is seen gone.
    private var leftToSystem: NativeKind?

    private func leaveToSystem(_ kind: NativeKind, because reason: String = "seen but its module is off") {
        leftToSystem = kind
        HotkeyLog.write("native \(kind.rawValue) \(reason): left to the system")
    }

    private static var leftMouseDown: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }

    /// Two consecutive probes ~50 ms apart. The Spaces bar is positive evidence of Mission
    /// Control; App Exposé (shield, no bar) needs both probes to agree — a bar that vanished
    /// between them is a Mission Control closing, not an App Exposé opening. Pure, for the
    /// self-test.
    static func classify(first: NativeKind?, second: NativeKind?) -> NativeKind? {
        switch second {
        case nil: return nil
        case .missionControl: return .missionControl
        case .appExpose: return first == .appExpose ? .appExpose : nil
        }
    }

    /// A confirmed native appearance. The native overlay never stays up under one of ours (it
    /// would hold the keyboard): it is always dismissed. What else happens depends on ours:
    /// - ours is showing: the press (MX button, F3, a gesture) means "close", as it would for
    ///   the native one — ours closes too;
    /// - ours closed less than `oursGrace` ago: the press that closed it may have reached the
    ///   system as well — only dismiss;
    /// - otherwise: replace it with ours.
    private func respond(to kind: NativeKind, now: TimeInterval) {
        if AltSpaceSurfaces.anyVisible || oursGuardActive(now: now) {
            let closing = AltSpaceSurfaces.anyVisible
            lastReplacementAt = now
            replaceState = .handled(kind, at: now, retried: false)
            hideAll()
            postEscape()
            // Closing ours gives the keyboard back to the app that had it, after the Escape
            // above has drained (it must never reach that app).
            if closing { AltSpaceSurfaces.closeAll() }
            HotkeyLog.write("native \(kind.rawValue) while ours is \(closing ? "up: both closed" : "just closed: native dismissed")")
            return
        }
        replace(kind, now: now)
    }

    private func replace(_ kind: NativeKind, now: TimeInterval) {
        lastReplacementAt = now
        replaceState = .handled(kind, at: now, retried: false)
        hideAll()
        if Self.dismissNativeImmediately { postEscape() }
        HotkeyLog.write("native \(kind.rawValue) detected → replaced")
        // Let the synthetic Escape clear the event taps before our panel can become key, or the
        // tap would read it as "close the overview" the instant it opens.
        let delay = Self.dismissNativeImmediately ? 0.06 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            switch kind {
            case .missionControl:
                if let hook = Self.onNativeMissionControl { hook() } else { Panels.shared.ensureOverview() }
            case .appExpose:
                if let hook = Self.onNativeAppExpose { hook() } else { Panels.shared.showAppExpose() }
            }
        }
    }

    /// Escape through the HID tap: the only dismissal the native overlay honours on macOS 27
    /// (`postToPid` to Dock or WindowManager is ignored; measured). Closing takes ~300–470 ms of
    /// native animation, which plays under our panel.
    private func postEscape() {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Close the native overlay if it is still on screen (used when the person cancels ours).
    func dismissNativeIfVisible() {
        lastProbeAt = 0
        guard probe().kind != nil else { return }
        postEscape()
    }

    /// Re-reads topology and redraws. Cheap; safe to call on every Space change.
    func refresh() {
        guard isRunning else {
            hideAll()
            return
        }
        lastProbeAt = 0
        tick()
    }

    /// Whether Mission Control (a screen-sized shield **plus** the Spaces bar) is on screen.
    /// Internal on purpose: this is the detector every drawing decision hangs off.
    func isMissionControlVisible() -> Bool { probe().isMissionControl }

    /// Which native overview is on screen right now, if any.
    func nativeOverlayKind() -> NativeKind? {
        lastProbeAt = 0
        return probe().kind
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                           object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                        object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true),
                               (NSWorkspace.screensDidWakeNotification, false),
                               (NSWorkspace.sessionDidResignActiveNotification, true),
                               (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = asleep
                self?.updatePolling()
            })
        }
    }

    // MARK: - Tick

    private func tick() {
        guard isRunning else {
            hideAll()
            return
        }
        let probe = self.probe()
        let now = ProcessInfo.processInfo.systemUptime
        if AltSpaceSurfaces.anyVisible { oursLastSeenAt = now }

        // Replacement is independent from drawing the name strip: the strip is off by default,
        // the takeover is on. A Mission Control we replace has nothing to label; one we leave to
        // the system (the overview module is off) still gets the strip below.
        if Self.replaceNative {
            if now < suppressedUntil { hideAll(); return }
            handleAppsPanel(probe, now: now)
            handleNative(probe.kind, now: now)
            if probe.kind.map(Self.hasConsumer) ?? true {
                hideAll()
                return
            }
        }
        guard probe.isMissionControl else {
            hideAll()
            return
        }
        guard Self.enabled else {
            hideAll()
            return
        }
        let next = buildSnapshots(bars: probe.bars)
        guard !next.isEmpty else {
            hideAll()
            return
        }
        for (uuid, snapshot) in next {
            guard let screen = screen(uuid: uuid) else { continue }
            let panel = panels[uuid] ?? makePanel(for: uuid, frame: screen.frame)
            if panel.frame != screen.frame {
                panel.setFrame(screen.frame, display: false)
            }
            if snapshots[uuid] != snapshot {
                // A HUD: themed by the `.hud` surface on this screen, live.
                panel.contentView = NSHostingView(rootView: Ribbon(snapshot: snapshot)
                    .appearanceScope(.hud, nsScreen: screen))
            }
            if !visiblePanels.contains(uuid) {
                // Never `makeKey`: the panel must not take focus from Mission Control.
                panel.orderFrontRegardless()
                visiblePanels.insert(uuid)
            }
        }
        for (uuid, panel) in panels where next[uuid] == nil && visiblePanels.contains(uuid) {
            panel.orderOut(nil)
            visiblePanels.remove(uuid)
        }
        snapshots = next
    }

    private func hideAll() {
        guard !visiblePanels.isEmpty else { return }
        for uuid in visiblePanels { panels[uuid]?.orderOut(nil) }
        visiblePanels.removeAll()
        snapshots.removeAll()
    }

    /// Our own bookkeeping: `NSWindow.isVisible` is unreliable for panels above `.screenSaver`.
    private var visiblePanels = Set<String>()

    private func destroyPanels() {
        for panel in panels.values {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        visiblePanels.removeAll()
    }

    // MARK: - Overlay probe

    private struct Probe {
        /// A screen-sized WindowManager shield is up (Mission Control or App Exposé).
        var hasShield: Bool
        /// Spaces bar rects in Quartz global coordinates (origin top-left of the main display).
        var bars: [CGRect]
        /// macOS 27's Apps panel (what Launchpad became), if it is up.
        var appsPanel: CGRect? = nil
        /// Any Spotlight surface (Apps panel, search bar, its results host) on screen.
        var spotlightUp = false
        /// The bare Spotlight search bar (what an Escape on the Apps panel steps back to).
        var spotlightBar = false

        var isMissionControl: Bool { hasShield && !bars.isEmpty }
        /// Shield + Spaces bar = Mission Control; shield alone = App Exposé.
        var kind: NativeKind? { hasShield ? (bars.isEmpty ? .appExpose : .missionControl) : nil }

        static let none = Probe(hasShield: false, bars: [])
    }

    /// The surface owners macOS uses for the overview: `WindowManager` on 26/27 (measured: the
    /// Dock owns none of the shield/bar surfaces there), `Dock` on older builds. Our own process is
    /// excluded by pid before this check.
    private static let overlayOwners: Set<String> = ["WindowManager", "Dock"]

    /// Last time (system uptime) one of our surfaces (`AltSpaceSurfaces`) was seen up. The
    /// Settings window does not count: it must never stop the replacement.
    private var oursLastSeenAt: TimeInterval = -.infinity
    private static let oursGrace: TimeInterval = 1.0

    private func oursGuardActive(now: TimeInterval) -> Bool {
        now - oursLastSeenAt < Self.oursGrace
    }

    private func probe() -> Probe {
        let now = CACurrentMediaTime()
        if let lastProbe, now - lastProbeAt < 0.05 { return lastProbe }

        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let ourPID = ProcessInfo.processInfo.processIdentifier
        var shields: [CGRect] = []
        var bars: [CGRect] = []
        var appsPanel: CGRect?
        var spotlightUp = false
        var spotlightBar = false
        let screenFrames = NSScreen.screens.map(\.frame)
        for info in list {
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            // Our own surfaces never count as native evidence.
            if pid == ourPID { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String, Self.appsPanelOwners.contains(owner),
               (info[kCGWindowLayer as String] as? NSNumber)?.intValue == Self.appsPanelLayer,
               let dict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: dict) {
                spotlightUp = true
                if rect.height < 120 { spotlightBar = true }
                if appsPanel == nil, Self.isAppsPanel(rect, screens: screenFrames) { appsPanel = rect }
                continue
            }
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  Self.overlayOwners.contains(owner),
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width > 1, rect.height > 1
            else { continue }
            if layer == 19 { shields.append(rect) }
            if layer == 14 { bars.append(rect) }
        }

        // A 66×82 Stage Manager stage icon also lives at level 19 on macOS 27; only a shield at
        // least as big as a display is an overview. With separate Spaces per display the native
        // overview draws one shield per display (measured, Mission Control and App Exposé), so
        // require one each — positive evidence, not one stray surface. With "Displays have
        // separate Spaces" off one Space spans every display and a single shield is all there is.
        let screens = NSScreen.screens
        let screenSized = shields.filter { shield in
            screens.contains { screen in
                shield.width >= screen.frame.width - 1 && shield.height >= screen.frame.height - 1
            }
        }
        let hasShield = NSScreen.screensHaveSeparateSpaces
            ? !screens.isEmpty && screenSized.count >= screens.count
            : !screenSized.isEmpty
        let result = Probe(hasShield: hasShield, bars: hasShield ? bars : [], appsPanel: appsPanel, spotlightUp: spotlightUp, spotlightBar: spotlightBar)
        lastProbe = result
        lastProbeAt = now
        return result
    }

    // MARK: - Geometry + data

    private struct Snapshot: Equatable {
        var rows: [Row]
        var topInset: CGFloat
        var maxWidth: CGFloat
    }

    struct Row: Equatable, Identifiable {
        var id: String
        var number: Int
        var name: String
        var color: Color
        var isCurrent: Bool
    }

    private struct Ribbon: View {
        let snapshot: Snapshot

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(snapshot.rows) { row in Chip(row: row) }
                }
                .frame(maxWidth: snapshot.maxWidth)
                .padding(.top, snapshot.topInset)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        }
    }

    /// One Space name. The current Space is drawn inverted (ink-coloured capsule, scrim-coloured
    /// text) so it reads at a glance; the others sit on the themed HUD surface.
    private struct Chip: View {
        let row: Row
        @SurfaceTokens(.hud) private var style

        var body: some View {
            let label = HStack(spacing: 6) {
                Circle()
                    .fill(row.color)
                    .frame(width: style.scaled(7), height: style.scaled(7))
                    .overlay(Circle().strokeBorder(style.scrimColor.opacity(0.15), lineWidth: 0.5))
                Text(row.name)
                    .font(style.type.font(12, row.isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            if row.isCurrent {
                let shadow = style.shadow(2)
                label
                    .foregroundStyle(style.scrimColor.opacity(0.85))
                    .background(Capsule(style: .continuous).fill(style.foreground.opacity(0.92)))
                    .shadow(color: shadow.color, radius: shadow.radius * 0.4, y: 1)
            } else {
                label
                    .foregroundStyle(style.primaryText)
                    .hudSurface(style, in: Capsule(style: .continuous))
            }
        }
    }

    private func buildSnapshots(bars: [CGRect]) -> [String: Snapshot] {
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        var result: [String: Snapshot] = [:]
        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID,
                  let display = displays.first(where: { $0.uuid == uuid })
            else { continue }
            let rows = spaces.filter { $0.displayUUID == uuid }.map { space in
                Row(id: String(space.id),
                    number: space.number,
                    name: Store.shared.name(for: space),
                    color: Store.shared.color(for: space),
                    isCurrent: space.id == display.currentSpaceID)
            }
            guard !rows.isEmpty else { continue }
            result[uuid] = Snapshot(rows: rows,
                                    topInset: Self.topInset + barTopOffset(for: screen, bars: bars),
                                    maxWidth: screen.frame.width - 120)
        }
        return result
    }

    /// How far the Spaces bar starts below the display's top edge. Usually 0; non-zero when a
    /// display is arranged at an offset in System Settings.
    private func barTopOffset(for screen: NSScreen, bars: [CGRect]) -> CGFloat {
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY
            ?? NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let matching = bars.compactMap { rect -> CGRect? in
            // Quartz (top-left origin) → AppKit (bottom-left origin).
            let appKit = CGRect(x: rect.minX, y: primaryHeight - rect.maxY,
                                width: rect.width, height: rect.height)
            return appKit.width >= screen.frame.width - 2 ? appKit : nil
        }
        guard let bar = matching.min(by: {
            abs($0.minX - screen.frame.minX) < abs($1.minX - screen.frame.minX)
        }) else { return 0 }
        return max(0, screen.frame.maxY - bar.maxY)
    }

    private func screen(uuid: String) -> NSScreen? {
        NSScreen.screens.first { $0.displayUUID == uuid }
    }

    private func makePanel(for uuid: String, frame: NSRect) -> NSPanel {
        let panel = MissionControlPanel(contentRect: frame,
                                        styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Above the WindowManager shield (19) and everything Mission Control draws, below the
        // screen saver/login window levels that macOS reserves for itself.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panels[uuid] = panel
        return panel
    }
}

/// A panel that can never take focus from Mission Control.
private final class MissionControlPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
