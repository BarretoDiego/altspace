// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The status item's menu as AltSpace builds it (`StatusItemController.menuNeedsUpdate` on the
/// sample models), drawn as a macOS menu under a mock menu bar: an `NSMenu` cannot be rendered
/// offscreen, so each item's title, symbol, shortcut, badge and submenu arrow is read from the
/// real menu and laid out here.
struct ScreenshotMenuBarScene: View {
    let menu: NSMenu
    /// The submenu drawn open beside the menu.
    let open: NSMenuItem?
    let statusTitle: String
    let statusSymbol: String
    let statusColor: Color

    static let barHeight: CGFloat = 28
    static let menuWidth: CGFloat = 318
    static let submenuWidth: CGFloat = 252
    private static let statusRight: CGFloat = 236

    var body: some View {
        GeometryReader { geo in
            let rows = ScreenshotMenuRow.rows(menu)
            let menuX = geo.size.width - Self.statusRight - Self.menuWidth + 120
            let menuY = Self.barHeight + 4
            let openIndex = open.flatMap { item in menu.items.firstIndex(of: item) }
            let openTop = openIndex.map { ScreenshotMenuRow.offset(of: $0, in: rows) } ?? 0
            ZStack(alignment: .topLeading) {
                ScreenshotWallpaper()
                menuBar(width: geo.size.width)
                ScreenshotMenuPanel(rows: rows, width: Self.menuWidth, highlighted: openIndex)
                    .offset(x: menuX, y: menuY)
                if let submenu = open?.submenu {
                    ScreenshotMenuPanel(rows: ScreenshotMenuRow.rows(submenu), width: Self.submenuWidth, highlighted: nil)
                        .offset(x: menuX - Self.submenuWidth + 4, y: menuY + openTop - 6)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func menuBar(width: CGFloat) -> some View {
        ZStack {
            ScreenshotWallpaper().blur(radius: 30, opaque: true).frame(height: Self.barHeight).clipped()
            Color.black.opacity(0.28)
            HStack(spacing: 18) {
                Image(systemName: "apple.logo").font(.system(size: 15, weight: .medium))
                Text(verbatim: "Finder").font(.system(size: 13, weight: .bold))
                ForEach(finderMenus, id: \.self) { Text(verbatim: $0).font(.system(size: 13)) }
                Spacer()
                statusItem
                Image(systemName: "wifi").font(.system(size: 14, weight: .medium))
                Image(systemName: "battery.75percent").font(.system(size: 16))
                Image(systemName: "switch.2").font(.system(size: 13, weight: .medium))
                Text(verbatim: clock).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
        }
        .frame(width: width, height: Self.barHeight)
    }

    private var statusItem: some View {
        HStack(spacing: 5) {
            Image(systemName: statusSymbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(statusColor)
            Text(verbatim: statusTitle).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.22)))
    }

    private var finderMenus: [String] {
        ScreenshotFixtures.isPortuguese ? ["Arquivo", "Editar", "Visualizar", "Ir", "Janela", "Ajuda"]
                                        : ["File", "Edit", "View", "Go", "Window", "Help"]
    }

    private var clock: String {
        ScreenshotFixtures.isPortuguese ? "qui. 10 de dez.  9:41" : "Thu Dec 10  9:41 AM"
    }
}

// MARK: - Rows

struct ScreenshotMenuRow: Identifiable {
    enum Kind {
        case header(String, bold: Bool)
        case section(String)
        case separator
        case item(title: String, image: NSImage?, key: String?, badge: String?, submenu: Bool, checked: Bool, enabled: Bool)
    }

    let id: Int
    let kind: Kind

    var height: CGFloat {
        switch kind {
        case .separator: return 11
        case .section: return 24
        case .header(_, let bold): return bold ? 24 : 20
        case .item: return 24
        }
    }

    static func rows(_ menu: NSMenu) -> [ScreenshotMenuRow] {
        menu.items.enumerated().compactMap { index, item in
            guard !item.isHidden else { return nil }
            if item.isSeparatorItem { return ScreenshotMenuRow(id: index, kind: .separator) }
            if item.isSectionHeader { return ScreenshotMenuRow(id: index, kind: .section(item.title)) }
            if let attributed = item.attributedTitle, item.action == nil, item.submenu == nil {
                let font = attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                let bold = (font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
                    || (font?.pointSize ?? 0) >= NSFont.systemFontSize
                return ScreenshotMenuRow(id: index, kind: .header(attributed.string, bold: bold))
            }
            return ScreenshotMenuRow(id: index, kind: .item(
                title: item.title, image: item.image, key: keyLabel(item), badge: item.badge?.stringValue,
                submenu: item.submenu != nil, checked: item.state == .on, enabled: item.isEnabled))
        }
    }

    /// Top of the row for `menuIndex` inside the panel (after its top padding).
    static func offset(of menuIndex: Int, in rows: [ScreenshotMenuRow]) -> CGFloat {
        rows.prefix { $0.id < menuIndex }.reduce(ScreenshotMenuPanel.padding) { $0 + $1.height }
    }

    private static func keyLabel(_ item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let flags = item.keyEquivalentModifierMask
        var label = ""
        if flags.contains(.control) { label += "⌃" }
        if flags.contains(.option) { label += "⌥" }
        if flags.contains(.shift) { label += "⇧" }
        if flags.contains(.command) { label += "⌘" }
        let key = item.keyEquivalent
        let special: [Character: String] = [
            "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→", "\t": "⇥", "\r": "↩",
            " ": "Space", "\u{1B}": "⎋", "\u{8}": "⌫", "\u{7F}": "⌫",
        ]
        if let first = key.first, let name = special[first] {
            label += name
        } else if let scalar = key.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) {
            label += "F\(scalar.value - 0xF704 + 1)"
        } else {
            label += key.uppercased()
        }
        return label
    }
}

// MARK: - Panel

struct ScreenshotMenuPanel: View {
    let rows: [ScreenshotMenuRow]
    let width: CGFloat
    let highlighted: Int?

    static let padding: CGFloat = 6

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                content(row).frame(height: row.height)
            }
        }
        .padding(.vertical, Self.padding)
        .frame(width: width)
        .background(
            ZStack {
                ScreenshotWallpaper().blur(radius: 40, opaque: true)
                Color(red: 0.13, green: 0.13, blue: 0.15).opacity(0.86)
            }
            .clipShape(shape)
        )
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }

    @ViewBuilder
    private func content(_ row: ScreenshotMenuRow) -> some View {
        switch row.kind {
        case .separator:
            Rectangle().fill(Color.white.opacity(0.13)).frame(height: 1).padding(.horizontal, 14)
        case .section(let title):
            Text(verbatim: title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
        case .header(let title, let bold):
            Text(verbatim: title)
                .font(.system(size: bold ? 13 : 11, weight: bold ? .semibold : .regular))
                .foregroundStyle(.white.opacity(bold ? 0.95 : 0.55))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
        case .item(let title, let image, let key, let badge, let submenu, let checked, let enabled):
            let lit = highlighted == row.id
            HStack(spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .opacity(checked ? 1 : 0)
                    .frame(width: 12)
                if let image {
                    Image(nsImage: image)
                        .renderingMode(image.isTemplate ? .template : .original)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 15)
                }
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 12)
                if let badge {
                    Text(verbatim: badge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(lit ? .white : .white.opacity(0.55))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                if let key {
                    Text(verbatim: key)
                        .foregroundStyle(lit ? .white.opacity(0.85) : .white.opacity(0.45))
                }
                if submenu {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(lit ? 0.95 : 0.6))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(enabled ? .white.opacity(0.95) : .white.opacity(0.35))
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(lit ? Color.accentColor : Color.clear)
            )
            .padding(.horizontal, 5)
        }
    }
}
