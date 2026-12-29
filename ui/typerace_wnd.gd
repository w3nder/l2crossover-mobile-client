extends "res://ui/rwnd.gd"
##
## Type Race (desktop TypeRaceWnd, Ultralight view 30, TypeRaceBoard.java):
## type a server passage as fast as possible against the ghosts of the
## passage record and your own best. NPC-only (Lettera 1003300, which sends
## L2CR_OPEN_TYPERACE).
##
## The race engine is TypeRace.jsx's: the phone keyboard (main.gd's hidden
## LineEdit, re-aimed at this window) feeds set_field() on every change; a
## word is committed when the field equals "word " and the field is cleared;
## a wrong character blocks progress and counts one error. Progress is
## sampled once a second (the ghost curve the server stores) and finish is
## sent the moment the last word is right - the server times the run itself.
##
## Server: l2race({view: home|race|result, ...}). We send _bbstyperace;open,
## start;2 (protocol 2: the passage comes encoded as enc + k), p;<ms>;<chars>
## once a second while racing, finish;<keys>;<errors>;<curve>;<ms between
## reached chars>;<typed text, URI-encoded>, abort. The server checks the
## times against its own clock (TypeRaceBoard.checkTiming).
##
## Test flag: --typerace-test=open (with --open-rw=typerace), =race (also
## starts a race), =auto (starts and types the passage itself).

const Kit := preload("res://ui/games/kit.gd")

const TIERS := [["Beginner", 0, "none"], ["Average", 30, "+2%"], ["Good", 45, "+4%"],
	["Very Good", 55, "+10%"], ["Fast", 70, "+15%"], ["Very Fast", 90, "+20%"],
	["Elite", 110, "+30%"], ["Exceptional", 140, "+40%"]]
const ME_C := Color8(241, 210, 120)
const REC_C := Color8(240, 100, 90)
const GHOST_C := Color8(110, 160, 235)

var plates = null
var rd: Variant = null          # the last l2race payload
var phase := "idle"             # idle | countdown | racing | finishing | result
var text := ""
var words: PackedStringArray = []
var ghosts: Array = []
var start_ms := 0
var word_i := 0
var typed := ""
var committed := 0
var keystrokes := 0
var errors := 0
var err_now := false
var shake_ms := 0
var curve: Array = []
var times: Array = []           # ms since start when each passage char was first reached
var race_key := 0
var last_beat_ms := 0
var _finish_cmd := ""           # finish held back so it never follows a progress report within 100 ms
var _finish_at := 0
var result_ms := 0
var show_tiers := false
var show_top := false
var _open_ms := 0
var _retry_ms := 0
var _test_done := false
var _auto_ms := 0


func _init() -> void:
	key = "typerace"
	title = "Type Race"
	W = 460.0
	H = 372.0
	ul_ids = [30]


func _raise() -> void:
	if plates != null:
		plates.raise("rw:" + key)


func open_from_menu() -> void:
	show_window()


func show_window() -> void:
	if open:
		return
	open = true
	scroll = 0.0
	_open_ms = Time.get_ticks_msec()
	_retry_ms = _open_ms
	if phase == "idle" or phase == "result":
		send("_bbstyperace;open")


func close() -> void:
	if phase == "countdown" or phase == "racing" or phase == "finishing":
		send("_bbstyperace;abort")
	_keyboard(false)
	super.close()
	phase = "idle"
	show_tiers = false
	show_top = false


func on_token(token: String) -> bool:
	if token == "L2CR_OPEN_TYPERACE":
		if open:
			close()
		else:
			show_window()
			_raise()
		return true
	return false


func on_call(name: String, arg: Variant) -> void:
	if name != "l2race" or not (arg is Dictionary):
		return
	rd = arg
	var v := str(arg.get("view", ""))
	if v == "home" and Kit.arg("typerace-test") != "":
		Kit.test_shot(world, "home", 1.0)
	if v == "race":
		_begin(arg)
	elif v == "result":
		Kit.test_shot(world, "result", 2.0)
		phase = "result"
		result_ms = Time.get_ticks_msec()
		_keyboard(false)
	elif v == "home":
		if phase == "finishing":
			phase = "idle"          # "Race result rejected."
			_keyboard(false)
		var t := Kit.arg("typerace-test")
		if (t == "race" or t == "auto") and not _test_done and open:
			_test_done = true
			_start()


