extends "res://ui/rwnd.gd"
##
## Tasks / Achievements (desktop AchievementsWnd, Ultralight view 150,
## TasksBoard.java): the daily, weekly and one-time account tasks with their
## Claim buttons, plus the static Info tab - in the retail Quest window look.
##
## Server: window.l2tasks({daily, weekly, once, notice?}) repaints all of it;
## we send _bbstasks;open on show, _bbstasks;claim;<id>, _bbstasks;close on
## hide. L2CR_OPEN_TASKS toggles the window; L2CR_TASK_NOTICE (a task done,
## not claimed) turns it into a small blinking corner toast whose tap opens
## the full window (the desktop's blinking quest-icon corner button).
##
## Test flags: --tasks-test=claim (claims the first claimable task) or
## --tasks-test=toast (shows the toast as if L2CR_TASK_NOTICE came).

const Kit := preload("res://ui/games/kit.gd")

const TABS := ["Daily", "Weekly", "One-Time", "Info"]
const KEYS := ["daily", "weekly", "once", "info"]
const ROW := 42.0
const LIST_Y := 64.0
const TOAST_W := 236.0
const TOAST_H := 46.0

const INFO := [
	["Everything counts per account", "Progress is shared by every character on your account, not tracked per character. Play whichever character you like - it all adds up to the same task."],
	["Daily tasks", "Daily tasks reset every day at midnight (server time). Progress and any reward you have not claimed are lost at reset, so claim before you log off."],
	["Weekly tasks", "Your week is your own: it runs for 7 days starting from the day your account was created, then repeats. It does not follow the calendar week, so your reset day may differ from that of other players. Devoted is the exception: it counts any 7 days in a row, whenever you start, and a new streak begins after each claim."],
	["One-time tasks", "One-time tasks never reset - each is claimed once and stays claimed. Many come in steps: only the step you are working on is shown, and the next one appears once you have claimed the current reward."],
	["Go Live", "The daily streaming task counts only the minutes your character is actually live on the stream server - open the Live Stream window (.stream) and press Go Live. Thirty minutes in a day earns a Vote Coin; the minutes do not need to be in one session."],
	["Claiming rewards", "Nothing is given automatically. When a task reaches its goal, its Claim button lights up - press it to receive the reward. Each task can be claimed once per day (or once per week for weekly tasks)."],
	["One claim per computer", "Each reward can be claimed once per account and once per computer. If another account has already claimed a task on this computer, the task shows Blocked instead of Claim - tap it to see why. Daily tasks free up at the next daily reset and weekly tasks the following week; one-time rewards stay claimed."],
	["Completion alerts", "When a task is finished and still unclaimed, the quest icon in the corner of the screen starts blinking. Tap it to jump straight here. You also get the reminder shortly after logging in."],
	["Reading a task", "Tap a task name to see what it asks for, and tap its reward to see exactly what you get. The bar shows how far along you are."],
]

var plates = null             # nameplates.gd (set by rw_registry)
var state: Variant = null     # the last l2tasks payload (Dictionary) or null
var notice := ""
var tip := ""
var toast := false            # drawn as the small corner toast instead
var _toast_since := 0
var _open_ms := 0
var _retried := false
var _test_done := false


func _init() -> void:
	key = "tasks"
	title = "Achievements"
	W = 440.0
	H = 392.0
	ul_ids = [150]
	menu_label = "Achievements"


# ------------------------------------------------------------- lifecycle

func show_window() -> void:
	var was := open and not toast
	toast = false
	open = true
	if not was:
		tab = 0
		scroll = 0.0
		state = null
		notice = ""
		tip = ""
		_open_ms = Time.get_ticks_msec()
		_retried = false
		send("_bbstasks;open")
	_test_hook()


func close() -> void:
	var was_full := open and not toast
	super.close()
	toast = false
	if was_full:
		send("_bbstasks;close")
	state = null
	notice = ""
	tip = ""
	tab = 0
	scroll = 0.0


func _raise() -> void:
	if plates != null:
		plates.raise("rw:" + key)


