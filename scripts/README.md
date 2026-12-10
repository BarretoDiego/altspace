# scripts/: AltSpace QA

End-to-end checks that prove the app works, instead of "looked at it and it seemed fine".

Nothing here installs dependencies. The helpers are Swift files in this directory, compiled with
the system `swiftc` into `/tmp/altspace-qa/` on first run.

> These scripts send real keystrokes and switch your Spaces (restoring them afterwards). Run them on
> an unlocked session, one at a time, when you're not using the machine. See
> [`docs/TESTING.md`](../docs/TESTING.md) for prerequisites, coverage and known drift.

## One command

```bash
./scripts/qa.sh
```

It tests the **installed** app (`/Applications/AltSpace.app`), which has a stable signature and the
Accessibility and Screen Recording grants. For another bundle:

```bash
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh --build
```

Groups: diagnostics, Space jump by shortcut and by API, `spaces.json`, setup window, window focus
across Spaces, shortcut matrix, previews, rename, crash, stability (5 cycles per panel) and
idempotency. Details are in [`docs/TESTING.md`](../docs/TESTING.md#scriptsqash).

Output in `/tmp/altspace-qa/`:

| Path | Contents |
|---|---|
| `qa.log` | full log, with every `PASS` / `FAIL` / `SKIP` |
| `result.json` | machine-readable summary (`total`, `pass`, `fail`, `skip`, `failed`) |
| `evidence/` | doctor, focus candidates, shortcut matrix, rename, setup, self-test, preview |
| `screenshots/` | `setup.png`, `preview-overview.png` (window-only captures) |
| `app.log` | stdout/stderr of the instances the suite started |
| `spaces.json.bak` | backup of your state |

Exit codes: `0` everything verified · `1` failure · `2` precondition broken · `3` incomplete
(locked screen).

### When the screen is locked

macOS drops synthetic keystrokes while the session is locked or Secure Input is on. The suite
checks at start **and before each interactive group**, prints why, marks keyboard and visual tests
as `SKIP`, and exits `3`. That's not an app failure.

### The app restarts during a run

If the app is reinstalled mid-run, the suite finds the new PID and repeats the shortcut matrix and
the stability group once. If restarts continue, the RSS and process tests become `SKIP` with the
old and new PIDs instead of reporting a crash. It never kills a PID it didn't start.

## `screenshots.sh`

```bash
./scripts/screenshots.sh
```

Opens each panel from the shell and captures **only the panel window** with
`screencapture -x -o -l <windowID>`. It refuses to run with the screen locked and fails if a PNG
is under 20 KB (an empty capture, usually missing permission). Panel thumbnails show your window
contents: don't commit the output.

## Helpers (compiled, never installed)

| File | Purpose |
|---|---|
| `compile-helpers.sh` | compiles every helper plus `tools/sendkey.swift` into `/tmp/altspace-qa/` |
| `space-state.swift` | `dump` (displays, current Space, IDs) and `switch <uuid> <id>` through SkyLight |
| `panel-window.swift` | on-screen windows of a PID, largest first (`wid`, layer, size) |
| `json-valid.swift` | validates JSON with Foundation (`plutil` doesn't accept JSON on every version) |
| `state-query.swift` | reads `state.json` / `spaces.json` by key (including `<uuid>#<n>`), URL-encodes, compares JSON semantically |
| `image-stats.swift` | measures `stdev`, unique colours and edges of a PNG (proves a panel isn't blank) |
| `app-info.swift` | frontmost app, activation policy, reactivating a PID |
| `space-candidates.swift` | picks one window per non-current Space, from regular apps only |
| `focus-window.swift` | sends `altspace://focus-window` with `open -g` and proves Space + frontmost |
| `shortcut-matrix.swift` | shortcut matrix, measuring panels by PID; restores Spaces and frontmost app |

They exist so the suite **doesn't** import the app's executable or duplicate its `CGS` logic:
`space-state` talks to the WindowServer directly and is an independent observer of the state.

## Safety rules

- Never `pkill -f AltSpace`. Each instance the suite starts is tracked by PID and killed with
  `kill <pid>`, after checking that PID's command is exactly the binary under test.
- The current Space of every display is recorded at start and restored on `EXIT`/`INT`/`TERM`.
  The app that was frontmost is reactivated (best effort).
- `spaces.json` is copied to `spaces.json.bak`. If the content is semantically unchanged, the
  original file is restored byte for byte. If you changed something, the backup does **not**
  overwrite it.
- `--doctor` switches Spaces on its own, so the suite snapshots before each call and restores.

## Running pieces on their own

```bash
/tmp/altspace-qa/space-state dump                       # current topology
/tmp/altspace-qa/space-state switch <uuid> <id>         # switches and prints switch=0 now=…
/tmp/altspace-qa/panel-window <pid>                     # the app's windows
/tmp/altspace-qa/sendkey 18 ctrl,alt                    # ⌃⌥1
/tmp/altspace-qa/space-candidates                       # focus candidates (TSV)
/tmp/altspace-qa/focus-window <uuid> <spaceID> <pid> "<title>" <resetID>
/tmp/altspace-qa/shortcut-matrix <pid>                  # full matrix
/tmp/altspace-qa/image-stats <file.png>
```

## Common problems

| Symptom | Likely cause |
|---|---|
| `accessibility: false` in `--doctor` | grant Accessibility to AltSpace in System Settings › Privacy & Security |
| `captureAPI: denied` with `screenRecording: true` | the build lost its Screen Recording grant (ad-hoc signature changed); the suite fails on purpose |
| exit `3` and many `SKIP`s | locked screen or Secure Input; unlock and run again |
| low `carbonHotKeys` | another switcher (AltTab, Spacepal, …) or another instance holds the shortcuts, or modules are off |
| `leak_process_alive` SKIP with two PIDs | the app was reinstalled mid-run; run again with a stable app |
| screenshots under 20 KB | the terminal has no Screen Recording, or the session is locked |
