extends RefCounted
##
## The game-server conversation up to character selection:
##
##   C ProtocolVersion  273 (High Five), never encrypted
##   S KeyPacket        8 key bytes (+ a fixed tail), encryption on/off
##   C AuthLogin        account + the play/login keys from the login server
##   S CharSelectionInfo   the account's characters
##   C CharacterCreate  -> S CharCreateOk (or CharCreateFail)
##   C RequestGotoLobby -> S CharSelectionInfo with the new character
##   C CharacterSelect  -> S SSQInfo, CharSelected (position, HP/MP, time)
##   C EnterWorld       -> S UserInfo, then the world around the character:
##                         NpcInfo / CharInfo / MoveToLocation / StopMove /
##                         DeleteObject / ... (see _world_packet)
##
## Packets are [u16 size][body]; with PacketEncryption on, bodies are
## XOR-chained with a 16-byte key whose word at 8 advances by each packet's
## size, separately each way (gameserver/network/Encryption.java).

signal failed(message: String)
signal characters(list: Array)
signal create_failed(message: String)
signal selected(info: Dictionary)
## Everything after EnterWorld arrives as (kind, data); net.gd forwards it
## and main.gd applies it. Positions are L2 coordinates.
signal world_event(kind: String, data: Dictionary)

const Packet := preload("res://net/packet.gd")
const ExtraPackets := preload("res://net/extra_packets.gd")
const PROTOCOL := 273
const KEY_TAIL := [0xC8, 0x27, 0x93, 0x01, 0xA1, 0x6C, 0x31, 0x97]

const CREATE_FAIL := {
	0: "Your character creation has failed.",
	1: "You cannot create another character on this account.",
	2: "This name already exists.",
	3: "Names are at most 16 characters.",
	4: "Incorrect name. Please try again.",
	5: "Characters cannot be created on this server.",
	6: "Characters cannot be created on this server.",
}

var account := ""
var character_list: Array = []

var _keys := [0, 0, 0, 0]   # login_ok1, login_ok2, play_ok1, play_ok2
## TCP natively; in a browser a WebSocket through the bridge (net/ws_stream.gd,
## the same calls). --ws=<prefix> uses it on the desktop too (checks).
const WsStream := preload("res://net/ws_stream.gd")
var _tcp = WsStream.new() if (OS.has_feature("web") or _ws_arg()) else StreamPeerTCP.new()


static func _ws_arg() -> bool:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ws="):
			WsStream.url_prefix = a.substr(5)
			return true
	return false
var _buf := PackedByteArray()
var _connected := false
var _hello_sent := false
var _macro_rev := -1         # SendMacroList: the revision being assembled
var _macro_tmp := []
var _crypt := false
var _in_key := PackedByteArray()
var _out_key := PackedByteArray()
var _done := false
## The heartbeat. A phone's connection can die without a close ever arriving
## (the network switched, the server went away): the socket still says
## connected and the game went on alone. In the world, after HEARTBEAT_MS
## with nothing from the server we ask RequestNetPing (0xB1, answered by
## NetPing 0xD9) every PING_EVERY_MS; nothing for LOST_MS at all = the
## connection is gone. A send the socket refuses fails at once (a dead
## network usually shows there first), as the desktop client does.
const HEARTBEAT_MS := 2000
const PING_EVERY_MS := 2000
const LOST_MS := 8000
## While the phone streams live its upload is busy (video + resends), so the
## server's answers can lag well past 8 s on a weak line: allow longer.
const LOST_STREAMING_MS := 25000
var streaming := false
var _send_error := false
var _in_world := false
var _last_rx_ms := 0
var _ping_ms := 0
var _last_poll_ms := 0
## Desktop check (--tier2-test=netloss): stop reading, as a dead line would.
var test_deaf := false


func open(host: String, port: int, user: String, keys: Array) -> void:
	account = user
	_keys = keys
	if _tcp.connect_to_host(host, port) != OK:
		_fail("Cannot reach the game server at %s:%d." % [host, port])


func close() -> void:
	_done = true
	_tcp.disconnect_from_host()


func poll() -> void:
	if _done:
		return
	_tcp.poll()
	match _tcp.get_status():
		StreamPeerTCP.STATUS_CONNECTING:
			return
		StreamPeerTCP.STATUS_NONE, StreamPeerTCP.STATUS_ERROR:
			_fail("The game server closed the connection." if _connected
				else "Cannot connect to the game server.")
			return
	_connected = true
	if not _hello_sent:
		_hello_sent = true
		_send(Packet.new().put_u8(0x0E).put_i32(PROTOCOL).data)
	var now := Time.get_ticks_msec()
	# A long gap since the last poll (the app was in the background, a
	# loading hitch) is not the server's silence: start counting again.
	if now - _last_poll_ms > 3000:
		_last_rx_ms = now
		_ping_ms = 0
	_last_poll_ms = now
	var n := 0 if test_deaf else _tcp.get_available_bytes()
	if n > 0:
		var got := _tcp.get_data(n)
		if got[0] == OK:
			_buf.append_array(got[1])
			_last_rx_ms = now
	if _send_error:
		_fail("The connection to the game server was lost.")
		return
	if _in_world:
		var quiet := now - _last_rx_ms
		if quiet > (LOST_STREAMING_MS if streaming else LOST_MS):
			print("[net] nothing from the game server for %d s: connection lost" % (quiet / 1000))
			_fail("The connection to the game server was lost.")
			return
		if quiet > HEARTBEAT_MS and now - _ping_ms > PING_EVERY_MS:
			_ping_ms = now
			_send(Packet.new().put_u8(0xB1).data)
			if quiet < HEARTBEAT_MS + PING_EVERY_MS + 500:
				print("[net] %.1f s quiet: RequestNetPing" % (quiet / 1000.0))
	while _buf.size() >= 2 and not _done:
		var size := _buf.decode_u16(0)
		if size < 2:
			_fail("Bad packet from the game server.")
			return
		if _buf.size() < size:
			break
		var body := _buf.slice(2, size)
		_buf = _buf.slice(size)
		if _crypt:
			body = _xor(body, false)
		_receive(body)


func create_character(name: String, race: int, female: bool, class_id: int,
		hair_style: int, hair_color: int, face: int) -> void:
	var p: RefCounted = Packet.new().put_u8(0x0C).put_str(name)
	p.put_i32(race).put_i32(1 if female else 0).put_i32(class_id)
	# INT STR CON MEN DEX WIT: the server takes them from the class
	# template and ignores these.
	for i in 6:
		p.put_i32(0)
	p.put_i32(hair_style).put_i32(hair_color).put_i32(face)
	_send(p.data)


## CharacterDelete: the server marks the slot for deletion (it goes after
## the configured days) and resends the list; a clan member or leader gets
## CharDeleteFail instead. CharacterRestore takes the mark off again.
func delete_character(slot: int) -> void:
	_send(Packet.new().put_u8(0x0D).put_i32(slot).data)


## RequestShowBoard (0x5E): open the community board (Alt+B); the server
## answers with its default page (BBSDefault).
func show_board() -> void:
	_send(Packet.new().put_u8(0x5E).put_i32(0).data)


func restore_character(slot: int) -> void:
	_send(Packet.new().put_u8(0x7B).put_i32(slot).data)


func select_character(slot: int) -> void:
	var p: RefCounted = Packet.new().put_u8(0x12).put_i32(slot)
	p.data.append_array(PackedByteArray([0, 0]))
	p.put_i32(0).put_i32(0).put_i32(0)
	_send(p.data)


## EnterWorld: 104 bytes the retail client fills with tracert data the
## server only logs.
func enter_world() -> void:
	_in_world = true
	_last_rx_ms = Time.get_ticks_msec()
	send_hardware_info()
	var p: RefCounted = Packet.new().put_u8(0x11)
	var pad := PackedByteArray()
	pad.resize(104)
	p.put_bytes(pad)
	_send(p.data)


## RequestHardWareInfo (D0:96), before EnterWorld: the main server kicks a
## player whose hardware id is unknown 5 s after EnterWorld (its
## MaxPlayersPerHWID forces KickMissingHWID on) and allows 2 per id. The
## server only compares the first string, so on Android it is a hash of the
## Android ID, which survives a reinstall (same signing key), elsewhere one
## random id per install (user://device.cfg). The prefix lets staff tell phones apart;
## the rest is the desktop layout filled with zeros (RequestHardWareInfo
## readImpl).
const DEVICE_CFG := "user://device.cfg"


static func device_id() -> String:
	# --device=<id>: several test clients on one PC (the server allows 2
	# characters per id).
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--device="):
			return "MOB-" + a.substr(9)
	if OS.has_feature("android"):
		var android_id := OS.get_unique_id()
		if android_id != "":
			return "MOB-" + ("l2cr:" + android_id).sha256_text().substr(0, 16).to_upper()
	var cfg := ConfigFile.new()
	cfg.load(DEVICE_CFG)
	var id := str(cfg.get_value("device", "id", ""))
	if id == "":
		var crypto := Crypto.new()
		id = "MOB-" + crypto.generate_random_bytes(8).hex_encode().to_upper()
		cfg.set_value("device", "id", id)
		cfg.save(DEVICE_CFG)
	return id


## Test bots running several clients in one process give each its own id.
var device_override := ""


func send_hardware_info() -> void:
	var p: RefCounted = Packet.new().put_u8(0xD0).put_u8(0x96).put_u8(0x00)
	p.put_str(device_override if device_override != "" else device_id())
	for i in 6:
		p.put_i32(0)               # windows platform / version / build, directx
	var zeros := PackedByteArray()
	zeros.resize(16)
	p.put_bytes(zeros)
	p.put_str(OS.get_processor_name())
	p.put_i32(0).put_u8(OS.get_processor_count() & 0xFF).put_i32(0)
	for i in 5:
		p.put_i32(0)               # vga count, pci speed, memory slots 1-3
	p.put_u8(0).put_i32(0).put_i32(0)
	p.put_u8(0).put_u8(0)          # vga version (short)
	p.put_str(OS.get_name())
	p.put_str(OS.get_version())
	_send(p.data)


## MoveToLocation (client 0x0F): where to, from where, 1 = mouse click.
func move_to(target: Vector3i, origin: Vector3i) -> void:
	_send(Packet.new().put_u8(0x0F).put_i32(target.x).put_i32(target.y)
		.put_i32(target.z).put_i32(origin.x).put_i32(origin.y)
		.put_i32(origin.z).put_i32(1).data)


## Action (0x1F): a click on an object. The first selects it as the
## target; on the current target it attacks (monsters) or talks (folk), the
## server walking the character there first.
func action(object_id: int, origin: Vector3i, shift := false) -> void:
	_send(Packet.new().put_u8(0x1F).put_i32(object_id).put_i32(origin.x)
		.put_i32(origin.y).put_i32(origin.z).put_u8(1 if shift else 0).data)


func cancel_target() -> void:
	var p: RefCounted = Packet.new().put_u8(0x48)
	p.data.append_array(PackedByteArray([0, 0]))
	_send(p.data)


## A dialogue link: "bypass ..." goes to RequestBypassToServer, "link ..."
## to RequestLinkHtml.
func bypass(command: String) -> void:
	_send(Packet.new().put_u8(0x23).put_str(command).data)


func link(path: String) -> void:
	_send(Packet.new().put_u8(0x22).put_str(path).data)


## Appearing (0x3A): "I have arrived". After a teleport the server holds
## the character in a teleporting state, and sends nothing of the new
## surroundings, until the client says this.
## A GM command as "//move_to 1 2 3" sends it: SendBypassBuildCmd (0x74),
## the text without the slashes.
func admin(command: String) -> void:
	_send(Packet.new().put_u8(0x74).put_str(command).data)


## The actions the server leaves to the client (ActionWnd research spec):
## trade, party, recommend, duel packets by a target's id or name.
func trade_request(object_id: int) -> void:
	_send(Packet.new().put_u8(0x1A).put_i32(object_id).data)


func party_invite(name: String) -> void:
	_send(Packet.new().put_u8(0x42).put_str(name).put_i32(0).data)


## MultiSellChoose (0xB0): make an entry `amount` times; then the echo
## of the entry's result fields the server reads and ignores.
func multisell_choose(list_id: int, entry_id: int, amount: int) -> void:
	var pk: RefCounted = Packet.new().put_u8(0xB0).put_i32(list_id).put_i32(entry_id).put_i64(amount)
	pk.put_bytes(PackedByteArray([0, 0]))            # enchant
	pk.put_i32(0).put_i32(0)                         # augment
	pk.put_bytes(PackedByteArray([0xFE, 0xFF]))      # attack element -2
	pk.put_bytes(PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))   # power + 6 defences
	_send(pk.data)


## RequestBuyItem (0x40): list id, then [item id, count] per line.
func shop_buy(list_id: int, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x40).put_i32(list_id).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i64(int(l[1]))
	_send(pk.data)


## RequestSellItem (0x37): list id, then [object id, item id, count].
func shop_sell(list_id: int, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x37).put_i32(list_id).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i32(int(l[1])).put_i64(int(l[2]))
	_send(pk.data)


## SendWareHouseDepositList (0x3B) / SendWareHouseWithDrawList (0x3C):
## [object id, count] lines - one per non-stackable (count 1), one per
## stack. The server rejects a count over the stack (withdraw: a kick).
func wh_move(deposit: bool, lines: Array) -> void:
	if lines.is_empty():
		return
	var pk: RefCounted = Packet.new().put_u8(0x3B if deposit else 0x3C).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i64(int(l[1]))
	_send(pk.data)


## The enchant window: RequestExTryToPutEnchantTargetItem D0:4C (target),
## RequestExTryToPutEnchantSupportItem D0:4D (support first, then target),
## RequestEnchantItem 0x5F (target, support - the server reads the first;
## NEVER within 2 s of the target being accepted: a kick), and
## RequestExCancelEnchantItem D0:4E.
func enchant_put_target(oid: int) -> void:
	_send(_ex(0x4C).put_i32(oid).data)


