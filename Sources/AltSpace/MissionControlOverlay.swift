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
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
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

    /// When true, AltSpace owns the gesture: the native Mission Control is dismissed the moment
    /// it appears and our overview takes its place.
    static var replaceNative: Bool {
        get {
            if let raw = ProcessInfo.processInfo.environment["ALTSPACE_MC_REPLACE"] { return raw != "0" }
            return UserDefaults.standard.object(forKey: replaceKey) as? Bool ?? true
        }
        set { UserDefaults.standard.set(newValue, forKey: replaceKey) }
    }
    private static let replaceKey = "MissionControlOverlay.replaceNative"

    private var lastReplacementAt: TimeInterval = 0
    private(set) var isRunning = false

    private var timer: Timer?
    private var panels: [String: NSPanel] = [:]
    private var snapshots: [String: Snapshot] = [:]
    private var observers: [NSObjectProtocol] = []
    private var lastProbe: Probe?
    private var lastProbeAt: TimeInterval = 0

    private init() {}

    // MARK: - Lifecycle

    /// Starts watching for Mission Control. Idempotent.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        observe()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    /// Stops watching and removes the panels. Call from `applicationWillTerminate` if the app
    /// installs one; the panels belong to this process, so a killed app cannot leave them behind.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        hideAll()
        panels.removeAll()
        snapshots.removeAll()
    }

    /// Dismisses the native overlay and hands the moment to our own overview. The native UI has
    /// no public "close" call, so Escape is posted to it — the same key a person would press.
    private func replaceNativeMissionControl() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastReplacementAt > 1.2 else { return }
        lastReplacementAt = now
        hideAll()

        // Draw on top of Mission Control instead of dismissing it first: pressing Escape here
        // made the native collapse animation play under our panel, which read as a glitch.
        // The native overlay closes by itself the moment a Space is actually switched.
        // `ensure`, never `toggle`: the detector fires every 120 ms while Mission Control is up,
        // and toggling turned that into an open/close loop.
        Panels.shared.ensureOverview()
    }

    /// Close the native overlay if it is still on screen (used when the person cancels).
    func dismissNativeIfVisible() {
        guard isMissionControlVisible(), let source = CGEventSource(stateID: .hidSystemState) else { return }
        let escape = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true)
        let escapeUp = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false)
        escape?.post(tap: .cghidEventTap)
        escapeUp?.post(tap: .cghidEventTap)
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

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                           object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                           object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
    }

    // MARK: - Tick

    private func tick() {
        guard isRunning else {
            hideAll()
            return
        }
        let probe = self.probe()
        guard probe.isMissionControl else {
            hideAll()
            return
        }

        // Replacement is independent from drawing the name strip: the strip is off by default,
        // the takeover is on.
        if Self.replaceNative {
            replaceNativeMissionControl()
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
                panel.contentView = NSHostingView(rootView: Ribbon(snapshot: snapshot))
            }
            if !panel.isVisible {
                // Never `makeKey`: the panel must not take focus from Mission Control.
                panel.orderFrontRegardless()
            }
        }
        for (uuid, panel) in panels where next[uuid] == nil && panel.isVisible {
            panel.orderOut(nil)
        }
        snapshots = next
    }

    private func hideAll() {
        guard !panels.isEmpty else { return }
        for panel in panels.values where panel.isVisible { panel.orderOut(nil) }
        snapshots.removeAll()
    }

    // MARK: - Overlay probe

    private struct Probe {
        var isMissionControl: Bool
        /// Spaces bar rects in Quartz global coordinates (origin top-left of the main display).
        var bars: [CGRect]

        static let none = Probe(isMissionControl: false, bars: [])
    }

    /// The surface owners macOS uses for the overview on 26/27; `Dock` on older builds.
    private static let overlayOwners: Set<String> = ["WindowManager", "Dock", "Mission Control"]

    private func probe() -> Probe {
        let now = CACurrentMediaTime()
        if let lastProbe, now - lastProbeAt < 0.05 { return lastProbe }

        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        var shields: [CGRect] = []
        var bars: [CGRect] = []
        for info in list {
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
        // least as big as a display is an overview.
        let screenSizedShield = shields.contains { shield in
            NSScreen.screens.contains { screen in
                shield.width >= screen.frame.width - 1 && shield.height >= screen.frame.height - 1
            }
        }
        let result = Probe(isMissionControl: screenSizedShield && !bars.isEmpty, bars: bars)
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

    private struct Chip: View {
        let row: Row

        var body: some View {
            HStack(spacing: 6) {
                Circle()
                    .fill(row.color)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(.black.opacity(row.isCurrent ? 0.15 : 0), lineWidth: 0.5))
                Text(row.name)
                    .font(.system(size: 12, weight: row.isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(row.isCurrent ? Color.black.opacity(0.85) : Color.white.opacity(0.92))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(row.isCurrent ? Color.white.opacity(0.92) : Color.black.opacity(0.42))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(row.isCurrent ? 0.0 : 0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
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
