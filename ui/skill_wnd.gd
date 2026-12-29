extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The Skills window (the desktop's MagicSkillWnd), opened by the menu's
## Skill button. Spec: mobile_client/docs_skill_window_spec.md (live
## interface.xdat + MagicSkillWnd.uc, checked against screenshots).
##
## 260 x 510, large frame, title "Skills", tabs Active / Passive over a
## 243 x 408 scrolling list of sections. A section is a header (+/- and
## title) and a box of 6 icons a row (36 px pitch); which section a skill
## goes in is its Skillgrp icon_type (retail, skills.json [2]), as
## GroupingSkill does; empty sections are not shown, a tap on a header folds
## it (all open again on each new SkillList, as on the desktop). A tap on an
## active skill casts it and shows its tooltip beside the icon; a tap on a
## passive one only shows the tooltip; holding an active one drags it to the
## shortcut bar. The list scrolls under a finger. Enchant Skill (the
## enchant drawer) is not built: drawn disabled.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const CH3 := "l2ui_ch3/"
const W := 260.0
const H := 510.0
## The scroll viewport, window-local.
const VIEW := Rect2(7, 60, 243, 408)
## [title, icon_type] per section slot, in order (spec 1.4).
const ACTIVE := [["Toggle Skill", 6], ["Item Skill", 5], ["Transform Skills", 7],
	["Physical Skills", 0], ["Magic Skills", 1], ["Reinforcement Skills", 2],
	["Weaken Skills", 3], ["Clan/Noblesse/Hero Skills", 4]]
const PASSIVE := [["Equipment Skills", 11], ["Ability Skills", 12], ["Buff Skills", 13],
	["Occupation Skills", 14], ["Clan/Noblesse/Hero Skills", 15], ["Item Skill", 16]]
const OPERATE := {0: "Active Skill", 1: "Active Skill", 2: "Passive Skill", 3: "Toggle Skill"}

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var open := false
var pos := Vector2(-1, -1)       # screen position; -1: not placed yet
var tab := 0                     # 0 Active, 1 Passive
var scroll := [0.0, 0.0]         # content pixels scrolled, per tab
var folded := {}                 # "tab:slot" -> true
var shortcuts = null             # the shortcut bar: owned skills, cooldowns
var enchanting := false          # the enchant drawer is open (skill_enchant_wnd.gd)
var shown := {}                  # the tapped skill {id, level} for its tooltip
var shown_until := 0
var _tip := Tooltip.new()
var _laid := {}
var _laid_for := ""
var _anchor := Rect2()


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(screen.x * 0.5 - W * u * 0.5), floorf(maxf(screen.y * 0.5 - H * u * 0.5, 0.0)))
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func close_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(W - 28.0, 3.0) * hw.u, Vector2(24, 24) * hw.u)


func view_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + VIEW.position * hw.u, VIEW.size * hw.u)


func tab_rect(screen: Vector2, i: int) -> Rect2:
	return Rect2(rect(screen).position + Vector2(8 + 78 * i, 31) * hw.u, Vector2(78, 23) * hw.u)


func enchant_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(55, 479) * hw.u, Vector2(150, 27) * hw.u)


## Keep it on the screen after a drag.
func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


## A new SkillList: every section open again (the desktop's Clear()).
func refreshed() -> void:
	folded = {}
	_laid_for = ""


## The page's sections: [{title, slot, skills: [[id, level, passive, disabled]]}],
## only the non-empty ones, skills in packet order.
func sections(page: int) -> Array:
	var slots: Array = ACTIVE if page == 0 else PASSIVE
	var by_type := {}
	for i in slots.size():
		by_type[int(slots[i][1])] = i
	var lists := []
	for i in slots.size():
		lists.append([])
	var owned: Dictionary = shortcuts.skills if shortcuts != null else {}
	for sid in owned:
		if not ShortcutWnd.known_skill(int(sid)):
			continue
		var s: Dictionary = owned[sid]
		var info := ShortcutWnd.skill_info(int(sid), int(s.get("level", 1)))
		var it := int(info[2]) if info.size() > 2 else (11 if s.get("passive", false) else 0)
		if by_type.has(it):
			(lists[by_type[it]] as Array).append([int(sid), int(s.get("level", 1)),
				page == 1, bool(s.get("disabled", false))])
	var out := []
	for i in slots.size():
		if not (lists[i] as Array).is_empty():
			out.append({"title": slots[i][0], "slot": i, "skills": lists[i]})
	return out


