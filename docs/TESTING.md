# Testing

AltSpace has no XCTest target. It is tested at three levels:

1. **Static checks** that run anywhere, including CI.
2. **Self-test modes** built into the app binary.
3. **End-to-end scripts** that drive a running AltSpace with real keystrokes.

The further down the list, the more the test needs: a logged-in GUI session, permissions, and a
machine you don't mind having its Spaces switched for a few seconds.

## 1. Static checks

```sh
swift build -c release              # the app compiles
swift tools/l10n.swift check        # string catalog: every entry has en + pt-BR, placeholders match
swift tools/l10n.swift lint         # UI literals in Sources/ with no catalog entry
cd mcp && npm ci && npm test        # MCP server: 16 tools against a fixture, plus a stdio smoke test
```

CI runs exactly these on every push and pull request
([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)).

## 2. Self-test modes

Each self-test is a *companion mode* of the app binary. It runs beside a running AltSpace without
taking the single-instance lock, prints a report and exits 0 on success.

```sh
./build.sh debug
BIN=build/AltSpace.app/Contents/MacOS/AltSpace
$BIN --windows-selftest
```

| Flag | Covers | Needs |
|---|---|---|
| `--windows-selftest` | Snap and Drag logic: every action and snap area on notched, portrait and negative-coordinate displays, gaps, presets, Rectangle import mapping, Drag defaults | nothing (pure) |
| `--expose-selftest` | Exposé layout: randomized inputs, no overlaps, aspect kept, single scale | nothing (pure) |
| `--environments-selftest` | Environment matching and planning across monitor setups, rotation and scale changes, Codable round trips | nothing (temporary files only) |
| `--overview-selftest` | Overview dock (icon fitting, layout catalog, slot assignment) and the `WindowLanding` placement planner | nothing (pure) |
| `--mission-control-selftest` | Mission Control surface drop/snap-zone resolver and its dead band | nothing (pure) |
| `--takeover-selftest` | Native takeover engine (snapshot, ledger, restore, kept-by-user) against in-memory preferences, plus hot-corner logic. Never reads or writes a real default. | nothing (pure) |
| `--switcher-selftest` | Switcher hold/selection state machine, key classification, layout, coexistence with native keys and dead-key layouts | reads installed keyboard layouts |
| `--appearance-snapshots [dir]` | Renders every surface × theme offscreen to PNGs (default `/tmp/altspace-appearance`) | a GUI session |
| `--mission-control-snapshots [dir]` | Offscreen renders of the Mission Control surface (default `/tmp/altspace-mc`) | a GUI session |
| `--selftest` | Live topology (Spaces, windows, displays), transition geometry, one window capture | WindowServer session; Screen Recording for the capture |
| `--doctor` | Permissions with functional proof, shortcut registration, signing, switch and capture APIs | WindowServer session. **Switches a Space briefly** and back. |

The pure self-tests are the place to add coverage for new logic. Keep decisions in a pure core
(no AppKit, no WindowServer) and test that core here.

## 3. End-to-end scripts

These send synthetic keystrokes and `altspace://` commands to a real AltSpace and observe the
WindowServer independently. Run them only on a machine where that is acceptable:

- the session must be **unlocked** (macOS drops synthetic keys when it is locked or while a
  password field has Secure Input);
- AltSpace needs Accessibility (and Screen Recording for the visual checks);
- the terminal needs Screen Recording for `screencapture`;
- they switch Spaces and restore them on exit;
- run one at a time; never run two of them in parallel.

### `scripts/qa.sh`

```sh
./scripts/qa.sh                                           # tests /Applications/AltSpace.app
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh           # tests another bundle
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh --build   # builds release first
```

It tests the **installed** app by default, because that bundle has a stable signature and the
permissions. A freshly built ad-hoc bundle may have lost them.

Helpers are small Swift files in `scripts/`, compiled with the system `swiftc` into
`/tmp/altspace-qa/` on first run. Nothing is installed. See [`scripts/README.md`](../scripts/README.md)
for the helper list.

Output in `/tmp/altspace-qa/`:

| Path | Contents |
|---|---|
| `qa.log` | full log, one `PASS` / `FAIL` / `SKIP` line per assertion with the observed value |
| `result.json` | `{"total", "pass", "fail", "skip", "failed": [...]}` |
| `evidence/` | `--doctor` output, focus candidates, shortcut matrix, rename, setup, self-test, preview stats |
| `screenshots/` | window-only captures of the setup window and the overview |
| `app.log` | stdout/stderr of the instances the suite launched |
| `spaces.json.bak` | backup of your `spaces.json` |

Exit codes:

