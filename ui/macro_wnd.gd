extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Macros (docs_macro_henna_skillenchant_spec.md A): the MacroListWnd grid
## (6 x 8 cells, Add / Edit / Delete) and the MacroEditWnd editor (name,
## acronym, the live client's 104-icon picker, 12 command lines typed on
## the phone keyboard). SendMacroList 0xE8 fills it; Save sends
## RequestMakeMacro 0xCD, Delete RequestDeleteMacro 0xCE (after sys 828).
## A tap on a macro runs it (macro_run.gd); Edit / Delete arm a pick: the
## next macro tapped is the one edited / deleted (the desktop drags it onto
## the button).
##
## Cells follow the live client's "No=<slot> Ico=<icon>" description when it
## has one (so the desktop and the phone agree), else arrival order.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const CT := "L2UI_CT1/"
const LW := 234.0
const LH := 364.0
const EW := 273.0
const EH := 424.0
const TEXT := Color8(220, 220, 220)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const MAX := 48
const ICONS := 104
const PICK_VIEW := Rect2(8, 109, 255, 257)

var hw = null
var net: Node = null
var sys_text: Callable              # (id) -> String, the SystemMsg text
var skill_name: Callable            # (id) -> String
var skill_id: Callable              # (name) -> int, an owned skill, 0 if none
var action_cmd: Callable            # (id) -> String ("pickup")
var open := false
var pos := Vector2(-1, -1)
var macros: Array = []              # in cell order: {id, name, desc, acronym, icon, lines, slot}
var pick := ""                      # "edit" / "delete": the next macro tapped
var running := 0                    # the macro being run (its cell glows)
var edit := {}                      # the editor: {id, name, acronym, icon (1-based), lines[12], desc}
var editing := ""                   # "name" / "acronym" / "line<i>" being typed
var picking_icon := false
var pick_scroll := 0.0
var notice := ""
var _hits: Array = []


# ------------------------------------------------------------------ model

func on_list(list: Array) -> void:
	var placed := []
	var loose := []
	var used := {}
	for m in list:
		var slot := _desc_slot(str(m["desc"]))
		if slot >= 0 and slot < MAX and not used.has(slot):
			used[slot] = true
			m["slot"] = slot
			placed.append(m)
		else:
			loose.append(m)
	var next := 0
	for m in loose:
		while used.has(next):
			next += 1
		m["slot"] = next
		used[next] = true
	macros = placed + loose
	macros.sort_custom(func(a, b): return int(a["slot"]) < int(b["slot"]))
	if not edit.is_empty() and int(edit["id"]) != 0 and by_id(int(edit["id"])).is_empty():
		close_editor()


func by_id(id: int) -> Dictionary:
	for m in macros:
		if int(m["id"]) == id:
			return m
	return {}


static func _desc_slot(desc: String) -> int:
	var i := desc.find("No=")
	if i < 0:
		return -1
	var rest := desc.substr(i + 3)
	var n := ""
	for c in rest:
		if c >= "0" and c <= "9":
			n += c
		else:
			break
	return int(n) if n != "" else -1


## A command row -> the text the editor shows (A8).
func line_text(l: Dictionary) -> String:
	match int(l["type"]):
		1:
			return "/useskill %s" % skill_name.call(int(l["d1"]))
		2:
			return "/" + str(action_cmd.call(int(l["d1"])))
		4:
			return "/useshortcut %d %d" % [int(l["d1"]) + 1, int(l["d2"]) + 1]
		6:
			return "/delay %d" % int(l["d1"])
	return str(l["cmd"])


## The editor's text -> a command row, as the desktop stores them.
func encode_line(t: String) -> Dictionary:
	var s := t.strip_edges()
	var low := s.to_lower()
	if low.begins_with("/useskill ") and not low.begins_with("/useskillforce") and not low.begins_with("/useskillstand"):
		var sid: int = skill_id.call(s.substr(10).strip_edges())
		if sid > 0:
			return {"type": 1, "d1": sid, "d2": 1, "cmd": ""}
	if low.begins_with("/useshortcut "):
		var p := s.substr(13).strip_edges().split(" ", false)
		if p.size() == 2 and p[0].is_valid_int() and p[1].is_valid_int():
			return {"type": 4, "d1": int(p[0]) - 1, "d2": int(p[1]) - 1, "cmd": ""}
	if low.begins_with("/delay "):
		var n := s.substr(7).strip_edges()
		if n.is_valid_int():
			return {"type": 6, "d1": int(n), "d2": 0, "cmd": ""}
	return {"type": 3, "d1": 0, "d2": 0, "cmd": s}


