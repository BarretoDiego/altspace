// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics
import Carbon

typealias CGSSpaceID = UInt64
typealias CGSConnectionID = UInt32

/// Still exported by HIServices, but marked unavailable in the modern SDK header.
@_silgen_name("GetProcessForPID")
private func GetProcessForPIDCompat(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

/// One Space as the WindowServer knows it.
struct SpaceRef: Identifiable, Equatable, Hashable {
    let id: CGSSpaceID
    /// Global 1-based number across every display, in Mission Control order.
    let index: Int
    let displayUUID: String
    let displayName: String
    let isFullscreen: Bool
    /// Position of this Space inside its own display, 1-based. Unlike `number` it does not move
    /// when another monitor is plugged or unplugged, so it is what persistence is keyed on.
    let localNumber: Int
    /// The WindowServer's persistent identifier for this Space ("uuid" in the managed-spaces
    /// dictionary). It survives reordering, removing other Spaces, relaunch and logout, so it is
    /// what metadata is keyed on. Empty for the rare Space that has none.
    var uuid: String = ""

    /// Persistence key: the Space's own uuid when it has one, else its position on its display.
    var key: String { uuid.isEmpty ? legacyKey : "space:\(uuid)" }
    /// The positional key earlier builds used; kept to migrate old data.
    var legacyKey: String { "\(displayUUID)#\(localNumber)" }
    var number: Int { index }
}

enum SpaceKeys {
    /// Moves values stored under the old positional key ("display#n") to the Space's persistent
    /// key, for the Spaces that exist now. Keys of Spaces not present are left untouched.
    static func migrate<Value>(_ dictionary: [String: Value], spaces: [SpaceRef]) -> [String: Value] {
        var result = dictionary
        for space in spaces where space.key != space.legacyKey {
            guard let value = result[space.legacyKey], result[space.key] == nil else { continue }
            result[space.key] = value
            result[space.legacyKey] = nil
        }
        return result
    }
}

struct DisplaySpaces: Identifiable, Equatable, Hashable {
    let uuid: String
    let name: String
    let currentSpaceID: CGSSpaceID
    let spaceIDs: [CGSSpaceID]
    var id: String { uuid }
}

struct WindowInfo: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let title: String
    /// Global Quartz coordinates (origin top-left of the main display).
    let frame: CGRect
    let spaceIDs: [CGSSpaceID]
}

/// Reads and drives the WindowServer through the private SkyLight functions macOS has exposed
/// for years. No root, no SIP changes: the same calls Spacepal and yabai-style tools rely on.
final class CGS {
    static let shared = CGS()

    private let handle: UnsafeMutableRawPointer?
    private let mainConnection: @convention(c) () -> CGSConnectionID
    private let copyManagedDisplaySpaces: @convention(c) (CGSConnectionID) -> CFArray
    private let getCurrentSpace: @convention(c) (CGSConnectionID, CFString) -> CGSSpaceID
    private let setCurrentSpaceFn: @convention(c) (CGSConnectionID, CFString, CGSSpaceID) -> Int32
    private let copyWindowsInSpaces: @convention(c) (CGSConnectionID, Int, CFArray, Int, UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>) -> CFArray
    private let moveWindowsFn: (@convention(c) (CGSConnectionID, CFArray, CGSSpaceID) -> Int32)?
    private let setFrontProcess: (@convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32)?
    /// Fronts a process on ONE Space, without touching the others' front-window memory.
    private let setSpaceFront: (@convention(c) (CGSConnectionID, CGSSpaceID, ProcessSerialNumber) -> Int32)?
    private let legacyCapture: (@convention(c) (CGSConnectionID, UnsafeMutablePointer<CGWindowID>, UInt32, UInt32) -> Unmanaged<CFArray>)?

    /// Options that surface every window a Space holds: invisible ones plus screen-saver level.
    private let windowListOptions = 1 | 2 | 4

    private init() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        handle = dlopen(path, RTLD_NOW)
        guard let h = handle else { fatalError("SkyLight is not available") }

        func require<T>(_ name: String) -> T {
            guard let p = dlsym(h, name) else { fatalError("missing \(name)") }
            return unsafeBitCast(p, to: T.self)
        }
        func optional<T>(_ name: String) -> T? {
            dlsym(h, name).map { unsafeBitCast($0, to: T.self) }
        }

