# altspace-mcp

A local [MCP](https://modelcontextprotocol.io) server for [AltSpace](../README.md). It gives any
MCP client (Claude Code, Codex, Gemini CLI, Cursor, Claude Desktop) control of this Mac's Spaces:
list, switch, rename, colour and annotate them, see their windows, move the front window and open
links.

It runs over stdio with no network access. It reads
`~/Library/Application Support/AltSpace/state.json` and sends commands with
`open -g "altspace://..."`. **AltSpace must be running.**

## Install

Replace `/path/to/altspace` with the path to your clone of the repository, then install the
dependencies once:

```sh
cd /path/to/altspace/mcp && npm ci
```

```sh
# Claude Code
claude mcp add altspace -- node /path/to/altspace/mcp/index.js

# Codex
codex mcp add altspace -- node /path/to/altspace/mcp/index.js

# Gemini CLI
gemini mcp add altspace node /path/to/altspace/mcp/index.js
```

Cursor (`~/.cursor/mcp.json`) and Claude Desktop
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

The package is not on npm yet. Once it is, `npx -y altspace-mcp` will replace
`node /path/to/.../index.js`.

Step-by-step setup for all five clients, the URL scheme and the `state.json` format are in
[`../docs/MCP.md`](../docs/MCP.md).

## Tools

`list_spaces`, `current_space`, `switch_space`, `next_space`, `previous_space`, `last_space`,
`rename_space`, `set_space_color`, `set_space_symbol`, `set_space_note`, `show_overview`,
`list_windows`, `focus_window`, `move_window`, `open_url`, `space_summary`.

Tool descriptions and messages are currently in Portuguese. Translating them to English is on the
[roadmap](../ROADMAP.md).

## Test

```sh
npm ci
npm test
```

`test/driver.mjs` calls every tool directly, without an MCP client, against a fixture
`state.json`. `test/smoke.mjs` starts the server over stdio and checks the protocol. Neither needs
AltSpace running: in test mode, commands are recorded as URLs instead of being passed to `open`.

Test-only environment variables: `ALTSPACE_SUPPORT_DIR` (fixture directory) and
`ALTSPACE_DRY_RUN=1` (never runs `open`).

## License

GPL-3.0-or-later, like the rest of AltSpace. See [`../LICENSE`](../LICENSE) and
[`../NOTICE`](../NOTICE).
