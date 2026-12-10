// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import ApplicationServices
import SwiftUI

/// Window actions started from the overview: move to another Space, close.
/// Everything that can block (WindowServer round-trips, synthetic drags, AX calls into other apps)
/// runs on a background queue; the overview keeps drawing meanwhile.
enum OverviewWindowActions {
    private static let queue = DispatchQueue(label: "app.altspace.overview.actions", qos: .userInitiated)

    // MARK: - The one call into WindowMover

    /// The only place the overview asks `WindowMover` to move. If its signature changes, adapt
    /// this function and nothing else. `WindowMover` works on its own queue; `completion` runs on main.
    private static func performMove(_ window: WindowInfo, to space: SpaceRef, options: WindowMover.Options,
                                    completion: @escaping (_ ok: Bool, _ reason: String?) -> Void) {
        WindowMover.move(window, to: space, options: options) { result in
            switch result {
            case .success: completion(true, nil)
            case .failure(let error): completion(false, describe(error))
            }
        }
    }

    /// Error text comes from `WindowMover` itself (it is a `LocalizedError`), so new cases need
    /// no change here.
    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(localized: "The move didn’t land (\(String(describing: error))).")
    }

    /// A silent move (process assignment, a hop to a display that stays put) works under our
    /// panels; anything that drives the cursor or flips a Space needs the real window on top,
    /// so the overview steps aside while it runs (hidden, click-through) and comes back as it was.
    private static func needsClearScreen(_ window: WindowInfo, _ space: SpaceRef) -> Bool {
        guard case .success(let plan) = WindowMover.plan(window, to: space) else { return false }
        return !plan.isSilent
    }

    // MARK: - Move

    /// "Send the front window here": the window that was in front when the overview opened.
    static func moveFrontWindow(to space: SpaceRef) {
        guard let recorded = Panels.shared.previousFrontWindow else {
            OverviewFeedback.shared.show(String(localized: "No window was in front when the overview opened."), isError: true)
            return
        }
        guard let window = SpacesModel.shared.windows.first(where: { $0.id == recorded.id }) else {
            OverviewFeedback.shared.show(String(localized: "That window is gone."), isError: true)
            return
        }
        guard !window.spaceIDs.contains(space.id) else {
            OverviewFeedback.shared.show(String(localized: "\(window.app) is already on \(Store.shared.name(for: space))."), isError: false)
            return
        }
        move(window, to: space)
    }

    /// `hint`: where on the destination desktop it was dropped, as a unit point of its display
    /// (a drop on a card, which is a miniature of that desktop); nil when unknown. Once the move
    /// landed, `WindowLanding` puts the window somewhere sensible on that desktop.
    static func move(_ window: WindowInfo, to space: SpaceRef, hint: CGPoint? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !window.spaceIDs.contains(space.id) else { return }
        guard !space.isFullscreen else {
            OverviewFeedback.shared.show(String(localized: "Fullscreen Spaces only hold their own app."), isError: true)
            return
        }
        let name = Store.shared.name(for: space)
        let started = CACurrentMediaTime()
        OverviewFeedback.shared.show(String(localized: "Moving \(window.app) to \(name)…"), isError: false, sticky: true)
        // The card shows the window on its destination at once: that is "where it goes". Sprung
        // only with "Animate window drag" on (and Reduce Motion off); otherwise it just appears.
        withAnimation(WindowDragMotion.moveAnimation) {
            SpacesModel.shared.beginPendingMove(window.id, to: space.id)
        }

        queue.async {
            // Planning reads the WindowServer topology: keep it off the main thread too.
            let carry = needsClearScreen(window, space)
            DispatchQueue.main.async {
                let finish: (Bool, String?) -> Void = { ok, reason in
                    let ms = Int((CACurrentMediaTime() - started) * 1000)
                    HotkeyLog.write("overview move wid=\(window.id) app=\(window.app) to=\(space.number) ok=\(ok) carry=\(carry) \(ms)ms \(reason ?? "")")
                    let model = SpacesModel.shared
                    withAnimation(WindowDragMotion.moveAnimation) {
                        model.endPendingMove(window.id)
                    }
                    model.prefetchThumbnails()
                    if ok {
                        OverviewFeedback.shared.show(String(localized: "Moved \(window.app) to \(name)"), isError: false)
                        arrived(window, on: space, hint: hint)
                    } else {
                        OverviewFeedback.shared.show(reason ?? String(localized: "The move failed."), isError: true)
                    }
                }
                guard carry else {
                    performMove(window, to: space, options: .default, completion: finish)
                    return
                }
                // A carry: once the card has shown the window on its destination, the overview
                // steps off screen and the window is carried straight to that desktop (pointer
                // hidden, the person's mouse held off), where it ends focused. The overview comes
                // back only to say why, if it failed. The pause only lets the spring be seen:
                // with "Animate window drag" off there is none.
                DispatchQueue.main.asyncAfter(deadline: .now() + WindowDragMotion.carryLead) {
                    Panels.shared.setOverviewPassThrough(true)
                    performMove(window, to: space, options: .follow) { ok, reason in
                        if ok {
                            SpacesModel.shared.endPendingMove(window.id)
                            Panels.shared.finishOverviewAfterCarry()
                            arrived(window, on: space, hint: hint)
                            HotkeyLog.write("overview move wid=\(window.id) app=\(window.app) to=\(space.number) ok=true carry=true \(Int((CACurrentMediaTime() - started) * 1000))ms")
                        } else {
                            Panels.shared.setOverviewPassThrough(false)
                            finish(false, reason)
                        }
                    }
                }
            }
        }
    }

    /// The person moved it here: let `WindowLanding` find it a good spot (now if the desktop is
    /// on screen, else when it is shown). Only from this user-initiated path; swaps and restores
    /// keep their frames.
    private static func arrived(_ window: WindowInfo, on space: SpaceRef, hint: CGPoint?) {
        WindowLanding.shared.arrived(windowID: window.id, spaceID: space.id, displayUUID: space.displayUUID,
                                     hint: hint, origin: window.frame)
    }

    // MARK: - Close

    static func close(_ window: WindowInfo) {
        queue.async {
            let closed = pressCloseButton(of: window)
            DispatchQueue.main.async {
                HotkeyLog.write("overview close wid=\(window.id) app=\(window.app) ok=\(closed)")
                if !closed {
                    OverviewFeedback.shared.show(String(localized: "\(window.app) didn’t expose a close button for that window."), isError: true)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    SpacesModel.shared.refresh()
                    SpacesModel.shared.prefetchThumbnails()
                }
            }
        }
    }

    private static func pressCloseButton(of window: WindowInfo) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.8)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement]
        else { return false }
        for element in list {
            var id: CGWindowID = 0
            guard overviewAXWindowID(element, &id) == .success, id == window.id else { continue }
            var button: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
                  let closeButton = button, CFGetTypeID(closeButton) == AXUIElementGetTypeID()
            else { return false }
            return AXUIElementPerformAction(closeButton as! AXUIElement, kAXPressAction as CFString) == .success
        }
        return false
    }
}

