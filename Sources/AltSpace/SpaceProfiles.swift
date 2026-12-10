// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// One Space inside a profile: only what a person sees in the grid (number, name, symbol, colour).
struct SpaceProfileEntry: Codable, Equatable {
    var number: Int
    var name: String
    var symbol: String
    /// Hex like "#5C9EFF"; empty means "use the palette default".
    var color: String
}

/// A named set of Space names, icons and colours. Captured from the current topology or shipped
/// as a built-in template, then applied to the topology that exists now.
struct SpaceProfile: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var createdAt: Date
    var entries: [SpaceProfileEntry]
    var isTemplate: Bool
}

typealias Profile = SpaceProfile

enum ProfileMatch: String, Equatable {
    case number
    case name
}

struct AppliedSpace: Equatable {
    var number: Int
    var name: String
    var via: ProfileMatch
}

/// What happened when a profile met the current Spaces. Anything the profile could not place is
/// reported instead of being guessed.
struct ApplyReport: Equatable {
    var applied: [AppliedSpace]
    var unmatchedEntries: [SpaceProfileEntry]
    /// Names of Spaces the profile did not cover (they keep whatever they had).
    var leftoverSpaces: [String]

    var summary: String {
        let total = applied.count + unmatchedEntries.count
        let spaces = String(localized: "\(total) Spaces")
        var parts = [String(localized: "Applied \(applied.count) of \(spaces)")]
        if !unmatchedEntries.isEmpty { parts.append(String(localized: "\(unmatchedEntries.count) had no matching Space")) }
        if !leftoverSpaces.isEmpty { parts.append(String(localized: "\(leftoverSpaces.count) Spaces were left unchanged")) }
        return parts.joined(separator: "; ") + "."
    }
}

/// Captures, persists and applies Space profiles. Mapping is by global number first, then by
/// name, so a profile captured with four Spaces still makes sense on a two-display topology.
final class SpaceProfiles {
    static let shared = SpaceProfiles()

    private struct ProfilesFile: Codable {
        var version = 1
        var profiles: [SpaceProfile] = []
    }

