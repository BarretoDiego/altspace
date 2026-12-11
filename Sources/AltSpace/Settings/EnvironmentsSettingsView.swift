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
        VStack(alignment: .leading, spacing: 22) {
            if let suggestion = manager.suggestion {
                SuggestionBanner(suggestion: suggestion,
                                 accept: { manager.acceptSuggestion() },
                                 dismiss: { manager.dismissSuggestion() })
            }

            SettingsGroup("Connected now") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        EnvironmentMonitorDiagram(displays: manager.currentDisplays, highlighted: [])
                            .frame(height: 86)
                        SettingsRow(manager.currentDisplays.map { "\($0.displayName) — \($0.resolutionLabel)" }.joined(separator: " · "),
                                    detail: nil) {
                            SoftButton(title: "Re-check") { manager.evaluateDisplays(reason: "settings") }
                                .help("Look at the monitors again and apply the matching environment")
                        }
                    }
                }
            }

            toolbar

            ForEach(manager.duplicateGroups, id: \.first?.id) { group in
                DuplicatesBanner(group: group) { keep in
                    let moved = manager.mergeDuplicates(keeping: keep.id)
                    if selection != keep.id { selection = nil }
                    show(String(localized: "Kept “\(keep.name)”; \(moved) duplicates moved to the “superseded” folder (nothing was deleted)."))
                }
            }

            if manager.duplicateGroups.isEmpty, let unnamed = unnamedMigrated.first {
                NameSetupBanner(environment: unnamed, remaining: unnamedMigrated.count) { name, mode in
                    var updated = unnamed
                    updated.name = name
                    updated.applyMode = mode
                    updated.icon = Self.icon(forName: name) ?? updated.icon
                    manager.save(updated)
                    show(String(localized: "“\(name)” is set to “\(mode.label.lowercased())”."))
                }
            }

            if let message {
                SettingsNoticeView(message: SettingsMessage(text: message))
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
                             show(String(localized: "Saved “\(environment.name)”."))
                         },
                         onCancel: { capture = nil })
        }
    }

    /// Environments made from old layout snapshots that the person has not named, edited or
    /// applied yet: they still say "Monitor setup N" and never apply on their own.
    private var unnamedMigrated: [EnvironmentSetup] {
        manager.environments.filter { EnvironmentConsolidation.isMigrated($0) && !EnvironmentConsolidation.isTouched($0) }
    }

    private static func icon(forName name: String) -> String? {
        switch name.lowercased() {
        case "home", "casa": return "house"
        case "work", "trabalho", "office", "escritório": return "building.2"
        default: return nil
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
                show(count == 0 ? String(localized: "No new layout snapshots to import.") : String(localized: "Imported \(count) layout snapshots."))
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More environment actions")
    }

    // MARK: List

    @ViewBuilder
    private var environmentList: some View {
        if manager.environments.isEmpty {
            SettingsCard {
                VStack(spacing: 6) {
                    Image(systemName: "display.2")
                        .font(.system(size: 18))
                        .foregroundStyle(SettingsPalette.tertiary)
                    Text("No environments yet")
                        .font(Design.Typeface.emphasis)
                    Text("Arrange your windows the way you like them, then choose Save Current Setup.")
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
        } else {
            SettingsGroup("Environments") {
            SettingsCard(padding: 6) {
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
    }

    // MARK: Actions

    private func show(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { message = text }
    }

    private func apply(_ id: String) {
        guard manager.applyingID == nil else { return }
        show(String(localized: "Applying…"))
        manager.apply(id: id, trigger: .manual("settings")) { report in
            show(report.summary)
        }
    }

    private func save() {
        guard let draft else { return }
        manager.save(draft)
        show(String(localized: "Saved changes to “\(draft.name)”."))
    }

    private func update() {
        guard let id = selection, let updated = manager.updateFromCurrent(id: id) else { return }
        draft = updated
        let windows = String(localized: "\(updated.windowCount) windows")
        show(String(localized: "“\(updated.name)” now matches the current setup (\(windows))."))
    }

    private func duplicate() {
        guard let id = selection, let copy = manager.duplicate(id: id) else { return }
        selection = copy.id
        show(String(localized: "Duplicated as “\(copy.name)”."))
    }

    private func delete() {
        guard let id = selection else { return }
        let name = manager.environment(id)?.name ?? String(localized: "environment")
        selection = nil
        manager.delete(id: id)
        show(String(localized: "Deleted “\(name)”."))
    }

    private func export() {
        guard let id = selection, let environment = manager.environment(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(environment.name).altspace-environment.json"
        panel.message = String(localized: "Export “\(environment.name)” to use it on another Mac.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try manager.exportEnvironment(id: id, to: url)
            show(String(localized: "Exported to \(url.lastPathComponent)."))
        } catch {
            show(error.localizedDescription)
        }
    }

    private func importEnvironment() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose an exported AltSpace environment.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try manager.importEnvironment(from: url)
            selection = imported.id
            show(String(localized: "Imported “\(imported.name)”."))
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
            if isActive { return (String(localized: "Active"), SettingsPalette.green) }
            switch quality {
            case .exact, .sameDisplays, .sameModels: return (quality.shortLabel, SettingsPalette.blue)
            case .partial: return (String(localized: "Partial"), SettingsPalette.orange)
            case .none: return (String(localized: "Not connected"), SettingsPalette.secondaryText)
            }
        }()
        Text(text)
            .font(Design.Typeface.caps)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.14)))
            .accessibilityLabel(isActive ? String(localized: "Active, \(quality.label)") : quality.label)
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
                        .font(.system(size: 15))
                        .frame(width: 26)
                        .foregroundStyle(isActive ? SettingsPalette.green : SettingsPalette.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(environment.name)
                                .font(Design.Typeface.emphasis)
                                .lineLimit(1)
                            MatchBadge(quality: match.quality, isActive: isActive)
                            ModeBadge(mode: environment.applyMode)
                            if environment.enforcement.enabled {
                                StateBadge(text: "Kept", symbol: "lock", color: SettingsPalette.primaryText,
                                           help: String(localized: "While active, windows that drift are put back (\(environment.enforcement.userMove.label.lowercased()))"))
                            }
                        }
                        Text(summary)
                            .font(Design.Typeface.label)
                            .foregroundStyle(SettingsPalette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SettingsPalette.tertiary)
                        .rotationEffect(.degrees(isSelected ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isActive ? String(localized: "\(environment.name), \(match.quality.label), active")
                                : "\(environment.name), \(match.quality.label)")
            .accessibilityHint(isSelected ? String(localized: "Hides the editor") : String(localized: "Shows the editor"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isApplying {
                ProgressView().controlSize(.small)
            } else {
                Button("Apply", action: apply)
                    .help("Apply “\(environment.name)” now")
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.10) : .clear))
    }

    private var summary: String {
        let parts = [String(localized: "\(environment.displays.count) monitors"),
                     String(localized: "\(environment.spaceCount) Spaces"),
                     String(localized: "\(environment.windowCount) windows")]
        return parts.joined(separator: " · ")
    }
}

private struct StateBadge: View {
    let text: String
    let symbol: String
    let color: Color
    let help: String

    var body: some View {
        Label(loc(text), systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(Design.Typeface.caps)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.14)))
            .help(loc(help))
            .accessibilityLabel(loc(help))
    }
}

