# Security policy

## Reporting a vulnerability

Please **do not** open a public issue for a security problem.

Report it privately through GitHub's private vulnerability reporting:
**[Report a vulnerability](https://github.com/BarretoDiego/altspace/security/advisories/new)**
(repository › Security › Advisories › Report a vulnerability).

Include what you found, the steps to reproduce it, the macOS version, and the AltSpace version or
commit. A proof of concept helps, but please keep it minimal and don't include anyone's personal
data.

You should get a first reply within a few days. Once a fix is ready, it ships and the advisory is
published, crediting you unless you'd rather stay anonymous.

## Supported versions

AltSpace is pre-1.0. Only the latest release and the `main` branch get security fixes.

## What's in scope

AltSpace runs with Accessibility (it can read and control other apps' windows and see keystrokes
through its event tap) and Screen Recording (it captures window images). Problems that let
another process, a web page or a link abuse those grants are the most important to report.
Examples:

- **The `altspace://` URL scheme.** Any web page or app can open these links. Data-changing
  commands must either carry the per-install token (`commands.token`) or ask the person first.
  A way around that, or a way to read the token without local user access, is a vulnerability.
- **The MCP server (`mcp/`).** It runs locally over stdio and drives AltSpace through the URL
  scheme. Anything that lets it act beyond its documented tools, or leak window data beyond what
  they return, is in scope.
- **Native takeover.** AltSpace changes system preferences (hot corners, Mission Control
  shortcuts, window tiling) and restores them. A way to leave the system permanently changed, or
  to make it write unexpected values, is in scope.
- **Local files.** AltSpace writes state, logs and captures under
  `~/Library/Application Support/AltSpace/` and `~/Library/Logs/AltSpace/`. Unsafe permissions,
  symlink attacks, or sensitive data written where it shouldn't be are in scope.
- **Keystroke handling.** The event tap must never record or log typed text. Anything that leaks
  keystrokes is in scope.

## Out of scope

- Behaviour that needs an attacker who already has your user account, your unlocked session or
  administrator rights.
- AltSpace using undocumented macOS APIs (SkyLight/CGS). That's a known design choice; see
  [Private APIs](README.md#private-apis). A memory-safety bug triggered through them is still in
  scope.
- Builds you modified yourself, or bugs in macOS itself (report those to Apple).
