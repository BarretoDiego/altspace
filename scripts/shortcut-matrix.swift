// SPDX-License-Identifier: GPL-3.0-or-later
// End-to-end shortcut matrix for one AltSpace process. This is the QA-owned copy of
// tools/verify-shortcuts.swift (the lead's file is not edited): it takes the PID under
// test, emits one machine-readable RESULT line per assertion, restores every display to
// its original Space and re-activates the app that was frontmost before the matrix.
//
// Usage: shortcut-matrix <pid>
// Output: RESULT <pass|fail|skip> <name> <detail>
// Exit: 0 all passed · 1 at least one failed · 2 precondition

import Foundation
import AppKit
import CoreGraphics

// MARK: - WindowServer access

let skyPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
guard let sky = dlopen(skyPath, RTLD_NOW) else {
    FileHandle.standardError.write(Data("shortcut-matrix: no SkyLight\n".utf8))
    exit(2)
}
func symbol<T>(_ name: String) -> T? {
    guard let pointer = dlsym(sky, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}
guard let mainConnection: @convention(c) () -> UInt32 = symbol("SLSMainConnectionID"),
      let copySpaces: @convention(c) (UInt32) -> CFArray = symbol("CGSCopyManagedDisplaySpaces"),
      let setSpace: @convention(c) (UInt32, CFString, UInt64) -> Int32 = symbol("SLSManagedDisplaySetCurrentSpace") else {
    FileHandle.standardError.write(Data("shortcut-matrix: missing SkyLight symbol\n".utf8))
    exit(2)
}
let connection = mainConnection()

struct Display { let uuid: String; let current: UInt64; let spaces: [UInt64] }

func topology() -> [Display] {
    let raw = copySpaces(connection) as? [[String: Any]] ?? []
    return raw.compactMap { display in
        guard let uuid = display["Display Identifier"] as? String,
              let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
        let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        let current = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value ?? 0
        return Display(uuid: uuid, current: current, spaces: ids)
    }
}

/// Global 1-based numbering, the same the app uses.
func orderedSpaces() -> [(number: Int, id: UInt64, display: String)] {
    var out: [(Int, UInt64, String)] = []
    var number = 1
    for display in topology() {
        for id in display.spaces {
            out.append((number, id, display.uuid))
            number += 1
        }
    }
    return out
}

func currentSpace(on display: String) -> UInt64 {
    topology().first { $0.uuid == display }?.current ?? 0
}

func waitForSpace(_ id: UInt64, on display: String, timeout: TimeInterval = 2.0) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if currentSpace(on: display) == id { return true }
        usleep(100_000)
    }
    return currentSpace(on: display) == id
}

// MARK: - Keystrokes

func send(_ keyCode: CGKeyCode, _ flags: CGEventFlags) {
    guard let source = CGEventSource(stateID: .hidSystemState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }
    down.flags = flags
    up.flags = flags
    down.post(tap: .cghidEventTap)
    usleep(40_000)
    up.post(tap: .cghidEventTap)
    usleep(160_000)
}

func sendFlags(_ flags: CGEventFlags) {
    guard let source = CGEventSource(stateID: .hidSystemState),
          let event = CGEvent(keyboardEventSource: source, virtualKey: 58, keyDown: flags.contains(.maskAlternate)) else { return }
    event.flags = flags
    event.type = .flagsChanged
    event.post(tap: .cghidEventTap)
    usleep(160_000)
}

func escape() {
    send(53, [])
}

// MARK: - Panels

struct Panel { let width: CGFloat; let height: CGFloat; let layer: Int }

func panels(of pid: pid_t) -> [Panel] {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.compactMap { window in
        guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              frame.width >= 150, frame.height >= 100 else { return nil }
        let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        return Panel(width: frame.width, height: frame.height, layer: layer)
    }
}

func describe(_ panels: [Panel]) -> String {
    panels.map { "\(Int($0.width))x\(Int($0.height))@\($0.layer)" }.joined(separator: ",")
}

func hasOverview(_ panels: [Panel]) -> Bool {
    let screens = NSScreen.screens.map { $0.frame.size }
    return panels.contains { panel in
        panel.width >= 800 && panel.height >= 500 && screens.contains {
            abs($0.width - panel.width) < 3 && abs($0.height - panel.height) < 3
        }
    }
}

func hasSwitcher(_ panels: [Panel]) -> Bool {
    panels.contains { abs($0.width - 940) < 14 && abs($0.height - 600) < 14 }
}

func hasQuick(_ panels: [Panel]) -> Bool {
    panels.contains { abs($0.width - 460) < 14 && $0.height >= 240 && $0.height <= 430 }
}

// MARK: - Harness

let arguments = CommandLine.arguments
guard arguments.count == 2, let pid = Int32(arguments[1]) else {
    FileHandle.standardError.write(Data("usage: shortcut-matrix <pid>\n".utf8))
    exit(2)
}

