extends RefCounted
##
## Desktop windows of the game HUD, drawn onto the name-plate canvas
## (nameplates.gd owns this and calls draw_* from its _draw):
##
##   MenuWnd          the round buttons at the bottom right (Action, Clan,
##                    Quest, Map, Character, Inventory, Skills, System menu)
##   DetailStatusWnd  the Status window the Character button opens (the
##                    original H5 one, not the Ultralight window the
##                    modified desktop client has)
##
## Both laid out from the live client's interface.xdat, in its pixels times
## a whole multiple `u`, with the client's own textures (L2UI_CT1). Labels
## are the English system strings the xdat points at (sysstring ids noted).

const UI := preload("res://ui/l2ui.gd")
const LobbyUI := preload("res://lobby_ui.gd")
const CT := "L2UI_CT1/"

var ci: CanvasItem = null        # the canvas drawn on
var font: RefCounted = null      # l2font SmallFont-e
var u := 1.0

# ------------------------------------------------------------------ menu

const MENU_W := 328.0
const MENU_H := 46.0
## [name, texture, x of its right edge from the window's right, size, top]
const MENU := [
	["action", "Action", 289.0, 40.0, 7.0],
	["clan", "Clan", 250.0, 40.0, 7.0],
	["quest", "Quest", 211.0, 40.0, 7.0],
	["map", "Map", 172.0, 40.0, 7.0],
	["character", "Character", 133.0, 40.0, 7.0],
	["inventory", "Inventory", 94.0, 40.0, 7.0],
	["skill", "Skill", 55.0, 40.0, 7.0],
	["system", "SystemMenu", 10.0, 46.0, 0.0],
]
var pressed := ""                # the button drawn down (a tap's feedback)
var pressed_until := 0


## MenuWnd sits at the bottom right, 32 above the bottom edge.
func menu_rect(screen: Vector2) -> Rect2:
	return Rect2(screen.x - MENU_W * u, screen.y - (32.0 + MENU_H) * u, MENU_W * u, MENU_H * u)


## [Rect2, name] per button, screen space.
func menu_buttons(screen: Vector2) -> Array:
	var r := menu_rect(screen)
	var out := []
	for b in MENU:
		var s: float = b[3]
		var x: float = MENU_W - float(b[2]) - s
		out.append([Rect2(r.position + Vector2(x, b[4]) * u, Vector2(s, s) * u), b[0]])
	# The community board, above the Action button (as the browser client).
	out.append([Rect2(r.position + Vector2(MENU_W - 289.0 - 38.0, -36.0) * u, Vector2(36, 36) * u), "board"])
	return out


func draw_menu(screen: Vector2) -> void:
	var down := pressed if Time.get_ticks_msec() < pressed_until else ""
	var i := 0
	for pair in menu_buttons(screen):
		if pair[1] == "board":
			var br: Rect2 = pair[0]
			var c := br.get_center()
			ci.draw_circle(c, br.size.x * 0.5, Color8(138, 116, 72) if pair[1] != down else Color8(224, 191, 114))
			ci.draw_circle(c, br.size.x * 0.5 - 2.0 * u, Color8(20, 18, 13, 230) if pair[1] != down else Color8(58, 45, 20))
			var bt := UI.tex("MonIcaEssence/SystemMenuIconBBS")
			if bt != null:
				ci.draw_texture_rect(bt, Rect2(c - Vector2(11, 11) * u, Vector2(22, 22) * u), false)
			continue
		var b: Array = MENU[i]
		i += 1
		var name := "Icon_DF_MenuWnd_" + str(b[1]) + ("_Down" if pair[1] == down else "")
		var t := UI.tex(CT + name)
		if t != null:
			var s: float = b[3]
			ci.draw_texture_rect_region(t, pair[0], Rect2(0, 0, s, s))


func press(name: String) -> void:
	pressed = name
	pressed_until = Time.get_ticks_msec() + 160

# ---------------------------------------------------------- Status window

const DS_W := 292.0
const DS_H := 516.0
var status_open := false
var status_pos := Vector2(-1, -1)    # screen position; -1: not placed yet
var left_of := 277.0                 # where the HP / MP window ends (window px)

const GREY := Color8(170, 170, 170)       # 0xaaaaaa: row labels
const VALUE := Color8(175, 152, 120)      # 0xaf9878: values
const HEAD := Color8(220, 220, 220)       # 0xdcdcdc: section heads, name