func enchant_put_support(support: int, target: int) -> void:
	_send(_ex(0x4D).put_i32(support).put_i32(target).data)


func enchant_item(target: int, support: int) -> void:
	_send(Packet.new().put_u8(0x5F).put_i32(target).put_i32(support).data)


func enchant_cancel() -> void:
	_send(_ex(0x4E).data)


## Pets: RequestPetUseItem 0x94, RequestGiveItemToPet 0x95 (count),
## RequestGetItemFromPet 0x2C (count, 0), RequestPetGetItem 0x98 (a ground
## item), RequestChangePetName 0x93.
## Macros: RequestMakeMacro 0xCD (id 0 = new), RequestDeleteMacro 0xCE.
## lines: [{type, d1, d2, cmd}] (1 skill, 3 text, 4 shortcut, 6 delay).
func make_macro(id: int, name: String, desc: String, acronym: String, icon: int, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0xCD).put_i32(id).put_str(name).put_str(desc) \
		.put_str(acronym).put_u8(icon).put_u8(mini(lines.size(), 12))
	for i in mini(lines.size(), 12):
		var l: Dictionary = lines[i]
		pk.put_u8(i + 1).put_u8(int(l["type"])).put_i32(int(l["d1"])).put_u8(int(l["d2"])).put_str(str(l["cmd"]))
	_send(pk.data)


func delete_macro(id: int) -> void:
	_send(Packet.new().put_u8(0xCE).put_i32(id).data)


## Dyes: 0xC3 draw list, 0xC4 draw info, 0x6F draw, 0x70 remove list,
## 0x71 remove info, 0x72 remove - each with one int (symbol id or 0).
func henna(op: int, id: int) -> void:
	_send(Packet.new().put_u8(op).put_i32(id).data)


## Skill enchanting: D0:0E info (current level), D0:46 detail (type, target),
## then 0x0F normal / 0x32 safe / 0x33 untrain / 0x34 route change.
func ench_skill_info(id: int, level: int) -> void:
	_send(_ex(0x0E).put_i32(id).put_i32(level).data)


func ench_skill_detail(type: int, id: int, level: int) -> void:
	_send(_ex(0x46).put_i32(type).put_i32(id).put_i32(level).data)


func ench_skill(type: int, id: int, level: int) -> void:
	_send(_ex([0x0F, 0x32, 0x33, 0x34][type]).put_i32(id).put_i32(level).data)


## Tutorial: RequestTutorialLinkHtml 0x85 (link), RequestTutorialPassCmdToServer
## 0x86 (bypass), RequestTutorialQuestionMark 0x87, RequestTutorialClientEvent 0x88.
func tutorial_link(cmd: String) -> void:
	_send(Packet.new().put_u8(0x85).put_str(cmd).data)


func tutorial_cmd(cmd: String) -> void:
	_send(Packet.new().put_u8(0x86).put_str(cmd).data)


func tutorial_mark(id: int) -> void:
	_send(Packet.new().put_u8(0x87).put_i32(id).data)


func tutorial_event(id: int) -> void:
	_send(Packet.new().put_u8(0x88).put_i32(id).data)


func pet_use_item(oid: int) -> void:
	_send(Packet.new().put_u8(0x94).put_i32(oid).data)


func pet_give(oid: int, count: int) -> void:
	_send(Packet.new().put_u8(0x95).put_i32(oid).put_i64(count).data)


func pet_take(oid: int, count: int) -> void:
	_send(Packet.new().put_u8(0x2C).put_i32(oid).put_i64(count).put_i32(0).data)


func pet_pickup(ground_oid: int) -> void:
	_send(Packet.new().put_u8(0x98).put_i32(ground_oid).data)


func pet_name(name: String) -> void:
	_send(Packet.new().put_u8(0x93).put_str(name).data)


## Friends: RequestFriendInvite 0x77 (name), RequestAnswerFriendInvite
## 0x78, RequestFriendList 0x79 (chat lines), RequestFriendDel 0x7A;
## RequestBlock 0xA9 (type 0 add / 1 remove + name, 2 list, 3 / 4 all).
func friend_invite(name: String) -> void:
	_send(Packet.new().put_u8(0x77).put_str(name).data)


func friend_answer(yes: bool) -> void:
	_send(Packet.new().put_u8(0x78).put_i32(1 if yes else 0).data)


func friend_list() -> void:
	_send(Packet.new().put_u8(0x79).data)


func friend_del(name: String) -> void:
	_send(Packet.new().put_u8(0x7A).put_str(name).data)


func block(type: int, name := "") -> void:
	var pk: RefCounted = Packet.new().put_u8(0xA9).put_i32(type)
	if type == 0 or type == 1:
		pk.put_str(name)
	_send(pk.data)


## Mail: an Ex request with no body or one int (D0:65 item list, 67 inbox,
## 69 read, 6A claim, 6B send back, 6C outbox, 6E read sent, 6F cancel,
## 86 contacts, 87 friends).
func mail_req(sub: int, id := -1) -> void:
	var pk: RefCounted = _ex(sub)
	if id >= 0:
		pk.put_i32(id)
	_send(pk.data)


## RequestDeleteReceivedPost D0:68 / RequestDeleteSentPost D0:6D.
func mail_delete(inbox: bool, ids: Array) -> void:
	var pk: RefCounted = _ex(0x68 if inbox else 0x6D).put_i32(ids.size())
	for i in ids:
		pk.put_i32(int(i))
	_send(pk.data)


## RequestSendPost D0:66: to, COD?, subject, text, [object id, count],
## the COD amount - the attachment bytes must be exact or they are lost.
func mail_send(to: String, cod: bool, subject: String, text: String, items: Array, amount: int) -> void:
	var pk: RefCounted = _ex(0x66).put_str(to).put_i32(1 if cod else 0).put_str(subject).put_str(text)
	pk.put_i32(items.size())
	for l in items:
		pk.put_i32(int(l[0])).put_i64(int(l[1]))
	pk.put_i64(amount)
	_send(pk.data)


## Contacts: D0:84 add, D0:85 delete (a name).
func mail_contact(add: bool, name: String) -> void:
	_send(_ex(0x84 if add else 0x85).put_str(name).data)


## Crafting: RequestRecipeBookOpen 0xB5 (type), RequestRecipeBookDestroy
## 0xB6, RequestRecipeItemMakeInfo 0xB7, RequestRecipeItemMakeSelf 0xB8
## (each an i32), the workshop: MessageSet 0xBA, ListSet 0xBB, ManageQuit
## 0xBC, a customer's MakeInfo 0xBE / MakeItem 0xBF / ManagePrev 0xC0.
func craft_int(op: int, v: int) -> void:
	_send(Packet.new().put_u8(op).put_i32(v).data)


func craft_shop_msg(text: String) -> void:
	_send(Packet.new().put_u8(0xBA).put_str(text.left(29)).data)


func craft_shop_set(entries: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0xBB).put_i32(entries.size())
	for e in entries:
		pk.put_i32(int(e[0])).put_i64(int(e[1]))
	_send(pk.data)


func craft_bare(op: int) -> void:
	_send(Packet.new().put_u8(op).data)


func craft_shop_info(crafter: int, recipe: int) -> void:
	_send(Packet.new().put_u8(0xBE).put_i32(crafter).put_i32(recipe).data)


func craft_shop_make(crafter: int, recipe: int, fee: int) -> void:
	_send(Packet.new().put_u8(0xBF).put_i32(crafter).put_i32(recipe).put_i64(fee).data)


## The augment windows: confirm the target D0:26, the Life Stone D0:27, the
## gemstones D0:28, augment D0:41; removal: confirm D0:42, remove D0:43.
func refine_step(sub: int, ids: Array, count := -1) -> void:
	var pk: RefCounted = _ex(sub)
	for v in ids:
		pk.put_i32(int(v))
	if count >= 0:
		pk.put_i64(count)
	_send(pk.data)


## RequestExEnchantItemAttribute D0:35: the item the stone goes on; -1 =
## cancel (a stone left chosen blocks logout / restart).
func attr_enchant(oid: int) -> void:
	_send(_ex(0x35).put_i32(oid).data)


## RequestExRemoveItemAttribute D0:23: the item, the element.
func attr_remove(oid: int, element: int) -> void:
	_send(_ex(0x23).put_i32(oid).put_i32(element).data)


## SetPrivateStoreListSell (0x31): package flag, [object id, count, price].
func store_set_sell(package: bool, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x31).put_i32(1 if package else 0).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i64(int(l[1])).put_i64(int(l[2]))
	_send(pk.data)


## SetPrivateStoreListBuy (0x9A): [item id, count, price]; the enchant /
## damaged word and the 16 attribute bytes are ignored by the server.
func store_set_buy(lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x9A).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i32(0).put_i64(int(l[1])).put_i64(int(l[2])).put_i64(0).put_i64(0)
	_send(pk.data)


## The store sign: SetPrivateStoreMsgSell 0x97 / SetPrivateStoreWholeMsg
## D0:49 (package) / SetPrivateStoreMsgBuy 0x9D; at most 29 characters.
func store_msg(kind: int, text: String) -> void:
	var t := text.left(29)
	match kind:
		8:
			_send(_ex(0x49).put_str(t).data)
		3:
			_send(Packet.new().put_u8(0x9D).put_str(t).data)
		_:
			_send(Packet.new().put_u8(0x97).put_str(t).data)


## RequestPrivateStoreQuitSell 0x96 / QuitBuy 0x9C: close our store.
func store_quit(buy: bool) -> void:
	_send(Packet.new().put_u8(0x9C if buy else 0x96).data)


## RequestPrivateStoreBuy (0x83): the seller, [his object id, count, price].
func store_buy(seller: int, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x83).put_i32(seller).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i64(int(l[1])).put_i64(int(l[2]))
	_send(pk.data)


## RequestPrivateStoreSell (0x9F): the buyer, [my object id, item id,
## count, price] (enchant / damaged words sent as 0).
func store_sell(buyer: int, lines: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x9F).put_i32(buyer).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i32(int(l[1])).put_i32(0).put_i64(int(l[2])).put_i64(int(l[3]))
	_send(pk.data)


## RequestPackageSendableItemList (0xA7): what can be sent to that character.
func freight_list(target: int) -> void:
	_send(Packet.new().put_u8(0xA7).put_i32(target).data)


## RequestPackageSend (0xA8): the target, then [object id, count] lines.
func freight_send(target: int, lines: Array) -> void:
	if lines.is_empty():
		return
	var pk: RefCounted = Packet.new().put_u8(0xA8).put_i32(target).put_i32(lines.size())
	for l in lines:
		pk.put_i32(int(l[0])).put_i64(int(l[1]))
	_send(pk.data)


## RequestRefundItem (D0:75): list id, then the refund indices.
func shop_refund(list_id: int, idx: Array) -> void:
	var pk: RefCounted = _ex(0x75).put_i32(list_id).put_i32(idx.size())
	for i in idx:
		pk.put_i32(int(i))
	_send(pk.data)


## RequestBuySellUIClose (D0:76): the shop window closed.
func shop_close() -> void:
	_send(_ex(0x76).data)


## AnswerTradeRequest (0x55): 1 yes, 0 no.
func trade_answer(yes: int) -> void:
	_send(Packet.new().put_u8(0x55).put_i32(yes).data)


## AddTradeItem (0x1B): offer an item (trade id is ignored by the server).
func trade_add(object_id: int, count: int) -> void:
	_send(Packet.new().put_u8(0x1B).put_i32(0).put_i32(object_id).put_i64(count).data)


## TradeDone (0x1C): 1 confirm, 0 cancel.
func trade_done(ok: int) -> void:
	_send(Packet.new().put_u8(0x1C).put_i32(ok).data)


## RequestDuelAnswerStart (D0:1C): party duel?, the reject option, 1 accept / 0 decline.
func duel_answer(party: int, response: int) -> void:
	_send(_ex(0x1C).put_i32(party).put_i32(0).put_i32(response).data)


## DlgAnswer (0xC6): the answer to a ConfirmDlg (message id, 1 / 0, who asked).
func dlg_answer(msg_id: int, yes: int, requester: int) -> void:
	_send(Packet.new().put_u8(0xC6).put_i32(msg_id).put_i32(yes).put_i32(requester).data)


## EndScenePlayer (D0:5B): the cutscene is over.
func end_scene(movie_id: int) -> void:
	_send(_ex(0x5B).put_i32(movie_id).data)


## RequestPartyLootModification (D0:78): the leader proposes a loot rule.
func party_loot(loot: int) -> void:
	_send(_ex(0x78).put_i32(loot).data)


## AnswerPartyLootModification (D0:79): our vote.
func party_loot_answer(yes: int) -> void:
	_send(_ex(0x79).put_i32(yes).data)


## RequestAnswerJoinParty (0x43): 1 join, 0 decline.
func party_answer(yes: int) -> void:
	_send(Packet.new().put_u8(0x43).put_i32(yes).data)


func party_leave() -> void:
	_send(Packet.new().put_u8(0x44).data)


func party_oust(name: String) -> void:
	_send(Packet.new().put_u8(0x45).put_str(name).data)


## Extended client packets: 0xD0 + a 16-bit sub-opcode.
func _ex(sub: int) -> RefCounted:
	return Packet.new().put_u8(0xD0).put_u8(sub & 0xFF).put_u8(sub >> 8)


func recommend(object_id: int) -> void:
	_send(_ex(0x7E).put_i32(object_id).data)


func party_leader(name: String) -> void:
	_send(_ex(0x0C).put_str(name).data)


func duel(name: String, party: bool) -> void:
	_send(_ex(0x1B).put_str(name).put_i32(1 if party else 0).data)


