extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The clan window (the desktop's ClanWnd, its drawer ClanDrawerWnd and the
## unit popup InviteClanPopWnd) and the clan model the server's pledge
## packets fill. Spec: mobile_client/docs_clan_spec.md (live interface.xdat +
## the scripts + the server's packets; no screenshots).
##
## Main window (274 x 404): the clan's name, leader, base, status and level;
## the unit chooser (main clan, Royal Guards, Orders of Knights, Academy);
## the member list (name, level, class icon, on/offline; the unit's captain
## first) with "(online/total)"; 13 buttons, enabled by clan level and the
## player's privileges as the desktop's resetBtnShowHide.
##
## Drawer (262 x 379, at the window's right): Member Info (title, rank,
## unit, apprentice; party invite, change title / rank, dismiss), a member's
## Privileges (read only), Clan Info (reputation, rank, the unit tree, the
## clan skills), Edit Auth. (the ranks, then a rank's privileges), War Info
## (declared / under attack), Edit Crest (the current crest and insignia;
## Set / Register pick a picture on the phone, ui/crest.gd makes the DDS),
## and for a noble or hero without a clan, their Title.
##
## Dialogs: leave / dismiss / delete-crest confirmations, the war name
## prompts, the invite's unit choice, and an invitation to join a clan
## (AskJoinPledge -> yes / no, 15 s as the server's request).
##
## Every control records its hit rect while it is drawn (_hit); hits()
## hands them to nameplates.gd. Taps come back through act().

const UI := preload("res://ui/l2ui.gd")
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
const Crest := preload("res://ui/crest.gd")
const CT := "L2UI_CT1/"
const W := 274.0
const H := 404.0
const DW := 262.0
const DH := 379.0
const ROW := 17.0
const LIST := Rect2(7, 146, 259, 143)      # the member rows' viewport (under the header)
const LABEL := Color8(187, 187, 187)      # #bbbbbb
const VALUE := Color8(175, 152, 120)      # #af9878
const COUNT := Color8(175, 175, 175)
const TEXT := Color8(220, 220, 220)
const WHITE := Color8(170, 170, 170)
const SELF := Color8(255, 255, 255)
const SPONSORED := Color8(235, 205, 0)
const CAPTAIN := Color8(176, 153, 121)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const UNITS := [0, 100, 200, 1001, 1002, 2001, 2002, -1]
const UNIT_NAMES := {0: "Main Clan", 100: "1st Royal Guard", 200: "2nd Royal Guard",
	1001: "1st Order of Knights", 1002: "2nd Order of Knights", 2001: "3rd Order of Knights",
	2002: "4th Order of Knights", -1: "Academy"}
const GRADES := {1: "1st Level", 2: "2nd Level", 3: "3rd Level", 4: "4th Level", 5: "5th Level",
	6: "Main Clan Rank", 7: "Royal Guard Rank", 8: "Order of Knights Rank", 9: "Academy Rank"}
const CASTLES := {1: "Gludio Castle", 2: "Dion Castle", 3: "Giran Castle", 4: "Oren Castle",
	5: "Aden Castle", 6: "Innadril Castle", 7: "Goddard Castle", 8: "Rune Castle", 9: "Schuttgart Castle"}
## Clan halls and fortresses (the test server's clanhall / fort tables).
const HALLS := {21: "Fortress of Resistance", 22: "Moonstone Hall", 23: "Onyx Hall", 24: "Topaz Hall",
	25: "Ruby Hall", 26: "Crystal Hall", 27: "Onyx Hall", 28: "Sapphire Hall", 29: "Moonstone Hall",
	30: "Emerald Hall", 31: "The Atramental Barracks", 32: "The Scarlet Barracks",
	33: "The Viridian Barracks", 34: "Devastated Castle", 35: "Bandit StrongHold",
	36: "The Golden Chamber", 37: "The Silver Chamber", 38: "The Mithril Chamber", 39: "Silver Manor",
	40: "Gold Manor", 41: "The Bronze Chamber", 42: "The Golden Chamber", 43: "The Silver Chamber",
	44: "The Mithril Chamber", 45: "The Bronze Chamber", 46: "Silver Manor", 47: "Moonstone Hall",
	48: "Onyx Hall", 49: "Emerald Hall", 50: "Sapphire Hall", 51: "Mont Chamber", 52: "Astaire Chamber",
	53: "Aria Chamber", 54: "Yiana Chamber", 55: "Roien Chamber", 56: "Luna Chamber",
	57: "Traban Chamber", 58: "Eisen Hall", 59: "Heavy Metal Hall", 60: "Molten Ore Hall",
	61: "Titan Hall", 62: "Rainbow Springs", 63: "Beast Farm", 64: "Fortress of the Dead"}
const FORTS := {101: "Shanty Fortress", 102: "Southern Fortress", 103: "Hive Fortress",
	104: "Valley Fortress", 105: "Ivory Fortress", 106: "Narsell Fortress", 107: "Bayou Fortress",
	108: "White Sands Fortress", 109: "Borderland Fortress", 110: "Swamp Fortress",
	111: "Archaic Fortress", 112: "Floran Fortress", 113: "Cloud Mountain Fortress",
	114: "Tanor Fortress", 115: "Dragonspine Fortress", 116: "Antharas Fortress",
	117: "Western Fortress", 118: "Hunters Fortress", 119: "Aaru Fortress", 120: "Demon Fortress",
	121: "Monastic Fortress"}
## ClanAccess bits (1 << ordinal).
const P_INVITE := 1 << 1
const P_TITLE := 1 << 2
const P_RANKS := 1 << 4
const P_WAR := 1 << 5
const P_DISMISS := 1 << 6
const P_CREST := 1 << 7
const P_APPRENTICE := 1 << 8
## The privilege boxes: [bit (0 = a group head), x, y, label, first bit, last bit].
const BOXES := [
	[0, 14, 46, "System Privileges", 1, 10],
	[1, 25, 65, "Invite"], [2, 25, 82, "Manage Titles"], [3, 25, 99, "Warehouse Search"],
	[4, 25, 116, "Manage Ranks"], [5, 25, 133, "Clan War"], [6, 145, 65, "Dismiss"],
	[7, 145, 82, "Edit Crest"], [8, 145, 99, "Apprentice"], [9, 145, 116, "Troops/Fame"],
	[10, 145, 133, "Summon Airship"],
	[0, 14, 164, "Clan Hall Privileges", 11, 15],
	[11, 25, 183, "Entry/Exit Rights"], [12, 25, 200, "Use Functions"], [13, 25, 217, "Auction"],
	[14, 145, 183, "Right to Dismiss"], [15, 145, 200, "Set Functions"],
	[0, 14, 250, "Castle / Fortress Privileges", 16, 23],
	[16, 25, 269, "Entry/Exit Rights"], [17, 25, 286, "Manor Admin"], [18, 25, 303, "Siege War"],
	[19, 25, 320, "Use Functions"], [20, 145, 269, "Right to Dismiss"], [21, 145, 286, "Manage Taxes"],
	[22, 145, 303, "Mercenaries"], [23, 145, 320, "Set Functions"]]
## What the Academy rank may hold (RequestPledgePower keeps these for rank 9).
const ACADEMY_OK := [3, 11, 12, 16, 19]
## The unit tree icons on Clan Info: [unit, x, y, icon].
const TREE := [[0, 35, 93, "01"], [-1, 87, 115, "02"], [100, 35, 141, "03"], [200, 139, 141, "03"],
	[1001, 35, 189, "04"], [1002, 87, 189, "04"], [2001, 139, 189, "04"], [2002, 191, 189, "04"]]

var hw = null                    # HudWindows: ci, font, u, frame(), labels
var open := false
var pos := Vector2(-1, -1)
var me: Dictionary = {}          # main.gd's me (UserInfo: name, clan_id, relation, clan_privs, pledge_type, noble, hero)

# The clan (reset when there is none).
var clan := {}                   # clan_id, name, leader, level, castle, hall, fort, rank, rep, war
var units := {}                  # unit type -> {"name", "captain", "members": [{name, level, class_id, oid, sponsor}]}
var skills: Array = []           # [[id, level]]
var sub_skills: Array = []       # [[unit, id, level]]

# The view.
var unit := 0                    # the unit listed
var sel := ""                    # the selected member's name
var scroll := 0.0
var combo := ""                  # the open drop list ("unit", "grade", "invite", "")
var page := ""                   # the drawer page ("" closed)
var info := {}                   # PledgeReceiveMemberInfo
var mprivs := {}                 # PledgeReceivePowerInfo
var sub := ""                    # the Member Info sub-panel: "title", "grade"
var grade_pick := 0
var app_pick := ""               # Select apprentice: the Academy member picked
var aff_unit := -99              # Change affiliation: the unit picked (-99 none)
var aff_member := -1             # ... and the index of its member picked (-1 none)
var ranks: Array = []            # [[rank, count]]
var rank_sel := [0, 0]           # the selected row of each rank list
var edit_rank := 0               # the rank being edited
var edit_mask := 0
var wars := {0: [], 1: []}
var war_tab := 0
var war_sel := ""
var tree_unit := -99             # the unit picked on Clan Info's tree
var dialog := {}                 # {"kind": confirm / text / invite / ask / notice, "text", "act", ...}
var text := ""                   # what the phone keyboard typed (dialogs, title edits)
var invite_unit := 0
var pressed := ""
var pressed_until := 0
var _hits: Array = []
var _net: Node = null            # the last act()'s Net, for requests an event needs
var crests := {}                 # "c<id>" / "i<id>" -> Texture2D (null while asked)


# ------------------------------------------------------------------ model

func in_clan() -> bool:
	return int(me.get("clan_id", 0)) > 0 and not clan.is_empty()


func leader() -> bool:
	return (int(me.get("relation", 0)) & 0x40) != 0 or (in_clan() and str(clan.get("leader", "")) == str(me.get("name", "")))


func can(bit: int) -> bool:
	return leader() or (int(me.get("clan_privs", 0)) & bit) != 0


func level() -> int:
	return int(clan.get("level", 0))


func _unit(t: int) -> Dictionary:
	if not units.has(t):
		units[t] = {"name": "", "captain": "", "members": []}
	return units[t]


func _find(name: String) -> Array:
	for t in units:
		var ms: Array = units[t]["members"]
		for i in ms.size():
			if str(ms[i]["name"]) == name:
				return [t, i]
	return []


func my_unit() -> int:
	var f := _find(str(me.get("name", "")))
	return int(f[0]) if not f.is_empty() else int(me.get("pledge_type", 0))


func reset() -> void:
	clan = {}
	units = {}
	skills = []
	sub_skills = []
	page = ""
	sub = ""
	combo = ""
	sel = ""
	unit = 0


## The server's pledge packets (game_client.gd emits "clan" {what, d}).
func on_event(what: String, d: Dictionary) -> void:
	match what:
		"all":
			# The whole list: every unit's members are cleared (the sub-units'
			# follow as "add"); their names come again as "unit".
			for t in units:
				units[t]["members"] = []
			clan = {"clan_id": d["clan_id"], "crest": d.get("crest", 0), "name": d["name"], "leader": d["leader"],
				"level": d["level"], "castle": d["castle"], "hall": d["hall"], "fort": d["fort"],
				"rank": d["rank"], "rep": d["rep"], "war": d["war"]}
			var u := _unit(0)
			u["name"] = str(d["name"])
			for m in d["members"]:
				u["members"].append({"name": m["name"], "level": m["level"], "class_id": m["class_id"],
					"oid": m["oid"], "sponsor": m["sponsor"]})
			if sel == "":
				sel = str(me.get("name", ""))
				unit = my_unit()
		"add":
			var t := int(d["type"])
			var f := _find(str(d["name"]))
			if not f.is_empty():
				(units[f[0]]["members"] as Array).remove_at(int(f[1]))
			_unit(t)["members"].append({"name": d["name"], "level": d["level"], "class_id": d["class_id"],
				"oid": d["oid"], "sponsor": false})
		"update":
			var f := _find(str(d["name"]))
			var t := int(d["type"])
			var m := {"name": d["name"], "level": d["level"], "class_id": d["class_id"],
				"oid": d["oid"], "sponsor": d["sponsor"]}
			if f.is_empty():
				_unit(t)["members"].append(m)
			elif int(d["oid"]) == 0 or int(f[0]) == t:
				# Gone offline (sent with unit 0): stays in its unit.
				units[f[0]]["members"][int(f[1])] = m
			else:
				(units[f[0]]["members"] as Array).remove_at(int(f[1]))
				_unit(t)["members"].append(m)
		"delete":
			var f := _find(str(d["name"]))
			if not f.is_empty():
				(units[f[0]]["members"] as Array).remove_at(int(f[1]))
		"clear":
			reset()
		"info":
			for k in ["clan_id", "crest", "level", "castle", "hall", "fort", "rank", "rep", "war"]:
				clan[k] = d[k]
			if page == "crest":
				_ask_crests()
		"crest", "insignia":
			var img := Crest.decode(d["data"])
			var key := ("c" if what == "crest" else "i") + str(d["id"])
			crests[key] = ImageTexture.create_from_image(img) if img != null else null
		"unit":
			var u := _unit(int(d["type"]))
			u["name"] = str(d["name"])
			u["captain"] = str(d["captain"])
		"skills":
			skills = d["skills"]
			sub_skills = d["sub"]
		"skill_add":
			var done := false
			for s in skills:
				if int(s[0]) == int(d["id"]):
					s[1] = d["level"]
					done = true
			if not done:
				skills.append([d["id"], d["level"]])
		"ranks":
			ranks = d["ranks"]
		"member_privs":
			mprivs = d
		"member_info":
			info = d
		"rank_privs":
			edit_mask = int(d["privs"])
			page = "rank_edit"
		"wars":
			wars[int(d["tab"])] = d["clans"]
		"ask_join":
			var kind := int(d["type"])
			var who := str(d.get("inviter", ""))
			var t := "%s has invited you to join their clan, %s. Do you wish to join?" % [who, str(d["clan"])]
			if kind == -1:
				t = "%s has invited you to join the Clan Academy of %s clan. Would you like to join?" % [who, str(d["clan"])]
			elif kind >= 1000:
				t = "%s has invited you to join the %s Order of Knights under the %s clan. Would you like to join?" % [who, str(d["s1"]), str(d["clan"])]
			elif kind > 0:
				t = "%s has invited you to join the %s Royal Guard under the %s clan. Would you like to join?" % [who, str(d["s1"]), str(d["clan"])]
			dialog = {"kind": "ask", "text": t, "until": Time.get_ticks_msec() + 15000}


## The units that exist, in the desktop's order.
func unit_list() -> Array:
	var out := []
	for t in UNITS:
		if units.has(t) and str(units[t]["name"]) != "":
			out.append(t)
	return out


## The listed unit's rows: [name, level, class, online, colour, captain?].
func rows() -> Array:
	var out := []
	if not units.has(unit):
		return out
	var u: Dictionary = units[unit]
	var myname := str(me.get("name", ""))
	if unit != 0:
		var cap := str(u["captain"])
		if cap == "":
			out.append(["No Captain exists.", -1, -1, -1, CAPTAIN, true])
		else:
			var f := _find(cap)
			var m: Dictionary = units[f[0]]["members"][int(f[1])] if not f.is_empty() else {}
			out.append([cap, int(m.get("level", -1)), int(m.get("class_id", -1)),
				1 if int(m.get("oid", 0)) > 0 else 0, CAPTAIN, true])
	for m in u["members"]:
		var mine := str(m["name"]) == myname
		var c := SELF if mine else (SPONSORED if m["sponsor"] else WHITE)
		out.append([str(m["name"]), int(m["level"]), int(m["class_id"]), 1 if int(m["oid"]) > 0 else 0, c, false])
	return out


func base_name() -> String:
	if int(clan.get("hall", 0)) > 0:
		return str(HALLS.get(int(clan["hall"]), "Clan Hall"))
	if int(clan.get("castle", 0)) > 0:
		return str(CASTLES.get(int(clan["castle"]), "Castle"))
	if int(clan.get("fort", 0)) > 0:
		return str(FORTS.get(int(clan["fort"]), "Fortress"))
	return "None"


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(maxf(screen.x * 0.5 - (W + DW) * u * 0.5, 0.0)),
			floorf(maxf((screen.y - H * u) * 0.5, 0.0)))
	return Rect2(pos, Vector2(W, H) * u)


