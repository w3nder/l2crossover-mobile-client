extends "res://ui/rwnd.gd"
##
## Trial of Giants / Tap Titans (desktop TrialWnd, Ultralight view 20,
## TapTitansManager.java): the solo idle arena. The server opens it with
## L2CR_OPEN_TRIAL once the session exists and closes it with
## L2CR_CLOSE_TRIAL; the entry is the Titan Gate NPC's HTML dialog.
##
## Laid out to keep the titan visible: a side panel at the right (Battle,
## Heroes, Skills, Relics, More), which the X folds into a thin stat strip,
## plus a big TAP button that sends one Action (0x1F) on the current target
## - the session titan, which the server force-targets - per touch.
##
## Server: l2tt(state) every MenuRefreshMinMs (100 ms here: only the latest
## string is kept and it is parsed at most 10 times a second, while drawn),
## l2ttsk(hero skills). We send "_tt <cmd>" bypasses.
##
## Test flag: --trial-test=enter (sends "Script TapTitans enter" as the NPC
## button would), --trial-test=tap (also taps 20 times, 150 ms apart).

const Kit := preload("res://ui/games/kit.gd")

const TABS := ["Battle", "Heroes", "Skills", "Relics", "More"]
const AZURE := Color8(110, 190, 240)
const TAP_R := 58.0
const STRIP_W := 330.0
const STRIP_H := 44.0

var plates = null
var tt: Variant = null          # parsed state
var sk: Variant = null          # l2ttsk payload
var sk_hero := -1               # hero whose skills are shown
var strip := false              # the panel folded to the stat strip
var _raw := ""
var _raw_dirty := false
var _parsed_ms := 0
var _at_ms := 0                 # when the shown state arrived (timers)
var _tap_flash := 0
var _taps := 0
var _test_done := false


func _init() -> void:
	key = "trial"
	title = "Trial of Giants"
	W = 300.0
	H = 440.0
	ul_ids = [20]


func _raise() -> void:
	if plates != null:
		plates.raise("rw:" + key)


func open_from_menu() -> void:
	if Kit.arg("trial-test") != "" and not _test_done:
		_test_done = true
		send("Script TapTitans enter")
		return
	show_window()


func show_window() -> void:
	if open:
		return
	open = true
	strip = false
	scroll = 0.0
	send("_tt refresh")


func close() -> void:
	super.close()
	tt = null
	sk = null
	sk_hero = -1
	strip = false
	tab = 0
	_raw = ""
	_raw_dirty = false


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_TRIAL":
			show_window()
			_raise()
			if Kit.arg("trial-test") == "tap" and world != null:
				for i in 20:
					world.get_tree().create_timer(2.0 + i * 0.15).timeout.connect(_tap)
				Kit.test_shot(world, "trial", 4.0)
				world.get_tree().create_timer(6.0).timeout.connect(func() -> void:
					tab = 1
					Kit.test_shot(world, "heroes", 1.0))
				world.get_tree().create_timer(9.0).timeout.connect(func() -> void:
					strip = true
					Kit.test_shot(world, "strip", 1.0))
			return true
		"L2CR_CLOSE_TRIAL":
			if open:
				close()
			return true
	return false


## The 100 ms l2tt pushes: keep the string, parse on draw.
func on_ul(ev: Dictionary) -> void:
	var s := str(ev.get("str", ""))
	if int(ev.get("op", 0)) == 7 and s.begins_with("window.l2tt&&"):
		_raw = s
		_raw_dirty = true
		return
	super.on_ul(ev)


func on_call(name: String, arg: Variant) -> void:
	if name == "l2ttsk" and arg is Dictionary:
		sk = arg
	elif name == "l2tt" and arg is Dictionary:
		tt = arg
		_at_ms = Time.get_ticks_msec()


func _parse_latest() -> void:
	var now := Time.get_ticks_msec()
	if not _raw_dirty or now - _parsed_ms < 100:
		return
	_raw_dirty = false
	_parsed_ms = now
	var c := parse_eval(_raw)
	if c.size() == 2 and c[1] is Dictionary:
		tt = c[1]
		_at_ms = now


func _left(secs: Variant) -> int:
	return maxi(0, Kit.num(secs) - int((Time.get_ticks_msec() - _at_ms) / 1000))


# ------------------------------------------------------------------- taps

