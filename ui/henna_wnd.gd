extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The Symbol Maker (docs_macro_henna_skillenchant_spec.md B): HennaListWnd
## ("Symbol Drawing" / "Delete": the dyes the class can draw, or the symbols
## worn) and HennaInfoWnd (the dye, the symbol, the stats before > after,
## <Previous / Confirm). The NPC's links bring HennaEquipList 0xEE /
## HennaRemoveList 0xE6; a row asks 0xC4 / 0x71 for its info page (0xE4 /
## 0xE7); <Previous asks the list again (0xC3 / 0x70), Confirm draws 0x6F /
## removes 0x72. Any button hides the info page first, as on the desktop.

const UI := preload("res://ui/l2ui.gd")
const Hennas := preload("res://ui/hennas.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const W := 273.0
const H := 363.0
const ROW := 53.0
const TEXT := Color8(220, 220, 220)
const GREY := Color8(168, 168, 168)
const STAT := Color8(163, 163, 163)
const VALUE := Color8(176, 155, 121)
const YELLOW := Color8(255, 255, 0)
const CAPTION := Color8(230, 220, 190)
const VIEW := Rect2(8, 54, 258, 265)

var hw = null
var net: Node = null
var page := ""                       # "" closed, "list", "info"
var mode := "draw"                   # "draw" / "remove"
var adena := 0
var rows: Array = []
var info := {}
var scroll := 0.0
var pos := Vector2(-1, -1)
var _hits: Array = []


func on_list(d: Dictionary) -> void:
	mode = str(d["mode"])
	adena = int(d["adena"])
	rows = d["rows"]
	scroll = 0.0
	page = "list"


func on_info(d: Dictionary) -> void:
	mode = str(d["mode"])
	adena = int(d["adena"])
	info = d
	page = "info"


func title() -> String:
	return "Symbol Drawing" if mode == "draw" else "Delete"


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(W, H) * u
	if pos.x < 0.0:
		return Rect2(Vector2(floorf(maxf(screen.x - s.x - 8.0 * u, 0.0)), floorf(maxf((screen.y - s.y) * 0.5, 0.0))), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - s.x, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, s.y), maxf(screen.y - s.y, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 30.0 * hw.u))


func view_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func scroll_by(px: float) -> void:
	scroll = clampf(scroll + px / hw.u, 0.0, maxf(rows.size() * ROW - VIEW.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "hn", "id": id}
	a.merge(extra)
	_hits.append([r, a])


func act(a: Dictionary) -> void:
	match str(a["id"]):
		"close":
			page = ""
		"row":
			var sid := int(a["sid"])
			net.send_henna(0xC4 if mode == "draw" else 0x71, sid)
		"prev":
			page = ""
			net.send_henna(0xC3 if mode == "draw" else 0x70, 0)
		"ok":
			page = ""
			net.send_henna(0x6F if mode == "draw" else 0x72, int(info["id"]))


## Cut to `w` window pixels with "..." (long dye names).
func _fit(t: String, w: float) -> String:
	var fs: int = hw.font.px(hw.u)
	if hw.font.width(t, fs) <= w * hw.u:
		return t
	while t.length() > 1 and hw.font.width(t + "...", fs) > w * hw.u:
		t = t.left(t.length() - 1)
	return t + "..."


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if page == "":
		return
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "hn", "id": "swallow"}])
	hw.frame(o, W, H, title(), CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(W - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "close")
	if page == "list":
		_draw_list(screen, o)
	else:
		_draw_info(o)


func _slot_icon(o: Vector2, at: Vector2, t: Texture2D) -> void:
	var u: float = hw.u
	var box := UI.tex(CT + "ItemWindow_DF_SlotBox_2x2")
	if box != null:
		hw.ci.draw_texture_rect_region(box, Rect2(o + at * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36))
	if t != null:
		hw.ci.draw_texture_rect(t, Rect2(o + (at + Vector2(2, 1)) * u, Vector2(32, 32) * u), false)


func _adena_line(o: Vector2, y: float, x: float) -> void:
	var u: float = hw.u
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(x, y) * u, Vector2(111, 16) * u), [2, 6, 8], [2, 6, 8])
	var ai := UI.tex(CT + "Icon_DF_Common_Adena")
	if ai != null:
		hw.ci.draw_texture_rect(ai, Rect2(o + Vector2(x - 23, y + 2) * u, Vector2(18, 13) * u), false)
	hw.label_r(o, x + 108, y + 1, _commas(adena), TEXT)


