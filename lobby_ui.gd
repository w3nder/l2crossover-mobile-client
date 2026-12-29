extends Control
##
## The character screen's panels over the 3D lobby, laid out like the
## desktop's (this server's MonIcaEssence LobbyMenuWnd skin):
##
##   top left      "Select Character"
##   right         seven slots: a filled one is the class portrait
##                 (LobbyMenuWnd.Class_<kind>_<sex>) on ContentButton with
##                 the level, class and name; an empty one is ClearButton's
##                 "+" and opens character creation
##   bottom centre name, level and class, the HP / MP / VP / XP gauges
##                 (Lobby_*_BG / Lobby_*_Gauge, left-centre-right), SP and
##                 karma, arrows to step through the characters, and the
##                 Start button with its LobbyEffectButton glow
##   bottom right  Create, Delete (Restore for a marked one), Re-Login
##
## The name floats over the selected character's head. Sizes are desktop
## pixels times `u` (ui/l2ui.gd); the slot column shrinks to fit a short
## screen.

const UI := preload("res://ui/l2ui.gd")
const L2Font := preload("res://l2font.gd")
const ClassNames := preload("res://net/class_names.gd")
const MN := "MonIcaEssence/"

const SLOTS := 7
const CARD := Vector2(328, 87)
const CARD_GAP := 14
const RACES := ["Human", "Elf", "Dark Elf", "Orc", "Dwarf", "Kamael"]
## Creation choices: the starting classes, [race id, class id, label].
const STARTS := [
	[0, 0, "Human Fighter"], [0, 10, "Human Mystic"],
	[1, 18, "Elven Fighter"], [1, 25, "Elven Mystic"],
	[2, 31, "Dark Elven Fighter"], [2, 38, "Dark Elven Mystic"],
	[3, 44, "Orc Fighter"], [3, 49, "Orc Mystic"],
	[4, 53, "Dwarven Fighter"],
	[5, 123, "Kamael Soldier (male)"], [5, 124, "Kamael Soldier (female)"],
]
## What the desktop shows for the first class of each tree.
const ROOT_NAMES := {0: "Human Fighter", 10: "Human Mystic", 18: "Elven Fighter",
	25: "Elven Mystic", 31: "Dark Fighter", 38: "Dark Mystic", 44: "Orc Fighter",
	49: "Orc Mystic", 53: "Dwarven Fighter", 123: "Kamael Soldier", 124: "Kamael Soldier"}
## Mystic class ids (the portrait differs from the fighter's).
const MYSTICS := [10, 11, 12, 13, 14, 15, 16, 17, 25, 26, 27, 28, 29, 30, 38, 39, 40, 41,
	42, 43, 49, 50, 51, 52, 94, 95, 96, 97, 98, 103, 104, 105, 110, 111, 112, 115, 116]

var lobby: Node = null
var u := 1
var _big: RefCounted = null
var _small: RefCounted = null
var _cards: Array = []            # Rect2 per slot, screen space
var _info_rect := Rect2()
var _arrows := [Rect2(), Rect2()]
var _start_rect := Rect2()
var _buttons: HBoxContainer = null
var _delete_btn: Button = null
var _dialog: PanelContainer = null
var _glow_frame := 0.0
var _glow: Array = []
var _hover := -1
var _pressed_start := false
var _card_h := 87.0


func _ready() -> void:
	u = UI.unit(get_viewport_rect().size)
	theme = UI.theme(u)
	mouse_filter = Control.MOUSE_FILTER_STOP
	# LargeFont-e's atlas does not map right yet; the big lines are the
	# small face at twice the size.
	_big = L2Font.build("SmallFont-e")
	_small = L2Font.build("SmallFont-e")
	for i in range(1, 82):
		var t := UI.tex(MN + "Lobby_Button_%02d" % i, 1)
		if t != null:
			_glow.append(t)
	_buttons = HBoxContainer.new()
	_buttons.add_theme_constant_override("separation", 12 * u)
	add_child(_buttons)
	_buttons.add_child(UI.button("Create", show_create, u, 92))
	_delete_btn = UI.button("Delete", _confirm_delete, u, 92)
	_buttons.add_child(_delete_btn)
	_buttons.add_child(UI.button("Re-Login", func() -> void: lobby.relogin(), u, 92))
	get_viewport().size_changed.connect(_layout)
	_layout()


func rebuild() -> void:
	_layout()
	refresh()


