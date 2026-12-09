import SwiftUI
import AppKit

/// ⌃Space: a Spotlight-style box for Spaces. Type a few letters of a name, press Return.
struct QuickSwitchView: View {
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @FocusState private var focused: Bool

    private var matches: [SpaceRef] {
        let query = model.filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return Array(model.spaces.prefix(8)) }
        return Array(model.visibleSpaces.prefix(8))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                TextField("Go to a Space…", text: $model.filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .regular, design: .rounded))
                    .focused($focused)
                    .onSubmit { commit() }
                if !model.filter.isEmpty {
                    Text("Return")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 54)

            if !matches.isEmpty {
                Divider().overlay(.white.opacity(0.08))
                VStack(spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, space in
                        row(space, index: index)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 460)
        .background(Design.backdrop)
        .background(Color.black.opacity(0.6))
        .overlay(alignment: .bottomTrailing) {
            Text("⌃Space")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.25))
                .padding(8)
        }
        .onAppear {
            model.refresh()
            model.filter = ""
            model.selection = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
        }
    }

    private func row(_ space: SpaceRef, index: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(space.number)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 20, height: 18)
                .background(store.color(for: space).opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
            Image(systemName: store.symbol(for: space))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(store.color(for: space))
                .frame(width: 16)
            Text(store.name(for: space))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
            Spacer()
            Text("Desktop \(space.number)")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.35))
            if space.id == model.currentSpace?.id {
                Text("here")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.white.opacity(0.1), in: Capsule())
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(index == model.selection ? .white.opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { model.switchTo(space) }
        .onHover { inside in if inside { model.selection = index } }
    }

    private func commit() {
        guard matches.indices.contains(model.selection) else {
            if let first = matches.first { model.switchTo(first) }
            return
        }
        model.switchTo(matches[model.selection])
    }
}
