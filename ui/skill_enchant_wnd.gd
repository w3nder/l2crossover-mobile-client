extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Skill enchanting (docs_macro_henna_skillenchant_spec.md C): the desktop's
## MagicSkillDrawerWnd, opened by the Skills window's Enchant Skill button.
## While it is open a tap on an enchantable skill picks it (RequestExEnchant
## SkillInfo D0:0E -> ExEnchantSkillInfo FE:2A): the current skill, the
## route grid (row 1 enchant up, row 2 the routes, row 3 refund), a choice
## asks its details (D0:46 -> FE:5E: the modified skill, the success rate,
## the codex / SP / adena), the button confirms (2054) and sends D0:0F normal,
## D0:32 blessed, D0:33 refund or D0:34 route change; ExEnchantSkillResult
## FE:A7 shows the outcome and the server refreshes the drawer itself.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const W := 447.0
const H := 513.0
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const VALUE := Color8(176, 155, 121)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const GOLD := Color8(255, 204, 0)
const ROWS_Y := [218.0, 261.0, 304.0]
const BOOKS := {0: 6622, 1: 9627, 2: 9625, 3: 9626}

var hw = null
var net: Node = null
var str_text: Callable           # (id) -> String, sysstring
var open := false
var pos := Vector2(-1, -1)
var beside := Rect2()            # the Skills window (nameplates sets it)
var skill := 0
var level := 0                   # the current level (1xx enchanted)
var can_add := false
var enchanted := false
var levels: Array = []           # route levels from FE:2A
var action := {}                 # {type, level, row, col}
var detail := {}                 # FE:5E
var blessed := false
var guide := ""
var sp := 0
var adena := 0
var result_at := 0
var result_ok := false
var _hits: Array = []


func reset() -> void:
	skill = 0
	levels = []
	action = {}
	detail = {}
	guide = _s(2048) + " " + "To begin, tap one of your highlighted skills in the Skills window."


func _s(id: int) -> String:
	return str(str_text.call(id)) if str_text.is_valid() else ""


## The skill's highest normal level (a refund from x01 goes back to it).
func base_level() -> int:
	ShortcutWnd.skill_detail(skill, 1)
	var levels_d: Variant = ShortcutWnd._details.get(skill / 100, {}).get(str(skill))
	var best := 1
	if levels_d is Dictionary:
		for k in levels_d:
			if int(k) < 100:
				best = maxi(best, int(k))
	return best


static func route(lv: int) -> int:
	return lv / 100


## FE:2A: the skill picked (or refreshed after an attempt).
func on_info(d: Dictionary) -> void:
	skill = int(d["id"])
	level = int(d["level"])
	can_add = bool(d["can_add"])
	enchanted = bool(d["enchanted"])
	levels = d["levels"]
	action = {}
	detail = {}
	if can_add and not enchanted:
		guide = _s(2047)
	elif can_add and enchanted:
		guide = _s(2043) + _s(2044) + _s(2204)
		# The desktop picks "+1 on the current route" for you.
		_choose(0, route(level) - 1, level + 1, 1 if blessed else 0)
	elif enchanted:
		guide = _s(2046)
	else:
		guide = _s(2041)


func on_detail(d: Dictionary) -> void:
	detail = d


func on_result(ok: bool) -> void:
	result_ok = ok
	result_at = Time.get_ticks_msec()
	guide = (_s(2054) + " " + _s(2055)) if ok else (_s(2062) + " " + _s(2063))


func _choose(row: int, col: int, lv: int, type: int) -> void:
	action = {"row": row, "col": col, "level": lv, "type": type}
	detail = {}
	net.send_ench_skill("detail", type, skill, lv)


func button_label() -> String:
	match int(action.get("type", -1)):
		0:
			return "Enchant Skill"
		1:
			return "Blessed Enchant"
		2:
			return "Refund"
		3:
			return "Change Route"
	return "Enchant Skill"


func button_enabled() -> bool:
	if action.is_empty() or detail.is_empty():
		return false
	if int(action["type"]) == 3 and int(action["level"]) == level:
		return false
	if int(action["row"]) == 1 and not enchanted:
		return false
	return true


