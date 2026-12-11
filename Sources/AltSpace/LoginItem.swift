// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ServiceManagement

/// "Open at login" through SMAppService, the supported way since macOS 13.
enum LoginItem {
    enum Status: String {
        case enabled, disabled, requiresApproval, notFound, unsupported

        /// English; shown in Settings as a capability's proof, through `loc(_:)`.
        var description: String {
            switch self {
            case .enabled: return "enabled"
            case .disabled: return "disabled"
            case .requiresApproval: return "needs approval in System Settings"
            case .notFound: return "not registered"
            case .unsupported: return "not available in this build"
            }
        }
    }

    static var status: Status {
        // Sample renders (`--render-screenshots`) never report this Mac's login items.
        if SpacesModel.sampleMode { return .enabled }
        guard #available(macOS 13.0, *) else { return .unsupported }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        case .notRegistered: return .disabled
        @unknown default: return .disabled
        }
    }

    @discardableResult
    static func toggle() -> Status {
        guard #available(macOS 13.0, *) else { return .unsupported }
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            default:
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("AltSpace: login item change failed: \(error.localizedDescription)")
        }
        return status
    }
}
