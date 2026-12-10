// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: persistence.
//
// One file per environment: ~/Library/Application Support/AltSpace/environments/<id>.json,
// versioned, pretty-printed, written atomically. A file that does not decode is moved aside
// (never deleted) so a newer build's data is not lost by an older build.

import Foundation

enum EnvironmentStoreError: Error, LocalizedError {
    case cannotWrite(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .cannotWrite(let reason): return "Could not save the environment: \(reason)"
        case .unreadable(let reason): return "That file is not an AltSpace environment (\(reason))."
        }
    }
}

final class EnvironmentStore {
    let directory: URL

    static var defaultDirectory: URL {
        Layouts.defaultDirectory.appendingPathComponent("environments", isDirectory: true)
    }

    init(directory: URL = EnvironmentStore.defaultDirectory) {
        self.directory = directory
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func url(for id: String) -> URL {
        let safe = id.unicodeScalars.map { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0) ? Character($0) : "-" }
        return directory.appendingPathComponent(String(safe)).appendingPathExtension("json")
    }

    // MARK: - Read / write

    func loadAll() -> [EnvironmentSetup] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles]) else { return [] }
        var result: [EnvironmentSetup] = []
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.contains(".corrupt-") {
            guard let data = try? Data(contentsOf: file) else { continue }
            do {
                var environment = try Self.decoder().decode(EnvironmentSetup.self, from: data)
                // The file name is the id; trust it over a hand-edited body.
                let stem = file.deletingPathExtension().lastPathComponent
                if url(for: environment.id).lastPathComponent != file.lastPathComponent { environment.id = stem }
                result.append(environment)
            } catch {
                let aside = file.deletingPathExtension()
                    .appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
                EnvironmentPlatform.log("unreadable \(file.lastPathComponent) moved aside: \(error)")
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(_ environment: EnvironmentSetup) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var copy = environment
            copy.version = EnvironmentSetup.currentVersion
            let data = try Self.encoder().encode(copy)
            try data.write(to: url(for: environment.id), options: .atomic)
        } catch {
            throw EnvironmentStoreError.cannotWrite(error.localizedDescription)
        }
    }

    func delete(id: String) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    // MARK: - Export / import

    func export(_ environment: EnvironmentSetup, to destination: URL) throws {
        do {
            try Self.encoder().encode(environment).write(to: destination, options: .atomic)
        } catch {
            throw EnvironmentStoreError.cannotWrite(error.localizedDescription)
        }
    }

    /// Reads an exported file. It always gets a fresh id (an import never overwrites), and a
    /// name that does not clash with `existingNames`.
    func importEnvironment(from source: URL, existingNames: [String]) throws -> EnvironmentSetup {
        let data: Data
        do { data = try Data(contentsOf: source) } catch { throw EnvironmentStoreError.unreadable(error.localizedDescription) }
        var environment: EnvironmentSetup
        do { environment = try Self.decoder().decode(EnvironmentSetup.self, from: data) } catch {
            throw EnvironmentStoreError.unreadable(error.localizedDescription)
        }
        environment.id = UUID().uuidString
        environment.name = Self.uniqueName(environment.name, existing: existingNames)
        environment.lastAppliedAt = nil
        environment.updatedAt = Date()
        try save(environment)
        return environment
    }

    static func uniqueName(_ wanted: String, existing: [String]) -> String {
        let base = wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Environment" : wanted
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: - Migration from per-arrangement layouts

    private var migrationMarker: URL { directory.appendingPathComponent(".migrated-layouts.json") }

    /// Old layout snapshots already turned into environments.
    func migratedLayoutNames() -> Set<String> {
        guard let data = try? Data(contentsOf: migrationMarker),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names)
    }

    private func recordMigrated(_ names: Set<String>) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(names.sorted()) {
            try? data.write(to: migrationMarker, options: .atomic)
        }
    }

    /// Turns every per-arrangement snapshot of `DisplayLayoutKeeper` (`layouts/*.json`) that was
    /// not migrated yet into an environment ("Monitor setup 1", …). The old files stay where they
    /// are and keep being read by the keeper. Main thread (reads NSScreen and Store).
    @discardableResult
    func migrateLegacyLayouts(force: Bool = false) -> [EnvironmentSetup] {
        let already = force ? [] : migratedLayoutNames()
        let legacy = Layouts(directory: Layouts.defaultDirectory.appendingPathComponent("layouts", isDirectory: true)).layouts()
        let pending = legacy.filter { !already.contains($0.name) && !$0.entries.isEmpty }
        guard !pending.isEmpty else { return [] }

        let topology = EnvironmentPlatform.topology()
        var existing = loadAll()
        var created: [EnvironmentSetup] = []
        var migrated = already
        var counter = existing.filter { $0.source?.hasPrefix("migrated:") == true }.count
        for layout in pending.sorted(by: { $0.savedAt < $1.savedAt }) {
            migrated.insert(layout.name)
            if existing.contains(where: { $0.source == "migrated:\(layout.name)" }) { continue }
            counter += 1
            let base = layout.name.hasPrefix("auto-") ? "Monitor setup \(counter)" : layout.name
            let entries = layout.entries.map {
                LegacyLayoutEntry(spaceKey: $0.spaceKey, positionKey: $0.positionKey, bundleID: $0.bundleID,
                                  title: $0.title, frame: $0.frame)
            }
            guard var environment = EnvironmentMigration.environment(
                name: Self.uniqueName(base, existing: existing.map(\.name)),
                savedAt: layout.savedAt, entries: entries, source: "migrated:\(layout.name)",
                displays: topology.displays, spaces: topology.spaces,
                meta: { space in
                    EnvironmentPlatform.metadata(of: space).map { ($0.name, $0.symbol, $0.color, $0.note) }
                }) else { continue }
            for index in environment.displays.indices {
                for space in environment.displays[index].spaces.indices {
                    for window in environment.displays[index].spaces[space].windows.indices {
                        let bundle = environment.displays[index].spaces[space].windows[window].bundleID
                        environment.displays[index].spaces[space].windows[window].appName = EnvironmentPlatform.appName(bundleID: bundle)
                    }
                }
            }
            do {
                try save(environment)
                existing.append(environment)
                created.append(environment)
                EnvironmentPlatform.log("migrated layout \(layout.name) → “\(environment.name)” (\(environment.windowCount) windows)")
            } catch {
                migrated.remove(layout.name)
                EnvironmentPlatform.log("migration of \(layout.name) failed: \(error)")
            }
        }
        recordMigrated(migrated)
        return created
    }
}
