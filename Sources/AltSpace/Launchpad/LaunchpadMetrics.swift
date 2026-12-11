// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The grid's measurements for one screen, text size and density.
///
/// A page is a fixed block of `columns × rows` cells, like the classic Launchpad. Density follows
/// the display, but the columns are capped (12 on Automatic) so an ultrawide monitor gets wider
/// gutters instead of a 20-column wall nobody can scan, and the icon never drops below 72 pt
/// unless the person picked Compact.
struct LaunchpadGridMetrics: Equatable {
    let columns: Int
    let rows: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let iconSize: CGFloat
    let labelSize: CGFloat
    let columnGap: CGFloat
    let rowGap: CGFloat
    /// One page: exactly `columns` cells wide, `rows` cells high.
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    /// Left/right padding of the card. It holds the page arrows and the drag-to-flip edges, so
    /// it never overlaps the first or last column.
    let sideInset: CGFloat
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let searchWidth: CGFloat

    static let headerHeight: CGFloat = 36
    static let headerGap: CGFloat = 22
    static let footerHeight: CGFloat = 28
    static let footerGap: CGFloat = 16
    static let verticalPadding: CGFloat = 22
    /// A section header row (A–Z letter, category, group): small caps over a hairline.
    static let sectionHeaderHeight: CGFloat = 26
    /// Space between a header and its first row of cells.
    static let sectionHeaderGap: CGFloat = 6
    /// The Pages layout's section jump bar, in the footer.
    static let jumpEntryWidth: CGFloat = 20

    var pageSize: Int { columns * rows }
    /// Distance between two pages in the pager (the side insets are the gutter between pages).
    var pageStride: CGFloat { pageWidth + sideInset * 2 }

    /// Hint and footer text: the theme's size, never under 11 pt.
    var hintSize: CGFloat { max(11, labelSize - 1) }

    /// - Parameters:
    ///   - size: the panel (the whole screen).
    ///   - labelSize: `style.type.size(12)` — the person's text size on this screen.
    ///   - topInset: the screen's safe-area top (notch / menu bar).
    static func make(for size: CGSize, density: LaunchpadDensity, labelSize: CGFloat,
                     topInset: CGFloat = 0) -> LaunchpadGridMetrics {
        let label = max(10, labelSize)
        let lineHeight = (label * 1.24).rounded(.up)

        // Icon: about 6.6 % of the short side, so a 1440 pt-high screen gets ~95 pt icons.
        let base = (min(size.height, size.width * 0.75) * 0.066).rounded()
        let icon: CGFloat
        let maxColumns: Int
        let maxRows: Int
        let minGap: CGFloat
        switch density {
        case .auto:
            icon = min(max(base, 72), 104)
            maxColumns = 12
            maxRows = 7
            minGap = 16
        case .compact:
            icon = min(max(base - 16, 60), 84)
            maxColumns = 14
            maxRows = 8
            minGap = 12
        case .comfortable:
            icon = min(max(base + 14, 88), 120)
            maxColumns = 10
            maxRows = 6
            minGap = 24
        }
        // Wide enough for "System Settings" on one line at the person's text size.
        let cellWidth = max((icon * 1.45).rounded(), (label * 8.6).rounded())
        let cellHeight = icon + 8 + lineHeight * 2 + 6

        // Horizontal: margins around the card, then the columns that fit at the minimum gap,
        // then spread the leftover into the gutters (capped, so the grid stays a grid).
        let sideInset: CGFloat = 56
        let outerMargin = max(40, (size.width * 0.05).rounded())
        let available = size.width - outerMargin * 2 - sideInset * 2
        var columns = Int(((available + minGap) / (cellWidth + minGap)).rounded(.down))
        columns = min(max(columns, 4), maxColumns)
        let maxGap = (cellWidth * 0.45).rounded()
        let spread = columns > 1 ? (available - CGFloat(columns) * cellWidth) / CGFloat(columns - 1) : minGap
        let columnGap = min(max(spread, minGap), maxGap).rounded()
        let pageWidth = CGFloat(columns) * cellWidth + CGFloat(columns - 1) * columnGap

        // Vertical: the same, with the header and footer as fixed chrome.
        let chrome = verticalPadding * 2 + headerHeight + headerGap + footerGap + footerHeight
        let topMargin = max(40, topInset + 24)
        let bottomMargin: CGFloat = 40
        let budget = size.height - topMargin - bottomMargin - chrome
        let minRowGap: CGFloat = 14
        var rows = Int(((budget + minRowGap) / (cellHeight + minRowGap)).rounded(.down))
        rows = min(max(rows, 2), maxRows)
        let rowSpread = rows > 1 ? (budget - CGFloat(rows) * cellHeight) / CGFloat(rows - 1) : minRowGap
        let rowGap = min(max(rowSpread, minRowGap), 30).rounded()
        let pageHeight = CGFloat(rows) * cellHeight + CGFloat(rows - 1) * rowGap

        let cardWidth = pageWidth + sideInset * 2
        let cardHeight = chrome + pageHeight
        let searchWidth = min(max((cardWidth * 0.26).rounded(), 320), 460)

        return LaunchpadGridMetrics(columns: columns, rows: rows,
                                    cellWidth: cellWidth, cellHeight: cellHeight,
                                    iconSize: icon, labelSize: label,
                                    columnGap: columnGap, rowGap: rowGap,
                                    pageWidth: pageWidth, pageHeight: pageHeight,
                                    sideInset: sideInset,
                                    cardWidth: cardWidth, cardHeight: cardHeight,
                                    searchWidth: searchWidth)
    }

    /// Convenience for AppKit callers: the same numbers the view computes from its tokens.
    static func make(for size: CGSize, density: LaunchpadDensity, style: SurfaceStyle) -> LaunchpadGridMetrics {
        make(for: size, density: density, labelSize: style.type.size(12), topInset: style.screen.safeArea.top)
    }
}
