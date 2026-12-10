// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// Handles `altspace://` links, the same contract the MCP server and Shortcuts use.
/// Every command is safe to fire from a script: unknown or malformed links are ignored.
///
///   altspace://switch/3          altspace://switch/Design
///   altspace://next              altspace://previous        altspace://back
///   altspace://overview          altspace://windows         altspace://quick
///   altspace://rename/3?to=Pesquisa
///   altspace://color/3?to=%235C9EFF
///   altspace://symbol/3?to=paintbrush
///   altspace://note/3?to=Cliente%20A
///   altspace://move-window/3     altspace://move-window/next
///   altspace://move-window/3?pid=123&title=Notes&follow=1   (a given window; follow = end on it)
///   altspace://open-url?url=https%3A%2F%2Fexample.com   (http/https only)
///
/// Any web page can fire a link, so links that destroy or overwrite data —
/// `space/remove/<n>?force=1`, `environment/save|update/…`, `save-layout` — run only with
/// `token=<per-install token>` (AltSpace default `commands.token`, readable by local tools such
/// as the MCP server with `defaults read app.altspace.AltSpace commands.token`) or after the
/// person confirms on screen. Without it a forced removal falls back to the normal, confirmed one.
final class CommandRouter {
    static let shared = CommandRouter()
    private let model = SpacesModel.shared
    private let store = Store.shared

    private init() {}

    /// Per-install secret for the data-changing links. Created at launch.
    static var token: String {
        if let existing = UserDefaults.standard.string(forKey: tokenKey), existing.count >= 32 { return existing }
        let fresh = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(fresh, forKey: tokenKey)
        return fresh
    }
    private static let tokenKey = "commands.token"