func duel_surrender() -> void:
	_send(_ex(0x45).data)


## RequestDropItem (0x17): put `count` of an item on the ground at `at`.
func drop_item(object_id: int, count: int, at: Vector3i) -> void:
	_send(Packet.new().put_u8(0x17).put_i32(object_id).put_i64(count)
		.put_i32(at.x).put_i32(at.y).put_i32(at.z).data)


## RequestDestroyItem (0x60): the trash can - `count` of a stack, 1 else.
func destroy_item(object_id: int, count: int) -> void:
	_send(Packet.new().put_u8(0x60).put_i32(object_id).put_i64(count).data)


## RequestCrystallizeItem (0x2F): a crystallizer's trash can on a graded
## weapon / armour / jewel (count 1); the server answers with crystals.
func crystallize_item(object_id: int, count: int) -> void:
	_send(Packet.new().put_u8(0x2F).put_i32(object_id).put_i64(count).data)


## RequestShortCutReg (0x3D): put an item (object id) / skill / action...
## in slot page * 12 + index; the server answers ShortCutRegister.
func shortcut_reg(type: int, slot: int, id: int, level: int) -> void:
	_send(Packet.new().put_u8(0x3D).put_i32(type).put_i32(slot).put_i32(id)
		.put_i32(level).put_i32(1).data)


## RequestShortCutDel (0x3F): empty a slot (the server resends them all).
func shortcut_del(slot: int) -> void:
	_send(Packet.new().put_u8(0x3F).put_i32(slot).data)


## RequestMagicSkillUse (0x39): cast a skill (no force, no stay).
func use_skill(skill_id: int, ctrl := false, shift := false) -> void:
	_send(Packet.new().put_u8(0x39).put_i32(skill_id).put_i32(1 if ctrl else 0)
		.put_u8(1 if shift else 0).data)


## RequestAutoSoulShot (D0:0D): a shot item's auto-use on (1) or off (0);
## the server answers ExAutoSoulShot.
func auto_shot(item_id: int, on: bool) -> void:
	_send(_ex(0x0D).put_i32(item_id).put_i32(1 if on else 0).data)


## RequestAcquireSkillInfo (0x73): a trainer's skill's details (the
## server answers AcquireSkillInfo).
func acquire_skill_info(id: int, level: int, type: int) -> void:
	_send(Packet.new().put_u8(0x73).put_i32(id).put_i32(level).put_i32(type).data)


## RequestAcquireSkill (0x7C): learn it; a squad's skill (type 3) names the
## clan unit it is for.
func acquire_skill(id: int, level: int, type: int, unit := 0) -> void:
	var pk: RefCounted = Packet.new().put_u8(0x7C).put_i32(id).put_i32(level).put_i32(type)
	if type == 3:
		pk.put_i32(unit)
	_send(pk.data)


## A packet of whole numbers / an extended one of whole numbers / one name.
func ints(op: int, list: Array) -> void:
	var pk: RefCounted = Packet.new().put_u8(op)
	for v in list:
		pk.put_i32(int(v))
	_send(pk.data)


func ex_ints(sub: int, list: Array) -> void:
	var pk: RefCounted = _ex(sub)
	for v in list:
		pk.put_i32(int(v))
	_send(pk.data)


func ex_name(sub: int, name: String) -> void:
	_send(_ex(sub).put_str(name).data)


## RequestPartyMatchList (0x80): a party room made (id 0) or changed.
func match_save(id: int, most: int, low: int, high: int, loot: int, title: String) -> void:
	_send(Packet.new().put_u8(0x80).put_i32(id).put_i32(most).put_i32(low).put_i32(high)
		.put_i32(loot).put_str(title).data)


## The clan window's requests (docs_clan_spec.md 5.2), by name.
func clan(op: String, a: Array = []) -> void:
	var pk: RefCounted = null
	match op:
		"member_list": pk = Packet.new().put_u8(0x4D)
		"member_info": pk = _ex(0x16).put_i32(int(a[0])).put_str(str(a[1]))
		"member_privs": pk = _ex(0x14).put_i32(int(a[0])).put_str(str(a[1]))
		"rank_list": pk = _ex(0x13)
		"rank_privs": pk = Packet.new().put_u8(0xCC).put_i32(int(a[0])).put_i32(1)
		"set_rank_privs": pk = Packet.new().put_u8(0xCC).put_i32(int(a[0])).put_i32(2).put_i32(int(a[1]))
		"set_grade": pk = _ex(0x15).put_str(str(a[0])).put_i32(int(a[1]))
		"apprentice": pk = _ex(0x12).put_i32(int(a[0])).put_str(str(a[1])).put_str(str(a[2]))
		"title": pk = Packet.new().put_u8(0x0B).put_str(str(a[0])).put_str(str(a[1]))
		"leave": pk = Packet.new().put_u8(0x28)
		"oust": pk = Packet.new().put_u8(0x29).put_str(str(a[0]))
		"invite": pk = Packet.new().put_u8(0x26).put_i32(int(a[0])).put_i32(int(a[1]))
		"answer": pk = Packet.new().put_u8(0x27).put_i32(int(a[0]))
		"war_list": pk = _ex(0x17).put_i32(0).put_i32(int(a[0]))
		"declare_war": pk = Packet.new().put_u8(0x03).put_str(str(a[0]))
		"end_war": pk = Packet.new().put_u8(0x05).put_str(str(a[0]))
		"del_crest": pk = Packet.new().put_u8(0x09).put_i32(0)
		"del_insignia": pk = _ex(0x11).put_i32(0)
		"user_cmd": pk = Packet.new().put_u8(0xB3).put_i32(int(a[0]))
		"get_crest": pk = Packet.new().put_u8(0x67).put_i32(int(a[0]))
		"get_insignia": pk = _ex(0x10).put_i32(int(a[0]))
		"set_crest": pk = Packet.new().put_u8(0x09).put_i32((a[0] as PackedByteArray).size()).put_bytes(a[0])
		"set_insignia": pk = _ex(0x11).put_i32((a[0] as PackedByteArray).size()).put_bytes(a[0])
		"pledge_info": pk = Packet.new().put_u8(0x65).put_i32(int(a[0]))
		"get_ally_crest": pk = Packet.new().put_u8(0x92).put_i32(int(a[0]))
		"ally_info": pk = Packet.new().put_u8(0x2E)
		"ally_invite": pk = Packet.new().put_u8(0x8C).put_i32(int(a[0]))
		"ally_answer": pk = Packet.new().put_u8(0x8D).put_i32(int(a[0]))
		"ally_leave": pk = Packet.new().put_u8(0x8E)
		"ally_dismiss": pk = Packet.new().put_u8(0x8F).put_str(str(a[0]))
		"ally_dissolve": pk = Packet.new().put_u8(0x90)
		"set_ally_crest": pk = Packet.new().put_u8(0x91).put_i32((a[0] as PackedByteArray).size()).put_bytes(a[0])
		"del_ally_crest": pk = Packet.new().put_u8(0x91).put_i32(0)
		"reorganize": pk = _ex(0x2C).put_i32(int(a[0])).put_str(str(a[1])).put_i32(int(a[2])).put_str(str(a[3]))
	if pk != null:
		_send(pk.data)


## RequestDispel (D0:4B): take one of our own buffs off.
func dispel(object_id: int, skill: int, level: int) -> void:
	_send(_ex(0x4B).put_i32(object_id).put_i32(skill).put_i32(level).data)


## RequestQuestList (0x62, no body): the server answers with QuestList.
func request_quest_list() -> void:
	_send(Packet.new().put_u8(0x62).data)


## RequestQuestAbort (0x63): give a quest up (a fresh QuestList follows).
func quest_abort(quest_id: int) -> void:
	_send(Packet.new().put_u8(0x63).put_i32(quest_id).data)


## RequestSkillList (0x50, no body): the server answers with SkillList.
func request_skill_list() -> void:
	_send(Packet.new().put_u8(0x50).data)


## RequestActionUse (0x56): sit, attack, pick up... by action id.
func use_action(action_id: int, ctrl := false, shift := false) -> void:
	_send(Packet.new().put_u8(0x56).put_i32(action_id).put_i32(1 if ctrl else 0)
		.put_u8(1 if shift else 0).data)


## Say2 (0x49): a chat line. The target (whisper only) follows the type;
## the server reads nothing else and disconnects on an unknown type.
func say(text: String, type: int, target: String = "") -> void:
	var pk: RefCounted = Packet.new().put_u8(0x49).put_str(text).put_i32(type)
	if type == 2:
		pk.put_str(target)
	_send(pk.data)


## UseItem (0x19): use or equip an item (object id, ctrl).
func use_item(object_id: int, ctrl := false) -> void:
	_send(Packet.new().put_u8(0x19).put_i32(object_id).put_i32(1 if ctrl else 0).data)


## RequestUnEquipItem (0x16): take off what is in a body slot (its mask).
func unequip(body_mask: int) -> void:
	_send(Packet.new().put_u8(0x16).put_i32(body_mask).data)


func appearing() -> void:
	_send(Packet.new().put_u8(0x3A).data)


## After death: 0 = to the village.
## RequestRestart (0x57): back to character select; the server answers
## RestartResponse 0x71 and a fresh CharSelectionInfo 0x09.
func restart_request() -> void:
	# Back to character select: no NetPing answers there.
	_in_world = false
	_send(Packet.new().put_u8(0x57).data)


## AttackRequest (0x01): on the current target, the desktop's Ctrl+click -
## a forced attack (the server's onForcedAttack).
func attack_request(oid: int, origin: Vector3i, shift := false) -> void:
	_send(Packet.new().put_u8(0x01).put_i32(oid).put_i32(origin.x).put_i32(origin.y)
		.put_i32(origin.z).put_u8(1 if shift else 0).data)


func restart_point(kind: int) -> void:
	_send(Packet.new().put_u8(0x7D).put_i32(kind).data)


## Boats: RequestGetOnVehicle 0x53 (deck place), RequestGetOffVehicle 0x54
## (world place), RequestMoveToLocationInVehicle 0x75 (deck to, deck from).
func vehicle_on(vid: int, deck: Vector3i) -> void:
	_send(Packet.new().put_u8(0x53).put_i32(vid).put_i32(deck.x).put_i32(deck.y).put_i32(deck.z).data)


func vehicle_off(vid: int, at: Vector3i) -> void:
	_send(Packet.new().put_u8(0x54).put_i32(vid).put_i32(at.x).put_i32(at.y).put_i32(at.z).data)


func vehicle_walk(vid: int, to: Vector3i, from: Vector3i) -> void:
	_send(Packet.new().put_u8(0x75).put_i32(vid).put_i32(to.x).put_i32(to.y).put_i32(to.z)
		.put_i32(from.x).put_i32(from.y).put_i32(from.z).data)


func validate_position(at: Vector3i, heading: int) -> void:
	_send(Packet.new().put_u8(0x59).put_i32(at.x).put_i32(at.y).put_i32(at.z)
		.put_i32(heading).put_i32(0).data)


func _fail(message: String) -> void:
	if _done:
		return
	_done = true
	_tcp.disconnect_from_host()
	failed.emit(message)


func _receive(body: PackedByteArray) -> void:
	var p: RefCounted = Packet.from_bytes(body)
	match p.u8():
		0x2E:  # KeyPacket
			if p.u8() == 0:
				_fail("The game server does not accept this client version.")
				return
			var key: PackedByteArray = p.bytes(8)
			key.append_array(PackedByteArray(KEY_TAIL))
			_in_key = key.duplicate()
			_out_key = key.duplicate()
			_crypt = p.i32() != 0
			_send(Packet.new().put_u8(0x2B).put_str(account)
				.put_i32(_keys[3]).put_i32(_keys[2])
				.put_i32(_keys[0]).put_i32(_keys[1]).data)
		0x09:  # CharSelectionInfo
			_char_list(p)
		0x0F:  # CharCreateOk. The server does not resend the list; ask
			# for it the way the retail client does (RequestGotoLobby).
			var ask: RefCounted = Packet.new().put_u8(0xD0)
			ask.data.append_array(PackedByteArray([0x36, 0x00]))
			_send(ask.data)
		0x10:  # CharCreateFail
			var code: int = p.i32()
			create_failed.emit(CREATE_FAIL.get(code, "Character creation failed."))
		0x0B:  # CharSelected
			var c := {}
			c["name"] = p.text()
			c["object_id"] = p.i32()
			c["title"] = p.text()
			p.i32()   # session id
			c["clan_id"] = p.i32()
			p.i32()
			c["female"] = p.i32() != 0
			c["race"] = p.i32()
			c["class_id"] = p.i32()
			p.i32()
			c["x"] = p.i32()
			c["y"] = p.i32()
			c["z"] = p.i32()
			c["hp"] = p.f64()
			c["mp"] = p.f64()
			c["sp"] = p.i32()
			c["exp"] = p.i64()
			c["level"] = p.i32()
			p.skip(4 * 8)   # karma, pk, INT STR CON MEN DEX WIT
			c["game_minutes"] = p.i32()
			selected.emit(c)
		0x1D:  # CharDeleteSuccess; the new list follows
			pass
		0x1E:  # CharDeleteFail
			var why: int = p.i32()
			create_failed.emit({2: "Clan members cannot be deleted. Leave the clan first.",
				3: "A clan leader cannot be deleted."}.get(why, "The character could not be deleted."))
		0x20:  # ServerClose
			_fail("The server closed the connection.")
		0xB0:
			# The main server drives its desktop Ultralight windows with
			# 0xB0 + marker 0xF0 (UltralightWindow.java); never a close here.
			if body.size() < 2 or body[1] != 0xF0:
				_fail("The server closed the connection.")
				return
			# [0xF0][u8 op][i32 window id], op 1 + x y w h, ops 1/2/3/7 +
			# a string (html, url or JavaScript to evaluate).
			p.u8()
			var ul := {"op": p.u8(), "id": p.i32(), "str": ""}
			if int(ul["op"]) == 1:
				ul["rect"] = [p.i32(), p.i32(), p.i32(), p.i32()]
			if int(ul["op"]) in [1, 2, 3, 7]:
				ul["str"] = p.text()
			world_event.emit("ul", ul)
		_:
			_world_packet(body[0], p)


