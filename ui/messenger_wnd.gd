extends "res://ui/social/social_wnd.gd"
##
## Messenger (docs_ul_social_spec.md 1): the desktop's MessengerWnd
## (Ultralight window 100, MessengerBoard.java) in the retail look.
##
## Modes: home (tabs Chats: clan / party / custom groups / recent DMs;
## Online: online players and the name search), chat (a DM or a group:
## bubbles, pictures, Send / GIF), members (a custom group's settings:
## lead / kick / allow invites / leave or delete), gif (KLIPY results),
## view (one picture full size).
##
## Server: _bbsmsg;<action>;<base64 args>; replies are window.l2msg(...)
## evals on window 100 and l2notify({"msg":N}) on window 10 (the badge).
## The server delivers live only while it thinks the window is open on that
## peer: open on show / back / resume, close on hide / app pause.

const ROW := 24.0
const LIST_Y := 62.0
const MAX_BODY := 900

var mode := "home"
var me_name := ""
var img_base := ""
var gif_on := false
var groups: Array = []                 # {key, name, owner, allowInvite, unread}
var clan := ""
var party := false
var clan_unread := 0
var party_unread := 0
var convos: Array = []                 # {id, name, unread, last, online}
var online: Array = []                 # {id, name}
var avatars := {}                      # "charId" -> ava
var badge := 0                         # l2notify msg: the server's unread count
var peer := {}                         # the open chat: {kind "dm"/"group", ...}
var msgs: Array = []
var search_q := ""
var search_rows: Array = []
var gif_q := ""
var gif_rows: Array = []
var members: Array = []
var view_url := ""
var _got_state := false
var _open_ms := 0
var _paused_open := false
var _layout: Array = []
var _layout_w := 0.0
var _layout_h := 0.0
var _dirty := true
var _stick := true
var _test := ""
var _test_step := 0


func _init() -> void:
	key = "messenger"
	title = "Messenger"
	W = 400.0
	H = 450.0
	ul_ids = [100, 10]
	menu_label = "Messenger"
	mini_slot = 0
	_test = arg("msn-test")


# ------------------------------------------------------------- lifecycle

func open_from_menu() -> void:
	var was := open and not mini
	show_window()
	if not was:
		mode = "home"
		peer = {}
		scroll = 0.0
		_got_state = false
		_send_open()


func _send_open() -> void:
	_open_ms = Time.get_ticks_msec()
	send("_bbsmsg;open")


func close() -> void:
	if open and not mini:
		send("_bbsmsg;close")
	super.close()
	mode = "home"
	peer = {}


func app_paused() -> void:
	_paused_open = open and not mini
	if _paused_open:
		send("_bbsmsg;close")


func app_resumed() -> void:
	if not _paused_open or not open:
		return
	_paused_open = false
	if mode == "chat" and not peer.is_empty():
		_reopen_peer()
	else:
		_send_open()


func _reopen_peer() -> void:
	if str(peer.get("kind", "")) == "dm":
		send("_bbsmsg;conv;" + b64(str(peer["name"])))
	else:
		send("_bbsmsg;gconv;" + str(peer["key"]))


func set_badge(n: int) -> void:
	badge = n
	menu_label = "Messenger" if n <= 0 else "Messenger (%d)" % n
	if n <= 0 and mini:
		dismiss_mini()
	elif n > 0 and not open:
		notify_mini("Messenger (%d)" % n)
	if mini:
		mini_text = "Messenger (%d)" % maxi(n, 1)


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_MESSENGER":
			open_from_menu()
			if plates != null:
				plates.raise("rw:" + key)
			return true
		"L2CR_CLOSE_MESSENGER":
			if open and not mini:
				close()
			return true
		"L2CR_MSG_NOTICE":
			if not open or mini:
				notify_mini("New message" if badge <= 0 else "Messenger (%d)" % badge)
			return true
	return false


# ---------------------------------------------------------------- server

