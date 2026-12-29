extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Base of the windows that bring the main server's custom features (the
## desktop's Ultralight pages: board, tasks, vote, marketplace...) to the
## phone in the retail look: a Windows_DF frame with its title, close
## button, tabs, list boxes, buttons, a scrolling body and a phone-keyboard
## text box, all from L2UI_CT1 art like friend_wnd.gd.
##
## A feature extends this, sets `key`, `title`, `W`, `H` and overrides
## draw_body(o) / on_act(a) (+ on_ul / on_token / on_text as needed), then
## registers once: nameplates.add_rw(window). nameplates draws it in the
## floating-window order; main.gd routes its taps (hit kind "rw"), title
## drags (move), body drags (scroll) and the keyboard to it - no per-window
## code there.
##
## Taps: _hit(rect, id, extra) records {"kind": "rw", "w": key, "id": id};
## on_act(a) gets them. The generic ids are handled here: close, swallow,
## tab ({"i"}), input_type / input_ok / input_cancel.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"
const TEXT := Color8(220, 220, 220)
const GREY := Color8(163, 163, 163)
const DIM := Color8(130, 130, 130)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const GOLD := Color8(176, 155, 121)
const YELLOW := Color8(255, 221, 102)
const GREEN := Color8(130, 220, 120)
const RED := Color8(240, 100, 90)
const ROW_H := 18.0

var key := ""                  # registry name, unique per window
## The Ultralight window ids (UltralightWindow.java) this feature owns:
## their packets come to on_ul / on_call.
var ul_ids: Array = []
## Shown in the Services menu when not "" (a tap there runs open_from_menu).
var menu_label := ""
var menu_icon := ""
var title := ""
var W := 316.0
var H := 376.0
var hw = null                  # hud_windows.gd: canvas, scale, font, frame art
var net: Node = null           # the Net autoload
var world: Node = null         # main.gd (me, inventory, target...)
var open := false
var pos := Vector2(-1, -1)
var tab := 0
## The body scroll, in window pixels; scroll_max is set by draw_body.
var scroll := 0.0
var scroll_max := 0.0
## The text box over the window: {"field", "prompt", "text", "max"}.
var input := {}
var _hits: Array = []
var _o := Vector2.ZERO


# ------------------------------------------------------------ to override

## The window's contents; o = its top-left on screen.
func draw_body(_o: Vector2) -> void:
	pass


## A tap that is not one of the generic ids. May return {"keyboard": on},
## {"confirm": [text, data]} (answered through on_confirm), {"close": true}.
func on_act(_a: Dictionary) -> Dictionary:
	return {}


## An Ultralight packet for one of this feature's window ids:
## {"op", "id", "str", ["rect"]} (UltralightWindow.java ops). By default
## an eval (op 7) of the form window.NAME&&NAME(ARG) becomes
## on_call(NAME, ARG parsed as JSON or null), others go to on_ul_other.
func on_ul(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) != 7:
		on_ul_other(ev)
		return
	var call := parse_eval(str(ev.get("str", "")))
	if call.is_empty():
		print("[rw] %s: unparsed eval %s" % [key, str(ev.get("str", "")).left(120)])
		return
	on_call(str(call[0]), call[1])


## One page function call the server evaluated for the desktop.
func on_call(_name: String, _arg: Variant) -> void:
	pass


func on_ul_other(_ev: Dictionary) -> void:
	pass


## The tap on this window's Services menu entry.
func open_from_menu() -> void:
	show_window()


static var _eval_re: RegEx = null


## "window.NAME&&NAME(ARG)" -> [NAME, parsed ARG (null when empty)], or []
## when the script is something else.
static func parse_eval(js: String) -> Array:
	if _eval_re == null:
		_eval_re = RegEx.new()
		_eval_re.compile(r"(?s)^\s*window\.([A-Za-z0-9_]+)\s*&&\s*\1\((.*)\)\s*;?\s*$")
	var m := _eval_re.search(js)
	if m == null:
		return []
	var raw := m.get_string(2).strip_edges()
	if raw == "":
		return [m.get_string(1), null]
	var json := JSON.new()
	if json.parse(raw) != OK:
		# A JS string literal in single quotes, or an expression: keep raw.
		return [m.get_string(1), raw]
	return [m.get_string(1), json.data]


## A desktop UI token from ExShowScreenMessage (L2CR_...); true = handled.
func on_token(_token: String) -> bool:
	return false


## The text box's result (OK pressed).
func on_text(_field: String, _text: String) -> void:
	pass


## Answer to a {"confirm": ...} question.
func on_confirm(_data: Variant, _yes: bool) -> void:
	pass


## A finger that lands here (window pixels) and drag_begin accepts is a
## POSITIONAL drag: drag_move / drag_end get its window-pixel position
## (main.gd "rw_drag:"). Checked before scroll_area. Empty = none.
func drag_area() -> Rect2:
	return Rect2()