func show_toast() -> void:
	if open and not toast:
		return
	toast = true
	open = true
	_toast_since = Time.get_ticks_msec()
	_raise()


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_TASKS":
			if open and not toast:
				close()
			else:
				show_window()
				_raise()
			return true
		"L2CR_CLOSE_TASKS":
			if open:
				close()
			return true
		"L2CR_TASK_NOTICE":
			if open and not toast:
				send("_bbstasks;open")      # already looking: just refresh
			else:
				show_toast()
			return true
	return false


func on_call(name: String, arg: Variant) -> void:
	if name != "l2tasks" or not (arg is Dictionary):
		return
	if not open or toast:
		return                       # the desktop drops it while hidden
	var first_payload: bool = state == null
	state = arg
	# First payload after an open: if this tab is empty, start on the first tab that has tasks
	# (L2 Aether has only one-time tasks so far; same rule as the desktop page).
	if first_payload and tab < 3 and (arg.get(KEYS[tab], []) as Array).is_empty():
		for i in 3:
			if not (arg.get(KEYS[i], []) as Array).is_empty():
				tab = i
				break
	notice = str(arg.get("notice", "")) if arg.get("notice") != null else ""
	tip = ""
	if Kit.arg("tasks-test") == "claim" and not _test_done:
		_test_done = true
		for k in ["daily", "weekly", "once"]:
			for t in arg.get(k, []):
				if _claimable(t):
					send("_bbstasks;claim;" + str(t["id"]))
					return
		print("[tasks] test: nothing claimable")


func _test_hook() -> void:
	if Kit.arg("tasks-test") == "toast" and not _test_done and world != null:
		_test_done = true
		close()
		world.get_tree().create_timer(1.0).timeout.connect(func() -> void: on_token("L2CR_TASK_NOTICE"))


# ------------------------------------------------------------------ data

static func counts(cur: int, goal: int) -> String:
	if goal >= 1000000:
		return _short(cur, 1000000.0, "M") + "/" + _short(goal, 1000000.0, "M")
	if goal >= 10000:
		return _short(cur, 1000.0, "K") + "/" + _short(goal, 1000.0, "K")
	return "%d/%d" % [cur, goal]


static func _short(n: int, div: float, suffix: String) -> String:
	var v := n / div
	if v >= 10.0:
		return str(roundi(v)) + suffix
	var r := roundf(v * 10.0) / 10.0
	return (str(int(r)) if r == floorf(r) else "%.1f" % r) + suffix


static func _claimable(t: Dictionary) -> bool:
	var goal := Kit.num(t.get("goal", 0))
	var blocked = t.get("blocked")
	return not Kit.flag(t.get("claimed", false)) and (blocked == null or str(blocked) == "") 		and goal > 0 and Kit.num(t.get("cur", 0)) >= goal


func _list() -> Array:
	if not (state is Dictionary) or tab >= 3:
		return []
	var l = state.get(KEYS[tab], [])
	return l if l is Array else []


# ------------------------------------------------------------------ draw

func rect(screen: Vector2) -> Rect2:
	if toast:
		var u: float = hw.u
		return Rect2(Vector2(screen.x - (TOAST_W + 10.0) * u, 150.0 * u).floor(), Vector2(TOAST_W, TOAST_H) * u)
	return super.rect(screen)


func title_rect(screen: Vector2) -> Rect2:
	if toast:
		return Rect2()
	return super.title_rect(screen)


func scroll_area() -> Rect2:
	if toast:
		return Rect2()
	return Rect2(10, LIST_Y, W - 20, H - LIST_Y - 12)


