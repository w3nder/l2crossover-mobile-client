extends "res://ui/economy/eco_wnd.gd"
##
## Name & Title Color (docs_ul_economy_spec.md G, desktop view 220): the
## retail title-colour dialog's shape - a swatch grid, a preview, a compact
## custom picker (hue strip + saturation/value grid + hex box) and Try /
## Apply / Reset. Opened by the server's L2CR_OPEN_NAMECOLOR (".name") or
## from Services (_bbsnamecolor;open, which answers that token); the window
## itself only sends _bbsnamecolor;refresh.

const PRESETS := [
	["Crimson", "FF4040"], ["Scarlet", "FF6A3D"], ["Orange", "FF9A2E"], ["Amber", "FFC233"],
	["Gold", "FFE066"], ["Lemon", "F4FF66"], ["Lime", "9CFF57"], ["Emerald", "3DE07A"],
	["Mint", "6BFFD0"], ["Aqua", "4DEBFF"], ["Sky", "66B8FF"], ["Azure", "5C8CFF"],
	["Indigo", "8C7CFF"], ["Violet", "B07CFF"], ["Magenta", "E966FF"], ["Pink", "FF7AC8"],
	["Rose", "FF8FA6"], ["Peach", "FFC7A3"], ["Ivory", "FFF1D6"], ["Silver", "D6DCE6"]]
const HUES := 12
const SV := 6
const COIN := 27502

var d := {}                     # the last l2ncolor payload
var got_at := 0                 # when it arrived (ms): local countdowns
var pick := ["", ""]            # the picked hex per channel (0 name, 1 title)
var hue := 0.0
var note := ""
var note_ok := true
var note_until := 0
var _seeded := false
var _tested := false


func _init() -> void:
	key = "namecolor"
	title = "Name & Title Color"
	menu_label = "Name Color"
	W = 360.0
	H = 404.0
	ul_ids = [220]
	seq_prefix = "_bbsnamecolor;"


func open_from_menu() -> void:
	# The server answers the token, which opens us and refreshes.
	send("_bbsnamecolor;open")


func on_token(token: String) -> bool:
	if token != "L2CR_OPEN_NAMECOLOR":
		return false
	var was := open
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	if not was:
		request_open("_bbsnamecolor;refresh")
	else:
		send("_bbsnamecolor;refresh")
	return true


func close() -> void:
	if open:
		send("_bbsnamecolor;closed")
	super.close()


func on_call(fn: String, arg: Variant) -> void:
	if fn != "l2ncolor" or not (arg is Dictionary):
		return
	got_data()
	d = arg
	got_at = Time.get_ticks_msec()
	if not _seeded:
		_seeded = true
		for i in 2:
			var c: Dictionary = d.get(_ch(i), {})
			pick[i] = str(c.get("des", "")) if str(c.get("des", "")) != "" else str(c.get("cur", "FFFFFF"))
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("nctry") and not _tested:
		_tested = true
		pick[0] = "4DEBFF"
		print("[rw] namecolor test: try soon")
		later(0.3, func() -> void:
			print("[rw] namecolor test: try")
			on_act({"id": "try"}))
	if d.has("note") and str(d["note"]) != "":
		note = str(d["note"])
		note_ok = bool(d.get("ok", true))
		note_until = Time.get_ticks_msec() + 5000


static func _ch(i: int) -> String:
	return "name" if i == 0 else "title"


func _left(i: int, k: String) -> int:
	var c: Dictionary = d.get(_ch(i), {})
	return maxi(int(c.get(k, 0)) - (Time.get_ticks_msec() - got_at), 0)


static func hex_colour(h: String) -> Color:
	if h.length() != 6 or not h.is_valid_hex_number():
		return Color.WHITE
	return Color.html("#" + h)


static func readable(h: String) -> bool:
	if h.length() != 6 or not h.is_valid_hex_number():
		return false
	var c := Color.html("#" + h)
	return maxi(maxi(c.r8, c.g8), c.b8) >= 0x60


static func to_hex(c: Color) -> String:
	return "%02X%02X%02X" % [c.r8, c.g8, c.b8]


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	if eco_act(a):
		return {}
	var p := str(pick[tab])
	match str(a.get("id", "")):
		"swatch":
			pick[tab] = str(a["hex"])
		"hue":
			hue = float(a["h"])
		"hex":
			return ask_text("hex", "Colour as RRGGBB (6 hex digits)", p, 6)
		"try":
			if readable(p):
				send("_bbsnamecolor;try;%s;%s" % [_ch(tab), p])
		"apply":
			if readable(p):
				return {"confirm": ["Spend %d Vote Coins on this %s colour?" % [_cost(), _ch(tab)],
					{"do": "buy", "ch": _ch(tab), "hex": p}]}
		"reset":
			return {"confirm": ["Reset your %s colour to default? A purchased colour is lost (no refund)." % _ch(tab),
				{"do": "reset", "ch": _ch(tab)}]}
	return {}


func on_text(f: String, t: String) -> void:
	if f == "hex":
		var h := t.strip_edges().trim_prefix("#").to_upper()
		if h.length() == 6 and h.is_valid_hex_number():
			pick[tab] = h
		else:
			note = "That is not a valid colour."
			note_ok = false
			note_until = Time.get_ticks_msec() + 5000


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary):
		return
	if str(data["do"]) == "buy":
		send("_bbsnamecolor;buy;%s;%s" % [data["ch"], data["hex"]])
	else:
		send("_bbsnamecolor;reset;%s" % data["ch"])