## One item of ItemList / InventoryUpdate (AbstractItemPacket.writeItem).
## A party member as PartySmallWindow* write it: id, name, CP, HP, MP
## (current, max), level, class.
func _party_member(p: RefCounted) -> Dictionary:
	return {"oid": p.i32(), "name": p.text(), "cp": p.i32(), "max_cp": p.i32(), "hp": p.i32(),
		"max_hp": p.i32(), "mp": p.i32(), "max_mp": p.i32(), "level": p.i32(), "class_id": p.i32()}


## A trade item (AbstractItemPacket.writeTradeItem, 54 bytes: another order
## than _read_item's, no augment / mana / time).
func _read_trade_item(p: RefCounted) -> Dictionary:
	var it := {"type1": p.u16(), "object_id": p.i32(), "item_id": p.i32(), "count": p.i64()}
	it["type2"] = p.u16()
	p.u16()
	it["body"] = p.i32()
	it["enchant"] = p.u16()
	p.u16()
	p.u16()
	it["atk_attr"] = p.i16()
	it["atk_attr_power"] = p.i16()
	var defs := []
	for i in 6:
		defs.append(p.i16())
	it["def_attr"] = defs
	p.skip(3 * 2)
	return it


func _read_item(p: RefCounted) -> Dictionary:
	var it := {"object_id": p.i32(), "item_id": p.i32(), "slot": p.i32(), "count": p.i64()}
	it["type2"] = p.u16()
	p.u16()
	it["equipped"] = p.u16() != 0
	it["body"] = p.i32()
	it["enchant"] = p.u16()
	p.u16()
	it["augment"] = p.i32()
	it["mana"] = p.i32()
	it["time"] = p.i32()
	it["atk_attr"] = p.i16()
	it["atk_attr_power"] = p.i16()
	var defs := []
	for i in 6:
		defs.append(p.i16())
	it["def_attr"] = defs   # fire water wind earth holy dark
	p.skip(3 * 2)   # enchant options
	return it


