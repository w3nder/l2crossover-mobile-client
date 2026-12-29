extends "res://ui/list_wnd.gd"
##
## The Olympiad: the matches to watch (D0:88 -> ExReceiveOlympiad FE:D4; a
## tap watches one), the "Watching a match" bar with its Leave (D0:29) while
## the server says we only look on (ExOlympiadMode 3), the fighters' bars
## (ExOlympiadUserInfo, drawn by ui/duel_wnd.gd in the opponents' place) and
## a match's result. As the browser client's arena.jsx.

const KIND := {-1: "Team", 1: "Free", 2: "Class"}

var games: Array = []          # [{at, kind, state, a, b}]
var listing := false           # the match list is open
var mode := 0
var fighters: Array = []       # as duel_wnd.gd's rows
var result := {}
var _bar_hits: Array = []


func _init() -> void:
	key = "olympiad"
	title = "Olympiad Matches"
	W = 340.0
	H = 376.0


func show_window() -> void:
	listing = true
	open = true
	scroll = 0.0
	if net != null:
		# Our own standing in the chat, and the list.
		net.send_ints(0xB3, [109])
		net.send_ex(0x88)


## The result first, then the list behind it.
func close() -> void:
	if not result.is_empty():
		result = {}
	else:
		listing = false
	scroll = 0.0
	open = listing


func on_event(what: String, d: Dictionary) -> void:
	match what:
		"list":
			games = d["list"]
			listing = true
			open = true
		"mode":
			mode = int(d["mode"])
			if mode == 0:
				fighters = []
		"user":
			for i in fighters.size():
				if int(fighters[i]["oid"]) == int(d["oid"]):
					fighters[i] = d
					return
			fighters.append(d)
		"end":
			fighters = []
		"result":
			result = d
			scroll = 0.0
			open = true


## The fighters' rows beside us (not our own).
func opponents() -> Array:
	var id := my_id()
	return fighters.filter(func(f) -> bool: return int(f["oid"]) != id)


func draw(screen: Vector2) -> void:
	title = "Olympiad Matches" if result.is_empty() else "Olympiad Result"
	super.draw(screen)


func draw_body(_o: Vector2) -> void:
	if result.is_empty():
		_draw_games()
	else:
		_draw_result()


func _draw_games() -> void:
	list(8, 36, W - 16, 298, games.size(), 34.0, func(i: int, x: float, y: float, w: float) -> void:
		var g: Dictionary = games[i]
		label_r(x + 24, y + 3, str(int(g["at"]) + 1), GOLD)
		label(x + 32, y + 3, fit("%s - %s" % [g["a"], g["b"]], w - 40), TEXT)
		label(x + 32, y + 18, str(KIND.get(int(g["kind"]), "")), GREY)
		var playing := int(g["state"]) == 2
		label_r(x + w - 6, y + 18, "Playing" if playing else "Standby", GREEN if playing else GREY)
		_hit(at(x, y, w, 34), "watch", {"n": int(g["at"])}))
	if games.is_empty():
		nothing(8, 36, W - 16, "There are no matches now.")
	button(W * 0.5 - 96, 341, 92, 27, "Refresh", "refresh")
	button(W * 0.5 + 4, 341, 92, 27, "Close", "close")


func _draw_result() -> void:
	label_c(W * 0.5, 40, "The match ended in a tie." if bool(result["tie"]) else "%s has won the match." % result["winner"], GREEN)
	var rows: Array = (result["win"] as Array) + (result["lose"] as Array)
	list(8, 60, W - 16, 274, rows.size(), 34.0, func(i: int, x: float, y: float, w: float) -> void:
		var f: Dictionary = rows[i]
		class_pic(int(f["class_id"]), x + 5, y + 8)
		label(x + 26, y + 3, str(f["name"]), CAPTION)
		label(x + 26, y + 18, str(f["clan"]), GREY)
		label_r(x + w - 6, y + 3, "%s damage" % _commas(int(f["damage"])), TEXT)
		label_r(x + w - 6, y + 18, "%d (%s%d) points" % [int(f["points"]), "+" if int(f["diff"]) > 0 else "", int(f["diff"])], GOLD))
	button(W * 0.5 - 46, 341, 92, 27, "Close", "close")


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


func on_act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"watch":
			listing = false
			open = not result.is_empty()
			send("_olympiad?command=move_op_field&field=%d" % (int(a["n"]) + 1))
		"refresh":
			net.send_ex(0x88)
		"leave":
			net.send_ex(0x29)
	return {}


## The bar over the world while we watch; nameplates.gd draws it under the
## target window (`top`), beside the radar. Returns its hits.
func draw_watch(screen: Vector2, top: float, radar: Rect2) -> Array:
	_bar_hits = []
	if mode != 3:
		return _bar_hits
	var u: float = hw.u
	var r := Rect2(Vector2((screen.x - 210.0 * u) * 0.5, top + 6.0 * u).floor(), Vector2(210, 36) * u)
	if radar.has_area() and radar.intersects(r):
		r.position.x = maxf(radar.position.x - r.size.x - 4.0 * u, 0.0)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	hw.label(r.position, 14, 11, "Watching a match", CAPTION)
	var b := Rect2(r.position + Vector2(130, 5) * u, Vector2(72, 26) * u)
	hw.split9(CT + "Button_DF", b, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 166, 11, "Leave", CAPTION)
	_bar_hits = [[r, {"kind": "rw", "w": key, "id": "swallow"}], [b.grow(4.0 * u), {"kind": "rw", "w": key, "id": "leave"}]]
	return _bar_hits
