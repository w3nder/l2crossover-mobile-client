extends RefCounted
##
## The Ctrl and Shift buttons (a phone has no keys): each is a toggle, lit
## while on. Ctrl: attacks, skills, items and actions are forced (the
## server's ctrl flag, AttackRequest). Shift: skills are used from where we
## stand, a tap on someone only selects. The bar stands above the shortcut
## bar's left end, is dragged by its grip and folds to a "+" (folding
## switches both off, so a hidden Ctrl attacks nobody by accident).
## State in settings.cfg [ui] mod_folded / mod_offset; the toggles are not
## kept.

const UI := preload("res://ui/l2ui.gd")
const GRIP := 12.0
const FOLD := 18.0
const BTN := Vector2(44, 34)
const GAP := 3.0
const H := 40.0
const NAMES := ["Ctrl", "Shift"]

var hw = null                     # HudWindows: ci, font, u
var on := [false, false]
var folded := false
var hidden := false              # Options > Game: not shown at all (both toggles off)
var offset := Vector2.ZERO        # moved by its grip (screen px)


func ctrl() -> bool:
	return on[0]


func shift() -> bool:
	return on[1]


func clear() -> void:
	on = [false, false]


func _size() -> Vector2:
	var w := GRIP + FOLD + 4.0
	if not folded:
		w += (BTN.x + GAP) * NAMES.size()
	return Vector2(w, H) * hw.u


## `corner`: where its lower left (`left`: lower right) corner goes.
func rect(screen: Vector2, corner: Vector2, left: bool) -> Rect2:
	var s := _size()
	var p := corner - Vector2(s.x if left else 0.0, s.y) + offset
	return Rect2(Vector2(clampf(p.x, 0.0, maxf(screen.x - s.x, 0.0)),
		clampf(p.y, 0.0, maxf(screen.y - s.y, 0.0))).floor(), s)


## By a drag, keeping it on the screen.
func move_by(screen: Vector2, corner: Vector2, left: bool, d: Vector2) -> void:
	var was := rect(screen, corner, left).position
	var keep := offset
	offset += d
	# What the screen's edge took off does not pile up.
	var now := rect(screen, corner, left).position
	offset = keep + (now - was)


func grip_rect(r: Rect2) -> Rect2:
	return Rect2(r.position, Vector2(GRIP * hw.u, r.size.y))


func fold_rect(r: Rect2) -> Rect2:
	return Rect2(r.position + Vector2(GRIP * hw.u, 0.0), Vector2((FOLD + 4.0) * hw.u, r.size.y))


func button_rect(r: Rect2, i: int) -> Rect2:
	var u: float = hw.u
	return Rect2(r.position + Vector2(GRIP + FOLD + 4.0 + (BTN.x + GAP) * i, (H - BTN.y) * 0.5) * u, BTN * u)


func hits(r: Rect2) -> Array:
	var out := [[r, {"kind": "swallow"}], [fold_rect(r), {"kind": "mod", "id": "fold"}]]
	if not folded:
		for i in NAMES.size():
			out.append([button_rect(r, i).grow(2.0 * hw.u), {"kind": "mod", "id": str(i)}])
	return out


func tap(id: String) -> void:
	if id == "fold":
		folded = not folded
		clear()
	else:
		on[int(id)] = not on[int(id)]


func draw(r: Rect2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var line := maxf(1.0, roundf(u))
	ci.draw_rect(r, Color(0.02, 0.02, 0.03, 0.55))
	ci.draw_rect(r, Color8(110, 95, 70, 200), false, line)
	# The grip, as the shortcut bar's.
	var g := grip_rect(r)
	ci.draw_rect(g, Color(0.12, 0.1, 0.07, 0.9))
	ci.draw_rect(g, Color8(150, 125, 85, 220), false, line)
	for n in 3:
		ci.draw_rect(Rect2(g.get_center().x + (n - 1) * 3.0 * u, g.position.y + 10.0 * u, line, g.size.y - 20.0 * u),
			Color8(190, 160, 105))
	var t := UI.tex("L2UI_CH3/QuestWndPlusBtn" if folded else "L2UI_CH3/QuestWndMinusBtn")
	if t != null:
		ci.draw_texture_rect(t, Rect2((fold_rect(r).get_center() - Vector2(8, 8) * u).floor(), Vector2(16, 16) * u), false)
	if folded:
		return
	for i in NAMES.size():
		var b := button_rect(r, i)
		ci.draw_rect(b, Color8(120, 82, 24, 247) if on[i] else Color8(26, 23, 20, 230))
		ci.draw_rect(b, Color8(255, 217, 138) if on[i] else Color8(110, 95, 70), false, line)
		hw.font.text_centred(ci, NAMES[i], (b.get_center() + Vector2(0, 4.0 * u)).floor(), hw.font.px(u),
			Color8(255, 243, 207) if on[i] else Color8(203, 191, 159))