/// When the environment applies itself: on its own, after asking, or only when asked.
private struct ModeBadge: View {
    let mode: AutoApplyMode

    var body: some View {
        switch mode {
        case .automatic: StateBadge(text: "Auto", symbol: "bolt", color: SettingsPalette.blue, help: mode.label)
        case .ask: StateBadge(text: "Asks", symbol: "bell", color: SettingsPalette.orange, help: mode.label)
        case .never: StateBadge(text: "Manual", symbol: "hand.tap", color: SettingsPalette.secondaryText, help: mode.label)
        }
    }
}

/// Several environments for the same monitors (left by older builds): keep one, move the rest
/// aside.
private struct DuplicatesBanner: View {
    let group: [EnvironmentSetup]
    let merge: (EnvironmentSetup) -> Void
    @State private var keepID: String?

    var body: some View {
        let keep = group.first { $0.id == keepID } ?? Self.suggested(group)
        let names = group.map(\.name).joined(separator: ", ")
        VStack(alignment: .leading, spacing: 8) {
            Label("\(names) are for the same monitors.", systemImage: "square.on.square")
                .font(Design.Typeface.emphasis)
                .fixedSize(horizontal: false, vertical: true)
            SettingsFootnote("Keep one; the others move to the “superseded” folder next to your environments (nothing is deleted, and moving a file back restores it).")
            HStack(spacing: 8) {
                Picker("Keep", selection: Binding(get: { keep.id }, set: { keepID = $0 })) {
                    ForEach(group) { environment in
                        Text(verbatim: "\(environment.name) — \(String(localized: "\(environment.windowCount) windows"))").tag(environment.id)
                    }
                }
                .fixedSize()
                SoftButton(title: "Merge Duplicates", prominent: true) { merge(keep) }
            }
        }
        .modifier(BannerBackground(tint: SettingsPalette.orange))
        .accessibilityElement(children: .contain)
    }

