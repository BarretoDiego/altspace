# MCP do AltSpace

O `altspace-mcp` deixa qualquer cliente MCP controlar os Spaces deste Mac pelo app
AltSpace. Roda local, por stdio, sem rede: lê
`~/Library/Application Support/AltSpace/state.json` e envia cada comando como
`open -g "altspace://..."`. O `-g` impede que o app roube o foco de quem chamou.

- Código: [`mcp/`](../mcp)
- Requisitos: macOS 14+, Node 18+, AltSpace aberto
- Instalação: seção [Instalar](#instalar) abaixo

## Ferramentas

| Ferramenta | Comando `altspace://` enviado | Arquivo lido |
|---|---|---|
| `list_spaces` | — | `state.json` |
| `current_space` | — | `state.json` |
| `switch_space` | `switch/<número ou nome>`, `next`, `previous` ou `back` conforme o argumento | `state.json` (resolve o nome e confirma) |
| `next_space` | `next` | `state.json` (confirma) |
| `previous_space` | `previous` | `state.json` (confirma) |
| `last_space` | `back` | `state.json` (confirma) |
| `rename_space` | `rename/<n>?to=<nome>` | `state.json` (nome e número) |
| `set_space_color` | `color/<n>?to=<#RRGGBB>` (`to=` vazio volta à paleta) | `state.json` |
| `set_space_symbol` | `symbol/<n>?to=<SF Symbol>` (`to=` vazio remove) | `state.json` |
| `set_space_note` | `note/<n>?to=<texto>` (`to=` vazio remove) | `state.json` |
| `show_overview` | `overview` | — |
| `list_windows` | — | `state.json` |
| `focus_window` | `switch/<n>` quando o Space não é o atual, depois `open -a <app>` | `state.json` |
| `move_window` | `move-window/<n>` ou `move-window/next` / `move-window/previous` | `state.json` (confirma quando consegue) |
| `open_url` | `open-url?url=<url>` | `state.json` (só para dizer o Space atual) |
| `space_summary` | — | `state.json` |

Valores vão percent-encoded com `%20` (nunca `+`), inclusive `%23` para o `#` da cor.

O `spaces.json` (nome, ícone, cor e nota que o usuário definiu) é escrito pelo app e não é
lido pelo servidor; o estado consolidado vem todo de `state.json`.

Os comandos `altspace://windows` (switcher de janelas) e `altspace://quick` (quick switch)
existem no app mas ficam fora deste servidor: abrir o switcher não muda nada por si só e o
quick switch é interativo. `show_overview` cobre o caso de uso de mostrar a grade.

## Comportamento

- **Tudo é comando cego.** O MCP só sabe o efeito pelo `state.json`, que o app reescreve
  ao trocar de Space ou quando um painel está aberto. Troca de Space é confirmada por
  polling de até 2,5 s; quando não confirma, a resposta diz isso em vez de inventar sucesso.
- **Nome ou número.** `space` aceita número global (1 = mais à esquerda na primeira tela,
  seguindo as telas) ou nome sem diferenciar maiúsculas. Prefixo só é aceito quando não há
  ambiguidade.
- **Várias telas.** `current_space` lista um Space atual por tela. As ferramentas que agem
  "no Space atual" usam o da primeira tela, como o app.
- **`focus_window` ativa o app, não a janela exata.** O contrato do app não tem comando de
  levantar janela; o MCP troca para o Space da janela e ativa o app. Se houver várias janelas
  do mesmo app ali, o macOS traz a mais recente e a resposta avisa.
- **Erros nunca viram exceção crua.** App fechado: "AltSpace não está rodando…". Estado ainda
  não escrito: pede para tentar de novo. JSON pela metade (leitura concorrente): três
  tentativas e uma mensagem clara. Space inexistente: lista o que fazer.

## Instalar

Troque `/caminho/para/spacepal-clone` pelo caminho real do repositório. Depois de publicado
no npm, troque `node /caminho/para/spacepal-clone/mcp/index.js` por `npx -y altspace-mcp`.

### Claude Code

```sh
claude mcp add altspace -- node /caminho/para/spacepal-clone/mcp/index.js
```

Confira com `claude mcp list` e, dentro de uma sessão, `/mcp`.

### Codex

```sh
codex mcp add altspace -- node /caminho/para/spacepal-clone/mcp/index.js
```

Confira com `codex mcp list`. O comando grava em `~/.codex/config.toml`.

### Gemini CLI

```sh
gemini mcp add altspace node /caminho/para/spacepal-clone/mcp/index.js
```

Confira com `gemini mcp list`. Para valer em todos os projetos, acrescente `--scope user`.

### Cursor

Edite `~/.cursor/mcp.json` (ou `.cursor/mcp.json` no projeto):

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

Reinicie o Cursor e confira em Settings → MCP.

### Claude Desktop

Edite `~/Library/Application Support/Claude/claude_desktop_config.json` e reinicie o Claude:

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

## Testar sem cliente MCP

```sh
cd mcp
npm install
npm test
```

`test/driver.mjs` chama as 16 ferramentas direto contra um `state.json` de fixture e imprime
cada resultado, conferindo também a URL exata de cada comando. `test/smoke.mjs` sobe o
servidor por stdio com o SDK e verifica lista de ferramentas, annotations, instruções e o
erro amigável sem o app. Em modo de teste (`ALTSPACE_DRY_RUN=1`) nenhum `open` é executado;
`ALTSPACE_SUPPORT_DIR` aponta para o diretório de fixture.

## O que o app precisa garantir

1. **`state.json` no caminho e formato do contrato** — `current`, `displays[].{uuid,name}` e
   `spaces[].{id,number,name,symbol,color,note,isCurrent,isFullscreen,apps,windows[]}`, com
   `windows[]` = `{pid, app, title}`. Escrita atômica (o servidor tolera JSON truncado, mas
   escritas atômicas evitam a janela).
2. **Reescrever `state.json` depois de renomear, colorir, trocar ícone ou nota.** Hoje
   `CommandRouter.route()` chama `model.refresh()` antes de agir, então o estado fica um
   comando atrasado: `list_spaces` só vê o novo nome na próxima ação. Escreva o estado também
   depois de `Store.rename/setColor/setSymbol/setNote` (ou chame `writeStateFile()`), senão
   `list_spaces` e `space_summary` mentem logo após essas ações.
3. **`?to=` em `rename`, `color`, `symbol` e `note`**, com o valor percent-decoded (o servidor
   manda `%20`, `%23` e UTF-8). Não usar `+` como espaço.
4. **`switch/<número>` com o número global** que `state.json` publica; nome com espaço
   (`switch/Design%20Lab`) também precisa resolver.
5. **`open -g` não deve ativar o app nem abrir janela de licença/erro** por cima do cliente.
6. **Opcional:** um `altspace://focus-window?pid=<pid>&title=<trecho>` elevaria a janela
   exata; sem ele, `focus_window` troca de Space e ativa o app.
7. **`move-window`**: o retorno 0xB0000000 documentado no README do app significa que a API
   recusa em algumas versões. O MCP confirma pelo `state.json` quando o movimento aparece e
   avisa quando não aparece — não é um bug do servidor.

## Privacidade

Nenhuma chamada de rede. Nomes de Space, títulos de janela e notas só vão para o cliente MCP
que iniciou o servidor; não são enviados a lugar nenhum pelo servidor. Sem telemetria.