func social_call(name: String, arg_v: Variant) -> void:
	if name != "l2msg" or not (arg_v is Dictionary):
		return
	var d: Dictionary = arg_v
	match str(d.get("part", "")):
		"state":
			_got_state = true
			me_name = js(d.get("me"))
			img_base = js(d.get("imgBase"))
			gif_on = jb(d.get("gifOn"))
			groups = ja(d.get("groups")).duplicate(true)
			clan = js(d.get("clan"))
			party = jb(d.get("party"))
			convos = ja(d.get("convos")).duplicate(true)
			online = ja(d.get("online")).duplicate(true)
			avatars = jd(d.get("avatars")).duplicate()
			print("[social] messenger state me=%s convos=%d online=%d groups=%d" % [me_name, convos.size(), online.size(), groups.size()])
			test_shot()
			_test_tick()
		"conv":
			var id := ji(d.get("id"))
			if mode != "chat" or str(peer.get("kind", "")) != "dm" or (ji(peer.get("id")) != 0 and ji(peer.get("id")) != id):
				return
			if jb(d.get("reset")):
				peer = {"kind": "dm", "id": id, "name": js(d.get("peer")), "ava": js(d.get("ava")),
					"online": jb(d.get("online"))}
				msgs = []
				_stick = true
			for m in ja(d.get("msgs")):
				msgs.append(m)
			for c in convos:
				if ji(c.get("id")) == id:
					c["unread"] = 0
			_dirty = true
			_test_tick()
		"msg":
			var id := ji(d.get("id"))
			var nm := js(d.get("peer"))
			if mode == "chat" and str(peer.get("kind", "")) == "dm" and (ji(peer.get("id")) == id or str(peer.get("name", "")).to_lower() == nm.to_lower()):
				msgs.append({"me": jb(d.get("mine")), "body": js(d.get("body")), "imgs": ja(d.get("imgs")), "ts": d.get("ts", 0)})
				_dirty = true
				_bump_convo(id, nm, 0, true)
			elif not jb(d.get("mine")):
				_bump_convo(id, nm, 1, true)
			else:
				_bump_convo(id, nm, 0, false)
		"notify":
			print("[social] messenger notify from %s" % js(d.get("from")))
			_bump_convo(ji(d.get("id")), js(d.get("from")), 1, true)
		"search":
			search_rows = ja(d.get("rows")).duplicate(true)
		"gif":
			gif_rows = ja(d.get("rows")).duplicate(true)
		"gifup":
			for r in gif_rows:
				if js(r.get("k")) == js(d.get("k")):
					r["sheet"] = js(d.get("sheet"))
		"gconv":
			var k := js(d.get("key"))
			if mode != "chat" or str(peer.get("kind", "")) != "group" or str(peer.get("key", "")) != k:
				return
			if jb(d.get("reset")):
				peer = {"kind": "group", "key": k, "name": js(d.get("name")), "owner": jb(d.get("owner")),
					"leader": jb(d.get("leader")), "allowInvite": jb(d.get("allowInvite")),
					"canInvite": jb(d.get("canInvite")), "members": ji(d.get("members"))}
				msgs = []
				_stick = true
				if k == "clan":
					clan_unread = 0
				elif k == "party":
					party_unread = 0
				for g in groups:
					if js(g.get("key")) == k:
						g["unread"] = 0
			for m in ja(d.get("msgs")):
				msgs.append(m)
			_dirty = true
		"gmsg":
			var k := js(d.get("key"))
			if mode == "chat" and str(peer.get("kind", "")) == "group" and str(peer.get("key", "")) == k:
				msgs.append({"mine": jb(d.get("mine")), "a": js(d.get("a")), "body": js(d.get("body")),
					"imgs": ja(d.get("imgs")), "ts": d.get("ts", 0)})
				_dirty = true
			elif not jb(d.get("mine")):
				_bump_group(k, js(d.get("name")))
		"gnotify":
			_bump_group(js(d.get("key")), js(d.get("name")))
		"gdel":
			var k := js(d.get("key"))
			groups = groups.filter(func(g) -> bool: return js(g.get("key")) != k)
			if str(peer.get("key", "")) == k:
				_leave_chat()
				toast("You were removed from the group." if jb(d.get("kicked")) else "This group was deleted.", false)
		"gmembers":
			if str(peer.get("key", "")) == js(d.get("key")):
				members = ja(d.get("rows")).duplicate(true)
		"info":
			toast(js(d.get("msg")), true)
		"error":
			toast(js(d.get("msg")), false)
		"online":
			var id := ji(d.get("id"))
			var on := jb(d.get("on"))
			online = online.filter(func(o) -> bool: return ji(o.get("id")) != id)
			if on:
				online.append({"id": id, "name": js(d.get("name"))})
			for c in convos:
				if ji(c.get("id")) == id:
					c["online"] = on
			if ji(peer.get("id")) == id:
				peer["online"] = on
		"dock":
			clan = js(d.get("clan"))
			party = jb(d.get("party"))
			if str(peer.get("key", "")) == "party" and not party:
				_leave_chat()
				toast("You are no longer in a party.", false)
			elif str(peer.get("key", "")) == "clan" and clan == "":
				_leave_chat()
				toast("You are no longer in a clan.", false)


