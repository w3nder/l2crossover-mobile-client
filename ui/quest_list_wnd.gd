extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The Adventurer's quest list (the desktop's QuestListWnd, "Quest
## Introduction"): the Adventurers' Guildsman's Quest link sends the bypass
## "questlist", the server answers ExShowQuestInfo FE:20 (empty) and the
## client lists, from its own questname data, the quests for the player's
## level and class: name, requirements, level, type (repeatable / one-time),
## contact NPC. A row picked sets that NPC as the quest target (the HUD
## marker and the map's); Location opens the map on it.

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const W := 601.0
const H := 324.0
const COLS := [[212.0, "Quest Name"], [130.0, "Requirements"], [52.0, "Level"], [40.0, "Type"], [152.0, "Contact NPC"]]
const LIST := Rect2(7, 36, 586, 252)
const HEAD := 19.0
const ROW := 18.0
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const SEL := Color8(176, 155, 121)

var hw = null
var open := false
var pos := Vector2(-1, -1)
var rows: Array = []                 # [{id, name, req, lmin, lmax, type, npc, loc}]
var sel := -1
var scroll := 0.0
var _hits: Array = []
var _last_tap := -1               # double tap on a row: the quest's details
var _last_tap_ms := 0


## The list for this level / class, quests already in the journal left out.
func build(level: int, class_id: int, in_progress: Dictionary) -> void:
	rows = []
	sel = -1
	scroll = 0.0
	var f := FileAccess.open("res://ui/quests.json", FileAccess.READ)
	if f == null:
		return
	var d: Variant = JSON.parse_string(f.get_as_text())
	if not d is Dictionary:
		return
	for k in d:
		var q: Array = d[k]
		if q.size() < 11:
			continue
		# No level range (clan, lord, event quests): not offered here.
		if int(q[3]) <= 0 or level < int(q[3]) or (int(q[4]) > 0 and level > int(q[4])):
			continue
		var classes: Array = q[10]
		if not classes.is_empty() and not classes.has(float(class_id)) and not classes.has(class_id):
			continue
		if in_progress.has(int(k)):
			continue
		var loc: Variant = q[8]
		rows.append({"id": int(k), "name": str(q[0]), "req": str(q[9]), "lmin": int(q[3]), "lmax": int(q[4]),
			"type": int(q[2]), "npc": str(q[7]) if str(q[7]) != "" else "None",
			"loc": Vector3(float(loc[0]), float(loc[1]), float(loc[2])) if loc is Array else Vector3.INF})
	rows.sort_custom(func(a, b): return int(a["lmin"]) < int(b["lmin"]) or (int(a["lmin"]) == int(b["lmin"]) and str(a["name"]) < str(b["name"])))
	open = true


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(W, H) * u
	if pos.x < 0.0:
		return Rect2(((screen - s) * 0.5).floor().max(Vector2.ZERO), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - s.x, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, s.y), maxf(screen.y - s.y, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 28.0 * hw.u))


