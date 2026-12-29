extends Control
##
## The front door, dressed like the desktop client: the animated Freya
## artwork (MonIcaLobby.login1-96, 24 fps, as a Theora loop) behind the
## Lineage II logo, the small ID / Password window, the column of extra
## buttons in the corner and the dark bar along the bottom; then the server list. The
## character screen is the 3D lobby (main.tscn with --lobby, lobby.gd),
## which this hands over to once the account's characters arrive. Net
## (net/net.gd, an autoload) does the talking.
##
## Any command-line argument for the world (run.ps1 -Tile, -Shot, ...)
## skips straight to main.tscn, so desktop test runs work as before; pass
## --login to see this screen anyway. --autologin=account:password[:server]
## drives the whole flow without input and prints each step (a headless
## test of the protocol): it creates a character when the account has none
## and stops at the character list, or with --auto-enter goes on through
## the lobby into the world. --host=<address> overrides the saved server
## address; --login-shot=<dir> saves a PNG of each screen.

const UI := preload("res://ui/l2ui.gd")
const BG_VIDEO := "res://tiles/lobby/login_bg.ogv"
const BG_STILL := "res://tiles/lobby/login_bg.jpg"
const LoadingScreen := preload("res://ui/loading_screen.gd")

var u := 1
var _bg: Control = null
var _video: VideoStreamPlayer = null
var _logo: TextureRect = null
var _mini: TextureRect = null
var _window: PanelContainer = null      # the centre window (login / message)
var _servers_box: VBoxContainer = null  # server list + its info box
var _corner: PanelContainer = null      # Play offline
var _bar: ColorRect = null

var _user: LineEdit = null
var _pass: LineEdit = null
var _server_rows: Array = []
var _server_pick := -1
var _server_list: Array = []
var _server_info: Label = null
var _server_info2: Label = null

var _auto := {}
var _busy := false
var _shots := ""   # --login-shot=<dir>: a PNG of every screen shown
var _lift := 0.0   # how far the window is raised above the soft keyboard
## The character screen, built underneath from the start (main.tscn in
## hidden lobby mode) so it is there the moment the characters arrive, as
## on the desktop where login and lobby are one map.
var _lobby_main: Node = null
## A message whose line shows a percentage (logging in, connecting): it
## creeps toward _prog_cap, which each step of the connection raises.
var _prog_label: Label = null
var _prog_base := ""
var _prog := 0.0
var _prog_cap := 0.0


func _snap(name: String) -> void:
	if _shots == "":
		return
	for i in 6:
		await get_tree().process_frame
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shots.path_join(name + ".png"))
	print("[login] shot " + name)


