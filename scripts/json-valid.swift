// SPDX-License-Identifier: GPL-3.0-or-later
// Validates a JSON file with Foundation and reports its shape.
// Used by scripts/qa.sh: plutil does not accept JSON on every macOS version,
// and QA must not depend on Homebrew/mise tools.
//
// Usage: json-valid <file>
// Prints "ok keys=<n>" and exits 0, or prints the decode error and exits 1.

import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: json-valid <file>\n".utf8))
    exit(2)
}
let url = URL(fileURLWithPath: arguments[1])
do {
    let data = try Data(contentsOf: url)
    let object = try JSONSerialization.jsonObject(with: data, options: [])
    if let dictionary = object as? [String: Any] {
        print("ok keys=\(dictionary.count)")
    } else {
        print("ok keys=0 type=\(type(of: object))")
    }
    exit(0)
} catch {
    FileHandle.standardError.write(Data("invalid: \(error)\n".utf8))
    exit(1)
}
