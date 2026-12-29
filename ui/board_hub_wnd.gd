extends "res://ui/rwnd.gd"
##
## The Community Board (docs_ul_board_spec.md): the desktop's Alt+B board
## (Ultralight view 10) as a retail window - a list rail on the left (Home,
## GM Shop, Teleport, Multiskills, Buffer, Augment, Profession, Drop Search,
## Premium, then Vote / Discord / Messenger actions) and the
## chosen section on the right (ui/board/sec_*.gd). Opening sends nothing;
## each section asks for its data when it is shown.
##
## Server pushes for view 10 (window.l2xxx&&l2xxx(json)) go to the section
## that owns the function, open or not (a section opened a moment later
## draws the last push). Op 1 for view 10 (a stray `_bbshome`) opens the hub
## on Home; op 6 closes it. Tokens: L2CR_CLOSE_BOARD closes the hub and the
## ShowBoard window; L2CR_OPEN_VOTE asks the vote question.

const Section := preload("res://ui/board/section.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const SECTIONS := [
	preload("res://ui/board/sec_home.gd"),
	preload("res://ui/board/sec_shop.gd"),
	preload("res://ui/board/sec_teleport.gd"),
	preload("res://ui/board/sec_multiskill.gd"),
	preload("res://ui/board/sec_buffer.gd"),
	preload("res://ui/board/sec_augment.gd"),
	preload("res://ui/board/sec_profession.gd"),
	preload("res://ui/board/sec_drops.gd"),
	preload("res://ui/board/sec_premium.gd"),
	preload("res://ui/board/sec_instances.gd"),   # opt-in: retail's Instances (tabShow)
]
## Rail action rows under the sections: [caption, id] (sent as _bbsopenwnd;<id>).
const ACTIONS := [["Vote", "vote"], ["Discord", "discord"], ["Autofarm", "autoplay"], ["Messenger", "messenger"], ["Clan", "clan"]]
## Action rows a server must opt into (boardCfg tabShow lists the caption), e.g. Grind's Autofarm.
const OPT_IN_ACTIONS := ["autoplay"]
## fn -> section key (docs_ul_board_spec.md 1.1).
const ROUTES := {
	"l2gift": "home", "l2sellinv": "shop", "l2kama": "teleport", "l2rbs": "teleport",
	"l2sp": "multiskill", "l2tier": "multiskill", "l2skills": "multiskill", "l2myBegin": "multiskill",
	"l2myAdd": "multiskill", "l2myDone": "multiskill", "l2aug": "augment", "l2prof": "profession",
	"l2drops": "drops", "l2premium": "premium", "l2instances": "instances", "l2pbuff": "buffer",
	"l2gmlock": "shop",
}
const VOTE_URL := "https://www.l2cor.com/#vote"
const RAIL_W := 112.0
const TOP := 36.0

var plates = null               # nameplates.gd (set by rw_registry)
var sections: Array = []        # the rail: all_sections minus what this server's config hides
var all_sections: Array = []
var by_key := {}
## This server's board config (window.l2board, boardCfg.js on the desktop): the main server sends
## none, the retail world sends tabHide / tabShow / gkHide / gkAdd / gkExtend / gkRaidFee /
## gmHide / gmRename / gmLevels / buffer. {} = the main server's board.
var cfg := {}
## This server's own Home tabs (window.l2home({i, n, cat}), one per packet); [] = the built-in Home.
var home_tabs: Array = []
var cur := 0
## Premium state shared by Premium and Drop Search: {} until the first push.
var premium := {}
## Unread badges pushed unasked (l2notify): messenger / discord.
var unread := {"msg": 0, "dis": 0}
var _area := Rect2()            # the active scroll area (window px)
var _test_done := false


func _init() -> void:
	key = "board_hub"
	title = "Community Board"
	W = 600.0
	H = 420.0
	ul_ids = [10]
	menu_label = "Community Board"
	for s in SECTIONS:
		var sec = s.new()
		sec.hub = self
		all_sections.append(sec)
		by_key[sec.key] = sec
	_apply_cfg()


## A config list ([] when absent or not a list).
func cfg_list(k: String) -> Array:
	var v = cfg.get(k, [])
	return v if v is Array else []


## A config object ({} when absent or not an object).
func cfg_dict(k: String) -> Dictionary:
	var v = cfg.get(k, {})
	return v if v is Dictionary else {}


