extends "res://ui/rwnd.gd"
##
## Auto Play (the desktop's Ultralight view 90, docs_ul_autoplay_inventory_spec.md
## part A): hunting on/off, auto attack, range, location lock, auto skills /
## buffs, auto potions, auto crystallize and Offline Play, in the retail look.
##
## Server: every command is `_bbsautoplay;<action>[;args]` (AutoPlayBoard.java);
## replies are `l2autoplay({...})` evals into view 90: "state", "classes",
## "list" chunks (skills / potions), "upd" (one row toggled). `start` answers
## with OP 8 = 1 + L2CR_CLOSE_AUTOPLAY and no state; the farming flag follows
## OP 8 (the window id field carries 1 / 0, so ids 0 and 1 are claimed here).
## Offline Play: `offline` -> the server's own ConfirmDlg 1987 (main.gd's
## generic confirm answers it) -> LeaveWorld.
##
## Also claims the Live Stream window (200: config / auto-start evals pushed
## after every login) and its tokens, which the phone silently ignores.

const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const WID := 90
const STREAM_WID := 200
const TOP := 64.0              # the scrolling body, window pixels
const BOTTOM_BAR := 46.0
const INTERVALS := [10, 30, 60, 120, 300, 600, 1800, 3600]
const OFFLINE_HINT := "Keeps hunting for up to 36 hours after you close the game. You will be disconnected."
const CRYSTAL_HELP := "Weapons, shields, armor pieces and jewelry are crystallized; cloaks, sealed cloaks and plain belts only with Accessories on. Augmented items are never auto-crystallized. Also always kept: equipped items, enchanted items (+1 or higher), custom tier gear, epic boss jewels and cloaks, upgraded belts, talismans, hair accessories, and hero, shadow or time-limited items."
## Spinner commands: [state key, min, max, step].
const SPIN := {
	"lockrange": ["lockRange", 100, 2000, 100],
	"pothp": ["potHp", 1, 99, 5],
	"potmp": ["potMp", 1, 99, 5],
	"potcp": ["potCp", 1, 99, 5],
	"potvit": ["potVit", 1, 99, 5],
	"crystalint": ["crystalInt", 10, 3600, 0],
}
const POT_TAGS := [[1, "HP", Color8(230, 90, 80)], [2, "MP", Color8(90, 140, 240)],
	[4, "CP", Color8(230, 200, 90)], [8, "Vit", Color8(130, 220, 120)]]

var state = null               # the last "state" Dictionary, null = asked
var playing := false           # Auto Play running (OP 8 / state)
var _state_ms := 0             # when the last state arrived (the session countdown runs from it)
var _refreshed_ms := -1        # the state a 0:00 refresh was already asked for
var unavailable := false       # no answer to `open` after the retries
var skills = null              # Array of rows, null = never asked
var skills_done := false
var potions = null
var potions_done := false
var classes: Array = []        # [{id, name}]
var cls_sel := -3              # Skills tab filter: class id, -3 All, -1 Other
var _req := 0                  # generation of the open request (retries)
var _pend := {}                # spinner cmd -> value not confirmed yet
var _pend_seq := {}            # spinner cmd -> debounce generation
var _starting := false
## The small window first (as the browser client): Start, Stop and a button for the whole one; closing
## the whole one goes back to it.
var mini := false
## "Auto camera align" (Play tab): while hunting the camera turns to the character's back
## (main.gd _auto_cam). This device's choice, not the server's: user://settings.cfg.
var cam_align := true
const SETTINGS_PATH := "user://settings.cfg"
const FULL := Vector2(330, 420)
const SMALL := Vector2(250, 76)
var _test_started := false


func _init() -> void:
	key = "autoplay"
	title = "Auto Play"
	menu_label = "Auto Play"
	W = 330.0
	H = 420.0
	ul_ids = [WID, 0, 1]
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) == OK:
		cam_align = bool(cfg.get_value("autoplay", "cam_align", true))


# ------------------------------------------------------------- server side

