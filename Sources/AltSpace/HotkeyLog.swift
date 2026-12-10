// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Small support log: a shortcut that "does nothing" must leave a trace.
///
/// Lives in `~/Library/Logs/AltSpace/hotkeys.log` (mode 0600, never followed through a symlink),
/// appended on one background serial queue so no caller — event-tap callbacks included — ever
/// waits on disk. Rotates to `hotkeys.log.1` past 512 KB.
///
/// `write` is for events worth keeping (a binding fired, a takeover change). High-frequency
/// traces (every flagsChanged, every live-preview tick) go through `verbose`, which is dropped
/// unless `ALTSPACE_LOG_VERBOSE=1` or the `log.verbose` default is set.
enum HotkeyLog {
    static let url: URL = {
        let directory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/AltSpace")
        return directory.appendingPathComponent("hotkeys.log")
    }()

    static let isVerbose: Bool = ProcessInfo.processInfo.environment["ALTSPACE_LOG_VERBOSE"] == "1"
        || UserDefaults.standard.bool(forKey: "log.verbose")

    private static let queue = DispatchQueue(label: "app.altspace.hotkeylog", qos: .utility)
    private static let maxBytes: off_t = 512 * 1024
    private static var handle: FileHandle?

    static func write(_ message: String) {
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        queue.async { append(line) }
    }

    /// Per-event traces; free when verbose logging is off (the message is not even built).
    static func verbose(_ message: @autoclosure () -> String) {
        guard isVerbose else { return }
        write(message())
    }

    /// Waits for pending lines (tests, the watchdog before `exit`).
    static func flush() {
        queue.sync {}
    }

    // MARK: - Queue-only

    private static func append(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        if handle == nil { handle = open() }
        guard let handle else { return }
        guard (try? handle.write(contentsOf: data)) != nil else {
            try? handle.close()
            self.handle = nil
            return
        }
        if (try? handle.offset()).map({ off_t($0) >= maxBytes }) == true {
            try? handle.close()
            self.handle = nil
            let rotated = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: url, to: rotated)
        }
    }

    private static func open() -> FileHandle? {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // O_NOFOLLOW: a symlink planted at the log path is refused instead of written through.
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        _ = fchmod(fd, 0o600)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
