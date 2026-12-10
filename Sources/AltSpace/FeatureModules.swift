import Foundation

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
    case overview, quickSwitch, switcher, expose, spaceShortcuts, transition, takeover, snap, drag, environments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Spaces overview"
        case .quickSwitch: return "Quick switch"
        case .switcher: return "App and window switcher"
        case .expose: return "Exposé"
        case .spaceShortcuts: return "Space shortcuts"
        case .transition: return "Animated Space changes"
        case .takeover: return "Disable native Mission Control"
        case .snap: return "Snap (Rectangle)"
        case .drag: return "Drag to move and resize (Swift Shift)"
        case .environments: return "Environments"
        }
    }

    var detail: String {
        switch self {
        case .overview: return "Every Space on every monitor, with windows you can drag between them. Replaces Mission Control."
        case .quickSwitch: return "Type a Space's name to jump to it."
        case .switcher: return "Replaces ⌘Tab and ⌥Tab with app and window switching across Spaces."
        case .expose: return "This app's windows, this Space's windows or every window, laid out to pick from. Replaces App Exposé."
        case .spaceShortcuts: return "Next, previous, back, jump to Space 1–10 and send the front window there."
        case .transition: return "Scroll through the Spaces to the one you picked instead of the hard cut."
        case .takeover: return "Turns off what opens Apple's Mission Control and App Exposé, and restores it exactly when AltSpace quits. While the overview or Exposé module is off, the keys that open it stay with the system."
        case .snap: return "Rectangle's shortcuts and screen-edge snapping, with a footprint showing where the window lands."
        case .drag: return "Hold modifiers to move or resize the window under the pointer."
        case .environments: return "Recognise the connected monitors and apply that setup's Spaces and window layout automatically."
        }
    }

    /// `ShortcutStore` ids this module owns. Ids not listed here always register.
    func owns(shortcutID id: String) -> Bool {
        switch self {
        case .overview: return ["overviewControl", "overview", "overviewO", "missionControlF3", "missionControlUp"].contains(id)
        case .quickSwitch: return id == "quickSwitch"
        case .switcher: return ["switcher", "switcherCommand", "switcherCommandReverse", "switcherSameApp", "findWindow"].contains(id)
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
            // ⌃↑/⌃↓ are only taken from the system while a module actually consumes them;
            // re-run the takeover so switching the consumer off gives the keys back.
            if NativeTakeover.isEnabled { NativeTakeover.takeOver() }
        case .snap:
            WindowModules.shared.setSnap(on)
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
    /// swallowed without opening anything has to stay with the system.
    static func allows(shortcutID id: String) -> Bool {
        guard let module = FeatureModule.allCases.first(where: { $0.owns(shortcutID: id) }) else { return true }
        if !module.isEnabled {
            diagnosed(id, "module \(module.rawValue) is off")
            return false
        }
        switch id {
        case "missionControlF3", "missionControlUp":
            // Same condition the replacement itself uses, so registration and behaviour agree.
            let allowed = MissionControlOverlay.ownsNativeMissionControl
            if !allowed {
                diagnosed(id, MissionControlOverlay.replaceNative
                          ? "overview module is off"
                          : "the takeover is off, so the key belongs to the system")
            }
            return allowed
        default:
            return true
        }
    }

    /// `ALTSPACE_LOG_SHORTCUTS=1` explains why a shortcut was not registered (support/`--doctor`).
    private static func diagnosed(_ id: String, _ reason: String) {
        guard ProcessInfo.processInfo.environment["ALTSPACE_LOG_SHORTCUTS"] == "1" else { return }
        HotkeyLog.write("shortcut \(id): not registered — \(reason)")
        FileHandle.standardError.write(Data("shortcut \(id): not registered — \(reason)\n".utf8))
    }
}
