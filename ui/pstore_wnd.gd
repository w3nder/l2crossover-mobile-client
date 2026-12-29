extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Player private stores (the desktop's PrivateShopWnd): one window, four
## modes. Spec: mobile_client/docs_privstore_spec.md (retail
## PrivateShopWnd.uc + the clean server).
##
##   sell_list  setting up our sell (or package) store  (0xA0 -> 0x31)
##   buy_list   setting up our buy store                (0xBD -> 0x9A)
##   buy        buying from someone's sell store        (0xA1 -> 0x83)
##   sell       selling to someone's buy store          (0xBE -> 0x9F)
##
## 506 x 402: the source grid on the left, the list / basket on the right
## (6 x 7 each), Adena, the weight gauge, the total. Set-up modes have
## Message / Abort / Start; customers only Confirm (and the X).
##
## Moving (the desktop's double-click): a tap selects, a second tap moves.
## Setting up asks the price first (sys 322 / 585), warns when it is far
## from the shops' price (569) and refuses 100 billion or more (1369), then
## asks how many for a stack (72 / 570). A package store moves as a whole
## (a partial package buy gets a player punished). Counts are clamped to
## the stack. OK sends and closes; X / Abort in a set-up mode also closes
## the store (the quit packet), a customer's X sends nothing.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const W := 506.0
const H := 402.0
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const MAX_PRICE := 99999999999      # sys 1369 at 100 billion
const MSG_LEN := 29

var hw = null
var open := false
var pos := Vector2(-1, -1)
var mode := "buy"
var package := false
var owner := 0                         # the store's object id (customers)
var owner_name := ""
var adena := 0
var top: Array = []                    # [{it, price?, default, want?}]
var bot: Array = []                    # [{it, count, price, default}]
var sel := {}
var scroll := {"top": 0.0, "bot": 0.0}
var max_sell := 3
var max_buy := 4
var me: Dictionary = {}
var inv: Dictionary = {}
## A warning box: {"text", "confirm": bool, "then": Dictionary}.
var notice := {}
## The Message box (the store's sign): open, the text being typed.
var msg_open := false
var msg_text := ""
var my_msgs := {}                      # kind -> our last sign (main.gd keeps it)
var _tooltip := Tooltip.new()
var _hits: Array = []
var _sel_cell := Rect2()


# ------------------------------------------------------------------ model

func on_open(m: String, d: Dictionary) -> void:
	mode = m
	package = bool(d.get("package", false))
	owner = int(d.get("oid", 0))
	adena = int(d.get("adena", 0))
	top = d["top"]
	bot = d["bot"]
	sel = {}
	scroll = {"top": 0.0, "bot": 0.0}
	notice = {}
	msg_open = false
	pos = Vector2(-1, -1)
	open = true


func setup() -> bool:
	return mode == "sell_list" or mode == "buy_list"


## Close. X / Back / Abort in a set-up mode closes the store too.
func close(net: Node, quit := false) -> void:
	if open and quit and setup() and net != null:
		net.send_store_quit(mode == "buy_list")
	open = false
	msg_open = false
	notice = {}
	sel = {}


func stackable(id: int) -> bool:
	var ct := int(_tooltip.tip(id).get("ct", 0))
	return ct == 2 or ct == 3 or id == 57


func weight_of(id: int) -> int:
	return int(_tooltip.tip(id).get("w", 0))


func total() -> int:
	var n := 0
	for b in bot:
		n += int(b["price"]) * int(b["count"])
	return n


func _cnt(e: Dictionary) -> int:
	return int(e["it"].get("count", 1))


## IsProperPrice: far from the shops' price (the packet's default = the
## reference price x 2) asks first.
static func improper(price: int, dflt: int) -> bool:
	return dflt > 0 and (price <= dflt / 5 or price >= dflt * 5)


func _same(a: Dictionary, b: Dictionary) -> bool:
	if mode == "buy" or mode == "sell_list":
		return int(a["object_id"]) == int(b["object_id"])
	return int(a["item_id"]) == int(b["item_id"]) and int(a.get("enchant", 0)) == int(b.get("enchant", 0))


## Top -> bottom: n pieces at `price` (set-up modes) or the listed price.
func move_down(i: int, n: int, price := -1) -> void:
	if i >= top.size():
		return
	var e: Dictionary = top[i]
	var id := int(e["it"]["item_id"])
	if mode == "buy_list":
		# The catalogue keeps its items; a wish is added (or replaced).
		if stackable(id):
			for b in bot:
				if int(b["it"]["item_id"]) == id:
					b["price"] = price
					b["count"] = int(b["count"]) + n
					return
			if bot.size() + 1 > max_buy:
				notice = {"text": "Incorrect item count."}
				return
			bot.append({"it": e["it"].duplicate(), "count": n, "price": price, "default": int(e.get("default", 0))})
		else:
			for k in range(bot.size() - 1, -1, -1):
				if int(bot[k]["it"]["item_id"]) == id:
					bot.remove_at(k)
			if bot.size() + n > max_buy:
				notice = {"text": "Incorrect item count."}
				return
			for k in n:
				bot.append({"it": e["it"].duplicate(), "count": 1, "price": price, "default": int(e.get("default", 0))})
		return
	var have := maxi(_cnt(e), 1)
	n = clampi(n, 1, have)
	var p := price if price >= 0 else int(e.get("price", 0))
	var merged := false
	if stackable(id):
		for b in bot:
			if _same(b["it"], e["it"]):
				b["count"] = int(b["count"]) + n
				if mode == "sell_list":
					b["price"] = p
				merged = true
				break
	if not merged:
		var c: Dictionary = e.duplicate()
		c["it"] = e["it"].duplicate()
		c["count"] = n
		c["price"] = p
		bot.append(c)
	if n >= have:
		top.remove_at(i)
		sel = {}
	else:
		e["it"]["count"] = have - n


## Bottom -> top: n pieces go back (a wish list just shrinks).
func move_up(i: int, n: int) -> void:
	if i >= bot.size():
		return
	var b: Dictionary = bot[i]
	n = clampi(n, 1, int(b["count"]))
	if mode != "buy_list":
		var back := false
		if stackable(int(b["it"]["item_id"])):
			for e in top:
				if _same(e["it"], b["it"]):
					e["it"]["count"] = _cnt(e) + n
					back = true
					break
		if not back:
			var e: Dictionary = b.duplicate()
			e["it"] = b["it"].duplicate()
			e["it"]["count"] = n
			e.erase("count")
			top.append(e)
	if n >= int(b["count"]):
		bot.remove_at(i)
		sel = {}
	else:
		b["count"] = int(b["count"]) - n


## A package store moves as a whole, either way.
func _move_all(down: bool) -> void:
	if down:
		while not top.is_empty():
			move_down(0, _cnt(top[0]))
	else:
		while not bot.is_empty():
			move_up(0, int(bot[0]["count"]))
	sel = {}


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - Vector2(W, H) * u) * 0.5).floor()
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func _grid(screen: Vector2, g: String) -> Rect2:
	var x := 11.0 if g == "top" else 261.0
	return Rect2(rect(screen).position + Vector2(x - 1.0, 56) * hw.u, Vector2(216, 252) * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open or not notice.is_empty() or msg_open:
		return ""
	if title_rect(screen).has_point(p):
		return "move"
	for g in ["top", "bot"]:
		if _grid(screen, g).has_point(p):
			return g
	return ""


func drag(screen: Vector2, kind: String, d: Vector2) -> void:
	if kind == "move":
		move_by(screen, d)
		return
	var n: int = (top if kind == "top" else bot).size()
	var most := maxf(ceili(n / 6.0) * 36.0 - 252.0, 0.0)
	scroll[kind] = clampf(float(scroll[kind]) - d.y / hw.u, 0.0, most)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "ps", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. May return {"amount": {...}} (the number pad) or {"keyboard": on}.
func act(a: Dictionary, net: Node) -> Dictionary:
	match str(a["id"]):
		"close":
			close(net, true)
		"abort":
			close(net, true)
		"cell":
			var g := str(a["grid"])
			var i := int(a["i"])
			if sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
				return _second_tap(g, i)
			sel = {"grid": g, "i": i}
		"tip":
			sel = {}
		"ok":
			return _ok(net, false)
		"msg":
			msg_open = true
			msg_text = str(my_msgs.get(_sign_kind(), ""))
			return {"keyboard": true}
		"msg_type":
			return {"keyboard": true}
		"msg_ok":
			net.send_store_msg(_sign_kind(), msg_text.left(MSG_LEN))
			my_msgs[_sign_kind()] = msg_text.left(MSG_LEN)
			msg_open = false
			return {"keyboard": false}
		"msg_cancel":
			msg_open = false
			return {"keyboard": false}
		"notice_ok":
			var then: Dictionary = notice.get("then", {})
			notice = {}
			if not then.is_empty():
				return _continue(then, net)
		"notice_cancel":
			notice = {}
	return {}


func _sign_kind() -> int:
	if mode == "buy_list":
		return 3
	return 8 if package else 1


func _second_tap(g: String, i: int) -> Dictionary:
	if package and mode == "buy":
		_move_all(g == "top")
		return {}
	var list: Array = top if g == "top" else bot
	if i >= list.size():
		return {}
	var e: Dictionary = list[i]
	var id := int(e["it"]["item_id"])
	var name := str(InventoryWnd.item_info(id)[0])
	if g == "top":
		if mode == "sell" and _cnt(e) <= 0:
			return {}             # nothing of ours matches that wish
		if setup():
			var dflt := int(e.get("default", 0))
			var ask := "Please decide on the sales price." if mode == "sell_list" else "Select the purchasing price"
			return {"amount": {"title": ask, "most": MAX_PRICE + 1, "first": maxi(dflt / 2, 1), "all": false,
				"ps": {"step": "price", "i": i}}}
		if stackable(id) and _cnt(e) > 1:
			return {"amount": {"title": "How much %s(s) do you wish to move?" % name, "most": _cnt(e),
				"first": _cnt(e), "all": true, "ps": {"step": "count_down", "i": i}}}
		move_down(i, _cnt(e))
		return {}
	var n := int(e["count"])
	if stackable(id) and n > 1:
		var t := "How many %s(s) do you want to purchase?" % name if mode == "buy_list" \
			else "How much %s(s) do you wish to move?" % name
		return {"amount": {"title": t, "most": n, "first": n, "all": true, "ps": {"step": "count_up", "i": i}}}
	move_up(i, n)
	return {}


## The number pad's OK. May chain the next question.
func amount_ok(p: Dictionary, n: int, net: Node) -> Dictionary:
	if n <= 0:
		return {}
	var i := int(p["i"])
	match str(p["step"]):
		"price":
			if n > MAX_PRICE:
				notice = {"text": "You've exceeded the maximum."}
				return {}
			var then := {"step": "after_price", "i": i, "price": n}
			if i < top.size() and improper(n, int(top[i].get("default", 0))):
				notice = {"text": "Caution -- this item's price greatly differs from non-player run shops. Do you wish to continue?",
					"confirm": true, "then": then}
				return {}
			return _continue(then, net)
		"count_down":
			if mode == "sell" and i < top.size() and n > int(top[i].get("want", n)):
				notice = {"text": "You have exceeded the quantity that can be inputted."}
				return {}
			move_down(i, n, int(p.get("price", -1)))
		"count_up":
			move_up(i, n)
	return {}


## After the price (and its warning): how many, or move it.
func _continue(then: Dictionary, net: Node) -> Dictionary:
	match str(then["step"]):
		"after_price":
			var i := int(then["i"])
			if i >= top.size():
				return {}
			var e: Dictionary = top[i]
			var id := int(e["it"]["item_id"])
			var name := str(InventoryWnd.item_info(id)[0])
			var price := int(then["price"])
			if mode == "buy_list":
				var most := clampi(adena / maxi(price, 1), 1, 999999999)
				return {"amount": {"title": "How many %s(s) do you want to purchase?" % name, "most": most,
					"first": 1, "all": true, "ps": {"step": "count_down", "i": i, "price": price}}}
			if stackable(id) and _cnt(e) > 1:
				return {"amount": {"title": "How much %s(s) do you wish to move?" % name, "most": _cnt(e),
					"first": _cnt(e), "all": true, "ps": {"step": "count_down", "i": i, "price": price}}}
			move_down(i, _cnt(e), price)
		"final":
			_send(net)
	return {}


## OK / Start. Customers are warned once about a far-off price (569).
func _ok(net: Node, _checked: bool) -> Dictionary:
	if setup():
		if bot.is_empty():
			close(net, true)       # Start with nothing = the server cancels the store
			return {}
		_send(net)
		return {}
	if bot.is_empty():
		return {}
	for b in bot:
		if improper(int(b["price"]), int(b.get("default", 0))):
			notice = {"text": "Caution -- this item's price greatly differs from non-player run shops. Do you wish to continue?",
				"confirm": true, "then": {"step": "final"}}
			return {}
	_send(net)
	return {}


func _send(net: Node) -> void:
	var l := []
	match mode:
		"sell_list":
			for b in bot:
				l.append([int(b["it"]["object_id"]), int(b["count"]), int(b["price"])])
			net.send_store_set_sell(package, l)
		"buy_list":
			for b in bot:
				l.append([int(b["it"]["item_id"]), int(b["count"]), int(b["price"])])
			net.send_store_set_buy(l)
		"buy":
			for b in bot:
				l.append([int(b["it"]["object_id"]), int(b["count"]), int(b["price"])])
			net.send_store_buy(owner, l)
		"sell":
			for b in bot:
				l.append([int(b["it"]["object_id"]), int(b["it"]["item_id"]), int(b["count"]), int(b["price"])])
			net.send_store_sell(owner, l)
	open = false
	sel = {}


# ------------------------------------------------------------------- draw

func title() -> String:
	match mode:
		"sell_list":
			return "Private Store - Sell(Package Sale)" if package else "Private Store(Sell)"
		"buy_list":
			return "Private Store(Buy)"
		"buy":
			return "Private Store - Sell(Package Sale)" if package else "Private Store(Sell) - " + owner_name
	return "Private Store(Buy) - " + owner_name


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, title())
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	var heads := {"sell_list": ["Inventory", "Items on Sale"], "buy_list": ["Inventory", "Wish List"],
		"buy": ["Items on Sale", "Purchase List"], "sell": ["For Sale", "Items on Sale"]}
	hw.label(o, 12, 36, heads[mode][0], TEXT)
	hw.label(o, 261, 36, heads[mode][1], TEXT)
	if setup():
		hw.label_r(o, 499, 36, "(%d/%d)" % [bot.size(), max_sell if mode == "sell_list" else max_buy], GREY)
	for x in [6.0, 256.0]:
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(x, 51) * u, Vector2(243, 263) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, o, "top")
	_draw_grid(screen, o, "bot")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 319) * u, Vector2(493, 48) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 327, "Adena", TEXT)
	for b in [[116.0, 329.0, "Icon_DF_Common_Adena"], [117.0, 348.0, "Icon_DF_Common_Weight"],
			[362.0, 329.0, "Icon_DF_Common_Adena"]]:
		var t := UI.tex(CT + str(b[2]))
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(o + Vector2(float(b[0]), float(b[1])) * u, Vector2(18, 13) * u),
				Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(137, 326) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 244, 329, _commas(adena), TEXT)
	var top_load := float(me.get("max_load", 0))
	var load := float(me.get("load", 0))
	if mode == "buy" or mode == "buy_list":
		for b in bot:
			load += weight_of(int(b["it"]["item_id"])) * int(b["count"])
	hw.gauge_pct(o, Rect2(137, 348, 110, 13), "Weight", load / top_load if top_load > 0.0 else 0.0)
	hw.label(o, 260, 327, "Price", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(383, 326) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	var tot := total()
	var short := (mode == "buy" or mode == "buy_list") and tot > adena
	hw.label_r(o, 490, 329, _commas(tot), Color8(255, 120, 120) if short else TEXT)
	hw.label(o, 260, 348, "Tap an item twice to move it", Color8(130, 130, 130))
	if setup():
		_button(o, Rect2(4, 370, 103, 27), "Message", true, "msg")
		_button(o, Rect2(149, 370, 103, 27), "Abort", true, "abort")
		_button(o, Rect2(254, 370, 103, 27), "Start", true, "ok")
	else:
		_button(o, Rect2(254, 370, 103, 27), "Confirm", not bot.is_empty(), "ok")
	_draw_tip(screen)
	if msg_open:
		_draw_msg(screen)
	elif not notice.is_empty():
		_draw_notice(screen)


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


func _clip(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2, tint := Color.WHITE) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0 or t == null:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k), tint)


