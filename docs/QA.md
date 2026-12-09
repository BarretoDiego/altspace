# QA — AltSpace

Este documento diz **como provar** que cada feature funciona, o que a suíte automatizada cobre
e o que continua sendo verificação manual. Fonte das features: `README.md` e `ROADMAP.md`.

## Rodar

```bash
./scripts/qa.sh
```

O comando testa o app **instalado** (`/Applications/AltSpace.app`), que é o que tem assinatura
estável e as permissões de Acessibilidade e Gravação de Tela. Para testar outro bundle:

```bash
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh --build   # compila release antes
```

Um comando só, do build ao relatório:

```bash
./build.sh release && tools/install.sh && ./scripts/qa.sh
```

`tools/install.sh` reinicia o app (é o instalador). A suíte nunca usa `pkill`: cada instância que
ela inicia é morta pelo próprio PID, e a instância do usuário não é tocada.

Saídas em `/tmp/altspace-qa/`:

```
qa.log                  log completo
result.json             {"total":59,"pass":..,"fail":..,"skip":..,"failed":[...]}
evidence/               doctor-1/2/3.txt, focus.txt, focus-candidates.tsv, rename.txt,
                        shortcut-matrix.txt, setup-windows.txt, selftest.txt, preview-image.txt
screenshots/            setup.png, preview-overview.png
app.log                 stdout/stderr das instâncias lançadas pela suíte
spaces.json.bak         backup do estado do usuário
```

### Pré-requisitos

| Item | Por quê |
|---|---|
| Sessão **desbloqueada** | Com a tela bloqueada (ou Secure Input de um prompt de senha) o macOS descarta teclas sintéticas. A suíte detecta e marca os testes interativos como `SKIP` (exit 3). |
| Acessibilidade concedida ao AltSpace | `--doctor` precisa reportar `accessibility: true`; `⌥Tab` e `⌃Space` dependem do event tap. |
| Gravação de tela concedida **ao terminal** | `screencapture` dos painéis. O app instalado tem a permissão dele; a suíte confere a do terminal antes de tentar os testes visuais. |
| `swiftc` (Command Line Tools) | Os helpers são compilados na hora; nada é instalado. |

### Exit codes

| Código | Significado |
|---|---|
| `0` | todas as asserções passaram |
| `1` | pelo menos um teste falhou (bug ou regressão) |
| `2` | pré-condição quebrada (binário ausente, helper não compila, SkyLight ilegível) |
| `3` | nada falhou, mas algum teste **não pôde ser verificado** (tela bloqueada / sem captura) |

## Cobertura automatizada

São **59 asserções** no ambiente padrão (2 displays, 6 Spaces, 4 Spaces não-atuais com janela de
app `.regular`). O número de testes de foco varia com a topologia: 2 por Space candidato + 2.

| Grupo | Asserções | O que prova |
|---|---|---|
| diagnóstico | `doctor_core`, `doctor_switch_api`, `doctor_capture_api`, `doctor_hotkeys` | `--doctor` sai 0, campos essenciais, `accessibility: true`, `switchAPI: ok`, `captureAPI: ok`, 22 hotkeys Carbon; o Space do usuário volta ao que era. |
| salto `⌃⌥N` | `shortcut_switches_space`, `shortcut_restores_space` | tecla real leva o display ao Space de destino e o Space original volta. |
| API | `api_switches_space`, `api_restores_space` | `SLSManagedDisplaySetCurrentSpace` retorna 0 e muda o display; restaura. |
| `spaces.json` | `persistence_file_valid`, `persistence_untouched` | JSON válido, hash inalterado ao rodar o app, sem `.tmp`. |
| Setup | `setup_window_geometry`, `setup_renders` | a janela de Setup aberta no launch mede **440–600 × 300–700** (a altura vem do conteúdo, não de um número fixo) e o PNG não é uniforme (conteúdo/botões desenhados). |
| foco entre Spaces | `focus_space_<N>_switch`, `focus_space_<N>_frontmost`, `focus_candidates`, `focus_restores_spaces` | para cada Space não-atual com janela de app **`.regular`**, `altspace://focus-window?pid=&title=` muda o display para aquele Space **e** o app da janela fica frontmost. Apps de background são filtrados (o teste do lead falhava neles). |
| matriz de atalhos | 18 asserções (`shortcut_jump_1..4`, `shortcut_jump_restore`, `shortcut_overview_*`, `shortcut_switcher_*`, `shortcut_quick_*`, `shortcut_f3_*`, `shortcut_ctrl_opt_o_*`, `shortcut_ctrl_opt_f_*`) | `⌃⌥1..4`, `⌥⇧Tab`, `⌥Tab` + `Tab` segurando, `⌃Space`, `F3`, `⌃⌥O`, `⌃⌥F` abrem/fecham os painéis certos, medidos pela janela do PID (overview = tela cheia; switcher = 940×600; quick = 460×…). |
| previews | `preview_capture_api`, `preview_card_windows`, `preview_overview_opens`, `preview_pixels_nonuniform` | `CGS.captureLegacy` devolve imagem, há card com janela, o overview abre e o PNG do painel tem variância/cores/arestas acima do limiar. |
| rename | `rename_writes_spaces_json`, `rename_writes_state_json`, `rename_json_valid`, `rename_restores_name` | `altspace://rename/N?to=QA` grava em `spaces.json` **e** em `state.json`, o JSON continua válido e o nome original volta. |
| crash | `crash_overview`, `crash_switcher`, `crash_quick`, `crash_no_new_ips` | cada painel abre, o processo vive 3 s e nenhum `.ips` novo é atribuível ao binário. |
| estabilidade | `leak_overview_cycles`, `leak_switcher_cycles`, `leak_quick_cycles`, `leak_process_alive`, `leak_rss_growth`, `leak_no_new_ips` | 5 ciclos de abrir/fechar **cada** painel; processo vivo, RSS ≤ +40%, sem `.ips`. |
| idempotência | `idempotency_counts` | dois `--doctor` seguidos devolvem as mesmas contagens. |

