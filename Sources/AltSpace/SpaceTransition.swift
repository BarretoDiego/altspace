// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreGraphics
import QuartzCore

/// The animation shown whenever AltSpace changes a Space.
///
/// macOS 27 has no hook into the native slide (`CGSSetWorkspaceWithTransition` is gone and
/// synthetic ⌃←/→ are ignored), so the slide is ours. For every display whose Space changes:
///
/// 1. capture that display as it is now (without AltSpace's own windows) and cover it with a
///    filmstrip overlay: one slot per Space of the display, the source slot holding the capture,
///    the others a recent real frame or a composition (desktop picture + window thumbnails);
/// 2. switch the Space instantly underneath (`body`);
/// 3. scroll the strip to the destination slot with one render-server animation (passing through
///    every Space in between), while the real destination is captured beneath the overlay and
///    cross-faded into its slot;
/// 4. fade the overlay out over the now identical real screen and destroy it.
///
/// A new switch while a strip is scrolling retargets it from its visible position, so rapid
/// presses read as one continuous scroll and never stack overlays.
///
/// Style, speed and bounce come from the theme (`AppearanceStore.shared.spaceTransition`):
/// `.slide` is the strip, `.fade` a short Core Animation cross-fade of the frozen frame (what
/// Reduce Motion turns a slide into when the theme honours it), `.none` switches instantly, as
/// does `Preferences.animateSpaceSwitch` off.
final class SpaceTransition {
    static let shared = SpaceTransition()

    private var overlays: [String: TransitionOverlay] = [:]
    private let captureQueue = DispatchQueue(label: "app.altspace.transition.capture", qos: .userInteractive)
    private var pendingLog: [String] = []

    private init() {
        DispatchQueue.main.async { TransitionCapture.Wallpapers.shared.learn() }
    }

    // MARK: - API

    /// Decodes desktop pictures ahead of the first transition. Cheap; call at launch.
    func prewarm() {
        TransitionCapture.Wallpapers.shared.learn()
    }

    /// Animates `switchSpace`, which must change the Space of `to`'s display synchronously.
    /// `from` is only a hint: the source is always the Space currently shown on `to`'s display.
    func perform(from: SpaceRef?, to: SpaceRef, switchSpace: @escaping () -> Void) {
        perform(targets: [to], switchSpace)
    }

    /// For "focus this window" actions (switcher, Exposé, overview tiles): animates the Space change
    /// the focus will cause, if any. `body` must start the switch synchronously (e.g.
    /// `CGS.shared.switchTo(spaceID:on:)` or `CGS.shared.focus(window:spaces:)`).
    func performForWindowFocus(window: WindowInfo, _ body: @escaping () -> Void) {
        guard let target = CGS.targetSpace(for: window, spaces: SpacesModel.shared.spaces),
              CGS.shared.currentSpaceID(on: target.displayUUID) != target.id
        else {
            body()
            return
        }
        perform(targets: [target], body)
    }

