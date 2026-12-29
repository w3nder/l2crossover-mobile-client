extends "res://ui/board/section.gd"
##
## GM Shop (docs_ul_board_spec.md 3): the desktop's catalogue
## (ui/board/shop.json, rebuilt from shopData.js by board_export.py) as a
## category strip and a grid of item cards. A leaf sends `_ui shop <id>`:
## the server answers with the retail MultiSellList (multisell_wnd.gd),
## raised over the board. "Sell Items" sends `_ui sell` (buy list 423 + the
## retail sell list in shop_wnd.gd).

const TIER_COLORS := ["#8a8f9f", "#67c98f", "#6cc6f0", "#4f9be0", "#7c8cf0", "#a855f7", "#c060e0",
	"#e056a0", "#e2556a", "#fb923c", "#f5c451", "#fff4c8", "#9fe8ff", "#c9a6ff", "#ff6b5e", "#ffffff"]
## The Grand Crusade tiers (Divine..Absolute, 11-15) exist only on Grind: a server whose
## board config does not name them (the main server, a Grind without them) never shows them.
const GC_TIER := 11
const CARD_H := 40.0

var cats: Array = []            # the catalogue as this server shows it (_raw after hub.cfg)
var _raw: Array = []
var cat := 0
var path: Array = []            # child indexes below the category
## GM Shop tier unlocks (L2 Aether 2026-12-17, desktop GMShop.jsx gmLock): window.l2gmlock({on, need, days, cost,
## open, u:[{k, s, lv, name, b, at, ready, pass, part, ids}]}) = the tiers/levels this player cannot buy yet.
## A locked card still sends `_ui shop <id>`: the server answers with the tier's dialog. {} = no locks.
var gmlock := {}
var lock_by_id := {}            # list id -> its lowest locked unit


func _init() -> void:
	key = "shop"
	label = "GM Shop"
	var p := "res://ui/board/shop.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Array:
			_raw = d
	cats = _raw   # on_show / on_cfg prune it


## GMShop.jsx prune(): gmHide drops a top-level label or a slash path; gmLevels turns the
## buy buttons under a path into one menu each (Lv.1..N, Lv.k = list buy + k - 1); gmRename
## shows a node under another name (last: the other paths use the original labels).
func on_cfg() -> void:
	cats = _prune(_extend(_raw), "")
	if cat >= cats.size():
		cat = 0
	path = []


## GMShop.jsx extend(): gmExtend [{path, node}] = menus the server adds under an existing path
## (original labels, e.g. "Special"); node {label, icon, children: [{label, buy, icon, tier}]}.
## Added before _prune, so gmHide / gmRename see them too (Aether: Etc > Buy with Tier Coins).
func _extend(roots: Array) -> Array:
	var ext: Array = hub.cfg_list("gmExtend")
	if ext.is_empty():
		return roots
	var out: Array = roots.duplicate(true)
	for x in ext:
		if not (x is Dictionary) or not (x.get("node") is Dictionary):
			continue
		var list: Array = out
		var found := true
		for seg in str(x.get("path", "")).split("/", false):
			var hit = null
			for c in list:
				if c is Dictionary and str(c.get("label", "")) == seg and c.get("children") is Array:
					hit = c
					break
			if hit == null:
				found = false
				break
			list = hit["children"]
		if found:
			list.append((x["node"] as Dictionary).duplicate(true))
	return out


