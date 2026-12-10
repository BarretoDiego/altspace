// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Window thumbnails captured straight from the WindowServer, downscaled and cached.
///
/// Only windows that are on screen right now (on each display's current Space) are ever captured:
/// the WindowServer hands back a black slab for a window on a hidden Space, and a black slab is not
/// a picture of that window. So every cached image is a real one, and a window that was never seen
/// has no image at all — `image(for:)` returns nil and the surfaces draw a ghost tile instead.
///
/// Captures run off the main thread. Results are published per window through `ThumbBox`, so a
/// thumbnail arriving re-renders only the one tile that shows it, not every card on screen.
///
/// Each capture is also measured: windows whose pixels are mostly transparent (invisible helper
/// windows, overlay windows with a small opaque area) are cropped to their opaque content, and
/// fully transparent ones are flagged so cards can leave them out instead of drawing an empty frame.
final class Thumbnails: ObservableObject {
    static let shared = Thumbnails()

    /// Bumped whenever a full (non-live) capture lands. The window switcher observes it.
    @Published private(set) var revision = 0

    struct Entry {
        let image: CGImage
        /// The opaque part of the window, normalised to 0…1 of the window frame (top-left origin).
        let content: CGRect
        /// Share of the window's pixels that are visibly opaque.
        let coverage: Double
        let at: Date
        /// Cheap content fingerprint, so a live pass that lands the same pixels publishes nothing.
        var hash: UInt64 = 0
        var isTransparent: Bool { coverage < 0.01 }
    }

    private var cache: [CGWindowID: Entry] = [:]
    private var boxes: [CGWindowID: ThumbBox] = [:]
    private var inFlight: Set<CGWindowID> = []
    /// Long enough that a 3-second refresh does not re-capture every window on the machine.
    private let ttl: TimeInterval = 4.0
    private let queue = DispatchQueue(label: "app.altspace.thumbs", qos: .userInitiated)
    private var warmTask: DispatchWorkItem?

