extends "res://ui/social/social_wnd.gd"
##
## Clan Finder (docs_ul_social_spec.md 3): the desktop's ClanFinderWnd
## (Ultralight window 190, ClanFinderBoard.java / ClanFinderManager).
##
## Clanless: "Browse Clans" (2-line rows, OPEN / APPLY / APPLIED pills; a
## tap opens the detail page: Join / Apply with a message / Withdraw).
## In a clan: "My Clan" (info, skills, roster) and, for recruiters,
## "Applications" (recruitment mode, the blurb, applicants with their
## dossier: Accept / Decline).
## Commands are _bbscfinder;<action>;<raw text> (';' and newlines stripped,
## no emoji: the tables are utf8). The window is lazy on the desktop, so a
## refresh is re-sent every second until the first push.

const ROW2 := 40.0
const UNITS := {0: "Main", -1: "Academy", 100: "Royal Guard", 200: "Royal Guard",
	1001: "Knights", 1002: "Knights", 2001: "Knights", 2002: "Knights"}

var view := "browse"                   # browse / detail / mine / apps
var total := 0
var in_clan := false
var can_join := false
var penalty_min := 0
var rows: Array = []
var _rows_acc: Array = []
var browse_done := false
var detail := {}
var mine := {}
var manage := {}
var expanded := -1                     # charId of the open application
var _got := false
var _ask_ms := 0
var _test := ""
var _test_done := false


func _init() -> void:
	key = "clanfinder"
	title = "Clan Finder"
	W = 420.0
	H = 460.0
	ul_ids = [190]
	menu_label = "Clan Finder"
	_test = arg("cfd-test")


func open_from_menu() -> void:
	var was := open and not mini
	show_window()
	if not was:
		_got = false
		scroll = 0.0
		_refresh()


func _refresh() -> void:
	_ask_ms = Time.get_ticks_msec()
	send("_bbscfinder;refresh")


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_CLANFINDER":
			# Opens or stays (never a toggle); the state push follows.
			if not open or mini:
				show_window()
				_got = false
				_ask_ms = Time.get_ticks_msec()
			if plates != null:
				plates.raise("rw:" + key)
			return true
		"L2CR_CLOSE_CLANFINDER":
			if open:
				close()
			return true
	return false


static func clean(t: String) -> String:
	var s := strip_emoji(t).replace(";", ",").replace("\r", " ").replace("\n", " ")
	while s.find("  ") >= 0:
		s = s.replace("  ", " ")
	return s.strip_edges()


# ---------------------------------------------------------------- server

func social_call(name: String, arg_v: Variant) -> void:
	if name != "l2clan" or not (arg_v is Dictionary):
		return
	var d: Dictionary = arg_v
	match str(d.get("part", "")):
		"browse":
			_got = true
			if jb(d.get("reset")):
				_rows_acc = []
				total = ji(d.get("total"))
				in_clan = jb(d.get("inClan"))
				can_join = jb(d.get("canJoin"))
				penalty_min = ji(d.get("penaltyMin"))
				browse_done = false
				if not in_clan:
					mine = {}
					manage = {}
					if view == "mine" or view == "apps":
						view = "browse"
			for r in ja(d.get("rows")):
				_rows_acc.append(r)
			if jb(d.get("done")):
				rows = _rows_acc.duplicate()
				browse_done = true
				print("[social] clanfinder browse %d rows" % rows.size())
				test_shot()
				_test_tick()
		"detail":
			detail = d.duplicate(true)
			if view == "browse" or view == "detail":
				view = "detail"
				scroll = 0.0
		"mine":
			_got = true
			mine = d.duplicate(true)
			test_shot()
			in_clan = true
			if view == "browse" or view == "detail":
				view = "mine"
				scroll = 0.0
			if not jb(d.get("manage")):
				manage = {}
		"manage":
			manage = d.duplicate(true)
		"notice":
			var t := js(d.get("text"))
			toast(t, not (t.contains("cannot") or t.contains("no longer") or t.contains("full") or t.contains("not ") or t.contains("could not")), 6.0)


