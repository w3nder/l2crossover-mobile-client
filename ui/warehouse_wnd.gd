extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The warehouse (the desktop's WarehouseWnd), freight sending (DeliverWnd,
## "Send package") and its target picker (SelectDeliverWnd). Spec:
## mobile_client/docs_warehouse_spec.md.
##
## WarehouseWnd 506 x 402, opened by WareHouseDepositList 0x41 / Withdrawal
## List 0x42 (private type 1 - also freight withdraw - or clan type 4): the
## source grid on the left, the basket on the right (6 x 7 each), Adena,
## the weight gauge, the fee (30 a line when depositing). DeliverWnd 252 x
## 395: your freightable items over the sending list (6 x 3 each), the
## down / up arrows, the fee (1000 a line). The picker lists the account's
## other characters (PackageToList 0xC8); OK asks for what may go to that
## one (0xA7 -> PackageSendableList 0xD2 opens DeliverWnd).
##
## Moving, as the shop: a tap selects (tooltip), a second tap moves it -
## a stack asks how many first (sys 72), CLAMPED to the stack (the desktop
## does not clamp; an over-count withdraw gets the player kicked). In
## DeliverWnd the arrows move the selected item too. OK sends the lines and
## closes at once, as the desktop: there is no "done" packet, a refusal is
## a system message.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const DEPOSIT_FEE := 30               # KEEPING_PRICE, a line
const FREIGHT_FEE := 1000             # Player.ini FreightPrice, a line

var hw = null
var open := false
var pos := Vector2(-1, -1)
var mode := "deposit"                 # deposit / withdraw / freight
var wh_type := 1                      # 1 private (or freight withdraw), 4 clan
var adena := 0
var target := 0                       # freight: the receiving character
var top: Array = []                   # [{it}]
var basket: Array = []                # [{it, count}]
var sel := {}                         # {"grid": "top"/"bot", "i"}
var scroll := {"top": 0.0, "bot": 0.0}
var wh_max := 100                     # ExStorageMaxCount's warehouse
var clan_max := 200
var me: Dictionary = {}
var inv: Dictionary = {}
## The freight picker (SelectDeliverWnd): [[object id, name]], the chosen.
var picking := false
var chars: Array = []
var pick := 0
var _tooltip := Tooltip.new()
var _hits: Array = []
var _sel_cell := Rect2()


# ------------------------------------------------------------------ model

func on_event(what: String, d: Dictionary) -> void:
	match what:
		"deposit", "withdraw":
			mode = what
			wh_type = int(d["type"])
			_open_with(d)
		"freight_items":
			mode = "freight"
			target = int(d["target"])
			_open_with(d)
		"freight_to":
			chars = d["chars"]
			pick = 0
			picking = not chars.is_empty()
		"max":
			wh_max = maxi(int(d["warehouse"]), 1)
			clan_max = maxi(int(d["clan_warehouse"]), 1)


func _open_with(d: Dictionary) -> void:
	adena = int(d["adena"])
	top = []
	for it in d["items"]:
		top.append({"it": it})
	basket = []
	sel = {}
	scroll = {"top": 0.0, "bot": 0.0}
	pos = Vector2(-1, -1)
	picking = false
	open = true


func close() -> void:
	open = false
	picking = false
	sel = {}


func active() -> bool:
	return open or picking


func stackable(id: int) -> bool:
	var ct := int(_tooltip.tip(id).get("ct", 0))
	return ct == 2 or ct == 3 or id == 57


func weight_of(id: int) -> int:
	return int(_tooltip.tip(id).get("w", 0))


func fee() -> int:
	match mode:
		"deposit":
			return basket.size() * DEPOSIT_FEE
		"freight":
			return basket.size() * FREIGHT_FEE
	return 0


## Withdraw adds the basket's weight to the gauge; the others show the load.
func basket_weight() -> int:
	if mode != "withdraw":
		return 0
	var n := 0
	for b in basket:
		n += weight_of(int(b["it"]["item_id"])) * int(b["count"])
	return n


func _count(e: Dictionary) -> int:
	return maxi(int(e["it"].get("count", 1)), 1)


## Top -> basket: n pieces (1..stack), merged by item id for stackables.
func move_down(i: int, n: int) -> void:
	if i >= top.size():
		return
	var e: Dictionary = top[i]
	var id := int(e["it"]["item_id"])
	var have := _count(e)
	n = clampi(n, 1, have)
	var merged := false
	if stackable(id):
		for b in basket:
			if int(b["it"]["item_id"]) == id:
				b["count"] = int(b["count"]) + n
				merged = true
				break
	if not merged:
		basket.append({"it": e["it"].duplicate(), "count": n})
	if n >= have:
		top.remove_at(i)
		sel = {}
	else:
		e["it"]["count"] = have - n


## Basket -> top: n pieces go back.
func move_up(i: int, n: int) -> void:
	if i >= basket.size():
		return
	var b: Dictionary = basket[i]
	var id := int(b["it"]["item_id"])
	n = clampi(n, 1, int(b["count"]))
	var back := false
	if stackable(id):
		for e in top:
			if int(e["it"]["item_id"]) == id:
				e["it"]["count"] = _count(e) + n
				back = true
				break
	if not back:
		var it: Dictionary = b["it"].duplicate()
		it["count"] = n
		top.append({"it": it})
	if n >= int(b["count"]):
		basket.remove_at(i)
		sel = {}
	else:
		b["count"] = int(b["count"]) - n


func lines() -> Array:
	var out := []
	for b in basket:
		out.append([int(b["it"]["object_id"]), int(b["count"])])
	return out


# --------------------------------------------------------------- geometry

func size() -> Vector2:
	return Vector2(252, 395) if mode == "freight" else Vector2(506, 402)


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - size() * u) * 0.5).floor()
	return Rect2(pos, size() * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


## The grids' icon areas (window-local x, y, rows).
func _grid_local(g: String) -> Array:
	if mode == "freight":
		return [12.0, 57.0, 3] if g == "top" else [12.0, 199.0, 3]
	return [12.0, 57.0, 7] if g == "top" else [262.0, 57.0, 7]


func _grid(screen: Vector2, g: String) -> Rect2:
	var l := _grid_local(g)
	return Rect2(rect(screen).position + Vector2(float(l[0]) - 1.0, float(l[1]) - 1.0) * hw.u,
		Vector2(216, int(l[2]) * 36) * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open:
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
	var n: int = (top if kind == "top" else basket).size()
	var most := maxf(ceili(n / 6.0) * 36.0 - int(_grid_local(kind)[2]) * 36.0, 0.0)
	scroll[kind] = clampf(float(scroll[kind]) - d.y / hw.u, 0.0, most)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "wh", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns {"amount": {...}} when a stack needs the number pad.
func act(a: Dictionary, net: Node) -> Dictionary:
	match str(a["id"]):
		"close", "cancel":
			close()
		"cell":
			var g := str(a["grid"])
			var i := int(a["i"])
			if sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
				return _move(g, i)
			sel = {"grid": g, "i": i}
		"tip":
			sel = {}
		"down":
			if sel.get("grid", "") == "top":
				return _move("top", int(sel["i"]))
		"up":
			if sel.get("grid", "") == "bot":
				return _move("bot", int(sel["i"]))
		"ok":
			if not basket.is_empty():
				match mode:
					"deposit":
						net.send_wh_move(true, lines())
					"withdraw":
						net.send_wh_move(false, lines())
					"freight":
						net.send_freight_send(target, lines())
			close()
		"pick":
			pick = int(a["i"])
		"pick_ok":
			if pick >= 0 and pick < chars.size():
				net.send_freight_list(int(chars[pick][0]))
			picking = false
		"pick_cancel":
			picking = false
	return {}


## The second tap (or an arrow): move it, or ask how many first.
func _move(g: String, i: int) -> Dictionary:
	var list: Array = top if g == "top" else basket
	if i >= list.size():
		return {}
	var e: Dictionary = list[i]
	var id := int(e["it"]["item_id"])
	var n := _count(e) if g == "top" else int(e["count"])
	if stackable(id) and n > 1:
		return {"amount": {"title": "How much %s(s) do you wish to move?" % InventoryWnd.item_info(id)[0],
			"most": n, "first": n, "wh": {"grid": g, "i": i}}}
	if g == "top":
		move_down(i, n)
	else:
		move_up(i, n)
	return {}


## The number pad's OK (clamped to the stack in move_down / move_up).
func amount_ok(p: Dictionary, n: int) -> void:
	if n <= 0:
		return
	if str(p["grid"]) == "top":
		move_down(int(p["i"]), n)
	else:
		move_up(int(p["i"]), n)


# ------------------------------------------------------------------- draw

func title() -> String:
	if mode == "freight":
		return "Send package"
	return "Private Warehouse" if wh_type == 1 else "Clan Warehouse"


func draw(screen: Vector2) -> void:
	_hits = []
	if picking and not open:
		_draw_picker(screen)
		return
	if not open:
		return
	if mode == "freight":
		_draw_freight(screen)
	else:
		_draw_warehouse(screen)
	_draw_tip(screen)


func _frame(screen: Vector2) -> Vector2:
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, size().x, size().y, title())
	_hit(Rect2(o + Vector2(size().x - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	return o


func _draw_warehouse(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := _frame(screen)
	var dep := mode == "deposit"
	var most := wh_max if wh_type == 1 else clan_max
	hw.label(o, 12, 36, "Inventory" if dep else "Stored Items", TEXT)
	hw.label(o, 261, 36, "Stored Items" if dep else "Items to Retrieve", TEXT)
	if dep:
		hw.label_r(o, 499, 36, "(%d/%d)" % [basket.size(), most], GREY)
	else:
		hw.label_r(o, 249, 36, "(%d/%d)" % [top.size(), most], GREY)
	for x in [6.0, 256.0]:
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(x, 51) * u, Vector2(243, 263) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, o, "top")
	_draw_grid(screen, o, "bot")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 319) * u, Vector2(493, 48) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 327, "Adena", TEXT)
	for b in [[118.0, 329.0, "Icon_DF_Common_Adena"], [117.0, 348.0, "Icon_DF_Common_Weight"],
			[362.0, 329.0, "Icon_DF_Common_Adena"]]:
		var t := UI.tex(CT + str(b[2]))
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(o + Vector2(float(b[0]), float(b[1])) * u, Vector2(18, 13) * u),
				Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(137, 326) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 244, 329, _commas(adena), TEXT)
	_gauge(o, Rect2(137, 348, 110, 13))
	hw.label(o, 260, 327, "Fee", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(383, 326) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	var f := fee()
	hw.label_r(o, 490, 329, _commas(f), Color8(255, 120, 120) if f > adena else TEXT)
	hw.label(o, 260, 348, "Tap an item twice to move it", Color8(130, 130, 130))
	_button(o, Rect2(167, 370, 85, 27), "Confirm", true, "ok")
	_button(o, Rect2(254, 370, 85, 27), "Cancel", true, "cancel")


func _draw_freight(screen: Vector2) -> void:
	var u: float = hw.u
	var o := _frame(screen)
	hw.label(o, 12, 36, "Inventory", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(240, 117) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, o, "top")
	hw.label(o, 12, 177, "Sending list", TEXT)
	# The arrows: the selected item down to the list / back up.
	for b in [[132.0, "DownButton", "down", "top"], [148.0, "UpButton", "up", "bot"]]:
		var ready: bool = sel.get("grid", "") == b[3]
		var t := UI.tex("L2UI_CH3/" + str(b[1]) + ("_Over" if ready else ""))
		if t == null:
			t = UI.tex("L2UI_CH3/" + str(b[1]))
		var r := Rect2(o + Vector2(float(b[0]), 176) * u, Vector2(15, 15) * u)
		if t != null:
			hw.ci.draw_texture_rect_region(t, r, Rect2(0, 0, 15, 15))
		_hit(r.grow(6.0 * u), str(b[2]))
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 192) * u, Vector2(240, 117) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, o, "bot")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 315) * u, Vector2(240, 45) * u), [2, 6, 8], [2, 6, 8])
	var t := UI.tex(CT + "Icon_DF_Common_Weight")
	if t != null:
		hw.ci.draw_texture_rect_region(t, Rect2(o + Vector2(11, 322) * u, Vector2(18, 13) * u), Rect2(0, 0, 18, 13))
	_gauge(o, Rect2(29, 322, 70, 12))
	hw.label(o, 103, 322, "Fee", TEXT)
	hw.label(o, 103, 341, "Adena", TEXT)
	for y in [320.0, 339.0]:
		hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(143, y) * u, Vector2(99, 16) * u), [2, 6, 8], [2, 6, 8])
	var f := fee()
	hw.label_r(o, 239, 323, _commas(f), Color8(255, 120, 120) if f > adena else TEXT)
	hw.label_r(o, 239, 341, _commas(adena), TEXT)
	_button(o, Rect2(42, 362, 85, 27), "Confirm", true, "ok")
	_button(o, Rect2(127, 362, 85, 27), "Cancel", true, "cancel")