func _prune(nodes: Array, pre: String) -> Array:
	var hidden: Array = hub.cfg_list("gmHide")
	var levels: Dictionary = hub.cfg_dict("gmLevels")
	var rename: Dictionary = hub.cfg_dict("gmRename")
	# Only a Grind server that HAS them lists its exceptions (no Divine rapier).
	var no_gc: bool = not hidden.has("Weapons/Rapier/Divine")
	# gcKamael (Grind since 2026-12-02): it has the Kamael GC weapons too and lists them in gmHide only for older
	# boards (they need the marker above): drop those entries.
	if not no_gc and hub.cfg.get("gcKamael", false) == true:
		var kept: Array = []
		for p in hidden:
			var s := str(p)
			var bits := s.split("/")
			if bits.size() == 3 and bits[0] == "Weapons" and bits[1] in ["Rapier", "Ancient Sword", "Crossbow"] \
					and bits[2] in ["Divine", "Celestial", "Ascendant", "Primordial", "Absolute"]:
				continue
			kept.append(p)
		hidden = kept
	# Sell Items stays although Grind hides it (the desktop's sell panel is a main-server
	# system): the app has the game's own shop window, opened with "_bbssell;".
	hidden = hidden.filter(func(p) -> bool: return str(p) != "Special/Sell Items")
	var parent := pre.left(pre.length() - 1)
	var out: Array = []
	for n0 in nodes:
		if not (n0 is Dictionary):
			continue
		var lab := str(n0.get("label", ""))
		if hidden.has(pre + lab):
			continue
		if no_gc and int(n0.get("tier", -1)) >= GC_TIER:
			continue
		var n: Dictionary = n0.duplicate()
		var lv = levels.get(parent, null)
		if lv is Dictionary and n.has("buy"):
			var count := int(lv.get(lab, lv.get("*", 0)))
			if count > 0:
				var kids: Array = []
				for l in range(1, count + 1):
					kids.append({"label": "Lv.%d" % l, "buy": int(n["buy"]) + l - 1, "icon": n.get("icon", ""),
						"tier": n.get("tier", -1)})
				n.erase("buy")
				n["children"] = kids
		if n.get("children") is Array:
			n["children"] = _prune(n["children"], pre + lab + "/")
		if rename.has(pre + lab):
			n["label"] = str(rename[pre + lab])
		out.append(n)
	return out


func on_show() -> void:
	path = []
	hub.send("_bbsgmtier;state")   # tier locks (only a world with them answers)


func on_call(name: String, arg: Variant) -> void:
	if name != "l2gmlock" or not (arg is Dictionary):
		return
	gmlock = arg
	lock_by_id = {}
	for u in arg.get("u", []):
		if not (u is Dictionary):
			continue
		for id in u.get("ids", []):
			var k := int(id)
			if not lock_by_id.has(k) or int(u.get("lv", 0)) < int(lock_by_id[k].get("lv", 0)):
				lock_by_id[k] = u


## The lock of a card: {"u": unit, "full": nothing in it can be bought (else only its higher levels)}, {} = open.
func _lock_of(n: Dictionary) -> Dictionary:
	if not bool(gmlock.get("on", false)):
		return {}
	if n.has("buy"):
		var u = lock_by_id.get(int(n["buy"]), null)
		if u == null:
			return {}
		return {"u": u, "full": not bool(u.get("part", false))}
	var kids: Array = n.get("children", [])
	if kids.is_empty():
		return {}
	var first := {}
	for c in kids:
		var l := _lock_of(c)
		if l.is_empty() or not bool(l["full"]):
			return {}
		if first.is_empty():
			first = l
	return first


func _lock_text(l: Dictionary) -> String:
	var u: Dictionary = l["u"]
	if not bool(l["full"]):
		return "Lv.%d+ locked" % (int(u.get("lv", 0)) + 1)
	if not bool(u.get("ready", false)):
		return "Locked: tier below first"
	var t := "Locked %d/%d buyers" % [int(u.get("b", 0)), int(gmlock.get("need", 10))]
	var at := int(u.get("at", 0))
	if at > 0:
		var d := Time.get_datetime_dict_from_unix_time(at)
		t += ", opens %d-%02d-%02d" % [d["year"], d["month"], d["day"]]
	return t


