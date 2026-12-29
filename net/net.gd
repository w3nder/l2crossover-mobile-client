extends Node
##
## Autoload "Net": owns the login and game connections across scene
## changes (the game connection has to outlive the login screen), polls
## them every frame, and remembers the last server address and account.
##
## login.gd drives it: login() -> servers -> choose_server() -> characters
## -> create_character() / select(). The server's CharSelected becomes
## world_args (name, position, hour, "online"), which main.gd merges into
## its command-line arguments; main.gd then calls enter_world(), listens to
## world_event and reports the player's moves with send_move/send_position.

signal status(text: String)
signal failed(text: String)
signal servers(list: Array)
signal characters(list: Array)
signal create_failed(text: String)
signal selected(info: Dictionary)
signal world_event(kind: String, data: Dictionary)

const LoginClient := preload("res://net/login_client.gd")
const GameClient := preload("res://net/game_client.gd")
const SETTINGS := "user://login.cfg"
const LOGIN_PORT := 39106
## A phone plays on the live main server; the desktop defaults to the local
## main server (source_code/start_servers.ps1) for tests (editable on the
## login screen). A phone's saved LAN test address now means the live one.
const LIVE_HOST := "142.132.139.17"
const LOCAL_HOST := "127.0.0.1"
const OLD_LAN_HOST := "192.168.1.101"

var host := ""
var account := ""
var server: Dictionary = {}
var character: Dictionary = {}
var world_args := {}
## Set by the Live Stream window while the phone is live (game_client then
## waits longer before calling the connection lost).
var streaming := false
## The last CharSelectionInfo, for the character screen (the lobby) which
## loads after the list has already arrived.
var char_list: Array = []
## One-shot test arguments from user://test_args.txt (one per line), read
## and deleted at start-up. Android's launcher drops intent extras, and a
## debug build's files can be written with adb run-as:
##   adb shell run-as com.l2crossover.crossover sh -c "echo --quality=1 > files/test_args.txt"
var test_args: PackedStringArray = PackedStringArray()

var _login: RefCounted = null
var _game: RefCounted = null


func _ready() -> void:
	const TEST_ARGS := "user://test_args.txt"
	if FileAccess.file_exists(TEST_ARGS):
		for line in FileAccess.get_file_as_string(TEST_ARGS).split("
", false):
			if line.strip_edges().begins_with("--"):
				test_args.append(line.strip_edges())
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_ARGS))
		print("[net] test args: %s" % " ".join(test_args))
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS) == OK:
		host = str(cfg.get_value("login", "host", ""))
		account = str(cfg.get_value("login", "account", ""))
	if host == OLD_LAN_HOST:
		host = LIVE_HOST
	# Players can't pick the server any more: phones and the browser always play
	# on the live server, whatever an older build saved.
	if OS.has_feature("mobile") or OS.has_feature("web"):
		host = LIVE_HOST
	if host == "":
		host = LIVE_HOST if (OS.has_feature("mobile") or OS.has_feature("web")) else LOCAL_HOST


func _process(_delta: float) -> void:
	if _login != null:
		_login.poll()
	if _game != null:
		_game.streaming = streaming
		_game.poll()


func login(address: String, user: String, password: String) -> void:
	disconnect_all()
	host = address.strip_edges()
	account = user.strip_edges().to_lower()
	var cfg := ConfigFile.new()
	cfg.set_value("login", "host", host)
	cfg.set_value("login", "account", account)
	cfg.save(SETTINGS)
	_login = LoginClient.new()
	_login.failed.connect(func(m: String) -> void: failed.emit(m))
	_login.servers.connect(func(l: Array) -> void: servers.emit(l))
	_login.play_ok.connect(_on_play_ok)
	status.emit("Connecting to %s..." % host)
	_login.open(host, LOGIN_PORT, account, password)


func choose_server(s: Dictionary) -> void:
	server = s
	status.emit("Entering %s..." % server_name(int(s["id"])))
	_login.select_server(int(s["id"]))