func _gauge(o: Vector2, r: Rect2) -> void:
	var top_load := float(me.get("max_load", 0))
	var load := float(me.get("load", 0)) + basket_weight()
	hw.gauge_pct(o, r, "Weight", load / top_load if top_load > 0.0 else 0.0)


## SelectDeliverWnd: "Please choose a person to receive." and the names.
func _draw_picker(screen: Vector2) -> void:
	var u: float = hw.u
	var n := chars.size()
	var s := Vector2(258, 64 + 20 * n + 40)
	var r := Rect2(((screen - s * u) * 0.5).floor(), s * u)
	var o := r.position
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	hw.split9(CT + "Windows_DF_Drawer_Bg", r, [4, 58, 64], [4, 58, 64])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(9, 10) * u, Vector2(239, 38 + 20 * n) * u), [2, 6, 8], [2, 6, 8])
	hw.label_c(o, 129, 18, "Please choose a person to receive.", TEXT)
	for i in n:
		var row := Rect2(o + Vector2(20, 40 + 20 * i) * u, Vector2(218, 18) * u)
		if i == pick:
			hw.ci.draw_rect(row, Color(0.85, 0.7, 0.4, 0.25))
		hw.label(o, 28, 42 + 20 * i, str(chars[i][1]), CAPTION if i == pick else TEXT)
		_hit(row, "pick", {"i": i})
	var by := 58.0 + 20 * n
	_button(o, Rect2(47, by, 82, 27), "Confirm", pick >= 0, "pick_ok")
	_button(o, Rect2(129, by, 82, 27), "Cancel", true, "pick_cancel")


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


func _draw_grid(screen: Vector2, o: Vector2, g: String) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var gr := _grid(screen, g)
	var items: Array = top if g == "top" else basket
	var sy := float(scroll[g])
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var rows := maxi(ceili(items.size() / 6.0), int(_grid_local(g)[2]))
	for rr in rows:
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
		var t := InventoryWnd.icon(int(e["it"]["item_id"]))
		if t != null:
			_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()), gr)
		var n := int(e["count"]) if g == "bot" else _count(e)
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
		var l := _grid_local(g)
		hw.label_c(o, float(l[0]) + 108.0, float(l[1]) + int(l[2]) * 18.0 - 6.0,
			"Nothing to send." if mode == "freight" else "Nothing here.", Color8(150, 150, 150))


func _draw_tip(screen: Vector2) -> void:
	if sel.is_empty():
		return
	var items: Array = top if sel["grid"] == "top" else basket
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


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
