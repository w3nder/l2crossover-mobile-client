extends RefCounted
##
## The party window (the live client's PartyWnd, this server's MonIcaEssence
## skin; its default style: the small detailed class icon and the wide CP
## bar) and the party invitation dialog.
##
## One 165 x 61 row per other member (rows overlap by 1, as NPARTYSTATUS_
## HEIGHT - 1): the PartyWndBG backing, the class icon in its frame, the
## name (gold with the leader's crown for the leader, else white), the level
## at the right, then CP / HP / MP gauges. A dead member's row is dimmed
## (PartyWndBG_Disable). The member's buffs (PartySpelled) sit in a line of
## small icons right of the row.
##
## Server: PartySmallWindowAll 0x4E (every other member, the leader, the
## loot rule), Add 0x4F, DeleteAll 0x50, Delete 0x51, Update 0x52,
## PartySpelled 0xF4. A tap on a row targets the member (Action 0x1F); a
## second tap on the targeted one opens its menu: Leave Party (you are in
## it), Dismiss / Make Leader / Change Loot (you lead it). A member's pet or
## servitor shows in a thin row under them (PartyStatusSummonWnd: the
## summon mark, HP and MP; PartySmallWindowAll's summon block, ExPartyPet
## Window Add / Update / Delete FE:18 / 19 / 6A). The desktop's option
## buttons and assist combo are not ported.
##
## Invitation: AskJoinParty 0x39 (the inviter, the loot rule) -> the
## desktop's Yes / No dialog with system message 572 / 573 / 967-969, 15 s
## (the server's request time) -> RequestAnswerJoinParty 0x43 (1 / 0).
##
## On a phone the desktop's place (the left, under the status window) is
## the chat's: the party sits at the right instead, under the top edge, its
## members' buffs to the left of their rows; when the rows would run into
## the shortcut bar they fold to a compact form (the class icon, name, level
## and the HP bar, 30 px). The first row's name band moves it.

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const ME := "MonIcaEssence/"
const CT := "L2UI_CT1/"
const W := 165.0
const ROW := 61.0
const ROW_SMALL := 31.0
const PET_H := 17.0              # NPARTYPETSTATUS_HEIGHT
const LOOT_TYPES := [0, 1, 2, 3, 4]
const GOLD := Color8(255, 215, 0)
const WHITE := Color8(225, 225, 225)
const TEXT := Color8(220, 220, 220)
const LOOT := ["Finders Keepers", "Random", "Random including spoil", "By Turn", "By Turn including spoil"]

var hw = null
var refuse := false                # Options: refuse party invitations
var net_answer: Callable            # (yes) -> RequestAnswerJoinParty
var members: Array = []          # [{oid, name, cp, max_cp, hp, max_hp, mp, max_mp, level, class_id}]
var leader := 0                  # the leader's object id
var loot := 0
var spelled := {}                # object id -> [{skill, level, time}]
var pos := Vector2(-1, -1)
var top := 0.0                   # where the rows start at first (screen px)
var bottom := 0.0                # where they must end (the shortcut bar's top), screen px
var my_id := 0
var target_id := 0               # main.gd's current target
var menu := -1                   # the member whose menu is open (index)
var loot_menu := false           # the leader's loot list is open in it
var invite := {}                 # {"name", "loot", "until"} while the invitation dialog is up
var _hits: Array = []


# ------------------------------------------------------------------ model

func on_event(what: String, d: Dictionary) -> void:
	match what:
		"all":
			leader = int(d["leader"])
			loot = int(d["loot"])
			members = d["members"]
			menu = -1
		"add":
			leader = int(d["leader"])
			loot = int(d["loot"])
			var i := _index(int(d["member"]["oid"]))
			if i < 0:
				members.append(d["member"])
			else:
				members[i] = d["member"]
		"update":
			var i := _index(int(d["oid"]))
			if i >= 0:
				members[i].merge(d, true)
		"delete":
			var i := _index(int(d["oid"]))
			if i >= 0:
				members.remove_at(i)
				spelled.erase(int(d["oid"]))
			menu = -1
		"clear":
			members = []
			spelled = {}
			leader = 0
			menu = -1
		"spelled":
			spelled[int(d["oid"])] = d["list"]
		"pet":
			var i := _index(int(d["owner"]))
			if i >= 0:
				members[i]["pet"] = d
		"pet_delete":
			var i := _index(int(d["owner"]))
			if i >= 0:
				members[i].erase("pet")
		"loot_set":
			if int(d["result"]) == 1:
				loot = int(d["loot"])
		"ask":
			if refuse:
				# Options: Refuse party invitations.
				net_answer.call(0)
				return
			invite = {"name": str(d["name"]), "loot": int(d["loot"]), "until": Time.get_ticks_msec() + 15000}


