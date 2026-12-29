extends RefCounted
## The zone indicator (ExSetCompassZoneCode FE:33; the live skin's
## RadarMapWnd texZoneIcon + txtBoxMove). Spec: docs_sound_zone_tutorial_spec.md B.
## A 23x23 zone icon in the top-right corner; on every new code the zone's
## name fades in under it over the tex_zone_name plate (0.8 s in, 3 s, 0.8 s
## out). Tapping the icon shows the name again (the desktop's hover tooltip).

const UI := preload("res://ui/l2ui.gd")

## code -> [sysstring id, fallback name, colour, icon]
const ZONES := {
	8: [1288, "Altered Zone", Color8(242, 11, 11), "tex_red_zone"],
	9: [1287, "Altered Zone", Color8(255, 11, 11), "tex_red_zone"],
	11: [1286, "Siege War Zone", Color8(255, 147, 28), "tex_orange_zone"],
	12: [1285, "Peaceful Zone", Color8(18, 128, 255), "tex_blue_zone"],
	13: [1289, "Seven Signs Zone", Color8(220, 220, 220), "tex_grey_zone"],
	14: [1290, "PvP Zone", Color8(63, 249, 0), "tex_green_zone"],
	15: [1284, "General Field", Color8(220, 220, 220), "tex_grey_zone"],
}
const FADE := 0.8
const HOLD := 3.0

var hw = null            # hud_windows.gd
var strings := {}        # chat_text.json "str"
var code := 0
var _shown_at := -100.0
var _hits: Array = []


func set_code(c: int) -> void:
	code = c
	_shown_at = Time.get_ticks_msec() / 1000.0


func clear() -> void:
	code = 0


func zone_name() -> String:
	var z: Array = ZONES.get(code, [])
	if z.is_empty():
		return ""
	return str(strings.get(str(z[0]), z[1]))


## top: the highest free y on the right edge (below a party window there).
func icon_rect(screen: Vector2, top: float) -> Rect2:
	var u: float = hw.u
	return Rect2(Vector2(screen.x - (6.0 + 23.0) * u, top + 5.0 * u), Vector2(23, 23) * u)


func draw(screen: Vector2, top := 0.0) -> void:
	_hits = []
	if not ZONES.has(code):
		return
	var u: float = hw.u
	var z: Array = ZONES[code]
	var r := icon_rect(screen, top)
	var t := UI.tex("MonIcaEssence/" + str(z[3]))
	if t != null:
		hw.ci.draw_texture_rect(t, r, false)
	_hits.append([r.grow(8.0 * u), {"kind": "zone"}])
	var age := Time.get_ticks_msec() / 1000.0 - _shown_at
	if age > FADE * 2.0 + HOLD:
		return
	var a := 1.0
	if age < FADE:
		a = age / FADE
	elif age > FADE + HOLD:
		a = 1.0 - (age - FADE - HOLD) / FADE
	a = clampf(a, 0.0, 1.0)
	# The name right-aligned under the icon, over the soft black plate.
	var pr := Rect2(Vector2(screen.x - (6.0 + 160.0) * u, r.end.y + 4.0 * u), Vector2(160, 26) * u)
	var plate := UI.tex("MonIcaEssence/tex_zone_name")
	if plate != null:
		hw.ci.draw_texture_rect_region(plate, pr, Rect2(2, 3, 124, 26), Color(1, 1, 1, a * 150.0 / 255.0))
	var col: Color = z[2]
	col.a = a
	hw.font.text_centred(hw.ci, zone_name(), (pr.position + Vector2(pr.size.x * 0.5, 17.0 * u)).floor(),
		hw.font.px(u), col, Color(0, 0, 0, 0.5 * a))


func hits() -> Array:
	return _hits


## A tap on the icon: the name again.
func act(_a: Dictionary) -> void:
	_shown_at = Time.get_ticks_msec() / 1000.0
