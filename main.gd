extends Node3D
##
## Tile viewer for the converted Lineage 2 world.
##
## Loads a .glb produced by ../converter/scene_export.py at RUNTIME with
## GLTFDocument, rather than importing it in the editor. The streamed asset
## pack will work the same way, so this is the code path that ships rather
## than a convenience for development.
##
## World units are raw Lineage 2 units, not metres. A map tile is 32768 units
## across and a human is roughly 24 units tall, so one unit is about 8 cm.
## Keeping the server's own units means positions from NpcInfo and friends drop
## straight in later with no conversion layer to get wrong.
##
## Command line:
##   --tile=<path.glb>       tile to load (default: the newest in ../out)
##   --at=x,y,z              camera start, in L2 world coordinates
##   --look=x,y,z            point to face on start
##   --shot=<path.png>       render a few frames, save a screenshot, quit
##   --shot-frames=<n>       frames to settle before the screenshot
##   --body=... --enchant=<n> the offline body's weapon at +n (its glow)
##

const UI_L2 := preload("res://ui/l2ui.gd")
const FAR_PLANE := 80000.0   # the sky room's corners must fit (SKY_RADIUS * sqrt 3)
## World geometry is cut into square cells of this many L2 units (the BSP by
## triangle, prop batches by placement). A phone's renderer picks the lights
## an object pays for from that object's bounds and culls by them, so one
## tile-wide batch is lit by 8 arbitrary lights on every pixel and is never
## culled. Cells the size of a street block fix both.
const WORLD_CELL := 2048.0
const NEAR_PLANE := 4.0
const BASE_SPEED := 900.0
## Horizontal field of view, in degrees.
##
## Godot's Camera3D.fov is VERTICAL by default, so a value that looks sane in
## the inspector becomes very wide once the window is 16:9: the old 68 was
## 100 degrees across, which reads as a fisheye and makes the whole scene
## smear when you pan. KEEP_WIDTH below makes this number mean what it says.
## Lineage 2 sits around 65.
const DEFAULT_FOV := 65.0
## Gain applied to a light's normalised brightness (LightBrightness / 255).
##
## Godot's non-physical omni light reaches `energy` at zero distance, so any
## gain much above 1 turns every surface near a lamp pure white. That is what
## an earlier value of 60 did: the Giran cathedral facade blew out into blank
## panels that read as missing walls, not as bad lighting. Calibrating against
## a big interior alone hides it, because there the nearest surface is metres
## away.
const DEFAULT_LIGHT_ENERGY := 6.0
## Camera pitch (radians below the horizon) past which swimming dives.
const SWIM_DIVE_PITCH := 0.5
## Hard ceiling, so the handful of brightness-300 lights cannot blow out.
const MAX_LIGHT_ENERGY := 4.0

var camera: Camera3D
var hud: Label
## Loaded tiles by key ("19_21"): each is a Dictionary, see _load_tile.
var _tiles := {}
var _tile_loading := ""        # key being loaded, one at a time
var _tiles_missing := {}       # keys with no exported data
var _world_dir := ""           # folder or res:// path holding <key>.glb
var _npcs_dir := ""            # folder holding <key>.npcs.json
var _args := {}
const TILE_UNITS := 32768.0
## Must match converter/tile_export.py FORMAT_VERSION.
const TILE_FORMAT := 2
## Every tile touching the 3x3 around the character stays loaded, so a
## neighbour has a whole tile's walk (100 s at running speed) to come in
## rather than the few seconds an edge-triggered radius allowed. STREAM_OUT
## only decides when a tile that has left the 3x3 is dropped. Collision is
## built separately, when the character comes within COLLISION_NEAR of the
## tile: it is the most expensive stage and useless until then.
var STREAM_OUT := 2000.0       # unload this far outside the resident set
## ...but a neighbour only joins the set once its edge is this close. The
## fog is complete at 34000, so from the middle of a tile the four edge
## neighbours (16384 away) show and the diagonals (23000+) are mostly fog:
## they now come in only when the character heads for that corner. On
## arrival the phone used to load all eight neighbours back to back, which
## was the stutter of the first minute; this halves it. Still a minute's
## run of warning at the server's running speed.
var STREAM_IN := 20000.0
## How many tiles stay loaded at once, nearest first. Measured in Gludio:
## one tile 275 MB of memory and 204 MB of video memory, and every extra
## tile about 26 and 40 more, so the whole 3x3 costs roughly a gigabyte.
## That is comfortable on the 8 GB phone this is developed against; Low
## drops to five for smaller devices.
var MAX_TILES := 0
var _tile_budget := 5
var COLLISION_NEAR := 3000.0   # build a loaded tile's collision this close
## Work done per frame while a tile streams in. A fixed "yield every N
## items" is wrong on a phone: at 20 fps every yield costs 50 ms of wall
## clock, so fine slicing turned a 4 s tile into half a minute of waiting.
## A fixed number of MILLISECONDS is wrong too, in the other direction: 22 ms
## on top of a phone frame that already costs 50 ms is a 44% longer frame,
## which is what made the first minute after a start stutter while the eight
## neighbours came in. The slice is now whatever is left of a 30 fps frame,
## and never less than a seventh of a slower one, so a tile arriving costs
## roughly 15% of the framerate on a slow device instead of half of it. It
## takes proportionally longer to arrive, which the 3x3 resident set exists
## to afford: a neighbour has a whole tile's walk to be ready.
const LOAD_BUDGET_MS := 22.0   # ceiling, used when frames are cheap
const MIN_SLICE_MS := 2.0
const TARGET_FRAME_MS := 33.3  # the frame time the loader tries not to spoil
const SLOW_FRAME_SHARE := 0.15 # ... or this much of an already slow frame
## Quiet gap after a tile lands before the next one starts, so the frames in
## between are clean and the engine can compile the shaders the new tile just
## introduced without competing with the loader.
const STREAM_GAP_MS := 1500
## Frames slower than this are reported once, with what was loading.
const HITCH_MS := 70.0
var _stream_ready_at := 0
## --load-budget=N pins the slice to N ms (0 = adapt), for measuring.
var _fixed_slice := 0.0
## Smoothed cost of a frame with the loader's own time taken out of it.
var _frame_ms := 16.0
var _load_ms := 0.0
## During the first load there is no game to protect, only a bar to animate,
## so the budget is far bigger: yielding every 22 ms there spent nearly half
## the wall clock waiting for frames (10 s instead of 4 s for a town).
const INITIAL_BUDGET_MS := 150.0
var _budget_at := 0
var _stage_name := ""          # which loading stage is running, for [hitch]
## Per-step timing of the tile being loaded: _mark() names the step that
## runs next (so a [hitch] line says exactly which one froze the frame) and
## books the wall time of the one before; the tile's [steps] line lists
## them. The run a step does WITHOUT yielding is what freezes a frame; the
## hitch lines give that, these totals give where the seconds go.
var _steps := {}
var _step_at := 0


func _mark(name: String) -> void:
	var now := Time.get_ticks_msec()
	if _stage_name != "" and _step_at > 0:
		_steps[_stage_name] = int(_steps.get(_stage_name, 0)) + now - _step_at
	_stage_name = name
	_step_at = now
## Materials whose name says water: their UV scrolls so the surface moves.
var _water_mats: Array = []
var _sub_threads := true
var _debug_mats := false
var sun: DirectionalLight3D

## Quality presets, cycled from the touch overlay or the M key. Phones start
## on Medium. Each preset sets the five things that cost the most on a
## phone: 3D render scale, MSAA, sun shadows, how far placed lights reach,
## and how far NPCs animate and draw.
const QUALITY_NAMES := ["Low", "Medium", "High"]
const QUALITY := [
	{"scale": 0.5, "msaa": false, "shadow": false, "splits": 2,
	 "shadow_dist": 3000.0, "light_fade": 900.0, "light_range": 700.0,
	 "vis_mul": 0.6, "npc_anim": 1200.0, "npc_vis": 2500.0, "tiles": 5},
	{"scale": 0.7, "msaa": false, "shadow": true, "splits": 2,
	 "shadow_dist": 5000.0, "light_fade": 1800.0, "light_range": 1400.0,
	 "vis_mul": 1.0, "npc_anim": 2000.0, "npc_vis": 4500.0, "tiles": 9},
	{"scale": 1.0, "msaa": true, "shadow": true, "splits": 4,
	 "shadow_dist": 9000.0, "light_fade": 0.0, "light_range": 0.0,
	 "vis_mul": 1.6, "npc_anim": 2500.0, "npc_vis": 7000.0, "tiles": 9},
]
var _quality := 2
var _npc_anim_range := 2500.0
var _anim_check_ms := 0           # last _throttle_npc_animation

var _yaw := 0.0
var _pitch := -0.18
var _speed_mul := 1.0
## A tap on the sky while flying: how far past us (world units) to fly.
const SKY_TAP_DIST := 1500.0
var _captured := false
# Player mode (default): a character on the floor with an orbit camera.
# --fly keeps the free camera for measurements and debugging.
const PlayerScript := preload("res://player.gd")
const LobbyScript := preload("res://lobby.gd")
const Chars := preload("res://chars.gd")
const UIKit := preload("res://ui/l2ui.gd")
const OptionsWnd := preload("res://ui/options_wnd.gd")
const KeepAlive := preload("res://keep_alive.gd")
const StreamNative := preload("res://stream_native.gd")
const ClanCache := preload("res://ui/clan_cache.gd")
const HudWindows := preload("res://ui/hud_windows.gd")
const TerrainTile := preload("res://terrain.gd")
## The character screen's map (export_tile.py Lobby01 -> out/lobby).
const LOBBY_TILE := "res://tiles/lobby/Lobby01.glb"
## Lobby mode (--lobby, which the login screen sets): the character screen
## instead of the world; see lobby.gd.
var _lobby: Node = null
var player: Node3D = null
var _fly := false
var _cam_dist := 320.0
var _flag: Node3D = null
var _click_pos := Vector2.INF   # LMB press, for click-vs-drag
var _tap_pos := Vector2.INF     # touch press, for tap-vs-drag
var _tap_time := 0
var _tap_travel := 0.0          # finger travel since the press, px
var _click_travel := 0.0        # mouse travel with LMB held, px
var _shot_path := ""
var _flash_last := 1.0
var _shot_frames := 6
var _frame := 0
var _frame_times: Array[float] = []
var _stats := {}
var _fov := DEFAULT_FOV
var _no_sun_shadow := false
var _args_near := NEAR_PLANE
var _shadow_normal_bias := 2.0
var _shadow_bias := 0.15
var _no_sun := false
var _show_touch := false
var _cull_mode := -1
var _light_range_cap := 0.0
var _dynamic_lights := false
var _scale_override := 0.0
var _no_terrain := false
var _no_npcs := false
var _gpu_ms_sum := 0.0
var _max_delta := 0.0
var _cpu_ms_sum := 0.0
var _pending_light_radius := 1600.0
## [node, AnimationPlayer] per placed NPC, for distance-based pausing.
var _npc_players: Array = []
## Bodies whose materials have had their specular turned off already.
var _specular_flat := {}

## Names and titles over heads, and the target window (nameplates.gd).
const NamePlatesScript := preload("res://nameplates.gd")
var _plates: Control = null
var _player_name := "Adventurer"   # until the network hands us the real one
## The targeted NPC's record, or empty. A tap on an NPC targets it, a second
## tap on the same one walks up to it, a tap on the target window clears it;
## a tap on the ground keeps it, as the client does.
var target := {}
var _target_ring: MeshInstance3D = null
const GeoScript := preload("res://geo.gd")
const VehiclesScript := preload("res://vehicles.gd")
const ItemTooltip := preload("res://ui/item_tooltip.gd")
## Boats and airships and their riders (vehicles.gd).
var _vehicles = VehiclesScript.new(self)
var _geo = GeoScript.new()
var _geo_tick := 0.0
var _debug_target_id := 0          # --target=<npc id>: target it on load
var _npc_load_ms := 0
var _npc_dup_ms := 0
## Beyond this many units an NPC's skeleton stops updating. A thousand
## animated skeletons across a tile cost more than the whole town's geometry,
## and at this distance a figure is a few pixels tall anyway.
const NPC_ANIM_RANGE := 2500.0


func _ready() -> void:
	ItemTooltip.world = ""   # the server says so again (L2CR_WORLD)
	# The login screen turns touch-as-mouse on for its buttons and fields;
	# here touch is handled directly and the emulated copy turns the camera.
	Input.emulate_mouse_from_touch = false
	var args := _parse_args()
	_fov = clampf(float(args.get("fov", str(DEFAULT_FOV))), 30.0, 120.0)
	_no_sun_shadow = args.has("no-sun-shadow")
	_args_near = clampf(float(args.get("near", str(NEAR_PLANE))), 1.0, 500.0)
	_shadow_normal_bias = clampf(float(args.get("shadow-normal-bias", "2.0")),
		0.0, 32.0)
	_shadow_bias = clampf(float(args.get("shadow-bias", "0.15")), 0.0, 8.0)
	_no_sun = args.has("no-sun")
	_no_import = args.has("no-import")
	_show_touch = args.has("touch")
	# The browser build too: the player's layout, no developer overlays.
	_as_mobile = OS.has_feature("mobile") or OS.has_feature("web") or args.has("as-mobile")
	# --cull=back|front forces a cull mode on every material (the exporter
	# writes everything double-sided); --light-range=N caps placed lights.
	var cull: String = args.get("cull", "")
	if cull == "back":
		_cull_mode = BaseMaterial3D.CULL_BACK
	elif cull == "front":
		_cull_mode = BaseMaterial3D.CULL_FRONT
	_light_range_cap = float(args.get("light-range", "0"))
	# Phone-only render settings (shadow map 2048, 4x anisotropy) are the
	# ".mobile" overrides in project.godot.
	# Render-cost knobs, for measuring and for phones: --scale3d=0.6 renders
	# the 3D view at 60% and upscales; --no-msaa drops the 2x multisample.
	var vp := get_viewport()
	if args.has("scale3d"):
		# Up to 2.0 so the desktop can be made GPU-bound on purpose: 4x the
		# pixels of the window is the cheapest stand-in for a phone GPU.
		_scale_override = clampf(float(args["scale3d"]), 0.25, 2.0)
		vp.scaling_3d_scale = _scale_override
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	_no_terrain = args.has("no-terrain")
	_dynamic_lights = args.has("dynamic-lights")
	_no_npcs = args.has("no-npcs")
	_doors_open = args.has("doors-open")
	_fly = args.has("fly")
	_sub_threads = not args.has("no-sub-threads")
	_debug_mats = args.has("debug-mats")
	# --stream-in / --stream-out override the distances, for tests.
	_fixed_slice = float(args.get("load-budget", "0"))
	_player_name = str(args.get("name", _player_name))
	_online = args.has("online") and get_node_or_null("/root/Net") != null
	_debug_target_id = int(args.get("target", "0"))
	STREAM_OUT = float(args.get("stream-out", str(STREAM_OUT)))
	STREAM_IN = float(args.get("stream-in", str(STREAM_IN)))
	COLLISION_NEAR = float(args.get("collision-near", str(COLLISION_NEAR)))
	# 0 means "follow the quality preset"; --max-tiles pins it.
	MAX_TILES = int(args.get("max-tiles", "0"))
	if args.has("no-msaa"):
		vp.msaa_3d = Viewport.MSAA_DISABLED
	# Measurement switches: --aniso=0..4 (Viewport anisotropic level, 0 = off)
	# and --fsr (FSR 1 upscaling instead of bilinear).
	if args.has("aniso"):
		vp.anisotropic_filtering_level = int(args["aniso"]) as Viewport.AnisotropicFiltering
	# FSR 1 upscales the reduced render sharper than bilinear for a couple
	# of milliseconds; on by default on a phone, --no-fsr to compare.
	# Not in a browser: its renderer (Compatibility) has no FSR.
	_fsr = args.has("fsr") or (OS.has_feature("mobile") and not OS.has_feature("web") and not args.has("no-fsr"))
	_build_environment()
	view.m = self
	view.load_cfg()
	view.pace.apply = _apply_scale
	view.apply_gamma()
	_build_camera()
	_audio = AudioScript.new()
	CastAnimScript.on_clip = _clip_marks
	_audio.name = "Audio"
	_audio.world = self
	add_child(_audio)
	_skill_fx = SkillFxScript.new()
	_skill_fx.name = "SkillFx"
	_skill_fx.audio = _audio
	_skill_fx.radius_scale = _audio.RADIUS_SCALE
	add_child(_skill_fx)
	_build_hud()
	# --lobby-hidden: the login screen builds the lobby underneath itself
	# (login.gd) so the character screen appears at once; no loading screen
	# then, and the loader takes small slices so typing stays smooth.
	if args.has("lobby-hidden"):
		_fixed_slice = 30.0
	else:
		_build_loading()
	hud.visible = false
	if _overlay != null:
		_overlay.visible = false

	_args = args
	# --net-check: is the running Net the newest code (updater remaps)?
	if _args.has("net-check"):
		print("[net-check] send_say=%s" % get_node("/root/Net").has_method("send_say"))
	# The clock's start and speed come from the arguments, which the
	# environment (built just above) did not yet have.
	_hour = fposmod(float(args.get("hour", "12")), 24.0)
	_clock_speed = float(args.get("clock-speed", "1"))
	_apply_time(_hour)
	var path: String = args.get("tile", "")
	var lobby_mode := args.has("lobby")
	if lobby_mode:
		# No player, no streaming, no NPCs: a fixed stage (lobby.gd).
		_fly = true
		_no_npcs = true
		Input.emulate_mouse_from_touch = true
		if path == "":
			path = LOBBY_TILE
	else:
		# The front end's music (login loops, the lobby's wind) stops here.
		UIKit.music([])
	if path == "":
		path = _newest_tile()
		# A position (the server's, or --at) starts in the tile it lies in.
		if args.has("at") and path != "":
			var key_at := _tile_key_at(_l2_to_world(_vec(args["at"], Vector3.ZERO)))
			var cand := path.get_base_dir().path_join(key_at + ".glb")
			var content := get_node_or_null("/root/Content")
			if content != null:
				await content.refresh_manifest()
			if FileAccess.file_exists(cand) or _imported_twin(cand) != "" or \
					(content != null and content.has_tile(key_at)):
				path = cand
			else:
				push_warning("tile %s is not in this build; starting in %s" % [
					key_at, path.get_file()])
	if path == "":
		_fail("No tile given and none found. Run:\n" +
			"  python scene_export.py 22_22 --textures\n" +
			"then pass --tile=<path to .glb>")
		_finish_loading()
		return
	_world_dir = path.get_base_dir()
	_build_sky()   # needs _world_dir to find out/sky beside out/world
	var npcs_arg: String = args.get("npcs", "")
	if npcs_arg != "":
		_npcs_dir = npcs_arg.get_base_dir()
	elif path.begins_with("res://"):
		_npcs_dir = "res://tiles/npcs"
	else:
		_npcs_dir = _world_dir.path_join("../npcs")
	_npc_root = Node3D.new()
	_npc_root.name = "NPCs"
	add_child(_npc_root)

	# Preset before anything streams in, so the first pass uses its radius.
	# A phone starts on Low: measured on an Adreno 620 it is 25-29 fps
	# where Medium is 17 (the screen is 2400 px tall and the world's cost
	# is per pixel). The QUALITY button's choice is remembered.
	_apply_quality(int(args.get("quality", str(_saved_quality(
		0 if (OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios")) else (1 if OS.has_feature("web") else 2))))))
	if sun != null and not sun.shadow_enabled and not args.has("no-shadow-kick"):
		_shadow_kick = true
		sun.shadow_enabled = true

	var key := path.get_file().get_basename()
	var t: Dictionary = await _load_tile(key, path, true)
	if t.is_empty():
		_fail("Could not load %s" % path)
		_finish_loading()
		return

	_place_camera(args, t["stats"])
	if lobby_mode:
		_lobby = LobbyScript.new()
		_lobby.name = "Lobby"
		_lobby.main = self
		add_child(_lobby)
		_lobby.start(path)
	if not args.has("at") and not args.has("npc") and t["npcs_path"] != "" and not lobby_mode:
		_start_from_manifest(t["npcs_path"])

	# A test NPC: a skinned .glb from npc_export.py, dropped at an L2 position
	# with one of its clips looping.
	_stats["npc"] = ""
	if args.has("npc"):
		_stats["npc"] = _spawn_npc(String(args["npc"]),
			_l2_to_world(_vec(args.get("npc-at", "0,0,0"), Vector3.ZERO)),
			float(args.get("npc-yaw", "0")),
			String(args.get("npc-anim", "")))

	# --vehicle-test=<boat|airship>,x,y,z,heading: a vehicle at that L2 place
	# (vehicles.gd checks); --vehicle-go=x,y,z sends it there at 300/s.
	if args.has("vehicle-test"):
		var vt := str(args["vehicle-test"]).split(",")
		_vehicles.event("info", {"oid": 900001, "kind": vt[0], "x": float(vt[1]), "y": float(vt[2]),
			"z": float(vt[3]), "h": float(vt[4]) if vt.size() > 4 else 0.0})
		if args.has("vehicle-go"):
			var vg := str(args["vehicle-go"]).split(",")
			_vehicles.event("go", {"oid": 900001, "speed": 300, "x": float(vg[0]), "y": float(vg[1]), "z": float(vg[2])})

	if not _fly:
		await _progress(0.97, "Player")
		await _spawn_player(args, path, t["npcs_path"])
		# --vehicle-ride=x,y,z: us on the test vehicle's deck at that place.
		if args.has("vehicle-ride") and args.has("vehicle-test"):
			var vr := str(args["vehicle-ride"]).split(",")
			_vehicles.seat(_my_id, 900001, Vector3(float(vr[0]), float(vr[1]), float(vr[2])))

	await _progress(1.0, "Ready")
	_finish_loading()
	# Screenshot frames count from here, once the loading screen is gone.
	_frame = 0
	_shot_path = args.get("shot", "")
	_shot_frames = int(args.get("shot-frames", "6"))
	if _shot_path == "":
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	print("[tile] loaded %s" % path)
	if _shadow_kick:
		await get_tree().create_timer(1.0).timeout
		_shadow_kick = false
		_apply_debug(_debug)
		print("[quality] shadow kick done")
	elif _args.has("shadow-flip") and sun != null and sun.shadow_enabled:
		# Test: the mirror of the kick for presets that keep shadows.
		sun.shadow_enabled = false
		await get_tree().create_timer(1.0).timeout
		sun.shadow_enabled = true
		print("[quality] shadow flip done")
	if _args.has("debug"):
		_apply_debug(int(_args["debug"]))
	if _online:
		_go_online()


# ----------------------------------------------------------------- online
#
# With a real login (Net world_args carry "online") the world is the
# server's: the tile manifests only supply the npc id -> mesh index
# (_index_npcs), every NPC and other player comes from NpcInfo / CharInfo,
# moves by MoveToLocation / StopMove and leaves by DeleteObject, and the
# player's own taps and steering go back as MoveToLocation plus a
# ValidatePosition while moving. Records are the same dictionaries the
# offline placements use, so streaming, name plates, targets and weapons
# work unchanged; net ones carry "object_id" and are kept in _net_objects.

var _online := false
var _npc_index := {}          # npc template id -> manifest "ids" entry + "path"
var _net_objects := {}        # object id -> record
var _net_moving := {}         # object id -> true while it has a destination
var _fly_easing := {}         # object id -> true while a wyvern still turns / banks
var _net_missing := {}        # npc ids the build has no mesh for
var _my_id := 0
var death_options := {}          # the Die packet's restart choices (nameplates.gd)
var gauge := {}                  # SetupGauge over us: {color, current, max, at} (nameplates.gd)
var _net_ready := false       # UserInfo seen: the server has us IN_GAME
var _player_glb := ""
var _net_goal_sent := Vector3.INF
var _net_steer_t := 0.0
var _net_valid_t := 0.0
var _net_was_moving := false


func _index_npcs(data: Dictionary, base: String, initial: bool) -> int:
	var ids: Dictionary = data.get("ids", {})
	for key in ids:
		var info: Dictionary = ids[key]
		var glb := base.path_join(str(info.get("glb", "")))
		# Bodies load when an NPC of theirs first appears (_proto_ready):
		# most are content packs downloaded on first use.
		var entry := info.duplicate(true)
		entry["path"] = glb
		_npc_index[int(key)] = entry
	print("[net] npc index: %d ids, %d meshes" % [_npc_index.size(), _npc_protos.size()])
	return 0


## Is an NPC body loaded? If not, start getting it (loaded from the build
## when it is there, else downloaded as a content pack) and answer false;
## _stream_npcs spawns the NPC once it is.
var _proto_wait := {}
var _proto_failed_at := {}   # glb -> msec of the failed fetch / load
func _proto_ready(glb: String) -> bool:
	if _npc_protos.get(glb) != null:
		return true
	if _npc_protos.has(glb) and not _proto_wait.has(glb):
		# Tried and failed (a lost download): again after a while, or that
		# monster stays invisible - while it still fights - all session.
		if Time.get_ticks_msec() - int(_proto_failed_at.get(glb, 0)) < 15000:
			return false
		_npc_protos.erase(glb)
	if _proto_wait.has(glb):
		return false
	var content := get_node_or_null("/root/Content")
	var local := FileAccess.file_exists(glb) or ResourceLoader.exists(glb) or \
		(not _no_import and _imported_twin(glb) != "")
	if local or content == null:
		_load_proto(glb)
		return _npc_protos.get(glb) != null
	_proto_wait[glb] = true
	_fetch_proto(glb)
	return false


func _fetch_proto(glb: String) -> void:
	var ok: bool = await get_node("/root/Content").ensure_npc(glb)
	_proto_wait.erase(glb)
	if ok:
		_load_proto(glb)
	else:
		_npc_protos[glb] = null
	if _npc_protos.get(glb) == null:
		_proto_failed_at[glb] = Time.get_ticks_msec()


func _load_proto(glb: String) -> void:
	var tl := Time.get_ticks_msec()
	var twin := "" if _no_import else _imported_twin(glb)
	if twin != "":
		_npc_protos[glb] = load(twin)
	else:
		var proto: Node = _load_glb(glb) if FileAccess.file_exists(glb) else null
		if proto != null:
			_ensure_mipmaps(proto)
		_npc_protos[glb] = proto
	if _npc_protos.get(glb) == null:
		_proto_failed_at[glb] = Time.get_ticks_msec()
	_npc_load_ms += Time.get_ticks_msec() - tl


## --body=race:female:class:hair:colour:face:item,item... -> a record
## chars.gd reads (items fill the paperdoll by their Armorgrp/Weapongrp
## slot: the test puts each in the slot its kind goes to).
func _body_arg(text: String) -> Dictionary:
	var p := text.split(":")
	var doll := []
	doll.resize(26)
	doll.fill(0)
	if p.size() > 6:
		var idx := Chars.index()
		for s in p[6].split(",", false):
			var id := int(s)
			if idx.get("weapons", {}).has(str(id)):
				var w: Dictionary = idx["weapons"][str(id)]
				doll[Chars.SLOT_LHAND if w.get("shield", false) else Chars.SLOT_RHAND] = id
			elif idx.get("armor", {}).has(str(id)):
				var slots := {}
				for body in idx["armor"][str(id)]:
					for part in idx["armor"][str(id)][body]:
						slots[part[0]] = true
				var slot := Chars.SLOT_CHEST
				if slots.has("l") and not slots.has("u"):
					slot = Chars.SLOT_LEGS
				elif slots.has("g"):
					slot = Chars.SLOT_GLOVES
				elif slots.has("b"):
					slot = Chars.SLOT_FEET
				doll[slot] = id
			elif Chars.acc_index().get("hat", {}).has(str(id)):
				doll[Chars.SLOT_HAIR if doll[Chars.SLOT_HAIR] == 0 else Chars.SLOT_HAIR2] = id
			else:
				doll[Chars.SLOT_CLOAK] = id
	return {"race": int(p[0]) if p.size() > 0 else 0, "female": p.size() > 1 and p[1] == "1",
		"base_class": int(p[2]) if p.size() > 2 else 0,
		"hair_style": int(p[3]) if p.size() > 3 else 0, "hair_color": int(p[4]) if p.size() > 4 else 0,
		"face": int(p[5]) if p.size() > 5 else 0, "paperdoll": doll}


## chars.gd's loader: a body or part scene, imported twin first.
func _char_scene(path: String) -> Variant:
	var twin := "" if _no_import else _imported_twin(path)
	if twin != "":
		return load(twin)
	return _load_glb(path) if FileAccess.file_exists(path) else null


## Name plates sit this far over a character's crown (world units).
const HEAD_GAP := 2.0
## The player's plate height; measured from the dressed body (Chars.crown).
var player_head := 47.0

## A dressed player body for a server record, or {} (chars.gd).
func build_character(d: Dictionary) -> Dictionary:
	if Chars.index().is_empty():
		return {}
	var built := Chars.build(Chars.appearance(d), _char_scene)
	if built.is_empty():
		return {}
	_ensure_mipmaps(built["node"])
	_flatten_specular(built["node"])
	return built


## The whole-build index (npc_batch.py --index): every npc id whose body
## was exported for any tile, under the tile manifests' own entries, so an
## NPC a script spawns (not in any spawn list) still gets its body.
func _load_global_index() -> void:
	var path := _npcs_dir.path_join("index.json")
	if not FileAccess.file_exists(path):
		return
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(data) != TYPE_DICTIONARY:
		return
	var ids: Dictionary = data.get("ids", {})
	var added := 0
	for key in ids:
		if _npc_index.has(int(key)):
			continue
		var entry: Dictionary = ids[key].duplicate(true)
		entry["path"] = _npcs_dir.path_join(str(entry.get("glb", "")))
		_npc_index[int(key)] = entry
		added += 1
	print("[net] global npc index: %d more ids" % added)


## The server walking the character: MoveToPawn (to an NPC it will attack
## or talk to, stopping `distance` short) or a MoveToLocation we did not ask
## for. Taken as the local goal, and marked as sent so _net_tick does not
## echo it back as a new request (which would cancel the server's intent).
## Every 2 s a line of Godot's own monitors, for phone logs (adb logcat):
## where a frame's time goes - process (all scripts), physics, the render
## thread's CPU and the GPU - and the worst frame of the window, with what
## the loader was doing. The [hitch] lines only name the loader stage.
var _perf_t := 0.0
var _perf_worst := 0.0
var _perf_frames := 0
func _perf_log(delta: float) -> void:
	_perf_t += delta
	_perf_frames += 1
	_perf_worst = maxf(_perf_worst, delta * 1000.0)
	if _perf_t < 2.0:
		return
	var rid := get_viewport().get_viewport_rid()
	var vpq := get_viewport()
	print("[perf2] scale %.2f msaa %d shadow %s %dx%d" % [vpq.scaling_3d_scale, vpq.msaa_3d,
		sun.shadow_enabled if sun != null else false, vpq.get_visible_rect().size.x, vpq.get_visible_rect().size.y])
	print("[perf2] %.1f fps, worst %.0f ms | process %.1f ms, physics %.1f ms, render cpu %.1f, gpu %.1f | nodes %d, npcs %d, tiles %d, loading %s" % [
		_perf_frames / _perf_t, _perf_worst,
		Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		RenderingServer.viewport_get_measured_render_time_cpu(rid),
		RenderingServer.viewport_get_measured_render_time_gpu(rid),
		Performance.get_monitor(Performance.OBJECT_NODE_COUNT), _npc_alive, _tiles.size(),
		_tile_loading if _tile_loading != "" else "-"])
	_perf_t = 0.0
	_perf_frames = 0
	_perf_worst = 0.0


## TeleportToLocation for us (a gatekeeper, "Return to village"): the old
## surroundings are gone - the server re-sends what is around the new spot,
## but only after Appearing, which is how the client says it has arrived.
## The new spot's tile may still have to be downloaded and built: until it
## stands, with its collision, a black screen with the percentage covers the
## view and the character waits there frozen (placed before there was any
## ground, it would hang in the air where the server's height put it).
var _teleport := {}
var _teleport_layer: CanvasLayer = null
var _teleport_label: Label = null
var _stream_frac := 0.0      # stage of the tile streaming in (0..1)
var _teleport_slice := 0.0   # _fixed_slice to restore afterwards
const TELEPORT_TIMEOUT_MS := 120000

func _char_vehicle(oid: int, d: Dictionary) -> void:
	var rec: Dictionary = _net_objects.get(oid, {})
	if not rec.is_empty():
		_vehicles.char_info(rec, int(d.get("vehicle", 0)), Vector3(float(d["x"]), float(d["y"]), float(d["z"])))


func _arrive(at: Vector3) -> void:
	for oid in _net_objects.keys():
		_net_remove(oid)
	_vehicles.clear()
	_clear_target()
	dialog = {}
	player.stop()
	player.place(at)
	_net_goal_sent = Vector3.INF
	print("[net] teleported to L2 %d, %d, %d" % [roundi(at.x), roundi(at.z), roundi(at.y)])
	var key := _tile_key_at(at)
	if _teleport_done(key):
		_arrived(at)
		return
	if _teleport.is_empty():
		_teleport_slice = _fixed_slice
	_teleport = {"at": at, "key": key, "since": Time.get_ticks_msec(), "shown": 0.0}
	player.set_physics_process(false)
	player.set_process(false)
	# Nothing else is on screen: load in big slices, as the first tile does.
	_fixed_slice = INITIAL_BUDGET_MS
	_stream_ready_at = 0
	_show_teleport_screen()


## Is the tile under a teleport's destination standing, collision and all
## (or known to be missing, when there is nothing to wait for)?
func _teleport_done(key: String) -> bool:
	if _tiles_missing.has(key) or not _tile_exists(key):
		return true
	var t: Dictionary = _tiles.get(key, {})
	return not t.is_empty() and t["ready"] and t["body"] != null


## Per frame while a teleport waits: stream the tile in, show how far it is.
func _teleport_tick() -> void:
	var key: String = _teleport["key"]
	if _teleport_done(key) or Time.get_ticks_msec() - int(_teleport["since"]) > TELEPORT_TIMEOUT_MS:
		var at: Vector3 = _teleport["at"]
		_teleport = {}
		_fixed_slice = _teleport_slice
		if _teleport_layer != null:
			_teleport_layer.queue_free()
			_teleport_layer = null
			_teleport_label = null
		player.set_physics_process(true)
		player.set_process(true)
		player.place(at)
		_stream_ready_at = Time.get_ticks_msec() + _stream_gap()
		UIKit.play("SkillSound/teleport_in", -6.0)
		_arrived(at)
		return
	if _tile_loading == "":
		_stream_ready_at = 0
		_stream_tiles()
	var f := 0.0
	if _tile_loading == key:
		f = _stream_frac
	elif _tiles.has(key):
		f = 0.9   # built, its collision still to come
	_teleport["shown"] = maxf(float(_teleport["shown"]), minf(f, 0.99))
	if _teleport_label != null:
		_teleport_label.text = "Loading... %d%%" % roundi(float(_teleport["shown"]) * 100.0)


func _arrived(at: Vector3) -> void:
	get_node("/root/Net").send_appearing()
	print("[net] arrived at L2 %d, %d, %d; Appearing sent" % [
		roundi(at.x), roundi(at.z), roundi(at.y)])


func _show_teleport_screen() -> void:
	if _teleport_layer != null:
		return
	_teleport_layer = CanvasLayer.new()
	_teleport_layer.layer = 11
	add_child(_teleport_layer)
	var vp := get_viewport().get_visible_rect().size
	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.size = vp
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	_teleport_layer.add_child(bg)
	var u := UIKit.unit(vp)
	_teleport_label = Label.new()
	_teleport_label.text = "Loading... 0%"
	_teleport_label.add_theme_font_size_override("font_size", 14 * u)
	_teleport_label.add_theme_color_override("font_color", Color(0.93, 0.85, 0.66))
	_teleport_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_teleport_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_teleport_label.size = vp
	bg.add_child(_teleport_label)


func _server_moves_me(d: Dictionary) -> void:
	if player == null or player.dead:
		return
	var to := _l2_to_world(d["to"])
	var dest := to
	if d.has("distance"):
		# Toward an object (an NPC talked to, a target attacked or cast at,
		# an item picked up): no longer the ground spot tapped before.
		_hide_flag()
		var from := player.global_position
		var flat := Vector3(to.x - from.x, 0.0, to.z - from.z)
		var keep := float(d["distance"]) * 0.9
		if flat.length() <= keep:
			return
		dest = to - flat.normalized() * keep
	elif player.goal != Vector3.INF and player.goal.distance_to(to) < 60.0:
		return
	player.move_to(dest, true)
	# The server's own move (a waypoint, a run to a target): not ours to
	# report back - that would cut its path short.
	player.requested = Vector3.INF
	_net_goal_sent = player.goal


func _go_online() -> void:
	_load_global_index()
	var net: Node = get_node("/root/Net")
	net.world_event.connect(_on_world)
	net.failed.connect(func(m: String) -> void:
		_online = false
		_fail("Disconnected: " + m)
		_lost_connection(m))
	net.enter_world()
	print("[net] EnterWorld sent")
	# Android: a foreground service keeps the connection while minimized.
	KeepAlive.start(str(net.world_args.get("name", "")))


func _exit_tree() -> void:
	# Leaving the world scene (login screen, character select, quit).
	KeepAlive.stop()
	# A live stream ends with the world (the server drops it once packets stop).
	StreamNative.stop()


static func _world_to_l2(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, v.y)


## L2 heading (0..65535) of a Godot yaw, the inverse of _spawn_record's
## conversion.
static func _l2_heading(yaw: float) -> int:
	var theta := atan2(-cos(yaw), -sin(yaw))
	return int(fposmod(theta, TAU) / TAU * 65536.0) & 0xFFFF


var _rw_tested := false


func _on_world(kind: String, d: Dictionary) -> void:
	var oid := int(d.get("object_id", 0))
	if kind == "char" and (int(d.get("vehicle", 0)) != 0 or _vehicles.riding(oid)):
		# On a boat: x,y,z are its place on deck (the record exists after
		# the handler below has run).
		_char_vehicle.call_deferred(oid, d)
	match kind:
		"vehicle":
			_vehicles.event(str(d.get("what", "")), d.get("d", {}))
		"user":
			if d.has("vehicle") and int(d["vehicle"]) == 0 and _vehicles.aboard():
				_vehicles.unseat(_my_id)
			if d.has("z"):
				_server_z = float(d["z"])
				_server_pos = Vector3(float(d["x"]), float(d["y"]), float(d["z"]))
			# --ground-test=<item ids>: those items dropped beside us (checks).
			# 1.8 s in, so a --fx-shot (2 s + fx-shot-at) catches the landing.
			if _args.has("ground-test") and player != null and not _ground_tested:
				_ground_tested = true
				get_tree().create_timer(1.8).timeout.connect(func() -> void:
					var k := 0
					for iid in str(_args["ground-test"]).split(","):
						k += 1
						_ground_add({"object_id": -k, "item_id": int(iid), "dropper": 0,
							"pos": _world_to_l2(player.global_position)
								+ Vector3(30.0 * k, 25.0, 300.0 if k % 2 == 1 else -100.0)}))
			# --open-actions: the Actions window open (desktop checks).
			if _args.has("open-actions") and _plates != null:
				_plates.actions.open = true
			# --open-rw=<key>[,<key>]: feature windows opened as from the
			# Services menu, 3 s in (desktop checks; ui/rw_registry.gd keys).
			if _args.has("open-rw") and _plates != null and not _rw_tested:
				_rw_tested = true
				get_tree().create_timer(3.0).timeout.connect(func() -> void:
					for k in str(_args["open-rw"]).split(","):
						var orw: RefCounted = _plates.rw_window(k)
						if orw != null:
							orw.open_from_menu()
							_plates.raise("rw:" + k)
						else:
							print("[rw] --open-rw: no window %s" % k))
			# --arrow-test: arrows from us at the nearest NPC (desktop checks).
			if _args.has("arrow-test"):
				_arrow_test.call_deferred()
			# --use-skill=<id>: cast it a few seconds in (desktop checks).
			if _args.has("use-skill"):
				get_tree().create_timer(4.0).timeout.connect(func() -> void:
					get_node("/root/Net").send_skill(int(_args["use-skill"])))
			# --train-test[=info]: the Skill Trainer as if a trainer sent a list
			# (and the details of Power Strike) - desktop checks.
			if _args.has("train-test") and _plates != null and _plates.train.page == "":
				var ids := [[246, 1, 60], [1226, 1, 190], [3, 1, 60], [255, 1, 1100], [245, 1, 1100],
					[227, 1, 1700], [216, 1, 3400], [256, 1, 3400], [1216, 1, 5600], [110, 1, 9100]]
				var sk := []
				for x in ids:
					sk.append({"id": x[0], "level": x[1], "max_level": x[1], "sp": x[2], "req": 0})
				_on_world("acquire_list", {"type": 0, "skills": sk})
				if str(_args["train-test"]) == "info":
					_on_world("acquire_info", {"id": 3, "level": 1, "sp": 60, "type": 0,
						"items": [{"item_id": 1512, "count": 1}]})
			# --html-test=<file under the test server's data/html>: that page
			# in the NPC dialogue as if an NPC sent it (desktop checks).
			if _args.has("html-test") and dialog.is_empty():
				var hp := ProjectSettings.globalize_path("res://").path_join(
					"../server/dist/game/data/html").path_join(str(_args["html-test"]))
				var page := FileAccess.get_file_as_string(hp).replace("%objectId%", "0")
				page = page.replace("%locations%", "<a action=\"bypass -h npc_0_teleport 1 1\" msg=\"811;Town of Oren\">Town of Oren</a><br1><a action=\"bypass -h npc_0_teleport 1 2\" msg=\"811;Heine\">Heine</a><br1><a action=\"bypass -h npc_0_teleport 1 3\" msg=\"811;The Town of Dion\">The Town of Dion</a><br1><a action=\"bypass -h npc_0_teleport 1 4\" msg=\"811;Rune Township\">Rune Township</a><br1><a action=\"bypass -h npc_0_teleport 1 5\" msg=\"811;Giran Harbor\">Giran Harbor</a><br1>")
				_on_world("html", {"object_id": 0, "html": page})
			# --walk-path="x,y;x,y;...": walk those L2 points in turn and log
			# where (and on what) the walk stops (desktop checks).
			if _args.has("walk-path"):
				get_tree().create_timer(float(_args.get("walk-at", "30"))).timeout.connect(_walk_path)
			# --wall-probe: what the world's collision is, around us (checks).
			if _args.has("wall-probe"):
				get_tree().create_timer(float(_args.get("wall-probe-at", "30"))).timeout.connect(_wall_probe)
			# --drag-test: a fake finger holds the first skill in the Skills
			# window and drops it on a shortcut slot (desktop checks).
			if _args.has("drag-test") and _plates != null:
				_drag_test.call_deferred()
			# --tier1-test=death|confirm|pets: the death menu with every option /
			# a resurrection question (and a summon one queued) / a party with
			# pets and the leader's loot menu open (desktop checks).
			if _args.has("tier1-test") and not _args.has("tier1-done"):
				_args["tier1-done"] = true
				get_tree().create_timer(4.0).timeout.connect(_tier1_test)
			# --tier2-test=<what>: the economy windows (desktop checks; see
			# _tier2_test). Dialogs only - nothing is answered or sent.
			if _args.has("tier2-test") and not _args.has("tier2-done"):
				_args["tier2-done"] = true
				get_tree().create_timer(4.0).timeout.connect(_tier2_test)
			# --name-test: the nearest characters wear each name rule (karma, PvP,
			# a GM's access-level colour, a custom title colour) and we are
			# flagged (desktop checks).
			if _args.has("name-test"):
				get_tree().create_timer(float(_args.get("name-test-at", "5"))).timeout.connect(_name_test)
			# --shop-test[=sell]: a merchant's goods (and our sellable items) as if
			# the server sent them; --multisell-test: an exchange list (desktop
			# checks).
			if _args.has("shop-test") and _plates != null and not _plates.shop.open:
				get_tree().create_timer(4.0).timeout.connect(_shop_test)
			if _args.has("multisell-test") and _plates != null and not _plates.multisell.open:
				get_tree().create_timer(4.0).timeout.connect(_multisell_test)
			# --party-test[=N|menu|small]: a made-up party of N others (default 3);
			# --party-invite: the invitation dialog (desktop checks).
			if _args.has("party-test") and _plates != null and _plates.party.members.is_empty():
				get_tree().create_timer(3.0).timeout.connect(_party_test)
			if _args.has("party-invite") and _plates != null and _plates.party.invite.is_empty():
				get_tree().create_timer(3.0).timeout.connect(func() -> void:
					_plates.party.on_event("ask", {"name": "Elrond", "loot": 2})
					_plates.party.invite["until"] = Time.get_ticks_msec() + 60000)
			# --buff-test[=tip]: buffs, songs and debuffs on us, as if the server had
			# sent them (desktop checks); =tip also opens a buff's details.
			if _args.has("buff-test") and _plates != null and _plates.buffs.list.is_empty():
				get_tree().create_timer(3.0).timeout.connect(func() -> void:
					var l := []
					for x in [[1204, 2, 1200], [1062, 2, 1150], [1040, 3, 1100], [1068, 3, 1050], [1035, 4, 1000],
							[1036, 2, 950], [1045, 6, 900], [1048, 6, 850], [1077, 3, 800], [1086, 2, 750],
							[1240, 3, 700], [1242, 3, 650], [1323, 1, 3500], [1073, 2, 600], [1268, 4, 550],
							[264, 1, 110], [267, 1, 100], [271, 1, 90], [274, 1, 80], [1164, 19, 25]]:
						l.append({"skill": x[0], "level": x[1], "time": x[2]})
					_plates.buffs.set_list(l)
					if str(_args["buff-test"]) == "tip":
						_plates.buffs.tip = 0
					elif str(_args["buff-test"]) == "hidden":
						_plates.buffs.shown = false)
			# --clan-test[=<drawer page>|invite|ask]: the clan window with a made-up
			# clan, as if the server had sent it (desktop checks).
			if _args.has("clan-test") and _plates != null and not _plates.clan.open:
				get_tree().create_timer(3.0).timeout.connect(_clan_test)
			# --open-quests[=<quest id>]: the quest journal open (on that
			# quest, drawer and all, once the list is in); --quest-mark=<id>:
			# the quest-mark button up (desktop checks).
			if _args.has("open-quests") and _plates != null and not _plates.quest.open:
				_plates.quest.open = true
				get_node("/root/Net").send_quest_list()
				if str(_args["open-quests"]).is_valid_int():
					get_tree().create_timer(3.0).timeout.connect(func() -> void:
						_plates.quest.show_quest(int(_args["open-quests"])))
			# --quest-alerts: the Quest Alerts tracker with every journal quest
			# that has goals (desktop checks).
			if _args.has("quest-alerts") and _plates != null and _plates.quest.alerts.is_empty():
				get_tree().create_timer(4.0).timeout.connect(func() -> void:
					for e in _plates.quest.list:
						if not _plates.quest.goals_of(int(e["id"])).is_empty():
							_plates.quest.alert_add(int(e["id"]))
					if _plates.quest.alerts.is_empty() and not _plates.quest.list.is_empty():
						_plates.quest.alerts.append(int(_plates.quest.list[0]["id"])))
			if _args.has("quest-mark") and _plates != null and _plates.quest.mark_id < 0 and not _plates.quest.open:
				_plates.quest.mark(int(_args["quest-mark"]))
			# --open-skills[=passive]: the Skills window open (desktop checks).
			if _args.has("open-skills") and _plates != null and not _plates.skill_wnd.open:
				_plates.skill_wnd.open = true
				if str(_args["open-skills"]) == "passive":
					_plates.skill_wnd.tab = 1
				get_node("/root/Net").send_skill_list()
			# --play-fx=<key>: an effect on yourself (desktop checks).
			if _args.has("play-fx") and not _fx_tested:
				_fx_tested = true
				get_tree().create_timer(2.0).timeout.connect(func() -> void:
					var k := str(_args["play-fx"])
					# --fake-cast=<skill>,<level>,<hit ms>: a MagicSkillUse of ours
					# on ourselves, as if the server sent it (desktop checks of
					# effects and cast animations).
					# --fx-name=<LineageEffect>: that one effect on our chest.
					if _args.has("fx-name") and player != null:
						var tfx = Effect.play(self, str(_args["fx-name"]), player.global_position + Vector3.UP * player_head * 0.5,
							Basis(Vector3.UP, player.global_rotation.y), player, float(_args.get("fx-scale", "1")))
						if tfx != null and _args.has("fx-loop"):
							tfx.max_time = INF
							tfx.looping = true
					elif _args.has("fake-cast"):
						var fc := str(_args["fake-cast"]).split(",")
						# A 4th field "near": at the nearest NPC (a projectile).
						var ftid := _my_id
						if fc.size() > 3 and fc[3] == "near" and player != null:
							var fbest := 1e12
							for foid in _net_objects:
								var fr: Dictionary = _net_objects[foid]
								var fn: Node3D = fr.get("node")
								if fn != null and not fr.has("appearance"):
									var fd := fn.global_position.distance_squared_to(player.global_position)
									if fd < fbest:
										fbest = fd
										ftid = int(foid)
						_on_world("skill_use", {"object_id": _my_id, "target_id": ftid,
							"skill": int(fc[0]), "level": int(fc[1]) if fc.size() > 1 else 1,
							"hit_ms": int(fc[2]) if fc.size() > 2 else 1500, "reuse_ms": 0})
					else:
						_play_fx(k, int(k), 1, _my_id, _my_id, 0)
					# --play-fx-every=<s>: again and again (desktop demos).
					if _args.has("play-fx-every"):
						var every := maxf(float(_args["play-fx-every"]), 1.0)
						while is_inside_tree():
							await get_tree().create_timer(every).timeout
							_play_fx(k, int(k), 1, _my_id, _my_id, 0)
					# --fx-shot=<png> --fx-shot-at=<s>: a screenshot that far in.
					if _args.has("fx-shot"):
						await get_tree().create_timer(float(_args.get("fx-shot-at", "2"))).timeout
						get_viewport().get_texture().get_image().save_png(str(_args["fx-shot"]))
						print("[fx] shot %s" % _args["fx-shot"])
						get_tree().quit())
			# --chat-type=<text>: desktop check of the typing state.
			# --ride-test[=<dir>]: mount, ride, fly and dismount with a GM's
			# //ride_* commands, a screenshot per step (desktop checks).
			if _args.has("ride-test") and not _args.has("ride-test-done"):
				_args["ride-test-done"] = true
				_ride_test.call_deferred()
			if _args.has("chat-type") and _chat_edit != null and not _chat_edit.has_focus():
				_chat_edit.text = str(_args["chat-type"])
				_plates.chat.input = _chat_edit.text
				_chat_focus.call_deferred()
				if _args.has("chat-send"):
					_chat_submit.call_deferred(_chat_edit.text)
			_my_id = oid
			_net_ready = true
			_player_name = str(d.get("name", _player_name))
			if _plates != null:
				_plates.player_name = _player_name
			# Everything but the position: the status windows read the rest.
			for k in d:
				if not k in ["x", "y", "z", "object_id", "paperdoll"]:
					if k == "exp" and me.has("exp") and int(d["exp"]) > int(me["exp"]):
						_float(_head_of(_my_id), "+%d XP" % (int(d["exp"]) - int(me["exp"])),
							Color(0.6, 0.9, 1.0))
					me[k] = d[k]
			if d.has("enchant") and int(d["enchant"]) != _my_enchant:
				_my_enchant = int(d["enchant"])
				if player != null and not _dressed.is_empty():
					_enchant_glow(player, _my_enchant, _dressed)
			if player != null and d.has("paperdoll"):
				_redress_player(d)
			if player != null:
				var run := float(d.get("run_speed", 0)) * float(d.get("move_mul", 1.0))
				if run > 0.0:
					player.speed_mul = run / PlayerScript.BASE_RUN
			if d.has("team"):
				_set_team(_my_id, int(d["team"]))
			if d.has("ave"):
				_set_ave(_my_id, int(d["ave"]), int(d.get("ave_special", 0)))
				_set_worn(_my_id, bool(d.get("hero", false)), int(d.get("ave_special", 0)))
			if d.has("mount_type"):
				# Flying = on a wyvern: the packet's flying byte is only set
				# for flying TRANSFORMATIONS (isFlyingMounted), never for a
				# wyvern ridden from the pet / manager.
				_set_my_mount(int(d["mount_type"]), int(d.get("mount_npc", 0)),
					int(d["mount_type"]) == MountRig.WYVERN or bool(d.get("flying", false)))
		"ride":
			# Ride: mounted / dismounted (a strider, wolf or wyvern pet, a
			# wyvern from the manager). UserInfo / CharInfo follow, with
			# the same mount fields.
			var flying_r := int(d["mount_type"]) == MountRig.WYVERN
			if oid == _my_id:
				_set_my_mount(int(d["mount_type"]), int(d["mount_npc"]), flying_r)
			else:
				var rrec: Dictionary = _net_objects.get(oid, {})
				if not rrec.is_empty():
					_set_rec_mount(rrec, int(d["mount_type"]), int(d["mount_npc"]), flying_r)
		"npc":
			var info: Dictionary = _npc_index.get(int(d["npc_id"]), {})
			if info.is_empty() and FxNpcs.BY_ID.has(int(d["npc_id"])):
				# A Gatekeeper Ziggurat / teleport pillar: no mesh, only its
				# looping effect (fx/fx_npcs.gd).
				var frow: Array = FxNpcs.BY_ID[int(d["npc_id"])]
				var fx_name: String = frow[0]
				var fknown: Dictionary = _net_objects.get(oid, {})
				if not fknown.is_empty() and int(fknown.get("id", 0)) == int(d["npc_id"]):
					_net_update(fknown, d)
				else:
					_fx_npc_files(fx_name)
					# The server sends no name for client-named NPCs: NpcName's.
					_net_add(d, "", {"fx": fx_name, "name": frow[1], "title": frow[2],
						"titleColor": frow[3], "collisionHeight": 40.0, "collisionRadius": 20.0})
				return
			if info.is_empty():
				if not _net_missing.has(d["npc_id"]):
					_net_missing[d["npc_id"]] = true
					print("[net] no mesh for npc %d (%s)" % [d["npc_id"], d.get("name", "")])
				return
			var known: Dictionary = _net_objects.get(oid, {})
			if not known.is_empty() and int(known.get("id", 0)) == int(d["npc_id"]):
				_net_update(known, d)
			else:
				_proto_ready(str(info["path"]))
				_net_add(d, str(info["path"]), info)
			# Champions (red), stunned / rooted / sleeping monsters...
			_set_team(oid, int(d.get("team", 0)))
			_set_ave(oid, int(d.get("ave", 0)), 0)
		"char":
			var app := Chars.appearance(d)
			if _net_objects.has(oid):
				# Same look: update in place; new gear or a new body: rebuild.
				if not _net_objects[oid].has("appearance") or _net_objects[oid]["appearance"] == app:
					_net_update(_net_objects[oid], d)
					_char_colours(_net_objects[oid], d)
					_set_rec_mount(_net_objects[oid], int(d.get("mount_type", 0)), int(d.get("mount_npc", 0)),
						int(d.get("mount_type", 0)) == MountRig.WYVERN or bool(d.get("flying", false)))
					return
			if not Chars.index().is_empty():
				_net_add(d, "", {"titleColor": "#ececec", "appearance": app})
				_char_colours(_net_objects.get(oid, {}), d)
				var crec: Dictionary = _net_objects.get(oid, {})
				if not crec.is_empty():
					_set_rec_mount(crec, int(d.get("mount_type", 0)), int(d.get("mount_npc", 0)),
						int(d.get("mount_type", 0)) == MountRig.WYVERN or bool(d.get("flying", false)))
				return
			if _player_glb == "":
				return
			if not _npc_protos.has(_player_glb):
				_load_proto(_player_glb)
			_net_add(d, _player_glb, {"titleColor": "#ececec"})
			_char_colours(_net_objects.get(oid, {}), d)
		"relation":
			# Karma / PvP flag changed: the names' colours follow.
			for r in d["list"]:
				var rec: Dictionary = _net_objects.get(int(r["object_id"]), {})
				if not rec.is_empty():
					rec["karma"] = int(r["karma"])
					rec["pvp_flag"] = int(r["pvp_flag"])
					# Attackable (a duel opponent, a flagged player): taps and
					# skills treat it as an enemy.
					rec["attackable"] = bool(r["attackable"])
					rec["relation"] = int(r["relation"])   # siege sides, clan wars (the badges)
					rec["name_colour"] = UI_L2.name_colour(int(r["karma"]), int(r["pvp_flag"]),
						int(rec.get("server_name_color", 0xFFFFFF)))
		"move":
			if _vehicles.riding(oid):
				return
			if oid == _my_id:
				if str(_args.get("tier2-test", "")) in ["pathwalk", "goto"]:
					print("[path] server move to %s distance %s" % [d["to"], d.get("distance", "-")])
				_server_pos = d["to"]
				_server_z = float((d["to"] as Vector3).z)
				_server_moves_me(d)
				return
			var rec: Dictionary = _net_objects.get(oid, {})
			if rec.is_empty():
				return
			var from := _l2_to_world(d["from"])
			var pos: Vector3 = rec["pos"]
			if Vector2(from.x - pos.x, from.z - pos.z).length() > 200.0:
				pos = Vector3(from.x, pos.y if rec["grounded"] and not rec.get("flying", false) else from.y, from.z)
			rec["pos"] = pos
			rec["dest"] = _l2_to_world(d["to"])
			_net_moving[oid] = true
			_npc_play(rec, "run" if rec.get("running", true) else "walk")
		"fly":
			_fly_to(oid, d)
		"stop", "validate", "teleport":
			if kind == "teleport" and oid == _my_id and _vehicles.aboard():
				_vehicles.unseat(_my_id)
			elif _vehicles.riding(oid):
				return
			var at := _l2_to_world(d["at"])
			# on its way there in a rush: the server's word for the end is no news
			if kind == "validate":
				if oid == _my_id and player != null and player.leaping() and player.leap_to().distance_to(at) < 150.0:
					return
				if oid != _my_id and Time.get_ticks_msec() < int((_net_objects.get(oid, {}) as Dictionary).get("leap_until", 0)):
					return
			if oid == _my_id:
				if str(_args.get("tier2-test", "")) in ["pathwalk", "goto"]:
					print("[path] server %s at %s" % [kind, d["at"]])
				_server_pos = d["at"]
				_server_z = float((d["at"] as Vector3).z)
				if player == null:
					return
				if kind == "teleport":
					_arrive(at)
				elif player.global_position.distance_to(at) > 400.0:
					player.stop()
					player.place(at)
					_net_goal_sent = Vector3.INF
				elif kind == "stop" and (player.goal == Vector3.INF
						or player.goal.distance_to(at) < 200.0):
					player.stop()
				return
			var rec: Dictionary = _net_objects.get(oid, {})
			if rec.is_empty():
				return
			var old: Vector3 = rec["pos"]
			rec["pos"] = Vector3(at.x, old.y if rec["grounded"] and not rec.get("flying", false) else at.y, at.z)
			if rec.get("flying", false):
				rec["pos"].y = _fly_y(rec["pos"])
			rec["heading"] = float(d.get("heading", rec["heading"]))
			if kind != "validate":
				_net_moving.erase(oid)
				_npc_play(rec, "wait")
			_net_place(rec)
		"wait_type":
			# Sit down / stand up (ChangeWaitType 0 / 1).
			var t := int(d["type"])
			if t <= 1:
				_voice(oid, "Sitdown" if t == 0 else "Standup")
				if oid == _my_id:
					if player != null:
						player.sit(t == 0)
				else:
					var rec: Dictionary = _net_objects.get(oid, {})
					if not rec.is_empty():
						rec["sitting"] = t == 0
						_npc_once(rec, "sit_" if t == 0 else "stand_", "sitwait" if t == 0 else "wait")
		"move_type":
			if oid == _my_id:
				_walk_mode = not bool(d["running"])
			var rec: Dictionary = _net_objects.get(oid, {})
			if not rec.is_empty():
				rec["running"] = d["running"]
				rec["speed"] = rec["run_speed"] if d["running"] else rec["walk_speed"]
		"die":
			if oid == _my_id:
				death_options = d
				if player != null:
					player.die()
					if _audio != null:
						_audio.play_player("death", player.global_position, 1.0, _my_combat_voice())
				dialog = {}
				return
			var rec: Dictionary = _net_objects.get(oid, {})
			if not rec.is_empty():
				_net_moving.erase(oid)
				_net_swinging.erase(oid)
				_npc_play(rec, "death")
				if is_same(rec, target):
					_clear_target()
		"delete":
			_vehicles.remove(oid)
			_set_team(oid, 0)
			_set_ave(oid, 0, 0)
			_worn_forget(oid)
			_net_remove(oid)
			_ground_remove(oid)
		"ground_item":
			_ground_add(d)
		"picked_up":
			_ground_remove(oid)
		"time":
			_hour = fposmod(float(d["minutes"]) / 60.0, 24.0)
		"items":
			inventory.clear()
			if _plates != null:
				_plates.inv_wnd.order.clear()   # a fresh list: its own order
			for it in d["items"]:
				inventory[int(it["object_id"])] = it
			print("[inv] %d items" % inventory.size())
		"clan":
			if _plates != null:
				var cd: Dictionary = d["d"]
				match str(d["what"]):
					"ask_join":
						var rec: Dictionary = _net_objects.get(int(cd["oid"]), {})
						cd["inviter"] = str(rec.get("name", "Someone"))
					"crest":
						ClanCache.on_crest("c", cd)
					"ally_crest":
						ClanCache.on_crest("a", cd)
						return
					"ask_ally":
						# "$s1 leader, $s2, has requested an alliance." (15 s).
						var who := str((_net_objects.get(int(cd["oid"]), {}) as Dictionary).get("name", "Someone"))
						_plates.confirm.on_expire = _confirm_answer
						_plates.confirm.push(_plates.chat.sys_text({"id": 527, "params": [[0, str(cd["ally"])], [0, who]]}),
							15.0, "ally")
						return
				_plates.clan.on_event(str(d["what"]), cd)
				me["clan_name"] = str(_plates.clan.clan.get("name", ""))
		"pledge_info":
			ClanCache.on_pledge_info(d)
		"pet_info":
			# Our own pet / servitor: only PetInfo shows it to us. Into the
			# world as an NPC (never attackable by us), and the windows.
			if _plates != null:
				_plates.pet.on_info(d)
			var pinfo: Dictionary = _npc_index.get(int(d["npc_id"]), {})
			if not pinfo.is_empty():
				var pknown: Dictionary = _net_objects.get(oid, {})
				if not pknown.is_empty() and int(pknown.get("id", 0)) == int(d["npc_id"]):
					_net_update(pknown, d)
				else:
					_proto_ready(str(pinfo["path"]))
					_net_add(d, str(pinfo["path"]), pinfo)
				var prec: Dictionary = _net_objects.get(oid, {})
				if not prec.is_empty():
					prec["attackable"] = false
					prec["owner"] = _my_id
					prec["summon"] = int(d["summon_type"])
					if str(d.get("name", "")) == "":
						prec["name"] = str(pinfo.get("name", prec.get("name", "")))
				_set_team(oid, int(d.get("team", 0)))
				_set_ave(oid, int(d.get("ave", 0)), int(d.get("ave_special", 0)))
			if _plates != null and str(d.get("name", "")) == "":
				_plates.pet.summon["name"] = str(pinfo.get("name", "Summon"))
		"pet":
			if _plates != null:
				var pd: Dictionary = d["d"]
				_plates.pet.on_event(str(d["what"]), pd)
				if str(d["what"]) == "delete":
					_net_remove(int(pd["object_id"]))
				elif str(d["what"]) == "show":
					_plates.inv_wnd.open = false
		"friend":
			if _plates != null:
				var fd = d["d"]
				match str(d["what"]):
					"ask":
						# "$s1 has invited you to be their friend." (15 s).
						_plates.confirm.on_expire = _confirm_answer
						_plates.confirm.push(_plates.chat.sys_text({"id": 516, "params": [[0, str(fd["name"])]]}), 15.0, "friend")
						# Desktop check: the host of --tier2-test=fr_host says yes.
						if str(_args.get("tier2-test", "")) == "fr_host":
							get_tree().create_timer(1.5).timeout.connect(func() -> void:
								_confirm_answer(_plates.confirm.answer(true)))
					"say":
						_plates.chat.add_chat({"type": 2, "name": str(fd["from"]), "msg_id": -1, "params": [str(fd["msg"])]})
					_:
						_plates.friend.on_event(str(d["what"]), fd)
		"tutorial":
			print("[tutorial] %s %s" % [d["what"], str(d.get("id", d.get("mask", "")))])
			if _plates != null:
				match str(d["what"]):
					"html":
						_plates.tut.load_html(str(d["html"]), 0)
						_plates.tut.open = true
					"mark":
						_plates.tut_mark = int(d["id"])
						_plates.tut_mark_since = Time.get_ticks_msec()
					"events":
						_tut_armed = int(d["mask"])
					"close":
						_plates.tut.open = false
						_plates.tut.confirm = {}
		"radar":
			# RadarControl (the tutorial's "go here"): the quest window's
			# Location marker. show 0 = add, 1 = remove, 2 = clear.
			if _plates != null:
				if int(d["show"]) == 0:
					_plates.quest.target = {"name": "", "loc": Vector3(int(d["x"]), int(d["y"]), int(d["z"]))}
					_plates.quest.external = true
				else:
					_plates.quest.target = {}
		"ench_skill":
			if _plates != null:
				var es = _plates.enchant_skill
				match str(d["what"]):
					"info":
						es.on_info(d["d"])
					"detail":
						es.on_detail(d["d"])
					"result":
						es.on_result(bool(d["d"]["ok"]))
						UIKit.play("ItemSound3/sys_enchant_success" if bool(d["d"]["ok"]) else "ItemSound3/sys_enchant_failed", -4.0)
		"henna":
			# HennaInfo: the dyes worn and what they add (inventory column,
			# the status window's "(+n)"). Slots by class tier, as the
			# server counts them (1st class 2, 2nd and 3rd 3).
			me["hennas"] = d["list"]
			me["henna_stats"] = d["stats"]
			var lvl := int(me.get("level", 1))
			me["henna_slots"] = 3 if lvl >= 40 else (2 if lvl >= 20 else 0)
		"henna_list":
			if _plates != null:
				_plates.henna.net = get_node("/root/Net")
				_plates.henna.on_list(d)
				_plates.inv_wnd.open = false
		"henna_info":
			if _plates != null:
				_plates.henna.net = get_node("/root/Net")
				_plates.henna.on_info(d)
		"quest_info":
			_quest_list_open()
		"macros":
			if _plates != null:
				_macro_setup()
				_plates.macro.on_list(d["list"])
				var mdict := {}
				for mac in d["list"]:
					mdict[int(mac["id"])] = mac
				_plates.shortcuts.macros = mdict
		"restart_response":
			# Back to character select over the same connection: the lobby
			# reads the list the server sends with it (CharSelectionInfo).
			if bool(d["ok"]) and _restarting:
				_restarting = false
				var rn: Node = get_node("/root/Net")
				get_tree().create_timer(0.3).timeout.connect(func() -> void:
					rn.world_args = {"lobby": "1"}
					get_tree().change_scene_to_file("res://main.tscn"))
			else:
				_restarting = false
		"play_sound":
			if _audio != null:
				var sat := _l2_to_world(Vector3(d["x"], d["y"], d["z"]))
				var bound := int(d["bind"]) != 0
				if bound:
					var brec: Dictionary = _net_objects.get(int(d["object_id"]), {})
					if not brec.is_empty() and brec["node"] != null:
						sat = (brec["node"] as Node3D).global_position
				_audio.play_server(int(d["type"]), str(d["name"]), sat, bound)
		"zone":
			me["zone"] = int(d["code"])
			if _plates != null:
				_plates.mail.on_zone(int(d["code"]))
				_plates.zone_ind.set_code(int(d["code"]))
		"mail":
			if _plates != null:
				_mail_setup()
				_plates.mail.on_event(d)
				if _plates.mail.open():
					_plates.inv_wnd.open = false
		"multisell":
			if _plates != null:
				_plates.multisell.on_page(d)
				if _plates.multisell.open:
					_plates.inv_wnd.open = false
		"craft":
			# The recipe book, item creation, the workshop (0xDC-0xE0, FE:2F).
			if _plates != null:
				var cw = _plates.craft
				cw.net = get_node("/root/Net")
				cw.sys_text = _plates.chat.sys_text
				cw.inv = inventory
				if d.has("oid") and str(d["what"]) in ["sell_list", "shop_info"]:
					cw.crafter_name = str((_net_objects.get(int(d["oid"]), {}) as Dictionary).get("name", ""))
				cw.on_event(d)
				if cw.open():
					_plates.inv_wnd.open = false
		"refine":
			# The augment windows (FE:51-58).
			if _plates != null:
				var rw = _plates.refine
				rw.net = get_node("/root/Net")
				rw.sys_text = _plates.chat.sys_text
				rw.inv = inventory
				rw.on_event(d)
				if rw.open():
					_plates.inv_wnd.open = false
					_plates.npc_html.open = false
		"attr":
			# Attribute stones (FE:62 / FE:61) and removal (FE:74 / FE:75).
			if _plates != null:
				var aw = _plates.attr
				aw.net = get_node("/root/Net")
				aw.sys_text = _plates.chat.sys_text
				aw.inv = inventory
				aw.on_event(d)
				if aw.open():
					_plates.inv_wnd.open = false
		"enchant":
			# The enchant window: a scroll used (0x7C), the target / support
			# accepted (FE:81 / FE:82), the outcome (0x87).
			if _plates != null:
				# Auto Enchant's own steps: no enchant window for them
				_plates.auto_ench.inv = inventory
				if _plates.auto_ench.on_event(str(d["what"]), d):
					return
				var ew = _plates.enchant
				ew.net = get_node("/root/Net")
				ew.sys_text = _plates.chat.sys_text
				ew.inv = inventory
				ew.on_event(str(d["what"]), d)
				if str(d["what"]) == "show":
					_plates.inv_wnd.open = false
		"pstore":
			# A private store window: ours to set up, or someone's to shop at.
			if _plates != null:
				var pd: Dictionary = d["d"]
				var who: Dictionary = _net_objects.get(int(pd.get("oid", 0)), {})
				_plates.pstore.owner_name = str(who.get("name", ""))
				_plates.pstore.on_open(str(d["mode"]), pd)
				if str(d["mode"]) == "sell":
					_plates.inv_wnd.open = false
				_plates.shop.close(get_node("/root/Net"))
				_plates.warehouse.close()
		"pstore_max":
			if _plates != null:
				_plates.pstore.max_sell = maxi(int(d.get("private_sell", 3)), 1)
				_plates.pstore.max_buy = maxi(int(d.get("private_buy", 4)), 1)
		"store_msg":
			# The sign's text, per character and store kind (the message can
			# arrive before the CharInfo that says the store is open).
			var so := int(d["oid"])
			if not _store_msgs.has(so):
				_store_msgs[so] = {}
			_store_msgs[so][int(d["kind"])] = str(d["text"])
			if so == _my_id and _plates != null:
				_plates.pstore.my_msgs[int(d["kind"])] = str(d["text"])
		"warehouse":
			# WareHouseDeposit/WithdrawalList, freight (PackageToList,
			# PackageSendableList), ExStorageMaxCount.
			if _plates != null:
				_plates.warehouse.on_event(str(d["what"]), d["d"])
				if _plates.warehouse.active():
					_plates.inv_wnd.open = false
					_plates.enchant.cancel()
					if _plates.attr.mode == "enchant":
						_plates.attr.close()
		"shop":
			if _plates != null:
				if str(d["what"]) == "buy":
					_plates.shop.on_buy(d["d"])
					_plates.inv_wnd.open = false
				else:
					_plates.shop.on_sell(d["d"], get_node("/root/Net"))
		"trade":
			if _plates != null:
				var td: Dictionary = d["d"]
				match str(d["what"]):
					"ask":
						if _option_get("refuse_trade"):
							get_node("/root/Net").send_trade_answer(0)
							return
						var rec: Dictionary = _net_objects.get(int(td["oid"]), {})
						var who := str(rec.get("name", "Someone"))
						_plates.confirm.on_expire = _confirm_answer
						_plates.confirm.push(_plates.chat.sys_text({"id": 100, "params": [[0, who]]}), 10.0, "trade")
					"start":
						var rec: Dictionary = _net_objects.get(int(td["partner"]), {})
						td["name"] = str(rec.get("name", ""))
						_plates.inv_wnd.open = false
						_plates.shop.close(get_node("/root/Net"))
						_plates.multisell.open = false
						_plates.warehouse.close()
						_plates.pstore.close(get_node("/root/Net"), true)
						_plates.trade.on_event("start", td)
					_:
						_plates.trade.on_event(str(d["what"]), td)
		"duel":
			if _plates != null:
				var dd: Dictionary = d["d"]
				match str(d["what"]):
					"ask":
						if _option_get("refuse_duel"):
							get_node("/root/Net").send_duel_answer(int(dd["party"]), 0)
							return
						var party := int(dd["party"])
						_plates.confirm.on_expire = _confirm_answer
						_plates.confirm.push(_plates.chat.sys_text({"id": 1939 if party == 1 else 1938,
							"params": [[0, str(dd["name"])]]}), 10.0, "duel", {"party": party})
					"ready":
						_plates.duel.active = true
					"info":
						_plates.duel.on_info(dd)
					"end":
						_plates.duel.clear()
		"etc_status":
			if _plates != null:
				_plates.buffs.set_etc(d)
				_plates.friend.refusal = int(d.get("chat_block", 0)) != 0
		"short_buff":
			if _plates != null:
				_plates.buffs.set_short(int(d["skill"]), int(d["level"]), int(d["time"]))
		"gauge":
			if oid == _my_id:
				gauge = {} if int(d["current"]) <= 0 else {"color": int(d["color"]), "current": int(d["current"]),
					"max": int(d["max"]), "at": Time.get_ticks_msec()}
		"item_reuse":
			if _plates != null:
				var cdv := [Time.get_ticks_msec() + int(d["left"]) * 1000, maxi(int(d["total"]), 1) * 1000]
				if int(d["group"]) > 0:
					_plates.shortcuts.item_cooldowns["g%d" % int(d["group"])] = cdv
				_plates.shortcuts.item_cooldowns["i%d" % int(d["item_id"])] = cdv
		"confirm":
			# ConfirmDlg: the message's text, its time (ms; 0 = the server's own).
			if _plates != null:
				var text: String = _plates.chat.sys_text(d)
				if text != "":
					_plates.confirm.on_expire = _confirm_answer
					_plates.confirm.push(text, float(d["time"]) / 1000.0, "dlg",
						{"id": d["id"], "requester": d["requester"]})
		"movie":
			# A cutscene we cannot play: over at once, or the server keeps us
			# "watching" and refuses the next one.
			get_node("/root/Net").send_end_scene(int(d["id"]))
		"door":
			if int(d.get("type", 1)) == 1:
				var dn := door_for_server_id(int(d["static_id"]))
				if dn != "":
					set_door(dn, not bool(d["closed"]))
		"party":
			if _plates != null:
				match str(d["what"]):
					"join":
						if int(d["d"]["response"]) == 0:
							_plates.chat.add_system({"id": 305, "params": []})
					"loot_ask":
						var ld: Dictionary = d["d"]
						var names := ["Finders Keepers", "Random", "Random including spoil", "By Turn", "By Turn including spoil"]
						_plates.confirm.push('Party loot was changed to "%s". Do you consent?' % names[clampi(int(ld["loot"]), 0, 4)],
							15.0, "loot")
				if str(d["what"]) == "ask":
					_plates.party.refuse = bool(_option_get("refuse_party"))
					_plates.party.net_answer = func(y: int) -> void: get_node("/root/Net").send_party_answer(y)
				_plates.party.on_event(str(d["what"]), d["d"])
		"quest_items":
			# ExQuestItemList, right after every ItemList: merged, not a
			# fresh list (ItemList has just cleared them).
			for it in d["items"]:
				inventory[int(it["object_id"])] = it
		"quests":
			if _plates != null:
				_plates.quest.set_list(d["list"])
		"quest_mark":
			if _plates != null:
				_plates.quest.mark(int(d["quest_id"]))
		"quest_kills":
			if _plates != null:
				_plates.quest.kills[int(d["quest_id"])] = d["npcs"]
				_plates.quest.killed(int(d["quest_id"]))
		"items_update":
			if _plates != null:
				for it in d["items"]:
					if int(it["type2"]) == 3:
						_plates.quest.item_changed(int(it["item_id"]), 0 if int(it["change"]) == 3 else int(it["count"]))
			for it in d["items"]:
				if int(it["change"]) == 3:
					inventory.erase(int(it["object_id"]))
				else:
					inventory[int(it["object_id"])] = it
		"shortcuts":
			if _plates != null:
				_plates.shortcuts.set_all(d["list"])
		"shortcut":
			if _plates != null:
				_plates.shortcuts.set_one(d)
		"skills":
			if _plates != null:
				_plates.shortcuts.skills = d["skills"]
				# --toggles-on: every toggle drawn as switched on (desktop checks).
				if _args.has("toggles-on"):
					for sid in d["skills"]:
						_plates.shortcuts.effects_on[int(sid)] = true
				_plates.skill_wnd.refreshed()
		"abnormals":
			# What is on us: a toggle skill in the list is switched on.
			if _plates != null:
				var on := {}
				for e in d["list"]:
					on[int(e["skill"])] = true
				_plates.shortcuts.effects_on = on
				_plates.buffs.set_list(d["list"])
		"acquire_list":
			# A trainer's list (AcquireSkillList): shown, the info page goes.
			if _plates != null:
				_plates.train.set_list(d)
		"acquire_info":
			if _plates != null:
				_plates.train.set_info(d)
		"acquire_done":
			# Learned: the info page closes; a fresh list follows unless
			# nothing is left (then only a chat message says so).
			if _plates != null and _plates.train.page == "info":
				_plates.train.page = ""
		"autoshot":
			if _plates != null:
				if d["on"]:
					_plates.shortcuts.auto_shots[int(d["item_id"])] = true
				else:
					_plates.shortcuts.auto_shots.erase(int(d["item_id"]))
		"cooltimes":
			# Sent with EnterWorld, which can come before the HUD is built:
			# kept (as end times) until it is, or a skill still in reuse
			# after a relogin would look ready.
			print("[cool] %d reuse times, HUD %s" % [(d["list"] as Array).size(), _plates != null])
			for c in d["list"]:
				_pending_cools[int(c["skill"])] = [Time.get_ticks_msec() + int(c["left"]) * 1000,
					int(c["total"]) * 1000]
			_apply_cools()
		"social":
			# 2122 level up, 20016 hero...: LineageSkillEffect.l2_<id>_skill
			# with SkillSoundgrp's <id> level 1. Small ids are emotes.
			var act := int(d["action"])
			if act >= 20:
				_play_fx(str(act), act, 1, oid, oid, 0)
			elif SOCIAL_CLIPS.has(act):
				if SOCIAL_SOUNDS.has(act):
					_voice(oid, SOCIAL_SOUNDS[act])
				# An emote: its animation (the sounds ride in the clips on
				# the desktop; not played yet).
				if oid == _my_id:
					if player != null:
						player.play_once(SOCIAL_CLIPS[act])
				else:
					var rec: Dictionary = _net_objects.get(oid, {})
					if not rec.is_empty():
						_npc_once(rec, SOCIAL_CLIPS[act], "sitwait" if rec.get("sitting", false) else "wait")
		"skill_use":
			if oid == _my_id and _plates != null:
				_plates.shortcuts.cool(int(d["skill"]), int(d["reuse_ms"]), int(d["reuse_ms"]))
			if oid == _my_id and player != null:
				player.root(int(d["hit_ms"]))
			elif oid != _my_id:
				_halt_net(oid)
			if oid == _my_id:
				_macro_run.on_cast(int(d["skill"]), int(d["hit_ms"]))
			_play_fx(_skill_visual(int(d["skill"]), int(d["level"])), int(d["skill"]),
				int(d["level"]), oid, int(d["target_id"]), int(d["hit_ms"]))
			_cast_anim(oid, int(d["target_id"]), int(d["skill"]), int(d["level"]), int(d["hit_ms"]))
			_skill_voice(oid, int(d["skill"]), _fx_who(oid).get("node"), int(d["hit_ms"]))
			_shot_charge(oid, int(d["skill"]))
			_casts[oid] = {"key": _skill_visual(int(d["skill"]), int(d["level"])),
				"target": int(d["target_id"]), "hit_ms": int(d["hit_ms"])}
		"skill_launched":
			# Every target an area skill hits: its per-target effects.
			var cast: Dictionary = _casts.get(oid, {})
			if _skill_fx != null and not cast.is_empty():
				var ts := []
				for tid in d["targets"]:
					var w := _fx_who(int(tid))
					if not w.is_empty():
						ts.append(w)
				var main_t := _fx_who(int(cast["target"]))
				_skill_fx.multi(str(cast["key"]), _fx_who(oid), main_t, ts, int(cast["hit_ms"]))
		"skill_cancel":
			if _skill_fx != null:
				_skill_fx.cancel(_fx_who(oid))
			if oid == _my_id and player != null:
				player.cancel_cast()
			elif _net_objects.has(oid):
				var crec: Dictionary = _net_objects[oid]
				crec["cast"] = int(crec.get("cast", 0)) + 1
				_npc_play(crec, "wait")
		"chat":
			if _plates != null:
				_plates.chat.add_chat(d)
				var ai_rw: RefCounted = _plates.rw_window("assistant")
				if ai_rw != null and ai_rw.has_method("answer_ready") 						and "Your AI Assistant answer is ready" in str(_plates.chat.message_text(d)):
					ai_rw.answer_ready()
				# General chat (and an NPC talking) also shows over the head.
				if int(d.get("type", -1)) in [0, 22]:
					_plates.say(oid, _plates.chat.message_text(d))
		"sysmsg":
			var side_channel := _true_value_channel(d)
			if _plates != null and not side_channel:
				# The block list arrives as chat lines: captured, not shown.
				if not _plates.friend.on_sysmsg(d, _plates.chat.sys_text(d)):
					_plates.chat.add_system(d)
				_plates.shop.on_sysmsg(int(d["id"]))
				_plates.enchant.on_sysmsg(int(d["id"]))
				_plates.auto_ench.on_sysmsg(int(d["id"]))
				_plates.refine.on_sysmsg(int(d["id"]))
				_plates.craft.on_sysmsg(d)
				if int(d["id"]) == 523:
					me["ally_id"] = 0
					me["ally_crest"] = 0
				# A recipe learned with the book open: its fresh copy.
				if int(d["id"]) == 851 and _plates.craft.mode == "book":
					get_node("/root/Net").send_craft_int(0xB5, _plates.craft.book_type)
		"ul":
			_rw_ul(d)
		"siege", "olympiad", "match", "channel":
			_rw_event(kind, str(d["what"]), d["d"])
		"screen_msg":
			# The main server signals its desktop UI with screen messages whose
			# text is a token (L2CR_TASK_NOTICE, L2CR_OPEN_*...): never shown.
			var params: Array = d.get("params", [])
			var token := str(params[0]) if not params.is_empty() else ""
			if token.begins_with("L2CR_WORLD|"):
				ItemTooltip.world = token.get_slice("|", 1)
			elif token.begins_with("L2CR_"):
				if not _rw_token(token):
					print("[net] desktop UI token %s" % token)
			elif _plates != null:
				_plates.chat.add_screen(d)
		_:
			_on_combat(kind, d)


## A player's name and title colours (CharInfo): the server's, with karma
## and the PvP flag over the name's; the title as sent, even when it empties.
## A Yes / No question answered (or left to time out: a "no").
func _confirm_answer(q: Dictionary) -> void:
	if q.is_empty():
		return
	var net: Node = get_node("/root/Net")
	var yes := 1 if bool(q.get("yes", false)) else 0
	match str(q.get("kind", "")):
		"rw":
			var rwc: RefCounted = _plates.rw_window(str(q["data"]["w"]))
			if rwc != null:
				rwc.on_confirm(q["data"]["data"], yes == 1)
		"disconnected":
			if yes == 1 or OS.get_name() == "iOS":
				_to_login()
			else:
				get_tree().quit()
		"ench_skill":
			if yes == 1:
				_plates.enchant_skill.confirmed()
		"restart":
			if yes == 1:
				_restarting = true
				_rw_close_all()
				net.send_restart_request()
		"quit":
			if yes == 1:
				if OS.get_name() == "iOS":
					# iOS: an app cannot close itself (Godot's quit() is a
					# no-op there, Apple forbids it), so Exit logs out to the
					# login screen; the player closes the app from the switcher.
					_to_login()
				else:
					net.disconnect_all()
					get_tree().quit()
		"force":
			if yes == 1:
				_force_arm()
				var fd: Dictionary = q["data"]
				var tid2 := int(target.get("object_id", 0)) if not target.is_empty() else 0
				if fd.has("skill"):
					net.send_skill(int(fd["skill"]), true, false)
				elif tid2 != 0 and player != null:
					net.send_attack_request(tid2, _world_to_l2(player.global_position))
		"macro_del":
			if yes == 1:
				net.send_delete_macro(int(q["data"]["id"]))
		"dlg":
			net.send_dlg_answer(int(q["data"]["id"]), yes, int(q["data"]["requester"]))
		"loot":
			net.send_party_loot_answer(yes)
		"trade":
			net.send_trade_answer(yes)
		"duel":
			net.send_duel_answer(int(q["data"]["party"]), yes)
		"destroy":
			if yes == 1:
				net.send_destroy_item(int(q["data"]["object_id"]), int(q["data"]["count"]))
		"ally":
			net.send_clan("ally_answer", [yes])
		"friend":
			net.send_friend_answer(yes == 1)
		"friend_del":
			if yes == 1:
				net.send_friend_del(str(q["data"]["name"]))
		"ally_cmd":
			if yes == 1:
				var qa := str(q["data"].get("arg", ""))
				net.send_clan(str(q["data"]["cmd"]), [qa] if qa != "" else [])
		"recipe_destroy":
			if yes == 1:
				net.send_craft_int(0xB6, int(q["data"]["id"]))
		"use_recipe":
			if yes == 1:
				net.send_use_item(int(q["data"]["oid"]))
		"attr_remove":
			if yes == 1:
				net.send_attr_remove(int(q["data"]["oid"]), int(q["data"]["element"]))
		"crystallize":
			if yes == 1:
				net.send_crystallize_item(int(q["data"]["object_id"]), 1)


## The inventory's trash can on the selected item, as the desktop's
## TrashButton (InventoryWnd.uc): a stack asks how many (sys 73, number pad,
## destroyed at once); one item asks "destroy?" (74) - or, when we can
## crystallize (skill 248) and it is a graded weapon / armour / jewel,
## "crystallized before destruction?" (2232) and crystallizes instead.
const CRYSTALLIZE_SKILL := 248

func _trash_selected() -> void:
	_trash_item(_plates.inv_wnd.selected)


## The live client's Crystallize button: an item (dropped or selected) goes
## into the Crystallization window's pot, none opens / closes the window.
func _crystal_button(oid: int) -> void:
	var cw: RefCounted = _plates.rw_window("crystallize")
	if cw == null:
		return
	if inventory.has(oid):
		_plates.inv_wnd.clear_selection()
		cw.drop_item(oid)
	else:
		cw.open_from_menu()
	UIKit.play("InterfaceSound/click_01", -8.0)


func _trash_item(oid: int) -> void:
	var iw = _plates.inv_wnd
	if not inventory.has(oid):
		return
	var it: Dictionary = inventory[oid]
	var info: Array = iw.item_info(int(it["item_id"]))
	var name := str(info[0])
	var count := int(it.get("count", 1))
	iw.clear_selection()
	if count > 1:
		var ask: String = _plates.chat.sys_text({"id": 73, "params": [[0, name]]})
		_plates.amount.open(ask, count, {"destroy": oid}, count, "Destroy")
		return
	var graded := str(info[3]) in ["w", "a"] and int(info[4]) > 0
	var crystallizer := (_plates.shortcuts.skills as Dictionary).has(CRYSTALLIZE_SKILL)
	if graded and crystallizer:
		_plates.confirm.push(_plates.chat.sys_text({"id": 2232, "params": [[0, name]]}), -1.0,
			"crystallize", {"object_id": oid})
	else:
		_plates.confirm.push(_plates.chat.sys_text({"id": 74, "params": [[0, name]]}), -1.0,
			"destroy", {"object_id": oid, "count": 1})
	_plates.confirm.on_expire = _confirm_answer


## Abnormal visual effects (the AVE bits of UserInfo / CharInfo / NpcInfo):
## the client's own effect for each state, looping for as long as the bit
## is on - stun stars, sleep, root, poison, fear... (the desktop engine's
## table, docs_status_visuals_spec.md 1.2). Stealth is no effect: our own
## body turns see-through.
const AVE_FX := {0x1: "a_u001_a", 0x2: "a_u000_a", 0x4: "a_u012_abno_burn", 0x8: "a_u009_abno_ice",
	0x10: "a_u010_abno_wind", 0x20: "a_u008_a", 0x40: "a_u002_a", 0x80: "a_u004_a", 0x100: "a_u005_a",
	0x200: "a_u006_a", 0x400: "a_u013_abno_paralysis", 0x800: "a_u014_abno_stone", 0x4000: "a_u007_a",
	0x20000: "mb_frintessa_trance_a_tc", 0x40000: "a_u002_a", 0x80000: "mb_frintessa_ghost_clamp_cs",
	0x200000: "s_u805_ta", 0x400000: "s_u805_ta", 0x800000: "m_u020_long_ta", 0x8000000: "mo_ultimate_defence_ca",
	0x10000000: "e_u847_abno_herb", 0x20000000: "a_u019_abno_target", 0x40000000: "a_u021_abno_death",
	0x80000000: "a_u020_abno_horror"}
const AVE_SPECIAL_FX := {0x1: "m_u202_abno_invincibility", 0x2: "a_u017_abno_spdn", 0x4: "a_u017_abno_spdn",
	0x100: "a_u023_ave_stigma", 0x200: "a_u025_ave_sp_down", 0x400: "a_u032_ave_freezing",
	0x4000: "d_ave_time_bomb", 0x8000: "d_ave_mp_shield"}
## Worn for as long as they last, at the desktop's own size: the hero's
## aura, Nevit's Blessing (special bit 0x80000) and the event looks
## (ExBrExtraUserInfo) -> [effect, bone].
const HERO_FX := ["e_u091_aura", ""]
const NAVIT := 0x80000
const NAVIT_FX := ["br_e_u098_navit_loop", "Bip01 Spine2"]
const EVENT_FX := {0x8: ["br_e_u039_powereva", ""], 0x10: ["br_e_u038_headphone", "Bip01 Head"], 0x100: ["br_e_u078_soul_avatar", ""]}
const STEALTH := 0x100000
## Where each effect sits (authored for the head / body bone the desktop
## hangs it on, at the body's own scale; played AVE_SCALE and sprites
## AVE_SIZE bigger so they read on a phone): the head for stun / sleep /
## silence / fear / marks, the feet for root and the squares, the body
## for the rest.
const AVE_HEAD := ["a_u002_a", "a_u004_a", "a_u005_a", "a_u020_abno_horror", "a_u019_abno_target",
	"a_u021_abno_death", "a_u023_ave_stigma", "d_ave_time_bomb", "mb_frintessa_ghost_clamp_cs"]
const AVE_FEET := ["a_u006_a", "m_u020_long_ta", "mo_ultimate_defence_ca", "a_u032_ave_freezing",
	"a_u025_ave_sp_down", "a_u017_abno_spdn", "mb_frintessa_trance_a_tc"]
const AVE_SCALE := 2.0
const AVE_SIZE := 1.25
const AVE_SIZE_OF := {"a_u002_a": 3.0, "e_u847_abno_herb": 1.0}   # the stun stars: a third of their cell
## Body auras already as big as the character play at the desktop's own
## size: the vitality herb's pink sphere (VP_UP / VP_KEEP: Vitality
## Maintenance) at AVE_SCALE swallowed the whole body for 30 minutes.
const AVE_SCALE_OF := {"e_u847_abno_herb": 1.0}
var _ave := {}                   # object id -> {"n": mask, "s": mask, "fx": {key: node}}

var _event_look := {}            # object id -> event bits
var _worn_base := {}             # object id -> [hero, special bits]
var _worn := {}                  # object id -> {key: fx}

## hero / special: what the last UserInfo / CharInfo said.
func _set_worn(oid: int, hero: bool, special: int) -> void:
	_worn_base[oid] = [hero, special]
	var want := {}
	if hero:
		want["hero"] = HERO_FX
	if special & NAVIT:
		want["navit"] = NAVIT_FX
	for bit in EVENT_FX:
		if int(_event_look.get(oid, 0)) & int(bit):
			want["e%d" % int(bit)] = EVENT_FX[bit]
	var have: Dictionary = _worn.get(oid, {})
	for key in have.keys():
		var gone: bool = have[key] is Object and not is_instance_valid(have[key])
		if not want.has(key) or gone:
			if is_instance_valid(have[key]):
				(have[key] as Node).queue_free()
			have.erase(key)
	if want.is_empty():
		_worn.erase(oid)
		return
	_worn[oid] = have
	for key in want:
		if not have.has(key):
			have[key] = null
			_worn_play(oid, key, want[key])


func _worn_forget(oid: int) -> void:
	for fx in (_worn.get(oid, {}) as Dictionary).values():
		if is_instance_valid(fx):
			(fx as Node).queue_free()
	_worn.erase(oid)
	_worn_base.erase(oid)
	_event_look.erase(oid)


func _worn_play(oid: int, key: String, row: Array) -> void:
	await get_node("/root/Content").ensure_files(["res://tiles/fx/effects/%s.json" % row[0]])
	for i in 20:
		if not (_worn.get(oid, {}) as Dictionary).has(key):
			return
		var node: Node3D = player if oid == _my_id else (_net_objects.get(oid, {}) as Dictionary).get("node")
		var head := _head_of(oid)
		if node != null and is_instance_valid(node) and head != Vector3.INF:
			# The body's middle (the plate's point is over the crown).
			var at: Vector3 = (node.global_position + head) * 0.5
			var fx = Effect.play(self, row[0], at, Basis(Vector3.UP, node.global_rotation.y), node)
			if fx != null:
				fx.max_time = INF
				fx.looping = true
				fx.dies_with = true
				fx.bone_name = row[1]
				_worn[oid][key] = fx
			return
		await get_tree().create_timer(0.5).timeout
	(_worn.get(oid, {}) as Dictionary).erase(key)


func _set_ave(oid: int, normal: int, special: int) -> void:
	var cur: Dictionary = _ave.get(oid, {"n": 0, "s": 0, "fx": {}})
	if int(cur["n"]) == normal and int(cur["s"]) == special:
		return
	var fxs: Dictionary = cur["fx"]
	var want := {}
	for bit in AVE_FX:
		if normal & int(bit):
			want["n%d" % int(bit)] = AVE_FX[bit]
	for bit in AVE_SPECIAL_FX:
		if special & int(bit):
			want["s%d" % int(bit)] = AVE_SPECIAL_FX[bit]
	for key in fxs.keys():
		if not want.has(key):
			if is_instance_valid(fxs[key]):
				(fxs[key] as Node).queue_free()
			fxs.erase(key)
	cur["n"] = normal
	cur["s"] = special
	if normal == 0 and special == 0 and fxs.is_empty():
		_ave.erase(oid)
	else:
		_ave[oid] = cur
	if oid == _my_id and player != null:
		_see_through(player, (normal & STEALTH) != 0)
	_ave_body(oid)
	for key in want:
		if not fxs.has(key):
			fxs[key] = null
			_ave_play(oid, str(key), str(want[key]))


## What the bits do to the body itself: a big head, a big body, no movement
## at all (turned to stone), trembling. Called again for every new body
## (spawned again, dressed anew).
const AVE_BIG_HEAD := 0x2000
const AVE_BIG_BODY := 0x10000
const AVE_STONE := 0x800
const AVE_SHAKE := 0x2000000
const BodyState := preload("res://fx/body_state.gd")
var _my_big := 1.0               # what player_head was multiplied by

func _ave_body(oid: int) -> void:
	var mask := int((_ave.get(oid, {}) as Dictionary).get("n", 0))
	var mine := oid == _my_id
	var rec: Dictionary = {} if mine else _net_objects.get(oid, {})
	var body = (player.model if player != null else null) if mine else rec.get("node")
	if body == null or not is_instance_valid(body):
		return
	if mask & (AVE_BIG_HEAD | AVE_BIG_BODY | AVE_STONE | AVE_SHAKE) == 0 and not (body as Node).has_meta("ave_body"):
		return
	(body as Node).set_meta("ave_body", true)
	var big := 1.3 if mask & AVE_BIG_BODY else 1.0
	(body as Node3D).scale = Vector3.ONE * big
	# The name plate rises with it.
	var tall := big * (1.2 if mask & AVE_BIG_HEAD else 1.0)
	if mine:
		player_head *= tall / _my_big
		_my_big = tall
	else:
		rec["head"] = float(rec.get("head", 50.0)) * tall / float(rec.get("ave_big", 1.0))
		rec["ave_big"] = tall
	var skel: Skeleton3D = null
	for n in _descendants(body):
		if n is Skeleton3D:
			skel = n
			break
	if skel != null:
		var st = skel.get_node_or_null("body_state")
		if mask & (AVE_BIG_HEAD | AVE_SHAKE) == 0:
			if st != null:
				st.free()
		else:
			if st == null:
				st = BodyState.new()
				st.name = "body_state"
				skel.add_child(st)
			st.head_scale = BodyState.big(_body_of(oid)) if mask & AVE_BIG_HEAD else 1.0
			st.shake = mask & AVE_SHAKE != 0
	var ap: AnimationPlayer = player.anim if mine else null
	for pair in _npc_players:
		if not mine and pair[0] == body:
			ap = pair[1]
	if ap != null:
		if mask & AVE_STONE:
			ap.set_meta("stone", true)
			ap.active = false
		elif ap.has_meta("stone"):
			ap.remove_meta("stone")
			ap.active = true


func _ave_play(oid: int, key: String, name: String) -> void:
	await get_node("/root/Content").ensure_files(["res://tiles/fx/effects/%s.json" % name])
	for i in 20:
		var cur: Dictionary = _ave.get(oid, {})
		if cur.is_empty() or not (cur["fx"] as Dictionary).has(key):
			return
		var node: Node3D = player if oid == _my_id else (_net_objects.get(oid, {}) as Dictionary).get("node")
		if node != null and is_instance_valid(node):
			var head := _head_of(oid)
			var at := node.global_position
			if AVE_HEAD.has(name) and head != Vector3.INF:
				at = head - Vector3(0.0, 8.0, 0.0)     # the nameplate's point is over the crown
			elif not AVE_FEET.has(name) and head != Vector3.INF:
				at = (node.global_position + head) * 0.5
			var fx = Effect.play(self, name, at, Basis(Vector3.UP, node.global_rotation.y), node,
				float(AVE_SCALE_OF.get(name, AVE_SCALE)))
			if fx != null:
				fx.max_time = INF
				fx.looping = true
				fx.size_mul = float(AVE_SIZE_OF.get(name, AVE_SIZE))
				cur["fx"][key] = fx
			return
		await get_tree().create_timer(0.5).timeout


## Stealth (Hide and the like): the desktop draws the hider's own body
## translucent (others do not see it at all). Our twin shaders never write
## ALPHA, so GeometryInstance3D.transparency does nothing to them: each
## surface wears a see-through copy of its material instead.
const SEE_ALPHA := 0.35
var _see_shaders := {}           # shader -> its see-through copy


func _see_through(n: Node, on: bool) -> void:
	for c in _descendants(n):
		if not c is MeshInstance3D or (c as MeshInstance3D).mesh == null:
			continue
		var mi := c as MeshInstance3D
		for i in mi.mesh.get_surface_count():
			var key := "see_%d" % i
			if on and not mi.has_meta(key):
				var see := _see_material(mi.get_active_material(i))
				if see != null:
					mi.set_meta(key, [mi.get_surface_override_material(i)])
					mi.set_surface_override_material(i, see)
			elif not on and mi.has_meta(key):
				mi.set_surface_override_material(i, (mi.get_meta(key) as Array)[0])
				mi.remove_meta(key)


func _see_material(m: Material) -> Material:
	if m is ShaderMaterial and (m as ShaderMaterial).shader != null:
		var sh: Shader = (m as ShaderMaterial).shader
		if not _see_shaders.has(sh):
			var code := sh.code.replace("ALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;",
				"if (ALPHA < alpha_scissor_threshold) { discard; }")
			var end := code.rfind("}")
			var see := Shader.new()
			see.code = code.substr(0, end) + "\tALPHA *= %s;\n}\n" % SEE_ALPHA
			_see_shaders[sh] = see
		var out := (m as ShaderMaterial).duplicate() as ShaderMaterial
		out.shader = _see_shaders[sh]
		return out
	if m is BaseMaterial3D:
		var out := (m as BaseMaterial3D).duplicate() as BaseMaterial3D
		out.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		out.albedo_color.a *= SEE_ALPHA
		return out
	return null


## The team circle under a character (duels: the challenger's side blue,
## the other red; TvT / CtF events; red champion monsters): the client's
## colosseum identifier effects, looping, following the body.
const FxNpcs := preload("res://fx/fx_npcs.gd")
const TwoSidedMats := preload("res://fx/two_sided_mats.gd")
var _fx_npc_ready := {}           # effect name -> true once its files are here


## Fetch a mesh-less NPC's effect (its json, textures and meshes) once;
## _npc_stream spawns the body when _fx_npc_ready says so.
func _fx_npc_files(fx_name: String) -> void:
	if _fx_npc_ready.has(fx_name):
		return
	_fx_npc_ready[fx_name] = false
	var content = get_node("/root/Content")
	var json := "res://tiles/fx/effects/%s.json" % fx_name
	await content.ensure_files([json])
	var files: Array = []
	var d := Effect.definition(fx_name)
	for e in d.get("emitters", []):
		if str(e.get("Texture", "")) != "":
			files.append("res://tiles/fx/tex/" + str(e["Texture"]))
		if str(e.get("Mesh", "")) != "":
			files.append("res://tiles/fx/mesh/%s.json" % str(e["Mesh"]))
	if not files.is_empty():
		await content.ensure_files(files)
	_fx_npc_ready[fx_name] = true


const TEAM_FX := {1: "e_u520_identifier_b", 2: "e_u520_identifier_r"}
var _team_fx := {}               # object id -> {"team", "fx"}

func _set_team(oid: int, team: int) -> void:
	var cur: Dictionary = _team_fx.get(oid, {})
	if int(cur.get("team", 0)) == team:
		return
	if cur.has("fx") and is_instance_valid(cur["fx"]):
		(cur["fx"] as Node).queue_free()
	_team_fx.erase(oid)
	if team <= 0 or not TEAM_FX.has(team):
		return
	_team_fx[oid] = {"team": team}
	var name: String = TEAM_FX[team]
	await get_node("/root/Content").ensure_files(["res://tiles/fx/effects/%s.json" % name])
	# The body may still be loading: wait for it a little.
	for i in 20:
		if int((_team_fx.get(oid, {}) as Dictionary).get("team", 0)) != team:
			return
		var node: Node3D = player if oid == _my_id else (_net_objects.get(oid, {}) as Dictionary).get("node")
		if node != null and is_instance_valid(node):
			var fx = Effect.play(self, name, node.global_position, Basis(), node)
			if fx != null:
				fx.max_time = INF
				fx.looping = true
				_team_fx[oid]["fx"] = fx
			return
		await get_tree().create_timer(0.5).timeout


## Private store signs: object id -> {store kind: text}.
var _store_msgs := {}

## The sign over a character: [text, colour] or [] (store kinds 1 sell,
## 3 buy, 5 craft, 8 package; 9 = a buff seller, drawn as a sell store).
const STORE_COLOURS := {1: Color8(255, 128, 255), 3: Color8(255, 255, 128), 5: Color8(255, 176, 96),
	8: Color8(255, 96, 144)}

func store_sign(oid: int, store: int) -> Array:
	var kind := 1 if store == 9 else store
	if not STORE_COLOURS.has(kind):
		return []
	var text := str((_store_msgs.get(oid, {}) as Dictionary).get(kind, ""))
	if text == "":
		return []
	return [text, STORE_COLOURS[kind]]


func _char_colours(rec: Dictionary, d: Dictionary) -> void:
	if rec.is_empty():
		return
	# The weapon enchant glow: a new enchant on a body already shown.
	if d.has("enchant") and int(d["enchant"]) != int(rec.get("enchant", 0)):
		rec["enchant"] = int(d["enchant"])
		var shown = rec.get("node")
		if shown != null and is_instance_valid(shown) and rec.has("appearance"):
			_enchant_glow(shown, int(rec["enchant"]), (rec["appearance"] as Dictionary).get("paperdoll", []))
	# As they are when we first see them: sitting, walking, dead.
	if d.has("sitting") and bool(d["sitting"]) != bool(rec.get("sitting", false)):
		rec["sitting"] = bool(d["sitting"])
		if rec["sitting"]:
			_npc_play(rec, "sitwait")
	if bool(d.get("dead", false)) and rec.get("anim", "") != "death":
		_npc_play(rec, "death")
	if d.has("running"):
		rec["running"] = bool(d["running"])
		rec["speed"] = rec["run_speed"] if rec["running"] else rec["walk_speed"]
	rec["karma"] = int(d.get("karma", 0))
	rec["pvp_flag"] = int(d.get("pvp_flag", 0))
	rec["server_name_color"] = int(d.get("name_color", 0xFFFFFF))
	rec["name_colour"] = UI_L2.name_colour(rec["karma"], rec["pvp_flag"], rec["server_name_color"])
	rec["title_color"] = UI_L2.bgr(int(d.get("title_color", 0xECF9A2)))
	rec["title"] = str(d.get("title", ""))
	_set_team(int(rec["object_id"]), int(d.get("team", 0)))
	_set_ave(int(rec["object_id"]), int(d.get("ave", 0)), int(d.get("ave_special", 0)))
	if d.has("hero"):
		_set_worn(int(rec["object_id"]), bool(d["hero"]), int(d.get("ave_special", 0)))
	# Clan, alliance and their crests (the plates, the target window).
	for k in ["clan_id", "crest", "ally_id", "ally_crest", "pledge_type", "clan_rep", "large_crest"]:
		if d.has(k):
			rec[k] = int(d[k])
	# The private store type (the sign over sellers / buyers / crafters);
	# the store we are shopping at closing closes our window.
	rec["store"] = int(d.get("store", 0))
	if _plates != null and _plates.pstore.open and not _plates.pstore.setup() 			and int(rec["object_id"]) == _plates.pstore.owner and not int(rec["store"]) in [1, 3, 8]:
		_plates.pstore.close(null)


func _net_add(d: Dictionary, glb: String, info: Dictionary) -> void:
	var oid := int(d["object_id"])
	if oid == _my_id:
		return
	_net_remove(oid)
	var pos := _l2_to_world(Vector3(d["x"], d["y"], d["z"]))
	var ch := float(d.get("height", info.get("collisionHeight", 0.0)))
	var mul := float(d.get("move_mul", 1.0))
	var name := str(d.get("name", ""))
	var title := str(d.get("title", ""))
	var rec := {"glb": glb, "pos": pos, "grounded": false,
		"id": int(d.get("npc_id", 0)), "object_id": oid, "tile": _tile_key_at(pos),
		"heading": float(d.get("heading", 0)), "node": null,
		"rhand": info.get("rhand", {}), "lhand": info.get("lhand", {}),
		"rhand_id": int(d.get("rhand", 0)),
		"name": name if name != "" else str(info.get("name", "")),
		"title": title if title != "" else str(info.get("title", "")),
		"title_color": Color.html(str(info.get("titleColor", "#a9e89c"))),
		"head": (ch * 2.0 + 1.0) if ch > 0.0 else 50.0, "ch": ch,
		"radius": maxf(float(d.get("radius", info.get("collisionRadius", 0.0))), 8.0),
		"patk_spd": int(d.get("patk_spd", 300)),
		"run_speed": float(d.get("run_speed", 120)) * mul,
		"walk_speed": float(d.get("walk_speed", 60)) * mul,
		"running": bool(d.get("running", true)),
		"dest": Vector3.INF, "anim": "death" if d.get("dead", false) else "wait",
		"attackable": bool(d.get("attackable", false))}
	if info.has("appearance"):
		rec["appearance"] = info["appearance"]
	if info.has("fx"):
		rec["fx"] = info["fx"]
		# The name floats about 60 over the floor (desktop); also the pick box.
		rec["head"] = maxf(float(rec["head"]), 60.0)
		rec["radius"] = maxf(float(rec["radius"]), 20.0)
	rec["speed"] = rec["run_speed"] if rec["running"] else rec["walk_speed"]
	_npc_records.append(rec)
	_net_objects[oid] = rec


## The server re-sends NpcInfo whenever an NPC's state changes (combat,
## running, death, a title): apply it to the body we already have. Tearing
## it down and spawning it again made the NPC blink out for a few frames.
func _net_update(rec: Dictionary, d: Dictionary) -> void:
	var mul := float(d.get("move_mul", 1.0))
	if d.has("run_speed"):
		rec["run_speed"] = float(d["run_speed"]) * mul
		rec["walk_speed"] = float(d.get("walk_speed", 60)) * mul
	if d.has("running"):
		rec["running"] = bool(d["running"])
	rec["speed"] = rec["run_speed"] if rec["running"] else rec["walk_speed"]
	if d.has("patk_spd"):
		rec["patk_spd"] = int(d["patk_spd"])
	if d.has("attackable"):
		rec["attackable"] = bool(d["attackable"])
	if str(d.get("name", "")) != "":
		rec["name"] = str(d["name"])
	if str(d.get("title", "")) != "":
		rec["title"] = str(d["title"])
	# A position far from ours is a correction; near it, our walk wins.
	var at := _l2_to_world(Vector3(d["x"], d["y"], d["z"]))
	var was: Vector3 = rec["pos"]
	if not _net_moving.has(int(rec["object_id"])) and \
			Vector2(at.x - was.x, at.z - was.z).length() > 150.0:
		rec["pos"] = Vector3(at.x, was.y if rec["grounded"] else at.y, at.z)
		# The old height at the new spot buried a monster on a slope (gone,
		# still fighting): find the floor there again, from the server's z.
		if rec["grounded"] and rec["node"] != null:
			var fy := _floor_under(Vector3(at.x, maxf(at.y, was.y) + 40.0, at.z))
			rec["pos"].y = fy if fy != INF else at.y
		_net_place(rec)
	if d.get("dead", false) and rec.get("anim", "") != "death":
		_net_moving.erase(int(rec["object_id"]))
		_npc_play(rec, "death")
	elif d.has("dead") and not d["dead"] and rec.get("anim", "") == "death":
		# Resurrected (or a new spawn on a reused id): back on its feet.
		rec["anim"] = ""
		_npc_play(rec, _npc_idle(rec))


# ------------------------------------------------------------------ riding
#
# Ride / UserInfo / CharInfo name a mount (type 1 strider, 2 wyvern, 3 wolf
# and the pet's npc id): its body (an NPC mesh, maybe a content pack to
# fetch first) goes under the rider and fx/mount.gd seats the rider on it.
# A wyvern flies: no floor snapping, heights from the server (others) or
# a straight line to the tapped spot (us, player.gd _fly), as on PC.

var _my_mount := {"type": 0, "npc": 0}
var _my_mount_rig_npc := 0
var _mount_t := 0.0
var _player_head_base := 0.0


func _ride_shot(dir: String, name: String) -> void:
	await RenderingServer.frame_post_draw
	var path := dir.path_join("ride_%s.png" % name)
	get_viewport().get_texture().get_image().save_png(path)
	var l2 := _world_to_l2(player.global_position) if player != null else Vector3.ZERO
	if player.mounted():
		print("[ridetest] %s feet lift %.1f" % [name, player.rig.mount.position.y])
	print("[ridetest] %s at %s server %s mounted %s flying %s state %s head %.1f" % [name, l2.round(),
		_server_pos.round() if _server_pos != Vector3.INF else Vector3.ZERO, player.mounted(),
		player.flying, player._state, player_head])


func _ride_wait(s: float) -> void:
	await get_tree().create_timer(s).timeout


func _ride_test() -> void:
	var dir := str(_args["ride-test"])
	if dir == "" or dir == "true":
		dir = OS.get_user_data_dir()
	var net: Node = get_node("/root/Net")
	_audio.log_notes = true
	await _ride_wait(4.0)
	net.send_admin("visible")
	net.send_admin("unride")
	net.send_admin(str(_args.get("ride-at", "move_to 82930 148600 -3470")))
	await _ride_wait(14.0)
	_cam_dist = 300.0
	_pitch = -0.45
	for kind in ["wolf", "strider"]:
		net.send_admin("ride_" + kind)
		await _ride_wait(4.0)
		await _ride_shot(dir, kind + "_stand")
		# Across the plaza and back (open ground, no wall in the way).
		var spot := _l2_to_world(Vector3(83350.0 if kind == "wolf" else 82800.0, 148600.0, 0.0))
		player.move_to(Vector3(spot.x, player.global_position.y, spot.z))
		await _ride_wait(1.2)
		await _ride_shot(dir, kind + "_run")
		await _ride_wait(3.0)
		net.send_admin("unride")
		await _ride_wait(3.0)
		await _ride_shot(dir, kind + "_off")
	net.send_admin("ride_wyvern")
	await _ride_wait(4.0)
	await _ride_shot(dir, "wyvern_stand")
	# Under the ground (a low server height): it must climb back on.
	player.place(player.global_position - Vector3(0.0, 120.0, 0.0))
	await _ride_wait(0.5)
	await _ride_shot(dir, "wyvern_sunk")
	var spot2 := _l2_to_world(Vector3(83600.0, 148200.0, 0.0))
	player.move_to(Vector3(spot2.x, player.global_position.y, spot2.z))
	await _ride_wait(1.5)
	await _ride_shot(dir, "wyvern_fly")
	await _ride_wait(3.0)
	await _ride_shot(dir, "wyvern_arrived")
	# A tap on the sky (top of the screen, camera tilted up) flies that way.
	_pitch = 0.25
	await _ride_wait(0.3)
	var sky_from := _world_to_l2(player.global_position)
	_tap_move(Vector2(get_viewport().get_visible_rect().size.x * 0.5, 4.0))
	await _ride_wait(2.0)
	var sky_to := _world_to_l2(player.global_position)
	print("[ridetest] sky tap moved %.0f, height %+.0f" % [sky_to.distance_to(sky_from), sky_to.z - sky_from.z])
	await _ride_shot(dir, "wyvern_sky")
	await _ride_wait(3.0)
	print("[ridetest] after climb at %s server %s" % [_world_to_l2(player.global_position).round(), _server_pos.round()])
	await _ride_shot(dir, "wyvern_high")
	# A tap on the ground below dives down to it.
	_pitch = -0.6
	await _ride_wait(0.3)
	var vs := get_viewport().get_visible_rect().size
	_tap_move(Vector2(vs.x * 0.5, vs.y * 0.75))
	print("[ridetest] dive tap goal %s" % (_world_to_l2(player.goal).round() if player.goal != Vector3.INF else "none"))
	await _ride_wait(5.0)
	print("[ridetest] dive at %s server %s" % [_world_to_l2(player.global_position).round(), _server_pos.round()])
	await _ride_shot(dir, "wyvern_dive")
	# A turn: a spot 90 degrees to the right, high - it swings round,
	# banking, along a curve.
	_pitch = -0.25
	var right := player.global_transform.basis.x.normalized()
	player.move_to(player.global_position + right * 900.0 + Vector3(0.0, 300.0, 0.0))
	for i in 3:
		await _ride_wait(0.35)
		print("[ridetest] turn %d yaw %.0f roll %.0f pitch %.0f at %s" % [i, rad_to_deg(player.rotation.y),
			rad_to_deg(player.rotation.z), rad_to_deg(player.rotation.x), _world_to_l2(player.global_position).round()])
		await _ride_shot(dir, "wyvern_turn%d" % i)
	await _ride_wait(4.0)
	print("[ridetest] turn done yaw %.0f roll %.0f moving %s" % [rad_to_deg(player.rotation.y), rad_to_deg(player.rotation.z), player.moving])
	_pitch = -0.18
	net.send_admin("unride")
	await _ride_wait(4.0)
	await _ride_shot(dir, "wyvern_off")
	# Other players riding (CharInfo / Ride / MoveToLocation as the server
	# sends them for someone else).
	var base := _world_to_l2(player.global_position)
	# In front of the camera, side by side (L2 offsets from us).
	var cf := -camera.global_transform.basis.z
	cf.y = 0.0
	cf = cf.normalized()
	var cr := cf.cross(Vector3.UP)
	var l2f := _world_to_l2(cf * 220.0)
	var l2r := _world_to_l2(cr * 110.0)
	var fake := [[700810, 3, 16041, l2f - l2r, 1, true], [700811, 1, 12526, l2f, 4, false],
		[700812, 2, 12621, l2f * 1.8 + l2r * 1.5 + Vector3(0, 0, 160), 5, true]]
	for f in fake:
		var paper := []
		paper.resize(26)
		paper.fill(0)
		paper[Chars.SLOT_RHAND] = 2
		var at: Vector3 = base + f[3]
		_on_world("char", {"x": int(at.x), "y": int(at.y), "z": int(at.z), "object_id": f[0],
			"name": "Rider%d" % f[1], "race": f[4], "female": f[5], "base_class": 0, "class_id": 0,
			"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
			"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 0,
			"clan_id": 0, "crest": 0, "ally_id": 0, "ally_crest": 0, "clan_rep": 0, "pledge_type": 0,
			"running": true, "run_speed": 180, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300,
			"radius": 8.0, "height": 23.0, "heading": 0, "mount_type": f[1], "mount_npc": f[2],
			"flying": false})
	await _ride_wait(4.0)
	for f in fake:
		var r: Dictionary = _net_objects.get(f[0], {})
		var rn: Node3D = r.get("node")
		print("[ridetest] other %d node %s rig %s pos %s head %.1f flying %s" % [f[0], rn != null,
			MountRig.of(rn) != null if rn != null else false, _world_to_l2(r.get("pos", Vector3.ZERO)).round(),
			float(r.get("head", 0)), r.get("flying", false)])
	await _ride_shot(dir, "others_stand")
	for f in fake:
		var from: Vector3 = base + f[3]
		_on_world("move", {"object_id": f[0], "from": from, "to": from + l2r * 3.0 + Vector3(0, 0, 120 if f[1] == 2 else 0)})
	await _ride_wait(1.0)
	await _ride_shot(dir, "others_run")
	await _ride_wait(2.0)
	_on_world("ride", {"object_id": 700810, "mounted": false, "mount_type": 0, "mount_npc": 0,
		"at": base + Vector3(160, 280, 0)})
	await _ride_wait(1.0)
	for f in fake:
		var r2: Dictionary = _net_objects.get(f[0], {})
		var rn2: Node3D = r2.get("node")
		print("[ridetest] other %d after: rig %s pos %s" % [f[0],
			MountRig.of(rn2) != null if rn2 != null else false, _world_to_l2(r2.get("pos", Vector3.ZERO)).round()])
	await _ride_shot(dir, "others_after")
	print("[ridetest] done")
	if _args.has("ride-quit"):
		get_tree().quit()


func _set_my_mount(type: int, npc: int, flying: bool) -> void:
	if type <= 0 or npc <= 0:
		type = 0
		npc = 0
		flying = false
	_my_mount = {"type": type, "npc": npc}
	if player != null and player.flying != flying:
		player.flying = flying
		player.stop()
		player.rotation.x = 0.0
		player.rotation.z = 0.0
		if flying and _server_pos != Vector3.INF:
			var at := player.global_position
			at.y = _l2_to_world(_server_pos).y
			player.global_position.y = player.fly_y(at)
	_apply_my_mount()


## Our own mount on the player body: none, the same one, or (re)built once
## its mesh is loaded (else _mount_tick tries again).
func _apply_my_mount() -> void:
	if player == null or player.model == null:
		return
	var npc := int(_my_mount["npc"])
	if npc == _my_mount_rig_npc and (npc == 0 or player.mounted()):
		return
	MountRig.detach(player.model)
	player.rig = null
	_my_mount_rig_npc = 0
	if _player_head_base > 0.0:
		player_head = _player_head_base
	if npc == 0:
		var was: String = player._state
		player._state = ""
		player._play(was if was != "" else "wait")
		return
	var mnode := _mount_node(npc)
	if mnode == null:
		return
	if _player_head_base <= 0.0:
		_player_head_base = player_head
	var rig = MountRig.attach(player.model, player.model, mnode, int(_my_mount["type"]), npc)
	rig.audio = _audio
	player.rig = rig
	_my_mount_rig_npc = npc
	player._state = ""
	player._play("wait")
	print("[ride] me on npc %d (type %d))" % [npc, int(_my_mount["type"])])


func _set_rec_mount(rec: Dictionary, type: int, npc: int, flying: bool) -> void:
	if type <= 0 or npc <= 0:
		type = 0
		npc = 0
		flying = false
	var was_flying: bool = rec.get("flying", false)
	rec["mount_type"] = type
	rec["mount_npc"] = npc
	rec["flying"] = flying
	if was_flying and not flying:
		rec["grounded"] = false     # landed: find the floor again
	_apply_rec_mount(rec)


func _apply_rec_mount(rec: Dictionary) -> void:
	var node: Node3D = rec.get("node")
	if node == null:
		return
	var npc := int(rec.get("mount_npc", 0))
	var rig = MountRig.of(node)
	if rig != null and int(rig.mount_npc) == npc:
		return
	if rig != null:
		MountRig.detach(node)
		if rec.has("head_base"):
			rec["head"] = rec["head_base"]
		# On foot again: the rider's own clip (it held the riding pose).
		var a := str(rec.get("anim", "wait"))
		rec["anim"] = ""
		for pair in _npc_players:
			if pair[0] == node:
				(pair[1] as AnimationPlayer).stop()
		_npc_play(rec, a if a != "" else "wait")
	if npc == 0:
		rec.erase("mount_pending")
		return
	var mnode := _mount_node(npc)
	if mnode == null:
		rec["mount_pending"] = true
		return
	rec.erase("mount_pending")
	if not rec.has("head_base"):
		rec["head_base"] = rec["head"]
	var nrig = MountRig.attach(node, node, mnode, int(rec.get("mount_type", 1)), npc)
	nrig.audio = _audio
	var cur := str(rec.get("anim", "wait"))
	nrig.play(cur if cur != "" else "wait", 1.0)


## A mount's body, instanced from its NPC mesh, or null while that loads
## (_proto_ready starts the download of its content pack).
func _mount_node(npc: int) -> Node3D:
	var info: Dictionary = _npc_index.get(npc, {})
	if info.is_empty():
		if not _net_missing.has(npc):
			_net_missing[npc] = true
			print("[ride] no mesh for mount npc %d" % npc)
		return null
	var path := str(info["path"])
	if not _proto_ready(path):
		return null
	var src: Variant = _npc_protos[path]
	var n: Node3D = src.instantiate() if src is PackedScene else src.duplicate()
	if n == null:
		return null
	Chars.unmirror(n)
	if not _specular_flat.has(path):
		_specular_flat[path] = true
		_flatten_specular(n)
	_character_layers(n)
	return n


## Mounts whose mesh was still loading, and the name plates over riders.
func _mount_tick(delta: float) -> void:
	_mount_t += delta
	if _mount_t < 0.4:
		return
	_mount_t = 0.0
	if player != null and int(_my_mount["npc"]) != _my_mount_rig_npc:
		_apply_my_mount()
	if player != null and player.mounted() and _player_head_base > 0.0:
		player_head = _player_head_base + float(player.rig.seat_height())
	for oid in _net_objects:
		var rec: Dictionary = _net_objects[oid]
		if rec.get("mount_pending", false) and rec.get("node") != null:
			_apply_rec_mount(rec)
		var n: Node = rec.get("node")
		if n != null and rec.has("head_base"):
			var rig = MountRig.of(n)
			if rig != null:
				rec["head"] = float(rec["head_base"]) + float(rig.seat_height())


func _net_remove(oid: int) -> void:
	var rec: Dictionary = _net_objects.get(oid, {})
	if rec.is_empty():
		return
	if rec["node"] != null:
		_free_record(rec)
	_npc_records.erase(rec)
	_net_objects.erase(oid)
	_net_moving.erase(oid)


## converter/mesh_align.py: per body [MeshOrigin.z, MeshScale x, y, z,
## lowest point]. The game draws a pawn's mesh at floor + collision height
## - MeshOrigin.z * scale; the converted body has its z = 0 on the floor,
## which is the same for nearly every body. A body that reaches below its
## origin (the Broadcasting Tower's jewel, centred on it) sank into the
## ground: lift those by the game's rule. Never lowered - against the
## server's collision heights the rule would bury some ground monsters.
var _mesh_align: Variant = null

func _mesh_lift(rec: Dictionary) -> float:
	if _mesh_align == null:
		_mesh_align = {}
		var path := _npcs_dir.path_join("mesh_align.json")
		if FileAccess.file_exists(path):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if parsed is Dictionary:
				_mesh_align = parsed
	var a: Variant = (_mesh_align as Dictionary).get(str(rec["glb"]).get_file())
	if not a is Array or (a as Array).size() < 5:
		return 0.0
	# Floating monsters (floating_skeleton: Necromancer of the Valley, Floating
	# Skull) hover by the game's rule too: their still body ends at the origin,
	# but their idle sways below it and sank into the ground (2026-12-21).
	if float(a[4]) > -5.0 and not str(rec["glb"]).get_file().to_lower().contains("floating_"):
		return 0.0
	var ch := float(rec.get("ch", 0.0))
	if ch <= 0.0:
		ch = float(_npc_index.get(int(rec["id"]), {}).get("collisionHeight", 0.0))
	if ch <= 0.0:
		return 0.0
	return maxf(ch - float(a[0]) * float(a[3]), 0.0)


## Put a record's body where the record says, facing its heading.
func _net_place(rec: Dictionary) -> void:
	var node: Node3D = rec["node"]
	if node == null:
		return
	node.position = rec["pos"]
	var theta: float = rec["heading"] * TAU / 65536.0
	var want := atan2(-cos(theta), -sin(theta))
	if not rec.get("flying", false):
		node.rotation.y = want
		node.rotation.z = 0.0
		_fly_easing.erase(int(rec.get("object_id", 0)))
		return
	# Someone on a wyvern swings round to a new heading and banks into
	# the turn (the server's path stays straight; only the body eases).
	var now := Time.get_ticks_msec()
	var dt := clampf(float(now - int(rec.get("turn_t", now))) / 1000.0, 0.0, 0.1)
	rec["turn_t"] = now
	var rate := maxf(float(rec.get("speed", 250.0)) / 120.0, 2.0)
	var diff := wrapf(want - node.rotation.y, -PI, PI)
	var turn := clampf(diff, -rate * dt, rate * dt)
	node.rotation.y = wrapf(node.rotation.y + turn, -PI, PI)
	var roll := clampf(turn / maxf(rate * dt, 0.0001), -1.0, 1.0) * PlayerScript.FLY_BANK if dt > 0.0 else 0.0
	node.rotation.z = move_toward(node.rotation.z, roll, PlayerScript.BANK_RATE * maxf(dt, 0.016))
	var oid := int(rec.get("object_id", 0))
	if absf(diff - turn) > 0.01 or absf(node.rotation.z) > 0.01:
		_fly_easing[oid] = true
	else:
		_fly_easing.erase(oid)


## Play the first clip whose name starts with key ("wait", "run", "walk",
## "death"); death holds its last frame.
## SocialAction id -> the body's clip (ActionWnd research spec: the
## RequestActionUse social ids 12... send these).
const SOCIAL_CLIPS := {2: "social_nod", 3: "social_victory", 4: "charge", 5: "social_no",
	6: "social_yes", 7: "social_bow", 8: "social_unaware", 9: "social_waiting_a",
	10: "social_laugh", 11: "social_clap", 12: "social_dance", 13: "social_sad",
	14: "social_charming", 15: "social_shy", 16: "social_couple_bow",
	17: "social_couple_dance", 18: "social_couple_hifive"}
## Walk (true) or run, as the server last said (ChangeMoveType for us).
var _walk_mode := false
## Our height as the server has it (its geodata can differ from our floor
## by more than the 50 a drop request may be off).
var _server_z := INF
## Where the server last put us (UserInfo, its moves' destinations, stops,
## ValidateLocation), L2 units; INF until known.
var _server_pos := Vector3.INF


## Where the server thinks we stand, for requests it range-checks (drop):
## a step in front of us (40 units, well inside its 150), so what we drop
## is not hidden under our own feet.
func _my_l2_spot() -> Vector3:
	var fwd := -player.global_transform.basis.z
	fwd.y = 0.0
	var step := _world_to_l2(fwd.normalized() * 40.0)
	# The server measures from where IT has us, which can be a way off the
	# spot drawn here: start from that when known.
	var base := _server_pos if _server_pos != Vector3.INF else _world_to_l2(player.global_position)
	var at := base + Vector3(step.x, step.y, 0.0)
	if _server_z != INF:
		at.z = _server_z
	print("[drop] at %s (server %s, here %s)" % [at, _server_pos, _world_to_l2(player.global_position)])
	return at


## Where an item dragged out of the inventory lands: the ground under the
## finger, as the desktop drops at the cursor. The server takes a spot
## within 150 of where IT has us (2D) and 50 in height, so the offset from
## our drawn position is laid on the server's position and kept to 140 /
## 45; nothing under the finger (the sky) falls back to one step ahead.
const DROP_REACH := 140.0


func _drop_spot(screen: Vector2) -> Vector3:
	if player == null or not _any_collision():
		return _my_l2_spot()
	var from := camera.project_ray_origin(screen)
	var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(
		from, from + camera.project_ray_normal(screen) * 20000.0))
	if hit.is_empty():
		return _my_l2_spot()
	var d := _world_to_l2(hit.position) - _world_to_l2(player.global_position)
	var flat := Vector2(d.x, d.y).limit_length(DROP_REACH)
	var base := _server_pos if _server_pos != Vector3.INF else _world_to_l2(player.global_position)
	var at := base + Vector3(flat.x, flat.y, 0.0)
	at.z = (_server_z if _server_z != INF else base.z) + clampf(d.z, -45.0, 45.0)
	return at


## Emote / sit voices: ChrSound.<voice>_<what> (Social_Action group).
## The desktop plays them from sound notifies inside the emote clips; the
## emote -> sound pairing here is by name (Greeting, Victory, Laugh...).
const SOCIAL_SOUNDS := {2: "Greeting", 3: "Victory", 4: "Followme", 5: "Angry", 6: "Agree",
	7: "Salute", 8: "Wonder", 9: "Yawn", 10: "Laugh", 11: "Cheer", 12: "Dance", 13: "Cry",
	14: "Admiration", 15: "Scare"}
const VOICES := {"MFighter": "MHFighter", "FFighter": "FHFighter", "MMagic": "MHMagician",
	"FMagic": "FHMagician", "MElf": "MElf", "FElf": "FElf", "MDarkElf": "MDElf", "FDarkElf": "FDElf",
	"MOrc": "MOFighter", "FOrc": "FOFighter", "MShaman": "MOMagician", "FShaman": "FOMagician",
	"MDwarf": "MDwarf", "FDwarf": "FDwarf", "MKamael": "MHFighter", "FKamael": "FHFighter"}
## Combat voices (attack shout, hurt cry, death): ChrSound has Kamael ones
## too (the emote set above has none, so emotes keep the human ones).
const COMBAT_VOICES := {"MKamael": "MKamael", "FKamael": "FKamael"}


## The weapon in my hands (item id from the paperdoll: two-handed slot,
## else the right hand), 0 when bare-handed. `_dressed` is the live doll
## (me keeps no paperdoll updates); me's is the character-select one.
func _my_weapon_id() -> int:
	var doll: Array = _dressed if not _dressed.is_empty() else me.get("paperdoll", [])
	for slot in [Chars.SLOT_LRHAND, Chars.SLOT_RHAND]:
		if slot < doll.size() and int(doll[slot]) > 0:
			return int(doll[slot])
	return 0


## The ChrSound voice group of my character for combat sounds ("" unknown).
func _my_combat_voice() -> String:
	var app := Chars.appearance(me)
	if app.is_empty():
		return ""
	var body := Chars.body_name(int(app["race"]), bool(app["female"]), int(app["class_id"]))
	return str(COMBAT_VOICES.get(body, VOICES.get(body, "")))


func _voice(oid: int, what: String) -> void:
	var app := {}
	var node: Node3D = null
	if oid == _my_id:
		app = Chars.appearance(me)
		node = player
	else:
		var rec: Dictionary = _net_objects.get(oid, {})
		app = rec.get("appearance", {})
		node = rec.get("node")
	if app.is_empty() or node == null or _audio == null:
		return
	var voice: String = VOICES.get(Chars.body_name(int(app["race"]), bool(app["female"]),
		int(app["class_id"])), "")
	if voice == "":
		return
	if what == "Standup" and voice == "FHMagician":
		what = "Stand"
	var key := "ChrSound.%s_%s" % [voice, what]
	var file := "res://tiles/fx/sound/ChrSound/%s_%s.wav" % [voice, what]
	if not FileAccess.file_exists(file):
		if not await get_node("/root/Content").ensure_files([file]):
			return
	if is_instance_valid(node):
		_audio.play(key, node.global_position, 0.9, 1500.0)


## Another character plays a one-off clip (by name prefix), then `after`.
func _npc_once(rec: Dictionary, prefix: String, after: String) -> void:
	var node: Node = rec.get("node")
	if node == null:
		return
	for pair in _npc_players:
		if pair[0] != node:
			continue
		var ap: AnimationPlayer = pair[1]
		for nm in ap.get_animation_list():
			if nm.to_lower().begins_with(prefix):
				var a := ap.get_animation(nm)
				a.loop_mode = Animation.LOOP_NONE
				ap.play(nm, 0.15)
				rec["anim"] = nm
				await get_tree().create_timer(a.length).timeout
				if rec.get("anim", "") == nm:
					_npc_play(rec, after)
				return


func _npc_play(rec: Dictionary, key: String) -> void:
	# A body stays down once dead: a late stop, idle or wander after the
	# Die packet must not stand it back up before it is removed.
	if rec.get("anim", "") == "death" and key != "death":
		return
	rec["anim"] = key
	var node: Node = rec["node"]
	if node == null:
		return
	var mrig = MountRig.of(node)
	if mrig != null:
		mrig.play(key, mrig.rate_for(key, float(rec.get("run_speed", 0.0))))
		return
	for pair in _npc_players:
		if pair[0] != node:
			continue
		var ap: AnimationPlayer = pair[1]
		var pick := ""
		if rec.has("family") and key != "death":
			# A player body: the weapon family's clip of the action.
			if key == "atk":
				var swings_f: Array = Chars.atk_clips(ap, rec["family"])
				if not swings_f.is_empty():
					pick = swings_f[randi() % swings_f.size()]
			else:
				pick = Chars.clip(ap, key, rec["family"])
		if pick == "" and key == "atk":
			var swings: Array = []
			for nm in ap.get_animation_list():
				var low: String = nm.to_lower()
				if low.begins_with("atk") and not low.begins_with("atkwait"):
					swings.append(nm)
			if not swings.is_empty():
				pick = swings[randi() % swings.size()]
		for want in [key, "walk" if key == "run" else ("wait" if key == "atkwait" else key)]:
			if pick != "" or key == "atk":
				break
			if key == "death":
				# "Death" (a monster) or "Death_MOrc" (a player body), never
				# "DeathWait" (lying still, a loop).
				for nm in ap.get_animation_list():
					var low: String = nm.to_lower()
					if low == "death" or low.begins_with("death_"):
						pick = nm
						break
					if pick == "" and low.begins_with("death") and not low.contains("wait") 							and not low.contains("other"):
						pick = nm   # Death01_x, Death2_x: kept unless a plain one follows
				break
			for nm in ap.get_animation_list():
				if nm.to_lower().begins_with(want):
					pick = nm
					break
		# Starting to move: animate now, not at the next distance check.
		if (key == "run" or key == "walk") and not ap.has_meta("stone"):
			ap.active = true
		if pick == "" or (ap.current_animation == pick and key != "atk"):
			return
		var anim := ap.get_animation(pick)
		anim.loop_mode = Animation.LOOP_NONE if key == "death" or key == "atk" \
			else Animation.LOOP_LINEAR
		var rate := 1.0
		if key == "atk":
			rate = anim.length / maxf(float(rec.get("swing_len", anim.length)), 0.2)
		ap.play(pick, 0.1, rate)
		if key == "atk":
			ap.seek(0.0, true)
		return


## Another character attacks or casts: it stands where it is. Its walk is
## played out toward the last destination the server sent; an Attack or a
## MagicSkillUse means the server stopped it (the desktop stops the actor
## on these packets too), else it slid along while swinging, shooting or
## casting (user report 2026-11-18). A new move from the server starts it
## walking again.
func _halt_net(oid: int) -> void:
	var rec: Dictionary = _net_objects.get(oid, {})
	if rec.is_empty() or not _net_moving.has(oid):
		return
	_net_moving.erase(oid)
	rec["dest"] = rec["pos"]


func _net_tick(delta: float) -> void:
	if not _online:
		return
	_mount_tick(delta)
	_tick_swings()
	_auto_attack_test()
	_bypass_test()
	if not floaters.is_empty() and Time.get_ticks_msec() - int(floaters[0]["born"]) > 1200:
		floaters.pop_front()
	# Everything the server set moving walks its line here, on the floor.
	for oid in _fly_easing.keys():
		# Stopped mid-turn: finish easing round (moving ones place below).
		var er: Dictionary = _net_objects.get(oid, {})
		if er.is_empty() or er.get("node") == null:
			_fly_easing.erase(oid)
		elif not _net_moving.has(oid):
			_net_place(er)
	for oid in _net_moving.keys():
		var rec: Dictionary = _net_objects.get(oid, {})
		if rec.is_empty():
			_net_moving.erase(oid)
			continue
		var dest: Vector3 = rec["dest"]
		var pos: Vector3 = rec["pos"]
		var flat := Vector2(dest.x - pos.x, dest.z - pos.z)
		var step: float = rec["speed"] * delta
		var flying_m: bool = rec.get("flying", false)
		if flying_m:
			# In the air (a wyvern): the height goes along with the
			# distance, no floor under it.
			var left := maxf(flat.length(), 0.001)
			if flat.length() <= 0.001:
				pos.y = move_toward(pos.y, dest.y, step)
			else:
				pos.y = dest.y if left <= step else lerpf(pos.y, dest.y, step / left)
		var dir := flat.normalized() if flat.length() > 0.001 else Vector2.ZERO
		if flat.length() <= step:
			pos.x = dest.x
			pos.z = dest.z
			_net_moving.erase(oid)
			_npc_play(rec, _npc_idle(rec))
		else:
			pos.x += dir.x * step
			pos.z += dir.y * step
		if dir != Vector2.ZERO:
			rec["heading"] = float(_l2_heading(atan2(-dir.x, -dir.y)))
		if rec["node"] != null and not flying_m:
			var y := _floor_under(pos + Vector3(0.0, 40.0, 0.0))
			if y != INF:
				# Not up onto what the server lets nobody step on (geo.gd).
				var was: Vector3 = rec["pos"]
				var held := float(rec.get("held", 0.0))
				if y - was.y > GeoScript.RISE and y - was.y < 80.0 and (held > 0.0 or not _geo.can(was, pos)) \
						and held + step < GeoScript.HOLD * 2.0:
					rec["held"] = held + step
					y = was.y
				else:
					rec["held"] = 0.0
				pos.y = y
		elif rec["node"] != null:
			# In flight: only never under the floor (a climb starts on it).
			var fl := _floor_under(pos + Vector3(0.0, 120.0, 0.0))
			if fl != INF:
				pos.y = maxf(pos.y, fl)
		rec["pos"] = pos
		rec["tile"] = _tile_key_at(pos)
		_net_place(rec)

	if player == null or not _net_ready:
		return
	_geo_tick -= delta
	if _geo_tick <= 0.0:
		_geo_tick = 1.0
		_geo.content = get_node_or_null("/root/Content")
		player.geo = _geo
		_geo.near(player.global_position)
	var net: Node = get_node("/root/Net")
	var here := _world_to_l2(player.global_position)
	if _vehicles.aboard():
		# On a boat: its deck taps walk (vehicles.tap), a tap ashore gets
		# off at a dock; no plain moves or positions while riding.
		if player.requested != Vector3.INF:
			_vehicles.request(player.requested)
			player.requested = Vector3.INF
			player.stop()
		return
	if player.requested != Vector3.INF:
		# Every walk asked for, even one a wall ended at its first step:
		# the server's pathfinding then routes round it (MoveToLocation per
		# waypoint, followed in _server_moves_me).
		var want: Vector3 = player.requested
		player.requested = Vector3.INF
		if want.distance_to(_net_goal_sent) > 1.0:
			_net_goal_sent = want
			net.send_move(_world_to_l2(want), here)
			if str(_args.get("tier2-test", "")) in ["pathwalk", "goto"]:
				print("[path] sent move to %s from %s" % [_world_to_l2(want).round(), here.round()])
			_tut_event(1)
			_macro_run.stop()
	elif player.goal == Vector3.INF:
		_net_goal_sent = Vector3.INF
		_net_steer_t += delta
		if player.steer_dir != Vector3.ZERO and _net_steer_t > 0.25:
			# Keys: keep asking for a point ahead while one is held.
			_net_steer_t = 0.0
			net.send_move(_world_to_l2(player.global_position + player.steer_dir * 250.0), here)
			_tut_event(1)
			_macro_run.stop()
	_net_valid_t += delta
	var moving: bool = player.moving
	if (moving and _net_valid_t > 1.0) or (_net_was_moving and not moving):
		_net_valid_t = 0.0
		net.send_position(here, _l2_heading(player.rotation.y))
	_net_was_moving = moving


# ----------------------------------------------------------------- combat
#
# Online only. A tap on an NPC sends Action: the first selects it (the
# server answers MyTargetSelected and a StatusUpdate with its HP), one on
# the current target attacks a monster or talks to townsfolk - the server
# walks the character there (MoveToPawn, taken as a local goal) and then
# swings (Attack, both ways) or opens the dialogue (NpcHtmlMessage).
# StatusUpdate keeps HP/MP; Die / Revive / "Return to village" handle
# death. nameplates.gd draws `me`, `floaters` and `dialog`.

var me := {}          # name, level, hp, max_hp, mp, max_mp, exp
## The inventory, object id -> item (ItemList / InventoryUpdate).
var inventory := {}
var floaters: Array = []
var dialog := {}      # title, lines, links, scroll, object_id


## The main server's feature windows (ui/rwnd.gd, nameplates.rw): a tap
## on one, its answers, and the Ultralight packets / L2CR_ tokens the server
## meant for the desktop's pages. Window ids an rwnd claims in `ul_ids`.
func _rw_tap(act: Dictionary) -> void:
	var w: RefCounted = _plates.rw_window(str(act.get("w", "")))
	if w == null:
		return
	var id := str(act.get("id", ""))
	if id != "swallow":
		UIKit.play("InterfaceSound/click_01", -8.0)
	var res: Dictionary = w.act(act)
	if res.has("keyboard"):
		_text_field("rw:" + str(w.key), bool(res["keyboard"]))
	if res.has("confirm"):
		_plates.confirm.on_expire = _confirm_answer
		_plates.confirm.push(str(res["confirm"][0]), -1.0, "rw", {"w": w.key, "data": res["confirm"][1]})
	if res.has("open"):
		var other: RefCounted = _plates.rw_window(str(res["open"]))
		if other != null:
			other.show_window()
			_plates.raise("rw:" + str(other.key))


## Leaving the world (restart, disconnect): every feature window closes,
## sending its own close bypass where it has one (the GM panel must).
func _rw_close_all() -> void:
	if _plates == null:
		return
	for w in _plates.rw.values():
		if w.open:
			w.close()


## A feature window opened and brought to the front.
func _rw_show(key: String) -> void:
	var w: RefCounted = _plates.rw_window(key) if _plates != null else null
	if w != null:
		w.show_window()
		_plates.raise("rw:" + key)


## Sieges, the Olympiad, party rooms, the command channel (net/
## extra_packets.gd): an invitation is asked, the rest is their window's.
func _rw_event(key: String, what: String, d: Dictionary) -> void:
	var w: RefCounted = _plates.rw_window(key) if _plates != null else null
	if w == null:
		return
	if what == "ask":
		var q: Array = w.question(d)
		_plates.confirm.on_expire = _confirm_answer
		_plates.confirm.push(str(q[0]), float(q[1]), "rw", {"w": key, "data": d})
		return
	if key == "siege" and what == "info":
		dialog = {}
	w.on_event(what, d)


func _rw_ul(d: Dictionary) -> void:
	var wid := int(d.get("id", 0))
	var claimed := false
	# Every window that claims the id gets it (the board hub and the social
	# windows share window 10).
	for w in _plates.rw.values() if _plates != null else []:
		if w.get("ul_ids") != null and (w.ul_ids as Array).has(wid):
			w.on_ul(d)
			claimed = true
	if claimed:
		return
	if OS.is_debug_build() or _args.has("ul-log"):
		print("[ul] unclaimed op %d window %d: %s" % [int(d["op"]), wid, str(d.get("str", "")).left(160)])


func _rw_token(token: String) -> bool:
	if _plates == null:
		return false
	for w in _plates.rw.values():
		if w.on_token(token):
			return true
	return false


## The main server's int64 side channels (the desktop's ChatWnd.uc /
## OnScreenDmg.uc / DetailStatusWnd.uc do the same): damage and stats can
## pass 2,147,483,647, which every regular packet clamps to int32.
## SystemMessage 6065 = the true damage of the damage line that follows it
## (2261 / 2262 / 2281 slot 2, 35 / 1130 slot 0); 6064 = the true P. Atk,
## M. Atk, P. Def, M. Def. Neither is a chat line of its own.
const INT32_MAX := 2147483647
const TRUE_DAMAGE_ID := 6065
const TRUE_STATS_ID := 6064
const TRUE_DAMAGE_SLOT := {35: 0, 1130: 0, 2261: 2, 2262: 2, 2281: 2}
var _pending_true_damage := -1
## True damage values above int32 that arrived before the hit they belong
## to was drawn, [value, msec], and clamped hits drawn before theirs did.
var _true_hits: Array = []
var _clamped_floats: Array = []


## True when `d` was a side-channel message (consumed, never shown).
## Splices a pending true damage into the damage line's parameter.
func _true_value_channel(d: Dictionary) -> bool:
	var id := int(d.get("id", 0))
	var params: Array = d.get("params", [])
	if id == TRUE_DAMAGE_ID:
		if not params.is_empty():
			_pending_true_damage = int(params[0][1])
			if _pending_true_damage > INT32_MAX:
				_true_damage_arrived(_pending_true_damage)
		return true
	if id == TRUE_STATS_ID:
		var v := []
		for pr in params:
			v.append(int(pr[1]))
		if v.size() >= 4:
			me["true_stats"] = {"patk": v[0], "matk": v[1], "pdef": v[2], "mdef": v[3]}
		return true
	if _pending_true_damage >= 0 and TRUE_DAMAGE_SLOT.has(id):
		var slot: int = TRUE_DAMAGE_SLOT[id]
		if slot < params.size():
			params[slot] = [0, UI_L2.big(_pending_true_damage, true)]
		_pending_true_damage = -1
	return false


func _true_damage_arrived(v: int) -> void:
	var now := Time.get_ticks_msec()
	while not _clamped_floats.is_empty():
		var f: Dictionary = _clamped_floats.pop_front()
		if now - int(f["born"]) < 1500:
			_float(f["pos"], UI_L2.big(v, true), f["colour"], f["big"])
			return
	_true_hits.append([v, now])
	if _true_hits.size() > 8:
		_true_hits.pop_front()


## The text of a hit's number: a clamped one takes its true value from
## 6065, now or when it comes (else it shows the clamped figure).
func _hit_number(pos: Vector3, damage: int, colour: Color, crit: bool) -> void:
	if damage < INT32_MAX:
		_float(pos, UI_L2.big(damage, true), colour, crit)
		return
	var now := Time.get_ticks_msec()
	while not _true_hits.is_empty():
		var t: Array = _true_hits.pop_front()
		if now - int(t[1]) < 1500:
			_float(pos, UI_L2.big(int(t[0]), true), colour, crit)
			return
	var f := {"pos": pos, "colour": colour, "big": crit, "born": now}
	_clamped_floats.append(f)
	get_tree().create_timer(0.8).timeout.connect(func() -> void:
		if _clamped_floats.has(f):
			_clamped_floats.erase(f)
			_float(pos, UI_L2.big(damage, true), colour, crit))


func _float(pos: Vector3, text: String, colour: Color, big := false) -> void:
	floaters.append({"pos": pos, "text": text, "colour": colour, "big": big,
		"born": Time.get_ticks_msec()})
	if floaters.size() > 40:
		floaters.pop_front()


## World position of an object's head, for numbers and facing.
func _head_of(oid: int) -> Vector3:
	if oid == _my_id and player != null:
		return player.global_position + Vector3(0.0, player_head, 0.0)
	var rec: Dictionary = _net_objects.get(oid, {})
	if rec.is_empty():
		return Vector3.INF
	var n: Node3D = rec["node"]
	var feet: Vector3 = n.global_position if n != null else rec["pos"]
	return feet + Vector3(0.0, float(rec["head"]), 0.0)


func _on_combat(kind: String, d: Dictionary) -> void:
	var oid := int(d.get("object_id", 0))
	if _args.has("auto-attack") and kind in ["attack", "my_target", "combat", "html", "revive"]:
		print("[auto] %s %s" % [kind, d if kind != "html" else str(d["html"]).left(120)])
	match kind:
		"attack":
			var hits: Array = d["hits"]
			var first := int(hits[0]["target"]) if not hits.is_empty() else 0
			var aim := _head_of(first)
			# The server's attack cycle is 500000 / attack speed ms and the
			# blow lands at its middle (Creature.doAttack: timeToHit =
			# timeAtk / 2); the swing fills the cycle, the hit waits for it.
			var cycle := _attack_cycle(oid)
			if _args.has("auto-attack"):
				print("[auto] cycle %.2f s for %d" % [cycle, oid])
			_bow_shot(oid, first, cycle)
			for h in hits:
				_shot_hit(int(h["target"]), int(h["flags"]), cycle * 0.5)
			if oid == _my_id:
				if player != null and aim != Vector3.INF:
					player.swing(aim, cycle)
					if _audio != null:
						_audio.play_player("attack_voice", player.global_position, 0.3, _my_combat_voice())
						# The weapon's whoosh, timed so its swell (about 0.1 s in)
						# peaks just before the blow lands at the cycle's middle.
						var at_swing := player.global_position
						get_tree().create_timer(maxf(cycle * 0.5 - 0.14, 0.0)).timeout.connect(
							func() -> void:
								if _audio != null:
									_audio.play_weapon("weapon_swing", _my_weapon_id(), at_swing))
			else:
				var rec: Dictionary = _net_objects.get(oid, {})
				if not rec.is_empty():
					# The packet carries where the attacker stands: a
					# monster that closed in while we missed its moves is
					# put right here.
					var here := _l2_to_world(d["at"])
					var was: Vector3 = rec["pos"]
					if not _net_moving.has(oid) and Vector2(here.x - was.x, here.z - was.z).length() > 60.0:
						rec["pos"] = Vector3(here.x, was.y, here.z)
					if aim != Vector3.INF:
						var from: Vector3 = rec["pos"]
						var to := aim - from
						rec["heading"] = float(_l2_heading(atan2(-to.x, -to.z)))
						_net_place(rec)
					_halt_net(oid)
					_npc_swing(rec, cycle)
			# The packet comes as the swing starts; the blade lands about a
			# third of a second later, and that is when the client shows the
			# number and the hit effect.
			var attacker := oid
			get_tree().create_timer(cycle * 0.5).timeout.connect(func() -> void:
				_land_hits(attacker, hits))
		"vitality":
			# ExVitalityPointInfo: the points change as we hunt (UserInfo only
			# carries them now and then); the HUD's icon and bar follow.
			var before := HudWindows.vitality_level(int(me.get("vitality", 0)))
			me["vitality"] = int(d["points"])
			if _plates != null and HudWindows.vitality_level(int(me["vitality"])) != before:
				_plates.vitality_flash_ms = Time.get_ticks_msec()
		"status":
			var attrs: Dictionary = d["attrs"]
			var into: Dictionary = me if oid == _my_id else _net_objects.get(oid, {})
			if into.is_empty() and oid != _my_id:
				return
			for id in attrs:
				var v := int(attrs[id])
				match int(id):
					1: into["level"] = v
					2:
						if oid == _my_id and into.has("exp") and v > int(into["exp"]) and player != null:
							_float(_head_of(_my_id), "+%d XP" % (v - int(into["exp"])),
								Color(0.6, 0.9, 1.0))
						into["exp"] = v
					9: into["hp"] = v
					10: into["max_hp"] = v
					11: into["mp"] = v
					12: into["max_mp"] = v
					33: into["cp"] = v
					34: into["max_cp"] = v
					14: into["load"] = v
					15: into["max_load"] = v
					26:
						into["pvp_flag"] = v
						if oid != _my_id:
							into["name_colour"] = UI_L2.name_colour(int(into.get("karma", 0)), v,
								int(into.get("server_name_color", 0xFFFFFF)))
					27:
						into["karma"] = v
						if oid != _my_id:
							into["name_colour"] = UI_L2.name_colour(v, int(into.get("pvp_flag", 0)),
								int(into.get("server_name_color", 0xFFFFFF)))
					18: into["patk_spd"] = v
		"my_target":
			if oid == _my_id and player != null:
				# Ourselves (the status window was tapped).
				if not target.get("self", false):
					_set_target({"self": true, "object_id": _my_id, "name": _player_name,
						"node": player, "radius": 10.0, "head": player_head,
						"attackable": false})
				return
			var rec: Dictionary = _net_objects.get(oid, {})
			if not rec.is_empty():
				rec["level_diff"] = int(d.get("level_diff", 0))
				if not is_same(rec, target):
					_set_target(rec)
		"untarget":
			if _net_objects.has(oid):
				_net_objects[oid]["aim"] = 0
			if oid == _my_id:
				_clear_target()
		"aims":
			# Assist (action 6) takes the target of the one we have selected.
			if _net_objects.has(oid):
				_net_objects[oid]["aim"] = int(d["target"])
		"event_look":
			_event_look[oid] = int(d["ave"])
			if _worn_base.has(oid):
				_set_worn(oid, _worn_base[oid][0], _worn_base[oid][1])
			elif oid == _my_id:
				_set_worn(oid, false, 0)
		"combat":
			if oid == _my_id:
				if player != null:
					player.combat = d["on"]
			else:
				var rec: Dictionary = _net_objects.get(oid, {})
				if not rec.is_empty():
					rec["combat"] = d["on"]
					if not _net_moving.has(oid) and str(rec.get("anim", "")) in ["wait", "atkwait"]:
						_npc_play(rec, _npc_idle(rec))
		"board":
			# ShowBoard: the community board's page (in parts), or hide it.
			if _plates != null:
				if not bool(d["show"]):
					_plates.board.open = false
				else:
					_plates.board.part(str(d["id"]), str(d["html"]), _plates.size)
		"html":
			# The Drop button's info page: answered unseen (droplist_wnd.page).
			if _plates != null and _plates.rw_window("droplist") != null and _plates.rw_window("droplist").page(str(d["html"])):
				return
			# NpcHtmlMessage / ExNpcQuestHtmlMessage: the NPC dialogue window.
			dialog = {"object_id": oid}
			if _plates != null:
				_plates.npc_html.load_html(str(d["html"]), oid)
				_html_stop_typing()
		"revive":
			if oid == _my_id:
				if player != null:
					player.revive()
			else:
				var rec: Dictionary = _net_objects.get(oid, {})
				if not rec.is_empty():
					_npc_play(rec, "wait")


const HitFx := preload("res://fx/hit_fx.gd")
const AudioScript := preload("res://audio.gd")
var _audio: Node = null
const SkillFxScript := preload("res://fx/skill_fx.gd")
const ShortcutWndScript := preload("res://ui/shortcut_wnd.gd")
const CastAnimScript := preload("res://fx/cast_anim.gd")
const Effect := preload("res://fx/effect.gd")
const EnchantGlow := preload("res://fx/enchant_glow.gd")
const MountRig := preload("res://fx/mount.gd")
var _skill_fx: Node = null


## Damage numbers and the client's hit effect (fx/hit_fx.gd) on each target
## of one Attack packet: at the chest, the cone opening away from the
## attacker. A miss only says so.
func _land_hits(attacker: int, hits: Array) -> void:
	var from := _head_of(attacker)
	for h in hits:
		var tid := int(h["target"])
		var head := _head_of(tid)
		if head == Vector3.INF:
			continue
		var flags := int(h["flags"])
		var crit := (flags & 0x20) != 0
		if flags & 0x80:
			_float(head, "Miss", Color(0.8, 0.8, 0.8))
			# a monster's swing is heard whether it lands or not (the engine's GetAttackItemSound)
			if _audio != null and attacker != _my_id:
				_audio.play_npc(int(_net_objects.get(attacker, {}).get("id", 0)), "attack", head)
			continue
		var c := Color(1.0, 0.35, 0.3) if tid == _my_id else Color(1.0, 0.95, 0.85)
		if crit:
			c = Color(1.0, 0.8, 0.2)
		_hit_number(head, int(h["damage"]), c, crit)
		_hit_sounds(attacker, tid, head, flags)
		var feet := head - Vector3(0.0, _height_of(tid), 0.0)
		var chest := feet.lerp(head, 0.6)
		# The client's hit spray comes out of the struck side, towards
		# whoever struck.
		var back := from - chest if from != Vector3.INF else Vector3.BACK
		HitFx.spawn(self, chest, back, crit)


## The client's hit: the attacker's weapon (the player's Weapongrp
## item_sound, an NPC's attack_sound1), the struck body (defense_sound1 for
## an NPC) and now and then a cry (damage_sound, or the race's Dmg voice).
##
## What was struck is heard as one of: the shield that caught it (0x40), a
## critical (0x20), a soulshot (0x10), else the body - the engine's own choice
## (Engine.dll Action_Attack, ALAudio.int [EtcSound]).
func _hit_sounds(attacker: int, tid: int, at: Vector3, flags := 0) -> void:
	if _audio == null:
		return
	if attacker == _my_id:
		_audio.play_weapon("weapon_hit", _my_weapon_id(), at)
	else:
		_audio.play_npc(int(_net_objects.get(attacker, {}).get("id", 0)), "attack", at)
	var npc_id := 0 if tid == _my_id else int(_net_objects.get(tid, {}).get("id", 0))
	if flags & 0x40 and _audio.play_shield(_shield_of(tid), at):
		pass
	elif flags & 0x20:
		_audio.play("SkillSound.Critical_Hit_02", at, 1.0, 880.0)
	elif flags & 0x10:
		_audio.play("SkillSound.soul_shot_shot", at, 1.0, 880.0)
	elif _body_of(tid) != "":
		# a player: the body armour's sound, else the bare skin's
		_audio.play_armor(_doll_slot(tid, Chars.SLOT_CHEST), _body_of(tid).to_lower(), at)
	elif tid != _my_id:
		_audio.play_npc(npc_id, "defense", at)
	if tid == _my_id:
		_audio.play_player("damage_voice", at, 0.35, _my_combat_voice())
	else:
		_audio.play_npc(npc_id, "damage", at, 0.5)


## The sounds in a cast's clips (fx/cast_anim.gd on_clip): yells, weapon swings, the clip's own
## sounds - as the desktop's AnimNotify marks (Force Blaster's yell...). Clip names end in
## _<family>_<body>.
func _clip_marks(owner: Node, clip: String, secs: float) -> void:
	if _audio == null or not (owner is Node3D):
		return
	var marks: Array = _audio.clip_marks(clip)
	if marks.is_empty():
		return
	var parts := clip.to_lower().split("_")
	var body := parts[parts.size() - 1]
	var family := parts[1] if parts.size() >= 3 else ""
	for n in marks:
		var wait := float(n[0]) * secs
		var note: Array = n
		get_tree().create_timer(maxf(wait, 0.0)).timeout.connect(func() -> void:
			if _audio == null or not is_instance_valid(owner):
				return
			var at := (owner as Node3D).global_position
			if int(note[1]) == -1:
				_audio.play_yell(body, family, at, float(note[2]))
			elif int(note[1]) == -2:
				_audio.play_weapon("weapon_swing", _my_weapon_id() if owner == player else 0, at)
			else:
				_audio.play(_audio.note_key(int(note[1])), at, float(note[2]), 1500.0))


## FlyToLocation (rush, jump, knock-back): carried there in a moment instead of appearing
## there (the browser client's leap; kind 2 = at once).
func _fly_to(oid: int, d: Dictionary) -> void:
	var to := _l2_to_world(d["to"])
	var kind := int(d["kind"])
	if oid == _my_id:
		if player == null:
			return
		var l := Vector2(to.x - player.global_position.x, to.z - player.global_position.z).length()
		if l > 3000.0:
			return
		_server_pos = d["to"]
		_net_goal_sent = Vector3.INF
		if kind == 2 or l < 1.0:
			player.stop()
			player.place(to)
			return
		var secs := _leap_time(kind, l)
		player.leap(to, secs)
		# the server must not take the spot we left for where we are
		get_tree().create_timer(secs + 0.05).timeout.connect(func() -> void:
			if player != null:
				get_node("/root/Net").send_position(_world_to_l2(player.global_position), _l2_heading(player.rotation.y)))
		return
	var rec: Dictionary = _net_objects.get(oid, {})
	if rec.is_empty():
		return
	var pos: Vector3 = rec["pos"]
	var l2 := Vector2(to.x - pos.x, to.z - pos.z).length()
	if l2 > 3000.0 or kind == 2 or l2 < 1.0:
		rec["pos"] = Vector3(to.x, pos.y if rec["grounded"] and not rec.get("flying", false) else to.y, to.z)
		_net_place(rec)
		return
	var t := _leap_time(kind, l2)
	rec["dest"] = to
	rec["speed"] = l2 / t
	rec["leap_until"] = Time.get_ticks_msec() + int(t * 1000.0) + 300
	_net_moving[oid] = true
	get_tree().create_timer(t + 0.05).timeout.connect(func() -> void:
		var r: Dictionary = _net_objects.get(oid, {})
		if not r.is_empty():
			r["speed"] = r.get("run_speed", 120.0) if r.get("running", true) else r.get("walk_speed", 80.0))


static func _leap_time(kind: int, l: float) -> float:
	if kind == 3:
		return clampf(l / 1400.0, 0.18, 0.6)
	if kind == 1:
		return clampf(l / 900.0, 0.2, 0.7)
	return clampf(l / 600.0, 0.4, 0.9)


## An item a player wears in a paperdoll slot (0 = none, or not a player).
func _doll_slot(oid: int, slot: int) -> int:
	var doll: Array = []
	if oid == _my_id:
		doll = _dressed if not _dressed.is_empty() else me.get("paperdoll", [])
	else:
		var app: Dictionary = (_net_objects.get(oid, {}) as Dictionary).get("appearance", {})
		doll = app.get("paperdoll", [])
	return int(doll[slot]) if slot < doll.size() else 0


## The item in a player's shield hand (0 = none, or not a player).
func _shield_of(oid: int) -> int:
	var doll: Array = []
	if oid == _my_id:
		doll = _dressed if not _dressed.is_empty() else me.get("paperdoll", [])
	else:
		var app: Dictionary = (_net_objects.get(oid, {}) as Dictionary).get("appearance", {})
		doll = app.get("paperdoll", [])
	return int(doll[Chars.SLOT_LHAND]) if Chars.SLOT_LHAND < doll.size() else 0


func _height_of(oid: int) -> float:
	if oid == _my_id:
		return 48.0
	return float(_net_objects.get(oid, {}).get("head", 48.0))


## Seconds per attack for an attacker, from its attack speed.
## Soulshots and spiritshots (converter/shots_export.py ui/shots.json, from
## the client's soulshot.int): charging one (its MagicSkillUse) flashes the
## grade's OnSticks / SpiritOnSticks effect on the weapon - the hands the
## weapon type names (1 long, -1 short: smaller), none bare-handed - its
## sounds come with the skill's own SkillSoundgrp row; a charged blow
## (Attack hit flag 0x10, the grade in the low bits) lights the grade's Atk
## effect on the target, AtkCr on a critical (0x20).
const GRADE_NAMES := ["None", "D", "C", "B", "A", "S", "S", "S"]
var _shots := {}


func _shots_data() -> Dictionary:
	if _shots.is_empty():
		var path := "res://ui/shots.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		_shots = v if v is Dictionary else {"_": 1}
	return _shots


## "ss", "sps", "beast", "fish" for a shot item, "" otherwise.
func _shot_kind(item_id: int) -> String:
	return str((_shots_data().get("items", {}) as Dictionary).get(str(item_id), ""))


func _shot_charge(oid: int, skill: int) -> void:
	var rec = (_shots_data().get("skills", {}) as Dictionary).get(str(skill))
	if not rec is Array or not str(rec[0]) in ["ss", "sps"]:
		return
	var who := _fx_who(oid)
	if who.is_empty():
		return
	var family: String = player.family if oid == _my_id and player != null 		else str(_net_objects.get(oid, {}).get("family", ""))
	# Fists count among the bare hands ("hand", no glow): with fists in them, both hands
	# glow (the browser client's dualfist).
	if family == "hand":
		var orh = (_net_objects.get(oid, {}) as Dictionary).get("rhand", {})
		var armed := _my_weapon_id() > 0 if oid == _my_id else (orh is Dictionary and not (orh as Dictionary).is_empty())
		if armed:
			family = "dualfist"
	var hands: Array = (_shots_data().get("hands", {}) as Dictionary).get(family.replace("_", ""), [0, 1])
	var grade: Dictionary = (_shots_data().get("grades", {}) as Dictionary).get(str(rec[1]), {})
	var fx := str(grade.get("OnSticks" if str(rec[0]) == "ss" else "SpiritOnSticks", ""))
	if fx == "":
		return
	var files := ["res://tiles/fx/effects/%s.json" % fx]
	await get_node("/root/Content").ensure_files(files)
	for side in 2:
		var how := int(hands[side]) if side < hands.size() else 0
		if how == 0:
			continue
		_fx_on_hand(who["node"], fx, side == 0, 1.0 if how > 0 else 0.6)


## An effect on a character's weapon (a shot's charge): at the weapon
## socket (Weapon_R_Bone / Weapon_L_Bone, its grip) with the effect's
## forward along the blade towards the tip, so it runs from the base of the
## weapon to its edge and moves with every swing; the hand bone when the
## hand holds nothing.
func _fx_on_hand(node, fx_name: String, left: bool, scale: float) -> void:
	if node == null or not is_instance_valid(node):
		return
	var n3: Node3D = node
	var fx = Effect.play(self, fx_name, n3.global_position, Basis(Vector3.UP, n3.global_rotation.y), n3, scale,
		false, true)
	if fx == null:
		return
	var socket := _weapon_socket(n3, left)
	if socket != null:
		fx.orient_node = socket
		fx.orient_fix = _blade_basis(socket)
		return
	var skel := SkillFxScript._skeleton(n3)
	if skel != null:
		var b := SkillFxScript._find_bone(skel, "Bip01 L Hand" if left else "Bip01 R Hand")
		if b >= 0:
			fx.bone_skel = skel
			fx.bone = b


## The weapon enchant glow (fx/enchant_glow.gd) on a dressed character's
## weapons: the right hand's item (or the two-hander) in both sockets - a
## bow hangs on the left, and a dual's left piece is the same item.
func _enchant_glow(body: Node, enchant: int, doll: Array) -> void:
	if body == null or not is_instance_valid(body):
		return
	var item := int(doll[Chars.SLOT_RHAND]) if Chars.SLOT_RHAND < doll.size() else 0
	if item <= 0 and Chars.SLOT_LRHAND < doll.size():
		item = int(doll[Chars.SLOT_LRHAND])
	for left in [false, true]:
		var socket := _weapon_socket(body, left)
		if socket == null:
			continue
		# Measured (and kept) before the glow adds its own mesh under the socket.
		var blade := _blade_basis(socket)
		EnchantGlow.apply(socket, blade, item, enchant, left)


## The bone attachment a character's right (or left) weapon hangs from.
func _weapon_socket(n: Node, left: bool) -> Node3D:
	var want := "weapon_l" if left else "weapon_r"
	for c in n.find_children("*", "BoneAttachment3D", true, false):
		var att: BoneAttachment3D = c
		if att.bone_name.to_lower().begins_with(want) and att.get_child_count() > 0:
			return att
	return null


## A basis (in the socket's frame) whose x runs along the weapon's longest
## side, from the grip towards the far end: the weapon meshes' bounds in
## the socket's space - the end farther from the grip is the tip. Kept on
## the socket (meta) once measured.
func _blade_basis(socket: Node3D) -> Basis:
	if socket.has_meta("blade"):
		return socket.get_meta("blade")
	var inv := socket.global_transform.affine_inverse()
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for c in socket.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = c
		var box := mi.get_aabb()
		for k in 8:
			var p: Vector3 = inv * (mi.global_transform * box.get_endpoint(k))
			lo = lo.min(p)
			hi = hi.max(p)
	var b := Basis.IDENTITY
	if lo != Vector3.INF:
		var size := hi - lo
		var axis := 0
		if size.y > size[axis]:
			axis = 1
		if size.z > size[axis]:
			axis = 2
		var dir := Vector3.ZERO
		dir[axis] = 1.0 if absf(hi[axis]) >= absf(lo[axis]) else -1.0
		# x = the blade; y, z any perpendicular pair.
		var side := Vector3.UP if absf(dir.y) < 0.9 else Vector3.RIGHT
		var z := dir.cross(side).normalized()
		b = Basis(dir, z.cross(dir).normalized(), z)
	socket.set_meta("blade", b)
	return b


func _shot_hit(target_id: int, flags: int, delay: float) -> void:
	if flags & 0x10 == 0 or flags & 0x80 != 0:
		return
	var grade: Dictionary = (_shots_data().get("grades", {}) as Dictionary).get(GRADE_NAMES[flags & 0x07], {})
	var fx := str(grade.get("AtkCr" if flags & 0x20 != 0 else "Atk", ""))
	if fx == "":
		return
	await get_node("/root/Content").ensure_files(["res://tiles/fx/effects/%s.json" % fx])
	await get_tree().create_timer(maxf(delay, 0.0)).timeout
	var who := _fx_who(target_id)
	if who.is_empty() or not is_instance_valid(who["node"]):
		return
	var n3: Node3D = who["node"]
	Effect.play(self, fx, n3.global_position + Vector3.UP * float(who["height"]),
		Basis(Vector3.UP, n3.global_rotation.y), n3)


## A bow's arrow (NArrow: Speed 1500, AccSpeed 3000, the arrow item's own
## mesh): off the string a quarter into the attack cycle, into the target
## at its middle, when the server lands the blow. The model is the equipped
## arrows' (left hand; drop_export arrows.json, grade by grade), wooden
## ones when unknown.
const ARROW_FALLBACK := 17
const ARROW_STICK_S := 3.0         # how long a hit arrow stays in its target
## The arrow models point along their own x: turned to fly nose first.
const ARROW_TURN := Basis(Vector3.UP, PI * 0.5)
var _arrows := {}


func _bow_shot(oid: int, target_id: int, cycle: float, force := false) -> void:
	var family := ""
	var doll: Array = []
	if oid == _my_id:
		family = player.family if player != null else ""
		doll = me.get("paperdoll", [])
	else:
		var rec: Dictionary = _net_objects.get(oid, {})
		family = str(rec.get("family", ""))
		doll = (rec.get("appearance", {}) as Dictionary).get("paperdoll", [])
	if family != "bow" and not force:
		return
	var from := _fx_who(oid)
	var to := _fx_who(target_id)
	if from.is_empty() or to.is_empty():
		return
	if _arrows.is_empty():
		var path := DROPS_DIR + "arrows.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		_arrows = v if v is Dictionary else {"_": ""}
	var item := int(doll[8]) if doll.size() > 8 else 0
	var file := str(_arrows.get(str(item), _arrows.get(str(ARROW_FALLBACK), "")))
	if file == "":
		return
	_fly_arrow(DROPS_DIR + file, from.get("node"), float(from["height"]), to.get("node"),
		float(to["height"]), cycle)


func _fly_arrow(glb: String, fn, from_h: float, tn, to_h: float, cycle: float) -> void:
	if not ResourceLoader.exists(glb):
		if not await get_node("/root/Content").ensure_files([glb]):
			return
	await get_tree().create_timer(cycle * 0.25).timeout
	if fn == null or tn == null or not is_instance_valid(fn) or not is_instance_valid(tn):
		return
	var scene = load(glb)
	if scene == null:
		return
	var arrow: Node3D = scene.instantiate()
	add_child(arrow)
	var f3: Node3D = fn
	var pos := f3.global_position + Vector3.UP * from_h * 1.2 - f3.global_transform.basis.z * 12.0
	var flight := maxf(cycle * 0.25, 0.08)
	var t := 0.0
	while t < flight and is_instance_valid(tn):
		var dest: Vector3 = (tn as Node3D).global_position + Vector3.UP * to_h
		var k := clampf(get_process_delta_time() / maxf(flight - t, 0.001), 0.0, 1.0)
		var next := pos.lerp(dest, k)
		if (dest - pos).length() > 0.5:
			arrow.global_transform = Transform3D(Basis.looking_at(dest - pos) * ARROW_TURN, next)
		pos = next
		await get_tree().process_frame
		t += get_process_delta_time()
	# It sticks in the target, a little way in, and rides it for a while
	# (the desktop leaves arrows in whoever they hit).
	if is_instance_valid(tn) and is_instance_valid(arrow):
		# The flight direction: the looking-at basis's -Z, before the turn.
		var ahead := (arrow.global_transform.basis * ARROW_TURN.inverse()) * Vector3.FORWARD
		arrow.global_position += ahead.normalized() * 6.0
		arrow.reparent(tn, true)
		get_tree().create_timer(ARROW_STICK_S).timeout.connect(func() -> void:
			if is_instance_valid(arrow):
				arrow.queue_free())
	elif is_instance_valid(arrow):
		arrow.queue_free()


func _arrow_test() -> void:
	await get_tree().create_timer(2.0).timeout
	if player == null:
		return
	# A stand-in archer 250 in front of us shooting at us.
	var shooter := Node3D.new()
	add_child(shooter)
	shooter.global_position = player.global_position + player.global_transform.basis.x * 250.0
	shooter.look_at(player.global_position, Vector3.UP)
	if _arrows.is_empty():
		var path := DROPS_DIR + "arrows.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		_arrows = v if v is Dictionary else {"_": ""}
	var glb := DROPS_DIR + str(_arrows.get(str(ARROW_FALLBACK), ""))
	print("[test] arrows from 250 away: %s" % glb)
	for k in 6:
		_fly_arrow(glb, shooter, 25.0, player, player_head * 0.5, 1.6)
		await get_tree().create_timer(0.5).timeout


func _attack_cycle(oid: int) -> float:
	var spd := 300.0
	if oid == _my_id:
		spd = float(me.get("patk_spd", 300))
	else:
		spd = float(_net_objects.get(oid, {}).get("patk_spd", 300))
	return clampf(500.0 / maxf(spd, 1.0), 0.25, 3.0)


func _npc_idle(rec: Dictionary) -> String:
	return "atkwait" if rec.get("combat", false) else "wait"


## One swing over the attack cycle, then back to the idle it had;
## _net_tick ends it.
func _npc_swing(rec: Dictionary, seconds: float) -> void:
	if rec.get("anim", "") == "death":
		return
	rec["swing_len"] = seconds
	_npc_play(rec, "atk")
	rec["swing_until"] = Time.get_ticks_msec() + int(seconds * 1000.0)
	_net_swinging[rec["object_id"]] = true


var _net_swinging := {}
var _bypass_t := 0.0
var _bypass_step := 0
var _bypass_self := false


## --test-bypass="move_to x y z" (a GM command, GM character): sent five seconds
## in, then the object count is logged before and after, for teleports.
func _bypass_test() -> void:
	if not _args.has("test-bypass") or not _net_ready or _bypass_step >= 3:
		return
	_bypass_t += get_process_delta_time()
	if _bypass_step == 0 and _bypass_t > 4.0 and not _bypass_self:
		# Ourselves as the target first: GM commands like set_level,
		# setclass, give_all_skills act on the target.
		_bypass_self = true
		get_node("/root/Net").send_action(_my_id, _world_to_l2(player.global_position))
	if _bypass_step == 0 and _bypass_t > 5.0:
		print("[test] %d objects before; bypass %s" % [_net_objects.size(), _args["test-bypass"]])
		get_node("/root/Net").send_admin(str(_args["test-bypass"]))
		_bypass_step = 1
	elif _bypass_step == 1 and _bypass_t > 12.0:
		print("[test] %d objects 7 s after, player at L2 %d, %d" % [_net_objects.size(),
			roundi(player.global_position.x), roundi(player.global_position.z)])
		_bypass_step = 3


var _auto_t := 0.0
var _auto_step := 0


## --auto-attack / --auto-talk: a scripted fight (or chat) for desktop checks. Four seconds after
## entering, tap (Action) the nearest attackable NPC twice, a second apart;
## after that it only logs what happens.
func _auto_attack_test() -> void:
	var talk := _args.has("auto-talk")
	if not (_args.has("auto-attack") or talk) or not _net_ready or _auto_step >= 2:
		return
	_auto_t += get_process_delta_time()
	if _auto_t < 4.0 + _auto_step * 1.0:
		return
	var best := {}
	var best_d := INF
	for rec in _net_objects.values():
		if rec.get("attackable", false) == talk or rec.get("anim", "") == "death":
			continue
		var dd: float = rec["pos"].distance_to(player.global_position)
		if dd < best_d:
			best_d = dd
			best = rec
	if best.is_empty():
		return
	if _auto_step == 0:
		print("[auto] attacking %s (%d) %.0f away" % [best["name"], best["object_id"], best_d])
		_set_target(best)
	get_node("/root/Net").send_action(int(best["object_id"]), _world_to_l2(player.global_position))
	_auto_step += 1


func _tick_swings() -> void:
	var now := Time.get_ticks_msec()
	for oid in _net_swinging.keys():
		var rec: Dictionary = _net_objects.get(oid, {})
		if rec.is_empty():
			_net_swinging.erase(oid)
		elif now >= int(rec.get("swing_until", 0)):
			_net_swinging.erase(oid)
			if rec.get("anim", "") == "atk" and not _net_moving.has(oid):
				_npc_play(rec, _npc_idle(rec))


## A tap on the online HUD (dialogue, death prompt). True when it took it.
func _hud_tap(screen: Vector2) -> bool:
	# After a disconnect (_online off) only the disconnect dialog's own
	# buttons still answer: without this its Yes / No were dead.
	if _plates == null or (not _online and not _lost):
		return false
	var hits: Array = _plates.hits
	for i in range(hits.size() - 1, -1, -1):
		var r: Rect2 = hits[i][0]
		if not r.has_point(screen):
			continue
		var act: Dictionary = hits[i][1]
		var net: Node = get_node("/root/Net")
		if _lost and str(act.get("kind", "")) != "cf":
			continue
		if str(act.get("kind", "")) == "vitality":
			# The vitality icon: its level and bonus for a few seconds.
			_plates.vitality_tip_ms = Time.get_ticks_msec()
			UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "cw":
			var tid := int(target.get("object_id", 0)) if not target.is_empty() else 0
			var res: Dictionary = _plates.clan.act(act, net, tid)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if res.has("keyboard"):
				_clan_type(bool(res["keyboard"]))
			if res.has("pick"):
				_pick_image(str(res["pick"]))
			return true
		if str(act.get("kind", "")) == "rw":
			_rw_tap(act)
			return true
		if str(act.get("kind", "")) == "radar":
			UIKit.play("InterfaceSound/click_01", -8.0)
			if str(act["id"]) == "map":
				_map_toggle()
			else:
				_plates.radar.act(str(act["id"]))
				var rcfg := ConfigFile.new()
				rcfg.load(SETTINGS_PATH)
				rcfg.set_value("ui", "radar_far", _plates.radar.far)
				rcfg.save(SETTINGS_PATH)
			return true
		if str(act.get("kind", "")) == "cf":
			if str(act.get("id", "")) == "swallow":
				return true
			var q: Dictionary = _plates.confirm.answer(str(act["id"]) == "yes")
			UIKit.play("InterfaceSound/click_01", -8.0)
			_confirm_answer(q)
			return true
		if str(act.get("kind", "")) == "tr":
			var tres: Dictionary = _plates.trade.act(act, net)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if tres.has("send"):
				net.send_trade_add(int(tres["send"][0]), int(tres["send"][1]))
			if tres.has("amount"):
				var am: Dictionary = tres["amount"]
				_plates.amount.open(str(am["title"]), int(am["most"]), {"trade": int(am["oid"])}, int(am["first"]), "Exchange")
			return true
		if str(act.get("kind", "")) == "duel":
			if player != null:
				net.send_action(int(act["oid"]), _world_to_l2(player.global_position))
			return true
		if str(act.get("kind", "")) == "ms" or str(act.get("kind", "")) == "sh":
			var shopish = _plates.multisell if str(act["kind"]) == "ms" else _plates.shop
			var sres: Dictionary = shopish.act(act, net)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if sres.has("find"):
				# The multisell's Find button: the board's Drop Search with the craft item's name.
				var fbh = _plates.rw_window("board_hub")
				if fbh != null and str(sres["find"]) != "":
					fbh.find_drop(str(sres["find"]))
					_plates.raise("rw:board_hub")
			if sres.has("amount"):
				var dlg = _plates.amount
				if str(act["kind"]) == "ms":
					dlg.open("Quantity", int(sres["amount"]), {"multisell": true}, _plates.multisell.amount, "Store")
				else:
					var am: Dictionary = sres["amount"]
					dlg.open(str(am["title"]), int(am["most"]), {"shop": am["shop"]}, int(am["first"]), "Store")
			return true
		if str(act.get("kind", "")) == "pet":
			var pres3: Dictionary = _plates.pet.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if pres3.has("target") and player != null:
				net.send_action(int(pres3["target"]), _world_to_l2(player.global_position))
			if pres3.has("action"):
				_do_action(int(pres3["action"]))
			if pres3.has("use"):
				net.send_pet_use_item(int(pres3["use"]))
			if pres3.has("take"):
				var tk: Array = pres3["take"]
				if int(tk[1]) > 1:
					_plates.amount.open("How much %s(s) do you wish to move?" % _plates.inv_wnd.item_info(
						int(_plates.pet.items[_plates.pet.sel]["item_id"]))[0], int(tk[1]), {"pet_take": int(tk[0])}, int(tk[1]), "Pet")
				else:
					net.send_pet_take(int(tk[0]), 1)
			return true
		if str(act.get("kind", "")) == "se":
			if str(act.get("id", "")) == "swallow":
				return true
			var sres: Dictionary = _plates.enchant_skill.act(act)
			UIKit.play("InterfaceSound/click_01", -8.0)
			if not _plates.enchant_skill.open:
				_plates.skill_wnd.enchanting = false
				net.send_skill_list()
			if sres.has("confirm"):
				_plates.confirm.push(str(sres["confirm"]), -1, "ench_skill", {})
			return true
		if str(act.get("kind", "")) == "hn" or str(act.get("kind", "")) == "hn_view":
			if str(act.get("id", "")) in ["swallow", ""]:
				return true
			_plates.henna.act(act)
			UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "mc":
			if str(act.get("id", "")) == "swallow":
				return true
			_macro_setup()
			var mres: Dictionary = _plates.macro.act(act)
			UIKit.play("InterfaceSound/click_01", -8.0)
			if mres.has("keyboard"):
				_text_field("macro", bool(mres["keyboard"]))
			if mres.has("run"):
				_macro_start(int(mres["run"]))
			if mres.has("confirm"):
				_plates.confirm.push(str(mres["confirm"]), -1, "macro_del", {"id": int(mres["id"])})
			return true
		if str(act.get("kind", "")) == "zone":
			_plates.zone_ind.act(act)
			return true
		if str(act.get("kind", "")) == "qlist":
			if str(act.get("id", "")) != "swallow":
				var qres: Dictionary = _plates.qlist.act(act)
				UIKit.play("InterfaceSound/click_01", -8.0)
				if qres.has("target") or qres.has("map"):
					var qr: Dictionary = qres.get("target", qres.get("map", {}))
					if Vector3(qr["loc"]) != Vector3.INF:
						_plates.quest.target = {"name": str(qr["npc"]), "loc": Vector3(qr["loc"])}
						_plates.quest.external = true
				if qres.has("map"):
					var mw = _plates.map_wnd
					if not mw.open:
						_map_toggle()
					mw.follow = false
					mw.focus = Vector3(qres["map"]["loc"])
				if qres.has("info"):
					_plates.qinfo.show_quest(int(qres["info"]))
			return true
		if str(act.get("kind", "")) == "qlist_view":
			return true
		if str(act.get("kind", "")) == "qinfo":
			if str(act.get("id", "")) != "swallow":
				var ires: Dictionary = _plates.qinfo.act(act)
				UIKit.play("InterfaceSound/click_01", -8.0)
				if ires.has("map"):
					_plates.quest.target = {"name": str(ires["map"]["npc"]), "loc": Vector3(ires["map"]["loc"])}
					_plates.quest.external = true
					var imw = _plates.map_wnd
					if not imw.open:
						_map_toggle()
					imw.follow = false
					imw.focus = Vector3(ires["map"]["loc"])
			return true
		if str(act.get("kind", "")) == "qinfo_view":
			return true
		if str(act.get("kind", "")) == "opt":
			if str(act.get("id", "")) != "swallow":
				var ores: Dictionary = _plates.options.act(act, _plates.size, screen)
				UIKit.play("InterfaceSound/click_01", -8.0)
				if ores.has("set"):
					_option_set(str(ores["set"]), ores["value"])
			return true
		if str(act.get("kind", "")) == "map":
			if str(act.get("id", "")) == "retry":
				_plates.map_wnd.open = false
				_map_toggle()
			elif str(act.get("id", "")) != "swallow":
				_plates.map_wnd.act(act)
				UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "map_view":
			return true
		if str(act.get("kind", "")) == "smenu":
			var sid := str(act.get("id", ""))
			if sid == "swallow":
				return true
			_plates.sysmenu.tapped(sid)
			UIKit.play("InterfaceSound/click_01", -8.0)
			_system_menu(sid)
			return true
		if str(act.get("kind", "")) == "sysmenu":
			_plates.system_menu = false
			UIKit.play("InterfaceSound/click_01", -8.0)
			if str(act["which"]) == "macro":
				_macro_setup()
				_plates.macro.open = not _plates.macro.open
				if not _plates.macro.open:
					_plates.macro.close_editor()
			elif str(act["which"]) == "mail":
				_mail_setup()
				_plates.mail.show_box()
			else:
				_plates.friend.net = net
				_plates.friend.sys_text = _plates.chat.sys_text
				_plates.friend.show_window()
			return true
		if str(act.get("kind", "")) == "fr":
			var fres: Dictionary = _plates.friend.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if fres.has("keyboard"):
				_text_field("friend", bool(fres["keyboard"]))
			if fres.has("confirm"):
				_plates.confirm.on_expire = _confirm_answer
				_plates.confirm.push(str(fres["confirm"][0]), -1.0, str(fres["confirm"][1]), fres["confirm"][2])
			if fres.has("whisper"):
				_chat_edit.text = "\"%s " % str(fres["whisper"])
				_plates.chat.input = _chat_edit.text
				_chat_edit.grab_focus()
				_chat_edit.caret_column = _chat_edit.text.length()
			if fres.has("mail"):
				_mail_setup()
				_plates.mail.start_write(str(fres["mail"]))
			return true
		if str(act.get("kind", "")) == "ml":
			var mres: Dictionary = _plates.mail.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if mres.has("keyboard"):
				_text_field("mail", str(mres["keyboard"]) != "")
			if mres.has("amount"):
				var am: Dictionary = mres["amount"]
				_plates.amount.open(str(am["title"]), int(am["most"]), {"ml": am["ml"]}, int(am["first"]), "Mail")
				_plates.amount.show_all = str(am["ml"]["what"]) != "amount"
			return true
		if str(act.get("kind", "")) == "cr":
			var cres: Dictionary = _plates.craft.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if cres.has("confirm"):
				_plates.confirm.on_expire = _confirm_answer
				_plates.confirm.push(str(cres["confirm"][0]), -1.0, str(cres["confirm"][1]), cres["confirm"][2])
			if cres.has("amount"):
				var am: Dictionary = cres["amount"]
				_plates.amount.open(str(am["title"]), int(am["most"]), {"cr": am["cr"]}, int(am["first"]), "Manufacture")
				_plates.amount.show_all = false
			if cres.has("keyboard"):
				_craft_type(bool(cres["keyboard"]))
			return true
		if str(act.get("kind", "")) == "rf":
			_plates.refine.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "at":
			var ares: Dictionary = _plates.attr.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if ares.has("confirm"):
				_plates.confirm.on_expire = _confirm_answer
				_plates.confirm.push(str(ares["confirm"][0]), -1.0, "attr_remove", ares["confirm"][1])
			return true
		if str(act.get("kind", "")) == "ae":
			_plates.auto_ench.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "en":
			_plates.enchant.act(act)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")) == "ps":
			var pres2: Dictionary = _plates.pstore.act(act, net)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			_pstore_follow(pres2)
			return true
		if str(act.get("kind", "")) == "wh":
			var wres: Dictionary = _plates.warehouse.act(act, net)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if wres.has("amount"):
				var am: Dictionary = wres["amount"]
				_plates.amount.open(str(am["title"]), int(am["most"]), {"wh": am["wh"]}, int(am["first"]),
					_plates.warehouse.title())
			return true
		if str(act.get("kind", "")) == "pt":
			var pres: Dictionary = _plates.party.act(act, net)
			if str(act.get("id", "")) != "swallow":
				UIKit.play("InterfaceSound/click_01", -8.0)
			if pres.has("target") and player != null:
				net.send_action(int(pres["target"]), _world_to_l2(player.global_position))
			return true
		if str(act.get("kind", "")).begins_with("bf_"):
			_plates.buffs.act(act, net, _my_id)
			UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")).begins_with("qw_"):
			_plates.quest.act(act, net)
			UIKit.play("InterfaceSound/click_01", -8.0)
			return true
		if str(act.get("kind", "")).begins_with("tut_"):
			_tut_tap(act, screen)
			return true
		if str(act.get("kind", "")).begins_with("bbs_"):
			_bbs_tap(act, screen)
			return true
		match str(act.get("kind", "")):
			"close", "html_close":
				dialog = {}
				_plates.npc_html.open = false
				_html_stop_typing()
			"html_view", "html_tap":
				# A miss still takes the nearest link / button within a
				# fingertip (about 26 screen px on a phone).
				var ti := int(act.get("tap", -1))
				if ti < 0:
					ti = _plates.npc_html.nearest_tap(_plates.size, screen, 10.0 * _ui_scale())
					if ti < 0:
						return true
				var res: Dictionary = _plates.npc_html.tap(ti)
				UIKit.play("InterfaceSound/click_01", -8.0)
				if res.has("edit"):
					_html_type(str(res["edit"]))
				else:
					_html_send(res)
			"html_ok":
				var hwin = _plates.npc_html
				var pending: Dictionary = hwin.confirm.get("act", {})
				hwin.confirm = {}
				UIKit.play("InterfaceSound/click_01", -8.0)
				_html_send(pending)
			"html_cancel":
				_plates.npc_html.confirm = {}
				UIKit.play("InterfaceSound/click_01", -8.0)
			"bypass":
				net.send_bypass(str(act["cmd"]))
			"link":
				net.send_link(str(act["cmd"]))
			"restart":
				net.send_restart_point(int(act.get("point", 0)))
				UIKit.play("InterfaceSound/click_01", -8.0)
				_plates.restart_down = int(act.get("point", 0))
				get_tree().create_timer(0.3).timeout.connect(func() -> void: _plates.restart_down = -1)
			"menu":
				_menu_button(str(act["which"]))
			"inv_tab":
				_plates.inv_wnd.tab = int(act["tab"])
				_plates.inv_wnd.scroll = 0
				UIKit.play("InterfaceSound/click_01", -8.0)
			"inv_blank":
				_plates.inv_wnd.clear_selection()
			"inv_expand":
				_plates.inv_wnd.toggle_expand()
				UIKit.play("InterfaceSound/click_01", -8.0)
			"inv_item":
				if not _plates.inv_wnd.ask_recipe.is_valid():
					_plates.inv_wnd.ask_recipe = func(oid: int) -> void:
						_plates.confirm.on_expire = _confirm_answer
						_plates.confirm.push(_plates.chat.sys_text({"id": 798, "params": []}), -1.0, "use_recipe", {"oid": oid})
				# The pet window open on Items: the second tap gives it to the pet.
				var poid := int(act["object_id"])
				if _plates.pet.open and _plates.pet.tab == 2 and _plates.pet.is_pet() 						and _plates.inv_wnd.selected == poid and inventory.has(poid) and not inventory[poid].get("equipped", false):
					var pit: Dictionary = inventory[poid]
					var pn := int(pit.get("count", 1))
					if pn > 1:
						_plates.amount.open("How much %s(s) do you wish to move?" % _plates.inv_wnd.item_info(int(pit["item_id"]))[0],
							pn, {"pet_give": poid}, pn, "Pet")
					else:
						net.send_pet_give(poid, 1)
					_plates.inv_wnd.clear_selection()
				else:
					_plates.inv_wnd.tap_item(poid, inventory, net, me)
			"inv_trash":
				_trash_selected()
			"inv_crystal":
				_crystal_button(_plates.inv_wnd.selected)
			"inv_autoench":
				var aew = _plates.auto_ench
				aew.net = get_node("/root/Net")
				aew.inv = inventory
				if aew.open:
					aew.close()
				else:
					aew.open = true
					_plates.raise("auto_ench")
			"amt":
				var dlg = _plates.amount
				dlg.hw.press("amt:" + str(act["which"]))
				match str(act["which"]):
					"type":
						_amount_edit.text = str(dlg.value)
						dlg.typing = true
						_amount_edit.grab_focus()
						_amount_edit.caret_column = _amount_edit.text.length()
					"ok":
						if dlg.payload.has("trade"):
							if dlg.value > 0:
								net.send_trade_add(int(dlg.payload["trade"]), dlg.value)
						elif dlg.payload.has("shop"):
							_plates.shop.amount_ok(dlg.payload["shop"], dlg.value)
						elif dlg.payload.has("pet_take"):
							if dlg.value > 0:
								net.send_pet_take(int(dlg.payload["pet_take"]), dlg.value)
						elif dlg.payload.has("pet_give"):
							if dlg.value > 0:
								net.send_pet_give(int(dlg.payload["pet_give"]), dlg.value)
						elif dlg.payload.has("ml"):
							_plates.mail.amount_ok(dlg.payload["ml"], dlg.value)
						elif dlg.payload.has("cr"):
							_plates.craft.amount_ok(dlg.payload["cr"], dlg.value)
						elif dlg.payload.has("wh"):
							_plates.warehouse.amount_ok(dlg.payload["wh"], dlg.value)
						elif dlg.payload.has("ps"):
							var nxt: Dictionary = _plates.pstore.amount_ok(dlg.payload["ps"], dlg.value, net)
							_amount_edit.release_focus()
							dlg.close()
							_pstore_follow(nxt)
							UIKit.play("InterfaceSound/click_01", -8.0)
							return true
						elif dlg.payload.has("multisell"):
							_plates.multisell.amount = clampi(dlg.value, 1, 10000)
						elif dlg.payload.has("destroy"):
							if dlg.value > 0:
								net.send_destroy_item(int(dlg.payload["destroy"]), dlg.value)
						elif dlg.value > 0 and player != null:
							net.send_drop_item(int(dlg.payload["object_id"]), dlg.value,
							dlg.payload.get("spot", _my_l2_spot()))
						_amount_edit.release_focus()
						dlg.close()
					"cancel":
						_amount_edit.release_focus()
						dlg.close()
					_:
						dlg.press(str(act["which"]))
						# The phone's keyboard may be up on the same box.
						if dlg.typing:
							_amount_edit.text = str(dlg.value) if dlg.value > 0 else ""
							_amount_edit.caret_column = _amount_edit.text.length()
				UIKit.play("InterfaceSound/click_01", -8.0)
			"sc_slot":
				_use_shortcut(int(act["slot"]))
			"st_row":
				# The skill's details: the list stays until the server answers.
				var tw = _plates.train
				var row: Dictionary = tw.rows[int(act["row"])]
				tw.tapped_row(int(act["row"]))
				net.send_acquire_info(int(row["id"]), int(row["level"]), tw.type)
				UIKit.play("InterfaceSound/click_01", -8.0)
			"st_learn":
				var tw = _plates.train
				if tw.learn():
					net.send_acquire(int(tw.info.get("id", 0)), int(tw.info.get("level", 0)), tw.type, tw.unit)
				UIKit.play("InterfaceSound/click_01", -8.0)
			"st_unit":
				_plates.train.step_unit(int(act["d"]))
				UIKit.play("InterfaceSound/click_01", -8.0)
			"st_list":
				_plates.train.back_to_list()
				UIKit.play("InterfaceSound/click_01", -8.0)
			"st_close":
				_plates.train.page = ""
				UIKit.play("InterfaceSound/click_01", -8.0)
			"sk_tab":
				_plates.skill_wnd.set_tab(int(act["tab"]))
				UIKit.play("InterfaceSound/click_01", -8.0)
			"sk_head":
				_plates.skill_wnd.tapped_head(int(act["slot"]))
				UIKit.play("InterfaceSound/click_01", -8.0)
			"sk_enchant":
				var esw = _plates.enchant_skill
				esw.net = net
				esw.str_text = func(id: int) -> String: return str(_plates.chat._data().get("str", {}).get(str(id), ""))
				esw.open = not esw.open
				if esw.open:
					esw.reset()
				_plates.skill_wnd.enchanting = esw.open
				net.send_skill_list()
				UIKit.play("InterfaceSound/click_01", -8.0)
			"sk_item" when _plates.enchant_skill.open:
				# The drawer is open: a tap picks the skill to enchant.
				UIKit.play("InterfaceSound/click_01", -8.0)
				var known: Dictionary = _plates.shortcuts.skills.get(int(act["id"]), {})
				if not bool(known.get("can_enchant", false)):
					_plates.enchant_skill.guide = _plates.enchant_skill._s(2041)
					_plates.chat.add_system({"id": 3070})
				else:
					net.send_ench_skill("info", 0, int(act["id"]), int(known.get("level", act["level"])))
			"sk_item":
				# Active: cast it (RequestMagicSkillUse); passive: its
				# tooltip only. Either way the tooltip shows beside.
				_plates.skill_wnd.tapped(int(act["id"]), int(act["level"]), r)
				UIKit.play("InterfaceSound/click_01", -8.0)
				if not act["passive"] and not act["disabled"]:
					_cast_skill(int(act["id"]))
			"act_item":
				_plates.actions.tapped(int(act["id"]))
				UIKit.play("InterfaceSound/click_01", -8.0)
				_do_action(int(act["id"]))
			"mod":
				_plates.mods.tap(str(act["id"]))
				UIKit.play("InterfaceSound/click_01", -8.0)
				if str(act["id"]) == "fold":
					var mcfg := ConfigFile.new()
					mcfg.load(SETTINGS_PATH)
					mcfg.set_value("ui", "mod_folded", _plates.mods.folded)
					mcfg.save(SETTINGS_PATH)
			"sc_btn":
				_plates.shortcuts.button(str(act["which"]))
				# Rotated or grown: still all on the screen.
				_plates.shortcuts.move_by(_plates.size, Vector2.ZERO)
				UIKit.play("InterfaceSound/click_01", -8.0)
				var cfg := ConfigFile.new()
				cfg.load(SETTINGS_PATH)
				cfg.set_value("ui", "shortcut_rows", _plates.shortcuts.rows)
				cfg.set_value("ui", "shortcut_vertical", _plates.shortcuts.vertical)
				cfg.set_value("ui", "shortcut_locked", _plates.shortcuts.locked)
				cfg.set_value("ui", "shortcut_offset", _plates.shortcuts.offset)
				cfg.save(SETTINGS_PATH)
			"chat_tab":
				var text: String = _plates.chat.pick_tab(int(act["tab"]))
				_chat_edit.text = text
				_plates.chat.input = text
				_plates.chat.scroll[_plates.chat.tab] = 0
				UIKit.play("InterfaceSound/click_01", -8.0)
			"chat_input":
				_chat_focus()
			"chat_send":
				_plates.chat.send_pressed_until = Time.get_ticks_msec() + 150
				UIKit.play("InterfaceSound/click_01", -8.0)
				_chat_submit(_chat_edit.text)
			"chat_body":
				# A player's name: whisper them ("Name ).
				var who: String = _plates.chat.name_at(_plates.size, screen)
				if who != "" and who != _player_name:
					_chat_edit.text = "\"" + who + " "
					_plates.chat.input = _chat_edit.text
					_chat_focus()
			"target_drop":
				# One tap: the info page is asked for, its Show Drop sent, the page never shown.
				var dl = _plates.rw_window("droplist")
				if dl != null and not target.is_empty():
					dl.ask(int(target.get("object_id", 0)))
			"self_target":
				# The status window: select yourself (the server answers
				# MyTargetSelected with our own id).
				if player != null:
					net.send_action(_my_id, _world_to_l2(player.global_position))
		return true
	return false


## Skill effects: which LineageSkillEffect key a skill level shows
## (Skillgrp skill_visual_effect; tiles/fx/visuals.json lists the ones
## that differ from the skill id).
var _fx_tested := false
var _casts := {}                    # caster id -> {key, target, hit_ms} of its cast

## The LineageSkillEffect key (Skillgrp skill_visual_effect) of a skill
## level: the retail table's, via the Skills window's detail files
## (skill_export.py); the id itself when the table has none.
func _skill_visual(skill: int, level: int) -> String:
	var v := str(ShortcutWndScript.skill_detail(skill, level).get("visual", ""))
	return v if v != "" else str(skill)


## A skill's body animation (fx/cast_anim.gd) on the caster - ours or
## another player's (a race body with a weapon family) - by the retail
## Skillgrp animation code, timed to the server's hit time (which carries
## the caster's casting / attack speed).
func _cast_anim(oid: int, target_id: int, skill: int, level: int, hit_ms: int) -> void:
	var code := str(ShortcutWndScript.skill_detail(skill, level).get("anim", ""))
	if code == "":
		return
	var tw := _fx_who(target_id)
	var toward: Vector3 = (tw["node"] as Node3D).global_position 		if not tw.is_empty() and target_id != oid else Vector3.INF
	if oid == _my_id:
		if player != null:
			player.cast(code, hit_ms, toward)
		return
	var rec: Dictionary = _net_objects.get(oid, {})
	var node = rec.get("node")
	if rec.is_empty() or node == null or not rec.has("family"):
		return
	var ap: AnimationPlayer = null
	for pair in _npc_players:
		if pair[0] == node:
			ap = pair[1]
	if ap == null:
		return
	if toward != Vector3.INF:
		var to: Vector3 = toward - (node as Node3D).global_position
		if Vector2(to.x, to.z).length() > 1.0:
			(node as Node3D).rotation.y = atan2(-to.x, -to.z)
	var tok := int(rec.get("cast", 0)) + 1
	rec["cast"] = tok
	rec["anim"] = "cast"
	CastAnimScript.play(self, ap, code, str(rec["family"]), hit_ms,
		func() -> bool: return int(rec.get("cast", 0)) == tok and rec.get("anim", "") == "cast",
		func() -> void:
			if int(rec.get("cast", 0)) == tok and rec.get("anim", "") == "cast":
				_npc_play(rec, "wait"))


var _pending_cools := {}            # skill id -> [end msec, total ms] not yet on the HUD


func _apply_cools() -> void:
	if _plates == null:
		return
	for sid in _pending_cools:
		var c: Array = _pending_cools[sid]
		_plates.shortcuts.cool(int(sid), int(c[0]) - Time.get_ticks_msec(), int(c[1]))
	_pending_cools = {}


## A character for the effects: its node, collision height and radius.
func _fx_who(oid: int) -> Dictionary:
	if oid == _my_id and player != null:
		return {"node": player, "height": player_head * 0.5, "radius": 10.0}
	var rec: Dictionary = _net_objects.get(oid, {})
	if rec.is_empty() or rec.get("node") == null:
		return {}
	var ch := float(rec.get("ch", 0.0))
	return {"node": rec["node"], "height": ch if ch > 0.0 else float(rec.get("head", 50.0)) * 0.5,
		"radius": 10.0}


## Play a key's effects and sounds, downloading what they need first.
func _play_fx(key: String, skill: int, level: int, caster: int, target: int, hit_ms: int) -> void:
	if _skill_fx == null:
		return
	var files: Array = _skill_fx.files_for(key, skill, level)
	if not files.is_empty():
		await get_node("/root/Content").ensure_files(files)
	var c := _fx_who(caster)
	if c.is_empty():
		return
	# Neither is drawn (Options > Display): nothing to see.
	if (_net_objects.get(caster, {}) as Dictionary).get("out", false) and (target == 0 or target == caster
			or (_net_objects.get(target, {}) as Dictionary).get("out", false)):
		return
	var t := _fx_who(target)
	if t.is_empty():
		t = c
	_skill_fx.play(key, skill, level, c, t, hit_ms)


## The caster's own voice for a skill (players only; NPCs have none): the
## cast line as it starts, the magic line as it goes off (the effects'
## launch, LAUNCH_LEAD_MS before the hit).
func _skill_voice(oid: int, skill: int, node: Variant, hit_ms: int) -> void:
	if _audio == null or node == null:
		return
	var body := _body_of(oid).to_lower()
	if body == "":
		return
	var cast_key: String = _audio.skill_voice_key(skill, body, 0)
	var magic_key: String = _audio.skill_voice_key(skill, body, 1)
	var reach := 50.0 * float(_audio.RADIUS_SCALE)
	if cast_key != "" and is_instance_valid(node):
		_audio.play(cast_key, (node as Node3D).global_position, 1.0, reach)
	if magic_key == "":
		return
	var wait := maxi(hit_ms - 400, 0)
	if wait > 0:
		await get_tree().create_timer(wait / 1000.0).timeout
	if is_instance_valid(node):
		_audio.play(magic_key, (node as Node3D).global_position, 1.0, reach)


## A player character's body name (MFighter, FElf, MShaman...), "" for an
## NPC or one not known yet.
func _body_of(oid: int) -> String:
	var app := {}
	if oid == _my_id:
		app = Chars.appearance(me)
	else:
		app = _net_objects.get(oid, {}).get("appearance", {})
	if app.is_empty():
		return ""
	return Chars.body_name(int(app["race"]), bool(app["female"]), int(app["class_id"]))


## The topmost HUD hit of one of `kinds` under `at`, {} if none.
func _hit_at(at: Vector2, kinds: Array) -> Dictionary:
	var hits: Array = _plates.hits
	for i in range(hits.size() - 1, -1, -1):
		if (hits[i][0] as Rect2).has_point(at):
			var act: Dictionary = hits[i][1]
			return act if str(act.get("kind", "")) in kinds else {}
	return {}


## Any HUD hit of one of `kinds` under `at` (not only the topmost: a
## tooltip or window edge over a slot must not swallow a drag), {} if none.
## owner: only that floating window's hits ("" the rest of the HUD; "*" any).
## The kind of the topmost hit rect under a point ("" for none), so a drop
## only counts on a button no other window covers.
func _top_hit_kind(at: Vector2) -> String:
	var hits: Array = _plates.hits
	for i in range(hits.size() - 1, -1, -1):
		if (hits[i][0] as Rect2).has_point(at):
			return str(hits[i][1].get("kind", ""))
	return ""


func _hit_under(at: Vector2, kinds: Array, owner: String = "*") -> Dictionary:
	var hits: Array = _plates.hits
	for i in range(hits.size() - 1, -1, -1):
		if (hits[i][0] as Rect2).has_point(at) and str(hits[i][1].get("kind", "")) in kinds:
			if owner != "*" and _plates.owner_of(i) != owner:
				continue
			return hits[i][1]
	return {}


func _drag_test() -> void:
	await get_tree().create_timer(3.0).timeout
	var from := Vector2.INF
	var to := Vector2.INF
	for h in _plates.hits:
		if str(h[1].get("kind", "")) == "sk_item" and from == Vector2.INF:
			from = (h[0] as Rect2).get_center()
		if str(h[1].get("kind", "")) == "sc_slot" and int(h[1].get("slot", -1)) == 5:
			# The finger goes below the slot so the icon (DRAG_LIFT above it)
			# lands on it.
			to = (h[0] as Rect2).get_center() + DRAG_LIFT * _plates.win.u
	print("[test] drag from %s to %s" % [from, to])
	if from == Vector2.INF or to == Vector2.INF:
		return
	var ev := InputEventScreenTouch.new()
	ev.index = 0
	ev.position = from
	ev.pressed = true
	Input.parse_input_event(ev)
	await get_tree().create_timer(0.6).timeout
	for k in 10:
		var mv := InputEventScreenDrag.new()
		mv.index = 0
		mv.position = from.lerp(to, (k + 1) / 10.0)
		mv.relative = (to - from) / 10.0
		Input.parse_input_event(mv)
		await get_tree().process_frame
	var up := InputEventScreenTouch.new()
	up.index = 0
	up.position = to
	up.pressed = false
	Input.parse_input_event(up)


var _walk_started := false

func _walk_path() -> void:
	if player == null or _walk_started:
		return
	_walk_started = true
	var space := get_world_3d().direct_space_state
	for wp in str(_args["walk-path"]).split(";", false):
		var xy := wp.split(",")
		var dest := _l2_to_world(Vector3(float(xy[0]), float(xy[1]), 0.0))
		dest.y = player.global_position.y
		print("[walk] from L2 %s to %s" % [_world_to_l2(player.global_position).round(), wp])
		player.move_to(dest)
		var t := 0.0
		var last := player.global_position
		var still := 0.0
		while t < 30.0:
			await get_tree().create_timer(0.25).timeout
			t += 0.25
			var here := player.global_position
			var flat := Vector2(here.x - dest.x, here.z - dest.z).length()
			if flat < 20.0:
				print("[walk]   reached %s" % wp)
				break
			still = still + 0.25 if here.distance_to(last) < 1.0 else 0.0
			last = here
			if still >= 1.0:
				var c := here + Vector3.UP * 30.0
				var aim := Vector3(dest.x, c.y, dest.z)
				var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(c, c + (aim - c).normalized() * 80.0))
				var nm := "no wall at chest (a step too high?)"
				if not hit.is_empty():
					var col = hit["collider"]
					var o = col.shape_owner_get_owner(col.shape_find_owner(int(hit["shape"])))
					var kind: String = (o as CollisionShape3D).shape.get_class() if o is CollisionShape3D else "?"
					nm = "%s (%s) at L2 %s n=%s" % [o.name if o != null else "?", kind,
						_world_to_l2(hit["position"]).round(), Vector3(hit["normal"]).snappedf(0.01)]
				var fy: float = player._floor_at(here + (aim - here).normalized() * 12.0, 400.0)
				print("[walk]   BLOCKED at L2 %s, %.0f short: %s | floor ahead %+.0f" % [
					_world_to_l2(here).round(), flat, nm, (fy - here.y) if fy != INF else 99999.0])
				return


func _wall_probe() -> void:
	if player == null:
		return
	var space := get_world_3d().direct_space_state
	var c := player.global_position + Vector3.UP * 30.0
	# --wall-probe-to=x,y (L2): every surface on the way there, in order.
	if _args.has("wall-probe-to"):
		var xy := str(_args["wall-probe-to"]).split(",")
		var dest := _l2_to_world(Vector3(float(xy[0]), float(xy[1]), 0.0))
		dest.y = c.y
		var from := c
		for k in 12:
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from, dest))
			if hit.is_empty():
				break
			var col = hit["collider"]
			var nm := "?"
			if col is CollisionObject3D:
				var o = col.shape_owner_get_owner(col.shape_find_owner(int(hit["shape"])))
				nm = str(o.name) if o != null else "?"
			print("[probe-to] %.0f from us: %s  at L2 %s  normal %s" % [c.distance_to(hit["position"]), nm,
				_world_to_l2(hit["position"]).round(), (hit["normal"] as Vector3).snapped(Vector3(0.01, 0.01, 0.01))])
			from = hit["position"] + (dest - c).normalized() * 2.0
		return
	for k in 16:
		var a := TAU * k / 16.0
		var to := c + Vector3(sin(a), 0, cos(a)) * 600.0
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(c, to))
		if hit.is_empty():
			continue
		var col = hit["collider"]
		var nm := "?"
		if col is CollisionObject3D:
			var owner_id: int = col.shape_find_owner(int(hit["shape"]))
			var o = col.shape_owner_get_owner(owner_id)
			nm = str(o.name) if o != null else "?"
		print("[probe] dir %d dist %.0f %s (%s)" % [k, c.distance_to(hit["position"]), nm, col.name])


## A held finger turns into a drag once it has stayed put long enough.
func _hold_check() -> void:
	if _hold_finger < 0 or Time.get_ticks_msec() - _hold_t < HOLD_MS:
		return
	var p := _drag_payload(_hold_act)
	var finger := _hold_finger
	_hold_finger = -1
	if p.is_empty():
		print("[hold] %s: nothing to drag" % _hold_act.get("kind", ""))
		return
	dragging = p
	drag_pos = _finger.get(finger, _hold_at)
	print("[drag] start %s %s" % [_hold_act.get("kind", ""), p["id"]])
	# That finger now only carries the icon: no tap, scroll or turn.
	if _look_finger == finger:
		_look_finger = -1
		_tap_pos = Vector2.INF
	_resize_finger = finger
	_resizing = "drag_item"
	UIKit.play("InterfaceSound/click_01", -8.0)


func _drag_payload(act: Dictionary) -> Dictionary:
	var sc = _plates.shortcuts
	match str(act.get("kind", "")):
		"inv_item":
			var it: Dictionary = inventory.get(int(act["object_id"]), {})
			if it.is_empty():
				return {}
			return {"type": 1, "id": int(it["object_id"]), "level": 0, "from": -1,
				"tex": InventoryWndScript.icon(int(it["item_id"]))}
		"sc_slot":
			var slot := int(act["slot"])
			var s: Dictionary = sc.shortcuts.get(slot, {})
			if s.is_empty() or sc.locked:
				return {}
			return {"type": int(s["type"]), "id": int(s["id"]), "level": int(s.get("level", 0)),
				"from": slot, "tex": sc.slot_icon(slot, inventory)}
		"sk_item":
			# Only active skills go on the bar (passives do nothing there).
			if sc.locked or act.get("passive", false):
				return {}
			var sid := int(act["id"])
			return {"type": 2, "id": sid, "level": int(act["level"]), "from": -1,
				"tex": sc.icon_tex(str(sc.skill_info(sid, int(act["level"]))[1]))}
		"mc":
			if sc.locked or str(act.get("id", "")) != "cell":
				return {}
			var mac: Dictionary = act["m"]
			return {"type": 4, "id": int(mac["id"]), "level": 0, "from": -1,
				"tex": _plates.macro.icon_tex(int(mac["icon"]) + 1)}
		"act_item":
			if sc.locked:
				return {}
			var id := int(act["id"])
			return {"type": 3, "id": id, "level": 0, "from": -1,
				"tex": sc.icon_tex(str(sc.action_info(id)[1]))}
	return {}


## The dragged icon's centre over the finger (window pixels, times u).
const DRAG_LIFT := Vector2(0, 24)


func _drop(at: Vector2) -> void:
	var p := dragging
	dragging = {}
	if p.is_empty():
		return
	var sc = _plates.shortcuts
	var net: Node = get_node("/root/Net")
	var hit := _hit_under(at, ["sc_slot"])
	print("[drag] drop %s at %s -> %s" % [p["type"], at, hit.get("slot", "none")])
	if not hit.is_empty():
		var slot := int(hit["slot"])
		if slot == int(p["from"]) or sc.locked:
			return
		net.send_shortcut_reg(int(p["type"]), slot, int(p["id"]), int(p["level"]))
		if int(p["from"]) >= 0:
			net.send_shortcut_del(int(p["from"]))
		UIKit.play("InterfaceSound/click_01", -8.0)
	elif int(p["type"]) == 1 and int(p["from"]) < 0 and _plates.inv_wnd.open \
			and _top_hit_kind(at) in ["inv_trash", "inv_crystal"]:
		# An inventory item onto the trash can (destroy / how many / crystallize
		# first, as a tap there) or onto the Crystallize button (into its pot).
		if _top_hit_kind(at) == "inv_trash":
			_trash_item(int(p["id"]))
		else:
			_crystal_button(int(p["id"]))
	elif int(p["from"]) >= 0 and not sc.locked and not sc.rect(_plates.size).has_point(at):
		# Dragged off the bar: that slot is emptied.
		net.send_shortcut_del(int(p["from"]))
	elif int(p["type"]) == 1 and int(p["from"]) < 0 and not sc.rect(_plates.size).has_point(at) 			and not (_plates.inv_wnd.open and _plates.inv_wnd.rect(_plates.size).has_point(at)):
		# Out of the inventory onto the world: drop it (a stack asks how many).
		var it: Dictionary = inventory.get(int(p["id"]), {})
		if it.is_empty() or player == null:
			return
		var count := int(it.get("count", 1))
		var spot := _drop_spot(at)
		if count > 1:
			_plates.amount.open(str(InventoryWndScript.item_info(int(it["item_id"]))[0]), count,
				{"object_id": int(p["id"]), "spot": spot})
		else:
			net.send_drop_item(int(p["id"]), 1, spot)


## An action (Actions window or a shortcut). The server's RequestActionUse
## handles sit / run, stores, mount, socials...; the rest the desktop
## client does itself (ActionWnd research spec): attack = Action on the
## target, next target = the nearest monster, trade / party / recommend /
## duel = their own packets with the target's id or name.
func _do_action(id: int) -> void:
	var net: Node = get_node("/root/Net")
	if id == 18 and player != null and _plates != null and _plates.pet.is_pet():
		# The server ignores action 18: the pet picks up with 0x98.
		var best := -1
		var bd := 1e9
		for gid in _ground:
			var dd: float = (_ground[gid]["pos"] as Vector3).distance_to(player.global_position)
			if dd < bd:
				bd = dd
				best = int(gid)
		if best != -1:
			net.send_pet_pickup(best)
		return
	var tid := int(target.get("object_id", 0)) if not target.is_empty() else 0
	var tname := str(target.get("name", "")) if not target.is_empty() else ""
	var other := tid != 0 and tid != _my_id
	var here := _world_to_l2(player.global_position) if player != null else Vector3.ZERO
	match id:
		2:  # Attack: an Action on the current target attacks it
			if other and _mod_ctrl():
				net.send_attack_request(tid, here, _mod_shift())
			elif other and _peaceful_target():
				# A player who is not fair game: forced (armed), or asked.
				if _force_armed():
					net.send_attack_request(tid, here)
				else:
					_force_ask({"attack": true})
			elif other:
				net.send_action(tid, here, _mod_shift())
		4:  # Next Target: the nearest living monster
			var best := {}
			var best_d := INF
			for rec in _net_objects.values():
				if not rec.get("attackable", false) or rec.get("anim", "") == "death" or is_same(rec, target):
					continue
				var dd: float = rec["pos"].distance_to(player.global_position)
				if dd < best_d:
					best_d = dd
					best = rec
			if not best.is_empty():
				_set_target(best)
				net.send_action(int(best["object_id"]), here)
		3:
			if other:
				net.send_client_action("trade", tid)
		7:
			if other:
				net.send_client_action("invite", 0, tname)
		8:
			net.send_client_action("leave")
		9:
			if other:
				net.send_client_action("oust", 0, tname)
		40:
			if other:
				net.send_client_action("recommend", tid)
		50:
			if other:
				net.send_client_action("leader", 0, tname)
		58, 60:
			if other:
				net.send_client_action("duel" if id == 58 else "party_duel", 0, tname)
		59:
			net.send_client_action("surrender")
		5:  # Pick Up: the nearest item on the ground within reach
			var best := 0
			var best_d := 300.0
			for gid in _ground:
				var dd: float = (_ground[gid]["pos"] as Vector3).distance_to(player.global_position)
				if dd < best_d:
					best_d = dd
					best = gid
			if best != 0:
				net.send_action(best, here)
		11:  # Party Matching
			_rw_show("match")
		56:  # Command Channel: invite the player we have selected, or look at ours
			if other and target.has("appearance"):
				net.send_ex_name(0x06, tname)
			elif _plates != null and _plates.rw_window("channel") != null and _plates.rw_window("channel").on:
				_rw_show("channel")
			elif _plates != null:
				_plates.chat.note("Select a member of the party to invite to a command channel.")
		6:  # Assist: the target of the player (or NPC) we have selected
			var note := ""
			if not other:
				note = "Select the one to assist first."
			else:
				var aim := int((_net_objects.get(tid, {}) as Dictionary).get("aim", 0))
				if aim == 0 or (aim != _my_id and not _net_objects.has(aim)):
					note = "That one has no target in sight."
				else:
					net.send_action(aim, here)
			if note != "" and _plates != null:
				_plates.chat.note(note)
		55, 57, 63, 64:
			pass
		_:
			net.send_action_use(id, _mod_ctrl(), _mod_shift())


## A shortcut slot tapped: the desktop's ExecuteShortcutBySlot - an item
## is used (UseItem), a skill cast (RequestMagicSkillUse), an action done
## (RequestActionUse). Macros and recipes are not run yet.
func _use_shortcut(slot: int) -> void:
	var s: Dictionary = _plates.shortcuts.shortcuts.get(slot, {})
	if s.is_empty():
		return
	var net: Node = get_node("/root/Net")
	_plates.shortcuts.pressed = slot
	_plates.shortcuts.pressed_until = Time.get_ticks_msec() + 150
	if int(s["type"]) == 4:
		_macro_start(int(s["id"]))
		return
	if not _macro_run.acting:
		_macro_run.stop()
	match int(s["type"]):
		1:
			# A soulshot / spiritshot: a tap turns its auto-use on or off (the
			# desktop's right click), it is not used once.
			var it: Dictionary = inventory.get(int(s["id"]), {})
			var iid := int(it.get("item_id", 0))
			if iid != 0 and _shot_kind(iid) != "":
				net.send_auto_shot(iid, not _plates.shortcuts.auto_shots.has(iid))
			else:
				net.send_use_item(int(s["id"]), _mod_ctrl())
		2:
			_cast_skill(int(s["id"]))
		3:
			_do_action(int(s["id"]))


## Items lying on the ground (SpawnItem / DropItem): their ground model
## (converter/drop_export.py, tiles/drops, downloaded on first sight;
## the item's icon until then), gone on GetItem / DeleteObject.
const DROPS_DIR := "res://tiles/drops/"
var _ground := {}                   # object id -> {node, item_id, pos, count}
var _drop_models := {}
var _drop_scales := {}
var _ground_tested := false


func _ground_add(d: Dictionary) -> void:
	var oid := int(d["object_id"])
	_ground_remove(oid)
	var root := Node3D.new()
	root.name = "item_%d" % oid
	add_child(root)
	view.drop_shown(root)
	root.global_position = _l2_to_world(d["pos"])
	root.rotation.y = randf() * TAU
	# What is drawn (icon, then the model) hangs under "fall", which the
	# drop animation moves; the root is the resting spot.
	var fall := Node3D.new()
	fall.name = "fall"
	root.add_child(fall)
	var spr := Sprite3D.new()
	spr.name = "icon"
	spr.texture = InventoryWndScript.icon(int(d["item_id"]))
	spr.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	spr.pixel_size = 0.4
	spr.position.y = 8.0
	fall.add_child(spr)
	_ground[oid] = {"node": root, "item_id": int(d["item_id"]), "pos": root.global_position,
		"count": int(d.get("count", 1))}
	_ground_floor(oid)
	_ground_model(oid)
	if d.has("dropper"):
		_ground_fall(oid, int(d["dropper"]))


## A fresh drop flies from the dropper (a monster's body, our hands) to its
## spot in an arc, bounces once, then shines and makes its sound.
const FALL_S := 0.45
const FALL_ARC := 30.0
const BOUNCE_S := 0.16
const BOUNCE_H := 5.0


func _ground_fall(oid: int, dropper: int) -> void:
	var g: Dictionary = _ground.get(oid, {})
	var root: Node3D = g["node"]
	var fall: Node3D = root.get_node("fall")
	var who := _fx_who(dropper)
	var start := root.global_position + Vector3.UP * 30.0
	if not who.is_empty() and is_instance_valid(who["node"]):
		start = (who["node"] as Node3D).global_position + Vector3.UP * float(who["height"])
	var off := start - root.global_position
	if int(g.get("item_id", 0)) == 57:
		_ground_coins(oid, start)
	var t := 0.0
	while t < FALL_S + BOUNCE_S:
		if not is_instance_valid(fall):
			return
		var up := 0.0
		var along := Vector3.ZERO
		if t < FALL_S:
			var k := t / FALL_S
			along = off * (1.0 - k)
			along.y = off.y * (1.0 - k * k)          # falls faster as it goes
			up = FALL_ARC * 4.0 * k * (1.0 - k) * 0.5
		else:
			var k := (t - FALL_S) / BOUNCE_S
			up = BOUNCE_H * 4.0 * k * (1.0 - k)
		fall.global_position = root.global_position + along + Vector3.UP * up
		await get_tree().process_frame
		t += get_process_delta_time()
	if not is_instance_valid(fall):
		return
	fall.position = Vector3.ZERO
	_ground_shine(oid)
	_ground_sound(oid)


## Adena spills coins as it falls: LineageEffect.Adena, the effect made
## for it (Adena alone has EtcItemgrp drop_anim_type 5) - spinning coin01
## meshes thrown out sideways that drop under gravity - riding the pile.
const COINS_FX := "Adena"
const COINS_S := 1.2


func _ground_coins(oid: int, start: Vector3) -> void:
	var path := "res://tiles/fx/effects/%s.json" % COINS_FX
	if not FileAccess.file_exists(path):
		if not await get_node("/root/Content").ensure_files([path]):
			return
	var g: Dictionary = _ground.get(oid, {})
	if g.is_empty() or not is_instance_valid(g["node"]):
		return
	var fall: Node3D = (g["node"] as Node3D).get_node("fall")
	var fx = Effect.play(self, COINS_FX, fall.global_position, (g["node"] as Node3D).global_basis, fall)
	if fx != null:
		fx.max_time = COINS_S


## The item's own drop sound (its grp's drop_sound, drop_export
## sounds.json; the wav in the fx sound packs) where it lands.
var _drop_sounds := {}


func _ground_sound(oid: int) -> void:
	if _audio == null:
		return
	if _drop_sounds.is_empty():
		var sp := DROPS_DIR + "sounds.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(sp)) if FileAccess.file_exists(sp) else null
		_drop_sounds = v if v is Dictionary else {"_": 0}
	var g: Dictionary = _ground.get(oid, {})
	var names = _drop_sounds.get("names", [])
	var i = _drop_sounds.get("items", {}).get(str(g.get("item_id", 0)))
	if i == null or not names is Array or int(i) >= names.size():
		return
	var key := str(names[int(i)])
	var dot := key.find(".")
	var wav := "res://tiles/fx/sound/%s/%s.wav" % [key.substr(0, dot), key.substr(dot + 1)]
	if not FileAccess.file_exists(wav):
		if not await get_node("/root/Content").ensure_files([wav]):
			return
	g = _ground.get(oid, {})
	if not g.is_empty():
		_audio.play(key, g["pos"])


## A fresh drop (DropItem, not an item already lying there) twinkles for a
## few seconds: LineageEffect.d_twinkle2_star, the stars of the game's own
## sparkles, on the item. It is one burst (no ParticlesPerSecond), so it
## is started again every SHINE_EVERY while the shine lasts.
const SHINE_FX := "d_twinkle2_star"
const SHINE_S := 4.0
const SHINE_EVERY := 0.6


func _ground_shine(oid: int) -> void:
	var path := "res://tiles/fx/effects/%s.json" % SHINE_FX
	if not FileAccess.file_exists(path):
		if not await get_node("/root/Content").ensure_files([path]):
			return
	var t := 0.0
	while t < SHINE_S:
		var g: Dictionary = _ground.get(oid, {})
		if g.is_empty() or not is_instance_valid(g["node"]):
			return
		var node: Node3D = g["node"]
		Effect.play(node, SHINE_FX, node.global_position + Vector3.UP * 4.0, Basis.IDENTITY, node, 2.0)
		await get_tree().create_timer(SHINE_EVERY).timeout
		t += SHINE_EVERY


## Onto our floor: the server's height comes from its geodata, which can
## sit above or below the ground drawn here. Retried while the tile's
## collision is still being built.
func _ground_floor(oid: int) -> void:
	for attempt in 20:
		var g: Dictionary = _ground.get(oid, {})
		if g.is_empty():
			return
		var node: Node3D = g["node"]
		# From above whichever is higher, the server's spot or our feet: a
		# server height under our ground would start the ray underground
		# and leave the item buried.
		var top := node.global_position.y
		if player != null:
			top = maxf(top, player.global_position.y)
		var y := _floor_under(Vector3(node.global_position.x, top + 80.0, node.global_position.z))
		if y != INF:
			node.global_position.y = y
			g["pos"] = node.global_position
			return
		await get_tree().create_timer(0.5).timeout


## A ground model's lowest point on the floor (some drop meshes have their
## origin in the middle).
static func _rest_on_floor(model: Node3D) -> void:
	var low := INF
	for n in model.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = n
		var box := mi.get_aabb()
		# In the parent's space: the model's own scale counts.
		var xf := (model.get_parent() as Node3D).global_transform.affine_inverse() * mi.global_transform
		for k in 8:
			low = minf(low, (xf * box.get_endpoint(k)).y)
	if low != INF:
		model.position.y -= low - model.position.y


func _ground_model(oid: int) -> void:
	if _drop_models.is_empty():
		var path := DROPS_DIR + "items.json"
		if FileAccess.file_exists(path):
			var v = JSON.parse_string(FileAccess.get_file_as_string(path))
			_drop_models = v if v is Dictionary else {"_": ""}
	var g: Dictionary = _ground.get(oid, {})
	var file := str(_drop_models.get(str(g.get("item_id", 0)), ""))
	if file == "":
		return
	var glb := DROPS_DIR + file
	if not ResourceLoader.exists(glb):
		if not await get_node("/root/Content").ensure_files([glb]):
			return
	g = _ground.get(oid, {})
	if g.is_empty():
		return
	var scene = load(glb)
	if scene == null:
		return
	var node: Node3D = g["node"]
	var model: Node3D = scene.instantiate()
	node.get_node("fall").add_child(model)
	# The mesh's own scale (drop_export scale.json; Adena's coins are 3x).
	if _drop_scales.is_empty():
		var sp := DROPS_DIR + "scale.json"
		var v = JSON.parse_string(FileAccess.get_file_as_string(sp)) if FileAccess.file_exists(sp) else null
		_drop_scales = v if v is Dictionary else {"_": []}
	var sc = _drop_scales.get(file)
	if sc is Array and sc.size() == 3:
		model.scale = Vector3(float(sc[0]), float(sc[2]), float(sc[1]))
	_rest_on_floor(model)
	var spr := node.get_node_or_null("fall/icon")
	if spr != null:
		spr.queue_free()


func _ground_remove(oid: int) -> void:
	var g: Dictionary = _ground.get(oid, {})
	if g.is_empty():
		return
	if is_instance_valid(g["node"]):
		(g["node"] as Node).queue_free()
	_ground.erase(oid)


## The ground item under a tap (within a finger's reach on screen), or 0.
func _ground_at(screen: Vector2) -> int:
	if camera == null:
		return 0
	var best := 0
	var best_d := 40.0 * _ui_scale()
	if view.drops == 0:
		return 0
	for gid in _ground:
		var p: Vector3 = (_ground[gid]["pos"] as Vector3) + Vector3.UP * 6.0
		if camera.is_position_behind(p):
			continue
		var dd := camera.unproject_position(p).distance_to(screen)
		if dd < best_d:
			best_d = dd
			best = gid
	return best


## A link / button of the NPC dialogue: bypass (0x23) or link (0x22),
## then "bypass -h" closes the window.
func _html_send(res: Dictionary) -> void:
	if res.is_empty() or str(res.get("cmd", "")) == "":
		return
	if str(res["send"]) == "url":
		OS.shell_open(str(res["cmd"]))
		return
	var net: Node = get_node("/root/Net")
	if str(res["send"]) == "link":
		net.send_link(str(res["cmd"]))
	else:
		net.send_bypass(str(res["cmd"]))
	if res.get("hide", false):
		dialog = {}
		_html_stop_typing()


## An <edit> box of the NPC dialogue: an invisible LineEdit takes the phone
## keyboard's typing; the window draws the text.
var _html_edit: LineEdit = null

var _html_win = null             # the HTML window being typed in (dialogue or board)

func _html_type(var_name: String, win = null) -> void:
	_html_win = win if win != null else _plates.npc_html
	if _html_edit == null:
		_html_edit = LineEdit.new()
		_html_edit.virtual_keyboard_enabled = true
		_html_edit.modulate = Color(1, 1, 1, 0)
		_html_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_html_edit.position = Vector2(-400, -400)
		_html_edit.size = Vector2(200, 30)
		_html_edit.text_changed.connect(func(t: String) -> void:
			var hwin = _html_win
			if hwin != null and hwin.edits.has(hwin.typing):
				hwin.edits[hwin.typing]["text"] = t)
		_html_edit.text_submitted.connect(func(_t: String) -> void: _html_stop_typing())
		_plates.add_child(_html_edit)
	var hwin = _html_win
	var e: Dictionary = hwin.edits.get(var_name, {})
	hwin.typing = var_name
	var kind := str(e.get("type", ""))
	if kind == "number":
		_html_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER
	elif kind == "password":
		_html_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	else:
		_html_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_html_edit.text = str(e.get("text", ""))
	_html_edit.grab_focus()
	_html_edit.caret_column = _html_edit.text.length()


func _tier2_test() -> void:
	match str(_args["tier2-test"]):
		"qinfo":
			# The Quest Information window for --qinfo=<quest id>.
			get_tree().create_timer(5.0).timeout.connect(func() -> void:
				_plates.qinfo.show_quest(int(_args.get("qinfo", "101"))))
		"goto":
			# A GM test character moved to --goto=x,y,z (L2), for looking at a
			# place (admin_move_to).
			get_tree().create_timer(4.0).timeout.connect(func() -> void:
				var xyz := str(_args.get("goto", "")).split(",")
				# --goto-back=S: and back where we were S seconds later (a
				# tile left and loaded again in one session).
				if _args.has("goto-back") and player != null:
					var home := _world_to_l2(player.global_position)
					get_tree().create_timer(float(_args["goto-back"])).timeout.connect(func() -> void:
						get_node("/root/Net").send_admin("move_to %d %d %d" % [int(home.x), int(home.y), int(home.z)]))
				get_node("/root/Net").send_admin("move_to %s %s %s" % [xyz[0], xyz[1], xyz[2]])
				if _args.has("visible"):
					get_node("/root/Net").send_admin("visible"))
			if _args.has("probe-wall"):
				# --probe-wall=dx,dy (L2 direction): rays from the character at
				# knee, chest and head height that way, 400 units (what blocks).
				get_tree().create_timer(18.0).timeout.connect(func() -> void:
					var q := str(_args["probe-wall"]).split(",")
					var d := _l2_to_world(Vector3(float(q[0]), float(q[1]), 0.0)).normalized()
					var space := get_world_3d().direct_space_state
					for hgt in [5.0, 30.0, 60.0]:
						var from: Vector3 = player.global_position + Vector3(0, hgt, 0)
						var prq := PhysicsRayQueryParameters3D.create(from, from + d * 400.0)
						prq.hit_back_faces = true
						var hit := space.intersect_ray(prq)
						if hit.is_empty():
							print("[wall] h%d clear" % int(hgt))
							continue
						var c: Object = hit.collider
						var owner_name := ""
						if c is CollisionObject3D:
							var on = (c as CollisionObject3D).shape_owner_get_owner((c as CollisionObject3D).shape_find_owner(int(hit.shape)))
							owner_name = str(on.name) if on != null else ""
						print("[wall] h%d hit after %.0f: %s normal %s at L2 %s" % [int(hgt), from.distance_to(hit.position), owner_name, (hit.normal as Vector3).snapped(Vector3.ONE * 0.01), _world_to_l2(hit.position).round()]))
			if _args.has("walk-ahead"):
				# --walk-ahead=N: walk N units the way the camera looks, printing
				# where the character is every second (blocked = stops short).
				get_tree().create_timer(14.0).timeout.connect(func() -> void:
					var fwd := -camera.global_transform.basis.z
					fwd.y = 0.0
					var dest: Vector3 = player.global_position + fwd.normalized() * float(_args["walk-ahead"])
					print("[walk] from %s to %s" % [_world_to_l2(player.global_position).round(), _world_to_l2(dest).round()])
					player.move_to(dest)
					for k in 12:
						get_tree().create_timer(1.0 + k).timeout.connect(func() -> void:
							print("[walk] t%d L2 %s goal %s" % [k, _world_to_l2(player.global_position).round(), "none" if player.goal == Vector3.INF else "set"])))
			if _args.has("walk-to"):
				# --walk-to=x,y (L2): walk there after the move, printing the
				# height every second (a hole shows as a fall).
				get_tree().create_timer(14.0).timeout.connect(func() -> void:
					var w := str(_args["walk-to"]).split(",")
					var dest := _l2_to_world(Vector3(float(w[0]), float(w[1]), 0.0))
					dest.y = player.global_position.y
					player.move_to(dest)
					for k in 20:
						get_tree().create_timer(1.0 + k).timeout.connect(func() -> void:
							print("[walk] t%d L2 %s" % [k, _world_to_l2(player.global_position).round()])))
			if _args.has("probe-down"):
				# --probe-down=x,y (L2): every surface straight down from high
				# above that spot, top first (L2 z and the collider).
				get_tree().create_timer(18.0).timeout.connect(func() -> void:
					var q := str(_args["probe-down"]).split(",")
					var top := _l2_to_world(Vector3(float(q[0]), float(q[1]), 0.0))
					top.y = player.global_position.y + 1500.0
					var space := get_world_3d().direct_space_state
					var skip: Array[RID] = []
					for k in 8:
						var prq := PhysicsRayQueryParameters3D.create(top, top + Vector3(0, -3000, 0))
						prq.exclude = skip
						prq.hit_back_faces = _args.has("probe-back")
						var hit := space.intersect_ray(prq)
						if hit.is_empty():
							break
						var c: Object = hit.collider
						var shape_owner := ""
						if c is CollisionObject3D:
							var sid: int = (c as CollisionObject3D).shape_find_owner(int(hit.shape))
							var on = (c as CollisionObject3D).shape_owner_get_owner(sid)
							shape_owner = str(on.name) if on != null else ""
						print("[down] z %.1f  %s / %s  normal %s" % [_world_to_l2(hit.position).z, (c as Node).name if c is Node else c, shape_owner, (hit.normal as Vector3).snapped(Vector3.ONE * 0.01)])
						var on_node := find_child(shape_owner, true, false) if shape_owner != "" else null
						if on_node is MeshInstance3D:
							var mmesh: Mesh = (on_node as MeshInstance3D).mesh
							var faces := mmesh.get_faces()
							for fi in range(0, faces.size(), 3):
								var xf: Transform3D = (on_node as MeshInstance3D).global_transform
								var a3: Vector3 = xf * faces[fi]
								var b3: Vector3 = xf * faces[fi + 1]
								var c3: Vector3 = xf * faces[fi + 2]
								if Geometry3D.ray_intersects_triangle(top, Vector3.DOWN, a3, b3, c3) != null or Geometry3D.ray_intersects_triangle(top, Vector3.DOWN, a3, c3, b3) != null:
									var hy := absf(((a3 + b3 + c3) / 3.0).y - hit.position.y)
									if hy < 2.0:
										print("[down]    tri normalY(godot cw-front) %.2f" % -((b3 - a3).cross(c3 - a3).normalized().y))
						top = hit.position + Vector3(0, -0.5, 0)
					print("[down] player z %.1f" % _world_to_l2(player.global_position).z)
					if _args.has("probe-node"):
						for b in get_children():
							if b is StaticBody3D:
								var cs := b.get_node_or_null(str(_args["probe-node"]))
								if cs != null:
									var sh: Shape3D = (cs as CollisionShape3D).shape
									var nf: int = (sh as ConcavePolygonShape3D).get_faces().size() / 3 if sh is ConcavePolygonShape3D else -1
									print("[down] %s in %s: %s faces %d disabled %s" % [cs.name, b.name, sh.get_class(), nf, (cs as CollisionShape3D).disabled])
						var mnode := find_child(str(_args["probe-node"]), true, false)
						if mnode is MeshInstance3D:
							var mm: Mesh = (mnode as MeshInstance3D).mesh
							for si in mm.get_surface_count():
								var mat := mm.surface_get_material(si)
								print("[down]   surface %d %s cutout %s translucent %s" % [si, mat.resource_name if mat else "-", _is_cutout(mat), _is_translucent(mat)]))
			if _args.has("probe-tri"):
				# --probe-tri=x,y (L2): every drawn triangle of the named-ish
				# tile meshes that a vertical line there crosses (L2 z, material).
				get_tree().create_timer(18.0).timeout.connect(func() -> void:
					var q := str(_args["probe-tri"]).split(",")
					var p0 := _l2_to_world(Vector3(float(q[0]), float(q[1]), 0.0))
					var stack: Array = [get_tree().root]
					while not stack.is_empty():
						var n: Node = stack.pop_back()
						for c in n.get_children():
							stack.append(c)
						if not (n is MeshInstance3D) or not n.is_visible_in_tree() or not String(n.get_path()).contains("Tile_"):
							continue
						var mi := n as MeshInstance3D
						if mi.mesh == null:
							continue
						var xf := mi.global_transform
						var box := xf * mi.get_aabb()
						if p0.x < box.position.x or p0.x > box.end.x or p0.z < box.position.z or p0.z > box.end.z:
							continue
						for si in mi.mesh.get_surface_count():
							var arr := mi.mesh.surface_get_arrays(si)
							var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
							var idx = arr[Mesh.ARRAY_INDEX]
							var mat := mi.get_active_material(si)
							var cnt: int = idx.size() if idx is PackedInt32Array and idx.size() > 0 else v.size()
							for t in range(0, cnt, 3):
								var a3: Vector3 = xf * v[idx[t] if idx is PackedInt32Array and idx.size() > 0 else t]
								var b3: Vector3 = xf * v[idx[t + 1] if idx is PackedInt32Array and idx.size() > 0 else t + 1]
								var c3: Vector3 = xf * v[idx[t + 2] if idx is PackedInt32Array and idx.size() > 0 else t + 2]
								var hit = Geometry3D.ray_intersects_triangle(Vector3(p0.x, 100000.0, p0.z), Vector3.DOWN, a3, b3, c3)
								if hit == null:
									hit = Geometry3D.ray_intersects_triangle(Vector3(p0.x, -100000.0, p0.z), Vector3.UP, a3, b3, c3)
								if hit != null:
									var nrm := (b3 - a3).cross(c3 - a3).normalized()
									print("[tri] %s z %.1f normalY %.2f %s" % [n.name, _world_to_l2(hit).z, nrm.y, mat.resource_name if mat else "-"]))
			if _args.has("probe"):
				# --probe=x,y,z (L2): every drawn mesh whose box holds that
				# point (within 40), its material and whether it collides.
				get_tree().create_timer(18.0).timeout.connect(func() -> void:
					var q := str(_args["probe"]).split(",")
					var at := _l2_to_world(Vector3(float(q[0]), float(q[1]), float(q[2])))
					var stack: Array = [get_tree().root]
					while not stack.is_empty():
						var n: Node = stack.pop_back()
						for c in n.get_children():
							stack.append(c)
						if n is GeometryInstance3D and n.is_visible_in_tree():
							var box: AABB = (n as VisualInstance3D).get_aabb()
							box = (n as Node3D).global_transform * box
							if box.grow(40.0).has_point(at):
								var mats := []
								if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
									var m: Mesh = (n as MeshInstance3D).mesh
									for si in m.get_surface_count():
										var mat := (n as MeshInstance3D).get_active_material(si)
										mats.append(mat.resource_name if mat != null else "<none>")
								elif n is MultiMeshInstance3D:
									mats.append("multimesh x%d" % (n as MultiMeshInstance3D).multimesh.instance_count)
								var col := false
								for c in n.get_children():
									if c is CollisionObject3D:
										col = true
								print("[probe] %s size %s col %s det %.2f scale %s mats %s" % [n.get_path(), box.size.round(), col, (n as Node3D).global_transform.basis.determinant(), (n as Node3D).global_transform.basis.get_scale().snapped(Vector3.ONE * 0.01), mats]))
		"premium_page":
			# The Newbie Guide's premium buffs page as the server builds it
			# (NewbieGuide.premiumPage), shown locally; --premium-step=ask taps
			# the first icon (its confirmation).
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				dialog = {"object_id": 1}
				_on_world("html", {"object_id": 0, "html": "<html><body>Adventurers' Guide:<br>Premium supplemental magic: 1 <font color=\"LEVEL\">Vote Coin</font> each, lasting 2 hours. Tap a buff to receive it.<br1>Your Vote Coins: <font color=\"LEVEL\">100</font><br><table width=270><tr><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1356\" width=32 height=32 back=\"icon.skill1356\" fore=\"icon.skill1356\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1355\" width=32 height=32 back=\"icon.skill1355\" fore=\"icon.skill1355\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1357\" width=32 height=32 back=\"icon.skill1357\" fore=\"icon.skill1357\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1363\" width=32 height=32 back=\"icon.skill1363\" fore=\"icon.skill1363\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1413\" width=32 height=32 back=\"icon.skill1413\" fore=\"icon.skill1413\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1414\" width=32 height=32 back=\"icon.skill1414\" fore=\"icon.skill1414\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td></tr><tr><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1352\" width=32 height=32 back=\"icon.skill1352\" fore=\"icon.skill1352\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1353\" width=32 height=32 back=\"icon.skill1353\" fore=\"icon.skill1353\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1354\" width=32 height=32 back=\"icon.skill1354\" fore=\"icon.skill1354\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1542\" width=32 height=32 back=\"icon.skill1542\" fore=\"icon.skill1542\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1460\" width=32 height=32 back=\"icon.skill1460\" fore=\"icon.skill1460\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1364\" width=32 height=32 back=\"icon.skill1364\" fore=\"icon.skill1364\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td></tr><tr><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1365\" width=32 height=32 back=\"icon.skill1365\" fore=\"icon.skill1365\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1415\" width=32 height=32 back=\"icon.skill1415\" fore=\"icon.skill1415\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1416\" width=32 height=32 back=\"icon.skill1416\" fore=\"icon.skill1416\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1549\" width=32 height=32 back=\"icon.skill1549\" fore=\"icon.skill1549\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1362\" width=32 height=32 back=\"icon.skill1362\" fore=\"icon.skill1362\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td><td width=45 height=40 align=center><button value=\"\" action=\"bypass -h Script NewbieGuide premium_buff;1461\" width=32 height=32 back=\"icon.skill1461\" fore=\"icon.skill1461\" msg=\"Spend 1 Vote Coin on this buff (2 hours)?\"></td></tr></table><br><a action=\"bypass -h Script NewbieGuide buffs-options.htm\">Back</a></body></html>"})
				if str(_args.get("premium-step", "")) == "ask":
					var ti: int = 0
					for k in _plates.npc_html.taps.size():
						if str(_plates.npc_html.taps[k][1].get("action", "")).contains("premium_buff"):
							ti = k
							break
					_plates.npc_html.tap(ti))
		"board":
			# The community board: open it (Server Info), then the Forum tab,
			# a new topic, then that topic (--board-step picks the shot).
			var nt: Node = get_node("/root/Net")
			var step := str(_args.get("board-step", "info"))
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				nt.send_show_board())
			if step != "info" and step != "vote":
				get_tree().create_timer(5.0).timeout.connect(func() -> void:
					_bbs_tap({"kind": "bbs_tab", "tab": 1}, Vector2.ZERO))
			if step == "new":
				get_tree().create_timer(7.0).timeout.connect(func() -> void:
					nt.send_bypass("_bbsforum;new"))
			if step == "vote":
				get_tree().create_timer(5.0).timeout.connect(func() -> void:
					nt.send_bypass("_bbsvote"))
			if step == "topic":
				get_tree().create_timer(7.0).timeout.connect(func() -> void:
					nt.send_bypass("_bbsforum;create;Welcome to Pilot x1;First post from the board test. Tap a topic to read it, reply below."))
		"pathwalk":
			# A tap behind a building: does the character go round it?
			get_tree().create_timer(5.0).timeout.connect(func() -> void:
				var space := get_world_3d().direct_space_state
				var p0: Vector3 = player.global_position
				if _args.has("path-back"):
					# step back from the wall first (the server learns it too)
					player.move_to(p0 + Vector3(0, 0, -250))
					await get_tree().create_timer(3.0).timeout
					p0 = player.global_position
					print("[path] backed off to %s srv %s" % [_world_to_l2(p0).round(), _server_pos])
				var best := Vector3.INF
				for k in 24:
					var dir := Vector3(sin(k * TAU / 24.0), 0.0, cos(k * TAU / 24.0))
					var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
						p0 + Vector3(0, 30, 0), p0 + Vector3(0, 30, 0) + dir * 400.0))
					if hit.is_empty():
						continue
					var behind: Vector3 = hit.position + dir * 260.0
					var fl := space.intersect_ray(PhysicsRayQueryParameters3D.create(
						behind + Vector3(0, 200, 0), behind + Vector3(0, -400, 0)))
					if fl.is_empty() or absf(fl.position.y - p0.y) > 40.0:
						continue
					# open sky over it (not inside the building)
					var roof := space.intersect_ray(PhysicsRayQueryParameters3D.create(
						fl.position + Vector3(0, 10, 0), fl.position + Vector3(0, 2000, 0)))
					if not roof.is_empty():
						continue
					best = fl.position
					print("[path] wall at %s dir %d, dest L2 %s" % [_world_to_l2(hit.position).round(), k, _world_to_l2(best).round()])
					break
				if best == Vector3.INF:
					print("[path] no wall found")
					return
				if _args.has("path-hug"):
					# up against the wall first, then the tap behind it
					var dirh := Vector3(best.x - p0.x, 0.0, best.z - p0.z).normalized()
					var wh := space.intersect_ray(PhysicsRayQueryParameters3D.create(
						p0 + Vector3(0, 30, 0), p0 + Vector3(0, 30, 0) + dirh * 400.0))
					if not wh.is_empty():
						player.move_to(Vector3(wh.position.x, p0.y, wh.position.z) - dirh * 4.0)
						await get_tree().create_timer(4.0).timeout
						print("[path] hugging the wall at %s" % _world_to_l2(player.global_position).round())
				player.move_to(best)
				for i in 16:
					get_tree().create_timer(1.0 + i).timeout.connect(func() -> void:
						print("[path] t%02d me L2 %s goal %s srv %s" % [i, _world_to_l2(player.global_position).round(),
							_world_to_l2(player.goal).round() if player.goal != Vector3.INF else "none", _server_pos])))
		"ps_sell_list", "ps_price", "ps_warn", "ps_buy_list", "ps_buy", "ps_package", "ps_sell", "ps_signs":
			_pstore_test(str(_args["tier2-test"]))
		"en_real", "en_real_pick", "en_real_ready", "en_real_run":
			# A real enchant on the test server (a GM there): an S-grade
			# weapon scroll and an Arcana Mace are created, the scroll used,
			# and - by stage - the mace put in, Start pressed.
			var nt: Node = get_node("/root/Net")
			nt.send_admin("create_item 959 1")
			nt.send_admin("create_item 6579 1")
			var stage := str(_args["tier2-test"])
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				var ids := []
				for oid in inventory:
					ids.append(int(inventory[oid]["item_id"]))
				print("[tier2] inventory ids: %s" % [ids])
				_plates.npc_html.open = false
				for oid in inventory:
					if int(inventory[oid]["item_id"]) == 959:
						nt.send_use_item(int(oid))
						break)
			if stage != "en_real_pick":
				get_tree().create_timer(4.0).timeout.connect(func() -> void:
					var ew = _plates.enchant
					for it in ew.candidates():
						if int(it["item_id"]) == 6579:
							ew.act({"id": "pick", "oid": int(it["object_id"])})
							break)
			if stage == "en_real_run" or stage == "en_real":
				get_tree().create_timer(5.5).timeout.connect(func() -> void:
					_plates.enchant.act({"id": "start"}))
		"fr_host", "fr_mailbox", "fr_read", "fr_write":
			# The first of two clients (Mob11387): accepts a friend invitation
			# (above); "fr_host" then shows the friend list, "fr_mailbox" the
			# mailbox, "fr_read" the newest mail, "fr_write" a mail being written.
			var st := str(_args["tier2-test"])
			get_tree().create_timer(float(_args.get("fr-at", "30"))).timeout.connect(func() -> void:
				_mail_setup()
				if st == "fr_host":
					_plates.friend.show_window()
				elif st == "fr_write":
					_plates.mail.start_write("Mobguest", "Potions for the raid")
					_plates.mail.text = "Bring 20 greater healing potions to Giran before the raid tonight."
					_plates.mail.cod = true
					_plates.mail.amount = 150000
				else:
					_plates.mail.show_box())
			if st == "fr_read":
				get_tree().create_timer(float(_args.get("fr-at", "30")) + 3.0).timeout.connect(func() -> void:
					var inbox: Array = _plates.mail.lists[0]
					if not inbox.is_empty():
						get_node("/root/Net").send_mail_req(0x69, int(inbox[0]["id"])))
			if st == "fr_write":
				get_tree().create_timer(float(_args.get("fr-at", "30")) + 3.0).timeout.connect(func() -> void:
					for it in _plates.mail.inv_items:
						if int(it["item_id"]) == 6579:
							_plates.mail.attach_item(int(it["object_id"]), 1)
							break)
		"fr_guest":
			# The second client: invites Mob11387, then mails it.
			var nt: Node = get_node("/root/Net")
			nt.send_admin("create_item 57 500000")
			nt.send_friend_invite(str(_args.get("fr-to", "Mob11387")))
			get_tree().create_timer(6.0).timeout.connect(func() -> void:
				nt.send_mail(str(_args.get("fr-to", "Mob11387")), false, "Clan meeting tonight",
					"Hi! Clan meeting at the Giran castle gate at 21:00. Bring your gear.", [], 0))
		"pet_real", "pet_items", "pet_actions":
			# A Wolf on the test server: the collar created and used, food for
			# it; the status window, then the pet window (the second tap on
			# the targeted pet makes the server send PetStatusShow).
			var nt: Node = get_node("/root/Net")
			var st := str(_args["tier2-test"])
			nt.send_admin("create_item 2375 1")
			nt.send_admin("create_item 2515 20")
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				_plates.npc_html.open = false
				for oid2 in inventory:
					if int(inventory[oid2]["item_id"]) == 2375:
						nt.send_use_item(int(oid2))
						break)
			if st != "pet_real":
				get_tree().create_timer(9.0).timeout.connect(func() -> void:
					var pw = _plates.pet
					if pw.active() and player != null:
						nt.send_action(pw.oid(), _world_to_l2(player.global_position)))
				get_tree().create_timer(10.5).timeout.connect(func() -> void:
					var pw = _plates.pet
					if pw.active() and player != null:
						nt.send_action(pw.oid(), _world_to_l2(player.global_position)))
				get_tree().create_timer(13.0).timeout.connect(func() -> void:
					var pw = _plates.pet
					if st == "pet_items":
						for oid3 in inventory:
							if int(inventory[oid3]["item_id"]) == 2515:
								nt.send_pet_give(int(oid3), 10)
								break
						pw.tab = 2
					else:
						pw.tab = 1)
		"qlist":
			# The Adventurer's list (as FE:20 opens it), the first quest
			# picked; --qlist-step=loc then opens the map on its NPC.
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				_on_world("quest_info", {})
				print("[qlist-test] %d quests for lv %d class %d" % [_plates.qlist.rows.size(), int(me.get("level", 1)), int(me.get("class_id", 0))])
				if not _plates.qlist.rows.is_empty():
					_plates.qlist.sel = 0
					print("[qlist-test] first: %s" % _plates.qlist.rows[0])
					if str(_args.get("qlist-step", "")) == "arrow":
						# The nearest quest's NPC as target; the arrow over our head.
						_plates.qlist.open = false
						var best: Dictionary = {}
						var bd := INF
						for r in _plates.qlist.rows:
							if Vector3(r["loc"]) == Vector3.INF:
								continue
							var dd: float = _world_to_l2(player.global_position).distance_to(Vector3(r["loc"]))
							if dd < bd:
								bd = dd
								best = r
						if not best.is_empty():
							_plates.quest.target = {"name": str(best["npc"]), "loc": Vector3(best["loc"])}
							_plates.quest.external = true
					if str(_args.get("qlist-step", "")) == "loc":
						_plates.qlist.open = false
						_plates.quest.target = {"name": str(_plates.qlist.rows[0]["npc"]), "loc": Vector3(_plates.qlist.rows[0]["loc"])}
						_plates.quest.external = true
						_map_toggle()
						_plates.map_wnd.follow = false
						_plates.map_wnd.focus = Vector3(_plates.qlist.rows[0]["loc"])
						_plates.map_wnd.zoom = 5)
		"map_walk":
			# Walk east (L2 +x), then the map: the arrow must point right.
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				player.goal = player.global_position + Vector3(400, 0, 0))
			get_tree().create_timer(4.0).timeout.connect(func() -> void:
				_map_toggle()
				_plates.map_wnd.zoom = 6
				print("[map-walk] yaw %.2f" % player.rotation.y))
		"force":
			# A peaceful player in front of us, targeted: the swords; then an
			# attack skill asks, Yes arms it (--force-step=armed).
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				var fwd := -player.global_transform.basis.z
				var at := _world_to_l2(player.global_position + fwd * 150.0)
				var paper := []
				paper.resize(26)
				paper.fill(0)
				_on_world("char", {"x": int(at.x), "y": int(at.y), "z": int(at.z), "object_id": 700900,
					"name": "Peaceful", "race": 0, "female": false, "base_class": 0, "class_id": 0,
					"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
					"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 0,
					"clan_id": 0, "crest": 0, "ally_id": 0, "ally_crest": 0, "clan_rep": 0, "pledge_type": 0, "running": true,
					"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0}))
			get_tree().create_timer(6.0).timeout.connect(func() -> void:
				var rec: Dictionary = _net_objects.get(700900, {})
				if not rec.is_empty():
					_set_target(rec)
				print("[force-test] peaceful %s armed %s" % [_peaceful_target(), _force_armed()])
				_cast_skill(1177)
				print("[force-test] wind strike asked: %s" % [_plates.confirm.queue.size()])
				_cast_skill(1011)
				if str(_args.get("force-step", "")) == "armed":
					_confirm_answer({"kind": "force", "yes": true, "data": {"skill": 1177}})
					print("[force-test] after yes: armed %s" % _force_armed()))
		"html_ghost":
			# An NPC page opened and closed, then a finger on where it was:
			# the tap must walk, not grab the gone window.
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				dialog = {"object_id": 1}
				_on_world("html", {"object_id": 0, "html": "<html><body>Hello<br><a action=\"bypass -h npc_1_Chat 1\">Link</a></body></html>"}))
			get_tree().create_timer(4.0).timeout.connect(func() -> void:
				var vr: Rect2 = _plates.npc_html.view_rect(_plates.size)
				dialog = {}
				var at := vr.get_center() if not _args.has("ghost-control") else Vector2(_plates.size.x * 0.75, _plates.size.y * 0.45)
				for down in [true, false]:
					var ev := InputEventScreenTouch.new()
					ev.index = 0
					ev.position = at
					ev.pressed = down
					Input.parse_input_event(ev)
					await get_tree().process_frame
				print("[ghost] tapped %s: resizing '%s', goal %s" % [at, _resizing, player.goal]))
		"gui_scan":
			# Every visible Control that takes touches (mouse filter not
			# IGNORE): the phone's "dead" area for taps.
			get_tree().create_timer(5.0).timeout.connect(func() -> void:
				var stack := [get_tree().root]
				while not stack.is_empty():
					var n: Node = stack.pop_back()
					for c in n.get_children():
						stack.append(c)
					if n is Control:
						var ctl := n as Control
						if ctl.is_visible_in_tree() and ctl.mouse_filter != Control.MOUSE_FILTER_IGNORE:
							print("[gui] %s %s filter %d rect %s" % [ctl.get_path(), ctl.get_class(), ctl.mouse_filter, ctl.get_global_rect()])
				print("[gui] done"))
		"tap_scan":
			# Where a terrain tap would find no physics (and if the terrain's
			# heights catch it): a grid over the screen.
			if _args.has("scan-at"):
				get_node("/root/Net").send_admin("move_to " + str(_args["scan-at"]).replace(",", " "))
			get_tree().create_timer(float(_args.get("scan-wait", "6"))).timeout.connect(func() -> void:
				var sz := get_viewport().get_visible_rect().size
				var space := get_world_3d().direct_space_state
				var miss := []
				var caught := 0
				for gy in range(12, 80, 6):
					var row := ""
					for gx in range(4, 100, 6):
						var at := Vector2(sz.x * gx / 100.0, sz.y * gy / 100.0)
						var from := camera.project_ray_origin(at)
						var dir := camera.project_ray_normal(at)
						var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from, from + dir * 20000.0))
						if hit.is_empty():
							var far := _ray_terrain(from, dir)
							if far != Vector3.INF:
								caught += 1
								row += "t"
							else:
								row += "."
						else:
							row += "#"
					print("[scan] %s" % row)
				print("[scan] # physics hit, t = only the terrain fallback, . = nothing (%d caught)" % caught))
		"hit_stale":
			# Open and close the left-side windows, then every tap area left.
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				_on_world("html", {"object_id": 0, "html": "<html><body>Test<br><a action=\"bypass -h npc_1_Chat 1\">Link</a></body></html>"})
				_plates.macro.open = true
				_plates.qlist.open = true
				_options_setup()
				_macro_setup()
				_plates.options.open = true
				_map_toggle()
				_plates.skill_wnd.open = true
				_plates.inv_wnd.open = true)
			get_tree().create_timer(4.5).timeout.connect(func() -> void:
				dialog = {}
				_plates.npc_html.open = false
				_plates.macro.open = false
				_plates.qlist.open = false
				_plates.options.open = false
				_plates.map_wnd.open = false
				_plates.skill_wnd.open = false
				_plates.inv_wnd.open = false)
			get_tree().create_timer(6.0).timeout.connect(func() -> void:
				var sz: Vector2 = _plates.size
				for h in _plates.hits:
					var hr: Rect2 = h[0]
					if hr.size.x * hr.size.y > sz.x * sz.y * 0.01:
						print("[stale] %s %s" % [h[1], hr])
				print("[stale] %d hits" % _plates.hits.size()))
		"hit_dump":
			# Every HUD tap area over the upper middle-left of the screen (a
			# phone's "dead" spot for tap-to-walk).
			get_tree().create_timer(4.0).timeout.connect(func() -> void:
				var seen := {}
				var sz: Vector2 = _plates.size
				for gx in range(5, 50, 3):
					for gy in range(10, 60, 3):
						var at := Vector2(sz.x * gx / 100.0, sz.y * gy / 100.0)
						for hi in range(_plates.hits.size() - 1, -1, -1):
							var hr: Rect2 = _plates.hits[hi][0]
							if hr.has_point(at):
								var key := "%s %s" % [_plates.hits[hi][1], hr]
								if not seen.has(key):
									seen[key] = true
									print("[hits] %s" % key)
								break
				print("[hits] screen %s, %d hits in all" % [sz, _plates.hits.size()]))
		"map_tap":
			# A finger on the menu bar's Map button, as the phone delivers it.
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				for pair in _plates.win.menu_buttons(_plates.size):
					if str(pair[1]) == "map":
						var at: Vector2 = (pair[0] as Rect2).get_center()
						var hit := {}
						for hi in range(_plates.hits.size() - 1, -1, -1):
							if (_plates.hits[hi][0] as Rect2).has_point(at):
								hit = _plates.hits[hi][1]
								break
						print("[map-tap] at %s top hit %s" % [at, hit])
						for down in [true, false]:
							var ev := InputEventScreenTouch.new()
							ev.index = 0
							ev.position = at
							ev.pressed = down
							Input.parse_input_event(ev)
							await get_tree().process_frame
				get_tree().create_timer(1.0).timeout.connect(func() -> void:
					print("[map-tap] open %s ready %s loading %s" % [_plates.map_wnd.open, _plates.map_wnd.ready, _plates.map_wnd.loading])))
		"options":
			# The Options window on a tab (--opt-tab=0/1/2).
			_options_setup()
			_plates.options.open = true
			_plates.options.tab = int(_args.get("opt-tab", "0"))
			if _args.has("opt-check"):
				_option_set("music", 0.4)
				_option_set("refuse_trade", true)
				_option_set("quality", 1)
				print("[opt-test] music %.2f bus %d db %.1f, refuse_trade %s, quality %d" % [_option_get("music"),
					AudioServer.get_bus_index("Music"), AudioServer.get_bus_volume_db(AudioServer.get_bus_index("Music")),
					_option_get("refuse_trade"), _option_get("quality")])
				_option_set("music", 1.0)
				_option_set("refuse_trade", false)
				_option_set("quality", 2)
		"map":
			# The map, centred on us; --map-zoom=<index>; --map-at=x,y,z first
			# moves us there (GM) and opens it 15 s later.
			if _args.has("map-at"):
				get_node("/root/Net").send_admin("move_to " + str(_args["map-at"]).replace(",", " "))
				await get_tree().create_timer(15.0).timeout
			_map_toggle()
			if _args.has("map-zoom"):
				_plates.map_wnd.zoom = int(_args["map-zoom"])
		"netloss":
			# A dead line: the client stops reading (the heartbeat pings at
			# 10 s, gives up at 25 s and the disconnect dialog shows).
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				var g = get_node("/root/Net").get("_game")
				if g != null:
					g.test_deaf = true
					print("[netloss] reading stopped"))
			# --netloss-answer: then Yes on the dialog (back to the login).
			if _args.has("netloss-answer"):
				get_tree().create_timer(32.0).timeout.connect(func() -> void:
					print("[netloss] answering yes")
					_confirm_answer({"kind": "disconnected", "yes": true, "data": {}}))
		"vitality":
			# The vitality icon's tooltip, as after a tap (desktop checks).
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				_plates.vitality_tip_ms = Time.get_ticks_msec() + 30000
				if _args.has("vitality-flash"):
					# --vitality-flash: the level-change glow over and over.
					while is_inside_tree():
						_plates.vitality_flash_ms = Time.get_ticks_msec() - 500
						await get_tree().create_timer(0.25).timeout
				print("[vitality] %d points, level %d: %s" % [int(me.get("vitality", 0)),
					HudWindows.vitality_level(int(me.get("vitality", 0))),
					HudWindows.vitality_text(int(me.get("vitality", 0)), _plates.chat._data().get("sys", {}))]))
		"equip":
			# --equip-id=<item>: the GM makes the item and wears it (weapon
			# looks: dual weapons and fists in both hands).
			var eid := int(_args.get("equip-id", "0"))
			var eq: Node = get_node("/root/Net")
			eq.send_admin("create_item %d 1" % eid)
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				for oid in inventory:
					if int(inventory[oid].get("item_id", 0)) == eid and not inventory[oid].get("equipped", false):
						eq.send_use_item(int(oid))
						print("[equip] wearing %d (%d)" % [eid, oid])
						break)
		"zorder":
			# Overlapping windows: the inventory over the Skills window, then
			# a touch on the part of the Skills window under it - which then
			# comes to the front and takes the title drag.
			_plates.skill_wnd.open = true
			get_tree().create_timer(1.0).timeout.connect(func() -> void:
				_plates.inv_wnd.open = true
				var sr: Rect2 = _plates.skill_wnd.rect(_plates.size)
				_plates.inv_wnd.pos = sr.position + Vector2(sr.size.x * 0.5, 0.0))
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				var sr: Rect2 = _plates.skill_wnd.rect(_plates.size)
				var ir: Rect2 = _plates.inv_wnd.rect(_plates.size)
				var at := Vector2(sr.position.x + 40.0, sr.position.y + 12.0 * _plates.win.u)
				print("[zorder] skill %s inv %s; at %s top %s order %s" % [sr, ir, at, _plates.owner_at(at), _plates._window_order().slice(-3)])
				for down in [true, false]:
					var ev := InputEventScreenTouch.new()
					ev.position = at
					ev.pressed = down
					_touch(ev)
					if down:
						print("[zorder] finger down: drag %s" % _resizing))
			get_tree().create_timer(2.5).timeout.connect(func() -> void:
				var sr: Rect2 = _plates.skill_wnd.rect(_plates.size)
				var at := Vector2(_plates.inv_wnd.rect(_plates.size).position.x + 20.0, sr.position.y + 60.0 * _plates.win.u)
				print("[zorder] next frame: top %s order %s" % [_plates.owner_at(at), _plates._window_order().slice(-3)]))
		"sysmenu":
			# The System Menu; --sysmenu-step=restart then restarts to the lobby.
			_plates.system_menu = true
			if str(_args.get("sysmenu-step", "")) == "restart":
				get_tree().create_timer(3.0).timeout.connect(func() -> void:
					_confirm_answer({"kind": "restart", "yes": true, "data": {}}))
		"skill_enchant":
			# The drawer, an enchantable skill picked, "+1" on route 1, then
			# a real attempt (codex, SP and adena from GM commands).
			var en: Node = get_node("/root/Net")
			en.send_admin("create_item 6622 5")
			en.send_action(_my_id, _world_to_l2(player.global_position))
			get_tree().create_timer(1.0).timeout.connect(func() -> void:
				en.send_admin("add_exp_sp 0 50000000"))
			_plates.skill_wnd.open = true
			var esw = _plates.enchant_skill
			esw.net = en
			esw.str_text = func(id: int) -> String: return str(_plates.chat._data().get("str", {}).get(str(id), ""))
			esw.open = true
			esw.reset()
			_plates.skill_wnd.enchanting = true
			en.send_skill_list()
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				for sid in _plates.shortcuts.skills:
					var k: Dictionary = _plates.shortcuts.skills[sid]
					if bool(k.get("can_enchant", false)) and int(k.get("level", 0)) < 100:
						print("[enchant-test] pick %d lv %d" % [int(sid), int(k["level"])])
						en.send_ench_skill("info", 0, int(sid), int(k["level"]))
						break)
			get_tree().create_timer(5.0).timeout.connect(func() -> void:
				var es = _plates.enchant_skill
				print("[enchant-test] info skill %d lv %d routes %s" % [es.skill, es.level, es.levels])
				if not es.levels.is_empty():
					es.act({"id": "cell", "row": 0, "col": es.route(int(es.levels[0])) - 1}))
			get_tree().create_timer(7.0).timeout.connect(func() -> void:
				var es = _plates.enchant_skill
				print("[enchant-test] detail %s, button %s" % [es.detail, es.button_enabled()])
				if str(_args.get("enchant-step", "")) == "do" and es.button_enabled():
					es.confirmed())
			get_tree().create_timer(10.0).timeout.connect(func() -> void:
				var es = _plates.enchant_skill
				print("[enchant-test] after: lv %d, guide %s" % [es.level, es.guide]))
		"henna":
			# Dyes for the class, then the draw list (0xC3 needs no NPC), a
			# row's info page; later the remove list.
			var hn: Node = get_node("/root/Net")
			for dye in [4481, 4482, 4483, 4484, 4485, 4486]:
				hn.send_admin("create_item %d 20" % dye)
			hn.send_admin("create_item 57 5000000")
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				hn.send_henna(0xC3, 0))
			get_tree().create_timer(5.0).timeout.connect(func() -> void:
				var dyes := 0
				for io in inventory:
					if int(inventory[io]["item_id"]) >= 4481 and int(inventory[io]["item_id"]) <= 4486:
						dyes += 1
				print("[henna-test] list %s rows %d, dye stacks %d, hennas %s" % [_plates.henna.mode, _plates.henna.rows.size(), dyes, me.get("hennas", [])])
				if _plates.henna.rows.size() > 0 and str(_args.get("henna-step", "")) in ["info", "draw"]:
					hn.send_henna(0xC4, int(_plates.henna.rows[0]["id"])))
			if str(_args.get("henna-step", "")) == "draw":
				get_tree().create_timer(7.0).timeout.connect(func() -> void:
					_plates.henna.act({"id": "ok"}))
				get_tree().create_timer(9.0).timeout.connect(func() -> void:
					print("[henna-test] worn %s stats %s" % [me.get("hennas", []), me.get("henna_stats", {})])
					hn.send_henna(0x70, 0))
				get_tree().create_timer(11.0).timeout.connect(func() -> void:
					print("[henna-test] remove list %s rows %d" % [_plates.henna.mode, _plates.henna.rows.size()])
					if _plates.henna.rows.size() > 0:
						hn.send_henna(0x72, int(_plates.henna.rows[0]["id"])))
				get_tree().create_timer(13.0).timeout.connect(func() -> void:
					print("[henna-test] after remove %s" % [me.get("hennas", [])])
					_plates.inv_wnd.open = true)
		"macros":
			# A macro made on the server, the list, then run and edited.
			_macro_setup()
			get_node("/root/Net").send_make_macro(0, "TestMac", "", "TM", 4, [
				{"type": 3, "d1": 0, "d2": 0, "cmd": "/loc"},
				{"type": 6, "d1": 1, "d2": 0, "cmd": ""},
				{"type": 3, "d1": 0, "d2": 0, "cmd": "/sitstand"}])
			_plates.macro.open = true
			get_tree().create_timer(3.0).timeout.connect(func() -> void:
				print("[macro-test] %d macros" % _plates.macro.macros.size())
				for mac in _plates.macro.macros:
					if str(mac["name"]) == "TestMac":
						_macro_start(int(mac["id"]))
						_plates.macro.open_editor(int(mac["id"]))
						break)
		"tutorial":
			# A new character (--auto-create): the welcome page comes 5 s in;
			# its link, then a step (client event 1), the next pages follow.
			get_tree().create_timer(9.0).timeout.connect(func() -> void:
				var tw = _plates.tut
				print("[tutorial-test] open %s, %d taps" % [tw.open, tw.taps.size()])
				if tw.open and not tw.taps.is_empty():
					_tut_send(tw.tap(0)))
			get_tree().create_timer(13.0).timeout.connect(func() -> void:
				print("[tutorial-test] armed %d" % _tut_armed)
				if player != null:
					player.goal = player.global_position + Vector3(120, 0, 60)
				_on_world("tutorial", {"what": "mark", "id": 4})
				_on_world("zone", {"code": 14}))
		"html_links":
			# A typical NPC page: text and a list of links (their size).
			_on_world("html", {"object_id": 0, "html": "<html><body>Gatekeeper Roxxy:<br>Welcome! Where would you like to go?<br><a action=\"bypass -h npc_1_Chat 1\">Teleport</a><br><a action=\"bypass -h npc_1_Quest\">Quest</a><br><a action=\"bypass -h npc_1_Chat 2\">Exchange Dimensional Diamonds</a><br>Some more text, with a <a action=\"bypass -h npc_1_Chat 3\">link inside</a> the sentence.<br><a action=\"bypass -h npc_1_Chat 4\">Talk about the Seven Signs</a></body></html>"})
		"html_drag":
			# A long NPC page, dragged by its title and scrolled.
			var body := "<html><body>Grocer:<br>"
			for i in 40:
				body += "Line %d of a long page to scroll through.<br>" % (i + 1)
			body += "</body></html>"
			_on_world("html", {"object_id": 0, "html": body})
			get_tree().create_timer(0.5).timeout.connect(func() -> void:
				_plates.npc_html.move_by(_plates.size, Vector2(420, 40))
				_plates.npc_html.scroll_by(300.0))
		"slash":
			# /loc and /time to the real server; an alliance invitation.
			_chat_submit("/loc")
			_chat_submit("/time")
			_chat_submit("/somethingelse")
			_on_world("clan", {"what": "ask_ally", "d": {"oid": 0, "ally": "Aden Alliance"}})
		"clans":
			# Players with clans, crests, an alliance, siege / war badges; the
			# first one targeted with its clan rows (crests made from item
			# icons - the server's are DDS in the same shape).
			var Crest = load("res://ui/crest.gd")
			var icons := ["res://ui/icons/weapon_arcana_mace_i00.png", "res://ui/icons/etc_crystal_white_i00.png",
				"res://ui/icons/shield_buckler_i00.png", "res://ui/icons/etc_adena_i00.png"]
			var looks := [["Lionheart", "Knights of Aden", 0x20000 | 0x4000, 250, 0], ["Varka", "Ketra Raiders", 0x200 | 0x400 | 0x1000, -40, 0],
				["Pupil", "Aden Academy", 0, 10, -1], ["Warden", "Giran Guard", 0x8000, 900, 0]]
			if player != null and camera != null:
				var fwd := -camera.global_basis.z
				fwd.y = 0.0
				fwd = fwd.normalized()
				var right := fwd.cross(Vector3.UP).normalized()
				for i in looks.size():
					var l: Array = looks[i]
					var cid := 700500 + i
					var img := Image.new()
					if img.load_png_from_buffer(FileAccess.get_file_as_bytes(icons[i])) == OK:
						ClanCache.on_crest("c", {"id": 9000 + i, "data": Crest.encode(img, 16, 12, 16, 16)})
						ClanCache.on_crest("a", {"id": 9100, "data": Crest.encode(img, 8, 12, 8, 16)})
					ClanCache.on_pledge_info({"clan_id": cid, "name": l[1], "ally": "Aden Alliance" if i < 2 else ""})
					var at := _world_to_l2(player.global_position + fwd * 170.0 + right * (float(i) - 1.5) * 60.0)
					var paper := []
					paper.resize(26)
					paper.fill(0)
					_on_world("char", {"x": int(at.x), "y": int(at.y), "z": int(at.z), "object_id": 700400 + i,
						"name": l[0], "race": i % 3, "female": i % 2 == 1, "base_class": 0, "class_id": 0,
						"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
						"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 0,
						"clan_id": cid, "crest": 9000 + i, "ally_id": 700500 if i < 2 else 0, "ally_crest": 9100 if i < 2 else 0,
						"clan_rep": l[3], "pledge_type": l[4], "running": true,
						"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0})
					ClanCache.clans[cid]["ally_id"] = 700500 if i < 2 else 0
					_on_world("relation", {"list": [{"object_id": 700400 + i, "relation": l[2], "attackable": false, "karma": 0, "pvp_flag": 0}]})
				for dt in [3.0, 6.0, 9.0, 12.0]:
					get_tree().create_timer(dt).timeout.connect(func() -> void:
						var rec: Dictionary = _net_objects.get(700400, {})
						if not rec.is_empty() and rec.get("node") != null and target.is_empty():
							_set_target(rec)
							_plates.target_open = true)
		"cr_setup", "cr_list", "cr_buy":
			# The workshop: "cr_setup" = the real one (action 51 after the
			# recipe is known) with a fee pad answered; the customer views as
			# a workshop's packets would open them.
			var nt: Node = get_node("/root/Net")
			var cw = _plates.craft
			if str(_args["tier2-test"]) == "cr_setup":
				nt.send_action_use(51)
				get_tree().create_timer(2.0).timeout.connect(func() -> void:
					if cw.mode == "setup" and not cw.book.is_empty():
						cw.amount_ok({"id": int(cw.book[0])}, 15000)
						cw.sel = 0)
			else:
				var offers := [[686, 1500], [150, 20000], [300, 45000], [18, 800]]
				_on_world("craft", {"what": "sell_list", "oid": _my_id, "mp": 1200, "max_mp": 1772, "adena": 350000, "list": offers})
				cw.crafter_name = "Crafter"
				if str(_args["tier2-test"]) == "cr_buy":
					_on_world("craft", {"what": "shop_info", "oid": _my_id, "id": 686, "mp": 1200, "max_mp": 1772, "result": -1})
					cw.crafter_name = "Crafter"
		"cr_book", "cr_learn", "cr_make", "cr_made":
			# Crafting on the test server: Common Craft + Create Common Item,
			# the Lesser Healing Potion recipe (6926 -> list 686) and its
			# materials; "cr_learn" = the recipe confirm, "cr_book" = learned +
			# the book, "cr_make" = its make window, "cr_made" = one craft.
			var nt: Node = get_node("/root/Net")
			var st := str(_args["tier2-test"])
			nt.send_admin("setskill 1322 1")
			nt.send_admin("setskill 1320 1")
			nt.send_admin("create_item 6926 1")
			nt.send_admin("create_item 6908 10")
			get_tree().create_timer(2.0).timeout.connect(func() -> void:
				_plates.npc_html.open = false
				for oid in inventory:
					if int(inventory[oid]["item_id"]) == 6926:
						if st == "cr_learn":
							_plates.inv_wnd.open = true
							_plates.inv_wnd.ask_recipe = func(o: int) -> void:
								_plates.confirm.on_expire = _confirm_answer
								_plates.confirm.push(_plates.chat.sys_text({"id": 798, "params": []}), -1.0, "use_recipe", {"oid": o})
							_plates.inv_wnd.selected = int(oid)
							_plates.inv_wnd._tap_at = Time.get_ticks_msec()
							_plates.inv_wnd.tap_item(int(oid), inventory, nt, me)
						else:
							nt.send_use_item(int(oid))
						break)
			if st != "cr_learn":
				get_tree().create_timer(3.5).timeout.connect(func() -> void:
					nt.send_skill(1322))
			if st == "cr_make" or st == "cr_made":
				get_tree().create_timer(5.0).timeout.connect(func() -> void:
					nt.send_craft_int(0xB7, 686))
			if st == "cr_made":
				get_tree().create_timer(6.5).timeout.connect(func() -> void:
					_plates.craft.act({"id": "create"}))
		"rf_pick", "rf_ready", "rf_real", "rf_cancel":
			# Augmenting on the test server: the window as the NPC opens it
			# (the server keeps no window state), then the real steps - an
			# Arcana Mace, a top Life Stone (lv 9), 25 Gemstone C, Augment.
			var nt: Node = get_node("/root/Net")
			var st := str(_args["tier2-test"])
			var rw = _plates.refine
			if st == "rf_cancel":
				_on_world("refine", {"what": 0x52})
				get_tree().create_timer(1.0).timeout.connect(func() -> void:
					var c: Array = rw.candidates()
					if not c.is_empty():
						rw.act({"id": "pick", "oid": int(c[0]["object_id"])}))
			else:
				nt.send_admin("create_item 8762 1")
				nt.send_admin("create_item 2131 25")
				get_tree().create_timer(2.0).timeout.connect(func() -> void:
					_plates.npc_html.open = false
					_on_world("refine", {"what": 0x51}))
				if st != "rf_pick":
					get_tree().create_timer(3.0).timeout.connect(func() -> void:
						for it in rw.candidates():
							if int(it["item_id"]) == 6579 and not it.get("equipped", false):
								rw.act({"id": "pick", "oid": int(it["object_id"])})
								break)
					get_tree().create_timer(4.5).timeout.connect(func() -> void:
						for it in rw.candidates():
							if int(it["item_id"]) == 8762:
								rw.act({"id": "pick", "oid": int(it["object_id"])})
								break)
				if st == "rf_real":
					get_tree().create_timer(6.5).timeout.connect(func() -> void:
						rw.act({"id": "go"}))
		"attr_bar":
			# The 2 s bar, shown from a stone window as FE:62 would open it.
			_on_world("attr", {"what": "show", "stone": 9546, "element": 0, "max": 3})
			var aw = _plates.attr
			for it in aw.candidates():
				if aw.possible(it) == 0:
					aw.act({"id": "item", "oid": int(it["object_id"])})
					break
			aw.progress_at = Time.get_ticks_msec()
			aw.hold = 0.6                                       # frozen for the shot
		"attr_real", "attr_run", "attr_remove":
			# Attribute stones on the test server: a Fire Stone is created and
			# used ("attr_real" = the list), the first S weapon chosen and
			# confirmed ("attr_run" = the 2 s bar); "attr_remove" = the
			# removal window as FE:74 would list an attributed weapon.
			var nt: Node = get_node("/root/Net")
			var st := str(_args["tier2-test"])
			if st != "attr_remove":
				nt.send_admin("create_item 9546 3")
				get_tree().create_timer(2.0).timeout.connect(func() -> void:
					_plates.npc_html.open = false
					for oid in inventory:
						if int(inventory[oid]["item_id"]) == 9546:
							nt.send_use_item(int(oid))
							break)
				if st == "attr_run":
					get_tree().create_timer(3.5).timeout.connect(func() -> void:
						var aw = _plates.attr
						for it in aw.candidates():
							if int(it.get("type2", 5)) == 0 and aw.possible(it) == 0:
								aw.act({"id": "item", "oid": int(it["object_id"])})
								aw.act({"id": "ok"})
								break)
			else:
				var list := []
				for oid in inventory:
					var it: Dictionary = inventory[oid]
					if int(it.get("atk_attr_power", 0)) > 0 or (it.get("def_attr", []) as Array).any(func(v): return int(v) > 0):
						list.append([int(oid), 50000])
				if list.is_empty():
					# Nothing attributed on the test character: a display-only
					# weapon (Fire) and armour (two resistances).
					inventory[990010] = {"object_id": 990010, "item_id": 6579, "count": 1, "type2": 0, "enchant": 4,
						"atk_attr": 0, "atk_attr_power": 170, "def_attr": [0, 0, 0, 0, 0, 0], "body": 0x4000}
					inventory[990011] = {"object_id": 990011, "item_id": 6373, "count": 1, "type2": 1, "enchant": 0,
						"atk_attr": -2, "atk_attr_power": 0, "def_attr": [0, 90, 0, 36, 0, 0], "body": 0x400}
					list = [[990010, 50000], [990011, 40000]]
				_on_world("attr", {"what": "remove_list", "items": list})
				if not list.is_empty():
					_plates.attr.act({"id": "item", "oid": int(list[list.size() - 1][0])})
					_plates.attr.act({"id": "row", "i": 1})
		"ps_real", "ps_real_buy":
			# The real server: the store action opens our editor (0xA0 / 0xBD
			# through the parser); the shot is taken, then Abort quits it.
			get_node("/root/Net").send_action_use(10 if str(_args["tier2-test"]) == "ps_real" else 28)
			get_tree().create_timer(9.0).timeout.connect(func() -> void:
				print("[tier2] store open=%s mode=%s top=%d bot=%d" % [_plates.pstore.open, _plates.pstore.mode,
					_plates.pstore.top.size(), _plates.pstore.bot.size()])
				_plates.pstore.close(get_node("/root/Net"), true))
		"wh_deposit", "wh_withdraw", "freight", "freight_pick":
			# The warehouse windows as if the server opened them.
			var what := str(_args["tier2-test"])
			var mine := []
			for oid in inventory:
				var it: Dictionary = inventory[oid]
				if not it.get("equipped", false) and int(it.get("type2", 5)) != 3:
					mine.append(it.duplicate())
			var stored := []
			var k := 0
			for id in [57, 1463, 1864, 1865, 1866, 1868, 1871, 1878, 6579, 5577, 9447, 1785]:
				k += 1
				stored.append({"object_id": 800000 + k, "item_id": id, "count": [3000000, 5000, 120, 88, 40, 250, 64, 30, 1, 3, 1, 900][k - 1],
					"type2": 0 if id in [6579, 9447] else 5, "enchant": 7 if id == 6579 else 0, "equipped": false})
			var wh = _plates.warehouse
			_on_world("warehouse", {"what": "max", "d": {"inventory": 250, "warehouse": 120, "clan_warehouse": 200}})
			match what:
				"wh_deposit":
					_on_world("warehouse", {"what": "deposit", "d": {"type": 1, "adena": _inventory_adena(), "items": mine}})
					if wh.top.size() > 1:
						wh.move_down(0, 1)
				"wh_withdraw":
					_on_world("warehouse", {"what": "withdraw", "d": {"type": 4, "adena": _inventory_adena(), "items": stored}})
					wh.move_down(8, 1)
					wh.move_down(1, 2000)
					wh.sel = {"grid": "top", "i": 0}
				"freight_pick":
					_on_world("warehouse", {"what": "freight_to", "d": {"chars": [[268480001, "Mobtwin"], [268480002, "AltCrafter"], [268480003, "Seller"]]}})
					wh.pick = 1
				"freight":
					_on_world("warehouse", {"what": "freight_items", "d": {"target": 268480002, "adena": maxi(_inventory_adena(), 25000), "items": stored.slice(1, 7)}})
					wh.move_down(0, 1000)
					wh.sel = {"grid": "top", "i": 1}

		"trash", "trash_stack", "crystal":
			# The inventory open, an item selected, the trash can pressed:
			# "trash" a single item, "trash_stack" a stack (number pad),
			# "crystal" a graded item as a crystallizer (skill 248 given).
			var want := str(_args["tier2-test"])
			if not _plates.inv_wnd.open:
				_menu_button("inventory")
			if want == "crystal":
				_plates.shortcuts.skills[CRYSTALLIZE_SKILL] = {"level": 1, "passive": false, "disabled": false}
			var pick := -1
			for oid in inventory:
				var it: Dictionary = inventory[oid]
				var info: Array = _plates.inv_wnd.item_info(int(it["item_id"]))
				var n := int(it.get("count", 1))
				if int(it.get("type2", 5)) == 3 or it.get("equipped", false) or int(it["item_id"]) == 57:
					continue
				if want == "trash_stack" and n > 1 or want == "trash" and n == 1 						or want == "crystal" and n == 1 and str(info[3]) in ["w", "a"] and int(info[4]) > 0:
					pick = int(oid)
					break
			if pick < 0 and want == "crystal":
				# No graded item on the test character: a display-only one.
				pick = 990001
				inventory[pick] = {"object_id": pick, "item_id": 6579, "count": 1, "type2": 0,
					"equipped": false, "enchant": 0}
			if pick < 0:
				print("[tier2] no item for %s" % want)
				return
			_plates.inv_wnd.selected = pick
			get_tree().create_timer(1.0).timeout.connect(_trash_selected)


func _pstore_test(what: String) -> void:
	var ps = _plates.pstore
	var mine := []
	for oid in inventory:
		var it: Dictionary = inventory[oid]
		if not it.get("equipped", false) and int(it.get("type2", 5)) != 3 and int(it["item_id"]) != 57:
			mine.append({"it": it.duplicate(), "default": 2000})
	var goods := []
	var k := 0
	for g in [[1463, 5000, 12], [6579, 1, 45000000], [1864, 300, 150], [9447, 1, 98000000], [1785, 900, 40], [5577, 3, 600000]]:
		k += 1
		goods.append({"it": {"object_id": 810000 + k, "item_id": g[0], "count": g[1], "type2": 0, "enchant": 6 if g[0] == 6579 else 0},
			"price": g[2], "default": g[2] * 2})
	_on_world("pstore_max", {"private_sell": 4, "private_buy": 5})
	match what:
		"ps_sell_list", "ps_price", "ps_warn":
			_on_world("pstore", {"mode": "sell_list", "d": {"oid": _my_id, "package": false, "adena": _inventory_adena(),
				"top": mine, "bot": [{"it": goods[1]["it"], "count": 1, "price": 45000000, "default": 90000000}]}})
			if what == "ps_price":
				_pstore_follow(ps.act({"id": "cell", "grid": "top", "i": 0}, get_node("/root/Net")))
				_pstore_follow(ps.act({"id": "cell", "grid": "top", "i": 0}, get_node("/root/Net")))
			elif what == "ps_warn":
				ps.amount_ok({"step": "price", "i": 0}, 99, get_node("/root/Net"))
		"ps_buy_list":
			_on_world("pstore", {"mode": "buy_list", "d": {"oid": _my_id, "adena": maxi(_inventory_adena(), 2000000), "top": mine,
				"bot": [{"it": goods[0]["it"], "count": 10000, "price": 10, "default": 24}]}})
		"ps_buy", "ps_package":
			_on_world("pstore", {"mode": "buy", "d": {"oid": 810100, "package": what == "ps_package", "adena": 150000000,
				"top": goods, "bot": []}})
			ps.owner_name = "Tradesman"
			if what == "ps_package":
				ps.act({"id": "cell", "grid": "top", "i": 0}, get_node("/root/Net"))
				ps.act({"id": "cell", "grid": "top", "i": 0}, get_node("/root/Net"))
			else:
				ps.move_down(0, 2000)
				ps.move_down(0, 1)
				ps.sel = {"grid": "top", "i": 1}
		"ps_sell":
			var wishes := []
			var w := 0
			for oid in inventory:
				var it: Dictionary = inventory[oid]
				if int(it.get("type2", 5)) == 3 or it.get("equipped", false):
					continue
				w += 1
				wishes.append({"it": it.duplicate(), "price": 1500, "default": 2000, "want": 20})
			wishes.append({"it": {"object_id": 0, "item_id": 6579, "count": 0, "type2": 0}, "price": 40000000, "default": 90000000, "want": 1})
			_on_world("pstore", {"mode": "sell", "d": {"oid": 810101, "adena": _inventory_adena(), "top": wishes, "bot": []}})
			ps.owner_name = "Collector"
			ps.sel = {"grid": "top", "i": 0}
		"ps_signs":
			# Sellers in front of us: a sell, a buy, a package and a craft sign.
			if player != null and camera != null:
				var fwd := -camera.global_basis.z
				fwd.y = 0.0
				fwd = fwd.normalized()
				var right := fwd.cross(Vector3.UP).normalized()
				var looks := [["Weaponsmith", 1, "WTS Arcana Mace +6 cheap"], ["Hoarder", 3, "WTB Soul Ore 40a"],
					["Bundle", 8, "Full package, all mats"], ["Crafter", 5, "Craft SA Ores 100%"]]
				for i in looks.size():
					var l: Array = looks[i]
					var at := _world_to_l2(player.global_position + fwd * 170.0 + right * (float(i) - 1.5) * 60.0)
					var paper := []
					paper.resize(26)
					paper.fill(0)
					_on_world("store_msg", {"oid": 700300 + i, "kind": l[1], "text": l[2]})
					_on_world("char", {"x": int(at.x), "y": int(at.y), "z": int(at.z), "object_id": 700300 + i,
						"name": l[0], "race": i % 3, "female": i % 2 == 1, "base_class": 0, "class_id": 0,
						"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
						"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 0,
						"store": l[1], "sitting": true, "running": true,
						"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0})


func _tier1_test() -> void:
	match str(_args["tier1-test"]):
		"death":
			_on_world("die", {"object_id": _my_id, "village": true, "hall": true, "castle": true, "hq": false,
				"sweepable": false, "fixed": true, "fort": true})
		"confirm":
			_on_world("confirm", {"id": 1510, "params": [[0, "Elrond"], [1, 125000]], "time": 120000, "requester": 5})
			_on_world("confirm", {"id": 1842, "params": [[0, "Thora"], [0, "Giran"]], "time": 120000, "requester": 6})
		"trade":
			var its := []
			for oid in inventory:
				var it: Dictionary = inventory[oid]
				if not bool(it.get("equipped", false)) and int(it.get("type2", 5)) != 3:
					its.append(it.duplicate())
			_on_world("trade", {"what": "start", "d": {"partner": 0, "items": its}})
			_plates.trade.partner_name = "Elrond"
			if its.size() > 1:
				var give: Dictionary = its[0].duplicate()
				give["count"] = 1
				_on_world("trade", {"what": "own", "d": {"item": give}})
			for x in [[57, 250000], [1463, 400], [6364, 1]]:
				_on_world("trade", {"what": "other", "d": {"item": {"object_id": 9000 + x[0], "item_id": x[0],
					"count": x[1], "type2": 0 if x[1] == 1 else 5, "body": 1 if x[1] == 1 else 0, "enchant": 7 if x[1] == 1 else 0}}})
			_on_world("trade", {"what": "other_ok", "d": {}})
			_plates.trade.sel = {"grid": "theirs", "i": 2}
		"tradeask":
			_net_objects[777] = {"name": "Elrond"}
			_on_world("trade", {"what": "ask", "d": {"oid": 777}})
			_plates.confirm.queue[0]["until"] = Time.get_ticks_msec() + 120000
			_plates.confirm.queue[0]["total"] = 120.0
		"duelask":
			_on_world("duel", {"what": "ask", "d": {"name": "Elrond", "party": 0}})
			_plates.confirm.queue[0]["until"] = Time.get_ticks_msec() + 120000
			_plates.confirm.queue[0]["total"] = 120.0
		"duel":
			# An opponent in front of us (red), ourselves blue, the HP window.
			if player != null and camera != null:
				var fwd := -camera.global_basis.z
				fwd.y = 0.0
				fwd = fwd.normalized()
				var l2 := _world_to_l2(player.global_position + fwd * 220.0)
				var paper := []
				paper.resize(26)
				paper.fill(0)
				_on_world("char", {"x": int(l2.x), "y": int(l2.y), "z": int(l2.z), "object_id": 700100,
					"name": "Elrond", "race": 1, "female": false, "base_class": 97, "class_id": 97,
					"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
					"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 2,
					"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0})
			_set_team(_my_id, 1)
			_on_world("duel", {"what": "ready", "d": {"party": 0}})
			_on_world("duel", {"what": "info", "d": {"name": "Elrond", "oid": 700100, "class_id": 97, "level": 78,
				"hp": 2600, "max_hp": 4000, "mp": 1300, "max_mp": 1500, "cp": 800, "max_cp": 3000}})
		"status", "stealth":
			# Players in front of us wearing states (stun, sleep, poison, fear,
			# sitting, dead), our status icons, a potion buff, a cast bar.
			if player != null and camera != null:
				var fwd := -camera.global_basis.z
				fwd.y = 0.0
				fwd = fwd.normalized()
				var right := fwd.cross(Vector3.UP).normalized()
				var looks := [["Stunned", 0x40, false, false], ["Asleep", 0x80, false, false],
					["Poisoned", 0x2, false, false], ["Afraid", 0x80000000, false, false],
					["Sitting", 0, true, false], ["Dead", 0, false, true]]
				for i in looks.size():
					var l: Array = looks[i]
					var l2 := _world_to_l2(player.global_position + fwd * 150.0 + right * (float(i) - 2.5) * 45.0)
					var paper := []
					paper.resize(26)
					paper.fill(0)
					_on_world("char", {"x": int(l2.x), "y": int(l2.y), "z": int(l2.z), "object_id": 700200 + i,
						"name": l[0], "race": 0, "female": i % 2 == 1, "base_class": 0, "class_id": 0,
						"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": "",
						"pvp_flag": 0, "karma": 0, "name_color": 0xFFFFFF, "title_color": 0xECF9A2, "team": 0,
						"ave": l[1], "sitting": l[2], "dead": l[3], "running": true,
						"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0})
			_on_world("etc_status", {"charges": 5, "weight": 2, "chat_block": 0, "danger": 0, "wgrade": 1,
				"agrade": 0, "charm": 1, "death": 3, "souls": 0})
			_on_world("short_buff", {"skill": 2031, "level": 1, "time": 15})
			_on_world("gauge", {"object_id": _my_id, "color": 0, "current": 60000, "max": 60000})
			if str(_args["tier1-test"]) == "stealth":
				# Again later: the server's own UserInfo (no Hide) undoes it.
				for dt in [0.1, 6.0, 12.0]:
					get_tree().create_timer(dt).timeout.connect(func() -> void:
						_set_ave(_my_id, STEALTH, 0))
		"pets":
			_args["party-test"] = "4"
			_party_test()
			var pw = _plates.party
			pw.leader = _my_id
			pw.on_event("pet", {"owner": 900, "object_id": 950, "name": "Wolf", "hp": 800, "max_hp": 1000,
				"mp": 200, "max_mp": 400, "level": 55})
			pw.on_event("pet", {"owner": 902, "object_id": 951, "name": "Kat", "hp": 300, "max_hp": 1200,
				"mp": 500, "max_mp": 500, "level": 70})
			target = {"object_id": 901}
			pw.target_id = 901
			pw.menu = 1
			pw.loot_menu = true


func _name_test() -> void:
	# Made-up players in front of the camera, sent through the CharInfo
	# path, each wearing one name rule.
	var looks := [
		{"name": "RedName", "title": "Player Killer", "karma": 1440, "pvp": 0, "nc": 0xFFFFFF, "tc": 0xECF9A2, "cls": 2},
		{"name": "Flagged", "title": "In PvP", "karma": 0, "pvp": 1, "nc": 0xFFFFFF, "tc": 0xECF9A2, "cls": 12},
		{"name": "Master", "title": "Administrator", "karma": 0, "pvp": 0, "nc": 0x00CCFF, "tc": 0x00CCFF, "cls": 97},
		{"name": "Normal", "title": "Knights of Aden", "karma": 0, "pvp": 0, "nc": 0xFFFFFF, "tc": 0xECF9A2, "cls": 88},
		{"name": "Custom", "title": "Custom colours", "karma": 0, "pvp": 0, "nc": 0x00A5FF, "tc": 0x7FFF7F, "cls": 49}]
	if player == null or camera == null:
		return
	var fwd := -camera.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var right := fwd.cross(Vector3.UP).normalized()
	for i in looks.size():
		var l: Dictionary = looks[i]
		var at := player.global_position + fwd * 260.0 + right * (float(i) - 2.0) * 70.0
		var l2 := _world_to_l2(at)
		var paper := []
		paper.resize(26)
		paper.fill(0)
		_on_world("char", {"x": int(l2.x), "y": int(l2.y), "z": int(l2.z), "object_id": 700000 + i,
			"name": l["name"], "race": 0, "female": i % 2 == 1, "base_class": int(l["cls"]), "class_id": int(l["cls"]),
			"paperdoll": paper, "hair_style": 0, "hair_color": 0, "face": 0, "title": l["title"],
			"pvp_flag": l["pvp"], "karma": l["karma"], "name_color": l["nc"], "title_color": l["tc"],
			"run_speed": 120, "walk_speed": 80, "move_mul": 1.0, "patk_spd": 300, "radius": 8.0, "height": 23.0})
	me["pvp_flag"] = 1
	me["title"] = "Tester"


func _shop_test() -> void:
	var goods := []
	for x in [[1835, 0, 7], [3947, 0, 15], [1060, 0, 60], [736, 0, 400], [1539, 0, 330], [2509, 0, 50],
			[1, 0, 1000], [2, 0, 5000], [68, 0, 41300], [124, 5, 6200000], [2376, 0, 1400000], [8, 0, 12600]]:
		goods.append({"it": {"object_id": x[0], "item_id": x[0], "count": x[1], "type2": 5, "enchant": 0},
			"price": x[2]})
	_on_world("shop", {"what": "buy", "d": {"adena": maxi(_inventory_adena(), 50000000), "list_id": 1, "items": goods}})
	var sell := []
	for oid in inventory:
		var it: Dictionary = inventory[oid]
		if int(it["item_id"]) != 57 and not bool(it.get("equipped", false)) and int(it.get("type2", 5)) != 3:
			sell.append({"it": it.duplicate(), "price": 25})
	_on_world("shop", {"what": "sell", "d": {"sell": sell, "refund": [], "done": 0}})
	var sw = _plates.shop
	sw.move_down(0, 500)
	sw.move_down(2, 20)
	sw.move_down(8, 1)
	if str(_args["shop-test"]) == "sell":
		sw.act({"id": "tab", "i": 1}, null)
		sw.move_down(0, 1)
	sw.sel = {"grid": "top", "i": 3}
	if str(_args["shop-test"]) == "amount":
		sw.sel = {"grid": "top", "i": 1}
		var res: Dictionary = sw.act({"id": "cell", "grid": "top", "i": 1}, null)
		var am: Dictionary = res.get("amount", {})
		if not am.is_empty():
			_plates.amount.open(str(am["title"]), int(am["most"]), {"shop": am["shop"]}, int(am["first"]), "Store")
			# --amount-keys=d1,d2,bs: number pad keys pressed (desktop checks).
			for k in str(_args.get("amount-keys", "")).split(",", false):
				_plates.amount.press(k)


func _inventory_adena() -> int:
	for oid in inventory:
		if int(inventory[oid]["item_id"]) == 57:
			return int(inventory[oid]["count"])
	return 0


func _multisell_test() -> void:
	var entries := []
	var goods := [[6364, 1], [6365, 1], [6366, 1], [6367, 1], [6368, 1], [6369, 1], [6370, 1], [6371, 1],
		[6372, 1], [6579, 1], [6580, 1], [7575, 1], [1460, 100], [1461, 50], [1462, 20], [8762, 1]]
	for i in goods.size():
		var g: Array = goods[i]
		entries.append({"id": (i + 1) * 100000, "stackable": int(g[1]) > 1,
			"products": [{"item_id": g[0], "count": g[1], "body": 1 if int(g[1]) == 1 else 0, "type2": 0 if int(g[1]) == 1 else 5,
				"enchant": 0}],
			"ingredients": [{"item_id": 57, "count": 11000000 + i * 1000000, "enchant": 0},
				{"item_id": 1460, "count": 40, "enchant": 0}, {"item_id": 5575, "count": 2, "enchant": 0}]})
	_on_world("multisell", {"list_id": 7, "page": 1, "finished": 1, "entries": entries})
	_plates.multisell.sel = 0
	if str(_args["multisell-test"]) == "stack":
		_plates.multisell.sel = 12
		_plates.multisell.amount = 3


func _party_test() -> void:
	var pw = _plates.party
	var what := str(_args["party-test"])
	var n := int(what) if what.is_valid_int() and int(what) > 1 else 3
	if what == "small":
		n = 8
	var people := [["Elrond", 97, 78, 0.9, 0.6], ["Thora", 114, 81, 0.35, 0.8], ["Kaelis", 92, 62, 1.0, 0.2],
		["Isil", 101, 70, 0.0, 0.0], ["Brakk", 46, 66, 0.7, 0.5], ["Lyra", 21, 49, 0.55, 0.9],
		["Varn", 88, 55, 0.8, 0.3], ["Garrick", 91, 80, 0.15, 0.7]]
	var ms := []
	for i in mini(n, people.size()):
		var p: Array = people[i]
		ms.append({"oid": 900 + i, "name": p[0], "class_id": p[1], "level": p[2],
			"cp": int(3000 * float(p[3])), "max_cp": 3000, "hp": int(4000 * float(p[3])), "max_hp": 4000,
			"mp": int(1500 * float(p[4])), "max_mp": 1500})
	pw.on_event("all", {"leader": 900, "loot": 0, "members": ms})
	pw.on_event("spelled", {"oid": 900, "list": [{"skill": 1204, "level": 2, "time": 900},
		{"skill": 1062, "level": 2, "time": 900}, {"skill": 1040, "level": 3, "time": 900},
		{"skill": 264, "level": 1, "time": 100}, {"skill": 1323, "level": 1, "time": 3000}]})
	pw.on_event("spelled", {"oid": 901, "list": [{"skill": 1068, "level": 3, "time": 900},
		{"skill": 1035, "level": 4, "time": 900}]})
	if what == "menu":
		# We lead: the leader's menu (Make Leader / Dismiss / Leave Party).
		pw.leader = _my_id
		target = {"object_id": 901}
		pw.target_id = 901
		pw.menu = 1


func _clan_test() -> void:
	var cw = _plates.clan
	var myname := str(me.get("name", "Me"))
	me["clan_id"] = 500001
	me["relation"] = 0x40
	cw.on_event("all", {"clan_id": 500001, "name": "Mobiletest", "leader": myname, "level": 5,
		"castle": 7, "hall": 0, "fort": 0, "rank": 12, "rep": 1500, "war": true, "members": [
			{"name": myname, "level": 85, "class_id": 103, "oid": 1, "sponsor": false},
			{"name": "Mob11299", "level": 40, "class_id": 1, "oid": 0, "sponsor": false},
			{"name": "Elrond", "level": 78, "class_id": 97, "oid": 5, "sponsor": false},
			{"name": "Kaelis", "level": 62, "class_id": 92, "oid": 0, "sponsor": false},
			{"name": "Thora", "level": 81, "class_id": 114, "oid": 6, "sponsor": false},
			{"name": "Varn", "level": 55, "class_id": 88, "oid": 0, "sponsor": false},
			{"name": "Isil", "level": 70, "class_id": 101, "oid": 7, "sponsor": false},
			{"name": "Brakk", "level": 66, "class_id": 46, "oid": 0, "sponsor": false},
			{"name": "Lyra", "level": 49, "class_id": 21, "oid": 0, "sponsor": false}]})
	cw.on_event("unit", {"type": 100, "name": "Guardians", "captain": "Mob11340"})
	cw.on_event("unit", {"type": -1, "name": "Seedlings", "captain": ""})
	cw.on_event("add", {"type": 100, "name": "Mob11340", "level": 76, "class_id": 90, "oid": 3})
	cw.on_event("add", {"type": -1, "name": "Pip", "level": 22, "class_id": 10, "oid": 4})
	cw.on_event("skills", {"skills": [[370, 3], [371, 3], [372, 2], [373, 3], [374, 1]], "sub": [[100, 611, 1]]})
	cw.open = true
	var what := str(_args["clan-test"])
	match what:
		"member":
			cw.sel = "Elrond"
			cw.page = "member"
			cw.on_event("member_info", {"type": 0, "name": "Elrond", "title": "Archmage", "grade": 6,
				"unit": "Mobiletest", "sponsor": ""})
		"title":
			cw.sel = "Elrond"
			cw.page = "member"
			cw.on_event("member_info", {"type": 0, "name": "Elrond", "title": "Archmage", "grade": 6,
				"unit": "Mobiletest", "sponsor": ""})
			cw.sub = "title"
			cw.text = "Stormcaller"
		"privs":
			cw.sel = "Elrond"
			cw.page = "privs"
			cw.on_event("member_privs", {"grade": 6, "name": "Elrond", "privs": (1 << 1) | (1 << 3) | (1 << 11) | (1 << 16)})
		"info":
			cw.page = "info"
			cw.tree_unit = 100
		"ranks":
			cw.page = "ranks"
			cw.on_event("ranks", {"ranks": [[1, 0], [2, 0], [3, 0], [4, 0], [5, 0], [6, 0], [7, 0], [8, 0], [9, 0]]})
		"rank_edit":
			cw.edit_rank = 6
			cw.on_event("rank_privs", {"privs": (1 << 1) | (1 << 2) | (1 << 5) | (1 << 12)})
		"war":
			cw.page = "war"
			cw.on_event("wars", {"tab": 0, "clans": ["Nightfall", "IronOath"]})
		"crest":
			# A sample crest and insignia, made with the upload's own encoder.
			var Crest = load("res://ui/crest.gd")
			var pic := Image.load_from_file("res://ui/l2/l2ui_ch3/bloodhood_icon01.png")
			cw.clan["crest"] = 77
			me["large_crest"] = 78
			cw.on_event("crest", {"id": 77, "data": Crest.encode(pic.get_region(Rect2i(0, 0, 34, 34)), 16, 12, 16, 16)})
			cw.on_event("insignia", {"id": 78, "data": Crest.encode(pic.get_region(Rect2i(0, 0, 34, 34)), 64, 64, 64, 64)})
			cw.page = "crest"
		"apprentice":
			cw.sel = "Elrond"
			cw.page = "member"
			cw.on_event("member_info", {"type": 0, "name": "Elrond", "title": "Archmage", "grade": 6,
				"unit": "Mobiletest", "sponsor": ""})
			cw.on_event("add", {"type": -1, "name": "Wren", "level": 18, "class_id": 25, "oid": 0})
			cw.sub = "apprentice"
			cw.app_pick = "Pip"
		"affiliation":
			cw.sel = "Elrond"
			cw.page = "member"
			cw.on_event("member_info", {"type": 0, "name": "Elrond", "title": "Archmage", "grade": 6,
				"unit": "Mobiletest", "sponsor": ""})
			cw.on_event("add", {"type": 100, "name": "Garrick", "level": 80, "class_id": 91, "oid": 9})
			cw.sub = "unit"
			cw.aff_unit = 100
			cw.combo = "aff_member"
		"invite":
			cw.dialog = {"kind": "invite", "oid": 1}
			cw.combo = "invite"
		"ask":
			cw.on_event("ask_join", {"oid": 1, "s1": "Guardians", "type": 100, "clan": "Mobiletest", "inviter": "Elrond"})
			cw.dialog["until"] = Time.get_ticks_msec() + 120000
		"unit":
			cw.combo = "unit"


## A picture for the clan crest / insignia: the system's file picker (on
## Android the document picker, images only), then clan_wnd.picked().
func _pick_image(kind: String) -> void:
	var done := func(ok: bool, paths: PackedStringArray, _filter: int) -> void:
		if ok and paths.size() > 0:
			_picked_image.call_deferred(kind, paths[0])
	var filters := PackedStringArray(["image/*"]) if OS.get_name() == "Android" \
		else PackedStringArray(["*.png, *.jpg, *.jpeg, *.bmp, *.webp ; Pictures"])
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Choose a picture", "", "", false,
			DisplayServer.FILE_DIALOG_MODE_OPEN_FILE, filters, done)
		return
	var fd := FileDialog.new()
	fd.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.filters = PackedStringArray(["*.png, *.jpg, *.jpeg, *.bmp, *.webp ; Pictures"])
	fd.file_selected.connect(func(path: String) -> void:
		_picked_image(kind, path)
		fd.queue_free())
	fd.canceled.connect(fd.queue_free)
	add_child(fd)
	fd.popup_centered(Vector2i(900, 600))


func _picked_image(kind: String, path: String) -> void:
	var b := FileAccess.get_file_as_bytes(path)
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if b.size() > 8:
		if b[0] == 0x89 and b[1] == 0x50:
			err = img.load_png_from_buffer(b)
		elif b[0] == 0xFF and b[1] == 0xD8:
			err = img.load_jpg_from_buffer(b)
		elif b[0] == 0x42 and b[1] == 0x4D:
			err = img.load_bmp_from_buffer(b)
		elif b[0] == 0x52 and b[1] == 0x49:
			err = img.load_webp_from_buffer(b)
	print("[crest] %s: %d bytes, %s" % [path, b.size(), error_string(err)])
	_plates.clan.picked(kind, img if err == OK else null)


## The clan window's text boxes (war names, titles): an invisible LineEdit
## takes the phone keyboard's typing; the window draws the text.
## What the store window asked for next: the number pad, the keyboard.
func _pstore_follow(res: Dictionary) -> void:
	if res.has("amount"):
		var am: Dictionary = res["amount"]
		_plates.amount.open(str(am["title"]), int(am["most"]), {"ps": am["ps"]}, int(am["first"]), "Private Store")
		_plates.amount.show_all = bool(am.get("all", true))
	if res.has("keyboard"):
		_pstore_type(bool(res["keyboard"]))


## The store's sign typed on the phone keyboard (29 characters at most:
## longer is a punishment on the server).
## A text field for the friend / mail windows on the phone keyboard (one
## hidden LineEdit, re-aimed at whichever field is being typed).
var _text_edit: LineEdit = null
var _text_owner := ""

func _text_field(owner: String, on: bool) -> void:
	if not on:
		if _text_edit != null and _text_edit.has_focus():
			_text_edit.release_focus()
		return
	if _text_edit == null:
		_text_edit = LineEdit.new()
		_text_edit.virtual_keyboard_enabled = true
		_text_edit.modulate = Color(1, 1, 1, 0)
		_text_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_text_edit.position = Vector2(-400, -400)
		_text_edit.size = Vector2(200, 30)
		_text_edit.text_changed.connect(func(t: String) -> void:
			if _text_owner == "friend" and not _plates.friend.input.is_empty():
				_plates.friend.input["text"] = t
			elif _text_owner == "mail":
				_plates.mail.set_field(t)
			elif _text_owner == "macro":
				_plates.macro.set_field(t)
			elif _text_owner.begins_with("rw:") and _plates.rw_window(_text_owner) != null:
				_plates.rw_window(_text_owner).set_field(t))
		_text_edit.text_submitted.connect(func(_t: String) -> void:
			if _text_owner == "macro" and _plates.macro.editing != "":
				# "Next": on to the following field, as the desktop's tab order.
				_plates.macro.next_field()
				_text_field("macro", true)
				return
			_text_edit.release_focus()
			if _text_owner == "mail":
				_plates.mail.editing = "")
		_plates.add_child(_text_edit)
	_text_owner = owner
	if owner == "mail" or owner == "macro" or owner.begins_with("rw:"):
		var tw = _plates.mail if owner == "mail" else (_plates.macro if owner == "macro" else _plates.rw_window(owner))
		_text_edit.max_length = tw.field_max()
		_text_edit.text = tw.field_text()
	else:
		_text_edit.max_length = 16
		_text_edit.text = str(_plates.friend.input.get("text", ""))
	_text_edit.grab_focus()
	_text_edit.caret_column = _text_edit.text.length()


func _mail_setup() -> void:
	var mw = _plates.mail
	mw.net = get_node("/root/Net")
	mw.sys_text = _plates.chat.sys_text
	mw.friends = func() -> Array: return _plates.friend.friend_rows().map(func(f): return str(f["name"]))
	_plates.friend.net = mw.net
	_plates.friend.sys_text = mw.sys_text


var _craft_edit: LineEdit = null

## The workshop's sign typed on the phone keyboard (29 characters).
func _craft_type(on: bool) -> void:
	if not on:
		if _craft_edit != null and _craft_edit.has_focus():
			_craft_edit.release_focus()
		return
	if _craft_edit == null:
		_craft_edit = LineEdit.new()
		_craft_edit.virtual_keyboard_enabled = true
		_craft_edit.modulate = Color(1, 1, 1, 0)
		_craft_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_craft_edit.position = Vector2(-400, -400)
		_craft_edit.size = Vector2(200, 30)
		_craft_edit.max_length = 29
		_craft_edit.text_changed.connect(func(t: String) -> void: _plates.craft.shop_msg = t)
		_craft_edit.text_submitted.connect(func(_t: String) -> void: _craft_edit.release_focus())
		_plates.add_child(_craft_edit)
	_craft_edit.text = _plates.craft.shop_msg
	_craft_edit.grab_focus()
	_craft_edit.caret_column = _craft_edit.text.length()


var _pstore_edit: LineEdit = null

func _pstore_type(on: bool) -> void:
	if not on:
		if _pstore_edit != null and _pstore_edit.has_focus():
			_pstore_edit.release_focus()
		return
	if _pstore_edit == null:
		_pstore_edit = LineEdit.new()
		_pstore_edit.virtual_keyboard_enabled = true
		_pstore_edit.modulate = Color(1, 1, 1, 0)
		_pstore_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_pstore_edit.position = Vector2(-400, -400)
		_pstore_edit.size = Vector2(200, 30)
		_pstore_edit.max_length = 29
		_pstore_edit.text_changed.connect(func(t: String) -> void: _plates.pstore.msg_text = t)
		_pstore_edit.text_submitted.connect(func(_t: String) -> void: _pstore_edit.release_focus())
		_plates.add_child(_pstore_edit)
	_pstore_edit.text = _plates.pstore.msg_text
	_pstore_edit.grab_focus()
	_pstore_edit.caret_column = _pstore_edit.text.length()


var _clan_edit: LineEdit = null

func _clan_type(on: bool) -> void:
	if not on:
		if _clan_edit != null and _clan_edit.has_focus():
			_clan_edit.release_focus()
		return
	if _clan_edit == null:
		_clan_edit = LineEdit.new()
		_clan_edit.virtual_keyboard_enabled = true
		_clan_edit.modulate = Color(1, 1, 1, 0)
		_clan_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_clan_edit.position = Vector2(-400, -400)
		_clan_edit.size = Vector2(200, 30)
		_clan_edit.max_length = 32
		_clan_edit.text_changed.connect(func(t: String) -> void: _plates.clan.text = t)
		_clan_edit.text_submitted.connect(func(_t: String) -> void: _clan_edit.release_focus())
		_plates.add_child(_clan_edit)
	_clan_edit.text = _plates.clan.text
	_clan_edit.grab_focus()
	_clan_edit.caret_column = _clan_edit.text.length()


func _html_stop_typing() -> void:
	if _plates != null:
		_plates.npc_html.typing = ""
		_plates.board.typing = ""
	if _html_edit != null and _html_edit.has_focus():
		_html_edit.release_focus()


## The amount dialog's number box: the phone's number keyboard.
var _amount_edit: LineEdit = null

func _make_amount_edit() -> void:
	_amount_edit = LineEdit.new()
	_amount_edit.virtual_keyboard_enabled = true
	_amount_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER
	_amount_edit.modulate = Color(1, 1, 1, 0)
	_amount_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_amount_edit.position = Vector2(-400, -400)
	_amount_edit.size = Vector2(200, 30)
	_amount_edit.text_changed.connect(func(t: String) -> void: _plates.amount.set_text(t))
	_amount_edit.text_submitted.connect(func(_t: String) -> void: _amount_edit.release_focus())
	_amount_edit.focus_exited.connect(func() -> void: _plates.amount.typing = false)
	_plates.add_child(_amount_edit)


## The chat's text field: a real LineEdit (the phone's keyboard types into
## a focused control) kept invisible - the chat window draws the text.
var _chat_edit: LineEdit = null

func _make_chat_edit() -> void:
	_chat_edit = LineEdit.new()
	_chat_edit.max_length = 125
	_chat_edit.virtual_keyboard_enabled = true
	_chat_edit.modulate = Color(1, 1, 1, 0)
	_chat_edit.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chat_edit.position = Vector2(-400, -400)
	_chat_edit.size = Vector2(300, 30)
	_chat_edit.text_changed.connect(func(t: String) -> void: _plates.chat.input = t)
	_chat_edit.text_submitted.connect(_chat_submit)
	_chat_edit.focus_exited.connect(func() -> void: _plates.chat.focused = false)
	_plates.add_child(_chat_edit)
	_plates.chat.npc_name = func(id: int) -> String:
		return str(_npc_index.get(id, {}).get("name", ""))


func _chat_focus() -> void:
	_plates.chat.focused = true
	_chat_edit.grab_focus()
	_chat_edit.caret_column = _chat_edit.text.length()
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		DisplayServer.virtual_keyboard_show(_chat_edit.text)


## Enter: the prefix picks the channel (ChatWnd.parse), the box keeps the
## tab's prefix and lets go (the keyboard hides).
func _chat_submit(text: String) -> void:
	var net: Node = get_node("/root/Net")
	var p: Array = _plates.chat.parse(text)
	match str(p[0]):
		"say":
			net.send_say(str(p[1]), int(p[2]), str(p[3]))
		"admin":
			net.send_admin(str(p[1]))
		"user_cmd":
			net.send_clan("user_cmd", [int(p[2])])
		"ally":
			_ally_command(str(p[1]), str(p[3]))
		"friend":
			var fa := str(p[3])
			match str(p[1]):
				"friendinvite", "invitefriend":
					if fa != "":
						net.send_friend_invite(fa)
				"frienddel", "deletefriend":
					if fa != "":
						net.send_friend_del(fa)
				"friendlist":
					net.send_friend_list()
				"block":
					if fa != "":
						net.send_block(0, fa)
				"unblock":
					if fa != "":
						net.send_block(1, fa)
				"blocklist":
					net.send_block(2)
				"allblock":
					net.send_block(3)
				"allunblock":
					net.send_block(4)
	var next: String = _plates.chat.tab_prefix()
	_chat_edit.text = next
	_plates.chat.input = next
	_chat_edit.release_focus()
	_plates.chat.focused = false
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		DisplayServer.virtual_keyboard_hide()


## The alliance's chat commands (the desktop has no alliance window):
## /allyinfo, /allyinvite (the target), /allyleave, /allydismiss <clan>,
## /allydissolve - the last three asked first.
func _ally_command(cmd: String, arg: String) -> void:
	var net: Node = get_node("/root/Net")
	match cmd:
		"allyinfo":
			net.send_clan("ally_info")
		"allyinvite":
			if not target.is_empty() and target.has("appearance"):
				net.send_clan("ally_invite", [int(target.get("object_id", 0))])
		"allyleave":
			_plates.confirm.push(_plates.chat.sys_text({"id": 512, "params": []}), -1.0, "ally_cmd", {"cmd": "ally_leave"})
		"allydismiss":
			if arg != "":
				_plates.confirm.push(_plates.chat.sys_text({"id": 1251, "params": []}), -1.0, "ally_cmd",
					{"cmd": "ally_dismiss", "arg": arg})
		"allydissolve":
			_plates.confirm.push(_plates.chat.sys_text({"id": 514, "params": []}), -1.0, "ally_cmd", {"cmd": "ally_dissolve"})
	_plates.confirm.on_expire = _confirm_answer


## A MenuWnd button. Character opens / closes the Status window; the other
## windows are not built yet, so those only show the press.
func _menu_button(which: String) -> void:
	var win = _plates.win
	win.press(which)
	UIKit.play("InterfaceSound/click_01", -8.0)
	if which != "system":
		_plates.system_menu = false
	match which:
		"system":
			_plates.system_menu = not _plates.system_menu
		"board":
			_system_menu("bbs")
		"map":
			_map_toggle()
		"character":
			# The main server's Character Status (StatusBoard, the desktop's
			# Alt+T replacement); the retail window if it is missing.
			var cs: RefCounted = _plates.rw_window("charstatus")
			if cs == null:
				win.status_open = not win.status_open
			elif cs.open:
				cs.close()
			else:
				cs.open_from_menu()
				_plates.raise("rw:charstatus")
		"inventory":
			_plates.inv_wnd.open = not _plates.inv_wnd.open
		"action":
			_plates.actions.open = not _plates.actions.open
		"clan":
			var cw = _plates.clan
			cw.open = not cw.open
			if not cw.open:
				cw.page = ""
			elif _online and int(me.get("clan_id", 0)) > 0:
				# A refresh: the list, the units, their members (docs_clan_spec 2.4).
				get_node("/root/Net").send_clan("member_list")
		"quest":
			var qw = _plates.quest
			qw.open = not qw.open
			qw.mark_id = -1
			# The desktop asks for the list on every open (OnShow).
			if qw.open and _online:
				get_node("/root/Net").send_quest_list()
		"skill":
			var sw = _plates.skill_wnd
			sw.open = not sw.open
			# The desktop asks for the list on every open (OnShow).
			if sw.open and _online:
				get_node("/root/Net").send_skill_list()


# ------------------------------------------------------------------ tiles
#
# A tile is everything the converter wrote for one 32768-unit map square:
# the .glb (meshes, BSP, doors), the terrain folder, the lights and the
# bake, plus the NPC manifest. _load_tile builds one in stages, yielding a
# frame between stages so a tile streaming in while walking costs a few
# short hitches rather than one long one; the first tile drives the
# loading bar instead. _stream_tiles keeps the tiles around the character
# loaded and drops the ones left behind.

func _tile_key_at(world_pos: Vector3) -> String:
	return "%d_%d" % [floori(world_pos.x / TILE_UNITS) + 20,
		floori(world_pos.z / TILE_UNITS) + 18]


## World-space XZ rectangle of a tile key.
func _tile_rect(key: String) -> Rect2:
	var parts := key.split("_")
	var tx := int(parts[0]) - 20
	var ty := int(parts[1]) - 18
	return Rect2(tx * TILE_UNITS, ty * TILE_UNITS, TILE_UNITS, TILE_UNITS)


func _tile_path(key: String) -> String:
	return _world_dir.path_join(key + ".glb")


func _tile_exists(key: String) -> bool:
	var path := _tile_path(key)
	var content := get_node_or_null("/root/Content")
	return FileAccess.file_exists(path) or _imported_twin(path) != "" or \
		(content != null and content.has_tile(key))


## Yield between stages: drive the loading bar for the first tile, give a
## frame to the game for a streamed one.
func _stage(initial: bool, fraction: float, text: String) -> void:
	_mark(text)
	_stream_frac = fraction
	if initial:
		await _progress(fraction, text)
	else:
		await get_tree().process_frame
	_budget_at = Time.get_ticks_msec()


## Yield only once this frame's share of loading work is spent. Called from
## inside the long loops; see LOAD_BUDGET_MS.
func _budget(initial: bool, fraction := -1.0, text := "") -> void:
	# Behind the login screen (lobby preload) even the first load is sliced.
	var limit := INITIAL_BUDGET_MS if initial and _fixed_slice <= 0.0 else _slice_ms()
	var spent := Time.get_ticks_msec() - _budget_at
	if spent < limit:
		return
	_load_ms += spent
	if initial and fraction >= 0.0:
		await _progress(fraction, text)
	else:
		await get_tree().process_frame
	_budget_at = Time.get_ticks_msec()


## Quiet time before the next tile starts. It grows on a slow device, where
## the arrival of a tile costs more and the player needs the frames more.
func _stream_gap() -> int:
	return STREAM_GAP_MS + int(_frame_ms * 20.0)


## This frame's share for the loader: what is left of a 30 fps frame, or a
## fixed share of the frame if it is already slower than that.
func _slice_ms() -> float:
	if _fixed_slice > 0.0:
		return _fixed_slice
	return clampf(maxf(TARGET_FRAME_MS - _frame_ms, _frame_ms * SLOW_FRAME_SHARE),
		MIN_SLICE_MS, LOAD_BUDGET_MS)


func _load_tile(key: String, path: String, initial: bool) -> Dictionary:
	var args := _args
	_tile_loading = key
	var t := {"key": key, "path": path, "root": null, "world": null,
		"terrain": null, "lights": null, "body": null, "doors": {},
		"door_nodes": {}, "vis_ranges": [], "light_list": [], "baked": [],
		"bake_gain": 0.0, "stats": {}, "npcs_path": "", "records": [],
		"water": [], "ready": false}
	await _stage(initial, 0.02, "Loading world")
	# A tile that is not in the build comes as a content pack: download it
	# (the loading screen shows its progress on a first load).
	var content := get_node_or_null("/root/Content")
	# A browser asks for every tile pack: a tile it released still looks
	# present. (The lobby is part of a core pack, no tile pack.)
	if content != null and ((OS.has_feature("web") and content.tile_pack(key) != "")
			or (not FileAccess.file_exists(path) and _imported_twin(path) == "")):
		var name: String = content.tile_pack(key)
		var fetch: Array = [false, false]
		(func() -> void:
			fetch[1] = await content.ensure_tile(key)
			fetch[0] = true).call()
		while not fetch[0]:
			var pr: float = content.progress(name)
			_stream_frac = 0.02 + 0.3 * maxf(pr, 0.0)
			if initial:
				await _progress(_stream_frac, "Downloading")
			else:
				await get_tree().process_frame
		if not fetch[1]:
			print("[tile] %s: download failed" % key)
			_tiles_missing[key] = true
			_tile_loading = ""
			return {}
		path = "res://tiles/world/%s.glb" % key
	await _stage(initial, 0.33 if content != null else 0.05, "Loading world")
	var t0 := Time.get_ticks_msec()
	_mark("read scene")
	var loaded: Node = await _load_scene_async(path, initial)
	if loaded == null:
		_tile_loading = ""
		return {}
	var root := Node3D.new()
	root.name = "Tile_" + key
	add_child(root)
	root.add_child(loaded)
	t["root"] = root
	t["world"] = loaded
	_tiles[key] = t
	_mark("bsp split")
	var bsp_cells: int = await _split_bsp(loaded, initial)
	_mark("measure")
	var stats := _measure(loaded)
	stats["bsp_cells"] = bsp_cells
	stats["tile"] = path.get_file()
	stats["batched"] = 0
	_mark("doors")
	_load_doors(t, path, loaded)
	_two_sided_gates(loaded)
	_mark("batch instances")
	if not args.has("no-batch"):
		stats["batched"] = _batch_instances(t, loaded)
	_pose_doors(t)
	_mark("visibility ranges")
	_collect_visibility_ranges(t, loaded)
	_apply_visibility_ranges(float(QUALITY[_quality]["vis_mul"]) * (view.view_mul if view != null else 1.0))
	_mark("mipmaps")
	stats["mips"] = 0 if args.has("no-mips") else _ensure_mipmaps(loaded)
	stats["load_ms"] = Time.get_ticks_msec() - t0
	t["stats"] = stats

	# Terrain is a separate asset, not part of the .glb, because its layers
	# have to be blended in a shader rather than baked. See terrain.gd.
	await _stage(initial, 0.35, "Terrain")
	stats["terrain"] = ""
	var tdir: String = args.get("terrain", "") if initial else ""
	if tdir == "":
		tdir = _guess_terrain_dir(path)
	if tdir != "" and not _no_terrain:
		var tt := TerrainTile.new()
		tt.name = "Terrain"
		tt.budget_host = self
		tt.budget_initial = initial
		root.add_child(tt)
		# 8x8 chunks: smaller bounds mean fewer placed lights per chunk
		# (the mobile renderer pays per pixel for each) and tighter culling.
		if await tt.load_from(tdir, int(args.get("chunks", "8"))):
			t["terrain"] = tt
			var fmt := int(tt.manifest.get("format", 0))
			if fmt != TILE_FORMAT:
				push_warning("tile %s was exported with format %d, runtime expects %d: re-export it" % [key, fmt, TILE_FORMAT])
			stats["terrain"] = "%d chunks, %d layers" % [
				tt.chunks, tt.manifest.get("layers", []).size()]
			stats["aabb"] = stats["aabb"].merge(
				AABB(Vector3(tt.world_x(0), tt.origin.z - 8000.0, tt.world_y(0)),
					Vector3(tt.width * tt.scale3.x, 16000.0,
						tt.height * tt.scale3.y)))
		else:
			tt.queue_free()

	# Placed lights. Lineage 2 bakes nothing into vertex colours, so without
	# these a converted town is lit by the sun alone and reads flat.
	stats["lights"] = 0
	await _stage(initial, 0.45, "Lights")
	if not args.has("no-lights"):
		stats["lights"] = _load_lights(t, path,
			float(args.get("light-energy", str(DEFAULT_LIGHT_ENERGY))),
			args.has("light-shadows"))
	if not _dynamic_lights:
		await _stage(initial, 0.47, "Baked lights")
		await _bake_lights(t, initial)
	if _dynamic_lights:
		# A baked tile's materials multiply albedo by the vertex colour the
		# importer found; with the lights dynamic that would darken it.
		for n in _descendants(loaded):
			var mi := n as MeshInstance3D
			if mi != null and mi.mesh != null:
				for si in mi.mesh.get_surface_count():
					var m := mi.mesh.surface_get_material(si)
					if m is BaseMaterial3D:
						m.vertex_color_use_as_albedo = false
	_mark("lights quality")
	_apply_lights_quality(t)
	_apply_debug(_debug)
	_mark("water + audio")
	_load_water(t, path)
	_load_tile_fx(t, key, path)
	if _audio != null:
		_audio.load_tile(key, path)

	# NPCs of the tile: records now, bodies when the character comes near.
	await _stage(initial, 0.5, "NPCs")
	var npcs_path := ""
	if initial and args.get("npcs", "") != "":
		npcs_path = args["npcs"]
	else:
		var cand := _npcs_dir.path_join(key + ".npcs.json")
		if FileAccess.file_exists(cand):
			npcs_path = cand
	t["npcs_path"] = npcs_path
	if npcs_path != "" and not _no_npcs:
		await _spawn_npcs(t, npcs_path, initial)

	# Collision is the most expensive stage and is useless until the
	# character is close, so a streamed tile gets it later (_stream_tiles).
	if initial or _collision_wanted(key):
		await _stage(initial, 0.85, "Collision")
		await _build_collision(t, initial)
		await get_tree().physics_frame
		await get_tree().physics_frame
	t["ready"] = true
	_mark("")
	var parts := []
	for k in _steps:
		if int(_steps[k]) >= 20:
			parts.append("%s %d" % [k, _steps[k]])
	print("[steps] %s: %s" % [key, ", ".join(parts)])
	_steps = {}
	_step_at = 0
	_tile_loading = ""
	_stream_ready_at = Time.get_ticks_msec() + _stream_gap()
	_stream_npcs(initial)
	print("[tile] %s: %d meshes, %d tris, %d lights, %d doors, %d npcs, %d water, %d ms%s" % [
		key, stats.get("meshes", 0), stats.get("triangles", 0),
		stats.get("lights", 0), t["doors"].size(), t["records"].size(),
		t["water"].size(), Time.get_ticks_msec() - t0,
		"" if initial else " (streamed, frame %.0f ms, slice %.0f ms)" % [
			_frame_ms, _slice_ms()]])
	return t


## The map's WaterVolume brushes, as world-space boxes: converter/
## water_export.py writes them in Lineage 2 coordinates, so x and the last
## two axes swap here like everything else.
func _load_water(t: Dictionary, path: String) -> void:
	var jf := path.get_basename() + ".water.json"
	if not FileAccess.file_exists(jf):
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	for v: Dictionary in parsed.get("volumes", []):
		var lo: Array = v["min"]
		var hi: Array = v["max"]
		var a := _l2_to_world(Vector3(lo[0], lo[1], lo[2]))
		var b := _l2_to_world(Vector3(hi[0], hi[1], hi[2]))
		t["water"].append(AABB(a, b - a))


## A PNG that ships raw (importer="keep"). Image.load() on a res:// path
## warns that it "will not work on export", so read the bytes and decode
## them, which works the same in a pack and on disk.
func _load_png(path: String) -> ImageTexture:
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	return ImageTexture.create_from_image(img)


## A footfall of the player at `at` (world): the step sound of the ground
## there. Shallow water splashes; on terrain the kind comes from its
## painted layer (terrain.gd surface_at); standing clearly above the terrain
## means a floor, a bridge or a street built as a mesh: stone.
func footstep(at: Vector3, running: bool) -> void:
	if _audio == null:
		return
	var surface := "Stone"
	if water_surface_at(at) > at.y + 4.0:
		surface = "water"
	else:
		var t: Dictionary = _tiles.get(_tile_key_at(at), {})
		var terrain: Node = t.get("terrain")
		if terrain != null:
			var ground: float = terrain.height_at(at.x, at.z)
			if ground != INF and at.y - ground < 12.0:
				var kind: String = terrain.surface_at(at.x, at.z)
				if kind != "":
					surface = kind
	if _args.has("step-log"):
		print("[step] %s %s at %d,%d" % [surface, "run" if running else "walk", roundi(at.x), roundi(at.z)])
	_audio.play_step(surface, running, at)


## Water surface height above a point, or -INF where there is no water.
## Several volumes tile a sea, so the highest surface covering the point
## wins; a volume whose bottom is far above the point is a different body
## of water on a ledge and does not count.
## The terrain's height under a point (world), or INF (no terrain there, a
## hole, or the tile not loaded). player.gd keeps a character that stands
## under the terrain (catacombs, caves) from being put on top of it.
func terrain_y(pos: Vector3) -> float:
	var t: Dictionary = _tiles.get(_tile_key_at(pos), {})
	var terrain: Node = t.get("terrain")
	if terrain == null:
		return INF
	return terrain.height_at(pos.x, pos.z)


func water_surface_at(pos: Vector3) -> float:
	var best := -INF
	for key in _tiles:
		for box: AABB in _tiles[key]["water"]:
			if pos.x < box.position.x or pos.x > box.end.x:
				continue
			if pos.z < box.position.z or pos.z > box.end.z:
				continue
			if pos.y > box.end.y or pos.y < box.position.y - 400.0:
				continue
			best = maxf(best, box.end.y)
	return best


func _unload_tile(key: String) -> void:
	var t: Dictionary = _tiles.get(key, {})
	if t.is_empty():
		return
	if _audio != null:
		_audio.unload_tile(key)
	if t.get("fx") != null and is_instance_valid(t["fx"]):
		t["fx"].queue_free()
	for rec in t["records"]:
		if rec["node"] != null:
			_free_record(rec)
	for i in range(_npc_records.size() - 1, -1, -1):
		# Server objects stay: the server still knows them (and they still
		# fight); streaming frees or shows their bodies by distance.
		if _npc_records[i].get("tile", "") == key and not _net_objects.has(int(_npc_records[i].get("object_id", -1))):
			_npc_records.remove_at(i)
	if t["body"] != null:
		t["body"].queue_free()
	if t["root"] != null:
		t["root"].queue_free()
	_tiles.erase(key)
	# A browser holds a pack's file in memory: a tile left behind lets it go.
	var content := get_node_or_null("/root/Content")
	if content != null and content.has_method("release"):
		content.release(content.tile_pack(key))
		content.release("tilefx_" + key)
	_water_mats.clear()   # rebuilt from the tiles that remain
	for k in _tiles:
		for pair in _tiles[k]["baked"]:
			if String(pair[0].resource_name).to_lower().contains("water") \
					and not String(pair[0].resource_name).contains("|uv|"):
				_water_mats.append(pair[0])
	print("[tile] %s unloaded (%d MB static, %d MB video)" % [key,
		OS.get_static_memory_usage() / 1048576,
		RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576])


## Every 30 frames: which tiles the character needs, load the nearest
## missing one, drop the ones far behind.
func _stream_tiles() -> void:
	if player == null or _tile_loading != "":
		return
	if Time.get_ticks_msec() < _stream_ready_at:
		return
	var p := player.global_position
	var here := _tile_key_at(p)
	var parts := here.split("_")
	var hx := int(parts[0])
	var hy := int(parts[1])
	# The 3x3 around the character, nearest first, capped at MAX_TILES: on
	# a phone that keeps the four edge neighbours and swaps in a diagonal
	# only when the character walks into that corner.
	var near: Array = []
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			var key := "%d_%d" % [hx + dx, hy + dy]
			if _tiles_missing.has(key):
				continue
			var d := _rect_distance(_tile_rect(key), Vector2(p.x, p.z))
			if d > STREAM_IN and not _tiles.has(key):
				continue
			near.append([d, key])
	near.sort_custom(func(a, b): return a[0] < b[0])
	var wanted := {}
	var best := ""
	var best_d := INF
	for i in mini(MAX_TILES if MAX_TILES > 0 else _tile_budget, near.size()):
		var key: String = near[i][1]
		wanted[key] = true
		if not _tiles.has(key) and near[i][0] < best_d:
			best = key
			best_d = near[i][0]
	for key in _tiles.keys():
		if wanted.has(key):
			continue
		if _rect_distance(_tile_rect(key), Vector2(p.x, p.z)) > STREAM_OUT:
			_unload_tile(key)
	if best != "":
		if not _tile_exists(best):
			_tiles_missing[best] = true
			print("[tile] %s: no data" % best)
			return
		_load_tile(best, _tile_path(best), false)
		return
	# Everything near is loaded: give the closest one its collision.
	for key in _tiles:
		var t: Dictionary = _tiles[key]
		if t["ready"] and t["body"] == null and _collision_wanted(key):
			_collision_later(key)
			return


func _collision_wanted(key: String) -> bool:
	if player == null:
		return true
	var p := player.global_position
	return _rect_distance(_tile_rect(key), Vector2(p.x, p.z)) < COLLISION_NEAR


func _collision_later(key: String) -> void:
	var t: Dictionary = _tiles.get(key, {})
	if t.is_empty() or t["body"] != null:
		return
	_tile_loading = key
	_stream_frac = 0.9
	await _build_collision(t, false)
	await get_tree().physics_frame
	if _tile_loading == key:
		_tile_loading = ""
	_stream_ready_at = Time.get_ticks_msec() + _stream_gap()


## A tile's terrain as one HeightMapShape3D. The shape's samples are one
## unit apart and centred on its origin; physics wants a uniform scale, so
## the node is scaled by the sample spacing (128) all round and the heights
## are divided by it. Rows run along +Z as the terrain's grid does.
func _terrain_collision(tt: Node, body: StaticBody3D) -> bool:
	var w: int = tt.samples_w
	var h: int = tt.samples_h
	var hs: PackedFloat32Array = tt.heights
	if w < 2 or h < 2 or hs.size() < w * h:
		return false
	var k: float = tt.scale3.x
	var data: PackedFloat32Array = tt.collision_heights
	if data.size() != w * h:
		data = PackedFloat32Array()
		data.resize(w * h)
		for i in w * h:
			data[i] = hs[i] / k
	var hb: Dictionary = tt.hole_blocks
	if hb.is_empty():
		_height_field(body, data, w, 0, 0, w, h, tt, k)
		return true
	# Holes (terrain.gd _holes): blocks of height field, and a triangle mesh
	# of the visible quads where a block has a hole.
	var n: int = tt.HOLE_BLOCK
	var per_row := ceili(float(w - 1) / n)
	for by in range(0, h - 1, n):
		for bx in range(0, w - 1, n):
			var bi := by / n * per_row + bx / n
			if hb.has(bi):
				var faces: PackedVector3Array = hb[bi]
				if faces.is_empty():
					continue
				var poly := ConcavePolygonShape3D.new()
				poly.set_faces(faces)
				var ps := CollisionShape3D.new()
				ps.shape = poly
				body.add_child(ps)
			else:
				_height_field(body, data, w, bx, by, mini(n, w - 1 - bx) + 1,
					mini(n, h - 1 - by) + 1, tt, k)
	return true


## One HeightMapShape3D over samples [x0, x0 + cols) x [y0, y0 + rows) of
## the tile's collision heights (w samples a row).
func _height_field(body: StaticBody3D, data: PackedFloat32Array, w: int,
		x0: int, y0: int, cols: int, rows: int, tt: Node, k: float) -> void:
	var sub := data
	if x0 != 0 or y0 != 0 or cols != w or rows * w != data.size():
		sub = PackedFloat32Array()
		sub.resize(cols * rows)
		for j in rows:
			for i in cols:
				sub[j * cols + i] = data[(y0 + j) * w + x0 + i]
	var shape := HeightMapShape3D.new()
	shape.map_width = cols
	shape.map_depth = rows
	shape.map_data = sub
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	var cx: float = (tt.world_x(x0) + tt.world_x(x0 + cols - 1)) * 0.5
	var cz: float = (tt.world_y(y0) + tt.world_y(y0 + rows - 1)) * 0.5
	cs.global_transform = Transform3D(Basis.IDENTITY.scaled(Vector3(k, k, k)),
		Vector3(cx, 0.0, cz))


static func _rect_distance(r: Rect2, q: Vector2) -> float:
	var dx := maxf(maxf(r.position.x - q.x, 0.0), q.x - r.end.x)
	var dy := maxf(maxf(r.position.y - q.y, 0.0), q.y - r.end.y)
	return sqrt(dx * dx + dy * dy)


func _any_collision() -> bool:
	for key in _tiles:
		if _tiles[key]["body"] != null:
			return true
	return false


# ---------------------------------------------------------------- arguments

func _parse_args() -> Dictionary:
	var out := {}
	var net_node := get_node_or_null("/root/Net")
	var extra: PackedStringArray = net_node.test_args if net_node != null else PackedStringArray()
	for a in OS.get_cmdline_user_args() + OS.get_cmdline_args() + extra:
		if not a.begins_with("--"):
			continue
		var body := a.substr(2)
		var eq := body.find("=")
		if eq > 0:
			out[body.substr(0, eq)] = body.substr(eq + 1)
		else:
			out[body] = "1"
	# The login screen's choice (net/net.gd world_args): the character's
	# name, and later where it stands.
	var net := get_node_or_null("/root/Net")
	if net != null:
		for k in net.world_args:
			out[k] = str(net.world_args[k])
	return out


static func _vec(text: String, fallback: Vector3) -> Vector3:
	var parts := text.split(",")
	if parts.size() != 3:
		return fallback
	return Vector3(float(parts[0]), float(parts[1]), float(parts[2]))


## Newest .glb under ../out/world.
##
## Restricted to out/world on purpose. Scanning all of out/ picks up whatever
## diagnostic export happens to be newest, and a cut-down one (fewer instances,
## no BSP, tiny textures) looks like a broken converter rather than the wrong
## file. export_tile.py writes to out/world.
const DEFAULT_TILE := "19_21"


func _newest_tile() -> String:
	# On a phone there is no converter output beside the project; the tiles
	# baked into the pack under res://tiles/world are all there is.
	var packed := _packed_tile()
	if packed != "":
		return packed
	var base := ProjectSettings.globalize_path("res://../out/world")
	var best := ""
	var best_time := 0
	for dir: String in _walk(base, 1):
		var d := DirAccess.open(dir)
		if d == null:
			continue
		for f: String in d.get_files():
			if not f.ends_with(".glb"):
				continue
			var full: String = dir.path_join(f)
			var t := FileAccess.get_modified_time(full)
			if t > best_time:
				best_time = t
				best = full
	return best


## First tile baked into the project pack, or "" when running from source
## with the converter output available (the desktop case).
func _packed_tile() -> String:
	if not OS.has_feature("template"):
		return ""
	var d := DirAccess.open("res://tiles/world")
	if d == null:
		return ""
	var names := []
	for f: String in d.get_files():
		# Exported packs list imported files by their source name with the
		# .remap or .import suffix; strip whatever follows ".glb".
		if f.find(".glb") >= 0:
			names.append(f.substr(0, f.find(".glb") + 4))
	names.sort()
	# Gludio is the offline start whatever else is packed (an online start
	# comes from the server's position instead, see _ready).
	if names.has(DEFAULT_TILE + ".glb"):
		return "res://tiles/world/%s.glb" % DEFAULT_TILE
	# A pack with several tiles starts in the one that has a spawn manifest
	# (a town), not the alphabetically first field.
	for n: String in names:
		if FileAccess.file_exists("res://tiles/npcs/%s.npcs.json" % n.get_basename()):
			return "res://tiles/world/" + n
	return "res://tiles/world/" + names[0] if names.size() > 0 else ""


## Load the tile's placed lights from <tile>.lights.json beside the .glb.
##
## Shadows are off by default. Ninety-odd shadow-casting omni lights would cost
## far more than they are worth on a phone, and the lights are here to restore
## colour and falloff rather than to cast shadows.
func _load_lights(t: Dictionary, tile_path: String, energy_scale: float,
		shadows: bool) -> int:
	var jf := tile_path.get_basename() + ".lights.json"
	if not FileAccess.file_exists(jf):
		return 0
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if typeof(parsed) != TYPE_DICTIONARY:
		return 0

	var t_lights := Time.get_ticks_msec()
	var root := Node3D.new()
	root.name = "Lights"
	t["root"].add_child(root)
	t["lights"] = root

	var n := 0
	for rec: Dictionary in parsed.get("lights", []):
		# The sun is already a DirectionalLight3D; a sky actor here would just
		# add a second one in the wrong place.
		if bool(rec.get("sky", false)):
			continue
		var p: Array = rec.get("pos", [0, 0, 0])
		var col: Array = rec.get("color", [1, 1, 1])
		var radius := float(rec.get("radius", 1600.0))
		if _light_range_cap > 0.0:
			radius = minf(radius, _light_range_cap)
		_pending_light_radius = radius
		# Unreal brightness is 0..255 and its falloff is linear to zero at the
		# radius, so normalise by 255 and keep attenuation linear rather than
		# inventing an inverse square.
		var energy := clampf(float(rec.get("brightness", 64.0)) / 255.0
			* energy_scale, 0.0, MAX_LIGHT_ENERGY)

		var light: Light3D
		if bool(rec.get("spot", false)):
			var s := SpotLight3D.new()
			s.spot_range = radius
			s.spot_angle = clampf(float(rec.get("cone", 90.0)) * 0.5,
				10.0, 80.0)
			s.spot_attenuation = 1.0
			light = s
		else:
			var o := OmniLight3D.new()
			o.omni_range = radius
			o.omni_attenuation = 1.0
			light = o

		light.name = str(rec.get("name", "light%d" % n))
		# Never the characters (layer 3): see _flatten_specular. The bake
		# narrows this further to layer 1 once the world is baked.
		light.light_cull_mask = 3
		light.light_color = Color(col[0], col[1], col[2])
		light.light_energy = energy
		light.set_meta("radius", _pending_light_radius)
		light.shadow_enabled = shadows
		light.position = _l2_to_world(Vector3(p[0], p[1], p[2]))
		root.add_child(light)

		var spot_dir := Vector3.ZERO
		var spot_cos := -1.0
		if light is SpotLight3D:
			var rot: Array = rec.get("rot", [0, 0, 0])
			var aim := _unreal_dir(rot)
			if aim.length_squared() < 0.5 or absf(aim.dot(Vector3.UP)) > 0.999:
				aim = Vector3(0.001, -1.0, 0.0).normalized()  # straight down
			# A long aim: at L2 coordinates (100 000s of units) Godot's
			# approximate equality treats a target one unit away as the same
			# point and look_at() refuses it.
			light.look_at(light.global_position + aim * 1000.0, Vector3.UP)
			spot_dir = -light.global_transform.basis.z
			spot_cos = cos(deg_to_rad(light.spot_angle))
		t["light_list"].append({"pos": light.position, "color": light.light_color,
			"energy": energy, "radius": radius, "spot": light is SpotLight3D,
			"dir": spot_dir, "cos": spot_cos})
		n += 1
	print("[lights] %d placed lights in %d ms" % [n, Time.get_ticks_msec() - t_lights])
	return n


## Unreal rotator to a direction vector, in the swapped Y-up space.
static func _unreal_dir(rot: Array) -> Vector3:
	var k := TAU / 65536.0
	var pitch := float(rot[0]) * k
	var yaw := float(rot[1]) * k
	var d := Vector3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
	return _l2_to_world(d).normalized()


## Look for terrain exported for the same tile, under ../out/terrain/<tile>/.
func _guess_terrain_dir(tile_path: String) -> String:
	var tile := tile_path.get_file().get_basename()
	var base := ProjectSettings.globalize_path("res://../out")
	# A folder sitting next to the .glb wins: export_tile.py writes both there,
	# and picking a stale copy from elsewhere is a confusing way to lose an
	# hour.
	for cand: String in [
		tile_path.get_base_dir().path_join(tile),
		base.path_join("terrain").path_join(tile),
	]:
		if FileAccess.file_exists(cand.path_join("terrain.json")):
			return cand
	return ""


func _walk(root: String, depth: int) -> Array[String]:
	var out: Array[String] = [root]
	if depth <= 0:
		return out
	var d := DirAccess.open(root)
	if d == null:
		return out
	for sub: String in d.get_directories():
		out.append_array(_walk(root.path_join(sub), depth - 1))
	return out


# ------------------------------------------------------------------ loading

## Imported twin of an OS path, if the project has one.
##
## `tiles/world` and `tiles/npcs` are junctions to the converter's output.
## Once `godot --headless --import` has run, every .glb there has an imported
## PackedScene with GPU-compressed, mipmapped textures, which loads in a
## fraction of the time of parsing the glTF and its PNGs at runtime, and is
## what an Android export ships (as ETC2/ASTC). The OS path is still the
## fallback so a freshly converted tile works without an import step.
func _imported_twin(path: String) -> String:
	# A res:// path in a packed build is already the imported resource.
	if path.begins_with("res://") and ResourceLoader.exists(path, "PackedScene"):
		return path
	var file := path.get_file()
	for sub in ["world", "npcs", "npcs/player", "npcs/weapons", "sky"]:
		var res := "res://tiles/%s/%s" % [sub, file]
		if ResourceLoader.exists(res, "PackedScene"):
			return res
	return ""


var _no_import := false

## Scene load for a tile.
##
## A STREAMED tile is read on loader threads while the game keeps running:
## only the instantiation (5 ms) lands on the main thread, so walking never
## freezes. That costs wall-clock time - 5.5 s against 0.7 s for a town
## tile on the desktop, and the loader threads are throttled by the main
## thread's texture uploads - which is why the FIRST tile, sitting behind a
## loading screen with nothing to protect, is read synchronously instead.
## Sub-threads matter: without them the same read takes 16 s.
func _load_scene_async(path: String, initial: bool) -> Node:
	var twin := "" if _no_import else _imported_twin(path)
	if twin == "" or initial:
		return _load_glb(path)
	var t0 := Time.get_ticks_msec()
	if ResourceLoader.load_threaded_request(twin, "", _sub_threads) != OK:
		return _load_glb(path)
	while ResourceLoader.load_threaded_get_status(twin) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		await get_tree().process_frame
	var packed: PackedScene = ResourceLoader.load_threaded_get(twin)
	if packed == null:
		return _load_glb(path)
	var t1 := Time.get_ticks_msec()
	var scene := packed.instantiate()
	print("[load] %s: read on a thread in %d ms, instantiated in %d ms" % [
		path.get_file(), t1 - t0, Time.get_ticks_msec() - t1])
	# That read waited whole frames of its own; start the next slice here or
	# the wait is billed to the loader and the frame estimate goes with it.
	_budget_at = Time.get_ticks_msec()
	return scene


func _load_glb(path: String) -> Node:
	var twin := "" if _no_import else _imported_twin(path)
	if twin != "":
		var t0 := Time.get_ticks_msec()
		var packed: PackedScene = load(twin)
		if packed != null:
			var scene := packed.instantiate()
			var dt := Time.get_ticks_msec() - t0
			if dt > 200:
				print("[load] %s: imported scene in %d ms" % [path.get_file(), dt])
			return scene
	if not FileAccess.file_exists(path):
		push_error("no such file: %s" % path)
		return null
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	# The converter writes raw L2 coordinates; do not let the importer
	# rescale or reorient them, or world positions stop matching the server.
	var t0 := Time.get_ticks_msec()
	var err := doc.append_from_file(path, state, 0)
	if err != OK:
		push_error("glTF parse failed (%d): %s" % [err, path])
		return null
	var t1 := Time.get_ticks_msec()
	var scene := doc.generate_scene(state)
	var t2 := Time.get_ticks_msec()
	if t2 - t0 > 200:
		print("[load] %s: parse %d ms, build scene %d ms" % [
			path.get_file(), t1 - t0, t2 - t1])
	return scene


## Load a skinned NPC .glb, place it, and loop one animation clip.
##
## Returns a one-line description for the HUD, or "" on failure. The clip
## name is matched case-insensitively against what the psa carried
## (wait_1HS, Walk_1HS, ...); with no name the first clip whose name starts
## with "wait" is used, falling back to the first clip.
func _spawn_npc(path: String, at: Vector3, yaw_deg: float,
		clip: String) -> String:
	var npc := _load_glb(path)
	if npc == null:
		push_error("npc failed to load: %s" % path)
		return ""
	Chars.unmirror(npc)
	npc.name = "NPC"
	add_child(npc)
	npc.position = at
	npc.rotation.y = deg_to_rad(yaw_deg)
	_ensure_mipmaps(npc)
	_flatten_specular(npc)
	var player: AnimationPlayer = null
	for n in _descendants(npc):
		if n is AnimationPlayer:
			player = n
			break
	var playing := ""
	if player != null:
		var names := player.get_animation_list()
		var pick := ""
		for nm in names:
			if clip != "" and nm.to_lower() == clip.to_lower():
				pick = nm
				break
		if pick == "" and clip == "":
			for nm in names:
				if nm.to_lower().begins_with("wait"):
					pick = nm
					break
		if pick == "" and names.size() > 0:
			pick = names[0]
		if pick != "":
			player.get_animation(pick).loop_mode = Animation.LOOP_LINEAR
			player.play(pick)
			playing = pick
		print("[npc] clips: %s" % ", ".join(names))
	var info := "%s at L2 %d, %d, %d  anim %s" % [path.get_file(),
		roundi(at.x), roundi(at.z), roundi(at.y), playing]
	print("[npc] %s" % info)
	return info


## Begin in town, not on the tile overview: npc_batch.py writes a "start"
## point at the centre of the townsfolk into the manifest.
func _start_from_manifest(manifest_path: String) -> void:
	var f := FileAccess.open(manifest_path, FileAccess.READ)
	if f == null:
		return
	var data: Variant = JSON.parse_string(f.get_as_text())
	if typeof(data) != TYPE_DICTIONARY or typeof(data.get("start")) != TYPE_DICTIONARY:
		return
	var st: Dictionary = data["start"]
	camera.position = _l2_to_world(Vector3(float(st.get("x", 0)),
		float(st.get("y", 0)), float(st.get("z", 0))))
	var target := _l2_to_world(Vector3(float(st.get("lookX", 0)),
		float(st.get("lookY", 0)), float(st.get("lookZ", 0))))
	var dir := (target - camera.position).normalized()
	_yaw = atan2(-dir.x, -dir.z)
	_pitch = asin(clamp(dir.y, -1.0, 1.0))
	_apply_look()


## Place every NPC listed in a <tile>.npcs.json written by npc_batch.py.
##
## Each distinct .glb is parsed once; every placement gets its own scene
## generated from that parsed state, so skeletons and animation players are
## never shared between two NPCs. Lineage 2 headings are 0..65535 with 0
## facing +X and turning towards +Y.
func _spawn_npcs(t: Dictionary, manifest_path: String, initial: bool) -> int:
	var f := FileAccess.open(manifest_path, FileAccess.READ)
	if f == null:
		push_error("cannot open %s" % manifest_path)
		return 0
	var data: Variant = JSON.parse_string(f.get_as_text())
	if typeof(data) != TYPE_DICTIONARY:
		push_error("bad npcs manifest %s" % manifest_path)
		return 0
	var base := manifest_path.get_base_dir()
	if _online:
		return await _index_npcs(data, base, initial)
	var records: Array = data.get("npcs", [])
	var total := records.size()
	# Preload one prototype per distinct mesh (72 for Gludio, ~0.5 s).
	# Placements themselves are only DATA until the camera comes near: a
	# thousand skinned NPCs alive at once cost more CPU than the whole town.
	var done := 0
	for rec in records:
		var glb: String = base.path_join(str(rec.get("glb", "")))
		if not _npc_protos.has(glb) and not _proto_wait.has(glb):
			await _budget(initial,
				0.5 + 0.35 * float(done) / float(maxi(total, 1)),
				"NPC meshes %d" % _npc_protos.size())
			var tl := Time.get_ticks_msec()
			_proto_ready(glb)   # loads it, or starts its download
			_npc_load_ms += Time.get_ticks_msec() - tl
		if _npc_protos.has(glb) and _npc_protos[glb] == null and not _proto_wait.has(glb):
			continue
		# The server's z is the centre of the collision cylinder; the mesh
		# origin is at the feet, so drop it by the template's height.
		var pos := _l2_to_world(Vector3(float(rec.get("x", 0)),
			float(rec.get("y", 0)),
			float(rec.get("z", 0)) - float(rec.get("collisionHeight", 0))))
		var ch := float(rec.get("collisionHeight", 0))
		var record := {"glb": glb, "pos": pos, "grounded": false,
			"id": int(rec.get("id", 0)), "tile": t["key"],
			"heading": float(rec.get("heading", 0)), "node": null,
			"rhand": rec.get("rhand", {}), "lhand": rec.get("lhand", {}),
			"name": str(rec.get("name", "")), "title": str(rec.get("title", "")),
			"title_color": Color.html(str(rec.get("titleColor", "#a9e89c"))),
			# The plate hangs just above the head: the collision cylinder is
			# centred at half its height, so the top is twice it.
			"head": (ch * 2.0 + 1.0) if ch > 0.0 else 50.0,
			"radius": maxf(float(rec.get("collisionRadius", 0)), 8.0)}
		_npc_records.append(record)
		t["records"].append(record)
		done += 1
	print("[npcs] %d placements, %d distinct meshes from %s (prototypes %d ms)" % [
		t["records"].size(), _npc_protos.size(), manifest_path.get_file(),
		_npc_load_ms])
	return t["records"].size()


var _npc_root: Node3D = null
var _npc_protos := {}
## On-device ablation: each mode switches one cost off so the HUD's gpu ms
## says what that cost is on the phone in hand. Cycled with B or the DEBUG
## button; re-applied after every preset change.
const DEBUG_NAMES := ["DEBUG: all on", "DEBUG: no lights", "DEBUG: no shadow",
	"DEBUG: no NPCs", "DEBUG: no terrain", "DEBUG: no world", "DEBUG: scale 0.35",
	"DEBUG: no sky", "DEBUG: no 2D", "DEBUG: no 3D", "DEBUG: nothing"]
var _debug := 0
## Measured on the phone (Adreno 620): a scene whose sun NEVER had shadows
## renders about 40% slower than the same scene with shadows switched on
## during the first load and then off (Low: gpu 52 ms against 32 ms, same
## scale, same everything, repeatable). Presumably Godot's mobile renderer
## never leaves its general ubershader pipelines in the first case. So the
## sun casts shadows through the first tile's load whatever the preset,
## and the preset applies after; --no-shadow-kick to compare.
var _shadow_kick := false
var _fsr := false

func _apply_debug(mode: int) -> void:
	_debug = mode % DEBUG_NAMES.size()
	for key in _tiles:
		var t: Dictionary = _tiles[key]
		if t["lights"] != null:
			t["lights"].visible = _debug != 1
		if t["terrain"] != null:
			t["terrain"].visible = _debug != 4
		if t["world"] != null:
			t["world"].visible = _debug != 5
	_set_bake_enabled(_debug != 1)
	if sun != null:
		sun.shadow_enabled = (QUALITY[_quality]["shadow"] and not _no_sun_shadow and _debug != 2) 			or _shadow_kick
	if _npc_root != null:
		_npc_root.visible = _debug != 3
	# 7-10 find the floor: the sky room, the 2D layer (plates, HUD, overlay:
	# drawn at the phone's full resolution, not the 3D scale), all 3D (the
	# camera sees no layer), and both.
	if _sky != null:
		_sky.visible = _debug != 7
	for c in get_children():
		if c is CanvasLayer and c != _loading_layer:
			c.visible = _debug != 8 and _debug != 10
	if camera != null:
		camera.cull_mask = 0 if (_debug == 9 or _debug == 10) else 0xFFFFF
	var vp := get_viewport()
	if _debug == 6:
		vp.scaling_3d_scale = 0.35
	else:
		_apply_scale()
	if _overlay != null:
		_overlay.debug_text = DEBUG_NAMES[_debug]
		_overlay.queue_redraw()
	print("[debug] %s" % DEBUG_NAMES[_debug])
var _npc_records: Array = []
var _npc_radius := 4500.0
var _npc_alive := 0
## Spawns per streaming pass, so walking into a crowd never hitches. The
## count is a ceiling; the millisecond budget is what actually holds, because
## a body with several surfaces costs far more than a simple one.
const NPC_SPAWN_BUDGET := 24
const NPC_SPAWN_MS := 3.0

## Instantiate NPCs inside the radius, free those well outside it.
## `all` spawns every near one at once (load time); otherwise a budget.
func _stream_npcs(all: bool) -> void:
	if _npc_root == null or camera == null:
		return
	var cam := player.global_position if player != null else camera.global_position
	var r_in := _npc_radius * _npc_radius
	var r_out := (_npc_radius + 600.0) * (_npc_radius + 600.0)
	var budget := 1 << 30 if all else NPC_SPAWN_BUDGET
	var until := Time.get_ticks_usec() + int(NPC_SPAWN_MS * 1000.0)
	for rec in _npc_records:
		var d: float = rec["pos"].distance_squared_to(cam)
		if rec["node"] == null:
			# A tile whose collision is not built yet cannot ground its
			# NPCs, and they would stand at the server's approximate height.
			# A server monster is shown anyway (at the server's height,
			# grounded once the collision arrives): hidden, it still fights.
			var owner: Dictionary = _tiles.get(rec.get("tile", ""), {})
			if (owner.is_empty() or owner.get("body") == null) and not rec.has("object_id"):
				continue
			if d < r_in and budget > 0 and (all or Time.get_ticks_usec() < until) and not rec.get("out", false):
				if rec.has("fx"):
					if not _fx_npc_ready.get(str(rec["fx"]), false):
						continue
				elif not rec.has("appearance") and not _proto_ready(str(rec["glb"])):
					continue
				if rec.has("appearance") and not _gear_ready(rec):
					continue
				_spawn_record(rec)
				budget -= 1
		elif d > r_out:
			_free_record(rec)
		elif not rec["grounded"] and not rec.get("flying", false) and not _net_moving.has(int(rec.get("object_id", 0))):
			var gt: Dictionary = _tiles.get(rec.get("tile", ""), {})
			if not gt.is_empty() and gt.get("body") != null:
				var gy := _floor_under((rec["node"] as Node3D).global_position)
				if gy != INF:
					rec["pos"].y = gy
					rec["grounded"] = true
					_net_place(rec)


func _spawn_record(rec: Dictionary) -> void:
	var npc: Node = null
	var weapon_base := ""
	if rec.has("appearance"):
		# Another player: a race body dressed from its CharInfo (chars.gd).
		var built := Chars.build(rec["appearance"], _char_scene)
		if built.is_empty():
			return
		npc = built["node"]
		rec["family"] = built["family"]
		rec["rhand"] = built["weapons"].get("rhand", {})
		rec["lhand"] = built["weapons"].get("lhand", {})
		weapon_base = Chars.DIR.get_base_dir().get_base_dir()   # res://tiles
		# Name plate over the model's own crown, not twice the server's
		# collision height (too low on an orc, too high on a dwarf).
		var crown := Chars.crown(npc)
		if crown > 10.0 and crown < 200.0:
			rec["head"] = crown + HEAD_GAP
		_ensure_mipmaps(npc)
		_flatten_specular(npc)
	elif rec.has("fx"):
		# No mesh: an empty body carrying its looping effect (below).
		npc = Node3D.new()
	else:
		var src: Variant = _npc_protos[rec["glb"]]
		npc = src.instantiate() if src is PackedScene else src.duplicate()
		if npc == null:
			return
		Chars.unmirror(npc)
		weapon_base = base_dir_of(rec["glb"])
		var lift := _mesh_lift(rec)
		if lift != 0.0:
			for c in npc.get_children():
				if c is Node3D:
					(c as Node3D).position.y += lift
		# Once per distinct body: every instance of a prototype shares its
		# material resources, so the first one to arrive fixes them all.
		if not _specular_flat.has(rec["glb"]):
			_specular_flat[rec["glb"]] = true
			_flatten_specular(npc)
	npc.name = "npc_%d" % rec["id"]
	# Materials are shared and fixed once; the render layer is per instance.
	_character_layers(npc)
	_npc_root.add_child(npc)
	npc.position = rec["pos"]
	var theta: float = rec["heading"] * TAU / 65536.0
	# Godot forward for rotation.y = yaw is (-sin yaw, 0, -cos yaw); the
	# L2 facing (cos t, sin t) lands on world (x, z) after the axis swap.
	npc.rotation.y = atan2(-cos(theta), -sin(theta))
	if not rec["grounded"] and not rec.get("flying", false):
		# Snap the feet to the floor once; the result is kept in the record
		# so a respawn does not repeat the ray-cast.
		var y := _floor_under(npc.global_position)
		if y != INF:
			rec["pos"].y = y
			npc.position = rec["pos"]
			rec["grounded"] = true
	elif rec.get("flying", false):
		rec["pos"].y = _fly_y(rec["pos"])
		npc.position = rec["pos"]
	for n in _descendants(npc):
		if n is AnimationPlayer:
			var player: AnimationPlayer = n
			var names := player.get_animation_list()
			var pick := ""
			if rec.has("family"):
				pick = Chars.clip(player, "wait", rec["family"])
			for nm in names:
				if pick == "" and nm.to_lower().begins_with("wait"):
					pick = nm
					break
			if pick == "" and names.size() > 0:
				pick = names[0]
			if pick != "":
				var anim := player.get_animation(pick)
				anim.loop_mode = Animation.LOOP_LINEAR
				player.play(pick)
				# Spread the phase so a field of the same monster does
				# not breathe in lockstep.
				player.seek(randf() * anim.length, true)
			_npc_players.append([npc, player])
			break
	if rec.has("fx"):
		# The game draws the class's emitter at the actor, which stands
		# at the middle of its collision cylinder.
		var ffx = Effect.play(npc, str(rec["fx"]), npc.global_position + Vector3.UP * maxf(float(rec["ch"]), 15.0),
			Basis(), npc)
		if ffx != null:
			ffx.max_time = INF
			ffx.looping = true
			if str(rec["fx"]).begins_with("teleport"):
				# Side by side with the desktop Ziggurat (2026-12-17) its glow
				# and core span twice the StartSize effect.gd draws, and shine
				# far brighter than their Opacity (0.23-0.58, faded) gives.
				ffx.sprite_mul = 2.0    # the rings keep their size
				ffx.glow_mul = 4.0
			# Unreal draws an Emitter's parts in their list order (the dark
			# shadow disc first, the glows over it); all ours share one origin,
			# so their sort order was arbitrary and the disc hid the orb.
			var order := 0
			for c in ffx.get_children():
				if c is GeometryInstance3D:
					(c as GeometryInstance3D).sorting_offset = float(order) * 0.5
					order += 1
	else:
		_arm(npc, weapon_base, rec)
	if rec.has("appearance"):
		_enchant_glow(npc, int(rec.get("enchant", 0)), (rec["appearance"] as Dictionary).get("paperdoll", []))
	rec["node"] = npc
	_npc_alive += 1
	if rec.has("head_base"):
		rec["head"] = rec["head_base"]
		rec.erase("head_base")
	if int(rec.get("mount_npc", 0)) > 0:
		_apply_rec_mount(rec)
	if str(rec.get("anim", "wait")) != "wait":
		_npc_play(rec, str(rec["anim"]))
	if rec.has("appearance"):
		rec.erase("ave_big")      # its height was measured anew
	if rec.has("object_id"):
		_ave_body(int(rec["object_id"]))


static func base_dir_of(path: String) -> String:
	return path.get_base_dir()


## Weapon scenes by path (weapons/<mesh>.glb beside the NPC bodies), read
## once and instantiated per NPC.
var _weapon_protos := {}
var _weapon_warned := {}
var _armed := 0

## Hang the NPC's weapons on its skeleton. The server's template says what
## it carries (npc_batch.py copies rhand/lhand into the manifest, the same
## item ids NpcInfo will carry later), the manifest names the socket, and
## a BoneAttachment3D follows the bone through the animation, so the sword
## swings with the arm.
##
## Only the PLAYER rigs carry the sockets themselves (Weapon_R_Bone,
## Weapon_L_Bone, Shield_L_Bone, children of the hands). Every NPC rig -
## monsters, guards, merchants alike - has only the Biped hands and one
## "Shield Bone", so a socket that is missing falls back to the hand it
## belongs to, offset by the socket's rest transform measured on the human
## fighter (2.7 units out of the palm, turned so the grip lands in the
## hand); the Biped rigs share that convention. Item meshes are authored
## for the socket frame, so with the offset the same sword fits a guard's
## hand as it fits the player's.
const HAND_SOCKETS := {
	"Weapon_R_Bone": [
		["Weapon_R_Bone", Transform3D.IDENTITY],
		["Bip01 R Hand", Transform3D(Basis(Quaternion(0.5261, 0.5012, -0.4767, -0.4948)), Vector3(2.692, 1.219, 0.524))],
		["Bip01_R_Hand", Transform3D(Basis(Quaternion(0.5261, 0.5012, -0.4767, -0.4948)), Vector3(2.692, 1.219, 0.524))]],
	"Weapon_L_Bone": [
		["Weapon_L_Bone", Transform3D.IDENTITY],
		["Bip01 L Hand", Transform3D(Basis(Quaternion(0.5261, -0.5012, -0.4767, 0.4948)), Vector3(2.692, -1.219, 0.524))],
		["Bip01_L_Hand", Transform3D(Basis(Quaternion(0.5261, -0.5012, -0.4767, 0.4948)), Vector3(2.692, -1.219, 0.524))]],
	"Shield_L_Bone": [
		["Shield_L_Bone", Transform3D.IDENTITY],
		["Shield Bone", Transform3D.IDENTITY],
		["Bip01 L Hand", Transform3D(Basis(Quaternion(0.6915, 0.7222, -0.0093, -0.0128)), Vector3(0.225, 0.044, -2.147))]],
}

func _arm(npc: Node, base: String, rec: Dictionary) -> void:
	var skel: Skeleton3D = null
	for n in _descendants(npc):
		if n is Skeleton3D:
			skel = n
			break
	if skel == null:
		return
	# [socket, file]: each hand's item, and a dual weapon's / fist's LEFT
	# piece (Weapongrp's second mesh; it was never hung, so dual swords and
	# fists showed in the right hand only). NPC manifests predate glb_l:
	# theirs is found by the server's weapon id (NpcInfo) in the gear index.
	var hang := []
	for slot in ["rhand", "lhand"]:
		var item: Dictionary = rec.get(slot, {})
		if not item.is_empty():
			hang.append([str(item.get("bone", "")), base.path_join(str(item.get("glb", "")))])
	var rh: Dictionary = rec.get("rhand", {})
	if not rh.is_empty() and (rec.get("lhand", {}) as Dictionary).is_empty():
		var left := str(rh.get("glb_l", ""))
		var left_base := base
		if left == "":
			left = Chars.left_hand(int(rec.get("rhand_id", 0)))
			left_base = Chars.DIR.get_base_dir().get_base_dir()
		if left != "":
			hang.append(["Weapon_L_Bone", left_base.path_join(left)])
	for pair in hang:
		var socket := str(pair[0])
		var bone_name := ""
		var offset := Transform3D.IDENTITY
		for cand in HAND_SOCKETS.get(socket, [[socket, Transform3D.IDENTITY]]):
			if skel.find_bone(cand[0]) >= 0:
				bone_name = cand[0]
				offset = cand[1]
				break
		if bone_name == "":
			continue
		var path := str(pair[1])
		if not _weapon_protos.has(path):
			var twin := "" if _no_import else _imported_twin(path)
			_weapon_protos[path] = load(twin) if twin != "" else 				(_load_glb(path) if FileAccess.file_exists(path) else null)
		var src: Variant = _weapon_protos[path]
		if src == null:
			if not _weapon_warned.has(path):
				_weapon_warned[path] = true
				push_warning("weapon not found: %s" % path)
			continue
		var weapon: Node = src.instantiate() if src is PackedScene else src.duplicate()
		var att := BoneAttachment3D.new()
		att.bone_name = bone_name
		skel.add_child(att)
		var holder := Node3D.new()
		holder.transform = offset
		att.add_child(holder)
		holder.add_child(weapon)
		_armed += 1
		if not _specular_flat.has(path):
			_specular_flat[path] = true
			_flatten_specular(weapon)
		_character_layers(weapon)


## For nameplates.gd, which projects every live record each frame.
func npc_records() -> Array:
	return _npc_records


## Is the straight line from `from` to `to` blocked by the world? Only the
## static collision counts: characters carry no shapes and water is kept
## out of the body, so a plate across a lake still shows.
func occluded(from: Vector3, to: Vector3) -> bool:
	if not _any_collision():
		return false
	var hit := get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(from, to))
	return not hit.is_empty()


func _free_record(rec: Dictionary) -> void:
	if is_same(rec, target):
		_clear_target()
	var npc: Node = rec["node"]
	for i in range(_npc_players.size() - 1, -1, -1):
		if _npc_players[i][0] == npc:
			_npc_players.remove_at(i)
	npc.queue_free()
	rec["node"] = null
	_npc_alive -= 1


## Height of the floor under a point, from knee height downwards, or INF.
## A flyer's height (as player.gd fly_y): on the highest floor up to 150
## above it (paving over terrain) when within 100 of it, else its own.
func _fly_y(at: Vector3) -> float:
	var y := _floor_under(at + Vector3(0.0, 120.0, 0.0))
	return y if y != INF and at.y - y < 100.0 else at.y


func _floor_under(at: Vector3) -> float:
	if not _any_collision():
		return INF
	var space := get_world_3d().direct_space_state
	var from := at + Vector3(0.0, 30.0, 0.0)
	# Long enough to reach a lake bed from a spawn set at water level.
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from,
		from + Vector3(0.0, -3000.0, 0.0)))
	return hit.position.y if not hit.is_empty() else INF


## Trimesh collision for everything in the tile, built once on demand.
##
## Static meshes, batched instances, BSP and terrain all become shapes on one
## StaticBody3D. Shapes are shared per mesh, so the cost is one BVH per
## distinct mesh, not per placement. This is what lets NPCs stand on the
## floor and, later, the player walk on it.

## True when every surface of a mesh is alpha-blended: such a mesh is
## water, a waterfall or a glow, never a floor.
static func _all_translucent(mesh: Mesh) -> bool:
	var n := mesh.get_surface_count()
	if n == 0:
		return false
	for si in n:
		if not _is_translucent(mesh.surface_get_material(si)):
			return false
	return true


## See-through-and-sorted, as opposed to the alpha SCISSOR cut-outs that
## give foliage its shape. The glTF importer gives a BLEND material
## TRANSPARENCY_ALPHA_DEPTH_PRE_PASS (4), not TRANSPARENCY_ALPHA (1), which
## is why an equality test against the latter matched nothing.
static func _is_translucent(m: Material) -> bool:
	if m == null:
		return false
	var tr = m.get_meta("transparency", m.transparency if m is BaseMaterial3D else -1)
	return tr in [BaseMaterial3D.TRANSPARENCY_ALPHA,
		BaseMaterial3D.TRANSPARENCY_ALPHA_HASH,
		BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS]


## A mesh's collision without its alpha cut-out surfaces: a tree's leaves
## (and grass, bushes) are drawn with a scissor cut-out and have no
## collision in the game, so a tap goes through the canopy to the ground
## and nobody walks up a tree; the trunk still blocks. Fully translucent
## meshes never get here (_all_translucent).
static func _is_cutout(m: Material) -> bool:
	if m == null:
		return false
	return m.get_meta("transparency", m.transparency if m is BaseMaterial3D else -1) 		== BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR


static func _solid_shape(mesh: Mesh) -> Shape3D:
	var cut := false
	for si in mesh.get_surface_count():
		var m := mesh.surface_get_material(si)
		if _is_cutout(m):
			cut = true
	if not cut:
		return mesh.create_trimesh_shape()
	var faces := PackedVector3Array()
	for si in mesh.get_surface_count():
		var m := mesh.surface_get_material(si)
		if _is_cutout(m) or _is_translucent(m):
			continue
		var arr := mesh.surface_get_arrays(si)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx = arr[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and idx.size() > 0:
			for i in idx:
				faces.append(v[i])
		else:
			faces.append_array(v)
	# All cut-out (a grate, a gate, a sign): solid as it is drawn.
	if faces.is_empty():
		return mesh.create_trimesh_shape()
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	return shape


## The flat faces of a mesh that _solid_shape leaves out (bars, glass, ice):
## floors, where the server's geodata says one walks on them. Leaves and
## other small pieces are not.
static func _flat_see_through(mesh: Mesh) -> PackedVector3Array:
	var out := PackedVector3Array()
	if mesh.get_aabb().size.x * mesh.get_aabb().size.z < 4096.0:
		return out
	var n := mesh.get_surface_count()
	var all_cut := true
	for si in n:
		if not _is_cutout(mesh.surface_get_material(si)):
			all_cut = false
	if all_cut:
		return out              # solid as it is drawn (_solid_shape)
	for si in n:
		var m := mesh.surface_get_material(si)
		if not (_is_cutout(m) or _is_translucent(m)):
			continue
		if m != null and str(m.resource_name).to_lower().contains("water"):
			continue
		var arr := mesh.surface_get_arrays(si)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx = arr[Mesh.ARRAY_INDEX]
		if not idx is PackedInt32Array or idx.size() == 0 or idx.size() > 30000:
			continue
		for i in range(0, idx.size() - 2, 3):
			var a: Vector3 = v[idx[i]]
			var b: Vector3 = v[idx[i + 1]]
			var c: Vector3 = v[idx[i + 2]]
			var x := (b - a).cross(c - a)
			# The mesh may be scaled when placed: small ones go there.
			if absf(x.y) > 0.7 * x.length() and x.length() > 400.0:
				out.append(a)
				out.append(b)
				out.append(c)
	return out


func _glass_floors(t: Dictionary, body: StaticBody3D, glass: Array) -> void:
	var parts := str(t["key"]).split("_")
	if parts.size() != 2:
		return
	_geo.content = get_node_or_null("/root/Content")
	if not await _geo.ready_for(Vector2i(int(parts[0]), int(parts[1])), get_tree()):
		return
	if not is_instance_valid(body):
		return
	var faces := PackedVector3Array()
	var to_body := body.global_transform.affine_inverse()
	for g in glass:
		var node = g[1]
		if not is_instance_valid(node):
			continue
		var places: Array = []
		if node is MultiMeshInstance3D:
			for i in node.multimesh.instance_count:
				places.append(node.global_transform * node.multimesh.get_instance_transform(i))
		else:
			places.append((node as Node3D).global_transform)
		var f: PackedVector3Array = g[0]
		for xf in places:
			for i in range(0, f.size(), 3):
				var a: Vector3 = xf * f[i]
				var b: Vector3 = xf * f[i + 1]
				var c: Vector3 = xf * f[i + 2]
				if (b - a).cross(c - a).length() < 3000.0:
					continue
				var mid := (a + b + c) / 3.0
				var on := 0
				for q in [mid, (mid + a) * 0.5, (mid + b) * 0.5, (mid + c) * 0.5]:
					if absf(_geo.floor_at(q) - q.y) < 16.0:
						on += 1
				if on >= 2:
					faces.append(to_body * a)
					faces.append(to_body * b)
					faces.append(to_body * c)
	if faces.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(faces)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.name = "glass_floors"
	body.add_child(cs)
	print("[collision] %s: %d see-through floor faces" % [t["key"], faces.size() / 3])


func _build_collision(t: Dictionary, initial: bool) -> StaticBody3D:
	if t["body"] != null:
		return t["body"]
	var t0 := Time.get_ticks_msec()
	var body := StaticBody3D.new()
	body.name = "Collision_" + t["key"]
	add_child(body)
	var shapes := {}
	var count := 0
	var glass: Array = []       # [faces, node]: see-through floors, see _glass_floors
	var glass_of := {}
	var roots: Array = [t["world"]]
	# The terrain is one height field, not 64 triangle meshes: Godot's
	# HeightMapShape3D takes the heights the terrain already holds and
	# builds in a moment, where 64 trimesh BVHs were most of this stage.
	if t["terrain"] != null and _terrain_collision(t["terrain"], body):
		count += 1
	# Building a trimesh shape (its BVH) is the expensive part, once per
	# distinct mesh; the placements only reference it. So the shapes are
	# built first, a few per frame on a streamed tile, then the nodes.
	var entries: Array = []
	for root in roots:
		for n in _descendants(root):
			var mi := n as MeshInstance3D
			var mmi := n as MultiMeshInstance3D
			var mesh: Mesh = null
			if mi != null:
				mesh = mi.mesh
			elif mmi != null and mmi.multimesh != null:
				mesh = mmi.multimesh.mesh
			if mesh == null:
				continue
			if not String(n.name).to_lower().contains("water"):
				if not glass_of.has(mesh):
					glass_of[mesh] = _flat_see_through(mesh)
				if not (glass_of[mesh] as PackedVector3Array).is_empty():
					glass.append([glass_of[mesh], n])
			# You cannot stand on water, a waterfall or a light shaft.
			if String(n.name).begins_with("bspwater") or _all_translucent(mesh):
				continue
			# Nor are you stopped by what the map lets characters walk
			# through (flames, banners, doorway decorations...).
			if n.has_meta("walk_through") or _walk_through(t).has(String(n.name)):
				continue
			var rid := mesh.get_rid()
			var fresh := not shapes.has(rid)
			if fresh:
				shapes[rid] = _solid_shape(mesh)
			entries.append(n)
			if fresh:
				await _budget(initial,
					0.85 + 0.08 * minf(float(shapes.size()) / 600.0, 1.0),
					"Collision shapes %d" % shapes.size())
	for n in entries:
			var mi := n as MeshInstance3D
			var mmi := n as MultiMeshInstance3D
			var mesh: Mesh = mi.mesh if mi != null else mmi.multimesh.mesh
			var shape: Shape3D = shapes[mesh.get_rid()]
			await _budget(initial,
				0.93 + 0.04 * minf(float(count) / 1600.0, 1.0),
				"Collision %d" % count)
			if mi != null:
				var cs := CollisionShape3D.new()
				cs.shape = shape
				cs.name = n.name
				body.add_child(cs)
				cs.global_transform = mi.global_transform
				count += 1
			else:
				var base := mmi.global_transform
				for i in mmi.multimesh.instance_count:
					var cs := CollisionShape3D.new()
					cs.shape = shape
					cs.name = "%s_%d" % [n.name, i]
					body.add_child(cs)
					cs.global_transform = base * mmi.multimesh.get_instance_transform(i)
					count += 1
	t["body"] = body
	if not glass.is_empty():
		_glass_floors(t, body, glass)     # by itself: the geodata may have to come first
	print("[collision] %s: %d shapes from %d meshes in %d ms" % [
		t["key"], count, shapes.size(), Time.get_ticks_msec() - t0])
	return body


## Drop every placed NPC onto the surface under it.
##
## The server's spawn z is only approximate (its geodata is coarse), and the
## real client keeps pawns on the floor with its own collision. Measured on
## Gludio: feet sat 1 to 18 units above the pavement after the collision
## height correction alone. Cast from knee height downwards so a sunken
## floor is found too and an awning overhead is not.
func _ground_npcs() -> void:
	pass


func _measure(root: Node) -> Dictionary:
	var meshes := 0
	var surfaces := 0
	var tris := 0
	var aabb := AABB()
	var first := true
	# Triangle counts per distinct mesh, from the cheap length queries.
	# surface_get_arrays() copies every vertex and index back from the
	# renderer, and doing that for 5000 surfaces cost 3 to 4 seconds of
	# every launch, more than loading the tile itself.
	var tri_cache := {}
	for n in _descendants(root):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		meshes += 1
		var m := mi.mesh
		surfaces += m.get_surface_count()
		var rid := m.get_rid()
		if not tri_cache.has(rid):
			var t := 0
			var am := m as ArrayMesh
			for s in m.get_surface_count():
				if am != null:
					var il := am.surface_get_array_index_len(s)
					t += (il if il > 0 else am.surface_get_array_len(s)) / 3
			tri_cache[rid] = t
		tris += tri_cache[rid]
		var box := mi.global_transform * m.get_aabb()
		aabb = box if first else aabb.merge(box)
		first = false
	return {"meshes": meshes, "surfaces": surfaces, "triangles": tris,
		"aabb": aabb}


func _descendants(n: Node) -> Array:
	var out := [n]
	for c in n.get_children():
		out.append_array(_descendants(c))
	return out



## Make sure every material texture has mipmaps and anisotropic filtering.
##
## Textures loaded at runtime through GLTFDocument arrive as plain images with
## no mip chain, whatever the glTF sampler asks for. Without mips a distant
## wall samples single texels, so detail turns into sparkling high-contrast
## noise that reads as "low quality at distance". The terrain never showed it
## because terrain.gd builds its own texture arrays and generates mips there.
## Characters are lit by the sun and the ambient only, like the world.
##
## The world has the map's placed lights BAKED in (light_bake.py) and sits
## on render layer 2, out of their reach; characters used to stay on layer
## 1, where the same lights hit them dynamically, up to eight per pixel.
## Beside a lamp that tinted and blew out the armour in a way the walls
## next to it never showed - 'doesn't look normal'. Layer 3 is out of every
## placed light's cull mask, so a character gets exactly the light its
## surroundings get, and the phone no longer evaluates eight lights on
## every character pixel.
##
## Specular is off as well: Unreal 2 had no specular term for characters,
## and Godot's Schlick-GGX Fresnel drew gold outlines down every edge and
## UV seam in the light's own colour.
const CHARACTER_LAYER := 4   # render layer 3

## Put every mesh of a character (or its weapon) on CHARACTER_LAYER, per
## instance: out of the placed lights and the sun, lit by the fixed
## character lights. _flatten_specular does this too, but it runs once per
## body type, and the layer is not shared between instances.
func _character_layers(root: Node) -> void:
	for n in _descendants(root):
		if n is GeometryInstance3D:
			(n as GeometryInstance3D).layers = CHARACTER_LAYER


func _flatten_specular(root: Node) -> int:
	var seen := {}
	for n in _descendants(root):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		mi.layers = CHARACTER_LAYER
		for si in mi.mesh.get_surface_count():
			var std := mi.mesh.surface_get_material(si) as BaseMaterial3D
			if std == null or seen.has(std.get_rid()):
				continue
			seen[std.get_rid()] = true
			std.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return seen.size()


func _ensure_mipmaps(root: Node) -> int:
	var seen := {}
	var fixed := 0
	for n in _descendants(root):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		for si in mi.mesh.get_surface_count():
			var mat := mi.mesh.surface_get_material(si)
			var std := mat as BaseMaterial3D
			if std == null:
				continue
			std.texture_filter = 				BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
			if _cull_mode >= 0:
				std.cull_mode = _cull_mode as BaseMaterial3D.CullMode
			var tex := std.albedo_texture
			if tex == null or seen.has(tex.get_rid()):
				continue
			seen[tex.get_rid()] = true
			# Imported textures already carry mipmaps and are compressed;
			# get_image() on one would decompress it for nothing.
			if not (tex is ImageTexture):
				continue
			var img := tex.get_image()
			if img == null or img.has_mipmaps():
				continue
			img.generate_mipmaps()
			var repl := ImageTexture.create_from_image(img)
			std.albedo_texture = repl
			fixed += 1
	if fixed:
		print("[textures] generated mipmaps for %d textures" % fixed)
	return fixed

## Collapse repeated meshes into MultiMeshInstance3D.
##
## A tile places a couple of thousand props drawn from a few hundred distinct
## meshes, and glTF gives every placement its own node. That is one draw call
## per surface per placement, which is the single thing most likely to sink
## framerate on a phone: mobile GPUs are far more sensitive to draw call count
## than to triangle count. Grouping by shared mesh turns each repeated prop
## into one call per surface regardless of how many copies exist.
##
## Returns how many nodes were collapsed.
## The tile's placements that do not block characters (the map's
## bCollideActors / bBlockActors / bBlockPlayers off): converter
## nocollide_export.py <tile>.nocollide.json, node names.
func _walk_through(t: Dictionary) -> Dictionary:
	if not t.has("walk_through"):
		var set := {}
		var path := str(t.get("path", "")).get_basename() + ".nocollide.json"
		if path != ".nocollide.json" and FileAccess.file_exists(path):
			var v = JSON.parse_string(FileAccess.get_file_as_string(path))
			if v is Array:
				for nm in v:
					set[str(nm)] = true
		t["walk_through"] = set
	return t["walk_through"]


func _batch_instances(t: Dictionary, root: Node) -> int:
	var groups := {}
	for n in _descendants(root):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		if t["doors"].has(mi.name):
			continue  # posed individually, never batched
		# Mirrored placements (negative scale, e.g. Giran's plaza walls) stay
		# single: a MeshInstance3D flips its winding for a negative
		# determinant, a MultiMesh instance does not, so in a batch they
		# render inside-out and the outer walls vanish.
		if mi.global_transform.basis.determinant() < 0.0:
			continue
		var o := mi.global_position
		# Walk-through placements batch apart, so their batch can stay out
		# of the collision.
		var through := _walk_through(t).has(String(mi.name))
		var key := "%d:%d:%d%s" % [mi.mesh.get_rid().get_id(),
			floori(o.x / WORLD_CELL), floori(o.z / WORLD_CELL), ":w" if through else ""]
		if not groups.has(key):
			groups[key] = {"mesh": mi.mesh, "nodes": []}
		groups[key]["nodes"].append(mi)

	var collapsed := 0
	for key in groups:
		var nodes: Array = groups[key]["nodes"]
		if nodes.size() < 2:
			continue
		var mesh: Mesh = groups[key]["mesh"]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true  # per-placement baked light, see _bake_lights
		mm.mesh = mesh
		mm.instance_count = nodes.size()
		for i in nodes.size():
			mm.set_instance_color(i, Color.WHITE)  # white = unlit

		var box := AABB()
		var local := mesh.get_aabb()
		for i in nodes.size():
			var mi: MeshInstance3D = nodes[i]
			var xf := mi.global_transform
			mm.set_instance_transform(i, xf)
			var b := xf * local
			box = b if i == 0 else box.merge(b)

		var mmi := MultiMeshInstance3D.new()
		if key.ends_with(":w"):
			mmi.set_meta("walk_through", true)
		mmi.multimesh = mm
		mmi.name = "batch_%s_%s" % [mesh.resource_name, key.replace(":", "_")]
		# Without this the batch is culled against the origin-relative bounds
		# of the first instance and pops in and out at tile scale.
		mmi.custom_aabb = box
		t["world"].add_child(mmi)

		for mi: MeshInstance3D in nodes:
			mi.get_parent().remove_child(mi)
			mi.queue_free()
			collapsed += 1
	return collapsed


## Gates and door leaves are flat one-sided panels (the catacomb and
## necropolis SSQ_*_Gatedoor: every face points out of the room), so from
## inside they were not drawn at all and the room looked open (2026-12-16).
## Their meshes get two-sided copies of their materials; the walls that use
## the same textures keep the one-sided originals. Batched instances share
## the mesh, so this runs before _batch_instances and covers them too.
var _two_sided_mats := {}

func _two_sided_gates(root: Node) -> void:
	var changed := 0
	for n in _descendants(root):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null or mi.mesh.has_meta("two_sided"):
			continue
		var name := mi.mesh.resource_name.to_lower()
		var gate := name.contains("gatedoor") or name.contains("door") or name.ends_with("_gate")
		mi.mesh.set_meta("two_sided", true)
		var am := mi.mesh as ArrayMesh
		if am == null:
			continue
		var any := false
		for si in am.get_surface_count():
			var m := am.surface_get_material(si) as BaseMaterial3D
			if m == null or m.cull_mode == BaseMaterial3D.CULL_DISABLED:
				continue
			# a gate or door whole, elsewhere what the client marks two-sided (fx/two_sided_mats.gd)
			if not gate and not TwoSidedMats.NAMES.has(m.resource_name):
				continue
			any = true
			var key := m.get_instance_id()
			if not _two_sided_mats.has(key):
				var dup := m.duplicate() as BaseMaterial3D
				dup.cull_mode = BaseMaterial3D.CULL_DISABLED
				_two_sided_mats[key] = dup
			am.surface_set_material(si, _two_sided_mats[key])
		if any:
			changed += 1
	if changed > 0:
		print("[gates] %d gate/door meshes drawn two-sided" % changed)


# ------------------------------------------------------------------ doors
#
# Doors and gates are Mover actors in the map, exported as ordinary
# placements in their closed pose plus <tile>.doors.json with the open pose
# and the server door they match (Doors.xml, by position). Here they are
# posed by the server's default state; the network layer will later drive
# them from door status packets through set_door().
var _doors_open := false

func _load_doors(t: Dictionary, tile_path: String, root: Node) -> void:
	var jf := tile_path.get_basename() + ".doors.json"
	if not FileAccess.file_exists(jf):
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	for rec: Dictionary in parsed.get("doors", []):
		t["doors"][String(rec["node"])] = rec
	for n in _descendants(root):
		if n is MeshInstance3D and t["doors"].has(n.name):
			t["door_nodes"][n.name] = n


func _pose_doors(t: Dictionary) -> void:
	var opened := 0
	for name in t["door_nodes"]:
		var rec: Dictionary = t["doors"][name]
		# --doors-open poses every door open, to check the swing direction.
		if bool(rec.get("defaultOpen", false)) or _doors_open:
			set_door(name, true)
			opened += 1
	if not t["doors"].is_empty():
		print("[doors] %s: %d doors, %d found in the scene, %d default open" % [
			t["key"], t["doors"].size(), t["door_nodes"].size(), opened])


## Pose a door by node name: its open or closed matrix from the export;
## its collision shape (named after the mesh) follows, so an open door can
## be walked through and a closed one cannot.
func set_door(name: String, open: bool) -> void:
	var mi: MeshInstance3D = null
	var rec := {}
	var body: Node = null
	for key in _tiles:
		var t: Dictionary = _tiles[key]
		if t["door_nodes"].has(name):
			mi = t["door_nodes"][name]
			rec = t["doors"][name]
			body = t.get("body")
			break
	if mi == null:
		return
	var m: Array = rec["open"] if open else rec["closed"]
	# glTF column-major 4x4 -> Transform3D (same swapped space as the tile).
	mi.transform = Transform3D(
		Vector3(m[0], m[1], m[2]), Vector3(m[4], m[5], m[6]),
		Vector3(m[8], m[9], m[10]), Vector3(m[12], m[13], m[14]))
	if body != null and is_instance_valid(body):
		var cs := body.get_node_or_null(NodePath(name)) as CollisionShape3D
		if cs != null:
			cs.global_transform = mi.global_transform


## Door node name for a server door id, or "" (for the network layer).
func door_for_server_id(id: int) -> String:
	for key in _tiles:
		var doors: Dictionary = _tiles[key]["doors"]
		for name in doors:
			if int(doors[name].get("serverId", 0)) == id:
				return name
	return ""


## Cut the tile's one BSP mesh (every building floor, wall and pavement of
## the town in a single node) into WORLD_CELL squares by triangle centroid,
## one MeshInstance3D per cell with the same materials. Vertices are
## compacted per cell so memory does not multiply. Returns the cell count.
func _split_bsp(root: Node, initial: bool = true) -> int:
	var src: MeshInstance3D = null
	for n in _descendants(root):
		if n is MeshInstance3D and n.name == "bsp" and n.mesh != null:
			src = n
			break
	if src == null:
		return 0
	var t0 := Time.get_ticks_msec()
	var mesh := src.mesh
	var xf := src.global_transform
	# cell key -> ArrayMesh under construction. Translucent surfaces (the
	# water) go into a parallel set, because they must not become
	# collision: the lake surface is BSP geometry like the pavement, so
	# with it in the collision body the floor ray landed on the water and
	# the character walked across the lake instead of swimming in it.
	var cells := {}
	var wet := {}
	# The surfaces' arrays come off the mesh here (a native call each); the
	# bucketing and remapping - a GDScript loop over every triangle, which a
	# big surface made one 100+ ms frame on a phone - runs on a worker
	# thread; the cell meshes are assembled here again, a few per frame.
	var surfaces: Array = []
	for si in mesh.get_surface_count():
		await _budget(initial)
		var arrays: Array = mesh.surface_get_arrays(si)
		var idx0: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		if idx0.is_empty():
			continue
		var mat := mesh.surface_get_material(si)
		if src.get_surface_override_material(si) != null:
			mat = src.get_surface_override_material(si)
		if _debug_mats:
			print("[mat] %s class=%s transparency=%s blend=%s cull=%s" % [
				mat.resource_name if mat != null else "<null>",
				mat.get_class() if mat != null else "-",
				mat.transparency if mat is BaseMaterial3D else "-",
				mat.blend_mode if mat is BaseMaterial3D else "-",
				mat.cull_mode if mat is BaseMaterial3D else "-"])
		surfaces.append([arrays, mat, _is_translucent(mat)])
	var job := {}
	var task := WorkerThreadPool.add_task(_split_job.bind(surfaces, xf, job), false, "bsp split")
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	for piece in job.get("pieces", []):
		await _budget(initial)
		# piece: [translucent, cell, arrays, material]
		var into := wet if piece[0] else cells
		var key: Vector2i = piece[1]
		if not into.has(key):
			into[key] = ArrayMesh.new()
		var am: ArrayMesh = into[key]
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, piece[2])
		am.surface_set_material(am.get_surface_count() - 1, piece[3])
	var parent := src.get_parent()
	for key in cells:
		var mi := MeshInstance3D.new()
		mi.name = "bsp_%d_%d" % [key.x, key.y]
		mi.mesh = cells[key]
		parent.add_child(mi)
		mi.global_transform = xf
	for key in wet:
		var mi := MeshInstance3D.new()
		# _build_collision skips anything named bspwater: see above.
		mi.name = "bspwater_%d_%d" % [key.x, key.y]
		mi.mesh = wet[key]
		parent.add_child(mi)
		mi.global_transform = xf
	parent.remove_child(src)
	src.queue_free()
	print("[bsp] split into %d cells of %d units (%d water) in %d ms" % [
		cells.size(), int(WORLD_CELL), wet.size(), Time.get_ticks_msec() - t0])
	return cells.size() + wet.size()


## Worker thread: bucket every surface's triangles by the world cell their
## centroid falls in and remap each bucket to a compact vertex set. Pure
## data in, pure data out (job["pieces"]): no nodes, no GPU.
static func _split_job(surfaces: Array, xf: Transform3D, job: Dictionary) -> void:
	var pieces: Array = []
	for surf in surfaces:
		var arrays: Array = surf[0]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var buckets := {}
		for t in range(0, idx.size() - 2, 3):
			var c := xf * ((verts[idx[t]] + verts[idx[t + 1]] + verts[idx[t + 2]]) / 3.0)
			var key := Vector2i(floori(c.x / WORLD_CELL), floori(c.z / WORLD_CELL))
			if not buckets.has(key):
				buckets[key] = PackedInt32Array()
			var b: PackedInt32Array = buckets[key]
			b.append(idx[t])
			b.append(idx[t + 1])
			b.append(idx[t + 2])
			buckets[key] = b
		for key in buckets:
			var sub: PackedInt32Array = buckets[key]
			var remap := {}
			var order := PackedInt32Array()
			var new_idx := PackedInt32Array()
			new_idx.resize(sub.size())
			for i in sub.size():
				var v := sub[i]
				if not remap.has(v):
					remap[v] = order.size()
					order.append(v)
				new_idx[i] = remap[v]
			var out := []
			out.resize(Mesh.ARRAY_MAX)
			for a in Mesh.ARRAY_MAX:
				if a == Mesh.ARRAY_INDEX or arrays[a] == null:
					continue
				out[a] = _gather(arrays[a], order, 4 if a == Mesh.ARRAY_TANGENT else 1)
			out[Mesh.ARRAY_INDEX] = new_idx
			pieces.append([surf[2], key, out, surf[1]])
	job["pieces"] = pieces


## Pick the elements of a vertex attribute array in `order`; `stride`
## values per vertex for the flat tangent array.
static func _gather(arr: Variant, order: PackedInt32Array, stride: int) -> Variant:
	var n := order.size()
	if arr is PackedVector3Array:
		var o3 := PackedVector3Array()
		o3.resize(n)
		for i in n:
			o3[i] = arr[order[i]]
		return o3
	if arr is PackedVector2Array:
		var o2 := PackedVector2Array()
		o2.resize(n)
		for i in n:
			o2[i] = arr[order[i]]
		return o2
	if arr is PackedColorArray:
		var oc := PackedColorArray()
		oc.resize(n)
		for i in n:
			oc[i] = arr[order[i]]
		return oc
	if arr is PackedFloat32Array:
		var of := PackedFloat32Array()
		of.resize(n * stride)
		for i in n:
			for k in stride:
				of[i * stride + k] = arr[order[i] * stride + k]
		return of
	if arr is PackedInt32Array:
		var oi := PackedInt32Array()
		oi.resize(n * stride)
		for i in n:
			for k in stride:
				oi[i * stride + k] = arr[order[i] * stride + k]
		return oi
	if arr is PackedByteArray:
		var ob := PackedByteArray()
		ob.resize(n * stride)
		for i in n:
			for k in stride:
				ob[i * stride + k] = arr[order[i] * stride + k]
		return ob
	return null


# -------------------------------------------------------------------- scene

## The client's sky. Lineage 2 does not paint its sky with a gradient; it
## renders a small "sky room" from Maps/SkyLevel.unr - a 768-unit box of
## BSP sheets carrying the cloud layers, a haze ring, star fields and the
## moons from Textures/L2_Skies.utx - through the SkyZoneInfo's camera, so
## the clouds have depth and drift (TexPanners). scene_export.py exports
## that room like a tile to out/sky/SkyLevel.glb; here it is scaled to
## SKY_RADIUS around the camera's position (never its rotation), drawn
## unshaded, out of the fog and the lights, with its layers blended as the
## client blends them. Godot's procedural sky stays underneath as the sky
## colour, which in the client is the zone's colour anyway. The night
## layers (stars, moons) are kept but hidden until there is a clock.
const SKY_RADIUS := 44000.0    # box corners at 76000 < FAR_PLANE, faces behind every tile
## The eye is the SkyZoneInfo actor's location (L2 324, 264435, 24535), not
## the room's centre: the cloud sheets hang above it and the haze ring
## around it, and 100 units off here is 11 000 in the sky.
const SKY_ROOM_CENTRE := Vector3(324.0, 24535.0, 264435.0)   # y-up world
const SKY_ROOM_HALF := 384.0
const SKY_DRIFT := 0.0035      # UV per second, the TexPanners' rate
var _sky: Node3D = null
var _sky_haze: Array = []      # the haze ring: white, so it is the fog's own colour
var _sky_drift: Array = []     # ShaderMaterials whose UV drifts (the clouds)

func _sky_path() -> String:
	if ResourceLoader.exists("res://tiles/sky/SkyLevel.glb", "PackedScene"):
		return "res://tiles/sky/SkyLevel.glb"
	var os_path := _world_dir.get_base_dir().path_join("sky").path_join("SkyLevel.glb")
	if FileAccess.file_exists(os_path):
		return os_path
	return ""


## Every sky surface is drawn through this: unshaded, out of the fog, and
## pushed to the FAR PLANE in the vertex stage, so the world wins wherever
## it is drawn and the room shows only where nothing is. That is how the
## client uses the room - a backdrop, never depth-tested against the world -
## and it matters: the haze ring is a disc one unit under the eye, which the
## room's scale turns into a sheet hanging a hundred units under the camera;
## depth-tested, it covered the whole floor whenever the camera looked down.
## Godot's RD renderers use reverse Z, so "far" is a depth of zero.
const SKY_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, fog_disabled, %s;
uniform sampler2D tex : source_color, repeat_enable, filter_linear_mipmap;
uniform vec4 tint : source_color = vec4(1.0);
uniform vec2 uv_offset = vec2(0.0);
void vertex() {
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	POSITION.z = %s * POSITION.w;
}
void fragment() {
	vec4 c = texture(tex, UV + uv_offset) * tint;
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
"""
var _sky_shaders := {}

func _sky_material(tex: Texture2D, additive: bool, tint: Color) -> ShaderMaterial:
	var key := "add" if additive else "mix"
	if not _sky_shaders.has(key):
		var sh := Shader.new()
		# At the far plane: 0 in the Mobile renderer's reversed depth, -1 in
		# Compatibility's (the browser build; measured) - there 0 was half
		# way, and the dome covered the near ground (a flat lavender slab).
		var far := "-0.99999" if RenderingServer.get_current_rendering_method() == "gl_compatibility" else "0.00001"
		if _args.has("sky-z"):
			far = str(_args["sky-z"])
		sh.code = SKY_SHADER % ["blend_add" if additive else "blend_mix", far]
		_sky_shaders[key] = sh
	var m := ShaderMaterial.new()
	m.shader = _sky_shaders[key]
	m.set_shader_parameter("tex", tex)
	m.set_shader_parameter("tint", tint)
	return m


func _build_sky() -> void:
	var path := _sky_path()
	if path == "" or _args.has("no-sky"):
		return
	var room := _load_glb(path)
	if room == null:
		return
	_sky = Node3D.new()
	_sky.name = "Sky"
	add_child(_sky)
	var k := SKY_RADIUS / SKY_ROOM_HALF
	var inner := Node3D.new()
	inner.scale = Vector3.ONE * k
	inner.position = -SKY_ROOM_CENTRE * k
	_sky.add_child(inner)
	inner.add_child(room)
	_ensure_mipmaps(room)
	var shown := 0
	var hidden := 0
	for n in _descendants(room):
		var mi := n as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.layers = 2
		# One node, a surface per material: each gets the backdrop shader
		# with the blend the client uses for that layer.
		for si in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(si) as StandardMaterial3D
			if src == null or src.albedo_texture == null:
				continue
			var name := src.resource_name.to_lower()
			var m: ShaderMaterial = null
			if name.contains("skybackgroundcolor") or name.contains("starfield") \
					or name.contains("moon"):
				# The backdrop (a white sheet the engine tints with the zone
				# colour: Godot's sky is that colour here) and the night
				# layers, which wait for a day/night clock.
				hidden += 1
				m = _sky_material(src.albedo_texture, name.contains("skybackgroundcolor") == false, Color(1, 1, 1, 0))
				if not name.contains("skybackgroundcolor"):
					_sky_night.append(m)
			elif name.contains("cloud_final10") or name.contains("cloud_final11"):
				# OutputBlending Translucent in the client: dark = clear.
				m = _sky_material(src.albedo_texture, true, Color(1, 1, 1, 0.5))
			else:
				# Cloud_Final and the haze ring: soft alpha, drifting.
				m = _sky_material(src.albedo_texture, false, Color.WHITE)
				_sky_drift.append(m)
				if name.contains("hazering"):
					_sky_haze.append(m)
			# Same depth for every layer, so the order is the priority: the
			# room's own surface order, as the client draws it.
			m.render_priority = -100 + si
			mi.set_surface_override_material(si, m)
			shown += 1
	print("[sky] %s: %d surfaces (%d night/backdrop hidden), radius %.0f" % [
		path.get_file(), shown, hidden, SKY_RADIUS])
	_apply_time(_hour)


func _follow_sky(delta: float) -> void:
	if _sky == null or camera == null:
		return
	_sky.global_position = camera.global_position
	if not _sky_drift.is_empty():
		var t := Time.get_ticks_msec() * 0.001 * SKY_DRIFT
		var off := Vector2(fmod(t, 1.0), fmod(t * 0.6, 1.0))
		for m in _sky_drift:
			m.set_shader_parameter("uv_offset", off)


## Under the surface the world turns green and close: without this a dive
## just looks like flying through pale fog, because the depth fog is tuned
## for a town street.
var _env: Environment = null
var _air := {}
var _sky_mat: ProceduralSkyMaterial = null

## The clock. Lineage 2 runs a day in four real hours (one game hour every
## ten minutes); night is 00:00 to 06:00. Until the server sends its time
## the clock starts at --hour (default noon) and runs at --clock-speed times
## the game's rate (0 freezes it). _apply_time() sets the sun's height and
## colour, the ambient, the sky and fog colours, and fades the sky room's
## night layers (stars, moons) in after dusk, from a keyframe table the
## hour is interpolated through.
const CLOCK_RATE := 6.0 / 3600.0   # game hours per real second
var _hour := 12.0
var _clock_speed := 1.0
var _applied_hour := -1.0
var _sky_night: Array = []          # ShaderMaterials of the night layers
## hour: sky top, sky horizon, sun colour, sun energy, sun elevation deg,
## ambient colour, ambient energy, fog colour, night alpha, cloud tint
const DAY_KEYS := [
	[0.0,  Color(0.03, 0.04, 0.10), Color(0.08, 0.09, 0.16), Color(0.62, 0.68, 0.88), 0.5, 35.0, Color(0.44, 0.46, 0.58), 1.2, Color(0.16, 0.17, 0.25), 1.0, Color(0.35, 0.38, 0.50)],
	[4.5,  Color(0.05, 0.06, 0.14), Color(0.16, 0.13, 0.20), Color(0.62, 0.68, 0.88), 0.48, 20.0, Color(0.46, 0.46, 0.58), 1.2, Color(0.20, 0.19, 0.27), 1.0, Color(0.40, 0.40, 0.52)],
	[6.0,  Color(0.30, 0.38, 0.62), Color(0.95, 0.62, 0.42), Color(1.00, 0.72, 0.45), 0.75, 4.0,  Color(0.45, 0.40, 0.42), 0.65, Color(0.78, 0.62, 0.52), 0.35, Color(1.00, 0.82, 0.70)],
	[8.0,  Color(0.34, 0.50, 0.76), Color(0.75, 0.80, 0.88), Color(1.00, 0.95, 0.86), 1.10, 28.0, Color(0.54, 0.53, 0.50), 0.80, Color(0.72, 0.77, 0.85), 0.0, Color(1.00, 1.00, 1.00)],
	[12.0, Color(0.36, 0.52, 0.76), Color(0.72, 0.78, 0.86), Color(1.00, 0.97, 0.90), 1.15, 60.0, Color(0.56, 0.54, 0.50), 0.80, Color(0.70, 0.76, 0.84), 0.0, Color(1.00, 1.00, 1.00)],
	[16.0, Color(0.36, 0.50, 0.74), Color(0.76, 0.78, 0.84), Color(1.00, 0.94, 0.84), 1.10, 34.0, Color(0.55, 0.53, 0.49), 0.80, Color(0.72, 0.76, 0.83), 0.0, Color(1.00, 0.98, 0.95)],
	[18.5, Color(0.28, 0.32, 0.56), Color(0.98, 0.55, 0.32), Color(1.00, 0.62, 0.35), 0.65, 3.0,  Color(0.48, 0.38, 0.38), 0.65, Color(0.80, 0.56, 0.44), 0.30, Color(1.00, 0.72, 0.55)],
	[20.0, Color(0.06, 0.07, 0.18), Color(0.22, 0.16, 0.24), Color(0.62, 0.68, 0.88), 0.5, 15.0, Color(0.48, 0.47, 0.59), 1.15, Color(0.22, 0.20, 0.28), 0.9, Color(0.45, 0.42, 0.55)],
	[24.0, Color(0.03, 0.04, 0.10), Color(0.08, 0.09, 0.16), Color(0.62, 0.68, 0.88), 0.5, 35.0, Color(0.44, 0.46, 0.58), 1.2, Color(0.16, 0.17, 0.25), 1.0, Color(0.35, 0.38, 0.50)],
]


func _day_key(hour: float) -> Array:
	var h := fposmod(hour, 24.0)
	for i in DAY_KEYS.size() - 1:
		var a: Array = DAY_KEYS[i]
		var b: Array = DAY_KEYS[i + 1]
		if h >= a[0] and h <= b[0]:
			var t: float = (h - a[0]) / maxf(b[0] - a[0], 0.001)
			t = t * t * (3.0 - 2.0 * t)
			var out := [h]
			for k in range(1, a.size()):
				out.append(lerp(a[k], b[k], t))
			return out
	return DAY_KEYS[0]


func _apply_time(hour: float) -> void:
	if _env == null or sun == null:
		return
	var k := _day_key(hour)
	if _sky_mat != null:
		_sky_mat.sky_top_color = k[1]
		_sky_mat.sky_horizon_color = k[2]
		_sky_mat.ground_horizon_color = k[2].darkened(0.15)
		_sky_mat.ground_bottom_color = k[2].darkened(0.45)
	sun.light_color = k[3]
	sun.light_energy = 0.0 if _no_sun else k[4]
	# The sun crosses the sky east to west; at night the same light stands
	# in for the moon, low and blue, so the world keeps some shape.
	var h := fposmod(hour, 24.0)
	var az := -125.0 + (h - 12.0) * 15.0
	sun.rotation_degrees = Vector3(-k[5], az, 0.0)
	_air["ambient"] = k[6]
	_air["energy"] = k[7]
	_air["fog"] = k[8]
	if not _underwater:
		_env.ambient_light_color = k[6]
		_env.ambient_light_energy = k[7]
		_env.fog_light_color = UNDERGROUND_FOG if _underground else k[8]
	for m in _sky_night:
		m.set_shader_parameter("tint", Color(1, 1, 1, k[9]))
	for m in _sky_drift:
		m.set_shader_parameter("tint", k[8] if _sky_haze.has(m) else k[10])
	_applied_hour = hour


func _tick_clock(delta: float) -> void:
	_hour = fposmod(_hour + delta * CLOCK_RATE * _clock_speed, 24.0)
	if absf(_hour - _applied_hour) > 0.01:
		_apply_time(_hour)


func game_time() -> String:
	var h := fposmod(_hour, 24.0)
	return "%02d:%02d" % [int(h), int(fmod(h, 1.0) * 60.0)]
var _underwater := false

## Underground (Cruma Tower's floors, caves under the map): far below the
## terrain at our spot the outdoor sky showed through every open space - a
## white void past the bridges. There the background is black, the sky dome
## hidden and the fog dark; back near the surface, the sky returns.
const UNDERGROUND_FOG := Color(0.02, 0.02, 0.03)
var _underground := false

func _underground_check() -> void:
	if _env == null or player == null:
		return
	var at := player.global_position
	var t: Dictionary = _tiles.get(_tile_key_at(at), {})
	var terrain: Node = t.get("terrain")
	var on := _underground
	if terrain != null:
		var ground: float = terrain.height_at(at.x, at.z)
		if ground != INF:
			if ground - at.y > 600.0:
				on = true
			elif ground - at.y < 300.0:
				on = false
	_set_underground(on)


func _set_underground(on: bool) -> void:
	if on == _underground:
		return
	_underground = on
	_env.background_mode = Environment.BG_COLOR if on else Environment.BG_SKY
	_env.background_color = Color.BLACK
	if _sky != null:
		_sky.visible = not on and _debug != 7
	if not _underwater:
		_env.fog_light_color = UNDERGROUND_FOG if on else _air.get("fog", _env.fog_light_color)
	print("[env] %s" % ("underground: no sky" if on else "above ground: sky"))


func _set_underwater(on: bool) -> void:
	if _env == null or on == _underwater:
		return
	_underwater = on
	if on:
		_env.fog_light_color = Color(0.11, 0.30, 0.31)
		_env.fog_depth_begin = 60.0
		_env.fog_depth_end = 3200.0
		_env.ambient_light_color = Color(0.34, 0.56, 0.56)
		_env.ambient_light_energy = 0.95
		_env.ambient_light_sky_contribution = 0.0
	else:
		_env.fog_light_color = UNDERGROUND_FOG if _underground else _air["fog"]
		_env.fog_depth_begin = _air["begin"]
		_env.fog_depth_end = _air["end"]
		_env.ambient_light_color = _air["ambient"]
		_env.ambient_light_energy = _air["energy"]
		_env.ambient_light_sky_contribution = _air["sky"]


func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var mat := ProceduralSkyMaterial.new()
	mat.sky_horizon_color = Color(0.72, 0.78, 0.86)
	mat.sky_top_color = Color(0.36, 0.52, 0.76)
	mat.ground_horizon_color = Color(0.62, 0.62, 0.58)
	mat.ground_bottom_color = Color(0.35, 0.34, 0.30)
	sky.sky_material = mat
	_sky_mat = mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	# Ambient is kept low enough that the map's placed lights still read: sky
	# ambient at 0.9 washed them out, which invites cranking their energy until
	# nearby surfaces blow out. It is also pulled away from pure sky, because
	# an interior lit entirely by sky ambient comes out flat and blue.
	env.ambient_light_color = Color(0.56, 0.54, 0.50)
	env.ambient_light_sky_contribution = 0.45
	env.ambient_light_energy = 0.8
	# Distances are in L2 units, so fog has to start in the thousands.
	env.fog_enabled = not _args.has("no-fog")   # --no-fog: desktop checks
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_light_color = Color(0.70, 0.76, 0.84)
	env.fog_depth_begin = 6000.0
	env.fog_depth_end = 34000.0
	env.fog_density = 1.0
	# The depth fog must not paint the sky: with it the sky is the fog's
	# grey wherever you look, which is what 'the sky is grey everywhere'
	# was. A trace keeps the horizon soft.
	env.fog_sky_affect = 0.15
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC

	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	_env = env
	# Kept so going back above the surface restores exactly what was tuned.
	_air = {"fog": env.fog_light_color, "begin": env.fog_depth_begin,
		"end": env.fog_depth_end, "ambient": env.ambient_light_color,
		"energy": env.ambient_light_energy, "sky": env.ambient_light_sky_contribution}

	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48.0, -125.0, 0.0)
	sun.light_energy = 0.0 if _no_sun else 1.15
	sun.light_color = Color(1.0, 0.97, 0.90)
	sun.shadow_enabled = not _no_sun_shadow
	sun.directional_shadow_max_distance = 9000.0
	sun.directional_shadow_mode = \
		DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	# Raw L2 units make the default bias far too small; shadows detach badly.
	# Normal bias pushes the shadow lookup along the surface normal to hide
	# acne. Too much and light LEAKS instead: shadows detach and pale bands
	# appear along wall tops and roof edges, swimming as the camera moves.
	# At a 4096 map over 9000 units a shadow texel is about 2.2 world units,
	# so one texel of normal bias is the right order, not six.
	sun.shadow_normal_bias = float(_shadow_normal_bias)
	sun.shadow_bias = float(_shadow_bias)
	add_child(sun)
	_apply_time(_hour)


func _build_camera() -> void:
	camera = Camera3D.new()
	camera.near = float(_args_near)
	camera.far = FAR_PLANE
	camera.fov = _fov
	add_child(camera)
	# GPU versus CPU frame time on the HUD: the one number that says which
	# side of the phone is slow.
	RenderingServer.viewport_set_measure_render_time(
		get_viewport().get_viewport_rid(), true)
	_fit_camera()
	get_viewport().size_changed.connect(_fit_camera)


## The FOV number means the angle across the WIDER screen axis, so a phone
## turned to portrait gets the same view sideways instead of a 100-degree
## vertical fisheye.
func _fit_camera() -> void:
	var s := get_viewport().get_visible_rect().size
	camera.keep_aspect = Camera3D.KEEP_WIDTH if s.x >= s.y else Camera3D.KEEP_HEIGHT
	if hud != null:
		hud.size.x = s.x - 28.0


# Loading screen: a dark cover with a bar and a line of text. Every stage
# of _ready awaits _progress(), which yields one frame so the bar actually
# draws; without that the whole load runs inside one frame and the phone
# shows a frozen splash for several seconds.
var _loading_layer: CanvasLayer = null
var _loading_screen: Control = null
## How far the first load has got (0..1), also when no loading screen is
## drawn: the login screen shows it while it builds the lobby underneath.
var load_fraction := 0.0
var _last_stage := ""
const LoadingScreen := preload("res://ui/loading_screen.gd")

func _build_loading() -> void:
	_loading_layer = CanvasLayer.new()
	_loading_layer.layer = 10
	add_child(_loading_layer)
	_loading_screen = LoadingScreen.new()
	_loading_layer.add_child(_loading_screen)


## Loading progress: the desktop-style screen's percentage (the stage name
## only goes to the log). Yields a frame so the screen actually draws.
func _progress(fraction: float, text: String) -> void:
	load_fraction = maxf(load_fraction, clampf(fraction, 0.0, 1.0))
	if _loading_screen != null:
		_loading_screen.set_progress(fraction)
	if text != _last_stage:
		_last_stage = text
	await get_tree().process_frame


func _finish_loading() -> void:
	if _loading_layer != null:
		_loading_layer.queue_free()
		_loading_layer = null
		_loading_screen = null
	if _lobby != null:
		# The lobby draws its own panels: no readout, no touch overlay.
		if hud != null:
			hud.visible = false
		if _overlay != null:
			_overlay.visible = false
		return
	if hud != null:
		hud.visible = true
	# Arriving in the world: the desktop's appear sound.
	UIKit.play("SkillSound/teleport_in", -6.0)
	if _plates != null:
		_plates.visible = player != null
	if _overlay != null:
		_overlay.visible = true
		_overlay.quality_text = "QUALITY: " + QUALITY_NAMES[_quality]
		if player != null:
			# A tap walks there, a swipe turns the camera, two fingers
			# zoom. No movement stick (removed on request) and no zoom
			# buttons.
			_overlay.player_mode = true
			_overlay.show_fly = false
			_overlay.look_hint = "TAP: walk   SWIPE: turn   PINCH: zoom"
		_overlay.queue_redraw()


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	# Under the status window (top left, see nameplates.gd _draw_status).
	hud.position = Vector2(14, 10 + NamePlatesScript.SH * UIKit.unit(get_viewport().get_visible_rect().size))
	hud.add_theme_color_override("font_color", Color(1, 1, 1))
	hud.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	hud.add_theme_constant_override("outline_size", 5)
	if (OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios")):
		# Phone pixels are small; keep the readout legible at arm's length.
		hud.add_theme_font_size_override("font_size", int(14 * _ui_scale()))
		hud.add_theme_constant_override("outline_size", int(4 * _ui_scale()))
	hud.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# An autowrapping label needs a width or it wraps one glyph per line.
	hud.size.x = get_viewport().get_visible_rect().size.x - 28.0
	layer.add_child(hud)
	_plates = NamePlatesScript.new()
	_apply_cools.call_deferred()
	_plates.ui_scale = _ui_scale()
	_plates.world = self
	preload("res://ui/rw_registry.gd").register_all(_plates)
	_plates.player_name = _player_name
	_plates.visible = false
	var ui_cfg := ConfigFile.new()
	if ui_cfg.load(SETTINGS_PATH) == OK:
		_plates.target_w = float(ui_cfg.get_value("ui", "target_width", _plates.target_w))
		_plates.target_off = ui_cfg.get_value("ui", "target_offset", Vector2.ZERO)
		_plates.status_w = float(ui_cfg.get_value("ui", "status_width", _plates.status_w))
		_plates.chat.h = float(ui_cfg.get_value("ui", "chat_height", _plates.chat.h))
		_plates.shortcuts.rows = int(ui_cfg.get_value("ui", "shortcut_rows", 1))
		_plates.shortcuts.vertical = bool(ui_cfg.get_value("ui", "shortcut_vertical", false))
		_plates.shortcuts.locked = bool(ui_cfg.get_value("ui", "shortcut_locked", false))
		_plates.shortcuts.offset = ui_cfg.get_value("ui", "shortcut_offset", Vector2.ZERO)
		_plates.mods.folded = bool(ui_cfg.get_value("ui", "mod_folded", false))
		_plates.mods.hidden = bool(ui_cfg.get_value("ui", "mods_hidden", false))
		_plates.mods.offset = ui_cfg.get_value("ui", "mod_offset", Vector2.ZERO)
		_dev_text = bool(ui_cfg.get_value("ui", "dev_text", false))
		_plates.show_crests = bool(ui_cfg.get_value("game", "crests", true))
		_plates.radar.offs = {"L": ui_cfg.get_value("ui", "radar_offset_l", Vector2.ZERO), "P": ui_cfg.get_value("ui", "radar_offset_p", Vector2.ZERO)}
		_plates.radar.far = clampi(int(ui_cfg.get_value("ui", "radar_far", 0)), 0, 2)
	_plates.radar.on = view.radar
	layer.add_child(_plates)
	_make_chat_edit()
	_make_amount_edit()
	# Visible touch controls wherever there is a touchscreen; --touch shows
	# them on the desktop for layout checks.
	if DisplayServer.is_touchscreen_available() or _show_touch:
		_overlay = TouchOverlayScript.new()
		# On a phone the dev buttons and the controls hint are gone: the
		# quality and the performance text live in Options.
		if _as_mobile:
			_overlay.dev_buttons = false
			_overlay.show_hint = false
		_overlay.ui_scale = _ui_scale()
		layer.add_child(_overlay)
		print("[touch] overlay on, ui scale %.2f, touchscreen %s" % [
			_overlay.ui_scale, DisplayServer.is_touchscreen_available()])
	_set_dev_text(_dev_text, false)


## Logical-pixel multiplier for touch controls and the HUD: 1 on a monitor,
## about 2 to 3 on a phone, so sizes stay physical rather than pixel counts.
func _ui_scale() -> float:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ui-scale="):
			return float(a.substr(11))   # desktop checks of a phone's layout
	if not (OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios")):
		return 1.0
	return clampf(DisplayServer.screen_get_dpi() / 160.0, 1.0, 3.0)


func _place_camera(args: Dictionary, stats: Dictionary) -> void:
	var aabb: AABB = stats["aabb"]
	var centre := aabb.position + aabb.size * 0.5
	var start := centre + Vector3(0.0, aabb.size.y * 0.55 + 2500.0,
		aabb.size.z * 0.42)
	var target := centre
	if args.has("npc") and not args.has("at"):
		# A 48-unit figure is invisible from the tile overview, so start a
		# few body lengths in front of it, looking at its chest.
		var npc := _l2_to_world(_vec(args.get("npc-at", "0,0,0"), Vector3.ZERO))
		var yaw := deg_to_rad(float(args.get("npc-yaw", "0")))
		var forward := Vector3(-sin(yaw), 0.0, -cos(yaw))
		target = npc + Vector3(0.0, 24.0, 0.0)
		start = npc + forward * 180.0 + Vector3(0.0, 60.0, 0.0)
	if args.has("at"):
		start = _l2_to_world(_vec(args["at"], Vector3.ZERO))
	camera.position = start

	if args.has("look"):
		target = _l2_to_world(_vec(args["look"], Vector3.ZERO))
	var dir := (target - start)
	if dir.length() > 0.001:
		dir = dir.normalized()
		_yaw = atan2(-dir.x, -dir.z)
		_pitch = asin(clamp(dir.y, -1.0, 1.0))
	_apply_look()


# ------------------------------------------------------------------ player

## Fetch the gear packs a dressed body needs (armour parts, weapons) that
## are not here yet. A weapon that was missing is forgotten so it loads now.
func _dress_ready(app: Dictionary) -> bool:
	var content := get_node_or_null("/root/Content")
	if content == null:
		return true
	var files := Chars.files_for(app)
	var ok: bool = await content.ensure_files(files)
	for f in files:
		if _weapon_protos.get(f, 0) == null:
			_weapon_protos.erase(f)
	return ok


## Another player's gear: true when it is all here; otherwise the fetch
## starts and the player spawns once it is done (like an NPC body).
var _gear_wait := {}
func _gear_ready(rec: Dictionary) -> bool:
	var app: Dictionary = rec["appearance"]
	var key := str(app)
	if _gear_wait.get(key, false):
		return true
	if _gear_wait.has(key):
		return false
	var content := get_node_or_null("/root/Content")
	var missing := false
	for f in Chars.files_for(app):
		if not ResourceLoader.exists(f) and not FileAccess.file_exists(f):
			missing = true
			break
	if not missing or content == null:
		_gear_wait[key] = true
		return true
	_gear_wait[key] = false
	(func() -> void:
		await _dress_ready(app)
		_gear_wait[key] = true).call()
	return false


## The worn items (paperdoll item ids) the player's body was last dressed
## in; a UserInfo with others (equip / unequip) rebuilds the body. The
## spawn dresses from the character-select record, which carries no
## paperdoll, so the first UserInfo is what arms the character.
var _dressed: Array = []
var _my_enchant := 0             # our weapon's enchant (UserInfo): its glow

var _dress_seq := 0

func _redress_player(d: Dictionary) -> void:
	var doll: Array = d["paperdoll"]
	if doll == _dressed or Chars.index().is_empty():
		return
	_dressed = doll.duplicate()
	var app := {"race": d.get("race", 0), "female": d.get("female", false),
		"base_class": d.get("base_class", 0), "hair_style": d.get("hair_style", 0),
		"hair_color": d.get("hair_color", 0), "face": d.get("face", 0), "paperdoll": doll}
	# Gear not in the APK downloads first; a newer change while it does wins.
	_dress_seq += 1
	var seq := _dress_seq
	await _dress_ready(Chars.appearance(app))
	if seq != _dress_seq or player == null:
		return
	var built := build_character(app)
	if built.is_empty():
		return
	var body: Node3D = built["node"]
	player.redress(body, str(built["family"]))
	player.rig = null
	_my_mount_rig_npc = 0
	_apply_my_mount()
	_ave_body(_my_id)
	if not built["weapons"].is_empty():
		_arm(body, Chars.DIR.get_base_dir().get_base_dir(), built["weapons"])
		_enchant_glow(body, _my_enchant, doll)
	print("[player] redressed: %s weapons" % built["family"])


func _spawn_player(args: Dictionary, tile_path: String, npcs_path: String) -> void:
	var glb: String = args.get("player", "")
	if glb == "":
		glb = tile_path.get_base_dir().replace("/world", "/npcs/player").path_join("mfighter.glb")
	if not FileAccess.file_exists(glb) and _imported_twin(glb) == "":
		print("[player] no body at %s; free camera" % glb)
		return
	# The selected character dressed from its server record (chars.gd), or
	# --body=race:female:class:hair:colour:face:item,item,... for tests;
	# else the fixed exploring body.
	var built := {}
	var net := get_node_or_null("/root/Net")
	if args.has("body"):
		built = build_character(_body_arg(str(args["body"])))
	elif _online and net != null and net.character.has("race"):
		built = build_character(net.character)
		# Left empty: the first UserInfo dresses the character for real
		# (fetching any gear the APK does not carry).
		_dressed = []
	var body: Node3D = null
	var family := ""
	if not built.is_empty():
		body = built["node"]
		family = str(built["family"])
		var crown := Chars.crown(body)
		if crown > 10.0 and crown < 200.0:
			player_head = crown + HEAD_GAP
		print("[player] %s body, %s weapons, crown %.1f" % [built.get("body", "?"), family, crown])
	else:
		body = _load_glb(glb)
		if body == null:
			return
		Chars.unmirror(body)
		_ensure_mipmaps(body)
		_flatten_specular(body)
	_player_glb = glb

	player = PlayerScript.new()
	player.name = "Player"
	player.world = self
	add_child(player)
	player.setup(body, family)
	if not built.is_empty() and not built["weapons"].is_empty():
		_arm(body, Chars.DIR.get_base_dir().get_base_dir(), built["weapons"])
		# --enchant=<n> with --body: the weapon enchant glow, offline.
		if args.has("enchant") and args.has("body"):
			_my_enchant = int(args["enchant"])
			_enchant_glow(body, _my_enchant, _body_arg(str(args["body"]))["paperdoll"])
	# --mount=<npc>,<type> with --body: riding it (1 a strider, 2 a wyvern), offline;
	# on it once its mesh is there.
	if args.has("mount") and args.has("body"):
		var mt := str(args["mount"]).split(",")
		_my_mount = {"npc": int(mt[0]), "type": int(mt[1]) if mt.size() > 1 else 1}
		if _npc_index.is_empty() or not _npc_index.has(int(mt[0])):
			_npcs_dir = tile_path.get_base_dir().replace("/world", "/npcs")
			_load_global_index()
		var mount_timer := Timer.new()
		add_child(mount_timer)
		mount_timer.timeout.connect(_apply_my_mount)
		mount_timer.start(0.25)
	# --body-fx=<skill visual>[,<hit ms>[,<every s>]] with --body: that skill's effects on
	# ourselves every 4 s (or <every s>), offline (desktop checks of cast effects).
	if args.has("body-fx") and args.has("body"):
		var bf := str(args["body-fx"]).split(",")
		# --fx-shots=<dir>,<s>,<s>...: screenshots that long after the first play.
		if args.has("fx-shots"):
			var fs := str(args["fx-shots"]).split(",")
			for k in range(1, fs.size()):
				var when := float(fs[k])
				var file := "%s/fx_%s.png" % [fs[0], fs[k]]
				get_tree().create_timer(2.0 + when).timeout.connect(func() -> void:
					await RenderingServer.frame_post_draw
					DirAccess.make_dir_recursive_absolute(fs[0])
					get_viewport().get_texture().get_image().save_png(file)
					print("[fx-shot] ", file))
		get_tree().create_timer(2.0).timeout.connect(func() -> void:
			while is_inside_tree():
				_play_fx(bf[0], int(bf[0]), 1, _my_id, _my_id, int(bf[1]) if bf.size() > 1 else 2000)
				await get_tree().create_timer(float(bf[2]) if bf.size() > 2 else 4.0).timeout)
	# --ave=<mask>[,<special>] with --body: those abnormal-state effects on
	# ourselves, offline (desktop checks of status auras).
	if args.has("ave") and args.has("body"):
		var av := str(args["ave"]).split(",")
		get_tree().create_timer(1.0).timeout.connect(func() -> void:
			_set_ave(_my_id, av[0].hex_to_int() if av[0].begins_with("0x") else int(av[0]),
				(av[1].hex_to_int() if av[1].begins_with("0x") else int(av[1])) if av.size() > 1 else 0)
			# third: 1 = hero; --ring: the target ring under ourselves.
			_set_worn(_my_id, av.size() > 2 and av[2] == "1", (av[1].hex_to_int() if av[1].begins_with("0x") else int(av[1])) if av.size() > 1 else 0)
			if _args.has("ring"):
				_set_target({"node": player, "radius": float(_args["ring"]), "name": "ring", "pos": player.global_position}))
	# --tier1-test with --body: the same checks offline (the online hook
	# waits for a server).
	if args.has("tier1-test") and args.has("body"):
		_args["tier1-done"] = true
		get_tree().create_timer(1.0).timeout.connect(_tier1_test)
	if args.has("dump-player"):
		for n in _descendants(player):
			if n is MeshInstance3D:
				var gi: MeshInstance3D = n
				print("[dump] %s %s aabb %s" % [gi.get_path(), gi.mesh.resource_name, gi.global_transform * gi.get_aabb()])

	# Where: --at, else the town start's look point, else the tile centre.
	var at := Vector3.INF
	if args.has("at"):
		at = _l2_to_world(_vec(args["at"], Vector3.ZERO))
	elif npcs_path != "":
		var f := FileAccess.open(npcs_path, FileAccess.READ)
		if f != null:
			var data: Variant = JSON.parse_string(f.get_as_text())
			if typeof(data) == TYPE_DICTIONARY and typeof(data.get("start")) == TYPE_DICTIONARY:
				var st: Dictionary = data["start"]
				at = _l2_to_world(Vector3(float(st.get("lookX", 0)),
					float(st.get("lookY", 0)), float(st.get("lookZ", 0))))
				var from := _l2_to_world(Vector3(float(st.get("x", 0)),
					float(st.get("y", 0)), float(st.get("z", 0))))
				var d := at - from
				_yaw = atan2(-d.x, -d.z)
	if at == Vector3.INF:
		var first: Dictionary = _tiles[_tiles.keys()[0]] if not _tiles.is_empty() else {}
		var aabb: AABB = first.get("stats", {}).get("aabb", AABB())
		at = aabb.position + aabb.size * 0.5
	player.place(at)
	player.rotation.y = _yaw
	_pitch = -0.3
	# --zoom=N camera distance, --cam-yaw=deg turns the camera around the
	# character (180 = face on), for close-up checks.
	_cam_dist = clampf(float(args.get("zoom", str(_cam_dist))), 20.0, 1200.0)
	_yaw += deg_to_rad(float(args.get("cam-yaw", "0")))
	_pitch = float(args.get("cam-pitch", str(_pitch)))
	_build_flag()
	_update_orbit_camera()
	if args.has("marker-at"):
		_flag_force = true
		_show_flag(_l2_to_world(_vec(args["marker-at"], Vector3.ZERO)))
	# --go=x,y,z (L2): walk there right away, for scripted checks.
	if args.has("go"):
		var goal := _l2_to_world(_vec(args["go"], Vector3.ZERO))
		player.move_to(goal)
		_show_flag(goal)
	print("[player] %s at L2 %d, %d, %d, clips %s" % [glb.get_file(),
		roundi(player.position.x), roundi(player.position.z),
		roundi(player.position.y), player.clips])


## Auto Play camera (the Auto Play window's "Auto camera align", on by default): while
## hunting, the camera turns slowly round to the character's back, a little from above.
## The character keeps turning (targets, runs); the camera follows at most AUTO_CAM_TURN
## radians a second, eased, so it never swings. The player's own look (drag, mouse, right
## stick) wins: nothing is turned for AUTO_CAM_HOLD_MS after it. Distance stays as set.
const AUTO_CAM_PITCH := -0.42
const AUTO_CAM_TURN := 0.9
const AUTO_CAM_HOLD_MS := 4000
var _look_ms := -100000         # the player's last own camera move

func _auto_cam(delta: float) -> void:
	if player == null or _plates == null:
		return
	var ap: RefCounted = _plates.rw_window("autoplay")
	if ap == null or not bool(ap.playing) or not bool(ap.cam_align):
		return
	if Time.get_ticks_msec() - _look_ms < AUTO_CAM_HOLD_MS:
		return
	var diff := wrapf(player.rotation.y - _yaw, -PI, PI)
	var step := diff * (1.0 - exp(-delta * 0.8))
	_yaw = wrapf(_yaw + clampf(step, -AUTO_CAM_TURN * delta, AUTO_CAM_TURN * delta), -PI, PI)
	_pitch = lerpf(_pitch, AUTO_CAM_PITCH, 1.0 - exp(-delta * 0.6))


## Third-person camera: orbits a pivot at chest height, pulled in when a
## wall sits between the pivot and where it wants to be.
func _update_orbit_camera() -> void:
	if player == null:
		return
	_pitch = clampf(_pitch, -1.45, 0.4)
	camera.rotation = Vector3(_pitch, _yaw, 0.0)
	var pivot := player.global_position + Vector3(0.0, 36.0, 0.0)
	if player.mounted() and player.rig.mount != null:
		pivot.y += player.rig.mount.position.y      # a wyvern stands tall
	var back := camera.global_transform.basis.z  # camera looks down -z
	var want := pivot + back * _cam_dist
	if _any_collision():
		var hit := get_world_3d().direct_space_state.intersect_ray(
			PhysicsRayQueryParameters3D.create(pivot, want))
		if not hit.is_empty():
			want = hit.position - back * 6.0
	camera.global_position = want


## Tap or click on the world. An NPC under the finger is targeted (a second
## tap on the current target walks up to it); the target window closes the
## target; anything else walks there and plants the flag, keeping whatever
## target there was, as the client does.
func _tap_move(screen: Vector2) -> void:
	if _hud_tap(screen):
		return
	# An item on the ground: Action on it picks it up (the server walks
	# there first).
	var gi := _ground_at(screen)
	if gi != 0 and _online and player != null:
		_hide_flag()
		get_node("/root/Net").send_action(gi, _world_to_l2(player.global_position))
		return
	if player == null or not _any_collision():
		return
	if not target.is_empty() and _plates != null and _plates.target_rect().has_point(screen):
		# The target window: its X clears the target, the chevrons fold it
		# open or shut; the rest of it only swallows the tap.
		match _plates.target_tap(screen):
			"close":
				_clear_target()
				if _online:
					get_node("/root/Net").send_cancel_target()
		return
	if player.dead:
		return
	var picked := _pick_npc(screen)
	if not picked.is_empty() and _online and picked.has("object_id") and is_same(picked, target) \
			and (_force_armed() or _mod_ctrl()):
		get_node("/root/Net").send_attack_request(int(picked["object_id"]), _world_to_l2(player.global_position), _mod_shift())
		return
	if not picked.is_empty() and _online and picked.has("object_id"):
		# The server decides: select, or (on the target) attack / talk.
		if not is_same(picked, target):
			_set_target(picked)
		# Off to the NPC (or just selecting it): the tapped ground spot is
		# no longer where we go.
		_hide_flag()
		dialog = {}
		get_node("/root/Net").send_action(int(picked["object_id"]),
			_world_to_l2(player.global_position), _mod_shift())
		return
	if not picked.is_empty():
		if is_same(picked, target):
			_walk_to_target()
		else:
			_set_target(picked)
		return
	# A boat's deck: board it from the pier, or walk on it on board.
	if _online and _vehicles.tap(screen):
		_hide_flag()
		return
	var from := camera.project_ray_origin(screen)
	var dir := camera.project_ray_normal(screen)
	var space := get_world_3d().direct_space_state
	if player.flying:
		_tap_fly(from, dir, space)
		return
	# As in the real client: the first surface the tap hits decides the
	# spot, then the destination is the floor under it on the near side.
	# A wall click walks you to the base of that wall; a tree click to the
	# ground under the canopy; nothing goes through walls.
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
		from, from + dir * 20000.0))
	if hit.is_empty():
		# Ground in view whose collision is not built yet (only tiles within
		# COLLISION_NEAR get it - on a phone often the upper part of the
		# screen): find it on the terrain's own heights instead.
		var far := _ray_terrain(from, dir)
		if far != Vector3.INF:
			player.move_to(far)
			_show_flag(far)
		else:
			# The sky: that way.
			var way := Vector3(dir.x, 0.0, dir.z)
			if way.length() > 0.05:
				_hide_flag()
				player.move_to(player.global_position + way.normalized() * 2500.0)
		return
	var dest: Vector3 = hit.position
	if hit.normal.y < 0.55:
		var probe: Vector3 = hit.position + hit.normal * 6.0
		var down := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			probe + Vector3(0.0, 20.0, 0.0), probe + Vector3(0.0, -3000.0, 0.0)))
		if down.is_empty():
			return
		dest = down.position
	player.move_to(dest)
	_show_flag(dest)


## A tap on a wyvern: fly in three dimensions along the tap's ray - to
## the spot it hits (ground, a wall, a roof: just off its face), or, on
## the sky, SKY_TAP_DIST past us that way, climbing or diving with the ray.
## The server honours the height of a flyer's move.
func _tap_fly(from: Vector3, dir: Vector3, space: PhysicsDirectSpaceState3D) -> void:
	var reach := from.distance_to(player.global_position) + SKY_TAP_DIST
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from, from + dir * reach))
	var dest: Vector3
	if not hit.is_empty():
		dest = hit.position + hit.normal * 30.0
		_show_flag(hit.position)
	else:
		var far := _ray_terrain(from, dir)
		if far != Vector3.INF and far.distance_to(from) < reach:
			dest = far
			_show_flag(far)
		else:
			dest = from + dir * reach
	player.move_to(dest)


## The NPC under a screen point, nearest to the camera when several
## overlap. Picking is done in screen space against each body's projected
## box, widened by a finger's worth, rather than with physics: NPCs carry no
## collision shapes (a thousand of them would cost more than the town), and
## a fat finger wants a generous box anyway.
func _pick_npc(screen: Vector2) -> Dictionary:
	var best := {}
	var best_d := INF
	var pad := 16.0 * _ui_scale()
	var eye := camera.global_position
	# A dead monster / NPC cannot be picked again - except by a sweeper
	# (its corpse is the Sweeper skill's target). Dead players can (to be
	# resurrected).
	var sweeper: bool = _plates != null and (_plates.shortcuts.skills.has(42) or _plates.shortcuts.skills.has(444))
	for rec in _npc_records:
		var n: Node3D = rec["node"]
		if n == null or rec.get("hidden", false) or rec.get("out", false):
			continue
		if rec.get("anim", "") == "death" and not rec.has("appearance") and not sweeper:
			continue
		var feet: Vector3 = n.global_position
		var head := feet + Vector3(0.0, rec["head"], 0.0)
		if camera.is_position_behind(head) or camera.is_position_behind(feet):
			continue
		var a := camera.unproject_position(feet)
		var b := camera.unproject_position(head)
		var tall := absf(a.y - b.y)
		# Width from the collision cylinder, in proportion to the height
		# on screen, never thinner than a finger.
		var half_w := maxf(tall * rec["radius"] / maxf(rec["head"], 1.0), 6.0) + pad
		var box := Rect2(minf(a.x, b.x) - half_w, minf(a.y, b.y) - pad,
			absf(a.x - b.x) + 2.0 * half_w, tall + 2.0 * pad)
		if not box.has_point(screen):
			continue
		var d := feet.distance_squared_to(eye)
		if d < best_d:
			best_d = d
			best = rec
	return best


func _set_target(rec: Dictionary) -> void:
	view.show_now(rec)
	target = rec
	_build_target_ring()
	if _target_ring != null:
		_target_ring.visible = true
	print("[target] %s %s (%d)" % [rec.get("title", ""), rec.get("name", ""), rec.get("id", 0)])


func _clear_target() -> void:

	target = {}
	if _target_ring != null:
		_target_ring.visible = false


## Walk to within talking distance of the target, on the near side.
func _walk_to_target() -> void:
	var n: Node3D = target.get("node")
	if n == null or player == null:
		return
	var away := player.global_position - n.global_position
	away.y = 0.0
	if away.length() < 1.0:
		return
	var dest := n.global_position + away.normalized() * (float(target["radius"]) + 36.0)
	player.move_to(dest)
	_show_flag(dest)


## The ring under the target: the marker's ring, sized to the NPC's
## collision cylinder, in the client's target blue.
func _build_target_ring() -> void:
	if _target_ring != null:
		return
	var ring_tex: Texture2D = _load_png("res://ui/ring.png")
	if ring_tex == null:
		return
	# Turned in the picture, a hair nearer to the eye than the ground.
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
uniform sampler2D tex : source_color, filter_linear, repeat_disable;
void vertex() {
	float a = TIME * 0.6;
	vec2 p = UV - 0.5;
	UV = vec2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) + 0.5;
	vec4 v = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	v.xyz *= 0.994;
	POSITION = PROJECTION_MATRIX * v;
}
void fragment() {
	vec4 t = texture(tex, UV);
	ALBEDO = t.rgb * vec3(0.75, 0.9, 1.0);
	ALPHA = t.a * 0.85;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("tex", ring_tex)
	mat.render_priority = 5
	var ring := ImmediateMesh.new()
	_target_ring = MeshInstance3D.new()
	_target_ring.mesh = ring
	_target_ring.custom_aabb = AABB(Vector3(-600, -600, -600), Vector3(1200, 1200, 1200))
	_target_ring.material_override = mat
	_target_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_target_ring.visible = false
	add_child(_target_ring)


## Follow the target each frame; drop it if its body has gone.
func _place_target_ring() -> void:
	if target.is_empty():
		return
	var n: Node3D = target.get("node")
	if n == null or not is_instance_valid(n):
		_clear_target()
		return
	if _target_ring != null:
		var d := float(target["radius"]) * 3.2
		_target_ring.global_position = n.global_position + Vector3(0.0, 1.5, 0.0)
		var flat: bool = target.get("flying", false)
		var now := Time.get_ticks_msec()
		var moved: bool = _ring_at.distance_to(n.global_position) > 0.5 or _ring_d != d or _ring_flat != flat
		if (moved and now - _ring_ms > 45) or now - _ring_ms > 1500:
			_ring_at = n.global_position
			_ring_d = d
			_ring_flat = flat
			_ring_ms = now
			_lay_ring(n.global_position, d, flat)


const RING_N := 8
var _ring_at := Vector3.INF
var _ring_d := 0.0
var _ring_flat := false
var _ring_ms := 0

## The ring lies on the ground as it is, over every bump.
func _lay_ring(at: Vector3, d: float, flat: bool) -> void:
	var space := get_world_3d().direct_space_state
	var h := PackedVector3Array()
	var ok := not flat and _any_collision()
	if ok:
		var c := _floor_under(at)
		ok = c != INF and absf(c - at.y) < 25.0     # not in the air or in the water
	for k in (RING_N + 1) * (RING_N + 1):
		var x := (float(k % (RING_N + 1)) / RING_N - 0.5) * d
		var z := (float(k / (RING_N + 1)) / RING_N - 0.5) * d
		var y := 0.0
		if ok:
			var most := 8.0 + Vector2(x, z).length()      # not down a cliff or up a wall
			var p := at + Vector3(x, most, z)
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(p, p - Vector3(0.0, most * 2.0, 0.0)))
			if not hit.is_empty():
				y = clampf(hit.position.y - at.y, -most, most)
		h.append(Vector3(x, y, z))
	var im: ImmediateMesh = _target_ring.mesh
	im.clear_surfaces()
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for r in RING_N:
		for c in RING_N:
			var i := r * (RING_N + 1) + c
			for q in [i, i + 1, i + RING_N + 1, i + 1, i + RING_N + 2, i + RING_N + 1]:
				im.surface_set_uv(Vector2(float(q % (RING_N + 1)) / RING_N, float(q / (RING_N + 1)) / RING_N))
				im.surface_add_vertex(h[q])
	im.surface_end()


## The target marker: the client's click marker built from L2UI.Target, a
## bluish glowing orb. The orb floats above the tapped point as an upright
## billboard (bobbing, pulsing) over a faint ring of the same texture lying
## on the ground, until the character arrives.
const MARKER_SIZE := 46.0   # orb quad; the orb itself is 16 of its 40 px
const RING_SIZE := 30.0
const MARKER_LIFT := 24.0   # orb centre above the point
var _flag_world := Vector3.INF
var _flag_orb: MeshInstance3D = null
var _flag_force := false   # --marker-at=x,y,z shows the marker without a goal
var _flag_ring: MeshInstance3D = null

func _build_flag() -> void:
	if _flag != null:
		return
	# target_c.png is L2UI.Target re-centred on its highlight (the orb sits
	# off-centre in the 32x32); ring.png is a symmetric soft ring in the
	# orb's colour. A world-aligned quad of the orb picture put its
	# highlight on a different screen side at every camera yaw.
	var tex := _load_png("res://ui/target_c.png")
	if tex == null:
		push_warning("target_c.png missing; no marker")
		return
	var ring_tex: Texture2D = _load_png("res://ui/ring.png")
	if ring_tex == null:
		ring_tex = tex
	_flag = Node3D.new()
	_flag.name = "TargetMarker"
	add_child(_flag)

	var orb_mat := StandardMaterial3D.new()
	orb_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	orb_mat.albedo_texture = tex
	orb_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	orb_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	orb_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	orb_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	orb_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	orb_mat.render_priority = 5
	var orb := QuadMesh.new()
	orb.size = Vector2(MARKER_SIZE, MARKER_SIZE)
	_flag_orb = MeshInstance3D.new()
	_flag_orb.mesh = orb
	_flag_orb.material_override = orb_mat
	_flag_orb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_flag_orb.position.y = MARKER_LIFT
	_flag.add_child(_flag_orb)

	var ring_mat := orb_mat.duplicate()
	ring_mat.billboard_mode = BaseMaterial3D.BILLBOARD_DISABLED
	ring_mat.albedo_texture = ring_tex
	ring_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.55)
	var ring := QuadMesh.new()
	ring.size = Vector2(RING_SIZE, RING_SIZE)
	ring.orientation = PlaneMesh.FACE_Y
	_flag_ring = MeshInstance3D.new()
	_flag_ring.mesh = ring
	_flag_ring.material_override = ring_mat
	_flag_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_flag_ring.position.y = 2.0
	_flag.add_child(_flag_ring)
	_flag.visible = false


func _show_flag(at: Vector3) -> void:
	_flag_world = at
	if _flag != null:
		_flag.global_position = at
		_flag.visible = true
		_place_flag()


func _hide_flag() -> void:
	_flag_world = Vector3.INF
	if _flag != null:
		_flag.visible = false


func _place_flag() -> void:
	if _flag == null:
		return
	# The stick takes over: that walk is over (a later server move must not
	# bring the old marker back).
	if not _flag_force and player != null and player.steer_dir != Vector3.ZERO:
		_flag_world = Vector3.INF
	_flag.visible = _flag_world != Vector3.INF and player != null and 		(player.goal != Vector3.INF or _flag_force)
	if _flag.visible:
		var t := Time.get_ticks_msec() * 0.005
		if _flag_orb != null:
			_flag_orb.position.y = MARKER_LIFT + 2.0 * sin(t)
			var k := 1.0 + 0.12 * sin(t * 1.7)
			_flag_orb.scale = Vector3(k, k, k)
		if _flag_ring != null:
			var r := 1.0 + 0.15 * sin(t)
			_flag_ring.scale = Vector3(r, 1.0, r)


## Hardware controller (Bluetooth/USB gamepad), movement only: the left
## stick or the D-pad steers like the WASD keys, relative to the camera.
## Read straight from the joypads in code rather than through input actions
## in project.godot, so it ships in core_code without a new APK.
## x = right, y = back (stick down), each -1..1; zero inside the dead zone.
const PAD_DEADZONE := 0.25

func _pad_move() -> Vector2:
	var out := Vector2.ZERO
	for dev in Input.get_connected_joypads():
		var v := Vector2(Input.get_joy_axis(dev, JOY_AXIS_LEFT_X),
			Input.get_joy_axis(dev, JOY_AXIS_LEFT_Y))
		if v.length() < PAD_DEADZONE:
			v = Vector2.ZERO
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_LEFT):
			v.x -= 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_RIGHT):
			v.x += 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_UP):
			v.y -= 1.0
		if Input.is_joy_button_pressed(dev, JOY_BUTTON_DPAD_DOWN):
			v.y += 1.0
		out += v
	return out.limit_length(1.0)


## Right stick turns the camera: right = turn right, up = look up unless
## Options > Controller inverts it. Speed in radians per second at full
## tilt, times the tab's sensitivity; same dead zone as the left stick.
const PAD_LOOK_YAW := 2.6
const PAD_LOOK_PITCH := 1.6

## Options > Gamepad, settings.cfg [pad]: invert (bool), sens (0..1,
## 0.5 = x1), map (12 slot ids in PAD_SLOTS order, -1 = off), in (12 learned
## inputs "b:<button>" or "a:<axis>:<+1|-1>", default PAD_SLOTS'). Read once.
## Learned inputs: Android pads report LT/RT (and more) as different axes or
## as buttons, so the player presses the button to set it.
var _pad_loaded := false
var _pad_invert := false
var _pad_sens := 0.5
var _pad_map: Array = []
var _pad_in: Array = []           # per PAD_SLOTS row: [kind "b"/"a", index, sign]

func _pad_cfg() -> void:
	if _pad_loaded:
		return
	_pad_loaded = true
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	_pad_invert = bool(cfg.get_value("pad", "invert", false))
	_pad_sens = clampf(float(cfg.get_value("pad", "sens", 0.5)), 0.0, 1.0)
	_pad_map = _pad_default_map()
	var saved: Variant = cfg.get_value("pad", "map", [])
	if saved is Array and (saved as Array).size() == PAD_SLOTS.size():
		for i in PAD_SLOTS.size():
			_pad_map[i] = clampi(int(saved[i]), -1, 35)
	_pad_in = _pad_default_in()
	var ins: Variant = cfg.get_value("pad", "in", [])
	if ins is Array and (ins as Array).size() == PAD_SLOTS.size():
		for i in PAD_SLOTS.size():
			var p := str(ins[i]).split(":")
			if p.size() >= 2 and (p[0] == "b" or p[0] == "a"):
				_pad_in[i] = [p[0], int(p[1]), int(p[2]) if p.size() > 2 else 1]


func _pad_default_in() -> Array:
	var out := []
	for m in PAD_SLOTS:
		out.append(["b" if m[0] == "b" else "a", int(m[1]), 1])
	return out


func _pad_save(cfg: ConfigFile) -> void:
	var ins := []
	for d in _pad_in:
		ins.append("b:%d" % d[1] if d[0] == "b" else "a:%d:%d" % [d[1], d[2]])
	cfg.set_value("pad", "invert", _pad_invert)
	cfg.set_value("pad", "sens", _pad_sens)
	cfg.set_value("pad", "map", _pad_map)
	cfg.set_value("pad", "in", ins)


## Row bi's learned input held on any connected pad.
func _pad_in_down(bi: int) -> bool:
	_pad_cfg()
	var d: Array = _pad_in[bi]
	for dev in Input.get_connected_joypads():
		if d[0] == "b":
			if Input.is_joy_button_pressed(dev, int(d[1])):
				return true
		elif Input.get_joy_axis(dev, int(d[1])) * float(d[2]) > PAD_TRIGGER:
			return true
	return false


## Gamepad tab waiting for a press: the event becomes that row's input.
## True when it was taken.
func _pad_learn(event: InputEvent) -> bool:
	if _plates == null or _plates.options.pad_listen < 0 or not _plates.options.open:
		return false
	var d: Array = []
	if event is InputEventJoypadButton and event.pressed:
		d = ["b", int(event.button_index), 1]
	elif event is InputEventJoypadMotion and absf(event.axis_value) > 0.7:
		d = ["a", int(event.axis), 1 if event.axis_value > 0.0 else -1]
	if d.is_empty():
		return false
	_pad_cfg()
	var bi: int = _plates.options.pad_listen
	_plates.options.pad_listen = -1
	_pad_in[bi] = d
	_pad_held[bi] = true          # this press sets the button, it does not use the slot
	print("[pad] row %d learned %s" % [bi, str(d)])
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	_pad_save(cfg)
	cfg.save(SETTINGS_PATH)
	UIKit.play("InterfaceSound/click_01", -8.0)
	return true


## Options > Keys, settings.cfg [keys] map: a physical keycode per shortcut
## slot id 0-35 (0 = none). Default F1-F12 on row 1, like the PC client.
var _key_map: Array = []

func _keys_cfg() -> void:
	if not _key_map.is_empty():
		return
	_key_map = _key_default_map()
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	var saved: Variant = cfg.get_value("keys", "map", [])
	if saved is Array and (saved as Array).size() == 36:
		for i in 36:
			_key_map[i] = maxi(0, int(saved[i]))


func _key_default_map() -> Array:
	var out := []
	out.resize(36)
	out.fill(0)
	for i in 12:
		out[i] = KEY_F1 + i
	return out


## A phone with a mouse (Samsung DeX, a USB / Bluetooth mouse): Android hands
## Godot MOUSE events, not touches, and every drag in the interface (moving
## windows, sliders, scrolling, items, the farm check's shape) lives on the
## touch path - with a mouse only taps worked. So on mobile the left button
## is a finger: press / move / release become a touch with its own index.
## The right button (camera) and the wheel (zoom) keep the mouse path.
const MOUSE_FINGER := 9
var _mouse_finger_down := false

func _mouse_as_finger(event: InputEvent) -> bool:
	if not OS.has_feature("mobile"):
		return false
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if not event.pressed and not _mouse_finger_down:
			return true
		_mouse_finger_down = event.pressed
		var t := InputEventScreenTouch.new()
		t.index = MOUSE_FINGER
		t.position = event.position
		t.pressed = event.pressed
		t.double_tap = event.double_click
		_touch(t)
		return true
	if event is InputEventMouseMotion and _mouse_finger_down:
		var d := InputEventScreenDrag.new()
		d.index = MOUSE_FINGER
		d.position = event.position
		d.relative = event.relative
		d.velocity = event.velocity
		_touch_drag(d)
		return true
	return false


## A physical key press: bind it (Keys tab waiting) or use its slot.
## True when the key was taken.
func _key_shortcut(event: InputEventKey) -> bool:
	if _plates == null or not event.pressed or event.echo:
		return false
	var code := int(event.physical_keycode)
	if code == 0:
		code = int(event.keycode)
	var res: Dictionary = _plates.options.key_event(code)
	if not res.is_empty():
		if str(res["set"]) != "":
			_option_set(str(res["set"]), res["value"])
		UIKit.play("InterfaceSound/click_01", -8.0)
		return true
	if player == null or get_viewport().gui_get_focus_owner() != null:
		return false
	_keys_cfg()
	var slot := _key_map.find(code)
	if code == 0 or slot < 0:
		return false
	_use_shortcut(slot)
	return true


func _pad_default_map() -> Array:
	var out := []
	for m in PAD_SLOTS:
		out.append(int(m[2]))
	return out


func _pad_look(delta: float) -> void:
	var v := Vector2.ZERO
	for dev in Input.get_connected_joypads():
		var s := Vector2(Input.get_joy_axis(dev, JOY_AXIS_RIGHT_X),
			Input.get_joy_axis(dev, JOY_AXIS_RIGHT_Y))
		if s.length() >= PAD_DEADZONE:
			v += s
	if v == Vector2.ZERO:
		return
	_pad_cfg()
	v = v.limit_length(1.0) * OptionsWnd.pad_sens_mul(_pad_sens)
	_yaw -= v.x * PAD_LOOK_YAW * delta
	_look_ms = Time.get_ticks_msec()
	var up := v.y if _pad_invert else -v.y
	_pitch = clamp(_pitch + up * PAD_LOOK_PITCH * delta, -1.55, 1.55)
	_apply_look()


## Controller buttons -> shortcut bar slots, as if the slot were tapped:
## by default the first row (slots 1-12 = slot ids 0-11, PAD_SLOTS' third
## field), remapped in Options > Controller (_pad_map). A press fires once; holding
## does not repeat. The triggers are axes in Godot (some Android pads send
## them as half-way presses), so they count as pressed past PAD_TRIGGER.
## Polled every frame rather than taken from input events, so an open
## window cannot swallow them.
const PAD_TRIGGER := 0.6
const PAD_SLOTS := [
	["b", JOY_BUTTON_A, 0], ["b", JOY_BUTTON_B, 1], ["b", JOY_BUTTON_X, 2], ["b", JOY_BUTTON_Y, 3],
	["b", JOY_BUTTON_LEFT_SHOULDER, 4], ["b", JOY_BUTTON_RIGHT_SHOULDER, 5],
	["t", JOY_AXIS_TRIGGER_LEFT, 6], ["t", JOY_AXIS_TRIGGER_RIGHT, 7],
	["b", JOY_BUTTON_LEFT_STICK, 8], ["b", JOY_BUTTON_RIGHT_STICK, 9],
	["b", JOY_BUTTON_BACK, 10], ["b", JOY_BUTTON_START, 11],
]
var _pad_held := {}               # button (PAD_SLOTS index) -> true while down

func _pad_shortcuts() -> void:
	var pads := Input.get_connected_joypads()
	if pads.is_empty():
		_pad_held.clear()
		return
	_pad_cfg()
	for bi in PAD_SLOTS.size():
		var down := _pad_in_down(bi)
		if down and not _pad_held.has(bi):
			_pad_held[bi] = true
			var slot := int(_pad_map[bi])
			if slot >= 0:
				_use_shortcut(slot)
		elif not down:
			_pad_held.erase(bi)


static func _l2_to_world(v: Vector3) -> Vector3:
	# The converter swaps the last two axes to turn Unreal's left-handed Z-up
	# into glTF's right-handed Y-up, so world coordinates do the same.
	return Vector3(v.x, v.z, v.y)


func _apply_look() -> void:
	camera.rotation = Vector3(_pitch, _yaw, 0.0)


## Cinematic flythrough (trailer footage), with --fly and Godot's movie
## maker (--write-movie clip.avi --fixed-fps 30, so every frame renders in
## full and no load stutters): the camera holds at --at / --look for
## --cine-wait seconds while the world streams in (cut in the edit), glides
## to --cine-to / --cine-look-to over --cine-seconds (eased), holds a
## moment, and quits. --clean hides the debug text and the buttons. The
## movie's size is the project's viewport size: for 1080p put an
## override.cfg with window/size/viewport_width=1920 / height=1080 next to
## project.godot while rendering (--resolution is cut to the screen).
var _cine_t := 0.0
var _cine_from := Vector3.INF
var _cine_look_from := Vector3.ZERO

## Walking shot (not --fly): the character (--body=..., placed at --at)
## walks --cine-walk="x,y;x,y;..." (L2) one point after another once
## --cine-wait has passed, --cine-run to run, at --cine-speed (default
## 115, a human fighter's run on the server); the camera orbits it at
## --cine-cam-yaw degrees from its back (180 = face on), turning smoothly
## after it (--zoom, --cam-pitch as usual). Quits 1.5 s after the last point.
var _cine_route: Array = []
var _cine_leg := -1
var _cine_done_t := -1.0

func _cine_walk_tick(delta: float) -> void:
	if player == null:
		return
	if _args.has("clean"):
		hud.visible = false
		if _overlay != null:
			_overlay.visible = false
		if _plates != null:
			_plates.visible = false
	if _cine_route.is_empty():
		for pt in str(_args["cine-walk"]).split(";", false):
			var xy := pt.split(",")
			_cine_route.append(Vector2(float(xy[0]), float(xy[1])))
	_cine_t += delta
	_walk_mode = not _args.has("cine-run")
	# The game's own pace, not the offline exploring double speed: a human
	# fighter's run is 115 (the server's template; --cine-speed to change).
	player.speed_mul = float(_args.get("cine-speed", "115")) / PlayerScript.BASE_RUN
	var want := player.rotation.y + deg_to_rad(float(_args.get("cine-cam-yaw", "0")))
	if _cine_t < float(_args.get("cine-wait", "6")):
		_yaw = want
		return
	_yaw = lerp_angle(_yaw, want, 1.0 - exp(-delta * 1.2))
	if player.goal == Vector3.INF and _cine_done_t < 0.0:
		_cine_leg += 1
		if _cine_leg < _cine_route.size():
			var c: Vector2 = _cine_route[_cine_leg]
			var dest := _l2_to_world(Vector3(c.x, c.y, 0.0))
			dest.y = player.global_position.y
			player.move_to(dest)
		else:
			_cine_done_t = _cine_t
	if _cine_done_t >= 0.0 and _cine_t > _cine_done_t + 1.5:
		get_tree().quit()


func _cine_tick(delta: float) -> void:
	if _args.has("clean"):
		hud.visible = false
		if _overlay != null:
			_overlay.visible = false
	if _cine_from == Vector3.INF:
		# From --at itself: the camera is only put there once the tile has
		# loaded (until then it shows the whole tile from afar).
		_cine_from = _l2_to_world(_vec(str(_args.get("at", "0,0,0")), Vector3.ZERO)) 			if _args.has("at") else camera.position
		_cine_look_from = _l2_to_world(_vec(str(_args.get("look", "0,0,0")), Vector3.ZERO)) 			if _args.has("look") else camera.position - camera.global_transform.basis.z * 1000.0
	_cine_t += delta
	var wait := float(_args.get("cine-wait", "6"))
	var secs := maxf(float(_args.get("cine-seconds", "8")), 0.5)
	var k := clampf((_cine_t - wait) / secs, 0.0, 1.0)
	k = k * k * (3.0 - 2.0 * k)
	var to := _l2_to_world(_vec(str(_args["cine-to"]), Vector3.ZERO))
	var look_to := _l2_to_world(_vec(str(_args.get("cine-look-to", _args.get("look", "0,0,0"))), Vector3.ZERO))
	camera.position = _cine_from.lerp(to, k)
	var dir := _cine_look_from.lerp(look_to, k) - camera.position
	if dir.length() > 0.001:
		dir = dir.normalized()
		_yaw = atan2(-dir.x, -dir.z)
		_pitch = asin(clampf(dir.y, -1.0, 1.0))
		_apply_look()
	if _cine_t > wait + secs + 0.6:
		get_tree().quit()


# ------------------------------------------------------------------- runtime

func _unhandled_input(event: InputEvent) -> void:
	if _lobby != null:
		# The lobby's panels take every tap; the keys stay for testing.
		if not OS.has_feature("mobile") and event is InputEventKey and event.pressed and event.physical_keycode == KEY_ESCAPE:
			get_tree().quit()
		return
	if _mouse_as_finger(event):
		return
	if event is InputEventKey and _key_shortcut(event):
		return
	if (event is InputEventJoypadButton or event is InputEventJoypadMotion) and _pad_learn(event):
		return
	# Esc quits, M cycles the quality, B the debug view: desktop test keys
	# only, so a phone's Bluetooth keyboard keeps them for shortcuts.
	var dev_keys := not OS.has_feature("mobile")
	if event is InputEventMouseButton and event.pressed:
		# The wheel over the board or the NPC dialogue scrolls its page, not
		# the camera.
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN] and _plates != null \
				and _plates.board.open and _plates.board.rect(_plates.size).has_point(event.position):
			_plates.board.scroll_by(-40.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 40.0)
			return
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN] and _plates != null \
				and _plates.npc_html.open and _plates.npc_html.rect(_plates.size).has_point(event.position):
			_plates.npc_html.scroll_by(-40.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 40.0)
			return
		elif _plates != null and _plates.tut.open and event is InputEventMouseButton and event.pressed \
				and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN] \
				and _plates.tut.rect(_plates.size).has_point(event.position):
			_plates.tut.scroll_by(-40.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 40.0)
			return
		if event.button_index == MOUSE_BUTTON_RIGHT:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
			_captured = true
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			if player != null:
				_cam_dist = clampf(_cam_dist / 1.12, 60.0, 1200.0)
			else:
				_speed_mul = min(_speed_mul * 1.25, 64.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if player != null:
				_cam_dist = clampf(_cam_dist * 1.12, 60.0, 1200.0)
			else:
				_speed_mul = max(_speed_mul / 1.25, 0.05)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			_click_pos = event.position
			_click_travel = 0.0
	elif event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
			_captured = false
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if _click_pos != Vector2.INF and _click_travel < 6.0:
				_tap_move(event.position)
			_click_pos = Vector2.INF
	elif event is InputEventMouseMotion and (_captured or (player != null and _click_pos != Vector2.INF)):
		if not _captured:
			_click_travel += event.relative.length()
		_yaw -= event.relative.x * 0.003
		_look_ms = Time.get_ticks_msec()
		if _click_travel > 40.0 or _captured:
			_tut_event(2)
		_pitch = clamp(_pitch - event.relative.y * 0.003, -1.55, 1.55)
		_apply_look()
	elif dev_keys and event is InputEventKey and event.pressed and \
			event.physical_keycode == KEY_ESCAPE:
		get_tree().quit()
	elif dev_keys and event is InputEventKey and event.pressed and not event.echo and \
			event.physical_keycode == KEY_M:
		_cycle_quality()
	elif dev_keys and event is InputEventKey and event.pressed and not event.echo and \
			event.physical_keycode == KEY_B:
		_apply_debug(_debug + 1)
	elif event is InputEventScreenTouch:
		_touch(event)
	elif event is InputEventScreenDrag:
		_touch_drag(event)


# Touch. A finger turns the camera when it swipes and, in player mode, walks
# there when it taps; a SECOND finger turns the pair into a pinch that zooms
# the camera in and out. Fly mode moves only with its UP / DOWN buttons.
# There is no movement stick: it was removed on request.
var _look_finger := -1
var _pinch_finger := -1
var _pinch_span := 0.0          # finger distance when the pinch started
var _pinch_dist := 0.0          # camera distance when it started
var _finger := {}               # index -> last known position

var _resize_finger := -1     # dragging a window's grip ...
var _resizing := ""           # ... "target", "status", "move_status", "move_inv", "inv_scroll"
var _drag_travel := 0.0
var _drag_rows := 0.0
## Drag and drop onto the shortcut bar: a finger held still on an item /
## shortcut / action picks it up (HOLD_MS), its icon follows the finger,
## letting go over a slot registers it there (RequestShortCutReg), off the
## bar deletes a slot it came from (RequestShortCutDel). The bar's lock
## blocks both.
const HOLD_MS := 350
var _hold_finger := -1
var _hold_at := Vector2.ZERO
var _hold_t := 0
var _hold_act := {}
var dragging := {}                 # {type, id, level, from, tex}
var drag_pos := Vector2.ZERO
const InventoryWndScript := preload("res://ui/inventory_wnd.gd")
var _up_finger := -1
var _down_finger := -1
var _touch_fly := 0.0
# Loaded by path: a class_name is only registered once the editor has
# scanned the project, and an exported pack or a fresh checkout has not.
const TouchOverlayScript := preload("res://touch_overlay.gd")
## A phone (or --as-mobile on the desktop): no dev buttons, no controls hint.
var _as_mobile := false
var _overlay: Control = null

func _touch(event: InputEventScreenTouch) -> void:
	if event.pressed:
		_finger[event.index] = event.position
	else:
		_finger.erase(event.index)
	# The floating window under the finger comes to the front, and only it
	# takes the drags below: a window under another one no longer moves,
	# scrolls or gives up an item through the one on top.
	var top_wnd: String = _plates.owner_at(event.position) if event.pressed and _plates != null and _plates.visible else ""
	if top_wnd != "":
		_plates.raise(top_wnd)
	if event.pressed:
		# A finger on something that can be dragged to the shortcut bar.
		# A drag whose finger-up never came (a hitch, a lost event) must not
		# block the next one.
		if not dragging.is_empty() and (event.index == _resize_finger or not (_resizing == "drag_item" 				and _resize_finger >= 0 and _finger.has(_resize_finger))):
			dragging = {}
			if _resizing == "drag_item":
				_resize_finger = -1
				_resizing = ""
		if _plates != null and _plates.visible and _hold_finger < 0 and dragging.is_empty():
			var h := _hit_under(event.position, ["inv_item", "sc_slot", "act_item", "sk_item", "mc"], top_wnd)
			if not h.is_empty():
				_hold_finger = event.index
				_hold_at = event.position
				_hold_t = Time.get_ticks_msec()
				_hold_act = h
		# Typing, and a touch outside the chat: stop typing (keyboard away).
		if _plates != null and _plates.chat.focused and 				not _plates.chat.rect(_plates.size).has_point(event.position):
			_chat_edit.release_focus()
			_plates.chat.focused = false
		# The NPC dialogue sits over the chat and the rest: its title bar
		# moves it, its page scrolls under a finger (a short touch is still a
		# tap on a link) - checked first, so nothing behind it scrolls.
		if _plates != null and _resize_finger < 0 and top_wnd.begins_with("rw:"):
			var rww: RefCounted = _plates.rw_window(top_wnd)
			if rww != null and rww.input.is_empty():
				if rww.title_rect(_plates.size).has_point(event.position):
					_resize_finger = event.index
					_resizing = "rw_move:" + top_wnd
					return
				# A positional drag the window asks for (the farm check's shape).
				if rww.drag_rect(_plates.size).has_point(event.position) \
						and rww.drag_begin(rww.to_window(_plates.size, event.position)):
					_resize_finger = event.index
					_resizing = "rw_drag:" + top_wnd
					return
				if rww.scroll_rect(_plates.size).has_point(event.position):
					_resize_finger = event.index
					_resizing = "rw_scroll:" + top_wnd
					_drag_travel = 0.0
					return
		if _plates != null and _plates.qinfo.open and _resize_finger < 0 and top_wnd == "qinfo":
			var qiw = _plates.qinfo
			if qiw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_qinfo"
				return
			if qiw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "qinfo_scroll"
				_drag_travel = 0.0
				return
		if _plates != null and _plates.qlist.open and _resize_finger < 0 and top_wnd == "qlist":
			var qlw = _plates.qlist
			if qlw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_qlist"
				return
			if qlw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "qlist_scroll"
				_drag_travel = 0.0
				return
		if _plates != null and _plates.options.open and _resize_finger < 0 and top_wnd == "options":
			var opw = _plates.options
			var sl: Array = opw.slider_at(_plates.size, event.position)
			if not sl.is_empty():
				_resize_finger = event.index
				_resizing = "opt_slider:" + str(sl[0])
				_option_set(str(sl[0]), opw.slider_value(sl[1], event.position.x))
				return
			if opw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_options"
				return
		# The map: dragged by its title, the picture panned by a finger.
		if _plates != null and _plates.map_wnd.open and _resize_finger < 0 and top_wnd == "map":
			var mpw = _plates.map_wnd
			if mpw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_map"
				return
			if mpw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "map_pan"
				_drag_travel = 0.0
				return
		if _plates != null and _plates.henna.page != "" and _resize_finger < 0 and top_wnd == "henna":
			var hnw = _plates.henna
			if hnw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_henna"
				return
			if hnw.page == "list" and hnw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "henna_scroll"
				_drag_travel = 0.0
				return
		# The macro editor's icon picker scrolls under a finger; the list
		# moves by its title bar.
		if _plates != null and _plates.macro.open and _resize_finger < 0 and top_wnd == "macro":
			var mw = _plates.macro
			if not mw.edit.is_empty() and mw.picking_icon and mw.picker_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "macro_scroll"
				_drag_travel = 0.0
				return
			if mw.edit.is_empty() and mw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_macro"
				return
		for nh in ([_plates.board, _plates.tut, _plates.npc_html] if _plates != null else []):
			if not nh.open or _resize_finger >= 0 or not nh.confirm.is_empty():
				continue
			if top_wnd != ("board" if nh == _plates.board else ("tut" if nh == _plates.tut else "npc_html")):
				continue
			# The NPC dialogue is only on screen while there is a dialog
			# (its open flag outlived it: an invisible window then took
			# every touch over its old place).
			if nh == _plates.npc_html and dialog.is_empty():
				continue
			if nh.title_rect(_plates.size).has_point(event.position) \
					and not nh.close_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_html"
				_html_drag = nh
				return
			if nh.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "html_scroll"
				_html_drag = nh
				_drag_travel = 0.0
				return
		# The inventory: its title bar moves it, its grid scrolls under a
		# finger (a short touch there is still a tap on an item).
		if _plates != null and _plates.inv_wnd.open and _resize_finger < 0 and top_wnd == "inv":
			var iw = _plates.inv_wnd
			if iw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_inv"
				return
			if iw.grid_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "inv_scroll"
				_drag_travel = 0.0
				_drag_rows = 0.0
				return
		# The shortcut bar's grips: that finger drags the whole bar.
		if _plates != null and _plates.visible and not me.is_empty() and _resize_finger < 0 and top_wnd == "" and 				_plates.shortcuts.on_grip(_plates.size, event.position):
			_resize_finger = event.index
			_resizing = "move_sc"
			return
		# The radar: that finger drags it; a short touch is a tap on it.
		if _plates != null and _plates.visible and _resize_finger < 0 and top_wnd == "" and not _plates.confirm.active() \
				and _plates.radar.now.has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_radar"
			_drag_travel = 0.0
			return
		# The Ctrl / Shift bar's grip.
		if _plates != null and _plates.visible and not me.is_empty() and _resize_finger < 0 and top_wnd == "" \
				and _plates.mods.grip_rect(_plates.mods_rect(_plates.size)).grow(4.0 * _plates.win.u).has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_mod"
			return
		# The chat: its grip resizes it upwards, its lines scroll under a
		# finger (a short touch is still a tap: a name to whisper).
		if _plates != null and _plates.visible and not me.is_empty() and _resize_finger < 0 and top_wnd == "":
			var cw = _plates.chat
			if cw.grip_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "chat_resize"
				return
			if cw.list_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "chat_lines"
				_drag_travel = 0.0
				_drag_rows = 0.0
				return
		# The shop / multisell: title bars move them, their lists scroll.
		if _plates != null and _resize_finger < 0:
			for pair in [["shop", _plates.shop, "shop"], ["msell", _plates.multisell, "multisell"], ["wh", _plates.warehouse, "warehouse"], ["ps", _plates.pstore, "pstore"]]:
				if top_wnd != str(pair[2]):
					continue
				var sk: String = pair[1].drag_kind(_plates.size, event.position)
				if sk != "":
					_resize_finger = event.index
					_resizing = str(pair[0]) + ":" + sk
					_drag_travel = 0.0
					return
		# The party window: the first row's name band moves it.
		if _plates != null and _resize_finger < 0 and top_wnd == "" and not _plates.party.members.is_empty() \
				and _plates.party.grip_rect(_plates.size).has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_party"
			_drag_travel = 0.0
			return
		# The buffs: their frame moves them.
		if _plates != null and _resize_finger < 0 and top_wnd == "" and not _plates.buffs.list.is_empty() \
				and _plates.buffs.handle_rect(_plates.size).has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_buffs"
			return
		# The clan window: its title bar moves it, its member list scrolls.
		if _plates != null and _resize_finger < 0 and top_wnd == "clan":
			var ck: String = _plates.clan.drag_kind(_plates.size, event.position)
			if ck != "":
				_resize_finger = event.index
				_resizing = "clan:" + ck
				_drag_travel = 0.0
				return
		# The quest journal: its title bar moves it, the tree and the drawer's
		# boxes scroll under a finger (a short touch is still a tap).
		if _plates != null and _resize_finger < 0 and top_wnd == "quest":
			var qk: String = _plates.quest.drag_kind(_plates.size, event.position)
			if qk != "":
				_resize_finger = event.index
				_resizing = "quest:" + qk
				_drag_travel = 0.0
				return
		# The Skill Trainer: its title bar moves it, its list scrolls under a
		# finger (a short touch is still a tap on a row).
		if _plates != null and _plates.train.page != "" and _resize_finger < 0 and top_wnd == "train":
			var trw = _plates.train
			if trw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_train"
				return
			if trw.page == "list" and trw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "train_scroll"
				_drag_travel = 0.0
				return
		# The Skills window: its title bar moves it, its list scrolls under a
		# finger (a short touch is still a tap on a skill or a header).
		if _plates != null and _plates.skill_wnd.open and _resize_finger < 0 and top_wnd == "skill":
			var skw = _plates.skill_wnd
			if skw.title_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "move_skill"
				return
			if skw.view_rect(_plates.size).has_point(event.position):
				_resize_finger = event.index
				_resizing = "skill_scroll"
				_drag_travel = 0.0
				return
		# The Actions window's title bar moves it.
		if _plates != null and _plates.actions.open and _resize_finger < 0 and top_wnd == "actions" and 				_plates.actions.title_rect(_plates.size).has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_act"
			return
		# The Status window's title bar: that finger drags the window.
		if _plates != null and _plates.win.status_open and _resize_finger < 0 and top_wnd == "status" and 				_plates.win.status_title_rect(_plates.size).has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_status"
			return
		# The target window's grip: that finger resizes it until lifted.
		if not target.is_empty() and _plates != null and _resize_finger < 0 and top_wnd == "" and 				_plates.target_grip_rect().has_point(event.position):
			_resize_finger = event.index
			_resizing = "target"
			return
		# Anywhere else on it: that finger drags the window; a short touch
		# is still a tap on it (fold, close) - see the release below.
		if not target.is_empty() and _plates != null and _resize_finger < 0 and top_wnd == "" and 				_plates.target_rect().has_point(event.position):
			_resize_finger = event.index
			_resizing = "move_target"
			_drag_travel = 0.0
			return
		# Nothing on the overlay reacts while the loading screen is up: it
		# is hidden then, and player mode has not yet turned the fly
		# buttons off.
		var ui: Control = null
		if _overlay != null and _overlay.visible:
			ui = _overlay
		if ui != null and not ui.dev_buttons:
			ui = null
		if ui != null and ui.quality_rect().has_point(event.position):
			_cycle_quality()
			ui.quality_text = "QUALITY: " + QUALITY_NAMES[_quality]
			ui.queue_redraw()
			return
		if ui != null and ui.debug_rect().has_point(event.position):
			_apply_debug(_debug + 1)
			return
		if ui != null and ui.dev_rect().has_point(event.position):
			_set_dev_text(not _dev_text, true)
			return
		if not target.is_empty() and _plates != null and _resize_finger < 0 and 				_plates.target_grip_rect().has_point(event.position):
			pass
		elif _plates != null and _plates.visible and _resize_finger < 0 and top_wnd == "" and 				_plates.status_grip_rect().has_point(event.position):
			_resize_finger = event.index
			_resizing = "status"
			return
		var fly: bool = ui != null and ui.show_fly
		if fly and ui.up_rect().has_point(event.position):
			_up_finger = event.index
		elif fly and ui.down_rect().has_point(event.position):
			_down_finger = event.index
		elif _look_finger < 0:
			_look_finger = event.index
			_tap_pos = event.position
			_tap_time = Time.get_ticks_msec()
			_tap_travel = 0.0
		elif _pinch_finger < 0 and player != null:
			# Second finger: pinch to zoom, and the first one stops being a
			# tap or a turn for as long as the pair is down.
			_pinch_finger = event.index
			var first: Vector2 = _finger.get(_look_finger, event.position)
			_pinch_span = maxf(1.0, event.position.distance_to(first))
			_pinch_dist = _cam_dist
			_tap_pos = Vector2.INF
	else:
		if event.index == _hold_finger:
			if str(_hold_act.get("kind", "")) == "sk_item":
				print("[hold] released after %d ms" % (Time.get_ticks_msec() - _hold_t))
			_hold_finger = -1
		if event.index == _resize_finger and _resizing == "drag_item":
			_resize_finger = -1
			# Where the icon is, not the finger: it rides DRAG_LIFT above it
			# (nameplates.gd) so it stays in sight, and it is what the
			# player aims at the slot.
			_drop(event.position - DRAG_LIFT * _plates.win.u)
			return
		if event.index == _resize_finger and _resizing.begins_with("rw_drag:"):
			_resize_finger = -1
			var rwd: RefCounted = _plates.rw_window(_resizing.trim_prefix("rw_drag:"))
			_resizing = ""
			if rwd != null:
				rwd.drag_end(rwd.to_window(_plates.size, event.position))
			return
		if event.index == _resize_finger:
			_resize_finger = -1
			if ((_resizing.begins_with("quest:") and _resizing != "quest:move") or _resizing == "clan:list" or _resizing == "move_party"
					or ((_resizing.begins_with("shop:") or _resizing.begins_with("msell:") or _resizing.begins_with("wh:") or _resizing.begins_with("ps:")) and not _resizing.ends_with(":move"))) and _drag_travel < 20.0 * _ui_scale():
				_hud_tap(event.position)
				return
			if (_resizing == "inv_scroll" or _resizing == "chat_lines" or _resizing == "skill_scroll" 					or _resizing == "train_scroll" or _resizing == "html_scroll" or _resizing == "macro_scroll" or _resizing == "henna_scroll" or _resizing == "qlist_scroll") 					and _drag_travel < (24.0 if _resizing == "skill_scroll" else (20.0 if _resizing in ["html_scroll", "train_scroll", "macro_scroll", "henna_scroll", "qlist_scroll"] else 8.0)) * _ui_scale():
				_hud_tap(event.position)
				return
			# A short touch on a floating window's scrolling list (board pages,
			# custom windows), the quest info or the map picture (its Retry) is
			# a tap on what is under it.
			if _resizing == "move_radar" and _drag_travel < 20.0 * _ui_scale():
				_hud_tap(event.position)
				return
			if _resizing == "move_target" and _drag_travel < 20.0 * _ui_scale():
				# Not a drag: the tap on the target window (its X, the chevrons).
				if _plates.target_tap(event.position) == "close":
					_clear_target()
					if _online:
						get_node("/root/Net").send_cancel_target()
				return
			if (_resizing.begins_with("rw_scroll:") or _resizing == "qinfo_scroll" or _resizing == "map_pan") 					and _drag_travel < 20.0 * _ui_scale():
				_hud_tap(event.position)
				return
			var cfg := ConfigFile.new()
			cfg.load(SETTINGS_PATH)
			cfg.set_value("ui", "target_width", _plates.target_w)
			cfg.set_value("ui", "target_offset", _plates.target_off)
			cfg.set_value("ui", "status_width", _plates.status_w)
			cfg.set_value("ui", "chat_height", _plates.chat.h)
			cfg.set_value("ui", "shortcut_offset", _plates.shortcuts.offset)
			cfg.set_value("ui", "mod_offset", _plates.mods.offset)
			cfg.set_value("ui", "radar_offset_l", _plates.radar.offs["L"])
			cfg.set_value("ui", "radar_offset_p", _plates.radar.offs["P"])
			cfg.save(SETTINGS_PATH)
			return
		if event.index == _pinch_finger:
			_pinch_finger = -1
			_tap_pos = Vector2.INF
		elif event.index == _look_finger and _pinch_finger >= 0:
			# The pinch's other finger carries on as the look finger, so
			# lifting one of two does not suddenly turn the camera.
			_look_finger = _pinch_finger
			_pinch_finger = -1
			_tap_pos = Vector2.INF
		elif event.index == _look_finger:
			_look_finger = -1
			# A tap is a finger that barely travelled, whatever its speed;
			# a swipe of any length is a camera turn, never a click.
			if player != null and _tap_pos != Vector2.INF and \
					_tap_travel < 8.0 * _ui_scale() and \
					Time.get_ticks_msec() - _tap_time < 500:
				_tap_move(event.position)
			_tap_pos = Vector2.INF
		elif event.index == _up_finger:
			_up_finger = -1
		elif event.index == _down_finger:
			_down_finger = -1
	_touch_fly = (1.0 if _up_finger >= 0 else 0.0) - (1.0 if _down_finger >= 0 else 0.0)
	_sync_overlay(event.position)


func _touch_drag(event: InputEventScreenDrag) -> void:
	_finger[event.index] = event.position
	if event.index == _hold_finger and event.position.distance_to(_hold_at) > 10.0 * _ui_scale():
		if str(_hold_act.get("kind", "")) == "sk_item":
			print("[hold] cancelled: moved %.1f" % event.position.distance_to(_hold_at))
		_hold_finger = -1          # a swipe (scroll / turn), not a hold
	if event.index == _resize_finger and _resizing == "drag_item":
		drag_pos = event.position
		return
	if event.index == _resize_finger:
		if _resizing == "move_status":
			_plates.win.status_pos += event.relative
		elif _resizing == "move_target":
			_drag_travel += event.relative.length()
			_plates.move_target(event.relative)
		elif _resizing == "move_inv":
			_plates.inv_wnd.pos += event.relative
		elif _resizing == "inv_scroll":
			_drag_travel += event.relative.length()
			# One row per cell height dragged: up shows further down.
			_drag_rows -= event.relative.y / (36.0 * _plates.win.u)
			var whole := int(_drag_rows)
			if whole != 0:
				_plates.inv_wnd.scroll_by(whole, inventory)
				_drag_rows -= whole
		elif _resizing == "chat_lines":
			_drag_travel += event.relative.length()
			# Down shows older lines, one row per row height dragged.
			_drag_rows += event.relative.y / (_plates.chat.ROW * _plates.win.u)
			var rows := int(_drag_rows)
			if rows != 0:
				_plates.chat.scroll_by(rows)
				_drag_rows -= rows
		elif _resizing == "skill_scroll":
			_drag_travel += event.relative.length()
			# A finger resting on a skill (a hold to drag it to the bar)
			# wobbles: the list stays put until it has clearly moved, then
			# it scrolls and the hold is off.
			if _hold_finger == event.index:
				if _drag_travel < 24.0 * _ui_scale():
					return
				_hold_finger = -1
			_plates.skill_wnd.scroll_by(_plates.size, -event.relative.y)
		elif _resizing.begins_with("shop:") or _resizing.begins_with("msell:") or _resizing.begins_with("wh:") 				or _resizing.begins_with("ps:"):
			_drag_travel += event.relative.length()
			var sw = {"shop": _plates.shop, "msell": _plates.multisell, "wh": _plates.warehouse,
				"ps": _plates.pstore}[_resizing.get_slice(":", 0)]
			sw.drag(_plates.size, _resizing.get_slice(":", 1), event.relative)
		elif _resizing == "move_radar":
			_drag_travel += event.relative.length()
			if _drag_travel >= 20.0 * _ui_scale():
				_plates.radar.move_by(_plates.size, _plates.win.u, event.relative)
		elif _resizing == "move_party":
			_drag_travel += event.relative.length()
			_plates.party.move_by(_plates.size, event.relative)
		elif _resizing == "move_buffs":
			_plates.buffs.move_by(_plates.size, event.relative)
		elif _resizing.begins_with("clan:"):
			_drag_travel += event.relative.length()
			_plates.clan.drag(_plates.size, _resizing.substr(5), event.relative)
		elif _resizing.begins_with("quest:"):
			_drag_travel += event.relative.length()
			_plates.quest.drag(_plates.size, _resizing.substr(6), event.relative)
		elif _resizing == "qlist_scroll":
			_drag_travel += event.relative.length()
			_plates.qlist.scroll_by(-event.relative.y)
		elif _resizing == "qinfo_scroll":
			_drag_travel += event.relative.length()
			_plates.qinfo.scroll_by(-event.relative.y)
		elif _resizing == "move_qinfo":
			_plates.qinfo.move_by(_plates.size, event.relative)
		elif _resizing == "move_qlist":
			_plates.qlist.move_by(_plates.size, event.relative)
		elif _resizing.begins_with("rw_move:"):
			var rwm: RefCounted = _plates.rw_window(_resizing.trim_prefix("rw_move:"))
			if rwm != null:
				rwm.move_by(_plates.size, event.relative)
		elif _resizing.begins_with("rw_drag:"):
			var rwg: RefCounted = _plates.rw_window(_resizing.trim_prefix("rw_drag:"))
			if rwg != null:
				rwg.drag_move(rwg.to_window(_plates.size, event.position))
		elif _resizing.begins_with("rw_scroll:"):
			_drag_travel += event.relative.length()
			var rws: RefCounted = _plates.rw_window(_resizing.trim_prefix("rw_scroll:"))
			if rws != null:
				rws.scroll_by(event.relative.y)
		elif _resizing.begins_with("opt_slider:"):
			var osl: Array = _plates.options.slider_at(_plates.size, event.position)
			if not osl.is_empty() and str(osl[0]) == _resizing.substr(11):
				_option_set(str(osl[0]), _plates.options.slider_value(osl[1], event.position.x))
			else:
				# Off the track sideways: still follow the finger's x.
				var key := _resizing.substr(11)
				var tr: Rect2 = _plates.options.slider_track(_plates.size, key)
				if tr.size.x > 0.0:
					_option_set(key, _plates.options.slider_value(tr, event.position.x))
		elif _resizing == "move_options":
			_plates.options.move_by(_plates.size, event.relative)
		elif _resizing == "map_pan":
			_drag_travel += event.relative.length()
			_plates.map_wnd.pan(event.relative)
		elif _resizing == "move_map":
			_plates.map_wnd.move_by(_plates.size, event.relative)
		elif _resizing == "henna_scroll":
			_drag_travel += event.relative.length()
			_plates.henna.scroll_by(-event.relative.y)
		elif _resizing == "move_henna":
			_plates.henna.move_by(_plates.size, event.relative)
		elif _resizing == "macro_scroll":
			_drag_travel += event.relative.length()
			_plates.macro.scroll_by(-event.relative.y)
		elif _resizing == "move_macro":
			_plates.macro.move_by(_plates.size, event.relative)
		elif _resizing == "move_html":
			_html_drag.move_by(_plates.size, event.relative)
		elif _resizing == "html_scroll":
			_drag_travel += event.relative.length()
			_html_drag.scroll_by(-event.relative.y)
		elif _resizing == "train_scroll":
			_drag_travel += event.relative.length()
			_plates.train.scroll_by(-event.relative.y)
		elif _resizing == "move_train":
			_plates.train.move_by(_plates.size, event.relative)
		elif _resizing == "move_skill":
			_plates.skill_wnd.move_by(_plates.size, event.relative)
		elif _resizing == "move_act":
			_plates.actions.move_by(_plates.size, event.relative)
		elif _resizing == "move_mod":
			_plates.mods.move_by(_plates.size, _plates.mods_corner(_plates.size), _plates.shortcuts.vertical, event.relative)
		elif _resizing == "move_sc":
			_plates.shortcuts.move_by(_plates.size, event.relative)
		elif _resizing == "chat_resize":
			_plates.chat.resize(event.relative.y)
		elif _resizing == "status":
			_plates.resize_status(event.relative.x)
		else:
			_plates.resize_target(event.relative.x)
		return
	if _pinch_finger >= 0 and (event.index == _look_finger or
			event.index == _pinch_finger):
		# Fingers apart = zoom in, together = out, measured against the span
		# they started at so the view follows them instead of drifting.
		var a: Vector2 = _finger.get(_look_finger, event.position)
		var b: Vector2 = _finger.get(_pinch_finger, event.position)
		var span := maxf(1.0, a.distance_to(b))
		_cam_dist = clampf(_pinch_dist * _pinch_span / span, 60.0, 1200.0)
		# The tutorial's "reset the view" step: a phone has no wheel click.
		_tut_event(8)
	elif event.index == _look_finger:
		_tap_travel += event.relative.length()
		if _tap_travel > 40.0:
			_tut_event(2)
		_yaw -= event.relative.x * 0.004
		_pitch = clamp(_pitch - event.relative.y * 0.004, -1.55, 1.55)
		_look_ms = Time.get_ticks_msec()
		_apply_look()


func _sync_overlay(pos: Vector2) -> void:
	if _overlay == null:
		return
	_overlay.look_active = _look_finger >= 0
	_overlay.up_pressed = _up_finger >= 0
	_overlay.down_pressed = _down_finger >= 0
	_overlay.queue_redraw()


func _process(delta: float) -> void:
	_macro_tick()
	_guide_tick()
	if _frame % 30 == 0:
		_cull_tile_fx()
	_map_tick()
	_frame += 1
	if ClanCache.net == null and has_node("/root/Net"):
		ClanCache.net = get_node("/root/Net")
	ClanCache.pump()
	_hold_check()
	# What the frame costs WITHOUT the loader, which is what the slice above
	# is measured against; smoothed, or one heavy frame would starve it.
	var raw := delta * 1000.0
	_frame_ms = lerpf(_frame_ms, maxf(raw - _load_ms, 1.0), 0.15)
	# A hitch is a frame no budget can explain: a single indivisible step
	# (instantiating a scene, one huge collision shape) or a shader the
	# renderer is compiling the first time something is drawn. Name it, or
	# the next round of tuning is guesswork.
	if raw > HITCH_MS and _frame > 5:
		var vp := get_viewport().get_viewport_rid()
		print("[hitch] %.0f ms frame (loader %.0f, render cpu %.0f, gpu %.0f) while %s%s" % [
			raw, _load_ms,
			RenderingServer.viewport_get_measured_render_time_cpu(vp),
			RenderingServer.viewport_get_measured_render_time_gpu(vp),
			_tile_loading if _tile_loading != "" else "nothing was loading",
			(": " + _stage_name) if _tile_loading != "" else ""])
	_load_ms = 0.0
	if camera == null:
		return
	if _args.has("cine-to"):
		_cine_tick(delta)
	elif _args.has("cine-walk"):
		_cine_walk_tick(delta)
	# Ignore the first third while shaders compile and streaming settles;
	# the instantaneous counter right after load is meaningless.
	if _shot_path != "" and _frame > _shot_frames / 3:
		_frame_times.append(delta)
		_max_delta = maxf(_max_delta, delta)
		var rid := get_viewport().get_viewport_rid()
		_gpu_ms_sum += RenderingServer.viewport_get_measured_render_time_gpu(rid)
		_cpu_ms_sum += RenderingServer.viewport_get_measured_render_time_cpu(rid)

	var move := Vector3.ZERO
	if Input.is_action_pressed("move_forward"):
		move.z -= 1.0
	if Input.is_action_pressed("move_back"):
		move.z += 1.0
	if Input.is_action_pressed("move_left"):
		move.x -= 1.0
	if Input.is_action_pressed("move_right"):
		move.x += 1.0
	var pad := _pad_move()
	move.x += pad.x
	move.z += pad.y
	_pad_look(delta)
	if player != null and _plates != null:
		_pad_shortcuts()
	if player != null:
		# Keys steer the character relative to the camera yaw.
		var dir := Vector3.ZERO
		if move != Vector3.ZERO:
			var forward := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
			var right := Vector3(cos(_yaw), 0.0, -sin(_yaw))
			if player.swimming:
				# In water forward follows the camera's pitch as well as its
				# yaw, so moving forward while looking down dives. The
				# camera rests looking slightly down at the character, so
				# that much pitch must still mean "swim level" or every
				# crossing would sink; past SWIM_DIVE_PITCH it angles down,
				# reaching about 60 degrees at the steepest camera.
				var dive := 0.0
				if _pitch < -SWIM_DIVE_PITCH:
					dive = clampf((-_pitch - SWIM_DIVE_PITCH)
						/ (1.4 - SWIM_DIVE_PITCH), 0.0, 1.0) * 1.05
				forward = forward * cos(dive) - Vector3(0.0, sin(dive), 0.0)
			dir = (forward * -move.z + right * move.x).normalized()
		if dir != Vector3.ZERO or player.steer_dir != Vector3.ZERO:
			player.steer(dir)
		player.walking = _walk_mode or Input.is_key_pressed(KEY_SHIFT)
		if _touch_fly != 0.0:
			_cam_dist = clampf(_cam_dist * (1.0 - 0.9 * delta * _touch_fly), 60.0, 1200.0)
		_auto_cam(delta)
		_update_orbit_camera()
		_set_underwater(water_surface_at(camera.global_position) > -INF)
		if _frame % 15 == 0:
			_underground_check()
		_place_flag()
		_place_target_ring()
		if _debug_target_id > 0 and target.is_empty():
			for rec in _npc_records:
				if rec["id"] == _debug_target_id and rec["node"] != null:
					_set_target(rec)
					break
	elif _lobby == null:
		if Input.is_action_pressed("move_up"):
			move.y += 1.0
		if Input.is_action_pressed("move_down"):
			move.y -= 1.0
		move.y += _touch_fly
		if move != Vector3.ZERO:
			var speed := BASE_SPEED * _speed_mul
			if Input.is_key_pressed(KEY_SHIFT):
				speed *= 5.0
			camera.translate(move.normalized() * speed * delta)

	_follow_sky(delta)
	if _overlay != null and _plates != null:
		var covered: bool = _plates.win.status_open or _plates.inv_wnd.open
		if covered != _overlay.hide_hint:
			_overlay.hide_hint = covered
			_overlay.queue_redraw()
	_vehicles.tick(delta)
	_net_tick(delta)
	_perf_log(delta)
	if _args.has("fx-test") and player != null and _frame % 24 == 0:
		# --fx-test: the hit effect in front of the character, over and over.
		var ahead := Vector3(-sin(player.rotation.y), 0.0, -cos(player.rotation.y))
		HitFx.spawn(self, player.global_position + ahead * 40.0 + Vector3(0, 30, 0),
			ahead, _frame % 48 == 0)
	_tick_clock(delta)
	if _lobby == null:
		view.tick(delta)
	_update_hud()

	if _frame % 15 == 7 and not _npc_records.is_empty() and _any_collision():
		_stream_npcs(false)
	if not _teleport.is_empty():
		_teleport_tick()
	elif _frame % 30 == 3 and not _fly:
		_stream_tiles()
	if not _water_mats.is_empty():
		# Lineage 2's water is a reflection image over a wave mask; drifting
		# its UV is what turns a still plate into moving water.
		var w := Time.get_ticks_msec() * 0.001
		var off := Vector3(fmod(w * 0.015, 1.0), fmod(w * 0.006, 1.0), 0.0)
		# Waterfalls move by their own TexPanner (their "|uv|" marker, not in
		# this list); the rest - lakes, wells, tanks: still textures in the
		# game - only drift a little. (A fast "falling" slide on every mesh
		# water raced flat well water sideways.)
		for m in _water_mats:
			m.set_shader_parameter("uv1_offset", off)
	# By time, not frames: at a phone's 13 fps every 20 frames was 1.5 s
	# of a body sliding unanimated after it came near.
	if not _npc_players.is_empty() and Time.get_ticks_msec() - _anim_check_ms >= 250:
		_anim_check_ms = Time.get_ticks_msec()
		_throttle_npc_animation()

	# --flash-watch: log every frame much brighter than the last (a white
	# flash) with what was playing - desktop checks.
	if _args.has("flash-watch") and _frame > 30 and _frame % 1 == 0:
		var fimg := get_viewport().get_texture().get_image()
		fimg.resize(64, 36, Image.INTERPOLATE_BILINEAR)
		var lum := 0.0
		for yy in 36:
			for xx in 64:
				lum += fimg.get_pixel(xx, yy).get_luminance()
		lum /= 64.0 * 36.0
		if lum > _flash_last + 0.18:
			var names := []
			for c in get_children():
				if str(c.name).begins_with("fx_"):
					names.append("%s@%s" % [c.name, (c as Node3D).global_position.round() if c is Node3D else ""])
			names.append("cam@%s" % [camera.global_position.round() if camera != null else ""])
			if player != null:
				names.append("me@%s" % [player.global_position.round()])
			print("[flash] frame %d lum %.2f -> %.2f fx %s" % [_frame, _flash_last, lum, names])
			for c in find_children("fx_*", "", true, false):
				if c.get("_subs") != null and camera != null:
					for sub in c._subs:
						var mm: MultiMesh = sub["mm"]
						var mmi: MultiMeshInstance3D = null
						for ch in c.get_children():
							if ch is MultiMeshInstance3D and ch.multimesh == mm:
								mmi = ch
						if mmi == null:
							continue
						var near := 1e9
						var big := 0.0
						for ii in mm.instance_count:
							if int(sub["alive"][ii]) == 0:
								continue
							var tr: Transform3D = mmi.global_transform * mm.get_instance_transform(ii)
							near = minf(near, tr.origin.distance_to(camera.global_position))
							big = maxf(big, maxf(tr.basis.x.length(), maxf(tr.basis.y.length(), tr.basis.z.length())))
							if not sub["mesh"]:
								big = maxf(big, maxf(float(sub["buf"][ii * 20 + 18]), float(sub["buf"][ii * 20 + 19])))
						print("[flash]   %s %s local=%s near=%.0f scale=%.2f" % [c.get_path(), sub["e"].get("name", ""), sub["local"], near, big])
			if not _args.has("flash-shot-done"):
				_args["flash-shot-done"] = true
				get_viewport().get_texture().get_image().save_png(str(_args["flash-watch"]))
		_flash_last = lum
	if _shot_path != "" and _frame >= _shot_frames:
		_capture()


## [GeometryInstance3D, base range] for every prop, from its size: a bucket
## stops drawing long before a building does. 0 means never culled by
## distance. The preset scales the base range.
func _collect_visibility_ranges(t: Dictionary, root: Node) -> void:
	for n in _descendants(root):
		var gi := n as GeometryInstance3D
		if gi == null:
			continue
		var mesh: Mesh = null
		var scale := 1.0
		if gi is MeshInstance3D:
			mesh = gi.mesh
			scale = gi.global_transform.basis.get_scale().length() / sqrt(3.0)
		elif gi is MultiMeshInstance3D and gi.multimesh != null:
			mesh = gi.multimesh.mesh
		if mesh == null:
			continue
		if gi.name.begins_with("bsp") or gi.name.begins_with("terrain"):
			continue
		var size := mesh.get_aabb().get_longest_axis_size() * scale
		var base := 0.0
		if size < 40.0:
			base = 1800.0
		elif size < 120.0:
			base = 3500.0
		elif size < 400.0:
			base = 7000.0
		if base > 0.0:
			t["vis_ranges"].append([gi, base])


func _apply_visibility_ranges(mul: float) -> void:
	for key in _tiles:
		for pair in _tiles[key]["vis_ranges"]:
			var gi: GeometryInstance3D = pair[0]
			if not is_instance_valid(gi):
				continue
			gi.visibility_range_end = pair[1] * mul
			gi.visibility_range_end_margin = 200.0 * mul
			gi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED


const SETTINGS_PATH := "user://settings.cfg"

## The developer readout (tiles, fps, position...) at the top left: the
## DEV TEXT button hides it, remembered for the next start. Hidden by
## transparency, so the code that shows the HUD after loading leaves it be.
var _dev_text := false

func _set_dev_text(on: bool, save: bool) -> void:
	_dev_text = on
	if hud != null:
		hud.modulate.a = 1.0 if on else 0.0
	if _overlay != null:
		_overlay.dev_text = "DEV TEXT: " + ("ON" if on else "OFF")
		_overlay.queue_redraw()
	if save:
		var cfg := ConfigFile.new()
		cfg.load(SETTINGS_PATH)
		cfg.set_value("ui", "dev_text", on)
		cfg.save(SETTINGS_PATH)


func _saved_quality(fallback: int) -> int:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return fallback
	return int(cfg.get_value("video", "quality", fallback))


## The QUALITY button: next preset, remembered for the next start.
func _cycle_quality() -> void:
	_apply_quality((_quality + 1) % QUALITY.size())
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	cfg.set_value("video", "quality", _quality)
	cfg.save(SETTINGS_PATH)
	# A preset without shadows needs the kick again (see _shadow_kick).
	if sun != null and not sun.shadow_enabled:
		_shadow_kick = true
		sun.shadow_enabled = true
		await get_tree().create_timer(1.0).timeout
		_shadow_kick = false
		_apply_debug(_debug)


## Options > Display (view_opts.gd): names, radar, how many are drawn, gamma,
## the automatic resolution.
const ViewOpts := preload("res://view_opts.gd")
var view := ViewOpts.new()


## The 3D resolution: the quality's own, times the automatic step.
func _apply_scale() -> void:
	get_viewport().scaling_3d_scale = _scale_override if _scale_override > 0.0 \
		else maxf(0.25, float(QUALITY[_quality]["scale"]) * view.pace.factor())


func _apply_quality(level: int) -> void:
	_quality = clampi(level, 0, QUALITY.size() - 1)
	var q: Dictionary = QUALITY[_quality].duplicate()
	# --q-<field>=value overrides one preset field, for measuring which of
	# a preset's settings costs what on the phone.
	for k in _args:
		if str(k).begins_with("q-") and q.has(str(k).substr(2)):
			var cur = q[str(k).substr(2)]
			var v: String = str(_args[k])
			q[str(k).substr(2)] = (v == "true" or v == "1") if cur is bool else float(v)
			print("[quality] override %s = %s" % [str(k).substr(2), q[str(k).substr(2)]])
	var vp := get_viewport()
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if _fsr else Viewport.SCALING_3D_MODE_BILINEAR
	vp.scaling_3d_scale = _scale_override if _scale_override > 0.0 else maxf(0.25, float(q["scale"]) * view.pace.factor())
	vp.msaa_3d = Viewport.MSAA_2X if q["msaa"] else Viewport.MSAA_DISABLED
	if sun != null:
		sun.shadow_enabled = q["shadow"] and not _no_sun_shadow
		sun.directional_shadow_max_distance = q["shadow_dist"]
		sun.directional_shadow_mode = (
			DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS if q["splits"] == 4
			else DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS)
	for key in _tiles:
		_apply_lights_quality(_tiles[key])
	# Options > Video > View distance (the browser client's): a multiple of the preset's.
	var far_mul: float = view.view_mul if view != null else 1.0
	_apply_visibility_ranges(float(q["vis_mul"]) * far_mul)
	_npc_anim_range = q["npc_anim"]
	_npc_radius = float(q["npc_vis"]) * far_mul
	if MAX_TILES <= 0:
		# Memory, not framerate: nine tiles cost about 500 MB of memory and
		# as much video memory, which an old phone will not survive.
		_tile_budget = int(q["tiles"])
	print("[quality] %s, %d tiles resident" % [QUALITY_NAMES[_quality], _tile_budget])
	if _debug != 0:
		_apply_debug(_debug)


# ------------------------------------------------------------- baked lights
#
# Measured on the phone next to a building on Medium: gpu 194 ms with the
# placed lights, 50 ms without. The mobile renderer evaluates up to 8 lights
# on every pixel of every object, and Godot 4.7's per-vertex shading mode is
# a no-op there (verified: identical pixels). So the converter bakes the
# placed lights ONCE into the geometry (light_bake.py): per vertex for the
# BSP and single-placement meshes (COLOR_0 = 1 - light / gain), a light map
# for the terrain. What the converter cannot do is light a mesh placed many
# times, since those share vertices; the runtime lights each placement here
# as a MultiMesh instance colour. The world moves to render layer 2 and the
# placed lights only affect layer 1, so NPCs keep real dynamic lighting from
# them at the cost of a few pixels.
#
# Every world material becomes a small ShaderMaterial equivalent to the
# StandardMaterial3D the glTF importer made, plus one line:
# EMISSION += ALBEDO * (1 - COLOR) * bake_gain. (Godot exposes no way to
# read the generated shader of a StandardMaterial3D from a script.)

const BAKE_INSTANCE_NDOTL := 0.6  # props have no single normal; average
var _twin_shaders := {}

func _bake_lights(t: Dictionary, initial: bool = true) -> void:
	var jf: String = t["path"].get_basename() + ".bake.json"
	if not FileAccess.file_exists(jf):
		print("[bake] no %s: placed lights stay dynamic" % jf.get_file())
		_dynamic_lights = true
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if typeof(parsed) != TYPE_DICTIONARY:
		_dynamic_lights = true
		return
	var t0 := Time.get_ticks_msec()
	var gain := float(parsed.get("gain", 1.0))
	t["bake_gain"] = gain

	var meshes := 0
	var instances := 0
	var batches := 0
	# Each batch's instance colour is the light at its centre, summed over
	# every placed light near it - thousands of lights on some tiles, in
	# GDScript. The batches' raw buffers are handed to a worker thread that
	# writes the colours in, and come back in one assignment each.
	var work: Array = []   # [multimesh, buffer, stride, centre, xform, near]
	for n in _descendants(t["world"]):
		if n is MeshInstance3D:
			n.layers = 2
			meshes += 1
		elif n is MultiMeshInstance3D and n.multimesh != null:
			batches += 1
			var mmi: MultiMeshInstance3D = n
			mmi.layers = 2
			var mm := mmi.multimesh
			if not mm.use_colors or mm.transform_format != MultiMesh.TRANSFORM_3D:
				continue
			var stride := 12 + 4 + (4 if mm.use_custom_data else 0)
			work.append([mm, mm.buffer, stride, mm.mesh.get_aabb().get_center(),
				mmi.global_transform, _lights_near(t["light_list"], mmi.custom_aabb)])
			instances += mm.instance_count
	if not work.is_empty():
		_mark("bake colours (worker)")
		var task := WorkerThreadPool.add_task(_colour_job.bind(work, gain), false, "bake colours")
		while not WorkerThreadPool.is_task_completed(task):
			await get_tree().process_frame
		WorkerThreadPool.wait_for_task_completion(task)
		for w in work:
			await _budget(initial)
			(w[0] as MultiMesh).buffer = w[1]
	_mark("material twins")
	var mats := await _convert_world_materials(t, initial)
	var terrain: Node = t["terrain"]
	if terrain != null:
		for n in _descendants(terrain):
			if n is VisualInstance3D:
				n.layers = 2
		if terrain.has_method("bake_material") and terrain.bake_material() != null:
			t["baked"].append([terrain.bake_material(), terrain.light_gain])
	_set_bake_enabled(_debug != 1)
	if t["lights"] != null:
		for l in t["lights"].get_children():
			if l is Light3D:
				l.light_cull_mask = 1
	print("[bake] %s: gain %.2f, %d meshes on layer 2, %d instances coloured, %d materials, %d ms" % [
		t["key"], gain, meshes, instances, mats, Time.get_ticks_msec() - t0])


func _set_bake_enabled(on: bool) -> void:
	for key in _tiles:
		for pair in _tiles[key]["baked"]:
			var m: ShaderMaterial = pair[0]
			m.set_shader_parameter("bake_gain", pair[1] if on else 0.0)


## Worker thread: write each batch's instance colours into its buffer
## (12 transform floats, then RGBA, then custom data when present). A
## batch with no light near stays white, the neutral multiplier.
func _colour_job(work: Array, gain: float) -> void:
	for w in work:
		var buf: PackedFloat32Array = w[1]
		var stride: int = w[2]
		var centre: Vector3 = w[3]
		var xf: Transform3D = w[4]
		var near: Array = w[5]
		var count := buf.size() / stride
		for i in count:
			var o := i * stride
			var c := Color.WHITE
			if not near.is_empty():
				var basis := Basis(Vector3(buf[o], buf[o + 4], buf[o + 8]),
					Vector3(buf[o + 1], buf[o + 5], buf[o + 9]),
					Vector3(buf[o + 2], buf[o + 6], buf[o + 10]))
				var at := xf * (Transform3D(basis,
					Vector3(buf[o + 3], buf[o + 7], buf[o + 11])) * centre)
				var l := _light_at(at, Vector3.ZERO, near, BAKE_INSTANCE_NDOTL)
				c = Color(1.0 - l.r / gain, 1.0 - l.g / gain, 1.0 - l.b / gain, 1.0)
			buf[o + 12] = c.r
			buf[o + 13] = c.g
			buf[o + 14] = c.b
			buf[o + 15] = c.a
		w[1] = buf


## Lights whose sphere touches a world-space box.
func _lights_near(light_list: Array, box: AABB) -> Array:
	var out := []
	for l in light_list:
		var r: float = l["radius"]
		if box.grow(r).has_point(l["pos"]):
			out.append(l)
	return out


## Light arriving at a point, as the dynamic path would compute it: Godot's
## omni window (1 - (d/r)^4)^2 over an inverse-distance decay, times N.L.
## `fixed_ndotl` replaces the Lambert term when there is no normal. Same
## formula as light_bake.py in the converter.
func _light_at(p: Vector3, n: Vector3, lights: Array, fixed_ndotl: float) -> Color:
	var acc := Color.BLACK
	for l in lights:
		var lp: Vector3 = l["pos"]
		var r: float = l["radius"]
		var to := lp - p
		var d := to.length()
		if d >= r or d < 0.001:
			continue
		var nd := d / r
		nd *= nd
		nd *= nd
		var w := 1.0 - nd
		var att := w * w / maxf(d, 1.0)
		var ndotl := fixed_ndotl
		if n != Vector3.ZERO:
			ndotl = maxf(n.dot(to / d), 0.0)
		if ndotl <= 0.0:
			continue
		if l["spot"]:
			var cosang: float = (l["dir"] as Vector3).dot(-to / d)
			var edge: float = l["cos"]
			var f := clampf((cosang - edge) / maxf(1.0 - edge, 0.001), 0.0, 1.0)
			att *= f
		var e: float = l["energy"] * att * ndotl
		var c: Color = l["color"]
		acc.r += c.r * e
		acc.g += c.g * e
		acc.b += c.b * e
	return acc


## Replace every StandardMaterial3D on world meshes with its ShaderMaterial
## twin. Returns the twin count.
func _convert_world_materials(t: Dictionary, initial := true) -> int:
	var twins := {}
	for n in _descendants(t["world"]):
		await _budget(initial)
		var mesh: Mesh = null
		var mi := n as MeshInstance3D
		var mmi := n as MultiMeshInstance3D
		if mi != null:
			mesh = mi.mesh
		elif mmi != null and mmi.multimesh != null:
			mesh = mmi.multimesh.mesh
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			var m := mesh.surface_get_material(si)
			if mi != null and mi.get_surface_override_material(si) != null:
				m = mi.get_surface_override_material(si)
				mi.set_surface_override_material(si, null)
			if m is StandardMaterial3D:
				var key := m.get_rid()
				if not twins.has(key):
					twins[key] = _bake_twin(m, t)
				if mesh is ArrayMesh:
					mesh.surface_set_material(si, twins[key])
				elif mi != null:
					mi.set_surface_override_material(si, twins[key])
	return twins.size()


## Grand Crusade tiles: their level water is sheets of mesh (GC_<tile>_BSP), so
## WaterShader01 arrives there as a mesh effect, not as "bsp:" - the same water.
const GC_WATER_TILES := ["11_21", "11_22", "12_21", "12_22", "15_22", "16_14", "16_17", "16_22", "16_23", "18_13",
	"21_12", "24_13", "25_13", "26_13", "26_16", "26_17", "26_18", "26_19", "26_20", "26_21", "26_22", "27_14",
	"27_15", "27_17"]

func _bake_twin(m: StandardMaterial3D, t: Dictionary) -> ShaderMaterial:
	if "WaterShader01|fx|" in m.resource_name and GC_WATER_TILES.has(str(t.get("key", ""))):
		var sheet := _ocean_twin(m, t)
		if sheet != null:
			return sheet
	if "|fx|" in m.resource_name:
		return _fx_twin(m)
	if m.resource_name.begins_with("bsp:") and "WaterShader01" in m.resource_name:
		var ocean := _ocean_twin(m, t)
		if ocean != null:
			return ocean
	var modes := PackedStringArray()
	match m.cull_mode:
		BaseMaterial3D.CULL_DISABLED:
			modes.append("cull_disabled")
		BaseMaterial3D.CULL_FRONT:
			modes.append("cull_front")
		_:
			modes.append("cull_back")
	modes.append("blend_mix")
	modes.append("depth_draw_opaque")
	# Lineage 2 lights its world diffusely, with no specular. Burley plus
	# GGX per pixel was most of the world's shading cost on a phone GPU;
	# Lambert with specular off draws the same picture near enough.
	if _args.has("pbr-world"):
		modes.append("diffuse_burley")
		modes.append("specular_schlick_ggx")
	else:
		modes.append("diffuse_lambert")
		modes.append("specular_disabled")
	var filt := "filter_linear_mipmap_anisotropic"
	match m.texture_filter:
		BaseMaterial3D.TEXTURE_FILTER_NEAREST:
			filt = "filter_nearest"
		BaseMaterial3D.TEXTURE_FILTER_LINEAR:
			filt = "filter_linear"
		BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS:
			filt = "filter_nearest_mipmap"
		BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS:
			filt = "filter_linear_mipmap"
	var scissor := m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	var blend := m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA \
		or m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	var has_tex := m.albedo_texture != null
	# A UE2 Shader's own light (self-illumination / reflection map), which
	# the converter bakes into the glTF emissive texture on named maps.
	var has_glow := m.emission_enabled and m.emission_texture != null
	var code := "shader_type spatial;\nrender_mode " + ", ".join(modes) + ";\n"
	code += "uniform vec4 albedo : source_color = vec4(1.0);\n"
	if has_tex:
		code += "uniform sampler2D texture_albedo : source_color, %s, repeat_enable;\n" % filt
	code += "uniform float roughness = 0.9;\nuniform float metallic = 0.0;\n"
	code += "uniform float specular = 0.5;\nuniform float alpha_scissor_threshold = 0.5;\n"
	code += "uniform vec3 uv1_scale = vec3(1.0);\nuniform vec3 uv1_offset = vec3(0.0);\n"
	code += "uniform float bake_gain = 0.0;\n"
	if has_glow:
		code += "uniform sampler2D texture_emission : source_color, %s, repeat_enable;\n" % filt
	# Texture motion from the converter ("|uv|p<du>,<dv>|o<au>,<av>,<ru>,<rv>":
	# TexPanner / TexOscillator).
	var pan := Vector2.ZERO
	var osc := Vector4.ZERO
	# "|s": a waterfall whose streak flows over a still sheet - the colour
	# moves, the outline (alpha) stays.
	var streak := false
	if "|uv|" in m.resource_name:
		for part in m.resource_name.split("|"):
			if part == "s":
				streak = true
			var nums := part.substr(1).split(",")
			if part.begins_with("p") and nums.size() == 2:
				pan = Vector2(float(nums[0]), float(nums[1]))
			elif part.begins_with("o") and nums.size() == 4:
				osc = Vector4(float(nums[0]), float(nums[1]), float(nums[2]), float(nums[3]))
	var moving := pan != Vector2.ZERO or osc != Vector4.ZERO
	if moving:
		code += "uniform vec2 uv_pan = vec2(0.0);\nuniform vec4 uv_osc = vec4(0.0);\n"
		if streak:
			code += "varying vec2 still_uv;\n"
		code += "void vertex() {\n"
		if streak:
			code += "\tstill_uv = UV * uv1_scale.xy + uv1_offset.xy;\n"
		code += "\tUV = UV * uv1_scale.xy + uv1_offset.xy + uv_pan * TIME"
		code += " + uv_osc.xy * sin(TIME * 6.2832 * uv_osc.zw);\n}\n"
	else:
		code += "void vertex() {\n\tUV = UV * uv1_scale.xy + uv1_offset.xy;\n}\n"
	code += "void fragment() {\n\tvec4 col = albedo;\n"
	if has_tex and moving and streak:
		code += "\tcol *= vec4(texture(texture_albedo, UV).rgb, texture(texture_albedo, still_uv).a);\n"
	elif has_tex:
		code += "\tcol *= texture(texture_albedo, UV);\n"
	code += "\tALBEDO = col.rgb;\n\tMETALLIC = metallic;\n\tROUGHNESS = roughness;\n\tSPECULAR = specular;\n"
	if scissor:
		code += "\tALPHA = col.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;\n"
	elif blend:
		code += "\tALPHA = col.a;\n"
	code += "\tEMISSION = ALBEDO * (vec3(1.0) - COLOR.rgb) * bake_gain;\n"
	if has_glow:
		code += "\tEMISSION += texture(texture_emission, UV).rgb;\n"
	code += "}\n"
	# A few hundred materials share a handful of distinct codes; one Shader
	# per code, or every material compiles its own (16 s at load).
	if not _twin_shaders.has(code):
		var sh := Shader.new()
		sh.code = code
		_twin_shaders[code] = sh
	var out := ShaderMaterial.new()
	# What the collision needs to know (_solid_shape, _is_translucent).
	out.set_meta("transparency", m.transparency)
	out.shader = _twin_shaders[code]
	out.resource_name = m.resource_name
	out.set_shader_parameter("albedo", m.albedo_color)
	if has_tex:
		out.set_shader_parameter("texture_albedo", m.albedo_texture)
	if has_glow:
		out.set_shader_parameter("texture_emission", m.emission_texture)
	out.set_shader_parameter("roughness", m.roughness)
	out.set_shader_parameter("metallic", m.metallic)
	out.set_shader_parameter("specular", m.metallic_specular)
	out.set_shader_parameter("alpha_scissor_threshold", m.alpha_scissor_threshold)
	out.set_shader_parameter("uv1_scale", m.uv1_scale)
	out.set_shader_parameter("uv1_offset", m.uv1_offset)
	if moving:
		out.set_shader_parameter("uv_pan", pan)
		out.set_shader_parameter("uv_osc", osc)
	out.render_priority = m.render_priority
	t["baked"].append([out, t["bake_gain"]])
	# Water drifts - unless the map gives the material its own motion (a
	# waterfall's TexPanner: the "|uv|" marker, played by its shader).
	if String(m.resource_name).to_lower().contains("water") and not moving:
		_water_mats.append(out)
	return out


## The world's BSP water (FX_E_T WaterShader01) as the PC draws it: the
## 20 ocean frames (converter/water_atlas.py: res://tiles/sky/water_ocean.png,
## a 5 x 4 atlas) flipped at the texture's MaxFrameRate 9, swaying with the
## TexOscillator ("|uv|o..."), the dark teal base1 added where the ocean's
## alpha masks it in, and base1's alpha (150/255) as the sheet's opacity -
## the tile bake has one still frame at the ocean's own ~26% alpha, a
## speckled see-through plate. Null when the atlas is not there yet.
const OCEAN_ATLAS := "res://tiles/sky/water_ocean.png"
const OCEAN_SHADER := """
shader_type spatial;
render_mode cull_back, blend_mix, depth_draw_opaque, diffuse_lambert, specular_disabled;
uniform sampler2D ocean : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
uniform vec4 uv_osc = vec4(0.0);
uniform float bake_gain = 0.0;
uniform vec3 base : source_color = vec3(0.169, 0.224, 0.235);
uniform float opacity = 0.59;
void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy + uv_osc.xy * sin(TIME * 6.2832 * uv_osc.zw);
}
void fragment() {
	float f = floor(mod(TIME * 9.0, 20.0));
	vec2 cell = vec2(mod(f, 5.0), floor(f / 5.0));
	vec2 k = vec2(0.2, 0.25);
	// One cell of the atlas, repeated; the gradients of the unwrapped UV
	// keep the mip level (no seam line where fract() jumps).
	vec4 o = textureGrad(ocean, (cell + fract(UV)) * k, dFdx(UV) * k, dFdy(UV) * k);
	ALBEDO = clamp(mix(o.rgb, base, 0.35) + base * o.a, 0.0, 1.0);
	ALPHA = opacity;
	EMISSION = ALBEDO * (vec3(1.0) - COLOR.rgb) * bake_gain;
}
"""
static var _ocean_tex: Texture2D = null
static var _ocean_shader: Shader = null


func _ocean_twin(m: StandardMaterial3D, t: Dictionary) -> ShaderMaterial:
	if _ocean_tex == null:
		if not FileAccess.file_exists(OCEAN_ATLAS):
			return null
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(OCEAN_ATLAS)) != OK:
			return null
		img.generate_mipmaps()
		_ocean_tex = ImageTexture.create_from_image(img)
		_ocean_shader = Shader.new()
		_ocean_shader.code = OCEAN_SHADER
	var osc := Vector4.ZERO
	for part in m.resource_name.split("|"):
		var nums := part.substr(1).split(",")
		if part.begins_with("o") and nums.size() == 4:
			osc = Vector4(float(nums[0]), float(nums[1]), float(nums[2]), float(nums[3]))
	var out := ShaderMaterial.new()
	out.set_meta("transparency", m.transparency)
	out.shader = _ocean_shader
	out.resource_name = m.resource_name
	out.set_shader_parameter("ocean", _ocean_tex)
	out.set_shader_parameter("uv1_scale", m.uv1_scale)
	out.set_shader_parameter("uv1_offset", m.uv1_offset)
	out.set_shader_parameter("uv_osc", osc)
	out.render_priority = m.render_priority
	t["baked"].append([out, t["bake_gain"]])
	return out


## Preset light fade and radius cap on one tile's placed lights.
func _apply_lights_quality(t: Dictionary) -> void:
	var q: Dictionary = QUALITY[_quality]
	if t["lights"] == null:
		return
	for l in t["lights"].get_children():
		if l is Light3D:
			var fade: float = q["light_fade"]
			l.distance_fade_enabled = fade > 0.0
			l.distance_fade_begin = fade
			l.distance_fade_length = fade * 0.4
			# A light's radius decides how many pixels pay for it; the
			# mobile renderer evaluates each overlapping light per pixel.
			var cap: float = q["light_range"]
			var radius: float = l.get_meta("radius", 1600.0)
			if l is OmniLight3D:
				l.omni_range = minf(radius, cap) if cap > 0.0 else radius
			elif l is SpotLight3D:
				l.spot_range = minf(radius, cap) if cap > 0.0 else radius


## Pause animation on NPCs far from the camera; resume when they come close.
## A body on the move always animates while it is shown: NPCs are drawn
## further out than they animate (Low: 2500 / 1200), and a walker paused
## there slid across the ground frozen.
func _throttle_npc_animation() -> void:
	var cam := camera.global_position
	var limit := _npc_anim_range * _npc_anim_range
	var moving := {}
	for oid in _net_moving:
		var mrec: Dictionary = _net_objects.get(oid, {})
		if mrec.get("node") != null:
			moving[mrec["node"]] = true
	for pair in _npc_players:
		var npc: Node3D = pair[0]
		var player: AnimationPlayer = pair[1]
		var close := npc.visible and npc.global_position.distance_squared_to(cam) < limit
		var near := close or (moving.has(npc) and npc.is_visible_in_tree())
		if player.has_meta("stone"):
			near = false
		if player.active != near:
			player.active = near
	# --anim-watch: shown movers animating / not (desktop checks).
	if _args.has("anim-watch"):
		var on := 0
		var off := 0
		var far := 0
		for pair in _npc_players:
			if moving.has(pair[0]) and (pair[0] as Node3D).is_visible_in_tree():
				if (pair[1] as AnimationPlayer).active and (pair[1] as AnimationPlayer).is_playing():
					on += 1
				else:
					off += 1
				if (pair[0] as Node3D).global_position.distance_squared_to(cam) >= limit:
					far += 1
		print("[anim] movers animating %d, frozen %d (beyond the animation range %d)" % [on, off, far])


func _update_hud() -> void:
	if hud == null:
		return
	var p := player.position if player != null else camera.position
	var help := "RMB look, WASD move, Q/E down/up, wheel speed x%.2f, M quality, Esc quit"
	if player != null:
		help = "click: walk there   drag: turn camera   WASD move, Shift walk   wheel zoom (%.0f)"
		if _overlay != null:
			help = "zoom %.0f" if _as_mobile else "tap: walk   swipe: turn   pinch: zoom %.0f"
	elif _overlay != null:
		help = "drag: look   UP/DOWN: fly   speed x%.2f"
	help += "   [" + QUALITY_NAMES[_quality] + "]"
	if _debug != 0:
		help += "   [" + DEBUG_NAMES[_debug] + "]"
	var rid := get_viewport().get_viewport_rid()
	var gpu_ms := RenderingServer.viewport_get_measured_render_time_gpu(rid)
	var cpu_ms := RenderingServer.viewport_get_measured_render_time_cpu(rid)
	var frame_ms := 1000.0 / maxf(Engine.get_frames_per_second(), 1.0)
	help = ("frame %.1f ms   gpu %.1f ms   cpu %.1f ms   tris/frame %s
" % [
		frame_ms, gpu_ms, cpu_ms,
		_comma(RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))]) + help
	var meshes := 0
	var surfaces := 0
	var tris := 0
	var batched := 0
	var cells := 0
	var names := PackedStringArray()
	for key in _tiles:
		var st: Dictionary = _tiles[key]["stats"]
		meshes += st.get("meshes", 0)
		surfaces += st.get("surfaces", 0)
		tris += st.get("triangles", 0)
		batched += st.get("batched", 0)
		cells += st.get("bsp_cells", 0)
		names.append(key + ("" if _tiles[key]["ready"] else "..."))
	hud.text = ("tiles %s\n%d meshes  %d surfaces  %s tris  %d batched  %d bsp cells\nfps %d   draw calls %d\nL2 pos  %d, %d, %d\n" + help) % [
		" ".join(names),
		meshes, surfaces, _comma(tris), batched, cells,
		Engine.get_frames_per_second(),
		RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		roundi(p.x), roundi(p.z), roundi(p.y),
		_cam_dist if player != null else _speed_mul,
	]
	if _stats.get("npc", "") != "":
		hud.text += "\nNPC  %s" % _stats["npc"]
	if not _npc_records.is_empty():
		hud.text += "\nNPCs  %d near of %d, %d weapons" % [_npc_alive, _npc_records.size(), _armed]
	hud.text += "   %s" % game_time()
	if player != null and player.swimming:
		hud.text += "   swimming"
	hud.text += "
mem %d MB  video %d MB" % [
		OS.get_static_memory_usage() / 1048576,
		RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576]


static func _comma(n: int) -> String:
	var s := str(n)
	var out := ""
	var c := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		c += 1
		if c % 3 == 0 and i > 0:
			out = " " + out
	return out


func _capture() -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var dir := _shot_path.get_base_dir()
	if dir != "":
		DirAccess.make_dir_recursive_absolute(dir)
	img.save_png(_shot_path)
	if _flag != null and _flag.visible:
		var sp := camera.unproject_position(_flag_world)
		print("[shot] flag anchor on screen at %d, %d" % [roundi(sp.x), roundi(sp.y)])
	print("[shot] %s  (%dx%d)" % [_shot_path, img.get_width(),
		img.get_height()])
	var avg := 0.0
	if _frame_times.size() > 0:
		var total := 0.0
		for t in _frame_times:
			total += t
		avg = _frame_times.size() / total
	var n := maxi(_frame_times.size(), 1)
	print("[perf] avg fps %.1f over %d frames, worst frame %.0f ms, gpu %.1f ms, cpu %.1f ms, draw calls %d, objects %d, primitives %s, batched %d" % [
		avg, _frame_times.size(), _max_delta * 1000.0, _gpu_ms_sum / n, _cpu_ms_sum / n,
		RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME),
		_comma(RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)),
		_stats.get("batched", 0)])
	get_tree().quit()


## The connection to the game server is gone (closed, or silent past the
## heartbeat): the character stops, and a message that cannot be missed -
## the debug line alone is hidden on a phone, so the game went on as if
## nothing happened. Yes goes back to the login screen, No closes the game.
func _lost_connection(why: String) -> void:
	if _lost:
		return
	_lost = true
	KeepAlive.stop()
	if _plates != null and _plates.rw_window("stream") != null:
		_plates.rw_window("stream").stop_stream()
	if player != null:
		player.stop()
	if _plates != null:
		_plates.confirm.queue.clear()
		_plates.confirm.push("%s You have been disconnected. Return to the login screen?%s" % [why, 				"" if OS.get_name() == "iOS" else " (No closes the game.)"], -1, "disconnected", {})


## Back to the login screen with the connection closed.
func _to_login() -> void:
	var net: Node = get_node("/root/Net")
	_rw_close_all()
	net.disconnect_all()
	get_tree().change_scene_to_file("res://login.tscn")


func _fail(msg: String) -> void:
	push_error(msg)
	print(msg)
	if hud:
		hud.text = msg


# ------------------------------------------------------------- tutorial

## The client-event bits the server armed (TutorialEnableClientEvent 0xA8).
var _tut_armed := 0
var _lost := false            # the server connection is gone (_lost_connection)
## The tutorial viewer or the NPC dialogue being dragged / scrolled.
var _html_drag = null


## Report a tutorial client event once, only when the server armed it and
## only the client's own ones: 1 moved, 2 camera turned, 8 view reset (the
## rest of the mask the server fires itself).
func _tut_event(bit: int) -> void:
	if not (_tut_armed & bit) or not bit in [1, 2, 8]:
		return
	_tut_armed &= ~bit
	get_node("/root/Net").send_tutorial("event", bit)


## A tap on the tutorial viewer or its "?" button. Links go back as
## RequestTutorialLinkHtml 0x85, buttons as RequestTutorialPassCmdToServer
## 0x86; the server closes the page itself (0xA9), so nothing hides here.
func _tut_tap(act: Dictionary, screen: Vector2) -> void:
	var net: Node = get_node("/root/Net")
	var tw = _plates.tut
	match str(act["kind"]):
		"tut_mark":
			UIKit.play("InterfaceSound/click_01", -8.0)
			net.send_tutorial("mark", _plates.tut_mark)
			_plates.tut_mark = 0
		"tut_close":
			UIKit.play("InterfaceSound/click_01", -8.0)
			tw.open = false
		"tut_view", "tut_tap":
			var ti := int(act.get("tap", -1))
			if ti < 0:
				ti = tw.nearest_tap(_plates.size, screen, 10.0 * _ui_scale())
				if ti < 0:
					return
			UIKit.play("InterfaceSound/click_01", -8.0)
			_tut_send(tw.tap(ti))
		"tut_ok":
			var pending: Dictionary = tw.confirm.get("act", {})
			tw.confirm = {}
			UIKit.play("InterfaceSound/click_01", -8.0)
			_tut_send(pending)
		"tut_cancel":
			tw.confirm = {}
			UIKit.play("InterfaceSound/click_01", -8.0)


## The community board's taps: its tabs, links and buttons (bypass _bbs...
## to the server, which answers with the next page), edit boxes, close.
func _bbs_tap(act: Dictionary, screen: Vector2) -> void:
	var net: Node = get_node("/root/Net")
	var bw = _plates.board
	match str(act["kind"]):
		"bbs_close":
			UIKit.play("InterfaceSound/click_01", -8.0)
			bw.open = false
			_html_stop_typing()
		"bbs_tab":
			UIKit.play("InterfaceSound/click_01", -8.0)
			bw.tab = int(act["tab"])
			_html_stop_typing()
			net.send_bypass(str(bw.TABS[bw.tab][1]))
		"bbs_view", "bbs_tap":
			var ti := int(act.get("tap", -1))
			if ti < 0:
				ti = bw.nearest_tap(_plates.size, screen, 10.0 * _ui_scale())
				if ti < 0:
					return
			var res: Dictionary = bw.tap(ti)
			UIKit.play("InterfaceSound/click_01", -8.0)
			if res.has("edit"):
				_html_type(str(res["edit"]), bw)
			else:
				_bbs_send(res)
		"bbs_ok":
			var pending: Dictionary = bw.confirm.get("act", {})
			bw.confirm = {}
			UIKit.play("InterfaceSound/click_01", -8.0)
			_bbs_send(pending)
		"bbs_cancel":
			bw.confirm = {}
			UIKit.play("InterfaceSound/click_01", -8.0)


func _bbs_send(res: Dictionary) -> void:
	if res.is_empty() or str(res.get("cmd", "")) == "":
		return
	_html_stop_typing()
	if str(res["send"]) == "url":
		OS.shell_open(str(res["cmd"]))
		return
	var net: Node = get_node("/root/Net")
	if str(res["send"]) == "link":
		net.send_link(str(res["cmd"]))
	else:
		net.send_bypass(str(res["cmd"]))
	if res.get("hide", false):
		_plates.board.open = false


func _tut_send(res: Dictionary) -> void:
	if not res.has("send"):
		return
	get_node("/root/Net").send_tutorial("link" if str(res["send"]) == "link" else "cmd", str(res["cmd"]))


# ---------------------------------------------------------------- macros

const MacroRun := preload("res://ui/macro_run.gd")
var _macro_run := MacroRun.new()


func _macro_setup() -> void:
	var mw = _plates.macro
	if mw.net != null:
		return
	mw.net = get_node("/root/Net")
	mw.sys_text = func(id: int) -> String: return _plates.chat.sys_text({"id": id, "params": []})
	mw.skill_name = func(id: int) -> String:
		return str(_plates.shortcuts.skill_info(id, int(_plates.shortcuts.skills.get(id, {}).get("level", 1)))[0])
	mw.skill_id = func(name: String) -> int:
		var want := name.to_lower()
		for sid in _plates.shortcuts.skills:
			var info: Array = _plates.shortcuts.skill_info(int(sid), int(_plates.shortcuts.skills[sid].get("level", 1)))
			if str(info[0]).to_lower() == want:
				return int(sid)
		return 0
	mw.action_cmd = func(id: int) -> String:
		var row: Array = _plates.shortcuts.action_info(id)
		return str(row[2]) if row.size() > 2 else ""
	_macro_run.m = self


func _macro_start(id: int) -> void:
	_macro_setup()
	var mac: Dictionary = _plates.macro.by_id(id)
	if mac.is_empty():
		return
	_macro_run.acting = false
	_macro_run.stop()
	_macro_run.start(mac)


## /target <name>: an object we know by that name (us, players, NPCs).
func _macro_find(name: String) -> int:
	var want := name.to_lower()
	if want == str(me.get("name", "")).to_lower():
		return _my_id
	var best := 0
	var bd := INF
	for oid in _net_objects:
		var rec: Dictionary = _net_objects[oid]
		if str(rec.get("name", "")).to_lower() != want:
			continue
		var d: float = (rec["pos"] as Vector3).distance_to(player.global_position) if player != null else 0.0
		if d < bd:
			bd = d
			best = int(oid)
	return best


func _macro_tick() -> void:
	if _plates == null:
		return
	_macro_run.tick()
	var rid := int(_macro_run.macro.get("id", 0)) if _macro_run.active() else 0
	_plates.macro.running = rid
	_plates.shortcuts.running_macro = rid


# ------------------------------------------------------------ system menu

var _restarting := false


## A System Menu button (system_menu_wnd.gd): the window closes, the
## button's window opens or its action runs.
func _system_menu(id: String) -> void:
	_plates.system_menu = false
	var net: Node = get_node("/root/Net")
	match id:
		"close":
			pass
		"buy":
			_do_action(28)
		"sell":
			_do_action(10)
		"package":
			_do_action(61)
		"findstore":
			_do_action(57)
		"partymatch":
			_do_action(11)
		"action", "quest", "clan":
			_menu_button(id)
		"contacts":
			_plates.friend.net = net
			_plates.friend.sys_text = _plates.chat.sys_text
			_plates.friend.show_window()
		"mail":
			_mail_setup()
			_plates.mail.show_box()
		"macro":
			_macro_setup()
			_plates.macro.open = true
		"services":
			var sv: RefCounted = _plates.rw_window("services")
			if sv != null:
				sv.show_window()
				_plates.raise("rw:services")
		"bbs":
			# The main server's board is the desktop's Ultralight one (window
			# 10): ui/board_hub_wnd.gd rebuilds it.
			var bh: RefCounted = _plates.rw_window("board_hub")
			if bh != null:
				bh.show_window()
				_plates.raise("rw:board_hub")
			else:
				net.send_show_board()
		"vote":
			# The board hub's Vote section (VoteBoard.java).
			_rw_tap({"kind": "rw", "w": "board_hub", "id": "rail_act", "what": "vote"})
		"hunt":
			if not _plates.map_wnd.open:
				_map_toggle()
		"option":
			_options_setup()
			_plates.options.open = not _plates.options.open
		"instance":
			net.send_ints(0xB3, [114])
		"castle":
			_rw_show("siege")
		"olympiad":
			_rw_show("olympiad")
		"restart":
			_plates.confirm.push("Do you want to restart the game?", -1, "restart", {})
		"quit":
			_plates.confirm.push("Do you want to log out?" if OS.get_name() == "iOS" 				else "Do you want to exit the game?", -1, "quit", {})


# ------------------------------------------------------------------- map

## How the Map window and the radar ask for a town's own picture.
func _map_need_town() -> void:
	_plates.map_wnd.need_town = func(file: String) -> void:
		var c := get_node_or_null("/root/Content")
		if c != null:
			await c.ensure("townmap_" + file.get_basename().trim_prefix("town_"))


func _map_toggle() -> void:
	var mw = _plates.map_wnd
	_map_need_town()
	mw.open = not mw.open
	if not mw.open or mw.ready or mw.loading:
		return
	mw.follow = true
	if mw.load_map():
		return
	var content := get_node_or_null("/root/Content")
	if content == null:
		return
	mw.loading = true
	mw.failed = false
	mw.progress = func() -> float: return float(content.progress("map_world"))
	await content.refresh_manifest()
	content.forget_failures()
	var ok: bool = await content.ensure("map_world")
	mw.loading = false
	if not ok or not mw.load_map():
		mw.failed = true
		print("[map] map_world: download %s, load %s" % [ok, mw.ready])


## Where we, the party and the quest marker are, for the open map.
func _map_tick() -> void:
	if _plates == null or not _plates.map_wnd.open:
		return
	var mw = _plates.map_wnd
	if player != null:
		mw.me = {"at": _world_to_l2(player.global_position), "yaw": player.rotation.y}
	var pl := []
	for m in _plates.party.members:
		var rec: Dictionary = _net_objects.get(int(m.get("oid", 0)), {})
		if not rec.is_empty():
			pl.append({"name": str(m.get("name", "")), "at": _world_to_l2(rec["pos"])})
	mw.party = pl
	var qt: Dictionary = _plates.quest.target
	mw.target = qt["loc"] if qt.has("loc") else Vector3.INF


# --------------------------------------------------------------- options

func _options_setup() -> void:
	_plates.options.value = func(key: String) -> Variant: return _option_get(key)


## The Options window's values: the live state, or the saved choice.
func _option_get(key: String) -> Variant:
	if key.begins_with("key:"):
		_keys_cfg()
		return int(_key_map[int(key.substr(4))])
	if key.begins_with("pad_"):
		_pad_cfg()
		if key.begins_with("pad_btn:"):
			return int(_pad_map[int(key.substr(8))])
		if key.begins_with("pad_down:"):
			return _pad_in_down(int(key.substr(9)))
		match key:
			"pad_invert":
				return _pad_invert
			"pad_sens":
				return _pad_sens
			"pad_rows":
				return _plates.shortcuts.rows
		return false
	match key:
		"quality":
			return _quality
		"ui_scale":
			return UIKit.scale_choice()
		"ui_auto":
			return UIKit.auto_unit(_plates.size)
		"perf":
			return _dev_text
		"master", "music", "ambient", "effects", "voice":
			return UIKit.volume(key)
		_ when view.has(key):
			return view.value(key)
		"crests":
			return _plates.show_crests
		"quest_auto":
			_plates.quest._load_auto()
			return not _plates.quest.auto_off
		"lock_bar":
			return _plates.shortcuts.locked
		"show_mods":
			return not _plates.mods.hidden
		"refuse_whisper":
			return _plates.friend.refusal
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	return bool(cfg.get_value("game", key, false))


func _option_set(key: String, v: Variant) -> void:
	if view.has(key):
		view.put(key, v)
		return
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	if key.begins_with("key:") or key == "key_default" or key == "key_clear":
		_keys_cfg()
		if key == "key_default":
			_key_map = _key_default_map()
		elif key == "key_clear":
			_key_map.fill(0)
		else:
			var code := int(v)
			if code != 0:
				# One key, one slot: taking it from another slot frees that one.
				var had := _key_map.find(code)
				if had >= 0:
					_key_map[had] = 0
			_key_map[int(key.substr(4))] = code
		cfg.set_value("keys", "map", _key_map)
		cfg.save(SETTINGS_PATH)
		return
	if key.begins_with("pad_"):
		_pad_cfg()
		if key.begins_with("pad_btn:"):
			_pad_map[int(key.substr(8))] = clampi(int(v), -1, 35)
		elif key == "pad_invert":
			_pad_invert = bool(v)
		elif key == "pad_sens":
			_pad_sens = clampf(float(v), 0.0, 1.0)
		elif key == "pad_default":
			_pad_invert = false
			_pad_sens = 0.5
			_pad_map = _pad_default_map()
			_pad_in = _pad_default_in()
		_pad_save(cfg)
		cfg.save(SETTINGS_PATH)
		return
	match key:
		"reset_places":
			_reset_places(cfg)
		"ui_scale":
			UIKit.set_scale_choice(int(v))
			_plates.queue_redraw()
			return
		"quality":
			_apply_quality(int(v))
			cfg.set_value("video", "quality", _quality)
		"perf":
			_set_dev_text(bool(v), false)
			cfg.set_value("ui", "dev_text", bool(v))
		"master", "music", "ambient", "effects", "voice":
			UIKit.set_volume(key, float(v))
			return
		"crests":
			_plates.show_crests = bool(v)
			cfg.set_value("game", "crests", bool(v))
		"quest_auto":
			_plates.quest.auto_off = not bool(v)
			_plates.quest._save_auto()
			return
		"lock_bar":
			_plates.shortcuts.locked = bool(v)
			cfg.set_value("ui", "shortcut_locked", bool(v))
		"show_mods":
			# Hidden, both are off: a Ctrl nobody sees forces no attack.
			_plates.mods.hidden = not bool(v)
			if _plates.mods.hidden:
				_plates.mods.clear()
			cfg.set_value("ui", "mods_hidden", _plates.mods.hidden)
		"refuse_whisper":
			# Message refusal is the server's (RequestBlock 3 on / 4 off).
			get_node("/root/Net").send_block(3 if bool(v) else 4)
			return
		_:
			cfg.set_value("game", key, bool(v))
	cfg.save(SETTINGS_PATH)


## Options > Display > Back to their places (the browser client's): every window,
## the target window, shortcut bar, Ctrl / Shift bar and radar where they start.
func _reset_places(cfg: ConfigFile) -> void:
	_plates.target_off = Vector2.ZERO
	_plates.shortcuts.offset = Vector2.ZERO
	_plates.mods.offset = Vector2.ZERO
	_plates.radar.offs = {"L": Vector2.ZERO, "P": Vector2.ZERO}
	for k in ["target_offset", "shortcut_offset", "mod_offset", "radar_offset_l", "radar_offset_p"]:
		cfg.set_value("ui", k, Vector2.ZERO)
	for prop in _plates.get_property_list():
		var w = _plates.get(str(prop["name"]))
		if w is Object and not (w is Node) and "pos" in w and w.pos is Vector2:
			w.pos = Vector2(-1, -1)
	_plates.queue_redraw()


## ExShowQuestInfo: the quests for our level and class (journal ones left out).
func _quest_list_open() -> void:
	if _plates == null:
		return
	var have := {}
	for q in _plates.quest.list:
		have[int(q["id"])] = true
	_plates.qlist.build(int(me.get("level", 1)), int(me.get("class_id", 0)), have)


## Where a ray first goes under a loaded tile's terrain (its height samples,
## no physics), or INF: tapping ground beyond the built collision.
func _ray_terrain(from: Vector3, dir: Vector3) -> Vector3:
	var step := 32.0
	var prev := from
	var t := step
	while t < 20000.0:
		var p := from + dir * t
		var tile: Dictionary = _tiles.get(_tile_key_at(p), {})
		var terrain: Node = tile.get("terrain")
		if terrain != null:
			var h: float = terrain.height_at(p.x, p.z)
			if h != INF and p.y <= h:
				# Halve the last step a few times for the crossing point.
				var a := prev
				var b := p
				for i in 6:
					var m := (a + b) * 0.5
					var hm: float = terrain.height_at(m.x, m.z)
					if hm != INF and m.y <= hm:
						b = m
					else:
						a = m
				var hb: float = terrain.height_at(b.x, b.z)
				return Vector3(b.x, hb if hb != INF else b.y, b.z)
		prev = p
		t += step
	return Vector3.INF


# ------------------------------------------------------------- map effects

const MapEmitters := preload("res://fx/emitters.gd")
## How far from the camera a map effect (fire, torch, smoke) runs, by
## quality: Low / Medium / High.
const FX_RADIUS := [2500.0, 3500.0, 5000.0]


## The tile's Emitter actors (converter/emitter_export.py ->
## tiles/world/<key>/<key>.emitters.json, textures in its fx/).
func _load_tile_fx(t: Dictionary, key: String, path: String) -> void:
	var fx_path := path.get_base_dir().path_join(key).path_join(key + ".emitters.json")
	if _args.has("no-map-fx"):
		return
	# A browser always asks: a released pack's files still look present.
	if OS.has_feature("web") or not FileAccess.file_exists(fx_path):
		# Its own small pack (tilefx_<key>), fetched while the tile loads.
		var content := get_node_or_null("/root/Content")
		if content == null or not await content.ensure("tilefx_" + key) or not FileAccess.file_exists(fx_path):
			return
		if not _tiles.has(key):
			return   # unloaded meanwhile
	MapEmitters.budget = [0.25, 0.5, 1.0][_quality]
	var fx := MapEmitters.new()
	fx.name = "MapFx_" + key
	add_child(fx)
	var n: int = fx.load_file(fx_path)
	t["fx"] = fx
	fx.cull(camera.global_position if camera != null else Vector3.ZERO, FX_RADIUS[_quality])
	print("[fx] %s: %d map emitters" % [key, n])


func _cull_tile_fx() -> void:
	if camera == null:
		return
	var at := camera.global_position
	for k in _tiles:
		var fx = _tiles[k].get("fx")
		if fx != null and is_instance_valid(fx):
			fx.cull(at, FX_RADIUS[_quality])


## Fire and glow surfaces (scene_export.py names them "<mat>|fx|add|f16|r30"):
## unshaded, additive (black adds nothing: only the flame shows) or blended,
## no depth write, both sides; an animated texture is a strip of its frames,
## stepped through at its rate.
func _fx_twin(m: StandardMaterial3D) -> ShaderMaterial:
	var parts := m.resource_name.split("|")
	var add := parts.has("add")
	var frames := 1
	var fps := 0.0
	for p in parts:
		if p.begins_with("f") and p.substr(1).is_valid_int():
			frames = maxi(int(p.substr(1)), 1)
		elif p.begins_with("r") and p.substr(1).is_valid_int():
			fps = float(p.substr(1))
	var code := "shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, %s;
" % (
		"blend_add" if add else "blend_mix")
	# Water without frames tiles (Orbis' pools: UVs in the hundreds); clamped it
	# smeared into stripes.
	code += "uniform sampler2D tex : source_color, filter_linear_mipmap, %s;
" % ("repeat_enable" if frames <= 1 and "water" in m.resource_name.to_lower() else "repeat_disable")
	code += "uniform float frames = 1.0;
uniform float fps = 0.0;
uniform float phase = 0.0;
"
	# Fire is flat sheets (a flame strip, a glow card behind it): seen from
	# the side they were two thin lines. They turn about the upright to
	# face the camera (Y billboard about the mesh's origin, the sheets' own
	# centre), as the desktop's particle fires do; scale kept.
	# Water is never turned: the falls are cylinders and rings (O_E_Found,
	# O_E_Water: waterfall001_shader, 8 frames) - turned to face the camera
	# their layers piled into a solid white sheet and the rims became dashed
	# lines across it.
	var low := m.resource_name.to_lower()
	if (frames > 1 or "fire" in low or "flame" in low) and not "water" in low:
		code += "void vertex() {\n"
		code += "\tMODELVIEW_MATRIX = VIEW_MATRIX * mat4(vec4(normalize(cross(vec3(0.0, 1.0, 0.0), INV_VIEW_MATRIX[2].xyz)), 0.0), vec4(0.0, 1.0, 0.0, 0.0), vec4(normalize(cross(INV_VIEW_MATRIX[0].xyz, vec3(0.0, 1.0, 0.0))), 0.0), MODEL_MATRIX[3]);\n"
		code += "\tMODELVIEW_MATRIX = MODELVIEW_MATRIX * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0), vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0), vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0), vec4(0.0, 0.0, 0.0, 1.0));\n"
		code += "}\n"
	code += "void fragment() {
"
	code += "	vec2 uv = UV;
"
	code += "	if (frames > 1.0) {
		float f = floor(mod(TIME * fps + phase, frames));
		uv.x = (fract(uv.x) + f) / frames;
	}
"
	# Mip level from the unwrapped UV: where fract() jumps a frame back,
	# the jump's derivative picked the smallest mip - a dashed grey line
	# across a waterfall at every place its UV crosses a whole number.
	code += "	vec4 c = textureGrad(tex, uv, dFdx(UV) * vec2(1.0 / frames, 1.0), dFdy(UV) * vec2(1.0 / frames, 1.0));
"
	if add:
		# The desktop lights its added water (Brighten) like any other mesh:
		# a fall in a building's shade added ~+60, unshaded here it was
		# +135, a solid white sheet. 0.4 keeps it a see-through veil.
		var gain := "0.4" if "water" in low else "1.0"
		code += "	ALBEDO = c.rgb * c.a * %s;
	ALPHA = 1.0;
" % gain
	else:
		code += "	ALBEDO = c.rgb;
	ALPHA = c.a;
"
	code += "}
"
	var sh := Shader.new()
	sh.code = code
	var sm := ShaderMaterial.new()
	sm.shader = sh
	sm.resource_name = m.resource_name
	sm.set_shader_parameter("tex", m.albedo_texture)
	sm.set_shader_parameter("frames", float(frames))
	sm.set_shader_parameter("fps", fps if fps > 0.0 else 15.0)
	return sm


# ----------------------------------------------------------- force attack

## The desktop's Ctrl (attack a player who is not fair game) on a phone: an
## attack skill / Attack on such a player asks first ("Attack <name>?") and
## Yes arms it for that target. Armed (the target window framed red),
## attacks go as AttackRequest, skills with ctrl, and a tap on the target
## attacks it; it lapses FORCE_MS after the Yes (attacks do not extend it)
## or on a target change. Heals and buffs are never forced or asked.
const FORCE_MS := 10000
var _force_oid := 0
var _force_until := 0
static var _offensive := {}


## Our target is another player who cannot be attacked without forcing.
func _peaceful_target() -> bool:
	if target.is_empty() or not target.has("appearance"):
		return false
	if int(target.get("object_id", 0)) == _my_id:
		return false
	if bool(target.get("attackable", false)):
		return false
	return int(target.get("karma", 0)) <= 0 and int(target.get("pvp_flag", 0)) == 0


func _force_armed() -> bool:
	return not target.is_empty() and int(target.get("object_id", 0)) == _force_oid \
		and Time.get_ticks_msec() < _force_until


## The Ctrl / Shift buttons (ui/mod_bar.gd); a macro's own lines say
## themselves whether they force or stand.
func _mod_ctrl() -> bool:
	return _plates != null and _plates.mods.ctrl() and not _macro_run.acting


func _mod_shift() -> bool:
	return _plates != null and _plates.mods.shift() and not _macro_run.acting


func _force_arm() -> void:
	_force_oid = int(target.get("object_id", 0)) if not target.is_empty() else 0
	_force_until = Time.get_ticks_msec() + FORCE_MS


func _force_ask(data: Dictionary) -> void:
	var who := str(target.get("name", "this player"))
	_plates.confirm.push("Attack %s? They are not flagged for combat." % who, -1, "force", data)


static func _is_offensive(skill_id: int) -> bool:
	if _offensive.is_empty():
		var f := FileAccess.open("res://ui/offensive.json", FileAccess.READ)
		_offensive = {0: true}
		if f != null:
			var d: Variant = JSON.parse_string(f.get_as_text())
			if d is Array:
				for i in d:
					_offensive[int(i)] = true
	return _offensive.has(skill_id)


## Every skill use by hand or macro: forced when armed against a peaceful
## player, asked first when not, plain otherwise.
func _cast_skill(skill_id: int, ctrl := false, shift := false) -> void:
	var net: Node = get_node("/root/Net")
	shift = shift or _mod_shift()
	if _mod_ctrl():
		net.send_skill(skill_id, true, shift)
		return
	if _peaceful_target() and _is_offensive(skill_id):
		if _force_armed():
			net.send_skill(skill_id, true, shift)
		else:
			_force_ask({"skill": skill_id})
		return
	net.send_skill(skill_id, ctrl, shift)


# ------------------------------------------------------------ quest guide

## The desktop's location guide: LineageEffect.e_u088_a (a disk with an
## arrow, LineageEffectsStaticmeshes etc_questguide00-02) at our feet,
## turned toward the quest / tutorial / quest-list target; gone within
## GUIDE_NEAR of it.
const GUIDE_FX := "e_u088_a"
const GUIDE_NEAR := 300.0
## Above the head (player_head: the crown), a small halo-sized disk.
const GUIDE_ABOVE := 4.0
const GUIDE_SCALE := 0.4
var _guide_fx = null
var _guide_loading := false


func _guide_tick() -> void:
	if player == null or _plates == null:
		return
	var qt: Dictionary = _plates.quest.target
	var want := false
	var yaw := 0.0
	if qt.has("loc"):
		var to: Vector3 = _l2_to_world(qt["loc"])
		var flat := Vector3(to.x - player.global_position.x, 0.0, to.z - player.global_position.z)
		if flat.length() >= GUIDE_NEAR:
			want = true
			# The disk's arrow points along its +X (not -Z, a character's front).
			yaw = atan2(-flat.z, flat.x)
	if not want:
		if _guide_fx != null and is_instance_valid(_guide_fx):
			_guide_fx.queue_free()
		_guide_fx = null
		return
	if _guide_fx != null and is_instance_valid(_guide_fx):
		_guide_fx.yaw_override = yaw
		return
	if _guide_loading:
		return
	_guide_loading = true
	await get_node("/root/Content").ensure_files(["res://tiles/fx/effects/%s.json" % GUIDE_FX])
	_guide_loading = false
	if player == null or not is_instance_valid(player):
		return
	# Carried: its particles ride it, so turning it turns the arrow (in
	# world space they kept their first heading). Sustained, not looping:
	# its spawn-in burst plays once, the disk and arrow respawn (looping
	# restarted the burst - the flashing). Floats over the head, shrunk
	# (at full size the ring is wider than the character).
	var fx = Effect.play(self, GUIDE_FX, player.global_position + Vector3(0.0, player_head + GUIDE_ABOVE, 0.0),
		Basis(Vector3.UP, yaw), player, GUIDE_SCALE, false, true)
	if fx != null:
		fx.max_time = INF
		fx.sustain = true
		fx.yaw_override = yaw
		_guide_fx = fx
