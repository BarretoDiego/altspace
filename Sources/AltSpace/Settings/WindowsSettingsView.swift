import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// Settings for the two window modules. Designed to sit inside the Settings window's scrolling
/// detail pane (it does not scroll itself). Lead: add a "Windows" section whose content is
/// `WindowsSettingsView()`.
struct WindowsSettingsView: View {
    @ObservedObject private var modules = WindowModules.shared

    enum Page: String, CaseIterable, Identifiable {
        case presets = "Presets"
        case snapShortcuts = "Shortcuts"
        case snapAreas = "Snap Areas"
        case snapBehavior = "Behavior"
        case dragShortcuts = "Drag Keys"
        case dragPreferences = "Drag Options"
        case ignoredApps = "Ignored Apps"
        var id: String { rawValue }
    }

    @State private var page: Page = .presets
    @State private var competitorPrompt: WindowModules.Module?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ModulesCard(competitorPrompt: $competitorPrompt, notice: $notice)

            if let notice {
                WSNotice(text: notice) { self.notice = nil }
            }

            // Seven pages do not fit a segmented control at 700 pt; a menu keeps every label
            // whole instead of truncating the last ones.
            HStack(spacing: 8) {
                Text("Page")
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.55))
                Picker("Page", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                Spacer(minLength: 8)
            }
            .accessibilityLabel("Windows settings page")

            Group {
                switch page {
                case .presets: SnapPresetsView()
                case .snapShortcuts: SnapShortcutsPage(notice: $notice)
                case .snapAreas: SnapAreasPage()
                case .snapBehavior: SnapBehaviorPage()
                case .dragShortcuts: DragShortcutsPage(notice: $notice)
                case .dragPreferences: DragPreferencesPage()
                case .ignoredApps: IgnoredAppsPage()
                }
            }

            ToolsCard(notice: $notice)
        }
        .alert(item: $competitorPrompt) { module in
            Alert(title: Text("\(module.competitorName) is still running"),
                  message: Text("\(module.competitorName) and AltSpace would both react to the same \(module == .snap ? "shortcuts and drags" : "modifier drags"). Its settings were imported. Quit \(module.competitorName) now?"),
                  primaryButton: .destructive(Text("Quit \(module.competitorName)")) {
                      WindowModules.shared.quitCompetitor(for: module)
                  },
                  secondaryButton: .cancel(Text("Keep Both")))
        }
    }
}

// MARK: - Modules (master toggles)

private struct ModulesCard: View {
    @ObservedObject private var modules = WindowModules.shared
    @Binding var competitorPrompt: WindowModules.Module?
    @Binding var notice: String?

