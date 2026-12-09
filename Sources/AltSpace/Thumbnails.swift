import Foundation
import AppKit
import CoreGraphics

/// Window thumbnails captured straight from the WindowServer, cached for a moment.
/// No Screen Recording permission is needed for this path, so previews work out of the box.
final class Thumbnails: ObservableObject {
    static let shared = Thumbnails()

    @Published private(set) var revision = 0
    private var cache: [CGWindowID: (image: CGImage, at: Date)] = [:]
    private var inFlight: Set<CGWindowID> = []
    /// Long enough that a 3-second refresh does not re-capture every window on the machine.
    private let ttl: TimeInterval = 4.0
    private let queue = DispatchQueue(label: "app.altspace.thumbs", qos: .userInitiated)

    private init() {}

    func image(for id: CGWindowID) -> CGImage? { cache[id]?.image }

    private func needsRefresh(_ id: CGWindowID) -> Bool {
        guard let entry = cache[id] else { return true }
        return Date().timeIntervalSince(entry.at) > ttl
    }

    /// Captures whatever is missing or stale, then calls back on the main thread.
    func refresh(_ ids: [CGWindowID], maxPixels: CGFloat = 900, completion: @escaping () -> Void) {
        let wanted = ids.filter { needsRefresh($0) && !inFlight.contains($0) }
        guard !wanted.isEmpty else { return }
        wanted.forEach { inFlight.insert($0) }

        // CGS capture is a synchronous WindowServer round-trip and is happiest on the main thread.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var fresh: [(CGWindowID, CGImage)] = []
            for id in wanted {
                if let image = CGS.shared.captureLegacy(windowID: id) {
                    fresh.append((id, image))
                }
            }
            let now = Date()
            for (id, image) in fresh { self.cache[id] = (image, now) }
            wanted.forEach { self.inFlight.remove($0) }
            self.revision &+= 1
            completion()
        }
    }

    func clear() {
        cache.removeAll()
    }
}
