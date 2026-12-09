# Mission Control names overlay

Status: spike with a working detector and a name strip. Everything below was measured on this
machine (macOS 27.3, 26C5056a, SIP on, no root, 2 displays of 1920×1080, 6 Spaces) on 2026-12-09.

The feature: while Mission Control is open, AltSpace draws each Space's name on top of it.

## TL;DR

| Question | Answer |
|---|---|
| Can Mission Control be detected reliably? | **Yes.** Screen-sized shield (level 19) + Spaces bar (level 14), both owned by `WindowManager`. No permission, no AX notifications. |
| Can a panel be drawn above Mission Control? | **Needs the live run** — see “Proof” below. Panels are created at `.screenSaver + 2` and are click-through. |
| Can the labels be pinned to each thumbnail? | **No.** Thumbnail geometry is private and moves with window layout. The strip is anchored to the Spaces bar instead, which is a fixed, known rectangle. |
| Does it cost CPU? | One `CGWindowListCopyWindowInfo` per 120 ms while the app runs (~0.25 ms each). Nothing while Mission Control is closed except that probe. |

## 1. Detecting Mission Control

Mission Control is not an application on macOS 27. `NSWorkspace` never reports an app called
“Mission Control”, and the Dock's `AXExpose*` notifications — the old way — are accepted and never
posted (the same finding AltTab documents for 27). The only reliable signal is the overlay the
window manager draws for the duration of the gesture:

```
WindowManager  layer 19  "ExposeShieldWindow"   {0,0,1920,1080} and {1920,-44,1920,1080}
WindowManager  layer 14  "Spaces Bar"           {0,0,1920,96}   and {1920,-44,1920,96}
WindowManager  layer  2  "Window Highlight Overlay"
WindowManager  layer 16  "Gesture Blocking Overlay"  (this one also exists with MC closed)
Dock           layer 20  full-screen                (also exists with MC closed — not a signal)
```

Measured with `CGWindowListCopyWindowInfo`, Mission Control closed vs open (`/tmp/mc-*.png`):

| Surface | MC closed | MC open |
|---|---|---|
| `WindowManager` level 19, screen-sized | absent | present, one per display |
| `WindowManager` level 14 (Spaces bar) | absent | present, one per display |
| Dock full-screen window level 20 | present | present |

So the detector is: **a level-19 surface at least as large as one display, plus a level-14 surface.**
Shield alone is App Exposé (that is exactly how macOS tells them apart); the Spaces bar is what
makes it Mission Control. A 66×82 Stage Manager stage icon also lives at level 19 on 27, which is why
the size check is mandatory — without it, every App Exposé and some stage transitions would trigger.

Only `kCGWindowOwnerName`, `kCGWindowLayer` and `kCGWindowBounds` are read. None of them require
Screen Recording, so the overlay works before the user grants anything.

The code polls every **120 ms** on the main run loop (`Timer` in `.common` mode so it keeps firing
while Mission Control tracks the mouse). Detection fires one poll — ≤120 ms — after the shield
appears, i.e. during Mission Control's own opening animation.

`isMissionControlVisible()` is internal and returns the same answer without touching the panels.

## 2. Drawing above it

One `NSPanel` per display:

```swift
styleMask        [.borderless, .nonactivatingPanel]
isOpaque         false, backgroundColor .clear, hasShadow false
ignoresMouseEvents true          // Mission Control keeps every click
level            .screenSaver + 2 (1002)   // MC shield is 19, Dock 20, thumbnails 0
collectionBehavior [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
canBecomeKey     false
```

Ordered with `orderFrontRegardless()`, never `makeKeyAndOrderFront`, so focus never leaves Mission
Control. The panel is created on first detection and reused; `orderOut` on exit. Panels belong to
this process, so a killed app cannot leave one behind; `stop()` also removes them for a clean quit.

## 3. Where the labels go (and what is guessed)

The system's own label row was measured on the screenshots, not assumed:

- Spaces bar: exactly the display's top band, **96 px tall**, full width (`{0,0,1920,96}` per display
  in Quartz coordinates; the second display's bar is `{1920,-44,1920,96}` because that display is
  arranged 44 px above the main one).
- “Desktop N” labels: text rows **7–30 px** from the top of the display (24 px pill), text baseline
  band 15–24.
- Label layout: text width + **27 px gap**, the group centred on the display. Measured pitch between
  labels: 90 px (`Desktop 3→4→5→6` at x 793/883/973/1063, group 793–1126, centre 959.5 on a 1920-wide
  display).
- The band **31–77 px** from the top is empty on both displays (wallpaper, no thumbnail): that is
  where the strip goes.

The strip is a centred `HStack` of chips at **34 px** from the top of the display — just under the
system's labels, inside the Spaces bar, above the thumbnails. Chip: colour dot + name, 12 pt; the
current Space is a white pill with dark text, exactly like the system's own current-Space pill.
Fullscreen Spaces are included (they are Spaces in the topology).

What this is **not**: pinned to each thumbnail. Thumbnail rectangles are not published, and they move
with the number of open windows (compare `/tmp/mc-open1.png`: two Spaces on the first display are laid
out as window groups, not as a clean 50/50 split). Guessing them would mean drawing names in the wrong
place on exactly the desktops the user cares about. The strip is ordered left→right like the Spaces
bar, so the mapping is unambiguous, and the current Space is highlighted twice (system pill + our chip).

Calibration knobs, no rebuild needed:
`defaults write app.altspace.AltSpace MissionControlOverlay.topInset -float 40` (default 34).
`MissionControlOverlay.enabled = false` (or `ALTSPACE_MC_OVERLAY=0`) turns everything off.

## 4. Proof

- `/tmp/mc-open1.png`, `/tmp/mc-open2.png` — Mission Control open on both displays **without** the
  overlay (baseline used for measurement). Shows the system's “Desktop N” row, the 96 px bar and the
  empty band the strip occupies.
- `/tmp/mc-strip.png` — the real SwiftUI strip (built from `Store` names/colours) rendered offscreen
  at 1× over a mock of the measured bar, to check legibility and contrast before compositing.
- `/tmp/mc-live-*.png` — the overlay over **live** Mission Control (see “Risks” for the caveat).

## 5. Risks / what is not proven

1. **Level acceptance.** If macOS ever refuses to composite an app window above the Mission Control
   shield, the strip simply will not be visible; nothing else breaks. Nothing in the app depends on it.
2. **App Exposé is excluded on purpose.** Shield without the Spaces bar = App Exposé, and hiding the
   strip there is deliberate (names belong to Spaces, not to one app's windows).
3. **Heuristic vertical anchor.** 34 px is calibrated on this macOS build. A future build that moves
   the Spaces bar would put the strip in the wrong band until `topInset` is recalibrated; the strip
   would still be legible, just lower.
4. **Duplicate row.** macOS draws “Desktop N” above our names. We do not cover it: matching the
   system's glass pill and text metrics to hide it would be a font-metric guess on a surface we don't
   own. The strip is a second, honest line.
5. **Space switching from the strip is not offered.** The panel is click-through so Mission Control
   keeps all its interactions; making chips clickable would mean a key window stealing focus from MC.
6. **No animation.** The strip appears with the first poll (≤120 ms) and disappears on the next one
   after MC closes. No fade: a non-key window animating over MC looked like flicker in testing terms,
   and a hard cut matches MC's own instant exit.