    /// The one the person used (edited or applied) most recently, else the newest.
    static func suggested(_ group: [EnvironmentSetup]) -> EnvironmentSetup {
        group.max { a, b in
            let ta = EnvironmentConsolidation.isTouched(a), tb = EnvironmentConsolidation.isTouched(b)
            if ta != tb { return !ta }
            return max(a.updatedAt, a.lastAppliedAt ?? .distantPast) < max(b.updatedAt, b.lastAppliedAt ?? .distantPast)
        } ?? group[0]
    }
}

/// An environment migrated from an old snapshot: give it a real name (Home, Work…) and say when
/// it should apply. Until then it only applies when asked.
private struct NameSetupBanner: View {
    let environment: EnvironmentSetup
    let remaining: Int
    let save: (String, AutoApplyMode) -> Void
    @State private var name = ""
    @State private var mode: AutoApplyMode = .ask

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(remaining > 1
                    ? String(localized: "“\(environment.name)” came from an old layout snapshot (1 of \(remaining)). Name it and choose when it applies.")
                    : String(localized: "“\(environment.name)” came from an old layout snapshot. Name it and choose when it applies."),
                  systemImage: "tag")
                .font(Design.Typeface.emphasis)
                .fixedSize(horizontal: false, vertical: true)
            EnvironmentMonitorDiagram(displays: environment.fingerprint, highlighted: [])
                .frame(height: 54)
            HStack(spacing: 8) {
                TextField("Name", text: $name, prompt: Text("Home, Work…"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                Button("Home") { name = String(localized: "Home") }
                Button("Work") { name = String(localized: "Work") }
                Picker("When these monitors connect", selection: $mode) {
                    ForEach(AutoApplyMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button("Save") { save(name.trimmingCharacters(in: .whitespaces), mode) }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .modifier(BannerBackground(tint: SettingsPalette.blue))
        .accessibilityElement(children: .contain)
    }
}

private struct SuggestionBanner: View {
    let suggestion: EnvironmentSuggestion
    let accept: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(SettingsPalette.blue)
                .accessibilityHidden(true)
            Text(suggestion.text)
                .font(Design.Typeface.body)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(acceptTitle, action: accept)
                .buttonStyle(.borderedProminent)
            Button("Not Now", action: dismiss)
        }
        .modifier(BannerBackground(tint: SettingsPalette.blue))
        .accessibilityElement(children: .contain)
    }

    private var acceptTitle: String {
        if case .update = suggestion.kind { return String(localized: "Update") }
        return String(localized: "Apply")
    }
}

/// The tinted box the page's banners share, drawn like `SettingsNoticeView`.
private struct BannerBackground: ViewModifier {
    let tint: Color

    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .fill(tint.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: 1))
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
                context.fill(path, with: .color(lit ? Color.accentColor.opacity(0.22) : SettingsPalette.cardFill))
                context.stroke(path, with: .color(lit ? Color.accentColor : SettingsPalette.tertiary),
                               style: StrokeStyle(lineWidth: 1, dash: display.approximate ? [3, 2] : []))
                if display.isMain {
                    context.fill(Path(CGRect(x: rect.minX + 3, y: rect.minY + 3, width: rect.width - 6, height: 2)),
                                 with: .color(SettingsPalette.tertiary))
                }
                if rect.width > 50 {
                    context.draw(Text(display.displayName).font(.system(size: 9)).foregroundStyle(SettingsPalette.secondaryText),
                                 in: rect.insetBy(dx: 4, dy: 7))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(displays.isEmpty ? String(localized: "No monitors")
                            : displays.map { $0.isMain ? String(localized: "\($0.displayName), \($0.resolutionLabel), main") : "\($0.displayName), \($0.resolutionLabel)" }.joined(separator: "; "))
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
            context.fill(Path(roundedRect: screen, cornerRadius: 3), with: .color(SettingsPalette.cardFill))
            context.stroke(Path(roundedRect: screen, cornerRadius: 3), with: .color(SettingsPalette.tertiary), lineWidth: 1)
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
        .accessibilityLabel(windows.isEmpty ? String(localized: "No windows") : windows.map(\.appName).joined(separator: ", "))
    }
}

// MARK: - Icon picker

/// The environment's icon: a button showing the current symbol that opens a grid of the choices,
/// each with its name (never the SF Symbol id).
private struct EnvironmentIconPicker: View {
    @Binding var icon: String
    @State private var isPresented = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .frame(width: 22, height: 22)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(SettingsPalette.secondaryText)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .help(String(localized: "Icon: \(EnvironmentSetup.iconTitle(icon))"))
        .accessibilityLabel(Text("Icon"))
        .accessibilityValue(Text(EnvironmentSetup.iconTitle(icon)))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            EnvironmentIconGrid(selected: icon) { symbol in
                icon = symbol
                isPresented = false
            }
        }
    }
}

