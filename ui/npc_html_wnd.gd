extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The NPC dialogue (the desktop's NPCDialogWnd, "Chat"): the server's HTML
## (NpcHtmlMessage 0x19, ExNpcQuestHtmlMessage FE:8D) laid out and drawn the
## way the native HtmlCtrl does. Spec: mobile_client/docs_npc_html_spec.md
## (layout from the live interface.xdat, every spacing rule measured on
## desktop screenshots, the tag census of the server's pages).
##
## 314 x 408 at x 97, vertically centred; GroupBox at (5,35,302,366); the
## page in (10,39,294,359), wrapped at 278 (294 with the scrollbar off).
## Parse (a forgiving tokenizer) -> layout (line boxes and tables, in desktop
## pixels, into a flat list of draw ops and tap areas) -> draw (clipped,
## scrolled). Text #DCDCDC, links #6699FF underlined, LEVEL #FFCC00; <br>,
## <br1>, <center>, <font color>, <a action>, <button>, <img>, <table>/<tr>/
## <td>, <edit>, <fstring>, entities. A tap on a link or button: $vars filled
## from the edit boxes, a msg= confirmation first, then bypass (0x23) or link
## (0x22); "bypass -h" closes the window. The page's actions are sent exactly
## as written (the server matches them against the page it sent).

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const CT := "L2UI_CT1/"
# The window's size and page area: the NPC dialogue's, unless an instance
# (the community board) sets its own before loading a page.
var W := 314.0
var H := 408.0
var BOX := Rect2(5, 35, 302, 366)
var VIEW := Rect2(10, 39, 294, 359)
var WRAP := 278.0
const TEXT := Color8(220, 220, 220)
const LINK := Color8(102, 153, 255)
const LEVEL := Color8(255, 204, 0)
const CAPTION := Color8(230, 220, 190)
const DESC_CHARS := "gjpqy,;()[]{}/|_$@Q"
## An empty table cell with height=h comes out h-5 (measured on the
## Olympiad page; the cause is unknown).
const EMPTY_CELL_SHRINK := 5.0
## Textures drawn nine-sliced (bSplit9Texture) - [x1,x2,x3],[y1,y2,y3];
## the rest are drawn 1:1, cropped.
const SPLIT9 := {
	"l2ui_ct1/button_df": [[4, 24, 28], [5, 21, 26]],
	"l2ui_ct1/button_df_down": [[4, 24, 28], [5, 21, 26]],
	"l2ui_ct1/button_df_over": [[4, 24, 28], [5, 21, 26]],
	"l2ui_ct1/button_df_small": [[4, 24, 28], [5, 21, 26]],
	"l2ui_ct1/button_df_small_down": [[4, 24, 28], [5, 21, 26]],
	"l2ui_ct1/button_df_calculator": [[13, 15, 28], [26, 26, 26]],
	"l2ui_ch3/refinewnd_back_pattern": [[64, 96, 160], [64, 96, 160]],
	"l2ui_ct1/windows_df_tooltipbg": [[4, 12, 16], [4, 12, 16]],
}
const COLOURS := {"white": Color.WHITE, "black": Color.BLACK, "red": Color.RED, "green": Color.GREEN,
	"blue": Color.BLUE, "yellow": Color.YELLOW, "gray": Color.GRAY, "grey": Color.GRAY}

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var open := false
var object_id := 0
var ops: Array = []              # draw ops in page pixels
var taps: Array = []             # [Rect2 page, {action, msg, op}]
var edits := {}                  # var -> {"text", "type", "op"}
var content_h := 0.0
var scroll := 0.0
var scrollbar := true
var pressed := -1                # the op index held / just tapped
var pressed_until := 0
var confirm := {}                # {"text", "act"} while the msg= box is up
var typing := ""                 # the edit var being typed into
static var _npcs := {}
static var _sys := {}


## Where the player dragged it (by the title bar); -1 = the default place.
var pos := Vector2(-1, -1)
## A second instance is the tutorial viewer (TutorialViewerWnd: title 448
## "Tutorial", anchored top-right): its hits carry kind prefix "tut_".
var title := "Chat"
var centered := false             # centred on screen until moved (the board)
var right := false
var tag := "html"


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var h := H * u
	if pos.x < 0.0 and centered:
		return Rect2(((screen - Vector2(W, H) * u) * 0.5).floor().max(Vector2.ZERO), Vector2(W * u, h))
	if pos.x < 0.0 and right:
		return Rect2(Vector2(floorf(maxf(screen.x - (W + 40.0) * u, 0.0)), floorf(maxf(minf(40.0 * u, screen.y - h), 0.0))),
			Vector2(W * u, h))
	if pos.x < 0.0:
		return Rect2(Vector2(floorf(minf(97.0 * u, maxf(screen.x - W * u, 0.0))), floorf(maxf((screen.y - h) * 0.5, 0.0))),
			Vector2(W * u, h))
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - W * u, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, h), maxf(screen.y - h, 0.0))),
		Vector2(W * u, h))


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func view_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func close_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(W - 28.0, 3.0) * hw.u, Vector2(24, 24) * hw.u)