func status_rect(screen: Vector2) -> Rect2:
	if status_pos.x < 0.0:
		# First open: just right of the status (HP / MP) window, centred
		# down the screen - clear of it and of the character in the middle.
		status_pos = Vector2(floorf(left_of * u),
			floorf(maxf((screen.y - DS_H * u) * 0.5, 0.0)))
	return Rect2(status_pos, Vector2(DS_W, DS_H) * u)


func status_close_rect(screen: Vector2) -> Rect2:
	var r := status_rect(screen)
	return Rect2(r.end.x - 34.0 * u, r.position.y, 34.0 * u, 30.0 * u)


## The title bar, for dragging the window about.
func status_title_rect(screen: Vector2) -> Rect2:
	var r := status_rect(screen)
	return Rect2(r.position, Vector2(DS_W - 34.0, 30.0) * u)


func draw_status(screen: Vector2, me: Dictionary) -> void:
	var o := status_rect(screen).position
	frame(o, DS_W, DS_H, "Status")
	for b in [[5, 35, 281, 121], [5, 176, 281, 89], [5, 285, 281, 41], [5, 346, 281, 41],
			[5, 407, 281, 25], [5, 452, 281, 56]]:
		split9(CT + "GroupBox_DF", Rect2(o + Vector2(b[0], b[1]) * u, Vector2(b[2], b[3]) * u),
			[2, 6, 8], [2, 6, 8])
	for d in [[148, 182, 78], [98, 290, 30], [191, 290, 30], [148, 351, 30], [148, 411, 17],
			[148, 457, 47]]:
		split9(CT + "Divider_DF", Rect2(o + Vector2(d[0], d[1]) * u, Vector2(2, d[2]) * u),
			[0, 2, 2], [4, 12, 16])

	# Name (karma reddens it), clan, rank, level and class.
	var karma := int(me.get("karma", 0))
	var crim := mini(karma, 255)
	if crim > 0:
		crim = clampi(crim, 100 + crim / 16, 255)
	label(o, 11, 41, str(me.get("name", "")), Color8(255, 255 - crim, 255 - crim))
	label(o, 11, 60, "Clan", GREY)                                   # 430
	label(o, 66, 60, "No Clan" if int(me.get("clan_id", 0)) <= 0 else str(me.get("clan_name", "")),
		HEAD if int(me.get("clan_id", 0)) <= 0 else Color8(176, 155, 121))
	label(o, 11, 76, "Status", GREY)                                 # 1432
	label(o, 12, 92, "Lv", GREY)                                     # 88
	label(o, 34, 92, "%d %s" % [int(me.get("level", 1)),
		LobbyUI.class_label({"class_id": int(me.get("class_id", me.get("base_class", 0)))})], VALUE)
	if bool(me.get("hero", false)) or bool(me.get("noble", false)):
		var ht := UI.tex("L2UI_CH3/myinfo_" + ("heroicon" if me.get("hero", false) else "nobleicon"))
		if ht != null:
			ci.draw_texture_rect(ht, Rect2(o + Vector2(231, 40) * u, Vector2(13, 15) * u), false)

	# Gauges: HP / MP / EXP on the left, CP / weight / SP on the right.
	label(o, 12, 108, "HP", HEAD)                                    # 90
	label(o, 12, 122, "MP", HEAD)                                    # 91
	label(o, 12, 136, "Exp", HEAD)                                   # 89
	label(o, 156, 108, "CP", HEAD)                                   # 1653
	label(o, 156, 136, "SP", HEAD)                                   # 92
	gauge(o, Rect2(40, 109, 103, 12), "HP", me.get("hp", 0), me.get("max_hp", 0))
	gauge(o, Rect2(40, 123, 103, 12), "MP", me.get("mp", 0), me.get("max_mp", 0))
	gauge(o, Rect2(177, 109, 103, 12), "CP", me.get("cp", 0), me.get("max_cp", 0))
	var exp_pct := clampf(float(me.get("exp_pct", 0.0)), 0.0, 1.0)
	gauge_pct(o, Rect2(49, 137, 94, 12), "EXP", exp_pct)
	var vit := UI.tex(CT + "Icon_df_LifeForce_0%d" % vitality_icon(int(me.get("vitality", 0))))
	if vit != null:
		ci.draw_texture_rect_region(vit, Rect2(o + Vector2(40, 137) * u, Vector2(9, 12) * u),
			Rect2(0, 0, 9, 12))
	var wt := UI.tex(CT + "Icon_DF_Common_Weight")
	if wt != null:
		ci.draw_texture_rect_region(wt, Rect2(o + Vector2(156, 123) * u, Vector2(16, 13) * u),
			Rect2(1, 0, 16, 13))
	var load := float(me.get("load", 0))
	var top := float(me.get("max_load", 0))
	gauge_pct(o, Rect2(177, 123, 103, 12), "Weight", load / top if top > 0.0 else 0.0)
	split9(CT + "Misc_DF_SP_Back", Rect2(o + Vector2(177, 137) * u, Vector2(103, 13) * u),
		[4, 12, 16], [13, 13, 13])
	label_c(o, 190 + 93 * 0.5, 137, str(int(me.get("sp", 0))), VALUE)

	# Combat.
	label(o, 17, 161, "Combat", HEAD)                                # 93
	var speed := float(me.get("run_speed" if me.get("running", true) else "walk_speed", 0)) \
		* float(me.get("move_mul", 1.0))
	var rows := [
		["P. Atk.", "patk", "M. Atk.", "matk"], ["P. Def.", "pdef", "M. Def.", "mdef"],
		["Accuracy", "accuracy", "Evasion", "evasion"], ["Crit. Rate", "crit", "Speed", ""],
		["Atk. Spd.", "patk_spd", "Casting Spd.", "cast_spd"]]
	for i in rows.size():
		var y := 182 + 16 * i
		var r: Array = rows[i]
		label(o, 11, y, r[0], GREY)
		label_r(o, 94 + 48, y, stat_text(me, r[1]), VALUE)
		label(o, 156, y, r[2], GREY)
		label_r(o, 233 + 46, y, str(int(speed)) if r[3] == "" else stat_text(me, r[3]), VALUE)

	# Stats.
	label(o, 17, 270, "Stats", HEAD)                                 # 103
	var stats := [["STR", "str", 11, 58, 291], ["DEX", "dex", 105, 151, 291], ["CON", "con", 198, 244, 291],
		["INT", "int", 11, 58, 307], ["WIT", "wit", 105, 151, 307], ["MEN", "men", 198, 244, 307]]
	for s in stats:
		label(o, s[2], s[4], s[0], GREY)
		# The dyes' share (HennaInfo; the value already includes it): "31(+2)".
		var hs := int(me.get("henna_stats", {}).get(s[1], 0))
		var shown := str(int(me.get(s[1], 0))) + (("(+%d)" % hs) if hs > 0 else (("(%d)" % hs) if hs < 0 else ""))
		label_r(o, float(s[3]) + 35, s[4], shown, VALUE)

	# Social.
	label(o, 17, 331, "Social", HEAD)                                # 100
	label(o, 11, 352, "Karma", GREY)                                 # 101
	label_r(o, 94 + 48, 352, ("%d+" % karma) if karma >= 999999 else str(karma), VALUE)
	label(o, 156, 352, "Fame", GREY)                                 # 102
	label_r(o, 233 + 46, 352, str(int(me.get("fame", 0))), VALUE)
	label(o, 11, 368, "PVP/PK", GREY)                                # 709
	label_r(o, 94 + 48, 368, "%d / %d" % [int(me.get("pvp", 0)), int(me.get("pk", 0))], VALUE)
	label(o, 156, 368, "Recommend", GREY)                            # 710
	label_r(o, 233 + 46, 368, "%d / %d" % [int(me.get("recom_have", 0)), int(me.get("recom_left", 0))], VALUE)

	# Elements.
	label(o, 17, 392, "Atk Attribute Value", HEAD)                   # 1629
	label(o, 11, 413, "Atk Attribute", GREY)                         # 1620
	label_r(o, 97 + 48, 413, attr_name(int(me.get("atk_attr", -2))), VALUE)
	label(o, 156, 413, "Atk Attribute Value", GREY)                  # 1629
	label_r(o, 233 + 46, 413, str(int(me.get("atk_attr_value", 0))), VALUE)
	label(o, 17, 437, "Def Attribute Value", HEAD)                   # 2243
	var defs := [["Fire", "def_fire", 11, 94 + 48, 458], ["Water", "def_water", 156, 233 + 46, 458],
		["Wind", "def_wind", 11, 94 + 48, 474], ["Earth", "def_earth", 156, 233 + 46, 474],
		["Holy", "def_holy", 11, 94 + 48, 490], ["Dark", "def_dark", 156, 233 + 46, 490]]
	for d in defs:
		label(o, d[2], d[4], d[0], GREY)
		label_r(o, d[3], d[4], str(int(me.get(d[1], 0))), VALUE)