func drawer_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var r := rect(screen)
	var x := r.end.x - 6.0 * u
	if x + DW * u > screen.x:
		x = r.position.x - DW * u + 6.0 * u
	return Rect2(Vector2(x, r.position.y), Vector2(DW, DH) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func list_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + LIST.position * hw.u, LIST.size * hw.u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func scroll_by(px: float) -> void:
	scroll = clampf(scroll + px / hw.u, 0.0, maxf(rows().size() * ROW - LIST.size.y, 0.0))


func drag_kind(screen: Vector2, p: Vector2) -> String:
	if not open or not dialog.is_empty() or combo != "":
		return ""
	if page != "" and drawer_rect(screen).has_point(p):
		return ""
	if title_rect(screen).has_point(p):
		return "move"
	if list_rect(screen).has_point(p):
		return "list"
	return ""


func drag(screen: Vector2, kind: String, d: Vector2) -> void:
	if kind == "move":
		move_by(screen, d)
	elif kind == "list":
		scroll_by(-d.y)


# ------------------------------------------------------------------ taps

func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "cw", "id": id}
	a.merge(extra)
	_hits.append([r, a])


## A tap. Returns {"keyboard": true / false} when the phone keyboard should
## come up for `text` or go.
func act(a: Dictionary, net: Node, target_oid: int) -> Dictionary:
	_net = net
	var id := str(a["id"])
	pressed = id + str(a.get("which", "")) + str(a.get("i", ""))
	pressed_until = Time.get_ticks_msec() + 300
	var out := {}
	if id != "combo_open" and id != "combo_pick":
		combo = ""
	match id:
		"close":
			open = false
			page = ""
		"combo_open":
			combo = "" if combo == str(a["which"]) else str(a["which"])
		"combo_pick":
			var which := str(a["which"])
			combo = ""
			match which:
				"unit":
					unit = int(a["v"])
					scroll = 0.0
				"grade":
					grade_pick = int(a["v"])
				"invite":
					invite_unit = int(a["v"])
				"aff_unit":
					aff_unit = int(a["v"])
					aff_member = -1
				"aff_member":
					aff_member = int(a["v"])
		"row":
			var rs := rows()
			var i := int(a["i"])
			if i >= rs.size():
				return out
			var row: Array = rs[i]
			var again: bool = str(row[0]) == sel
			sel = str(row[0])
			if bool(row[5]) and int(row[1]) < 0:
				return out
			# A tap reloads an open page for this member; a second tap opens Member Info.
			if again and page != "member":
				_open_page("member", net)
			elif page == "member" or page == "privs":
				_open_page(page, net)
		"btn":
			var which := str(a["which"])
			var pages := {"meminfo": "member", "privs": "privs", "info": "info", "war": "war",
				"auth": "ranks", "crest": "crest", "hero": "hero"}
			if pages.has(which):
				var p: String = pages[which]
				if page == p or (p == "ranks" and page == "rank_edit"):
					page = ""
				else:
					_open_page(p, net)
			match which:
				"penalty":
					net.send_clan("user_cmd", [100])
				"leave":
					dialog = {"kind": "confirm", "text": "Would you like to withdraw from clan %s? If you leave, you will have to wait at least a day before joining another clan." % str(clan.get("name", "")),
						"act": ["leave", []]}
				"declare":
					text = ""
					dialog = {"kind": "text", "text": "Enter the name of the clan that you wish to declare war on.", "act": ["declare_war"]}
					out["keyboard"] = true
				"endwar":
					text = ""
					dialog = {"kind": "text", "text": "Enter the name of the clan that you wish to request a cease-fire with.", "act": ["end_war"]}
					out["keyboard"] = true
				"invite":
					if target_oid <= 0:
						dialog = {"kind": "notice", "text": "Select the character you wish to invite first."}
					else:
						var us := _invite_units()
						invite_unit = int(us[0]) if not us.is_empty() else 0
						dialog = {"kind": "invite", "oid": target_oid}
		"page_close":
			page = ""
			sub = ""
		# Member Info.
		"m_party":
			net.send_party_invite_name(str(info.get("name", sel)))
		"m_title":
			sub = "" if sub == "title" else "title"
			text = ""
			out["keyboard"] = sub == "title"
		"m_apprentice":
			sub = "" if sub == "apprentice" else "apprentice"
			app_pick = ""
		"app_row":
			app_pick = str(a["name"])
		"app_apply":
			if app_pick != "":
				net.send_clan("apprentice", [1, str(info.get("name", "")), app_pick])
				sub = ""
				_open_page("member", net)
		"m_unit":
			sub = "" if sub == "unit" else "unit"
			aff_unit = -99
			aff_member = -1
		"aff_apply":
			var ms := _aff_members()
			if aff_member >= 0 and aff_member < ms.size():
				# Only a swap with a named member is done by the server
				# (RequestPledgeReorganizeMember ignores a plain move).
				net.send_clan("reorganize", [1, str(info.get("name", "")), aff_unit, str(ms[aff_member])])
				sub = ""
		"m_grade":
			sub = "" if sub == "grade" else "grade"
			grade_pick = 0
		"m_dismiss":
			var who := str(info.get("name", sel))
			dialog = {"kind": "confirm", "text": "Would you like to dismiss %s from the clan? If you do so, you will have to wait at least a day before accepting a new member." % who,
				"act": ["oust", [who]]}
		"m_unapprentice":
			net.send_clan("apprentice", [0, str(info.get("name", "")), str(info.get("sponsor", ""))])
			_open_page("member", net)
		"t_apply":
			var who := str(info.get("name", sel)) if page == "member" else str(me.get("name", ""))
			net.send_clan("title", [who, text.left(16)])
			text = ""
			sub = ""
			out["keyboard"] = false
			if page == "member":
				_open_page("member", net)
		"t_delete":
			var who := str(info.get("name", sel)) if page == "member" else str(me.get("name", ""))
			net.send_clan("title", [who, ""])
			sub = ""
			out["keyboard"] = false
			if page == "member":
				_open_page("member", net)
		"t_type":
			out["keyboard"] = true
		"sub_cancel":
			sub = ""
			out["keyboard"] = false
		"g_apply":
			var g := grade_pick + 1
			if grade_pick == 5:
				var t := int(info.get("type", 0))
				g = 9 if t == -1 else (8 if t >= 1000 else (7 if t > 0 else 6))
			net.send_clan("set_grade", [str(info.get("name", sel)), g])
			sub = ""
			_open_page("member", net)
		# Edit Auth.
		"rank_row":
			rank_sel[int(a["list"])] = int(a["i"])
		"rank_edit":
			var li := int(a["list"])
			var idx: int = int(rank_sel[li]) + (0 if li == 0 else 5)
			if idx < ranks.size():
				edit_rank = int(ranks[idx][0])
				net.send_clan("rank_privs", [edit_rank])
		"box":
			var b: Array = BOXES[int(a["i"])]
			if int(b[0]) == 0:
				var any := false
				for k in range(int(b[4]), int(b[5]) + 1):
					if edit_mask & (1 << k):
						any = true
				for k in range(int(b[4]), int(b[5]) + 1):
					if any:
						edit_mask &= ~(1 << k)
					elif _box_ok(k):
						edit_mask |= 1 << k
			else:
				edit_mask ^= 1 << int(b[0])
		"rank_apply":
			net.send_clan("set_rank_privs", [edit_rank, edit_mask])
			page = "ranks"
		"rank_cancel":
			page = "ranks"
		# Clan Info.
		"tree":
			var t := int(a["unit"])
			if t != -1:
				tree_unit = -99 if tree_unit == t else t
		# War Info.
		"war_tab":
			war_tab = int(a["i"])
			war_sel = ""
			net.send_clan("war_list", [war_tab])
		"war_row":
			war_sel = str(a["name"])
		"war_end":
			if war_sel != "":
				net.send_clan("end_war", [war_sel])
				net.send_clan("war_list", [war_tab])
		"war_declare":
			if war_sel != "":
				net.send_clan("declare_war", [war_sel])
				net.send_clan("war_list", [war_tab])
		# Edit Crest.
		"set_crest":
			out["pick"] = "crest"
		"set_insignia":
			out["pick"] = "insignia"
		"del_crest":
			dialog = {"kind": "confirm", "text": "Do you really wish to delete the clan crest?", "act": ["del_crest", []]}
		"del_insignia":
			dialog = {"kind": "confirm", "text": "Do you really wish to delete the clan insignia?", "act": ["del_insignia", []]}
		# Dialogs.
		"d_ok":
			var k := str(dialog.get("kind", ""))
			var act0: Array = dialog.get("act", [])
			match k:
				"confirm":
					net.send_clan(str(act0[0]), act0[1])
					if str(act0[0]) == "oust":
						page = ""
				"text":
					if text.strip_edges() != "":
						net.send_clan(str(act0[0]), [text.strip_edges()])
					out["keyboard"] = false
				"invite":
					net.send_clan("invite", [int(dialog["oid"]), invite_unit])
				"ask":
					net.send_clan("answer", [1])
			dialog = {}
		"d_cancel":
			if str(dialog.get("kind", "")) == "ask":
				net.send_clan("answer", [0])
			if str(dialog.get("kind", "")) == "text":
				out["keyboard"] = false
			dialog = {}
		"d_type":
			out["keyboard"] = true
	return out


