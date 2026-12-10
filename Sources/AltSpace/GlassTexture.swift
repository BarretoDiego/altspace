// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import CoreGraphics

/// A very fine noise, generated once, used at a few percent opacity to give the glass a physical
/// grain. A perfectly smooth gradient reads as plastic; a hint of noise reads as glass.
enum GlassGrain {
    private static var cached: CGImage?

    static func image(size: CGFloat = 180) -> CGImage? {
        if let cached { return cached }
        let dimension = Int(size)
        guard let context = CGContext(data: nil, width: dimension, height: dimension,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        var generator = SystemRandomNumberGenerator()
        for y in 0..<dimension {
            for x in 0..<dimension {
                // Coarse enough to survive scaling down, quiet enough not to sparkle.
                let value = UInt8.random(in: 96...160, using: &generator)
                context.setFillColor(gray: CGFloat(value) / 255, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        cached = context.makeImage()
        return cached
    }
}

/// The physical layer of the glass: grain + a specular top edge + a soft inner rim.
/// Drawn over the host window's frost, under the content.
struct GlassTexture: View {
    var isDark: Bool
    var grainOpacity: Double = 0.035
    var cornerRadius: CGFloat = 0

    var body: some View {
        ZStack {
            if let grain = GlassGrain.image() {
                Image(decorative: grain, scale: 1)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(grainOpacity)
            }

            // Light falling on the top edge, gone by the middle.
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.10 : 0.35), location: 0),
                    .init(color: .white.opacity(0.02), location: 0.28),
                    .init(color: .clear, location: 0.65),
                ],
                startPoint: .top, endPoint: .bottom
            )

            // A faint vignette keeps the eye on the middle of the surface.
            RadialGradient(colors: [.clear, .black.opacity(isDark ? 0.16 : 0.05)],
                           center: .center, startRadius: 120, endRadius: 1400)

            if cornerRadius > 0 {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(isDark ? 0.10 : 0.45), lineWidth: 1)
                    .padding(0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A real, system frost placed behind the SwiftUI tree at window level.
/// `NSVisualEffectView` inside an `NSHostingView` does not reliably sample the desktop, so the
/// window owns the blur and SwiftUI only paints the tint, the scrim and the grain on top.
final class FrostView: NSVisualEffectView {
    init(material: NSVisualEffectView.Material = .hudWindow, appearance: NSAppearance? = nil) {
        super.init(frame: .zero)
        self.material = material
        self.blendingMode = .behindWindow
        self.state = .active
        if let appearance { self.appearance = appearance }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

extension EnvironmentValues {
    /// True when the host window already frosts the desktop, so the surface must not draw its own
    /// material (it would double up and read as a flat grey sheet).
    @Entry var appearanceHostFrosts: Bool = false
}
