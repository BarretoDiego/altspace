import SwiftUI
import AppKit
import Carbon.HIToolbox
import ServiceManagement

// MARK: - Sections

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general, modules, appearance, windows, environments, shortcuts, layout, profiles, permissions, diagnostics, about

    /// Pages that bring their own scrolling Form instead of living in the shared ScrollView.
    var ownsScrolling: Bool { false }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .modules: return "Modules"
        case .appearance: return "Appearance"
        case .windows: return "Windows"
        case .environments: return "Environments"
        case .shortcuts: return "Shortcuts"
        case .layout: return "Layout"
        case .profiles: return "Profiles"
        case .permissions: return "Permissions"
        case .diagnostics: return "Diagnostics"
        case .about: return "About"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "How AltSpace starts, saves and behaves."
        case .modules: return "Turn each feature on or off. A module that is off answers none of its shortcuts."
        case .appearance: return "Theme, translucency, colours, sizes and motion for every surface."
        case .environments: return "Spaces and window layouts saved per monitor setup, ready at home and at work."
        case .windows: return "Snap windows with shortcuts and screen edges, move and resize them with modifier drags."
        case .shortcuts: return "Every combination AltSpace answers to."
        case .layout: return "Window snapshots, one per monitor arrangement."
        case .profiles: return "Names, icons and colours for your Spaces."
        case .permissions: return "What macOS must allow, and how AltSpace proves it."
        case .diagnostics: return "The app's own view of itself."
        case .about: return "Licence, credits and the projects AltSpace learned from."
        }
    }

    var icon: Icon {
        switch self {
        case .general: return .rule
        case .modules: return .modules
        case .appearance: return .appearance
        case .windows: return .snap
        case .environments: return .display
        case .shortcuts: return .jump
        case .layout: return .layout
        case .profiles: return .profile
        case .permissions: return .permission
        case .diagnostics: return .info
        case .about: return .about
        }
    }
}

// MARK: - Root

/// The Settings window's content. A native sidebar on the left, one scrolled page on the
/// right. Every value comes from the store that owns it; this view only writes through the
/// same public API the menu uses.
struct SettingsView: View {
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var permissions = Permissions.shared

    @State private var section: SettingsSection = .general
    @State private var hovered: SettingsSection?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 700, minHeight: 520)
        .background(PanelSurface())
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.selectSection)) { note in
            if let id = note.object as? String, let target = SettingsSection(rawValue: id) { section = target }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                    IconView(.spaces, size: 12, color: .accentColor)
                }
                .frame(width: 25, height: 25)

                VStack(alignment: .leading, spacing: 0) {
                    Text("AltSpace")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.92))
                    Text("Settings")
                        .font(Design.Typeface.label)
                        .foregroundStyle(.primary.opacity(0.62))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 36)
            .padding(.bottom, 18)

            VStack(spacing: 2) {
                ForEach(SettingsSection.allCases) { item in
                    sidebarRow(item)
                }
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 12)

            Text("Local-first. No network.")
                .font(Design.Typeface.label)
                .foregroundStyle(.primary.opacity(0.62))
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
    }

    private func sidebarRow(_ item: SettingsSection) -> some View {
        let selected = section == item

        return Button {
            withAnimation(.easeOut(duration: 0.14)) { section = item }
        } label: {
            sidebarRowLabel(item, selected: selected)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hovered = item
            } else if hovered == item {
                hovered = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarRowLabel(_ item: SettingsSection, selected: Bool) -> some View {
        let row = HStack(spacing: 9) {
            IconView(item.icon, size: 12, color: .primary.opacity(selected ? 0.86 : 0.55))
                .frame(width: 16)
            Text(item.title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(.primary.opacity(selected ? 0.95 : 0.70))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.primary.opacity(0.09)
                      : (hovered == item ? Color.primary.opacity(0.05) : .clear))
        )
        .contentShape(Rectangle())

        if selected {
            row.glassSurface(radius: 8, tint: Color.accentColor.opacity(0.28), interactive: false)
        } else {
            row
        }
    }

    // MARK: Content

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(section.title)
                .font(Design.Typeface.display)
                .foregroundStyle(.primary.opacity(0.94))
            Text(section.subtitle)
                .font(Design.Typeface.body)
                .foregroundStyle(.primary.opacity(0.52))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var content: some View {
        scrolledContent
    }

    private var scrolledContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                sectionContent
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .general:
            GeneralSettingsView()
        case .modules:
            ModulesSettingsView()
        case .appearance:
            AppearanceSettingsView()
        case .windows:
            WindowsSettingsView()
        case .environments:
            EnvironmentsSettingsView()
        case .shortcuts:
            ShortcutsSettingsView(store: shortcuts)
        case .layout:
            LayoutSettingsView()
        case .profiles:
            ProfilesSettingsView()
        case .permissions:
            PermissionsSettingsView(permissions: permissions)
        case .diagnostics:
            DiagnosticsSettingsView()
        case .about:
            AboutSettingsView()
        }
    }
}