func _on_play_ok() -> void:
	var keys := [_login.login_ok1, _login.login_ok2, _login.play_ok1, _login.play_ok2]
	_login = null
	_game = GameClient.new()
	_game.failed.connect(func(m: String) -> void: failed.emit(m))
	_game.characters.connect(func(l: Array) -> void:
		char_list = l
		characters.emit(l))
	_game.create_failed.connect(func(m: String) -> void: create_failed.emit(m))
	_game.selected.connect(_on_selected)
	_game.world_event.connect(func(k: String, d: Dictionary) -> void: world_event.emit(k, d))
	# The login server reports the address the game server registered for
	# the caller's subnet; 127.0.0.1 is only right when both run here.
	var ip := str(server["ip"])
	if ip.begins_with("127.") and host != "localhost" and not host.begins_with("127."):
		ip = host
	# The main server's ipconfig hands a LAN client its subnet ("192.168.1.0"),
	# not an address: the game server is the login host there.
	if ip.ends_with(".0"):
		ip = host
	status.emit("Connecting to the game server...")
	_game.open(ip, int(server["port"]), account, keys)


func delete_character(slot: int) -> void:
	if _game != null:
		_game.delete_character(slot)


func restore_character(slot: int) -> void:
	if _game != null:
		_game.restore_character(slot)


func create_character(name: String, race: int, female: bool, class_id: int,
		hair_style: int, hair_color: int, face: int) -> void:
	if _game != null:
		_game.create_character(name, race, female, class_id, hair_style, hair_color, face)


## Pick a character (its index in the list is the server's slot). The
## server answers with CharSelected, which carries where it stands; that
## becomes world_args (see main.gd _parse_args) and `selected` fires so the
## login screen can load the world. main.gd sends EnterWorld once its tiles
## are up (enter_world).
func select(c: Dictionary, slot: int) -> void:
	character = c
	status.emit("Entering the world as %s..." % c.get("name", ""))
	_game.select_character(slot)


func _on_selected(info: Dictionary) -> void:
	character.merge(info, true)
	var minutes := int(info.get("game_minutes", 720))
	world_args = {"name": str(info.get("name", "")), "online": "1",
		"at": "%d,%d,%d" % [info["x"], info["y"], info["z"]],
		"hour": str(fposmod(minutes / 60.0, 24.0))}
	selected.emit(info)


func online() -> bool:
	return _game != null and world_args.has("online")


func enter_world() -> void:
	if _game != null:
		_game.enter_world()


func send_move(target: Vector3, origin: Vector3) -> void:
	if _game != null:
		_game.move_to(Vector3i(target.round()), Vector3i(origin.round()))


func send_attack_request(object_id: int, origin: Vector3, shift := false) -> void:
	if _game != null:
		_game.attack_request(object_id, Vector3i(origin.round()), shift)


func send_action(object_id: int, origin: Vector3, shift := false) -> void:
	if _game != null:
		_game.action(object_id, Vector3i(origin.round()), shift)


func send_cancel_target() -> void:
	if _game != null:
		_game.cancel_target()


func send_show_board() -> void:
	if _game != null:
		_game.show_board()


func send_bypass(command: String) -> void:
	if _game != null:
		_game.bypass(command)


func send_link(path: String) -> void:
	if _game != null:
		_game.link(path)


func send_admin(command: String) -> void:
	if _game != null:
		_game.admin(command)


## An action the server leaves to the client (main.gd _do_action).
func send_client_action(kind: String, object_id: int = 0, name: String = "") -> void:
	if _game == null:
		return
	match kind:
		"trade": _game.trade_request(object_id)
		"invite": _game.party_invite(name)
		"leave": _game.party_leave()
		"oust": _game.party_oust(name)
		"recommend": _game.recommend(object_id)
		"leader": _game.party_leader(name)
		"duel": _game.duel(name, false)
		"party_duel": _game.duel(name, true)
		"surrender": _game.duel_surrender()


