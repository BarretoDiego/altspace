# Mission Control

AltSpace interacts with Mission Control in three ways:

1. **Detecting** the native Mission Control and App Exposé, so they can be replaced while the
   [native takeover](ARCHITECTURE.md#native-takeover) is on.
2. **Drawing Space names** over the native Mission Control (optional, off by default).
3. Its own **Mission Control surface** (⌃⌥M): every Space of a display on top and a Space's
   windows at their real positions below, with drag between Spaces. It is a module, off by default.

Code: `MissionControlOverlay.swift` (detection, replacement, names strip) and
`MissionControlSurface*.swift` (the surface).

## Detecting the native Mission Control

On macOS 27 Mission Control isn't an application. `NSWorkspace` never reports it, and the Dock's
`AXExpose*` notifications, the old signal, are accepted but never posted (AltTab documents the same
for macOS 27). The reliable signal is the set of surfaces the `WindowManager` process draws while
it is open. AltSpace reads them with `CGWindowListCopyWindowInfo`:

| `WindowManager` surface | Mission Control closed | Mission Control open | App Exposé open |
|---|---|---|---|
| level 19, at least display-sized ("shield") | absent | one per display | one per display |
| level 14, the display's top band ("Spaces bar") | absent | one per display | absent |

- Shield **and** Spaces bar = Mission Control. Shield **without** the bar = App Exposé.
- The size check is required: a small Stage Manager surface also lives at level 19.
- Only owner name, layer and bounds are read. None of them needs Screen Recording, and window titles
  are never read.
- The probe runs every **120 ms** on the main run loop in `.common` mode, so it keeps firing while
  Mission Control tracks the mouse. One call costs about 0.25 ms.

When the takeover is on and the module that draws the replacement is on, AltSpace dismisses the
native overlay with one tagged synthetic Escape (one retry after 1.5 s, never during a mouse drag)
and opens its overview (for Mission Control) or Exposé (for App Exposé). This works whatever opened
the native one: a key, a gesture, a hot corner or a mouse button. Mission Control that AltSpace
opens on purpose, to add or remove a desktop, is excluded (`MissionControlOverlay.suppress`).

## Space names in Mission Control

Off by default. Turn it on in Settings › Modules › Native Mission Control › *Show Space names in
Mission Control*.

While Mission Control is open, one transparent, click-through panel per display is ordered above
the shield (level `.screenSaver + 2`, never key, `orderFrontRegardless`). Each panel shows a
centred strip of chips: a colour dot and the Space name, with the current Space filled like the
system's own label.

**Where it goes.** The strip is anchored to the Spaces bar, the one part of Mission Control's layout
that is a fixed, known rectangle. It sits 34 pt below the top of the display, in the empty band
under the system's "Desktop N" row. It is **not** pinned to each thumbnail: thumbnail geometry is
private and moves with the number of windows, and guessing it would put names in the wrong place.
The strip is ordered left to right like the Spaces bar, so the mapping is unambiguous.

**Calibration** (no rebuild needed):

```sh
defaults write app.altspace.AltSpace MissionControlOverlay.topInset -float 40   # default 34
```

`ALTSPACE_MC_OVERLAY=0` in the environment turns the panels off.

**Known limits:**

- macOS draws its own "Desktop N" row above the names. AltSpace doesn't cover it.
- The chips aren't clickable. The panel is click-through so Mission Control keeps every interaction.
- The vertical anchor was calibrated on macOS 27. A build that moves the Spaces bar would need
  `topInset` recalibrated.
- There is no fade. The strip appears on the first poll after Mission Control opens and disappears
  on the first poll after it closes.

## The Mission Control surface

Turn on **Spaces and windows (Mission Control)** in Settings › Modules, then press **⌃⌥M** (or open
`altspace://mission-control`). It is off by default until it renders every desk reliably.

```text
┌ Spaces   drag a window onto a Space                               Display name ┐
├──────────────────────────────────────────────────────────────────────────────────┤
│        [ 1 │ Desktop 1 ]   [ 2 │ Desktop 2 ]   …   [ + ]    ← Spaces bar, 16:10   │
├──────────────────────────────────────────────────────────────────────────────────┤
│   ┌──────────────────────────────────────────────────────────────────────────┐   │
│   │  windows of the shown Space at their real size and position               │   │
│   └──────────────────────────────────────────────────────────────────────────┘   │
├──────────────────────────────────────────────────────────────────────────────────┤
│ 2 Spaces · 4 windows on this display                  ←/→ Space   ↵ open   esc   │
└──────────────────────────────────────────────────────────────────────────────────┘
```

- **Spaces bar:** a 16:10 miniature per Space of that display, in Mission Control order, with its
  number, name and colour. A drop target lights up. The **+** tile creates a Space on that display
  and moves the dropped window there.
- **Desk:** the windows of the shown Space, normalised against the screen's usable frame and drawn
  back to front, so overlaps read as they really are.
- **Hidden Spaces show ghost tiles.** The WindowServer returns black frames for windows on a Space
  that isn't on screen. Those windows are drawn as an app icon, name and title at their real
  position and size, never as a fake preview. Live pixels appear only for the Space that is on
  screen.

| Gesture | Result |
|---|---|
| Hover a Space tile | Previews that Space's windows on the desk without switching |
| Click a Space tile · double-click or ↵ | Select it · switch to it and close |
| ← / → | Previous / next Space of the display |
| Click a window · double-click | Select it · focus it and close |
| Drag a window onto a Space tile or **+** | Move it there through `WindowMover` |
| Drag a window on the desk | Reposition it, with Snap zones when Snap is on |
| Click the empty desk · Esc | Close |

Moves go through [`WindowMover`](MOVE-WINDOWS.md). If the chosen strategy isn't silent (title-bar
drag, a display hop that would switch a Space), the panels hide and stop taking input for the
duration, because the real window needs the desktop. The footer reports the result or the mover's
own error text.

**Panels.** One borderless, non-activating panel per display at `.screenSaver`, created on show and
destroyed on close. Opening it closes the overview, Exposé, the switcher and Launchpad. A 2 s
timer refreshes topology and thumbnails while it is open, and a screen-parameter change closes it.

**Limits:** previews of hidden Spaces are ghosts (a macOS limitation). Title-bar-drag moves need
Accessibility and the system *Move left/right a space* shortcuts. Two windows of the same app at
exactly the same frame collapse into one tile, as in the overview cards.

## Debugging

- `--mission-control-selftest` checks the drop and snap-zone resolver (pure).
- `--mission-control-snapshots [dir]` renders the surface offscreen to PNGs.
- Debug builds only: `ALTSPACE_MC_LOG_LAYOUT=1` logs the surface's layout decisions, and
  `ALTSPACE_MC_PREVIEW=<n>` / `ALTSPACE_MC_DROP=<n>` force a previewed Space or a highlighted drop
  target, for screenshots.