func _bump_convo(id: int, nm: String, add: int, to_top: bool) -> void:
	var row := {}
	for c in convos:
		if (id != 0 and ji(c.get("id")) == id) or str(c.get("name", "")).to_lower() == nm.to_lower():
			row = c
			break
	if row.is_empty():
		row = {"id": id, "name": nm, "unread": 0, "last": now_ms(), "online": true}
	else:
		convos.erase(row)
	row["unread"] = ji(row.get("unread")) + add
	row["last"] = now_ms()
	if to_top:
		convos.push_front(row)
	else:
		convos.push_front(row)


func _bump_group(k: String, nm: String) -> void:
	if k == "clan":
		clan_unread += 1
	elif k == "party":
		party_unread += 1
	else:
		for g in groups:
			if js(g.get("key")) == k:
				g["unread"] = ji(g.get("unread")) + 1
				return
		groups.append({"key": k, "name": nm if nm != "" else "Group", "unread": 1})


func _leave_chat() -> void:
	mode = "home"
	peer = {}
	msgs = []
	members = []
	scroll = 0.0


# ------------------------------------------------------------------- test

## --msn-test=dm:<name>[:<text>]: open a DM with <name> after the first
## state, and send <text> once its history is in. --msn-test=online:
## the Online tab. --msn-test=search:<q>.
func _test_tick() -> void:
	if _test == "" or _test_step > 2:
		return
	var p := _test.split(":")
	match p[0]:
		"dm":
			if _test_step == 0 and _got_state:
				_test_step = 1
				_open_dm(0, p[1])
			elif _test_step == 1 and mode == "chat" and p.size() > 2:
				_test_step = 3
				var t := p[2]
				world.get_tree().create_timer(1.0).timeout.connect(func() -> void: _send_body(t))
		"online":
			_test_step = 3
			tab = 1
		"search":
			_test_step = 3
			tab = 1
			search_q = p[1]
			send("_bbsmsg;search;" + b64(p[1]))


# ------------------------------------------------------------------ taps

func _open_dm(id: int, nm: String) -> void:
	mode = "chat"
	peer = {"kind": "dm", "id": id, "name": nm, "ava": str(avatars.get(str(id), "")), "online": false}
	for o in online:
		if ji(o.get("id")) == id:
			peer["online"] = true
	msgs = []
	members = []
	_dirty = true
	scroll = 0.0
	send("_bbsmsg;conv;" + b64(nm))


func _open_group(k: String, nm: String) -> void:
	mode = "chat"
	peer = {"kind": "group", "key": k, "name": nm, "members": 0}
	msgs = []
	members = []
	_dirty = true
	scroll = 0.0
	send("_bbsmsg;gconv;" + k)


func _send_body(t: String) -> void:
	var body := clip16(emoji_to_codes(t.replace("\n", " ").strip_edges()), MAX_BODY)
	if body == "" or peer.is_empty():
		return
	_stick = true
	if str(peer.get("kind", "")) == "dm":
		send("_bbsmsg;send;%s;%s" % [b64(str(peer["name"])), b64(body)])
	else:
		send("_bbsmsg;gsend;%s;%s" % [str(peer["key"]), b64(body)])