func _index(oid: int) -> int:
	for i in members.size():
		if int(members[i]["oid"]) == oid:
			return i
	return -1


func i_lead() -> bool:
	return leader != 0 and leader == my_id


# --------------------------------------------------------------- geometry

func _pet_h(i: int) -> float:
	return PET_H if members[i].has("pet") else 0.0


func _height(row: float) -> float:
	var h := 1.0
	for i in members.size():
		h += row - 1.0 + _pet_h(i)
	return h


func compact() -> bool:
	var y := pos.y if pos.x >= 0.0 else top
	return y + _height(ROW) * hw.u > bottom


func row_h() -> float:
	return ROW_SMALL if compact() else ROW


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	# Until it is moved it stays under whatever `top` leaves free (the radar).
	var at := pos if pos.x >= 0.0 else Vector2(screen.x - (W + 10.0) * u, top)
	return Rect2(at, Vector2(W, _height(row_h())) * u)


func row_rect(screen: Vector2, i: int) -> Rect2:
	var u: float = hw.u
	var y := 0.0
	for k in i:
		y += row_h() - 1.0 + _pet_h(k)
	return Rect2(rect(screen).position + Vector2(0, y) * u, Vector2(W, row_h()) * u)


## A member's pet row, right under theirs (the desktop anchors it 1 px in
## and 3 px up, 13 px narrower).
func pet_rect(screen: Vector2, i: int) -> Rect2:
	var u: float = hw.u
	var r := row_rect(screen, i)
	return Rect2(Vector2(r.position.x + 1.0 * u, r.end.y - 3.0 * u), Vector2(W - 13.0, PET_H + 3.0) * u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, 0.0, maxf(screen.y - r.size.y, 0.0))


## The name band of the first row moves the window (a finger held there).
func grip_rect(screen: Vector2) -> Rect2:
	if members.is_empty():
		return Rect2()
	var r := row_rect(screen, 0)
	return Rect2(r.position + Vector2(28, 0) * hw.u, Vector2(W - 56.0, 12.0) * hw.u)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "pt", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. Returns what main.gd must do: {"target": oid} to select a member.
func act(a: Dictionary, net: Node) -> Dictionary:
	var out := {}
	match str(a["id"]):
		"row":
			var i := int(a["i"])
			if i >= members.size():
				return out
			var oid := int(members[i]["oid"])
			if target_id == oid:
				menu = -1 if menu == i else i
			else:
				menu = -1
				out["target"] = oid
		"leave":
			net.send_party_leave()
			menu = -1
		"loot":
			loot_menu = not loot_menu
		"loot_pick":
			net.send_party_loot(int(a["loot"]))
			menu = -1
			loot_menu = false
		"dismiss":
			net.send_party_oust(str(members[int(a["i"])]["name"]))
			menu = -1
		"make_leader":
			net.send_party_leader(str(members[int(a["i"])]["name"]))
			menu = -1
		"menu_close":
			menu = -1
			loot_menu = false
		"yes":
			net.send_party_answer(1)
			invite = {}
		"no":
			net.send_party_answer(0)
			invite = {}
	return out


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not members.is_empty():
		var small := compact()
		for i in members.size():
			_draw_row(screen, i, small)
			if members[i].has("pet"):
				_draw_pet(screen, i)
		if menu >= 0 and menu < members.size():
			_draw_menu(screen)
	if not invite.is_empty():
		if Time.get_ticks_msec() > int(invite["until"]):
			invite = {}      # the server has given up waiting by now
		else:
			_draw_invite(screen)


func _tex(name: String, at: Rect2) -> void:
	var t := UI.tex(name)
	if t != null:
		hw.ci.draw_texture_rect(t, at, false)


