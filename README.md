<div align="center">

**English** · [Português](README.pt-BR.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/banner-light.png">
  <img alt="AltSpace" src="docs/assets/banner-light.png" width="720">
</picture>

Spaces, windows and apps on macOS, from one menu-bar app: a replacement for Mission Control, App Exposé, ⌘Tab and Launchpad.

[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#requirements)
[![Swift 5.9+ | 6](https://img.shields.io/badge/Swift-5.9%2B%20%7C%206-F05138?logo=swift&logoColor=white)](Package.swift)
[![CI](https://github.com/BarretoDiego/altspace/actions/workflows/ci.yml/badge.svg)](https://github.com/BarretoDiego/altspace/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/BarretoDiego/altspace?sort=semver)](https://github.com/BarretoDiego/altspace/releases/latest)

</div>

<p align="center">
  <img alt="AltSpace overview with Spaces and their windows (illustration)" src="docs/assets/hero.png" width="900">
</p>

AltSpace is a free, open-source macOS menu-bar app written in Swift (SwiftUI and AppKit). It borrows
ideas from [Spacepal](https://getspacepal.com) (named Spaces, instant switching),
[AltTab](https://github.com/lwouis/alt-tab-macos) (window switching) and the native macOS switcher,
and reimplements them from scratch. It reads and drives Spaces through private SkyLight APIs, with
SIP on and no root. See [Private APIs](#private-apis).

> [!TIP]
> Download the latest release from [Releases](https://github.com/BarretoDiego/altspace/releases)
> (a signed, notarised-ready DMG) or [build it from source](#install) in about a minute.

## Contents

- [What it does](#what-it-does)
- [Screenshots](#screenshots)
- [Requirements](#requirements)
- [Install](#install)
- [Usage](#usage)
- [Uninstall](#uninstall)
- [Private APIs](#private-apis)
- [FAQ and troubleshooting](#faq-and-troubleshooting)
- [Contributing](#contributing) · [License](#license) · [Credits](#credits)

## What it does

Every feature is a **module** you can turn off in Settings › Modules. A module that is off answers
none of its shortcuts.

**Spaces overview.** Every Space on every display, one panel per screen, with live window previews.
Give each Space a name, an SF Symbol and a colour, and a note. Search by name, note, app or window
title. Drag windows between Spaces, drag one card onto another to swap the two desktops (windows,
name, icon and colour), add or remove desktops, and arrange a desktop's windows from its dock. Hold ⌃⌥ and tap Tab to step
through Spaces, then release to switch.

**Instant Space switching.** ⌃⌥1…⌃⌥0, next, previous and back switch with no slide. An optional
animation scrolls through the Spaces in between, set in Settings › Appearance.

**Quick switch.** A Spotlight-style list: type part of a Space name, press Return.

**Window and app switcher.** AltTab-style switcher on ⌥Tab (windows) and ⌘Tab (apps, replacing the
system one), with windows from every Space. Hold the modifier to cycle and release to switch. Type to
search. Close, minimize, hide, quit or full-screen windows from the switcher, or bring a window to
the current Space with ⌘↵.

**Exposé.** Three modes: the front app's windows (replaces App Exposé), this Space's windows, or
every window grouped by Space. You can drop windows on another Space and add or remove desktops
from the chips.

**Mission Control surface** (off by default, turn it on in Modules). Every Space of a display along
the top and the selected Space's windows at their real positions below. Drag a window onto a Space
to move it.

**Space names in Mission Control** (off by default). A strip with your Space names drawn over the
native Mission Control.

**Launchpad.** A full-screen grid of installed apps with folders, drag reordering, hide/show and
search. It answers the keyboard's Launchpad key.

**Snap.** Rectangle-style window tiling: halves, quarters, thirds, maximize, next display, custom
presets, and drag-to-edge snapping with a preview of where the window lands. On first launch it
imports your Rectangle shortcuts, and it pauses while Rectangle is running.

**Drag** (off by default). Swift Shift-style: hold ⌃⇧ and move the mouse to move the window under
the pointer, or add a left-button drag to resize it. It can import your Swift Shift settings.

**Environments and profiles.** An environment is a named setup tied to a monitor arrangement. It
stores the Spaces, their names, the apps to launch, where each window goes, and Space Lock rules.
AltSpace recognises the connected displays and applies the matching environment. Window layouts are
saved per monitor arrangement and restored after a restart or when a display comes back. *Space
profiles* save and apply only names, icons and colours, and include a few built-in templates.

**Hot corners.** Corners you set to Mission Control or Application Windows in System Settings open
AltSpace's overview or Exposé instead.

**Native takeover.** While AltSpace runs, the native Mission Control and App Exposé are replaced by
AltSpace's own. AltSpace also switches off the system triggers it replaces (⌃↑/⌃↓, hot corners,
window tiling) and puts back every original setting when it quits. See [Usage](#native-takeover).

**Automation.** An `altspace://` URL scheme and a local [MCP server](docs/MCP.md) for AI clients
(Claude Code, Codex, Gemini CLI, Cursor, Claude Desktop). Neither touches the network.

**Languages.** English and Brazilian Portuguese. Choose in Settings › General; it applies after a
relaunch.

Other details: the menu-bar item shows the current Space's name and colour, and the time spent on
each Space today. Settings › Appearance has themes (translucency, tint, size per surface). Settings
› Diagnostics shows what AltSpace knows about itself.

## Screenshots

Every image is rendered offscreen from invented sample data (made-up desktops, windows and app
names) by `scripts/render-screenshots.sh` — nothing is captured from a real machine.

| | |
|---|---|
| **Spaces overview**<br>![Spaces overview](docs/assets/screenshots/overview.webp) | **Window and app switcher**<br>![Window and app switcher](docs/assets/screenshots/switcher.webp) |
| **Exposé: every window**<br>![Exposé](docs/assets/screenshots/expose.webp) | **App Exposé**<br>![App Exposé](docs/assets/screenshots/app-expose.webp) |
| **Mission Control surface**<br>![Mission Control surface](docs/assets/screenshots/mission-control.webp) | **Snap with a drag preview**<br>![Snap](docs/assets/screenshots/snap.webp) |
| **Launchpad**<br>![Launchpad](docs/assets/screenshots/launchpad.webp) | **Launchpad grouped A–Z**<br>![Launchpad grouped](docs/assets/screenshots/launchpad-groups.webp) |
| **Environments and profiles**<br>![Environments](docs/assets/screenshots/environments.webp) | **Settings**<br>![Settings](docs/assets/screenshots/settings.webp) |
| **Menu bar**<br>![Menu bar](docs/assets/screenshots/menu-bar.webp) | |

## Requirements

- **macOS 14 Sonoma or later** (`LSMinimumSystemVersion` 14.0). Development and testing happen on
  **macOS 27**. Several macOS 27 behaviours were calibrated by measurement, such as how Mission
  Control is detected and how desktops are added. Earlier releases may differ: please
  [report](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml) what you see.
- **Apple Silicon.** That is the only platform tested. The package has no architecture-specific
  code, but Intel builds are unverified.
- **Xcode Command Line Tools** with Swift 5.9 or newer (`xcode-select --install`). The Swift 6
  toolchain works too.
- **Node.js 18+**, only for the optional MCP server.

### Permissions

| Permission | Why | Without it |
|---|---|---|
| **Accessibility** | Claims system-owned shortcuts (⌥Tab, ⌘Tab, ⌃↑, ⌃↓, ⌃Space, F3/F4) through an event tap. Also reads and moves windows (switcher actions, Snap, Drag, moving windows across Spaces) and adds or removes desktops through Mission Control's Spaces bar. | The menu bar, the panels and the Carbon shortcuts (⌃⌥1…0, ⌃⌥O, ⌃⌥W, …) still work. Tap-claimed shortcuts and window actions don't. |
| **Screen Recording** | Window thumbnails in the overview, the switcher, Exposé and the Space animation. | Cards show app icons instead of previews. Nothing breaks. |

AltSpace never asks for root, SIP changes, kernel extensions, Full Disk Access or network access.
Details are in [docs/PERMISSIONS.md](docs/PERMISSIONS.md).

## Install

Three ways in, the same signed app.

### Homebrew

```sh
brew tap barretodiego/tap
brew trust barretodiego/tap
brew install --cask altspace
```

Current Homebrew asks you to `trust` taps outside `homebrew/cask`; on an older version that line
does not exist and the `install` works on its own. `brew upgrade` keeps it current. If you already
have a copy in Applications from the DMG, `brew install --cask --adopt altspace` takes it over
instead of complaining.

### Terminal, no prompt

`curl` does not mark the file as coming from the internet, so this one installs and opens with
nothing to approve:

```sh
curl -fsSL https://altspace.diegobarreto.dev/install.sh | bash
```

It downloads the latest release over HTTPS, checks its signature and copies it into Applications.

### Disk image

[AltSpace.dmg](https://github.com/BarretoDiego/altspace/releases/latest/download/AltSpace.dmg) from
the [latest release](https://github.com/BarretoDiego/altspace/releases/latest): open it, drag
AltSpace to Applications and launch. Releases are signed but not notarized by Apple (there is no
paid developer account behind this project yet), so macOS may block the first launch — allow it in
System Settings › Privacy & Security › **Open Anyway**, or clear the flag from Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/AltSpace.app
```

Whatever the path, you grant Accessibility and Screen Recording on first launch — macOS asks every
app that moves windows between Spaces. [PERMISSIONS.md](docs/PERMISSIONS.md) explains what each one
is used for. Updates then arrive through Settings › About › Updates, or the menu bar.

### From source

```sh
git clone https://github.com/BarretoDiego/altspace.git
cd altspace

./tools/setup-signing.sh   # once per Mac
./tools/install.sh         # every time you want to install or update
```

- **`tools/setup-signing.sh`** creates a self-signed code-signing identity named `AltSpace Dev` in
  your login keychain and asks for your password once to trust it. macOS ties Accessibility and
  Screen Recording grants to the app's signature. With this identity the signature stays the same
  across rebuilds, so you grant the permissions once. The key material lives in `.signing/`, which
  is git-ignored. Keep it private.
- **`tools/install.sh`** builds a release, quits a running AltSpace cleanly so it gives the native
  settings back, and copies the app to `/Applications/AltSpace.app`. It signs the app with
  `AltSpace Dev` when that identity exists (ad-hoc otherwise) and opens it.

Without installing:

```sh
./build.sh                 # release build → build/AltSpace.app (ad-hoc signed)
open build/AltSpace.app
```

An ad-hoc signature changes on every build, so macOS asks for the permissions again after each
rebuild. Use the signing identity above to avoid that.

### First run

1. A **Setup** window lists Accessibility, Screen Recording, apps that compete for the same keys
   (for example AltTab or Spacepal) and Open at login. Each row has a button and a live status.
2. Turn on **AltSpace** in System Settings › Privacy & Security › **Accessibility**, then in
   **Screen Recording**. macOS may ask you to reopen the app after the second.
3. If another switcher holds ⌥Tab, the Setup window offers to quit it.
4. The Setup window comes back on every launch while a permission is missing. You can also open it
   from the menu-bar item (Permissions).

## Usage

AltSpace lives in the menu bar. The item shows the current Space. Its menu lists your Spaces, today's
time per Space, profiles and Settings… (⌘, while an AltSpace window is in front).

### Default shortcuts

Change any of them in Settings › Shortcuts. The recorder detects conflicts, including with Snap's
shortcuts.

| Shortcut | Action |
|---|---|
| **Spaces** | |
| ⌃⌥Tab | Spaces overview. Hold ⌃⌥ and press Tab again to step; release to switch |
| ⌃⌥O | Spaces overview (toggle, works without Accessibility) |
| Mission Control key (F3) · ⌃↑ | Spaces overview, in place of Mission Control |
| ⌃Space | Quick switch by name (only while macOS's "Select the previous input source" shortcut is off) |
| ⌃⌥1 … ⌃⌥0 | Go to Space 1–10 |
| ⌃⌥← · ⌃⌥→ | Previous · next Space |
| ⌃⌥` | Back to the last Space |
| ⌃Tab | Spaces overview (off by default: browsers and IDEs use it) |
| **Windows** | |
| ⌥Tab · ⌥⇧Tab | Window switcher, forward · backward |
| ⌘Tab · ⌘⇧Tab | App switcher (replaces the system one) |
| ⌥` | Windows of the front app |
| ⌃⌥W | Find any window, on any Space |
| ⌃⌥⇧1 … ⌃⌥⇧0 | Send the front window to Space 1–10 |
| **Mission Control** | |
| ⌃↓ | App Exposé: the front app's windows |
| ⌃⌥↓ | Exposé: windows of this Space |
| ⌃⌥↑ | Exposé: every window |
| ⌃⌥M | Spaces and windows (Mission Control surface; module off by default) |
| **Apps** | |
| ⌃⌥L · Launchpad key (F4) | Launchpad |

Inside the switcher, type to search. Arrows move the selection, Return switches and ⌘↵ brings the
window to the current Space. ⌘W, ⌘M, ⌘H, ⌘Q and ⌘F close, minimize, hide, quit or full-screen the
selection. Esc cancels.

Snap ships Rectangle's default bindings: ⌥⌘←/→/↑/↓ for halves, ⌃⌥D/F/G for thirds, ⌥⌘F to maximize,
⌃⌥⌘←/→ for the next or previous display, and more. When a Snap binding and an AltSpace shortcut
collide, the Snap binding wins and Settings › Shortcuts marks the AltSpace one.

On keyboard layouts where ⌥` types an accent (US, ABC), the ⌥` default steps aside so you can still
type à, è, ù. Record it yourself to claim it anyway.

### Native takeover

With **Disable native Mission Control** on (Settings › Modules, on by default):

- the native Mission Control and App Exposé are dismissed the moment they appear, whatever opened
  them (a key, a gesture, a hot corner, a mouse button), and AltSpace's overview or Exposé opens
  instead;
- the system triggers AltSpace can answer are switched off in macOS: ⌃↑/⌃↓ (symbolic hot keys
  32/33), hot corners set to Mission Control or Application Windows, and window tiling while Snap
  is on. Trackpad gestures stay with macOS unless you turn that area on;
- every setting it changed is recorded first (`~/Library/Application Support/AltSpace/native-takeover.json`
  plus a ledger in AltSpace's defaults) and **restored exactly when AltSpace quits**. That includes
  SIGTERM and a crash: a small watchdog process restores the settings if the app dies.

To get native behaviour back:

- **Temporarily:** turn off **Disable native Mission Control** in Settings › Modules, or just one
  area under it. The original settings come back immediately.
- **For good:** quit AltSpace from its menu (Quit AltSpace).

The system settings for Show Desktop, Launchpad and the *Move left/right a space* shortcuts (⌃←/⌃→)
are never modified. Details
are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#native-takeover).

### Automation

```sh
open -g "altspace://switch/2"
open -g "altspace://rename/2?to=Design"
open -g "altspace://move-window/3"
```

The full command list and the MCP server setup are in [docs/MCP.md](docs/MCP.md).

## Uninstall

1. **Quit AltSpace** from its menu so it restores the native Mission Control settings. If it is set
   to open at login, first turn that off in Settings › General (or remove it later in System
   Settings › General › Login Items).
2. Remove the app, its data and its preferences:

   ```sh
   rm -rf /Applications/AltSpace.app
   rm -rf ~/Library/Application\ Support/AltSpace   # names, layouts, environments, settings
   rm -rf ~/Library/Logs/AltSpace                   # hotkeys.log
   defaults delete app.altspace.AltSpace            # preferences
   tccutil reset Accessibility app.altspace.AltSpace
   tccutil reset ScreenCapture app.altspace.AltSpace
   ```

3. Optional: delete the **AltSpace Dev** certificate in Keychain Access (login keychain) and the
   `.signing/` folder in your clone.

## Private APIs

AltSpace uses **undocumented** functions from Apple's private SkyLight framework
(`CGSCopyManagedDisplaySpaces`, `SLSManagedDisplaySetCurrentSpace`, `SLSProcessAssignToSpace`,
`CGSHWCaptureWindowList`, …) and private Accessibility calls. These are the same kinds of calls
long-standing tools such as AltTab rely on. This means:

- a macOS update can break a feature without warning. Moving a window to another Space is already
  limited on macOS 27 (see [docs/MOVE-WINDOWS.md](docs/MOVE-WINDOWS.md));
- AltSpace can't be distributed through the Mac App Store;
- AltSpace doesn't need root and doesn't ask you to disable SIP.

The software is provided **without warranty** (GPL-3.0 §15–16).

## FAQ and troubleshooting

<details>
<summary><b>macOS asks for the permissions again after every rebuild.</b></summary>

The build is ad-hoc signed, and an ad-hoc signature changes on every build. Run
`./tools/setup-signing.sh` once, then install with `./tools/install.sh`. If a grant is stuck (the
switch is on but nothing works), reset it and grant it again:

```sh
tccutil reset Accessibility app.altspace.AltSpace
tccutil reset ScreenCapture app.altspace.AltSpace
```
</details>

<details>
<summary><b>A shortcut does nothing.</b></summary>

- Check Settings › Permissions: shortcuts that need the event tap require Accessibility.
- Check Settings › Modules: a module that is off answers none of its shortcuts.
- Another app may own the combination. The menu-bar item and Settings › Shortcuts list shortcuts
  macOS refused to register and apps that compete for the same keys (AltTab, Spacepal, Rectangle,
  Swift Shift).
- ⌃Space stays with macOS while its "Select the previous input source" shortcut is on.
- Look at `~/Library/Logs/AltSpace/hotkeys.log`: every binding that fires or is refused leaves a
  line. For per-event traces, run `defaults write app.altspace.AltSpace log.verbose -bool true` and
  relaunch.
</details>

<details>
<summary><b>"This macOS build refused the window move."</b></summary>

macOS 27 no longer lets an app move a single window to another Space directly. AltSpace moves the
whole app when it has one window, moves the window across displays with Accessibility, or performs
a real title-bar drag. The drag needs Accessibility and the system shortcuts *Move left/right a
space* (⌃←/⌃→) turned on. See [docs/MOVE-WINDOWS.md](docs/MOVE-WINDOWS.md).
</details>

<details>
<summary><b>Mission Control or my hot corners stopped working after AltSpace crashed.</b></summary>

Relaunch AltSpace and quit it from its menu: it reconciles its records on launch and restores
on quit. The snapshot of what it changed is `~/Library/Application Support/AltSpace/native-takeover.json`.
</details>

<details>
<summary><b>How do I check what AltSpace sees?</b></summary>

```sh
/Applications/AltSpace.app/Contents/MacOS/AltSpace --doctor
```

It prints the permissions with a functional proof, the Space, window and display counts, the
registered shortcuts and the signing state. It briefly switches a Space to test the API, then
switches back. A shell-run `--doctor` inherits the terminal's permissions. The installed app's own
view is in `~/Library/Application Support/AltSpace/health.json`, refreshed every 10 s.
</details>

<details>
<summary><b>Where are the logs?</b></summary>

`~/Library/Logs/AltSpace/hotkeys.log`, rotated to `hotkeys.log.1` past 512 KB. Include an excerpt
when you [report a bug](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml).
</details>

## Contributing

Bug reports, fixes and translations are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the
[architecture overview](docs/ARCHITECTURE.md) first. This project follows the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in
[SECURITY.md](SECURITY.md). Planned work is in [ROADMAP.md](ROADMAP.md).

## License

AltSpace is free software under the **GNU General Public License v3.0 or later**
([LICENSE](LICENSE)). It adds one term under GPL §7(b), set out in [NOTICE](NOTICE). In plain words:

- you may use, study, change and share AltSpace, including commercially;
- if you distribute AltSpace or a work that contains any part of its code, you must do so under the
  GPL with the source code available, **keep the `NOTICE` file**, and show
  *"Based on AltSpace (https://github.com/BarretoDiego/altspace), licensed under GPL-3.0-or-later."*
  in your app's legal notices (its About or Credits screen);
- a project that only takes ideas from AltSpace, without copying its code, isn't bound by any of
  this.

The NOTICE and LICENSE files are authoritative. This summary isn't legal advice.

## Credits

AltSpace learned from AltTab, Rectangle, Swift Shift, spacepal-mcp and Spacepal. It copies no code,
assets or text from them. [CREDITS.md](CREDITS.md) lists each project, its license and how it was
used. Mission Control, App Exposé and ⌘Tab are Apple's. AltSpace isn't affiliated with Apple or any
of these projects.
