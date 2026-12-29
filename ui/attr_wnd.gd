extends RefCounted
##
## Attribute stones / crystals (the desktop's AttributeEnchantWnd, retail)
## and the attribute removal window at the Yin / Yang NPCs
## (AttributeRemoveWnd). Spec: mobile_client/docs_enchant_spec.md Part B.
##
## Enchant: a stone used -> ExChooseInventoryAttributeItem FE:62 (the stone,
## its element, max level). The server sends no list: the desktop builds it
## (S grade and up, weapons and armour, no shields / belts / shirts /
## sigils) and greys what the stone cannot go on. Confirm refuses the
## forbidden cases itself - the server KICKS for an armour's opposite
## element and corrupts a weapon given a second one - then runs the 2 s
## progress bar and sends RequestExEnchantItemAttribute D0:35. FE:61 (sent
## on success AND failure; the chat says which) closes it. Every other way
## out sends the cancel (-1): a chosen stone blocks logout and restart.
##
## Removal: ExShowBaseAttributeCancelWindow FE:74 lists the items with
## their fee; tap one, choose the element row, Remove asks (sys 3146) and
## sends RequestExRemoveItemAttribute D0:23; FE:75 updates the list.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const CH := "l2ui_ch3/"
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const ELEMENTS := ["Fire", "Water", "Wind", "Earth", "Holy", "Dark"]
const GAUGE := ["Fire", "Water", "Wind", "Earth", "Divine", "Dark"]
const WEAPON_CAP := {3: 150, 6: 300, 9: 450, 12: 600}
const ARMOR_CAP := {3: 60, 6: 120, 9: 180, 12: 240}
const PROGRESS_MS := 2000
## Ispossible -> the refusal on Confirm.
const REFUSE := {1: 3117, 2: 3154, 4: 3153, 6: 3155}

var hw = null
var net: Node = null
var sys_text: Callable
var inv: Dictionary = {}
var mode := ""                          # "" / "enchant" / "remove"
var pos := Vector2(-1, -1)
var stone := 0
var element := 0
var max_level := 3
var sel := -1                           # the selected object id
var notice := ""
var progress_at := 0                    # the 2 s bar running (0 = not)
var hold := -1.0                        # desktop checks: the bar frozen here, nothing sent
var remove_list: Array = []             # [[object id, fee]]
var rows: Array = []                    # the chosen item's element rows [element, text, value, cap]
var row := 0
var scroll := 0.0
var _tooltip := Tooltip.new()
var _hits: Array = []


func open() -> bool:
	return mode != ""


# ------------------------------------------------------------------ model

func on_event(d: Dictionary) -> void:
	match str(d["what"]):
		"show":
			if mode == "remove":
				_cancel_stone()
				notice = _sys(3161)
				return
			mode = "enchant"
			stone = int(d["stone"])
			element = maxi(int(d["element"]), 0)
			max_level = int(d.get("max", 3))
			sel = -1
			notice = ""
			progress_at = 0
			scroll = 0.0
			pos = Vector2(-1, -1)
		"result":
			if mode == "enchant":
				mode = ""
				progress_at = 0
		"remove_list":
			if mode == "enchant":
				notice = _sys(3161)
				return
			mode = "remove"
			remove_list = d["items"]
			sel = -1
			rows = []
			notice = ""
			scroll = 0.0
			pos = Vector2(-1, -1)
		"removed":
			# Drop the item once nothing is left on it (the InventoryUpdate
			# came first); otherwise rebuild its rows.
			var oid := int(d["oid"])
			if inv.has(oid) and _elements(inv[oid]).is_empty():
				for i in range(remove_list.size() - 1, -1, -1):
					if int(remove_list[i][0]) == oid:
						remove_list.remove_at(i)
				sel = -1
				rows = []
			elif oid == sel and inv.has(oid):
				rows = _elements(inv[oid])
				row = 0


func _sys(id: int, params := []) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


func _cancel_stone() -> void:
	if net != null:
		net.send_attr_enchant(-1)


## Every way out but the result: the stone is let go.
func close() -> void:
	if mode == "enchant":
		_cancel_stone()
	mode = ""
	progress_at = 0
	notice = ""


