// SPDX-License-Identifier: GPL-3.0-or-later
//
// Renders the README artwork for AltSpace. Everything is drawn with CoreGraphics + CoreText,
// with no randomness and no screenshots, so the output is reproducible and holds no real data.
//   swift tools/make-banner.swift [output-dir]      (default: docs/assets)
// Writes:
//   banner-dark.png, banner-light.png  3200×960 (@2x of 1600×480), transparent background
//   hero.png                           2400×1350 stylized Spaces overview
//   icon-256.png                       the app icon at 256×256
// The icon is the same drawing as tools/make-icon.swift, parameterized by size.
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

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("no context")
    }
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSmoothing(false)
    ctx.interpolationQuality = .high
    return ctx
}

func writePNG(_ ctx: CGContext, to url: URL) {
    guard let image = ctx.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("cannot write \(url.path)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("cannot finalize \(url.path)") }
    print("wrote \(url.path) (\(image.width)×\(image.height))")
}

func roundedPath(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    let r = min(radius, rect.width / 2, rect.height / 2)
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    let locs = locations ?? colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
    return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}

extension CGContext {
    func fill(_ path: CGPath, _ c: CGColor) {
        addPath(path); setFillColor(c); fillPath()
    }

    func stroke(_ path: CGPath, _ c: CGColor, width: CGFloat) {
        addPath(path); setStrokeColor(c); setLineWidth(width); strokePath()
    }

    /// Strokes just inside the path's edge, the way a 1px glass rim sits on a panel.
    func innerStroke(_ rect: CGRect, radius: CGFloat, _ c: CGColor, width: CGFloat) {
        stroke(roundedPath(rect.insetBy(dx: width / 2, dy: width / 2), radius - width / 2), c, width: width)
    }

    func clipped(to path: CGPath, _ body: () -> Void) {
        saveGState(); addPath(path); clip(); body(); restoreGState()
    }

    func radialGlow(center: CGPoint, radius: CGFloat, _ c: CGColor) {
        drawRadialGradient(gradient([c, withAlpha(c, 0)]), startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius, options: [])
    }

    /// A soft round bloom with a Gaussian-like falloff that reaches exactly zero at `radius`,
    /// so there is no visible rim where the glow ends.
    func softGlow(center: CGPoint, radius: CGFloat, _ c: CGColor) {
        let steps = 24
        let stops = (0...steps).map { CGFloat($0) / CGFloat(steps) }
        let colors = stops.map { t -> CGColor in
            let falloff = exp(-4.5 * t * t) * (1 - t * t) // Gaussian, pinned to 0 at the edge
            return withAlpha(c, c.alpha * falloff)
        }
        drawRadialGradient(gradient(colors, stops), startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius, options: [])
    }
}

// MARK: - Text

func systemFont(_ size: CGFloat, _ weight: NSFont.Weight) -> CTFont {
    NSFont.systemFont(ofSize: size, weight: weight) as CTFont
}

struct TextLine {
    let line: CTLine
    let font: CTFont
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    var capHeight: CGFloat { CTFontGetCapHeight(font) }

    /// `tracking` is in ems, like CSS letter-spacing.
    init(_ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor, tracking: CGFloat = 0) {
        font = systemFont(size, weight)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): tracking * size,
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &a, &d, &l)
        // The kern after the last glyph is trailing air, not width.
        width = CGFloat(w) - tracking * size
        ascent = a
        descent = d
    }

    /// Draws with the baseline at `y`. `flipped` is for y-down canvases.
    func draw(_ ctx: CGContext, x: CGFloat, baseline y: CGFloat, flipped: Bool) {
        ctx.saveGState()
        ctx.textMatrix = flipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - App icon (same drawing as tools/make-icon.swift, at any size, y-up canvas)

func drawIcon(_ ctx: CGContext, origin: CGPoint, size side: CGFloat) {
    let size: CGFloat = 1024
    let k = side / size // shadows live in device space, so they scale by hand
    ctx.saveGState()
    ctx.translateBy(x: origin.x, y: origin.y)
    ctx.scaleBy(x: k, y: k)

    let margin: CGFloat = 72
    let body = CGRect(x: margin, y: margin, width: size - margin * 2, height: size - margin * 2)
    let radius: CGFloat = body.width * 0.225

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * k), blur: 46 * k, color: color(0, 0, 0, 0.55))
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(color(0.05, 0.06, 0.10))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0.13, 0.17, 0.28), color(0.045, 0.055, 0.095)]),
                           start: CGPoint(x: body.minX, y: body.maxY),
                           end: CGPoint(x: body.maxX, y: body.minY), options: [])
    let glowCenter = CGPoint(x: body.minX + body.width * 0.28, y: body.maxY - body.height * 0.18)
    ctx.drawRadialGradient(gradient([color(0.55, 0.72, 1.0, 0.20), color(0.55, 0.72, 1.0, 0)]),
                           startCenter: glowCenter, startRadius: 0,
                           endCenter: glowCenter, endRadius: body.width * 0.85, options: [])
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5),
                       cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setStrokeColor(color(1, 1, 1, 0.14))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    let inner = body.insetBy(dx: body.width * 0.115, dy: body.height * 0.135)
    let gap: CGFloat = body.width * 0.045
    let cardW = (inner.width - gap) / 2
    let cardH = (inner.height - gap) / 2
    let cardRadius: CGFloat = body.width * 0.052

    for row in 0..<2 {
        for col in 0..<2 {
            let rect = CGRect(x: inner.minX + CGFloat(col) * (cardW + gap),
                              y: inner.maxY - CGFloat(row + 1) * cardH - CGFloat(row) * gap,
                              width: cardW, height: cardH)
            let highlighted = row == 1 && col == 1
            let path = CGPath(roundedRect: rect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

            if highlighted {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 40 * k, color: color(0.36, 0.62, 1.0, 0.85))
                ctx.addPath(path)
                ctx.setFillColor(color(0.24, 0.45, 0.85, 0.55))
                ctx.fillPath()
                ctx.restoreGState()
            }

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let cardGradient = highlighted
                ? gradient([color(0.42, 0.66, 1.0, 0.42), color(0.16, 0.30, 0.62, 0.30)])
                : gradient([color(1, 1, 1, 0.17), color(1, 1, 1, 0.05)])
            ctx.drawLinearGradient(cardGradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                                   end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
            let barInset = rect.width * 0.14
            let barHeight = rect.height * 0.085
            for (index, y) in [rect.maxY - rect.height * 0.30, rect.maxY - rect.height * 0.52].enumerated() {
                let widthFactor = index == 0 ? 0.72 : 0.50
                let bar = CGRect(x: rect.minX + barInset, y: y,
                                 width: (rect.width - barInset * 2) * widthFactor, height: barHeight)
                ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2,
                                   transform: nil))
                ctx.setFillColor(color(1, 1, 1, highlighted ? 0.55 : 0.30))
                ctx.fillPath()
            }
            ctx.restoreGState()

            ctx.addPath(path)
            ctx.setStrokeColor(color(1, 1, 1, highlighted ? 0.45 : 0.16))
            ctx.setLineWidth(2.5)
            ctx.strokePath()
        }
    }
    ctx.restoreGState()
}

