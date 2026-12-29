extends RefCounted
##
## The character's buffs (the desktop's AbnormalStatusWnd): the icons of
## what is on us, right of the status window, from AbnormalStatusUpdate
## (0x85). Retail H5 rules (AbnormalStatusWnd.uc, the l2aqua backup copy):
## 24 px icons on the AbnormalBack square, 12 to a row; the buffs first
## (as many rows as they need), then songs and dances on a row of their own
## (Skillgrp is_magic 3), then debuffs (Skillgrp debuff 1). A small frame
## down the left side (Frame_DF_Ver_Small) moves it.
##
## The desktop shows a buff's name, level, remaining time and description
## as the mouse rests on it and cancels it on a click (RequestDispel D0:4B,
## buffs only - system message 2318 otherwise). A finger has no hover, so a
## tap shows those details in a bubble, and cancelling is a button in the
## bubble: a stray tap never throws a buff away.
##
## A phone has no room for rows of icons: a button left of the frame hides
## them (only the button stays, the first buff's icon with the count on it)
## and shows them again. Shown by default.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const CT := "L2UI_CT1/"
const MAXCOL := 12
const FRAME := 12.0
const CELL := 26.0
const BTN := 24.0                 # the hide / show button, left of the frame
const TEXT := Color8(220, 220, 220)
const TIP := Color8(178, 190, 207)
const GREY := Color8(163, 163, 163)
const TAN := Color8(176, 155, 121)

var hw = null
var list: Array = []             # [{skill, level, time (s, -1 = no end)}] as the server sent them
var got_at := 0                  # when (msec) the list came
var pos := Vector2(-1, -1)       # screen position; -1: right of the status window
var left_of := 0.0               # the status window's right edge (screen px)
var tip := -1                    # the icon whose details show (index into list)
var shown := true                # the icons, or only the hide / show button
var _cells: Array = []           # [[Rect2, list index]] as drawn


var server_list: Array = []      # AbnormalStatusUpdate
var short := {}                  # ShortBuffStatusUpdate: the potion buff
var etc: Array = []              # EtcStatusUpdate as skill icons, in the desktop's order


func set_list(l: Array) -> void:
	got_at = Time.get_ticks_msec()
	server_list = l
	for e in server_list:
		e["got"] = got_at
	_rebuild()


## ShortBuffStatusUpdate (0xFA): the healing-potion buff, first in the
## last row; (0, 0, 0) clears it.
func set_short(skill: int, level: int, time: int) -> void:
	short = {} if skill <= 0 else {"skill": skill, "level": level, "time": time,
		"got": Time.get_ticks_msec(), "extra": true}
	_rebuild()


## EtcStatusUpdate (0xF9): each non-zero field as its skill icon, the
## desktop's order (death penalty, force, weight, chat block, danger area,
## weapon / armor grade penalty, charm of courage, souls).
const ETC_SKILLS := [["death", 5076], ["charges", 4271], ["weight", 4270], ["chat_block", 4269],
	["danger", 4268], ["wgrade", 6209], ["agrade", 6213], ["charm", 5041], ["souls", 5446]]

func set_etc(d: Dictionary) -> void:
	etc = []
	for e in ETC_SKILLS:
		var v := int(d.get(e[0], 0))
		if v > 0:
			etc.append({"skill": e[1], "level": v, "time": -1, "extra": true})
	_rebuild()


## The icons drawn: the buffs, then the last row (potion + status icons).
func _rebuild() -> void:
	list = server_list.duplicate()
	if not short.is_empty():
		list.append(short)
	list.append_array(etc)
	if tip >= list.size():
		tip = -1


## What kind of row a skill goes on: 0 buff, 1 song / dance, 2 debuff.
static func kind_of(id: int, level: int) -> int:
	var d := ShortcutWnd.skill_detail(id, level)
	if int(d.get("debuff", 0)) == 1:
		return 2
	if int(d.get("magic", 0)) == 3:
		return 1
	return 0


## The rows, in the desktop's order: [[list index, ...], ...].
func rows() -> Array:
	var groups := [[], [], [], []]
	for i in list.size():
		if list[i].get("extra", false):
			groups[3].append(i)
		else:
			groups[kind_of(int(list[i]["skill"]), int(list[i]["level"]))].append(i)
	var out := []
	for g in groups:
		for start in range(0, g.size(), MAXCOL):
			out.append(g.slice(start, start + MAXCOL))
	return out


