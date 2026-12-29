extends Control
##
## The APK's first scene: the updater page. The APK carries only this, the
## engine and content.gd; the game itself is the manifest's "core" packs.
## Content (autoload, runs first) already brought the code up to date and
## mounted what was cached; this fetches the core packs that are missing or
## changed with a percentage, then opens the login screen. A run from the
## project folder (not exported) goes straight on.

const NEXT := "res://login.tscn"

var _status: Label
var _detail: Label
var _fill: ColorRect
var _track: ColorRect
var _button: Button
var _frac := 0.0


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--boot-shot="):
			_shot(a.substr(12))
			return
	if not Content.is_shell():
		_go()
		return
	_build()
	_run()


## Desktop check of the page's layout: draw it mid-download, save a PNG.
func _shot(path: String) -> void:
	_build()
	_say("Downloading update... 42%", "128.1 / 305.0 MB", 0.42)
	for i in 5:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()


func _build() -> void:
	var vp := get_viewport_rect().size
	var u := maxf(minf(vp.x, vp.y) / 360.0, 1.0)
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	# A full-screen centring box: follows the screen size (the first frame
	# can still report the portrait size while the phone turns).
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)
	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", int(8 * u))
	col.custom_minimum_size = Vector2(260 * u, 0)
	centre.add_child(col)
	var title := Label.new()
	title.text = "High Five"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", int(20 * u))
	title.add_theme_color_override("font_color", Color(0.86, 0.78, 0.6))
	col.add_child(title)
	_status = Label.new()
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.add_theme_font_size_override("font_size", int(10 * u))
	col.add_child(_status)
	_track = ColorRect.new()
	_track.color = Color(0.16, 0.14, 0.12)
	_track.custom_minimum_size = Vector2(260 * u, 6 * u)
	col.add_child(_track)
	_fill = ColorRect.new()
	_fill.color = Color(0.8, 0.62, 0.3)
	_track.add_child(_fill)
	_detail = Label.new()
	_detail.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_detail.add_theme_font_size_override("font_size", int(8 * u))
	_detail.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	col.add_child(_detail)
	_button = Button.new()
	_button.visible = false
	_button.custom_minimum_size = Vector2(100 * u, 20 * u)
	_button.add_theme_font_size_override("font_size", int(10 * u))
	var row := CenterContainer.new()
	row.add_child(_button)
	col.add_child(row)


func _process(_delta: float) -> void:
	if _fill != null:
		_fill.size = Vector2(_track.size.x * clampf(_frac, 0.0, 1.0), _track.size.y)


func _say(status: String, detail := "", frac := -1.0) -> void:
	_status.text = status
	_detail.text = detail
	if frac >= 0.0:
		_frac = frac


func _offer(text: String, action: Callable) -> void:
	for c in _button.pressed.get_connections():
		_button.pressed.disconnect(c["callable"])
	_button.text = text
	_button.pressed.connect(action)
	_button.visible = true


func _run() -> void:
	_button.visible = false
	Content.forget_failures()
	_say("Checking for updates...", "", 0.0)
	await Content.refresh_manifest()
	var core := Content.core_packs()
	if core.is_empty():
		if Content.has_code():
			_go()     # no server: play what is cached
			return
		_say("Cannot reach the update server.", "Check the connection and try again.")
		_offer("Retry", _retry)
		return
	# The code pack too, when Content could not update it at start (server
	# slow or down then): fetched now, used from the next start.
	var todo := Content.outdated([Content.CODE_PACK] + core)
	var restart := todo.has(Content.CODE_PACK) or not _net_loaded()
	if todo.is_empty():
		_go()
		return
	var total := 0
	for n in todo:
		total += Content.pack_size(n)
	var done := 0
	var failed := false
	for n in todo:
		var size := Content.pack_size(n)
		# The fetch runs as its own coroutine; this loop draws its progress.
		var finished := [false, false]
		_fetch(n, finished)
		while not finished[0]:
			var p := maxf(Content.progress(n), 0.0)
			var now := done + int(p * size)
			# A browser loads the core packs at every start (from its cache
			# after the first): not an "update" there.
			_say(("Loading the game... %d%%" if OS.has_feature("web") else "Downloading update... %d%%") % int(100.0 * now / maxf(total, 1)),
				"%.1f / %.1f MB" % [now / 1e6, total / 1e6], float(now) / maxf(total, 1))
			await get_tree().process_frame
		if not finished[1]:
			failed = true
		done += size
	if failed:
		_say("The update could not be downloaded.", "Check the connection and try again.")
		_offer("Retry", _retry)
		return
	if not OS.has_feature("web"):
		_say("Update complete.", "", 1.0)
	if restart:
		# The game's code changed after this run had loaded it (or it was
		# missing at start): it takes effect on the next start.
		if OS.has_feature("web"):
			# A browser: the page reloads (the code mounts at the start).
			_say("Update installed.", "The game reloads to use it.", 1.0)
			_offer("Reload", func() -> void: JavaScriptBridge.eval("location.reload()"))
			return
		if OS.get_name() == "iOS":
			# iOS: quit() does nothing there; the player closes it themselves.
			_say("Update installed.", "Close the game from the app switcher and open it again.", 1.0)
			return
		_say("Update installed.", "Please restart the game.", 1.0)
		_offer("Exit", func() -> void: get_tree().quit())
		return
	_go()


func _fetch(name: String, out: Array) -> void:
	out[1] = await Content.ensure(name)
	out[0] = true


func _retry() -> void:
	_run()


## Net (autoload) only exists when the code was there when the game started.
func _net_loaded() -> bool:
	return get_node_or_null("/root/Net") != null


func _go() -> void:
	get_tree().change_scene_to_file.call_deferred(NEXT)