func _open_page(p: String, net: Node) -> void:
	page = p
	sub = ""
	var t := 0
	var f := _find(sel)
	if not f.is_empty():
		t = int(f[0])
	match p:
		"member":
			info = {}
			if sel != "":
				net.send_clan("member_info", [t, sel])
		"privs":
			mprivs = {}
			if sel != "":
				net.send_clan("member_privs", [t, sel])
		"ranks":
			ranks = []
			rank_sel = [0, 0]
			net.send_clan("rank_list")
		"war":
			war_tab = 0
			war_sel = ""
			net.send_clan("war_list", [0])
		"hero":
			text = ""
		"crest":
			_ask_crests()


## The units a member of our unit may invite into (InviteClanPopWnd).
func _invite_units() -> Array:
	var mine := str(my_unit())
	var out := []
	for t in unit_list():
		if t == -1 or mine.length() <= str(t).length():
			out.append(t)
	return out


## A privilege the edited rank may hold (the Academy keeps few).
func _box_ok(bit: int) -> bool:
	return edit_rank != 9 or ACADEMY_OK.has(bit)


## The ClanWnd buttons' states (resetBtnShowHide / NoblessMenuValidate).
func _buttons() -> Dictionary:
	var lv := level()
	var on := in_clan()
	var s := {"meminfo": on, "privs": on, "community": on and lv >= 2, "info": on, "penalty": true,
		"leave": on and not leader(), "war": on and lv >= 3, "declare": on and lv >= 3 and can(P_WAR),
		"endwar": on and lv >= 3 and can(P_WAR), "invite": on and can(P_INVITE),
		"auth": on and leader(), "crest": on and lv > 2 and can(P_CREST)}
	# The Community board has no window on the phone yet.
	s["community"] = false
	return s


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if open:
		_draw_main(screen)
		if page != "":
			_draw_drawer(screen)
		if combo != "" and combo != "invite":
			_draw_combo_list(screen)
	if not dialog.is_empty():
		if str(dialog["kind"]) == "ask" and Time.get_ticks_msec() > int(dialog["until"]):
			dialog = {}
		else:
			_draw_dialog(screen)