// MARK: - Modules

private struct ModulesSettingsView: View {
    @State private var states: [FeatureModule: Bool] = Dictionary(
        uniqueKeysWithValues: FeatureModule.allCases.map { ($0, $0.isEnabled) })

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            group("Spaces", [.overview, .quickSwitch, .spaceShortcuts, .transition])
            group("Apps and windows", [.switcher, .expose])
            group("Window management", [.snap, .drag, .environments])
            group("System", [.takeover])
        }
    }

    private func group(_ title: String, _ modules: [FeatureModule]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SettingsGroupLabel(title)
            SettingsCard {
                VStack(spacing: 12) {
                    ForEach(modules) { module in
                        if module != modules.first { Divider().opacity(0.55) }
                        SettingsToggleRow(module.title, detail: module.detail, isOn: binding(module))
                    }
                }
            }
        }
    }

    private func binding(_ module: FeatureModule) -> Binding<Bool> {
        Binding(
            get: { states[module] ?? module.isEnabled },
            set: { value in
                module.setEnabled(value)
                // Read back: Snap/Drag may refuse (for example while Rectangle is running).
                states[module] = module.isEnabled
            })
    }
}

// MARK: - About

/// Required by GPL-3.0 §5(d) ("Appropriate Legal Notices") and by AltSpace's own §7(b) term.
private struct AboutSettingsView: View {
    private struct Credit: Identifiable {
        let name, licence, use, url: String
        var id: String { name }
    }

