extends "res://ui/economy/eco_wnd.gd"
##
## Player Store (docs_ul_economy_spec.md B, desktop view 120): the server's
## custom private store, in the retail PrivateShopWnd shape. The actions
## Private Store - Sell / Buy / Package Sale make the server answer
## L2CR_OPEN_STORE (owner set-up); talking to a player's store answers
## L2CR_SHOW_STORE and window.ultraRefresh (visitor); L2CR_CLOSE_STORE
## closes it (a commit, a leave, a cancel). Every push is l2store with view
## "setup" or "shop". The window X sends _bbsstore;close - else the
## character stays in the manage state.

const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const BuffDesc := preload("res://ui/store_buff_desc.gd")

const COLS := 6
const ROWS := 5
const CURRENCIES := [57, 3470, 5575, 27501, 27502]

var v := {}                       # the last l2store push
var msg := ""                     # store message being typed (29)
var popup := {}                   # {"kind": "add"/"order", "e", "count", "price"}
var _silent := false              # closing on the server's word: send nothing


func _init() -> void:
	key = "playerstore"
	title = "Private Store"
	menu_label = "Player Store"
	W = 506.0
	H = 404.0
	ul_ids = [120]
	seq_prefix = "_bbsstore;"
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("store"):
		when_in_world(open_from_menu, 5.0)
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("storeopen"):
		# The set-up page without the action (a no-store zone refuses it).
		when_in_world(_test_store, 5.0)


## Test only: open the set-up, then (--econ-store-pick) tap the first
## candidate twice, then (--econ-store-add) press Add to store.
func _test_store() -> void:
	_open()
	var ua := user_args()
	if ua.has("econ-store-pick"):
		later(3.0, _test_pick)


func _test_pick() -> void:
	var c: Array = v.get("items", [])
	if c.is_empty():
		return
	on_act({"id": "cell", "g": "cand", "i": 0})
	on_act({"id": "cell", "g": "cand", "i": 0})
	if user_args().has("econ-store-add"):
		later(2.0, func() -> void: on_act({"id": "p_ok"}))


## As the desktop's Private Store - Sell action: the server answers
## L2CR_OPEN_STORE.
func open_from_menu() -> void:
	if net != null:
		print("[rw] pstore -> action 10 (private store sell)")
		net.send_action_use(10)


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_STORE", "L2CR_SHOW_STORE":
			_open()
			return true
		"L2CR_CLOSE_STORE":
			_silent = true
			close()
			_silent = false
			return true
	return false


func _open() -> void:
	var was := open
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	if not was:
		v = {}
		popup = {}
		request_open("_bbsstore;open")
	else:
		send("_bbsstore;open")


