extends "res://ui/list_wnd.gd"
##
## Party matching (the System Menu's Party Matching, action 11): the party
## rooms and those waiting, a room of our own made or changed, the room we
## are in with its members. 0x7F list, 0x80 save, 0x81 enter, D0:0A close,
## D0:0B leave, D0:09 remove, D0:31 the waiting ones, D0:25 done looking,
## D0:30 the answer to an invitation. As the browser client's social.jsx.

const LOOT := ["Finders Keepers", "Random", "Random including spoil", "By Turn", "By Turn including spoil"]
const ROLE := ["", "Room leader", "In the party"]
const FIELDS := {"title": ["The room's title", 40], "min": ["The lowest level", 2], "max": ["The highest level", 2]}

var rooms: Array = []          # [{id, title, at, min, max, most, owner, n}]
var all := true
var room := {}                 # the one we are in
var members: Array = []        # [{oid, name, class_id, level, at, kind}]
var waiting: Array = []        # [{name, class_id, level}]
var sel := 0
var edit := {}                 # the room being made or changed
var _again := -10000


func _init() -> void:
	key = "match"
	title = "Party Matching"
	W = 350.0
	H = 400.0


## An invitation: [text, seconds] for the Yes / No dialog.
func question(d: Dictionary) -> Array:
	return ["%s has invited you to a party room. Do you wish to enter?" % d["name"], 10.0]


func on_confirm(_data: Variant, yes: bool) -> void:
	net.send_ex(0x30, [1 if yes else 0])


func on_event(what: String, d: Dictionary) -> void:
	match what:
		"rooms":
			rooms = d["list"]
			room = {}
		"room":
			room = d
			open = true
			edit = {}
		"members":
			members = d["list"]
			# One who enters is not in the list that comes with it.
			var now := Time.get_ticks_msec()
			if not room.is_empty() and _index(my_id()) < 0 and now - _again > 2000 and world != null:
				_again = now
				world.get_tree().create_timer(0.6).timeout.connect(func() -> void:
					if not room.is_empty():
						_list(true))
		"member":
			var i := _index(int(d["oid"]))
			if int(d["mode"]) == 2:
				if i >= 0:
					members.remove_at(i)
			elif i >= 0:
				members[i] = d
			else:
				members.append(d)
		"close":
			room = {}
			members = []
			edit = {}
			if open:
				refresh()
		"waiting":
			waiting = d["list"]


func _index(oid: int) -> int:
	for i in members.size():
		if int(members[i]["oid"]) == oid:
			return i
	return -1


func _list(every: bool) -> void:
	net.send_ints(0x7F, [1, 0, 1 if every else 0])


func refresh() -> void:
	if net == null:
		return
	if room.is_empty() and tab == 1:
		net.send_ex(0x31, [1, 1, 99, 1])
	else:
		_list(all)


func show_window() -> void:
	open = true
	scroll = 0.0
	refresh()


func close() -> void:
	open = false
	input = {}
	if room.is_empty() and net != null:
		net.send_ex(0x25)


func _own() -> bool:
	var i := _index(my_id())
	return i >= 0 and int(members[i]["kind"]) == 1


func _level() -> int:
	return int(world.me.get("level", 1)) if world != null else 1


func draw(screen: Vector2) -> void:
	title = "Party Matching" if room.is_empty() else "Party Room"
	super.draw(screen)


func draw_body(_o: Vector2) -> void:
	_area = Rect2()
	if not edit.is_empty():
		_draw_edit()
	elif not room.is_empty():
		_draw_room()
	else:
		_draw_rooms()


func _draw_rooms() -> void:
	tab_page(5, 58, W - 10, 300)
	tabs(12, 36, ["Rooms", "Waiting"], 70.0)
	if tab == 0:
		checkbox(W - 104, 41, all, "All levels", "all")
		list(10, 64, W - 20, 288, rooms.size(), 34.0, func(i: int, x: float, y: float, w: float) -> void:
			var r: Dictionary = rooms[i]
			if int(r["id"]) == sel:
				highlight(x, y, w, 33)
			label(x + 8, y + 3, fit(str(r["title"]), w - 58), CAPTION)
			label_r(x + w - 6, y + 3, "%d/%d" % [int(r["n"]), int(r["most"])], GOLD)
			label(x + 8, y + 18, str(r["owner"]), GREY)
			label_r(x + w - 6, y + 18, "Lv %d-%d" % [int(r["min"]), int(r["max"])], GREY)
			_hit(at(x, y, w, 34), "pick", {"oid": int(r["id"])}))
		if rooms.is_empty():
			nothing(10, 64, W - 20, "There are no party rooms.")
	else:
		list(10, 64, W - 20, 288, waiting.size(), 22.0, func(i: int, x: float, y: float, w: float) -> void:
			var m: Dictionary = waiting[i]
			class_pic(int(m["class_id"]), x + 5, y + 3)
			label(x + 26, y + 4, str(m["name"]))
			label_r(x + w - 34, y + 4, class_text(int(m["class_id"])), GREY)
			label_r(x + w - 6, y + 4, str(int(m["level"])), GOLD))
		if waiting.is_empty():
			nothing(10, 64, W - 20, "Nobody is waiting for a party.")
	var picked := false
	for r in rooms:
		picked = picked or int(r["id"]) == sel
	button(10, 364, 110, 27, "Make a room", "make")
	button(125, 364, 104, 27, "Enter", "enter", picked and tab == 0)
	button(234, 364, 106, 27, "Refresh", "refresh")