## StatusWnd / DetailStatusWnd.UpdateVp: the vitality level (0-4) by points
## (the server's PlayerStat.VITALITY_LEVELS: 240, 2000, 13000, 17000, 20000).
## A combat stat as the desktop's DetailStatusWnd prints it: the true
## int64 value from the server's 6064 side channel (UserInfo clamps P. Atk,
## M. Atk, P. Def and M. Def to int32) in FormatBigStat form.
static func stat_text(me: Dictionary, key: String) -> String:
	var t: Dictionary = me.get("true_stats", {})
	return UI.big(int(t[key]) if t.has(key) else int(me.get(key, 0)))


static func vitality_level(points: int) -> int:
	if points > 20000: return 0
	if points >= 17000: return 4
	if points >= 13000: return 3
	if points >= 2000: return 2
	if points >= 240: return 1
	return 0


## The level's icon (Icon_df_LifeForce_01..05).
static func vitality_icon(points: int) -> int:
	return vitality_level(points) + 1


## UpdateVp's detail bar: [points into this level, the level's span].
static func vitality_progress(points: int) -> Array:
	var lv := vitality_level(points)
	var floor_at: int = [0, 240, 2000, 13000, 17000][lv]
	var span: int = [240, 1760, 11000, 4000, 3000][lv]
	if points > 20000:
		return [0, 1]
	return [clampi(points - floor_at, 0, span), span]


