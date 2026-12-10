// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Carbon.HIToolbox
import AppKit

/// Global shortcuts that need no Accessibility permission: Carbon hot keys.
/// Every combination the system does not own (⌃⌥1, ⌃⌥⇧2, ⌃⌥F, …) belongs here.
/// Only system-owned combos (⌥Tab, ⌘Tab) have to go through the event tap.
///
/// Fires once per physical press: Carbon repeats `kEventHotKeyPressed` while a key is held, so
/// presses arriving while the same hot key is still down (no `kEventHotKeyReleased` yet) are
/// autorepeat and ignored — holding ⌃⌥↓ must not toggle Exposé open/closed/open.
///
/// A combination another app (or macOS) already registered is refused by the system; those are
/// recorded in `failures` / `failedIDs` so Settings and the menu can say which shortcut is dead.
final class CarbonHotKeys {
    struct Binding {
        let keyCode: UInt32
        let carbonModifiers: UInt32
        /// `ShortcutStore` id (or any stable name), used to report a refused registration.
        /// When nil it is looked up in `ShortcutStore` by key and modifiers.
        let id: String?
        let action: () -> Void

        init(keyCode: UInt32, carbonModifiers: UInt32, id: String? = nil, action: @escaping () -> Void) {
            self.keyCode = keyCode
            self.carbonModifiers = carbonModifiers
            self.id = id
            self.action = action
        }
    }

    /// A binding the system refused (`RegisterEventHotKey` != noErr), usually because another
    /// app owns the combination.
    struct Failure: Equatable {
        let id: String?
        let keyCode: UInt32
        let carbonModifiers: UInt32
        let status: OSStatus
    }

    /// Posted on the main thread after every `install`, so Settings / the status menu can
    /// re-read `failures`.
    static let didChangeNotification = Notification.Name("AltSpaceCarbonHotKeysDidChange")

    static let shared = CarbonHotKeys()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false
    private(set) var registered = 0
    private(set) var failures: [Failure] = []

    /// Ids of the shortcuts the system refused in the last `install`.
    var failedIDs: Set<String> { Set(failures.compactMap(\.id)) }

    /// Hot keys currently held, with the time of their last press/repeat event.
    private var down: [UInt32: TimeInterval] = [:]

    private init() {}

    static let control = UInt32(controlKey)
    static let option = UInt32(optionKey)
    static let shift = UInt32(shiftKey)

    /// Registers every binding; returns how many the system accepted.
    @discardableResult
    func install(_ bindings: [Binding]) -> Int {
        lastBindings = bindings
        uninstall()
        // Recording a shortcut: keep the table for `suspend(false)`, register nothing now.
        if isSuspended { return 0 }
        installHandlerIfNeeded()
        var count = 0
        var refused: [Failure] = []
        for binding in bindings {
            let id = nextID
            nextID += 1
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: OSType(0x414C5453), id: id) // 'ALTS'
            let status = RegisterEventHotKey(binding.keyCode, binding.carbonModifiers,
                                             hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                handlers[id] = binding.action
                count += 1
            } else {
                let name = binding.id ?? Self.shortcutID(keyCode: binding.keyCode, modifiers: binding.carbonModifiers)
                refused.append(Failure(id: name, keyCode: binding.keyCode,
                                       carbonModifiers: binding.carbonModifiers, status: status))
                HotkeyLog.write("hot key refused: \(name ?? "?") key=\(binding.keyCode) mods=\(binding.carbonModifiers) status=\(status)")
            }
        }
        registered = count
        failures = refused
        HotkeyLog.write("carbon hot keys: \(count) registered, \(refused.count) refused")
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        return count
    }

    private var lastBindings: [Binding] = []
    private(set) var isSuspended = false

    /// Stands every hot key down (and back up) without losing the table: re-registrations that
    /// happen meanwhile (a module or display change) only update what comes back.
    func suspend(_ on: Bool) {
        guard on != isSuspended else { return }
        isSuspended = on
        if on { uninstall() } else { install(lastBindings) }
    }

    func uninstall() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        handlers.removeAll()
        down.removeAll()
        registered = 0
    }

    private static func shortcutID(keyCode: UInt32, modifiers: UInt32) -> String? {
        ShortcutStore.shared.items.first { $0.keyCode == keyCode && $0.carbonFlags == modifiers }?.id
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                CarbonHotKeys.shared.released(hotKeyID.id)
            } else {
                CarbonHotKeys.shared.pressed(hotKeyID.id)
            }
            return noErr
        }, eventTypes.count, &eventTypes, nil, nil)
    }

    /// Carbon delivers on the main thread (application event target).
    fileprivate func pressed(_ id: UInt32) {
        guard let action = handlers[id] else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = down[id], now - last < Self.repeatWindow {
            down[id] = now          // autorepeat: keep the key "down", do not fire again
            return
        }
        // Either a fresh press or a "down" whose release was lost (the gap is longer than any
        // autorepeat can produce): fire.
        down[id] = now
        HotkeyLog.write("carbon fire id=\(id)")
        DispatchQueue.main.async(execute: action)
    }

    fileprivate func released(_ id: UInt32) {
        down[id] = nil
    }

    /// Longest gap autorepeat can leave between two press events: the initial delay before the
    /// first repeat (System Settings › Keyboard, up to ~2 s) plus a margin.
    private static var repeatWindow: TimeInterval {
        max(NSEvent.keyRepeatDelay, NSEvent.keyRepeatInterval) + 0.25
    }
}
