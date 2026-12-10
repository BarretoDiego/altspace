# Overview: native mode

The Spaces overview has two layouts. The **grid** (cards for every Space of a display) is the
default. **Native mode** is a layout modelled on Mission Control: a horizontal strip of Space
thumbnails on top and one large desktop underneath.

> [!NOTE]
> Native mode has no switch in Settings yet. It is read from a default each time the overview
> opens:
>
> ```sh
> defaults write app.altspace.AltSpace Overview.nativeMode -bool true    # native mode
> defaults delete app.altspace.AltSpace Overview.nativeMode              # back to the grid
> ```

Code: `Sources/AltSpace/NativeModeView.swift`, chosen per panel in `OverviewView`. `Panels` reads
`Overview.nativeMode` when it builds the overview panels.

## Layout

**Strip.** 16:10 thumbnails of the display's Spaces. The width is clamped between 150 and 220 pt so
four to eight Spaces fit on a 1920 pt display, and the row scrolls horizontally beyond that. Each
thumbnail shows the real window layout, the Space number, a *Fullscreen* badge when it applies, and
the name underneath. The current Space has a colour dot. The selected one gets a 2 pt ring in the
Space's colour and a slight lift.

**Desktop.** The selected Space (or, when the selection is on another display, this display's
current Space) as one large desktop. It is fitted to the display's aspect ratio. Windows are drawn
back to front in their real proportions from the thumbnail cache. A missing capture falls back to
the app icon and then to a generic window glyph. A floating label shows the Space's icon, name,
window count and full-screen state.

**Footer.** The same footer as the grid: a summary on the left and the keys on the right. Without
Screen Recording it says previews are hidden.

## Behaviour

- Single click selects a Space. Double-click (on a thumbnail or the desktop) switches to it.
- Keyboard handling is the overview's own (`OverviewKeyboard`): arrows move the selection, Return
  switches, Esc closes.
- Each display gets its own panel showing only that display's Spaces.
- The view is pure. It reads `Thumbnails.shared` and never starts a capture. The overview
  prefetches thumbnails as usual. There are no timers or polling, and no wallpaper capture: the
  Space's colour stands in for the desktop picture.

| State | What it shows |
|---|---|
| Empty Space | The Space symbol on the thumbnail. The desktop shows the symbol, the name and a short "empty Space" line |
| No Screen Recording | App icons instead of previews. The footer says previews are hidden |
| Full-screen Space | *Fullscreen* badge on the thumbnail and in the label |
| Many Spaces | The strip scrolls. Changing the selection scrolls it into view |

## Not in native mode

The grid owns search, renaming, colour and icon menus, the window dock and drag between Spaces. In
native mode there is no search field and no per-window click-to-focus.
