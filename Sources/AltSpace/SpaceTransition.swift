import AppKit
import CoreGraphics

/// A controlled transition for Space changes.
///
/// The WindowServer's own switch is instant and has no animation hook on this macOS (symbolic
/// hotkeys for "move a Space left/right" are not honoured for synthetic events, and
/// `CGSSetWorkspaceWithTransition` is gone). So the animation is ours: take one frame of the
/// display, switch underneath, then slide that frame away. The desktop underneath is already the
/// destination, so nothing can glitch mid-transition.
final class SpaceTransition {
    static let shared = SpaceTransition()

    private var overlay: NSWindow?
    private var work: DispatchWorkItem?

    private init() {}

    /// Runs `switchSpace` between two frames of animation. Falls back to a plain switch when
    /// the preference is off, the screen cannot be captured, or the call is not on main.
    func perform(from: SpaceRef?, to: SpaceRef, switchSpace: @escaping () -> Void) {
        guard Preferences.animateSpaceSwitch,
              Thread.isMainThread,
              let screen = NSScreen.screens.first(where: { $0.displayUUID == to.displayUUID }),
              let image = capture(screen: screen)
        else {
            HotkeyLog.write("transition: skipped (pref=\(Preferences.animateSpaceSwitch) screen=\(NSScreen.screens.contains { $0.displayUUID == to.displayUUID }))")
            switchSpace()
            return
        }

        cancel()

        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .black
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let view = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.image = NSImage(cgImage: image, size: screen.frame.size)
        view.imageScaling = .scaleAxesIndependently
        window.contentView = view
        window.orderFront(nil)
        overlay = window
        HotkeyLog.write("transition: overlay shown")

        // The real switch happens behind the frozen frame.
        switchSpace()

        // Forward goes to the left, backward to the right — the direction the desktop would move.
        let forward = to.number >= (from?.number ?? to.number)
        let dx = (forward ? -1 : 1) * screen.frame.width

        // Step the frame ourselves instead of NSAnimationContext: window animations on borderless
        // accessory-app windows are not dependable, and a stuck overlay would freeze the screen.
        let started = Date()
        let duration: TimeInterval = 0.24
        let origin = screen.frame.origin
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak window] t in
            guard let window else { t.invalidate(); return }
            let progress = min(1, Date().timeIntervalSince(started) / duration)
            let eased = 1 - pow(1 - progress, 3)          // easeOutCubic
            window.setFrameOrigin(NSPoint(x: origin.x + dx * CGFloat(eased), y: origin.y))
            if progress >= 1 {
                t.invalidate()
                window.orderOut(nil)
                window.contentView = nil
                window.close()
                if self?.overlay === window { self?.overlay = nil }
                HotkeyLog.write("transition: overlay removed")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        work = DispatchWorkItem { [weak self, weak window] in
            window?.orderOut(nil)
            window?.contentView = nil
            window?.close()
            if self?.overlay === window { self?.overlay = nil }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.2, execute: work!)
    }

    /// Removes any in-flight overlay, so a fast second switch cannot leave a frozen frame behind.
    func cancel() {
        work?.cancel()
        work = nil
        overlay?.orderOut(nil)
        overlay?.contentView = nil
        overlay?.close()
        overlay = nil
    }

    private func capture(screen: NSScreen) -> CGImage? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        // Deprecated but still the only synchronous full-display capture; requires Screen Recording.
        return CGDisplayCreateImage(CGDirectDisplayID(truncating: number))
    }
}