    private init() {
        // Keep the cache warm: the window an app leaves in front when the person switches away is
        // still on screen at that moment, so its picture is good — and it is the one they will look
        // for in the overview later.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            self?.captureFrontWindow(of: app.processIdentifier)
        }
        // A Space only shows its windows while it is current. Take their pictures on arrival, once
        // the switch has settled, so they are already cached when that Space is left again.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.warmTask?.cancel()
            let task = DispatchWorkItem { self?.warmOnScreen() }
            self?.warmTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
        }
    }

    // MARK: - Reading (main thread)

    /// A good picture of the window, or nil when there is none (never seen on screen, or fully
    /// transparent). Surfaces draw `MissionControlGhostTile(window:compact:)` for nil.
    func image(for id: CGWindowID) -> CGImage? {
        guard let entry = cache[id], !entry.isTransparent else { return nil }
        return entry.image
    }

    func entry(for id: CGWindowID) -> Entry? { cache[id] }

    /// The observable slot for one window. Views hold it with `@ObservedObject`.
    func box(for id: CGWindowID) -> ThumbBox {
        if let box = boxes[id] { return box }
        let box = ThumbBox(entry: cache[id])
        boxes[id] = box
        return box
    }

    private func needsRefresh(_ id: CGWindowID) -> Bool {
        guard let entry = cache[id] else { return true }
        // An empty capture (taken while a native overlay had the window) is not worth keeping.
        return entry.isTransparent || Date().timeIntervalSince(entry.at) > ttl
    }

    /// Windows on screen right now: on each display's current Space, not minimized, not hidden.
    /// 0.3 ms; safe on any thread.
    static func onScreenWindowIDs() -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    // MARK: - Capture

    /// Captures whatever is missing or stale off the main thread, then calls back on main.
    /// Windows that are not on screen are skipped: their cached picture (if any) stays.
    /// `completion` runs once the batch is done, whenever something was requested.
    func refresh(_ ids: [CGWindowID], maxPixels: CGFloat = 900, completion: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        // A live window is already captured several times a second at tile size; a second pass at
        // 900 px would only sit in front of the live frames.
        let wanted = ids.filter { !liveIDs.contains($0) && needsRefresh($0) && !inFlight.contains($0) }
        guard !wanted.isEmpty else { return }
        wanted.forEach { inFlight.insert($0) }

        queue.async { [weak self] in
            let started = CACurrentMediaTime()
            let visible = Self.onScreenWindowIDs()
            var fresh: [(CGWindowID, Entry)] = []
            var hidden = 0
            for id in wanted {
                guard visible.contains(id) else { hidden += 1; continue }
                // 1× is plenty for a 900 px thumbnail of anything up to 1800 pt wide, at a quarter
                // of the Retina pixels.
                guard let raw = CGS.shared.captureLegacy(windowID: id, bestResolution: false),
                      let entry = Self.process(raw, maxPixels: maxPixels)
                else { continue }
                fresh.append((id, entry))
            }
            let elapsed = Int((CACurrentMediaTime() - started) * 1000)
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, entry) in fresh { self.store(entry, for: id, live: false) }
                wanted.forEach { self.inFlight.remove($0) }
                if !fresh.isEmpty { self.revision &+= 1 }
                HotkeyLog.verbose("thumbs: captured \(fresh.count)/\(wanted.count) (\(hidden) off screen) in \(elapsed)ms off-main")
                completion()
            }
        }
    }

    /// One synchronous capture of a window that is about to go out of sight (its Space is being
    /// left), so the cache keeps a real picture of it. Skipped when the cached one is recent.
    func captureBeforeHiding(_ id: CGWindowID, maxPixels: CGFloat = 900) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let entry = cache[id], Date().timeIntervalSince(entry.at) < 3 { return }
        guard let raw = CGS.shared.captureLegacy(windowID: id, bestResolution: false),
              let entry = Self.process(raw, maxPixels: maxPixels) else { return }
        store(entry, for: id, live: false)
        revision &+= 1
    }

    /// Every ordinary window on screen (each display's current Space) whose picture is missing or
    /// stale, captured off main.
    private func warmOnScreen() {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ids = list.compactMap { window -> CGWindowID? in
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != getpid(),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= 80, frame.height >= 60
            else { return nil }
            return (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        refresh(ids) {}
    }

    /// The front window of an app that just lost focus, captured off main while it is still on screen.
    private func captureFrontWindow(of pid: pid_t) {
        queue.async { [weak self] in
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            let front = list.first { window in
                guard (window[kCGWindowLayer as String] as? Int) == 0,
                      (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds)
                else { return false }
                return frame.width >= 80 && frame.height >= 60
            }
            guard let id = (front?[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return }
            let started = Date()
            guard let raw = CGS.shared.captureLegacy(windowID: id, bestResolution: false),
                  let entry = Self.process(raw, maxPixels: 900) else { return }
            DispatchQueue.main.async {
                guard let self, !self.liveIDs.contains(id) else { return }
                // A newer picture (live frame, refresh) landed meanwhile: keep it.
                if let current = self.cache[id], current.at > started { return }
                self.store(entry, for: id, live: false)
            }
        }
    }

    /// Drops pictures of windows that no longer exist. `existing` is every window the WindowServer
    /// lists in any Space.
    func prune(keeping existing: Set<CGWindowID>) {
        dispatchPrecondition(condition: .onQueue(.main))
        let gone = cache.keys.filter { !existing.contains($0) && !liveIDs.contains($0) }
        guard !gone.isEmpty else { return }
        for id in gone {
            cache[id] = nil
            boxes[id] = nil
        }
    }

    /// Kept for callers that want a cold start. Nothing in the app calls it on open any more: a
    /// warm cache is what makes the surfaces open with real pictures.
    func clear() {
        cache.removeAll()
        boxes.values.forEach { $0.update(nil) }
    }

    /// Offscreen renders and selftests: a picture for a window that does not exist.
    func inject(_ image: CGImage, for id: CGWindowID) {
        store(Entry(image: image, content: CGRect(x: 0, y: 0, width: 1, height: 1), coverage: 1, at: Date()),
              for: id, live: false)
    }

    /// Main thread. Live frames that keep the tile's shape go straight to its layer (`push`), so
    /// SwiftUI does not re-render the tile on every frame; anything else republishes the slot.
    private func store(_ entry: Entry, for id: CGWindowID, live: Bool) {
        let previous = cache[id]
        // Like the black slab of a hidden Space, a fully transparent capture (the window was being
        // drawn by a native Mission Control / App Exposé) never replaces a real picture.
        if entry.isTransparent, let previous, !previous.isTransparent { return }
        cache[id] = entry
        guard let box = boxes[id] else { return }
        if live, let previous, previous.content == entry.content, previous.isTransparent == entry.isTransparent {
            box.push(entry)
        } else {
            box.update(entry)
        }
    }

    // MARK: - Live previews

    /// One surface's wish for live previews. Several can be active at once (the overview's cards,
    /// a Mission Control reposition); the loop captures the union, and stopping one owner never
    /// stops another's windows.
    private struct LiveRequest {
        var ids: [CGWindowID]
        var priority: [CGWindowID]
        var maxPixels: CGFloat
        var interval: TimeInterval
        /// Evaluated on main about twice a second; an owner whose surface went away is dropped even
        /// if nobody called `stopLive(owner:)`.
        var isActive: (() -> Bool)?
    }

    /// What the background loop works from. Written on main, read on `liveQueue`, under `liveLock`.
    private struct LivePlan {
        var ids: [CGWindowID] = []
        var priority: Set<CGWindowID> = []
        var maxPixels: CGFloat = 400
        var interval: TimeInterval = 0.075
        var paused = false
        var generation = 0
    }

    private var liveOwners: [String: LiveRequest] = [:]   // main
    private var liveIDs: Set<CGWindowID> = []             // main
    private var lastPrune = CACurrentMediaTime()          // main
    private let liveLock = NSLock()
    private var livePlan = LivePlan()                     // liveLock
    private var liveRunning = false                       // liveLock
    /// A serial queue: the WindowServer serialises captures per connection anyway (measured: four
    /// windows cost the same 30 ms in parallel as in a row), so parallel passes only add threads.
    private let liveQueue = DispatchQueue(label: "app.altspace.thumbs.live", qos: .userInitiated)

    // Background-only loop state (liveQueue).
    private var bgGeneration = -1
    private var bgBatch = 6
    private var bgInterval: TimeInterval = 0.075
    private var bgPassMs: Double = 0
    private var bgCursor = 0
    private var bgFailures: [CGWindowID: Int] = [:]
    private var bgHashes: [CGWindowID: UInt64] = [:]
    private var bgActive: [CGWindowID] = []
    private var bgLockedAt: CFTimeInterval = 0
    private var bgLocked = false
    private var bgStats = LiveStats()

    private struct LiveStats {
        var since = CACurrentMediaTime()
        var passes = 0
        var frames = 0
        var captured = 0
        var passMs: Double = 0
        var captureMs: Double = 0
        var windows = 0
    }

    private let liveBaseInterval: TimeInterval = 0.075
    private let liveMaxInterval: TimeInterval = 0.25

    /// Start (or retarget) one owner's live previews. Safe to call on every refresh.
    ///
    /// - Parameters:
    ///   - ids: windows to keep live. Only the ones on screen are captured; order is kept.
    ///   - priority: windows the person is looking at (the selected card), captured on every pass.
    ///   - owner: who asks. `stopLive(owner:)` with the same name ends only this request.
    ///   - isActive: optional liveness check (main thread); the request ends once it returns false.
    func startLive(_ ids: [CGWindowID], interval: TimeInterval = 0.075, maxPixels: CGFloat = 400,
                   priority: [CGWindowID] = [], owner: String = "adhoc", while isActive: (() -> Bool)? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        liveOwners[owner] = LiveRequest(ids: ids, priority: priority, maxPixels: maxPixels,
                                        interval: max(0.04, interval), isActive: isActive)
        rebuildLivePlan()
    }

    /// End one owner's live previews. The loop keeps running for the others.
    func stopLive(owner: String = "adhoc") {
        dispatchPrecondition(condition: .onQueue(.main))
        guard liveOwners.removeValue(forKey: owner) != nil else { return }
        rebuildLivePlan()
    }

    /// End every live request.
    func stopAllLive() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !liveOwners.isEmpty else { return }
        liveOwners.removeAll()
        rebuildLivePlan()
    }

    var isLive: Bool { !liveOwners.isEmpty }

    private func rebuildLivePlan() {
        lastPrune = CACurrentMediaTime()
        liveOwners = liveOwners.filter { $0.value.isActive?() ?? true }
        var ids: [CGWindowID] = []
        var seen = Set<CGWindowID>()
        // Priority windows first, so a long list still starts with what the person looks at.
        let requests = liveOwners.sorted { $0.key < $1.key }.map(\.value)
        for id in requests.flatMap(\.priority) + requests.flatMap(\.ids) where seen.insert(id).inserted {
            ids.append(id)
        }
        let wasLive = !liveIDs.isEmpty
        liveIDs = seen
        var plan = LivePlan()
        plan.ids = ids
        plan.priority = Set(requests.flatMap(\.priority))
        plan.maxPixels = requests.map(\.maxPixels).max() ?? 400
        plan.interval = requests.map(\.interval).min() ?? liveBaseInterval
        plan.paused = NSApp?.isHidden ?? false
        let start: Bool = liveLock.withLock {
            let changed = plan.ids != livePlan.ids || plan.maxPixels != livePlan.maxPixels
                || plan.interval != livePlan.interval
            plan.generation = livePlan.generation + (changed ? 1 : 0)
            livePlan = plan
            guard !liveRunning, !plan.ids.isEmpty else { return false }
            liveRunning = true
            return true
        }
        if start {
            HotkeyLog.write("thumbs: live previews on (\(ids.count) windows, owners \(liveOwners.keys.sorted()), "
                            + "\(Int(plan.maxPixels))px)")
            liveQueue.async { [weak self] in self?.livePass() }
        } else if wasLive, ids.isEmpty {
            HotkeyLog.write("thumbs: live previews off")
        }
    }

    /// One pass, on `liveQueue`: capture the batch, downscale each frame to tile size on the CPU
    /// (a low-quality BGRA draw: 0.4 ms for a 1920×1050 window), and hand the changed frames to
    /// main in one hop. The next pass is booked `interval` after this one started, so a slow pass
    /// eats into the gap instead of piling up, and main being busy never delays a capture.
    private func livePass() {
        let plan = liveLock.withLock { livePlan }
        guard !plan.ids.isEmpty else {
            liveLock.withLock { liveRunning = false }
            bgGeneration = -1
            bgHashes.removeAll()
            bgActive = []
            return
        }
        if plan.generation != bgGeneration {
            bgGeneration = plan.generation
            bgCursor = 0
            bgFailures.removeAll()
            bgHashes = bgHashes.filter { plan.ids.contains($0.key) }
            bgInterval = plan.interval
            bgBatch = min(6, max(1, plan.ids.count))
        }
        if plan.paused || screenLocked() {
            DispatchQueue.main.async { [weak self] in self?.liveHousekeeping() }
            liveQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.livePass() }
            return
        }

        let started = CACurrentMediaTime()
        let visible = Self.onScreenWindowIDs()
        let batch = nextLiveBatch(plan, visible: visible)
        var frames: [(CGWindowID, Entry)] = []
        var changed: [CGWindowID] = []
        var captureMs = 0.0
        for id in batch {
            let c0 = CACurrentMediaTime()
            let raw = CGS.shared.captureLegacy(windowID: id, bestResolution: false)
            captureMs += (CACurrentMediaTime() - c0) * 1000
            guard let raw, let entry = Self.process(raw, maxPixels: plan.maxPixels) else {
                bgFailures[id, default: 0] += 1
                continue
            }
            bgFailures[id] = nil
            guard bgHashes[id] != entry.hash else { continue }
            bgHashes[id] = entry.hash
            frames.append((id, entry))
            changed.append(id)
        }
        bgActive = changed
        let elapsedMs = (CACurrentMediaTime() - started) * 1000
        adaptLive(elapsedMs: elapsedMs, wanted: plan.ids.filter(visible.contains).count)
        let log = recordStats(passMs: elapsedMs, captureMs: captureMs, captured: batch.count,
                              published: frames.count, windows: plan.ids.filter(visible.contains).count)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for (id, entry) in frames { self.store(entry, for: id, live: true) }
            if let log { HotkeyLog.write(log) }
            self.liveHousekeeping()
        }
        liveQueue.asyncAfter(deadline: .now() + max(0.005, bgInterval - elapsedMs / 1000)) { [weak self] in
            self?.livePass()
        }
    }

    /// Main thread, after each pass: drop owners whose surface is gone, follow the app being hidden.
    private func liveHousekeeping() {
        guard CACurrentMediaTime() - lastPrune > 0.5 else { return }
        let hidden = NSApp?.isHidden ?? false
        let stale = liveOwners.values.contains { !($0.isActive?() ?? true) }
        if stale || hidden != liveLock.withLock({ livePlan.paused }) {
            rebuildLivePlan()
        } else {
            lastPrune = CACurrentMediaTime()
        }
    }

    /// The windows this pass captures: what the person is looking at, then whatever moved last
    /// pass (the playing ones), then a rotating slice of the rest. Off-screen windows never.
    private func nextLiveBatch(_ plan: LivePlan, visible: Set<CGWindowID>) -> [CGWindowID] {
        let wanted = plan.ids.filter { visible.contains($0) && (bgFailures[$0] ?? 0) < 3 }
        guard !wanted.isEmpty else { return [] }
        let limit = min(bgBatch, wanted.count)
        var chosen: [CGWindowID] = []
        var seen = Set<CGWindowID>()
        for id in wanted where plan.priority.contains(id) && seen.insert(id).inserted { chosen.append(id) }
        for id in bgActive where wanted.contains(id) && seen.insert(id).inserted { chosen.append(id) }
        if chosen.count >= limit { return Array(chosen.prefix(limit)) }
        let pool = wanted.filter { !seen.contains($0) }
        let slots = limit - chosen.count
        guard !pool.isEmpty else { return chosen }
        if pool.count <= slots {
            bgCursor = 0
            return chosen + pool
        }
        let start = bgCursor % pool.count
        for i in 0..<slots { chosen.append(pool[(start + i) % pool.count]) }
        bgCursor = (start + slots) % pool.count
        return chosen
    }

    /// Keep the cadence, not the batch: when a pass no longer fits the interval (10+ windows on
    /// screen, a busy WindowServer), capture fewer windows per pass; only when the batch is already
    /// minimal does the interval itself stretch.
    private func adaptLive(elapsedMs: Double, wanted: Int) {
        bgPassMs = bgPassMs == 0 ? elapsedMs : bgPassMs * 0.7 + elapsedMs * 0.3
        let budget = bgInterval * 1000
        if bgPassMs > budget * 0.9 {
            if bgBatch > min(2, max(1, wanted)) {
                bgBatch -= 1
            } else if bgInterval < liveMaxInterval {
                bgInterval = min(liveMaxInterval, bgInterval * 1.15)
            }
        } else if bgPassMs < budget * 0.6 {
            if bgInterval > liveBaseInterval + 0.001 {
                bgInterval = max(liveBaseInterval, bgInterval * 0.94)
            } else if bgBatch < min(6, max(1, wanted)) {
                bgBatch += 1
            }
        }
    }

    /// Timing for the lead's live measurement, at most one line a second:
    /// `fps/window` = captures per on-screen window per second; `ms/pass` = wall time of a pass.
    private func recordStats(passMs: Double, captureMs: Double, captured: Int, published: Int, windows: Int) -> String? {
        bgStats.passes += 1
        bgStats.captured += captured
        bgStats.frames += published
        bgStats.passMs += passMs
        bgStats.captureMs += captureMs
        bgStats.windows = windows
        let seconds = CACurrentMediaTime() - bgStats.since
        guard seconds >= 1 else { return nil }
        let s = bgStats
        bgStats = LiveStats()
        let passes = Double(s.passes)
        return String(format: "thumbs: live %.1f fps/window (%d windows on screen, batch %d), %.1f passes/s, "
                      + "%.0f ms/pass (capture %.0f ms), %d new frames/s, interval %.0f ms",
                      Double(s.captured) / max(1, Double(s.windows)) / seconds, s.windows, bgBatch,
                      passes / seconds, s.passMs / passes, s.captureMs / passes,
                      Int(Double(s.frames) / seconds), bgInterval * 1000)
    }

    /// Screen locked: nothing to see. Checked at most twice a second (`CGSessionCopyCurrentDictionary`
    /// is not free). liveQueue only.
    private func screenLocked() -> Bool {
        let now = CACurrentMediaTime()
        if now - bgLockedAt > 0.5 {
            bgLockedAt = now
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            bgLocked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        }
        return bgLocked
    }

    // MARK: - Processing

    /// Downscale to at most `maxPixels` on the long side, find the opaque content and fingerprint
    /// the pixels in one pass. Returns nil for a black slab (a window on a hidden Space).
    ///
    /// Measured on an M4 (1920×1050 window, macOS 27): drawing straight into a little-endian BGRA
    /// buffer with low interpolation costs 0.3–0.7 ms; sampling every other pixel for the opaque box
    /// and the fingerprint adds ~0.05 ms at 400 px.
    static func process(_ image: CGImage, maxPixels: CGFloat) -> Entry? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, maxPixels / CGFloat(max(width, height)))
        let w = max(1, Int(CGFloat(width) * scale)), h = max(1, Int(CGFloat(height) * scale))
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap.rawValue)
            ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap.rawValue)
        else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let pixels = data.bindMemory(to: UInt32.self, capacity: w * h)

        // Little-endian BGRA in a UInt32: alpha is the top byte, red/green/blue the lower three.
        var minX = w, minY = h, maxX = -1, maxY = -1, opaque = 0, dark = 0, sampled = 0
        var hash: UInt64 = 1469598103934665603
        hash = (hash ^ UInt64(w)) &* 1099511628211
        hash = (hash ^ UInt64(h)) &* 1099511628211
        var y = 0
        while y < h {
            var x = 0
            let row = y * w
            while x < w {
                sampled += 1
                let pixel = pixels[row + x]
                hash = (hash ^ UInt64(pixel)) &* 1099511628211
                if pixel >> 24 > 24 {
                    opaque += 1
                    if pixel & 0x00F8_F8F8 == 0 { dark += 1 }
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
                x += 2
            }
            y += 2
        }
        // A window on a hidden Space comes back as pure black. Real windows always carry some
        // light pixels (title bar, text, controls), so an all-black capture is not their picture.
        if opaque >= 16, dark * 1000 >= opaque * 998 { return nil }
        guard let scaled = ctx.makeImage() else { return nil }
        let coverage = sampled == 0 ? 0 : Double(opaque) / Double(sampled)
        guard maxX >= minX, maxY >= minY else {
            return Entry(image: scaled, content: .zero, coverage: 0, at: Date(), hash: hash)
        }
        // Bitmap rows run top to bottom in memory, which is the window's top-left origin.
        let box = CGRect(x: minX, y: minY, width: min(w, maxX + 2) - minX, height: min(h, maxY + 2) - minY)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let isMostlyFull = box.width * box.height >= full.width * full.height * 0.9
        let cropped = isMostlyFull ? scaled : (scaled.cropping(to: box) ?? scaled)
        let content = isMostlyFull
            ? CGRect(x: 0, y: 0, width: 1, height: 1)
            : CGRect(x: box.minX / CGFloat(w), y: box.minY / CGFloat(h),
                     width: box.width / CGFloat(w), height: box.height / CGFloat(h))
        return Entry(image: cropped, content: content, coverage: coverage, at: Date(), hash: hash)
    }
}

/// One window's thumbnail slot. `entry` is published for SwiftUI (first picture, a change of shape,
/// a full refresh); live frames that keep the shape only reach the layers registered with
/// `addSink`, so a playing video does not re-render the SwiftUI tile 12 times a second.
final class ThumbBox: ObservableObject {
    @Published private(set) var entry: Thumbnails.Entry?
    /// The newest picture, which may be newer than `entry`.
    private(set) var latest: Thumbnails.Entry?
    private var sinks: [UUID: (CGImage?) -> Void] = [:]

    init(entry: Thumbnails.Entry?) {
        self.entry = entry
        self.latest = entry
    }

    func update(_ entry: Thumbnails.Entry?) {
        latest = entry
        self.entry = entry
        sinks.values.forEach { $0(entry?.image) }
    }

    func push(_ entry: Thumbnails.Entry) {
        latest = entry
        sinks.values.forEach { $0(entry.image) }
    }

    func addSink(_ sink: @escaping (CGImage?) -> Void) -> UUID {
        let id = UUID()
        sinks[id] = sink
        return id
    }

    func removeSink(_ id: UUID) {
        sinks[id] = nil
    }
}
