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

    static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
            26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
            34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
            43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
            50: "`", 53: "esc", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 120: "F2", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑",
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

    static var defaults: [Shortcut] {
        let ctrlOpt = UInt32(controlKey) | UInt32(optionKey)
        let ctrlOptShift = ctrlOpt | UInt32(shiftKey)
        var list: [Shortcut] = [
            .init(id: "switcher", title: "Window switcher", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(optionKey), requiresTap: true, enabled: true),
            // ⌥⇧Tab is the conventional reverse of ⌥Tab (AltTab, Windows); it opens on the last window.
            .init(id: "switcherReverse", title: "Window switcher, backwards (⌥⇧Tab)", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(optionKey) | UInt32(shiftKey), requiresTap: true, enabled: true),
            // ⌘Tab replaces the system app switcher with ours (AltTab's whole point).
            .init(id: "switcherCommand", title: "App switcher (replaces ⌘Tab)", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(cmdKey), requiresTap: true, enabled: true),
            .init(id: "switcherCommandReverse", title: "App switcher, backwards (⌘⇧Tab)", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(cmdKey) | UInt32(shiftKey), requiresTap: true, enabled: true),
            .init(id: "switcherSameApp", title: "Windows of the front app (⌥`)", group: "Windows",
                  keyCode: 50, carbonFlags: UInt32(optionKey), requiresTap: true, enabled: true),
            // ⌃Tab is "next tab" in every browser and IDE; off by default (⌃↑ and ⌃⌥Tab cover it).
            .init(id: "overviewControl", title: "Spaces overview (⌃Tab)", group: "Spaces",
                  keyCode: 48, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: false),
            .init(id: "overview", title: "Spaces overview", group: "Spaces",
                  keyCode: 48, carbonFlags: ctrlOpt, requiresTap: true, enabled: true),
            // ⌃Space is the system's input-source switch; ⌃⌥Space is free.
            .init(id: "quickSwitch", title: "Quick switch by name", group: "Spaces",
                  keyCode: 49, carbonFlags: ctrlOpt, requiresTap: true, enabled: true),
            .init(id: "launchpad", title: "Launchpad", group: "Apps",
                  keyCode: 37, carbonFlags: UInt32(controlKey) | UInt32(optionKey),
                  requiresTap: false, enabled: true),
            .init(id: "missionControlSurface", title: "Spaces and windows (Mission Control)", group: "Mission Control",
                  keyCode: 46, carbonFlags: UInt32(controlKey) | UInt32(optionKey),
                  requiresTap: false, enabled: true),
            .init(id: "overviewO", title: "Spaces overview (no tap)", group: "Spaces",
                  keyCode: 31, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "findWindow", title: "Find any window", group: "Windows",
                  keyCode: 13, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "appExpose", title: "App Exposé (this app's windows)", group: "Mission Control",
                  keyCode: 125, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
            .init(id: "exposeSpace", title: "Exposé: windows of this Space", group: "Mission Control",
                  keyCode: 125, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "exposeAll", title: "Exposé: every window", group: "Mission Control",
                  keyCode: 126, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spaceNext", title: "Next Space", group: "Jump",
                  keyCode: 124, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spacePrevious", title: "Previous Space", group: "Jump",
                  keyCode: 123, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "spaceBack", title: "Back to the last Space", group: "Jump",
                  keyCode: 50, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "missionControlF3", title: "Take over Mission Control (F3)", group: "Mission Control",
                  keyCode: 99, carbonFlags: 0, requiresTap: true, enabled: true),
            .init(id: "missionControlUp", title: "Take over Mission Control (⌃↑)", group: "Mission Control",
                  keyCode: 126, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
        ]
        let digits: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        for (offset, code) in digits.enumerated() {
            let number = (offset + 1) % 10
            list.append(.init(id: "jump\(number)", title: "Go to Space \(number)", group: "Jump",
                              keyCode: code, carbonFlags: ctrlOpt, requiresTap: false, enabled: true))
            list.append(.init(id: "send\(number)", title: "Send window to Space \(number)", group: "Windows",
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
        persist()
        onChange?()
        return true
    }

    /// A combination that is safe to claim system-wide. Nothing fires on every key press;
    /// ⇧ alone fires on every capital letter. At least one of ⌃ ⌥ ⌘ is required.
    static func isUsableGlobal(keyCode: UInt32, carbonFlags: UInt32) -> Bool {
        carbonFlags & (UInt32(controlKey) | UInt32(optionKey) | UInt32(cmdKey)) != 0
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
                return "That combination already belongs to “\(shortcut.title)”."
            case .snap(let action):
                return "Snap’s “\(action.title)” takes that combination while Snap is on."
            }
        }
    }

    /// The Snap action that owns this exact combination today (nil when Snap is off).
    func snapOwner(keyCode: UInt32, carbonFlags: UInt32) -> SnapAction? {
        guard SnapModule.isEnabled else { return nil }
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
        // Keep the titles/groups from the code, and the assignments from the file.
        var merged = Self.defaults
        for item in saved {
            if let index = merged.firstIndex(where: { $0.id == item.id }) {
                merged[index].keyCode = item.keyCode
                merged[index].carbonFlags = item.carbonFlags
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
        items = merged
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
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
