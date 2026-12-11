// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The Launchpad over a fixed catalog of Apple's built-in apps. Each app is named by a fixed path
/// under /System; nothing lists a folder, so no app the person installed can appear.
enum ScreenshotLaunchpad {
    private struct Entry {
        let path: String
        let english: String
        let portuguese: String
        let category: String

        var name: String { ScreenshotFixtures.t(english, portuguese) }
        var bundleID: String { "fixture.launchpad." + english.lowercased().replacingOccurrences(of: " ", with: "-") }
    }

    private static func system(_ file: String, _ en: String, _ pt: String, _ category: String) -> Entry {
        Entry(path: "/System/Applications/\(file).app", english: en, portuguese: pt, category: category)
    }

    private static func utility(_ file: String, _ en: String, _ pt: String, _ category: String = "utilities") -> Entry {
        Entry(path: "/System/Applications/Utilities/\(file).app", english: en, portuguese: pt, category: category)
    }

    /// The order of the pages in the Manual arrangement (like a freshly set up Mac). The
    /// categories are chosen for the Category arrangement: a handful of well-filled sections.
    private static let entries: [Entry] = [
        Entry(path: ScreenshotFixtures.App.safari.path, english: "Safari", portuguese: "Safari", category: "productivity"),
        system("Mail", "Mail", "Mail", "productivity"),
        system("Messages", "Messages", "Mensagens", "social-networking"),
        system("Maps", "Maps", "Mapas", "lifestyle"),
        system("Photos", "Photos", "Fotos", "graphics-design"),
        system("FaceTime", "FaceTime", "FaceTime", "social-networking"),
        system("Calendar", "Calendar", "Calendário", "productivity"),
        system("Contacts", "Contacts", "Contatos", "productivity"),
        system("Reminders", "Reminders", "Lembretes", "productivity"),
        system("Notes", "Notes", "Notas", "productivity"),
        system("Freeform", "Freeform", "Freeform", "graphics-design"),
        system("Music", "Music", "Música", "entertainment"),
        system("Podcasts", "Podcasts", "Podcasts", "entertainment"),
        system("TV", "TV", "TV", "entertainment"),
        system("News", "News", "News", "entertainment"),
        system("Books", "Books", "Livros", "entertainment"),
        system("App Store", "App Store", "App Store", "utilities"),
        system("Weather", "Weather", "Tempo", "lifestyle"),
        system("Stocks", "Stocks", "Bolsa", "lifestyle"),
        system("Home", "Home", "Casa", "lifestyle"),
        system("Journal", "Journal", "Diário", "productivity"),
        system("Clock", "Clock", "Relógio", "lifestyle"),
        system("Calculator", "Calculator", "Calculadora", "utilities"),
        system("Shortcuts", "Shortcuts", "Atalhos", "productivity"),
        system("Passwords", "Passwords", "Senhas", "utilities"),
        system("FindMy", "Find My", "Buscar", "lifestyle"),
        system("Phone", "Phone", "Telefone", "social-networking"),
        system("iPhone Mirroring", "iPhone Mirroring", "Espelhamento do iPhone", "utilities"),
        system("Preview", "Preview", "Pré-Visualização", "graphics-design"),
        system("TextEdit", "TextEdit", "TextEdit", "productivity"),
        system("Photo Booth", "Photo Booth", "Photo Booth", "entertainment"),
        system("Image Playground", "Image Playground", "Image Playground", "graphics-design"),
        system("QuickTime Player", "QuickTime Player", "QuickTime Player", "entertainment"),
        system("VoiceMemos", "Voice Memos", "Gravador", "entertainment"),
        system("Chess", "Chess", "Xadrez", "entertainment"),
        system("Games", "Games", "Jogos", "entertainment"),
        system("Dictionary", "Dictionary", "Dicionário", "productivity"),
        system("Tips", "Tips", "Dicas", "utilities"),
        system("Font Book", "Font Book", "Catálogo de Fontes", "graphics-design"),
        system("Stickies", "Stickies", "Notas Autoadesivas", "productivity"),
        system("System Settings", "System Settings", "Ajustes do Sistema", "utilities"),
        system("Image Capture", "Image Capture", "Captura de Imagem", "graphics-design"),
        system("Automator", "Automator", "Automator", "utilities"),
        system("Time Machine", "Time Machine", "Time Machine", "utilities"),
        system("Mission Control", "Mission Control", "Mission Control", "utilities"),
        system("Siri", "Siri", "Siri", "utilities"),
        utility("Screen Sharing", "Screen Sharing", "Compartilhamento de Tela"),
        utility("Magnifier", "Magnifier", "Lupa"),
        utility("Migration Assistant", "Migration Assistant", "Assistente de Migração"),
        utility("Audio MIDI Setup", "Audio MIDI Setup", "Configuração de Áudio e MIDI"),
        utility("Print Center", "Print Center", "Central de Impressão"),
        utility("Bluetooth File Exchange", "Bluetooth File Exchange", "Troca de Arquivos Bluetooth"),
        utility("AirPort Utility", "AirPort Utility", "Utilitário AirPort"),
        utility("VoiceOver Utility", "VoiceOver Utility", "Utilitário VoiceOver"),
    ]