func refresh() -> void:
	var c := _current()
	_delete_btn.text = "Restore" if not c.is_empty() and int(c.get("delete_seconds", 0)) > 0 else "Delete"
	_delete_btn.disabled = c.is_empty()
	queue_redraw()


func _current() -> Dictionary:
	if lobby == null or lobby.selected < 0 or lobby.selected >= lobby.chars.size():
		return {}
	return lobby.chars[lobby.selected]


func _layout() -> void:
	var vp := get_viewport_rect().size
	# Under a CanvasLayer the full-rect anchors do not size this; without an
	# explicit size it stays 0x0 and no tap on the cards or Start lands.
	position = Vector2.ZERO
	size = vp
	var top := 58.0 * u
	var bottom := 60.0 * u
	var avail := vp.y - top - bottom
	_card_h = minf(CARD.y * u, avail / SLOTS - CARD_GAP * u * 0.6)
	var gap := minf(CARD_GAP * u, (avail - _card_h * SLOTS) / maxf(SLOTS - 1, 1))
	var w := _card_h * CARD.x / CARD.y
	_cards = []
	for i in SLOTS:
		_cards.append(Rect2(vp.x - w - 8 * u, top + i * (_card_h + gap), w, _card_h))
	var iw := 272.0 * u
	var ih := 118.0 * u
	_info_rect = Rect2((vp.x - iw) * 0.5, vp.y - ih - 46 * u, iw, ih)
	_arrows[0] = Rect2(_info_rect.position.x - 34 * u, _info_rect.position.y + 46 * u, 32 * u, 64 * u)
	_arrows[1] = Rect2(_info_rect.end.x + 2 * u, _info_rect.position.y + 46 * u, 32 * u, 64 * u)
	# StartGame's painted part is (2,2)-(113,37) of 128x64: centre that.
	_start_rect = Rect2(_info_rect.get_center().x - 58 * u, vp.y - 40 * u, 128 * u, 64 * u)
	_buttons.reset_size()
	var bs := _buttons.get_combined_minimum_size()
	_buttons.position = Vector2(vp.x - bs.x - 10 * u, vp.y - bs.y - 8 * u)
	if _dialog != null:
		_centre_dialog()
	queue_redraw()


func _process(delta: float) -> void:
	_glow_frame = fmod(_glow_frame + delta * 24.0, maxf(_glow.size(), 1))
	queue_redraw()


# ------------------------------------------------------------------ draw

func _draw() -> void:
	var vp := get_viewport_rect().size
	# The dark strip along the bottom, under the Start button.
	draw_rect(Rect2(0, vp.y - 26 * u, vp.x, 26 * u), Color(0, 0, 0, 0.55))
	_text(_big, "Select Character", Vector2(14 * u, 34 * u), Color(0.82, 0.84, 0.86), false, 2)
	for i in SLOTS:
		_draw_card(i)
	var c := _current()
	if not c.is_empty():
		_draw_info(c)
		var head: Vector2 = lobby.head_screen(lobby.selected)
		if head != Vector2.INF:
			_text(_small, str(c["name"]), head, Color.WHITE, true, 1)
	_draw_start()


func _text(f: RefCounted, s: String, at: Vector2, colour: Color, centred := false, mul := 1) -> void:
	if f == null or not f.loaded:
		return
	var size: int = f.px(u) * mul
	if centred:
		f.text_centred(self, s, at, size, colour)
	else:
		f.text(self, s, at, size, colour)


func _nine(name: String, r: Rect2, margin: int) -> void:
	var t := UI.tex(MN + name, u)
	if t == null:
		return
	var art := UI.art_rect(MN + name)
	var src := Rect2(art.position * u, art.size * u) if art.has_area() else Rect2(Vector2.ZERO, t.get_size())
	var m := margin * u
	if r.size.x < m * 2 or r.size.y < m * 2:
		draw_texture_rect_region(t, r, src)
	else:
		_nine_draw(t, r, m, src)


func _nine_draw(t: Texture2D, r: Rect2, m: float, src: Rect2) -> void:
	var o := src.position
	var xs := [o.x, o.x + m, src.end.x - m, src.end.x]
	var ys := [o.y, o.y + m, src.end.y - m, src.end.y]
	var dx := [r.position.x, r.position.x + m, r.end.x - m, r.end.x]
	var dy := [r.position.y, r.position.y + m, r.end.y - m, r.end.y]
	for yi in 3:
		for xi in 3:
			draw_texture_rect_region(t, Rect2(dx[xi], dy[yi], dx[xi + 1] - dx[xi], dy[yi + 1] - dy[yi]),
				Rect2(xs[xi], ys[yi], xs[xi + 1] - xs[xi], ys[yi + 1] - ys[yi]))