func draw(screen: Vector2) -> void:
	if not toast:
		super.draw(screen)
		return
	_hits = []
	if not open:
		return
	var r := rect(screen)
	_o = r.position
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var blink := int((Time.get_ticks_msec() - _toast_since) / 500) % 2 == 0
	var ic := Kit.icon("etc_quest_account_reward_i00")
	var frame_t := UI.tex(CT + "ItemWindow_DF_Frame")
	if frame_t != null:
		hw.ci.draw_texture_rect(frame_t, at(6, 6, 34, 34), false)
	if ic != null:
		hw.ci.draw_texture_rect(ic, at(7, 7, 32, 32), false, Color(1, 1, 1, 1.0 if blink else 0.45))
	if blink:
		hw.ci.draw_rect(at(6, 6, 34, 34), Color8(255, 221, 102, 200), false, 1.0)
	label(46, 7, "Daily task completed.", YELLOW)
	label(46, 24, "Tap to claim your reward.", TEXT)
	_hit(r, "toast_open")
	var x := Rect2(_o + Vector2(TOAST_W - 20, 2) * hw.u, Vector2(18, 18) * hw.u)
	var xt := UI.tex(CT + "frames_df_btn_close")
	if xt != null:
		hw.ci.draw_texture_rect(xt, Rect2(x.position + Vector2(2, 2) * hw.u, Vector2(12, 12) * hw.u), false)
	_hit(x, "toast_dismiss")


func draw_body(_o2: Vector2) -> void:
	# A payload that never came: one retry (the flood protector can eat a send).
	if state == null and not _retried and Time.get_ticks_msec() - _open_ms > 1500:
		_retried = true
		send("_bbstasks;open")
	tabs(10, 36, TABS, 74.0)
	if state is Dictionary:
		var daily: Array = state.get("daily", [])
		var done := 0
		for t in daily:
			if t is Dictionary and Kit.flag(t.get("claimed", false)):
				done += 1
		label_r(W - 14, 41, "%d/%d daily done" % [done, daily.size()], GOLD)
	tab_page(8, 58, W - 16, H - 66)
	var area := scroll_area()
	var y0 := area.position.y
	var y1 := area.end.y
	if tab == 3:
		_draw_info(y0, y1)
	elif state == null:
		scroll_max = 0.0
		label_c(W * 0.5, y0 + 40, "Loading...", DIM)
	else:
		var list := _list()
		if list.is_empty():
			scroll_max = 0.0
			label_c(W * 0.5, y0 + 40, ["No daily tasks available.", "No weekly tasks yet. Check back soon.",
				"No one-time tasks yet. Check back soon."][tab], DIM)
		else:
			scroll_max = maxf(list.size() * ROW - (y1 - y0), 0.0)
			scroll = clampf(scroll, 0.0, scroll_max)
			for i in list.size():
				var y := y0 + i * ROW - scroll
				if y + ROW <= y0 or y >= y1:
					continue
				if y < y0 - 0.5 or y + ROW > y1 + 0.5:
					continue
				if list[i] is Dictionary:
					_row(list[i], y)
			_scrollbar(area, list.size() * ROW)
	# Bottom strip: a tapped tooltip, else the claim result.
	var strip := tip if tip != "" else (notice if tab != 3 else "")
	if strip != "":
		var lines: PackedStringArray = self.wrap(strip, W - 44)
		var h := 10.0 + lines.size() * 15.0
		var sy := H - 14 - h
		hw.split9(CT + "Windows_DF_TooltipBG", at(14, sy, W - 28, h), [4, 12, 16], [4, 12, 16])
		for i in lines.size():
			label(22, sy + 5 + i * 15, lines[i], TEXT if tip != "" else YELLOW)
		_hit(at(14, sy, W - 28, h), "strip")