    let directory: URL
    private let url: URL
    private var profiles: [SpaceProfile] = []

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AltSpace", isDirectory: true)
    }

    init(directory: URL = SpaceProfiles.defaultDirectory) {
        self.directory = directory
        self.url = directory.appendingPathComponent("profiles.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        profiles = load()
    }

    // MARK: - Capture

    /// Reads every Space currently known and stores the result as a named profile.
    @discardableResult
    func capture(name: String) -> SpaceProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? String(localized: "Profile \(profiles.count + 1)") : trimmed
        let entries = Self.snapshot(spaces: CGS.shared.spaces()) { Store.shared.meta(for: $0) }
        let profile = SpaceProfile(id: "custom." + Self.slug(resolved),
                                   name: resolved,
                                   createdAt: Date(),
                                   entries: entries,
                                   isTemplate: false)
        upsert(profile)
        return profile
    }

    static func snapshot(spaces: [SpaceRef], meta: (SpaceRef) -> SpaceMeta) -> [SpaceProfileEntry] {
        spaces.sorted { $0.number < $1.number }.map { space in
            let stored = meta(space)
            let name = (stored.name?.isEmpty == false) ? stored.name! : String(localized: "Desktop \(space.number)")
            let symbol = (stored.symbol?.isEmpty == false) ? stored.symbol! : "rectangle.on.rectangle"
            return SpaceProfileEntry(number: space.number, name: name, symbol: symbol,
                                     color: stored.color ?? "")
        }
    }

    // MARK: - Apply

    /// Applies a profile to the live topology through `Store`.
    func apply(profile: SpaceProfile) -> ApplyReport {
        let spaces = CGS.shared.spaces()
        return apply(profile: profile, spaces: spaces, currentName: { Store.shared.name(for: $0) }) { space, entry in
            let meta = Store.shared.meta(for: space)
            if (meta.name ?? "") != entry.name {
                Store.shared.rename(space, to: entry.name)
            }
            if (meta.symbol ?? "") != entry.symbol {
                Store.shared.setSymbol(space, symbol: entry.symbol.isEmpty ? nil : entry.symbol)
            }
            if (meta.color ?? "") != entry.color {
                Store.shared.setColor(space, hex: entry.color.isEmpty ? nil : entry.color)
            }
        }
    }

    /// Pure mapping + write step, so the self check can drive it with synthetic Spaces.
    func apply(profile: SpaceProfile,
               spaces: [SpaceRef],
               currentName: (SpaceRef) -> String,
               write: (SpaceRef, SpaceProfileEntry) -> Void) -> ApplyReport {
        let entries = profile.entries.sorted { $0.number < $1.number }
        var assigned = Set<String>()
        var matched = Set<Int>()
        var applied: [AppliedSpace] = []

        for (index, entry) in entries.enumerated() {
            guard let space = spaces.first(where: { $0.number == entry.number && !assigned.contains($0.key) })
            else { continue }
            write(space, entry)
            assigned.insert(space.key)
            matched.insert(index)
            applied.append(AppliedSpace(number: space.number, name: currentName(space), via: .number))
        }

        for (index, entry) in entries.enumerated() where !matched.contains(index) {
            let wanted = Self.normalized(entry.name)
            guard !wanted.isEmpty,
                  let space = spaces.first(where: {
                      !assigned.contains($0.key) && Self.normalized(currentName($0)) == wanted
                  })
            else { continue }
            write(space, entry)
            assigned.insert(space.key)
            matched.insert(index)
            applied.append(AppliedSpace(number: space.number, name: currentName(space), via: .name))
        }

        let unmatched = entries.enumerated()
            .filter { !matched.contains($0.offset) }
            .map(\.element)
        let leftover = spaces
            .filter { !assigned.contains($0.key) }
            .sorted { $0.number < $1.number }
            .map { currentName($0) }

        return ApplyReport(applied: applied, unmatchedEntries: unmatched, leftoverSpaces: leftover)
    }

    // MARK: - Library

    func list() -> [SpaceProfile] {
        profiles.sorted { $0.createdAt > $1.createdAt }
    }

    func templates() -> [SpaceProfile] {
        Self.builtInTemplates
    }

    /// Replaces a profile with the same id (capture twice with one name updates it in place).
    func upsert(_ profile: SpaceProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persist()
    }

    @discardableResult
    func delete(id: String) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles.remove(at: index)
        persist()
        return true
    }

    // MARK: - Built-ins

    static let builtInTemplates: [SpaceProfile] = [
        SpaceProfile(id: "template.developer", name: String(localized: "Developer"), createdAt: Date(timeIntervalSince1970: 0),
                     entries: [
                         .init(number: 1, name: String(localized: "Code"), symbol: "chevron.left.forwardslash.chevron.right", color: "#5C9EFF"),
                         .init(number: 2, name: String(localized: "Terminal"), symbol: "terminal", color: "#6BD18F"),
                         .init(number: 3, name: String(localized: "Browser"), symbol: "globe", color: "#3DC7D6"),
                         .init(number: 4, name: String(localized: "Chat"), symbol: "bubble.left.and.bubble.right", color: "#9E85FA"),
                         .init(number: 5, name: String(localized: "Docs"), symbol: "book", color: "#FA9940"),
                         .init(number: 6, name: String(localized: "Music"), symbol: "music.note", color: "#DE73B8"),
                     ], isTemplate: true),
        SpaceProfile(id: "template.designer", name: "Designer", createdAt: Date(timeIntervalSince1970: 0),
                     entries: [
                         .init(number: 1, name: "Canvas", symbol: "paintbrush", color: "#DE73B8"),
                         .init(number: 2, name: "Assets", symbol: "photo", color: "#9E85FA"),
                         .init(number: 3, name: "References", symbol: "book", color: "#FA9940"),
                         .init(number: 4, name: "Chat", symbol: "bubble.left.and.bubble.right", color: "#6BD18F"),
                         .init(number: 5, name: "Inbox", symbol: "envelope", color: "#5C9EFF"),
                     ], isTemplate: true),
        SpaceProfile(id: "template.freelancer", name: "Freelancer", createdAt: Date(timeIntervalSince1970: 0),
                     entries: [
                         .init(number: 1, name: "Clients", symbol: "briefcase", color: "#5C9EFF"),
                         .init(number: 2, name: "Invoices", symbol: "doc.text", color: "#FA9940"),
                         .init(number: 3, name: "Mail", symbol: "envelope", color: "#6BD18F"),
                         .init(number: 4, name: "Focus", symbol: "scope", color: "#9E85FA"),
                         .init(number: 5, name: "Portfolio", symbol: "camera", color: "#DE73B8"),
                         .init(number: 6, name: "Admin", symbol: "chart.bar", color: "#3DC7D6"),
                         .init(number: 7, name: "Personal", symbol: "cart", color: "#B8C252"),
                     ], isTemplate: true),
        SpaceProfile(id: "template.home", name: "Home", createdAt: Date(timeIntervalSince1970: 0),
                     entries: [
                         .init(number: 1, name: "Main", symbol: "rectangle.on.rectangle", color: "#5C9EFF"),
                         .init(number: 2, name: "Work", symbol: "briefcase", color: "#FA9940"),
                         .init(number: 3, name: "Media", symbol: "music.note", color: "#DE73B8"),
                         .init(number: 4, name: "Games", symbol: "gamecontroller", color: "#9E85FA"),
                         .init(number: 5, name: "Shopping", symbol: "cart", color: "#B8C252"),
                     ], isTemplate: true),
    ]

    // MARK: - Persistence

    private func load() -> [SpaceProfile] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(ProfilesFile.self, from: data) else {
            let backup = directory.appendingPathComponent(
                "profiles.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            return []
        }
        return decoded.profiles
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(ProfilesFile(profiles: profiles))
            try data.write(to: url, options: .atomic)
        } catch {
            // Profiles stay in memory for this run; the next change retries the write.
        }
    }

    // MARK: - Helpers

    private static func slug(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let scalars = name.lowercased().unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let raw = String(scalars).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "-")
        return raw.isEmpty ? "profile" : raw
    }

    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    // MARK: - Self check

    /// Validates capture, persistence, number/name mapping, templates and corrupt-file recovery.
    static func selfCheck() -> [String] {
        var problems: [String] = []
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-selfcheck-profiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let spaces = [
            SpaceRef(id: 1, index: 1, displayUUID: "D", displayName: "Main", isFullscreen: false, localNumber: 1),
            SpaceRef(id: 2, index: 2, displayUUID: "D", displayName: "Main", isFullscreen: false, localNumber: 2),
        ]
        let meta: [Int: SpaceMeta] = [
            1: SpaceMeta(name: "Work", symbol: "briefcase", color: "#5C9EFF", note: nil),
            2: SpaceMeta(name: nil, symbol: nil, color: nil, note: nil),
        ]
        let entries = snapshot(spaces: spaces) { meta[$0.number] ?? SpaceMeta() }
        if entries.count != 2 || entries[0].name != "Work" || entries[1].name != "Desktop 2" {
            problems.append("snapshot did not fall back to the displayed names")
        }

        let profiles = SpaceProfiles(directory: directory)
        let profile = SpaceProfile(id: "custom.selfcheck", name: "Self check", createdAt: Date(),
                                   entries: entries, isTemplate: false)
        profiles.upsert(profile)
        let reopened = SpaceProfiles(directory: directory)
        if reopened.list().first?.entries != entries {
            problems.append("profiles.json did not round-trip")
        }
        if !reopened.delete(id: profile.id) || !reopened.list().isEmpty {
            problems.append("deleting a profile did not persist")
        }

        // Number first, name second. Entry 7 has no Space 7 but a Space named "Archive" exists.
        let target = [
            SpaceRef(id: 10, index: 1, displayUUID: "D", displayName: "Main", isFullscreen: false, localNumber: 1),
            SpaceRef(id: 11, index: 2, displayUUID: "D", displayName: "Main", isFullscreen: false, localNumber: 2),
            SpaceRef(id: 12, index: 3, displayUUID: "D", displayName: "Main", isFullscreen: false, localNumber: 3),
        ]
        let names = [1: "Desktop 1", 2: "Desktop 2", 3: "Archive"]
        var writes: [Int: String] = [:]
        let mapping = SpaceProfile(id: "x", name: "X", createdAt: Date(), entries: [
            .init(number: 1, name: "Code", symbol: "chevron.left.forwardslash.chevron.right", color: ""),
            .init(number: 2, name: "Web", symbol: "globe", color: ""),
            .init(number: 7, name: "Archive", symbol: "book", color: ""),
        ], isTemplate: false)
        let report = profiles.apply(profile: mapping, spaces: target,
                                    currentName: { names[$0.number] ?? "Desktop \($0.number)" }) { space, entry in
            writes[space.number] = entry.name
        }
        if report.applied.count != 3 || report.unmatchedEntries.count != 0 {
            problems.append("number/name mapping applied \(report.applied.count), unmatched \(report.unmatchedEntries.count); want 3 and 0")
        }
        if report.applied.last?.via != .name {
            problems.append("the entry without a matching number was not matched by name")
        }
        if writes[3] != "Archive" {
            problems.append("the name-matched write did not reach its Space")
        }
        if !report.leftoverSpaces.isEmpty {
            problems.append("mapping reported untouched Spaces that were actually covered")
        }

        let templates = profiles.templates()
        if templates.count != 4 {
            problems.append("expected 4 built-in templates, got \(templates.count)")
        }
        for template in templates {
            if template.entries.count < 5 || template.entries.count > 8 {
                problems.append("template \(template.name) has \(template.entries.count) Spaces (want 5–8)")
            }
            if Set(template.entries.map(\.number)).count != template.entries.count {
                problems.append("template \(template.name) repeats a Space number")
            }
            if template.entries.contains(where: { $0.name.isEmpty || $0.symbol.isEmpty }) {
                problems.append("template \(template.name) has an empty name or symbol")
            }
        }

        try? Data("not a profile".utf8).write(to: directory.appendingPathComponent("profiles.json"))
        let corrupted = SpaceProfiles(directory: directory)
        if !corrupted.list().isEmpty {
            problems.append("a corrupt profiles.json was not ignored")
        }

        return problems
    }
}

/// Thin, testable face over `Store`'s per-Space note. Notes already persist in spaces.json.
enum SpaceNotes {
    static func set(_ space: SpaceRef, _ text: String) {
        Store.shared.setNote(space, note: text)
    }

    static func get(_ space: SpaceRef) -> String? {
        guard let note = Store.shared.meta(for: space).note, !note.isEmpty else { return nil }
        return note
    }

    static func clear(_ space: SpaceRef) {
        Store.shared.setNote(space, note: "")
    }
}
