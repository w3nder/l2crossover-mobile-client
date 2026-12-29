extends Node
##
## The character screen, the way the desktop client stages it: Lobby01's
## ice court (the "23_14_lobby" set, exported like a world tile by
## export_tile.py Lobby01) seen from the lobby camera (InterpolationPoint60
## of the "lobby_select" group), its zone's fog and ambient (ZoneInfo0), its drifting
## particles (emitter_export.py) and its Freya wind; the account's
## characters stand at the back of the court and the selected one walks up
## to the front spot, close to the camera. lobby_ui.gd draws the panels.
##
## main.gd runs in lobby mode (--lobby, set by the login screen through
## Net.world_args) with no player, no streaming and no HUD, and hands this
## the loaded tile. Start selects the character on the server; Net's
## `selected` then reloads main.tscn as the world.
##
## Test flags: --lobby-fake=N shows N made-up characters without a server,
## --auto-enter presses Start once the scene is up.

const Chars := preload("res://chars.gd")
const UI := preload("res://ui/l2ui.gd")
const LobbyUI := preload("res://lobby_ui.gd")
const Emitters := preload("res://fx/emitters.gd")
const CharCreate := preload("res://char_create.gd")

## L2 coordinates. The camera and its heading are InterpolationPoint60;
## the front spot is where the desktop draws the selected character (a
## little left of the view's centre, about 180 units out); the others wait
## in a row further back, on the court's floor.
const CAMERA := Vector3(143950.0, -244301.0, -14517.0)
const CAMERA_YAW := 49453        # UE2 units, facing -Y
const CAMERA_PITCH := 371
const FLOOR_Z := -14546.0
const FRONT := Vector3(143922.0, -244478.0, FLOOR_Z)
const BACK_DIST := 560.0         # the row, this far from the camera
const BACK_GAP := 95.0           # between characters in the row
const WALK := 80.0               # units per second, the walk clip's pace
const FRONT_TURN := -0.55        # radians: three-quarters toward the view's middle
## Matched to the desktop's framing (the statues' spacing on screen).
const FOV := 45.0
## The court's own zone (ZoneInfo0, group 23_14_lobby) fogs from 500 to
## 7000 units; the colour is what the desktop's sky (all fog) measures.
const FOG := Color8(87, 129, 144)
const FOG_LIGHT := FOG
const FOG_RANGE := Vector2(500.0, 7000.0)

var main: Node = null            # main.gd
var ui: Control = null
var chars: Array = []
var selected := -1
var _bodies: Array = []          # per character: {node, anim, clips, goal, spot}
var _glb := ""
var _fake := false
var _thunder_t := 12.0
## Built behind the login screen (--lobby-hidden, login.gd): no panels, no
## music, no reaction to the login's failures until reveal().
var hidden := false
var ready_done := false
var _layer: CanvasLayer = null
## Character creation (char_create.gd) while it is open.
var creator: Control = null