# ------------------------------------------------------------------ rects

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(W, H) * u
	if pos.x < 0.0:
		# Beside the Skills window (its skills are what you pick), right of
		# it when that fits, else left, else over it.
		var y := floorf(maxf((screen.y - s.y) * 0.5, 0.0))
		if beside.size.x > 0.0:
			if beside.end.x + s.x <= screen.x:
				return Rect2(Vector2(beside.end.x, y), s)
			if beside.position.x - s.x >= 0.0:
				return Rect2(Vector2(beside.position.x - s.x, y), s)
		return Rect2(((screen - s) * 0.5).floor().max(Vector2.ZERO), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - s.x, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, s.y), maxf(screen.y - s.y, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x, 27.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "se", "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A tap. May return {"confirm": text}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
			reset()
		"cell":
			var row := int(a["row"])
			var col := int(a["col"])
			var r1 := (col + 1) * 100
			if row == 0:
				var lv := r1 + 1 if not enchanted else level + 1
				_choose(0, col, lv, 1 if blessed else 0)
				guide = _s(2050) if blessed else _s(2051)
			elif row == 1:
				if not enchanted:
					_choose(1, col, r1 + 1, 1 if blessed else 0)
				elif route(level) - 1 == col:
					_choose(1, col, level, 3)
					guide = _s(2203)
				else:
					_choose(1, col, r1 + level % 100, 3)
					guide = _s(2052)
			else:
				_choose(2, col, level - 1, 2)
				guide = _s(2053)
		"blessed":
			blessed = not blessed
			if not action.is_empty() and int(action["type"]) in [0, 1]:
				_choose(int(action["row"]), int(action["col"]), int(action["level"]), 1 if blessed else 0)
				guide = _s(2050) if blessed else _s(2051)
		"go":
			return {"confirm": _s(2054)}
	return {}


## The confirmation's OK: the action packet.
func confirmed() -> void:
	if action.is_empty():
		return
	net.send_ench_skill("do", int(action["type"]), skill, int(action["level"]))


# ------------------------------------------------------------------- draw

static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


func _box(o: Vector2, r: Rect2) -> void:
	var u: float = hw.u
	hw.split9(CT + "GroupBox_DF", Rect2(o + r.position * u, r.size * u), [2, 6, 8], [2, 6, 8])


func _icon(o: Vector2, at: Vector2, t: Texture2D) -> void:
	var u: float = hw.u
	var box := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if box != null:
		hw.ci.draw_texture_rect_region(box, Rect2(o + (at - Vector2(1, 1)) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36))
	if t != null:
		hw.ci.draw_texture_rect(t, Rect2(o + at * u, Vector2(32, 32) * u), false)


## Text wrapped to `w` window pixels, at most `lines` lines.
func _para(o: Vector2, x: float, y: float, text: String, w: float, lines: int, colour: Color) -> void:
	var fs: int = hw.font.px(hw.u)
	var words := text.split(" ", false)
	var cur := ""
	var n := 0
	for wd in words:
		var t := wd if cur == "" else cur + " " + wd
		if hw.font.width(t, fs) > w * hw.u and cur != "":
			hw.label(o, x, y + 14 * n, cur, colour)
			n += 1
			cur = wd
			if n >= lines:
				return
		else:
			cur = t
	if cur != "" and n < lines:
		hw.label(o, x, y + 14 * n, cur, colour)


func _skill_box(o: Vector2, x: float, lv: int, desc_text: String) -> void:
	var u: float = hw.u
	var info := ShortcutWnd.skill_info(skill, lv)
	_icon(o, Vector2(x + 4, 95 + 27), ShortcutWnd.icon_tex(str(info[1])))
	var det := ShortcutWnd.skill_detail(skill, lv)
	var name := str(info[0])
	hw.label(o, x + 46, 99 + 27, name, TEXT)
	var shown_lv := lv % 100 if lv > 100 else lv
	hw.label(o, x + 46 + hw.font.width(name, hw.font.px(u)) / u + 5, 99 + 27, "Lv %d" % shown_lv, GOLD)
	if lv > 100:
		hw.label(o, x + 46, 113 + 27, str(det.get("enchant_name", "")), VALUE)
	_para(o, x + 6, 137 + 27, desc_text, 200, 2, TEXT)


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "se", "id": "swallow"}])
	# Windows_DF_Drawer_Bg is a 64 px nine-slice.
	hw.split9(CT + "Windows_DF_Drawer_Bg", Rect2(o + Vector2(0, 27) * u, Vector2(447, 486) * u), [4, 58, 64], [4, 58, 64])
	# D-local y + 27 below.
	_box(o, Rect2(8, 35, 431, 60))
	_para(o, 16, 44, guide, 410, 3, TEXT)
	hw.label(o, 15, 101, "Current Skill", TEXT)
	_box(o, Rect2(8, 117, 213, 100))
	hw.label(o, 233, 101, "Modified Skill", TEXT)
	_box(o, Rect2(226, 117, 213, 100))
	var arrow := UI.tex(CT + "SkillWnd_DF_ExpectationSkillArrow")
	if arrow != null:
		hw.ci.draw_texture_rect_region(arrow, Rect2(o + Vector2(217, 131) * u, Vector2(16, 13) * u), Rect2(0, 0, 16, 13))
	if skill != 0:
		_skill_box(o, 8, level, _s(2207) if enchanted else _s(2040))
		if not action.is_empty():
			var tl := int(action["level"])
			var tdesc := ""
			if int(action["type"]) == 2:
				tdesc = _s(2208) if tl % 100 == 0 else _s(2209)
			elif int(action["type"]) == 3 and tl == level:
				tdesc = _s(2210)
			else:
				tdesc = str(ShortcutWnd.skill_detail(skill, tl).get("enchant_desc", ""))
			_skill_box(o, 226, tl if tl % 100 != 0 else base_level(), tdesc)
			if not detail.is_empty() and int(detail["type"]) in [0, 1]:
				hw.label(o, 232, 198, "Success %d %%" % int(detail["rate"]), GOLD)
			elif not detail.is_empty() and int(detail["type"]) == 2:
				hw.label(o, 232, 198, "Refund Ratio 80 %", GOLD)
	# The route grid.
	hw.label(o, 15, 223, "Enchanting Options", TEXT)
	_box(o, Rect2(8, 240, 431, 132))
	var grid := UI.tex(CT + "SkillWnd_DF_ResearchRootSlotBG")
	if grid != null:
		hw.ci.draw_texture_rect_region(grid, Rect2(o + Vector2(12, 245) * u, Vector2(423, 122) * u), Rect2(4, 5, 423, 122))
	if skill != 0:
		_draw_grid(o)
	# Materials.
	hw.label(o, 15, 378, "Required Ingredients", TEXT)
	var cb := "CheckBox_checked" if blessed else "CheckBox"
	if enchanted and not can_add:
		cb += "_unable"
	var cbt := UI.tex("L2UI/" + cb)
	if cbt != null:
		hw.ci.draw_texture_rect(cbt, Rect2(o + Vector2(313, 378) * u, Vector2(13, 13) * u), false)
	hw.label(o, 330, 378, "Blessed Enchant", TEXT)
	_hit(Rect2(o + Vector2(306, 372) * u, Vector2(133, 24) * u), "blessed")
	_box(o, Rect2(8, 395, 431, 43))
	if not detail.is_empty():
		_draw_materials(o)
	# Available SP / adena.
	_box(o, Rect2(8, 443, 213, 32))
	hw.label(o, 16, 453, "Available SP", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(103, 450) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 211, 452, _commas(sp), TEXT)
	_box(o, Rect2(226, 443, 213, 32))
	hw.label(o, 234, 453, "Adena", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(321, 450) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 429, 452, _commas(adena), TEXT)
	# Buttons.
	var en := button_enabled()
	var br := Rect2(o + Vector2(205, 479) * u, Vector2(150, 27) * u)
	hw.split9(CT + ("Button_DF" if en else "Button_DF_Disable"), br, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, 280, 485, button_label(), CAPTION if en else OFF)
	if en:
		_hit(br, "go")
	var cr := Rect2(o + Vector2(356, 479) * u, Vector2(84, 27) * u)
	hw.split9(CT + "Button_DF", cr, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, 398, 485, "Close", CAPTION)
	_hit(cr, "close")
	# The outcome: a short flash of colour over the current skill.
	var age := Time.get_ticks_msec() - result_at
	if result_at > 0 and age < 900:
		var a := 1.0 - age / 900.0
		hw.ci.draw_rect(Rect2(o + Vector2(11, 121) * u, Vector2(36, 36) * u),
			Color(1, 0.85, 0.3, 0.6 * a) if result_ok else Color(0.9, 0.2, 0.1, 0.6 * a))


