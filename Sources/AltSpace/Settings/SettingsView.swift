// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import Carbon.HIToolbox
import ServiceManagement

// MARK: - Sections

/// The pages of the Settings window, in sidebar order. Every setting lives on exactly one page.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, modules, appearance, shortcuts
    case profiles, windows, environments
    case switcher, launchpad
    case permissions, diagnostics, about

    var id: String { rawValue }

    /// Page ids other code may still pass to `SettingsWindow.show(section:)` or a deep link.
    /// "layout" was its own page; window snapshots now live under Environments.
    static func resolve(_ id: String) -> SettingsSection? {
        switch id {
        case "layout", "snapshots": return .environments
        case "spaceProfiles": return .profiles
        case "snap", "drag": return .windows
        case "expose": return .switcher
        default: return SettingsSection(rawValue: id)
        }
    }

    /// Sidebar groups, like System Settings: a few top pages, then pages by subject.
    enum Group: String, CaseIterable, Identifiable {
        case main, spaces, apps, system

        var id: String { rawValue }

        var title: String? {
            switch self {
            case .main: return nil
            case .spaces: return String(localized: "Spaces & Windows")
            case .apps: return String(localized: "Apps")
            case .system: return String(localized: "System")
            }
        }

        var sections: [SettingsSection] {
            switch self {
            case .main: return [.general, .modules, .appearance, .shortcuts]
            case .spaces: return [.profiles, .windows, .environments]
            case .apps: return [.switcher, .launchpad]
            case .system: return [.permissions, .diagnostics, .about]
            }
        }
    }

    /// ⌘1 … ⌘9 select the first nine pages in sidebar order.
    static var keyboardOrder: [SettingsSection] {
        Array(Group.allCases.flatMap(\.sections).prefix(9))
    }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .modules: return String(localized: "Modules")
        case .appearance: return String(localized: "Appearance")
        case .shortcuts: return String(localized: "Shortcuts")
        case .profiles: return String(localized: "Space Profiles")
        case .windows: return String(localized: "Snap & Drag")
        case .environments: return String(localized: "Environments")
        case .switcher: return String(localized: "Switcher")
        case .launchpad: return String(localized: "Launchpad")
        case .permissions: return String(localized: "Permissions")
        case .diagnostics: return String(localized: "Diagnostics")
        case .about: return String(localized: "About")
        }
    }

    var subtitle: String {
        switch self {
        case .general: return String(localized: "How AltSpace starts, and the setup guide.")
        case .modules: return String(localized: "Turn each feature on or off. A module that is off answers none of its shortcuts.")
        case .appearance: return String(localized: "Theme, translucency, colors, sizes and motion of the overview, switcher and other overlays. This window follows your Mac's appearance.")
        case .shortcuts: return String(localized: "Every key combination AltSpace answers to.")
        case .profiles: return String(localized: "Names, icons and colors for your Spaces, saved as profiles you can apply again.")
        case .windows: return String(localized: "Snap windows with shortcuts and screen edges; move and resize them with modifier drags.")
        case .environments: return String(localized: "Monitor setups with their Spaces and window layouts, and the window snapshots AltSpace keeps for each arrangement.")
        case .switcher: return String(localized: "How the app and window switcher looks and where it appears.")
        case .launchpad: return String(localized: "Pages, density, hidden apps and the saved layout of the Launchpad.")
        case .permissions: return String(localized: "What macOS must allow, and how AltSpace proves it.")
        case .diagnostics: return String(localized: "What AltSpace knows about itself, for troubleshooting.")
        case .about: return String(localized: "Version, license and credits.")
        }
    }

    var icon: Icon {
        switch self {
        case .general: return .general
        case .modules: return .modules
        case .appearance: return .palette
        case .shortcuts: return .keyboard
        case .profiles: return .profiles
        case .windows: return .snap
        case .environments: return .displays
        case .switcher: return .switcher
        case .launchpad: return .launchpad
        case .permissions: return .shield
        case .diagnostics: return .diagnostics
        case .about: return .aboutCircle
        }
    }

    /// Badge colour in the sidebar (white glyph on a filled rounded square, as in System Settings).
    var tint: Color {
        switch self {
        case .general, .shortcuts, .about: return Color(nsColor: .systemGray)
        case .modules: return Color(nsColor: .systemBlue)
        case .appearance: return Color(nsColor: .systemIndigo)
        case .profiles: return Color(nsColor: .systemPurple)
        case .windows: return Color(nsColor: .systemTeal)
        case .environments: return Color(nsColor: .systemBlue)
        case .switcher: return Color(nsColor: .systemOrange)
        case .launchpad: return Color(nsColor: .systemPink)
        case .permissions: return Color(nsColor: .systemBlue)
        case .diagnostics: return Color(nsColor: .systemGreen)
        }
    }
}

/// Fixed measurements of the window chrome.
enum SettingsLayout {
    /// Height of the unified toolbar the window carries (traffic lights sit centred in it).
    static let toolbar: CGFloat = 52
    static let sidebarWidth: CGFloat = 212
    static let pagePadding: CGFloat = 24
}

// MARK: - Root

/// The Settings window's content: a native source-list sidebar (arrow keys, ⌘1–9, VoiceOver
/// table semantics) and one scrolled page. Every value comes from the store that owns it; this
/// view only writes through the same public API the menu uses.
struct SettingsView: View {
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var permissions = Permissions.shared

    @State private var selection: SettingsSection?
    /// The page is scrolled away from its top: the header shows its hairline.
    @State private var scrolled = false
    @FocusState private var sidebarFocused: Bool

    init(section: String? = nil) {
        _selection = State(initialValue: section.flatMap(SettingsSection.resolve) ?? .general)
    }

