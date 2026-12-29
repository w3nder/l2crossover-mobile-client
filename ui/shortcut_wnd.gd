extends RefCounted
##
## The shortcut bar (the desktop's ShortcutWnd): rows of 12 slots, the
## live interface.xdat's geometry (36 px slots every 40 px, 10 px more
## after every 4, on MonIcaEssence tex_SlotBG), the slot ids of the live
## ShortcutWnd.uc (page * 12 + index; row k shows page k). For the phone
## (asked for): 1 to 3 rows, no page arrows, and only the buttons of the
## right-hand column - lock, rotate (horizontal / vertical), up (one more
## row, on top), down (the top row goes). Horizontal it sits bottom right
## above the menu, extra rows on top; vertical at the right edge, extra
## columns to the left. State in settings.cfg [ui] shortcut_rows /
## shortcut_vertical / shortcut_locked.
## A slot shows its item (icon, count), skill (icon, cooldown sweep, grey
## when disabled) or action (icon); a tap uses it (main.gd).
## Full spec: HANDOFF.md "Shortcut bar".

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const SC := "L2UI_CH3/"
const SLOT_X := [0, 40, 80, 120, 170, 210, 250, 290, 340, 380, 420, 460]
const PAD := 6.0
const ROW_LEN := 506.0            # 6 + 460 + 36 + 4
const ROW_TH := 48.0
const MAX_ROWS := 3
const BTN := 15.0
## The grip strip on each row's left (vertical: each column's top) - the
## desktop's frame (frameSize Small, frameDirection Left / Top): dragging
## any of them moves the whole bar.
const GRIP := 12.0
## Button column (horizontal: right of the base row, bottom up; vertical:
## under the base column, right to left): [name, texture, down texture].
const BUTTONS := ["lock", "rotate", "up", "down"]

var hw = null                     # HudWindows: ci, font, u
var rows := 1
var vertical := false
var locked := false
var shortcuts := {}               # slot id -> {type, id, level, group}
var skills := {}                  # skill id -> {level, passive, disabled}
var macros := {}                  # macro id -> SendMacroList record (main.gd)
var running_macro := 0
var cooldowns := {}               # skill id -> [end msec, total msec]
var item_cooldowns := {}          # "g<reuse group>" / "i<item id>" -> [end msec, total msec]
var effects_on := {}              # skill id -> true: on us (AbnormalStatusUpdate)
var auto_shots := {}              # item id -> true: a shot on auto-use (ExAutoSoulShot)
var offset := Vector2.ZERO        # moved by its grips (screen px)
var pressed := -1                 # slot drawn down (a tap's feedback)
var pressed_until := 0
static var _skills := {}
static var _actions := {}
static var _icons := {}


static func _table(name: String) -> Dictionary:
	var path := "res://ui/%s.json" % name
	if FileAccess.file_exists(path):
		var d = JSON.parse_string(FileAccess.get_file_as_string(path))
		if d is Dictionary:
			return d
	return {}


static func icon_tex(file: String) -> Texture2D:
	return _icon_tex(file)


## The icon a slot shows (a drag's picture).
func slot_icon(slot: int, inventory: Dictionary) -> Texture2D:
	var s: Dictionary = shortcuts.get(slot, {})
	match int(s.get("type", 0)):
		1:
			var it: Dictionary = inventory.get(int(s["id"]), {})
			return InventoryWnd.icon(int(it["item_id"])) if not it.is_empty() else null
		2:
			return _icon_tex(str(skill_info(int(s["id"]), int(s.get("level", 1)))[1]))
		3:
			return _icon_tex(str(action_info(int(s["id"]))[1]))
		4:
			var mac: Dictionary = macros.get(int(s["id"]), {})
			return UI.tex("L2UI/macro_icon%d" % (int(mac["icon"]) + 1)) if not mac.is_empty() else null
	return null


static func _icon_tex(file: String) -> Texture2D:
	if file == "":
		return null
	if _icons.has(file):
		return _icons[file]
	var t: Texture2D = null
	var path := "res://ui/icons/%s.png" % file
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icons[file] = t
	return t


