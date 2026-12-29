extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The Skill Trainer windows (the desktop's SkillTrainListWnd and
## SkillTrainInfoWnd) that a class master / trainer opens. Spec:
## mobile_client/docs_skill_train_spec.md (live interface.xdat + the two
## scripts + the server's AcquireSkill packets, checked against screenshots).
##
## The list (274 x 384): "Skill List", one 38 px row per learnable skill
## (slot + icon, name, "Lv n  Required SP : cost", odd rows striped), a
## scrolling viewport, the player's SP. A tap on a row asks the server for
## the skill (RequestAcquireSkillInfo 0x73); its answer (AcquireSkillInfo
## 0x91) opens the info page (274 x 390): Description (icon, name, Lv, type,
## MP cost, range - hidden for self skills - and the text), Requirements (SP,
## the items: "name X count"), SP, Learn (RequestAcquireSkill 0x7C) and List
## (back, nothing sent). A fresh AcquireSkillList (0x90, after learning)
## shows the list again; AcquireSkillDone (0x94) closes the info page, and
## when nothing is left the server only says so in chat. Clan types (2, 3)
## count clan reputation instead of SP; a squad's skill (3) is learned by one
## unit, picked under the requirements (browser_client's train.jsx).

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const W := 274.0
const LIST_H := 384.0
const INFO_H := 390.0
const UNIT_H := 26.0             # the squad row of a type 3 info page
const RED := Color8(255, 90, 80)
const ROW := 38.0
## The list's scroll viewport, window-local (the tree minus its scrollbar).
const VIEW := Rect2(8, 55, 242, 265)
const GREY := Color8(163, 163, 163)
const TAN := Color8(176, 155, 121)
const LABEL := Color8(220, 220, 220)
const DESC := Color8(178, 190, 207)
const OPERATE := {0: "Active Skill", 1: "Active Skill", 2: "Passive Skill", 3: "Toggle Skill"}

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var page := ""                   # "" closed, "list", "info"
var pos := Vector2(-1, -1)       # screen position of both pages; -1: not placed
var type := 0                    # AcquireSkillType of the open list
var rows: Array = []             # [{id, level, sp}] in packet order
var info := {}                   # the AcquireSkillInfo being shown
var scroll := 0.0                # list pixels scrolled
var sp := 0                      # the player's SP (main.gd keeps it current)
var rep := 0                     # the clan's reputation (nameplates.gd)
var units: Array = [[0, "Main Clan"]]   # [unit type, name] a squad skill can go to
var unit := 0
var busy_until := 0              # Learn was pressed: until the answer is here
var pressed := -1                # the row just tapped (its highlight)
var pressed_until := 0


func height() -> float:
	return INFO_H + _dy() if page == "info" else LIST_H


## How much further down the bottom of a squad skill's info page is.
func _dy() -> float:
	return UNIT_H if type == 3 and page == "info" else 0.0


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(screen.x * 0.5 - W * u * 0.5), floorf(maxf(screen.y * 0.5 - INFO_H * u * 0.5, 0.0)))
	var y := minf(pos.y, maxf(screen.y - height() * u, 0.0))
	return Rect2(Vector2(pos.x, y), Vector2(W, height()) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func close_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(W - 28.0, 3.0) * hw.u, Vector2(24, 24) * hw.u)


func view_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func learn_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(53, 356 + _dy()) * hw.u, Vector2(84, 27) * hw.u)


func list_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(139, 356 + _dy()) * hw.u, Vector2(84, 27) * hw.u)


## The squad row's two buttons (d -1 / 1).
func unit_rect(screen: Vector2, d: int) -> Rect2:
	return Rect2(rect(screen).position + Vector2(70.0 if d < 0 else 238.0, 326.0) * hw.u, Vector2(26, 24) * hw.u)


func step_unit(d: int) -> void:
	unit = int(units[posmod(_unit_i() + d, units.size())][0])


func _unit_i() -> int:
	for i in units.size():
		if int(units[i][0]) == unit:
			return i
	return 0


## What learning costs comes out of this.
func own() -> int:
	return rep if clan() else sp


## Learn, once until the server has answered.
func learn() -> bool:
	if Time.get_ticks_msec() < busy_until:
		return false
	busy_until = Time.get_ticks_msec() + 1500
	return true


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func clan() -> bool:
	return type == 2 or type == 3


## AcquireSkillList: the list, shown (the info page goes).
func set_list(d: Dictionary) -> void:
	type = int(d.get("type", 0))
	rows = []
	for s in d.get("skills", []):
		rows.append({"id": int(s["id"]), "level": int(s["level"]), "sp": int(s["sp"])})
	scroll = 0.0
	busy_until = 0
	page = "list"


## AcquireSkillInfo: the info page.
func set_info(d: Dictionary) -> void:
	if page == "" or int(d.get("type", 0)) != type:
		return
	info = d
	page = "info"