    func install() {
        _ = Self.token
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handle(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        DispatchQueue.main.async { self.route(url) }
    }

    func route(_ url: URL) {
        guard url.scheme?.lowercased() == "altspace" else { return }
        let command = url.host?.lowercased() ?? ""
        let argument = url.pathComponents.dropFirst().first?.removingPercentEncoding ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        func value(_ name: String) -> String? {
            query.first { $0.name == name }?.value
        }
        /// A data-changing link: runs with the install token, or after the person agrees.
        func allowed(_ what: String) -> Bool {
            if let token = value("token"), !token.isEmpty, token == Self.token { return true }
            return confirm(what)
        }

        model.refresh()

        switch command {
        case "switch":
            guard let space = resolve(argument) else { return }
            model.switchTo(space)

        case "next":
            model.step(by: 1)

        case "previous":
            model.step(by: -1)

        case "back":
            model.goBack()

        case "overview":
            Panels.shared.toggleOverview()

        case "windows":
            SwitcherController.shared.toggle(.windows)

        case "space":
            // altspace://space/new · altspace://space/remove/<n>[?force=1]
            let parts = url.pathComponents.dropFirst()
            switch argument.lowercased() {
            case "new":
                SpaceLifecycleCommands.createOnDisplayUnderMouse()
            case "remove":
                if let number = parts.dropFirst().first.flatMap({ Int($0) }) {
                    // `force` skips the on-screen confirmation, so only a caller holding the
                    // token may use it; anyone else gets the normal confirmed removal.
                    let tokenOK = value("token").map { !$0.isEmpty && $0 == Self.token } ?? false
                    SpaceLifecycleCommands.remove(number: number, force: value("force") == "1" && tokenOK)
                }
            default: break
            }

        case "expose":
            // altspace://expose[/app|space|all]
            switch argument.lowercased() {
            case "space": ExposeController.shared.toggle(.currentSpace)
            case "all": ExposeController.shared.toggle(.allWindows)
            default: ExposeController.shared.toggle(.application(nil))
            }

        case "environment":
            // altspace://environment/apply|save|update/<name or id>, altspace://environment/evaluate
            let verb = argument.lowercased()
            if verb == "save" || verb == "update" {
                let name = url.pathComponents.dropFirst(2).joined(separator: "/")
                let shown = name.isEmpty ? String(localized: "Environment") : name
                let what = verb == "save"
                    ? String(localized: "save the current windows as a new environment “\(shown)”")
                    : String(localized: "overwrite the environment “\(name)” with the current windows")
                guard allowed(what) else { return }
            }
            _ = EnvironmentLinks.handle(url)

        case "snap-preset":
            // altspace://snap-preset/<id|name> — custom:centered-wide, builtin:leftHalf,
            // centered-wide, "Centered Wide" or a built-in action name (left-half).
            snapPreset(argument)

        case "snap":
            // altspace://snap/<action>: leftHalf, left-half, left, top-right, maximize…
            snap(argument)

        case "quick":
            Panels.shared.toggleQuickSwitch()

        case "setup":
            Panels.shared.showSetup()

        case "launchpad":
            LaunchpadSurface.shared.toggle()

        case "mission-control":
            if MissionControlSurface.shared.isVisible { MissionControlSurface.shared.close() }
            else { MissionControlSurface.shared.show() }

        case "settings":
            SettingsWindow.shared.show(section: argument.isEmpty ? nil : argument)

        case "rename":
            guard let space = resolve(argument), let to = value("to") else { return }
            store.rename(space, to: to)
            model.invalidateState()

        case "color":
            guard let space = resolve(argument), let to = value("to") else { return }
            store.setColor(space, hex: to.isEmpty ? nil : to)
            model.invalidateState()

        case "symbol":
            guard let space = resolve(argument), let to = value("to") else { return }
            store.setSymbol(space, symbol: to.isEmpty ? nil : to)
            model.invalidateState()

        case "note":
            guard let space = resolve(argument), let to = value("to") else { return }
            store.setNote(space, note: to)
            model.invalidateState()

        case "move-window":
            moveWindow(argument, pid: value("pid").flatMap { Int32($0) }, title: value("title"),
                       follow: value("follow") == "1")

        case "save-layout":
            guard allowed(String(localized: "overwrite the saved window layout with the current one")) else { return }
            DisplayLayoutKeeper.shared.saveManual(name: "default")
            DisplayLayoutKeeper.shared.saveNow(reason: "url")

        case "restore-layout":
            DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "url")
            // The keeper works off the main thread; publish the new truth once it settles.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [model] in model.refresh() }

        case "open-url":
            // Web pages only: a link must not be able to launch an app or open a local file.
            guard let raw = value("url"), let target = URL(string: raw),
                  let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  target.host?.isEmpty == false else {
                HotkeyLog.write("open-url refused: only http/https links")
                return
            }
            model.openInNewWindow(target)

        case "focus-window":
            guard let pid = value("pid").flatMap({ Int32($0) }) else { return }
            let title = (value("title") ?? "").lowercased()
            let candidates = model.windows.filter { $0.pid == pid }
            let match = title.isEmpty
                ? candidates.first
                : candidates.first { $0.title.lowercased().contains(title) } ?? candidates.first
            guard let match else { return }
            model.focus(match)
            // `open altspace://…` makes LaunchServices activate this app *after* the command
            // runs, which would leave us frontmost. Re-assert the target a few times while
            // that settles, so the window the person asked for is what they end up seeing.
            for delay in [0.45, 0.9, 1.6] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [model] in
                    CGS.shared.focus(window: match, spaces: model.spaces)
                }
            }

