// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics
import Carbon.HIToolbox

/// One assignable global shortcut. Stored with Carbon modifiers because that is what the
/// non-privileged registration path takes; converted to CGEventFlags for the event tap.
struct Shortcut: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var group: String
    var keyCode: UInt32
    var carbonFlags: UInt32
    /// System-owned combinations (⌥Tab, ⌃Space, F3) can only be claimed with an event tap.
    var requiresTap: Bool
    var enabled: Bool
    /// The person recorded this combination (nil: still the shipped default). Defaults that would
    /// cost them something — ⌥` where it types an accent — step aside; a combination they chose
    /// is theirs. Optional so files written before it decode.
    var userSet: Bool? = nil

    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if carbonFlags & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if carbonFlags & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if carbonFlags & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if carbonFlags & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    /// "⌃⌥1" — always in the same order, so the list reads as a column.
    var display: String {
        var text = ""
        if carbonFlags & UInt32(controlKey) != 0 { text += "⌃" }
        if carbonFlags & UInt32(optionKey) != 0 { text += "⌥" }
        if carbonFlags & UInt32(shiftKey) != 0 { text += "⇧" }
        if carbonFlags & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    /// What the Mission Control key (F3 on Apple keyboards, fn+F3 with "Use F1, F2… as standard
    /// function keys") sends. Plain F3 is 99, a function key apps use (Find Next, Step Over):
    /// macOS itself never opens Mission Control from it, so AltSpace must not either.
    static let missionControlKey: UInt32 = 160
    /// The pre-2026-12 default of `missionControlF3`: plain F3, swallowed in every app (NAT-04).
    static let legacyF3: UInt32 = 99
    /// The dedicated Launchpad key (F4 on keyboards that print the grid icon on it).
    static let launchpadKey: UInt32 = 131

    static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
            26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
            34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
            43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: String(localized: "Space"),
            50: "`", 53: "esc", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 120: "F2", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑", missionControlKey: String(localized: "Mission Control key"),
        ]
        return names[code] ?? "key\(code)"
    }
}