func _draw_main(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Clan")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	var on := in_clan()
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(263, 57) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 11, 41, "Clan", LABEL)
	hw.label(o, 11, 57, "Leader", LABEL)
	hw.label(o, 11, 73, "Base", LABEL)
	hw.label(o, 225, 57, "Lv", LABEL)
	if on:
		hw.label(o, 53, 41, str(clan.get("name", "")), VALUE)
		hw.label(o, 53, 57, str(clan.get("leader", "")), VALUE)
		hw.label_r(o, 263, 41, "In War" if clan.get("war", false) else "At Peace", VALUE)
	hw.label(o, 53, 73, base_name() if on else "None", VALUE)
	hw.label_r(o, 261, 57, str(level()) if on else "0", VALUE)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 97) * u, Vector2(263, 194) * u), [2, 6, 8], [2, 6, 8])
	# The unit chooser and the online count.
	var names := []
	var values := []
	for t in unit_list():
		names.append("%s - %s" % [UNIT_NAMES[t], str(units[t]["name"])])
		values.append(t)
	_combo(o, Rect2(11, 103, 188, 19), "unit", names, values, unit)
	var rs := rows()
	var online := 0
	for row in rs:
		if int(row[3]) == 1:
			online += 1
	hw.label_r(o, 262, 105, "(%d/%d)" % [online, rs.size()], COUNT)
	# The member list: header, rows, the selection.
	var heads := [["Name", 7, 131], ["Lv", 138, 35], ["Class", 173, 34], ["Status", 207, 59]]
	for hd in heads:
		hw.split9(CT + "ListCTRL_DF_Title", Rect2(o + Vector2(float(hd[1]), 127) * u, Vector2(float(hd[2]), 19) * u),
			[4, 28, 32], [4, 12, 16])
		hw.label_c(o, float(hd[1]) + float(hd[2]) * 0.5, 130, str(hd[0]), TEXT)
	hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(6, 127) * u, Vector2(261, 19) * u), [2, 30, 32], [2, 17, 19])
	var lr := list_rect(screen)
	scroll_by(0.0)
	var logon := UI.tex("MonIcaEssence/ClanWnd_logon")
	var logoff := UI.tex("MonIcaEssence/ClanWnd_logoff")
	var cap_on := UI.tex("l2ui_ch3/bloodhood_logon")
	var cap_off := UI.tex("l2ui_ch3/bloodhood_logoff")
	var hl := UI.tex(CT + "ListCtrl_DF_Highlight")
	for i in rs.size():
		var row: Array = rs[i]
		var top := LIST.position.y + i * ROW - scroll
		if top + ROW <= LIST.position.y or top >= LIST.end.y:
			continue
		var rr := Rect2(o + Vector2(LIST.position.x, top) * u, Vector2(LIST.size.x, ROW) * u)
		_hit(rr.intersection(lr), "row", {"i": i})
		if str(row[0]) == sel and hl != null:
			var c := rr.intersection(lr)
			ci.draw_texture_rect_region(hl, c, Rect2(0, 0, 16, 15))
		if top < LIST.position.y - 0.5 or top + ROW > LIST.end.y + 0.5:
			continue
		hw.label(o, 11, top + 2, str(row[0]), row[4])
		if int(row[1]) >= 0:
			hw.label_c(o, 155.5, top + 2, str(row[1]), SELF if row[4] == SELF else WHITE)
		if int(row[2]) >= 0:
			var ct := UI.class_icon(int(row[2]))
			if ct != null:
				ci.draw_texture_rect(ct, Rect2(o + Vector2(182, top + 0.5) * u, Vector2(16, 16) * u), false)
		if int(row[3]) >= 0:
			if bool(row[5]):
				var t: Texture2D = cap_on if int(row[3]) == 1 else cap_off
				if t != null:
					ci.draw_texture_rect_region(t, Rect2(o + Vector2(221, top + 3) * u, Vector2(31, 11) * u), Rect2(0, 0, 31, 11))
			else:
				var t: Texture2D = logon if int(row[3]) == 1 else logoff
				if t != null:
					ci.draw_texture_rect_region(t, Rect2(o + Vector2(221, top) * u, Vector2(31, 16) * u), Rect2(0, 0, 31, 16))
	var total := rs.size() * ROW
	if total > LIST.size.y:
		var track := LIST.size.y - 8.0
		var th := maxf(track * LIST.size.y / total, 16.0)
		var ty := 4.0 + (track - th) * scroll / (total - LIST.size.y)
		ci.draw_rect(Rect2(lr.position + Vector2(LIST.size.x - 5.0, 4.0) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
		ci.draw_rect(Rect2(lr.position + Vector2(LIST.size.x - 5.0, ty) * u, Vector2(3.0, th) * u), Color8(176, 146, 92, 216))
	# The buttons.
	var st := _buttons()
	var hero_btn := not on and (bool(me.get("noble", false)) or bool(me.get("hero", false)))
	var btns := [
		["hero" if hero_btn else "meminfo", Rect2(6, 293, 85, 27), "Title" if hero_btn else "Member Info"],
		["privs", Rect2(93, 293, 85, 27), "Privileges"], ["community", Rect2(182, 293, 85, 27), "Community"],
		["info", Rect2(6, 319, 85, 27), "Clan Info"], ["penalty", Rect2(94, 319, 85, 27), "Penalty"],
		["leave", Rect2(183, 319, 85, 27), "Leave"], ["war", Rect2(6, 345, 85, 27), "War Info"],
		["declare", Rect2(94, 345, 85, 27), "Declare War"], ["endwar", Rect2(183, 345, 85, 27), "End War"],
		["invite", Rect2(6, 371, 85, 27), "Invite"], ["auth", Rect2(94, 371, 85, 27), "Edit Auth."],
		["crest", Rect2(183, 371, 85, 27), "Edit Crest"]]
	for b in btns:
		var key := str(b[0])
		var enabled: bool = true if key == "hero" else bool(st.get(key, false))
		_button(o, b[1], str(b[2]), enabled, "btn", {"which": key})


## A drop list's field (the desktop ComboBox): the value and the arrow.
func _combo(o: Vector2, r: Rect2, which: String, names: Array, values: Array, value: int, enabled := true) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + "ComboBox_DF_Dropmenu_Bg", at, [2, 6, 8], [2, 6, 8])
	ci.draw_rect(at, Color8(90, 80, 60), false, maxf(1.0, roundf(u)))
	var shown := ""
	for i in values.size():
		if int(values[i]) == value:
			shown = str(names[i])
	hw.label(o, r.position.x + 4, r.position.y + (r.size.y - 13.0) * 0.5, _fit(shown, r.size.x - 24.0), TEXT if enabled else OFF)
	var bt := UI.tex(CT + ("Combobox_DF_Btn_Down" if combo == which else "Combobox_DF_Btn"))
	if bt != null:
		ci.draw_texture_rect(bt, Rect2(o + Vector2(r.end.x - 17, r.position.y + (r.size.y - 16.0) * 0.5) * u, Vector2(16, 16) * u), false)
	if enabled:
		_hit(at, "combo_open", {"which": which})
	if combo == which:
		_combo_open = {"o": o, "r": r, "which": which, "names": names, "values": values, "value": value}


var _combo_open := {}

## The open drop list, over everything else in the window.
func _draw_combo_list(_screen: Vector2) -> void:
	if _combo_open.is_empty() or str(_combo_open["which"]) != combo:
		return
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o: Vector2 = _combo_open["o"]
	var r: Rect2 = _combo_open["r"]
	var names: Array = _combo_open["names"]
	var values: Array = _combo_open["values"]
	var h := 18.0
	var box := Rect2(o + Vector2(r.position.x, r.end.y) * u, Vector2(r.size.x, maxf(names.size(), 1) * h + 4.0) * u)
	_hit(box, "swallow")
	hw.split9(CT + "ComboBox_DF_Dropmenu_Bg", box, [2, 6, 8], [2, 6, 8])
	ci.draw_rect(box, Color8(15, 13, 11, 235))
	ci.draw_rect(box, Color8(90, 80, 60), false, maxf(1.0, roundf(u)))
	var sel_t := UI.tex(CT + "combobox_DF_select")
	for i in names.size():
		var y := r.end.y + 2.0 + i * h
		var rr := Rect2(o + Vector2(r.position.x + 2, y) * u, Vector2(r.size.x - 4, h) * u)
		if int(values[i]) == int(_combo_open["value"]) and sel_t != null:
			ci.draw_texture_rect_region(sel_t, rr, Rect2(0, 0, 32, 13))
		hw.label(o, r.position.x + 5, y + 3, _fit(str(names[i]), r.size.x - 10.0), TEXT)
		_hit(rr, "combo_pick", {"which": combo, "v": int(values[i])})


func _button(o: Vector2, r: Rect2, text_s: String, enabled: bool, id: String, extra := {}) -> void:
	var u: float = hw.u
	var name := "Button_DF" if enabled else "Button_DF_Disable"
	if enabled and pressed == id + str(extra.get("which", "")) + str(extra.get("i", "")) and Time.get_ticks_msec() < pressed_until:
		name = "Button_DF_Click"
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + name, at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + (r.size.y - 14.0) * 0.5, text_s, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id, extra)


