// SPDX-License-Identifier: GPL-3.0-or-later
//
// Renders the background of the AltSpace disk image (the Finder window you drag the app out of).
// CoreGraphics + CoreText only, no randomness, so the output is reproducible:
//   swift tools/make-dmg-background.swift [output-dir]      (default: resources/dmg)
// Writes, for a 640×400 pt window:
//   background.png / background@2x.png                       release that is not notarized
//   background-notarized.png / background-notarized@2x.png    notarized release (no Gatekeeper hint)
//
// tools/make-dmg.sh places the app icon at (160, 196) and the Applications link at (480, 196), in
// points from the top-left, at 112 pt; keep `Layout` below in step with it.
//
// Finder draws the icon labels itself, black in light mode and white in dark mode, and a window
// background picture cannot change that. So the band the labels sit on is a mid-tone blue whose
// luminance (about 0.19) gives both black and white text a contrast of roughly 4.5:1; the deep
// navy of the brand stays at the top and bottom, behind the text this image draws itself.
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    color(CGFloat((value >> 16) & 0xFF) / 255, CGFloat((value >> 8) & 0xFF) / 255,
          CGFloat(value & 0xFF) / 255, alpha)
}

func withAlpha(_ c: CGColor, _ alpha: CGFloat) -> CGColor { c.copy(alpha: alpha)! }

func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    let locs = locations ?? colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
    return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}

func roundedPath(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    let r = min(radius, rect.width / 2, rect.height / 2)
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

extension CGContext {
    func fill(_ path: CGPath, _ c: CGColor) {
        addPath(path); setFillColor(c); fillPath()
    }

    func stroke(_ path: CGPath, _ c: CGColor, width: CGFloat) {
        addPath(path); setStrokeColor(c); setLineWidth(width); strokePath()
    }

    /// A soft bloom with a Gaussian-like falloff that reaches exactly zero at `radius`.
    func softGlow(center: CGPoint, radius: CGFloat, _ c: CGColor) {
        let steps = 24
        let stops = (0...steps).map { CGFloat($0) / CGFloat(steps) }
        let colors = stops.map { t -> CGColor in
            withAlpha(c, c.alpha * exp(-4.5 * t * t) * (1 - t * t))
        }
        drawRadialGradient(gradient(colors, stops), startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius, options: [])
    }
}

// MARK: - Text (y-down canvas)

struct TextLine {
    let line: CTLine
    let width: CGFloat

    init(_ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor, tracking: CGFloat = 0) {
        let font = NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): tracking * size,
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - tracking * size
    }

    func draw(_ ctx: CGContext, centerX: CGFloat, baseline y: CGFloat) {
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: (centerX - width / 2).rounded(), y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Layout (points, y down; mirrored in tools/make-dmg.sh)

enum Layout {
    static let size = CGSize(width: 640, height: 400)
    static let app = CGPoint(x: 160, y: 196)
    static let applications = CGPoint(x: 480, y: 196)
    static let iconSize: CGFloat = 112
}

let navyTop = hex(0x141B33)
let stage = hex(0x5470C4)        // relative luminance ≈ 0.19: black and white labels both read
let navyBottom = hex(0x1A2045)
let accentLight = hex(0x9CC0FF)

/// The brand's four-card glyph (the app icon's motif), as a faint outline.
func drawCardsGlyph(_ ctx: CGContext, center: CGPoint, side: CGFloat, alpha: CGFloat) {
    let gap = side * 0.1
    let card = (side - gap) / 2
    for row in 0..<2 {
        for col in 0..<2 {
            let rect = CGRect(x: center.x - side / 2 + CGFloat(col) * (card + gap),
                              y: center.y - side / 2 + CGFloat(row) * (card + gap), width: card, height: card)
            let highlighted = row == 1 && col == 1
            ctx.fill(roundedPath(rect, card * 0.22), color(1, 1, 1, alpha * (highlighted ? 1.6 : 0.6)))
            ctx.stroke(roundedPath(rect.insetBy(dx: 0.5, dy: 0.5), card * 0.22),
                       color(1, 1, 1, alpha * 1.4), width: 1)
        }
    }
}

/// A frosted plate behind an icon and its label, so both slots read as places.
func drawSlot(_ ctx: CGContext, center: CGPoint, dashed: Bool) {
    let rect = CGRect(x: center.x - 84, y: center.y - 76, width: 168, height: 176)
    let path = roundedPath(rect, 30)
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient([color(1, 1, 1, 0.13), color(1, 1, 1, 0.04)]),
                           start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY),
                           options: [])
    ctx.restoreGState()
    ctx.saveGState()
    if dashed { ctx.setLineDash(phase: 0, lengths: [6, 5]) }
    ctx.stroke(roundedPath(rect.insetBy(dx: 0.75, dy: 0.75), 29.25), color(1, 1, 1, dashed ? 0.34 : 0.22), width: 1.5)
    ctx.restoreGState()
}

