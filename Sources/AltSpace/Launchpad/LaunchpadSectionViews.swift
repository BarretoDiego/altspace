// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Section header

/// A full-width divider row: the section's name in small semibold caps, a hairline, and the
/// number of apps. "continued" marks the repeat of a header at the top of the next page.
struct LaunchpadSectionHeader: View {
    let title: String
    let count: Int
    let continued: Bool
    /// An app is being dragged over this group.
    let highlighted: Bool
    /// An empty group: says where apps go instead of a count.
    let showsDropHint: Bool
    /// Scroll layout: the header is pinned over scrolling cells, so it gets its own backing.
    let pinned: Bool
    /// Non-nil while the group's name is being edited here.
    let renameDraft: Binding<String>?
    let renameFocus: FocusState<Bool>.Binding
    let onCommitRename: () -> Void

    @SurfaceTokens(.overview) private var style
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 8) {
            if let renameDraft {
                TextField("Group name", text: renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(style.primaryText)
                    .focused(renameFocus)
                    .onSubmit(onCommitRename)
                    .padding(.horizontal, 8)
                    .frame(width: 220, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(style.controlFill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(style.accent.opacity(0.8), lineWidth: 1.5))
                    .accessibilityLabel("Group name")
            } else {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(highlighted ? style.accent : style.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
            if continued {
                Text("continued")
                    .font(.system(size: 10, weight: .medium))
                    .italic()
                    .foregroundStyle(style.tertiaryText)
                    .fixedSize()
            }
            Rectangle()
                .fill(highlighted ? style.accent.opacity(0.7) : style.foreground.opacity(style.isDark ? 0.16 : 0.12))
                .frame(height: highlighted ? 1.5 : max(1 / max(displayScale, 1), 0.5))
                .frame(maxWidth: .infinity)
            if showsDropHint {
                Text("Drag apps here")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(highlighted ? style.accent : style.tertiaryText)
                    .fixedSize()
            } else if count > 0, !continued {
                Text(count, format: .number)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(style.tertiaryText)
                    .fixedSize()
            }
        }
        .padding(.horizontal, pinned ? 10 : 2)
        .frame(height: LaunchpadGridMetrics.sectionHeaderHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ZStack {
                if pinned { shape.fill(style.opaqueBackground.opacity(style.isDark ? 0.9 : 0.94)) }
                if highlighted { shape.fill(style.accent.opacity(0.12)) }
            }
        }
        .contentShape(Rectangle())
        .animation(style.motion.ease(0.12), value: highlighted)
        .accessibilityElement(children: renameDraft == nil ? .ignore : .contain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(continued ? String(localized: "\(title), continued") : title)
    }
}

// MARK: - Scrubber (Scroll layout)

/// The index along the trailing edge, like Contacts: click or drag to jump to a section. Quiet
/// until the pointer is over it, then it grows a backing and (for category or group names)
/// shows the full labels.
struct LaunchpadScrubber: View {
    let entries: [LaunchpadIndex.Entry]
    /// Single letters (A–Z) are always visible; longer names show as dots until hovered.
    let letters: Bool
    /// The section that holds the keyboard highlight, drawn in the accent.
    let current: Int?
    let onJump: (Int) -> Void

    @SurfaceTokens(.overview) private var style
    @State private var hovering = false
    @State private var dragging = false
    @State private var lastEntry: Int?

    private static let verticalPadding: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let rowHeight = LaunchpadIndex.entryHeight(count: entries.count,
                                                       available: proxy.size.height - Self.verticalPadding * 2 - 16,
                                                       preferred: letters ? 15 : 20)
            let expanded = hovering || dragging
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(entries) { entry in
                    row(entry, height: rowHeight, expanded: expanded)
                }
            }
            .padding(.vertical, Self.verticalPadding)
            .padding(.horizontal, expanded ? 8 : 4)
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                shape.fill(style.opaqueBackground.opacity(expanded ? (style.isDark ? 0.92 : 0.96) : 0))
                    .overlay(shape.strokeBorder(style.border.opacity(expanded ? 0.6 : 0), lineWidth: 1))
                    .shadow(color: .black.opacity(expanded ? 0.12 : 0), radius: 6, y: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        dragging = true
                        pick(at: value.location.y - Self.verticalPadding, rowHeight: rowHeight)
                    }
                    .onEnded { _ in
                        dragging = false
                        lastEntry = nil
                    }
            )
            .onHover { hovering = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .animation(style.motion.spring(response: 0.24) ?? style.motion.ease(0.1), value: expanded)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Section index")
    }

    private func row(_ entry: LaunchpadIndex.Entry, height: CGFloat, expanded: Bool) -> some View {
        let isCurrent = current == entry.section && entry.exists
        let color = isCurrent ? style.accent : (entry.exists ? style.secondaryText : style.quaternaryText)
        return HStack(spacing: 6) {
            if letters {
                Text(entry.label)
                    .font(.system(size: expanded ? 11.5 : 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color)
                    .frame(width: 16)
            } else if expanded {
                Text(entry.label)
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .frame(maxWidth: 170, alignment: .trailing)
                    .transition(.opacity)
            } else {
                // Category and group names are too long for the rail: one tick per section,
                // with the name shown while the person hovers or drags along it.
                Capsule()
                    .fill(color)
                    .frame(width: isCurrent ? 12 : 9, height: isCurrent ? 3 : 2.5)
                    .frame(width: 16)
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.label)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onJump(entry.section) }
    }

    private func pick(at y: CGFloat, rowHeight: CGFloat) {
        guard let index = LaunchpadIndex.entry(at: y, entryHeight: rowHeight, count: entries.count),
              index != lastEntry else { return }
        lastEntry = index
        onJump(entries[index].section)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

// MARK: - Jump bar (Pages layout)

/// A compact row of letters (A–Z) or section chips in the footer; a click turns to the page that
/// holds the section. The sections on the current page are highlighted.
struct LaunchpadJumpBar: View {
    let entries: [LaunchpadIndex.Entry]
    let letters: Bool
    let highlighted: Set<Int>
    let width: CGFloat
    let onJump: (Int) -> Void

    @SurfaceTokens(.overview) private var style

    /// Room the bar wants before the footer clamps it.
    static func idealWidth(for entries: [LaunchpadIndex.Entry], letters: Bool) -> CGFloat {
        if letters { return CGFloat(entries.count) * LaunchpadGridMetrics.jumpEntryWidth }
        return entries.reduce(0) { $0 + min(170, CGFloat($1.label.count) * 6.6 + 24) + 4 }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: letters ? 0 : 4) {
                    ForEach(entries) { entry in
                        chip(entry).id(entry.id)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(width: width, height: 24)
            .onChange(of: highlighted) { _, value in
                // Keep the current page's first section in view when the bar scrolls.
                guard let first = entries.first(where: { value.contains($0.section) && $0.exists }) else { return }
                withAnimation(style.motion.ease(0.16)) { proxy.scrollTo(first.id, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    private func chip(_ entry: LaunchpadIndex.Entry) -> some View {
        let isOn = entry.exists && highlighted.contains(entry.section)
        return Button {
            onJump(entry.section)
        } label: {
            Group {
                if letters {
                    Text(entry.label)
                        .font(.system(size: 11, weight: isOn ? .bold : .semibold).monospacedDigit())
                        .foregroundStyle(isOn ? style.primaryText : (entry.exists ? style.secondaryText : style.quaternaryText))
                        .frame(width: LaunchpadGridMetrics.jumpEntryWidth, height: 22)
                        .background(Circle().fill(isOn ? style.selectedFill : .clear).frame(width: 20, height: 20))
                } else {
                    Text(entry.label)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(isOn ? style.primaryText : style.secondaryText)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: 170)
                        .frame(height: 22)
                        .background(Capsule().fill(isOn ? style.selectedFill : style.controlFill.opacity(0.6)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.label)
        .accessibilityLabel(entry.label)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .animation(style.motion.ease(0.14), value: isOn)
    }
}