/// The shortcut table: defaults, persistence, and a change notification so the app can
/// re-register everything the moment the person edits one.
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    @Published private(set) var items: [Shortcut] = []

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AltSpace", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("shortcuts.json")
    }()

    /// Called after any change; the app re-registers the whole table.
    var onChange: (() -> Void)?

    private init() {
        items = Self.defaults
        load()
        // The shortcut table is what the app promises about keys, so it is also where the two
        // app-level commands are installed. Idempotent; the lead may call `install()` too.
        AppCommands.shared.install()
    }

    // MARK: - Defaults

    /// Titles and groups are shown as they are (Settings › Shortcuts, the menu), so they are
    /// localized here; `merge` always takes them from the code, never from the saved file, and
    /// nothing matches on them (ids do that).
    static var defaults: [Shortcut] {
        let ctrlOpt = UInt32(controlKey) | UInt32(optionKey)
        let ctrlOptShift = ctrlOpt | UInt32(shiftKey)
        var list: [Shortcut] = [
            .init(id: "switcher", title: String(localized: "Window switcher"), group: String(localized: "Windows"),
                  keyCode: 48, carbonFlags: UInt32(optionKey), requiresTap: true, enabled: true),
            // ⌥⇧Tab is the conventional reverse of ⌥Tab (AltTab, Windows); it opens on the last window.
            .init(id: "switcherReverse", title: String(localized: "Window switcher, backwards (⌥⇧Tab)"), group: String(localized: "Windows"),
                  keyCode: 48, carbonFlags: UInt32(optionKey) | UInt32(shiftKey), requiresTap: true, enabled: true),
            // ⌘Tab replaces the system app switcher with ours (AltTab's whole point).
            .init(id: "switcherCommand", title: String(localized: "App switcher (replaces ⌘Tab)"), group: String(localized: "Windows"),
                  keyCode: 48, carbonFlags: UInt32(cmdKey), requiresTap: true, enabled: true),
            .init(id: "switcherCommandReverse", title: String(localized: "App switcher, backwards (⌘⇧Tab)"), group: String(localized: "Windows"),
                  keyCode: 48, carbonFlags: UInt32(cmdKey) | UInt32(shiftKey), requiresTap: true, enabled: true),
            .init(id: "switcherSameApp", title: String(localized: "Windows of the front app (⌥`)"), group: String(localized: "Windows"),
                  keyCode: 50, carbonFlags: UInt32(optionKey), requiresTap: true, enabled: true),
            // ⌃Tab is "next tab" in every browser and IDE; off by default (⌃↑ and ⌃⌥Tab cover it).
            .init(id: "overviewControl", title: String(localized: "Spaces overview (⌃Tab)"), group: String(localized: "Spaces"),
                  keyCode: 48, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: false),
            .init(id: "overview", title: String(localized: "Spaces overview"), group: String(localized: "Spaces"),
                  keyCode: 48, carbonFlags: ctrlOpt, requiresTap: true, enabled: true),
            // ⌃Space: claimed only while macOS's own ⌃Space (previous input source, slot 60) is
            // off, as on a Mac with one keyboard layout; with it on, ⌃Space stays the system's.
            .init(id: "quickSwitch", title: String(localized: "Quick switch by name"), group: String(localized: "Spaces"),
                  keyCode: 49, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
            .init(id: "launchpad", title: "Launchpad", group: String(localized: "Apps"), // l10n-ignore (product name)
                  keyCode: 37, carbonFlags: UInt32(controlKey) | UInt32(optionKey),
                  requiresTap: false, enabled: true),
            // The keyboard's Launchpad key: macOS 27 opens its Apps panel from it; ours instead.
            .init(id: "launchpadKey", title: String(localized: "Take over the Launchpad key (F4)"), group: String(localized: "Apps"),
                  keyCode: Shortcut.launchpadKey, carbonFlags: 0, requiresTap: true, enabled: true),
            .init(id: "missionControlSurface", title: String(localized: "Spaces and windows (Mission Control)"), group: "Mission Control",
                  keyCode: 46, carbonFlags: UInt32(controlKey) | UInt32(optionKey),
                  requiresTap: false, enabled: true),
            .init(id: "overviewO", title: String(localized: "Spaces overview (no tap)"), group: String(localized: "Spaces"),
                  keyCode: 31, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "findWindow", title: String(localized: "Find any window"), group: String(localized: "Windows"),
                  keyCode: 13, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "appExpose", title: String(localized: "App Exposé (this app's windows)"), group: "Mission Control",
                  keyCode: 125, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
            .init(id: "exposeSpace", title: String(localized: "Exposé: windows of this Space"), group: "Mission Control",
                  keyCode: 125, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "exposeAll", title: String(localized: "Exposé: every window"), group: "Mission Control",
                  keyCode: 126, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spaceNext", title: String(localized: "Next Space"), group: String(localized: "Jump"),
                  keyCode: 124, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spacePrevious", title: String(localized: "Previous Space"), group: String(localized: "Jump"),
                  keyCode: 123, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spaceBack", title: String(localized: "Back to the last Space"), group: String(localized: "Jump"),
                  keyCode: 50, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            // The dedicated Mission Control key, not plain F3 (99): that one belongs to the apps.
            .init(id: "missionControlF3", title: String(localized: "Take over the Mission Control key (F3)"), group: "Mission Control",
                  keyCode: Shortcut.missionControlKey, carbonFlags: 0, requiresTap: true, enabled: true),
            .init(id: "missionControlUp", title: String(localized: "Take over Mission Control (⌃↑)"), group: "Mission Control",
                  keyCode: 126, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
        ]
        let digits: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        for (offset, code) in digits.enumerated() {
            let number = (offset + 1) % 10
            list.append(.init(id: "jump\(number)", title: String(localized: "Go to Space \(number)"), group: String(localized: "Jump"),
                              keyCode: code, carbonFlags: ctrlOpt, requiresTap: false, enabled: true))
            list.append(.init(id: "send\(number)", title: String(localized: "Send window to Space \(number)"), group: String(localized: "Windows"),
                              keyCode: code, carbonFlags: ctrlOptShift, requiresTap: false, enabled: true))
        }
        return list
    }

    // MARK: - Read / write

    func item(_ id: String) -> Shortcut? { items.first { $0.id == id } }

    var groups: [String] {
        var seen: [String] = []
        for item in items where !seen.contains(item.group) { seen.append(item.group) }
        return seen
    }

    func set(_ id: String, keyCode: UInt32, carbonFlags: UInt32) {
        set(id, keyCode: keyCode, carbonFlags: carbonFlags, origin: "editor")
    }

    /// Returns false when the combination cannot be a global shortcut (nothing, or ⇧ alone) — the
    /// editor shows that reason before calling. `origin` only labels the log line.
    @discardableResult
    func set(_ id: String, keyCode: UInt32, carbonFlags: UInt32, origin: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        guard Self.isUsableGlobal(keyCode: keyCode, carbonFlags: carbonFlags) else {
            HotkeyLog.write("shortcut \(id) refused from \(origin): ⇧ alone / no ⌃⌥⌘ would fire while typing")
            return false
        }
        items[index].keyCode = keyCode
        items[index].carbonFlags = carbonFlags
        items[index].userSet = true
        persist()
        onChange?()
        return true
    }

    /// A combination that is safe to claim system-wide. Nothing fires on every key press;
    /// ⇧ alone fires on every capital letter. At least one of ⌃ ⌥ ⌘ is required.
    /// The Mission Control key types nothing, so it needs no modifier.
    static func isUsableGlobal(keyCode: UInt32, carbonFlags: UInt32) -> Bool {
        keyCode == Shortcut.missionControlKey || keyCode == Shortcut.launchpadKey
            || carbonFlags & (UInt32(controlKey) | UInt32(optionKey) | UInt32(cmdKey)) != 0
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].enabled = enabled
        persist()
        onChange?()
    }

    func reset(_ id: String) {
        guard let original = Self.defaults.first(where: { $0.id == id }),
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index] = original
        persist()
        onChange?()
    }

    func resetAll() {
        items = Self.defaults
        persist()
        onChange?()
    }

    /// Two shortcuts with the same combination would fight; the editor asks this first.
    func conflict(for id: String, keyCode: UInt32, carbonFlags: UInt32) -> Shortcut? {
        items.first { $0.id != id && $0.enabled && $0.keyCode == keyCode && $0.carbonFlags == carbonFlags }
    }

    // MARK: - Conflicts across tables (Snap)

    /// Who would own a combination right now. `ShortcutStore` alone used to be the whole answer,
    /// which hid the fact that a Snap (Rectangle) binding takes the key while Snap is on — ⌃⌥F
    /// already collides on the defaults.
    enum Owner: Equatable {
        case altSpace(Shortcut)
        case snap(SnapAction)

        var message: String {
            switch self {
            case .altSpace(let shortcut):
                return String(localized: "That combination already belongs to “\(shortcut.title)”.")
            case .snap(let action):
                return String(localized: "Snap’s “\(action.title)” takes that combination while Snap is on.")
            }
        }
    }

    /// The Snap action that owns this exact combination today (nil when Snap is off).
    func snapOwner(keyCode: UInt32, carbonFlags: UInt32) -> SnapAction? {
        guard SnapModule.isSwitchedOn else { return nil }
        return SnapShortcutStore.shared.owner(keyCode: keyCode, carbonFlags: carbonFlags)
    }

    /// The Snap action that has replaced this row, so Ajustes › Atalhos can mark it instead of
    /// showing a combination that will not fire. Empty when Snap is off or nothing collides.
    func snapOverride(for id: String) -> SnapAction? {
        guard let item = item(id) else { return nil }
        return snapOwner(keyCode: item.keyCode, carbonFlags: item.carbonFlags)
    }

    /// The full answer for the recorder: AltSpace's table first, then Snap's (Snap wins at
    /// registration, see `SnapModule.overriddenAltSpaceShortcutIDs()`).
    func conflictBy(_ id: String, keyCode: UInt32, carbonFlags: UInt32) -> Owner? {
        if let shortcut = conflict(for: id, keyCode: keyCode, carbonFlags: carbonFlags) {
            return .altSpace(shortcut)
        }
        if let action = snapOwner(keyCode: keyCode, carbonFlags: carbonFlags) {
            return .snap(action)
        }
        return nil
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Shortcut].self, from: data),
              !saved.isEmpty else { return }
        items = Self.merge(saved: saved)
    }

    /// Titles/groups from the code, assignments from the file. Pure, for the self-test.
    static func merge(saved: [Shortcut]) -> [Shortcut] {
        var merged = Self.defaults
        for item in saved {
            if let index = merged.firstIndex(where: { $0.id == item.id }) {
                // Plain F3 was the shipped default and the editor never accepts an unmodified key,
                // so a stored 99/none is that default, untouched: it follows the new one.
                let legacyF3 = item.id == "missionControlF3" && item.keyCode == Shortcut.legacyF3 && item.carbonFlags == 0
                // ⌃⌥Space was the quick switch default for one build; untouched, it follows ⌃Space.
                let ctrlOptSpace = UInt32(controlKey) | UInt32(optionKey)
                let legacyQuick = item.id == "quickSwitch" && item.keyCode == 49 && item.carbonFlags == ctrlOptSpace
                    && item.userSet != true
                if !legacyF3, !legacyQuick {
                    merged[index].keyCode = item.keyCode
                    merged[index].carbonFlags = item.carbonFlags
                    merged[index].userSet = item.userSet
                }
                merged[index].enabled = item.enabled
            }
        }
        // A shortcut added after the file was written (⌥⇧Tab reverse) must not take a combination
        // the person's saved table still gives to something else: theirs wins, ours starts off.
        let savedIDs = Set(saved.map(\.id))
        for index in merged.indices where !savedIDs.contains(merged[index].id) && merged[index].enabled {
            let item = merged[index]
            if merged.contains(where: { savedIDs.contains($0.id) && $0.enabled
                                        && $0.keyCode == item.keyCode && $0.carbonFlags == item.carbonFlags }) {
                merged[index].enabled = false
            }
        }
        return merged
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Coexisting with the system's own keys

/// The four macOS symbolic hot keys the takeover can turn off, matched by combination.
/// A binding on one of them is only claimed while the system's own is off: otherwise the press
/// belongs to macOS (the takeover area is off, the person turned it back on, the module is off).
enum NativeKeys {
    private static let control = UInt32(controlKey), shift = UInt32(shiftKey)

    /// "32" ⌃↑ Mission Control, "33" ⌃↓ App windows, "34"/"35" their ⇧ (slow) variants.
    static func symbolicSlot(keyCode: UInt32, carbonFlags: UInt32) -> String? {
        switch (keyCode, carbonFlags) {
        case (126, control): return "32"
        case (125, control): return "33"
        case (126, control | shift): return "34"
        case (125, control | shift): return "35"
        // Input sources: ⌃Space previous, ⌃⌥Space next.
        case (49, control): return "60"
        case (49, control | UInt32(optionKey)): return "61"
        default: return nil
        }
    }

    /// Pure: may AltSpace take this combination? `systemEnabled` reads a slot's live state.
    static func mayClaim(keyCode: UInt32, carbonFlags: UInt32, systemEnabled: (String) -> Bool) -> Bool {
        guard let slot = symbolicSlot(keyCode: keyCode, carbonFlags: carbonFlags) else { return true }
        return !systemEnabled(slot)
    }

    /// Read-only: whether macOS answers this symbolic hot key now. A missing entry is the factory
    /// state, which is on.
    static func systemEnabled(_ slot: String) -> Bool {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? NSDictionary
        guard let entry = all?[slot] as? NSDictionary else { return true }
        return (entry["enabled"] as? NSNumber)?.boolValue ?? true
    }
}

/// ⌥ + a key that starts an accent (⌥` on US/ABC, ` itself on Brazilian Pro) is how people type
/// à, è, ù. A default that swallows it breaks typing, so it steps aside on such layouts until the
/// person records it themselves. Re-evaluated when the input source changes (main.swift).
enum DeadKeys {
    /// Pure policy: a still-default, typing-modifier (⌥, ⌥⇧) shortcut whose key is a dead key.
    static func skipsByDefault(_ shortcut: Shortcut, isDeadKey: (UInt32, UInt32) -> Bool) -> Bool {
        guard shortcut.userSet != true else { return false }
        let flags = shortcut.carbonFlags
        guard flags & UInt32(optionKey) != 0, flags & (UInt32(controlKey) | UInt32(cmdKey)) == 0 else { return false }
        return isDeadKey(shortcut.keyCode, flags)
    }

    /// The current keyboard layout (main thread: TIS).
    static func isDeadKey(keyCode: UInt32, carbonFlags: UInt32) -> Bool {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layout = layoutData(source) else { return false }
        return isDeadKey(layout: layout, keyCode: keyCode, carbonFlags: carbonFlags)
    }

    /// A layout by id (`com.apple.keylayout.US`), for the self-test. Read-only system data.
    static func layout(id: String) -> Data? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else { return nil }
        return layoutData(source)
    }

    /// The key produces no character and leaves a dead-key state: it waits for the next key.
    static func isDeadKey(layout: Data, keyCode: UInt32, carbonFlags: UInt32) -> Bool {
        var deadState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { buffer -> OSStatus in
            guard let base = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(base, UInt16(keyCode), UInt16(kUCKeyActionDown), (carbonFlags >> 8) & 0xFF,
                                  UInt32(LMGetKbdType()), 0, &deadState, chars.count, &length, &chars)
        }
        return status == noErr && length == 0 && deadState != 0
    }

    private static func layoutData(_ source: TISInputSource) -> Data? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    }
}

