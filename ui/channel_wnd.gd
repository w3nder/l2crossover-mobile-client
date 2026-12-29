extends "res://ui/list_wnd.gd"
##
## The command channel: its parties with their leaders, a party's members
## (a tap), leaving it, and for its leader removing a party or ending it.
## Opened by the Command Channel action (56) without a player targeted.
## User commands 97 (the list), 96 (leave), 93 (end), D0:2D a party's
## members, D0:08 remove, chat type 16 to speak to all of it. As the browser
## client's channel.jsx.

var on := false                # we are in one
var leader := ""
var count := 0
var parties: Array = []        # [{name, oid, n}]
var sel := 0
var members = null             # the picked party's, [{name, oid, class_id}]


func _init() -> void:
	key = "channel"
	title = "Command Channel"
	W = 330.0
	H = 390.0


func _reset() -> void:
	on = false
	open = false
	input = {}
	leader = ""
	count = 0
	parties = []
	sel = 0
	members = null


func show_window() -> void:
	open = true
	_info()


func _info() -> void:
	if net != null:
		net.send_ints(0xB3, [97])


## An invitation: [text, seconds] for the Yes / No dialog.
func question(d: Dictionary) -> Array:
	return ["%s is inviting you to a command channel. Do you accept?" % d["name"], 15.0]


func on_confirm(_data: Variant, yes: bool) -> void:
	net.send_ex(0x07, [1 if yes else 0])


func on_event(what: String, d: Dictionary) -> void:
	match what:
		"open":
			on = true
			_info()
		"close":
			_reset()
		"info":
			on = true
			leader = str(d["leader"])
			count = int(d["count"])
			parties = d["parties"]
		"party":
			parties = parties.filter(func(p) -> bool: return int(p["oid"]) != int(d["oid"]))
			if int(d["mode"]) == 1:
				parties.append(d)
			elif sel == int(d["oid"]):
				sel = 0
				members = null
			count = 0
			for p in parties:
				count += int(p["n"])
		"members":
			members = d["list"]


func _party() -> Dictionary:
	for p in parties:
		if int(p["oid"]) == sel:
			return p
	return {}


func draw_body(_o: Vector2) -> void:
	label(14, 38, "Leader:", GREY)
	label(62, 38, leader, CAPTION)
	label(14, 54, "%d %s, %d members" % [parties.size(), "party" if parties.size() == 1 else "parties", count])
	var rows := []
	for p in parties:
		rows.append(p)
		if int(p["oid"]) == sel and members != null:
			rows.append_array(members)
	list(8, 74, W - 16, 270, rows.size(), 24.0, func(i: int, x: float, y: float, w: float) -> void:
		var r: Dictionary = rows[i]
		if r.has("class_id"):
			class_pic(int(r["class_id"]), x + 20, y + 4)
			label(x + 40, y + 5, str(r["name"]))
			label_r(x + w - 8, y + 5, class_text(int(r["class_id"])), GREY)
			return
		if int(r["oid"]) == sel:
			highlight(x, y, w, 23)
		label(x + 8, y + 5, str(r["name"]), CAPTION)
		label_r(x + w - 8, y + 5, str(int(r["n"])), GOLD)
		_hit(at(x, y, w, 24), "party", {"oid": int(r["oid"])}))
	var own := leader != "" and leader == my_name()
	var lead: bool = plates != null and plates.party.i_lead()
	var p := _party()
	var bs := []
	if lead:
		bs.append(["Say", "say", true])
	bs.append(["Refresh", "refresh", true])
	if own:
		bs.append(["Remove", "oust", not p.is_empty() and str(p["name"]) != my_name()])
		bs.append(["End it", "end", true])
	elif lead:
		bs.append(["Leave", "leave", true])
	var bw := 74.0
	var bx := (W - bs.size() * (bw + 4.0) + 4.0) * 0.5
	for b in bs:
		button(bx, 353, bw, 27, str(b[0]), str(b[1]), bool(b[2]))
		bx += bw + 4.0


func on_act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"party":
			members = null
			sel = 0 if sel == int(a["oid"]) else int(a["oid"])
			if sel != 0:
				net.send_ex(0x2D, [sel])
		"say":
			return ask_text("say", "Say to the whole command channel", "", 100)
		"refresh":
			_info()
		"oust":
			var p := _party()
			if not p.is_empty():
				net.send_ex_name(0x08, str(p["name"]))
		"end":
			net.send_ints(0xB3, [93])
		"leave":
			net.send_ints(0xB3, [96])
	return {}


func on_text(_field: String, text: String) -> void:
	if text != "":
		net.send_say(text, 16)
