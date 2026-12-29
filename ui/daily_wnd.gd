extends "res://ui/rwnd.gd"
##
## Daily Challenge (desktop DailyChallengeWnd, Ultralight view 80,
## DailyChallengeManager / DailyChallengeBoard): pick a difficulty, climb the
## champion-monster ladder in a solo instance, and claim / sell the Reward
## Pot. NPC-only (Challenge Keeper 1003500): the server opens it with
## L2CR_OPEN_DAILY and closes it with L2CR_CLOSE_DAILY around the teleports.
##
## During a run the window folds to a small strip (Level L/86, monsters
## left, Leave) so it never blocks the fight.
##
## Server: l2daily(state), l2dailyPotReset(), l2dailyPot([rows]),
## l2dailyPotEnd(more), l2dailyPotRemove(itemId). We send _bbsdaily;open on
## show, enter;<d>, start, leave, claim, claimone;<id>, sellall, reset, pot.
##
## Test flag: --daily-test=open (with --open-rw=daily: sends the open bypass
## as the NPC would), --daily-test=pot (also opens the pot list).

const Kit := preload("res://ui/games/kit.gd")

const DIFFS := [
	["Normal", Color8(130, 220, 120), "Champion monsters, no extra scaling.", "Standard champion XP, SP and drops."],
	["Hard", Color8(232, 193, 75), "P.Atk x50 - Atk.Spd x2 - P/M.Def x10 - HP x5", "XP/SP x5 - Drop chance x20, amount x5 - Spoil chance x20, amount x5"],
	["Impossible", Color8(240, 100, 90), "P.Atk x1000 - Atk.Spd x4 - P/M.Def x100 - HP x100", "XP/SP x20 - Drop chance x50, amount x20 - Spoil chance x50, amount x20"],
]
const CATS := ["All", "Equipment", "Supplies", "Materials", "Misc"]
const COLS := 9
const PAGE_ROWS := 4
const CELL := 44.0
const STRIP_W := 300.0
const STRIP_H := 58.0

var plates = null
var d: Variant = null           # the last l2daily state
var pot: Variant = null         # null = pot list closed, else Array of rows
var pot_done := false
var pot_more := 0
var pot_cat := 0
var pot_page := 0
var pot_sel := -1               # item id picked in the grid (tap = select, Claim = claim)
var confirm_reset := false
var confirm_sell := false
var strip := false              # folded during a run
var _open_ms := 0
var _retry_ms := 0
var _test_done := false
var _shot := false
var _run_step := 0


func _init() -> void:
	key = "daily"
	title = "Daily Challenge"
	W = 440.0
	H = 430.0
	ul_ids = [80]


func _raise() -> void:
	if plates != null:
		plates.raise("rw:" + key)


func open_from_menu() -> void:
	# NPC-only on the desktop; --open-rw=daily is the test entry.
	show_window()


func show_window() -> void:
	if open:
		return
	open = true
	scroll = 0.0
	_open_ms = Time.get_ticks_msec()
	_retry_ms = _open_ms
	send("_bbsdaily;open")


func close() -> void:
	super.close()
	d = null
	pot = null
	pot_done = false
	pot_cat = 0
	pot_page = 0
	pot_sel = -1
	confirm_reset = false
	confirm_sell = false
	strip = false


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_DAILY":
			if open and not (d is Dictionary and Kit.flag(d.get("inside", false))):
				close()
			else:
				show_window()
				_raise()
			return true
		"L2CR_CLOSE_DAILY":
			if open:
				close()
			return true
	return false


