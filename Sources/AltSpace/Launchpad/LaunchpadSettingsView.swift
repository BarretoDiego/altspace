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
