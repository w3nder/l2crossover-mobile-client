extends "res://ui/economy/eco_wnd.gd"
##
## Joint Warehouse (docs_ul_economy_spec.md C, desktop view 70): a vault
## shared by an account and the characters it registers. Opened by the
## Joint Keeper (NPC 1003400, Giran) through L2CR_OPEN_JOINTWH; the window
## sends _bbsjointwh;open and every push (l2joint) is a full view:
## home (the warehouses), storage (deposit / withdraw grid, 65 per page),
## members. Transfers are immediate (no basket): tap shows, a second tap
## moves; a stack or a group asks how many.

const CATS := ["All", "Equipment", "Supplies", "Materials", "Misc"]
const COLS := 13
const ROWS := 5

var v := {}                       # the last l2joint push
var create_name := ""
var rename_text := ""
var member_name := ""
var pending := {}                 # the transfer waiting for its amount


func _init() -> void:
	key = "jointwh"
	title = "Joint Warehouse"
	W = 506.0
	H = 404.0
	ul_ids = [70]
	seq_prefix = "_bbsjointwh;"
	chat_echo = true
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("jointwh"):
		menu_label = "Joint Warehouse"


func open_from_menu() -> void:
	_open()


func on_token(token: String) -> bool:
	if token != "L2CR_OPEN_JOINTWH":
		return false
	_open()
	return true


func _open() -> void:
	var was := open
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	if not was:
		request_open("_bbsjointwh;open")
	else:
		send("_bbsjointwh;open")


