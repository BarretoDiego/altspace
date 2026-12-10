// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// Settings for the two window modules. Designed to sit inside the Settings window's scrolling
/// detail pane (it does not scroll itself). Lead: add a "Windows" section whose content is
/// `WindowsSettingsView()`.
struct WindowsSettingsView: View {
    @ObservedObject private var modules = WindowModules.shared

    /// The two modules and the shared tools, each with its own pages.
    enum Section: String, CaseIterable, Identifiable {
        case snap = "Snap"
        case drag = "Drag"
        case apps = "Apps & Backup"
        var id: String { rawValue }
        var title: String { loc(rawValue) }

        var pages: [Page] {
            switch self {
            case .snap: return [.presets, .snapShortcuts, .snapAreas, .snapBehavior]
            case .drag: return [.dragShortcuts, .dragPreferences]
            case .apps: return [.ignoredApps]
            }
        }
    }

    enum Page: String, CaseIterable, Identifiable {
        case presets = "Presets"
        case snapShortcuts = "Shortcuts"
        case snapAreas = "Snap Areas"
        case snapBehavior = "Behavior"
        case dragShortcuts = "Keys"
        case dragPreferences = "Options"
        case ignoredApps = "Ignored Apps"
        var id: String { rawValue }
        var title: String { loc(rawValue) }

        var section: Section { Section.allCases.first { $0.pages.contains(self) } ?? .snap }
    }

    @State private var page: Page = .presets
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Windows settings", selection: Binding(get: { page.section },
                                                              set: { page = $0.pages[0] })) {
                    ForEach(Section.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Windows settings section")

                if page.section.pages.count > 1 {
                    Picker(String(localized: "\(page.section.title) page"), selection: $page) {
                        ForEach(page.section.pages) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel(String(localized: "\(page.section.title) page"))
                }
            }

            switch page.section {
            case .snap: ModuleStatus(module: .snap)
            case .drag: ModuleStatus(module: .drag)
            case .apps: EmptyView()
            }

            if let notice {
                WSNotice(text: notice) { self.notice = nil }
            }

            Group {
                switch page {
                case .presets: SnapPresetsView()
                case .snapShortcuts: SnapShortcutsPage(notice: $notice)
                case .snapAreas: SnapAreasPage()
                case .snapBehavior: SnapBehaviorPage()
                case .dragShortcuts: DragShortcutsPage(notice: $notice)
                case .dragPreferences: DragPreferencesPage()
                case .ignoredApps:
                    IgnoredAppsPage()
                    ToolsCard(notice: $notice)
                }
            }
        }
        // macOS tiling can change in System Settings (or by the takeover) while this is open.
        .onAppear { modules.refreshCompetitors(); modules.refreshNativeTiling() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            modules.refreshNativeTiling()
        }
    }
}

// MARK: - Module status

/// What stops the module from working right now (off, no Accessibility, paused while the
/// original app runs, and for Snap the drags macOS's own tiling keeps). The on/off switches
/// themselves live on the Modules page.
private struct ModuleStatus: View {
    let module: WindowModules.Module
    @ObservedObject private var modules = WindowModules.shared

    private var name: String { module == .snap ? "Snap" : "Drag" }
    private var gestures: String {
        module == .snap ? String(localized: "shortcuts and drags") : String(localized: "modifier drags")
    }

    var body: some View {
        let state = modules.runState(module)
        let competitor = modules.competitorsRunning.contains(module) ? modules.runningCompetitor(for: module) : nil
        let tilingNotice = module == .snap && state == .on ? NativeTiling.snapNotice(for: modules.nativeTiling) : nil
        if state != .on || !WindowAX.isTrusted || competitor != nil || tilingNotice != nil {
            VStack(alignment: .leading, spacing: 8) {
                if state == .off {
                    SettingsNoticeView(message: SettingsMessage(
                        text: competitor == nil
                            ? String(localized: "\(name) is off. Turn it on in Settings › Modules; these settings apply once it is on.")
                            : String(localized: "\(name) is off. It can be turned on in Settings › Modules once \(appName(competitor)) quits.")))
                }
                if !WindowAX.isTrusted {
                    SettingsNoticeView(message: SettingsMessage(
                        text: String(localized: "\(name) needs Accessibility permission (Settings › Permissions)."), tone: .warning))
                }
                if let competitor {
                    HStack(spacing: 8) {
                        SettingsNoticeView(message: SettingsMessage(
                            text: state == .paused
                                ? String(localized: "\(name) is paused while \(appName(competitor)) is running, because both answer the same \(gestures). It resumes when \(appName(competitor)) quits.")
                                : String(localized: "\(appName(competitor)) is running and answers the same \(gestures)."),
                            tone: .warning))
                        Button(String(localized: "Quit \(appName(competitor))")) { competitor.terminate() }
                    }
                }
                if let tilingNotice {
                    SettingsNoticeView(message: SettingsMessage(text: tilingNotice))
                }
            }
        }
    }

