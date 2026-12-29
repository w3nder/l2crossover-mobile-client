# L2 Crossover Mobile — Client (código recuperado)

Código-fonte GDScript do cliente mobile do **L2 Crossover Reborn** (servidor privado de Lineage II), recuperado por engenharia reversa do APK. Projeto **Godot 4.7.2**.

> **Nota:** código obtido por decompilação de um cliente de terceiros, para estudo e interoperabilidade. Verifique a situação legal antes de redistribuir publicamente.

## 📥 Baixar o APK

APK Android gerado automaticamente pelo CI a cada commit em `main`:

**→ [Baixar o APK mais recente](../../releases/latest/download/l2crossover.apk)** · [Página de releases](../../releases/latest)

- Android **arm64-v8a + armeabi-v7a** (cobre praticamente todos os aparelhos). Requer habilitar "instalar de fontes desconhecidas".
- O conteúdo (código + arte) é baixado em runtime do servidor de conteúdo; o APK em si é pequeno.

## O que é isto

O APK original é um *bootstrapper* fino: ao rodar, baixa o código (`core_code.pck`) e a arte (modelos 3D, terreno, sons) de um CDN e monta o cliente em runtime. Este repositório contém o **código** completo — a lógica do cliente (login, protocolo de rede, UI, regras). A **arte** (packs `core_chars_*`, tiles, texturas) fica no CDN do servidor e **não** está aqui (binários grandes, não é código). Ver `docs/cdn_manifest.json` para a lista dos packs de arte.

## Estrutura

```
project.godot          # abre no Godot 4.7.2
boot.tscn / main.tscn / login.tscn
boot.gd                # entrada; content.gd baixa/monta packs; net.gd (autoload)
net/                   # stack de rede (núcleo)
  blowfish.gd + blowfish_tables.gd   # cifra do login (Blowfish ECB, words LE)
  rsa.gd                             # RSA cru (e=65537) do bloco de login
  packet.gd                          # framing de pacotes L2 (ints LE, strings UTF-16LE)
  login_client.gd                    # loginserver: Init→AuthGG→RSA→ServerList→PlayOk
  game_client.gd                     # gameserver: protocolo + ~50 comandos do cliente
  ws_stream.gd                       # ponte WebSocket (build web)
  class_names.gd / extra_packets.gd
ui/                    # 98 janelas (inventário, skills, clan, olympiad, siege, mail, market, quests, board…)
fx/                    # 13 scripts de efeitos
*.gd                   # player, terrain, geo, nameplates, lobby, login, char_create, audio, l2font…
docs/
  REVERSE_ENGINEERING.md   # como foi recuperado, detalhes
  PROTOCOL.md              # protocolo de rede (login/game, opcodes, cifras) — HF 273
  SERVER_SETUP.md          # subir Mobius HF + servidor de conteúdo e parear o cliente
  cdn_manifest.json        # lista dos packs (código + arte) no CDN
web-bridge/                # ponte WebSocket->TCP (só pro build web)
```

141 scripts, ~66k linhas.

## Como abrir

1. Instale o **Godot 4.7.2** (branch stable).
2. Godot → *Import* → aponte para `project.godot`.
3. A pasta `.godot/` (cache do editor) é regenerada automaticamente — está no `.gitignore`.

Observação: sem os packs de arte do CDN o cliente não renderiza o jogo completo, mas o código roda e é totalmente navegável/editável no editor.

## Endpoints (do próprio código)

| Serviço | Endereço |
|---|---|
| Game server | `142.132.139.17` |
| Content CDN (mobile/desktop) | `http://files.l2cor.com:8089` |
| Content CDN (web) | `https://cdn.l2emob.com` |
| Pack de código | `/<etc2\|s3tc>/core_code.pck` |
| WebSocket (web) | `wss://cdn.l2emob.com/ws/{login,game}` → login 39206 / game 38877 |

## Como foi recuperado

jadx confirmou GDScript (não C#). O APK só trazia o bootstrapper; o código real foi baixado do CDN (`core_code.pck`, não criptografado) e decompilado com **GDRE Tools v2.7.4**. Detalhes em `docs/REVERSE_ENGINEERING.md`.
