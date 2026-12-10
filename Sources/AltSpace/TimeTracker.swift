// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// Time spent per Space, accumulated while AltSpace runs.
///
/// A Space is identified by `displayUUID#number` (the same key `Store` uses), so the numbers
/// survive the WindowServer re-numbering Spaces at login. Seconds are credited to every display
/// currently on screen: with two monitors each visible Space earns its second, which makes the
/// number "time this Space was visible" rather than "time the keyboard was here".
///
/// All state lives on one serial queue; the 1 s timer runs there, so nothing heavy touches the
/// main thread. The file is written atomically every 30 s and on `stop()`.
final class TimeTracker {
    static let shared = TimeTracker()

    // MARK: - Persisted shape

    private struct Usage: Codable {
        /// Lifetime seconds for this Space.
        var total: Double = 0
        /// Local day (`yyyy-MM-dd`) → seconds, so "today" and rolling windows survive restarts.
        var days: [String: Double] = [:]
    }

    private struct UsageFile: Codable {
        var version = 1
        var records: [String: Usage] = [:]
    }

    // MARK: - Configuration

    /// Write cadence; the tick is 1 s, so at most 30 ticks are lost if the process is killed.
    static let flushInterval: TimeInterval = 30
    /// Old day buckets are dropped so the file cannot grow without bound.
    static let retentionDays = 60
    /// A tick that arrives after the machine slept or the process was suspended must not be
    /// credited as hours on whatever Space happened to be current when it woke.
    private static let maxTickCredit: TimeInterval = 5

    let directory: URL
    private let url: URL
    private let queue = DispatchQueue(label: "app.altspace.timetracker")
    private let calendar: Calendar

    // MARK: - State (queue-owned)