## Restart closes it (op 6).
func on_ul_other(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		close()


func on_call(fn: String, arg: Variant) -> void:
	if fn != "l2joint" or not (arg is Dictionary):
		return
	got_data()
	var nv: Dictionary = arg
	var keep := str(v.get("view", "")) == str(nv.get("view", "")) and int(v.get("id", 0)) == int(nv.get("id", 0)) \
		and int(v.get("tab", 0)) == int(nv.get("tab", 0)) and int(v.get("cat", 0)) == int(nv.get("cat", 0))
	if not keep:
		scroll = 0.0
		gscroll = {}
	if str(nv.get("view", "")) == "members" and str(v.get("view", "")) != "members":
		rename_text = str(nv.get("name", ""))
		member_name = ""
	v = nv
	sel = {}


func _wid() -> int:
	return int(v.get("id", 0))


func scroll_area() -> Rect2:
	match str(v.get("view", "")):
		"home", "members":
			scroll_grid = ""
			return Rect2(10, 150 if str(v.get("view", "")) == "home" else 156, W - 20, H - 200)
		"storage":
			scroll_grid = "st"
			return grids_area(["st"])
	return Rect2()


func _slots() -> Array:
	return v.get("vault", []) if int(v.get("tab", 0)) == 1 else v.get("inv", [])


func _storage_cmd(tab_i: int, page: int, cat: int) -> String:
	return "_bbsjointwh;storage;%d;%d;%d;%d" % [_wid(), tab_i, page, cat]


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	if eco_act(a):
		return {}
	var id := str(a.get("id", ""))
	match id:
		"f_create":
			return ask_text("create", "Warehouse name (1-20 letters, digits, spaces)", create_name, 20)
		"create":
			if create_name != "":
				send("_bbsjointwh;create;" + create_name)
		"open_wh":
			send("_bbsjointwh;storage;%d" % int(a["wid"]))
		"open_first":
			# Test flows: the first warehouse of the list.
			var acc: Array = v.get("accounts", [])
			if not acc.is_empty():
				send("_bbsjointwh;storage;%d" % int(acc[0]["id"]))
		"leave_wh":
			return {"confirm": ["Leave the joint warehouse \"%s\"?" % str(a["name"]), {"do": "leave", "wid": int(a["wid"])}]}
		"home":
			send("_bbsjointwh;open")
		"members":
			send("_bbsjointwh;members;%d" % _wid())
		"storage":
			send("_bbsjointwh;storage;%d" % _wid())
		"stab":
			send(_storage_cmd(int(a["t"]), 0, int(v.get("cat", 0))))
		"cat":
			send(_storage_cmd(int(v.get("tab", 0)), 0, int(a["c"])))
		"page":
			send(_storage_cmd(int(v.get("tab", 0)), int(a["p"]), int(v.get("cat", 0))))
		"cell":
			var i := int(a["i"])
			var list := _slots()
			if i >= list.size():
				return {}
			if sel.get("g", "") == "st" and int(sel.get("i", -1)) == i:
				sel = {}
				var s: Dictionary = list[i]
				var n := int(s.get("count", 1))
				var many := n > 1 and (bool(s.get("stackable", false)) or bool(s.get("grp", false)))
				pending = {"objId": int(s["objId"]), "max": n,
					"op": "withdraw" if int(v.get("tab", 0)) == 1 else "deposit"}
				if many:
					return ask_text("amount", "%s: how many? (max %s)" % [str(s.get("name", "")), commas(n)], str(n), 18)
				_transfer(1)
			else:
				sel = {"g": "st", "i": i}
		"f_rename":
			return ask_text("rename", "New warehouse name (1-20 letters, digits, spaces)", rename_text, 20)
		"rename":
			if rename_text != "":
				send("_bbsjointwh;rename;%d;%s" % [_wid(), rename_text])
		"f_member":
			return ask_text("member", "Character name to register", member_name, 16)
		"addmember":
			if member_name != "":
				send("_bbsjointwh;addmember;%d;%s" % [_wid(), member_name])
				member_name = ""
		"remove":
			return {"confirm": ["Remove %s from \"%s\"?" % [str(a["name"]), str(v.get("name", ""))],
				{"do": "remove", "name": str(a["name"])}]}
		"disband":
			return {"confirm": ["Disband the joint warehouse \"%s\"?" % str(v.get("name", "")), {"do": "disband"}]}
		"leave_cur":
			return {"confirm": ["Leave the joint warehouse \"%s\"?" % str(v.get("name", "")), {"do": "leave", "wid": _wid()}]}
	return {}


func _transfer(n: int) -> void:
	if pending.is_empty():
		return
	send("_bbsjointwh;%s;%d;%d;%d;%d;%d;%d" % [pending["op"], _wid(), int(pending["objId"]), n,
		int(v.get("tab", 0)), int(v.get("page", 0)), int(v.get("cat", 0))])
	pending = {}


func on_text(f: String, t: String) -> void:
	match f:
		"create":
			create_name = clean(t).left(20)
		"rename":
			rename_text = clean(t).left(20)
		"member":
			member_name = clean(t).left(16)
		"amount":
			var n := parse_amount(t, 1, int(pending.get("max", 1)))
			if n > 0:
				_transfer(n)
			else:
				pending = {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary):
		return
	match str(data["do"]):
		"leave":
			send("_bbsjointwh;leave;%d" % int(data["wid"]))
		"remove":
			send("_bbsjointwh;removemember;%d;%s" % [_wid(), data["name"]])
		"disband":
			send("_bbsjointwh;disband;%d" % _wid())


# ------------------------------------------------------------------ draw

func draw_body(_o: Vector2) -> void:
	echo_chat()
	match str(v.get("view", "")):
		"home":
			_draw_home()
		"storage":
			_draw_storage()
		"members":
			_draw_members()
		_:
			label_c(W * 0.5, 180, "Loading..." if _awaiting else "Talk to the Joint Keeper in Giran.", DIM)


func _draw_home() -> void:
	var y := 38.0
	if bool(v.get("canCreate", false)):
		var hint := "Create another warehouse to share different items with different players." \
			if int(v.get("owned", 0)) > 0 else "Create a warehouse, then register other players under Members to share it."
		hint += " Each one has its own members; your characters can open all of yours."
		for l in wrap_lines(hint, W - 24):
			label(12, y, l, NOTE)
			y += 14
		field(12, y + 4, 220, create_name, "Warehouse name", "f_create")
		button(238, y + 3, 90, 24, "Create", "create", create_name != "")
		label(336, y + 8, "%d / %d owned" % [int(v.get("owned", 0)), int(v.get("maxOwned", 5))], GREY)
	else:
		label(12, y, "%d / %d owned" % [int(v.get("owned", 0)), int(v.get("maxOwned", 5))], GREY)
	box(6, 122, W - 12, H - 150)
	draw_status_line(12, H - 22, W - 24)
	header(8, 124, W - 16)
	label(16, 127, "Warehouse", TEXT)
	label(196, 127, "Role", TEXT)
	label(256, 127, "Items", TEXT)
	label(306, 127, "Members", TEXT)
	var acc: Array = v.get("accounts", [])
	var y0 := 146.0
	var y1 := H - 32.0
	var rh := 40.0
	scroll_max = maxf(acc.size() * rh - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in acc.size():
		var e: Dictionary = acc[i]
		var ry := y0 + i * rh - scroll
		if ry < y0 - 0.5 or ry + rh > y1 + 0.5:
			continue
		var own := str(e.get("role", "")) == "creator"
		label(16, ry + 4, fit(str(e.get("name", "")), 172), CAPTION)
		label(16, ry + 20, fit("by " + str(e.get("owner", "")), 172) if not own else "", DIM)
		label(196, ry + 12, "Owner" if own else "Member", GREEN if own else GOLD)
		label(256, ry + 12, commas(int(e.get("items", 0))), TEXT)
		var m := int(e.get("members", 0))
		label(306, ry + 12, "private" if m == 0 else "%d member%s" % [m, "" if m == 1 else "s"], TEXT)
		button(W - 168 if not own else W - 88, ry + 6, 76, 28, "Open", "open_wh", true, {"wid": int(e["id"])})
		if not own:
			button(W - 88, ry + 6, 76, 28, "Leave", "leave_wh", true, {"wid": int(e["id"]), "name": str(e.get("name", ""))})
		if i < acc.size() - 1:
			hw.ci.draw_rect(at(12, ry + rh - 1, W - 24, 1), Color8(70, 62, 50), true)
	if acc.is_empty():
		label_c(W * 0.5, 200, "Create your first warehouse above." if bool(v.get("canCreate", false))
			else "You don't have access to any joint warehouse.", NOTE)


func _draw_storage() -> void:
	var creator := bool(v.get("creator", false))
	button(8, 34, 92, 24, "< Accounts", "home")
	var t := str(v.get("name", ""))
	if not creator:
		t += " by " + str(v.get("owner", ""))
	label_c(W * 0.5, 39, fit(t, 200), CAPTION)
	if creator:
		button(W - 100, 34, 92, 24, "Members", "members")
	# Capacity.
	var used := int(v.get("used", 0))
	var cap := maxi(int(v.get("cap", 1000)), 1)
	hw.gauge_pct(_o, Rect2(110, 64, 200, 12), "Weight", used / float(cap))
	label(318, 63, "%s / %s slots" % [commas(used), commas(cap)], GREY)
	# Deposit / Withdraw.
	var st := int(v.get("tab", 0))
	tab = st
	for i in 2:
		var on := i == st
		var tx := UI.tex(CT + ("Tab_DF_Tab_Selected" if on else "Tab_DF_Tab_Unselected"))
		var x := 8.0 + 92.0 * i
		if tx != null:
			var p := at(x, 82, 92, 23).position
			hw.ci.draw_texture_rect_region(tx, Rect2(p, Vector2(8, 23) * hw.u), Rect2(0, 0, 8, 23))
			hw.ci.draw_texture_rect_region(tx, Rect2(p + Vector2(8, 0) * hw.u, Vector2(76, 23) * hw.u), Rect2(8, 0, 16, 23))
			hw.ci.draw_texture_rect_region(tx, Rect2(p + Vector2(84, 0) * hw.u, Vector2(8, 23) * hw.u), Rect2(24, 0, 8, 23))
		label_c(x + 46, 87, ["Deposit", "Withdraw"][i], TEXT if on else OFF)
		_hit(at(x, 82, 92, 23), "stab", {"t": i})
	tab_page(5, 105, W - 10, H - 110)
	# Categories with counts.
	var counts: Array = v.get("cats", [])
	var cat := int(v.get("cat", 0))
	var cx := 10.0
	for i in CATS.size():
		var s := "%s (%d)" % [CATS[i], int(counts[i]) if i < counts.size() else 0]
		var w := text_w(s) + 16.0
		if i == cat:
			highlight(cx, 110, w, 22)
		label(cx + 8, 114, s, CAPTION if i == cat else GREY)
		_hit(at(cx, 108, w, 26), "cat", {"c": i})
		cx += w + 4
	var slots := _slots()
	var cells: Array = []
	for s in slots:
		cells.append({"tex": item_tex(s), "count": int(s.get("count", 1)), "enchant": int(s.get("enchant", 0)),
			"badge": "x" if bool(s.get("grp", false)) else ""})
	box(8, 136, COLS * CELL + 12, ROWS * CELL + 12)
	grid("st", 14, 142, COLS, ROWS, cells)
	grid_arrows("st", 14 + COLS * CELL + 8, 142, ROWS * CELL)
	if slots.is_empty():
		var msg := "Nothing in %s." % CATS[cat] if cat > 0 else \
			("This warehouse is empty." if st == 1 else "You have no items to deposit.")
		label_c(W * 0.5, 220, msg, NOTE)
	# Pager.
	var page := int(v.get("page", 0))
	var pages := maxi(int(v.get("totalPages", 1)), 1)
	var py := 142.0 + ROWS * CELL + 16.0
	button(10, py, 70, 26, "< Prev", "page", page > 0, {"p": page - 1})
	label_c(W * 0.5, py + 6, "%d / %d - %s items" % [page + 1, pages, commas(int(v.get("count", 0)))], GREY)
	button(W - 80, py, 70, 26, "Next >", "page", page + 1 < pages, {"p": page + 1})
	if status != "":
		draw_status_line(12, H - 26, W - 24)
	else:
		label(12, H - 26, "Tap an item twice to %s it." % ("withdraw" if st == 1 else "deposit"), DIM)
	if not sel.is_empty():
		var i := int(sel["i"])
		if i < slots.size():
			var s: Dictionary = slots[i]
			var extra: Array = []
			if bool(s.get("grp", false)):
				extra.append(["%d identical copies" % int(s.get("count", 1)), GOLD])
			draw_item_tip(s if st == 0 else {"id": s.get("id"), "count": s.get("count"), "enchant": s.get("enchant"), "name": s.get("name")},
				"Tap again to %s" % ("withdraw" if st == 1 else "deposit"), extra)
		else:
			sel = {}


func _draw_members() -> void:
	var creator := bool(v.get("creator", false))
	button(8, 34, 92, 24, "< Storage", "storage")
	var t := str(v.get("name", ""))
	if not creator:
		t += " by " + str(v.get("owner", ""))
	label_c(W * 0.5, 39, fit(t, 260), CAPTION)
	var y := 66.0
	var mem: Array = v.get("members", [])
	if creator:
		label(12, y + 4, "Name", GREY)
		field(60, y, 200, rename_text, "Warehouse name", "f_rename")
		button(266, y - 1, 90, 24, "Rename", "rename", rename_text != "" and rename_text != str(v.get("name", "")))
		y += 30
		label(12, y + 4, "Player", GREY)
		field(60, y, 200, member_name, "Character name", "f_member")
		button(266, y - 1, 90, 24, "Register", "addmember", member_name != "" and mem.size() < int(v.get("max", 9)))
		label(364, y + 4, "%d / %d" % [mem.size(), int(v.get("max", 9))], GREY)
		y += 30
	box(6, 126, W - 12, H - 186)
	draw_status_line(12, H - 56, W - 24)
	header(8, 128, W - 16)
	label(16, 131, "Registered members", TEXT)
	var y0 := 150.0
	var y1 := H - 62.0
	var rh := 30.0
	scroll_max = maxf(mem.size() * rh - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in mem.size():
		var ry := y0 + i * rh - scroll
		if ry < y0 - 0.5 or ry + rh > y1 + 0.5:
			continue
		label(16, ry + 8, str(mem[i]), TEXT)
		if creator:
			button(W - 96, ry + 2, 80, 26, "Remove", "remove", true, {"name": str(mem[i])})
	if mem.is_empty():
		label_c(W * 0.5, 190, "No other members yet." + (" Register a player above." if creator else ""), NOTE)
	if creator:
		button(W * 0.5 - 80, H - 38, 160, 28, "Disband warehouse", "disband")
	else:
		button(W * 0.5 - 80, H - 38, 160, 28, "Leave warehouse", "leave_cur")
