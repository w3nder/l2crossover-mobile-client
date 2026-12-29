extends "res://ui/rwnd.gd"
##
## Rebirth (docs_ul_board_spec.md 11; desktop view 40): sacrifice one weapon,
## a full armor set and every jewel of the current tier to be reborn. Laid
## out like the retail warehouse / trade window: what you may give on the
## left, the sacrifice on the right, the tally and four buttons below.
##
## Opened by the Rebirth Manager (NPC 1002000 -> token L2CR_OPEN_REBIRTH) or
## the Services menu. `_bbsrebirth;win;<seq>` -> window.l2rebirth({req...});
## `_bbsrebirth;winexec;<seq>;<objId>,...` after a Yes/No (never replayed:
## only `win` is retried, 3 times a second apart, until req >= seq).
## `_bbsrebirth;windc;<seq>` pays with coins instead of the gear, offered only
## when the state has `coin` {name, cost, have} (Grind, Aether; Rebirth.jsx).

const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const ROW := 34.0
const HEAD := 20.0
const KIND := {"W": "Weapon", "A": "Armor", "J": "Jewel"}
const RETRIES := 3

var d := {}
var sel: Array = []                # picked object ids, in pick order
var seq := 0
var _tries := 0
var scroll2 := 0.0                 # the sacrifice pane's own scroll
var scroll2_max := 0.0
var _left := Rect2()
var _right := Rect2()
var plates = null                  # nameplates.gd (set by rw_registry)


func _init() -> void:
	key = "rebirth"
	title = "Rebirth"
	W = 540.0
	H = 400.0
	ul_ids = [40]
	menu_label = "Rebirth"


func show_window() -> void:
	open = true
	request("")


func close() -> void:
	sel = []
	super.close()


func on_token(token: String) -> bool:
	if token == "L2CR_OPEN_REBIRTH":
		show_window()
		if plates != null:
			plates.raise("rw:" + key)
		return true
	return false


