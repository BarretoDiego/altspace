// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics
import ApplicationServices

/// The thread every AltSpace event tap runs on. A tap on the main run loop makes the whole
/// system's keyboard and mouse wait whenever the main thread is busy (an AX call into a hung app,
/// a capture, a SwiftUI layout pass). Here the callbacks only decide pass/swallow from small,
/// lock-protected state and hop to main for the actual work.
final class EventTapThread: Thread {
    static let shared: EventTapThread = {
        let thread = EventTapThread()
        thread.name = "app.altspace.event-taps"
        thread.qualityOfService = .userInteractive
        thread.start()
        thread.ready.wait()
        return thread
    }()

    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        // A run loop with no source returns at once; the port keeps it alive forever.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        ready.signal()
        while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
    }

    /// Thread-safe: CFRunLoopAddSource may be called from any thread.
    func add(_ source: CFRunLoopSource) {
        guard let runLoop else { return }
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopWakeUp(runLoop)
    }
}

/// Global shortcuts through a session event tap, the way AltTab and Spacepal do it:
/// it can claim combinations the system already uses (⌥Tab, ⌘Tab) and swallow them.
///
/// Threading: the tap runs on `EventTapThread`. Bindings and the two hooks are read there under
/// `lock`; actions and `onFlagsChanged` run on the main thread.
final class HotKeys {
    struct Binding {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let id: String
        /// Only the hold-to-cycle gestures want the system's key repeat; everything else must
        /// act once per press, or a held mouse button toggles the panel dozens of times.
        var allowsRepeat: Bool = false
        /// Runs on main with the modifiers of the key press that fired it, so a hold gesture
        /// knows which modifiers to wait for even if they are already up when main gets to it.
        let action: (CGEventFlags) -> Void
    }

    static let shared = HotKeys()

    private let lock = NSLock()
    private var bindings: [Binding] = []
    private var flagsHook: ((CGEventFlags) -> Void)?
    private var bypassHook: ((CGEvent) -> Bool)?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    /// Keys whose keyDown we swallowed, so their keyUp is swallowed too and nothing leaks.
    /// Under `lock`: `stop()` clears it from main.
    private var swallowed: Set<CGKeyCode> = []
    /// Binding id → uptime of the last press the tap took for it (see `firedRecently`).
    private var lastFired: [String: TimeInterval] = [:]

    private init() {}

    /// Called on the main thread for every modifier change while the tap is installed, so a panel
    /// opened by a held shortcut can commit when the modifier comes up.
    var onFlagsChanged: ((CGEventFlags) -> Void)? {
        get { lock.withLock { flagsHook } }
        set { lock.withLock { flagsHook = newValue } }
    }

    /// Events this returns true for pass through untouched (another session owns the keys).
    /// Called on the tap thread: it must only read thread-safe state.
    var shouldBypass: ((CGEvent) -> Bool)? {
        get { lock.withLock { bypassHook } }
        set { lock.withLock { bypassHook = newValue } }
    }

    var isTrusted: Bool { AXIsProcessTrusted() }
    var isInstalled: Bool { lock.withLock { tap != nil } }

    /// While true every key passes through untouched (the Shortcuts recorder needs them). Unlike
    /// `shouldBypass`, a re-registration during recording does not undo it.
    private var suspended = false
    var isSuspended: Bool {
        get { lock.withLock { suspended } }
        set { lock.withLock { suspended = newValue } }
    }

    @discardableResult
    func requestAccess() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start(_ bindings: [Binding]) {
        lock.withLock { self.bindings = bindings }
        guard !isInstalled else { return }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            return hotKeys.handle(type: type, event: event)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                              callback: callback, userInfo: userInfo),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        else { return }
        lock.withLock {
            tap = created
            tapSource = source
            swallowed.removeAll()
        }
        EventTapThread.shared.add(source)
        CGEvent.tapEnable(tap: created, enable: true)
    }

    /// Takes the tap down for good (Accessibility revoked: a tap of an untrusted process is dead
    /// weight at best). `start` installs a fresh one. Main thread; idempotent.
    func stop() {
        let (old, source) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            defer {
                tap = nil
                tapSource = nil
                swallowed.removeAll()
            }
            return (tap, tapSource)
        }
        if let old {
            CGEvent.tapEnable(tap: old, enable: false)
            CFMachPortInvalidate(old)
        }
        if let source { CFRunLoopSourceInvalidate(source) }
    }

    /// True when the tap took a press for `id` within `window` seconds. The Carbon twin of a tap
    /// binding (Secure Input fallback, see `registerHotKeys`) asks this so one press never fires
    /// twice, whichever path the system delivers it on. Any thread.
    func firedRecently(_ id: String, within window: TimeInterval = 0.3) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock { lastFired[id].map { now - $0 < window } ?? false }
    }

    /// Tap thread. Decides synchronously and never blocks: no logging, no AppKit, no main sync.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables a tap that takes too long; put it back.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let now = ProcessInfo.processInfo.systemUptime
        MainHeartbeat.shared.ping(now: now)
        let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
        if type == .flagsChanged {
            if let hook = onFlagsChanged { DispatchQueue.main.async { hook(flags) } }
            return Unmanaged.passUnretained(event)
        }

        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp {
            // Swallow the release only for keys we actually took, so Tab/Space/digits
            // keep working normally everywhere else.
            return lock.withLock { swallowed.remove(code) != nil } ? nil : Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        if isSuspended { return Unmanaged.passUnretained(event) }
        if let bypass = shouldBypass, bypass(event) { return Unmanaged.passUnretained(event) }

        let binding = lock.withLock { bindings.first { $0.keyCode == code && $0.flags == flags } }
        guard let binding else { return Unmanaged.passUnretained(event) }
        // Main is hung: whatever we queue would open nothing until it comes back, so ⌘Tab /
        // ⌥Tab / ⌃↑ go to the system instead of into a dead end.
        let stalled = MainHeartbeat.shared.stall(now: now)
        if stalled > MainHeartbeat.openStall {
            let ms = Int(stalled * 1000)
            DispatchQueue.main.async { HotkeyLog.write("tap: main thread stalled \(ms)ms, \(binding.id) left to the system") }
            return Unmanaged.passUnretained(event)
        }
        lock.withLock {
            swallowed.insert(code)
            lastFired[binding.id] = now
        }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if isRepeat && !binding.allowsRepeat {
            // Swallow the repeat so the system never sees half a gesture, but do not re-run.
            return nil
        }
        DispatchQueue.main.async {
            if !isRepeat { HotkeyLog.write("tap fire id=\(binding.id)") }
            binding.action(flags)
        }
        return nil
    }
}