        mainConnection = require("SLSMainConnectionID")
        copyManagedDisplaySpaces = require("CGSCopyManagedDisplaySpaces")
        getCurrentSpace = require("CGSManagedDisplayGetCurrentSpace")
        setCurrentSpaceFn = require("SLSManagedDisplaySetCurrentSpace")
        copyWindowsInSpaces = require("CGSCopyWindowsWithOptionsAndTags")
        moveWindowsFn = optional("SLSMoveWindowsToManagedSpace")
        setFrontProcess = optional("_SLPSSetFrontProcessWithOptions")
        setSpaceFront = optional("SLSSpaceSetFrontPSN")
        legacyCapture = optional("CGSHWCaptureWindowList")
    }

    var connection: CGSConnectionID { mainConnection() }

    // MARK: - Topology

    /// Every display and its Spaces, in Mission Control order, with a single global numbering.
    func displays() -> [DisplaySpaces] {
        let raw = copyManagedDisplaySpaces(connection) as? [[String: Any]] ?? []
        let screensByUUID = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (String, NSScreen)? in
                guard let uuid = screen.displayUUID else { return nil }
                return (uuid, screen)
            }
        )
        var result: [DisplaySpaces] = []
        for display in raw {
            var uuid = display["Display Identifier"] as? String ?? ""
            if uuid == "Main", let main = NSScreen.main?.displayUUID { uuid = main }
            let spaces = display["Spaces"] as? [[String: Any]] ?? []
            let ids: [CGSSpaceID] = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
            guard !ids.isEmpty else { continue }
            let current = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value
                ?? getCurrentSpace(connection, uuid as CFString)
            let name = screensByUUID[uuid]?.localizedName ?? "Display"
            result.append(DisplaySpaces(uuid: uuid, name: name, currentSpaceID: current, spaceIDs: ids))
        }
        return result
    }

    /// Flat list of Spaces with global numbering and fullscreen flags.
    func spaces() -> [SpaceRef] {
        let displays = self.displays()
        let raw = copyManagedDisplaySpaces(connection) as? [[String: Any]] ?? []
        var index = 1
        var out: [SpaceRef] = []
        for display in displays {
            let rawSpaces = raw.first { d in
                var uuid = d["Display Identifier"] as? String ?? ""
                if uuid == "Main" { uuid = display.uuid }
                return uuid == display.uuid
            }?["Spaces"] as? [[String: Any]] ?? []
            for (offset, id) in display.spaceIDs.enumerated() {
                // Match the raw entry by id, not by offset: the two lists are built separately.
                let entry = rawSpaces.first { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value == UInt64(id) }
                    ?? rawSpaces[safe: offset]
                let type = (entry?["type"] as? NSNumber)?.intValue ?? 0
                out.append(SpaceRef(id: id, index: index, displayUUID: display.uuid,
                                    displayName: display.name, isFullscreen: type == 4,
                                    localNumber: offset + 1,
                                    uuid: entry?["uuid"] as? String ?? ""))
                index += 1
            }
        }
        return out
    }

    /// The display's rectangle in Quartz coordinates (origin top-left of the main display),
    /// the same space window frames live in.
    func displayBounds(uuid: String) -> CGRect? {
        for screen in NSScreen.screens {
            guard screen.displayUUID == uuid,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { continue }
            return CGDisplayBounds(CGDirectDisplayID(truncating: number))
        }
        return nil
    }

    /// The display a rectangle mostly lives on, with its bounds. Used to resolve which Space a
    /// window belongs to when it appears in more than one Space's list.
    func display(containing rect: CGRect) -> (uuid: String, bounds: CGRect)? {
        var best: (String, CGRect, CGFloat)?
        for screen in NSScreen.screens {
            guard let uuid = screen.displayUUID,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { continue }
            let bounds = CGDisplayBounds(CGDirectDisplayID(truncating: number))
            let overlap = bounds.intersection(rect)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.2 ?? 0) { best = (uuid, bounds, area) }
        }
        return best.map { ($0.0, $0.1) }
    }

    func currentSpaceID(on displayUUID: String) -> CGSSpaceID? {
        displays().first { $0.uuid == displayUUID }?.currentSpaceID
    }

    func switchTo(spaceID: CGSSpaceID, on displayUUID: String) -> Int32 {
        setCurrentSpaceFn(connection, displayUUID as CFString, spaceID)
    }

    /// Window ids per Space, queried one Space at a time and inverted (this is how the
    /// per-window space membership is obtained today; CGSCopySpacesForWindows returns nothing).
    func windowSpaceMap(spaceIDs: [CGSSpaceID]) -> [CGWindowID: [CGSSpaceID]] {
        var map: [CGWindowID: [CGSSpaceID]] = [:]
        for spaceID in spaceIDs {
            var setTags = 0
            var clearTags = 0
            let list = copyWindowsInSpaces(connection, 0, [NSNumber(value: spaceID)] as CFArray,
                                           windowListOptions, &setTags, &clearTags)
            for case let number as NSNumber in (list as? [Any] ?? []) {
                map[CGWindowID(number.uint32Value), default: []].append(spaceID)
            }
        }
        return map
    }

    // MARK: - Windows

    func windows(spaceMap: [CGWindowID: [CGSSpaceID]]) -> [WindowInfo] {
        let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let myPID = ProcessInfo.processInfo.processIdentifier
        var out: [WindowInfo] = []
        for window in raw {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let wid = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != myPID,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.width >= 80, frame.height >= 60
            else { continue }
            let app = window[kCGWindowOwnerName as String] as? String ?? "?"
            let title = window[kCGWindowName as String] as? String ?? ""
            guard !Self.hiddenOwners.contains(app) else { continue }
            guard !(title.isEmpty && Self.quietOwners.contains(app)) else { continue }
            guard let spaces = spaceMap[wid], !spaces.isEmpty else { continue }
            out.append(WindowInfo(id: wid, pid: pid, app: app, title: title, frame: frame, spaceIDs: spaces))
        }
        // Top-most first per Space, as returned by the WindowServer.
        return out
    }

    /// Panels, HUDs and permission dialogs are not windows anyone wants to switch to.
    private static let hiddenOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "Notification Center", "Spotlight",
        "SystemUIServer", "TextInputMenuAgent", "Wallpaper", "AirPlayUIAgent",
        "universalAccessAuthWarn", "Screenshot", "loginwindow", "AltSpace",
    ]
    private static let quietOwners: Set<String> = [
        "Finder", "Safari", "Google Chrome",
    ]

    /// Brings a window forward, switching Spaces first when it lives somewhere else.
    @discardableResult
    func focus(window: WindowInfo, spaces: [SpaceRef]) -> Bool {
        if let target = Self.targetSpace(for: window, spaces: spaces),
           currentSpaceID(on: target.displayUUID) != target.id {
            _ = switchTo(spaceID: target.id, on: target.displayUUID)
        }
        return raise(window: window, attempt: 0)
    }

    /// Raising a window right after a Space change is racy: the WindowServer can re-front the
    /// app that was already on that Space. Ask again, a few times, until the target is in front.
    private func raise(window: WindowInfo, attempt: Int) -> Bool {
        // Only the chosen window comes forward: `.activateAllWindows` pulled every window of the app
        // over the one that was asked for. The private call fronts the process *with that window*;
        // the AX raise below makes it the app's main window.
        var psn = ProcessSerialNumber()
        let havePSN = GetProcessForPIDCompat(window.pid, &psn) == noErr
        var raised = false
        if havePSN, let setFrontProcess {
            raised = setFrontProcess(&psn, window.id, 0x200) == 0
        }
        if !raised {
            NSRunningApplication(processIdentifier: window.pid)?.activate()
        }
        Self.axRaise(window)

        let inFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        HotkeyLog.write("raise wid=\(window.id) pid=\(window.pid) psn=\(havePSN) result=\(raised) front=\(inFront) attempt=\(attempt)")
        if !inFront, attempt < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                _ = self?.raise(window: window, attempt: attempt + 1)
            }
        }
        return raised
    }

    /// AX calls into another app can stall for its messaging timeout; never on main.
    private static let raiseQueue = DispatchQueue(label: "app.altspace.cgs.raise", qos: .userInitiated)

    private static func axRaise(_ window: WindowInfo) {
        raiseQueue.async {
            guard AXIsProcessTrusted(), let element = WindowAX.element(pid: window.pid, windowID: window.id) else { return }
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// The Space a window should be shown on: the one on the display the window physically sits
    /// on, not merely the first Space whose list happens to contain it.
    static func targetSpace(for window: WindowInfo, spaces: [SpaceRef]) -> SpaceRef? {
        let candidates = spaces.filter { window.spaceIDs.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        if let display = CGS.shared.display(containing: window.frame),
           let onDisplay = candidates.first(where: { $0.displayUUID == display.uuid }) {
            return onDisplay
        }
        return candidates.first
    }

    /// Best-effort: hand a window to another Space. Returns the WindowServer code.
    func move(windowID: CGWindowID, to spaceID: CGSSpaceID) -> Int32 {
        guard let moveWindowsFn else { return -1 }
        return moveWindowsFn(connection, [NSNumber(value: windowID)] as CFArray, spaceID)
    }

    /// Legacy window capture straight from the WindowServer. Works without Screen Recording in
    /// many setups and is the fallback when ScreenCaptureKit is not permitted.
    func captureLegacy(windowID: CGWindowID, bestResolution: Bool = true) -> CGImage? {
        guard let capture = legacyCapture else { return nil }
        var wid = windowID
        // `bestResolution` doubles the pixels on a Retina display. Live previews are drawn at a few
        // hundred points tall, so the cheap 1× capture is indistinguishable and much lighter.
        var options: UInt32 = (1 << 11) | (1 << 19)
        if bestResolution { options |= (1 << 8) }
        let result = capture(connection, &wid, 1, options).takeRetainedValue()
        return ((result as? [CGImage]) ?? []).first
    }

    /// The front-most on-screen window of `pid` (the frontmost app when nil), top-most first as the
    /// WindowServer orders them.
    func frontWindow(of pid: pid_t? = nil) -> WindowInfo? {
        let front = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in raw {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid == front,
                  let wid = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict), frame.width > 80
            else { continue }
            return WindowInfo(id: wid, pid: pid,
                              app: window[kCGWindowOwnerName as String] as? String ?? "?",
                              title: window[kCGWindowName as String] as? String ?? "",
                              frame: frame, spaceIDs: [])
        }
        return nil
    }
}

// MARK: - Helpers

extension NSScreen {
    var displayUUID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(truncating: number)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