// MARK: - Banner

struct BannerTheme {
    let name: String
    let wordmark: CGColor
    let tagline: CGColor
    let glow: CGColor
}

func renderBanner(_ theme: BannerTheme, to url: URL) {
    let W = 3200, H = 960
    let ctx = makeContext(W, H)
    let iconSide: CGFloat = 640
    let gap: CGFloat = 88

    let wordmark = TextLine("AltSpace", size: 236, weight: .bold, color: theme.wordmark, tracking: -0.028)
    let tagline = TextLine("Spaces, windows and apps — one fluid overview for macOS.",
                           size: 60, weight: .regular, color: theme.tagline, tracking: -0.004)
    let textWidth = max(wordmark.width, tagline.width)
    // The icon canvas carries a 72/1024 margin; measure the group from the visible squircle.
    let iconMargin = iconSide * 72 / 1024
    let groupWidth = iconSide - iconMargin * 2 + gap + textWidth
    let left = (CGFloat(W) - groupWidth) / 2 - iconMargin
    let iconOrigin = CGPoint(x: left, y: (CGFloat(H) - iconSide) / 2 + 6)
    let iconCenter = CGPoint(x: iconOrigin.x + iconSide / 2, y: iconOrigin.y + iconSide / 2)

    // One small, quiet bloom behind the icon only; it fades to zero well inside the canvas.
    ctx.softGlow(center: iconCenter, radius: 380, theme.glow)

    drawIcon(ctx, origin: iconOrigin, size: iconSide)

    // Wordmark and tagline sit as one block centered on the icon's optical middle.
    let textX = iconOrigin.x + iconSide - iconMargin + gap
    let lineGap: CGFloat = 88
    let blockHeight = wordmark.capHeight + lineGap + tagline.capHeight
    let blockBottom = iconCenter.y - blockHeight / 2 + 4
    let tagBaseline = blockBottom
    let wordBaseline = tagBaseline + tagline.capHeight + lineGap
    // Optical side bearing: nudge the cap A left so it aligns with the tagline's S.
    wordmark.draw(ctx, x: textX - 6, baseline: wordBaseline, flipped: false)
    tagline.draw(ctx, x: textX, baseline: tagBaseline, flipped: false)

    writePNG(ctx, to: url)
}

// MARK: - Hero (y-down canvas)

let accent = hex(0x4A7BDB)
let accentLight = hex(0x7AA6FF)

/// Deterministic pseudo-random numbers so content lines vary but never change between runs.
struct Seeded {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> CGFloat {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat((state >> 33) & 0xFFFF) / 65535
    }
    mutating func range(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { lo + (hi - lo) * next() }
}

enum WindowKind { case editor, browser, photos, chat, document, dashboard, notes, music }

struct AppWindow {
    let frame: CGRect // in unit coordinates of the desktop screen (0...1)
    let kind: WindowKind
    let accent: CGColor
    let dark: Bool
}

struct Desktop {
    let number: Int
    let wallpaper: [CGColor] // top-left → bottom-right
    let tint: CGColor
    let windows: [AppWindow]
    let dock: [CGColor]
    var current = false
}

let pastel = (
    blue: hex(0x7FA8F5), violet: hex(0xA98BF0), green: hex(0x7DD3A8), amber: hex(0xF2C46D),
    coral: hex(0xF29B85), pink: hex(0xEE93C1), teal: hex(0x6FCFD6), slate: hex(0x9AA8C2)
)

func line(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGColor) {
    ctx.fill(roundedPath(CGRect(x: x, y: y, width: w, height: h), h / 2), c)
}

func drawWindow(_ ctx: CGContext, _ win: AppWindow, in screen: CGRect, seed: UInt64) {
    var rng = Seeded(seed)
    let f = CGRect(x: screen.minX + win.frame.minX * screen.width, y: screen.minY + win.frame.minY * screen.height,
                   width: win.frame.width * screen.width, height: win.frame.height * screen.height).integral
    let radius: CGFloat = 9
    let path = roundedPath(f, radius)
    let bg = win.dark ? hex(0x1B1F2A) : hex(0xE9ECF2)
    let ink = win.dark ? color(1, 1, 1, 0.20) : color(0.10, 0.12, 0.18, 0.16)
    let inkStrong = win.dark ? color(1, 1, 1, 0.34) : color(0.10, 0.12, 0.18, 0.30)
    let panel = win.dark ? hex(0x232837) : hex(0xDCE0E8)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(0, 0, 0, 0.45))
    ctx.fill(path, bg)
    ctx.restoreGState()