@_silgen_name("_AXUIElementGetWindow")
private func overviewAXWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

/// The small status chip at the bottom of the overview: "Moving…", "Moved", or why it failed.
final class OverviewFeedback: ObservableObject {
    static let shared = OverviewFeedback()

    struct Message: Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    @Published private(set) var message: Message?
    private var dismiss: DispatchWorkItem?

    /// `text` is shown translated: callers pass `String(localized:)`, and a plain English literal
    /// from elsewhere is looked up here (`loc` leaves an unknown or translated text as it is).
    func show(_ text: String, isError: Bool = true, sticky: Bool = false) {
        dismiss?.cancel()
        message = Message(text: loc(text), isError: isError)
        guard !sticky else { return }
        let work = DispatchWorkItem { [weak self] in self?.message = nil }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 4 : 2.2), execute: work)
    }

    func clear() {
        dismiss?.cancel()
        message = nil
    }
}

/// Drawn as a HUD: it names the `.hud` surface (inheriting the host's screen), so its colours,
/// border and motion follow the HUD settings rather than the overview's.
struct OverviewFeedbackChip: View {
    var body: some View {
        OverviewFeedbackChipContent()
            .appearanceScope(.hud)
    }
}

private struct OverviewFeedbackChipContent: View {
    @ObservedObject private var feedback = OverviewFeedback.shared
    @SurfaceTokens(.hud) private var style

    var body: some View {
        ZStack {
            if let message = feedback.message {
                HStack(spacing: 8) {
                    Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "arrow.right.square")
                        .font(.system(size: style.type.size(12), weight: .semibold))
                        // The warning orange is semantic, not theme colour.
                        .foregroundStyle(message.isError ? Color(red: 1, green: 0.62, blue: 0.35) : style.secondaryText)
                    Text(message.text)
                        .font(style.type.emphasis)
                        .foregroundStyle(style.primaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: max(34, style.type.size(13) + 20))
                .hudSurface(style, in: Capsule())
                .transition(style.motion.reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                .id(message.id)
            }
        }
        .animation(style.motion.ease(0.18), value: feedback.message)
        .allowsHitTesting(false)
    }
}
