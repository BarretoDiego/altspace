// SPDX-License-Identifier: GPL-3.0-or-later
import CoreFoundation
import Foundation

/// macOS's own window tiling (Sequoia and later), read-only.
///
/// While any of these is on, macOS answers the same drags Snap's areas do: a window dropped on a
/// side edge or corner is tiled by the system, the menu bar fills the screen (or the Dock opens
/// Mission Control), and holding ⌥ while dragging shows the system's tile zones. Snap must not
/// add a second frame on top, so its drag tracker leaves those gestures to macOS
/// (`SnapDragGate`). Keyboard shortcuts are unaffected. Nothing here ever writes a preference.
enum NativeTiling {
    struct State: Equatable {
        /// "Drag windows to screen edges to tile" — side edges and corners.
        var edgeTiling: Bool
        /// "Drag windows to menu bar to fill screen".
        var topFill: Bool
        /// "Hold ⌥ key while dragging windows to tile".
        var optionAccelerator: Bool
        /// The Dock opens Mission Control when a window is dragged to the top of the screen.
        var topDragMissionControl: Bool

        static let allOff = State(edgeTiling: false, topFill: false, optionAccelerator: false, topDragMissionControl: false)
        /// macOS defaults: every one of them is on until the person turns it off.
        static let allOn = State(edgeTiling: true, topFill: true, optionAccelerator: true, topDragMissionControl: true)

        var anyOn: Bool { edgeTiling || topFill || optionAccelerator || topDragMissionControl }
    }

    static let windowManagerDomain = "com.apple.WindowManager"
    static let dockDomain = "com.apple.dock"
    static let edgeTilingKey = "EnableTilingByEdgeDrag"
    static let topFillKey = "EnableTopTilingByEdgeDrag"
    static let optionAcceleratorKey = "EnableTilingOptionAccelerator"
    static let topDragMissionControlKey = "enterMissionControlByTopWindowDrag"

    /// Current state from the person's preferences (absent key = macOS default = on).
    static func read() -> State {
        CFPreferencesAppSynchronize(windowManagerDomain as CFString)
        CFPreferencesAppSynchronize(dockDomain as CFString)
        return state(windowManager: { value($0, windowManagerDomain) }, dock: { value($0, dockDomain) })
    }

    /// Pure: builds the state from two key lookups (the selftest feeds dictionaries).
    static func state(windowManager: (String) -> Any?, dock: (String) -> Any?) -> State {
        func flag(_ raw: Any?) -> Bool {
            if let number = raw as? NSNumber { return number.boolValue }
            if let string = raw as? String { return !["0", "false", "no"].contains(string.lowercased()) }
            return true
        }
        return State(edgeTiling: flag(windowManager(edgeTilingKey)),
                     topFill: flag(windowManager(topFillKey)),
                     optionAccelerator: flag(windowManager(optionAcceleratorKey)),
                     topDragMissionControl: flag(dock(topDragMissionControlKey)))
    }

    private static func value(_ key: String, _ domain: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    static var isEdgeTilingOn: Bool { read().edgeTiling }
    static var isTopFillOn: Bool { read().topFill }
    static var isOptionAcceleratorOn: Bool { read().optionAccelerator }
    static var isTopDragMissionControlOn: Bool { read().topDragMissionControl }

    /// One sentence for the Windows page, or nil when macOS tiling leaves every drag to Snap.
    static func snapNotice(for state: State) -> String? {
        var left: [String] = []
        if state.edgeTiling { left.append("the side edges and corners") }
        if state.topFill || state.topDragMissionControl { left.append("the top edge") }
        if state.optionAccelerator { left.append("⌥-dragging") }
        guard !left.isEmpty else { return nil }
        let list: String
        switch left.count {
        case 1: list = left[0]
        case 2: list = "\(left[0]) and \(left[1])"
        default: list = left.dropLast().joined(separator: ", ") + " and " + left[left.count - 1]
        }
        return "macOS window tiling is on, so Snap leaves \(list) to macOS. Keyboard shortcuts still work. "
            + "To use Snap’s areas there, let AltSpace take over “Window tiling and drag to top” in Settings › Modules, "
            + "or turn tiling off in System Settings › Desktop & Dock."
    }
}

/// Which parts of a window drag Snap's tracker may act on (pure; checked by `--windows-selftest`).
enum SnapDragGate {
    /// Holding ⌥ while macOS's ⌥ accelerator is on hands the whole drag to macOS: its tile zones
    /// are on screen and any frame of ours would land on top of the system's.
    static func inert(option: Bool, native: NativeTiling.State) -> Bool {
        option && native.optionAccelerator
    }

    /// A modifier layer is shown only when macOS is not answering the same modifier.
    static func allowsLayer(_ layer: SnapZoneLayer, native: NativeTiling.State) -> Bool {
        switch layer {
        case .edges, .sixths: return true
        case .thirds, .eighths: return !native.optionAccelerator   // both need ⌥
        }
    }

    /// An edge area is used only when macOS does nothing there.
    static func allowsEdge(_ edge: SnapEdge, native: NativeTiling.State) -> Bool {
        switch edge {
        case .top: return !native.topFill && !native.topDragMissionControl
        case .bottom: return true
        case .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight: return !native.edgeTiling
        }
    }
}