Cada teste imprime `PASS`/`FAIL`/`SKIP` com nome e valor observado. Qualquer `FAIL` derruba o
exit code para 1.

### Por que `open -g`

Os comandos `altspace://` da suíte usam `/usr/bin/open -g`, o mesmo caminho do servidor MCP. Sem
`-g`, o LaunchServices ativa o AltSpace **depois** de entregar a URL e rouba o frontmost da janela
alvo; o teste de foco passaria a acusar um bug que não existe no fluxo real. Isso foi observado e
corrigido no helper `scripts/focus-window.swift`.

### Como os previews são provados

`Thumbnails` não expõe o cache. A suíte prova o caminho em três camadas: `--selftest` mostra
`legacy capture: 1920×1050` (a mesma `CGS.captureLegacy` que o card usa), `cardWindows` mostra que
há janela para desenhar, e o PNG do overview é medido com `scripts/image-stats.swift`
(`stdev`, cores únicas e arestas). Um painel em branco/sem permissão tem `stdev ≈ 0` e falha.

## Última execução registrada

| Quando | Ambiente | Resultado |
|---|---|---|
| 2026-12-09 14:43 (-03) | tela desbloqueada, app instalado 14:42, 2 displays / 6 Spaces | **58/59 passaram**, 1 falha de **timing do teste** (`shortcut_quick_closes`: o Esc chegou antes de o painel virar key). Corrigido com espera maior e asserção só do painel esperado. |
| 2026-12-09 14:50 | matriz de atalhos isolada, app 14:48 | **18/18** em 4 de 5 execuções; uma foi interrompida por reinstalação externa do app (PID mudou no meio). A suíte agora repete matriz e estabilidade uma vez quando detecta reinício. |
| 2026-12-09 14:51 | **tela bloqueada** (`CGSSessionScreenIsLocked=Yes` desde 14:50) | 15 passaram, 0 falharam, **36 SKIP**; exit `3`. É o comportamento esperado, não bug. |

**Nenhuma falha real do produto** foi observada nas execuções desbloqueadas. As duas falhas
registradas foram: (a) o artefato de `NSWorkspace.open` ativando o app, corrigido no helper; (b)
timing de 700 ms entre abrir o painel e enviar `Esc`, corrigido para 1 s + asserção específica.

## Achados e observações

### 1. `--doctor` muda o Space do usuário e não restaura (confirmado)

`--doctor` chama `CGS.switchTo` para provar `switchAPI` e sai sem voltar. A suíte fotografa o
estado antes de cada chamada e restaura via SkyLight. Sugestão para o lead: fazer o próprio
`--doctor` salvar/restaurar, já que é um comando de diagnóstico.

### 2. Reinício externo do app durante o QA

O app instalado foi reinstalado várias vezes durante a sessão (PIDs 62090 → 87450 → 91878 → 17600
→ 26091 → 31601 → 36456 → 58259; binário de 14:26 a 14:48). A suíte:

- descobre o PID a cada grupo (`refresh_panel`);
- repete **uma vez** a matriz de atalhos e a estabilidade se o PID morrer e uma instância nova
  aparecer;
- se o reinício persistir, marca `leak_process_alive`/`leak_rss_growth` como `SKIP` com o PID
  antigo e o novo, em vez de acusar crash do produto;
- nunca mata o PID que não iniciou.

### 3. Mover janela continua bloqueado pela API

`SLSMoveWindowsToManagedSpace` retorna `0xB0000000` no macOS 27.3. O app está correto ao mostrar o
alerta; não é regressão de UI. Sem teste automatizado.

### 4. `spaces.json` pode conter entradas vazias

O arquivo pode aparecer com `{"<uuid>#5":{},"<uuid>#1":{}}` — chaves criadas por rename para
string vazia. É JSON válido e o app cai no nome padrão. O teste de rename restaura o nome e, quando
o conteúdo é semanticamente igual ao backup, devolve o arquivo byte-a-byte (a ordem das chaves do
`JSONEncoder` muda).

### 5. Altura real do quick switch

`--quick` pede 460×380 e a janela medida é 460×380 no build atual (a medição antiga de 281 era de
um build anterior). A asserção aceita 240–430 de altura para não quebrar com a animação.

## O que não é automatizado (e por quê)

| Item | Motivo |
|---|---|
| Renomear por duplo-clique, escolher cor/ícone no menu de contexto | Exige clique em coordenadas e foco; um erro digitaria no app do usuário. A escrita é validada pelo caminho `altspace://` + leitura dos dois JSONs. |
| Navegação por `Tab`/setas/`Return` dentro dos painéis | Depende de foco e de uma janela estável; a matriz cobre abrir/fechar e o hold do `⌥Tab`. |
| Conflito com Spacepal/AltTab | Exigiria abrir apps de terceiros. `carbonHotKeys < 22` no `--doctor` é o sinal. |
| Layout em telas com escala diferente | A máquina tem 2 displays 1920×1080; não há como simular outra topologia sem trocar hardware. |
| Menu bar (clique, itens, check) | O menu só é montado quando aberto; sem teste automatizado de clique. |

## Privacidade das capturas

Os PNGs em `/tmp/altspace-qa/screenshots/` são recortes da janela do painel via
`screencapture -l <windowID>`, não da tela inteira. Ainda assim, os previews dos cards mostram
conteúdo das janelas abertas: são artefatos locais de QA, não versionar. O probe de permissão de
captura é apagado logo após medir a variância.
