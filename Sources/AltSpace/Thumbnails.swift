import Foundation
import AppKit
import CoreGraphics
import SwiftUI

/// Window thumbnails captured straight from the WindowServer, downscaled and cached.
///
/// Captures run on a background queue (a `CGSHWCaptureWindowList` round-trip is 3–15 ms per window
/// and must never stall the main thread). Results are published per window through `ThumbBox`, so
/// a thumbnail arriving re-renders only the one tile that shows it, not every card on screen.
///
/// Each capture is also measured: windows whose pixels are mostly transparent (invisible helper
/// windows, overlay windows with a small opaque area) are cropped to their opaque content, and
/// fully transparent ones are flagged so cards can leave them out instead of drawing an empty frame.
final class Thumbnails: ObservableObject {
    static let shared = Thumbnails()

    /// Bumped whenever any capture lands. Kept for the window switcher, which observes it.
    @Published private(set) var revision = 0

    struct Entry {
        let image: CGImage
        /// The opaque part of the window, normalised to 0…1 of the window frame (top-left origin).
        let content: CGRect
        /// Share of the window's pixels that are visibly opaque.
        let coverage: Double
        let at: Date
        /// Cheap content fingerprint. A live pass that lands the same pixels (a window that is not
        /// playing video) skips publishing, so the main thread does not redraw a static tile 12×/s.
        var hash: UInt64 = 0
        var isTransparent: Bool { coverage < 0.01 }
    }

    private var cache: [CGWindowID: Entry] = [:]
    private var boxes: [CGWindowID: ThumbBox] = [:]
    private var inFlight: Set<CGWindowID> = []
    /// Long enough that a 3-second refresh does not re-capture every window on the machine.
    private let ttl: TimeInterval = 4.0
    /// Live previews: while a panel is open, the windows its cards show are re-captured on a short
    /// interval instead of the 4-second cache, so a playing video reads as motion and not as a
    /// slideshow.
    ///
    /// A `CGSHWCaptureWindowList` round trip measures 6–13 ms per window on an M-series Mac, but the
    /// WindowServer serialises them per connection, so the loop is built around *wall* time:
    /// captures run in parallel, a tick that would overlap the previous one is skipped, and the
    /// interval stretches by itself when pass time approaches it (10+ windows). Never queue.
    private var liveTimer: Timer?
    private var liveWanted: [CGWindowID] = []
    /// Windows the user is looking at (the selected card). Captured on every tick.
    private var livePriority: [CGWindowID] = []
    private var liveBusy = false
    private var liveInterval: TimeInterval = 0.075
    private let liveBaseInterval: TimeInterval = 0.075
    private let liveMaxInterval: TimeInterval = 0.25
    /// Windows per tick. Everything when there are few; the priority set plus a rotating slice
    /// when there are many, so a wall of 10+ cards degrades to fewer frames instead of stalling.
    private var liveBatch = 6
    /// Windows that actually changed in the last pass — the playing ones. Captured every tick
    /// ahead of the rotating slice, so a video keeps its frame rate when the wall of cards grows.
    private var liveActive: [CGWindowID] = []
    /// Rotation cursor over the non-priority windows.
    private var liveCursor = 0
    /// Smoothed pass wall time, drives the backoff.
    private var livePassMs: Double = 0
    private var livePixels: CGFloat = 400
    private var liveFailures: [CGWindowID: Int] = [:]
    private var liveStats = (frames: 0, since: Date())
    private var sessionStateAt = Date.distantPast
    private var sessionLocked = false
    /// Live captures get their own queue: `refresh` batches (900 px, on demand) must not sit in
    /// front of a live pass and vice versa.
    private let queue = DispatchQueue(label: "app.altspace.thumbs", qos: .userInitiated)
    private let liveQueue = DispatchQueue(label: "app.altspace.thumbs.live", qos: .userInitiated, attributes: .concurrent)

    private init() {}

    // MARK: - Reading (main thread)

