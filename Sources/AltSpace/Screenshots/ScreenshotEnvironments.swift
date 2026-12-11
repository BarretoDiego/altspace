// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation

/// Settings › Environments over made-up monitors and setups. The environments live in a fresh
/// temporary folder and `EnvironmentManager.sample` reports the fake monitors as connected, so
/// neither the person's saved environments nor their real displays are ever read.
enum ScreenshotEnvironments {
    private static let studio = DisplayDescriptor(
        uuid: ScreenshotFixtures.displayUUID, name: "Studio Display", vendor: 0x0610, model: 0xAE3A, isMain: true,
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), pixelWidth: 5120, pixelHeight: 2880, scale: 2)
    private static let dell = DisplayDescriptor(
        uuid: "FIXTURE-DISPLAY-DELL", name: "Dell U2723", vendor: 0x10AC, model: 0x42A8,
        frame: CGRect(x: 2560, y: 180, width: 1920, height: 1080), pixelWidth: 3840, pixelHeight: 2160, scale: 2)
    private static let builtIn = DisplayDescriptor(
        uuid: "FIXTURE-DISPLAY-BUILTIN", name: ScreenshotFixtures.t("Built-in Retina Display", "Tela Retina integrada"),
        vendor: 0x0610, model: 0xA051, isBuiltin: true, isMain: true,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982), pixelWidth: 3024, pixelHeight: 1964, scale: 2)
    private static let ultraFine = DisplayDescriptor(
        uuid: "FIXTURE-DISPLAY-LG", name: "LG UltraFine", vendor: 0x1E6D, model: 0x5B71,
        frame: CGRect(x: 1512, y: -300, width: 2560, height: 1440), pixelWidth: 5120, pixelHeight: 2880, scale: 2)

    /// Call before anything touches `EnvironmentManager.shared`.
    static func install() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-screenshots-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            .appendingPathComponent("environments", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let store = EnvironmentStore(directory: directory)
        for environment in environments() {
            try? store.save(environment)
        }
        EnvironmentManager.sample = (store, [studio, dell])
    }

    /// Removes the temporary folder `install` wrote.
    static func cleanUp() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-screenshots-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
    }

    private static func environments() -> [EnvironmentSetup] {
        let t = ScreenshotFixtures.t
        let now = Date()
        let desks = ScreenshotFixtures.desktops
        func space(_ position: Int, _ desktop: Int, windows: [WindowPlacement] = []) -> EnvironmentSpace {
            let d = desks[desktop]
            return EnvironmentSpace(position: position, name: d.name, symbol: d.symbol, color: d.color, windows: windows)
        }
        func place(_ app: ScreenshotFixtures.App, _ title: String, _ relative: CGRect, on display: DisplayDescriptor,
                   slot: String? = nil) -> WindowPlacement {
            let f = display.frame
            let frame = CGRect(x: f.minX + relative.minX * f.width, y: f.minY + relative.minY * f.height,
                               width: relative.width * f.width, height: relative.height * f.height)
            return WindowPlacement(id: "fixture-\(display.uuid)-\(app.rawValue)-\(Int(relative.minX * 100))", bundleID: app.bundleID,
                                   appName: app.name, title: title, frame: frame, relative: relative, snapSlot: slot)
        }
        let left = CGRect(x: 0, y: 0, width: 0.5, height: 1), right = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)

        let desk = EnvironmentSetup(
            id: "fixture-environment-desk", name: t("Desk", "Escritório"), icon: "building.2",
            createdAt: now.addingTimeInterval(-86_400 * 40), updatedAt: now.addingTimeInterval(-86_400 * 3),
            lastAppliedAt: now.addingTimeInterval(-3_600 * 2),
            displays: [
                EnvironmentDisplay(descriptor: studio, spaces: [
                    space(0, 0, windows: [place(.safari, t("Docs", "Documentação"), left, on: studio, slot: "leftHalf"),
                                          place(.notes, t("Project plan", "Plano do projeto"), right, on: studio, slot: "rightHalf")]),
                    space(1, 1, windows: [place(.photos, t("Library", "Biblioteca"), full, on: studio, slot: "maximize")]),
                    space(2, 2, windows: [place(.textEdit, "main.swift", left, on: studio, slot: "leftHalf"),
                                          place(.terminal, "zsh", right, on: studio, slot: "rightHalf")]),
                ]),
                EnvironmentDisplay(descriptor: dell, spaces: [
                    space(0, 3, windows: [place(.messages, t("Messages", "Mensagens"), full, on: dell, slot: "maximize")]),
                    space(1, 4, windows: [place(.music, t("Music", "Música"), full, on: dell)]),
                ]),
            ],
            applyMode: .automatic)

        let home = EnvironmentSetup(
            id: "fixture-environment-home", name: t("Home", "Casa"), icon: "house",
            createdAt: now.addingTimeInterval(-86_400 * 30), updatedAt: now.addingTimeInterval(-86_400 * 6),
            lastAppliedAt: now.addingTimeInterval(-86_400 * 2),
            displays: [
                EnvironmentDisplay(descriptor: builtIn, spaces: [
                    space(0, 3, windows: [place(.messages, t("Messages", "Mensagens"), full, on: builtIn)]),
                ]),
                EnvironmentDisplay(descriptor: ultraFine, spaces: [
                    space(0, 0, windows: [place(.safari, t("Docs", "Documentação"), left, on: ultraFine, slot: "leftHalf"),
                                          place(.mail, t("Inbox", "Entrada"), right, on: ultraFine, slot: "rightHalf")]),
                    space(1, 4),
                ]),
            ],
            applyMode: .ask)

        let travel = EnvironmentSetup(
            id: "fixture-environment-travel", name: t("On the go", "Em trânsito"), icon: "laptopcomputer",
            createdAt: now.addingTimeInterval(-86_400 * 25), updatedAt: now.addingTimeInterval(-86_400 * 9),
            lastAppliedAt: now.addingTimeInterval(-86_400 * 5),
            displays: [
                EnvironmentDisplay(descriptor: builtIn, spaces: [
                    space(0, 0, windows: [place(.safari, t("Docs", "Documentação"), full, on: builtIn, slot: "maximize")]),
                    space(1, 2, windows: [place(.terminal, "zsh", full, on: builtIn, slot: "maximize")]),
                    space(2, 3),
                ]),
            ],
            applyMode: .automatic)

        let present = EnvironmentSetup(
            id: "fixture-environment-present", name: t("Presentation", "Apresentação"), icon: "play.rectangle",
            createdAt: now.addingTimeInterval(-86_400 * 12), updatedAt: now.addingTimeInterval(-86_400 * 12),
            displays: [
                EnvironmentDisplay(descriptor: studio, spaces: [
                    space(0, 1, windows: [place(.preview, t("Slides.pdf", "Slides.pdf"), full, on: studio, slot: "maximize")]),
                ]),
            ],
            applyMode: .never)

        return [desk, home, travel, present]
    }
}
