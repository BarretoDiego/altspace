// SPDX-License-Identifier: GPL-3.0-or-later
// Picks focus-test candidates: one window per non-current Space whose app is a real
// (.regular) app. The lead's tools/verify-focus.swift picked any window and failed when
// the only window belonged to a background/accessory app, which never becomes frontmost.
// This helper filters by NSRunningApplication.activationPolicy and reads live topology,
// so state.json being a few hundred milliseconds stale cannot produce a false negative.
//
// Usage: space-candidates
// Output: tab-separated, one line per Space:
//   candidate <spaceID> <displayUUID> <number> <pid> <app> <title>
//   skip      <spaceID> <displayUUID> <number> <reason>

import Foundation
import AppKit
import CoreGraphics

// MARK: - Live Space topology (same SkyLight calls as Sources/AltSpace/CGS.swift)

typealias CGSConnectionID = UInt32
let skyPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
guard let sky = dlopen(skyPath, RTLD_NOW) else {
    FileHandle.standardError.write(Data("space-candidates: no SkyLight\n".utf8))
    exit(2)
}
func symbol<T>(_ name: String) -> T? {
    guard let pointer = dlsym(sky, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}
guard let mainConnection: @convention(c) () -> CGSConnectionID = symbol("SLSMainConnectionID"),
      let copyDisplays: @convention(c) (CGSConnectionID) -> CFArray = symbol("CGSCopyManagedDisplaySpaces") else {
    FileHandle.standardError.write(Data("space-candidates: missing SkyLight symbol\n".utf8))
    exit(2)
}
let connection = mainConnection()
let liveDisplays = copyDisplays(connection) as? [[String: Any]] ?? []

var liveCurrent: [String: UInt64] = [:]
for display in liveDisplays {
    guard let uuid = display["Display Identifier"] as? String else { continue }
    let current = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value ?? 0
    liveCurrent[uuid] = current
}

// MARK: - Mirror written by the app

let stateURL = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/AltSpace/state.json")
guard let data = try? Data(contentsOf: stateURL),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let displays = root["displays"] as? [[String: Any]] else {
    FileHandle.standardError.write(Data("space-candidates: state.json missing — start AltSpace and open a panel once\n".utf8))
    exit(2)
}

func clean(_ value: String) -> String {
    value.replacingOccurrences(of: "\t", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
}

var seen = Set<UInt64>()
for display in displays {
    guard let uuid = display["uuid"] as? String,
          let spaces = display["spaces"] as? [[String: Any]] else { continue }
    for space in spaces {
        guard let id = (space["id"] as? NSNumber)?.uint64Value,
              let number = space["number"] as? Int else { continue }
        guard !seen.contains(id) else { continue }
        seen.insert(id)

        let current = liveCurrent[uuid] ?? 0
        guard current != id else { continue }

        let windows = space["windows"] as? [[String: Any]] ?? []
        var chosen: (pid: Int, app: String, title: String)?
        var regularWithoutTitle = false

        for window in windows {
            guard let pidNumber = window["pid"] as? NSNumber else { continue }
            let pid = pidNumber.int32Value
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }
            let title = (window["title"] as? String) ?? ""
            if title.isEmpty {
                regularWithoutTitle = true
                continue
            }
            chosen = (Int(pid), (window["app"] as? String) ?? app.localizedName ?? "?", title)
            break
        }

        if let chosen {
            print("candidate\t\(id)\t\(uuid)\t\(number)\t\(chosen.pid)\t\(clean(chosen.app))\t\(clean(chosen.title))")
        } else {
            let reason = regularWithoutTitle ? "no-titled-window" : "no-regular-app-window"
            print("skip\t\(id)\t\(uuid)\t\(number)\t\(reason)")
        }
    }
}