func _world_packet(op: int, p: RefCounted) -> void:
	match op:
		0x11:  # ItemList: the whole inventory (open = the server asks to show it)
			var d := {"open": p.u16() != 0, "items": []}
			for i in p.u16():
				d["items"].append(_read_item(p))
			world_event.emit("items", d)
		0xCE:  # RelationChanged: per player: relation, attackable, karma, PvP flag
			var list := []
			for i in p.i32():
				list.append({"object_id": p.i32(), "relation": p.i32(), "attackable": p.i32() != 0,
					"karma": p.i32(), "pvp_flag": p.i32()})
			world_event.emit("relation", {"list": list})
		0xD0:  # MultiSellList: a page (40 entries) of an exchange list
			var d := {"list_id": p.i32(), "page": p.i32(), "finished": p.i32()}
			p.i32()   # page size
			var entries := []
			for i in p.i32():
				var e := {"id": p.i32(), "stackable": p.u8() != 0, "products": [], "ingredients": []}
				p.skip(2 + 4 + 4 + 2 + 7 * 2)   # the result echo
				var np: int = p.u16()
				var ni: int = p.u16()
				for k in np:
					var it := {"item_id": p.i32(), "body": p.i32(), "type2": p.u16(), "count": p.i64(),
						"enchant": p.u16(), "augment": p.i32(), "mana": p.i32()}
					it["atk_attr"] = p.i16()
					it["atk_attr_power"] = p.u16()
					var defs := []
					for j in 6:
						defs.append(p.u16())
					it["def_attr"] = defs
					e["products"].append(it)
				for k in ni:
					var it := {"item_id": p.i32(), "type2": p.u16(), "count": p.i64(), "enchant": p.u16(),
						"augment": p.i32(), "mana": p.i32()}
					it["atk_attr"] = p.i16()
					it["atk_attr_power"] = p.u16()
					var defs := []
					for j in 6:
						defs.append(p.u16())
					it["def_attr"] = defs
					e["ingredients"].append(it)
				entries.append(e)
			d["entries"] = entries
			world_event.emit("multisell", d)
		0xF9:  # EtcStatusUpdate: the status icons of the buff bar's last row
			world_event.emit("etc_status", {"charges": p.i32(), "weight": p.i32(), "chat_block": p.i32(),
				"danger": p.i32(), "wgrade": p.i32(), "agrade": p.i32(), "charm": p.i32(), "death": p.i32(),
				"souls": p.i32()})
		0xFA:  # ShortBuffStatusUpdate: the potion buff (skill, level, seconds; 0 = gone)
			world_event.emit("short_buff", {"skill": p.i32(), "level": p.i32(), "time": p.i32()})
		0x6B:  # SetupGauge: a bar over us (0 cast, 1 arrow reload, 2 breath, 3 mount feed)
			world_event.emit("gauge", {"object_id": p.i32(), "color": p.i32(), "current": p.i32(), "max": p.i32()})
		0x70:  # SendTradeRequest: someone asks to trade with us
			world_event.emit("trade", {"what": "ask", "d": {"oid": p.i32()}})
		0x14:  # TradeStart: the partner, then our tradeable items
			var d := {"partner": p.i32(), "items": []}
			for i in p.u16():
				d["items"].append(_read_item(p))
			world_event.emit("trade", {"what": "start", "d": d})
		0x1A, 0x1B:  # TradeOwnAdd / TradeOtherAdd: an item in our / their offer
			p.u16()
			world_event.emit("trade", {"what": "own" if op == 0x1A else "other", "d": {"item": _read_trade_item(p)}})
		0x81:  # TradeUpdate: our inventory after an offer (the count is the offered one)
			p.u16()
			var t: int = p.u16()
			world_event.emit("trade", {"what": "update", "d": {"type": t, "item": _read_trade_item(p)}})
		0x82:  # TradePressOtherOk: the partner confirmed
			world_event.emit("trade", {"what": "other_ok", "d": {}})
		0x1C:  # TradeDone: 0 cancelled, 1 finished
			world_event.emit("trade", {"what": "done", "d": {"num": p.i32()}})
		0xF3:  # ConfirmDlg: a system message to answer Yes / No, its time, who asks
			var d := {"id": p.i32()}
			var params := []
			for i in p.i32():
				params.append(_sys_param(p))
			d["params"] = params
			d["time"] = p.i32()
			d["requester"] = p.i32()
			world_event.emit("confirm", d)
		0x9F:  # StaticObjectInfo: a door (or a static object) and its state
			var d := {"static_id": p.i32(), "object_id": p.i32(), "type": p.i32()}
			p.i32()   # targetable
			p.i32()   # mesh index
			d["closed"] = p.i32() != 0
			world_event.emit("door", d)
		0x4D:  # DoorStatusUpdate: object, closed, damage, enemy, door id, hp, max hp
			var d := {"object_id": p.i32(), "closed": p.i32() != 0}
			p.i32()
			p.i32()
			d["static_id"] = p.i32()
			d["type"] = 1
			world_event.emit("door", d)
		0x3A:  # JoinParty: our invitation's answer (1 joined, 0 declined)
			world_event.emit("party", {"what": "join", "d": {"response": p.i32()}})
		0x39:  # AskJoinParty: the inviter's name, the loot rule
			world_event.emit("party", {"what": "ask", "d": {"name": p.text(), "loot": p.i32()}})
		0x4E:  # PartySmallWindowAll: the leader, the loot rule, every OTHER member
			var d := {"leader": p.i32(), "loot": p.i32(), "members": []}
			for i in p.i32():
				var m := _party_member(p)
				p.i32()
				p.i32()   # race
				p.i32()
				p.i32()
				var pet_oid: int = p.i32()
				if pet_oid != 0:   # a summon: npc id, type, name, hp, max, mp, max, level
					var pet := {"object_id": pet_oid, "npc_id": p.i32() - 1000000, "type": p.i32(),
						"owner": m["oid"], "name": p.text(), "hp": p.i32(), "max_hp": p.i32(), "mp": p.i32(),
						"max_mp": p.i32(), "level": p.i32()}
					m["pet"] = pet
				d["members"].append(m)
			world_event.emit("party", {"what": "all", "d": d})
		0x4F:  # PartySmallWindowAdd
			var d := {"leader": p.i32(), "loot": p.i32()}
			d["member"] = _party_member(p)
			world_event.emit("party", {"what": "add", "d": d})
		0x50:  # PartySmallWindowDeleteAll: no party any more
			world_event.emit("party", {"what": "clear", "d": {}})
		0x51:  # PartySmallWindowDelete
			world_event.emit("party", {"what": "delete", "d": {"oid": p.i32(), "name": p.text()}})
		0x52:  # PartySmallWindowUpdate
			world_event.emit("party", {"what": "update", "d": _party_member(p)})
		0xF4:  # PartySpelled: a member's (or their summon's) buffs
			var kind: int = p.i32()
			var d := {"oid": p.i32(), "list": []}
			for i in p.i32():
				if p.left() < 10:
					break
				d["list"].append({"skill": p.i32(), "level": p.u16(), "time": p.i32()})
			if kind == 0:
				world_event.emit("party", {"what": "spelled", "d": d})
			else:
				# Our pet (1) / servitor (2): the status window's icons.
				world_event.emit("pet", {"what": "spelled", "d": d})
		0x5A:  # PledgeShowMemberListAll: the clan and its MAIN unit's members
			# (the sub-units' members follow as 0x5C, their units as FE:40)
			var d := {"sub": p.i32(), "clan_id": p.i32(), "type": p.i32(), "name": p.text(),
				"leader": p.text(), "crest": p.i32(), "level": p.i32(), "castle": p.i32(),
				"hall": p.i32(), "fort": p.i32(), "rank": p.i32(), "rep": p.i32()}
			p.i32()
			p.i32()
			d["ally_id"] = p.i32()
			d["ally"] = p.text()
			p.i32()
			d["war"] = p.i32() != 0
			p.i32()
			var members := []
			for i in p.i32():
				var m := {"name": p.text(), "level": p.i32(), "class_id": p.i32()}
				p.i32()
				p.i32()
				m["oid"] = p.i32()
				m["sponsor"] = p.i32() != 0
				members.append(m)
			d["members"] = members
			world_event.emit("clan", {"what": "all", "d": d})
		0x5B:  # PledgeShowMemberListUpdate (object id 0 and type 0 = went offline)
			var m := {"name": p.text(), "level": p.i32(), "class_id": p.i32()}
			p.i32()
			p.i32()
			m["oid"] = p.i32()
			m["type"] = p.i32()
			m["sponsor"] = p.i32() != 0
			world_event.emit("clan", {"what": "update", "d": m})
		0x5C:  # PledgeShowMemberListAdd
			var m := {"name": p.text(), "level": p.i32(), "class_id": p.i32()}
			p.i32()
			p.i32()
			m["oid"] = p.i32()
			m["type"] = p.i32()
			world_event.emit("clan", {"what": "add", "d": m})
		0x5D:  # PledgeShowMemberListDelete
			world_event.emit("clan", {"what": "delete", "d": {"name": p.text()}})
		0x88:  # PledgeShowMemberListDeleteAll: no clan (left, ousted) or a rebroadcast follows
			world_event.emit("clan", {"what": "clear", "d": {}})
		0x8E:  # PledgeShowInfoUpdate
			var d := {"clan_id": p.i32(), "crest": p.i32(), "level": p.i32(), "castle": p.i32(),
				"hall": p.i32(), "fort": p.i32(), "rank": p.i32(), "rep": p.i32()}
			p.i32()
			p.i32()
			d["ally_id"] = p.i32()
			d["ally"] = p.text()
			p.i32()
			d["war"] = p.i32() != 0
			world_event.emit("clan", {"what": "info", "d": d})
		0x2C:  # AskJoinPledge: requestor, then the clan (or unit name, type, clan)
			var d := {"oid": p.i32(), "s1": p.text(), "type": 0}
			d["clan"] = d["s1"]
			if p.left() >= 4:
				d["type"] = p.i32()
				d["clan"] = p.text()
			world_event.emit("clan", {"what": "ask_join", "d": d})
		0x75:  # L2FriendList: [object id, name, online, online object id]
			var fl := []
			for i in p.i32():
				var f := {"oid": p.i32(), "name": p.text(), "online": p.i32() != 0}
				p.i32()
				fl.append(f)
			world_event.emit("friend", {"what": "list", "d": fl})
		0x76:  # L2Friend: 1 added / 3 removed, object id, name, online
			var act: int = p.i32()
			var f := {"oid": p.i32(), "name": p.text(), "online": p.i32() != 0}
			p.i32()
			world_event.emit("friend", {"what": "add" if act == 1 else "remove", "d": f})
		0x77:  # L2FriendStatus: online, name, object id
			var on: bool = p.i32() != 0
			world_event.emit("friend", {"what": "status", "d": {"online": on, "name": p.text(), "oid": p.i32()}})
		0x78:  # L2FriendSay: 0, receiver, sender, message
			p.i32()
			var rcv: String = p.text()
			world_event.emit("friend", {"what": "say", "d": {"to": rcv, "from": p.text(), "msg": p.text()}})
		0x83:  # FriendAddRequest: who asks
			world_event.emit("friend", {"what": "ask", "d": {"name": p.text()}})
		0x58:  # FriendList (the post box's): + class id, level
			var fx := []
			for i in p.i32():
				var f := {"oid": p.i32(), "name": p.text(), "online": p.i32() != 0}
				p.i32()
				f["class_id"] = p.i32()
				f["level"] = p.i32()
				fx.append(f)
			world_event.emit("friend", {"what": "list_ext", "d": fx})
		0x89:  # PledgeInfo: a clan's name and its alliance's
			world_event.emit("pledge_info", {"clan_id": p.i32(), "name": p.text(), "ally": p.text()})
		0xAF:  # AllyCrest: an alliance crest's bytes (DDS DXT1, 8 x 16)
			var aid: int = p.i32()
			var an: int = p.i32()
			world_event.emit("clan", {"what": "ally_crest", "d": {"id": aid, "data": p.bytes(an) if an > 0 else PackedByteArray()}})
		0xB5:  # AllianceInfo: the alliance, its leader, its clans
			var ai := {"name": p.text(), "total": p.i32(), "online": p.i32(), "leader_clan": p.text(),
				"leader": p.text(), "clans": []}
			for i in p.i32():
				var c := {"name": p.text()}
				p.i32()
				c["level"] = p.i32()
				c["leader"] = p.text()
				c["total"] = p.i32()
				c["online"] = p.i32()
				ai["clans"].append(c)
			world_event.emit("clan", {"what": "ally_info", "d": ai})
		0xBB:  # AskJoinAlly: who asks, the alliance's name
			world_event.emit("clan", {"what": "ask_ally", "d": {"oid": p.i32(), "ally": p.text()}})
		0x6A:  # PledgeCrest: a clan crest's bytes (DDS DXT1, ui/crest.gd)
			var id: int = p.i32()
			var n: int = p.i32()
			world_event.emit("clan", {"what": "crest", "d": {"id": id, "data": p.bytes(n) if n > 0 else PackedByteArray()}})
		0x2A:  # ManagePledgePower: a rank's privileges (the rank is sent as 0)
			p.i32()
			p.i32()
			world_event.emit("clan", {"what": "rank_privs", "d": {"privs": p.i32()}})
		0x86:  # QuestList: per quest its id and state - the current step, or
			# with bit 31 set a mask of the steps shown (some were skipped).
			var list := []
			for i in p.u16():
				var id: int = p.i32()
				var st: int = p.i32()
				var steps := []
				if st < 0:
					for n in range(1, 32):
						if st & (1 << (n - 1)):
							steps.append(n)
				else:
					for n in range(1, st + 1):
						steps.append(n)
				if not steps.is_empty():
					list.append({"id": id, "steps": steps})
			world_event.emit("quests", {"list": list})
		0xE8:  # SendMacroList: one macro a packet, all of one revision
			var rev: int = p.i32()
			p.u8()
			var count: int = p.u8()
			var has: bool = p.u8() != 0
			if rev != _macro_rev:
				_macro_rev = rev
				_macro_tmp = []
			if has:
				var m := {"id": p.i32(), "name": p.text(), "desc": p.text(), "acronym": p.text(), "icon": p.u8()}
				var lines := []
				for i in p.u8():
					p.u8()
					lines.append({"type": p.u8(), "d1": p.i32(), "d2": p.u8(), "cmd": p.text()})
				m["lines"] = lines
				_macro_tmp.append(m)
			if _macro_tmp.size() >= count:
				world_event.emit("macros", {"list": _macro_tmp.duplicate()})
		0xE5:  # HennaInfo: INT STR CON MEN DEX WIT (signed bytes), slots, [symbol, active]
			var st := {}
			for k in ["int", "str", "con", "men", "dex", "wit"]:
				st[k] = (p.u8() ^ 0x80) - 0x80
			var slots: int = p.i32()
			var hl := []
			for i in p.i32():
				hl.append({"id": p.i32(), "active": p.i32() != 0})
			world_event.emit("henna", {"stats": st, "slots": slots, "list": hl})
		0xEE, 0xE6:  # HennaEquipList / HennaRemoveList (count can overstate: rows by size)
			var remove: bool = op == 0xE6
			var d := {"mode": "remove" if remove else "draw", "adena": p.i64()}
			p.i32()
			var cnt: int = p.i32()
			var rows := []
			for i in mini(cnt, p.left() / 28):
				rows.append({"id": p.i32(), "dye": p.i32(), "count": p.i64(), "fee": p.i64(), "allowed": p.i32() != 0})
			d["rows"] = rows
			world_event.emit("henna_list", d)
		0xE4, 0xE7:  # HennaItemDrawInfo / HennaItemRemoveInfo
			var d := {"mode": "remove" if op == 0xE7 else "draw", "id": p.i32(), "dye": p.i32(),
				"count": p.i64(), "fee": p.i64(), "allowed": p.i32() != 0, "adena": p.i64()}
			var now := {}
			var after := {}
			for k in ["int", "str", "con", "men", "dex", "wit"]:
				now[k] = p.i32()
				after[k] = p.u8()
			d["now"] = now
			d["after"] = after
			world_event.emit("henna_info", d)
		0x71:  # RestartResponse: 1 = back to character select
			world_event.emit("restart_response", {"ok": p.i32() != 0})
		0x9E:  # PlaySound: type (0 effect, 1 music, 2 voice), name, bound, object, x, y, z, delay
			world_event.emit("play_sound", {"type": p.i32(), "name": p.text(), "bind": p.i32(),
				"object_id": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()})
		0xA6:  # TutorialShowHtml
			world_event.emit("tutorial", {"what": "html", "html": p.text()})
		0xA7:  # TutorialShowQuestionMark
			world_event.emit("tutorial", {"what": "mark", "id": p.i32()})
		0xA8:  # TutorialEnableClientEvent: the bits to report
			world_event.emit("tutorial", {"what": "events", "mask": p.i32()})
		0xA9:  # TutorialCloseHtml
			world_event.emit("tutorial", {"what": "close"})
		0xF1:  # RadarControl: show (0 add / 1 remove / 2 clear), type, x, y, z
			world_event.emit("radar", {"show": p.i32(), "type": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32()})
		0xB2:  # PetInfo: our own pet (2) / servitor (1) - the only thing that shows it to us
			var d := {"summon_type": p.i32(), "object_id": p.i32(), "npc_id": p.i32() - 1000000}
			p.i32()
			d["x"] = p.i32()
			d["y"] = p.i32()
			d["z"] = p.i32()
			d["heading"] = p.i32()
			p.i32()
			p.i32()   # casting speed
			d["patk_spd"] = p.i32()
			d["run_speed"] = p.i32()
			d["walk_speed"] = p.i32()
			p.skip(6 * 4)
			d["move_mul"] = p.f64()
			p.f64()
			d["radius"] = p.f64()
			d["height"] = p.f64()
			d["rhand"] = p.i32()
			p.i32()   # chest
			d["lhand"] = p.i32()
			p.u8()    # show name
			d["running"] = p.u8() != 0
			d["in_combat"] = p.u8() != 0
			d["dead"] = p.u8() != 0
			d["value"] = p.u8()
			p.i32()
			d["name"] = p.text()
			p.i32()
			d["title"] = p.text()
			p.i32()
			d["pvp_flag"] = p.i32()
			d["karma"] = p.i32()
			d["fed"] = p.i32()
			d["max_fed"] = p.i32()
			d["hp"] = p.i32()
			d["max_hp"] = p.i32()
			d["mp"] = p.i32()
			d["max_mp"] = p.i32()
			d["sp"] = p.i32()
			d["level"] = p.i32()
			d["exp"] = p.i64()
			d["exp0"] = p.i64()
			d["exp100"] = p.i64()
			d["weight"] = p.i32()
			d["max_load"] = p.i32()
			for k in ["patk", "pdef", "matk", "mdef", "accuracy", "evasion", "critical", "speed", "atk_spd", "cast_spd"]:
				d[k] = p.i32()
			d["ave"] = p.i32()
			d["mountable"] = p.u16() != 0
			p.u8()
			p.u16()
			d["team"] = p.u8()
			d["ss"] = p.i32()
			d["sps"] = p.i32()
			d["form"] = p.i32()
			d["ave_special"] = p.i32() if p.left() >= 4 else 0
			world_event.emit("pet_info", d)
		0xB6:  # PetStatusUpdate: position, owner, food / time, HP, MP, level, exp
			var d := {"summon_type": p.i32(), "object_id": p.i32(), "x": p.i32(), "y": p.i32(), "z": p.i32(),
				"title": p.text(), "fed": p.i32(), "max_fed": p.i32(), "hp": p.i32(), "max_hp": p.i32(),
				"mp": p.i32(), "max_mp": p.i32(), "level": p.i32(), "exp": p.i64(), "exp0": p.i64(), "exp100": p.i64()}
			world_event.emit("pet", {"what": "status", "d": d})
		0xB7:  # PetDelete
			var t: int = p.i32()
			world_event.emit("pet", {"what": "delete", "d": {"summon_type": t, "object_id": p.i32()}})
		0xB1:  # PetStatusShow: open the pet / summon window
			world_event.emit("pet", {"what": "show", "d": {"summon_type": p.i32()}})
		0xD1:  # SetSummonRemainTime: ms total, ms left
			var mt: int = p.i32()
			world_event.emit("pet", {"what": "time", "d": {"max": mt, "remain": p.i32()}})
		0xB3:  # PetItemList
			var its := []
			for i in p.u16():
				its.append(_read_item(p))
			world_event.emit("pet", {"what": "items", "d": {"items": its}})
		0xB4:  # PetInventoryUpdate: 1 add, 2 modify, 3 remove
			var pch := []
			for i in p.u16():
				var kind: int = p.u16()
				var it := _read_item(p)
				it["change"] = kind
				pch.append(it)
			world_event.emit("pet", {"what": "items_update", "d": {"items": pch}})
		0x21:  # InventoryUpdate: 1 add, 2 modify, 3 remove
			var ch := []
			for i in p.u16():
				var kind: int = p.u16()
				var it := _read_item(p)
				it["change"] = kind
				ch.append(it)
			world_event.emit("items_update", {"items": ch})
		0x32:  # UserInfo (self): everything the status windows show
			var d := {"x": p.i32(), "y": p.i32(), "z": p.i32()}
			d["vehicle"] = p.i32()   # the boat / airship we are on (0 none); x,y,z are then its place
			d["object_id"] = p.i32()
			d["name"] = p.text()
			d["race"] = p.i32()
			d["female"] = p.i32() != 0
			d["base_class"] = p.i32()
			d["level"] = p.i32()
			d["exp"] = p.i64()
			d["exp_pct"] = p.f64()
			for k in ["str", "dex", "con", "int", "wit", "men"]:
				d[k] = p.i32()
			d["max_hp"] = p.i32()
			d["hp"] = p.i32()
			d["max_mp"] = p.i32()
			d["mp"] = p.i32()
			d["sp"] = p.i32()
			d["load"] = p.i32()
			d["max_load"] = p.i32()
			p.i32()         # weapon flag
			var objs := []
			for i in 26:
				objs.append(p.i32())
			d["paperdoll_objects"] = objs   # the inventory's equipment slots
			var items := []
			for i in 26:
				items.append(p.i32())
			d["paperdoll"] = items
			p.skip(26 * 4)  # augmentations
			d["talismans"] = p.i32()
			d["cloak"] = p.i32() != 0
			d["patk"] = p.i32()
			d["patk_spd"] = p.i32()
			d["pdef"] = p.i32()
			d["evasion"] = p.i32()
			d["accuracy"] = p.i32()
			d["crit"] = p.i32()
			d["matk"] = p.i32()
			d["cast_spd"] = p.i32()
			p.i32()   # attack speed again
			d["mdef"] = p.i32()
			d["pvp_flag"] = p.i32()
			d["karma"] = p.i32()
			d["run_speed"] = p.i32()
			d["walk_speed"] = p.i32()
			p.skip(6 * 4)   # swim + fly speeds
			d["move_mul"] = p.f64()
			p.f64()   # attack speed multiplier
			p.f64()   # collision radius
			p.f64()   # collision height
			d["hair_style"] = p.i32()
			d["hair_color"] = p.i32()
			d["face"] = p.i32()
			p.i32()   # builder level
			d["title"] = p.text()
			d["clan_id"] = p.i32()
			d["crest"] = p.i32()
			d["ally_id"] = p.i32()
			d["ally_crest"] = p.i32()
			d["relation"] = p.i32()   # 0x40: the clan leader
			d["mount_type"] = p.u8()   # 0 none, 1 strider, 2 wyvern, 3 wolf
			d["store"] = p.u8()   # private store type (1 sell, 3 buy, 5 craft, 8 package; 2/4 editing)
			d["dwarven_craft"] = p.u8() != 0
			d["pk"] = p.i32()
			d["pvp"] = p.i32()
			p.skip(p.u16() * 2)   # cubic ids
			p.u8()    # party match room
			d["ave"] = p.i32()   # abnormal visual effects (stun, sleep, stealth...)
			d["flying"] = p.u8() == 2   # 1 in water, 2 on a flying mount (wyvern)
			d["clan_privs"] = p.i32()   # ClanAccess bits (1 << ordinal)
			d["recom_left"] = p.u16()
			d["recom_have"] = p.u16()
			d["mount_npc"] = _mount_npc(p.i32())
			d["inv_limit"] = p.u16()
			d["class_id"] = p.i32()
			p.i32()
			d["max_cp"] = p.i32()
			d["cp"] = p.i32()
			d["enchant"] = p.u8()   # weapon enchant: the glow (fx/enchant_glow.gd)
			d["team"] = p.u8()   # 1 blue, 2 red (duels, events): the circle under us
			d["large_crest"] = p.i32()
			d["noble"] = p.u8() != 0
			d["hero"] = p.u8() != 0
			p.u8()    # fishing
			p.skip(3 * 4)   # fish x y z
			d["name_color"] = p.i32()   # 0xBBGGRR (server: access level, custom colours)
			d["running"] = p.u8() != 0
			d["pledge_class"] = p.i32()
			d["pledge_type"] = p.i32()   # the clan unit: 0 main, 100/200 guards, 1001.. knights, -1 academy
			d["title_color"] = p.i32()
			p.i32()   # cursed weapon level
			p.i32()   # transformation
			d["atk_attr"] = p.i16()
			d["atk_attr_value"] = p.i16()
			for k in ["def_fire", "def_water", "def_wind", "def_earth", "def_holy", "def_dark"]:
				d[k] = p.i16()
			p.i32()   # agathion
			d["fame"] = p.i32()
			p.i32()   # minimap
			d["vitality"] = p.i32()
			if p.left() >= 4:
				d["ave_special"] = p.i32()
			world_event.emit("user", d)
		0x0C:  # NpcInfo
			var d := {"object_id": p.i32(), "npc_id": p.i32() - 1000000}
			d["attackable"] = p.i32() != 0
			d["x"] = p.i32()
			d["y"] = p.i32()
			d["z"] = p.i32()
			d["heading"] = p.i32()
			p.i32()
			p.i32()   # casting speed
			d["patk_spd"] = p.i32()
			d["run_speed"] = p.i32()
			d["walk_speed"] = p.i32()
			p.skip(6 * 4)
			d["move_mul"] = p.f64()
			p.f64()
			d["radius"] = p.f64()
			d["height"] = p.f64()
			d["rhand"] = p.i32()
			p.i32()   # chest
			d["lhand"] = p.i32()
			p.u8()
			d["running"] = p.u8() != 0
			d["in_combat"] = p.u8() != 0
			d["dead"] = p.u8() != 0
			p.u8()
			p.i32()
			d["name"] = p.text()
			p.i32()
			d["title"] = p.text()
			# title colour, PvP flag, karma, abnormal effects, clan / crest /
			# ally / ally crest, water, then the team (champions are red).
			if p.left() >= 34:
				p.i32()
				d["pvp_flag"] = p.i32()
				d["karma"] = p.i32()
				d["ave"] = p.i32()
				p.skip(4 * 4)
				p.u8()
				d["team"] = p.u8()
			world_event.emit("npc", d)
		0x31:  # CharInfo (another player)
			var d := {"x": p.i32(), "y": p.i32(), "z": p.i32()}
			d["vehicle"] = p.i32()   # on a boat / airship: x,y,z are its place on deck
			d["object_id"] = p.i32()
			d["name"] = p.text()
			d["race"] = p.i32()
			d["female"] = p.i32() != 0
			d["base_class"] = p.i32()
			# 21 slots here, not UserInfo's 26: no earrings, necklace or
			# rings (slots 1-5). Spread into the 26 layout the body code uses;
			# reading 26 shifted everything after it by 40 bytes (garbage
			# abnormal effects, team rings, colours on other players).
			var items := []
			for i in 21:
				items.append(p.i32())
				if i == 0:
					items.append_array([0, 0, 0, 0, 0])
			d["paperdoll"] = items
			p.skip(21 * 4 + 2 * 4)   # augmentations, talismans, cloak
			d["pvp_flag"] = p.i32()
			d["karma"] = p.i32()
			p.i32()         # casting speed
			d["patk_spd"] = p.i32()
			p.i32()
			d["run_speed"] = p.i32()
			d["walk_speed"] = p.i32()
			p.skip(6 * 4)
			d["move_mul"] = p.f64()
			p.f64()
			d["radius"] = p.f64()
			d["height"] = p.f64()
			d["hair_style"] = p.i32()
			d["hair_color"] = p.i32()
			d["face"] = p.i32()
			d["title"] = p.text()
			d["clan_id"] = p.i32()
			d["crest"] = p.i32()
			d["ally_id"] = p.i32()
			d["ally_crest"] = p.i32()
			d["sitting"] = p.u8() == 0
			d["running"] = p.u8() != 0
			d["in_combat"] = p.u8() != 0
			d["dead"] = p.u8() != 0
			d["invisible"] = p.u8() != 0
			d["mount_type"] = p.u8()   # 0 none, 1 strider, 2 wyvern, 3 wolf
			d["store"] = p.u8()   # private store type
			p.skip(p.u16() * 2)   # cubics
			p.u8()          # party match room
			d["ave"] = p.i32()   # abnormal visual effects
			d["flying"] = p.u8() == 2   # 1 in water, 2 on a flying mount
			p.u16()         # recommendations
			d["mount_npc"] = _mount_npc(p.i32())
			d["class_id"] = p.i32()
			p.i32()
			d["enchant"] = p.u8()   # weapon enchant: the glow (fx/enchant_glow.gd)
			d["team"] = p.u8()
			d["large_crest"] = p.i32()
			d["noble"] = p.u8() != 0
			d["hero"] = p.u8() != 0
			p.u8()          # fishing
			p.skip(3 * 4)   # fish x y z
			d["name_color"] = p.i32()   # 0xBBGGRR
			d["heading"] = p.i32()
			d["pledge_class"] = p.i32()
			d["pledge_type"] = p.i32()   # -1 academy
			d["title_color"] = p.i32()
			# cursed weapon level, clan reputation, transformation, agathion,
			# 1, then the special abnormal effects
			if p.left() >= 24:
				p.i32()
				d["clan_rep"] = p.i32()
				p.skip(3 * 4)
				d["ave_special"] = p.i32()
			world_event.emit("char", d)
		0x2F:  # MoveToLocation
			world_event.emit("move", {"object_id": p.i32(),
				"to": Vector3(p.i32(), p.i32(), p.i32()),
				"from": Vector3(p.i32(), p.i32(), p.i32())})
		0x72:  # MoveToPawn
			var d := {"object_id": p.i32(), "target_id": p.i32(), "distance": p.i32()}
			d["from"] = Vector3(p.i32(), p.i32(), p.i32())
			d["to"] = Vector3(p.i32(), p.i32(), p.i32())
			world_event.emit("move", d)
		0x47:  # StopMove
			world_event.emit("stop", {"object_id": p.i32(),
				"at": Vector3(p.i32(), p.i32(), p.i32()), "heading": p.i32()})
		0xD4:  # FlyToLocation: rush, jump, knock-back (kind 0 jump, 1 knock-back, 2 at once, 3 rush)
			world_event.emit("fly", {"object_id": p.i32(), "to": Vector3(p.i32(), p.i32(), p.i32()),
				"from": Vector3(p.i32(), p.i32(), p.i32()), "kind": p.i32()})
		0x79:  # ValidateLocation
			world_event.emit("validate", {"object_id": p.i32(),
				"at": Vector3(p.i32(), p.i32(), p.i32()), "heading": p.i32()})
		0x22:  # TeleportToLocation
			var d := {"object_id": p.i32(), "at": Vector3(p.i32(), p.i32(), p.i32())}
			p.i32()
			d["heading"] = p.i32()
			world_event.emit("teleport", d)
		0x08:  # DeleteObject
			world_event.emit("delete", {"object_id": p.i32()})
		0x00:  # Die: who, then (for us) where we may come back: village,
			# clan hall, castle, siege HQ, the sweep glow, in place, fortress
			var d := {"object_id": p.i32()}
			if p.left() >= 28:
				d["village"] = p.i32() != 0
				d["hall"] = p.i32() != 0
				d["castle"] = p.i32() != 0
				d["hq"] = p.i32() != 0
				d["sweepable"] = p.i32() != 0
				d["fixed"] = p.i32() != 0
				d["fort"] = p.i32() != 0
			world_event.emit("die", d)
		0x01:  # Revive
			world_event.emit("revive", {"object_id": p.i32()})
		0x33:  # Attack: attacker, first hit, attacker position, more hits
			var d := {"object_id": p.i32()}
			var hits := [{"target": p.i32(), "damage": p.i32(), "flags": p.u8()}]
			d["at"] = Vector3(p.i32(), p.i32(), p.i32())
			var more: int = p.u16()
			for i in more:
				hits.append({"target": p.i32(), "damage": p.i32(), "flags": p.u8()})
			d["hits"] = hits
			world_event.emit("attack", d)
		0x18:  # StatusUpdate: attribute id -> value (9 HP, 10 max HP, 11 MP,
			# 12 max MP, 1 level, 2 exp, 33 CP, 34 max CP)
			var d := {"object_id": p.i32()}
			var attrs := {}
			var n: int = p.i32()
			for i in n:
				var id: int = p.i32()
				attrs[id] = p.i32()
			d["attrs"] = attrs
			world_event.emit("status", d)
		0xB9:  # MyTargetSelected: our level minus the target's, 0 when
			# it cannot be attacked (the target window colours by it)
			var tid: int = p.i32()
			world_event.emit("my_target", {"object_id": tid, "level_diff": p.i16()})
		0x23:  # TargetSelected: whom another player (or an NPC) has taken as a target (Assist)
			var aoid: int = p.i32()
			world_event.emit("aims", {"object_id": aoid, "target": p.i32()})
		0x24:  # TargetUnselected (whoever it was sent about)
			world_event.emit("untarget", {"object_id": p.i32()})
		0x25:  # AutoAttackStart
			world_event.emit("combat", {"object_id": p.i32(), "on": true})
		0x26:  # AutoAttackStop
			world_event.emit("combat", {"object_id": p.i32(), "on": false})
		0x19:  # NpcHtmlMessage
			var d := {"object_id": p.i32()}
			d["html"] = p.text()
			world_event.emit("html", d)
		0x7B:  # ShowBoard: the community board - shown (1) or hidden (0), the
			# desktop's eight tab bypasses (unused: our board has its own
			# two), then "<part id><html>" ("101" / "102" / "103").
			var d := {"show": p.u8() != 0}
			for i in 8:
				p.text()
			var body: String = p.text()
			var cut: int = body.find(char(8))
			d["id"] = body.left(cut) if cut >= 0 else ""
			d["html"] = body.substr(cut + 1) if cut >= 0 else body
			world_event.emit("board", d)
		0x28:  # ChangeMoveType
			world_event.emit("move_type", {"object_id": p.i32(), "running": p.i32() != 0})
		0xF2:  # ClientSetTime
			world_event.emit("time", {"minutes": p.i32()})
		0x45:  # ShortCutInit: every shortcut (slot = page * 12 + index)
			var list := []
			var n: int = p.i32()
			for i in n:
				list.append(_shortcut(p))
			world_event.emit("shortcuts", {"list": list})
		0x44:  # ShortCutRegister: one slot set
			world_event.emit("shortcut", _shortcut(p))
		0x5F:  # SkillList: passive, level, id, disabled, enchanted
			var skills := {}
			var n: int = p.i32()
			for i in n:
				var passive: bool = p.i32() != 0
				var level: int = p.i32()
				var id: int = p.i32()
				var disabled: bool = p.u8() != 0
				var can_ench: bool = p.u8() != 0
				skills[id] = {"level": level, "passive": passive, "disabled": disabled, "can_enchant": can_ench}
			world_event.emit("skills", {"skills": skills})
		0xC7:  # SkillCoolTime: id, level, total s, remaining s
			var cools := []
			var n: int = p.i32()
			for i in n:
				cools.append({"skill": p.i32(), "level": p.i32(), "total": p.i32(), "left": p.i32()})
			world_event.emit("cooltimes", {"list": cools})
		0x05:  # SpawnItem: an item already lying on the ground
			var d := {"object_id": p.i32(), "item_id": p.i32()}
			d["pos"] = Vector3(p.i32(), p.i32(), p.i32())
			p.i32()
			d["count"] = p.i64()
			world_event.emit("ground_item", d)
		0x16:  # DropItem: dropper, then the same as SpawnItem
			var dropper: int = p.i32()
			var d := {"object_id": p.i32(), "item_id": p.i32(), "dropper": dropper}
			d["pos"] = Vector3(p.i32(), p.i32(), p.i32())
			p.i32()
			d["count"] = p.i64()
			world_event.emit("ground_item", d)
		0x17:  # GetItem: who picked up which ground item
			var who: int = p.i32()
			world_event.emit("picked_up", {"object_id": p.i32(), "by": who})
		0x8C:  # Ride: object, mounted, mount type, mount npc + 1000000, x y z
			var d := {"object_id": p.i32(), "mounted": p.i32() != 0, "mount_type": p.i32()}
			d["mount_npc"] = _mount_npc(p.i32())
			d["at"] = Vector3(p.i32(), p.i32(), p.i32())
			if not d["mounted"]:
				d["mount_type"] = 0
				d["mount_npc"] = 0
			world_event.emit("ride", d)
		0x29:  # ChangeWaitType: object, 0 sit / 1 stand / 2-3 fake death
			world_event.emit("wait_type", {"object_id": p.i32(), "type": p.i32()})
		0x27:  # SocialAction: object, action (2122 level up, 20016 hero,
			# 2..18 emotes)
			world_event.emit("social", {"object_id": p.i32(), "action": p.i32()})
		0x90:  # AcquireSkillList: type, then per skill id, next level, max
			# level, SP cost, requirements (+ a sub-unit int for type 3)
			var d := {"type": p.i32()}
			var list := []
			var n: int = p.i32()
			for i in n:
				var row := {"id": p.i32(), "level": p.i32(), "max_level": p.i32(), "sp": p.i32(),
					"req": p.i32()}
				if int(d["type"]) == 3:
					p.i32()
				list.append(row)
			d["skills"] = list
			world_event.emit("acquire_list", d)
		0x91:  # AcquireSkillInfo: id, level, cost, type, required items
			var d := {"id": p.i32(), "level": p.i32(), "sp": p.i32(), "type": p.i32()}
			var items := []
			var n: int = p.i32()
			for i in n:
				p.i32()          # requirement type (99: an item)
				var item := {"item_id": p.i32(), "count": p.i64()}
				p.i32()
				items.append(item)
			d["items"] = items
			world_event.emit("acquire_info", d)
		0x94:  # AcquireSkillDone: a skill was learned
			world_event.emit("acquire_done", {})
		0x85:  # AbnormalStatusUpdate: our buffs / debuffs / toggles on
			# (the count can exceed the entries: the server skips unused ones)
			var list := []
			var n: int = p.u16()
			for i in n:
				if p.left() < 10:
					break
				list.append({"skill": p.i32(), "level": p.u16(), "time": p.i32()})
			world_event.emit("abnormals", {"list": list})
		0x48:  # MagicSkillUse: caster, target, skill, level, hit time, reuse
			var d := {"object_id": p.i32(), "target_id": p.i32(), "skill": p.i32(),
				"level": p.i32(), "hit_ms": p.i32(), "reuse_ms": p.i32()}
			world_event.emit("skill_use", d)
		0x49:  # MagicSkillCanceled
			world_event.emit("skill_cancel", {"object_id": p.i32()})
		0x54:  # MagicSkillLaunched: caster, skill, level, targets
			var d := {"object_id": p.i32(), "skill": p.i32(), "level": p.i32()}
			var targets := []
			var n: int = p.i32()
			for i in n:
				targets.append(p.i32())
			d["targets"] = targets
			world_event.emit("skill_launched", d)
		0x4A:  # CreatureSay: sender, chat type, name, message id (-1 =
			# text), then the text or the NpcString's parameters
			var d := {"object_id": p.i32(), "type": p.i32()}
			d["name"] = p.text()
			d["msg_id"] = p.i32()
			d["params"] = _strings_to_end(p)
			world_event.emit("chat", d)
		0x30:  # NpcSay: object, type, npc id + 1000000, NpcString id
			var d := {"object_id": p.i32(), "type": p.i32()}
			d["npc_id"] = p.i32() - 1000000
			d["msg_id"] = p.i32()
			d["params"] = _strings_to_end(p)
			world_event.emit("chat", d)
		0x62:  # SystemMessage: id, then typed parameters
			var d := {"id": p.i32()}
			var params := []
			var n: int = p.i32()
			for i in n:
				params.append(_sys_param(p))
			d["params"] = params
			world_event.emit("sysmsg", d)
		0xDC:  # RecipeBookItemList: 0 dwarven / 1 common, max MP, the recipe list ids
			var d := {"what": "book", "type": p.i32(), "max_mp": p.i32(), "ids": []}
			for i in p.i32():
				d["ids"].append(p.i32())
				p.i32()
			world_event.emit("craft", d)
		0xDD:  # RecipeItemMakeInfo: the recipe, its type, our MP, the (unreliable) result
			world_event.emit("craft", {"what": "make", "id": p.i32(), "type": p.i32(), "mp": p.i32(),
				"max_mp": p.i32(), "result": p.i32()})
		0xDE:  # RecipeShopManageList: setting up our workshop - the book, the remembered list
			var d := {"what": "manage", "oid": p.i32(), "adena": p.i32(), "type": p.i32(), "book": [], "list": []}
			for i in p.i32():
				d["book"].append(p.i32())
				p.i32()
			for i in p.i32():
				var rid: int = p.i32()
				p.i32()
				d["list"].append([rid, p.i64()])
			world_event.emit("craft", d)
		0xDF:  # RecipeShopSellList: a workshop's offers to us
			var d := {"what": "sell_list", "oid": p.i32(), "mp": p.i32(), "max_mp": p.i32(), "adena": p.i64(), "list": []}
			for i in p.i32():
				var rid: int = p.i32()
				p.i32()
				d["list"].append([rid, p.i64()])
			world_event.emit("craft", d)
		0xE0:  # RecipeShopItemInfo: one of a workshop's recipes (result always -1)
			world_event.emit("craft", {"what": "shop_info", "oid": p.i32(), "id": p.i32(), "mp": p.i32(),
				"max_mp": p.i32(), "result": p.i32()})
		0x7C:  # ChooseInventoryItem: a scroll was used (its item id) - the enchant window
			world_event.emit("enchant", {"what": "show", "scroll": p.i32()})
		0x87:  # EnchantResult: 0 success, 1 crystallized (+ crystal id, count), 2 cancelled,
			# 3 blessed failure (-> +0), 4 destroyed, 5 safe failure (level kept)
			world_event.emit("enchant", {"what": "result", "result": p.i32(), "crystal": p.i32(), "count": p.i64()})
		0xA0:  # PrivateStoreManageListSell: setting up our sell / package store
			var d := {"oid": p.i32(), "package": p.i32() != 0, "adena": p.i64(), "top": [], "bot": []}
			for i in p.i32():
				var it := _read_item(p)
				d["top"].append({"it": it, "default": p.i64()})
			for i in p.i32():
				var it := _read_item(p)
				var price: int = p.i64()
				d["bot"].append({"it": it, "count": int(it["count"]), "price": price, "default": p.i64()})
			world_event.emit("pstore", {"mode": "sell_list", "d": d})
		0xBD:  # PrivateStoreManageListBuy: setting up our buy store
			var d := {"oid": p.i32(), "adena": p.i64(), "top": [], "bot": []}
			for i in p.i32():
				var it := _read_item(p)
				d["top"].append({"it": it, "default": p.i64()})
			for i in p.i32():
				var it := _read_item(p)
				var price: int = p.i64()
				var dflt: int = p.i64()
				d["bot"].append({"it": it, "count": p.i64(), "price": price, "default": dflt})
			world_event.emit("pstore", {"mode": "buy_list", "d": d})
		0xA1:  # PrivateStoreListSell: a sell store we are buying from
			var d := {"oid": p.i32(), "package": p.i32() != 0, "adena": p.i64(), "top": [], "bot": []}
			for i in p.i32():
				var it := _read_item(p)
				var price: int = p.i64()
				d["top"].append({"it": it, "price": price, "default": p.i64()})
			world_event.emit("pstore", {"mode": "buy", "d": d})
		0xBE:  # PrivateStoreListBuy: a buy store we are selling to
			var d := {"oid": p.i32(), "adena": p.i64(), "top": [], "bot": []}
			for i in p.i32():
				var it := _read_item(p)
				p.i32()
				var price: int = p.i64()
				var dflt: int = p.i64()
				d["top"].append({"it": it, "price": price, "default": dflt, "want": p.i64()})
			world_event.emit("pstore", {"mode": "sell", "d": d})
		0xA2, 0xBF, 0xE1:  # PrivateStoreMsgSell / MsgBuy / RecipeShopMsg: the sign
			world_event.emit("store_msg", {"oid": p.i32(), "kind": {0xA2: 1, 0xBF: 3, 0xE1: 5}[op], "text": p.text()})
		0x41, 0x42:  # WareHouseDepositList / WareHouseWithdrawalList
			# type 1 private (and freight withdraw), 4 clan; the player's adena;
			# u16 n x {item block, i32 object id}.
			var d := {"type": p.u16(), "adena": p.i64(), "items": []}
			for i in p.u16():
				var it := _read_item(p)
				p.i32()
				d["items"].append(it)
			world_event.emit("warehouse", {"what": "deposit" if op == 0x41 else "withdraw", "d": d})
		0xC8:  # PackageToList: the account's other characters (freight)
			var chars := []
			for i in p.i32():
				chars.append([p.i32(), p.text()])
			world_event.emit("warehouse", {"what": "freight_to", "d": {"chars": chars}})
		0xD2:  # PackageSendableList: what can go to that character (i32 n)
			var d := {"target": p.i32(), "adena": p.i64(), "items": []}
			for i in p.i32():
				var it := _read_item(p)
				p.i32()
				d["items"].append(it)
			world_event.emit("warehouse", {"what": "freight_items", "d": d})
		0x9C, 0x9D, 0xC9, 0xCA, 0xCB, 0x60, 0x6C, 0x6D, 0x6E, 0x6F, 0x7E, 0x7F, 0x80, 0xC0:  # party rooms, sieges, boats
			var xp: Array = ExtraPackets.read(op, p)
			if not xp.is_empty():
				world_event.emit(str(xp[0]), {"what": xp[1], "d": xp[2]})
		0xFE:  # extended packets
			var ex: int = p.u16()
			if ex in ExtraPackets.EX:  # sieges, Olympiad, party rooms, command channel
				var xe: Array = ExtraPackets.read_ex(ex, p)
				if not xe.is_empty():
					world_event.emit(str(xe[0]), {"what": xe[1], "d": xe[2]})
			elif ex == 0x2F:  # ExStorageMaxCount: inventory, warehouse, clan warehouse, store slots...
				var mx := {"inventory": p.i32(), "warehouse": p.i32(), "clan_warehouse": p.i32(),
					"private_sell": p.i32(), "private_buy": p.i32(), "dwarf_recipes": p.i32(), "common_recipes": p.i32()}
				world_event.emit("warehouse", {"what": "max", "d": mx})
				world_event.emit("pstore_max", mx)
				world_event.emit("craft", {"what": "max", "dwarf": mx["dwarf_recipes"], "common": mx["common_recipes"]})
			elif ex == 0xA0:  # ExVitalityPointInfo: our vitality points changed (0..20000)
				world_event.emit("vitality", {"points": p.i32()})
			elif ex >= 0x51 and ex <= 0x58:  # the augment windows (Refinery / Unrefinery)
				var d := {"what": ex}
				match ex:
					0x53:  # ExPutItemResultForVariationMake: the target accepted
						d["oid"] = p.i32()
						d["item_id"] = p.i32()
					0x54:  # ExPutIntensiveResultForVariationMake: the Life Stone; the gems it needs
						d["oid"] = p.i32()
						d["item_id"] = p.i32()
						d["gem_id"] = p.i32()
						d["gem_count"] = p.i64()
					0x55:  # ExPutCommissionResultForVariationMake: the gems accepted
						d["oid"] = p.i32()
						d["item_id"] = p.i32()
						d["count"] = p.i64()
					0x56:  # ExVariationResult: the two options, 1 ok / 0 failed
						d["op1"] = p.i32()
						d["op2"] = p.i32()
						d["result"] = p.i32()
					0x57:  # ExPutItemResultForVariationCancel: the item, its options, the fee
						d["oid"] = p.i32()
						d["item_id"] = p.i32()
						d["op1"] = p.i32() & 0xFFFF
						d["op2"] = p.i32()
						d["price"] = p.i64()
					0x58:  # ExVariationCancelResult
						d["result"] = p.i32()
				world_event.emit("refine", d)
			elif ex == 0x20:  # ExShowQuestInfo: open the quest list (the Adventurer's)
				world_event.emit("quest_info", {})
			elif ex == 0x2A:  # ExEnchantSkillInfo: id, level, can add, enchanted, route levels
				var d := {"id": p.i32(), "level": p.i32(), "can_add": p.i32() != 0, "enchanted": p.i32() != 0}
				var lv := []
				for i in p.i32():
					lv.append(p.i32())
				d["levels"] = lv
				world_event.emit("ench_skill", {"what": "info", "d": d})
			elif ex == 0x5E:  # ExEnchantSkillInfoDetail: type, id, level, sp, rate, items
				var d := {"type": p.i32(), "id": p.i32(), "level": p.i32(), "sp": p.i32(), "rate": p.i32()}
				var items := []
				for i in p.i32():
					items.append([p.i32(), p.i32()])
				d["items"] = items
				world_event.emit("ench_skill", {"what": "detail", "d": d})
			elif ex == 0xA7:  # ExEnchantSkillResult
				world_event.emit("ench_skill", {"what": "result", "d": {"ok": p.i32() != 0}})
			elif ex == 0x33:  # ExSetCompassZoneCode: 12 peace, 14 PvP, 11 siege, 15 general...
				world_event.emit("zone", {"code": p.i32()})
			elif ex == 0xA9:  # ExNoticePostArrived: 1 new mail now, 0 unread at login
				world_event.emit("mail", {"what": "notice", "anim": p.i32()})
			elif ex == 0xAA or ex == 0xAC:  # ExShowReceivedPostList / ExShowSentPostList
				var now: int = p.i32()
				var rows := []
				for i in p.i32():
					var m := {"id": p.i32(), "subject": p.text(), "name": p.text(), "cod": p.i32() != 0,
						"expires": p.i32(), "unread": p.i32() != 0}
					p.i32()
					m["items"] = p.i32() != 0
					if ex == 0xAA:
						m["returned"] = p.i32() != 0
						m["system"] = p.i32()
						p.i32()
					rows.append(m)
				world_event.emit("mail", {"what": "inbox" if ex == 0xAA else "outbox", "now": now, "rows": rows})
			elif ex == 0xAB or ex == 0xAD:  # ExReplyReceivedPost / ExReplySentPost
				var m := {"id": p.i32(), "cod": p.i32() != 0, "sent": ex == 0xAD, "items": []}
				if ex == 0xAB:
					p.i32()
				m["name"] = p.text()
				m["subject"] = p.text()
				m["text"] = p.text()
				var n: int = p.i32()
				for i in n:
					var it := _read_item(p)
					p.i32()
					m["items"].append(it)
				m["adena"] = p.i64()
				if ex == 0xAB:
					m["returnable"] = p.i32() != 0
					m["system"] = p.i32()
				elif n > 0 and p.left() >= 4:
					m["system"] = p.i32()
				world_event.emit("mail", {"what": "read", "d": m})
			elif ex == 0xB2:  # ExReplyPostItemList: what can be attached
				var its := []
				for i in p.i32():
					its.append(_read_item(p))
				world_event.emit("mail", {"what": "items", "items": its})
			elif ex == 0xB3:  # ExChangePostState: 1 inbox / 0 outbox; [mail id, 0 deleted / 1 read / 2 rejected]
				var board: int = p.i32()
				var st := []
				for i in p.i32():
					st.append([p.i32(), p.i32()])
				world_event.emit("mail", {"what": "state", "inbox": board == 1, "list": st})
			elif ex == 0xB4:  # ExNoticePostSent
				p.i32()
				world_event.emit("mail", {"what": "sent"})
			elif ex == 0xD3:  # ExShowContactList
				var cl := []
				for i in p.i32():
					cl.append(p.text())
				world_event.emit("mail", {"what": "contacts", "list": cl})
			elif ex == 0xD2:  # ExConfirmAddingContact
				var cn: String = p.text()
				world_event.emit("mail", {"what": "contact_added", "name": cn, "ok": p.i32() == 1})
			elif ex == 0x62:  # ExChooseInventoryAttributeItem: a stone used (item id), its element, max level
				var d := {"what": "show", "stone": p.i32(), "element": -1}
				for e in 6:
					if p.i32() == 1:
						d["element"] = e
				d["max"] = p.i32()
				world_event.emit("attr", d)
			elif ex == 0x61:  # ExAttributeEnchantResult: the power (not a success flag)
				world_event.emit("attr", {"what": "result", "power": p.i32()})
			elif ex == 0x74:  # ExShowBaseAttributeCancelWindow: [object id, fee]
				var items := []
				for i in p.i32():
					var oid: int = p.i32()
					items.append([oid, p.i64()])
				world_event.emit("attr", {"what": "remove_list", "items": items})
			elif ex == 0x75:  # ExBaseAttributeCancelResult: 1, the item, the element removed
				p.i32()
				world_event.emit("attr", {"what": "removed", "oid": p.i32(), "element": p.i32()})
			elif ex == 0x81:  # ExPutEnchantTargetItemResult: the target's object id, 0 = refused
				world_event.emit("enchant", {"what": "target", "result": p.i32()})
			elif ex == 0x82:  # ExPutEnchantSupportItemResult: the support's object id, 0 = refused
				world_event.emit("enchant", {"what": "support", "result": p.i32()})
			elif ex == 0x80:  # ExPrivateStoreSetWholeMsg: a package sale's sign
				world_event.emit("store_msg", {"oid": p.i32(), "kind": 8, "text": p.text()})
			elif ex == 0x4A:  # ExUseSharedGroupItem: an item reuse group's time (seconds)
				world_event.emit("item_reuse", {"item_id": p.i32(), "group": p.i32(), "left": p.i32(), "total": p.i32()})
			elif ex == 0x4C:  # ExDuelAskStart: who challenges us, party duel?
				world_event.emit("duel", {"what": "ask", "d": {"name": p.text(), "party": p.i32()}})
			elif ex == 0x4D or ex == 0x4E or ex == 0x4F:  # ExDuelReady / Start / End
				world_event.emit("duel", {"what": {0x4D: "ready", 0x4E: "start", 0x4F: "end"}[ex], "d": {"party": p.i32()}})
			elif ex == 0x50:  # ExDuelUpdateUserInfo: an opponent's gauges
				world_event.emit("duel", {"what": "info", "d": {"name": p.text(), "oid": p.i32(), "class_id": p.i32(),
					"level": p.i32(), "hp": p.i32(), "max_hp": p.i32(), "mp": p.i32(), "max_mp": p.i32(),
					"cp": p.i32(), "max_cp": p.i32()}})
			elif ex == 0x99:  # ExStartScenePlayer: a cutscene (answered at once: not played)
				world_event.emit("movie", {"id": p.i32()})
			elif ex == 0xBF:  # ExAskModifyPartyLooting: the leader asks to change the loot rule
				world_event.emit("party", {"what": "loot_ask", "d": {"name": p.text(), "loot": p.i32()}})
			elif ex == 0xC0:  # ExSetPartyLooting: the vote's result
				world_event.emit("party", {"what": "loot_set", "d": {"result": p.i32(), "loot": p.i32()}})
			elif ex == 0x18 or ex == 0x19:  # ExPartyPetWindowAdd / Update
				var d := {"object_id": p.i32(), "npc_id": p.i32() - 1000000, "type": p.i32(), "owner": p.i32(),
					"name": p.text(), "hp": p.i32(), "max_hp": p.i32(), "mp": p.i32(), "max_mp": p.i32(),
					"level": p.i32()}
				world_event.emit("party", {"what": "pet", "d": d})
			elif ex == 0x6A:  # ExPartyPetWindowDelete
				world_event.emit("party", {"what": "pet_delete", "d": {"object_id": p.i32(), "owner": p.i32()}})
			elif ex == 0xB7:  # BuyList (kind 0) / ExBuySellList (kind 1)
				var kind: int = p.i32()
				if kind == 0:
					var d := {"adena": p.i64(), "list_id": p.i32(), "items": []}
					var n: int = p.u16()
					# The count includes sold-out limited goods the server
					# then leaves out (BuyList.java): read what is there.
					n = mini(n, p.left() / 76)
					for i in n:
						var it := _read_item(p)
						d["items"].append({"it": it, "price": p.i64()})
					world_event.emit("shop", {"what": "buy", "d": d})
				else:
					var d := {"sell": [], "refund": []}
					for i in p.u16():
						var it := _read_item(p)
						d["sell"].append({"it": it, "price": p.i64()})
					for i in p.u16():
						var it := _read_item(p)
						var idx: int = p.i32()
						d["refund"].append({"it": it, "index": idx, "price": p.i64()})
					d["done"] = p.u8() if p.left() > 0 else 0
					world_event.emit("shop", {"what": "sell", "d": d})
			elif ex == 0x3A:  # PledgeSkillList: the clan's skills, then the units' (squad) skills
				var d := {"skills": [], "sub": []}
				var n: int = p.i32()
				var ns: int = p.i32()
				for i in n:
					d["skills"].append([p.i32(), p.i32()])
				for i in ns:
					d["sub"].append([p.i32(), p.i32(), p.i32()])
				world_event.emit("clan", {"what": "skills", "d": d})
			elif ex == 0x1B:  # ExPledgeEmblem: a clan insignia's bytes
				p.i32()
				var id: int = p.i32()
				var n: int = p.i32()
				world_event.emit("clan", {"what": "insignia", "d": {"id": id, "data": p.bytes(n) if n > 0 else PackedByteArray()}})
			elif ex == 0x3B:  # PledgeSkillListAdd
				world_event.emit("clan", {"what": "skill_add", "d": {"id": p.i32(), "level": p.i32()}})
			elif ex == 0x3C:  # PledgePowerGradeList: the ranks
				var ranks := []
				for i in p.i32():
					ranks.append([p.i32(), p.i32()])
				world_event.emit("clan", {"what": "ranks", "d": {"ranks": ranks}})
			elif ex == 0x3D:  # PledgeReceivePowerInfo: a member's rank and privileges
				world_event.emit("clan", {"what": "member_privs",
					"d": {"grade": p.i32(), "name": p.text(), "privs": p.i32()}})
			elif ex == 0x3E:  # PledgeReceiveMemberInfo
				world_event.emit("clan", {"what": "member_info", "d": {"type": p.i32(), "name": p.text(),
					"title": p.text(), "grade": p.i32(), "unit": p.text(), "sponsor": p.text()}})
			elif ex == 0x3F:  # PledgeReceiveWarList: tab (0 declared, 1 under attack)
				var d := {"tab": p.i32(), "clans": []}
				p.i32()
				for i in p.i32():
					# The count includes disbanded clans the server then
					# leaves out: stop at the packet's end.
					if p.left() < 10:
						break
					d["clans"].append(p.text())
					p.i32()
					p.i32()
				world_event.emit("clan", {"what": "wars", "d": d})
			elif ex == 0x40:  # PledgeReceiveSubPledgeCreated: a unit, its name and captain
				p.i32()
				world_event.emit("clan", {"what": "unit", "d": {"type": p.i32(), "name": p.text(), "captain": p.text()}})
			elif ex == 0xC6:  # ExQuestItemList: the quest items (ItemList leaves them out)
				var items := []
				for i in p.u16():
					items.append(_read_item(p))
				world_event.emit("quest_items", {"items": items})
			elif ex == 0x21:  # ExShowQuestMark: a quest moved on a step
				world_event.emit("quest_mark", {"quest_id": p.i32()})
			elif ex == 0xC5:  # ExQuestNpcLogList: kill counts of a quest
				var d := {"quest_id": p.i32(), "npcs": {}}
				for i in p.u8():
					var npc: int = p.i32() - 1000000
					p.u8()
					d["npcs"][npc] = p.i32()
				world_event.emit("quest_kills", d)
			elif ex == 0x8D:  # ExNpcQuestHtmlMessage: npc, html, quest id (quest .htm pages)
				var d := {"object_id": p.i32(), "html": p.text()}
				d["quest_id"] = p.i32()
				world_event.emit("html", d)
			elif ex == 0xDA:  # ExBrExtraUserInfo: the event looks (headphones, Power of Eva...)
				world_event.emit("event_look", {"object_id": p.i32(), "ave": p.i32()})
			elif ex == 0x0C:  # ExAutoSoulShot: item id, 1 on / 0 off
				world_event.emit("autoshot", {"item_id": p.i32(), "on": p.i32() != 0})
			elif ex == 0x39:  # ExShowScreenMessage
				var d := {"msg_type": p.i32(), "sys_id": p.i32(), "position": p.i32()}
				p.i32()
				d["small"] = p.i32() == 1
				p.i32()
				p.i32()
				d["effect"] = p.i32()
				d["time"] = p.i32()
				d["fade"] = p.i32()
				d["npcstring"] = p.i32()
				d["params"] = _strings_to_end(p)
				world_event.emit("screen_msg", d)