## [name, icon file] of a skill level (skills.json: [name, icon] or per level).
static func skill_info(id: int, level: int) -> Array:
	if _skills.is_empty():
		_skills = _table("skills")
	var v = _skills.get(str(id))
	if v is Array:
		return v
	if v is Dictionary:
		var at = v.get(str(level))
		if at == null and not v.is_empty():
			at = v.values()[0]
		return at if at is Array else ["", ""]
	return ["Skill %d" % id, ""]


## False: the client has no files of this skill (the tier gear's own
## passives); as on the desktop it is not listed.
static func known_skill(id: int) -> bool:
	if _skills.is_empty():
		_skills = _table("skills")
	return _skills.is_empty() or _skills.has(str(id))


## A toggle skill that is on: L2_SkillTime.ToggleEffect001..013 over its
## icon - a dark veil, a bevel and a light running across, 9 frames a
## second (the textures' AnimNext chain, MaxFrameRate 9), as the desktop
## draws it in the Skills window and the shortcut bar.
static func toggle_on(hw, ir: Rect2) -> void:
	var f := (Time.get_ticks_msec() / 111) % 13 + 1
	var t := UI.tex("L2_SkillTime/ToggleEffect%03d" % f)
	if t != null:
		(hw.ci as CanvasItem).draw_texture_rect(t, ir, false)


## Is skill `id` a toggle that is switched on (operate type 3, on us)?
func toggled(id: int) -> bool:
	if not effects_on.has(id):
		return false
	var info := skill_info(id, int((skills.get(id, {}) as Dictionary).get("level", 1)))
	return info.size() > 3 and int(info[3]) == 3


## The reuse sweep over an icon: a dark wedge over what is left of the
## reuse, the seconds in the middle (also the Skills window's).
static func sweep(hw, ir: Rect2, left_ms: int, total_ms: int) -> void:
	if left_ms <= 0:
		return
	var ci: CanvasItem = hw.ci
	var frac := clampf(float(left_ms) / float(maxi(total_ms, 1)), 0.0, 1.0)
	var c := ir.get_center()
	var pts := PackedVector2Array([c])
	var steps := 24
	for k in steps + 1:
		var a := -PI * 0.5 + TAU * (1.0 - frac) + TAU * frac * k / steps
		var d := Vector2(cos(a), sin(a))
		var m := maxf(absf(d.x), absf(d.y))
		pts.append(c + d / m * ir.size.x * 0.5)
	ci.draw_colored_polygon(pts, Color(0, 0, 0, 0.6))
	var secs := str(ceili(left_ms / 1000.0))
	hw.font.text_centred(ci, secs, c + Vector2(0, 5 * hw.u), hw.font.px(hw.u), Color.WHITE)


## A skill level's details (skill_export.py ui/skills/<id / 100>.json, the
## retail Skillgrp + SkillName): {desc, enchant_name, enchant_desc, mp, hp,
## range, hit_time, magic, anim, visual, cast_style}, {} when unknown.
static var _details := {}


static func skill_detail(id: int, level: int) -> Dictionary:
	var b := id / 100
	if not _details.has(b):
		var path := "res://ui/skills/%d.json" % b
		var d = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		_details[b] = d if d is Dictionary else {}
	var levels = _details[b].get(str(id))
	if not levels is Dictionary or levels.is_empty():
		return {}
	var v = levels.get(str(level))
	if v == null:
		v = levels.values()[0]
	if not v is Array or v.size() < 11:
		return {}
	# JSON numbers come back as floats: whole ones as ints ("9", not "9.0").
	return {"desc": v[0], "enchant_name": v[1], "enchant_desc": v[2], "mp": _whole(v[3]),
		"hp": _whole(v[4]), "range": _whole(v[5]), "hit_time": v[6], "magic": _whole(v[7]),
		"anim": v[8], "visual": v[9], "cast_style": _whole(v[10]),
		"debuff": _whole(v[11]) if v.size() > 11 else 0,
		"enchant_icon": str(v[12]) if v.size() > 12 else ""}


