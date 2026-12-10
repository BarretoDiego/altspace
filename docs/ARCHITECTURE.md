# Architecture

This page is for contributors. It explains how AltSpace is put together and where to look before
changing something. For build and test commands see [CONTRIBUTING.md](../CONTRIBUTING.md).

- [Process model](#process-model)
- [Module map](#module-map)
- [Startup and shortcuts](#startup-and-shortcuts)
- [Reading Spaces and windows](#reading-spaces-and-windows)
- [Moving windows](#moving-windows)
- [Adding and removing Spaces](#adding-and-removing-spaces)
- [Surfaces and panels](#surfaces-and-panels)
- [Native takeover](#native-takeover)
- [Persistence](#persistence)
- [URL scheme and MCP](#url-scheme-and-mcp)
- [Threading](#threading)

## Process model

AltSpace is one SwiftPM executable (`Sources/AltSpace`), packaged by `build.sh` as an **accessory
app** (`LSUIElement`): a menu-bar item, no Dock icon, no main menu. Bundle id: `app.altspace.AltSpace`.

| Process | Started by | Lifetime | Purpose |
|---|---|---|---|
| **AltSpace** | the person, login item, `tools/install.sh` | until quit | everything: menu bar, shortcuts, surfaces, takeover |
| **Takeover watchdog** (`AltSpace --native-takeover-watchdog <pid>`) | the app, when it takes over native settings | until the app exits | restores the native Mission Control settings if the app dies without quitting cleanly |
| **Companion modes** (`--doctor`, `--*-selftest`, `--*-snapshots`) | a developer or CI | seconds | diagnostics and tests. They run beside the app and exit |
| **MCP server** (`node mcp/index.js`) | an MCP client | per client session | reads `state.json`, sends `altspace://` links. Never links to the Swift code |

**Single instance.** `SingleInstance` combines an `flock` on
`~/Library/Application Support/AltSpace/instance.lock` with a scan for another live process
running the same binary. A second launch tells the running instance to show Settings (distributed
notification) and exits 1. Companion modes are exempt. Every flag that exempts a process must be
handled in `main.swift` and exit, or it would start a second full app.

The app makes no network connections. Everything it reads and writes stays in the user's Library.

## Module map

Files are flat in `Sources/AltSpace/` (plus `Launchpad/` and `Settings/`). They group like this:

| Area | Files | Notes |
|---|---|---|
| App shell | `main.swift`, `SingleInstance`, `StatusItemController`, `Settings/*`, `SetupView`, `LoginItem`, `AppLanguage`, `HotkeyLog` | Lifecycle, menu bar, Settings window, first-run setup, language choice, support log |
| Feature switches | `FeatureModules` | One `FeatureModule` per feature. It decides which shortcuts register (`FeatureModules.allows(shortcutID:)`) |
| Permissions | `Permissions`, `PermissionAudit` | Live TCC state, competing apps, functional proofs, signing identity (ad-hoc vs stable) |
| WindowServer bridge | `CGS` | Private SkyLight calls: displays, Spaces, windows, switching, focusing, capture |
| Accessibility | `WindowAX`, `SwitcherAX`, `SpaceLifecycleAX` | AX reads and writes for the window modules, the switcher and Exposé, and Mission Control's Spaces bar |
| Input | `HotKeys` (event tap + `EventTapThread`), `CarbonHotKeys`, `Shortcuts` (`ShortcutStore`, `NativeKeys`, `DeadKeys`, `AppCommands`) | Global shortcuts and how they coexist with system keys |
| Model | `SpacesModel`, `Store`, `Thumbnails`, `TimeTracker` | Topology, per-Space metadata, window captures, time per Space |
| Spaces overview | `Panels`, `Overview*`, `SpaceCard`, `QuickSwitchView`, `NativeModeView` | Grid per display, the native-style strip layout, quick switch |
| Switcher | `SwitcherController`, `SwitcherCore`, `SwitcherSession`, `SwitcherModel`, `SwitcherViews` | ⌥Tab / ⌘Tab / ⌥` / find window |
| Exposé | `ExposeController`, `Expose+Model`, `ExposeLayout`, `ExposeView` | Front app, this Space, all windows |
| Mission Control | `MissionControlSurface` (+`Snap`, `Tiles`, `View`, `Snapshots`), `MissionControlOverlay` | The ⌃⌥M surface. Detection, replacement and the names strip for the native Mission Control |
| Launchpad | `Launchpad/*` | App catalog, grid, folders, `launchpad.json` |
| Space change animation | `SpaceTransition`, `TransitionOverlay`, `TransitionCapture`, `TransitionFrames`, `TransitionGeometry` | The filmstrip slide drawn over an instant switch |
| Moving windows and Spaces | `WindowMover`, `WindowLanding`, `WindowDragMotion`, `SpaceLifecycle` | Cross-Space moves, landing frames, adding and removing desktops |
| Window modules | `WindowModules`, `Snap*`, `DragShift*` | Rectangle-style Snap and Swift Shift-style Drag, with pause/import logic |
| Layouts and environments | `Layouts`, `DisplayLayoutKeeper`, `SpaceProfiles`, `Environment*` | Snapshots per monitor arrangement, profiles, environments with Space Lock |
| Native integration | `NativeTakeover`, `HotCorners`, `MissionControlOverlay` | Taking system triggers over and giving them back |
| Appearance | `Appearance*`, `Design`, `GlassTexture`, `Icons`, `AltSpaceSurfaces` | Theme model, resolution per surface and screen, design tokens |
| Automation | `CommandRouter` | `altspace://` links |

`main.swift` is the integration point. Most modules expose a small API (`show()`, `toggle()`,
`onOpenSettings`, `onChange`) and `main.swift` wires them.

## Startup and shortcuts

`applicationDidFinishLaunching` (in order): accessory policy → signal handlers (SIGTERM/INT/HUP go
through `NSApp.terminate`, so the native settings are restored) → `NativeTakeover.reconcileOnLaunch()`
→ status item, `CommandRouter.install()`, window modules → `registerHotKeys()` → Setup window if a
permission is missing → `AccessibilityWatch` → time tracker, Mission Control detector, layout keeper,
`health.json` every 10 s.

**Shortcut registration** (`registerHotKeys`) rebuilds everything from `ShortcutStore` whenever a
shortcut, a module or the Accessibility grant changes:

- **Carbon hot keys** (`CarbonHotKeys`) need no permission. They are used for combinations the
  system does not own (⌃⌥1, ⌃⌥⇧2, ⌃⌥O, ⌃⌥W, …). Autorepeat is filtered. Combinations another app
  registered first are refused by macOS and reported in Settings and the menu.
- **Event-tap bindings** (`HotKeys`, `requiresTap`) are for system-owned keys (⌥Tab, ⌘Tab, ⌃↑, ⌃↓,
  ⌃Space, the Mission Control and Launchpad keys). They need Accessibility. A binding on ⌃↑/⌃↓ also
  gets a **Carbon twin**, because with Secure Event Input on the tap sees no keyDown.
  `HotKeys.firedRecently` makes one press fire once.
- **Snap bindings** register first. Where one collides with an AltSpace default, Snap wins and the
  AltSpace shortcut is skipped (`SnapModule.overriddenAltSpaceShortcutIDs`).
- **`NativeKeys.mayClaim`** leaves a key to macOS while the system's own symbolic hot key for it is
  still enabled. **`DeadKeys`** leaves default ⌥ shortcuts on accent keys to typing.

Hold gestures (⌃⌥Tab overview, ⌥Tab/⌘Tab switcher) commit when the modifier is released.
`HoldWatch` / `SwitcherHold` watch `flagsChanged` and poll the real modifier state, so a release that
happens before the main thread starts the session still commits.

## Reading Spaces and windows

All WindowServer access goes through `CGS.shared`. It resolves private SkyLight symbols with `dlsym`
on one connection (`SLSMainConnectionID`).

| Need | Call |
|---|---|
| Displays and their Spaces, in Mission Control order | `CGSCopyManagedDisplaySpaces` |
| Current Space of a display | `CGSManagedDisplayGetCurrentSpace` |
| Switch instantly (no slide) | `SLSManagedDisplaySetCurrentSpace` |
| Windows per Space | `CGSCopyWindowsWithOptionsAndTags`, one query per Space, inverted into a window → Spaces map. `CGSCopySpacesForWindows` returns nothing on macOS 27. |
| Front a process on one Space | `_SLPSSetFrontProcessWithOptions` with `GetProcessForPID`, `SLSSpaceSetFrontPSN` |
| Window capture | `CGSHWCaptureWindowList`. Needs Screen Recording |
| Lock-screen check | `CGSSessionScreenIsLocked` |

Identity: `SpaceRef.number` is the global 1-based number across displays (what shortcuts and links
use). `SpaceRef.key` is the WindowServer's persistent Space uuid, which survives reordering, removal
of other Spaces and logout. It is what `Store` keys metadata on. Older positional keys
(`display#n`) are migrated.

`SpacesModel` is the observable snapshot every surface reads. It polls only while a surface is open,
keeps a per-display history for "back", and mirrors the state to `state.json` for the MCP server and
scripts.

`Thumbnails` captures only windows that are on screen right now (each display's current Space).
The WindowServer returns black frames for windows on hidden Spaces, so those are never cached.
Surfaces draw a "ghost tile" (app icon, title, real geometry) instead.

**AX for windows on other Spaces.** `kAXWindows` lists only windows on visible Spaces.
`SwitcherAX` reaches the others by building `_AXUIElementCreateWithRemoteToken` tokens for the
app's pid and walking element ids until `_AXUIElementGetWindow` matches the window id. The walk is
capped at 300 ms and the result cached, the technique AltTab documents. That is how the switcher
and Exposé can close or minimize windows on desktops that are not on screen.

## Moving windows

macOS 27 refuses the old per-window move call (`SLSMoveWindowsToManagedSpace` returns
`0xB0000000`). The investigation is in [MOVE-WINDOWS.md](MOVE-WINDOWS.md). `WindowMover.plan(…)`
picks one of three strategies per move:

1. **`processAssign`**: `SLSProcessAssignToSpace` when the app has exactly one normal window (or
   the caller asked to move the whole app). Instant, no animation, no Space switch.
2. **`displayHop`**: the destination is on another display. The window is moved there with AX
   (`kAXPosition`), landing on that display's current Space. If the destination isn't current
   there, that display is switched for the move and switched back.
3. **`titlebarDrag`**: same display, app with several windows. A real title-bar drag while posting
   ⌃←/⌃→ (the system *Move left/right a space* shortcuts). Input is shielded meanwhile, and a window
   not on top is refused rather than grabbed blind. Needs Accessibility and those shortcuts enabled.

Every move is verified by re-reading the window → Spaces map, and `.timeout` is reported when the
window doesn't show up. Synthetic events carry a tag in `eventSourceUserData`
(`WindowMover.isSynthetic`) so AltSpace's own taps ignore them. Automatic callers (layout restore,
environments) request **silent** moves only: no cursor takeover, no visible Space flips.

`WindowLanding` is the pure planner for *where* a moved window lands on its new desktop. It snaps
to a half or quarter when dropped near an edge of a miniature, otherwise keeps relative position
(scaled across displays), avoids heavily covered spots, and doesn't nudge a window that is already
in place. `--overview-selftest` covers it.

## Adding and removing Spaces

`CGSSpaceCreate` no longer creates Spaces. `SpaceLifecycle` drives the native Mission Control's
Spaces bar through Accessibility instead (`SpaceLifecycleAX`). It opens Mission Control under an
AltSpace cover, presses the bar's *Add Desktop* button or a desktop's `AXRemoveDesktop` action, and
verifies the result against `CGS.displays()`. On macOS 26/27 that tree belongs to the
`WindowManager` process (`com.apple.WindowManager`), before that to the Dock. Elements are matched by
identifier and role, never by child index or position. macOS allows at most 16 Spaces per display.

## Surfaces and panels

Every AltSpace surface is a borderless, non-activating `NSPanel`, one per display where it applies:

| Surface | Owner | Level | Notes |
|---|---|---|---|
| Spaces overview | `Panels` | screen-saver | One panel per display. Optional "native mode" layout (`NativeModeView`, default `Overview.nativeMode`) |
| Quick switch · Setup | `Panels` | pop-up menu · floating | Setup is an ordinary window without the theme |
| Window/app switcher | `SwitcherController` | pop-up menu | Never becomes key: it reads keys through its own tap, so the previous app keeps focus until commit |
| Exposé | `ExposeController` | screen-saver + 1 | Three modes (`ExposeMode`) |
| Mission Control surface | `MissionControlSurface` | screen-saver | Module off by default |
| Launchpad | `LaunchpadSurface` | 500 | Below the drag image (1000). A panel at the drag image's level never receives drops |
| Names strip over native Mission Control | `MissionControlOverlay` | screen-saver + 2 | Click-through, never key |
| Space change filmstrip | `TransitionOverlay` | screen-saver + 3 | Created per transition, animated by one `CABasicAnimation` on the render server |
| Snap footprint | `SnapFootprint` | floating | Shows where a window will land |

Rules every surface follows: create on show and destroy on close (`isReleasedWhenClosed = false`,
`orderOut`, `contentView = nil`, `close()`). Track visibility in your own state, because
`NSWindow.isVisible` lies above the screen-saver level. Frost comes from a window-level
`NSVisualEffectView` (`Panels.frosted`), since an effect view inside `NSHostingView` doesn't sample
the desktop. Only one full-screen surface at a time: opening one calls
`Panels.closeOtherSurfaces(keeping:)`. Panels that take the keyboard remember the previous front app
and give focus back on cancel.

Appearance is resolved per surface and per screen (`AppearanceStore`, `.appearanceScope`) from
`appearance.json`, honouring Reduce Motion and Reduce Transparency.

## Native takeover

`NativeTakeover` owns the system settings AltSpace switches off while it replaces Mission Control.
There is exactly **one master switch**, `native.takeOver` (the *Disable native Mission Control*
module). Four areas each decide whether macOS's own trigger is turned off:

| Area (default) | What changes while the consuming module is on |
|---|---|
| `hotCorners` (on) | `com.apple.dock` `wvous-*-corner` values 2 (Mission Control) and 3 (Application windows) → 0. `HotCorners` then watches the pointer and opens AltSpace's overview or Exposé. Other corner actions are never touched. |
| `keyboardShortcuts` (on) | `com.apple.symbolichotkeys` 32 (⌃↑) and 33 (⌃↓) disabled. 34/35 (the ⇧ variants) stay with macOS. |
| `windowTiling` (on) | macOS edge tiling (`com.apple.WindowManager`) while Snap is on. `enterMissionControlByTopWindowDrag` while the overview is on. |
| `gestures` (off) | Mission Control / App Exposé trackpad and mouse gestures. Off by default, since nothing in AltSpace answers a swipe. What the gesture opens is replaced anyway. |

Independently of the areas, while the master is on `MissionControlOverlay` watches
`CGWindowListCopyWindowInfo` every 120 ms (no permission needed). A screen-sized `WindowManager`
surface at level 19 plus the Spaces bar at level 14 means native Mission Control is open. The level
19 shield alone means App Exposé. AltSpace dismisses it with a tagged synthetic Escape and opens its
own surface.

"Exactly as it was" relies on three records:

- the **snapshot**, `native-takeover.json`, holds every key changed with its original and written
  values;
- the **ledger**, in AltSpace's defaults, is written *before* each system write, so a lost snapshot
  still knows what to give back;
- **kept by user** marks a key the person changed back while AltSpace owned it. It is theirs until
  they turn the area on again.

Restore writes only keys that still hold AltSpace's value. Safety nets: `restore()` on quit and on
SIGTERM/SIGINT/SIGHUP, the watchdog process, and `reconcileOnLaunch()`. All engine runs hold an
exclusive lock on `native-takeover.lock`. Show Desktop, Launchpad and the Space-switching shortcuts
are never touched. `--takeover-selftest` exercises the engine against in-memory preferences.

## Persistence

Everything lives in `~/Library/Application Support/AltSpace/` (written atomically) and the
`app.altspace.AltSpace` defaults domain.

| File | Owner | Contents |
|---|---|---|
| `spaces.json` | `Store` | Name, SF Symbol, colour, note and palette slot per Space, keyed by Space uuid |
| `state.json` | `SpacesModel` | Read-only mirror for the MCP server and scripts: displays, Spaces, windows (pid, app, title), current Space |
| `health.json` | `main.swift` | What the running app itself sees: Accessibility, event tap, Carbon hot keys, Screen Recording, signing. Every 10 s |
| `shortcuts.json` | `ShortcutStore` | Shortcut assignments (titles and groups come from code) |
| `snap-settings.json`, `snap-shortcuts.json`, `snap-presets.json`, `drag-settings.json` | window modules | Snap and Drag configuration |
| `appearance.json` | `AppearanceStore` | Theme |
| `launchpad.json` | Launchpad | Order, folders, hidden apps |
| `profiles.json` | `SpaceProfiles` | Saved Space profiles |
| `usage.json` | `TimeTracker` | Seconds per Space, lifetime and per local day |
| `layouts/`, `environments/<id>.json` | `Layouts`, `DisplayLayoutKeeper`, environments | Window snapshots per monitor arrangement, environments |
| `native-takeover.json`, `native-takeover.lock`, `instance.lock` | `NativeTakeover`, `SingleInstance` | Takeover snapshot and locks |

Defaults keys of note: `modules.<module>.enabled`, `native.takeOver` and `native.takeOver.<area>`,
`commands.token`, `app.language` (plus `AppleLanguages`), `MissionControlOverlay.enabled`,
`Overview.nativeMode`, `layout.restoreOnLaunch`, `layout.restoreOnDisplayChange`,
`space.animateSwitch`, `log.verbose`.

Logs: `~/Library/Logs/AltSpace/hotkeys.log` (mode 0600, rotated at 512 KB, written on a background
queue so tap callbacks never wait on disk).

## URL scheme and MCP

`CommandRouter` registers for `kAEGetURL` and routes `altspace://<command>/<argument>?<query>` on the
main thread after a `SpacesModel.refresh()`. Unknown or malformed links are ignored. The command
list is in [MCP.md](MCP.md#url-scheme).

Any web page can fire a custom URL, so links that destroy or overwrite data
(`space/remove/<n>?force=1`, `environment/save|update/…`, `save-layout`) run only with
`token=<per-install token>` (defaults key `commands.token`, readable by local tools) or after an
on-screen confirmation whose default button is *Don't Allow*. `open-url` accepts only http(s).

The MCP server (`mcp/`) is a separate Node process. It reads `state.json`, sends commands with
`open -g "altspace://…"` (the `-g` keeps the caller in front), and confirms Space changes by polling
`state.json`. See [MCP.md](MCP.md).

## Threading

- **Main thread:** AppKit, SwiftUI, the models (`@Published`), Carbon hot-key callbacks, URL
  routing.
- **`EventTapThread`:** one dedicated thread with its own run loop for every event tap (shortcuts,
  switcher, Drag). A tap on the main run loop would make the whole system's input wait on the main
  thread. Callbacks read lock-protected state, decide pass or swallow, and dispatch the work to
  main.
- **Serial queues** (`app.altspace.<area>`) for blocking work: AX into other apps
  (`switcher.ax`, `expose.ax`, `overview.arrange`), window moves (`windowmover`), captures (`thumbs`,
  `thumbs.live`, `transition.capture`), Space lifecycle, environments, time tracking, and the log
  writer. AX calls use short messaging timeouts so a hung app costs only its own timeout.
- Swift concurrency is not used beyond `MainActor.assumeIsolated` in the offscreen renderers. The
  package builds in Swift 5 language mode.