## Strings until the packet ends (NpcString parameters are not counted).
func _strings_to_end(p: RefCounted) -> Array:
	var out := []
	while p.left() >= 2:
		out.append(p.text())
	return out


## One SystemMessage parameter as [type, value] (SystemMessage.java): text
## / player name as a string, numbers, npc / item / skill ids, a zone's
## coordinates.
func _sys_param(p: RefCounted) -> Array:
	var t: int = p.i32()
	match t:
		0, 12:
			return [t, p.text()]
		6:
			return [t, p.i64()]
		4:
			var id: int = p.i32()
			return [t, id, p.i32()]
		7:
			return [t, [p.i32(), p.i32(), p.i32()]]
		_:
			return [t, p.i32()]


## A ShortCutInit / ShortCutRegister entry.
func _shortcut(p: RefCounted) -> Dictionary:
	var d := {"type": p.i32(), "slot": p.i32()}
	match int(d["type"]):
		1:  # item: object id, char type, reuse group, 3 more ints / shorts
			d["id"] = p.i32()
			p.i32()
			d["group"] = p.i32()
			p.skip(12)
		2:  # skill: id, level, 0, char type
			d["id"] = p.i32()
			d["level"] = p.i32()
			p.u8()
			p.i32()
		_:
			d["id"] = p.i32()
			p.i32()
	return d