    let bar: CGFloat = max(18, min(24, f.height * 0.085))
    ctx.clipped(to: path) {
        // Title bar with traffic lights.
        ctx.fill(CGPath(rect: CGRect(x: f.minX, y: f.minY, width: f.width, height: bar), transform: nil),
                 win.dark ? hex(0x252A38) : hex(0xDDE1E9))
        for (i, c) in [hex(0xFF6B5F), hex(0xFDBC40), hex(0x34C84A)].enumerated() {
            let d: CGFloat = 7
            ctx.fill(CGPath(ellipseIn: CGRect(x: f.minX + 10 + CGFloat(i) * 11, y: f.minY + (bar - d) / 2,
                                              width: d, height: d), transform: nil), withAlpha(c, 0.9))
        }
        line(ctx, f.midX - f.width * 0.09, f.minY + bar / 2 - 2.5, f.width * 0.18, 5, ink)

        let body = CGRect(x: f.minX, y: f.minY + bar, width: f.width, height: f.height - bar)
        let pad: CGFloat = 10
        switch win.kind {
        case .editor:
            let side = body.width * 0.24
            ctx.fill(CGPath(rect: CGRect(x: body.minX, y: body.minY, width: side, height: body.height), transform: nil), panel)
            var y = body.minY + 12
            while y < body.maxY - 10 {
                line(ctx, body.minX + pad, y, rng.range(0.4, 0.8) * (side - pad * 2), 4, ink)
                y += 11
            }
            y = body.minY + 12
            var indent: CGFloat = 0
            let palette = [win.accent, pastel.pink, pastel.green, pastel.amber, inkStrong]
            while y < body.maxY - 10 {
                var x = body.minX + side + pad + indent
                let tokens = Int(rng.range(1, 4.99))
                for t in 0..<tokens {
                    let w = rng.range(12, 46)
                    if x + w > body.maxX - pad { break }
                    line(ctx, x, y, w, 4.5, withAlpha(palette[(t + Int(y)) % palette.count], 0.75))
                    x += w + 5
                }
                indent = max(0, min(36, indent + [0, 12, -12, 0][Int(rng.range(0, 3.99))]))
                y += 11
            }
        case .browser:
            line(ctx, body.minX + pad, body.minY + 8, body.width - pad * 2, 12, panel)
            let hero = CGRect(x: body.minX + pad, y: body.minY + 28, width: body.width - pad * 2, height: body.height * 0.34)
            ctx.clipped(to: roundedPath(hero, 6)) {
                ctx.drawLinearGradient(gradient([withAlpha(win.accent, 0.85), withAlpha(pastel.violet, 0.65)]),
                                       start: CGPoint(x: hero.minX, y: hero.minY),
                                       end: CGPoint(x: hero.maxX, y: hero.maxY), options: [])
            }
            line(ctx, hero.minX + 12, hero.midY - 8, hero.width * 0.4, 7, color(1, 1, 1, 0.85))
            line(ctx, hero.minX + 12, hero.midY + 5, hero.width * 0.26, 5, color(1, 1, 1, 0.55))
            let cols = 3
            let cw = (body.width - pad * 2 - CGFloat(cols - 1) * 8) / CGFloat(cols)
            let top = hero.maxY + 10
            for c in 0..<cols {
                let x = body.minX + pad + CGFloat(c) * (cw + 8)
                let card = CGRect(x: x, y: top, width: cw, height: min(body.maxY - top - 10, body.height * 0.40))
                ctx.fill(roundedPath(card, 5), panel)
                line(ctx, card.minX + 6, card.minY + 8, cw * 0.7, 4.5, inkStrong)
                line(ctx, card.minX + 6, card.minY + 18, cw * 0.5, 4, ink)
                line(ctx, card.minX + 6, card.minY + 27, cw * 0.6, 4, ink)
            }
        case .photos:
            let colors = [pastel.coral, pastel.amber, pastel.teal, pastel.violet, pastel.green, pastel.blue, pastel.pink, pastel.slate]
            let cols = 4, rows = 3
            let g: CGFloat = 5
            let cw = (body.width - pad * 2 - CGFloat(cols - 1) * g) / CGFloat(cols)
            let ch = (body.height - pad * 2 - CGFloat(rows - 1) * g) / CGFloat(rows)
            for r in 0..<rows {
                for c in 0..<cols {
                    let cell = CGRect(x: body.minX + pad + CGFloat(c) * (cw + g), y: body.minY + pad + CGFloat(r) * (ch + g),
                                      width: cw, height: ch)
                    let a = colors[(r * cols + c) % colors.count], b = colors[(r * cols + c + 3) % colors.count]
                    ctx.clipped(to: roundedPath(cell, 4)) {
                        ctx.drawLinearGradient(gradient([withAlpha(a, 0.9), withAlpha(b, 0.7)]),
                                               start: CGPoint(x: cell.minX, y: cell.minY),
                                               end: CGPoint(x: cell.maxX, y: cell.maxY), options: [])
                    }
                }
            }
        case .chat:
            let side = body.width * 0.30
            ctx.fill(CGPath(rect: CGRect(x: body.minX, y: body.minY, width: side, height: body.height), transform: nil), panel)
            var y = body.minY + 10
            var i = 0
            while y + 22 < body.maxY {
                let avatar = [pastel.coral, pastel.teal, pastel.violet, pastel.amber, pastel.green][i % 5]
                ctx.fill(CGPath(ellipseIn: CGRect(x: body.minX + 8, y: y, width: 16, height: 16), transform: nil), withAlpha(avatar, 0.85))
                line(ctx, body.minX + 30, y + 2, (side - 40) * rng.range(0.5, 0.9), 4.5, inkStrong)
                line(ctx, body.minX + 30, y + 10, (side - 40) * rng.range(0.4, 0.8), 4, ink)
                y += 26; i += 1
            }
            var by = body.minY + 12
            var mine = false
            while by + 22 < body.maxY - 26 {
                let w = (body.width - side) * rng.range(0.32, 0.58)
                let h: CGFloat = rng.next() > 0.5 ? 26 : 18
                let x = mine ? body.maxX - pad - w : body.minX + side + pad
                ctx.fill(roundedPath(CGRect(x: x, y: by, width: w, height: h), 9),
                         mine ? withAlpha(win.accent, 0.9) : panel)
                by += h + 8; mine.toggle()
            }
            ctx.fill(roundedPath(CGRect(x: body.minX + side + pad, y: body.maxY - 24, width: body.width - side - pad * 2, height: 16), 8), panel)
        case .document:
            let page = CGRect(x: body.minX + body.width * 0.18, y: body.minY + 10, width: body.width * 0.64, height: body.height - 10)
            ctx.fill(CGPath(rect: page, transform: nil), win.dark ? hex(0x222736) : hex(0xF6F7FA))
            line(ctx, page.minX + 14, page.minY + 16, page.width * 0.55, 8, inkStrong)
            var y = page.minY + 36
            while y < page.maxY - 8 {
                let w = rng.next() > 0.82 ? page.width * 0.4 : page.width - 28
                line(ctx, page.minX + 14, y, w, 4, ink)
                y += rng.next() > 0.85 ? 17 : 9
            }
        case .dashboard:
            let side = body.width * 0.2
            ctx.fill(CGPath(rect: CGRect(x: body.minX, y: body.minY, width: side, height: body.height), transform: nil), panel)
            for i in 0..<6 {
                line(ctx, body.minX + pad, body.minY + 12 + CGFloat(i) * 14, (side - pad * 2) * (i == 1 ? 0.9 : 0.65), 5,
                     i == 1 ? withAlpha(win.accent, 0.9) : ink)
            }
            let area = CGRect(x: body.minX + side + pad, y: body.minY + pad, width: body.width - side - pad * 2, height: body.height - pad * 2)
            let tileW = (area.width - 16) / 3
            for i in 0..<3 {
                let t = CGRect(x: area.minX + CGFloat(i) * (tileW + 8), y: area.minY, width: tileW, height: 34)
                ctx.fill(roundedPath(t, 5), panel)
                line(ctx, t.minX + 6, t.minY + 7, tileW * 0.4, 4, ink)
                line(ctx, t.minX + 6, t.minY + 17, tileW * 0.6, 8, withAlpha([win.accent, pastel.green, pastel.amber][i], 0.9))
            }
            let chart = CGRect(x: area.minX, y: area.minY + 44, width: area.width, height: area.height - 44)
            ctx.fill(roundedPath(chart, 6), panel)
            let bars = 12
            let bw = (chart.width - 20) / CGFloat(bars) - 4
            for b in 0..<bars {
                let h = (chart.height - 20) * (0.3 + 0.6 * (0.5 + 0.5 * sin(CGFloat(b) * 0.7 + 0.4)))
                let r = CGRect(x: chart.minX + 10 + CGFloat(b) * (bw + 4), y: chart.maxY - 10 - h, width: bw, height: h)
                ctx.fill(roundedPath(r, 2.5), withAlpha(b % 4 == 3 ? pastel.teal : win.accent, 0.85))
            }
        case .notes:
            let side = body.width * 0.34
            ctx.fill(CGPath(rect: CGRect(x: body.minX, y: body.minY, width: side, height: body.height), transform: nil), panel)
            var y = body.minY + 8
            var i = 0
            while y + 26 < body.maxY {
                if i == 0 {
                    ctx.fill(roundedPath(CGRect(x: body.minX + 5, y: y - 3, width: side - 10, height: 28), 5), withAlpha(win.accent, 0.35))
                }
                line(ctx, body.minX + pad, y + 2, (side - pad * 2) * rng.range(0.5, 0.9), 4.5, inkStrong)
                line(ctx, body.minX + pad, y + 12, (side - pad * 2) * rng.range(0.4, 0.8), 4, ink)
                y += 30; i += 1
            }
            line(ctx, body.minX + side + 14, body.minY + 14, (body.width - side) * 0.5, 8, inkStrong)
            var ty = body.minY + 34
            while ty < body.maxY - 8 {
                line(ctx, body.minX + side + 14, ty, (body.width - side - 28) * rng.range(0.6, 1), 4, ink)
                ty += 10
            }
        case .music:
            let art = CGRect(x: body.minX + pad, y: body.minY + pad, width: body.height * 0.55, height: body.height * 0.55)
            ctx.clipped(to: roundedPath(art, 6)) {
                ctx.drawLinearGradient(gradient([pastel.pink, pastel.violet, pastel.blue]),
                                       start: CGPoint(x: art.minX, y: art.minY), end: CGPoint(x: art.maxX, y: art.maxY), options: [])
            }
            line(ctx, art.maxX + 12, art.minY + 8, (body.maxX - art.maxX - 24) * 0.7, 8, inkStrong)
            line(ctx, art.maxX + 12, art.minY + 24, (body.maxX - art.maxX - 24) * 0.45, 5, ink)
            var y = art.maxY + 10
            while y < body.maxY - 8 {
                line(ctx, body.minX + pad, y, body.width * rng.range(0.4, 0.75), 4, ink)
                y += 10
            }
        }
    }
    ctx.innerStroke(f, radius: radius, win.dark ? color(1, 1, 1, 0.10) : color(1, 1, 1, 0.6), width: 1)
}