# ------------------------------------------------------------------ load

## A new page (it replaces the one shown, scrolled back to the top).
func load_html(html: String, npc_object_id: int) -> void:
	object_id = npc_object_id
	scroll = 0.0
	pressed = -1
	confirm = {}
	typing = ""
	edits = {}
	var toks := tokenize(html)
	scrollbar = true
	for t in toks:
		if t["t"] == "tag" and not t["close"]:
			if t["name"] == "body" and str(t["a"].get("scroll", "")).to_lower() == "no":
				scrollbar = false
			if t["name"] == "html" and t["a"].has("noscrollbar"):
				scrollbar = false
	var width := WRAP if scrollbar else VIEW.size.x
	var out := _layout(toks, 0, toks.size(), width, false, "left")
	ops = out["ops"]
	taps = out["taps"]
	content_h = out["h"]
	for i in ops.size():
		if ops[i]["k"] == "edit":
			edits[str(ops[i]["var"])] = {"text": "", "type": ops[i]["type"], "op": i}
	open = true


## Tags, text and entities of L2's HTML: attributes quoted, single-quoted
## or bare, names in any case; comments, tabs and line breaks dropped,
## spaces kept.
static func tokenize(html: String) -> Array:
	var out := []
	var i := 0
	var n := html.length()
	var text := ""
	while i < n:
		var c := html[i]
		if c == "<":
			if html.substr(i, 4) == "<!--":
				var e := html.find("-->", i + 4)
				i = n if e < 0 else e + 3
				continue
			var e := i + 1
			var q := ""
			while e < n:
				var ch := html[e]
				if q != "":
					if ch == q:
						q = ""
				elif ch == "\"" or ch == "'":
					q = ch
				elif ch == ">":
					break
				e += 1
			if text != "":
				out.append({"t": "text", "s": text})
				text = ""
			out.append(_tag(html.substr(i + 1, e - i - 1)))
			i = e + 1
			continue
		if c == "\r" or c == "\n" or c == "\t":
			i += 1
			continue
		text += c
		i += 1
	if text != "":
		out.append({"t": "text", "s": text})
	for t in out:
		if t["t"] == "text":
			t["s"] = _entities(str(t["s"]))
	return out


static func _tag(body: String) -> Dictionary:
	var s := body.strip_edges()
	var close := s.begins_with("/")
	if close:
		s = s.substr(1)
	if s.ends_with("/"):
		s = s.left(s.length() - 1)
	var name := ""
	var i := 0
	while i < s.length() and not s[i] in " \t\r\n=":
		name += s[i]
		i += 1
	var attrs := {}
	while i < s.length():
		while i < s.length() and s[i] in " \t\r\n":
			i += 1
		var key := ""
		while i < s.length() and not s[i] in " \t\r\n=":
			key += s[i]
			i += 1
		while i < s.length() and s[i] in " \t\r\n":
			i += 1
		var val := ""
		if i < s.length() and s[i] == "=":
			i += 1
			while i < s.length() and s[i] in " \t\r\n":
				i += 1
			if i < s.length() and (s[i] == "\"" or s[i] == "'"):
				var q := s[i]
				var e := s.find(q, i + 1)
				if e < 0:
					e = s.length()
				val = s.substr(i + 1, e - i - 1)
				i = e + 1
			else:
				while i < s.length() and not s[i] in " \t\r\n":
					val += s[i]
					i += 1
		if key != "":
			attrs[key.to_lower()] = val
	return {"t": "tag", "name": name.to_lower(), "close": close, "a": attrs}


static func _entities(s: String) -> String:
	if not "&" in s:
		return s
	for pair in [["&nbsp;", " "], ["&lt;", "<"], ["&gt;", ">"], ["&quot;", "\""], ["&lsquo;", "'"],
			["&rsquo;", "'"], ["&apos;", "'"], ["&amp;", "&"]]:
		s = s.replacen(pair[0], pair[1])
	return s


# ---------------------------------------------------------------- layout