## The retail tooltip: system messages 2329 + 2330 ("Vitality Level 2 :
## Experience points boosted by 200%.").
static func vitality_text(points: int, sys: Dictionary) -> String:
	var lv := vitality_level(points)
	var bonus: String = ["0", "150%", "200%", "250%", "300%"][lv]
	var a = sys.get("2329", ["Vitality Level $s1 $s2"])
	var b = sys.get("2330", [": Experience points boosted by $s1."])
	var first := str(a[0] if a is Array else a)
	var second := str(b[0] if b is Array else b).replace("$s1", bonus)
	return first.replace("$s1", str(lv)).replace("$s2", second)


## Attack element: GetSystemString 27 (none) / 1630-1635.
static func attr_name(kind: int) -> String:
	match kind:
		0: return "Fire"
		1: return "Water"
		2: return "Wind"
		3: return "Earth"
		4: return "Holy"
		5: return "Dark"
	return "None"

# -------------------------------------------------------------- pieces

## A framed window: Windows_DF_Large_Bg nine-slice over the whole of it, the
## title bar (Frame_DF_Hor_Large Left / Tile / Center / Right, its rows
## 8..38) across the top, the title centred and the close button.
func frame(o: Vector2, w: float, h: float, title: String, bg := CT + "Windows_DF_Large_Bg") -> void:
	split9(bg, Rect2(o, Vector2(w, h) * u), [32, 96, 128], [27, 98, 128])
	var l := UI.tex(CT + "Frame_DF_Hor_Large_Left")
	var c := UI.tex(CT + "Frame_DF_Hor_Large_Center")
	var r := UI.tex(CT + "Frame_DF_Hor_Large_Right")
	var t := UI.tex(CT + "Frame_DF_Hor_Large_Tile")
	var rows := Rect2(0, 8, 0, 30)
	if t != null:
		ci.draw_texture_rect_region(t, Rect2(o + Vector2(32, 0) * u, Vector2(w - 64, 30) * u),
			Rect2(0, 8, 4, 30))
	if c != null:
		ci.draw_texture_rect_region(c, Rect2(o + Vector2((w - 128) * 0.5, 0) * u, Vector2(128, 30) * u),
			Rect2(0, 8, 128, 30))
	if l != null:
		ci.draw_texture_rect_region(l, Rect2(o, Vector2(32, 30) * u), Rect2(0, 8, 32, 30))
	if r != null:
		ci.draw_texture_rect_region(r, Rect2(o + Vector2(w - 32, 0) * u, Vector2(32, 30) * u),
			Rect2(0, 8, 32, 30))
	label_c(o, w * 0.5, 9, title, HEAD)
	var x := UI.tex(CT + "frames_df_btn_close")
	if x != null:
		ci.draw_texture_rect(x, Rect2(o + Vector2(w - 24, 7) * u, Vector2(16, 16) * u), false)


