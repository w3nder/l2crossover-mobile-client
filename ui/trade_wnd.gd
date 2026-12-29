extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The trade window (the desktop's TradeWnd, "Exchange"). Spec:
## mobile_client/docs_trade_spec.md (live interface.xdat + TradeWnd.uc + the
## clean server's trade packets).
##
## The desktop stacks three lists in a 253 x 497 window - your tradeable
## items, "My Exchange List", the partner's offer - which is taller than a
## landscape phone at our scale; here they sit side by side (your items on
## the left, the two offers on the right), same grids, same rules.
##
## Moving is one way and server-driven: a tap selects an item (its
## tooltip), a second tap offers it (AddTradeItem 0x1B; a stack asks how
## many, sys 72). The lists change only when the server answers
## (TradeOwnAdd / TradeUpdate / TradeOtherAdd). Confirm (TradeDone 1) greys
## your offer, the partner's confirm (TradePressOtherOk) greys theirs; after
## either nothing can be added. Cancel, the X or Back cancel (TradeDone 0);
## the server's TradeDone closes it.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const W := 502.0
const H := 346.0
const INV := Rect2(11, 40, 216, 216)        # 6 x 6
const MINE := Rect2(261, 55, 216, 108)      # 6 x 3
const THEIRS := Rect2(261, 192, 216, 108)   # 6 x 3
const TEXT := Color8(220, 220, 220)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)

var hw = null
var open := false
var pos := Vector2(-1, -1)
var partner := 0
var partner_name := ""
var items: Array = []            # our tradeable items (TradeStart), counts kept up to date
var mine: Array = []             # what we offer
var theirs: Array = []           # what they offer
var traded := {}                 # object id -> count we offered
var me_ok := false
var they_ok := false
var sel := {}                    # {"grid": "inv"/"mine"/"theirs", "i"}
var scroll := {"inv": 0.0, "mine": 0.0, "theirs": 0.0}
var me: Dictionary = {}
var inv: Dictionary = {}
var _tooltip := Tooltip.new()
var _hits: Array = []


# ------------------------------------------------------------------ model

func on_event(what: String, d: Dictionary) -> void:
	match what:
		"start":
			partner = int(d["partner"])
			partner_name = str(d.get("name", ""))
			items = d["items"]
			mine = []
			theirs = []
			traded = {}
			me_ok = false
			they_ok = false
			sel = {}
			scroll = {"inv": 0.0, "mine": 0.0, "theirs": 0.0}
			open = true
		"own":
			_put(mine, d["item"])
			var oid := int(d["item"]["object_id"])
			traded[oid] = int(d["item"]["count"])
			_left_in_inventory(oid)
		"update":
			_left_in_inventory(int(d["item"]["object_id"]))
		"other":
			_put(theirs, d["item"])
		"other_ok":
			they_ok = true
		"done":
			open = false
			sel = {}


## An offered item: a stack we have is replaced by the packet's (the
## desktop does not add them up), else it joins.
func _put(list: Array, it: Dictionary) -> void:
	for i in list.size():
		if int(list[i]["object_id"]) == int(it["object_id"]):
			list[i] = it
			return
	list.append(it)


## TradeUpdate carries what was offered, not what is left (Mobius): the
## inventory cell keeps the rest, or goes.
func _left_in_inventory(oid: int) -> void:
	for i in items.size():
		if int(items[i]["object_id"]) != oid:
			continue
		var full := int(items[i].get("full", items[i]["count"]))
		items[i]["full"] = full
		var left := full - int(traded.get(oid, 0))
		if left <= 0:
			items.remove_at(i)
			sel = {}
		else:
			items[i]["count"] = left
		return


func stackable(id: int) -> bool:
	var ct := int(Tooltip.tip(id).get("ct", 0))
	return ct == 2 or ct == 3 or id == 57


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - Vector2(W, H) * u) * 0.5).floor()
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func _grid_rect(screen: Vector2, g: String) -> Rect2:
	var b: Rect2 = INV if g == "inv" else (MINE if g == "mine" else THEIRS)
	return Rect2(rect(screen).position + b.position * hw.u, b.size * hw.u)


func _list(g: String) -> Array:
	return items if g == "inv" else (mine if g == "mine" else theirs)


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
	for g in ["inv", "mine", "theirs"]:
		if _grid_rect(screen, g).has_point(p):
			return g
	return ""


func drag(screen: Vector2, kind: String, d: Vector2) -> void:
	if kind == "move":
		move_by(screen, d)
		return
	var box: Rect2 = INV if kind == "inv" else (MINE if kind == "mine" else THEIRS)
	var most := maxf(ceili(_list(kind).size() / 6.0) * 36.0 - box.size.y, 0.0)
	scroll[kind] = clampf(float(scroll[kind]) - d.y / hw.u, 0.0, most)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "tr", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns {"amount": {...}} when a stack needs the number pad,
## {"send": [object id, count]} for an offer.
func act(a: Dictionary, net: Node) -> Dictionary:
	var out := {}
	match str(a["id"]):
		"close", "cancel":
			net.send_trade_done(0)
			open = false
			sel = {}
		"ok":
			if not me_ok:
				me_ok = true
				net.send_trade_done(1)
		"cell":
			var g := str(a["grid"])
			var i := int(a["i"])
			if g == "inv" and sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
				out = _offer(i)
			else:
				sel = {"grid": g, "i": i}
		"tip":
			sel = {}
	return out