func _char_list(p: RefCounted) -> void:
	var count: int = p.i32()
	p.i32()  # characters allowed per account
	p.u8()
	character_list = []
	for i in count:
		var c := {}
		c["name"] = p.text()
		c["object_id"] = p.i32()
		p.text()  # account
		p.i32()   # session id
		c["clan_id"] = p.i32()
		p.i32()   # builder level
		c["female"] = p.i32() != 0
		c["race"] = p.i32()
		c["base_class"] = p.i32()
		p.i32()   # game server name
		c["x"] = p.i32()
		c["y"] = p.i32()
		c["z"] = p.i32()
		c["hp"] = p.f64()
		c["mp"] = p.f64()
		c["sp"] = p.i32()
		c["exp"] = p.i64()
		p.f64()   # exp percent
		c["level"] = p.i32()
		c["karma"] = p.i32()
		c["pk"] = p.i32()
		c["pvp"] = p.i32()
		p.skip(7 * 4)
		var paperdoll := []
		for s in 26:
			paperdoll.append(p.i32())
		c["paperdoll"] = paperdoll
		c["hair_style"] = p.i32()
		c["hair_color"] = p.i32()
		c["face"] = p.i32()
		c["max_hp"] = p.f64()
		c["max_mp"] = p.f64()
		c["delete_seconds"] = p.i32()
		c["class_id"] = p.i32()
		c["last_used"] = p.i32() != 0
		p.u8()    # enchant effect
		p.skip(4 * 6)  # augmentation, transformation, pet id/level/food/food level
		p.skip(8 * 2)  # pet hp, mp
		c["vitality"] = p.i32()   # 0..20000 (the VP bar)
		character_list.append(c)
	characters.emit(character_list)


