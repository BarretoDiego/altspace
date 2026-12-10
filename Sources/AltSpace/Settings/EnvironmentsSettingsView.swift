// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Settings page for Environments ("Casa", "Trabalho", …).
//
// Lead wiring: add a section whose content is `EnvironmentsSettingsView()`. The view lives inside
// the Settings page's ScrollView, so it is a plain VStack (no List) and adapts down to ~440 pt.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct EnvironmentsSettingsView: View {
    @ObservedObject private var manager = EnvironmentManager.shared

    @State private var selection: String?
    @State private var draft: EnvironmentSetup?
    @State private var capture: EnvironmentSetup?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("An environment remembers your monitors, the Spaces on each one, and where every window goes — so home and work are ready the moment you plug in.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let suggestion = manager.suggestion {
                SuggestionBanner(suggestion: suggestion,
                                 accept: { manager.acceptSuggestion() },
                                 dismiss: { manager.dismissSuggestion() })
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Connected now", systemImage: "display.2")
                            .font(.headline)
                        Spacer(minLength: 8)
                        Button("Re-check") { manager.evaluateDisplays(reason: "settings") }
                            .controlSize(.small)
                            .help("Look at the monitors again and apply the matching environment")
                    }
                    EnvironmentMonitorDiagram(displays: manager.currentDisplays, highlighted: [])
                        .frame(height: 86)
                    Text(manager.currentDisplays.map { "\($0.name) — \($0.resolutionLabel)" }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }

            toolbar

            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            environmentList

            if let id = selection, draft?.id == id {
                EnvironmentDetailView(environment: Binding(get: { draft! }, set: { draft = $0 }),
                                      stored: manager.environment(id),
                                      match: manager.match(for: draft!),
                                      isActive: manager.activeEnvironmentID == id,
                                      isApplying: manager.applyingID == id,
                                      onSave: save,
                                      onApply: { apply(id) },
                                      onUpdate: update,
                                      onDuplicate: duplicate,
                                      onExport: export,
                                      onDelete: delete)
                    .id(id)
            }

            if let report = manager.lastReport {
                ApplyReportView(report: report)
            }
        }
        .onAppear { manager.reload() }
        .onChange(of: selection) { _, id in
            draft = id.flatMap { manager.environment($0) }
        }
        .onReceive(manager.$environments) { environments in
            // Refresh the editor after an apply/update, unless the person has unsaved edits.
            guard let id = selection, let fresh = environments.first(where: { $0.id == id }) else {
                if let id = selection, !environments.contains(where: { $0.id == id }) { selection = nil }
                return
            }
            if draft == nil || draft == manager.environment(id) || draft?.updatedAt ?? .distantPast < fresh.updatedAt {
                draft = fresh
            }
        }
        .sheet(item: $capture) { captured in
            CaptureSheet(captured: captured,
                         recapture: { options, name in manager.capture(name: name, options: options) },
                         onSave: { environment in
                             manager.save(environment)
                             manager.markActive(id: environment.id)
                             capture = nil
                             selection = environment.id
                             show("Saved “\(environment.name)”.")
                         },
                         onCancel: { capture = nil })
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { toolbarButtons }
            VStack(alignment: .leading, spacing: 8) { toolbarButtons }
        }
    }

    @ViewBuilder
    private var toolbarButtons: some View {
        Button {
            capture = manager.capture(name: "")
        } label: {
            Label("Save Current Setup…", systemImage: "plus.rectangle.on.rectangle")
        }
        .buttonStyle(.borderedProminent)

        Button {
            importEnvironment()
        } label: {
            Label("Import…", systemImage: "square.and.arrow.down")
        }

        Menu {
            Button("Import Old Layout Snapshots") {
                let count = manager.importOldLayouts()
                show(count == 0 ? "No new layout snapshots to import." : "Imported \(count) layout snapshot(s).")
            }
            Button("Re-check Monitors Now") { manager.evaluateDisplays(reason: "settings") }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .fixedSize()
    }

    // MARK: List

    @ViewBuilder
    private var environmentList: some View {
        if manager.environments.isEmpty {
            GroupBox {
                VStack(spacing: 6) {
                    Image(systemName: "display.2")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No environments yet")
                        .font(.headline)
                    Text("Arrange your windows the way you like them, then choose Save Current Setup.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
        } else {
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(manager.environments) { environment in
                        if environment.id != manager.environments.first?.id { Divider() }
                        EnvironmentRow(environment: environment,
                                       match: manager.match(for: environment),
                                       isActive: manager.activeEnvironmentID == environment.id,
                                       isSelected: selection == environment.id,
                                       isApplying: manager.applyingID == environment.id,
                                       select: { selection = selection == environment.id ? nil : environment.id },
                                       apply: { apply(environment.id) })
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func show(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { message = text }
    }

    private func apply(_ id: String) {
        guard manager.applyingID == nil else { return }
        show("Applying…")
        manager.apply(id: id, trigger: .manual("settings")) { report in
            show(report.summary)
        }
    }

    private func save() {
        guard let draft else { return }
        manager.save(draft)
        show("Saved changes to “\(draft.name)”.")
    }

    private func update() {
        guard let id = selection, let updated = manager.updateFromCurrent(id: id) else { return }
        draft = updated
        show("“\(updated.name)” now matches the current setup (\(updated.windowCount) windows).")
    }

    private func duplicate() {
        guard let id = selection, let copy = manager.duplicate(id: id) else { return }
        selection = copy.id
        show("Duplicated as “\(copy.name)”.")
    }

    private func delete() {
        guard let id = selection else { return }
        let name = manager.environment(id)?.name ?? "environment"
        selection = nil
        manager.delete(id: id)
        show("Deleted “\(name)”.")
    }

    private func export() {
        guard let id = selection, let environment = manager.environment(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(environment.name).altspace-environment.json"
        panel.message = "Export “\(environment.name)” to use it on another Mac."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try manager.exportEnvironment(id: id, to: url)
            show("Exported to \(url.lastPathComponent).")
        } catch {
            show(error.localizedDescription)
        }
    }

    private func importEnvironment() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an exported AltSpace environment."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try manager.importEnvironment(from: url)
            selection = imported.id
            show("Imported “\(imported.name)”.")
        } catch {
            show(error.localizedDescription)
        }
    }
}

// MARK: - Rows and badges

private struct MatchBadge: View {
    let quality: MatchQuality
    let isActive: Bool

    var body: some View {
        let (text, color): (String, Color) = {
            if isActive { return ("Active", .green) }
            switch quality {
            case .exact, .sameDisplays, .sameModels: return (quality.shortLabel, .accentColor)
            case .partial: return ("Partial", .orange)
            case .none: return ("Not connected", .secondary)
            }
        }()
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.14)))
            .accessibilityLabel(isActive ? "Active, \(quality.label)" : quality.label)
            .help(quality.label)
    }
}

private struct EnvironmentRow: View {
    let environment: EnvironmentSetup
    let match: DisplayMatch
    let isActive: Bool
    let isSelected: Bool
    let isApplying: Bool
    let select: () -> Void
    let apply: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Image(systemName: environment.icon)
                        .font(.title3)
                        .frame(width: 26)
                        .foregroundStyle(isActive ? Color.green : Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(environment.name)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                            MatchBadge(quality: match.quality, isActive: isActive)
                        }
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isSelected ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(environment.name), \(match.quality.label)\(isActive ? ", active" : "")")
            .accessibilityHint(isSelected ? "Hides the editor" : "Shows the editor")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isApplying {
                ProgressView().controlSize(.small)
            } else {
                Button("Apply", action: apply)
                    .controlSize(.small)
                    .help("Apply “\(environment.name)” now")
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.08) : .clear))
    }

    private var summary: String {
        let monitors = environment.displays.count == 1 ? "1 monitor" : "\(environment.displays.count) monitors"
        var parts = [monitors, "\(environment.spaceCount) Spaces", "\(environment.windowCount) windows"]
        if environment.applyMode == .automatic { parts.append("auto") }
        if environment.enforcement.enabled { parts.append("kept") }
        return parts.joined(separator: " · ")
    }
}