func back_to_list() -> void:
	page = "list" if not rows.is_empty() else ""
	scroll = 0.0


func scroll_by(px: float) -> void:
	var most := maxf(rows.size() * ROW - VIEW.size.y, 0.0)
	scroll = clampf(scroll + px / hw.u, 0.0, most)


func hits(screen: Vector2) -> Array:
	var u: float = hw.u
	var out := [[rect(screen), {"kind": "swallow"}]]
	if page == "list":
		var vr := view_rect(screen)
		out.append([vr, {"kind": "st_view"}])
		for i in rows.size():
			var r := Rect2(vr.position + Vector2(0, i * ROW - scroll) * u, Vector2(VIEW.size.x, ROW) * u)
			if vr.intersects(r) and vr.has_point(r.get_center()):
				out.append([r.intersection(vr), {"kind": "st_row", "row": i}])
	elif page == "info":
		out.append([learn_rect(screen), {"kind": "st_learn"}])
		out.append([list_rect(screen), {"kind": "st_list"}])
		if type == 3:
			out.append([unit_rect(screen, -1).grow(3.0 * u), {"kind": "st_unit", "d": -1}])
			out.append([unit_rect(screen, 1).grow(3.0 * u), {"kind": "st_unit", "d": 1}])
	out.append([close_rect(screen).grow(4.0 * u), {"kind": "st_close"}])
	return out


func tapped_row(i: int) -> void:
	pressed = i
	pressed_until = Time.get_ticks_msec() + 400


func draw(screen: Vector2) -> void:
	if page == "":
		return
	var o := rect(screen).position
	hw.frame(o, W, height(), "Clan's Skill Trainer" if clan() else "Skill Trainer")
	if page == "list":
		_draw_list(screen, o)
	else:
		_draw_info(o)


## A texture region cut to `clip`.
func _clipped(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k))


