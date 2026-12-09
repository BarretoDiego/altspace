# PARITY — inventário exaustivo Spacepal × AltTab → AltSpace

Documento-fonte para os agentes de implementação. Cada linha é uma promessa verificável: se não dá para
provar que está feito, não está feito.

**Fontes usadas (todas locais e legais, nenhum binário descompilado):**

| Fonte | O que proveu |
|---|---|
| `_research/spacepal-mcp/index.js` (v0.13.1, MIT, 1576 linhas) | 34 ferramentas MCP, 2 prompts, o esquema `spacepal://` completo, os formatos lidos/esperados de `state.json`, `spaces.json`, `stats.json`, `tidy*.json`, `terminals.json`, `profiles.json` |
| `/Applications/Spacepal.app/.../spacepal-skill.md` | fluxo `/spacepal`, regras de tidy, papéis de wallpaper/project |
| `/Applications/Spacepal.app/.../Spacepal.sdef` | dicionário AppleScript público: 3 propriedades, 7 comandos |
| `/Applications/Spacepal.app/.../Changelog.json` (34 versões, 1.0.0→1.2.25) | features que o site não lista (Bring Here, recent, marks, private apps, AI usage, etc.) |
| `~/Library/Application Support/Spacepal/*.json`, `Layouts/*.json` | formato real de `state.json`, `stats.json`, `tidy.json`, `ai-usage.json`, layouts |
| `_research/alt-tab-macos` (11.11.0, GPL-3.0, **somente leitura**) | semântica exata de hold-to-cycle, estilos, preferências, badges, busca, exceções |
| `getspacepal.com` (`/`, `/features/*`, `/help/`, `/docs/`, `/templates/`, `/integrations/`) | catálogo de 42 features, tabela de atalhos, URL scheme, AppleScript, API local |
| `alt-tab.app/pt-br/` | catálogo de recursos e divisão Free/Pro |

> **Regra legal fixada no `docs/AGENT-CONTRACT.md`:** funcionalidade é fair game, expressão não.
> Nada de código, texto, ícone ou asset copiado do Spacepal. Nada de código do AltTab (GPL-3.0): leia,
> nunca cole. Este documento descreve **comportamento**, não implementação alheia.

## 1. Como ler

**Prioridade**
- **P0** — sem isso o altspace não substitui o original no uso diário, ou outra feature fica bloqueada.
- **P1** — paridade visível importante; pode vir depois do núcleo, mas o usuário sente falta toda semana.
- **P2** — polimento, caso raro, integração opcional, acessibilidade ampla.

**Estado (prefixo na coluna "Como reproduzir")**
- **[existe]** — já no repo e funcionando.
- **[parcial]** — existe em parte; o critério de aceite ainda falha em algum ponto.
- **[falta]** — não existe.
- **[bloqueado]** — depende de desbloquear `move(windowID:to:)` (hoje `0xB0000000`).
- **[n/a]** — o original tem, mas o AltSpace não deve ter (licença/paywall/telemetria).

**Convenções**
- "Space" = desktop do macOS; "janela da frente" = frontmost window (a que o usuário focou por último).
- Números de Space são **globais e 1-based** na ordem do Mission Control (`SpaceRef.index`), como o
  Spacepal faz (`state.json.spaces[].number`).
- Todo comando novo do app entra em **dois** lugares: `altspace://` (CommandRouter) e uma API Swift.
  Nenhuma feature é só de UI.
- Meta de latência herdada do original: troca instantânea percebida em ≤ 50 ms; `state.json` reflete a
  troca em ≤ 1,5 s (o MCP do Spacepal faz polling de 150 ms até 2,5 s).

---

## 2. Tabela mestra

Os IDs são globais. A tabela é única (ordenada por app e área) para servir de índice; o detalhe de cada
área vem nas seções seguintes.

