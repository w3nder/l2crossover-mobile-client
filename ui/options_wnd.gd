extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Options (the System Menu's Options; the desktop's OptionWnd, cut down to
## what the phone client has): five tabs in the desktop's frame and tab art.
##   Video  graphics quality (Low / Medium / High), performance info on / off,
##          interface size (Auto, or a fixed smaller multiple: DeX / TV)
##   Audio  master, music, ambient, effects and voice volume (audio buses)
##   Game   clan crests over heads, quest auto-tracking, lock the shortcut
##          bar, refuse trade / party / duel requests, refuse whispers
##   Gamepad  right-stick camera (invert up/down, sensitivity) and which
##          shortcut slot each gamepad button uses (< > cycle Off + the
##          slots of the rows shown; a held button lights its row). Tap
##          a button's name, then press it on the pad: whatever the pad
##          sends (button or axis - Android pads differ, LT/RT especially)
##          becomes that row's input (main.gd _pad_in)
##   Display  whose names show, the radar, the items on the ground, how many
##          characters are drawn at once, the gamma, the automatic resolution
##          (view_opts.gd)
##   Keys   a physical keyboard's key per shortcut slot (tap a slot, press
##          a key; Backspace / Delete clears, Esc cancels), one row at a time
## The window only draws and reports: a tap returns {"set": key, "value": v}
## and main.gd applies and saves it; `value` reads the current state back.

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const W := 380.0
const H := 350.0
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const CAPTION := Color8(230, 220, 190)
const GOLD := Color8(176, 146, 92)
const TABS := ["Video", "Audio", "Game", "Gamepad", "Keys", "Display"]
const TAB_ORDER := [0, 5, 1, 2, 3, 4]   # left to right
const TAB_W := 61.0
const NAME_CHECKS := [["name_me", "My own"], ["name_npc", "NPCs, monsters"], ["name_clan", "Clan"],
	["name_party", "Party"], ["name_other", "Other players"]]
const DROPS := ["Hidden", "Shown", "Names"]
const MOST := [[15, "15"], [30, "30"], [60, "60"], [100, "100"], [0, "All"]]
const GAMMAS := [[0.4, "Lowest"], [0.6, "Low"], [0.8, "Normal"], [1.0, "High"], [1.2, "Max"]]
const QUALITY := ["Low", "Medium", "High"]
const VIEWS := [[0.6, "Near"], [0.8, "Medium"], [1.0, "Normal"], [1.4, "Far"], [2.0, "Max"]]
const SLIDERS := [["master", "Master Volume"], ["music", "Music"], ["ambient", "Ambient Sounds"],
	["effects", "Sound Effects"], ["voice", "Voices"]]
const CHECKS := [["crests", "Show clan crests over characters"], ["quest_auto", "Track quests automatically"],
	["lock_bar", "Lock the shortcut bar"], ["refuse_trade", "Refuse trade requests"],
	["refuse_party", "Refuse party invitations"], ["refuse_duel", "Refuse duel requests"],
	["refuse_whisper", "Refuse whispers"], ["show_mods", "Show the Ctrl / Shift buttons"]]
const TRACK := Rect2(130, 0, 150, 10)   # x, width of a slider's track (y per row)
## Gamepad buttons in main.gd's PAD_SLOTS order (Xbox names).
const PAD_NAMES := ["A", "B", "X", "Y", "LB", "RB", "LT", "RT", "L3", "R3", "Back", "Start"]
const PAD_SENS_Y := 120.0               # the Controller tab's sensitivity slider
const PAD_ROW_Y := 174.0                # first button row
const PAD_ROW_H := 24.0
const PAD_COL_W := 180.0
const KEY_ROW_Y := 96.0                 # Keys tab: first slot row
const KEY_ROW_H := 27.0
const KEY_COL_W := 180.0

var hw = null
var open := false
var tab := 0
var pos := Vector2(-1, -1)
var value: Callable                  # (key) -> bool / float / int
var key_listen := -1                 # Keys tab: the slot id waiting for a key press
var pad_listen := -1                 # Gamepad tab: the button row waiting to be pressed
var key_row := 0                     # Keys tab: the shortcut row shown (0-2)
var _hits: Array = []


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(W, H) * u
	if pos.x < 0.0:
		return Rect2(((screen - s) * 0.5).floor().max(Vector2.ZERO), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - s.x, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, s.y), maxf(screen.y - s.y, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 28.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


## The open tab's sliders: [[key, y], ...].
func _slider_rows() -> Array:
	if tab == 1:
		var out := []
		for i in SLIDERS.size():
			out.append([str(SLIDERS[i][0]), 74.0 + 36.0 * i])
		return out
	if tab == 3:
		return [["pad_sens", PAD_SENS_Y]]
	return []


## A slider's track on screen (Rect2() when that slider is not shown).
func slider_track(screen: Vector2, key: String) -> Rect2:
	var o := rect(screen).position
	var u: float = hw.u
	for row in _slider_rows():
		if str(row[0]) == key:
			return Rect2(o + Vector2(TRACK.position.x, float(row[1])) * u, Vector2(TRACK.size.x, TRACK.size.y) * u)
	return Rect2()


## The slider under a screen point: [key, track rect] or [].
func slider_at(screen: Vector2, at: Vector2) -> Array:
	if not open:
		return []
	for row in _slider_rows():
		var tr := slider_track(screen, str(row[0]))
		if tr.grow(10.0 * hw.u).has_point(at):
			return [str(row[0]), tr]
	return []


## Camera speed factor of the sensitivity slider (0..1): x0.35 .. x2.8, 0.5 = x1.
static func pad_sens_mul(v: float) -> float:
	return pow(2.0, (v - 0.5) * 3.0)


## A slot id as the Controller tab shows it: Off, 1-12, or row-slot with 2+ rows.
static func pad_slot_text(slot: int, rows: int) -> String:
	if slot < 0:
		return "Off"
	if rows <= 1:
		return str(slot + 1)
	return "%d-%d" % [slot / 12 + 1, slot % 12 + 1]


## A slider set from a finger's x.
static func slider_value(tr: Rect2, x: float) -> float:
	return snappedf(clampf((x - tr.position.x) / tr.size.x, 0.0, 1.0), 0.05)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "opt", "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A tap: {} or {"set": key, "value": v}.
func act(a: Dictionary, screen: Vector2, at: Vector2) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
			key_listen = -1
			pad_listen = -1
		"tab":
			tab = int(a["i"])
			key_listen = -1
			pad_listen = -1
		"pad_learn":
			var bi := int(a["i"])
			pad_listen = -1 if pad_listen == bi else bi
		"key_pick":
			var slot := int(a["slot"])
			key_listen = -1 if key_listen == slot else slot
		"key_row":
			var rows := maxi(1, int(value.call("pad_rows")))
			key_row = posmod(key_row + int(a["d"]), rows)
			key_listen = -1
		"key_default":
			key_listen = -1
			return {"set": "key_default", "value": true}
		"key_clear":
			key_listen = -1
			return {"set": "key_clear", "value": true}
		"quality":
			return {"set": "quality", "value": int(a["i"])}
		"ui_scale":
			return {"set": "ui_scale", "value": int(a["n"])}
		"put":
			return {"set": str(a["key"]), "value": a["v"]}
		"check":
			return {"set": str(a["key"]), "value": not bool(value.call(str(a["key"])))}
		"slider":
			var sl := slider_at(screen, at)
			if not sl.is_empty():
				return {"set": str(sl[0]), "value": slider_value(sl[1], at.x)}
		"pad_step":
			# Cycle Off, then every slot of the rows shown (and back round).
			var i := int(a["i"])
			var n := maxi(1, int(value.call("pad_rows"))) * 12
			var cur := int(value.call("pad_btn:%d" % i))
			if cur >= n:
				cur = -1
			var nxt := posmod(cur + 1 + int(a["d"]), n + 1) - 1
			return {"set": "pad_btn:%d" % i, "value": nxt}
		"reset_places":
			return {"set": "reset_places", "value": true}
		"pad_default":
			pad_listen = -1
			return {"set": "pad_default", "value": true}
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
	_hits.append([r, {"kind": "opt", "id": "swallow"}])
	hw.frame(o, W, H, "Options", CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(W - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "close")
	for k in TAB_ORDER.size():
		var i: int = TAB_ORDER[k]
		var tr := Rect2(o + Vector2(8 + TAB_W * k, 31) * u, Vector2(TAB_W, 23) * u)
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		if t != null:
			ci.draw_texture_rect(t, tr, false)
		hw.label_c(o, 8 + TAB_W * k + TAB_W * 0.5, 36, str(TABS[i]), CAPTION if i == tab else GREY)
		_hit(tr, "tab", {"i": i})
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(5, 54) * u, Vector2(W - 10, H - 62) * u), [9, 25, 32], [24, 33, 64])
	match tab:
		0:
			_draw_video(o)
		1:
			_draw_audio(o)
		2:
			_draw_game(o)
		3:
			_draw_controller(o)
		4:
			_draw_keys(o)
		5:
			_draw_display(o)


## A check in one of two columns (x, w).
func _check2(o: Vector2, x: float, y: float, w: float, key: String, text: String) -> void:
	var u: float = hw.u
	var t := UI.tex("L2UI/CheckBox" + ("_checked" if bool(value.call(key)) else ""))
	if t != null:
		hw.ci.draw_texture_rect(t, Rect2(o + Vector2(x, y) * u, Vector2(16, 16) * u), false)
	hw.label(o, x + 22, y + 2, text, TEXT)
	_hit(Rect2(o + Vector2(x - 6, y - 3) * u, Vector2(w, 22) * u), "check", {"key": key})


## One of several buttons side by side: list = [[value, text], ...].
func _pick(o: Vector2, x: float, y: float, w: float, key: String, list: Array) -> void:
	var u: float = hw.u
	var now := float(value.call(key))
	for i in list.size():
		var bx := x + (w + 4.0) * i
		var br := Rect2(o + Vector2(bx, y) * u, Vector2(w, 24) * u)
		var on := absf(now - float(list[i][0])) < 0.01
		hw.split9(CT + ("Button_DF_Click" if on else "Button_DF"), br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, bx + w * 0.5, y + 5, str(list[i][1]), GOLD if on else CAPTION)
		_hit(br, "put", {"key": key, "v": list[i][0]})


func _draw_display(o: Vector2) -> void:
	hw.label(o, 20, 61, "Names shown", CAPTION)
	for i in NAME_CHECKS.size():
		_check2(o, 20.0 + 176.0 * (i % 2), 79.0 + 22.0 * (i / 2), 172.0, str(NAME_CHECKS[i][0]), str(NAME_CHECKS[i][1]))
	hw.label(o, 20, 147, "Items on the ground", CAPTION)
	_pick(o, 150, 143, 67, "drops", [[0, DROPS[0]], [1, DROPS[1]], [2, DROPS[2]]])
	hw.label(o, 20, 176, "Characters shown at once", CAPTION)
	_pick(o, 20, 191, 64, "most", MOST)
	hw.label(o, 20, 221, "Gamma", CAPTION)
	_pick(o, 20, 236, 64, "gamma", GAMMAS)
	_check2(o, 20, 269, 150, "radar", "Radar")
	_check2(o, 196, 269, 172, "auto_res", "Automatic resolution")
	hw.label(o, 20, 290, "Automatic: the 3D picture gets coarser while the game", GREY)
	hw.label(o, 20, 304, "runs slower than 27 frames a second.", GREY)
	hw.label(o, 20, 328, "Windows, shortcut bar, radar", CAPTION)
	_small_button(o, 196, 325, 168, "Back to their places", "reset_places")


func _check(o: Vector2, y: float, key: String, text: String) -> void:
	var u: float = hw.u
	var on := bool(value.call(key))
	var t := UI.tex("L2UI/CheckBox" + ("_checked" if on else ""))
	if t != null:
		hw.ci.draw_texture_rect(t, Rect2(o + Vector2(20, y) * u, Vector2(16, 16) * u), false)
	hw.label(o, 44, y + 2, text, TEXT)
	_hit(Rect2(o + Vector2(12, y - 6) * u, Vector2(W - 24, 28) * u), "check", {"key": key})


func _draw_video(o: Vector2) -> void:
	var u: float = hw.u
	hw.label(o, 20, 72, "Graphics quality", TEXT)
	var q := int(value.call("quality"))
	for i in QUALITY.size():
		var br := Rect2(o + Vector2(20 + 98 * i, 92) * u, Vector2(92, 27) * u)
		hw.split9(CT + ("Button_DF_Click" if i == q else "Button_DF"), br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, 20 + 98 * i + 46, 98, str(QUALITY[i]), CAPTION)
		_hit(br, "quality", {"i": i})
	hw.label(o, 20, 126, "Lower: fewer details, longer battery.", GREY)
	_check(o, 160, "perf", "Show performance information")
	# Interface size: Auto, or a whole multiple below the automatic one
	# (the art stays sharp only at whole multiples).
	var auto := int(value.call("ui_auto"))
	var pick := int(value.call("ui_scale"))
	hw.label(o, 20, 198, "Interface size", TEXT)
	var opts := [0]
	for n in range(1, mini(auto, 5)):
		opts.append(n)
	for i in opts.size():
		var n: int = opts[i]
		var bw := 92.0 if n == 0 else 52.0
		var bx := 20.0 if n == 0 else 118.0 + 58.0 * (i - 1)
		var br := Rect2(o + Vector2(bx, 218) * u, Vector2(bw, 27) * u)
		var on := pick == n or (n == 0 and pick >= auto)
		hw.split9(CT + ("Button_DF_Click" if on else "Button_DF"), br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, bx + bw * 0.5, 224, "Auto (%dx)" % auto if n == 0 else "%dx" % n, CAPTION)
		_hit(br, "ui_scale", {"n": n})
	hw.label(o, 20, 252, "Smaller windows for big screens (DeX, TV)." if auto > 1
		else "Already the smallest size on this screen.", GREY)
	hw.label(o, 20, 274, "View distance", TEXT)
	_pick(o, 20, 292, 64, "view_mul", VIEWS)


func _draw_audio(o: Vector2) -> void:
	for i in SLIDERS.size():
		var y := 74.0 + 36.0 * i
		var key := str(SLIDERS[i][0])
		var v := float(value.call(key))
		hw.label(o, 20, y - 2, str(SLIDERS[i][1]), TEXT)
		_slider(o, y, key, v, "%d%%" % roundi(v * 100.0))


func _slider(o: Vector2, y: float, key: String, v: float, text: String) -> void:
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var tr := Rect2(o + Vector2(TRACK.position.x, y) * u, Vector2(TRACK.size.x, TRACK.size.y) * u)
	ci.draw_rect(tr, Color(0, 0, 0, 0.6))
	ci.draw_rect(Rect2(tr.position, Vector2(tr.size.x * v, tr.size.y)), GOLD)
	ci.draw_rect(tr, Color8(90, 84, 70), false, 1.0)
	# The thumb: the desktop's horizontal slider pieces.
	var tx := tr.position.x + tr.size.x * v
	var thumb := Rect2(Vector2(tx - 8.0 * u, tr.get_center().y - 8.0 * u), Vector2(16, 16) * u)
	var tl := UI.tex("l2ui_ch3/HorizontalSliderBarLeft")
	var tc := UI.tex("l2ui_ch3/HorizontalSliderBarRight")
	if tl != null and tc != null:
		ci.draw_texture_rect(tl, Rect2(thumb.position, Vector2(8, 16) * u), false)
		ci.draw_texture_rect(tc, Rect2(thumb.position + Vector2(8, 0) * u, Vector2(8, 16) * u), false)
	else:
		ci.draw_rect(thumb, CAPTION)
	hw.label_r(o, W - 14, y - 2, text, GREY)
	_hit(tr.grow(10.0 * u), "slider", {"key": key})


func _draw_game(o: Vector2) -> void:
	for i in CHECKS.size():
		_check(o, 70 + 32 * i, str(CHECKS[i][0]), str(CHECKS[i][1]))


func _small_button(o: Vector2, x: float, y: float, w: float, text: String, id: String, extra := {}) -> void:
	var u: float = hw.u
	var br := Rect2(o + Vector2(x, y) * u, Vector2(w, 21) * u)
	hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, x + w * 0.5, y + 3, text, CAPTION)
	_hit(br.grow(3.0 * u), id, extra)