func _box(o: Vector2, x: float, y: float, label_s: String, checked: bool, enabled: bool, i: int) -> void:
	var u: float = hw.u
	var name := "L2UI/CheckBox"
	if checked:
		name += "_checked"
	if not enabled:
		name += "_unable"
	var t := UI.tex(name)
	if t != null:
		hw.ci.draw_texture_rect_region(t, Rect2(o + Vector2(x, y) * u, Vector2(12, 12) * u), Rect2(0, 0, 12, 12))
	hw.label(o, x + 16, y - 1, _fit(label_s, 102.0), TEXT if enabled else OFF)
	if enabled and i >= 0:
		_hit(Rect2(o + Vector2(x - 2, y - 3) * u, Vector2(118, 17) * u), "box", {"i": i})


# ----------------------------------------------------------------- drawer

func _draw_drawer(screen: Vector2) -> void:
	var dr := drawer_rect(screen)
	var o := dr.position
	_hit(dr, "swallow")
	hw.split9(CT + "Windows_DF_Drawer_Bg", dr, [4, 58, 64], [4, 58, 64])
	match page:
		"member":
			_page_member(o)
		"privs":
			_page_privs(o)
		"info":
			_page_info(o)
		"ranks":
			_page_ranks(o)
		"rank_edit":
			_page_rank_edit(o)
		"war":
			_page_war(o)
		"crest":
			_page_crest(o)
		"hero":
			_page_hero(o)
	if page != "rank_edit":
		_button(o, Rect2(90, 343, 83, 27), "Confirm" if page == "crest" else "Close", true, "page_close")


func _group(o: Vector2, r: Rect2) -> void:
	hw.split9(CT + "GroupBox_DF", Rect2(o + r.position * hw.u, r.size * hw.u), [2, 6, 8], [2, 6, 8])


