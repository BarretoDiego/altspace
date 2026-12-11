// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

// Marketing screenshots: `AltSpace --render-screenshots [<dir>] [--only overview,switcher]`.
//
// Renders the real SwiftUI views of each surface on fabricated data (`ScreenshotFixtures`) into
// PNGs for the README and the site. Nothing comes from this Mac: no window list, no capture, no
// wallpaper, no monitor names, no app list. The sample models (`SpacesModel.sampleMode`,
// `Store.inMemory`, `EnvironmentManager.sample…`, in-memory appearance store) read and write
// nothing, and every view is drawn in a borderless window that is never ordered on screen.
//
// The flag coordinates two child processes, one per language (`-AppleLanguages`), so every
// `Text("…")`, `String(localized:)` and `loc()` lookup answers in that language. Portuguese needs
// `pt-BR.lproj` next to the executable (inside a built .app, or copied there by
// `scripts/render-screenshots.sh`); without it only the English set is written.
enum ScreenshotRun {
    static let flag = "--render-screenshots"
    private static let languageFlag = "--screenshot-language"
    private static let onlyFlag = "--only"
    static let languages = ["en", "pt-BR"]

    /// Called from `main.swift` before anything touches the app's shared models.
    @MainActor
    static func main(_ arguments: [String]) -> Int32 {
        NSApp.setActivationPolicy(.prohibited)
        // Overlay scrollers, whatever this Mac's "Show scroll bars" setting is. The argument
        // domain lives only in this process; nothing is written to the defaults.
        var volatile = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        volatile["AppleShowScrollBars"] = "WhenScrolling"
        // Settings › General shows "System Default", not the language picked on this Mac.
        volatile[AppLanguage.defaultsKey] = ""
        UserDefaults.standard.setVolatileDomain(volatile, forName: UserDefaults.argumentDomain)
        let directory = outputDirectory(arguments)
        let only = value(after: onlyFlag, in: arguments).map { Set($0.split(separator: ",").map(String.init)) }
        if let language = value(after: languageFlag, in: arguments) {
            return ScreenshotRenderer.renderAll(language: language, to: directory, only: only)
        }
        return coordinate(directory: directory, only: only)
    }

    // MARK: - Coordinator

    private static func coordinate(directory: URL, only: Set<String>?) -> Int32 {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let executable = Bundle.main.executableURL else {
            print("screenshots: no executable URL")
            return 1
        }
        var status: Int32 = 0
        for language in languages {
            if language != "en", !hasLocalization(language) {
                print("screenshots SKIP \(language): no \(language).lproj next to \(executable.path) "
                      + "(a built AltSpace.app has it; scripts/render-screenshots.sh copies it for a swift build binary)")
                continue
            }
            let task = Process()
            task.executableURL = executable
            var arguments = [flag, directory.path, languageFlag, language]
            if let only { arguments += [onlyFlag, only.sorted().joined(separator: ",")] }
            // Highest-priority defaults domain: the child loads exactly this localization.
            arguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "en" ? "en_US" : "pt_BR"]
            task.arguments = arguments
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus != 0 {
                    print("screenshots: \(language) exited \(task.terminationStatus)")
                    status = 1
                }
            } catch {
                print("screenshots: could not start the \(language) renderer: \(error)")
                status = 1
            }
        }
        return status
    }

    static func hasLocalization(_ language: String) -> Bool {
        Bundle.main.path(forResource: language, ofType: "lproj") != nil
    }

    private static func outputDirectory(_ arguments: [String]) -> URL {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard let raw = value(after: flag, in: arguments), !raw.hasPrefix("-") else {
            return cwd.appendingPathComponent("docs/assets/screenshots", isDirectory: true)
        }
        return raw.hasPrefix("/") ? URL(fileURLWithPath: raw, isDirectory: true)
                                  : cwd.appendingPathComponent(raw, isDirectory: true)
    }

    private static func value(after name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.count > index + 1 else { return nil }
        return arguments[index + 1]
    }
}

// MARK: - Offscreen capture

/// Draws a SwiftUI tree in a borderless window that is never ordered in (no `orderFront`, no
/// activation, alpha 0, parked far outside every screen) and caches its display into a bitmap of
/// the requested pixel size.
enum ScreenshotCapture {
    @MainActor
    static func image<V: View>(_ view: V, size: CGSize, scale: CGFloat, dark: Bool, settle: TimeInterval = 0.35) -> CGImage? {
        let root = view
            .frame(width: size.width, height: size.height)
            .environment(\.locale, ScreenshotFixtures.locale)
            .transaction { $0.animation = nil }
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -60_000, y: -60_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.appearance = window.appearance
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        // Several passes: preferences, GeometryReaders and onAppear-driven state settle after the
        // first layout.
        let step = settle / 3
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(step))
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.display()

        let pixels = (width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.width, pixelsHigh: pixels.height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.cgImage
    }

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let tagged = image.copy(colorSpace: srgb) ?? image
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, tagged, nil)
        return CGImageDestinationFinalize(destination)
    }
}

// MARK: - Renderer

enum ScreenshotRenderer {
    struct Shot {
        let name: String
        let size: CGSize
        /// Pixels per point. Full-screen shots use 2400 / 1440 so they come out 2400 px wide.
        let scale: CGFloat
        let dark: Bool
        let view: @MainActor () -> AnyView
    }

    static let screen = CGSize(width: 1440, height: 900)
    static let fullScreenScale: CGFloat = 2400 / 1440

    @MainActor
    static func renderAll(language: String, to directory: URL, only: Set<String>?) -> Int32 {
        ScreenshotFixtures.prepare(language: language)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suffix = language == "en" ? "" : "-\(language)"
        var failures: [String] = []
        for shot in ScreenshotScenes.all() where only == nil || only!.contains(shot.name) {
            ScreenshotScenes.willRender(shot.name)
            let url = directory.appendingPathComponent("\(shot.name)\(suffix).png")
            guard let image = ScreenshotCapture.image(shot.view(), size: shot.size, scale: shot.scale, dark: shot.dark),
                  ScreenshotCapture.writePNG(image, to: url)
            else {
                failures.append(shot.name)
                print("FAIL \(url.lastPathComponent)")
                continue
            }
            print("wrote \(url.path) \(image.width)x\(image.height)")
        }
        for note in ScreenshotScenes.notes { print("note: \(note)") }
        ScreenshotEnvironments.cleanUp()
        return failures.isEmpty ? 0 : 1
    }
}