func _begin(d: Dictionary) -> void:
	phase = "countdown"
	race_key = Kit.num(d.get("k", 0))
	text = _decode(str(d.get("enc", "")), race_key) if d.has("enc") else str(d.get("text", ""))
	words = text.split(" ")
	ghosts = d.get("ghosts", []) if d.get("ghosts") is Array else []
	start_ms = Time.get_ticks_msec() + maxi(Kit.num(d.get("countdown", 3)), 0) * 1000
	word_i = 0
	typed = ""
	committed = 0
	keystrokes = 0
	errors = 0
	err_now = false
	curve = []
	times = []
	last_beat_ms = 0
	_finish_cmd = ""
	_auto_ms = 0
	Kit.test_shot(world, "race", 6.0)
	_clear_field()


# -------------------------------------------------------------- the engine

func _progress() -> int:
	return committed + (0 if err_now else typed.length())


## TypeRaceBoard.encode: 4 hex digits per UTF-16 unit, XORed with this
## keystream (same as TypeRace.jsx decodePassage).
static func _decode(hex: String, k: int) -> String:
	var s := k
	var out := ""
	var i := 0
	while i + 4 <= hex.length():
		s = (s * 1103515245 + 12345) & 0x7fffffff
		out += String.chr((hex.substr(i, 4).hex_to_int() ^ ((s >> 8) & 0xffff)) & 0xffff)
		i += 4
	return out


## Stamp the moment each passage character is first reached.
func _mark(now: int) -> void:
	var p := _progress()
	while times.size() < p:
		times.append(now - start_ms)


## One curve point per whole second since the start (progress only changes
## on input, so filling the seconds up to now with it is exact).
func _sample(now: int) -> void:
	if phase != "racing":
		return
	var n := curve.size()
	while (curve.size() + 1) * 1000 <= now - start_ms:
		curve.append(_progress())
	# A progress report the server stamps with its own clock.
	if curve.size() > n and net != null:
		last_beat_ms = now
		net.send_bypass("_bbstyperace;p;%d;%d" % [now - start_ms, times.size()])


func field_text() -> String:
	return typed if phase == "racing" else ""


func field_max() -> int:
	return 200


func set_field(v: String) -> void:
	if not input.is_empty() and phase != "racing" and phase != "countdown":
		input["text"] = v
		return
	var now := Time.get_ticks_msec()
	if phase == "countdown" and now >= start_ms:
		phase = "racing"
	if phase != "racing":
		if v != "":
			_clear_field()
		return
	_sample(now)
	if v.length() > typed.length():
		keystrokes += v.length() - typed.length()
	var word := words[word_i]
	var last := word_i == words.size() - 1
	var target := word if last else word + " "
	if target.begins_with(v):
		err_now = false
		if v == target:
			committed += target.length()
			word_i += 1
			typed = ""
			_clear_field()
			_mark(now)
			if last:
				_finish()
			return
	else:
		if not err_now or v.length() > typed.length():
			errors += 1
			shake_ms = now
		err_now = true
	typed = v
	_mark(now)


func _finish() -> void:
	phase = "finishing"
	_sample(Time.get_ticks_msec())
	curve.append(text.length())
	_keyboard(false)
	var parts := PackedStringArray()
	for c in curve:
		parts.append(str(int(c)))
	var csv := ",".join(parts)
	if csv.length() > 4000:
		csv = csv.left(4000)
		csv = csv.left(csv.rfind(","))
	var deltas := PackedStringArray()
	for i in times.size():
		deltas.append(str(int(times[i]) - (int(times[i - 1]) if i > 0 else 0)))
	_finish_cmd = "_bbstyperace;finish;%d;%d;%s;%s;%s" % [keystrokes, errors, csv, ",".join(deltas), text.uri_encode()]
	# The server drops a bypass that follows another within 100 ms.
	_finish_at = maxi(Time.get_ticks_msec(), last_beat_ms + 160) if last_beat_ms > 0 else 0
	_send_finish()


## Straight out, not through the 200 ms queue: the server times the run.
func _send_finish() -> void:
	if _finish_cmd == "" or Time.get_ticks_msec() < _finish_at:
		return
	if net != null:
		print("[rw] typerace -> _bbstyperace;finish;%d;%d;..." % [keystrokes, errors])
		net.send_bypass(_finish_cmd)
	_finish_cmd = ""


## main.gd's hidden LineEdit: its text is ours while racing.
func _clear_field() -> void:
	if world != null:
		var le = world.get("_text_edit")
		if le is LineEdit:
			le.text = ""