func on_call(name: String, arg: Variant) -> void:
	match name:
		"l2daily":
			if arg is Dictionary:
				var was_inside: bool = d is Dictionary and Kit.flag(d.get("inside", false))
				d = arg
				var dt := Kit.arg("daily-test")
				if dt != "" and not _shot:
					_shot = true
					Kit.test_shot(world, "daily", 1.5)
					if dt == "enter" and not Kit.flag(arg.get("inside", false)):
						world.get_tree().create_timer(2.5).timeout.connect(func() -> void: send("_bbsdaily;enter;0"))
				if dt == "enter" and Kit.flag(arg.get("inside", false)) and _run_step == 0:
					_run_step = 1
					Kit.test_shot(world, "run", 2.0)
					world.get_tree().create_timer(3.0).timeout.connect(func() -> void: send("_bbsdaily;start"))
					world.get_tree().create_timer(9.0).timeout.connect(func() -> void:
						Kit.test_shot(world, "fight", 0.1)
						strip = true
						Kit.test_shot(world, "strip", 1.0))
					world.get_tree().create_timer(14.0).timeout.connect(func() -> void: send("_bbsdaily;leave"))
				confirm_reset = false
				confirm_sell = false
				if Kit.flag(arg.get("inside", false)) != was_inside:
					scroll = 0.0
					strip = false
				if Kit.arg("daily-test") == "pot" and not _test_done and open and Kit.num(arg.get("potTotal", 0)) > 0:
					_test_done = true
					_open_pot()
		"l2dailyPotReset":
			if pot != null:
				pot = []
				pot_done = false
				pot_more = 0
		"l2dailyPot":
			if pot != null and arg is Array:
				(pot as Array).append_array(arg)
		"l2dailyPotEnd":
			if pot != null:
				pot_done = true
				pot_more = Kit.num(arg)
		"l2dailyPotRemove":
			if pot is Array:
				var id := Kit.num(arg)
				for i in (pot as Array).size():
					if pot[i] is Dictionary and Kit.num(pot[i].get("id", 0)) == id:
						(pot as Array).remove_at(i)
						break
				if pot_sel == id:
					pot_sel = -1


func _open_pot() -> void:
	pot = []
	pot_done = false
	pot_more = 0
	pot_page = 0
	pot_cat = 0
	pot_sel = -1
	send("_bbsdaily;pot")


# ------------------------------------------------------------------ geometry

func rect(screen: Vector2) -> Rect2:
	if strip:
		var u: float = hw.u
		return Rect2(Vector2((screen.x - STRIP_W * u) * 0.5, 64.0 * u).floor(), Vector2(STRIP_W, STRIP_H) * u)
	return super.rect(screen)


func title_rect(screen: Vector2) -> Rect2:
	return Rect2() if strip else super.title_rect(screen)


func scroll_area() -> Rect2:
	return Rect2() if strip else Rect2(8, 34, W - 16, H - 42)


var _y0 := 0.0
var _y1 := 0.0


func _vis(y: float, h: float) -> bool:
	return y >= _y0 - 0.5 and y + h <= _y1 + 0.5


func _text(x: float, y: float, t: String, c: Color) -> void:
	if _vis(y, 14):
		label(x, y, t, c)


func _btn(x: float, y: float, w: float, h: float, t: String, id: String, on := true, extra := {}) -> void:
	if _vis(y, h):
		button(x, y, w, h, t, id, on, extra)


# ---------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	if not strip:
		super.draw(screen)
		return
	_hits = []
	if not open:
		return
	var r := rect(screen)
	_o = r.position
	_hit(r, "swallow")
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	if not (d is Dictionary):
		return
	var f: Array = DIFFS[clampi(Kit.num(d.get("difficulty", 0)), 0, 2)]
	var mx := maxi(Kit.num(d.get("maxLevel", 86)), 1)
	label(10, 6, str(f[0]), f[1])
	label(14 + text_w(str(f[0])), 6, "Level %d / %d" % [Kit.num(d.get("level", 0)), mx], TEXT)
	label(10, 23, fit(_run_line(), STRIP_W - 120), GREY)
	gauge(10, 42, STRIP_W - 120, 8, _run_pct() / 100.0, f[1])
	button(STRIP_W - 104, 6, 46, 22, "Open", "unstrip")
	Kit.button_red(self, STRIP_W - 54, 6, 46, 22, "Leave", "leave")


func _run_pct() -> float:
	var mx := maxi(Kit.num(d.get("maxLevel", 86)), 1)
	if Kit.flag(d.get("finished", false)):
		return 100.0
	return minf(100.0, roundf(maxi(0, Kit.num(d.get("level", 1)) - 1) * 100.0 / mx))


func _run_line() -> String:
	if Kit.flag(d.get("finished", false)):
		return "Challenge complete!"
	if not Kit.flag(d.get("started", false)):
		return "Press Start to call the first wave."
	var alive := Kit.num(d.get("alive", 0))
	var wave := Kit.num(d.get("wave", 0))
	var mon := str(d.get("monster", ""))
	if alive <= 0:
		return "The next wave is on its way..."
	if wave > 1:
		return "Monsters left: %d / %d%s" % [alive, wave, (" - " + mon) if mon != "" else ""]
	return ("Now facing: " + mon) if mon != "" else ""