## --cfd-test=detail: open the first clan's detail page once the list is
## in. --cfd-test=apps: the Applications tab (recruiters).
func _test_tick() -> void:
	if _test == "" or _test_done:
		return
	_test_done = true
	if _test == "detail" and not rows.is_empty():
		send("_bbscfinder;detail;%d" % ji(rows[0].get("id")))


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"tab":
			if in_clan and not mine.is_empty():
				view = "apps" if tab == 1 else "mine"
			else:
				view = "browse"
		"clan":
			send("_bbscfinder;detail;%d" % int(a["c"]))
		"back":
			view = "browse"
			scroll = 0.0
		"refresh":
			_refresh()
		"join":
			send("_bbscfinder;join;%d" % int(a["c"]))
		"apply":
			return ask_text("apply", "Message to the leader (optional)", "", 200)
		"withdraw":
			var c := int(a["c"])
			send("_bbscfinder;withdraw;%d" % c)
			send("_bbscfinder;detail;%d" % c)
		"setopen":
			send("_bbscfinder;setopen;%d" % int(a["v"]))
		"blurb":
			return ask_text("blurb", "Recruitment text", js(manage.get("blurb")), maxi(ji(manage.get("blurbMax")), 1) if manage.has("blurbMax") else 200)
		"app":
			var c := int(a["c"])
			expanded = -1 if expanded == c else c
		"accept":
			return {"confirm": ["Accept %s into the clan?" % a["n"], {"do": "accept", "c": int(a["c"])}]}
		"decline":
			return {"confirm": ["Decline %s's application?" % a["n"], {"do": "decline", "c": int(a["c"])}]}
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary):
		return
	send("_bbscfinder;%s;%d" % [str(data["do"]), int(data["c"])])


func on_text(field: String, text: String) -> void:
	match field:
		"apply":
			var c := ji(jd(detail.get("clan")).get("id"))
			if c == 0:
				return
			send("_bbscfinder;apply;%d;%s" % [c, clean(text).left(200)])
			send("_bbscfinder;detail;%d" % c)
		"blurb":
			send("_bbscfinder;setblurb;" + clean(text).left(200))


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	return Rect2(10, 64, W - 20, H - 64 - 12)


func draw_body(_o2: Vector2) -> void:
	if not _got and Time.get_ticks_msec() - _ask_ms > 1000:
		_refresh()
	var names: Array = ["Browse Clans"]
	if in_clan and not mine.is_empty():
		var pend := ja(manage.get("apps")).size()
		names = ["My Clan"]
		if jb(mine.get("manage")) or not manage.is_empty():
			names.append("Applications" if pend == 0 else "Applications (%d)" % pend)
		tab = 1 if view == "apps" else 0
	else:
		tab = 0
	tabs(12, 34, names, 130)
	if view == "browse":
		label_r(W - 16, 39, "%d clans" % total, DIM)
	tab_page(8, 57, W - 16, H - 65)
	match view:
		"browse":
			_draw_browse()
		"detail":
			_draw_detail()
		"mine":
			_draw_mine()
		"apps":
			_draw_apps()
	draw_toast(16, H - 60, W - 32)