func start(tile_path: String) -> void:
	var args: Dictionary = main._args
	_fake = args.has("lobby-fake")
	hidden = args.has("lobby-hidden")
	_stage()
	var fx := Emitters.new()
	fx.name = "LobbyFx"
	fx.visible = not args.has("no-lobby-fx")
	fx.fog_range = FOG_RANGE
	fx.skip = str(args.get("lobby-fx-skip", "")).split(",", false)
	main.add_child(fx)
	var n: int = fx.load_file(tile_path.get_base_dir().path_join("Lobby01.emitters.json"),
		main._l2_to_world(CAMERA), 7000.0)
	print("[lobby] %d particle emitters" % n)
	var layer := CanvasLayer.new()
	layer.layer = 5
	layer.visible = not hidden
	_layer = layer
	main.add_child(layer)
	if not hidden:
		UI.music(["music/INTRO", "AmbSound3/f_wind", "AmbSound3/f_breath"], -6.0,
			{"AmbSound3/f_wind": -14.0, "AmbSound3/f_breath": -16.0})
	ui = LobbyUI.new()
	ui.lobby = self
	# Hidden on the Control itself too: under the login scene the layer's
	# own visible flag did not keep it off the login screen.
	ui.visible = not hidden
	layer.add_child(ui)
	_glb = str(args.get("player", ""))
	if _glb == "":
		_glb = "res://tiles/npcs/player/mfighter.glb"
	if not _fake:
		var net := main.get_node_or_null("/root/Net")
		if net != null:
			net.characters.connect(_on_characters)
			net.selected.connect(_on_selected)
			net.failed.connect(_on_failed)
			net.create_failed.connect(func(m: String) -> void:
				if creator != null:
					creator.refused(m)
				elif not hidden:
					ui.message(m, true))
			_on_characters(net.char_list)
	else:
		var list := []
		# Test characters: several races, sexes and classes in their
		# starting gear (paperdoll slots 7 right hand, 10 chest, 11 legs).
		var looks := [["Mob11387", 0, false, 0, 1146, 1147, 2369], ["Aerith", 1, true, 25, 425, 461, 6],
			["Garrosh", 3, false, 44, 1146, 1147, 2369], ["Nimue", 2, true, 38, 425, 461, 6],
			["Borin", 4, false, 53, 1146, 1147, 2370], ["Kael", 5, false, 123, 1146, 1147, 2369],
			["Thrall", 3, true, 49, 425, 461, 6]]
		for i in clampi(int(args.get("lobby-fake", "3")), 0, 7):
			var lk: Array = looks[i]
			var doll := []
			doll.resize(26)
			doll.fill(0)
			doll[10] = lk[4]
			doll[11] = lk[5]
			doll[7] = lk[6]
			list.append({"name": lk[0], "level": 3 + i * 11, "class_id": lk[3], "base_class": lk[3],
				"race": lk[1], "female": lk[2], "hp": 163.0, "max_hp": 163.0,
				"mp": 52.0, "max_mp": 52.0, "sp": 39, "exp": 1000, "karma": 0,
				"hair_style": i % 3, "hair_color": i % 4, "face": i % 3, "paperdoll": doll,
				"delete_seconds": 0, "last_used": i == 0, "vitality": 20000})
		_on_characters(list)
	ready_done = true
	if args.has("lobby-probe"):
		_probe(main._l2_to_world(FRONT))
	if args.has("lobby-tap"):
		# Test: a finger tap at x,y (screen pixels), as the phone delivers it.
		await main.get_tree().create_timer(3.0).timeout
		var xy := str(args["lobby-tap"]).split(",")
		var at := Vector2(float(xy[0]), float(xy[1]))
		for down in [true, false]:
			var ev := InputEventScreenTouch.new()
			ev.index = 0
			ev.position = at
			ev.pressed = down
			Input.parse_input_event(ev)
			await main.get_tree().process_frame
		print("[lobby] tapped %s" % at)
	if args.has("auto-create"):
		# Test: a new human fighter by this name (the newbie tutorial runs
		# for level 1 characters only), then into the world with it.
		while chars.is_empty() or hidden:
			await main.get_tree().create_timer(0.5).timeout
		await main.get_tree().create_timer(1.0).timeout
		var cname := str(args["auto-create"])
		print("[lobby] auto-create %s" % cname)
		main.get_node("/root/Net").create_character(cname, 0, false, 0, 0, 0, 0)
		for i in 40:
			await main.get_tree().create_timer(0.25).timeout
			for k in chars.size():
				if str(chars[k].get("name", "")) == cname:
					select(k, true)
					enter()
					return
		print("[lobby] auto-create: no %s in the list" % cname)
	elif args.has("lobby-create"):
		# Test: the creation screen; --lobby-create=race,job,sex picks one.
		await main.get_tree().create_timer(1.0).timeout
		open_create()
		var pick := str(args["lobby-create"]).split(",")
		if pick.size() == 3:
			while creator != null and not creator._setup.visible:
				await main.get_tree().process_frame
			if creator != null:
				await creator.test_pick(int(pick[0]), int(pick[1]), int(pick[2]))
			if creator != null and args.has("create-name"):
				# Test: type a name and press Create.
				await main.get_tree().create_timer(2.0).timeout
				creator._name.text = str(args["create-name"])
				creator._on_create()
	elif args.has("auto-enter"):
		await main.get_tree().create_timer(2.0).timeout
		print("[lobby] auto-enter")
		if args.has("char"):
			# Test: this character rather than the last one played.
			for k in chars.size():
				if str(chars[k].get("name", "")) == str(args["char"]):
					select(k, true)
		enter()


