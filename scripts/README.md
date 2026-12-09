# scripts/ — QA do AltSpace

Tudo que prova que o app funciona sem depender de "olhar e achar que está bom".

Nada aqui instala dependências: os helpers são arquivos Swift deste diretório, compilados com o
`swiftc` do sistema para `/tmp/altspace-qa/` na primeira execução.

## Um comando

```bash
./scripts/qa.sh
```

Testa o app **instalado** (`/Applications/AltSpace.app`), que é o que tem assinatura estável e
Acessibilidade/Gravação de Tela concedidas. Para outro bundle:

```bash
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh
ALTSPACE_APP=build/AltSpace.app ./scripts/qa.sh --build
```

São **59 asserções** no ambiente padrão (2 displays, 6 Spaces): diagnóstico, salto por atalho e
por API, `spaces.json`, janela de Setup, foco de janela entre Spaces, matriz de atalhos, previews,
rename, crash, estabilidade (5 ciclos por painel) e idempotência. Detalhes em
[`docs/QA.md`](../docs/QA.md#cobertura-automatizada).

Saídas em `/tmp/altspace-qa/`:

| Caminho | O quê |
|---|---|
| `qa.log` | log completo, com cada `PASS`/`FAIL`/`SKIP` |
| `result.json` | resumo legível por máquina (`total`, `pass`, `fail`, `skip`, `failed`) |
| `evidence/` | doctor, candidatos de foco, matriz, rename, setup, selftest, preview |
| `screenshots/` | `setup.png`, `preview-overview.png` |
| `app.log` | stdout/stderr das instâncias que a suíte lançou |
| `spaces.json.bak` | backup do estado do usuário |

Exit codes: `0` tudo verificado · `1` falhou · `2` pré-condição · `3` incompleto (tela bloqueada).

### Quando a tela está bloqueada

O macOS descarta teclas sintéticas com a sessão bloqueada ou com Secure Input ativo. A suíte
detecta no início **e antes de cada grupo interativo**, imprime o motivo e marca os testes de
teclado/visuais como `SKIP`, terminando com exit `3` — não é falha do app.

### Reinício externo do app

Se o app for reinstalado durante o QA, a suíte descobre o PID novo e repete **uma vez** a matriz de
atalhos e a estabilidade. Se o reinício persistir, os testes de RSS/processo viram `SKIP` com os
PIDs antigo e novo, em vez de acusar crash. Ela nunca mata um PID que não iniciou.

## `screenshots.sh`

```bash
./scripts/screenshots.sh
```

Abre cada painel a partir do shell e captura **somente a janela do painel** com
`screencapture -x -o -l <windowID>`. Recusa rodar com a tela bloqueada e falha se o PNG tiver menos
de 20 KB (captura vazia por falta de permissão).

## Helpers (compilados, não instalados)

| Arquivo | Para quê |
|---|---|
| `compile-helpers.sh` | compila todos os helpers + `tools/sendkey.swift` em `/tmp/altspace-qa/` |
| `space-state.swift` | `dump` (displays, Space atual, ids) e `switch <uuid> <id>` via SkyLight |
| `panel-window.swift` | janelas on-screen de um PID, maiores primeiro (`wid`, layer, tamanho) |
| `json-valid.swift` | valida JSON com Foundation (`plutil` não aceita JSON em toda versão) |
| `state-query.swift` | lê `state.json`/`spaces.json` por chave (inclusive `<uuid>#<n>`), encoda URL e compara JSON semanticamente |
| `image-stats.swift` | mede `stdev`, cores únicas e arestas de um PNG (prova que o painel não está em branco) |
| `app-info.swift` | frontmost, activation policy e reativação de um PID |
| `space-candidates.swift` | escolhe 1 janela por Space não-atual, só de app `.regular` |
| `focus-window.swift` | dispara `altspace://focus-window` com `open -g` e prova Space + frontmost |
| `shortcut-matrix.swift` | matriz de 18 atalhos, medindo os painéis pelo PID; restaura Spaces e frontmost |

Eles existem para a suíte **não** importar o executável do app nem duplicar a lógica de `CGS`:
`space-state` fala direto com o WindowServer e é o observador independente do estado.

## Regras de segurança da suíte

- Nunca `pkill -f AltSpace`. Cada instância iniciada é guardada por PID e morta por `kill <pid>`;
  antes de matar, o script confere que o comando daquele PID é exatamente o binário em teste.
- O Space atual de cada display é lido no início e restaurado no `trap EXIT/INT/TERM`; o app que
  estava frontmost é reativado (best-effort).
- `spaces.json` é copiado para `spaces.json.bak`. Se o conteúdo continuar semanticamente igual, o
  arquivo original é devolvido byte-a-byte; se o usuário mudou algo, o backup **não** sobrescreve.
- `--doctor` troca de Space por conta própria: a suíte fotografa antes de cada chamada e restaura.

## Rodar pedaços isolados

```bash
/tmp/altspace-qa/space-state dump                       # topologia atual
/tmp/altspace-qa/space-state switch <uuid> <id>         # troca e imprime switch=0 now=…
/tmp/altspace-qa/panel-window <pid>                     # janelas do app
/tmp/altspace-qa/sendkey 18 ctrl,alt                    # ⌃⌥1
/tmp/altspace-qa/space-candidates                       # candidatos de foco (TSV)
/tmp/altspace-qa/focus-window <uuid> <spaceID> <pid> "<title>" <resetID>
/tmp/altspace-qa/shortcut-matrix <pid>                  # matriz completa
/tmp/altspace-qa/image-stats <file.png>
```

## Problemas comuns

| Sintoma | Causa provável |
|---|---|
| `accessibility: false` no `--doctor` | conceda Acessibilidade ao AltSpace em Ajustes → Privacidade e Segurança |
| `captureAPI: denied` com `screenRecording: true` | build sem permissão de gravação de tela; a suíte falha de propósito |
| exit `3` e muitos `SKIP` | tela bloqueada ou Secure Input; desbloqueie e rode de novo |
| `carbonHotKeys` < 22 | Spacepal/AltTab ou outra instância segurando os atalhos |
| `leak_process_alive` SKIP com dois PIDs | o app foi reinstalado no meio do teste; rode de novo com o app estável |
| screenshots com < 20 KB | terminal sem Gravação de Tela, ou sessão bloqueada |
