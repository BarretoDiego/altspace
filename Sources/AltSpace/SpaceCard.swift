import SwiftUI
import AppKit

/// A rounded card per Space: its colour, the real layout of its windows as thumbnails,
/// and its name. This is the heart of the overview.
struct SpaceCard: View {
    let space: SpaceRef
    let isCurrent: Bool
    let isSelected: Bool
    let windows: [WindowInfo]
    let name: String
    let color: Color
    let symbol: String
    @Binding var renaming: String?

    @ObservedObject private var thumbs = Thumbnails.shared
    @State private var draft: String = ""

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            background
            thumbnails
            overlayChrome
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .strokeBorder(isSelected ? Color.white : color.opacity(isCurrent ? 0.9 : 0.25),
                              lineWidth: isSelected ? 2.5 : (isCurrent ? 1.5 : 1))
        )
        .shadow(color: .black.opacity(isSelected ? 0.45 : 0.2), radius: isSelected ? 16 : 8, y: 4)
        .scaleEffect(isSelected ? 1.02 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isSelected)
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: [color.opacity(0.55), color.opacity(0.18), .black.opacity(0.62)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            LinearGradient(colors: [.black.opacity(0.0), .black.opacity(0.28)],
                           startPoint: .center, endPoint: .bottom)
        }
    }

    /// Windows keep their real relative positions, so a glance reads as the desktop itself.
    private var thumbnails: some View {
        GeometryReader { geo in
            let union = windows.reduce(CGRect.null) { $0.union($1.frame) }
            let bounds = union.isNull || union.width < 1 ? CGRect(x: 0, y: 0, width: 1, height: 1) : union
            ZStack(alignment: .topLeading) {
                ForEach(windows) { window in
                    Group {
                        if let image = thumbs.image(for: window.id) {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.35))
                                if let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 22, height: 22)
                                        .opacity(0.85)
                                }
                            }
                        }
                    }
                            .frame(width: max(28, window.frame.width / bounds.width * geo.size.width),
                                   height: max(20, window.frame.height / bounds.height * geo.size.height))
                            .offset(x: (window.frame.minX - bounds.minX) / bounds.width * geo.size.width,
                                    y: (window.frame.minY - bounds.minY) / bounds.height * geo.size.height)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                }
            }
            .padding(10)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }

    private var overlayChrome: some View {
        VStack {
            HStack {
                if isCurrent {
                    Text("Current")
                        .font(.system(size: 9, weight: .bold))
                        .textCase(.uppercase)
                        .kerning(0.4)
                        .foregroundStyle(.black.opacity(0.8))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.9), in: Capsule())
                }
                Spacer()
                Text("\(space.number)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.35), in: Capsule())
            }
            .padding(10)
            Spacer()
            label
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            if renaming == space.key {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 120)
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
            } else {
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.45), in: Capsule())
        .padding(9)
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

    private func commitRename() {
        Store.shared.rename(space, to: draft)
        renaming = nil
    }
}
