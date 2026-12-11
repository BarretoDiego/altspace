// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The smaller surfaces: the window switcher over a desktop, the Settings window, and the menu
/// bar menu.
enum ScreenshotPanels {
    // MARK: - Switcher

    @MainActor
    static func switcher() -> some View {
        let session = switcherSession()
        // ⌥Tab pressed once: the previous window is selected, as in the real thing.
        session.select(index: 1)
        let size = session.layout.panelSize
        let style = ScreenshotScenes.store.surface(.switcher, screen: ScreenshotScenes.screen)
        let shape = RoundedRectangle(cornerRadius: style.panelRadius, style: .continuous)
        let desktop = ScreenshotFixtures.windows.filter { $0.desktop == ScreenshotFixtures.currentDesktop }.reversed()
        return ZStack {
            ScreenshotDesktop(windows: Array(desktop))
            ScreenshotFrost(dark: style.isDark, strength: style.materialStrength)
                .frame(width: ScreenshotRenderer.screen.width, height: ScreenshotRenderer.screen.height)
                .frame(width: size.width, height: size.height)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.45), radius: 40, y: 18)
            SwitcherRootView(session: session)
                .frame(width: size.width, height: size.height)
                .clipShape(shape)
                .environment(\.appearanceHostFrosts, true)
        }
        .environment(\.appearance, ScreenshotScenes.store)
    }

    @MainActor
    private static func switcherSession() -> SwitcherSession {
        let refs = ScreenshotFixtures.spaceRefs()
        let current = refs[ScreenshotFixtures.currentDesktop].id
        // Most recently used first: the current desktop's windows, then the others.
        let ordered = ScreenshotFixtures.windows.sorted { a, b in
            let ka = a.desktop == ScreenshotFixtures.currentDesktop ? -1 : a.desktop
            let kb = b.desktop == ScreenshotFixtures.currentDesktop ? -1 : b.desktop
            return ka < kb
        }
        let windows = ordered.enumerated().map { index, window -> SwitcherWindow in
            let space = refs[window.desktop].id
            return SwitcherWindow(id: window.id, pid: window.app.pid, appName: window.app.name, bundleID: window.app.bundleID,
                                  title: window.title, frame: window.frame, spaceIDs: [space], isMinimized: false,
                                  isHidden: false, isFullscreen: false, isOnscreen: space == current,
                                  displayUUID: ScreenshotFixtures.displayUUID, zIndex: index)
        }
        let snapshot = SwitcherSnapshot(windows: windows, spaces: refs, displays: [ScreenshotFixtures.display()],
                                        frontWindowID: windows.first?.id, frontPID: windows.first?.pid, regularApps: [])
        return SwitcherSession(trigger: .windows, appFilter: nil, style: .thumbnails, snapshot: snapshot,
                               screenFrame: ScreenshotFixtures.bounds, panelDisplayUUID: ScreenshotFixtures.displayUUID)
    }

    // MARK: - Settings

    static let settingsWindow = CGSize(width: 860, height: 620)
    static let settingsCanvas = CGSize(width: 1040, height: 780)

    @MainActor
    static func settings(section: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            ScreenshotWallpaper()
            ZStack(alignment: .topLeading) {
                // What the sidebar's behind-window material would sample, light.
                Color(nsColor: .windowBackgroundColor)
                ScreenshotFrost(dark: false, strength: 1)
                    .frame(width: ScreenshotRenderer.screen.width, height: ScreenshotRenderer.screen.height)
                    .frame(width: SettingsLayout.sidebarWidth, height: settingsWindow.height, alignment: .topLeading)
                    .clipped()
                SettingsView(section: section)
                TrafficLights()
                    .padding(.leading, 20)
                    .padding(.top, (SettingsLayout.toolbar - 12) / 2)
            }
            .frame(width: settingsWindow.width, height: settingsWindow.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 36, y: 18)
        }
        .environment(\.colorScheme, .light)
    }

    // MARK: - Menu bar

    static let menuCanvas = CGSize(width: 940, height: 660)

    @MainActor
    static func menuBar() -> some View {
        let menu = NSMenu()
        menu.autoenablesItems = false
        StatusItemController.shared.menuNeedsUpdate(menu)
        let spaces = menu.items.first { $0.submenu != nil && $0.title == String(localized: "Spaces") }
        let current = SpacesModel.shared.currentSpace
        return ScreenshotMenuBarScene(menu: menu, open: spaces,
                                      statusTitle: current.map { Store.shared.name(for: $0) } ?? "AltSpace",
                                      statusSymbol: current.map { Store.shared.symbol(for: $0) } ?? "rectangle.on.rectangle",
                                      statusColor: current.map { Store.shared.color(for: $0) } ?? .blue)
    }
}

/// The three window buttons, drawn where the Settings window's toolbar puts them.
struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34))
            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18))
            Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25))
        }
        .frame(width: 52, height: 12)
    }
}