func _portrait(c: Dictionary) -> String:
	var race := int(c.get("race", 0))
	var cls := int(c.get("class_id", 0))
	var kind := 0
	match race:
		0: kind = 1 if cls in MYSTICS else 0
		1: kind = 3 if cls in MYSTICS else 2
		2: kind = 5 if cls in MYSTICS else 4
		3: kind = 7 if cls in MYSTICS else 6
		4: kind = 8
		5: kind = 9
	return "Class_%d_%d" % [kind, 1 if c.get("female", false) else 0]


static func class_label(c: Dictionary) -> String:
	var cls := int(c.get("class_id", 0))
	if ROOT_NAMES.has(cls):
		return ROOT_NAMES[cls]
	return ClassNames.NAMES.get(cls, "Class %d" % cls)


func _draw_card(i: int) -> void:
	var r: Rect2 = _cards[i]
	var chars: Array = lobby.chars if lobby != null else []
	if i >= chars.size():
		# An empty slot: the "+" plate, only the first one bright.
		var nm := MN + ("ClearButton_Over" if _hover == i else "ClearButton")
		var t := UI.tex(nm, 1)
		if t != null:
			draw_texture_rect_region(t, r, UI.art_rect(nm), Color(1, 1, 1, 0.8 if i == chars.size() else 0.5))
		return
	var c: Dictionary = chars[i]
	var sel: bool = i == lobby.selected
	var deleted := int(c.get("delete_seconds", 0)) > 0
	draw_rect(r, Color(0, 0, 0, 0.35))
	var p := UI.tex(MN + _portrait(c), 1)
	if p != null:
		var ph := r.size.y - 4 * u
		var art := UI.art_rect(MN + _portrait(c))
		draw_texture_rect_region(p, Rect2(r.position + Vector2(2 * u, 2 * u), Vector2(ph * art.size.x / art.size.y, ph)),
			art, Color(0.55, 0.55, 0.55) if deleted else Color.WHITE)
	var frame := "ContentButton"
	if deleted:
		frame = "ContentButton_Deleted_Selected" if sel else "ContentButton_Deleted"
	elif sel:
		frame = "ContentButton_Selected_Over" if _hover == i else "ContentButton_Selected"
	elif _hover == i:
		frame = "ContentButton_Over"
	_nine(frame, r, 6)
	var right := r.end.x - 12 * u
	var s := r.size.y / (CARD.y * u)
	_text_right(_big, "Lv. %d" % int(c.get("level", 1)), Vector2(right, r.position.y + 30 * u * s), Color.WHITE, 2 if s > 0.8 else 1)
	_text_right(_small, class_label(c), Vector2(right, r.position.y + 58 * u * s), UI.TEXT, 1)
	_text_right(_small, str(c.get("name", "")), Vector2(right, r.position.y + 74 * u * s),
		UI.BAD if deleted else Color(0.93, 0.78, 0.30), 1)


func _text_right(f: RefCounted, s: String, at: Vector2, colour: Color, mul: int) -> void:
	if f == null or not f.loaded:
		return
	var size: int = f.px(u) * mul
	f.text(self, s, Vector2(at.x - f.width(s, size), at.y), size, colour)


func _bar(kind: String, r: Rect2, fraction: float, label: String, value: String) -> void:
	_label_at(label, Vector2(r.position.x - 22 * u, r.get_center().y))
	_three("Lobby_%s_BG" % kind, r)
	var f := clampf(fraction, 0.0, 1.0)
	if f > 0.0:
		_three("Lobby_%s_Gauge" % kind, Rect2(r.position, Vector2(maxf(r.size.x * f, 16 * u), r.size.y)))
	if value != "":
		_text(_small, value, r.get_center() + Vector2(0, 4 * u), Color.WHITE, true, 1)


## A small label whose middle sits at `left_mid` (x = its left edge).
func _label_at(s: String, left_mid: Vector2) -> void:
	if _small.loaded:
		_small.text(self, s, left_mid + Vector2(0, 4 * u), _small.px(u), UI.TEXT)


