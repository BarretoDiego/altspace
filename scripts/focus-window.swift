// SPDX-License-Identifier: GPL-3.0-or-later
// Focuses one window through the app's own altspace:// URL and proves the two things the
// user cares about: the display lands on the window's Space and that app becomes frontmost.
// It can reset the display to a known Space first, so "the display changed" is a real
// transition and not a lucky pre-existing state.
//
// Usage: focus-window <displayUUID> <targetSpaceID> <pid> <title> [<resetSpaceID>]
// Output (one line):
//   switch=ok|fail current=<id> expected=<id> frontmost=ok|fail pid=<pid> expected=<pid> app=<name>
// Exit: 0 both ok · 1 switch failed · 2 frontmost failed · 3 nothing to do · 4 URL not opened

import Foundation
import AppKit
import CoreGraphics

typealias CGSConnectionID = UInt32
let skyPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
guard let sky = dlopen(skyPath, RTLD_NOW) else {
    FileHandle.standardError.write(Data("focus-window: no SkyLight\n".utf8))
    exit(2)
}
func symbol<T>(_ name: String) -> T? {
    guard let pointer = dlsym(sky, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}
guard let mainConnection: @convention(c) () -> CGSConnectionID = symbol("SLSMainConnectionID"),
      let getCurrent: @convention(c) (CGSConnectionID, CFString) -> UInt64 = symbol("CGSManagedDisplayGetCurrentSpace"),
      let setCurrent: @convention(c) (CGSConnectionID, CFString, UInt64) -> Int32 = symbol("SLSManagedDisplaySetCurrentSpace") else {
    FileHandle.standardError.write(Data("focus-window: missing SkyLight symbol\n".utf8))
    exit(2)
}
let connection = mainConnection()

let arguments = CommandLine.arguments
guard arguments.count >= 5,
      let target = UInt64(arguments[2]),
      let pid = Int32(arguments[3]) else {
    FileHandle.standardError.write(Data("usage: focus-window <uuid> <spaceID> <pid> <title> [resetSpaceID]\n".utf8))
    exit(2)
}
let display = arguments[1]
let title = arguments[4]
let reset: UInt64? = arguments.count >= 6 ? UInt64(arguments[5]) : nil

func current() -> UInt64 { getCurrent(connection, display as CFString) }

if let reset, current() != reset {
    _ = setCurrent(connection, display as CFString, reset)
    usleep(500_000)
}

guard current() != target else {
    print("switch=skip current=\(current()) expected=\(target) frontmost=skip pid=\(pid) expected=\(pid) app=?")
    exit(3)
}

var components = URLComponents()
components.scheme = "altspace"
components.host = "focus-window"
components.queryItems = [
    URLQueryItem(name: "pid", value: String(pid)),
    URLQueryItem(name: "title", value: title),
]
guard let url = components.url else {
    print("switch=fail current=\(current()) expected=\(target) frontmost=fail pid=0 expected=\(pid) app=? url=invalid")
    exit(4)
}

// `open -g` is the path the MCP server and Shortcuts use. Plain NSWorkspace.open (or
// `open` without -g) lets LaunchServices activate AltSpace *after* the URL is handled,
// which steals frontmost back from the target app and would make this test lie.
let open = Process()
open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
open.arguments = ["-g", url.absoluteString]
do {
    try open.run()
    open.waitUntilExit()
} catch {
    print("switch=fail current=\(current()) expected=\(target) frontmost=fail pid=0 expected=\(pid) app=? url=not-opened")
    exit(4)
}
guard open.terminationStatus == 0 else {
    print("switch=fail current=\(current()) expected=\(target) frontmost=fail pid=0 expected=\(pid) app=? url=open-failed")
    exit(4)
}

// Poll instead of sleeping a fixed amount: the Space switch is synchronous but raising the
// window goes through the app's main queue and can take a moment under load.
var landed = false
var frontmost = false
let deadline = Date().addingTimeInterval(4.0)
while Date() < deadline {
    if current() == target { landed = true }
    let front = NSWorkspace.shared.frontmostApplication
    if front?.processIdentifier == pid { frontmost = true }
    if landed && frontmost { break }
    usleep(200_000)
}

let front = NSWorkspace.shared.frontmostApplication
let frontPID = front?.processIdentifier ?? 0
let appName = front?.localizedName ?? "?"
print("switch=\(landed ? "ok" : "fail") current=\(current()) expected=\(target) "
    + "frontmost=\(frontmost ? "ok" : "fail") pid=\(frontPID) expected=\(pid) app=\(appName)")

if !landed { exit(1) }
if !frontmost { exit(2) }
exit(0)
