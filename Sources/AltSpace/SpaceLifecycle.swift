// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices
import SwiftUI

/// Why a Space could not be created or removed. The text is what the overview shows.
enum LifecycleError: Error, LocalizedError, Equatable {
    enum NotRemovableReason: Equatable { case fullscreen, lastSpace, unknownSpace }

    case noAccessibility
    case missionControlUnavailable
    case notRemovable(NotRemovableReason)
    case limitReached
    case busy
    case timeout
    case axFailure(String)

    var errorDescription: String? {
        switch self {
        case .noAccessibility: return String(localized: "AltSpace needs Accessibility to add or remove Desktops.")
        case .missionControlUnavailable: return String(localized: "Mission Control didn’t open, so the Desktop list wasn’t reachable.")
        case .notRemovable(.fullscreen): return String(localized: "A fullscreen app’s Space closes when the app leaves fullscreen.")
        case .notRemovable(.lastSpace): return String(localized: "Every display keeps at least one Desktop.")
        case .notRemovable(.unknownSpace): return String(localized: "That Space is gone already.")
        case .limitReached: return String(localized: "macOS allows \(SpaceLifecycle.maxSpacesPerDisplay) Spaces per display.")
        case .busy: return String(localized: "Still finishing the last change.")
        case .timeout: return String(localized: "macOS didn’t confirm the change in time.")
        case .axFailure(let detail): return String(localized: "Mission Control refused the change (\(detail)).")
        }
    }
}

/// Creates and removes Spaces by driving the native Mission Control's Spaces bar through
/// Accessibility (the only route left on macOS 27; see `MissionControlAX`). Every change is
/// verified against `CGS.shared.displays()` — the new id has to appear, the old id has to vanish.
///
/// While the native Mission Control is up (~300 ms measured) it stays under our own surface:
/// the overview's veil when the overview is open, otherwise a blurred cover with a small HUD.
final class SpaceLifecycle {
    static let shared = SpaceLifecycle()
    static let maxSpacesPerDisplay = 16

    /// LEAD SWAP POINT: tell `MissionControlOverlay` not to "replace" the Mission Control we open
    /// on purpose, e.g. `SpaceLifecycle.suppressNativeReplacement = { MissionControlOverlay.shared.suppress(for: $0) }`.
    /// Until wired, the detector's own guard (it ignores native appearances while a full-size
    /// AltSpace surface is on screen — our overview or cover) is what keeps it out of the way.
    static var suppressNativeReplacement: ((TimeInterval) -> Void)?

    private let queue = DispatchQueue(label: "app.altspace.space-lifecycle", qos: .userInitiated)
    private(set) var isBusy = false

    private init() {}

    // MARK: - Create

