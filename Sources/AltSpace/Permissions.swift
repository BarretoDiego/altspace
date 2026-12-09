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

    /// Apps that install their own shortcuts over ours. Two event taps cannot share ⌥Tab.
    static func conflictingApps() -> [NSRunningApplication] {
        let names = ["Spacepal", "AltTab"]
        return NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
            let name = app.localizedName ?? ""
            let bundle = app.bundleIdentifier ?? ""
            return names.contains { name.localizedCaseInsensitiveContains($0) || bundle.localizedCaseInsensitiveContains($0) }
        }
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
