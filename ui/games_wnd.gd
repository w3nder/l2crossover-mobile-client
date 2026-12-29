extends "res://ui/rwnd.gd"
##
## Games: the desktop's ChessWnd (Ultralight view 210, GamesHost.jsx) - one
## window, two games, the SERVER decides which one shows:
##   chess  - lobby of open boards, the 5 s countdown, the 8x8 board, the end
##            screen (ChessManager.java / ChessBoard.java, window.l2chess);
##   dusk   - Night of Dusk, the social-deduction event (DuskNightManager /
##            DuskNightBoard, window.l2dusk).
## Boot (GamesHost): _bbsdusk;hello, again after 500 ms, and chess when no
## l2dusk came within 1.5 s. l2dusk {v:"off"} hands the window back to chess.
##
## No forfeit by accident: the window's X asks first when a chess game, a
## countdown or an own lobby board is at stake (then sends exit), and
## L2CR_CLOSE_CHESS closes it without sending anything back.
##
## Test flags: --games-test=create (opens a chess board), --games-test=join
## (joins the first open board), --games-test=dusk (enters Night of Dusk),
## --games-test=help (the Dusk rules page).

const Kit := preload("res://ui/games/kit.gd")

const LIGHT := Color8(184, 164, 136)
const DARK := Color8(122, 92, 66)
const SEL := Color8(232, 193, 75)
const PINK := Color8(224, 112, 143)
const NIGHT_BG := Color8(20, 19, 31, 230)
const DAY_BG := Color8(60, 50, 26, 230)
const MID_BG := Color8(30, 29, 44, 230)
const PIECES := {"K": "white_king", "Q": "white_queen", "R": "white_rook", "B": "white_bishop",
	"N": "white_knight", "P": "white_pawn", "k": "black_king", "q": "black_queen",
	"r": "black_rook", "b": "black_bishop", "n": "black_knight", "p": "black_pawn"}
const ROLES := {
	"gh": ["Ghost Hunter", "GH", "Killer. Each night, choose a victim with your partner."],
	"aw": ["Abyss Walker", "AW", "Killer. Each night, choose a victim with your partner. The Inspector knows you."],
	"in": ["Inspector", "IN", "You know the Abyss Walker. Lead the circle to him."],
	"mm": ["Merchant of Mammon", "MM", "You know both killers. They do not know you. Speak with care."],
	"bi": ["Bishop", "BI", "Each night, protect one player. Never the same one twice in a row."],
	"pk": ["Phoenix Knight", "PK", "You survive the first night attack against you."],
	"ci": ["Citizen", "CI", "Find the killers by talking and voting."],
}
const DEFAULT_CFG := {"min": 7, "max": 14, "day": 180, "runoff": 45, "night": 45, "pk": 10, "bi": 12,
	"reveal": 0, "pen": 30, "cancel": 5, "part": 50, "win": 100, "cap": 3, "hwid": 1}
const TEST_SEATS := 9
const REASONS := {"king": "The king has fallen.", "left": "Your opponent left the game.",
	"frozen": "No legal moves remain.", "error": "The game could not continue."}

var plates = null
var mode := "boot"              # boot | chess | dusk
var _boot_ms := 0
var _boot_retried := false
# chess
var cs: Dictionary = {"v": "loading"}
var sel := -1
var targets: Array = []
var _count_s := 0
var _count_at := 0
var _chess_got := false
var _chess_ask_ms := 0
# dusk
var ds: Variant = null
var _dusk_at := 0
var help := false
# shared
var note := ""
var _note_until := 0
var _test_done := false
# farm check (retail server, FarmCheck.java / FarmCheck.jsx): drag the shape into
# the outline of the same shape. The server draws both pictures and keeps the
# answer; this only moves the shape and sends the drag path.
const FC_PIECE := 64.0          # shape picture size in board pixels (FarmCheck.java PIECE_IMG)
const FC_SAMPLE_MS := 12
const FC_MAX_POINTS := 150
const FC_MIN_MOVE := 12.0
const FC_X := 10.0              # board top-left in window pixels
const FC_Y := 96.0
var fc: Dictionary = {}         # the last check push
var _fc_buf := {}               # window.l2fcimg / l2fcpc, sent in pieces before the push
var _fc_board: Texture2D = null
var _fc_board_src := ""
var _fc_piece: Texture2D = null
var _fc_end_ms := 0
var _fc_pos := Vector2.ZERO     # shape centre, board pixels
var _fc_grab := Vector2.ZERO
var _fc_drag := false
var _fc_t0 := 0
var _fc_last := 0
var _fc_path: Array = []
var _fc_locked := false


func _init() -> void:
	key = "games"
	title = "Chess"
	W = 420.0
	H = 480.0
	ul_ids = [210]
	menu_label = "Chess / Night of Dusk"


# ------------------------------------------------------------- lifecycle

func show_window() -> void:
	if open:
		return
	open = true
	mode = "boot"
	_boot_ms = Time.get_ticks_msec()
	_boot_retried = false
	help = false
	scroll = 0.0
	send("_bbsdusk;hello")


func _raise() -> void:
	if plates != null:
		plates.raise("rw:" + key)


## Closed by the server (L2CR_CLOSE_CHESS) or after the user's choice:
## nothing more is sent.
func close() -> void:
	super.close()
	cs = {"v": "loading"}
	sel = -1
	targets = []
	_chess_got = false
	help = false
	mode = "boot"
	fc = {}
	_fc_drag = false
	_fc_board = null
	_fc_board_src = ""


func _at_stake() -> bool:
	var v := str(cs.get("v", ""))
	return v == "game" or v == "count" or (v == "lobby" and Kit.flag(cs.get("mine", 0)))


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_CHESS":
			if not open:
				show_window()
			_raise()
			return true
		"L2CR_CLOSE_CHESS":
			if open:
				close()
			return true
	return false


static var _fc_re: RegEx = null