func _keyboard(on: bool) -> void:
	if not on:
		input = {}
	if world != null and world.has_method("_text_field"):
		if on:
			input = {"field": "race", "prompt": "", "text": "", "max": 200}
		world.call("_text_field", "rw:" + key, on)


func _start() -> void:
	send("_bbstyperace;start;2")


# -------------------------------------------------------------------- draw

func rect(screen: Vector2) -> Rect2:
	if phase == "countdown" or phase == "racing" or phase == "finishing":
		# The keyboard takes the lower half of a phone: race at the top.
		var u: float = hw.u
		var size := Vector2(W, H) * u
		return Rect2(Vector2(floorf((screen.x - size.x) * 0.5), 0.0), size)
	return super.rect(screen)


func _draw_input(screen: Vector2) -> void:
	if str(input.get("field", "")) == "race":
		return            # the race itself shows what is typed
	super._draw_input(screen)


func scroll_area() -> Rect2:
	if phase == "idle" and rd is Dictionary and str(rd.get("view", "")) == "home":
		return Rect2(8, 34, W - 16, H - 42)
	return Rect2()


func draw_body(_o2: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if rd == null and now - _retry_ms > 1500 and now - _open_ms < 8000:
		_retry_ms = now
		send("_bbstyperace;open")
	if phase == "countdown" and now >= start_ms:
		phase = "racing"
	_sample(now)
	_send_finish()
	if Kit.arg("typerace-test") == "auto" and phase == "racing":
		_auto_type(now)
	if rd == null:
		label_c(W * 0.5, 100, "Loading...", DIM)
		return
	if phase == "countdown" or phase == "racing" or phase == "finishing":
		_draw_race(now)
	elif phase == "result" and str(rd.get("view", "")) == "result":
		_draw_result(now)
	elif str(rd.get("view", "")) == "home":
		_draw_home()
	else:
		label_c(W * 0.5, 100, "Loading...", DIM)


func _auto_type(now: int) -> void:
	# Test: one character every 90 ms, as a keyboard would deliver it.
	if now - _auto_ms < 90 or word_i >= words.size():
		return
	_auto_ms = now
	var last := word_i == words.size() - 1
	var target := words[word_i] if last else words[word_i] + " "
	set_field(target.left(typed.length() + 1))


static func tier(wpm: float) -> int:
	var t := 0
	for i in TIERS.size():
		if wpm >= float(TIERS[i][1]):
			t = i
	return t


func _draw_home() -> void:
	var area := scroll_area()
	var y0 := area.position.y
	var y1 := area.end.y
	var y := y0 + 6 - scroll
	var vis := func(yy: float, h: float) -> bool: return yy >= y0 - 0.5 and yy + h <= y1 + 0.5
	if vis.call(y, 14):
		label_c(W * 0.5, y, "Minigame", DIM)
	y += 16
	if vis.call(y, 26):
		Kit.big_c(self, W * 0.5, y, "Type Race", YELLOW, 2)
	y += 30
	for l in self.wrap("Type the passage as fast as you can - racing the ghosts of your best run and the server record.", W - 40):
		if vis.call(y, 14):
			label_c(W * 0.5, y, l, GREY)
		y += 15
	y += 6
	var best := float(rd.get("myBest", 0.0))
	var score := float(rd.get("myScore", 0.0))
	var pills := ["Best %.1f WPM" % best if best > 0.0 else "Best -",
		"Title %.1f - %s" % [score, TIERS[tier(score)][0]] if score > 0.0 else "Title -",
		"%d races" % Kit.num(rd.get("myRaces", 0)), "%d passages" % Kit.num(rd.get("passages", 0))]
	var pw := (W - 40) / 4.0
	for i in 4:
		if vis.call(y, 22):
			box(20 + i * pw + 2, y, pw - 4, 22)
			label_c(20 + i * pw + pw * 0.5, y + 4, fit(pills[i], pw - 10), GOLD if i == 0 else TEXT)
	y += 30
	if vis.call(y, 32):
		button(W * 0.5 - 80, y, 160, 32, "Start Race", "start")
	y += 42
	# Title Rewards (collapsible).
	if vis.call(y, 22):
		button(16, y, W - 32, 22, ("[-] " if show_tiers else "[+] ") + "Title Rewards", "tiers")
	y += 28
	if show_tiers:
		var mine := tier(score) if score > 0.0 else -1
		for l in self.wrap("Your racing title grants the permanent Type Racer passive: bonus Attack Speed and Casting Speed. The title comes from your title score: the average of your best %d races on different passages (fewer races count as 0). It upgrades as soon as a race is saved - no relog needed." % Kit.num(rd.get("titleRuns", 3)), W - 48):
			if vis.call(y, 14):
				label(24, y, l, GREY)
			y += 15
		y += 4
		for i in TIERS.size():
			if vis.call(y, 18):
				if i == mine:
					highlight(20, y - 2, W - 40, 18)
				label(28, y, str(TIERS[i][0]), YELLOW if i == mine else TEXT)
				label(170, y, "below 30" if i == 0 else "%d WPM" % int(TIERS[i][1]), GREY)
				label(270, y, str(TIERS[i][2]), GREEN if i > 0 else DIM)
				if i == mine:
					label_r(W - 28, y, "YOURS", YELLOW)
			y += 18
		y += 6
	# Fastest Racers (collapsible).
	if vis.call(y, 22):
		button(16, y, W - 32, 22, ("[-] " if show_top else "[+] ") + "Fastest Racers", "top")
	y += 28
	if show_top:
		var top: Array = rd.get("top", []) if rd.get("top") is Array else []
		if top.is_empty():
			if vis.call(y, 14):
				label_c(W * 0.5, y, "No records yet - set the first one.", DIM)
			y += 18
		var me := str(rd.get("me", ""))
		for i in top.size():
			var r = top[i]
			if not (r is Dictionary):
				continue
			if vis.call(y, 18):
				var nm := str(r.get("name", ""))
				var wpm := float(r.get("wpm", 0.0))
				label(24, y, "%d." % (i + 1), GREY)
				label(48, y, fit(nm + (" (you)" if nm == me else ""), 170), YELLOW if nm == me else TEXT)
				label(226, y, str(TIERS[tier(wpm)][0]), GOLD)
				label_r(W - 28, y, "%.1f avg" % wpm, TEXT)
			y += 18
	var content := y + scroll - y0 + 8
	scroll_max = maxf(content - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	Kit.scrollbar(self, area, content)


func _draw_race(now: int) -> void:
	var elapsed := maxf(0.0, (now - start_ms) / 1000.0)
	var prog := _progress()
	var tlen := maxi(text.length(), 1)
	# HUD.
	var wpm_s := "-"
	if phase != "countdown" and elapsed >= 2.0:
		wpm_s = "%.0f" % ((prog / 5.0) / (elapsed / 60.0))
	label(16, 38, "WPM " + wpm_s, YELLOW)
	label_c(W * 0.5, 38, "%d%%" % int(prog * 100.0 / tlen), TEXT)
	label_r(W - 16, 38, "%.1f s" % (elapsed if phase != "countdown" else 0.0), GREY)
	# Lanes: you + up to 3 ghosts.
	var ly := 58.0
	var lanes: Array = [["You", float(prog) / tlen, ME_C]]
	for g in ghosts.slice(0, 3):
		if g is Dictionary:
			lanes.append(["%s - %.1f" % [str(g.get("name", "")), float(g.get("wpm", 0.0))],
				_ghost_frac(g, elapsed if phase == "racing" else 0.0),
				REC_C if Kit.flag(g.get("record", false)) else GHOST_C])
	for ln in lanes:
		label(16, ly, fit(str(ln[0]), 120), ln[2])
		var tx := 142.0
		var tw := W - tx - 20
		Kit.fill(self, tx, ly + 6, tw, 3, Color(1, 1, 1, 0.15))
		var fx: float = tx + tw * clampf(float(ln[1]), 0.0, 1.0)
		hw.ci.draw_circle(_o + Vector2(fx, ly + 7.5) * hw.u, 5.0 * hw.u, ln[2])
		ly += 18
	# The passage.
	var py := ly + 8
	box(10, py, W - 20, H - py - 50)
	_draw_passage(18, py + 8, W - 36, now)
	# Countdown over the passage.
	if phase == "countdown":
		var n := ceili((start_ms - now) / 1000.0)
		Kit.fill(self, 11, py + 1, W - 22, H - py - 52, Color(0, 0, 0, 0.55))
		Kit.big_c(self, W * 0.5, py + (H - py - 50) * 0.5 - 30, str(maxi(n, 1)), YELLOW, 4)
	elif phase == "finishing":
		label_c(W * 0.5, H - 70, "Checking your time...", GREY)
	# Footer.
	label(16, H - 36, "Tap the passage if the keyboard closed.", DIM)
	Kit.button_red(self, W - 108, H - 42, 94, 28, "Give up", "giveup")
	_hit(at(10, py, W - 20, H - py - 50), "kbd")


func _draw_passage(x0: float, y0: float, width: float, now: int) -> void:
	var x := x0
	var y := y0
	var space := text_w(" ")
	var blink := int(now / 530) % 2 == 0
	var shake := 0.0
	if err_now and shake_ms > 0 and now - shake_ms < 260:
		shake = sin((now - shake_ms) / 12.0) * 3.0
	for i in words.size():
		var w := words[i]
		var ww := text_w(w)
		if x > x0 and x + ww > x0 + width:
			x = x0
			y += 17
		if i < word_i:
			label(x, y, w, GREEN)
		elif i == word_i and phase != "countdown":
			var ok := 0 if err_now else mini(typed.length(), w.length())
			var cx := x + shake
			if err_now:
				label(cx, y, w, RED)
			else:
				label(cx, y, w.left(ok), GREEN)
				label(cx + text_w(w.left(ok)), y, w.substr(ok), CAPTION)
			# Caret: an underline under the next character.
			var caret_x := cx + text_w(w.left(ok))
			var cw := text_w(w.substr(ok, 1)) if ok < w.length() else space
			if blink:
				Kit.fill(self, caret_x, y + 14, maxf(cw, 4.0), 2, YELLOW)
		else:
			label(x, y, w, TEXT if i == word_i else GREY)
		x += ww + space


func _ghost_frac(g: Dictionary, elapsed: float) -> float:
	var c: Array = g.get("curve", []) if g.get("curve") is Array else []
	if elapsed <= 0.0 or c.is_empty():
		return 0.0
	if elapsed >= c.size():
		return 1.0
	var i := int(floorf(elapsed))
	var prev := float(c[i - 1]) if i > 0 else 0.0
	var next := float(c[mini(i, c.size() - 1)])
	return clampf((prev + (next - prev) * (elapsed - i)) / maxf(text.length(), 1.0), 0.0, 1.0)


func _draw_result(now: int) -> void:
	var p := clampf((now - result_ms) / 1200.0, 0.0, 1.0)
	var eased := 1.0 - (1.0 - p) * (1.0 - p)
	var wpm := float(rd.get("wpm", 0.0))
	label_c(W * 0.5, 44, "Race Complete", DIM)
	Kit.big_c(self, W * 0.5, 62, "%.1f WPM" % (wpm * eased), YELLOW, 3)
	var pulse := 0.7 + 0.3 * absf(sin(now / 320.0))
	if Kit.flag(rd.get("record", false)):
		label_c(W * 0.5, 112, "NEW SERVER RECORD", Color(REC_C, pulse))
	elif Kit.flag(rd.get("pb", false)):
		label_c(W * 0.5, 112, "New personal best!", Color(GREEN, pulse))
	var tiles := [["%d%%" % Kit.num(rd.get("acc", 0)), "Accuracy"], ["%ss" % str(rd.get("seconds", 0)), "Time"],
		[str(rd.get("best", 0)), "Your Best"], [str(rd.get("recordWpm", 0)), str(rd.get("recordName", ""))]]
	var tw := (W - 40) / 4.0
	for i in 4:
		var tx := 20 + i * tw
		box(tx + 3, 138, tw - 6, 54)
		label_c(tx + tw * 0.5, 148, fit(str(tiles[i][0]), tw - 12), CAPTION)
		label_c(tx + tw * 0.5, 170, fit(str(tiles[i][1]), tw - 12), DIM)
	button(W * 0.5 - 150, 214, 140, 32, "Race Again", "start")
	button(W * 0.5 + 10, 214, 140, 32, "Leaderboard", "home")
	if Kit.flag(rd.get("pending", false)):
		label_c(W * 0.5, 262, "Saved after the keyboard check - watch the chat.", GREY)


# -------------------------------------------------------------------- taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"start":
			_start()
			input = {"field": "race", "prompt": "", "text": "", "max": 200}
			return {"keyboard": true}
		"kbd":
			if phase == "countdown" or phase == "racing":
				input = {"field": "race", "prompt": "", "text": "", "max": 200}
				return {"keyboard": true}
		"giveup":
			phase = "idle"
			input = {}
			send("_bbstyperace;abort")
			return {"keyboard": false}
		"home":
			phase = "idle"
			send("_bbstyperace;open")
		"tiers":
			show_tiers = not show_tiers
		"top":
			show_top = not show_top
	return {}
