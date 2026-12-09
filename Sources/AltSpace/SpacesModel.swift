import Foundation
import AppKit
import SwiftUI

/// Everything the three panels read: the Space topology, the windows on each Space,
/// and the metadata the user gave each Space.
final class SpacesModel: ObservableObject {
    static let shared = SpacesModel()

    @Published private(set) var displays: [DisplaySpaces] = []
    @Published private(set) var spaces: [SpaceRef] = []
    @Published private(set) var windows: [WindowInfo] = []
    @Published var filter: String = ""
    @Published var selection: Int = 0

    private var windowSpaceMap: [CGWindowID: [CGSSpaceID]] = [:]
    private var timer: Timer?

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard Panels.shared.isVisible else { return }
            self?.refresh()
            self?.prefetchThumbnails()
        }
    }

    // MARK: - State

    var currentSpace: SpaceRef? {
        for display in displays {
            if let space = spaces.first(where: { $0.id == display.currentSpaceID }) { return space }
        }
        return nil
    }

    func windows(on space: SpaceRef) -> [WindowInfo] {
        windows.filter { $0.spaceIDs.contains(space.id) }
    }

    var visibleSpaces: [SpaceRef] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return spaces }
        return spaces.filter { space in
            let name = Store.shared.name(for: space).lowercased()
            if name.contains(query) { return true }
            if String(space.number) == query { return true }
            return windows(on: space).contains { window in
                window.app.lowercased().contains(query) || window.title.lowercased().contains(query)
            }
        }
    }

    func filteredWindows() -> [WindowInfo] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return windows }
        return windows.filter {
            $0.title.lowercased().contains(query) || $0.app.lowercased().contains(query)
        }
    }

    // MARK: - Refresh

    func refresh() {
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        let map = CGS.shared.windowSpaceMap(spaceIDs: spaces.map(\.id))
        let windows = CGS.shared.windows(spaceMap: map)
        self.displays = displays
        self.spaces = spaces
        self.windowSpaceMap = map
        self.windows = windows
        if selection >= visibleSpaces.count { selection = max(0, visibleSpaces.count - 1) }
    }

    // MARK: - Actions

    func switchTo(_ space: SpaceRef, follow: Bool = false) {
        _ = CGS.shared.switchTo(spaceID: space.id, on: space.displayUUID)
        refresh()
        Panels.shared.closeAll()
    }

    func switchTo(number: Int) {
        guard let space = spaces.first(where: { $0.number == number }) else { return }
        switchTo(space)
    }

    func focus(_ window: WindowInfo) {
        // Give the Space switch a moment to land before raising the window.
        Panels.shared.closeAll()
        if let target = spaces.first(where: { window.spaceIDs.contains($0.id) }) {
            if CGS.shared.currentSpaceID(on: target.displayUUID) != target.id {
                _ = CGS.shared.switchTo(spaceID: target.id, on: target.displayUUID)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    CGS.shared.focus(window: window, spaces: self.spaces)
                }
                return
            }
        }
        CGS.shared.focus(window: window, spaces: spaces)
    }

    func moveFrontWindow(to space: SpaceRef) -> Bool {
        guard let window = CGS.shared.frontWindow() else { return false }
        let result = CGS.shared.move(windowID: window.id, to: space.id)
        refresh()
        return result == 0
    }

    // MARK: - Thumbnails

    /// The windows worth showing on a Space card: the biggest few, top-most first.
    func cardWindows(for space: SpaceRef, limit: Int = 4) -> [WindowInfo] {
        let list = windows(on: space)
        return Array(list.prefix(limit))
    }

    func prefetchThumbnails(maxPixels: CGFloat = 900) {
        let ids = spaces.flatMap { cardWindows(for: $0).map(\.id) }
        Thumbnails.shared.refresh(ids, maxPixels: maxPixels) { [weak self] in
            self?.objectWillChange.send()
        }
    }
}