    var body: some View {
        WSCard(title: "Modules") {
            moduleRow(.snap, title: "Snap", symbol: "rectangle.split.2x1",
                      detail: "Tile windows with shortcuts, the Window menu and by dragging to screen edges (Rectangle-style).",
                      isOn: Binding(get: { modules.snapEnabled }, set: { toggle(.snap, $0) }))
            Divider()
            moduleRow(.drag, title: "Drag", symbol: "cursorarrow.motionlines",
                      detail: "Hold a modifier combination and move the mouse to move or resize the window under the cursor (Swift Shift-style).",
                      isOn: Binding(get: { modules.dragEnabled }, set: { toggle(.drag, $0) }))
            if !WindowAX.isTrusted {
                Divider()
                Label("Both modules need Accessibility permission (Settings › Permissions).", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let summary = modules.lastImportSummary {
                Divider()
                Label(summary, systemImage: "square.and.arrow.down")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggle(_ module: WindowModules.Module, _ on: Bool) {
        if module == .snap { modules.setSnap(on) } else { modules.setDrag(on) }
        if on, modules.runningCompetitor(for: module) != nil { competitorPrompt = module }
    }

    private func moduleRow(_ module: WindowModules.Module, title: String, symbol: String, detail: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let app = modules.runningCompetitor(for: module) {
                    HStack(spacing: 8) {
                        Label("\(module.competitorName) is running", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Button("Quit \(module.competitorName)") { app.terminate() }
                            .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("Enable \(title)")
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Snap › Shortcuts

private struct SnapShortcutsPage: View {
    @ObservedObject private var store = SnapShortcutStore.shared
    @ObservedObject private var modules = WindowModules.shared
    @Binding var notice: String?
    @State private var recording: SnapAction?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let overridden = store.overriddenAltSpaceIDs
            if !overridden.isEmpty {
                let titles = ShortcutStore.shared.items.filter { overridden.contains($0.id) }.map { "“\($0.title)” (\($0.display))" }
                Label("While Snap is on, it takes over \(titles.joined(separator: ", ")). Give those AltSpace shortcuts a new combination in Settings › Shortcuts to keep both.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(SnapAction.Group.allCases, id: \.self) { group in
                WSCard(title: group.rawValue) {
                    let actions = SnapAction.allCases.filter { $0.group == group }
                    ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                        if index > 0 { Divider() }
                        row(action)
                    }
                }
            }
        }
        .onDisappear { stopRecording() }
    }

    private func row(_ action: SnapAction) -> some View {
        let item = store.item(action) ?? SnapShortcut(action: action, keyCode: nil, carbonFlags: 0, enabled: true)
        let conflict = store.conflict(for: item)
        return HStack(spacing: 10) {
            SnapGlyph(action: action)
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title).foregroundStyle(item.enabled ? .primary : .secondary)
                if let conflict {
                    Text(conflict.message).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 6)
            WSKeyCap(text: recording == action ? "Type shortcut…" : item.display, active: recording == action)
                .opacity(item.enabled ? 1 : 0.5)
            Button(recording == action ? "Cancel" : "Record") {
                recording == action ? stopRecording() : beginRecording(action)
            }
            .controlSize(.small)
            .accessibilityLabel(recording == action ? "Cancel recording" : "Record shortcut for \(action.title)")
            Menu {
                Button("Clear Shortcut") { store.set(action, keyCode: nil, carbonFlags: 0) }
                    .disabled(item.keyCode == nil)
                Button("Reset to Default") { store.reset(action) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More options for \(action.title)")
            Toggle("Enable \(action.title)", isOn: Binding(get: { store.item(action)?.enabled ?? true },
                                                          set: { store.setEnabled(action, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .frame(minHeight: 28)
    }

    private func beginRecording(_ action: SnapAction) {
        stopRecording()
        recording = action
        SnapModule.suspendHotKeys(true) // so the combination reaches this window instead of firing
        notice = "Press the new shortcut for “\(action.title)” (with ⌃, ⌥, ⇧ or ⌘). Esc cancels, ⌫ clears."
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
        if code == 53 && flags == 0 { stopRecording(); notice = nil; return nil }
        if code == 51 && flags == 0 {
            store.set(action, keyCode: nil, carbonFlags: 0)
            notice = "“\(action.title)” has no shortcut now."
            stopRecording()
            return nil
        }
        guard flags != 0 else {
            notice = "Add ⌃, ⌥, ⇧ or ⌘ — a shortcut without a modifier would fire while you type."
            return nil
        }
        store.set(action, keyCode: code, carbonFlags: flags)
        let display = SnapKeys.display(keyCode: code, carbonFlags: flags)
        if let conflict = store.conflict(for: action, keyCode: code, carbonFlags: flags) {
            notice = "“\(action.title)” is now \(display). \(conflict.message)"
        } else {
            notice = "“\(action.title)” is now \(display)."
        }
        stopRecording()
        return nil
    }
}

// MARK: - Snap › Snap Areas

private struct SnapAreasPage: View {
    @ObservedObject private var settings = SnapSettings.shared
    @State private var portrait = false

    private static let edgeOrder: [SnapEdge] = [.topLeft, .top, .topRight, .left, .right, .bottomLeft, .bottom, .bottomRight]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WSCard(title: "Dragging") {
                Toggle("Snap windows by dragging them to a screen edge or corner", isOn: $settings.data.dragToSnap)
                Toggle("Restore the window’s size when it is dragged out of a snap", isOn: $settings.data.restoreSizeOnUnsnap)
                Toggle("Haptic feedback when a snap area is reached", isOn: $settings.data.hapticFeedback)
                WSSliderRow(title: "Snap before reaching the edge", value: $settings.data.snapMargin, range: 1...40, unit: "pt")
                WSSliderRow(title: "Corner size", value: $settings.data.cornerSize, range: 5...120, unit: "pt")
                WSSliderRow(title: "Quarter zone near corners", value: $settings.data.shortEdgeSize, range: 40...400, unit: "pt")
            }

            WSCard(title: "Footprint") {
                Toggle("Show where the window will land", isOn: $settings.data.showFootprint)
                Group {
                    Toggle("Animate the footprint", isOn: $settings.data.animateFootprint)
                    Toggle("Blur behind the footprint", isOn: $settings.data.blurFootprint)
                    WSSliderRow(title: "Opacity", value: $settings.data.footprintOpacity, range: 0.05...0.8, unit: "%", scale: 100)
                    HStack {
                        Toggle("Use the system accent colour", isOn: Binding(
                            get: { settings.data.footprintColorHex == nil },
                            set: { settings.data.footprintColorHex = $0 ? nil : "#3B82F6" }))
                        Spacer()
                        if settings.data.footprintColorHex != nil {
                            ColorPicker("Footprint colour", selection: footprintColor, supportsOpacity: false)
                                .labelsHidden()
                        }
                    }
                }
                .disabled(!settings.data.showFootprint)
                Text("The footprint also flashes for keyboard snaps and shows the Drag module’s snap guides.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            WSCard(title: "What each edge does") {
                Picker("Orientation", selection: $portrait) {
                    Text("Landscape displays").tag(false)
                    Text("Portrait displays").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Display orientation")
                ForEach(Self.edgeOrder) { edge in
                    HStack(spacing: 10) {
                        SnapEdgeGlyph(edge: edge)
                        Picker(edge.title, selection: choiceBinding(edge)) {
                            Text("Nothing").tag(SnapAreaChoice.none)
                            Section("Behaviours") {
                                ForEach(SnapCompound.allCases) { Text($0.title).tag(SnapAreaChoice.compound($0)) }
                            }
                            Section("Actions") {
                                ForEach(SnapAction.allCases.filter { $0.landscapeTile != nil || $0 == .almostMaximize }) {
                                    Text($0.title).tag(SnapAreaChoice.act($0))
                                }
                            }
                        }
                    }
                }
                Button("Restore Default Snap Areas") {
                    settings.data.landscapeAreas = SnapSettingsData.defaultLandscape
                    settings.data.portraitAreas = SnapSettingsData.defaultPortrait
                }
                .controlSize(.small)
            }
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

// MARK: - Snap › Behavior

private struct SnapBehaviorPage: View {
    @ObservedObject private var settings = SnapSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WSCard(title: "Repeated commands") {
                Picker("Repeating a half or corner shortcut", selection: $settings.data.repeatMode) {
                    ForEach(SnapRepeatMode.allCases) { Text($0.title).tag($0) }
                }
                Text("Thirds cycle first → center → last when sizes cycle.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            WSCard(title: "Gaps") {
                WSSliderRow(title: "Between windows", value: gap(\.inner), range: 0...60, unit: "pt")
                WSSliderRow(title: "Screen edge · top", value: gap(\.top), range: 0...120, unit: "pt")
                WSSliderRow(title: "Screen edge · left", value: gap(\.left), range: 0...120, unit: "pt")
                WSSliderRow(title: "Screen edge · bottom", value: gap(\.bottom), range: 0...120, unit: "pt")
                WSSliderRow(title: "Screen edge · right", value: gap(\.right), range: 0...120, unit: "pt")
                Toggle("Keep the gap around maximized windows", isOn: $settings.data.gapsOnMaximize)
            }

            WSCard(title: "Sizes") {
                WSSliderRow(title: "Almost Maximize width", value: $settings.data.almostMaximizeWidth, range: 0.5...1, unit: "%", scale: 100)
                WSSliderRow(title: "Almost Maximize height", value: $settings.data.almostMaximizeHeight, range: 0.5...1, unit: "%", scale: 100)
                WSSliderRow(title: "Larger / Smaller step", value: $settings.data.sizeStep, range: 10...200, unit: "pt")
            }

            WSCard(title: "Stage Manager") {
                Picker("Leave room for the Stage Manager strip", selection: $settings.data.stageMode) {
                    ForEach(SnapStageMode.allCases) { Text($0.title).tag($0) }
                }
                WSSliderRow(title: "Strip width", value: $settings.data.stageSize, range: 60...400, unit: "pt")
                    .disabled(settings.data.stageMode == .never)
                Text(WindowAX.stageManagerEnabled ? "Stage Manager is on." : "Stage Manager is off.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            WSCard(title: "Not included") {
                Text("Rectangle’s Todo mode (a pinned sidebar app) is not part of Snap; its shortcuts are listed after an import.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
            Text("Hold the combination and move the mouse; the window under the cursor follows. With a mouse button set, hold it too — that click is not passed to the app.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear { stop() }
    }

    private func row(_ kind: DragShiftModule.Kind, title: String, symbol: String, trigger: Binding<DragShiftTrigger>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 6)
            WSKeyCap(text: recording == kind ? "Hold modifiers…" : trigger.wrappedValue.display, active: recording == kind)
            Button(recording == kind ? "Cancel" : "Record") { recording == kind ? stop() : begin(kind) }
                .controlSize(.small)
                .accessibilityLabel(recording == kind ? "Cancel recording" : "Record modifiers for \(title)")
            Picker("Mouse button for \(title)", selection: trigger.mouseButton) {
                ForEach(DragShiftMouseButton.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Toggle("Enable \(title)", isOn: trigger.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .frame(minHeight: 28)
    }

    private func begin(_ kind: DragShiftModule.Kind) {
        stop()
        recording = kind
        gathered = []
        notice = "Press and release the modifier keys for this gesture (two or more recommended). Esc cancels."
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
            notice = "Move and Resize now use the same keys (\(display)); Resize wins. Pick different modifiers or mouse buttons."
        } else if [NSEvent.ModifierFlags.control, .option, .shift, .command].filter({ gathered.contains($0) }).count == 1 {
            notice = "\(display) alone triggers whenever you hold it and move the mouse — consider two modifiers."
        } else {
            notice = "\(kind == .move ? "Move" : "Resize") is now \(display)."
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

    var body: some View {
        WSCard(title: "Behaviour") {
            Toggle("Use quadrants: resize from the edge or corner nearest the cursor", isOn: $settings.data.useQuadrants)
            Toggle("Snap to nearby windows and screen edges", isOn: $settings.data.snapToWindows)
            WSSliderRow(title: "Snap distance", value: $settings.data.snapDistance, range: 2...40, unit: "pt")
                .disabled(!settings.data.snapToWindows)
            Toggle("Show a guide when an edge snaps", isOn: $settings.data.showSnapGuides)
                .disabled(!settings.data.snapToWindows)
            Toggle("Focus the window when a gesture starts", isOn: $settings.data.focusOnWindow)
        }
    }
}

// MARK: - Ignored apps (both modules)

private struct IgnoredAppsPage: View {
    @ObservedObject private var snap = SnapSettings.shared
    @ObservedObject private var drag = DragShiftSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                Text("No apps.").foregroundStyle(.secondary)
            }
            ForEach(apps, id: \.self) { bundleID in
                HStack(spacing: 10) {
                    AppIcon(bundleID: bundleID)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.name(for: bundleID))
                        Text(bundleID).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        apps.removeAll { $0 == bundleID }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop ignoring \(Self.name(for: bundleID))")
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
            .controlSize(.small)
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
        panel.prompt = "Ignore"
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
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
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
            HStack(spacing: 8) {
                Button("Import from Rectangle") {
                    let report = SnapRectangleImport.run()
                    modules.lastImportSummary = report.summary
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
        .controlSize(.small)
        .confirmationDialog("Restore every Snap and Drag setting and shortcut to its default?",
                            isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) {
                SnapSettings.shared.resetToDefaults()
                SnapShortcutStore.shared.resetAll()
                DragShiftSettings.shared.resetToDefaults()
                notice = "Snap and Drag are back to their defaults."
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
            notice = "Saved to \(url.lastPathComponent)."
        } catch {
            notice = "Could not save: \(error.localizedDescription)"
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WindowModulesConfigFile.load(from: url).apply()
            notice = "Loaded \(url.lastPathComponent)."
        } catch {
            notice = "That file is not an AltSpace windows configuration."
        }
    }
}

// MARK: - Small components

private struct WSCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(.primary.opacity(0.66))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

private struct WSSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var scale: Double = 1

    var body: some View {
        HStack(spacing: 10) {
            Text(title).frame(minWidth: 170, alignment: .leading)
            Slider(value: $value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int((value * scale).rounded())) \(unit)")
            Text("\(Int((value * scale).rounded()))\(unit == "%" ? "%" : " \(unit)")")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }
}

private struct WSKeyCap: View {
    let text: String
    var active = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(active ? Color.accentColor : .primary)
            .padding(.horizontal, 7)
            .frame(minWidth: 44, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(active ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.10)))
            .accessibilityLabel(text == "—" ? "No shortcut" : text)
    }
}

private struct WSNotice: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.10)))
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
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

private struct SnapEdgeGlyph: View {
    let edge: SnapEdge

    var body: some View {
        Canvas { context, size in
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
            context.stroke(Path(roundedRect: outer, cornerRadius: 2.5), with: .foreground, lineWidth: 1.2)
            let w = outer.width, h = outer.height, t: CGFloat = 3.5
            let marker: CGRect
            switch edge {
            case .topLeft: marker = CGRect(x: outer.minX, y: outer.minY, width: w * 0.3, height: t)
            case .top: marker = CGRect(x: outer.minX + w * 0.3, y: outer.minY, width: w * 0.4, height: t)
            case .topRight: marker = CGRect(x: outer.maxX - w * 0.3, y: outer.minY, width: w * 0.3, height: t)
            case .left: marker = CGRect(x: outer.minX, y: outer.minY + h * 0.25, width: t, height: h * 0.5)
            case .right: marker = CGRect(x: outer.maxX - t, y: outer.minY + h * 0.25, width: t, height: h * 0.5)
            case .bottomLeft: marker = CGRect(x: outer.minX, y: outer.maxY - t, width: w * 0.3, height: t)
            case .bottom: marker = CGRect(x: outer.minX + w * 0.3, y: outer.maxY - t, width: w * 0.4, height: t)
            case .bottomRight: marker = CGRect(x: outer.maxX - w * 0.3, y: outer.maxY - t, width: w * 0.3, height: t)
            }
            context.fill(Path(marker), with: .color(.accentColor))
        }
        .frame(width: 26, height: 18)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}