func on_act(a: Dictionary) -> Dictionary:
	var id := str(a.get("id", ""))
	match id:
		"tab":
			pass
		"row_clan":
			if clan == "":
				toast("You are not a member of a clan.", false)
			else:
				_open_group("clan", clan)
		"row_party":
			if not party:
				toast("You are not a member of a party.", false)
			else:
				_open_group("party", "Party")
		"row_group":
			_open_group(str(a["k"]), str(a["n"]))
		"row_dm":
			_open_dm(int(a["i"]), str(a["n"]))
		"new_group":
			return ask_text("gcreate", "New chat group - Group name...", "", 30)
		"find":
			tab = 1
			return ask_text("search", "Find player...", search_q, 16)
		"clear_search":
			search_q = ""
			search_rows = []
		"refresh":
			_send_open()
		"back":
			if mode == "members" or mode == "gif":
				mode = "chat"
			elif mode == "view":
				mode = "chat"
			else:
				_leave_chat()
				_send_open()
		"write":
			return ask_text("msg", "Message %s" % str(peer.get("name", "")), "", MAX_BODY)
		"gif":
			mode = "gif"
			return ask_text("gif", "Search KLIPY GIFs...", gif_q, 60)
		"gif_search":
			return ask_text("gif", "Search KLIPY GIFs...", gif_q, 60)
		"gif_pick":
			var u := str(a["u"])
			if str(peer.get("kind", "")) == "dm":
				send("_bbsmsg;gifsend;%s;%s" % [b64(str(peer["name"])), b64(u)])
			else:
				send("_bbsmsg;ggifsend;%s;%s" % [str(peer["key"]), b64(u)])
			mode = "chat"
			_stick = true
		"img":
			view_url = str(a["u"])
			mode = "view"
		"viewer_close":
			mode = "chat"
		"invite":
			return ask_text("invite", "Invite a player - Character name...", "", 16)
		"settings":
			mode = "members"
			members = []
			scroll = 0.0
			send("_bbsmsg;gmembers;" + str(peer["key"]))
		"m_lead":
			return {"confirm": ["Make %s a leader of %s?" % [a["n"], peer.get("name", "")], {"do": "lead", "n": a["n"]}]}
		"m_kick":
			return {"confirm": ["Kick %s?" % a["n"], {"do": "kick", "n": a["n"], "purge": 0}]}
		"m_purge":
			return {"confirm": ["Kick %s and delete all their messages?" % a["n"], {"do": "kick", "n": a["n"], "purge": 1}]}
		"m_allow":
			peer["allowInvite"] = not jb(peer.get("allowInvite"))
			send("_bbsmsg;gallow;%s;%d" % [str(peer["key"]), 1 if peer["allowInvite"] else 0])
		"m_leave":
			var nm := str(peer.get("name", ""))
			if jb(peer.get("owner")):
				return {"confirm": ["Delete %s? The group and its entire message history will be deleted for every member. This cannot be undone." % nm, {"do": "leave"}]}
			return {"confirm": ["Leave %s? You will no longer see this group or its messages. You can only rejoin if someone invites you again." % nm, {"do": "leave"}]}
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary) or peer.is_empty():
		return
	var k := str(peer.get("key", ""))
	match str(data.get("do", "")):
		"lead":
			send("_bbsmsg;glead;%s;%s" % [k, b64(str(data["n"]))])
		"kick":
			send("_bbsmsg;gkick;%s;%s;%d" % [k, b64(str(data["n"])), int(data["purge"])])
		"leave":
			send("_bbsmsg;gleave;" + k)