/// Whether the main thread is alive, as the event-tap threads see it, without ever blocking on it.
///
/// Ping/pong rather than a main-thread timer: a timer is coalesced by App Nap (a menu-bar app
/// naps), and a late tick would read as a hang and hand ⌘Tab to the system while AltSpace is fine.
/// Here only an unanswered request counts: every event a tap sees sends one hop to main (when
/// none is pending), and main answers it the moment it runs. A request still pending after the
/// threshold means main has not run for that long. False positives need main to really be busy.
final class MainHeartbeat {
    static let shared = MainHeartbeat()

    /// A press that would *open* something passes to the system beyond this (NAT-11).
    static let openStall: TimeInterval = 0.3
    /// Keys typed inside an open switcher pass beyond this: brief stalls (thumbnails landing)
    /// must not leak Tab to the native ⌘Tab, a frozen one must not eat the keyboard.
    static let sessionStall: TimeInterval = 1.0

    private let lock = NSLock()
    private var pendingSince: TimeInterval?

    private init() {}

    /// Any thread. Cheap: at most one hop to main in flight.
    func ping(now: TimeInterval) {
        let send = lock.withLock { () -> Bool in
            guard pendingSince == nil else { return false }
            pendingSince = now
            return true
        }
        guard send else { return }
        DispatchQueue.main.async { [self] in lock.withLock { pendingSince = nil } }
    }

    /// How long main has left the oldest request unanswered (0 when it is keeping up). Any thread.
    func stall(now: TimeInterval) -> TimeInterval {
        Self.stall(pendingSince: lock.withLock { pendingSince }, now: now)
    }

    /// Pure: the decision the taps make, for the self-test.
    static func stall(pendingSince: TimeInterval?, now: TimeInterval) -> TimeInterval {
        pendingSince.map { max(0, now - $0) } ?? 0
    }
}

/// Hold gestures outside the window switcher (the Spaces overview held open by ⌃⌥Tab): commits
/// when the modifiers that opened it come up. Fed by flagsChanged and by a 40 ms poll, so a fast
/// tap whose release landed before the panel opened still commits instead of leaving it stuck.
/// Main thread only.
final class HoldWatch {
    static let shared = HoldWatch()
    private var holdFlags: CGEventFlags = []
    private var isHolding: () -> Bool = { false }
    private var onRelease: () -> Void = {}
    private var timer: Timer?

    private init() {}

    func watch(_ flags: CGEventFlags, isHolding: @escaping () -> Bool, onRelease: @escaping () -> Void) {
        holdFlags = flags.subtracting(.maskShift)
        self.isHolding = isHolding
        self.onRelease = onRelease
        guard !holdFlags.isEmpty else { stop(); return }
        if timer == nil {
            let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
                self?.check(SwitcherHold.currentModifiers())
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        check(SwitcherHold.currentModifiers())
    }

    /// Modifier change from the event tap (main thread).
    func flagsChanged(_ flags: CGEventFlags) {
        guard timer != nil else { return }
        check(flags)
    }

    private func check(_ flags: CGEventFlags) {
        guard isHolding() else { stop(); return }
        guard !flags.isSuperset(of: holdFlags) else { return }
        stop()
        onRelease()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        holdFlags = []
    }
}

enum Keys {
    // ANSI key codes for the number row, 1 through 0.
    static let digits: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    static let tab: CGKeyCode = 48
    static let space: CGKeyCode = 49
    static let o: CGKeyCode = 31
    static let f: CGKeyCode = 3
    static let j: CGKeyCode = 38
}
