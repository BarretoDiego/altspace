# MCP server and URL scheme

AltSpace can be driven from scripts, launchers and AI assistants in two ways:

- the **`altspace://` URL scheme**, handled by the app itself;
- **`altspace-mcp`**, a local [Model Context Protocol](https://modelcontextprotocol.io) server
  that lets an MCP client (Claude Code, Codex, Gemini CLI, Cursor, Claude Desktop, …) list,
  switch, rename and colour Spaces, see their windows and move the front window.

Both are local. Nothing goes over the network.

## URL scheme

Send a link with `open -g "altspace://…"`. The `-g` keeps the app that sent it in front. Values are
percent-encoded with `%20` for spaces (not `+`) and `%23` for `#`. A Space argument is a global
number (1 = leftmost on the first display, continuing across displays) or a name.

| Link | Effect |
|---|---|
| `switch/<n or name>` | Go to a Space |
| `next` · `previous` · `back` | Next or previous Space on the active display · the last Space |
| `overview` · `quick` · `windows` | Toggle the Spaces overview · quick switch · window switcher |
| `expose` · `expose/space` · `expose/all` | Exposé: front app · this Space · every window |
| `mission-control` | Toggle the Mission Control surface |
| `launchpad` | Toggle Launchpad |
| `settings[/<page>]` · `setup` | Open Settings (optionally a page) · the Setup window |
| `rename/<n>?to=<name>` | Rename a Space (`to=` empty restores the default name) |
| `color/<n>?to=%23RRGGBB` | Set a Space's colour (`to=` empty returns it to the palette) |
| `symbol/<n>?to=<SF Symbol>` | Set a Space's icon (`to=` empty removes it) |
| `note/<n>?to=<text>` | Set a Space's note |
| `move-window/<n or next or previous>` | Move the front window to a Space |
| `move-window/<n>?pid=<pid>&title=<text>&follow=1` | Move a specific window; `follow=1` switches to the destination |
| `focus-window?pid=<pid>&title=<text>` | Go to a window's Space and raise it |
| `open-url?url=<url>` | Open an http(s) link in a new window on the current Space |
| `space/new` | Add a desktop on the display under the pointer |
| `space/remove/<n>` | Remove a desktop (asks for confirmation) |
| `snap/<action>` | Snap the front window: `left-half`, `top-right`, `maximize`, `next-display`, … (needs the Snap module) |
| `snap-preset/<id or name>` | Apply a Snap preset |
| `environment/apply/<name or id>` · `environment/evaluate` | Apply an environment · re-match the connected displays |
| `environment/save/<name>` · `environment/update/<name or id>` | Save the current windows as an environment · overwrite one |
| `save-layout` · `restore-layout` | Save · restore the window layout for the current monitor arrangement |

Unknown or malformed links are ignored. Any web page can fire a custom URL, so links that overwrite
or destroy data (`save-layout`, `environment/save|update`, `space/remove/<n>?force=1`) show a
confirmation unless they carry the per-install token:

```sh
TOKEN=$(defaults read app.altspace.AltSpace commands.token)
open -g "altspace://save-layout?token=$TOKEN"
```

Without the token, `space/remove/<n>?force=1` falls back to the normal confirmed removal.

## State file

The app mirrors what it knows to `~/Library/Application Support/AltSpace/state.json`. It rewrites
the file on every refresh (at most twice a second), atomically. This is the read side of the
integration:

```json
{
  "current": "Design",
  "displays": [
    {
      "uuid": "…", "name": "Built-in Retina Display",
      "spaces": [
        {
          "id": 5, "number": 1, "name": "Design", "symbol": "paintbrush", "color": "#5C9EFF",
          "note": "", "isCurrent": true, "isFullscreen": false,
          "apps": ["Figma", "Safari"],
          "windows": [ { "pid": 123, "app": "Safari", "title": "…" } ]
        }
      ]
    }
  ]
}
```

Window titles need Screen Recording permission. Without it, titles may be empty.

## MCP server

- Code: [`mcp/`](../mcp)
- Requirements: macOS 14+, Node.js 18+, AltSpace running
- Transport: stdio. It reads `state.json` and sends each command as `open -g "altspace://…"`.

### Tools

| Tool | Link sent | Reads |
|---|---|---|
| `list_spaces` | — | `state.json` |
| `current_space` | — | `state.json` |
| `switch_space` | `switch/<n or name>`, `next`, `previous` or `back` | `state.json` (resolves the name and confirms) |
| `next_space` · `previous_space` · `last_space` | `next` · `previous` · `back` | `state.json` (confirms) |
| `rename_space` | `rename/<n>?to=<name>` | `state.json` |
| `set_space_color` | `color/<n>?to=<#RRGGBB>` | `state.json` |
| `set_space_symbol` | `symbol/<n>?to=<SF Symbol>` | `state.json` |
| `set_space_note` | `note/<n>?to=<text>` | `state.json` |
| `show_overview` | `overview` | — |
| `list_windows` | — | `state.json` |
| `focus_window` | `switch/<n>` when needed, then `open -a <app>` | `state.json` |
| `move_window` | `move-window/<n>`, `move-window/next` or `move-window/previous` | `state.json` (confirms when it can) |
| `open_url` | `open-url?url=<url>` | `state.json` |
| `space_summary` | — | `state.json` |

`list_spaces`, `current_space`, `list_windows` and `space_summary` are annotated read-only.

> [!NOTE]
> The server's tool descriptions and messages are currently written in Portuguese. MCP clients
> handle them fine, and an English version is on the [roadmap](../ROADMAP.md).

### Behaviour

- **Commands are fire-and-forget.** The server learns the outcome only from `state.json`. Space
  changes are confirmed by polling for up to 2.5 s. When the change can't be confirmed, the answer
  says so instead of claiming success.
- **Name or number.** `space` takes a global number or a case-insensitive name. A prefix is
  accepted when it is unambiguous.
- **Several displays.** `current_space` lists one current Space per display. Tools that act on "the
  current Space" use the first display's, as the app does.
- **`focus_window` activates the app, not the exact window.** It switches to the window's Space and
  activates the app. If that app has several windows there, macOS brings its most recent one
  forward, and the answer says so. (The app's own `focus-window` link can raise an exact window. The
  server doesn't use it yet.)
- **`move_window`** depends on the window-move strategies described in
  [MOVE-WINDOWS.md](MOVE-WINDOWS.md). The server reports when the move doesn't show up in
  `state.json`.
- **Errors are messages, not exceptions:** the app isn't running, the state hasn't been written yet,
  the JSON was half-written (retried three times), or the Space doesn't exist.

### Install

Replace `/path/to/altspace` with your clone. Once the package is published to npm,
`npx -y altspace-mcp` will replace `node /path/to/altspace/mcp/index.js`.

```sh
cd /path/to/altspace/mcp && npm ci
```

**Claude Code**

```sh
claude mcp add altspace -- node /path/to/altspace/mcp/index.js
```

Check with `claude mcp list`, or `/mcp` inside a session.

**Codex**

```sh
codex mcp add altspace -- node /path/to/altspace/mcp/index.js
```

Check with `codex mcp list`. The entry is written to `~/.codex/config.toml`.

**Gemini CLI**

```sh
gemini mcp add altspace node /path/to/altspace/mcp/index.js
```

Check with `gemini mcp list`. Add `--scope user` to make it available in every project.

**Cursor** (`~/.cursor/mcp.json`, or `.cursor/mcp.json` in a project) and **Claude Desktop**
(`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "altspace": {
      "command": "node",
      "args": ["/path/to/altspace/mcp/index.js"]
    }
  }
}
```

Restart the client afterwards.

### Testing without a client

```sh
cd mcp
npm ci
npm test
```

`test/driver.mjs` calls all 16 tools directly against a fixture `state.json`, checks the exact link
each command would send, and covers the error paths. `test/smoke.mjs` starts the server over stdio
with the MCP SDK and checks the tool list, annotations, instructions and the friendly error when the
app isn't running. Neither needs the app: with `ALTSPACE_DRY_RUN=1` no `open` is executed, and
`ALTSPACE_SUPPORT_DIR` points the server at a fixture directory.

### Privacy

The server makes no network calls and has no telemetry. Space names, window titles and notes go
only to the MCP client that started it.