func _draw_room() -> void:
	label(14, 37, fit(str(room["title"]), W - 28), CAPTION)
	var loot := clampi(int(room["loot"]), 0, LOOT.size() - 1)
	label(14, 53, "Level %d - %d, %s" % [int(room["min"]), int(room["max"]), LOOT[loot]], GREY)
	label(14, 72, "Members (%d/%d)" % [members.size(), int(room["most"])])
	list(8, 88, W - 16, 268, members.size(), 22.0, func(i: int, x: float, y: float, w: float) -> void:
		var m: Dictionary = members[i]
		if int(m["oid"]) == sel:
			highlight(x, y, w, 21)
		class_pic(int(m["class_id"]), x + 5, y + 3)
		label(x + 26, y + 4, str(m["name"]))
		label_r(x + w - 34, y + 4, ROLE[clampi(int(m["kind"]), 0, 2)], GREY)
		label_r(x + w - 6, y + 4, str(int(m["level"])), GOLD)
		_hit(at(x, y, w, 22), "pick", {"oid": int(m["oid"])}))
	if not _own():
		button(W * 0.5 - 50, 364, 100, 27, "Leave", "leave")
		return
	var i := _index(sel)
	var other := i >= 0 and sel != my_id()
	button(8, 364, 80, 27, "Change", "change")
	button(92, 364, 80, 27, "Remove", "oust", other)
	button(176, 364, 80, 27, "To party", "invite", other and int(members[i]["kind"]) == 0)
	button(260, 364, 82, 27, "Close room", "dismiss")


func _draw_edit() -> void:
	box(8, 38, W - 16, 316)
	var y := 52.0
	for f in [["title", "Title"], ["min", "Lowest level"], ["max", "Highest level"]]:
		label(20, y + 4, str(f[1]))
		var r := at(130, y, 196, 24)
		hw.split9(CT + "GroupBox_DF_Text", r, [2, 6, 8], [2, 6, 8])
		label(138, y + 5, fit(str(edit[f[0]]), 180), TEXT)
		_hit(r, "field", {"f": f[0]})
		y += 40.0
	for f in [["most", "Most members", str(int(edit["most"]))], ["loot", "Looting", LOOT[clampi(int(edit["loot"]), 0, 4)]]]:
		label(20, y + 4, str(f[1]))
		button(130, y - 1, 26, 26, "<", "step", true, {"f": f[0], "d": -1})
		hw.split9(CT + "GroupBox_DF_Text", at(160, y, 136, 24), [2, 6, 8], [2, 6, 8])
		label_c(228, y + 5, fit(str(f[2]), 132))
		button(300, y - 1, 26, 26, ">", "step", true, {"f": f[0], "d": 1})
		y += 40.0
	var ok: bool = str(edit["title"]).strip_edges() != "" and int(edit["min"]) >= 1 and int(edit["max"]) >= int(edit["min"])
	button(W * 0.5 - 96, 364, 92, 27, "OK", "save", ok)
	button(W * 0.5 + 4, 364, 92, 27, "Cancel", "cancel")


func on_act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"tab", "refresh":
			refresh()
		"all":
			all = not all
			refresh()
		"pick":
			sel = int(a["oid"])
		"make":
			edit = {"id": 0, "title": "Looking for a party", "min": maxi(1, _level() - 10), "max": mini(99, _level() + 10),
				"most": 9, "loot": 0}
		"enter":
			net.send_ints(0x81, [sel, 0, 0, 0])
		"change":
			edit = room.duplicate()
		"cancel":
			edit = {}
		"field":
			var f := str(a["f"])
			return ask_text(f, str(FIELDS[f][0]), str(edit[f]), int(FIELDS[f][1]))
		"step":
			if str(a["f"]) == "most":
				edit["most"] = clampi(int(edit["most"]) + int(a["d"]), 2, 12)
			else:
				edit["loot"] = posmod(int(edit["loot"]) + int(a["d"]), LOOT.size())
		"save":
			net.send_match_save(int(edit["id"]), int(edit["most"]), int(edit["min"]), int(edit["max"]), int(edit["loot"]),
				str(edit["title"]).strip_edges())
			edit = {}
		"oust":
			net.send_ex(0x09, [sel])
		"invite":
			var i := _index(sel)
			if i >= 0:
				net.send_client_action("invite", 0, str(members[i]["name"]))
		"dismiss":
			net.send_ex(0x0A, [int(room["id"]), 0])
		"leave":
			net.send_ex(0x0B, [int(room["id"]), 0])
	return {}


func on_text(field: String, text: String) -> void:
	if edit.is_empty():
		return
	edit[field] = text if field == "title" else text.to_int()