func on_ul_other(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		_silent = true
		close()
		_silent = false


func close() -> void:
	if open and not _silent:
		send("_bbsstore;close")
	popup = {}
	super.close()


func on_call(fn: String, arg: Variant) -> void:
	if fn == "ultraRefresh":
		_open()
		return
	if fn != "l2store" or not (arg is Dictionary):
		return
	got_data()
	var nv: Dictionary = arg
	if str(nv.get("view", "")) != str(v.get("view", "")) or str(nv.get("mode", "")) != str(v.get("mode", "")):
		gscroll = {}
		msg = str(nv.get("title", ""))
	elif str(nv.get("view", "")) == "setup" and msg == "":
		msg = str(nv.get("title", ""))
	v = nv
	sel = {}
	var err := str(v.get("err", ""))
	set_status(err, true)
	# An entry the open popup shows that vanished: drop the popup.
	if not popup.is_empty() and str(popup["kind"]) == "order":
		var found := false
		for e in v.get("entries", []):
			if _k(e) == _k(popup["e"]):
				popup["e"] = e
				found = true
		if not found:
			popup = {}


func _setup() -> bool:
	return str(v.get("view", "")) == "setup"


func _buy_mode() -> bool:
	return str(v.get("mode", "sell")) == "buy"


## Set-up on the Buffs tab (.sellbuff): every entry is a skill, one cast per sale.
func _buff_mode() -> bool:
	return str(v.get("mode", "sell")) == "buffs"


## A buff entry's icon: from the skill table, never the item table (a skill id
## is often a real item id too - that drew random items in buff shops).
static func _buff_tex(e: Dictionary) -> Texture2D:
	var t := ShortcutWnd.icon_tex(str(ShortcutWnd.skill_info(int(e.get("id", e.get("key", 0))), 1)[1]))
	return t if t != null else bicon(str(e.get("icon", "")))


static func buff_desc(id: int) -> String:
	return str(BuffDesc.DESC.get(str(id), ""))


func scroll_area() -> Rect2:
	if not popup.is_empty():
		return Rect2()
	if _setup():
		return grids_area(["cand", "listed"])
	scroll_grid = "shop"
	return grids_area(["shop"])


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	if eco_act(a):
		return {}
	var id := str(a.get("id", ""))
	match id:
		"tab":
			send("_bbsstore;mode;" + ["sell", "buy", "buffs"][clampi(int(a["i"]), 0, 2)])
		"go":
			send("_bbsstore;" + str(a["cmd"]))
		"search":
			return ask_text("search", "Find items by name", str(v.get("search", "")), 30)
		"msg":
			return ask_text("msg", "Store message (29 characters)", msg, 29)
		"commit":
			if msg != str(v.get("title", "")):
				send("_bbsstore;title;" + msg)
			send("_bbsstore;commit")
		"cancel":
			send("_bbsstore;cancel")
		"leave":
			send("_bbsstore;leave")
		"cell":
			var g := str(a["g"])
			var i := int(a["i"])
			scroll_grid = g
			var list: Array = _list(g)
			if i >= list.size():
				return {}
			if sel.get("g", "") != g or int(sel.get("i", -1)) != i:
				sel = {"g": g, "i": i}
				return {}
			sel = {}
			var e: Dictionary = list[i]
			match g:
				"cand":
					var n := int(e.get("count", 1))
					popup = {"kind": "add", "e": e,
						"count": (n if not _buy_mode() else 1) if bool(e.get("stackable", false)) and not bool(e.get("buff", false)) else 1,
						"price": maxi(int(e.get("ref", 1)), 1)}
				"listed":
					send("_bbsstore;del;%s" % _k(e))
				"shop":
					if int(e.get("max", 0)) >= 1:
						popup = {"kind": "order", "e": e, "count": 1}
		"p_count":
			var top := _popup_max()
			return ask_text("p_count", "Amount%s" % (" (max %s)" % commas(top) if top > 0 else ""), str(popup["count"]), 18)
		"p_all":
			popup["count"] = maxi(_popup_max(), 1)
		"p_price":
			return ask_text("p_price", "Price each", str(popup["price"]), 18)
		"p_cur":
			send("_bbsstore;curopen")
		"p_curpick":
			send("_bbsstore;curpick;%d" % int(a["cid"]))
		"p_curback":
			send("_bbsstore;curclose")
		"p_ok":
			var e: Dictionary = popup["e"]
			if str(popup["kind"]) == "order" and bool(e.get("buff", false)):
				# One cast per purchase, on me or on my summon (desktop "Buff me" / "Buff summon").
				send("_bbsstore;buybuff;%s;%d" % [_k(e), 1 if bool(a.get("pet", false)) else 0])
			elif str(popup["kind"]) == "add":
				send("_bbsstore;add;%s;%d;%d;%d" % [_k(e), int(popup["count"]), int(popup["price"]),
					int(v.get("curId", 57))])
			else:
				send("_bbsstore;buy;%s;%d" % [_k(e), clampi(int(popup["count"]), 1, maxi(int(e.get("max", 1)), 1))])
			popup = {}
		"p_cancel":
			if v.has("picker"):
				send("_bbsstore;curclose")
			popup = {}
	return {}


func _list(g: String) -> Array:
	match g:
		"cand":
			return v.get("items", [])
		"listed":
			return v.get("listed", [])
	return v.get("entries", [])


## The top amount for the popup (0 = none).
func _popup_max() -> int:
	if popup.is_empty():
		return 0
	var e: Dictionary = popup["e"]
	if str(popup["kind"]) == "order":
		return int(e.get("max", 1))
	return int(e.get("count", 1)) if not _buy_mode() else 0


func on_text(f: String, t: String) -> void:
	match f:
		"search":
			send("_bbsstore;search;" + clean(t))
		"msg":
			msg = clean(t).left(29)
			if _setup():
				send("_bbsstore;title;" + msg)
		"p_count":
			if not popup.is_empty():
				var n := parse_amount(t, 1, _popup_max())
				if n > 0:
					popup["count"] = n
		"p_price":
			if not popup.is_empty():
				var n := parse_amount(t, 1, 0)
				if n > 0:
					popup["price"] = n


# ------------------------------------------------------------------ draw

func _cells(list: Array, enchant := true) -> Array:
	var out: Array = []
	for e in list:
		var c := {"tex": _buff_tex(e) if bool(e.get("buff", false)) else item_tex(e), "count": int(e.get("count", 1)),
			"enchant": int(e.get("enchant", 0)) if enchant else 0}
		if e.has("max") and int(e.get("max", 0)) < 1:
			c["dim"] = true
		out.append(c)
	return out


func draw_body(_o: Vector2) -> void:
	if v.is_empty():
		label_c(W * 0.5, 180, "Loading..." if _awaiting else "Use Private Store - Sell / Buy, or talk to a store.", DIM)
		return
	if _setup():
		_draw_setup()
	else:
		_draw_shop()
	if not popup.is_empty():
		_draw_popup()
	elif not sel.is_empty():
		var list := _list(str(sel["g"]))
		var i := int(sel["i"])
		if i >= list.size():
			sel = {}
			return
		var e: Dictionary = list[i]
		if bool(e.get("buff", false)):
			_draw_buff_tip(e)
			return
		var extra: Array = []
		var hint := ""
		match str(sel["g"]):
			"cand":
				hint = "Tap again to add it"
			"listed":
				extra.append(["%s %s each" % [commas(int(e.get("price", 0))), str(e.get("curName", ""))], YELLOW])
				hint = "Tap again to remove it"
			"shop":
				var line := "%s x%s - %s %s each" % [str(e.get("name", "")), commas(int(e.get("count", 0))),
					commas(int(e.get("price", 0))), str(e.get("curName", ""))]
				if int(e.get("max", 0)) < 1:
					line += " (you have none)" if bool(v.get("buy", false)) else " (you cannot afford it)"
				extra.append([line, YELLOW])
				hint = "Tap again to %s" % ("sell" if bool(v.get("buy", false)) else "buy") if int(e.get("max", 0)) >= 1 else ""
		var tip := e.duplicate()
		if str(sel["g"]) == "cand" and not _buy_mode():
			tip["objId"] = int(e.get("key", 0))
		draw_item_tip(tip, hint, extra)


## A buff's tooltip: name (and price), what it does, what a tap does.
func _draw_buff_tip(e: Dictionary) -> void:
	var g := str(sel["g"])
	var lines: Array = [[str(e.get("name", "")), Color.WHITE]]
	if g != "cand":
		lines.append(["%s %s per buff" % [commas(int(e.get("price", 0))), str(e.get("curName", ""))], YELLOW])
	for l in wrap_lines(buff_desc(int(e.get("id", e.get("key", 0)))), 240.0):
		lines.append([l, TEXT])
	match g:
		"cand":
			lines.append(["Tap again to add it", Color8(130, 130, 130)])
		"listed":
			lines.append(["Tap again to remove it", Color8(130, 130, 130)])
		"shop":
			if int(e.get("max", 0)) < 1:
				lines.append(["(you cannot afford it)", RED])
			else:
				lines.append(["Tap again to buy it", Color8(130, 130, 130)])
	draw_text_tip(lines)


func _draw_setup() -> void:
	var buy := _buy_mode()
	var buffs := _buff_mode()
	tab = 2 if buffs else (1 if buy else 0)
	title = "Private Store - " + ("Buffs" if buffs else ("Buy" if buy else "Sell"))
	tabs(10, 34, ["Sell", "Buy", "Buffs"], 70.0)
	draw_status_line(224, 39, W - 234)
	# Left: candidates with search and pager.
	label(12, 62, "Your buffs" if buffs else ("Inventory" if not buy else "Items you can ask for"), TEXT)
	var search := str(v.get("search", ""))
	field(10, 78, 156, search, "Find by name", "search")
	if search != "":
		small_button(170, 78, 44, "All", "go", true, {"cmd": "search;"})
	box(6, 104, COLS * CELL + 30, ROWS * CELL + 12)
	var cand: Array = v.get("items", [])
	grid("cand", 12, 110, COLS, ROWS, _cells(cand))
	grid_arrows("cand", 12 + COLS * CELL + 4, 110, ROWS * CELL)
	if cand.is_empty():
		label_c(12 + COLS * CELL * 0.5, 180, "Nothing matches that name." if search != "" else ("You know no buffs that can be sold." if buffs else "Nothing available."), NOTE)
	var pages := maxi(int(v.get("totalPages", 1)), 1)
	var page := int(v.get("page", 0))
	var py := 110.0 + ROWS * CELL + 10.0
	small_button(10, py, 40, "<", "go", page > 0, {"cmd": "page;%d" % (page - 1)})
	label_c(12 + COLS * CELL * 0.5, py + 4, "%d / %d" % [page + 1, pages], GREY)
	small_button(COLS * CELL - 24, py, 40, ">", "go", page + 1 < pages, {"cmd": "page;%d" % (page + 1)})
	# Right: the store.
	var listed: Array = v.get("listed", [])
	var slots := int(v.get("slots", 0))
	var rx := 262.0
	label(rx, 62, "Your store (%d/%d)" % [listed.size(), slots], TEXT)
	if not listed.is_empty():
		small_button(W - 64, 56, 54, "Clear", "go", true, {"cmd": "clear"})
	box(rx - 6, 78, COLS * CELL + 30, ROWS * CELL + 12)
	grid("listed", rx, 84, COLS, ROWS, _cells(listed))
	grid_arrows("listed", rx + COLS * CELL + 4, 84, ROWS * CELL)
	if listed.is_empty():
		label_c(rx + COLS * CELL * 0.5, 150, "Pick buffs to sell." if buffs else ("Pick items you want to buy." if buy else "Pick items to sell."), NOTE)
	elif listed.size() >= slots and slots > 0:
		label(rx, 84 + ROWS * CELL + 10, "Your store is full (%d slots)." % slots, RED)
	# Running total when every line shares one currency.
	var cur_name := ""
	var same := true
	var sum := 0
	for l in listed:
		if cur_name == "":
			cur_name = str(l.get("curName", ""))
		elif cur_name != str(l.get("curName", "")):
			same = false
		sum += int(l.get("count", 1)) * int(l.get("price", 0))
	if same and not listed.is_empty():
		label(rx, py + 4, "Total: %s %s" % [UI.big(sum) if sum >= 1000000000 else commas(sum), cur_name], YELLOW)
	# Footer.
	var fy := H - 66.0
	label(12, fy + 4, "Message", GREY)
	field(70, fy, 260, msg, "Buffs" if buffs else ("For sale" if not buy else "Wanted"), "msg")
	label(336, fy + 4, "%d/29" % msg.length(), DIM)
	button(W - 260, H - 36, 150, 28, "Sell Buffs" if buffs else ("Start Buying" if buy else "Start Selling"), "commit", not listed.is_empty())
	button(W - 104, H - 36, 94, 28, "Cancel", "cancel")
	label(12, H - 30, "Tap an item twice to move it", DIM)


func _draw_shop() -> void:
	var buy := bool(v.get("buy", false))
	title = "Private Store"
	if bool(v.get("gone", false)):
		label_c(W * 0.5, 160, "This store is no longer available.", NOTE)
		draw_status_line(12, 190, W - 24)
		button(W * 0.5 - 50, H - 38, 100, 28, "Close", "leave")
		return
	label(12, 38, str(v.get("owner", "")), CAPTION)
	var buffs := bool(v.get("buffs", false))
	label_r(W - 12, 38, "Buffs" if buffs else ("Buying" if buy else "Selling"), GOLD)
	var t := str(v.get("title", ""))
	label_c(W * 0.5, 56, "\"%s\"" % t if t != "" else ("Wanted" if buy else "For sale"), Color8(255, 230, 150))
	draw_status_line(12, 74, W - 24)
	var entries: Array = v.get("entries", [])
	box(6, 92, 13 * CELL + 30, 7 * CELL + 12)
	grid("shop", 12, 98, 13, 7, _cells(entries, false))
	grid_arrows("shop", 12 + 13 * CELL + 4, 98, 7 * CELL)
	if entries.is_empty():
		label_c(W * 0.5, 200, "Nothing left in this store.", NOTE)
	label(12, H - 30, "Tap a buff twice to buy it" if buffs else "Tap an item twice to %s it" % ("sell" if buy else "buy"), DIM)
	button(W - 110, H - 36, 100, 28, "Close", "leave")


## The add / order popup, over the window (and the currency chooser).
func _draw_popup() -> void:
	var e: Dictionary = popup["e"]
	var add := str(popup["kind"]) == "add"
	var pw := 320.0
	var ph := 196.0 if add else 160.0
	var px := (W - pw) * 0.5
	var py := 96.0
	_hit(at(0, 30, W, H - 30), "swallow")
	hw.ci.draw_rect(at(0, 30, W, H - 30), Color(0, 0, 0, 0.35), true)
	hw.split9(CT + "Windows_DF_Drawer_Bg", at(px, py, pw, ph), [4, 58, 64], [4, 58, 64])
	hw.split9(CT + "GroupBox_DF", at(px + 4, py + 4, pw - 8, ph - 8), [2, 6, 8], [2, 6, 8])
	var t := _buff_tex(e) if bool(e.get("buff", false)) else item_tex(e)
	if t != null:
		hw.ci.draw_texture_rect(t, at(px + 12, py + 10, 32, 32), false)
	var nm := str(e.get("name", ""))
	if int(e.get("enchant", 0)) > 0:
		nm = "+%d %s" % [int(e["enchant"]), nm]
	label(px + 52, py + 12, fit(nm, pw - 64), Color.WHITE)
	var stack := bool(e.get("stackable", false))
	var y := py + 50.0
	if not add and bool(e.get("buff", false)):
		label(px + 52, py + 28, "%s %s per buff" % [commas(int(e.get("price", 0))), str(e.get("curName", ""))], YELLOW)
		var dl := wrap_lines(buff_desc(int(e.get("id", e.get("key", 0)))), pw - 24)
		for k in mini(dl.size(), 3):
			label(px + 12, y + k * 16, dl[k], TEXT)
		if bool(v.get("summon", false)):
			button(px + 12, py + ph - 38, 96, 28, "Buff me", "p_ok")
			button(px + 112, py + ph - 38, 96, 28, "Buff summon", "p_ok", true, {"pet": true})
			button(px + pw - 108, py + ph - 38, 96, 28, "Cancel", "p_cancel")
		else:
			button(px + 40, py + ph - 38, 110, 28, "Buff me", "p_ok")
			button(px + pw - 150, py + ph - 38, 110, 28, "Cancel", "p_cancel")
		return
	if not add:
		var buy := bool(v.get("buy", false))
		label(px + 52, py + 28, "%s %s each" % [commas(int(e.get("price", 0))), str(e.get("curName", ""))], YELLOW)
		if stack:
			label(px + 12, y + 4, "Amount", GREY)
			field(px + 100, y, 120, commas(int(popup["count"])), "1", "p_count")
			small_button(px + 226, y, 50, "All", "p_all")
			y += 30
		var total := int(popup["count"]) * int(e.get("price", 0))
		label(px + 12, y + 4, "Total: %s %s" % [commas(total), str(e.get("curName", ""))], TEXT)
		button(px + 40, py + ph - 38, 110, 28, "Sell" if buy else "Buy", "p_ok")
		button(px + pw - 150, py + ph - 38, 110, 28, "Cancel", "p_cancel")
		return
	if v.has("picker"):
		_draw_currency(px, py, pw, ph)
		return
	if stack and not bool(e.get("buff", false)):
		label(px + 12, y + 4, "Amount", GREY)
		field(px + 100, y, 120, commas(int(popup["count"])), "1", "p_count")
		if not _buy_mode():
			small_button(px + 226, y, 50, "All", "p_all")
		y += 30
	label(px + 12, y + 4, "Price per buff" if bool(e.get("buff", false)) else "Price each", GREY)
	field(px + 100, y, 120, commas(int(popup["price"])), "1", "p_price")
	y += 30
	label(px + 12, y + 4, "Exchange item", GREY)
	var ct := bicon(str(v.get("curIcon", "etc_adena_i00"))) if int(v.get("curId", 57)) <= 0 else InventoryWnd.icon(int(v.get("curId", 57)))
	if ct == null:
		ct = bicon(str(v.get("curIcon", "etc_adena_i00")))
	if ct != null:
		hw.ci.draw_texture_rect(ct, at(px + 100, y, 20, 20), false)
	label(px + 124, y + 4, fit(str(v.get("curName", "Adena")), 100), TEXT)
	small_button(px + 232, y - 1, 76, "Change", "p_cur")
	y += 30
	var total := int(popup["count"]) * int(popup["price"])
	label(px + 12, y + 2, "Total: %s %s" % [commas(total), str(v.get("curName", "Adena"))], YELLOW)
	button(px + 30, py + ph - 36, 130, 28, "Add to store", "p_ok")
	button(px + pw - 130, py + ph - 36, 100, 28, "Cancel", "p_cancel")


func _draw_currency(px: float, py: float, pw: float, ph: float) -> void:
	label(px + 12, py + 50, "Pick the item buyers pay with:", GREY)
	var pk: Dictionary = v.get("picker", {})
	var list: Array = pk.get("items", [])
	var y := py + 68.0
	for i in list.size():
		var c: Dictionary = list[i]
		var x := px + 12.0 + (i % 2) * 150.0
		var ry := y + (i / 2) * 30.0
		var on := int(c.get("id", 0)) == int(v.get("curId", 57))
		if on:
			highlight(x - 2, ry - 2, 146, 28)
		var t := item_tex(c)
		if t != null:
			hw.ci.draw_texture_rect(t, at(x, ry, 24, 24), false)
		label(x + 30, ry + 5, fit(str(c.get("name", "")), 110), CAPTION if on else TEXT)
		_hit(at(x - 2, ry - 2, 146, 28), "p_curpick", {"cid": int(c.get("id", 0))})
	button(px + pw - 110, py + ph - 36, 90, 28, "Back", "p_curback")


## An entry's key as the server wants it back (JSON numbers parse as
## floats here).
static func _k(e: Dictionary) -> String:
	var k = e.get("key", "")
	return str(int(k)) if (k is float or k is int) else str(k)
