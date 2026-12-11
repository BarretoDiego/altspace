# Changelog

All notable changes to AltSpace. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and versions follow [Semantic Versioning](https://semver.org/). Release builds, the version tag
and the GitHub Release are made by the [Release workflow](docs/RELEASING.md); the notes of each
release start with its section below, followed by the list of merged pull requests.

## [Unreleased]

### Added

- Homebrew: `brew tap barretodiego/tap`, `brew trust barretodiego/tap`,
  `brew install --cask altspace`. The cask lives in
  [BarretoDiego/homebrew-tap](https://github.com/BarretoDiego/homebrew-tap) and follows the latest
  release on its own. The site now lists the three ways in (Homebrew, the Terminal one-liner and
  the DMG) with copy buttons.

## [0.1.2]

### Changed

- The project site and the update feed moved to <https://altspace.diegobarreto.dev/>. The
  `barretodiego.github.io/altspace/` address redirects there, so copies installed before this
  release keep checking for updates and keep finding them.
- The Terminal one-liner now lives at `https://altspace.diegobarreto.dev/install.sh`.

## [0.1.1]

### Fixed

- The disk image opens with a double-click again. It is now only signed when the identity is a
  `Developer ID Application` (signing it with the self-signed certificate made Gatekeeper refuse to
  mount it, so the app inside could not even be approved). The app keeps its signature.
- Installing without any Gatekeeper prompt: `curl -fsSL https://barretodiego.github.io/altspace/install.sh | bash`
  downloads the release, checks its signature and installs it into Applications.
- The README and the site say what to do when macOS blocks the first launch (Settings › Privacy &
  Security › Open Anyway, or `xattr -dr com.apple.quarantine /Applications/AltSpace.app`).

## [0.1.0]

The first public release. It collects everything built during development (see the history at the
end of this file) and adds the release infrastructure.

### Spaces

- Spaces overview: every Space on every display with live window previews, names, SF Symbol icons,
  colours and notes, search by name, note, app or window title, drag windows between Spaces, swap
  whole desktops, add and remove desktops, and arrange a desktop's windows from its dock.
- Instant Space switching (⌃⌥1…⌃⌥0, next, previous, back), with an optional animated scroll.
- Quick switch: a Spotlight-style list of Spaces.
- Mission Control surface (optional) and Space names drawn over the native Mission Control.

### Windows and apps

- Window and app switcher on ⌥Tab and ⌘Tab across every Space, with search and window actions.
- Exposé in three modes (front app, this Space, every Space) replacing App Exposé.
- Launchpad: full-screen app grid with folders, drag reordering, hide/show and search.
- Snap (Rectangle-style tiling with drag-to-edge preview and Rectangle settings import) and Drag
  (Swift Shift-style move and resize with modifier keys).
- Environments: monitor setups with their Spaces, apps and window layouts, applied when the
  displays are connected; Space profiles and templates.

### System

- Native takeover: replaces Mission Control, App Exposé, ⌃↑/⌃↓ and hot corners while AltSpace runs,
  and restores every original setting on quit, including after a crash (watchdog).
- Coexistence with Secure Input, native window tiling and other switchers.
- `altspace://` URL scheme and a local MCP server for AI clients.
- English and Brazilian Portuguese.
- Headless self-tests for the layout, Snap, Exposé, Environments, switcher and takeover logic.

### Distribution

- Signed DMG with a drag-to-Applications window, on GitHub Releases and on the download site
  (<https://barretodiego.github.io/altspace/>).
- Automatic updates with [Sparkle](https://sparkle-project.org): a daily check (can be turned off),
  EdDSA-signed update archives, and Settings › About › Updates with “Check for Updates…”.
- Release workflow that tags, builds, signs, optionally notarizes and publishes; the site and the
  update feed are rebuilt from the releases.

## Development history

Milestones before the first public release (one commit each in the published history):

1. Spaces overview, instant switching, quick switch and window switcher (internally “0.1”).
2. Core services: global shortcuts, `altspace://` URL scheme, window mover, layouts, profiles and
   Mission Control replacement.
3. Settings, menu bar, per-display overview, animated Space transitions and App Exposé.
4. Own ⌘Tab switcher, Exposé, Snap, appearance themes, hot corners and native takeover.
5. Mission Control surface, Launchpad, redesigned Settings and headless self-tests.
6. Coexistence with native macOS: Secure Input, tiling and Mission Control takeover safety.
7. Window carry, Exposé modes and desktop management, overview dock, Arrange sheet and smart landing.
8. Localization (English and Brazilian Portuguese) and open-source release preparation.

[Unreleased]: https://github.com/BarretoDiego/altspace/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/BarretoDiego/altspace/releases/tag/v0.1.0
