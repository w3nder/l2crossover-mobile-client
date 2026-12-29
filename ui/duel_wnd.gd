extends RefCounted
##
## The duel opponents' window (the desktop's DuelManager). Spec:
## mobile_client/docs_duel_spec.md.
##
## One 165 x 50 row per opponent (rows 46 apart, overlapping by 4): the
## SizeControl backing, the class icon, the name centred, CP / HP / MP
## gauges (L2UI_CT1 Gauge_DF_*), no numbers. Filled from ExDuelUpdateUserInfo
## (FE:50, sent to the opposing side on every CP / HP change), shown from the
## first one, cleared on ExDuelEnd. A tap targets that opponent. On the phone
## it sits at the right edge under the party window.
##
## The desktop drops the updates that come before ExDuelReady (party duels
## send them first, so its window starts empty); here every update is kept.

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const W := 165.0
const ROW := 50.0
const PITCH := 46.0

var hw = null
var extra: Array = []            # the Olympiad's fighters, shown instead of rows (same keys)
var rows: Array = []             # [{oid, name, class_id, level, hp, max_hp, mp, max_mp, cp, max_cp}]
var active := false              # between Ready and End
var top := 0.0                   # where the rows start (screen px)
var target_id := 0
var _hits: Array = []


func on_info(d: Dictionary) -> void:
	for i in rows.size():
		if int(rows[i]["oid"]) == int(d["oid"]):
			rows[i] = d
			return
	rows.append(d)


func clear() -> void:
	rows = []
	active = false


func shown() -> Array:
	return rows if extra.is_empty() else extra


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var h := ROW + PITCH * maxf(shown().size() - 1, 0)
	return Rect2(Vector2(screen.x - (W + 10.0) * u, top), Vector2(W, h) * u)


func hits(_screen: Vector2) -> Array:
	return _hits


func draw(screen: Vector2) -> void:
	_hits = []
	var rows := shown()
	if rows.is_empty():
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var fs: int = hw.font.px(u)
	for i in rows.size():
		var d: Dictionary = rows[i]
		var o := r.position + Vector2(0, i * PITCH) * u
		var rr := Rect2(o, Vector2(W, ROW) * u)
		hw.split9(CT + "Windows_DF_Small_Vertical_SizeControl_Bg", rr, [4, 28, 32], [4, 12, 16])
		if int(d["oid"]) == target_id:
			ci.draw_rect(rr.grow(-1.0 * u), Color8(255, 220, 140, 150), false, maxf(1.0, roundf(u)))
		var ic := UI.class_icon(int(d.get("class_id", 0)))
		if ic != null:
			ci.draw_texture_rect(ic, Rect2(o + Vector2(5, 7) * u, Vector2(13, 13) * u), false)
		hw.font.text_centred(ci, str(d["name"]), (o + Vector2(16 + 139 * 0.5, 6 + 10) * u).floor(), fs,
			Color8(255, 120, 120), Color(0, 0, 0, 0.5))
		for b in [["CP", 23.0, "cp", "max_cp"], ["HP", 30.0, "hp", "max_hp"], ["MP", 37.0, "mp", "max_mp"]]:
			var at := Rect2(o + Vector2(4, float(b[1])) * u, Vector2(155, 7) * u)
			var k := str(b[0])
			_bar3(at, CT + "Gauge_DF_%s_bg_Left" % k, CT + "Gauge_DF_%s_bg_Center" % k, CT + "Gauge_DF_%s_bg_Right" % k, 1.0)
			var top_v := float(d.get(str(b[3]), 0))
			_bar3(at, CT + "Gauge_DF_%s_Left" % k, CT + "Gauge_DF_%s_Center" % k, CT + "Gauge_DF_%s_Right" % k,
				float(d.get(str(b[2]), 0)) / top_v if top_v > 0.0 else 0.0)
		_hits.append([rr, {"kind": "duel", "oid": int(d["oid"])}])


## A gauge layer: 4-column caps, the middle stretched, rows 1:1 from the top.
func _bar3(at: Rect2, l: String, c: String, r: String, frac: float) -> void:
	var u: float = hw.u
	var w := at.size.x / u * clampf(frac, 0.0, 1.0)
	if w <= 0.0:
		return
	var rows_px := at.size.y / u
	var lw := minf(4.0, w * 0.5)
	var ci: CanvasItem = hw.ci
	var tl := UI.tex(l)
	var tc := UI.tex(c)
	var tr := UI.tex(r)
	if tl != null:
		ci.draw_texture_rect_region(tl, Rect2(at.position, Vector2(lw, rows_px) * u), Rect2(0, 0, lw, rows_px))
	if tc != null and w > lw * 2.0:
		ci.draw_texture_rect_region(tc, Rect2(at.position + Vector2(lw, 0) * u, Vector2(w - lw * 2.0, rows_px) * u),
			Rect2(0, 0, tc.get_width(), rows_px))
	if tr != null:
		ci.draw_texture_rect_region(tr, Rect2(at.position + Vector2(w - lw, 0) * u, Vector2(lw, rows_px) * u),
			Rect2(tr.get_width() - lw, 0, lw, rows_px))