    private func appName(_ app: NSRunningApplication?) -> String {
        app?.localizedName ?? module.competitorName
    }
}

/// Imported Rectangle keys that AltSpace also uses, and the choice of who keeps them.
private struct ImportCollisionsView: View {
    let collisions: [SnapRectangleImport.Collision]
    let keepSnap: () -> Void
    let keepAltSpace: () -> Void

    var body: some View {
        SettingsGroup("Imported keys AltSpace also uses") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("These Rectangle shortcuts use keys AltSpace also uses. While Snap is on, Snap’s key wins.")
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        ForEach(collisions) { collision in
                            GridRow {
                                WSKeyCap(text: collision.keys)
                                Text(loc(collision.action.title))
                                    .font(Design.Typeface.body)
                                Text(String(localized: "also AltSpace’s “\(loc(collision.altSpaceTitle))”"))
                                    .font(Design.Typeface.label)
                                    .foregroundStyle(SettingsPalette.secondaryText)
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Button("Keep Snap’s Keys", action: keepSnap)
                        Button("Give Them Back to AltSpace", action: keepAltSpace)
                    }
                }
            }
        }
    }
}

// MARK: - Snap › Shortcuts

private struct SnapShortcutsPage: View {
    @ObservedObject private var store = SnapShortcutStore.shared
    @ObservedObject private var modules = WindowModules.shared
    @Binding var notice: String?
    @State private var recording: SnapAction?
    @State private var monitor: Any?
    @State private var search = ""
    /// Groups opened (or, for groups with shortcuts, closed) by the person.
    @State private var toggledGroups: Set<SnapAction.Group> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !modules.lastImportCollisions.isEmpty {
                ImportCollisionsView(collisions: modules.lastImportCollisions,
                                     keepSnap: { modules.lastImportCollisions = [] },
                                     keepAltSpace: {
                                         let count = modules.lastImportCollisions.count
                                         modules.giveCollidingKeysToAltSpace()
                                         notice = String(localized: "\(count) Snap shortcuts were left unassigned; AltSpace keeps those keys.")
                                     })
            }
            let overridden = store.overriddenAltSpaceIDs
            if !overridden.isEmpty {
                let titles = ShortcutStore.shared.items.filter { overridden.contains($0.id) }
                    .map { "“\(loc($0.title))” (\($0.display))" }.joined(separator: ", ")
                SettingsNoticeView(message: SettingsMessage(
                    text: String(localized: "While Snap is on, it takes over \(titles). Give those AltSpace shortcuts a new combination in Settings › Shortcuts to keep both."),
                    tone: .warning))
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Search actions or keys", text: $search, prompt: Text("Search actions or keys"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search Snap actions or keys")
                SettingsFootnote("Click a key to record a new one; the switch turns an action off without losing its key.")
            }
            ForEach(SnapAction.Group.allCases, id: \.self) { group in
                let actions = SnapAction.allCases.filter { $0.group == group && matches($0) }
                if !actions.isEmpty {
                    groupCard(group, actions: actions)
                }
            }
        }
        .onDisappear { stopRecording() }
    }

    private func matches(_ action: SnapAction) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let keys = store.item(action)?.display ?? ""
        return loc(action.title).localizedCaseInsensitiveContains(query) || keys.localizedCaseInsensitiveContains(query)
    }

    /// Groups with no shortcut at all start folded; searching opens every group that matches.
    private func groupCard(_ group: SnapAction.Group, actions: [SnapAction]) -> some View {
        let assigned = actions.filter { store.item($0)?.keyCode != nil }.count
        let expandedByDefault = assigned > 0
        let expanded = !search.isEmpty || (expandedByDefault != toggledGroups.contains(group))
        return WSFoldCard(title: loc(group.rawValue),
                          summary: assigned == 0 ? String(localized: "\(actions.count) actions, no shortcuts")
                                                 : String(localized: "\(assigned) of \(actions.count) with shortcuts"),
                          isExpanded: expanded,
                          toggle: {
                              if toggledGroups.contains(group) { toggledGroups.remove(group) } else { toggledGroups.insert(group) }
                          }) {
            ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                if index > 0 { Divider() }
                row(action)
            }
        }
    }

    private func row(_ action: SnapAction) -> some View {
        let item = store.item(action) ?? SnapShortcut(action: action, keyCode: nil, carbonFlags: 0, enabled: true)
        let conflict = store.conflict(for: item)
        let title = loc(action.title)
        let isRecording = recording == action
        let keys = item.keyCode == nil ? String(localized: "none") : item.display
        return HStack(spacing: 10) {
            SnapGlyph(action: action)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Design.Typeface.body)
                    .foregroundStyle(item.enabled ? SettingsPalette.primaryText : SettingsPalette.secondaryText)
                if let conflict {
                    Text(conflict.message)
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Button {
                recording == action ? stopRecording() : beginRecording(action)
            } label: {
                WSKeyCap(text: isRecording ? String(localized: "Type shortcut…")
                                           : (item.keyCode == nil ? String(localized: "Record") : item.display),
                         active: isRecording, placeholder: item.keyCode == nil && !isRecording)
            }
            .buttonStyle(.plain)
            .opacity(item.enabled ? 1 : 0.5)
            .help(isRecording ? String(localized: "Press the new combination; Esc cancels, ⌫ clears")
                              : String(localized: "Click, then press the new combination"))
            .accessibilityLabel(isRecording
                ? String(localized: "Recording shortcut for \(title). Press the new combination, Escape cancels")
                : String(localized: "Shortcut for \(title): \(keys). Record a new one"))
            Menu {
                Button("Clear Shortcut") { store.set(action, keyCode: nil, carbonFlags: 0) }
                    .disabled(item.keyCode == nil)
                Button("Reset to Default") { store.reset(action) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(SettingsPalette.secondaryText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "More options for \(title)"))
            Toggle(String(localized: "Enable \(title)"), isOn: Binding(get: { store.item(action)?.enabled ?? true },
                                                          set: { store.setEnabled(action, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 28)
    }

    private func beginRecording(_ action: SnapAction) {
        stopRecording()
        recording = action
        SnapModule.suspendHotKeys(true) // so the combination reaches this window instead of firing
        notice = String(localized: "Press the new shortcut for “\(loc(action.title))” (with ⌃, ⌥, ⇧ or ⌘). Esc cancels, ⌫ clears.")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event, action)
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil { SnapModule.suspendHotKeys(false) }
        recording = nil
    }

    private func handle(_ event: NSEvent, _ action: SnapAction) -> NSEvent? {
        let code = UInt32(event.keyCode)
        let flags = SnapKeys.carbon(from: event.modifierFlags)
        let title = loc(action.title)
        if code == 53 && flags == 0 { stopRecording(); notice = nil; return nil }
        if code == 51 && flags == 0 {
            store.set(action, keyCode: nil, carbonFlags: 0)
            notice = String(localized: "“\(title)” has no shortcut now.")
            stopRecording()
            return nil
        }
        guard flags != 0 else {
            notice = String(localized: "Add ⌃, ⌥, ⇧ or ⌘ — a shortcut without a modifier would fire while you type.")
            return nil
        }
        store.set(action, keyCode: code, carbonFlags: flags)
        let display = SnapKeys.display(keyCode: code, carbonFlags: flags)
        if let conflict = store.conflict(for: action, keyCode: code, carbonFlags: flags) {
            notice = String(localized: "“\(title)” is now \(display). \(conflict.message)")
        } else {
            notice = String(localized: "“\(title)” is now \(display).")
        }
        stopRecording()
        return nil
    }
}

// MARK: - Snap › Snap Areas

private struct SnapAreasPage: View {
    @ObservedObject private var settings = SnapSettings.shared
    @State private var portrait = false
    @State private var selectedEdge: SnapEdge = .left

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            WSCard(title: "Dragging") {
                SettingsToggleRow("Snap by dragging to a screen edge or corner", isOn: $settings.data.dragToSnap)
                SettingsToggleRow("Restore the size when a window leaves a snap", isOn: $settings.data.restoreSizeOnUnsnap)
                SettingsToggleRow("Haptic feedback when a snap area is reached", isOn: $settings.data.hapticFeedback)
                SettingsDivider()
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    WSSliderGridRow(title: "Snap before reaching the edge", value: $settings.data.snapMargin, range: 1...40, unit: "pt")
                    WSSliderGridRow(title: "Corner size", value: $settings.data.cornerSize, range: 5...120, unit: "pt")
                    WSSliderGridRow(title: "Top/bottom band of side edges", value: $settings.data.shortEdgeSize, range: 40...400, unit: "pt")
                }
            }

            WSCard(title: "Layers while dragging") {
                SettingsFootnote("Hold a modifier while you drag a window: the screen is divided into zones and the footprint shows where the window lands. Change the modifier mid-drag to switch layers.")
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(SnapZoneLayer.allCases, id: \.self) { layer in
                        GridRow {
                            WSKeyCap(text: layer == .edges ? String(localized: "none") : layer.modifierSymbol)
                            Text(Self.title(for: layer)).font(Design.Typeface.body)
                            HStack(spacing: 3) {
                                ForEach(Self.glyphs(for: layer), id: \.self) { SnapGlyph(action: $0) }
                            }
                        }
                    }
                }
            }

            WSCard(title: "Footprint") {
                SettingsToggleRow("Show where the window will land",
                                  detail: "Also flashes for keyboard snaps and shows the Drag module’s snap guides.",
                                  isOn: $settings.data.showFootprint)
                Group {
                    SettingsToggleRow("Animate the footprint", isOn: $settings.data.animateFootprint)
                    SettingsToggleRow("Blur behind the footprint", isOn: $settings.data.blurFootprint)
                    HStack(spacing: 12) {
                        SettingsToggleRow("Use the system accent colour", isOn: Binding(
                            get: { settings.data.footprintColorHex == nil },
                            set: { settings.data.footprintColorHex = $0 ? nil : "#3B82F6" }))
                        if settings.data.footprintColorHex != nil {
                            ColorPicker("Footprint colour", selection: footprintColor, supportsOpacity: false)
                                .labelsHidden()
                        }
                    }
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        WSSliderGridRow(title: "Opacity", value: $settings.data.footprintOpacity, range: 0.05...0.8, unit: "%", scale: 100)
                    }
                }
                .disabled(!settings.data.showFootprint)
            }

            WSCard(title: "What each edge does (no modifier)") {
                Picker("Orientation", selection: $portrait) {
                    Text("Landscape displays").tag(false)
                    Text("Portrait displays").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Display orientation")
                HStack(alignment: .top, spacing: 16) {
                    SnapEdgeMap(selected: $selectedEdge, portrait: portrait) { edge in
                        loc(settings.data.choice(for: edge, portrait: portrait).title)
                    }
                    .frame(width: portrait ? 120 : 220, height: portrait ? 180 : 138)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(loc(selectedEdge.title)).font(Design.Typeface.emphasis)
                        Picker(loc(selectedEdge.title), selection: choiceBinding(selectedEdge)) {
                            Text("Nothing").tag(SnapAreaChoice.none)
                            Section("Behaviours") {
                                ForEach(SnapCompound.allCases) { Text(loc($0.title)).tag(SnapAreaChoice.compound($0)) }
                            }
                            Section("Actions") {
                                ForEach(SnapAction.allCases.filter { $0.landscapeTile != nil || $0 == .almostMaximize }) {
                                    Text(loc($0.title)).tag(SnapAreaChoice.act($0))
                                }
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        SettingsFootnote("Click an edge or corner of the screen to choose what dragging a window there does.")
                        Button("Restore Default Snap Areas") {
                            settings.data.landscapeAreas = SnapSettingsData.defaultLandscape
                            settings.data.portraitAreas = SnapSettingsData.defaultPortrait
                        }
                    }
                }
            }
        }
    }

    private static func title(for layer: SnapZoneLayer) -> String {
        switch layer {
        case .edges: return String(localized: "Edge areas: halves at the edges, quarters at the corners")
        case .thirds: return String(localized: "Thirds, anywhere on the screen")
        case .sixths: return String(localized: "Sixths")
        case .eighths: return String(localized: "Eighths")
        }
    }

    private static func glyphs(for layer: SnapZoneLayer) -> [SnapAction] {
        switch layer {
        case .edges: return [.leftHalf, .topLeft]
        case .thirds: return [.firstThird, .centerThird]
        case .sixths: return [.topLeftSixth, .bottomCenterSixth]
        case .eighths: return [.topLeftEighth, .bottomCenterRightEighth]
        }
    }

    private func choiceBinding(_ edge: SnapEdge) -> Binding<SnapAreaChoice> {
        Binding(
            get: { settings.data.choice(for: edge, portrait: portrait) },
            set: { value in
                if portrait { settings.data.portraitAreas[SnapSettingsData.key(edge)] = value }
                else { settings.data.landscapeAreas[SnapSettingsData.key(edge)] = value }
            })
    }

    private var footprintColor: Binding<Color> {
        Binding(
            get: { SnapFootprintStyle(settings.data).color },
            set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                settings.data.footprintColorHex = String(format: "#%02X%02X%02X",
                                                         Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255),
                                                         Int(rgb.blueComponent * 255))
            })
    }
}

