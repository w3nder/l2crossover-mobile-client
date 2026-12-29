extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The NPC shop (the desktop's ShopWnd, "Store"): Buy, Sell and Refund tabs
## of one window. Spec: mobile_client/docs_shop_spec.md (live interface.xdat
## + ShopWnd.uc + the clean server's BuyList / ExBuySellList).
##
## 508 x 435: the tab strip; left, the merchant's goods (Buy), your
## sellable items (Sell) or what you sold here (Refund), 6 x 7 cells; right,
## the basket ("Purchase List" / "Items on Sale" / "Refund List"); Adena,
## the weight gauge (with the basket's weight), Price; OK (Buy / Sell /
## Refund) and Cancel.
##
## Moving (the desktop's double-click): a tap selects an item and shows its
## tooltip with the price; a second tap on it moves it across - one piece of
## a non-stackable, or, for a stack, as many as the number pad says ("How
## much ... do you wish to move?"). Switching tabs empties the basket back.
##
## OK checks a limited stock (sys 1338) and the adena (sys 279) and sends
## RequestBuyItem 0x40 / RequestSellItem 0x37 / RequestRefundItem D0:75; the
## server's fresh ExBuySellList (done = 1) closes the window. A refusal (sys
## 422 / 129 / 279 / 1036 / 403) sends no list: the request is let go so OK
## works again. Closing sends RequestBuySellUIClose D0:76.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const W := 508.0
const H := 435.0
const TABS := ["Buy", "Sell", "Refund"]
const HEADS := ["Purchase List", "Items on Sale", "Refund List"]
const PRICES := ["Price", "Price", "Refund Amount"]
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const REFUSALS := [422, 129, 279, 1036, 403]

var hw = null
var open := false
var pos := Vector2(-1, -1)
var mode := 0                    # 0 buy, 1 sell, 2 refund
var sell_next := false           # GM Shop > Sell Items: the next BuyList opens on Sell
var list_id := 0
var adena := 0
var top := [[], [], []]          # per mode: [{it, price, index?}]
var basket := [[], [], []]       # per mode: [{it, count, price, src}]
var sel := {}                    # {"grid": "top"/"bot", "i"}
var scroll := {"top": 0.0, "bot": 0.0}
var pending := false             # a request is out (the desktop's m_isCompleteTransaction)
var notice := ""                 # a warning box (sys 1338 / 279)
var me: Dictionary = {}          # main.gd's me (load / max_load)
var inv: Dictionary = {}
var _tooltip := Tooltip.new()
var _hits: Array = []


# ------------------------------------------------------------------ model

## BuyList (FE:B7 kind 0): the merchant's goods; the window opens on Buy.
func on_buy(d: Dictionary) -> void:
	list_id = int(d["list_id"])
	adena = int(d["adena"])
	top[0] = d["items"]
	for m in 3:
		basket[m] = []
	mode = 1 if sell_next else 0
	sell_next = false
	sel = {}
	scroll = {"top": 0.0, "bot": 0.0}
	pending = false
	notice = ""
	open = true


## ExBuySellList (FE:B7 kind 1): the sell and refund lists; done = 1 is the
## answer to our request - the deal is made, the window closes.
func on_sell(d: Dictionary, net: Node) -> void:
	top[1] = d["sell"]
	top[2] = d["refund"]
	if int(d["done"]) == 1 and pending:
		pending = false
		close(net)
	elif int(d["done"]) == 1:
		basket[1] = []
		basket[2] = []


## A system message: a refusal lets the request go.
func on_sysmsg(id: int) -> void:
	if pending and REFUSALS.has(id):
		pending = false


func close(net: Node) -> void:
	if open and net != null:
		net.send_shop_close()
	open = false
	sel = {}
	notice = ""


func stackable(id: int) -> bool:
	var ct := int(_tooltip.tip(id).get("ct", 0))
	return ct == 2 or ct == 3 or id == 57


func weight_of(id: int) -> int:
	return int(_tooltip.tip(id).get("w", 0))


func total() -> int:
	var n := 0
	for b in basket[mode]:
		n += int(b["price"]) if mode == 2 else int(b["price"]) * int(b["count"])
	return n


func basket_weight() -> int:
	if mode == 1:
		return 0
	var n := 0
	for b in basket[mode]:
		n += weight_of(int(b["it"]["item_id"])) * int(b["count"])
	return n


## The top entry i's count as a stack (Sell: the stack; Buy: the stock, 0 =
## unlimited).
func _top_count(i: int) -> int:
	return int(top[mode][i]["it"].get("count", 0))


## Top -> basket: n pieces (Buy adds, Sell moves, Refund moves the entry).
func move_down(i: int, n: int) -> void:
	var e: Dictionary = top[mode][i]
	var id := int(e["it"]["item_id"])
	match mode:
		0:
			if stackable(id):
				for b in basket[0]:
					if int(b["it"]["item_id"]) == id:
						b["count"] = int(b["count"]) + n
						return
				basket[0].append({"it": e["it"], "count": n, "price": e["price"]})
			else:
				basket[0].append({"it": e["it"], "count": 1, "price": e["price"]})
		1:
			var have := _top_count(i)
			n = clampi(n, 1, have)
			var found := false
			for b in basket[1]:
				if int(b["it"]["item_id"]) == id and stackable(id):
					b["count"] = int(b["count"]) + n
					found = true
			if not found:
				basket[1].append({"it": e["it"].duplicate(), "count": n, "price": e["price"]})
			if n >= have:
				top[1].remove_at(i)
				sel = {}
			else:
				e["it"]["count"] = have - n
		2:
			basket[2].append({"it": e["it"], "count": int(e["it"].get("count", 1)), "price": e["price"],
				"index": e["index"]})
			top[2].remove_at(i)
			sel = {}


## Basket -> top: n pieces leave the basket (Sell / Refund give them back).
func move_up(i: int, n: int) -> void:
	var b: Dictionary = basket[mode][i]
	var id := int(b["it"]["item_id"])
	n = clampi(n, 1, int(b["count"]))
	if mode == 1:
		var back := false
		for e in top[1]:
			if int(e["it"]["item_id"]) == id and stackable(id):
				e["it"]["count"] = int(e["it"].get("count", 0)) + n
				back = true
		if not back:
			var it: Dictionary = b["it"].duplicate()
			it["count"] = n
			top[1].append({"it": it, "price": b["price"]})
	elif mode == 2:
		top[2].append({"it": b["it"], "price": b["price"], "index": b["index"]})
		n = int(b["count"])
	if n >= int(b["count"]):
		basket[mode].remove_at(i)
		sel = {}
	else:
		b["count"] = int(b["count"]) - n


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
	var x := 12.0 if g == "top" else 262.0
	return Rect2(rect(screen).position + Vector2(x, 82) * hw.u, Vector2(216, 252) * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open or notice != "":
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
	var n: int = (top[mode] if kind == "top" else basket[mode]).size()
	var most := maxf(ceili(n / 6.0) * 36.0 - 252.0, 0.0)
	scroll[kind] = clampf(float(scroll[kind]) - d.y / hw.u, 0.0, most)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "sh", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns {"amount": {...}} when a stack needs the number pad.
func act(a: Dictionary, net: Node) -> Dictionary:
	var out := {}
	match str(a["id"]):
		"close", "cancel":
			close(net)
		"tab":
			var m := int(a["i"])
			if m == mode:
				return out
			# The basket being left goes back.
			while not basket[mode].is_empty():
				move_up(0, int(basket[mode][0]["count"]))
			mode = m
			sel = {}
			scroll = {"top": 0.0, "bot": 0.0}
		"cell":
			var g := str(a["grid"])
			var i := int(a["i"])
			if sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
				out = _move(g, i)
			else:
				sel = {"grid": g, "i": i}
		"tip":
			sel = {}
		"ok":
			_ok(net)
		"notice":
			notice = ""
	return out


## The second tap: move it, or ask how many first.
func _move(g: String, i: int) -> Dictionary:
	if g == "top":
		var e: Dictionary = top[mode][i]
		var id := int(e["it"]["item_id"])
		var cnt := _top_count(i)
		if mode != 2 and stackable(id) and cnt != 1:
			var most := cnt if mode == 1 else (cnt if cnt > 0 else maxi(adena / maxi(int(e["price"]), 1), 1))
			return {"amount": {"title": "How much %s(s) do you wish to move?" % InventoryWnd.item_info(id)[0],
				"most": clampi(most, 1, 999999), "first": 1 if mode == 0 else cnt,
				"shop": {"grid": g, "i": i}}}
		move_down(i, 1 if mode != 1 else maxi(cnt, 1))
	else:
		var b: Dictionary = basket[mode][i]
		var id := int(b["it"]["item_id"])
		if mode != 2 and stackable(id) and int(b["count"]) != 1:
			return {"amount": {"title": "How much %s(s) do you wish to move?" % InventoryWnd.item_info(id)[0],
				"most": int(b["count"]), "first": int(b["count"]), "shop": {"grid": g, "i": i}}}
		move_up(i, int(b["count"]))
	return {}


## The number pad's OK.
func amount_ok(p: Dictionary, n: int) -> void:
	if n <= 0:
		return
	var i := int(p["i"])
	if str(p["grid"]) == "top":
		if i < top[mode].size():
			move_down(i, n)
	elif i < basket[mode].size():
		move_up(i, n)


func _ok(net: Node) -> void:
	if pending or basket[mode].is_empty():
		return
	if mode == 0:
		# A limited stock may not be exceeded; the adena must do.
		var want := {}
		for b in basket[0]:
			var id := int(b["it"]["item_id"])
			want[id] = int(want.get(id, 0)) + int(b["count"])
		for e in top[0]:
			var stock := int(e["it"].get("count", 0))
			if stock > 0 and int(want.get(int(e["it"]["item_id"]), 0)) > stock:
				notice = "You have exceeded the maximum amount that may be transferred at one time."
				return
		if total() > adena:
			notice = "You do not have enough adena."
			return
		var l := []
		for b in basket[0]:
			l.append([int(b["it"]["item_id"]), int(b["count"])])
		net.send_shop_buy(list_id, l)
	elif mode == 1:
		var l := []
		for b in basket[1]:
			l.append([int(b["it"]["object_id"]), int(b["it"]["item_id"]), int(b["count"])])
		net.send_shop_sell(list_id, l)
	else:
		var l := []
		for b in basket[2]:
			l.append(int(b["index"]))
		net.send_shop_refund(list_id, l)
	pending = true


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Store")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(1, 31) * u, Vector2(506, 368) * u), [9, 25, 32], [24, 33, 64])
	for i in 3:
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == mode else "Tab_DF_Tab_Unselected"))
		var p := o + Vector2(9 + 63 * i, 31) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(47, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(55, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, 9 + 63 * i + 31.5, 36, TABS[i], TEXT if i == mode else GREY)
		_hit(Rect2(p, Vector2(63, 23) * u), "tab", {"i": i})
	hw.label(o, 262, 61, HEADS[mode], TEXT)
	for g in [["top", 7.0], ["bot", 257.0]]:
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(float(g[1]), 76) * u, Vector2(243, 263) * u), [2, 6, 8], [2, 6, 8])
		_draw_grid(screen, o, str(g[0]))
	# Adena, weight, price.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(7, 344) * u, Vector2(493, 48) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 15, 352, "Adena", TEXT)
	for b in [[117.0, 354.0, "Icon_DF_Common_Adena"], [118.0, 373.0, "Icon_DF_Common_Weight"], [363.0, 353.0, "Icon_DF_Common_Adena"]]:
		var t := UI.tex(CT + str(b[2]))
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(o + Vector2(float(b[0]), float(b[1])) * u, Vector2(18, 13) * u), Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(138, 351) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 245, 354, _commas(adena), TEXT)
	var top_load := float(me.get("max_load", 0))
	var load := float(me.get("load", 0)) + basket_weight()
	hw.gauge_pct(o, Rect2(138, 373, 110, 13), "Weight", load / top_load if top_load > 0.0 else 0.0)
	hw.label(o, 261, 352, PRICES[mode], TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(384, 351) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	var tot := total()
	hw.label_r(o, 491, 354, _commas(tot), Color8(255, 120, 120) if mode == 0 and tot > adena else TEXT)
	hw.label(o, 262, 373, "Tap an item twice to move it", Color8(130, 130, 130))
	_button(o, Rect2(168, 403, 85, 27), TABS[mode], not basket[mode].is_empty() and not pending, "ok")
	_button(o, Rect2(255, 403, 85, 27), "Cancel", true, "cancel")
	_draw_tip(screen)
	if notice != "":
		_draw_notice(screen)


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


func _clip(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0 or t == null:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k))