func _draw_controller(o: Vector2) -> void:
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var pads := Input.get_connected_joypads()
	hw.label(o, 20, 70, "Camera (right stick)", CAPTION)
	hw.label_r(o, W - 14, 70, "Not connected" if pads.is_empty() else "Connected", GREY)
	_check(o, 94, "pad_invert", "Invert up / down")
	hw.label(o, 20, PAD_SENS_Y - 2, "Sensitivity", TEXT)
	var sv := float(value.call("pad_sens"))
	_slider(o, PAD_SENS_Y, "pad_sens", sv, "x%.1f" % pad_sens_mul(sv))
	hw.label(o, 20, 148, "Buttons (tap a name to set it)", CAPTION)
	_small_button(o, W - 86, 145, 70, "Default", "pad_default")
	var rows := int(value.call("pad_rows"))
	for i in PAD_NAMES.size():
		var col := i / 6
		var x := 16.0 + PAD_COL_W * col
		var y := PAD_ROW_Y + PAD_ROW_H * (i % 6)
		if bool(value.call("pad_down:%d" % i)):
			ci.draw_rect(Rect2(o + Vector2(x - 4, y - 3) * u, Vector2(PAD_COL_W - 8, PAD_ROW_H - 2) * u), Color(0.69, 0.57, 0.36, 0.35))
		if pad_listen == i:
			hw.label(o, x, y + 2, "Press", GOLD)
		else:
			hw.label(o, x, y + 2, str(PAD_NAMES[i]), TEXT)
		_hit(Rect2(o + Vector2(x - 4, y - 3) * u, Vector2(48, PAD_ROW_H - 2) * u), "pad_learn", {"i": i})
		_small_button(o, x + 50, y - 1, 24, "<", "pad_step", {"i": i, "d": -1})
		hw.label_c(o, x + 50 + 24 + 25, y + 2, pad_slot_text(int(value.call("pad_btn:%d" % i)), rows), CAPTION)
		_small_button(o, x + 50 + 74, y - 1, 24, ">", "pad_step", {"i": i, "d": 1})


