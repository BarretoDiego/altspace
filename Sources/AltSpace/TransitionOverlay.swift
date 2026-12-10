// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import QuartzCore

/// One display's transition overlay: a borderless window above everything, holding a layer-hosted
/// filmstrip with one slot per Space of that display. The scroll itself is a single
/// `CABasicAnimation` on the strip's position, so it runs on the render server at the display's
/// refresh rate no matter what the main thread is doing.
///
/// Lifetime rules (see the common brief): created per transition, never reused after `teardown()`,
/// `isReleasedWhenClosed = false`, destroyed with `orderOut` + `contentView = nil` + `close()`,
/// liveness tracked by `isAlive`, never by `NSWindow.isVisible`.
final class TransitionOverlay: NSObject {
    enum Mode { case scroll, fade }

    let display: TransitionCapture.Display
    let spaceIDs: [CGSSpaceID]
    let mode: Mode
    let geometry: TransitionGeometry.Strip
    private(set) var targetSpace: CGSSpaceID
    private(set) var isAlive = true
    /// Called once, after the overlay is gone.
    var onFinished: ((TransitionOverlay) -> Void)?

    private var window: NSWindow?
    private let root = CALayer()
    private let strip = CALayer()
    private let menuBar = CALayer()
    private var slots: [CGSSpaceID: CALayer] = [:]
    private var realFrames: Set<CGSSpaceID> = []
    private var generation = 0
    private var hardStop: DispatchWorkItem?
    private var displayLink: CADisplayLink?

    // Measurements (CACurrentMediaTime), logged when the overlay goes away.
    let triggerAt: CFTimeInterval
    private(set) var shownAt: CFTimeInterval = 0
    private(set) var animationStartAt: CFTimeInterval = 0
    private(set) var firstMoveAt: CFTimeInterval = 0
    private(set) var endAt: CFTimeInterval = 0
    private(set) var lastDuration: TimeInterval = 0
    private(set) var retargets = 0
    private var startX: CGFloat = 0
    private var ticks = 0
    private var lastTick: CFTimeInterval = 0
    private(set) var maxMainGap: CFTimeInterval = 0
    var destinationNote = "dest=pending"

    private static let scrollKey = "altspace.scroll"
    private static let revealKey = "altspace.reveal"

    init(display: TransitionCapture.Display, spaceIDs: [CGSSpaceID], mode: Mode,
         source: CGSSpaceID, sourceImage: CGImage, target: CGSSpaceID, triggerAt: CFTimeInterval) {
        self.display = display
        self.spaceIDs = spaceIDs
        self.mode = mode
        self.targetSpace = target
        self.triggerAt = triggerAt
        self.geometry = TransitionGeometry.strip(displaySize: display.cocoaFrame.size, scale: display.scale,
                                                 slots: mode == .scroll ? spaceIDs.count : 1)
        super.init()
        build(source: source, sourceImage: sourceImage)
    }

    // MARK: - Building

    private func build(source: CGSSpaceID, sourceImage: CGImage) {
        let size = display.cocoaFrame.size
        let scale = display.scale

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        root.frame = CGRect(origin: .zero, size: size)
        root.contentsScale = scale
        root.masksToBounds = true
        root.backgroundColor = mode == .scroll ? NSColor(white: 0.03, alpha: 1).cgColor : nil

        strip.anchorPoint = .zero
        strip.bounds = CGRect(origin: .zero, size: geometry.size)
        strip.contentsScale = scale
        root.addSublayer(strip)

        if mode == .scroll {
            for (index, id) in spaceIDs.enumerated() {
                let slot = slotLayer(frame: geometry.slotRect(index))
                if id == source {
                    slot.addSublayer(imageLayer(sourceImage, frame: slot.bounds))
                    realFrames.insert(id)
                } else {
                    slot.addSublayer(TransitionFrames.placeholder(space: id, display: display, size: size))
                }
                strip.addSublayer(slot)
                slots[id] = slot
            }
            let start = spaceIDs.firstIndex(of: source) ?? 0
            strip.position = CGPoint(x: geometry.offset(showing: CGFloat(start)), y: 0)
            startX = strip.position.x

            // The menu bar does not travel with the desktops (as with the native swipe): it is a
            // static band showing the source's bar, cross-faded to the destination's once that is
            // captured. Intermediate Spaces have no real menu bar to show anyway.
            if let crop = TransitionGeometry.menuBarCrop(imagePixels: CGSize(width: sourceImage.width, height: sourceImage.height),
                                                        displayPoints: size, menuBarHeight: display.menuBarHeight),
               let band = sourceImage.cropping(to: crop) {
                menuBar.frame = CGRect(x: 0, y: size.height - display.menuBarHeight, width: size.width, height: display.menuBarHeight)
                menuBar.contents = band
                menuBar.contentsGravity = .resize
                menuBar.contentsScale = scale
                root.addSublayer(menuBar)
            }
        } else {
            let slot = slotLayer(frame: geometry.slotRect(0))
            slot.addSublayer(imageLayer(sourceImage, frame: slot.bounds))
            strip.addSublayer(slot)
            strip.position = .zero
        }
        CATransaction.commit()
    }