| ID | App | Área | Feature | Comportamento do original | Como reproduzir no AltSpace | Critério de aceite | Pri |
|---|---|---|---|---|---|---|---|
| SP-001 | Spacepal | Nomes | Nome por Space | Troca "Desktop N" por nome curto (≤60 chars) no menu bar, overview, HUD e Mission Control. Nome vazio volta a "Desktop N" | **[parcial]** `Store.rename` existe, mas a chave é `displayUUID#index` (`SpaceRef.key`), então o nome anda com a posição | Renomear o Space 2 e adicionar um Space antes dele: o nome continua no mesmo Space (identidade `space.id`), não no índice | P0 |
| SP-002 | Spacepal | Nomes | Identidade do nome | Nome fica preso ao **id do Space**, não à posição; sobrevive a reordenação, logout e troca de monitor | **[falta]** migrar `Store` para chave `space.id` com fallback `displayUUID#index` para Spaces sem id estável | `spaces.json` grava `{"<spaceUUID>": {...}}`; após reordenar Spaces no Mission Control, `name(for:)` não muda | P0 |
| SP-003 | Spacepal | Nomes | Ícone SF Symbol | Símbolo por Space; vazio remove; símbolo inválido cai no default | **[existe]** `Store.setSymbol`/`symbol(for:)`, `symbolChoices` (15) | `altspace://symbol/2?to=hammer` → card/menu mostram `hammer`; `to=` vazio → `rectangle.on.rectangle` | P1 |
| SP-004 | Spacepal | Nomes | Ícone imagem (logo) | O ícone pode ser **imagem** (SVG/PNG/JPEG/PDF/ICNS): o Spacepal copia o arquivo para `Incoming/` e usa como ícone no menu bar, overview e labels do Mission Control | **[falta]** `SpaceMeta` não tem `iconFile`; adicionar `iconPath` + cópia para `Application Support/AltSpace/Icons/` | `altspace://style/2?logo=/caminho/logo.png` → ícone renderiza no card e no menu; o arquivo original pode ser apagado depois | P2 |
| SP-005 | Spacepal | Nomes | Cor por Space | `#RRGGBB`; vazio remove e cai na paleta; a cor tinge menu bar, overview, MC, wallpaper | **[existe]** `Store.setColor` + `palette` (8) + `colorChoices` | `altspace://color/3?to=%23F59E0B` → cor igual em card, menu e `state.json.displays[].spaces[].color` | P1 |
| SP-006 | Spacepal | Nomes | Nota de uma linha | ≤500 chars; aparece no HUD sob o nome, no menu (2ª linha), no overview e no `state.json` | **[parcial]** `Store.setNote` existe e o card mostra; falta no HUD e no menu | `altspace://note/2?text=Invoice%20due` → HUD ao entrar no Space 2 mostra a nota; menu mostra 2ª linha | P1 |
| SP-007 | Spacepal | Nomes | Categoria | Categoria livre (Work, Personal) agrupa Spaces com cabeçalho no overview e no menu | **[falta]** adicionar `SpaceMeta.category` e agrupamento em `OverviewView` | Dois Spaces com `category: "Work"` aparecem sob o mesmo cabeçalho; Spaces sem categoria num grupo "—" | P2 |
| SP-008 | Spacepal | Nomes | Nome automático | Space sem nome e Space fullscreen ganham nome/ícone do app dominante, até o usuário escolher um | **[falta]** em `SpacesModel.refresh`/`main`: se `meta.name == nil`, usar `windows(on:).first?.app` | Space fullscreen do Safari mostra "Safari"; ao renomear, o nome manual vence e não é sobrescrito | P1 |
| SP-009 | Spacepal | Nomes | Perguntar nome ao criar | Ao aparecer um desktop novo, pergunta "Name this new Space?"; pode ser desligado; só pergunta quando o usuário está no Space novo | **[falta]** observer de contagem de Spaces em `main.swift` → sheet em `SetupView`/`SpaceCard` | Criar desktop em Mission Control → em ≤1 s aparece o campo de nome; "Skip" não volta a perguntar para aquele id | P2 |
| SP-010 | Spacepal | Nomes | Nome de fullscreen lembrado | Space de app em fullscreen é nomeado pelo app; o nome dado pelo usuário é lembrado no próximo fullscreen daquele app | **[falta]** depende de SP-002 + persistir por `bundleID` de Spaces `isFullscreen` | Entrar/sair de fullscreen do mesmo app 2×: o nome dado na 1ª vez reaparece na 2ª | P2 |
| SP-011 | Spacepal | Nomes | Nomes no Mission Control (Pro) | Enquanto o Mission Control está aberto, o macOS expõe a Spaces Bar via Accessibility; o app desenha uma pílula com nome+ícone+cor **exatamente sobre** o label nativo, em todas as telas; some ao fechar; segue o thumbnail ao arrastar; nunca sobrepõe; alinhado em Macs com notch | **[falta]** novo `MissionControlOverlay.swift`: detectar janela do Dock em fullscreen, ler frames AX da Spaces Bar, painel `.screenSaver`/`.statusBar` com labels | Abrir Mission Control com 3 Spaces em 2 telas: 3 pílulas, uma por thumbnail, na tela certa; mover o mouse/arrastar um Space mantém a pílula colada; ao fechar, nenhuma pílula resta | P1 |
| SP-012 | Spacepal | Nomes | Nome grande no desktop | Opcional: nome (e nota) em tamanho grande **atrás** de todas as janelas, no próprio desktop | **[falta]** janela de desktop level `kCGDesktopWindowLevel` por tela | Ligar a opção mostra o nome atrás das janelas; clicar numa janela não traz o label para frente | P2 |
| SP-013 | Spacepal | Nomes | Estilos do menu bar | Nome atual; número; número+nome; só ícone; faixa com todos os Spaces como números ou bolinhas | **[parcial]** `main.swift` mostra "ícone + nome"; falta seletor de estilo | Trocar o estilo em preferências reflete no menu em ≤1 s e persiste após relaunch | P2 |
| SP-014 | Spacepal | Nomes | HUD ao trocar | Bolha curta com nome (+1ª linha da nota, cortada) ao trocar; posição topo/centro/baixo; 3 tamanhos | **[falta]** `HUD.swift`: NSPanel non-activating, fade, some em ~1,2 s | Trocar de Space mostra o HUD com nome e nota; 3 posições e 3 tamanhos configuráveis; não intercepta clique | P1 |
| SP-015 | Spacepal | Nomes | Som e fala | Som opcional quando um agente espera; nome do Space falado (VoiceOver ou fala opcional) | **[falta]** `NSSound` + `AVSpeechSynthesizer`/`NSAccessibility` | Com a opção ligada, trocar para "Mail" fala "Mail"; desligada, silêncio | P2 |
| SP-016 | Spacepal | Nomes | Sync iCloud | Nomes, ícones, cores, notas e categorias via iCloud Drive, casados por **número do desktop**, off por padrão | **[falta]** arquivo em `iCloud Drive/AltSpace/spaces.json` com merge por número | Dois Macs com o mesmo iCloud: renomear no A aparece no B em ≤30 s; conflito não perde o último edit | P2 |
| SP-017 | Spacepal | Nomes | Backup/import | Um JSON com nomes e ajustes; exportar/importar; também limpa previews | **[falta]** `Backup.swift` com `export()`/`import(url)` versionado (`version: 1`) | Exportar, apagar `spaces.json`, importar → todos os nomes/cores/notas voltam | P1 |
| SP-018 | Spacepal | Nomes | Nomes sobrevivem a display | Display desconectado/tampa fechada/wake não perde nomes; só esquece após **14 dias** longe; Space sem id mantém nome após restart | **[falta]** retenção por `space.id` com `lastSeen` em `spaces.json` | Desconectar monitor, reconectar: nomes intactos; simular 15 dias → entrada expira | P1 |
| SP-019 | Spacepal | Overview | Grid ⌥Tab (Pro) | Grid de todos os Spaces com preview ao vivo, nome, ícone, cor, nota e ícones dos apps, em todas as telas | **[existe]** `OverviewView` + `Thumbnails`; falta o hold e alguns metadados | ⌥Tab abre em ≤150 ms com preview de cada Space; sem Screen Recording cai para card de cor | P0 |
| SP-020 | Spacepal | Overview | Conteúdo do card | Preview atualizado ao visitar + timer; sem preview → card colorido com o nome; apps com janela; nota; categoria | **[parcial]** tem preview/nome/apps; falta nota, categoria e timer de refresh | Space nunca visitado mostra card de cor; após visitar, preview aparece em ≤2 s; nota visível no card | P1 |
| SP-021 | Spacepal | Overview | Overview em toda tela | Opção "Open on: Every display", cada tela com os seus Spaces; ou "Show Spaces from all displays" desligado = só uma tela | **[parcial]** `OverviewView` lista todos os Spaces juntos; falta modo por tela | Com 2 telas, escolher "Every display" abre um painel por tela, cada um só com os seus Spaces | P2 |
| SP-022 | Spacepal | Overview | Teclado do overview | `1…0` vai ao desktop; ←→↑↓ move seleção; Tab/⇧Tab passo; letras filtram (nome, nota, app, título); Return/Espaço troca; Esc limpa busca ou fecha | **[parcial]** `Panels.handle` cobre setas, Tab, Return, Esc; falta `1…0`, filtro por nota e Esc em dois estágios | Digitar "mail" seleciona o Space Mail; `1` vai ao Desktop 1; Esc limpa e um 2º Esc fecha | P0 |
| SP-023 | Spacepal | Overview | Hold para ciclar | Segurar ⌥ e apertar Tab de novo anda para o próximo Space; soltar ⌥ troca; se o atalho é baseado em ⌥ | **[parcial]** `Panels.beginOrAdvanceHold` + `onFlagsChanged` já commitam; validar repetição e Shift | Segurar ⌥, Tab 3× → seleção no 3º; soltar ⌥ troca para ele; ⇧Tab anda para trás | P0 |
| SP-024 | Spacepal | Overview | Atalho do overview | ⌥Tab, ⌃⌥Espaço, ⌥`, ⌘⌥Espaço ou F13 | **[falta]** preferência + re-registro no event tap | Trocar para F13 em preferências: F13 abre, ⌥Tab deixa de abrir | P1 |
| SP-025 | Spacepal | Overview | Abrir sem atalho | Hot corner, encostar o ponteiro no notch, tap de 4 dedos (direct) | **[falta]** `NSTrackingArea`/monitor de mouse + `TrackpadGesture` | Encostar o ponteiro no notch por 300 ms abre o overview; sair fecha | P2 |
| SP-026 | Spacepal | Overview | Renomear e menu de contexto | Duplo-clique no nome renomeia; botão direito: rename, ícone, cor, nota, categoria, ícone próprio, "Move Front Window Here", "Set Up This Space Now", "Automation and Details…" | **[parcial]** `SpaceCard` tem rename inline e menu de cor/ícone; faltam os itens de janela/automação | Botão direito num card mostra os 9 itens; "Move Front Window Here" move a janela da frente para aquele Space | P1 |
| SP-027 | Spacepal | Overview | Reordenar arrastando | Arrastar cards reordena **a visão do app** (o macOS não permite reordenar de verdade sem SIP off) | **[falta]** ordem em `spaces.json` (`order: [spaceID]`), só visual | Arrastar o card 3 para a posição 1 reordena o overview e persiste; o Mission Control real não muda | P2 |
| SP-028 | Spacepal | Overview | ⌘I / ⇧⌘C | Teclado: ⌘I abre picker de ícone, ⇧⌘C de cor; setas escolhem, Return aplica, Delete volta ao default | **[falta]** atalhos locais no painel do overview | Selecionar card e ⌘I → picker; escolher e Return → ícone muda no card e no menu | P2 |
| SP-029 | Spacepal | Overview | Arrastar app entre Spaces | Arrastar o ícone de um app de um card para outro move as janelas daquele app para o Space de destino | **[bloqueado]** depende de SP-052 (mover janela em background) | Arrastar Slack do card "Chat" para "Work" move todas as janelas do Slack; card atualiza em ≤2 s | P2 |
| SP-030 | Spacepal | Overview | New Desktop + limite | Card "+" no fim adiciona desktop; em 16 (limite do macOS por tela) explica por que não dá | **[falta]** `altspace://add-desktop` + card; mensagem no limite | Com 15 Spaces o card adiciona; com 16 vira aviso "limite de 16 por tela" e não falha em silêncio | P1 |
| SP-031 | Spacepal | Overview | Badges de não lidos | Contagem do badge do Dock (Mail 3, ponto do Slack) no Space que tem o app | **[falta]** ler `NSRunningApplication`/Dock badges (AX) e casar bundleID → Space | Slack com 2 não lidos mostra "2" no card do Space onde estão suas janelas; some ao ler | P2 |
| SP-032 | Spacepal | Overview | Checklist da nota | Se a notes file tem `- [ ]`/`- [x]`, o card mostra "3/5" e fica verde com tudo marcado | **[falta]** parse da notes file (SP-078) | Marcar a 5ª caixa no arquivo → card passa a "5/5" verde em ≤2 s | P2 |
| SP-033 | Spacepal | Overview | Fatos do projeto | Para Spaces cujo terminal roda num projeto: branch git, nº de arquivos alterados, dev servers (`localhost:3000`); clicar no servidor abre no Space | **[falta]** ler `automation.terminals[].folder` → `git` + portas; abrir com `openInNewWindow` | Space com repo mostra `main · 2 changed · localhost:3000`; clicar abre nova janela do browser naquele Space | P2 |
| SP-034 | Spacepal | Overview | Private apps | Apps escolhidos nunca aparecem em preview, nem em memória, nem em disco | **[falta]** lista de bundleIDs em preferências, filtrada em `Thumbnails` | Colocar o app X na lista: preview do Space com X mostra só as outras janelas e nenhum arquivo novo em `Thumbnails/` | P2 |
| SP-035 | Spacepal | Overview | Previews: captura e opções | Captura ao visitar + refresh periódico configurável; "Hide empty", "Hide fullscreen", "Show all displays"; "Clear All Previews" apaga os arquivos | **[parcial]** captura sob demanda; faltam hide empty/fullscreen e clear | Com "Hide empty" ligado, Space sem janela não aparece; "Clear" esvazia `Thumbnails/` | P1 |
| SP-036 | Spacepal | Troca | Instantânea ⌃⌥1…0 | Vai ao Desktop 1–10 sem slide; apertar o atalho do Space em que já está volta ao anterior (flip-flop) | **[parcial]** `CarbonHotKeys` + `CGS.switchTo` trocam sem slide; falta o flip-flop (hoje re-troca para o mesmo Space) | `⌃⌥2` com 3 Spaces troca em ≤50 ms; `⌃⌥2` de novo volta ao 1; sem animação (3 frames iguais) | P0 |
| SP-037 | Spacepal | Troca | Próximo/anterior | ⌃⌥← / ⌃⌥→; com ⇧ leva a janela da frente junto | **[existe]** troca; **[bloqueado]** variante com ⇧ | `⌃⌥→` vai ao vizinho da direita; `⌃⌥⇧→` move a janela da frente e o Space segue (se "follow" ligado) | P0 |
| SP-038 | Spacepal | Troca | Grid ↑/↓ | Com colunas configuradas (2–6), ⌃⌥↑/↓ anda uma linha; com 3 colunas, do 2 vai ao 5 | **[falta]** preferência `columns` + cálculo em `SpacesModel.step` | Com 3 colunas, `⌃⌥↓` do Space 2 leva ao 5; com 1 coluna, ↓ = → | P2 |
| SP-039 | Spacepal | Troca | Último Space | ⌃⌥` volta ao Space anterior | **[parcial]** `goBack()` existe em `CommandRouter`/`SpacesModel`; falta hotkey | `⌃⌥1`, `⌃⌥3`, `⌃⌥\`` → volta ao 1; segunda vez alterna | P0 |
| SP-040 | Spacepal | Troca | Spaces recentes | `spacepal://recent` volta 1; reabrir em ≤1,5 s continua voltando, tipo ⌘Tab; menu lista os recentes | **[falta]** pilha de recentes com timestamp + rota `recent` | 3 `recent` em <1,5 s percorrem 3 Spaces na ordem inversa; parar 2 s reinicia a cadeia | P1 |
| SP-041 | Spacepal | Troca | Opções de navegação | Wrap nos fins (on), pular Spaces vazios, desligar prev/next/last, "up/down move by 2–6" | **[falta]** 4 flags em preferências aplicadas em `step` | Desligar wrap: `⌃⌥→` no último não vai ao primeiro; ligar skip empty: pula Space sem janela | P1 |
| SP-042 | Spacepal | Troca | Modificador configurável | ⌃⌥ (default), ⌃⌘, ⌥⌘, os três, ou Off; ⇧ sempre move; conflitos listados em "Conflicts" | **[parcial]** `CarbonHotKeys.control + option` fixo; `Permissions.conflicts` existe | Trocar para ⌃⌘: ⌃⌥1 deixa de funcionar, ⌃⌘1 funciona; conflito com outro app aparece listado | P1 |
| SP-043 | Spacepal | Troca | Instant vs classic | Instantâneo por padrão; se falhar, cai no "Switch to Desktop N" do sistema; escolha manual em Settings > General > Switching | **[falta]** fallback via `CGEvent` de ⌃1..⌃0 quando `switchTo` != 0 | Forçar falha do `SLSManagedDisplaySetCurrentSpace` → ainda troca pelo método clássico e loga o fallback | P1 |
| SP-044 | Spacepal | Troca | Quick Switch ⌃Space | Caixa tipo Spotlight: digitar parte do nome, Return vai; ranking estilo Spotlight (prefixo primeiro) | **[existe]** `QuickSwitchView` + `⌃Space`; **[parcial]** ranking | "mai" lista "Mail" antes de "Gmail"; Return vai ao 1º; Esc fecha sem trocar | P0 |
| SP-045 | Spacepal | Troca | Quick Move ⌃⇧Space | Mesma caixa para a janela da frente; Return move a janela para o Space escolhido | **[parcial]** existe quick switch; a variante de mover depende de SP-052 | `⌃⇧Space`, digitar "Work", Return → janela da frente vai ao Space Work e o usuário fica | P1 |
| SP-046 | Spacepal | Troca | Modo de entrada da busca | Três estilos por atalho: Focus (solta e vai), Hold (solta não faz nada; Return confirma), Search (abre já buscando) | **[falta]** ver AT-002..004 para a semântica exata a copiar | Com estilo Hold, soltar ⌥ não troca; Return troca. Com Search, o campo já vem focado e digitando filtra | P1 |
| SP-047 | Spacepal | Busca | Buscar qualquer janela ⌃⌥F | Busca em todos os Spaces por app e título; Return vai à janela; ⌘Return **traz a janela para cá**; títulos exigem Screen Recording | **[parcial]** `WindowSwitcherView` + filtro; falta Return/⌘Return distintos e o "trazer" | Buscar "invoice" acha a janela no Space 4; Return vai ao 4; ⌘Return a move para o Space atual | P0 |
| SP-048 | Spacepal | Busca | Janelas deste Space ⌃⌥W | Lista só as janelas do Space atual | **[falta]** variante filtrada do switcher | `⌃⌥W` lista exatamente as janelas de `windows(on: currentSpace)` e nenhuma de outro Space | P1 |
| SP-049 | Spacepal | Busca | Abrir app aqui ⌃⌥L | Launcher que abre o app no Space atual, não no último usado | **[falta]** `NSWorkspace.openApplication` com ativação + `move` se necessário | Escolher Safari no launcher abre a janela no Space atual; nenhuma janela nasce em outro Space | P2 |
| SP-050 | Spacepal | Busca | Scratchpad ⌃⌥/ | Mostra/esconde um app escolhido (Notas, terminal) sobre qualquer Space | **[falta]** painel flutuante com o app escolhido, toggle global | `⌃⌥/` mostra o app por cima; de novo esconde; trocar de Space mantém o estado | P2 |
| SP-051 | Spacepal | Busca | Window marks | `⌃⌥M` + letra marca a janela da frente; `⌃⌥'` + letra salta para ela de qualquer Space | **[falta]** dicionário `letra → windowID` + `focus()` | Marcar a janela A com `m`, ir ao Space 5, `⌃⌥'` `m` volta e foca A | P2 |
| SP-052 | Spacepal | Janelas | Mover janela da frente | `⌃⌥⇧1…0`, `⌃⌥⇧←/→`, menu "Move Front Window To", botão direito no overview, URL, AppleScript, Raycast; funciona em toda versão suportada (direct move ou drag da titlebar) | **[bloqueado]** `SLSMoveWindowsToManagedSpace` = `0xB0000000`; tentar (a) `CGSSpaceCreate` destino, (b) mover com destino ativo, (c) `SLSSetWindowListWorkspace`, (d) drag via `CGEvent` | `⌃⌥⇧2` com a janela X na frente: `windowSpaceMap[X]` contém o Space 2 e o frame de X não muda (±1 px) | P0 |
| SP-053 | Spacepal | Janelas | Mover janelas em background | Regras de app, Space Lock, "⌘Return traz", restore de layout e reconexão de monitor usam **só** o move direto; em versões sem suporte, as janelas ficam onde estão (e o app avisa) | **[bloqueado]** idem SP-052; expor `move(windowID:to:)` que devolve erro tipado (`unsupportedOS`, `fullscreen`, `noSuchWindow`) | Em macOS suportado, mover 2 janelas do mesmo app com `Layouts.restore` move ambas; em não suportado, retorna `unsupportedOS` e nada se move | P0 |
| SP-054 | Spacepal | Janelas | Seguir a janela | Opção "Follow a window after moving it to another Space": o usuário vai junto | **[falta]** `switchTo(space, follow: true)` já previsto na assinatura | Com follow ligado, `⌃⌥⇧2` move e troca para o 2; desligado, fica no atual | P1 |
| SP-055 | Spacepal | Janelas | Levar janela no swipe | Segurar ⌥ enquanto faz swipe para outro Space leva a janela da frente (macOS 14.0–14.4 e 26.4+) | **[bloqueado]** detectar flags ⌥ + scroll de Space e mover a frente | ⌥+swipe de 3 dedos para a direita: a janela da frente acompanha, uma vez só | P2 |
| SP-056 | Spacepal | Janelas | Place front window | Metades (left/right/top/bottom), quartos (4), terços e dois terços (5), maximize, center; via menu, URL `snap/<pos>`, MCP | **[falta]** `WindowMover.place(position)` com frame por tela visível | `altspace://snap/left-third` põe a janela na terça esquerda exata da tela (tolerância 1 px); `maximize` respeita menu bar/Dock | P1 |
| SP-057 | Spacepal | Janelas | Próxima tela | Move a janela da frente para a próxima tela mantendo o Space | **[falta]** `next-display` em `WindowMover` | Com 2 telas, `altspace://next-display` move a janela para a tela 2 e mantém o Space | P2 |
| SP-058 | Spacepal | Janelas | Minimize All / Undo | Minimiza todas as janelas do Space atual e desfaz | **[falta]** `minimize-all` + pilha de undo | `altspace://minimize-all` minimiza exatamente as janelas do Space; `undo-minimize` restaura | P1 |
| SP-059 | Spacepal | Janelas | Salvar e fechar o Space | Registra apps/janelas (e abas no direct) e fecha; reabrir depois pelo menu | **[falta]** `save-space` + reopen | `save-space` fecha as janelas do Space e cria entrada; "Reopen" reabre nos mesmos frames | P2 |
| SP-060 | Spacepal | Regras | Apps que pertencem ao Space | Cada Space lista bundleIDs cujas **novas** janelas sempre nascem nele (Slack → Chat) | **[bloqueado]** observer de janela nova + move direto | Abrir Slack com a regra "Chat": a janela nasce no Chat, mesmo com outro Space ativo | P1 |
| SP-061 | Spacepal | Regras | Space Lock | Quando ⌘Tab/Dock/link puxaria para outro Space, o app volta e traz a janela para você; off por padrão | **[bloqueado]** detectar troca não iniciada pelo usuário + mover a janela | Com Space Lock on, ⌘Tab para o app no Space 5 não muda o Space e traz a janela para o atual | P1 |
| SP-062 | Spacepal | Regras | Keep these apps with me | Apps escolhidos (Chrome, Terminal, iTerm, Claude) abrem novas janelas no Space atual e nunca puxam você; opção "all apps" | **[bloqueado]** por app: observer de nova janela + move; opção global | Com Chrome na lista, um link aberto no terminal cria a janela no Space atual; o Space não muda | P1 |
| SP-063 | Spacepal | Regras | Stay on Dock click | Clicar no Dock com o app em outro Space abre janela **aqui** em vez de pular | **[falta]** tratar `NSWorkspace.didActivateApplication` + reabrir janela | Clicar no ícone do Mail com janelas no Space 3, estando no 1, cria/abre janela no 1 e não pula | P1 |
| SP-064 | Spacepal | Regras | Memória de foco | Ao voltar a um Space, foca a última janela usada nele | **[falta]** `lastFocused[spaceID]` + `focus()` no `didChangeSpace` | Sair do Space 2 com a janela B focada, voltar: B é a janela da frente | P2 |
| SP-065 | Spacepal | Layout | Salvar/restaurar layout | "Remember where every window is" salva Space+frame a cada 5 min e no shutdown; save/restore manual pelo menu e URL | **[falta]** `Layouts.swift`: JSON em `Layouts/auto--<displaySetup>.json` | `altspace://save-layout` grava N entradas; mover janelas e `restore-layout` devolve os frames (±1 px) | P1 |
| SP-066 | Spacepal | Layout | Desfazer restore | "Undo Layout Restore" por 5 minutos após restaurar | **[falta]** snapshot pré-restore + expiração 5 min | Restaurar, clicar "Undo" em ≤5 min: frames voltam ao estado anterior; após 5 min o item some | P2 |
| SP-067 | Spacepal | Layout | Layout por conjunto de telas | Layouts guardados por conjunto de displays; restaurar ao reconectar monitor externo; "Prepare to Unplug" (`eject`) tira janelas do monitor antes | **[falta]** chave `displaySetup` (UUIDs ordenados unidos por `+`) + `CGDisplayRegisterReconfigurationCallback` | Desconectar/reconectar o monitor restaura o layout daquele conjunto; `eject` move janelas para a tela do laptop | P1 |
| SP-068 | Spacepal | Layout | Janelas de volta no restart | Ao reabrir apps após restart/logout, cada janela volta ao seu Space, sem prompt | **[falta]** no `didLaunchApplication`, casar bundleID+título e mover; requer SP-053 | Restart com "Reopen windows": as janelas voltam aos Spaces salvos; apps fechados são pulados | P1 |
| SP-069 | Spacepal | Sessões | Salvar terminais e Chrome (Pro) | Por Space: iTerm/Terminal (pasta + comando; Claude vira `claude --continue`) e janelas do Chrome; reabre no Space certo | **[falta]** `Sessions.swift` + `Layouts/session--<setup>.json` | `session-save/all` grava; fechar e `session-restore` reabre terminais nas pastas e Chrome com as abas | P2 |
| SP-070 | Spacepal | Sessões | Não ressuscitar janela fechada | Janela fechada com o app rodando sai da lista; só mantém o que sumiu por quit/restart | **[falta]** diff por `CGWindowID` a cada scan | Fechar uma janela do Chrome e reiniciar: ela não reabre; janela que sumiu por quit do app reabre | P2 |
| SP-071 | Spacepal | Tidy | Tidy Up (Chrome) | Acha abas/janelas do Chrome no Space errado por porta local, repo, nome do Space e hábito; move para uma janela do Chrome no Space certo mantendo histórico; nada se move sozinho | **[falta]** `Tidy.swift` + automação do Chrome (AppleScript/JXA); formato `tidy.json` | `tidy_report` lista janela/abas; `tidy` move as sugeridas e o relatório seguinte mostra 0 sugestões | P2 |
| SP-072 | Spacepal | Tidy | Regras do Tidy | Consoles que servem todos os projetos (Play Console, App Store Connect, Stripe, Cloudflare) casam só por nome do Space, nunca por hábito; hábito aprendido por dias separados | **[falta]** tabela de domínios "console" + aprendizado por dia | Aba do Stripe não é movida por hábito; só se o nome do Space aparecer | P2 |
| SP-073 | Spacepal | Tidy | Tidy All (Pro) | Todas as janelas de todos os desktops; regras primeiro, IA decide o resto; plano antes de mover; "Inbox" para sobras; undo 5 min | **[falta]** `tidy-all.json` + UI de plano | `tidy_all_report` lista janelas com `suggest`/`fits`; `move_app_window` move e o relatório confirma o novo Space | P2 |
| SP-074 | Spacepal | Tidy | Undo Tidy | 5 minutos; devolve abas às janelas antigas e janelas aos Spaces antigos | **[falta]** journal de movimentos com timestamp | `tidy` e "Undo Tidy Up" em ≤5 min restaura exatamente a posição anterior | P2 |
| SP-075 | Spacepal | Tidy | IA para o resto | Usa Claude Code/Codex/Gemini já logados, ou servidor OpenAI-compatible (Ollama/LM Studio) com chave no keychain; sem API key obrigatória | **[falta]** `AIProvider.swift`; registrar uso em `ai-usage.json` | Com um backend configurado, o Tidy resolve 1 aba ambígua; `ai-usage.json` ganha 1 entrada com `feature` e `ok` | P2 |
| SP-076 | Spacepal | Notas | Notes file por Space | Markdown por desktop em `~/Documents/Spacepal Notes/`, criado com título+nota+1 checkbox; abre no editor padrão | **[falta]** `NotesFile.swift` em `~/Documents/AltSpace Notes/` | "Open Notes File" cria `Mail.md` com `# Mail`, a nota e `- [ ]`; 2º clique abre o mesmo arquivo | P1 |
| SP-077 | Spacepal | Tempo | Tempo por Space | Conta enquanto o Space está na tela e o Mac acordado; por dia local; vista semanal; CSV; Settings > Time | **[falta]** `TimeTracker.swift` + `stats.json` `{"yyyy-MM-dd": {spaceID: segundos}}` | Ficar 60 s no Space 2 e trocar: `stats.json` ganha ~60 no id do 2; CSV exporta as linhas | P1 |
| SP-078 | Spacepal | Tempo | Time tracking on por padrão | Liga sozinho; nada sai do Mac; `time_spent` lê os últimos N dias (1–366) | **[falta]** flag `timeTracking` default true | Instalação nova já grava; desligar em Settings para de gravar e mantém o histórico | P1 |
| SP-079 | Spacepal | Tempo | Modo apresentação | Enquanto ligado, todo Space vira "Desktop N" e esconde notas, badges e previews no overview, menu e Mission Control; scripts continuam vendo os nomes reais | **[falta]** flag global aplicada só na camada de exibição | Ligar: menu/overview/MC mostram "Desktop 1"; `altspace://` e `state.json` continuam com os nomes reais | P1 |
| SP-080 | Spacepal | Wallpaper | Wallpaper por Space | Cada Space tem seu papel; o app reaplica ao entrar (o macOS esquece); guarda cópia própria | **[falta]** `Wallpapers.swift` + `NSWorkspace.setDesktopImageURL` no `didChangeSpace` | Trocar para o Space 2 aplica o papel dele em ≤500 ms; voltar ao 1 restaura o do 1 | P1 |
| SP-081 | Spacepal | Wallpaper | Gerar do logo/cor/nome | Renderiza no tamanho da tela: logo grande sobre gradiente na cor do Space, nome pequeno; sem logo usa o ícone; claro/escuro | **[falta]** Core Graphics: `WallpaperArt.swift` | `altspace://wallpaper/2?generate=1` produz PNG no tamanho exato da tela do Space 2, com a cor do Space | P2 |
| SP-082 | Spacepal | Wallpaper | Imagem própria | Arquivo PNG/JPEG/HEIC (até 50 MB local, 20 MB via https) ou remover | **[falta]** validação por magic bytes + cópia para `Wallpapers/` | `?image=/x.jpg` aplica e copia; `?remove=1` volta ao papel normal | P2 |
| SP-083 | Spacepal | Perfis | Profiles | Salva nomes, cores, notas e automações de todos os Spaces; aplica de uma vez; salva o conjunto atual antes de trocar | **[falta]** `profiles.json` `[{name, slots:[...]}]` + `altspace://profile/<nome>` | Criar "Work", mudar 3 nomes, aplicar "Work": os 3 voltam; aplicar de novo salva o estado atual antes | P1 |
| SP-084 | Spacepal | Perfis | Profiles completam desktops | O profile lembra quantos desktops havia e adiciona os que faltam ao aplicar | **[falta]** `slotCount` + `add-desktop` em loop até o total | Aplicar profile de 6 num Mac com 4 cria 2 desktops e preenche os 6 | P2 |
| SP-085 | Spacepal | Perfis | Templates | 5 embutidos (Developer, Designer, Freelancer, Student, Streamer) + importar JSON `{name, summary, slots:[{name,symbol,colorHex,note,apps[],urls[]}]}` | **[falta]** `Templates.swift` + 5 presets próprios (não copiar nomes/cores do original) | `altspace://template/Developer` preenche na ordem; se faltam desktops, diz quantos adicionar | P1 |
| SP-086 | Spacepal | Automação | Ao entrar no Space | Abrir apps, URL/arquivo, esconder apps sem janela aqui, enviar keystroke (`cmd+shift+1`, `f5`), abrir perfil do Chrome/Brave/Edge/Vivaldi/Arc, rodar Shortcut, rodar shell (`zsh -lc`, direct) | **[falta]** `Automations.swift` + `spaces.json` `automation.onEnter[]` | Configurar abrir `https://x` + app Mail no Space 2; entrar → ambos abrem, uma vez | P1 |
| SP-087 | Spacepal | Automação | Ao sair do Space | Rodar Shortcut ou shell ao sair (ex.: pausar música) | **[falta]** `automation.onLeave[]` | Sair do Space "Focus" roda o comando uma vez; entrar e sair de novo roda de novo | P2 |
| SP-088 | Spacepal | Automação | Condições | "Só na 1ª vez após login" (on) e "Só quando o Space está vazio" controlam apps/URLs | **[falta]** flags por automação + estado de sessão | Com "1ª vez" on, sair e voltar não reabre; "Set Up Now" ignora a regra e abre | P2 |
| SP-089 | Spacepal | Automação | Set Up This Space Now | Roda a automação imediatamente, ignorando a regra de 1ª vez | **[falta]** `altspace://setup/<ref>` → `runAutomation(force: true)` | `altspace://setup/3` abre tudo do Space 3 mesmo já tendo aberto antes | P1 |
| SP-090 | Spacepal | Automação | Variáveis de shell | `SPACEPAL_SPACE_NAME`, `SPACEPAL_SPACE_NUMBER` (vazio em fullscreen), `SPACEPAL_SPACE_ID`; output descartado | **[falta]** equivalentes `ALTSPACE_SPACE_*` (manter os `ALTSPACE_` e aceitar os `SPACEPAL_` como alias) | Comando `echo $ALTSPACE_SPACE_NAME >> /tmp/x` grava o nome; fullscreen grava número vazio | P2 |
| SP-091 | Spacepal | Automação | Desligar tudo | "Run Space automations" pausa todas sem apagar | **[falta]** flag global checada antes de rodar | Desligar: entrar em qualquer Space não abre nada; religar volta a rodar | P2 |
| SP-092 | Spacepal | Agentes | Waiting/Done por Space | Claude Code, Codex e Gemini CLI marcam o Space quando esperam (permissão/pergunta) ou terminam, com nome do agente e desde quando; ícone/contorno laranja no overview | **[falta]** `AgentSessions.swift`: ler hooks/`state.json`-equivalente e sessões | Sessão do Claude pede permissão → card do Space ganha "Waiting" e contorno laranja em ≤2 s | P1 |
| SP-093 | Spacepal | Agentes | Aviso, som e contagem | Notificação curta com a mensagem do agente ("needs your permission to use Bash"), som opcional, contagem no menu bar | **[falta]** `UNUserNotificationCenter` + badge no item de menu | Com 2 sessões esperando, o menu mostra "(2)"; a notificação traz a mensagem do agente | P2 |
| SP-094 | Spacepal | Agentes | Ir para quem espera ⌃⌥J | Salta para a sessão que espera há mais tempo e traz a aba do terminal à frente (iTerm/Terminal) | **[falta]** hotkey + `focus(window)` na janela do terminal da sessão | Com sessões esperando nos Spaces 2 e 5, `⌃⌥J` vai ao que espera há mais tempo e foca a aba | P1 |
| SP-095 | Spacepal | Agentes | Instalar hooks | Um clique adiciona 3 hooks em `~/.claude/settings.json` (com backup) para Claude Code; idem Codex/Gemini | **[falta]** `HookInstaller.swift` com merge não destrutivo | Instalar: `settings.json` ganha os 3 hooks, backup `.bak` criado, hooks existentes preservados | P2 |
| SP-096 | Spacepal | Agentes | Semântica de estado | Sessão idle no prompt = **Done**, não Waiting; só permissão e pergunta = Waiting (fix 1.2.13) | **[falta]** regra explícita no parser de hooks | Sessão parada 1 min no prompt mostra Done; pedido de permissão mostra Waiting com a mensagem | P1 |
| SP-097 | Spacepal | Agentes | Projeto do Space | `projectFolder` vem dos terminais salvos; branch, changes e ports derivam dele; o Space do projeto é achado por pasta exata > nota > pasta-pai mais profunda | **[falta]** `projectSpace()` equivalente em Swift para o `open_url` | `open_url` sem `space` de um terminal em `~/dev/x` abre no Space cujo terminal roda em `~/dev/x` | P2 |
| SP-098 | Spacepal | Agentes | New Project Space | Pasta → nome (README/folder), símbolo da stack, cor da marca, nota = descrição, terminal rodando `claude`, opcional URL | **[falta]** `NewProject.swift` + `ProjectInspector` (package.json, manifest, logo) | `new-project?folder=~/dev/x` cria desktop com nome do README e terminal em `~/dev/x` | P2 |
| SP-099 | Spacepal | Agentes | Abas de terminal | Lista cada aba do iTerm/Terminal com tty, desktop, pasta, título, programas, sessão Claude e o que ela pediu; renomeia por tty | **[falta]** AX do iTerm/Terminal + `terminals.json` | `terminals` lista as abas com pasta; `rename-terminal?tty=ttys002&title=X` muda o título na aba | P2 |
| SP-100 | Spacepal | Integração | Abrir link no Space | `open_url`: nova janela do browser no Space escolhido (ou do projeto), `hold-windows/8` para o Chrome não puxar de volta, retorna ao Space de origem salvo `stay` | **[parcial]** `openInNewWindow` existe; falta escolher Space e `hold-windows` | `altspace://open-url?url=https://x&space=3` abre no 3 e volta ao Space de origem em ≤2 s | P1 |
| SP-101 | Spacepal | Integração | URL scheme completo | Toda ação tem `spacepal://…` (ver tabela de comandos abaixo) | **[parcial]** `CommandRouter` cobre 13 rotas | Cada linha da tabela de comandos responde e altera o estado conforme o critério | P0 |
| SP-102 | Spacepal | Integração | AppleScript | 3 propriedades (`current space name`, `current space number`, `space names`) e 7 comandos (`switch to space`, `next/previous/last space`, `show overview`, `move window to space`, `rename space ... to`) | **[falta]** `.sdef` próprio em `Resources/` + handlers `NSAppleScript`/`NSScriptCommand` | `osascript -e 'tell app "AltSpace" to get space names'` devolve uma por linha; `switch to space "Mail"` troca | P1 |
| SP-103 | Spacepal | Integração | Shortcuts + Siri | Ações: Switch to Space, Go Back to Last Space, Move Front Window to Space, Switch Profile, Get Current Space Name; frases Siri (inglês) | **[falta]** App Intents (`SwitchSpaceIntent`, …) | As 5 ações aparecem no app Shortcuts e rodam; "Get Current Space Name" devolve o nome | P2 |
| SP-104 | Spacepal | Integração | MCP server | 34 tools + prompts `new_project`/`name_terminals` + skill `/spacepal`; lê `state.json` e envia `spacepal://` | **[falta]** `mcp/` próprio lendo `AltSpace/state.json` e enviando `altspace://` (ver tabela MCP) | Um cliente MCP lista os Spaces, troca por nome e renomeia; nenhuma chamada de rede | P1 |
| SP-105 | Spacepal | Integração | `state.json` | Reescrito a cada mudança; lista Spaces de todas as telas com number, name, apps, note, cor, agent, git, ports, wallpaper | **[parcial]** `writeStateFile` grava `displays[].spaces[]`; falta `spaces[]` plano e campos agent/git/ports | Um script que filtre `spaces[]` por `isActive` recebe o nome do Space atual | P0 |
| SP-106 | Spacepal | Integração | API HTTP local | Opcional, off por padrão: `GET 127.0.0.1:57301/spaces` livre; `POST /command?url=…` exige token | **[falta]** `LocalAPI.swift` com token em keychain/Defaults | Com a API ligada, `curl /spaces` devolve JSON; POST sem token = 401, com token = executa | P2 |
| SP-107 | Spacepal | Integração | Raycast/Stream Deck/Alfred/SketchyBar | Extensão Raycast (store), teclas Stream Deck, keyword Alfred, SketchyBar lendo `state.json` | **[falta]** documentar `altspace://` + `state.json`; o resto é do usuário | Um atalho Raycast configurado para `altspace://switch/Mail` troca o Space | P2 |
| SP-108 | Spacepal | Integração | Diagnostics | `spacepal://diagnostics` copia relatório (permissões, telas, Spaces, hotkeys, versão); "Report a Problem" mostra antes de enviar | **[parcial]** `--doctor` existe; falta copiar para o clipboard + rota | `altspace://diagnostics` põe no clipboard um relatório com permissões e contagem de Spaces | P2 |
| SP-109 | Spacepal | Produto | Tour e All Features | Tour em 3 níveis com clipes, atalhos e passos que se marcam sozinhos; menu "All Features" (42) com demo ao segurar Option | **[falta]** `Tour.swift`; o catálogo pode ser um JSON local | Abrir o Tour mostra o nível 1; completar "renomear" marca o quest como feito | P2 |
| SP-110 | Spacepal | Produto | Onboarding/setup | Checklist: mover para /Applications, Acessibilidade, Screen Recording (opcional), desligar "rearrange Spaces"; botão diz o que abre; "Skip for Now" até permitir | **[parcial]** `SetupView` pede as duas permissões; falta o item do "rearrange" | Primeira execução mostra 4 passos com estado; permitir Acessibilidade avança o passo em ≤1 s | P1 |
| SP-111 | Spacepal | Produto | Permissões e conflitos | Accessibility obrigatória; Screen Recording só para preview; Automation para Chrome/terminais; conflitos de atalho listados | **[parcial]** `Permissions` cobre as duas primeiras + conflitos | Sem Acessibilidade, o app diz o que falta e não finge que trocou; conflito com outro app aparece com botão "Quit" | P0 |
| SP-112 | Spacepal | Produto | 14 idiomas | Segue o idioma do Mac; 14 línguas incluindo pt-BR | **[falta]** `Localizable.strings` pt-BR/en (mínimo) | Com o Mac em pt-BR, menus e HUD saem em português; em en, inglês | P2 |
| SP-113 | Spacepal | Produto | Launch at login | Abre no login (necessário para "janelas de volta") | **[falta]** `SMAppService.mainApp.register()` | Ligar cria o item de login; desligar remove; estado persiste | P1 |
| SP-114 | Spacepal | Produto | Privacidade/telemetria | "Share usage data" opt-out, ID aleatório, sem títulos/nomes; nada de rede no AltSpace | **[existe]** contrato proíbe rede; não implementar telemetria | Nenhuma conexão de saída com o app rodando (verificável com Little Snitch/`lsof`) | P0 |
| SP-115 | Spacepal | Produto | Licença/trial | Nomes e troca grátis; Pro = overview, MC names, sessions, Tidy All; 14 dias | **[n/a]** AltSpace é local e sem licença; não implementar paywall | Não existe tela de licença nem bloqueio de feature | P0 |
| SP-116 | Spacepal | Produto | Menu por frequência | Menu ordenado por uso: overview, Quick Switch, mover janela e voltar primeiro | **[parcial]** menu tem overview/quick/all windows; falta a ordem e mover/voltar | O menu lista Overview, Quick Switch, Mover janela, Voltar antes de preferências | P2 |
| SP-117 | Spacepal | Multi-tela | Numeração global | Numbers 1..N na ordem do Mission Control, por tela, sem repetir | **[existe]** `SpaceRef.index` global | Com 2 telas (3+2 Spaces) os números são 1..5 e o menu agrupa por tela | P0 |
| SP-118 | Spacepal | Multi-tela | Overview por tela | Cada tela tem seus Spaces; opção de ver todos juntos | **[parcial]** ver SP-021 | Igual SP-021 | P2 |
| SP-119 | Spacepal | Fullscreen | Space de fullscreen | App em fullscreen vira um Space próprio: nomeado pelo app, não removível, não recebe janela, não move janela para dentro | **[parcial]** `isFullscreen` já vem do CGS; falta nomear e bloquear ações com mensagem | `⌃⌥⇧2` apontando para um Space fullscreen mostra "não é possível mover para um app em fullscreen" e nada muda | P1 |
| SP-120 | Spacepal | Fullscreen | Limites de mover | Janela fullscreen não vai para outro Space; nenhuma janela entra no Space de um app fullscreen; mensagem curta explica | **[falta]** erros tipados em `WindowMover` | Tentar mover janela fullscreen: erro visível e nenhum estado inconsistente | P1 |
| SP-121 | Spacepal | Display | Monitor desconectado | Nomes mantidos (14 dias), layout por conjunto de telas, restore ao reconectar | **[falta]** SP-018 + SP-067 | Desconectar e reconectar: nomes e frames voltam; nenhum Space "fantasma" no overview | P1 |
| SP-122 | Spacepal | Display | macOS 27 | Nomes de volta no Mission Control; add/remove desktop funcionando | **[parcial]** CGS funciona nesta máquina (macOS 27.3); validar add/remove | Em macOS 27, adicionar e remover desktop pelo app funciona e os nomes aparecem no MC | P1 |
| AT-001 | AltTab | Núcleo | Todas as janelas, não apps | Lista cada janela, inclusive várias do mesmo app, minimizadas, ocultas e em outros Spaces | **[parcial]** `WindowSwitcherView` lista janelas; validar minimizadas/ocultas/outros Spaces | O switcher mostra 2 janelas do mesmo app e uma minimizada, com badge do estado | P0 |
| AT-002 | AltTab | Núcleo | Hold para ciclar (Focus) | Segurar ⌥ e apertar Tab cicla; **soltar ⌥ confirma** a janela selecionada; apertar Tab de novo avança; ⇧+Tab volta | **[parcial]** só toggle; falta commit no keyUp do modificador | Segurar ⌥, Tab 3×, soltar: foca a 3ª janela; ⇧ durante o hold volta a seleção | P0 |
| AT-003 | AltTab | Núcleo | Estilo Hold | "Hold": soltar o modificador **não faz nada**; Return (focusWindowShortcut) confirma; permite navegar sem pressa | **[falta]** flag na sessão + `forceDoNothingOnRelease` | Com estilo Hold, soltar ⌥ mantém o switcher aberto; Return foca; Esc fecha sem trocar | P1 |
| AT-004 | AltTab | Núcleo | Estilo Search | "Search": abre já em modo busca; soltar não confirma; digitar filtra; Esc limpa/fecha | **[falta]** `startInSearchMode` + regra de Esc em 2 estágios | Com estilo Search, o campo já vem focado; digitar filtra; Esc limpa e um 2º Esc fecha | P1 |
| AT-005 | AltTab | Atalhos | Segundo atalho ⌥` | Por padrão há 2 atalhos: ⌥Tab (todas as janelas) e ⌥` (só as janelas do **app ativo**) | **[falta]** segundo binding + filtro "active app" | ⌥` lista só janelas do app da frente; ⌥Tab lista todas | P1 |
| AT-006 | AltTab | Atalhos | Até 9 atalhos (Pro) | Cada atalho tem seu hold, sua tecla e seus filtros; 1..9 | **[falta]** modelo `ShortcutSlot[9]` + registro dinâmico | Configurar 3 atalhos (⌥Tab, ⌥`, ⌃⌥E); cada um abre com a sua seleção e filtros | P1 |
| AT-007 | AltTab | Filtros | Apps por atalho | all / active / non-active / windows under cursor / app under cursor | **[falta]** enum + filtro no `SwitcherSession` | Atalho A = all, B = active: A mostra janelas de 2 apps, B só do app da frente | P1 |
| AT-008 | AltTab | Filtros | Spaces por atalho | all / visible / non-visible | **[falta]** filtro por `spaceIDs` vs Space atual | Atalho "visible" lista só janelas do Space atual; "non-visible" só as de fora | P1 |
| AT-009 | AltTab | Filtros | Telas por atalho | all / showing AltTab | **[falta]** filtro por `NSScreen` da janela | Com 2 telas, "showing AltTab" lista só janelas da tela do painel | P2 |
| AT-010 | AltTab | Filtros | Minimizada/oculta/fullscreen/sem janela | Cada categoria: Show / Hide / Show at the end | **[falta]** 4 enums aplicados na montagem da lista | Minimizada em "Show at the end" aparece por último; em "Hide" não aparece | P1 |
| AT-011 | AltTab | Ordem | Ordem das janelas | Recently focused (default), recently created, alphabetical, Space order | **[falta]** 4 comparadores | Trocar para alphabetical ordena por título; recently focused põe a última usada em 1º | P1 |
| AT-012 | AltTab | Agrupamento | Um por app vs todas | "Show one window per app" ou "Show all windows" (default) | **[falta]** colapsar por pid mantendo a última focada | Com "one per app", 3 janelas do Finder viram 1 tile; com "all", 3 tiles | P1 |
| AT-013 | AltTab | Agrupamento | Abas do browser | "Single window for all tabs" (default) ou "separate window for each tab" | **[falta]** detecção de abas (AX) + agrupamento | Chrome com 4 abas: padrão mostra 1 tile; "separate" mostra 4 | P2 |
| AT-014 | AltTab | Aparência | Estilos | Thumbnails (default), App Icons, Titles | **[parcial]** só thumbnails | Trocar para App Icons: grade de ícones grandes sem screenshot; Titles: lista compacta de títulos | P1 |
| AT-015 | AltTab | Aparência | Tamanhos | Small/Medium/Large/Auto; Auto = Large com nº de linhas calculado pela tela (3 horizontais, 6 verticais) | **[falta]** 4 tamanhos + cálculo de linhas | Em tela horizontal, Large mostra 3 linhas; Small 5; Auto acompanha o nº de janelas | P2 |
| AT-016 | AltTab | Aparência | Tema | Light/Dark/System; Liquid Glass no macOS 26 no estilo ícones; Reduce Transparency = fundo sólido | **[falta]** material por tema + observação de aparência do sistema | System segue o Mac ao vivo; Light tem texto escuro; Reduce Transparency remove o blur | P2 |
| AT-017 | AltTab | Aparência | Títulos | Window title (default) / App name / "App - Window"; truncamento start/middle/end | **[falta]** 3 modos + 3 truncamentos | Modo "App - Window" mostra "Safari - Apple"; truncamento middle corta no meio | P2 |
| AT-018 | AltTab | Aparência | Preview panel | A janela selecionada aparece em tamanho real, na frente de tudo, **abaixo** do painel do switcher, com fade-in de 0,3 s | **[falta]** `PreviewPanel.swift` nível `tiles.level - 1`, frame da janela em coords de tela | Selecionar uma janela mostra o preview no lugar/tamanho dela; trocar de seleção troca o preview sem piscar | P1 |
| AT-019 | AltTab | Badges | Estado da janela | Ícones circulares: número do Space, estrela (em todos os Spaces), barra (oculta), + (fullscreen), − (minimizada) | **[parcial]** mostra nome do Space no card; faltam os 4 estados | Janela minimizada mostra −; oculta mostra barra; fullscreen mostra +; em todos os Spaces mostra estrela | P1 |
| AT-020 | AltTab | Badges | Número do Space | Mostra o número do Space da janela; **oculto por padrão** (`hideSpaceNumberLabels=true`); tooltip "Window is on Space N" | **[falta]** badge numérico + preferência | Ligar "Space numbers" mostra o número no canto; tooltip correto; desligado não ocupa espaço | P2 |
| AT-021 | AltTab | Busca | Busca (Pro) | `S` (com o hold) entra na busca; match fuzzy por tiers (exato, prefixo do texto, prefixo de palavra, substring, subsequência), ignorando caixa/acento; nome do app pesa 1,02× o título | **[parcial]** filtro simples por substring | "vsc" acha "Visual Studio Code"; "code" prioriza app "Code" sobre título que contém "code"; acento não atrapalha | P1 |
| AT-022 | AltTab | Navegação | Teclado e mouse | Setas (default on), Vim (h/j/k/l opcional), hover do mouse (opcional), cursor segue o foco (nunca/always/outra tela), haptic no trackpad | **[parcial]** setas; falta hover/vim/cursor/haptic | Hover seleciona sem clicar (se ligado); h/j/k/l navegam com Vim ligado; cursor vai à janela em "always" | P2 |
| AT-023 | AltTab | Ações | Ações por tile | Return foca; Esc cancela; W fecha; M minimiza/desminimiza; F fullscreen; Q encerra o app (⌥Q, ou seja, hold + Q); H oculta/mostra o app | **[falta]** ações locais com os mesmos defaults | Com o switcher aberto, W fecha a janela selecionada e a lista se ajusta; M minimiza; F alterna fullscreen | P1 |
| AT-024 | AltTab | Ações | Botões no hover | Passar o mouse mostra fechar/minimizar/fullscreen sem trocar de janela | **[falta]** botões no tile | Hover num tile mostra os 3 botões; clicar em fechar fecha aquela janela e não troca o foco | P2 |
| AT-025 | AltTab | Exceções | Exceções por app | `hide`: never/always/when no open window/title contains/does not contain; `ignore`: never/always/when fullscreen | **[falta]** `exceptions.json`/Defaults com `bundleIdentifier`, `hide`, `ignore`, `windowTitleContains` | Adicionar o app X como "hide always": suas janelas somem do switcher; remover volta | P1 |
| AT-026 | AltTab | Gestos | Trackpad | Swipe de 3 ou 4 dedos, horizontal ou vertical, cicla janelas; haptic opcional | **[falta]** `NSEvent` scroll com `phase` + contagem de dedos | Swipe de 3 dedos para a esquerda avança uma janela; para a direita volta | P2 |
| AT-027 | AltTab | Multi-tela | Onde aparece | Active screen (default), screen including mouse, screen including menu bar | **[falta]** escolha de `NSScreen` | Com "including mouse", o painel abre na tela do ponteiro; com "active", na tela do app ativo | P2 |
| AT-028 | AltTab | Desempenho | Atraso e captura | Atraso de exibição 100 ms (evita piscar); captura de janelas em background (on) | **[falta]** `windowDisplayDelay` + captura assíncrona | Com 100 ms, um Tab rápido não abre painel; capturas de outros Spaces aparecem em ≤1 s | P2 |
| AT-029 | AltTab | Preferências | Ícone, login, updates, crash | 6 estilos de ícone de menu bar; abrir no login (on); política de update (manual/check/auto); crash reports (never/ask/always) | **[falta]** menu bar próprio + `SMAppService` | Trocar o ícone reflete na hora; "start at login" cria/remova o item; update manual não checa sozinho | P2 |
| AT-030 | AltTab | Acessibilidade | VoiceOver e reduções | Funciona com VoiceOver (rótulos por janela), sticky keys, Reduce Transparency/Motion | **[falta]** labels AX + respeito a `NSWorkspace.accessibilityDisplayShouldReduceTransparency` | Com VoiceOver, cada tile é lido com app+título+estado; Reduce Motion remove o zoom | P2 |
| AT-031 | AltTab | CLI | Linha de comando | `--list` (id, título) e `--detailed-list` (app, bundle, spaceIndexes, ordem de foco/criação, isTabbed/Hidden/Fullscreen/Minimized/OnAllSpaces, position, size) | **[falta]** binário/`--list` no `main.swift` | `AltSpace --list` imprime JSON com as janelas; `--detailed-list` traz os campos acima | P2 |
| AT-032 | AltTab | Pro | O que é pago | Estilos, busca, tamanho automático, até 9 atalhos, overrides por atalho | **[n/a]** tudo livre no AltSpace | Nenhuma feature acima bloqueada por licença | P0 |
| AT-033 | AltTab | Preferências | Overrides por atalho | Aparência, tamanho, tema, estilo de atalho e preview podem ser diferentes por atalho | **[falta]** `effectiveX(index)` como no original | Atalho 1 em thumbnails/dark, atalho 2 em titles/light: cada um abre com o seu visual | P2 |

