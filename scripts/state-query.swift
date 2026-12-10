// SPDX-License-Identifier: GPL-3.0-or-later
// Reads the app's two JSON mirrors for the QA suite without plutil (whose key-path syntax
// rejects keys containing "#", the exact shape Store uses: <displayUUID>#<number>).
//
// Usage:
//   state-query space-name <globalNumber>        # name in state.json
//   state-query spaces-name <displayUUID> <n>    # name in spaces.json (empty when absent)
//   state-query current-number                   # global number of the current Space
//   state-query urlencode <text>                 # percent-encoding for altspace:// query
//   state-query equal <fileA> <fileB>            # semantic JSON equality (exit 0/1)
// Exit: 0 ok · 1 not found / different · 2 usage / unreadable

import Foundation

let arguments = CommandLine.arguments
let stateURL = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/AltSpace/state.json")
let spacesURL = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/AltSpace/spaces.json")

func object(at url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return root
}

func spaces(in root: [String: Any]?) -> [[String: Any]] {
    let displays = root?["displays"] as? [[String: Any]] ?? []
    return displays.flatMap { $0["spaces"] as? [[String: Any]] ?? [] }
}

let command = arguments.count > 1 ? arguments[1] : ""

switch command {
case "space-name":
    guard arguments.count >= 3, let number = Int(arguments[2]),
          let root = object(at: stateURL) else { exit(2) }
    let match = spaces(in: root).first { ($0["number"] as? Int) == number }
    print((match?["name"] as? String) ?? "")
    exit(match == nil ? 1 : 0)

case "spaces-name":
    guard arguments.count >= 4, let number = Int(arguments[3]),
          let root = object(at: spacesURL) else { exit(2) }
    let key = "\(arguments[2])#\(number)"
    guard let entry = root[key] as? [String: Any] else { exit(1) }
    print((entry["name"] as? String) ?? "")
    exit(0)

case "current-number":
    guard let root = object(at: stateURL) else { exit(2) }
    guard let current = spaces(in: root).first(where: { ($0["isCurrent"] as? Bool) == true }),
          let number = current["number"] as? Int else { exit(1) }
    print(number)
    exit(0)

case "urlencode":
    guard arguments.count >= 3 else { exit(2) }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    print(arguments[2].addingPercentEncoding(withAllowedCharacters: allowed) ?? arguments[2])
    exit(0)

case "equal":
    guard arguments.count >= 4,
          let dataA = try? Data(contentsOf: URL(fileURLWithPath: arguments[2])),
          let dataB = try? Data(contentsOf: URL(fileURLWithPath: arguments[3])),
          let a = try? JSONSerialization.jsonObject(with: dataA),
          let b = try? JSONSerialization.jsonObject(with: dataB) else { exit(2) }
    exit((a as AnyObject).isEqual(b) ? 0 : 1)

default:
    FileHandle.standardError.write(Data("usage: state-query space-name|spaces-name|current-number|urlencode|equal …\n".utf8))
    exit(2)
}