func send_drop_item(object_id: int, count: int, at: Vector3) -> void:
	if _game != null:
		_game.drop_item(object_id, count, Vector3i(at.round()))


func send_destroy_item(object_id: int, count: int) -> void:
	if _game != null:
		_game.destroy_item(object_id, count)


func send_crystallize_item(object_id: int, count: int) -> void:
	if _game != null:
		_game.crystallize_item(object_id, count)


func send_shortcut_reg(type: int, slot: int, id: int, level: int) -> void:
	if _game != null:
		_game.shortcut_reg(type, slot, id, level)


func send_shortcut_del(slot: int) -> void:
	if _game != null:
		_game.shortcut_del(slot)


func send_skill(skill_id: int, ctrl := false, shift := false) -> void:
	if _game != null:
		_game.use_skill(skill_id, ctrl, shift)


func send_auto_shot(item_id: int, on: bool) -> void:
	if _game != null:
		_game.auto_shot(item_id, on)


func send_acquire_info(id: int, level: int, type: int) -> void:
	if _game != null:
		_game.acquire_skill_info(id, level, type)


func send_acquire(id: int, level: int, type: int, unit := 0) -> void:
	if _game != null:
		_game.acquire_skill(id, level, type, unit)


## A packet (extended packet) of whole numbers; an extended one of a name.
func send_ints(op: int, list: Array) -> void:
	if _game != null:
		_game.ints(op, list)


func send_ex(sub: int, list: Array = []) -> void:
	if _game != null:
		_game.ex_ints(sub, list)


func send_ex_name(sub: int, name: String) -> void:
	if _game != null:
		_game.ex_name(sub, name)


func send_match_save(id: int, most: int, low: int, high: int, loot: int, title: String) -> void:
	if _game != null:
		_game.match_save(id, most, low, high, loot, title)


func send_clan(op: String, args: Array = []) -> void:
	if _game != null:
		_game.clan(op, args)


func send_party_invite_name(name: String) -> void:
	if _game != null:
		_game.party_invite(name)


func send_multisell(list_id: int, entry_id: int, amount: int) -> void:
	if _game != null:
		_game.multisell_choose(list_id, entry_id, amount)


func send_shop_buy(list_id: int, lines: Array) -> void:
	if _game != null:
		_game.shop_buy(list_id, lines)


func send_enchant_put_target(oid: int) -> void:
	if _game != null:
		_game.enchant_put_target(oid)


func send_enchant_put_support(support: int, target: int) -> void:
	if _game != null:
		_game.enchant_put_support(support, target)


func send_enchant_item(target: int, support: int) -> void:
	if _game != null:
		_game.enchant_item(target, support)


func send_enchant_cancel() -> void:
	if _game != null:
		_game.enchant_cancel()


func send_make_macro(id: int, name: String, desc: String, acronym: String, icon: int, lines: Array) -> void:
	if _game != null:
		_game.make_macro(id, name, desc, acronym, icon, lines)


func send_delete_macro(id: int) -> void:
	if _game != null:
		_game.delete_macro(id)


func send_henna(op: int, id: int) -> void:
	if _game != null:
		_game.henna(op, id)


func send_ench_skill(what: String, type: int, id: int, level: int) -> void:
	if _game == null:
		return
	if what == "info":
		_game.ench_skill_info(id, level)
	elif what == "detail":
		_game.ench_skill_detail(type, id, level)
	else:
		_game.ench_skill(type, id, level)


func send_tutorial(kind: String, value: Variant) -> void:
	if _game == null:
		return
	match kind:
		"link":
			_game.tutorial_link(str(value))
		"cmd":
			_game.tutorial_cmd(str(value))
		"mark":
			_game.tutorial_mark(int(value))
		"event":
			_game.tutorial_event(int(value))


func send_pet_use_item(oid: int) -> void:
	if _game != null:
		_game.pet_use_item(oid)