## A gauge from its _Left, _Center and _Right slices (8 x 16 each).
func _three(base: String, r: Rect2) -> void:
	var l := UI.tex(MN + base + "_Left", u)
	var c := UI.tex(MN + base + "_Center", u)
	var rt := UI.tex(MN + base + "_Right", u)
	if l == null or c == null or rt == null:
		draw_rect(r, Color(0.2, 0.2, 0.2))
		return
	var e := 8.0 * u
	var h := r.size.y
	draw_texture_rect(l, Rect2(r.position, Vector2(e, h)), false)
	draw_texture_rect(c, Rect2(r.position + Vector2(e, 0), Vector2(maxf(r.size.x - 2 * e, 0), h)), false)
	draw_texture_rect(rt, Rect2(Vector2(r.end.x - e, r.position.y), Vector2(e, h)), false)


func _draw_info(c: Dictionary) -> void:
	var r := _info_rect
	var cx := r.get_center().x
	_text(_big, str(c.get("name", "")), Vector2(cx, r.position.y + 18 * u), Color(0.93, 0.78, 0.30), true, 2)
	_text(_small, "Lv.%d %s" % [int(c.get("level", 1)), class_label(c)], Vector2(cx, r.position.y + 33 * u), UI.TEXT, true, 1)
	var x0 := r.position.x + 24 * u
	var full := r.size.x - 30 * u
	var half := full * 0.5 - 20 * u
	var y := r.position.y + 42 * u
	var bh := 13.0 * u
	var hp := float(c.get("hp", 0.0))
	var mhp := maxf(float(c.get("max_hp", 1.0)), 1.0)
	var mp := float(c.get("mp", 0.0))
	var mmp := maxf(float(c.get("max_mp", 1.0)), 1.0)
	_bar("HP", Rect2(x0, y, half, bh), hp / mhp, "HP", "%d/%d" % [int(hp), int(mhp)])
	_bar("MP", Rect2(x0 + half + 44 * u, y, half, bh), mp / mmp, "MP", "%d/%d" % [int(mp), int(mmp)])
	y += 17 * u
	var vit := float(c.get("vitality", 0))
	_bar("VP", Rect2(x0, y, full, bh), vit / 20000.0, "VP", "")
	y += 17 * u
	var pct := _exp_percent(c)
	_bar("XP", Rect2(x0, y, full, bh), pct / 100.0, "XP", "%.2f%%" % pct)
	y += 17 * u
	_label_at("SP", Vector2(x0 - 22 * u, y + bh * 0.5))
	_box(Rect2(x0, y, half, bh), str(int(c.get("sp", 0))))
	_label_at("Karma", Vector2(x0 + half + 6 * u, y + bh * 0.5))
	_box(Rect2(x0 + half + 44 * u, y, half, bh), str(int(c.get("karma", 0))))
	# Arrows step through the characters.
	for k in 2:
		var name := ("Left_Arrow_" if k == 0 else "Right_Arrow_") + "Normal"
		var t := UI.tex(MN + name, u)
		if t != null and lobby.chars.size() > 1:
			draw_texture_rect(t, _arrows[k], false)


func _box(r: Rect2, value: String) -> void:
	draw_rect(r, Color(0.05, 0.05, 0.05, 0.85))
	draw_rect(r, Color(0.30, 0.29, 0.27), false, u)
	_text(_small, value, r.get_center() + Vector2(0, 4 * u), UI.TEXT, true, 1)


## Experience into the current level, as a percentage, from the level
## table (Mobius experience.xml; levels 1-85).
func _exp_percent(c: Dictionary) -> float:
	const EXP := [0, 0, 68, 363, 1168, 2884, 6038, 11287, 19423, 31378, 48229, 71201,
		101676, 141192, 191452, 254327, 331864, 426284, 539995, 675590, 835854, 1023775,
		1242536, 1495531, 1786365, 2118860, 2497059, 2925229, 3407873, 3949727, 4555766,
		5231213, 5981539, 6812472, 7729999, 8740372, 9850111, 11066012, 12395149, 13844879,
		15422851, 17137015, 18995625, 21007249, 23180780, 25525434, 28050762, 30766659,
		33683369, 36811493, 40162006, 43746264, 47576014, 51663400, 56020975, 60661713,
		65599024, 70846766, 76419258, 82331284, 88598106, 95235478, 102259652, 109687391,
		117535978, 125823228, 134567495, 143787686, 153503260, 163734245, 174501257,
		185825498, 197728776, 210233520, 223362778, 237140239, 251590247, 266737810,
		282608623, 299229082, 316626307, 334828155, 353863243, 373760960, 394551488,
		416265826]
	var lv := clampi(int(c.get("level", 1)), 1, EXP.size() - 2)
	var lo := float(EXP[lv])
	var hi := float(EXP[lv + 1])
	return clampf((float(c.get("exp", 0)) - lo) / maxf(hi - lo, 1.0) * 100.0, 0.0, 100.0)


