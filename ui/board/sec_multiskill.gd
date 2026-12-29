extends "res://ui/board/section.gd"
##
## Multiskills (docs_ul_board_spec.md 5): learn skills of any class. Race
## tabs (+ Remove Skills) -> class tier -> class cards (ui/board/
## multiskill.json) -> the class's skill list from the server, 6 a page,
## with a stat filter. Only the Ultralight paths are used:
##   _bbssp                                  -> l2sp(n), l2tier(t)
##   _bbsmultiskill;uiClass;<cls>;<page>;<mask>          -> l2skills({...})
##   _bbsmultiskill;uiLearn;<id>,<lvl>;<cls>;<page>;<mask>  (checks + charges items)
##   _bbsmultiskill;uiLearnMax;<id>;<cls>;<page>;<mask>
##   _bbsmultiskill;uiMySkills -> l2myBegin() l2myAdd([...]) l2myDone()
##   _bbsmultiskill;uiRemove;<id>
## (never the old native `learn` path: it skips the item cost).
## Results are system chat lines; the list and SP are pushed again.

const TIERS := ["Starting", "1st Class", "2nd Class", "3rd Class"]
const TIER_NAMES := ["Starting Class", "First Class", "Second Class", "Third Class"]
const FILTERS := [["P.Atk", 1], ["M.Atk", 2], ["P.Def", 4], ["M.Def", 8], ["Cast Spd", 16],
	["Atk Spd", 32], ["Max HP", 64], ["Max MP", 128], ["Crit Rate", 256], ["Crit Dmg", 512],
	["M.Crit Rate", 1024], ["M.Crit Dmg", 2048], ["Speed", 4096], ["Evasion", 8192], ["Accuracy", 16384]]
const SROW := 66.0

var races: Array = []
var race := 0                  # races.size() = Remove Skills
var tier := -1                 # -1: preselect the player's own on the first l2tier
var cls := -1                  # the class whose skills are shown; -1 = class cards
var page := 0
var mask := 0
var filter_open := false
var sp := -1
var my_tier := -1
var skills := {}               # last l2skills
var loading := false
var my_accum: Array = []
var my_list = null             # Array once l2myDone arrived
var remove_pending := {}       # skill id -> true (removed optimistically)


func _init() -> void:
	key = "multiskill"
	label = "Multiskills"
	var p := "res://ui/board/multiskill.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Array:
			races = d


func on_show() -> void:
	hub.send("_bbssp")


func on_hide() -> void:
	mask = 0
	filter_open = false


func on_call(name: String, arg: Variant) -> void:
	match name:
		"l2sp":
			sp = int(arg) if arg != null else sp
		"l2tier":
			my_tier = clampi(int(arg) if arg != null else 0, 0, 3)
			if tier < 0:
				tier = my_tier
		"l2skills":
			if arg is Dictionary:
				skills = arg
				loading = false
				page = int(arg.get("page", page))
		"l2myBegin":
			my_accum = []
		"l2myAdd":
			if arg is Array:
				my_accum.append_array(arg)
		"l2myDone":
			my_list = my_accum
			my_accum = []
			remove_pending = {}


func _sp() -> int:
	if sp >= 0:
		return sp
	if hub.world != null and hub.world.get("me") is Dictionary:
		return int(hub.world.me.get("sp", 0))
	return 0


func _ask_list() -> void:
	loading = true
	hub.send("_bbsmultiskill;uiClass;%d;%d;%d" % [cls, page, mask])


func _skill(id: int) -> Dictionary:
	for s in skills.get("skills", []):
		if int(s["id"]) == id:
			return s
	return {}


static func _items_ok(items: Array) -> bool:
	for it in items:
		if int(it.get("owned", 0)) < int(it.get("count", 0)):
			return false
	return true