## Camera, fog and light of the lobby court instead of the world's.
func _stage() -> void:
	_stage_view()
	# The placed lights' bake, scaled (tests: --lobby-bake=k).
	var bake_k := float(main._args.get("lobby-bake", "2.0"))
	if bake_k != 1.0:
		for key in main._tiles:
			for pair in main._tiles[key].get("baked", []):
				(pair[0] as ShaderMaterial).set_shader_parameter("bake_gain", float(pair[1]) * bake_k)
	# A key light for the characters only (the desktop draws them well lit
	# against the dim court): their bodies sit on CHARACTER_LAYER.
	var cam: Camera3D = main.camera
	var key := DirectionalLight3D.new()
	key.name = "LobbyKey"
	key.light_cull_mask = main.CHARACTER_LAYER
	key.light_energy = float(main._args.get("lobby-key", "1.1"))
	key.light_color = Color(0.92, 0.95, 1.0)
	key.shadow_enabled = false
	main.add_child(key)
	key.global_basis = Basis.looking_at(-(cam.global_basis.z) * -1.0 + Vector3(0.4, -0.5, 0.0), Vector3.UP)


## The court's camera, fog, ambient and sun (again after character creation).
func _stage_view() -> void:
	var cam: Camera3D = main.camera
	cam.fov = FOV
	cam.global_position = main._l2_to_world(CAMERA)
	var k := TAU / 65536.0
	var yaw := float(CAMERA_YAW) * k
	var pitch := float(CAMERA_PITCH) * k
	# UE2 heading (x forward, yaw about z) into the world's swapped axes.
	var dir_l2 := Vector3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
	var ahead: Vector3 = main._l2_to_world(dir_l2) * 1000.0
	cam.look_at(cam.global_position + ahead, Vector3.UP)
	var env: Environment = main._env
	if env != null:
		# Linear: the world's filmic curve lifted every colour here, the
		# fog most (measured against the desktop's screenshot).
		env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		env.background_mode = Environment.BG_COLOR
		env.background_color = FOG
		env.fog_light_color = FOG_LIGHT
		env.fog_depth_begin = FOG_RANGE.x
		env.fog_depth_end = FOG_RANGE.y
		env.fog_density = float(main._args.get("lobby-fog", "0.45"))
		env.fog_sun_scatter = 0.0
		env.fog_sky_affect = 1.0
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		# The court's ZoneInfo (23_14_lobby group) AmbientVector 0.26, 0.235,
		# 0.217, doubled the way UE2 modulates lighting 2x: a dim warm grey
		# that turns the pale-blue ice floor texture the desktop's dark grey.
		env.ambient_light_color = Color(0.52, 0.47, 0.434)
		env.ambient_light_energy = float(main._args.get("lobby-amb", "0.5"))
	if main._sky != null:
		main._sky.visible = false
	# The world's clock would repaint fog and sun every game minute.
	main._clock_speed = 0.0
	main._applied_hour = main._hour
	if main.sun != null:
		main.sun.light_color = Color(0.78, 0.86, 1.0)
		main.sun.light_energy = float(main._args.get("lobby-sun", "0.0"))


# ------------------------------------------------------------ characters

