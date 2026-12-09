# Moving a window to another Space (macOS 27.3, SIP on, no root)

Status: **solved, with one caveat.** The WindowServer still allows exactly one programmatic move:
`SLSProcessAssignToSpace`, which is process-wide. Per-window moves are only possible through a real
titlebar drag. Both paths live in `Sources/AltSpace/WindowMover.swift`.

Machine: macOS 27.3 (build 26C5056a), arm64, SIP enabled, two displays
(`F5EE2458-…` with Spaces 5/37, `9F84F0C1-…` with 13/23/24/25), `Displays have separate Spaces` on.

## What was tried

Six required attempts plus the extra entry points found while probing. Every run snapshotted the
topology, picked one throwaway window (a TextEdit document), tried the move, then re-read the
per-window Space membership from an inverted `CGSCopyWindowsWithOptionsAndTags` map
(`CGSCopySpacesForWindows` returns nothing on this macOS) and put the window and the active Space
back. Raw logs: `_research/move-spike/logs/`.

| # | Variant | Return | Moved? | Why |
|---|---|---|---|---|
| a | `SLSMoveWindowsToManagedSpace`, window fronted in its Space | `-1342177280` (`0xB0000000`) | no | Gate is inside the WindowServer; not an argument problem. `CGSMoveWindowsToManagedSpace` is an alias and returns the same. |
| b | Same, destination Space made active first | `-1342177280` | no | Same gate. Making the destination visible does not change the verdict. |
| c1 | `SLSSetWindowListWorkspace(cid, *wid, 1, sid)` | `1006` | no | `kCGErrorNotImplemented`: the call still exists but is a stub, and its last argument is a *compat id*, not a Space id. |
| c2 | `SLSSetWindowListWorkspace(cid, CFArray, 1, sid)` | `1006` | no | Same stub; argument shape makes no difference. |
| c3 | `CGSSetWindowListWorkspace` | `1006` | no | Alias of the same stub. |
| d | `CGSSpaceCreate(cid, 0, nil)` then move into it | `0` (no Space id) | no | Returns 0 and no Space appears in `CGSCopyManagedDisplaySpaces`. Creating Spaces programmatically is gone. |
| e | `SLPSPostEventRecordTo` with the "drag to Space" event record after `_SLPSSetFrontProcessWithOptions` | `1000` | no | `kCGErrorFailure`. The owning process no longer accepts a synthetic move-drag record from another process. |
| f | `SLSSpaceSetCompatID` + `SLSSetWindowListWorkspace` (yabai's macOS ≥ 15 workaround) | `1116467` / `1006` | no | The compat-id namespace is gone: tagging the Space fails, so the workspace write has nothing to bind to. |
| g | `SLSBridgedMoveWindowsToManagedSpaceOperation` (`initWithWindows:spaceID:`) | n/a | no | The class is registered, but the dispatcher `SLSPerformAsynchronousBridgedWindowManagementOperation` is a *static C++* symbol and is not in SkyLight's export trie, so `dlsym` cannot reach it; the class is not an `NSObject` root either (`+alloc` unrecognised). |
| h | **`SLSProcessAssignToSpace(cid, pid, sid)`** | **`0`** | **yes** | **The only working door.** Also works across displays. Active Space untouched. |
| h2 | `SLSProcessAssignToSpace` to a Space on the *other* display | `0` | yes | Cross-display works too (5 → 13 → 5, verified). |
| j | `CGSSpaceAddWindowsAndRemoveFromSpaces(cid, sid, [wid], 0)` | `void` | no | Returns nothing and changes nothing. |
| k | `CGSAddWindowsToSpaces` + `CGSRemoveWindowsFromSpaces` | `void` | no | Same: silent no-ops. |
| l | `SLSAddWindowsToSpaces` + `SLSRemoveWindowsFromSpaces` | `void` | no | Same. |
| f* | Mission Control + drag onto a Space thumbnail | not run | — | The session was **locked** while the UI variants were due (`CGSSessionScreenIsLocked=Yes`, `SecurityAgent`/`loginwindow` at layer 1000). Synthetic mouse events cannot reach a locked session, so this is the one variant without a verdict. The same applies to the titlebar-drag fallback. |

Notes:
* `0xB0000000` is not a `kCGError*` value; it reads as a SkyLight-specific "not privileged here"
  code. It is stable across all move-API shapes tried.
* `CGSGetWindowWorkspace` returns `0` for every window, and `SLSGetSpaceManagementMode` gives no
  error, confirming the whole "workspace" generation of the API is vestigial.
* The brute-force `dlsym` sweep over ~60 plausible per-window names
  (`SLSSetWindowSpace`, `SLSMoveWindowToSpace`, `SLSAssignWindowToSpace`, …) found no hidden
  entry point.

## What `WindowMover` does

```swift
enum WindowMover {
    enum MoveError: Error { case notPermitted, notSupported, windowGone, unknown(Int32) }

    static func move(_ windowID: CGWindowID, to spaceID: CGSSpaceID,
                     displayUUID: String) -> Result<Void, MoveError>
    static func move(_ window: WindowInfo, to space: SpaceRef) -> Result<Void, MoveError>  // for the panels
    static func spaces(of windowID: CGWindowID) -> [CGSSpaceID]                            // verification helper
    static func canMoveWithoutCollateral(_ windowID: CGWindowID) -> Bool
}
```

Thread-safe (one internal queue; no AppKit, so no main-thread requirement), verifies every move by
re-reading the membership map, and never reports success without that proof.

1. **Fast path — `SLSProcessAssignToSpace`.** Used only when the target app has exactly **one placed
   window**, so process-wide assignment is indistinguishable from a window move. Instant, no
   animation, no focus change, no Space switch, and nothing persisted (`com.apple.spaces` gained no
   `app-bindings` entry during the spike).
2. **Fallback — real titlebar drag.** For apps with several windows the only per-window mechanism
   left is what a human does: front the window, press the left button on its titlebar, press ⌃←/⌃→
   once per adjacent Space, release. The mover refuses (`.notSupported`) instead of grabbing by
   blind coordinates if a hit-test at the grab point does not return the target window, and refuses
   (`.notPermitted`) when Accessibility is missing or the session is locked. It restores the cursor
   and the active Space afterwards.
   **Not validated on this machine** for the reason above; it is guarded so that, unvalidated, it can
   only fail, never move the wrong window. The gate itself was verified: with two TextEdit windows
   the mover returned `.notPermitted` and the window stayed put (`logs/verify-multiwindow.log`).

## Recommendation

* Use `WindowMover.move(...)` everywhere `CGS.move(windowID:to:)` is used today (`⌃⌥⇧number`,
  "trazer janela para cá", layout restore, app rules). Drop the old call: it is a guaranteed
  `0xB0000000`.
* Treat the multi-window case as "best effort with an animation". If a layout restore has to place
  several windows of the same app on different Spaces, the fast path cannot do it; either accept the
  drag path once per window, or use `SLSProcessAssignToSpace` on a per-app basis and place the app,
  not each window.
* Do not build on "create a Space" or "compat id": both are dead on this macOS.
* If a future macOS restores per-window moves, only `perform`'s fast path needs to change.

## Reproducing

```bash
cd _research/move-spike
swift probe-symbols.swift                 # what SkyLight still exports
swift dump.swift                          # displays, Spaces, windows, membership
swift move.swift a|b|c1|c2|c3|d|e|f|g|h|h2|j|k|l TextEdit    # one variant per run, self-restoring
swift mission-control.swift throw TextEdit # UI fallback (needs an unlocked session)
./verify-window-mover.sh TextEdit          # builds Sources/AltSpace + a CLI and moves a real window
```

`move.swift` always restores the window and the active Space, even on failure, and refuses to touch
T3 Code/opencode/AltSpace windows.
