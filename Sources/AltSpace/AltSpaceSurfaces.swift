// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Every full-screen or keyboard-owning surface AltSpace can put up, asked as one.
///
/// Triggers that open a surface by themselves (hot corners, the native Mission Control
/// replacement) must not fire on top of another one of ours: a corner reached while dragging in
/// the Mission Control surface, or the overview stacking over Launchpad, reads as the app
/// opening things at random.
enum AltSpaceSurfaces {
    /// True while any of our surfaces is on screen, the switcher session holds the keyboard, or
    /// a Space transition is animating.
    static var anyVisible: Bool {
        Panels.shared.isVisible
            || ExposeController.shared.isVisible
            || MissionControlSurface.shared.isVisible
            || LaunchpadSurface.shared.isVisible
            || SwitcherController.shared.isActive
            || SpaceTransition.shared.isRunning
    }

    /// Closes whatever of ours is up, without committing a selection, and gives the keyboard back
    /// to the app that had it. Used when a native Mission Control press arrives while ours is
    /// showing: the press means "close", exactly like Esc. The hand-back waits a moment so the
    /// synthetic Escape that dismisses the native overlay drains first and never reaches that app.
    static func closeAll() {
        Panels.shared.cancelAllSurfaces(focusAfter: 0.15)
    }
}