## Lay tokens [from, to) out in a column `width` wide: {"ops", "taps", "h"}.
## Body flow (cell=false): wrapped lines 15 apart; a finished line is 12
## tall, 15 when its last text item has a descender; <br1> +5, <br> +14,
## <br> on an empty line +9. Table cells (cell=true): text rows 13, <br> 10.
func _layout(toks: Array, from: int, to: int, width: float, cell: bool, align: String) -> Dictionary:
	var fl := {"ops": [], "taps": [], "width": width, "cell": cell, "align": align,
		"x": 0.0, "top": 0.0, "line": [], "line_h": 0.0, "desc": false, "empty": true,
		"colour": [TEXT], "link": [{}], "center": 0}
	var i := from
	while i < to:
		var t: Dictionary = toks[i]
		if t["t"] == "text":
			_text(fl, str(t["s"]))
			i += 1
			continue
		var name: String = t["name"]
		var a: Dictionary = t["a"]
		if t["close"]:
			match name:
				"font":
					if fl["colour"].size() > 1:
						fl["colour"].pop_back()
				"a":
					if fl["link"].size() > 1:
						fl["link"].pop_back()
				"center":
					_end_line(fl, 0.0)
					fl["center"] = maxi(int(fl["center"]) - 1, 0)
			i += 1
			continue
		match name:
			"br":
				_break(fl, 9.0 if fl["empty"] else (10.0 if cell else 14.0))
			"br1":
				_break(fl, 5.0)
			"center":
				if not fl["empty"]:
					_end_line(fl, 0.0)
				fl["center"] = int(fl["center"]) + 1
			"font":
				fl["colour"].append(_colour(str(a.get("color", "")), fl["colour"][-1]))
			"a":
				fl["link"].append({"action": str(a.get("action", "")), "msg": str(a.get("msg", ""))})
			"img":
				_box(fl, {"k": "img", "src": str(a.get("src", "")), "w": _num(a.get("width"), 32),
					"h": _num(a.get("height"), 32)}, {})
			"button":
				var bw := _num(a.get("width"), 65)
				var bh := _num(a.get("height"), 21)
				_box(fl, {"k": "button", "w": bw, "h": bh, "fore": str(a.get("fore", "L2UI_CT1.Button_DF")),
					"back": str(a.get("back", "L2UI_CT1.Button_DF_Down")), "value": str(a.get("value", ""))},
					{"action": str(a.get("action", "")), "msg": str(a.get("msg", ""))})
			"edit", "multiedit":
				_box(fl, {"k": "edit", "w": _num(a.get("width"), 100), "h": maxf(_num(a.get("height"), 15), 15),
					"var": str(a.get("var", "")), "type": str(a.get("type", "")).to_lower()}, {"edit": str(a.get("var", ""))})
			"combobox":
				var items := str(a.get("list", "")).split(";", false)
				_box(fl, {"k": "edit", "w": _num(a.get("width"), 100), "h": 15.0, "var": str(a.get("var", "")),
					"type": "combo", "list": items}, {"edit": str(a.get("var", ""))})
			"fstring":
				var e := i + 1
				var id := ""
				while e < to and not (toks[e]["t"] == "tag" and toks[e]["name"] == "fstring"):
					if toks[e]["t"] == "text":
						id += str(toks[e]["s"])
					e += 1
				_text(fl, _fstring(id.strip_edges(), a))
				i = e + 1
				continue
			"table":
				var e := _closing(toks, i, to, "table")
				if not fl["empty"]:
					_end_line(fl, 0.0)
				_table(fl, toks, i, e, a)
				i = e + 1
				continue
		i += 1
	if not fl["empty"]:
		_end_line(fl, 0.0)
		fl["top"] = float(fl["top"]) + _line_height(fl)
	return {"ops": fl["ops"], "taps": fl["taps"], "h": float(fl["top"])}


func _px() -> int:
	return hw.font.px(hw.u)


func _w(s: String) -> float:
	return hw.font.width(s, _px()) / hw.u


## Links are drawn in the client's larger face (the bitmap fonts only scale
## by whole steps) on taller rows, and a link alone on its line takes taps
## across the whole row: a one-word link at the desktop size is too small a
## target for a finger.
const L2Font := preload("res://l2font.gd")
static var _link_font = null


func _lf():
	if _link_font == null:
		# The same face, allowed to scale by a fraction (LargeFont-e's glyph
		# table does not match its picture).
		_link_font = L2Font.build("SmallFont-e")
		if _link_font.loaded:
			_link_font.font.fixed_size_scale_mode = 2
		else:
			_link_font = hw.font
	return _link_font


const LINK_SCALE := 1.35


func _px_link() -> int:
	return roundi(hw.font.px(hw.u) * LINK_SCALE)


func _wl(s: String) -> float:
	return _lf().width(s, _px_link()) / hw.u


