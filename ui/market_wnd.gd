extends "res://ui/economy/eco_wnd.gd"
##
## Marketplace, the barter house (docs_ul_economy_spec.md A, desktop view
## 60): Browse | Sell | My Listings. Aurelio (NPC 1003100) opens it with
## L2CR_OPEN_MARKET; every command (_bbsmarket;...) answers one l2market
## push whose `view` is the single source of truth. Pickers are the
## warehouse's 36-px grid (tap shows, a second tap picks). Success and
## error texts come as system chat (echoed on the status line); purchases
## and sales are paid by mail.

const ICON := 26.0
const PCOLS := 10
const PROWS := 4

var v := {}                     # the last l2market push
var meta := {}
var units := 1                  # detail: partial amount
var query := ""                 # reqfind search
var pending := {}               # the pick waiting for its amount


func _init() -> void:
	key = "market"
	title = "Marketplace"
	W = 520.0
	H = 404.0
	ul_ids = [60]
	seq_prefix = "_bbsmarket;"
	var ua2 := user_args()
	if ua2.has("econ-test") and str(ua2["econ-test"]).split(",").has("fakemarket"):
		when_in_world(_test_fake, 3.0)


## Test only: made-up pushes (layout check of rows and the detail page).
func _test_fake() -> void:
	show_window()
	var m := {"me": "Me", "feeIcon": "etc_adena_i00", "feeName": "Adena", "feeAmt": 100000, "maxListings": 10,
		"mine": 1, "maxOffer": 8, "maxReq": 5, "allowPartial": true, "allowAnon": true}
	var sword := {"id": 2, "icon": "weapon_long_sword_i00", "name": "Long Sword", "count": 1, "enchant": 4}
	var ad := {"id": 57, "icon": "etc_adena_i00", "name": "Adena", "count": 1500000, "enchant": 0}
	var coin := {"id": 27502, "icon": "etc_magic_coin_gold_i02", "name": "Vote Coin", "count": 12, "enchant": 0}
	var ls: Array = [
		{"id": 1, "seller": "Anonymous", "own": false, "partial": false, "remaining": 1, "total": 1, "offered": [sword], "price": [ad, coin]},
		{"id": 2, "seller": "Mob56800", "own": true, "partial": true, "remaining": 400, "total": 500,
			"offered": [{"id": 1458, "icon": "etc_crystal_blue_i00", "name": "Crystal (D-Grade)", "count": 400, "enchant": 0}], "price": [ad]},
		{"id": 3, "seller": "Trader", "own": false, "partial": false, "remaining": 1, "total": 1, "offered": [sword, sword, sword, sword, sword, sword, sword], "price": [coin]}]
	if user_args().has("econ-market-detail"):
		var pr: Array = [ad.duplicate(), coin.duplicate()]
		pr[0]["have"] = 2000000
		pr[1]["have"] = 3
		on_call("l2market", {"view": "detail", "meta": m, "id": 1, "seller": "Anonymous", "own": false, "partial": false,
			"remaining": 1, "total": 1, "offered": [sword], "price": pr})
	else:
		on_call("l2market", {"view": "browse", "meta": m, "page": 0, "totalPages": 2, "count": 11, "listings": ls})
	chat_echo = true
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("market"):
		menu_label = "Marketplace"


func open_from_menu() -> void:
	_open()


func on_token(token: String) -> bool:
	if token != "L2CR_OPEN_MARKET":
		return false
	_open()
	return true


func _open() -> void:
	var was := open
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	if not was:
		request_open("_bbsmarket;open")