## The farm check's pictures arrive as plain assignments before its push
## (window.l2fcimg='' then window.l2fcimg+='...' pieces: a client packet holds
## at most 32 KB); everything else is a normal page call.
func on_ul(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 7:
		var js := str(ev.get("str", ""))
		if js.begins_with("window.l2fc"):
			if _fc_re == null:
				_fc_re = RegEx.new()
				_fc_re.compile(r"(?s)^window\.(l2fc[a-z]+)\s*(\+?=)\s*'(.*)'\s*;?\s*$")
			var m := _fc_re.search(js)
			if m != null:
				var k := m.get_string(1)
				_fc_buf[k] = (str(_fc_buf.get(k, "")) if m.get_string(2) == "+=" else "") + m.get_string(3)
			return
	super.on_ul(ev)


func on_call(name: String, arg: Variant) -> void:
	if not (arg is Dictionary):
		return
	var d: Dictionary = arg
	var v := str(d.get("v", ""))
	if Kit.arg("games-test") != "" and v != "mv":
		print("[games] %s %s" % [name, JSON.stringify(d).left(160)])
	if name == "l2farmcheck":
		_on_farm(d)
		return
	if name == "l2dusk":
		if v == "note":
			_flash(str(d.get("m", "")))
			return
		if v == "off":
			if str(d.get("note", "")) != "" and d.get("note") != null:
				_flash(str(d["note"]))
			ds = null
			help = false
			if mode != "chess" and open:
				_to_chess()
			return
		var phase_changed: bool = not (ds is Dictionary) or str(ds.get("v", "")) != v
		ds = d
		_dusk_at = Time.get_ticks_msec()
		if mode != "dusk":
			scroll = 0.0
		if phase_changed:
			scroll = 0.0 if mode != "dusk" else scroll
		mode = "dusk"
		title = "Night of Dusk"
		_test_dusk()
		return
	if name == "l2chess":
		_chess_got = true
		if v == "mv":
			targets = d.get("t", []) if d.get("t") is Array else []
			return
		if v == "note":
			_flash(str(d.get("m", "")))
			return
		if v == "count":
			_count_s = Kit.num(d.get("s", 5))
			_count_at = Time.get_ticks_msec()
		sel = -1
		targets = []
		cs = d
		_test_chess()


func _on_farm(d: Dictionary) -> void:
	if str(d.get("v", "")) != "check":
		# off (passed, failed): the server closes the window with L2CR_CLOSE_CHESS too.
		fc = {}
		_fc_drag = false
		if open:
			close()
		return
	fc = d
	_fc_end_ms = Time.get_ticks_msec() + Kit.num(d.get("left", 0)) * 1000
	# The same board again (the server answers the window's hello with the check it
	# already sent): only the clock and the texts change - a drag in progress stays.
	var src := str(_fc_buf.get("l2fcimg", ""))
	if src != _fc_board_src or _fc_board == null:
		_fc_board_src = src
		_fc_board = _fc_texture(src)
		_fc_piece = _fc_texture(str(_fc_buf.get("l2fcpc", "")))
		_fc_pos = Vector2(Kit.num(d.get("px", 0)), Kit.num(d.get("py", 0)))
		_fc_drag = false
		_fc_locked = false
		_fc_path = []
	mode = "farm"
	title = "Farm Check"
	scroll = 0.0
	if not open:
		show_window()
		mode = "farm"
	_raise()


## A "data:image/png;base64,..." picture -> texture (null when broken).
static func _fc_texture(uri: String) -> Texture2D:
	var comma := uri.find(",")
	if comma < 0:
		return null
	var img := Image.new()
	if img.load_png_from_buffer(Marshalls.base64_to_raw(uri.substr(comma + 1))) != OK:
		return null
	return ImageTexture.create_from_image(img)


## Board pixels -> window pixels scale (the board is drawn to the window's width).
func _fc_scale() -> float:
	return (W - 2.0 * FC_X) / maxf(1.0, float(Kit.num(fc.get("w", 440))))


func _fc_board_xy(win: Vector2) -> Vector2:
	return (win - Vector2(FC_X, FC_Y)) / _fc_scale()


func _fc_clamp(b: Vector2) -> Vector2:
	var h := FC_PIECE * 0.5
	return Vector2(clampf(roundf(b.x), h, Kit.num(fc.get("w", 440)) - h),
		clampf(roundf(b.y), h, Kit.num(fc.get("h", 250)) - h))


func drag_area() -> Rect2:
	if mode != "farm" or fc.is_empty():
		return Rect2()
	var s := _fc_scale()
	return Rect2(FC_X, FC_Y, Kit.num(fc.get("w", 440)) * s, Kit.num(fc.get("h", 250)) * s)


func drag_begin(win: Vector2) -> bool:
	if mode != "farm" or fc.is_empty() or _fc_locked:
		return false
	var b := _fc_board_xy(win)
	if b.distance_to(_fc_pos) > FC_PIECE * 0.6:
		return false
	_fc_drag = true
	_fc_grab = b - _fc_pos
	_fc_t0 = Time.get_ticks_msec()
	_fc_last = 0
	_fc_path = [[0, int(_fc_pos.x), int(_fc_pos.y)]]
	return true


func drag_move(win: Vector2) -> void:
	if not _fc_drag:
		return
	_fc_pos = _fc_clamp(_fc_board_xy(win) - _fc_grab)
	var t := Time.get_ticks_msec() - _fc_t0
	if t - _fc_last >= FC_SAMPLE_MS:
		_fc_path.append([t, int(_fc_pos.x), int(_fc_pos.y)])
		_fc_last = t


func drag_end(win: Vector2) -> void:
	if not _fc_drag:
		return
	_fc_drag = false
	_fc_pos = _fc_clamp(_fc_board_xy(win) - _fc_grab)
	_fc_path.append([Time.get_ticks_msec() - _fc_t0, int(_fc_pos.x), int(_fc_pos.y)])
	var start := Vector2(Kit.num(fc.get("px", 0)), Kit.num(fc.get("py", 0)))
	if _fc_pos.distance_to(start) < FC_MIN_MOVE:
		# A touch, not a drop: the shape goes back.
		_fc_pos = start
		return
	_fc_locked = true
	var pts := _fc_path
	if pts.size() > FC_MAX_POINTS:
		var thin: Array = []
		var step := float(pts.size() - 1) / float(FC_MAX_POINTS - 1)
		for i in FC_MAX_POINTS:
			thin.append(pts[int(roundf(i * step))])
		pts = thin
	var parts := PackedStringArray()
	for p in pts:
		parts.append("%d,%d,%d" % [p[0], p[1], p[2]])
	send("_bbsfarmcheck;drop;" + "|".join(parts))


func _draw_farm() -> void:
	label_c(W * 0.5, 40, "Are you there?", SEL)
	label_c(W * 0.5, 62, fit("Drag the coloured shape into the outline of the same shape.", W - 20), DIM)
	var s := _fc_scale()
	var bw := Kit.num(fc.get("w", 440)) * s
	var bh := Kit.num(fc.get("h", 250)) * s
	Kit.fill(self, FC_X - 1, FC_Y - 1, bw + 2, bh + 2, Color8(58, 61, 82))
	Kit.fill(self, FC_X, FC_Y, bw, bh, Color8(24, 25, 36))
	Kit.tex_at(self, _fc_board, FC_X, FC_Y, bw, bh)
	var ps := FC_PIECE * s
	Kit.tex_at(self, _fc_piece, FC_X + _fc_pos.x * s - ps * 0.5, FC_Y + _fc_pos.y * s - ps * 0.5, ps, ps)
	var y := FC_Y + bh + 16
	var left := maxi(0, int(ceil((_fc_end_ms - Time.get_ticks_msec()) / 1000.0)))
	label_c(W * 0.5, y, "Time left  %d:%02d" % [left / 60, left % 60], SEL)
	var n := str(fc.get("note", ""))
	if n != "":
		Kit.fill(self, 10, y + 24, W - 20, 22, SEL)
		label_c(W * 0.5, y + 27, fit(n, W - 30), Color8(21, 22, 31))
	var tries := Kit.num(fc.get("tries", 0))
	label_c(W * 0.5, y + 58, fit("%d %s left. No answer in time, or every attempt wrong: jail." % [tries, "attempt" if tries == 1 else "attempts"], W - 20), DIM)


func _to_chess() -> void:
	mode = "chess"
	title = "Chess"
	scroll = 0.0
	_chess_got = false
	_chess_ask_ms = Time.get_ticks_msec()
	send("_bbschess;refresh")


func _flash(text: String) -> void:
	note = text
	_note_until = Time.get_ticks_msec() + 4000


var _test_moves := 0


func _test_chess() -> void:
	var t := Kit.arg("games-test")
	# In a game: one pawn push per turn (e-pawn, then d-pawn...), 2 moves each.
	if (t == "create" or t == "join") and str(cs.get("v", "")) == "game" and _test_moves < 2 			and str(cs.get("turn", "")) == str(cs.get("you", "")) and world != null:
		var white := str(cs.get("you", "")) == "w"
		var from: int = ([12, 11] if white else [52, 51])[_test_moves]
		_test_moves += 1
		world.get_tree().create_timer(1.5).timeout.connect(func() -> void:
			_tap_square(from)
			world.get_tree().create_timer(1.0).timeout.connect(func() -> void:
				if not targets.is_empty():
					_tap_square(int(targets[targets.size() - 1]))
				Kit.test_shot(world, "move%d" % _test_moves, 2.5)))
		return
	if _test_done or str(cs.get("v", "")) != "lobby":
		return
	if t == "create":
		_test_done = true
		if not Kit.flag(cs.get("mine", 0)):
			send("_bbschess;create")
	elif t == "join":
		for b in cs.get("boards", []):
			if b is Dictionary and not Kit.flag(b.get("own", 0)):
				_test_done = true
				send("_bbschess;join;" + str(Kit.num(b["id"])))
				return
	elif t == "dusk" or t == "help":
		_test_done = true
		send("_bbsdusk;enter")


var _dusk_shots := 0


func _test_dusk() -> void:
	var t := Kit.arg("games-test")
	if (t == "help" or t == "dusk") and _dusk_shots == 0:
		_dusk_shots = 1
		Kit.test_shot(world, "dusk", 2.0)
		if t == "help":
			world.get_tree().create_timer(3.0).timeout.connect(func() -> void:
				help = true
				Kit.test_shot(world, "help", 1.0))


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	if mode == "dusk" and ds is Dictionary:
		if help:
			return Rect2(10, 64, W - 20, H - 64 - 50)
		if str(ds.get("v", "")) == "lobby":
			return Rect2(18, 150, W - 36, H - 150 - 140)
		return Rect2(10, _dusk_list_y(), W - 20, H - _dusk_list_y() - 50)
	if mode == "chess" and str(cs.get("v", "")) == "lobby":
		return Rect2(14, 112, W - 28, H - 112 - 56)
	return Rect2()


func draw_body(_o2: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if mode == "boot":
		if not _boot_retried and now - _boot_ms > 500:
			_boot_retried = true
			send("_bbsdusk;hello")
		if now - _boot_ms > 1500:
			_to_chess()
		else:
			label_c(W * 0.5, H * 0.5 - 10, "Connecting...", DIM)
			return
	if mode == "chess":
		# Ask again (1 s apart) until the first chess payload lands.
		if not _chess_got and now - _chess_ask_ms > 1000:
			_chess_ask_ms = now
			send("_bbschess;refresh")
		_draw_chess()
	elif mode == "dusk":
		_draw_dusk()
	elif mode == "farm":
		_draw_farm()
	if note != "" and now < _note_until:
		Kit.fill(self, 6, 62, W - 12, 20, Color8(232, 193, 75, 235))
		label_c(W * 0.5, 65, fit(note, W - 24), Color8(21, 22, 31))
	elif note != "":
		note = ""


# ----------------------------------------------------------------- chess

func _draw_chess() -> void:
	var v := str(cs.get("v", "loading"))
	button(10, 36, 110, 22, "Night of Dusk", "dusk_enter", v != "game" and v != "count")
	if v == "game":
		label_r(W - 12, 40, "You play " + ("White" if str(cs.get("you", "")) == "w" else "Black"), GOLD)
	var status := ""
	match v:
		"loading":
			label_c(W * 0.5, H * 0.5 - 10, "Connecting...", DIM)
		"lobby":
			status = "Lobby - anyone can join an open board."
			_draw_lobby()
		"count":
			status = "Starting..."
			var left := maxi(0, _count_s - int((Time.get_ticks_msec() - _count_at) / 1000))
			label_c(W * 0.5, 120, "Match found!", YELLOW)
			label_c(W * 0.5, 144, "You play %s vs %s" % ["White" if str(cs.get("you", "")) == "w" else "Black",
				str(cs.get("opp", ""))], TEXT)
			Kit.big_c(self, W * 0.5, 180, str(left), SEL, 4)
			label_c(W * 0.5, 250, "Teleporting to the board...", GREY)
		"game":
			_draw_board()
			var yours := str(cs.get("turn", "")) == str(cs.get("you", ""))
			status = "%s vs %s
%s (%s)" % [str(cs.get("wname", "")), str(cs.get("bname", "")),
				"Your move" if yours else "Opponent's move", "White" if str(cs.get("turn", "")) == "w" else "Black"]
		"end":
			status = "Game over."
			var you := str(cs.get("you", ""))
			var won := str(cs.get("win", "")) == you
			Kit.big_c(self, W * 0.5, 130, ("VICTORY" if won else "DEFEAT") if you != "" else "Game over",
				SEL if won else RED, 3)
			label_c(W * 0.5, 190, "%s wins. %s" % ["White" if str(cs.get("win", "")) == "w" else "Black",
				str(REASONS.get(str(cs.get("reason", "")), ""))], TEXT)
			label_c(W * 0.5, 212, "Returning shortly...", GREY)
	# Footer: status + Exit Game.
	box(8, H - 46, W - 16, 38)
	var sl := status.split("
")
	var gold := v == "game" and str(cs.get("turn", "")) == str(cs.get("you", ""))
	if sl.size() > 1:
		label(16, H - 42, fit(sl[0], W - 136), GREY)
		label(16, H - 27, fit(sl[1], W - 136), GOLD if gold else GREY)
	else:
		label(16, H - 34, fit(status, W - 136), GREY)
	Kit.button_red(self, W - 112, H - 40, 98, 26, "Exit Game", "exit")


func _draw_lobby() -> void:
	if Kit.flag(cs.get("mine", 0)):
		label(16, 72, "Your board is open - waiting for an opponent...", YELLOW)
		button(W - 104, 90, 90, 24, "Cancel", "cancel")
	else:
		button(W * 0.5 - 80, 72, 160, 30, "Create a Board", "create")
	var area := scroll_area()
	box(area.position.x - 4, area.position.y - 4, area.size.x + 8, area.size.y + 8)
	var boards: Array = cs.get("boards", []) if cs.get("boards") is Array else []
	if boards.is_empty():
		scroll_max = 0.0
		label_c(W * 0.5, area.position.y + 40, "No open boards.", DIM)
		label_c(W * 0.5, area.position.y + 58, "Create one and wait for a challenger.", DIM)
		return
	var rh := 34.0
	scroll_max = maxf(boards.size() * rh - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in boards.size():
		var y := area.position.y + i * rh - scroll
		if not visible_row(y, area.position.y, area.end.y, rh):
			continue
		var b = boards[i]
		if not (b is Dictionary):
			continue
		var own := Kit.flag(b.get("own", 0))
		if i % 2 == 0:
			Kit.fill(self, area.position.x, y, area.size.x, rh, Color(1, 1, 1, 0.04))
		label(area.position.x + 8, y + 10, fit(str(b.get("name", "")) + (" (you)" if own else ""), area.size.x - 110),
			YELLOW if own else TEXT)
		if not own:
			button(area.end.x - 86, y + 4, 78, 26, "Join", "join", true, {"bid": Kit.num(b.get("id", 0))})
	Kit.scrollbar(self, area, boards.size() * rh)


func _board_geom() -> Array:
	var side := minf(W - 24, H - 66 - 56)
	var cell := floorf(side / 8.0)
	side = cell * 8.0
	return [(W - side) * 0.5, 64.0, cell]


func _draw_board() -> void:
	var g := _board_geom()
	var bx: float = g[0]
	var by: float = g[1]
	var cell: float = g[2]
	var flip := str(cs.get("you", "")) == "b"
	var board := str(cs.get("board", ""))
	Kit.fill(self, bx - 3, by - 3, cell * 8 + 6, cell * 8 + 6, Color8(40, 30, 22))
	for r in range(7, -1, -1):
		var rank := 7 - r if flip else r
		for f in 8:
			var file := 7 - f if flip else f
			var sq := rank * 8 + file
			var x := bx + f * cell
			var y := by + (7 - r) * cell
			var light := (rank + file) % 2 == 1
			Kit.fill(self, x, y, cell, cell, LIGHT if light else DARK)
			var piece := board.substr(sq, 1) if sq < board.length() else "."
			if PIECES.has(piece):
				Kit.tex_at(self, Kit.png(PIECES[piece]), x + 1, y + 1, cell - 2, cell - 2)
			var is_target := targets.has(sq) or targets.has(float(sq))
			if is_target and piece == ".":
				hw.ci.draw_circle(_o + Vector2(x + cell * 0.5, y + cell * 0.5) * hw.u, cell * 0.14 * hw.u,
					Color(0.1, 0.1, 0.1, 0.55))
			elif is_target:
				hw.ci.draw_arc(_o + Vector2(x + cell * 0.5, y + cell * 0.5) * hw.u, cell * 0.44 * hw.u, 0.0, TAU,
					32, Color(0.1, 0.1, 0.1, 0.6), 3.0 * hw.u)
			if sq == sel:
				hw.ci.draw_rect(at(x + 1, y + 1, cell - 2, cell - 2), SEL, false, 3.0 * hw.u)
			_hit(at(x, y, cell, cell), "sq", {"sq": sq})
	# File / rank letters on the board's edge.
	for i in 8:
		var file_i := 7 - i if flip else i
		var rank_i := i if flip else 7 - i
		label(bx + i * cell + cell - 9, by + cell * 8 - 13, "abcdefgh"[file_i], Color(0, 0, 0, 0.55))
		label(bx + 2, by + i * cell + 1, str(rank_i + 1), Color(0, 0, 0, 0.55))


func _tap_square(sq: int) -> void:
	if str(cs.get("v", "")) != "game":
		return
	if str(cs.get("turn", "")) != str(cs.get("you", "")):
		sel = -1
		targets = []
		return
	if (targets.has(sq) or targets.has(float(sq))) and sel >= 0:
		send("_bbschess;move;%d;%d" % [sel, sq])
		sel = -1
		targets = []
		return
	var board := str(cs.get("board", ""))
	var piece := board.substr(sq, 1) if sq < board.length() else "."
	var mine := piece != "." and ((str(cs.get("you", "")) == "w") == (piece == piece.to_upper()))
	if mine:
		sel = sq
		targets = []
		send("_bbschess;moves;%d" % sq)
	else:
		sel = -1
		targets = []


# ------------------------------------------------------------------ dusk

func _cfg() -> Dictionary:
	if ds is Dictionary and ds.get("cfg") is Dictionary:
		var c: Dictionary = DEFAULT_CFG.duplicate()
		c.merge(ds["cfg"], true)
		return c
	return DEFAULT_CFG


func _left_ms() -> float:
	if not (ds is Dictionary):
		return 0.0
	return maxf(0.0, float(Kit.num(ds.get("left", 0))) - float(Time.get_ticks_msec() - _dusk_at))


static func _phase_label(phase: String, day: int) -> String:
	match phase:
		"lobby": return "Lobby"
		"night": return "Night"
		"day": return "Day %d" % day
		"runoff": return "Second vote"
		"verdict": return "Verdict"
		"dawn": return "Dawn"
		"end": return "Game over"
	return ""


static func _span(s: int) -> String:
	return ("%d min" % (s / 60)) if s >= 60 and s % 60 == 0 else ("%d s" % s)


func _players() -> Array:
	return ds.get("pl", []) if ds is Dictionary and ds.get("pl") is Array else []


func _name_of(id: int) -> String:
	for p in _players():
		if p is Dictionary and Kit.num(p.get("id", 0)) == id:
			return str(p.get("n", ""))
	return ""


func _draw_dusk() -> void:
	if not (ds is Dictionary):
		return
	var phase := str(ds.get("v", ""))
	var night := phase == "night"
	var dayish := phase == "day" or phase == "runoff" or phase == "dawn"
	# Header strip: the phase colour, the title, How to play, the clock.
	Kit.fill(self, 6, 34, W - 12, 26, NIGHT_BG if night else (DAY_BG if dayish else MID_BG))
	var head := "How to play" if help else ("Night of Dusk" + (" (test)" if Kit.flag(ds.get("test", 0)) else ""))
	label(14, 40, head, CAPTION)
	if not help:
		button(14 + text_w(head) + 10, 36, 86, 22, "How to play", "help")
	var left := _left_ms()
	var clock := Kit.clock(left) if phase != "lobby" or Kit.num(ds.get("left", 0)) > 0 else ""
	label_r(W - 14, 40, clock, SEL)
	label_r(W - 20 - text_w(clock), 40, _phase_label(phase, Kit.num(ds.get("day", 0))), GREY)
	if help:
		_draw_help()
	elif phase == "lobby":
		_draw_dusk_lobby()
	else:
		_draw_dusk_game()


func _draw_dusk_lobby() -> void:
	var y := 66.0
	for l in self.wrap("Two killers hide in the circle. Every night they turn one player to stone. Every day the circle talks and votes one player out. Find them before they outnumber you.", W - 36):
		label(18, y, l, GREY)
		y += 15
	var names: Array = ds.get("names", []) if ds.get("names") is Array else []
	var mn := Kit.num(ds.get("min", 7))
	var waiting := "All arenas are in use. The next game starts when one is free." if Kit.flag(ds.get("busy", 0)) \
		else ("Starting in " + Kit.clock(_left_ms()) if Kit.num(ds.get("left", 0)) > 0
		else "Waiting for %d more." % maxi(0, mn - names.size()))
	y += 4
	for l in self.wrap("Registered %d of %d (%d needed). %s" % [names.size(), Kit.num(ds.get("max", 14)), mn, waiting], W - 36):
		label(18, y, l, TEXT)
		y += 15
	var area := scroll_area()
	box(area.position.x - 4, area.position.y - 4, area.size.x + 8, area.size.y + 8)
	if names.is_empty():
		scroll_max = 0.0
		label_c(W * 0.5, area.position.y + 30, "Nobody has registered yet.", DIM)
	else:
		var rh := 20.0
		scroll_max = maxf(names.size() * rh - area.size.y, 0.0)
		scroll = clampf(scroll, 0.0, scroll_max)
		for i in names.size():
			var ry := area.position.y + i * rh - scroll
			if visible_row(ry, area.position.y, area.end.y, rh):
				label(area.position.x + 8, ry + 3, fit(str(names[i]), area.size.x - 16), TEXT)
		Kit.scrollbar(self, area, names.size() * rh)
	var reg := Kit.flag(ds.get("reg", 0))
	var pen := Kit.num(ds.get("pen", 0))
	var blocked := "Night of Dusk is closed." if not Kit.flag(ds.get("on", 0)) \
		else ("You left a game. You can register again in %d min." % (pen / 60000 + 1) if pen > 0 else "")
	var by := area.end.y + 12
	var gm := Kit.flag(ds.get("gm", 0))
	var bx := W * 0.5 - (130 if gm else 70)
	if reg:
		button(bx, by, 140, 30, "Unregister", "dn", true, {"cmd": "unregister"})
	else:
		button(bx, by, 140, 30, "Register", "dn", blocked == "", {"cmd": "register"})
	if gm:
		button(bx + 150, by, 110, 30, "Test game", "dn", true, {"cmd": "test;%d" % TEST_SEATS})
	if blocked != "":
		label_c(W * 0.5, by + 36, blocked, PINK)
	# Footer.
	box(8, H - 46, W - 16, 38)
	var fx := W - 14
	Kit.button_red(self, fx - 80, H - 40, 80, 26, "Close", "dn", {"cmd": "close"})
	fx -= 86
	if not reg:
		button(fx - 80, H - 40, 80, 26, "Chess", "dn", true, {"cmd": "tochess"})
		fx -= 86
	label(16, H - 34, fit("You are registered. The window opens when the game starts." if reg
		else ("One character per computer." if Kit.flag(_cfg().get("hwid", 1)) else ""), fx - 24), GREY)


func _dusk_list_y() -> float:
	if not (ds is Dictionary):
		return 64.0
	return 66.0 + (52.0 if str(ds.get("v", "")) == "end" else 92.0)


func _draw_dusk_game() -> void:
	var phase := str(ds.get("v", ""))
	var players := _players()
	var me: Dictionary = ds.get("me", {}) if ds.get("me") is Dictionary else {"id": 0, "a": 0, "r": "ci", "side": "dawn"}
	var my_id := Kit.num(me.get("id", 0))
	var my_role := str(me.get("r", "ci"))
	var role: Array = ROLES.get(my_role, ROLES["ci"])
	var know: Array = ds.get("know", []) if ds.get("know") is Array else []
	var known := {}
	for k in know:
		if k is Dictionary:
			known[Kit.num(k.get("id", 0))] = str(k.get("r", ""))
	var alive := Kit.flag(me.get("a", 0))
	var ended := phase == "end"
	var night := phase == "night"
	var votes: Array = ds.get("votes", []) if ds.get("votes") is Array else []
	var voters := {}
	var my_vote := 0
	for vv in votes:
		if vv is Array and vv.size() >= 2:
			var tid := Kit.num(vv[1])
			if not voters.has(tid):
				voters[tid] = []
			(voters[tid] as Array).append(_name_of(Kit.num(vv[0])))
			if Kit.num(vv[0]) == my_id:
				my_vote = tid
	var locked_ids: Array = ds.get("locked", []) if ds.get("locked") is Array else []
	var locked := locked_ids.has(my_id) or locked_ids.has(float(my_id))
	var cands: Array = ds.get("cands", []) if ds.get("cands") is Array else []
	var voting := (phase == "day" or phase == "runoff") and alive
	var act := str(ds.get("act", ""))
	var pick := Kit.num(ds.get("pick", 0))
	var mate_pick := Kit.num(ds.get("matePick", 0))
	var y := 64.0
	if ended:
		var win := str(ds.get("win", "none"))
		var won := win != "none" and win == str(me.get("side", ""))
		var t := "The Lords of Dawn win" if win == "dawn" else ("The Revolutionaries of Dusk win" if win == "dusk" else "The game was called off")
		var sub := ""
		if win == "none":
			sub = "Too many players left before the first vote." if str(ds.get("reason", "")) == "cancel" else "The game could not continue."
		elif Kit.flag(ds.get("test", 0)):
			sub = "Test game: no rewards."
		elif Kit.flag(ds.get("capped", 0)):
			sub = "You reached today's limit of rewarded games."
		elif Kit.num(ds.get("reward", 0)) > 0:
			sub = ("Victory. " if won else "Defeat. ") + "You receive %d Champion's Coins." % Kit.num(ds.get("reward", 0))
		else:
			sub = "Victory." if won else "Defeat."
		box(8, y, W - 16, 48)
		Kit.big_c(self, W * 0.5, y + 4, t, PINK if win == "dusk" else SEL, 1)
		label_c(W * 0.5, y + 26, sub, GREY)
	else:
		var dusk_side := str(me.get("side", "")) == "dusk"
		Kit.fill(self, 8, y, W - 16, 64, Color8(38, 23, 34, 220) if dusk_side else Color8(26, 27, 39, 220))
		label(16, y + 4, str(role[0]), PINK if dusk_side else SEL)
		label(22 + text_w(str(role[0])), y + 4, ("Revolutionaries of Dusk" if dusk_side else "Lords of Dawn")
			+ ("" if alive else " - turned to stone"), DIM)
		label(16, y + 22, fit(str(role[2]), W - 32), GREY)
		var kn := PackedStringArray()
		for k in know:
			if k is Dictionary:
				var kr: Array = ROLES.get(str(k.get("r", "")), ["", "", ""])
				kn.append("%s: %s" % [kr[0], _name_of(Kit.num(k.get("id", 0)))])
		label(16, y + 40, fit(", ".join(kn), W - 32), PINK)
		# The banner line.
		var banner := ""
		if night and Kit.flag(ds.get("first", 0)):
			banner = "The first night. Nobody dies. Learn your role."
		elif night and not alive:
			banner = "Night. The circle sleeps."
		elif night and act == "kill":
			banner = "Agreed. The victim is chosen." if pick != 0 and pick == mate_pick else "Choose a victim. Your partner sees your choice."
		elif night and act == "protect":
			banner = ("You watch over " + _name_of(pick) + ".") if pick != 0 else "Choose a player to protect."
		elif night:
			banner = "Night. You are asleep."
		elif phase == "day":
			banner = ("Day %d. The circle votes." % Kit.num(ds.get("day", 0))) if not alive \
				else ("Your vote is locked." if locked else "Day %d. Talk in chat, then vote." % Kit.num(ds.get("day", 0)))
		elif phase == "runoff":
			var cn := PackedStringArray()
			for c in cands:
				cn.append(_name_of(Kit.num(c)))
			banner = "Tied. Vote again: " + " or ".join(cn) + "."
		elif phase == "verdict":
			var out := Kit.num(ds.get("out", 0))
			banner = (_name_of(out) + " is cast out of the circle.") if out != 0 \
				else ("Tied again. Nobody is cast out." if Kit.flag(ds.get("tie", 0)) else "Nobody voted. Nobody is cast out.")
		elif phase == "dawn":
			var victim := Kit.num(ds.get("victim", 0))
			banner = "You were struck in the night and rose from the ashes." if Kit.flag(ds.get("rose", 0)) \
				else ((_name_of(victim) + " was found turned to stone.") if victim != 0
				else ("A blade struck in the night, but nobody fell." if Kit.flag(ds.get("attack", 0)) else "The night was quiet."))
		header(8, y + 68, W - 16)
		label(16, y + 71, fit(banner, W - 32), CAPTION)
	# Player rows.
	var area := scroll_area()
	var rows: Array = []        # [player, height, info lines, info colour, action]
	var total := 0.0
	for p in players:
		if not (p is Dictionary):
			continue
		var pid := Kit.num(p.get("id", 0))
		var mine := pid == my_id
		var p_alive := Kit.flag(p.get("a", 0))
		var shown := str(p.get("r", "")) if str(p.get("r", "")) != "" and p.get("r") != null \
			else str(known.get(pid, my_role if mine else ""))
		var list: Array = voters.get(pid, [])
		var ballot := ("%d  %s" % [list.size(), ", ".join(PackedStringArray(list))]) if not list.is_empty() else ""
		var info := ""
		var ic := DIM
		var action := {}
		var hl := false
		if phase == "verdict":
			var fate := "" if p_alive else ("cast out" if pid == Kit.num(ds.get("out", 0)) else ("left the circle" if Kit.flag(p.get("x", 0)) else "turned to stone"))
			info = (fate + " - " + ballot if fate != "" else ballot) if ballot != "" else fate
			hl = pid == Kit.num(ds.get("out", 0))
		elif not p_alive:
			info = "left the circle" if Kit.flag(p.get("x", 0)) else "turned to stone"
		elif phase == "day" or phase == "runoff":
			info = ballot
			ic = TEXT
			var allowed := voting and not locked and not mine and (phase == "day" or cands.has(pid) or cands.has(float(pid)))
			if my_vote == pid:
				action = {"label": "Voted", "on": false}
			elif allowed:
				action = {"label": "Vote", "cmd": "vote;%d" % pid}
		elif night and alive and act == "kill":
			var is_mine := pick == pid
			var is_mate := mate_pick == pid
			if is_mine or is_mate:
				hl = true
				info = "both of you" if is_mine and is_mate else ("your choice" if is_mine else "your partner's choice")
				ic = PINK
			if not (shown == "gh" or shown == "aw") and not is_mine:
				action = {"label": "Choose", "cmd": "pick;%d" % pid, "red": true}
		elif night and alive and act == "protect":
			if pick == pid:
				info = "under your protection"
				ic = SEL
			elif Kit.num(ds.get("ban", 0)) == pid:
				info = "protected last night"
			else:
				action = {"label": "Protect", "cmd": "protect;%d" % pid}
		var lines: PackedStringArray = self.wrap(info, W - 20 - 180 - 80) if info != "" else PackedStringArray()
		if lines.size() > 3:
			lines = lines.slice(0, 3)
		var h := maxf(34.0, 10.0 + lines.size() * 14.0)
		rows.append([p, h, lines, ic, action, mine, p_alive, shown, hl])
		total += h
	scroll_max = maxf(total - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	var ry := area.position.y - scroll
	for r in rows:
		var h: float = r[1]
		if ry >= area.position.y - 0.5 and ry + h <= area.end.y + 0.5:
			_dusk_row(r, ry, h, area)
		ry += h
	Kit.scrollbar(self, area, total)
	# Footer.
	var status := ""
	if ended:
		status = "Returning shortly..."
	elif not alive:
		status = "You watch in silence. Only the fallen hear you."
	elif voting:
		status = ("You voted for %s." % _name_of(my_vote)) if my_vote != 0 else "You have not voted."
	elif night:
		status = "Only your partner hears you at night." if my_role == "gh" or my_role == "aw" else "Nobody hears you at night."
	box(8, H - 46, W - 16, 38)
	var fx := W - 14 - 80
	Kit.button_red(self, fx, H - 40, 80, 26, "Leave", "dn_leave", {"risky": alive and not ended})
	if voting and my_vote != 0 and not locked:
		fx -= 96
		button(fx, H - 40, 90, 26, "Lock vote", "dn", true, {"cmd": "lock"})
	label(16, H - 34, fit(status, fx - 24), SEL if voting and my_vote != 0 else GREY)


func _dusk_row(r: Array, y: float, h: float, area: Rect2) -> void:
	var p: Dictionary = r[0]
	var mine: bool = r[5]
	var p_alive: bool = r[6]
	var shown: String = r[7]
	if r[8]:
		Kit.fill(self, area.position.x, y, area.size.x, h - 1, Color8(51, 32, 43, 220))
	elif mine:
		Kit.fill(self, area.position.x, y, area.size.x, h - 1, Color8(29, 31, 46, 200))
	Kit.fill(self, area.position.x, y + h - 1, area.size.x, 1, Color8(40, 40, 52, 200))
	var x := area.position.x + 6
	label(x, y + (h - 13) * 0.5, fit(str(p.get("n", "")) + (" (you)" if mine else ""), 132), TEXT if p_alive else OFF)
	if shown != "" and ROLES.has(shown):
		label(x + 140, y + (h - 13) * 0.5, str(ROLES[shown][1]), PINK if shown == "gh" or shown == "aw" else SEL)
	var lines: PackedStringArray = r[2]
	var ly := y + (h - lines.size() * 14.0) * 0.5
	for l in lines:
		label(x + 174, ly, l, r[3])
		ly += 14
	var action: Dictionary = r[4]
	if not action.is_empty():
		var bx := area.end.x - 80
		var by := y + (h - 26) * 0.5
		if not bool(action.get("on", true)):
			button(bx, by, 72, 26, str(action["label"]), "none", false)
		elif bool(action.get("red", false)):
			Kit.button_red(self, bx, by, 72, 26, str(action["label"]), "dn", {"cmd": str(action["cmd"])})
		else:
			button(bx, by, 72, 26, str(action["label"]), "dn", true, {"cmd": str(action["cmd"])})


func _help_lines() -> Array:
	var c := _cfg()
	var out: Array = []
	out.append(["h", "The goal"])
	out.append(["p", "Two players in the circle are killers: the Revolutionaries of Dusk. Everyone else belongs to the Lords of Dawn. Nobody knows who is who."])
	out.append(["li", "The Lords of Dawn win when both killers are out of the game."])
	out.append(["li", "The killers win when they are as many as the other living players."])
	out.append(["h", "How a game runs"])
	out.append(["li", "First night. You learn your role. Nobody dies."])
	out.append(["li", "Day (%s). Talk in general chat, then vote in this window. The player with the most votes is cast out." % _span(Kit.num(c["day"]))])
	out.append(["li", "Night (%s). The killers choose a victim. At dawn the victim is found turned to stone." % _span(Kit.num(c["night"]))])
	out.append(["li", "Day and night repeat until one side wins."])
	out.append(["p", "You sit in the circle for the whole game. You cannot move, fight or use items."])
	out.append(["h", "Voting"])
	out.append(["li", "Press Vote next to a name. You can change your vote until you press Lock vote."])
	out.append(["li", "Every vote is public. Everyone sees who voted for whom, and the result is written in chat."])
	out.append(["li", "On a tie there is a second vote (%s) between the tied players. If it is tied again, nobody is cast out." % _span(Kit.num(c["runoff"]))])
	out.append(["li", "The day ends early when every living player has locked a vote."])
	out.append(["li", "If you do not vote on two days in a row, you are removed as a leaver."])
	out.append(["h", "Roles"])
	out.append(["li", "Ghost Hunter - killer. Only his partner and the Merchant know him."])
	out.append(["li", "Abyss Walker - killer. The Inspector knows him too."])
	out.append(["li", "Inspector - knows who the Abyss Walker is."])
	out.append(["li", "Merchant of Mammon - knows both killers. They do not know him, so a careless word makes him the next victim."])
	if Kit.num(c["pk"]) > 0:
		out.append(["li", "Phoenix Knight (from %d players) - survives the first night attack against him. A vote still removes him." % Kit.num(c["pk"])])
	if Kit.num(c["bi"]) > 0:
		out.append(["li", "Bishop (from %d players) - protects one player each night, himself included. Never the same player two nights in a row." % Kit.num(c["bi"])])
	out.append(["li", "Citizen - knows nothing. Listens, argues, votes."])
	out.append(["p", "Your role and what it knows are shown at the top of the window. Known killers are marked GH and AW in the list."])
	out.append(["h", "The killers at night"])
	out.append(["li", "Both killers press Choose and see each other's choice."])
	out.append(["li", "If they do not agree when the night ends, the Ghost Hunter's choice counts."])
	out.append(["li", "Killers cannot choose each other."])
	out.append(["h", "Chat"])
	out.append(["li", "Day: general chat reaches the whole circle."])
	out.append(["li", "Night: only the killers can talk, and only to each other."])
	out.append(["li", "Removed players talk only among themselves."])
	out.append(["li", "Whisper, party, clan, alliance, shout, trade and the Messenger are blocked during a game."])
	out.append(["h", "Removed players"])
	out.append(["li", "They turn to stone and stay in the circle. They watch, but cannot vote."])
	out.append(["li", "Their role is shown as soon as they are removed." if Kit.flag(c["reveal"]) else "Their role stays hidden until the game ends."])
	out.append(["li", "They may leave at any time without penalty, and still get their reward if they are online when the game ends."])
	out.append(["h", "Leaving"])
	out.append(["li", "Leaving while alive (Leave button, logout or disconnect) removes you from the game and earns no reward."])
	if Kit.num(c["pen"]) > 0:
		out.append(["li", "After that you cannot register for %d min." % Kit.num(c["pen"])])
	out.append(["li", "If fewer than %d players are alive before the first vote is counted, the game is called off." % Kit.num(c["cancel"])])
	out.append(["h", "Rewards"])
	if Kit.num(c["part"]) > 0:
		out.append(["li", "%d Champion's Coins for playing." % Kit.num(c["part"])])
	if Kit.num(c["win"]) > 0:
		out.append(["li", "%d Champion's Coins for the winning side." % Kit.num(c["win"])])
	if Kit.num(c["cap"]) > 0:
		out.append(["li", "At most %d rewarded games a day, per account and per computer. Further games are for fun." % Kit.num(c["cap"])])
	out.append(["li", "A game that is called off gives no reward."])
	out.append(["h", "Joining"])
	out.append(["li", "%d to %d players. The countdown starts when %d have registered." % [Kit.num(c["min"]), Kit.num(c["max"]), Kit.num(c["min"])]])
	if Kit.flag(c["hwid"]):
		out.append(["li", "One character per computer."])
	return out


func _draw_help() -> void:
	var area := scroll_area()
	var y := area.position.y + 2 - scroll
	var total := 4.0
	for e in _help_lines():
		var kind: String = e[0]
		if kind == "h":
			y += 6
			total += 6
			if y >= area.position.y - 1 and y + 15 <= area.end.y:
				label(18, y, str(e[1]), SEL)
				Kit.fill(self, 18, y + 15, W - 46, 1, Color8(60, 60, 75))
			y += 19
			total += 19
			continue
		var indent := 30.0 if kind == "li" else 18.0
		var lines: PackedStringArray = self.wrap(str(e[1]), W - 30 - indent)
		for i in lines.size():
			if y >= area.position.y - 1 and y + 15 <= area.end.y:
				if kind == "li" and i == 0:
					label(indent - 9, y, "-", GREY)
				label(indent, y, lines[i], TEXT)
			y += 15
			total += 15
		y += 2
		total += 2
	scroll_max = maxf(total - area.size.y, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	Kit.scrollbar(self, area, total)
	box(8, H - 46, W - 16, 38)
	var phase := str(ds.get("v", "")) if ds is Dictionary else ""
	if phase != "lobby" and phase != "end":
		label(16, H - 34, "The game goes on while you read.", GREY)
	button(W - 94, H - 40, 80, 26, "Back", "help_back")


# ------------------------------------------------------------------ taps

func act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "close":
		# The frame's X: never a silent forfeit.
		if mode == "chess" and _at_stake():
			return {"confirm": [_exit_text(), "exit"]}
		if mode == "dusk" or mode == "farm":
			# Closed during a farm check: the server opens it again.
			send("_bbsdusk;closed")
		close()
		return {"keyboard": false}
	return super.act(a)


func _exit_text() -> String:
	var v := str(cs.get("v", ""))
	if v == "game" or v == "count":
		return "Exit Game? Exiting now ENDS the game: you forfeit, the arena closes for both players."
	return "Exit Game? Exiting removes your open board from the lobby."


func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"dusk_enter":
			send("_bbsdusk;enter")
		"create":
			send("_bbschess;create")
		"cancel":
			send("_bbschess;cancel")
		"join":
			send("_bbschess;join;%d" % int(a.get("bid", 0)))
		"sq":
			_tap_square(int(a.get("sq", -1)))
		"exit":
			if _at_stake():
				return {"confirm": [_exit_text(), "exit"]}
			send("_bbschess;exit")
		"help":
			help = true
			scroll = 0.0
		"help_back":
			help = false
			scroll = 0.0
		"dn":
			send("_bbsdusk;" + str(a.get("cmd", "")))
		"dn_leave":
			if bool(a.get("risky", false)):
				return {"confirm": ["Leave the game? You are still alive. Leaving now removes you from the game, earns no reward, and blocks registration for a while.", "dusk_leave"]}
			send("_bbsdusk;leave")
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes:
		return
	match str(data):
		"exit":
			sel = -1
			targets = []
			send("_bbschess;exit")
		"dusk_leave":
			send("_bbsdusk;leave")