## The rail: every section the config does not hide (opt-in ones only when named in tabShow).
func _apply_cfg() -> void:
	var hidden_tabs := cfg_list("tabHide")
	var shown_tabs := cfg_list("tabShow")
	var was = sections[cur] if cur < sections.size() else null
	sections = []
	for sec in all_sections:
		if hidden_tabs.has(sec.label) or (sec.opt_in and not shown_tabs.has(sec.label)):
			continue
		sections.append(sec)
	var at := sections.find(was)
	cur = at if at >= 0 else 0
	for sec in all_sections:
		sec.on_cfg()


# ------------------------------------------------------------ open / close

func open_from_menu() -> void:
	show_window()
	_run_test_flag()


func show_window() -> void:
	var was := open
	open = true
	if not was:
		# The desktop resets the board to Home on every open.
		_select(0, true)
		# Not pushed yet (the browser client's): the server sends it again when asked.
		if cfg.is_empty():
			send("_bbsboardcfg")


func close() -> void:
	if open and cur < sections.size():
		sections[cur].on_hide()
	super.close()


func section(k: String):
	return by_key.get(k, null)


func _select(i: int, force := false) -> void:
	if i == cur and not force:
		return
	if cur < sections.size() and cur != i:
		sections[cur].on_hide()
	cur = i
	scroll = 0.0
	scroll_max = 0.0
	sections[cur].on_show()


## The multisell's Find button: open on Drop Search and look the item up by name.
func find_drop(item_name: String) -> void:
	show_section("drops")
	var ds = by_key.get("drops", null)
	if ds != null:
		ds.find_item(item_name)


## Show section `k` (another window or a test may ask).
func show_section(k: String) -> void:
	show_window()
	for i in sections.size():
		if sections[i].key == k:
			_select(i, true)
			return


## --board-test=<section>[:<arg>][|<section>[:<arg>]...]: open on a section
## (desktop checks); steps run 7 s apart. --board-shots=<dir> saves
## board_<n>.png 5 s into each step.
func _run_test_flag() -> void:
	if _test_done:
		return
	_test_done = true
	var steps := PackedStringArray()
	var shots := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--board-test="):
			steps = a.trim_prefix("--board-test=").split("|")
		elif a.begins_with("--board-shots="):
			shots = a.trim_prefix("--board-shots=")
	for i in steps.size():
		var step := steps[i]
		later(0.2 + i * 7.0, func() -> void: _test_step(step))
		if shots != "":
			var path := "%s/board_%d.png" % [shots, i]
			later(5.2 + i * 7.0, func() -> void:
				var img := world.get_viewport().get_texture().get_image()
				img.save_png(path)
				print("[board-test] shot %s" % path))


func _test_step(step: String) -> void:
	print("[board-test] step %s" % step)
	var parts := step.split(":", true, 1)
	if parts[0] == "touch":
		# touch:<hit id>:<i> - a real finger press + release on that button
		# (phones route taps in scrolling lists through main.gd's drag code).
		var q := parts[1].split(":") if parts.size() > 1 else PackedStringArray()
		for h in _hits:
			var a: Dictionary = h[1]
			if q.size() > 0 and str(a.get("id", "")) == q[0] and (q.size() < 2 or int(a.get("i", -1)) == int(q[1])):
				var pos: Vector2 = (h[0] as Rect2).get_center()
				print("[board-test] touch %s at %s" % [step, pos])
				var down := InputEventScreenTouch.new()
				down.index = 0
				down.position = pos
				down.pressed = true
				Input.parse_input_event(down)
				later(0.12, func() -> void:
					var up := InputEventScreenTouch.new()
					up.index = 0
					up.position = pos
					up.pressed = false
					Input.parse_input_event(up))
				return
		print("[board-test] touch %s: no such button" % step)
		return
	if parts[0] == "rebirth":
		var rw = plates.rw_window("rebirth") if plates != null else null
		if rw != null:
			rw.show_window()
			plates.raise("rw:rebirth")
			if parts.size() > 1 and parts[1] == "auto":
				later(2.0, func() -> void: rw.auto_pick())
		return
	if plates != null:
		plates.raise("rw:" + key)
	show_section(parts[0])
	var sec = section(parts[0])
	if sec != null and parts.size() > 1 and sec.has_method("test"):
		later(1.5, func() -> void: sec.test(parts[1]))


## Run `f` in `sec` seconds (main thread).
func later(sec: float, f: Callable) -> void:
	if world == null:
		return
	world.get_tree().create_timer(sec).timeout.connect(f)


## After a bypass that opens a retail window (multisell, buy/sell list):
## bring that window over the board once it shows.
func raise_when_open(window: String, tries := 12) -> void:
	if plates == null or tries <= 0:
		return
	later(0.25, func() -> void:
		var w = plates.get(window)
		if w != null and bool(w.open):
			plates.raise(window)
		else:
			raise_when_open(window, tries - 1))