func send_pet_give(oid: int, count: int) -> void:
	if _game != null:
		_game.pet_give(oid, count)


func send_pet_take(oid: int, count: int) -> void:
	if _game != null:
		_game.pet_take(oid, count)


func send_pet_pickup(ground_oid: int) -> void:
	if _game != null:
		_game.pet_pickup(ground_oid)


func send_pet_name(name: String) -> void:
	if _game != null:
		_game.pet_name(name)


func send_friend_invite(name: String) -> void:
	if _game != null:
		_game.friend_invite(name)


func send_friend_answer(yes: bool) -> void:
	if _game != null:
		_game.friend_answer(yes)


func send_friend_list() -> void:
	if _game != null:
		_game.friend_list()


func send_friend_del(name: String) -> void:
	if _game != null:
		_game.friend_del(name)


func send_block(type: int, name := "") -> void:
	if _game != null:
		_game.block(type, name)


func send_mail_req(sub: int, id := -1) -> void:
	if _game != null:
		_game.mail_req(sub, id)


func send_mail_delete(inbox: bool, ids: Array) -> void:
	if _game != null:
		_game.mail_delete(inbox, ids)


func send_mail(to: String, cod: bool, subject: String, text: String, items: Array, amount: int) -> void:
	if _game != null:
		_game.mail_send(to, cod, subject, text, items, amount)


func send_mail_contact(add: bool, name: String) -> void:
	if _game != null:
		_game.mail_contact(add, name)


func send_craft_int(op: int, v: int) -> void:
	if _game != null:
		_game.craft_int(op, v)


func send_craft_shop_msg(text: String) -> void:
	if _game != null:
		_game.craft_shop_msg(text)


func send_craft_shop_set(entries: Array) -> void:
	if _game != null:
		_game.craft_shop_set(entries)


func send_craft_bare(op: int) -> void:
	if _game != null:
		_game.craft_bare(op)


func send_craft_shop_info(crafter: int, recipe: int) -> void:
	if _game != null:
		_game.craft_shop_info(crafter, recipe)


func send_craft_shop_make(crafter: int, recipe: int, fee: int) -> void:
	if _game != null:
		_game.craft_shop_make(crafter, recipe, fee)


func send_refine_step(sub: int, ids: Array, count := -1) -> void:
	if _game != null:
		_game.refine_step(sub, ids, count)


func send_attr_enchant(oid: int) -> void:
	if _game != null:
		_game.attr_enchant(oid)


func send_attr_remove(oid: int, element: int) -> void:
	if _game != null:
		_game.attr_remove(oid, element)


func send_store_set_sell(package: bool, lines: Array) -> void:
	if _game != null:
		_game.store_set_sell(package, lines)


func send_store_set_buy(lines: Array) -> void:
	if _game != null:
		_game.store_set_buy(lines)


func send_store_msg(kind: int, text: String) -> void:
	if _game != null:
		_game.store_msg(kind, text)


func send_store_quit(buy: bool) -> void:
	if _game != null:
		_game.store_quit(buy)


func send_store_buy(seller: int, lines: Array) -> void:
	if _game != null:
		_game.store_buy(seller, lines)


func send_store_sell(buyer: int, lines: Array) -> void:
	if _game != null:
		_game.store_sell(buyer, lines)


func send_wh_move(deposit: bool, lines: Array) -> void:
	if _game != null:
		_game.wh_move(deposit, lines)


func send_freight_list(target: int) -> void:
	if _game != null:
		_game.freight_list(target)


func send_freight_send(target: int, lines: Array) -> void:
	if _game != null:
		_game.freight_send(target, lines)


func send_shop_sell(list_id: int, lines: Array) -> void:
	if _game != null:
		_game.shop_sell(list_id, lines)


func send_shop_refund(list_id: int, idx: Array) -> void:
	if _game != null:
		_game.shop_refund(list_id, idx)


func send_shop_close() -> void:
	if _game != null:
		_game.shop_close()