// MARK: - Snap as a second shortcut table

extension SnapShortcutStore {
    /// Combinations a Snap binding would register now, keyed `"keyCode-carbonFlags"`.
    /// Available with the module off too, so the person sees the collision before turning Snap on.
    var takenCombinations: [String: SnapAction] {
        var taken: [String: SnapAction] = [:]
        for item in registrable { taken["\(item.keyCode ?? 0)-\(item.carbonFlags)"] = item.action }
        return taken
    }

    /// The action occupying a combination, or nil. Raw table lookup: callers decide whether an
    /// inactive module counts as a conflict (`ShortcutStore.snapOwner` treats it as one only
    /// while Snap is on).
    func owner(keyCode: UInt32, carbonFlags: UInt32) -> SnapAction? {
        registrable.first { $0.keyCode == keyCode && $0.carbonFlags == carbonFlags }?.action
    }
}

// MARK: - App commands (⌘, / ⌘Q)

/// The two items the status menu advertises with a key equivalent, for the moments the menu is
/// closed. A status-menu key equivalent is only resolved while that menu is open and an accessory
/// app has no main menu, so the README's promise had nothing behind it.
///
/// These are deliberately **local**: a global ⌘, would take “Preferences…” away from Safari,
/// Chrome and every other app, and ⌘Q belongs to whichever app is in front. They fire whenever
/// one of AltSpace's own windows or panels is key — Settings, the overview, quick switch.
final class AppCommands {
    static let shared = AppCommands()

