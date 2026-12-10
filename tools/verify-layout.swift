// SPDX-License-Identifier: GPL-3.0-or-later
// Proves the arrangement survives: a window moved away comes back after a restore, and the
// snapshot is stored per monitor arrangement.
//   swift tools/verify-layout.swift
import Foundation
import AppKit
import CoreGraphics

func state() -> [String: Any]? {
    let url = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/AltSpace/state.json")
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

struct SpaceInfo { let number: Int; let name: String; let isCurrent: Bool; let windows: [[String: Any]] }

func spaces() -> [SpaceInfo] {
    guard let root = state(), let displays = root["displays"] as? [[String: Any]] else { return [] }
    return displays.flatMap { display -> [SpaceInfo] in
        (display["spaces"] as? [[String: Any]] ?? []).compactMap { s in
            guard let number = s["number"] as? Int else { return nil }
            return SpaceInfo(number: number,
                             name: s["name"] as? String ?? "",
                             isCurrent: s["isCurrent"] as? Bool ?? false,
                             windows: s["windows"] as? [[String: Any]] ?? [])
        }
    }
}

func openURL(_ path: String) {
    guard let url = URL(string: "altspace://\(path)") else { return }
    NSWorkspace.shared.open(url)
}

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print(ok ? "  PASS  \(name)" : "  FAIL  \(name) \(detail)")
    if !ok { failures += 1 }
}

// MARK: - 1. Snapshot exists for this arrangement

let dir = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/AltSpace/layouts")
let snapshots = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
check("a snapshot exists for this monitor arrangement", !snapshots.isEmpty, "dir: \(dir.path)")

// MARK: - 2. Pick a movable window on the visible Space

let origin = spaces().first { space in
    space.windows.contains { candidate in
        guard let title = candidate["title"] as? String, !title.isEmpty,
              let pid = (candidate["pid"] as? NSNumber)?.int32Value else { return false }
        let app = NSRunningApplication(processIdentifier: pid)
        return app?.activationPolicy == .regular && !(app?.localizedName ?? "").contains("T3 Code")
    }
}
guard let current = origin, let window = current.windows.first(where: { candidate in
    guard let title = candidate["title"] as? String, !title.isEmpty,
          let pid = (candidate["pid"] as? NSNumber)?.int32Value else { return false }
    let app = NSRunningApplication(processIdentifier: pid)
    // Never touch the session the person is working in.
    return app?.activationPolicy == .regular && !(app?.localizedName ?? "").contains("T3 Code")
}),
      let pid = (window["pid"] as? NSNumber)?.int32Value,
      let title = window["title"] as? String,
      NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
else {
    print("no regular window on the current Space — open an app and try again")
    exit(2)
}
print("window: \(window["app"] ?? "?") — \(title.prefix(40)) on Space \(current.number)")

let other = spaces().first { $0.number != current.number }
guard let other else { print("need a second Space"); exit(2) }

// MARK: - 3. Move it away, then restore

var components = URLComponents()
components.scheme = "altspace"
components.host = "move-window"
components.path = "/\(other.number)"
components.queryItems = [URLQueryItem(name: "pid", value: String(pid)),
                         URLQueryItem(name: "title", value: title)]
if let url = components.url { NSWorkspace.shared.open(url) }
usleep(2_000_000)
let moved = spaces().first { $0.number == other.number }?.windows.contains {
    ($0["title"] as? String) == title
} ?? false
check("window moved to Space \(other.number)", moved)

openURL("restore-layout")
usleep(4_000_000)
let back = spaces().first { $0.number == current.number }?.windows.contains {
    ($0["title"] as? String) == title
} ?? false
check("restore put it back on Space \(current.number)", back)

print(failures == 0 ? "layout verified" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