## A text run: placed word by word (spaces kept), wrapped at spaces.
func _text(fl: Dictionary, s: String) -> void:
	if s == "":
		return
	var colour: Color = fl["colour"][-1]
	var link: Dictionary = fl["link"][-1]
	if not link.is_empty() and colour == TEXT:
		colour = LINK
	var has_desc := false
	for ch in s:
		if ch in DESC_CHARS:
			has_desc = true
			break
	var re := RegEx.create_from_string("\\s+|\\S+")
	var piece := ""
	var px := float(fl["x"])
	var big := not link.is_empty()
	for m in re.search_all(s):
		var tok: String = m.get_string()
		var space := tok.strip_edges() == ""
		var tw := _wl(tok) if big else _w(tok)
		# The desktop lets a line run a pixel or two past the width ("...of
		# Mammon", advance 279 in 278, stays on its line).
		if not space and float(fl["x"]) + (_wl(piece) if big else _w(piece)) + tw > float(fl["width"]) + 2.0 and (float(fl["x"]) > 0.0 or piece != ""):
			_put_text(fl, piece, px, colour, link)
			_wrap_line(fl)
			piece = ""
			px = 0.0
		# Spaces at the start of a wrapped line go (after a <br> they stay).
		if space and piece == "" and fl.get("wrapped", false):
			continue
		piece += tok
	_put_text(fl, piece, px, colour, link)
	fl["desc"] = has_desc


func _put_text(fl: Dictionary, piece: String, px: float, colour: Color, link: Dictionary) -> void:
	if piece == "":
		return
	var big := not link.is_empty()
	var w := _wl(piece) if big else _w(piece)
	var op := {"k": "text", "x": float(fl["x"]), "y": float(fl["top"]), "s": piece, "c": colour,
		"u": big, "w": w, "big": big}
	fl["ops"].append(op)
	fl["line"].append(op)
	if big:
		fl["taps"].append([Rect2(op["x"], op["y"] - 3.0, w, 23.0), link, op])
	fl["x"] = float(fl["x"]) + w
	fl["empty"] = false
	fl["wrapped"] = false
	fl["line_h"] = maxf(float(fl["line_h"]), 19.0 if big else (13.0 if fl["cell"] else 12.0))


## An inline box (img, button, edit): on this line if it fits.
func _box(fl: Dictionary, op: Dictionary, tap: Dictionary) -> void:
	var w := float(op["w"])
	if float(fl["x"]) > 0.0 and float(fl["x"]) + w > float(fl["width"]):
		_wrap_line(fl)
	op["x"] = float(fl["x"])
	op["y"] = float(fl["top"])
	fl["ops"].append(op)
	fl["line"].append(op)
	if not tap.is_empty():
		fl["taps"].append([Rect2(op["x"], op["y"], w, maxf(float(op["h"]), 15.0)), tap, op])
	fl["x"] = float(fl["x"]) + w
	fl["empty"] = false
	fl["desc"] = false
	fl["line_h"] = maxf(float(fl["line_h"]), float(op["h"]))


func _line_height(fl: Dictionary) -> float:
	if fl["cell"]:
		return maxf(float(fl["line_h"]), 13.0)
	var h := 15.0 if fl["desc"] else 12.0
	return maxf(h, float(fl["line_h"]))


## A wrap inside a run: the next line 15 below (or under a taller box).
func _wrap_line(fl: Dictionary) -> void:
	var step := maxf(15.0, float(fl["line_h"]) + (0.0 if float(fl["line_h"]) <= 15.0 else 2.0))
	_end_line(fl, step)
	fl["wrapped"] = true


## Finish the line: centre it if asked, move `step` down.
func _end_line(fl: Dictionary, step: float) -> void:
	var line: Array = fl["line"]
	if not line.is_empty() and not fl["cell"]:
		var only_link := true
		for op in line:
			if not op.get("big", false):
				only_link = false
		if only_link:
			var link_taps := []
			for t in fl["taps"]:
				if line.has(t[2]):
					link_taps.append(t)
			if link_taps.size() == 1:
				var tr: Rect2 = link_taps[0][0]
				link_taps[0][0] = Rect2(0.0, tr.position.y, float(fl["width"]), tr.size.y)
	if not line.is_empty():
		var used := 0.0
		for op in line:
			used = maxf(used, float(op["x"]) + float(op["w"]))
		var shift := 0.0
		if int(fl["center"]) > 0 or fl["align"] == "center":
			shift = floorf((float(fl["width"]) - used) * 0.5)
		elif fl["align"] == "right":
			shift = float(fl["width"]) - used
		if shift != 0.0:
			for op in line:
				op["x"] = float(op["x"]) + shift
			for t in fl["taps"]:
				if line.has(t[2]):
					t[0].position.x += shift
	fl["line"] = []
	fl["x"] = 0.0
	fl["top"] = float(fl["top"]) + step
	if step > 0.0:
		fl["line_h"] = 0.0
		fl["empty"] = true


## <br> / <br1>: end the line, then the gap.
func _break(fl: Dictionary, gap: float) -> void:
	if fl["empty"]:
		fl["top"] = float(fl["top"]) + gap
		return
	var h := _line_height(fl)
	_end_line(fl, 0.0)
	fl["top"] = float(fl["top"]) + h + gap
	fl["line_h"] = 0.0
	fl["empty"] = true
	fl["desc"] = false