func node() -> Dictionary:
	if cats.is_empty():
		return {}
	var n: Dictionary = cats[cat]
	for i in path:
		n = n["children"][int(i)]
	return n


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"cat":
			cat = int(a["i"])
			path = []
			hub.scroll = 0.0
		"back":
			if not path.is_empty():
				path.pop_back()
				hub.scroll = 0.0
		"crumb":
			path = path.slice(0, int(a["n"]))
			hub.scroll = 0.0
		"card":
			var n: Dictionary = node()
			var ch: Dictionary = n["children"][int(a["i"])]
			if ch.has("children"):
				path.append(int(a["i"]))
				hub.scroll = 0.0
			elif bool(ch.get("sell", false)):
				# Grind has no `_ui sell`: its board answers "_bbssell;" (buy list 423 +
				# the sell list), as the browser client does; the shop opens on Sell.
				hub.send("_bbssell;" if _grind_sell() else "_ui sell")
				if hub.plates != null and hub.plates.get("shop") != null:
					hub.plates.shop.sell_next = true
				hub.raise_when_open("shop")
			elif ch.has("open"):
				# Not a multisell: the server closes the board and opens that window (Main: "scrolls", the Skill Scroll Exchange).
				hub.send("_bbsopenwnd;" + str(ch["open"]))
			elif ch.has("buy"):
				hub.send("_ui shop %d" % int(ch["buy"]))
				hub.raise_when_open("multisell")
		"gmrules":
			hub.send("_bbsgmtier")
	return {}


func test(arg: String) -> void:
	# --board-test=shop:<cat>[,<child>...][,b<child to buy>]
	var p := arg.split(",")
	act({"id": "cat", "i": int(p[0])})
	for k in range(1, p.size()):
		if p[k].begins_with("b"):
			act({"id": "card", "i": int(p[k].substr(1))})
			continue
		act({"id": "card", "i": int(p[k])})