    private let credits: [Credit] = [
        .init(name: "AltTab", licence: "GPL-3.0", use: "Behaviour reference for the switcher",
              url: "https://github.com/lwouis/alt-tab-macos"),
        .init(name: "Rectangle", licence: "MIT", use: "Behaviour reference for Snap; imports your Rectangle settings",
              url: "https://github.com/rxhanson/Rectangle"),
        .init(name: "Swift Shift", licence: "MIT", use: "Behaviour reference for Drag; imports your Swift Shift settings",
              url: "https://github.com/pablopunk/SwiftShift"),
        .init(name: "spacepal-mcp", licence: "MIT", use: "MCP tool contract, reimplemented",
              url: "https://github.com/HalberdLLC/spacepal-mcp"),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                SettingsGroupLabel("AltSpace \(version)")
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Copyright © 2026 AltSpace contributors.")
                            .font(Design.Typeface.emphasis)
                        Text("AltSpace is free software, licensed under the GNU General Public License, version 3 or later. It comes with ABSOLUTELY NO WARRANTY. You may share and change it under the terms of that licence; any work based on AltSpace must stay open under the same terms and credit AltSpace as its basis.")
                            .font(Design.Typeface.label)
                            .foregroundStyle(.primary.opacity(0.70))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 14) {
                            Link("GNU GPL v3", destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                        }
                        .font(Design.Typeface.label)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                SettingsGroupLabel("Credits")
                SettingsCard {
                    VStack(spacing: 10) {
                        ForEach(credits) { credit in
                            if credit.id != credits.first?.id { Divider().opacity(0.55) }
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Link(credit.name, destination: URL(string: credit.url)!)
                                        .font(Design.Typeface.emphasis)
                                    Text(credit.use)
                                        .font(Design.Typeface.label)
                                        .foregroundStyle(.primary.opacity(0.52))
                                }
                                Spacer(minLength: 8)
                                Text(credit.licence)
                                    .font(Design.Typeface.label)
                                    .foregroundStyle(.primary.opacity(0.60))
                            }
                        }
                        Divider().opacity(0.55)
                        Text("No code from these projects is included. Mission Control, App Exposé and ⌘Tab are Apple's; AltSpace uses only public symbols and the system's APIs.")
                            .font(Design.Typeface.label)
                            .foregroundStyle(.primary.opacity(0.52))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @State private var restoreOnLaunch = Preferences.restoreOnLaunch
    @State private var restoreOnDisplayChange = Preferences.restoreOnDisplayChange
    @State private var autosave = Preferences.autosaveSeconds
    @State private var animateSpaceSwitch = Preferences.animateSpaceSwitch
    @State private var takeOverNative = Preferences.takeOverNative
    @State private var replaceNative = MissionControlOverlay.replaceNative
    @State private var overlayEnabled = MissionControlOverlay.enabled
    @State private var loginStatus = LoginItem.status
    @State private var switcherStyle = SwitcherStyle.current
    @State private var switcherPreview = SwitcherSettings.preview
    @State private var switcherScreen = SwitcherSettings.screen
    @State private var takeoverHotCorners = NativeTakeover.isAreaEnabled(.hotCorners)
    @State private var takeoverGestures = NativeTakeover.isAreaEnabled(.gestures)
    @State private var takeoverKeys = NativeTakeover.isAreaEnabled(.keyboardShortcuts)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            group("Window layout") {
                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsToggleRow("Restore windows on launch",
                                          detail: "Put every window back on the Space and monitor it was on.",
                                          isOn: $restoreOnLaunch)
                        Divider().opacity(0.55)
                        SettingsToggleRow("Restore when monitors change",
                                          detail: "Reapply the snapshot when a display is plugged in or removed.",
                                          isOn: $restoreOnDisplayChange)
                        Divider().opacity(0.55)
                        autosaveRow
                    }
                }
            }

            group("Space switching") {
                SettingsCard {
                    SettingsToggleRow("Animate Space changes",
                                      detail: "Scroll through the Spaces to the one you picked. Turn off for the hard cut.",
                                      isOn: $animateSpaceSwitch)
                }
            }

            group("Mission Control") {
                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsToggleRow("Disable native Mission Control",
                                          detail: "Turns off what opens Apple's Mission Control and App Exposé, and gives every setting back exactly as it was when AltSpace quits.",
                                          isOn: $takeOverNative)
                        if takeOverNative {
                            SettingsToggleRow(NativeTakeover.Area.hotCorners.title, isOn: $takeoverHotCorners)
                            SettingsToggleRow(NativeTakeover.Area.gestures.title, isOn: $takeoverGestures)
                            SettingsToggleRow(NativeTakeover.Area.keyboardShortcuts.title, isOn: $takeoverKeys)
                        }
                        Divider().opacity(0.55)
                        SettingsToggleRow("Replace native Mission Control",
                                          detail: "Dismiss Apple's Mission Control and open AltSpace's overview instead.",
                                          isOn: $replaceNative)
                        Divider().opacity(0.55)
                        SettingsToggleRow("Show Space names in Mission Control",
                                          detail: "A strip of names over the native grid. Used when replacement is off and the overlay is running.",
                                          isOn: $overlayEnabled)
                    }
                }
            }

            group("Window switcher") {
                SettingsCard {
                    VStack(spacing: 12) {
                        HStack {
                            Text("Style").font(Design.Typeface.emphasis)
                            Spacer()
                            Picker("Style", selection: $switcherStyle) {
                                ForEach(SwitcherStyle.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 320)
                        }
                        Divider().opacity(0.55)
                        SettingsToggleRow("Preview the selected window",
                                          detail: "Shows the window where it really is while you pick it.",
                                          isOn: $switcherPreview)
                        Divider().opacity(0.55)
                        HStack {
                            Text("Show on").font(Design.Typeface.emphasis)
                            Spacer()
                            Picker("Show on", selection: $switcherScreen) {
                                ForEach(SwitcherScreenChoice.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden().frame(maxWidth: 320)
                        }
                    }
                }
            }

            group("Startup") {
                SettingsCard {
                    loginRow
                }
            }
        }
        .onChange(of: switcherStyle) { _, value in SwitcherStyle.current = value }
        .onChange(of: switcherPreview) { _, value in SwitcherSettings.preview = value }
        .onChange(of: switcherScreen) { _, value in SwitcherSettings.screen = value }
        .onChange(of: takeoverHotCorners) { _, value in NativeTakeover.setArea(.hotCorners, enabled: value) }
        .onChange(of: takeoverGestures) { _, value in NativeTakeover.setArea(.gestures, enabled: value) }
        .onChange(of: takeoverKeys) { _, value in NativeTakeover.setArea(.keyboardShortcuts, enabled: value) }
        .onChange(of: restoreOnLaunch) { _, value in Preferences.restoreOnLaunch = value }
        .onChange(of: restoreOnDisplayChange) { _, value in Preferences.restoreOnDisplayChange = value }
        .onChange(of: autosave) { _, value in Preferences.autosaveSeconds = value }
        .onChange(of: animateSpaceSwitch) { _, value in Preferences.animateSpaceSwitch = value }
        .onChange(of: takeOverNative) { _, value in
            Preferences.takeOverNative = value
            if value { NativeTakeover.takeOver() } else { NativeTakeover.restore() }
        }
        .onChange(of: replaceNative) { _, value in MissionControlOverlay.replaceNative = value }
        .onChange(of: overlayEnabled) { _, value in MissionControlOverlay.enabled = value }
        .onAppear { loginStatus = LoginItem.status }
    }

    private var autosaveRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Autosave layout")
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary.opacity(0.90))
                Text("Snapshots are taken while AltSpace runs. The interval applies the next time it starts.")
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Text("\(Int(autosave)) s")
                    .font(Design.Typeface.number)
                    .foregroundStyle(.primary.opacity(0.80))
                    .frame(minWidth: 38, alignment: .trailing)
                Stepper("Autosave interval", value: $autosave, in: 15...300, step: 15)
                    .labelsHidden()
            }
        }
    }

    private var loginRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(loginTint)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                Text("Open at login")
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary.opacity(0.90))
                Text(loginDetail)
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                loginAction
                SettingsIconButton(icon: .restore, help: "Refresh login status") {
                    loginStatus = LoginItem.status
                }
            }
        }
    }

    @ViewBuilder
    private var loginAction: some View {
        switch loginStatus {
        case .unsupported:
            Text("Unavailable")
                .font(Design.Typeface.caption)
                .foregroundStyle(.primary.opacity(0.38))
        case .requiresApproval:
            SoftButton(title: "Open Login Items") {
                SMAppService.openSystemSettingsLoginItems()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    loginStatus = LoginItem.status
                }
            }
        case .enabled:
            SoftButton(title: "Turn Off") { loginStatus = LoginItem.toggle() }
        default:
            SoftButton(title: "Turn On") { loginStatus = LoginItem.toggle() }
        }
    }

    private var loginDetail: String {
        switch loginStatus {
        case .enabled: return "AltSpace starts with your Mac."
        case .disabled: return "AltSpace starts only when you open it."
        case .requiresApproval: return "Approve AltSpace in System Settings › General › Login Items."
        case .notFound: return "Not registered with the system yet."
        case .unsupported: return "Not available in this build."
        }
    }

    private var loginTint: Color {
        switch loginStatus {
        case .enabled: return SettingsTint.green
        case .requiresApproval: return SettingsTint.orange
        default: return Color.primary.opacity(0.28)
        }
    }

    @ViewBuilder
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SettingsGroupLabel(title)
            content()
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutsSettingsView: View {
    @ObservedObject var store: ShortcutStore

    @State private var recording: String?
    @State private var monitor: Any?
    @State private var notice: SettingsMessage?

    private var groups: [(name: String, items: [Shortcut])] {
        store.groups.compactMap { name in
            let items = store.items.filter { $0.group == name }
            return items.isEmpty ? nil : (name, items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let notice {
                SettingsNoticeView(message: notice)
            }

            ForEach(groups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 8) {
                    SettingsGroupLabel(group.name)
                    SettingsCard(padding: 12) {
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Divider().opacity(0.50)
                                }
                                shortcutRow(item)
                            }
                        }
                    }
                }
            }

            HStack(alignment: .center, spacing: 14) {
                Text("Changes apply immediately. A combination macOS reserves may never reach this window.")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                SoftButton(title: "Restore Defaults") {
                    stopRecording()
                    store.resetAll()
                    notice = SettingsMessage(text: "All shortcuts are back to their defaults.", tone: .success)
                }
            }
            .padding(.top, 2)
        }
        .onDisappear { stopRecording() }
    }

    private func shortcutRow(_ item: Shortcut) -> some View {
        HStack(spacing: 8) {
            Text(item.title)
                .font(Design.Typeface.body)
                .foregroundStyle(.primary.opacity(item.enabled ? 0.88 : 0.42))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            KeyCap(text: item.display)
                .opacity(item.enabled ? 1 : 0.45)

            RecordShortcutButton(recording: recording == item.id) {
                if recording == item.id {
                    stopRecording()
                    notice = nil
                } else {
                    beginRecording(item)
                }
            }

            SettingsIconButton(icon: .restore, help: "Reset \(item.title)") {
                stopRecording()
                store.reset(item.id)
                notice = SettingsMessage(text: "“\(item.title)” is back to its default.", tone: .success)
            }

            Toggle("", isOn: enabledBinding(item))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .frame(width: 34)
                .accessibilityLabel(Text("Enable \(item.title)"))
        }
        .frame(height: 32)
    }

    private func enabledBinding(_ item: Shortcut) -> Binding<Bool> {
        Binding(
            get: { store.item(item.id)?.enabled ?? item.enabled },
            set: { store.setEnabled(item.id, $0) }
        )
    }

    // MARK: Recording

    private func beginRecording(_ item: Shortcut) {
        stopRecording()
        recording = item.id
        notice = SettingsMessage(
            text: "Listening for “\(item.title)”. Press a combination with ⌃, ⌥, ⇧ or ⌘. Esc cancels.",
            tone: .info
        )
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event, for: item)
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        recording = nil
    }

    private func handle(_ event: NSEvent, for item: Shortcut) -> NSEvent? {
        // The monitor is app-local. If the Settings window stopped being key (another panel
        // took over), give the event back instead of swallowing it.
        guard NSApp.keyWindow?.identifier?.rawValue == "altspace.settings" else {
            stopRecording()
            return event
        }

        let keyCode = UInt32(event.keyCode)
        if keyCode == 53 { // esc
            stopRecording()
            notice = nil
            return nil
        }

        // Pure modifier presses arrive as flagsChanged; this is only a belt-and-braces filter.
        let modifierKeyCodes: Set<UInt32> = [55, 56, 57, 58, 59, 60, 61, 62, 63]
        if modifierKeyCodes.contains(keyCode) { return nil }

        let pressed = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var flags: UInt32 = 0
        if pressed.contains(.control) { flags |= UInt32(controlKey) }
        if pressed.contains(.option) { flags |= UInt32(optionKey) }
        if pressed.contains(.shift) { flags |= UInt32(shiftKey) }
        if pressed.contains(.command) { flags |= UInt32(cmdKey) }

        guard flags != 0 else {
            notice = SettingsMessage(
                text: "Add ⌃, ⌥, ⇧ or ⌘ — a shortcut without a modifier would fire while you type.",
                tone: .warning
            )
            return nil
        }

        if let conflict = store.conflict(for: item.id, keyCode: keyCode, carbonFlags: flags) {
            notice = SettingsMessage(
                text: "That combination already belongs to “\(conflict.title)”. Choose another one.",
                tone: .warning
            )
            stopRecording()
            return nil
        }

        store.set(item.id, keyCode: keyCode, carbonFlags: flags)
        let updated = store.item(item.id)?.display ?? Shortcut.keyName(keyCode)
        notice = SettingsMessage(
            text: "“\(item.title)” is now \(updated).",
            tone: .success
        )
        stopRecording()
        return nil
    }
}