func _draw_list(screen: Vector2, o: Vector2) -> void:
	var u: float = hw.u
	hw.label(o, 13, 37, "Dye List" if mode == "draw" else "List of Symbols", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 52) * u, Vector2(261, 269) * u), [2, 6, 8], [2, 6, 8])
	var view := view_rect(screen)
	_hits.append([view, {"kind": "hn_view"}])
	if rows.is_empty():
		hw.label_c(o, W * 0.5, 120, "You have no dye to draw." if mode == "draw" else "No symbol is drawn.", GREY)
	for i in rows.size():
		var y := VIEW.position.y + i * ROW - scroll
		if y + ROW < VIEW.position.y or y > VIEW.end.y:
			continue
		var rr := Rect2(o + Vector2(VIEW.position.x, y) * u, Vector2(VIEW.size.x, ROW) * u).intersection(view)
		if rr.size.y < 4.0 * u:
			continue
		if i % 2 == 1:
			hw.ci.draw_rect(rr, Color8(60, 59, 60, 102))
		var row: Dictionary = rows[i]
		var sym := Hennas.symbol(int(row["id"]))
		if y >= VIEW.position.y - 4.0 and y + ROW <= VIEW.end.y + 4.0:
			var at := Vector2(VIEW.position.x + 7, y + 10)
			if mode == "draw":
				_slot_icon(o, at, InventoryWnd.icon(int(row["dye"])))
				hw.label(o, VIEW.position.x + 46, y + 9, _fit("%s x%d" % [str(InventoryWnd.item_info(int(row["dye"]))[0]), int(row["count"])], 205.0), TEXT)
			else:
				_slot_icon(o, at, Hennas.icon(int(row["id"])))
				hw.label(o, VIEW.position.x + 46, y + 4, str(sym[0]), TEXT)
				hw.label(o, VIEW.position.x + 47, y + 18, str(sym[1]), VALUE)
			var fy := y + 30 if mode == "draw" else y + 33
			hw.label(o, VIEW.position.x + 46, fy, "Fee : ", GREY)
			var fee := _commas(int(row["fee"]))
			var fx: float = VIEW.position.x + 46 + hw.font.width("Fee : ", hw.font.px(u)) / u
			hw.label(o, fx, fy, fee, TEXT)
			hw.label(o, fx + hw.font.width(fee, hw.font.px(u)) / u + 5, fy, "Adena", YELLOW)
		_hit(rr, "row", {"sid": int(row["id"])})
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 326) * u, Vector2(261, 29) * u), [2, 6, 8], [2, 6, 8])
	_adena_line(o, 333, 150)


func _draw_info(o: Vector2) -> void:
	var u: float = hw.u
	var sid := int(info["id"])
	var sym := Hennas.symbol(sid)
	var dye_name := str(InventoryWnd.item_info(int(info["dye"]))[0])
	var drawing := mode == "draw"
	var dye_y := 37.0 if drawing else 123.0
	var sym_y := 123.0 if drawing else 37.0
	# The dye.
	hw.label(o, 13, dye_y, "Dye Information", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, dye_y + 15) * u, Vector2(261, 63) * u), [2, 6, 8], [2, 6, 8])
	_slot_icon(o, Vector2(16, dye_y + 29), InventoryWnd.icon(int(info["dye"])))
	hw.label(o, 59, dye_y + 33, _fit("%s x%d" % [dye_name, int(info["count"])], 205.0), TEXT)
	hw.label(o, 59, dye_y + 49, "Fee : ", GREY)
	hw.label(o, 109, dye_y + 49, _commas(int(info["fee"])), TEXT)
	hw.label(o, 166, dye_y + 49, "Adena", YELLOW)
	# The symbol.
	hw.label(o, 13, sym_y, "Symbol Information", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, sym_y + 15) * u, Vector2(261, 63) * u), [2, 6, 8], [2, 6, 8])
	_slot_icon(o, Vector2(16, sym_y + 29), Hennas.icon(sid))
	hw.label(o, 59, sym_y + 33, ("" if drawing else "Delete:") + str(sym[0]), TEXT)
	hw.label(o, 59, sym_y + 50, str(sym[1]), VALUE)
	# Stats before > after.
	hw.label(o, 13, 211, "Change of Basic Ability", TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 226) * u, Vector2(261, 68) * u), [2, 6, 8], [2, 6, 8])
	var div := UI.tex(CT + "Divider_DF")
	if div != null:
		hw.ci.draw_texture_rect(div, Rect2(o + Vector2(132, 231) * u, Vector2(2, 48) * u), false)
	var now: Dictionary = info["now"]
	var after: Dictionary = info["after"]
	var cols := [[["STR", "str"], ["DEX", "dex"], ["CON", "con"]], [["INT", "int"], ["WIT", "wit"], ["MEN", "men"]]]
	for c in 2:
		var bx := 14.0 + 133.0 * c
		for k in 3:
			var st: Array = cols[c][k]
			var y := 232.0 + 16.0 * k
			hw.label(o, bx, y, str(st[0]), STAT)
			hw.label(o, bx + 49, y, str(int(now[st[1]])), VALUE)
			hw.label(o, bx + 75, y, ">", VALUE)
			hw.label(o, bx + 89, y, str(int(after[st[1]])), VALUE)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(4, 301) * u, Vector2(261, 29) * u), [2, 6, 8], [2, 6, 8])
	_adena_line(o, 307, 149)
	for b in [[Rect2(52, 331, 84, 27), "<Previous", "prev"], [Rect2(139, 331, 84, 27), "Confirm", "ok"]]:
		var br := Rect2(o + (b[0] as Rect2).position * u, (b[0] as Rect2).size * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, (b[0] as Rect2).position.x + 42, 338, str(b[1]), CAPTION)
		_hit(br, str(b[2]))
