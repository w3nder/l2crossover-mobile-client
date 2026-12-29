extends "res://ui/economy/eco_wnd.gd"
##
## Drop List (docs_ul_economy_spec.md E, desktop view 160): a retail list
## window - Drop / Spoil / Materials tabs, rows of icon | name | amount |
## chance coloured by rarity. The server opens it with L2CR_OPEN_DROPLIST
## after the NpcViewMod info page's "Show Drop" / "Show Spoil" (OPEN, never
## toggle) and pushes l2droplist state + row chunks.
## The info page comes from a shift-Action on the monster; the mobile has no
## shift click, so "Target info" here sends that Action (0x1F, last byte 1)
## for the current target.

const Packet := preload("res://net/packet.gd")
const TYPES := ["DROP", "SPOIL", "MAT"]
const NAMES := ["Drop", "Spoil", "Materials"]
const RARE := Color8(255, 120, 200)
const SCARCE := Color8(255, 200, 90)
const COMMON := Color8(170, 220, 170)
const ROWH := 38.0
const MAT_NOTE := "Upgrade materials drop from YOUR equipped custom gear: each custom weapon, armor piece or jewel you wear drops the material for its next upgrade level, at 100%, when this monster is high enough level for that tier. Amounts already include champion and premium bonuses."

var st := {}
var rows: Array = []
var _build: Array = []
var _got := false
var tap_row := -1
var _tabs_shown: Array = []          # TYPES shown, in order
var _wait := {}                      # ask(): {oid, till ms}


func _init() -> void:
	key = "droplist"
	title = "Drop List"
	menu_label = "Drop List"
	W = 380.0
	H = 404.0
	ul_ids = [160]
	seq_prefix = "_bbsdroplist;"
	# --econ-test=drop (with --target=<npc id>): the info page, then its
	# Show Drop button, as a player would tap them.
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("drop"):
		var go := func() -> void:
			target_info()
			later(2.5, func() -> void:
				var oid := int(world.target.get("object_id", 0)) if world != null else 0
				if oid != 0:
					send("NpcViewMod dropList DROP %d" % oid))
		_test_go = go
		later(5.0, _test_wait)


var _test_go := Callable()


## Test only: wait for the --target to be picked, then run the flow.
func _test_wait() -> void:
	if world != null and not (world.target as Dictionary).is_empty():
		later(3.0, _test_go)
		return
	later(2.0, _test_wait)


func open_from_menu() -> void:
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	request_open("_bbsdroplist;open")


func on_token(token: String) -> bool:
	if token != "L2CR_OPEN_DROPLIST":
		return false
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	return true


func close() -> void:
	if open:
		send("_bbsdroplist;close")
	super.close()


func on_call(fn: String, arg: Variant) -> void:
	if fn != "l2droplist" or not (arg is Dictionary):
		return
	got_data()
	var p: Dictionary = arg
	if str(p.get("part", "")) == "state":
		st = p
		_got = true
		rows = []
		_build = []
		tap_row = -1
		scroll = 0.0
		return
	if bool(p.get("reset", false)):
		_build = []
	_build.append_array(p.get("rows", []))
	if bool(p.get("done", false)):
		rows = _build.duplicate()


func scroll_area() -> Rect2:
	return Rect2(10, 104, W - 20, H - 150)


## A shift-click on the current target: the server answers the NpcViewMod
## info page (npc_html_wnd) with its Show Drop / Show Spoil buttons.
func target_info() -> void:
	if world == null or net == null:
		return
	_send_look(int(world.target.get("object_id", 0)))


## The target window's Drop button (the browser client's): the server takes "Show Drop"
## only off a page it has shown, so that page is asked for and answered unseen (page()).
func ask(oid: int) -> void:
	if oid == 0:
		return
	_wait = {"oid": oid, "till": Time.get_ticks_msec() + 4000}
	_send_look(oid)


## A page has come; true = it was the one ask() wanted, and is not to be shown.
func page(html: String) -> bool:
	if _wait.is_empty() or Time.get_ticks_msec() > int(_wait["till"]):
		_wait = {}
		return false
	var oid := int(_wait["oid"])
	var go := ""
	for c in ["NpcViewMod dropList DROP %d" % oid, "NpcViewMod dropList SPOIL %d" % oid]:
		if html.contains(c):
			go = c
			break
	var nxt := go
	if go != "":
		_wait = {}
	elif html.contains("NpcViewMod view %d" % oid):
		nxt = "NpcViewMod view %d" % oid    # a GM's own page comes first
	if nxt == "":
		_wait = {}
		return false
	var g = net.get("_game") if net != null else null
	if g != null:
		g.bypass(nxt)
	return true


func _send_look(oid: int) -> void:
	var g = net.get("_game")
	if oid == 0 or g == null:
		print("[rw] droplist: no target")
		set_status("Target a monster first.", true)
		return
	var sp: Vector3 = world.get("_server_pos") if world.get("_server_pos") != null else Vector3.ZERO
	if not sp.is_finite():
		sp = Vector3.ZERO
	var o := Vector3i(sp.round())
	print("[rw] droplist -> shift action %d" % oid)
	g._send(Packet.new().put_u8(0x1F).put_i32(oid).put_i32(o.x).put_i32(o.y).put_i32(o.z).put_u8(1).data)
	set_status("")


func on_act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "tip":
		tap_row = -1
	if eco_act(a):
		return {}
	match str(a.get("id", "")):
		"dtab":
			var ty := str(a["t"])
			if ty != str(st.get("type", "")):
				send("_bbsdroplist;view;" + ty)
		"row":
			var i := int(a["i"])
			tap_row = -1 if tap_row == i else i
		"info":
			target_info()
	return {}


