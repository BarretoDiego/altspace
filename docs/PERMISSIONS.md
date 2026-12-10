# Permissions

AltSpace needs two macOS privacy permissions. Neither can be granted by code: macOS requires a
person to click, on purpose. What the app does is **ask, explain, detect and prove** each one.

| Permission | Used for | How the app asks | How the app proves it |
|---|---|---|---|
| **Accessibility** | The event tap that claims system-owned shortcuts (⌥Tab, ⌘Tab, ⌥⇧Tab, ⌃↑, ⌃↓, ⌃Space, the Mission Control and Launchpad keys). Reading and moving windows: switcher actions, Snap, Drag, cross-Space moves. Adding and removing desktops through Mission Control's Spaces bar. | `AXIsProcessTrustedWithOptions` plus a link to the right System Settings pane | reads Finder's windows through AX and checks for an answer |
| **Screen Recording** | Live window previews in the overview, the switcher, Exposé and the Space change animation | `CGRequestScreenCaptureAccess` plus a link | captures a real window with `CGSHWCaptureWindowList` and checks its size |

Optional:

- **Notifications.** Environments can show a banner ("Apply Home?"). macOS asks the first time one
  is shown.
- **Open at login.** Registered with `SMAppService`. It can be turned on in the Setup window or in
  Settings › General.
- `--doctor` also probes **Automation** (System Events), which no current feature needs.

Without Accessibility, the menu bar, the panels and every Carbon shortcut (⌃⌥1…0, ⌃⌥O, ⌃⌥W,
⌃⌥L, …) still work. Without Screen Recording, cards show app icons instead of previews and nothing
else changes.

## Checking the real state

A switch in System Settings can read "on" while the WindowServer still refuses. Settings ›
Permissions shows each permission with its functional proof, and so does:

```sh
/Applications/AltSpace.app/Contents/MacOS/AltSpace --doctor
```

`--doctor` run from a terminal inherits **the terminal's** permissions. What the installed app itself
sees is written every 10 s to `~/Library/Application Support/AltSpace/health.json`
(`accessibility`, `eventTap`, `carbonHotKeys`, `screenRecording`, `captureWorks`, `signing`).

## Why permissions "disappear" after a rebuild

macOS (TCC) ties a grant to the app's **code-signing requirement**. An **ad-hoc** signature, which
`./build.sh` uses, pins that requirement to the binary's *cdhash*. The cdhash changes on every
build, so after each rebuild macOS sees a different app and asks again.

Two ways out:

1. **Regular use:** install with `./tools/install.sh` and don't rebuild over it. Grants last as long
   as the binary doesn't change.
2. **Development:** create a stable signing identity once with `./tools/setup-signing.sh`. It asks
   for your password to trust the certificate in the login keychain. From then on the requirement is
   `identifier "app.altspace.AltSpace" and certificate leaf = H"…"`, which **doesn't change**
   between builds, so Accessibility and Screen Recording survive every rebuild. `install.sh` picks
   the identity up automatically. Settings › Permissions and `--doctor` say which kind of signature
   is in use.

If a grant gets stuck (the switch is on but the proof fails), reset it and grant it again:

```sh
tccutil reset Accessibility app.altspace.AltSpace
tccutil reset ScreenCapture app.altspace.AltSpace
```

## First-run sequence

1. `./tools/install.sh` (or `open /Applications/AltSpace.app`).
2. The **Setup** window opens. It lists Accessibility, Screen Recording, apps that compete for the
   same shortcuts, and Open at login, each with a button and a live status (polled every 1.5 s).
3. In System Settings › Privacy & Security › **Accessibility**, turn on **AltSpace**.
4. In **Screen Recording**, turn on **AltSpace**. macOS may ask you to reopen the app.
5. If AltTab, Spacepal or another switcher is running, it takes ⌥Tab before AltSpace can. The Setup
   window offers a **Quit** button for it. Window managers (Rectangle, Swift Shift) only count while
   the AltSpace module that replaces them is on.
6. The Setup window reappears on every launch while something is missing. A rebuild can reset the
   grants, and silence would look like a broken app.

If Accessibility is revoked while AltSpace runs, it removes its event taps and gives the native
⌃↑/⌃↓ back to macOS. When the grant returns, everything is taken again without a relaunch.

## What AltSpace never asks for

- Root, disabling SIP, kernel extensions or configuration profiles.
- Network access. The MCP server talks to the app locally.
- Full Disk Access, camera, microphone, contacts or location.