    func image(for id: CGWindowID) -> CGImage? { cache[id]?.image }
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
        return Date().timeIntervalSince(entry.at) > ttl
    }

    // MARK: - Capture

    /// Captures whatever is missing or stale off the main thread, then calls back on main.
    /// `completion` is only called when something was actually captured.
    func refresh(_ ids: [CGWindowID], maxPixels: CGFloat = 900, completion: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        // A live window is already being captured 12×/s at card size; re-capturing it at 900 px
        // would only queue a second full-resolution pass in front of the live frames.
        let live = isLive ? Set(liveWanted) : []
        let wanted = ids.filter { !live.contains($0) && needsRefresh($0) && !inFlight.contains($0) }
        guard !wanted.isEmpty else { return }
        wanted.forEach { inFlight.insert($0) }

        queue.async { [weak self] in
            let started = CACurrentMediaTime()
            var fresh: [(CGWindowID, Entry)] = []
            for id in wanted {
                guard let raw = CGS.shared.captureLegacy(windowID: id),
                      let entry = Self.process(raw, maxPixels: maxPixels)
                else { continue }
                fresh.append((id, entry))
            }
            let elapsed = Int((CACurrentMediaTime() - started) * 1000)
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, entry) in fresh {
                    self.cache[id] = entry
                    self.boxes[id]?.update(entry)
                }
                wanted.forEach { self.inFlight.remove($0) }
                self.revision &+= 1
                HotkeyLog.write("thumbs: captured \(fresh.count)/\(wanted.count) in \(elapsed)ms off-main")
                completion()
            }
        }
    }

    // MARK: - Live previews

    /// Start (or retarget) the live loop. Safe to call on every refresh; it only reschedules.
    ///
    /// - Parameters:
    ///   - ids: every window a card can show. Order is kept; the rotation walks it.
    ///   - priority: windows the user is looking at (the selected card). Captured on every tick;
    ///     pass `SpacesModel.shared.visibleSpaces[selection]`'s card windows to give the focused
    ///     card the full frame rate while the rest rotate.
    func startLive(_ ids: [CGWindowID], interval: TimeInterval = 0.08, maxPixels: CGFloat = 400,
                   priority: [CGWindowID] = []) {
        dispatchPrecondition(condition: .onQueue(.main))
        let unique = ids.reduce(into: [CGWindowID]()) { list, id in
            if !list.contains(id) { list.append(id) }
        }
        if Set(unique) != Set(liveWanted) {
            liveCursor = 0
            liveFailures.removeAll()
        }
        liveWanted = unique
        livePriority = priority
        if liveTimer == nil, !liveBusy {
            liveInterval = max(0.04, interval)
        }
        livePixels = maxPixels
        liveBatch = min(6, max(1, unique.count))
        guard liveTimer == nil, !liveBusy else { return }
        HotkeyLog.write("thumbs: live previews on (\(unique.count) windows, \(priority.count) prioritized, "
                        + "\(Int(1 / liveInterval)) fps, \(Int(maxPixels))px)")
        scheduleLive(after: 0)
    }

    /// Stop live previews and let the cache go back to its own slow refresh.
    func stopLive() {
        guard liveTimer != nil || liveBusy else { return }
        liveTimer?.invalidate()
        liveTimer = nil
        liveWanted = []
        livePriority = []
        liveActive = []
        liveBusy = false
        liveFailures.removeAll()
        livePassMs = 0
        liveInterval = liveBaseInterval
        HotkeyLog.write("thumbs: live previews off")
    }

    var isLive: Bool { liveTimer != nil || liveBusy }

    /// One-shot scheduling keeps the cadence honest: the next pass is booked for `interval` after
    /// the previous one *started*, so a slow pass eats into the gap instead of piling timers up.
    private func scheduleLive(after delay: TimeInterval) {
        guard liveTimer == nil else { return }
        guard !liveWanted.isEmpty else { stopLive(); return }
        let timer = Timer(timeInterval: max(0.01, delay), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.liveTimer = nil
            self.tickLive()
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }

    /// True when there is nothing to see: screen locked or the app hidden. Checked at most twice a
    /// second — `CGSessionCopyCurrentDictionary` is not free.
    private var liveShouldPause: Bool {
        if Date().timeIntervalSince(sessionStateAt) > 0.5 {
            sessionStateAt = Date()
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            sessionLocked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        }
        return sessionLocked || NSApp.isHidden
    }

    private func tickLive() {
        guard !liveWanted.isEmpty else { stopLive(); return }
        if liveShouldPause {
            scheduleLive(after: 0.5)
            return
        }
        guard !liveBusy else {
            scheduleLive(after: liveInterval)
            return
        }
        let ids = nextLiveBatch()
        guard !ids.isEmpty else {
            scheduleLive(after: liveInterval)
            return
        }
        liveBusy = true
        let pixels = livePixels
        let started = CACurrentMediaTime()

        // Parallel: the WindowServer answers each capture in 6–13 ms and overlaps requests, so a
        // pass of four windows costs one round trip instead of four. `notify` resumes on main when
        // the last capture lands — the main thread is never waited on.
        var fresh = [(CGWindowID, Entry)]()
        var cpuMs = 0.0
        var captureMs = 0.0
        var processMs = 0.0
        let lock = NSLock()
        let group = DispatchGroup()
        for id in ids {
            let previous = cache[id]
            group.enter()
            liveQueue.async {
                defer { group.leave() }
                let cpu0 = Self.threadCPU()
                let cap0 = CACurrentMediaTime()
                let raw = CGS.shared.captureLegacy(windowID: id, bestResolution: false)
                let cap1 = CACurrentMediaTime()
                let entry = raw.flatMap {
                    Self.liveEntry(from: $0, previous: previous, maxPixels: pixels)
                }
                let proc1 = CACurrentMediaTime()
                guard let entry else {
                    lock.lock(); cpuMs += (Self.threadCPU() - cpu0) * 1000; lock.unlock()
                    return
                }
                lock.lock()
                fresh.append((id, entry))
                cpuMs += (Self.threadCPU() - cpu0) * 1000
                captureMs += (cap1 - cap0) * 1000
                processMs += (proc1 - cap1) * 1000
                lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let elapsedMs = (CACurrentMediaTime() - started) * 1000
            self.liveBusy = false
            self.adaptLive(from: elapsedMs)
            let published = self.publish(fresh, from: ids)
            self.logLiveTick(fresh.count, of: ids, ms: elapsedMs, cpu: cpuMs,
                             capture: captureMs, process: processMs, published: published,
                             freshDebug: fresh.map { ($0.0, $0.1.hash) })
            // Book the next pass for `interval` after this one *started*: a 40 ms pass at an 80 ms
            // interval keeps a 80 ms cadence (12.5 fps) instead of stretching to 120 ms.
            self.scheduleLive(after: max(0.01, self.liveInterval - elapsedMs / 1000))
        }
    }

    /// The windows this tick should capture: what the user is looking at, then whatever moved last
    /// tick (the playing windows), then a rotating slice of the rest.
    private func nextLiveBatch() -> [CGWindowID] {
        let wanted = liveWanted.filter { cache[$0]?.isTransparent != true && (liveFailures[$0] ?? 0) < 3 }
        guard !wanted.isEmpty else { return [] }
        var chosen: [CGWindowID] = []
        var seen = Set<CGWindowID>()
        for id in livePriority + liveActive where wanted.contains(id) && seen.insert(id).inserted {
            chosen.append(id)
        }
        let pool = wanted.filter { !seen.contains($0) }
        let slots = max(0, min(liveBatch, wanted.count) - chosen.count)
        guard slots > 0, !pool.isEmpty else { return Array(chosen.prefix(liveBatch)) }
        if pool.count <= slots {
            chosen.append(contentsOf: pool)
            liveCursor = 0
            return Array(chosen.prefix(liveBatch))
        }
        let start = liveCursor % pool.count
        for i in 0..<slots where chosen.count < liveBatch {
            chosen.append(pool[(start + i) % pool.count])
        }
        liveCursor = (start + slots) % pool.count
        return chosen
    }

    /// Keep the cadence, not the batch: when a pass no longer fits the interval (10+ cards, or a
    /// busy WindowServer), capture fewer windows per tick instead of slowing the whole loop down —
    /// the playing windows stay in `liveActive` and keep every tick, the rest rotate slower.
    /// Only when the batch is already minimal does the interval itself stretch.
    private func adaptLive(from elapsedMs: Double) {
        livePassMs = livePassMs == 0 ? elapsedMs : livePassMs * 0.7 + elapsedMs * 0.3
        let budget = liveInterval * 1000
        let count = liveWanted.count
        if livePassMs > budget * 0.9 {
            if liveBatch > min(2, count) {
                liveBatch -= 1
            } else if liveInterval < liveMaxInterval {
                liveInterval = min(liveMaxInterval, liveInterval * 1.15)
            }
        } else if livePassMs < budget * 0.5 {
            if liveInterval > liveBaseInterval + 0.001 {
                liveInterval = max(liveBaseInterval, liveInterval * 0.94)
            } else if liveBatch < min(6, count) {
                liveBatch += 1
            }
        }
    }

    /// One live frame: fingerprint the capture, then scale it on the GPU.
    ///
    /// The expensive part of a capture is not the WindowServer round trip (0.2 ms of our CPU) but
    /// getting pixels *out* of it: drawing the 1920×1050 frame into a CPU bitmap costs 5.8 ms per
    /// window (measured in-app), which at 12 fps × 6 windows is most of a core. CoreImage scales on
    /// the GPU and returns an IOSurface-backed image, so the frame reaches the card without a CPU
    /// copy: 2.0 ms instead of 5.8.
    ///
    /// Change detection reads nine 8×8 patches straight off the capture (0.2 ms) instead of
    /// rendering a thumbnail (1.5 ms), so a window that is not playing anything barely costs
    /// anything at all.
    ///
    /// The opaque box and coverage come from the last full pass (`refresh`), so no scan is needed.
    private static func liveEntry(from raw: CGImage, previous: Entry?, maxPixels: CGFloat) -> Entry? {
        let hash = frameHash(raw)
        // Same pixels as last tick (a window that is not playing anything): publish nothing, and
        // count it as captured so the rotation does not drop it as a dead window.
        if let previous, previous.hash == hash { return previous }

        let box = previous.map { entry -> CGRect in
            // content is normalised on the *cropped* image; expand it back to window coordinates.
            guard entry.content != CGRect(x: 0, y: 0, width: 1, height: 1) else {
                return CGRect(x: 0, y: 0, width: raw.width, height: raw.height)
            }
            return CGRect(x: entry.content.minX * CGFloat(raw.width),
                          y: entry.content.minY * CGFloat(raw.height),
                          width: entry.content.width * CGFloat(raw.width),
                          height: entry.content.height * CGFloat(raw.height)).integral
        } ?? CGRect(x: 0, y: 0, width: raw.width, height: raw.height)

        let colorSpace = raw.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let source = CIImage(cgImage: raw, options: [.colorSpace: colorSpace]).cropped(to: box)
        let scale = min(1, maxPixels / CGFloat(max(box.width, box.height)))
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let size = CGRect(x: 0, y: 0,
                          width: max(1, (box.width * scale).rounded()),
                          height: max(1, (box.height * scale).rounded()))
        guard let image = ciContext.createCGImage(scaled, from: size, format: .BGRA8, colorSpace: colorSpace)
        else { return nil }
        return Entry(image: image,
                     content: previous?.content ?? CGRect(x: 0, y: 0, width: 1, height: 1),
                     coverage: previous?.coverage ?? 1,
                     at: Date(), hash: hash)
    }

    /// Fingerprint a frame from nine 8×8 patches read off the capture. Peeking at a corner and the
    /// middle is enough to tell a playing video from a still window; reading the whole frame (or
    /// asking CoreImage for a 16×16 preview) costs 5–10× more.
    private static func frameHash(_ image: CGImage) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        hash = (hash ^ UInt64(image.width)) &* 1099511628211
        hash = (hash ^ UInt64(image.height)) &* 1099511628211
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Little.rawValue)
        var buffer = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let grid: [CGFloat] = [0.02, 0.5, 0.98]
        for fy in grid {
            for fx in grid {
                let x = min(max(0, Int(CGFloat(image.width) * fx) - 4), max(0, image.width - 8))
                let y = min(max(0, Int(CGFloat(image.height) * fy) - 4), max(0, image.height - 8))
                guard image.width >= 8, image.height >= 8,
                      let patch = image.cropping(to: CGRect(x: x, y: y, width: 8, height: 8))
                else { continue }
                buffer.withUnsafeMutableBytes { raw in
                    guard let ctx = CGContext(data: raw.baseAddress, width: 8, height: 8,
                                              bitsPerComponent: 8, bytesPerRow: 32,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: bitmap.rawValue)
                    else { return }
                    ctx.draw(patch, in: CGRect(x: 0, y: 0, width: 8, height: 8))
                }
                for byte in buffer { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
            }
        }
        return hash
    }

    /// Shared CoreImage context: thread-safe, Metal-backed, no intermediate caching (every frame is
    /// different and caching them would grow memory for nothing).
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private func publish(_ fresh: [(CGWindowID, Entry)], from ids: [CGWindowID]) -> (changed: Int, ms: Double) {
        let started = CACurrentMediaTime()
        var changed = 0
        var active: [CGWindowID] = []
        var missed = Set(ids)
        for (id, entry) in fresh where id != 0 {
            missed.remove(id)
            liveFailures[id] = nil
            let previous = cache[id]
            cache[id] = entry
            // Same pixels as last tick: the tile would redraw identical content. Skip it.
            guard previous?.hash != entry.hash else { continue }
            boxes[id]?.update(entry)
            active.append(id)
            changed += 1
        }
        liveActive = active
        for id in missed { liveFailures[id, default: 0] += 1 }
        if changed > 0 { revision &+= 1 }
        return (changed, (CACurrentMediaTime() - started) * 1000)
    }

    private func logLiveTick(_ count: Int, of ids: [CGWindowID], ms elapsed: Double, cpu: Double,
                             capture: Double, process: Double, published: (changed: Int, ms: Double),
                             freshDebug: [(id: CGWindowID, hash: UInt64)] = []) {
        liveStats.frames += 1
        let seconds = Date().timeIntervalSince(liveStats.since)
        let fpsNote = seconds > 3
            ? String(format: " avg %.1f fps, %.0f ms/pass, interval %.0f ms",
                     Double(liveStats.frames) / seconds, livePassMs, liveInterval * 1000)
            : ""
        if seconds > 3 { liveStats = (0, Date()) }
        HotkeyLog.write("thumbs: live frame \(count)/\(ids.count) \(Int(elapsed))ms"
                        + " cpu=\(Int(cpu))ms cap=\(Int(capture))ms proc=\(Int(process))ms"
                        + " pub=\(published.changed) pubms=\(Int(published.ms))ms batch=\(ids.count)"
                        + " pid=\(ProcessInfo.processInfo.processIdentifier)"
                        + (count < ids.count ? " missed=\(ids.count - count)" : "")
                        + " hashes=" + freshDebug.map { String($0.hash % 100000) }.joined(separator: ",")
                        + fpsNote)
    }

    @inline(__always) private static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    /// Kept for callers that want a cold start. The overview no longer calls it: a warm cache is
    /// what makes the panel open instantly, and stale entries are refreshed in place anyway.
    func clear() {
        cache.removeAll()
        boxes.values.forEach { $0.update(nil) }
    }

    /// Downscale to at most `maxPixels` on the long side, find the opaque content and fingerprint
    /// the pixels in one pass.
    ///
    /// Measured on an M4 (1920×1050 window, macOS 27): the original RGBA/`.medium` draw cost 5.9 ms
    /// per window at 520 px — the single biggest cost of the live loop, larger than the capture
    /// itself. Drawing straight into a little-endian BGRA buffer with no colour-space conversion and
    /// low interpolation costs 0.3–0.7 ms for the same picture (the thumbnail is a few hundred
    /// points wide; the interpolation difference is invisible).
    private static func process(_ image: CGImage, maxPixels: CGFloat) -> Entry? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, maxPixels / CGFloat(max(width, height)))
        let w = max(1, Int(CGFloat(width) * scale)), h = max(1, Int(CGFloat(height) * scale))
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap.rawValue)
        else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: w * h * 4)

        // Sample every other pixel: plenty to find the opaque box and to fingerprint the frame.
        var minX = w, minY = h, maxX = -1, maxY = -1, opaque = 0, sampled = 0
        var hash: UInt64 = 1469598103934665603
        var y = 0
        while y < h {
            var x = 0
            let row = y * w * 4
            while x < w {
                sampled += 1
                let alpha = pixels[row + x * 4 + 3]
                hash = (hash ^ UInt64(alpha)) &* 1099511628211
                if alpha > 24 {
                    opaque += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
                x += 2
            }
            y += 2
        }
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

/// One window's thumbnail slot. Observed by exactly the tiles that draw that window.
final class ThumbBox: ObservableObject {
    @Published private(set) var entry: Thumbnails.Entry?

    init(entry: Thumbnails.Entry?) { self.entry = entry }

    func update(_ entry: Thumbnails.Entry?) {
        self.entry = entry
    }
}
