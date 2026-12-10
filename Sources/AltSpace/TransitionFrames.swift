// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import QuartzCore

/// Stand-in frames for Spaces the strip passes through (and for the destination until its real
/// capture lands). Built as layer trees around images that are already decoded, so building a
/// whole strip costs layer allocations, not pixel work.
enum TransitionFrames {

    /// The last real frame of the Space when one is recent, otherwise a composition of its desktop
    /// picture and its windows' cached thumbnails at their real positions.
    static func placeholder(space id: CGSSpaceID, display: TransitionCapture.Display, size: CGSize) -> CALayer {
        let bounds = CGRect(origin: .zero, size: size)
        if let cached = TransitionCapture.FrameCache.shared.image(for: id, fitting: size) {
            let layer = CALayer()
            layer.frame = bounds
            layer.contents = cached
            layer.contentsGravity = .resize
            layer.contentsScale = display.scale
            return layer
        }
        return composed(space: id, display: display, bounds: bounds)
    }

    static func composed(space id: CGSSpaceID, display: TransitionCapture.Display, bounds: CGRect) -> CALayer {
        let container = CALayer()
        container.frame = bounds
        container.masksToBounds = true
        container.contentsScale = display.scale

        if let wallpaper = TransitionCapture.Wallpapers.shared.image(space: id, display: display) {
            let base = CALayer()
            base.frame = bounds
            base.contents = wallpaper
            base.contentsGravity = .resizeAspectFill
            base.contentsScale = display.scale
            container.addSublayer(base)
        } else {
            let base = CAGradientLayer()
            base.frame = bounds
            base.colors = [NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.17, alpha: 1).cgColor,
                           NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.06, alpha: 1).cgColor]
            base.startPoint = CGPoint(x: 0.5, y: 1)
            base.endPoint = CGPoint(x: 0.5, y: 0)
            container.addSublayer(base)
        }

        guard let space = SpacesModel.shared.spaces.first(where: { $0.id == id }) else { return container }
        // Bottom-most first so the front window ends up on top.
        for window in SpacesModel.shared.cardWindows(for: space, limit: 10).reversed() {
            // Only a real picture (`image(for:)` is nil for a window never seen on screen): the
            // icon card stands in otherwise, never a black slab.
            let image = Thumbnails.shared.image(for: window.id)
            let content = image == nil ? nil : Thumbnails.shared.entry(for: window.id)?.content
            let rect = TransitionGeometry.layerRect(window: window.frame, display: display.quartzBounds,
                                                    content: content ?? CGRect(x: 0, y: 0, width: 1, height: 1))
            guard rect.width >= 8, rect.height >= 8, rect.intersects(bounds) else { continue }
            container.addSublayer(windowLayer(rect: rect, image: image, pid: window.pid, scale: display.scale))
        }
        return container
    }

    private static func windowLayer(rect: CGRect, image: CGImage?, pid: pid_t, scale: CGFloat) -> CALayer {
        let radius: CGFloat = 10
        let holder = CALayer()
        holder.frame = rect
        holder.shadowColor = NSColor.black.cgColor
        holder.shadowOpacity = 0.35
        holder.shadowRadius = 14
        holder.shadowOffset = CGSize(width: 0, height: -6)
        holder.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: rect.size),
                                   cornerWidth: radius, cornerHeight: radius, transform: nil)

        let face = CALayer()
        face.frame = CGRect(origin: .zero, size: rect.size)
        face.cornerRadius = radius
        face.masksToBounds = true
        face.contentsScale = scale
        if let image {
            face.contents = image
            face.contentsGravity = .resize
        } else {
            // No thumbnail yet: a quiet card with the app icon, never an empty hole.
            face.backgroundColor = NSColor(white: 0.16, alpha: 0.92).cgColor
            face.borderColor = NSColor(white: 1, alpha: 0.10).cgColor
            face.borderWidth = 1
            if let icon = icon(for: pid) {
                let side = min(72, rect.width * 0.4, rect.height * 0.4)
                let badge = CALayer()
                badge.frame = CGRect(x: (rect.width - side) / 2, y: (rect.height - side) / 2, width: side, height: side)
                badge.contents = icon
                badge.contentsGravity = .resizeAspect
                badge.contentsScale = scale
                face.addSublayer(badge)
            }
        }
        holder.addSublayer(face)
        return holder
    }

    private static var icons: [pid_t: CGImage] = [:]

    private static func icon(for pid: pid_t) -> CGImage? {
        if let cached = icons[pid] { return cached }
        guard let image = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 128, height: 128)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        if icons.count > 64 { icons.removeAll() }
        icons[pid] = cg
        return cg
    }
}
