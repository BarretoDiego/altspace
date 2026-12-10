import Foundation
import CoreGraphics
import ApplicationServices

/// Global shortcuts through a session event tap, the way AltTab and Spacepal do it:
/// it can claim combinations the system already uses (⌥Tab, ⌃Space) and swallow them.
final class HotKeys {
    struct Binding {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let id: String
        /// Only the hold-to-cycle gestures want the system's key repeat; everything else must
        /// act once per press, or a held mouse button toggles the panel dozens of times.
        var allowsRepeat: Bool = false
        let action: () -> Void
    }

    static let shared = HotKeys()
    private var bindings: [Binding] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Keys whose keyDown we swallowed, so their keyUp is swallowed too and nothing leaks.
    private var swallowed: Set<CGKeyCode> = []

    private init() {}

    /// Called for every modifier change while the tap is installed, so a panel opened by a
    /// held shortcut can commit when the modifier comes up.
    var onFlagsChanged: ((CGEventFlags) -> Void)?

    /// Events this returns true for pass through untouched (another session owns the keys).
    var shouldBypass: ((CGEvent) -> Bool)?

    var isTrusted: Bool { AXIsProcessTrusted() }
    var isInstalled: Bool { tap != nil }

    @discardableResult
    func requestAccess() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start(_ bindings: [Binding]) {
        self.bindings = bindings
        guard tap == nil else { return }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            return hotKeys.handle(type: type, event: event)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                callback: callback, userInfo: userInfo)
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables a tap that takes too long; put it back.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged {
            let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
            HotkeyLog.write("flags \(flags.rawValue)")
            onFlagsChanged?(flags)
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, shouldBypass?(event) == true { return Unmanaged.passUnretained(event) }

        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])

        if type == .keyUp {
            // Swallow the release only for keys we actually took, so Tab/Space/digits
            // keep working normally everywhere else.
            return swallowed.remove(code) != nil ? nil : Unmanaged.passUnretained(event)
        }

        let binding = bindings.first { $0.keyCode == code && $0.flags == flags }
        guard let binding else { return Unmanaged.passUnretained(event) }
        swallowed.insert(code)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if isRepeat && !binding.allowsRepeat {
            // Swallow the repeat so the system never sees half a gesture, but do not re-run.
            return nil
        }
        HotkeyLog.write("tap fire id=\(binding.id)")
        DispatchQueue.main.async { binding.action() }
        return nil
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
