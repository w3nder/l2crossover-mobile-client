extends Control
##
## Character creation the way the desktop stages it (CharacterCreateMenuWnd):
## the Lobby02 map, where each race has its own scene (Human village, Elven
## forest, ...) with its default characters standing in showcase gear
## (Charcreategrp.dat), and the desktop's panels over it:
##
##   top left      Name, Race, Class, Gender, Hairstyle, Hair Color, Face
##   below it      the class description (ClassInfo-e.dat)
##   bottom right  Create, Previous
##   bottom centre rotate left / right and zoom, once a character is chosen
##
## Like the desktop: a race shows its characters from a distance; class and
## gender pick one, the others go and the camera walks up to it; hair and
## face restyle it. A tap on a character in the scene picks it too, and a
## drag across the screen turns it.
##
## Lobby02 is not in the APK: it is the tile pack tile_Lobby02, downloaded
## the first time Create opens, and released again when the screen closes.
## Data: ui/char_create_data.gd (converter/char_create_export.py).

const UI := preload("res://ui/l2ui.gd")
const Chars := preload("res://chars.gd")

const TILE := "Lobby02"
const TILE_PATH := "res://tiles/world/Lobby02.glb"
const CreateData := preload("res://ui/char_create_data.gd")
const RACES := ["Human", "Elf", "Dark Elf", "Orc", "Dwarf", "Kamael"]
const TYPES := ["Type A", "Type B", "Type C", "Type D", "Type E", "Type F", "Type G"]
## Starting class per race and job (Kamael: per gender).
const CLASSES := [[0, 10], [18, 25], [31, 38], [44, 49], [53], [123]]
## Camera framing, L2 units: a race's group from afar, one character, its chest.
const GROUP_DIST := 330.0
const GROUP_EYE := 40.0
const ONE_DIST := 150.0
const CHEST_DIST := 52.0
const EYE := 38.0
const FOV := 45.0
const HOUR := 16.5

var lobby: Node = null           # lobby.gd
var main: Node = null
var u := 1
var race := 0
var job := -1
var sex := -1
var hair := 0
var colour := 0
var face := 0
var zoomed := false
var closing := false

var _data: Dictionary = {}
var _bodies := {}                # preview index -> {node, holder, anim, clip}
var _built_race := -1
var _cam_pos := Vector3.ZERO
var _cam_look := Vector3.ZERO
var _cam_goal := [Vector3.ZERO, Vector3.ZERO]
var _turn := 0.0                 # rotate buttons held: -1 / 0 / 1
var _drag_from := -1.0
var _saved_env := {}
var _restyle_seq := 0

var _name: LineEdit = null
var _race: OptionButton = null
var _job: OptionButton = null
var _sex: OptionButton = null
var _hair: OptionButton = null
var _colour: OptionButton = null
var _face: OptionButton = null
var _desc: Label = null
var _desc_box: PanelContainer = null
var _setup: PanelContainer = null
var _funcs: PanelContainer = null
var _turns: HBoxContainer = null
var _zoom_btn: Button = null
var _create_btn: Button = null
var _busy: Label = null
var _status: Label = null


func _ready() -> void:
	u = UI.unit(get_viewport_rect().size)
	theme = UI.theme(u)
	_style_combos(theme)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_data = CreateData.DATA
	_build_panels()
	get_viewport().size_changed.connect(_layout)
	_layout()