## true = this finger is the window's drag from now on.
func drag_begin(_win: Vector2) -> bool:
	return false


func drag_move(_win: Vector2) -> void:
	pass


func drag_end(_win: Vector2) -> void:
	pass


## drag_area() on screen.
func drag_rect(screen: Vector2) -> Rect2:
	var a := drag_area()
	if a.size == Vector2.ZERO:
		return Rect2()
	var r := rect(screen)
	return Rect2(r.position + a.position * hw.u, a.size * hw.u)


## A screen position in window pixels.
func to_window(screen: Vector2, p: Vector2) -> Vector2:
	return (p - rect(screen).position) / hw.u


## The area that scrolls under a finger drag (window pixels), or empty.
func scroll_area() -> Rect2:
	return Rect2()


func show_window() -> void:
	open = true


func close() -> void:
	open = false
	input = {}


# --------------------------------------------------------------- helpers

## Bypasses go out at least SEND_GAP_MS apart: the server's flood
## protector (FloodProtectorServerBypassInterval, one tick) silently drops a
## second one inside ~100 ms, which an open + refresh pair would hit.
const SEND_GAP_MS := 200
static var _next_send_ms := 0


func send(command: String) -> void:
	if net == null:
		return
	var now := Time.get_ticks_msec()
	var wait := maxi(_next_send_ms - now, 0)
	_next_send_ms = maxi(_next_send_ms, now) + SEND_GAP_MS
	var n := net
	if wait == 0 or world == null:
		print("[rw] %s -> %s" % [key, command])
		n.send_bypass(command)
		return
	world.get_tree().create_timer(wait / 1000.0).timeout.connect(func() -> void:
		print("[rw] %s -> %s" % [key, command])
		n.send_bypass(command))


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var size := Vector2(W, H) * u
	if pos.x < 0.0:
		pos = ((screen - size) * 0.5).floor()
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, size.y), maxf(screen.y - size.y, 0.0))
	return Rect2(pos, size)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func scroll_rect(screen: Vector2) -> Rect2:
	var a := scroll_area()
	if a.size == Vector2.ZERO:
		return Rect2()
	var r := rect(screen)
	return Rect2(r.position + a.position * hw.u, a.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	rect(screen)


## A finger drag in screen pixels.
func scroll_by(dy_screen: float) -> void:
	scroll = clampf(scroll - dy_screen / hw.u, 0.0, maxf(scroll_max, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "rw", "w": key, "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A window-pixel rect on screen.
func at(x: float, y: float, w: float, h: float) -> Rect2:
	return Rect2(_o + Vector2(x, y) * hw.u, Vector2(w, h) * hw.u)


func label(x: float, y: float, text: String, colour := TEXT) -> void:
	hw.label(_o, x, y, text, colour)


func label_c(x: float, y: float, text: String, colour := TEXT) -> void:
	hw.label_c(_o, x, y, text, colour)


func label_r(x: float, y: float, text: String, colour := TEXT) -> void:
	hw.label_r(_o, x, y, text, colour)


## Text width in window pixels.
func text_w(text: String) -> float:
	return hw.font.width(text, hw.font.px(hw.u)) / hw.u


## Words wrapped to `width` window pixels.
func wrap(text: String, width: float) -> PackedStringArray:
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


## Text cut to fit `width` with "..".
func fit(text: String, width: float) -> String:
	if text_w(text) <= width:
		return text
	var t := text
	while t.length() > 1 and text_w(t + "..") > width:
		t = t.left(t.length() - 1)
	return t + ".."


func box(x: float, y: float, w: float, h: float) -> void:
	hw.split9(CT + "GroupBox_DF", at(x, y, w, h), [2, 6, 8], [2, 6, 8])


func header(x: float, y: float, w: float) -> void:
	hw.split9(CT + "ListCTRL_DF_Decoration", at(x, y, w, 19), [2, 30, 32], [2, 17, 19])


func highlight(x: float, y: float, w: float, h: float) -> void:
	hw.split9(CT + "ListCtrl_DF_Highlight", at(x, y, w, h), [2, 6, 8], [2, 6, 8])


func button(x: float, y: float, w: float, h: float, text: String, id: String,
		enabled := true, extra := {}) -> void:
	var r := at(x, y, w, h)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), r, [4, 24, 28], [5, 21, 26])
	label_c(x + w * 0.5, y + (h - 13.0) * 0.5 - 1.0, fit(text, w - 6.0), CAPTION if enabled else OFF)
	if enabled:
		_hit(r, id, extra)


## Retail tabs at (x, y), each `w` wide; tapping one sets `tab`.
func tabs(x: float, y: float, names: Array, w := 60.0) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	for i in names.size():
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		var p := _o + Vector2(x + w * i, y) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(w - 16, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(w - 8, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		label_c(x + w * i + w * 0.5, y + 5, fit(str(names[i]), w - 8.0), TEXT if i == tab else OFF)
		_hit(Rect2(p, Vector2(w, 23) * u), "tab", {"i": i})


## The tab page's background under tabs drawn at y.
func tab_page(x: float, y: float, w: float, h: float) -> void:
	hw.split9(CT + "Tab_DF_bg", at(x, y, w, h), [9, 25, 32], [24, 33, 64])


func item_icon(item_id: int, x: float, y: float, size := 32.0) -> void:
	var t := InventoryWnd.icon(item_id)
	var r := at(x, y, size, size)
	if t != null:
		hw.ci.draw_texture_rect(t, r, false)
	else:
		hw.ci.draw_rect(r, Color(0.2, 0.2, 0.2), true)


func item_name(item_id: int) -> String:
	var info: Array = InventoryWnd.item_info(item_id)
	var n := str(info[0])
	return n if str(info[1]) == "" else "%s %s" % [n, info[1]]


## A texture by "Package/Name" fitted into a window-pixel rect.
func picture(name: String, x: float, y: float, w: float, h: float) -> void:
	var t := UI.tex(name)
	if t != null:
		hw.ci.draw_texture_rect(t, at(x, y, w, h), false)


func checkbox(x: float, y: float, on: bool, text: String, id: String, extra := {}) -> void:
	var cb := UI.tex("L2UI/CheckBox" + ("_checked" if on else ""))
	if cb != null:
		hw.ci.draw_texture_rect_region(cb, at(x, y + 1, 12, 12), Rect2(0, 0, 12, 12))
	else:
		hw.ci.draw_rect(at(x, y + 1, 12, 12), TEXT, false, 1.0)
	label(x + 17, y, text)
	_hit(at(x - 4, y - 5, 22 + text_w(text), 24), id, extra)


## A simple gauge 0..1 (L2UI_CT1 gauge art).
func gauge(x: float, y: float, w: float, h: float, frac: float, colour := Color8(196, 150, 60)) -> void:
	hw.ci.draw_rect(at(x, y, w, h), Color(0, 0, 0, 0.55), true)
	hw.ci.draw_rect(at(x + 1, y + 1, (w - 2) * clampf(frac, 0.0, 1.0), h - 2), colour, true)
	hw.ci.draw_rect(at(x, y, w, h), Color8(90, 80, 60), false, 1.0)


## Ask for text on the phone keyboard; returns the act result that opens it.
func ask_text(field: String, prompt: String, initial := "", max_len := 64) -> Dictionary:
	input = {"field": field, "prompt": prompt, "text": initial, "max": max_len}
	return {"keyboard": true}


func field_text() -> String:
	return str(input.get("text", ""))


func field_max() -> int:
	return int(input.get("max", 64))


func set_field(t: String) -> void:
	if not input.is_empty():
		input["text"] = t


# ------------------------------------------------------------------ taps

func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"swallow":
			return {}
		"close":
			close()
			return {"keyboard": false}
		"tab":
			tab = int(a["i"])
			scroll = 0.0
		"input_type":
			return {"keyboard": true}
		"input_ok":
			var f := str(input.get("field", ""))
			var t := str(input.get("text", "")).strip_edges()
			input = {}
			on_text(f, t)
			return {"keyboard": false}
		"input_cancel":
			input = {}
			return {"keyboard": false}
	return on_act(a)


# ------------------------------------------------------------------ draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var r := rect(screen)
	_o = r.position
	_hit(r, "swallow")
	hw.frame(_o, W, H, title)
	_hit(Rect2(_o + Vector2(W - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	draw_body(_o)
	if not input.is_empty():
		_draw_input(screen)


## Draw only inside window rows [y0, y1): rows scroll by `scroll`.
func visible_row(y: float, y0: float, y1: float, h := ROW_H) -> bool:
	return y >= y0 - 0.5 and y + h <= y1 + 0.5


func _draw_input(screen: Vector2) -> void:
	var u: float = hw.u
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hits.append([Rect2(Vector2.ZERO, screen), {"kind": "rw", "w": key, "id": "swallow"}])
	var s: Vector2 = Vector2(300, 104) * u
	# Near the top: the keyboard covers the lower half.
	var r := Rect2(Vector2((screen.x - s.x) * 0.5, 20.0 * u).floor(), s)
	var keep := _o
	_o = r.position
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	label_c(150, 12, fit(str(input.get("prompt", "")), 284))
	var field := at(16, 34, 268, 22)
	hw.split9(CT + "GroupBox_DF_Text", field, [2, 6, 8], [2, 6, 8])
	var t := str(input.get("text", ""))
	label(22, 38, fit(t, 256) if t != "" else "(tap to type)", TEXT if t != "" else DIM)
	_hit(field, "input_type")
	button(50, 68, 80, 24, "OK", "input_ok")
	button(170, 68, 80, 24, "Cancel", "input_cancel")
	_o = keep