func send_trade_answer(yes: int) -> void:
	if _game != null:
		_game.trade_answer(yes)


func send_trade_add(object_id: int, count: int) -> void:
	if _game != null:
		_game.trade_add(object_id, count)


func send_trade_done(ok: int) -> void:
	if _game != null:
		_game.trade_done(ok)


func send_duel_answer(party: int, response: int) -> void:
	if _game != null:
		_game.duel_answer(party, response)


func send_dlg_answer(msg_id: int, yes: int, requester: int) -> void:
	if _game != null:
		_game.dlg_answer(msg_id, yes, requester)


func send_end_scene(movie_id: int) -> void:
	if _game != null:
		_game.end_scene(movie_id)


func send_party_loot(loot: int) -> void:
	if _game != null:
		_game.party_loot(loot)


func send_party_loot_answer(yes: int) -> void:
	if _game != null:
		_game.party_loot_answer(yes)


func send_restart_point(kind: int) -> void:
	if _game != null:
		_game.restart_point(kind)


func send_party_answer(yes: int) -> void:
	if _game != null:
		_game.party_answer(yes)


func send_party_leave() -> void:
	if _game != null:
		_game.party_leave()


func send_party_oust(name: String) -> void:
	if _game != null:
		_game.party_oust(name)


func send_party_leader(name: String) -> void:
	if _game != null:
		_game.party_leader(name)


func send_dispel(object_id: int, skill: int, level: int) -> void:
	if _game != null:
		_game.dispel(object_id, skill, level)


func send_quest_list() -> void:
	if _game != null:
		_game.request_quest_list()


func send_quest_abort(quest_id: int) -> void:
	if _game != null:
		_game.quest_abort(quest_id)


func send_skill_list() -> void:
	if _game != null:
		_game.request_skill_list()


## RequestActionUse: sit / stand, attack, pick up... (ActionName ids).
func send_action_use(action_id: int, ctrl := false, shift := false) -> void:
	if _game != null:
		_game.use_action(action_id, ctrl, shift)


func send_say(text: String, type: int, target: String = "") -> void:
	if _game != null:
		_game.say(text, type, target)


func send_use_item(object_id: int, ctrl := false) -> void:
	if _game != null:
		_game.use_item(object_id, ctrl)


func send_unequip(body_mask: int) -> void:
	if _game != null:
		_game.unequip(body_mask)


func send_appearing() -> void:
	if _game != null:
		_game.appearing()


func send_restart_request() -> void:
	if _game != null:
		_game.restart_request()


func send_restart() -> void:
	if _game != null:
		_game.restart_point(0)


func send_vehicle_on(vid: int, deck: Vector3) -> void:
	if _game != null:
		_game.vehicle_on(vid, Vector3i(deck.round()))


func send_vehicle_off(vid: int, at: Vector3) -> void:
	if _game != null:
		_game.vehicle_off(vid, Vector3i(at.round()))


func send_vehicle_walk(vid: int, to: Vector3, from: Vector3) -> void:
	if _game != null:
		_game.vehicle_walk(vid, Vector3i(to.round()), Vector3i(from.round()))


func send_position(at: Vector3, heading: int) -> void:
	if _game != null:
		_game.validate_position(Vector3i(at.round()), heading)


func disconnect_all() -> void:
	if _login != null:
		_login.close()
		_login = null
	if _game != null:
		_game.close()
		_game = null


## The names the desktop client shows (ServerName-e.dat): the main server
## registers as id 2, the retail world (2026-11-11) as id 3, L2 Aether
## (2026-12-16, own game host, same login) as id 4. Any other id is the main
## server (a local test login can hand out an alternate id).
const RETAIL_SERVER_ID := 3
const AETHER_SERVER_ID := 4


static func server_name(id: int) -> String:
	if id == AETHER_SERVER_ID:
		return "Aether x20 (new)"
	return "Grind x25" if id == RETAIL_SERVER_ID else "Multiskill x10"
