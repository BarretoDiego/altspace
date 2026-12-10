// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Pure geometry for the Space transition: no AppKit, no WindowServer, so it can be checked
/// against every monitor size and arrangement without a screen (`TransitionGeometry.selfCheck()`).
///
/// Conventions:
/// - Quartz: global, origin top-left of the PRIMARY display, y down (`CGDisplayBounds`, window frames).
/// - Cocoa: global, origin bottom-left of the PRIMARY display, y up (`NSScreen.frame`).
/// - Layer: one display's overlay, origin bottom-left of that display, y up, in points.
/// - Pixels: a captured `CGImage`, origin top-left, y down.
enum TransitionGeometry {

    // MARK: - Coordinate spaces

    /// Quartz → Cocoa. Always with the primary display's height, never the current screen's.
    static func cocoaRect(fromQuartz rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Cocoa → Quartz (the same flip; it is its own inverse).
    static func quartzRect(fromCocoa rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A window (global Quartz) inside one display's overlay frame (layer coordinates, y up).
    /// `content` is the part of the window a thumbnail actually holds, normalised 0…1 with a
    /// top-left origin (`Thumbnails.Entry.content`); pass the unit rect for the whole window.
    static func layerRect(window: CGRect, display: CGRect,
                          content: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> CGRect {
        let local = CGRect(x: window.minX - display.minX + content.minX * window.width,
                           y: window.minY - display.minY + content.minY * window.height,
                           width: content.width * window.width,
                           height: content.height * window.height)
        return CGRect(x: local.minX, y: display.height - local.maxY, width: local.width, height: local.height)
    }

    // MARK: - Strip

    /// The filmstrip for one display: one slot per Space of that display, side by side, each
    /// exactly the display's size, separated by `gap` points.
    struct Strip: Equatable {
        let slotSize: CGSize
        let gap: CGFloat
        let slots: Int
        let scale: CGFloat

        var pitch: CGFloat { slotSize.width + gap }
        var size: CGSize {
            CGSize(width: CGFloat(max(slots, 1)) * slotSize.width + CGFloat(max(slots - 1, 0)) * gap,
                   height: slotSize.height)
        }
        /// Backing pixels of one slot; captures of the display should have this size.
        var slotPixels: CGSize { CGSize(width: (slotSize.width * scale).rounded(), height: (slotSize.height * scale).rounded()) }

        /// Frame of slot `index` inside the strip layer (strip anchor at its bottom-left).
        func slotRect(_ index: Int) -> CGRect {
            CGRect(x: CGFloat(index) * pitch, y: 0, width: slotSize.width, height: slotSize.height)
        }

        /// The strip's x position that shows slot `position` (fractional while scrolling)
        /// exactly over the display.
        func offset(showing position: CGFloat) -> CGFloat {
            -position * pitch
        }

        /// Inverse of `offset(showing:)`: which (fractional) slot an x position shows.
        func position(forOffset offset: CGFloat) -> CGFloat {
            pitch > 0 ? -offset / pitch : 0
        }
    }

    static func strip(displaySize: CGSize, scale: CGFloat, slots: Int, gap: CGFloat = 18) -> Strip {
        Strip(slotSize: displaySize, gap: max(0, gap), slots: max(1, slots), scale: max(1, scale))
    }

    // MARK: - Menu bar

    /// Height in points of the menu bar band at the top of a display (0 when it auto-hides).
    /// `safeTop` covers the notch: the menu bar is at least as tall as the camera housing.
    static func menuBarHeight(frame: CGRect, visibleFrame: CGRect, safeTop: CGFloat) -> CGFloat {
        let fromVisible = max(0, frame.maxY - visibleFrame.maxY)
        guard fromVisible > 0 else { return 0 }
        return min(max(fromVisible, safeTop), frame.height / 4)
    }

    /// The menu bar band of a capture, in that image's pixels (top-left origin). Uses the image's
    /// real size, so a scaled display mode (framebuffer ≠ points × scale) still crops right.
    static func menuBarCrop(imagePixels: CGSize, displayPoints: CGSize, menuBarHeight: CGFloat) -> CGRect? {
        guard menuBarHeight > 0, displayPoints.height > 0, imagePixels.height > 0 else { return nil }
        let height = (menuBarHeight / displayPoints.height * imagePixels.height).rounded(.up)
        return CGRect(x: 0, y: 0, width: imagePixels.width, height: min(height, imagePixels.height))
    }

    /// Whether an image can stand in for a display (same aspect, within a pixel or two of rounding).
    static func fits(imagePixels: CGSize, displayPoints: CGSize) -> Bool {
        guard imagePixels.height > 0, displayPoints.height > 0 else { return false }
        let a = imagePixels.width / imagePixels.height
        let b = displayPoints.width / displayPoints.height
        return abs(a - b) / b < 0.01
    }

    // MARK: - Timing

    /// Fast for one step, a little longer for a long jump, never sluggish.
    static func duration(steps: CGFloat) -> TimeInterval {
        let distance = abs(steps)
        guard distance > 0.001 else { return 0 }
        if distance <= 1 { return 0.20 + 0.06 * Double(distance) }
        return min(0.48, 0.26 + 0.075 * Double(distance - 1))
    }

    /// Bezier control points of the scroll curve: brisk start, long soft landing (close to a
    /// critically damped spring), and a variant that keeps velocity when an animation is retargeted.
    static let scrollCurve: (Float, Float, Float, Float) = (0.28, 0.05, 0.10, 1.0)
    static let retargetCurve: (Float, Float, Float, Float) = (0.12, 0.40, 0.10, 1.0)

    // MARK: - Self-check

    /// A display in the matrix, described the way the WindowServer reports it.
    struct DisplayCase {
        let name: String
        let quartz: CGRect       // CGDisplayBounds
        let scale: CGFloat       // backingScaleFactor
        let menuBar: CGFloat     // points
    }

    /// Checks the geometry over a matrix of sizes and arrangements (ultrawide primary, 1080p,
    /// notched laptop, 5K@2x, portrait, displays left of and above the primary, mixed scales).
    /// Returns the failures; empty means every check passed.
    static func selfCheck() -> (checks: Int, failures: [String]) {
        var checks = 0
        var failures: [String] = []
        func expect(_ ok: Bool, _ message: @autoclosure () -> String) {
            checks += 1
            if !ok { failures.append(message()) }
        }
        func near(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.5) -> Bool { abs(a - b) <= eps }

        let primary = DisplayCase(name: "ultrawide 3440x1440 @1x (primary)",
                                  quartz: CGRect(x: 0, y: 0, width: 3440, height: 1440), scale: 1, menuBar: 25)
        let others: [DisplayCase] = [
            DisplayCase(name: "1080p right", quartz: CGRect(x: 3440, y: 0, width: 1920, height: 1080), scale: 1, menuBar: 25),
            DisplayCase(name: "13in notch left @2x", quartz: CGRect(x: -1470, y: 200, width: 1470, height: 956), scale: 2, menuBar: 37),
            DisplayCase(name: "5K @2x above", quartz: CGRect(x: 400, y: -1440, width: 2560, height: 1440), scale: 2, menuBar: 25),
            DisplayCase(name: "portrait 1080x1920 left-above", quartz: CGRect(x: -1080, y: -1200, width: 1080, height: 1920), scale: 1, menuBar: 25),
            DisplayCase(name: "1080p below", quartz: CGRect(x: 0, y: 1440, width: 1920, height: 1080), scale: 1, menuBar: 0),
        ]
        let primaryHeight = primary.quartz.height

        for display in [primary] + others {
            let tag = display.name
            // Quartz ↔ Cocoa round trip and the primary-height rule.
            let cocoa = cocoaRect(fromQuartz: display.quartz, primaryHeight: primaryHeight)
            expect(quartzRect(fromCocoa: cocoa, primaryHeight: primaryHeight) == display.quartz, "\(tag): round trip")
            expect(near(cocoa.maxY, primaryHeight - display.quartz.minY), "\(tag): cocoa top uses primary height")
            if display.quartz.maxY <= 0 { expect(cocoa.minY >= primaryHeight - 0.5, "\(tag): above primary must be above in Cocoa") }
            if display.quartz.minY >= primaryHeight { expect(cocoa.maxY <= 0.5, "\(tag): below primary must be below in Cocoa") }

            // Strip: slot = display size, offsets land exactly on slots, positions invert.
            for count in [1, 2, 5, 16] {
                let s = strip(displaySize: display.quartz.size, scale: display.scale, slots: count)
                expect(s.slotRect(0).size == display.quartz.size, "\(tag): slot size")
                expect(near(s.slotPixels.width, display.quartz.width * display.scale), "\(tag): slot pixels")
                expect(near(s.size.width, CGFloat(count) * display.quartz.width + CGFloat(count - 1) * s.gap), "\(tag): strip width")
                for i in 0..<count {
                    let x = s.offset(showing: CGFloat(i))
                    // The slot shown must start exactly at the display's left edge.
                    expect(near(x + s.slotRect(i).minX, 0, 0.001), "\(tag): slot \(i) aligned")
                    expect(near(s.position(forOffset: x), CGFloat(i), 0.0001), "\(tag): position inverse \(i)")
                }
                if count > 1 {
                    // Higher index scrolls left: the offset decreases.
                    expect(s.offset(showing: 1) < s.offset(showing: 0), "\(tag): forward moves content left")
                }
            }

            // A window filling the display maps to the whole layer; a window at the top-left
            // corner maps to the top of the layer (layer is y up).
            let full = layerRect(window: display.quartz, display: display.quartz)
            expect(full == CGRect(origin: .zero, size: display.quartz.size), "\(tag): full window = layer")
            let corner = CGRect(x: display.quartz.minX, y: display.quartz.minY, width: 400, height: 300)
            let mapped = layerRect(window: corner, display: display.quartz)
            expect(mapped.minX == 0 && near(mapped.maxY, display.quartz.height), "\(tag): top-left corner -> layer top-left")
            // Cropped thumbnail content: right half of the window.
            let half = layerRect(window: corner, display: display.quartz, content: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
            expect(near(half.minX, 200) && near(half.width, 200), "\(tag): content crop")

            // Menu bar crop scales with the real capture size (native and scaled modes).
            for factor in [display.scale, display.scale * 1.175] {
                let pixels = CGSize(width: display.quartz.width * factor, height: display.quartz.height * factor)
                let crop = menuBarCrop(imagePixels: pixels, displayPoints: display.quartz.size, menuBarHeight: display.menuBar)
                if display.menuBar == 0 {
                    expect(crop == nil, "\(tag): hidden menu bar has no crop")
                } else {
                    expect(crop.map { near($0.height, display.menuBar * factor, 1) } == true, "\(tag): menu crop @\(factor)")
                    expect(crop?.minY == 0 && crop?.width == pixels.width, "\(tag): menu crop is the top band")
                }
                expect(fits(imagePixels: pixels, displayPoints: display.quartz.size), "\(tag): capture fits")
            }
            let rotated = CGSize(width: display.quartz.height, height: display.quartz.width)
            if abs(display.quartz.width - display.quartz.height) > 10 {
                expect(!fits(imagePixels: rotated, displayPoints: display.quartz.size), "\(tag): wrong aspect rejected")
            }
        }

        // Menu bar height: plain, notched (safe area taller than visible gap), auto-hidden.
        let frame = CGRect(x: 0, y: 0, width: 1470, height: 956)
        expect(menuBarHeight(frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1470, height: 931), safeTop: 0) == 25, "menu bar plain")
        expect(menuBarHeight(frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1470, height: 924), safeTop: 37) == 37, "menu bar notch")
        expect(menuBarHeight(frame: frame, visibleFrame: frame, safeTop: 37) == 0, "menu bar auto-hidden")

        // Durations: 1 step ≈ 260 ms, long jumps capped, monotonic.
        expect(abs(duration(steps: 1) - 0.26) < 0.001, "duration 1 step")
        expect(duration(steps: 3) > duration(steps: 1) && duration(steps: 3) <= 0.48, "duration 3 steps")
        expect(duration(steps: 15) == 0.48, "duration cap")
        expect(duration(steps: 0) == 0, "duration zero")

        return (checks, failures)
    }
}