/// A screen with its eight snap areas as buttons: corners and edges, the selected one filled.
private struct SnapEdgeMap: View {
    @Binding var selected: SnapEdge
    let portrait: Bool
    let choiceTitle: (SnapEdge) -> String

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(SettingsPalette.cardFill)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(SettingsPalette.tertiary, lineWidth: 1))
                ForEach(SnapEdge.allCases) { edge in
                    let rect = Self.rect(for: edge, in: size)
                    Button {
                        selected = edge
                    } label: {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(edge == selected ? Color.accentColor : SettingsPalette.cardStroke)
                            .frame(width: rect.width, height: rect.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: rect.minX, y: rect.minY)
                    .help("\(loc(edge.title)): \(choiceTitle(edge))")
                    .accessibilityLabel("\(loc(edge.title)): \(choiceTitle(edge))")
                    .accessibilityAddTraits(edge == selected ? .isSelected : [])
                }
                Text(choiceTitle(selected))
                    .font(Design.Typeface.label)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .frame(width: size.width - 40, height: size.height - 40)
                    .offset(x: 20, y: 20)
                    .accessibilityHidden(true)
            }
        }
    }

    static func rect(for edge: SnapEdge, in size: CGSize) -> CGRect {
        let t: CGFloat = 10, c: CGFloat = 24, p: CGFloat = 3
        let w = size.width, h = size.height
        switch edge {
        case .topLeft: return CGRect(x: p, y: p, width: c, height: c)
        case .topRight: return CGRect(x: w - p - c, y: p, width: c, height: c)
        case .bottomLeft: return CGRect(x: p, y: h - p - c, width: c, height: c)
        case .bottomRight: return CGRect(x: w - p - c, y: h - p - c, width: c, height: c)
        case .top: return CGRect(x: p + c + 4, y: p, width: w - 2 * (p + c + 4), height: t)
        case .bottom: return CGRect(x: p + c + 4, y: h - p - t, width: w - 2 * (p + c + 4), height: t)
        case .left: return CGRect(x: p, y: p + c + 4, width: t, height: h - 2 * (p + c + 4))
        case .right: return CGRect(x: w - p - t, y: p + c + 4, width: t, height: h - 2 * (p + c + 4))
        }
    }
}

