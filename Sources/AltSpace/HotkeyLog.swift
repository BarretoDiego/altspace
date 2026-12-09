import Foundation

/// Tiny append-only log used by the shortcut self-check in tests and during support.
enum HotkeyLog {
    static func write(_ message: String) {
        // Always on, capped: a shortcut that "does nothing" must leave a trace.
        let url = URL(fileURLWithPath: "/tmp/altspace-hotkeys.log")
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: true)
        lines.append(Substring(line.trimmingCharacters(in: .newlines)))
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        try? (lines.joined(separator: "\n") + "\n").data(using: .utf8)?.write(to: url)
    }
}