static func _whole(x):
	return int(x) if (x is float or x is int) and float(x) == floorf(float(x)) else x


static func action_info(id: int) -> Array:
	if _actions.is_empty():
		_actions = _table("actions")
	var v = _actions.get(str(id))
	return v if v is Array else ["Action %d" % id, ""]


# ------------------------------------------------------------------ layout

## Where the menu is (the bar sits above it): its top in screen pixels.
func _menu_top(screen: Vector2) -> float:
	return hw.menu_rect(screen).position.y


## Top-left of row / column k (0 = the base one), screen pixels.
func row_origin(screen: Vector2, k: int) -> Vector2:
	var u: float = hw.u
	if vertical:
		var col_h := ROW_LEN * u
		var y := floorf((screen.y - col_h) * 0.5 - 20.0 * u)
		return Vector2(screen.x - (4.0 + ROW_TH * (k + 1)) * u, y) + offset
	var w := (ROW_LEN + 22.0) * u
	return Vector2(screen.x - 4.0 * u - w, _menu_top(screen) - (4.0 + ROW_TH * (k + 1)) * u) + offset


## Row / column k's grip strip.
func grip_rect(screen: Vector2, k: int) -> Rect2:
	var u: float = hw.u
	var o := row_origin(screen, k)
	if vertical:
		return Rect2(o - Vector2(0, GRIP) * u, Vector2(ROW_TH, GRIP) * u)
	return Rect2(o - Vector2(GRIP, 0) * u, Vector2(GRIP, ROW_TH) * u)


## Is `at` on any grip (with a finger's margin)?
func on_grip(screen: Vector2, at: Vector2) -> bool:
	for k in rows:
		if grip_rect(screen, k).grow(4.0 * hw.u).has_point(at):
			return true
	return false


## Move by a drag, keeping the bar on the screen.
func move_by(screen: Vector2, d: Vector2) -> void:
	offset += d
	var r := rect(screen)
	var fix := Vector2.ZERO
	if r.position.x < 0.0:
		fix.x = -r.position.x
	elif r.end.x > screen.x:
		fix.x = screen.x - r.end.x
	if r.position.y < 0.0:
		fix.y = -r.position.y
	elif r.end.y > screen.y:
		fix.y = screen.y - r.end.y
	offset += fix


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var r := Rect2()
	for k in rows:
		var o := row_origin(screen, k)
		var rr := Rect2(o, Vector2(ROW_TH, ROW_LEN) * u) if vertical else \
			Rect2(o, Vector2(ROW_LEN + 22.0, ROW_TH) * u)
		r = rr if k == 0 else r.merge(rr)
	for b in BUTTONS:
		r = r.merge(button_rect(screen, b))
	for k in rows:
		r = r.merge(grip_rect(screen, k))
	return r


func slot_rect(screen: Vector2, k: int, i: int) -> Rect2:
	var u: float = hw.u
	var o := row_origin(screen, k)
	var off: float = PAD + float(SLOT_X[i])
	if vertical:
		return Rect2(o + Vector2(6.0, off) * u, Vector2(36, 36) * u)
	return Rect2(o + Vector2(off, 6.0) * u, Vector2(36, 36) * u)


func button_rect(screen: Vector2, which: String) -> Rect2:
	var u: float = hw.u
	var i := BUTTONS.find(which)
	var base := row_origin(screen, 0)
	if vertical:
		# Under the base column, right to left.
		var x := base.x + (ROW_TH - 3.0 - (BTN + 5.0) * (i + 1)) * u
		return Rect2(Vector2(x, base.y + (ROW_LEN + 5.0) * u), Vector2(BTN, BTN) * u)
	# Right of the base row, bottom up.
	var y := base.y + (ROW_TH - 6.0 - (BTN + 5.0) * i - BTN) * u
	return Rect2(Vector2(base.x + (ROW_LEN + 4.0) * u, y), Vector2(BTN, BTN) * u)