func _page_member(o: Vector2) -> void:
	_group(o, Rect2(7, 8, 247, 102))
	_group(o, Rect2(7, 113, 247, 52))
	_group(o, Rect2(7, 170, 247, 171))
	if info.is_empty():
		hw.label(o, 13, 14, sel, TEXT)
		return
	var name := str(info["name"])
	var t := int(info["type"])
	var self_ := name == str(me.get("name", ""))
	var is_leader := name == str(clan.get("leader", ""))
	var academy := t == -1
	hw.label(o, 13, 14, _fit(name, 150.0), TEXT)
	_button(o, Rect2(170, 10, 83, 27), "Invite", true, "m_party")
	_button(o, Rect2(170, 36, 83, 27), "Change", can(P_RANKS) and not is_leader, "m_unit")
	hw.label(o, 13, 34, "Title", TEXT)
	hw.label(o, 13, 50, "Rank", TEXT)
	hw.label(o, 13, 66, "Status", TEXT)
	hw.label(o, 80, 34, _fit(str(info["title"]), 88.0), TEXT)
	hw.label(o, 80, 50, "Leader" if is_leader and t == 0 else str(GRADES.get(int(info["grade"]), "")), TEXT)
	var uname := "Clan Academy" if academy else str(UNIT_NAMES.get(t, ""))
	hw.label(o, 80, 66, _fit("%s - %s" % [uname, str(info["unit"])], 170.0), TEXT)
	var lv := level()
	_button(o, Rect2(9, 81, 83, 27), "Change Title", lv >= 3 and can(P_TITLE), "m_title")
	_button(o, Rect2(90, 81, 83, 27), "Change Rank", can(P_RANKS) and not self_ and not is_leader and not academy, "m_grade")
	_button(o, Rect2(170, 81, 83, 27), "Dismiss", can(P_DISMISS) and not self_ and not is_leader, "m_dismiss")
	var sp := str(info["sponsor"])
	hw.label(o, 13, 120, "Sponsor" if academy else "Apprentice", TEXT)
	hw.label(o, 80, 120, sp if sp != "" else "None", TEXT)
	_button(o, Rect2(51, 136, 83, 27), "Select", sp == "" and not academy and lv >= 5 and can(P_APPRENTICE)
		and not (units.get(-1, {"members": []})["members"] as Array).is_empty(), "m_apprentice")
	_button(o, Rect2(131, 136, 84, 27), "Dismiss", sp != "" and not academy and lv >= 5 and can(P_APPRENTICE), "m_unapprentice")
	if sub == "title":
		_title_panel(o, 170.0)
	elif sub == "grade":
		hw.label_c(o, 131, 205, "Select a rank.", TEXT)
		var gn := []
		var gv := []
		for i in 6:
			gn.append(["1st Level", "2nd Level", "3rd Level", "4th Level", "5th Level", "Affiliation Ranking"][i])
			gv.append(i)
		_combo(o, Rect2(65, 230, 131, 17), "grade", gn, gv, grade_pick)
		_button(o, Rect2(48, 260, 84, 27), "Apply", true, "g_apply")
		_button(o, Rect2(130, 260, 84, 27), "Cancel", true, "sub_cancel")
	elif sub == "apprentice":
		_apprentice_panel(o)
	elif sub == "unit":
		_affiliation_panel(o)


## Select apprentice: the Academy's members (Name, Lv, Class); Apply makes
## the picked one this member's apprentice (RequestPledgeSetAcademyMaster).
func _apprentice_panel(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	for hd in [["Name", 9, 160], ["Lv", 169, 32], ["Class", 201, 52]]:
		hw.split9(CT + "ListCTRL_DF_Title", Rect2(o + Vector2(float(hd[1]), 171) * u, Vector2(float(hd[2]), 19) * u),
			[4, 28, 32], [4, 12, 16])
		hw.label_c(o, float(hd[1]) + float(hd[2]) * 0.5, 174, str(hd[0]), TEXT)
	hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(8, 171) * u, Vector2(245, 19) * u), [2, 30, 32], [2, 17, 19])
	var hl := UI.tex(CT + "ListCtrl_DF_Highlight")
	var ms: Array = units.get(-1, {"members": []})["members"]
	for k in mini(ms.size(), 7):
		var m: Dictionary = ms[k]
		var y := 190.0 + k * 17.0
		var rr := Rect2(o + Vector2(9, y) * u, Vector2(244, 17) * u)
		if str(m["name"]) == app_pick and hl != null:
			ci.draw_texture_rect_region(hl, rr, Rect2(0, 0, 16, 15))
		hw.label(o, 13, y + 2, _fit(str(m["name"]), 150.0), TEXT)
		hw.label_c(o, 185, y + 2, str(m["level"]), TEXT)
		var ct := UI.class_icon(int(m["class_id"]))
		if ct != null:
			ci.draw_texture_rect(ct, Rect2(o + Vector2(219, y + 0.5) * u, Vector2(16, 16) * u), false)
		_hit(rr, "app_row", {"name": str(m["name"])})
	_button(o, Rect2(48, 312, 84, 27), "Apply", app_pick != "", "app_apply")
	_button(o, Rect2(130, 312, 84, 27), "Cancel", true, "sub_cancel")


## The picked unit's members a member may swap with (not the clan leader).
func _aff_members() -> Array:
	var out := []
	if aff_unit == -99 or not units.has(aff_unit):
		return out
	for m in units[aff_unit]["members"]:
		var n := str(m["name"])
		if n != str(clan.get("leader", "")) and n != str(info.get("name", "")):
			out.append(n)
	return out


## Change affiliation: a unit, then the member there to swap places with
## (RequestPledgeReorganizeMember; the server does swaps only).
func _affiliation_panel(o: Vector2) -> void:
	hw.label(o, 13, 177, "Edit Clan Member's Affiliation", TEXT)
	var prompt := ["Select the combat unit", "to transfer to."] if aff_unit == -99 else \
		["Select the character who will", "replace the current character."]
	hw.label(o, 45, 205, prompt[0], VALUE)
	hw.label(o, 45, 220, prompt[1], VALUE)
	hw.label(o, 21, 243, "Affiliation:", TEXT)
	hw.label(o, 21, 267, "Member:", TEXT)
	var un := ["- Select an Affiliation -"]
	var uv := [-99]
	for t in unit_list():
		if t != -1 and t != int(info.get("type", 0)):
			un.append(str(units[t]["name"]))
			uv.append(t)
	var mn := ["- Select a Member -"]
	var mv := [-1]
	var ms := _aff_members()
	for i in ms.size():
		mn.append(str(ms[i]))
		mv.append(i)
	_button(o, Rect2(57, 296, 84, 27), "Change", aff_member >= 0, "aff_apply")
	_button(o, Rect2(142, 296, 84, 27), "Cancel", true, "sub_cancel")
	# The fields last: an open drop list covers the buttons under it.
	_combo(o, Rect2(107, 266, 131, 17), "aff_member", mn, mv, aff_member, aff_unit != -99)
	_combo(o, Rect2(107, 241, 131, 17), "aff_unit", un, uv, aff_unit)


## The title edit (Change Title on Member Info; the hero / noble page): the
## prompt, the box the phone keyboard types into, Apply / Cancel, Delete.
func _title_panel(o: Vector2, top: float) -> void:
	var u: float = hw.u
	hw.label_c(o, 131, top + 20, "Enter Title", TEXT)
	hw.label_c(o, 131, top + 35, "(Up to 16 characters)", TEXT)
	var er := Rect2(o + Vector2(22, top + 60) * u, Vector2(216, 18) * u)
	hw.ci.draw_rect(er, Color(0, 0, 0, 0.8))
	hw.ci.draw_rect(er, Color8(176, 146, 92), false, maxf(1.0, roundf(u)))
	hw.label(o, 26, top + 62, text.left(16) + ("|" if Time.get_ticks_msec() % 1000 < 500 else ""), TEXT)
	_hit(er, "t_type")
	_button(o, Rect2(48, top + 90, 84, 27), "Apply", text.strip_edges() != "", "t_apply")
	_button(o, Rect2(130, top + 90, 84, 27), "Cancel", true, "sub_cancel" if page == "member" else "page_close")
	hw.label(o, 26, top + 138, "Remove clan title", TEXT)
	_button(o, Rect2(158, top + 131, 84, 27), "Delete Title", true, "t_delete")


func _page_privs(o: Vector2) -> void:
	for r in [Rect2(7, 8, 247, 25), Rect2(7, 38, 247, 114), Rect2(7, 157, 247, 81), Rect2(7, 243, 247, 97)]:
		_group(o, r)
	if mprivs.is_empty():
		hw.label(o, 13, 14, sel, TEXT)
		return
	var name := str(mprivs["name"])
	var is_leader := name == str(clan.get("leader", ""))
	hw.label(o, 13, 14, "%s - %s" % [name, "Leader" if is_leader else str(GRADES.get(int(mprivs["grade"]), ""))], TEXT)
	_boxes(o, -1 if is_leader else int(mprivs["privs"]), false)