func _ready() -> void:
	# project.godot turns touch-as-mouse OFF for the world, but buttons and
	# text fields only react to mouse events: without this a tap never
	# focuses a field. main.gd turns it back off.
	Input.emulate_mouse_from_touch = true
	var args := _args()
	var world_args := args.duplicate()
	world_args.erase("host")       # which server, not a world test: still log in
	if not args.has("login") and not args.has("autologin") and not world_args.is_empty():
		get_tree().change_scene_to_file.call_deferred("res://main.tscn")
		return
	_shots = str(args.get("login-shot", ""))
	if args.has("host"):
		Net.host = str(args["host"])
	if args.has("autologin"):
		var parts := str(args["autologin"]).split(":")
		_auto = {"user": parts[0], "pass": parts[1] if parts.size() > 1 else "",
			"server": int(parts[2]) if parts.size() > 2 else 0, "created": false,
			"enter": args.has("auto-enter")}
	u = UI.unit(get_viewport_rect().size)
	if (OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios")) or args.has("big-ui"):
		# A phone is held at arm's length: one step larger than the lobby.
		u += 1
	theme = UI.theme(u)
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_anchors_preset(Control.PRESET_FULL_RECT)
	# The first thing on screen: the loading page with a percentage, drawn
	# before any of the heavy work (the login art, the lobby underneath).
	var boot := CanvasLayer.new()
	boot.layer = 50
	add_child(boot)
	var boot_screen: Control = LoadingScreen.new()
	boot.add_child(boot_screen)
	boot_screen.set_progress(0.0)
	for i in 2:
		await get_tree().process_frame
	_build_backdrop()
	Net.status.connect(_on_status)
	Net.failed.connect(_on_failed)
	Net.servers.connect(_on_servers)
	Net.characters.connect(_on_characters)
	Net.create_failed.connect(_on_create_failed)
	get_viewport().size_changed.connect(_layout)
	_show_login()
	# The login theme (the client's INTRO); it carries on into the lobby.
	UI.music(["music/INTRO"], -6.0)
	boot_screen.set_progress(0.08)
	await get_tree().process_frame
	if not args.has("no-preload"):
		_preload_lobby()
		# The login screen opens once the character screen is built too, so
		# typing is never interrupted by it and the lobby appears at once.
		# Some steps (reading the scene) report nothing for seconds: the
		# number creeps on toward a bit past the last real step meanwhile.
		var shown := 0.08
		while _lobby_main != null and is_instance_valid(_lobby_main):
			var lobby: Node = _lobby_main.get("_lobby")
			if lobby != null and lobby.ready_done:
				break
			var real := 0.08 + 0.9 * float(_lobby_main.get("load_fraction"))
			var dt := get_process_delta_time()
			shown = maxf(real, shown + (minf(real + 0.2, 0.97) - shown) * minf(dt * 0.25, 1.0))
			boot_screen.set_progress(shown)
			await get_tree().process_frame
	boot_screen.set_progress(1.0)
	await get_tree().process_frame
	boot.queue_free()
	if _shots != "":
		_user.text = str(_auto.get("user", ""))
		_pass.text = "********"
		await _snap("1_login")
	if not _auto.is_empty():
		_log("autologin as %s" % _auto["user"])
		get_tree().create_timer(20.0).timeout.connect(func() -> void:
			if is_inside_tree() and visible:
				_log("TIMEOUT")
				get_tree().quit(2))
		Net.login(Net.host, _auto["user"], _auto["pass"])


func _args() -> Dictionary:
	var out := {}
	var raw := OS.get_cmdline_user_args()
	raw = raw + Net.test_args
	for a in raw:
		if a.begins_with("--"):
			var body := a.substr(2)
			var eq := body.find("=")
			out[body.substr(0, eq) if eq > 0 else body] = body.substr(eq + 1) if eq > 0 else "1"
	return out


func _log(line: String) -> void:
	if not _auto.is_empty():
		print("[login] " + line)


# -------------------------------------------------------------- backdrop

func _build_backdrop() -> void:
	var black := ColorRect.new()
	black.color = Color.BLACK
	black.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(black)
	_bg = Control.new()
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bg.clip_contents = true
	_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_bg)
	var stream: VideoStream = null
	if ResourceLoader.exists(BG_VIDEO):
		stream = load(BG_VIDEO)
	elif FileAccess.file_exists(BG_VIDEO):
		var th := VideoStreamTheora.new()
		th.file = BG_VIDEO
		stream = th
	if stream != null:
		_video = VideoStreamPlayer.new()
		_video.stream = stream
		_video.expand = true
		_video.loop = true
		_video.autoplay = true
		_video.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_video.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		_bg.add_child(_video)
	else:
		var still := TextureRect.new()
		if ResourceLoader.exists(BG_STILL):
			still.texture = load(BG_STILL)
		still.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		still.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		still.set_anchors_preset(Control.PRESET_FULL_RECT)
		still.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		_bg.add_child(still)
	# The logos are artwork, sized to the screen like the desktop's (the
	# big one a third of the height); linear filtering suits them.
	_logo = TextureRect.new()
	_logo.texture = UI.tex("L2Font-e/start_logo-e")
	_logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
	_logo.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	_logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_logo)
	_mini = TextureRect.new()
	_mini.texture = UI.tex("L2Font-e/mini_logo-e")
	_mini.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_mini.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
	_mini.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	_mini.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_mini)
	_bar = ColorRect.new()
	_bar.color = Color(0.0, 0.0, 0.0, 0.55)
	_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bar)
	_window = PanelContainer.new()
	add_child(_window)
	_servers_box = VBoxContainer.new()
	_servers_box.add_theme_constant_override("separation", 6 * u)
	_servers_box.visible = false
	add_child(_servers_box)
	_corner = PanelContainer.new()
	_corner.add_theme_stylebox_override("panel", UI.box(UI.WINDOW, 8, u, 8))
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 4 * u)
	_corner.add_child(col)
	col.add_child(UI.button("Play Offline", _enter_offline, u, 92))
	add_child(_corner)
	_layout.call_deferred()