func on_ul(ev: Dictionary) -> void:
	var wid := int(ev.get("id", -1))
	var op := int(ev.get("op", 0))
	if op == 8:
		set_playing(wid == 1)
		return
	if wid != WID:
		return
	if op == 6:
		close()
		return
	super.on_ul(ev)


func on_call(name: String, arg: Variant) -> void:
	if name != "l2autoplay" or not (arg is Dictionary):
		return
	var d: Dictionary = arg
	match str(d.get("part", "")):
		"state":
			state = d
			_state_ms = Time.get_ticks_msec()
			unavailable = false
			set_playing(bool(d.get("playing", false)))
			# A spinner value the server answered: its own number again.
			for c in _pend.keys():
				if not _pend_seq.has(c):
					_pend.erase(c)
		"classes":
			classes = d.get("rows", [])
		"list":
			var which := str(d.get("list", ""))
			var rows: Array = d.get("rows", [])
			if which == "skills":
				if bool(d.get("reset", false)) or skills == null:
					skills = []
				skills.append_array(rows)
				if bool(d.get("done", false)):
					skills_done = true
			elif which == "potions":
				if bool(d.get("reset", false)) or potions == null:
					potions = []
				potions.append_array(rows)
				if bool(d.get("done", false)):
					potions_done = true
		"upd":
			var list = skills if str(d.get("list", "")) == "skills" else potions
			if list is Array:
				for r in list:
					if int(r.get("id", 0)) == int(d.get("id", 0)):
						r["on"] = bool(d.get("on", false))


## OP 8: the reliable "hunting" flag (start 1, stop / teleport / logout 0).
func set_playing(on: bool) -> void:
	playing = on
	_starting = false
	menu_label = "Auto Play (ON)" if on else "Auto Play"
	if state is Dictionary:
		state["playing"] = on
		if not on:
			state["canOffline"] = false


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_AUTOPLAY":
			# .play / the FARM shortcut: the desktop toggles the window.
			if open:
				_set_mini(false)
				close()
			else:
				open_from_menu()
				_raise()
			return true
		"L2CR_CLOSE_AUTOPLAY":
			# Sent after a successful start (no state follows): back to the small window.
			set_playing(true)
			if open and not mini:
				close()
			return true
	return false


func show_window() -> void:
	open = true
	state = null
	unavailable = false
	skills = null
	skills_done = false
	potions = null
	potions_done = false
	classes = []
	cls_sel = -3
	_pend = {}
	_pend_seq = {}
	scroll = 0.0
	_req += 1
	_ask_state(_req, 0)
	_maybe_test()


## `open` until the state comes (the server may not have the player yet
## right after EnterWorld), every second, ~10 tries.
func _ask_state(gen: int, n: int) -> void:
	if gen != _req or not open or state != null:
		return
	if n >= 10:
		unavailable = true
		return
	send("_bbsautoplay;open")
	_later(1.0, func() -> void: _ask_state(gen, n + 1))


func close() -> void:
	# the whole window goes back to the small one
	if open and not mini:
		_set_mini(true)
		return
	super.close()
	_set_mini(false)
	_req += 1


func open_from_menu() -> void:
	show_window()
	_set_mini(true)


func _set_mini(m: bool) -> void:
	mini = m
	W = SMALL.x if m else FULL.x
	H = SMALL.y if m else FULL.y
	pos = Vector2(-1, -1)
	scroll = 0.0


func rect(screen: Vector2) -> Rect2:
	# the small one: at the top, in the middle
	if mini and pos.x < 0.0:
		pos = Vector2(floorf((screen.x - W * hw.u) * 0.5), floorf(112.0 * hw.u))
	return super.rect(screen)


func _raise() -> void:
	if world != null and world.get("_plates") != null and world._plates != null:
		world._plates.raise("rw:" + key)


func _later(sec: float, f: Callable) -> void:
	if world != null and world.is_inside_tree():
		world.get_tree().create_timer(sec).timeout.connect(f)