// MARK: - Snap › Behavior

private struct SnapBehaviorPage: View {
    @ObservedObject private var settings = SnapSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            WSCard(title: "Repeated commands") {
                SettingsRow("Repeating a half or corner shortcut",
                            detail: "Thirds cycle first → center → last when sizes cycle.") {
                    Picker("Repeating a half or corner shortcut", selection: $settings.data.repeatMode) {
                        ForEach(SnapRepeatMode.allCases) { Text(loc($0.title)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            WSCard(title: "Gaps") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    WSSliderGridRow(title: "Between windows", value: gap(\.inner), range: 0...60, unit: "pt")
                    WSSliderGridRow(title: "Screen edge · top", value: gap(\.top), range: 0...120, unit: "pt")
                    WSSliderGridRow(title: "Screen edge · left", value: gap(\.left), range: 0...120, unit: "pt")
                    WSSliderGridRow(title: "Screen edge · bottom", value: gap(\.bottom), range: 0...120, unit: "pt")
                    WSSliderGridRow(title: "Screen edge · right", value: gap(\.right), range: 0...120, unit: "pt")
                }
                SettingsDivider()
                SettingsToggleRow("Keep the gap around maximized windows", isOn: $settings.data.gapsOnMaximize)
            }

            WSCard(title: "Sizes") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    WSSliderGridRow(title: "Almost Maximize width", value: $settings.data.almostMaximizeWidth, range: 0.5...1, unit: "%", scale: 100)
                    WSSliderGridRow(title: "Almost Maximize height", value: $settings.data.almostMaximizeHeight, range: 0.5...1, unit: "%", scale: 100)
                    WSSliderGridRow(title: "Larger / Smaller step (total)", value: $settings.data.sizeStep, range: 10...200, unit: "pt")
                }
            }

            WSCard(title: "Stage Manager") {
                SettingsRow("Leave room for the strip",
                            detail: !WindowAX.stageManagerEnabled ? "Stage Manager is off."
                                : WindowAX.stageStripShown ? "Stage Manager is on; automatic leaves room only on displays showing the strip."
                                : "Stage Manager is on with the strip hidden; automatic leaves no room.") {
                    Picker("Leave room for the Stage Manager strip", selection: $settings.data.stageMode) {
                        ForEach(SnapStageMode.allCases) { Text(loc($0.title)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    WSSliderGridRow(title: "Strip width", value: $settings.data.stageSize, range: 60...400, unit: "pt")
                        .disabled(settings.data.stageMode == .never)
                }
            }

            SettingsFootnote("Rectangle’s Todo mode (a pinned sidebar app) is not part of Snap; its shortcuts are listed after an import.")
        }
    }

    private func gap(_ key: WritableKeyPath<SnapGaps, CGFloat>) -> Binding<Double> {
        Binding(get: { Double(settings.data.gaps[keyPath: key]) },
                set: { settings.data.gaps[keyPath: key] = CGFloat($0.rounded()) })
    }
}

// MARK: - Drag › Shortcuts

private struct DragShortcutsPage: View {
    @ObservedObject private var settings = DragShiftSettings.shared
    @Binding var notice: String?
    @State private var recording: DragShiftModule.Kind?
    @State private var monitor: Any?
    @State private var gathered: NSEvent.ModifierFlags = []

    var body: some View {
        WSCard(title: "Gestures") {
            row(.move, title: "Move window", symbol: "arrow.up.and.down.and.arrow.left.and.right", trigger: $settings.data.move)
            Divider()
            row(.resize, title: "Resize window", symbol: "arrow.up.left.and.arrow.down.right", trigger: $settings.data.resize)
            SettingsFootnote("Hold the combination and move the mouse; the window under the cursor follows. With a mouse button set, press it after the keys — that click is not passed to the app. Typing any key ends the gesture.")
            ForEach([(DragShiftModule.Kind.move, settings.data.move), (.resize, settings.data.resize)], id: \.0) { kind, trigger in
                let overlaps = trigger.enabled && trigger.mouseButton == .none
                    ? DragShiftSettings.overlappingShortcuts(modifiers: trigger.modifiers) : []
                if !overlaps.isEmpty {
                    SettingsNoticeView(message: SettingsMessage(
                        text: String(localized: "\(Self.gestureName(kind)) (\(trigger.display)) shares its modifiers with \(Self.overlapList(overlaps)). Moving the mouse while reaching for one of those moves the window; pick other keys or add a mouse button."),
                        tone: .warning))
                }
            }
        }
        .onDisappear { stop() }
    }

    private static func gestureName(_ kind: DragShiftModule.Kind) -> String {
        kind == .move ? String(localized: "Move") : String(localized: "Resize")
    }

    /// Up to four names, then "and N more".
    private static func overlapList(_ names: [String]) -> String {
        let shown = names.prefix(4).joined(separator: ", ")
        guard names.count > 4 else { return shown }
        return String(localized: "\(shown) and \(names.count - 4) more")
    }

    private func row(_ kind: DragShiftModule.Kind, title: String, symbol: String, trigger: Binding<DragShiftTrigger>) -> some View {
        let label = loc(title)
        let isRecording = recording == kind
        return HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(SettingsPalette.secondaryText).accessibilityHidden(true)
            Text(label).font(Design.Typeface.body)
            Spacer(minLength: 6)
            WSKeyCap(text: isRecording ? String(localized: "Hold modifiers…") : trigger.wrappedValue.display, active: isRecording)
            Button(isRecording ? String(localized: "Cancel") : String(localized: "Record")) { isRecording ? stop() : begin(kind) }
                .accessibilityLabel(isRecording ? String(localized: "Cancel recording") : String(localized: "Record modifiers for \(label)"))
            Picker(String(localized: "Mouse button for \(label)"), selection: trigger.mouseButton) {
                ForEach(DragShiftMouseButton.allCases) { Text(loc($0.title)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Toggle(String(localized: "Enable \(label)"), isOn: trigger.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 28)
    }

    private func begin(_ kind: DragShiftModule.Kind) {
        stop()
        recording = kind
        gathered = []
        notice = String(localized: "Press and release the modifier keys for this gesture (two or more recommended). Esc cancels.")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { stop(); notice = nil }
                return nil
            }
            let now = event.modifierFlags.intersection([.control, .option, .shift, .command])
            if now.isEmpty {
                commit(kind)
            } else {
                gathered.formUnion(now)
            }
            return nil
        }
    }

    private func commit(_ kind: DragShiftModule.Kind) {
        let mods = SnapKeys.carbon(from: gathered)
        guard mods != 0 else { return }
        if kind == .move { settings.data.move.modifiers = mods } else { settings.data.resize.modifiers = mods }
        let display = (kind == .move ? settings.data.move : settings.data.resize).display
        if settings.data.move.modifiers == settings.data.resize.modifiers,
           settings.data.move.mouseButton == settings.data.resize.mouseButton {
            notice = String(localized: "Move and Resize now use the same keys (\(display)); Resize wins. Pick different modifiers or mouse buttons.")
        } else if [NSEvent.ModifierFlags.control, .option, .shift, .command].filter({ gathered.contains($0) }).count == 1 {
            notice = String(localized: "\(display) alone triggers whenever you hold it and move the mouse — consider two modifiers.")
        } else {
            notice = String(localized: "\(Self.gestureName(kind)) is now \(display).")
        }
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        gathered = []
    }
}

// MARK: - Drag › Preferences

private struct DragPreferencesPage: View {
    @ObservedObject private var settings = DragShiftSettings.shared
    /// Not part of the Drag module: it governs dragging windows between Spaces in the overview
    /// and Exposé, so it works with the module off too. Read live by `WindowDragMotion`.
    @State private var animateDrag = WindowDragMotion.isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            behaviour

            WSCard(title: "Moving windows between Spaces") {
                SettingsToggleRow("Animate window drag",
                                  detail: "In the Spaces overview and Exposé, a dropped window springs onto its new desktop before it moves.",
                                  isOn: $animateDrag)
            }
            .onChange(of: animateDrag) { _, value in WindowDragMotion.isEnabled = value }

            SettingsFootnote("When macOS can only move a window by carrying it (an app with several windows on the same display), the desktop still slides once. This setting removes AltSpace’s own drag animations, not that slide.")
        }
    }

    private var behaviour: some View {
        WSCard(title: "Behaviour") {
            SettingsToggleRow("Use quadrants", detail: "Resize from the edge or corner nearest the cursor.",
                              isOn: $settings.data.useQuadrants)
            SettingsToggleRow("Focus the window when a gesture starts", isOn: $settings.data.focusOnWindow)
            SettingsDivider()
            SettingsToggleRow("Snap to nearby windows and screen edges", isOn: $settings.data.snapToWindows)
            Group {
                SettingsToggleRow("Show a guide when an edge snaps", isOn: $settings.data.showSnapGuides)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    WSSliderGridRow(title: "Snap distance", value: $settings.data.snapDistance, range: 2...40, unit: "pt")
                }
            }
            .disabled(!settings.data.snapToWindows)
        }
    }
}

