extends RefCounted
##
## "How many?" - the desktop's DialogBox in its NumberPad style (shop
## quantities, dropping / destroying a stack, trade, warehouse, mail...).
## Drawn on the name-plate canvas like the desktop's:
##
##   left   the question (wrapped), the number box, Confirm / Cancel
##   right  the number pad: 1-9, 0, All, and the tall B/S (backspace) and
##          C (clear) keys - DialogBox.uc HandleNumberClick
##
## The amount starts at what the caller suggests (1 to buy, the whole stack
## to sell or drop); the first key on the pad replaces it, as the desktop's
## box starts empty. A tap on the box still opens the phone's number keyboard
## (main.gd's hidden LineEdit). main.gd opens it with open() and reads `value`
## on Confirm.

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const BODY_W := 250.0
const PAD_W := 136.0
const H := 140.0
const KEY := Vector2(26, 22)
const GAP := 4.0
const MAX_DIGITS := 14           # DialogBox INPUT_NUMBERPAD_MAXLENGTH

var hw = null                    # HudWindows: ci, font, u, frame(), split9(), labels
var active := false
var title := ""
var value := 1
var most := 1
var typing := false
var fresh := true                # the next pad digit replaces the suggestion
var payload := {}                # what Confirm acts on (main.gd)
var head := "Drop"               # the frame's title
var show_all := true             # the All key (not for a price)


func open(what: String, count: int, data: Dictionary, first := -1, head_s := "Drop") -> void:
	active = true
	title = what
	head = head_s
	most = maxi(count, 1)
	value = clampi(first, 1, most) if first > 0 else most
	typing = false
	fresh = true
	payload = data
	show_all = true


func close() -> void:
	active = false
	typing = false
	payload = {}


func width() -> float:
	return BODY_W + PAD_W


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(width(), H) * u
	return Rect2(((screen - s) * 0.5).floor(), s)


## A rectangle in window pixels, on screen.
func _r(screen: Vector2, x: float, y: float, w: float, h: float) -> Rect2:
	return Rect2(rect(screen).position + Vector2(x, y) * hw.u, Vector2(w, h) * hw.u)


func field_rect(screen: Vector2) -> Rect2:
	return _r(screen, 18, 80, BODY_W - 36, 20)


## The pad's keys: [which, label, rect in window px].
func _keys() -> Array:
	var x0 := BODY_W + 4.0
	var y0 := 36.0
	var out := []
	var digits := [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]
	for row in 3:
		for col in 3:
			var d: String = digits[row][col]
			out.append(["d" + d, d, Rect2(x0 + col * (KEY.x + GAP), y0 + row * (KEY.y + GAP), KEY.x, KEY.y)])
	var y3 := y0 + 3 * (KEY.y + GAP)
	out.append(["d0", "0", Rect2(x0, y3, KEY.x, KEY.y)])
	if show_all:
		out.append(["all", "All", Rect2(x0 + KEY.x + GAP, y3, KEY.x * 2 + GAP, KEY.y)])
	var sx := x0 + 3 * (KEY.x + GAP) + 2
	out.append(["bs", "B/S", Rect2(sx, y0, 30, KEY.y * 2 + GAP)])
	out.append(["c", "C", Rect2(sx, y0 + 2 * (KEY.y + GAP), 30, KEY.y * 2 + GAP)])
	return out


func _buttons() -> Array:
	var bx := (BODY_W - 2 * 72 - 8) * 0.5
	return [["ok", "Confirm", Rect2(bx, 108, 72, 22)], ["cancel", "Cancel", Rect2(bx + 80, 108, 72, 22)]]


## [Rect2, action] pairs (main.gd "amt" taps), topmost last.
func hits(screen: Vector2) -> Array:
	var out := [[Rect2(Vector2.ZERO, screen), {"kind": "swallow"}],
		[field_rect(screen), {"kind": "amt", "which": "type"}]]
	for k in _keys() + _buttons():
		var r: Rect2 = k[2]
		out.append([_r(screen, r.position.x, r.position.y, r.size.x, r.size.y), {"kind": "amt", "which": k[0]}])
	return out


func set_text(t: String) -> void:
	value = clampi(int(t) if t.is_valid_int() else 0, 0, most)
	fresh = false


## A pad key (DialogBox.HandleNumberClick): digits append, a leading 0 is
## ignored, anything over the most is cut to the most.
func press(which: String) -> void:
	if which.begins_with("d"):
		var d := which.substr(1)
		var s := "" if fresh or value == 0 else str(value)
		fresh = false
		if s == "" and d == "0":
			value = 0
			return
		if (s + d).length() > MAX_DIGITS:
			return
		var n := int(s + d)
		value = mini(n, most) if n >= 0 else most
		return
	match which:
		"all":
			value = most
			fresh = false
		"bs":
			var s := "" if fresh else str(value)
			fresh = false
			value = int(s.left(s.length() - 1)) if s.length() > 1 else 0
		"c":
			value = 0
			fresh = false


## The question in lines that fit the body (the desktop wraps it too).
func _lines(px: int) -> Array:
	var room: float = (BODY_W - 36.0) * hw.u
	var out := []
	var line := ""
	for w in title.split(" ", false):
		var t := w if line == "" else line + " " + w
		if line != "" and hw.font.width(t, px) > room:
			out.append(line)
			line = w
		else:
			line = t
	if line != "":
		out.append(line)
	return out.slice(0, 3)


func draw(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	var o := rect(screen).position
	hw.frame(o, width(), H, head)
	var fs: int = hw.font.px(u)
	# The pad sits in its own sunken box, as on the desktop.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(BODY_W - 2, 30) * u, Vector2(PAD_W - 6, H - 38) * u), [2, 6, 8], [2, 6, 8])
	# The question, centred over the box.
	var lines := _lines(fs)
	var line_h := 14.0
	var top := 36.0 + (42.0 - lines.size() * line_h) * 0.5
	for i in lines.size():
		hw.label_c(o, (BODY_W - 4) * 0.5, top + i * line_h, str(lines[i]), Color8(220, 220, 220))
	# The number box (empty when 0, like the desktop's cleared box).
	var line := maxf(1.0, roundf(u))
	var f := field_rect(screen)
	ci.draw_rect(f, Color(0, 0, 0, 0.85))
	ci.draw_rect(f, Color8(176, 146, 92) if typing else Color8(96, 90, 80), false, line)
	if value > 0 or not fresh:
		var txt := _commas(value) if value > 0 else ""
		hw.font.text_centred(ci, txt, Vector2(f.get_center().x, f.get_center().y + fs * 0.35).floor(), fs,
			Color(0.8, 0.8, 0.8) if fresh else Color.WHITE)
	for k in _keys() + _buttons():
		var r: Rect2 = k[2]
		_key(o, Rect2(o + r.position * u, r.size * u), str(k[1]), str(k[0]))


## One key or button: Button_DF, drawn down for a moment after a tap.
func _key(o: Vector2, r: Rect2, text: String, which: String) -> void:
	var down: bool = hw.pressed == "amt:" + which and Time.get_ticks_msec() < hw.pressed_until
	hw.split9(CT + ("Button_DF_Down" if down else "Button_DF"), r, [4, 24, 28], [5, 21, 26])
	var fs: int = hw.font.px(hw.u)
	hw.font.text_centred(hw.ci, text, Vector2(r.get_center().x, r.get_center().y + fs * 0.35).floor(), fs,
		UI.GOLD if down else Color8(230, 220, 200))


static func _commas(n: int) -> String:
	var s := str(n)
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return s + out
