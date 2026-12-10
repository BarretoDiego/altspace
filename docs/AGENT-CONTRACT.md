# Agent contract — AltSpace

Read this before touching anything.

## What this is

AltSpace is a macOS menu-bar app (Swift 5 mode, SwiftPM, SwiftUI + AppKit) that merges
Spacepal (macOS Spaces: names, overview, instant switching) with AltTab (window switcher).
It talks to the WindowServer through private SkyLight functions — see `Sources/AltSpace/CGS.swift`.

- Repo: `~/Developer/spacepal-clone`
- Build: `./build.sh release` → produces `build/AltSpace.app`
- Quick build while iterating: `swift build -c debug`
- Diagnostics: `build/AltSpace.app/Contents/MacOS/AltSpace --doctor`
  prints accessibility, screen recording, space/window counts, hotkey counts, API results.
- Dev hooks: `--overview`, `--switcher`, `--quick`, `--selftest`, `--doctor`.
- Screenshots: run the binary **from a shell** (`build/AltSpace.app/Contents/MacOS/AltSpace --overview &`)
  so it inherits the terminal's Screen Recording, then `screencapture -x -o /tmp/shot.png`.
- There is no CI. A change is done when it builds, runs, and you looked at it.

## Non-negotiables

1. **No new dependencies.** No SPM packages, no npm packages except what `mcp/` already has.
2. **No network calls** from the app. This is a local-first tool.
3. **Licensing.** AltSpace is GPL-3.0-or-later with a §7(b) attribution term (`LICENSE`, `NOTICE`).
   Never decompile or use Spacepal's binary, assets, icons or wording (proprietary). Third-party code may
   be copied only from GPL-3.0-compatible licenses (GPL-3.0, MIT, BSD, Apache-2.0), keeping the original
   copyright notice in the file and adding a row to `CREDITS.md`; otherwise read for behavior only.
4. **Keep the build green.** If you leave it broken, your work is rejected.
5. **Only touch the files you own** (list below). Another agent is editing the rest *right now*.
6. You may launch the app for screenshots. Kill only processes you started, and never
   `pkill -f AltSpace` — that kills other agents' runs.
7. If you switch the user's Space to test something, switch it back.
8. Do not `git commit`, `git checkout`, `git reset`. Leave the tree dirty; the lead integrates.

## File ownership

| Area | Files | Owner |
|---|---|---|
| Core WindowServer bridge | `Sources/AltSpace/CGS.swift` | lead |
| Shortcuts | `HotKeys.swift`, `CarbonHotKeys.swift` | lead |
| Panels / window plumbing | `Panels.swift` | lead |
| App lifecycle, menu bar | `main.swift` | lead |
| State | `SpacesModel.swift`, `Store.swift`, `Permissions.swift` | lead |
| Thumbnails | `Thumbnails.swift` | lead |
| **Design system + overview + cards + quick switch** | `Design.swift`, `SpaceCard.swift`, `OverviewView.swift`, `QuickSwitchView.swift`, `SetupView.swift` | UI agent |
| **Window switcher** | `WindowSwitcherView.swift`, `SwitcherSession.swift` (new) | switcher agent |
| **Window mover / layout** | `WindowMover.swift` (new), `Layouts.swift` (new), `AppRules.swift` (new) | organization agent |
| **AI agent sessions** | `AgentSessions.swift` (new) | sessions agent |
| **MCP server** | `mcp/**` (own folder, own package.json) | mcp agent |
| **Tests and QA** | `Tests/**`, `scripts/**`, `docs/QA.md` | qa agent |
| **Parity research** | `docs/PARITY.md` | research agent |
| Docs | `README.md`, `ROADMAP.md`, `docs/AGENT-CONTRACT.md` | lead |

To wire a new capability into the menu or a panel, expose a small API and say so in your
report; the lead wires it in `main.swift` / `Panels.swift`.

## API inventory (what already exists — do not reimplement)

```swift
// CGS.shared — WindowServer bridge
displays() -> [DisplaySpaces]            // uuid, name, currentSpaceID, spaceIDs
spaces() -> [SpaceRef]                   // id, index (global 1-based), displayUUID, displayName, isFullscreen
currentSpaceID(on displayUUID: String) -> CGSSpaceID?
switchTo(spaceID:on:) -> Int32           // 0 = ok, instantaneous, no animation
windowSpaceMap(spaceIDs:) -> [CGWindowID: [CGSSpaceID]]
windows(spaceMap:) -> [WindowInfo]       // id, pid, app, title, frame (global Quartz coords), spaceIDs
focus(window:spaces:) -> Bool            // switches Space + raises window (PSN-based)
move(windowID:to:) -> Int32              // SLSMoveWindowsToManagedSpace — returns 0xB0000000 today
frontWindow() -> WindowInfo?
captureLegacy(windowID:) -> CGImage?     // CGSHWCaptureWindowList; needs Screen Recording
```

```swift
// SpacesModel.shared — observable state
displays, spaces, windows, filter, selection (all @Published)
currentSpace: SpaceRef?
windows(on space: SpaceRef) -> [WindowInfo]
visibleSpaces: [SpaceRef]                // filtered by `filter`
filteredWindows() -> [WindowInfo]
refresh()
switchTo(_ space: SpaceRef), switchTo(number: Int)
focus(_ window: WindowInfo)
moveFrontWindow(to space: SpaceRef) -> Bool
cardWindows(for space: SpaceRef, limit: Int = 4) -> [WindowInfo]
prefetchThumbnails(maxPixels: CGFloat = 900)
```

```swift
// Store.shared — per-Space metadata, persisted to ~/Library/Application Support/AltSpace/spaces.json
meta(for:) -> SpaceMeta { name, symbol, color, note }
name(for:) -> String          // falls back to "Desktop N"
color(for:) -> Color          // palette by number
symbol(for:) -> String        // SF Symbol
rename(_:to:), setColor(_:hex:), setSymbol(_:symbol:)
```

```swift
// Panels.shared
toggleOverview(), toggleQuickSwitch(), toggleSwitcher(), showSetup(), closeAll()
isVisible: Bool
```

```swift
// Thumbnails.shared — ObservableObject, uses CGS.captureLegacy
image(for id: CGWindowID) -> CGImage?
refresh(_ ids: [CGWindowID], maxPixels: CGFloat, completion: @escaping () -> Void)
```

```swift
// Permissions.shared — ObservableObject
accessibility, screenRecording, conflicts: [NSRunningApplication]
requestAccessibility(), requestScreenRecording(), quitConflicts(), startPolling()
```

Shortcuts that exist today: `⌃⌥1…0` jump, `⌃⌥⇧1…0` send front window, `⌃⌥O` overview,
`⌃⌥F` window switcher, `⌥Tab` overview (event tap), `⌃Space` quick switch (event tap).

## Reporting back

End your run with: what you changed (files), what you verified (command + result + screenshot path),
what you deliberately left out, and any API the lead must wire. Be specific; no "done".
