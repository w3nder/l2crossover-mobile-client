extends "res://ui/list_wnd.gd"
##
## Sieges: the castles with their owners and siege dates (the System Menu's
## Siege Information: D0:3C -> ExShowCastleInfo FE:14), and one siege
## (SiegeInfo 0xC9, sent by the castle's NPC): its clans on both sides
## (0xAB -> 0xCA, 0xAC -> 0xCB), joining and leaving for the clan's leader
## (0xAD), setting the time for the owner (0xAF). As the browser client's
## arena.jsx.

const CASTLES := {1: "Gludio", 2: "Dion", 3: "Giran", 4: "Oren", 5: "Aden", 6: "Innadril", 7: "Goddard",
	8: "Rune", 9: "Schuttgart"}
const DAYS := ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
const MONTHS := ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const KINDS := ["", "Owner", "Waiting", "Approved"]

var castles: Array = []        # [{id, owner, tax, date}]
var info := {}                 # the siege looked at
var sides := [[], []]          # attackers, defenders
var sel := 0
var time_i := -1               # the time picked in info.times


func _init() -> void:
	key = "siege"
	title = "Siege Information"
	W = 346.0
	H = 400.0


## A unix time as this device's clock shows it.
static func when(s: int) -> String:
	if s <= 0:
		return "Not set"
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var d := Time.get_datetime_dict_from_unix_time(s + bias * 60)
	return "%s %d %s %02d:%02d" % [DAYS[int(d["weekday"])], int(d["day"]), MONTHS[int(d["month"])],
		int(d["hour"]), int(d["minute"])]


static func place(id: int) -> String:
	return "%s Castle" % CASTLES[id] if CASTLES.has(id) else "Clan hall %d" % id


func show_window() -> void:
	open = true
	info = {}
	sel = 0
	scroll = 0.0
	if net != null:
		net.send_ex(0x3C)


func on_event(what: String, d: Dictionary) -> void:
	match what:
		"castles":
			castles = d["list"]
		"info":
			open = true
			info = d
			tab = 0
			scroll = 0.0
			time_i = -1
			sides = [[], []]
			_ask_sides()
		"attackers", "defenders":
			if not info.is_empty() and int(info["id"]) == int(d["id"]):
				sides[0 if what == "attackers" else 1] = d["list"]


func _ask_sides() -> void:
	if net == null or info.is_empty():
		return
	net.send_ints(0xAB, [int(info["id"])])
	if CASTLES.has(int(info["id"])):
		net.send_ints(0xAC, [int(info["id"])])


func _leader() -> bool:
	return plates != null and plates.clan.leader()


func draw(screen: Vector2) -> void:
	title = "Siege Information" if info.is_empty() else place(int(info["id"]))
	super.draw(screen)


func draw_body(_o: Vector2) -> void:
	if info.is_empty():
		_draw_castles()
	else:
		_draw_siege()


func _draw_castles() -> void:
	list(8, 36, W - 16, 322, castles.size(), 35.0, func(i: int, x: float, y: float, w: float) -> void:
		var c: Dictionary = castles[i]
		if int(c["id"]) == sel:
			highlight(x, y, w, 34)
		label(x + 8, y + 3, str(CASTLES.get(int(c["id"]), "Castle %d" % int(c["id"]))), CAPTION)
		label_r(x + w - 6, y + 3, when(int(c["date"])), TEXT if int(c["date"]) > 0 else DIM)
		var who := str(c["owner"])
		label(x + 8, y + 18, "%s, tax %d%%" % [who if who != "" else "no owner", int(c["tax"])], GREY)
		_hit(at(x, y, w, 35), "castle", {"i": int(c["id"])}))
	if castles.is_empty():
		nothing(8, 36, W - 16, "Loading...")
	button(W * 0.5 - 45, 364, 90, 27, "Close", "close")


func _draw_siege() -> void:
	var owner := str(info["owner"])
	var line := "Owner: %s" % (owner if owner != "" else "none")
	if str(info["leader"]) != "":
		line += " (%s)" % info["leader"]
	if str(info["ally"]) != "":
		line += ", alliance %s" % info["ally"]
	label(14, 37, fit(line, W - 28))
	label(14, 53, "Siege: %s" % when(int(info["date"])), CAPTION)
	var y0 := 72.0
	var times: Array = info["times"]
	if not times.is_empty():
		button(12, 71, 26, 22, "<", "time_step", true, {"d": -1})
		hw.split9(CT + "GroupBox_DF_Text", at(42, 72, 180, 20), [2, 6, 8], [2, 6, 8])
		label_c(132, 75, "Set the time" if time_i < 0 else when(int(times[time_i])), DIM if time_i < 0 else TEXT)
		button(226, 71, 26, 22, ">", "time_step", true, {"d": 1})
		button(262, 71, 70, 22, "Set", "time_set", time_i >= 0)
		y0 = 98.0
	tab_page(5, y0 + 22, W - 10, 338.0 - y0)
	tabs(12, y0, ["Attackers (%d)" % (sides[0] as Array).size(), "Defenders (%d)" % (sides[1] as Array).size()], 112.0)
	var rows: Array = sides[clampi(tab, 0, 1)]
	list(10, y0 + 28, W - 20, 326.0 - y0, rows.size(), 34.0, func(i: int, x: float, y: float, w: float) -> void:
		var c: Dictionary = rows[i]
		label(x + 8, y + 3, str(c["name"]), CAPTION)
		if int(c["kind"]) > 0 and int(c["kind"]) < KINDS.size():
			label_r(x + w - 6, y + 3, KINDS[int(c["kind"])], GREEN if int(c["kind"]) == 3 else GOLD)
		label(x + 8, y + 18, fit(str(c["leader"]) + (", " + str(c["ally"]) if str(c["ally"]) != "" else ""), w - 16), GREY))
	if rows.is_empty():
		nothing(10, y0 + 28, W - 20, "No clans.")
	button(10, 366, 104, 27, "Defend" if tab == 1 else "Attack", "join", _leader())
	button(121, 366, 104, 27, "Withdraw", "withdraw", _leader())
	button(232, 366, 104, 27, "Castles", "castles")


func on_act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"castle":
			sel = int(a["i"])
		"castles":
			info = {}
			scroll = 0.0
			net.send_ex(0x3C)
		"time_step":
			var n: int = (info["times"] as Array).size()
			time_i = posmod(time_i + 1 + int(a["d"]), n + 1) - 1
		"time_set":
			if time_i >= 0:
				net.send_ints(0xAF, [int(info["id"]), int(info["times"][time_i])])
		"join", "withdraw":
			net.send_ints(0xAD, [int(info["id"]), 1 if tab == 0 else 0, 1 if str(a["id"]) == "join" else 0])
			# The lists as they are after it.
			if world != null:
				world.get_tree().create_timer(0.6).timeout.connect(_ask_sides)
	return {}
