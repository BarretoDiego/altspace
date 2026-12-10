// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Offscreen evidence for the appearance system, without starting the app: PNGs of the settings
/// preview for every preset (and the accessibility fallbacks), a screen-size matrix, and `report.txt` with the resolved numbers and self-checks.
///
/// Call from a launch flag (`--appearance-snapshots <dir>`) before `NSApplication.run()`; it uses
/// in-memory stores only, so it never reads or writes the person's appearance.json.
enum AppearanceSnapshots {
    struct Result {
        var files: [URL] = []
        var failures: [String] = []
        var passed: Bool { failures.isEmpty }
    }

    /// The screens the matrix covers (points; scale only changes pixels).
    static let screens: [(name: String, screen: AppearanceScreen)] = [
        ("13in-notch-1470x956", AppearanceScreen(size: CGSize(width: 1470, height: 956), backingScale: 2,
                                                  safeArea: EdgeInsets(top: 32, leading: 0, bottom: 0, trailing: 0),
                                                  notchWidth: 185)),
        ("1920x1080", AppearanceScreen(size: CGSize(width: 1920, height: 1080), backingScale: 1)),
        ("5K-2560x1440@2x", AppearanceScreen(size: CGSize(width: 2560, height: 1440), backingScale: 2)),
        ("ultrawide-3440x1440", AppearanceScreen(size: CGSize(width: 3440, height: 1440), backingScale: 1)),
        ("portrait-1080x1920", AppearanceScreen(size: CGSize(width: 1080, height: 1920), backingScale: 1)),
        ("6K-3008x1692@2x", AppearanceScreen(size: CGSize(width: 3008, height: 1692), backingScale: 2)),
    ]

    @MainActor
    @discardableResult
    static func render(to dir: URL) -> Result {
        var result = Result()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var report: [String] = ["AltSpace appearance snapshots", ""]

        // 1. Self-checks: presets round-trip, partial files fall back, clamping works.
        report.append("== Self-checks")
        for (name, ok) in selfChecks() {
            report.append("\(ok ? "PASS" : "FAIL") \(name)")
            if !ok { result.failures.append(name) }
        }
        report.append("")

        // 2. Settings preview stage per preset + accessibility variants.
        var variants: [(String, Appearance, SystemAccessibility)] = AppearancePresetID.allCases.map {
            ("stage-\($0.rawValue)", AppearancePresets.appearance(for: $0), SystemAccessibility.none)
        }
        variants.append(("stage-glass-reduceTransparency", .default,
                         SystemAccessibility(reduceTransparency: true)))
        variants.append(("stage-glass-increaseContrast", .default,
                         SystemAccessibility(increaseContrast: true)))
        var systemLight = SystemAccessibility.none
        systemLight.prefersDark = false
        variants.append(("stage-minimal-systemLight", AppearancePresets.minimal, systemLight))

        report.append("== Resolved tokens (reference 1920x1080)")
        for (name, appearance, system) in variants {
            let overview = AppearanceResolver.resolve(appearance, surface: .overview, system: system, screen: .reference)
            let switcher = AppearanceResolver.resolve(appearance, surface: .switcher, system: system, screen: .reference)
            report.append(describe(name, overview))
            let stage = AppearancePreviewStage(overview: overview, switcher: switcher)
                .frame(width: 640, height: 260)
            write(stage, scale: 2, to: dir.appendingPathComponent("\(name).png"), into: &result)
        }
        report.append("")

        // 3. Screen matrix: Glass and High Contrast on every screen.
        report.append("== Screen matrix (overview surface)")
        for preset in [AppearancePresetID.glass, .highContrast] {
            let appearance = AppearancePresets.appearance(for: preset)
            for (name, screen) in screens {
                let overview = AppearanceResolver.resolve(appearance, surface: .overview, system: .none, screen: screen)
                let switcher = AppearanceResolver.resolve(appearance, surface: .switcher, system: .none, screen: screen)
                report.append(describe("\(preset.rawValue) @ \(name)", overview))
                let scale: CGFloat = screen.size.width > 2000 ? 0.5 : 0.75
                write(AppearanceScreenMock(overview: overview, switcher: switcher), scale: scale,
                      to: dir.appendingPathComponent("screen-\(preset.rawValue)-\(name).png"), into: &result)
            }
        }

        let reportURL = dir.appendingPathComponent("report.txt")
        report.append("")
        report.append(result.failures.isEmpty ? "RESULT: PASS" : "RESULT: FAIL \(result.failures)")
        try? report.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
        result.files.append(reportURL)
        return result
    }

    // MARK: - Checks