/// The popover's grid: every choice with its localized name, the current one highlighted.
private struct EnvironmentIconGrid: View {
    let selected: String
    let pick: (String) -> Void

    private let columns = Array(repeating: GridItem(.fixed(76), spacing: 6), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose an Icon")
                .font(Design.Typeface.emphasis)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(EnvironmentSetup.iconChoices, id: \.self) { symbol in
                    IconChoice(symbol: symbol, isSelected: symbol == selected) { pick(symbol) }
                }
            }
        }
        .padding(14)
    }

    private struct IconChoice: View {
        let symbol: String
        let isSelected: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            Button(action: action) {
                VStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 18))
                        .frame(height: 24)
                        .foregroundStyle(isSelected ? Color.accentColor : SettingsPalette.primaryText)
                    Text(EnvironmentSetup.iconTitle(symbol))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : SettingsPalette.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 76, height: 62)
                .background(shape.fill(isSelected ? Color.accentColor.opacity(0.14)
                                                  : (hovered ? SettingsPalette.cardFill : .clear)))
                .overlay(shape.strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel(Text(EnvironmentSetup.iconTitle(symbol)))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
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
        SettingsCard {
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
            EnvironmentIconPicker(icon: $environment.icon)

            TextField("Name", text: $environment.name)
                .textFieldStyle(.roundedBorder)
                .font(Design.Typeface.title)

            if isDirty {
                Button("Revert") { if let stored { environment = stored } }
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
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
            Label(isApplying ? String(localized: "Applying…") : String(localized: "Apply Now"), systemImage: "play.fill")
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
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More actions for \(environment.name)")
    }

    private var behaviour: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeading("Behaviour")
            SettingsRow("When these monitors connect", detail: nil) {
                Picker("When these monitors connect", selection: $environment.applyMode) {
                    ForEach(AutoApplyMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsToggleRow("Add missing Spaces when applying automatically",
                              detail: "Adding a Space briefly opens Mission Control under a cover. Manual applies always add them.",
                              isOn: $environment.createSpacesAutomatically)
            SettingsToggleRow("Keep this environment respected",
                              detail: "New windows of the apps in this environment go to their Space and position.",
                              isOn: $environment.enforcement.enabled)
            if environment.enforcement.enabled {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsToggleRow("Place new windows of these apps", isOn: $environment.enforcement.placeNewWindows)
                    SettingsRow("When I move a window myself", detail: nil) {
                        Picker("When I move a window myself", selection: $environment.enforcement.userMove) {
                            ForEach(UserMovePolicy.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Stepper("At most \(environment.enforcement.maxCorrectionsPerMinute) corrections per window per minute",
                            value: $environment.enforcement.maxCorrectionsPerMinute, in: 1...10)
                        .font(Design.Typeface.body)
                }
                .padding(.leading, 22)
            }
        }
    }

    private var monitors: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DetailHeading("Monitors")
                MatchBadge(quality: match.quality, isActive: isActive)
                Spacer()
            }
            EnvironmentMonitorDiagram(displays: environment.fingerprint, highlighted: Set(match.mapping.keys))
                .frame(height: 80)
            ForEach(environment.displays) { display in
                let d = display.descriptor
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: Self.displayTitle(d))
                        .font(Design.Typeface.emphasis)
                    Text(verbatim: Self.displayDetail(d, connected: match.mapping[d.uuid] != nil))
                        .font(Design.Typeface.label)
                        .foregroundStyle(SettingsPalette.secondaryText)
                }
            }
        }
    }

    private var spaces: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailHeading("Spaces and windows")
            ForEach($environment.displays) { $display in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($display.spaces) { $space in
                            SpaceEditor(space: $space, display: display.descriptor)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(verbatim: "\(display.descriptor.displayName) — \(String(localized: "\(display.spaces.count) Spaces")), \(String(localized: "\(display.windowCount) windows"))")
                        .font(Design.Typeface.emphasis)
                }
            }
        }
    }
}

