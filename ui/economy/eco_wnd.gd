extends "res://ui/rwnd.gd"
##
## Shared pieces of the economy windows (docs_ul_economy_spec.md): the
## open-retry of section 0.3, the status line that echoes the server's
## answer, 36-px item grids (the warehouse's ItemWindow cells) with their own
## scroll each, an icon cache by the server's icon basename, a tap-to-show
## tooltip and number formatting.

const Tooltip := preload("res://ui/item_tooltip.gd")
const CELL := 36.0
const NOTE := Color8(150, 150, 150)

var plates = null                     # nameplates.gd (set by the registry)

# --- open retry (0.3): send `open` once, again every 1.5 s until data.
var _awaiting := false
var _retry_cmd := ""
var _retry_left := 0
var _retry_gen := 0

# --- status line
var status := ""
var status_bad := false

# --- grids: id -> scroll (window px) / max scroll; the grid a drag moves.
var gscroll := {}
var gmax := {}
var scroll_grid := ""
var _grid_rects := {}                 # id -> Rect2 (window px)

# --- selection + tooltip
var sel := {}                         # {"g": grid id, "i": index}
var _sel_cell := Rect2()              # screen
var _tip := Tooltip.new()

static var _bicons := {}


# ------------------------------------------------------------- lifecycle

## Send `cmd` now and again every 1.5 s (at most `tries` times) until
## got_data() or close().
func request_open(cmd: String, tries := 4) -> void:
	_retry_cmd = cmd
	_retry_left = tries
	_awaiting = true
	_retry_gen += 1
	send(cmd)
	_schedule_retry(_retry_gen)


func _schedule_retry(gen: int) -> void:
	if world == null:
		return
	world.get_tree().create_timer(1.5).timeout.connect(func() -> void:
		if gen != _retry_gen or not _awaiting or not open:
			return
		_retry_left -= 1
		if _retry_left <= 0:
			_awaiting = false
			return
		send(_retry_cmd)
		_schedule_retry(gen))


func show_window() -> void:
	super.show_window()
	# --econ-at-<key>=x,y: placed there (test screenshots of several).
	var ua := user_args()
	if ua.has("econ-at-" + key):
		var p := str(ua["econ-at-" + key]).split(",")
		if p.size() == 2:
			pos = Vector2(float(p[0]), float(p[1]))


func got_data() -> void:
	_awaiting = false
	# --econ-seq-<key>=cmd|cmd...: test commands sent 3 s apart after the
	# first data (seq_prefix + cmd; "@act:<id>" runs on_act instead).
	if _seq_started:
		return
	_seq_started = true
	var ua := user_args()
	if not ua.has("econ-seq-" + key):
		return
	var k := 0
	for c in str(ua["econ-seq-" + key]).split("|"):
		k += 1
		var cmd := str(c)
		later(3.0 * k, func() -> void:
			if cmd.begins_with("@act:"):
				# @act:<id>[:k=v...]: a tap (numbers become ints).
				var bits := cmd.substr(5).split(":")
				var a := {"id": bits[0]}
				for b in bits.slice(1):
					var kv := str(b).split("=")
					if kv.size() == 2:
						a[kv[0]] = int(kv[1]) if kv[1].is_valid_int() else kv[1]
				var res := act(a)
				print("[rw] %s test act %s -> %s" % [key, str(a), str(res)])
			elif cmd.begins_with("@text:"):
				# @text:<value>: typed into the open text box, then OK.
				set_field(cmd.substr(6))
				act({"id": "input_ok"})
			else:
				send(seq_prefix + cmd))


var seq_prefix := ""
var _seq_started := false


func close() -> void:
	_awaiting = false
	_retry_gen += 1
	sel = {}
	super.close()


func set_status(text: String, bad := false) -> void:
	status = text
	status_bad = bad


# --- the server answers Marketplace / Joint Warehouse in system chat (0.1
# point 3): the newest system line after our last command shows on the
# status line too.
var chat_echo := false
var _chat_mark = null


func send(command: String) -> void:
	super.send(command)
	if chat_echo:
		_chat_mark = _last_chat_row()
		if _chat_mark == null:
			_chat_mark = []


func _last_chat_row():
	if plates == null or plates.get("chat") == null:
		return null
	var rows: Array = plates.chat.rows[0]
	return rows.back() if not rows.is_empty() else null