var passes = 0
var failures = 0

func result(_ ok: Bool, _ name: String, _ detail: String) {
    if ok { passes += 1 } else { failures += 1 }
    print("RESULT\t\(ok ? "pass" : "fail")\t\(name)\t\(detail)")
}

func note(_ text: String) { print("NOTE\t\(text)") }

let originalDisplays = topology()
let originalFront = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
let spaces = orderedSpaces()
note("pid=\(pid) displays=\(originalDisplays.count) spaces=\(spaces.count) frontmost=\(originalFront)")

// [1] ⌃⌥1…0 jump (Carbon; no Accessibility needed).
for entry in spaces.prefix(4) {
    let keyCodes: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    let key = keyCodes[entry.number - 1]
    send(key, [.maskControl, .maskAlternate])
    let landed = waitForSpace(entry.id, on: entry.display)
    result(landed, "shortcut_jump_\(entry.number)",
           "⌃⌥\(entry.number) → Space \(entry.number) id=\(entry.id), display current=\(currentSpace(on: entry.display))")
}

// Back to the user's Spaces before the panel tests.
for display in originalDisplays { _ = setSpace(connection, display.uuid as CFString, display.current) }
usleep(400_000)
let restoredAfterJumps = originalDisplays.allSatisfy { currentSpace(on: $0.uuid) == $0.current }
result(restoredAfterJumps, "shortcut_jump_restore",
       "displays back to \(originalDisplays.map { "\($0.uuid.prefix(8))=\($0.current)" }.joined(separator: " "))")

// [2] ⌥⇧Tab overview, held until ⌥ is released.
send(48, [.maskAlternate, .maskShift])
usleep(1_000_000)
var current = panels(of: pid)
result(hasOverview(current), "shortcut_overview_opens", "⌥⇧Tab panels: \(describe(current))")
sendFlags([])
usleep(800_000)
current = panels(of: pid)
result(!hasOverview(current), "shortcut_overview_closes", "after releasing ⌥: \(describe(current))")
for display in originalDisplays { _ = setSpace(connection, display.uuid as CFString, display.current) }
usleep(400_000)

// [3] ⌥Tab window switcher; a second Tab cycles while ⌥ is held.
send(48, [.maskAlternate])
usleep(1_000_000)
current = panels(of: pid)
result(hasSwitcher(current), "shortcut_switcher_opens", "⌥Tab panels: \(describe(current))")
send(48, [.maskAlternate])
usleep(700_000)
current = panels(of: pid)
result(hasSwitcher(current), "shortcut_switcher_holds", "after Tab while holding ⌥: \(describe(current))")
sendFlags([])
usleep(800_000)
current = panels(of: pid)
result(!hasSwitcher(current), "shortcut_switcher_closes", "after releasing ⌥: \(describe(current))")

// [4] ⌃Space quick switch.
send(49, [.maskControl])
usleep(900_000)
current = panels(of: pid)
result(hasQuick(current), "shortcut_quick_opens", "⌃Space panels: \(describe(current))")
escape()
usleep(750_000)
current = panels(of: pid)
result(!hasQuick(current), "shortcut_quick_closes", "after Esc: \(describe(current))")

// [5] F3 replaces Mission Control.
send(160, [])   // the Mission Control key; plain F3 (99) now reaches the app
usleep(900_000)
current = panels(of: pid)
result(hasOverview(current), "shortcut_f3_opens", "F3 panels: \(describe(current))")
escape()
usleep(750_000)
current = panels(of: pid)
result(!hasOverview(current), "shortcut_f3_closes", "after Esc: \(describe(current))")

// [6] ⌃⌥O overview.
send(31, [.maskControl, .maskAlternate])
usleep(1_000_000)
current = panels(of: pid)
result(hasOverview(current), "shortcut_ctrl_opt_o_opens", "⌃⌥O panels: \(describe(current))")
escape()
usleep(750_000)
current = panels(of: pid)
result(!hasOverview(current), "shortcut_ctrl_opt_o_closes", "after Esc: \(describe(current))")

// [7] ⌃⌥F window switcher.
send(3, [.maskControl, .maskAlternate])
usleep(1_000_000)
current = panels(of: pid)
result(hasSwitcher(current), "shortcut_ctrl_opt_f_opens", "⌃⌥F panels: \(describe(current))")
escape()
usleep(750_000)
current = panels(of: pid)
result(!hasSwitcher(current), "shortcut_ctrl_opt_f_closes", "after Esc: \(describe(current))")

// MARK: - Restore

if originalFront != 0, let app = NSRunningApplication(processIdentifier: originalFront) {
    _ = app.activate(options: [.activateIgnoringOtherApps])
    usleep(400_000)
}
for display in originalDisplays { _ = setSpace(connection, display.uuid as CFString, display.current) }
usleep(400_000)

note("matrix: \(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
