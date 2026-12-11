// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import Sparkle

// MARK: - Auto-update
//
// A thin wrapper around Sparkle 2 (MIT; see CREDITS.md). Release builds made by build.sh carry
// `SUFeedURL` (the appcast on GitHub Pages) and `SUPublicEDKey` (the EdDSA key every update archive
// must be signed with) in Info.plist; the release workflow publishes the signed archive and the
// appcast. See docs/RELEASING.md.
//
// The updater is inert, with no UI and no network, unless all of these hold, so `swift run`, debug
// builds, self-tests and local builds without a signing key keep working exactly as before:
//   - the process runs from an `.app` bundle and is not a debug build;
//   - Info.plist has both `SUFeedURL` and `SUPublicEDKey`;
//   - no self-test / companion argument, and `ALTSPACE_DISABLE_UPDATER` is not set.
//
// AltSpace is a menu-bar (accessory) app, so it adopts Sparkle's "gentle reminders": a scheduled
// check never steals focus; it shows the update alert behind other windows and publishes
// `availableUpdateVersion`, which the menu can badge until the person looks at it.

@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    /// Why the updater is off, or `nil` when it runs. Shown in Settings › About › Updates.
    enum InertReason: Equatable {
        case debugBuild, notBundled, notConfigured, disabled
    }

    /// True while a "Check for Updates…" makes sense (bind menu items and buttons to it).
    @Published private(set) var canCheckForUpdates = false
    /// A version found by a scheduled check the person has not looked at yet (for a menu badge).
    @Published private(set) var availableUpdateVersion: String?
    @Published private(set) var inertReason: InertReason?

    private var controller: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    private override init() {
        super.init()
    }

    /// Whether Sparkle runs in this process.
    var isActive: Bool { controller != nil }

    /// "0.2.0 (14)", or "dev" for a build outside a bundle.
    var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        guard let build = info?["CFBundleVersion"] as? String, build != short else { return short }
        return "\(short) (\(build))"
    }

    /// Starts Sparkle once, at launch (`applicationDidFinishLaunching`). Safe to call again or
    /// from a build where updates are off: it then only records why.
    func start() {
        guard !started else { return }
        started = true
        if let reason = Self.inertReason() {
            inertReason = reason
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false,
                                                      updaterDelegate: nil,
                                                      userDriverDelegate: self)
        do {
            try controller.updater.start()
        } catch {
            // A broken configuration must never take the app down; report it like an off switch.
            HotkeyLog.write("updater: not started: \(error.localizedDescription)")
            inertReason = .notConfigured
            return
        }
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
            .store(in: &cancellables)
        // The settings toggles read these through computed properties; republish on change.
        Publishers.Merge3(
            updater.publisher(for: \.automaticallyChecksForUpdates).map { _ in () },
            updater.publisher(for: \.automaticallyDownloadsUpdates).map { _ in () },
            updater.publisher(for: \.allowsAutomaticUpdates).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// "Check for Updates…": always shows Sparkle's window with the result.
    func checkForUpdates() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        // An accessory app is not frontmost when its menu is used; bring the alert forward.
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    /// Daily background checks. Persisted by Sparkle in AltSpace's own defaults.
    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            guard let updater = controller?.updater else { return }
            objectWillChange.send()
            updater.automaticallyChecksForUpdates = newValue
        }
    }

    /// Download in the background and install on quit. Only offered while `allowsAutomaticUpdates`.
    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set {
            guard let updater = controller?.updater else { return }
            objectWillChange.send()
            updater.automaticallyDownloadsUpdates = newValue
        }
    }

    /// Whether the automatic download option can be turned on (needs automatic checks).
    var allowsAutomaticUpdates: Bool {
        controller?.updater.allowsAutomaticUpdates ?? false
    }

    /// When the last check ran, if ever.
    var lastUpdateCheckDate: Date? {
        controller?.updater.lastUpdateCheckDate
    }

    // MARK: - When to stay inert

    private static func inertReason(arguments: [String] = CommandLine.arguments,
                                    environment: [String: String] = ProcessInfo.processInfo.environment,
                                    bundle: Bundle = .main) -> InertReason? {
        #if DEBUG
        return .debugBuild
        #else
        if environment["ALTSPACE_DISABLE_UPDATER"].map({ !$0.isEmpty && $0 != "0" }) == true
            || SingleInstance.isCompanionMode(arguments) {
            return .disabled
        }
        guard bundle.bundleURL.pathExtension == "app" else { return .notBundled }
        let feed = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String) ?? ""
        let key = (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
        guard URL(string: feed)?.scheme == "https",
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .notConfigured }
        return nil
        #endif
    }
}

// MARK: - Gentle reminders (accessory app)

extension AppUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Let Sparkle show scheduled updates itself. Without immediate focus it shows the alert
    /// behind other apps instead of interrupting; the menu badge is the reminder.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool) -> Bool {
        true
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        let version = update.displayVersionString
        Task { @MainActor in AppUpdater.shared.availableUpdateVersion = version }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Task { @MainActor in AppUpdater.shared.availableUpdateVersion = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor in AppUpdater.shared.availableUpdateVersion = nil }
    }
}
