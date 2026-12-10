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

    private var tint: Color {
        done ? Color(red: 0.36, green: 0.78, blue: 0.52) : Color(red: 0.95, green: 0.67, blue: 0.30)
    }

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
                    .foregroundStyle(.primary.opacity(0.60))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            if !done {
                SoftButton(title: actionTitle, action: action)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

/// The window that explains, in order, why a shortcut might not answer yet.
struct SetupView: View {
    @ObservedObject private var permissions = Permissions.shared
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
        }
        .padding(20)
        .frame(width: 470, alignment: .leading)
        // Intrinsic height: the panel is sized from the content, never the other way round,
        // so the action buttons can never be clipped by a guessed window height.
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelSurface())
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
                    .foregroundStyle(.primary.opacity(0.58))
            }

            Spacer()

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.primary.opacity(0.55))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close setup")
        }
    }

    private var conflictRow: some View {
        let tint = Color(red: 0.95, green: 0.67, blue: 0.30)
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
                    .foregroundStyle(.primary.opacity(0.60))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            SoftButton(title: "Quit", action: permissions.quitConflicts)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.07 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var tryBlock: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to try it")
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.82))
                Text("⌃⌥1–0 jump straight to a Space, ⌃⌥Tab shows them all, and ⌥Tab switches windows.")
                    .font(Design.Typeface.caption)
                    .foregroundStyle(.primary.opacity(0.52))
            }
            Spacer(minLength: 10)
            SoftButton(title: "Open Overview", prominent: true, action: openOverview)
            if !(permissions.accessibility && permissions.screenRecording) {
                SoftButton(title: "Grant Everything", prominent: true) {
                    PermissionAudit.shared.requestEverything()
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.035 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}