// MARK: - Ignored apps (both modules)

private struct IgnoredAppsPage: View {
    @ObservedObject private var snap = SnapSettings.shared
    @ObservedObject private var drag = DragShiftSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            IgnoredAppsCard(title: "Snap ignores", apps: $snap.data.ignoredApps)
            IgnoredAppsCard(title: "Drag ignores", apps: $drag.data.ignoredApps)
        }
    }
}

private struct IgnoredAppsCard: View {
    let title: String
    @Binding var apps: [String]

    var body: some View {
        WSCard(title: title) {
            if apps.isEmpty {
                Text("No apps.").font(Design.Typeface.body).foregroundStyle(SettingsPalette.secondaryText)
            }
            ForEach(apps, id: \.self) { bundleID in
                HStack(spacing: 10) {
                    AppIcon(bundleID: bundleID)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.name(for: bundleID)).font(Design.Typeface.body)
                        Text(bundleID).font(Design.Typeface.label).foregroundStyle(SettingsPalette.secondaryText)
                    }
                    Spacer()
                    Button {
                        apps.removeAll { $0 == bundleID }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "Stop ignoring \(Self.name(for: bundleID))"))
                }
            }
            HStack {
                Button("Add Application…") { pick() }
                Menu("Add Running App") {
                    ForEach(runningApps, id: \.self) { id in
                        Button(Self.name(for: id)) { add(id) }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var runningApps: [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { !apps.contains($0) && $0 != Bundle.main.bundleIdentifier }
            .sorted { Self.name(for: $0).localizedCaseInsensitiveCompare(Self.name(for: $1)) == .orderedAscending }
    }

    private func add(_ id: String) {
        guard !apps.contains(id) else { return }
        apps.append(id)
        apps.sort()
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Ignore")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { add(id) }
        }
    }

    static func name(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}

private struct AppIcon: View {
    let bundleID: String
    var body: some View {
        Group {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(SettingsPalette.tertiary)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

// MARK: - Tools (import / export / defaults)

private struct ToolsCard: View {
    @ObservedObject private var modules = WindowModules.shared
    @Binding var notice: String?
    @State private var confirmReset = false

    var body: some View {
        WSCard(title: "Import, export and defaults") {
            if let summary = modules.lastImportSummary {
                Text(summary)
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Import from Rectangle") {
                    let report = SnapRectangleImport.run()
                    modules.noteImport(report)
                    notice = report.summary
                }
                .disabled(!modules.competitorInstalled(for: .snap) && !SnapRectangleImport.preferencesExist)
                Button("Import from Swift Shift") {
                    let summary = DragShiftImport.run()
                    modules.lastImportSummary = summary
                    notice = summary
                }
                .disabled(!modules.competitorInstalled(for: .drag) && !DragShiftImport.preferencesExist)
            }
            HStack(spacing: 8) {
                Button("Export Settings…") { export() }
                Button("Import Settings…") { importFile() }
                Spacer()
                Button("Restore Defaults…", role: .destructive) { confirmReset = true }
            }
        }
        .confirmationDialog("Restore every Snap and Drag setting and shortcut to its default?",
                            isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) {
                SnapSettings.shared.resetToDefaults()
                SnapShortcutStore.shared.resetAll()
                DragShiftSettings.shared.resetToDefaults()
                notice = String(localized: "Snap and Drag are back to their defaults.")
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "AltSpace Windows.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WindowModulesConfigFile.export(to: url)
            notice = String(localized: "Saved to \(url.lastPathComponent).")
        } catch {
            notice = String(localized: "Could not save: \(error.localizedDescription)")
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WindowModulesConfigFile.load(from: url).apply()
            notice = String(localized: "Loaded \(url.lastPathComponent).")
        } catch {
            notice = String(localized: "That file is not an AltSpace windows configuration.")
        }
    }
}

// MARK: - Small components

/// A titled group in the Settings window's style.
private struct WSCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        SettingsGroup(title) {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    content
                }
            }
        }
    }
}