    private var section: SettingsSection { selection ?? .general }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
        }
        .frame(minWidth: 700, minHeight: 520)
        .environment(\.settingsChrome, true)
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.selectSection)) { note in
            if let id = note.object as? String, let target = SettingsSection.resolve(id) { selection = target }
        }
        .onChange(of: selection) { old, new in
            // A ⌘-click can clear a List selection; a Settings window always shows a page.
            if new == nil { selection = old ?? .general }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(SettingsSection.Group.allCases) { group in
                Section {
                    ForEach(group.sections) { item in
                        SettingsSidebarRow(section: item)
                            .tag(item)
                    }
                } header: {
                    if let title = group.title { Text(title) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .focused($sidebarFocused)
        .accessibilityLabel("Settings pages")
        // The list starts below the toolbar row that holds the traffic lights.
        .padding(.top, SettingsLayout.toolbar - 10)
        .frame(width: SettingsLayout.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(VisualEffect(material: .sidebar, blending: .behindWindow))
        .onAppear { DispatchQueue.main.async { sidebarFocused = true } }
    }

    // MARK: Detail

    /// The page title is a pinned header with its own opaque background, drawn above the scroll
    /// view. Under a full-size-content toolbar the scroll view's content extends up into the title
    /// bar's safe area, so a header without a background (or drawn below the scroll view) let the
    /// rows show through the title while scrolling. The scroll view is clipped to its own frame
    /// and a hairline appears under the header once the page scrolls, as in System Settings.
    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(title: section.title, showsDivider: scrolled && section != .appearance)
                .zIndex(1)

            if section == .appearance {
                AppearancePreviewBar()
                    .background(SettingsPalette.background)
                    .zIndex(1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(section.subtitle)
                        .font(Design.Typeface.body)
                        .foregroundStyle(SettingsPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    sectionContent
                }
                .padding(.horizontal, SettingsLayout.pagePadding)
                .padding(.top, section == .appearance ? 14 : 2)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(ScrolledPastTop(scrolled: $scrolled))
            .clipped()
            .id(section)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsPalette.background)
        .onChange(of: section) { _, _ in scrolled = false }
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
        case .shortcuts:
            ShortcutsSettingsView(store: shortcuts)
        case .profiles:
            ProfilesSettingsView()
        case .windows:
            WindowsSettingsView()
        case .environments:
            VStack(alignment: .leading, spacing: 22) {
                EnvironmentsSettingsView()
                WindowSnapshotsSettingsView()
            }
        case .switcher:
            SwitcherSettingsView()
        case .launchpad:
            LaunchpadSettingsView()
        case .permissions:
            PermissionsSettingsView(permissions: permissions)
        case .diagnostics:
            DiagnosticsSettingsView()
        case .about:
            AboutSettingsView()
        }
    }
}

/// The page title over the content column, in the toolbar row. Opaque, so nothing scrolled under
/// it can show through; the hairline under it appears once the page is scrolled.
private struct SettingsPageHeader: View {
    let title: String
    let showsDivider: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SettingsLayout.pagePadding)
        .frame(height: SettingsLayout.toolbar)
        .background(SettingsPalette.background)
        .overlay(alignment: .bottom) {
            Divider().opacity(showsDivider ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.15), value: showsDivider)
    }
}

/// Reports whether a scroll view's content has moved away from its top (macOS 15+; on macOS 14
/// the header keeps no hairline, which is how it looked before).
private struct ScrolledPastTop: ViewModifier {
    @Binding var scrolled: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 1
            } action: { _, isScrolled in
                scrolled = isScrolled
            }
        } else {
            content
        }
    }
}

private struct SettingsSidebarRow: View {
    let section: SettingsSection

    var body: some View {
        Label {
            Text(section.title)
        } icon: {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(section.tint.gradient)
                .frame(width: 20, height: 20)
                .overlay(
                    Image(systemName: section.icon.rawValue)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                )
                .accessibilityHidden(true)
        }
        .help(shortcutHelp)
    }

    private var shortcutHelp: String {
        guard let index = SettingsSection.keyboardOrder.firstIndex(of: section) else { return section.title }
        return "\(section.title) (⌘\(index + 1))"
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @State private var loginStatus = LoginItem.status
    @State private var language = AppLanguage.current
    /// The choice differs from what this process loaded: offer the relaunch that applies it.
    @State private var needsRelaunch = false
    /// The setup guide, as a sheet on this window (the menu bar opens it as its own panel).
    @State private var showingSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Startup") {
                SettingsCard {
                    loginRow
                }
            }

            SettingsGroup("Language") {
                SettingsCard {
                    SettingsRow("App language",
                                detail: needsRelaunch ? "Relaunch AltSpace to switch the language."
                                                      : "The language of AltSpace's menus, panels and settings.") {
                        HStack(spacing: 8) {
                            if needsRelaunch {
                                SoftButton(title: "Relaunch Now") { AppLanguage.relaunch() }
                            }
                            Picker("", selection: $language) {
                                ForEach(AppLanguage.allCases) { option in
                                    Text(verbatim: option.title).tag(option)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .onChange(of: language) { _, value in
                                needsRelaunch = AppLanguage.select(value)
                            }
                        }
                    }
                }
            }

            SettingsGroup("Setup") {
                SettingsCard {
                    SettingsRow("Setup guide",
                                detail: "Walks through the permissions AltSpace needs and its main shortcuts.") {
                        SoftButton(title: "Show Setup Guide") { showingSetup = true }
                    }
                }
            }
        }
        .onAppear { loginStatus = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = LoginItem.status
        }
        .sheet(isPresented: $showingSetup, onDismiss: { loginStatus = LoginItem.status }) {
            SetupView(presentation: .sheet, openOverview: {
                showingSetup = false
                Panels.shared.toggleOverview()
            }, close: {
                showingSetup = false
            })
        }
    }

    @ViewBuilder
    private var loginRow: some View {
        switch loginStatus {
        case .requiresApproval:
            SettingsRow("Open at login", detail: "Approve AltSpace in System Settings › General › Login Items.",
                        detailTint: SettingsPalette.orange) {
                SoftButton(title: "Open Login Items…") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        case .unsupported:
            SettingsToggleRow("Open at login", detail: "Not available in this build.", isOn: .constant(false))
                .disabled(true)
        default:
            SettingsToggleRow("Open at login",
                              detail: loginStatus == .enabled ? "AltSpace starts with your Mac."
                                                              : "AltSpace starts only when you open it.",
                              isOn: Binding(
                                get: { loginStatus == .enabled },
                                set: { _ in loginStatus = LoginItem.toggle() }))
        }
    }
}

// MARK: - Modules

private struct ModulesSettingsView: View {
    @State private var states: [FeatureModule: Bool] = Self.readStates()
    @State private var areas: [NativeTakeover.Area: Bool] = Self.readAreas()
    @State private var owned: Set<NativeTakeover.Area> = Set(NativeTakeover.status.owned)
    @State private var kept: Set<NativeTakeover.Area> = NativeTakeover.keptAreas
    @State private var namesStrip = MissionControlOverlay.enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            group("Spaces", [.overview, .missionControl, .quickSwitch, .spaceShortcuts, .transition])
            group("Apps and windows", [.switcher, .expose, .launchpad])
            group("Window management", [.snap, .drag, .environments])
            nativeGroup
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func group(_ title: String, _ modules: [FeatureModule]) -> some View {
        SettingsGroup(title) {
            SettingsCard {
                VStack(spacing: 12) {
                    ForEach(modules) { module in
                        if module != modules.first { SettingsDivider() }
                        SettingsToggleRow(module.title, detail: module.detail, isOn: binding(module))
                    }
                }
            }
        }
    }

    /// The takeover and the switches that only mean something with it on. The dependent rows are
    /// always laid out (indented, disabled while the master is off) so the card never jumps.
    private var nativeGroup: some View {
        let takeover = states[.takeover] ?? FeatureModule.takeover.isEnabled
        return SettingsGroup("Native Mission Control") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsToggleRow(FeatureModule.takeover.title, detail: FeatureModule.takeover.detail,
                                      isOn: binding(.takeover))
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(NativeTakeover.Area.allCases, id: \.self) { area in
                            SettingsToggleRow(area.title, detail: areaDetail(area, takeover: takeover),
                                              isOn: areaBinding(area))
                        }
                    }
                    .padding(.leading, 22)
                    .disabled(!takeover)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("What AltSpace takes over")