func _draw_grid(o: Vector2) -> void:
	var u: float = hw.u
	var cur_col := route(level) - 1 if enchanted else -1
	var n := level % 100 if enchanted else 0
	var num := UI.tex(CT + "SkillWnd_DF_Icon_Enchant_Number")
	for lv in levels:
		var col := route(int(lv)) - 1
		if col < 0 or col > 9:
			continue
		var x := 13.0 + 43.0 * col
		# Row 1: enchant up.
		if can_add and (not enchanted or col == cur_col):
			var c1 := Rect2(o + Vector2(x, ROWS_Y[0] + 27) * u, Vector2(34, 34) * u)
			if num != null:
				hw.ci.draw_texture_rect_region(num, c1, Rect2(0, 0, 34, 34))
			hw.label_c(o, x + 17, ROWS_Y[0] + 27 + 10, "+%d" % (n + 1), TEXT)
			_hit(c1, "cell", {"row": 0, "col": col})
			_mark(o, c1, 0, col)
		# Row 2: the route's icon.
		var c2 := Rect2(o + Vector2(x, ROWS_Y[1] + 27) * u, Vector2(34, 34) * u)
		var icon_name := str(ShortcutWnd.skill_detail(skill, (col + 1) * 100 + 1).get("enchant_icon", ""))
		var it := UI.tex(CT + "SkillWnd_DF_Icon_Enchant_" + icon_name) if icon_name != "" else null
		if it != null:
			hw.ci.draw_texture_rect_region(it, c2, Rect2(0, 0, 34, 34))
		else:
			hw.ci.draw_rect(c2, Color(0.2, 0.2, 0.25, 0.8))
		if col == cur_col:
			var fr := UI.tex(CT + "SkillWnd_DF_ResearchSkill")
			if fr != null:
				hw.ci.draw_texture_rect_region(fr, c2, Rect2(0, 0, 34, 34))
		_hit(c2, "cell", {"row": 1, "col": col})
		_mark(o, c2, 1, col)
		# Row 3: refund one step.
		if enchanted and col == cur_col:
			var c3 := Rect2(o + Vector2(x, ROWS_Y[2] + 27) * u, Vector2(34, 34) * u)
			if num != null:
				hw.ci.draw_texture_rect_region(num, c3, Rect2(0, 0, 34, 34))
			hw.label_c(o, x + 17, ROWS_Y[2] + 27 + 10, "+%d" % (n - 1), TEXT)
			_hit(c3, "cell", {"row": 2, "col": col})
			_mark(o, c3, 2, col)


