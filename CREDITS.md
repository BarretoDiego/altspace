# Créditos e licenças de terceiros

AltSpace é GPL-3.0-or-later (ver `LICENSE` e `NOTICE`). Esta lista registra cada projeto que serviu de
referência e se algum código dele entrou aqui. **Regra do projeto:** código de terceiros só entra quando a
licença dele permite e é compatível com a GPL-3.0, e cada trecho copiado ou adaptado leva o aviso de
copyright original no arquivo e uma linha nesta tabela. Sem licença compatível, só se usa como referência
de comportamento, sem copiar código, texto, ícones ou arte.

| Projeto | Licença | Uso no AltSpace | Código copiado? |
|---|---|---|---|
| [AltTab](https://github.com/lwouis/alt-tab-macos) | GPL-3.0 | Referência de comportamento do switcher e das assinaturas SkyLight | Não, até agora |
| [Rectangle](https://github.com/rxhanson/Rectangle) | MIT | Referência de comportamento do módulo Snap; fatos de interoperabilidade (nomes das chaves de preferência, IDs numéricos das ações, atalhos padrão) para importar a configuração do usuário, em `WindowModules.swift` | Não |
| [Swift Shift](https://github.com/pablopunk/SwiftShift) | MIT | Referência de comportamento do módulo Drag; nomes das chaves de preferência para importar a configuração | Não |
| [spacepal-mcp](https://github.com/HalberdLLC/spacepal-mcp) | MIT | Contrato das ferramentas MCP e do esquema de URL, reimplementado em `mcp/` | Não, até agora |
| [Spacepal](https://getspacepal.com) | Proprietário | Inspiração de funcionalidade (documentação pública, `.sdef`, comportamento observado) | **Nunca** — binário, assets, ícones e textos não podem ser usados |

Inspiração de interface também vem do Mission Control, App Exposé e ⌘Tab do macOS (Apple), sem uso de
assets da Apple além das APIs e símbolos SF disponibilizados para apps.
