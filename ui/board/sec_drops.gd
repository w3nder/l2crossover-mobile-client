extends "res://ui/board/section.gd"
##
## Drop Search (docs_ul_board_spec.md 9). Items mode: `_bbs_search_item_ui
## <name>` -> items -> `_bbs_search_drop_ui <id> <page> <col>_<dir>` -> who
## drops it (sortable columns, pager). NPCs mode (premium): `_bbs_search_npc_ui
## <name>` -> NPCs -> `_bbs_npc_view_ui <id>` -> its drop / spoil table.
## Every answer is window.l2drops({"stage": ...}). Teleporting to a monster
## is `_bbs_npc_trace <id>`: the server closes the board (L2CR_CLOSE_BOARD)
## and asks its own Yes/No (ConfirmDlg) - premium only. A server with a teleport
## fee (board cfg dropTpFee, L2 Aether: 1 Vote Coin) has no Premium gate: this
## page asks first and sends `_bbs_npc_trace <id> pay`.

const COLS := [["lvl", "Lvl", 34.0], ["name", "Monster", 0.0], ["amount", "Amount", 64.0],
	["chance", "Chance", 64.0], ["type", "Type", 46.0]]
const ROW := 24.0
const NO_PREM := "Searching NPCs & monsters is available to Premium members only. Get Premium in the Premium tab to browse every NPC and monster, view their full drop and spoil tables, and teleport straight to them."

var mode := 0                  # 0 items, 1 NPCs
var query := ["", ""]
var d := {}                    # the last push
var sel := -1
var note := ""
var waiting := false


func _init() -> void:
	key = "drops"
	label = "Drop Search"


func on_show() -> void:
	hub.send("_bbspremium;ui")


func on_hide() -> void:
	d = {}
	sel = -1
	note = ""


func _fee() -> Dictionary:
	return hub.cfg_dict("dropTpFee")


func _premium() -> bool:
	return not _fee().is_empty() or hub.premium.is_empty() or bool(hub.premium.get("active", false))


func _fee_text() -> String:
	var fee := _fee()
	return "%d %s" % [int(fee.get("count", 1)), str(fee.get("name", "Vote Coin"))]


func on_call(name: String, arg: Variant) -> void:
	if name == "l2drops" and arg is Dictionary:
		d = arg
		if str(d.get("stage", "")) in ["noprem", "npcs", "npc"]:
			mode = 1
		elif str(d.get("stage", "")) == "items":
			mode = 0
		sel = -1
		note = ""
		waiting = false
		if hub != null and hub.open and hub.cur < hub.sections.size() and hub.sections[hub.cur] == self:
			hub.scroll = 0.0


func on_text(_field: String, text: String) -> void:
	query[mode] = text.strip_edges().left(40)
	_search()


## The multisell's Find button (board_hub_wnd.find_drop): Items mode with the name typed in, searched at once.
func find_item(item_name: String) -> void:
	mode = 0
	query[0] = item_name.strip_edges().left(40)
	d = {}
	sel = -1
	note = ""
	hub.scroll = 0.0
	_search()


func _search() -> void:
	var q := str(query[mode])
	if q == "":
		return
	if mode == 1 and not _premium():
		d = {"stage": "noprem"}
		return
	waiting = true
	hub.send(("_bbs_search_item_ui " if mode == 0 else "_bbs_search_npc_ui ") + q)


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"mode":
			mode = int(a["i"])
			d = {}
			sel = -1
			note = ""
			hub.scroll = 0.0
		"field":
			return hub.ask_text("drops:q", "Item name" if mode == 0 else "NPC or monster name", str(query[mode]), 40)
		"search", "crumb":
			_search()
		"item":
			waiting = true
			hub.send("_bbs_search_drop_ui %d 1 lvl_asc" % int(a["item"]))
		"sort":
			var col := str(a["col"])
			var cur_sort := str(d.get("sort", "lvl_asc"))
			var dir := "asc"
			if cur_sort.begins_with(col + "_"):
				dir = "desc" if cur_sort.ends_with("_asc") else "asc"
			waiting = true
			hub.send("_bbs_search_drop_ui %d %d %s_%s" % [int(d.get("itemId", 0)), int(d.get("page", 1)), col, dir])
		"page":
			var p := clampi(int(d.get("page", 1)) + int(a["d"]), 1, maxi(int(d.get("pages", 1)), 1))
			waiting = true
			hub.send("_bbs_search_drop_ui %d %d %s" % [int(d.get("itemId", 0)), p, str(d.get("sort", "lvl_asc"))])
		"row":
			sel = int(a["i"]) if sel != int(a["i"]) else -1
		"npc":
			waiting = true
			hub.send("_bbs_npc_view_ui %d" % int(a["npc"]))
		"trace":
			if not _fee().is_empty():
				return {"confirm": ["Teleport to %s? It costs %s, taken when you teleport." % [str(a.get("name", "this monster")), _fee_text()],
					hit_extra({"what": "trace", "npc": int(a["npc"])})]}
			if not _premium():
				note = "Teleporting to a monster's location is available to Premium members only."
				return {}
			hub.send("_bbs_npc_trace %d" % int(a["npc"]))
		"premium":
			hub.show_section("premium")
	return {}


