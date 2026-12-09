import SwiftUI
import AppKit

struct OverviewView: View {
    @ObservedObject private var model = SpacesModel.shared
    @ObservedObject private var store = Store.shared
    @FocusState private var filterFocused: Bool
    @State private var renaming: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.08))
            if !CGPreflightScreenCaptureAccess() {
                PermissionBanner(needsAccessibility: false, needsScreen: true) {
                    CGRequestScreenCaptureAccess()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
            }
            content
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Design.backdrop)
        .background(Color.black.opacity(0.55))
        .onAppear {
            model.filter = ""
            model.selection = 0
            model.refresh()
            model.prefetchThumbnails()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { filterFocused = true }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("Spaces")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                TextField("Search Spaces, apps or window titles", text: $model.filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($filterFocused)
                    .onSubmit { switchToSelected() }
                if !model.filter.isEmpty {
                    Button {
                        model.filter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: 330, alignment: .leading)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Spacer()

            HStack(spacing: 8) {
                KeyCap(text: "↵")
                Text("go").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                KeyCap(text: "double-click name")
                Text("rename").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                KeyCap(text: "esc")
                Text("close").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(groupedDisplays, id: \.uuid) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        if model.displays.count > 1 {
                            Text(group.name.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .kerning(0.8)
                                .foregroundStyle(.white.opacity(0.35))
                                .padding(.horizontal, 2)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: Design.gap)],
                                  spacing: Design.gap) {
                            ForEach(group.spaces) { space in
                                SpaceCard(
                                    space: space,
                                    isCurrent: space.id == model.currentSpace?.id,
                                    isSelected: model.visibleSpaces.firstIndex(of: space) == model.selection,
                                    windows: model.cardWindows(for: space),
                                    name: store.name(for: space),
                                    color: store.color(for: space),
                                    symbol: store.symbol(for: space),
                                    renaming: $renaming
                                )
                                .onTapGesture { model.switchTo(space) }
                                .onHover { inside in
                                    if inside, let index = model.visibleSpaces.firstIndex(of: space) {
                                        model.selection = index
                                    }
                                }
                                .contextMenu {
                                    Button("Switch to this Space") { model.switchTo(space) }
                                    Button("Send the front window here") { _ = model.moveFrontWindow(to: space) }
                                }
                            }
                        }
                    }
                }
                if model.visibleSpaces.isEmpty {
                    Text("No Space matches “\(model.filter)”.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(22)
        }
    }

    private var groupedDisplays: [(uuid: String, name: String, spaces: [SpaceRef])] {
        let visible = model.visibleSpaces
        return model.displays.map { display in
            (display.uuid, display.name, visible.filter { $0.displayUUID == display.uuid })
        }
        .filter { !$0.spaces.isEmpty }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("\(model.spaces.count) Spaces · \(model.windows.count) windows")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
            Spacer()
            HStack(spacing: 6) {
                KeyCap(text: "⌃⌥1–0")
                Text("jump").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                KeyCap(text: "⌃Space")
                Text("type a name").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(.black.opacity(0.25))
    }

    private func switchToSelected() {
        let visible = model.visibleSpaces
        guard visible.indices.contains(model.selection) else { return }
        model.switchTo(visible[model.selection])
    }
}