                    SettingsDivider()
                    SettingsToggleRow("Show Space names in Mission Control",
                                      detail: "A strip of names over Apple's own Mission Control when AltSpace does not replace it: the takeover is off, or the Spaces overview module is off.",
                                      isOn: Binding(get: { namesStrip },
                                                    set: { MissionControlOverlay.enabled = $0; namesStrip = $0 }))
                }
            }
        }
    }

    /// The area toggles only decide whether macOS's own trigger is turned off; while the
    /// takeover is on, the Mission Control / App Exposé a kept trigger opens is still replaced.
    private func areaDetail(_ area: NativeTakeover.Area, takeover: Bool) -> String {
        guard takeover else { return String(localized: "Stays with macOS while the takeover is off.") }
        let replaced = String(localized: "What it opens is still replaced by AltSpace's (when that module is on).")
        guard areas[area] ?? false else {
            return area == .windowTiling
                ? String(localized: "macOS keeps its edge tiling and drag to top; Snap leaves those drags to macOS.")
                : String(localized: "macOS keeps this trigger. \(replaced)")
        }
        if kept.contains(area) {
            return String(localized: "Some of it you turned back on in System Settings: that stays yours. \(replaced) Switch the area off and on to hand it over again.")
        }
        if owned.contains(area) { return String(localized: "Turned off in macOS now; given back exactly when AltSpace quits.") }
        return area == .windowTiling
            ? String(localized: "Nothing to turn off right now (already off in macOS, or Snap and the Spaces overview are off).")
            : String(localized: "Nothing to turn off right now (already off in macOS, or its module is off).")
    }

    private func binding(_ module: FeatureModule) -> Binding<Bool> {
        Binding(
            get: { states[module] ?? module.isEnabled },
            set: { value in
                module.setEnabled(value)
                // Read back: Snap/Drag may refuse (for example while Rectangle is running).
                reload()
                if value, !module.isEnabled { offerToQuitCompetitor(for: module) }
            })
    }

    /// Snap or Drag refused to start because Rectangle / Swift Shift holds the same keys and
    /// drags: offer to quit the other app (only on this explicit click) and try again.
    private func offerToQuitCompetitor(for module: FeatureModule) {
        let windowModule: WindowModules.Module
        switch module {
        case .snap: windowModule = .snap
        case .drag: windowModule = .drag
        default: return
        }
        guard let running = WindowModules.shared.runningCompetitor(for: windowModule) else { return }
        let alert = NSAlert()
        let competitor = windowModule.competitorName
        alert.messageText = String(localized: "Quit \(competitor) to Turn On \(loc(module.title))?")
        alert.informativeText = String(localized: "\(competitor) is running and answers the same shortcuts and drags. Both can't be on at once.")
        alert.addButton(withTitle: String(localized: "Quit \(competitor)"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        running.terminate()
        // Give it a moment to exit, then try again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            module.setEnabled(true)
            reload()
        }
    }

    private func areaBinding(_ area: NativeTakeover.Area) -> Binding<Bool> {
        Binding(
            get: { areas[area] ?? NativeTakeover.isAreaEnabled(area) },
            set: { value in
                NativeTakeover.setArea(area, enabled: value)
                reload()
            })
    }

    private func reload() {
        states = Self.readStates()
        areas = Self.readAreas()
        owned = Set(NativeTakeover.status.owned)
        kept = NativeTakeover.keptAreas
        namesStrip = MissionControlOverlay.enabled
    }

    private static func readStates() -> [FeatureModule: Bool] {
        Dictionary(uniqueKeysWithValues: FeatureModule.allCases.map { ($0, $0.isEnabled) })
    }

    private static func readAreas() -> [NativeTakeover.Area: Bool] {
        Dictionary(uniqueKeysWithValues: NativeTakeover.Area.allCases.map { ($0, NativeTakeover.isAreaEnabled($0)) })
    }
}

// MARK: - Switcher

private struct SwitcherSettingsView: View {
    @State private var style = SwitcherStyle.current
    @State private var preview = SwitcherSettings.preview
    @State private var screen = SwitcherSettings.screen

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Window switcher") {
                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsRow("Style", detail: nil) {
                            Picker("Style", selection: $style) {
                                ForEach(SwitcherStyle.allCases) { Text(loc($0.title)).tag($0) }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        SettingsDivider()
                        SettingsToggleRow("Preview the selected window",
                                          detail: "Shows the window where it really is while you pick it.",
                                          isOn: $preview)
                        SettingsDivider()
                        SettingsRow("Show on", detail: nil) {
                            Picker("Show on", selection: $screen) {
                                ForEach(SwitcherScreenChoice.allCases) { Text(loc($0.title)).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
            }

            SettingsFootnote("Shortcuts for the switcher and Exposé are in Shortcuts; turn either one off in Modules.")
        }
        .onChange(of: style) { _, value in SwitcherStyle.current = value }
        .onChange(of: preview) { _, value in SwitcherSettings.preview = value }
        .onChange(of: screen) { _, value in SwitcherSettings.screen = value }
    }
}

// MARK: - Shortcuts

/// While the Shortcuts page records a combination, nothing AltSpace owns may fire on it: the
/// typed keys have to reach the recorder. Snap's bindings, AltSpace's Carbon hot keys and the
/// event tap are all stood down, then one full re-registration (`FeatureModules.onChange`, the
/// app delegate's `registerHotKeys`) puts everything back, including the tap's bypass rule.
private enum ShortcutRecorderGate {
    private(set) static var isActive = false

    static func begin() {
        guard !isActive else { return }
        isActive = true
        HotKeys.shared.isSuspended = true            // the tap lets every key through
        CarbonHotKeys.shared.suspend(true)           // AltSpace's own Carbon hot keys
        SnapModule.suspendHotKeys(true)              // re-registers without Snap's bindings
    }

    static func end() {
        guard isActive else { return }
        isActive = false
        SnapModule.suspendHotKeys(false)
        CarbonHotKeys.shared.suspend(false)
        HotKeys.shared.isSuspended = false
        FeatureModules.onChange?()
    }
}

/// Combinations macOS itself answers to (System Settings › Keyboard › Keyboard Shortcuts),
/// read with the public `CopySymbolicHotKeys`. Only enabled ones count.
private enum SystemShortcuts {
    static func isTaken(keyCode: UInt32, carbonFlags: UInt32) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return false }
        let relevant = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        return entries.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let modifiers = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { return false }
            return code == keyCode && modifiers & relevant == carbonFlags & relevant
        }
    }
}

private struct ShortcutsSettingsView: View {
    @ObservedObject var store: ShortcutStore

    @State private var recording: String?
    @State private var monitor: Any?
    @State private var notice: SettingsMessage?
    @State private var failed: Set<String> = CarbonHotKeys.shared.failedIDs

