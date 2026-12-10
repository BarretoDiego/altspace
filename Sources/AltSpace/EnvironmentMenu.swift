// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: status-menu submenu and `altspace://environment/…` deep links.
//
// Lead wiring:
//   • menu:      `menu.addItem(EnvironmentMenu.shared.makeItem())` (rebuilt on each `menuNeedsUpdate`)
//   • settings:  `EnvironmentMenu.shared.onOpenSettings = { SettingsWindow.shared.show(/* environments tab */) }`
//   • links:     in `CommandRouter.route`, `case "environment": EnvironmentLinks.handle(url)`

import AppKit

final class EnvironmentMenu: NSObject {
    static let shared = EnvironmentMenu()

    /// Opens Settings on the Environments page.
    var onOpenSettings: (() -> Void)?

    /// The manager the menu reads. Injected so the self-test can prove that building the menu
    /// reads and never changes state (it used to call `reload()` on every open).
    let manager: EnvironmentManager

    init(manager: EnvironmentManager = .shared) {
        self.manager = manager
        super.init()
    }

    /// "Environments ▸" with: a pending question (if any), one row per environment (✓ active,
    /// match badge), Save current setup…, Update “active” from current, Settings….
    func makeItem() -> NSMenuItem {
        let root = NSMenuItem(title: String(localized: "Environments"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
        root.submenu = makeMenu()
        return root
    }

    /// Builds the submenu from the manager's list. Reading only: a status menu is rebuilt on
    /// every click, so this must not reload from disk, re-scan the screens or change the apply
    /// state (with the module off it would otherwise make the layout keeper think an environment
    /// owns the arrangement for the rest of the session).
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let suggestion = manager.suggestion {
            let item = NSMenuItem(title: suggestion.text, action: #selector(acceptSuggestion), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
            menu.addItem(item)
            let dismiss = NSMenuItem(title: String(localized: "Not now"), action: #selector(dismissSuggestion), keyEquivalent: "")
            dismiss.target = self
            dismiss.indentationLevel = 1
            menu.addItem(dismiss)
            menu.addItem(.separator())
        }

        let environments = manager.environments
        if !manager.isRunning {
            let off = NSMenuItem(title: String(localized: "Environments are turned off"), action: nil, keyEquivalent: "")
            off.isEnabled = false
            off.toolTip = String(localized: "Turn Environments on in Settings to apply a setup automatically.")
            menu.addItem(off)
        }
        if environments.isEmpty, manager.isRunning {
            let none = NSMenuItem(title: String(localized: "No environments yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for environment in environments {
            let quality = manager.match(for: environment).quality
            let item = NSMenuItem(title: environment.name, action: #selector(apply(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = environment.id
            item.image = NSImage(systemSymbolName: environment.icon, accessibilityDescription: nil)
            item.state = manager.activeEnvironmentID == environment.id ? .on : .off
            let badge = quality == .none ? String(localized: "not connected") : quality.shortLabel.lowercased()
            item.attributedTitle = Self.titled(environment.name, detail: badge)
            item.toolTip = String(localized: "Apply “\(environment.name)” — \(quality.label)")
            item.isEnabled = manager.applyingID == nil
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let save = NSMenuItem(title: String(localized: "Save Current Setup as Environment…"), action: #selector(saveCurrent), keyEquivalent: "")
        save.target = self
        menu.addItem(save)
        if let active = manager.activeEnvironmentID.flatMap({ manager.environment($0) }) {
            let update = NSMenuItem(title: String(localized: "Update “\(active.name)” from Current"), action: #selector(updateActive), keyEquivalent: "")
            update.target = self
            update.representedObject = active.id
            menu.addItem(update)
        }
        if manager.pendingCount > 0 {
            let pending = NSMenuItem(title: String(localized: "\(manager.pendingCount) windows placed when you visit their Space"), action: nil, keyEquivalent: "")
            pending.isEnabled = false
            menu.addItem(pending)
        }
        let settings = NSMenuItem(title: String(localized: "Environments Settings…"), action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        return menu
    }

    private static func titled(_ title: String, detail: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        text.append(NSAttributedString(string: "  \(detail)", attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return text
    }

    @objc private func apply(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        manager.apply(id: id, trigger: .manual("menu"))
    }

    @objc private func acceptSuggestion() { manager.acceptSuggestion() }
    @objc private func dismissSuggestion() { manager.dismissSuggestion() }

    @objc private func updateActive(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        manager.updateFromCurrent(id: id)
    }

    @objc private func openSettings() { onOpenSettings?() }

    @objc private func saveCurrent() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save this setup as an environment")
        alert.informativeText = String(localized: "Monitors, Spaces (names, icons, colours) and where every window is are saved. You can choose apps to launch and rules in Settings.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = String(localized: "Home, Work…")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manager.saveCurrentAsNew(name: field.stringValue)
    }
}

/// `altspace://environment/apply/<name or id>`, `…/save/<name>`, `…/update/<name or id>`,
/// `…/evaluate` (re-check the monitors now).
enum EnvironmentLinks {
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        let parts = url.pathComponents.filter { $0 != "/" }.map { $0.removingPercentEncoding ?? $0 }
        guard let verb = parts.first?.lowercased() else { return false }
        let argument = parts.dropFirst().joined(separator: "/")
        let manager = EnvironmentManager.shared
        manager.reload()
        switch verb {
        case "apply":
            guard let environment = manager.environment(named: argument) else {
                EnvironmentPlatform.log("link: no environment named “\(argument)”")
                return false
            }
            manager.apply(id: environment.id, trigger: .manual("url"))
        case "save":
            manager.saveCurrentAsNew(name: argument.isEmpty ? String(localized: "Environment") : argument)
        case "update":
            guard let environment = manager.environment(named: argument) else { return false }
            manager.updateFromCurrent(id: environment.id)
        case "evaluate":
            manager.evaluateDisplays(reason: "url")
        default:
            return false
        }
        return true
    }
}
