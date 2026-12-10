// SPDX-License-Identifier: GPL-3.0-or-later
// Proves the one thing that matters when picking a window: you land on the Space it lives on.
//   swift tools/verify-focus.swift
import Foundation
import AppKit
import CoreGraphics

let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)!
func sym<T>(_ name: String) -> T { unsafeBitCast(dlsym(sky, name)!, to: T.self) }
let mainConn: @convention(c) () -> UInt32 = sym("SLSMainConnectionID")
let copySpaces: @convention(c) (UInt32) -> CFArray = sym("CGSCopyManagedDisplaySpaces")
let setSpace: @convention(c) (UInt32, CFString, UInt64) -> Int32 = sym("SLSManagedDisplaySetCurrentSpace")
let cid = mainConn()

struct Display { let uuid: String; let current: UInt64; let ids: [UInt64] }

func topology() -> [Display] {
    let raw = copySpaces(cid) as? [[String: Any]] ?? []
    return raw.compactMap { d in
        guard let uuid = d["Display Identifier"] as? String,
              let spaces = d["Spaces"] as? [[String: Any]] else { return nil }
        return Display(uuid: uuid,
                       current: ((d["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value ?? 0,
                       ids: spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value })
    }
}

func current(on display: String) -> UInt64 { topology().first { $0.uuid == display }?.current ?? 0 }

// Read the mirror the app writes, so the test sees the same Space numbers the app does.
let stateURL = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/AltSpace/state.json")
guard let data = try? Data(contentsOf: stateURL),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let displays = root["displays"] as? [[String: Any]] else {
    print("state.json missing — start AltSpace and open the overview once")
    exit(2)
}

struct Candidate { let spaceID: UInt64; let number: Int; let display: String; let pid: Int; let title: String; let app: String }

var candidates: [Candidate] = []
for display in displays {
    guard let uuid = display["uuid"] as? String,
          let spaces = display["spaces"] as? [[String: Any]] else { continue }
    for space in spaces {
        let isCurrent = space["isCurrent"] as? Bool ?? false
        guard !isCurrent,
              let id = (space["id"] as? NSNumber)?.uint64Value,
              let number = space["number"] as? Int,
              let windows = space["windows"] as? [[String: Any]],
              let window = windows.first(where: { candidate in
                  guard let pid = (candidate["pid"] as? NSNumber)?.int32Value,
                        (candidate["title"] as? String)?.isEmpty == false else { return false }
                  return NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
              }),
              let pid = (window["pid"] as? NSNumber)?.intValue else { continue }
        candidates.append(Candidate(spaceID: id, number: number, display: uuid, pid: pid,
                                    title: window["title"] as? String ?? "",
                                    app: window["app"] as? String ?? "?"))
    }
}

guard let target = candidates.first else {
    print("No window on another Space to test with — open an app on another Space first")
    exit(2)
}
print("target: Space \(target.number) on \(target.display.prefix(8)) — \(target.app): \(target.title.prefix(50))")

let original = topology().map { ($0.uuid, $0.current) }
var failures = 0

// 1. The window is not on the visible Space to begin with.
if current(on: target.display) == target.spaceID {
    print("skip: target Space is already visible")
} else {
    // 2. Ask the app to focus it, exactly as the switcher does.
    var components = URLComponents()
    components.scheme = "altspace"
    components.host = "focus-window"
    components.queryItems = [
        URLQueryItem(name: "pid", value: String(target.pid)),
        URLQueryItem(name: "title", value: target.title),
    ]
    guard let url = components.url else { exit(2) }
    NSWorkspace.shared.open(url)
    usleep(1_500_000)

    let landed = current(on: target.display) == target.spaceID
    print(landed ? "  PASS  landed on the window's Space"
                 : "  FAIL  stayed on \(current(on: target.display)), wanted \(target.spaceID)")
    if !landed { failures += 1 }

    let front = NSWorkspace.shared.frontmostApplication
    let frontOK = front?.processIdentifier == pid_t(target.pid)
    print(frontOK ? "  PASS  the window's app is frontmost (\(front?.localizedName ?? "?"))"
                  : "  FAIL  frontmost is \(front?.localizedName ?? "?")")
    if !frontOK { failures += 1 }
}

for (uuid, id) in original { _ = setSpace(cid, uuid as CFString, id) }
print(failures == 0 ? "focus verified" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