## Pull the newest system line into the status line (call from draw_body).
func echo_chat() -> void:
	if not chat_echo or _chat_mark == null:
		return
	var last = _last_chat_row()
	if last == null or is_same(last, _chat_mark) or not (last is Array):
		return
	_chat_mark = last
	if (last as Array).size() >= 3 and str(last[2]) == "":
		# A long line is wrapped into rows; continuation rows are indented
		# (row[3] > 0): join back from the message's first row.
		var rows: Array = plates.chat.rows[0]
		var i := rows.size() - 1
		while i > 0 and (rows[i] as Array).size() > 3 and float(rows[i][3]) > 0.0:
			i -= 1
		var parts: Array = []
		for k in range(i, rows.size()):
			parts.append(str(rows[k][0]).strip_edges())
		var t := " ".join(parts)
		var bad := t.contains("cannot") or t.contains("not ") or t.contains("need") or t.contains("no longer") \
			or t.contains("Only") or t.contains("full") or t.contains("must") or t.contains("Enter a valid") \
			or t.contains("There is no") or t.contains("already")
		set_status(t, bad)


## The user arguments (after "--"): {"name": "value"}.
static func user_args() -> Dictionary:
	var out := {}
	for a in OS.get_cmdline_user_args():
		var s := str(a).trim_prefix("--")
		var eq := s.find("=")
		if eq >= 0:
			out[s.left(eq)] = s.substr(eq + 1)
		else:
			out[s] = ""
	return out


## Run `f` after `secs` (test flows).
func later(secs: float, f: Callable) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.create_timer(secs).timeout.connect(f)


# ------------------------------------------------------------------ data

static func commas(n: int) -> String:
	return InventoryWnd._commas(n)


## Big counts short where room is short: 12,345 / 1.23 M style via UI.big.
static func short_count(n: int) -> String:
	if n < 100000:
		return commas(n)
	if n < 1000000:
		return "%dK" % (n / 1000)
	if n < 1000000000:
		return ("%.1fM" % (n / 1000000.0)).replace(".0M", "M") if n < 10000000 else "%dM" % (n / 1000000)
	return UI.big(n).replace(" ", "")


## An icon by the server's basename (getIcon() after the last dot).
static func bicon(base: String) -> Texture2D:
	var b := base.to_lower()
	var dot := b.rfind(".")
	if dot >= 0:
		b = b.substr(dot + 1)
	if b == "":
		b = "etc_question_mark_i00"
	if _bicons.has(b):
		return _bicons[b]
	var t: Texture2D = null
	for n in [b, "etc_question_mark_i00"]:
		var path := "res://ui/icons/%s.png" % n
		if FileAccess.file_exists(path):
			var img := Image.new()
			if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
				t = ImageTexture.create_from_image(img)
				break
	_bicons[b] = t
	return t


## The icon of a server item object: by template id, else by basename.
static func item_tex(d: Dictionary) -> Texture2D:
	var id := int(d.get("id", 0))
	if id > 0:
		var t := InventoryWnd.icon(id)
		if t != null:
			return t
	return bicon(str(d.get("icon", d.get("ic", ""))))


## A tooltip dict for item_tooltip.gd: our own copy when the object id is
## in the inventory, else the template.
func tip_item(d: Dictionary) -> Dictionary:
	var oid := int(d.get("objId", 0))
	if oid != 0 and world != null and world.inventory.has(oid):
		var it: Dictionary = world.inventory[oid].duplicate()
		if d.has("count"):
			it["count"] = int(d["count"])
		return it
	var id := int(d.get("id", 0))
	if id <= 0 and oid != 0 and world != null and world.inventory.has(oid):
		id = int(world.inventory[oid]["item_id"])
	if id <= 0:
		return {}
	var kind := str(InventoryWnd.item_info(id)[3])
	return {"item_id": id, "count": int(d.get("count", 1)), "enchant": int(d.get("enchant", 0)),
		"type2": 0 if kind == "w" else (1 if kind == "a" else 5)}


# ----------------------------------------------------------------- draw

func _clip(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0 or t == null:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k))


