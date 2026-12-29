extends "res://ui/board/section.gd"
##
## Home (docs_ul_board_spec.md 2): five tabs of static server text
## (ui/board/home.json, from the desktop's Home.jsx via board_export.py)
## laid out like the retail Help window, and the Gift Code box pinned under
## the Server tab: `_bbsgift;claim;<CODE>` -> window.l2gift({ok, msg}).

const TABS := ["Server", "Features", "Farming", "Enchant", "FAQ"]
const LH := 14.0
const GIFT_H := 62.0
const GIFT_TIMEOUT_MS := 8000

var data := {}
var tab := 0
var open_keys := {}            # collapsible key -> true when unfolded
var gift_code := ""
var gift_wait := 0             # ms the claim went out; 0 = idle
var gift_msg := ""
var gift_ok := false
var _layout: Array = []        # [{y, h, k, ...}] for the tab at _layout_key
var _layout_key := ""


func _init() -> void:
	key = "home"
	label = "Home"
	var path := "res://ui/board/home.json"
	if FileAccess.file_exists(path):
		var d = JSON.parse_string(FileAccess.get_file_as_string(path))
		if d is Dictionary:
			data = d


func on_show() -> void:
	tab = 0


func on_call(name: String, arg: Variant) -> void:
	if name == "l2gift" and arg is Dictionary:
		gift_wait = 0
		gift_ok = bool(arg.get("ok", false))
		gift_msg = str(arg.get("msg", ""))
		if gift_ok:
			gift_code = ""


func on_text(_field: String, text: String) -> void:
	gift_code = text.strip_edges().to_upper().replace(";", "").left(32)


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"tab":
			tab = int(a["i"])
			hub.scroll = 0.0
		"fold":
			var k := str(a["k"])
			if open_keys.has(k):
				open_keys.erase(k)
			else:
				open_keys[k] = true
			_layout_key = ""
		"gift_field":
			return hub.ask_text("home:gift", "Enter gift code", gift_code, 32)
		"gift_claim":
			if gift_code == "":
				gift_ok = false
				gift_msg = "Enter a gift code."
			else:
				gift_wait = now()
				gift_msg = ""
				hub.send("_bbsgift;claim;" + gift_code)
	return {}


func test(arg: String) -> void:
	# --board-test=home:tab=<n>  or  home:gift=<CODE>
	if arg.begins_with("tab="):
		tab = int(arg.trim_prefix("tab="))
		if tab == 4:
			open_keys["faq0"] = true
	elif arg.begins_with("gift="):
		on_text("gift", arg.trim_prefix("gift="))
		act({"id": "gift_claim"})


# ------------------------------------------------------------------ layout

## The server's own Home tabs (hub.home_tabs, window.l2home), or [] for the built-in ones.
func _server_tabs() -> Array:
	var out: Array = []
	for c in hub.home_tabs:
		if c is Dictionary:
			out.append(c)
	return out


func _tab_names() -> Array:
	var st := _server_tabs()
	if st.is_empty():
		return TABS
	var names: Array = []
	for c in st:
		names.append(str(c.get("label", "")))
	return names


func on_cfg() -> void:
	_layout_key = ""
	if tab >= _tab_names().size():
		tab = 0


