import AppKit
import Combine
import SwiftUI

/// The menu bar item and its menu.
///
/// One status item that answers three questions at a glance: which Space you are on, what the
/// app can do from here, and what needs fixing. The menu is rebuilt from live state every time
/// it opens (`menuNeedsUpdate`), so it never shows a stale Space, a stale time or a permission
/// that was granted a minute ago.
///
/// Wiring (lead):
///   `StatusItemController.shared.start()` replaces `setUpStatusItem()` in `main.swift`.
///   `StatusItemController.shared.onOpenSettings = { SettingsWindow.shared.show() }` once the
///   Settings window exists — until then the Settings item falls back to the setup panel.
final class StatusItemController: NSObject, NSMenuDelegate {
    static let shared = StatusItemController()

    /// The lead fills this in when `SettingsWindow` lands.
    /// `// lead: wire SettingsWindow.shared.show()`
    var onOpenSettings: (() -> Void)?

    /// Exposed read-only so the app can attach accessibility or a test hook; the controller
    /// owns the item and its lifetime.
    private(set) var statusItem: NSStatusItem?

    private let model = SpacesModel.shared
    private let store = Store.shared

    private var observers: [NSObjectProtocol] = []
    private var storeSubscription: AnyCancellable?
    private var lastLength: CGFloat = 0
    private var started = false