private struct SuggestionBanner: View {
    let suggestion: EnvironmentSuggestion
    let accept: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(suggestion.text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(acceptTitle, action: accept)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("Not Now", action: dismiss)
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.10)))
        .accessibilityElement(children: .contain)
    }

    private var acceptTitle: String {
        if case .update = suggestion.kind { return "Update" }
        return "Apply"
    }
}

// MARK: - Diagrams

/// Monitors to scale, in their real arrangement (Quartz frames, y down).
struct EnvironmentMonitorDiagram: View {
    let displays: [DisplayDescriptor]
    /// Display uuids drawn as "matched" (accent); others neutral.
    let highlighted: Set<String>

    var body: some View {
        Canvas { context, size in
            guard let bounds = Self.union(displays) else { return }
            let scale = min((size.width - 4) / bounds.width, (size.height - 4) / bounds.height)
            let offset = CGPoint(x: (size.width - bounds.width * scale) / 2, y: (size.height - bounds.height * scale) / 2)
            for display in displays {
                let rect = CGRect(x: offset.x + (display.frame.minX - bounds.minX) * scale,
                                  y: offset.y + (display.frame.minY - bounds.minY) * scale,
                                  width: display.frame.width * scale, height: display.frame.height * scale)
                    .insetBy(dx: 1.5, dy: 1.5)
                let path = Path(roundedRect: rect, cornerRadius: 4)
                let lit = highlighted.contains(display.uuid)
                context.fill(path, with: .color(lit ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07)))
                context.stroke(path, with: .color(lit ? Color.accentColor : Color.primary.opacity(0.35)),
                               style: StrokeStyle(lineWidth: 1, dash: display.approximate ? [3, 2] : []))
                if display.isMain {
                    context.fill(Path(CGRect(x: rect.minX + 3, y: rect.minY + 3, width: rect.width - 6, height: 2)),
                                 with: .color(Color.primary.opacity(0.35)))
                }
                if rect.width > 50 {
                    context.draw(Text(display.name).font(.system(size: 9)).foregroundStyle(.secondary),
                                 in: rect.insetBy(dx: 4, dy: 7))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(displays.isEmpty ? "No monitors"
                            : displays.map { "\($0.name), \($0.resolutionLabel)\($0.isMain ? ", main" : "")" }.joined(separator: "; "))
    }

    static func union(_ displays: [DisplayDescriptor]) -> CGRect? {
        guard let first = displays.first else { return nil }
        let rect = displays.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }
}

/// One Space's windows drawn inside the display's shape (relative frames).
private struct SpaceLayoutDiagram: View {
    let display: DisplayDescriptor
    let windows: [WindowPlacement]

    var body: some View {
        Canvas { context, size in
            let aspect = max(0.2, display.frame.width / max(1, display.frame.height))
            let width = min(size.width, size.height * aspect)
            let height = width / aspect
            let screen = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
            context.fill(Path(roundedRect: screen, cornerRadius: 3), with: .color(Color.primary.opacity(0.06)))
            context.stroke(Path(roundedRect: screen, cornerRadius: 3), with: .color(Color.primary.opacity(0.25)), lineWidth: 1)
            for (index, window) in windows.enumerated() where window.enabled {
                let r = window.relative
                let rect = CGRect(x: screen.minX + r.minX * width, y: screen.minY + r.minY * height,
                                  width: r.width * width, height: r.height * height)
                    .intersection(screen).insetBy(dx: 0.75, dy: 0.75)
                guard !rect.isNull, rect.width > 1, rect.height > 1 else { continue }
                let hue = Double((index * 47) % 360) / 360
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color(hue: hue, saturation: 0.45, brightness: 0.85).opacity(0.55)))
                context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color.primary.opacity(0.45)), lineWidth: 0.5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(windows.isEmpty ? "No windows" : windows.map(\.appName).joined(separator: ", "))
    }
}

// MARK: - Detail editor

private struct EnvironmentDetailView: View {
    @Binding var environment: EnvironmentSetup
    let stored: EnvironmentSetup?
    let match: DisplayMatch
    let isActive: Bool
    let isApplying: Bool
    let onSave: () -> Void
    let onApply: () -> Void
    let onUpdate: () -> Void
    let onDuplicate: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    @State private var confirmDelete = false
    @State private var confirmUpdate = false

