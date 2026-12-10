# Moving a window to another Space

On macOS 27, with SIP on and without root, the WindowServer allows exactly **one** programmatic
cross-Space move: `SLSProcessAssignToSpace`, which moves a whole **process**. A single window of a
multi-window app can only be moved the way a person does it: by dragging its title bar while
switching Spaces. Everything lives in `Sources/AltSpace/WindowMover.swift`.

## What was tried

Measured on macOS 27.3 (Apple Silicon, SIP on, two displays with *Displays have separate Spaces*
on). Each attempt picked a throwaway window, tried the move, re-read the window's Space membership
from an inverted `CGSCopyWindowsWithOptionsAndTags` map, then put the window and the active Space
back. (`CGSCopySpacesForWindows` returns nothing on this macOS.)

| Variant | Return | Moved? | Why |
|---|---|---|---|
| `SLSMoveWindowsToManagedSpace` (and its alias `CGSMoveWindowsToManagedSpace`) | `0xB0000000` | no | Refused inside the WindowServer, whatever the arguments. Making the destination Space active first doesn't help. |
| `SLSSetWindowListWorkspace` / `CGSSetWindowListWorkspace` | `1006` (`kCGErrorNotImplemented`) | no | Still exported, but a stub. Its last argument is a compat id, not a Space id. |
| `SLSSpaceSetCompatID` + `SLSSetWindowListWorkspace` (the macOS 15 workaround used by other tools) | error / `1006` | no | The compat-id namespace is gone. |
| `CGSSpaceCreate`, then move into the new Space | `0`, no Space id | no | No Space appears in `CGSCopyManagedDisplaySpaces`. Creating Spaces programmatically is gone too (see [ARCHITECTURE.md](ARCHITECTURE.md#adding-and-removing-spaces)). |
| `SLPSPostEventRecordTo` with a "drag to Space" event record | `1000` (`kCGErrorFailure`) | no | The owning process no longer accepts a synthetic move-drag record from another process. |
| `SLSBridgedMoveWindowsToManagedSpaceOperation` | — | no | The class exists, but its dispatcher is a static C++ symbol that isn't exported, so it is unreachable. |
| `CGSAddWindowsToSpaces` / `CGSRemoveWindowsFromSpaces`, the `SLS` equivalents, `CGSSpaceAddWindowsAndRemoveFromSpaces` | `void` | no | Silent no-ops. |
| **`SLSProcessAssignToSpace(cid, pid, sid)`** | **`0`** | **yes** | Moves every window of the process. Works on the same display and across displays. The active Space is untouched and nothing is persisted. |

Notes:

- `0xB0000000` is not a `kCGError` value. It is stable across every move-API shape tried and reads
  as a SkyLight "not allowed here".
- `CGSGetWindowWorkspace` returns `0` for every window: the whole "workspace" generation of the
  API is vestigial.
- A `dlsym` sweep over about 60 plausible per-window names (`SLSSetWindowSpace`,
  `SLSMoveWindowToSpace`, …) found no hidden entry point.

## What `WindowMover` does

`WindowMover.plan(_:to:)` picks a strategy per move, and `move(_:to:completion:)` runs it on the
mover's own serial queue:

1. **`processAssign`.** `SLSProcessAssignToSpace` when the app has exactly one normal window, so
   moving the process is the same as moving the window. It is also used when the caller explicitly
   asks to move the whole app. Instant: no animation, no focus change, no Space switch.
2. **`displayHop`.** The destination is on another display. The window is moved there with
   Accessibility (`kAXPosition`), which lands it on that display's current Space. If the
   destination isn't the current Space there, that display is switched to it for the move and
   switched back. Per window, no drag.
3. **`titlebarDrag`.** Same display, app with several windows. AltSpace presses the left button on
   the window's title bar and posts ⌃←/⌃→ (the system *Move left/right a space* shortcuts) once per
   Space to cross, so macOS carries the window along in one continuous slide. While it runs, the
   person's mouse and keyboard are held off and the pointer is hidden. A window that isn't on top
   at the grab point is refused instead of grabbed blind. A grab the window didn't follow is retried
   once. The carry ends on the destination Space with the window focused.

Every move is **verified** by re-reading the membership map. The mover never reports success
without that proof, and returns `.timeout` when the window doesn't show up on the destination in
time. The cursor is always restored. For strategies that don't carry, the front app and the active
Spaces are restored too.

Requirements and refusals:

- `titlebarDrag` and `displayHop` need **Accessibility**. `titlebarDrag` also needs the system
  shortcuts *Move left a space* / *Move right a space* (System Settings › Keyboard › Keyboard
  Shortcuts › Mission Control) to be enabled. Missing either returns an error whose message says
  which.
- Nothing synthetic reaches a **locked session**, so moves that need input are refused while the
  screen is locked.
- Every synthetic event is tagged in `eventSourceUserData`, so AltSpace's own shortcut taps ignore
  it (`WindowMover.isSynthetic`).
- **Silent mode.** Automatic callers (layout restore at launch, display changes, environments)
  allow only `processAssign` and a `displayHop` onto an already visible Space. They never take over
  the cursor or flip Spaces while the person is working. A window that would need more is queued
  and placed when the person reaches that Space.

Surfaces that start a non-silent move (the overview, Exposé, the Mission Control surface) step aside
for its duration. The real window needs the desktop to itself.

After the move, `WindowLanding` decides the window's frame on the new desktop (see
[ARCHITECTURE.md](ARCHITECTURE.md#moving-windows)).

## Consequences

- Placing several windows of the **same app** on different Spaces at once (for example a layout
  restore) can't be done silently. Each window needs a title-bar drag, or the app is placed as a
  whole.
- Don't build on "create a Space" or compat ids. Both are dead on macOS 27.
- If a future macOS restores per-window moves, only the `processAssign` fast path in `WindowMover`
  needs to change.
