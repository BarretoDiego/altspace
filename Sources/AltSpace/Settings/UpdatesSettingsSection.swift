// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings › About › Updates: the running version, a manual check and the automatic options.
/// Self-contained: drop `UpdatesSettingsSection()` into a page's VStack.
struct UpdatesSettingsSection: View {
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        SettingsGroup("Updates") {
            SettingsCard {
                VStack(spacing: 12) {
                    SettingsRow("AltSpace \(updater.currentVersion)", detail: statusDetail) { // l10n-ignore: product name and version
                        SoftButton(title: "Check for Updates…") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                    }
                    SettingsDivider()
                    SettingsToggleRow("Automatically check for updates",
                                      detail: "Looks for a new version once a day. Nothing else is sent.",
                                      isOn: Binding(get: { updater.automaticallyChecksForUpdates },
                                                    set: { updater.automaticallyChecksForUpdates = $0 }))
                        .disabled(!updater.isActive)
                    SettingsDivider()
                    SettingsToggleRow("Automatically download and install",
                                      detail: "Downloads updates in the background and installs them when AltSpace quits.",
                                      isOn: Binding(get: { updater.automaticallyDownloadsUpdates },
                                                    set: { updater.automaticallyDownloadsUpdates = $0 }))
                        .disabled(!updater.isActive || !updater.allowsAutomaticUpdates)
                }
            }
        }
    }

    private var statusDetail: String {
        switch updater.inertReason {
        case .debugBuild, .notBundled:
            return "Updates are off in development builds."
        case .notConfigured:
            return "This build has no update feed. Download new versions from the website."
        case .disabled:
            return "Updates are turned off for this run."
        case nil:
            if let version = updater.availableUpdateVersion {
                return String(localized: "Version \(version) is available.")
            }
            if let date = updater.lastUpdateCheckDate {
                let when = date.formatted(.relative(presentation: .named))
                return String(localized: "Last checked \(when).")
            }
            return "Updates come from the AltSpace releases on GitHub."
        }
    }
}