## The items a stone may go on (the desktop's own list): S grade and up,
## weapons and armour; no shields, belts, shirts, sigils, jewels.
func candidates() -> Array:
	var out := []
	for oid in inv:
		var it: Dictionary = inv[oid]
		var id := int(it["item_id"])
		var info: Array = InventoryWnd.item_info(id)
		if int(info[4]) < 5:
			continue
		var t2 := int(it.get("type2", 5))
		var body := int(it.get("body", 0))
		if t2 == 0:
			if int(_tooltip.tip(id).get("sd", 0)) > 0:
				continue                  # a shield
			out.append(it)
		elif t2 == 1 and body != 0x10000000 and body != 1 and int(_tooltip.tip(id).get("at", 0)) != 4 \
				and int(_tooltip.tip(id).get("sd", 0)) <= 0:
			out.append(it)
	return out


## The desktop's Ispossible: 0 fine, 1 armour already has this stone's
## element (would be its opposite), 2 a weapon with another element, 4 at
## the cap, 6 armour with three elements already.
func possible(it: Dictionary) -> int:
	var s := element
	if int(it.get("type2", 5)) == 0:
		var a := int(it.get("atk_attr", -2))
		var pw := int(it.get("atk_attr_power", 0))
		if pw > 0 and a != s and a >= 0:
			return 2
		if pw >= int(WEAPON_CAP.get(max_level, 150)):
			return 4
		return 0
	var defs: Array = it.get("def_attr", [0, 0, 0, 0, 0, 0])
	var t := s ^ 1
	if int(defs[s]) > 0:
		return 1
	if int(defs[t]) >= int(ARMOR_CAP.get(max_level, 60)):
		return 4
	var used := 0
	for v in defs:
		if int(v) > 0:
			used += 1
	if int(defs[t]) == 0 and used >= 3:
		return 6
	return 0


## An item's element rows for removal: [element, text, value, cap].
func _elements(it: Dictionary) -> Array:
	var out := []
	var atk := int(it.get("atk_attr_power", 0))
	if int(it.get("type2", 5)) == 0:
		if atk > 0:
			var e := clampi(int(it.get("atk_attr", 0)), 0, 5)
			var b := Tooltip._band(atk, [0, 25, 75, 150, 175, 225, 300, 325, 375], [25, 50, 75, 25, 50, 75, 25, 50, 75])
			out.append([e, "%s Lv %d (%s P. Atk. %d)" % [ELEMENTS[e], b[0], ELEMENTS[e], atk], b[1], b[2]])
		return out
	var defs: Array = it.get("def_attr", [])
	for e in mini(defs.size(), 6):
		var v := int(defs[e])
		if v <= 0:
			continue
		var b := Tooltip._band(v, [0, 12, 30, 60, 72, 90, 120, 132, 150], [12, 18, 30, 12, 18, 30, 12, 18, 30])
		out.append([e, "%s Lv %d (%s P. Def. %d)" % [ELEMENTS[e ^ 1], b[0], ELEMENTS[e], v], b[1], b[2]])
	return out


# --------------------------------------------------------------- geometry

func size() -> Vector2:
	return Vector2(254, 363) if mode == "enchant" else Vector2(254, 378)


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - size() * u) * 0.5).floor()
	return Rect2(pos, size() * u)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "at", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns {"confirm": [text, data]} for the removal question.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close", "cancel":
			close()
		"item":
			sel = int(a["oid"])
			if mode == "remove" and inv.has(sel):
				rows = _elements(inv[sel])
				row = 0
		"ok":
			if mode == "enchant" and inv.has(sel):
				var why := possible(inv[sel])
				if REFUSE.has(why):
					notice = _sys(int(REFUSE[why]))
				elif why == 0:
					progress_at = Time.get_ticks_msec()
			elif mode == "remove" and inv.has(sel) and row < rows.size():
				var e := int(rows[row][0])
				var it: Dictionary = inv[sel]
				var shown := e if int(it.get("type2", 5)) == 0 else e ^ 1
				var name := str(InventoryWnd.item_info(int(it["item_id"]))[0])
				return {"confirm": [_sys(3146, [[0, name], [0, ELEMENTS[shown]]]), {"oid": sel, "element": e}]}
		"row":
			row = clampi(int(a["i"]), 0, maxi(rows.size() - 1, 0))
		"progress_cancel":
			progress_at = 0              # back to the window, the choice kept
		"notice":
			notice = ""
	return {}


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if mode == "" and notice == "":
		return
	if mode == "enchant" and progress_at > 0:
		_draw_progress(screen)
		return
	if mode == "enchant":
		_draw_enchant(screen)
	elif mode == "remove":
		_draw_remove(screen)
	if notice != "":
		_draw_notice(screen)