func on_confirm(data: Dictionary, yes: bool) -> void:
	if yes and str(data.get("what", "")) == "trace":
		hub.send("_bbs_npc_trace %d pay" % int(data["npc"]))


func test(arg: String) -> void:
	# --board-test=drops:<item name>  or  drops:npc=<name>
	if arg.begins_with("item="):
		act({"id": "item", "item": int(arg.trim_prefix("item="))})
		hub.later(2.0, func() -> void: act({"id": "row", "i": 0}))
		return
	if arg.begins_with("view="):
		act({"id": "npc", "npc": int(arg.trim_prefix("view="))})
		return
	if arg.begins_with("npc="):
		mode = 1
		query[1] = arg.trim_prefix("npc=")
	else:
		query[0] = arg
	_search()


# -------------------------------------------------------------------- draw

func draw(x: float, y: float, w: float, h: float) -> void:
	hub.tabs_id(x, y, ["Items", "NPCs & Mobs"], 110.0, mode, "mode", hit_extra())
	hub.tab_page(x, y + 22, w, h - 22)
	var by := y + 29.0
	hub.field(x + 8, by, w - 110, str(query[mode]), "(tap to type a name)", "field", hit_extra())
	hub.button(x + w - 96, by - 1, 88, 24, "Search", "search", str(query[mode]) != "", hit_extra())
	by += 28.0
	var area := Rect2(x + 6, by, w - 12, h - (by - y) - 6)
	var stage := str(d.get("stage", ""))
	if mode == 1 and (stage == "noprem" or (not _premium() and stage != "npc" and stage != "npcs")):
		hub.set_scroll(area, 0)
		hub.box(area.position.x, area.position.y, area.size.x, 120)
		hub.label(area.position.x + 10, area.position.y + 8, "Premium Feature", hub.GOLD)
		hub.para(area.position.x + 10, area.position.y + 26, area.size.x - 20, NO_PREM, hub.GREY)
		hub.button(area.position.x + area.size.x * 0.5 - 60, area.position.y + 90, 120, 24, "Get Premium", "premium", true, hit_extra())
		return
	if waiting and d.is_empty():
		hub.set_scroll(area, 0)
		hub.label(area.position.x + 6, area.position.y + 6, "Searching...", hub.DIM)
		return
	match stage:
		"items":
			_draw_items(area)
		"drops":
			_draw_drops(area)
		"npcs":
			_draw_npcs(area)
		"npc":
			_draw_npc(area)
		_:
			hub.set_scroll(area, 0)
			var hint := "Type part of an item's name to see which monsters drop or spoil it." if mode == 0 \
				else "Type part of an NPC's or monster's name to see its drops and teleport to it."
			hub.para(area.position.x + 6, area.position.y + 6, area.size.x - 12, hint, hub.GREY)


func _draw_items(area: Rect2) -> void:
	var list: Array = d.get("items", [])
	hub.label(area.position.x + 2, area.position.y, "Items matching \"%s\"" % str(d.get("q", "")), hub.GOLD)
	var a2 := Rect2(area.position.x, area.position.y + 18, area.size.x, area.size.y - 18)
	var rh := 36.0
	hub.set_scroll(a2, list.size() * (rh + 2) + 20)
	if list.is_empty():
		hub.label(a2.position.x + 6, a2.position.y + 4, "No matching items that drop from monsters.", hub.DIM)
	var aw := a2.size.x - 6
	for i in list.size():
		var it: Dictionary = list[i]
		var py: float = a2.position.y + i * (rh + 2) - hub.scroll
		if not hub.inside(py, rh):
			continue
		hub.box(a2.position.x, py, aw, rh)
		hub.icon(str(it.get("icon", "")), a2.position.x + 3, py + 3, 30)
		hub.label(a2.position.x + 40, py + 11, hub.fit(str(it.get("name", "")), aw - 60), hub.TEXT)
		hub.label_r(a2.position.x + aw - 8, py + 11, ">", hub.GOLD)
		hub._hit(hub.at(a2.position.x, py, aw, rh), "item", hit_extra({"item": int(it["id"])}))
	# The server says whether it cut the list ("more", Aether: 100 shown); servers without it cut at 14.
	if bool(d.get("more", false)) if d.has("more") else list.size() >= 14:
		var py2: float = a2.position.y + list.size() * (rh + 2) - hub.scroll
		if hub.inside(py2, 14):
			hub.label(a2.position.x + 6, py2 + 2, "More matches may exist - refine your search to see them.", hub.DIM)