## A BarCtrl layer: Left / Center / Right, `cap` columns at each end, rows
## taken one to one from the top.
func _bar3(at: Rect2, l: String, c: String, r: String, frac: float, cap: float) -> void:
	var u: float = hw.u
	var w := at.size.x / u * clampf(frac, 0.0, 1.0)
	if w <= 0.0:
		return
	var rows := at.size.y / u
	var lw := minf(cap, w * 0.5)
	var tl := UI.tex(l)
	var tc := UI.tex(c)
	var tr := UI.tex(r)
	var ci: CanvasItem = hw.ci
	if tl != null:
		ci.draw_texture_rect_region(tl, Rect2(at.position, Vector2(lw, rows) * u), Rect2(0, 0, lw, rows))
	if tc != null and w > lw * 2.0:
		ci.draw_texture_rect_region(tc, Rect2(at.position + Vector2(lw, 0) * u, Vector2(w - lw * 2.0, rows) * u),
			Rect2(0, 0, tc.get_width(), rows))
	if tr != null:
		ci.draw_texture_rect_region(tr, Rect2(at.position + Vector2(w - lw, 0) * u, Vector2(lw, rows) * u),
			Rect2(tr.get_width() - lw, 0, lw, rows))


## A gauge frame as the target window's (SPLIT_FRAME [3, 4, 16]): three
## columns at the left, one stretched, the twelve-column taper at the right;
## the texture's rows from `y0`, `rows` of them.
func _frame(name: String, at: Rect2, y0: float, rows: float) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var w := at.size.x / u
	var mid := maxf(w - 3.0 - 12.0, 0.0)
	ci.draw_texture_rect_region(t, Rect2(at.position, Vector2(3, rows) * u), Rect2(0, y0, 3, rows))
	ci.draw_texture_rect_region(t, Rect2(at.position + Vector2(3, 0) * u, Vector2(mid, rows) * u), Rect2(3, y0, 1, rows))
	ci.draw_texture_rect_region(t, Rect2(at.position + Vector2(3.0 + mid, 0) * u, Vector2(12, rows) * u), Rect2(4, y0, 12, rows))


func _frac(m: Dictionary, cur: String, top_k: String) -> float:
	var t := float(m.get(top_k, 0))
	return float(m.get(cur, 0)) / t if t > 0.0 else 0.0