func on_text(field: String, text: String) -> void:
	match field:
		"msg":
			_send_body(text)
		"gcreate":
			if text.length() < 2:
				toast("Group name is too short.", false)
				return
			mode = "chat"
			peer = {"kind": "group", "key": "", "name": text}
			msgs = []
			send("_bbsmsg;gcreate;" + b64(text.left(30)))
		"search":
			search_q = text
			search_rows = []
			if text.length() >= 2:
				send("_bbsmsg;search;" + b64(text))
		"gif":
			gif_q = text
			gif_rows = []
			if text != "":
				send("_bbsmsg;gif;" + b64(text.left(60)))
		"invite":
			if text != "":
				send("_bbsmsg;ginvite;%s;%s" % [str(peer["key"]), b64(text)])


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	match mode:
		"home":
			return Rect2(10, LIST_Y + 4, W - 20, H - LIST_Y - 50)
		"chat", "members", "gif":
			return Rect2(10, 66, W - 20, H - 66 - 46)
	return Rect2()


func draw_body(_o2: Vector2) -> void:
	if open and not _got_state and Time.get_ticks_msec() - _open_ms > 4000:
		_send_open()
	# A gcreate's state carries the new group: open it.
	if mode == "chat" and str(peer.get("kind", "")) == "group" and str(peer.get("key", "")) == "":
		for g in groups:
			if js(g.get("name")) == str(peer.get("name", "")) and jb(g.get("owner")):
				_open_group(js(g.get("key")), js(g.get("name")))
				break
	match mode:
		"home":
			_draw_home()
		"chat":
			_draw_chat()
		"members":
			_draw_members()
		"gif":
			_draw_gif()
		"view":
			_draw_chat()
			draw_viewer(view_url)
	var th := draw_toast(14, H - 70, W - 28)
	if th > 0.0:
		pass


