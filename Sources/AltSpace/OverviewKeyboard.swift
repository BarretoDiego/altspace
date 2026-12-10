// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Open/close animation state shared by every overview panel (one per display), plus the
/// open-to-first-frame measurement.
final class OverviewPresentation: ObservableObject {
    static let shared = OverviewPresentation()
    static let openDuration: TimeInterval = 0.16
    static let closeDuration: TimeInterval = 0.13

    /// The close fade at the theme's motion speed. `Panels` reaps the panels after this long, so
    /// the fade and the teardown always agree.
    static var effectiveCloseDuration: TimeInterval {
        AppearanceStore.shared.motion.duration(closeDuration)
    }

    @Published private(set) var isShown = false
    private var openedAt: CFTimeInterval = 0
    private var logged = false

    /// Called by `Panels` right before the panels are built.
    func begin(at time: CFTimeInterval) {
        openedAt = time
        logged = false
        isShown = false
    }

    /// Called from the first panel's `onAppear`: animate in, and log how long the open took.
    func appeared(display: String) {
        if !logged {
            logged = true
            let appear = Int((CACurrentMediaTime() - openedAt) * 1000)
            // The next main-queue turn runs after this frame's transaction has been committed.
            DispatchQueue.main.async { [openedAt] in
                let committed = Int((CACurrentMediaTime() - openedAt) * 1000)
                HotkeyLog.write("overview timing: show→onAppear \(appear)ms, show→first commit \(committed)ms (display \(display.prefix(8)))")
            }
        }
        guard !isShown else { return }
        withAnimation(AppearanceStore.shared.motion.ease(Self.openDuration)) { isShown = true }
    }

    func hide() {
        withAnimation(.easeIn(duration: Self.effectiveCloseDuration)) { isShown = false }
    }
}

/// Opt-in render counter (`defaults write app.altspace.AltSpace Overview.traceRenders -bool YES`)
/// used to verify that hover and selection only re-render the cards that changed.
enum OverviewRenderTrace {
    static let enabled = UserDefaults.standard.bool(forKey: "Overview.traceRenders")
    private static var counts: [String: Int] = [:]
    private static var flush: DispatchWorkItem?

    static func hit(_ name: String) {
        guard enabled else { return }
        counts[name, default: 0] += 1
        flush?.cancel()
        let work = DispatchWorkItem {
            let line = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            HotkeyLog.write("renders: \(line)")
            counts.removeAll()
        }
        flush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

/// Column counts the grid actually laid out, per display, so arrow keys can move spatially.
enum OverviewGrid {
    static var columns: [String: Int] = [:]
}

/// Keyboard for the overview (PARITY SP-022): 1…0 jump, arrows move spatially, Tab/⇧Tab step,
/// typing filters, Return switches, Esc clears the filter first and closes on the second press.
enum OverviewKeyboard {
    /// keyCode → Space number on the top row (0 is the tenth Space). The Arrange sheet reads it
    /// too (1…9 pick a layout).
    static let digitKeys: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 10,
    ]

    static func handle(_ event: NSEvent, close: () -> Void) -> Bool {
        // The Escape that dismisses the native overlay is not the person's: swallow it.
        if MissionControlOverlay.isSynthetic(event) { return true }
        // The Arrange sheet is modal: its keys (Esc closes it, not the overview) and nothing else.
        if OverviewDockUI.shared.arranging != nil { return OverviewArrangeKeys.handle(event) }
        // Create/remove-Space keys and its confirmation own Esc/Return while it is showing.
        if OverviewSpaceControls.handleKey(event) { return true }
        let model = SpacesModel.shared
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        switch event.keyCode {
        case 53: // esc
            if !model.filter.isEmpty {
                model.filter = ""
                model.selection = 0
            } else {
                close()
            }
            return true
        case 36, 76: // return / enter
            let visible = model.visibleSpaces
            if visible.indices.contains(model.selection) { model.switchTo(visible[model.selection]) }
            return true
        case 49 where model.filter.isEmpty: // space, like Return, until the user starts typing
            let visible = model.visibleSpaces
            if visible.indices.contains(model.selection) { model.switchTo(visible[model.selection]) }
            return true
        case 48: // tab
            step(by: event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        case 123, 124:
            // Typing in the search field: ←/→ move its cursor (↑/↓ and Tab still move the selection).
            if !model.filter.isEmpty, event.window?.firstResponder is NSTextView { return false }
            move(event.keyCode == 123 ? .left : .right)
            return true
        case 125: move(.down); return true
        case 126: move(.up); return true
        default:
            break
        }
        if flags.isEmpty, model.filter.isEmpty, let number = digitKeys[event.keyCode] {
            HotkeyLog.write("overview key: jump \(number)")
            model.switchTo(number: number)
            return true
        }
        // Typing filters even when the search field lost focus (a click on a card, for instance).
        if flags.isEmpty, !(event.window?.firstResponder is NSTextView),
           let characters = event.characters, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).union(.whitespaces).contains($0) }) {
            model.filter += characters
            return true
        }
        if event.keyCode == 51, !(event.window?.firstResponder is NSTextView), !model.filter.isEmpty { // delete
            model.filter.removeLast()
            return true
        }
        return false
    }

    static func step(by delta: Int) {
        let model = SpacesModel.shared
        let count = model.visibleSpaces.count
        guard count > 0 else { return }
        model.selection = (model.selection + delta + count) % count
    }

    enum Direction { case left, right, up, down }

    /// Left/right walk the reading order (crossing from one display's grid to the next one's);
    /// up/down jump a row inside the current display's grid.
    static func move(_ direction: Direction) {
        let model = SpacesModel.shared
        let visible = model.visibleSpaces
        guard !visible.isEmpty else { return }
        let current = min(max(0, model.selection), visible.count - 1)
        let target: Int
        switch direction {
        case .left: target = max(0, current - 1)
        case .right: target = min(visible.count - 1, current + 1)
        case .up, .down:
            let display = visible[current].displayUUID
            let group = visible.indices.filter { visible[$0].displayUUID == display }
            guard let local = group.firstIndex(of: current) else { return }
            let columns = max(1, OverviewGrid.columns[display] ?? group.count)
            var next = direction == .up ? local - columns : local + columns
            if direction == .down, next >= group.count {
                // A shorter last row: land on its last card instead of doing nothing.
                let lastRowStart = (group.count - 1) / columns * columns
                next = local < lastRowStart ? group.count - 1 : local
            }
            guard group.indices.contains(next) else { return }
            target = group[next]
        }
        model.selection = target
    }
}
