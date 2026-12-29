extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The Actions window (the desktop's ActionWnd), opened by the menu's
## Action button. Layout from the live interface.xdat: 228 x 430, large
## frame on Windows_DF_Large_Bg_Darker, title 'Actions', sections Basic /
## Party / Social at y 35 / 203 / 298, each a 6-column grid of 32 px icons
## every 36 px on ItemWindow_DF_SlotBox_2x2 (4 / 2 / 3 rows, the empty
## slots shown). Which action goes where: ActionName's category (1 Basic,
## 2 Party, 3 Social; pet / summon actions live in their own windows), by
## id, as the live ActionWnd.uc does - the lists below are that rule applied
## to ActionName-e (checked against a desktop screenshot). A tap does the
## action (main.gd _do_action); holding one drags it to the shortcut bar.
## The title bar moves the window; X closes it.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const CT := "L2UI_CT1/"
const W := 228.0
const H := 430.0
## [title, title y, grid y, rows, action ids]
const SECTIONS := [
	["Basic", 35.0, 51.0, 4, [0, 1, 2, 3, 4, 5, 6, 10, 28, 38, 40, 51, 55, 57, 58, 59, 61, 63, 64, 65]],
	["Party", 203.0, 219.0, 2, [7, 8, 9, 11, 50, 56, 60]],
	["Social", 298.0, 314.0, 3, [12, 13, 14, 24, 25, 26, 29, 30, 31, 33, 34, 35, 62, 66, 71, 72, 73]],
]
## What this client cannot do yet (no server handler and nothing to send
## instead): drawn dimmed, a tap does nothing.
const UNSUPPORTED := [6, 55, 57, 63, 64]

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var open := false
var pos := Vector2(-1, -1)       # screen position; -1: not placed yet
var shown := -1                  # the action whose name shows (a tap)
var shown_until := 0


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(screen.x * 0.24 - W * u * 0.5), floorf(screen.y * 0.14))
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func close_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position + Vector2(W - 28.0, 3.0) * hw.u, Vector2(24, 24) * hw.u)


func cell_rect(screen: Vector2, sec: int, i: int) -> Rect2:
	var u: float = hw.u
	var s: Array = SECTIONS[sec]
	var o := rect(screen).position
	return Rect2(o + Vector2(7.0 + 36.0 * (i % 6), float(s[2]) + 36.0 * (i / 6)) * u, Vector2(32, 32) * u)


## Keep it on the screen after a drag.
func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func hits(screen: Vector2) -> Array:
	var out := [[rect(screen), {"kind": "swallow"}]]
	for sec in SECTIONS.size():
		var ids: Array = SECTIONS[sec][4]
		for i in ids.size():
			out.append([cell_rect(screen, sec, i), {"kind": "act_item", "id": int(ids[i])}])
	out.append([close_rect(screen).grow(4.0 * hw.u), {"kind": "menu", "which": "action"}])
	return out


func draw(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := rect(screen).position
	# A dark fill first: the Darker background art alone lets the world
	# show through more than the desktop does.
	ci.draw_rect(Rect2(o + Vector2(3, 3) * u, Vector2(W - 6, H - 6) * u), Color(0.02, 0.02, 0.03, 0.75))
	hw.frame(o, W, H, "Actions", CT + "Windows_DF_Large_Bg_Darker")
	var box := UI.tex(CT + "ItemWindow_DF_SlotBox_2x2")
	for sec in SECTIONS.size():
		var s: Array = SECTIONS[sec]
		hw.label(o, 15.0, float(s[1]), str(s[0]), Color8(220, 220, 220))
		if box != null:
			var bh := 36.0 * int(s[3])
			ci.draw_texture_rect_region(box, Rect2(o + Vector2(6, float(s[2])) * u, Vector2(216, bh) * u),
				Rect2(0, 0, 216, bh))
		var ids: Array = s[4]
		for i in ids.size():
			var id := int(ids[i])
			var r := cell_rect(screen, sec, i)
			var t := ShortcutWnd.icon_tex(str(ShortcutWnd.action_info(id)[1]))
			if t != null:
				ci.draw_texture_rect(t, r, false, Color(0.4, 0.4, 0.4) if id in UNSUPPORTED else Color.WHITE)
			if id == shown and Time.get_ticks_msec() < shown_until:
				var f := UI.tex(CT + "ItemWindow_DF_Frame_Down")
				if f != null:
					ci.draw_texture_rect_region(f, Rect2(r.position - Vector2(1, 1) * u, Vector2(34, 34) * u),
						Rect2(0, 0, 34, 34))
	# The tapped action's name under the grids, as its tooltip's first line.
	if shown >= 0 and Time.get_ticks_msec() < shown_until:
		hw.label_c(o, W * 0.5, H - 22.0, str(ShortcutWnd.action_info(shown)[0]), Color8(255, 226, 160))


func tapped(id: int) -> void:
	shown = id
	shown_until = Time.get_ticks_msec() + 1500