func _draw_home() -> void:
	tabs(12, 34, ["Chats", "Online (%d)" % online.size()], 110)
	tab_page(8, 57, W - 16, H - 57 - 44)
	var y0 := LIST_Y + 4
	var y1 := H - 50
	var rows: Array = []
	if tab == 0:
		rows.append({"t": "clan"})
		rows.append({"t": "party"})
		for g in groups:
			rows.append({"t": "group", "g": g})
		rows.append({"t": "newgroup"})
		if not convos.is_empty():
			rows.append({"t": "head", "s": "Recent"})
		for c in convos:
			rows.append({"t": "dm", "id": ji(c.get("id")), "name": js(c.get("name")), "unread": ji(c.get("unread")), "online": jb(c.get("online")), "last": c.get("last", 0)})
		var listed := {}
		for c in convos:
			listed[ji(c.get("id"))] = true
		var others: Array = online.filter(func(o) -> bool: return not listed.has(ji(o.get("id"))))
		if not others.is_empty():
			rows.append({"t": "head", "s": "Online"})
		for o in others:
			rows.append({"t": "dm", "id": ji(o.get("id")), "name": js(o.get("name")), "unread": 0, "online": true, "last": 0})
	else:
		rows.append({"t": "search"})
		if search_q != "":
			for r in search_rows:
				rows.append({"t": "dm", "id": ji(r.get("id")), "name": js(r.get("name")), "unread": 0, "online": jb(r.get("online")), "last": 0})
			if search_rows.is_empty():
				rows.append({"t": "empty", "s": "No matches." if search_q.length() >= 2 else "Type at least 2 letters."})
		else:
			for o in online:
				rows.append({"t": "dm", "id": ji(o.get("id")), "name": js(o.get("name")), "unread": 0, "online": true, "last": 0})
			if online.is_empty():
				rows.append({"t": "empty", "s": "Nobody else online yet." if _got_state else "Loading..."})
	scroll_max = maxf(rows.size() * ROW - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in rows.size():
		var y := y0 + i * ROW - scroll
		if not visible_row(y, y0, y1, ROW):
			continue
		_draw_home_row(rows[i], y)
	button(14, H - 38, 110, 26, "New group", "new_group")
	button(W * 0.5 - 55, H - 38, 110, 26, "Find", "find")
	button(W - 124, H - 38, 110, 26, "Refresh", "refresh")


func _draw_home_row(r: Dictionary, y: float) -> void:
	var x := 16.0
	var w := W - 32.0
	match str(r["t"]):
		"clan":
			var on := clan != ""
			_tile("C", Color8(122, 92, 46) if on else Color8(70, 70, 70), x, y + 3)
			label(x + 26, y + 5, ("Clan - " + clan) if on else "Clan", TEXT if on else OFF)
			if clan_unread > 0:
				label_r(x + w - 4, y + 5, str(clan_unread), YELLOW)
			_hit(at(x, y, w, ROW), "row_clan")
		"party":
			_tile("P", Color8(46, 93, 122) if party else Color8(70, 70, 70), x, y + 3)
			label(x + 26, y + 5, "Party", TEXT if party else OFF)
			if party_unread > 0:
				label_r(x + w - 4, y + 5, str(party_unread), YELLOW)
			_hit(at(x, y, w, ROW), "row_party")
		"group":
			var g: Dictionary = r["g"]
			_tile("#", Color8(75, 63, 143), x, y + 3)
			label(x + 26, y + 5, fit("#" + js(g.get("name")), w - 70), TEXT)
			if ji(g.get("unread")) > 0:
				label_r(x + w - 4, y + 5, str(ji(g.get("unread"))), YELLOW)
			_hit(at(x, y, w, ROW), "row_group", {"k": js(g.get("key")), "n": js(g.get("name"))})
		"newgroup":
			label(x + 26, y + 5, "+ New group", LINK)
			_hit(at(x, y, w, ROW), "new_group")
		"head":
			header(x - 4, y + 2, w + 8)
			label(x + 4, y + 5, str(r["s"]), GOLD)
		"search":
			var f := at(x, y + 1, w - 60, 21)
			hw.split9(CT + "GroupBox_DF_Text", f, [2, 6, 8], [2, 6, 8])
			label(x + 5, y + 5, search_q if search_q != "" else "Find player...", TEXT if search_q != "" else DIM)
			_hit(f, "find")
			if search_q != "":
				button(x + w - 54, y + 1, 54, 21, "Clear", "clear_search")
		"empty":
			label_c(W * 0.5, y + 5, str(r["s"]), DIM)
		"dm":
			var nm := str(r["name"])
			avatar(str(avatars.get(str(r["id"]), "")), nm, img_base, x, y + 3, 18)
			label(x + 26, y + 5, fit(nm, w - 110), TEXT if r["online"] else GREY)
			var dot := GREEN if r["online"] else Color8(90, 90, 90)
			hw.ci.draw_circle(at(x + w - 8, y + 12, 0, 0).position, 3.5 * hw.u, dot)
			if int(r["unread"]) > 0:
				label_r(x + w - 18, y + 5, str(r["unread"]), YELLOW)
			elif float(r["last"]) > 0:
				label_r(x + w - 18, y + 5, ago(float(r["last"])), DIM)
			_hit(at(x, y, w, ROW), "row_dm", {"i": int(r["id"]), "n": nm})


func _tile(ch: String, c: Color, x: float, y: float) -> void:
	hw.ci.draw_rect(at(x, y, 18, 18), c, true)
	hw.ci.draw_rect(at(x, y, 18, 18), Color(0, 0, 0, 0.5), false, 1.0)
	label_c(x + 9, y + 2, ch, Color.WHITE)


func _chat_header() -> void:
	button(12, 34, 30, 24, "<", "back")
	var group := str(peer.get("kind", "")) == "group"
	var k := str(peer.get("key", ""))
	if group:
		_tile("#" if k.begins_with("g") else k.left(1).to_upper(), Color8(75, 63, 143), 48, 37)
	else:
		avatar(str(peer.get("ava", "")), str(peer.get("name", "")), img_base, 48, 37, 18)
	var nm := "Clan" if k == "clan" else str(peer.get("name", ""))
	label(72, 34, fit(nm, W - 200), NAME_GOLD)
	var sub := ""
	if group:
		sub = "%d members" % ji(peer.get("members")) if ji(peer.get("members")) > 0 else ""
	else:
		sub = "online" if jb(peer.get("online")) else "offline"
	label(72, 47, sub, GREEN if sub == "online" else DIM)
	var bx := W - 14.0
	if group and k.begins_with("g") and k.length() > 1:
		bx -= 34
		button(bx, 34, 34, 24, "...", "settings")
	if group and jb(peer.get("canInvite")):
		bx -= 60
		button(bx, 34, 58, 24, "Invite", "invite")


func _draw_chat() -> void:
	_chat_header()
	var a := scroll_area()
	box(a.position.x, a.position.y - 2, a.size.x, a.size.y + 4)
	var y0 := a.position.y + 2
	var y1 := a.end.y - 2
	var bw := a.size.x - 70
	if _dirty or _layout_w != bw:
		_relayout(bw)
	var view_h := y1 - y0
	scroll_max = maxf(_layout_h - view_h, 0.0)
	if _stick:
		scroll = scroll_max
		_stick = false
	scroll = clampf(scroll, 0.0, scroll_max)
	if msgs.is_empty():
		label_c(W * 0.5, y0 + 40, "No messages yet. Say hello." if peer.has("id") or peer.has("members") else "Loading...", DIM)
	var base_y := y0 - scroll
	for it in _layout:
		var y: float = base_y + float(it["y"])
		var h: float = it["h"]
		if y + h < y0 or y > y1:
			continue
		var mine: bool = it["mine"]
		var x: float = (a.end.x - 8 - float(it["w"])) if mine else (a.position.x + 8)
		match str(it["t"]):
			"bg":
				var top := maxf(y, y0)
				var bot := minf(y + h, y1)
				hw.ci.draw_rect(at(x, top, it["w"], bot - top), Color8(70, 56, 30, 200) if mine else Color8(30, 30, 34, 220), true)
			"author":
				if visible_row(y, y0, y1, 14):
					label(x + 4, y, str(it["s"]), tile_colour(str(it["s"])).lightened(0.45))
			"line":
				if visible_row(y, y0, y1, 14):
					label(x + 4, y, str(it["s"]), MINE if mine else TEXT)
			"time":
				if visible_row(y, y0, y1, 12):
					label(x + 4, y - 1, str(it["s"]), DIM)
			"img":
				var url: String = it["u"]
				web_img(url, x + 4 + float(it["dx"]), y, 96, 96, y0, y1, "img", {"u": url})
	# Composer.
	var cy := H - 40.0
	var f := at(14, cy, W - 28 - 70 - (44 if gif_on else 0), 26)
	hw.split9(CT + "GroupBox_DF_Text", f, [2, 6, 8], [2, 6, 8])
	label(20, cy + 6, "Write a message...", DIM)
	_hit(f, "write")
	if gif_on:
		button(W - 14 - 70 - 42, cy, 40, 26, "GIF", "gif")
	button(W - 14 - 66, cy, 66, 26, "Send", "write")


func _relayout(bw: float) -> void:
	_layout = []
	_layout_w = bw
	_dirty = false
	var y := 0.0
	var group := str(peer.get("kind", "")) == "group"
	for m in msgs:
		var mine := jb(m.get("me")) or jb(m.get("mine"))
		var lines := wrap_hard(js(m.get("body")), bw - 8)
		if js(m.get("body")) == "":
			lines = PackedStringArray()
		var imgs: Array = ja(m.get("imgs"))
		var widest := 60.0
		for l in lines:
			widest = maxf(widest, text_w(l) + 10)
		if not imgs.is_empty():
			widest = maxf(widest, minf(imgs.size(), 2) * 100.0 + 8)
		var author := js(m.get("a")) if group and not mine else ""
		if author != "":
			widest = maxf(widest, text_w(author) + 10)
		widest = minf(widest, bw)
		var top := y
		y += 3
		var items: Array = []
		if author != "":
			items.append({"t": "author", "y": y, "h": 14.0, "s": author})
			y += 14
		for l in lines:
			items.append({"t": "line", "y": y, "h": 14.0, "s": l})
			y += 14
		for i in imgs.size():
			if i % 2 == 0 and i > 0:
				y += 100
			items.append({"t": "img", "y": y + 2, "h": 96.0, "u": img_base + str(imgs[i]), "dx": (i % 2) * 100.0})
		if not imgs.is_empty():
			y += 100
		items.append({"t": "time", "y": y, "h": 12.0, "s": hhmm(float(m.get("ts", 0)))})
		y += 13
		_layout.append({"t": "bg", "y": top, "h": y - top, "w": widest, "mine": mine})
		for it in items:
			it["w"] = widest
			it["mine"] = mine
			_layout.append(it)
		y += 5
	_layout_h = y


func _draw_members() -> void:
	button(12, 34, 30, 24, "<", "back")
	label(50, 38, fit(str(peer.get("name", "")), W - 70), NAME_GOLD)
	var a := scroll_area()
	box(a.position.x, a.position.y - 2, a.size.x, a.size.y + 4)
	var y0 := a.position.y + 2
	var y1 := a.end.y - 2
	var i_lead := jb(peer.get("leader"))
	if members.is_empty():
		label_c(W * 0.5, y0 + 20, "Loading members...", DIM)
	scroll_max = maxf(members.size() * ROW - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in members.size():
		var m: Dictionary = members[i]
		var y := y0 + i * ROW - scroll
		if not visible_row(y, y0, y1, ROW):
			continue
		var nm := js(m.get("name"))
		hw.ci.draw_circle(at(20, y + 12, 0, 0).position, 3.5 * hw.u, GREEN if jb(m.get("online")) else Color8(90, 90, 90))
		label(30, y + 5, fit(nm, 150), TEXT)
		var tag := "owner" if jb(m.get("owner")) else ("leader" if jb(m.get("leader")) else "")
		if tag != "":
			label(185, y + 5, tag, GOLD)
		var me_row := nm.to_lower() == me_name.to_lower()
		var bx := W - 18.0
		if i_lead and not jb(m.get("owner")) and not me_row:
			bx -= 44
			button(bx, y + 2, 42, 20, "Kick", "m_kick", true, {"n": nm})
			bx -= 44
			button(bx, y + 2, 42, 20, "Purge", "m_purge", true, {"n": nm})
		if i_lead and not jb(m.get("leader")) and not me_row:
			bx -= 44
			button(bx, y + 2, 42, 20, "Lead", "m_lead", true, {"n": nm})
	var by := H - 40.0
	if jb(peer.get("owner")):
		checkbox(16, by + 6, jb(peer.get("allowInvite")), "Members can invite", "m_allow")
		button(W - 130, by, 116, 26, "Delete group", "m_leave")
	else:
		button(W - 130, by, 116, 26, "Leave group", "m_leave")


func _draw_gif() -> void:
	button(12, 34, 30, 24, "<", "back")
	label(50, 38, fit("GIFs: " + gif_q if gif_q != "" else "Search KLIPY GIFs...", W - 150), GOLD)
	button(W - 94, 34, 80, 24, "Search", "gif_search")
	var a := scroll_area()
	box(a.position.x, a.position.y - 2, a.size.x, a.size.y + 4)
	var y0 := a.position.y + 2
	var y1 := a.end.y - 2
	if gif_rows.is_empty():
		label_c(W * 0.5, y0 + 30, "Type to search." if gif_q == "" else "No results.", DIM)
	var cw := (a.size.x - 16) / 3.0
	var rows := ceili(gif_rows.size() / 3.0)
	scroll_max = maxf(rows * (cw * 0.75 + 6) - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in gif_rows.size():
		var r: Dictionary = gif_rows[i]
		var x := a.position.x + 6 + (i % 3) * (cw + 2)
		var y := y0 + 4 + (i / 3) * (cw * 0.75 + 6) - scroll
		var sheet := js(r.get("sheet"))
		var url := img_base + sheet if sheet != "" else js(r.get("p"))
		web_img(url, x, y, cw - 4, cw * 0.75, y0, y1, "gif_pick", {"u": js(r.get("u"))})
	button(W - 100, H - 40, 86, 26, "Cancel", "back")