static func _cost_text(items: Array) -> String:
	var parts: PackedStringArray = []
	for it in items:
		parts.append("%s %s (%s after)" % [commas(int(it["count"])), str(it["name"]), commas(int(it.get("owned", 0)) - int(it["count"]))])
	return ", ".join(parts)


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"race":
			race = int(a["i"])
			cls = -1
			filter_open = false
			hub.scroll = 0.0
			if race >= races.size():
				my_list = null
				hub.send("_bbsmultiskill;uiMySkills")
		"tier":
			tier = int(a["i"])
			hub.scroll = 0.0
		"class":
			cls = int(a["c"])
			page = 0
			skills = {}
			hub.scroll = 0.0
			_ask_list()
		"back":
			cls = -1
			filter_open = false
			hub.scroll = 0.0
		"page":
			page = clampi(page + int(a["d"]), 0, maxi(int(skills.get("totalPages", 1)) - 1, 0))
			hub.scroll = 0.0
			_ask_list()
		"filter":
			filter_open = not filter_open
		"fbit":
			mask ^= int(a["b"])
		"fclear":
			mask = 0
		"fapply":
			filter_open = false
			page = 0
			hub.scroll = 0.0
			_ask_list()
		"learn":
			var s := _skill(int(a["sid"]))
			if s.is_empty():
				return {}
			var items: Array = s.get("items", [])
			if items.is_empty():
				_learn(s)
				return {}
			return {"confirm": ["Learn %s Lv.%d for %s SP and %s?" % [str(s["name"]), int(s["lvl"]), commas(int(s["sp"])), _cost_text(items)],
				hit_extra({"what": "learn", "sid": int(s["id"])})]}
		"max":
			var s := _skill(int(a["sid"]))
			if s.is_empty():
				return {}
			var items: Array = s.get("maxItems", [])
			if items.is_empty():
				_learn_max(s)
				return {}
			return {"confirm": ["Learn %s up to Lv.%d for %s SP and %s? Every level in the chain is paid." % [str(s["name"]), int(s["maxLvl"]), commas(int(s["maxSp"])), _cost_text(items)],
				hit_extra({"what": "max", "sid": int(s["id"])})]}
		"remove":
			return {"confirm": ["Remove %s? It can be learned again later." % str(a["n"]), hit_extra({"what": "remove", "sid": int(a["sid"])})]}
	return {}


func _learn(s: Dictionary) -> void:
	hub.send("_bbsmultiskill;uiLearn;%d,%d;%d;%d;%d" % [int(s["id"]), int(s["lvl"]), cls, page, mask])


func _learn_max(s: Dictionary) -> void:
	hub.send("_bbsmultiskill;uiLearnMax;%d;%d;%d;%d" % [int(s["id"]), cls, page, mask])


func on_confirm(data: Dictionary, yes: bool) -> void:
	if not yes:
		return
	var sid := int(data.get("sid", 0))
	match str(data.get("what", "")):
		"learn":
			var s := _skill(sid)
			if not s.is_empty():
				_learn(s)
		"max":
			var s := _skill(sid)
			if not s.is_empty():
				_learn_max(s)
		"remove":
			remove_pending[sid] = true
			hub.send("_bbsmultiskill;uiRemove;%d" % sid)


func test(arg: String) -> void:
	# --board-test=multiskill:<race>[,<classId>]
	var p := arg.split(",")
	act({"id": "race", "i": int(p[0])})
	if p.size() > 1:
		act({"id": "class", "c": int(p[1])})


# -------------------------------------------------------------------- draw

func draw(x: float, y: float, w: float, h: float) -> void:
	var names: Array = []
	for r in races:
		names.append(str(r["label"]).replace("Dark Elf", "D.Elf"))
	names.append("Remove")
	hub.tabs_id(x, y, names, floorf(w / names.size()), race, "race", hit_extra())
	hub.tab_page(x, y + 22, w, h - 22)
	var by := y + 28.0
	hub.label_r(x + w - 8, by + 4, "SP: " + commas(_sp()), hub.YELLOW)
	if race >= races.size():
		_draw_remove(x, by, w, h - (by - y))
	elif cls < 0:
		_draw_classes(x, by, w, h - (by - y))
	else:
		_draw_skills(x, by, w, h - (by - y))