extension EnvironmentDetailView {
    static func displayTitle(_ d: DisplayDescriptor) -> String {
        d.name + (d.isMain ? " " + String(localized: "(main)") : "") + (d.isBuiltin ? " · " + String(localized: "built-in") : "")
    }

    static func displayDetail(_ d: DisplayDescriptor, connected: Bool) -> String {
        var parts = [d.resolutionLabel, d.scale == 2 ? "Retina" : "\(d.scale)x"]
        if d.approximate { parts.append(String(localized: "estimated from an old layout")) }
        if !connected { parts.append(String(localized: "not connected")) }
        return parts.joined(separator: " · ")
    }
}

/// A heading inside the environment editor card.
private struct DetailHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(loc(text))
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SpaceEditor: View {
    @Binding var space: EnvironmentSpace
    let display: DisplayDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: (space.symbol ?? "").isEmpty ? "rectangle.on.rectangle" : space.symbol!)
                    .foregroundStyle(space.color.flatMap(Color.init(hex:)) ?? SettingsPalette.secondaryText)
                    .frame(width: 18)
                Text("Desktop \(space.position)")
                    .font(Design.Typeface.emphasis)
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
                        Text("No windows").font(Design.Typeface.label).foregroundStyle(SettingsPalette.secondaryText)
                    }
                    ForEach($space.windows) { $window in
                        WindowPlacementRow(window: $window)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(SettingsPalette.cardFill))
    }
}

private struct WindowPlacementRow: View {
    @Binding var window: WindowPlacement
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("Place \(window.appName)", isOn: $window.enabled)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Place \(window.appName)")
                AppIcon(bundleID: window.bundleID)
                VStack(alignment: .leading, spacing: 0) {
                    Text(window.appName).font(Design.Typeface.body).lineLimit(1)
                    Text(subtitle).font(Design.Typeface.label).foregroundStyle(SettingsPalette.secondaryText).lineLimit(1)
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
        .opacity(window.enabled ? 1 : 0.6)
    }

    private var subtitle: String {
        let title = window.title.isEmpty ? String(localized: "untitled") : "“\(window.title)”"
        if let slot = window.snapSlot { return "\(title) · \(Self.slotLabel(slot))" }
        return "\(title) · \(Int(window.frame.width))×\(Int(window.frame.height))"
    }

