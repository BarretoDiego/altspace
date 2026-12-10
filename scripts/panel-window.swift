// SPDX-License-Identifier: GPL-3.0-or-later
// Lists the on-screen windows a process owns, largest first, so the QA scripts can
// capture one panel exactly (screencapture -l) instead of guessing which display it is on.
//
// Usage: panel-window <pid>
// Output: one line per window, "wid=<id> layer=<n> width=<w> height=<h>", largest first.

import Foundation
import CoreGraphics

let arguments = CommandLine.arguments
guard arguments.count == 2, let pid = Int32(arguments[1]) else {
    FileHandle.standardError.write(Data("usage: panel-window <pid>\n".utf8))
    exit(2)
}

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
var rows: [(area: Double, line: String)] = []
for window in list {
    guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
          let wid = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
          let bounds = window[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: bounds),
          frame.width >= 200, frame.height >= 150
    else { continue }
    let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
    rows.append((Double(frame.width * frame.height),
                 "wid=\(wid) layer=\(layer) width=\(Int(frame.width)) height=\(Int(frame.height))"))
}

for row in rows.sorted(by: { $0.area > $1.area }) {
    print(row.line)
}