func _frame(screen: Vector2, title: String) -> Vector2:
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, size().x, size().y, title)
	_hit(Rect2(o + Vector2(size().x - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	return o


func _draw_enchant(screen: Vector2) -> void:
	var u: float = hw.u
	var o := _frame(screen, "Attribute Enchant")
	hw.label(o, 12, 35, "Attribute Enchanter", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(240, 26) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 57, str(InventoryWnd.item_info(stone)[0]), TEXT)
	hw.label(o, 12, 83, "Select Attribute Enchant Item", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 99) * u, Vector2(240, 225) * u), [2, 6, 8], [2, 6, 8])
	var list := candidates()
	_grid(o, Rect2(11, 104, 216, 216), list, 6, true)
	_button(o, Rect2(44, 326, 84, 27), "Confirm", inv.has(sel), "ok")
	_button(o, Rect2(127, 326, 84, 27), "Cancel", true, "cancel")


func _draw_remove(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := _frame(screen, "Remove Attribute")
	hw.label(o, 12, 35, "Select item below", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(240, 153) * u), [2, 6, 8], [2, 6, 8])
	var list := []
	for e in remove_list:
		if inv.has(int(e[0])):
			list.append(inv[int(e[0])])
	_grid(o, Rect2(11, 55, 216, 144), list, 4, false)
	hw.label(o, 12, 209, "Select Attribute for Deletion", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 225) * u, Vector2(240, 87) * u), [2, 6, 8], [2, 6, 8])
	for i in mini(rows.size(), 3):
		var y := 227.0 + 27.0 * i + (2.0 if i == 0 else 0.0)
		if i == row:
			var band := UI.tex(CH + "textback")
			var br := Rect2(o + Vector2(8, 227 + 27 * i) * u, Vector2(236, 27) * u)
			if band != null:
				ci.draw_texture_rect(band, br, false)
			else:
				ci.draw_rect(br, Color(0.85, 0.7, 0.4, 0.2))
		var radio := UI.tex(CH + ("radiobutton2" if i == row else "radiobutton1"))
		if radio != null:
			ci.draw_texture_rect_region(radio, Rect2(o + Vector2(14, 236 + 27 * i) * u, Vector2(12, 12) * u), Rect2(0, 0, 16, 16))
		hw.label(o, 34, 231 + 27 * i, str(rows[i][1]), TEXT)
		var e := int(rows[i][0])
		var g := Rect2(o + Vector2(33, 246 + 27 * i) * u, Vector2(208, 7) * u)
		var bg := UI.tex(CT + "Gauge_DF_Attribute_%s_bg" % GAUGE[e])
		var fg := UI.tex(CT + "Gauge_DF_Attribute_%s" % GAUGE[e])
		if bg != null:
			ci.draw_texture_rect(bg, g, false)
		if fg != null:
			ci.draw_texture_rect(fg, Rect2(g.position, Vector2(g.size.x * float(rows[i][2]) / maxf(float(rows[i][3]), 1.0), g.size.y)), false)
		_hit(Rect2(o + Vector2(8, 227 + 27 * i) * u, Vector2(236, 27) * u), "row", {"i": i})
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 317) * u, Vector2(240, 26) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 324, "Fee", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(143, 322) * u, Vector2(99, 16) * u), [2, 6, 8], [2, 6, 8])
	var fee := 0
	for e in remove_list:
		if int(e[0]) == sel:
			fee = int(e[1])
	hw.label_r(o, 239, 324, _commas(fee) if sel >= 0 else "", TEXT)
	_button(o, Rect2(28, 345, 100, 27), "Remove Attribute", inv.has(sel) and not rows.is_empty(), "ok")
	_button(o, Rect2(127, 345, 100, 27), "Close", true, "cancel")