## Content layout of a page: [[section, header y, box height or 0 when
## folded]] and the total height (spec 2: header 20, box at +18, next
## header +20+h+8, or +25 after a folded one; content starts at 4).
func _layout(page: int) -> Array:
	var rows := []
	var y := 4.0
	var total := 0.0
	for sec in sections(page):
		var n: int = (sec["skills"] as Array).size()
		var h := float(((n - 1) / 6 + 1) * 36 + 8)
		var shut: bool = folded.has("%d:%d" % [page, int(sec["slot"])])
		rows.append([sec, y, 0.0 if shut else h])
		y += 25.0 if shut else 20.0 + h + 8.0
		total += 25.0 + (0.0 if shut else h + 3.0)
	return [rows, total]


func scroll_by(screen: Vector2, px: float) -> void:
	var total: float = _layout(tab)[1]
	scroll[tab] = clampf(float(scroll[tab]) + px / hw.u, 0.0, maxf(total - VIEW.size.y, 0.0))


func hits(screen: Vector2) -> Array:
	var u: float = hw.u
	var out := [[rect(screen), {"kind": "swallow"}], [view_rect(screen), {"kind": "sk_view"}]]
	var vr := view_rect(screen)
	var o := vr.position
	var lay: Array = _layout(tab)
	for row in lay[0]:
		var sec: Dictionary = row[0]
		var hy: float = float(row[1]) - float(scroll[tab])
		var head := Rect2(o + Vector2(0, hy) * u, Vector2(VIEW.size.x - 12.0, 20.0) * u)
		if vr.encloses(head):
			out.append([head, {"kind": "sk_head", "slot": int(sec["slot"])}])
		if float(row[2]) <= 0.0:
			continue
		var list: Array = sec["skills"]
		for k in list.size():
			var cell := Rect2(o + Vector2(5 + 4 + (k % 6) * 36, hy + 18 + 4 + (k / 6) * 36) * u,
				Vector2(32, 32) * u)
			if vr.intersects(cell) and vr.has_point(cell.get_center()):
				var s: Array = list[k]
				out.append([cell.intersection(vr), {"kind": "sk_item", "id": s[0], "level": s[1],
					"passive": s[2], "disabled": s[3]}])
	for i in 2:
		out.append([tab_rect(screen, i), {"kind": "sk_tab", "tab": i}])
	out.append([enchant_rect(screen), {"kind": "sk_enchant"}])
	out.append([close_rect(screen).grow(4.0 * u), {"kind": "menu", "which": "skill"}])
	return out


func tapped_head(slot: int) -> void:
	var key := "%d:%d" % [tab, slot]
	if folded.has(key):
		folded.erase(key)
	else:
		folded[key] = true
	scroll_by(Vector2.ZERO, 0.0)


func tapped(id: int, level: int, cell: Rect2) -> void:
	shown = {"id": id, "level": level}
	shown_until = Time.get_ticks_msec() + 4000
	_anchor = cell


func set_tab(i: int) -> void:
	tab = i
	scroll[i] = 0.0
	shown = {}


## A texture region drawn into `dst`, cut to `clip` (the scroll viewport).
func _clipped(t: Texture2D, dst: Rect2, src: Rect2, clip: Rect2, tint := Color.WHITE) -> void:
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0:
		return
	var k := src.size / dst.size
	var s := Rect2(src.position + (c.position - dst.position) * k, c.size * k)
	hw.ci.draw_texture_rect_region(t, c, s, tint)


func _clip_rect(r: Rect2, clip: Rect2, colour: Color, filled := true, width := 1.0) -> void:
	var c := r.intersection(clip)
	if c.size.x > 0.0 and c.size.y > 0.0:
		hw.ci.draw_rect(c, colour, filled, width if not filled else -1.0)


