# L2 Crossover Mobile — fonte recuperado

Engenharia reversa de `l2crossover.apk`. Resultado: **fonte GDScript quase original** do cliente inteiro.

## Como chegamos aqui
- APK = Godot 4.7.2 (GDScript, **não** NativeAOT como o l2mobile). Engine em `libgodot_android.so`.
- O APK só traz um **bootstrapper** (`boot.gd`, `content.gd`, `net.gd`) — os `.gdc` são bytecode GDScript (Zstd), decompilável.
- O código real é **baixado em runtime** como pack do CDN: `http://files.l2cor.com:8089/<plataforma>/core_code.pck` (plataforma mobile = `etc2`).
- Baixei o `core_code.pck` (2.6 MB, não criptografado) e decompilei tudo com **GDRE Tools** (gdsdecomp).

## Conteúdo
- **141 scripts `.gd`, ~67k linhas.** Abre no editor **Godot 4.7.2** e recompila.
- `net/` — stack de rede (o núcleo):
  - `blowfish.gd` + `blowfish_tables.gd` — Blowfish do login (ECB, words little-endian), chave estática `6b60cb5b82ce90b1cc2b6c556c6c6c6c`
  - `rsa.gd` — RSA cru (e=65537, sem padding) pro bloco de login
  - `packet.gd` — leitura/escrita de pacotes L2 (inteiros LE, strings UTF-16LE terminadas em zero)
  - `login_client.gd` — conversa com o loginserver (Init → AuthGameGuard → RSA login → ServerList → PlayOk)
  - `game_client.gd` (92 KB, 2412 linhas) — protocolo do gameserver + ~50 comandos do cliente (move_to, action, trade, party, shop, warehouse, enchant, henna, macro, pet, admin/bypass…)
  - `ws_stream.gd` — ponte WebSocket pro build web (`wss://cdn.l2emob.com/ws/{login,game}` → websockify → login 39206 / game 38877)
  - `class_names.gd`, `extra_packets.gd`
- `ui/` — 98 janelas (inventário, skills, clan, olympiad, siege, mail, market, quests, board, etc.)
- `fx/` — 13 scripts de efeitos (skill fx, enchant glow, cloak, mount…)
- raiz — `main.gd`, `player.gd`, `terrain.gd`, `geo.gd`, `nameplates.gd`, `lobby`, `login`, `char_create`, `audio`, `l2font`…

## Endpoints
- Game server: `142.132.139.17`
- Content CDN: `http://files.l2cor.com:8089` (mobile/desktop), `https://cdn.l2emob.com` (web)
- Pack de código: `/<etc2|s3tc>/core_code.pck` (+ `manifest.json` com md5/size de cada pack)
- Packs de asset (não baixados aqui, grandes): `core_chars_*`, tiles, etc. — listados em `manifest.json`

## O que falta (se quiser o cliente rodando 100%)
Os assets 3D/texturas (`core_chars_*.pck` ~20-28 MB cada, tiles) ficam no CDN e são baixados sob demanda. O **código** está completo aqui. Para rodar/estudar o protocolo, o código basta.

## Ferramentas
jadx (confirmou GDScript), GDRE Tools v2.7.4 (decompilação), curl (download do pack do CDN).
