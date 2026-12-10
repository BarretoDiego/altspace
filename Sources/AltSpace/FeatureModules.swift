// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Carbon.HIToolbox

/// Every user-facing feature AltSpace ships, each one switchable on its own.
///
/// A module that is off registers none of its global shortcuts and does not react to the
/// native Mission Control / App Exposé replacement. Deep links (`altspace://…`) and menu items
/// still work where the command can act without the module (navigation, panels); a link to an
/// action that only exists inside a module says why it refused instead of failing silently
/// (`CommandRouter.snapProblem`).
///
/// Modules that already had their own flag keep it as the source of truth (Snap, Drag,
/// native takeover, Space animation), so the Modules page and the module's own settings can
/// never disagree. Two switches must never be able to fight over one behaviour: the takeover
/// module is the only owner of "AltSpace owns the native Mission Control"
/// (`MissionControlOverlay.replaceNative` reads it, it does not store a second key).
enum FeatureModule: String, CaseIterable, Identifiable {
    case overview, quickSwitch, missionControl, launchpad, switcher, expose, spaceShortcuts, transition, takeover, snap, drag, environments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "Spaces overview")
        case .quickSwitch: return String(localized: "Quick switch")
        case .missionControl: return String(localized: "Spaces and windows (Mission Control)")
        case .launchpad: return "Launchpad"
        case .switcher: return String(localized: "App and window switcher")
        case .expose: return "Exposé"
        case .spaceShortcuts: return String(localized: "Space shortcuts")
        case .transition: return String(localized: "Animated Space changes")
        case .takeover: return String(localized: "Disable native Mission Control")
        case .snap: return "Snap"
        case .drag: return String(localized: "Drag to move and resize")
        case .environments: return String(localized: "Environments")
        }
    }

    var detail: String {
        switch self {
        case .overview: return String(localized: "Every Space on every monitor, with windows you can drag between them. Replaces Mission Control.")
        case .quickSwitch: return String(localized: "Type a Space's name to jump to it.")
        case .missionControl: return String(localized: "Every Space on top and the windows of the Space you pick, with drag between them.")
        case .launchpad: return String(localized: "Every installed app in a grid, with folders, ordering and search.")
        case .switcher: return String(localized: "Replaces ⌘Tab and ⌥Tab with app and window switching across Spaces.")
        case .expose: return String(localized: "This app's windows, this Space's windows or every window, laid out to pick from. Replaces App Exposé.")
        case .spaceShortcuts: return String(localized: "Next, previous, back, jump to Space 1–10 and send the front window there.")
        case .transition: return String(localized: "Scroll through the Spaces to the one you picked instead of the hard cut.")
        case .takeover: return String(localized: "Apple's Mission Control and App Exposé are replaced by AltSpace's whenever they open, and the triggers below are turned off in macOS. Everything is restored exactly when AltSpace quits. With the overview or Exposé module off, that one stays Apple's.")
        case .snap: return String(localized: "Shortcuts and screen-edge snapping, with a footprint showing where the window lands.")
        case .drag: return String(localized: "Hold modifiers to move or resize the window under the pointer.")
        case .environments: return String(localized: "Recognize the connected monitors and apply that setup's Spaces and window layout automatically.")
        }
    }

    /// `ShortcutStore` ids this module owns. Ids not listed here always register.
    func owns(shortcutID id: String) -> Bool {
        switch self {
        case .overview: return ["overviewControl", "overview", "overviewO", "missionControlF3", "missionControlUp"].contains(id)
        case .quickSwitch: return id == "quickSwitch"
        case .missionControl: return id == "missionControlSurface"
        case .launchpad: return id == "launchpad" || id == "launchpadKey"
        case .switcher: return ["switcher", "switcherReverse", "switcherCommand", "switcherCommandReverse", "switcherSameApp", "findWindow"].contains(id)
        case .expose: return ["appExpose", "exposeSpace", "exposeAll"].contains(id)
        case .spaceShortcuts:
            return ["spaceNext", "spacePrevious", "spaceBack"].contains(id) || id.hasPrefix("jump") || id.hasPrefix("send")
        case .transition, .takeover, .snap, .drag, .environments: return false
        }
    }

    var isEnabled: Bool {
        switch self {
        case .transition: return Preferences.animateSpaceSwitch
        case .takeover: return NativeTakeover.isEnabled
        case .snap: return WindowModules.shared.snapEnabled
        case .drag: return WindowModules.shared.dragEnabled
        case .missionControl:
            // Off until the desk renders its windows reliably: an overlay that opens empty is
            // worse than no overlay. Turning it on in Modules is enough to try it.
            return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? false
        default: return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        switch self {
        case .transition:
            Preferences.animateSpaceSwitch = on
        case .takeover:
            // Writes the one takeover key, applies/undoes it and re-registers the shortcuts.
            NativeTakeover.setMaster(on)
            return
        case .overview, .expose:
            UserDefaults.standard.set(on, forKey: defaultsKey)
            // ⌃↑/⌃↓ and the corners are only taken from the system while a module consumes
            // them; re-run the takeover so switching the consumer off gives them back. Dock
            // restarts are coalesced there (~1 s), so flipping both modules restarts it once.
            NativeTakeover.takeOver()
        case .snap:
            WindowModules.shared.setSnap(on)
            // macOS's edge tiling is only taken (takeover area `windowTiling`) while Snap is on.
            NativeTakeover.takeOver()
        case .drag:
            WindowModules.shared.setDrag(on)
        case .environments:
            UserDefaults.standard.set(on, forKey: defaultsKey)
            if on { EnvironmentManager.shared.start() } else { EnvironmentManager.shared.stop() }
        default:
            UserDefaults.standard.set(on, forKey: defaultsKey)
        }
        FeatureModules.onChange?()
    }

    private var defaultsKey: String { "modules.\(rawValue).enabled" }
}