static func _closing(toks: Array, from: int, to: int, name: String) -> int:
	var depth := 0
	for i in range(from, to):
		var t: Dictionary = toks[i]
		if t["t"] == "tag" and t["name"] == name:
			depth += -1 if t["close"] else 1
			if depth == 0:
				return i
	return to - 1


## A table: rows of cells, each laid out in its column's width; widths from
## width / fixwidth, the rest shared; row height = its tallest cell (an
## empty cell with height=h: h-5); align / valign; bgcolor, background.
func _table(fl: Dictionary, toks: Array, from: int, to: int, a: Dictionary) -> void:
	var rows := []
	var i := from + 1
	while i < to:
		var t: Dictionary = toks[i]
		if t["t"] == "tag" and not t["close"] and t["name"] == "tr":
			rows.append([])
		elif t["t"] == "tag" and not t["close"] and t["name"] == "td":
			if rows.is_empty():
				rows.append([])
			var e := _closing(toks, i, to, "td")
			# A td without its </td> ends at the next td / tr.
			var j := i + 1
			while j < e:
				var tj: Dictionary = toks[j]
				if tj["t"] == "tag" and not tj["close"] and tj["name"] in ["td", "tr"]:
					break
				if tj["t"] == "tag" and not tj["close"] and tj["name"] == "table":
					j = _closing(toks, j, to, "table")
				j += 1
			rows[-1].append({"a": t["a"], "from": i + 1, "to": j})
			i = j if j < e else e + 1
			continue
		elif t["t"] == "tag" and not t["close"] and t["name"] == "table":
			i = _closing(toks, i, to, "table") + 1
			continue
		i += 1
	var avail := float(fl["width"])
	var tw := _num(a.get("width"), avail)
	var pad := _num(a.get("cellpadding"), 0)
	var gap := _num(a.get("cellspacing"), 0)
	var cols := 0
	for r in rows:
		cols = maxi(cols, (r as Array).size())
	var widths := []
	for c in cols:
		widths.append(-1.0)
	for r in rows:
		for c in (r as Array).size():
			var ca: Dictionary = r[c]["a"]
			var cw := _num(ca.get("fixwidth", ca.get("width")), -1)
			if cw > 0 and widths[c] < 0:
				widths[c] = cw
	var fixed := 0.0
	var free := 0
	for c in cols:
		if widths[c] > 0:
			fixed += widths[c]
		else:
			free += 1
	for c in cols:
		if widths[c] < 0:
			widths[c] = maxf((tw - fixed - gap * (cols + 1)) / maxf(free, 1), 0.0)
	var sum := gap * (cols + 1)
	for c in cols:
		sum += widths[c]
	if not a.has("width"):
		tw = sum
	# Where the table sits: centred by <center> / align=center.
	var tx := 0.0
	if int(fl["center"]) > 0 or str(a.get("align", "")).to_lower() == "center" or fl["align"] == "center":
		tx = floorf((avail - tw) * 0.5)
	var ty := float(fl["top"])
	var table_ops := []
	var y := ty + gap
	for r in rows:
		var laid := []
		var row_h := 0.0
		for c in (r as Array).size():
			var cell: Dictionary = r[c]
			var ca: Dictionary = cell["a"]
			var cw: float = widths[c] - pad * 2.0
			var res := _layout(toks, int(cell["from"]), int(cell["to"]), maxf(cw, 1.0), true,
				str(ca.get("align", "left")).to_lower())
			var ch := float(res["h"])
			var declared := _num(ca.get("fixheight", ca.get("height")), -1)
			if declared > 0:
				ch = (declared - EMPTY_CELL_SHRINK) if (res["ops"] as Array).is_empty() else maxf(ch, declared)
			laid.append(res)
			row_h = maxf(row_h, ch + pad * 2.0)
		var x := tx + gap
		for c in laid.size():
			var cell: Dictionary = r[c]
			var ca: Dictionary = cell["a"]
			var res: Dictionary = laid[c]
			var cw: float = widths[c]
			var dy := pad
			var va := str(ca.get("valign", "")).to_lower()
			if va == "center" or va == "middle":
				dy = pad + floorf((row_h - pad * 2.0 - float(res["h"])) * 0.5)
			elif va == "bottom":
				dy = row_h - pad - float(res["h"])
			if ca.has("bgcolor"):
				table_ops.append({"k": "fill", "x": x, "y": y, "w": cw, "h": row_h, "c": _colour(str(ca["bgcolor"]), TEXT)})
			if ca.has("background"):
				table_ops.append({"k": "img", "src": str(ca["background"]), "x": x, "y": y, "w": cw, "h": row_h})
			for op in res["ops"]:
				op["x"] = float(op["x"]) + x + pad
				op["y"] = float(op["y"]) + y + dy
				table_ops.append(op)
			for tp in res["taps"]:
				tp[0].position += Vector2(x + pad, y + dy)
				fl["taps"].append(tp)
			x += cw + gap
		y += row_h + gap
	var th := maxf(y - ty, _num(a.get("height"), 0))
	var under := []
	if a.has("bgcolor"):
		under.append({"k": "fill", "x": tx, "y": ty, "w": tw, "h": th, "c": _colour(str(a["bgcolor"]), TEXT)})
	if a.has("background"):
		under.append({"k": "img", "src": str(a["background"]), "x": tx, "y": ty, "w": tw, "h": th})
	fl["ops"].append_array(under + table_ops)
	fl["top"] = ty + th
	fl["x"] = 0.0
	fl["empty"] = true
	fl["line_h"] = 0.0