private struct WSKeyCap: View {
    let text: String
    var active = false
    /// No key yet: shown as an invitation ("Record") rather than a key.
    var placeholder = false

    var body: some View {
        Text(loc(text))
            .font(.system(size: 12, weight: placeholder ? .regular : .medium, design: .rounded))
            .foregroundStyle(active ? SettingsPalette.blue : placeholder ? SettingsPalette.secondaryText : SettingsPalette.primaryText)
            .padding(.horizontal, 7)
            .frame(minWidth: 44, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.14) : SettingsPalette.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(active ? Color.accentColor.opacity(0.5) : SettingsPalette.cardStroke))
            .accessibilityLabel(text == "—" ? String(localized: "No shortcut") : loc(text))
    }
}

/// A slider row for a `Grid`: the labels of every row share one column.
private struct WSSliderGridRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var scale: Double = 1

    var body: some View {
        GridRow {
            Text(loc(title)).font(Design.Typeface.body)
            Slider(value: $value, in: range)
                .controlSize(.small)
                .accessibilityLabel(loc(title))
                .accessibilityValue("\(Int((value * scale).rounded())) \(unit)")
            Text(verbatim: unit == "%" ? "\(Int((value * scale).rounded()))%" : "\(Int((value * scale).rounded())) \(unit)")
                .font(Design.Typeface.body)
                .monospacedDigit()
                .foregroundStyle(SettingsPalette.secondaryText)
                .frame(width: 52, alignment: .trailing)
        }
    }
}

