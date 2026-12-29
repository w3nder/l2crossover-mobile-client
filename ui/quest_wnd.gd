extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The quest journal (the desktop's QuestTreeWnd and its drawer
## QuestTreeDrawerWnd), the location marker of its "Location" box and the
## quest-mark button (QuestBtnWnd). Spec: mobile_client/docs_quest_spec.md
## (live interface.xdat + the scripts + the server's quest packets); data:
## ui/quests.json and ui/quests/<id / 100>.json (converter/quest_export.py,
## retail questname-e).
##
## Journal (272 x 444): five tabs by the quest's category (Single, Repeat,
## Epic, Transfer, Special), "Accepted Quest (n/40)", a tree - quest rows
## (+/- and the name; one expanded at a time) with their journal steps under
## them (the step name, "(Done)" on all but the current one) - the Location
## box and Detailed Info. The list comes with QuestList (0x86), asked for
## (RequestQuestList 0x62) on every open.
##
## Drawer (272 x 421, docked at the journal's right): the step's name, level
## range, type, its journal text, the goals ("(have/need)" from the
## inventory - the desktop shows only the need) and the rewards, Abort Quest
## (confirm, RequestQuestAbort 0x63) and Close. Notification / Cancel put
## the quest on the Quest Alerts tracker (QuestAlarmWnd) or take it off.
##
## Quest Alerts: up to 5 quests, each with its current step's goals as
## "- item (have/need)" (grey once reached), at the screen's right. A quest
## joins by itself when one of its goal items or kill counts changes, unless
## "Cancel Auto-Notify" is ticked (saved in user://settings.cfg). A tap on a
## quest's name opens the journal on it; the x clears the tracker.
##
## Location: a marker over the expanded quest's current target (questname
## target_loc / entity_name) with its name, or an arrow at the
## screen edge toward it. Quest mark: ExShowQuestMark (FE:21) shows the
## scroll button above the menu; a tap opens the journal on that quest.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const W := 272.0
const H := 444.0
const DW := 272.0
const DH := 421.0
const QROW := 18.0      # a quest row (the desktop's is 16: a little more for fingers)
const SROW := 24.0      # a journal step row
const VIEW := Rect2(10, 79, 243, 290)   # the tree's viewport, window-local
const TABS := ["Single", "Repeat", "Epic", "Transfer", "Special"]
const TYPES := ["One-time", "Repeatable", "Epic Quest", "Job Change Quest", "Special Quest"]
const MAX := 40
const LABEL := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const STEP := Color8(170, 170, 170)
const TAN := Color8(175, 152, 120)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const STRIPE := Color8(60, 59, 60, 102)
## Drawer boxes that scroll under a finger (window-local).
const DESC_SMALL := Rect2(10, 72, 245, 82)
const DESC_LARGE := Rect2(10, 72, 245, 184)
const GOALS := Rect2(10, 179, 252, 77)
const REWARDS := Rect2(10, 279, 252, 77)

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var open := false
var pos := Vector2(-1, -1)       # the journal's screen position; -1: not placed
var tab := 0
var list: Array = []             # [{id, steps: [1, 2, ...]}], packet order, known quests only
var expanded := {}               # tab -> expanded quest id
var sel := {}                    # {"id", "step"}: the step the drawer shows
var drawer := false
var scroll := [0.0, 0.0, 0.0, 0.0, 0.0]
var dscroll := {"desc": 0.0, "goal": 0.0, "reward": 0.0}
var show_loc := true             # the "Location" box (checked on every load, as the desktop)
var confirm := {}                # {"text", "id"} - id -1: a notice with OK only
var mark_id := -1                # ExShowQuestMark's quest: the button above the menu
var mark_since := 0
var target := {}                 # {"name", "loc": Vector3 (L2)} - the Location marker
var external := false            # target came from outside the journal (see _update_target)
var inv: Dictionary = {}         # main.gd's inventory (goal counts)
var kills := {}                  # quest id -> {npc id: count} (ExQuestNpcLogList)
var alerts: Array = []           # the Quest Alerts tracker's quest ids (5 at most)
var auto_off := false            # "Cancel Auto-Notify"
var _auto_loaded := false
var pressed := ""                # what was just tapped (its highlight)
var pressed_until := 0

static var _quests := {}
static var _steps := {}          # id / 100 -> {id: {step: [...]}}


# ------------------------------------------------------------------ data

static func quest(id: int) -> Array:
	if _quests.is_empty():
		var f := FileAccess.open("res://ui/quests.json", FileAccess.READ)
		if f != null:
			var d = JSON.parse_string(f.get_as_text())
			if typeof(d) == TYPE_DICTIONARY:
				_quests = d
	return _quests.get(str(id), [])


## [sub_name, desc, [[goal_id, goal_num, npc_name]...], [x, y, z] or null, entity_name]
static func step(id: int, level: int) -> Array:
	var k := id / 100
	if not _steps.has(k):
		_steps[k] = {}
		var f := FileAccess.open("res://ui/quests/%d.json" % k, FileAccess.READ)
		if f != null:
			var d = JSON.parse_string(f.get_as_text())
			if typeof(d) == TYPE_DICTIONARY:
				_steps[k] = d
	var q: Dictionary = _steps[k].get(str(id), {})
	return q.get(str(level), [])


static func tab_of(id: int) -> int:
	var q := quest(id)
	return clampi(int(q[1]), 0, 4) if q.size() > 1 else 0


## QuestList: the quests, their steps decoded (net). Unknown ids are left
## out (the desktop inserts nothing for them and does not count them).
func set_list(quests: Array) -> void:
	list = []
	for q in quests:
		var id := int(q["id"])
		var steps: Array = q["steps"]
		if steps.is_empty() or quest(id).is_empty():
			continue
		list.append({"id": id, "steps": steps})
	# The expanded quests and the selection survive a refresh while their
	# quest is still there (saveExpandedNode).
	for t in expanded.keys():
		if _entry(int(expanded[t])).is_empty():
			expanded.erase(t)
	if not sel.is_empty():
		var e := _entry(int(sel["id"]))
		if e.is_empty():
			sel = {}
			drawer = false
		elif not (e["steps"] as Array).has(int(sel["step"])):
			sel["step"] = int((e["steps"] as Array).back())
	# The tracker keeps only quests still in the journal.
	alerts = alerts.filter(func(a): return not _entry(int(a)).is_empty())
	_update_target(false)


func _entry(id: int) -> Dictionary:
	for e in list:
		if int(e["id"]) == id:
			return e
	return {}


func count() -> int:
	var n := 0
	for e in list:
		if tab_of(int(e["id"])) != 4:
			n += 1
	return n


## ExShowQuestMark: the scroll button above the menu.
func mark(id: int) -> void:
	mark_id = id
	mark_since = Time.get_ticks_msec()


## Open on a quest (the quest-mark button, EV_QuestSetCurrentID): its tab,
## expanded, the drawer on its current step.
func show_quest(id: int) -> void:
	open = true
	var e := _entry(id)
	tab = tab_of(id)
	expanded[tab] = id
	if not e.is_empty():
		sel = {"id": id, "step": int((e["steps"] as Array).back())}
		drawer = true
	_update_target()


# ---------------------------------------------------------- Quest Alerts

const ALERT_MAX := 5
const ALERT_W := 213.0
var alerts_top := 0.0            # nameplates.gd: under the party window when it is at the right

func _load_auto() -> void:
	if _auto_loaded:
		return
	_auto_loaded = true
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") == OK:
		auto_off = bool(cfg.get_value("ui", "quest_auto_off", false))


func _save_auto() -> void:
	var cfg := ConfigFile.new()
	cfg.load("user://settings.cfg")
	cfg.set_value("ui", "quest_auto_off", auto_off)
	cfg.save("user://settings.cfg")


## The current step's goals of a quest in the journal.
func goals_of(id: int) -> Array:
	var e := _entry(id)
	if e.is_empty():
		return []
	var s: Array = step(id, int((e["steps"] as Array).back()))
	return s[2] if s.size() > 2 else []


## On the tracker; false when it is full (the caller says so).
func alert_add(id: int) -> bool:
	if alerts.has(id):
		return true
	if alerts.size() >= ALERT_MAX:
		return false
	alerts.append(id)
	return true


## A goal item's count changed (InventoryUpdate): its quest joins the
## tracker by itself (EV_InventoryUpdateItem), unless auto-notify is off.
func item_changed(item_id: int, count_now: int) -> void:
	_load_auto()
	if auto_off or count_now <= 0:
		return
	for e in list:
		var id := int(e["id"])
		for g in goals_of(id):
			if int(g[0]) == item_id:
				alert_add(id)


## A kill count arrived (ExQuestNpcLogList).
func killed(id: int) -> void:
	_load_auto()
	if not auto_off:
		alert_add(id)


## [[text, count text, reached]] for a tracked quest's goals.
func _alert_lines(id: int) -> Array:
	var out := []
	for g in goals_of(id):
		var gid := int(g[0])
		var need := int(g[1])
		var have := 0
		var name := ""
		if gid > 1000000:
			name = "- %s Handle" % str(g[2])
			have = int((kills.get(id, {}) as Dictionary).get(gid - 1000000, 0))
		else:
			name = "- " + str(InventoryWnd.item_info(gid)[0])
			for it in inv.values():
				if int(it["item_id"]) == gid:
					have += int(it["count"])
		var cnt := "(%d/%d)" % [have, need] if need >= 1 else "(%d)" % have
		out.append([name, cnt, need > 0 and have >= need])
		if out.size() >= 5:
			break
	return out


func alerts_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var h := 9.0
	for id in alerts:
		h += 18.0 * (1 + _alert_lines(int(id)).size()) + 10.0
	var y := alerts_top if alerts_top > 0.0 else 64.0 * u
	return Rect2(Vector2(screen.x - (ALERT_W + 10.0) * u, y), Vector2(ALERT_W, h) * u)


func _draw_alerts(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := alerts_rect(screen)
	var o := r.position
	hw.split9(CT + "Windows_DF_Drawer_Bg", r, [4, 58, 64], [4, 58, 64])
	var x := UI.tex(CT + "frames_df_btn_close")
	if x != null:
		ci.draw_texture_rect(x, Rect2(o + Vector2(ALERT_W - 22, 7) * u, Vector2(15, 15) * u), false)
	var fs: int = hw.font.px(u)
	var y := 9.0
	for id in alerts:
		hw.label(o, 9, y, _fit(str(quest(int(id))[0]), ALERT_W - 36.0, fs), TAN)
		y += 18.0
		for line in _alert_lines(int(id)):
			var c := Color8(135, 135, 135) if line[2] else Color8(250, 250, 250)
			var nm := _fit(str(line[0]), 140.0, fs)
			hw.label(o, 15, y, nm, c)
			hw.label(o, 15 + hw.font.width(nm, fs) / u + 3.0, y, str(line[1]), c)
			y += 18.0
		y += 10.0


func _alert_hits(screen: Vector2) -> Array:
	var u: float = hw.u
	var r := alerts_rect(screen)
	var out := [[r, {"kind": "swallow"}]]
	var y := 9.0
	for id in alerts:
		var n := 1 + _alert_lines(int(id)).size()
		out.append([Rect2(r.position + Vector2(0, y - 3) * u, Vector2(ALERT_W - 30, 18.0 * n + 6) * u),
			{"kind": "qw_alert", "id": int(id)}])
		y += 18.0 * n + 10.0
	out.append([Rect2(r.position + Vector2(ALERT_W - 30, 0) * u, Vector2(30, 30) * u), {"kind": "qw_alert_close"}])
	return out


# -------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(maxf(screen.x * 0.5 - (W + DW) * u * 0.5, 0.0)),
			floorf(maxf((screen.y - H * u) * 0.5, 0.0)))
	return Rect2(pos, Vector2(W, H) * u)


## The drawer docks at the journal's right; at its left when that side has
## no room.
func drawer_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var r := rect(screen)
	var x := r.end.x
	if x + DW * u > screen.x:
		x = r.position.x - DW * u
	return Rect2(Vector2(x, r.position.y + (H - DH) * u), Vector2(DW, DH) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func view_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func _local(screen: Vector2, r: Rect2) -> Rect2:
	return Rect2(rect(screen).position + r.position * hw.u, r.size * hw.u)


func _dlocal(screen: Vector2, r: Rect2) -> Rect2:
	return Rect2(drawer_rect(screen).position + r.position * hw.u, r.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func mark_rect(screen: Vector2) -> Rect2:
	var m: Rect2 = hw.menu_rect(screen)
	var u: float = hw.u
	return Rect2(Vector2(m.end.x - (50.0 + 32.0) * u, m.position.y - (7.0 + 32.0) * u), Vector2(32, 32) * u)


## The rows of the open tab: [kind "q"/"s", quest id, step, y, h].
func _rows() -> Array:
	var out := []
	var y := 0.0
	for e in list:
		var id := int(e["id"])
		if tab_of(id) != tab:
			continue
		out.append(["q", id, 0, y, QROW])
		y += QROW
		if int(expanded.get(tab, -1)) == id:
			for s in e["steps"]:
				out.append(["s", id, int(s), y, SROW])
				y += SROW
	return out


func _content_h() -> float:
	var rows := _rows()
	if rows.is_empty():
		return 0.0
	var last: Array = rows.back()
	return float(last[3]) + float(last[4])


func scroll_by(px: float) -> void:
	scroll[tab] = clampf(float(scroll[tab]) + px / hw.u, 0.0, maxf(_content_h() - VIEW.size.y, 0.0))


## What a finger put down at `p` drags: "move" (the title bar), "tree", a
## drawer box ("desc", "goal", "reward"), or "".
func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open or not confirm.is_empty():
		return ""
	if drawer and not sel.is_empty() and drawer_rect(screen).has_point(p):
		var goals := _goals()
		var small := _small(goals)
		if _dlocal(screen, DESC_SMALL if small else DESC_LARGE).has_point(p):
			return "desc"
		if small and _dlocal(screen, GOALS).has_point(p):
			return "goal"
		if _dlocal(screen, REWARDS).has_point(p):
			return "reward"
		return ""
	if title_rect(screen).has_point(p):
		return "move"
	if view_rect(screen).has_point(p):
		return "tree"
	return ""


func drag(screen: Vector2, kind: String, d: Vector2) -> void:
	match kind:
		"move":
			move_by(screen, d)
		"tree":
			scroll_by(-d.y)
		"desc", "goal", "reward":
			dscroll[kind] = maxf(float(dscroll[kind]) - d.y / hw.u, 0.0)


# ------------------------------------------------------------------ taps

func hits(screen: Vector2) -> Array:
	var u: float = hw.u
	var out := []
	if not alerts.is_empty():
		out.append_array(_alert_hits(screen))
	if mark_id >= 0 and not open:
		out.append([mark_rect(screen).grow(6.0 * u), {"kind": "qw_mark"}])
	if not open:
		return out
	out.append([rect(screen), {"kind": "swallow"}])
	for i in 5:
		out.append([_local(screen, Rect2(9 + 51 * i, 31, 51, 23)), {"kind": "qw_tab", "tab": i}])
	var vr := view_rect(screen)
	var rows := _rows()
	for i in rows.size():
		var row: Array = rows[i]
		var r := Rect2(vr.position + Vector2(0, float(row[3]) - float(scroll[tab])) * u,
			Vector2(VIEW.size.x, float(row[4])) * u)
		if vr.intersects(r):
			out.append([r.intersection(vr), {"kind": "qw_row", "row": i}])
	out.append([_local(screen, Rect2(160, 385, 110, 24)), {"kind": "qw_loc"}])
	out.append([_local(screen, Rect2(8, 385, 145, 24)), {"kind": "qw_auto"}])
	out.append([_local(screen, Rect2(86, 411, 100, 27)), {"kind": "qw_info"}])
	out.append([_local(screen, Rect2(W - 30, 2, 28, 28)), {"kind": "qw_close"}])
	if drawer and not sel.is_empty():
		out.append([drawer_rect(screen), {"kind": "swallow"}])
		var sid := int(sel["id"])
		if not alerts.has(sid) and not goals_of(sid).is_empty():
			out.append([_dlocal(screen, Rect2(50, 359, 86, 27)), {"kind": "qw_alarm_add"}])
		if alerts.has(sid):
			out.append([_dlocal(screen, Rect2(137, 359, 86, 27)), {"kind": "qw_alarm_del"}])
		out.append([_dlocal(screen, Rect2(50, 386, 86, 27)), {"kind": "qw_abort"}])
		out.append([_dlocal(screen, Rect2(137, 386, 86, 27)), {"kind": "qw_dclose"}])
	if not confirm.is_empty():
		out.append([Rect2(Vector2.ZERO, screen), {"kind": "swallow"}])
		var cr := _confirm_rect(screen)
		if int(confirm["id"]) < 0:
			out.append([Rect2(cr.position + Vector2(90, 72) * u, Vector2(80, 24) * u).grow(4.0 * u), {"kind": "qw_cancel"}])
		else:
			out.append([Rect2(cr.position + Vector2(40, 72) * u, Vector2(80, 24) * u).grow(4.0 * u), {"kind": "qw_ok"}])
			out.append([Rect2(cr.position + Vector2(140, 72) * u, Vector2(80, 24) * u).grow(4.0 * u), {"kind": "qw_cancel"}])
	return out


## A tap on one of this window's hits; net for the abort.
func act(a: Dictionary, net: Node) -> void:
	pressed = str(a["kind"]) + str(a.get("row", a.get("tab", "")))
	pressed_until = Time.get_ticks_msec() + 300
	match str(a["kind"]):
		"qw_mark":
			var id := mark_id
			mark_id = -1
			show_quest(id)
			if net != null:
				net.send_quest_list()
		"qw_tab":
			tab = int(a["tab"])
			_update_target()
		"qw_row":
			var rows := _rows()
			var i := int(a["row"])
			if i >= rows.size():
				return
			var row: Array = rows[i]
			var id := int(row[1])
			var e := _entry(id)
			if str(row[0]) == "q":
				# The +/- or the name: expand it (the others close), or close
				# it; the drawer on its current step.
				if int(expanded.get(tab, -1)) == id:
					expanded.erase(tab)
				else:
					expanded[tab] = id
					sel = {"id": id, "step": int((e["steps"] as Array).back())}
					drawer = true
			else:
				expanded[tab] = id
				sel = {"id": id, "step": int(row[2])}
				drawer = true
			dscroll = {"desc": 0.0, "goal": 0.0, "reward": 0.0}
			_update_target()
		"qw_loc":
			show_loc = not show_loc
			_update_target()
		"qw_auto":
			_load_auto()
			auto_off = not auto_off
			_save_auto()
		"qw_alarm_add":
			if not alert_add(int(sel["id"])):
				confirm = {"text": "You can no longer add a quest to the Quest Alerts.", "id": -1}
		"qw_alarm_del":
			alerts.erase(int(sel["id"]))
		"qw_alert":
			show_quest(int(a["id"]))
		"qw_alert_close":
			alerts = []
		"qw_info":
			var id := int(expanded.get(tab, -1))
			if sel.is_empty() and id >= 0:
				sel = {"id": id, "step": int((_entry(id)["steps"] as Array).back())}
			drawer = not sel.is_empty()
			_update_target()
		"qw_close":
			open = false
			drawer = false
		"qw_dclose":
			drawer = false
		"qw_abort":
			var id := int(expanded.get(tab, -1))
			if id < 0:
				confirm = {"text": "Please select the quest you wish to abort.", "id": -1}
			else:
				confirm = {"text": "Do you wish to stop the currently selected \"%s\" quest?" % str(quest(id)[0]),
					"id": id}
		"qw_ok":
			var id := int(confirm.get("id", -1))
			confirm = {}
			if id >= 0 and net != null:
				net.send_quest_abort(id)
				alerts.erase(id)
				list = list.filter(func(e): return int(e["id"]) != id)
				expanded.erase(tab)
				sel = {}
				drawer = false
				_update_target()
		"qw_cancel":
			confirm = {}


## The Location marker: the expanded quest's current step, while the box is
## checked and the step has a target.
func _update_target(by_hand := true) -> void:
	# A target set from outside (the Adventurer's quest list, the tutorial's
	# radar) outlives the server's list refreshes; a pick in the journal
	# replaces it.
	if external and not by_hand:
		return
	external = false
	target = {}
	var id := int(expanded.get(tab, -1))
	if not show_loc or id < 0:
		return
	var e := _entry(id)
	if e.is_empty():
		return
	var s := step(id, int((e["steps"] as Array).back()))
	if s.size() < 5 or s[3] == null or str(s[4]) == "":
		return
	var loc: Array = s[3]
	target = {"name": str(s[4]), "loc": Vector3(float(loc[0]), float(loc[1]), float(loc[2]))}


# ------------------------------------------------------------------ draw

func draw(screen: Vector2) -> void:
	if not alerts.is_empty():
		_draw_alerts(screen)
	if mark_id >= 0 and not open:
		_draw_mark(screen)
	if not open:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := rect(screen).position
	hw.frame(o, W, H, "Quest")
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(1, 31) * u, Vector2(270, 347) * u), [9, 25, 32], [24, 33, 64])
	var tt := UI.tex(CT + "Tab_DF_Tab_Selected")
	var tu := UI.tex(CT + "Tab_DF_Tab_Unselected")
	for i in 5:
		var t: Texture2D = tt if i == tab else tu
		var p := o + Vector2(9 + 51 * i, 31) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(35, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(43, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, 9 + 51 * i + 25.5, 36, TABS[i], LABEL if i == tab else GREY)
	hw.label(o, 11, 60, "Accepted Quest", LABEL)
	if tab != 4:
		hw.label_r(o, 262, 60, "(%d/%d)" % [count(), MAX], TAN)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(7, 76) * u, Vector2(257, 295) * u), [2, 6, 8], [2, 6, 8])
	_draw_tree(screen, o)
	# Location box, Detailed Info.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(4, 382) * u, Vector2(261, 27) * u), [2, 6, 8], [2, 6, 8])
	var cb := UI.tex("L2UI/CheckBox" + ("_checked" if show_loc else ""))
	if cb != null:
		ci.draw_texture_rect(cb, Rect2(o + Vector2(163, 389) * u, Vector2(16, 16) * u), false)
	hw.label(o, 182, 390, "Location", LABEL)
	_load_auto()
	var ab := UI.tex("L2UI/CheckBox" + ("_checked" if auto_off else ""))
	if ab != null:
		ci.draw_texture_rect(ab, Rect2(o + Vector2(12, 389) * u, Vector2(16, 16) * u), false)
	hw.label(o, 31, 390, "Cancel Auto-Notify", LABEL)
	_button(o, Rect2(86, 411, 100, 27), "Detailed Info", true, pressed == "qw_info")
	if drawer and not sel.is_empty():
		_draw_drawer(screen)
	if not confirm.is_empty():
		_draw_confirm(screen)