func open_editor(id: int) -> void:
	var m := by_id(id)
	var lines := []
	for i in 12:
		lines.append("")
	if m.is_empty():
		edit = {"id": 0, "name": "", "acronym": "", "icon": 1, "lines": lines, "desc": ""}
	else:
		var ml: Array = m["lines"]
		for i in mini(ml.size(), 12):
			lines[i] = line_text(ml[i])
		edit = {"id": id, "name": str(m["name"]), "acronym": str(m["acronym"]), "icon": int(m["icon"]) + 1,
			"lines": lines, "desc": str(m["desc"])}
	editing = ""
	picking_icon = false
	pick_scroll = 0.0


func close_editor() -> void:
	edit = {}
	editing = ""
	picking_icon = false


# ------------------------------------------------------------- text entry

func set_field(t: String) -> void:
	if edit.is_empty():
		return
	if editing == "name":
		edit["name"] = t.left(12)
	elif editing == "acronym":
		edit["acronym"] = t.left(4)
	elif editing.begins_with("line"):
		edit["lines"][int(editing.substr(4))] = t.left(80)


func field_text() -> String:
	if edit.is_empty():
		return ""
	if editing == "name":
		return str(edit["name"])
	if editing == "acronym":
		return str(edit["acronym"])
	if editing.begins_with("line"):
		return str(edit["lines"][int(editing.substr(4))])
	return ""


func field_max() -> int:
	return 12 if editing == "name" else (4 if editing == "acronym" else 80)


## "Next" on the keyboard: name -> acronym -> line 1 ... 12 -> name.
func next_field() -> void:
	if editing == "name":
		editing = "acronym"
	elif editing == "acronym":
		editing = "line0"
	elif editing.begins_with("line"):
		var i := int(editing.substr(4)) + 1
		editing = "line%d" % i if i < 12 else "name"


# ------------------------------------------------------------------ rects

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(LW, LH) * u
	if pos.x < 0.0:
		return Rect2(Vector2(8.0 * u, floorf(maxf((screen.y - s.y) * 0.5 - 56.0 * u, 0.0))), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - s.x, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, s.y), maxf(screen.y - s.y, 0.0))), s)