    /// The "Utilities" folder of the Manual arrangement.
    private static let utilities: [Entry] = [
        utility("Activity Monitor", "Activity Monitor", "Monitor de Atividade"),
        utility("Disk Utility", "Disk Utility", "Utilitário de Disco"),
        utility("Terminal", "Terminal", "Terminal", "utilities"),
        utility("Console", "Console", "Console", "utilities"),
        utility("Screenshot", "Screenshot", "Captura de Tela"),
        utility("Script Editor", "Script Editor", "Editor de Script", "utilities"),
        utility("System Information", "System Information", "Informações do Sistema"),
        utility("Digital Color Meter", "Digital Color Meter", "Medidor de Cor Digital", "graphics-design"),
        utility("ColorSync Utility", "ColorSync Utility", "Utilitário ColorSync", "graphics-design"),
        utility("Grapher", "Grapher", "Grapher", "utilities"),
    ]

    @MainActor
    static func view(grouped: Bool) -> some View {
        let model = makeModel(grouped: grouped)
        let actions = LaunchpadActions(open: { _, _ in }, close: {}, openSettings: {})
        return ZStack {
            ScreenshotWallpaper()
            LaunchpadView(model: model, actions: actions, animatesEntrance: false)
        }
        .appearanceScope(.overview, screen: ScreenshotScenes.screen)
        .environment(\.appearance, ScreenshotScenes.store)
        .environment(\.appearanceHostFrosts, true)
    }

    @MainActor
    private static func makeModel(grouped: Bool) -> LaunchpadModel {
        let present = (entries + utilities).filter { FileManager.default.fileExists(atPath: $0.path) }
        let missing = (entries + utilities).count - present.count
        if missing > 0 { ScreenshotScenes.notes.append("launchpad: \(missing) built-in app(s) not on this Mac, skipped") }
        let apps = present.map {
            LaunchpadApp(bundleID: $0.bundleID, name: $0.name, url: URL(fileURLWithPath: $0.path), isAgent: false,
                         category: "public.app-category." + $0.category)
        }
        let ids = Set(apps.map(\.bundleID))
        var items = entries.map(\.bundleID).filter(ids.contains).map(LaunchpadItem.app)
        let folder = utilities.map(\.bundleID).filter(ids.contains)
        if !folder.isEmpty {
            // Right after the first row, where people usually keep it.
            items.insert(.folder(name: ScreenshotFixtures.t("Utilities", "Utilitários"), children: folder,
                                 id: "fixture-folder-utilities"), at: min(7, items.count))
        }
        preloadIcons(apps)
        return LaunchpadModel(sample: apps, items: items, arrangement: grouped ? .category : .manual)
    }

    /// Rasterises every icon before the first frame: the grid otherwise fills in asynchronously.
    @MainActor
    private static func preloadIcons(_ apps: [LaunchpadApp]) {
        let missing = apps.filter { LaunchpadIcons.cached($0.bundleID) == nil }
        guard !missing.isEmpty else { return }
        var done = false
        // Larger than any cell asks for, so the model's own preload finds everything cached.
        LaunchpadIcons.preload(missing, pixels: 512) {
            if missing.allSatisfy({ LaunchpadIcons.cached($0.bundleID) != nil }) { done = true }
        }
        let deadline = Date().addingTimeInterval(20)
        while !done, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }
}
