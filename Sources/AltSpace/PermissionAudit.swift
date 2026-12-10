// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// Checks each macOS capability that matters to AltSpace — and then proves it works,
/// because a TCC switch can read as granted while the window server still refuses.
/// Also pins the app's signing identity, which is what makes a grant survive a relaunch.
///
/// `title`, `detail` and `proof` stay in English here (the `--permission-audit` output prints
/// them); Settings and the setup guide show them through `loc(_:)`.
struct Capability: Identifiable {
    enum Level: String { case granted = "granted", missing = "missing", unknown = "unknown" }
    let id: String
    let title: String
    let detail: String
    let level: Level
    let proof: String
}

final class PermissionAudit {
    static let shared = PermissionAudit()
    private init() {}

    /// The audit is called from view bodies, so it must never block. Probes are cheap and
    /// cached for a second; the AppleScript probe is opt-in because it can open a TCC sheet
    /// and freeze the main thread while it waits for a human.
    private var cache: (results: [Capability], at: Date)?
    private let cacheTTL: TimeInterval = 1.0

    // MARK: - Bundle identity

    /// The code-signing requirement is what macOS keys a grant to. If it changes on every
    /// build (ad-hoc signing), the user has to grant everything again after each build.
    /// Read once per process: the signature cannot change under a running binary, and
    /// `codesign` is a subprocess (health.json used to spawn it every 10 s).
    static let designatedRequirement: String = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-d", "-r-", Bundle.main.bundlePath]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        do { try process.run() } catch { return "unknown" }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.replacingOccurrences(of: "\n", with: " ")
    }()

    /// A certificate-based requirement survives rebuilds; an ad-hoc one is pinned to the cdhash
    /// and therefore resets every TCC grant on the next build.
    static var isAdHoc: Bool {
        !designatedRequirement.contains("certificate leaf")
    }

    // MARK: - Probes

    func audit(includeAutomation: Bool = false) -> [Capability] {
        if !includeAutomation, let cache, Date().timeIntervalSince(cache.at) < cacheTTL {
            return cache.results
        }
        var results = [accessibility(), screenRecording(), launchAtLogin()]
        if includeAutomation { results.append(automation()) }
        if !includeAutomation { cache = (results, Date()) }
        return results
    }

    /// Runs the AppleScript probe. Never call this from a view body.
    func auditIncludingAutomation() -> [Capability] {
        audit(includeAutomation: true)
    }

    private func accessibility() -> Capability {
        let trusted = AXIsProcessTrusted()
        var proof = trusted ? "AXIsProcessTrusted: yes" : "AXIsProcessTrusted: no"
        if trusted {
            // A real read of another process's windows: the flag alone can lie after a rebuild.
            let finder = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
            if let pid = finder?.processIdentifier {
                let app = AXUIElementCreateApplication(pid)
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
                proof += result == .success ? " · window read ok" : " · window read failed (\(result.rawValue))"
            }
        }
        return Capability(id: "accessibility", title: "Accessibility",
                          detail: "Global shortcuts that the system owns (⌥Tab, ⌘Tab, ⌥⇧Tab) and, later, moving windows.",
                          level: trusted ? .granted : .missing, proof: proof)
    }

    private func screenRecording() -> Capability {
        let preflight = CGPreflightScreenCaptureAccess()
        // The functional probe is the truth: preflight can lag a grant by a launch.
        var works = false
        // Any real window will do: the front one is nil when our own accessory app is in front.
        let candidate = CGS.shared.frontWindow()?.id ?? SpacesModel.shared.windows.first?.id
        if let candidate, let image = CGS.shared.captureLegacy(windowID: candidate) {
            works = image.width > 8
        }
        let level: Capability.Level = works ? .granted : (preflight ? .unknown : .missing)
        return Capability(id: "screen", title: "Screen Recording",
                          detail: "Live previews of the windows on each Space. Without it cards show app icons.",
                          level: level,
                          proof: "preflight: \(preflight) · capture: \(works)")
    }

    private func automation() -> Capability {
        // Only used by automations ("when I enter this Space, run this Shortcut / open this link").
        // Off the main thread on purpose: an unanswered TCC sheet would otherwise freeze the app.
        guard Thread.isMainThread == false else {
            return Capability(id: "automation", title: "Automation",
                              detail: "Runs Shortcuts and scripts when you enter a Space. Asked only when you enable one.",
                              level: .unknown, proof: "checked on demand")
        }
        let script = "tell application \"System Events\" to count processes"
        var error: NSDictionary?
        let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
        let ok = error == nil && result != nil
        return Capability(id: "automation", title: "Automation",
                          detail: "Runs Shortcuts and scripts when you enter a Space. Asked only when you enable one.",
                          level: ok ? .granted : .unknown,
                          proof: ok ? "System Events reachable" : "not granted yet (asked on first automation)")
    }

    private func launchAtLogin() -> Capability {
        let status = LoginItem.status
        return Capability(id: "login", title: "Open at login",
                          detail: "Keeps the menu bar item and the shortcuts available after a restart.",
                          level: status == .enabled ? .granted : .unknown,
                          proof: status.description)
    }

    // MARK: - Requests

    /// Ask for everything that needs asking, in the order macOS expects.
    func requestEverything() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            _ = CGRequestScreenCaptureAccess()
        }
    }

    func openSettings(for id: String) {
        let anchor: String
        switch id {
        case "accessibility": anchor = "Privacy_Accessibility"
        case "screen": anchor = "Privacy_ScreenCapture"
        case "automation": anchor = "Privacy_Automation"
        default: anchor = "Privacy"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}
