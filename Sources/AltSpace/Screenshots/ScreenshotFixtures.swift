// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Fabricated data for `--render-screenshots`: Apple's built-in apps (icons read from fixed paths
/// under /System, never from a listing of the person's apps), made-up windows with drawn
/// contents, five named desktops on one "Studio Display". Text that a person would have typed
/// (desktop names, window titles) comes in both languages here; AltSpace's own UI text goes
/// through the normal string catalog.
enum ScreenshotFixtures {
    private(set) static var language = "en"
    static var isPortuguese: Bool { language.hasPrefix("pt") }
    static var locale: Locale { Locale(identifier: isPortuguese ? "pt_BR" : "en_US") }

    /// The sample text for the language being rendered.
    static func t(_ english: String, _ portuguese: String) -> String { isPortuguese ? portuguese : english }

    // MARK: - Apps

    /// pids no process can have (macOS caps them well below this), so nothing resolves to a real app.
    enum App: Int, CaseIterable {
        case safari = 0, notes, calendar, mail, photos, freeform, preview, terminal, textEdit, messages
        case music, maps, reminders, settings, appStore, podcasts, books, weather, facetime, contacts

        var pid: pid_t { pid_t(900_001 + rawValue) }

        var path: String {
            switch self {
            case .safari: return "/System/Cryptexes/App/System/Applications/Safari.app"
            case .terminal: return "/System/Applications/Utilities/Terminal.app"
            default: return "/System/Applications/\(fileName).app"
            }
        }

        private var fileName: String {
            switch self {
            case .safari: return "Safari"
            case .notes: return "Notes"
            case .calendar: return "Calendar"
            case .mail: return "Mail"
            case .photos: return "Photos"
            case .freeform: return "Freeform"
            case .preview: return "Preview"
            case .terminal: return "Terminal"
            case .textEdit: return "TextEdit"
            case .messages: return "Messages"
            case .music: return "Music"
            case .maps: return "Maps"
            case .reminders: return "Reminders"
            case .settings: return "System Settings"
            case .appStore: return "App Store"
            case .podcasts: return "Podcasts"
            case .books: return "Books"
            case .weather: return "Weather"
            case .facetime: return "FaceTime"
            case .contacts: return "Contacts"
            }
        }

        var bundleID: String {
            switch self {
            case .safari: return "com.apple.Safari"
            case .notes: return "com.apple.Notes"
            case .calendar: return "com.apple.iCal"
            case .mail: return "com.apple.mail"
            case .photos: return "com.apple.Photos"
            case .freeform: return "com.apple.freeform"
            case .preview: return "com.apple.Preview"
            case .terminal: return "com.apple.Terminal"
            case .textEdit: return "com.apple.TextEdit"
            case .messages: return "com.apple.MobileSMS"
            case .music: return "com.apple.Music"
            case .maps: return "com.apple.Maps"
            case .reminders: return "com.apple.reminders"
            case .settings: return "com.apple.systempreferences"
            case .appStore: return "com.apple.AppStore"
            case .podcasts: return "com.apple.podcasts"
            case .books: return "com.apple.iBooksX"
            case .weather: return "com.apple.weather"
            case .facetime: return "com.apple.FaceTime"
            case .contacts: return "com.apple.AddressBook"
            }
        }

        /// The name macOS shows for the app in each language.
        var name: String {
            switch self {
            case .safari: return "Safari"
            case .notes: return t("Notes", "Notas")
            case .calendar: return t("Calendar", "Calendário")
            case .mail: return "Mail"
            case .photos: return t("Photos", "Fotos")
            case .freeform: return "Freeform"
            case .preview: return t("Preview", "Pré-Visualização")
            case .terminal: return "Terminal"
            case .textEdit: return "TextEdit"
            case .messages: return t("Messages", "Mensagens")
            case .music: return t("Music", "Música")
            case .maps: return t("Maps", "Mapas")
            case .reminders: return t("Reminders", "Lembretes")
            case .settings: return t("System Settings", "Ajustes do Sistema")
            case .appStore: return "App Store"
            case .podcasts: return "Podcasts"
            case .books: return t("Books", "Livros")
            case .weather: return t("Weather", "Tempo")
            case .facetime: return "FaceTime"
            case .contacts: return t("Contacts", "Contatos")
            }
        }

        var icon: NSImage {
            if let cached = ScreenshotFixtures.iconCache[self] { return cached }
            let image = FileManager.default.fileExists(atPath: path)
                ? NSWorkspace.shared.icon(forFile: path)
                : (NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage())
            image.size = NSSize(width: 256, height: 256)
            ScreenshotFixtures.iconCache[self] = image
            return image
        }
    }

    fileprivate static var iconCache: [App: NSImage] = [:]

    // MARK: - Desktops and windows

    struct Desktop {
        let id: CGSSpaceID
        let name: String
        let symbol: String
        let color: String
    }

    struct Window {
        let id: CGWindowID
        let app: App
        let title: String
        let frame: CGRect
        let desktop: Int
        let art: MockWindowArt.Kind
    }

