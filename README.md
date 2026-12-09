# AltSpace

Um app de menu bar para macOS que junta o que o **Spacepal** faz com os desktops (Spaces) e o que o **AltTab** faz com as janelas — escrito do zero, em Swift/SwiftUI.

```
build/AltSpace.app      # o app (assinado ad-hoc)
Sources/AltSpace/       # código
_research/              # checkouts de leitura: spacepal-mcp (MIT) e alt-tab-macos (GPL-3.0)
```

## O que já funciona

Todos os atalhos são **configuráveis** em Ajustes → Atalhos (com gravador de combinação e detecção de conflito), e persistem em `shortcuts.json`.

| Recurso | Atalho padrão | Estado |
|---|---|---|
| Trocar de Space **sem animação/slide** | `⌃⌥1` … `⌃⌥0` | funciona |
| Switcher de janelas (estilo AltTab, segura para ciclar) | `⌘Tab` e `⌥Tab` | funciona |
| Overview de Spaces, grade ou **modo nativo** | `⌥⇧Tab` e `⌃Tab` | funciona |
| Tomar o gesto do Mission Control | `F3`, `⌃↑` | funciona |
| Nome, ícone e cor por Space, salvos localmente | — | funciona |
| Buscar Space por nome, app ou título de janela no overview | digitar | funciona |
| Renomear no lugar (double-click no nome) | — | funciona |
| Trocar por nome, estilo Spotlight | `⌃Space` | funciona (precisa de Acessibilidade) |
| Switcher de **todas as janelas** (AltTab), com o Space de cada uma | `⌃⌥F` | funciona |
| **Ajustes completos**: atalhos, layout, perfis, permissões, diagnóstico | menu → Ajustes… (⌘,) | funciona |
| **Layout persistente por arranjo de monitores** (salva sozinho, restaura ao ligar/trocar monitor) | Organise → Restore… | funciona |
| Menu bar com o nome do Space atual e lista de Spaces | — | funciona |
| Enviar a janela da frente para outro Space | `⌃⌥⇧1` … `⌃⌥⇧0` | implementado, **bloqueado pela API** (ver Pendências) |

## Permissões

- **Acessibilidade** — necessária para o event tap que captura `⌥Tab`, `⌃Space` e os demais atalhos globais (o sistema não entrega essas combinações por hotkey comum). Sem ela o menu bar funciona, os atalhos não.
- **Gravação de tela** — necessária para os previews. Sem ela os cards caem para o ícone do app (nada quebra).

O app pede as duas na primeira execução e o item "Grant permissions…" do menu reabre o pedido.

## Como funciona por dentro

Tudo é feito com as funções privadas do `SkyLight` que o WindowServer expõe há anos — **sem root, sem desligar SIP**:

| Necessidade | Função | Verificado nesta máquina (macOS 27.3) |
|---|---|---|
| Listar telas e Spaces | `CGSCopyManagedDisplaySpaces` | sim |
| Space atual | `CGSManagedDisplayGetCurrentSpace` | sim |
| Trocar de Space instantaneamente | `SLSManagedDisplaySetCurrentSpace` | sim — retorno 0, troca sem slide |
| Janelas por Space | `CGSCopyWindowsWithOptionsAndTags` (uma consulta por Space, invertida) | sim |
| Preview de janela sem permissão | `CGSHWCaptureWindowList` | sim (com Screen Recording; vazio sem) |
| Focar janela (mesmo em outro Space) | `_SLPSSetFrontProcessWithOptions` + `SLPSGetProcessPSN` | sim |
| Mover janela entre Spaces | `SLSMoveWindowsToManagedSpace` | **não** — retorna `0xB0000000` |

`CGSCopySpacesForWindows` existe mas devolve vazio no macOS 27; por isso a relação janela→Space é montada ao contrário, listando as janelas de cada Space.

## Limites legais (importante)

Não há engenharia reversa de binário aqui, e isso foi uma escolha:

- O Spacepal é um app fechado de US$ 7,99. **Descompilar o binário e copiar a interface pixel a pixel não é algo que eu faça** — viola os termos e o direito autoral da Halberd.
- O que dá para usar legalmente, e foi usado: o **dicionário AppleScript público** (`Spacepal.sdef`, dentro do bundle), o **servidor MCP MIT** (`HalberdLLC/spacepal-mcp`, que documenta cada comando e o esquema `spacepal://`), e os **arquivos JSON de estado** que o app escreve no seu próprio Mac. Isso descreve o comportamento sem copiar código.
- Este app implementa as **mesmas funções** com **código e desenho próprios**. Funcionalidade não é protegida por direito autoral; a expressão visual é. Por isso: mesmo layout de grid, mesmos atalhos, mesma ideia — ícones, textos e arte são nossos.
- O **AltTab é GPL-3.0**. O checkout em `_research/alt-tab-macos` é referência de leitura (as assinaturas de `SkyLight` e a técnica de captura). Nada de código dele foi colado aqui. Se algum dia for reaproveitado, o projeto inteiro passa a ser GPL-3.0.

## Próximos passos (paridade)

Ver [ROADMAP.md](ROADMAP.md) para a matriz completa Spacepal + AltTab e a ordem de implementação.