## The desktop's combo boxes: a dark field with the Combobox_DF_Btn arrow.
func _style_combos(t: Theme) -> void:
	var field := StyleBoxFlat.new()
	field.bg_color = Color(0.05, 0.05, 0.05, 0.9)
	field.border_color = Color(0.36, 0.35, 0.33)
	field.set_border_width_all(u)
	field.content_margin_left = 4 * u
	field.content_margin_right = 4 * u
	field.content_margin_top = 1 * u
	field.content_margin_bottom = 1 * u
	var hover := field.duplicate()
	hover.border_color = Color(0.62, 0.58, 0.50)
	for st in ["normal", "pressed", "focus"]:
		t.set_stylebox(st, "OptionButton", field)
	t.set_stylebox("hover", "OptionButton", hover)
	t.set_stylebox("hover_pressed", "OptionButton", hover)
	var dis := field.duplicate()
	dis.bg_color = Color(0.05, 0.05, 0.05, 0.6)
	t.set_stylebox("disabled", "OptionButton", dis)
	var arrow := UI.tex("L2UI_CT1/Combobox_DF_Btn", u)
	if arrow != null:
		t.set_icon("arrow", "OptionButton", arrow)
	t.set_color("font_color", "OptionButton", Color.WHITE)
	t.set_color("font_disabled_color", "OptionButton", UI.DIM)
	t.set_constant("arrow_margin", "OptionButton", 2 * u)


func _row(grid: GridContainer, label: String, field: Control) -> void:
	grid.add_child(UI.label(label, UI.TEXT, HORIZONTAL_ALIGNMENT_RIGHT))
	field.custom_minimum_size = Vector2(152 * u, 16 * u)
	grid.add_child(field)


func _combo(items: Array, action: Callable) -> OptionButton:
	var o := OptionButton.new()
	o.focus_mode = Control.FOCUS_NONE
	o.fit_to_longest_item = false
	for s in items:
		o.add_item(s)
	o.select(-1)
	o.item_selected.connect(func(i: int) -> void:
		UI.click()
		action.call(i))
	return o