static func _num(v, dflt: float) -> float:
	if v == null:
		return dflt
	var s := str(v).strip_edges()
	return float(s) if s.is_valid_float() else dflt


static func _colour(v: String, dflt: Color) -> Color:
	var s := v.strip_edges().trim_prefix("#")
	if s.to_upper() == "LEVEL":
		return LEVEL
	if COLOURS.has(s.to_lower()):
		return COLOURS[s.to_lower()]
	if s.length() == 6 and s.is_valid_hex_number():
		return Color("#" + s)
	return dflt


## <fstring p1=".." ...>ID</fstring>: the NpcString with $s1.. filled.
func _fstring(id: String, a: Dictionary) -> String:
	if _npcs.is_empty():
		var path := "res://ui/chat_text.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		_npcs = (v as Dictionary).get("npcs", {"_": ""}) if v is Dictionary else {"_": ""}
		_sys = (v as Dictionary).get("sys", {}) if v is Dictionary else {}
	var text := str(_npcs.get(id, id))
	for k in range(1, 6):
		text = text.replace("$s%d" % k, str(a.get("p%d" % k, "")))
	return text


# ---------------------------------------------------------------- input

func hits(screen: Vector2) -> Array:
	var u: float = hw.u
	var out := [[rect(screen), {"kind": "swallow"}], [view_rect(screen), {"kind": tag + "_view"}]]
	var vr := view_rect(screen)
	for i in taps.size():
		var r: Rect2 = taps[i][0]
		var sr := Rect2(vr.position + (r.position - Vector2(0, scroll)) * u, r.size * u)
		if vr.intersects(sr):
			out.append([sr.intersection(vr), {"kind": tag + "_tap", "tap": i}])
	out.append([close_rect(screen).grow(4.0 * u), {"kind": tag + "_close"}])
	if not confirm.is_empty():
		out.append([Rect2(Vector2.ZERO, screen), {"kind": "swallow"}])
		var cr := _confirm_rect(screen)
		out.append([Rect2(cr.position + Vector2(40, 72) * u, Vector2(80, 24) * u), {"kind": tag + "_ok"}])
		out.append([Rect2(cr.position + Vector2(140, 72) * u, Vector2(80, 24) * u), {"kind": tag + "_cancel"}])
	return out


## A tap that hit no link or button: the nearest one within `slop` screen
## pixels of it (a fingertip is wider than a one-word link), or -1.
func nearest_tap(screen: Vector2, at: Vector2, slop: float) -> int:
	var u: float = hw.u
	var vr := view_rect(screen)
	var best := -1
	var best_d := slop
	for i in taps.size():
		var r: Rect2 = taps[i][0]
		var sr := Rect2(vr.position + (r.position - Vector2(0, scroll)) * u, r.size * u)
		if not vr.intersects(sr):
			continue
		var d := Vector2(maxf(maxf(sr.position.x - at.x, at.x - sr.end.x), 0.0),
			maxf(maxf(sr.position.y - at.y, at.y - sr.end.y), 0.0)).length()
		if d < best_d:
			best_d = d
			best = i
	return best


func scroll_by(px: float) -> void:
	scroll = clampf(scroll + px / hw.u, 0.0, maxf(content_h - VIEW.size.y, 0.0))


## A tap on link / button / edit i: {"send": "bypass"|"link", "cmd", "hide"}
## to act on, {"edit": var} to type into, or {} (a confirmation is up now,
## or nothing to send).
func tap(i: int) -> Dictionary:
	if i < 0 or i >= taps.size():
		return {}
	var t: Dictionary = taps[i][1]
	pressed = ops.find(taps[i][2])
	pressed_until = Time.get_ticks_msec() + 250
	if t.has("edit"):
		return {"edit": str(t["edit"])}
	var act := _action(str(t.get("action", "")))
	if act.is_empty():
		return {}
	var msg := str(t.get("msg", ""))
	if msg != "":
		confirm = {"text": _msg_text(msg), "act": act}
		return {}
	return act