## A pushed Home tab's sections (Home.jsx ServerHome Section types) as layout blocks.
func _server_blocks(c: Dictionary) -> Array:
	var b: Array = []
	var secs: Array = c.get("sections", []) if c.get("sections") is Array else []
	for i in secs.size():
		var s = secs[i]
		if not (s is Dictionary):
			continue
		match str(s.get("t", "")):
			"server":
				b.append(["head", "Game Server"])
				b.append(["kv", "Status", "ONLINE", hub.GREEN])
				b.append(["kv", "Server Time (GMT+3)", "@clock", hub.YELLOW])
				for m in s.get("metrics", []):
					b.append(["kv", str(m.get("l", "")), str(m.get("v", "")), hub.TEXT])
				b.append(["gap"])
				b.append(["head", "Server Rates"])
				for r in s.get("rates", []):
					var v := float(r.get("v", 0))
					b.append(["bar", str(r.get("l", "")), int(v), v / maxf(float(r.get("max", 10)), 1.0)])
				if not (s.get("sched", []) as Array).is_empty():
					b.append(["gap"])
					b.append(["head", "Schedule"])
					for sc in s.get("sched", []):
						b.append(["kv", str(sc.get("n", "")) + "  (" + str(sc.get("state", "")) + ")", str(sc.get("time", "")), hub.GREY])
				b.append(["gap"])
			"head":
				var t := str(s.get("title", ""))
				if str(s.get("accent", "")) != "":
					t += " " + str(s["accent"])
				b.append(["head", t])
				if str(s.get("sub", "")) != "":
					b.append(["text", str(s["sub"]), hub.GREY])
			"sub":
				b.append(["text", str(s.get("text", "")), hub.CAPTION])
			"note":
				b.append(["text", str(s.get("text", "")), hub.GREY])
				b.append(["half"])
			"cards":
				for it in s.get("items", []):
					b.append(["card", str(it.get("title", "")), str(it.get("desc", ""))])
			"steps":
				for it in s.get("items", []):
					b.append(["card", str(it.get("step", "")) + "  " + str(it.get("title", "")), str(it.get("desc", ""))])
			"chips":
				b.append(["text", " / ".join(PackedStringArray((s.get("items", []) as Array).map(func(v): return str(v)))), hub.TEXT])
			"rows":
				for r in s.get("items", []):
					if r is Array and r.size() >= 2:
						b.append(["kv", str(r[0]), str(r[1]), hub.GREY])
			"faq":
				var faq: Array = s.get("items", [])
				for q in faq.size():
					var k := "sfaq%d_%d_%d" % [tab, i, q]
					b.append(["fold", k, str(faq[q].get("q", ""))])
					if open_keys.has(k):
						for p in faq[q].get("a", []):
							b.append(["text", str(p), hub.GREY])
							b.append(["half"])
		b.append(["half"])
	return b


func _blocks() -> Array:
	var st := _server_tabs()
	if not st.is_empty():
		return _server_blocks(st[clampi(tab, 0, st.size() - 1)])
	var b: Array = []
	match tab:
		0:
			b.append(["head", "Game Server"])
			b.append(["kv", "Status", "ONLINE", hub.GREEN])
			b.append(["kv", "Server Time (GMT+3)", "@clock", hub.YELLOW])
			b.append(["kv", "Chronicle", "High Five", hub.TEXT])
			b.append(["kv", "Premium", "x2", hub.TEXT])
			b.append(["gap"])
			b.append(["head", "Server Rates"])
			for r in data.get("rates", []):
				b.append(["bar", str(r["label"]), int(r["value"]), float(r["value"]) / maxf(float(r.get("max", 15)), 1.0)])
			b.append(["gap"])
			b.append(["head", "Schedule"])
			for s in data.get("schedule", []):
				b.append(["kv", str(s["name"]) + "  (" + str(s["state"]) + ")", str(s["time"]), hub.GREY])
		1:
			b.append(["head", "A World Built for Warriors"])
			b.append(["text", "Every system is tuned for endgame action - no pay-to-win, no dead zones.", hub.GREY])
			b.append(["gap"])
			for f in data.get("features", []):
				b.append(["card", str(f["title"]), str(f["desc"])])
		2:
			b.append(["head", "Your Gear Farms Its Own Upgrade"])
			b.append(["text", "What you WEAR and WIELD decides exactly which materials drop for you - every monster you kill pushes the piece you are using one step closer to its next level.", hub.GREY])
			b.append(["gap"])
			b.append(["head", "The Loop"])
			for s in data.get("farm_steps", []):
				b.append(["card", str(s["step"]) + "  " + str(s["title"]), str(s["desc"])])
			b.append(["head", "How Materials Drop"])
			for r in data.get("farm_rules", []):
				b.append(["card", str(r["title"]), str(r["desc"])])
			b.append(["head", "The Three Material Lines"])
			for m in data.get("mat_forms", []):
				b.append(["text", "- " + str(m), hub.TEXT])
			b.append(["text", "Each line runs Lv.1 - Lv.2 - Lv.3. The material you collect is always the one for your NEXT step.", hub.GREY])
			b.append(["gap"])
			b.append(["head", "Monster Level Gates - Minimum Level per Tier"])
			var gates: Array = data.get("tier_gates", [])
			for i in range(0, gates.size(), 2):
				var l := "%s - Lv.%d+" % [gates[i]["t"], int(gates[i]["lv"])]
				var r := "%s - Lv.%d+" % [gates[i + 1]["t"], int(gates[i + 1]["lv"])] if i + 1 < gates.size() else ""
				b.append(["two", l, r])
			b.append(["text", "A material never drops from a monster below its tier's minimum level.", hub.GREY])
			b.append(["gap"])
			b.append(["head", "Boss Coins"])
			for c in data.get("boss_coins", []):
				b.append(["card", str(c["title"]), str(c["desc"])])
			b.append(["fold", "coins", "Which boss level drops each coin"])
			if open_keys.has("coins"):
				for t in data.get("boss_coin_tiers", []):
					b.append(["kv", "Boss Coin Lv.%d" % int(t["lv"]), "Lv %s raid bosses" % str(t["band"]), hub.GREY])
			b.append(["gap"])
			b.append(["head", "Material Exchange"])
			for e in data.get("exchange", []):
				b.append(["card", str(e["title"]), str(e["desc"])])
		3:
			b.append(["head", "Enchanting"])
			for r in data.get("enchant_rules", []):
				b.append(["card", str(r["title"]), str(r["desc"])])
			b.append(["head", "Enchant Cap by Tier"])
			for t in data.get("enchant_tiers", []):
				b.append(["kv", str(t["t"]), "up to +%d" % int(t["max"]), hub.YELLOW])
			b.append(["kv", "Any retail item", "up to +50", hub.YELLOW])
			b.append(["gap"])
			b.append(["text", "+1 to +3 - safe - 3% of base each", hub.GREEN])
			b.append(["text", "+4 and beyond - 6% of base each", hub.RED])
			b.append(["gap"])
			b.append(["text", "Example: a weapon with 1,000 base P. Atk. at +5 gains 3 safe levels (3 x 3%) plus 2 over levels (2 x 6%) = 21%, for +210 P. Atk. The same +5 on a Transcendent weapon is worth far more, because the percentage is taken from a far bigger base.", hub.GREY])
		4:
			b.append(["head", "Frequently Asked Questions"])
			var faq: Array = data.get("faq", [])
			for i in faq.size():
				var k := "faq%d" % i
				b.append(["fold", k, str(faq[i]["q"])])
				if open_keys.has(k):
					for p in faq[i].get("a", []):
						b.append(["text", str(p), hub.GREY])
						b.append(["half"])
	return b