    static let displayUUID = "FIXTURE-DISPLAY-STUDIO"
    static var displayName: String { "Studio Display" }
    static let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    static let menuBar: CGFloat = 25
    static let dock: CGFloat = 70
    static var visible: CGRect {
        CGRect(x: 0, y: menuBar, width: bounds.width, height: bounds.height - menuBar - dock)
    }

    static var desktops: [Desktop] {
        [
            Desktop(id: 9101, name: t("Work", "Trabalho"), symbol: "briefcase", color: "#5C9EFF"),
            Desktop(id: 9102, name: "Design", symbol: "paintbrush", color: "#DE73B8"),
            Desktop(id: 9103, name: t("Code", "Código"), symbol: "chevron.left.forwardslash.chevron.right", color: "#6BD18F"),
            Desktop(id: 9104, name: t("Chat", "Conversas"), symbol: "bubble.left.and.bubble.right", color: "#FA9940"),
            Desktop(id: 9105, name: t("Personal", "Pessoal"), symbol: "music.note", color: "#9E85FA"),
        ]
    }

    /// Window ids far above anything the WindowServer hands out, so no lookup can hit a real window.
    private static func wid(_ n: Int) -> CGWindowID { CGWindowID(4_000_000_000 + n) }

    /// Front-most first on each desktop.
    static var windows: [Window] {
        [
            Window(id: wid(1), app: .safari, title: t("Safari — Docs", "Safari — Documentação"),
                   frame: CGRect(x: 470, y: 64, width: 900, height: 640), desktop: 0, art: .browser),
            Window(id: wid(2), app: .notes, title: t("Notes — Project plan", "Notas — Plano do projeto"),
                   frame: CGRect(x: 60, y: 100, width: 560, height: 520), desktop: 0, art: .notes),
            Window(id: wid(3), app: .calendar, title: t("Calendar — December", "Calendário — Dezembro"),
                   frame: CGRect(x: 230, y: 410, width: 640, height: 400), desktop: 0, art: .calendar),
            Window(id: wid(4), app: .mail, title: t("Mail — Inbox", "Mail — Caixa de Entrada"),
                   frame: CGRect(x: 780, y: 380, width: 620, height: 430), desktop: 0, art: .mail),

            Window(id: wid(5), app: .photos, title: t("Photos — Library", "Fotos — Fototeca"),
                   frame: CGRect(x: 70, y: 70, width: 760, height: 560), desktop: 1, art: .photos),
            Window(id: wid(6), app: .freeform, title: t("Freeform — Moodboard", "Freeform — Painel de ideias"),
                   frame: CGRect(x: 640, y: 190, width: 740, height: 560), desktop: 1, art: .canvas),
            Window(id: wid(7), app: .preview, title: t("Preview — Poster.pdf", "Pré-Visualização — Cartaz.pdf"),
                   frame: CGRect(x: 330, y: 330, width: 420, height: 480), desktop: 1, art: .document),

            Window(id: wid(8), app: .textEdit, title: "TextEdit — main.swift", // l10n-ignore: fixture window title
                   frame: CGRect(x: 50, y: 60, width: 780, height: 720), desktop: 2, art: .editor),
            Window(id: wid(9), app: .terminal, title: "Terminal — zsh", // l10n-ignore: fixture window title
                   frame: CGRect(x: 760, y: 80, width: 640, height: 400), desktop: 2, art: .terminal),
            Window(id: wid(10), app: .safari, title: "Safari — localhost:3000", // l10n-ignore: fixture window title
                   frame: CGRect(x: 700, y: 410, width: 700, height: 400), desktop: 2, art: .browser),

            Window(id: wid(11), app: .messages, title: t("Messages", "Mensagens"),
                   frame: CGRect(x: 110, y: 80, width: 720, height: 580), desktop: 3, art: .chat),
            Window(id: wid(12), app: .reminders, title: t("Reminders — Today", "Lembretes — Hoje"),
                   frame: CGRect(x: 800, y: 150, width: 540, height: 520), desktop: 3, art: .reminders),

            Window(id: wid(13), app: .music, title: t("Music — Listen Now", "Música — Ouvir Agora"),
                   frame: CGRect(x: 80, y: 64, width: 900, height: 600), desktop: 4, art: .music),
            Window(id: wid(14), app: .maps, title: t("Maps — Lisbon", "Mapas — Lisboa"),
                   frame: CGRect(x: 640, y: 300, width: 740, height: 500), desktop: 4, art: .maps),
            Window(id: wid(15), app: .safari, title: t("Safari — Travel ideas", "Safari — Ideias de viagem"),
                   frame: CGRect(x: 280, y: 380, width: 620, height: 420), desktop: 4, art: .browser),
        ]
    }

    static var currentDesktop: Int { 0 }

    static func spaceRefs() -> [SpaceRef] {
        desktops.enumerated().map { index, desktop in
            SpaceRef(id: desktop.id, index: index + 1, displayUUID: displayUUID, displayName: displayName,
                     isFullscreen: false, localNumber: index + 1, uuid: "fixture-space-\(index + 1)")
        }
    }

