// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Exposé on sample windows. The real `ExposeDisplayView` draws it; the display model is built
/// here with the same pure layout functions the controller uses (`ExposeLayout.chrome`,
/// `.layout`, `.bandHeights`), because the controller itself reads the connected screens.
enum ScreenshotExpose {
    @MainActor
    static func view(_ mode: ExposeMode) -> some View {
        let screen = ScreenshotScenes.screen
        let state = makeState(mode, screen: screen)
        return ZStack {
            ScreenshotFrost(dark: true, strength: ScreenshotScenes.store.surface(.expose, screen: screen).materialStrength)
            ExposeDisplayView(uuid: ScreenshotFixtures.displayUUID, state: state, drag: ExposeDragState(),
                              controller: ExposeController.shared)
                .appearanceScope(.expose, screen: screen)
                .environment(\.appearanceHostFrosts, true)
        }
        .environment(\.appearance, ScreenshotScenes.store)
    }

    @MainActor
    private static func makeState(_ mode: ExposeMode, screen: AppearanceScreen) -> ExposeState {
        let state = ExposeState()
        state.mode = mode
        state.phase = .shown
        if case .application(let pid?) = mode {
            state.appPID = pid
            state.appName = ScreenshotFixtures.App.allCases.first { $0.pid == pid }?.name ?? ""
        }

        let style = ScreenshotScenes.store.surface(.expose, screen: screen)
        let size = screen.size
        let refs = ScreenshotFixtures.spaceRefs()
        let names = ScreenshotFixtures.desktops.map(\.name)
        let current = refs[ScreenshotFixtures.currentDesktop].id
        let infos = ScreenshotFixtures.windowInfos()
        let pid: pid_t? = { if case .application(let p) = mode { return p } else { return nil } }()

        var windows: [ExposeWindow] = []
        for info in infos where pid == nil || info.pid == pid {
            guard let index = refs.firstIndex(where: { info.spaceIDs.contains($0.id) }) else { continue }
            let space = refs[index]
            let isCurrent = space.id == current
            if case .currentSpace = mode, !isCurrent { continue }
            windows.append(ExposeWindow(info: info, displayUUID: ScreenshotFixtures.displayUUID, space: space,
                                        isOnCurrentSpace: isCurrent, isOnScreen: isCurrent, shelf: nil,
                                        spaceLabel: isCurrent ? nil : names[index]))
        }

        var display = ExposeDisplayModel(uuid: ScreenshotFixtures.displayUUID, name: ScreenshotFixtures.displayName,
                                         size: size, quartzOrigin: .zero)
        let chrome = ExposeLayout.chrome(size: size, safeTop: style.screen.safeArea.top, spaces: refs.count,
                                         typeScale: style.type.scale, hasShelf: false)
        display.titleRect = chrome.title
        display.modesRect = chrome.modes
        display.hintsRect = chrome.hints
        display.area = chrome.area
        display.chips = zip(refs, chrome.chips).enumerated().map { index, pair in
            ExposeChipModel(space: pair.0, title: names[index], isCurrent: pair.0.id == current, isBrowsed: false,
                            count: infos.filter { $0.spaceIDs.contains(pair.0.id) }.count, rect: pair.1,
                            compact: chrome.chipStyle == .compact, removal: nil)
        }
        if let rect = chrome.add { display.add = ExposeAddChipModel(rect: rect, isFull: false, isBusy: false) }

        let grouped: Bool = {
            switch mode {
            case .allWindows: return true
            case .application: return Set(windows.compactMap { $0.space?.id }).count > 1
            case .currentSpace: return false
            }
        }()
        let multiplier = style.thumbnailMultiplier
        let options = ExposeLayout.Options(gutter: (36 * CGFloat(style.size.spacingScale)).rounded(),
                                           maxScale: min(1, 0.8 * max(1, multiplier)))
        // `ExposeLayout.spread` resolves overlaps left to right, so a short band drifts to the
        // right of the screen; the shots centre each band's spread horizontally instead.
        func centred(_ slots: [UInt32: CGRect], in bounds: CGRect) -> [UInt32: CGRect] {
            let box = slots.values.reduce(CGRect.null) { $0.union($1) }
            guard !box.isNull else { return slots }
            let dx = bounds.midX - box.midX
            return slots.mapValues { slot in
                let w = slot.width * min(1, multiplier), h = slot.height * min(1, multiplier)
                return CGRect(x: slot.midX - w / 2 + dx, y: slot.midY - h / 2, width: w, height: h)
            }
        }
        func items(_ group: [ExposeWindow]) -> [ExposeLayout.Item] { group.map { ExposeLayout.Item(id: $0.id, frame: $0.info.frame) } }
        func tile(_ window: ExposeWindow, _ slot: CGRect, rank: Int, of count: Int) -> ExposeTileModel {
            ExposeTileModel(window: window, slot: slot, origin: nil, isShelf: false, z: 1 - Double(rank) / Double(count + 1))
        }

        if grouped {
            var order = refs.map(\.id)
            if case .application = mode, let i = order.firstIndex(of: current) {
                order.remove(at: i)
                order.insert(current, at: 0)
            }
            let groups: [(id: CGSSpaceID, windows: [ExposeWindow])] = order.compactMap { id in
                let members = windows.filter { $0.space?.id == id }
                return members.isEmpty ? nil : (id, members)
            }
            let headerHeight: CGFloat = 30, bandGap: CGFloat = 22
            let area = chrome.area
            let free = area.height - CGFloat(groups.count) * headerHeight - CGFloat(groups.count - 1) * bandGap
            let bands = ExposeLayout.bandHeights(counts: groups.map(\.windows.count), free: free, minimum: 60)
            var y = area.minY
            for (index, group) in groups.enumerated() {
                let space = refs.first { $0.id == group.id }
                let title = space.flatMap { s in refs.firstIndex(of: s).map { names[$0] } } ?? ""
                let header = CGRect(x: area.minX, y: y, width: area.width, height: headerHeight)
                let band = CGRect(x: area.minX, y: y + headerHeight, width: area.width, height: bands[index])
                display.headers.append(ExposeHeaderModel(id: "\(group.id)", spaceID: group.id, space: space, title: title,
                                                         isCurrent: group.id == current, isBrowsed: false,
                                                         count: group.windows.count, rect: header,
                                                         lane: header.union(band), removal: nil))
                var bandOptions = options
                bandOptions.gutter = (28 * CGFloat(style.size.spacingScale)).rounded()
                let slots = centred(ExposeLayout.layout(items(group.windows), in: band, options: bandOptions), in: band)
                for (rank, window) in group.windows.enumerated() {
                    if let slot = slots[window.id] { display.tiles.append(tile(window, slot, rank: rank, of: group.windows.count)) }
                }
                y += headerHeight + bands[index] + bandGap
            }
        } else {
            let slots = centred(ExposeLayout.layout(items(windows), in: chrome.area, options: options), in: chrome.area)
            for (rank, window) in windows.enumerated() {
                if let slot = slots[window.id] { display.tiles.append(tile(window, slot, rank: rank, of: windows.count)) }
            }
        }
        state.displays = [ScreenshotFixtures.displayUUID: display]
        // The front window of the current desktop is the suggested one, as when Exposé opens.
        state.selectedID = windows.first { $0.isOnCurrentSpace }?.id ?? windows.first?.id
        return state
    }
}
