import SwiftUI
import AppKit

/// ⌃Space: a compact list of Spaces. Type a few letters, press Return, you are there.
struct QuickSwitchView: View {
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @FocusState private var focused: Bool
    @State private var appeared = false
    @Environment(\.colorScheme) private var scheme

    private var matches: [SpaceRef] {
        let query = model.filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return Array(model.spaces.prefix(8)) }
        return Array(model.visibleSpaces.prefix(8))
    }

    var body: some View {
        VStack(spacing: 0) {
            search

            Hairline()

            VStack(spacing: 1) {
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, space in
                    row(space, index: index)
                }
            }
            .padding(6)

            Spacer(minLength: 0)

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PanelSurface(accent: currentColor))
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.985)
        .animation(.easeOut(duration: 0.2), value: appeared)
        .onAppear {
            model.refresh()
            model.filter = ""
            model.selection = 0
            withAnimation(.easeOut(duration: 0.2)) { appeared = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
        }
    }

    private var currentColor: Color {
        if let space = model.currentSpace { return store.color(for: space) }
        return Store.palette[0]
    }

    // MARK: - Search

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.48))

            TextField("Go to a Space…", text: $model.filter)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .regular))
                .tint(Color.accentColor)
                .focused($focused)
                .onSubmit { commit() }

            if !model.filter.isEmpty {
                Button {
                    model.filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.35))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            KeyCap(text: "esc")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    // MARK: - Rows

    private func row(_ space: SpaceRef, index: Int) -> some View {
        let selected = index == model.selection
        let color = store.color(for: space)

        return HStack(spacing: 10) {
            Text("\(space.number)")
                .font(Design.Typeface.number)
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(color.opacity(scheme == .dark ? 0.30 : 0.24))
                )

            Image(systemName: store.symbol(for: space))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 17)

            Text(store.name(for: space))
                .font(Design.Typeface.emphasis)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(Design.cleanDisplayName(space.displayName))
                .font(Design.Typeface.caption)
                .foregroundStyle(.primary.opacity(0.46))
                .lineLimit(1)

            if space.id == model.currentSpace?.id {
                HStack(spacing: 4) {
                    Circle().fill(color).frame(width: 4, height: 4)
                    Text("here")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.62))
                }
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            } else {
                Color.clear.frame(width: 36, height: 1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.primary.opacity(scheme == .dark ? 0.09 : 0.055) : .clear)
        )
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: 18)
                    .padding(.leading, 2)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? color.opacity(0.5) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.switchTo(space) }
        .onHover { inside in if inside { model.selection = index } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(store.name(for: space)), Desktop \(space.number)\(space.id == model.currentSpace?.id ? ", current Space" : "")")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    KeyCap(text: "↑↓")
                    Text("navigate")
                        .font(Design.Typeface.caption)
                        .foregroundStyle(.primary.opacity(0.5))
                }
                HStack(spacing: 5) {
                    KeyCap(text: "↵")
                    Text("go")
                        .font(Design.Typeface.caption)
                        .foregroundStyle(.primary.opacity(0.5))
                }
                Spacer()
                Text(matches.count == 1 ? "1 Space" : "\(matches.count) Spaces")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
        }
    }

    private func commit() {
        guard matches.indices.contains(model.selection) else {
            if let first = matches.first { model.switchTo(first) }
            return
        }
        model.switchTo(matches[model.selection])
    }
}
