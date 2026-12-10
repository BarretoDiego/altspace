// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Theme helpers shared by the overview, Exposé and the HUDs that are not SwiftUI-scoped
// (presentation timing, AppKit-driven animations).

extension AppearanceStore {
    /// The theme's motion tokens, without resolving a whole surface (motion does not depend on
    /// the screen, so this never evicts a per-screen style from the cache).
    var motion: MotionTokens {
        let settings = appearance.motion.sanitized()
        let reduce = settings.honorReduceMotion && system.reduceMotion
        var transition = settings.spaceTransition
        if reduce && transition == .slide { transition = .fade }
        return MotionTokens(speed: settings.speed, bounciness: settings.bounciness,
                            spaceTransition: transition, reduceMotion: reduce)
    }
}

/// A one-pixel rule in the surface's hairline colour (the themed `Hairline`).
struct ThemedHairline: View {
    let style: SurfaceStyle

    var body: some View {
        Rectangle()
            .fill(style.hairline)
            .frame(height: 1)
    }
}
