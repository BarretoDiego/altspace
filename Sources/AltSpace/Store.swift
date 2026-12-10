// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI

struct SpaceMeta: Codable, Equatable {
    var name: String?
    var symbol: String?
    var color: String?
    var note: String?
    /// The palette slot this Space was given the first time it was seen, so its default colour
    /// never shifts when other Spaces are added or removed. Unused once `color` is set.
    var paletteIndex: Int?
}

/// Names, icons and colours the user gave their Spaces, kept on this Mac.
/// Keyed by each Space's persistent WindowServer uuid (`SpaceRef.key`), so it survives Space ids
/// changing at login, reordering, and other Spaces being added or removed.
final class Store: ObservableObject {
    static let shared = Store()

    /// Offscreen renders and selftests: set before the first `shared` access; nothing is read from
    /// or written to disk.
    static var inMemory = false

    @Published private(set) var meta: [String: SpaceMeta] = [:]

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AltSpace", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("spaces.json")
    }()

    private init() {
        guard !Self.inMemory else { return }
        load()
        migrateGlobalKeysIfNeeded()
        migrateToSpaceUUIDKeys()
    }

    /// Earlier builds keyed metadata by the Space's GLOBAL number, which shifts when a monitor is
    /// connected or removed — names would land on the wrong Space. Rewrite those keys once, using
    /// the topology we can still see, and remember that the migration ran.
    /// Positional keys move with the position: removing Desktop 2 would hand its name to the
    /// Space that slides into slot 2. Re-key to each Space's persistent uuid.
    private func migrateToSpaceUUIDKeys() {
        let migrated = SpaceKeys.migrate(meta, spaces: CGS.shared.spaces())
        if migrated != meta {
            meta = migrated
            persist()
        }
    }

    private func migrateGlobalKeysIfNeeded() {
        let flag = "Store.didMigratePerDisplayKeys"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard !meta.isEmpty else { return }

        var migrated: [String: SpaceMeta] = [:]
        let spaces = CGS.shared.spaces()
        for (key, value) in meta {
            // Old format: "uuid#globalIndex". New format is indistinguishable in shape, so map
            // through the current topology: global index N belongs to the display that holds it.
            guard let hash = key.lastIndex(of: "#"),
                  let number = Int(key[key.index(after: hash)...]),
                  let space = spaces.first(where: { $0.number == number && "\($0.displayUUID)#\(number)" == key })
            else {
                migrated[key] = value
                continue
            }
            migrated[space.key] = value
        }
        if migrated != meta {
            meta = migrated
            persist()
        }
    }

    // MARK: - Read

    func meta(for space: SpaceRef) -> SpaceMeta { meta[space.key] ?? SpaceMeta() }

    /// What the person sees: the name they gave the Space, else the default "Desktop 3" in the
    /// app's language ("Mesa 3"). The default is generated here, at display time, and never
    /// stored, so changing the language renames every unnamed Space and no stored name is touched.
    func name(for space: SpaceRef) -> String {
        if let name = meta(for: space).name, !name.isEmpty { return name }
        return Self.defaultName(space.number)
    }

    /// The localized default name of the Space at `number` ("Desktop 3" / "Mesa 3").
    static func defaultName(_ number: Int) -> String {
        String(localized: "Desktop \(number)")
    }

    /// The name scripts, the MCP state file and `altspace://` links see: the person's name, else
    /// the English default. Not translated, so the command API reads the same in every language.
    func apiName(for space: SpaceRef) -> String {
        if let name = meta(for: space).name, !name.isEmpty { return name }
        return "Desktop \(space.number)" // l10n-ignore
    }

    func color(for space: SpaceRef) -> Color {
        let meta = meta(for: space)
        if let hex = meta.color, let color = Color(hex: hex) { return color }
        let slot = meta.paletteIndex ?? (space.number - 1)
        return Self.palette[((slot % Self.palette.count) + Self.palette.count) % Self.palette.count]
    }

    func symbol(for space: SpaceRef) -> String {
        if let symbol = meta(for: space).symbol, !symbol.isEmpty, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
            return symbol
        }
        return "rectangle.on.rectangle"
    }

    // MARK: - Write

    func rename(_ space: SpaceRef, to name: String) {
        var m = meta(for: space)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Rename fields start from the shown name; keeping the default unchanged ("Mesa 3") must
        // not freeze a translated default into storage, so it stays unnamed.
        let isDefault = (meta[space.key]?.name ?? "").isEmpty && trimmed == Self.defaultName(space.number)
        m.name = trimmed.isEmpty || isDefault ? nil : trimmed
        update(space, m)
    }

    func setColor(_ space: SpaceRef, hex: String?) {
        var m = meta(for: space)
        m.color = hex
        update(space, m)
    }

    func setNote(_ space: SpaceRef, note: String) {
        var m = meta(for: space)
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        m.note = trimmed.isEmpty ? nil : trimmed
        update(space, m)
    }

    func setSymbol(_ space: SpaceRef, symbol: String?) {
        var m = meta(for: space)
        m.symbol = symbol
        update(space, m)
    }

    /// Gives every Space that has none a palette slot, once: the slot its position had (so nothing
    /// changes colour the first time this runs), unless another Space already holds it, then the
    /// least used one. Persisted, so later additions and removals never repaint the others.
    func assignDefaultColors(to spaces: [SpaceRef]) {
        let unassigned = spaces.filter { meta[$0.key]?.paletteIndex == nil }
        guard !unassigned.isEmpty else { return }
        var uses = [Int](repeating: 0, count: Self.palette.count)
        for space in spaces {
            if let slot = meta[space.key]?.paletteIndex { uses[(slot % uses.count + uses.count) % uses.count] += 1 }
        }
        for space in unassigned {
            let preferred = (space.number - 1) % uses.count
            let least = uses.min() ?? 0
            let slot = uses[preferred] == least ? preferred : (uses.firstIndex(of: least) ?? preferred)
            uses[slot] += 1
            var m = meta[space.key] ?? SpaceMeta()
            m.paletteIndex = slot
            meta[space.key] = m
        }
        persist()
        objectWillChange.send()
    }

    /// Removes everything stored for a Space (it was removed, or a new Space reuses an old key).
    func forget(_ space: SpaceRef) {
        guard meta[space.key] != nil else { return }
        meta[space.key] = nil
        persist()
        objectWillChange.send()
    }

    /// Exchange the names, icons and colours of two Spaces, so a drag can reorder what the
    /// person sees without fighting the OS order.
    func swap(_ first: SpaceRef, _ second: SpaceRef) {
        let a = meta(for: first)
        let b = meta(for: second)
        meta[first.key] = b
        meta[second.key] = a
        persist()
        objectWillChange.send()
    }

    private func update(_ space: SpaceRef, _ new: SpaceMeta) {
        meta[space.key] = new
        persist()
        objectWillChange.send()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: SpaceMeta].self, from: data) else { return }
        meta = decoded
    }

    private func persist() {
        guard !Self.inMemory, let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static let palette: [Color] = [
        Color(red: 0.36, green: 0.62, blue: 1.00),
        Color(red: 0.98, green: 0.60, blue: 0.24),
        Color(red: 0.42, green: 0.82, blue: 0.56),
        Color(red: 0.87, green: 0.45, blue: 0.72),
        Color(red: 0.62, green: 0.52, blue: 0.98),
        Color(red: 0.24, green: 0.78, blue: 0.84),
        Color(red: 0.95, green: 0.42, blue: 0.38),
        Color(red: 0.72, green: 0.76, blue: 0.32),
    ]

    static let symbolChoices = [
        "rectangle.on.rectangle", "envelope", "paintbrush", "chevron.left.forwardslash.chevron.right",
        "briefcase", "music.note", "book", "globe", "cart", "bubble.left.and.bubble.right",
        "chart.bar", "hammer", "camera", "gamecontroller", "graduationcap",
    ]

    static let colorChoices: [String?] = [
        nil, "#5C9EFF", "#FA9940", "#6BD18F", "#DE73B8", "#9E85FA", "#3DC7D6", "#F26B61", "#B8C252",
    ]
}

extension Color {
    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return nil }
        self.init(
            red: Double((number >> 16) & 0xFF) / 255,
            green: Double((number >> 8) & 0xFF) / 255,
            blue: Double(number & 0xFF) / 255
        )
    }
}