func _on_characters(list: Array) -> void:
	var keep_name := ""
	if selected >= 0 and selected < chars.size():
		keep_name = str(chars[selected].get("name", ""))
	var had := chars.size()
	if creator != null and list.size() > had:
		# Created: back to the list, the new character selected.
		creator.close()
	chars = list
	for b in _bodies:
		if b.get("node") != null:
			(b["node"] as Node).queue_free()
	_bodies = []
	for i in chars.size():
		_bodies.append(_make_body(i))
	# A new character is selected; else the same one as before; else the
	# last one played.
	var pick := -1
	if chars.size() > had and had > 0:
		pick = chars.size() - 1
	for i in chars.size():
		if pick < 0 and keep_name != "" and chars[i]["name"] == keep_name:
			pick = i
	for i in chars.size():
		if pick < 0 and chars[i].get("last_used", false):
			pick = i
	if pick < 0 and not chars.is_empty():
		pick = 0
	selected = -1
	ui.rebuild()
	if pick >= 0:
		select(pick, true)
	else:
		ui.refresh()
	_fetch_gear()


## Gear the APK does not carry (content packs): fetched once per file, then
## the row is rebuilt dressed in it.
var _gear_tried := {}

func _fetch_gear() -> void:
	var need := false
	for c in chars:
		for f in Chars.files_for(Chars.appearance(c)):
			if not _gear_tried.has(f) and not ResourceLoader.exists(f) and not FileAccess.file_exists(f):
				_gear_tried[f] = true
				need = true
	if not need:
		return
	for c in chars:
		await main._dress_ready(Chars.appearance(c))
	_on_characters(chars)


func _back_spot(i: int) -> Vector3:
	var n := maxi(chars.size(), 1)
	var x := (float(i) - float(n - 1) * 0.5) * BACK_GAP
	return Vector3(CAMERA.x + x, CAMERA.y - BACK_DIST, FLOOR_Z)


func _make_body(i: int) -> Dictionary:
	var rec := {"node": null, "anim": null, "clips": {}, "goal": Vector3.INF}
	# The character's own body, dressed from its list entry (chars.gd);
	# the fixed exploring body when no race bodies are exported.
	var body: Node3D = null
	var family := ""
	var built: Dictionary = main.build_character(chars[i])
	if not built.is_empty():
		body = built["node"]
		family = str(built["family"])
		rec["weapons"] = built["weapons"]
		# The name goes over this body's own crown (an orc stands taller).
		var crown: float = Chars.crown(body)
		if crown > 10.0 and crown < 200.0:
			rec["head"] = crown + 2.0   # main.gd HEAD_GAP
	else:
		if not main._npc_protos.has(_glb):
			main._load_proto(_glb)
		var proto = main._npc_protos.get(_glb)
		if proto == null:
			return rec
		body = proto.instantiate() if proto is PackedScene else (proto as Node).duplicate()
		Chars.unmirror(body)
	var holder := Node3D.new()
	holder.name = "LobbyChar%d" % i
	holder.add_child(body)
	main.add_child(holder)
	main._flatten_specular(holder)
	for gi in main._descendants(holder):
		if gi is GeometryInstance3D:
			(gi as GeometryInstance3D).layers = main.CHARACTER_LAYER
	var at: Vector3 = main._l2_to_world(_back_spot(i))
	holder.global_position = at
	_face_camera(holder)
	rec["node"] = holder
	for n in main._descendants(body):
		if n is AnimationPlayer:
			rec["anim"] = n
			break
	if rec.has("weapons") and not rec["weapons"].is_empty():
		main._arm(body, main.Chars.DIR.get_base_dir().get_base_dir(), rec["weapons"])
	var anim: AnimationPlayer = rec["anim"]
	if anim != null and family != "":
		for key in ["wait", "walk"]:
			var nm: String = main.Chars.clip(anim, key, family)
			if nm != "":
				rec["clips"][key] = nm
				anim.get_animation(nm).loop_mode = Animation.LOOP_LINEAR
	if anim != null:
		for nm in anim.get_animation_list():
			var low: String = nm.to_lower()
			for key in ["wait", "walk"]:
				if low.begins_with(key) and not rec["clips"].has(key):
					rec["clips"][key] = nm
					anim.get_animation(nm).loop_mode = Animation.LOOP_LINEAR
		_play(rec, "wait")
	return rec