    private var isDirty: Bool { stored != nil && stored != environment }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                header
                actions
                Divider()
                behaviour
                Divider()
                monitors
                Divider()
                spaces
                Divider()
                AppsEditor(apps: $environment.apps)
                Divider()
                RulesEditor(rules: $environment.rules, displays: environment.displays)
            }
            .padding(6)
        }
        .confirmationDialog("Delete “\(environment.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: onDelete)
        } message: {
            Text("The environment file is removed. Your Spaces and windows are not touched.")
        }
        .confirmationDialog("Replace the saved windows of “\(environment.name)” with the current setup?", isPresented: $confirmUpdate) {
            Button("Update from Current", action: onUpdate)
        } message: {
            Text("Name, icon, apply mode, rules and apps are kept. Monitors that are not connected keep their saved Spaces.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(EnvironmentSetup.iconChoices, id: \.self) { symbol in
                    Button {
                        environment.icon = symbol
                    } label: {
                        Label(symbol, systemImage: symbol)
                    }
                }
            } label: {
                Image(systemName: environment.icon)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Icon")

            TextField("Name", text: $environment.name)
                .textFieldStyle(.roundedBorder)
                .font(.title3)

            if isDirty {
                Button("Revert") { if let stored { environment = stored } }
                    .controlSize(.small)
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actionButtons }
            VStack(alignment: .leading, spacing: 6) { actionButtons }
        }
        .disabled(isApplying)
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button(action: onApply) {
            Label(isApplying ? "Applying…" : "Apply Now", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        Button { confirmUpdate = true } label: {
            Label("Update from Current", systemImage: "arrow.triangle.2.circlepath")
        }
        Menu {
            Button("Duplicate", action: onDuplicate)
            Button("Export…", action: onExport)
            Divider()
            Button("Delete…", role: .destructive) { confirmDelete = true }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .fixedSize()
    }

    private var behaviour: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Behaviour").font(.headline)
            Picker("When these monitors connect", selection: $environment.applyMode) {
                ForEach(AutoApplyMode.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Add missing Spaces when applying automatically", isOn: $environment.createSpacesAutomatically)
                .help("Adding a Space briefly opens Mission Control under a cover. Manual applies always add them.")
            Toggle("Keep this environment respected", isOn: $environment.enforcement.enabled)
                .help("New windows of the apps in this environment go to their Space and position.")
            if environment.enforcement.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Place new windows of these apps", isOn: $environment.enforcement.placeNewWindows)
                    Picker("When I move a window myself", selection: $environment.enforcement.userMove) {
                        ForEach(UserMovePolicy.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper("At most \(environment.enforcement.maxCorrectionsPerMinute) corrections per window per minute",
                            value: $environment.enforcement.maxCorrectionsPerMinute, in: 1...10)
                }
                .padding(.leading, 18)
            }
        }
    }

    private var monitors: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Monitors").font(.headline)
                MatchBadge(quality: match.quality, isActive: isActive)
                Spacer()
            }
            EnvironmentMonitorDiagram(displays: environment.fingerprint, highlighted: Set(match.mapping.keys))
                .frame(height: 80)
            ForEach(environment.displays) { display in
                let d = display.descriptor
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.name + (d.isMain ? " (main)" : "") + (d.isBuiltin ? " · built-in" : ""))
                        .font(.callout.weight(.medium))
                    Text("\(d.resolutionLabel) · \(d.scale == 2 ? "Retina" : "\(d.scale)x")\(d.approximate ? " · estimated from an old layout" : "")\(match.mapping[d.uuid] == nil ? " · not connected" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var spaces: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spaces and windows").font(.headline)
            ForEach($environment.displays) { $display in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($display.spaces) { $space in
                            SpaceEditor(space: $space, display: display.descriptor)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("\(display.descriptor.name) — \(display.spaces.count) Spaces, \(display.windowCount) windows")
                        .font(.callout.weight(.medium))
                }
            }
        }
    }
}

