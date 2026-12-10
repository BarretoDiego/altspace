# Launchpad

Apple removed the Dock's Launchpad. AltSpace brings back an equivalent: a full-screen, paged grid
of every installed app, with folders, drag reordering, hide/show and search.

Code: `Sources/AltSpace/Launchpad/` (`LaunchpadSurface`, `LaunchpadModel`, `LaunchpadGrid`,
`LaunchpadMetrics`, `LaunchpadCatalog`, `LaunchpadDrag`, `LaunchpadSettingsView`).

## Opening it

- ⌃⌥L, or the dedicated Launchpad key (F4 on Apple keyboards).
- The menu-bar item.
- `open "altspace://launchpad"`.

The module is **Launchpad** in Settings › Modules (defaults key `modules.launchpad.enabled`, on by
default). Its options live in Settings › Launchpad.

## Using it

| Action | Result |
|---|---|
| Click an app, or `↩` on the highlighted one | Launches it and closes the Launchpad |
| `⌘↩` | Launches and keeps the Launchpad open |
| Type | Filters immediately; apps and folders by name, word starts first. `↩` opens the highlighted result |
| `Esc` | Innermost first: cancels a rename, closes the open folder, clears the search, then closes |
| Click the background | Closes |
| Arrow keys | Move the highlight (it only appears once you use the arrows or search) |
| `⌘←` / `⌘→`, Page Up / Page Down | Previous / next page |
| Home / End | First / last page |
| Trackpad swipe, mouse wheel, page dots, edge arrows | Change page (swipes track the finger and snap; a wheel notch turns one page) |
| `⌘,` | Opens Settings |
| Drag an app onto another app and hold (~0.7 s) | Both become a folder; the name is editable inline |
| Drag an app onto a folder | Adds it to the folder |
| Drag and drop quickly | Reorders (an insertion bar shows where it lands) |
| Drag to the left/right edge and hold (~0.6 s) | Flips to the previous/next page |
| Click a folder | Opens it; drag an app out to remove it |
| Right-click an app | Open, Show in Finder, Add to Folder (or New Folder), Remove from Folder, Hide |
| Right-click a folder | Open, Rename…, Ungroup |

Hidden apps are listed in Settings › Launchpad and from the Launchpad's own menu ("Show
"<name>"", "Show All"). When a search matches only hidden apps, the empty state offers to show
them instead of claiming nothing exists.

## Layout and density

Pages are fixed blocks of `columns × rows` cells, like the classic Launchpad.
`LaunchpadGridMetrics` derives them from the screen, the text size and the **Density** setting:

| Density | Icon size | Max columns | Max rows |
|---|---|---|---|
| Automatic | about 6.6 % of the screen's short side, 72–104 pt | 12 | 7 |
| Compact | 60–84 pt | 14 | 8 |
| Comfortable | 88–120 pt | 10 | 6 |

Columns never drop below 4. On a wide monitor the extra width goes into the gutters instead of
more columns. Cells are wide enough for "System Settings" on one line at the current text size.
Open folders get as many columns as they need, up to 7.

Pages count only visible top-level cells, so hidden apps and apps inside folders never leave a
hole. A reopen keeps the last page but never the last folder, search, rename, drag or highlight.

## Catalog

`LaunchpadCatalog` walks `/Applications`, `/System/Applications`,
`/System/Applications/Utilities` and `~/Applications` to depth 3, never descending into an `.app`
bundle. It deduplicates by bundle identifier (the first root wins) and reads the name from
`CFBundleDisplayName`, then `CFBundleName`, then the file name.

Apps that set `LSUIElement` or `LSBackgroundOnly` (menu-bar helpers, background services) are
hidden unless **Show background apps** is on.

The scan runs off the main thread and is cached for 60 seconds. The model lives as long as the
surface, so reopening is instant. Icons are rasterised in batches and cached per bundle.

## Persistence

`~/Library/Application Support/AltSpace/launchpad.json`, written atomically on every change:

```json
{
  "version": 1,
  "items": [
    { "kind": "app", "bundleID": "com.apple.Safari" },
    { "kind": "folder", "id": "…", "name": "Folder", "children": ["com.apple.Notes", "com.apple.iCal"] }
  ],
  "hidden": ["com.example.Agent"]
}
```

Reading is tolerant: missing fields get defaults, and an unreadable file falls back to an empty
layout. `reconcile()` then keeps the saved order, drops apps that are gone, appends new apps at the
end (so they land on the last page) and removes duplicate references. Nothing is lost except, in
the worst case, the custom order and folders. Hidden apps keep their place, so unhiding restores
it.

**Reset Layout…** in Settings › Launchpad removes every folder and sorts all apps alphabetically.
Hidden apps stay hidden.

## Panel

A borderless, non-activating `NSPanel`, created on show and torn down on close. The keyboard is a
local event monitor installed only while it is visible. Keys the Launchpad does not own fall
through to the search field.

The window level is **500**, not `.screenSaver` (1000). The system drag image lives at 1000, and a
panel at that level never receives `draggingEntered`, so drops would silently do nothing. 500 is
above Mission Control (19), the Dock (20) and the menu bar (24), and below the drag image.

Under Reduce Motion, pages cut instead of sliding.
