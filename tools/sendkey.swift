// SPDX-License-Identifier: GPL-3.0-or-later
// Posts a synthetic keystroke, so the app's global shortcuts can be tested without hands.
// Usage: swift sendkey.swift 19 ctrl,alt  (key codes are macOS virtual key codes)
import Foundation
import CoreGraphics
import AppKit

let args = CommandLine.arguments
if args.count >= 3, args[1] == "flags" {
    // Synthetic modifier change, so hold-to-cycle can be tested without hands.
    let source = CGEventSource(stateID: .hidSystemState)
    var event = CGEvent(keyboardEventSource: source, virtualKey: 58, keyDown: args[2] != "none")!
    event.flags = args[2] == "none" ? [] : [.maskAlternate]
    event.type = .flagsChanged
    event.post(tap: .cghidEventTap)
    usleep(80_000)
    print("sent flags \(args[2])")
    exit(0)
}
guard args.count >= 2, let code = UInt16(args[1]) else {
    print("usage: sendkey <keyCode> [ctrl,alt,shift,cmd]"); exit(1)
}
var flags: CGEventFlags = []
for name in (args.count > 2 ? args[2].split(separator: ",") : []) {
    switch name {
    case "ctrl": flags.insert(.maskControl)
    case "alt": flags.insert(.maskAlternate)
    case "shift": flags.insert(.maskShift)
    case "cmd": flags.insert(.maskCommand)
    default: break
    }
}
let source = CGEventSource(stateID: .hidSystemState)
let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)!
let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)!
down.flags = flags
up.flags = flags
down.post(tap: .cghidEventTap)
usleep(60_000)
up.post(tap: .cghidEventTap)
print("sent key \(code) flags \(flags.rawValue)")