func edit_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(EW, EH) * u
	var lr := rect(screen)
	var x := lr.end.x + 4.0 * u
	if x + s.x > screen.x:
		x = maxf(screen.x - s.x, 0.0)
	return Rect2(Vector2(x, floorf(maxf((screen.y - s.y) * 0.5, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


func picker_rect(screen: Vector2) -> Rect2:
	var o := edit_rect(screen).position
	return Rect2(o + PICK_VIEW.position * hw.u, PICK_VIEW.size * hw.u)


func scroll_by(px: float) -> void:
	var rows := ceili(ICONS / 6.0)
	pick_scroll = clampf(pick_scroll + px / hw.u, 0.0, maxf(rows * 36.0 + 8.0 - PICK_VIEW.size.y, 0.0))


func _cell(o: Vector2, i: int) -> Rect2:
	var u: float = hw.u
	return Rect2(o + Vector2(10 + 36 * (i % 6), 37 + 36 * (i / 6)) * u, Vector2(32, 32) * u)


# ------------------------------------------------------------------ taps

func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "mc", "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A tap. May return {"run": id}, {"confirm": text, "id"}, {"keyboard": bool}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
			pick = ""
			close_editor()
			return {"keyboard": false}
		"cell":
			var m: Dictionary = a["m"]
			if pick == "edit":
				pick = ""
				open_editor(int(m["id"]))
				return {"keyboard": false}
			if pick == "delete":
				pick = ""
				return {"confirm": str(sys_text.call(828)).replace("$s1", str(m["name"])), "id": int(m["id"])}
			return {"run": int(m["id"])}
		"add":
			pick = ""
			if macros.size() >= MAX:
				notice = sys_text.call(797)
			else:
				open_editor(0)
		"edit":
			pick = "" if pick == "edit" else "edit"
		"delete":
			pick = "" if pick == "delete" else "delete"
		"notice":
			notice = ""
		"e_close", "e_cancel":
			close_editor()
			return {"keyboard": false}
		"e_field":
			editing = str(a["f"])
			picking_icon = false
			return {"keyboard": true}
		"e_change":
			picking_icon = not picking_icon
			editing = ""
			return {"keyboard": false}
		"e_icon":
			edit["icon"] = int(a["n"])
			picking_icon = false
		"e_save":
			editing = ""
			_save()
			return {"keyboard": false}
	return {}


func _save() -> void:
	var name := str(edit["name"]).strip_edges()
	if name == "":
		notice = sys_text.call(838)
		return
	var rows := []
	var total := 0
	for t in edit["lines"]:
		if str(t).strip_edges() == "":
			continue
		if "," in str(t) or ";" in str(t):
			notice = "A macro line cannot contain \",\" or \";\" (the server would cut it when it saves)."
			return
		var row := encode_line(str(t))
		total += str(row["cmd"]).length()
		rows.append(row)
	if total > 255:
		notice = sys_text.call(810)
		return
	var desc := str(edit["desc"])
	if int(edit["id"]) == 0 or _desc_slot(desc) < 0:
		var used := {}
		for m in macros:
			used[int(m["slot"])] = true
		var slot := 0
		var mine := by_id(int(edit["id"]))
		if not mine.is_empty():
			slot = int(mine["slot"])
		else:
			while used.has(slot):
				slot += 1
		desc = "No=%d Ico=%d" % [slot, int(edit["icon"])]
	else:
		# Keep the slot, follow the icon (the live client reads it back).
		var i := desc.find("Ico=")
		desc = (desc.left(i) if i >= 0 else desc + " ") + "Ico=%d" % int(edit["icon"])
	net.send_make_macro(int(edit["id"]), name, desc.left(32), str(edit["acronym"]).left(4),
		int(edit["icon"]) - 1, rows)
	close_editor()


# ------------------------------------------------------------------- draw

static func icon_tex(icon: int) -> Texture2D:
	return UI.tex("L2UI/macro_icon%d" % clampi(icon, 1, ICONS))


## A macro's icon with its acronym over it (the shortcut bar uses it too).
static func draw_macro_icon(hwin, r: Rect2, m: Dictionary) -> void:
	var t := icon_tex(int(m.get("icon", 0)) + 1)
	if t != null:
		hwin.ci.draw_texture_rect(t, r, false)
	var outline := UI.tex("MonIcaEssence/MacroOutline32")
	if outline != null:
		hwin.ci.draw_texture_rect(outline, r, false)
	var ac := str(m.get("acronym", ""))
	if ac != "":
		var fs: int = hwin.font.px(hwin.u)
		hwin.font.text_centred(hwin.ci, ac, Vector2(r.get_center().x, r.end.y - 3.0 * hwin.u).floor(), fs,
			Color.WHITE, Color(0, 0, 0, 0.9))


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "mc", "id": "swallow"}])
	hw.frame(o, LW, LH, "Macro (%d/%d)" % [macros.size(), MAX], CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(LW - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 32) * u, Vector2(224, 297) * u), [2, 6, 8], [2, 6, 8])
	var slotbox := UI.tex(CT + "ItemWindow_DF_SlotBox_2x2")
	var by_slot := {}
	for m in macros:
		by_slot[int(m["slot"])] = m
	for i in MAX:
		var cr := _cell(o, i)
		if slotbox != null:
			hw.ci.draw_texture_rect_region(slotbox, cr.grow(2.0 * u), Rect2(0, 0, 36, 36))
		if not by_slot.has(i):
			continue
		var m: Dictionary = by_slot[i]
		draw_macro_icon(hw, cr, m)
		if int(m["id"]) == running:
			ShortcutWnd.toggle_on(hw, cr)
		_hit(cr, "cell", {"m": m})
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 333) * u, Vector2(224, 29) * u), [2, 6, 8], [2, 6, 8])
	_button(o, Rect2(11, 334, 68, 27), "Add", true, "add", false)
	_button(o, Rect2(83, 334, 68, 27), "Edit", true, "edit", pick == "edit")
	_button(o, Rect2(155, 334, 68, 27), "Delete", true, "delete", pick == "delete")
	if pick != "":
		hw.label_c(o, LW * 0.5, 312, "Tap a macro to %s." % pick, CAPTION)
	if not edit.is_empty():
		_draw_editor(screen)
	if editing != "":
		_draw_typing(screen)
	if notice != "":
		_draw_notice(screen)


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String, down: bool) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	var tex := "Button_DF_Click" if down else ("Button_DF" if enabled else "Button_DF_Disable")
	hw.split9(CT + tex, at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + r.size.y * 0.5 - 7.0, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


func _field(o: Vector2, r: Rect2, text: String, f: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.ci.draw_rect(at, Color(0, 0, 0, 0.55))
	hw.ci.draw_rect(at, Color8(90, 84, 70) if editing != f else Color8(200, 170, 90), false, 1.0)
	var s := text + ("|" if editing == f else "")
	var fs: int = hw.font.px(u)
	while s.length() > 1 and hw.font.width(s, fs) > at.size.x - 6.0 * u:
		s = s.substr(1)
	hw.font.text(hw.ci, s, (at.position + Vector2(3.0 * u, at.size.y * 0.5 + 4.0 * u)).floor(), fs, TEXT)
	_hit(at, "e_field", {"f": f})


func _draw_editor(screen: Vector2) -> void:
	var u: float = hw.u
	var r := edit_rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "mc", "id": "swallow"}])
	hw.frame(o, EW, EH, "Macro Edit", CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(EW - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "e_close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 35) * u, Vector2(260, 64) * u), [2, 6, 8], [2, 6, 8])
	var slotbox := UI.tex(CT + "ItemWindow_DF_SlotBox_2x2")
	if slotbox != null:
		hw.ci.draw_texture_rect_region(slotbox, Rect2(o + Vector2(15, 50) * u, Vector2(36, 36) * u), Rect2(0, 0, 36, 36))
	draw_macro_icon(hw, Rect2(o + Vector2(17, 51) * u, Vector2(32, 32) * u),
		{"icon": int(edit["icon"]) - 1, "acronym": edit["acronym"]})
	hw.label(o, 68, 48, "Name", TEXT)
	_field(o, Rect2(110, 46, 145, 18), str(edit["name"]), "name")
	hw.label(o, 68, 72, "Acronym", TEXT)
	_field(o, Rect2(126, 70, 55, 18), str(edit["acronym"]), "acronym")
	_button(o, Rect2(187, 67, 68, 22), "Cancel" if picking_icon else "Change", true, "e_change", false)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 104) * u, Vector2(260, 284) * u), [2, 6, 8], [2, 6, 8])
	if picking_icon:
		_draw_picker(o)
	else:
		for i in 12:
			hw.label(o, 12, 113 + 23 * i, "%02d" % (i + 1), TEXT)
			_field(o, Rect2(33, 111 + 23 * i, 226, 18), str(edit["lines"][i]), "line%d" % i)
	_button(o, Rect2(52, 391, 84, 27), "Save", true, "e_save", false)
	_button(o, Rect2(139, 391, 84, 27), "Cancel", true, "e_cancel", false)