func _face_camera(n: Node3D, turn := 0.0) -> void:
	var to: Vector3 = main.camera.global_position - n.global_position
	to.y = 0.0
	if to.length() > 1.0:
		n.rotation.y = atan2(-to.x, -to.z) + turn


func _play(rec: Dictionary, key: String) -> void:
	var anim: AnimationPlayer = rec.get("anim")
	if anim == null or not rec["clips"].has(key):
		return
	if anim.current_animation != rec["clips"][key]:
		anim.play(rec["clips"][key], 0.2)


## Pick a character: the previous one walks back to its place in the row,
## this one walks up to the front.
func select(i: int, instant := false) -> void:
	if i < 0 or i >= chars.size() or i == selected:
		return
	if selected >= 0 and selected < _bodies.size():
		_walk(_bodies[selected], _back_spot(selected), instant)
	selected = i
	_walk(_bodies[i], FRONT, instant)
	ui.refresh()
	_prefetch_soon()


func _walk(rec: Dictionary, to_l2: Vector3, instant: bool) -> void:
	var n: Node3D = rec.get("node")
	if n == null:
		return
	var to: Vector3 = main._l2_to_world(to_l2)
	if instant:
		n.global_position = to
		rec["goal"] = Vector3.INF
		_face_camera(n, FRONT_TURN if to_l2 == FRONT else 0.0)
		_play(rec, "wait")
		return
	rec["goal"] = to


func _process(delta: float) -> void:
	for rec in _bodies:
		var goal: Vector3 = rec["goal"]
		var n: Node3D = rec.get("node")
		if goal == Vector3.INF or n == null:
			continue
		var d := goal - n.global_position
		d.y = 0.0
		var step := WALK * delta
		if d.length() <= step:
			n.global_position = goal
			rec["goal"] = Vector3.INF
			_face_camera(n, FRONT_TURN if main._l2_to_world(FRONT).distance_to(goal) < 1.0 else 0.0)
			_play(rec, "wait")
		else:
			n.global_position += d.normalized() * step
			n.rotation.y = atan2(-d.x, -d.z)
			_play(rec, "walk")
	if creator != null:
		return
	_thunder_t -= delta
	if _thunder_t <= 0.0:
		_thunder_t = randf_range(18.0, 40.0)
		UI.play("AmbSound3/f_thunder", -10.0)


## Screen position of a character's head, for its name over it.
func head_screen(i: int) -> Vector2:
	if i < 0 or i >= _bodies.size() or _bodies[i].get("node") == null:
		return Vector2.INF
	var at: Vector3 = (_bodies[i]["node"] as Node3D).global_position + 		Vector3(0, float(_bodies[i].get("head", 46.0)), 0)
	var cam: Camera3D = main.camera
	if cam.is_position_behind(at):
		return Vector2.INF
	return cam.unproject_position(at)


## A tap in the 3D view on a character selects it.
func pick_at(screen: Vector2) -> bool:
	var cam: Camera3D = main.camera
	var best := -1
	var best_d := INF
	for i in _bodies.size():
		var n: Node3D = _bodies[i].get("node")
		if n == null:
			continue
		for h in [10.0, 30.0, 50.0]:
			var p := n.global_position + Vector3(0, h, 0)
			if cam.is_position_behind(p):
				continue
			var d := cam.unproject_position(p).distance_to(screen)
			if d < best_d:
				best_d = d
				best = i
	var reach := 40.0 * float(ui.u)
	if best >= 0 and best_d < reach:
		UI.click()
		select(best)
		return true
	return false


# ------------------------------------------------------------------ flow

func enter() -> void:
	if selected < 0 or selected >= chars.size():
		return
	if int(chars[selected].get("delete_seconds", 0)) > 0:
		ui.message("This character is marked for deletion. Restore it first.", true)
		return
	if _fake:
		ui.message("(test) would enter the world as %s" % chars[selected]["name"])
		return
	ui.message("Entering the world as %s..." % chars[selected]["name"])
	main.get_node("/root/Net").select(chars[selected], selected)