private struct SpaceEditor: View {
    @Binding var space: EnvironmentSpace
    let display: DisplayDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: (space.symbol ?? "").isEmpty ? "rectangle.on.rectangle" : space.symbol!)
                    .foregroundStyle(space.color.flatMap(Color.init(hex:)) ?? .secondary)
                    .frame(width: 18)
                Text("Desktop \(space.position)")
                    .font(.callout.weight(.medium))
                    .fixedSize()
                TextField("Name", text: Binding(get: { space.name ?? "" },
                                                set: { space.name = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }
            HStack(alignment: .top, spacing: 10) {
                SpaceLayoutDiagram(display: display, windows: space.windows)
                    .frame(width: 96, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    if space.windows.isEmpty {
                        Text("No windows").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach($space.windows) { $window in
                        WindowPlacementRow(window: $window)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.035)))
    }
}

private struct WindowPlacementRow: View {
    @Binding var window: WindowPlacement
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("", isOn: $window.enabled)
                    .labelsHidden()
                    .controlSize(.mini)
                    .accessibilityLabel("Place \(window.appName)")
                AppIcon(bundleID: window.bundleID)
                VStack(alignment: .leading, spacing: 0) {
                    Text(window.appName).font(.caption.weight(.medium)).lineLimit(1)
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("How this window is recognised")
                .accessibilityLabel("Matching options for \(window.appName)")
            }
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Match", selection: $window.titleMatch.kind) {
                        ForEach(TitleMatch.Kind.allCases) { Text($0.label).tag($0) }
                    }
                    .controlSize(.small)
                    if window.titleMatch.kind != .any {
                        TextField("Title", text: $window.titleMatch.value)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                    }
                    Toggle("Otherwise use the app's window #\(window.windowIndex + 1)", isOn: $window.fallbackToIndex)
                        .controlSize(.small)
                }
                .padding(.leading, 26)
            }
        }
        .opacity(window.enabled ? 1 : 0.55)
    }

    private var subtitle: String {
        let title = window.title.isEmpty ? "untitled" : "“\(window.title)”"
        if let slot = window.snapSlot { return "\(title) · \(Self.slotLabel(slot))" }
        return "\(title) · \(Int(window.frame.width))×\(Int(window.frame.height))"
    }

    static func slotLabel(_ slot: String) -> String {
        SnapAction(rawValue: slot)?.title ?? slot
    }
}

