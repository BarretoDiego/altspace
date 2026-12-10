# Credits and third-party notices

AltSpace is licensed under GPL-3.0-or-later (see [LICENSE](LICENSE) and [NOTICE](NOTICE)). This
file lists every project AltSpace used as a reference, and whether any of its code is included.

**Project rule:** third-party code is included only when its license allows it and is compatible
with GPL-3.0. Each copied or adapted piece keeps the original copyright notice in the file and gets
a row in this table. Projects without a compatible license are used only as a behavioural
reference: no code, text, icons or artwork are copied.

| Project | License | How AltSpace uses it | Code copied? |
|---|---|---|---|
| [AltTab](https://github.com/lwouis/alt-tab-macos) | GPL-3.0 | Behavioural reference for the window switcher and for SkyLight function signatures | No, so far |
| [Rectangle](https://github.com/rxhanson/Rectangle) | MIT | Behavioural reference for the Snap module. Interoperability facts (preference key names, numeric action IDs, default shortcuts) are used to import a person's existing Rectangle settings, in `WindowModules.swift` | No |
| [Swift Shift](https://github.com/pablopunk/SwiftShift) | MIT | Behavioural reference for the Drag module. Preference key names are used to import a person's existing settings | No |
| [spacepal-mcp](https://github.com/HalberdLLC/spacepal-mcp) | MIT | Shape of the MCP tools and the URL-scheme contract, reimplemented in `mcp/` | No, so far |
| [Spacepal](https://getspacepal.com) | Proprietary | Feature inspiration (public documentation, scripting dictionary, observed behaviour) | **Never.** Its binary, assets, icons and text may not be used |

User-interface inspiration also comes from macOS Mission Control, App Exposé and ⌘Tab (Apple).
AltSpace uses no Apple assets beyond the APIs and SF Symbols that Apple provides to apps.

If you contribute code derived from another project, add it to this table in the same pull
request. [CONTRIBUTING.md](CONTRIBUTING.md#third-party-code) explains how.
