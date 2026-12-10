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
///   altspace://open-url?url=https%3A%2F%2Fexample.com
final class CommandRouter {
    static let shared = CommandRouter()
    private let model = SpacesModel.shared
    private let store = Store.shared

    private init() {}

    func install() {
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
                    SpaceLifecycleCommands.remove(number: number, force: value("force") == "1")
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
            moveWindow(argument, pid: value("pid").flatMap { Int32($0) }, title: value("title"))

        case "save-layout":
            DisplayLayoutKeeper.shared.saveManual(name: "default")
            DisplayLayoutKeeper.shared.saveNow(reason: "url")

        case "restore-layout":
            DisplayLayoutKeeper.shared.restoreCurrentArrangement(reason: "url")
            // The keeper works off the main thread; publish the new truth once it settles.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [model] in model.refresh() }

        case "open-url":
            guard let raw = value("url"), let target = URL(string: raw) else { return }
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
            return "Snap is off. Turn it on in Ajustes › Windows, or in AltSpace › Modules."
        }
        if !WindowAX.isTrusted {
            return "Snap needs Accessibility permission; AltSpace could not move the window."
        }
        if WindowAX.frontWindow() == nil {
            return "Snap found no window in front to move."
        }
        return nil
    }

    private func snap(_ argument: String) {
        guard !argument.isEmpty else {
            snapProblem("altspace://snap needs an action — try altspace://snap/left-half.")
            return
        }
        guard let action = SnapAction.linkName(argument) else {
            snapProblem("No Snap action named “\(argument)”. Try left-half, top-right, maximize…")
            return
        }
        if let reason = snapBlockedReason() { snapProblem(reason); return }
        SnapModule.perform(action)
    }

    private func snapPreset(_ argument: String) {
        guard !argument.isEmpty else {
            snapProblem("altspace://snap-preset needs a preset id or name.")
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
            snapProblem("No Snap preset named “\(argument)”.")
            return
        }
        guard preset.enabled else {
            snapProblem("The Snap preset “\(preset.name)” is turned off.")
            return
        }
        if let reason = snapBlockedReason() { snapProblem(reason); return }
        if !SnapModule.performPreset(id: preset.id) {
            snapProblem("The Snap preset “\(preset.name)” has no shape to apply.")
        }
    }

    /// A Space can be addressed by global number or by name (case-insensitive).
    private func resolve(_ argument: String) -> SpaceRef? {
        guard !argument.isEmpty, argument != "current" else { return model.currentSpace }
        if let number = Int(argument), let space = model.spaces.first(where: { $0.number == number }) {
            return space
        }
        let name = argument.lowercased()
        return model.spaces.first { store.name(for: $0).lowercased() == name }
            ?? model.spaces.first { store.name(for: $0).lowercased().hasPrefix(name) }
    }

    private func moveWindow(_ argument: String, pid: Int32? = nil, title: String? = nil) {
        let target: SpaceRef?
        switch argument.lowercased() {
        case "next": target = model.spaces.first { $0.number == (model.currentSpace?.number ?? 0) + 1 }
        case "previous": target = model.spaces.first { $0.number == (model.currentSpace?.number ?? 2) - 1 }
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
                let result = WindowMover.move(match, to: target)
                HotkeyLog.write("move-window pid=\(pid) to=\(target.number) result=\(result)")
                model.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [model] in model.refresh() }
                return
            }
        }
        _ = model.moveFrontWindow(to: target)
    }
}