private struct AppIcon: View {
    let bundleID: String
    var body: some View {
        if let image = EnvironmentPlatform.appIcon(bundleID: bundleID) {
            Image(nsImage: image).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
        } else {
            Image(systemName: "app").frame(width: 16, height: 16).accessibilityHidden(true)
        }
    }
}

// MARK: - Apps and rules

private func runningAppChoices() -> [(bundleID: String, name: String)] {
    NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil
            && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        .map { ($0.bundleIdentifier!, $0.localizedName ?? $0.bundleIdentifier!) }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
}

private struct AppsEditor: View {
    @Binding var apps: [LaunchApp]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Apps to launch").font(.headline)
                Spacer()
                Menu("Add App") {
                    ForEach(runningAppChoices(), id: \.bundleID) { choice in
                        Button(choice.name) {
                            guard !apps.contains(where: { $0.bundleID == choice.bundleID }) else { return }
                            apps.append(LaunchApp(bundleID: choice.bundleID, name: choice.name))
                        }
                    }
                }
                .fixedSize()
                .controlSize(.small)
            }
            if apps.isEmpty {
                Text("Apps listed here are opened when the environment is applied and they are not running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach($apps) { $app in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        AppIcon(bundleID: app.bundleID)
                        Text(app.name).font(.callout)
                        Spacer()
                        Toggle("Hidden", isOn: $app.hidden).controlSize(.small)
                        Button {
                            apps.removeAll { $0.id == app.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(app.name)")
                    }
                    TextField("Open with URL or path (optional)", text: $app.url)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    TextField("Arguments (optional, space separated)",
                              text: Binding(get: { app.arguments.joined(separator: " ") },
                                            set: { app.arguments = $0.split(separator: " ").map(String.init) }))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
                .padding(.leading, 4)
            }
        }
    }
}

