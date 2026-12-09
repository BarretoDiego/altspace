import SwiftUI
import AppKit

/// ⌥Tab: every window, not only every app — AltTab's job, merged with Spacepal's map of
/// which Space each window lives on.
struct WindowSwitcherView: View {
    /// When set, only this app's windows are listed (App Exposé).
    var appFilter: pid_t? = nil
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @ObservedObject private var thumbs = Thumbnails.shared
    @FocusState private var focused: Bool

    private var rows: [WindowInfo] {
        let all = model.filteredWindows()
        guard let appFilter else { return all }
        return all.filter { $0.pid == appFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.08))
            grid
            footer
        }
        .frame(width: 940, height: 600)
        .background(PanelSurface())
        .onAppear {
            model.filter = ""
            model.selection = 0
            model.refresh()
            prefetch()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Windows")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                TextField("Filter by app or title", text: $model.filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($focused)
                    .onSubmit { commit() }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(width: 260, alignment: .leading)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Spacer()
            Text("\(rows.count) windows on \(model.spaces.count) Spaces")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 330), spacing: 12)], spacing: 12) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, window in
                    card(window, index: index)
                }
                if rows.isEmpty {
                    Text("No window matches “\(model.filter)”.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
            }
            .padding(16)
        }
    }

    private func card(_ window: WindowInfo, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(colors: [.white.opacity(0.07), .white.opacity(0.02)],
                               startPoint: .top, endPoint: .bottom)
                if let image = Thumbnails.shared.image(for: window.id) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.white.opacity(0.18))
                }
            }
            .frame(height: 132)
            .clipped()

            HStack(spacing: 7) {
                Image(nsImage: appIcon(for: window))
                    .resizable()
                    .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(window.title.isEmpty ? window.app : window.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle(for: window))
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(index == model.selection ? Color.accentColor : Color.white.opacity(0.08),
                              lineWidth: index == model.selection ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.focus(window) }
        .onHover { inside in if inside { model.selection = index } }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            KeyCap(text: "↵")
            Text("switch and bring the window along").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
            Spacer()
            KeyCap(text: "⌃⌥F")
            Text("find any window").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.25))
    }

    private func subtitle(for window: WindowInfo) -> String {
        if let space = model.spaces.first(where: { window.spaceIDs.contains($0.id) }) {
            let name = store.name(for: space)
            let current = space.id == model.currentSpace?.id
            return current ? "\(window.app) · this Space" : "\(window.app) · \(name)"
        }
        return window.app
    }

    private func appIcon(for window: WindowInfo) -> NSImage {
        NSRunningApplication(processIdentifier: window.pid)?.icon
            ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
    }

    private func commit() {
        guard rows.indices.contains(model.selection) else {
            if let first = rows.first { model.focus(first) }
            return
        }
        model.focus(rows[model.selection])
    }

    private func prefetch() {
        let ids = Array(rows.prefix(24).map(\.id))
        Thumbnails.shared.refresh(ids, maxPixels: 700) { [weak model] in
            model?.objectWillChange.send()
        }
    }
}