func _draw_picker(o: Vector2) -> void:
	var u: float = hw.u
	var view := Rect2(o + PICK_VIEW.position * u, PICK_VIEW.size * u)
	_hits.append([view, {"kind": "mc", "id": "swallow"}])
	for n in range(1, ICONS + 1):
		var i := n - 1
		var y := 6.0 + 36.0 * (i / 6) - pick_scroll
		if y < -32.0 or y > PICK_VIEW.size.y:
			continue
		var cr := Rect2(view.position + Vector2(18.0 + 36.0 * (i % 6), y) * u, Vector2(32, 32) * u)
		var vis := cr.intersection(view)
		if vis.size.y < 4.0 * u:
			continue
		var t := icon_tex(n)
		if t != null:
			var src_y := (vis.position.y - cr.position.y) / u
			hw.ci.draw_texture_rect_region(t, vis, Rect2(0, src_y, 32, vis.size.y / u))
		if n == int(edit["icon"]):
			hw.ci.draw_rect(vis, Color8(255, 210, 90), false, 2.0)
		_hit(vis, "e_icon", {"n": n})


## While typing, the field shows in a strip at the top (the keyboard covers
## the lower half of a landscape phone).
func _draw_typing(screen: Vector2) -> void:
	var u: float = hw.u
	var names := {"name": "Name", "acronym": "Acronym"}
	var label := str(names.get(editing, "Line %02d" % (int(editing.substr(4)) + 1) if editing.begins_with("line") else ""))
	var r := Rect2(Vector2(0, 0), Vector2(screen.x, 30.0 * u))
	hw.ci.draw_rect(r, Color(0, 0, 0, 0.8))
	hw.font.text(hw.ci, "%s: %s|" % [label, field_text().right(90)], Vector2(12.0 * u, 20.0 * u).floor(),
		hw.font.px(u), TEXT)


func _draw_notice(screen: Vector2) -> void:
	var u: float = hw.u
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s := Vector2(300, 80) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	hw.label_c(r.position, 150, 14, notice.left(60), TEXT)
	if notice.length() > 60:
		hw.label_c(r.position, 150, 29, notice.substr(60, 60), TEXT)
	var br := Rect2(r.position + Vector2(110, 48) * u, Vector2(80, 24) * u)
	hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 150, 53, "OK", CAPTION)
	_hit(br.grow(4.0 * u), "notice")