    static func selfChecks() -> [(String, Bool)] {
        var checks: [(String, Bool)] = []
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        for preset in AppearancePresetID.allCases {
            let appearance = AppearancePresets.appearance(for: preset)
            // Encode → decode → encode must be stable (hex colours are 8-bit, so compare the JSON).
            let data = try? encoder.encode(appearance)
            let back = data.flatMap { try? decoder.decode(Appearance.self, from: $0) }
            let again = back.flatMap { try? encoder.encode($0) }
            checks.append(("round-trip \(preset.rawValue)", data != nil && data == again
                           && back?.basePreset == appearance.basePreset && back?.size == appearance.size))
        }

        let partial = ##"{"basePreset":"darkSolid","shape":{"cornerScale":0.5},"overrides":{"switcher":{"tint":{"source":"custom","customHex":"#FF0000","strength":0.4}}}}"##
        if let decoded = try? decoder.decode(Appearance.self, from: Data(partial.utf8)) {
            checks.append(("partial file keeps base preset values",
                           decoded.translucency == AppearancePresets.darkSolid.translucency))
            checks.append(("partial group keeps other keys",
                           decoded.shape.cornerScale == 0.5
                               && decoded.shape.borderWidth == AppearancePresets.glass.shape.borderWidth))
            let switcher = AppearanceResolver.resolve(decoded, surface: .switcher, system: .none, screen: .reference)
            let overview = AppearanceResolver.resolve(decoded, surface: .overview, system: .none, screen: .reference)
            checks.append(("override beats global", switcher.tint.source == .custom && overview.tint.source != .custom))
        } else {
            checks.append(("partial file decodes", false))
        }

        var wild = Appearance.default
        wild.translucency.panelOpacity = 7
        wild.size.fontScale = 0.1
        let clean = wild.sanitized()
        checks.append(("clamps out-of-range values",
                       clean.translucency.panelOpacity == 1 && clean.size.fontScale == 0.85))

        let rt = AppearanceResolver.resolve(.default, surface: .overview,
                                            system: SystemAccessibility(reduceTransparency: true), screen: .reference)
        checks.append(("reduce transparency → opaque", rt.isOpaqueFallback && rt.coverage == 1))

        let rm = AppearanceResolver.resolve(.default, surface: .overview,
                                            system: SystemAccessibility(reduceMotion: true), screen: .reference)
        checks.append(("reduce motion → no springs, slide becomes fade",
                       rm.motion.spring() == nil && rm.motion.spaceTransition == .fade))

        // Every preset reaches 3:1 for primary text on the worst wallpaper once its plate is applied.
        for preset in AppearancePresetID.allCases {
            let style = AppearanceResolver.resolve(AppearancePresets.appearance(for: preset), surface: .overview,
                                                   system: .none, screen: .reference)
            let contrast = style.worstCaseContrast(plate: style.labelPlateOpacity())
            checks.append(("labels ≥ 3:1 with plate, \(preset.rawValue) (\(String(format: "%.2f", contrast)):1)",
                           contrast >= 2.99))
        }

        // Screen-relative sizing stays within bounds and is monotonic.
        let small = AppearanceResolver.resolve(.default, surface: .overview, system: .none,
                                               screen: screens[0].screen)
        let big = AppearanceResolver.resolve(.default, surface: .overview, system: .none, screen: screens[5].screen)
        checks.append(("cards grow with the screen", small.cardWidthRange.lowerBound < big.cardWidthRange.lowerBound))
        checks.append(("readable type floor (caption ≥ 10pt on 13in)", small.type.size(10) >= 10))
        checks.append(("notch inset applied on 13in", small.fullScreenInsets.top > small.inset))
        return checks
    }

    private static func describe(_ name: String, _ style: SurfaceStyle) -> String {
        let plate = style.labelPlateOpacity()
        return String(format: "%@: scheme=%@ coverage=%.2f contrast=%.2f:1 plate=%.2f → %.2f:1 card=%d–%d gap=%d inset=%d+%d body=%.1fpt caption=%.1fpt radius=%d",
                      name, style.isDark ? "dark" : "light", style.coverage, style.worstCaseContrast(), plate,
                      style.worstCaseContrast(plate: plate), Int(style.cardWidthRange.lowerBound),
                      Int(style.cardWidthRange.upperBound), Int(style.gap), Int(style.inset),
                      Int(style.screen.safeArea.top), style.type.size(13), style.type.size(10), Int(style.cardRadius))
    }

    // MARK: - Writing

    @MainActor
    private static func write<V: View>(_ view: V, scale: CGFloat, to url: URL, into result: inout Result) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else {
            result.failures.append("render \(url.lastPathComponent)")
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            result.failures.append("write \(url.lastPathComponent)")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        if CGImageDestinationFinalize(destination) {
            result.files.append(url)
        } else {
            result.failures.append("write \(url.lastPathComponent)")
        }
    }
}