private struct RecordShortcutButton: View {
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(recording ? "Listening…" : "Record")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(recording ? Color.accentColor : Color.primary.opacity(0.82))
                .frame(width: 80, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(recording ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(recording ? Color.accentColor.opacity(0.45)
                                      : Color.primary.opacity(0.10), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(recording ? "Listening for a shortcut" : "Record shortcut"))
    }
}

// MARK: - Layout

private struct LayoutSettingsView: View {
    @State private var snapshots: [WindowLayout] = []
    @State private var message: SettingsMessage?
    @State private var applying: String?

    private var layouts: Layouts {
        Layouts(directory: Layouts.defaultDirectory.appendingPathComponent("layouts", isDirectory: true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("A snapshot is kept for each monitor arrangement and is only applied to the arrangement it was saved from.")
                .font(Design.Typeface.label)
                .foregroundStyle(.primary.opacity(0.52))
                .fixedSize(horizontal: false, vertical: true)

            if let message {
                SettingsNoticeView(message: message)
            }

            SettingsCard {
                HStack(spacing: 9) {
                    SoftButton(title: "Save now", prominent: true) { saveNow() }
                    SoftButton(title: "Restore now") { restoreNow() }
                    Spacer(minLength: 8)
                    SettingsIconButton(icon: .restore, help: "Reload snapshots") { load() }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("Snapshots")
                snapshotList
            }
        }
        .onAppear { load() }
    }

    @ViewBuilder
    private var snapshotList: some View {
        if snapshots.isEmpty {
            SettingsEmptyState(icon: .layout,
                               title: "No snapshots yet",
                               detail: "Save one now, or let AltSpace autosave while you work.")
        } else {
            SettingsCard(padding: 12) {
                VStack(spacing: 0) {
                    ForEach(Array(snapshots.enumerated()), id: \.element.name) { index, layout in
                        if index > 0 {
                            Divider().opacity(0.50)
                        }
                        snapshotRow(layout)
                    }
                }
            }
        }
    }

    private func snapshotRow(_ layout: WindowLayout) -> some View {
        HStack(spacing: 11) {
            IconView(.layout, size: 11, color: .primary.opacity(0.45))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName(layout))
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                Text("\(SettingsFormat.snapshot.string(from: layout.savedAt)) · \(SettingsFormat.windows(layout.entries.count))")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if applying == layout.name {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 54)
            } else {
                SoftButton(title: "Apply") { apply(layout) }
            }
        }
        .frame(height: 36)
    }

