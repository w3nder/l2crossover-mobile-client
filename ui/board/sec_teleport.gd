extends "res://ui/board/section.gd"
##
## Teleport (docs_ul_board_spec.md 4): the board's gatekeeper
## (ui/board/gatekeeper.json from gatekeeperData.js; Catacombs moved under
## Hunting Zones like the desktop), raid boss status and Kamaloka.
## A spot is tapped once to select it, then "Go" sends `_bbsteleport;<key>`
## (no accidental teleports on a phone). The server closes the board with
## L2CR_CLOSE_BOARD on success; refusals are chat lines.
## Raid pages ask `_ui rbs;<tokens>` -> window.l2rbs({tok: {s, r}}), every
## 30 s while shown; Instances ask `_bbskama;list` -> window.l2kama([...]),
## entering is `_bbskama;enter;<index>` after a confirm.

const ROW := 26.0
const REFRESH_MS := 30000
const ALIVE := Color8(52, 211, 153)
const DEAD := Color8(226, 85, 106)
const NA := Color8(138, 143, 159)

var cats: Array = []           # the categories as this server shows them (_raw after hub.cfg)
var _raw: Array = []
var cat := 0
var sub := -1                  # -1 = the category's page list
var sel := -1                  # selected entry (or Kamaloka row)
var rbs := {}                  # token -> {s, r, t (ms received)}
var kama = null                # Array of {n, lv, r, i} or null (not loaded)
var kama_t := 0
var _asked := 0                # ms of the last rbs / kama request
var _shown := false


func _init() -> void:
	key = "teleport"
	label = "Teleport"
	var p := "res://ui/board/gatekeeper.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Array:
			_raw = d
	cats = _raw


## Gatekeeper.jsx: gkHide removes categories by key, gkAdd inserts this server's own
## categories after the one named `after` (retail: Farm after Hunting Zones), gkExtend
## appends a page inside an existing category (retail: Hellbound under World Areas).
func on_cfg() -> void:
	var hidden: Array = hub.cfg_list("gkHide")
	var menu: Array = []
	for c in _raw:
		if c is Dictionary and not hidden.has(str(c.get("key", ""))):
			menu.append(c)
	for a in hub.cfg_list("gkAdd"):
		if not (a is Dictionary) or not (a.get("cat") is Dictionary):
			continue
		var at := -1
		for i in menu.size():
			if str(menu[i].get("key", "")) == str(a.get("after", "")):
				at = i
		menu.insert(menu.size() if at < 0 else at + 1, a["cat"])
	for x in hub.cfg_list("gkExtend"):
		if not (x is Dictionary) or not (x.get("child") is Dictionary):
			continue
		for i in menu.size():
			if str(menu[i].get("key", "")) == str(x.get("cat", "")) and menu[i].get("children") is Array:
				var c: Dictionary = menu[i].duplicate()
				c["children"] = (c["children"] as Array) + [x["child"]]
				menu[i] = c
	cats = menu
	if cat >= cats.size():
		cat = 0
		sub = -1
		sel = -1


func on_show() -> void:
	_shown = true
	_ask()


func on_hide() -> void:
	_shown = false


func on_call(name: String, arg: Variant) -> void:
	var t := now()
	if name == "l2rbs" and arg is Dictionary:
		for k in arg:
			var v = arg[k]
			if v is Dictionary:
				rbs[str(k)] = {"s": int(v.get("s", -1)), "r": int(v.get("r", 0)), "t": t}
	elif name == "l2kama" and arg is Array:
		kama = arg
		kama_t = t


func _cat() -> Dictionary:
	return cats[cat] if cat < cats.size() else {}


func _entries() -> Array:
	var c := _cat()
	if sub < 0 or not c.has("children"):
		return []
	return c["children"][sub].get("entries", [])