## Parse an action: "bypass [-h] CMD" / "link PATH" / "url ADDRESS", $vars filled in; an
## empty command is never sent (the server disconnects on it).
func _action(action: String) -> Dictionary:
	var s := action.strip_edges()
	var low := s.to_lower()
	var out := {}
	if low.begins_with("bypass"):
		var rest := s.substr(6).strip_edges()
		var hide := false
		if rest.begins_with("-h") and (rest.length() == 2 or rest[2] in " \t"):
			rest = rest.substr(2).strip_edges()
			hide = true
		out = {"send": "bypass", "cmd": rest, "hide": hide}
	elif low.begins_with("link"):
		out = {"send": "link", "cmd": s.substr(4).strip_edges(), "hide": false}
	elif low.begins_with("url "):
		# This server's own action: open a web address in the phone's
		# browser (the board's vote link) - http(s) only.
		var url := s.substr(4).strip_edges()
		if not (url.to_lower().begins_with("http://") or url.to_lower().begins_with("https://")):
			return {}
		return {"send": "url", "cmd": url, "hide": false}
	else:
		return {}
	if "$" in str(out["cmd"]):
		var names := edits.keys()
		names.sort_custom(func(x, y): return str(x).length() > str(y).length())
		for v in names:
			out["cmd"] = str(out["cmd"]).replace("$" + str(v), str(edits[v]["text"]))
		out["cmd"] = str(out["cmd"]).strip_edges()
	if str(out["cmd"]) == "":
		return {}
	return out


func _msg_text(msg: String) -> String:
	var parts := msg.split(";")
	_fstring("", {})
	var rec = _sys.get(parts[0].strip_edges())
	var text := str(rec[0]) if rec is Array and not rec.is_empty() else msg
	for k in range(1, parts.size()):
		text = text.replace("$s%d" % k, parts[k])
	return text


func _confirm_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(260, 104) * u
	return Rect2(((screen - s) * 0.5).floor(), s)