func _lay(w: float) -> void:
	var lk := "%d|%d|%s" % [tab, int(w), ",".join(PackedStringArray(open_keys.keys()))]
	if lk == _layout_key:
		return
	_layout_key = lk
	_layout = []
	var y := 0.0
	for b in _blocks():
		match str(b[0]):
			"head":
				_layout.append({"y": y + 2, "k": "head", "t": b[1]})
				y += 20.0
			"text":
				for ln in hub.wrap(str(b[1]), w - 8):
					_layout.append({"y": y, "k": "text", "t": ln, "c": b[2], "x": 4.0})
					y += LH
				y += 2.0
			"card":
				_layout.append({"y": y, "k": "text", "t": b[1], "c": hub.CAPTION, "x": 4.0})
				y += LH + 1
				for ln in hub.wrap(str(b[2]), w - 18):
					_layout.append({"y": y, "k": "text", "t": ln, "c": hub.GREY, "x": 12.0})
					y += LH
				y += 6.0
			"kv":
				_layout.append({"y": y, "k": "kv", "l": b[1], "r": b[2], "c": b[3]})
				y += LH + 2
			"two":
				_layout.append({"y": y, "k": "two", "l": b[1], "r": b[2]})
				y += LH + 2
			"bar":
				_layout.append({"y": y, "k": "bar", "l": b[1], "v": b[2], "f": b[3]})
				y += 18.0
			"fold":
				var fl: PackedStringArray = hub.wrap(str(b[2]), w - 30)
				var fh := maxf(24.0, fl.size() * LH + 10.0)
				_layout.append({"y": y, "k": "fold", "key": b[1], "lines": fl, "h": fh})
				y += fh + 2.0
			"gap":
				y += 8.0
			"half":
				y += 4.0
	_layout.append({"y": y, "k": "end"})


# -------------------------------------------------------------------- draw