## Ask for live data of what is shown (raid status / Kamaloka).
func _ask() -> void:
	_asked = now()
	var c := _cat()
	if bool(c.get("kama", false)):
		hub.send("_bbskama;list")
		return
	var toks: Array = []
	for e in _entries():
		if e.has("rbs") and not toks.has(str(e["rbs"])):
			toks.append(str(e["rbs"]))
	if not toks.is_empty():
		hub.send("_ui rbs;" + ",".join(PackedStringArray(toks)))


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"cat":
			cat = int(a["i"])
			sub = -1
			sel = -1
			hub.scroll = 0.0
			_ask()
		"sub":
			sub = int(a["i"])
			sel = -1
			hub.scroll = 0.0
			_ask()
		"back":
			sub = -1
			sel = -1
			hub.scroll = 0.0
		"pick":
			sel = int(a["i"])
		"go":
			var es := _entries()
			var i := int(a["i"])
			if i >= 0 and i < es.size():
				# A server that charges for raid boss teleports (gkRaidFee) asks first.
				var fee: Dictionary = hub.cfg_dict("gkRaidFee")
				if es[i].has("rbs") and not fee.is_empty():
					return {"confirm": ["Teleport to %s? It costs %d %s, taken when you teleport." % [
						str(es[i].get("label", "the raid boss")), int(fee.get("count", 1)), str(fee.get("name", "items"))],
						hit_extra({"what": "tp", "key": str(es[i]["key"])})]}
				hub.send("_bbsteleport;" + str(es[i]["key"]))
		"kama":
			var row: Dictionary = kama[int(a["i"])]
			return {"confirm": ["Enter %s? This uses today's entry." % str(row.get("n", "Kamaloka")),
				hit_extra({"what": "kama", "idx": int(row.get("i", a["i"]))})]}
	return {}


func on_confirm(data: Dictionary, yes: bool) -> void:
	if yes and str(data.get("what", "")) == "kama":
		hub.send("_bbskama;enter;%d" % int(data["idx"]))
	elif yes and str(data.get("what", "")) == "tp":
		hub.send("_bbsteleport;" + str(data["key"]))


func test(arg: String) -> void:
	# --board-test=teleport:<cat>[,<sub>]
	var p := arg.split(",")
	act({"id": "cat", "i": int(p[0])})
	if p.size() > 1:
		act({"id": "sub", "i": int(p[1])})


# -------------------------------------------------------------------- draw

func _status(tok: String) -> Array:
	if not rbs.has(tok):
		return ["...", NA]
	var e: Dictionary = rbs[tok]
	if int(e["s"]) == 1:
		return ["Alive", ALIVE]
	if int(e["s"]) == -1:
		return ["N/A", NA]
	var rem := maxi(0, int(e["r"]) - (now() - int(e["t"])))
	return ["Dead " + countdown(rem) if rem > 0 else "Dead", DEAD]


func draw(x: float, y: float, w: float, h: float) -> void:
	if cats.is_empty():
		hub.label(x + 8, y + 8, "Teleport data missing (run converter/board_export.py).", hub.RED)
		return
	if _shown and now() - _asked > REFRESH_MS:
		var c0 := _cat()
		if bool(c0.get("kama", false)) or _entries().any(func(e) -> bool: return e.has("rbs")):
			_ask()
		else:
			_asked = now()
	var names: Array = []
	for c in cats:
		names.append(str(c["label"]).replace(" Areas", "").replace(" Zones", "").replace(" Bosses", "s"))
	hub.tabs_id(x, y, names, floorf(w / names.size()), cat, "cat", hit_extra())
	hub.tab_page(x, y + 22, w, h - 22)
	var c := _cat()
	var by := y + 29.0
	if bool(c.get("kama", false)):
		hub.label(x + 8, by + 4, "Kamaloka - instant entry, no party or level check", hub.GOLD)
		_draw_kama(Rect2(x + 6, by + 24, w - 12, h - (by + 24 - y) - 6))
		return
	if sub < 0:
		hub.label(x + 8, by + 4, str(c["label"]), hub.YELLOW)
		_draw_pages(c, Rect2(x + 6, by + 24, w - 12, h - (by + 24 - y) - 6))
		return
	var page: Dictionary = c["children"][sub]
	hub.label(x + 8, by + 4, hub.fit(str(c["label"]) + "  >  " + str(page["label"]), w - 90), hub.YELLOW)
	hub.button(x + w - 70, by - 1, 62, 22, "Back", "back", true, hit_extra())
	_draw_entries(Rect2(x + 6, by + 24, w - 12, h - (by + 24 - y) - 6), str(c["key"]))


