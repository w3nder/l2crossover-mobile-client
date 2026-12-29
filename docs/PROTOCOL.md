# Protocolo de rede do cliente

Reconstruído a partir de `net/`. É **Lineage II High Five, protocolo 273** — compatível
com um servidor L2J Mobius High Five (os opcodes abaixo são os padrão de HF). Fonte de
verdade: `net/login_client.gd`, `net/game_client.gd`, `net/blowfish.gd`, `net/rsa.gd`,
`net/packet.gd`.

## Framing (comum aos dois servidores)

```
[u16 size (inclui estes 2 bytes)] [body...]
```
- Inteiros **little-endian**; `double` IEEE; strings **UTF-16LE** terminadas em `\0\0`.
- `packet.gd` tem os leitores/escritores (`u8/u16/i32/i64/f/utf16...`).

---

## Login server (TCP, HF padrão porta 2106)

### Sequência
```
S Init             session id + modulus RSA scrambled + chave Blowfish
C RequestAuthLogin bloco RSA de 128 bytes (conta @0x5E, senha @0x6C)
S LoginOk
C RequestServerList
S ServerList
C RequestServerLogin  (server id)
S PlayOk           play keys (entram no game server)
```
(o AuthGameGuard/GGAuth existe no meio; as 4 words de GG não são checadas)

### Cifra do login
1. **Init** vem com **Blowfish de chave estática** + uma passada de **XOR rolante**:
   `STATIC_KEY = 6b 60 cb 5b 82 ce 90 b1 cc 2b 6c 55 6c 6c 6c 6c`.
   Desfaz XOR (`_dec_xor`) depois decifra Blowfish.
2. Todos os pacotes **após o Init** usam **Blowfish com a chave de sessão** (16 bytes do Init),
   corpo com padding a 8 bytes e a **última word = checksum XOR** de todas as anteriores (`_send`).
3. O **modulus RSA** chega embaralhado (`ScrambledKeyPair`); `_unscramble` desfaz 4 passos.
4. Login = RSA cru `m^65537 mod n`, sem padding (`rsa.gd`). No bloco de 128 bytes:
   `[0x5B]=0x24`, conta em `0x5E` (até 14 bytes ASCII), senha em `0x6C` (até 16).

### Opcodes login
| Dir | op | Pacote |
|----|----|--------|
| S→C | 0x00 | Init |
| S→C | 0x01 | LoginFail (código em `FAIL`) |
| S→C | 0x02 | AccountKicked |
| S→C | 0x03 | LoginOk |
| S→C | 0x04 | ServerList |
| S→C | 0x06 | PlayFail |
| S→C | 0x07 | PlayOk |
| S→C | 0x0B | GGAuth |
| C→S | 0x00 | RequestAuthLogin (bloco RSA) |
| C→S | 0x02 | RequestServerLogin (`login_ok1/2`, server id) |
| C→S | 0x05 | RequestServerList |
| C→S | 0x07 | AuthGameGuard (session id + 4 words) |

`ServerList` traz por servidor: id, ip (4 bytes), porta (i32), age, pvp, online, max, up, type;
depois a contagem de personagens por servidor.

---

## Game server (TCP; porta vem no ServerList)

### Sequência
```
C ProtocolVersion   273  (nunca cifrado)
S KeyPacket         8 bytes de chave (+ cauda fixa), liga a cifra
C AuthLogin         conta + as 4 play/login keys
S CharSelectionInfo
C CharacterSelect -> S CharSelected
C EnterWorld      -> S UserInfo + mundo ao redor (NpcInfo/CharInfo/MoveToLocation/...)
```

### Cifra do game (`_xor`)
XOR encadeado, 16 bytes de chave, **uma chave por direção**:
```
saída:   c[i] = plain[i] ^ key[i&15] ^ c[i-1]
entrada: p[i] = cipher[i] ^ key[i&15] ^ cipher[i-1]
```
Após cada pacote a **word em key[8] += tamanho do pacote**. Chave inicial = 8 bytes do
KeyPacket + cauda fixa `KEY_TAIL = C8 27 93 01 A1 6C 31 97`. O `ProtocolVersion` (0x0E) e o
próprio KeyPacket não são cifrados.