# ----------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := rect(screen).position
	hw.frame(o, W, H, title)
	hw.split9(CT + "GroupBox_DF", Rect2(o + BOX.position * u, BOX.size * u), [2, 6, 8], [2, 6, 8])
	var vr := view_rect(screen)
	scroll_by(0.0)
	var fs := _px()
	for i in ops.size():
		var op: Dictionary = ops[i]
		var r := Rect2(vr.position + (Vector2(float(op["x"]), float(op["y"]) - scroll)) * u,
			Vector2(float(op.get("w", 0.0)), float(op.get("h", 15.0))) * u)
		match str(op["k"]):
			"text":
				var big: bool = op.get("big", false)
				if r.position.y < vr.position.y - 2.0 * u or r.position.y + (17.0 if big else 13.0) * u > vr.end.y:
					continue
				var c: Color = op["c"]
				if i == pressed and Time.get_ticks_msec() < pressed_until:
					c = c.lightened(0.4)
				var base := 13.0 if big else 10.0
				(_lf() if big else hw.font).text(ci, str(op["s"]), (r.position + Vector2(0, base) * u).floor(),
					_px_link() if big else fs, c, Color(0, 0, 0, 0.5))
				if op["u"]:
					# Under the ink, 3 rows below the baseline, to a pixel past
					# the last letter (the advance minus the trailing gap).
					var tail := str(op["s"]).strip_edges(false, true)
					var uw := (_wl(tail) if big else _w(tail)) - 1.0
					ci.draw_rect(Rect2((r.position + Vector2(0, base + 2.0) * u).floor(), Vector2(maxf(uw, 1.0), 1.0) * u), c)
			"fill":
				_clip_rect(r, vr, op["c"])
			"img":
				_texture(str(op["src"]), r, vr, false)
			"button":
				var down := i == pressed and Time.get_ticks_msec() < pressed_until
				_texture(str(op["back"] if down else op["fore"]), r, vr, true)
				if vr.encloses(r):
					hw.font.text_centred(ci, str(op["value"]),
						Vector2(r.get_center().x, r.get_center().y + fs * 0.35).floor(), fs, CAPTION)
			"edit":
				_clip_rect(r, vr, Color(0, 0, 0, 0.8))
				if vr.encloses(r):
					ci.draw_rect(r, Color8(176, 146, 92) if typing == str(op["var"]) else Color8(110, 95, 70), false,
						maxf(1.0, roundf(u)))
					var e: Dictionary = edits.get(str(op["var"]), {})
					var shown := str(e.get("text", ""))
					if str(op["type"]) == "password":
						shown = "*".repeat(shown.length())
					# Longer than the box: a one-line edit shows its end (where
					# the typing is), a multiedit wraps and shows its last rows.
					var per := maxi(int((float(op.get("w", 100.0)) - 6.0) / 5.5), 4)
					var rows := maxi(int((float(op.get("h", 15.0)) - 2.0) / 13.0), 1)
					var lines := PackedStringArray()
					if rows == 1:
						lines.append(shown.right(per) if shown.length() > per else shown)
					else:
						var rest := shown
						while rest.length() > per:
							var cut := rest.left(per).rfind(" ")
							cut = per if cut < per / 2 else cut + 1
							lines.append(rest.left(cut))
							rest = rest.substr(cut)
						lines.append(rest)
						if lines.size() > rows:
							lines = lines.slice(lines.size() - rows)
					for li in lines.size():
						hw.font.text(ci, lines[li], (r.position + Vector2(3, 11 + 13 * li) * u).floor(), fs, TEXT)
	# The scrollbar's arrows (drawn even when the page fits, as the desktop
	# does), and where the view is in the page.
	if scrollbar:
		for pair in [["ScrollBarUpBtn", 0.0], ["ScrollBarDownBtn", VIEW.size.y - 16.0]]:
			var at := UI.tex("L2UI_CH3/" + str(pair[0]))
			if at != null:
				ci.draw_texture_rect(at, Rect2(vr.position + Vector2(WRAP, float(pair[1])) * u, Vector2(16, 16) * u), false)
	if scrollbar and content_h > VIEW.size.y:
		var track := VIEW.size.y - 40.0
		var th := maxf(track * VIEW.size.y / content_h, 16.0)
		var ty := 20.0 + (track - th) * scroll / (content_h - VIEW.size.y)
		ci.draw_rect(Rect2(vr.position + Vector2(WRAP + 7.0, 20.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(vr.position + Vector2(WRAP + 7.0, ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))
	if not confirm.is_empty():
		_draw_confirm(screen)


func _draw_confirm(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	var r := _confirm_rect(screen)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var lines := []
	var line := ""
	for word in str(confirm["text"]).split(" ", false):
		var trial := word if line == "" else line + " " + word
		if line != "" and _w(trial) > 240.0:
			lines.append(line)
			line = word
		else:
			line = trial
	lines.append(line)
	for k in mini(lines.size(), 4):
		hw.label_c(r.position, 130, 10 + k * 15, str(lines[k]), TEXT)
	for pair in [[Vector2(40, 72), "OK"], [Vector2(140, 72), "Cancel"]]:
		hw.split9(CT + "Button_DF", Rect2(r.position + pair[0] * u, Vector2(80, 24) * u), [4, 24, 28], [5, 21, 26])
		hw.label_c(r.position, pair[0].x + 40, pair[0].y + 5, str(pair[1]), CAPTION)


func _clip_rect(r: Rect2, clip: Rect2, c: Color) -> void:
	var x := r.intersection(clip)
	if x.size.x > 0.0 and x.size.y > 0.0:
		hw.ci.draw_rect(x, c)


## An HTML texture name ("L2UI_CT1.Button_DF", "L2UI_CT1.Button.Button_DF",
## "Icon.etc_x_i00", "L2UI.SquareWhite") drawn into `r`: nine-sliced for the
## split9 ones, else 1:1 cropped; the flat L2UI.HTML squares as fills.
func _texture(src: String, r: Rect2, clip: Rect2, button: bool) -> void:
	var parts := src.split(".")
	if parts.size() < 2:
		return
	var pkg := parts[0].to_lower()
	var name := parts[parts.size() - 1]
	var low := name.to_lower()
	if pkg == "l2ui" and low.begins_with("square"):
		if low == "squarewhite":
			_clip_rect(r, clip, Color.WHITE)
		elif low == "squaregray":
			_clip_rect(r, clip, Color(0.5, 0.5, 0.5))
		return
	var t: Texture2D = null
	if pkg == "icon":
		t = ShortcutWnd.icon_tex(low)
	else:
		t = UI.tex(parts[0] + "/" + name)
	if t == null:
		if button:
			hw.split9(CT + "Button_DF", r.intersection(clip), [4, 24, 28], [5, 21, 26])
		return
	var key := pkg + "/" + low
	if SPLIT9.has(key) and clip.encloses(r):
		hw.split9(parts[0] + "/" + name, r, SPLIT9[key][0], SPLIT9[key][1])
		return
	if pkg == "icon":
		_clipped(t, r, Rect2(Vector2.ZERO, t.get_size()), clip)
		return
	# 1:1, cropped to the box (u screen pixels per texture pixel).
	var u: float = hw.u
	var src_size := Vector2(minf(t.get_width(), r.size.x / u), minf(t.get_height(), r.size.y / u))
	_clipped(t, Rect2(r.position, src_size * u), Rect2(Vector2.ZERO, src_size), clip)


func _clipped(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0:
		return
	var k := src.size / dst.size
	hw.ci.draw_texture_rect_region(t, c, Rect2(src.position + (c.position - dst.position) * k, c.size * k))