func _draw_browse() -> void:
	var y0 := 66.0
	var y1 := H - 14.0
	if penalty_min > 0 and not in_clan:
		label(18, y0, "Clan-join penalty active: %d minutes remaining." % penalty_min, RED)
		y0 += 18
	if not browse_done:
		label_c(W * 0.5, y0 + 30, "Loading clans...", DIM)
		return
	if rows.is_empty():
		label_c(W * 0.5, y0 + 30, "No clans exist yet. Be the first to create one.", DIM)
		return
	scroll_max = maxf(rows.size() * ROW2 - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in rows.size():
		var r: Dictionary = rows[i]
		var y := y0 + i * ROW2 - scroll
		if not visible_row(y, y0, y1, ROW2):
			continue
		_clan_row(r, 16, y, W - 32)
		_hit(at(14, y, W - 28, ROW2 - 2), "clan", {"c": ji(r.get("id"))})


func _crest(r: Dictionary, x: float, y: float, s: float) -> void:
	var cols := ["7a3b2e", "2e5a7a", "5a7a2e", "7a6a2e", "5a2e7a", "2e7a6a", "7a2e5a", "3f3f3f"]
	hw.ci.draw_rect(at(x, y, s, s), Color.html(cols[absi(ji(r.get("id"))) % 8]), true)
	hw.ci.draw_rect(at(x, y, s, s), Color(0, 0, 0, 0.6), false, 1.0)
	label_c(x + s * 0.5, y + (s - 13) * 0.5, js(r.get("name")).left(2).to_upper(), Color.WHITE)


func _pill(x: float, y: float, text: String, c: Color) -> float:
	var w := text_w(text) + 8
	hw.ci.draw_rect(at(x, y, w, 13), c, true)
	label(x + 4, y - 1, text, Color.WHITE)
	return w + 4


func _clan_row(r: Dictionary, x: float, y: float, w: float) -> void:
	var full := jb(r.get("full"))
	if (ji(r.get("id")) % 2) == 0:
		hw.ci.draw_rect(at(x - 2, y, w + 4, ROW2 - 2), Color(1, 1, 1, 0.03), true)
	_crest(r, x, y + 4, 30)
	var nm := js(r.get("name"))
	label(x + 36, y + 3, fit(nm, 150), (OFF if full else NAME_GOLD))
	var px := x + 40 + minf(text_w(nm), 150)
	px += _pill(px, y + 4, "OPEN" if jb(r.get("open")) else "APPLY", Color8(50, 120, 50) if jb(r.get("open")) else Color8(120, 90, 40))
	if jb(r.get("applied")):
		_pill(px, y + 4, "APPLIED", Color8(50, 80, 140))
	var rk := ji(r.get("rank"))
	label_r(x + w - 2, y + 3, "#%d" % rk if rk > 0 else "#-", GREY)
	var meta := "Lv.%d - %d/%d members (%d on) - %s" % [ji(r.get("level")), ji(r.get("members")), ji(r.get("cap")), ji(r.get("online")), js(r.get("leader"))]
	if js(r.get("castle")) != "":
		meta += " - %s Castle" % js(r.get("castle"))
	label(x + 36, y + 20, fit(meta, w - 40), DIM if full else GREY)


## Key / value lines; returns the next y.
func _kv(y: float, k: String, v: String, y0: float, y1: float) -> float:
	if visible_row(y, y0, y1, 16):
		label(22, y, k, GOLD)
		label(150, y, fit(v, W - 170), TEXT)
	return y + 16


func _para(y: float, text: String, colour: Color, y0: float, y1: float) -> float:
	for l in wrap_hard(text, W - 50):
		if visible_row(y, y0, y1, 14):
			label(22, y, l, colour)
		y += 14
	return y


func _head(y: float, text: String, y0: float, y1: float) -> float:
	if visible_row(y, y0, y1, 20):
		header(16, y, W - 32)
		label(24, y + 3, text, GOLD)
	return y + 22


func _info_block(c: Dictionary, d: Dictionary, y: float, y0: float, y1: float, own: bool) -> float:
	y = _kv(y, "Level", "%d   Rank #%s   %s rep" % [ji(c.get("level")), str(ji(c.get("rank"))) if ji(c.get("rank")) > 0 else "-", comma(ji(c.get("rep")))], y0, y1)
	y = _kv(y, "Leader", js(c.get("leader")), y0, y1)
	if js(c.get("ally")) != "":
		y = _kv(y, "Alliance", js(c.get("ally")), y0, y1)
	y = _kv(y, "Members", "%d / %d  (%d online)" % [ji(c.get("members")), ji(c.get("cap")), ji(c.get("online"))], y0, y1)
	if d.has("subunits"):
		y = _kv(y, "Sub-units", str(ji(d.get("subunits"))), y0, y1)
	y = _kv(y, "Castle", js(c.get("castle")) if js(c.get("castle")) != "" else "-", y0, y1)
	y = _kv(y, "Fortress", js(c.get("fort")) if js(c.get("fort")) != "" else "-", y0, y1)
	y = _kv(y, "Wars", "%d declared / %d received" % [ja(d.get("warsOut")).size(), ja(d.get("warsIn")).size()], y0, y1)
	y = _kv(y, "Recruitment", ("Open" if own else "Open - anyone may join") if jb(c.get("open")) else "By application", y0, y1)
	if js(c.get("blurb")) != "":
		y = _head(y + 4, "Recruitment text", y0, y1)
		y = _para(y, js(c.get("blurb")), TEXT, y0, y1)
	if js(d.get("notice")) != "":
		y = _head(y + 4, "Clan notice", y0, y1)
		y = _para(y, js(d.get("notice")), GREY, y0, y1)
	var skills := ja(d.get("skills"))
	y = _head(y + 4, "Clan Skills (%d)" % skills.size(), y0, y1)
	if skills.is_empty():
		y = _para(y, "No clan skills learned yet.", DIM, y0, y1)
	for s in skills:
		if visible_row(y, y0, y1, 22):
			var t := icon_tex(js(s.get("icon")))
			if t != null:
				hw.ci.draw_texture_rect(t, at(22, y, 20, 20), false)
			var rank := js(s.get("rank")) if js(s.get("rank")) != "" else "Everyone"
			var nm := "%s Lv.%d" % [js(s.get("name")), ji(s.get("level"))]
			if own and s.has("mine") and not jb(s.get("mine")):
				nm += " (not you)"
			label(48, y + 4, fit(nm, W - 180), TEXT if not own or jb(s.get("mine")) else DIM)
			label_r(W - 22, y + 4, fit(rank, 110), DIM)
		y += 22
	return y


func _draw_detail() -> void:
	var c := jd(detail.get("clan"))
	button(16, 64, 60, 22, "Back", "back")
	_crest(c, 84, 62, 26)
	label(116, 62, fit(js(c.get("name")), W - 140), NAME_GOLD)
	label(116, 76, "Level %d" % ji(c.get("level")), DIM)
	# Actions, fixed at the bottom.
	var by := H - 44.0
	var cid := ji(c.get("id"))
	if not in_clan:
		if jb(c.get("applied")):
			label(18, by + 6, "APPLICATION PENDING", YELLOW)
			button(W - 116, by, 100, 28, "Withdraw", "withdraw", true, {"c": cid})
		elif jb(c.get("full")):
			label_c(W * 0.5, by + 6, "This clan is full.", RED)
		elif jb(c.get("open")) and can_join:
			button(16, by, W - 32, 28, "Join " + js(c.get("name")), "join", true, {"c": cid})
		else:
			button(16, by, W - 32, 28, "Apply", "apply", can_join)
	var y0 := 94.0
	var y1 := by - 6
	var y := y0 - scroll
	var end := _info_block(c, detail, y, y0, y1, false)
	scroll_max = maxf(end + scroll - y1, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)


func _draw_mine() -> void:
	var c := jd(mine.get("clan"))
	_crest(c, 18, 64, 26)
	label(50, 64, fit(js(c.get("name")), W - 160), NAME_GOLD)
	if ji(mine.get("pending")) > 0:
		_pill(W - 100, 66, "%d pending" % ji(mine.get("pending")), Color8(120, 90, 40))
	var y0 := 96.0
	var y1 := H - 14.0
	var y := _info_block(c, mine, y0 - scroll, y0, y1, true)
	var roster := ja(mine.get("roster"))
	y = _head(y + 4, "Members (%d)" % roster.size(), y0, y1)
	for m in roster:
		if visible_row(y, y0, y1, 32):
			hw.ci.draw_circle(at(26, y + 8, 0, 0).position, 3.5 * hw.u, GREEN if jb(m.get("online")) else Color8(90, 90, 90))
			label(36, y + 1, fit(js(m.get("name")), 150), TEXT if jb(m.get("online")) else GREY)
			if jb(m.get("leader")):
				_pill(36 + minf(text_w(js(m.get("name"))), 150) + 6, y + 2, "LEADER", Color8(120, 90, 40))
			label_r(W - 22, y + 1, "Grade %d" % ji(m.get("grade")), DIM)
			label(36, y + 15, fit("Lv.%d %s" % [ji(m.get("level")), pretty_class(js(m.get("cls")))], 220), DIM)
			label_r(W - 22, y + 15, str(UNITS.get(ji(m.get("unit")), "Main")), DIM)
		y += 32
	scroll_max = maxf(y + scroll - y1, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)


## "GHOST_SENTINEL" -> "Ghost Sentinel".
static func pretty_class(cls: String) -> String:
	var out: PackedStringArray = []
	for w in cls.to_lower().split("_", false):
		out.append(w.capitalize())
	return " ".join(out)


func _draw_apps() -> void:
	var y0 := 66.0
	var y1 := H - 14.0
	var y := y0 - scroll
	var leader := jb(mine.get("isLeader"))
	var is_open := jb(manage.get("open"))
	if visible_row(y, y0, y1, 26):
		label(18, y + 5, "Recruitment", GOLD)
		if leader:
			button(110, y, 140, 24, "Open - instant join", "setopen", not is_open, {"v": 1})
			button(256, y, 140, 24, "By application", "setopen", is_open, {"v": 0})
		else:
			label(110, y + 5, ("Open" if is_open else "By application") + "  (leader only)", DIM)
	y += 30
	y = _para(y, "OPEN - any player can join instantly from the Browse list." if is_open else "BY APPLICATION - players apply and you accept or decline them below.", GREY, y0, y1)
	y += 4
	var blurb := js(manage.get("blurb"))
	y = _head(y, "Recruitment text", y0, y1)
	y = _para(y, blurb if blurb != "" else "No recruitment text yet.", TEXT if blurb != "" else DIM, y0, y1)
	if visible_row(y, y0, y1, 24):
		button(W - 86, y, 70, 22, "Edit", "blurb")
	y += 28
	var apps := ja(manage.get("apps"))
	y = _head(y, "Applications (%d)" % apps.size() if not apps.is_empty() else "No pending applications.", y0, y1)
	for ap in apps:
		var cid := ji(ap.get("charId"))
		var dz := jd(ap.get("dossier"))
		if visible_row(y, y0, y1, 32):
			hw.ci.draw_circle(at(26, y + 8, 0, 0).position, 3.5 * hw.u, GREEN if jb(ap.get("online")) else Color8(90, 90, 90))
			label(36, y + 1, fit(js(ap.get("name")), 160), NAME_GOLD)
			label_r(W - 22, y + 1, _age(ji(ap.get("ageMin"))), DIM)
			var rb := ji(dz.get("rebirth"))
			label(36, y + 15, fit("Lv.%d %s - %s" % [ji(dz.get("level")), js(dz.get("activeClass")), ("Rebirth %d" % rb) if rb > 0 else "No rebirth"], W - 70), DIM)
			_hit(at(16, y, W - 32, 30), "app", {"c": cid})
		y += 32
		if expanded != cid:
			continue
		if js(ap.get("message")) != "":
			y = _para(y, "\"" + js(ap.get("message")) + "\"", TEXT, y0, y1)
		y = _kv(y, "Level", str(ji(dz.get("level"))), y0, y1)
		var rbt := js(dz.get("rebirthTier"))
		y = _kv(y, "Rebirth", ("%d (%s)" % [ji(dz.get("rebirth")), rbt]) if ji(dz.get("rebirth")) > 0 else "none", y0, y1)
		y = _kv(y, "Noblesse / Hero", "%s / %s" % ["Yes" if jb(dz.get("noble")) else "No", "Yes" if jb(dz.get("hero")) else "No"], y0, y1)
		y = _kv(y, "PvP / PK", "%d / %d" % [ji(dz.get("pvp")), ji(dz.get("pk"))], y0, y1)
		var hrs := ji(dz.get("hours"))
		y = _kv(y, "Play time", "%dd %dh" % [hrs / 24, hrs % 24], y0, y1)
		y = _kv(y, "Weapon", js(dz.get("weapon")), y0, y1)
		y = _kv(y, "Armor", js(dz.get("armor")), y0, y1)
		y = _kv(y, "Jewels", js(dz.get("jewels")), y0, y1)
		y = _kv(y, "Previous clan", js(dz.get("previousClan")) if js(dz.get("previousClan")) != "" else "-", y0, y1)
		var cls: PackedStringArray = []
		for c in ja(dz.get("classes")):
			cls.append(("* " if jb(c.get("base")) else "") + "%s %d" % [js(c.get("name")), ji(c.get("level"))])
		if not cls.is_empty():
			y = _para(y, " - ".join(cls), GREY, y0, y1)
		if visible_row(y, y0, y1, 28):
			button(22, y + 2, 150, 24, "Accept" if jb(ap.get("online")) else "Accept (offline)", "accept", true, {"c": cid, "n": js(ap.get("name"))})
			button(180, y + 2, 100, 24, "Decline", "decline", true, {"c": cid, "n": js(ap.get("name"))})
		y += 32
	scroll_max = maxf(y + scroll - y1, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)


static func _age(m: int) -> String:
	if m < 1:
		return "just now"
	if m < 60:
		return "%dm ago" % m
	if m < 1440:
		return "%dh ago" % (m / 60)
	return "%dd ago" % (m / 1440)