func _draw_classes(x: float, y: float, w: float, h: float) -> void:
	var t := maxi(tier, 0)
	var bw := 74.0
	for i in TIERS.size():
		var allowed := my_tier < 0 or i <= my_tier
		var r: Rect2 = hub.at(x + 6 + i * (bw + 2), y, bw, 22)
		hub.hw.split9(hub.CT + ("Button_DF_Down" if i == t else ("Button_DF" if allowed else "Button_DF_Disable")), r, [4, 24, 28], [5, 21, 26])
		hub.label_c(x + 6 + i * (bw + 2) + bw * 0.5, y + 4, TIERS[i], hub.YELLOW if i == t else (hub.CAPTION if allowed else hub.OFF))
		if allowed:
			hub._hit(r, "tier", hit_extra({"i": i}))
	var list: Array = []
	if race < races.size():
		for c in races[race].get("classes", []):
			if str(c.get("tier", "")) == TIER_NAMES[t]:
				list.append(c)
	var area := Rect2(x + 6, y + 28, w - 12, h - 34)
	var cols := 3 if area.size.x >= 420 else 2
	var cw := floorf((area.size.x - 8 - (cols - 1) * 4) / cols)
	var rh := 34.0
	hub.set_scroll(area, ceili(list.size() / float(cols)) * (rh + 4))
	var ricon := str(races[race].get("icon", "")) if race < races.size() else ""
	for i in list.size():
		var px := area.position.x + (i % cols) * (cw + 4)
		var py: float = area.position.y + (i / cols) * (rh + 4) - hub.scroll
		if not hub.inside(py, rh):
			continue
		hub.box(px, py, cw, rh)
		hub.icon(ricon, px + 4, py + 3, 28)
		hub.label(px + 38, py + 10, hub.fit(str(list[i]["name"]), cw - 44), hub.TEXT)
		hub._hit(hub.at(px, py, cw, rh), "class", hit_extra({"c": int(list[i]["id"])}))
	if list.is_empty():
		hub.label(area.position.x + 6, area.position.y + 6, "No classes.", hub.DIM)


func _draw_skills(x: float, y: float, w: float, h: float) -> void:
	hub.button(x + 6, y - 1, 56, 22, "Back", "back", true, hit_extra())
	var cname := str(skills.get("className", "Class %d" % cls))
	hub.label(x + 68, y + 4, hub.fit(cname, w - 260), hub.CAPTION)
	hub.button(x + w - 170, y - 1, 70, 22, "Filter" + (" *" if mask != 0 else ""), "filter", true, hit_extra())
	if filter_open:
		_draw_filter(x + 6, y + 26, w - 12, h - 32)
		return
	var total := maxi(int(skills.get("totalPages", 1)), 1)
	var pager_h := 26.0 if total > 1 else 0.0
	var area := Rect2(x + 6, y + 26, w - 12, h - 32 - pager_h)
	var list: Array = skills.get("skills", [])
	hub.set_scroll(area, list.size() * (SROW + 3))
	if skills.has("err"):
		hub.para(area.position.x + 6, area.position.y + 6, area.size.x - 12, str(skills["err"]), hub.RED)
		return
	if loading and list.is_empty():
		hub.label(area.position.x + 6, area.position.y + 6, "Loading skills...", hub.DIM)
		return
	if list.is_empty():
		hub.label(area.position.x + 6, area.position.y + 6, "No skills match these filters." if mask != 0 else "No skills available at your level.", hub.DIM)
	var aw := area.size.x - 6.0
	for i in list.size():
		var s: Dictionary = list[i]
		var py: float = area.position.y + i * (SROW + 3) - hub.scroll
		if not hub.inside(py, SROW):
			continue
		var px := area.position.x
		hub.box(px, py, aw, SROW)
		hub.icon(str(s.get("icon", "")), px + 5, py + 5, 32)
		var tx := px + 44.0
		var tw := aw - 44.0 - 100.0
		hub.label(tx, py + 4, hub.fit("%s Lv.%d" % [str(s["name"]), int(s["lvl"])], tw - 70), hub.CAPTION)
		hub.label_r(tx + tw, py + 4, "SP " + commas(int(s.get("sp", 0))), hub.YELLOW if _sp() >= int(s.get("sp", 0)) else hub.RED)
		var dl: PackedStringArray = hub.wrap(str(s.get("desc", "")), tw)
		for k in mini(dl.size(), 2):
			hub.label(tx, py + 19 + k * 13, dl[k] if k == 0 or dl.size() <= 2 else hub.fit(dl[k] + " ...", tw), hub.GREY)
		var items: Array = s.get("items", [])
		var cx := tx
		for it in items:
			var ok := int(it.get("owned", 0)) >= int(it.get("count", 0))
			var t := "%s %s (%s)" % [commas(int(it["count"])), str(it["name"]), commas(int(it.get("owned", 0)))]
			hub.label(cx, py + 47, hub.fit(t, tx + tw - cx), hub.GREEN if ok else hub.RED)
			cx += hub.text_w(t) + 12.0
			if cx > tx + tw:
				break
		var bx := px + aw - 94.0
		hub.button(bx, py + 6, 88, 24, "Learn", "learn", _items_ok(items), hit_extra({"sid": int(s["id"])}))
		if int(s.get("maxLvl", 0)) > int(s["lvl"]):
			hub.button(bx, py + 34, 88, 24, "Max Lv.%d" % int(s["maxLvl"]), "max", _items_ok(s.get("maxItems", [])), hit_extra({"sid": int(s["id"])}))
	if total > 1:
		var py2 := area.end.y + 3
		var cxm := x + w * 0.5
		hub.button(cxm - 130, py2, 70, 22, "Prev", "page", page > 0, hit_extra({"d": -1}))
		hub.label_c(cxm, py2 + 4, "Page %d / %d" % [page + 1, total], hub.TEXT)
		hub.button(cxm + 60, py2, 70, 22, "Next", "page", page < total - 1, hit_extra({"d": 1}))