/// Generic app tile: a gradient squircle with a simple white glyph. No real app is depicted.
func drawAppTile(_ ctx: CGContext, _ rect: CGRect, _ base: CGColor, glyph: Int) {
    let path = roundedPath(rect, rect.width * 0.26)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: color(0, 0, 0, 0.35))
    ctx.fill(path, base)
    ctx.restoreGState()
    ctx.clipped(to: path) {
        ctx.drawLinearGradient(gradient([color(1, 1, 1, 0.28), color(1, 1, 1, 0)]),
                               start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
    }
    let g = rect.insetBy(dx: rect.width * 0.28, dy: rect.height * 0.28)
    let white = color(1, 1, 1, 0.92)
    switch glyph % 5 {
    case 0: ctx.fill(CGPath(ellipseIn: g, transform: nil), white)
    case 1: ctx.fill(roundedPath(g, g.width * 0.22), white)
    case 2:
        let p = CGMutablePath()
        p.move(to: CGPoint(x: g.minX + g.width * 0.15, y: g.minY))
        p.addLine(to: CGPoint(x: g.maxX, y: g.midY))
        p.addLine(to: CGPoint(x: g.minX + g.width * 0.15, y: g.maxY))
        p.closeSubpath()
        ctx.fill(p, white)
    case 3:
        for i in 0..<3 {
            line(ctx, g.minX, g.minY + CGFloat(i) * g.height * 0.38, g.width * (i == 1 ? 0.7 : 1), g.height * 0.22, white)
        }
    default:
        ctx.stroke(CGPath(ellipseIn: g.insetBy(dx: 1.5, dy: 1.5), transform: nil), white, width: 3)
    }
}

