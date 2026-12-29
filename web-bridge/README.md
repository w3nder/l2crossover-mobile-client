# Ponte WebSocket → TCP (build web do cliente)

O cliente **mobile/desktop** fala TCP puro direto com o login/game server (Mobius).
O cliente **web** (navegador) não pode abrir socket TCP, então usa WebSocket e precisa
desta ponte na frente do servidor. Isto **não** faz parte do Mobius nem do APK — é
infra de borda que você sobe você mesmo.

## Fluxo

```
navegador (Godot WebSocketPeer, binário)
   │  wss://SEU_DOMINIO/ws/login   e   /ws/game
   ▼
nginx (TLS)                         ← termina o wss, faz upgrade HTTP/1.1
   │  proxy_pass http://127.0.0.1:39320  (login)
   │  proxy_pass http://127.0.0.1:39321  (game)
   ▼
websockify (WebSocket ↔ TCP)        ← relay binário, 1 por serviço
   │  39320 → LOGIN_TARGET (TCP do loginserver Mobius)
   │  39321 → GAME_TARGET  (TCP do gameserver Mobius)
   ▼
L2J Mobius (TCP puro)
```

Casa com `net/ws_stream.gd` do cliente:
`PORT_MAP {39206: 39320, 38877: 39321}`, `PATH_MAP {39206: "login", 38877: "game"}`,
caminhos `/ws/login` e `/ws/game`. Os bytes passam **inalterados** — o protocolo L2
(tamanhos de pacote, Blowfish, RSA) continua idêntico; a ponte só troca o transporte.

## Onde o cliente aponta

- **Produção:** em `net/ws_stream.gd`, `const WS_HOST := "SEU_DOMINIO"`. O cliente
  conecta em `wss://SEU_DOMINIO/ws/{login,game}` automaticamente no build web.
- **Teste local (sem TLS/nginx):** abra a página com `?ws=ws://127.0.0.1` na URL.
  O cliente conecta direto em `ws://127.0.0.1:39320` (login) e `:39321` (game),
  batendo no websockify sem passar pelo nginx.

## Subir

1. Copie `.env.example` para `.env` e ajuste `LOGIN_TARGET` / `GAME_TARGET` para as
   portas TCP do **seu** Mobius (defaults do crossover: 39206 / 38877; Mobius padrão
   costuma ser login 2106 / game 7777).
2. Escolha um modo:

   **Docker (mais simples):**
   ```sh
   docker compose up -d
   ```
   Sobe websockify de login (39320) e game (39321).

   **systemd (sem Docker):**
   ```sh
   sudo apt install -y websockify        # ou: pipx install websockify
   sudo cp systemd/*.service /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl enable --now l2-ws-login l2-ws-game
   ```

3. nginx com TLS: coloque `nginx-l2-bridge.conf` em `/etc/nginx/sites-available/`,
   ajuste `server_name` e os caminhos do certificado (use certbot/Let's Encrypt),
   ative e recarregue:
   ```sh
   sudo ln -s /etc/nginx/sites-available/nginx-l2-bridge.conf /etc/nginx/sites-enabled/
   sudo nginx -t && sudo systemctl reload nginx
   ```

## Notas

- **Binário:** o Godot `WebSocketPeer` manda frames binários; o websockify repassa
  binário quando o cliente não pede o subprotocolo `base64` (é o caso). Não force
  `--web`/base64.
- **Fronteira de frames não importa:** o cliente junta todos os frames num só stream
  (`_buf`), então o websockify pode quebrar/juntar como quiser.
- **Timeouts:** conexões L2 ficam abertas por horas; o nginx aqui usa
  `proxy_read_timeout 1h` e keepalive. Ajuste se precisar.
- **1 game server:** este setup assume um login e um game. Se tiver vários game
  servers em portas diferentes, replique o bloco `/ws/gameN` + um websockify por porta.
- **Firewall:** exponha só 443 (nginx). 39320/39321 ficam em `127.0.0.1` (não abra pra fora).
