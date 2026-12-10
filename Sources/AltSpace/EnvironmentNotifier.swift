// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: notification banners ("Apply Casa?", "Update Trabalho?").
//
// Uses the system notification center when the app runs from a bundle. Permission is asked the
// first time a banner is actually needed, never at launch. Without notifications the same
// question still shows in the menu and in Settings (`EnvironmentManager.suggestion`).

import AppKit
import UserNotifications

final class EnvironmentNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = EnvironmentNotifier()

    /// Environment id. Main thread.
    var onApply: ((String) -> Void)?
    /// Environment id, placement id, window id. Main thread.
    var onUpdate: ((String, String, CGWindowID) -> Void)?

    private static let applyCategory = "altspace.environment.apply"
    private static let updateCategory = "altspace.environment.update"
    private var configured = false

    /// `UNUserNotificationCenter` traps outside an app bundle (a `swift run` build).
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func configure() {
        guard Self.isAvailable, !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let apply = UNNotificationAction(identifier: "apply", title: String(localized: "Apply"), options: [])
        let update = UNNotificationAction(identifier: "update", title: String(localized: "Update Environment"), options: [])
        let keep = UNNotificationAction(identifier: "keep", title: String(localized: "Keep As Is"), options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.applyCategory, actions: [apply], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.updateCategory, actions: [update, keep], intentIdentifiers: [], options: []),
        ])
    }

    func askToApply(_ environment: EnvironmentSetup, quality: MatchQuality) {
        let windows = String(localized: "\(environment.windowCount) windows")
        let spaces = String(localized: "\(environment.spaceCount) Spaces")
        post(identifier: "apply-\(environment.id)",
             title: String(localized: "Apply “\(environment.name)”?"),
             body: String(localized: "\(quality.label). \(windows) on \(spaces)."),
             category: Self.applyCategory,
             userInfo: ["environment": environment.id])
    }

    func offerUpdate(_ environment: EnvironmentSetup, placement: WindowPlacement, windowID: CGWindowID) {
        post(identifier: "update-\(environment.id)-\(placement.id)",
             title: String(localized: "Update “\(environment.name)”?"),
             body: placement.title.isEmpty
                ? String(localized: "You moved \(placement.appName). Keep this position in the environment?")
                : String(localized: "You moved \(placement.appName) — \(placement.title). Keep this position in the environment?"),
             category: Self.updateCategory,
             userInfo: ["environment": environment.id, "placement": placement.id, "window": Int(windowID)])
    }

    private func post(identifier: String, title: String, body: String, category: String, userInfo: [String: Any]) {
        guard Self.isAvailable else { return }
        configure()
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            guard granted else {
                EnvironmentPlatform.log("notification not shown (\(error?.localizedDescription ?? "not allowed")); the question stays in the menu")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category
            content.userInfo = userInfo
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let info = content.userInfo
        let action = response.actionIdentifier
        let category = content.categoryIdentifier
        DispatchQueue.main.async { [weak self] in
            guard let self, let environment = info["environment"] as? String else { return }
            let accepted = action == UNNotificationDefaultActionIdentifier || action == "apply" || action == "update"
            guard accepted else {
                if case .update = EnvironmentManager.shared.suggestion?.kind { EnvironmentManager.shared.dismissSuggestion() }
                return
            }
            if category == Self.applyCategory {
                self.onApply?(environment)
            } else if category == Self.updateCategory,
                      let placement = info["placement"] as? String,
                      let window = info["window"] as? Int {
                self.onUpdate?(environment, placement, CGWindowID(window))
            }
        }
        completionHandler()
    }
}
