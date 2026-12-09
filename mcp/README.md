# altspace-mcp

Servidor MCP local para o [AltSpace](../../README.md): dá a qualquer cliente MCP
(Claude Code, Codex, Gemini CLI, Cursor, Claude Desktop) controle dos Spaces deste Mac —
listar, trocar, renomear, colorir, anotar, ver janelas, mover a janela da frente e abrir links.

Roda por stdio, sem rede. Lê `~/Library/Application Support/AltSpace/state.json` e manda
comandos por `open -g "altspace://..."`. Precisa do app AltSpace aberto.

## Instalar

Troque `/caminho/para/spacepal-clone` pelo caminho real do repositório.

```sh
# Claude Code
claude mcp add altspace -- node /caminho/para/spacepal-clone/mcp/index.js

# Codex
codex mcp add altspace -- node /caminho/para/spacepal-clone/mcp/index.js

# Gemini CLI
gemini mcp add altspace node /caminho/para/spacepal-clone/mcp/index.js
```

Cursor (`~/.cursor/mcp.json`) e Claude Desktop
(`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "altspace": {
      "command": "node",
      "args": ["/caminho/para/spacepal-clone/mcp/index.js"]
    }
  }
}
```

Depois de publicado no npm, troque `node /caminho/.../index.js` por `npx -y altspace-mcp`.

Passo a passo detalhado dos cinco clientes: [`../docs/MCP.md`](../docs/MCP.md).

## Ferramentas

`list_spaces`, `current_space`, `switch_space`, `next_space`, `previous_space`,
`last_space`, `rename_space`, `set_space_color`, `set_space_symbol`, `set_space_note`,
`show_overview`, `list_windows`, `focus_window`, `move_window`, `open_url`,
`space_summary`.

## Testar

```sh
npm install
npm test
```

`test/driver.mjs` chama todas as ferramentas direto, sem cliente MCP, contra um `state.json`
de fixture; `test/smoke.mjs` sobe o servidor por stdio e confere o protocolo. Nenhum dos dois
precisa do app aberto: em modo de teste os comandos viram URLs registradas, não `open`.

Variáveis usadas só por teste: `ALTSPACE_SUPPORT_DIR` (diretório de fixture) e
`ALTSPACE_DRY_RUN=1` (não executa `open`).

Licença MIT.