    private func slotLayer(frame: CGRect) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.masksToBounds = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsScale = display.scale
        return layer
    }

    private func imageLayer(_ image: CGImage, frame: CGRect) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.contents = image
        layer.contentsGravity = .resize
        layer.contentsScale = display.scale
        return layer
    }

    // MARK: - Window

    /// Puts the frozen source frame on screen. Call before the Space changes.
    func show() {
        let window = TransitionWindow(contentRect: display.cocoaFrame, styleMask: .borderless,
                                      backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.setFrame(display.cocoaFrame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: display.cocoaFrame.size))
        view.layer = root            // layer-hosting: AppKit never redraws or re-lays this tree
        view.wantsLayer = true
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window
        shownAt = CACurrentMediaTime()

        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        // Armed now in case the scroll never starts; `scroll(to:)` re-arms it per trigger.
        armHardStop(after: 0.7)
    }

    // MARK: - Animation

    /// Scrolls the strip to `target` from wherever it is now (also mid-flight: a new switch
    /// while scrolling continues from the visible position instead of jumping).
    /// `spec` is the theme's Space transition: its duration sets the fade length and scales the
    /// scroll's (1-step slide = 0.24 s at speed 1); its bounce adds a bounded overshoot to a fresh
    /// scroll, sampled from `spec.progress` into a key-frame animation (still render-server driven).
    @discardableResult
    func scroll(to target: CGSSpaceID, reduceMotion: Bool, spec: SpaceTransitionSpec? = nil) -> TimeInterval {
        guard isAlive else { return 0 }
        let retargeting = animationStartAt > 0
        if retargeting { retargets += 1 }
        targetSpace = target
        generation += 1
        let generation = self.generation

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.removeAnimation(forKey: Self.revealKey)
        root.opacity = 1

        let duration: TimeInterval
        if mode == .fade || reduceMotion {
            duration = spec.map { max(0.06, $0.duration) } ?? 0.18
            CATransaction.setCompletionBlock { [weak self] in self?.animationEnded(generation) }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            strip.opacity = 0
            strip.add(fade, forKey: Self.scrollKey)
        } else {
            guard let slot = spaceIDs.firstIndex(of: target) else {
                CATransaction.commit()
                teardown(reason: "unknown target")
                return 0
            }
            let fromX = (strip.presentation() ?? strip).position.x
            let toX = geometry.offset(showing: CGFloat(slot))
            let steps = geometry.position(forOffset: fromX) - CGFloat(slot)
            // Theme speed: 0.24 s is the base slide the spec is expressed against.
            let speedScale = spec.map { $0.duration / 0.24 } ?? 1
            duration = max(retargeting ? 0.18 : 0.2, TransitionGeometry.duration(steps: steps)) * speedScale
            let curve = retargeting ? TransitionGeometry.retargetCurve : TransitionGeometry.scrollCurve

            CATransaction.setCompletionBlock { [weak self] in self?.animationEnded(generation) }
            let move: CAAnimation
            if let spec, spec.bounce > 0.01, !retargeting {
                // Overshoot only where a neighbouring Space exists: clamp to the strip's ends.
                let ends = [geometry.offset(showing: 0), geometry.offset(showing: CGFloat(max(spaceIDs.count - 1, 0)))]
                let low = ends.min() ?? toX, high = ends.max() ?? toX
                let samples = 48
                let keyframes = CAKeyframeAnimation(keyPath: "position.x")
                keyframes.values = (0...samples).map { i -> CGFloat in
                    let p = CGFloat(spec.progress(Double(i) / Double(samples)))
                    return min(max(fromX + (toX - fromX) * p, low), high)
                }
                keyframes.calculationMode = .linear
                keyframes.duration = duration
                move = keyframes
            } else {
                let basic = CABasicAnimation(keyPath: "position.x")
                basic.fromValue = fromX
                basic.toValue = toX
                basic.duration = duration
                basic.timingFunction = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
                move = basic
            }
            strip.position = CGPoint(x: toX, y: 0)
            strip.add(move, forKey: Self.scrollKey)
            if !retargeting { startX = fromX }
        }
        CATransaction.commit()
        CATransaction.flush()

        if animationStartAt == 0 { animationStartAt = CACurrentMediaTime() }
        lastDuration = duration
        armHardStop(after: duration)
        return duration
    }

    /// The strip landed: reveal the real screen beneath with a very short fade (it is the same
    /// picture when the destination capture arrived, and hides any late window raise otherwise).
    private func animationEnded(_ generation: Int) {
        guard isAlive, generation == self.generation else { return }
        endAt = CACurrentMediaTime()
        if mode == .fade {
            teardown(reason: "done")
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, generation == self.generation else { return }
            self.teardown(reason: "done")
        }
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = 1
        reveal.toValue = 0
        reveal.duration = realFrames.contains(targetSpace) ? 0.06 : 0.12
        root.opacity = 0
        root.add(reveal, forKey: Self.revealKey)
        CATransaction.commit()
    }

    /// Never let an overlay outlive its animation by more than a beat; ≤ 1.2 s after the last trigger.
    private func armHardStop(after duration: TimeInterval) {
        hardStop?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.teardown(reason: "hard timeout") }
        hardStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(1.2, duration + 0.5), execute: work)
    }

    // MARK: - Real frames

    /// Swaps a Space's placeholder for a real capture, cross-fading when it is on screen.
    func setReal(_ image: CGImage, for space: CGSSpaceID) {
        guard isAlive, mode == .scroll, let slot = slots[space] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let layer = imageLayer(image, frame: slot.bounds)
        slot.addSublayer(layer)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.12
        layer.add(fade, forKey: "in")
        realFrames.insert(space)

        if space == targetSpace, menuBar.superlayer != nil,
           let crop = TransitionGeometry.menuBarCrop(imagePixels: CGSize(width: image.width, height: image.height),
                                                    displayPoints: display.cocoaFrame.size,
                                                    menuBarHeight: display.menuBarHeight),
           let band = image.cropping(to: crop) {
            let swap = CABasicAnimation(keyPath: "contents")
            swap.fromValue = menuBar.contents
            swap.toValue = band
            swap.duration = 0.12
            menuBar.contents = band
            menuBar.add(swap, forKey: "contents")
        }
        CATransaction.commit()
    }

    // MARK: - Teardown

    func teardown(reason: String) {
        guard isAlive else { return }
        isAlive = false
        if endAt == 0 { endAt = CACurrentMediaTime() }
        hardStop?.cancel()
        hardStop = nil
        displayLink?.invalidate()
        displayLink = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.removeAllAnimations()
        root.removeAllAnimations()
        CATransaction.commit()
        if let window {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window = nil
        slots.removeAll()
        destinationNote += " end=\(reason)"
        onFinished?(self)
        onFinished = nil
    }

    // MARK: - Measurement

    /// Main-thread display-link probe: when the strip first visibly moved, and the longest gap
    /// between callbacks (a main-thread stall indicator; the scroll itself runs on the render server).
    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if lastTick > 0 { maxMainGap = max(maxMainGap, now - lastTick) }
        lastTick = now
        ticks += 1
        if firstMoveAt == 0, animationStartAt > 0 {
            let layer = strip.presentation() ?? strip
            let moved = mode == .fade ? layer.opacity < 0.99 : abs(layer.position.x - startX) > 0.5
            if moved { firstMoveAt = now }
        }
    }

    var summary: String {
        func ms(_ t: CFTimeInterval) -> String { t > 0 ? String(format: "%.0f", (t - triggerAt) * 1000) : "-" }
        return "display=\(display.uuid.prefix(8)) mode=\(mode) slots=\(spaceIDs.count) dur=\(String(format: "%.0f", lastDuration * 1000))ms "
            + "shown=+\(ms(shownAt)) anim=+\(ms(animationStartAt)) firstMove=+\(ms(firstMoveAt)) end=+\(ms(endAt)) "
            + "retargets=\(retargets) ticks=\(ticks) maxMainGap=\(String(format: "%.0f", maxMainGap * 1000))ms \(destinationNote)"
    }
}

/// Borderless, never key, never constrained below the menu bar.
private final class TransitionWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
