// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the AltSpace app icon at 1024×1024 and writes it as PNG.
//   swift tools/make-icon.swift out.png
// Design: a dark squircle holding a 2×2 grid of frosted desktop cards; the front card glows
// in the app's accent blue, with two small window bars inside each card.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
let space = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
                          bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("no context")
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

// macOS icons sit inside a rounded square with generous margin.
let margin: CGFloat = 72
let body = CGRect(x: margin, y: margin, width: size - margin * 2, height: size - margin * 2)
let radius: CGFloat = body.width * 0.225

// Soft ambient shadow under the body.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 46,
              color: color(0, 0, 0, 0.55))
ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
ctx.setFillColor(color(0.05, 0.06, 0.10))
ctx.fillPath()
ctx.restoreGState()

// Body gradient: deep navy at the top, charcoal at the bottom.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
ctx.clip()
let gradient = CGGradient(colorsSpace: space,
                          colors: [color(0.13, 0.17, 0.28), color(0.045, 0.055, 0.095)] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.maxY),
                       end: CGPoint(x: body.maxX, y: body.minY), options: [])

// Top-left specular light.
let glow = CGGradient(colorsSpace: space,
                      colors: [color(0.55, 0.72, 1.0, 0.20), color(0.55, 0.72, 1.0, 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: body.minX + body.width * 0.28,
                                                  y: body.maxY - body.height * 0.18),
                       startRadius: 0,
                       endCenter: CGPoint(x: body.minX + body.width * 0.28,
                                          y: body.maxY - body.height * 0.18),
                       endRadius: body.width * 0.85, options: [])
ctx.restoreGState()

// Inner rim, so the body reads as glass and not as a flat rectangle.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5),
                   cornerWidth: radius, cornerHeight: radius, transform: nil))
ctx.setStrokeColor(color(1, 1, 1, 0.14))
ctx.setLineWidth(3)
ctx.strokePath()
ctx.restoreGState()

// MARK: - Cards

struct Card {
    let rect: CGRect
    let highlighted: Bool
}

let inner = body.insetBy(dx: body.width * 0.115, dy: body.height * 0.135)
let gap: CGFloat = body.width * 0.045
let cardW = (inner.width - gap) / 2
let cardH = (inner.height - gap) / 2
let cardRadius: CGFloat = body.width * 0.052

var cards: [Card] = []
for row in 0..<2 {
    for col in 0..<2 {
        let rect = CGRect(x: inner.minX + CGFloat(col) * (cardW + gap),
                          y: inner.maxY - CGFloat(row + 1) * cardH - CGFloat(row) * gap,
                          width: cardW, height: cardH)
        cards.append(Card(rect: rect, highlighted: row == 1 && col == 1))
    }
}

for card in cards {
    let path = CGPath(roundedRect: card.rect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    if card.highlighted {
        // Accent halo behind the front card.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 40, color: color(0.36, 0.62, 1.0, 0.85))
        ctx.addPath(path)
        ctx.setFillColor(color(0.24, 0.45, 0.85, 0.55))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let cardGradient = CGGradient(colorsSpace: space,
                                  colors: card.highlighted
                                      ? [color(0.42, 0.66, 1.0, 0.42), color(0.16, 0.30, 0.62, 0.30)] as CFArray
                                      : [color(1, 1, 1, 0.17), color(1, 1, 1, 0.05)] as CFArray,
                                  locations: [0, 1])!
    ctx.drawLinearGradient(cardGradient,
                           start: CGPoint(x: card.rect.minX, y: card.rect.maxY),
                           end: CGPoint(x: card.rect.maxX, y: card.rect.minY), options: [])

    // Two window bars inside each card: a hint of content, not a picture.
    let barInset = card.rect.width * 0.14
    let barHeight = card.rect.height * 0.085
    for (index, y) in [card.rect.maxY - card.rect.height * 0.30,
                       card.rect.maxY - card.rect.height * 0.52].enumerated() {
        let widthFactor = index == 0 ? 0.72 : 0.50
        let bar = CGRect(x: card.rect.minX + barInset,
                         y: y,
                         width: (card.rect.width - barInset * 2) * widthFactor,
                         height: barHeight)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
        ctx.setFillColor(color(1, 1, 1, card.highlighted ? 0.55 : 0.30))
        ctx.fillPath()
    }
    ctx.restoreGState()

    ctx.addPath(path)
    ctx.setStrokeColor(color(1, 1, 1, card.highlighted ? 0.45 : 0.16))
    ctx.setLineWidth(2.5)
    ctx.strokePath()
}

guard let image = ctx.makeImage() else { fatalError("no image") }
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png")
guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("no destination")
}
CGImageDestinationAddImage(destination, image, nil)
CGImageDestinationFinalize(destination)
print("wrote \(out.path)")