func _draw_pages(c: Dictionary, area: Rect2) -> void:
	var kids: Array = c.get("children", [])
	var cols := 2
	var cw := floorf((area.size.x - 8 - 4) / cols)
	var rows := ceili(kids.size() / float(cols))
	hub.set_scroll(area, rows * (ROW + 4))
	for i in kids.size():
		var px := area.position.x + (i % cols) * (cw + 4)
		var py: float = area.position.y + (i / cols) * (ROW + 4) - hub.scroll
		if not hub.inside(py, ROW):
			continue
		hub.box(px, py, cw, ROW)
		hub.label(px + 8, py + 6, hub.fit(str(kids[i]["label"]), cw - 50), hub.TEXT)
		hub.label_r(px + cw - 8, py + 6, str((kids[i].get("entries", []) as Array).size()), hub.DIM)
		hub._hit(hub.at(px, py, cw, ROW), "sub", hit_extra({"i": i}))


func _draw_entries(area: Rect2, _ckey: String) -> void:
	var es := _entries()
	hub.set_scroll(area, es.size() * ROW)
	var aw := area.size.x - 6.0
	for i in es.size():
		var e: Dictionary = es[i]
		var py: float = area.position.y + i * ROW - hub.scroll
		if not hub.inside(py, ROW):
			continue
		var px := area.position.x
		if i == sel:
			hub.highlight(px, py, aw, ROW - 1)
		elif i % 2 == 0:
			hub.hw.ci.draw_rect(hub.at(px, py, aw, ROW - 1), Color(0, 0, 0, 0.18), true)
		var right := 8.0
		if i == sel:
			hub.button(px + aw - 54, py + 2, 50, ROW - 4, "Go", "go", true, hit_extra({"i": i}))
			right = 60.0
		if e.has("rbs"):
			var st := _status(str(e["rbs"]))
			hub.label_r(px + aw - right, py + 6, str(st[0]), st[1])
			right += 86.0
		hub.label(px + 8, py + 6, hub.fit(str(e["label"]), aw - right - 12), hub.CAPTION if i == sel else hub.TEXT)
		hub._hit(hub.at(px, py, aw - (60.0 if i == sel else 0.0), ROW), "pick", hit_extra({"i": i}))
	if es.is_empty():
		hub.label(area.position.x + 8, area.position.y + 6, "No spots here.", hub.DIM)


func _draw_kama(area: Rect2) -> void:
	if kama == null:
		hub.label(area.position.x + 8, area.position.y + 6, "Loading instances...", hub.DIM)
		hub.set_scroll(area, 0)
		return
	var list: Array = kama
	hub.set_scroll(area, list.size() * ROW)
	var aw := area.size.x - 6.0
	for i in list.size():
		var r: Dictionary = list[i]
		var py: float = area.position.y + i * ROW - hub.scroll
		if not hub.inside(py, ROW):
			continue
		var px := area.position.x
		if i % 2 == 0:
			hub.hw.ci.draw_rect(hub.at(px, py, aw, ROW - 1), Color(0, 0, 0, 0.18), true)
		hub.label(px + 8, py + 6, hub.fit("%s  Lv.%d" % [str(r.get("n", "")), int(r.get("lv", 0))], aw - 110), hub.TEXT)
		var rem := maxi(0, int(r.get("r", 0)) - (now() - kama_t))
		if rem <= 0:
			hub.button(px + aw - 74, py + 2, 70, ROW - 4, "Enter", "kama", true, hit_extra({"i": i}))
		else:
			hub.label_r(px + aw - 8, py + 6, countdown(rem), DEAD)
	if list.is_empty():
		hub.label(area.position.x + 8, area.position.y + 6, "No instances available.", hub.DIM)