func _mark(_o: Vector2, c: Rect2, row: int, col: int) -> void:
	if action.is_empty() or int(action["row"]) != row or int(action["col"]) != col:
		return
	var sel := UI.tex("L2UI/item_click")
	if sel != null:
		hw.ci.draw_texture_rect_region(sel, c, Rect2(0, 0, 34, 34))
	else:
		hw.ci.draw_rect(c, Color8(80, 220, 255), false, 2.0)


func _draw_materials(o: Vector2) -> void:
	var u: float = hw.u
	var t := int(detail["type"])
	var book := 0
	var book_n := 0
	var need_adena := 0
	for pair in detail["items"]:
		if int(pair[0]) == 57:
			need_adena = int(pair[1])
		else:
			book = int(pair[0])
			book_n = int(pair[1])
	if book == 0:
		book = int(BOOKS.get(t, 0))
	var mats := []
	if book_n > 0:
		mats.append([InventoryWnd.icon(book), str(InventoryWnd.item_info(book)[0]), "x %d" % book_n])
	mats.append([ShortcutWnd.icon_tex("etc_sp_point_i00"), "Refund SP" if t == 2 else "Required SP", _commas(int(detail["sp"]))])
	mats.append([UI.tex(CT + "Icon_DF_Common_Adena"), "Need Adena", _commas(need_adena)])
	for k in mats.size():
		var x := 13.0 + 142.0 * k
		_icon(o, Vector2(x, 399), mats[k][0])
		var nm := str(mats[k][1])
		while nm.length() > 3 and hw.font.width(nm, hw.font.px(u)) > 95.0 * u:
			nm = nm.left(nm.length() - 1)
		hw.label(o, x + 41, 400, nm, TEXT)
		hw.label(o, x + 41, 416, str(mats[k][2]), VALUE)