func _on_selected(_info: Dictionary) -> void:
	UI.music([])
	main.get_tree().change_scene_to_file("res://main.tscn")


func _on_failed(text: String) -> void:
	if not hidden:
		relogin(text)


## The login screen hands over: show the panels, draw the 3D again, the
## lobby's own sound.
func reveal() -> void:
	hidden = false
	if _layer != null:
		_layer.visible = true
	if ui != null:
		ui.visible = true
	main.get_viewport().disable_3d = false
	Input.emulate_mouse_from_touch = true
	UI.music(["music/INTRO", "AmbSound3/f_wind", "AmbSound3/f_breath"], -6.0,
			{"AmbSound3/f_wind": -14.0, "AmbSound3/f_breath": -16.0})
	if ui != null:
		ui.rebuild()
	_prefetch_soon()


## Create (lobby_ui.gd): the desktop's creation screen over Lobby02.
func open_create() -> void:
	if creator != null:
		return
	creator = CharCreate.new()
	creator.lobby = self
	creator.main = main
	_layer.add_child(creator)
	ui.visible = false
	creator.open()


## Back from creation (Previous, or the character was made).
func end_create() -> void:
	if creator == null:
		return
	if not creator.closing:
		creator.close()
		return
	creator.queue_free()
	creator = null
	_stage_view()
	ui.visible = not hidden
	ui.rebuild()
	if selected >= 0 and selected < _bodies.size():
		_walk(_bodies[selected], FRONT, true)


func set_bodies_visible(v: bool) -> void:
	for b in _bodies:
		if b.get("node") != null:
			(b["node"] as Node3D).visible = v


func create(name: String, race: int, female: bool, class_id: int, hair: int, colour: int, face: int) -> void:
	if _fake:
		var list := chars.duplicate()
		list.append({"name": name, "level": 1, "class_id": class_id, "race": race, "female": female,
			"hp": 100.0, "max_hp": 100.0, "mp": 50.0, "max_mp": 50.0, "sp": 0, "exp": 0,
			"karma": 0, "delete_seconds": 0, "vitality": 20000})
		_on_characters(list)
		return
	main.get_node("/root/Net").create_character(name, race, female, class_id, hair, colour, face)


func delete_selected() -> void:
	if selected < 0:
		return
	if _fake:
		var list := chars.duplicate(true)
		list[selected]["delete_seconds"] = 0 if int(list[selected]["delete_seconds"]) > 0 else 7 * 86400
		_on_characters(list)
		return
	var net := main.get_node("/root/Net")
	if int(chars[selected].get("delete_seconds", 0)) > 0:
		net.restore_character(selected)
	else:
		net.delete_character(selected)


# ------------------------------------------------------------- prefetch
#
# While the player looks at the list, what the world will ask for first is
# fetched in the background: the selected character's map tile and its
# effects, the NPC bodies around where it stands, then the neighbouring
# tiles the world streams in next. Enter World then loads from the phone
# instead of waiting on downloads. One pack at a time; picking another
# character starts over for that one (packs already fetched stay).

const PREFETCH_DELAY := 1.5      # s on one character before fetching starts
const PREFETCH_NPC_RANGE := 5000.0
const PREFETCH_NEIGHBOURS := 3
var _prefetch_gen := 0
var _prefetched := {}            # pack name -> true (done or tried)


func _prefetch_soon() -> void:
	if _fake or hidden or selected < 0 or selected >= chars.size():
		return
	_prefetch_gen += 1
	var gen := _prefetch_gen
	await main.get_tree().create_timer(PREFETCH_DELAY).timeout
	if gen != _prefetch_gen or not is_inside_tree():
		return
	await _prefetch(chars[selected], gen)


