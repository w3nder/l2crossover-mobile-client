# Subir um servidor e parear com este cliente

Este cliente precisa de **dois** lados de servidor distintos. É a parte que mais confunde,
então leia esta seção antes de tudo.

## Os dois servidores

1. **Servidor de jogo (L2J Mobius High Five)** — TCP. É onde roda o mundo: login,
   personagens, NPCs, drops, regras. O cliente conecta via TCP (mobile/desktop) ou pela
   `web-bridge/` (web).
2. **Servidor de conteúdo (arquivos estáticos / CDN)** — HTTP. É de onde o cliente **baixa
   o próprio código** (`core_code.pck`) e a **arte** (`core_chars_*`, tiles). No cliente
   original aponta para `http://files.l2cor.com:8089`.

> **Importante:** editar o código neste repositório **não muda o jogo sozinho**. No boot, o
> `content.gd` baixa `core_code.pck` do servidor de conteúdo e **sobrepõe** o código. Para
> suas edições valerem você precisa **re-empacotar o `core_code.pck`** e servir de um
> servidor de conteúdo **seu**, repontando o `content.gd`. Veja a última seção.

---

## Parte A — Servidor de jogo (L2J Mobius High Five)

### Requisitos
- **JDK** — o Mobius recente pede JDK novo (a wiki chega a pedir JDK 25); o branch High Five
  costuma rodar em JDK 17+. Confirme no README/`build.xml` da sua distribuição.
- **MariaDB 10.5+** ou **MySQL 5.7+**.
- Fonte do **L2J Mobius — High Five** (o projeto distribui por chronicle).
- ~4 GB RAM, 2 cores para um servidor pequeno.

### Passos
1. **Baixar e compilar.** Pegue o branch High Five do L2J Mobius e rode o build (Ant via
   `build.xml`, ou o script da distribuição). Sai um `.zip` com `login/` e `game/`.
2. **Banco.** Crie os schemas (ex.: `l2jmobius_logins`, `l2jmobius_gameserver`) e rode o
   `DatabaseInstaller` do pacote para popular as tabelas.
3. **Configurar o LoginServer** (`login/config/`):
   - Porta voltada ao cliente: **2106** (padrão). Porta interna login↔game: 9014.
   - **`ForceGGAuth = False`** — este cliente manda as 4 words de GameGuard zeradas; se o
     login exigir GG real, a conexão cai. **Desligar é obrigatório para este cliente.**
   - `ShowLicence` pode ficar como preferir (o cliente trata `LoginOk` direto).
   - Dados do banco de login.
4. **Configurar o GameServer** (`game/config/`):
   - Porta do jogo: **7777** (padrão).
   - Endereço/porta do LoginServer (para registrar o game server).
   - **`AllowedProtocolRevisions` precisa incluir `273`** (este cliente é High Five,
     protocolo 273 — ver `docs/PROTOCOL.md`). Se o seu Mobius HF usa outro valor, ajuste.
   - Dados do banco de game.
5. **IP da lista de servidores (o erro clássico).** O LoginServer manda ao cliente o **IP do
   game server** dentro do `ServerList`. Esse IP **tem que ser alcançável pelo cliente**:
   - Configure em `game/config/ipconfig.xml` (copie de `default-ipconfig.xml`).
   - LAN: IP local. Internet: **IP público** (e libere 2106 + 7777 no firewall/roteador).
   - Se o cliente receber `127.0.0.1`, ele conecta nele mesmo e falha. Esse é o engano #1.
6. **Subir:** inicie o LoginServer, depois o GameServer. O game registra no login e aparece
   na lista.

### Por que deve casar com este cliente
O protocolo é High Five padrão (ver `docs/PROTOCOL.md`): chave Blowfish estática do login,
scramble do modulus, checksum XOR, e a cifra do game (`_xor` com `key[8]+=size`) são as do
`Encryption.java` do Mobius HF. Então um **Mobius HF stock** conversa com este cliente com
pouca/nenhuma mudança de protocolo. Só precisa: **GameGuard off** e **protocolo 273 permitido**.
O conteúdo custom (janelas `0xB0`, community board, rates) é do servidor **deles** e não é
exigido — o cliente só não mostra essas telas.

---

## Parte B — Apontar o cliente para o SEU game server

O host do game o cliente guarda em `user://login.cfg` (chave `[login] host`), e os defaults
estão no código:

- `net/net.gd`: `const LIVE_HOST := "142.132.139.17"` → troque pelo IP/host do seu servidor.
- `net/login_client.gd` fala com o login; a porta vem do fluxo (HF: 2106). Se você mudou a
  porta do login, ajuste onde o host/porta são montados.

Em mobile/desktop é só isso: o cliente conecta TCP direto. Em **web**, suba a `web-bridge/`
(ver `web-bridge/README.md`) e ponha seu domínio em `net/ws_stream.gd` (`WS_HOST`).

---

## Parte C — Servidor de conteúdo (para suas edições valerem)

Enquanto o `content.gd` apontar para `files.l2cor.com`, o cliente baixa o código **original**
deles e ignora o que você editou aqui. Para rodar o SEU código:

1. **Re-empacotar o `core_code.pck`** a partir deste projeto:
   - Godot editor → *Project → Export* → preset com formato `.pck`, exportando `res://` (os
     scripts). Gera `core_code.pck`.
   - Ou via GDRE Tools: `--pck-create <dir> --pck-version 2 --pck-engine-version 4.7.2
     --output core_code.pck`.
2. **Gerar o `manifest.json`** com `size` e `md5` de cada pack (o `content.gd` compara o md5
   para decidir se baixa). Formato em `docs/cdn_manifest.json`:
   ```json
   { "packs": { "core_code": { "size": <bytes>, "md5": "<md5>" }, ... }, "core": [ ... ] }
   ```
3. **Servir por HTTP** numa estrutura `/<plataforma>/` (mobile = `etc2`, desktop = `s3tc`):
   ```
   http://SEU_CONTENT/etc2/manifest.json
   http://SEU_CONTENT/etc2/core_code.pck
   http://SEU_CONTENT/etc2/<packs de arte>.pck
   ```
   Qualquer HTTP estático serve (nginx, caddy). Pode ser a mesma máquina do jogo.
4. **Repontar o `content.gd`:**
   - `const PROD_CONTENT := "http://SEU_CONTENT:PORTA"` e/ou `const PROD_HOST := "SEU_IP"`.
   - (desktop/teste) o cliente também aceita `--content=<url>`/`user://content.cfg`.
5. **Arte:** para o jogo renderizar você precisa dos packs de arte. Ou hospeda os originais
   (baixe de `files.l2cor.com/etc2/<nome>.pck` conforme `docs/cdn_manifest.json`) no seu
   content server, ou cria os seus.

---

## Checklist mínimo (LAN, mobile/desktop, sem web)

- [ ] MariaDB rodando, schemas instalados
- [ ] LoginServer: `ForceGGAuth=False`, porta 2106
- [ ] GameServer: `AllowedProtocolRevisions` inclui 273, `ipconfig.xml` com o IP certo
- [ ] `net/net.gd` `LIVE_HOST` = IP do servidor (ou `user://login.cfg`)
- [ ] Content server servindo `core_code.pck` + arte, e `content.gd` apontando pra ele
- [ ] Portas 2106/7777 abertas

## Isenção
Isto descreve interoperar este cliente com um emulador L2 que você mesmo opera. Rodar um
servidor de Lineage II e redistribuir cliente/arte envolve direitos de terceiros — verifique
a situação legal antes de disponibilizar publicamente.