/// A small two-rectangles "desktop" glyph, like the label chip icon in the overview.
func drawDesktopGlyph(_ ctx: CGContext, _ rect: CGRect, _ c: CGColor) {
    let back = CGRect(x: rect.minX + rect.width * 0.28, y: rect.minY, width: rect.width * 0.72, height: rect.height * 0.72)
    let front = CGRect(x: rect.minX, y: rect.minY + rect.height * 0.28, width: rect.width * 0.72, height: rect.height * 0.72)
    ctx.stroke(roundedPath(back.insetBy(dx: 1, dy: 1), 3), withAlpha(c, 0.7), width: 2)
    ctx.fill(roundedPath(front, 3.5), c)
}

func drawDisplayGlyph(_ ctx: CGContext, _ rect: CGRect, _ c: CGColor) {
    let screen = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.72)
    ctx.stroke(roundedPath(screen.insetBy(dx: 1, dy: 1), 3), c, width: 2)
    line(ctx, rect.midX - rect.width * 0.22, rect.maxY - 2.5, rect.width * 0.44, 2.5, c)
}

func drawCard(_ ctx: CGContext, _ d: Desktop, frame: CGRect) {
    let radius: CGFloat = 22
    let path = roundedPath(frame, radius)

    // Shadow + glass body tinted by the desktop's wallpaper.
    ctx.saveGState()
    if d.current {
        ctx.setShadow(offset: .zero, blur: 46, color: withAlpha(accentLight, 0.55))
    } else {
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: color(0, 0, 0, 0.45))
    }
    ctx.fill(path, hex(0x151A26, 0.92))
    ctx.restoreGState()
    ctx.clipped(to: path) {
        ctx.drawLinearGradient(gradient([withAlpha(d.tint, 0.30), withAlpha(d.tint, 0.10)]),
                               start: CGPoint(x: frame.minX, y: frame.minY),
                               end: CGPoint(x: frame.maxX, y: frame.maxY), options: [])
        ctx.drawLinearGradient(gradient([color(1, 1, 1, 0.07), color(1, 1, 1, 0)]),
                               start: CGPoint(x: frame.midX, y: frame.minY),
                               end: CGPoint(x: frame.midX, y: frame.minY + 60), options: [])
    }

    // The desktop "screen": its own wallpaper plus abstract windows.
    let screen = CGRect(x: frame.minX + 14, y: frame.minY + 44, width: frame.width - 28, height: frame.height - 58)
    let screenPath = roundedPath(screen, 12)
    ctx.clipped(to: screenPath) {
        ctx.drawLinearGradient(gradient(d.wallpaper), start: CGPoint(x: screen.minX, y: screen.minY),
                               end: CGPoint(x: screen.maxX, y: screen.maxY), options: [])
        ctx.radialGlow(center: CGPoint(x: screen.minX + screen.width * 0.75, y: screen.minY + screen.height * 0.2),
                       radius: screen.width * 0.6, color(1, 1, 1, 0.16))
        // Menu bar strip.
        ctx.fill(CGPath(rect: CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 10), transform: nil),
                 color(0, 0, 0, 0.22))
        for (i, w) in d.windows.enumerated() {
            drawWindow(ctx, w, in: screen.insetBy(dx: 0, dy: 0).offsetBy(dx: 0, dy: 0),
                       seed: UInt64(d.number * 31 + i * 7))
        }
        if d.windows.isEmpty {
            let note = TextLine("No windows", size: 22, weight: .medium, color: color(1, 1, 1, 0.55))
            note.draw(ctx, x: screen.midX - note.width / 2, baseline: screen.midY + note.capHeight / 2 - 6, flipped: true)
        }
    }
    ctx.innerStroke(screen, radius: 12, color(1, 1, 1, 0.10), width: 1)

    // Number, top right.
    let number = TextLine("\(d.number)", size: 24, weight: .semibold, color: color(1, 1, 1, d.current ? 0.95 : 0.62))
    number.draw(ctx, x: frame.maxX - 22 - number.width, baseline: frame.minY + 22 + number.capHeight / 2, flipped: true)

    if d.current {
        let tag = TextLine("CURRENT", size: 17, weight: .bold, color: hex(0xDCE7FF), tracking: 0.08)
        let pill = CGRect(x: frame.minX + 14, y: frame.minY + 9, width: tag.width + 44, height: 26)
        ctx.fill(roundedPath(pill, 8), withAlpha(accent, 0.38))
        ctx.innerStroke(pill, radius: 8, withAlpha(accentLight, 0.55), width: 1)
        ctx.fill(CGPath(ellipseIn: CGRect(x: pill.minX + 11, y: pill.midY - 4.5, width: 9, height: 9), transform: nil), accentLight)
        tag.draw(ctx, x: pill.minX + 28, baseline: pill.midY + tag.capHeight / 2, flipped: true)
    }

    // Label chip, overlapping the bottom-left of the screen.
    let label = TextLine("Desktop \(d.number)", size: 23, weight: .semibold, color: color(1, 1, 1, 0.96))
    let chip = CGRect(x: screen.minX + 10, y: screen.maxY - 46, width: label.width + 62, height: 38)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: color(0, 0, 0, 0.45))
    ctx.fill(roundedPath(chip, 12), hex(0x161B27, 0.86))
    ctx.restoreGState()
    ctx.innerStroke(chip, radius: 12, color(1, 1, 1, 0.14), width: 1)
    drawDesktopGlyph(ctx, CGRect(x: chip.minX + 13, y: chip.midY - 9, width: 20, height: 18),
                     d.current ? accentLight : withAlpha(d.tint, 1))
    label.draw(ctx, x: chip.minX + 44, baseline: chip.midY + label.capHeight / 2, flipped: true)

    // Outline last so it sits above everything.
    if d.current {
        ctx.innerStroke(frame, radius: radius, accentLight, width: 3)
    } else {
        ctx.innerStroke(frame, radius: radius, color(1, 1, 1, 0.12), width: 1.5)
    }

    // Dock strip: the apps on this desktop.
    let tile: CGFloat = 34, spacing: CGFloat = 10
    let dockW = CGFloat(d.dock.count) * tile + CGFloat(d.dock.count - 1) * spacing + 26
    let dock = CGRect(x: frame.midX - dockW / 2, y: frame.maxY + 16, width: dockW, height: tile + 20)
    if !d.dock.isEmpty {
        ctx.fill(roundedPath(dock, 16), color(1, 1, 1, 0.06))
        ctx.innerStroke(dock, radius: 16, color(1, 1, 1, 0.10), width: 1)
        for (i, c) in d.dock.enumerated() {
            let r = CGRect(x: dock.minX + 13 + CGFloat(i) * (tile + spacing), y: dock.minY + 10, width: tile, height: tile)
            drawAppTile(ctx, r, c, glyph: d.number + i * 2)
        }
    }
}