    static func windowInfos() -> [WindowInfo] {
        let ids = desktops.map(\.id)
        return windows.map {
            WindowInfo(id: $0.id, pid: $0.app.pid, app: $0.app.name, title: $0.title, frame: $0.frame,
                       spaceIDs: [ids[$0.desktop]])
        }
    }

    static func display() -> DisplaySpaces {
        DisplaySpaces(uuid: displayUUID, name: displayName, currentSpaceID: desktops[currentDesktop].id,
                      spaceIDs: desktops.map(\.id))
    }

    // MARK: - Setup

    /// Puts every shared model the surfaces read into sample mode and fills it. Must run before
    /// anything touches `SpacesModel.shared`, `Store.shared` or `EnvironmentManager.shared`.
    @MainActor
    static func prepare(language: String) {
        self.language = language
        SpacesModel.sampleMode = true
        Store.inMemory = true
        ScreenshotEnvironments.install()

        for app in App.allCases { SwitcherIcons.samples[app.pid] = app.icon }

        let spaces = spaceRefs()
        SpacesModel.shared.loadSample(displays: [display()], spaces: spaces, windows: windowInfos(),
                                      bounds: [displayUUID: bounds], activeDisplay: displayUUID)
        for (space, desktop) in zip(spaces, desktops) {
            Store.shared.rename(space, to: desktop.name)
            Store.shared.setSymbol(space, symbol: desktop.symbol)
            Store.shared.setColor(space, hex: desktop.color)
        }
        for window in windows {
            if let image = MockWindowArt.image(window.art, title: window.title, size: window.frame.size) {
                Thumbnails.shared.inject(image, for: window.id)
            }
        }
    }

    /// A rendered mock window for compositions that place windows on the wallpaper themselves.
    static func art(for window: Window) -> NSImage? {
        MockWindowArt.image(window.art, title: window.title, size: window.frame.size)
            .map { NSImage(cgImage: $0, size: window.frame.size) }
    }
}

// MARK: - Wallpaper

/// The desktop behind every overlay: a soft abstract gradient drawn here, never the person's
/// wallpaper. Deep blue at the top, violet in the middle, a warm glow low on the right.
struct ScreenshotWallpaper: View {
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                LinearGradient(colors: [Color(red: 0.06, green: 0.10, blue: 0.26),
                                        Color(red: 0.22, green: 0.13, blue: 0.40),
                                        Color(red: 0.55, green: 0.22, blue: 0.45)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                blob(Color(red: 0.16, green: 0.55, blue: 0.95), at: CGPoint(x: 0.18, y: 0.22), radius: 0.55, size: size, opacity: 0.55)
                blob(Color(red: 0.98, green: 0.52, blue: 0.36), at: CGPoint(x: 0.86, y: 0.82), radius: 0.6, size: size, opacity: 0.65)
                blob(Color(red: 0.95, green: 0.36, blue: 0.62), at: CGPoint(x: 0.62, y: 0.38), radius: 0.45, size: size, opacity: 0.35)
                blob(Color(red: 0.25, green: 0.85, blue: 0.80), at: CGPoint(x: 0.08, y: 0.95), radius: 0.4, size: size, opacity: 0.30)
                // A wide, soft wave of light across the middle.
                Ellipse()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: size.width * 1.4, height: size.height * 0.35)
                    .rotationEffect(.degrees(-12))
                    .offset(x: size.width * 0.05, y: size.height * 0.08)
                    .blur(radius: size.width * 0.06)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func blob(_ color: Color, at point: CGPoint, radius: CGFloat, size: CGSize, opacity: Double) -> some View {
        let r = max(size.width, size.height) * radius
        return RadialGradient(colors: [color.opacity(opacity), color.opacity(0)], center: .center,
                              startRadius: 0, endRadius: r)
            .frame(width: r * 2, height: r * 2)
            .position(x: size.width * point.x, y: size.height * point.y)
    }
}

/// What the WindowServer's frost would show behind a translucent panel: the wallpaper, blurred,
/// under the dark (or light) material tint.
struct ScreenshotFrost: View {
    var dark = true
    var strength: Double = 0.85

    var body: some View {
        ZStack {
            ScreenshotWallpaper().blur(radius: 60, opaque: true)
            (dark ? Color(red: 0.09, green: 0.09, blue: 0.11) : Color(white: 0.97)).opacity(0.62 * strength)
        }
    }
}

/// A desktop with some mock app windows on it, for shots of small panels (switcher, menu).
struct ScreenshotDesktop: View {
    var windows: [ScreenshotFixtures.Window] = []
    var dimmed: Double = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScreenshotWallpaper()
            ForEach(windows, id: \.id) { window in
                if let image = ScreenshotFixtures.art(for: window) {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: window.frame.width, height: window.frame.height)
                        .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                        .offset(x: window.frame.minX, y: window.frame.minY)
                }
            }
            Color.black.opacity(dimmed)
        }
    }
}
