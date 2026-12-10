// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import ApplicationServices

/// Permissions and the apps that fight over the same shortcuts, polled while a setup
/// window is open so the checkmarks flip the moment the person flips the switch.
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false
    @Published private(set) var conflicts: [NSRunningApplication] = []

    private var timer: Timer?

    private init() { refresh() }

    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        screenRecording = CGPreflightScreenCaptureAccess()
        conflicts = Self.conflictingApps()
    }

    /// Apps that install their own shortcuts over ours: two event taps cannot share ⌥Tab, and a
    /// Carbon combination registered first by another app is refused to us. Window managers
    /// only count while the AltSpace module that replaces them is on.
    static func conflictingApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
            return conflictReason(for: app) != nil
        }
    }

    /// Why `app` fights AltSpace for its shortcuts, or nil when it does not.
    static func conflictReason(for app: NSRunningApplication) -> String? {
        let name = app.localizedName ?? ""
        let bundle = app.bundleIdentifier ?? ""
        func matches(_ names: [String], _ bundles: [String]) -> Bool {
            names.contains { name.localizedCaseInsensitiveContains($0) }
                || bundles.contains { bundle.caseInsensitiveCompare($0) == .orderedSame }
        }
        if matches(["Spacepal"], []) { return String(localized: "Spaces shortcuts and overview") }
        if matches(["AltTab"], ["com.lwouis.alt-tab-macos"]) { return String(localized: "⌥Tab / ⌘Tab switcher") }
        if matches(["BetterTouchTool"], ["com.hegenberg.BetterTouchTool"]) { return String(localized: "global shortcuts and gestures") }
        if WindowModules.shared.snapEnabled,
           matches(["Rectangle"], ["com.knollsoft.Rectangle", "com.knollsoft.Hookshot"]) {
            return String(localized: "Snap shortcuts (⌃⌥ arrows, halves, thirds)")
        }
        if WindowModules.shared.dragEnabled,
           matches(["Swift Shift"], ["com.pablopunk.Swift-Shift"]) {
            return String(localized: "drag to move and resize")
        }
        return nil
    }

    func quitConflicts() {
        for app in conflicts { app.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.refresh() }
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private func open(_ url: String) {
        guard let url = URL(string: url) else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Accessibility can be revoked (and granted again) while AltSpace runs. A tap of an untrusted
/// process stays "installed" and dead, and the takeover would keep ⌃↑/⌃↓ off with nothing of ours
/// able to answer. This polls the grant and tells the app delegate when it really changes, so it
/// can stand everything down (taps, takeover) and bring it back. Main thread.
final class AccessibilityWatch {
    static let shared = AccessibilityWatch()

    /// The confirmed state. The takeover and the native replacement read it: without the
    /// permission AltSpace gives every native key back.
    private(set) var isTrusted: Bool
    /// Called on main when `isTrusted` flips.
    var onChange: ((Bool) -> Void)?

    private var misses = 0
    private var timer: Timer?

    private init() { isTrusted = AXIsProcessTrusted() }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        let step = Self.next(trusted: isTrusted, misses: misses, reading: AXIsProcessTrusted())
        misses = step.misses
        guard step.trusted != isTrusted else { return }
        isTrusted = step.trusted
        onChange?(step.trusted)
    }

    /// Pure transition. A grant counts at once; a loss only after two readings in a row, so one
    /// odd answer never restarts the Dock and drops every tap.
    static func next(trusted: Bool, misses: Int, reading: Bool) -> (trusted: Bool, misses: Int) {
        if reading { return (true, 0) }
        guard trusted else { return (false, 0) }
        return misses + 1 >= 2 ? (false, 0) : (true, misses + 1)
    }
}