func remaining(i: int) -> int:
	var t := int(list[i]["time"])
	if t < 0:
		return -1
	return maxi(t - (Time.get_ticks_msec() - int(list[i].get("got", got_at))) / 1000, 0)


func rect(_screen: Vector2) -> Rect2:
	var u: float = hw.u
	var rs := rows()
	var cols := 0
	for r in rs:
		cols = maxi(cols, (r as Array).size())
	if pos.x < 0.0:
		pos = Vector2(left_of + 2.0 * u, 0.0)
	if not shown:
		return Rect2(pos, Vector2(BTN, CELL + 2.0) * u)
	return Rect2(pos, Vector2(BTN + FRAME + cols * CELL + 2.0, maxf(rs.size(), 1) * CELL + 2.0) * u)


func toggle_rect(_screen: Vector2) -> Rect2:
	return Rect2(pos, Vector2(BTN, CELL + 2.0) * hw.u)


## The frame that moves the window (none while hidden: the button stays put).
func handle_rect(screen: Vector2) -> Rect2:
	if not shown:
		return Rect2()
	var r := rect(screen)
	return Rect2(r.position + Vector2(BTN, 0) * hw.u, Vector2(FRAME, r.size.y / hw.u) * hw.u).grow_individual(0, 0, 4.0 * hw.u, 0)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, 0.0, maxf(screen.y - r.size.y, 0.0))


func draw(screen: Vector2) -> void:
	_cells = []
	if list.is_empty():
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	_draw_toggle(screen)
	if not shown:
		return
	var o := r.position + Vector2(BTN, 0) * u
	# The frame down the left: top, tile, bottom (16 px art drawn 12 wide).
	var top := UI.tex(CT + "Frame_DF_Ver_Small_Top")
	var tile := UI.tex(CT + "Frame_DF_Ver_Small_Tile")
	var bot := UI.tex(CT + "Frame_DF_Ver_Small_Bottom")
	var h := r.size.y / u
	ci.draw_rect(Rect2(o, Vector2(FRAME, h) * u), Color(0, 0, 0, 0.55))
	for k in 3:
		ci.draw_rect(Rect2(o + Vector2(3, h * 0.5 - 4.0 + k * 3.0) * u, Vector2(FRAME - 6.0, 1.0) * u), Color8(176, 155, 121, 200))
	if tile != null:
		ci.draw_texture_rect_region(tile, Rect2(o + Vector2(0, 6) * u, Vector2(FRAME, maxf(h - 12.0, 0.0)) * u), Rect2(0, 0, 16, 8))
	if top != null:
		ci.draw_texture_rect_region(top, Rect2(o, Vector2(FRAME, 6) * u), Rect2(0, 2, 16, 6))
	if bot != null:
		ci.draw_texture_rect_region(bot, Rect2(o + Vector2(0, h - 6.0) * u, Vector2(FRAME, 6) * u), Rect2(0, 0, 16, 6))
	var back := UI.tex("L2UI/AbnormalBack")
	var rs := rows()
	for ri in rs.size():
		var row: Array = rs[ri]
		for ci_ in row.size():
			var i: int = row[ci_]
			var cell := Rect2(o + Vector2(FRAME + 1.0 + ci_ * CELL, 1.0 + ri * CELL) * u, Vector2(CELL, CELL) * u)
			if back != null:
				ci.draw_texture_rect_region(back, cell, Rect2(0, 0, 26, 26))
			var info := ShortcutWnd.skill_info(int(list[i]["skill"]), int(list[i]["level"]))
			var t := ShortcutWnd.icon_tex(str(info[1]))
			if t != null:
				ci.draw_texture_rect(t, Rect2(cell.position + Vector2(1, 1) * u, Vector2(24, 24) * u), false)
			if i == tip:
				ci.draw_rect(cell, Color8(255, 220, 140), false, maxf(1.0, roundf(u)))
			_cells.append([cell, i])
	if tip >= 0 and tip < list.size():
		_draw_tip(screen)