---

## 3. Detalhe por área (Spacepal)

O que a tabela não cabe. Cada subseção diz **o que copiar**, **o que não copiar** e **a armadilha**.

### 3.1 Nomes, ícones, cores e o "nome que fica"

- Limites reais do original: nome ≤ 60 chars, símbolo ≤ 80, nota ≤ 500, cor `#RRGGBB` (aceita `RRGGBB`
  sem `#`; vazio remove). O MCP valida com regex `^(#?[0-9a-fA-F]{6})?$` — o app aceita e normaliza.
- Correspondência de nome (usada por `switch/Mail`, AppleScript e MCP): **exato primeiro, depois começo,
  depois em qualquer lugar**, ignorando caixa. `switch/mai` acha "Mail"; `switch/mail` não acha "Gmail"
  se "Mail" existir. Implementar nessa ordem, não só `hasPrefix`.
- A armadilha do AltSpace: `SpaceRef.key = "\(displayUUID)#\(index)"`. O índice muda ao adicionar/remover
  Space ou ao reordenar no Mission Control, então hoje um nome "anda". O Spacepal guarda por id de Space e
  mantém nomes de Spaces que sumiram por 14 dias. **Migrar antes de qualquer feature de perfil/layout**,
  porque tudo referencia nomes por id.
- Mission Control: o macOS expõe a Spaces Bar via Accessibility só enquanto o MC está aberto. A técnica é
  desenhar pílulas por cima (nome + ícone + cor), não injetar no Dock. Consequências a respeitar: some ao
  fechar, segue o arrasto do thumbnail, não sobrepõe em thumbnails estreitos, alinha em Macs com notch,
  aparece em todas as telas, e é a primeira coisa que quebra em macOS novo (por isso é Pro e tem aviso).