func draw_body(_o2: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if d == null and now - _retry_ms > 1500 and now - _open_ms < 8000:
		_retry_ms = now
		send("_bbsdaily;open")
	var area := scroll_area()
	_y0 = area.position.y
	_y1 = area.end.y
	if not (d is Dictionary):
		scroll_max = 0.0
		label_c(W * 0.5, 80, "Loading...", DIM)
		return
	var y := _y0 + 4 - scroll
	var start := y
	if Kit.flag(d.get("inside", false)):
		y = _run_view(y)
	else:
		y = _home_view(y)
	var content := y - start + 8
	scroll_max = maxf(content - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	Kit.scrollbar(self, area, content)


func _home_view(y: float) -> float:
	var mx := Kit.num(d.get("maxLevel", 86))
	_text(14, y, "Daily Challenge", YELLOW)
	if _vis(y, 14):
		label_r(W - 18, y, "Progress resets daily", DIM)
	y += 20
	var intro := "Face champion monsters from Lv.1 all the way to Lv.%d -- each cleared wave summons the next level two seconds later. Enter as often as you like: your stage is saved per difficulty and resets once a day. Complete a difficulty once to permanently unlock the next. Monsters don't drop loot -- everything is banked into your Reward Pot (weapons, armor and jewelry become crystals), claimable at any time." % mx
	for l in self.wrap(intro, W - 36):
		_text(14, y, l, GREY)
		y += 15
	y += 4
	var msg := str(d.get("msg", "")) if d.get("msg") != null else ""
	if msg != "":
		for l in self.wrap(msg, W - 36):
			_text(14, y, l, RED)
			y += 15
		y += 4
	y = _pot_card(y)
	var stages: Array = d.get("stages", [1, 1, 1]) if d.get("stages") is Array else [1, 1, 1]
	var unlocked: Array = d.get("unlocked", [true, false, false]) if d.get("unlocked") is Array else [true, false, false]
	var any := false
	for s in stages:
		if Kit.num(s) > 1:
			any = true
	if any:
		var lines: PackedStringArray = self.wrap("New Round (1 Vote Coin): reset all stages to 1 and climb the ladder again.", W - 150)
		var h := maxf(36.0, 12.0 + lines.size() * 15.0)
		if _vis(y, h):
			box(12, y, W - 24, h)
		var ly := y + (h - lines.size() * 15.0) * 0.5
		for l in lines:
			_text(20, ly, l, TEXT)
			ly += 15
		_btn(W - 128, y + (h - 26) * 0.5, 110, 26, "Confirm reset" if confirm_reset else "New Round", "reset")
		y += h + 6
	for i in 3:
		var f: Array = DIFFS[i]
		var stage := Kit.num(stages[i]) if i < stages.size() else 1
		var unl := Kit.flag(unlocked[i]) if i < unlocked.size() else false
		var done := stage > mx
		var ch := 66.0
		if _vis(y, ch):
			box(12, y, W - 24, ch)
			if not unl:
				Kit.fill(self, 13, y + 1, W - 26, ch - 2, Color(0, 0, 0, 0.35))
		_text(20, y + 6, str(f[0]), f[1] if unl else OFF)
		var right := ("Complete %s to unlock" % DIFFS[i - 1][0]) if not unl else ("Completed today" if done else "Stage %d / %d" % [stage, mx])
		if _vis(y + 6, 14):
			label_r(W - 110, y + 6, right, DIM)
		_text(20, y + 25, fit(str(f[2]), W - 140), GREY if unl else OFF)
		_text(20, y + 43, fit(str(f[3]), W - 140), GOLD if unl else OFF)
		if not unl or done:
			_btn(W - 100, y + 20, 80, 28, "Done" if done else "Locked", "none", false)
		else:
			_btn(W - 100, y + 20, 80, 28, "Continue" if stage > 1 else "Enter", "enter", true, {"d": i})
		y += ch + 6
	return y


func _pot_card(y: float) -> float:
	var total := Kit.num(d.get("potTotal", 0))
	if total <= 0:
		return y
	var today := Kit.num(d.get("potToday", 0))
	var text := "Reward Pot: %s item(s) ready to claim.%s Inventory must be under 80%% full." % [
		Kit.commas(total), (" %s banked today." % Kit.commas(today)) if today > 0 else ""]
	var lines: PackedStringArray = self.wrap(text, W - 40)
	var h := 12.0 + lines.size() * 15.0 + 34.0
	if _vis(y, h):
		box(12, y, W - 24, h)
	var ly := y + 6
	for i in lines.size():
		_text(20, ly, lines[i], GOLD if i == 0 else TEXT)
		ly += 15
	var by := ly + 4
	var open_pot := pot != null
	_btn(20, by, 90, 26, "Hide" if open_pot else "View", "pot_toggle")
	_btn(116, by, 100, 26, "Claim all", "claim")
	_btn(222, by, 110, 26, "Confirm sell" if confirm_sell else "Sell all", "sell")
	y += h + 6
	if open_pot:
		y = _pot_list(y)
	return y


func _pot_list(y: float) -> float:
	var all: Array = pot
	if all.is_empty():
		_text(W * 0.5 - text_w("Loading...") * 0.5, y + 4, "The pot is empty." if pot_done else "Loading...", DIM)
		return y + 26
	var counts := [all.size(), 0, 0, 0, 0]
	for r in all:
		if r is Dictionary:
			var c := Kit.num(r.get("c", 0))
			if c >= 1 and c <= 4:
				counts[c] += 1
	var items: Array = []
	for r in all:
		if r is Dictionary and (pot_cat == 0 or Kit.num(r.get("c", 0)) == pot_cat):
			items.append(r)
	# Category tabs (two rows of buttons on a phone).
	var tw := (W - 32) / 5.0
	for c in 5:
		var cap: String = CATS[c] + ((" (%d)" % counts[c]) if counts[c] > 0 else "")
		if _vis(y, 24):
			var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if c == pot_cat else "Tab_DF_Tab_Unselected"))
			if t != null:
				hw.ci.draw_texture_rect(t, at(16 + c * tw, y, tw, 23), false)
			label_c(16 + c * tw + tw * 0.5, y + 5, fit(cap, tw - 6), TEXT if c == pot_cat else OFF)
			_hit(at(16 + c * tw, y, tw, 23), "cat", {"c": c})
	y += 28
	_text(16, y, "Tap an item, then Claim to take just that stack.", DIM)
	y += 18
	if items.is_empty():
		_text(W * 0.5 - 60, y + 4, "Nothing in %s." % CATS[pot_cat], DIM)
		return y + 26
	var per := COLS * PAGE_ROWS
	var pages := maxi(1, ceili(items.size() / float(per)))
	pot_page = clampi(pot_page, 0, pages - 1)
	var gx := (W - COLS * CELL) * 0.5
	var ft := UI.tex(CT + "ItemWindow_DF_Frame")
	var sel_row: Dictionary = {}
	for k in per:
		var idx := pot_page * per + k
		var cx := gx + (k % COLS) * CELL
		var cy := y + floorf(k / float(COLS)) * CELL
		if not _vis(cy, CELL):
			continue
		if ft != null:
			hw.ci.draw_texture_rect(ft, at(cx + 4, cy + 4, 36, 36), false)
		if idx >= items.size():
			continue
		var it: Dictionary = items[idx]
		var id := Kit.num(it.get("id", 0))
		var tex := InventoryWnd.icon(id)
		if tex == null:
			tex = Kit.icon(str(it.get("icon", "")))
		Kit.tex_at(self, tex, cx + 6, cy + 6, 32, 32)
		var cnt := Kit.num(it.get("count", 1))
		if cnt > 1:
			label_r(cx + 39, cy + 26, _short(cnt), TEXT)
		if id == pot_sel:
			hw.ci.draw_rect(at(cx + 4, cy + 4, 36, 36), YELLOW, false, 2.0 * hw.u)
			sel_row = it
		_hit(at(cx + 2, cy + 2, CELL - 4, CELL - 4), "pot_pick", {"id": id})
	y += PAGE_ROWS * CELL + 4
	if not sel_row.is_empty():
		var nm := str(sel_row.get("name", ""))
		var cnt2 := Kit.num(sel_row.get("count", 1))
		_text(16, y + 6, fit(nm + ((" (%s)" % Kit.commas(cnt2)) if cnt2 > 1 else ""), W - 140), YELLOW)
		_btn(W - 112, y, 94, 26, "Claim", "claimone", true, {"id": Kit.num(sel_row.get("id", 0))})
		y += 32
	if pages > 1:
		_btn(16, y, 80, 26, "< Prev", "page", pot_page > 0, {"p": pot_page - 1})
		if _vis(y + 6, 14):
			label_c(W * 0.5, y + 6, "Page %d / %d - %s stacks" % [pot_page + 1, pages, Kit.commas(items.size())], GREY)
		_btn(W - 96, y, 80, 26, "Next >", "page", pot_page < pages - 1, {"p": pot_page + 1})
		y += 32
	if pot_done and pot_more > 0:
		_text(16, y, "...and %s more stack(s). Claim some to see the rest." % Kit.commas(pot_more), DIM)
		y += 18
	return y