## One Action on the target (the titan): one packet = one tap.
func _tap() -> void:
	if net == null or world == null:
		return
	var tgt = world.get("target")
	var oid := 0
	if tgt is Dictionary and not tgt.is_empty():
		oid = int(tgt.get("object_id", 0))
	if oid == 0:
		return
	var origin := Vector3.ZERO
	var pl = world.get("player")
	if pl is Node3D and world.has_method("_world_to_l2"):
		origin = world.call("_world_to_l2", (pl as Node3D).global_position)
	net.send_action(oid, origin)
	_taps += 1
	_tap_flash = Time.get_ticks_msec()


# ------------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if strip:
		return Rect2(Vector2(floorf((screen.x - STRIP_W * u) * 0.5), 4.0 * u), Vector2(STRIP_W, STRIP_H) * u)
	if pos.x < 0.0:
		pos = Vector2(screen.x - (W + 8.0) * u, maxf(floorf((screen.y - H * u) * 0.35), 0.0)).floor()
	return super.rect(screen)


func title_rect(screen: Vector2) -> Rect2:
	return Rect2() if strip else super.title_rect(screen)


func scroll_area() -> Rect2:
	return Rect2() if strip else Rect2(10, 98, W - 20, H - 106)


func _tap_centre(screen: Vector2) -> Vector2:
	var u: float = hw.u
	var r := rect(screen)
	if strip:
		return Vector2(screen.x - (TAP_R + 40.0) * u, screen.y - (TAP_R + 150.0) * u)
	return Vector2(r.position.x - (TAP_R + 18.0) * u, screen.y - (TAP_R + 150.0) * u)


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_parse_latest()
	if strip:
		_hits = []
		if not open:
			return
		var r := rect(screen)
		_o = r.position
		_hit(r, "swallow")
		hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
		_stats(6, 4, STRIP_W - 60)
		button(STRIP_W - 50, 9, 44, 26, "Open", "unstrip")
	else:
		super.draw(screen)
	if open:
		_draw_tap(screen)


func _draw_tap(screen: Vector2) -> void:
	var u: float = hw.u
	var c := _tap_centre(screen)
	var lit := Time.get_ticks_msec() - _tap_flash < 110
	var ci: CanvasItem = hw.ci
	ci.draw_circle(c, (TAP_R + 4.0) * u, Color(0, 0, 0, 0.5))
	ci.draw_circle(c, TAP_R * u, Color8(150, 40, 30, 235) if lit else Color8(105, 28, 22, 220))
	ci.draw_arc(c, TAP_R * u, 0.0, TAU, 48, Color8(232, 193, 75), 3.0 * u)
	ci.draw_arc(c, (TAP_R - 7.0) * u, 0.0, TAU, 48, Color8(232, 193, 75, 110), 1.0 * u)
	var keep := _o
	_o = c - Vector2(0, 22.0 * u)
	Kit.big_c(self, 0, 0, "TAP", Color8(255, 236, 170), 3)
	_o = keep
	var tgt = world.get("target") if world != null else null
	if not (tgt is Dictionary) or (tgt as Dictionary).is_empty():
		hw.label_c(c - Vector2(0, (TAP_R + 22.0) * u), 0, 0, "No target", RED)
	_hits.append([Rect2(c - Vector2(TAP_R, TAP_R) * u, Vector2(TAP_R, TAP_R) * 2.0 * u),
		{"kind": "rw", "w": key, "id": "tap"}])


## Stage | Gold | Relics | Tap | Idle/s, in `w` window pixels at (x, y).
func _stats(x: float, y: float, w: float) -> void:
	if not (tt is Dictionary):
		label(x + 6, y + 12, "Entering the arena...", DIM)
		return
	var cols := [["Stage", str(Kit.num(tt.get("level", 0))) + (" B" if Kit.flag(tt.get("boss", false)) else ""), RED if Kit.flag(tt.get("boss", false)) else CAPTION],
		["Gold", str(tt.get("gold", "0")), YELLOW], ["Relics", str(tt.get("relics", "0")), AZURE],
		["Tap", str(tt.get("tap", "0")), CAPTION], ["Idle/s", str(tt.get("idle", "0")), CAPTION]]
	var cw := w / 5.0
	for i in 5:
		label_c(x + cw * i + cw * 0.5, y + 2, str(cols[i][0]), DIM)
		label_c(x + cw * i + cw * 0.5, y + 19, fit(str(cols[i][1]), cw - 4), cols[i][2])


