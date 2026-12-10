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
| Switcher de janelas (estilo AltTab, segura para ciclar) | `⌥Tab` e `⌘Tab` (`⌥⇧Tab` volta) | funciona |
| Overview de Spaces, grade ou **modo nativo** | `⌃⌥Tab` | funciona |
| Tomar o gesto do Mission Control | tecla Mission Control (F3), `⌃↑` | funciona |
| Nome, ícone e cor por Space, salvos localmente | — | funciona |
| Buscar Space por nome, app ou título de janela no overview | digitar | funciona |
| Renomear no lugar (double-click no nome) | — | funciona |
| Trocar por nome, estilo Spotlight | `⌃⌥Space` | funciona (precisa de Acessibilidade) |
| Switcher de **todas as janelas** (AltTab), com o Space de cada uma | `⌃⌥F` | funciona |
| **Ajustes completos**: geral, módulos, aparência, atalhos, perfis, janelas, ambientes, permissões, diagnóstico | menu → Settings… (⌘,) | funciona |
| **Layout persistente por arranjo de monitores** (salva sozinho, restaura ao ligar/trocar monitor) | menu → Layout & Profiles | funciona |
| Menu bar com o nome do Space atual e lista de Spaces | — | funciona |
| Enviar a janela da frente para outro Space | `⌃⌥⇧1` … `⌃⌥⇧0` | implementado, **bloqueado pela API** (ver Pendências) |

## Permissões

- **Acessibilidade** — necessária para o event tap que captura `⌥Tab`, `⌘Tab` e os demais atalhos globais (o sistema não entrega essas combinações por hotkey comum). Sem ela o menu bar funciona, os atalhos não.
- **Gravação de tela** — necessária para os previews. Sem ela os cards caem para o ícone do app (nada quebra).

O app pede as duas na primeira execução; o item "Permissions" do menu abre Ajustes → Permissions para reabrir o pedido.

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

## Licença

AltSpace é software livre sob **GPL-3.0-or-later** (`LICENSE`), com um termo adicional da seção 7(b) em
`NOTICE`: todo projeto que copie, modifique ou se baseie no AltSpace precisa ser distribuído com o
código aberto, sob a mesma licença, manter o `NOTICE` e creditar o AltSpace nos avisos legais do app
(a tela "Sobre/Créditos").
A GPL só alcança quem usa o código; um projeto apenas inspirado, sem código copiado, não fica obrigado.

## Código de terceiros

- Código de outro projeto só entra quando a licença dele permite e é compatível com a GPL-3.0 (GPL-3.0,
  MIT, BSD, Apache-2.0), mantendo o aviso de copyright original no arquivo e uma linha em `CREDITS.md`.
- **Spacepal** é proprietário: nada de descompilar, nem usar binário, assets, ícones ou textos. Só a
  documentação pública, o `.sdef` e o comportamento observado servem de referência. Funcionalidade não
  é protegida por direito autoral; a expressão visual é — por isso o desenho do AltSpace é próprio.
- **AltTab** (GPL-3.0), **Rectangle** (MIT), **Swift Shift** (MIT) e **spacepal-mcp** (MIT) são
  referências de comportamento; hoje nenhum código deles foi copiado. `_research/` (checkouts de leitura)
  não faz parte do repositório publicado.

## Próximos passos (paridade)

Ver [ROADMAP.md](ROADMAP.md) para a matriz completa Spacepal + AltTab e a ordem de implementação.