func on_ul_other(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		close()


## Ask for state (ids "" ) or execute with the picked object ids; coins = pay
## with coins instead of the gear.
func request(ids: String, coins := false) -> void:
	seq += 1
	_tries = 0
	if coins:
		send("_bbsrebirth;windc;%d" % seq)
	elif ids == "":
		send("_bbsrebirth;win;%d" % seq)
	else:
		send("_bbsrebirth;winexec;%d;%s" % [seq, ids])
	_retry_later(seq)


## The coin offer of the next rebirth, {} when the server sends none.
func _coin() -> Dictionary:
	if d.is_empty() or bool(d.get("maxed", false)):
		return {}
	var c: Variant = d.get("coin", null)
	return c if c is Dictionary else {}


func _can_coin() -> bool:
	var c := _coin()
	return not c.is_empty() and bool(d.get("levelOk", false)) and int(c.get("have", 0)) >= int(c.get("cost", 0))


func _retry_later(want: int) -> void:
	if world == null:
		return
	world.get_tree().create_timer(1.0).timeout.connect(func() -> void:
		if want != seq or int(d.get("req", -1)) >= want or not open:
			return
		_tries += 1
		if _tries > RETRIES:
			return
		send("_bbsrebirth;win;%d" % want)
		_retry_later(want))


func on_call(name: String, arg: Variant) -> void:
	if name != "l2rebirth" or not (arg is Dictionary):
		return
	d = arg
	var live := {}
	for r in d.get("avail", []):
		live[int(r["o"])] = true
	sel = sel.filter(func(o) -> bool: return live.has(int(o)))
	if d.has("flash"):
		sel = []


# ------------------------------------------------------------------ model

func _by_id() -> Dictionary:
	var m := {}
	for r in d.get("avail", []):
		m[int(r["o"])] = r
	return m


func _rows() -> Array:
	var m := _by_id()
	var out: Array = []
	for o in sel:
		if m.has(int(o)):
			out.append(m[int(o)])
	return out


static func _cheapest(a: Dictionary, b: Dictionary) -> bool:
	var ea := int(a.get("e", 0))
	var eb := int(b.get("e", 0))
	if ea != eb:
		return ea < eb
	return int(a.get("q", 0)) < int(b.get("q", 0))


func _armor_label(t: String) -> String:
	return str((d.get("armorLabel", {}) as Dictionary).get(t, t))


## The server's checks, mirrored for the footer (Rebirth.jsx validate).
func validate(rows: Array) -> Dictionary:
	var totals: Dictionary = d.get("armorTotal", {})
	var jewel_total := int(d.get("jewelTotal", 0))
	var weapons := rows.filter(func(r) -> bool: return r["k"] == "W")
	var armor := rows.filter(func(r) -> bool: return r["k"] == "A")
	var jewels := rows.filter(func(r) -> bool: return r["k"] == "J")
	var types := {}
	var armor_ids := {}
	var jewel_ids := {}
	for r in armor:
		types[str(r.get("t", ""))] = true
		armor_ids[int(r["i"])] = true
	for r in jewels:
		jewel_ids[int(r["i"])] = true
	var type := str(types.keys()[0]) if types.size() == 1 else ""
	var need := int(totals.get(type, 0)) if type != "" else 0
	var reason := ""
	if types.size() > 1:
		reason = "Armor pieces must all be from the same set."
	elif weapons.size() > 1:
		reason = "Pick only one weapon."
	elif armor.size() != armor_ids.size():
		reason = "The same armor piece was picked twice."
	elif jewels.size() != jewel_ids.size():
		reason = "The same jewel was picked twice."
	elif weapons.is_empty():
		reason = "Pick a weapon."
	elif type == "":
		reason = "Pick a full armor set."
	elif armor_ids.size() < need:
		reason = "The %s set needs %d more piece(s)." % [_armor_label(type), need - armor_ids.size()]
	elif jewel_ids.size() < jewel_total:
		reason = "Pick %d more jewel(s)." % (jewel_total - jewel_ids.size())
	return {"ok": reason == "", "reason": reason, "type": type, "w": weapons.size(),
		"a": armor_ids.size(), "an": need, "j": jewel_ids.size(), "jn": jewel_total}


## Picking replaces: a weapon supersedes the picked one, armor of another
## type clears that set, a second copy of a piece / jewel swaps it.
func pick(o: int) -> void:
	var m := _by_id()
	if not m.has(o):
		return
	var r: Dictionary = m[o]
	var kept: Array = []
	for so in sel:
		if not m.has(int(so)):
			continue
		var p: Dictionary = m[int(so)]
		var keep := true
		match str(r["k"]):
			"W":
				keep = p["k"] != "W"
			"A":
				keep = p["k"] != "A" or (str(p.get("t", "")) == str(r.get("t", "")) and int(p["i"]) != int(r["i"]))
			"J":
				keep = p["k"] != "J" or int(p["i"]) != int(r["i"])
		if keep:
			kept.append(so)
	kept.append(o)
	sel = kept


func auto_pick() -> void:
	var avail: Array = d.get("avail", [])
	var out: Array = []
	var weapons := avail.filter(func(r) -> bool: return r["k"] == "W")
	weapons.sort_custom(_cheapest)
	if not weapons.is_empty():
		out.append(int(weapons[0]["o"]))
	var best_cost := -1
	var best_picks: Array = []
	var totals: Dictionary = d.get("armorTotal", {})
	for t in totals:
		var groups := {}
		for r in avail:
			if r["k"] == "A" and str(r.get("t", "")) == str(t):
				if not groups.has(int(r["i"])):
					groups[int(r["i"])] = []
				groups[int(r["i"])].append(r)
		if groups.size() < int(totals[t]) or groups.is_empty():
			continue
		var cost := 0
		var picks: Array = []
		for id in groups:
			var g: Array = groups[id]
			g.sort_custom(_cheapest)
			cost += int(g[0].get("e", 0))
			picks.append(int(g[0]["o"]))
		if best_cost < 0 or cost < best_cost:
			best_cost = cost
			best_picks = picks
	out.append_array(best_picks)
	var jewels := {}
	for r in avail:
		if r["k"] == "J":
			if not jewels.has(int(r["i"])):
				jewels[int(r["i"])] = []
			jewels[int(r["i"])].append(r)
	for id in jewels:
		var g: Array = jewels[id]
		g.sort_custom(_cheapest)
		out.append(int(g[0]["o"]))
	sel = out


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"add":
			pick(int(a["o"]))
		"drop":
			sel.erase(int(a["o"]))
		"refresh":
			request("")
		"auto":
			auto_pick()
		"clear":
			sel = []
		"rebirth":
			var v := validate(_rows())
			if not v["ok"]:
				return {}
			return {"confirm": ["Sacrifice %d items and be reborn at Lv %d? The items are destroyed." % [sel.size(), int(d.get("postLevel", 1))], {"what": "exec"}]}
		"coins":
			if not _can_coin():
				return {}
			var c := _coin()
			return {"confirm": ["Pay %d %s and be reborn at Lv %d? No gear is taken." % [int(c.get("cost", 0)), str(c.get("name", "")), int(d.get("postLevel", 1))], {"what": "coins"}]}
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if yes and data is Dictionary and str(data.get("what", "")) == "coins":
		request("", true)
		return
	if yes and data is Dictionary and str(data.get("what", "")) == "exec" and not sel.is_empty():
		var ids: PackedStringArray = []
		for o in sel:
			ids.append(str(int(o)))
		request(",".join(ids))


# ------------------------------------------------------------------ scroll

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	W = floorf(clampf(screen.x / u - 16.0, 460.0, 600.0))
	H = floorf(clampf(screen.y / u - 16.0, 300.0, 420.0))
	return super.rect(screen)


func scroll_area() -> Rect2:
	return _left.merge(_right) if _left.size != Vector2.ZERO else Rect2()


func scroll_by(dy_screen: float) -> void:
	var on_right := false
	if world != null and _right.size != Vector2.ZERO:
		var mp: Vector2 = world.get_viewport().get_mouse_position()
		var rr := Rect2(pos + _right.position * hw.u, _right.size * hw.u)
		on_right = rr.has_point(mp)
	if on_right:
		scroll2 = clampf(scroll2 - dy_screen / hw.u, 0.0, maxf(scroll2_max, 0.0))
	else:
		super.scroll_by(dy_screen)


# ------------------------------------------------------------------ draw

func _icon(name: String, x: float, y: float, size := 32.0) -> void:
	var r := at(x, y, size, size)
	hw.ci.draw_rect(r, Color(0, 0, 0, 0.6), true)
	var t: Texture2D = ShortcutWnd.icon_tex(name) if name != "" else null
	if t == null:
		t = ShortcutWnd.icon_tex("etc_question_mark_i00")
	if t != null:
		hw.ci.draw_texture_rect(t, r.grow(-1.0 * hw.u), false)
	hw.ci.draw_rect(r, Color8(90, 80, 60), false, 1.0)


func _label_of(r: Dictionary) -> String:
	return ("+%d " % int(r["e"]) if int(r.get("e", 0)) > 0 else "") + str(r.get("n", ""))


func draw_body(_o: Vector2) -> void:
	var v := validate(_rows())
	# Header + pills.
	box(8, 36, W - 16, 44)
	if d.is_empty():
		label(16, 42, "Loading...", DIM)
	else:
		var head := "Rebirth  Lv. %d" % int(d.get("count", 0))
		label(16, 41, head, CAPTION)
		if not bool(d.get("maxed", false)):
			label(30 + text_w(head), 41, "Next: " + str(d.get("tier", "")), YELLOW)
		var pills: Array = [["Level %d / %d" % [int(d.get("myLevel", 0)), int(d.get("reqLevel", 0))], GREEN if bool(d.get("levelOk", false)) else RED],
			["Resets to Lv %d" % int(d.get("postLevel", 1)), GREY]]
		if d.has("reward"):
			pills.append(["Reward: " + str(d["reward"]), GOLD])
		if int(d.get("clanRep", 0)) > 0:
			pills.append(["Clan Rep +%d" % int(d["clanRep"]), GOLD])
		var coin := _coin()
		if not coin.is_empty():
			pills.append(["Or %d %s (have %d)" % [int(coin.get("cost", 0)), str(coin.get("name", "")), int(coin.get("have", 0))], GREEN if int(coin.get("have", 0)) >= int(coin.get("cost", 0)) else GREY])
		var px := W - 16.0
		for i in range(pills.size() - 1, -1, -1):
			var t := str(pills[i][0])
			label_r(px, 41, t, pills[i][1])
			px -= text_w(t) + 14.0
			if px < W * 0.45:
				break
		var msg := ""
		var col := GREY
		if d.has("flash"):
			msg = str(d["flash"])
			col = GREEN
		elif d.has("flashErr"):
			msg = str(d["flashErr"])
			col = RED
		elif bool(d.get("maxed", false)):
			msg = "Every tier has been sacrificed and conquered. Nothing is left to give."
			col = GREEN
		elif not bool(d.get("levelOk", false)):
			msg = str(d.get("reason", ""))
			col = RED
		else:
			msg = "Tap an item on the left to move it into the sacrifice. Augmented weapons are never listed."
		label(16, 59, fit(msg, W - 32), col)
	# Panes.
	var py := 86.0
	var foot := 58.0
	var ph := H - py - foot - 4.0
	var pw := floorf((W - 16 - 6) * 0.5)
	box(8, py, pw, ph)
	box(8 + pw + 6, py, pw, ph)
	label(16, py + 4, "Available to sacrifice", GOLD)
	label(16 + pw + 6, py + 4, "Sacrifice", GOLD)
	_left = Rect2(10, py + 22, pw - 4, ph - 26)
	_right = Rect2(10 + pw + 6, py + 22, pw - 4, ph - 26)
	_draw_left(_left)
	_draw_right(_right, v)
	# Footer.
	var fy := H - foot
	var tally := "Weapon %d/1   Armor %d/%d   Jewels %d/%d" % [v["w"], v["a"], v["an"], v["j"], v["jn"]]
	label(14, fy, tally, GREEN if v["ok"] else TEXT)
	if not v["ok"] and not sel.is_empty():
		label_r(W - 14, fy, fit(str(v["reason"]), W - 40 - text_w(tally)), RED)
	var has_coin := not _coin().is_empty()
	var nb := 5 if has_coin else 4
	var bw := floorf((W - 16 - (nb - 1) * 6) / float(nb))
	var by := fy + 20
	button(8, by, bw, 26, "Refresh", "refresh")
	button(8 + (bw + 6), by, bw, 26, "Auto-pick", "auto", not d.is_empty())
	button(8 + (bw + 6) * 2, by, bw, 26, "Clear", "clear", not sel.is_empty())
	var can := not d.is_empty() and not bool(d.get("maxed", false)) and bool(d.get("levelOk", false)) and bool(v["ok"])
	button(8 + (bw + 6) * 3, by, bw, 26, "Rebirth", "rebirth", can)
	if has_coin:
		button(8 + (bw + 6) * 4, by, bw, 26, "Pay coins", "coins", _can_coin())


func _draw_left(area: Rect2) -> void:
	var picked := {}
	for o in sel:
		picked[int(o)] = true
	var free: Array = []
	for r in d.get("avail", []):
		if not picked.has(int(r["o"])):
			free.append(r)
	var lay: Array = []          # [kind, data...]
	var groups: Array = [["Weapons", free.filter(func(r) -> bool: return r["k"] == "W")]]
	for t in (d.get("armorTotal", {}) as Dictionary):
		groups.append(["%s Armor" % _armor_label(str(t)), free.filter(func(r) -> bool: return r["k"] == "A" and str(r.get("t", "")) == str(t))])
	groups.append(["Jewels", free.filter(func(r) -> bool: return r["k"] == "J")])
	for g in groups:
		if (g[1] as Array).is_empty():
			continue
		lay.append(["head", str(g[0]), str((g[1] as Array).size()), TEXT])
		for r in g[1]:
			lay.append(["row", r, "add"])
	var miss: Array = d.get("missing", [])
	if not miss.is_empty():
		lay.append(["head", "Still missing", "", RED])
		var order: Array = []
		var by_g := {}
		for m in miss:
			var gk := str(m.get("g", ""))
			if not by_g.has(gk):
				by_g[gk] = []
				order.append(gk)
			by_g[gk].append(m)
		for gk in order:
			lay.append(["head", gk, str((by_g[gk] as Array).size()), DIM])
			for m in by_g[gk]:
				lay.append(["miss", m])
	_draw_list(area, lay, scroll, true)


func _draw_right(area: Rect2, v: Dictionary) -> void:
	var rows := _rows()
	var lay: Array = []
	var wl := rows.filter(func(r) -> bool: return r["k"] == "W")
	var al := rows.filter(func(r) -> bool: return r["k"] == "A")
	var jl := rows.filter(func(r) -> bool: return r["k"] == "J")
	if not wl.is_empty():
		lay.append(["head", "Weapon", "%d / 1" % wl.size(), GREEN if wl.size() == 1 else TEXT])
		for r in wl:
			lay.append(["row", r, "drop"])
	if not al.is_empty():
		var t := str(v["type"])
		var cap := ("%s Armor" % _armor_label(t)) if t != "" else "Armor"
		lay.append(["head", cap, "%d / %d" % [v["a"], v["an"]], GREEN if (int(v["an"]) > 0 and int(v["a"]) >= int(v["an"])) else TEXT])
		for r in al:
			lay.append(["row", r, "drop"])
	if not jl.is_empty():
		lay.append(["head", "Jewels", "%d / %d" % [v["j"], v["jn"]], GREEN if (int(v["jn"]) > 0 and int(v["j"]) >= int(v["jn"])) else TEXT])
		for r in jl:
			lay.append(["row", r, "drop"])
	if lay.is_empty():
		var hint: PackedStringArray = self.wrap("Nothing picked yet. Tap items on the left, or Auto-pick the cheapest legal set.", area.size.x - 12)
		for i in hint.size():
			label(area.position.x + 6, area.position.y + 4 + i * 14, hint[i], DIM)
	_draw_list(area, lay, scroll2, false)


func _draw_list(area: Rect2, lay: Array, sc: float, left: bool) -> void:
	var total := 0.0
	for e in lay:
		total += HEAD if e[0] == "head" else ROW + 2
	var mx := maxf(total - area.size.y, 0.0)
	if left:
		scroll_max = mx
		scroll = clampf(scroll, 0.0, mx)
		sc = scroll
	else:
		scroll2_max = mx
		scroll2 = clampf(scroll2, 0.0, mx)
		sc = scroll2
	if mx > 0.0:
		var bh := maxf(area.size.y * area.size.y / total, 14.0)
		hw.ci.draw_rect(at(area.end.x - 2, area.position.y, 2, area.size.y), Color(0, 0, 0, 0.35), true)
		hw.ci.draw_rect(at(area.end.x - 2, area.position.y + (area.size.y - bh) * (sc / mx), 2, bh), Color8(176, 155, 121, 200), true)
	var y := area.position.y - sc
	var aw := area.size.x - 6.0
	var x := area.position.x
	for e in lay:
		var h := HEAD if e[0] == "head" else ROW
		var vis := y >= area.position.y - 0.5 and y + h <= area.end.y + 0.5
		if vis:
			match str(e[0]):
				"head":
					label(x + 4, y + 3, fit(str(e[1]), aw - 60), e[3])
					label_r(x + aw - 4, y + 3, str(e[2]), e[3])
					hw.ci.draw_rect(at(x + 2, y + 17, aw - 4, 1), Color8(110, 95, 70, 140), true)
				"row":
					var r: Dictionary = e[1]
					_hit(at(x, y, aw, ROW), str(e[2]), {"o": int(r["o"])})
					hw.ci.draw_rect(at(x, y, aw, ROW), Color(0, 0, 0, 0.22), true)
					_icon(str(r.get("c", "")), x + 1, y + 1, 32)
					var kind := _armor_label(str(r.get("t", ""))) if r["k"] == "A" else str(KIND.get(str(r["k"]), ""))
					var kw := text_w(kind)
					var nw := aw - 40 - kw - 10 - (14.0 if int(r.get("q", 0)) == 1 else 0.0)
					label(x + 38, y + 10, fit(_label_of(r), nw), TEXT)
					if int(r.get("q", 0)) == 1:
						label(x + 38 + minf(text_w(_label_of(r)), nw) + 4, y + 10, "E", YELLOW)
					label_r(x + aw - 4, y + 10, kind, DIM)
				"miss":
					var m: Dictionary = e[1]
					_icon(str(m.get("c", "")), x + 1, y + 1, 32)
					hw.ci.draw_rect(at(x + 1, y + 1, 32, 32), Color(0, 0, 0, 0.5), true)
					label(x + 38, y + 10, fit(str(m.get("n", "")), aw - 44), OFF)
		y += HEAD if e[0] == "head" else ROW + 2