static func _short(n: int) -> String:
	if n >= 1000000:
		return "%dM" % (n / 1000000)
	if n >= 10000:
		return "%dK" % (n / 1000)
	return str(n)


func _run_view(y: float) -> float:
	var di := clampi(Kit.num(d.get("difficulty", 0)), 0, 2)
	var f: Array = DIFFS[di]
	var mx := maxi(Kit.num(d.get("maxLevel", 86)), 1)
	_text(14, y, "Daily Challenge", YELLOW)
	if _vis(y, 14):
		label_r(W - 70, y, str(f[0]), f[1])
	_btn(W - 64, y - 4, 46, 22, "Fold", "strip")
	y += 26
	if Kit.flag(d.get("finished", false)):
		if _vis(y, 30):
			Kit.big_c(self, W * 0.5, y, "Challenge complete!", YELLOW, 2)
		y += 34
		var t := "You cleared all %d monsters." % mx
		if di < 2:
			t += " %s is now unlocked!" % DIFFS[di + 1][0]
		t += " This difficulty resets tomorrow."
		for l in self.wrap(t, W - 40):
			if _vis(y, 14):
				label_c(W * 0.5, y, l, GREY)
			y += 15
	elif not Kit.flag(d.get("started", false)):
		if _vis(y, 30):
			Kit.big_c(self, W * 0.5, y, "Level %d / %d" % [Kit.num(d.get("level", 1)), mx], CAPTION, 2)
		y += 34
		for l in self.wrap("The arena is quiet. Press Start and the first wave appears in the center of the room.", W - 40):
			if _vis(y, 14):
				label_c(W * 0.5, y, l, GREY)
			y += 15
		y += 6
		_btn(W * 0.5 - 60, y, 120, 30, "Start", "start")
		y += 36
	else:
		if _vis(y, 30):
			Kit.big_c(self, W * 0.5, y, "Level %d / %d" % [Kit.num(d.get("level", 1)), mx], CAPTION, 2)
		y += 34
		if _vis(y, 14):
			label_c(W * 0.5, y, fit(_run_line(), W - 30), GREY)
		y += 20
	y += 6
	var pct := _run_pct()
	if _vis(y, 14):
		gauge(20, y, W - 90, 14, pct / 100.0, f[1])
		label(W - 62, y, "%d%%" % int(pct), TEXT)
	y += 24
	y = _pot_card(y)
	y += 6
	if _vis(y, 30):
		Kit.button_red(self, W * 0.5 - 90, y, 180, 30, "Leave the challenge", "leave")
	y += 36
	return y