func renderHero(to url: URL) {
    let W: CGFloat = 2400, H: CGFloat = 1350
    let ctx = makeContext(Int(W), Int(H))
    ctx.translateBy(x: 0, y: H)
    ctx.scaleBy(x: 1, y: -1) // y-down from here on

    // Wallpaper: soft out-of-focus color fields under a dark scrim.
    ctx.setFillColor(hex(0x0B0E16)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.radialGlow(center: CGPoint(x: 380, y: 260), radius: 1100, hex(0x2A4A9A, 0.55))
    ctx.radialGlow(center: CGPoint(x: 2050, y: 220), radius: 950, hex(0x5B3A8C, 0.45))
    ctx.radialGlow(center: CGPoint(x: 1700, y: 1250), radius: 1000, hex(0x1F6A78, 0.35))
    ctx.radialGlow(center: CGPoint(x: 500, y: 1300), radius: 800, hex(0x3A2F6E, 0.35))
    ctx.radialGlow(center: CGPoint(x: 1200, y: 700), radius: 900, hex(0x1B2B52, 0.35))
    ctx.setFillColor(hex(0x0A0D15, 0.42)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    let textPrimary = color(1, 1, 1, 0.94)
    let textSecondary = color(0.80, 0.84, 0.92, 0.62)
    let hairline = color(1, 1, 1, 0.08)

    // Top bar.
    let topH: CGFloat = 112
    ctx.setFillColor(color(0.04, 0.05, 0.08, 0.35)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: topH))
    ctx.setFillColor(hairline); ctx.fill(CGRect(x: 0, y: topH - 1, width: W, height: 1.5))
    let title = TextLine("Spaces", size: 48, weight: .bold, color: textPrimary, tracking: -0.01)
    title.draw(ctx, x: 64, baseline: topH / 2 + title.capHeight / 2, flipped: true)

    let search = CGRect(x: W / 2 - 340, y: topH / 2 - 30, width: 680, height: 60)
    ctx.fill(roundedPath(search, 16), color(1, 1, 1, 0.07))
    ctx.innerStroke(search, radius: 16, withAlpha(accentLight, 0.55), width: 1.5)
    let lens = CGRect(x: search.minX + 24, y: search.midY - 12, width: 19, height: 19)
    ctx.stroke(CGPath(ellipseIn: lens, transform: nil), color(1, 1, 1, 0.7), width: 2.6)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: lens.maxX - 2, y: lens.maxY - 2)); ctx.addLine(to: CGPoint(x: lens.maxX + 6, y: lens.maxY + 6))
    ctx.setStrokeColor(color(1, 1, 1, 0.7)); ctx.setLineWidth(2.8); ctx.strokePath()
    let caret = CGRect(x: search.minX + 60, y: search.midY - 15, width: 2.5, height: 30)
    ctx.fill(CGPath(rect: caret, transform: nil), accentLight)
    let placeholder = TextLine("Search Spaces, apps or window titles", size: 25, weight: .regular, color: color(1, 1, 1, 0.42))
    placeholder.draw(ctx, x: search.minX + 70, baseline: search.midY + placeholder.capHeight / 2, flipped: true)

    let displayLabel = TextLine("2 displays", size: 22, weight: .medium, color: textSecondary)
    let pill = CGRect(x: W - 64 - displayLabel.width - 58, y: topH / 2 - 22, width: displayLabel.width + 58, height: 44)
    ctx.fill(roundedPath(pill, 13), color(1, 1, 1, 0.06))
    ctx.innerStroke(pill, radius: 13, color(1, 1, 1, 0.10), width: 1)
    drawDisplayGlyph(ctx, CGRect(x: pill.minX + 16, y: pill.midY - 9, width: 22, height: 19), textSecondary)
    displayLabel.draw(ctx, x: pill.minX + 46, baseline: pill.midY + displayLabel.capHeight / 2, flipped: true)

    // Content.
    let w = { (x: CGFloat, y: CGFloat, ww: CGFloat, hh: CGFloat, k: WindowKind, a: CGColor, dark: Bool) in
        AppWindow(frame: CGRect(x: x, y: y, width: ww, height: hh), kind: k, accent: a, dark: dark)
    }
    var row1 = [
        Desktop(number: 1, wallpaper: [hex(0x3D5FB8), hex(0x1C2A5E), hex(0x111833)], tint: hex(0x6E93F0),
                windows: [w(0.05, 0.13, 0.64, 0.78, .editor, pastel.blue, true),
                          w(0.55, 0.28, 0.40, 0.62, .document, pastel.blue, false)],
                dock: [hex(0x3E78E8), hex(0x2B2F3A), hex(0xE7A33C), hex(0x8E67E6)]),
        Desktop(number: 2, wallpaper: [hex(0xC9864A), hex(0x7A3F2E), hex(0x2A1820)], tint: hex(0xE0A060),
                windows: [w(0.04, 0.14, 0.60, 0.80, .browser, pastel.coral, false),
                          w(0.50, 0.24, 0.46, 0.66, .chat, pastel.amber, true)],
                dock: [hex(0xE96B54), hex(0x47A867), hex(0x3C8BE0)]),
        Desktop(number: 3, wallpaper: [hex(0x3F8F6B), hex(0x1E4A44), hex(0x10231F)], tint: hex(0x5FC39A),
                windows: [w(0.10, 0.14, 0.80, 0.78, .photos, pastel.green, false)],
                dock: [hex(0xF0B53C), hex(0x55B58A)]),
    ]
    row1[0].current = true
    let row2 = [
        Desktop(number: 4, wallpaper: [hex(0x7A55C9), hex(0x3B2670), hex(0x1A1235)], tint: hex(0xA07BEA),
                windows: [w(0.04, 0.14, 0.45, 0.78, .notes, pastel.violet, true),
                          w(0.51, 0.14, 0.45, 0.78, .document, pastel.violet, false)],
                dock: [hex(0xF2C14E), hex(0x7C5CE0), hex(0x2B2F3A)]),
        Desktop(number: 5, wallpaper: [hex(0x2F9AA8), hex(0x18505E), hex(0x0E2430)], tint: hex(0x5CC6D3),
                windows: [w(0.06, 0.13, 0.86, 0.80, .dashboard, pastel.teal, true)],
                dock: [hex(0x2FA6B8), hex(0x3E78E8), hex(0x47A867), hex(0xE96B54), hex(0x8E67E6)]),
        Desktop(number: 6, wallpaper: [hex(0xC9577E), hex(0x6B2A4A), hex(0x24121F)], tint: hex(0xE884A8),
                windows: [w(0.18, 0.16, 0.64, 0.76, .music, pastel.pink, true)],
                dock: [hex(0xEE5A7E)]),
        Desktop(number: 7, wallpaper: [hex(0x55627E), hex(0x2B3248), hex(0x151926)], tint: hex(0x95A3C2),
                windows: [], dock: []),
    ]

    let side: CGFloat = 64
    let gap: CGFloat = 40
    let cardW = (W - side * 2 - gap * 3) / 4
    let cardH = (cardW - 28) * 10 / 16 + 58 // 16:10 screen + chrome

    func sectionHeader(_ y: CGFloat, _ name: String, _ detail: String, _ count: String) {
        drawDisplayGlyph(ctx, CGRect(x: side, y: y - 10, width: 22, height: 19), textSecondary)
        let a = TextLine(name, size: 24, weight: .semibold, color: color(1, 1, 1, 0.82))
        a.draw(ctx, x: side + 34, baseline: y + a.capHeight / 2, flipped: true)
        let b = TextLine(detail, size: 24, weight: .regular, color: textSecondary)
        b.draw(ctx, x: side + 34 + a.width + 18, baseline: y + b.capHeight / 2, flipped: true)
        let c = TextLine(count, size: 22, weight: .medium, color: textSecondary)
        c.draw(ctx, x: W - side - c.width, baseline: y + c.capHeight / 2, flipped: true)
        ctx.setFillColor(hairline); ctx.fill(CGRect(x: side, y: y + 24, width: W - side * 2, height: 1.5))
    }

    var y: CGFloat = topH + 46
    sectionHeader(y, "Display 1", "Built-in Display", "3 Spaces")
    y += 62
    let row1Width = CGFloat(row1.count) * cardW + CGFloat(row1.count - 1) * gap
    for (i, d) in row1.enumerated() {
        drawCard(ctx, d, frame: CGRect(x: (W - row1Width) / 2 + CGFloat(i) * (cardW + gap), y: y, width: cardW, height: cardH))
    }
    y += cardH + 16 + 54 + 46
    sectionHeader(y, "Display 2", "External Display", "4 Spaces")
    y += 62
    for (i, d) in row2.enumerated() {
        drawCard(ctx, d, frame: CGRect(x: side + CGFloat(i) * (cardW + gap), y: y, width: cardW, height: cardH))
    }

    // Bottom hint bar.
    let barTop = H - 92
    ctx.setFillColor(color(0.04, 0.05, 0.08, 0.35)); ctx.fill(CGRect(x: 0, y: barTop, width: W, height: H - barTop))
    ctx.setFillColor(hairline); ctx.fill(CGRect(x: 0, y: barTop, width: W, height: 1.5))
    let mid = barTop + (H - barTop) / 2
    let summary = TextLine("7 Spaces · 9 windows · 2 displays", size: 22, weight: .medium, color: textSecondary)
    summary.draw(ctx, x: side, baseline: mid + summary.capHeight / 2, flipped: true)

    var x = W - side
    for (key, hint) in [("esc", "close"), ("↩", "open"), ("⌥Tab", "hold to browse")] {
        let h = TextLine(hint, size: 22, weight: .regular, color: textSecondary)
        x -= h.width
        h.draw(ctx, x: x, baseline: mid + h.capHeight / 2, flipped: true)
        let k = TextLine(key, size: 20, weight: .semibold, color: color(1, 1, 1, 0.88))
        let capW = max(40, k.width + 24)
        x -= 12 + capW
        let cap = CGRect(x: x, y: mid - 18, width: capW, height: 36)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 0, color: color(0, 0, 0, 0.45))
        ctx.fill(roundedPath(cap, 9), hex(0x2A3040))
        ctx.restoreGState()
        ctx.clipped(to: roundedPath(cap, 9)) {
            ctx.drawLinearGradient(gradient([color(1, 1, 1, 0.10), color(1, 1, 1, 0)]),
                                   start: CGPoint(x: cap.midX, y: cap.minY), end: CGPoint(x: cap.midX, y: cap.maxY), options: [])
        }
        ctx.innerStroke(cap, radius: 9, color(1, 1, 1, 0.14), width: 1)
        k.draw(ctx, x: cap.midX - k.width / 2, baseline: cap.midY + k.capHeight / 2, flipped: true)
        x -= 40
    }

    writePNG(ctx, to: url)
}

// MARK: - Main

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs/assets",
                 isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

renderBanner(BannerTheme(name: "dark",
                         wordmark: hex(0xF5F7FB),
                         tagline: hex(0xA3ADC2),
                         glow: hex(0x4A7BDB, 0.16)),
             to: outDir.appendingPathComponent("banner-dark.png"))
renderBanner(BannerTheme(name: "light",
                         wordmark: hex(0x161A23),
                         tagline: hex(0x5B6475),
                         glow: hex(0x4A7BDB, 0.07)),
             to: outDir.appendingPathComponent("banner-light.png"))
renderHero(to: outDir.appendingPathComponent("hero.png"))

let iconCtx = makeContext(256, 256)
drawIcon(iconCtx, origin: .zero, size: 256)
writePNG(iconCtx, to: outDir.appendingPathComponent("icon-256.png"))