func _row(t: Dictionary, y: float) -> void:
	var claimed := Kit.flag(t.get("claimed", false))
	var blocked := "" if claimed or t.get("blocked") == null else str(t.get("blocked"))
	var goal := Kit.num(t.get("goal", 0))
	var cur := mini(Kit.num(t.get("cur", 0)), goal) if goal > 0 else Kit.num(t.get("cur", 0))
	var complete := goal > 0 and cur >= goal
	var dim := claimed or blocked != ""
	var mod := Color(1, 1, 1, 0.45) if dim else Color(1, 1, 1, 1)
	if complete and not dim:
		highlight(12, y + 1, W - 24, ROW - 2)
	# Icon in a slot frame.
	var ic := Kit.icon(str(t.get("icon", "")))
	var ft := UI.tex(CT + "ItemWindow_DF_Frame")
	if ft != null:
		hw.ci.draw_texture_rect(ft, at(15, y + 4, 34, 34), false)
	if ic != null:
		hw.ci.draw_texture_rect(ic, at(16, y + 5, 32, 32), false, mod)
	# Name (tap = description) and the progress bar.
	var nx := 56.0
	var nw := 176.0
	label(nx, y + 5, fit(str(t.get("name", "")), nw), DIM if dim else TEXT)
	_hit(at(nx - 4, y + 1, nw + 4, 20), "tip", {"text": str(t.get("desc", ""))})
	var frac := float(cur) / float(goal) if goal > 0 else 0.0
	hw._gauge_bars(_o, Rect2(nx, y + 24, 112, 12), "EXP" if complete else "CP", frac)
	label(nx + 116, y + 23, counts(Kit.num(t.get("cur", 0)) if goal <= 0 else cur, goal), GREY if not complete else GREEN)
	# Reward chip (tap = the full reward).
	var rx := 240.0
	var rw := W - 92 - rx
	var ri := str(t.get("rewardIcon", ""))
	if ri != "":
		var rt := Kit.icon(ri)
		if rt != null:
			hw.ci.draw_texture_rect(rt, at(rx, y + 9, 24, 24), false, mod)
	var rs := str(t.get("rewardShort", "")) if str(t.get("rewardShort", "")) != "" else str(t.get("reward", ""))
	label(rx + 28, y + 14, fit(rs, rw - 30), GOLD if not dim else DIM)
	_hit(at(rx - 2, y + 2, rw, ROW - 4), "tip", {"text": "Reward: " + str(t.get("reward", ""))})
	# State cell.
	var bx := W - 86
	if claimed:
		label_c(bx + 35, y + 14, "Claimed", DIM)
	elif blocked != "":
		label_c(bx + 35, y + 14, "Blocked", RED)
		_hit(at(bx, y + 4, 70, ROW - 8), "tip", {"text": blocked})
	else:
		button(bx, y + 8, 70, 26, "Claim", "claim", complete, {"tid": str(t.get("id", ""))})


func _draw_info(y0: float, y1: float) -> void:
	var y := y0 + 4 - scroll
	var total := 4.0
	for s in INFO:
		var lines: PackedStringArray = self.wrap(str(s[1]), W - 52)
		if y >= y0 - 1 and y + 15 <= y1:
			label(20, y, str(s[0]), YELLOW)
		y += 17
		for l in lines:
			if y >= y0 - 1 and y + 15 <= y1:
				label(26, y, l, TEXT)
			y += 15
		y += 8
		total += 25 + lines.size() * 15
	scroll_max = maxf(total - (y1 - y0), 0.0)
	_scrollbar(Rect2(10, y0, W - 20, y1 - y0), total)


func _scrollbar(area: Rect2, content: float) -> void:
	if content <= area.size.y + 1.0:
		return
	var track := Rect2(area.end.x - 6, area.position.y + 2, 4, area.size.y - 4)
	hw.ci.draw_rect(at(track.position.x, track.position.y, track.size.x, track.size.y), Color(0, 0, 0, 0.4), true)
	var h := maxf(track.size.y * area.size.y / content, 16.0)
	var t := (track.size.y - h) * (scroll / maxf(content - area.size.y, 1.0))
	hw.ci.draw_rect(at(track.position.x, track.position.y + t, track.size.x, h), Color8(176, 155, 121, 200), true)


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"toast_open":
			toast = false
			open = false
			show_window()
			_raise()
		"toast_dismiss":
			toast = false
			open = false
		"tip":
			var t := str(a.get("text", ""))
			tip = "" if tip == t else t
		"strip":
			if tip != "":
				tip = ""
			else:
				notice = ""
		"claim":
			tip = ""
			send("_bbstasks;claim;" + str(a.get("tid", "")))
	return {}


func act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "tab":
		tip = ""
	return super.act(a)