func _cost() -> int:
	return int(d.get("costName" if tab == 0 else "costTitle", 100 if tab == 0 else 50))


# ------------------------------------------------------------------ draw

func draw_body(_o: Vector2) -> void:
	tabs(10, 34, ["Name", "Title"], 70.0)
	var coin := InventoryWnd.icon(COIN)
	if coin != null:
		hw.ci.draw_texture_rect(coin, at(236, 36, 16, 16), false)
	label_r(W - 12, 38, "Vote Coins: %s" % commas(int(d.get("coins", 0))), GOLD)
	tab_page(5, 57, W - 10, H - 62)
	if d.is_empty():
		label_c(W * 0.5, 180, "Loading..." if _awaiting else "Type .name in chat to open this.", DIM)
		return
	var p := str(pick[tab])
	var ok := readable(p)
	var c: Dictionary = d.get(_ch(tab), {})

	# Preview: the name and title in the picked / current colours.
	box(10, 62, W - 20, 40)
	var name_hex := str(pick[0]) if tab == 0 else str(d.get("name", {}).get("cur", "FFFFFF"))
	var title_hex := str(pick[1]) if tab == 1 else str(d.get("title", {}).get("cur", "FFFFFF"))
	var ttl := str(d.get("ctitle", ""))
	label_c(W * 0.5, 66, ttl if ttl != "" else "(no title)", hex_colour(title_hex) if ttl != "" else DIM)
	label_c(W * 0.5, 82, str(d.get("cname", "")), hex_colour(name_hex))

	# Presets 4 x 5... as 10 x 2 rows of big swatches.
	label(14, 107, "Presets", CAPTION)
	for i in PRESETS.size():
		var x := 14.0 + (i % 10) * 33.0
		var y := 123.0 + (i / 10) * 30.0
		var hx := str(PRESETS[i][1])
		hw.ci.draw_rect(at(x, y, 29, 26), hex_colour(hx), true)
		hw.ci.draw_rect(at(x, y, 29, 26), Color8(255, 255, 255) if hx == p else Color8(60, 50, 40), false,
			(2.0 if hx == p else 1.0) * hw.u)
		_hit(at(x - 1, y - 1, 31, 28), "swatch", {"hex": hx})

	# Custom: hue strip, saturation / value grid, hex box.
	label(14, 186, "Custom", CAPTION)
	for i in HUES:
		var h := float(i) / HUES
		var x := 14.0 + i * 15.0
		hw.ci.draw_rect(at(x, 202, 14, 18), Color.from_hsv(h, 0.85, 1.0), true)
		if absf(h - hue) < 0.001:
			hw.ci.draw_rect(at(x, 202, 14, 18), Color.WHITE, false, 2.0 * hw.u)
		_hit(at(x, 198, 15, 26), "hue", {"h": h})
	for sy in SV:
		for sx in SV:
			var s := 0.2 + 0.8 * sx / float(SV - 1)
			var v := 1.0 - 0.55 * sy / float(SV - 1)
			var col := Color.from_hsv(hue, s, v)
			var hx := to_hex(col)
			var x := 14.0 + sx * 30.0
			var y := 226.0 + sy * 15.0
			hw.ci.draw_rect(at(x, y, 29, 14), col, true)
			if hx == p:
				hw.ci.draw_rect(at(x, y, 29, 14), Color.WHITE, false, 2.0 * hw.u)
			_hit(at(x, y, 30, 15), "swatch", {"hex": hx})
	label(206, 202, "Hex", GREY)
	field(232, 198, 70, "#" + p, "#RRGGBB", "hex")
	hw.ci.draw_rect(at(308, 198, 34, 22), hex_colour(p), true)
	hw.ci.draw_rect(at(308, 198, 34, 22), Color8(60, 50, 40), false, 1.0)
	if not ok:
		label(206, 224, "Too dark to read", RED)

	# Info lines.
	label(206, 240, "Showing now", GREY)
	label_r(W - 14, 240, "#" + str(c.get("cur", "")), hex_colour(str(c.get("cur", ""))))
	label(206, 258, "Purchased", GREY)
	var des := str(c.get("des", ""))
	if des != "":
		label_r(W - 14, 258, "#" + des, hex_colour(des))
	else:
		label_r(W - 14, 272, "none (default #%s)" % str(c.get("def", "")), DIM)
	label(206, 290, "Price", GREY)
	label_r(W - 14, 290, "%d Vote Coins" % _cost(), GOLD)

	# Status line priority: note > trial > cooldown > hint.
	var trial := _left(tab, "trial")
	var cd := _left(tab, "cd")
	var line := ""
	var colour := DIM
	if note != "" and Time.get_ticks_msec() < note_until:
		line = note
		colour = GREEN if note_ok else RED
	elif trial > 0:
		line = "Trial: %ds left" % ceili(trial / 1000.0)
		colour = YELLOW
	elif cd > 0:
		line = "Next free trial in %ds. Apply anytime." % ceili(cd / 1000.0)
	else:
		line = "Try it for free (10 s) or apply it for %d Vote Coins." % _cost()
	var ly := 324.0
	for l in wrap_lines(line, W - 28):
		label_c(W * 0.5, ly, l, colour)
		ly += 14.0

	var by := H - 40.0
	button(12, by, 104, 28, "Switch trial colour" if trial > 0 else "Try 10s (free)", "try", ok and (cd <= 0 or trial > 0))
	button(122, by, 116, 28, "Apply - %d Coins" % _cost(), "apply", ok and p != des)
	button(244, by, 104, 28, "Reset to default", "reset", des != "")
