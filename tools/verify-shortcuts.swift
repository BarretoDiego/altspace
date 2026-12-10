// SPDX-License-Identifier: GPL-3.0-or-later
// End-to-end shortcut matrix. Sends real keystrokes to a running AltSpace and asserts the
// WindowServer state and the panels that appear. Run from a shell so the app inherits
// Accessibility/Screen Recording:  swift tools/verify-shortcuts.swift
import Foundation
import AppKit
import CoreGraphics

// MARK: - WindowServer access

let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)!
func sym<T>(_ name: String) -> T { unsafeBitCast(dlsym(sky, name)!, to: T.self) }
let mainConn: @convention(c) () -> UInt32 = sym("SLSMainConnectionID")
let copySpaces: @convention(c) (UInt32) -> CFArray = sym("CGSCopyManagedDisplaySpaces")
let setSpace: @convention(c) (UInt32, CFString, UInt64) -> Int32 = sym("SLSManagedDisplaySetCurrentSpace")
let cid = mainConn()

struct Display { let uuid: String; let current: UInt64; let spaces: [UInt64] }

func topology() -> [Display] {
    let raw = copySpaces(cid) as? [[String: Any]] ?? []
    return raw.compactMap { d in
        guard let uuid = d["Display Identifier"] as? String,
              let spaces = d["Spaces"] as? [[String: Any]] else { return nil }
        let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        let current = ((d["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value ?? 0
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

// MARK: - Keystrokes

func send(_ keyCode: CGKeyCode, _ flags: CGEventFlags) {
    let source = CGEventSource(stateID: .hidSystemState)
    let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)!
    let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)!
    down.flags = flags
    up.flags = flags
    down.post(tap: .cghidEventTap)
    usleep(40_000)
    up.post(tap: .cghidEventTap)
    usleep(120_000)
}

func sendFlags(_ flags: CGEventFlags) {
    let source = CGEventSource(stateID: .hidSystemState)
    let event = CGEvent(keyboardEventSource: source, virtualKey: 58, keyDown: flags.contains(.maskAlternate))!
    event.flags = flags
    event.type = .flagsChanged
    event.post(tap: .cghidEventTap)
    usleep(120_000)
}

// MARK: - Panels

func altSpacePID() -> pid_t? {
    NSWorkspace.shared.runningApplications
        .first { $0.bundleIdentifier == "app.altspace.AltSpace" || ($0.localizedName == "AltSpace") }?
        .processIdentifier
}

/// Visible windows of the app, as (width, height).
func panels(of pid: pid_t) -> [CGSize] {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.compactMap { w in
        guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
              let b = w[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: b), frame.width > 200
        else { return nil }
        return frame.size
    }
}

func hasPanel(_ pid: pid_t, width: CGFloat, height: CGFloat) -> Bool {
    panels(of: pid).contains { abs($0.width - width) < 12 && abs($0.height - height) < 12 }
}

// MARK: - Harness

var failures: [String] = []
var passes = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition {
        passes += 1
        print("  PASS  \(name)")
    } else {
        failures.append(name)
        print("  FAIL  \(name) \(detail.isEmpty ? "" : "— \(detail)")")
    }
}

guard let pid = altSpacePID() else {
    print("AltSpace is not running. Start it first: open build/AltSpace.app")
    exit(2)
}
print("AltSpace pid \(pid)")

let original = topology().map { ($0.uuid, $0.current) }
let spaces = orderedSpaces()
print("\(spaces.count) Spaces on \(topology().count) displays")

// MARK: - 1. Jump shortcuts (Carbon, no Accessibility needed)

print("\n[1] ⌃⌥1…0 jump to a Space")
for entry in spaces.prefix(4) {
    let key = CGKeyCode([18, 19, 20, 21, 23, 22, 26, 28, 25, 29][entry.number - 1])
    send(key, [.maskControl, .maskAlternate])
    usleep(500_000)
    let now = currentSpace(on: entry.display)
    check("⌃⌥\(entry.number) → Space \(entry.number)", now == entry.id,
          "display current \(now), wanted \(entry.id)")
}

// MARK: - 2. Panels from the tap

print("\n[2] ⌥⇧Tab overview")
send(48, [.maskAlternate, .maskShift])
usleep(600_000)
check("⌥⇧Tab opens the overview", hasPanel(pid, width: 1920, height: 1080),
      "panels: \(panels(of: pid))")
sendFlags([])   // releasing ⌥ commits and closes
usleep(500_000)
check("releasing ⌥ commits and closes the overview", panels(of: pid).isEmpty,
      "panels: \(panels(of: pid))")

print("\n[3] ⌥Tab window switcher")
send(48, [.maskAlternate])
usleep(500_000)
check("⌥Tab opens the window switcher", hasPanel(pid, width: 940, height: 600),
      "panels: \(panels(of: pid))")
sendFlags([])
usleep(500_000)
check("releasing ⌥ closes it", panels(of: pid).isEmpty, "panels: \(panels(of: pid))")

print("\n[4] ⌃Space quick switch")
send(49, [.maskControl])
usleep(600_000)
check("⌃Space opens the quick switch", hasPanel(pid, width: 460, height: 380),
      "panels: \(panels(of: pid))")
send(53, [])
usleep(400_000)

print("\n[5] F3 replaces Mission Control")
send(160, [])   // the Mission Control key; plain F3 (99) now reaches the app
usleep(700_000)
check("F3 opens our overview", hasPanel(pid, width: 1920, height: 1080),
      "panels: \(panels(of: pid))")
send(53, [])
usleep(400_000)

print("\n[6] ⌃⌥O overview (no Accessibility needed)")
send(31, [.maskControl, .maskAlternate])
usleep(600_000)
check("⌃⌥O opens the overview", hasPanel(pid, width: 1920, height: 1080),
      "panels: \(panels(of: pid))")
send(53, [])
usleep(400_000)

// MARK: - Restore

for (uuid, id) in original {
    _ = setSpace(cid, uuid as CFString, id)
}
print("\nrestored \(original.count) displays to their original Spaces")

print("\n\(passes) passed, \(failures.count) failed")
if !failures.isEmpty {
    print("failed: \(failures.joined(separator: ", "))")
    exit(1)
}