func _offer(i: int) -> Dictionary:
	if me_ok or they_ok or i >= items.size():
		return {}
	var it: Dictionary = items[i]
	var oid := int(it["object_id"])
	if traded.has(oid):
		return {}   # the server refuses a second add of the same object
	var n := int(it.get("count", 1))
	if stackable(int(it["item_id"])) and n > 1:
		return {"amount": {"title": "How much %s(s) do you wish to move?" % InventoryWnd.item_info(int(it["item_id"]))[0],
			"most": n, "first": n, "oid": oid}}
	return {"send": [oid, 1]}


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Exchange")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 35) * u, Vector2(240, 225) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 262, 35, "My Exchange List", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(256, 50) * u, Vector2(240, 117) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 262, 172, partner_name, TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(256, 187) * u, Vector2(240, 117) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, "inv", false)
	_draw_grid(screen, "mine", me_ok)
	_draw_grid(screen, "theirs", they_ok)
	if me_ok:
		hw.label_r(o, 494, 35, "Confirmed", Color8(126, 158, 245))
	if they_ok:
		hw.label_r(o, 494, 172, "Confirmed", Color8(126, 158, 245))
	# The weight after the trade: less what we give, plus what we get.
	var wt := UI.tex(CT + "Icon_DF_Common_Weight")
	if wt != null:
		hw.ci.draw_texture_rect_region(wt, Rect2(o + Vector2(12, 267) * u, Vector2(18, 13) * u), Rect2(0, 0, 18, 13))
	var load := float(me.get("load", 0))
	for it in mine:
		load -= float(Tooltip.tip(int(it["item_id"])).get("w", 0)) * float(it["count"])
	for it in theirs:
		load += float(Tooltip.tip(int(it["item_id"])).get("w", 0)) * float(it["count"])
	var top := float(me.get("max_load", 0))
	hw.gauge_pct(o, Rect2(32, 267, 210, 13), "Weight", load / top if top > 0.0 else 0.0)
	hw.label(o, 12, 286, "Tap an item twice to offer it.", Color8(130, 130, 130))
	_button(o, Rect2(166, 312, 85, 27), "Confirm", not me_ok, "ok")
	_button(o, Rect2(251, 312, 85, 27), "Cancel", true, "cancel")
	_draw_tip(screen)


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


var _sel_cell := Rect2()

func _draw_grid(screen: Vector2, g: String, faded: bool) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var gr := _grid_rect(screen, g)
	var list := _list(g)
	var sy := float(scroll[g])
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var rows := maxi(ceili(list.size() / 6.0), int(gr.size.y / u / 36.0))
	for rr in rows:
		for c in 6:
			_clip(slot, Rect2(gr.position + Vector2(c * 36.0 - 1.0, rr * 36.0 - sy) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36), gr)
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	var fs: int = hw.font.px(u)
	var tint := Color(1, 1, 1, 0.45) if faded else Color.WHITE
	for i in list.size():
		var cell := Rect2(gr.position + Vector2((i % 6) * 36.0, (i / 6) * 36.0 + 1.0 - sy) * u, Vector2(32, 32) * u)
		if not cell.intersects(gr):
			continue
		var it: Dictionary = list[i]
		var t := InventoryWnd.icon(int(it["item_id"]))
		if t != null:
			_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()), gr, tint)
		if g == "inv" and traded.has(int(it["object_id"])):
			ci.draw_rect(cell.intersection(gr), Color(0, 0, 0, 0.45))
		var n := int(it.get("count", 1))
		if n > 1 and gr.encloses(cell):
			var s := _commas(n) if n < 100000 else "%dK" % (n / 1000)
			var w: float = hw.font.width(s, fs)
			hw.font.text(ci, s, (cell.end - Vector2(w + 1.0 * u, 2.0 * u)).floor(), fs, tint)
		if sel.get("grid", "") == g and int(sel.get("i", -1)) == i:
			_sel_cell = cell
			if frame != null:
				_clip(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34), gr)
		_hit(cell.intersection(gr), "cell", {"grid": g, "i": i})


func _draw_tip(screen: Vector2) -> void:
	if sel.is_empty():
		return
	var list := _list(str(sel["grid"]))
	var i := int(sel["i"])
	if i >= list.size():
		sel = {}
		return
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	_tooltip.build(list[i], inv if sel["grid"] != "theirs" else {})
	if sel["grid"] == "inv" and not me_ok and not they_ok and not traded.has(int(list[i]["object_id"])):
		_tooltip._text("Tap again to offer it", Color8(130, 130, 130), true, 6)
	var laid: Dictionary = _tooltip.layout(_tooltip.list, hw.font, fs, u)
	var size: Vector2 = laid["size"] * u
	var at := Vector2(_sel_cell.end.x + 4.0 * u, _sel_cell.position.y)
	if at.x + size.x > screen.x:
		at.x = _sel_cell.position.x - 4.0 * u - size.x
	at.x = clampf(at.x, 0.0, maxf(screen.x - size.x, 0.0))
	at.y = clampf(at.y, 0.0, maxf(screen.y - size.y, 0.0))
	_tooltip.draw(hw.ci, at.floor(), laid, hw.font, fs, u, hw)
	_hit(Rect2(at, size), "tip")


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