## [Rect2, action] pairs for main.gd's taps (bigger than the art for a
## finger), topmost last.
func hits(screen: Vector2) -> Array:
	var out := [[rect(screen), {"kind": "swallow"}]]
	for k in rows:
		for i in 12:
			out.append([slot_rect(screen, k, i), {"kind": "sc_slot", "slot": k * 12 + i}])
	for b in BUTTONS:
		out.append([button_rect(screen, b).grow(3.0 * hw.u), {"kind": "sc_btn", "which": b}])
	return out


# ------------------------------------------------------------------ state

func button(which: String) -> void:
	match which:
		"lock":
			locked = not locked
		"rotate":
			vertical = not vertical
		"up":
			rows = mini(rows + 1, MAX_ROWS)
		"down":
			rows = maxi(rows - 1, 1)


func set_all(list: Array) -> void:
	shortcuts.clear()
	for s in list:
		shortcuts[int(s["slot"])] = s


func set_one(s: Dictionary) -> void:
	if int(s.get("type", 0)) == 0:
		shortcuts.erase(int(s["slot"]))
	else:
		shortcuts[int(s["slot"])] = s


## A skill's reuse started (own MagicSkillUse, or SkillCoolTime).
func cool(skill_id: int, left_ms: int, total_ms: int) -> void:
	if left_ms > 0:
		cooldowns[skill_id] = [Time.get_ticks_msec() + left_ms, maxi(total_ms, left_ms)]


# -------------------------------------------------------------------- draw

func draw(screen: Vector2, inventory: Dictionary) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var bg := UI.tex("MonIcaEssence/tex_SlotBG")
	var line := maxf(1.0, roundf(u))
	for k in rows:
		var o := row_origin(screen, k)
		var area := Rect2(o, Vector2(ROW_TH, ROW_LEN) * u) if vertical else \
			Rect2(o, Vector2(ROW_LEN, ROW_TH) * u)
		ci.draw_rect(area, Color(0.02, 0.02, 0.03, 0.55))
		ci.draw_rect(area, Color8(110, 95, 70, 200), false, line)
		# The grip: a dark strip with three raised lines along it.
		var g := grip_rect(screen, k)
		ci.draw_rect(g, Color(0.12, 0.1, 0.07, 0.9))
		ci.draw_rect(g, Color8(150, 125, 85, 220), false, line)
		for n in 3:
			var at := (n - 1) * 3.0 * u
			if vertical:
				ci.draw_rect(Rect2(g.position.x + 10.0 * u, g.get_center().y + at, g.size.x - 20.0 * u, line),
					Color8(190, 160, 105))
			else:
				ci.draw_rect(Rect2(g.get_center().x + at, g.position.y + 10.0 * u, line, g.size.y - 20.0 * u),
					Color8(190, 160, 105))
		for i in 12:
			var r := slot_rect(screen, k, i)
			if bg != null:
				# A 'Normal' texture: its art is the top-left 40 x 40 of the
				# 64 x 64 image, drawn at its own size.
				ci.draw_texture_rect_region(bg, Rect2(r.position - Vector2(2, 2) * u, Vector2(40, 40) * u),
					Rect2(0, 0, 40, 40))
			_draw_slot(ci, r, k * 12 + i, inventory, u)
	for b in BUTTONS:
		_draw_button(ci, button_rect(screen, b), b)


func _draw_button(ci: CanvasItem, r: Rect2, which: String) -> void:
	var name := ""
	match which:
		"lock":
			name = "joypad_lock" if locked else "joypad_unlock"
		"rotate":
			name = "shortcut_rotate"
		"up":
			name = "shortcut_expandv" if vertical else "shortcut_expand"
		"down":
			name = "shortcut_minimizev" if vertical else "shortcut_minimize"
	var off := (which == "up" and rows >= MAX_ROWS) or (which == "down" and rows <= 1)
	var t := UI.tex(SC + name)
	if t != null:
		ci.draw_texture_rect(t, r, false, Color(1, 1, 1, 0.35) if off else Color.WHITE)