    /// Set by the lead (`SettingsWindow.shared.show` is the default).
    var onOpenSettings: (() -> Void)?
    /// Set by the lead (`NSApp.terminate` is the default).
    var onQuit: (() -> Void)?

    private var monitor: Any?

    private init() {}

    /// Installed by `ShortcutStore` when it loads at launch; idempotent, so the app delegate may
    /// also call it.
    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        // ⌘ only: ⌘⇧, / ⌘⌥Q and friends keep their usual meaning.
        guard flags == .command else { return event }
        switch event.keyCode {
        case 43: // ⌘,
            HotkeyLog.write("app command: ⌘, → Settings")
            (onOpenSettings ?? { SettingsWindow.shared.show() })()
            return nil
        case 12: // ⌘Q
            HotkeyLog.write("app command: ⌘Q → quit")
            if let onQuit {
                onQuit()
            } else {
                // Out of the event dispatch before AppKit tears the app down: `terminate:` called
                // synchronously inside a local monitor is dropped (measured).
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return nil
        default:
            return event
        }
    }
}

// MARK: - Self-test (`--switcher-selftest` extra): living next to the native keys

/// Pure checks only: no store, no file, no tap, no key sent. The layout check reads the system's
/// shipped US/ABNT2 layouts (read-only) and is skipped when they are not installed.
enum NativeCoexistenceSelfTest {
    static func checks() -> [(String, Bool)] {
        var out: [(String, Bool)] = []
        func check(_ name: String, _ condition: Bool) { out.append((name, condition)) }
        let ctrl = UInt32(controlKey), opt = UInt32(optionKey), shift = UInt32(shiftKey), cmd = UInt32(cmdKey)
        let defaults = ShortcutStore.defaults
        func item(_ id: String, in list: [Shortcut]) -> Shortcut? { list.first { $0.id == id } }

        // NAT-04: the Mission Control key, never plain F3.
        let f3 = item("missionControlF3", in: defaults)
        check("F3: default is the Mission Control key (160)", f3?.keyCode == Shortcut.missionControlKey && f3?.carbonFlags == 0)
        check("F3: no default claims plain F3 (99, no modifier)",
              !defaults.contains { $0.keyCode == Shortcut.legacyF3 && $0.carbonFlags == 0 })
        check("F3: Mission Control key usable without a modifier", ShortcutStore.isUsableGlobal(keyCode: 160, carbonFlags: 0))
        check("F3: plain F3 still refused by the editor", !ShortcutStore.isUsableGlobal(keyCode: 99, carbonFlags: 0))
        func stored(_ code: UInt32, _ flags: UInt32, enabled: Bool = true, userSet: Bool? = nil) -> Shortcut {
            var shortcut = f3!
            shortcut.keyCode = code
            shortcut.carbonFlags = flags
            shortcut.enabled = enabled
            shortcut.userSet = userSet
            return shortcut
        }
        let migrated = item("missionControlF3", in: ShortcutStore.merge(saved: [stored(99, 0)]))
        check("F3 migration: untouched old default follows the new one", migrated?.keyCode == 160 && migrated?.enabled == true)
        let migratedOff = item("missionControlF3", in: ShortcutStore.merge(saved: [stored(99, 0, enabled: false)]))
        check("F3 migration: their off switch survives", migratedOff?.keyCode == 160 && migratedOff?.enabled == false)
        let edited = item("missionControlF3", in: ShortcutStore.merge(saved: [stored(99, ctrl, userSet: true)]))
        check("F3 migration: an edited combination is kept", edited?.keyCode == 99 && edited?.carbonFlags == ctrl && edited?.userSet == true)
        let other = item("missionControlUp", in: ShortcutStore.merge(saved: [stored(99, 0)]))
        check("F3 migration: other rows untouched", other?.keyCode == 126 && other?.carbonFlags == ctrl)

        // ⌃Space opens the quick switch again; claimed only while macOS's input-source key is off.
        let quick = item("quickSwitch", in: defaults)
        check("quick switch: default is ⌃Space", quick?.keyCode == 49 && quick?.carbonFlags == ctrl)
        check("slots: ⌃Space 60, ⌃⌥Space 61",
              NativeKeys.symbolicSlot(keyCode: 49, carbonFlags: ctrl) == "60"
              && NativeKeys.symbolicSlot(keyCode: 49, carbonFlags: ctrl | opt) == "61")
        check("quick switch: ⌃Space left to macOS while its input-source key is on",
              !NativeKeys.mayClaim(keyCode: 49, carbonFlags: ctrl) { $0 == "60" }
              && NativeKeys.mayClaim(keyCode: 49, carbonFlags: ctrl) { _ in false })
        var oldQuick = quick!
        oldQuick.carbonFlags = ctrl | opt
        check("quick switch: untouched ⌃⌥Space follows the new default",
              item("quickSwitch", in: ShortcutStore.merge(saved: [oldQuick]))?.carbonFlags == ctrl)
        oldQuick.userSet = true
        check("quick switch: a chosen ⌃⌥Space is kept",
              item("quickSwitch", in: ShortcutStore.merge(saved: [oldQuick]))?.carbonFlags == ctrl | opt)
        let launchKey = item("launchpadKey", in: defaults)
        check("Launchpad key: default 131, usable without a modifier",
              launchKey?.keyCode == Shortcut.launchpadKey && launchKey?.carbonFlags == 0
              && ShortcutStore.isUsableGlobal(keyCode: Shortcut.launchpadKey, carbonFlags: 0))
        check("Launchpad key: owned by the Launchpad module", FeatureModule.launchpad.owns(shortcutID: "launchpadKey"))

        // NAT-01/05: the system's own Mission Control keys are claimed only while macOS is off them.
        check("slots: ⌃↑ 32, ⌃↓ 33, ⌃⇧↑ 34, ⌃⇧↓ 35",
              NativeKeys.symbolicSlot(keyCode: 126, carbonFlags: ctrl) == "32"
              && NativeKeys.symbolicSlot(keyCode: 125, carbonFlags: ctrl) == "33"
              && NativeKeys.symbolicSlot(keyCode: 126, carbonFlags: ctrl | shift) == "34"
              && NativeKeys.symbolicSlot(keyCode: 125, carbonFlags: ctrl | shift) == "35")
        check("slots: Mission Control key and ⌃⌥↑ are not symbolic",
              NativeKeys.symbolicSlot(keyCode: 160, carbonFlags: 0) == nil && NativeKeys.symbolicSlot(keyCode: 126, carbonFlags: ctrl | opt) == nil)
        check("claim: ⌃↑ left alone while macOS answers it", !NativeKeys.mayClaim(keyCode: 126, carbonFlags: ctrl) { _ in true })
        check("claim: ⌃↑ taken while macOS is off it", NativeKeys.mayClaim(keyCode: 126, carbonFlags: ctrl) { _ in false })
        check("claim: ⌃↓ follows its own slot", NativeKeys.mayClaim(keyCode: 125, carbonFlags: ctrl) { $0 != "33" }
              && !NativeKeys.mayClaim(keyCode: 125, carbonFlags: ctrl) { $0 == "33" })
        check("claim: other keys always", NativeKeys.mayClaim(keyCode: 160, carbonFlags: 0) { _ in true })

        // NAT-10: ⌥` steps aside where it types an accent, unless the person chose it.
        let sameApp = item("switcherSameApp", in: defaults)!
        check("accent: default ⌥` skipped on a dead-key layout", DeadKeys.skipsByDefault(sameApp) { _, _ in true })
        check("accent: kept where ⌥` types nothing special", !DeadKeys.skipsByDefault(sameApp) { _, _ in false })
        var chosen = sameApp
        chosen.userSet = true
        check("accent: recorded by the person, kept", !DeadKeys.skipsByDefault(chosen) { _, _ in true })
        var command = sameApp
        command.carbonFlags = cmd
        check("accent: ⌘/⌃ combinations never type, never skipped", !DeadKeys.skipsByDefault(command) { _, _ in true })
        let tabs = defaults.filter { $0.keyCode == 48 }
        check("accent: ⌥Tab family never asks the layout", tabs.allSatisfy { !DeadKeys.skipsByDefault($0) { code, _ in code != 48 } })
        if let us = DeadKeys.layout(id: "com.apple.keylayout.US") {
            check("layout US: ⌥` is a dead key", DeadKeys.isDeadKey(layout: us, keyCode: 50, carbonFlags: opt))
            check("layout US: ⌥Tab is not", !DeadKeys.isDeadKey(layout: us, keyCode: 48, carbonFlags: opt))
            check("layout US: ` alone is not", !DeadKeys.isDeadKey(layout: us, keyCode: 50, carbonFlags: 0))
        }
        if let abnt = DeadKeys.layout(id: "com.apple.keylayout.Brazilian-ABNT2") {
            check("layout ABNT2: ⌥` types a character (kept)", !DeadKeys.isDeadKey(layout: abnt, keyCode: 50, carbonFlags: opt))
        }

        // NAT-11: only an unanswered request to main counts as a stall.
        check("heartbeat: nothing pending is no stall", MainHeartbeat.stall(pendingSince: nil, now: 50) == 0)
        check("heartbeat: 0.2 s pending still ours", MainHeartbeat.stall(pendingSince: 10, now: 10.2) < MainHeartbeat.openStall)
        check("heartbeat: 0.35 s pending → opening press goes to the system",
              MainHeartbeat.stall(pendingSince: 10, now: 10.35) > MainHeartbeat.openStall)
        check("heartbeat: an open switcher tolerates longer stalls",
              MainHeartbeat.stall(pendingSince: 10, now: 10.35) < MainHeartbeat.sessionStall
              && MainHeartbeat.sessionStall > MainHeartbeat.openStall)
        check("heartbeat: clock going back is no stall", MainHeartbeat.stall(pendingSince: 10, now: 9) == 0)
        // The real object, with main not running (this test is synchronous on main): the first
        // ping stays unanswered and a later one does not reset its age.
        let beat = MainHeartbeat.shared
        beat.ping(now: 1000)
        beat.ping(now: 1000.2)
        check("heartbeat: unanswered ping ages (main blocked)", beat.stall(now: 1000.4) > MainHeartbeat.openStall)

        // NAT-08: Accessibility loss needs two readings, a grant counts at once.
        let first = AccessibilityWatch.next(trusted: true, misses: 0, reading: false)
        check("ax: one odd reading keeps trust", first.trusted && first.misses == 1)
        let second = AccessibilityWatch.next(trusted: first.trusted, misses: first.misses, reading: false)
        check("ax: second reading confirms the loss", !second.trusted && second.misses == 0)
        check("ax: a good reading clears the count", AccessibilityWatch.next(trusted: true, misses: 1, reading: true) == (true, 0))
        check("ax: grant counts at once", AccessibilityWatch.next(trusted: false, misses: 0, reading: true) == (true, 0))
        check("ax: still missing stays missing", AccessibilityWatch.next(trusted: false, misses: 0, reading: false) == (false, 0))
        return out
    }
}
