// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation

// MARK: - Looking strings up
//
// AltSpace is written in English and translated through `resources/Localization/*.json`
// (see `tools/l10n.swift`), compiled into `Localizable.strings`/`.stringsdict` in the app bundle.
//
// - SwiftUI literals (`Text("Open")`, `Button("Close")`, `Toggle("…", isOn:)`) are looked up by
//   SwiftUI itself.
// - Text built in code goes through `String(localized: "\(count) windows")`; the catalog key is
//   the format (`"%lld windows"`).
// - A `String` that arrives in a parameter (a component's `title`) goes through `loc(_:)` where
//   it is shown. Names that belong to the person or to other apps (window titles, app names,
//   Space names) are never looked up.

/// The translation of a fixed English string received as a `String` (a component parameter).
/// Unknown keys come back unchanged, so an already-translated or dynamic string is harmless.
func loc(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

// MARK: - Choosing the language

/// The language AltSpace shows, independent of the system's (Settings › General › Language).
/// macOS picks an app's localization once, at launch, from `AppleLanguages` in its own defaults,
/// so a change applies after a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case portuguese = "pt-BR"

    static let defaultsKey = "app.language"

    var id: String { rawValue }

    /// Shown in its own language, as language pickers do.
    var title: String {
        switch self {
        case .system: return String(localized: "System Default")
        case .english: return "English"
        case .portuguese: return "Português (Brasil)"
        }
    }

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    /// The language the running app actually loaded (what the person sees now).
    static var loaded: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// Stores the choice; true when a relaunch is needed to see it.
    @discardableResult
    static func select(_ language: AppLanguage) -> Bool {
        let defaults = UserDefaults.standard
        defaults.set(language.rawValue, forKey: defaultsKey)
        if language == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
        return effectiveCode(for: language) != loaded
    }

    /// The localization `language` resolves to among the ones the app ships.
    static func effectiveCode(for language: AppLanguage) -> String {
        guard language == .system else { return language.rawValue }
        let available = Bundle.main.localizations.filter { $0 != "Base" }
        return Bundle.preferredLocalizations(from: available, forPreferences: Locale.preferredLanguages).first ?? "en"
    }

    /// Quits and opens AltSpace again once this process has exited (one instance at a time).
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\""
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script, path]
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            HotkeyLog.write("language relaunch failed: \(error)")
        }
    }
}