# ---------------------------------------------------------------------- taps

func on_act(a: Dictionary) -> Dictionary:
	var id := str(a.get("id", ""))
	if id != "sell":
		confirm_sell = false if id != "none" else confirm_sell
	if id != "reset":
		confirm_reset = false if id != "none" else confirm_reset
	match id:
		"enter":
			send("_bbsdaily;enter;%d" % int(a.get("d", 0)))
		"start":
			send("_bbsdaily;start")
		"leave":
			send("_bbsdaily;leave")
		"strip":
			strip = true
		"unstrip":
			strip = false
		"claim":
			send("_bbsdaily;claim")
		"sell":
			if confirm_sell:
				confirm_sell = false
				send("_bbsdaily;sellall")
			else:
				confirm_sell = true
		"reset":
			if confirm_reset:
				confirm_reset = false
				send("_bbsdaily;reset")
			else:
				confirm_reset = true
		"pot_toggle":
			if pot != null:
				pot = null
				pot_sel = -1
			else:
				_open_pot()
		"cat":
			pot_cat = int(a.get("c", 0))
			pot_page = 0
			pot_sel = -1
		"page":
			pot_page = int(a.get("p", 0))
			pot_sel = -1
		"pot_pick":
			var pid := int(a.get("id", 0))
			pot_sel = -1 if pot_sel == pid else pid
		"claimone":
			send("_bbsdaily;claimone;%d" % int(a.get("id", 0)))
			pot_sel = -1
	return {}