/// A card whose body can be folded away; the heading says what is inside.
private struct WSFoldCard<Content: View>: View {
    let title: String
    let summary: String
    let isExpanded: Bool
    let toggle: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SettingsPalette.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(loc(title))
                        .font(.system(size: 13, weight: .semibold))
                    Text(loc(summary))
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.secondaryText)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(loc(title)), \(loc(summary))"))
            .accessibilityValue(isExpanded ? String(localized: "expanded") : String(localized: "collapsed"))
            .accessibilityAddTraits(.isHeader)
            if isExpanded {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        content
                    }
                }
            }
        }
    }
}

private struct WSNotice: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            SettingsNoticeView(message: SettingsMessage(text: text))
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
    }
}

/// Layout glyph: a tiny screen with the action's tile filled.
struct SnapGlyph: View {
    let action: SnapAction

    var body: some View {
        Group {
            if let symbol = SnapGlyphImage.symbol(for: action) {
                Image(systemName: symbol).font(.system(size: 11))
            } else if let tile = SnapGlyphImage.tile(for: action) {
                Canvas { context, size in
                    let outer = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
                    context.stroke(Path(roundedRect: outer, cornerRadius: 2.5), with: .foreground, lineWidth: 1.2)
                    let inner = outer.insetBy(dx: 1.8, dy: 1.8)
                    let fill = CGRect(x: inner.minX + tile.minX * inner.width, y: inner.minY + tile.minY * inner.height,
                                      width: tile.width * inner.width, height: tile.height * inner.height).insetBy(dx: 0.4, dy: 0.4)
                    context.fill(Path(roundedRect: fill, cornerRadius: 1), with: .foreground)
                }
            }
        }
        .frame(width: 22, height: 15)
        .foregroundStyle(SettingsPalette.secondaryText)
        .accessibilityHidden(true)
    }
}
