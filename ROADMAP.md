# Roadmap

What's planned for AltSpace, roughly in order. Nothing here is a promise or a date; it's what the
maintainers intend to work on next. Want to help with something? Open an issue first so we can agree
on the approach.

## Now

- **Point the About page at this repository.** Settings › About still has no source-code link.
- **Prebuilt releases.** Ship a signed and notarized `.app` (or `.dmg`) on GitHub Releases, so
  installing no longer requires building from source.
- **MCP server in English.** Translate the tool descriptions and messages. Use the
  `focus-window` URL command instead of `switch` + `open -a`. Publish the package to npm.

## Next

- **Mission Control surface on by default** once it has had more real-world use (today it's an
  opt-in module).
- **Space names strip inside native Mission Control:** better calibration across display sizes,
  notches and scales.
- **A Settings toggle for the overview's native layout.** Today it needs a `defaults write`.
- **Window moves:** more reliable moves of several windows at once on the same display.
- **Wider testing on macOS 14 and 15 and on Intel Macs.** Day-to-day development happens on a
  recent macOS on Apple silicon.
- **Pure self-tests in CI:** the self-tests that need no WindowServer session.
- **More languages.** The app ships in English and Brazilian Portuguese. A new language needs its
  text in `resources/Localization/` and an entry in `CFBundleLocalizations` (`build.sh`).

## Later

- Per-Space wallpaper.
- An AppleScript dictionary and/or Shortcuts actions for scripting Spaces.
- Optional sync of Space names, colours and profiles through iCloud.
- Richer per-Space notes (a notes file, checklists).
- Per-Space status badges for AI coding agents running in a terminal (waiting / done).
- A presentation mode that hides Space names and window titles while screen sharing.
- Window marks and a scratchpad window you can summon to any Space.
- Per-Space automations: open apps or URLs when you enter a Space.

## Not planned

- **Anything that needs SIP disabled, root, a kernel extension or code injected into the Dock.**
  AltSpace stays a normal user-level app.
- **The Mac App Store.** The sandbox rules out the event tap and the WindowServer calls AltSpace
  depends on.
- **Copying Spacepal or any other proprietary app.** Behaviour can be inspiration; code, text,
  icons and artwork cannot. See [CREDITS.md](CREDITS.md).
- **Telemetry or any network access.** AltSpace never phones home.
- **Live previews of Spaces you haven't visited.** macOS only lets an app capture windows that the
  WindowServer has drawn, so hidden Spaces show the last captured image or an icon.
