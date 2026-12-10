# Launchpad

Status: working surface since 2026-12-09 on macOS 27.3 (build 26C5056a), 2 displays
(3440×1440 and 1920×1080), 188 installed apps. Files: `Sources/AltSpace/Launchpad/`
(`LaunchpadSurface.swift`, `LaunchpadModel.swift`, `LaunchpadGrid.swift`).

Apple removed the Dock's Launchpad; this is the AltSpace equivalent: a full-screen grid of every
installed app, with folders, drag reordering, hide/show and search.

## What the person gets

| Gesture | Result |
|---|---|
| click an app / `↩` | launches it and closes the panel |
| `⌘↩` | launches and keeps the panel open |
| click the background, `Esc`, or launch an app | closes the panel |
| type | filters immediately (top search field); `↩` opens the first result, `Esc` clears then closes |
| drag an app onto another app and pause (~0.9 s) | both become a folder named `Folder`, name editable inline |
| drag an app onto a folder | adds it to the folder |
| drag and drop quickly | reorders (⌥ forces reorder) |
| click a folder | opens it; `Esc` or `←` at the first cell goes back; dragging an app out removes it |
| right-click | Add to Folder / Remove from Folder / Hide, folder Rename/Ungroup, "Show N hidden apps" |

## Density: adaptive grid, not 7×5

`LaunchpadGridMetrics.make(for:)` derives the grid from the display. Minimum cell 110 pt, maximum
148 pt, at most 20 columns; the icon is 78 % of the cell, so denser layouts get smaller icons
instead of a 96 pt icon in a 60 pt cell. The name below always reserves two 12 pt lines.

| Display | Columns × rows | Cells per screen | Old 7×5 |
|---|---|---|---|
| 3440×1440 | 20 × 8 | **160** | 35 |
| 1920×1080 | 14 × 6 | **84** | 35 |
| 1280×800 | 8 × 4 | **32** | — |

Card width is capped at 2800 pt so the grid does not stretch across an ultrawide into a 3.4 m
reading line. On the 3440×1440 test display: card 2798×1346, cell 128×144, icon 100 pt.

## Scroll and pages

One scrolling grid, two ways to travel:

- **wheel / trackpad / `↑↓`** scroll vertically through the page;
- **`←→` / Page Up/Down / the dots / the edge arrows** jump one screenful;
- the dots and the `x of y` footer label are derived from the actual scroll anchor
  (`ScrollView.scrollPosition`), so they describe what is on screen instead of a separate counter;
- when the catalog fits, there is **no `ScrollView` at all**, so the wheel event is not captured and
  reaches whatever is behind the panel;
- `↑↓` move exactly one row (`columns` cells), `←→` one cell (wrapping into the next/previous row),
  so a 20-column grid never skips cells;
- if the wheel or a page jump leaves the selection off screen, the selection snaps to the first cell
  of the visible row — `↩` can only open something the person can see.

On the test machine (161 visible apps, 20×8 = 160 per screen) the grid is 9 rows tall: one row
scrolls, pages are `1 of 2`, and page 2 is the bottom of the scroll. That is why the page-2 and
scroll-to-end captures show the same final position; with a shorter screen or a bigger catalog the
pages spread out (`pageCount = ceil(rows / viewportRows)`).

## Catalog

`LaunchpadCatalog.scan()` walks `/Applications`, `/System/Applications`,
`/System/Applications/Utilities` and `~/Applications` recursively to depth 3, never descending into
an `.app` bundle. Deduplicates by `CFBundleIdentifier` (first root wins, so `/Applications` beats a
copy in `~/Applications`), reads `CFBundleDisplayName` → `CFBundleName` → file name, and marks
`LSUIElement`/`LSBackgroundOnly` apps as agents (hidden unless "Show agent apps" is on). Icons are
`NSWorkspace.icon(forFile:)`, cached per bundle.

The scan is cached for 60 s, runs on a background queue and only publishes on the main thread.
Reopening the panel is instant because the model lives as long as `LaunchpadSurface` (not the panel).

## Persistence

`~/Library/Application Support/AltSpace/launchpad.json`, written atomically on every change:

```json
{
  "version": 1,
  "items": [
    { "kind": "app", "bundleID": "com.apple.Safari" },
    { "kind": "folder", "name": "Folder", "children": ["com.apple.Notes", "com.apple.iCal"] }
  ],
  "hidden": ["com.example.Agent"]
}
```

Reading is tolerant: a missing field becomes its default, an app item without `bundleID` or a file
that is not valid JSON falls back to an empty layout, and `reconcile()` then lays every installed app
out alphabetically — nothing is lost, only the custom order/folders. Apps that are no longer
installed are dropped; new apps are appended at the end (so they land on the last page). Duplicate
references are removed. Hidden apps keep their layout position, so unhiding restores it.

## Panel

Borderless `NSPanel`, `.nonactivatingPanel`, created on show and destroyed on close
(`isReleasedWhenClosed = false`, `orderOut` + `contentView = nil` + `close()`). The window owns the
frost (`Panels.frosted(hosting)`); `PanelSurface`/`Design`/`style.type` supply the surface, radii and
text, `Icon` the symbols.

Window level is **500**, not `.screenSaver` (1000): the drag image lives at 1000 and a panel at the
same level never receives `draggingEntered`, so drops silently did nothing. 500 is above Mission
Control (19), the Dock (20) and the menu bar (24) and below the drag image. Verified by driving real
mouse events: drag/drop works at 500, is dead at 1000.

Keyboard is a `NSEvent.addLocalMonitorForEvents(.keyDown)` installed while visible and removed on
close; consumed events return `nil`, everything else falls through to the search field. `Esc` order:
rename → folder → search → close. `⌘↩` opens without closing.

## Public API the lead wires

```swift
LaunchpadSurface.shared.toggle()        // shortcut / menu
LaunchpadSurface.shared.show()          // idempotent
LaunchpadSurface.shared.close()
LaunchpadSurface.shared.isEnabled       // UserDefaults "modules.launchpad.enabled", default true
LaunchpadSurface.shared.onOpenSettings  // gear menu → SettingsWindow.shared.show()
```

Suggested wiring (none of it exists yet in `main.swift` / `CommandRouter.swift` / `Shortcuts.swift`):

- `FeatureModule.launchpad` (title "Launchpad", defaults key `modules.launchpad.enabled`);
- shortcut `launchpad` (⌃⌥L is free) → `LaunchpadSurface.shared.toggle()`;
- menu bar item and `altspace://launchpad` → `toggle()`;
- `LaunchpadSurface.shared.onOpenSettings = { SettingsWindow.shared.show() }`;
- shortcut registration must check `FeatureModules.allows(shortcutID:)`.

## Verification

```sh
swift build -c debug --scratch-path /tmp/altspace-build-lp2
```

Harness outside the repo (app sources without `main.swift`, real `CGEvents`): screenshots
`/tmp/lp-dense.png` (20×8 top), `/tmp/lp-page2.png` (PageDown → page 2 of 2, bottom of the scroll),
`/tmp/lp-scroll.png` (wheel down over the grid → same bottom, reached by the wheel). Measured:
161 visible cells, 20×8 viewport, 9 content rows, page 1/2 → wheel updates the anchor to row 1 and
the dots to "2 of 2"; `PageUp` returns to row 0; `↓↓←↑` from cell 0 lands on cell 20 (one row of 20,
no skipped cells); with a one-result search (no overflow) the wheel leaves the panel and its
position untouched. Drag: a 0.15 s drag reorders and is written to disk; a 1.4 s hover creates a
folder.
