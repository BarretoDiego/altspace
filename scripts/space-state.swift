// SPDX-License-Identifier: GPL-3.0-or-later
// Reads (and optionally switches) macOS Spaces through SkyLight, the same private API
// Sources/AltSpace/CGS.swift uses. It exists so the QA suite can observe the Space state
// without touching the SwiftPM executable, and without a second copy of the app's logic.
//
// Usage:
//   swift scripts/space-state.swift dump
//   swift scripts/space-state.swift switch <displayUUID> <spaceID>
//
// dump output (one record per display, stable enough to parse with sed/awk):
//   displays=2 spaces=6
//   display uuid=<UUID> current=<id64> spaces=<id64,id64,...>
// switch output:
//   switch=<SLS return code> now=<id64>

import Foundation
import CoreGraphics

typealias CGSConnectionID = UInt32

let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
guard let handle = dlopen(path, RTLD_NOW) else {
    FileHandle.standardError.write(Data("space-state: no SkyLight\n".utf8))
    exit(2)
}

func symbol<T>(_ name: String) -> T? {
    guard let p = dlsym(handle, name) else { return nil }
    return unsafeBitCast(p, to: T.self)
}

guard
    let mainConnection: @convention(c) () -> CGSConnectionID = symbol("SLSMainConnectionID"),
    let copyDisplays: @convention(c) (CGSConnectionID) -> CFArray = symbol("CGSCopyManagedDisplaySpaces"),
    let getCurrent: @convention(c) (CGSConnectionID, CFString) -> UInt64 = symbol("CGSManagedDisplayGetCurrentSpace"),
    let setCurrent: @convention(c) (CGSConnectionID, CFString, UInt64) -> Int32 = symbol("SLSManagedDisplaySetCurrentSpace")
else {
    FileHandle.standardError.write(Data("space-state: missing SkyLight symbol\n".utf8))
    exit(2)
}

let connection = mainConnection()
let displays = copyDisplays(connection) as? [[String: Any]] ?? []

func spaceIDs(_ display: [String: Any]) -> [UInt64] {
    (display["Spaces"] as? [[String: Any]] ?? []).compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
}

func uuid(_ display: [String: Any]) -> String {
    display["Display Identifier"] as? String ?? "?"
}

func currentSpace(_ display: [String: Any]) -> UInt64 {
    ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value
        ?? getCurrent(connection, uuid(display) as CFString)
}

let arguments = CommandLine.arguments
let command = arguments.count > 1 ? arguments[1] : "dump"

switch command {
case "dump":
    let total = displays.reduce(0) { $0 + spaceIDs($1).count }
    print("displays=\(displays.count) spaces=\(total)")
    for display in displays {
        let ids = spaceIDs(display).map(String.init).joined(separator: ",")
        print("display uuid=\(uuid(display)) current=\(currentSpace(display)) spaces=\(ids)")
    }

case "switch":
    guard arguments.count >= 4, let target = UInt64(arguments[3]) else {
        FileHandle.standardError.write(Data("usage: space-state switch <displayUUID> <spaceID>\n".utf8))
        exit(2)
    }
    let display = arguments[2]
    let result = setCurrent(connection, display as CFString, target)
    usleep(600_000)
    print("switch=\(result) now=\(getCurrent(connection, display as CFString))")

default:
    FileHandle.standardError.write(Data("usage: space-state [dump|switch <displayUUID> <spaceID>]\n".utf8))
    exit(2)
}