# ------------------------------------------------------------------- tabs

## The tabs this state offers (Potions / Skills only when enabled, Crystal
## when grades came).
func _tab_list() -> Array:
	var out := ["play"]
	if state is Dictionary:
		if bool(state.get("enableSkill", true)):
			out.append("skills")
		if bool(state.get("enablePotion", true)):
			out.append("potions")
		if (state.get("crystalGrades", []) as Array).size() > 0:
			out.append("crystal")
	return out


func _tab_name(t: String) -> String:
	return {"play": "Play", "skills": "Skills", "potions": "Potions", "crystal": "Crystallize"}.get(t, t)


func scroll_area() -> Rect2:
	return Rect2(10, TOP, W - 20, H - TOP - BOTTOM_BAR - 4)


# ------------------------------------------------------------------- taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"cmd":
			send("_bbsautoplay;" + str(a["cmd"]))
		"spin":
			_spin_tap(str(a["cmd"]), int(a["d"]))
		"start":
			if not _starting:
				_starting = true
				send("_bbsautoplay;start")
				# No OP 8 within 4 s: let the button work again.
				_later(4.0, func() -> void: _starting = false)
		"stop":
			send("_bbsautoplay;stop")
		"offline":
			# The server answers with its own ConfirmDlg (1987).
			send("_bbsautoplay;offline")
		"skill":
			var sid := int(a["sid"])
			for r in (skills if skills is Array else []):
				if int(r.get("id", 0)) == sid:
					r["on"] = not bool(r.get("on", false))
			send("_bbsautoplay;skill;%d" % sid)
		"potion":
			var iid := int(a["iid"])
			for r in (potions if potions is Array else []):
				if int(r.get("id", 0)) == iid:
					r["on"] = not bool(r.get("on", false))
			send("_bbsautoplay;potion;%d" % iid)
		"cls_step":
			var opts := _cls_options()
			var oi := 0
			for k in opts.size():
				if int(opts[k][0]) == cls_sel:
					oi = k
			cls_sel = int(opts[posmod(oi + int(a["d"]), opts.size())][0])
			scroll = 0.0
		"grade":
			send("_bbsautoplay;crystalgrade;%d" % int(a["gid"]))
		"retry":
			show_window()
		"full":
			_set_mini(false)
		"camalign":
			cam_align = not cam_align
			var cfg := ConfigFile.new()
			cfg.load(SETTINGS_PATH)
			cfg.set_value("autoplay", "cam_align", cam_align)
			cfg.save(SETTINGS_PATH)
	return {}


func _spin_value(cmd: String) -> int:
	if _pend.has(cmd):
		return int(_pend[cmd])
	var k: String = SPIN[cmd][0]
	return int(state.get(k, 0)) if state is Dictionary else 0


## -/+ on a number: shown at once, sent 600 ms after the last tap.
func _spin_tap(cmd: String, d: int) -> void:
	if not SPIN.has(cmd) or not (state is Dictionary):
		return
	var spec: Array = SPIN[cmd]
	var v := _spin_value(cmd)
	if cmd == "crystalint":
		var lo := int(state.get("crystalMin", 10))
		var hi := int(state.get("crystalMax", 3600))
		var i := 0
		while i < INTERVALS.size() and INTERVALS[i] < v:
			i += 1
		if d > 0:
			i = i + 1 if i < INTERVALS.size() and INTERVALS[i] == v else i
		else:
			i -= 1
		v = clampi(int(INTERVALS[clampi(i, 0, INTERVALS.size() - 1)]), lo, hi)
	else:
		var step: int = spec[3]
		v = clampi(v + d * step, int(spec[1]), int(spec[2]))
	_pend[cmd] = v
	var seq := int(_pend_seq.get(cmd, 0)) + 1
	_pend_seq[cmd] = seq
	_later(0.6, func() -> void:
		if int(_pend_seq.get(cmd, -1)) != seq:
			return
		_pend_seq.erase(cmd)
		if _pend.has(cmd):
			send("_bbsautoplay;%s;%d" % [cmd, int(_pend[cmd])]))


