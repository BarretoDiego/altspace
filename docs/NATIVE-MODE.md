# Native mode

Status: the view is implemented and verified in a standalone host; it is **not wired into the app
yet**. The lead connects it with a toggle in `OverviewView`.

- Code: `Sources/AltSpace/NativeModeView.swift`
- Screenshot: `/tmp/native-mode.png` (dark, 4 Spaces) — plus `/tmp/native-mode-empty.png`,
  `/tmp/native-mode-fullscreen.png`, `/tmp/native-mode-light.png`
- Standalone host used for the screenshots: `/tmp/native-preview` (fake topology, no WindowServer)

The grid stays the default. This is the optional second presentation, inspired by Mission Control:
a horizontal strip of live Space thumbnails on top, one large desktop underneath.

## API

```swift
NativeModeView(
    spaces: [SpaceRef],
    windows: @escaping (SpaceRef) -> [WindowInfo],
    name: @escaping (SpaceRef) -> String,
    color: @escaping (SpaceRef) -> Color,
    symbol: @escaping (SpaceRef) -> String,
    currentID: CGSSpaceID?,
    selection: Int,                    // index into `spaces`, clamped by the view
    onSelect: @escaping (Int) -> Void, // single click / hover intent
    onCommit: @escaping () -> Void,    // double click: open the selected Space
    canvas: @escaping (SpaceRef) -> CGRect?
)
```

The view is pure: it reads `Thumbnails.shared` and nothing else from the app, captures nothing, and
owns no state besides hover/appearance. Keyboard handling stays with the caller — the view only
reflects `selection` and scrolls the selected thumbnail into view.

## Wiring

`NativeModeView` is full-screen: it draws its own `PanelSurface` and footer, exactly like
`OverviewView` draws the grid's. Branch the **whole body**, not just `content`, or the panel ends up
with two headers and two footers.

```swift
// OverviewView
@AppStorage("Overview.nativeMode") private var nativeMode = false

var body: some View {
    if nativeMode {
        NativeModeView(
            spaces: model.visibleSpaces,
            windows: { model.windows(on: $0) },
            name: { store.name(for: $0) },
            color: { store.color(for: $0) },
            symbol: { store.symbol(for: $0) },
            currentID: model.currentSpace?.id,
            selection: model.selection,
            onSelect: { model.selection = $0 },
            onCommit: { switchToSelected() },
            canvas: { model.canvas(for: $0) }
        )
        .onAppear { model.prefetchThumbnails() }
    } else {
        existingOverviewBody
    }
}
```

- Put the toggle in the header (a plain icon button is enough). Persist it with `@AppStorage` so the
  choice survives reopening the overview.
- `switchToSelected()` already exists in `OverviewView` and does the right thing: it reads
  `model.visibleSpaces[model.selection]` and calls `model.switchTo`. `onSelect` runs first and sets
  `model.selection` synchronously, so `onCommit` sees the double-clicked Space.
- Keyboard: `←`/`→` should call `model.advanceSelection(by:)` (or set `selection`), `↵` should run
  the same commit action, `esc` is already `Panels.closeAll()`. The view does not add an event tap.
- Search: the native view has no search field. `visibleSpaces` still honours `model.filter`; if you
  want to avoid a filtered strip with no way to clear it, hide the toggle while `filter` is not
  empty, or keep the search field in the header above both modes.
- Multi-display: the strip is one line and `currentID` is one id. Pass `model.visibleSpaces` for the
  current display (or keep the global list and accept a single current marker). Per-display grouping
  is not part of this view.

## Layout

**Strip** — 16:10 thumbnails, width `clamp((usableWidth - gaps) / count, 150…220)`, so four Spaces
on 1920 px get 220 px each and eight Spaces still fit; beyond that the row scrolls horizontally.
Each thumbnail shows the real window layout, a gloss highlight, the Space number, a `Fullscreen`
badge when applicable, and the name underneath. The current Space carries a colour dot; the selected
one gets a 2 px ring in the Space's colour plus a subtle lift. Hover adds a 1.5 px ring and a
1.8 % scale.

**Preview** — the selected Space as one large desktop, fitted to `canvas`'s aspect and centred in the
remaining area. Windows are normalised against `canvas` (fallback: the union of their frames), drawn
back-to-front in their real proportions, using `Thumbnails.shared.image(for:)`; a missing capture
falls back to the app icon and then to a `macwindow` glyph. A floating glass label carries the Space
icon, name, window count and the fullscreen state. Double-clicking the desktop commits.

**Chrome** — `PanelSurface` tinted with the selected Space's colour, a top scrim to seat the strip,
and the same 44 px footer as the grid: summary on the left, `↵ open` / `esc close` on the right. When
Screen Recording is off, the footer also says `Previews hidden`.

All radii and type come from `Design` (`controlRadius` for thumbnails, `cardRadius` for the desktop,
`inset`/`gap` for spacing, `Design.Typeface` for every label). Nothing is redefined.

## States

| State | What it looks like |
|---|---|
| Empty Space | Thumbnail shows the Space symbol; the big preview shows the symbol in a circle, the name large and “An empty Space, ready for work.” |
| No Screen Recording | Every window falls back to its app icon; the footer says `Previews hidden`. The view still works. |
| Fullscreen Space | `Fullscreen` badge on the thumbnail; the same state in the hero label. |
| No Spaces | “No Spaces” placeholder in the preview and a quiet strip. |
| Many Spaces | Horizontal scroll; changing `selection` scrolls the selected thumbnail into view. |
| Long names | One line, tail truncation; at 1920 px, four Spaces fit names up to roughly 30 characters without truncation. |

## Performance

- Reads the existing `Thumbnails.shared` cache and observes `revision`; it never calls
  `CGS.captureLegacy` and never starts a capture. The caller keeps `prefetchThumbnails()`.
- The strip caps each thumbnail at the 8 top-most windows; the hero draws all of them.
- No timers, no polling, no wallpaper capture. The only per-frame work is the layout math.

## Verification

- `swift build -c debug` in `~/Developer/spacepal-clone`: **Build complete**.
- Standalone host `/tmp/native-preview` (4 Spaces, 3 windows, fake captures) compiled and rendered
  at 1920×1080; screenshots captured with `screencapture -l`:
  - `/tmp/native-mode.png` — dark, 4 Spaces, 3 windows, selected ≠ current
  - `/tmp/native-mode-empty.png` — empty Space hero
  - `/tmp/native-mode-fullscreen.png` — fullscreen Space badge
  - `/tmp/native-mode-light.png` — light appearance
- Checked at 100 %: names are one line, the footer does not collide, the 2 px ring is visible on both
  appearances, and the hero label stays inside the card.
- **Not verified in the real app** (the view is not wired): the lead should open it on a real display
  with Screen Recording both on and off, and with 8+ Spaces to exercise the horizontal scroll.

## Deliberately out of scope

- Keyboard, search, context menus, rename/colour/icon editing — the grid owns those.
- Per-window hover or click-to-focus: `focus(_:)` needs the window, and the view has no per-window
  action in this API.
- Cross-fade between grid and native mode; the lead can add `.transition` at the branch.
- Capturing the wallpaper; the Space colour is the honest stand-in and needs no permission.