func draw(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := rect(screen).position
	hw.frame(o, W, H, "Skills")
	# Tab backing and the two tabs.
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(0, 31) * u, Vector2(258, 445) * u), [9, 25, 32], [24, 33, 64])
	for i in 2:
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		var tr := tab_rect(screen, i)
		if t != null:
			# A 3-slice across the 78 px: the ends native, the middle stretched.
			var sh := 23.0
			ci.draw_texture_rect_region(t, Rect2(tr.position, Vector2(8, 23) * u), Rect2(0, 0, 8, sh))
			ci.draw_texture_rect_region(t, Rect2(tr.position + Vector2(8, 0) * u, Vector2(62, 23) * u),
				Rect2(8, 0, 16, sh))
			ci.draw_texture_rect_region(t, Rect2(tr.position + Vector2(70, 0) * u, Vector2(8, 23) * u),
				Rect2(24, 0, 8, sh))
		hw.label_c(o, 8 + 78 * i + 39, 36, "Active" if i == 0 else "Passive",
			hw.HEAD if i == tab else hw.GREY)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 58) * u, Vector2(245, 411) * u), [2, 6, 8], [2, 6, 8])

	# The list, cut to the viewport.
	var vr := view_rect(screen)
	var vo := vr.position
	var lay: Array = _layout(tab)
	scroll[tab] = clampf(float(scroll[tab]), 0.0, maxf(float(lay[1]) - VIEW.size.y, 0.0))
	var sy: float = scroll[tab]
	var box_line := Color8(49, 44, 33, 200)
	var box_fill := Color(16 / 255.0, 16 / 255.0, 16 / 255.0, 0.75)
	var slotbox := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var owned: Dictionary = shortcuts.skills if shortcuts != null else {}
	for row in lay[0]:
		var sec: Dictionary = row[0]
		var hy: float = float(row[1]) - sy
		var h: float = row[2]
		# Header: +/- and the title, whole or not at all.
		var head := Rect2(vo + Vector2(5, hy) * u, Vector2(16, 16) * u)
		if hy >= -2.0 and hy + 16.0 <= VIEW.size.y:
			var sign := UI.tex(CH3 + ("QuestWndPlusBtn" if h <= 0.0 else "QuestWndMinusBtn"))
			if sign != null:
				ci.draw_texture_rect(sign, head, false)
			hw.label(vo, 25, hy + 1, str(sec["title"]), Color8(220, 220, 220))
		if h <= 0.0:
			continue
		# The box (GroupBox_DF_2nd: 1 px frame over a dark fill), the slot
		# grid (the slot-box art, one row at a time: taller sections than
		# its 14 rows repeat it), the icons.
		var box := Rect2(vo + Vector2(5, hy + 18) * u, Vector2(223, h) * u)
		_clip_rect(box, vr, box_fill)
		var list: Array = sec["skills"]
		var rows := (list.size() - 1) / 6 + 1
		if slotbox != null:
			for r in rows:
				_clipped(slotbox, Rect2(box.position + Vector2(3, 4 + r * 36) * u, Vector2(216, 36) * u),
					Rect2(0, (r % 14) * 36, 216, 36), vr)
		for edge in [Rect2(box.position, Vector2(box.size.x, u)),
				Rect2(box.position + Vector2(0, box.size.y - u), Vector2(box.size.x, u)),
				Rect2(box.position, Vector2(u, box.size.y)),
				Rect2(box.position + Vector2(box.size.x - u, 0), Vector2(u, box.size.y))]:
			_clip_rect(edge, vr, box_line)
		for k in list.size():
			var s: Array = list[k]
			var cell := Rect2(box.position + Vector2(4 + (k % 6) * 36, 4 + (k / 6) * 36) * u, Vector2(32, 32) * u)
			if not vr.intersects(cell):
				continue
			var t := ShortcutWnd.icon_tex(str(ShortcutWnd.skill_info(int(s[0]), int(s[1]))[1]))
			if t != null:
				var dim: bool = s[3] or (enchanting and not bool(owned.get(int(s[0]), {}).get("can_enchant", false)))
				_clipped(t, cell, Rect2(Vector2.ZERO, t.get_size()), vr,
					Color(0.45, 0.45, 0.45) if dim else Color.WHITE)
			# A toggle that is on: the running light (whole icons only).
			if not s[2] and vr.encloses(cell) and shortcuts != null and shortcuts.toggled(int(s[0])):
				ShortcutWnd.toggle_on(hw, cell)
			# The reuse sweep, active skills only, when the icon is whole.
			if not s[2] and vr.encloses(cell) and shortcuts != null:
				var cd = shortcuts.cooldowns.get(int(s[0]), [])
				if cd is Array and not cd.is_empty():
					ShortcutWnd.sweep(hw, cell, int(cd[0]) - Time.get_ticks_msec(), int(cd[1]))
			if not shown.is_empty() and int(shown["id"]) == int(s[0]) and Time.get_ticks_msec() < shown_until:
				var f := UI.tex(CT + "ItemWindow_DF_Frame_Down")
				if f != null and vr.encloses(cell):
					ci.draw_texture_rect_region(f, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u),
						Rect2(0, 0, 34, 34))
				_anchor = cell
	# A thin bar on the right: where the view is in the page.
	var total: float = lay[1]
	if total > VIEW.size.y:
		var track := VIEW.size.y - 8.0
		var th := maxf(track * VIEW.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * sy / (total - VIEW.size.y)
		ci.draw_rect(Rect2(vo + Vector2(VIEW.size.x - 6.0, 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(vo + Vector2(VIEW.size.x - 6.0, ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))

	# Enchant Skill: opens / closes the enchant drawer.
	var er := enchant_rect(screen)
	hw.split9(CT + ("Button_DF_Click" if enchanting else "Button_DF"), er, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, 55 + 75, 483, "Enchant Skill", Color8(230, 220, 190))

	# The tapped skill's tooltip, beside the window.
	if not shown.is_empty() and Time.get_ticks_msec() < shown_until and owned.has(int(shown["id"])):
		_draw_tip(screen)


func _draw_tip(screen: Vector2) -> void:
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	var key := "%d:%d" % [int(shown["id"]), int(shown["level"])]
	if _laid_for != key or _laid.is_empty():
		_laid = _tip.layout(build_tip(int(shown["id"]), int(shown["level"])), hw.font, fs, u)
		_laid_for = key
	var size: Vector2 = _laid["size"] * u
	# Beside the tapped icon, as the inventory's: right of it, or left when
	# that would leave the screen; kept on the screen.
	var at := Vector2(_anchor.end.x + 4.0 * u, _anchor.position.y)
	if at.x + size.x > screen.x:
		at.x = _anchor.position.x - 4.0 * u - size.x
	at.x = clampf(at.x, 0.0, maxf(screen.x - size.x, 0.0))
	at.y = clampf(at.y, 0.0, maxf(screen.y - size.y, 0.0))
	_tip.draw(hw.ci, at.floor(), _laid, hw.font, fs, u, hw)


## The desktop's skill tooltip (ToolTip.uc ReturnTooltip_NTT_SKILL): name,
## Lv, the enchant name; the operate type; HP / MP cost, range; the
## description.
func build_tip(id: int, level: int) -> Array:
	_tip.list = []
	var info := ShortcutWnd.skill_info(id, level)
	var d := ShortcutWnd.skill_detail(id, level)
	_tip._text(str(info[0]), Tooltip.WHITE)
	_tip._text(" ", Tooltip.GRAY)
	_tip._text("Lv", Tooltip.GRAY)
	# An enchanted level (1xx): the enchant name says which, the level shown
	# is the base one.
	_tip._text(" %d" % (level if level < 100 else base_level(id)), Tooltip.BRONZE)
	if str(d.get("enchant_name", "")) != "" and level >= 100:
		_tip._text(str(d["enchant_name"]), Tooltip.ADD_NAME, false, 0, 5)
	_tip._value(str(OPERATE.get(int(info[3]) if info.size() > 3 else 0, "Active Skill")))
	if float(d.get("hp", 0)) > 0:
		_tip._option("HP Cost", str(d["hp"]))
	if float(d.get("mp", 0)) > 0:
		_tip._option("MP Cost", str(d["mp"]))
	if float(d.get("range", -1)) >= 0 and not d.is_empty():
		_tip._option("Range", str(d["range"]))
	if str(d.get("desc", "")) != "":
		_tip._text(str(d["desc"]), Tooltip.DESC, true, 6, 0, false)
	return _tip.list


## The highest ordinary (under 100) level a skill has.
static func base_level(id: int) -> int:
	ShortcutWnd.skill_detail(id, 1)
	var best := 1
	var v = (ShortcutWnd._details.get(id / 100, {}) as Dictionary).get(str(id))
	if v is Dictionary:
		for k in v:
			if int(k) < 100:
				best = maxi(best, int(k))
	return best
