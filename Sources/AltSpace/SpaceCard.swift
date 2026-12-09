import SwiftUI
import AppKit

/// A rounded card per Space: the real layout of its windows, its colour and its name.
/// Every dimension comes from the caller so all cards across displays stay identical.
struct SpaceCard: View {
    let space: SpaceRef
    let isCurrent: Bool
    let isSelected: Bool
    let windows: [WindowInfo]
    let name: String
    let color: Color
    let symbol: String
    /// The display's rectangle in Quartz coordinates. Windows are normalised against it, so a
    /// card reads as the real desktop even when only one small window is open.
    var canvas: CGRect? = nil
    @Binding var renaming: String?

    @ObservedObject private var thumbs = Thumbnails.shared
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            cardBackground
            previewLayer
            bottomScrim
            chrome
        }
        .aspectRatio(Design.cardAspect, contentMode: .fit)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: isSelected ? 2 : 1)
        )
        .overlay(
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.05 : 0.30), lineWidth: 0.5)
                .padding(0.5)
                .opacity(isSelected ? 0 : 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? (hovering || isSelected ? 0.42 : 0.22) : 0.16),
                radius: hovering || isSelected ? 20 : 10,
                y: hovering || isSelected ? 9 : 4)
        .shadow(color: isSelected ? color.opacity(0.45) : .clear, radius: 18)
        .offset(y: hovering && !isSelected ? -2 : 0)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: hovering)
        .animation(.easeOut(duration: 0.22), value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var borderColor: Color {
        if isSelected { return color }
        if hovering { return color.opacity(0.62) }
        return color.opacity(isCurrent ? 0.52 : 0.22)
    }

    // MARK: - Background

    private var cardBackground: some View {
        ZStack {
            shape.fill(
                LinearGradient(
                    colors: scheme == .dark
                        ? [color.opacity(0.30), color.opacity(0.10), Color.black.opacity(0.46)]
                        : [color.opacity(0.22), color.opacity(0.07), Color.white.opacity(0.55)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            LinearGradient(
                colors: [Color.white.opacity(scheme == .dark ? 0.07 : 0.34), .clear],
                startPoint: .top, endPoint: .center
            )
            if hovering {
                shape.fill(Color.primary.opacity(0.035))
            }
        }
    }

    /// A soft floor under the window previews so they sit on something, not in a void.
    private var bottomScrim: some View {
        LinearGradient(
            colors: [.clear, Color.black.opacity(windows.isEmpty ? 0.0 : 0.34)],
            startPoint: .center, endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    // MARK: - Window previews

    private var previewLayer: some View {
        GeometryReader { geo in
            let inset: CGFloat = 14
            let area = CGRect(x: inset, y: inset,
                              width: max(1, geo.size.width - inset * 2),
                              height: max(1, geo.size.height - inset * 2))
            let union = windows.reduce(CGRect.null) { $0.union($1.frame) }
            // Prefer the display's own rectangle; the union of windows is the fallback.
            let reference = (canvas?.width ?? 0) > 2 ? canvas! : union

            if windows.isEmpty || reference.isNull || reference.width < 2 || reference.height < 2 {
                emptyState
                    .frame(width: geo.size.width, height: geo.size.height)
            } else {
                // Fit the whole desktop inside the card instead of stretching it: windows keep
                // their real proportions, and the card keeps a calm margin.
                let scale = min(area.width / reference.width, area.height / reference.height)
                let width = reference.width * scale
                let height = reference.height * scale
                let originX = area.midX - width / 2
                let originY = area.midY - height / 2

                ZStack(alignment: .topLeading) {
                    ForEach(windows) { window in
                        windowThumb(window)
                            .frame(width: max(30, window.frame.width * scale),
                                   height: max(22, window.frame.height * scale))
                            .offset(x: originX + (window.frame.minX - reference.minX) * scale,
                                    y: originY + (window.frame.minY - reference.minY) * scale)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func windowThumb(_ window: WindowInfo) -> some View {
        if let image = thumbs.image(for: window.id) {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.38), radius: 6, y: 2)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.34))
                .overlay {
                    if let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 24, height: 24)
                            .opacity(0.9)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: 15, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                )
        }
    }

    private var emptyState: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(scheme == .dark ? 0.13 : 0.16),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 5])
                )
                .padding(16)

            VStack(spacing: 7) {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.primary.opacity(0.38))
                Text("No windows")
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.58))
                Text("An empty Space, ready for work.")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.42))
            }
        }
    }

    // MARK: - Chrome

    private var chrome: some View {
        VStack {
            HStack(alignment: .top) {
                if isCurrent {
                    currentBadge
                }
                Spacer(minLength: 8)
                Text("\(space.number)")
                    .font(Design.Typeface.number)
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(minWidth: 22, minHeight: 20)
                    .background(Capsule().fill(Color.black.opacity(0.32)))
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                namePill
                Spacer(minLength: 0)
            }
        }
        .padding(12)
    }

    private var currentBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 0.5))
            Text("Current")
                .font(.system(size: 9.5, weight: .semibold))
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(.white.opacity(0.94))
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(Color.black.opacity(0.30)))
        .glassCapsule(tint: color.opacity(0.18), interactive: false)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
    }

    private var namePill: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)

            if renaming == space.key {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .tint(color)
                    .frame(width: 120)
                    .focused($nameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
                    .onAppear { nameFocused = true }
            } else {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Color.black.opacity(0.34)))
        .glassCapsule(tint: color.opacity(0.22), interactive: false)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .onTapGesture(count: 2) {
            draft = name
            renaming = space.key
        }
        .contextMenu {
            Button("Rename…") {
                draft = name
                renaming = space.key
            }
            Menu("Colour") {
                ForEach(Array(Store.colorChoices.enumerated()), id: \.offset) { _, hex in
                    Button {
                        Store.shared.setColor(space, hex: hex)
                    } label: {
                        Text(hex.map { $0 } ?? "Default")
                    }
                }
            }
            Menu("Icon") {
                ForEach(Store.symbolChoices, id: \.self) { candidate in
                    Button {
                        Store.shared.setSymbol(space, symbol: candidate)
                    } label: {
                        Label(candidate, systemImage: candidate)
                    }
                }
            }
        }
    }

    private var accessibilityText: String {
        var parts = [name, "Desktop \(space.number)"]
        parts.append(windows.isEmpty ? "empty Space" : "\(windows.count) windows")
        if isCurrent { parts.append("current Space") }
        parts.append(Design.cleanDisplayName(space.displayName))
        return parts.joined(separator: ", ")
    }

    private func commitRename() {
        Store.shared.rename(space, to: draft)
        renaming = nil
    }
}
