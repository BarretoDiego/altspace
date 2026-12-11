// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreGraphics

/// Stylised app windows drawn with CoreGraphics for `--render-screenshots`: a title bar with
/// traffic lights and the window title, then generic content for the kind of app (editor lines,
/// a web page, a chat, a photo grid, a terminal…). Nothing here is captured from the screen.
enum MockWindowArt {
    enum Kind {
        case browser, notes, calendar, mail, photos, canvas, document, editor, terminal, chat, reminders, music, maps
    }

    /// Longest side in pixels: crisp on the largest tile any surface draws.
    static let maxPixels: CGFloat = 1500

    static func image(_ kind: Kind, title: String, size: CGSize) -> CGImage? {
        let scale = min(2, maxPixels / max(size.width, size.height))
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        // Top-left origin, points.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }

        let painter = Painter(context: context, size: size)
        painter.draw(kind, title: title)
        return context.makeImage()
    }
}

// MARK: - Painter

private struct Painter {
    let context: CGContext
    let size: CGSize

    var w: CGFloat { size.width }
    var h: CGFloat { size.height }

    static let radius: CGFloat = 11

    func draw(_ kind: MockWindowArt.Kind, title: String) {
        let window = CGRect(origin: .zero, size: size)
        context.saveGState()
        context.addPath(CGPath(roundedRect: window, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil))
        context.clip()

        let dark = kind == .terminal || kind == .music
        fill(window, dark ? rgb(0.12, 0.12, 0.14) : rgb(1, 1, 1))
        let barHeight: CGFloat = kind == .browser ? 0 : 30
        let content = CGRect(x: 0, y: barHeight, width: w, height: h - barHeight)
        switch kind {
        case .browser: browser(title: title)
        case .notes: notes(content, title: title)
        case .calendar: calendar(content)
        case .mail: mail(content)
        case .photos: photos(content)
        case .canvas: canvas(content)
        case .document: document(content)
        case .editor: editor(content)
        case .terminal: terminal(content)
        case .chat: chat(content)
        case .reminders: reminders(content)
        case .music: music(content)
        case .maps: maps(content)
        }
        if kind != .browser { titleBar(title, dark: dark) }
        context.restoreGState()

        // Hairline edge, like a real window's.
        context.setStrokeColor(NSColor.black.withAlphaComponent(dark ? 0.6 : 0.16).cgColor)
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: window.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Self.radius,
                               cornerHeight: Self.radius, transform: nil))
        context.strokePath()
    }

    // MARK: Chrome

    private func titleBar(_ title: String, dark: Bool, height: CGFloat = 30, background: NSColor? = nil) {
        let bar = CGRect(x: 0, y: 0, width: w, height: height)
        fill(bar, background ?? (dark ? rgb(0.20, 0.20, 0.22) : rgb(0.955, 0.955, 0.96)))
        fill(CGRect(x: 0, y: height - 1, width: w, height: 1), dark ? rgb(0, 0, 0, 0.5) : rgb(0, 0, 0, 0.08))
        trafficLights(y: height / 2)
        text(title, in: CGRect(x: 80, y: (height - 16) / 2, width: w - 160, height: 16), size: 12.5,
             weight: .semibold, color: dark ? rgb(0.85, 0.85, 0.87) : rgb(0.30, 0.30, 0.32), align: .center)
    }

    private func trafficLights(y: CGFloat) {
        let colors = [rgb(1.0, 0.37, 0.34), rgb(1.0, 0.74, 0.18), rgb(0.16, 0.79, 0.25)]
        for (i, color) in colors.enumerated() {
            let rect = CGRect(x: 13 + CGFloat(i) * 20, y: y - 6, width: 12, height: 12)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: rect)
        }
    }

    // MARK: Kinds

    private func browser(title: String) {
        // Unified title bar + toolbar with the address field.
        let toolbar = CGRect(x: 0, y: 0, width: w, height: 52)
        fill(toolbar, rgb(0.955, 0.955, 0.96))
        fill(CGRect(x: 0, y: 51, width: w, height: 1), rgb(0, 0, 0, 0.08))
        trafficLights(y: 26)
        for i in 0..<3 { roundRect(CGRect(x: 86 + CGFloat(i) * 24, y: 19, width: 14, height: 14), 3, rgb(0, 0, 0, 0.12)) }
        let field = CGRect(x: w * 0.27, y: 13, width: w * 0.46, height: 26)
        roundRect(field, 8, rgb(0.89, 0.89, 0.91))
        let host = title.contains("localhost") ? "localhost:3000" : (title.contains("Docs") || title.contains("Documenta") ? "docs.example.com" : "travel.example.com")
        text(host, in: field.insetBy(dx: 10, dy: 5), size: 12, weight: .regular, color: rgb(0.35, 0.35, 0.38), align: .center)

        let page = CGRect(x: 0, y: 52, width: w, height: h - 52)
        let accent: NSColor = host.hasPrefix("localhost") ? rgb(0.30, 0.78, 0.55) : (host.hasPrefix("travel") ? rgb(0.98, 0.55, 0.32) : rgb(0.27, 0.48, 0.98))
        // Site header.
        fill(CGRect(x: 0, y: page.minY, width: w, height: 44), rgb(0.985, 0.985, 0.99))
        roundRect(CGRect(x: 28, y: page.minY + 14, width: 18, height: 18), 5, accent)
        bar(x: 54, y: page.minY + 18, width: 90, height: 9, color: rgb(0.2, 0.2, 0.25))
        for i in 0..<4 { bar(x: w - 300 + CGFloat(i) * 66, y: page.minY + 19, width: 46, height: 7, color: rgb(0.6, 0.6, 0.65)) }
        // Hero.
        let hero = CGRect(x: 28, y: page.minY + 60, width: w - 56, height: max(80, page.height * 0.34))
        gradient(hero, radius: 12, accent, accent.blended(withFraction: 0.45, of: rgb(0.62, 0.36, 0.95)) ?? accent)
        bar(x: hero.minX + 28, y: hero.minY + hero.height * 0.32, width: hero.width * 0.42, height: 16, color: rgb(1, 1, 1, 0.95))
        bar(x: hero.minX + 28, y: hero.minY + hero.height * 0.32 + 28, width: hero.width * 0.30, height: 9, color: rgb(1, 1, 1, 0.75))
        roundRect(CGRect(x: hero.minX + 28, y: hero.maxY - 46, width: 104, height: 26), 13, rgb(1, 1, 1, 0.95))
        // Cards.
        let top = hero.maxY + 22
        let cardWidth = (w - 56 - 2 * 18) / 3
        for i in 0..<3 {
            let card = CGRect(x: 28 + CGFloat(i) * (cardWidth + 18), y: top, width: cardWidth, height: max(60, h - top - 22))
            roundRect(card, 10, rgb(0.965, 0.965, 0.975))
            roundRect(CGRect(x: card.minX + 14, y: card.minY + 14, width: 26, height: 26), 7, accent.withAlphaComponent(0.25 + 0.2 * CGFloat(i)))
            bar(x: card.minX + 14, y: card.minY + 52, width: card.width * 0.6, height: 9, color: rgb(0.25, 0.25, 0.3))
            lines(x: card.minX + 14, y: card.minY + 72, width: card.width - 28, count: 3, until: card.maxY - 10)
        }
    }

    private func notes(_ content: CGRect, title: String) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.32, height: content.height)
        fill(sidebar, rgb(0.975, 0.965, 0.93))
        fill(CGRect(x: sidebar.maxX, y: content.minY, width: 1, height: content.height), rgb(0, 0, 0, 0.07))
        var y = content.minY + 16
        for i in 0..<7 where y < content.maxY - 40 {
            let row = CGRect(x: 10, y: y, width: sidebar.width - 20, height: 52)
            if i == 0 { roundRect(row, 8, rgb(1.0, 0.83, 0.25, 0.55)) }
            bar(x: row.minX + 12, y: row.minY + 12, width: row.width * 0.62, height: 8, color: rgb(0.2, 0.2, 0.2))
            bar(x: row.minX + 12, y: row.minY + 30, width: row.width * 0.80, height: 6, color: rgb(0.62, 0.62, 0.62))
            y += 60
        }
        let x = sidebar.maxX + 30
        let heading = title.components(separatedBy: " — ").last ?? title
        text(heading, in: CGRect(x: x, y: content.minY + 24, width: w - x - 24, height: 30), size: 22, weight: .bold, color: rgb(0.12, 0.12, 0.14))
        var line = content.minY + 76
        var index = 0
        while line < content.maxY - 24 {
            let checklist = index % 5 >= 2 && index % 5 <= 3
            if checklist {
                context.setStrokeColor(rgb(0.95, 0.65, 0.1).cgColor)
                context.setLineWidth(1.6)
                context.strokeEllipse(in: CGRect(x: x, y: line - 3, width: 13, height: 13))
            }
            let start = checklist ? x + 22 : x
            bar(x: start, y: line, width: (w - start - 30) * [0.92, 0.78, 0.6, 0.7, 0.85][index % 5], height: 7, color: rgb(0.45, 0.45, 0.47))
            line += index % 5 == 4 ? 34 : 22
            index += 1
        }
    }

    private func calendar(_ content: CGRect) {
        let header = CGRect(x: 0, y: content.minY, width: w, height: 44)
        let month = ScreenshotFixtures.t("December 2026", "Dezembro de 2026")
        text(month, in: CGRect(x: 18, y: header.minY + 10, width: w * 0.5, height: 26), size: 19, weight: .bold, color: rgb(0.12, 0.12, 0.14))
        roundRect(CGRect(x: w - 170, y: header.minY + 12, width: 150, height: 22), 6, rgb(0.92, 0.92, 0.94))
        let days = ScreenshotFixtures.isPortuguese ? ["Dom", "Seg", "Ter", "Qua", "Qui", "Sex", "Sáb"] : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let gridTop = header.maxY + 22
        let column = w / 7
        for (i, day) in days.enumerated() {
            text(day, in: CGRect(x: CGFloat(i) * column, y: header.maxY + 2, width: column - 8, height: 16), size: 11, weight: .medium, color: rgb(0.5, 0.5, 0.52), align: .right)
        }
        let rows = 5
        let rowHeight = (content.maxY - gridTop) / CGFloat(rows)
        let events: [(Int, Int, NSColor)] = [(0, 2, rgb(0.27, 0.55, 0.98)), (1, 4, rgb(0.98, 0.55, 0.25)), (2, 1, rgb(0.55, 0.40, 0.95)),
                                             (2, 3, rgb(0.27, 0.75, 0.55)), (3, 5, rgb(0.95, 0.36, 0.55)), (1, 1, rgb(0.27, 0.55, 0.98)),
                                             (4, 2, rgb(0.27, 0.75, 0.55)), (3, 3, rgb(0.98, 0.55, 0.25))]
        for r in 0...rows {
            fill(CGRect(x: 0, y: gridTop + CGFloat(r) * rowHeight, width: w, height: 1), rgb(0, 0, 0, 0.08))
        }
        for c in 1..<7 { fill(CGRect(x: CGFloat(c) * column, y: gridTop, width: 1, height: content.maxY - gridTop), rgb(0, 0, 0, 0.06)) }
        for r in 0..<rows {
            for c in 0..<7 {
                let number = r * 7 + c - 1
                guard number >= 1, number <= 31 else { continue }
                let cell = CGRect(x: CGFloat(c) * column, y: gridTop + CGFloat(r) * rowHeight, width: column, height: rowHeight)
                if number == 10 {
                    context.setFillColor(rgb(1.0, 0.27, 0.23).cgColor)
                    context.fillEllipse(in: CGRect(x: cell.maxX - 28, y: cell.minY + 4, width: 22, height: 18))
                }
                text("\(number)", in: CGRect(x: cell.minX, y: cell.minY + 5, width: cell.width - 10, height: 14), size: 11, weight: .medium,
                     color: number == 10 ? .white : rgb(0.25, 0.25, 0.28), align: .right)
            }
        }
        for (row, col, color) in events {
            let cell = CGRect(x: CGFloat(col) * column, y: gridTop + CGFloat(row) * rowHeight, width: column, height: rowHeight)
            guard cell.height > 34 else { continue }
            roundRect(CGRect(x: cell.minX + 5, y: cell.minY + 26, width: cell.width - 10, height: min(16, cell.height - 30)), 4, color.withAlphaComponent(0.22))
            fill(CGRect(x: cell.minX + 5, y: cell.minY + 26, width: 3, height: min(16, cell.height - 30)), color)
        }
    }

    private func mail(_ content: CGRect) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.2, height: content.height)
        fill(sidebar, rgb(0.945, 0.95, 0.965))
        var y = sidebar.minY + 18
        for i in 0..<6 {
            roundRect(CGRect(x: 14, y: y, width: 12, height: 12), 3, i == 0 ? rgb(0.25, 0.52, 0.98) : rgb(0.6, 0.62, 0.68))
            bar(x: 34, y: y + 3, width: sidebar.width * 0.45, height: 6, color: rgb(0.35, 0.36, 0.4))
            y += 26
        }
        let list = CGRect(x: sidebar.maxX, y: content.minY, width: w * 0.34, height: content.height)
        fill(CGRect(x: list.maxX, y: content.minY, width: 1, height: content.height), rgb(0, 0, 0, 0.07))
        var row = list.minY + 8
        var index = 0
        let avatars = [rgb(0.98, 0.55, 0.25), rgb(0.27, 0.75, 0.55), rgb(0.55, 0.40, 0.95), rgb(0.95, 0.36, 0.55), rgb(0.27, 0.55, 0.98)]
        while row < content.maxY - 20 {
            let cell = CGRect(x: list.minX + 6, y: row, width: list.width - 12, height: 58)
            if index == 0 { roundRect(cell, 7, rgb(0.25, 0.52, 0.98)) }
            let textColor = index == 0 ? NSColor.white : rgb(0.18, 0.18, 0.2)
            context.setFillColor(avatars[index % avatars.count].cgColor)
            context.fillEllipse(in: CGRect(x: cell.minX + 10, y: cell.minY + 12, width: 24, height: 24))
            bar(x: cell.minX + 44, y: cell.minY + 12, width: cell.width * 0.4, height: 7, color: textColor)
            bar(x: cell.minX + 44, y: cell.minY + 26, width: cell.width * 0.62, height: 6, color: textColor.withAlphaComponent(0.7))
            bar(x: cell.minX + 44, y: cell.minY + 38, width: cell.width * 0.5, height: 5, color: textColor.withAlphaComponent(0.45))
            row += 62
            index += 1
        }
        let reader = CGRect(x: list.maxX + 26, y: content.minY + 22, width: w - list.maxX - 52, height: content.height - 44)
        bar(x: reader.minX, y: reader.minY, width: reader.width * 0.7, height: 12, color: rgb(0.15, 0.15, 0.17))
        bar(x: reader.minX, y: reader.minY + 24, width: reader.width * 0.35, height: 7, color: rgb(0.55, 0.55, 0.58))
        lines(x: reader.minX, y: reader.minY + 56, width: reader.width, count: 30, until: reader.maxY)
    }

    private func photos(_ content: CGRect) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.2, height: content.height)
        fill(sidebar, rgb(0.95, 0.95, 0.96))
        var y = sidebar.minY + 18
        for i in 0..<7 {
            if i == 0 { roundRect(CGRect(x: 8, y: y - 6, width: sidebar.width - 16, height: 22), 6, rgb(0, 0, 0, 0.08)) }
            roundRect(CGRect(x: 16, y: y, width: 11, height: 11), 3, rgb(0.25, 0.52, 0.98, 0.8))
            bar(x: 34, y: y + 3, width: sidebar.width * 0.5, height: 6, color: rgb(0.35, 0.36, 0.4))
            y += 28
        }
        let grid = CGRect(x: sidebar.maxX + 4, y: content.minY + 4, width: w - sidebar.maxX - 8, height: content.height - 8)
        let columns = 5
        let gap: CGFloat = 3
        let side = (grid.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let palettes: [(NSColor, NSColor)] = [
            (rgb(0.98, 0.62, 0.35), rgb(0.85, 0.30, 0.45)), (rgb(0.30, 0.65, 0.95), rgb(0.20, 0.30, 0.70)),
            (rgb(0.45, 0.80, 0.55), rgb(0.15, 0.45, 0.40)), (rgb(0.95, 0.85, 0.45), rgb(0.95, 0.50, 0.25)),
            (rgb(0.70, 0.55, 0.95), rgb(0.35, 0.25, 0.65)), (rgb(0.55, 0.85, 0.95), rgb(0.95, 0.65, 0.75)),
            (rgb(0.30, 0.35, 0.45), rgb(0.85, 0.55, 0.35)),
        ]
        var r = 0
        var top = grid.minY
        while top < grid.maxY {
            for c in 0..<columns {
                let tile = CGRect(x: grid.minX + CGFloat(c) * (side + gap), y: top, width: side, height: side)
                let colors = palettes[(r * 3 + c * 2) % palettes.count]
                gradient(tile, radius: 0, colors.0, colors.1)
                // A horizon or a sun, so tiles read as photos.
                if (r + c) % 3 == 0 {
                    context.setFillColor(NSColor.white.withAlphaComponent(0.5).cgColor)
                    context.fillEllipse(in: CGRect(x: tile.midX, y: tile.minY + side * 0.2, width: side * 0.22, height: side * 0.22))
                } else {
                    fill(CGRect(x: tile.minX, y: tile.minY + side * 0.66, width: side, height: side * 0.34), NSColor.black.withAlphaComponent(0.18))
                }
            }
            top += side + gap
            r += 1
        }
    }

    private func canvas(_ content: CGRect) {
        fill(content, rgb(0.985, 0.985, 0.98))
        context.setFillColor(rgb(0, 0, 0, 0.10).cgColor)
        var y = content.minY + 12
        while y < content.maxY {
            var x: CGFloat = 12
            while x < w {
                context.fillEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                x += 22
            }
            y += 22
        }
        let notes: [(CGFloat, CGFloat, NSColor, CGFloat)] = [
            (0.08, 0.10, rgb(1.0, 0.86, 0.35), -4), (0.34, 0.16, rgb(0.55, 0.85, 0.95), 3),
            (0.62, 0.08, rgb(1.0, 0.62, 0.70), -2), (0.14, 0.52, rgb(0.70, 0.92, 0.60), 2),
            (0.44, 0.56, rgb(0.80, 0.72, 1.0), -3),
        ]
        for (fx, fy, color, angle) in notes {
            let rect = CGRect(x: w * fx, y: content.minY + content.height * fy, width: w * 0.2, height: w * 0.18)
            context.saveGState()
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: angle * .pi / 180)
            let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
            context.setShadow(offset: CGSize(width: 0, height: 3), blur: 6, color: NSColor.black.withAlphaComponent(0.18).cgColor)
            roundRect(local, 4, color)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            bar(x: local.minX + 12, y: local.minY + 16, width: local.width * 0.6, height: 7, color: rgb(0, 0, 0, 0.55))
            bar(x: local.minX + 12, y: local.minY + 32, width: local.width * 0.75, height: 6, color: rgb(0, 0, 0, 0.3))
            bar(x: local.minX + 12, y: local.minY + 46, width: local.width * 0.5, height: 6, color: rgb(0, 0, 0, 0.3))
            context.restoreGState()
        }
        // A circle and an arrow.
        context.setStrokeColor(rgb(0.27, 0.48, 0.98).cgColor)
        context.setLineWidth(3)
        context.strokeEllipse(in: CGRect(x: w * 0.74, y: content.minY + content.height * 0.5, width: w * 0.16, height: w * 0.16))
        context.move(to: CGPoint(x: w * 0.66, y: content.minY + content.height * 0.64))
        context.addLine(to: CGPoint(x: w * 0.73, y: content.minY + content.height * 0.6))
        context.strokePath()
    }

    private func document(_ content: CGRect) {
        fill(content, rgb(0.82, 0.82, 0.84))
        let pageWidth = min(content.width - 50, (content.height - 40) * 0.72)
        let page = CGRect(x: (w - pageWidth) / 2, y: content.minY + 20, width: pageWidth, height: content.height - 40)
        context.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        fill(page, .white)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        let art = page.insetBy(dx: page.width * 0.08, dy: page.width * 0.08)
        let poster = CGRect(x: art.minX, y: art.minY, width: art.width, height: art.height * 0.62)
        gradient(poster, radius: 4, rgb(0.98, 0.45, 0.35), rgb(0.40, 0.25, 0.85))
        context.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        context.fillEllipse(in: CGRect(x: poster.midX - poster.width * 0.18, y: poster.minY + poster.height * 0.2,
                                       width: poster.width * 0.36, height: poster.width * 0.36))
        bar(x: art.minX, y: poster.maxY + 16, width: art.width * 0.8, height: 12, color: rgb(0.15, 0.15, 0.2))
        lines(x: art.minX, y: poster.maxY + 40, width: art.width, count: 5, until: art.maxY)
    }

    private func editor(_ content: CGRect) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.22, height: content.height)
        fill(sidebar, rgb(0.955, 0.955, 0.965))
        var y = sidebar.minY + 16
        for i in 0..<12 where y < content.maxY - 20 {
            let indent: CGFloat = [0, 12, 12, 24, 24, 12, 0, 12, 24, 24, 12, 12][i]
            if i == 3 { roundRect(CGRect(x: 6, y: y - 5, width: sidebar.width - 12, height: 20), 5, rgb(0.25, 0.52, 0.98, 0.18)) }
            roundRect(CGRect(x: 14 + indent, y: y, width: 10, height: 10), 2, i % 4 == 0 ? rgb(0.45, 0.6, 0.95) : rgb(0.95, 0.55, 0.3))
            bar(x: 30 + indent, y: y + 2, width: sidebar.width * 0.45, height: 6, color: rgb(0.4, 0.4, 0.45))
            y += 24
        }
        let gutter = sidebar.maxX
        fill(CGRect(x: gutter, y: content.minY, width: 1, height: content.height), rgb(0, 0, 0, 0.07))
        let keyword = rgb(0.80, 0.22, 0.55), type = rgb(0.45, 0.30, 0.80), string = rgb(0.80, 0.30, 0.20)
        let plain = rgb(0.25, 0.25, 0.30), comment = rgb(0.45, 0.62, 0.40), call = rgb(0.18, 0.48, 0.70)
        let program: [[(NSColor, CGFloat)]] = [
            [(comment, 0.5)], [(keyword, 0.08), (plain, 0.16)], [],
            [(keyword, 0.08), (type, 0.18), (plain, 0.04), (type, 0.12)],
            [(keyword, 0.06), (plain, 0.12), (plain, 0.04), (string, 0.26)],
            [(keyword, 0.06), (plain, 0.10), (plain, 0.04), (type, 0.14), (plain, 0.08)], [],
            [(keyword, 0.08), (call, 0.16), (plain, 0.10)],
            [(keyword, 0.06), (plain, 0.12), (plain, 0.04), (call, 0.2), (string, 0.14)],
            [(keyword, 0.04), (plain, 0.14), (keyword, 0.04), (plain, 0.12)],
            [(call, 0.18), (plain, 0.06), (string, 0.22)],
            [(plain, 0.04)],
            [(keyword, 0.08), (plain, 0.14)], [(plain, 0.02)], [],
            [(comment, 0.42)], [(keyword, 0.06), (type, 0.2)],
            [(keyword, 0.08), (call, 0.12), (plain, 0.18)], [(call, 0.2), (string, 0.3)], [(plain, 0.02)],
        ]
        let indents: [CGFloat] = [0, 0, 0, 0, 1, 1, 0, 1, 2, 2, 3, 2, 1, 0, 0, 0, 0, 1, 2, 1]
        var line = content.minY + 18
        var number = 1
        let codeWidth = w - gutter - 70
        for (i, tokens) in program.enumerated() {
            guard line < content.maxY - 14 else { break }
            text("\(number)", in: CGRect(x: gutter + 6, y: line - 3, width: 26, height: 13), size: 10, weight: .regular,
                 color: rgb(0.65, 0.65, 0.68), align: .right, mono: true)
            var x = gutter + 44 + indents[i % indents.count] * 22
            for (color, fraction) in tokens {
                let length = codeWidth * fraction
                bar(x: x, y: line, width: length, height: 7, color: color)
                x += length + 7
            }
            line += 19
            number += 1
        }
        if line < content.maxY - 40 { lines(x: gutter + 44, y: line, width: codeWidth * 0.8, count: 30, until: content.maxY - 10, color: rgb(0.80, 0.80, 0.83)) }
    }

    private func terminal(_ content: CGRect) {
        fill(content, rgb(0.11, 0.11, 0.13))
        let output: [(String, NSColor)] = [
            ("atlas % swift build", rgb(0.86, 0.86, 0.88)),
            ("Building for debugging...", rgb(0.6, 0.62, 0.66)),
            ("[118/118] Linking Atlas", rgb(0.6, 0.62, 0.66)),
            ("Build complete! (4.82s)", rgb(0.38, 0.85, 0.50)),
            ("atlas % swift test", rgb(0.86, 0.86, 0.88)),
            ("Test Suite 'All tests' started", rgb(0.6, 0.62, 0.66)),
            ("✔ 42 tests passed", rgb(0.38, 0.85, 0.50)),
            ("atlas % git status", rgb(0.86, 0.86, 0.88)),
            ("On branch main", rgb(0.6, 0.62, 0.66)),
            ("nothing to commit, working tree clean", rgb(0.6, 0.62, 0.66)),
            ("atlas % ", rgb(0.86, 0.86, 0.88)),
        ]
        var y = content.minY + 14
        for (line, color) in output where y < content.maxY - 16 {
            text(line, in: CGRect(x: 14, y: y, width: w - 28, height: 16), size: 12, weight: .regular, color: color, mono: true)
            y += 20
        }
        fill(CGRect(x: 14 + 8.2 * 19, y: y - 18, width: 8, height: 15), rgb(0.86, 0.86, 0.88, 0.8))
    }

    private func chat(_ content: CGRect) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.32, height: content.height)
        fill(sidebar, rgb(0.955, 0.955, 0.965))
        let avatars = [rgb(0.98, 0.55, 0.25), rgb(0.27, 0.75, 0.55), rgb(0.55, 0.40, 0.95), rgb(0.95, 0.36, 0.55), rgb(0.27, 0.55, 0.98), rgb(0.95, 0.75, 0.25)]
        var y = sidebar.minY + 12
        for i in 0..<8 where y < content.maxY - 50 {
            let row = CGRect(x: 8, y: y, width: sidebar.width - 16, height: 56)
            if i == 0 { roundRect(row, 8, rgb(0.20, 0.50, 0.98)) }
            context.setFillColor(avatars[i % avatars.count].cgColor)
            context.fillEllipse(in: CGRect(x: row.minX + 10, y: row.minY + 10, width: 36, height: 36))
            let color = i == 0 ? NSColor.white : rgb(0.2, 0.2, 0.22)
            bar(x: row.minX + 56, y: row.minY + 15, width: row.width * 0.38, height: 7, color: color)
            bar(x: row.minX + 56, y: row.minY + 31, width: row.width * 0.55, height: 6, color: color.withAlphaComponent(0.55))
            y += 60
        }
        let thread = CGRect(x: sidebar.maxX, y: content.minY, width: w - sidebar.maxX, height: content.height)
        let bubbles: [(Bool, CGFloat, Int)] = [(false, 0.55, 2), (false, 0.38, 1), (true, 0.5, 2), (false, 0.62, 3), (true, 0.34, 1), (true, 0.46, 2), (false, 0.4, 1)]
        var top = thread.minY + 20
        for (mine, fraction, lineCount) in bubbles {
            let height = CGFloat(lineCount) * 15 + 16
            guard top + height < thread.maxY - 56 else { break }
            let width = thread.width * fraction
            let rect = CGRect(x: mine ? thread.maxX - width - 18 : thread.minX + 18, y: top, width: width, height: height)
            roundRect(rect, 16, mine ? rgb(0.20, 0.50, 0.98) : rgb(0.91, 0.91, 0.93))
            for l in 0..<lineCount {
                bar(x: rect.minX + 14, y: rect.minY + 10 + CGFloat(l) * 15, width: (rect.width - 28) * (l == lineCount - 1 ? 0.6 : 0.92),
                    height: 6, color: mine ? rgb(1, 1, 1, 0.85) : rgb(0.3, 0.3, 0.32, 0.8))
            }
            top += height + 10
        }
        roundRect(CGRect(x: thread.minX + 18, y: thread.maxY - 44, width: thread.width - 36, height: 28), 14, rgb(0.94, 0.94, 0.95))
    }

    private func reminders(_ content: CGRect) {
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.34, height: content.height)
        fill(sidebar, rgb(0.955, 0.955, 0.965))
        let colors = [rgb(0.25, 0.52, 0.98), rgb(1.0, 0.27, 0.23), rgb(0.6, 0.6, 0.65), rgb(1.0, 0.6, 0.1)]
        for i in 0..<4 {
            let tile = CGRect(x: 10 + CGFloat(i % 2) * (sidebar.width / 2 - 5), y: content.minY + 12 + CGFloat(i / 2) * 58,
                              width: sidebar.width / 2 - 15, height: 50)
            roundRect(tile, 9, .white)
            context.setFillColor(colors[i].cgColor)
            context.fillEllipse(in: CGRect(x: tile.minX + 8, y: tile.minY + 8, width: 18, height: 18))
            bar(x: tile.minX + 8, y: tile.minY + 34, width: tile.width * 0.5, height: 6, color: rgb(0.45, 0.45, 0.5))
        }
        var y = content.minY + 140
        for i in 0..<5 where y < content.maxY - 20 {
            context.setFillColor([rgb(0.25, 0.52, 0.98), rgb(0.27, 0.75, 0.55), rgb(0.95, 0.36, 0.55), rgb(0.55, 0.40, 0.95), rgb(1.0, 0.6, 0.1)][i].cgColor)
            context.fillEllipse(in: CGRect(x: 14, y: y, width: 16, height: 16))
            bar(x: 38, y: y + 5, width: sidebar.width * 0.45, height: 6, color: rgb(0.3, 0.3, 0.35))
            y += 28
        }
        let list = CGRect(x: sidebar.maxX + 24, y: content.minY + 18, width: w - sidebar.maxX - 48, height: content.height - 36)
        text(ScreenshotFixtures.t("Today", "Hoje"), in: CGRect(x: list.minX, y: list.minY, width: list.width, height: 30), size: 22, weight: .bold, color: rgb(0.25, 0.52, 0.98))
        var row = list.minY + 50
        var i = 0
        while row < list.maxY - 10 {
            context.setStrokeColor(rgb(0.6, 0.6, 0.65).cgColor)
            context.setLineWidth(1.5)
            if i == 1 || i == 4 {
                context.setFillColor(rgb(0.25, 0.52, 0.98).cgColor)
                context.fillEllipse(in: CGRect(x: list.minX, y: row - 4, width: 16, height: 16))
            } else {
                context.strokeEllipse(in: CGRect(x: list.minX, y: row - 4, width: 16, height: 16))
            }
            bar(x: list.minX + 28, y: row, width: list.width * [0.6, 0.45, 0.7, 0.5, 0.38, 0.62][i % 6], height: 7, color: rgb(0.25, 0.25, 0.28, i == 1 || i == 4 ? 0.4 : 1))
            fill(CGRect(x: list.minX + 28, y: row + 22, width: list.width - 28, height: 1), rgb(0, 0, 0, 0.06))
            row += 36
            i += 1
        }
    }

    private func music(_ content: CGRect) {
        fill(content, rgb(0.13, 0.12, 0.15))
        let sidebar = CGRect(x: 0, y: content.minY, width: w * 0.2, height: content.height)
        fill(sidebar, rgb(0.17, 0.16, 0.19))
        var y = sidebar.minY + 18
        for i in 0..<8 {
            roundRect(CGRect(x: 14, y: y, width: 11, height: 11), 3, i == 0 ? rgb(1.0, 0.25, 0.35) : rgb(0.55, 0.55, 0.6))
            bar(x: 32, y: y + 3, width: sidebar.width * 0.5, height: 6, color: rgb(0.75, 0.75, 0.8))
            y += 26
        }
        let main = CGRect(x: sidebar.maxX + 24, y: content.minY + 20, width: w - sidebar.maxX - 48, height: content.height - 90)
        text(ScreenshotFixtures.t("Listen Now", "Ouvir Agora"), in: CGRect(x: main.minX, y: main.minY, width: main.width, height: 30), size: 22, weight: .bold, color: rgb(0.95, 0.95, 0.97))
        let covers: [(NSColor, NSColor)] = [
            (rgb(1.0, 0.35, 0.45), rgb(0.55, 0.15, 0.55)), (rgb(0.25, 0.75, 0.95), rgb(0.15, 0.25, 0.65)),
            (rgb(0.98, 0.75, 0.30), rgb(0.95, 0.40, 0.20)), (rgb(0.45, 0.90, 0.65), rgb(0.10, 0.45, 0.50)),
            (rgb(0.75, 0.55, 1.0), rgb(0.30, 0.20, 0.60)), (rgb(0.95, 0.55, 0.75), rgb(0.40, 0.30, 0.80)),
            (rgb(0.30, 0.30, 0.35), rgb(0.95, 0.45, 0.30)), (rgb(0.55, 0.85, 0.95), rgb(0.95, 0.85, 0.55)),
        ]
        let columns = 4
        let gap: CGFloat = 18
        let side = (main.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        var top = main.minY + 46
        var index = 0
        while top + side < main.maxY + 30, index < covers.count {
            for c in 0..<columns where index < covers.count {
                let cover = CGRect(x: main.minX + CGFloat(c) * (side + gap), y: top, width: side, height: side)
                gradient(cover, radius: 8, covers[index].0, covers[index].1)
                bar(x: cover.minX, y: cover.maxY + 8, width: side * 0.7, height: 6, color: rgb(0.85, 0.85, 0.9))
                bar(x: cover.minX, y: cover.maxY + 20, width: side * 0.45, height: 5, color: rgb(0.55, 0.55, 0.6))
                index += 1
            }
            top += side + 44
        }
        let player = CGRect(x: 0, y: content.maxY - 56, width: w, height: 56)
        fill(player, rgb(0.18, 0.17, 0.2))
        gradient(CGRect(x: w * 0.36, y: player.minY + 10, width: 36, height: 36), radius: 5, covers[0].0, covers[0].1)
        bar(x: w * 0.36 + 46, y: player.minY + 16, width: w * 0.16, height: 7, color: rgb(0.9, 0.9, 0.92))
        bar(x: w * 0.36 + 46, y: player.minY + 32, width: w * 0.22, height: 4, color: rgb(0.45, 0.45, 0.5))
        bar(x: w * 0.36 + 46, y: player.minY + 32, width: w * 0.09, height: 4, color: rgb(1.0, 0.25, 0.35))
    }

    private func maps(_ content: CGRect) {
        fill(content, rgb(0.94, 0.92, 0.86))
        context.setFillColor(rgb(0.62, 0.80, 0.95).cgColor)
        let water = CGMutablePath()
        water.move(to: CGPoint(x: 0, y: content.maxY))
        water.addCurve(to: CGPoint(x: w, y: content.minY + content.height * 0.78),
                       control1: CGPoint(x: w * 0.3, y: content.minY + content.height * 0.62),
                       control2: CGPoint(x: w * 0.65, y: content.maxY + 20))
        water.addLine(to: CGPoint(x: w, y: content.maxY))
        water.closeSubpath()
        context.addPath(water)
        context.fillPath()
        context.setFillColor(rgb(0.70, 0.86, 0.62).cgColor)
        context.fillEllipse(in: CGRect(x: w * 0.12, y: content.minY + content.height * 0.12, width: w * 0.22, height: content.height * 0.26))
        context.fillEllipse(in: CGRect(x: w * 0.66, y: content.minY + content.height * 0.20, width: w * 0.16, height: content.height * 0.18))
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineCap(.round)
        for (width, points) in [(9.0, [(0.0, 0.42), (0.35, 0.38), (0.6, 0.5), (1.0, 0.44)]),
                                (6.0, [(0.48, 0.0), (0.5, 0.35), (0.42, 0.7), (0.46, 1.0)]),
                                (4.0, [(0.0, 0.18), (0.3, 0.24), (0.7, 0.12), (1.0, 0.2)]),
                                (4.0, [(0.2, 0.0), (0.24, 0.5), (0.12, 1.0)]),
                                (4.0, [(0.78, 0.0), (0.74, 0.4), (0.9, 0.7)])] as [(CGFloat, [(CGFloat, CGFloat)])] {
            context.setLineWidth(width)
            for (i, p) in points.enumerated() {
                let point = CGPoint(x: w * p.0, y: content.minY + content.height * p.1)
                if i == 0 { context.move(to: point) } else { context.addLine(to: point) }
            }
            context.strokePath()
        }
        let pin = CGPoint(x: w * 0.55, y: content.minY + content.height * 0.42)
        context.setFillColor(rgb(1.0, 0.27, 0.23).cgColor)
        context.fillEllipse(in: CGRect(x: pin.x - 13, y: pin.y - 30, width: 26, height: 26))
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: pin.x - 5, y: pin.y - 22, width: 10, height: 10))
        // Search card.
        let card = CGRect(x: 14, y: content.minY + 14, width: min(260, w * 0.36), height: 36)
        context.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: NSColor.black.withAlphaComponent(0.15).cgColor)
        roundRect(card, 10, .white)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        text(ScreenshotFixtures.t("Lisbon", "Lisboa"), in: card.insetBy(dx: 14, dy: 9), size: 13, weight: .semibold, color: rgb(0.2, 0.2, 0.22))
    }

    // MARK: Primitives

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private func fill(_ rect: CGRect, _ color: NSColor) {
        context.setFillColor(color.cgColor)
        context.fill(rect)
    }

    private func roundRect(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
        let r = min(radius, rect.width / 2, rect.height / 2)
        context.setFillColor(color.cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        context.fillPath()
    }

    private func bar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, color: NSColor) {
        guard width > 1 else { return }
        roundRect(CGRect(x: x, y: y, width: width, height: height), height / 2, color)
    }

    /// Paragraph-like grey bars.
    private func lines(x: CGFloat, y: CGFloat, width: CGFloat, count: Int, until bottom: CGFloat, color: NSColor? = nil) {
        var top = y
        for i in 0..<count where top < bottom - 6 {
            let fraction: CGFloat = [0.96, 0.9, 0.94, 0.72, 0.88, 0.5][i % 6]
            bar(x: x, y: top, width: width * fraction, height: 6, color: color ?? rgb(0.72, 0.72, 0.75))
            top += i % 6 == 5 ? 24 : 15
        }
    }

    private func gradient(_ rect: CGRect, radius: CGFloat, _ from: NSColor, _ to: NSColor) {
        context.saveGState()
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        } else {
            context.addRect(rect)
        }
        context.clip()
        let colors = [from.cgColor, to.cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY),
                                       end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        }
        context.restoreGState()
    }

    private func text(_ string: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight, color: NSColor,
                      align: NSTextAlignment = .left, mono: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineBreakMode = .byTruncatingTail
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
