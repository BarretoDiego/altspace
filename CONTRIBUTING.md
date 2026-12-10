# Contributing to AltSpace

**English** · [Português](CONTRIBUTING.pt-BR.md)

Thanks for helping. AltSpace is a small project that leans on private macOS APIs, so a few rules
here exist to keep the app safe for people who run it every day. Please read this page and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before opening a pull request.

- Ideas: open a [feature request](https://github.com/BarretoDiego/altspace/issues/new?template=feature_request.yml).
- Bugs: use the [bug report](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml) template (see [Reporting bugs](#reporting-bugs)).
- Security issues: **don't** open a public issue. See [SECURITY.md](SECURITY.md).
- Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

For anything bigger than a bug fix, open an issue first so we can agree on the approach before you
write code.

## Development setup

You need:

- macOS 14 or later. macOS 27 is what the code is tested on.
- Xcode Command Line Tools with Swift 5.9 or newer (`xcode-select --install`). Xcode itself is
  optional. The package is plain SwiftPM.
- Node.js 18+ if you work on the MCP server in `mcp/`.

```sh
git clone https://github.com/BarretoDiego/altspace.git
cd altspace
./tools/setup-signing.sh     # once: stable signing identity, so permissions survive rebuilds
```

`setup-signing.sh` creates a self-signed `AltSpace Dev` code-signing identity in your login
keychain. Its key material goes to `.signing/` (git-ignored); never commit it. Without it every build
is ad-hoc signed and macOS asks for Accessibility and Screen Recording again after each rebuild.

## Build and run

| Command | What it does |
|---|---|
| `swift build -c debug` | Compile only. The fastest check that the tree builds. |
| `./build.sh` | Release build, packaged as `build/AltSpace.app`: Info.plist, icon, `.lproj` files from the string catalog, ad-hoc signature. |
| `./build.sh debug` | Same bundle from a debug build. |
| `./tools/install.sh` | Release build, quits the running copy cleanly, installs `/Applications/AltSpace.app` signed with `AltSpace Dev` (when present) and opens it. |

Things to know while running a development build:

- **One instance per Mac.** A second copy refuses to start: it asks the running one to show
  Settings and exits with status 1. Quit the installed AltSpace (menu › Quit AltSpace) before
  launching `build/AltSpace.app`.
- **Quit through the app, not `pkill -f AltSpace`.** Quitting restores the native Mission Control
  settings AltSpace took over. `pkill -f` also matches the takeover watchdog
  (`AltSpace --native-takeover-watchdog <pid>`), the safety net for a hard exit. `kill <pid>`
  (SIGTERM) on the main process is fine: it goes through the normal quit path.
- **Permissions follow the process that launches the binary.** Running
  `build/AltSpace.app/Contents/MacOS/AltSpace` from a terminal inherits the terminal's Accessibility
  and Screen Recording grants. That is handy for screenshots, but it isn't what the installed app sees.
- **Development flags** open a surface right after launch: `--overview`, `--switcher`, `--quick`,
  `--settings`.
- **Logs:** `~/Library/Logs/AltSpace/hotkeys.log`. Set `ALTSPACE_LOG_VERBOSE=1` (or the `log.verbose`
  default) for per-event traces.

## Project layout

```text
Package.swift                 SwiftPM manifest: one executable target, no dependencies
build.sh                      builds build/AltSpace.app (Info.plist, icon, localizations)
Sources/AltSpace/             the app (about 50k lines of Swift)
  main.swift                  app delegate, shortcut registration, --doctor and self-test flags
  CGS.swift                   SkyLight bridge: displays, Spaces, windows, switching, capture
  HotKeys.swift …             event tap, Carbon hot keys, shortcut table (Shortcuts.swift)
  SpacesModel.swift, Store.swift   live topology and per-Space metadata
  Overview*.swift, Panels.swift    Spaces overview and its panels
  Switcher*.swift             ⌥Tab / ⌘Tab switcher
  Expose*.swift               Exposé
  MissionControl*.swift       Mission Control surface, names overlay, native detection
  Launchpad/                  Launchpad
  Snap*.swift, DragShift*.swift, WindowModules.swift   window modules
  Environment*.swift          environments (per monitor arrangement)
  WindowMover.swift, WindowLanding.swift, SpaceLifecycle*.swift   moving windows, adding/removing Spaces
  NativeTakeover.swift, HotCorners.swift   taking over and restoring the native triggers
  Appearance*.swift, Design.swift          themes and design tokens
  Settings/                   Settings window
resources/                    app icon; Localization/*.json is the string catalog
tools/                        install, signing, l10n catalog tool, verification scripts
scripts/                      QA suite and its helpers (see scripts/README.md)
mcp/                          the MCP server (Node.js)
docs/                         architecture and feature documentation
```

A full module map is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Tests

AltSpace has no XCTest target. Tests are **self-test modes** of the app binary plus a few scripts.
Each self-test is a *companion mode*: it runs and exits beside a running AltSpace without touching
the single-instance lock, and prints a report. The exit status is 0 on success.

Run them on the built binary, for example:

```sh
./build.sh debug
BIN=build/AltSpace.app/Contents/MacOS/AltSpace
$BIN --windows-selftest
```

| Flag | Covers | Needs |
|---|---|---|
| `--windows-selftest` | Snap and Drag logic: every action and snap area on notched, portrait and negative-coordinate displays, gaps, presets, Rectangle import mapping, Drag defaults | nothing (pure) |
| `--expose-selftest` | Exposé layout: randomized inputs, no overlaps, aspect kept, single scale | nothing (pure) |
| `--environments-selftest` | Environment matching and planning across monitor setups, rotation and scale changes, Codable round trips | nothing (pure; temporary files only) |
| `--overview-selftest` | Overview dock (icon fitting, layout catalog, slot assignment) and the `WindowLanding` placement planner | nothing (pure) |
| `--mission-control-selftest` | Mission Control surface drop/snap-zone resolver and its dead band | nothing (pure) |
| `--takeover-selftest` | Native takeover engine (snapshot, ledger, restore, kept-by-user) against in-memory preferences, plus hot-corner visit logic. Never reads or writes a real default. | nothing (pure) |
| `--switcher-selftest` | Switcher hold/selection state machine, key classification, layout, coexistence with native keys and dead-key layouts | reads installed keyboard layouts (read-only) |
| `--appearance-snapshots [dir]` | Renders every surface × theme offscreen to PNGs (default `/tmp/altspace-appearance`) | a GUI login session |
| `--mission-control-snapshots [dir]` | Offscreen renders of the Mission Control surface (default `/tmp/altspace-mc`) | a GUI login session |
| `--selftest` | Live topology (Spaces, windows, displays), transition geometry, one window capture | WindowServer session; Screen Recording for the capture |
| `--doctor` | Permissions with functional proof, shortcut registration, signing, switch and capture APIs | WindowServer session. **Switches a Space briefly** and switches back. |

Other checks:

```sh
swift tools/l10n.swift check        # string catalog: every entry translated, placeholders consistent
swift tools/l10n.swift lint         # UI literals in Sources with no catalog entry
cd mcp && npm ci && npm test        # MCP server: 16 tools against a fixture, plus a stdio smoke test
```

The end-to-end QA suite (`scripts/qa.sh`) drives the real app with synthetic keystrokes. It needs
an unlocked session and the permissions, and it switches your Spaces (restoring them afterwards).
See [docs/TESTING.md](docs/TESTING.md) and [scripts/README.md](scripts/README.md).

CI runs the release build, `l10n check`, `l10n lint` and the MCP tests on every pull request
([.github/workflows/ci.yml](.github/workflows/ci.yml)). The self-tests and the QA suite need a
WindowServer session and run locally.

## Localization

AltSpace is written in English and translated to Brazilian Portuguese. The source of truth is the
string catalog in `resources/Localization/*.json`. `build.sh` compiles it into
`en.lproj` / `pt-BR.lproj` (`Localizable.strings` and `.stringsdict`) inside the bundle.

**Catalog format.** One flat JSON object per file, one file per area. A key is the English text
exactly as written in the code, and a plain value is the pt-BR translation:

```json
{
  "Arrange windows": "Organizar janelas",
  "%lld windows": {
    "en":    { "one": "%lld window", "other": "%lld windows" },
    "pt-BR": { "one": "%lld janela", "other": "%lld janelas" }
  }
}
```

A plural entry gives both languages with at least `other`, and has exactly one integer placeholder.
When a string has more than one argument, use positional placeholders (`%1$lld`, `%2$@`). The same
English key may appear in two files only if both translate it the same way.

**In code:**

- SwiftUI literals (`Text("Open")`, `Button("Close")`, `Toggle("…", isOn:)`) are looked up
  automatically.
- Text built in code uses `String(localized: "\(count) windows")`. The catalog key is the format
  (`"%lld windows"`).
- A fixed English string that arrives as a `String` parameter (a component's `title`) is wrapped
  with `loc(_:)` where it is displayed.

**Never translate or look up:** names that belong to the person or to other apps (Space names,
window titles, app names), the product name, log lines (`HotkeyLog`), defaults keys, file names,
`altspace://` commands and identifiers. Mark an intentional untranslated UI literal with
`// l10n-ignore` (with a reason) so the linter skips it.

**Workflow:**

1. Add or change the English string in the code.
2. Add the pt-BR translation to the matching file in `resources/Localization/`.
3. Run `swift tools/l10n.swift check` and `swift tools/l10n.swift lint`. Both must pass.
4. Build and look at the change in both languages (Settings › General › Language, then relaunch).

## Code style

- **License header.** Every new source file starts with this exact first line:

  ```swift
  // SPDX-License-Identifier: GPL-3.0-or-later
  ```

  Use `#`-comments for shell scripts and `//` for JavaScript, keeping the same text.
- **No new dependencies.** The app has no Swift packages and should stay that way. `mcp/` keeps its
  current npm dependencies only.
- **No network access from the app.** AltSpace is local-only.
- **Swift 5 language mode** (tools 5.9) with GCD rather than Swift concurrency. `@MainActor` is used
  only for offscreen renderers.
- **Main thread** for AppKit, SwiftUI and Carbon hot keys. Models publish on main.
- **Off the main thread** for anything that can block: Accessibility calls into other apps (they
  stall on a busy app), WindowServer round-trips, captures and window moves. Follow the existing
  pattern: a named serial queue (`DispatchQueue(label: "app.altspace.<area>")`), short AX messaging
  timeouts, and results delivered back on main. See `SwitcherAX`, `WindowMover`, `Thumbnails` and
  `OverviewActions`.
- **Event taps run on `EventTapThread`.** Tap callbacks only read lock-protected state, decide
  whether to pass or swallow, and hop to main for the work. Never do I/O or AX calls inside a tap
  callback.
- **Coordinates.** WindowServer and AX frames are global Quartz (top-left origin, y down). NSScreen
  is Cocoa (bottom-left). Convert with the primary screen's height (`WindowAX`).
- **Panels.** Full-screen surfaces are created on show and destroyed on close
  (`isReleasedWhenClosed = false`, then `orderOut`, `contentView = nil`, `close()`). Track
  visibility yourself: `NSWindow.isVisible` is unreliable at screen-saver level.
- **Pure cores.** Put decision logic in pure types (no AppKit, AX or WindowServer) and cover them
  with a self-test, like `SnapGeometry`, `ExposeLayout`, `EnvironmentCore` and `WindowLanding`.
- **Leave the system as you found it.** Anything that changes a system setting must record the
  original first and restore it (see `NativeTakeover`). Synthetic input must be tagged so AltSpace's
  own taps ignore it (`WindowMover.isSynthetic`). Tests that switch Spaces must switch back.
- **Log what a person would need to debug.** A shortcut that does nothing must leave a line in
  `HotkeyLog`. High-frequency traces go through `HotkeyLog.verbose`.
- Match the surrounding code: doc comments that explain *why*, and no new compiler warnings.

## Third-party code

AltSpace is GPL-3.0-or-later. From [CREDITS.md](CREDITS.md):

- Code from another project may be copied or adapted **only** when its license allows it and is
  compatible with GPL-3.0 (GPL-3.0, MIT, BSD, Apache-2.0). Keep the original copyright notice in the
  file and add a row to `CREDITS.md`.
- With no compatible license, use a project only as a behaviour reference. Don't copy its code, text,
  icons or artwork.
- **Spacepal is proprietary.** Never decompile it or use its binary, assets, icons or wording. Only
  its public documentation, its AppleScript dictionary and observed behaviour may inform a feature.
- Don't commit research checkouts. `_research/` is git-ignored for that reason.

## Pull requests

- Keep pull requests **small and focused**: one behaviour change or fix per PR.
- Describe **what changes for the person using the app** and **how you tested it**: commands, macOS
  version, display setup.
- Paste the output of the relevant self-tests (and `l10n check` / `lint` when strings changed).
- Screenshots or recordings are welcome for UI changes. **Crop them to AltSpace's own panel** (for
  example `screencapture -l <windowID>`) and make sure they show no personal data: real window
  titles, file names, messages, Space names you don't want public.
- **Every user-visible string is in both languages.** Add the pt-BR entry in the same PR.
- New source files carry the SPDX header.
- The build has no new warnings. `swift build -c release` must pass.
- Don't bump the version or edit `LICENSE` / `NOTICE` in a feature PR.

The [pull request template](.github/PULL_REQUEST_TEMPLATE.md) has the checklist.

## Commit messages

Follow the style already in the history: a short area prefix, then what changed, in English.

```text
Exposé: close/minimize reach windows on desktops that are not on screen
Snap: keep the window inside the usable frame on notched displays

Optional body: why the change was needed and anything a reviewer should
know (measurements, macOS build, trade-offs). Wrap at 72 columns.
```

- Subject in the imperative or descriptive present, about 72 characters at most, no trailing period.
- One logical change per commit. Squash fix-ups before review.

## Reporting bugs

Use the bug report template and include:

- **macOS version and build** (`sw_vers`) and the Mac model (Apple Silicon or Intel);
- **display setup**: number of displays, resolutions, arrangement, "Displays have separate Spaces"
  on or off, number of Spaces per display;
- AltSpace version (Settings › About) or commit;
- steps to reproduce, what you expected and what happened;
- the output of `AltSpace --doctor` (see the README) and a **`hotkeys.log` excerpt** from
  `~/Library/Logs/AltSpace/hotkeys.log` around the problem. Read it first and remove anything
  private.