func draw_body(_o: Vector2) -> void:
	var empty := bool(st.get("empty", false)) or not _got
	# Header.
	var nm := str(st.get("name", "")) if not empty else "Drop List"
	label(12, 36, fit(nm, 230), HEAD_C)
	if bool(st.get("champion", false)):
		label_r(W - 12, 36, "CHAMPION", Color8(255, 90, 90))
	if not empty:
		label(12, 52, "Lv. %d - %d items" % [int(st.get("lvl", 0)), int(st.get("count", rows.size()))], GREY)
	# Tabs per has* flags (Drop always).
	_tabs_shown = ["DROP"]
	if bool(st.get("hasSpoil", false)):
		_tabs_shown.append("SPOIL")
	if bool(st.get("hasMat", false)):
		_tabs_shown.append("MAT")
	var cur := str(st.get("type", "DROP"))
	for i in _tabs_shown.size():
		var ty: String = _tabs_shown[i]
		var on := ty == cur
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if on else "Tab_DF_Tab_Unselected"))
		var x := 10.0 + 90.0 * i
		if t != null:
			var p := at(x, 70, 90, 23)
			hw.ci.draw_texture_rect_region(t, Rect2(p.position, Vector2(8, 23) * hw.u), Rect2(0, 0, 8, 23))
			hw.ci.draw_texture_rect_region(t, Rect2(p.position + Vector2(8, 0) * hw.u, Vector2(74, 23) * hw.u), Rect2(8, 0, 16, 23))
			hw.ci.draw_texture_rect_region(t, Rect2(p.position + Vector2(82, 0) * hw.u, Vector2(8, 23) * hw.u), Rect2(24, 0, 8, 23))
		label_c(x + 45, 75, NAMES[TYPES.find(ty)], TEXT if on else OFF)
		if not empty:
			_hit(at(x, 70, 90, 23), "dtab", {"t": ty})
	tab_page(5, 93, W - 10, H - 132)
	header(10, 98, W - 20)
	label(54, 101, "Item", TEXT)
	label_r(W - 78, 101, "Amount", TEXT)
	label_r(W - 18, 101, "Chance", TEXT)

	var y0 := 118.0
	var y1 := H - 46.0
	var list_h := rows.size() * ROWH
	var note_lines := PackedStringArray()
	if cur == "MAT" and not empty:
		note_lines = wrap_lines(MAT_NOTE, W - 36)
	var note_h := note_lines.size() * 14.0 + (6.0 if note_lines.size() > 0 else 0.0)
	scroll_max = maxf(list_h + note_h - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	var y := y0 - scroll
	for l in note_lines:
		if y >= y0 - 1 and y + 14 <= y1:
			label(16, y, l, NOTE)
		y += 14
	y += note_h - note_lines.size() * 14.0
	for i in rows.size():
		var r: Dictionary = rows[i]
		if y + ROWH > y0 - 0.5 and y < y1 + 0.5 and y >= y0 - 0.5 and y + ROWH <= y1 + 0.5:
			if i == tap_row:
				highlight(12, y, W - 24, ROWH - 2)
			var t := bicon(str(r.get("ic", "")))
			if t != null:
				hw.ci.draw_texture_rect(t, at(16, y + 2, 32, 32), false)
			var nl := wrap_lines(str(r.get("n", "")), W - 190)
			var ny := y + (ROWH - minf(nl.size(), 2) * 14.0) * 0.5 - 1.0
			for k in mini(nl.size(), 2):
				label(54, ny + k * 14, nl[k] if k == 0 or nl.size() <= 2 else fit(nl[k] + "..", W - 190),
					Color8(255, 217, 105) if bool(r.get("b", false)) else TEXT)
			label_r(W - 78, y + 12, fit(str(r.get("a", "")), 70), GOLD)
			var cv := float(r.get("cv", 0.0))
			label_r(W - 18, y + 12, "%s%%" % str(r.get("c", "")), RARE if cv < 1.0 else (SCARCE if cv < 10.0 else COMMON))
			_hit(at(12, y, W - 24, ROWH - 2), "row", {"i": i})
		y += ROWH
	if rows.is_empty():
		var msg := ""
		if empty:
			msg = "Target a monster and open its drop list from the info window (Show Drop / Show Spoil)." \
				if _got else ("Loading..." if _awaiting else "")
		elif cur == "SPOIL":
			msg = "Nothing to spoil here."
		elif cur == "MAT":
			msg = "No materials from this monster with your current gear - equip custom gear that still has a next upgrade level, or hunt a higher-level monster for higher-tier materials."
		else:
			msg = "No drops here."
		var my := y0 + note_h + 20.0 - scroll
		for l in wrap_lines(msg, W - 60):
			if my >= y0 and my < y1:
				label_c(W * 0.5, my, l, NOTE)
			my += 14

	draw_status_line(12, H - 60, 200)
	button(10, H - 38, 150, 28, "Target info", "info")
	label_r(W - 12, H - 32, "Tap Target info, then Show Drop", DIM)

	if tap_row >= 0 and tap_row < rows.size():
		var r: Dictionary = rows[tap_row]
		var line := "%s  x%s  (%s%%)" % [str(r.get("n", "")), str(r.get("a", "")), str(r.get("c", ""))]
		var lines: Array = [[line, TEXT]]
		if bool(r.get("b", false)):
			lines.append(["Champion bonus reward", Color8(255, 217, 105)])
		var ry := y0 + tap_row * ROWH + note_h - scroll
		draw_text_tip(lines, at(W - 120, clampf(ry, y0, y1 - 20), 100, ROWH))


const HEAD_C := Color8(230, 220, 190)