private struct RulesEditor: View {
    @Binding var rules: [EnvironmentRule]
    let displays: [EnvironmentDisplay]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Rules").font(.headline)
                Spacer()
                Menu("Add Rule") {
                    ForEach(runningAppChoices(), id: \.bundleID) { choice in
                        Button(choice.name) {
                            guard let display = displays.first else { return }
                            rules.append(EnvironmentRule(bundleID: choice.bundleID, appName: choice.name,
                                                         displayUUID: display.descriptor.uuid, position: 1))
                        }
                    }
                }
                .fixedSize()
                .controlSize(.small)
                .disabled(displays.isEmpty)
            }
            if rules.isEmpty {
                Text("“Always on this Space” for an app, only while this environment is active. Needs “Keep this environment respected”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach($rules) { $rule in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { ruleControls($rule) }
                    VStack(alignment: .leading, spacing: 4) { ruleControls($rule) }
                }
            }
        }
    }

    @ViewBuilder
    private func ruleControls(_ rule: Binding<EnvironmentRule>) -> some View {
        HStack(spacing: 6) {
            AppIcon(bundleID: rule.wrappedValue.bundleID)
            Text(rule.wrappedValue.appName).font(.callout).lineLimit(1)
        }
        Picker("Monitor", selection: rule.displayUUID) {
            ForEach(displays) { Text($0.descriptor.name).tag($0.descriptor.uuid) }
        }
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        Stepper("Desktop \(rule.wrappedValue.position)", value: rule.position, in: 1...16)
            .controlSize(.small)
            .fixedSize()
        Button {
            rules.removeAll { $0.id == rule.wrappedValue.id }
        } label: {
            Image(systemName: "minus.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove rule for \(rule.wrappedValue.appName)")
    }
}

// MARK: - Capture sheet

private struct CaptureSheet: View {
    let captured: EnvironmentSetup
    let recapture: (EnvironmentCaptureOptions, String) -> EnvironmentSetup
    let onSave: (EnvironmentSetup) -> Void
    let onCancel: () -> Void