### Server → cliente (principais; ver `_receive` e `_world_packet`)
Seleção: `0x2E` KeyPacket · `0x09` CharSelectionInfo · `0x0F/0x10` CharCreateOk/Fail ·
`0x0B` CharSelected · `0x1D/0x1E` CharDelete ok/fail · `0x20` ServerClose.

Mundo (amostra — a lista completa está comentada em `game_client.gd`):
| op | Pacote | op | Pacote |
|----|--------|----|--------|
|0x32|UserInfo (próprio)|0x31|CharInfo (outro player)|
|0x0C|NpcInfo|0x16|DropItem|
|0x2F|MoveToLocation|0x72|MoveToPawn|
|0x47|StopMove|0x79|ValidateLocation|
|0x01|Revive|0x00|Die|
|0x33|Attack|0x18|StatusUpdate|
|0x25/0x26|AutoAttack start/stop|0x48|MagicSkillUse|
|0x54|MagicSkillLaunched|0x4A|CreatureSay (chat)|
|0x62|SystemMessage|0x19|NpcHtmlMessage|
|0x11|ItemList|0x21|InventoryUpdate|
|0x5F|SkillList|0x45/0x44|ShortCut init/register|
|0x14|TradeStart|0xD0|MultiSellList|
|0x39/0x3A|AskJoinParty/JoinParty|0x4E-0x52|PartySmallWindow*|
|0x5A-0x8E|Pledge* (clan)|0x86|QuestList|
|0xB2|PetInfo|0xA6|TutorialShowHtml|
|0x9E|PlaySound|0xB0|UI estendida (marker 0xF0)|
|0xFE|pacotes estendidos (Ex*)|0xD9|NetPing|

### Cliente → server (opcodes verificados no `game_client.gd`)
Handshake: `0x0E` ProtocolVersion · `0x2B` AuthLogin · `0x0C` CharacterCreate ·
`0x0D` CharacterDelete · `0x12` CharacterSelect · `0x11` EnterWorld.
(RequestGotoLobby, após criar char, é enviado como Ex `0xD0`+sub `0x36`.)

Ação no mundo (amostra verificada):
| op | Comando | op | Comando |
|----|---------|----|---------|
|0x0F|MoveBackwardToLocation (`move_to`)|0x1F|Action (`action`)|
|0x23|RequestBypassToServer (`bypass`)|0x22|RequestLinkHtml (`link`)|
|0x48|cancel/ActionUse (`cancel_target`)|0x74|admin command (`admin`)|
|0x59|RequestRestartPoint|0x5E|RequestShowBoard (`show_board`)|
|0x62|RequestQuestList|0x63|RequestQuestAbort|
|0x1B|AddTradeItem|0x55|AnswerTradeRequest|
|0x1C|TradeDone|0x7B|restore character|
|0x4D|clan member list|0xCC|clan rank privileges|

As ~50 funções (`move_to`, `action`, `trade_*`, `party_invite`, `shop_buy`, `wh_move`,
`enchant_item`, `henna`, `make_macro`, `pet_*`, `clan`, `admin/bypass`, …) montam os pacotes;
os opcodes exatos de cada uma estão no corpo da função correspondente.

### Pacotes estendidos
- `0xFE` (S→C) / `0xD0` (C→S): família Ex* (variation/augment, etc.) — sub-op no 2º byte.
- `0xB0` + marker `0xF0`: janelas de UI custom do servidor (`UltralightWindow`).

---

## Compatibilidade com L2J Mobius

- É **High Five (273)**. Um Mobius HF stock fala esses opcodes. Pontos a conferir ao
  parear com este cliente:
  - **GameGuard** desligado (o cliente manda words zeradas; o server não deve exigir GG real).
  - **Chave Blowfish estática** do login = a padrão do L2 (`6b60cb5b...6c6c6c6c`) — Mobius usa a mesma.
  - **Scramble do modulus** e **checksum XOR** = padrão L2 — já batem com Mobius.
  - A cifra do game (`_xor` + key[8]+=size) = `Encryption.java` do Mobius HF — idêntica.
- Resumo: um servidor **Mobius High Five** deve conversar com este cliente com pouca ou
  nenhuma adaptação no protocolo. Diferenças ficam em conteúdo custom (janelas `0xB0`,
  rates, board) — essas estão no lado servidor deles, não neste cliente.