    private static let titleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    /// Long Space names push the whole menu bar around; 18 characters is the point where the
    /// name still reads and the item stops growing.
    private static let nameLimit = 18
    private static let iconWidth: CGFloat = 26

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.font = Self.titleFont
            button.setAccessibilityLabel("AltSpace")
        }
        let menu = NSMenu()
        menu.delegate = self
        // Every item is enabled or disabled on purpose; nothing is inferred from the responder chain.
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item

        observe()
        refreshButton()
    }

    func stop() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()
        storeSubscription = nil
        started = false
    }

    deinit { stop() }

    private func observe() {
        let onSpaceChange: (Notification) -> Void = { [weak self] _ in
            self?.refreshButton(refreshModel: true)
        }
        // Both centres: some macOS builds post the Space change on NSWorkspace's own centre,
        // others forward it to the default one (the same split TimeTracker listens for).
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main,
            using: onSpaceChange))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main,
            using: onSpaceChange))
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshButton(refreshModel: true) })

        // Renames, colours and icons change the button without a Space switch.
        storeSubscription = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshButton() }
        }
    }

    // MARK: - Button

    /// Redraws icon, name and width. `refreshModel` re-reads the WindowServer first, which is
    /// only needed when the topology or the current Space changed.
    func refreshButton(refreshModel: Bool = false) {
        if refreshModel { model.refresh() }
        guard let item = statusItem, let button = item.button else { return }

        let space = model.currentSpace
        let name = space.map { store.name(for: $0) } ?? "AltSpace"

        button.image = Self.icon(symbol: space.map { store.symbol(for: $0) },
                                 color: space.map { NSColor(store.color(for: $0)) })
        button.title = Self.truncated(name)

        if let space {
            let display = displayInfo(for: space).map { " · display \($0.index)" } ?? ""
            button.toolTip = "\(store.name(for: space)) · Space \(space.number)\(display)"
            button.setAccessibilityLabel("AltSpace. Current Space: \(store.name(for: space)), number \(space.number).")
        } else {
            button.toolTip = nil
            button.setAccessibilityLabel("AltSpace")
        }

        applyStableLength()
    }

    /// The item is created with `variableLength`, then pinned to the width the widest Space
    /// name needs. Switching Spaces must not move everything left of the menu bar, so the
    /// width is measured across all Spaces and only changes when the topology does.
    private func applyStableLength() {
        guard let item = statusItem else { return }
        let fallback = ("AltSpace" as NSString).size(withAttributes: [.font: Self.titleFont]).width
        let widest = model.spaces.reduce(CGFloat(0)) { widest, space in
            let name = Self.truncated(store.name(for: space))
            let width = (name as NSString).size(withAttributes: [.font: Self.titleFont]).width
            return max(widest, width)
        }
        let length = ceil(max(widest, fallback) + Self.iconWidth + 10)
        guard abs(length - lastLength) > 0.5 else { return }
        lastLength = length
        item.length = length
    }

    private static func truncated(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > nameLimit else { return trimmed }
        return String(trimmed.prefix(nameLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// SF symbol plus the Space colour as a dot. The drawing handler runs at draw time, so the
    /// symbol resolves against the menu bar's current light/dark appearance while the dot keeps
    /// the Space's own colour.
    private static func icon(symbol: String?, color: NSColor?) -> NSImage {
        let symbolName = symbol ?? "rectangle.on.rectangle"
        let dotColor = color ?? NSColor(Store.palette[0])
        let image = NSImage(size: NSSize(width: iconWidth, height: 14), flipped: false) { rect in
            guard let glyph = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            else { return false }
            let size = glyph.size
            let glyphRect = NSRect(x: 0, y: (rect.height - size.height) / 2, width: size.width, height: size.height)
            glyph.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1)
            // Tint only the glyph that was just drawn, so the dot below stays coloured.
            NSColor.labelColor.setFill()
            glyphRect.fill(using: .sourceAtop)

            let dot: CGFloat = 7
            let dotX = min(glyphRect.maxX + 3, rect.width - dot)
            let dotRect = NSRect(x: dotX, y: (rect.height - dot) / 2, width: dot, height: dot)
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Live but cheap: the audit is cached for a second, the topology read is a handful of
        // SkyLight calls, and nothing captures thumbnails.
        Permissions.shared.refresh()
        model.refresh()
        refreshButton()

        menu.removeAllItems()

        let current = model.currentSpace
        if let current, let display = displayInfo(for: current) {
            addHeader(menu, "On \(store.name(for: current))",
                      font: .systemFont(ofSize: 12, weight: .semibold), color: .labelColor)
            addHeader(menu, "Display \(display.index) · \(Design.cleanDisplayName(display.name))",
                      font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        } else {
            addHeader(menu, "No Space detected",
                      font: .systemFont(ofSize: 12, weight: .semibold), color: .secondaryLabelColor)
        }

        // Spacepal/AltTab own ⌥Tab and ⌃⌥1–0 through their own event taps; one of us has to go.
        if !Permissions.shared.conflicts.isEmpty {
            menu.addItem(.separator())
            let names = Permissions.shared.conflicts.compactMap { $0.localizedName }
            let label = names.isEmpty ? "Another app" : names.joined(separator: " and ")
            let item = NSMenuItem(title: "Quit \(label)", action: #selector(quitConflicts), keyEquivalent: "")
            item.target = self
            item.image = Self.coloredSymbol("exclamationmark.triangle.fill", color: .systemOrange)
            item.attributedTitle = NSAttributedString(
                string: "Quit \(label) — it is holding ⌥Tab and ⌃⌥1–0",
                attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.systemOrange])
            item.toolTip = "Two apps cannot both answer ⌥Tab. Quit \(label) to give AltSpace the keys."
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(spacesItem())
        menu.addItem(.separator())

        addAction(menu, "Overview", ShortcutStore.shared.item("overview")?.display, #selector(showOverview))
        addAction(menu, "Window switcher", ShortcutStore.shared.item("switcher")?.display, #selector(showSwitcher))
        addAction(menu, "Quick switch", ShortcutStore.shared.item("quickSwitch")?.display, #selector(showQuickSwitch))

        menu.addItem(.separator())
        if SnapModule.isEnabled { menu.addItem(SnapModule.makeMenuItem()) }
        menu.addItem(EnvironmentMenu.shared.makeItem())
        menu.addItem(organizeItem())
        menu.addItem(timeItem())
        menu.addItem(.separator())

        let missing = PermissionAudit.shared.audit().filter { $0.level != .granted }.count
        let permissions = NSMenuItem(title: "Permissions", action: #selector(openPermissions), keyEquivalent: "")
        permissions.target = self
        permissions.image = Self.symbol(missing == 0 ? "checkmark.shield" : "exclamationmark.shield")
        permissions.attributedTitle = Self.titled("Permissions",
                                                  hint: missing == 0 ? "All granted"
                                                       : "\(missing) \(missing == 1 ? "needs" : "need") attention")
        menu.addItem(permissions)

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = Self.symbol("gearshape")
        menu.addItem(settings)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit AltSpace", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Menu sections

    private func spacesItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Spaces", action: nil, keyEquivalent: "")
        root.image = Self.symbol("rectangle.on.rectangle")
        let menu = NSMenu()
        menu.autoenablesItems = false

        for (index, display) in model.displays.enumerated() {
            if model.displays.count > 1 {
                addHeader(menu, "Display \(index + 1) · \(Design.cleanDisplayName(display.name))",
                          font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor)
            }
            for space in model.spaces where space.displayUUID == display.uuid {
                let item = NSMenuItem(title: "\(space.number)  \(store.name(for: space))",
                                      action: #selector(switchToSpace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = space
                item.image = Self.symbol(store.symbol(for: space))
                item.state = space.id == display.currentSpaceID ? .on : .off
                menu.addItem(item)
            }
        }

        if model.spaces.isEmpty {
            addHeader(menu, "No Spaces visible", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        }

        menu.addItem(.separator())
        if let current = model.currentSpace {
            let rename = NSMenuItem(title: "Rename “\(store.name(for: current))”…",
                                    action: #selector(renameCurrent), keyEquivalent: "")
            rename.target = self
            menu.addItem(rename)
        }

        let new = NSMenuItem(title: "New Desktop", action: #selector(newDesktop), keyEquivalent: "")
        new.target = self
        menu.addItem(new)
        if let current = model.currentSpace,
           model.spaces.filter({ $0.displayUUID == current.displayUUID }).count > 1 {
            let remove = NSMenuItem(title: "Remove “\(store.name(for: current))”", action: #selector(removeCurrentDesktop),
                                    keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }

        root.submenu = menu
        return root
    }

    private func organizeItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Organize", action: nil, keyEquivalent: "")
        root.image = Self.symbol("rectangle.3.group")
        let menu = NSMenu()
        menu.autoenablesItems = false

        addAction(menu, "Save layout now", nil, #selector(saveLayout))
        addAction(menu, "Restore layout now", nil, #selector(restoreLayout))
        menu.addItem(.separator())

        let profiles = NSMenuItem(title: "Apply profile", action: nil, keyEquivalent: "")
        profiles.image = Self.symbol("person.crop.square")
        let profileMenu = NSMenu()
        profileMenu.autoenablesItems = false
        let templates = SpaceProfiles.shared.templates()
        for profile in templates {
            let item = NSMenuItem(title: profile.name, action: #selector(applyProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile
            profileMenu.addItem(item)
        }
        if templates.isEmpty {
            let none = NSMenuItem(title: "No profiles yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            profileMenu.addItem(none)
        }
        profiles.submenu = profileMenu
        menu.addItem(profiles)
        addAction(menu, "Capture current setup as profile…", nil, #selector(captureProfile))

        menu.addItem(.separator())
        addToggle(menu, "Names in Mission Control", MissionControlOverlay.shared.isRunning,
                  #selector(toggleMissionControl))
        addToggle(menu, "Restore layout on launch", Preferences.restoreOnLaunch,
                  #selector(toggleRestoreOnLaunch))
        addToggle(menu, "Restore layout when displays change", Preferences.restoreOnDisplayChange,
                  #selector(toggleRestoreOnDisplays))

        root.submenu = menu
        return root
    }

    private func timeItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Time today", action: nil, keyEquivalent: "")
        root.image = Self.symbol("clock")
        let menu = NSMenu()
        menu.autoenablesItems = false

        var total = 0
        for space in model.spaces {
            let seconds = TimeTracker.shared.seconds(onSpace: space.key, today: true)
            total += seconds
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = Self.titled(store.name(for: space), hint: TimeTracker.format(seconds))
            menu.addItem(item)
        }

        if model.spaces.isEmpty {
            addHeader(menu, "Nothing tracked yet", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        } else {
            menu.addItem(.separator())
            let sum = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            sum.isEnabled = false
            sum.attributedTitle = Self.titled("Total", hint: TimeTracker.format(total))
            menu.addItem(sum)
        }

        root.submenu = menu
        return root
    }

    // MARK: - Menu building blocks

    private func addHeader(_ menu: NSMenu, _ title: String, font: NSFont, color: NSColor) {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title,
                                                  attributes: [.font: font, .foregroundColor: color])
        item.isEnabled = false
        menu.addItem(item)
    }

    @discardableResult
    private func addAction(_ menu: NSMenu, _ title: String, _ shortcut: String?, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let shortcut, !shortcut.isEmpty {
            item.attributedTitle = Self.titled(title, hint: shortcut)
        }
        menu.addItem(item)
        return item
    }

    private func addToggle(_ menu: NSMenu, _ title: String, _ on: Bool, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        menu.addItem(item)
    }

    /// Title on the left, shortcut or value right-aligned in secondary colour, like a native menu.
    private static func titled(_ title: String, hint: String?) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        guard let hint, !hint.isEmpty else {
            return NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 196)]
        let text = NSMutableAttributedString(
            string: "\(title)\t\(hint)",
            attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                          range: NSRange(location: (title as NSString).length + 1,
                                         length: (hint as NSString).length))
        return text
    }

    private static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private static func coloredSymbol(_ name: String, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
    }

    private func displayInfo(for space: SpaceRef) -> (index: Int, name: String)? {
        guard let index = model.displays.firstIndex(where: { $0.uuid == space.displayUUID }) else { return nil }
        return (index + 1, model.displays[index].name)
    }

    // MARK: - Actions

    @objc private func switchToSpace(_ sender: NSMenuItem) {
        guard let space = sender.representedObject as? SpaceRef else { return }
        model.switchTo(space)
        refreshButton()
    }

    @objc private func showOverview() { Panels.shared.toggleOverview() }
    @objc private func newDesktop() { SpaceLifecycleCommands.createOnDisplayUnderMouse() }
    @objc private func removeCurrentDesktop() {
        guard let current = model.currentSpace else { return }
        SpaceLifecycleCommands.remove(number: current.number)
    }
    @objc private func showSwitcher() { SwitcherController.shared.toggle(.windows) }
    @objc private func showQuickSwitch() { Panels.shared.toggleQuickSwitch() }

    @objc private func openSettings() {
        if let onOpenSettings {
            onOpenSettings()
            return
        }
        // The Settings window does not exist yet; the setup panel is the honest stand-in.
        Panels.shared.showSetup()
    }

    @objc private func openPermissions() {
        Panels.shared.showSetup()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func quitConflicts() {
        Permissions.shared.quitConflicts()
        refreshButton()
    }

    @objc private func renameCurrent() {
        guard let current = model.currentSpace else { return }
        let alert = NSAlert()
        alert.messageText = "Rename this Space"
        alert.informativeText = "The name shows in the menu bar, the overview and the switcher."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = store.name(for: current)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.rename(current, to: field.stringValue)
            refreshButton()
        }
    }

    @objc private func saveLayout() {
        DisplayLayoutKeeper.shared.saveNow(reason: "menu")
        DisplayLayoutKeeper.shared.saveManual()
    }

    @objc private func restoreLayout() {
        DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "menu")
    }

    @objc private func toggleRestoreOnLaunch() {
        Preferences.restoreOnLaunch.toggle()
    }

    @objc private func toggleRestoreOnDisplays() {
        Preferences.restoreOnDisplayChange.toggle()
    }

    @objc private func toggleMissionControl() {
        if MissionControlOverlay.shared.isRunning {
            MissionControlOverlay.shared.stop()
        } else {
            MissionControlOverlay.shared.start()
        }
    }

    @objc private func applyProfile(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SpaceProfile else { return }
        let report = SpaceProfiles.shared.apply(profile: profile)
        refreshButton()
        // A profile can only partly match the current topology; say what happened instead of
        // silently applying half of it.
        if !report.unmatchedEntries.isEmpty || !report.leftoverSpaces.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Profile “\(profile.name)”"
            alert.informativeText = report.summary
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func captureProfile() {
        let alert = NSAlert()
        alert.messageText = "Capture this setup as a profile"
        alert.informativeText = "Names, icons and colours of every Space are saved under this name."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Profile name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Capture")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
        _ = SpaceProfiles.shared.capture(name: field.stringValue)
    }
}