- HUD: só a **primeira linha** da nota, cortada para caber (fix 1.2.9). Não desenhar uma linha maior que a tela.

**Mission Control names — o detalhe que importa.** O overlay não substitui o label nativo: cobre. Para isso:
(1) detectar que o MC abriu (janela do Dock em tela cheia / processo `com.apple.dock` com janela grande);
(2) enumerar a Spaces Bar por AX e casar cada thumbnail com um `space.id` (ordem + frame, não número);
(3) desenhar um painel por tela, sem foco, no nível `.screenSaver`, com o label do tamanho do thumbnail e
alinhado ao notch; (4) esconder tudo quando o MC fechar, inclusive se o Dock reiniciar. Não tentar "renomear
o Dock": não existe API e é o que quebra em macOS novo.

### 3.2 Overview

- Conteúdo mínimo por card, na ordem de importância: preview (ou card de cor) → número/nome → nota →
  ícone+cor → ícones dos apps → badges (agente, não lidos, checklist).
- Teclado: `1…0` são **atalhos diretos** para Desktop 1–10 (não é filtro); letras filtram por nome, nota,
  app e título; `Tab`/`⇧Tab` andam na ordem; `Return`/`Espaço` trocam; `Esc` limpa a busca e, se já vazia,
  fecha. Implementar os dois estágios de Esc — é o que evita fechar sem querer.