/// The drag arrow: a tapered shaft of light with a rounded head, between the two slots.
func drawArrow(_ ctx: CGContext, from start: CGFloat, to end: CGFloat, y: CGFloat) {
    let head: CGFloat = 20
    // Glow under the arrow.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14, color: withAlpha(accentLight, 0.75))
    let shaft = CGMutablePath()
    shaft.move(to: CGPoint(x: start, y: y))
    shaft.addLine(to: CGPoint(x: end - head * 0.6, y: y))
    ctx.addPath(shaft)
    ctx.setLineCap(.round)
    ctx.setLineWidth(6)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(1, 1, 1, 0.10), color(1, 1, 1, 0.95)]),
                           start: CGPoint(x: start, y: y), end: CGPoint(x: end, y: y), options: [])
    ctx.restoreGState()

    let tip = CGMutablePath()
    tip.move(to: CGPoint(x: end - head, y: y - head * 0.85))
    tip.addLine(to: CGPoint(x: end, y: y))
    tip.addLine(to: CGPoint(x: end - head, y: y + head * 0.85))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: withAlpha(accentLight, 0.8))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.stroke(tip, color(1, 1, 1, 0.97), width: 6)
    ctx.restoreGState()
}

func render(scale: CGFloat, notarized: Bool, to url: URL) {
    let W = Int(Layout.size.width * scale), H = Int(Layout.size.height * scale)
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no context") }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    // y-down, in points.
    ctx.translateBy(x: 0, y: CGFloat(H))
    ctx.scaleBy(x: scale, y: -scale)
    let w = Layout.size.width, h = Layout.size.height

    // Brand gradient: navy, a luminous blue stage across the icon row, navy again.
    ctx.drawLinearGradient(gradient([navyTop, hex(0x2C3F86), stage, stage, hex(0x3A4F9E), navyBottom],
                                    [0, 0.30, 0.50, 0.76, 0.88, 1]),
                           start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
    // Depth: a cool bloom top-left and a violet one bottom-right, kept off the label band.
    ctx.softGlow(center: CGPoint(x: 70, y: 10), radius: 300, withAlpha(hex(0x6FA0FF), 0.35))
    ctx.softGlow(center: CGPoint(x: w - 40, y: h + 10), radius: 260, withAlpha(hex(0x8B6BE8), 0.35))
    ctx.softGlow(center: CGPoint(x: w / 2, y: Layout.app.y), radius: 260, withAlpha(hex(0x7FA6FF), 0.16))

    // Faint brand motif in the corners.
    drawCardsGlyph(ctx, center: CGPoint(x: 38, y: 36), side: 34, alpha: 0.05)
    drawCardsGlyph(ctx, center: CGPoint(x: w - 38, y: 36), side: 34, alpha: 0.05)

    // Headline.
    let title = TextLine("Drag AltSpace to Applications", size: 22, weight: .semibold,
                         color: color(1, 1, 1, 0.97), tracking: -0.01)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: color(0, 0, 0.1, 0.45))
    title.draw(ctx, centerX: w / 2, baseline: 62)
    ctx.restoreGState()
    let subtitle = TextLine("Spaces, windows and apps — one fluid overview for macOS.", size: 12.5,
                            weight: .regular, color: withAlpha(hex(0xC9D6FF), 0.85))
    subtitle.draw(ctx, centerX: w / 2, baseline: 84)

    drawSlot(ctx, center: Layout.app, dashed: false)
    drawSlot(ctx, center: Layout.applications, dashed: true)
    drawArrow(ctx, from: Layout.app.x + 98, to: Layout.applications.x - 98, y: Layout.app.y)

    // First launch.
    let first = notarized
        ? "Open AltSpace from Applications. It lives in the menu bar."
        : "First launch: Control-click AltSpace in Applications › Open. Not notarized yet."
    let second = notarized
        ? "Then allow Accessibility and Screen Recording in System Settings › Privacy & Security."
        : "macOS 15+: allow it in System Settings › Privacy & Security, then grant Accessibility and Screen Recording."
    TextLine(first, size: 11.5, weight: .medium, color: color(1, 1, 1, 0.92)).draw(ctx, centerX: w / 2, baseline: 330)
    TextLine(second, size: 10.5, weight: .regular, color: withAlpha(hex(0xD5DEFF), 0.78))
        .draw(ctx, centerX: w / 2, baseline: 347)

    guard let image = ctx.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("cannot write \(url.path)") }
    // 72 dpi × scale, so Finder and tiffutil treat @2x as the Retina representation.
    let dpi = 72 * scale
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { fatalError("cannot finalize \(url.path)") }
    print("wrote \(url.path) (\(image.width)×\(image.height))")
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "resources/dmg",
                 isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for notarized in [false, true] {
    let base = notarized ? "background-notarized" : "background"
    render(scale: 1, notarized: notarized, to: outDir.appendingPathComponent("\(base).png"))
    render(scale: 2, notarized: notarized, to: outDir.appendingPathComponent("\(base)@2x.png"))
}