    static func slotLabel(_ slot: String) -> String {
        SnapAction(rawValue: slot).map { loc($0.title) } ?? slot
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
                DetailHeading("Apps to launch")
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
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach($apps) { $app in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        AppIcon(bundleID: app.bundleID)
                        Text(app.name).font(Design.Typeface.body)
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
                DetailHeading("Rules")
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
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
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
            Text(rule.wrappedValue.appName).font(Design.Typeface.body).lineLimit(1)
        }
        Picker("Monitor", selection: rule.displayUUID) {
            ForEach(displays) { Text($0.descriptor.displayName).tag($0.descriptor.uuid) }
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
            Text("Save Current Setup").font(Design.Typeface.title)
            TextField("Name (Home, Work…)", text: $name)
                .textFieldStyle(.roundedBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsGroup("Monitors") { SettingsCard {
                        VStack(alignment: .leading, spacing: 4) {
                            EnvironmentMonitorDiagram(displays: allDisplays, highlighted: includedDisplays)
                                .frame(height: 70)
                            ForEach(allDisplays) { display in
                                Toggle(isOn: displayBinding(display.uuid)) { Text(verbatim: "\(display.displayName) — \(display.resolutionLabel)") }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } }
                    SettingsGroup("Include") { SettingsCard {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Window positions", isOn: $options.includeWindows)
                            Toggle("Space names, icons, colours and notes", isOn: $options.includeMetadata)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } }
                    if options.includeWindows && !allApps.isEmpty {
                        SettingsGroup("Apps") { SettingsCard {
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
                        } }
                    }
                    if let preview {
                        SettingsGroup("Preview") { SettingsCard {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(preview.displays) { display in
                                    Text(verbatim: "\(display.descriptor.displayName): \(String(localized: "\(display.spaces.count) Spaces")), \(String(localized: "\(display.windowCount) windows"))")
                                        .font(Design.Typeface.body)
                                    ForEach(display.spaces.filter { !$0.windows.isEmpty }) { space in
                                        HStack(alignment: .top, spacing: 8) {
                                            SpaceLayoutDiagram(display: display.descriptor, windows: space.windows)
                                                .frame(width: 72, height: 44)
                                            Text(verbatim: "\(space.name ?? String(localized: "Desktop \(space.position)")): " + space.windows.map(\.appName).joined(separator: ", "))
                                                .font(Design.Typeface.label)
                                                .foregroundStyle(SettingsPalette.secondaryText)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } }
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
        SettingsCard {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: icon(item.outcome))
                                .foregroundStyle(color(item.outcome))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: "\(item.appName)\(item.title.isEmpty ? "" : " — \(item.title)")")
                                    .font(Design.Typeface.label)
                                    .lineLimit(1)
                                Text(verbatim: "\(item.spaceLabel) · \(item.outcome.label)")
                                    .font(Design.Typeface.label)
                                    .foregroundStyle(SettingsPalette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 4)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last apply: \(report.name) (\(Self.triggerLabel(report.trigger)))").font(Design.Typeface.emphasis)
                    Text(report.summary)
                        .font(Design.Typeface.label)
                        .foregroundStyle(report.error == nil ? SettingsPalette.secondaryText : SettingsPalette.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The apply trigger's reason is an identifier ("menu", "displays changed"); this is its name.
    static func triggerLabel(_ reason: String) -> String {
        switch reason {
        case "menu": return String(localized: "from the menu")
        case "settings": return String(localized: "from Settings")
        case "url": return String(localized: "from a link")
        case "notification": return String(localized: "from a notification")
        case "suggestion": return String(localized: "suggested")
        case "launch": return String(localized: "at launch")
        case "displays changed": return String(localized: "monitors changed")
        case "woke up": return String(localized: "after waking")
        default: return reason
        }
    }

    private func icon(_ outcome: PlacementOutcome) -> String {
        if outcome.isSuccess { return "checkmark.circle.fill" }
        if outcome.isPending { return "clock" }
        return "minus.circle"
    }

    private func color(_ outcome: PlacementOutcome) -> Color {
        if outcome.isSuccess { return SettingsPalette.green }
        if outcome.isPending { return SettingsPalette.orange }
        return SettingsPalette.secondaryText
    }
}