    private var records: [String: Usage] = [:]
    private var currentKeys: [String] = []
    private var lastTick = Date()
    private var sleeping = false
    private var secondsSinceFlush: TimeInterval = 0
    private var tickCount = 0
    private var timer: DispatchSourceTimer?
    private var observerTokens: [NSObjectProtocol] = []

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AltSpace", isDirectory: true)
    }

    init(directory: URL = TimeTracker.defaultDirectory) {
        self.directory = directory
        self.url = directory.appendingPathComponent("usage.json")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        self.calendar = calendar
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        records = load()
    }

    // MARK: - Lifecycle

    /// Starts the tick and the Space-change observer. Safe to call twice.
    func start() {
        queue.sync {
            guard timer == nil else { return }
            lastTick = Date()
            sleeping = false
            refreshCurrentKeysLocked()
            installObserversLocked()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: .seconds(1), leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in self?.tickLocked() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stops the timer, removes every observer and flushes the partial interval.
    func stop() {
        queue.sync {
            accrueLocked(upTo: Date())
            sleeping = false
            timer?.setEventHandler {}
            timer?.cancel()
            timer = nil
            removeObserversLocked()
            persistLocked()
        }
    }

    deinit {
        timer?.cancel()
        timer = nil
        removeObserversLocked()
    }

    // MARK: - Read

    /// Whole seconds for one Space. `today == false` returns the lifetime total.
    func seconds(onSpace key: String, today: Bool) -> Int {
        queue.sync { secondsLocked(onSpace: key, today: today, now: Date()) }
    }

    /// Whole seconds over the last `days` local days (1 == today, 7 == today plus six before).
    func seconds(onSpace key: String, lastDays days: Int) -> Int {
        guard days > 0 else { return 0 }
        return queue.sync {
            let now = Date()
            var total: Double = 0
            for offset in 0..<days {
                guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
                total += records[key]?.days[dayKey(date)] ?? 0
            }
            total += liveSecondsLocked(for: key, now: now)
            return max(0, Int(total.rounded(.down)))
        }
    }

    func formatted(onSpace key: String, today: Bool) -> String {
        Self.format(seconds(onSpace: key, today: today))
    }

    func formatted(onSpace key: String, lastDays days: Int) -> String {
        Self.format(seconds(onSpace: key, lastDays: days))
    }

    /// Every known Space, biggest lifetime first.
    func summary() -> [(key: String, today: Int, total: Int)] {
        queue.sync { () -> [(key: String, today: Int, total: Int)] in
            let now = Date()
            let live = liveSecondsLocked(now: now)
            var keys = Set(records.keys)
            keys.formUnion(currentKeys)
            var out: [(key: String, today: Int, total: Int)] = []
            for key in keys {
                let today = (records[key]?.days[dayKey(now)] ?? 0) + (live[key] ?? 0)
                let total = (records[key]?.total ?? 0) + (live[key] ?? 0)
                if total > 0 {
                    out.append((key: key, today: Int(today.rounded(.down)),
                                total: Int(total.rounded(.down))))
                }
            }
            return out.sorted { $0.total > $1.total }
        }
    }

    static func format(_ seconds: Int) -> String {
        let value = max(0, seconds)
        if value == 0 { return "0m" }
        if value < 60 { return "\(value)s" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes)m" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    // MARK: - Test hooks (internal, used by selfCheck)

    func record(seconds: Double, onSpace key: String, at date: Date) {
        guard seconds > 0, !key.isEmpty else { return }
        queue.sync { addLocked(seconds: seconds, key: key, day: dayKey(date)) }
    }

    func flush() {
        queue.sync { persistLocked() }
    }

    // MARK: - Tick / Space tracking

    private func tickLocked() {
        accrueLocked(upTo: Date())
        tickCount += 1
        // Topology can change without a notification (unplugged display, login), so re-read it
        // on the flush boundary as a backstop.
        if tickCount % Int(Self.flushInterval) == 0 {
            refreshCurrentKeysLocked()
        }
    }

    private func accrueLocked(upTo now: Date) {
        let delta = now.timeIntervalSince(lastTick)
        lastTick = now
        guard !sleeping, delta > 0, !currentKeys.isEmpty else { return }
        let credit = min(delta, Self.maxTickCredit)
        let day = dayKey(now)
        for key in currentKeys {
            addLocked(seconds: credit, key: key, day: day)
        }
        secondsSinceFlush += credit
        if secondsSinceFlush >= Self.flushInterval {
            secondsSinceFlush = 0
            persistLocked()
        }
    }

    private func spaceChangedLocked() {
        accrueLocked(upTo: Date())
        refreshCurrentKeysLocked()
    }

    private func refreshCurrentKeysLocked() {
        let displays = CGS.shared.displays()
        let spaces = CGS.shared.spaces()
        var keys: [String] = []
        for display in displays {
            if let space = spaces.first(where: { $0.id == display.currentSpaceID }) {
                keys.append(space.key)
            }
        }
        currentKeys = Array(Set(keys)).sorted()
    }

    private func willSleepLocked() {
        accrueLocked(upTo: Date())
        sleeping = true
        persistLocked()
    }

    private func didWakeLocked() {
        lastTick = Date()
        sleeping = false
        refreshCurrentKeysLocked()
    }

    private func addLocked(seconds: Double, key: String, day: String) {
        var usage = records[key] ?? Usage()
        usage.total += seconds
        usage.days[day, default: 0] += seconds
        records[key] = usage
    }

    private func secondsLocked(onSpace key: String, today: Bool, now: Date) -> Int {
        guard let usage = records[key] else {
            return Int(liveSecondsLocked(for: key, now: now).rounded(.down))
        }
        var value = today ? (usage.days[dayKey(now)] ?? 0) : usage.total
        value += liveSecondsLocked(for: key, now: now)
        return max(0, Int(value.rounded(.down)))
    }

    /// Seconds earned since the last tick, so reads are fresh between ticks.
    private func liveSecondsLocked(for key: String, now: Date) -> Double {
        guard currentKeys.contains(key), !sleeping else { return 0 }
        return max(0, min(now.timeIntervalSince(lastTick), Self.maxTickCredit))
    }

    private func liveSecondsLocked(now: Date) -> [String: Double] {
        guard !sleeping else { return [:] }
        let value = max(0, min(now.timeIntervalSince(lastTick), Self.maxTickCredit))
        var out: [String: Double] = [:]
        for key in currentKeys { out[key] = value }
        return out
    }

    // MARK: - Observers

    private func installObserversLocked() {
        guard observerTokens.isEmpty else { return }
        let onSpaceChange: (Notification) -> Void = { [weak self] _ in
            self?.queue.async { self?.spaceChangedLocked() }
        }
        // NSWorkspace posts to its own centre; some builds also forward to `.default`. Listening
        // on both costs nothing and fixes the "tracker never moves" failure on those builds.
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil,
            using: onSpaceChange))
        observerTokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil,
            using: onSpaceChange))
        observerTokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.queue.async { self?.willSleepLocked() } })
        observerTokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.queue.async { self?.didWakeLocked() } })
    }

    private func removeObserversLocked() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    // MARK: - Persistence

    private func load() -> [String: Usage] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        guard let decoded = try? JSONDecoder().decode(UsageFile.self, from: data) else {
            // Never crash and never silently truncate: move the unreadable file aside so the next
            // flush starts clean while the original stays available for inspection.
            let backup = directory.appendingPathComponent(
                "usage.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            return [:]
        }
        return SpaceKeys.migrate(decoded.records, spaces: CGS.shared.spaces())
    }

    private func persistLocked() {
        pruneLocked()
        let payload = UsageFile(records: records)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            // Keep running from memory; the next 30 s tick retries.
        }
    }

    private func pruneLocked(now: Date = Date()) {
        guard let cutoffDate = calendar.date(byAdding: .day, value: -Self.retentionDays, to: now) else { return }
        let cutoff = dayKey(cutoffDate)
        for key in Array(records.keys) {
            guard var usage = records[key] else { continue }
            usage.days = usage.days.filter { $0.key >= cutoff }
            if usage.total <= 0 && usage.days.isEmpty {
                records.removeValue(forKey: key)
            } else {
                records[key] = usage
            }
        }
    }

    private func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - Self check

    /// Round-trips the store and the day buckets against a throwaway directory.
    /// Returns human-readable problems; empty means healthy.
    static func selfCheck() -> [String] {
        var problems: [String] = []
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("altspace-selfcheck-time-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let tracker = TimeTracker(directory: directory)
        let now = Date()
        let key = "display-uuid#1"
        tracker.record(seconds: 90, onSpace: key, at: now)
        tracker.record(seconds: 30, onSpace: key, at: now.addingTimeInterval(-8 * 86_400))
        tracker.flush()

        let reopened = TimeTracker(directory: directory)
        if reopened.seconds(onSpace: key, today: true) != 90 {
            problems.append("today did not survive the round trip (got \(reopened.seconds(onSpace: key, today: true)), want 90)")
        }
        if reopened.seconds(onSpace: key, today: false) != 120 {
            problems.append("total did not survive the round trip (got \(reopened.seconds(onSpace: key, today: false)), want 120)")
        }
        if reopened.seconds(onSpace: key, lastDays: 7) != 90 {
            problems.append("7-day window is wrong (got \(reopened.seconds(onSpace: key, lastDays: 7)), want 90)")
        }
        if TimeTracker.format(0) != "0m" || TimeTracker.format(45) != "45s" ||
            TimeTracker.format(600) != "10m" || TimeTracker.format(5_400) != "1h 30m" {
            problems.append("formatting is inconsistent")
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("usage.json")),
           (try? JSONSerialization.jsonObject(with: data)) == nil {
            problems.append("usage.json is not valid JSON after an atomic write")
        } else if !FileManager.default.fileExists(atPath: directory.appendingPathComponent("usage.json").path) {
            problems.append("usage.json was not written")
        }

        // A corrupt file must produce an empty tracker, not a crash.
        try? Data("this is not json".utf8).write(to: directory.appendingPathComponent("usage.json"))
        let corrupted = TimeTracker(directory: directory)
        if corrupted.seconds(onSpace: key, today: false) != 0 {
            problems.append("a corrupt usage.json leaked old data instead of starting clean")
        }
        if corrupted.summary().contains(where: { $0.total > 0 }) {
            problems.append("a corrupt usage.json produced a non-empty summary")
        }

        return problems
    }
}