func draw(x: float, y: float, w: float, h: float) -> void:
	var names := _tab_names()
	# The Gift Code box belongs to the built-in (main server) Server tab.
	var gift := tab == 0 and _server_tabs().is_empty()
	var tw := floorf(w / names.size())
	hub.tabs_id(x, y, names, tw, tab, "tab", hit_extra())
	var body_h := h - 23.0 - (GIFT_H + 4.0 if gift else 0.0)
	hub.tab_page(x, y + 22, w, body_h + 1)
	var area := Rect2(x + 6, y + 28, w - 12, body_h - 10)
	_lay(area.size.x - 6)
	var total: float = float(_layout[-1]["y"]) if not _layout.is_empty() else 0.0
	hub.set_scroll(area, total + 6.0)
	var oy: float = area.position.y - hub.scroll
	var ax := area.position.x
	var aw := area.size.x - 6.0
	for e in _layout:
		var ey: float = oy + float(e["y"])
		var eh: float = float(e["h"]) if e["k"] == "fold" else LH
		if not hub.inside(ey, eh):
			continue
		match str(e["k"]):
			"head":
				hub.label(ax + 2, ey, str(e["t"]), hub.GOLD)
				hub.hw.ci.draw_rect(hub.at(ax + 2, ey + 15, aw - 4, 1), Color8(110, 95, 70, 160), true)
			"text":
				hub.label(ax + float(e["x"]), ey, str(e["t"]), e["c"])
			"kv":
				var rv := str(e["r"])
				if rv == "@clock":
					rv = _clock()
				hub.label(ax + 6, ey, hub.fit(str(e["l"]), aw * 0.55), hub.TEXT)
				hub.label_r(ax + aw - 4, ey, hub.fit(rv, aw * 0.45 - 8), e["c"])
			"two":
				hub.label(ax + 6, ey, str(e["l"]), hub.TEXT)
				hub.label(ax + aw * 0.5 + 6, ey, str(e["r"]), hub.TEXT)
			"bar":
				hub.label(ax + 6, ey, str(e["l"]), hub.TEXT)
				hub.gauge(ax + 70, ey + 2, aw - 120, 9, float(e["f"]))
				hub.label_r(ax + aw - 4, ey, "x%d" % int(e["v"]), hub.YELLOW)
			"fold":
				var on := open_keys.has(str(e["key"]))
				if on:
					hub.highlight(ax, ey, aw, eh)
				else:
					hub.hw.ci.draw_rect(hub.at(ax, ey, aw, eh), Color(0, 0, 0, 0.25), true)
				var fl: PackedStringArray = e["lines"]
				for i in fl.size():
					hub.label(ax + 6, ey + 5 + i * LH, fl[i], hub.CAPTION if on else hub.TEXT)
				hub.label_r(ax + aw - 6, ey + (eh - 13.0) * 0.5, "-" if on else "+", hub.YELLOW)
				hub._hit(hub.at(ax, ey, aw, eh), "fold", hit_extra({"k": e["key"]}))
	if gift:
		_draw_gift(x, y + 23 + body_h + 4, w)


func _clock() -> String:
	var t := int(Time.get_unix_time_from_system()) + 3 * 3600
	var d := Time.get_datetime_dict_from_unix_time(t)
	return "%02d:%02d:%02d" % [int(d["hour"]), int(d["minute"]), int(d["second"])]


func _draw_gift(x: float, y: float, w: float) -> void:
	hub.box(x, y, w, GIFT_H)
	hub.label(x + 8, y + 6, "Gift Code", hub.GOLD)
	if gift_wait > 0 and now() - gift_wait > GIFT_TIMEOUT_MS:
		gift_wait = 0
		gift_ok = false
		gift_msg = "No answer from the server. Please try again."
	var fw := w - 120.0
	hub.field(x + 8, y + 22, fw, gift_code, "(tap to enter a code)", "gift_field", hit_extra())
	var waiting := gift_wait > 0
	hub.button(x + 16 + fw, y + 21, 88, 24, "Claiming" if waiting else "Claim", "gift_claim", not waiting, hit_extra())
	if gift_msg != "":
		hub.label(x + 8, y + 46, hub.fit(gift_msg, w - 16), hub.GREEN if gift_ok else hub.RED)
	else:
		hub.label(x + 8, y + 46, "One claim per account and device.", hub.DIM)