func draw_body(_o2: Vector2) -> void:
	box(8, 34, W - 16, 38)
	_stats(10, 36, W - 20)
	tabs(8, 74, TABS, (W - 16) / 5.0)
	tab_page(6, 96, W - 12, H - 102)
	var area := scroll_area()
	if not (tt is Dictionary):
		scroll_max = 0.0
		label_c(W * 0.5, area.position.y + 30, "Entering the arena...", DIM)
		return
	_y0 = area.position.y
	_y1 = area.end.y
	var y := _y0 + 4 - scroll
	var start := y
	match tab:
		0: y = _battle(y)
		1: y = _heroes(y)
		2: y = _skills(y)
		3: y = _relics(y)
		4: y = _more(y)
	var content := y - start + 6
	scroll_max = maxf(content - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	Kit.scrollbar(self, area, content)


var _y0 := 0.0
var _y1 := 0.0


func _vis(y: float, h: float) -> bool:
	return y >= _y0 - 0.5 and y + h <= _y1 + 0.5


func _t(x: float, y: float, s: String, c := TEXT, w := 0.0) -> void:
	if _vis(y, 14):
		label(x, y, fit(s, w) if w > 0.0 else s, c)


func _b(x: float, y: float, w: float, h: float, s: String, id: String, on := true, extra := {}) -> void:
	if _vis(y, h):
		button(x, y, w, h, s, id, on, extra)


## An upgrade-style row: name (+ Lv), effect line, cost, button(s).
func _row(y: float, name: String, lv: String, eff: String, cost: String, afford: bool) -> void:
	if _vis(y, 40):
		Kit.fill(self, 12, y + 39, W - 24, 1, Color(1, 1, 1, 0.08))
	_t(16, y + 4, name, CAPTION, 130)
	if lv != "" and _vis(y + 4, 14):
		label(20 + minf(text_w(name), 130), y + 4, lv, GOLD)
	_t(16, y + 21, eff, GREY, 160)
	if cost != "" and _vis(y + 12, 14):
		label_r(W - 84, y + 12, cost, YELLOW if afford else RED)


func _battle(y: float) -> float:
	var boss := Kit.flag(tt.get("boss", false))
	var line := "Stage %d" % Kit.num(tt.get("level", 0))
	if boss:
		line += " [BOSS]"
		if Kit.num(tt.get("bossTimer", -1)) >= 0:
			line += " - %ds" % _left(tt.get("bossTimer", 0))
	_t(16, y + 5, line, RED if boss else YELLOW)
	_b(W - 96, y, 82, 24, "Buy: " + str(tt.get("buyMult", "x1")), "tt", true, {"cmd": "buymult"})
	y += 30
	for l in self.wrap("Wave %d / %d - tap the giant in the world to attack." % [Kit.num(tt.get("waveKilled", 0)) + 1,
			Kit.num(tt.get("waveTarget", 0))], W - 40):
		_t(16, y, l, GREY)
		y += 15
	y += 4
	var up: Dictionary = tt.get("up", {}) if tt.get("up") is Dictionary else {}
	for k in [["tap", "Tap Damage"], ["gold", "Gold Find"], ["crit", "Critical"]]:
		var u: Dictionary = up.get(k[0], {}) if up.get(k[0]) is Dictionary else {}
		var aff := Kit.flag(u.get("afford", false))
		_row(y, str(k[1]), "Lv %d" % Kit.num(u.get("lvl", 0)), str(u.get("eff", "")), str(u.get("cost", "")), aff)
		_b(W - 78, y + 7, 62, 26, str(tt.get("buyMult", "x1")), "tt", aff, {"cmd": "buy " + str(k[0])})
		y += 42
	var g: Dictionary = tt.get("gear", {}) if tt.get("gear") is Dictionary else {}
	for l in self.wrap("Gear boosts - Tap x%s - Hero x%s - Gold x%s" % [str(g.get("tap", "1")), str(g.get("hero", "1")), str(g.get("gold", "1"))], W - 40):
		_t(16, y, l, GOLD)
		y += 15
	y += 6
	_b(16, y, W - 32, 28, "Auto-Progress: " + ("ON" if Kit.flag(tt.get("auto", false)) else "OFF"), "tt", true, {"cmd": "auto"})
	y += 36
	if _vis(y, 28):
		Kit.button_red(self, W * 0.5 - 70, y, 140, 28, "Leave Arena", "tt", {"cmd": "leave"})
	return y + 34


func _heroes(y: float) -> float:
	var heroes: Array = tt.get("heroes", []) if tt.get("heroes") is Array else []
	if sk_hero >= 0 and sk_hero < heroes.size():
		return _hero_skills(y, heroes[sk_hero])
	_t(16, y + 5, "Idle DPS: %s /s" % str(tt.get("idle", "0")), YELLOW)
	_b(W - 96, y, 82, 24, "Buy: " + str(tt.get("buyMult", "x1")), "tt", true, {"cmd": "buymult"})
	y += 30
	for i in heroes.size():
		var h = heroes[i]
		if not (h is Dictionary):
			continue
		var aff := Kit.flag(h.get("afford", false))
		var sub := "Locked" if Kit.flag(h.get("locked", false)) else "Lv %d - DPS %s%s" % [Kit.num(h.get("lvl", 0)), str(h.get("dps", "0")),
			(" " + str(h.get("mult", ""))) if str(h.get("mult", "")) != "" else ""]
		if _vis(y, 46):
			Kit.fill(self, 12, y + 45, W - 24, 1, Color(1, 1, 1, 0.08))
		_t(16, y + 4, str(h.get("name", "")), CAPTION, 150)
		_t(16, y + 22, sub, DIM if Kit.flag(h.get("locked", false)) else GREY, 150)
		_t(W - 134 - text_w("MAX" if Kit.flag(h.get("maxed", false)) else str(h.get("cost", ""))) + 0, y + 4,
			"MAX" if Kit.flag(h.get("maxed", false)) else str(h.get("cost", "")), YELLOW if aff else RED)
		_b(W - 128, y + 20, 60, 22, str(h.get("btn", "")), "tt", aff, {"cmd": "hero %d" % i})
		_b(W - 64, y + 20, 48, 22, "Skills", "hsk", true, {"i": i})
		y += 48
	return y


func _hero_skills(y: float, h: Dictionary) -> float:
	_b(14, y, 90, 24, "< Heroes", "hsk_back")
	_t(112, y + 5, str(h.get("name", "")) + " - Skills", YELLOW, W - 130)
	y += 32
	if not (sk is Dictionary) or Kit.num(sk.get("hero", -1)) != sk_hero:
		_t(W * 0.5 - 30, y + 10, "Loading...", DIM)
		return y + 30
	var list: Array = sk.get("sk", []) if sk.get("sk") is Array else []
	for t in list.size():
		var s = list[t]
		if not (s is Dictionary):
			continue
		_row(y, str(s.get("name", "")), "", str(s.get("desc", "")), "", false)
		if Kit.flag(s.get("owned", false)):
			_t(W - 70, y + 12, "Owned", GREEN)
		elif not Kit.flag(s.get("reached", false)):
			_t(W - 84, y + 12, "Hero Lv %d" % Kit.num(s.get("lv", 0)), DIM)
		else:
			_b(W - 100, y + 7, 86, 26, "Buy " + str(s.get("cost", "")), "tt", Kit.flag(s.get("afford", false)),
				{"cmd": "heroskill %d %d" % [sk_hero, t]})
		y += 42
	return y


func _skills(y: float) -> float:
	_t(16, y + 2, "Gold: " + str(tt.get("gold", "0")), YELLOW)
	y += 22
	var list: Array = tt.get("skills", []) if tt.get("skills") is Array else []
	for i in list.size():
		var s = list[i]
		if not (s is Dictionary):
			continue
		var secs := _left(s.get("secs", 0))
		var st := str(s.get("status", "locked"))
		if st == "cd" and secs <= 0:
			st = "ready"
		var lvl := Kit.num(s.get("lvl", 0))
		if _vis(y, 62):
			Kit.fill(self, 12, y + 61, W - 24, 1, Color(1, 1, 1, 0.08))
		_t(16, y + 4, str(s.get("name", "")), CAPTION, 140)
		if lvl > 0:
			_t(22 + minf(text_w(str(s.get("name", ""))), 140), y + 4, "Lv %d" % lvl, GOLD)
		var stxt := "Locked"
		var sc := DIM
		match st:
			"active":
				stxt = "Active %ds" % secs
				sc = GREEN
			"cd":
				stxt = "CD %ds" % secs
				sc = RED
			"ready":
				stxt = "Ready"
				sc = YELLOW
		if _vis(y + 4, 14):
			label_r(W - 16, y + 4, stxt, sc)
		_t(16, y + 21, str(s.get("eff", "")), GREY, W - 40)
		if lvl > 0:
			_b(16, y + 36, 70, 22, "Use", "tt", st == "ready", {"cmd": "skilluse %d" % i})
		_b(W - 136, y + 36, 120, 22, ("Unlock " if lvl <= 0 else "Level ") + str(s.get("cost", "")), "tt",
			Kit.flag(s.get("afford", false)), {"cmd": "skilllvl %d" % i})
		y += 64
	return y


func _relics(y: float) -> float:
	var pills := ["Relics " + str(tt.get("relics", "0")), "Prestige %d" % Kit.num(tt.get("prestige", 0)),
		"Earned " + str(tt.get("relicsEarned", "0"))]
	var pw := (W - 32) / 3.0
	for i in 3:
		if _vis(y, 22):
			box(16 + i * pw + 1, y, pw - 2, 22)
			label_c(16 + i * pw + pw * 0.5, y + 4, fit(pills[i], pw - 8), AZURE)
	y += 30
	var p: Dictionary = tt.get("prestigeInfo", {}) if tt.get("prestigeInfo") is Dictionary else {}
	for l in self.wrap("Prestige resets the run for %s relics. Permanent bonuses grow with lifetime relics." % str(p.get("reward", "0")), W - 40):
		_t(16, y, l, TEXT)
		y += 15
	for l in self.wrap("Tap +%s flat (+%s%%) - Idle +%s flat - Hero +%s%%" % [str(p.get("tapBonus", "0")), str(p.get("tapPct", "0")),
			str(p.get("idleBonus", "0")), str(p.get("heroPct", "0"))], W - 40):
		_t(16, y, l, GOLD)
		y += 15
	y += 4
	var can := Kit.flag(p.get("canPrestige", false))
	_b(16, y, W - 32, 28, ("Prestige for " + str(p.get("reward", "0"))) if can else "Reach stage %d to prestige" % Kit.num(p.get("min", 10)),
		"tt", can, {"cmd": "prestige"})
	y += 36
	if _vis(y, 19):
		header(12, y, W - 24)
		label(18, y + 3, "Artifacts", CAPTION)
	y += 24
	var arts: Array = tt.get("artifacts", []) if tt.get("artifacts") is Array else []
	for i in arts.size():
		var a = arts[i]
		if not (a is Dictionary):
			continue
		var disc := Kit.flag(a.get("discovered", false))
		var aff := Kit.flag(a.get("afford", false))
		_row(y, str(a.get("name", "")), ("Lv %d" % Kit.num(a.get("lvl", 0))) if disc else "",
			"%s - %s" % [str(a.get("desc", "")), str(a.get("stat", ""))], str(a.get("cost", "")) if Kit.flag(a.get("canBuy", false)) else "", aff)
		if not Kit.flag(a.get("canBuy", false)):
			_t(W - 66, y + 12, "Locked", DIM)
		else:
			_b(W - 78, y + 7, 62, 26, str(a.get("btn", "")), "tt", aff, {"cmd": "artifact %d" % i})
		y += 42
	return y


func _more(y: float) -> float:
	var tiles := [[str(Kit.num(tt.get("best", 0))), "Best Stage"], [str(Kit.num(tt.get("prestige", 0))), "Prestige"],
		[str(tt.get("relics", "0")), "Relics"], ["+%s%%" % str(tt.get("combat", "0")), "Combat Bonus"]]
	var tw := (W - 32) / 2.0
	for i in 4:
		var tx := 16 + (i % 2) * tw
		var ty := y + floorf(i / 2.0) * 50
		if _vis(ty, 46):
			box(tx + 2, ty, tw - 4, 46)
			label_c(tx + tw * 0.5, ty + 8, fit(str(tiles[i][0]), tw - 10), YELLOW)
			label_c(tx + tw * 0.5, ty + 26, str(tiles[i][1]), DIM)
	y += 108
	for l in self.wrap("The deepest stage you reach grants a permanent P.Atk / M.Atk bonus to your normal combat - the climb makes you genuinely stronger.", W - 40):
		_t(16, y, l, GREY)
		y += 15
	y += 10
	if _vis(y, 28):
		Kit.button_red(self, W * 0.5 - 70, y, 140, 28, "Leave Arena", "tt", {"cmd": "leave"})
	return y + 34


# ------------------------------------------------------------------- taps

func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"close":
			# The X only folds the panel: the session (and TAP) go on.
			strip = true
			return {"keyboard": false}
		"tab":
			sk_hero = -1
	return super.act(a)


func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"tap":
			_tap()
		"tt":
			send("_tt " + str(a.get("cmd", "")))
		"unstrip":
			strip = false
		"hsk":
			sk_hero = int(a.get("i", -1))
			sk = null
			scroll = 0.0
			send("_tt hsk %d" % sk_hero)
		"hsk_back":
			sk_hero = -1
			scroll = 0.0
	return {}
