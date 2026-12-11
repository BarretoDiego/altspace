// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Settings → Launchpad. Lives inside the Settings window's shared ScrollView, with the same cards,
/// groups and rows as the other pages. Every control writes through `LaunchpadModel`, the same
/// object the open Launchpad reads, so a change shows up on the next open (or immediately, for
/// whatever is on screen).
struct LaunchpadSettingsView: View {
    @ObservedObject private var model: LaunchpadModel
    @State private var confirmingReset = false
    @State private var showsHiddenList = false

    init(model: LaunchpadModel = LaunchpadSurface.shared.model) {
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Grid") {
                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsRow("Density",
                                    detail: "Automatic sizes icons to the screen. Compact fits more apps per page; Comfortable shows bigger icons.") {
                            Picker("Density", selection: Binding(
                                get: { model.density },
                                set: { model.setDensity($0) }
                            )) {
                                ForEach(LaunchpadDensity.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160)
                        }
                        SettingsDivider()
                        SettingsToggleRow(
                            "Show background apps",
                            detail: "Include menu-bar helpers and background services (apps that set LSUIElement or LSBackgroundOnly).",
                            isOn: Binding(get: { model.showsAgents }, set: { model.setShowsAgents($0) }))
                    }
                }
            }

            SettingsGroup("Arrangement") {
                SettingsCard {
                    VStack(spacing: 12) {
                        SettingsRow("Arrange by",
                                    detail: "Manual keeps your order and folders. Name, Category and My Groups show sections with headers; apps in folders are listed one by one there, and the folders come back in Manual.") {
                            Picker("Arrange by", selection: Binding(
                                get: { model.arrangement },
                                set: { model.setArrangement($0) }
                            )) {
                                ForEach(LaunchpadArrangement.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 180)
                        }
                        SettingsDivider()
                        SettingsRow("Layout",
                                    detail: "Pages turn sideways like the classic Launchpad. Scroll is one vertical list with a section index on the side.") {
                            Picker("Layout", selection: Binding(
                                get: { model.layoutStyle },
                                set: { model.setLayoutStyle($0) }
                            )) {
                                ForEach(LaunchpadLayoutStyle.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 180)
                        }
                    }
                }
            }

            SettingsGroup("My groups") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        groupsSummary
                        if !model.groups.isEmpty {
                            SettingsDivider()
                            groupList
                        }
                    }
                }
            }

            SettingsGroup("Hidden apps") {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        hiddenSummary
                        if showsHiddenList, !model.hiddenApps.isEmpty {
                            SettingsDivider()
                            hiddenList
                        }
                    }
                }
            }

            SettingsGroup("Layout") {
                SettingsCard {
                    SettingsRow("Reset layout",
                                detail: "Removes every folder and sorts all apps alphabetically. Hidden apps stay hidden.") {
                        Button("Reset Layout…", role: .destructive) { confirmingReset = true }
                    }
                }
            }
        }
        .onAppear { model.refreshCatalog() }
        .confirmationDialog("Reset the Launchpad layout?", isPresented: $confirmingReset) {
            Button("Reset Layout", role: .destructive) { model.resetLayout() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All folders are removed and every app is sorted alphabetically. This cannot be undone.")
        }
    }

    // MARK: My groups

    private var groupsSummary: some View {
        let count = model.groups.count
        return SettingsRow(count == 0 ? String(localized: "No groups yet") : String(localized: "\(count) groups"),
                           detail: "Used by Arrange by › My Groups. In the Launchpad, right-click an app and choose Move to Group, or drag it onto a group. Apps in no group are listed under Ungrouped.") {
            Button("New Group") {
                withAnimation(.easeOut(duration: 0.15)) { _ = model.createGroup() }
            }
        }
    }

    private var groupList: some View {
        VStack(spacing: 6) {
            ForEach(model.groups) { group in
                LaunchpadGroupRow(group: group,
                                  isFirst: model.groups.first?.id == group.id,
                                  isLast: model.groups.last?.id == group.id,
                                  model: model)
            }
        }
    }

    // MARK: Hidden apps

    private var hiddenSummary: some View {
        let count = model.hiddenApps.count
        return SettingsRow(count == 0 ? String(localized: "No hidden apps") : String(localized: "\(count) hidden apps"),
                           detail: "Hide an app from its right-click menu in the Launchpad. Hidden apps are left out of pages and search.") {
            if count > 0 {
                HStack(spacing: 8) {
                    Button(showsHiddenList ? String(localized: "Done") : String(localized: "Manage…")) {
                        withAnimation(.easeOut(duration: 0.15)) { showsHiddenList.toggle() }
                    }
                    Button("Show All") { model.unhideAll() }
                }
            }
        }
    }

    private var hiddenList: some View {
        VStack(spacing: 8) {
            ForEach(model.hiddenApps) { app in
                HStack(spacing: 10) {
                    Image(nsImage: LaunchpadIcons.cached(app.bundleID) ?? NSWorkspace.shared.icon(forFile: app.url.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(app.name)
                        .font(Design.Typeface.body)
                        .foregroundStyle(SettingsPalette.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Show") { model.unhide(app.bundleID) }
                        .accessibilityLabel("Show \(app.name)")
                }
            }
        }
    }
}

/// One editable group in Settings: name field, app count, reorder and delete.
private struct LaunchpadGroupRow: View {
    let group: LaunchpadGroup
    let isFirst: Bool
    let isLast: Bool
    let model: LaunchpadModel

    /// Seeded from the group's name and refreshed whenever it changes elsewhere (the
    /// Launchpad's own rename); committed on ↩ and when the field loses focus.
    @State private var draft: String
    @FocusState private var focused: Bool

    init(group: LaunchpadGroup, isFirst: Bool, isLast: Bool, model: LaunchpadModel) {
        self.group = group
        self.isFirst = isFirst
        self.isLast = isLast
        self.model = model
        _draft = State(initialValue: group.name)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.3.group")
                .foregroundStyle(SettingsPalette.secondaryText)
                .frame(width: 20)
                .accessibilityHidden(true)
            TextField("Group name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
                .frame(maxWidth: 240)
            Text(String(localized: "\(group.apps.count) apps"))
                .font(Design.Typeface.label)
                .foregroundStyle(SettingsPalette.secondaryText)
                .monospacedDigit()
            Spacer(minLength: 8)
            Button {
                model.moveGroup(group.id, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(isFirst)
            .help("Move Up")
            .accessibilityLabel("Move Up")
            Button {
                model.moveGroup(group.id, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(isLast)
            .help("Move Down")
            .accessibilityLabel("Move Down")
            Button(role: .destructive) {
                withAnimation(.easeOut(duration: 0.15)) { model.deleteGroup(group.id) }
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete Group")
            .accessibilityLabel("Delete Group")
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: group.name) { _, name in
            if !focused { draft = name }
        }
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            draft = group.name
        } else {
            model.renameGroup(group.id, to: name)
        }
    }
}