func on_ul_other(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		close()


func on_call(fn: String, arg: Variant) -> void:
	if fn != "l2market" or not (arg is Dictionary):
		return
	got_data()
	var nv: Dictionary = arg
	if str(nv.get("view", "")) != str(v.get("view", "")) or int(nv.get("page", 0)) != int(v.get("page", 0)):
		scroll = 0.0
		gscroll = {}
	if str(nv.get("view", "")) == "detail" and (str(v.get("view", "")) != "detail" or int(v.get("id", 0)) != int(nv.get("id", 0))):
		units = 1
	if nv.has("meta"):
		meta = nv["meta"]
	if str(nv.get("view", "")) == "reqfind":
		query = str(nv.get("query", query))
	v = nv
	sel = {}


func _view() -> String:
	return str(v.get("view", ""))


func _tab_of(view: String) -> int:
	match view:
		"sell", "offinv", "reqinv", "reqfind":
			return 1
		"mine":
			return 2
	return 0


func scroll_area() -> Rect2:
	match _view():
		"offinv", "reqinv", "reqfind":
			scroll_grid = "pick"
			return grids_area(["pick"])
	scroll_grid = ""
	return Rect2(8, 62, W - 16, H - 120)


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	if eco_act(a):
		return {}
	var id := str(a.get("id", ""))
	match id:
		"tab":
			# Handled here instead of the base: the view decides the tab.
			send("_bbsmarket;" + ["browse;0", "sell", "mine"][int(a["i"])])
		"go":
			send("_bbsmarket;" + str(a["cmd"]))
		"detail":
			send("_bbsmarket;detail;%d" % int(a["lid"]))
		"units":
			return ask_text("units", "Amount to buy (max %d)" % int(v.get("remaining", 1)), str(units), 10)
		"buy":
			var partial := bool(v.get("partial", false))
			var txt := "Buy %d unit(s) of this listing? Payment cannot be undone." % units if partial \
				else "Buy this listing? Payment cannot be undone."
			return {"confirm": [txt, {"do": "buy", "lid": int(v.get("id", 0)), "units": units, "partial": partial}]}
		"cancel":
			return {"confirm": ["Cancel this listing? Your items return by mail.", {"do": "cancel", "lid": int(a["lid"])}]}
		"create":
			return {"confirm": ["Create this listing for %s %s?" % [commas(int(meta.get("feeAmt", 0))), str(meta.get("feeName", "Adena"))],
				{"do": "confirm"}]}
		"search":
			return ask_text("query", "Item name (at least 2 characters)", query, 40)
		"cell":
			var items: Array = v.get("items", [])
			var i := int(a["i"])
			scroll_grid = "pick"
			if i >= items.size():
				return {}
			if sel.get("g", "") != "pick" or int(sel.get("i", -1)) != i:
				sel = {"g": "pick", "i": i}
				return {}
			sel = {}
			var it: Dictionary = items[i]
			if _view() == "offinv":
				var n := int(it.get("count", 1))
				if bool(it.get("stackable", false)) and n > 1:
					pending = {"do": "offer", "objId": int(it["objId"]), "max": n}
					return ask_text("amount", "%s: how many to sell? (max %s)" % [str(it.get("name", "")), commas(n)], str(n), 18)
				send("_bbsmarket;addoffer;%d;1" % int(it["objId"]))
			else:
				pending = {"do": "req", "id": int(it["id"])}
				return ask_text("amount", "%s: how many do you want?" % str(it.get("name", "")), "1", 18)
	return {}


func on_text(f: String, t: String) -> void:
	match f:
		"units":
			var n := parse_amount(t, 1, int(v.get("remaining", 1)))
			if n > 0:
				units = n
		"query":
			query = clean(t).replace("%", "")
			send("_bbsmarket;reqfind;0;" + query)
		"amount":
			if pending.is_empty():
				return
			var n := parse_amount(t, 1, int(pending.get("max", 0)))
			if n > 0:
				if str(pending["do"]) == "offer":
					send("_bbsmarket;addoffer;%d;%d" % [int(pending["objId"]), n])
				else:
					send("_bbsmarket;reqset;%d;%d" % [int(pending["id"]), n])
			pending = {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary):
		return
	match str(data["do"]):
		"buy":
			if bool(data["partial"]):
				send("_bbsmarket;buyamt;%d;%d" % [int(data["lid"]), int(data["units"])])
			else:
				send("_bbsmarket;buy;%d" % int(data["lid"]))
		"cancel":
			send("_bbsmarket;cancel;%d" % int(data["lid"]))
		"confirm":
			send("_bbsmarket;confirm")


# ------------------------------------------------------------------ draw

func draw_body(_o: Vector2) -> void:
	echo_chat()
	tab = _tab_of(_view())
	tabs(10, 34, ["Browse", "Sell", "My Listings (%d/%d)" % [int(meta.get("mine", 0)), int(meta.get("maxListings", 10))]], 110.0)
	tab_page(5, 57, W - 10, H - 62)
	if v.is_empty():
		label_c(W * 0.5, 180, "Loading..." if _awaiting else "Talk to Aurelio to trade here.", DIM)
		return
	if bool(v.get("disabled", false)):
		label_c(W * 0.5, 180, "The marketplace is currently unavailable.", NOTE)
		return
	match _view():
		"browse":
			_draw_browse()
		"detail":
			_draw_detail()
		"mine":
			_draw_mine()
		"sell":
			_draw_sell()
		"offinv", "reqinv", "reqfind":
			_draw_picker()
	draw_status_line(12, H - 22, W - 24)


## Icons of [item] in a strip from x, at most `room` px wide; returns the end x.
func _strip(list: Array, x: float, y: float, room: float) -> float:
	var n := list.size()
	var fit_n := int(room / (ICON + 2.0))
	for k in mini(n, fit_n):
		var it: Dictionary = list[k]
		var cx := x + k * (ICON + 2.0)
		var t := item_tex(it)
		if t != null:
			hw.ci.draw_texture_rect(t, at(cx, y, ICON, ICON), false)
		var c := int(it.get("count", 0))
		if c > 1:
			var s := short_count(c)
			var fs: int = hw.font.px(hw.u)
			var w: float = hw.font.width(s, fs)
			hw.font.text(hw.ci, s, (at(cx, y, ICON, ICON).end - Vector2(w + 1.0, 2.0) * hw.u).floor(), fs,
				Color.WHITE, Color(0, 0, 0, 0.8))
		if int(it.get("enchant", 0)) > 0:
			hw.font.text(hw.ci, "+%d" % int(it["enchant"]), (at(cx + 1, y + 9, 1, 1).position).floor(),
				hw.font.px(hw.u), Color8(255, 217, 105), Color(0, 0, 0, 0.8))
	if n > fit_n:
		label(x + fit_n * (ICON + 2.0), y + 7, "+%d" % (n - fit_n), GREY)
		return x + fit_n * (ICON + 2.0) + 20.0
	return x + mini(n, fit_n) * (ICON + 2.0)


## One-line text of [item]: "Name x3, Name2".
func _names(list: Array) -> String:
	var parts: Array = []
	for it in list:
		var nm := str(it.get("name", ""))
		if int(it.get("enchant", 0)) > 0:
			nm = "+%d %s" % [int(it["enchant"]), nm]
		if int(it.get("count", 1)) > 1:
			nm += " x" + commas(int(it["count"]))
		parts.append(nm)
	return ", ".join(parts)


func _list_rows(list: Array, y0: float, y1: float, rh: float, mine: bool) -> void:
	scroll_max = maxf(list.size() * rh - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in list.size():
		var e: Dictionary = list[i]
		var ry := y0 + i * rh - scroll
		if ry < y0 - 0.5 or ry + rh > y1 + 0.5:
			continue
		var row_w := W - 28.0
		if not mine:
			_hit(at(14, ry, row_w, rh - 2), "detail", {"lid": int(e["id"])})
		var x := _strip(e.get("offered", []), 18, ry + 3, 160)
		label(maxf(x, 186) + 4, ry + 9, "for", DIM)
		_strip(e.get("price", []), 216, ry + 3, 132)
		var tags: Array = []
		if bool(e.get("partial", false)):
			tags.append("partial - %s left" % commas(int(e.get("remaining", 0))))
		if bool(e.get("own", false)) and not mine:
			tags.append("yours")
		var right := W - 20.0 - (84.0 if mine else 0.0)
		label(356, ry + 2, fit(str(e.get("seller", "")), right - 356), CAPTION)
		label(356, ry + 17, fit(" - ".join(tags), right - 356), GREEN if bool(e.get("own", false)) else GOLD)
		var names := "%s  for  %s" % [_names(e.get("offered", [])), _names(e.get("price", []))]
		label(18, ry + 31, fit(names, right - 18), DIM)
		if mine:
			button(W - 100, ry + 10, 80, 26, "Cancel", "cancel", true, {"lid": int(e["id"])})
		hw.ci.draw_rect(at(14, ry + rh - 2, row_w, 1), Color8(70, 62, 50), true)


func _draw_browse() -> void:
	header(10, 62, W - 20)
	label(18, 65, "On offer", TEXT)
	label(216, 65, "Price", TEXT)
	label(356, 65, "Seller", TEXT)
	var list: Array = v.get("listings", [])
	var pages := int(v.get("totalPages", 1))
	var y1 := H - (60.0 if pages > 1 else 28.0)
	_list_rows(list, 84, y1, 50, false)
	if list.is_empty():
		label_c(W * 0.5, 180, "There are no listings right now.", NOTE)
	if pages > 1:
		var p := int(v.get("page", 0))
		button(12, H - 54, 80, 26, "< Prev", "go", p > 0, {"cmd": "browse;%d" % (p - 1)})
		label_c(W * 0.5, H - 48, "%d / %d" % [p + 1, pages], GREY)
		button(W - 92, H - 54, 80, 26, "Next >", "go", p + 1 < pages, {"cmd": "browse;%d" % (p + 1)})


## A list of items with icon, name and count; `have` adds the buyer's count.
func _item_rows(list: Array, x: float, y: float, w: float, mult := 1.0, show_have := false) -> float:
	for it in list:
		var t := item_tex(it)
		if t != null:
			hw.ci.draw_texture_rect(t, at(x, y, 32, 32), false)
		var nm := str(it.get("name", ""))
		if int(it.get("enchant", 0)) > 0:
			nm = "+%d %s" % [int(it["enchant"]), nm]
		label(x + 38, y + 2, fit(nm, w - 40), TEXT)
		var need := int(ceil(int(it.get("count", 0)) * mult)) if mult != 1.0 else int(it.get("count", 0))
		label(x + 38, y + 17, "x " + commas(need), GOLD)
		if show_have:
			var have := int(it.get("have", 0))
			label_r(x + w, y + 17, "have " + commas(have), RED if have < need else GREEN)
		y += 36
	return y


func _draw_detail() -> void:
	var partial := bool(v.get("partial", false))
	var total := maxi(int(v.get("total", 1)), 1)
	var own := bool(v.get("own", false))
	var y0 := 64.0
	label(14, y0, "Seller: " + str(v.get("seller", "")), CAPTION)
	if partial:
		label_r(W - 14, y0, "Partial - %s of %s left" % [commas(int(v.get("remaining", 0))), commas(total)], GOLD)
	var y1 := H - 64.0
	label(14, y0 + 20, "On offer", HEAD_C)
	label(266, y0 + 20, "Price (for %s)" % commas(units) if partial else "Price", HEAD_C)
	box(8, y0 + 36, 248, y1 - y0 - 40)
	box(262, y0 + 36, 250, y1 - y0 - 40)
	_item_rows(v.get("offered", []), 14, y0 + 42, 236)
	# The price for `units` units of a partial lot: count / total * units.
	var price: Array = []
	var short := false
	for it in v.get("price", []):
		var p: Dictionary = it.duplicate()
		if partial:
			p["count"] = int(int(it.get("count", 0)) / float(total) * units)
		if int(it.get("have", 0)) < int(p["count"]):
			short = true
		price.append(p)
	_item_rows(price, 268, y0 + 42, 236, 1.0, not own)
	var by := H - 58.0
	button(12, by, 80, 28, "Back", "go", true, {"cmd": "browse;0"})
	if own:
		label(104, by + 7, "This is your listing.", DIM)
		return
	if partial:
		label(104, by + 7, "Amount (max %d):" % int(v.get("remaining", 1)), GREY)
		field(214, by + 3, 70, str(units), "1", "units")
	if short:
		label(296, by - 2, "You don't have", RED)
		label(296, by + 12, "enough to pay.", RED)
	button(W - 132, by, 120, 28, "Buy %d" % units if partial else "Buy", "buy", not short)


func _draw_mine() -> void:
	var list: Array = v.get("listings", [])
	header(10, 62, W - 20)
	label(18, 65, "On offer", TEXT)
	label(216, 65, "Price", TEXT)
	label(356, 65, "Seller", TEXT)
	_list_rows(list, 84, H - 28, 50, true)
	if list.is_empty():
		label_c(W * 0.5, 180, "You have no active listings.", NOTE)


func _draw_sell() -> void:
	var offers: Array = v.get("offers", [])
	var reqs: Array = v.get("requests", [])
	var max_o := int(meta.get("maxOffer", 8))
	var max_r := int(meta.get("maxReq", 5))
	# Two columns: give | want.
	for col in 2:
		var x := 8.0 + col * 254.0
		var list: Array = offers if col == 0 else reqs
		var mx := max_o if col == 0 else max_r
		label(x + 6, 64, ("You give (%d/%d)" if col == 0 else "You want in return (%d/%d)") % [list.size(), mx], HEAD_C)
		box(x, 80, 250, 210)
		var y := 86.0
		for i in list.size():
			if y + 32 > 254:
				label(x + 8, y, "...", DIM)
				break
			var it: Dictionary = list[i]
			var t := item_tex(it)
			if t != null:
				hw.ci.draw_texture_rect(t, at(x + 6, y, 28, 28), false)
			var nm := str(it.get("name", ""))
			if int(it.get("enchant", 0)) > 0:
				nm = "+%d %s" % [int(it["enchant"]), nm]
			label(x + 40, y, fit(nm, 168), TEXT)
			label(x + 40, y + 14, "x " + commas(int(it.get("count", 1))), GOLD)
			button(x + 214, y + 2, 28, 24, "X", "go", true, {"cmd": ("roffer;%d" if col == 0 else "rreq;%d") % i})
			y += 32
		if list.is_empty():
			for l in wrap_lines("Add at least one item to sell (max %d)." % mx if col == 0
					else "Add at least one item you want (max %d)." % mx, 220):
				label(x + 12, y + 4, l, NOTE)
				y += 14
		button(x + 6, 258, 120, 26, "+ Add item", "go", list.size() < mx, {"cmd": "offinv;0" if col == 0 else "reqinv;0"})
	var y2 := 296.0
	var cx := 14.0
	if bool(meta.get("allowPartial", false)):
		checkbox(cx, y2, bool(v.get("partial", false)), "Allow partial buys", "go", {"cmd": "tpartial"})
		cx += 170
	if bool(meta.get("allowAnon", false)):
		checkbox(cx, y2, bool(v.get("anonymous", false)), "List anonymously", "go", {"cmd": "tanon"})
	var fee := bicon(str(meta.get("feeIcon", "etc_adena_i00")))
	label(14, y2 + 22, "Listing fee:", GREY)
	if fee != null:
		hw.ci.draw_texture_rect(fee, at(88, y2 + 20, 16, 16), false)
	var afford := bool(v.get("canAfford", true))
	label(108, y2 + 22, "%s %s%s" % [commas(int(meta.get("feeAmt", 0))), str(meta.get("feeName", "Adena")),
		"" if afford else " - you can't afford it"], TEXT if afford else RED)
	var by := H - 58.0
	if not offers.is_empty() or not reqs.is_empty():
		button(12, by, 90, 28, "Clear", "go", true, {"cmd": "canceldraft"})
	button(W - 152, by, 140, 28, "Create Listing", "create", not offers.is_empty() and not reqs.is_empty() and afford)


func _draw_picker() -> void:
	var view := _view()
	button(12, 62, 80, 24, "< Back", "go", true, {"cmd": "sell"})
	if view == "offinv":
		label(102, 67, "Pick an item to sell", HEAD_C)
	else:
		var inv_mode := view == "reqinv"
		button(102, 62, 120, 24, "From inventory", "go", not inv_mode, {"cmd": "reqinv;0"})
		button(226, 62, 130, 24, "Search all items", "go", inv_mode, {"cmd": "reqfind;0;" + query})
		if not inv_mode:
			field(362, 63, 100, query, "item name", "search")
			button(466, 62, 42, 24, "Find", "search")
	var items: Array = v.get("items", [])
	var cells: Array = []
	for it in items:
		cells.append({"tex": item_tex(it), "count": int(it.get("count", 0)), "enchant": int(it.get("enchant", 0))})
	box(8, 92, PCOLS * CELL + 12, PROWS * CELL + 12)
	grid("pick", 14, 98, PCOLS, PROWS, cells)
	grid_arrows("pick", 14 + PCOLS * CELL + 6, 98, PROWS * CELL)
	if items.is_empty():
		var msg := "You have no tradeable items."
		if view == "reqinv":
			msg = "Your inventory is empty."
		elif view == "reqfind":
			msg = "Type at least 2 characters and search." if query.length() < 2 else "Nothing matches that name."
		label_c(14 + PCOLS * CELL * 0.5, 160, msg, NOTE)
	label(14 + PCOLS * CELL + 30, 100, "Tap an item", DIM)
	label(14 + PCOLS * CELL + 30, 114, "twice to pick", DIM)
	label(14 + PCOLS * CELL + 30, 128, "it.", DIM)
	var pages := int(v.get("totalPages", 1))
	if pages > 1:
		var p := int(v.get("page", 0))
		var cmd := view + ";%d" + (";" + query if view == "reqfind" else "")
		var py := 98.0 + PROWS * CELL + 18.0
		button(12, py, 80, 26, "< Prev", "go", p > 0, {"cmd": cmd % (p - 1)})
		label_c(14 + PCOLS * CELL * 0.5, py + 6, "%d / %d" % [p + 1, pages], GREY)
		button(PCOLS * CELL - 66, py, 80, 26, "Next >", "go", p + 1 < pages, {"cmd": cmd % (p + 1)})
	if not sel.is_empty():
		var i := int(sel["i"])
		if i < items.size():
			var it: Dictionary = items[i]
			var tip := it if view == "offinv" else {"id": it.get("id"), "name": it.get("name")}
			draw_item_tip(tip, "Tap again to %s" % ("sell it" if view == "offinv" else "ask for it"))
		else:
			sel = {}


const HEAD_C := Color8(230, 220, 190)