# ------------------------------------------------------------------- draw

func draw_body(_o2: Vector2) -> void:
	if mini:
		_draw_mini()
		return
	var tl := _tab_list()
	tab = clampi(tab, 0, tl.size() - 1)
	var names: Array = []
	for t in tl:
		names.append(_tab_name(t))
	tabs(10, 36, names, minf(78.0, (W - 20.0) / tl.size()))
	tab_page(8, 58, W - 16, H - 58 - BOTTOM_BAR)
	_bottom_bar()
	if state == null:
		if unavailable:
			label_c(W * 0.5, 120, "Auto Play is not available.", GREY)
			button(W * 0.5 - 50, 146, 100, 24, "Retry", "retry")
		else:
			label_c(W * 0.5, 120, "Loading...", GREY)
		scroll_max = 0.0
		return
	var y0 := TOP + 2.0
	var y := y0 - scroll
	match str(tl[tab]):
		"play":
			y = _draw_play(y)
		"skills":
			y = _draw_skills(y)
		"potions":
			y = _draw_potions(y)
		"crystal":
			y = _draw_crystal(y)
	var view_h := H - TOP - BOTTOM_BAR - 4.0
	scroll_max = maxf(y + scroll - y0 - view_h + 6.0, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	_scrollbar(view_h)


func _y1() -> float:
	return H - BOTTOM_BAR - 4.0


func _vis(y: float, h: float) -> bool:
	return y >= TOP - 0.5 and y + h <= _y1() + 0.5


func _scrollbar(view_h: float) -> void:
	if scroll_max <= 0.0:
		return
	var content := view_h + scroll_max
	var th := maxf(view_h * view_h / content, 16.0)
	var ty := TOP + (view_h - th) * scroll / scroll_max
	hw.ci.draw_rect(at(W - 15, TOP, 3, view_h), Color(1, 1, 1, 0.08))
	hw.ci.draw_rect(at(W - 15, ty, 3, th), Color8(176, 146, 92, 216))


func _bottom_bar() -> void:
	var y := H - BOTTOM_BAR + 8.0
	var status := "Hunting" if playing else "Stopped"
	label(16, y + 6, "Status:", GREY)
	label(16 + text_w("Status: "), y + 6, status, GREEN if playing else DIM)
	# Grind session countdown (main sends no sessionLeft).
	if playing and state is Dictionary and int(state.get("sessionLeft", -1)) >= 0:
		var raw := int(state["sessionLeft"]) - (Time.get_ticks_msec() - _state_ms) / 1000
		var left := maxi(0, raw)
		# At 0:00 the server has ended the session: ask once for the new state (Start button back).
		if raw <= -2 and _refreshed_ms != _state_ms:
			_refreshed_ms = _state_ms
			send("_bbsautoplay;open")
		label(16 + text_w("Status: " + status + "   "), y + 6, "%d:%02d left" % [left / 60, left % 60], YELLOW)
	if playing:
		button(W - 112, y, 96, 26, "Stop", "stop")
	else:
		button(W - 112, y, 96, 26, "Starting..." if _starting else "Start", "start",
			state != null and not _starting)


## The small window: what it is doing, Start, Stop, and the whole window.
func _draw_mini() -> void:
	var status := "Hunting" if playing else "Stopped"
	if playing and state is Dictionary and int(state.get("sessionLeft", -1)) >= 0:
		var raw := int(state["sessionLeft"]) - (Time.get_ticks_msec() - _state_ms) / 1000
		var left := maxi(0, raw)
		if raw <= -2 and _refreshed_ms != _state_ms:
			_refreshed_ms = _state_ms
			send("_bbsautoplay;open")
		status = "%d:%02d" % [left / 60, left % 60]
	label(12, 46, status, GREEN if playing else DIM)
	button(62, 40, 56, 26, "Starting..." if _starting else "Start", "start", state != null and not _starting and not playing)
	button(122, 40, 56, 26, "Stop", "stop", playing)
	button(182, 40, 56, 26, "More", "full")


func _section(y: float, text: String) -> float:
	if _vis(y, 18):
		label(16, y + 2, text, YELLOW)
		hw.ci.draw_rect(at(16, y + 17, W - 40, 1), Color8(90, 80, 60))
	return y + 24.0


func _check(y: float, on: bool, text: String, cmd: String, note := "") -> float:
	if _vis(y, 18):
		checkbox(22, y + 2, on, text, "cmd", {"cmd": cmd})
		if note != "":
			label_r(W - 24, y + 2, note, DIM)
	return y + 22.0


## "- value +" (retail small buttons, a text box between).
func _spinner(y: float, text: String, cmd: String, shown: String) -> float:
	if _vis(y, 22):
		label(22, y + 4, text)
		var x := W - 152.0
		button(x, y, 28, 22, "-", "spin", true, {"cmd": cmd, "d": -1})
		hw.split9(CT + "GroupBox_DF_Text", at(x + 32, y, 64, 22), [2, 6, 8], [2, 6, 8])
		label_c(x + 64, y + 4, shown, YELLOW if _pend.has(cmd) else TEXT)
		button(x + 100, y, 28, 22, "+", "spin", true, {"cmd": cmd, "d": 1})
	return y + 27.0


func _hint(y: float, text: String, colour := DIM, width := 0.0) -> float:
	for line in self.wrap(text, width if width > 0.0 else W - 50.0):
		if _vis(y, 15):
			label(22, y, line, colour)
		y += 15.0
	return y


func _draw_play(y: float) -> float:
	var s: Dictionary = state
	if str(s.get("msg", "")) != "":
		y = _hint(y, str(s["msg"]), RED) + 4.0
	# Grind only (main sends no sessionMin): short sessions, started by hand.
	var smin := int(s.get("sessionMin", 0))
	if smin > 0:
		var pmin := int(s.get("sessionMinPremium", smin))
		var prem := bool(s.get("premium", false))
		var extra := " (Premium)" if prem else " (%d with Premium)" % pmin
		y = _hint(y, "Each session lasts %d minutes%s. Press Start again when it ends." % [pmin if prem else smin, extra], GOLD) + 4.0
	y = _section(y, "Combat")
	y = _check(y, bool(s.get("attack", true)), "Auto Attack", "attack")
	y = _check(y, bool(s.get("longRange", true)), "Long Range", "range",
		"%s range" % ("long" if bool(s.get("longRange", true)) else "short"))
	y = _check(y, bool(s.get("raids", false)), "Raid Bosses", "raids",
		"raid + grand bosses" if bool(s.get("raids", false)) else "")
	y += 4.0
	y = _section(y, "Location")
	y = _check(y, bool(s.get("lock", false)), "Lock Location", "lock",
		"anchored here" if bool(s.get("lock", false)) else "")
	y = _spinner(y, "Lock Radius", "lockrange", str(_spin_value("lockrange")))
	y = _hint(y, "Hunt only within this radius of where you locked.", DIM)
	y += 6.0
	y = _section(y, "Camera")
	if _vis(y, 18):
		checkbox(22, y + 2, cam_align, "Auto camera align", "camalign")
	y += 22.0
	y = _hint(y, "While hunting, the camera slowly turns to show your character from behind. Moving the camera yourself pauses it for a few seconds.", DIM)
	y += 6.0
	if smin > 0:
		return y
	y = _section(y, "Offline Play")
	if bool(s.get("canOffline", false)):
		y = _hint(y, OFFLINE_HINT, GREY)
		if _vis(y + 4, 26):
			button(W * 0.5 - 75, y + 4, 150, 26, "Enter Offline Play", "offline")
		y += 34.0
	else:
		y = _hint(y, "Start Auto Play first: Offline Play keeps it hunting after you leave the game.", DIM)
	return y


func _draw_skills(y: float) -> float:
	if skills == null:
		skills = []
		skills_done = false
		send("_bbsautoplay;tab;skills")
	if not skills_done:
		if _vis(y + 30, 15):
			label_c(W * 0.5, y + 30, "Loading...", GREY)
		return y + 60.0
	if (skills as Array).is_empty():
		if _vis(y + 30, 15):
			label_c(W * 0.5, y + 30, "No usable skills.", GREY)
		return y + 60.0
	# The class filter: All, every class tree the server listed, Other.
	# (Crossover characters reach dozens of classes: a stepper, not chips.)
	var opts := _cls_options()
	var oi := 0
	for k in opts.size():
		if int(opts[k][0]) == cls_sel:
			oi = k
	cls_sel = int(opts[oi][0])
	# No class trees from the server (Grind: not Multiskill) = every skill, no class picker.
	if classes.is_empty():
		cls_sel = -3
	var list: Array = []
	for r in skills:
		var cls: Array = r.get("cls", [])
		if cls_sel == -3 or (cls_sel == -1 and cls.is_empty()) or cls.has(float(cls_sel)) or cls.has(cls_sel):
			list.append(r)
	if not classes.is_empty():
		if _vis(y, 22):
			button(16, y, 28, 22, "<", "cls_step", true, {"d": -1})
			hw.split9(CT + "GroupBox_DF_Text", at(48, y, W - 112, 22), [2, 6, 8], [2, 6, 8])
			label_c(48 + (W - 112) * 0.5, y + 4, fit("%s (%d)" % [opts[oi][1], list.size()], W - 120), YELLOW)
			button(W - 60, y, 28, 22, ">", "cls_step", true, {"d": 1})
		y += 28.0
	var on_n := 0
	for r in skills:
		if bool(r.get("on", false)):
			on_n += 1
	if _vis(y, 15):
		label(16, y, "Tap a skill to use it automatically.", DIM)
		label_r(W - 24, y, "%d on" % on_n, GOLD)
	y += 18.0
	var cw2 := floorf((W - 40.0) / 2.0)
	for i in list.size():
		var r: Dictionary = list[i]
		var cx := 16.0 + (i % 2) * (cw2 + 4.0)
		var ry := y + floorf(i / 2.0) * 38.0
		if _vis(ry, 36):
			_skill_tile(cx, ry, cw2, r)
	return y + ceilf(list.size() / 2.0) * 38.0


## [[id, name]]: -3 All, the classes, -1 Other (skills of no class tree).
func _cls_options() -> Array:
	var opts: Array = [[-3, "All skills"]]
	for c in classes:
		opts.append([int(c.get("id", 0)), str(c.get("name", "?"))])
	for r in (skills if skills is Array else []):
		if (r.get("cls", []) as Array).is_empty():
			opts.append([-1, "Other"])
			break
	return opts


func _skill_tile(x: float, y: float, w: float, r: Dictionary) -> void:
	var on := bool(r.get("on", false))
	if on:
		highlight(x, y, w, 36)
	else:
		hw.split9(CT + "GroupBox_DF", at(x, y, w, 36), [2, 6, 8], [2, 6, 8])
	var t := ShortcutWnd.icon_tex(str(r.get("icon", "")))
	if t != null:
		hw.ci.draw_texture_rect(t, at(x + 2, y + 2, 32, 32), false, Color.WHITE if on else Color(0.75, 0.75, 0.75))
	else:
		hw.ci.draw_rect(at(x + 2, y + 2, 32, 32), Color(0.2, 0.2, 0.2))
	label(x + 38, y + 3, fit(str(r.get("name", "?")), w - 58), TEXT if on else GREY)
	var attack := str(r.get("kind", "")) == "skill"
	label(x + 38, y + 18, "%s  Lv %d" % ["Attack" if attack else "Buff", int(r.get("lvl", 1))],
		Color8(230, 140, 110) if attack else Color8(140, 190, 240))
	var cb := UI.tex("L2UI/CheckBox" + ("_checked" if on else ""))
	if cb != null:
		hw.ci.draw_texture_rect_region(cb, at(x + w - 16, y + 12, 12, 12), Rect2(0, 0, 12, 12))
	_hit(at(x, y, w, 36), "skill", {"sid": int(r.get("id", 0))})


func _draw_potions(y: float) -> float:
	y = _section(y, "Use when below")
	for row in [["HP", "pothp"], ["MP", "potmp"], ["CP", "potcp"], ["Vitality", "potvit"]]:
		y = _spinner(y, str(row[0]), str(row[1]), "%d%%" % _spin_value(str(row[1])))
	y += 4.0
	y = _section(y, "Potions")
	if potions == null:
		potions = []
		potions_done = false
		send("_bbsautoplay;tab;potions")
	if not potions_done:
		if _vis(y + 10, 15):
			label_c(W * 0.5, y + 10, "Loading...", GREY)
		return y + 40.0
	if (potions as Array).is_empty():
		y = _hint(y + 6, "No usable potions in your inventory.", GREY)
		return y
	for r in potions:
		if _vis(y, 36):
			_potion_row(16, y, W - 40, r)
		y += 38.0
	return y


func _potion_row(x: float, y: float, w: float, r: Dictionary) -> void:
	var on := bool(r.get("on", false))
	if on:
		highlight(x, y, w, 36)
	else:
		hw.split9(CT + "GroupBox_DF", at(x, y, w, 36), [2, 6, 8], [2, 6, 8])
	var t := ShortcutWnd.icon_tex(str(r.get("icon", "")))
	if t != null:
		hw.ci.draw_texture_rect(t, at(x + 2, y + 2, 32, 32), false)
	else:
		item_icon(int(r.get("id", 0)), x + 2, y + 2)
	label(x + 38, y + 3, fit(str(r.get("name", "?")), w - 60), TEXT if on else GREY)
	var cnt := int(r.get("cnt", 0))
	label(x + 38, y + 18, "x%d" % cnt, GOLD if cnt > 0 else RED)
	var tx := x + 38 + text_w("x%d" % cnt) + 10.0
	var cats := int(r.get("cats", 0))
	for tag in POT_TAGS:
		if cats & int(tag[0]):
			label(tx, y + 18, str(tag[1]), tag[2])
			tx += text_w(str(tag[1])) + 6.0
	var cb := UI.tex("L2UI/CheckBox" + ("_checked" if on else ""))
	if cb != null:
		hw.ci.draw_texture_rect_region(cb, at(x + w - 18, y + 12, 12, 12), Rect2(0, 0, 12, 12))
	_hit(at(x, y, w, 36), "potion", {"iid": int(r.get("id", 0))})


func _interval_text(sec: int) -> String:
	if sec >= 60 and sec % 60 == 0:
		return "%d min" % (sec / 60)
	return "%d s" % sec


func _draw_crystal(y: float) -> float:
	var s: Dictionary = state
	var skill := int(s.get("crystalSkill", 0))
	y = _section(y, "Auto Crystallize")
	y = _check(y, bool(s.get("crystal", false)), "Crystallize drops automatically", "crystal")
	y = _spinner(y, "Every", "crystalint", _interval_text(_spin_value("crystalint")))
	if s.has("crystalAcc"):
		y = _check(y, bool(s.get("crystalAcc", false)), "Also cloaks, sealed cloaks and belts", "crystalacc")
	y += 4.0
	y = _section(y, "Grades")
	if skill == 0:
		y = _hint(y, "Requires the Crystallize skill.", RED)
	var grades: Array = s.get("crystalGrades", [])
	var gw := floorf((W - 40.0 - 3.0 * 3.0) / 4.0)
	for i in grades.size():
		var g: Dictionary = grades[i]
		var gx := 16.0 + (i % 4) * (gw + 3.0)
		var gy := y + floorf(i / 4.0) * 28.0
		if not _vis(gy, 24):
			continue
		var on := bool(g.get("on", false))
		var locked := skill < int(g.get("need", 1)) and not on
		var r := at(gx, gy, gw, 24)
		var art := "Button_DF_Disable" if locked else ("Button_DF_Down" if on else "Button_DF")
		hw.split9(CT + art, r, [4, 24, 28], [5, 21, 26])
		var cb := UI.tex("L2UI/CheckBox" + ("_checked" if on else ("_unable" if locked else "")))
		if cb != null:
			hw.ci.draw_texture_rect_region(cb, at(gx + 6, gy + 6, 12, 12), Rect2(0, 0, 12, 12))
		label(gx + 22, gy + 5, str(g.get("name", "?")), OFF if locked else (YELLOW if on else CAPTION))
		if not locked:
			_hit(r, "grade", {"gid": int(g.get("id", 0))})
	y += ceilf(grades.size() / 4.0) * 28.0 + 6.0
	y = _hint(y, CRYSTAL_HELP, DIM)
	return y


# ------------------------------------------------------------------- test

## --ap-test=<dir>: open -> each tab (screenshots) -> start -> hunt 30 s ->
## reopen -> Offline Play's confirm shown and answered No -> stop.
func _maybe_test() -> void:
	if _test_started:
		return
	var dir := ""
	for a in OS.get_cmdline_user_args():
		if str(a).begins_with("--ap-test="):
			dir = str(a).substr(10)
	if dir == "" or world == null:
		return
	_test_started = true
	_run_test(dir)


func _wait(sec: float) -> void:
	await world.get_tree().create_timer(sec).timeout


func _shot(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = world.get_viewport().get_texture().get_image()
	img.save_png(path)
	print("[ap-test] shot %s playing=%s" % [path, playing])


func _tap(id: String, extra := {}) -> void:
	var a := {"kind": "rw", "w": key, "id": id}
	a.merge(extra)
	world._rw_tap(a)


func _run_test(dir: String) -> void:
	await _wait(3.0)
	await _shot(dir + "/ap_play.png")
	var tl := _tab_list()
	if tl.has("skills"):
		_tap("tab", {"i": tl.find("skills")})
		await _wait(3.0)
		print("[ap-test] skills=%d classes=%d" % [(skills as Array).size() if skills is Array else -1, classes.size()])
		# Turn the first attack skill on (the upd answer confirms it).
		var first := -1
		for r in (skills if skills is Array else []):
			if not bool(r.get("on", false)):
				first = int(r["id"])
				break
		if first > 0:
			_tap("skill", {"sid": first})
		await _wait(1.5)
		await _shot(dir + "/ap_skills.png")
		if first > 0:
			_tap("skill", {"sid": first})
			await _wait(1.0)
	if tl.has("potions"):
		_tap("tab", {"i": tl.find("potions")})
		await _wait(2.5)
		_tap("spin", {"cmd": "pothp", "d": 1})
		await _wait(2.0)
		await _shot(dir + "/ap_potions.png")
	if tl.has("crystal"):
		_tap("tab", {"i": tl.find("crystal")})
		await _wait(1.5)
		await _shot(dir + "/ap_crystal.png")
	_tap("tab", {"i": 0})
	await _wait(1.0)
	if state is Dictionary and not bool(state.get("attack", true)):
		_tap("cmd", {"cmd": "attack"})
		await _wait(1.5)
	_tap("start")
	await _wait(30.0)
	await _shot(dir + "/ap_fight.png")
	if not open:
		show_window()
		_raise()
	await _wait(3.0)
	await _shot(dir + "/ap_farming.png")
	if state is Dictionary and bool(state.get("canOffline", false)):
		_tap("offline")
		await _wait(2.5)
		await _shot(dir + "/ap_offline_confirm.png")
		var q: Dictionary = world._plates.confirm.answer(false)
		print("[ap-test] offline confirm answered No: %s" % [q])
		world._confirm_answer(q)
		await _wait(1.5)
	_tap("stop")
	await _wait(3.0)
	await _shot(dir + "/ap_stopped.png")
	print("[ap-test] done playing=%s" % playing)