## A nine-slice texture over `at` (screen): [x1, x2, x3] and [y1, y2, y3]
## as the package's Split9 fields - before 1 fixed, 1..2 stretched, 2..3
## fixed.
func split9(name: String, at: Rect2, xs: Array, ys: Array) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var sx := [0.0, float(xs[0]), float(xs[1]), float(xs[2])]
	var sy := [0.0, float(ys[0]), float(ys[1]), float(ys[2])]
	var dx := [0.0, sx[1] * u, at.size.x - (sx[3] - sx[2]) * u, at.size.x]
	var dy := [0.0, sy[1] * u, at.size.y - (sy[3] - sy[2]) * u, at.size.y]
	for j in 3:
		for i in 3:
			var sw: float = sx[i + 1] - sx[i]
			var sh: float = sy[j + 1] - sy[j]
			var dw: float = dx[i + 1] - dx[i]
			var dh: float = dy[j + 1] - dy[j]
			if sw <= 0.0 or sh <= 0.0 or dw <= 0.0 or dh <= 0.0:
				continue
			ci.draw_texture_rect_region(t, Rect2(at.position + Vector2(dx[i], dy[j]), Vector2(dw, dh)),
				Rect2(sx[i], sy[j], sw, sh))


## A large gauge (Gauge_DF_Large_<kind>): background, the fill over its
## share, "cur/max" in the digit strip - right-aligned and cut at the left
## when it does not fit, as the desktop does ("070025/270025").
func gauge(o: Vector2, bar: Rect2, kind: String, cur_v, max_v) -> void:
	var cur := float(cur_v)
	var top := float(max_v)
	_gauge_bars(o, bar, kind, cur / top if top > 0.0 else 0.0)
	_numbers(o, bar, "%d/%d" % [int(cur), int(top)])


func gauge_pct(o: Vector2, bar: Rect2, kind: String, frac: float) -> void:
	_gauge_bars(o, bar, kind, frac)
	_numbers(o, bar, "%.2f%%" % (clampf(frac, 0.0, 1.0) * 100.0))


func _gauge_bars(o: Vector2, bar: Rect2, kind: String, frac: float) -> void:
	var suffix := "1" if kind == "Weight" else ""
	for layer in [["_bg_", 1.0], ["_", clampf(frac, 0.0, 1.0)]]:
		var w: float = bar.size.x * float(layer[1])
		if w <= 0.0:
			continue
		var base := CT + "Gauge_DF_Large_" + kind + str(layer[0])
		var l := UI.tex(base + "Left" + suffix)
		var c := UI.tex(base + "Center" + suffix)
		var r := UI.tex(base + "Right" + suffix)
		var p := o + bar.position * u
		var h := bar.size.y
		var cap := minf(4.0, w * 0.5)
		if l != null:
			ci.draw_texture_rect_region(l, Rect2(p, Vector2(cap, h) * u), Rect2(0, 0, cap, h))
		if c != null and w > cap * 2.0:
			ci.draw_texture_rect_region(c, Rect2(p + Vector2(cap, 0) * u, Vector2(w - cap * 2.0, h) * u),
				Rect2(0, 0, 4, h))
		if r != null:
			ci.draw_texture_rect_region(r, Rect2(p + Vector2(w - cap, 0) * u, Vector2(cap, h) * u),
				Rect2(4 - cap, 0, cap, h))


const DIGITS := "0123456789HMP/%,C:Exp"

func _numbers(o: Vector2, bar: Rect2, text: String) -> void:
	var t := UI.tex(CT + "MISC_DF_StatusNumber")
	if t == null:
		return
	var tw := text.length() * 8.0
	var x0 := bar.position.x + (bar.size.x - tw) * 0.5 if tw <= bar.size.x else bar.end.x - tw
	var y := bar.position.y + (bar.size.y - 13.0) * 0.5 + 1.0
	for i in text.length():
		# The strip has no full stop; the desktop draws its comma ("0, 00%").
		var k := DIGITS.find("," if text[i] == "." else text[i])
		var x := x0 + i * 8.0
		if k < 0 or x < bar.position.x - 0.5:
			continue
		ci.draw_texture_rect_region(t, Rect2(o + Vector2(x, y) * u, Vector2(8, 13) * u),
			Rect2(k * 8, 0, 8, 13))


## Text whose box top-left is at (x, y) in window pixels.
func label(o: Vector2, x: float, y: float, text: String, colour: Color) -> void:
	font.text(ci, text, (o + Vector2(x, y + 10) * u).floor(), font.px(u), colour, Color(0, 0, 0, 0.5))


## Right-aligned to x.
func label_r(o: Vector2, x: float, y: float, text: String, colour: Color) -> void:
	var w: float = font.width(text, font.px(u))
	font.text(ci, text, (o + Vector2(x, y + 10) * u - Vector2(w, 0)).floor(), font.px(u), colour,
		Color(0, 0, 0, 0.5))


## Centred on x.
func label_c(o: Vector2, x: float, y: float, text: String, colour: Color) -> void:
	font.text_centred(ci, text, (o + Vector2(x, y + 10) * u).floor(), font.px(u), colour,
		Color(0, 0, 0, 0.5))