func _draw_tree(screen: Vector2, o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var vr := view_rect(screen)
	scroll_by(0.0)
	var sy := float(scroll[tab])
	var rows := _rows()
	if rows.is_empty():
		hw.label_c(o, VIEW.position.x + VIEW.size.x * 0.5, VIEW.position.y + 12, "No quests in progress.", GREY)
	var fs: int = hw.font.px(u)
	var down := pressed if Time.get_ticks_msec() < pressed_until else ""
	var stripe := false
	for i in rows.size():
		var row: Array = rows[i]
		var top := VIEW.position.y + float(row[3]) - sy
		var h := float(row[4])
		if top + h < VIEW.position.y or top > VIEW.end.y:
			if str(row[0]) == "s":
				stripe = not stripe
			continue
		var whole := top >= VIEW.position.y - 1.0 and top + h <= VIEW.end.y + 1.0
		var id := int(row[1])
		if down == "qw_row" + str(i):
			_fill(Rect2(o + Vector2(VIEW.position.x, top) * u, Vector2(VIEW.size.x, h) * u), vr, Color8(164, 164, 164, 60))
		if str(row[0]) == "q":
			var open_q := int(expanded.get(tab, -1)) == id
			var t := UI.tex("l2ui_ch3/QuestWnd" + ("MinusBtn" if open_q else "PlusBtn"))
			if t != null and whole:
				ci.draw_texture_rect_region(t, Rect2(o + Vector2(13, top + 1) * u, Vector2(16, 16) * u), Rect2(0, 0, 16, 16))
			if whole:
				hw.label(o, 31, top + 3, _fit(str(quest(id)[0]), 214.0, fs), Color.WHITE)
		else:
			var e := _entry(id)
			var steps: Array = e.get("steps", [])
			var n := int(row[2])
			if stripe:
				_fill(Rect2(o + Vector2(31, top) * u, Vector2(209, h) * u), vr, STRIPE)
			stripe = not stripe
			if not sel.is_empty() and int(sel["id"]) == id and int(sel["step"]) == n:
				var hl := Rect2(o + Vector2(29, top) * u, Vector2(213, h) * u)
				_fill(hl, vr, Color8(255, 238, 190, 34))
				if vr.encloses(hl):
					ci.draw_rect(hl, Color8(176, 146, 92, 200), false, maxf(1.0, roundf(u)))
			if whole:
				var s := step(id, n)
				var name := str(s[0]) if s.size() > 0 else "Step %d" % n
				var done := n != int(steps.back())
				var dw: float = hw.font.width("(Done)", fs) / u + 4.0 if done else 0.0
				name = _fit(name, 196.0 - dw, fs)
				hw.label(o, 38, top + 6, name, STEP)
				if done:
					hw.label(o, 38 + hw.font.width(name, fs) / u + 4.0, top + 6, "(Done)", TAN)
	# Where the view is.
	var total := _content_h()
	if total > VIEW.size.y:
		var track := VIEW.size.y - 8.0
		var th := maxf(track * VIEW.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * sy / (total - VIEW.size.y)
		ci.draw_rect(Rect2(vr.position + Vector2(VIEW.size.x + 3.0, 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(vr.position + Vector2(VIEW.size.x + 3.0, ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))


func _goals() -> Array:
	if sel.is_empty():
		return []
	var s: Array = step(int(sel["id"]), int(sel["step"]))
	return s[2] if s.size() > 2 else []


## The desktop's small mode: the step has item goals (the goal box shows).
func _small(goals: Array) -> bool:
	return not goals.is_empty() and int(goals[0][0]) <= 1000000


func _draw_drawer(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var dr := drawer_rect(screen)
	var o := dr.position
	hw.split9(CT + "Windows_DF_Drawer_Bg", dr, [4, 58, 64], [4, 58, 64])
	var id := int(sel["id"])
	var n := int(sel["step"])
	var q := quest(id)
	var s := step(id, n)
	var steps: Array = _entry(id).get("steps", [n])
	var current := n == int(steps.back())
	var fs: int = hw.font.px(u)
	# Title box: the step, the level range, the type.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(8, 8) * u, Vector2(255, 59) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 13, 14, _fit(str(s[0]) if s.size() > 0 else str(q[0]), 245.0, fs), LABEL)
	hw.label(o, 13, 31, "Level :", STEP)
	var lo := int(q[3]) if q.size() > 3 else 0
	var hi := int(q[4]) if q.size() > 4 else 0
	var lv := "None"
	if lo > 0 and hi > 0:
		lv = "%d~%d" % [lo, hi]
	elif lo > 0:
		lv = "%d +" % lo
	hw.label(o, 13 + hw.font.width("Level :", fs) / u + 6.0, 31, lv, TAN)
	hw.label(o, 13, 48, TYPES[tab_of(id)], STEP)
	# The journal text; the goal box under it when the step has item goals.
	var goals := _goals()
	var small := _small(goals)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(8, 70) * u, Vector2(255, 187) * u), [2, 6, 8], [2, 6, 8])
	if small:
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(8, 70) * u, Vector2(255, 85) * u), [2, 6, 8], [2, 6, 8])
	var box := DESC_SMALL if small else DESC_LARGE
	var lines := []
	for para in (str(s[1]) if s.size() > 1 else "").split("\n"):
		lines.append_array(_wrap(para, box.size.x - 8.0, fs))
	var most := maxf(lines.size() * 15.0 + 6.0 - box.size.y, 0.0)
	dscroll["desc"] = clampf(float(dscroll["desc"]), 0.0, most)
	var clip := Rect2(o + box.position * u, box.size * u)
	for k in lines.size():
		var y := box.position.y + 4.0 + k * 15.0 - float(dscroll["desc"])
		if y < box.position.y or y + 13.0 > box.end.y:
			continue
		hw.label(o, box.position.x + 3.0, y, str(lines[k]), LABEL)
	_bar(clip, float(dscroll["desc"]), most)
	if small:
		hw.label(o, 16, 161, "Quest Item", LABEL)
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(8, 177) * u, Vector2(255, 80) * u), [2, 6, 8], [2, 6, 8])
		var rows := []
		for g in goals:
			var gid := int(g[0])
			var need := int(g[1])
			var name := ""
			var have := 0
			var icon: Texture2D = null
			if gid > 1000000:
				name = str(g[2]) + " Handle"
				have = int((kills.get(id, {}) as Dictionary).get(gid - 1000000, 0))
			else:
				name = str(InventoryWnd.item_info(gid)[0])
				icon = InventoryWnd.icon(gid)
				for it in inv.values():
					if int(it["item_id"]) == gid:
						have += int(it["count"])
			var need_s := str(need) if need > 0 else ("Unlimited" if need == 0 else "%d+" % -need)
			var cnt := "(Done/%s)" % need_s if not current else "(%d/%s)" % [have, need_s]
			rows.append([icon, name, cnt])
		_item_rows(o, GOALS, rows, "goal", "ItemWindow_DF_Slotbox_2x2")
	# Rewards.
	hw.label(o, 16, 261, "Rewards", LABEL)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(8, 277) * u, Vector2(255, 80) * u), [2, 6, 8], [2, 6, 8])
	var rw := []
	for r in (q[5] if q.size() > 5 else []):
		var rid := int(r[0])
		var num := int(r[1])
		var nm := "Adena" if rid == 57 else str(InventoryWnd.item_info(rid)[0])
		var cnt := "Undecided"
		if num != 0:
			cnt = ("%s adena" % _commas(num)) if rid == 57 else _commas(num)
		rw.append([InventoryWnd.icon(rid), nm, cnt])
	_item_rows(o, REWARDS, rw, "reward", "ItemWindow_DF_Frame")
	# Notification / Cancel: the Quest Alerts tracker.
	_button(o, Rect2(50, 359, 86, 27), "Notification", not alerts.has(id) and not goals_of(id).is_empty(),
		pressed == "qw_alarm_add")
	_button(o, Rect2(137, 359, 86, 27), "Cancel", alerts.has(id), pressed == "qw_alarm_del")
	_button(o, Rect2(50, 386, 86, 27), "Abort Quest", true, pressed == "qw_abort")
	_button(o, Rect2(137, 386, 86, 27), "Close", true, pressed == "qw_dclose")


