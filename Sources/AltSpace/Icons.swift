// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// One place for every SF Symbol the app uses. Semantic names keep weight, scale and
/// rendering mode consistent, so an icon reads as a button and not as decoration.
enum Icon: String {
    // Spaces and navigation
    case spaces = "rectangle.on.rectangle"
    case space = "rectangle.dashed"
    case window = "macwindow"
    case windows = "square.on.square"
    case display = "display"
    case current = "largecircle.fill.circle"
    case next = "chevron.right"
    case previous = "chevron.left"
    case back = "arrow.uturn.backward"
    case send = "arrow.right.square"
    case jump = "arrow.turn.down.right"

    // Editing
    case rename = "pencil"
    case color = "paintpalette"
    case symbol = "sparkles"
    case note = "text.alignleft"
    case search = "magnifyingglass"
    case clear = "xmark.circle.fill"
    case close = "xmark"
    case confirm = "checkmark"
    case more = "ellipsis"

    // State
    case ok = "checkmark.circle.fill"
    case missing = "circle"
    case warning = "exclamationmark.triangle.fill"
    case info = "info.circle"
    case permission = "hand.raised.fill"
    case lock = "lock.fill"
    case time = "clock"
    case agent = "terminal"
    case waiting = "hourglass"

    // Window management
    case move = "arrow.up.and.down.and.arrow.left.and.right"
    case layout = "rectangle.3.group"
    case restore = "arrow.counterclockwise"
    case save = "square.and.arrow.down"
    case profile = "person.crop.square"
    case rule = "slider.horizontal.3"
    case appearance = "paintbrush.pointed"
    case snap = "rectangle.split.2x1"
    case modules = "square.grid.2x2"
    case about = "info.square"

    // Settings sidebar
    case general = "gearshape"
    case keyboard = "keyboard"
    case displays = "display.2"
    case switcher = "rectangle.stack"
    case launchpad = "square.grid.3x3.fill"
    case diagnostics = "stethoscope"
    case aboutCircle = "info.circle.fill"
    case palette = "paintbrush.fill"
    case profiles = "person.crop.rectangle.stack"
    case shield = "checkmark.shield.fill"
    case chevronDown = "chevron.down"
}

struct IconView: View {
    let icon: Icon
    var size: CGFloat = 12
    var weight: Font.Weight = .semibold
    var color: Color = .primary

    init(_ icon: Icon, size: CGFloat = 12, weight: Font.Weight = .semibold, color: Color = .primary) {
        self.icon = icon
        self.size = size
        self.weight = weight
        self.color = color
    }

    var body: some View {
        Image(systemName: icon.rawValue)
            .font(.system(size: size, weight: weight))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// A pressed-style control that always pairs one symbol with one verb. `label` is English source
/// text, shown through `loc`.
struct IconButton: View {
    let icon: Icon
    let label: String
    var tint: Color = .white
    var background: Color = .white.opacity(0.08)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                IconView(icon, size: 11, color: tint)
                Text(loc(label))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .glassSurface(radius: 7, tint: tint.opacity(0.10), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(loc(label)))
    }
}
