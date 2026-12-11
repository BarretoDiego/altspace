// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// One AltSpace process per machine, enforced two independent ways.
///
/// A lock file alone is not enough: if the file is deleted while the app runs (a script, a
/// cleanup, another copy of the app), a second process creates a *new* inode and both run —
/// two event taps, two menu-bar items, panels fighting each other. So before trusting the lock,
/// we look for another live process running the same binary name and refuse if one exists.
enum SingleInstance {
    private static var descriptor: Int32 = -1
    private static var lockURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/AltSpace/instance.lock")
    }

    /// Command-line modes allowed to run beside the app: short-lived tools and the watchdog.
    /// Every flag here must be handled in `main.swift` and exit; a listed flag that nothing
    /// handles would start a full second app.
    static func isCompanionMode(_ arguments: [String]) -> Bool {
        let companions = [
            "--doctor", "--selftest", "--windows-selftest", "--environments-selftest",
            "--expose-selftest", "--takeover-selftest", "--switcher-selftest", "--appearance-snapshots",
            "--mission-control-selftest", "--mission-control-snapshots", "--overview-selftest",
            "--l10n-selftest", "--launchpad-selftest", "--native-takeover-watchdog",
            "--render-screenshots",
        ]
        return arguments.contains { companions.contains($0) }
    }

    // MARK: - Second launch

    private static let showSettingsNotification = Notification.Name("app.altspace.AltSpace.showSettings")

    /// Asks the running instance (same user) to show its Settings window.
    static func notifyRunningInstance() {
        DistributedNotificationCenter.default().postNotificationName(
            showSettingsNotification, object: String(getuid()), userInfo: nil, deliverImmediately: true)
    }

    /// Installed by the running app: a refused second launch brings Settings forward.
    static func observeSecondLaunch(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: showSettingsNotification, object: String(getuid()), queue: .main) { _ in handler() }
    }

    /// True when this process owns the machine. Called once, first thing in `main`.
    static func acquire(arguments: [String] = CommandLine.arguments) -> Bool {
        guard !isCompanionMode(arguments) else { return true }

        if let other = otherInstance() {
            HotkeyLog.write("second instance refused: pid \(other) is already running")
            return false
        }

        try? FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return true }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        _ = ftruncate(fd, 0)
        let pid = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pid.data(using: .utf8)?.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        descriptor = fd
        return true
    }

    /// PID recorded by the process that owns the lock, for a useful message.
    static var ownerPID: pid_t? {
        guard let text = try? String(contentsOf: lockURL, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Process scan

    /// Another live process whose executable is named like ours, excluding ourselves.
    /// This survives the lock file being deleted, which is exactly what happened when a test
    /// harness removed it and started a second copy.
    static func otherInstance() -> pid_t? {
        let mine = ProcessInfo.processInfo.processIdentifier
        let myUID = getuid()
        let myName = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .lastPathComponent
        guard !myName.isEmpty else { return nil }

        for pid in allPIDs() where pid != mine {
            // Another user's AltSpace (fast user switching) owns *their* session, not ours.
            guard owner(of: pid) == myUID else { continue }
            guard let path = executablePath(of: pid) else { continue }
            guard (path as NSString).lastPathComponent == myName else { continue }
            // The watchdog is spawned by us and must be able to start; it never takes the lock.
            if let arguments = arguments(of: pid), arguments.contains("--native-takeover-watchdog") { continue }
            if isCompanionMode(arguments(of: pid) ?? []) { continue }
            return pid
        }
        return nil
    }

    private static func allPIDs() -> [pid_t] {
        let estimated = 4096
        var pids = [pid_t](repeating: 0, count: estimated)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(estimated * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }

    private static func owner(of pid: pid_t) -> uid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_uid
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func arguments(of pid: pid_t) -> [String]? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 4, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctl(&query, 4, &buffer, &size, nil, 0) == 0 else { return nil }
        // argc, then the executable path, then the arguments, each NUL-terminated.
        let bytes = buffer.withUnsafeBytes { Array($0.prefix(size)) }
        guard bytes.count > MemoryLayout<Int32>.size else { return nil }
        var index = MemoryLayout<Int32>.size
        func nextString() -> String? {
            guard index < bytes.count else { return nil }
            var end = index
            while end < bytes.count && bytes[end] != 0 { end += 1 }
            defer { index = end + 1 }
            return String(decoding: bytes[index..<end], as: UTF8.self)
        }
        let argc = bytes.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        _ = nextString()   // executable path, then NUL padding up to argv[0]
        while index < bytes.count && bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, let value = nextString() { arguments.append(value) }
        return arguments
    }
}
