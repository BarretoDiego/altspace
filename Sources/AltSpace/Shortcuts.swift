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
    }

    // MARK: - Defaults

    static var defaults: [Shortcut] {
        let ctrlOpt = UInt32(controlKey) | UInt32(optionKey)
        let ctrlOptShift = ctrlOpt | UInt32(shiftKey)
        var list: [Shortcut] = [
            .init(id: "switcher", title: "Window switcher", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(optionKey), requiresTap: true, enabled: true),
            // ⌘Tab replaces the system app switcher with ours (AltTab's whole point).
            .init(id: "switcherCommand", title: "Window switcher (replaces ⌘Tab)", group: "Windows",
                  keyCode: 48, carbonFlags: UInt32(cmdKey), requiresTap: true, enabled: true),
            .init(id: "overviewControl", title: "Spaces overview (⌃Tab)", group: "Spaces",
                  keyCode: 48, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
            .init(id: "overview", title: "Spaces overview", group: "Spaces",
                  keyCode: 48, carbonFlags: UInt32(optionKey) | UInt32(shiftKey), requiresTap: true, enabled: true),
            .init(id: "quickSwitch", title: "Quick switch by name", group: "Spaces",
                  keyCode: 49, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
            .init(id: "overviewO", title: "Spaces overview (no tap)", group: "Spaces",
                  keyCode: 31, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "findWindow", title: "Find any window", group: "Windows",
                  keyCode: 3, carbonFlags: ctrlOpt, requiresTap: false, enabled: true),
            .init(id: "appExpose", title: "App Exposé (this app's windows)", group: "Mission Control",
                  keyCode: 125, carbonFlags: UInt32(controlKey), requiresTap: true, enabled: true),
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
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].keyCode = keyCode
        items[index].carbonFlags = carbonFlags
        persist()
        onChange?()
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
        items = merged
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
