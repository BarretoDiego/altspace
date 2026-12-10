# Como contribuir com o AltSpace

[English](CONTRIBUTING.md) · **Português**

Obrigado pela ajuda. O AltSpace é um projeto pequeno que depende de APIs privadas do macOS, por isso
algumas regras daqui existem para manter o app seguro para quem o usa todo dia. Leia esta página e o
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) (em inglês) antes de abrir um pull request.

- Ideias: abra um [pedido de recurso](https://github.com/BarretoDiego/altspace/issues/new?template=feature_request.yml).
- Bugs: use o modelo de [relato de bug](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml) (veja [Relatar bugs](#relatar-bugs)).
- Problemas de segurança: **não** abra uma issue pública. Veja o [SECURITY.md](SECURITY.md).
- Todos que participam seguem o [Código de Conduta](CODE_OF_CONDUCT.md).

Para qualquer coisa maior que uma correção, abra uma issue antes, para combinarmos a abordagem antes
de você escrever código.

## Ambiente de desenvolvimento

Você precisa de:

- macOS 14 ou posterior. O código é testado no macOS 27.
- Ferramentas de Linha de Comando do Xcode com Swift 5.9 ou mais novo (`xcode-select --install`).
  O Xcode em si é opcional. O pacote é SwiftPM puro.
- Node.js 18+ se for mexer no servidor MCP em `mcp/`.

```sh
git clone https://github.com/BarretoDiego/altspace.git
cd altspace
./tools/setup-signing.sh     # uma vez: identidade de assinatura estável, para as permissões sobreviverem
```

O `setup-signing.sh` cria uma identidade de assinatura autoassinada `AltSpace Dev` nas suas chaves
de início de sessão. O material da chave vai para `.signing/` (ignorado pelo git); nunca faça commit
dele. Sem ela, toda compilação é assinada ad-hoc e o macOS pede Acessibilidade e Gravação de Tela de
novo depois de cada uma.

## Compilar e rodar

| Comando | O que faz |
|---|---|
| `swift build -c debug` | Só compila. É o jeito mais rápido de ver se a árvore compila. |
| `./build.sh` | Compilação release empacotada em `build/AltSpace.app`: Info.plist, ícone, arquivos `.lproj` gerados do catálogo de strings, assinatura ad-hoc. |
| `./build.sh debug` | O mesmo pacote a partir de uma compilação debug. |
| `./tools/install.sh` | Compilação release, encerra a cópia em execução do jeito certo, instala `/Applications/AltSpace.app` assinado com `AltSpace Dev` (quando existe) e abre o app. |

O que saber ao rodar uma compilação de desenvolvimento:

- **Uma instância por Mac.** Uma segunda cópia se recusa a abrir: pede para a que está rodando
  mostrar os Ajustes e sai com status 1. Encerre o AltSpace instalado (menu › Encerrar AltSpace)
  antes de abrir `build/AltSpace.app`.
- **Encerre pelo app, não com `pkill -f AltSpace`.** Encerrar restaura os ajustes nativos do Mission
  Control que o AltSpace assumiu. O `pkill -f` também acerta o processo vigia da substituição
  (`AltSpace --native-takeover-watchdog <pid>`), a rede de segurança para uma saída abrupta. Um
  `kill <pid>` (SIGTERM) no processo principal não tem problema: passa pelo caminho normal de
  encerramento.
- **As permissões seguem o processo que abre o binário.** Rodar
  `build/AltSpace.app/Contents/MacOS/AltSpace` num terminal herda as permissões de Acessibilidade e
  Gravação de Tela do terminal. Isso ajuda para capturas de tela, mas não é o que o app instalado vê.
- **Flags de desenvolvimento** abrem uma superfície logo após abrir o app: `--overview`,
  `--switcher`, `--quick`, `--settings`.
- **Logs:** `~/Library/Logs/AltSpace/hotkeys.log`. Use `ALTSPACE_LOG_VERBOSE=1` (ou o ajuste
  `log.verbose`) para registrar cada evento.

## Estrutura do projeto

```text
Package.swift                 manifesto SwiftPM: um alvo executável, sem dependências
build.sh                      gera build/AltSpace.app (Info.plist, ícone, localizações)
Sources/AltSpace/             o app (cerca de 50 mil linhas de Swift)
  main.swift                  delegate do app, registro de atalhos, --doctor e autotestes
  CGS.swift                   ponte com o SkyLight: telas, Espaços, janelas, troca, captura
  HotKeys.swift …             event tap, hot keys Carbon, tabela de atalhos (Shortcuts.swift)
  SpacesModel.swift, Store.swift   topologia ao vivo e metadados de cada Espaço
  Overview*.swift, Panels.swift    visão geral dos Espaços e seus painéis
  Switcher*.swift             alternador ⌥Tab / ⌘Tab
  Expose*.swift               Exposé
  MissionControl*.swift       superfície do Mission Control, faixa de nomes, detecção do nativo
  Launchpad/                  Launchpad
  Snap*.swift, DragShift*.swift, WindowModules.swift   módulos de janela
  Environment*.swift          ambientes (por arranjo de monitores)
  WindowMover.swift, WindowLanding.swift, SpaceLifecycle*.swift   mover janelas, criar/remover Espaços
  NativeTakeover.swift, HotCorners.swift   assumir e devolver os gatilhos nativos
  Appearance*.swift, Design.swift          temas e tokens de design
  Settings/                   janela de Ajustes
resources/                    ícone do app; Localization/*.json é o catálogo de strings
tools/                        instalação, assinatura, ferramenta do catálogo l10n, scripts de verificação
scripts/                      suíte de QA e seus auxiliares (veja scripts/README.md)
mcp/                          o servidor MCP (Node.js)
docs/                         documentação de arquitetura e dos recursos (em inglês)
```

O mapa completo dos módulos está em [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Testes

O AltSpace não tem alvo XCTest. Os testes são **modos de autoteste** do próprio binário, mais alguns
scripts. Cada autoteste é um *modo companheiro*: roda e sai ao lado de um AltSpace aberto, sem mexer
na trava de instância única, e imprime um relatório. O status de saída é 0 quando passa.

Rode no binário compilado, por exemplo:

```sh
./build.sh debug
BIN=build/AltSpace.app/Contents/MacOS/AltSpace
$BIN --windows-selftest
```

| Flag | Cobre | Precisa de |
|---|---|---|
| `--windows-selftest` | Lógica do Snap e do Arrasto: cada ação e área de encaixe em telas com notch, em retrato e com coordenadas negativas, espaçamentos, predefinições, importação do Rectangle, padrões do Arrasto | nada (puro) |
| `--expose-selftest` | Layout do Exposé: entradas aleatórias, sem sobreposição, proporção mantida, escala única | nada (puro) |
| `--environments-selftest` | Correspondência e plano dos ambientes em vários arranjos de monitores, rotação e escala, ida e volta do Codable | nada (puro; só arquivos temporários) |
| `--overview-selftest` | Dock da visão geral (ícones que cabem, catálogo de layouts, distribuição) e o planejador de posição `WindowLanding` | nada (puro) |
| `--mission-control-selftest` | Resolução das zonas de soltura/encaixe da superfície do Mission Control e sua zona morta | nada (puro) |
| `--takeover-selftest` | Motor da substituição do nativo (snapshot, registro, restauração, ajustes mantidos pela pessoa) com preferências em memória, mais a lógica dos Cantos Ativos. Nunca lê nem grava um ajuste real. | nada (puro) |
| `--switcher-selftest` | Máquina de estados do alternador (segurar/seleção), classificação de teclas, layout, convivência com as teclas nativas e com layouts de teclas mortas | lê os layouts de teclado instalados (só leitura) |
| `--appearance-snapshots [dir]` | Renderiza cada superfície × tema fora da tela em PNGs (padrão `/tmp/altspace-appearance`) | uma sessão gráfica |
| `--mission-control-snapshots [dir]` | Renderizações fora da tela da superfície do Mission Control (padrão `/tmp/altspace-mc`) | uma sessão gráfica |
| `--selftest` | Topologia ao vivo (Espaços, janelas, telas), geometria da transição, uma captura de janela | sessão do WindowServer; Gravação de Tela para a captura |
| `--doctor` | Permissões com prova de funcionamento, registro de atalhos, assinatura, APIs de troca e captura | sessão do WindowServer. **Troca de Espaço por um instante** e volta. |

Outras verificações:

```sh
swift tools/l10n.swift check        # catálogo: toda entrada traduzida, placeholders consistentes
swift tools/l10n.swift lint         # textos de interface em Sources sem entrada no catálogo
cd mcp && npm ci && npm test        # servidor MCP: 16 ferramentas com fixture e um teste por stdio
```

A suíte de QA de ponta a ponta (`scripts/qa.sh`) controla o app real com teclas sintéticas. Ela
precisa de uma sessão desbloqueada e das permissões, e troca seus Espaços (restaurando no fim).
Veja [docs/TESTING.md](docs/TESTING.md) e [scripts/README.md](scripts/README.md).

A CI roda a compilação release, `l10n check`, `l10n lint` e os testes do MCP em todo pull request
([.github/workflows/ci.yml](.github/workflows/ci.yml)). Os autotestes e a suíte de QA precisam de
uma sessão do WindowServer e rodam localmente.

## Localização

O AltSpace é escrito em inglês e traduzido para o português do Brasil. A fonte da verdade é o
catálogo de strings em `resources/Localization/*.json`. O `build.sh` o compila em
`en.lproj` / `pt-BR.lproj` (`Localizable.strings` e `.stringsdict`) dentro do pacote do app.

**Formato do catálogo.** Um objeto JSON plano por arquivo, um arquivo por área. A chave é o texto em
inglês exatamente como está no código, e o valor simples é a tradução em pt-BR:

```json
{
  "Arrange windows": "Organizar janelas",
  "%lld windows": {
    "en":    { "one": "%lld window", "other": "%lld windows" },
    "pt-BR": { "one": "%lld janela", "other": "%lld janelas" }
  }
}
```

Uma entrada de plural traz os dois idiomas com pelo menos `other`, e tem exatamente um placeholder
inteiro. Quando a string tem mais de um argumento, use placeholders posicionais (`%1$lld`, `%2$@`).
A mesma chave em inglês só pode aparecer em dois arquivos se a tradução for igual nos dois.

**No código:**

- Literais do SwiftUI (`Text("Open")`, `Button("Close")`, `Toggle("…", isOn:)`) são buscados
  automaticamente.
- Texto montado no código usa `String(localized: "\(count) windows")`. A chave no catálogo é o
  formato (`"%lld windows"`).
- Um texto fixo em inglês que chega como parâmetro `String` (o `title` de um componente) passa por
  `loc(_:)` onde é exibido.

**Nunca traduza nem busque no catálogo:** nomes que pertencem à pessoa ou a outros apps (nomes de
Espaço, títulos de janela, nomes de apps), o nome do produto, linhas de log (`HotkeyLog`), chaves de
ajustes, nomes de arquivo, comandos `altspace://` e identificadores. Marque um literal de interface
que deve ficar sem tradução com `// l10n-ignore` (com o motivo), para o linter ignorá-lo.

**Fluxo:**

1. Adicione ou altere o texto em inglês no código.
2. Adicione a tradução pt-BR no arquivo certo em `resources/Localization/`.
3. Rode `swift tools/l10n.swift check` e `swift tools/l10n.swift lint`. Os dois precisam passar.
4. Compile e confira a mudança nos dois idiomas (Ajustes › Geral › Idioma, depois reabra o app).

## Estilo de código

- **Cabeçalho de licença.** Todo arquivo novo começa exatamente com esta primeira linha:

  ```swift
  // SPDX-License-Identifier: GPL-3.0-or-later
  ```

  Em scripts de shell use comentário com `#`, e `//` em JavaScript, com o mesmo texto.
- **Nenhuma dependência nova.** O app não tem pacotes Swift e deve continuar assim. O `mcp/` fica
  só com as dependências npm que já tem.
- **Nenhum acesso à rede pelo app.** O AltSpace é só local.
- **Modo de linguagem Swift 5** (tools 5.9) com GCD em vez de Swift concurrency. `@MainActor` só
  aparece nos renderizadores fora da tela.
- **Thread principal** para AppKit, SwiftUI e hot keys Carbon. Os modelos publicam na principal.
- **Fora da thread principal** para tudo que pode travar: chamadas de Acessibilidade em outros apps
  (travam quando o app está ocupado), idas e voltas ao WindowServer, capturas e movimentos de janela.
  Siga o padrão existente: uma fila serial com nome (`DispatchQueue(label: "app.altspace.<área>")`),
  timeouts curtos nas mensagens AX e o resultado entregue de volta na principal. Veja `SwitcherAX`,
  `WindowMover`, `Thumbnails` e `OverviewActions`.
- **Event taps rodam na `EventTapThread`.** Os callbacks do tap só leem estado protegido por lock,
  decidem se deixam passar ou engolem o evento e passam o trabalho para a principal. Nunca faça I/O
  nem chamadas AX dentro de um callback de tap.
- **Coordenadas.** Frames do WindowServer e da AX são Quartz globais (origem no canto superior
  esquerdo, y para baixo). O NSScreen usa Cocoa (canto inferior esquerdo). Converta com a altura da
  tela principal (`WindowAX`).
- **Painéis.** Superfícies de tela cheia são criadas ao mostrar e destruídas ao fechar
  (`isReleasedWhenClosed = false`, depois `orderOut`, `contentView = nil`, `close()`). Controle a
  visibilidade por conta própria: `NSWindow.isVisible` não é confiável no nível de proteção de tela.
- **Núcleos puros.** Ponha a lógica de decisão em tipos puros (sem AppKit, AX ou WindowServer) e
  cubra com um autoteste, como `SnapGeometry`, `ExposeLayout`, `EnvironmentCore` e `WindowLanding`.
- **Deixe o sistema como encontrou.** Tudo que muda um ajuste do sistema precisa registrar o original
  antes e restaurá-lo depois (veja `NativeTakeover`). Entrada sintética precisa ser marcada para os
  taps do próprio AltSpace ignorarem (`WindowMover.isSynthetic`). Testes que trocam de Espaço
  precisam voltar ao original.
- **Registre o que alguém precisaria para depurar.** Um atalho que não faz nada precisa deixar uma
  linha no `HotkeyLog`. Registros de alta frequência passam por `HotkeyLog.verbose`.
- Siga o código ao redor: comentários de documentação que explicam o *porquê*, e nenhum aviso novo
  do compilador.

## Código de terceiros

O AltSpace é GPL-3.0-or-later. Do [CREDITS.md](CREDITS.md):

- Código de outro projeto só pode ser copiado ou adaptado quando a licença dele permite e é
  compatível com a GPL-3.0 (GPL-3.0, MIT, BSD, Apache-2.0). Mantenha o aviso de copyright original no
  arquivo e acrescente uma linha ao `CREDITS.md`.
- Sem licença compatível, o projeto só serve como referência de comportamento. Não copie código,
  texto, ícones nem arte.
- **O Spacepal é proprietário.** Nunca descompile nem use o binário, os recursos visuais, os ícones
  ou os textos dele. Só a documentação pública, o dicionário AppleScript e o comportamento observado
  podem orientar um recurso.
- Não faça commit de checkouts de pesquisa. A pasta `_research/` é ignorada pelo git por isso.

## Pull requests

- Mantenha os pull requests **pequenos e focados**: uma mudança de comportamento ou uma correção por
  PR.
- Descreva **o que muda para quem usa o app** e **como você testou**: comandos, versão do macOS,
  arranjo de telas.
- Cole a saída dos autotestes relevantes (e do `l10n check` / `lint` quando houver mudança de
  textos).
- Capturas de tela ou gravações ajudam em mudanças de interface. **Recorte só o painel do AltSpace**
  (por exemplo com `screencapture -l <windowID>`) e confira que não aparecem dados pessoais: títulos
  de janelas reais, nomes de arquivo, mensagens, nomes de Espaço que você não quer públicos.
- **Todo texto visível existe nos dois idiomas.** Acrescente a entrada pt-BR no mesmo PR.
- Arquivos novos têm o cabeçalho SPDX.
- A compilação não ganha avisos novos. `swift build -c release` precisa passar.
- Não mude a versão nem edite `LICENSE` / `NOTICE` num PR de recurso.

O [modelo de pull request](.github/PULL_REQUEST_TEMPLATE.md) traz a lista de verificação.

## Mensagens de commit

Siga o estilo do histórico: um prefixo curto com a área e depois o que mudou, em inglês.

```text
Exposé: close/minimize reach windows on desktops that are not on screen
Snap: keep the window inside the usable frame on notched displays

Corpo opcional: por que a mudança foi necessária e o que quem revisa precisa
saber (medições, build do macOS, trocas). Quebre em 72 colunas.
```

- Assunto no imperativo ou no presente descritivo, com no máximo cerca de 72 caracteres e sem ponto
  final.
- Uma mudança lógica por commit. Junte os commits de ajuste antes da revisão.

## Relatar bugs

Use o modelo de relato de bug e inclua:

- **versão e build do macOS** (`sw_vers`) e o modelo do Mac (Apple Silicon ou Intel);
- **arranjo de telas**: quantas telas, resoluções, disposição, se "Monitores têm Espaços separados"
  está ligado, quantos Espaços por tela;
- versão do AltSpace (Ajustes › Sobre) ou o commit;
- passos para reproduzir, o que você esperava e o que aconteceu;
- a saída do `AltSpace --doctor` (veja o README) e um **trecho do `hotkeys.log`**, de
  `~/Library/Logs/AltSpace/hotkeys.log`, perto do problema. Leia antes e tire o que for privado.