func _boxes(o: Vector2, mask: int, editable: bool) -> void:
	for i in BOXES.size():
		var b: Array = BOXES[i]
		var bit := int(b[0])
		var checked := false
		var ok := editable
		if bit == 0:
			for k in range(int(b[4]), int(b[5]) + 1):
				if mask & (1 << k):
					checked = true
			if editable:
				ok = false
				for k in range(int(b[4]), int(b[5]) + 1):
					if _box_ok(k):
						ok = true
		else:
			checked = (mask & (1 << bit)) != 0
			if editable:
				ok = _box_ok(bit)
		_box(o, float(b[1]), float(b[2]), str(b[3]), checked, ok, i if editable else -1)


func _page_info(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	_group(o, Rect2(7, 8, 247, 56))
	_group(o, Rect2(7, 68, 247, 163))
	_group(o, Rect2(7, 236, 247, 104))
	hw.label(o, 12, 14, str(clan.get("name", "")), TEXT)
	hw.label(o, 12, 30, "Clan Rep", TEXT)
	var rep := int(clan.get("rep", 0))
	hw.label(o, 150, 30, "%d Points" % rep, VALUE if rep == 0 else (Color8(200, 50, 80) if rep < 0 else Color8(126, 158, 245)))
	hw.label(o, 12, 46, "Clan Rank", TEXT)
	var rank := int(clan.get("rank", 0))
	hw.label(o, 120, 46, "Not Ranked" if rank <= 0 or rank > 100 else "Top %d" % rank, TEXT)
	hw.label(o, 12, 73, "Clan Structural Diagram", TEXT)
	var tree := UI.tex(CT + "Misc_DF_ClanWnd_ClanTree")
	if tree != null:
		ci.draw_texture_rect_region(tree, Rect2(o + Vector2(52, 127) * u, Vector2(158, 62) * u), Rect2(0, 0, 158, 62))
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	var over := UI.tex(CT + "ItemWindow_DF_Frame_Over")
	for tr in TREE:
		var t := int(tr[0])
		if not units.has(t) or str(units[t]["name"]) == "":
			continue
		var at := Rect2(o + Vector2(float(tr[1]), float(tr[2])) * u, Vector2(36, 36) * u)
		if slot != null:
			ci.draw_texture_rect_region(slot, at, Rect2(0, 0, 36, 36))
		var ic := UI.tex("l2ui_ch3/bloodhood_icon" + str(tr[3]))
		if ic != null:
			ci.draw_texture_rect_region(ic, Rect2(at.position + Vector2(1, 0) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34),
				Color(1, 1, 1, 100.0 / 255.0) if t == -1 else Color.WHITE)
		if tree_unit == t and over != null:
			ci.draw_texture_rect_region(over, Rect2(at.position + Vector2(1, 0) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
		_hit(at, "tree", {"unit": t})
	# The picked unit: its name and captain, right of the tree's top.
	if tree_unit != -99 and units.has(tree_unit):
		var un: Dictionary = units[tree_unit]
		var cap := str(un["captain"]) if str(un["captain"]) != "" else "None"
		var role := "Leader" if tree_unit == 0 else ("Commander" if tree_unit >= 1000 else "Captain")
		if tree_unit == 0:
			cap = str(clan.get("leader", ""))
		hw.label(o, 134, 96, _fit(str(un["name"]), 116.0), Color8(178, 190, 207))
		hw.label(o, 134, 111, _fit(role, 116.0), Color8(140, 150, 165))
		hw.label(o, 134, 126, _fit(cap, 116.0), VALUE)
	hw.label(o, 12, 243, "Clan Skills", TEXT)
	# The skills: the clan's, and the picked unit's squad skills.
	var list: Array = []
	for s in skills:
		list.append([int(s[0]), int(s[1])])
	if tree_unit != -99:
		for s in sub_skills:
			if int(s[0]) == tree_unit:
				list.append([int(s[1]), int(s[2])])
	var fr := UI.tex(CT + "ItemWindow_DF_Frame")
	for i in mini(list.size(), 12):
		var cr := Rect2(o + Vector2(13 + 37 * (i % 6), 262 + 36 * (i / 6)) * u, Vector2(32, 32) * u)
		if slot != null:
			ci.draw_texture_rect_region(slot, Rect2(cr.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 36, 36))
		var row := ShortcutWnd.skill_info(int(list[i][0]), int(list[i][1]))
		var t := ShortcutWnd.icon_tex(str(row[1]))
		if t != null:
			ci.draw_texture_rect(t, cr, false)
		if fr != null:
			ci.draw_texture_rect_region(fr, Rect2(cr.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
	if list.is_empty():
		hw.label_c(o, 131, 290, "None", Color8(120, 120, 120))


func _page_ranks(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	for li in 2:
		var y0 := 11.0 if li == 0 else 181.0
		hw.label(o, 14, y0 + 6, "Individual Ranking" if li == 0 else "Affiliation Ranking", TEXT)
		_button(o, Rect2(167, y0, 85, 25), "Edit Auth.", true, "rank_edit", {"list": li})
		_group(o, Rect2(11, y0 + 26, 239, 130))
		var hy := y0 + 27
		for hd in [["Rank", 13, 186], ["Party", 199, 49]]:
			hw.split9(CT + "ListCTRL_DF_Title", Rect2(o + Vector2(float(hd[1]), hy) * u, Vector2(float(hd[2]), 19) * u),
				[4, 28, 32], [4, 12, 16])
			hw.label_c(o, float(hd[1]) + float(hd[2]) * 0.5, hy + 3, str(hd[0]), TEXT)
		hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(12, hy) * u, Vector2(237, 19) * u), [2, 30, 32], [2, 17, 19])
		var from := 0 if li == 0 else 5
		var to := mini(ranks.size(), 5 if li == 0 else 9)
		var hl := UI.tex(CT + "ListCtrl_DF_Highlight")
		for k in range(from, to):
			var y := hy + 19 + (k - from) * 18.0
			var rr := Rect2(o + Vector2(13, y) * u, Vector2(235, 18) * u)
			if k - from == int(rank_sel[li]) and hl != null:
				ci.draw_texture_rect_region(hl, rr, Rect2(0, 0, 16, 15))
			hw.label(o, 18, y + 2, str(GRADES.get(int(ranks[k][0]), "")), TEXT)
			hw.label_c(o, 223.5, y + 2, str(ranks[k][1]), TEXT)
			_hit(rr, "rank_row", {"list": li, "i": k - from})


func _page_rank_edit(o: Vector2) -> void:
	for r in [Rect2(7, 8, 247, 25), Rect2(7, 38, 247, 114), Rect2(7, 157, 247, 81), Rect2(7, 243, 247, 97)]:
		_group(o, r)
	hw.label(o, 15, 14, "%s - Edit Privileges" % str(GRADES.get(edit_rank, "")), TEXT)
	_boxes(o, edit_mask, true)
	_button(o, Rect2(48, 343, 83, 27), "Apply", true, "rank_apply")
	_button(o, Rect2(131, 343, 83, 27), "Cancel", true, "rank_cancel")


func _page_war(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	hw.label(o, 15, 12, "Territory War Status", TEXT)
	_group(o, Rect2(7, 29, 247, 41))
	hw.label(o, 12, 35, "Territory Name", TEXT)
	hw.label(o, 100, 35, "Territory War", VALUE)
	hw.label(o, 12, 51, "War Status", TEXT)
	hw.label(o, 77, 51, "Territories are at peace.", VALUE)
	hw.label(o, 15, 77, "Clan War Status", TEXT)
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(5, 95) * u, Vector2(253, 248) * u), [9, 25, 32], [24, 33, 64])
	for i in 2:
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == war_tab else "Tab_DF_Tab_Unselected"))
		var p := o + Vector2(13 + 87 * i, 95) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(71, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(79, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, 13 + 87 * i + 43.5, 100, "Declared" if i == 0 else "Under Attack", TEXT if i == war_tab else Color8(163, 163, 163))
		_hit(Rect2(p, Vector2(87, 23) * u), "war_tab", {"i": i})
	_group(o, Rect2(10, 121, 243, 184))
	for hd in [["Clan War", 12, 149], ["Status", 161, 90]]:
		hw.split9(CT + "ListCTRL_DF_Title", Rect2(o + Vector2(float(hd[1]), 122) * u, Vector2(float(hd[2]), 19) * u),
			[4, 28, 32], [4, 12, 16])
		hw.label_c(o, float(hd[1]) + float(hd[2]) * 0.5, 125, str(hd[0]), TEXT)
	hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(11, 122) * u, Vector2(241, 19) * u), [2, 30, 32], [2, 17, 19])
	var list: Array = wars.get(war_tab, [])
	var hl := UI.tex(CT + "ListCtrl_DF_Highlight")
	for k in mini(list.size(), 9):
		var y := 141.0 + k * 18.0
		var rr := Rect2(o + Vector2(12, y) * u, Vector2(239, 18) * u)
		if str(list[k]) == war_sel and hl != null:
			ci.draw_texture_rect_region(hl, rr, Rect2(0, 0, 16, 15))
		hw.label(o, 16, y + 2, str(list[k]), TEXT)
		hw.label_c(o, 206, y + 2, "Declared" if war_tab == 0 else "Under Attack", VALUE)
		_hit(rr, "war_row", {"name": str(list[k])})
	if list.is_empty():
		hw.label_c(o, 131, 150, "None", Color8(120, 120, 120))
	var ok := war_sel != "" and can(P_WAR)
	if war_tab == 0:
		_button(o, Rect2(90, 309, 82, 27), "End War", ok, "war_end")
	else:
		_button(o, Rect2(8, 309, 82, 27), "Declare War", ok, "war_declare")
		_button(o, Rect2(90, 309, 82, 27), "End War", ok, "war_end")
		_button(o, Rect2(172, 309, 82, 27), "Next Page", false, "war_next")