## The hide / show button: "<" over a dark square while the icons show;
## hidden, the first buff's icon (dimmed) with the number of effects on it.
func _draw_toggle(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var b := toggle_rect(screen)
	ci.draw_rect(b, Color(0, 0, 0, 0.6))
	var fs: int = hw.font.px(u)
	if shown:
		hw.font.text_centred(ci, "<", Vector2(b.get_center().x, b.get_center().y + fs * 0.35).floor(), fs, Color8(230, 210, 160))
	else:
		var info := ShortcutWnd.skill_info(int(list[0]["skill"]), int(list[0]["level"]))
		var t := ShortcutWnd.icon_tex(str(info[1]))
		if t != null:
			ci.draw_texture_rect(t, Rect2(b.position + Vector2(1, 2) * u, Vector2(22, 22) * u), false, Color(1, 1, 1, 0.55))
		hw.font.text_centred(ci, str(list.size()), Vector2(b.get_center().x, b.get_center().y + fs * 0.35).floor(), fs, Color.WHITE)
	ci.draw_rect(b, Color8(176, 155, 121, 220), false, maxf(1.0, roundf(u)))


## The bubble under the icons: name and level, time left, the description,
## and Cancel for a buff (the desktop's click).
func _tip_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var r := rect(screen)
	var w := 250.0
	var lines := _desc_lines()
	var h := 44.0 + lines.size() * 15.0 + (34.0 if cancellable(tip) else 6.0)
	var x := clampf(r.position.x, 0.0, screen.x - w * u)
	return Rect2(Vector2(x, r.end.y + 4.0 * u), Vector2(w, h) * u)


func _desc_lines() -> Array:
	var d := ShortcutWnd.skill_detail(int(list[tip]["skill"]), int(list[tip]["level"]))
	return _wrap(str(d.get("desc", "")), 234.0).slice(0, 6)


func cancellable(i: int) -> bool:
	if i < 0 or i >= list.size() or list[i].get("extra", false):
		return false
	var info := ShortcutWnd.skill_info(int(list[i]["skill"]), int(list[i]["level"]))
	return kind_of(int(list[i]["skill"]), int(list[i]["level"])) != 2 and int(info[3]) == 1


func _draw_tip(screen: Vector2) -> void:
	var u: float = hw.u
	var tr := _tip_rect(screen)
	var o := tr.position
	hw.split9(CT + "Windows_DF_TooltipBG", tr, [4, 12, 16], [4, 12, 16])
	var id := int(list[tip]["skill"])
	var lv := int(list[tip]["level"])
	var info := ShortcutWnd.skill_info(id, lv)
	var name := str(info[0])
	hw.label(o, 8, 6, name, TEXT)
	hw.label(o, 8 + hw.font.width(name, hw.font.px(u)) / u + 6.0, 6, "Lv %d" % lv, TAN)
	var left := remaining(tip)
	var tl := "Remaining Time : " + ("-" if left < 0 else _time(left))
	hw.label(o, 8, 22, tl, GREY)
	var y := 40.0
	for line in _desc_lines():
		hw.label(o, 8, y, str(line), TIP)
		y += 15.0
	if cancellable(tip):
		hw.split9(CT + "Button_DF", Rect2(o + Vector2(83, y + 4) * u, Vector2(84, 24) * u), [4, 24, 28], [5, 21, 26])
		hw.label_c(o, 125, y + 9, "Cancel Buff", Color8(230, 220, 190))


static func _time(s: int) -> String:
	if s >= 3600:
		return "%d h %d min" % [s / 3600, (s % 3600) / 60]
	if s >= 60:
		return "%d min %d sec" % [s / 60, s % 60]
	return "%d sec" % s


func hits(screen: Vector2) -> Array:
	var out := []
	if list.is_empty():
		return out
	var u: float = hw.u
	out.append([rect(screen), {"kind": "swallow"}])
	out.append([toggle_rect(screen).grow(4.0 * u), {"kind": "bf_toggle"}])
	if not shown:
		return out
	for c in _cells:
		out.append([c[0], {"kind": "bf_icon", "i": c[1]}])
	if tip >= 0 and tip < list.size():
		var tr := _tip_rect(screen)
		out.append([tr, {"kind": "bf_tip"}])
		if cancellable(tip):
			var y := 40.0 + _desc_lines().size() * 15.0
			out.append([Rect2(tr.position + Vector2(83, y + 4) * u, Vector2(84, 24) * u).grow(4.0 * u), {"kind": "bf_cancel"}])
	return out


## A tap: an icon shows its bubble (a second tap hides it); Cancel Buff
## asks the server to remove it.
func act(a: Dictionary, net: Node, my_id: int) -> void:
	match str(a["kind"]):
		"bf_toggle":
			shown = not shown
			tip = -1
		"bf_icon":
			var i := int(a["i"])
			tip = -1 if tip == i else i
		"bf_tip":
			tip = -1
		"bf_cancel":
			if cancellable(tip):
				net.send_dispel(my_id, int(list[tip]["skill"]), int(list[tip]["level"]))
			tip = -1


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
