// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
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
            let name = store.name(for: space)
            if let display = displayInfo(for: space) {
                button.toolTip = String(localized: "\(name) · Space \(space.number) · display \(display.index)")
            } else {
                button.toolTip = String(localized: "\(name) · Space \(space.number)")
            }
            button.setAccessibilityLabel(String(localized: "AltSpace. Current Space: \(name), number \(space.number)."))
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

    /// Rebuilt every time it opens. Each surface appears only while its module is on, and a
    /// shortcut is shown (as a real key equivalent, display only — the global hot key does the
    /// work) only when pressing it would really open that surface right now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        // Live but cheap: the audit is cached for a second, the topology read is a handful of
        // SkyLight calls, and nothing captures thumbnails. Sample renders (`--render-screenshots`)
        // never probe this Mac: they show the menu of a setup with everything granted.
        let sample = SpacesModel.sampleMode
        if !sample { Permissions.shared.refresh() }
        model.refresh()
        refreshButton()

        menu.removeAllItems()

        let current = model.currentSpace
        if let current, let display = displayInfo(for: current) {
            addHeader(menu, String(localized: "On \(store.name(for: current))"),
                      font: .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold), color: .labelColor)
            addHeader(menu, String(localized: "Display \(display.index) · \(Design.cleanDisplayName(display.name))"),
                      font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor)
        } else {
            addHeader(menu, String(localized: "No Space detected"),
                      font: .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold), color: .secondaryLabelColor)
        }

        addWarnings(menu)

        menu.addItem(.separator())
        menu.addItem(spacesItem())
        menu.addItem(.separator())

        addSurface(menu, .overview, String(localized: "Spaces Overview"), shortcut: "overview", symbol: "square.grid.2x2",
                   #selector(showOverview))
        addSurface(menu, .missionControl, "Mission Control", shortcut: "missionControlSurface",
                   symbol: "rectangle.3.group", #selector(showMissionControl))
        addSurface(menu, .expose, "Exposé", shortcut: "exposeSpace", symbol: "macwindow.on.rectangle",
                   #selector(showExpose))
        addSurface(menu, .switcher, String(localized: "Window Switcher"), shortcut: "switcher", symbol: "rectangle.stack",
                   #selector(showSwitcher))
        addSurface(menu, .quickSwitch, String(localized: "Quick Switch"), shortcut: "quickSwitch", symbol: "magnifyingglass",
                   #selector(showQuickSwitch))
        addSurface(menu, .launchpad, "Launchpad", shortcut: "launchpad", symbol: "square.grid.3x3",
                   #selector(showLaunchpad))

        menu.addItem(.separator())
        if SnapModule.isEnabled { menu.addItem(SnapModule.makeMenuItem()) }
        if FeatureModule.environments.isEnabled { menu.addItem(EnvironmentMenu.shared.makeItem()) }
        menu.addItem(layoutItem())
        menu.addItem(timeItem())
        menu.addItem(.separator())

        let missing = sample ? 0 : PermissionAudit.shared.audit().filter { $0.level != .granted }.count
        let permissions = NSMenuItem(title: String(localized: "Permissions"), action: #selector(openPermissions), keyEquivalent: "")
        permissions.target = self
        permissions.image = missing == 0
            ? Self.symbol("checkmark.shield")
            : Self.coloredSymbol("exclamationmark.shield.fill", color: .systemOrange)
        permissions.badge = NSMenuItemBadge(string: missing == 0 ? String(localized: "All granted")
                                                    : String(localized: "\(missing) need attention"))
        permissions.setAccessibilityLabel(missing == 0 ? String(localized: "Permissions, all granted")
                                                       : String(localized: "Permissions, \(missing) need attention"))
        menu.addItem(permissions)

        let settings = NSMenuItem(title: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = Self.symbol("gearshape")
        menu.addItem(settings)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: String(localized: "Quit AltSpace"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Menu sections

    /// Apps fighting AltSpace for its keys, and shortcuts macOS refused to register.
    private func addWarnings(_ menu: NSMenu) {
        guard !SpacesModel.sampleMode else { return }
        let conflicts = Permissions.shared.conflicts
        let refused = ShortcutStore.shared.items.filter {
            $0.enabled && CarbonHotKeys.shared.failedIDs.contains($0.id)
        }
        guard !conflicts.isEmpty || !refused.isEmpty else { return }
        menu.addItem(.separator())

        if !conflicts.isEmpty {
            let names = conflicts.compactMap { $0.localizedName }
            let label = Self.joinedNames(names)
            let reasons = conflicts.compactMap { Permissions.conflictReason(for: $0) }
            let answered = reasons.joined(separator: "; ")
            let item = NSMenuItem(title: String(localized: "Quit \(label)…"), action: #selector(quitConflicts), keyEquivalent: "")
            item.target = self
            item.image = Self.coloredSymbol("exclamationmark.triangle.fill", color: .systemOrange)
            item.toolTip = reasons.isEmpty
                ? String(localized: "\(label) answers the same shortcuts as AltSpace. Quit it to give AltSpace the keys.")
                : String(localized: "\(label) also answers \(answered). Quit it to give AltSpace the keys.")
            menu.addItem(item)
        }

        if !refused.isEmpty {
            let title = refused.count == 1 ? String(localized: "“\(refused[0].title)” Isn’t Working…")
                                           : String(localized: "\(refused.count) Shortcuts Aren’t Working…")
            let item = NSMenuItem(title: title, action: #selector(openShortcuts), keyEquivalent: "")
            item.target = self
            item.image = Self.coloredSymbol("exclamationmark.triangle.fill", color: .systemOrange)
            let titles = refused.map(\.title).joined(separator: ", ")
            item.toolTip = String(localized: "macOS refused \(titles): another app already uses the combination. Open Settings › Shortcuts to pick another.")
            menu.addItem(item)
        }
    }

    private func spacesItem() -> NSMenuItem {
        let root = NSMenuItem(title: String(localized: "Spaces"), action: nil, keyEquivalent: "")
        root.image = Self.symbol("rectangle.on.rectangle")
        let menu = NSMenu()
        menu.autoenablesItems = false

        for (index, display) in model.displays.enumerated() {
            if model.displays.count > 1 {
                menu.addItem(.sectionHeader(title: String(localized: "Display \(index + 1) · \(Design.cleanDisplayName(display.name))")))
            }
            for space in model.spaces where space.displayUUID == display.uuid {
                let item = NSMenuItem(title: "\(space.number)  \(store.name(for: space))", // l10n-ignore (number + name)
                                      action: #selector(switchToSpace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = space
                item.image = Self.symbol(store.symbol(for: space))
                item.state = space.id == display.currentSpaceID ? .on : .off
                applyKeyEquivalent(item, shortcutID: Self.jumpShortcutID(for: space.number), module: .spaceShortcuts)
                menu.addItem(item)
            }
        }

        if model.spaces.isEmpty {
            addHeader(menu, String(localized: "No Spaces visible"), font: .menuFont(ofSize: 0), color: .secondaryLabelColor)
        }

        menu.addItem(.separator())
        if let current = model.currentSpace {
            let rename = NSMenuItem(title: String(localized: "Rename “\(store.name(for: current))”…"),
                                    action: #selector(renameCurrent), keyEquivalent: "")
            rename.target = self
            menu.addItem(rename)
        }

        let new = NSMenuItem(title: String(localized: "New Desktop"), action: #selector(newDesktop), keyEquivalent: "")
        new.target = self
        menu.addItem(new)
        if let current = model.currentSpace,
           model.spaces.filter({ $0.displayUUID == current.displayUUID }).count > 1 {
            let remove = NSMenuItem(title: String(localized: "Remove “\(store.name(for: current))”"), action: #selector(removeCurrentDesktop),
                                    keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
        }

        root.submenu = menu
        return root
    }

    /// Actions only. The restore switches live in Settings › Environments › Window snapshots, so
    /// the menu and Settings cannot disagree about them.
    private func layoutItem() -> NSMenuItem {
        let root = NSMenuItem(title: String(localized: "Layout & Profiles"), action: nil, keyEquivalent: "")
        root.image = Self.symbol("rectangle.3.group")
        let menu = NSMenu()
        menu.autoenablesItems = false

        addAction(menu, String(localized: "Save Window Layout Now"), #selector(saveLayout))
        addAction(menu, String(localized: "Restore Window Layout Now"), #selector(restoreLayout))
        menu.addItem(.separator())

        let profiles = NSMenuItem(title: String(localized: "Apply Space Profile"), action: nil, keyEquivalent: "")
        profiles.image = Self.symbol("person.crop.rectangle.stack")
        let profileMenu = NSMenu()
        profileMenu.autoenablesItems = false
        let available = SpaceProfiles.shared.templates() + SpaceProfiles.shared.list()
        for profile in available {
            let item = NSMenuItem(title: profile.name, action: #selector(applyProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile
            profileMenu.addItem(item)
        }
        if available.isEmpty {
            let none = NSMenuItem(title: String(localized: "No Profiles Yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            profileMenu.addItem(none)
        }
        profiles.submenu = profileMenu
        menu.addItem(profiles)
        addAction(menu, String(localized: "Capture Current Setup as Profile…"), #selector(captureProfile))
        menu.addItem(.separator())
        addAction(menu, String(localized: "Layout Settings…"), #selector(openEnvironments))

        root.submenu = menu
        return root
    }

    private func timeItem() -> NSMenuItem {
        let root = NSMenuItem(title: String(localized: "Time Today"), action: nil, keyEquivalent: "")
        root.image = Self.symbol("clock")
        let menu = NSMenu()
        menu.autoenablesItems = false

        var total = 0
        for space in model.spaces {
            let seconds = TimeTracker.shared.seconds(onSpace: space.key, today: true)
            total += seconds
            menu.addItem(Self.valueItem(store.name(for: space), value: TimeTracker.format(seconds)))
        }

        if model.spaces.isEmpty {
            addHeader(menu, String(localized: "Nothing tracked yet"), font: .menuFont(ofSize: 0), color: .secondaryLabelColor)
        } else {
            menu.addItem(.separator())
            menu.addItem(Self.valueItem(String(localized: "Total"), value: TimeTracker.format(total)))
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
    private func addAction(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    /// One surface entry, present only while its module is on.
    private func addSurface(_ menu: NSMenu, _ module: FeatureModule, _ title: String, shortcut id: String,
                            symbol: String, _ action: Selector) {
        guard module.isEnabled else { return }
        let item = addAction(menu, title, action)
        item.image = Self.symbol(symbol)
        applyKeyEquivalent(item, shortcutID: id, module: module)
    }

    /// Shows the shortcut the native way (right-aligned, in the menu font, localised modifier
    /// glyphs) — only when that key will really open this item: enabled, its module on, registered
    /// by macOS, and not taken by a Snap binding.
    private func applyKeyEquivalent(_ item: NSMenuItem, shortcutID id: String, module: FeatureModule) {
        guard module.isEnabled,
              let shortcut = ShortcutStore.shared.item(id), shortcut.enabled,
              !CarbonHotKeys.shared.failedIDs.contains(id),
              ShortcutStore.shared.snapOverride(for: id) == nil,
              !SnapModule.overriddenAltSpaceShortcutIDs().contains(id),
              let key = Self.keyEquivalent(forKeyCode: shortcut.keyCode)
        else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = Self.modifierMask(shortcut.carbonFlags)
    }

    /// A row with a right-aligned value (time on a Space) — a native badge instead of a tab stop.
    private static func valueItem(_ title: String, value: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.badge = NSMenuItemBadge(string: value)
        item.setAccessibilityLabel("\(title), \(value)")
        return item
    }

    /// "Rectangle", "Rectangle and Magnet", "A, B and C" — app names joined the way the language
    /// lists them; "Another app" when the names are unknown.
    private static func joinedNames(_ names: [String]) -> String {
        guard let last = names.last else { return String(localized: "Another app") }
        guard names.count > 1 else { return last }
        let head = names.dropLast().joined(separator: ", ")
        return String(localized: "\(head) and \(last)")
    }

    /// "jump3" for Space 3, "jump0" for Space 10, like `ShortcutStore`.
    private static func jumpShortcutID(for number: Int) -> String {
        "jump\(number == 10 ? 0 : number)"
    }

    static func modifierMask(_ carbonFlags: UInt32) -> NSEvent.ModifierFlags {
        var mask: NSEvent.ModifierFlags = []
        if carbonFlags & UInt32(controlKey) != 0 { mask.insert(.control) }
        if carbonFlags & UInt32(optionKey) != 0 { mask.insert(.option) }
        if carbonFlags & UInt32(shiftKey) != 0 { mask.insert(.shift) }
        if carbonFlags & UInt32(cmdKey) != 0 { mask.insert(.command) }
        return mask
    }

    /// The key-equivalent string NSMenu expects for a virtual key code: function-key characters
    /// for arrows and F-keys, and the current keyboard layout's own character for the rest, so a
    /// non-US layout shows the key the person actually presses.
    static func keyEquivalent(forKeyCode code: UInt32) -> String? {
        let special: [UInt32: Int] = [
            UInt32(kVK_LeftArrow): NSLeftArrowFunctionKey, UInt32(kVK_RightArrow): NSRightArrowFunctionKey,
            UInt32(kVK_DownArrow): NSDownArrowFunctionKey, UInt32(kVK_UpArrow): NSUpArrowFunctionKey,
            UInt32(kVK_F1): NSF1FunctionKey, UInt32(kVK_F2): NSF2FunctionKey, UInt32(kVK_F3): NSF3FunctionKey,
            UInt32(kVK_F4): NSF4FunctionKey, UInt32(kVK_F5): NSF5FunctionKey, UInt32(kVK_F6): NSF6FunctionKey,
            UInt32(kVK_F7): NSF7FunctionKey, UInt32(kVK_F8): NSF8FunctionKey, UInt32(kVK_F9): NSF9FunctionKey,
            UInt32(kVK_F10): NSF10FunctionKey, UInt32(kVK_F11): NSF11FunctionKey, UInt32(kVK_F12): NSF12FunctionKey,
        ]
        if let function = special[code], let scalar = UnicodeScalar(function) { return String(Character(scalar)) }
        switch Int(code) {
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Return: return "\r"
        case kVK_Escape: return "\u{1b}"
        case kVK_Delete: return "\u{8}"
        default: break
        }
        if let typed = layoutCharacter(forKeyCode: code) { return typed }
        let name = Shortcut.keyName(code)
        return name.count == 1 ? name.lowercased() : nil
    }

    private static func layoutCharacter(forKeyCode code: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).lowercased()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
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
    @objc private func showMissionControl() { MissionControlSurface.shared.show() }
    @objc private func showExpose() { ExposeController.shared.toggle(.currentSpace) }
    @objc private func showLaunchpad() { LaunchpadSurface.shared.show() }

    @objc private func openSettings() {
        if let onOpenSettings {
            onOpenSettings()
            return
        }
        // The Settings window does not exist yet; the setup panel is the honest stand-in.
        Panels.shared.showSetup()
    }

    @objc private func openPermissions() { SettingsWindow.shared.show(section: SettingsSection.permissions.rawValue) }
    @objc private func openShortcuts() { SettingsWindow.shared.show(section: SettingsSection.shortcuts.rawValue) }
    @objc private func openEnvironments() { SettingsWindow.shared.show(section: SettingsSection.environments.rawValue) }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func quitConflicts() {
        Permissions.shared.quitConflicts()
        refreshButton()
    }

    @objc private func renameCurrent() {
        guard let current = model.currentSpace else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename This Space")
        alert.informativeText = String(localized: "The name shows in the menu bar, the overview and the switcher.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = store.name(for: current)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.rename(current, to: field.stringValue)
            refreshButton()
        }
    }

    @objc private func saveLayout() {
        DisplayLayoutKeeper.shared.saveManual()
        DisplayLayoutKeeper.shared.saveNow(reason: "menu")
    }

    @objc private func restoreLayout() {
        DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "menu")
    }

    @objc private func applyProfile(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SpaceProfile else { return }
        let report = SpaceProfiles.shared.apply(profile: profile)
        refreshButton()
        // A profile can only partly match the current topology; say what happened instead of
        // silently applying half of it.
        if !report.unmatchedEntries.isEmpty || !report.leftoverSpaces.isEmpty {
            let alert = NSAlert()
            alert.messageText = String(localized: "Space Profile “\(profile.name)”")
            alert.informativeText = report.summary
            alert.addButton(withTitle: String(localized: "OK"))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func captureProfile() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Capture This Setup as a Profile")
        alert.informativeText = String(localized: "The name, icon and color of every Space are saved under this name.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Profile name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Capture"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
        _ = SpaceProfiles.shared.capture(name: field.stringValue)
    }
}