## Positions follow the desktop screen's proportions: the artwork covers
## the screen, the big logo sits over the upper third, the login window
## just under the middle, the server list in the middle.
func _layout() -> void:
	var vp := get_viewport_rect().size
	if _video != null:
		var aspect := 1280.0 / 800.0
		var w := maxf(vp.x, vp.y * aspect)
		var h := w / aspect
		_video.position = (vp - Vector2(w, h)) * 0.5
		_video.size = Vector2(w, h)
	var logo_h := vp.y * 0.36
	_logo.size = Vector2(logo_h, logo_h)
	_logo.position = Vector2((vp.x - logo_h) * 0.5, vp.y * 0.035)
	var mini_h := vp.y * 0.30
	_mini.size = Vector2(mini_h, mini_h)
	_mini.position = Vector2(vp.y * 0.005, -vp.y * 0.02)
	_bar.size = Vector2(vp.x, 18 * u)
	_bar.position = Vector2(0, vp.y - _bar.size.y)
	_window.reset_size()
	var ws := _window.get_combined_minimum_size()
	var top := vp.y * 0.478
	if ws.y + top > vp.y - _bar.size.y - 4 * u:
		top = maxf(vp.y - _bar.size.y - 4 * u - ws.y, 0.0)
	_window.position = Vector2((vp.x - ws.x) * 0.5, top - _lift)
	_servers_box.reset_size()
	var ss := _servers_box.get_combined_minimum_size()
	_servers_box.position = Vector2((vp.x - ss.x) * 0.5, maxf((vp.y - ss.y) * 0.45, 0.0))
	_corner.reset_size()
	var cs := _corner.get_combined_minimum_size()
	_corner.position = Vector2(vp.x - cs.x - 10 * u, vp.y - _bar.size.y - cs.y - 12 * u)


## The soft keyboard covers the bottom of a phone screen: while it is up,
## raise the window so the field being typed in stays visible.
func _process(_delta: float) -> void:
	if _prog_label != null and is_instance_valid(_prog_label):
		# Eases toward the current step's cap; never reaches it by itself.
		_prog += (_prog_cap - _prog) * minf(_delta * 1.6, 1.0)
		_prog_label.text = "%s\n%d%%" % [_prog_base, int(_prog * 100.0)]
	var kh := 0.0
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		kh = float(DisplayServer.virtual_keyboard_get_height())
	var want := 0.0
	if kh > 0.0 and _window.visible:
		var vp := get_viewport_rect().size
		var bottom := _window.position.y + _lift + _window.size.y
		want = maxf(bottom - (vp.y - kh) + 8 * u, 0.0)
	if absf(want - _lift) > 0.5:
		_lift = want
		_layout()


# ---------------------------------------------------------------- window

func _set_window(content: Control) -> void:
	for c in _window.get_children():
		c.queue_free()
	_window.add_child(content)
	_window.visible = true
	_servers_box.visible = false
	_layout.call_deferred()