    private func displayName(_ layout: WindowLayout) -> String {
        if layout.name.hasPrefix("auto-") {
            return "Automatic · \(layout.name.suffix(6))"
        }
        return layout.name == "default" ? "Default" : layout.name
    }

    private func load() {
        snapshots = layouts.layouts()
    }

    private func saveNow() {
        DisplayLayoutKeeper.shared.saveManual()
        DisplayLayoutKeeper.shared.saveNow(reason: "settings")
        message = SettingsMessage(text: "Saving a snapshot of every Space…", tone: .info)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            load()
            message = SettingsMessage(text: "Snapshot saved.", tone: .success)
        }
    }

    private func restoreNow() {
        DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "settings")
        message = SettingsMessage(text: "Restoring windows on this monitor arrangement…", tone: .info)
    }

    private func apply(_ layout: WindowLayout) {
        guard applying == nil else { return }
        let name = layout.name
        let store = layouts
        applying = name
        message = SettingsMessage(text: "Applying “\(displayName(layout))”…", tone: .info)

        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<RestoreReport, Error>
            do {
                result = .success(try store.restore(name: name))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                applying = nil
                switch result {
                case .success(let report):
                    message = SettingsMessage(text: report.summary, tone: report.issues.isEmpty ? .success : .warning)
                case .failure(let error):
                    message = SettingsMessage(text: error.localizedDescription, tone: .warning)
                }
            }
        }
    }
}

// MARK: - Profiles

