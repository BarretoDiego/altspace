// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: the only place that touches the system (displays, WindowServer,
// Accessibility, Mission Control, app launching, Space metadata). Each capability is ONE
// function so the lead can swap the implementation in one spot.

import AppKit
import CoreGraphics
import ApplicationServices

enum EnvironmentPlatform {

    // MARK: - Displays (main thread: NSScreen)

    /// Every connected display with its hardware identity, geometry (Quartz points), pixel size,
    /// scale and rotation.
    static func displays() -> [DisplayDescriptor] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        func quartz(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        return NSScreen.screens.compactMap { screen -> DisplayDescriptor? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = screen.displayUUID else { return nil }
            let id = CGDirectDisplayID(truncating: number)
            let mode = CGDisplayCopyDisplayMode(id)
            return DisplayDescriptor(uuid: uuid,
                                     name: screen.localizedName,
                                     vendor: CGDisplayVendorNumber(id),
                                     model: CGDisplayModelNumber(id),
                                     serial: CGDisplaySerialNumber(id),
                                     isBuiltin: CGDisplayIsBuiltin(id) != 0,
                                     isMain: CGDisplayIsMain(id) != 0,
                                     frame: CGDisplayBounds(id),
                                     visibleFrame: quartz(screen.visibleFrame),
                                     pixelWidth: mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id)),
                                     pixelHeight: mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id)),
                                     scale: Double(screen.backingScaleFactor),
                                     rotation: CGDisplayRotation(id))
        }
    }

    /// Displays plus Spaces (with per-display desktop positions) and the visible Space of each.
    static func topology() -> LiveTopology {
        let displays = self.displays()
        let refs = CGS.shared.spaces()
        var positions: [String: Int] = [:]
        var spaces: [LiveSpace] = []
        for ref in refs.sorted(by: { ($0.displayUUID, $0.localNumber) < ($1.displayUUID, $1.localNumber) }) {
            var position = 0
            if !ref.isFullscreen {
                position = positions[ref.displayUUID, default: 0] + 1
                positions[ref.displayUUID] = position
            }
            spaces.append(LiveSpace(id: ref.id, uuid: ref.uuid, displayUUID: ref.displayUUID, position: position,
                                    isFullscreen: ref.isFullscreen, key: ref.key))
        }
        let current = Set(CGS.shared.displays().map(\.currentSpaceID))
        return LiveTopology(displays: displays, spaces: spaces, currentSpaceIDs: current)
    }

    /// Normal windows on every Space, with bundle ids. Our own windows are left out.
    static func liveWindows(topology: LiveTopology) -> [LiveWindow] {
        let map = CGS.shared.windowSpaceMap(spaceIDs: topology.spaces.map(\.id))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var bundles: [pid_t: String] = [:]
        return CGS.shared.windows(spaceMap: map).compactMap { window -> LiveWindow? in
            guard window.pid != ownPID else { return nil }
            let bundle: String
            if let cached = bundles[window.pid] {
                bundle = cached
            } else {
                bundle = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier ?? ""
                bundles[window.pid] = bundle
            }
            guard !bundle.isEmpty else { return nil }
            return LiveWindow(id: window.id, pid: window.pid, bundleID: bundle, appName: window.app,
                              title: window.title, frame: window.frame, spaceIDs: window.spaceIDs)
        }
    }

    static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    // MARK: - Frames (LEAD SWAP POINT: one function writes, one reads)

    /// Writes `frame` (Quartz) through `WindowAX`. Main thread. False when the window is not
    /// reachable through Accessibility (usually: it is on a Space that is not visible) or the
    /// app refused.
    static func setFrame(_ frame: CGRect, of window: LiveWindow) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let actual = WindowAX.setFrame(frame, pid: window.pid, windowID: window.id) else { return false }
        return EnvironmentCore.distance(actual, frame) < 24
    }

    /// Current frame through Accessibility, nil when unreachable. Main thread.
    static func readFrame(of window: LiveWindow) -> CGRect? {
        WindowAX.frame(pid: window.pid, windowID: window.id)
    }

    // MARK: - Snap (LEAD SWAP POINT)

    /// Re-snaps `slot` (a `SnapAction` raw value) on `visible` through the snap module so the
    /// configured gaps are honoured; falls back to the gap-free tile of the pure core.
    static func snapFrame(slot: String, visible: CGRect, current: CGRect) -> CGRect? {
        if let action = SnapAction(rawValue: slot),
           let frame = SnapGeometry.frame(for: action, in: visible, current: current,
                                          gaps: SnapSettings.shared.data.gaps) {
            return frame
        }
        return EnvironmentCore.slotRect(slot, in: visible).map(EnvironmentCore.rounded)
    }

    // MARK: - Moves (LEAD SWAP POINT)

    /// Blocking (call off the main thread). `silent` refuses any strategy that would drag the
    /// cursor or flip a Space.
    static func move(_ window: LiveWindow, to space: LiveSpace, silent: Bool) -> Result<Void, WindowMover.MoveError> {
        WindowMover.move(window.id, to: space.id, displayUUID: space.displayUUID, options: silent ? .silent : .default)
    }

    /// True when the move needs a strategy that is not silent (a titlebar drag).
    static func isNotSilentRefusal(_ error: WindowMover.MoveError) -> Bool {
        error == .apiRefused(WindowMover.MoveError.notSilentCode)
    }

    // MARK: - Spaces (LEAD SWAP POINT)

    /// Adds one desktop at the end of `displayUUID`'s row. Main thread; completion on main.
    static func createSpace(on displayUUID: String, completion: @escaping (Bool, String) -> Void) {
        SpaceLifecycle.shared.create(on: displayUUID) { result in
            switch result {
            case .success: completion(true, "created")
            case .failure(let error): completion(false, error.localizedDescription)
            }
        }
    }

    /// Writes a saved Space's name/icon/colour/note through `Store`. Fields the environment left
    /// empty keep whatever the Space has now. Main thread.
    @discardableResult
    static func applyMetadata(_ write: SpaceMetaWrite) -> Bool {
        guard let space = CGS.shared.spaces().first(where: { $0.key == write.space.key }) else { return false }
        let store = Store.shared
        let now = store.meta(for: space)
        var changed = false
        if let name = write.meta.name, !name.isEmpty, now.name != name { store.rename(space, to: name); changed = true }
        if let symbol = write.meta.symbol, !symbol.isEmpty, now.symbol != symbol { store.setSymbol(space, symbol: symbol); changed = true }
        if let color = write.meta.color, !color.isEmpty, now.color != color { store.setColor(space, hex: color); changed = true }
        if let note = write.meta.note, !note.isEmpty, now.note != note { store.setNote(space, note: note); changed = true }
        return changed
    }

    /// Store metadata of a live Space (for capture).
    static func metadata(of space: LiveSpace) -> SpaceMeta? {
        guard let ref = CGS.shared.spaces().first(where: { $0.key == space.key }) else { return nil }
        let meta = Store.shared.meta(for: ref)
        return meta == SpaceMeta() ? nil : meta
    }

    // MARK: - Apps

    /// Launches an app (optionally with a URL and arguments). Automatic applies never activate
    /// it. Completion on main with an error text, nil on success.
    static func launch(_ app: LaunchApp, activate: Bool, completion: @escaping (String?) -> Void) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            completion(String(localized: "\(app.name) is not installed"))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate && !app.hidden
        configuration.hides = app.hidden
        configuration.arguments = app.arguments
        let finish: (NSRunningApplication?, Error?) -> Void = { _, error in
            DispatchQueue.main.async { completion(error?.localizedDescription) }
        }
        let target: URL? = app.url.isEmpty ? nil
            : app.url.contains("://") ? URL(string: app.url)
            : URL(fileURLWithPath: (app.url as NSString).expandingTildeInPath)
        if let url = target {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration, completionHandler: finish)
        } else {
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration, completionHandler: finish)
        }
    }

    static func appName(bundleID: String) -> String {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName { return name }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    static func appIcon(bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // MARK: - Context

    /// Something the person is doing right now that an automatic action must not interrupt.
    static var personIsBusy: Bool {
        NSEvent.pressedMouseButtons != 0 || Panels.shared.isVisible
    }

    /// Set while `--environments-selftest` runs, so its fixtures never reach the person's log.
    static var isSelfTesting = false

    static func log(_ message: String) {
        guard !isSelfTesting else { return }
        HotkeyLog.write("environment \(message)")
    }
}