func _send(body: PackedByteArray) -> void:
	if _crypt:
		body = _xor(body, true)
	var head := PackedByteArray([0, 0])
	head.encode_u16(0, body.size() + 2)
	# Refused (the network went away): failed at the next poll, not in the
	# middle of whatever was sending.
	if _tcp.put_data(head + body) != OK and _connected:
		_send_error = true


## The same chain both ways (cipher byte i = plain ^ key ^ cipher byte
## i-1), each direction with its own key whose word at 8 advances by the
## packet's size.
func _xor(data: PackedByteArray, outgoing: bool) -> PackedByteArray:
	var key := _out_key if outgoing else _in_key
	var prev := 0
	for i in data.size():
		var b := data[i]
		if outgoing:
			prev = b ^ key[i & 15] ^ prev
			data[i] = prev
		else:
			data[i] = b ^ key[i & 15] ^ prev
			prev = b
	key.encode_u32(8, (key.decode_u32(8) + data.size()) & 0xFFFFFFFF)
	if outgoing:
		_out_key = key
	else:
		_in_key = key
	return data


## A mount's npc id as UserInfo / CharInfo / Ride send it (template id +
## 1000000; UserInfo sends 0 and CharInfo 1000000 when on foot) -> 0 none.
static func _mount_npc(v: int) -> int:
	return v - 1000000 if v > 1000000 else 0
