# AltSpace — roadmap de paridade

Levantado do site do Spacepal (1.2.25), do `Spacepal.sdef` e do `spacepal-mcp` MIT, e do site + código do AltTab (GPL-3.0). Cada linha diz o que falta e onde ela mora no código.

## Já entregue (v0.1)

- Topologia de Spaces por tela, numeração global, Space atual.
- Troca instantânea sem slide (`SLSManagedDisplaySetCurrentSpace`).
- Overview em grid com previews reais, badge "Current", número, filtro por nome/app/título.
- Nome, símbolo SF e cor por Space, persistidos em `~/Library/Application Support/AltSpace/spaces.json`.
- Rename inline, menu de contexto com cor e ícone.
- Quick switch `⌃Space`, switcher de janelas `⌃⌥F`, menu bar.
- Atalhos globais via event tap (captura combinações do sistema, como o AltTab faz).

## Spacepal — o que falta

### Ver os Spaces
- **Nomes dentro do Mission Control**: overlay de janelas sobre o Mission Control. Como: detectar Mission Control ativo (janela do Dock em tela cheia), abrir um painel `.screenSaver` com um rótulo por thumbnail, posicionado pelas `CGSCopyManagedDisplaySpaces` + frames conhecidos. Sem injeção de código no Dock.
- **Notch / hot corner / scroll** para abrir o overview: `NSEvent` global monitor de scroll + `NSTrackingArea` de canto.
- **Tempo por Space**: contador alimentado por `NSWorkspace.activeSpaceDidChangeNotification`; somar em JSON e mostrar no card e no menu.
- **Notas por Space**: campo no card e no quick switch.
- **Wallpaper por Space**: gerar imagem (logo + cor) com Core Graphics e aplicar via `NSWorkspace.setDesktopImageURL` por tela/Space; hoje o macOS não expõe "wallpaper por Space" de forma pública — o Spacepal resolve trocando ao entrar no Space (mesma técnica a usar).

### Ir e trazer
- **Voltar ao Space anterior**: `⌃⌥` + tecla dedicada, histórico em pilha.
- **Setas** para navegar entre Spaces adjacentes.
- **`⌃⇧Space`**: enviar a janela da frente para um Space escolhido pelo nome (depende de mover janela, abaixo).
- **Buscar qualquer janela e trazê-la para cá** (`⌘Return` no overview): `focus()` já troca de Space; falta o caminho "mover para o Space atual".

### Organizar
- **Mover janelas que não estão na frente** (layout restore, app rules, troca de monitor): é o item bloqueado. `SLSMoveWindowsToManagedSpace` devolve `0xB0000000` no macOS 27.3. Próximas tentativas, em ordem: (a) `CGSSpaceCreate`/`CGSSpaceDestroy` para criar o destino; (b) mover com o Space de destino ativo e a janela em foco; (c) `SLSSetWindowListWorkspace`; (d) automação via Mission Control + drag do titlebar com `CGEvent` (funciona em qualquer versão, é o que apps comerciais fazem como fallback).
- **Restaurar layout** após restart/troca de monitor: salvar `{space, app, título, frame}` e reaplicar quando a topologia mudar (`CGDisplayRegisterReconfigurationCallback`).
- **App rules / Space Lock**: quando um app abre janela em outro Space, trazer de volta.
- **Automações ao entrar no Space**: abrir apps/URLs, rodar Shortcut via `NSAppleScript`/`shortcuts`.
- **Perfis e templates**: conjuntos de nome/cor/ícone aplicados de uma vez.

### Agentes de IA
- **Badge Waiting/Done por Space**: ler os hooks do Claude Code/Codex/Gemini (mesmos arquivos que o `spacepal-mcp` lê: `~/.claude/projects/...`, sessões por pid/cwd) e marcar o card; `⌃⌥J` salta para o terminal da sessão que espera.
- **Abrir links no Space do projeto**: interceptar `open` por URL/app e direcionar.
- **MCP server próprio**: reimplementar o `spacepal-mcp` (MIT, 0.13.1) falando com este app por um esquema `altspace://` equivalente (`overview`, `next`, `previous`, `rename`, `move-window/<n>`, `tidy/scan`, `session-save`, ...). O contrato está todo em `_research/spacepal-mcp/index.js`.
- **AppleScript**: publicar um `.sdef` próprio (`switch to space`, `rename space`, `move window to space`, propriedades `space names` / `current space name`).

### Extras
- Raycast extension, Shortcuts actions, `altspace://` deep links.
- Ícone do app, onboarding, i18n (pt-BR/en).

## AltTab — o que falta

- **Hold para ciclar**: hoje é toggle (abre, navega, Enter). O AltTab Cicla enquanto `⌥` está pressionado (`keyUp` do modificador confirma) — implementar no event tap com estado de sessão.
- **Estilos**: miniaturas (feito), ícones de apps, lista compacta de títulos.
- **Painel de preview** em tamanho real da janela selecionada.
- **Badges de estado**: minimizada, oculta, em outro Space (parcial: já mostramos o nome do Space).
- **Busca por título/app** no switcher (feito no filtro).
- **Preferências por atalho**: ordem, tema (claro/escuro/vidro), tamanho do grid, colunas.
- **Excluir apps/janelas** das listas; "mostrar só janelas deste Space".
- **Múltiplos atalhos** (`⌥Tab`, `⌥` + `` ` ``, `⌘Tab` opcional) e reversão com `⇧`.

## Ordem sugerida

1. Permissões + instalação em `/Applications` (TCC estável).
2. Desbloquear mover janela (spike (a)–(d)); sem isso, metade do roadmap do Spacepal não existe.
3. Overview: tempo/notas por Space, setas, Space anterior, banner de permissão já feito.
4. AltTab: hold-to-cycle + estilos + preview.
5. Mission Control names overlay.
6. Salvar/restaurar layout + app rules.
7. MCP server + AppleScript + agent badges.
