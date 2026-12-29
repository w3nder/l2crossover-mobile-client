extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The multisell exchange window (the desktop's MultiSellWnd, "Store").
## Spec: mobile_client/docs_multisell_spec.md (live interface.xdat + the
## script + the clean server's MultiSellList / MultiSellChoose).
##
## 502 x 419: "List" - a 6 x 9 grid of the entries, each shown by its first
## product (icon, count, enchant overlay); "Item information" - the
## selected entry's products (icon, +enchant name, additional name, grade,
## count; a tap shows the item's tooltip); "Items required" - its
## ingredients, "x need" and "(owned)", blue when there is enough, red when
## short; "Available: N"; Quantity; Confirm (asks "Are you sure you want to
## exchange?", then MultiSellChoose 0xB0) and Cancel.
##
## The server sends the list in pages of 40 (MultiSellList 0xD0); the window
## opens on the last one. The clean server drops the open list when a
## non-stackable entry is asked for more than one, so Quantity stays 1 for
## those (the retail rule); it also ignores confirms less than a second
## apart.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const Craft := preload("res://ui/craft_items.gd")  # recipe ingredients (aether_server/tools/gen_craft_items.py)
const CT := "L2UI_CT1/"
const W := 502.0
const H := 419.0
const GRID := Rect2(10, 56, 216, 324)       # 6 x 9 cells of 36
const NEED := Rect2(260, 230, 234, 153)     # the ingredient rows' viewport
const TEXT := Color8(220, 220, 220)
const GOLD := Color8(255, 215, 0)
const ENOUGH := Color8(85, 170, 255)
const SHORT := Color8(250, 50, 0)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const POINTS := {-100: ["PC Bang Points", "etc_pccafe_point_i00"], -200: ["Clan Reputation Score", "etc_bloodpledge_point_i00"],
	-300: ["Fame", "pvp_point_i00"]}

var hw = null
var open := false
var pos := Vector2(-1, -1)
var list_id := 0
var entries: Array = []          # [{id, stackable, products: [item], ingredients: [item]}]
var _pending: Array = []         # pages still coming
var sel := -1
var scroll := 0.0                # grid pixels scrolled
var need_scroll := 0.0
var amount := 1
var confirm := false
var tip := -1                    # the product whose tooltip shows
var inv: Dictionary = {}         # main.gd's inventory
var fame := 0
var _last_send := 0
var _tooltip := Tooltip.new()
var _hits: Array = []
## The Find button (user 2026-12-18): craft ingredients of the GM Shop tier / accessory lists (601000..608999) open the
## board's Drop Search with the item's name. nameplates.gd sets find_ok: the world's board shows the Drop Search tab.
var find_ok := false
const FIND_LISTS := [601000, 608999]


# ------------------------------------------------------------------ model

## MultiSellList: a page (40 entries); the last one opens the window.
func on_page(d: Dictionary) -> void:
	if int(d["page"]) <= 1 or int(d["list_id"]) != list_id:
		_pending = []
	list_id = int(d["list_id"])
	_pending.append_array(d["entries"])
	if int(d["finished"]) == 1:
		entries = _pending
		_pending = []
		sel = -1
		scroll = 0.0
		need_scroll = 0.0
		amount = 1
		tip = -1
		confirm = false
		open = true


func entry() -> Dictionary:
	return entries[sel] if sel >= 0 and sel < entries.size() else {}


static func name_of(id: int) -> String:
	if POINTS.has(id):
		return str(POINTS[id][0])
	return str(InventoryWnd.item_info(id)[0])


static func icon_of(id: int) -> Texture2D:
	if POINTS.has(id):
		return _icon_file(str(POINTS[id][1]))
	return InventoryWnd.icon(id)


static func _icon_file(file: String) -> Texture2D:
	var path := "res://ui/icons/%s.png" % file
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	return ImageTexture.create_from_image(img)


## What we hold of an ingredient: unequipped items of that id (at exactly
## its enchant when it has one), or our fame.
func owned(ing: Dictionary) -> int:
	var id := int(ing["item_id"])
	if id == -300:
		return fame
	if id < 0:
		return 0
	var n := 0
	for it in inv.values():
		if int(it["item_id"]) != id or bool(it.get("equipped", false)):
			continue
		if int(ing.get("enchant", 0)) > 0 and int(it.get("enchant", 0)) != int(ing["enchant"]):
			continue
		n += int(it.get("count", 1))
	return n


## How many times the selected entry can be made with what we hold.
func available() -> int:
	var e := entry()
	if e.is_empty():
		return 0
	var need := {}
	for ing in e["ingredients"]:
		var id := int(ing["item_id"])
		if id == -400:
			continue
		need[id] = int(need.get(id, 0)) + int(ing["count"])
	var best := 1 << 30
	for id in need:
		var have := 0
		for ing in e["ingredients"]:
			if int(ing["item_id"]) == int(id):
				have = owned(ing)
				break
		best = mini(best, have / maxi(int(need[id]), 1))
	return 0 if need.is_empty() else best


func stackable() -> bool:
	return bool(entry().get("stackable", false))


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - Vector2(W, H) * u) * 0.5).floor()
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func _local(screen: Vector2, r: Rect2) -> Rect2:
	return Rect2(rect(screen).position + r.position * hw.u, r.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


## What a finger put down at `p` drags: "move", "grid", "need" or "".
func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open or confirm:
		return ""
	if title_rect(screen).has_point(p):
		return "move"
	if _local(screen, GRID).has_point(p):
		return "grid"
	if _local(screen, NEED).has_point(p):
		return "need"
	return ""


func drag(screen: Vector2, kind: String, d: Vector2) -> void:
	var u: float = hw.u
	match kind:
		"move":
			move_by(screen, d)
		"grid":
			var rows := ceili(entries.size() / 6.0)
			scroll = clampf(scroll - d.y / u, 0.0, maxf(rows * 36.0 - GRID.size.y, 0.0))
		"need":
			var n := (entry().get("ingredients", []) as Array).size()
			need_scroll = clampf(need_scroll - d.y / u, 0.0, maxf(n * 36.0 - NEED.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "ms", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap; returns {"amount": most} when the quantity box wants the number
## pad (main.gd's amount dialog), {"send": true} after an exchange went out.
func act(a: Dictionary, net: Node) -> Dictionary:
	var out := {}
	match str(a["id"]):
		"close", "cancel":
			open = false
			confirm = false
		"cell":
			var i := int(a["i"])
			if i != sel:
				sel = i
				amount = 1
				need_scroll = 0.0
			tip = -1
		"product":
			tip = -1 if tip == int(a["i"]) else int(a["i"])
		"tip":
			tip = -1
		"minus":
			amount = maxi(amount - 1, 1)
		"plus":
			amount = mini(amount + 1, 10000)
		"amount":
			if stackable():
				out["amount"] = clampi(maxi(available(), 1), 1, 10000)
		"confirm":
			if sel >= 0:
				confirm = true
		"ok":
			confirm = false
			var now := Time.get_ticks_msec()
			if sel >= 0 and amount > 0 and now - _last_send >= 1000:
				_last_send = now
				net.send_multisell(list_id, int(entry()["id"]), amount if stackable() else 1)
				out["send"] = true
		"no":
			confirm = false
		"find":
			out["find"] = str(a.get("name", ""))
	return out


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
	hw.label(o, 11, 35, "List", TEXT)
	hw.label(o, 259, 35, "Item information", TEXT)
	hw.label(o, 259, 213, "Items required", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(240, 333) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(253, 51) * u, Vector2(243, 152) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(253, 228) * u, Vector2(243, 156) * u), [2, 6, 8], [2, 6, 8])
	_draw_grid(screen, o)
	_draw_products(o)
	_draw_needs(screen, o)
	# Available, Quantity, the buttons.
	var e := entry()
	if not e.is_empty():
		hw.label(o, 390, 213, "Available: %s" % _commas(available()), TEXT)
	hw.label_r(o, 141, 394, "Quantity", TEXT)
	var on := not e.is_empty() and stackable()
	var fr := Rect2(o + Vector2(147, 390) * u, Vector2(62, 20) * u)
	ci.draw_rect(fr, Color(0, 0, 0, 0.8))
	ci.draw_rect(fr, Color8(110, 95, 70) if on else Color8(70, 65, 55), false, maxf(1.0, roundf(u)))
	hw.label_c(o, 178, 393, _commas(amount), TEXT if on else OFF)
	if on:
		_hit(fr, "amount")
	for b in [["minus", "-", 211], ["plus", "+", 231]]:
		var br := Rect2(o + Vector2(float(b[2]), 390) * u, Vector2(18, 20) * u)
		ci.draw_rect(br, Color(0.30, 0.23, 0.11, 0.95) if on else Color(0.15, 0.13, 0.1, 0.9))
		ci.draw_rect(br, Color8(176, 146, 92) if on else Color8(80, 70, 55), false, maxf(1.0, roundf(u)))
		hw.label_c(o, float(b[2]) + 9, 393, str(b[1]), CAPTION if on else OFF)
		if on:
			_hit(br, str(b[0]))
	_button(o, Rect2(295, 386, 85, 27), "Confirm", not e.is_empty(), "confirm")
	_button(o, Rect2(381, 386, 85, 27), "Cancel", true, "cancel")
	if tip >= 0 and tip < (e.get("products", []) as Array).size():
		_draw_tip(screen, o, e["products"][tip])
	if confirm:
		_draw_confirm(screen)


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


func _draw_grid(screen: Vector2, o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var gr := _local(screen, GRID)
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var rows := maxi(ceili(entries.size() / 6.0), 9)
	# The slot boxes, scrolled with the cells.
	for rr in rows:
		var y := GRID.position.y + rr * 36.0 - scroll
		if y + 36.0 < GRID.position.y or y > GRID.end.y:
			continue
		for c in 6:
			_clip(slot, Rect2(o + Vector2(GRID.position.x + c * 36.0, y) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36), gr)
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	for i in entries.size():
		var y := GRID.position.y + (i / 6) * 36.0 - scroll
		if y + 36.0 < GRID.position.y or y > GRID.end.y:
			continue
		var cell := Rect2(o + Vector2(GRID.position.x + (i % 6) * 36.0 + 2.0, y + 2.0) * u, Vector2(32, 32) * u)
		var prods: Array = entries[i]["products"]
		if prods.is_empty():
			continue
		var p: Dictionary = prods[0]
		var t := icon_of(int(p["item_id"]))
		_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()) if t != null else Rect2(), gr)
		var en := int(p.get("enchant", 0))
		if en >= 1 and en <= 19 and int(p.get("body", 0)) > 0:
			_clip(UI.tex("MonIcaTex/enchant%d" % en), cell, Rect2(0, 0, 32, 32), gr)
		var inside := gr.encloses(cell)
		var n := int(p.get("count", 1))
		if n > 1 and inside:
			var s := _commas(n) if n < 100000 else "%dK" % (n / 1000)
			var fs: int = hw.font.px(u)
			var w: float = hw.font.width(s, fs)
			hw.font.text(ci, s, (cell.end - Vector2(w + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE)
		if i == sel and frame != null:
			_clip(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34), gr)
		if cell.intersects(gr):
			_hit(cell.intersection(gr), "cell", {"i": i})
	var total := ceili(entries.size() / 6.0) * 36.0
	if total > GRID.size.y:
		var track := GRID.size.y - 8.0
		var th := maxf(track * GRID.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * scroll / (total - GRID.size.y)
		ci.draw_rect(Rect2(o + Vector2(GRID.end.x + 6.0, GRID.position.y + 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(o + Vector2(GRID.end.x + 6.0, GRID.position.y + ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))
	if entries.is_empty():
		hw.label_c(o, 128, 200, "Nothing to exchange.", Color8(150, 150, 150))


## The selected entry's products: icon, +enchant name, additional name,
## grade mark, count.
func _draw_products(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var e := entry()
	if e.is_empty():
		return
	var prods: Array = e["products"]
	var fs: int = hw.font.px(u)
	for i in mini(prods.size(), 3):
		var p: Dictionary = prods[i]
		var y := 59.0 + i * 44.0
		var id := int(p["item_id"])
		var cell := Rect2(o + Vector2(260, y) * u, Vector2(32, 32) * u)
		var t := icon_of(id)
		if t != null:
			ci.draw_texture_rect(t, cell, false)
		var en := int(p.get("enchant", 0))
		if en >= 1 and en <= 19 and int(p.get("body", 0)) > 0:
			var et := UI.tex("MonIcaTex/enchant%d" % en)
			if et != null:
				ci.draw_texture_rect(et, cell, false)
		var info := InventoryWnd.item_info(id)
		var nm := ("+%d " % en if en > 0 else "") + name_of(id)
		nm = _fit(nm, 186.0)
		hw.label(o, 298, y + 1, nm, TEXT)
		var x: float = 298.0 + hw.font.width(nm, fs) / u
		if id > 0 and str(info[1]) != "" and x < 470.0:
			var add := _fit(" " + str(info[1]), 480.0 - x)
			hw.label(o, x, y + 1, add, GOLD)
			x += hw.font.width(add, fs) / u
		var grade := int(info[4]) if id > 0 else 0
		if grade > 0 and x < 470.0:
			var g: String = ["", "D", "C", "B", "A", "S", "80", "84"][clampi(grade, 0, 7)]
			var gt := UI.tex(CT + "Icon_DF_ItemGrade_" + g)
			if gt != null:
				ci.draw_texture_rect(gt, Rect2(o + Vector2(x + 2, y) * u, Vector2(16, 16) * u), false)
		hw.label(o, 298, y + 17, "x " + _commas(int(p.get("count", 1)) * (amount if stackable() else 1)), Color8(176, 155, 121))
		_hit(Rect2(o + Vector2(256, y - 2) * u, Vector2(236, 38) * u), "product", {"i": i})
	if prods.size() > 3:
		hw.label(o, 260, 189, "+%d more" % (prods.size() - 3), Color8(150, 150, 150))


## The ingredients: icon, name (+ additional, grade), "x need (owned)".
func _draw_needs(screen: Vector2, o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var e := entry()
	if e.is_empty():
		return
	var vr := _local(screen, NEED)
	var fs: int = hw.font.px(u)
	var mult := amount if stackable() else 1
	var row := 0
	for ing in e["ingredients"]:
		var id := int(ing["item_id"])
		if id == -400:
			continue
		var y := NEED.position.y + row * 36.0 - need_scroll
		row += 1
		if y + 36.0 < NEED.position.y or y > NEED.end.y:
			continue
		var cell := Rect2(o + Vector2(NEED.position.x, y) * u, Vector2(32, 32) * u)
		var t := icon_of(id)
		if t != null:
			_clip(t, cell, Rect2(Vector2.ZERO, t.get_size()), vr)
		if y < NEED.position.y - 0.5 or y + 34.0 > NEED.end.y + 0.5:
			continue
		var en := int(ing.get("enchant", 0))
		var nm := ("+%d " % en if en > 0 else "") + name_of(id)
		nm = _fit(nm, 190.0)
		hw.label(o, NEED.position.x + 36, y + 2, nm, TEXT)
		var info := InventoryWnd.item_info(id)
		var x: float = NEED.position.x + 36.0 + hw.font.width(nm, fs) / u
		if id > 0 and str(info[1]) != "" and x < NEED.end.x - 20.0:
			var add := _fit(" " + str(info[1]), NEED.end.x - 4.0 - x)
			hw.label(o, x, y + 2, add, GOLD)
			x += hw.font.width(add, fs) / u
		var grade := int(info[4]) if id > 0 else 0
		if grade > 0 and x < NEED.end.x - 18.0:
			var gt := UI.tex(CT + "Icon_DF_ItemGrade_" + ["", "D", "C", "B", "A", "S", "80", "84"][clampi(grade, 0, 7)])
			if gt != null:
				ci.draw_texture_rect(gt, Rect2(o + Vector2(x + 2, y + 1) * u, Vector2(16, 16) * u), false)
		if find_ok and list_id >= FIND_LISTS[0] and list_id <= FIND_LISTS[1] and Craft.IDS.has(id):
			var fr := Rect2(o + Vector2(NEED.end.x - 50.0, y + 16.0) * u, Vector2(42, 18) * u)
			hw.split9(CT + "Button_DF", fr, [4, 24, 28], [5, 21, 26])
			hw.label_c(o, NEED.end.x - 29.0, y + 18.0, "Find", CAPTION)
			_hit(fr, "find", {"name": name_of(id)})
		var need := int(ing["count"]) * mult
		var have := owned(ing)
		var a := "x " + _commas(need)
		hw.label(o, NEED.position.x + 36, y + 18, a, Color8(176, 155, 121))
		hw.label(o, NEED.position.x + 36 + hw.font.width(a, fs) / u, y + 18, " (%s)" % _commas(have),
			ENOUGH if have >= need else SHORT)
	var total := row * 36.0
	if total > NEED.size.y:
		var track := NEED.size.y - 8.0
		var th := maxf(track * NEED.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * need_scroll / (total - NEED.size.y)
		ci.draw_rect(Rect2(o + Vector2(NEED.end.x - 5.0, NEED.position.y + 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(o + Vector2(NEED.end.x - 5.0, NEED.position.y + ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))


## A product's item tooltip, left of the window's right half.
func _draw_tip(screen: Vector2, o: Vector2, p: Dictionary) -> void:
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	var laid: Dictionary = _tooltip.layout(_tooltip.build(p, inv), hw.font, fs, u)
	var size: Vector2 = laid["size"] * u
	var at := o + Vector2(250, 59 + tip * 44) * u - Vector2(size.x + 4.0 * u, 0)
	at.x = clampf(at.x, 0.0, maxf(screen.x - size.x, 0.0))
	at.y = clampf(at.y, 0.0, maxf(screen.y - size.y, 0.0))
	_tooltip.draw(hw.ci, at.floor(), laid, hw.font, fs, u, hw)
	_hit(Rect2(at, size), "tip")


func _draw_confirm(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(260, 96) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	hw.label_c(r.position, 130, 18, "Are you sure you want to exchange?", TEXT)
	for pair in [[Vector2(40, 56), "OK", "ok"], [Vector2(140, 56), "Cancel", "no"]]:
		var b := Rect2(r.position + pair[0] * u, Vector2(80, 26) * u)
		hw.split9(CT + "Button_DF", b, [4, 24, 28], [5, 21, 26])
		hw.label_c(r.position, pair[0].x + 40, pair[0].y + 6, str(pair[1]), CAPTION)
		_hit(b.grow(4.0 * u), str(pair[2]))


func _fit(s: String, width: float) -> String:
	var fs: int = hw.font.px(hw.u)
	if hw.font.width(s, fs) / hw.u <= width:
		return s
	var t := s
	while t.length() > 1 and hw.font.width(t + "..", fs) / hw.u > width:
		t = t.left(t.length() - 1)
	return t + ".."


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
