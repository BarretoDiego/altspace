import Foundation
import Carbon.HIToolbox
import AppKit

/// Global shortcuts that need no Accessibility permission: Carbon hot keys.
/// Every combination the system does not own (⌃⌥1, ⌃⌥⇧2, ⌃⌥F, …) belongs here.
/// Only system-owned combos (⌥Tab, ⌃Space) have to go through the event tap.
final class CarbonHotKeys {
    struct Binding {
        let keyCode: UInt32
        let carbonModifiers: UInt32
        let action: () -> Void
    }

    static let shared = CarbonHotKeys()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false
    private(set) var registered = 0

    private init() {}

    static let control = UInt32(controlKey)
    static let option = UInt32(optionKey)
    static let shift = UInt32(shiftKey)

    /// Registers every binding; returns how many the system accepted.
    @discardableResult
    func install(_ bindings: [Binding]) -> Int {
        uninstall()
        installHandlerIfNeeded()
        var count = 0
        for binding in bindings {
            let id = nextID
            nextID += 1
            var ref: EventHotKeyRef?
            var hotKeyID = EventHotKeyID(signature: OSType(0x414C5453), id: id) // 'ALTS'
            let status = RegisterEventHotKey(binding.keyCode, binding.carbonModifiers,
                                             hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                handlers[id] = binding.action
                count += 1
                HotkeyLog.write("registered key=\(binding.keyCode) mods=\(binding.carbonModifiers) id=\(id)")
            } else {
                NSLog("AltSpace: could not register hot key %u (status %d)", binding.keyCode, status)
                _ = hotKeyID
            }
        }
        registered = count
        return count
    }

    func uninstall() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        handlers.removeAll()
        registered = 0
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            CarbonHotKeys.shared.fire(hotKeyID.id)
            return noErr
        }, 1, &eventType, nil, nil)
    }

    fileprivate func fire(_ id: UInt32) {
        guard let action = handlers[id] else { return }
        HotkeyLog.write("carbon fire id=\(id)")
        DispatchQueue.main.async(execute: action)
    }
}
