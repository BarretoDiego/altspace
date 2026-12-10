// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import Observation

/// Owns the theme: loads it from `~/Library/Application Support/AltSpace/appearance.json`, saves
/// changes (debounced, atomic), tracks the system accessibility settings, and resolves styles.
///
/// SwiftUI reads it through the environment (`@Environment(\.appearance)` or `@SurfaceTokens`),
/// so every open panel re-renders the moment a setting changes. AppKit code that cannot use the
/// environment (window styling, the Space transition) reads `AppearanceStore.shared`.
@Observable
final class AppearanceStore {
    static let shared = AppearanceStore(fileURL: AppearanceStore.defaultURL)

    /// The person's theme. Every change is saved (clamped) shortly after; resolution clamps too,
    /// so an out-of-range value written by a binding never reaches a view.
    var appearance: Appearance {
        didSet {
            generation &+= 1
            if appearance != oldValue { scheduleSave() }
        }
    }

    /// Live system accessibility/appearance flags.
    private(set) var system: SystemAccessibility {
        didSet { generation &+= 1 }
    }

    /// The last load/import problem, for the settings to show. `nil` when all is well.
    private(set) var lastError: String?

    @ObservationIgnored private let fileURL: URL?
    /// Resolved styles, reused until the theme or the system flags change. Views read tokens many
    /// times per body; this keeps that a dictionary hit.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cache: [AppearanceSurface: (generation: Int, screen: AppearanceScreen, style: SurfaceStyle)] = [:]
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AltSpace", isDirectory: true).appendingPathComponent("appearance.json")
    }

    /// `fileURL == nil` makes an in-memory store (previews, snapshots, tests): nothing is read or
    /// written and the system flags are the ones passed in, not the live ones.
    init(fileURL: URL?, appearance: Appearance? = nil, system: SystemAccessibility? = nil) {
        self.fileURL = fileURL
        self.system = system ?? (fileURL == nil ? .none : SystemAccessibility.current())
        self.appearance = (appearance ?? .default).sanitized()
        if appearance == nil, let fileURL { load(from: fileURL) }
        if fileURL != nil { observeSystem() }
    }

    deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    // MARK: - Resolving

    /// The resolved tokens for one surface on one screen.
    func surface(_ surface: AppearanceSurface, screen: AppearanceScreen = .reference) -> SurfaceStyle {
        // Read both tracked properties first so Observation records the dependency even on a hit.
        let appearance = self.appearance
        let system = self.system
        if let hit = cache[surface], hit.generation == generation, hit.screen == screen { return hit.style }
        let style = AppearanceResolver.resolve(appearance, surface: surface, system: system, screen: screen)
        cache[surface] = (generation, screen, style)
        return style
    }

    /// For `SpaceTransition` (AppKit): style, duration and easing of a Space change.
    var spaceTransition: SpaceTransitionSpec {
        AppearanceResolver.spaceTransition(appearance, system: system)
    }

    // MARK: - Editing

    func apply(preset: AppearancePresetID) {
        appearance = AppearancePresets.appearance(for: preset)
    }

    /// Back to the default theme (Glass).
    func reset() {
        appearance = .default
    }

    /// Resets one surface to inherit everything.
    func clearOverride(_ surface: AppearanceSurface) {
        appearance.overrides[surface] = nil
    }

    // MARK: - Import / export

    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(appearance.sanitized())
    }

    func export(to url: URL) throws {
        try exportData().write(to: url, options: .atomic)
    }

    /// Replaces the theme with a JSON file. Missing keys fall back to the file's base preset.
    func importTheme(from data: Data) throws {
        do {
            let decoded = try JSONDecoder().decode(Appearance.self, from: data)
            appearance = decoded
            lastError = nil
        } catch {
            lastError = String(localized: "That file is not an AltSpace theme (\(error.localizedDescription)).")
            throw error
        }
    }

    func importTheme(from url: URL) throws {
        try importTheme(from: Data(contentsOf: url))
    }

    // MARK: - Persistence

    private func load(from url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            var decoded = try JSONDecoder().decode(Appearance.self, from: data).sanitized()
            // v2: the first Glass default was too thin to read over a bright desktop, and the
            // scrim alpha was applied twice. Existing files get the corrected translucency once,
            // unless the person had already left the Glass preset.
            // Repair by *value*, not only by version: an earlier build stamped the new version
            // while keeping the old translucency, so the version check alone never fired again.
            let legacyGlass = decoded.basePreset == .glass
                && abs(decoded.translucency.scrimOpacity - 0.22) < 0.001
                && abs(decoded.translucency.panelOpacity - 0.78) < 0.001
            if decoded.version < 5 || legacyGlass {
                if decoded.basePreset == .glass {
                    decoded.translucency = AppearancePresets.glass.translucency
                }
                decoded.version = 5
                appearance = decoded
                scheduleSave()
                return
            }
            appearance = decoded
        } catch {
            // Keep the default; never overwrite a file we could not read until the person edits.
            lastError = String(localized: "appearance.json could not be read; using the default theme.")
            HotkeyLog.write("appearance: load failed \(error)")
        }
    }

    private func scheduleSave() {
        guard fileURL != nil else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// Writes immediately (call on quit if a save may be pending).
    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try exportData().write(to: fileURL, options: .atomic)
        } catch {
            HotkeyLog.write("appearance: save failed \(error)")
        }
    }

    // MARK: - System settings

    private func observeSystem() {
        let refresh: (Notification) -> Void = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let now = SystemAccessibility.current()
                if now != self.system { self.system = now }
            }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main, using: refresh))
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main, using: refresh))
    }
}