# ------------------------------------------------------------ server input

func on_ul_other(ev: Dictionary) -> void:
	match int(ev.get("op", 0)):
		1:
			# `_bbshome` (any legacy page's Home button): the board itself.
			show_window()
			_select(0, true)
			if plates != null:
				plates.raise("rw:" + key)
		6:
			close()


func on_call(name: String, arg: Variant) -> void:
	if name == "l2board":
		cfg = arg if arg is Dictionary else {}
		_apply_cfg()
		return
	if name == "l2home":
		if arg is Dictionary and arg.get("cat") is Dictionary:
			var n := maxi(int(arg.get("n", 1)), 1)
			if home_tabs.size() != n:
				home_tabs.resize(n)
			var i := int(arg.get("i", 0))
			if i >= 0 and i < n:
				home_tabs[i] = arg["cat"]
			var hs = by_key.get("home", null)
			if hs != null:
				hs.on_cfg()
		return
	if name == "l2notify":
		if arg is Dictionary:
			for k in arg:
				unread[str(k)] = int(arg[k])
		return
	if name == "l2premium" and arg is Dictionary:
		premium = arg
	var k := str(ROUTES.get(name, ""))
	var sec = by_key.get(k, null)
	if sec == null:
		print("[rw] board_hub: unrouted %s" % name)
		return
	sec.on_call(name, arg)
	if name == "l2premium":
		var ds = by_key.get("drops", null)
		if ds != null:
			ds.on_call(name, arg)


func on_token(token: String) -> bool:
	match token:
		"L2CR_CLOSE_BOARD":
			close()
			if plates != null and plates.get("board") != null:
				plates.board.open = false
			return true
		"L2CR_OPEN_VOTE":
			_ask_vote_unprompted()
			return true
		"L2CR_CLOSE_VOTE":
			return true
	return false


## The vote question without a tap on this window (the server's token).
func _ask_vote_unprompted() -> void:
	if plates == null or world == null or not world.has_method("_confirm_answer"):
		return
	plates.confirm.on_expire = Callable(world, "_confirm_answer")
	plates.confirm.push("Will you vote for our server?", -1.0, "rw", {"w": key, "data": {"s": "_hub", "what": "vote"}})


func on_text(field: String, text: String) -> void:
	var p := field.split(":", true, 1)
	var sec = by_key.get(p[0], null)
	if sec != null:
		sec.on_text(p[1] if p.size() > 1 else "", text)


func on_confirm(data: Variant, yes: bool) -> void:
	if not (data is Dictionary):
		return
	if str(data.get("s", "")) == "_hub":
		if yes and str(data.get("what", "")) == "vote":
			OS.shell_open(VOTE_URL)
		return
	var sec = by_key.get(str(data.get("s", "")), null)
	if sec != null:
		sec.on_confirm(data, yes)


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	var id := str(a.get("id", ""))
	if id == "rail":
		_select(int(a["i"]))
		return {}
	if id == "rail_act":
		match str(a["what"]):
			"vote":
				return {"confirm": ["Will you vote for our server?", {"s": "_hub", "what": "vote"}]}
			"discord":
				send("_bbsopenwnd;discord")
			"messenger":
				send("_bbsopenwnd;messenger")
			"autoplay":
				send("_bbsopenwnd;autoplay")
		return {}
	var sec = by_key.get(str(a.get("s", "")), null)
	if sec != null:
		return sec.act(a)
	return {}


# ------------------------------------------------------------------ draw

## Fit the window to the screen (phones in landscape are short).
func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	W = floorf(clampf(screen.x / u - 16.0, 470.0, 640.0))
	H = floorf(clampf(screen.y / u - 16.0, 300.0, 440.0))
	return super.rect(screen)


func scroll_area() -> Rect2:
	return _area


