extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Our pet / servitor: the small status window (the desktop's PetStatusWnd /
## SummonedStatusWnd) and the pet window (PetWnd "Pet Interface" /
## SummonedWnd "Summon Interface"). Spec: mobile_client/docs_pet_spec.md.
##
## Status (185 x 50, while we have a summon, under our status window): the
## pet / summon mark, "<level>.<exp%> <name>", the food bar (a pet) or the
## time left (a servitor, SetSummonRemainTime 0xD1 counted down between
## packets), HP and MP bars, its buffs (PartySpelled kind 1 / 2) beside it.
## A tap targets it (Action 0x1F; a second tap opens the pet window through
## the server's PetStatusShow); the small button beside it opens a menu:
## Stop / Change Movement Mode / Unsummon / Open.
##
## Pet window (258 x 280, servitor 258 x 253): level + name, HP, MP, weight,
## SP, EXP, food; tabs Information (the stats), Action (the summon's actions
## from actionname: category 4 pet / 5 servitor, category2 -2 or its NPC id)
## and, for a pet, Items (PetItemList 0xB3 / PetInventoryUpdate 0xB4: a
## second tap uses / equips 0x94, "Take" moves it to us 0x2C).

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const CT := "L2UI_CT1/"
const ME := "MonIcaEssence/"
const SW := 185.0
const SH := 50.0
const HEAD := Color8(163, 163, 163)
const VALUE := Color8(176, 155, 121)
const TEXT := Color8(220, 220, 220)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const PET_BASIC := [15, 16, 17, 18, 19, 54]
const SUMMON_BASIC := [21, 22, 23, 52, 53]

var hw = null
var summon: Dictionary = {}              # PetInfo (+ PetStatusUpdate)
var spelled: Array = []
var items: Array = []                     # the pet's inventory
var time_max := 0
var time_left := 0
var time_at := 0
var status_pos := Vector2(-1, -1)
var open := false
var pos := Vector2(-1, -1)
var tab := 0                              # 0 information, 1 action, 2 items
var menu := false
var sel := -1                             # items tab
var target_id := 0
var _hits: Array = []
static var _pet_actions := {}


func active() -> bool:
	return not summon.is_empty()


func is_pet() -> bool:
	return int(summon.get("summon_type", 1)) == 2


func oid() -> int:
	return int(summon.get("object_id", 0))


# ------------------------------------------------------------------ model

func on_info(d: Dictionary) -> void:
	if summon.is_empty() or oid() != int(d["object_id"]):
		spelled = []
		items = [] if int(d["summon_type"]) != 2 else items
	summon = d
	if int(d["summon_type"]) == 1 and int(d.get("max_fed", 0)) > 0:
		time_max = int(d["max_fed"])
		time_left = int(d["fed"])
		time_at = Time.get_ticks_msec()


func on_event(what: String, d: Dictionary) -> void:
	match what:
		"status":
			if active() and int(d["object_id"]) == oid():
				for k in d:
					summon[k] = d[k]
		"delete":
			if active() and int(d["object_id"]) == oid():
				summon = {}
				open = false
				menu = false
				items = []
				spelled = []
		"show":
			if active():
				open = true
				tab = 0
				pos = Vector2(-1, -1) if pos.x < 0.0 else pos
		"time":
			time_max = int(d["max"])
			time_left = int(d["remain"])
			time_at = Time.get_ticks_msec()
		"spelled":
			if active() and int(d["oid"]) == oid():
				spelled = d["list"]
		"items":
			items = d["items"]
		"items_update":
			for it in d["items"]:
				var ch := int(it.get("change", 2))
				var found := -1
				for k in items.size():
					if int(items[k]["object_id"]) == int(it["object_id"]):
						found = k
				if ch == 3:
					if found >= 0:
						items.remove_at(found)
				elif found >= 0:
					items[found] = it
				else:
					items.append(it)


func exp_pct() -> float:
	var lo := float(summon.get("exp0", 0))
	var hi := float(summon.get("exp100", 0))
	return clampf((float(summon.get("exp", 0)) - lo) / (hi - lo), 0.0, 1.0) if hi > lo else 0.0


## The summon's actions: category 4 (pet) / 5 (servitor), for any summon
## (category2 -2) or this one's NPC id; the pet's evolution form hides some.
func actions() -> Array:
	if _pet_actions.is_empty():
		var path := "res://ui/pet_actions.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_pet_actions = d
	var want := 4 if is_pet() else 5
	var npc := int(summon.get("npc_id", 0))
	var form := int(summon.get("form", 3))
	var out := []
	for k in _pet_actions:
		var e: Array = _pet_actions[k]
		if int(e[0]) != want:
			continue
		# (JSON numbers are floats: compare as ints.)
		var fits := false
		for c in e[1]:
			if int(c) == -2 or int(c) == npc:
				fits = true
		if not fits:
			continue
		var id := int(k)
		if is_pet() and ((form == 0 and id >= 1042 and id <= 1046) or (form == 1 and (id == 1042 or id == 1044)) or (form == 2 and id == 1044)):
			continue
		out.append(id)
	out.sort()
	return out


# --------------------------------------------------------------- geometry

func status_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if status_pos.x < 0.0:
		status_pos = Vector2(8.0 * u, 150.0 * u)
	return Rect2(status_pos, Vector2(SW, SH) * u)


func size() -> Vector2:
	return Vector2(258, 280) if is_pet() else Vector2(258, 253)


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - size() * u) * 0.5).floor()
	return Rect2(pos, size() * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "pet", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns {"target": oid}, {"action": id}, {"use": oid},
## {"take": [oid, count]} or {}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"status":
			menu = false
			return {"target": oid()}
		"menu":
			menu = not menu
		"menu_do":
			menu = false
			var w := str(a["w"])
			if w == "open":
				open = true
				tab = 0
				return {}
			var ids := {"stop": [17, 23], "follow": [15, 21], "unsummon": [19, 52]}
			return {"action": int(ids[w][0 if is_pet() else 1])}
		"close":
			open = false
		"tab":
			tab = int(a["i"])
			sel = -1
		"action":
			return {"action": int(a["a"])}
		"item":
			var i := int(a["i"])
			if sel == i and i < items.size():
				return {"use": int(items[i]["object_id"])}
			sel = i
		"take":
			if sel >= 0 and sel < items.size():
				var it: Dictionary = items[sel]
				return {"take": [int(it["object_id"]), int(it.get("count", 1))]}
	return {}


# ------------------------------------------------------------------- draw

func draw(screen: Vector2, target: int) -> void:
	_hits = []
	target_id = target
	if not active():
		return
	_draw_status(screen)
	if open:
		_draw_window(screen)


func _bar3(at: Rect2, l: String, c: String, r: String, frac: float, cap: float) -> void:
	var u: float = hw.u
	var w := at.size.x / u * clampf(frac, 0.0, 1.0)
	if w <= 0.0:
		return
	var rows := at.size.y / u
	var lw := minf(cap, w * 0.5)
	var tl := UI.tex(l)
	var tc := UI.tex(c)
	var tr := UI.tex(r)
	var ci: CanvasItem = hw.ci
	if tl != null:
		ci.draw_texture_rect_region(tl, Rect2(at.position, Vector2(lw, rows) * u), Rect2(0, 0, lw, mini(rows, tl.get_height())))
	if tc != null and w > lw * 2.0:
		ci.draw_texture_rect_region(tc, Rect2(at.position + Vector2(lw, 0) * u, Vector2(w - lw * 2.0, rows) * u),
			Rect2(0, 0, tc.get_width(), mini(rows, tc.get_height())))
	if tr != null:
		ci.draw_texture_rect_region(tr, Rect2(at.position + Vector2(w - lw, 0) * u, Vector2(lw, rows) * u),
			Rect2(tr.get_width() - lw, 0, lw, mini(rows, tr.get_height())))


func _draw_status(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := status_rect(screen)
	var o := r.position
	ci.draw_rect(r, Color(0.04, 0.035, 0.03, 0.78))
	var bg := UI.tex(ME + ("PartyWndBG_Select" if target_id == oid() else "PartyWndBG"))
	if bg != null:
		ci.draw_texture_rect_region(bg, r, Rect2(0, 0, 100, 48))
	var ic := UI.tex(ME + ("SummonedStatusWnd_IconPet" if is_pet() else "SummonedStatusWnd_IconSum"))
	if ic != null:
		ci.draw_texture_rect(ic, Rect2(o + Vector2(19, 4) * u, Vector2(13, 13) * u), false)
	var fs: int = hw.font.px(u)
	var name := str(summon.get("name", ""))
	var label := name
	if is_pet():
		label = "%d.%d %s" % [int(summon.get("level", 1)), int(exp_pct() * 100.0), name]
	hw.font.text(ci, label, (o + Vector2(37, 15) * u).floor(), fs, Color.WHITE, Color(0, 0, 0, 0.5))
	var w := SW - 29.0
	# Food (a pet) or the time left (a servitor).
	var f := 0.0
	if is_pet():
		var mf := float(summon.get("max_fed", 0))
		f = float(summon.get("fed", 0)) / mf if mf > 0.0 else 0.0
	elif time_max > 0:
		f = float(time_left - (Time.get_ticks_msec() - time_at)) / float(time_max)
	var fb := Rect2(o + Vector2(19, 26) * u, Vector2(w, 4) * u)
	_bar3(fb, ME + "SummonedStatusWnd_Fatigue_BG_Left", ME + "SummonedStatusWnd_Fatigue_BG_Center",
		ME + "SummonedStatusWnd_Fatigue_BG_Left", 1.0, 2.0)
	_bar3(fb, ME + "SummonedStatusWnd_Fatigue_Gauge_Left", ME + "SummonedStatusWnd_Fatigue_Gauge_Center",
		ME + "SummonedStatusWnd_Fatigue_Gauge_Right", f, 2.0)
	var mh := float(summon.get("max_hp", 0))
	var mm := float(summon.get("max_mp", 0))
	var hp := Rect2(o + Vector2(19, 30) * u, Vector2(SW - 32.0, 9) * u)
	_bar3(hp, ME + "HPLBG", ME + "HPCBG", ME + "HPRBG", 1.0, 6.0)
	_bar3(hp, ME + "HP_L_Gauge", ME + "HP_C_Gauge", ME + "HP_R_Gauge", float(summon.get("hp", 0)) / mh if mh > 0.0 else 0.0, 6.0)
	var mp := Rect2(o + Vector2(19, 39) * u, Vector2(SW - 37.0, 8) * u)
	_bar3(mp, ME + "MPLBG", ME + "MPCBG", ME + "SummonedStatusWnd_MP_BG_Right", 1.0, 6.0)
	_bar3(mp, ME + "MPLGauge", ME + "MPCGauge", ME + "MPRGauge", float(summon.get("mp", 0)) / mm if mm > 0.0 else 0.0, 6.0)
	if bool(summon.get("dead", false)) or (mh > 0.0 and int(summon.get("hp", 1)) <= 0):
		ci.draw_rect(r, Color(0, 0, 0, 0.45))
	_hit(r, "status")
	# The menu button (the desktop's right-click menu), at the right end.
	var mb := Rect2(o + Vector2(SW + 2, 12) * u, Vector2(24, 24) * u)
	hw.split9(CT + "Button_DF", mb, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, SW + 14, 17, "...", CAPTION)
	_hit(mb.grow(4.0 * u), "menu")
	# Buffs, right of the menu button.
	for k in mini(spelled.size(), 12):
		var info := ShortcutWnd.skill_info(int(spelled[k]["skill"]), int(spelled[k]["level"]))
		var t := ShortcutWnd.icon_tex(str(info[1]))
		if t != null:
			ci.draw_texture_rect(t, Rect2(o + Vector2(SW + 30 + (k % 6) * 17, 2 + (k / 6) * 17) * u, Vector2(16, 16) * u), false)
	if menu:
		var items_m := [["open", "Open window"], ["stop", "Stop"], ["follow", "Change Movement Mode"], ["unsummon", "Unsummon"]]
		var mr := Rect2(o + Vector2(0, SH + 4) * u, Vector2(180, 8 + 26 * items_m.size()) * u)
		hw.split9(CT + "Windows_DF_TooltipBG", mr, [4, 12, 16], [4, 12, 16])
		for i in items_m.size():
			hw.label(mr.position, 12, 9 + 26 * i, str(items_m[i][1]), TEXT)
			_hit(Rect2(mr.position + Vector2(4, 4 + 26 * i) * u, Vector2(172, 25) * u), "menu_do", {"w": str(items_m[i][0])})


func _draw_window(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	var pet := is_pet()
	_hit(r, "swallow")
	hw.frame(o, size().x, size().y, "Pet Interface" if pet else "Summon Interface")
	_hit(Rect2(o + Vector2(size().x - 30, 2) * u, Vector2(28, 28) * u), "close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(247, 90 if pet else 63) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 13, 43, "Lv", HEAD)
	hw.label(o, 32, 43, "%d %s" % [int(summon.get("level", 1)), str(summon.get("name", ""))], VALUE)
	hw.label(o, 13, 65, "HP", HEAD)
	hw.gauge(o, Rect2(40, 66, 88 if pet else 208, 12), "HP", int(summon.get("hp", 0)), int(summon.get("max_hp", 0)))
	hw.label(o, 13, 80, "MP", HEAD)
	hw.gauge(o, Rect2(40, 80, 88 if pet else 208, 12), "MP", int(summon.get("mp", 0)), int(summon.get("max_mp", 0)))
	if pet:
		var wt := UI.tex(CT + "Icon_DF_Common_Weight")
		if wt != null:
			ci.draw_texture_rect_region(wt, Rect2(o + Vector2(136, 66) * u, Vector2(19, 15) * u), Rect2(0, 0, 19, 15))
		var ml := float(summon.get("max_load", 0))
		hw.gauge_pct(o, Rect2(160, 66, 88, 12), "Weight", float(summon.get("weight", 0)) / ml if ml > 0.0 else 0.0)
		hw.label(o, 138, 80, "SP", HEAD)
		hw.label_c(o, 205, 80, str(int(summon.get("sp", 0))), VALUE)
		hw.label(o, 13, 94, "Exp", HEAD)
		hw.gauge_pct(o, Rect2(40, 94, 208, 12), "EXP", exp_pct())
		var ft := UI.tex(CT + "Icon_DF_Common_Food")
		if ft != null:
			ci.draw_texture_rect_region(ft, Rect2(o + Vector2(15, 107) * u, Vector2(23, 15) * u), Rect2(0, 0, 23, 15))
		var mf := float(summon.get("max_fed", 0))
		hw.gauge_pct(o, Rect2(40, 108, 208, 12), "Food", float(summon.get("fed", 0)) / mf if mf > 0.0 else 0.0)
	var ty := 128.0 if pet else 101.0
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(0, ty) * u, Vector2(258, 150) * u), [9, 25, 32], [24, 33, 64])
	var tabs := ["Information", "Action", "Items"] if pet else ["Information", "Action"]
	for i in tabs.size():
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		var p := o + Vector2(8 + 75 * i, ty) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(59, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(67, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, 8 + 75 * i + 37.5, ty + 5, str(tabs[i]), TEXT if i == tab else OFF)
		_hit(Rect2(p, Vector2(75, 23) * u), "tab", {"i": i})
	var by := ty + 27.0
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, by) * u, Vector2(247, 117) * u), [2, 6, 8], [2, 6, 8])
	match tab:
		0:
			var rows := [["P. Atk.", "patk", "M. Atk.", "matk"], ["P. Def.", "pdef", "M. Def.", "mdef"],
				["Accuracy", "accuracy", "Evasion", "evasion"], ["Crit. Rate", "critical", "Speed", "speed"],
				["Atk. Spd.", "atk_spd", "Casting Spd.", "cast_spd"], ["Soulshot Used", "ss", "Spiritshot Used", "sps"]]
			for k in rows.size():
				var y := by + 6.0 + k * 15.0 + (15.0 if k == 5 else 0.0)
				hw.label(o, 11, y, str(rows[k][0]), HEAD)
				hw.label_r(o, 121, y, str(int(summon.get(str(rows[k][1]), 0))), VALUE)
				hw.label(o, 140, y, str(rows[k][2]), HEAD)
				hw.label_r(o, 245, y, str(int(summon.get(str(rows[k][3]), 0))), VALUE)
			var dv := UI.tex(CT + "Divider_DF")
			if dv != null:
				ci.draw_texture_rect(dv, Rect2(o + Vector2(129, by + 5) * u, Vector2(2, 108) * u), false)
		1:
			var acts := actions()
			_slots(o, by + 5.0)
			for i in mini(acts.size(), 18):
				var id := int(acts[i])
				var info: Array = ShortcutWnd.action_info(id)
				var t := ShortcutWnd.icon_tex(str(info[1])) if not info.is_empty() else null
				var cell := o + Vector2(11 + 37 * (i % 6), by + 5.0 + 36 * (i / 6)) * u
				if t != null:
					ci.draw_texture_rect(t, Rect2(cell, Vector2(32, 32) * u), false)
				_hit(Rect2(cell, Vector2(32, 32) * u), "action", {"a": id})
		2:
			_slots(o, by + 5.0)
			var fs: int = hw.font.px(u)
			var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
			for i in mini(items.size(), 18):
				var it: Dictionary = items[i]
				var cell := o + Vector2(11 + 37 * (i % 6), by + 5.0 + 36 * (i / 6)) * u
				var t := InventoryWnd.icon(int(it["item_id"]))
				if t != null:
					ci.draw_texture_rect(t, Rect2(cell, Vector2(32, 32) * u), false)
				if it.get("equipped", false):
					var eq := UI.tex("l2ui_ch3/petitem_click")
					if eq != null:
						ci.draw_texture_rect(eq, Rect2(cell, Vector2(32, 32) * u), false)
				var n := int(it.get("count", 1))
				if n > 1:
					var s := str(n)
					hw.font.text(ci, s, (cell + Vector2(32, 32) * u - Vector2(hw.font.width(s, fs) + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE)
				if i == sel and frame != null:
					ci.draw_texture_rect_region(frame, Rect2(cell - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
				_hit(Rect2(cell, Vector2(32, 32) * u), "item", {"i": i})
			if items.is_empty():
				hw.label_c(o, 129, by + 50, "The pet carries nothing.", HEAD)
			if sel >= 0 and sel < items.size():
				var br := Rect2(o + Vector2(186, by + 90) * u, Vector2(60, 22) * u)
				hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
				hw.label_c(o, 216, by + 94, "Take", CAPTION)
				_hit(br, "take")


func _slots(o: Vector2, y: float) -> void:
	var t := UI.tex(CT + "ItemWindow_DF_SlotBox_3x2")
	if t == null:
		t = UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if t != null:
		hw.ci.draw_texture_rect_region(t, Rect2(o + Vector2(10, y) * hw.u, Vector2(221, 108) * hw.u), Rect2(0, 0, 221, 108))