## A key press while the Keys tab waits for one: {} (not waiting) or the
## binding to save ({"set": "key:<slot>", "value": physical keycode, 0 = cleared};
## {"set": ""} = cancelled with Esc).
func key_event(code: int) -> Dictionary:
	if not open or tab != 4 or key_listen < 0:
		return {}
	var slot := key_listen
	key_listen = -1
	if code == KEY_ESCAPE:
		return {"set": ""}
	if code == KEY_BACKSPACE or code == KEY_DELETE:
		return {"set": "key:%d" % slot, "value": 0}
	return {"set": "key:%d" % slot, "value": code}


static func key_text(code: int) -> String:
	if code <= 0:
		return "-"
	var t := OS.get_keycode_string(code)
	return t if t != "" else "Key %d" % code


func _draw_keys(o: Vector2) -> void:
	var u: float = hw.u
	var rows := maxi(1, int(value.call("pad_rows")))
	if key_row >= rows:
		key_row = 0
	hw.label(o, 20, 70, "Keyboard -> shortcut slots", CAPTION)
	if rows > 1:
		_small_button(o, W - 120, 67, 24, "<", "key_row", {"d": -1})
		hw.label_c(o, W - 66, 70, "Row %d" % (key_row + 1), CAPTION)
		_small_button(o, W - 36, 67, 24, ">", "key_row", {"d": 1})
	for i in 12:
		var col := i / 6
		var x := 16.0 + KEY_COL_W * col
		var y := KEY_ROW_Y + KEY_ROW_H * (i % 6)
		var slot := key_row * 12 + i
		hw.label(o, x, y + 3, "Slot %d" % (i + 1), TEXT)
		var br := Rect2(o + Vector2(x + 58, y) * u, Vector2(104, 22) * u)
		var waiting := key_listen == slot
		hw.split9(CT + ("Button_DF_Click" if waiting else "Button_DF"), br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, x + 58 + 52, y + 4, "Press a key" if waiting else key_text(int(value.call("key:%d" % slot))),
			GOLD if waiting else CAPTION)
		_hit(br.grow(3.0 * u), "key_pick", {"slot": slot})
	hw.label(o, 20, 264, "Tap a slot, then press a key.", GREY)
	hw.label(o, 20, 280, "Backspace clears it, Esc cancels.", GREY)
	_small_button(o, W - 168, 298, 70, "Clear all", "key_clear")
	_small_button(o, W - 90, 298, 74, "Default", "key_default")
