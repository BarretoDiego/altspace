// SPDX-License-Identifier: GPL-3.0-or-later
// Small AppKit probe used by the QA suite for things CGWindowList cannot answer:
// which app is frontmost, its activation policy, and re-activating the app that was
// frontmost before the suite changed Spaces.
//
// Usage:
//   app-info frontmost            -> pid=123 name=… bundle=…
//   app-info policy <pid>         -> pid=123 policy=regular|accessory|prohibited|unknown
//   app-info activate <pid>       -> pid=123 activated=true|false

import Foundation
import AppKit

let arguments = CommandLine.arguments
let command = arguments.count > 1 ? arguments[1] : ""

func policyName(_ policy: NSApplication.ActivationPolicy) -> String {
    switch policy {
    case .regular: return "regular"
    case .accessory: return "accessory"
    case .prohibited: return "prohibited"
    @unknown default: return "unknown"
    }
}

switch command {
case "frontmost":
    guard let app = NSWorkspace.shared.frontmostApplication else {
        print("pid=0 name=? bundle=?")
        exit(0)
    }
    print("pid=\(app.processIdentifier) name=\(app.localizedName ?? "?") bundle=\(app.bundleIdentifier ?? "?")")

case "policy":
    guard arguments.count >= 3, let pid = Int32(arguments[2]) else {
        FileHandle.standardError.write(Data("usage: app-info policy <pid>\n".utf8))
        exit(2)
    }
    guard let app = NSRunningApplication(processIdentifier: pid) else {
        print("pid=\(pid) policy=unknown")
        exit(0)
    }
    print("pid=\(pid) policy=\(policyName(app.activationPolicy)) name=\(app.localizedName ?? "?")")

case "activate":
    guard arguments.count >= 3, let pid = Int32(arguments[2]) else {
        FileHandle.standardError.write(Data("usage: app-info activate <pid>\n".utf8))
        exit(2)
    }
    guard let app = NSRunningApplication(processIdentifier: pid) else {
        print("pid=\(pid) activated=false")
        exit(0)
    }
    let ok = app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    print("pid=\(pid) activated=\(ok)")
    usleep(400_000)

default:
    FileHandle.standardError.write(Data("usage: app-info frontmost|policy <pid>|activate <pid>\n".utf8))
    exit(2)
}