    /// Adds a Desktop at the end of `displayUUID`'s row. `completion` runs on main with the new id.
    func create(on displayUUID: String, completion: @escaping (Result<CGSSpaceID, LifecycleError>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isBusy else { return completion(.failure(.busy)) }
        guard AXIsProcessTrusted() else { return completion(.failure(.noAccessibility)) }
        guard let display = CGS.shared.displays().first(where: { $0.uuid == displayUUID }) else {
            return completion(.failure(.axFailure("unknown display")))
        }
        guard display.spaceIDs.count < Self.maxSpacesPerDisplay else { return completion(.failure(.limitReached)) }

        let before = Set(display.spaceIDs)
        let bounds = CGS.shared.displayBounds(uuid: displayUUID)
        let cover = begin(.creating, displayUUID: displayUUID)
        queue.async { [weak self] in
            guard let self else { return }
            let started = Date()
            let result = self.withMissionControl(label: "create") { bars -> Result<CGSSpaceID, LifecycleError> in
                guard let bar = MissionControlAX.bar(covering: bounds, in: bars) else {
                    return .failure(.axFailure("no Spaces bar for display"))
                }
                guard let add = bar.addButton else { return .failure(.axFailure("no Add Desktop button")) }
                let error = MissionControlAX.press(add)
                guard error == .success else { return .failure(.axFailure("AXPress \(error.rawValue)")) }
                var created: CGSSpaceID?
                MissionControlDriver.wait(timeout: 1.5) {
                    created = self.spaceIDs(on: displayUUID).first { !before.contains($0) }
                    return created != nil
                }
                return created.map { .success($0) } ?? .failure(.timeout)
            }
            DispatchQueue.main.async {
                HotkeyLog.write("lifecycle create display=\(displayUUID.prefix(8)) result=\(result) \(Int(Date().timeIntervalSince(started) * 1000))ms")
                if case .success(let id) = result {
                    Store.shared.clearMetaForNewSpace(id: id)
                    // A fresh palette slot for the new Space, before anything draws it.
                    Store.shared.assignDefaultColors(to: CGS.shared.spaces())
                }
                self.end(cover, success: result.isSuccess)
                completion(result)
            }
        }
    }

    // MARK: - Remove

    /// The Desktop macOS hands a removed Space's windows to, and the one we step onto first when
    /// removing the current Space: the left neighbour, or the right one for the first Desktop.
    func neighbor(of space: SpaceRef) -> SpaceRef? {
        let row = SpacesModel.shared.spaces.filter { $0.displayUUID == space.displayUUID }
        guard let index = row.firstIndex(where: { $0.id == space.id }) else { return nil }
        let left = row[..<index].last { !$0.isFullscreen }
        let right = row[(index + 1)...].first { !$0.isFullscreen }
        return left ?? right
    }

    /// Whether `remove` can succeed, without touching anything (drives the "×" affordance).
    func removability(of space: SpaceRef) -> LifecycleError? {
        if space.isFullscreen { return .notRemovable(.fullscreen) }
        let desktops = SpacesModel.shared.spaces.filter { $0.displayUUID == space.displayUUID && !$0.isFullscreen }
        guard desktops.contains(where: { $0.id == space.id }) else { return .notRemovable(.unknownSpace) }
        return desktops.count <= 1 ? .notRemovable(.lastSpace) : nil
    }

    /// Removes a Desktop. Its windows are moved by macOS to a neighbour. If it is the current
    /// Space of its display we first switch (animated) to the neighbour, then remove.
    func remove(_ space: SpaceRef, completion: @escaping (Result<Void, LifecycleError>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isBusy else { return completion(.failure(.busy)) }
        if let reason = removability(of: space) { return completion(.failure(reason)) }
        guard AXIsProcessTrusted() else { return completion(.failure(.noAccessibility)) }

        if CGS.shared.currentSpaceID(on: space.displayUUID) == space.id {
            guard let neighbor = neighbor(of: space) else { return completion(.failure(.notRemovable(.lastSpace))) }
            isBusy = true
            if Panels.shared.isOverviewVisible || MissionControlSurface.shared.isVisible {
                // Our surface is on every Space: switch under it, so it never closes and reopens
                // (no flash, selection and filter kept).
                SpacesModel.shared.switchUnderSurface(to: neighbor)
            } else {
                SpacesModel.shared.switchTo(neighbor)
            }
            waitUntilCurrent(neighbor, attempts: 0) { [weak self] landed in
                guard let self else { return }
                self.isBusy = false
                guard landed else { return completion(.failure(.timeout)) }
                self.performRemove(space, completion: completion)
            }
            return
        }
        performRemove(space, completion: completion)
    }

    private func performRemove(_ space: SpaceRef, completion: @escaping (Result<Void, LifecycleError>) -> Void) {
        let model = SpacesModel.shared
        let movedWindows = model.windows(on: space).filter { $0.spaceIDs.count == 1 }.map(\.id)
        let predicted = neighbor(of: space)
        let bounds = CGS.shared.displayBounds(uuid: space.displayUUID)
        let cover = begin(.removing(space.number), displayUUID: space.displayUUID)

        queue.async { [weak self] in
            guard let self else { return }
            let started = Date()
            let result = self.withMissionControl(label: "remove") { bars -> Result<Void, LifecycleError> in
                guard let bar = MissionControlAX.bar(covering: bounds, in: bars) else {
                    return .failure(.axFailure("no Spaces bar for display"))
                }
                // The bar lists the display's Spaces in Mission Control order, same as CGS.
                let ids = self.spaceIDs(on: space.displayUUID)
                guard let index = ids.firstIndex(of: space.id) else { return .failure(.notRemovable(.unknownSpace)) }
                guard bar.desktops.count == ids.count else {
                    return .failure(.axFailure("bar lists \(bar.desktops.count) Spaces, WindowServer \(ids.count)"))
                }
                let button = bar.desktops[index]
                guard button.isRemovable else {
                    return .failure(ids.count <= 1 ? .notRemovable(.lastSpace) : .axFailure("“\(button.title)” has no remove action"))
                }
                let error = MissionControlAX.remove(button)
                guard error == .success else { return .failure(.axFailure("\(MissionControlAX.removeAction) \(error.rawValue)")) }
                let gone = MissionControlDriver.wait(timeout: 1.5) { !self.spaceIDs(on: space.displayUUID).contains(space.id) }
                return gone ? .success(()) : .failure(.timeout)
            }
            DispatchQueue.main.async {
                if case .success = result {
                    // Metadata is keyed by the Space's own uuid, so nothing shifts; just drop the
                    // removed Space's entry.
                    Store.shared.clearMeta(for: space)
                }
                let landed = self.destinationReport(for: movedWindows, predicted: predicted)
                HotkeyLog.write("lifecycle remove space=\(space.number) id=\(space.id) result=\(result) windows=\(movedWindows.count) \(landed) \(Int(Date().timeIntervalSince(started) * 1000))ms")
                self.end(cover, success: result.isSuccess)
                completion(result)
            }
        }
    }

    // MARK: - Shared flow

    /// Opens Mission Control (unless the person already has it open), runs `body` with its bars,
    /// then closes it again. Off main; logs the tree when discovery fails.
    private func withMissionControl<T>(label: String,
                                       _ body: ([MissionControlAX.DisplayBar]) -> Result<T, LifecycleError>) -> Result<T, LifecycleError> {
        let opening = Date()
        let (bars, openedByUs) = MissionControlDriver.open()
        let openMs = Int(Date().timeIntervalSince(opening) * 1000)
        let result: Result<T, LifecycleError>
        if bars.isEmpty {
            result = .failure(.missionControlUnavailable)
        } else {
            result = body(bars)
        }
        if case .failure(let error) = result, error != .timeout || bars.isEmpty {
            HotkeyLog.write("lifecycle \(label) AX failure: \(error) tree: \(MissionControlAX.treeSummary())")
        }
        let closing = Date()
        let how = openedByUs ? MissionControlDriver.close(escapeTag: MissionControlOverlay.syntheticEventTag) : "left open (was open)"
        HotkeyLog.write("lifecycle \(label) mc open=\(openMs)ms bars=\(bars.count) close=\(how) \(Int(Date().timeIntervalSince(closing) * 1000))ms")
        return result
    }

    /// CGS reads stay on main, where the rest of the app reads them.
    private func spaceIDs(on displayUUID: String) -> [CGSSpaceID] {
        let read = { CGS.shared.displays().first { $0.uuid == displayUUID }?.spaceIDs ?? [] }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    private func waitUntilCurrent(_ space: SpaceRef, attempts: Int, then done: @escaping (Bool) -> Void) {
        if CGS.shared.currentSpaceID(on: space.displayUUID) == space.id { return done(true) }
        guard attempts < 30 else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitUntilCurrent(space, attempts: attempts + 1, then: done)
        }
    }

    /// Where the removed Space's windows actually went, versus where we told the person.
    private func destinationReport(for windows: [CGWindowID], predicted: SpaceRef?) -> String {
        guard !windows.isEmpty else { return "" }
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let landed = windows.compactMap { map[$0]?.first }
        let counts = Dictionary(landed.map { ($0, 1) }, uniquingKeysWith: +)
        let summary = counts.map { id, n in "\(spaces.first { $0.id == id }?.number ?? -1)×\(n)" }.joined(separator: ",")
        return "predicted=\(predicted.map { String($0.id) } ?? "-") landed=[\(summary)]"
    }

    // MARK: - Cover

    enum Activity: Equatable { case creating, removing(Int) }

    private func begin(_ activity: Activity, displayUUID: String) -> SpaceLifecycleCover? {
        isBusy = true
        Self.suppressNativeReplacement?(2.5)
        SpaceLifecycleUI.shared.setVeil(true)
        // The overview, Exposé and the Mission Control surface already sit above the native Mission Control
        // (their veil darkens it); anywhere else, bring our own cover.
        guard Panels.shared.mode != .overview, !MissionControlSurface.shared.isVisible,
              !ExposeController.shared.isVisible else { return nil }
        let cover = SpaceLifecycleCover(activity: activity, displayUUID: displayUUID)
        cover.show()
        return cover
    }

    private func end(_ cover: SpaceLifecycleCover?, success: Bool) {
        isBusy = false
        SpaceLifecycleUI.shared.setVeil(false)
        cover?.finish(success: success)
        if Panels.shared.mode == .overview || MissionControlSurface.shared.isVisible { Self.restoreSurfaceFocus() }
    }

    /// Mission Control takes the keyboard while it is up; hand it back to our surface (the overview
    /// or the Mission Control surface) — its panel under the pointer — so typing and arrows work.
    static func restoreSurfaceFocus() {
        let mouse = NSEvent.mouseLocation
        let panels = NSApp.windows.filter {
            $0.level == .screenSaver && $0.canBecomeKey && $0.contentView != nil && !$0.ignoresMouseEvents
        }
        guard let panel = panels.first(where: { $0.frame.contains(mouse) }) ?? panels.first else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
    }

    /// The display under the pointer, where ⌘N and `altspace://space/new` add a Desktop.
    static func displayUnderMouse() -> String? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        return screen?.displayUUID ?? SpacesModel.shared.currentSpace?.displayUUID
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

// MARK: - Metadata

extension Store {
    /// The removed Space's entry goes away entirely (no empty tombstone left in spaces.json).
    func clearMeta(for space: SpaceRef) {
        forget(space)
    }

    /// A brand-new Space starts clean, even if an earlier one at that position left data behind
    /// (e.g. it was removed in the native Mission Control).
    func clearMetaForNewSpace(id: CGSSpaceID) {
        guard let space = CGS.shared.spaces().first(where: { $0.id == id }) else { return }
        forget(space)
    }
}

// MARK: - Cover panel

/// The surface that hides the native Mission Control while a Space is created or removed from
/// outside the overview (menu, deep link). One click-through panel per display, created per use
/// and destroyed after its fade; the HUD sits on the display that changes.
final class SpaceLifecycleCover {
    final class State: ObservableObject {
        enum Phase { case hidden, working, done, failed }
        @Published var phase: Phase = .hidden
    }

    private final class CoverPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let activity: SpaceLifecycle.Activity
    private let displayUUID: String
    private let state = State()
    private var panels: [NSPanel] = []

    init(activity: SpaceLifecycle.Activity, displayUUID: String) {
        self.activity = activity
        self.displayUUID = displayUUID
    }

    func show() {
        for screen in NSScreen.screens {
            let panel = CoverPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            // Above Mission Control's shield (19) and the overview (.screenSaver).
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            // A HUD: themed by the `.hud` surface on this screen (short-lived, so one-shot styling).
            panel.appearance = AppearanceStore.shared.surface(.hud, screen: AppearanceScreen(screen)).nsAppearance
            let hosting = NSHostingView(rootView: SpaceLifecycleCoverView(
                state: state, activity: activity, showsHUD: screen.displayUUID == displayUUID)
                .appearanceScope(.hud, nsScreen: screen))
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
            panel.contentView = hosting
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        DispatchQueue.main.async { [state] in
            withAnimation(AppearanceStore.shared.motion.ease(0.12)) { state.phase = .working }
        }
    }

    /// Plays the result for a beat, fades, then destroys the panels.
    func finish(success: Bool) {
        let motion = AppearanceStore.shared.motion
        withAnimation(motion.spring(response: 0.32)) { state.phase = success ? .done : .failed }
        DispatchQueue.main.asyncAfter(deadline: .now() + (success ? 0.28 : 0.9)) { [self] in
            let fade = motion.duration(0.16)
            withAnimation(.easeIn(duration: fade)) { state.phase = .hidden }
            // Destroyed once the fade (at the theme's speed) is over.
            DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.04) { [self] in
                for panel in panels {
                    panel.orderOut(nil)
                    panel.contentView = nil
                    panel.close()
                }
                panels.removeAll()
            }
        }
    }
}

private struct SpaceLifecycleCoverView: View {
    @ObservedObject var state: SpaceLifecycleCover.State
    let activity: SpaceLifecycle.Activity
    let showsHUD: Bool
    @SurfaceTokens(.hud) private var style

    var body: some View {
        ZStack {
            PanelSurface(style: style)
            // The cover must hide the native Mission Control even on a very translucent theme.
            Rectangle().fill(style.scrimColor.opacity(0.4)).ignoresSafeArea()
            if showsHUD && state.phase != .hidden {
                hud
                    .transition(style.motion.reduceMotion ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .opacity(state.phase == .hidden ? 0 : 1)
        .allowsHitTesting(false)
    }

    private var hud: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: style.radius(7), style: .continuous)
                    .strokeBorder(style.secondaryText, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: style.scaled(34), height: style.scaled(24))
                Image(systemName: icon)
                    .font(.system(size: style.type.size(13), weight: .bold))
                    // Orange marks failure in every theme.
                    .foregroundStyle(state.phase == .failed ? Color.orange : style.primaryText)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(title)
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 20)
        .frame(height: max(56, style.type.size(15) + 36))
        .hudSurface(style, in: Capsule())
    }

    private var icon: String {
        switch state.phase {
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        default: return activity == .creating ? "plus" : "minus"
        }
    }

    private var title: String {
        switch (activity, state.phase) {
        case (.creating, .done): return String(localized: "Desktop added")
        case (.removing, .done): return String(localized: "Desktop removed")
        case (_, .failed): return String(localized: "Couldn’t change Desktops")
        case (.creating, _): return String(localized: "Adding a Desktop…")
        case (.removing(let number), _): return String(localized: "Removing Desktop \(number)…")
        }
    }
}