## A grid of 36-px cells at (x, y) window px, `cols` x `rows` visible,
## scrolling by its own offset. cells: [{"tex", "count", "enchant",
## "badge", "dim", "mark"}]. Taps: "cell" {"g": gid, "i": i}.
func grid(gid: String, x: float, y: float, cols: int, rows: int, cells: Array) -> void:
	var u: float = hw.u
	var area := Rect2(x, y, cols * CELL, rows * CELL)
	_grid_rects[gid] = area
	var total := maxi(ceili(cells.size() / float(cols)), rows)
	gmax[gid] = maxf(total * CELL - rows * CELL, 0.0)
	var sy := clampf(float(gscroll.get(gid, 0.0)), 0.0, float(gmax[gid]))
	gscroll[gid] = sy
	var gr := at(x, y, area.size.x, area.size.y)
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	for rr in total:
		for c in cols:
			_clip(slot, Rect2(gr.position + Vector2(c * CELL, rr * CELL - sy) * u, Vector2(CELL, CELL) * u),
				Rect2(0, 0, 36, 36), gr)
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	var fs: int = hw.font.px(u)
	for i in cells.size():
		var cell := Rect2(gr.position + Vector2((i % cols) * CELL + 2.0, (i / cols) * CELL + 2.0 - sy) * u,
			Vector2(32, 32) * u)
		if not cell.intersects(gr):
			continue
		var e: Dictionary = cells[i]
		var t: Texture2D = e.get("tex")
		var tint := Color(1, 1, 1, 0.4) if e.get("dim", false) else Color.WHITE
		if t != null:
			var c := cell.intersection(gr)
			var k := t.get_size() / cell.size
			hw.ci.draw_texture_rect_region(t, c, Rect2((c.position - cell.position) * k, c.size * k), tint)
		var whole := gr.encloses(cell)
		if e.has("mark") and whole:
			hw.ci.draw_rect(cell, e["mark"], false, 1.0 * u)
		var n := int(e.get("count", 1))
		if n > 1 and whole:
			var s := short_count(n)
			var w: float = hw.font.width(s, fs)
			hw.font.text(hw.ci, s, (cell.end - Vector2(w + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE,
				Color(0, 0, 0, 0.8))
		var en := int(e.get("enchant", 0))
		if en > 0 and whole:
			hw.font.text(hw.ci, "+%d" % en, (cell.position + Vector2(1.0, 10.0) * u).floor(), fs,
				Color8(255, 217, 105), Color(0, 0, 0, 0.8))
		var badge := str(e.get("badge", ""))
		if badge != "" and whole:
			var bw: float = hw.font.width(badge, fs)
			hw.font.text(hw.ci, badge, (cell.position + Vector2(32.0 * u - bw - 1.0 * u, 10.0 * u)).floor(), fs,
				Color8(176, 210, 255), Color(0, 0, 0, 0.8))
		if sel.get("g", "") == gid and int(sel.get("i", -1)) == i:
			_sel_cell = cell
			if frame != null:
				_clip(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34), gr)
		_hit(cell.intersection(gr), "cell", {"g": gid, "i": i})


## Scroll arrows beside a grid (a tap scrolls two rows).
func grid_arrows(gid: String, x: float, y: float, h: float) -> void:
	var m := float(gmax.get(gid, 0.0))
	if m <= 0.0:
		return
	for b in [[y, "L2UI_CH3/UpButton", -1], [y + h - 15.0, "L2UI_CH3/DownButton", 1]]:
		var t := UI.tex(str(b[1]))
		var r := at(x, float(b[0]), 15, 15)
		if t != null:
			hw.ci.draw_texture_rect_region(t, r, Rect2(0, 0, 15, 15))
		_hit(r.grow(8.0 * hw.u), "garrow", {"g": gid, "d": int(b[2])})
	var frac := float(gscroll.get(gid, 0.0)) / m
	hw.ci.draw_rect(at(x + 5, y + 18 + (h - 41) * frac, 5, 5), GOLD, true)


func grid_arrow_act(a: Dictionary) -> void:
	var g := str(a["g"])
	scroll_grid = g
	gscroll[g] = clampf(float(gscroll.get(g, 0.0)) + int(a["d"]) * CELL * 2.0, 0.0, float(gmax.get(g, 0.0)))


## Drags move the grid last touched (or the base body scroll when none).
func scroll_by(dy_screen: float) -> void:
	if scroll_grid != "" and gmax.has(scroll_grid):
		gscroll[scroll_grid] = clampf(float(gscroll.get(scroll_grid, 0.0)) - dy_screen / hw.u, 0.0,
			float(gmax[scroll_grid]))
		return
	super.scroll_by(dy_screen)


## The union of the shown grids (a drag anywhere on them scrolls).
func grids_area(ids: Array) -> Rect2:
	var r := Rect2()
	for g in ids:
		if not _grid_rects.has(g):
			continue
		r = _grid_rects[g] if r.size == Vector2.ZERO else r.merge(_grid_rects[g])
	return r


## The selected cell's tooltip (item_tooltip.gd), with `hint` under it.
func draw_item_tip(d: Dictionary, hint := "", extra: Array = []) -> void:
	if sel.is_empty() or _sel_cell.size == Vector2.ZERO:
		return
	var it := tip_item(d)
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	if it.is_empty():
		_tip.list = []
		var nm := str(d.get("name", d.get("n", "?")))
		if int(d.get("enchant", 0)) > 0:
			nm = "+%d %s" % [int(d["enchant"]), nm]
		_tip._text(nm, Color8(255, 255, 255))
		if int(d.get("count", 1)) > 1:
			_tip._text(" (%s)" % commas(int(d["count"])), TEXT)
	else:
		_tip.build(it, world.inventory if world != null else {})
	for e in extra:
		_tip._text(str(e[0]), e[1], true, 2)
	if hint != "":
		_tip._text(hint, Color8(130, 130, 130), true, 6)
	_draw_tip_list()


## A plain-text tooltip at the selected cell: lines = [[text, colour]].
func draw_text_tip(lines: Array, anchor := Rect2()) -> void:
	_tip.list = []
	for i in lines.size():
		_tip._text(str(lines[i][0]), lines[i][1], i > 0, 2 if i > 0 else 0)
	if anchor.size != Vector2.ZERO:
		_sel_cell = anchor
	_draw_tip_list()


func _draw_tip_list() -> void:
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	var laid: Dictionary = _tip.layout(_tip.list, hw.font, fs, u)
	var sz: Vector2 = laid["size"] * u
	var screen: Vector2 = hw.ci.get_viewport_rect().size
	var p := Vector2(_sel_cell.end.x + 4.0 * u, _sel_cell.position.y)
	if p.x + sz.x > screen.x:
		p.x = _sel_cell.position.x - 4.0 * u - sz.x
	p.x = clampf(p.x, 0.0, maxf(screen.x - sz.x, 0.0))
	p.y = clampf(p.y, WinTop.min_y(screen.y, sz.y), maxf(screen.y - sz.y, 0.0))
	_tip.draw(hw.ci, p.floor(), laid, hw.font, fs, u, hw)
	_hit(Rect2(p, sz), "tip")


## The status line at y (red for errors), cut to `w`.
func draw_status_line(x: float, y: float, w: float) -> void:
	if status != "":
		label(x, y, fit(status, w), RED if status_bad else GREEN)


## A small retail button (Button_DF_Small).
func small_button(x: float, y: float, w: float, text: String, id: String, enabled := true, extra := {}) -> void:
	button(x, y, w, 22, text, id, enabled, extra)


## A text field look (GroupBox_DF_Text) that opens the phone keyboard.
func field(x: float, y: float, w: float, text: String, placeholder: String, id: String, extra := {}) -> void:
	var r := at(x, y, w, 22)
	hw.split9(CT + "GroupBox_DF_Text", r, [2, 6, 8], [2, 6, 8])
	label(x + 6, y + 4, fit(text, w - 12) if text != "" else placeholder, TEXT if text != "" else DIM)
	_hit(r, id, extra)


## Generic taps of these windows: tooltip dismiss, grid arrows. Returns
## true when handled.
func eco_act(a: Dictionary) -> bool:
	match str(a.get("id", "")):
		"tip":
			sel = {}
			return true
		"garrow":
			grid_arrow_act(a)
			return true
	return false


## An amount typed on the keyboard: digits only, clamped to [lo, hi]
## (hi <= 0: no top).
static func parse_amount(t: String, lo: int, hi: int) -> int:
	var digits := ""
	for ch in t:
		if ch >= "0" and ch <= "9":
			digits += ch
	if digits == "":
		return -1
	var n := int(digits.left(18))
	if hi > 0:
		n = mini(n, hi)
	return maxi(n, lo)


## Free text safe for a bypass argument: no ';', ASCII only.
static func clean(t: String) -> String:
	var out := ""
	for ch in t.replace(";", ""):
		if ch.unicode_at(0) >= 32 and ch.unicode_at(0) < 127:
			out += ch
	return out.strip_edges()


## Words wrapped to `width` window pixels. (rwnd's wrap() cannot be called
## from a subclass: the global wrap(value, min, max) shadows it.)
func wrap_lines(text: String, width: float) -> PackedStringArray:
	var out := PackedStringArray()
	for para in text.replace("\r", "").split("\n"):
		var line := ""
		for word in para.split(" ", false):
			var next := word if line == "" else line + " " + word
			if line != "" and text_w(next) > width:
				out.append(line)
				line = word
			else:
				line = next
		out.append(line)
	return out


## Test flows: run `f` `delay` seconds after the character is in the world
## (its inventory has arrived).
func when_in_world(f: Callable, delay := 4.0) -> void:
	if world != null and not (world.inventory as Dictionary).is_empty():
		later(delay, f)
		return
	later(1.0, func() -> void: when_in_world(f, delay))