func _draw_filter(x: float, y: float, w: float, h: float) -> void:
	hub.box(x, y, w, h)
	hub.label(x + 8, y + 6, "Show skills that raise:", hub.GOLD)
	var cols := 3
	var cw := floorf((w - 16) / cols)
	for i in FILTERS.size():
		var f: Array = FILTERS[i]
		var fx := x + 10 + (i % cols) * cw
		var fy := y + 28 + (i / cols) * 26
		hub.checkbox(fx, fy, (mask & int(f[1])) != 0, str(f[0]), "fbit", hit_extra({"b": int(f[1])}))
	var by := y + h - 30
	hub.button(x + 10, by, 80, 24, "Clear", "fclear", true, hit_extra())
	hub.button(x + w - 90, by, 80, 24, "Apply", "fapply", true, hit_extra())


func _draw_remove(x: float, y: float, w: float, h: float) -> void:
	hub.label(x + 8, y + 4, "Remove learned multiskills", hub.CAPTION)
	var area := Rect2(x + 6, y + 24, w - 12, h - 30)
	if my_list == null:
		hub.set_scroll(area, 0)
		hub.label(area.position.x + 6, area.position.y + 6, "Loading your skills...", hub.DIM)
		return
	var list: Array = []
	for s in my_list:
		if not remove_pending.has(int(s["id"])):
			list.append(s)
	var rh := 36.0
	hub.set_scroll(area, list.size() * (rh + 2))
	if list.is_empty():
		hub.label(area.position.x + 6, area.position.y + 6, "You have no removable multiskills.", hub.DIM)
	var aw := area.size.x - 6.0
	for i in list.size():
		var s: Dictionary = list[i]
		var py: float = area.position.y + i * (rh + 2) - hub.scroll
		if not hub.inside(py, rh):
			continue
		var px := area.position.x
		hub.box(px, py, aw, rh)
		hub.icon(str(s.get("icon", "")), px + 3, py + 3, 30)
		hub.label(px + 40, py + 11, hub.fit("%s Lv.%d" % [str(s["name"]), int(s.get("lvl", 1))], aw - 140), hub.TEXT)
		hub.button(px + aw - 84, py + 6, 78, 24, "Remove", "remove", true, hit_extra({"sid": int(s["id"]), "n": str(s["name"])}))