        default:
            break
        }
    }

    // MARK: - Confirmation

    /// Asks the person before a link changes data. The link's origin is unknown (any web page
    /// can fire one), so the default button is the safe one.
    private func confirm(_ what: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Allow a link to \(what)?")
        alert.informativeText = String(localized: "An altspace:// link asked for this. If you did not just click or run something that should do it, choose Don't Allow.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Don't Allow"))
        alert.addButton(withTitle: String(localized: "Allow"))
        let allowed = alert.runModal() == .alertSecondButtonReturn
        HotkeyLog.write("link confirmation \(allowed ? "allowed" : "refused"): \(what)")
        return allowed
    }

    // MARK: - Snap

    /// Says why a Snap request could not run. `OverviewFeedback` is the HUD AltSpace has, so the
    /// message lands there while a panel is open; the log and the beep keep a refused link from
    /// being silent when none is.
    private func snapProblem(_ text: String) {
        OverviewFeedback.shared.show(text, isError: true)
        HotkeyLog.write("snap link: \(text)")
        NSSound.beep()
    }

    /// Checks shared by `snap` and `snap-preset`; nil means the request may run.
    private func snapBlockedReason() -> String? {
        if !SnapModule.isEnabled {
            if WindowModules.shared.runState(.snap) == .paused {
                let name = WindowModules.shared.runningCompetitor(for: .snap)?.localizedName ?? "Rectangle"
                return String(localized: "Snap is paused while \(name) is running.")
            }
            return String(localized: "Snap is off. Turn it on in Settings › Modules.")
        }
        if !WindowAX.isTrusted {
            return String(localized: "Snap needs Accessibility permission; AltSpace could not move the window.")
        }
        if WindowAX.frontWindow() == nil {
            return String(localized: "Snap found no window in front to move.")
        }
        return nil
    }

    private func snap(_ argument: String) {
        guard !argument.isEmpty else {
            snapProblem(String(localized: "altspace://snap needs an action — try altspace://snap/left-half."))
            return
        }
        guard let action = SnapAction.linkName(argument) else {
            snapProblem(String(localized: "No Snap action named “\(argument)”. Try left-half, top-right, maximize…"))
            return
        }
        if let reason = snapBlockedReason() { snapProblem(reason); return }
        SnapModule.perform(action)
    }

    private func snapPreset(_ argument: String) {
        guard !argument.isEmpty else {
            snapProblem(String(localized: "altspace://snap-preset needs a preset id or name."))
            return
        }
        let preset = SnapModule.preset(matching: argument)
        guard let preset else {
            // `builtin:topHalf` and `topHalf` name an action; built-ins without a catalog card
            // (a half, a sixth) still run.
            let bare = argument.hasPrefix("builtin:")
                ? String(argument.dropFirst("builtin:".count)) : argument
            if let action = SnapAction.linkName(bare) {
                if let reason = snapBlockedReason() { snapProblem(reason); return }
                SnapModule.perform(action)
                return
            }
            snapProblem(String(localized: "No Snap preset named “\(argument)”."))
            return
        }
        guard preset.enabled else {
            snapProblem(String(localized: "The Snap preset “\(preset.name)” is turned off."))
            return
        }
        if let reason = snapBlockedReason() { snapProblem(reason); return }
        if !SnapModule.performPreset(id: preset.id) {
            snapProblem(String(localized: "The Snap preset “\(preset.name)” has no shape to apply."))
        }
    }

    /// A Space can be addressed by global number or by name (case-insensitive).
    private func resolve(_ argument: String) -> SpaceRef? {
        guard !argument.isEmpty, argument != "current" else { return model.currentSpace }
        if let number = Int(argument), let space = model.spaces.first(where: { $0.number == number }) {
            return space
        }
        // The shown name ("Mesa 3" in Portuguese) and the API's English default ("Desktop 3")
        // both address an unnamed Space.
        let name = argument.lowercased()
        func names(_ space: SpaceRef) -> [String] {
            [store.name(for: space).lowercased(), store.apiName(for: space).lowercased()]
        }
        return model.spaces.first { names($0).contains(name) }
            ?? model.spaces.first { names($0).contains { $0.hasPrefix(name) } }
    }

    private func moveWindow(_ argument: String, pid: Int32? = nil, title: String? = nil, follow: Bool = false) {
        let target: SpaceRef?
        switch argument.lowercased() {
        case "next", "previous":
            // Step within the active display: Space numbers run across displays, so "+1" from the
            // last Space of display 1 would land on display 2.
            guard let current = model.currentSpace else { return }
            let row = model.spaces.filter { $0.displayUUID == current.displayUUID }
            let index = row.firstIndex { $0.number == current.number } ?? -1
            let step = argument.lowercased() == "next" ? 1 : -1
            target = row.indices.contains(index + step) ? row[index + step] : nil
        default: target = resolve(argument)
        }
        guard let target else { return }

        // A specific window wins over "whatever is in front": the front app is often AltSpace
        // itself when the command comes from a script.
        if let pid {
            let candidates = model.windows.filter { $0.pid == pid }
            let match = title.map { wanted in
                candidates.first { $0.title.localizedCaseInsensitiveContains(wanted) }
            } ?? candidates.first
            if let match {
                let result = WindowMover.move(match.id, to: target.id, displayUUID: target.displayUUID,
                                              options: follow ? .follow : .default)
                HotkeyLog.write("move-window pid=\(pid) to=\(target.number) result=\(result)")
                model.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [model] in model.refresh() }
                return
            }
        }
        _ = model.moveFrontWindow(to: target)
    }
}
