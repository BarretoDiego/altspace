// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics

// The switcher's decisions with no AppKit, no WindowServer and no global state, so
// `--switcher-selftest` can drive them with synthetic inputs. `SwitcherController` and
// `SwitcherSession` call exactly these functions; nothing here is a copy of their logic.

// MARK: - Hold modifier

/// One hold session's modifier state (⌥Tab, ⌘Tab, ⌥`).
///
///   begin(from a key press) → held; the press itself proves the modifiers were down
///   modifiers ⊇ hold          → still held
///   modifiers ⊉ hold          → commit (or, while searching, stop holding and keep the panel)
///   showDelay elapsed, held   → show the panel
///
/// A release that lands before main even ran `begin` (a fast tap) is caught by the first poll and
/// commits without the panel ever appearing.
struct SwitcherHold: Equatable {
    enum Effect: Equatable {
        case none
        /// Switch to the selection and close.
        case commit
        /// Search sessions survive the release: Return commits, Esc closes.
        case keepOpen
    }

    private(set) var holdFlags: CGEventFlags
    /// The hold modifiers have been seen down. A session opened by a key press starts true; one
    /// opened without a physical modifier (debug notification) waits to see them first.
    private(set) var sawDown: Bool
    private(set) var isHolding = true
    let beganAt: TimeInterval
    let showDelay: TimeInterval

    static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    init(holdFlags: CGEventFlags, fallback: CGEventFlags, modifiersDown: Bool, now: TimeInterval,
         showDelay: TimeInterval) {
        var flags = holdFlags.intersection(Self.modifierMask).subtracting(.maskShift)
        if flags.isEmpty { flags = fallback }
        self.holdFlags = flags
        self.sawDown = modifiersDown
        self.beganAt = now
        self.showDelay = showDelay
    }

    /// Feed every modifier change and every poll.
    mutating func modifiersChanged(_ current: CGEventFlags, searching: Bool) -> Effect {
        guard isHolding else { return .none }
        if current.intersection(Self.modifierMask).isSuperset(of: holdFlags) {
            sawDown = true
            return .none
        }
        guard sawDown else { return .none }
        isHolding = false
        return searching ? .keepOpen : .commit
    }

    /// The panel appears only if the modifier is still held when the show delay is over.
    func shouldShow(now: TimeInterval) -> Bool {
        isHolding && now - beganAt >= showDelay - 0.0005
    }

    /// The real modifier state right now (any thread).
    static func currentModifiers() -> CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState).intersection(modifierMask)
    }
}

// MARK: - Keys inside a session

/// What a key pressed inside an open session means. Letters always filter; actions need a
/// modifier on top of the hold modifier (⌥Tab: ⌘W ⌘M ⌘H ⌘Q ⌘F), except ⌘Tab's native bare Q and H.
enum SwitcherKeyCommand: Equatable {
    enum Action: Equatable { case close, minimize, hide, quit, fullscreen }

    case next(reverse: Bool)
    /// ` in ⌘Tab: open the selected app's windows (or step them when already open).
    case grave(reverse: Bool)
    case escape
    case commit
    case bringHere
    case left, right, up, down, home, end
    case deleteBackward
    case action(Action)
    case filter(String)
    case ignore

    enum Key {
        static let tab: CGKeyCode = 48, grave: CGKeyCode = 50, escape: CGKeyCode = 53
        static let returnKey: CGKeyCode = 36, enter: CGKeyCode = 76, delete: CGKeyCode = 51
        static let left: CGKeyCode = 123, right: CGKeyCode = 124, down: CGKeyCode = 125, up: CGKeyCode = 126
        static let home: CGKeyCode = 115, end: CGKeyCode = 119
        static let w: CGKeyCode = 13, m: CGKeyCode = 46, h: CGKeyCode = 4, q: CGKeyCode = 12, f: CGKeyCode = 3
    }