- `⌥Tab` segurado: a primeira invocação abre; as seguintes andam; soltar ⌥ troca. O AltSpace já tem o
  esqueleto (`Panels.beginOrAdvanceHold`/`commitHold`), mas o commit precisa ser **no keyUp do ⌥**, não no
  timer.
- "Set Up This Space Now" e "Move Front Window Here" no botão direito são os dois itens que o usuário usa
  no dia a dia. O resto é edição.
- Arrastar card reordena **só a visão do app**; o macOS não permite reordenar de verdade sem SIP off, e o
  Spacepal nunca pede isso. Deixar isso explícito na UI para não prometer o que não cumpre.

### 3.3 Troca instantânea e a matriz de atalhos

| Atalho | Ação | Observação |
|---|---|---|
| `⌃⌥1…0` | vai ao Desktop 1–10 | repetir no mesmo Space = voltar ao anterior (flip-flop) |
| `⌃⌥⇧1…0` | move a janela da frente | ⇧ sempre move, mesmo com modificador trocado |
| `⌃⌥← / →` | anterior / próximo | +⇧ leva a janela; wrap on por padrão |
| `⌃⌥↑ / ↓` | linha acima/abaixo | só com colunas configuradas (2–6) |
| `⌃⌥\`` | último Space | pilha, não alternância simples |
| `⌃⌥F` | busca todas as janelas | Return vai; ⌘Return traz |
| `⌃⌥W` | janelas deste Space | — |
| `⌃⌥L` | abrir app aqui | — |
| `⌃⌥/` | scratchpad | toggle |
| `⌃⌥M` + letra | marcar janela | letra é o identificador |
| `⌃⌥'` + letra | ir à janela marcada | de qualquer Space |
| `⌃⌥J` | próxima sessão de agente esperando | a que espera há mais tempo |
| `⌃Space` | Quick Switch | digitar nome |
| `⌃⇧Space` | Quick Move | move a janela da frente |
| `⌥Tab` | overview | configurável |

- Modificador configurável vale para **todos** menos o overview. Opções: ⌃⌥, ⌃⌘, ⌥⌘, os três, Off.
  VoiceOver ligado adiciona variantes com ⌃⌘ porque ⌃⌥ é do VoiceOver.
- "Instant vs classic": se `SLSManagedDisplaySetCurrentSpace` falhar, cair no atalho nativo "Switch to
  Desktop N" (precisa estar ligado em Sistema). Sem isso, o app fica mudo em Macs onde a API privada falha.
- `recent`: abrir de novo em ≤ 1,5 s continua voltando; depois disso, reinicia. Guardar timestamps.

### 3.4 As três buscas (não confundir)

| Superfície | Escopo | Enter | ⌘Enter | Nota |
|---|---|---|---|---|
| Overview (⌥Tab) | Spaces (nome/nota/app/título) | troca | — | filtro não busca janela, só decide o card |
| Quick Switch (⌃Space) | Spaces por nome | troca | — | ranking: prefixo primeiro |
| Window search (⌃⌥F) | janelas de todos os Spaces | vai à janela | **move a janela para cá** | títulos exigem Screen Recording |
| Windows this Space (⌃⌥W) | janelas do Space atual | vai | — | sem janelas de fora |

