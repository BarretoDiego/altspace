# Permissões no macOS

O AltSpace precisa de três coisas do sistema, e de mais nada. Nenhuma delas pode ser concedida por
código — o macOS exige um clique humano, de propósito. O que o app faz é **pedir, explicar, detectar
e provar** cada uma.

| Permissão | Para quê | Como o app pede | Como o app prova |
|---|---|---|---|
| Acessibilidade | `⌥Tab`, `⌥⇧Tab`, `⌃Space` (combinações que o sistema reserva) | `AXIsProcessTrustedWithOptions` + deep link | lê as janelas do Finder via AX e confirma resposta |
| Gravação de tela | previews ao vivo de cada Space | `CGRequestScreenCaptureAccess` + deep link | captura uma janela real com `CGSHWCaptureWindowList` e confere o tamanho |
| Automação | rodar Shortcuts/scripts ao entrar num Space | pedido na primeira automação | executa um `NSAppleScript` inofensivo |

`--doctor` mostra o estado real de cada uma, com a prova, não só o switch:

```
./build/AltSpace.app/Contents/MacOS/AltSpace --doctor
```

## Por que a permissão "sumia"

O app era assinado **ad-hoc**. Nesse modo o requisito de assinatura do binário é o *cdhash*, que muda
a cada build — e o TCC do macOS amarra a concessão exatamente a esse requisito. Resultado: a cada
`./build.sh` o sistema considerava outro app e pedia tudo de novo.

Duas saídas:

1. **Uso normal (recomendado):** instale com `tools/install.sh` e não reconstrua por cima. As
   concessões duram enquanto o binário não mudar.
2. **Desenvolvimento:** crie uma identidade de assinatura estável uma única vez
   (`tools/setup-signing.sh`, pede sua senha no Keychain). Depois disso o requisito passa a ser
   `identifier "app.altspace.AltSpace" and certificate leaf = H"…"`, que **não muda** entre builds, e
   Acessibilidade/Gravação de tela sobrevivem a cada recompilação.

## Sequência de primeira execução

1. `tools/install.sh` (ou `open /Applications/AltSpace.app`).
2. O app abre a janela **Setup**: ela lista Acessibilidade, Gravação de tela, conflito com
   Spacepal/AltTab e "Open at login", com um botão por item e status ao vivo (poll de 1,5s).
3. Em Ajustes do Sistema → Privacidade e Segurança → **Acessibilidade**, ligue **AltSpace**.
4. Em **Gravação de tela**, ligue **AltSpace** (o macOS pede para reabrir o app).
5. Se o Spacepal ou o AltTab estiverem abertos, eles seguram `⌥Tab` antes de nós — a janela de Setup
   mostra um botão **Quit** para devolver as teclas.
6. Confirme: menu bar → "Permissions: all granted", ou rode `--doctor`.

## O que o app NUNCA pede

- Nada de root, nada de desligar SIP, nada de kext, nada de perfil MDM.
- Nenhum acesso à rede para funcionar (o MCP fala com o app localmente).
- Nenhuma permissão de disco inteiro, câmera, microfone ou contatos.