    /// - Parameters:
    ///   - holdFlags: the modifiers holding the session open (empty for toggle sessions).
    ///   - appsSession: a ⌘Tab session showing apps (not expanded into windows).
    static func classify(code: CGKeyCode, flags: CGEventFlags, holdFlags: CGEventFlags, characters: String,
                         isRepeat: Bool, appsSession: Bool) -> SwitcherKeyCommand {
        let flags = flags.intersection(SwitcherHold.modifierMask)
        let shift = flags.contains(.maskShift)
        let extra = flags.subtracting(holdFlags).subtracting(.maskShift)
        // Holding a key repeats it. Cycling keys may repeat; anything that acts or types may not,
        // or holding W would close one window after another.
        let repeatable: Set<CGKeyCode> = [Key.tab, Key.grave, Key.left, Key.right, Key.up, Key.down, Key.delete]
        if isRepeat && !repeatable.contains(code) { return .ignore }

        switch code {
        case Key.tab: return .next(reverse: shift)
        case Key.grave: return .grave(reverse: shift)
        case Key.escape: return .escape
        case Key.returnKey, Key.enter:
            // ⌘↵ brings the window here; with ⌘ as the hold key (⌘Tab) that is ⌘⌥↵.
            let bring = extra.contains(.maskCommand)
                || (holdFlags.contains(.maskCommand) && extra.contains(.maskAlternate))
            return bring ? .bringHere : .commit
        case Key.left: return .left
        case Key.right: return .right
        case Key.up: return .up
        case Key.down: return .down
        case Key.home: return .home
        case Key.end: return .end
        case Key.delete: return .deleteBackward
        default: break
        }

        if extra.contains(.maskCommand) || extra.contains(.maskControl) {
            // An explicit action; never typed into the filter.
            switch code {
            case Key.w: return .action(.close)
            case Key.m: return .action(.minimize)
            case Key.h: return .action(.hide)
            case Key.q: return .action(.quit)
            case Key.f: return .action(.fullscreen)
            default: return .ignore
            }
        }
        // ⌘Tab: Q and H with only ⌘ held quit and hide, like the system switcher.
        if appsSession, holdFlags.contains(.maskCommand), extra.isEmpty {
            if code == Key.q { return .action(.quit) }
            if code == Key.h { return .action(.hide) }
        }
        let typed = characters.filter { $0.isLetter || $0.isNumber || $0.isPunctuation || $0 == " " }
        return typed.isEmpty ? .ignore : .filter(typed.lowercased())
    }
}

// MARK: - Selection

/// Index arithmetic over a list where some tiles cannot be landed on by the keyboard (⌘Tab apps
/// with no windows: visible, clickable, but Tab and the arrows walk past them).
enum SwitcherSelection {
    /// Hold sessions open on the previous window/app: the first selectable tile after the current
    /// one. Reverse opens on the last selectable tile. Never a windowless app, unless every tile is.
    static func defaultIndex(selectable: [Bool], firstIsCurrent: Bool, reverse: Bool) -> Int? {
        guard !selectable.isEmpty else { return nil }
        if reverse { return selectable.lastIndex(of: true) ?? selectable.count - 1 }
        let start = firstIsCurrent ? 1 : 0
        if let index = selectable.indices.dropFirst(start).first(where: { selectable[$0] }) { return index }
        // Nothing else to land on: stay on the current one (a commit is then a no-op).
        return selectable.firstIndex(of: true) ?? 0
    }

    /// Next/previous selectable tile, wrapping. nil when nothing is selectable.
    static func step(from index: Int?, delta: Int, selectable: [Bool]) -> Int? {
        let count = selectable.count
        guard count > 0, selectable.contains(true), delta != 0 else { return index }
        var cursor = index ?? (delta > 0 ? -1 : count)
        for _ in 0..<count {
            cursor = ((cursor + delta) % count + count) % count
            if selectable[cursor] { return cursor }
        }
        return index
    }

    /// Home/End: the first/last selectable tile.
    static func edge(last: Bool, selectable: [Bool]) -> Int? {
        last ? selectable.lastIndex(of: true) : selectable.firstIndex(of: true)
    }

    /// The selected tile vanished (closed, filtered): the nearest selectable tile at or after its
    /// old place, else before it.
    static func replacement(near index: Int, selectable: [Bool]) -> Int? {
        guard !selectable.isEmpty else { return nil }
        let start = min(max(index, 0), selectable.count - 1)
        if let after = selectable.indices[start...].first(where: { selectable[$0] }) { return after }
        if let before = selectable.indices[..<start].last(where: { selectable[$0] }) { return before }
        return start
    }
}

// MARK: - Pointer

/// Opening the panel under a resting pointer must not steal the selection: hover only steers it
/// after the pointer really moved, and not in the first moments after the panel appeared.
struct SwitcherHoverGate {
    let origin: CGPoint
    let shownAt: TimeInterval
    private(set) var armed = false

    static let minDistance: CGFloat = 8
    static let minDelay: TimeInterval = 0.15

    init(origin: CGPoint, shownAt: TimeInterval) {
        self.origin = origin
        self.shownAt = shownAt
    }

    mutating func accepts(_ point: CGPoint, now: TimeInterval) -> Bool {
        if armed { return true }
        guard now - shownAt >= Self.minDelay,
              hypot(point.x - origin.x, point.y - origin.y) > Self.minDistance else { return false }
        armed = true
        return true
    }
}

// MARK: - Self-test (`--switcher-selftest`)