func _draw_grid(screen: Vector2, o: Vector2, g: String) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var gr := _grid(screen, g)
	var items: Array = top if g == "top" else bot
	var sy := float(scroll[g])
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	for rr in maxi(ceili(items.size() / 6.0), 7):
		for c in 6:
			_clip(slot, Rect2(gr.position + Vector2(c * 36.0, rr * 36.0 - sy) * u, Vector2(36, 36) * u),
				Rect2(0, 0, 36, 36), gr)
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	var fs: int = hw.font.px(u)
	for i in items.size():
		var cell := Rect2(gr.position + Vector2((i % 6) * 36.0 + 1.0, (i / 6) * 36.0 + 1.0 - sy) * u, Vector2(32, 32) * u)
		if not cell.intersects(gr):
			continue
		var e: Dictionary = items[i]
		var n := int(e["count"]) if g == "bot" else _cnt(e)
		# A wish we hold none of (selling to a buy store): greyed, stays put.
		var off := g == "top" and mode == "sell" and n <= 0
		var t := InventoryWnd.icon(int(e["it"]["item_id"]))
		if t != null:
			_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()), gr, Color(0.4, 0.4, 0.4) if off else Color.WHITE)
		if n > 1 and gr.encloses(cell):
			var s := _commas(n) if n < 100000 else "%dK" % (n / 1000)
			var w: float = hw.font.width(s, fs)
			hw.font.text(ci, s, (cell.end - Vector2(w + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE)
		if sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
			_sel_cell = cell
			if frame != null:
				_clip(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34), gr)
		_hit(cell.intersection(gr), "cell", {"grid": g, "i": i})
	if items.is_empty() and g == "top":
		hw.label_c(o, 119, 176, "Nothing here.", Color8(150, 150, 150))


## The selected item's tooltip with its price (and, selling to a buy
## store, the wanted quantity).
func _draw_tip(screen: Vector2) -> void:
	if sel.is_empty():
		return
	var items: Array = top if sel["grid"] == "top" else bot
	var i := int(sel["i"])
	if i >= items.size():
		sel = {}
		return
	var e: Dictionary = items[i]
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	var it: Dictionary = e["it"].duplicate()
	if sel["grid"] == "bot":
		it["count"] = e["count"]
	_tooltip.build(it, inv)
	if e.has("price") and not (setup() and sel["grid"] == "top"):
		if mode == "sell" and sel["grid"] == "top":
			_tooltip._option("Price", "For Each %s Adena" % _commas(int(e["price"])))
			if int(e.get("want", 0)) > 0:
				_tooltip._option("Quantity", _commas(int(e["want"])))
		else:
			_tooltip._option("Price", "%s Adena" % _commas(int(e["price"])))
	_tooltip._text("Tap again to move it", Color8(130, 130, 130), true, 6)
	var laid: Dictionary = _tooltip.layout(_tooltip.list, hw.font, fs, u)
	var sz: Vector2 = laid["size"] * u
	var at := Vector2(_sel_cell.end.x + 4.0 * u, _sel_cell.position.y)
	if at.x + sz.x > screen.x:
		at.x = _sel_cell.position.x - 4.0 * u - sz.x
	at.x = clampf(at.x, 0.0, maxf(screen.x - sz.x, 0.0))
	at.y = clampf(at.y, 0.0, maxf(screen.y - sz.y, 0.0))
	_tooltip.draw(hw.ci, at.floor(), laid, hw.font, fs, u, hw)
	_hit(Rect2(at, sz), "tip")


func _box(screen: Vector2, w: float, h: float) -> Rect2:
	var u: float = hw.u
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(w, h) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	return r


func _draw_notice(screen: Vector2) -> void:
	var u: float = hw.u
	var lines := _wrap(str(notice["text"]), 280.0)
	var n := mini(lines.size(), 4)
	var r := _box(screen, 300, 50 + n * 15)
	for k in n:
		hw.label_c(r.position, 150, 12 + k * 15, str(lines[k]), TEXT)
	var by := 18.0 + n * 15.0
	if bool(notice.get("confirm", false)):
		for b in [[55.0, "OK", "notice_ok"], [165.0, "Cancel", "notice_cancel"]]:
			var br := Rect2(r.position + Vector2(float(b[0]), by) * u, Vector2(80, 24) * u)
			hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
			hw.label_c(r.position, float(b[0]) + 40, by + 5, str(b[1]), CAPTION)
			_hit(br.grow(4.0 * u), str(b[2]))
	else:
		var br := Rect2(r.position + Vector2(110, by) * u, Vector2(80, 24) * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(r.position, 150, by + 5, "OK", CAPTION)
		_hit(br.grow(4.0 * u), "notice_cancel")


## "Please enter your private store display message." (29 characters).
func _draw_msg(screen: Vector2) -> void:
	var u: float = hw.u
	var r := _box(screen, 300, 104)
	var o := r.position
	hw.label_c(o, 150, 12, "Please enter your private store display message.", TEXT)
	var field := Rect2(o + Vector2(20, 34) * u, Vector2(260, 22) * u)
	hw.split9(CT + "GroupBox_DF_Text", field, [2, 6, 8], [2, 6, 8])
	hw.label(o, 26, 38, msg_text if msg_text != "" else "(tap to type)", TEXT if msg_text != "" else GREY)
	_hit(field, "msg_type")
	for b in [[55.0, "OK", "msg_ok"], [165.0, "Cancel", "msg_cancel"]]:
		var br := Rect2(o + Vector2(float(b[0]), 68) * u, Vector2(80, 24) * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, float(b[0]) + 40, 73, str(b[1]), CAPTION)
		_hit(br.grow(4.0 * u), str(b[2]))


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
	var out := []
	var line := ""
	for word in s.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / hw.u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
	if line != "":
		out.append(line)
	return out


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