| Code | Meaning |
|---|---|
| `0` | every assertion passed |
| `1` | at least one assertion failed |
| `2` | a precondition is broken (binary missing, helper doesn't compile, SkyLight unreadable) |
| `3` | nothing failed, but some tests could not be verified (locked screen, no capture permission) |

What it covers, by group:

| Group | What it proves |
|---|---|
| Diagnostics | `--doctor` exits 0, reports the essential fields, Accessibility granted, switch and capture APIs working; your Space is restored afterwards |
| Space jump | ⌃⌥N with a real keystroke moves the display to that Space, and back |
| API | `SLSManagedDisplaySetCurrentSpace` switches and restores |
| `spaces.json` | valid JSON, unchanged by launching the app, no stray temp file |
| Setup window | opens with sane geometry and renders content (not a blank PNG) |
| Focus across Spaces | for each non-current Space with a regular app window, `altspace://focus-window` lands on that Space **and** the app becomes frontmost |
| Shortcut matrix | panels open and close from real keystrokes, measured by the app's on-screen windows |
| Previews | window capture returns an image and the overview PNG has real variance, colours and edges |
| Rename | `altspace://rename` writes `spaces.json` and `state.json`, both stay valid, the original name comes back |
| Crash | each panel opens, the process lives on, no new crash report |
| Stability | 5 open/close cycles per panel, process alive, RSS growth ≤ 40 %, no crash report |
| Idempotency | two `--doctor` runs report the same counts |

The number of assertions depends on your topology: the focus group adds two per candidate Space.

> **Known drift.** The shortcut-matrix group and the `doctor_hotkeys` check were written against
> an earlier shortcut map. Some of them still expect plain F3, ⌃⌥F for the switcher, ⌥⇧Tab for the
> overview, and exactly 22 Carbon hot keys. Today the default Mission Control key is the dedicated
> key (keycode 160), ⌃⌥F is a Snap shortcut, ⌥⇧Tab cycles the window switcher backwards, and the
> hot-key count depends on enabled modules. Expect failures there until the matrix is updated
> (see [`Shortcuts.swift`](../Sources/AltSpace/Shortcuts.swift) for the current defaults).

#### Why `open -g`

The suite sends `altspace://` commands with `/usr/bin/open -g`, the same path the MCP server
uses. Without `-g`, Launch Services activates AltSpace **after** delivering the URL and steals
focus from the target window, so the focus test would report a bug that does not exist in real
use.

#### Safety rules

- Never `pkill -f AltSpace`. Every instance the suite starts is tracked by PID, checked to be the
  binary under test, and killed with `kill <pid>`. Your own instance is never touched.
- The current Space of every display is recorded at start and restored on `EXIT`/`INT`/`TERM`.
  The previously frontmost app is reactivated (best effort).
- `spaces.json` is backed up. If the content is semantically unchanged at the end, the original is
  restored byte for byte. If you changed something meanwhile, the backup does **not** overwrite it.
- `--doctor` switches Spaces on its own, so the suite snapshots before each call and restores.
- If the app is reinstalled mid-run, the suite finds the new PID and repeats the shortcut matrix
  and stability groups once. If restarts continue, those tests become `SKIP` rather than a false
  crash.

### `tools/verify-*.swift`

Standalone end-to-end checks against a running AltSpace. Run them from a terminal so they inherit
its permissions:

| Script | What it proves |
|---|---|
| `swift tools/verify-focus.swift` | picking a window lands you on the Space it lives on |
| `swift tools/verify-layout.swift` | a window moved away comes back after a layout restore, and snapshots are stored per monitor arrangement |
| `swift tools/verify-shortcuts.swift` | shortcut matrix: real keystrokes, asserted against WindowServer state and the panels that appear |

### `scripts/screenshots.sh`

Opens each panel from the shell and captures **only the panel window** with
`screencapture -x -o -l <windowID>`. It refuses to run with the screen locked and fails if a PNG is
under 20 KB (an empty capture usually means missing permission).

## What is not automated

| Area | Why |
|---|---|
| Rename by double-click, colour and icon pickers | They need clicks at coordinates and focus; a miss would type into your apps. The write path is covered through `altspace://` plus reading both JSON files. |
| Keyboard navigation inside panels | Depends on focus and a stable window; the matrix covers open/close and hold-to-cycle. |
| Conflicts with other switchers (AltTab, Spacepal, …) | Would require launching third-party apps. A low `carbonHotKeys` count in `--doctor` is the signal. |
| Mixed display scales and other topologies | Needs different hardware. |
| Menu-bar menu | Built only when opened; no click automation. |
| Space add/remove through Mission Control | Opens the real Mission Control; verified by hand. |

## Screenshots and privacy

Captures are window-only (`screencapture -l <windowID>`), never the whole screen. Thumbnails
inside the panels still show the content of your open windows, so treat everything in
`/tmp/altspace-qa/` and the snapshot folders as private. Don't commit it, and don't attach it to an
issue without checking it first. The suite deletes its screen-capture permission probe right after
measuring it.