func _draw_list(screen: Vector2, o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	hw.label(o, 13, 37, "Skill List", LABEL)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 52) * u, Vector2(261, 271) * u), [2, 6, 8], [2, 6, 8])
	var vr := view_rect(screen)
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var fs: int = hw.font.px(u)
	var cost_label := "Req. Reputation : " if clan() else "Required SP : "
	scroll_by(0.0)
	for i in rows.size():
		var top := VIEW.position.y + i * ROW - scroll
		if top + ROW < VIEW.position.y or top > VIEW.end.y:
			continue
		var r: Dictionary = rows[i]
		# Odd rows striped (textbackline: a flat RGBA 60,59,60,102).
		if i % 2 == 1:
			var stripe := Rect2(o + Vector2(15, top + 1) * u, Vector2(235, 37) * u).intersection(vr)
			if stripe.size.y > 0.0:
				ci.draw_rect(stripe, Color8(60, 59, 60, 102))
		if i == pressed and Time.get_ticks_msec() < pressed_until:
			var hl := Rect2(o + Vector2(8, top) * u, Vector2(242, ROW) * u).intersection(vr)
			if hl.size.y > 0.0:
				ci.draw_rect(hl, Color8(164, 164, 164, 60))
		if slot != null:
			_clipped(slot, Rect2(o + Vector2(21, top + 2) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36), vr)
		var info_row := ShortcutWnd.skill_info(int(r["id"]), int(r["level"]))
		var t := ShortcutWnd.icon_tex(str(info_row[1]))
		if t != null:
			_clipped(t, Rect2(o + Vector2(23, top + 3) * u, Vector2(32, 32) * u), Rect2(Vector2.ZERO, t.get_size()), vr)
		# Text only for rows whose lines are wholly in view.
		if top + 5 >= VIEW.position.y - 1 and top + 34 <= VIEW.end.y:
			hw.label(o, 60, top + 5, str(info_row[0]), Color.WHITE)
			hw.label(o, 61, top + 21, "Lv", GREY)
			hw.label(o, 76, top + 21, str(r["level"]), TAN)
			hw.label(o, 98, top + 21, cost_label, GREY)
			var cw: float = hw.font.width(cost_label, fs) / u
			hw.label(o, 98 + cw, top + 21, _commas(int(r["sp"])), RED if int(r["sp"]) > own() else TAN)
	# Scroll position: a thin bar at the viewport's right.
	var total := rows.size() * ROW
	if total > VIEW.size.y:
		var track := VIEW.size.y - 8.0
		var th := maxf(track * VIEW.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * scroll / (total - VIEW.size.y)
		ci.draw_rect(Rect2(vr.position + Vector2(VIEW.size.x + 4.0, 4.0) * u, Vector2(3.0, track) * u),
			Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(vr.position + Vector2(VIEW.size.x + 4.0, ty) * u, Vector2(3.0, th) * u),
			Color8(176, 146, 92, 216))
	# SP.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 328) * u, Vector2(261, 47) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 94, 335, "Clan Rep" if clan() else "SP", LABEL)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(151, 333) * u, Vector2(111, 16) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 260, 334, _commas(own()), LABEL)


func _draw_info(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var id := int(info.get("id", 0))
	var level := int(info.get("level", 1))
	var row := ShortcutWnd.skill_info(id, level)
	var d := ShortcutWnd.skill_detail(id, level)
	var fs: int = hw.font.px(u)
	# Description.
	hw.label(o, 13, 37, "Description", LABEL)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 52) * u, Vector2(261, 174) * u), [2, 6, 8], [2, 6, 8])
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if slot != null:
		ci.draw_texture_rect_region(slot, Rect2(o + Vector2(10, 57) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36))
	var t := ShortcutWnd.icon_tex(str(row[1]))
	if t != null:
		ci.draw_texture_rect(t, Rect2(o + Vector2(12, 58) * u, Vector2(32, 32) * u), false)
	var fr := UI.tex(CT + "ItemWindow_DF_Frame")
	if fr != null:
		ci.draw_texture_rect_region(fr, Rect2(o + Vector2(11, 57) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
	hw.label(o, 52, 61, str(row[0]), LABEL)
	hw.label(o, 52, 78, "Lv", GREY)
	hw.label(o, 72, 78, str(level), TAN)
	hw.label(o, 93, 78, str(OPERATE.get(int(row[3]) if row.size() > 3 else 0, "Active Skill")), TAN)
	hw.label(o, 13, 97, "MP Cost", GREY)
	hw.label(o, 67, 97, ":", GREY)
	hw.label(o, 76, 97, str(d.get("mp", 0)), TAN)
	if float(d.get("range", -1)) >= 0.0:
		hw.label(o, 14, 113, "Range", GREY)
		hw.label(o, 67, 113, ":", GREY)
		hw.label(o, 76, 113, str(d.get("range", 0)), TAN)
	var y := 144.0
	for line in _wrap(str(d.get("desc", "")), 250.0, fs, u):
		if y + 13.0 > 144.0 + 77.0:
			break
		hw.label(o, 12, y, line, DESC)
		y += 15.0
	# Requirements.
	hw.label(o, 13, 234, "Requirements", LABEL)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 250) * u, Vector2(261, 73) * u), [2, 6, 8], [2, 6, 8])
	var need_label := "Req. Reputation" if clan() else "Required SP"
	hw.label(o, 12, 257, need_label, GREY)
	var nw: float = hw.font.width(need_label, fs) / u
	hw.label(o, 12 + nw + 11, 257, ":", GREY)
	hw.label(o, 12 + nw + 25, 257, _commas(int(info.get("sp", 0))), RED if int(info.get("sp", 0)) > own() else TAN)
	# The required items: the desktop shows only the last one; all of them
	# here, one under the other while they fit.
	var iy := 276.0
	for it in info.get("items", []):
		if iy + 32.0 > 250.0 + 73.0 + 2.0:
			break
		var iid := int(it["item_id"])
		var itex := InventoryWnd.icon(iid)
		if itex != null:
			ci.draw_texture_rect(itex, Rect2(o + Vector2(14, iy) * u, Vector2(32, 32) * u), false)
		hw.label(o, 52, iy + 2, "%s X %d" % [str(InventoryWnd.item_info(iid)[0]), int(it["count"])], LABEL)
		iy += 36.0
	# The unit a squad's skill is for.
	var dy := _dy()
	if dy > 0.0:
		hw.label(o, 12, 331, "Squad", LABEL)
		for b in [[70.0, "<"], [238.0, ">"]]:
			hw.split9(CT + "Button_DF", Rect2(o + Vector2(float(b[0]), 326) * u, Vector2(26, 24) * u), [4, 24, 28], [5, 21, 26])
			hw.label_c(o, float(b[0]) + 13, 331, str(b[1]), Color8(230, 220, 190))
		hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(100, 327) * u, Vector2(134, 22) * u), [2, 6, 8], [2, 6, 8])
		hw.label_c(o, 167, 331, str(units[_unit_i()][1]), TAN)
	# SP, Learn, List.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 328 + dy) * u, Vector2(261, 27) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 146, 335 + dy, "Clan Rep" if clan() else "SP", LABEL)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(151, 333 + dy) * u, Vector2(111, 16) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 258, 335 + dy, _commas(own()), LABEL)
	for pair in [[Vector2(53, 356 + dy), "Learn"], [Vector2(139, 356 + dy), "List"]]:
		hw.split9(CT + "Button_DF", Rect2(o + pair[0] * u, Vector2(84, 27) * u), [4, 24, 28], [5, 21, 26])
		hw.label_c(o, pair[0].x + 42, pair[0].y + 6, str(pair[1]), Color8(230, 220, 190))


func _wrap(text: String, width: float, fs: int, u: float) -> Array:
	var out := []
	var line := ""
	for word in text.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
	if line != "":
		out.append(line)
	return out


static func _commas(n: int) -> String:
	var s := str(n)
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return s + out
