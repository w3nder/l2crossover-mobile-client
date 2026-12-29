extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Quest Information: a quest's details, opened by a double tap on a row of
## the Adventurer's quest list (quest_list_wnd.gd). Name, type, level,
## requirements, contact NPC (Location: the map on it), the story of its
## first step, what it asks for along the way (hunt / collect, from every
## step), and the rewards with their icons.
##
## Rewards come from OUR server's quest scripts (ui/quest_rewards.json,
## converter/quest_server_rewards.py): count -1 = it varies (per item handed
## in, by level...); a branch's items (fighter / mage) all listed. Quests the
## extractor could not read fall back to the retail table (questname-e),
## marked so.

const UI := preload("res://ui/l2ui.gd")
const QuestWnd := preload("res://ui/quest_wnd.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const W := 380.0
const H := 440.0
const VIEW := Rect2(12, 36, 356, 360)
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const GOLD := Color8(232, 200, 120)
const CAPTION := Color8(230, 220, 190)
const EXP_ID := 15623
const SP_ID := 15624
const ADENA_ID := 57

static var _server_rewards := {}

var hw = null
var open := false
var pos := Vector2(-1, -1)
var quest_id := 0
var loc := Vector3.INF
var npc := ""
var scroll := 0.0
var _lines: Array = []          # [{k: "head"|"text"|"pair"|"item", ...}], laid out on open
var _content_h := 0.0
var _hits: Array = []


static func server_rewards(id: int) -> Array:
	if _server_rewards.is_empty():
		var path := "res://ui/quest_rewards.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_server_rewards = d
		if _server_rewards.is_empty():
			_server_rewards = {"": []}
	return _server_rewards.get(str(id), [])


func show_quest(id: int) -> void:
	var q: Array = QuestWnd.quest(id)
	if q.is_empty():
		return
	quest_id = id
	scroll = 0.0
	npc = str(q[7]) if q.size() > 7 else ""
	loc = Vector3(q[8][0], q[8][1], q[8][2]) if q.size() > 8 and q[8] is Array and (q[8] as Array).size() == 3 else Vector3.INF
	_lines = []
	_line("head", str(q[0]))
	_pair("Type", "Repeatable" if int(q[2]) in [0, 2] else "One-time")
	var lmin := int(q[3])
	var lmax := int(q[4])
	_pair("Level", ("%d - %d" % [lmin, lmax]) if lmax > 0 else ("%d and above" % lmin))
	if q.size() > 9 and str(q[9]) != "":
		_pair("Requirements", str(q[9]))
	if npc != "":
		_pair("Contact NPC", npc)
	var first: Array = QuestWnd.step(id, 1)
	if first.size() > 1 and str(first[1]) != "":
		_line("sub", "Story")
		_line("text", str(first[1]))
	var goals := _goals(id)
	if not goals.is_empty():
		_line("sub", "Objectives")
		for g in goals:
			_line("text", "- " + str(g))
	var rewards: Array = server_rewards(id)
	var retail := false
	if rewards.is_empty() and q.size() > 5 and q[5] is Array:
		rewards = q[5]
		retail = true
	_line("sub", "Rewards" + (" (retail list)" if retail else ""))
	var shown := 0
	for r in rewards:
		var item := int(r[0])
		var count := int(r[1])
		if count == 0:
			continue
		var info: Array = InventoryWnd.item_info(item)
		var amount := "varies" if count < 0 else _commas(count)
		var name := str(info[0])
		if item == EXP_ID:
			name = "Experience"
		elif item == SP_ID:
			name = "Skill points"
		_lines.append({"k": "item", "item": item, "name": name, "amount": amount})
		shown += 1
	if shown == 0:
		_line("text", "No item or experience reward.")
	_layout()
	open = true


## What the quest asks for, over all its steps (no repeats): "Hunt X" for
## monsters (goal ids over 1000000), "Collect X" for items.
func _goals(id: int) -> Array:
	var out: Array = []
	var seen := {}
	var misses := 0
	for stepn in range(1, 40):
		var st: Array = QuestWnd.step(id, stepn)
		if st.is_empty():
			misses += 1
			if misses > 4:
				break
			continue
		misses = 0
		if st.size() < 3 or not (st[2] is Array):
			continue
		for g in st[2]:
			var gid := int(g[0])
			var num := int(g[1])
			var text := ""
			if gid > 1000000:
				text = "Hunt %s" % str(g[2]) + (" x%d" % num if num > 1 else "")
			else:
				text = "Collect %s" % str(InventoryWnd.item_info(gid)[0]) + (" x%d" % num if num > 1 else "")
			if not seen.has(text):
				seen[text] = true
				out.append(text)
	return out


func _line(kind: String, text: String) -> void:
	_lines.append({"k": kind, "text": text})


func _pair(label: String, value: String) -> void:
	_lines.append({"k": "pair", "label": label, "text": value})


## Heights and wrapped rows, once (the text is fixed while open).
func _layout() -> void:
	var y := 0.0
	var width := VIEW.size.x - 14.0
	for l in _lines:
		l["y"] = y
		match str(l["k"]):
			"head":
				y += 22.0
			"sub":
				l["y"] = y + 6.0
				y += 24.0
			"pair":
				y += 16.0
			"text":
				l["rows"] = _wrap(str(l["text"]), width)
				y += 15.0 * (l["rows"] as Array).size() + 2.0
			"item":
				y += 30.0
	_content_h = y + 6.0


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
	var out := []
	var line := ""
	for word in s.split(" ", false):
		var t := word if line == "" else line + " " + word
		if line != "" and hw.font.width(t, fs) / hw.u > width:
			out.append(line)
			line = word
		else:
			line = t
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


# ------------------------------------------------------------------ input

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
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func scroll_by(px: float) -> void:
	scroll = clampf(scroll + px / hw.u, 0.0, maxf(_content_h - VIEW.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


## A tap: {} / {"map": {npc, loc}} (Location).
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
		"loc":
			if loc != Vector3.INF:
				return {"map": {"npc": npc, "loc": loc}}
	return {}


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "qinfo", "id": "swallow"}])
	hw.frame(o, W, H, "Quest Information", CT + "Windows_DF_Large_Bg")
	_hits.append([Rect2(o + Vector2(W - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), {"kind": "qinfo", "id": "close"}])
	hw.split9(CT + "GroupBox_DF", Rect2(o + (VIEW.position - Vector2(5, 3)) * u, (VIEW.size + Vector2(10, 6)) * u), [2, 6, 8], [2, 6, 8])
	var view := view_rect(screen)
	_hits.append([view, {"kind": "qinfo_view"}])
	scroll_by(0.0)
	var fs: int = hw.font.px(u)
	for l in _lines:
		var y: float = float(l["y"]) - scroll
		var top := VIEW.position.y + y
		match str(l["k"]):
			"head":
				if _inside(y, 18.0):
					hw.label(o, VIEW.position.x + 2, top + 3, str(l["text"]), GOLD)
			"sub":
				if _inside(y, 18.0):
					hw.label(o, VIEW.position.x + 2, top + 2, str(l["text"]), CAPTION)
					ci.draw_rect(Rect2(o + Vector2(VIEW.position.x, top + 16) * u, Vector2(VIEW.size.x - 10, 1) * u), Color8(176, 155, 121, 120))
			"pair":
				if _inside(y, 15.0):
					hw.label(o, VIEW.position.x + 2, top, str(l["label"]) + ":", GREY)
					hw.label(o, VIEW.position.x + 100, top, str(l["text"]), TEXT)
			"text":
				var rows: Array = l["rows"]
				for k in rows.size():
					if _inside(y + 15.0 * k, 15.0):
						hw.label(o, VIEW.position.x + 2, top + 15.0 * k, str(rows[k]), TEXT)
			"item":
				if _inside(y, 28.0):
					var t := InventoryWnd.icon(int(l["item"]))
					var ir := Rect2(o + Vector2(VIEW.position.x + 2, top + 1) * u, Vector2(26, 26) * u)
					ci.draw_rect(ir, Color(0, 0, 0, 0.6))
					if t != null:
						ci.draw_texture_rect(t, ir.grow(-1.0 * u), false)
					hw.label(o, VIEW.position.x + 36, top + 7, str(l["name"]), TEXT)
					hw.font.text(ci, str(l["amount"]), (o + Vector2(VIEW.end.x - 14, top + 17) * u).floor() - Vector2(hw.font.width(str(l["amount"]), fs), 0), fs, GOLD)
	# The scroll position, when the page is longer than the view.
	if _content_h > VIEW.size.y:
		var track := VIEW.size.y
		var th := maxf(track * VIEW.size.y / _content_h, 16.0)
		var ty := (track - th) * scroll / (_content_h - VIEW.size.y)
		ci.draw_rect(Rect2(o + Vector2(VIEW.end.x - 4, VIEW.position.y + ty) * u, Vector2(3, th) * u), Color8(176, 146, 92, 216))
	# Location / Close.
	var en := loc != Vector3.INF
	var br := Rect2(o + Vector2(W - 196, H - 36) * u, Vector2(90, 27) * u)
	hw.split9(CT + ("Button_DF" if en else "Button_DF_Disable"), br, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, W - 196 + 45, H - 30, "Location", CAPTION if en else Color8(110, 110, 110))
	if en:
		_hits.append([br, {"kind": "qinfo", "id": "loc"}])
	var cr := Rect2(o + Vector2(W - 100, H - 36) * u, Vector2(90, 27) * u)
	hw.split9(CT + "Button_DF", cr, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, W - 100 + 45, H - 30, "Close", CAPTION)
	_hits.append([cr, {"kind": "qinfo", "id": "close"}])


func _inside(y: float, h: float) -> bool:
	return y >= -1.0 and y + h <= VIEW.size.y + 1.0