    @State private var name = ""
    @State private var options = EnvironmentCaptureOptions()
    @State private var preview: EnvironmentSetup?
    @State private var allDisplays: [DisplayDescriptor] = []
    @State private var allApps: [(bundleID: String, name: String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Current Setup").font(.title2.weight(.semibold))
            TextField("Name (Casa, Trabalho…)", text: $name)
                .textFieldStyle(.roundedBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("Monitors") {
                        VStack(alignment: .leading, spacing: 4) {
                            EnvironmentMonitorDiagram(displays: allDisplays, highlighted: includedDisplays)
                                .frame(height: 70)
                            ForEach(allDisplays) { display in
                                Toggle("\(display.name) — \(display.resolutionLabel)", isOn: displayBinding(display.uuid))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox("Include") {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Window positions", isOn: $options.includeWindows)
                            Toggle("Space names, icons, colours and notes", isOn: $options.includeMetadata)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if options.includeWindows && !allApps.isEmpty {
                        GroupBox("Apps") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(allApps, id: \.bundleID) { app in
                                    HStack {
                                        AppIcon(bundleID: app.bundleID)
                                        Text(app.name).lineLimit(1)
                                        Spacer()
                                        Toggle("Place", isOn: placeBinding(app.bundleID)).controlSize(.small)
                                        Toggle("Launch", isOn: launchBinding(app.bundleID)).controlSize(.small)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let preview {
                        GroupBox("Preview") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(preview.displays) { display in
                                    Text("\(display.descriptor.name): \(display.spaces.count) Spaces, \(display.windowCount) windows")
                                        .font(.callout)
                                    ForEach(display.spaces.filter { !$0.windows.isEmpty }) { space in
                                        HStack(alignment: .top, spacing: 8) {
                                            SpaceLayoutDiagram(display: display.descriptor, windows: space.windows)
                                                .frame(width: 72, height: 44)
                                            Text("\(space.name ?? "Desktop \(space.position)"): " + space.windows.map(\.appName).joined(separator: ", "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(recapture(options, name))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(includedDisplays.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 440, idealWidth: 520, minHeight: 480, idealHeight: 560)
        .onAppear {
            name = captured.name
            allDisplays = captured.fingerprint
            var seen: [String: String] = [:]
            for display in captured.displays {
                for space in display.spaces { for window in space.windows { seen[window.bundleID] = window.appName } }
            }
            allApps = seen.map { ($0.key, $0.value) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            preview = captured
        }
        .onChange(of: options) { _, newValue in
            preview = recapture(newValue, name)
        }
    }

    private var includedDisplays: Set<String> {
        options.displayUUIDs ?? Set(allDisplays.map(\.uuid))
    }

    private func displayBinding(_ uuid: String) -> Binding<Bool> {
        Binding(get: { includedDisplays.contains(uuid) },
                set: { on in
                    var set = includedDisplays
                    if on { set.insert(uuid) } else { set.remove(uuid) }
                    options.displayUUIDs = set.count == allDisplays.count ? nil : set
                })
    }

    private func placeBinding(_ bundleID: String) -> Binding<Bool> {
        Binding(get: { !options.excludedBundleIDs.contains(bundleID) },
                set: { on in
                    if on { options.excludedBundleIDs.remove(bundleID) } else { options.excludedBundleIDs.insert(bundleID) }
                })
    }

    private func launchBinding(_ bundleID: String) -> Binding<Bool> {
        Binding(get: { options.launchBundleIDs.contains(bundleID) },
                set: { on in
                    if on { options.launchBundleIDs.insert(bundleID) } else { options.launchBundleIDs.remove(bundleID) }
                })
    }
}

// MARK: - Report

private struct ApplyReportView: View {
    let report: EnvironmentApplyReport
    @State private var expanded = false

    var body: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: icon(item.outcome))
                                .foregroundStyle(color(item.outcome))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("\(item.appName)\(item.title.isEmpty ? "" : " — \(item.title)")")
                                    .font(.caption)
                                    .lineLimit(1)
                                Text("\(item.spaceLabel) · \(item.outcome.label)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 4)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last apply: \(report.name) (\(report.trigger))").font(.callout.weight(.medium))
                    Text(report.summary)
                        .font(.caption)
                        .foregroundStyle(report.error == nil ? Color.secondary : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func icon(_ outcome: PlacementOutcome) -> String {
        if outcome.isSuccess { return "checkmark.circle.fill" }
        if outcome.isPending { return "clock" }
        return "minus.circle"
    }

    private func color(_ outcome: PlacementOutcome) -> Color {
        if outcome.isSuccess { return .green }
        if outcome.isPending { return .orange }
        return .secondary
    }
}