func _col_widths(aw: float) -> Array:
	var fixed := 0.0
	for c in COLS:
		fixed += float(c[2])
	var out: Array = []
	for c in COLS:
		out.append(float(c[2]) if float(c[2]) > 0.0 else aw - fixed)
	return out


func _draw_drops(area: Rect2) -> void:
	var ax := area.position.x
	var ay := area.position.y
	hub.icon(str(d.get("itemIcon", "")), ax + 2, ay, 20)
	hub.label(ax + 28, ay + 3, hub.fit(str(d.get("itemName", "")), area.size.x - 130), hub.CAPTION)
	hub.button(ax + area.size.x - 90, ay - 1, 84, 22, "Back", "crumb", true, hit_extra())
	ay += 24.0
	var aw := area.size.x - 6.0
	var widths := _col_widths(aw)
	hub.header(ax, ay, aw)
	var cx := ax
	var sort := str(d.get("sort", "lvl_asc"))
	for i in COLS.size():
		var c: Array = COLS[i]
		var on := sort.begins_with(str(c[0]) + "_")
		var cap := str(c[1]) + ((" v" if sort.ends_with("_desc") else " ^") if on else "")
		hub.label_c(cx + float(widths[i]) * 0.5, ay + 3, cap, hub.YELLOW if on else hub.CAPTION)
		hub._hit(hub.at(cx, ay - 2, float(widths[i]), 24), "sort", hit_extra({"col": c[0]}))
		cx += float(widths[i])
	ay += 21.0
	var pages := maxi(int(d.get("pages", 1)), 1)
	var pager := 26.0 if pages > 1 else 0.0
	var a2 := Rect2(ax, ay, area.size.x, area.end.y - ay - pager - (16.0 if note != "" else 0.0))
	var list: Array = d.get("npcs", [])
	hub.set_scroll(a2, list.size() * ROW)
	if list.is_empty():
		hub.label(ax + 6, ay + 4, "No reachable monster drops this item.", hub.DIM)
	for i in list.size():
		var n: Dictionary = list[i]
		var py: float = ay + i * ROW - hub.scroll
		if not hub.inside(py, ROW):
			continue
		# The row first: its Teleport button (drawn after) wins the tap.
		hub._hit(hub.at(ax, py, aw, ROW), "row", hit_extra({"i": i}))
		if i == sel:
			hub.highlight(ax, py, aw, ROW - 1)
		elif i % 2 == 0:
			hub.hw.ci.draw_rect(hub.at(ax, py, aw, ROW - 1), Color(0, 0, 0, 0.18), true)
		var vals := [str(int(n.get("lvl", 0))), str(n.get("name", "")), str(n.get("amt", "")), str(n.get("chance", "")) + "%", str(n.get("type", ""))]
		cx = ax
		for k in vals.size():
			var cw: float = float(widths[k])
			if k == 1 and i == sel:
				hub.label(cx + 4, py + 5, hub.fit(vals[k], cw - 78), hub.CAPTION)
				hub.button(cx + cw - 72, py + 1, 70, ROW - 2, "Teleport", "trace", true, hit_extra({"npc": int(n["id"]), "name": str(n.get("name", ""))}))
			elif k == 1:
				hub.label(cx + 4, py + 5, hub.fit(vals[k], cw - 8), hub.TEXT)
			else:
				var col: Color = hub.TEXT
				if k == 4:
					col = hub.GOLD if vals[k] == "Spoil" else hub.GREY
				hub.label_c(cx + cw * 0.5, py + 5, hub.fit(vals[k], cw - 4), col)
			cx += cw
	if note != "":
		hub.label(ax + 4, a2.end.y + 2, hub.fit(note, aw), hub.RED)
	if pages > 1:
		var py2 := area.end.y - 24
		var cxm := ax + area.size.x * 0.5
		var p := int(d.get("page", 1))
		hub.button(cxm - 130, py2, 70, 22, "Prev", "page", p > 1, hit_extra({"d": -1}))
		hub.label_c(cxm, py2 + 4, "Page %d / %d" % [p, pages], hub.TEXT)
		hub.button(cxm + 60, py2, 70, 22, "Next", "page", p < pages, hit_extra({"d": 1}))