func view_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	return Rect2(rect(screen).position + (LIST.position + Vector2(0, HEAD)) * u, (LIST.size - Vector2(0, HEAD)) * u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func scroll_by(px: float) -> void:
	scroll = clampf(scroll + px / hw.u, 0.0, maxf(rows.size() * ROW - (LIST.size.y - HEAD), 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "qlist", "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A tap: {} / {"target": row} (picked) / {"map": row} (Location); a second
## tap on the same row within 450 ms adds {"info": quest id}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
		"row":
			sel = int(a["i"])
			var now := Time.get_ticks_msec()
			var twice := _last_tap == sel and now - _last_tap_ms < 450
			_last_tap = -1 if twice else sel
			_last_tap_ms = now
			if twice:
				return {"target": rows[sel], "info": int(rows[sel]["id"])}
			return {"target": rows[sel]}
		"loc":
			if sel >= 0 and sel < rows.size():
				return {"map": rows[sel]}
	return {}


func _fit(t: String, w: float) -> String:
	var fs: int = hw.font.px(hw.u)
	if hw.font.width(t, fs) <= w * hw.u:
		return t
	while t.length() > 1 and hw.font.width(t + "..", fs) > w * hw.u:
		t = t.left(t.length() - 1)
	return t + ".."


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "qlist", "id": "swallow"}])
	hw.frame(o, W, H, "Quest Introduction", CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(W - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(589, 255) * u), [2, 6, 8], [2, 6, 8])
	var deco := UI.tex(CT + "ListCtrl_DF_Decoration")
	if deco != null:
		ci.draw_texture_rect(deco, Rect2(o + Vector2(6, 36) * u, Vector2(587, 19) * u), false)
	var x := LIST.position.x
	for c in COLS:
		hw.label_c(o, x + float(c[0]) * 0.5, LIST.position.y + 3, str(c[1]), CAPTION)
		x += float(c[0])
	var view := view_rect(screen)
	_hits.append([view, {"kind": "qlist_view"}])
	if rows.is_empty():
		hw.label_c(o, W * 0.5, 150, "There are no quests for your level.", GREY)
	for i in rows.size():
		var y := LIST.position.y + HEAD + i * ROW - scroll
		if y < LIST.position.y + HEAD - 1.0 or y + ROW > LIST.end.y + 1.0:
			continue
		var rr := Rect2(o + Vector2(LIST.position.x, y) * u, Vector2(LIST.size.x, ROW) * u)
		if i == sel:
			ci.draw_rect(rr, Color(0.69, 0.6, 0.47, 0.25))
		elif i % 2 == 1:
			ci.draw_rect(rr, Color(1, 1, 1, 0.03))
		var row: Dictionary = rows[i]
		var col := SEL if i == sel else TEXT
		x = LIST.position.x
		var lv := "%d~%d" % [int(row["lmin"]), int(row["lmax"])] if int(row["lmax"]) > 0 else "%d~" % int(row["lmin"])
		var cells := [_fit(str(row["name"]), 204), _fit(str(row["req"]), 122), lv, "", _fit(str(row["npc"]), 144)]
		for k in COLS.size():
			if k == 3:
				var icon := UI.tex("l2ui_ch3/QuestWndInfoIcon_" + ("1" if int(row["type"]) in [0, 2] else "2"))
				if icon != null:
					ci.draw_texture_rect(icon, Rect2(o + Vector2(x + 12, y + 1) * u, Vector2(16, 16) * u), false)
			elif k == 2:
				hw.label_c(o, x + float(COLS[k][0]) * 0.5, y + 3, str(cells[k]), col)
			else:
				hw.label(o, x + 4, y + 3, str(cells[k]), col)
			x += float(COLS[k][0])
		_hit(rr.intersection(view), "row", {"i": i})
	# Bottom: the icons' meaning, the picked quest's NPC, Location.
	var i1 := UI.tex("l2ui_ch3/QuestWndInfoIcon_1")
	var i2 := UI.tex("l2ui_ch3/QuestWndInfoIcon_2")
	if i1 != null and i2 != null:
		ci.draw_texture_rect(i1, Rect2(o + Vector2(9, 298) * u, Vector2(16, 16) * u), false)
		hw.label(o, 28, 300, "Repeatable", GREY)
		ci.draw_texture_rect(i2, Rect2(o + Vector2(100, 298) * u, Vector2(16, 16) * u), false)
		hw.label(o, 119, 300, "One-time", GREY)
	if sel >= 0 and sel < rows.size():
		hw.label(o, 190, 300, _fit("Contact: %s" % str(rows[sel]["npc"]), 320), TEXT)
	else:
		hw.label(o, 190, 300, "Double tap a quest for its details and rewards.", GREY)
	var en := sel >= 0 and sel < rows.size() and Vector3(rows[sel]["loc"]) != Vector3.INF
	var br := Rect2(o + Vector2(519, 292) * u, Vector2(77, 27) * u)
	hw.split9(CT + ("Button_DF" if en else "Button_DF_Disable"), br, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, 519 + 38.5, 298, "Location", CAPTION if en else Color8(110, 110, 110))
	if en:
		_hit(br, "loc")