## Goal / reward rows: 38 px, even rows striped, slot + icon, name, count.
func _item_rows(o: Vector2, box: Rect2, rows: Array, key: String, slot_name: String) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var clip := Rect2(o + box.position * u, box.size * u)
	var most := maxf(rows.size() * 38.0 - box.size.y, 0.0)
	dscroll[key] = clampf(float(dscroll[key]), 0.0, most)
	var sy := float(dscroll[key])
	var slot := UI.tex(CT + slot_name)
	for i in rows.size():
		var top := box.position.y + i * 38.0 - sy
		if top + 38.0 < box.position.y or top > box.end.y:
			continue
		if i % 2 == 0:
			_fill(Rect2(o + Vector2(box.position.x, top) * u, Vector2(box.size.x - 8.0, 38) * u), clip, STRIPE)
		if slot != null:
			var ss := 34.0 if slot_name == "ItemWindow_DF_Frame" else 36.0
			_clipped(slot, Rect2(o + Vector2(box.position.x + 6, top + 2) * u, Vector2(36, 36) * u), Rect2(0, 0, ss, ss), clip)
		var row: Array = rows[i]
		var t: Texture2D = row[0]
		if t != null:
			_clipped(t, Rect2(o + Vector2(box.position.x + 7, top + 3) * u, Vector2(32, 32) * u), Rect2(Vector2.ZERO, t.get_size()), clip)
		if top + 5 >= box.position.y - 1 and top + 34 <= box.end.y + 1:
			hw.label(o, box.position.x + 47, top + 5, _fit(str(row[1]), 190.0, hw.font.px(u)), LABEL)
			hw.label(o, box.position.x + 48, top + 21, str(row[2]), TAN)
	_bar(clip, sy, most)