func _draw_row(screen: Vector2, i: int, small: bool) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var m: Dictionary = members[i]
	var r := row_rect(screen, i)
	var o := r.position
	var bg := UI.tex(ME + "PartyWndBG")
	if bg != null:
		ci.draw_texture_rect_region(bg, r, Rect2(0, 0, 100, 61 if not small else 31))
	if target_id == int(m["oid"]):
		ci.draw_rect(Rect2(o + Vector2(1, 1) * u, r.size - Vector2(2, 2) * u), Color8(255, 220, 140, 150), false,
			maxf(1.0, roundf(u)))
	_tex(ME + "IconFrame", Rect2(o + Vector2(4, 5) * u, Vector2(18, 18) * u))
	var ic := UI.class_icon(int(m["class_id"]))
	if ic != null:
		ci.draw_texture_rect(ic, Rect2(o + Vector2(5, 6) * u, Vector2(16, 16) * u), false)
	var is_leader := int(m["oid"]) == leader
	var nx := 28.0
	if is_leader:
		var lt := UI.tex(ME + "Leader_Icon")
		if lt != null:
			ci.draw_texture_rect_region(lt, Rect2(o + Vector2(28, 7) * u, Vector2(19, 14) * u), Rect2(0, 0, 19, 14))
		nx = 48.0
	var fs: int = hw.font.px(u)
	var name := _fit(str(m["name"]), W - nx - 30.0, fs)
	hw.font.text(ci, name, (o + Vector2(nx, 8 + 10) * u).floor(), fs, GOLD if is_leader else WHITE, Color(0, 0, 0, 0.5))
	hw.font.text_centred(ci, str(m["level"]), (o + Vector2(W - 17, 8 + 10) * u).floor(), fs, WHITE, Color(0, 0, 0, 0.5))
	var hp_y := 36.0
	if small:
		hp_y = 18.0
	else:
		# CP: the wide bar.
		var cp := Rect2(o + Vector2(4, 29) * u, Vector2(W - 12.0, 8) * u)
		_bar3(cp, ME + "MPLBG", ME + "MPCBG", ME + "SummonedStatusWnd_MP_BG_Right", 1.0, 6.0)
		_bar3(cp, ME + "CP_Wide_Gauge_Left", ME + "CP_Wide_Gauge_Center", ME + "CP_Wide_Gauge_Right",
			_frac(m, "cp", "max_cp"), 6.0)
		_frame(ME + "PartyWnd_MP_Frame", cp, 0.0, 8.0)
	var hp := Rect2(o + Vector2(4, hp_y) * u, Vector2(W - 19.0, 12) * u)
	_bar3(hp, ME + "HPLBG", ME + "HPCBG", ME + "HPRBG", 1.0, 6.0)
	_bar3(hp, ME + "HP_L_Gauge", ME + "HP_C_Gauge", ME + "HP_R_Gauge", _frac(m, "hp", "max_hp"), 6.0)
	_frame(ME + "TargetStatusWnd_HPFrame", Rect2(hp.position, Vector2(W - 16.0, 11) * u), 0.0, 11.0)
	if not small:
		var mp := Rect2(o + Vector2(4, 47) * u, Vector2(W - 21.0, 8) * u)
		_bar3(mp, ME + "MPLBG", ME + "MPCBG", ME + "SummonedStatusWnd_MP_BG_Right", 1.0, 6.0)
		_bar3(mp, ME + "MPLGauge", ME + "MPCGauge", ME + "MPRGauge", _frac(m, "mp", "max_mp"), 6.0)
		_frame(ME + "PartyWnd_MP_Frame", mp, 0.0, 8.0)
	# Dead: the row dimmed.
	if int(m.get("hp", 1)) <= 0 and int(m.get("max_hp", 0)) > 0:
		var dis := UI.tex(ME + "PartyWndBG_Disable")
		if dis != null:
			ci.draw_texture_rect_region(dis, r, Rect2(0, 0, 43, 57))
		ci.draw_rect(r, Color(0, 0, 0, 0.35))
	# Their buffs: small icons right of the row.
	# (right of the row, as the desktop; left of it when the window is on
	# the screen's right half)
	var sp: Array = spelled.get(int(m["oid"]), [])
	var left_side := r.get_center().x > screen.x * 0.5
	for k in mini(sp.size(), 12):
		var info := ShortcutWnd.skill_info(int(sp[k]["skill"]), int(sp[k]["level"]))
		var t := ShortcutWnd.icon_tex(str(info[1]))
		var col := float(k % 6)
		var bx := r.position.x - (2.0 + 17.0 * (col + 1.0)) * u if left_side else r.end.x + (2.0 + 17.0 * col) * u
		if t != null:
			ci.draw_texture_rect(t, Rect2(Vector2(bx, o.y + (3.0 + (k / 6) * 17.0) * u), Vector2(16, 16) * u), false)
	_hit(r, "row", {"i": i})


## A member's pet: the thin row (PartyWndBG_SumPet), the summon mark, HP
## and MP bars 4 px tall.
func _draw_pet(screen: Vector2, i: int) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var pr := pet_rect(screen, i)
	var o := pr.position
	var pet: Dictionary = members[i]["pet"]
	var bg := UI.tex(ME + "PartyWndBG_SumPet")
	if bg != null:
		ci.draw_texture_rect_region(bg, pr, Rect2(0, 1, 99, 14))
	var ic := UI.tex(ME + "Icon_SumPet")
	if ic != null:
		ci.draw_texture_rect_region(ic, Rect2(o + Vector2(16, 4) * u, Vector2(11, 11) * u), Rect2(0, 0, 11, 11))
	var w := W - 13.0
	for b in [[5.0, 51.0, "HPPet", "hp", "max_hp"], [10.0, 54.0, "MPPet", "mp", "max_mp"]]:
		var at := Rect2(o + Vector2(31, float(b[0])) * u, Vector2(w - float(b[1]), 4) * u)
		_bar3(at, ME + "SummonedStatusWnd_Fatigue_BG_Left", ME + "SummonedStatusWnd_Fatigue_BG_Center",
			ME + "SummonedStatusWnd_Fatigue_BG_Left", 1.0, 2.0)
		_bar3(at, ME + str(b[2]) + "_Gauge_Left", ME + str(b[2]) + "_Gauge_Center", ME + str(b[2]) + "_Gauge_Right",
			_frac(pet, str(b[3]), str(b[4])), 2.0)