func _build_panels() -> void:
	# Setup window: the desktop's seven rows.
	_setup = PanelContainer.new()
	add_child(_setup)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8 * u)
	grid.add_theme_constant_override("v_separation", 5 * u)
	_setup.add_child(grid)
	_name = LineEdit.new()
	_name.virtual_keyboard_enabled = true
	_name.max_length = 16
	_name.text_submitted.connect(func(_t: String) -> void: _release_keyboard())
	_row(grid, "Name", _name)
	_race = _combo(RACES, _on_race)
	_row(grid, "Race", _race)
	_job = _combo([], _on_job)
	_row(grid, "Class", _job)
	_sex = _combo(["Male", "Female"], _on_sex)
	_row(grid, "Gender", _sex)
	_hair = _combo([], func(i: int) -> void:
		hair = i
		_restyle())
	_row(grid, "Hairstyle", _hair)
	_colour = _combo([], func(i: int) -> void:
		colour = i
		_restyle())
	_row(grid, "Hair Color", _colour)
	_face = _combo(TYPES.slice(0, 3), func(i: int) -> void:
		face = i
		_restyle())
	_row(grid, "Face", _face)
	# Class description window.
	_desc_box = PanelContainer.new()
	add_child(_desc_box)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_desc_box.add_child(scroll)
	_desc = UI.label("", UI.TEXT)
	_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_desc.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_desc)
	# Function window: Create, Previous.
	_funcs = PanelContainer.new()
	add_child(_funcs)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 4 * u)
	_funcs.add_child(col)
	_create_btn = UI.button("Create", _on_create, u, 92)
	col.add_child(_create_btn)
	col.add_child(UI.button("Previous", close, u, 92))
	# Rotate / zoom (the desktop's btnRotateLeft/Right, btnZoomIn/Out).
	_turns = HBoxContainer.new()
	_turns.add_theme_constant_override("separation", 10 * u)
	add_child(_turns)
	for k in [-1, 1]:
		var b := Button.new()
		b.text = "<" if k < 0 else ">"
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(36 * u, 26 * u)
		b.button_down.connect(func() -> void: _turn = float(k))
		b.button_up.connect(func() -> void: _turn = 0.0)
		_turns.add_child(b)
		if k < 0:
			_zoom_btn = UI.button("Zoom In", _on_zoom, u, 80)
			_turns.add_child(_zoom_btn)
	_turns.move_child(_zoom_btn, 1)
	_turns.visible = false
	# Messages: the download's progress, a refused name.
	_status = UI.label("", UI.BAD, HORIZONTAL_ALIGNMENT_CENTER)
	add_child(_status)
	_busy = UI.label("", UI.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	_busy.add_theme_color_override("font_shadow_color", Color.BLACK)
	add_child(_busy)


func _layout() -> void:
	var vp := get_viewport_rect().size
	position = Vector2.ZERO
	size = vp
	_setup.reset_size()
	_setup.position = Vector2(8 * u, 8 * u)
	var sw := _setup.get_combined_minimum_size().x
	_desc_box.position = Vector2(8 * u, _setup.position.y + _setup.get_combined_minimum_size().y + 6 * u)
	_desc_box.custom_minimum_size = Vector2(sw, 0)
	_desc_box.size = Vector2(sw, clampf(vp.y - _desc_box.position.y - 10 * u, 60 * u, 205 * u))
	_desc.custom_minimum_size = Vector2(sw - 26 * u, 0)
	_funcs.reset_size()
	var fs := _funcs.get_combined_minimum_size()
	_funcs.position = Vector2(vp.x - fs.x - 10 * u, vp.y - fs.y - 10 * u)
	_turns.reset_size()
	var ts := _turns.get_combined_minimum_size()
	_turns.position = Vector2((vp.x - ts.x) * 0.5, vp.y - ts.y - 12 * u)
	_status.position = Vector2(vp.x * 0.3, vp.y - 70 * u)
	_status.size = Vector2(vp.x * 0.4, 20 * u)
	_busy.position = Vector2(0, vp.y * 0.45)
	_busy.size = Vector2(vp.x, 24 * u)


# ------------------------------------------------------------------ open

## The scene: download Lobby02 if needed, swap the lobby's stage for it.
func open() -> void:
	_busy.text = "Loading..."
	_setup.visible = false
	_desc_box.visible = false
	_funcs.visible = false
	var content := main.get_node_or_null("/root/Content")
	var done := [false, {}]
	(func() -> void:
		done[1] = await main._load_tile(TILE, TILE_PATH, false)
		done[0] = true).call()
	while not done[0]:
		if content != null:
			var p: float = content.progress(content.tile_pack(TILE))
			if p >= 0.0 and p < 1.0:
				_busy.text = "Downloading the character creation scene... %d%%" % int(p * 100.0)
		await get_tree().process_frame
	if closing:
		return
	if (done[1] as Dictionary).is_empty():
		_busy.text = ""
		lobby.end_create()
		lobby.ui.message("Could not load the character creation scene. Check the connection and try again.", true)
		return
	_busy.text = ""
	_stage_on()
	_setup.visible = true
	_desc_box.visible = true
	_funcs.visible = true
	_desc.text = str(_data.get("descriptions", {}).get("0", ""))
	_race.select(0)
	_on_race(0)
	_layout()


## Lobby02's daylight instead of the ice court's fog; the court's own pieces
## (Lobby01, its particles, its characters, its key light) go out of sight.
func _stage_on() -> void:
	var t: Dictionary = main._tiles.get("Lobby01", {})
	if t.get("root") != null:
		(t["root"] as Node3D).visible = false
	for n in ["LobbyFx", "LobbyKey"]:
		var node := main.get_node_or_null(n)
		if node != null:
			node.visible = false
	lobby.set_bodies_visible(false)
	var env: Environment = main._env
	if env != null:
		for k in ["tonemap_mode", "background_mode", "fog_light_color", "fog_depth_begin",
				"fog_depth_end", "fog_density", "fog_sky_affect", "ambient_light_source",
				"ambient_light_color", "ambient_light_energy", "ambient_light_sky_contribution"]:
			_saved_env[k] = env.get(k)
		env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
		env.background_mode = Environment.BG_SKY
		env.fog_depth_begin = 6000.0
		env.fog_depth_end = 34000.0
		env.fog_density = 1.0
		env.fog_sky_affect = 0.15
		env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		env.ambient_light_sky_contribution = float(main._air.get("sky", 0.45))
	_saved_env["sun_color"] = main.sun.light_color if main.sun != null else Color.WHITE
	_saved_env["sun_energy"] = main.sun.light_energy if main.sun != null else 0.0
	_saved_env["hour"] = main._hour
	if main._sky != null:
		main._sky.visible = true
	main._hour = HOUR
	main._apply_time(HOUR)
	main.camera.fov = FOV


func _stage_off() -> void:
	var env: Environment = main._env
	if env != null:
		for k in _saved_env:
			if not (k as String).begins_with("sun_") and k != "hour":
				env.set(k, _saved_env[k])
	if main.sun != null and _saved_env.has("sun_color"):
		main.sun.light_color = _saved_env["sun_color"]
		main.sun.light_energy = _saved_env["sun_energy"]
	if _saved_env.has("hour"):
		main._hour = _saved_env["hour"]
		main._applied_hour = main._hour
	if main._sky != null:
		main._sky.visible = false
	var t: Dictionary = main._tiles.get("Lobby01", {})
	if t.get("root") != null:
		(t["root"] as Node3D).visible = true
	for n in ["LobbyFx", "LobbyKey"]:
		var node := main.get_node_or_null(n)
		if node != null:
			node.visible = true
	lobby.set_bodies_visible(true)


## Previous: back to the character list, Lobby02 released.
func close() -> void:
	if closing:
		return
	closing = true
	_release_keyboard()
	_clear_bodies()
	if main._tiles.has(TILE):
		_stage_off()
		main._unload_tile(TILE)
	lobby.end_create()


func _release_keyboard() -> void:
	if _name != null and _name.has_focus():
		_name.release_focus()
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		DisplayServer.virtual_keyboard_hide()


# ------------------------------------------------------------ selections

func _preview_index() -> int:
	if race == 5:
		return 18 + maxi(sex, 0)
	return race * 4 + maxi(job, 0) * 2 + maxi(sex, 0)


func _class_id() -> int:
	if job < 0:
		return -1
	var list: Array = CLASSES[race]
	if race == 5:
		return 124 if sex == 1 else 123
	return int(list[job]) if job < list.size() else -1


func _on_race(i: int) -> void:
	race = i
	job = -1
	sex = -1
	_job.clear()
	_job.add_item("Fighter")
	if race != 4 and race != 5:
		_job.add_item("Mystic")
	_job.select(-1)
	_sex.select(-1)
	for o in [_hair, _colour, _face]:
		(o as OptionButton).select(-1)
	_sex.disabled = true
	_hair.disabled = true
	_colour.disabled = true
	_face.disabled = true
	_desc.text = str(_data.get("descriptions", {}).get("0", ""))
	_turns.visible = false
	zoomed = false
	_build_race()


func _on_job(i: int) -> void:
	job = i
	sex = -1
	_sex.select(-1)
	_sex.disabled = false
	for o in [_hair, _colour, _face]:
		(o as OptionButton).select(-1)
		(o as OptionButton).disabled = true
	_turns.visible = false
	if race != 5:
		var d: int = int([1, 3, 5, 7, 9][race]) + job
		_desc.text = str(_data.get("descriptions", {}).get(str(d), ""))
	_show_group()


func _on_sex(i: int) -> void:
	sex = i
	if race == 5:
		_desc.text = str(_data.get("descriptions", {}).get(str(10 + sex), ""))
	_hair.clear()
	for k in (7 if sex == 1 else 5):
		_hair.add_item(TYPES[k])
	_colour.clear()
	for k in (3 if race == 5 else 4):
		_colour.add_item(TYPES[k])
	hair = 0
	colour = 0
	face = 0
	_hair.select(0)
	_colour.select(0)
	_face.select(0)
	for o in [_hair, _colour, _face]:
		(o as OptionButton).disabled = false
	_turns.visible = true
	zoomed = false
	_zoom_btn.text = "Zoom In"
	_show_one()
	_layout()


func _on_zoom() -> void:
	zoomed = not zoomed
	_zoom_btn.text = "Zoom Out" if zoomed else "Zoom In"
	_show_one()


func _on_create() -> void:
	_status.text = ""
	var n := _name.text.strip_edges()
	if n == "":
		_status.text = "Enter a name."
		return
	if RegEx.create_from_string("^[A-Za-z0-9]{1,16}$").search(n) == null:
		_status.text = "Use 1-16 letters and digits."
		return
	if job < 0:
		_status.text = "Choose a class."
		return
	if sex < 0:
		_status.text = "Choose a gender."
		return
	_release_keyboard()
	_create_btn.disabled = true
	lobby.create(n, race, sex == 1, _class_id(), hair, colour, face)


## The server refused (name taken, invalid...): stay on the screen.
func refused(text: String) -> void:
	_create_btn.disabled = false
	_status.text = text


# --------------------------------------------------------------- bodies

func _clear_bodies() -> void:
	for k in _bodies:
		var h: Node = _bodies[k].get("holder")
		if h != null and is_instance_valid(h):
			h.queue_free()
	_bodies = {}
	_built_race = -1


func _race_indices(r: int) -> Array:
	if r == 4:
		return [16, 17]
	if r == 5:
		return [18, 19]
	return [r * 4, r * 4 + 1, r * 4 + 2, r * 4 + 3]


## Which race / job / sex a preview index stands for.
func _who(i: int) -> Array:
	if i >= 18:
		return [5, 0, i - 18]
	if i >= 16:
		return [4, 0, i - 16]
	return [i / 4, (i % 4) / 2, i % 2]


func _preview_dict(i: int, style := false) -> Dictionary:
	var w := _who(i)
	var p: Dictionary = _data["previews"][i]
	var doll := []
	doll.resize(26)
	doll.fill(0)
	var dd: Dictionary = p.get("doll", {})
	for k in dd:
		doll[int(k)] = int(dd[k])
	var cls: int
	if w[0] == 5:
		cls = 124 if w[2] == 1 else 123
	else:
		cls = int(CLASSES[w[0]][w[1]])
	return {"race": w[0], "female": w[2] == 1, "class_id": cls, "base_class": cls,
		"hair_style": hair if style else 0, "hair_color": colour if style else 0,
		"face": face if style else 0, "paperdoll": doll}


func _build_race() -> void:
	_clear_bodies()
	_built_race = race
	var r := race
	for i in _race_indices(r):
		await _build_one(i, false)
		if closing or _built_race != r:
			return
	_show_group()


func _build_one(i: int, style: bool) -> void:
	var d := _preview_dict(i, style)
	await main._dress_ready(Chars.appearance(d))
	if closing:
		return
	var built: Dictionary = main.build_character(d)
	if built.is_empty():
		return
	var body: Node3D = built["node"]
	var holder := Node3D.new()
	holder.name = "CreatePreview%d" % i
	holder.add_child(body)
	main.add_child(holder)
	main._flatten_specular(holder)
	for gi in main._descendants(holder):
		if gi is GeometryInstance3D:
			(gi as GeometryInstance3D).layers = main.CHARACTER_LAYER
	var p: Dictionary = _data["previews"][i]
	var at := Vector3(p["pos"][0], p["pos"][1], p["pos"][2])
	holder.global_position = main._l2_to_world(at)
	await _put_on_ground(holder, at)
	var a := float(p["yaw"]) * TAU / 65536.0
	var w: Vector3 = main._l2_to_world(Vector3(cos(a), sin(a), 0.0))
	holder.rotation.y = atan2(-w.x, -w.z)
	if built.has("weapons") and not built["weapons"].is_empty():
		main._arm(body, Chars.DIR.get_base_dir().get_base_dir(), built["weapons"])
	var rec := {"holder": holder, "base_yaw": holder.rotation.y}
	for n in main._descendants(body):
		if n is AnimationPlayer:
			var anim := n as AnimationPlayer
			var nm: String = Chars.clip(anim, "wait", str(built.get("family", "")))
			if nm == "":
				for c in anim.get_animation_list():
					if c.to_lower().begins_with("wait"):
						nm = c
						break
			if nm != "":
				anim.get_animation(nm).loop_mode = Animation.LOOP_LINEAR
				anim.play(nm)
			break
	var old: Dictionary = _bodies.get(i, {})
	if old.get("holder") != null and is_instance_valid(old["holder"]):
		holder.rotation.y = (old["holder"] as Node3D).rotation.y
		holder.visible = (old["holder"] as Node3D).visible
		(old["holder"] as Node).queue_free()
	_bodies[i] = rec


## Charcreategrp's spot is the actor's centre; stand the feet on what is
## under it (a platform, a step, the terrain).
func _put_on_ground(holder: Node3D, at: Vector3) -> void:
	await get_tree().physics_frame
	var space: PhysicsDirectSpaceState3D = main.get_world_3d().direct_space_state
	var from: Vector3 = main._l2_to_world(at + Vector3(0, 0, 60))
	var to: Vector3 = main._l2_to_world(at - Vector3(0, 0, 300))
	var q := PhysicsRayQueryParameters3D.create(from, to)
	var hit := space.intersect_ray(q)
	if not hit.is_empty():
		holder.global_position.y = (hit["position"] as Vector3).y
		return
	var t: Dictionary = main._tiles.get(TILE, {})
	var terrain: Node = t.get("terrain")
	if terrain != null:
		var g: float = terrain.height_at(holder.global_position.x, holder.global_position.z)
		if g != INF and absf(g - holder.global_position.y) < 300.0:
			holder.global_position.y = g


## Hair and face: the chosen character, rebuilt in its new style.
func _restyle() -> void:
	if sex < 0 or job < 0:
		return
	_restyle_seq += 1
	var seq := _restyle_seq
	var i := _preview_index()
	await _build_one(i, true)
	if seq == _restyle_seq and _bodies.has(i):
		(_bodies[i]["holder"] as Node3D).visible = true


func set_visible_only(i: int) -> void:
	for k in _bodies:
		(_bodies[k]["holder"] as Node3D).visible = i < 0 or k == i


# --------------------------------------------------------------- camera

func _group_view() -> Array:
	var ids := _race_indices(race)
	var c := Vector3.ZERO
	var f := Vector3.ZERO
	var feet := 0.0
	var stood := 0
	for i in ids:
		var p: Dictionary = _data["previews"][i]
		c += Vector3(p["pos"][0], p["pos"][1], p["pos"][2])
		var a := float(p["yaw"]) * TAU / 65536.0
		f += Vector3(cos(a), sin(a), 0.0)
		if _bodies.has(i):
			feet += main._world_to_l2((_bodies[i]["holder"] as Node3D).global_position).z
			stood += 1
	c /= float(ids.size())
	f = f.normalized()
	var floor_z := feet / stood if stood > 0 else c.z - 25.0
	# The desktop's wide shot: the group in the lower half, a little right of
	# the middle (the setup panels cover the left), the camera level.
	var side := Vector3(-f.y, f.x, 0.0)
	var eye := Vector3(c.x, c.y, floor_z + GROUP_EYE) + f * GROUP_DIST
	var look := Vector3(c.x, c.y, floor_z + GROUP_EYE) + side * (GROUP_DIST * 0.12)
	return [main._l2_to_world(eye), main._l2_to_world(look)]


func _one_view(i: int) -> Array:
	var p: Dictionary = _data["previews"][i]
	var at := Vector3(p["pos"][0], p["pos"][1], p["pos"][2])
	var a := float(p["yaw"]) * TAU / 65536.0
	var f := Vector3(cos(a), sin(a), 0.0)
	var foot := at
	if _bodies.has(i):
		foot = main._world_to_l2((_bodies[i]["holder"] as Node3D).global_position)
	var h := 40.0 if zoomed else 26.0
	var look := Vector3(foot.x, foot.y, foot.z + h)
	var eye := Vector3(foot.x, foot.y, foot.z + (h + 4.0)) + f * (CHEST_DIST if zoomed else ONE_DIST)
	return [main._l2_to_world(eye), main._l2_to_world(look)]


func _show_group() -> void:
	set_visible_only(-1)
	var v := _group_view()
	_move_camera(v[0], v[1], _cam_pos == Vector3.ZERO)


func _show_one() -> void:
	var i := _preview_index()
	set_visible_only(i)
	var v := _one_view(i)
	_move_camera(v[0], v[1], false)


func _move_camera(eye: Vector3, look: Vector3, instant: bool) -> void:
	_cam_goal = [eye, look]
	if instant:
		_cam_pos = eye
		_cam_look = look
		_apply_camera()


func _apply_camera() -> void:
	var cam: Camera3D = main.camera
	cam.global_position = _cam_pos
	if _cam_pos.distance_to(_cam_look) > 0.5:
		cam.look_at(_cam_look, Vector3.UP)


func _process(delta: float) -> void:
	if main == null or closing or _cam_pos == Vector3.ZERO:
		return
	var k := 1.0 - exp(-delta * 4.0)
	_cam_pos = _cam_pos.lerp(_cam_goal[0], k)
	_cam_look = _cam_look.lerp(_cam_goal[1], k)
	_apply_camera()
	if _turn != 0.0 and sex >= 0:
		_spin(_turn * delta * 2.2)


func _spin(radians: float) -> void:
	var i := _preview_index()
	if _bodies.has(i):
		(_bodies[i]["holder"] as Node3D).rotation.y += radians


# ----------------------------------------------------------------- input

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_drag_from = event.position.x
			_release_keyboard()
		else:
			if _drag_from >= 0.0 and absf(event.position.x - _drag_from) < 8.0 * u:
				_pick_at(event.position)
			_drag_from = -1.0
	elif event is InputEventMouseMotion and _drag_from >= 0.0 and sex >= 0:
		_spin(event.relative.x * 0.012)


## A tap on one of the race's characters picks its class and gender.
func _pick_at(screen: Vector2) -> void:
	if sex >= 0 and _bodies.has(_preview_index()):
		return
	var cam: Camera3D = main.camera
	var best := -1
	var best_d := INF
	for i in _bodies:
		var n: Node3D = _bodies[i]["holder"]
		if not n.visible:
			continue
		for hgt in [10.0, 30.0, 50.0]:
			var p := n.global_position + Vector3(0, hgt, 0)
			if cam.is_position_behind(p):
				continue
			var d := cam.unproject_position(p).distance_to(screen)
			if d < best_d:
				best_d = d
				best = i
	if best < 0 or best_d > 60.0 * u:
		return
	UI.click()
	var w := _who(best)
	if job != w[1]:
		_job.select(w[1])
		_on_job(w[1])
	_sex.select(w[2])
	_on_sex(w[2])


## Test: pick a class and gender as if chosen in the combos.
func test_pick(r: int, j: int, s: int) -> void:
	_race.select(r)
	_on_race(r)
	while _built_race != r or _bodies.size() < _race_indices(r).size():
		await get_tree().process_frame
	if j >= 0:
		_job.select(j)
		_on_job(j)
	if s >= 0:
		_sex.select(s)
		_on_sex(s)
