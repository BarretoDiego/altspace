// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit

/// Everything the Space transition needs to put pixels in its filmstrip: real captures of a
/// display (excluding AltSpace's own windows, so neither a closing panel nor the transition
/// overlay itself ends up in the frame), the desktop picture of each Space, and a short-lived
/// cache of the last real frame seen of each Space.
enum TransitionCapture {

    // MARK: - Display description

    /// One display as the transition sees it: AppKit frame, Quartz bounds, backing scale.
    struct Display {
        let uuid: String
        let directID: CGDirectDisplayID
        let cocoaFrame: CGRect
        let quartzBounds: CGRect
        let scale: CGFloat
        let menuBarHeight: CGFloat
        weak var screen: NSScreen?
    }

    static func display(uuid: String) -> Display? {
        guard let screen = NSScreen.screens.first(where: { $0.displayUUID == uuid }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        let id = CGDirectDisplayID(truncating: number)
        let menu = TransitionGeometry.menuBarHeight(frame: screen.frame, visibleFrame: screen.visibleFrame,
                                                    safeTop: screen.safeAreaInsets.top)
        return Display(uuid: uuid, directID: id, cocoaFrame: screen.frame, quartzBounds: CGDisplayBounds(id),
                       scale: screen.backingScaleFactor, menuBarHeight: menu, screen: screen)
    }

    // MARK: - Real captures

    /// What the display shows right now, at native pixels, without AltSpace's own windows.
    /// Synchronous: the source frame must exist before the Space changes underneath it.
    static func captureNow(_ display: Display) -> CGImage? {
        let ownOnScreen = ownWindowIDs(intersecting: display.quartzBounds)
        if ownOnScreen.isEmpty, let image = legacyDisplayImage(display.directID) {
            return image
        }
        return composite(display.quartzBounds, excludingPID: getpid())
            ?? legacyDisplayImage(display.directID)
    }

    /// The display beneath our overlay (destination frame). Tries the synchronous composite
    /// first, then ScreenCaptureKit with AltSpace excluded. Never call on the main thread.
    static func captureBeneathOverlay(_ display: Display, completion: @escaping (CGImage?, String) -> Void) {
        if let image = composite(display.quartzBounds, excludingPID: getpid()) {
            completion(image, "cg")
            return
        }
        captureWithScreenCaptureKit(display) { completion($0, "sck") }
    }

    /// Ids of AltSpace windows on screen over a display (panels mid-close, overlays).
    private static func ownWindowIDs(intersecting bounds: CGRect) -> [CGWindowID] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = getpid()
        return raw.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.intersects(bounds)
            else { return nil }
            return id
        }
    }

    /// Composites every on-screen window except one process's, at the display's native pixels.
    private static func composite(_ bounds: CGRect, excludingPID pid: pid_t) -> CGImage? {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var ids: [UnsafeRawPointer?] = []
        ids.reserveCapacity(raw.count)
        for info in raw {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != pid,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uintValue, id != 0
            else { continue }
            ids.append(UnsafeRawPointer(bitPattern: id))
        }
        guard !ids.isEmpty,
              let array = CFArrayCreate(kCFAllocatorDefault, &ids, ids.count, nil)
        else { return nil }
        return legacyComposite(bounds, array)
    }

    // The legacy CoreGraphics captures are obsoleted in the macOS 15 SDK but still shipped and still
    // the only synchronous ones; the package targets macOS 14 so they stay callable (deprecation
    // warnings expected). ScreenCaptureKit is the asynchronous fallback.
    private static func legacyDisplayImage(_ id: CGDirectDisplayID) -> CGImage? {
        CGDisplayCreateImage(id)
    }

    private static func legacyComposite(_ bounds: CGRect, _ array: CFArray) -> CGImage? {
        CGImage(windowListFromArrayScreenBounds: bounds, windowArray: array, imageOption: [.bestResolution, .boundsIgnoreFraming])
    }

    private static func captureWithScreenCaptureKit(_ display: Display, completion: @escaping (CGImage?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            guard let content,
                  let target = content.displays.first(where: { $0.displayID == display.directID })
            else { completion(nil); return }
            let mine = content.applications.filter { $0.processID == getpid() }
            let filter = SCContentFilter(display: target, excludingApplications: mine, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int((display.quartzBounds.width * display.scale).rounded())
            config.height = Int((display.quartzBounds.height * display.scale).rounded())
            config.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                completion(image)
            }
        }
    }

    // MARK: - Last real frame per Space

    /// The last real frame seen of each Space (downscaled), so a Space the strip passes through
    /// looks like it did a moment ago instead of a reconstruction. Main thread only.
    final class FrameCache {
        static let shared = FrameCache()
        private struct Item { let image: CGImage; let at: Date }
        private var items: [CGSSpaceID: Item] = [:]
        private let maxItems = 12
        private let maxAge: TimeInterval = 120
        private let queue = DispatchQueue(label: "app.altspace.transition.cache", qos: .utility)

        func image(for space: CGSSpaceID, fitting points: CGSize) -> CGImage? {
            guard let item = items[space], Date().timeIntervalSince(item.at) < maxAge,
                  TransitionGeometry.fits(imagePixels: CGSize(width: item.image.width, height: item.image.height),
                                          displayPoints: points)
            else { return nil }
            return item.image
        }

        /// Stores a downscaled copy off the main thread.
        func store(_ image: CGImage, for space: CGSSpaceID, maxWidth: Int = 1600) {
            queue.async { [weak self] in
                let small = TransitionCapture.downscale(image, maxWidth: maxWidth) ?? image
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.items[space] = Item(image: small, at: Date())
                    if self.items.count > self.maxItems,
                       let oldest = self.items.min(by: { $0.value.at < $1.value.at })?.key {
                        self.items.removeValue(forKey: oldest)
                    }
                }
            }
        }
    }

    static func downscale(_ image: CGImage, maxWidth: Int) -> CGImage? {
        guard image.width > maxWidth else { return image }
        let width = maxWidth
        let height = max(1, Int((Double(image.height) * Double(maxWidth) / Double(image.width)).rounded()))
        return bitmap(width: width, height: height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
    }

    static func bitmap(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        draw(context)
        return context.makeImage()
    }

    // MARK: - Desktop pictures

    /// Desktop pictures, decoded ahead of time. `NSWorkspace.desktopImageURL(for:)` only tells the
    /// picture of the Space currently shown on a screen, so the URL is remembered per Space every
    /// time a Space becomes current; Spaces never seen fall back to their display's current one.
    final class Wallpapers {
        static let shared = Wallpapers()
        private var urlBySpace: [CGSSpaceID: URL] = [:]
        private var urlByDisplay: [String: URL] = [:]
        private var images: [String: CGImage] = [:]        // key: url + pixel size
        private var loading: Set<String> = []
        private var observers: [NSObjectProtocol] = []
        private let queue = DispatchQueue(label: "app.altspace.transition.wallpaper", qos: .utility)

        private init() {
            let center = NSWorkspace.shared.notificationCenter
            observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                object: nil, queue: .main) { [weak self] _ in self?.learn() })
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in self?.learn() })
        }

        /// Records the current Space's picture on every display and decodes what is missing.
        func learn() {
            for screen in NSScreen.screens {
                guard let uuid = screen.displayUUID,
                      let url = NSWorkspace.shared.desktopImageURL(for: screen) else { continue }
                urlByDisplay[uuid] = url
                if let space = CGS.shared.currentSpaceID(on: uuid) { urlBySpace[space] = url }
                load(url, for: screen)
            }
        }

        /// The decoded picture for a Space, or nil while it is still loading / unreadable.
        func image(space: CGSSpaceID, display: Display) -> CGImage? {
            guard let url = urlBySpace[space] ?? urlByDisplay[display.uuid] else { return nil }
            return images[key(url, display)]
        }

        private func key(_ url: URL, _ display: Display) -> String {
            "\(url.path)@\(Int(display.quartzBounds.width * display.scale))x\(Int(display.quartzBounds.height * display.scale))"
        }

        private func load(_ url: URL, for screen: NSScreen) {
            guard let uuid = screen.displayUUID, let display = TransitionCapture.display(uuid: uuid) else { return }
            let key = key(url, display)
            guard images[key] == nil, !loading.contains(key) else { return }
            loading.insert(key)
            let pixels = CGSize(width: display.quartzBounds.width * display.scale,
                                height: display.quartzBounds.height * display.scale)
            queue.async { [weak self] in
                let image = Self.decodeFilling(url, pixels: pixels)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.loading.remove(key)
                    if let image { self.images[key] = image }
                }
            }
        }

        /// Decodes the picture and crops it aspect-fill to the display, into a ready bitmap.
        private static func decodeFilling(_ url: URL, pixels: CGSize) -> CGImage? {
            guard pixels.width > 0, pixels.height > 0,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(pixels.width, pixels.height)),
            ]
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let width = Int(pixels.width), height = Int(pixels.height)
            let iw = CGFloat(decoded.width), ih = CGFloat(decoded.height)
            let fill = max(pixels.width / iw, pixels.height / ih)
            let drawn = CGSize(width: iw * fill, height: ih * fill)
            let rect = CGRect(x: (pixels.width - drawn.width) / 2, y: (pixels.height - drawn.height) / 2,
                              width: drawn.width, height: drawn.height)
            return TransitionCapture.bitmap(width: width, height: height) { $0.draw(decoded, in: rect) }
        }
    }
}