    /// The general form: every display that has a target Space animates; `body` performs all the
    /// switches synchronously. One target per display (the last one wins).
    func perform(targets: [SpaceRef], _ body: @escaping () -> Void) {
        let trigger = CACurrentMediaTime()
        let spec: SpaceTransitionSpec? = Thread.isMainThread ? AppearanceStore.shared.spaceTransition : nil
        guard Thread.isMainThread, Preferences.animateSpaceSwitch, let spec, spec.style != .none,
              !targets.isEmpty else {
            if Thread.isMainThread {
                note("skipped (pref=\(Preferences.animateSpaceSwitch) style=\(spec?.style.rawValue ?? "-"))")
            }
            body()
            flushLogIfIdle()
            return
        }
        // The theme already folds the system Reduce Motion in (slide → fade when it honours it).
        let reduceMotion = spec.style == .fade
        let topology = CGS.shared.displays()

        var byDisplay: [String: SpaceRef] = [:]
        for target in targets { byDisplay[target.displayUUID] = target }

        var starts: [(TransitionOverlay, SpaceRef)] = []
        for (uuid, target) in byDisplay {
            guard let info = topology.first(where: { $0.uuid == uuid }),
                  info.spaceIDs.contains(target.id),
                  let display = TransitionCapture.display(uuid: uuid)
            else { continue }

            if let running = overlays[uuid], running.isAlive {
                if running.mode == .scroll, !reduceMotion, running.spaceIDs == info.spaceIDs {
                    if running.targetSpace != target.id { starts.append((running, target)) }
                    continue
                }
                running.teardown(reason: "replaced")
            }
            guard info.currentSpaceID != target.id else { continue }

            let captureStart = CACurrentMediaTime()
            guard let image = TransitionCapture.captureNow(display) else {
                note("display=\(uuid.prefix(8)) no source capture, instant switch")
                continue
            }
            let captureMs = (CACurrentMediaTime() - captureStart) * 1000
            TransitionCapture.FrameCache.shared.store(image, for: info.currentSpaceID)

            let overlay = TransitionOverlay(display: display, spaceIDs: info.spaceIDs,
                                            mode: reduceMotion ? .fade : .scroll,
                                            source: info.currentSpaceID, sourceImage: image,
                                            target: target.id, triggerAt: trigger)
            overlay.destinationNote = String(format: "srcCapture=%.0fms", captureMs) + " dest=pending"
            overlay.onFinished = { [weak self] finished in self?.finished(finished) }
            overlay.show()
            overlays[uuid] = overlay
            starts.append((overlay, target))
        }

        // The frozen frames must be committed before the desktop changes underneath them.
        CATransaction.flush()
        body()

        for (overlay, target) in starts {
            overlay.scroll(to: target.id, reduceMotion: reduceMotion, spec: spec)
            if overlay.mode == .scroll { captureDestination(overlay, target: target, attempt: 0) }
        }
        if starts.isEmpty { flushLogIfIdle() }
    }

    /// Removes every overlay now (e.g. before showing a panel that must not be covered).
    func cancel() {
        for overlay in overlays.values { overlay.teardown(reason: "cancel") }
        overlays.removeAll()
    }

    /// True while any transition overlay is on screen.
    var isRunning: Bool { overlays.values.contains { $0.isAlive } }

    // MARK: - Destination frame

    /// Waits for the WindowServer to report the destination as current, gives the compositor two
    /// frames to draw it, then captures beneath the overlay off the main thread.
    private func captureDestination(_ overlay: TransitionOverlay, target: SpaceRef, attempt: Int) {
        guard overlay.isAlive, overlay.targetSpace == target.id else { return }
        let uuid = target.displayUUID
        if CGS.shared.currentSpaceID(on: uuid) != target.id {
            guard attempt < 10 else {
                overlay.destinationNote = overlay.destinationNote.replacingOccurrences(of: "dest=pending", with: "dest=never-current")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                self?.captureDestination(overlay, target: target, attempt: attempt + 1)
            }
            return
        }
        let display = overlay.display
        let requested = CACurrentMediaTime()
        captureQueue.asyncAfter(deadline: .now() + 0.034) {
            TransitionCapture.captureBeneathOverlay(display) { image, method in
                DispatchQueue.main.async {
                    let ms = (CACurrentMediaTime() - overlay.triggerAt) * 1000
                    let took = (CACurrentMediaTime() - requested) * 1000
                    guard let image else {
                        overlay.destinationNote = overlay.destinationNote.replacingOccurrences(of: "dest=pending", with: "dest=failed(\(method))")
                        return
                    }
                    // Only label it with the Space if that Space is still the one shown.
                    guard CGS.shared.currentSpaceID(on: uuid) == target.id else { return }
                    TransitionCapture.FrameCache.shared.store(image, for: target.id)
                    guard overlay.isAlive else { return }
                    overlay.setReal(image, for: target.id)
                    overlay.destinationNote = overlay.destinationNote.replacingOccurrences(
                        of: "dest=pending", with: String(format: "dest=%@ +%.0fms (capture %.0fms)", method, ms, took))
                }
            }
        }
    }

    // MARK: - Bookkeeping

    private func finished(_ overlay: TransitionOverlay) {
        if overlays[overlay.display.uuid] === overlay { overlays.removeValue(forKey: overlay.display.uuid) }
        note(overlay.summary)
        flushLogIfIdle()
    }

    /// Log lines are buffered while an overlay is up: `HotkeyLog.write` rewrites a file on the
    /// main thread, which has no place in the middle of a transition.
    private func note(_ line: String) {
        pendingLog.append("transition: " + line)
    }

    private func flushLogIfIdle() {
        guard !isRunning, !pendingLog.isEmpty else { return }
        let lines = pendingLog
        pendingLog.removeAll()
        DispatchQueue.main.async { lines.forEach(HotkeyLog.write) }
    }
}