func _show_login() -> void:
	_busy = false
	_logo.visible = true
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 5 * u)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8 * u)
	grid.add_theme_constant_override("v_separation", 5 * u)
	col.add_child(grid)
	var l1 := UI.label("ID", UI.TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
	l1.custom_minimum_size = Vector2(52 * u, 0)
	grid.add_child(l1)
	_user = _field(Net.account, false)
	grid.add_child(_user)
	grid.add_child(UI.label("Password", UI.TEXT, HORIZONTAL_ALIGNMENT_RIGHT))
	_pass = _field("", true)
	_pass.text_submitted.connect(func(_t: String) -> void: _do_login())
	_user.text_submitted.connect(func(_t: String) -> void: _pass.grab_focus())
	grid.add_child(_pass)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 8 * u)
	row.add_child(UI.button("Log In", _do_login, u, 92))
	# iOS: no Exit (an app cannot close itself there; quit() does nothing).
	if OS.get_name() != "iOS":
		row.add_child(UI.button("Exit", func() -> void: get_tree().quit(), u, 92))
	col.add_child(row)
	# Nothing focused: on a phone a focused field pops the keyboard up over
	# the screen before the player has touched anything.
	_set_window(col)


func _field(value: String, secret: bool) -> LineEdit:
	var e := LineEdit.new()
	e.text = value
	e.secret = secret
	e.secret_character = "*"
	e.virtual_keyboard_enabled = true
	e.custom_minimum_size = Vector2(150 * u, 16 * u)
	return e


## A message in the window with one button, like the desktop's "You are
## currently logging in. Please wait a moment." with Cancel.
func _show_message(text: String, button: String, action: Callable, bad := false,
		progress_cap := -1.0) -> void:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8 * u)
	var l := UI.label(text, UI.BAD if bad else UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	_prog_label = null
	if progress_cap >= 0.0:
		_prog_label = l
		_prog_base = text
		_prog = 0.0
		_prog_cap = progress_cap
		l.text = "%s\n0%%" % text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(230 * u, 0)
	col.add_child(l)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(UI.button(button, action, u, 92))
	col.add_child(row)
	_set_window(col)


func _do_login() -> void:
	if _busy:
		return
	if _user.text.strip_edges() == "" or _pass.text == "":
		_show_message("Enter your ID and password.", "OK", _show_login, true)
		return
	_busy = true
	_release_keyboard()
	var user := _user.text
	var pw := _pass.text
	_show_message("You are currently logging in.\nPlease wait a moment.", "Cancel", _back_to_login,
		false, 0.9)
	Net.login(Net.host, user, pw)


func _on_status(text: String) -> void:
	_log(text)
	if text.begins_with("Connecting to the game server"):
		_prog_cap = maxf(_prog_cap, 0.8)


func _on_failed(text: String) -> void:
	_log("FAILED: " + text)
	if not _auto.is_empty():
		get_tree().quit(1)
		return
	_busy = false
	_show_message(text, "OK", _show_login, true)


# ----------------------------------------------------------- server list

func _on_servers(list: Array) -> void:
	_busy = false
	_server_list = list
	for s in list:
		_log("server %d %s %s:%d up=%s %d/%d chars=%d" % [s["id"], Net.server_name(s["id"]),
			s["ip"], s["port"], s["up"], s["online"], s["max"], s.get("chars", 0)])
	_build_server_list()
	if not _auto.is_empty():
		await _snap("2_servers")
		var want: int = _auto["server"]
		for s in list:
			if s["up"] and (want == 0 or s["id"] == want):
				_pick_server(s)
				return
		_on_failed("no usable server in the list")


const COLUMNS := [["Name", 140], ["Type", 50], ["Traffic", 62], ["Character", 62]]
const ROWS := 14
const ROWS_BIG := 7   # at the phone's larger scale the full list would not fit


## The desktop's server window: a header of ListCTRL_DF_Title cells over
## MISC_DF_SERVERSELECT_BACK, Confirm / Cancel under it, and the chosen
## server's name in a small box below.
func _build_server_list() -> void:
	_window.visible = false
	for c in _servers_box.get_children():
		c.queue_free()
	_server_rows = []
	var win := PanelContainer.new()
	win.add_theme_stylebox_override("panel", UI.box(UI.WINDOW, 8, u, 8))
	_servers_box.add_child(win)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6 * u)
	win.add_child(col)
	var sheet := PanelContainer.new()
	var sheet_box := UI.box("L2UI_CT1/MISC_DF_SERVERSELECT_BACK", 10, u, 2)
	sheet.add_theme_stylebox_override("panel", sheet_box)
	col.add_child(sheet)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 0)
	sheet.add_child(rows)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 0)
	rows.add_child(head)
	for c in COLUMNS:
		var cell := PanelContainer.new()
		cell.add_theme_stylebox_override("panel", UI.box("L2UI_CT1/ListCTRL_DF_Title", 4, u, 1))
		cell.custom_minimum_size = Vector2(c[1] * u, 16 * u)
		cell.add_child(UI.label(c[0], UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER))
		head.add_child(cell)
	for i in (ROWS if u <= 2 else maxi(ROWS_BIG, _server_list.size())):
		var r := _server_row(i)
		rows.add_child(r)
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 6 * u)
	buttons.add_child(UI.button("Confirm", _confirm_server, u, 80))
	buttons.add_child(UI.button("Cancel", _back_to_login, u, 80))
	col.add_child(buttons)
	var info := PanelContainer.new()
	info.add_theme_stylebox_override("panel", UI.box(UI.WINDOW, 8, u, 8))
	var ic := VBoxContainer.new()
	info.add_child(ic)
	_server_info = UI.label("", UI.DIM)
	_server_info2 = UI.label("", UI.TEXT)
	ic.add_child(_server_info)
	ic.add_child(_server_info2)
	_servers_box.add_child(info)
	_servers_box.visible = true
	# The one the account last played on, else the first that is up.
	_server_pick = -1
	for i in _server_list.size():
		if _server_list[i]["up"] and (_server_pick < 0 or _server_list[i].get("chars", 0) > 0):
			_server_pick = i
	_select_row(_server_pick)
	_layout.call_deferred()