## An item grid: 6 columns, `rows_n` rows showing; greyed items the stone
## cannot go on (enchant); the selected one framed, with its tooltip.
func _grid(o: Vector2, r: Rect2, list: Array, rows_n: int, fade: bool) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if slot != null:
		ci.draw_texture_rect_region(slot, Rect2(o + (r.position - Vector2(1, 0)) * u, r.size * u), Rect2(Vector2.ZERO, r.size))
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	var fs: int = hw.font.px(u)
	var sel_cell := Rect2()
	for i in mini(list.size(), rows_n * 6):
		var it: Dictionary = list[i]
		var cell := Rect2(o + (r.position + Vector2((i % 6) * 36.0, (i / 6) * 36.0)) * u, Vector2(32, 32) * u)
		var t := InventoryWnd.icon(int(it["item_id"]))
		var dim := fade and possible(it) != 0
		if t != null:
			ci.draw_texture_rect(t, cell, false, Color(1, 1, 1, 0.45) if dim else Color.WHITE)
		var e := int(it.get("enchant", 0))
		if e > 0:
			hw.font.text(ci, "+%d" % e, (cell.position + Vector2(1.0 * u, fs * 0.9)).floor(), fs, Color(1, 0.85, 0.4))
		if int(it["object_id"]) == sel:
			sel_cell = cell
			if frame != null:
				ci.draw_texture_rect_region(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
		_hit(cell, "item", {"oid": int(it["object_id"])})
	if list.is_empty():
		hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + r.size.y * 0.5 - 6.0,
			"Nothing this fits." if mode == "enchant" else "Nothing to remove.", Color8(150, 150, 150))
	if sel_cell.size.x > 0.0 and inv.has(sel):
		_tooltip.build(inv[sel], inv)
		var laid: Dictionary = _tooltip.layout(_tooltip.list, hw.font, fs, u)
		var sz: Vector2 = laid["size"] * u
		var at := Vector2(rect(Vector2(9999, 9999)).end.x + 6.0 * u, rect(Vector2(9999, 9999)).position.y)
		_tooltip.draw(ci, at.floor(), laid, hw.font, fs, u, hw)


## The retail 2 s bar before the request goes; Cancel returns to the list.
func _draw_progress(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var t := float(Time.get_ticks_msec() - progress_at) / PROGRESS_MS
	if hold >= 0.0:
		t = hold
	elif t >= 1.0:
		progress_at = 0
		if net != null and inv.has(sel):
			net.send_attr_enchant(sel)
		mode = ""                         # the result closes it anyway
		return
	var s := Vector2(312, 143)
	var r := Rect2(((screen - s * u) * 0.5).floor(), s * u)
	var o := r.position
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	hw.split9(CT + "Windows_DF_Drawer_Bg", r, [4, 58, 64], [4, 58, 64])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(10, 10) * u, Vector2(292, 92) * u), [2, 6, 8], [2, 6, 8])
	hw.label_c(o, 156, 46, "Attribute Enchanting..", TEXT)
	var bar := Rect2(o + Vector2(18, 86) * u, Vector2(277, 7) * u)
	var bg := UI.tex(CT + "Gauge_DF_Attribute_Earth_bg")
	var fg := UI.tex(CT + "Gauge_DF_Attribute_Earth")
	if bg != null:
		ci.draw_texture_rect(bg, bar, false)
	if fg != null:
		ci.draw_texture_rect(fg, Rect2(bar.position, Vector2(bar.size.x * t, bar.size.y)), false)
	_button(o, Rect2(115, 105, 82, 27), "Cancel", true, "progress_cancel")


func _draw_notice(screen: Vector2) -> void:
	var u: float = hw.u
	var lines := _wrap(notice, 280.0)
	var n := mini(lines.size(), 4)
	var s := Vector2(300, 50 + n * 15) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	for k in n:
		hw.label_c(r.position, 150, 12 + k * 15, str(lines[k]), TEXT)
	var br := Rect2(r.position + Vector2(110, 18 + n * 15) * u, Vector2(80, 24) * u)
	hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 150, 23 + n * 15, "OK", CAPTION)
	_hit(br.grow(4.0 * u), "notice")


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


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