    private var groups: [(name: String, items: [Shortcut])] {
        store.groups.compactMap { name in
            let items = store.items.filter { $0.group == name }
            return items.isEmpty ? nil : (name, items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let notice {
                SettingsNoticeView(message: notice)
            }

            if !refusedTitles.isEmpty {
                let list = refusedTitles.joined(separator: ", ")
                SettingsNoticeView(message: SettingsMessage(
                    text: String(localized: "macOS refused \(refusedTitles.count) shortcuts because another app already uses the combination: \(list). Record another combination or quit that app."),
                    tone: .warning))
            }

            ForEach(groups, id: \.name) { group in
                SettingsGroup(group.name) {
                    SettingsCard(padding: 12) {
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { SettingsDivider() }
                                shortcutRow(item)
                            }
                        }
                    }
                }
            }

            HStack(alignment: .center, spacing: 14) {
                SettingsFootnote("Changes apply immediately. While a row is recording, AltSpace's own shortcuts are paused. A combination macOS reserves (⌘Tab, ⌘Space) may never reach this window.")
                Spacer(minLength: 8)
                SoftButton(title: "Restore Defaults") {
                    stopRecording()
                    store.resetAll()
                    notice = SettingsMessage(text: String(localized: "All shortcuts are back to their defaults."), tone: .success)
                }
            }
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: CarbonHotKeys.didChangeNotification)) { _ in
            failed = CarbonHotKeys.shared.failedIDs
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            // Never leave the shortcuts paused behind a window the person moved away from.
            if (note.object as? NSWindow)?.identifier?.rawValue == "altspace.settings" { stopRecording() }
        }
    }

    private var refusedTitles: [String] {
        store.items.filter { failed.contains($0.id) && $0.enabled }.map { loc($0.title) }
    }

    /// Why a row's combination will not fire right now, or nil when it will.
    private func status(_ item: Shortcut) -> (text: String, tone: SettingsMessage.Tone)? {
        guard item.enabled else { return nil }
        if failed.contains(item.id) {
            return (String(localized: "Not registered: another app already uses this combination."), .warning)
        }
        if DeadKeys.skipsByDefault(item, isDeadKey: DeadKeys.isDeadKey) {
            return (String(localized: "Off on this keyboard layout: \(item.display) types accents here. Record it again to use it anyway."), .info)
        }
        if let action = store.snapOverride(for: item.id) {
            return (String(localized: "Snap’s “\(loc(action.title))” uses this combination while Snap is on."), .warning)
        }
        if let module = FeatureModule.allCases.first(where: { $0.owns(shortcutID: item.id) }), !module.isEnabled {
            return (String(localized: "Inactive: the \(loc(module.title)) module is off."), .info)
        }
        return nil
    }

    private func shortcutRow(_ item: Shortcut) -> some View {
        let problem = status(item)
        let title = loc(item.title)
        let isRecording = recording == item.id
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Design.Typeface.body)
                    .foregroundStyle(item.enabled ? SettingsPalette.primaryText : SettingsPalette.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem {
                    Text(problem.text)
                        .font(Design.Typeface.label)
                        .foregroundStyle(problem.tone == .warning ? SettingsPalette.orange : SettingsPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 6)

            KeyCap(text: item.display)
                .opacity(item.enabled ? 1 : 0.55)
                .accessibilityLabel("Current combination \(item.display)")

            Button(isRecording ? String(localized: "Press Keys…") : String(localized: "Record")) {
                if recording == item.id {
                    stopRecording()
                    notice = nil
                } else {
                    beginRecording(item)
                }
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? Color.accentColor : nil)
            .frame(minWidth: 96)
            .fixedSize()
            .accessibilityLabel(isRecording ? String(localized: "Listening for a new combination for \(title)")
                                            : String(localized: "Record a new combination for \(title)"))

            SettingsIconButton(icon: .restore, help: String(localized: "Reset “\(title)” to its default")) {
                stopRecording()
                store.reset(item.id)
                notice = SettingsMessage(text: String(localized: "“\(title)” is back to its default."), tone: .success)
            }

            Toggle(String(localized: "Enable \(title)"), isOn: enabledBinding(item))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 36)
        .accessibilityElement(children: .contain)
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
        ShortcutRecorderGate.begin()
        notice = SettingsMessage(
            text: String(localized: "Listening for “\(loc(item.title))”. Press a combination with ⌃, ⌥ or ⌘ (⇧ may be added). Esc cancels."),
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
        ShortcutRecorderGate.end()
    }

    private func handle(_ event: NSEvent, for item: Shortcut) -> NSEvent? {
        // The monitor is app-local. If the Settings window stopped being key (another panel
        // took over), give the event back instead of swallowing it.
        guard NSApp.keyWindow?.identifier?.rawValue == "altspace.settings" else {
            stopRecording()
            return event
        }

        let keyCode = UInt32(event.keyCode)
        if keyCode == UInt32(kVK_Escape) {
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

        guard ShortcutStore.isUsableGlobal(keyCode: keyCode, carbonFlags: flags) else {
            // Keep listening: the person is still looking for the right combination.
            notice = SettingsMessage(
                text: String(localized: "Add ⌃, ⌥ or ⌘ — a shortcut with only ⇧, or no modifier, would fire while you type."),
                tone: .warning
            )
            return nil
        }

        let pressedName = Shortcut(id: "", title: "", group: "", keyCode: keyCode, carbonFlags: flags,
                                   requiresTap: false, enabled: true).display

        if let owner = store.conflictBy(item.id, keyCode: keyCode, carbonFlags: flags) {
            notice = SettingsMessage(text: String(localized: "\(pressedName): \(owner.message) Choose another one."), tone: .warning)
            stopRecording()
            return nil
        }

        // A Carbon hot key on a combination macOS answers itself never fires; the event-tap
        // shortcuts (⌥Tab, ⌃Space …) can take one over, so they only get a note.
        let systemOwned = SystemShortcuts.isTaken(keyCode: keyCode, carbonFlags: flags)
        if systemOwned && !item.requiresTap {
            notice = SettingsMessage(
                text: String(localized: "macOS already uses \(pressedName) (System Settings › Keyboard › Keyboard Shortcuts). Choose another one, or turn it off there first."),
                tone: .warning)
            stopRecording()
            return nil
        }

        guard store.set(item.id, keyCode: keyCode, carbonFlags: flags, origin: "settings") else {
            notice = SettingsMessage(text: String(localized: "\(pressedName) can't be a global shortcut. Choose another one."), tone: .warning)
            stopRecording()
            return nil
        }
        stopRecording()   // re-registers everything, so the result below is the real one

        let updated = store.item(item.id)?.display ?? pressedName
        let title = loc(item.title)
        if CarbonHotKeys.shared.failedIDs.contains(item.id) {
            notice = SettingsMessage(
                text: String(localized: "“\(title)” is now \(updated), but macOS refused it: another app already uses that combination."),
                tone: .warning)
        } else if systemOwned {
            notice = SettingsMessage(
                text: String(localized: "“\(title)” is now \(updated). macOS also uses it; AltSpace answers first while it runs."),
                tone: .info)
        } else {
            notice = SettingsMessage(text: String(localized: "“\(title)” is now \(updated)."), tone: .success)
        }
        return nil
    }
}

// MARK: - Window snapshots (Environments page)

/// The automatic per-arrangement window snapshots and their restore rules. Shown on the
/// Environments page under its own heading; it used to be the separate "Layout" page plus a
/// "Window layout" group on General.
private struct WindowSnapshotsSettingsView: View {
    @State private var snapshots: [WindowLayout] = []
    @State private var message: SettingsMessage?
    @State private var applying: String?
    @State private var restoreOnLaunch = Preferences.restoreOnLaunch
    @State private var restoreOnDisplayChange = Preferences.restoreOnDisplayChange
    @State private var autosave = Preferences.autosaveSeconds

    private var layouts: Layouts {
        Layouts(directory: Layouts.defaultDirectory.appendingPathComponent("layouts", isDirectory: true))
    }

    var body: some View {
        SettingsGroup("Window snapshots") {
            VStack(alignment: .leading, spacing: 12) {
                SettingsFootnote("Besides environments, AltSpace keeps a snapshot of where every window is for each monitor arrangement, and only applies it to the arrangement it was saved from.")

                if let message {
                    SettingsNoticeView(message: message)
                }

                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsToggleRow("Restore windows on launch",
                                          detail: "Put every window back on the Space and monitor it was on.",
                                          isOn: $restoreOnLaunch)
                        SettingsDivider()
                        SettingsToggleRow("Restore when monitors change",
                                          detail: "Reapply the snapshot when a display is plugged in or removed.",
                                          isOn: $restoreOnDisplayChange)
                        SettingsDivider()
                        SettingsRow("Autosave every",
                                    detail: "Applies the next time AltSpace starts.") {
                            HStack(spacing: 6) {
                                Text("\(Int(autosave)) s")
                                    .font(Design.Typeface.body.monospacedDigit())
                                    .frame(minWidth: 44, alignment: .trailing)
                                Stepper("Autosave interval", value: $autosave, in: 15...300, step: 15)
                                    .labelsHidden()
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Autosave interval, \(Int(autosave)) seconds")
                        }
                        SettingsDivider()
                        HStack(spacing: 8) {
                            SoftButton(title: "Save Now", prominent: true) { saveNow() }
                            SoftButton(title: "Restore Now") { restoreNow() }
                            Spacer(minLength: 8)
                            SettingsIconButton(icon: .restore, help: "Reload the snapshot list") { load() }
                        }
                    }
                }

                snapshotList
            }
        }
        .onAppear { load() }
        .onChange(of: restoreOnLaunch) { _, value in Preferences.restoreOnLaunch = value }
        .onChange(of: restoreOnDisplayChange) { _, value in Preferences.restoreOnDisplayChange = value }
        .onChange(of: autosave) { _, value in Preferences.autosaveSeconds = value }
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
                        if index > 0 { SettingsDivider() }
                        snapshotRow(layout)
                    }
                }
            }
        }
    }

    private func snapshotRow(_ layout: WindowLayout) -> some View {
        HStack(spacing: 11) {
            IconView(.layout, size: 12, color: SettingsPalette.tertiary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayName(layout))
                    .font(Design.Typeface.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(displayName(layout))
                Text(verbatim: "\(SettingsFormat.snapshot.string(from: layout.savedAt)) · \(SettingsFormat.windows(layout.entries.count))") // l10n-ignore
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if applying == layout.name {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 60)
            } else {
                SoftButton(title: "Apply") { apply(layout) }
                    .accessibilityLabel("Apply \(displayName(layout))")
            }
        }
        .padding(.vertical, 6)
    }

    /// Autosaved snapshots are files named by a hash of the monitor arrangement ("auto-9f3c…").
    /// People read the monitors instead: their names when connected, else how many there were.
    private func displayName(_ layout: WindowLayout) -> String {
        if layout.name.hasPrefix("auto-") {
            var displays: [String] = []
            for entry in layout.entries {
                // "displayUUID#n": `positionKey`, or the Space key of files from earlier builds.
                let key = entry.positionKey ?? (entry.spaceKey.contains("#") ? entry.spaceKey : nil)
                guard let uuid = key?.split(separator: "#").first.map(String.init), !displays.contains(uuid) else { continue }
                displays.append(uuid)
            }
            let names = displays.compactMap { uuid in
                NSScreen.screens.first(where: { $0.displayUUID == uuid }).map { Design.cleanDisplayName($0.localizedName) }
            }
            if !displays.isEmpty, names.count == displays.count {
                let joined = names.joined(separator: " + ")
                return String(localized: "Automatic · \(joined)")
            }
            if !displays.isEmpty { return String(localized: "Automatic · \(displays.count) displays") }
            return String(localized: "Automatic snapshot")
        }
        return layout.name == "default" ? String(localized: "Default") : layout.name
    }

    private func load() {
        // Sample renders (`--render-screenshots`) list no snapshot of this Mac's windows.
        snapshots = SpacesModel.sampleMode ? [] : layouts.layouts()
    }

    private func saveNow() {
        DisplayLayoutKeeper.shared.saveManual()
        DisplayLayoutKeeper.shared.saveNow(reason: "settings")
        message = SettingsMessage(text: String(localized: "Saving a snapshot of every Space…"), tone: .info)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            load()
            message = SettingsMessage(text: String(localized: "Snapshot saved."), tone: .success)
        }
    }

    private func restoreNow() {
        DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "settings")
        message = SettingsMessage(text: String(localized: "Restoring windows on this monitor arrangement…"), tone: .info)
    }

    private func apply(_ layout: WindowLayout) {
        guard applying == nil else { return }
        let name = layout.name
        let store = layouts
        applying = name
        message = SettingsMessage(text: String(localized: "Applying “\(displayName(layout))”…"), tone: .info)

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

// MARK: - Space Profiles

private struct ProfilesSettingsView: View {
    @State private var saved: [SpaceProfile] = []
    @State private var name = ""
    @State private var message: SettingsMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let message {
                SettingsNoticeView(message: message)
            }

            SettingsGroup("Templates") {
                SettingsCard(padding: 12) {
                    VStack(spacing: 0) {
                        let templates = SpaceProfiles.shared.templates()
                        ForEach(Array(templates.enumerated()), id: \.element.id) { index, profile in
                            if index > 0 { SettingsDivider() }
                            profileRow(profile, dated: false)
                        }
                    }
                }
            }

            SettingsGroup("Saved profiles") {
                if saved.isEmpty {
                    SettingsEmptyState(icon: .profile,
                                       title: "No saved profiles yet",
                                       detail: "Capture the current names, icons and colors to reuse them later.")
                } else {
                    SettingsCard(padding: 12) {
                        VStack(spacing: 0) {
                            ForEach(Array(saved.enumerated()), id: \.element.id) { index, profile in
                                if index > 0 { SettingsDivider() }
                                profileRow(profile, dated: true)
                            }
                        }
                    }
                }
            }

            SettingsGroup("Capture") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Profile name", text: $name, prompt: Text("Name this setup"))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .onSubmit(capture)
                            SoftButton(title: "Capture Current", prominent: true, action: capture)
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        SettingsFootnote("Saves the name, icon and color of every Space as a profile you can apply again.")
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
                        .fill(Color(hex: entry.color) ?? SettingsPalette.tertiary)
                        .frame(width: 7, height: 7)
                }
            }
            .frame(width: 60, alignment: .leading)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(Design.Typeface.body)
                    .lineLimit(1)
                Text(subtitle(profile, dated: dated))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            SoftButton(title: "Apply") { apply(profile) }
                .accessibilityLabel("Apply \(profile.name)")
        }
        .padding(.vertical, 6)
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
            message = SettingsMessage(text: String(localized: "Name the profile first."), tone: .warning)
            return
        }
        let profile = SpaceProfiles.shared.capture(name: trimmed)
        name = ""
        load()
        message = SettingsMessage(text: String(localized: "“\(profile.name)” captured with \(SettingsFormat.spaces(profile.entries.count))."), tone: .success)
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

        VStack(alignment: .leading, spacing: 22) {
            if adHoc {
                SettingsNoticeView(message: SettingsMessage(
                    text: String(localized: "This build is ad-hoc signed, so macOS ties every grant to the exact binary. Grants reset after each rebuild. Run tools/setup-signing.sh once to keep them."),
                    tone: .warning
                ))
            }

            if !permissions.conflicts.isEmpty {
                SettingsCard {
                    SettingsRow(String(localized: "\(conflictNames) is running"), detail: conflictDetail,
                                detailTint: SettingsPalette.orange) {
                        SoftButton(title: permissions.conflicts.count == 1 ? String(localized: "Quit It") : String(localized: "Quit Them"),
                                   action: permissions.quitConflicts)
                    }
                }
            }

            SettingsCard(padding: 12) {
                VStack(spacing: 0) {
                    ForEach(Array(capabilities.enumerated()), id: \.element.id) { index, capability in
                        if index > 0 { SettingsDivider() }
                        capabilityRow(capability)
                    }
                }
            }

            SettingsCard {
                SettingsRow("Grant everything",
                            detail: "Asks macOS for Accessibility, then Screen Recording, in the order it expects.") {
                    SoftButton(title: "Grant Everything", prominent: true) {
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
        let names = permissions.conflicts.compactMap { $0.localizedName }
        guard let last = names.last else { return String(localized: "Another app") }
        guard names.count > 1 else { return last }
        let first = names.dropLast().joined(separator: ", ")
        return String(localized: "\(first) and \(last)")
    }

    private var conflictDetail: String {
        let reasons = permissions.conflicts.compactMap { app -> String? in
            guard let reason = Permissions.conflictReason(for: app) else { return nil }
            let name = app.localizedName ?? String(localized: "It")
            return String(localized: "\(name) answers \(reason)")
        }
        let lead = reasons.isEmpty ? String(localized: "It answers the same shortcuts as AltSpace") : reasons.joined(separator: "; ")
        return String(localized: "\(lead). Quit it to hand the keys back to AltSpace.")
    }

    private func capabilityRow(_ capability: Capability) -> some View {
        HStack(alignment: .top, spacing: 11) {
            levelIcon(capability.level)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(loc(capability.title))
                        .font(Design.Typeface.emphasis)
                    Text(levelLabel(capability.level))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(levelTint(capability.level))
                }

                Text(loc(capability.detail))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(loc(capability.proof))
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)

            capabilityAction(capability)
                .padding(.top, 1)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }

    /// Login is a setting with one home (General); here it is only reported, and only the
    /// approval that has to happen in System Settings gets a button.
    @ViewBuilder
    private func capabilityAction(_ capability: Capability) -> some View {
        if capability.id == "login" {
            if LoginItem.status == .requiresApproval {
                SoftButton(title: "Open Login Items…") {
                    SMAppService.openSystemSettingsLoginItems()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { permissions.refresh() }
                }
            } else if LoginItem.status != .unsupported {
                SoftButton(title: "Show in General") {
                    NotificationCenter.default.post(name: SettingsWindow.selectSection, object: SettingsSection.general.rawValue)
                }
            }
        } else {
            SoftButton(title: capability.level == .missing ? "Grant Access…" : "Open Settings…") {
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
        case .granted: return String(localized: "Granted")
        case .missing: return String(localized: "Missing")
        case .unknown: return String(localized: "Unverified")
        }
    }

    private func levelTint(_ level: Capability.Level) -> Color {
        switch level {
        case .granted: return SettingsPalette.green
        case .missing: return SettingsPalette.orange
        case .unknown: return SettingsPalette.blue
        }
    }
}

// MARK: - Diagnostics

/// One row of the health report: a fixed English label (looked up when shown) and a typed value,
/// so the renderer never prints a raw key, a Swift array description or an untranslated constant.
private struct HealthEntry: Identifiable {
    enum Value {
        case flag(Bool)
        case number(Int)
        case text(String)
        case path(String)
        case date(Date)
        /// Items of an array value (shown as a count that expands into the list).
        case list([String])
    }

    let id: String
    let label: String
    let value: Value
    /// A plain-language explanation under the value (wrapped, never cut).
    var detail: String? = nil
}

/// "Copy Path" for a path shown truncated.
private struct CopyPathButton: View {
    let path: String

    var body: some View {
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }
    }
}

/// One health-report line: the label, and the value in the regular font. Booleans read as a
/// symbol plus Yes/No, lists as a count that expands, paths in monospace (they are paths).
private struct HealthRow: View {
    let entry: HealthEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(loc(entry.label))
                    .font(Design.Typeface.body)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                value
            }
            if let detail = entry.detail {
                Text(detail)
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .list(let items) = entry.value, expanded, !items.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Label {
                            Text(item).textSelection(.enabled)
                        } icon: {
                            Image(systemName: "minus").foregroundStyle(SettingsPalette.tertiary)
                        }
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.secondaryText)
                    }
                }
                .padding(.leading, 2)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 30)
        .accessibilityElement(children: isList ? .contain : .combine)
    }

    private var isList: Bool {
        if case .list = entry.value { return true }
        return false
    }

    @ViewBuilder private var value: some View {
        switch entry.value {
        case .flag(let on):
            Label(on ? String(localized: "Yes") : String(localized: "No"),
                  systemImage: on ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(Design.Typeface.body)
                .foregroundStyle(on ? SettingsPalette.green : SettingsPalette.orange)
        case .number(let number):
            Text(number, format: .number)
                .font(Design.Typeface.body.monospacedDigit())
                .foregroundStyle(SettingsPalette.secondaryText)
        case .text(let text):
            Text(text)
                .font(Design.Typeface.body)
                .foregroundStyle(SettingsPalette.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(text)
        case .path(let path):
            Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(SettingsPalette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(path)
                .contextMenu { CopyPathButton(path: path) }
        case .date(let date):
            Text(SettingsFormat.snapshot.string(from: date))
                .font(Design.Typeface.body)
                .foregroundStyle(SettingsPalette.secondaryText)
        case .list(let items):
            if items.isEmpty {
                Label(String(localized: "None"), systemImage: "checkmark.circle.fill")
                    .font(Design.Typeface.body)
                    .foregroundStyle(SettingsPalette.green)
            } else {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(String(localized: "\(items.count) items"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .font(Design.Typeface.body)
                    .foregroundStyle(SettingsPalette.orange)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "\(items.count) items"))
                .accessibilityHint(expanded ? String(localized: "Hide the list") : String(localized: "Show the list"))
            }
        }
    }
}

private struct DiagnosticsSettingsView: View {
    @State private var entries: [HealthEntry] = []
    @State private var message: SettingsMessage?
    /// The tiles show the same snapshot as the report below them (what the running app wrote);
    /// only without a report do they fall back to this process's own live values.
    @State private var registered = CarbonHotKeys.shared.registered
    @State private var refused = CarbonHotKeys.shared.failures.count
    @State private var tapInstalled = HotKeys.shared.isInstalled
    @State private var tilesFromReport = false
    @State private var refreshTimer: Timer?
    @State private var lastHealthWrite: Date?

    /// Every key `AppDelegate.writeHealth()` writes to health.json, in display order, with the
    /// label a person reads. A key a newer build adds is shown with a humanised name.
    private static let fields: [(key: String, label: String)] = [
        ("accessibility", "Accessibility"),
        ("screenRecording", "Screen recording"),
        ("captureWorks", "Window capture works"),
        ("eventTap", "Keyboard event tap"),
        ("carbonHotKeys", "Registered shortcuts"),
        ("carbonHotKeysRefused", "Shortcuts refused by macOS"),
        ("signing", "Code signature"),
        ("bundle", "App location"),
        ("updatedAt", "Last written"),
    ]

    private var healthURL: URL {
        Layouts.defaultDirectory.appendingPathComponent("health.json")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 12) {
                statTile(title: "Registered shortcuts", value: "\(registered)", healthy: registered > 0)
                statTile(title: "Refused by macOS", value: "\(refused)", healthy: refused == 0)
                statTile(title: "Keyboard event tap",
                         value: tapInstalled ? String(localized: "Installed") : String(localized: "Off"),
                         healthy: tapInstalled)
            }
            .fixedSize(horizontal: false, vertical: true)

            if let message {
                SettingsNoticeView(message: message)
            }

            SettingsGroup("Health report") {
                VStack(alignment: .leading, spacing: 8) {
                    if entries.isEmpty {
                        SettingsEmptyState(icon: .info,
                                           title: "No health report yet",
                                           detail: "Launch AltSpace normally and it writes one every ten seconds.")
                    } else {
                        SettingsCard(padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                    if index > 0 { SettingsDivider() }
                                    HealthRow(entry: entry)
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Text(abbreviated(healthURL.path))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(SettingsPalette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(healthURL.path)
                            .contextMenu { CopyPathButton(path: healthURL.path) }
                        Spacer(minLength: 8)
                        SettingsIconButton(icon: .restore, help: "Reload the health report") { loadHealth(force: true) }
                    }
                }
            }

            SettingsGroup("Support") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            SoftButton(title: "Open Hotkey Log") { openLog() }
                            SoftButton(title: "Show Data Folder") { revealDataFolder() }
                            Spacer(minLength: 8)
                        }
                        SettingsFootnote("The log records every shortcut registration and press, and is kept short.")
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
        guard !tilesFromReport else { return }
        registered = CarbonHotKeys.shared.registered
        refused = CarbonHotKeys.shared.failures.count
        tapInstalled = HotKeys.shared.isInstalled
    }

    /// The tiles' numbers from the same health.json the report rows come from.
    private func applyReportToTiles(_ object: [String: Any]?) {
        guard let object, let count = object["carbonHotKeys"] as? Int else {
            tilesFromReport = false
            refreshRuntime()
            return
        }
        tilesFromReport = true
        registered = count
        refused = (object["carbonHotKeysRefused"] as? [Any])?.count ?? 0
        tapInstalled = object["eventTap"] as? Bool ?? false
    }

    /// Three equal tiles; a title that does not fit on one line wraps to a second instead of
    /// being cut ("Teclas de atalho C…"), and the row keeps the tiles the same height.
    private func statTile(title: String, value: String, healthy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: healthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(healthy ? SettingsPalette.green : SettingsPalette.orange)
                Text(loc(title))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .fill(SettingsPalette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(SettingsPalette.cardStroke, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(healthy ? String(localized: "OK") : String(localized: "Needs attention"))
    }

    private func loadHealth(force: Bool = false) {
        let modified = (try? FileManager.default.attributesOfItem(atPath: healthURL.path))?[.modificationDate] as? Date
        if !force, let modified, modified == lastHealthWrite, !entries.isEmpty { return }
        lastHealthWrite = modified

        guard let data = try? Data(contentsOf: healthURL),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any] else {
            entries = []
            applyReportToTiles(nil)
            return
        }
        applyReportToTiles(object)

        var result: [HealthEntry] = []
        for field in Self.fields where object[field.key] != nil {
            result.append(HealthEntry(id: field.key, label: field.label, value: Self.value(object[field.key], key: field.key),
                                      detail: field.key == "signing" ? Self.signingDetail(object[field.key] as? String) : nil))
        }
        let known = Set(Self.fields.map(\.key))
        for key in object.keys.sorted() where !known.contains(key) {
            result.append(HealthEntry(id: key, label: Self.humanized(key), value: Self.value(object[key], key: key)))
        }
        entries = result
    }

    private static func value(_ raw: Any?, key: String) -> HealthEntry.Value {
        switch raw {
        case nil, is NSNull:
            return .text("—")
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return .flag(number.boolValue)
        case let number as NSNumber:
            return .number(number.intValue)
        case let array as [Any]:
            return .list(array.map { item in
                let text = (item as? String) ?? "\(item)"
                return key == "carbonHotKeysRefused" ? shortcutName(text) : text
            })
        case let text as String:
            if let date = SettingsFormat.iso.date(from: text) { return .date(date) }
            if key == "signing" { return .text(signingName(text)) }
            if text.hasPrefix("/") { return .path(text) }
            return .text(text)
        case let dictionary as [String: Any]:
            return .list(dictionary.keys.sorted().map { "\(humanized($0)): \(dictionary[$0].map { "\($0)" } ?? "—")" })
        default:
            return .text("\(raw!)")
        }
    }

    /// A refused registration is written as a shortcut id ("overview", "space3 (secure input)") or
    /// "key 49"; show the shortcut's own title when it is one of ours.
    private static func shortcutName(_ id: String) -> String {
        let base = id.replacingOccurrences(of: " (secure input)", with: "")
        guard let shortcut = ShortcutStore.shared.items.first(where: { $0.id == base }) else { return id }
        return loc(shortcut.title)
    }

    /// Short values; what they mean goes in `signingDetail`, under the row.
    private static func signingName(_ value: String) -> String {
        switch value {
        case "stable": return String(localized: "Stable")
        case "ad-hoc": return String(localized: "Ad hoc")
        case "developer-id": return "Developer ID" // l10n-ignore: Apple's certificate name
        default: return value
        }
    }

    private static func signingDetail(_ value: String?) -> String? {
        switch value {
        case "stable", "developer-id": return String(localized: "Permissions survive updates.")
        case "ad-hoc": return String(localized: "macOS asks for the permissions again after each build.")
        default: return nil
        }
    }

    /// "someNewKey" → "Some new key", for a field this build has no label for.
    private static func humanized(_ key: String) -> String {
        var words: [String] = []
        var current = ""
        for character in key {
            if character.isUppercase, !current.isEmpty { words.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        let sentence = words.map { $0.lowercased() }.joined(separator: " ")
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    private func openLog() {
        let url = HotkeyLog.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            message = SettingsMessage(text: String(localized: "No log yet. Use a shortcut once, then try again."), tone: .info)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func revealDataFolder() {
        let url = Layouts.defaultDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func abbreviated(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

// MARK: - About

/// Required by GPL-3.0 §5(d) ("Appropriate Legal Notices") and by AltSpace's own §7(b) term.
private struct AboutSettingsView: View {
    private struct Credit: Identifiable {
        let name, license, use, url: String
        var id: String { name }
    }

    /// The public repository the corresponding source is offered from (GPL-3.0 §6). The owner
    /// sets it here and in NOTICE when the repository is published; until then the row says so.
    static let sourceCodeURL: URL? = URL(string: "https://github.com/BarretoDiego/altspace")

    private let credits: [Credit] = [
        .init(name: "AltTab", license: "GPL-3.0", use: "Behavior reference for the switcher",
              url: "https://github.com/lwouis/alt-tab-macos"),
        .init(name: "Rectangle", license: "MIT", use: "Behavior reference for Snap; imports your Rectangle settings",
              url: "https://github.com/rxhanson/Rectangle"),
        .init(name: "Swift Shift", license: "MIT", use: "Behavior reference for Drag; imports your Swift Shift settings",
              url: "https://github.com/pablopunk/SwiftShift"),
        .init(name: "spacepal-mcp", license: "MIT", use: "MCP tool contract, reimplemented",
              url: "https://github.com/HalberdLLC/spacepal-mcp"),
    ]

    /// Third-party code AltSpace ships (keep in step with CREDITS.md and NOTICE).
    private let components: [Credit] = [
        .init(name: "Sparkle", license: "MIT", use: "Software updates",
              url: "https://github.com/sparkle-project/Sparkle"),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("AltSpace \(version)") { // l10n-ignore: product name and version
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Copyright © 2026 AltSpace contributors.")
                            .font(Design.Typeface.emphasis)
                        Text("AltSpace is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License, version 3 or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. Works based on AltSpace must keep its NOTICE and show the attribution it asks for in their legal notices.")
                            .font(Design.Typeface.label)
                            .foregroundStyle(SettingsPalette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 16) {
                            Link("GNU GPL v3", destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                            if let source = Self.sourceCodeURL {
                                Link("Source Code", destination: source)
                            } else {
                                Text("Source code: offered with each release")
                                    .foregroundStyle(SettingsPalette.secondaryText)
                            }
                        }
                        .font(Design.Typeface.label)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            SettingsGroup("Inspired by") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsCard {
                        VStack(spacing: 10) {
                            ForEach(credits) { credit in
                                if credit.id != credits.first?.id { SettingsDivider() }
                                creditRow(credit)
                            }
                        }
                    }
                    SettingsFootnote("AltSpace reimplements the behavior of these projects; none of their code is included.")
                        .padding(.horizontal, 2)
                }
            }

            SettingsGroup("Open-source components") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsCard {
                        VStack(spacing: 10) {
                            ForEach(components) { component in
                                if component.id != components.first?.id { SettingsDivider() }
                                creditRow(component)
                            }
                        }
                    }
                    SettingsFootnote("Included in AltSpace under their own licenses.")
                        .padding(.horizontal, 2)
                }
            }

            SettingsFootnote("Mission Control, App Exposé and ⌘Tab are Apple's. AltSpace uses Apple's public frameworks, and some private ones (SkyLight), to read and switch Spaces.")
                .padding(.horizontal, 2)
        }
    }

    private func creditRow(_ credit: Credit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Link(credit.name, destination: URL(string: credit.url)!)
                    .font(Design.Typeface.emphasis)
                Text(loc(credit.use))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(credit.license)
                .font(Design.Typeface.label)
                .foregroundStyle(SettingsPalette.secondaryText)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Shared pieces

private enum SettingsFormat {
    static let snapshot: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static let iso = ISO8601DateFormatter()

    static func windows(_ count: Int) -> String {
        String(localized: "\(count) windows")
    }

    static func spaces(_ count: Int) -> String {
        String(localized: "\(count) Spaces")
    }
}

struct SettingsMessage: Equatable {
    enum Tone { case info, warning, success }
    var text: String
    var tone: Tone = .info
}

struct SettingsNoticeView: View {
    let message: SettingsMessage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            IconView(icon, size: 12, color: tint)
                .padding(.top, 1)
            Text(loc(message.text))
                .font(Design.Typeface.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch message.tone {
        case .info: return SettingsPalette.blue
        case .warning: return SettingsPalette.orange
        case .success: return SettingsPalette.green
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

/// A grouped box, like a section of System Settings. Shared with pages other modules contribute
/// (Launchpad, Appearance).
struct SettingsCard<Content: View>: View {
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                    .fill(SettingsPalette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                    .strokeBorder(SettingsPalette.cardStroke, lineWidth: 1)
            )
    }
}

/// A section heading above a card.
struct SettingsGroupLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(loc(text))
            .font(.system(size: 13, weight: .semibold))
            .padding(.leading, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Heading plus content, with the spacing every page uses.
struct SettingsGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroupLabel(title)
            content
        }
    }
}

/// Title and optional explanation on the left, one control on the right.
struct SettingsRow<Accessory: View>: View {
    let title: String
    let detail: String?
    var detailTint: Color?
    let accessory: Accessory

    init(_ title: String, detail: String?, detailTint: Color? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.detail = detail
        self.detailTint = detailTint
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(loc(title))
                    .font(Design.Typeface.body)
                if let detail {
                    Text(loc(detail))
                        .font(Design.Typeface.label)
                        .foregroundStyle(detailTint ?? SettingsPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessory
        }
        .accessibilityElement(children: .contain)
    }
}

/// A switch row. The switch carries the title as its accessibility label and the explanation as
/// its hint, so VoiceOver reads one control instead of three loose texts.
struct SettingsToggleRow: View {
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
                Text(loc(title))
                    .font(Design.Typeface.body)
                if let detail {
                    Text(loc(detail))
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityHidden(true)

            Spacer(minLength: 8)

            Toggle(loc(title), isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityHint(detail.map { Text(loc($0)) } ?? Text(verbatim: ""))
        }
        .contentShape(Rectangle())
    }
}

struct SettingsDivider: View {
    var body: some View {
        Divider()
    }
}

/// Explanatory text under or between cards.
struct SettingsFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(loc(text))
            .font(Design.Typeface.label)
            .foregroundStyle(SettingsPalette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A borderless symbol button with a 28 pt hit area, a tooltip and a VoiceOver label.
struct SettingsIconButton: View {
    let icon: Icon
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon.rawValue)
                .font(.system(size: 13, weight: .regular))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(loc(help))
        .accessibilityLabel(Text(loc(help)))
    }
}

private struct SettingsEmptyState: View {
    let icon: Icon
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            IconView(icon, size: 18, weight: .regular, color: SettingsPalette.tertiary)
            Text(loc(title))
                .font(Design.Typeface.emphasis)
            Text(loc(detail))
                .font(Design.Typeface.label)
                .foregroundStyle(SettingsPalette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 18)
        .background(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(SettingsPalette.cardStroke,
                              style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .accessibilityElement(children: .combine)
    }
}

#Preview("AltSpace Settings") {
    SettingsView()
        .frame(width: 760, height: 560)
}