enum SwitcherSelfTest {
    /// `extra`: checks that need the app's types (`SwitcherSelfTest.layoutChecks()`); the core
    /// above them compiles on its own.
    static func run(extra: [(String, Bool)] = []) -> (report: String, passed: Bool) {
        var lines: [String] = []
        func check(_ name: String, _ condition: Bool) {
            lines.append("\(condition ? "PASS" : "FAIL") \(name)")
        }
        let cmd = CGEventFlags.maskCommand, opt = CGEventFlags.maskAlternate, shift = CGEventFlags.maskShift
        let delay = 0.11

        // 1. Fast ⌘Tab tap: the release lands before the panel's show time → commit, never shown.
        do {
            var hold = SwitcherHold(holdFlags: cmd, fallback: cmd, modifiersDown: true, now: 0, showDelay: delay)
            let first = hold.modifiersChanged([], searching: false)   // first poll after begin
            check("fast tap commits", first == .commit)
            check("fast tap never shows the panel", !hold.shouldShow(now: 0.2))
            check("fast tap commits once", hold.modifiersChanged([], searching: false) == .none)
        }
        // 1b. The release flagsChanged was lost entirely: the poll alone commits.
        do {
            var hold = SwitcherHold(holdFlags: opt, fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            var effects: [SwitcherHold.Effect] = []
            for _ in 0..<3 { effects.append(hold.modifiersChanged(opt, searching: false)) }
            effects.append(hold.modifiersChanged([], searching: false))
            check("lost flagsChanged: poll commits", effects == [.none, .none, .none, .commit])
        }
        // 1c. The key event's flags decide what to wait for, not a late keyboard read.
        do {
            let hold = SwitcherHold(holdFlags: [cmd, shift], fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            check("hold flags come from the key press, shift dropped", hold.holdFlags == cmd)
            let fallback = SwitcherHold(holdFlags: [], fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            check("empty press flags fall back to the trigger default", fallback.holdFlags == opt)
        }
        // 2. Hold: shown after the delay, release commits.
        do {
            var hold = SwitcherHold(holdFlags: opt, fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            check("held: hidden before the delay", !hold.shouldShow(now: 0.05)
                  && hold.modifiersChanged(opt, searching: false) == .none)
            check("held: shown at the delay", hold.shouldShow(now: delay))
            check("held: ⇧ added (reverse) keeps holding", hold.modifiersChanged([opt, shift], searching: false) == .none)
            check("held: release commits", hold.modifiersChanged([], searching: false) == .commit)
            check("released: no longer shows", !hold.shouldShow(now: 1))
        }
        // 2b. ⌃⌥ hold: letting go of either modifier commits.
        do {
            var hold = SwitcherHold(holdFlags: [.maskControl, opt], fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            check("two-modifier hold: partial release commits", hold.modifiersChanged(.maskControl, searching: false) == .commit)
        }
        // 2c. Searching: the release keeps the panel, Return commits later.
        do {
            var hold = SwitcherHold(holdFlags: opt, fallback: opt, modifiersDown: true, now: 0, showDelay: delay)
            check("search: release keeps the panel open", hold.modifiersChanged([], searching: true) == .keepOpen)
        }
        // 2d. Debug-opened session (no physical modifier) waits until it sees the modifier down.
        do {
            var hold = SwitcherHold(holdFlags: opt, fallback: opt, modifiersDown: false, now: 0, showDelay: delay)
            check("no modifier seen yet: no commit", hold.modifiersChanged([], searching: false) == .none)
            _ = hold.modifiersChanged(opt, searching: false)
            check("after seeing it down, release commits", hold.modifiersChanged([], searching: false) == .commit)
        }

        // 3. Keys: autorepeat, filtering, actions.
        func key(_ code: CGKeyCode, _ flags: CGEventFlags, hold: CGEventFlags = opt, _ chars: String = "",
                 repeat isRepeat: Bool = false, apps: Bool = false) -> SwitcherKeyCommand {
            SwitcherKeyCommand.classify(code: code, flags: flags, holdFlags: hold, characters: chars,
                                        isRepeat: isRepeat, appsSession: apps)
        }
        typealias K = SwitcherKeyCommand.Key
        check("autorepeat W ignored", key(K.w, [opt, cmd], "w", repeat: true) == .ignore)
        check("autorepeat letter not typed", key(0, opt, "a", repeat: true) == .ignore)
        check("autorepeat Q in ⌘Tab ignored", key(K.q, cmd, hold: cmd, "q", repeat: true, apps: true) == .ignore)
        check("autorepeat Return ignored", key(K.returnKey, opt, repeat: true) == .ignore)
        check("autorepeat Tab cycles", key(K.tab, opt, repeat: true) == .next(reverse: false))
        check("autorepeat ⇧Tab cycles back", key(K.tab, [opt, shift], repeat: true) == .next(reverse: true))
        check("autorepeat arrows move", key(K.right, opt, repeat: true) == .right)
        check("autorepeat Delete erases", key(K.delete, opt, repeat: true) == .deleteBackward)
        check("⌥Tab: bare W filters", key(K.w, opt, "w") == .filter("w"))
        check("⌥Tab: bare Q filters (\"quicktime\" never quits)", key(K.q, opt, "q") == .filter("q"))
        check("⌥Tab: ⌘W closes", key(K.w, [opt, cmd], "w") == .action(.close))
        check("⌥Tab: ⌘Q quits", key(K.q, [opt, cmd], "q") == .action(.quit))
        check("⌥Tab: ⌘M minimizes", key(K.m, [opt, cmd], "m") == .action(.minimize))
        check("⌥Tab: ⌘ + other letter does nothing", key(0, [opt, cmd], "a") == .ignore)
        check("⌘Tab: Q quits (native)", key(K.q, cmd, hold: cmd, "q", apps: true) == .action(.quit))
        check("⌘Tab: H hides (native)", key(K.h, cmd, hold: cmd, "h", apps: true) == .action(.hide))
        check("⌘Tab: W filters", key(K.w, cmd, hold: cmd, "w", apps: true) == .filter("w"))
        check("⌘Tab expanded: Q filters", key(K.q, cmd, hold: cmd, "q", apps: false) == .filter("q"))
        check("toggle session: letters filter", key(K.w, [], hold: [], "W") == .filter("w"))
        check("toggle session: ⌘W closes", key(K.w, cmd, hold: [], "w") == .action(.close))
        check("⌘↵ brings here", key(K.returnKey, [opt, cmd]) == .bringHere)
        check("⌘⌥↵ brings here in ⌘Tab", key(K.returnKey, [cmd, opt], hold: cmd) == .bringHere)
        check("↵ commits", key(K.returnKey, opt) == .commit)

        // 4. Selection over windowless apps (false = no windows).
        let apps = [true, false, true, false]   // current app first
        check("default: previous app with windows", SwitcherSelection.defaultIndex(selectable: apps, firstIsCurrent: true, reverse: false) == 2)
        check("default: windowless second app skipped", SwitcherSelection.defaultIndex(selectable: [true, false, false, true], firstIsCurrent: true, reverse: false) == 3)
        check("default: only the current app has windows → stays on it",
              SwitcherSelection.defaultIndex(selectable: [true, false, false], firstIsCurrent: true, reverse: false) == 0)
        check("default: current not first → first selectable",
              SwitcherSelection.defaultIndex(selectable: [false, true, true], firstIsCurrent: false, reverse: false) == 1)
        check("default reverse: last selectable", SwitcherSelection.defaultIndex(selectable: apps, firstIsCurrent: true, reverse: true) == 2)
        check("default: single window", SwitcherSelection.defaultIndex(selectable: [true], firstIsCurrent: true, reverse: false) == 0)
        check("default: empty list", SwitcherSelection.defaultIndex(selectable: [], firstIsCurrent: false, reverse: false) == nil)
        check("Tab skips windowless", SwitcherSelection.step(from: 0, delta: 1, selectable: apps) == 2)
        check("Tab wraps past windowless", SwitcherSelection.step(from: 2, delta: 1, selectable: apps) == 0)
        check("⇧Tab skips windowless", SwitcherSelection.step(from: 0, delta: -1, selectable: apps) == 2)
        check("all windowless: Tab never traps or moves", SwitcherSelection.step(from: 1, delta: 1, selectable: [false, false]) == 1)
        check("End: last selectable", SwitcherSelection.edge(last: true, selectable: apps) == 2)
        check("Home: first selectable", SwitcherSelection.edge(last: false, selectable: [false, true]) == 1)
        check("vanished selection → next selectable", SwitcherSelection.replacement(near: 1, selectable: apps) == 2)
        check("vanished at the end → previous selectable", SwitcherSelection.replacement(near: 3, selectable: apps) == 2)

        // 5. Hover gate.
        do {
            var gate = SwitcherHoverGate(origin: CGPoint(x: 100, y: 100), shownAt: 0)
            check("hover: resting pointer ignored", !gate.accepts(CGPoint(x: 103, y: 102), now: 0.5))
            check("hover: early move ignored", !gate.accepts(CGPoint(x: 140, y: 100), now: 0.05))
            check("hover: real move accepted", gate.accepts(CGPoint(x: 140, y: 100), now: 0.2))
            check("hover: stays armed", gate.accepts(CGPoint(x: 100, y: 100), now: 0.3))
        }

        for (name, condition) in extra { check(name, condition) }

        let failed = lines.filter { $0.hasPrefix("FAIL") }
        let header = failed.isEmpty ? "switcher selftest: \(lines.count) checks passed"
                                    : "switcher selftest: \(failed.count) of \(lines.count) checks FAILED"
        return (([header] + failed).joined(separator: "\n"), failed.isEmpty)
    }
}