## A member's menu, beside its row.
func _draw_menu(screen: Vector2) -> void:
	var u: float = hw.u
	var r := row_rect(screen, menu)
	var m: Dictionary = members[menu]
	var items := [["leave", "Leave Party"]]
	if i_lead():
		items = [["make_leader", "Make Leader"], ["dismiss", "Dismiss"], ["loot", "Change Loot"], ["leave", "Leave Party"]]
	if loot_menu:
		items = []
		for t in LOOT_TYPES:
			items.append(["loot_pick", LOOT[t], t])
	var bw := 150.0 if loot_menu else 110.0
	var box := Rect2(Vector2(r.end.x + 4.0 * u, r.position.y), Vector2(bw, 20 + items.size() * 26) * u)
	if box.end.x > screen.x:
		box.position.x = r.position.x - box.size.x - 4.0 * u
	_hit(Rect2(Vector2.ZERO, screen), "menu_close")
	hw.split9(CT + "Windows_DF_TooltipBG", box, [4, 12, 16], [4, 12, 16])
	hw.label(box.position, 6, 3, _fit("Party Loot" if loot_menu else str(m["name"]), bw - 12.0, hw.font.px(u)), GOLD)
	for k in items.size():
		var bb := Rect2(box.position + Vector2(5, 17 + 26 * k) * u, Vector2(bw - 10.0, 24) * u)
		var on: bool = loot_menu and int(items[k][2]) == loot
		hw.split9(CT + ("Button_DF_Click" if on else "Button_DF"), bb, [4, 24, 28], [5, 21, 26])
		hw.label_c(box.position, bw * 0.5, 17 + 26 * k + 5, str(items[k][1]), Color8(230, 220, 190))
		var extra := {"i": menu}
		if loot_menu:
			extra["loot"] = items[k][2]
		_hit(bb, str(items[k][0]), extra)


## The invitation: "Do you accept $c1's party invitation? (Item
## Distribution: ...)" with Yes / No and the seconds left.
func _draw_invite(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var s: Vector2 = Vector2(280, 112) * u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	var o := r.position
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	var text := "Do you accept %s's party invitation? (Item Distribution: %s.)" % [
		str(invite["name"]), LOOT[clampi(int(invite["loot"]), 0, 4)]]
	var lines := _wrap(text, 260.0, hw.font.px(u))
	for k in mini(lines.size(), 3):
		hw.label_c(o, 140, 12 + k * 15, str(lines[k]), TEXT)
	# The time left: a thin bar running down.
	var left := clampf(float(int(invite["until"]) - Time.get_ticks_msec()) / 15000.0, 0.0, 1.0)
	ci.draw_rect(Rect2(o + Vector2(20, 62) * u, Vector2(240, 3) * u), Color(1, 1, 1, 0.1))
	ci.draw_rect(Rect2(o + Vector2(20, 62) * u, Vector2(240 * left, 3) * u), Color8(176, 146, 92))
	for pair in [[Vector2(50, 76), "Yes", "yes"], [Vector2(150, 76), "No", "no"]]:
		var b := Rect2(o + pair[0] * u, Vector2(80, 26) * u)
		hw.split9(CT + "Button_DF", b, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, pair[0].x + 40, pair[0].y + 6, str(pair[1]), Color8(230, 220, 190))
		_hit(b.grow(4.0 * u), str(pair[2]))


func _fit(s: String, width: float, fs: int) -> String:
	if hw.font.width(s, fs) / hw.u <= width:
		return s
	var t := s
	while t.length() > 1 and hw.font.width(t + "..", fs) / hw.u > width:
		t = t.left(t.length() - 1)
	return t + ".."


func _wrap(s: String, width: float, fs: int) -> Array:
	var out := []
	var line := ""
	for word in s.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / hw.u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
	if line != "":
		out.append(line)
	return out