func _page_crest(o: Vector2) -> void:
	_group(o, Rect2(7, 8, 247, 102))
	_group(o, Rect2(7, 113, 247, 102))
	hw.label(o, 13, 14, "Manage Clan Crest", TEXT)
	hw.label(o, 31, 38, "You can only register 16x12 pixel", TEXT)
	hw.label(o, 31, 54, "256 color bmp files.", TEXT)
	_button(o, Rect2(48, 78, 83, 27), "Set Crest", true, "set_crest")
	_button(o, Rect2(130, 78, 83, 27), "Delete Crest", int(clan.get("crest", 0)) > 0, "del_crest")
	var ct: Texture2D = crests.get("c%d" % int(clan.get("crest", 0)))
	if ct != null:
		hw.ci.draw_texture_rect_region(ct, Rect2(o + Vector2(207, 14) * hw.u, Vector2(32, 24) * hw.u), Rect2(0, 4, 16, 12))
	hw.label(o, 13, 119, "Manage Clan Insignia", TEXT)
	hw.label(o, 31, 143, "You may only register a 64 x 64", TEXT)
	hw.label(o, 31, 159, "pixel, 256-color BMP.", TEXT)
	_button(o, Rect2(48, 183, 83, 27), "Register", true, "set_insignia")
	_button(o, Rect2(130, 183, 83, 27), "Delete", int(me.get("large_crest", 0)) > 0, "del_insignia")
	var it: Texture2D = crests.get("i%d" % int(me.get("large_crest", 0)))
	if it != null:
		_group(o, Rect2(95, 226, 72, 72))
		hw.ci.draw_texture_rect(it, Rect2(o + Vector2(99, 230) * hw.u, Vector2(64, 64) * hw.u), false)


## The crest and insignia shown on Edit Crest: asked for once per id.
func _ask_crests() -> void:
	if _net == null:
		return
	var c := int(clan.get("crest", 0))
	if c > 0 and not crests.has("c%d" % c):
		crests["c%d" % c] = null
		_net.send_clan("get_crest", [c])
	var i := int(me.get("large_crest", 0))
	if i > 0 and not crests.has("i%d" % i):
		crests["i%d" % i] = null
		_net.send_clan("get_insignia", [i])


## A picture chosen for the crest or the insignia (main.gd's picker): made
## into the client's DDS and sent. The server answers with a message and the
## new crest id (PledgeShowInfoUpdate / UserInfo).
func picked(kind: String, img: Image) -> void:
	if _net == null:
		return
	if img == null or img.is_empty():
		dialog = {"kind": "notice", "text": "That picture could not be opened."}
		return
	if kind == "crest":
		_net.send_clan("set_crest", [Crest.encode(img, 16, 12, 16, 16)])
	else:
		_net.send_clan("set_insignia", [Crest.encode(img, 64, 64, 64, 64)])


func _page_hero(o: Vector2) -> void:
	_group(o, Rect2(7, 8, 247, 333))
	_title_panel(o, 5.0)


# ---------------------------------------------------------------- dialogs

func _dialog_rect(screen: Vector2, h: float) -> Rect2:
	var s: Vector2 = Vector2(260, h) * hw.u
	return Rect2(((screen - s) * 0.5).floor(), s)


func _draw_dialog(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var kind := str(dialog["kind"])
	ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var h := 104.0
	if kind == "text" or kind == "invite":
		h = 120.0
	elif kind == "ask":
		h = 118.0
	var r := _dialog_rect(screen, h)
	var o := r.position
	hw.split9(CT + ("Windows_DF_Drawer_Bg" if kind == "invite" else "Windows_DF_TooltipBG"), r,
		[4, 58, 64] if kind == "invite" else [4, 12, 16], [4, 58, 64] if kind == "invite" else [4, 12, 16])
	if kind == "invite":
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(9, 10) * u, Vector2(242, 72) * u), [2, 6, 8], [2, 6, 8])
		hw.label_c(o, 130, 18, "Select a Unit", TEXT)
		var names := []
		var values := []
		for t in _invite_units():
			names.append(str(units[t]["name"]))
			values.append(t)
		# The drop list opens inside the dialog, so it is drawn here, last.
		var was := combo
		_combo(o, Rect2(65, 48, 130, 17), "invite", names, values, invite_unit)
		_button(o, Rect2(47, 88, 82, 27), "Confirm", true, "d_ok")
		_button(o, Rect2(131, 88, 82, 27), "Cancel", true, "d_cancel")
		if was == "invite":
			_draw_combo_list(screen)
		return
	var lines := _wrap(str(dialog["text"]), 240.0)
	for k in mini(lines.size(), 4):
		hw.label_c(o, 130, 10 + k * 15, str(lines[k]), TEXT)
	var by := h - 32.0
	if kind == "text":
		var er := Rect2(o + Vector2(20, h - 58) * u, Vector2(220, 18) * u)
		ci.draw_rect(er, Color(0, 0, 0, 0.8))
		ci.draw_rect(er, Color8(176, 146, 92), false, maxf(1.0, roundf(u)))
		hw.label(o, 24, h - 56, text + ("|" if Time.get_ticks_msec() % 1000 < 500 else ""), TEXT)
		_hit(er, "d_type")
	if kind == "notice":
		_button(o, Rect2(90, by, 80, 24), "OK", true, "d_cancel")
	else:
		_button(o, Rect2(40, by, 80, 24), "Yes" if kind == "ask" else "OK", true, "d_ok")
		_button(o, Rect2(140, by, 80, 24), "No" if kind == "ask" else "Cancel", true, "d_cancel")


# ----------------------------------------------------------------- pieces

func _fit(s: String, width: float) -> String:
	var fs: int = hw.font.px(hw.u)
	if hw.font.width(s, fs) / hw.u <= width:
		return s
	var t := s
	while t.length() > 1 and hw.font.width(t + "..", fs) / hw.u > width:
		t = t.left(t.length() - 1)
	return t + ".."


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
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