enum FeatureModules {
    /// Set by the app delegate: re-registers shortcuts when a module is switched.
    static var onChange: (() -> Void)?

    /// False when the module that owns this shortcut is switched off — and, for the two
    /// Mission Control triggers, when AltSpace will not act on the key. A trigger that would be
    /// swallowed without opening anything has to stay with the system. The takeover's areas are
    /// not consulted here: they only decide whether macOS's own trigger is off. While macOS still
    /// answers ⌃↑/⌃↓ (area off, kept by the person) the key is left to it (`NativeKeys.mayClaim`,
    /// main.swift) and the Mission Control it opens is replaced (`MissionControlOverlay`).
    static func allows(shortcutID id: String) -> Bool {
        guard let module = FeatureModule.allCases.first(where: { $0.owns(shortcutID: id) }) else { return true }
        if !module.isEnabled {
            diagnosed(id, "module \(module.rawValue) is off")
            return false
        }
        switch id {
        case "appExpose" where isSystemAppExposeKey(id):
            // ⌃↓ is the system's App Exposé key: only swallowed while ours replaces it.
            let allowed = MissionControlOverlay.ownsNativeAppExpose
            if !allowed { diagnosed(id, "the takeover is off, so ⌃↓ belongs to the system") }
            return allowed
        case "missionControlF3", "missionControlUp":
            // Same condition the replacement itself uses, so registration and behaviour agree.
            let allowed = MissionControlOverlay.ownsNativeMissionControl
            if !allowed {
                diagnosed(id, MissionControlOverlay.replaceNative
                          ? "overview module is off"
                          : "the takeover is off, so the key belongs to the system")
            }
            return allowed
        case "launchpadKey":
            // The Launchpad key opens macOS's Apps panel: only ours while the takeover is on.
            let allowed = MissionControlOverlay.ownsNativeLaunchpad
            if !allowed { diagnosed(id, "the takeover is off, so the Launchpad key belongs to the system") }
            return allowed
        default:
            return true
        }
    }

    /// The App Exposé binding still sits on macOS's own ⌃↓ (a rebind to anything else is the
    /// person's own key and always registers).
    private static func isSystemAppExposeKey(_ id: String) -> Bool {
        guard let shortcut = ShortcutStore.shared.items.first(where: { $0.id == id }) else { return false }
        return shortcut.keyCode == 125 && shortcut.carbonFlags == UInt32(controlKey)
    }

    /// `ALTSPACE_LOG_SHORTCUTS=1` explains why a shortcut was not registered (support/`--doctor`).
    private static func diagnosed(_ id: String, _ reason: String) {
        guard ProcessInfo.processInfo.environment["ALTSPACE_LOG_SHORTCUTS"] == "1" else { return }
        HotkeyLog.write("shortcut \(id): not registered — \(reason)")
        FileHandle.standardError.write(Data("shortcut \(id): not registered — \(reason)\n".utf8))
    }
}