func _prefetch(c: Dictionary, gen: int) -> void:
	var content := main.get_node_or_null("/root/Content")
	if content == null:
		return
	await content.refresh_manifest()
	var at := Vector2(float(c.get("x", 0)), float(c.get("y", 0)))
	var tx := floori(at.x / main.TILE_UNITS) + 20
	var ty := floori(at.y / main.TILE_UNITS) + 18
	var key := "%d_%d" % [tx, ty]
	var t0 := Time.get_ticks_msec()
	var names: Array = [content.tile_pack(key), "tilefx_" + key]
	# NPC bodies near the spawn point (the tile's NPC list ships in core).
	var npc_list := "res://tiles/npcs/%s.npcs.json" % key
	if FileAccess.file_exists(npc_list):
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(npc_list))
		if data is Dictionary:
			var seen := {}
			for rec in data.get("npcs", []):
				var d := at.distance_to(Vector2(float(rec.get("x", 0)), float(rec.get("y", 0))))
				var glb := "res://tiles/npcs/" + str(rec.get("glb", ""))
				if d < PREFETCH_NPC_RANGE and not seen.has(glb):
					seen[glb] = true
					names.append(content.npc_pack(glb))
	# The neighbours the world streams in first (main._stream_tiles), nearest
	# first. A browser keeps packs in memory: only the character's own tile.
	if not OS.has_feature("web"):
		var near := []
		for dy in [-1, 0, 1]:
			for dx in [-1, 0, 1]:
				if dx == 0 and dy == 0:
					continue
				var k := "%d_%d" % [tx + dx, ty + dy]
				var r := Rect2((tx + dx - 20) * main.TILE_UNITS, (ty + dy - 18) * main.TILE_UNITS,
					main.TILE_UNITS, main.TILE_UNITS)
				var dist: float = main._rect_distance(r, at)
				if dist <= main.STREAM_IN and content.tile_pack(k) != "":
					near.append([dist, k])
		near.sort_custom(func(a, b): return a[0] < b[0])
		for n in near.slice(0, PREFETCH_NEIGHBOURS):
			names.append(content.tile_pack(n[1]))
			names.append("tilefx_" + str(n[1]))
	var fetched := 0
	for name in names:
		if gen != _prefetch_gen or not is_inside_tree():
			return
		if str(name) == "" or _prefetched.has(name):
			continue
		# Creation downloads its own scene: wait for it to finish.
		while creator != null and is_inside_tree() and gen == _prefetch_gen:
			await main.get_tree().create_timer(0.5).timeout
		_prefetched[name] = true
		if await content.ensure(str(name)):
			fetched += 1
	if fetched > 0:
		print("[lobby] prefetched %d packs for %s (%s) in %.1f s" % [fetched, c.get("name", ""), key,
			(Time.get_ticks_msec() - t0) / 1000.0])


## Back to the login screen (the desktop's Re-Login).
func relogin(message := "") -> void:
	var net := main.get_node_or_null("/root/Net")
	if net != null:
		net.disconnect_all()
		net.world_args = {}
	if message != "":
		print("[lobby] " + message)
	main.get_tree().change_scene_to_file("res://login.tscn")


## Test: every mesh whose box holds `at` (world), with its materials.
func _probe(at: Vector3) -> void:
	for n in main._descendants(main):
		var boxes: Array = []
		var mesh: Mesh = null
		if n is MeshInstance3D and n.mesh != null:
			mesh = n.mesh
			boxes.append(n.global_transform * mesh.get_aabb())
		elif n is MultiMeshInstance3D and n.multimesh != null and n.multimesh.mesh != null:
			mesh = n.multimesh.mesh
			for i in n.multimesh.instance_count:
				boxes.append(n.global_transform * n.multimesh.get_instance_transform(i) * mesh.get_aabb())
		for bx in boxes:
			var g: AABB = bx.grow(4.0)
			if g.has_point(at) or (g.has_point(at + Vector3(0, 30, 0))):
				var names := []
				for si in mesh.get_surface_count():
					var m := mesh.surface_get_material(si)
					if n is GeometryInstance3D and n.material_override != null:
						m = n.material_override
					names.append(m.resource_name if m != null else "-")
				print("[probe] %s %s y %.0f..%.0f %s" % [n.name, mesh.resource_name, bx.position.y, bx.end.y, names])
				break
