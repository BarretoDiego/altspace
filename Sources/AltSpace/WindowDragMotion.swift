// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI

/// "Animate window drag" (Settings › Windows › Drag › Options). One switch for AltSpace's own
/// motion when a window is dragged to another Space from a surface (the Spaces overview today;
/// Exposé reads the same flag): the spring that shows the window landing on its destination card,
/// the short pause that lets that spring be seen before a carry takes the screen, and the icons
/// gliding between desktop docks.
///
/// It cannot remove macOS's own desktop slide: when the only way to move a window is to carry it
/// (an app with several windows on the same display), the Space still flips once. `WindowMover`
/// is not touched by this flag.
enum WindowDragMotion {
    static let defaultsKey = "windows.animateDrag"

    /// Default on, like every motion in AltSpace; Reduce Motion is honoured separately.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    /// The transaction a pending move (and its end) is published in. `nil` = the cards update in
    /// place: the setting is off, or Reduce Motion is on (a spring is motion, not a fade).
    static var moveAnimation: Animation? {
        moveAnimation(enabled: isEnabled, reduceMotion: AppearanceStore.shared.motion.reduceMotion)
    }

    /// How long a carry waits after the card shows the window on its destination before the
    /// overview steps aside. The wait exists only so the spring can be seen; without it, none.
    static var carryLead: TimeInterval { carryLead(enabled: isEnabled) }

    /// Wraps any other drag-related animation (dock icons, slot swaps): `nil` while the setting is off.
    static func gate(_ animation: Animation?) -> Animation? { isEnabled ? animation : nil }

    // MARK: - Pure (selftest)

    static func moveAnimation(enabled: Bool, reduceMotion: Bool) -> Animation? {
        guard enabled, !reduceMotion else { return nil }
        return .spring(response: 0.38, dampingFraction: 0.86)
    }

    static func carryLead(enabled: Bool) -> TimeInterval { enabled ? 0.26 : 0 }
}
