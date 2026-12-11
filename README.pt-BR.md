<div align="center">

[English](README.md) · **Português**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/banner-light.png">
  <img alt="AltSpace" src="docs/assets/banner-light.png" width="720">
</picture>

Espaços, janelas e apps do macOS num único app da barra de menus: substitui o Mission Control, o App Exposé, o ⌘Tab e o Launchpad.

[![Licença: GPL-3.0-or-later](https://img.shields.io/badge/licen%C3%A7a-GPL--3.0--or--later-blue)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#requisitos)
[![Swift 5.9+ | 6](https://img.shields.io/badge/Swift-5.9%2B%20%7C%206-F05138?logo=swift&logoColor=white)](Package.swift)
[![CI](https://github.com/BarretoDiego/altspace/actions/workflows/ci.yml/badge.svg)](https://github.com/BarretoDiego/altspace/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/BarretoDiego/altspace?sort=semver)](https://github.com/BarretoDiego/altspace/releases/latest)

</div>

<p align="center">
  <img alt="Visão geral do AltSpace com Espaços e suas janelas (ilustração)" src="docs/assets/hero.png" width="900">
</p>

O AltSpace é um app livre e de código aberto para a barra de menus do macOS, escrito em Swift
(SwiftUI e AppKit). Ele pega ideias do [Spacepal](https://getspacepal.com) (Espaços com nome, troca
instantânea), do [AltTab](https://github.com/lwouis/alt-tab-macos) (alternância de janelas) e do
alternador nativo do macOS, e reimplementa tudo do zero. Lê e controla os Espaços por APIs privadas
do SkyLight, com o SIP ligado e sem root. Veja [APIs privadas](#apis-privadas).

> [!TIP]
> Baixe a versão mais recente em [Releases](https://github.com/BarretoDiego/altspace/releases)
> (DMG assinado) ou [compile a partir do código](#instalar) em cerca de um minuto.

## Conteúdo

- [O que ele faz](#o-que-ele-faz)
- [Capturas de tela](#capturas-de-tela)
- [Requisitos](#requisitos)
- [Instalar](#instalar)
- [Uso](#uso)
- [Desinstalar](#desinstalar)
- [APIs privadas](#apis-privadas)
- [Perguntas frequentes e solução de problemas](#perguntas-frequentes-e-solução-de-problemas)
- [Contribuir](#contribuir) · [Licença](#licença) · [Créditos](#créditos)

## O que ele faz

Cada recurso é um **módulo** que pode ser desligado em Ajustes › Módulos. Um módulo desligado não
responde a nenhum dos seus atalhos.

**Visão geral dos Espaços.** Todos os Espaços de todas as telas, um painel por tela, com prévias ao
vivo das janelas. Dê a cada Espaço um nome, um símbolo SF, uma cor e uma nota. Busque por nome, nota,
app ou título de janela. Arraste janelas entre Espaços, solte um cartão sobre outro para trocar as
duas Mesas de lugar (janelas, nome, ícone e cor), adicione ou remova Mesas e organize as janelas de
uma Mesa pelo dock dela. Segure ⌃⌥ e toque em Tab para passar pelos Espaços; solte para trocar.

**Troca instantânea de Espaço.** ⌃⌥1…⌃⌥0, próximo, anterior e voltar trocam sem o deslize. Uma
animação opcional rola pelos Espaços do caminho; ela é configurada em Ajustes › Aparência.

**Troca rápida.** Uma lista no estilo Spotlight: digite parte do nome de um Espaço e pressione Return.

**Alternador de janelas e apps.** Alternador no estilo AltTab em ⌥Tab (janelas) e ⌘Tab (apps,
substituindo o do sistema), com janelas de todos os Espaços. Segure o modificador para percorrer e
solte para trocar. Digite para buscar. Feche, minimize, oculte, encerre ou ponha em tela cheia a
janela selecionada, ou traga-a para o Espaço atual com ⌘↵.

**Exposé.** Três modos: as janelas do app da frente (substitui o App Exposé), as janelas deste
Espaço ou todas as janelas, agrupadas por Espaço. Dá para soltar janelas em outro Espaço e
adicionar ou remover Mesas pelos chips.

**Superfície do Mission Control** (desligada por padrão; ligue em Módulos). Todos os Espaços de uma
tela no alto e as janelas do Espaço escolhido embaixo, nas posições reais. Arraste uma janela para
um Espaço para movê-la.

**Nomes dos Espaços no Mission Control** (desligado por padrão). Uma faixa com os nomes dos seus
Espaços desenhada sobre o Mission Control nativo.

**Launchpad.** Uma grade de tela cheia com os apps instalados, com pastas, reordenação por arrasto,
ocultar e mostrar, e busca. Responde à tecla Launchpad do teclado.

**Snap.** Organização de janelas no estilo Rectangle: metades, quartos, terços, maximizar, próxima
tela, predefinições próprias, e encaixe ao arrastar até a borda com uma prévia de onde a janela vai
parar. Na primeira execução importa os atalhos do Rectangle, e fica em pausa enquanto o Rectangle
está aberto.

**Arrasto** (desligado por padrão). No estilo Swift Shift: segure ⌃⇧ e mova o mouse para mover a
janela sob o ponteiro, ou arraste com o botão esquerdo para redimensioná-la. Pode importar os
ajustes do Swift Shift.

**Ambientes e perfis.** Um ambiente é uma configuração com nome, ligada a um arranjo de monitores.
Ele guarda os Espaços, os nomes deles, os apps a abrir, onde fica cada janela e as regras de Space
Lock. O AltSpace reconhece as telas conectadas e aplica o ambiente correspondente. Os layouts de
janelas são salvos por arranjo de monitores e restaurados depois de reiniciar ou quando uma tela
volta. *Perfis de Espaço* salvam e aplicam só nomes, ícones e cores, e vêm com alguns modelos
prontos.

**Cantos Ativos.** Cantos configurados em Ajustes do Sistema para Mission Control ou Janelas do
Aplicativo abrem a visão geral ou o Exposé do AltSpace.

**Substituição do nativo.** Enquanto o AltSpace está aberto, o Mission Control e o App Exposé
nativos são substituídos pelos do AltSpace. Ele também desliga no sistema os atalhos e gatilhos que
substitui (⌃↑/⌃↓, Cantos Ativos, organização de janelas) e devolve cada ajuste original ao encerrar.
Veja [Uso](#substituição-do-nativo).

**Automação.** Um esquema de URL `altspace://` e um [servidor MCP](docs/MCP.md) local para clientes
de IA (Claude Code, Codex, Gemini CLI, Cursor, Claude Desktop). Nenhum dos dois usa a rede.

**Idiomas.** Inglês e português do Brasil. Escolha em Ajustes › Geral; vale depois de reabrir o app.

Outros detalhes: o item da barra de menus mostra o nome e a cor do Espaço atual, e o tempo passado
hoje em cada Espaço. Ajustes › Aparência tem temas (translucidez, tom e tamanho por superfície).
Ajustes › Diagnóstico mostra o que o AltSpace sabe sobre si mesmo.

## Capturas de tela

Cada imagem é desenhada fora da tela a partir de dados inventados (desktops, janelas e nomes de
apps fictícios) por `scripts/render-screenshots.sh` — nada é capturado de uma máquina real.

| | |
|---|---|
| **Visão geral dos Espaços**<br>![Visão geral dos Espaços](docs/assets/screenshots/overview-pt-BR.png) | **Alternador de janelas e apps**<br>![Alternador](docs/assets/screenshots/switcher-pt-BR.png) |
| **Exposé: todas as janelas**<br>![Exposé](docs/assets/screenshots/expose-pt-BR.png) | **Exposé do app**<br>![Exposé do app](docs/assets/screenshots/app-expose-pt-BR.png) |
| **Superfície do Mission Control**<br>![Mission Control](docs/assets/screenshots/mission-control-pt-BR.png) | **Snap com prévia do encaixe**<br>![Snap](docs/assets/screenshots/snap-pt-BR.png) |
| **Launchpad**<br>![Launchpad](docs/assets/screenshots/launchpad-pt-BR.png) | **Launchpad agrupado de A–Z**<br>![Launchpad agrupado](docs/assets/screenshots/launchpad-groups-pt-BR.png) |
| **Ambientes e perfis**<br>![Ambientes](docs/assets/screenshots/environments-pt-BR.png) | **Ajustes**<br>![Ajustes](docs/assets/screenshots/settings-pt-BR.png) |
| **Barra de menus**<br>![Barra de menus](docs/assets/screenshots/menu-bar-pt-BR.png) | |

## Requisitos

- **macOS 14 Sonoma ou posterior** (`LSMinimumSystemVersion` 14.0). O desenvolvimento e os testes
  acontecem no **macOS 27**. Vários comportamentos do macOS 27 foram calibrados por medição, como a
  detecção do Mission Control e a forma de adicionar Mesas. Versões anteriores podem se comportar
  diferente: [relate](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml) o que encontrar.
- **Apple Silicon.** É a única plataforma testada. O pacote não tem código específico de
  arquitetura, mas compilações para Intel não foram verificadas.
- **Ferramentas de Linha de Comando do Xcode** com Swift 5.9 ou mais novo
  (`xcode-select --install`). O toolchain do Swift 6 também funciona.
- **Node.js 18+**, só para o servidor MCP opcional.

### Permissões

| Permissão | Para quê | Sem ela |
|---|---|---|
| **Acessibilidade** | Captura atalhos que o sistema reserva (⌥Tab, ⌘Tab, ⌃↑, ⌃↓, ⌃Espaço, F3/F4) por um event tap. Também lê e move janelas (ações do alternador, Snap, Arrasto, mover janelas entre Espaços) e adiciona ou remove Mesas pela barra de Espaços do Mission Control. | A barra de menus, os painéis e os atalhos Carbon (⌃⌥1…0, ⌃⌥O, ⌃⌥W, …) continuam funcionando. Os atalhos do event tap e as ações em janelas, não. |
| **Gravação de Tela** | Miniaturas das janelas na visão geral, no alternador, no Exposé e na animação de Espaço. | Os cartões mostram ícones de apps no lugar das prévias. Nada quebra. |

O AltSpace nunca pede root, mudança no SIP, extensão de kernel, Acesso Total ao Disco nem acesso à
rede. Detalhes em [docs/PERMISSIONS.md](docs/PERMISSIONS.md) (em inglês).

## Instalar

Três caminhos, o mesmo app assinado.

### Homebrew

```sh
brew tap barretodiego/tap
brew trust barretodiego/tap
brew install --cask altspace
```

O Homebrew atual pede `trust` para taps fora do `homebrew/cask`; em versões antigas essa linha não
existe e o `install` funciona sozinho. `brew upgrade` mantém atualizado. Se você já tem uma cópia
em Aplicativos vinda do DMG, `brew install --cask --adopt altspace` assume a instalação em vez de
reclamar.

### Terminal, sem aviso nenhum

O `curl` não marca o arquivo como vindo da internet, então isto instala e abre sem nada para
aprovar:

```sh
curl -fsSL https://altspace.diegobarreto.dev/install.sh | bash
```

Baixa a versão mais recente por HTTPS, confere a assinatura e copia para Aplicativos.

### Imagem de disco

[AltSpace.dmg](https://github.com/BarretoDiego/altspace/releases/latest/download/AltSpace.dmg) da
[última release](https://github.com/BarretoDiego/altspace/releases/latest): abra, arraste o AltSpace
para Aplicativos e abra. As releases são assinadas, mas não notarizadas pela Apple (o projeto ainda
não tem conta de desenvolvedor paga), então o macOS pode bloquear a primeira abertura — libere em
Ajustes do Sistema › Privacidade e Segurança › **Abrir Mesmo Assim**, ou limpe a marca pelo
Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/AltSpace.app
```

Em qualquer caminho, as permissões de Acessibilidade e Gravação de Tela são pedidas na primeira
execução — o macOS pede para todo app que move janelas entre Espaços.
[PERMISSIONS.md](docs/PERMISSIONS.md) explica para que serve cada uma. Depois, as atualizações
chegam em Ajustes › Sobre › Atualizações ou na barra de menus.

### A partir do código

```sh
git clone https://github.com/BarretoDiego/altspace.git
cd altspace

./tools/setup-signing.sh   # uma vez por Mac
./tools/install.sh         # sempre que quiser instalar ou atualizar
```

- **`tools/setup-signing.sh`** cria uma identidade de assinatura autoassinada chamada
  `AltSpace Dev` nas suas chaves de início de sessão e pede sua senha uma vez para confiar nela. O
  macOS amarra as permissões de Acessibilidade e Gravação de Tela à assinatura do app. Com essa
  identidade a assinatura não muda entre compilações, então você concede as permissões uma vez só. O
  material da chave fica em `.signing/`, que o git ignora. Mantenha essa pasta privada.
- **`tools/install.sh`** compila em modo release, encerra o AltSpace em execução do jeito certo
  (para ele devolver os ajustes nativos) e copia o app para `/Applications/AltSpace.app`. Assina o
  app com `AltSpace Dev` quando essa identidade existe (senão, ad-hoc) e o abre.

Sem instalar:

```sh
./build.sh                 # compilação release → build/AltSpace.app (assinado ad-hoc)
open build/AltSpace.app
```

A assinatura ad-hoc muda a cada compilação, então o macOS pede as permissões de novo depois de cada
uma. Use a identidade de assinatura acima para evitar isso.

### Primeira execução

1. A janela **Setup** lista Acessibilidade, Gravação de Tela, apps que disputam os mesmos atalhos
   (por exemplo AltTab ou Spacepal) e Abrir ao iniciar sessão. Cada linha tem um botão e o estado
   ao vivo.
2. Ative o **AltSpace** em Ajustes do Sistema › Privacidade e Segurança › **Acessibilidade** e
   depois em **Gravação de Tela**. O macOS pode pedir para reabrir o app depois da segunda.
3. Se outro alternador estiver segurando o ⌥Tab, a janela Setup oferece encerrá-lo.
4. A janela Setup volta a cada abertura enquanto faltar alguma permissão. Também dá para abri-la
   pelo item da barra de menus (Permissões).

## Uso

O AltSpace fica na barra de menus. O item mostra o Espaço atual. O menu lista seus Espaços, o tempo
de hoje em cada um, os perfis e Ajustes… (⌘, quando uma janela do AltSpace está na frente).

### Atalhos padrão

Todos podem ser trocados em Ajustes › Atalhos. O gravador detecta conflitos, inclusive com os
atalhos do Snap.

| Atalho | Ação |
|---|---|
| **Espaços** | |
| ⌃⌥Tab | Visão geral dos Espaços. Segure ⌃⌥ e pressione Tab de novo para avançar; solte para trocar |
| ⌃⌥O | Visão geral dos Espaços (abre e fecha; funciona sem Acessibilidade) |
| Tecla Mission Control (F3) · ⌃↑ | Visão geral dos Espaços, no lugar do Mission Control |
| ⌃Espaço | Troca rápida por nome (só enquanto o atalho "Selecionar a fonte de entrada anterior" do macOS estiver desligado) |
| ⌃⌥1 … ⌃⌥0 | Ir para o Espaço 1–10 |
| ⌃⌥← · ⌃⌥→ | Espaço anterior · próximo |
| ⌃⌥` | Voltar ao último Espaço |
| ⌃Tab | Visão geral dos Espaços (desligado por padrão: navegadores e IDEs usam esse atalho) |
| **Janelas** | |
| ⌥Tab · ⌥⇧Tab | Alternador de janelas, para frente · para trás |
| ⌘Tab · ⌘⇧Tab | Alternador de apps (substitui o do sistema) |
| ⌥` | Janelas do app da frente |
| ⌃⌥W | Achar qualquer janela, em qualquer Espaço |
| ⌃⌥⇧1 … ⌃⌥⇧0 | Enviar a janela da frente para o Espaço 1–10 |
| **Mission Control** | |
| ⌃↓ | App Exposé: as janelas do app da frente |
| ⌃⌥↓ | Exposé: janelas deste Espaço |
| ⌃⌥↑ | Exposé: todas as janelas |
| ⌃⌥M | Espaços e janelas (superfície do Mission Control; módulo desligado por padrão) |
| **Apps** | |
| ⌃⌥L · tecla Launchpad (F4) | Launchpad |

Dentro do alternador, digite para buscar. As setas movem a seleção, Return troca e ⌘↵ traz a janela
para o Espaço atual. ⌘W, ⌘M, ⌘H, ⌘Q e ⌘F fecham, minimizam, ocultam, encerram ou põem em tela cheia
a seleção. Esc cancela.

O Snap vem com os atalhos padrão do Rectangle: ⌥⌘←/→/↑/↓ para metades, ⌃⌥D/F/G para terços, ⌥⌘F
para maximizar, ⌃⌥⌘←/→ para a próxima tela ou a anterior, e outros. Quando um atalho do Snap e um
do AltSpace coincidem, o do Snap vence e Ajustes › Atalhos marca o do AltSpace.

Em layouts de teclado onde ⌥` digita um acento (US, ABC), o atalho padrão ⌥` sai do caminho para
você continuar digitando à, è, ù. Grave-o você mesmo para usá-lo assim mesmo.

### Substituição do nativo

Com **Desativar o Mission Control nativo** ligado (Ajustes › Módulos, ligado por padrão):

- o Mission Control e o App Exposé nativos são fechados assim que aparecem, seja lá o que os tenha
  aberto (tecla, gesto, Canto Ativo, botão do mouse), e a visão geral ou o Exposé do AltSpace abre
  no lugar;
- os gatilhos do sistema que o AltSpace consegue atender são desligados no macOS: ⌃↑/⌃↓ (atalhos
  simbólicos 32/33), Cantos Ativos configurados para Mission Control ou Janelas do Aplicativo, e a
  organização de janelas do sistema enquanto o Snap está ligado. Os gestos do trackpad continuam com
  o macOS, a menos que você ligue essa área;
- cada ajuste alterado é registrado antes
  (`~/Library/Application Support/AltSpace/native-takeover.json` e um registro nos ajustes do
  AltSpace) e **restaurado exatamente quando o AltSpace encerra**. Isso vale também para SIGTERM e
  falhas: um pequeno processo vigia restaura os ajustes se o app morrer.

Para ter o comportamento nativo de volta:

- **Temporariamente:** desligue **Desativar o Mission Control nativo** em Ajustes › Módulos, ou só
  uma das áreas dentro dele. Os ajustes originais voltam na hora.
- **De vez:** encerre o AltSpace pelo menu dele (Encerrar AltSpace).

Os ajustes do sistema para Mostrar Mesa, Launchpad e os atalhos *Mover um espaço para a
esquerda/direita* (⌃←/⌃→) nunca são alterados. Detalhes em
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#native-takeover) (em inglês).

### Automação

```sh
open -g "altspace://switch/2"
open -g "altspace://rename/2?to=Design"
open -g "altspace://move-window/3"
```

A lista completa de comandos e a configuração do servidor MCP estão em [docs/MCP.md](docs/MCP.md).

## Desinstalar

1. **Encerre o AltSpace** pelo menu dele para que restaure os ajustes nativos do Mission Control. Se
   ele abre ao iniciar a sessão, desligue isso antes em Ajustes › Geral (ou remova depois em Ajustes
   do Sistema › Geral › Itens de Início).
2. Apague o app, os dados e as preferências:

   ```sh
   rm -rf /Applications/AltSpace.app
   rm -rf ~/Library/Application\ Support/AltSpace   # nomes, layouts, ambientes, ajustes
   rm -rf ~/Library/Logs/AltSpace                   # hotkeys.log
   defaults delete app.altspace.AltSpace            # preferências
   tccutil reset Accessibility app.altspace.AltSpace
   tccutil reset ScreenCapture app.altspace.AltSpace
   ```

3. Opcional: apague o certificado **AltSpace Dev** no Acesso às Chaves (chaves de início de sessão)
   e a pasta `.signing/` do seu clone.

## APIs privadas

O AltSpace usa funções **não documentadas** do framework privado SkyLight da Apple
(`CGSCopyManagedDisplaySpaces`, `SLSManagedDisplaySetCurrentSpace`, `SLSProcessAssignToSpace`,
`CGSHWCaptureWindowList`, …) e chamadas privadas de Acessibilidade. São o mesmo tipo de chamada que
ferramentas antigas como o AltTab usam. Isso significa que:

- uma atualização do macOS pode quebrar um recurso sem aviso. Mover uma janela para outro Espaço já
  é limitado no macOS 27 (veja [docs/MOVE-WINDOWS.md](docs/MOVE-WINDOWS.md));
- o AltSpace não pode ser distribuído pela Mac App Store;
- o AltSpace não precisa de root e não pede para desligar o SIP.

O software é fornecido **sem garantia** (GPL-3.0 §15–16).

## Perguntas frequentes e solução de problemas

<details>
<summary><b>O macOS pede as permissões de novo a cada compilação.</b></summary>

A compilação é assinada ad-hoc, e essa assinatura muda a cada compilação. Rode
`./tools/setup-signing.sh` uma vez e instale com `./tools/install.sh`. Se uma permissão travar (a
chave está ligada, mas nada funciona), zere e conceda de novo:

```sh
tccutil reset Accessibility app.altspace.AltSpace
tccutil reset ScreenCapture app.altspace.AltSpace
```
</details>

<details>
<summary><b>Um atalho não faz nada.</b></summary>

- Confira Ajustes › Permissões: os atalhos que dependem do event tap exigem Acessibilidade.
- Confira Ajustes › Módulos: um módulo desligado não responde a nenhum dos seus atalhos.
- Outro app pode ser dono da combinação. O item da barra de menus e Ajustes › Atalhos listam os
  atalhos que o macOS recusou e os apps que disputam as mesmas teclas (AltTab, Spacepal, Rectangle,
  Swift Shift).
- ⌃Espaço fica com o macOS enquanto o atalho "Selecionar a fonte de entrada anterior" estiver ligado.
- Veja `~/Library/Logs/AltSpace/hotkeys.log`: cada atalho disparado ou recusado deixa uma linha. Para
  registrar cada evento, rode `defaults write app.altspace.AltSpace log.verbose -bool true` e
  reabra o app.
</details>

<details>
<summary><b>"This macOS build refused the window move."</b></summary>

O macOS 27 não deixa mais um app mover uma única janela direto para outro Espaço. O AltSpace move o
app inteiro quando ele tem uma janela só, move a janela entre telas pela Acessibilidade, ou faz um
arrasto real pela barra de título. O arrasto precisa de Acessibilidade e dos atalhos do sistema
*Mover um espaço para a esquerda/direita* (⌃←/⌃→) ligados. Veja
[docs/MOVE-WINDOWS.md](docs/MOVE-WINDOWS.md).
</details>

<details>
<summary><b>O Mission Control ou meus Cantos Ativos pararam depois de uma falha do AltSpace.</b></summary>

Abra o AltSpace e encerre-o pelo menu: ele reconcilia os registros ao abrir e restaura ao encerrar.
O registro do que foi alterado fica em
`~/Library/Application Support/AltSpace/native-takeover.json`.
</details>

<details>
<summary><b>Como vejo o que o AltSpace enxerga?</b></summary>

```sh
/Applications/AltSpace.app/Contents/MacOS/AltSpace --doctor
```

Mostra as permissões com uma prova de funcionamento, a contagem de Espaços, janelas e telas, os
atalhos registrados e o estado da assinatura. Ele troca de Espaço rapidamente para testar a API e
depois volta. Um `--doctor` rodado no terminal herda as permissões do terminal. A visão do próprio
app instalado fica em `~/Library/Application Support/AltSpace/health.json`, atualizado a cada 10 s.
</details>

<details>
<summary><b>Onde ficam os logs?</b></summary>

`~/Library/Logs/AltSpace/hotkeys.log`, rotacionado para `hotkeys.log.1` depois de 512 KB. Inclua
um trecho ao [relatar um bug](https://github.com/BarretoDiego/altspace/issues/new?template=bug_report.yml).
</details>

## Contribuir

Relatos de bug, correções e traduções são bem-vindos. Leia o [CONTRIBUTING.pt-BR.md](CONTRIBUTING.pt-BR.md)
e a [visão geral da arquitetura](docs/ARCHITECTURE.md) antes. O projeto segue o
[Código de Conduta](CODE_OF_CONDUCT.md). Problemas de segurança devem ser relatados em particular,
como descrito em [SECURITY.md](SECURITY.md). O que está planejado fica no [ROADMAP.md](ROADMAP.md).

## Licença

O AltSpace é software livre sob a **GNU General Public License v3.0 ou posterior**
([LICENSE](LICENSE)). Ele acrescenta um termo da seção 7(b) da GPL, descrito no [NOTICE](NOTICE).
Em palavras simples:

- você pode usar, estudar, alterar e compartilhar o AltSpace, inclusive comercialmente;
- se distribuir o AltSpace ou um trabalho que contenha qualquer parte do código dele, precisa fazer
  isso sob a GPL com o código-fonte disponível, **manter o arquivo `NOTICE`** e mostrar
  *"Based on AltSpace (https://github.com/BarretoDiego/altspace), licensed under GPL-3.0-or-later."*
  nos avisos legais do seu app (a tela Sobre ou Créditos);
- um projeto que só aproveita ideias do AltSpace, sem copiar código, não fica obrigado a nada disso.

Os arquivos NOTICE e LICENSE são os que valem. Este resumo não é aconselhamento jurídico.

## Créditos

O AltSpace aprendeu com AltTab, Rectangle, Swift Shift, spacepal-mcp e Spacepal. Não copia código,
recursos visuais nem textos deles. O [CREDITS.md](CREDITS.md) lista cada projeto, a licença e como
foi usado. Mission Control, App Exposé e ⌘Tab são da Apple. O AltSpace não tem vínculo com a Apple
nem com esses projetos.