func _draw_slot(ci: CanvasItem, r: Rect2, slot: int, inventory: Dictionary, u: float) -> void:
	var s: Dictionary = shortcuts.get(slot, {})
	if s.is_empty():
		return
	var tex: Texture2D = null
	var count := 0
	var grey := false
	var cd := []
	match int(s["type"]):
		1:
			var it: Dictionary = inventory.get(int(s["id"]), {})
			if it.is_empty():
				return
			tex = InventoryWnd.icon(int(it["item_id"]))
			count = int(it.get("count", 1))
			# Item reuse (ExUseSharedGroupItem): by the shortcut's group, or the item.
			cd = item_cooldowns.get("g%d" % int(s.get("group", 0)), []) if int(s.get("group", 0)) > 0 else []
			if cd.is_empty():
				cd = item_cooldowns.get("i%d" % int(it["item_id"]), [])
			if not cd.is_empty() and int(cd[0]) <= Time.get_ticks_msec():
				cd = []
		2:
			var sid := int(s["id"])
			var known: Dictionary = skills.get(sid, {})
			tex = _icon_tex(str(skill_info(sid, int(known.get("level", s.get("level", 1))))[1]))
			grey = bool(known.get("disabled", false))
			cd = cooldowns.get(sid, [])
		3:
			tex = _icon_tex(str(action_info(int(s["id"]))[1]))
		4:
			var mac: Dictionary = macros.get(int(s["id"]), {})
			if mac.is_empty():
				return
			tex = UI.tex("L2UI/macro_icon%d" % (int(mac["icon"]) + 1))
		5:
			tex = UI.tex(SC + "shortcut_recipeicon")
	var down := slot == pressed and Time.get_ticks_msec() < pressed_until
	var ir := Rect2(r.position + Vector2(2, 2) * u, Vector2(32, 32) * u)
	if down:
		ir = ir.grow(-1.0 * u)
	if tex != null:
		ci.draw_texture_rect(tex, ir, false, Color(0.45, 0.45, 0.45) if grey else Color.WHITE)
	else:
		hw.font.text_centred(ci, "M" if int(s["type"]) == 4 else "?", ir.get_center() + Vector2(0, 4 * u),
			hw.font.px(u), Color.WHITE)
	if int(s["type"]) == 2 and toggled(int(s["id"])):
		toggle_on(hw, ir)
	if int(s["type"]) == 4:
		# A macro: the gold outline and its acronym; running, the light.
		var outl := UI.tex("MonIcaEssence/MacroOutline32")
		if outl != null:
			ci.draw_texture_rect(outl, ir, false)
		var ac := str(macros.get(int(s["id"]), {}).get("acronym", ""))
		if ac != "":
			hw.font.text_centred(ci, ac, Vector2(ir.get_center().x, ir.end.y - 3.0 * u).floor(),
				hw.font.px(u), Color.WHITE, Color(0, 0, 0, 0.9))
		if int(s["id"]) == running_macro:
			toggle_on(hw, ir)
	# A soulshot / spiritshot on auto-use: the same running light.
	if int(s["type"]) == 1 and not auto_shots.is_empty():
		var it: Dictionary = inventory.get(int(s["id"]), {})
		if auto_shots.has(int(it.get("item_id", 0))):
			toggle_on(hw, ir)
	# Reuse: a dark sweep over what is left, the seconds in the middle.
	if not cd.is_empty():
		var left := int(cd[0]) - Time.get_ticks_msec()
		if left <= 0:
			if int(s["type"]) == 2:
				cooldowns.erase(int(s["id"]))
		else:
			sweep(hw, ir, left, int(cd[1]))
	if count > 1:
		var txt := str(count) if count < 10000 else "9999+"
		var fs: int = hw.font.px(u)
		var w: float = hw.font.width(txt, fs)
		hw.font.text(ci, txt, Vector2(ir.end.x - w, ir.end.y).floor(), fs, Color.WHITE)