func _draw_start() -> void:
	# The glowing LobbyEffectButton animation is the desktop's hover state;
	# a phone has no hover, so it is the button at all times (drawing the
	# plain StartGame under it showed as a second button behind). Pressed
	# shows Lobby_Button_Down.
	var t: Texture2D = null
	if _pressed_start:
		t = UI.tex(MN + "Lobby_Button_Down", 1)
	elif not _glow.is_empty():
		t = _glow[int(_glow_frame) % _glow.size()]
	else:
		t = UI.tex(MN + "StartGame", 1)
	if t != null:
		draw_texture_rect(t, _start_rect, false, Color(1, 1, 1, 1) if not _current().is_empty() else Color(0.6, 0.6, 0.6))
	# Centred on the painted button (about (2,3)-(119,43) of the 128x64 frame).
	_text(_small, "Start", Vector2(_start_rect.position.x + 60 * u, _start_rect.position.y + 27 * u), Color.WHITE, true, 1)


# ----------------------------------------------------------------- input

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var h := -1
		for i in _cards.size():
			if (_cards[i] as Rect2).has_point(event.position):
				h = i
		if h != _hover:
			_hover = h
			queue_redraw()
		return
	if not (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT):
		return
	var pos: Vector2 = event.position
	if event.pressed:
		_pressed_start = _start_rect.grow(-8 * u).has_point(pos) and not _current().is_empty()
		queue_redraw()
		return
	if _pressed_start:
		_pressed_start = false
		if _start_rect.grow(-8 * u).has_point(pos):
			UI.click()
			lobby.enter()
		queue_redraw()
		return
	if _dialog != null:
		return
	for i in _cards.size():
		if (_cards[i] as Rect2).has_point(pos):
			UI.click()
			if i < lobby.chars.size():
				lobby.select(i)
			else:
				show_create()
			return
	for k in 2:
		if (_arrows[k] as Rect2).has_point(pos) and lobby.chars.size() > 1:
			UI.click()
			var n: int = lobby.chars.size()
			lobby.select((lobby.selected + (1 if k == 1 else -1) + n) % n)
			return
	lobby.pick_at(pos)


# --------------------------------------------------------------- dialogs

func _open(content: Control) -> void:
	close_dialog()
	UI.play("InterfaceSound/system_open_01", -8.0)
	_dialog = PanelContainer.new()
	_dialog.add_child(content)
	add_child(_dialog)
	_centre_dialog.call_deferred()


func _centre_dialog() -> void:
	if _dialog == null:
		return
	var vp := get_viewport_rect().size
	_dialog.reset_size()
	var s := _dialog.get_combined_minimum_size()
	var lift := 0.0
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		var kh := float(DisplayServer.virtual_keyboard_get_height())
		if kh > 0.0:
			lift = maxf((vp.y - s.y) * 0.4 + s.y - (vp.y - kh) + 8 * u, 0.0)
	_dialog.position = Vector2((vp.x - s.x) * 0.5, (vp.y - s.y) * 0.4 - lift)


func close_dialog() -> void:
	if _dialog != null:
		_dialog.queue_free()
		_dialog = null
		var f := get_viewport().gui_get_focus_owner()
		if f != null:
			f.release_focus()
		if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
			DisplayServer.virtual_keyboard_hide()


func message(text: String, bad := false) -> void:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8 * u)
	var l := UI.label(text, UI.BAD if bad else UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(230 * u, 0)
	col.add_child(l)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(UI.button("OK", close_dialog, u, 80))
	col.add_child(row)
	_open(col)


func _confirm_delete() -> void:
	var c := _current()
	if c.is_empty():
		return
	if int(c.get("delete_seconds", 0)) > 0:
		lobby.delete_selected()
		return
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8 * u)
	var l := UI.label("Do you really want to delete %s?" % c["name"], UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(230 * u, 0)
	col.add_child(l)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 8 * u)
	row.add_child(UI.button("OK", func() -> void:
		close_dialog()
		lobby.delete_selected(), u, 80))
	row.add_child(UI.button("Cancel", close_dialog, u, 80))
	col.add_child(row)
	_open(col)


func show_create() -> void:
	if lobby.chars.size() >= SLOTS:
		message("There is no free character slot.", true)
		return
	close_dialog()
	lobby.open_create()
