extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Friends and the block list (docs_friends_mail_spec.md 2.7 / 3.4). H5 has
## no friend window on the desktop (chat commands and the community board
## stub), so this one is built from the retail post box's pieces: two tabs,
## a list, buttons.
##
## Friends: L2FriendList 0x75 at login, L2Friend 0x76 (added / removed),
## L2FriendStatus 0x77 (on / offline); the post box's list 0x58 adds class
## and level (asked with D0:87 when the window opens). Invite asks a name
## (0x77), Delete confirms (0x7A), Whisper fills the chat box, Mail opens
## the send-mail form.
## Block: the server sends no list, only chat lines, so /blocklist (0xA9 2)
## is captured from them (613 ... "N. Name" ... 490) and adds / removals
## follow 617 / 618. "Block all" = message refusal (0xA9 3 / 4).

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const W := 316.0
const H := 376.0
const TEXT := Color8(220, 220, 220)
const OFFLINE := Color8(130, 130, 130)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const COUNT := Color8(176, 155, 121)
const ROWS := 14
const ROW_H := 17.0

var hw = null
var net: Node = null
var sys_text: Callable
var open := false
var pos := Vector2(-1, -1)
var tab := 0                             # 0 friends, 1 block
var friends := {}                        # name -> {oid, name, online, class_id, level}
var blocked: Array = []                  # names
var refusal := false                     # EtcStatusUpdate's chat block
var sel := ""
var scroll := 0
var input := {}                          # {"what": "invite" / "block", "text"}
var _capturing := false
var _hits: Array = []


# ------------------------------------------------------------------ model

func on_event(what: String, d: Variant) -> void:
	match what:
		"list":
			friends = {}
			for f in d:
				friends[str(f["name"])] = f
		"list_ext":
			for f in d:
				friends[str(f["name"])] = f
		"add":
			friends[str(d["name"])] = d
		"remove":
			friends.erase(str(d["name"]))
			if sel == str(d["name"]):
				sel = ""
		"status":
			var n := str(d["name"])
			if friends.has(n):
				friends[n]["online"] = bool(d["online"])
			else:
				friends[n] = {"oid": int(d["oid"]), "name": n, "online": bool(d["online"])}


## The block list from chat lines; returns true when the line should not
## show in chat (it is being captured).
func on_sysmsg(d: Dictionary, line: String) -> bool:
	var id := int(d.get("id", 0))
	match id:
		613:
			if _capturing:
				blocked = []
				return true
		1983:
			if _capturing:
				var s := line
				var dot := s.find(". ")
				blocked.append(s.substr(dot + 2) if dot >= 0 else s)
				return true
		490:
			if _capturing:
				_capturing = false
				return true
		617:
			var n := _param(d)
			if n != "" and not blocked.has(n):
				blocked.append(n)
		618:
			blocked.erase(_param(d))
	return false


static func _param(d: Dictionary) -> String:
	var ps: Array = d.get("params", [])
	return str(ps[0][1]) if not ps.is_empty() and (ps[0] as Array).size() > 1 else ""


func show_window() -> void:
	open = true
	pos = Vector2(-1, -1) if pos.x < 0.0 else pos
	if net != null:
		net.send_mail_req(0x87)             # class and level for the list
	if tab == 1:
		_ask_blocks()


func _ask_blocks() -> void:
	_capturing = true
	if net != null:
		net.send_block(2)


## Friends online first, then by name.
func friend_rows() -> Array:
	var out: Array = friends.values()
	out.sort_custom(func(a, b):
		if bool(a.get("online", false)) != bool(b.get("online", false)):
			return bool(a.get("online", false))
		return str(a["name"]).nocasecmp_to(str(b["name"])) < 0)
	return out


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - Vector2(W, H) * u) * 0.5).floor()
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "fr", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. May return {"keyboard": on}, {"confirm": [text, kind, data]},
## {"whisper": name} or {"mail": name}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			open = false
			input = {}
			return {"keyboard": false}
		"tab":
			tab = int(a["i"])
			sel = ""
			scroll = 0
			if tab == 1:
				_ask_blocks()
		"row":
			var n := str(a["name"])
			if sel == n and tab == 0:
				return {"whisper": n}
			sel = n
		"invite", "add":
			input = {"what": "invite" if tab == 0 else "block", "text": ""}
			return {"keyboard": true}
		"delete":
			if sel == "":
				return {}
			if tab == 0:
				return {"confirm": [_sys(3218, [[0, sel]]), "friend_del", {"name": sel}]}
			net.send_block(1, sel)
		"whisper":
			if sel != "":
				return {"whisper": sel}
		"mail":
			return {"mail": sel}
		"refuse":
			net.send_block(4 if refusal else 3)
		"input_type":
			return {"keyboard": true}
		"input_ok":
			var t := str(input.get("text", "")).strip_edges()
			if t != "":
				if str(input["what"]) == "invite":
					net.send_friend_invite(t)
				else:
					net.send_block(0, t)
			input = {}
			return {"keyboard": false}
		"input_cancel":
			input = {}
			return {"keyboard": false}
		"up":
			scroll = maxi(scroll - ROWS, 0)
		"down":
			scroll += ROWS
	return {}