private struct ProfilesSettingsView: View {
    @State private var saved: [SpaceProfile] = []
    @State private var name = ""
    @State private var message: SettingsMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let message {
                SettingsNoticeView(message: message)
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("Templates")
                SettingsCard(padding: 12) {
                    VStack(spacing: 0) {
                        let templates = SpaceProfiles.shared.templates()
                        ForEach(Array(templates.enumerated()), id: \.element.id) { index, profile in
                            if index > 0 {
                                Divider().opacity(0.50)
                            }
                            profileRow(profile, dated: false)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("Saved profiles")
                if saved.isEmpty {
                    SettingsEmptyState(icon: .profile,
                                       title: "No saved profiles yet",
                                       detail: "Capture the current names, icons and colours to reuse them later.")
                } else {
                    SettingsCard(padding: 12) {
                        VStack(spacing: 0) {
                            ForEach(Array(saved.enumerated()), id: \.element.id) { index, profile in
                                if index > 0 {
                                    Divider().opacity(0.50)
                                }
                                profileRow(profile, dated: true)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("Capture")
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Name this setup", text: $name)
                                .textFieldStyle(.roundedBorder)
                                .font(Design.Typeface.body)
                                .onSubmit(capture)
                            SoftButton(title: "Capture current", prominent: true, action: capture)
                        }
                        Text("Saves the name, icon and colour of every Space as a profile you can apply again.")
                            .font(Design.Typeface.caption)
                            .foregroundStyle(.primary.opacity(0.42))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onAppear { load() }
    }

    private func profileRow(_ profile: SpaceProfile, dated: Bool) -> some View {
        HStack(spacing: 11) {
            HStack(spacing: 3) {
                ForEach(profile.entries.prefix(8), id: \.number) { entry in
                    Circle()
                        .fill(Color(hex: entry.color) ?? Color.primary.opacity(0.18))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 56, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                Text(subtitle(profile, dated: dated))
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            SoftButton(title: "Apply") { apply(profile) }
        }
        .frame(height: 36)
    }

    private func subtitle(_ profile: SpaceProfile, dated: Bool) -> String {
        let count = SettingsFormat.spaces(profile.entries.count)
        guard dated else { return count }
        return "\(SettingsFormat.snapshot.string(from: profile.createdAt)) · \(count)"
    }

    private func load() {
        saved = SpaceProfiles.shared.list()
    }

    private func capture() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            message = SettingsMessage(text: "Name the profile first.", tone: .warning)
            return
        }
        let profile = SpaceProfiles.shared.capture(name: trimmed)
        name = ""
        load()
        message = SettingsMessage(text: "“\(profile.name)” captured with \(SettingsFormat.spaces(profile.entries.count)).", tone: .success)
    }

    private func apply(_ profile: SpaceProfile) {
        let report = SpaceProfiles.shared.apply(profile: profile)
        load()
        message = SettingsMessage(
            text: "“\(profile.name)” — \(report.summary)",
            tone: report.unmatchedEntries.isEmpty ? .success : .warning
        )
    }
}

// MARK: - Permissions

private struct PermissionsSettingsView: View {
    @ObservedObject var permissions: Permissions

    @State private var adHoc = false

    var body: some View {
        let capabilities = PermissionAudit.shared.audit()

        VStack(alignment: .leading, spacing: 16) {
            if adHoc {
                SettingsNoticeView(message: SettingsMessage(
                    text: "This build is ad-hoc signed, so macOS ties every grant to the exact binary. Grants reset after each rebuild. Run tools/setup-signing.sh once to keep them.",
                    tone: .warning
                ))
            }

            if !permissions.conflicts.isEmpty {
                HStack(alignment: .top, spacing: 9) {
                    SettingsNoticeView(message: SettingsMessage(
                        text: "\(conflictNames) is holding the shortcuts AltSpace needs. Quit it to hand them back.",
                        tone: .warning
                    ))
                    SoftButton(title: "Quit", action: permissions.quitConflicts)
                        .padding(.top, 6)
                }
            }

            SettingsCard(padding: 12) {
                VStack(spacing: 0) {
                    ForEach(Array(capabilities.enumerated()), id: \.element.id) { index, capability in
                        if index > 0 {
                            Divider().opacity(0.50)
                        }
                        capabilityRow(capability)
                    }
                }
            }

            SettingsCard {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Grant everything")
                            .font(Design.Typeface.emphasis)
                            .foregroundStyle(.primary.opacity(0.90))
                        Text("Asks macOS for Accessibility, then Screen Recording, in the order it expects.")
                            .font(Design.Typeface.label)
                            .foregroundStyle(.primary.opacity(0.52))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    SoftButton(title: "Grant everything", prominent: true) {
                        PermissionAudit.shared.requestEverything()
                    }
                }
            }
        }
        .onAppear {
            permissions.startPolling()
            DispatchQueue.global(qos: .utility).async {
                let value = PermissionAudit.isAdHoc
                DispatchQueue.main.async { adHoc = value }
            }
        }
        .onDisappear { permissions.stopPolling() }
    }

    private var conflictNames: String {
        permissions.conflicts.compactMap { $0.localizedName }.joined(separator: ", ")
    }

    private func capabilityRow(_ capability: Capability) -> some View {
        HStack(alignment: .top, spacing: 11) {
            levelIcon(capability.level)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(capability.title)
                        .font(Design.Typeface.emphasis)
                        .foregroundStyle(.primary.opacity(0.90))
                    Text(levelLabel(capability.level))
                        .font(.system(size: 11, weight: .semibold))
                        .textCase(.uppercase)
                        .kerning(0.4)
                        .foregroundStyle(levelTint(capability.level))
                }

                Text(capability.detail)
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)

                Text(capability.proof)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)

            capabilityAction(capability)
                .padding(.top, 1)
        }
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func capabilityAction(_ capability: Capability) -> some View {
        if capability.id == "login" {
            switch LoginItem.status {
            case .enabled:
                SoftButton(title: "Turn Off") {
                    _ = LoginItem.toggle()
                    permissions.refresh()
                }
            case .requiresApproval:
                SoftButton(title: "Open Login Items") {
                    SMAppService.openSystemSettingsLoginItems()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { permissions.refresh() }
                }
            case .unsupported:
                EmptyView()
            default:
                SoftButton(title: "Turn On") {
                    _ = LoginItem.toggle()
                    permissions.refresh()
                }
            }
        } else {
            SoftButton(title: capability.level == .missing ? "Grant Access" : "Open Settings") {
                PermissionAudit.shared.openSettings(for: capability.id)
            }
        }
    }

    private func levelIcon(_ level: Capability.Level) -> some View {
        ZStack {
            Circle()
                .fill(levelTint(level).opacity(0.14))
                .frame(width: 26, height: 26)
            IconView(levelSymbol(level), size: 11, color: levelTint(level))
        }
        .accessibilityHidden(true)
    }

    private func levelSymbol(_ level: Capability.Level) -> Icon {
        switch level {
        case .granted: return .ok
        case .missing: return .warning
        case .unknown: return .info
        }
    }

    private func levelLabel(_ level: Capability.Level) -> String {
        switch level {
        case .granted: return "Granted"
        case .missing: return "Missing"
        case .unknown: return "Check"
        }
    }

    private func levelTint(_ level: Capability.Level) -> Color {
        switch level {
        case .granted: return SettingsTint.green
        case .missing: return SettingsTint.orange
        case .unknown: return SettingsTint.blue
        }
    }
}

// MARK: - Diagnostics

private struct HealthEntry: Identifiable {
    let id: String
    let label: String
    let value: String
}

private struct DiagnosticsSettingsView: View {
    @State private var entries: [HealthEntry] = []
    @State private var message: SettingsMessage?
    @State private var registered = CarbonHotKeys.shared.registered
    @State private var tapInstalled = HotKeys.shared.isInstalled
    @State private var refreshTimer: Timer?
    @State private var lastHealthWrite: Date?

    private static let labels: [String: String] = [
        "accessibility": "Accessibility",
        "eventTap": "Event tap",
        "carbonHotKeys": "Carbon hot keys",
        "screenRecording": "Screen recording",
        "captureWorks": "Capture works",
        "signing": "Signing",
        "bundle": "Bundle",
        "updatedAt": "Updated",
    ]

    private static let order = [
        "accessibility", "eventTap", "carbonHotKeys", "screenRecording",
        "captureWorks", "signing", "bundle", "updatedAt",
    ]

    private var healthURL: URL {
        Layouts.defaultDirectory.appendingPathComponent("health.json")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                statTile(title: "Carbon hot keys",
                         value: "\(registered)",
                         healthy: registered > 0)
                statTile(title: "Event tap",
                         value: tapInstalled ? "Installed" : "Off",
                         healthy: tapInstalled)
            }

            if let message {
                SettingsNoticeView(message: message)
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("health.json")
                if entries.isEmpty {
                    SettingsEmptyState(icon: .info,
                                       title: "No health report yet",
                                       detail: "Launch AltSpace normally and the app writes one every ten seconds.")
                } else {
                    SettingsCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 {
                                    Divider().opacity(0.50)
                                }
                                HStack(spacing: 12) {
                                    Text(entry.label)
                                        .font(Design.Typeface.body)
                                        .foregroundStyle(.primary.opacity(0.72))
                                    Spacer(minLength: 8)
                                    Text(entry.value)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.primary.opacity(0.82))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(entry.value)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 26)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text(abbreviated(healthURL.path))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.32))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(healthURL.path)
                    Spacer(minLength: 8)
                    SettingsIconButton(icon: .restore, help: "Reload health.json") { loadHealth(force: true) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SettingsGroupLabel("Support")
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 9) {
                            SoftButton(title: "Open Hotkey Log") { openLog() }
                            SoftButton(title: "Reveal Data Folder") { revealDataFolder() }
                            Spacer(minLength: 8)
                        }
                        Text("The log records every shortcut registration and fire, capped at 300 lines.")
                            .font(Design.Typeface.caption)
                            .foregroundStyle(.primary.opacity(0.42))
                    }
                }
            }
        }
        .onAppear {
            refreshRuntime()
            loadHealth(force: true)
            let timer = Timer(timeInterval: 3, repeats: true) { _ in
                refreshRuntime()
                loadHealth()
            }
            RunLoop.main.add(timer, forMode: .common)
            refreshTimer = timer
        }
        .onDisappear {
            refreshTimer?.invalidate()
            refreshTimer = nil
        }
    }

    private func refreshRuntime() {
        registered = CarbonHotKeys.shared.registered
        tapInstalled = HotKeys.shared.isInstalled
    }

    private func statTile(title: String, value: String, healthy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(healthy ? SettingsTint.green : SettingsTint.orange)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.52))
            }
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.90))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func loadHealth(force: Bool = false) {
        let modified = (try? FileManager.default.attributesOfItem(atPath: healthURL.path))?[.modificationDate] as? Date
        if !force, let modified, modified == lastHealthWrite, !entries.isEmpty { return }
        lastHealthWrite = modified

        guard let data = try? Data(contentsOf: healthURL),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any] else {
            entries = []
            return
        }

        var result: [HealthEntry] = []
        var seen = Set<String>()
        for key in Self.order where object[key] != nil {
            result.append(HealthEntry(id: key, label: Self.labels[key] ?? key, value: format(object[key])))
            seen.insert(key)
        }
        for key in object.keys.sorted() where !seen.contains(key) {
            result.append(HealthEntry(id: key, label: key, value: format(object[key])))
        }
        entries = result
    }

    private func format(_ value: Any?) -> String {
        guard let value else { return "—" }
        if let bool = value as? Bool { return bool ? "yes" : "no" }
        if let number = value as? NSNumber { return number.stringValue }
        if let text = value as? String {
            if let date = SettingsFormat.iso.date(from: text) {
                return SettingsFormat.snapshot.string(from: date)
            }
            return text
        }
        return "\(value)"
    }

    private func openLog() {
        let url = URL(fileURLWithPath: "/tmp/altspace-hotkeys.log")
        guard FileManager.default.fileExists(atPath: url.path) else {
            message = SettingsMessage(text: "No log yet. Use a shortcut once, then try again.", tone: .info)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func revealDataFolder() {
        let url = Layouts.defaultDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func abbreviated(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

// MARK: - Shared pieces

private enum SettingsTint {
    static let green = Color(red: 0.36, green: 0.78, blue: 0.52)
    static let orange = Color(red: 0.95, green: 0.67, blue: 0.30)
    static let blue = Color(red: 0.42, green: 0.66, blue: 1.0)
}

private enum SettingsFormat {
    static let snapshot: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static let iso = ISO8601DateFormatter()

    static func windows(_ count: Int) -> String {
        count == 1 ? "1 window" : "\(count) windows"
    }

    static func spaces(_ count: Int) -> String {
        count == 1 ? "1 Space" : "\(count) Spaces"
    }
}

private struct SettingsMessage: Equatable {
    enum Tone { case info, warning, success }
    var text: String
    var tone: Tone = .info
}

private struct SettingsNoticeView: View {
    let message: SettingsMessage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            IconView(icon, size: 11, color: tint)
                .padding(.top, 1)
            Text(message.text)
                .font(Design.Typeface.label)
                .foregroundStyle(.primary.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.12 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
        )
    }

    private var tint: Color {
        switch message.tone {
        case .info: return SettingsTint.blue
        case .warning: return SettingsTint.orange
        case .success: return SettingsTint.green
        }
    }

    private var icon: Icon {
        switch message.tone {
        case .info: return .info
        case .warning: return .warning
        case .success: return .ok
        }
    }
}

struct SettingsCard<Content: View>: View {
    let padding: CGFloat
    let content: Content
    @Environment(\.colorScheme) private var scheme

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                    .fill(Color.primary.opacity(scheme == .dark ? 0.055 : 0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary.opacity(0.90))
                if let detail {
                    Text(detail)
                        .font(Design.Typeface.label)
                        .foregroundStyle(.primary.opacity(0.52))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text(title))
        }
    }
}

struct SettingsGroupLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.8)
            .foregroundStyle(.primary.opacity(0.66))
            .padding(.leading, 2)
    }
}

private struct SettingsIconButton: View {
    let icon: Icon
    let help: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            IconView(icon, size: 11, color: .primary.opacity(hovered ? 0.82 : 0.50))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.10 : 0.055))
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

private struct SettingsEmptyState: View {
    let icon: Icon
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            IconView(icon, size: 18, weight: .regular, color: .primary.opacity(0.25))
            Text(title)
                .font(Design.Typeface.emphasis)
                .foregroundStyle(.primary.opacity(0.68))
            Text(detail)
                .font(Design.Typeface.label)
                .foregroundStyle(.primary.opacity(0.62))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 18)
        .background(
            RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10),
                              style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }
}

#Preview("AltSpace Settings") {
    SettingsView()
        .frame(width: 760, height: 560)
}