var _sel_cell := Rect2()

func _draw_grid(screen: Vector2, o: Vector2, g: String) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var gr := _grid(screen, g)
	var items: Array = top[mode] if g == "top" else basket[mode]
	var sy := float(scroll[g])
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var rows := maxi(ceili(items.size() / 6.0), 7)
	for rr in rows:
		for c in 6:
			_clip(slot, Rect2(gr.position + Vector2(c * 36.0, rr * 36.0 - sy) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36), gr)
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	var fs: int = hw.font.px(u)
	for i in items.size():
		var cell := Rect2(gr.position + Vector2((i % 6) * 36.0 + 1.0, (i / 6) * 36.0 + 1.0 - sy) * u, Vector2(32, 32) * u)
		if not cell.intersects(gr):
			continue
		var e: Dictionary = items[i]
		var id := int(e["it"]["item_id"])
		var t := InventoryWnd.icon(id)
		if t != null:
			_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()), gr)
		# Counts: the basket's pieces; on the left a stack (Sell / Refund)
		# or a limited stock (Buy).
		var n := int(e["count"]) if g == "bot" else int(e["it"].get("count", 0))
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
		hw.label_c(o, 120, 200, "Nothing here.", Color8(150, 150, 150))


## The selected item's tooltip with its price row.
func _draw_tip(screen: Vector2) -> void:
	if sel.is_empty():
		return
	var items: Array = top[mode] if sel["grid"] == "top" else basket[mode]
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
	elif mode == 0:
		it["count"] = 1
	_tooltip.build(it, inv)
	if mode == 1:
		_tooltip._option("Price", "For Each %s Adena" % _commas(int(e["price"])))
	else:
		_tooltip._option("Price", "%s Adena" % _commas(int(e["price"])))
	_tooltip._text("Tap again to move it", Color8(130, 130, 130), true, 6)
	var laid: Dictionary = _tooltip.layout(_tooltip.list, hw.font, fs, u)
	var size: Vector2 = laid["size"] * u
	var at := Vector2(_sel_cell.end.x + 4.0 * u, _sel_cell.position.y)
	if at.x + size.x > screen.x:
		at.x = _sel_cell.position.x - 4.0 * u - size.x
	at.x = clampf(at.x, 0.0, maxf(screen.x - size.x, 0.0))
	at.y = clampf(at.y, 0.0, maxf(screen.y - size.y, 0.0))
	_tooltip.draw(hw.ci, at.floor(), laid, hw.font, fs, u, hw)
	_hit(Rect2(at, size), "tip")


func _draw_notice(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(260, 96) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var lines := _wrap(notice, 240.0)
	for k in mini(lines.size(), 2):
		hw.label_c(r.position, 130, 12 + k * 15, str(lines[k]), TEXT)
	var b := Rect2(r.position + Vector2(90, 56) * u, Vector2(80, 26) * u)
	hw.split9(CT + "Button_DF", b, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 130, 62, "OK", CAPTION)
	_hit(b.grow(4.0 * u), "notice")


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
