// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// One permission, one clear status, one action. No banners.
struct SetupRow: View {
    let title: String
    let detail: String
    let done: Bool
    let actionTitle: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// The text-safe status colours of the Settings window, in Light and Dark.
    private var tint: Color { done ? SettingsPalette.green : SettingsPalette.orange }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(scheme == .dark ? 0.16 : 0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: done ? "checkmark" : "exclamationmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(loc(title))
                        .font(Design.Typeface.emphasis)
                        .foregroundStyle(.primary)
                    if done {
                        Text("On")
                            .font(.system(size: 9, weight: .semibold))
                            .textCase(.uppercase)
                            .kerning(0.4)
                            .foregroundStyle(tint)
                    }
                }
                Text(loc(detail))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !done {
                SoftButton(title: actionTitle, action: action)
                    .fixedSize()
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .fill(SettingsPalette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(SettingsPalette.cardStroke, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

/// The window that explains, in order, why a shortcut might not answer yet.
///
/// It is app chrome, like Settings: it follows the system's Light/Dark appearance (`SettingsPalette`,
/// native buttons) instead of the dark overlay surface. On its own (first launch, menu bar) it is a
/// floating panel; opened from Settings it is a sheet on the Settings window.
struct SetupView: View {
    enum Presentation { case panel, sheet }

    @ObservedObject private var permissions = Permissions.shared
    var presentation: Presentation = .panel
    let openOverview: () -> Void
    let close: () -> Void

    @State private var appeared = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            VStack(spacing: 10) {
                ForEach(PermissionAudit.shared.audit()) { capability in
                    if capability.id == "login" {
                        SetupRow(title: capability.title,
                                 detail: capability.detail,
                                 done: capability.level == .granted,
                                 actionTitle: capability.level == .granted ? "Turn off" : "Turn on",
                                 action: { _ = LoginItem.toggle(); permissions.refresh() })
                    } else {
                        SetupRow(title: capability.title,
                                 detail: capability.detail,
                                 done: capability.level == .granted,
                                 actionTitle: capability.level == .granted ? "" : "Open Settings",
                                 action: { PermissionAudit.shared.openSettings(for: capability.id) })
                    }
                }

                if !permissions.conflicts.isEmpty {
                    conflictRow
                }
            }

            tryBlock

            if presentation == .sheet {
                HStack {
                    Spacer()
                    Button("Done", action: close)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 500, alignment: .leading)
        // Intrinsic height: the panel is sized from the content, never the other way round,
        // so the action buttons can never be clipped by a guessed window height.
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(SettingsPalette.primaryText)
        .background {
            if presentation == .panel {
                ZStack {
                    VisualEffect(material: .windowBackground, blending: .behindWindow)
                    RoundedRectangle(cornerRadius: Design.panelRadius, style: .continuous)
                        .strokeBorder(SettingsPalette.cardStroke, lineWidth: 1)
                }
                .ignoresSafeArea()
            }
        }
        .environment(\.settingsChrome, true)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.985)
        .animation(.easeOut(duration: 0.2), value: appeared)
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) { appeared = true }
            permissions.startPolling()
        }
        .onDisappear { permissions.stopPolling() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "AltSpace") // l10n-ignore: product name
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Spaces, names and windows in one place.")
                    .font(Design.Typeface.body)
                    .foregroundStyle(SettingsPalette.secondaryText)
            }

            Spacer()

            if presentation == .panel {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(SettingsPalette.secondaryText)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(SettingsPalette.cardFill))
                        .overlay(Circle().strokeBorder(SettingsPalette.cardStroke, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close setup")
            }
        }
    }

    private var conflictRow: some View {
        let tint = SettingsPalette.orange
        let names = permissions.conflicts.map { $0.localizedName ?? String(localized: "Another app") }.joined(separator: ", ")

        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.14)).frame(width: 28, height: 28)
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Shortcuts are already taken")
                    .font(Design.Typeface.emphasis)
                    .foregroundStyle(.primary)
                Text(String(localized: "\(names) claims ⌥Tab and the number combinations first. Quit it to hand them back."))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SoftButton(title: "Quit", action: permissions.quitConflicts)
                .fixedSize()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.10 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: SettingsPalette.cardRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var tryBlock: some View {
        let needsGrant = !(permissions.accessibility && permissions.screenRecording)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to try it")
                    .font(Design.Typeface.emphasis)
                Text("⌃⌥1–0 jump straight to a Space, ⌃⌥Tab shows them all, and ⌥Tab switches windows.")
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if needsGrant {
                    SoftButton(title: "Grant Everything") {
                        PermissionAudit.shared.requestEverything()
                    }
                }
                SoftButton(title: "Open Overview", prominent: true, action: openOverview)
            }
        }
        .padding(12)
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