func draw(x: float, y: float, w: float, h: float) -> void:
	if cats.is_empty():
		hub.label(x + 8, y + 8, "Shop data missing (run converter/board_export.py).", hub.RED)
		return
	var names: Array = []
	for c in cats:
		names.append(c["label"])
	hub.tabs_id(x, y, names, floorf(w / names.size()), cat, "cat", hit_extra())
	hub.tab_page(x, y + 22, w, h - 22)
	# Breadcrumb: Category > Type > ...
	var by := y + 29.0
	var n: Dictionary = cats[cat]
	var crumbs: Array = [str(n["label"])]
	var walk: Dictionary = n
	for i in path:
		walk = walk["children"][int(i)]
		crumbs.append(str(walk["label"]))
	var cx := x + 8.0
	for i in crumbs.size():
		var t := str(crumbs[i])
		var last := i == crumbs.size() - 1
		var tw: float = hub.text_w(t)
		hub.label(cx, by + 4, t, hub.YELLOW if last else hub.GOLD)
		if not last:
			hub._hit(hub.at(cx - 4, by - 2, tw + 8, 24), "crumb", hit_extra({"n": i}))
			hub.label(cx + tw + 4, by + 4, ">", hub.DIM)
			cx += tw + 16.0
		else:
			cx += tw
	if not path.is_empty():
		hub.button(x + w - 70, by - 1, 62, 22, "Back", "back", true, hit_extra())
	# Cards
	var cur: Dictionary = node()
	var kids: Array = cur.get("children", [])
	var top := by + 26.0
	if bool(gmlock.get("on", false)):
		var bar := "Tiers above %s unlock when %d players bought from the tier below" % [str(gmlock.get("open", "Superior")), int(gmlock.get("need", 10))]
		if int(gmlock.get("days", 0)) > 0:
			bar += " or %d days after its first purchase" % int(gmlock.get("days", 0))
		if str(gmlock.get("cost", "")) != "":
			bar += ", or for %s" % str(gmlock.get("cost", ""))
		bar += ". Tap: rules"
		hub.box(x + 6, top, w - 12, 20)
		hub.label(x + 10, top + 3, hub.fit(bar, w - 20), hub.YELLOW)
		hub._hit(hub.at(x + 6, top, w - 12, 20), "gmrules", hit_extra())
		top += 24.0
	var area := Rect2(x + 6, top, w - 12, h - (top - y) - 6)
	var cols := 3 if area.size.x >= 420 else 2
	var cw := floorf((area.size.x - 8 - (cols - 1) * 4) / cols)
	var rows := ceili(kids.size() / float(cols))
	hub.set_scroll(area, rows * (CARD_H + 4))
	# Only the first locked tier of a list is shown clearly; the locked tiers after it are blurred.
	var first_lock := 1 << 30
	for k in kids:
		var l0 := _lock_of(k)
		if not l0.is_empty() and bool(l0["full"]):
			first_lock = mini(first_lock, int(l0["u"].get("lv", 0)))
	for i in kids.size():
		var c: Dictionary = kids[i]
		var col := i % cols
		var row := i / cols
		var px := area.position.x + col * (cw + 4)
		var py: float = area.position.y + row * (CARD_H + 4) - hub.scroll
		if not hub.inside(py, CARD_H):
			continue
		hub.box(px, py, cw, CARD_H)
		hub.icon(str(c.get("icon", "")), px + 4, py + 4, 32)
		var tier := int(c.get("tier", -1))
		var colr: Color = hexc(TIER_COLORS[tier]) if tier >= 0 and tier < TIER_COLORS.size() else hub.TEXT
		var lab := str(c["label"])
		var sub := ""
		var lk := _lock_of(c)
		if not lk.is_empty():
			sub = _lock_text(lk)
			if bool(lk["full"]):
				colr = colr.darkened(0.45)
		elif c.has("children"):
			sub = "%d options" % (c["children"] as Array).size()
		elif bool(c.get("sell", false)):
			sub = "Sell to the shop"
		elif c.has("open"):
			sub = "Opens a window"
		else:
			sub = "Exchange"
		if not lk.is_empty() and bool(lk["full"]) and int(lk["u"].get("lv", 0)) > first_lock:
			_blurred(px, py, cw, lab, sub, colr)   # not tappable
			continue
		hub.label(px + 42, py + 6, hub.fit(lab, cw - 48), colr)
		hub.label(px + 42, py + 21, hub.fit(sub, cw - 48), hub.YELLOW if not lk.is_empty() else hub.DIM)
		if c.has("children"):
			hub.label_r(px + cw - 6, py + 13, ">", hub.GOLD)
		hub._hit(hub.at(px, py, cw, CARD_H), "card", hit_extra({"i": i}))


## A locked tier after the first locked one: the icon under a dark veil and the text smeared (drawn a few times,
## offset, faint), so the card reads as blurred.
func _blurred(px: float, py: float, cw: float, lab: String, sub: String, colr: Color) -> void:
	hub.hw.ci.draw_rect(hub.at(px + 4, py + 4, 32, 32), Color(0.06, 0.05, 0.04, 0.8), true)
	var faint := Color(colr.r, colr.g, colr.b, 0.22)
	var faint2 := Color(hub.YELLOW.r, hub.YELLOW.g, hub.YELLOW.b, 0.18)
	for o in [Vector2(-1.5, 0), Vector2(1.5, 0), Vector2(0, -1.5), Vector2(0, 1.5), Vector2(0, 0)]:
		hub.label(px + 42 + o.x, py + 6 + o.y, hub.fit(lab, cw - 48), faint)
		hub.label(px + 42 + o.x, py + 21 + o.y, hub.fit(sub, cw - 48), faint2)


## Grind (its board hides Sell Items for the desktop) takes "_bbssell;", the
## main server and Aether their core's `_ui sell`.
func _grind_sell() -> bool:
	return hub.cfg_list("gmHide").has("Special/Sell Items")
