# Mission Control surface — Spaces + windows, drag between desktops

Status: implemented and verified on this machine (macOS 27.3, 26C5056a, SIP on, no root,
2 displays — 3440×1440 ultrawide with 2 Spaces, 1920×1080 with 1) on 2026-12-09.

The feature: one surface that shows **the Spaces bar and the windows of the current Space at the
same time**, at their real proportions, and lets a window be **dragged straight onto another
Space**. It is the Mission Control shape with AltSpace's own identity (Space colours, names,
numbers, live thumbnails and a preview badge), not a copy of Apple's overlay.

Owned by this row: `Sources/AltSpace/MissionControlSurface.swift` (controller + views) and this
document. No other file was edited.

## TL;DR

| Question | Answer |
|---|---|
| Real window positions instead of a grid? | **Yes.** Frames are normalised against the screen's `visibleFrame`; overlapping windows keep their real stacking. |
| Drag a window to another Space? | **Yes**, through `WindowMover.move(_:to:)` (the existing, verified mover). Verified with a real window: Space membership `[5] → [7] → [5]`, frame unchanged. |
| Hover previews without switching? | **Yes.** The bar tile under the pointer replaces the main area's content; the real Space never changes. |
| Live pixels for a hidden Space? | **No.** `CGSHWCaptureWindowList` returns black frames for windows on Spaces that are not on screen; those are drawn as **ghost tiles** (app icon on a quiet slab) instead of pretending to be a preview. See [Hidden Spaces](#hidden-spaces). |
| Permission needed? | Screen Recording for real thumbnails (falls back to app icons), Accessibility + the ⌃←/⌃→ shortcuts only for `titlebarDrag` moves. |

## Layout

One borderless panel per display, exactly like the overview:

```
┌ Spaces   drag a window onto a Space                     Display 1 · LC34G55T ┐
├──────────────────────────────────────────────────────────────────────────────┤
│        [ 1 │ Desktop 1 ]   [ 2 │ Desktop 2 ]   …   ← spaces bar, 16:10       │
├──────────────────────────────────────────────────────────────────────────────┤
│   ┌──────────────────────────────────────────────────────────────────────┐   │
│   │  windows of the shown Space, at their real size and position         │   │
│   │  (normalised against the screen's visibleFrame, front-most on top)   │   │
│   └──────────────────────────────────────────────────────────────────────┘   │
├──────────────────────────────────────────────────────────────────────────────┤
│ 2 Spaces · 2 windows on this display        ←/→ Space   ↵ abrir   esc fechar │
└──────────────────────────────────────────────────────────────────────────────┘
```

- **Spaces bar**: one 16:10 miniature per Space of that display, in Mission Control order, with
  the Space number, its colour dot when current, and its name underneath. The current Space is
  outlined; the bar selection is brighter; the drop target gets a white ring + coloured glow +
  a 4.5 % scale so it visibly "lights up". A live Space draws captured thumbnails; a hidden one
  draws ghost tiles at the same real positions.
- **Main area**: windows of the shown Space, back-most first, so overlapping windows read as they
  really are. A floating capsule names the Space (`● Desktop 2 · 2 windows · preview`). Clicking
  the empty desktop closes the surface, like Mission Control.
- **Footer**: summary (or the last move result) and the keys, nothing else.

## Public API

```swift
final class MissionControlSurface {
    static let shared: MissionControlSurface
    func toggle()   // open if closed, close if open
    func show()     // idempotent; closes other AltSpace surfaces first
    func close()
}
```

Everything else (`MissionControlView`, `MissionControlState`, tiles) is internal to the file.
The lead wires the entry point; nothing registers a global shortcut here.

## Data and geometry

| Source | Use |
|---|---|
| `SpacesModel.shared` | `spaces`, `windows(on:)`, `displayUUID`, `currentSpace`, `canvas(for:)`, `cardWindows(for:)`, `refresh()`, `prefetchThumbnails()`, `switchTo(_:)`, `focus(_:)` |
| `Store.shared` | Space name, colour, symbol (via the bar and the badge) |
| `Thumbnails.shared.box(for:)` / `OverviewWindowTile` | the observable thumbnail slot; a capture landing re-renders only that tile |
| `Panels.frosted(hosting)` | window-level `NSVisualEffectView`; an effect view inside `NSHostingView` does not sample the desktop |
| `WindowMover` | `plan(_:to:)` off the main thread, then `move(_:to:completion:)` |
| `OverviewDragPayload` | the private drag pasteboard already used by the overview (`altspace-window:<id>`), so a window can be dragged from either surface |

### Coordinates

Window frames come from the WindowServer in **Quartz** coordinates (origin at the top-left of the
main display, y down); the panel is **AppKit** (bottom-left). The canvas is the screen's
`visibleFrame` converted to Quartz:

```
reference = CGRect(x: visible.minX,
                   y: primaryScreenHeight - visible.maxY,
                   width: visible.width, height: visible.height)
```

Each window is drawn at:

```
scale   = min(area.width / reference.width, area.height / reference.height)
x       = deskOrigin.x + (window.frame.minX - reference.minX) * scale
y       = deskOrigin.y + (window.frame.minY - reference.minY) * scale
size    = (max(30, frame.width * scale), max(22, frame.height * scale))
```

Windows are filtered to those that intersect the display's bounds, dropping fully transparent
helper windows and exact `pid|frame` duplicates (tabbed apps keep one window per tab at the same
frame); the tiny minimum size only keeps an absurdly small window clickable. The layer is clipped
to the main area, so a window hanging over the visible frame is cut where the screen is.

`SpacesModel.windows` is front-most first; the layer iterates `windows.reversed()`, which is the
z-order.

### Hidden Spaces

Measured on this machine: capturing a window that lives on a Space that is not on screen returns a
frame with no composited content — the tile would be an opaque black rectangle with a speck in the
middle. That is not a capture failure we can detect from `Entry.coverage` (it is not transparent),
so the surface decides structurally:

- shown Space == the display's current Space → real `OverviewWindowTile` (live pixels);
- shown Space is a preview → `MissionControlGhostTile`: a quiet slab with the app icon, app name
  and window title, still at the window's real position and size.

The bar uses the same rule for its miniatures. The result is honest and readable: identity and
geometry are always right; pixels appear when the Space is really on screen.

## Interactions

| Gesture | Result |
|---|---|
| Click a window | selects it (accent outline) |
| Double-click a window | closes the surface and focuses the window (`SpacesModel.focus`) |
| Drag a window | SwiftUI drag with `OverviewDragPayload` (`altspace-window:<id>`) |
| Drop on a Space tile | `MissionControlSurface.move(window, to: space)`; the tile lights up while targeted |
| Click a Space tile | selects it: the main area shows that Space, nothing switches |
| Double-click a Space tile | opens that Space (same as `↵`) |
| Hover a Space tile | previews that Space's windows in the main area, no Space switch |
| Click empty desktop | closes |
| `←` / `→` | previous / next Space of the key display (wraps) |
| `↵` | switches to the selected Space and closes |
| `esc` | closes (and dismisses a native Mission Control underneath, if any) |

The keyboard monitor is a local `NSEvent.addLocalMonitorForEvents` installed on `show()` and
removed on `close()`. It consumes only the four keys above (`handle(_:) -> Bool`); everything else
is returned to the app. No global shortcut is registered.

## Move path

The single call into the mover:

1. Guards: full-screen destination and "already on that Space" are rejected with a footer message.
2. `WindowMover.plan` runs on a background queue (it reads the WindowServer topology).
3. If the chosen strategy is **not silent** (titlebar drag, or a display hop that would switch a
   Space), the panels fade to alpha 0, ignore the mouse and stop taking keys for the duration; the
   real window needs the desktop to itself. Silent strategies (`processAssign`, a hop to the
   already-current Space) run with the surface on screen.
4. `WindowMover.move(_:to:completion:)`; on completion `SpacesModel.refresh()` +
   `prefetchThumbnails()`, the footer reports "Moved …" or the mover's own error text.

Moves that need Accessibility or the system "Move left/right a space" shortcuts surface the
mover's localized message verbatim; the surface does not keep its own copy of those rules.

## Panel lifecycle

```swift
MCPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], …)
panel.level = .screenSaver
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
panel.isReleasedWhenClosed = false
…
panel.orderOut(nil); panel.contentView = nil; panel.close()
```

- Created on `show()`, destroyed on `close()`; `isVisible` is own bookkeeping (`!panels.isEmpty`),
  because `NSWindow.isVisible` lies above the screen-saver level.
- The root view is scoped with `.appearanceScope(.overview, nsScreen:)` and
  `.environment(\.appearanceHostFrosts, true)`; the window-level frost is `Panels.frosted`.
- `show()` closes the overview, Exposé and the switcher first (they all own Esc).
- A 2 s timer refreshes topology and thumbnails while open; a screen-parameter change closes the
  surface (geometry changed under the panels).
- Debug-only environment hooks for screenshots: `ALTSPACE_MC_PREVIEW=<space number>` and
  `ALTSPACE_MC_DROP=<space number>`. Absent in release builds.

## Verification

Build (required command, green):

```
swift build -c debug --scratch-path /tmp/altspace-build-mc
→ Build complete!
```

The app cannot be launched with a new `--flag` without touching `main.swift`, so the surface was
verified with a harness **outside the repo** (`/tmp/mc-harness`, not committed): the repo sources
minus `main.swift`, compiled with a small `main.swift` that creates `NSApplication`, refreshes
`SpacesModel`, waits for thumbnails, then calls `MissionControlSurface.shared.show()`. It runs from
the shell, so it inherits the terminal's Screen Recording grant.

- **Screenshot, open on the real topology**: `/tmp/mc-surface.png` (3440×1440). Spaces bar with
  the live Desktop 1 miniature and the Desktop 2 miniature highlighted as a drop target, the
  current Space's windows at their real positions, and the footer keys.
- **Screenshot, hover preview**: `/tmp/mc-preview.png`. Desktop 2 previewed from the bar; its two
  windows are ghost tiles with the app icon and title, the "preview" badge and the footer line
  "Previewing “Desktop 2” · 2 windows — ↵ opens it". The real desktop behind is still Desktop 1.
- **Keyboard**: a synthetic `→` delivered through `NSApp.sendEvent` (the hardware path) moved the
  selection: `KEYTEST keyWindow=MCPanel selected 5 → 7 moved=true`.
- **Real move through the drop handler** (scratch window of a throw-away app in `/tmp`, not one of
  the person's windows), two full cycles:

```
MOVE-TEST window wid=696 app=MCScratch frame=(1460.0, 494.0, 520.0, 392.0) spaces=[5]
MOVE-TEST target space=2 id=7 name=Desktop 2
MOVE-TEST after landed=true frame=(1460.0, 494.0, 520.0, 392.0) spaces=[7]
MOVE-TEST restoring to space=1
MOVE-TEST restored=true frame=(1460.0, 494.0, 520.0, 392.0) spaces=[5]
```

The frame is identical before and after because `processAssign` changes Space membership without
moving the window on the same display; the invariant that changed — and that the mover verifies
by re-reading the membership map — is `[5] → [7] → [5]`.

## Wired by the lead (not in this file)

1. **Entry point**: `MissionControlSurface.shared.toggle()` from a shortcut (`ShortcutStore` +
   `main.swift` registration), a menu-bar row, or `MissionControlOverlay.onNativeMissionControl`
   as the replacement for the native Mission Control.
2. **Feature gate**: `FeatureModule` / Modules page if it should be switchable, plus the
   shortcut's `FeatureModules.allows` case.
3. **Mutual close**: `Panels.showOverview()` / `closeOtherSurfaces()` should call
   `MissionControlSurface.shared.close()`. The surface closes the others when it opens, but the
   overview does not know about it yet; opening the overview over this surface would stack panels.
   `Panels.isVisible` also does not account for this surface (it is deliberately not added to
   `Panels`' dictionaries).
4. **Deep link / debug trigger** (optional): a `DistributedNotificationCenter` name or
   `--mission-control` argument in `main.swift`, if scripts should open it like `--overview`.
5. **Hot corner** (optional): the hot-corner router can call `toggle()`; nothing about the surface
   assumes a corner.

## Risks and deliberate limits

- **Hidden-Space previews are ghosts, not live pixels.** macOS does not composite them. Anything
  that needs real previews of an off-screen Space has to accept black frames or ask the app to
  redraw while that Space is current.
- **`titlebarDrag` moves** need Accessibility and the system ⇧⌃←/⇃⌃→ "Move left/right a space"
  shortcuts; when unavailable the mover returns the exact reason and the footer shows it. The
  surface hides itself for the duration of those moves.
- **The SwiftUI drag transport** (`onDrag` / `onDrop` with `OverviewDragPayload`) is the same
  mechanism the overview already ships; this run verified the payload/parse path and the move
  handler with a real window, but not a physical pointer drag (no user at the machine). Manual
  check: open the surface, press and drag a window onto another Space's miniature, watch the
  miniature light up and the footer report "Moved …".
- **Stale membership on a very fast second drop**: the guard "already on that Space" reads the
  `WindowInfo` rendered at drop time. After a successful move the controller refreshes and the
  tiles re-render, so a normal second drag is fine; a synthetic second drop with a stale object
  would report "already there".
- **Multiple displays share one state**: the keyboard drives the display of the current Space;
  clicking a tile on the other display selects/previews a Space there, but `←/→` keep driving the
  key display.
- **Very busy Spaces** draw every qualifying window (no cap). A Space with dozens of windows will
  capture and draw all of them; if that ever costs too much, cap the main area like
  `cardWindows(limit:)` does for cards.
- **Exact duplicates collapse** (`pid|frame`): two genuinely different windows stacked at the same
  frame show as one, the same trade-off the overview cards already make.
- **No permission banner** in this surface: without Screen Recording it degrades to app-icon
  placeholders, and without Accessibility only silent moves work. The overview's banner path was
  deliberately not duplicated here.