`⌘Return` é a única forma de "trazer" sem passar pelo overview e é o que mais falta hoje. Depende de SP-052.

### 3.5 Mover janelas — o que funciona onde

- Direto (`SLSMoveWindowsToManagedSpace`) funciona em macOS 14.0–14.4 e 26.4+. Hoje retorna `0xB0000000`
  nesta máquina (macOS 27.3), então **tudo que move janela em background está bloqueado**, e isso inclui:
  mover não-frente, regras de app, Space Lock, ⌘Return, restore de layout, reconexão de monitor e `eject`.
- Fallback do original para a **janela da frente**: segurar a titlebar e trocar de Space (drag com `CGEvent`).
  Custa ~1 s e o ponteiro "pula"; é aceitável e funciona em qualquer versão. Só serve para a frente.
- Limites que o macOS impõe e o app precisa **dizer**: janela fullscreen não vai para outro Space; nenhuma
  janela entra no Space de um app fullscreen. Mensagem curta, não falha silenciosa.
- Modelo de erro recomendado para `CGS.move`: `Result<Void, MoveError>` com `unsupportedOS`,
  `fullscreenSource`, `fullscreenTarget`, `notFound`, `permission`. A UI e o MCP precisam distinguir
  "não suportado nesta versão" de "falhou".
- Ao mover, **não mudar o frame**. O original promete "keeps its size and position".

### 3.6 Regras de app, Space Lock e "Keep with me"

- São três coisas diferentes, fáceis de confundir:
  1. **Apps que pertencem ao Space**: novas janelas daquele app nascem naquele Space.
  2. **Space Lock**: quando algo te puxaria para outro Space, volta e traz a janela.
  3. **Keep these apps with me**: apps escolhidos nunca te puxam e abrem novas janelas onde você está;
     opção "all apps".
- "Stay on this Space when clicking Dock icons" é experimental e separado: mantém você e pede uma janela
  nova aqui. Bug histórico do original (1.2.2): pular duas vezes quando o app não abre janela — tratar o
  caso "ativação sem janela nova".
- Space Lock não deve disparar quando **você** trocou (swipe/clique/tecla). O original teve esse bug no 1.1.0.
  A regra é: só reage a troca não iniciada por input do usuário.
- Todas as três dependem de SP-052. Sem mover janela, a única opção honesta é desabilitar com explicação.

### 3.7 Layouts e sessões

- Formato observado em `~/Library/Application Support/Spacepal/Layouts/`:
  - arquivo: `auto--<uuid1>+<uuid2>.json` (também `auto-setup--…` e `session--…`);
  - `{"displaySetup":"uuid1+uuid2","name":"auto","savedAt":"ISO","entries":[{ "spaceUUID","title","bundleID","frame":[[x,y],[w,h]],"displayID","spaceIndex" }]}`.
- `frame` é `[[x,y],[w,h]]` em coordenadas globais do Quartz (origem no topo-esquerdo da tela principal).
  Reaproveitar exatamente esse shape facilita importar/exportar e depurar.
- Autosave a cada **5 minutos** + no shutdown; restore manual; restore ao reconectar conjunto de telas.
  Undo de restore por 5 minutos.
- Sessões (Pro) são outro arquivo (`session--…`), com terminal (pasta + comando; Claude Code vira
  `claude --continue`) e Chrome (abas). Restaurar abre janelas novas; chamar duas vezes duplica — o MCP
  avisa isso. Nós devemos também.
- "Windows back after restart" não é o mesmo que restore manual: roda quando cada app reabre suas janelas,
  casando bundleID + título, e pula apps que não abriram.

### 3.8 Notas e tempo

- Nota de uma linha ≠ notes file. A nota é metadado (≤500); a notes file é Markdown em
  `~/Documents/Spacepal Notes/<nome>.md`, criada com `# <nome>`, a nota e um `- [ ]`. O overview conta
  `- [ ]`/`- [x]` e fica verde em 100%.
- Tempo: `stats.json` observado = `{"2026-12-09":{"<spaceUUID>": 2086.74, …}}` — **segundos em Double**,
  por dia de calendário local. Conta só com o Space na tela e o Mac acordado. `time_spent` soma N dias
  (1–366, default 7), arredonda minutos e devolve `hours` com 2 casas.
- CSV é requisito de saída (o site promete exportação). Colunas mínimas: data, space, minutos.
- Ao remover um Space, o histórico continua e aparece como "Removed Space" (o MCP faz isso). Não apagar
  entradas antigas ao esquecer um nome.

### 3.9 Wallpapers

Pipeline do original, em ordem:
1. O Space tem `projectFolder`? Procurar logo com ranking: `logo|mark|logomark|wordmark` > app icon set >
   `icon-256/512/1024`/`apple-touch-icon` > `.icns` > `favicon.svg`; vetor vence bitmap; pastas
   `public/assets/static/brand/...` vencem pastas fundas; **descartar** screenshot, banner, social, og-image,
   mockup, test/fixture.
2. Sem logo → usar o ícone do Space (SF Symbol renderizado).
3. Fundo: gradiente na cor do Space (mais claro no Light Mode), nome pequeno num canto, na resolução da tela
   do Space.
4. Guardar cópia própria e reaplicar **ao entrar** no Space (o macOS esquece/“Show on all Spaces” sobrescreve).
5. `wallpaperSource`: `"file"` (escolhido pelo usuário) ou `"generated"`. **Nunca** substituir `file` sem o
   usuário pedir; `generated` pode ser regerado.
- Limites de entrada: PNG/JPEG/HEIC por magic bytes; 50 MB local, 20 MB via https; `https` é baixado e vira
  cópia local.
- Armadilha: wallpaper de formato diferente não pode empurrar o overview para fora da tela (bug 1.2.2).
  Sempre renderizar/ancorar pelo tamanho da tela.

### 3.10 Perfis e templates

- Profile = conjunto completo (nome, cor, nota, automações, e no original também wallpapers) com nome.
  Aplicar substitui tudo; antes, salva o conjunto atual sob o profile ativo (se havia um) para permitir
  voltar. Se nenhum estava ativo, avisa que o estado atual se perde.
- Template = JSON público e simples (documentado no site):

```json
{ "name": "Developer Spaces", "summary": "…",
  "slots": [ { "name": "Code", "symbol": "chevron.left.forwardslash.chevron.right",
               "colorHex": "#9B6BF4", "note": "Editor", "apps": ["com.microsoft.VSCode"], "urls": [] } ] }
```

  `apps` aceita bundleID **ou** nome na pasta Aplicativos; apps ausentes são pulados; aplica na ordem, na
  tela com menu bar; se faltam desktops, diz quantos adicionar.
- Não copiar os 5 templates do original (nomes, cores, ícones). Criar 5 próprios com a mesma **estrutura**.

### 3.11 Automações

- Gatilhos: **entrar** e **sair**. Ações de entrada: abrir apps; abrir URL/arquivo (inclusive `file://` e
  paths `~/…`); esconder apps sem janela aqui (Finder fica); enviar keystroke (`cmd+shift+1`, `f5`);
  abrir perfil de Chrome/Brave/Edge/Vivaldi/Arc pelo nome da pasta (`Default`, `Profile 1`); rodar Shortcut
  pelo nome; rodar shell com `/bin/zsh -lc` (direct).
- Duas condições para apps/URLs: "só na 1ª vez após login" (on) e "só quando o Space está vazio".
  "Set Up Now" ignora as duas.
- Variáveis: `SPACEPAL_SPACE_NAME`, `SPACEPAL_SPACE_NUMBER` (vazio em fullscreen), `SPACEPAL_SPACE_ID`.
  Output descartado (quem quiser log escreve em arquivo). No AltSpace, expor `ALTSPACE_*` e aceitar
  `SPACEPAL_*` como alias (barato e facilita migrar scripts).
- Master switch "Run Space automations" pausa tudo sem apagar.
- Armadilha: abrir app "um momento depois" da troca, senão a janela nasce no Space anterior.

### 3.12 Agentes de IA (o diferencial mais visível)

- Estados: `waiting` (permissão ou pergunta) e `done` (terminou o turno). **Idle no prompt = done**, não
  waiting (correção 1.2.13). Guardar `agent`, `agentName`, `agentMessage`, `agentSince` (ISO), `agentFolder`.
- Origens: Claude Code, Codex, Gemini CLI. O Spacepal instala 3 hooks em `~/.claude/settings.json` (com
  backup) e equivalentes para os outros; sem hooks, só as pastas aparecem.
- UI: contorno laranja no card (funciona com Reduce Motion), badge "Waiting"/"Done", contagem no menu bar,
  notificação curta com a mensagem do agente, som opcional.
- `⌃⌥J` vai para a sessão que espera há mais tempo e traz a aba do terminal à frente (iTerm/Terminal).
- Dados por Space que o overview mostra: `projectFolder`, `branch`, `changes`, `ports`. Clicar numa porta
  abre `http://localhost:<port>` numa janela nova **naquele Space**.
- Armadilha: não confundir "sessão existe" com "sessão espera". O MCP distingue "no news (working, idle, or
  hooks not set up)" — a UI também precisa desse terceiro estado, senão mente.

### 3.13 Preferências a expor (lista mínima)

| Grupo | Chaves |
|---|---|
| Geral | launch at login; run automations; stay on Dock click; keep apps with me (+ all apps); rearrange-Spaces check; switcher method (instant/classic); language |
| Aparência | menu bar style (name/number/name+number/icon/strip-numbers/strip-dots); HUD position + size + sound; name on desktop; large name; tema claro/escuro |
| Overview | open on (active/every display); show all displays; hide empty; hide fullscreen; capture previews; refresh interval; clear previews; private apps |
| Atalhos | modifier (⌃⌥/⌃⌘/⌥⌘/all/off); overview key; wrap; skip empty; current-space-goes-back; grid columns; up/down step; enable/disable prev/next/last/move-with-shift |
| Janelas | follow after move; remember window positions (+ interval); restore on reconnect; prepare to unplug; focus memory; Space Lock; apps that belong here |
| Espaços | name/symbol/color/note/category/custom icon; automation; wallpaper |
| Tempo | tracking on/off; CSV export |
| Backup | export/import; iCloud sync; clear previews |
| Agentes | install hooks; waiting sound |

### 3.14 Onboarding, permissões e conflitos

- Passos do original: mover para `/Applications`; Acessibilidade (obrigatória); Screen Recording (opcional,
  só preview); desligar "Automatically rearrange Spaces based on most recent use" em Desktop & Dock.