func _button(o: Vector2, r: Rect2, text: String, on: bool, down: bool) -> void:
	var u: float = hw.u
	var name := "Button_DF" if on else "Button_DF_Disable"
	if down and Time.get_ticks_msec() < pressed_until:
		name = "Button_DF_Click"
	hw.split9(CT + name, Rect2(o + r.position * u, r.size * u), [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if on else OFF)


func _confirm_rect(screen: Vector2) -> Rect2:
	var s: Vector2 = Vector2(260, 104) * hw.u
	return Rect2(((screen - s) * 0.5).floor(), s)


func _draw_confirm(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	var r := _confirm_rect(screen)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var lines := _wrap(str(confirm["text"]), 240.0, hw.font.px(u))
	for k in mini(lines.size(), 4):
		hw.label_c(r.position, 130, 10 + k * 15, str(lines[k]), LABEL)
	var pairs := [[Vector2(90, 72), "OK"]] if int(confirm["id"]) < 0 else [[Vector2(40, 72), "OK"], [Vector2(140, 72), "Cancel"]]
	for pair in pairs:
		hw.split9(CT + "Button_DF", Rect2(r.position + pair[0] * u, Vector2(80, 24) * u), [4, 24, 28], [5, 21, 26])
		hw.label_c(r.position, pair[0].x + 40, pair[0].y + 5, str(pair[1]), CAPTION)


## The quest-mark button: the scroll above the menu, pulsing.
func _draw_mark(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := mark_rect(screen)
	var k := 0.5 + 0.5 * sin(float(Time.get_ticks_msec() - mark_since) * 0.006)
	var glow := UI.tex("MonIcaEssence/QuestBtn_glow")
	if glow != null:
		var g := Rect2(r.get_center() - Vector2(40, 40) * u, Vector2(80, 80) * u)
		ci.draw_texture_rect(glow, g, false, Color(1, 1, 1, 0.35 + 0.5 * k))
	var t := UI.tex("MonIcaEssence/QuestBtn")
	if t != null:
		ci.draw_texture_rect(t, r, false)


## The Location marker (nameplates.gd, with the camera): over the target
## when it is in view, else an arrow at the screen edge toward it; the name
## with its name.
func draw_marker(screen: Vector2, cam: Camera3D, world_at: Vector3) -> void:
	if target.is_empty() or cam == null:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	var text := str(target["name"])
	var margin := 40.0 * u
	var inner := Rect2(Vector2(margin, margin), screen - Vector2(margin, margin) * 2.0)
	var behind := cam.is_position_behind(world_at)
	var p := cam.unproject_position(world_at)
	if not behind and inner.has_point(p):
		var icon := UI.tex("l2ui_ch3/QuestWndInfoIcon_5")
		if icon != null:
			ci.draw_texture_rect(icon, Rect2(p - Vector2(8, 16) * u, Vector2(16, 16) * u), false)
		hw.font.text_centred(ci, text, (p + Vector2(0, -20) * u).floor(), fs, TAN, Color(0, 0, 0, 0.7))
		return
	# Off screen: the direction from the centre (mirrored when behind).
	var c := screen * 0.5
	var d := p - c
	if behind:
		d = -d
	if d.length() < 1.0:
		d = Vector2(0, -1)
	d = d.normalized()
	var half := inner.size * 0.5
	var t := minf(half.x / maxf(absf(d.x), 0.0001), half.y / maxf(absf(d.y), 0.0001))
	var at := c + d * t
	var side := d.orthogonal()
	var tip := at + d * 12.0 * u
	ci.draw_colored_polygon(PackedVector2Array([tip, at - d * 6.0 * u + side * 10.0 * u, at - d * 6.0 * u - side * 10.0 * u]),
		Color8(230, 190, 90, 230))
	var lw: float = hw.font.width(text, fs)
	var lp := at - d * 24.0 * u
	lp.x = clampf(lp.x, lw * 0.5 + 4.0, screen.x - lw * 0.5 - 4.0)
	hw.font.text_centred(ci, text, lp.floor(), fs, TAN, Color(0, 0, 0, 0.7))


# ----------------------------------------------------------------- pieces

func _fill(r: Rect2, clip: Rect2, c: Color) -> void:
	var x := r.intersection(clip)
	if x.size.x > 0.0 and x.size.y > 0.0:
		hw.ci.draw_rect(x, c)


func _clipped(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k))


func _bar(clip: Rect2, at: float, most: float) -> void:
	if most <= 0.0:
		return
	var u: float = hw.u
	var h := clip.size.y / u
	var track := h - 8.0
	var th := maxf(track * h / (h + most), 12.0)
	var ty := 4.0 + (track - th) * at / most
	hw.ci.draw_rect(Rect2(clip.position + Vector2(clip.size.x / u - 5.0, 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
	hw.ci.draw_rect(Rect2(clip.position + Vector2(clip.size.x / u - 5.0, ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))


## Cut to `width` window px with "..".
func _fit(text: String, width: float, fs: int) -> String:
	if hw.font.width(text, fs) / hw.u <= width:
		return text
	var s := text
	while s.length() > 1 and hw.font.width(s + "..", fs) / hw.u > width:
		s = s.left(s.length() - 1)
	return s + ".."


func _wrap(text: String, width: float, fs: int) -> Array:
	var out := []
	var line := ""
	for word in text.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / hw.u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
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