func _sys(id: int, params := []) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Friend")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(5, 36) * u, Vector2(306, 301) * u), [9, 25, 32], [24, 33, 64])
	for i in 2:
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		var p := o + Vector2(13 + 60 * i, 36) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(44, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(52, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, 13 + 60 * i + 30, 41, ["Friend", "Block"][i], TEXT if i == tab else OFF)
		_hit(Rect2(p, Vector2(60, 23) * u), "tab", {"i": i})
	var rows: Array = friend_rows() if tab == 0 else blocked
	hw.label_r(o, 304, 41, "(%d/128)" % rows.size() if tab == 0 else "(%d)" % rows.size(), COUNT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(11, 63) * u, Vector2(293, 272) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(12, 64) * u, Vector2(291, 19) * u), [2, 30, 32], [2, 17, 19])
	hw.label(o, 20, 67, "Name", TEXT)
	if tab == 0:
		hw.label(o, 208, 67, "Role", TEXT)
		hw.label(o, 252, 67, "Lv", TEXT)
	scroll = clampi(scroll, 0, maxi(rows.size() - ROWS, 0))
	for k in mini(ROWS, rows.size() - scroll):
		var e = rows[scroll + k]
		var name := str(e["name"]) if tab == 0 else str(e)
		var y := 83.0 + k * ROW_H
		var row := Rect2(o + Vector2(13, y) * u, Vector2(289, ROW_H) * u)
		if name == sel:
			hw.split9(CT + "ListCtrl_DF_Highlight", row, [2, 6, 8], [2, 6, 8])
		if tab == 0:
			var on := bool(e.get("online", false))
			var dot := UI.tex("MonIcaEssence/ClanWnd_" + ("logon" if on else "logoff"))
			if dot != null:
				ci.draw_texture_rect_region(dot, Rect2(o + Vector2(14, y + 2) * u, Vector2(16, 12) * u), Rect2(8, 2, 16, 12))
			hw.label(o, 34, y + 2, name, TEXT if on else OFFLINE)
			if e.has("class_id"):
				var ic := UI.class_icon(int(e["class_id"]))
				if ic != null:
					ci.draw_texture_rect(ic, Rect2(o + Vector2(212, y + 1) * u, Vector2(15, 15) * u), false)
				hw.label(o, 252, y + 2, str(int(e.get("level", 0))), TEXT if on else OFFLINE)
		else:
			hw.label(o, 20, y + 2, name, TEXT)
		_hit(row, "row", {"name": name})
	if rows.is_empty():
		hw.label_c(o, 158, 180, "No friends yet." if tab == 0 else "Nobody is blocked.", OFFLINE)
	if rows.size() > ROWS:
		hw.label_r(o, 300, 322, "%d-%d / %d" % [scroll + 1, mini(scroll + ROWS, rows.size()), rows.size()], OFFLINE)
		_hit(Rect2(o + Vector2(13, 83) * u, Vector2(289, ROW_H * 3) * u), "up")
		_hit(Rect2(o + Vector2(13, 83 + ROW_H * (ROWS - 3)) * u, Vector2(289, ROW_H * 3) * u), "down")
	if tab == 0:
		_button(o, Rect2(13, 341, 70, 27), "Invite", true, "invite")
		_button(o, Rect2(86, 341, 70, 27), "Delete", sel != "", "delete")
		_button(o, Rect2(159, 341, 70, 27), "Whisper", sel != "", "whisper")
		_button(o, Rect2(232, 341, 70, 27), "Send mail", true, "mail")
	else:
		_button(o, Rect2(13, 341, 70, 27), "Add", true, "add")
		_button(o, Rect2(86, 341, 70, 27), "Delete", sel != "", "delete")
		var cb := UI.tex("L2UI/CheckBox" + ("_checked" if refusal else ""))
		if cb != null:
			ci.draw_texture_rect_region(cb, Rect2(o + Vector2(162, 348) * u, Vector2(12, 12) * u), Rect2(0, 0, 12, 12))
		else:
			ci.draw_rect(Rect2(o + Vector2(162, 348) * u, Vector2(12, 12) * u), TEXT, false, 1.0)
		hw.label(o, 180, 347, "Refuse all", TEXT)
		_hit(Rect2(o + Vector2(158, 342) * u, Vector2(100, 24) * u), "refuse")
	if not input.is_empty():
		_draw_input(screen)


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


## The name to invite / block, typed on the phone keyboard (16 characters).
func _draw_input(screen: Vector2) -> void:
	var u: float = hw.u
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(280, 104) * u
	# Near the top: the keyboard covers the lower half.
	var r := Rect2(Vector2((screen.x - s.x) * 0.5, 20.0 * u).floor(), s)
	var o := r.position
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var what := "Enter the name of the friend to invite." if str(input["what"]) == "invite" \
		else "Enter the name to add to your Ignore List."
	hw.label_c(o, 140, 12, what, TEXT)
	var field := Rect2(o + Vector2(20, 34) * u, Vector2(240, 22) * u)
	hw.split9(CT + "GroupBox_DF_Text", field, [2, 6, 8], [2, 6, 8])
	var t := str(input.get("text", ""))
	hw.label(o, 26, 38, t if t != "" else "(tap to type)", TEXT if t != "" else OFFLINE)
	_hit(field, "input_type")
	for b in [[45.0, "OK", "input_ok"], [155.0, "Cancel", "input_cancel"]]:
		var br := Rect2(o + Vector2(float(b[0]), 68) * u, Vector2(80, 24) * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, float(b[0]) + 40, 73, str(b[1]), CAPTION)
		_hit(br.grow(4.0 * u), str(b[2]))