func _draw_npcs(area: Rect2) -> void:
	var list: Array = d.get("npcs", [])
	hub.label(area.position.x + 2, area.position.y, "NPCs matching \"%s\"" % str(d.get("q", "")), hub.GOLD)
	var a2 := Rect2(area.position.x, area.position.y + 18, area.size.x, area.size.y - 18)
	var extra := 20.0 if bool(d.get("more", false)) else 0.0
	hub.set_scroll(a2, list.size() * (ROW + 2) + extra)
	if list.is_empty():
		hub.label(a2.position.x + 6, a2.position.y + 4, "No NPC or monster matches that name.", hub.DIM)
	var aw := a2.size.x - 6
	for i in list.size():
		var n: Dictionary = list[i]
		var py: float = a2.position.y + i * (ROW + 2) - hub.scroll
		if not hub.inside(py, ROW):
			continue
		hub.box(a2.position.x, py, aw, ROW)
		var t := str(n.get("type", ""))
		hub.label(a2.position.x + 8, py + 5, hub.fit("%s  Lv.%d" % [str(n.get("name", "")), int(n.get("lvl", 0))], aw - 120), hub.TEXT)
		hub.label_r(a2.position.x + aw - 20, py + 5, t, hub.RED if t in ["RaidBoss", "GrandBoss"] else hub.GREY)
		hub.label_r(a2.position.x + aw - 6, py + 5, ">", hub.GOLD)
		hub._hit(hub.at(a2.position.x, py, aw, ROW), "npc", hit_extra({"npc": int(n["id"])}))
	if extra > 0.0:
		var py2: float = a2.position.y + list.size() * (ROW + 2) - hub.scroll
		if hub.inside(py2, 14):
			hub.label(a2.position.x + 6, py2 + 2, "More matches exist - refine your search to see them.", hub.DIM)


func _draw_npc(area: Rect2) -> void:
	var ax := area.position.x
	var ay := area.position.y
	var t := str(d.get("type", ""))
	hub.label(ax + 4, ay + 3, hub.fit("%s  Lv.%d" % [str(d.get("name", "")), int(d.get("lvl", 0))], area.size.x - 260), hub.CAPTION)
	hub.label_r(ax + area.size.x - 170, ay + 3, t, hub.RED if t in ["RaidBoss", "GrandBoss"] else hub.GREY)
	if bool(d.get("canTp", false)):
		hub.button(ax + area.size.x - 164, ay - 1, 76, 22, "Teleport", "trace", true, hit_extra({"npc": int(d.get("id", 0)), "name": str(d.get("name", ""))}))
	else:
		hub.label_r(ax + area.size.x - 94, ay + 14, "No reachable spawn", hub.DIM)
	hub.button(ax + area.size.x - 84, ay - 1, 78, 22, "Back", "crumb", true, hit_extra())
	ay += 26.0
	if note != "":
		hub.label(ax + 4, ay, hub.fit(note, area.size.x - 8), hub.RED)
		ay += 16.0
	var list: Array = d.get("drops", [])
	var a2 := Rect2(ax, ay, area.size.x, area.end.y - ay)
	var rh := 30.0
	var extra := 18.0 if bool(d.get("more", false)) else 0.0
	hub.set_scroll(a2, list.size() * (rh + 2) + extra)
	if list.is_empty():
		hub.label(ax + 6, ay + 4, "This NPC drops nothing.", hub.DIM)
	var aw := a2.size.x - 6
	for i in list.size():
		var it: Dictionary = list[i]
		var py: float = ay + i * (rh + 2) - hub.scroll
		if not hub.inside(py, rh):
			continue
		hub.box(ax, py, aw, rh)
		hub.icon(str(it.get("icon", "")), ax + 3, py + 3, 24)
		hub.label(ax + 34, py + 8, hub.fit(str(it.get("name", "")), aw - 220), hub.TEXT)
		hub.label_r(ax + aw - 120, py + 8, str(it.get("amt", "")), hub.GREY)
		hub.label_r(ax + aw - 56, py + 8, str(it.get("chance", "")) + "%", hub.YELLOW)
		var ty := str(it.get("type", ""))
		hub.label_r(ax + aw - 6, py + 8, ty, hub.GOLD if ty == "Spoil" else hub.GREY)
		hub._hit(hub.at(ax, py, aw, rh), "item", hit_extra({"item": int(it["id"])}))
	if extra > 0.0:
		var py2: float = ay + list.size() * (rh + 2) - hub.scroll
		if hub.inside(py2, 14):
			hub.label(ax + 6, py2 + 2, "Long table truncated - showing the most likely entries.", hub.DIM)