- Cada botão **diz o que abre** ("Accessibility", "Screen Recording", "Desktop & Dock", "Keyboard
  Shortcuts") e o passo vira "Skip for Now" até a permissão entrar (fix 1.2.16).
- Conflitos de atalho são listados com o app que os segura e um botão para encerrá-lo. Não basta falhar.
- Acessibilidade e Screen Recording **sobrevivem a updates** (1.2.0). Assinatura estável/ad-hoc atrapalha;
  instalar em `/Applications` é o que mantém o TCC estável — por isso é P0 no roadmap.

### 3.15 Multi-display, fullscreen e mudanças de monitor

- Numeração global 1..N na ordem do Mission Control; o menu agrupa por tela.
- Overview pode abrir em cada tela (com os Spaces dela) ou juntar todos.
- Space de fullscreen: nomeado pelo app, não removível por `remove-desktop`, não recebe janela, janela
  fullscreen não sai. Mensagens específicas.
- Monitor desconectado/tampa/wake: nomes ficam (14 dias); layout é por conjunto de telas; `eject` move
  janelas para fora do monitor antes de desplugá-lo; ao reconectar, restaura o layout daquele conjunto.
- O app já lida com 2 telas nesta máquina (`state.json` com dois `display` UUIDs). O que falta é a
  semântica de "por tela", não a leitura.

---

### 3.16 Integrações: AppleScript, Shortcuts, Raycast e estado

- AppleScript: publicar um `.sdef` próprio com os mesmos nomes de comando/propriedade do original (é
  vocabulário público; copiar os **nomes** é integrar, não plagiar). O handler pode só montar um
  `altspace://` e chamar o `CommandRouter` — uma implementação, dois contratos.
- Shortcuts/App Intents: 5 ações com os mesmos nomes (Switch to Space, Go Back to Last Space, Move Front
  Window to Space, Switch Profile, Get Current Space Name). Siri sai de graça das Intents.
- Raycast/Stream Deck/Alfred/BetterTouchTool: não precisa de extensão nossa; documentar que qualquer
  ferramenta que abra URL usa `altspace://` e que `state.json` é a fonte de leitura.
- `state.json` para terceiros (SketchyBar/Hammerspoon): manter `spaces[]` plano e estável, com `id`, `number`,
  `name`, `note`, `color`, `symbol`, `isActive`, `isFullscreen`, `apps[]`; mudar schema = subir `version`.
- API HTTP local (opcional, 127.0.0.1, token) é P2: o mesmo efeito já sai por `altspace://` + `state.json`,
  e abrir porta é superfície de risco sem necessidade. Se vier, off por padrão e só loopback.

---

## 4. Detalhe por área (AltTab) — semântica exata

### 4.1 A máquina de estados do hold-to-cycle

É o coração do AltTab e o que o AltSpace ainda não tem. Ordem dos eventos, com os defaults:

1. **keyDown do hold** (⌥): não faz nada sozinho; só marca que o modificador está pressionado.
2. **keyDown do next** (Tab, ou `` ` `` no 2º atalho), com o hold pressionado:
   - sem sessão → cria a sessão, agenda a exibição (delay 100 ms) e seleciona **a janela anterior** (o
     segundo item desenhado, quando o primeiro é a janela atual — o "default pick" que faz um toque rápido
     de ⌥Tab ir para a janela anterior);
   - com sessão → cicla para frente (`leading`), com auto-repeat pelo key repeat do sistema.
3. **keyDown de ⇧** (modificador puro, `previousWindowShortcut` default ⇧): cicla para trás; com repeat.
4. **keyUp do hold**:
   - estilo **Focus** (default) → **confirma** a seleção e foca a janela;
   - estilo **Hold** → não faz nada; o switcher fica aberto até Return/Esc;
   - estilo **Search** → não faz nada (abriu buscando; Return foca, Esc limpa/fecha).
5. **keyUp com commit bloqueado**: quando o estilo é Search, ou quando o atalho foi disparado com
   `forceDoNothingOnRelease`, soltar **não** troca.
6. **Esc**: se está buscando, limpa; se não, fecha sem trocar.
7. **Ação em tile** (W/M/F/Q/H): "compromete" a seleção com aquela janela antes de agir; a lista reordena e
   a seleção segue a janela, não o índice (senão F fullscreenava a janela errada).
8. Eventos podem chegar fora de ordem ou sumir; o original tem uma rede de segurança que verifica se o hold
   já está "up" e confirma uma única vez. Implementar um `settleLostRelease()` idempotente.

Detalhes que definem a sensação:
- O commit é **no release**, não no keyDown. Um toque rápido de ⌥Tab = trocar para a janela anterior.
- O delay de 100 ms evita o painel piscar em toques rápidos, mas a **seleção lógica** já existe antes de
  pintar; um release durante o delay ainda troca.
- Repetir o atalho (Tab) durante o hold **cicla**, não alterna. Alternar é o comportamento do AltSpace hoje.

### 4.2 Estilos, tamanhos e temas

- **Thumbnails** (default): screenshots; `rowsCount` 5/4/3 (small/medium/large) em tela horizontal, 8/7/6
  em vertical; ícone 16/26/28; fonte 13/14/16; padding 18 (26 no macOS 26); raio 23/43.
- **App Icons**: sem screenshot, 1 linha, ícone 70/110/150, largura 4–30% da tela.
- **Titles**: lista de 1 linha, ícone 18/24/30, largura 60–90% da tela, fonte 13/14/16.
- **Auto** = Large com o nº de linhas calculado; nunca "aleatório".
- Tema Light/Dark/System; no macOS 26 com Liquid Glass no estilo ícones, sem sombra no painel; Reduce
  Transparency → fundo sólido; Reduce Motion → fade em vez de zoom.
- Altura máxima do painel: 80% da tela; largura "confortável" pela resolução física.

### 4.3 Preview panel

- Mostra a janela selecionada **em tamanho real**, no lugar/tamanho dela, na frente de todas as janelas,
  mas **abaixo** do painel do switcher (nível `tiles.level - 1`), com fade-in de 0,3 s.
- Não pode virar key window: se virar, rouba o teclado da janela que acabou de receber o foco.
- Só buscar frames em resolução cheia para a selecionada e vizinhas; cache LRU (~10) e liberar ao fechar.

### 4.4 Badges

| Badge | Símbolo | Quando | Tooltip |
|---|---|---|---|
| Space | número circulado | janela em Space identificável, se labels ligados | "Window is on Space N" |
| Todos os Spaces | estrela circulada | `isOnAllSpaces` (ou índice > 30) | "Window is on every Space" |
| Oculta | barra circulada | app oculto (⌘H) | "App is hidden" |
| Fullscreen | + circulado | janela em fullscreen | "Window is fullscreen" |
| Minimizada | − circulado | janela minimizada | "Window is minimized" |

- `hideStatusIcons` esconde oculta/fullscreen/minimizada; `hideSpaceNumberLabels` (default **true**) esconde
  o número. Não desenhar badges quando `isSingleSpace`.
- No AltSpace o badge de Space precisa vir do `windowSpaceMap` (já temos) e **não** do nome do Space atual.

### 4.5 Busca

- `S` (com o hold pressionado, ex. ⌥S) entra/sai da busca; o campo começa vazio; Esc limpa e depois fecha.
- Normalização: remove espaços, dobra acento e caixa. Match por tiers, do melhor para o pior:
  1. texto inteiro igual;
  2. texto começa com a query;
  3. alguma **palavra** começa com a query;
  4. substring contígua;
  5. subsequência (último recurso).
- Pontuação do app é multiplicada por 1,02 para desempatar a favor do nome do app contra o título.
- Realce: trecho que casou no título e no ícone do app. É o que faz "achar" parecer instantâneo.

### 4.6 Exceções

- Por app (`bundleIdentifier`), dois eixos independentes:
  - `hide`: `never` / `always` / `when no open window` / `window title contains` / `does not contain`
    (lista de strings);
  - `ignore`: `never` / `always` / `when fullscreen`.
- "Hide" tira do switcher; "ignore" mantém mas não conta como candidata (ex.: máquinas virtuais/remotas).
- Persistência tolerante: valor desconhecido não pode zerar a lista inteira (bug 11.10.2 do original).
  Migrar campo a campo.

### 4.7 Múltiplos atalhos e filtros por atalho

- 1 a 9 atalhos. Cada um tem: hold key, next key, e um conjunto próprio de filtros — apps, Spaces, telas,
  minimizadas, ocultas, fullscreen, apps sem janela, ordem, agrupamento, abas, estilo/tamanho/tema/preview.
- Defaults: atalho 1 = ⌥Tab, todas as janelas, todos os apps/Spaces/telas, minimizadas/ocultas/fullscreen
  "Show", sem janela "Show at the end", ordem por foco recente, todas as janelas (não 1 por app), abas numa
  janela só. Atalho 2 = ⌥` + **Active app**.
- O "override por atalho" é o que permite ter ⌥Tab visual e ⌥` só títulos. É Pro no original; no AltSpace é
  livre, mas precisa existir.

---

## 5. Comandos `altspace://` (contrato de integração)

Regras: esquema `altspace`, host = comando, primeiro path component = referência (número, nome ou `current`),
query = parâmetros. Aceitar `to`, `text` e `name` como aliases (o Spacepal usa nomes diferentes em lugares
diferentes: `?name=` no rename, `?text=` na nota, `?to=` no estilo). Comando desconhecido é ignorado.
Espaço na referência: número ou nome com a mesma regra de match do SP-001.

| Comando | Efeito | Estado | Critério |
|---|---|---|---|
| `switch/<ref>` | troca para o Space | **[existe]** | `state.json.current` = nome do alvo em ≤1,5 s |
| `switch/current` | volta ao Space anterior (flip-flop) | **[falta]** | chamar no Space atual troca para o anterior |
| `next` / `previous` | vizinho, com wrap | **[existe]** | do último, `next` vai ao primeiro |
| `up` / `down` | linha do grid | **[falta]** | com 3 colunas, `down` do 2 vai ao 5 |
| `back` | último Space | **[existe]** | alterna entre dois |
| `recent` | volta 1; encadeia em ≤1,5 s | **[falta]** | 3 chamadas rápidas = 3 Spaces atrás |
| `overview` | abre/fecha overview | **[existe]** | toggle; `state.json` não muda |
| `quick-switch` | abre Quick Switch | **[falta]** | abre com campo focado |
| `quick-move` | abre Quick Move | **[falta]** | Return move a janela da frente |
| `windows` | janelas deste Space | **[falta]** | lista só as janelas de `currentSpace` |
| `windows/all` | busca todas as janelas | **[existe]** | lista todos os Spaces |
| `launcher` | abrir app aqui | **[falta]** | app abre no Space atual |
| `scratchpad` | toggle do app escolhido | **[falta]** | aparece/esconde sobre o Space |
| `move-window/<ref>` | move a janela da frente | **[bloqueado]** | frame preservado; Space de destino correto |
| `move-window/next` / `previous` | idem vizinho | **[bloqueado]** | idem |
| `snap/<pos>` | left/right/top/bottom, 4 quartos, 5 terços, maximize, center | **[falta]** | frame exato ±1 px |
| `next-display` | manda a janela para a próxima tela | **[falta]** | muda de tela, mesmo Space |
| `rename/<ref>?name=` | renomeia; vazio = default | **[parcial]** | aceitar `name` (hoje só `to`); vazio → "Desktop N" |
| `style/<ref>?symbol=&color=&logo=` | ícone/cor/imagem | **[falta]** | host `style` único (hoje `color`/`symbol` separados); campos vazios removem; `logo` vira ícone |
| `note/<ref>?text=` | nota (≤500) | **[parcial]** | aceitar `text` (hoje só `to`); vazio remove |
| `wallpaper/<ref>?image=\|generate=1\|remove=1` | papel do Space | **[falta]** | aplica ao entrar; remove volta ao normal |
| `profile/<name>` | aplica profile | **[falta]** | nomes/cores/notas trocam juntos |
| `template/<name>` | aplica template | **[falta]** | preenche na ordem; avisa desktops faltando |
| `setup/<ref>` | roda automação agora | **[falta]** | ignora "1ª vez" |
| `save-layout` | grava layout | **[falta]** | arquivo com N entradas |
| `restore-layout` | restaura layout | **[falta]** | frames ±1 px |
| `undo-layout-restore` | desfaz (5 min) | **[falta]** | volta ao estado pré-restore |
| `eject` | prepara para desplugar | **[falta]** | janelas saem do monitor externo |
| `session-save/<ref\|all>` | grava terminais/Chrome | **[falta]** | arquivo `session--…` |
| `session-restore` | reabre | **[falta]** | janelas nos Spaces certos |
| `save-space` | salva e fecha o Space | **[falta]** | reabrir restaura |
| `minimize-all` | minimiza o Space | **[falta]** | só janelas do Space |
| `undo-minimize` | desfaz | **[falta]** | restaura as minimizadas |
| `add-desktop` | novo desktop | **[falta]** | contagem +1; limite 16 com mensagem |
| `remove-desktop/<ref>` | remove | **[falta]** | contagem −1; fullscreen recusa |
| `presentation` / `presentation/on\|off` | modo apresentação | **[falta]** | exibição vira "Desktop N", dados reais intactos |
| `hold-windows/<segundos>` | segura janelas novas por N s | **[falta]** | browser não puxa de volta |
| `open-url?url=&space=&stay=` | abre link no Space | **[parcial]** | nova janela; volta se `stay=false` |
| `notes/current` | abre a notes file | **[falta]** | cria/abre o `.md` do Space |
| `tidy/scan` / `tidy` | analisa / aplica Tidy | **[falta]** | `tidy.json.updatedAt` muda |
| `tidy/all-report` | relatório global | **[falta]** | lista janelas com `suggest`/`fits` |
| `tidy/terminals` | lista abas de terminal | **[falta]** | tty, pasta, sessão |
| `move-tab?url=&space=` | move aba do Chrome | **[falta]** | aba no Space alvo, histórico mantido |
| `move-browser-window?id=&space=` | move janela do Chrome | **[falta]** | janela no Space alvo |
| `move-app-window?id=&space=` | move janela de app | **[falta]** | idem |
| `rename-terminal?tty=&title=` | renomeia aba | **[falta]** | título na aba muda |
| `new-project?folder=&name=&command=&url=` | cria Space de projeto | **[falta]** | desktop com nome da pasta + terminal nela |
| `next-agent` | vai à sessão que espera há mais tempo | **[falta]** | foca a janela/aba certa |
| `settings` / `settings/<tab>` | abre Settings na aba | **[falta]** | general, windows, shortcuts, appearance, spaces, profiles, stats, backup |
| `diagnostics` | copia relatório | **[parcial]** | `--doctor` existe; falta copiar ao clipboard pela rota |
| `tour` | abre o tour | **[falta]** | abre nível 1 |

---

## 6. MCP — as 34 ferramentas a cobrir

O `mcp/` do AltSpace lê `~/Library/Application Support/AltSpace/state.json` e envia `altspace://`. Nada de
rede. Cada ferramenta abaixo tem o comando equivalente; a coluna "Requer" diz o que precisa existir antes.

| Tool | Equivalente | Requer | Pri |
|---|---|---|---|
| `list_spaces` | ler `state.json` | `spaces[]` plano com todos os campos (SP-105) | P0 |
| `current_space` | filtrar `isActive` | idem | P0 |
| `switch_space` | `switch/<n\|nome>`, `next`, `previous`, `back` | SP-036/037/039 | P0 |
| `move_window_to_space` | `move-window/<ref\|next\|previous>` | SP-052 | P0 |
| `open_url` | `open-url?url&space&stay` | SP-100 | P1 |
| `time_spent` | ler `stats.json` | SP-077/078 | P1 |
| `agent_sessions` | ler `state.json` campos `agent*` | SP-092/096 | P1 |
| `terminal_sessions` | `tidy/terminals` | SP-099 | P2 |
| `rename_terminal` | `rename-terminal` | SP-099 | P2 |
| `inspect_project` | lógica local no MCP (sem app) | nada | P2 |
| `new_project_space` | `new-project` | SP-098 | P2 |
| `rename_space` | `rename` + `style` | SP-001/003/005 | P0 |
| `set_space_note` | `note` | SP-006 | P1 |
| `sync_space` | `style?logo=&color=` | SP-004 | P2 |
| `set_space_wallpaper` | `wallpaper` | SP-080..082 | P2 |
| `open_overview` | `overview` | SP-019 | P0 |
| `list_profiles` | ler `profiles.json` | SP-083 | P1 |
| `apply_profile` | `profile/<nome>` | SP-083 | P1 |
| `apply_template` | `template/<nome>` | SP-085 | P1 |
| `set_up_space` | `setup/<ref>` | SP-086 | P1 |
| `save_window_layout` | `save-layout` | SP-065 | P1 |
| `restore_window_layout` | `restore-layout` | SP-065/053 | P1 |
| `save_sessions` | `session-save/<ref\|all>` | SP-069 | P2 |
| `restore_sessions` | `session-restore` | SP-069 | P2 |
| `place_window` | `snap/<pos>` / `next-display` | SP-056/057 | P1 |
| `set_presentation_mode` | `presentation/on\|off` | SP-079 | P1 |
| `add_desktop` | `add-desktop` | SP-030 | P1 |
| `remove_desktop` | `remove-desktop/<ref>` | SP-030 | P1 |
| `tidy_report` | `tidy/scan` + ler `tidy.json` | SP-071 | P2 |
| `tidy_up` | `tidy` | SP-071 | P2 |
| `move_tab` | `move-tab` | SP-071 | P2 |
| `move_browser_window` | `move-browser-window` | SP-071 | P2 |
| `tidy_all_report` | `tidy/all-report` + `tidy-all.json` | SP-073 | P2 |
| `move_app_window` | `move-app-window` | SP-073 | P2 |

Prompts a oferecer: `new_project` (pasta → Space pronto) e `name_terminals` (nomear abas). Skill `/spacepal`
equivalente: um `SKILL.md` que nomeia, estiliza, move abas e reporta — sem copiar o texto do original.

---

## 7. Formatos de dados (o que já existe e o que modelar)

### 7.1 `state.json` do Spacepal (observado, v1)

```json
{ "current": "Desktop 2", "version": 1, "updatedAt": "2026-12-09T14:53:17Z",
  "spaces": [ { "id": "<UUID>", "number": 1, "name": "Desktop 1", "display": "<UUID>",
                "isActive": false, "isFullscreen": false, "apps": ["App A","App B"],
                "symbol": "rectangle.on.rectangle", "hasCustomName": false,
                "hasWallpaper": false } ] }
```

- `id` é UUID do Space; `number` é global; `display` é UUID da tela; `isActive` é **por tela** (pode haver
  mais de um `true` em multi-display).
- Campos que aparecem quando aplicáveis: `note`, `color`, `agent` (`waiting`/`done`), `agentName`,
  `agentMessage`, `agentSince`, `agentFolder`, `projectFolder`, `branch`, `changes`, `ports`,
  `hasWallpaper`, `wallpaperSource` (`file`/`generated`/null), `wallpaperFile`, `wallpaperLogo`.
- O MCP tolera `.passthrough()`: campos extras não quebram. O AltSpace deve manter o **plano** `spaces[]`
  (além de `displays[]`) para ser consumível por scripts e pelo MCP sem tradução.

### 7.2 `spaces.json` (metadados por Space)

O MCP lê `meta[spaceID].automation.terminals[].folder/.command`. Modelo recomendado, espelhando o original:

```json
{ "<spaceUUID>": { "name": "API", "symbol": "hammer", "color": "#F59E0B", "note": "Cliente B",
    "category": "Work",
    "automation": {
      "terminals": [ { "folder": "/Users/me/dev/api", "command": "claude" } ],
      "onEnter": [ { "kind": "app", "bundleID": "com.apple.mail" },
                   { "kind": "url", "value": "http://localhost:3000" } ],
      "onLeave": [ { "kind": "shell", "command": "pkill -f music" } ] } } }
```

- `automation.terminals` é o que dá ao overview o branch/ports e ao `open_url` o "Space do projeto".
  Sem isso, SP-033/SP-097 não existem.
- Guardar também `lastSeen` (para os 14 dias) e `order` (reordenação visual).

### 7.3 `stats.json`

`{"2026-12-09":{"<spaceUUID>":2086.74,"<spaceUUID>":47.42}}` — segundos Double por dia local. Somar no
`didChangeSpace` e a cada tick com o Space na tela; gravar no mínimo a cada 60 s (não a cada segundo).

### 7.4 `Layouts/`

`<tipo>--<uuid1>+<uuid2>.json`, `tipo ∈ {auto, auto-setup, session}`; `entries[]` com `spaceUUID`, `title`,
`bundleID`, `frame:[[x,y],[w,h]]`, `displayID`, `spaceIndex`. `savedAt` ISO. Reaproveitar o shape.

### 7.5 `tidy.json` / `tidy-all.json` / `terminals.json`

- `tidy.json`: `{browser, updatedAt, spaces:[{number,name,isActive,folder?,repos[],ports[]}], windows:[{id,title,space,spaceNumber,tabs[]}], suggestions:{windows:[{id,title,space,to,reason}],tabs:[{url,space,to,reason}]}}`.
  URLs de abas **sem query string** (privacidade).
- `tidy-all.json`: `{pro, updatedAt, movesBackgroundWindows, generalDesktop, spaces:[{number,name,isActive,folder,note}], windows:[{id,app,title,space,suggest?,fits?,reason?,terminalName?,folder?}]}`.
- `terminals.json`: `{updatedAt, denied?, tabs:[{tty,app,number,space,folder,title,running[],sessionId?,savedTitle?,agent?}]}`.
- `ai-usage.json`: `{since, daily:{"YYYY-MM-DD":{backend:{calls,failed,input,output,cached,costCalls,costUSD,unknownTokens}}}, monthly:{…}, entries:[{id,date,backend,model?,feature,ok,input,output,cached,costUSD}]}`.

### 7.6 Perfis e templates

`profiles.json` = `[{name, slots:[{name,symbol,colorHex,note,apps[],urls[]}], slotCount}]` (a última chave é
inferida; o MCP só lê `name`). Template = o JSON público da seção 3.10. Versionar os dois.

---

## 8. O que o Spacepal faz e não está documentado em lugar nenhum

Tudo aqui é **inferência explícita**, com a evidência ao lado. Não tratar como contrato do original; tratar
como hipótese a validar no AltSpace.

| # | Comportamento inferido | Evidência |
|---|---|---|
| U-01 | `hold-windows/<n>` recebe **segundos** e suspende a regra "Keep with me" por N s, para uma janela nova (do browser) ficar onde abriu | o MCP chama `hold-windows/8`, espera 1,8 s e volta; o changelog diz "leaves new windows where they open for a few seconds" |
| U-02 | O `8` de `hold-windows/8` é folga empírica (> criação da janela + troca), não um valor semântico | mesma chamada, com `sleep(300ms)` + `sleep(1800ms)` no código |
| U-03 | Arquivos entregues ao app (logo, wallpaper) são copiados para `<Application Support>/Spacepal/Incoming/<uuid>.<ext>` porque a versão App Store só lê o próprio container | `incomingDir()`/`stage()` do MCP |
| U-04 | O ícone de um Space pode ser **imagem**, não só SF Symbol; `style/<n>?logo=` troca o ícone e `?color=` ajusta a cor a partir do logo | `sync_space` + `style` com `logo`; `wallpaperSource` |
| U-05 | `state.json` é reescrito **depois** da animação/troca e o app confirma por polling; por isso o MCP espera 150 ms × até 2,5 s | `waitForSwitch()` |
| U-06 | Trocar para o Space em que já se está é tratado como "voltar" (flip-flop); o MCP evita chamar `switch` nesse caso | comentário "Spacepal treats switch to the Space you are on as back-and-forth" |
| U-07 | O layout de janelas é salvo por **conjunto de displays** (UUIDs ordenados unidos por `+`), não por layout global | nome dos arquivos `auto--A+B.json` e campo `displaySetup` |
| U-08 | Existe um autosave separado do save manual (`auto` vs `auto-setup`) e uma sessão separada (`session`) | três prefixos de arquivo distintos |
| U-09 | Tempo é gravado em **segundos fracionários** e por dia de calendário local, não por UTC | `stats.json` com `2086.740374803543` |
| U-10 | O título de uma janela pode mudar entre o save e o restore; o casamento forte é `bundleID`, título é desempate | entradas de layout têm os dois |
| U-11 | Sessões de terminal são salvas como `claude --continue` quando a sessão é Claude Code | changelog 1.2.2 |
| U-12 | O Mission Control overlay depende da Spaces Bar exposta por Accessibility e é refeito a cada abertura; não há injeção no Dock | página de features + fixes "aparece toda vez, inclusive após restart do Dock" |
| U-13 | Os hooks de agente marcam `waiting` só em permissão/pergunta e `done` em fim de turno; idle no prompt é `done` | changelog 1.2.13 |
| U-14 | O menu bar pode exibir uma "faixa" com todos os Spaces (números ou bolinhas), não só o atual | página de Mission Control, tabela "Menu bar" |
| U-15 | O overview pode abrir um painel **por tela** e cada um lista só os Spaces daquela tela | changelog 1.2.0 "An overview on every display" |
| U-16 | O app mantém nomes de Spaces ausentes por 14 dias; depois esquece | changelog 1.2.21 |
| U-17 | O `recent` tem janela de encadeamento de 1,5 s e reinicia depois | docs `/docs/#url-scheme` |
| U-18 | A API HTTP local usa `GET /spaces` sem token (leitura) e `POST /command?url=` com token | `/integrations/` |
| U-19 | O Tidy aprende "onde você costuma manter um site" por **dias separados**, não por checagens de 90 s | changelog 1.2.16 |
| U-20 | Em macOS sem move de background, o restore de layout restaura **posições** mas não troca de Space | descrição de `restore_window_layout` + página de move |

---

## 9. Top 10 gaps (por impacto percebido)

Ordenado pelo que o usuário sente no primeiro dia. "Impacto" = quantas vezes por dia + quantas features
dependem disso.

| # | Gap | Por que dói | IDs | Esforço |
|---|---|---|---|---|
| 1 | **Mover janela entre Spaces** (frente e background) | Sem isso não existe mover, trazer com ⌘Return, regras de app, Space Lock, restore de layout nem "keep with me". É metade do produto | SP-052, SP-053, SP-045, SP-047, SP-060..062, SP-067, SP-068 | Alto (spike de API + fallback drag) |
| 2 | **Hold-to-cycle de verdade no switcher** | É a assinatura do AltTab: toque rápido = janela anterior; segurar = ciclar; soltar = confirmar. Hoje é toggle e "parece outro app" | AT-002, AT-003, AT-004, AT-005 | Médio |
| 3 | **Mission Control com os nomes** | É a feature que faz o usuário mostrar o app para alguém. Sem ela, "renomear desktop" continua invisível no lugar onde ele olha | SP-011, SP-010, SP-018 | Alto (AX + overlay por tela) |
| 4 | **Buscar janela e trazer para cá (⌘Return)** + Return vs ⌘Return | É o fluxo "perdi a janela": buscar em todos os Spaces e decidir entre ir ou trazer. Hoje só filtra | SP-047, SP-048, SP-100 | Médio (depende de 1) |
| 5 | **Layout restore + janelas de volta no restart** | O usuário reinicia/reconecta monitor todo dia; prometer isso e não cumprir quebra a confiança no app inteiro | SP-065..068, SP-121 | Alto (depende de 1) |
| 6 | **Notas + tempo por Space** | São as duas coisas que fazem o Space "ser um projeto" e não um número. Também alimentam overview, checklist e CSV | SP-006, SP-014, SP-076..078, SP-032 | Baixo/Médio |
| 7 | **Agentes IA waiting/done + ⌃⌥J** | É o diferencial de 2026 e o motivo de o público dev usar o Spacepal. Card laranja + ir para quem espera | SP-092, SP-094, SP-096, SP-033 | Médio |
| 8 | **Estilos + preview + badges do AltTab** | Sem estilos, o switcher só serve para quem gosta de thumbnail; preview e badges são o que dá confiança de "é a janela certa" | AT-014, AT-018, AT-019, AT-021 | Médio |
| 9 | **Integrações: `altspace://` completo + AppleScript + MCP** | Sem isso o app é uma ilha; com isso vira plataforma (Raycast, Stream Deck, agentes, scripts). O MCP é o caminho de menor esforço para "IA controla meus Spaces" | SP-101..106 | Médio |
| 10 | **Regras de app / Space Lock / Stay on Dock click** | É o que impede o macOS de arrancar o usuário do Space. Depende de 1, mas é o que mais reclamações evita | SP-060..064 | Médio (depende de 1) |

Fora do top 10, por ordem de retorno: automações (SP-086), perfis/templates (SP-083/085), wallpapers
(SP-080), onboarding (SP-110), presentation mode (SP-079), multi-tela por painel (SP-021).

---

## 10. Contagem e manutenção

- **155 features** na tabela mestra: **122 do Spacepal** (SP-001…SP-122) e **33 do AltTab** (AT-001…AT-033).
- Superfícies adicionais catalogadas: **34 ferramentas MCP** + **2 prompts** + **51 comandos `altspace://`**
  + **10 formatos de arquivo** + **20 comportamentos inferidos (U-01…U-20)**.
- Regra de manutenção: toda feature nova entra na tabela com ID, critério verificável e prioridade **antes**
  do código. Se o critério não puder ser testado por comando/observação, reescreva o critério.
- Este documento não substitui `docs/QA.md` (casos de teste) nem `docs/AGENT-CONTRACT.md` (donos de arquivo).
  Ele diz **o que** e **como provar**; os outros dizem **onde** e **quem**.