func _server_row(i: int) -> Control:
	var row := Button.new()
	row.flat = true
	row.focus_mode = Control.FOCUS_NONE
	row.custom_minimum_size = Vector2(0, 17 * u)
	var empty := StyleBoxEmpty.new()
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		row.add_theme_stylebox_override(state, empty)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 0)
	line.set_anchors_preset(Control.PRESET_FULL_RECT)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(line)
	var hl := TextureRect.new()
	hl.texture = UI.tex("L2UI_CT1/ListCtrl_DF_Highlight", u)
	hl.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	hl.stretch_mode = TextureRect.STRETCH_SCALE
	hl.set_anchors_preset(Control.PRESET_FULL_RECT)
	hl.modulate = Color(1, 1, 1, 0.55)
	hl.visible = false
	hl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(hl)
	row.move_child(hl, 0)
	var cells := []
	for c in COLUMNS:
		var l := UI.label("", UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
		l.custom_minimum_size = Vector2(c[1] * u, 0)
		l.clip_text = true
		line.add_child(l)
		cells.append(l)
	if i < _server_list.size():
		var s: Dictionary = _server_list[i]
		cells[0].text = Net.server_name(s["id"])
		cells[1].text = "F"
		cells[1].add_theme_color_override("font_color", Color(0.45, 0.75, 0.80))
		var load: float = float(s["online"]) / maxf(float(s["max"]), 1.0)
		cells[2].text = "Down" if not s["up"] else ("Light" if load < 0.4 else ("Normal" if load < 0.8 else "Heavy"))
		cells[2].add_theme_color_override("font_color", UI.DIM if not s["up"] else UI.BLUE)
		cells[3].text = str(s.get("chars", 0)) if s.get("chars", 0) > 0 else ""
		row.pressed.connect(func() -> void:
			if _server_pick == i:
				_confirm_server()
			else:
				_select_row(i))
	else:
		row.disabled = true
	_server_rows.append(hl)
	return row


func _select_row(i: int) -> void:
	_server_pick = i
	for k in _server_rows.size():
		(_server_rows[k] as TextureRect).visible = k == i
	if i >= 0 and i < _server_list.size():
		var s: Dictionary = _server_list[i]
		_server_info.text = Net.server_name(s["id"])
		_server_info2.text = "Regular Server" if s["up"] else "Under maintenance"
	else:
		_server_info.text = ""
		_server_info2.text = ""


func _confirm_server() -> void:
	if _server_pick < 0 or _server_pick >= _server_list.size():
		return
	var s: Dictionary = _server_list[_server_pick]
	if not s["up"]:
		return
	_pick_server(s)


func _pick_server(s: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	_servers_box.visible = false
	_show_message("Connecting to %s..." % Net.server_name(s["id"]), "Cancel", _back_to_login,
		false, 0.45)
	Net.choose_server(s)


func _back_to_login() -> void:
	Net.disconnect_all()
	_show_login()


# ------------------------------------------------------------ characters

func _on_characters(list: Array) -> void:
	_busy = false
	_log("%d characters" % list.size())
	for c in list:
		_log("  %s  Lv %d  class %d  at %d,%d,%d" % [c["name"], c["level"],
			c["class_id"], c["x"], c["y"], c["z"]])
	if not _auto.is_empty():
		if list.is_empty() and not _auto["created"]:
			_auto["created"] = true
			var name := "Mob%d" % (Time.get_unix_time_from_system() as int % 100000)
			_log("creating " + name)
			Net.create_character(name, 0, false, 0, 0, 0, 0)
			return
		_log("done")
		if not _auto.get("enter", false) and _shots == "":
			get_tree().quit(0)
			return
	_enter_lobby()


func _on_create_failed(text: String) -> void:
	_log("create failed: " + text)
	if not _auto.is_empty():
		get_tree().quit(1)


func _preload_lobby() -> void:
	Net.world_args = {"lobby": "1", "lobby-hidden": "1"}
	_lobby_main = load("res://main.tscn").instantiate()
	add_child(_lobby_main)
	move_child(_lobby_main, 0)
	Net.world_args = {}
	# The artwork covers the screen: no point drawing the court behind it.
	get_viewport().disable_3d = true
	Input.emulate_mouse_from_touch = true


## The character screen is the 3D lobby (main.tscn in lobby mode): the one
## built underneath when there is one, else a fresh load.
func _enter_lobby() -> void:
	if _lobby_main == null:
		Net.world_args = {"lobby": "1"}
		_leave()
		return
	var lobby: Node = _lobby_main.get("_lobby")
	if _prog_label != null and is_instance_valid(_prog_label):
		_prog_cap = 1.0
		_prog = 1.0
	if lobby == null or not lobby.ready_done:
		_show_message("Loading...", "Cancel", _back_to_login, false, 0.95)
		while lobby == null or not lobby.ready_done:
			await get_tree().process_frame
			if not is_inside_tree() or _lobby_main == null:
				return
			lobby = _lobby_main.get("_lobby")
	_release_keyboard()
	visible = false
	set_process(false)
	lobby.reveal()
	_log("lobby revealed")
	if _shots != "":
		for i in 60:
			await get_tree().process_frame
		var img := get_viewport().get_texture().get_image()
		img.save_png(_shots.path_join("3_lobby.png"))
		print("[login] shot 3_lobby")


func _release_keyboard() -> void:
	var f := get_viewport().gui_get_focus_owner()
	if f != null:
		f.release_focus()
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		DisplayServer.virtual_keyboard_hide()


## Close the soft keyboard and drop focus before the 3D scene loads: on
## Android the typed-into field's keyboard session can outlive the field.
func _leave() -> void:
	_release_keyboard()
	get_tree().change_scene_to_file("res://main.tscn")


func _enter_offline() -> void:
	Net.disconnect_all()
	Net.world_args = {}
	_leave()