## A section's scrolling list: the visible area and the content height.
func set_scroll(area: Rect2, content_h: float) -> void:
	_area = area
	scroll_max = maxf(content_h - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	if scroll_max > 0.0:
		var x := area.end.x - 3.0
		var frac := area.size.y / maxf(content_h, 1.0)
		var bh := maxf(area.size.y * frac, 14.0)
		var by := area.position.y + (area.size.y - bh) * (scroll / scroll_max)
		hw.ci.draw_rect(at(x, area.position.y, 2, area.size.y), Color(0, 0, 0, 0.35), true)
		hw.ci.draw_rect(at(x, by, 2, bh), Color8(176, 155, 121, 200), true)


## Row inside the scroll area (y already scrolled)?
func inside(y: float, h: float) -> bool:
	return y >= _area.position.y - 0.5 and y + h <= _area.end.y + 0.5


func draw_body(_o: Vector2) -> void:
	_area = Rect2()
	_draw_rail()
	var px := 8.0 + RAIL_W + 6.0
	var pw := W - px - 8.0
	var ph := H - TOP - 8.0
	if cur < sections.size():
		sections[cur].draw(px, TOP, pw, ph)


## The rail's action rows: ACTIONS minus the opt-in ones this server's tabShow does not list.
func _actions() -> Array:
	var shown_tabs := cfg_list("tabShow")
	var out: Array = []
	for a in ACTIONS:
		if OPT_IN_ACTIONS.has(a[1]) and not shown_tabs.has(a[0]):
			continue
		out.append(a)
	return out


func _draw_rail() -> void:
	var h := H - TOP - 8.0
	box(8, TOP, RAIL_W, h)
	var acts := _actions()
	var n := sections.size() + acts.size()
	var rh := minf(24.0, floorf((h - 14.0) / n))
	var y := TOP + 4.0
	for i in sections.size():
		if i == cur:
			highlight(11, y, RAIL_W - 6, rh)
		label(18, y + (rh - 13.0) * 0.5, fit(str(sections[i].label), RAIL_W - 16), YELLOW if i == cur else TEXT)
		_hit(at(8, y, RAIL_W, rh), "rail", {"i": i})
		y += rh
	y += 3.0
	hw.ci.draw_rect(at(14, y, RAIL_W - 12, 1), Color8(90, 80, 60), true)
	y += 3.0
	for act_row in acts:
		var cap := str(act_row[0])
		var badge := 0
		if act_row[1] == "messenger":
			badge = int(unread.get("msg", 0))
		elif act_row[1] == "discord":
			badge = int(unread.get("dis", 0))
		label(18, y + (rh - 13.0) * 0.5, fit(cap, RAIL_W - 34), GOLD)
		if badge > 0:
			label_r(RAIL_W + 2, y + (rh - 13.0) * 0.5, str(badge), RED)
		_hit(at(8, y, RAIL_W, rh), "rail_act", {"what": act_row[1]})
		y += rh


# --------------------------------------------------------- shared drawing

## An icon by its basename (ui/icons), in a slot frame; "?" when missing.
func icon(name: String, x: float, y: float, size := 32.0) -> void:
	var r := at(x, y, size, size)
	hw.ci.draw_rect(r, Color(0, 0, 0, 0.6), true)
	var t: Texture2D = ShortcutWnd.icon_tex(name) if name != "" else null
	if t == null:
		t = ShortcutWnd.icon_tex("etc_question_mark_i00")
	if t != null:
		hw.ci.draw_texture_rect(t, r.grow(-1.0 * hw.u), false)
	hw.ci.draw_rect(r, Color8(90, 80, 60), false, 1.0)


## Retail tabs with a section-owned selection (rwnd.tabs drives `tab`).
func tabs_id(x: float, y: float, names: Array, w: float, sel: int, id: String, extra := {},
		enabled := []) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	for i in names.size():
		var on := enabled.is_empty() or bool(enabled[i])
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == sel else "Tab_DF_Tab_Unselected"))
		var p := _o + Vector2(x + w * i, y) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(w - 16, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(w - 8, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		var col := TEXT if i == sel else (OFF if not on else GREY)
		label_c(x + w * i + w * 0.5, y + 5, fit(str(names[i]), w - 8.0), col)
		if on:
			var e := extra.duplicate()
			e["i"] = i
			_hit(Rect2(p, Vector2(w, 23) * u), id, e)


## A small framed text field that opens the phone keyboard when tapped.
func field(x: float, y: float, w: float, text: String, placeholder: String, id: String, extra := {}) -> void:
	var r := at(x, y, w, 22)
	hw.split9(CT + "GroupBox_DF_Text", r, [2, 6, 8], [2, 6, 8])
	label(x + 6, y + 4, fit(text, w - 12) if text != "" else placeholder, TEXT if text != "" else DIM)
	_hit(r.grow(2.0 * hw.u), id, extra)


## Wrapped text lines starting at y; returns the height used.
func para(x: float, y: float, w: float, text: String, colour := TEXT, lh := 14.0) -> float:
	var lines: PackedStringArray = self.wrap(text, w)
	for i in lines.size():
		label(x, y + i * lh, lines[i], colour)
	return lines.size() * lh
