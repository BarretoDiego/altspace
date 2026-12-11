// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// The shots `--render-screenshots` writes. Names are fixed: README.md, README.pt-BR.md and the
/// site reference them (`docs/assets/screenshots/<name>[-pt-BR].png`).
enum ScreenshotScenes {
    /// The theme every surface is drawn with: the default Glass preset, in memory.
    @MainActor static let store = AppearanceStore(fileURL: nil, appearance: AppearancePresets.appearance(for: .glass),
                                                  system: SystemAccessibility.none)

    static let screen = AppearanceScreen(size: ScreenshotRenderer.screen, backingScale: 2)

    /// Printed after the run (what could not be drawn as intended).
    static var notes: [String] = []

    @MainActor
    static func all() -> [ScreenshotRenderer.Shot] {
        let full = ScreenshotRenderer.screen
        let scale = ScreenshotRenderer.fullScreenScale
        return [
            .init(name: "overview", size: full, scale: scale, dark: true) { AnyView(overview()) },
            .init(name: "expose", size: full, scale: scale, dark: true) { AnyView(ScreenshotExpose.view(.allWindows)) },
            .init(name: "app-expose", size: full, scale: scale, dark: true) {
                AnyView(ScreenshotExpose.view(.application(ScreenshotFixtures.App.safari.pid)))
            },
            .init(name: "switcher", size: full, scale: scale, dark: true) { AnyView(ScreenshotPanels.switcher()) },
            .init(name: "mission-control", size: full, scale: scale, dark: true) { AnyView(missionControl(drag: false)) },
            .init(name: "launchpad", size: full, scale: scale, dark: true) { AnyView(ScreenshotLaunchpad.view(grouped: false)) },
            .init(name: "launchpad-groups", size: full, scale: scale, dark: true) { AnyView(ScreenshotLaunchpad.view(grouped: true)) },
            .init(name: "snap", size: full, scale: scale, dark: true) { AnyView(missionControl(drag: true)) },
            .init(name: "environments", size: ScreenshotPanels.settingsCanvas, scale: 2, dark: false) {
                AnyView(ScreenshotPanels.settings(section: "environments"))
            },
            .init(name: "settings", size: ScreenshotPanels.settingsCanvas, scale: 2, dark: false) {
                AnyView(ScreenshotPanels.settings(section: "general"))
            },
            .init(name: "menu-bar", size: ScreenshotPanels.menuCanvas, scale: 2, dark: true) { AnyView(ScreenshotPanels.menuBar()) },
        ]
    }

    /// Per-shot state on the shared sample models, set right before that shot renders.
    @MainActor
    static func willRender(_ name: String) {
        SpacesModel.shared.filter = ""
        SpacesModel.shared.selection = ScreenshotFixtures.currentDesktop
    }

    // MARK: - Spaces overview

    @MainActor
    static func overview() -> some View {
        ZStack {
            ScreenshotFrost(dark: true, strength: store.surface(.overview, screen: screen).materialStrength)
            OverviewView(displayUUID: ScreenshotFixtures.displayUUID)
                .appearanceScope(.overview, screen: screen)
                .environment(\.appearanceHostFrosts, true)
        }
        .environment(\.appearance, store)
    }

    // MARK: - Mission Control

    @MainActor
    static func missionControl(drag: Bool) -> some View {
        let content = missionControlContent()
        let state = MissionControlState()
        state.reset(selected: content.currentID, keyDisplay: content.displayUUID)
        if drag, let current = content.current, let window = current.windows.first {
            state.windowDrag = snapDrag(window: window, content: content)
            state.layer = .edges
        }
        return ZStack {
            ScreenshotFrost(dark: true, strength: store.surface(.overview, screen: screen).materialStrength)
            MissionControlView(content: content, state: state, actions: .inert)
        }
        .appearanceScope(.overview, screen: screen)
        .environment(\.appearance, store)
        .environment(\.appearanceHostFrosts, true)
    }

    @MainActor
    private static func missionControlContent() -> MissionControlContent {
        let infos = ScreenshotFixtures.windowInfos()
        let spaces = zip(ScreenshotFixtures.spaceRefs(), ScreenshotFixtures.desktops).map { ref, desktop in
            let windows = infos.filter { $0.spaceIDs.contains(ref.id) }
            return MissionControlContent.Space(ref: ref, name: desktop.name, color: Color(hex: desktop.color) ?? .blue,
                                               windows: windows, miniature: Array(windows.prefix(6)))
        }
        let label = String(localized: "Display \(1) · \(ScreenshotFixtures.displayName)")
        return MissionControlContent(displayUUID: ScreenshotFixtures.displayUUID, displayLabel: label, spaces: spaces,
                                     currentID: spaces[ScreenshotFixtures.currentDesktop].id,
                                     bounds: ScreenshotFixtures.bounds, visible: ScreenshotFixtures.visible,
                                     snapVisible: ScreenshotFixtures.visible)
    }

    /// The front window dragged to the left edge: the real snap resolver picks the left half.
    @MainActor
    private static func snapDrag(window: WindowInfo, content: MissionControlContent) -> MissionControlWindowDrag {
        let visible = content.snapVisible
        let center = CGPoint(x: visible.minX + visible.width * 0.07, y: visible.midY)
        let zones = MissionControlSnap.zones(for: .edges, visible: visible, current: window.frame,
                                             gaps: content.gaps, options: content.snapOptions)
        let target = MissionControlSnap.target(center: center, visible: visible, current: window.frame, layer: .edges,
                                               gaps: content.gaps, options: content.snapOptions)
        let free = CGRect(x: center.x - window.frame.width / 2 + 120, y: center.y - window.frame.height / 2,
                          width: window.frame.width, height: window.frame.height)
        let pointer = CGPoint(x: center.x * 0.72 + screen.size.width * 0.14, y: center.y * 0.62 + 260)
        return MissionControlWindowDrag(
            window: window, isLive: true, displayUUID: content.displayUUID, originalFrame: window.frame,
            freeFrame: free, pointer: pointer, pointerGlobal: pointer, grab: CGSize(width: 40, height: 20),
            slot: nil, inDesk: true, target: target, zones: zones, lastSnapCenter: center)
    }
}
