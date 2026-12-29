extends RefCounted
##
## Options > Display, what it does in the world (main.gd owns one, `m`): whose
## names show, how many characters are drawn at once, the gamma, the items
## on the ground, the automatic resolution (pace.gd). Saved in settings.cfg
## [game], read once.

const Pace := preload("res://pace.gd")
const SETTINGS := "user://settings.cfg"
## The browser client's (and the desktop's) five. 0.8 is the game as it
## always looked here: the curve applied is value ^ (0.8 / gamma).
const GAMMAS := [0.4, 0.6, 0.8, 1.0, 1.2]
const GAMMA_PLAIN := 0.8
const MOST := [15, 30, 60, 100, 0]
const NAMES := ["name_me", "name_npc", "name_clan", "name_party", "name_other"]

var m: Node = null               # main.gd
var names := {"name_me": true, "name_npc": true, "name_clan": true, "name_party": true, "name_other": true}
var radar := true
var drops := 1                   # 0 hidden, 1 shown, 2 with their names
var most := 0                    # characters shown at once, 0 = all
var gamma := GAMMA_PLAIN
var auto_res := true
var view_mul := 1.0              # Video > View distance: x the quality preset's (Near 0.6 .. Max 2)
var pace := Pace.new()
var _party := {}                 # party members' object ids, this frame's
var _any_out := false
var _most_t := 0.0
var _fps_n := 0
var _fps_t := 0.0


func load_cfg() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	for k in names:
		names[k] = bool(cfg.get_value("game", k, true))
	radar = bool(cfg.get_value("game", "radar", true))
	drops = clampi(int(cfg.get_value("game", "drops", 1)), 0, 2)
	most = maxi(int(cfg.get_value("game", "most", 0)), 0)
	gamma = clampf(float(cfg.get_value("game", "gamma", GAMMA_PLAIN)), 0.4, 1.2)
	auto_res = bool(cfg.get_value("game", "auto_res", true))
	view_mul = clampf(float(cfg.get_value("game", "view_mul", 1.0)), 0.6, 2.0)


func has(key: String) -> bool:
	return names.has(key) or key in ["radar", "drops", "most", "gamma", "auto_res", "view_mul"]


func value(key: String) -> Variant:
	return names[key] if names.has(key) else get(key)


## Set one, put it into effect and save it.
func put(key: String, v: Variant) -> void:
	if names.has(key):
		names[key] = bool(v)
	else:
		match key:
			"radar":
				radar = bool(v)
				if m._plates != null:
					m._plates.radar.on = radar
			"drops":
				drops = clampi(int(v), 0, 2)
				show_drops()
			"most":
				most = maxi(int(v), 0)
				nearest()
			"gamma":
				gamma = clampf(float(v), 0.4, 1.2)
				apply_gamma()
			"view_mul":
				view_mul = clampf(float(v), 0.6, 2.0)
				m._apply_quality(m._quality)
			"auto_res":
				auto_res = bool(v)
				if not auto_res:
					pace.off()
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	cfg.set_value("game", key, value(key))
	cfg.save(SETTINGS)


# ----------------------------------------------------------------- names

## Once a frame, before named().
func begin_names() -> void:
	_party = {}
	if m._plates != null:
		for p in m._plates.party.members:
			_party[int(p["oid"])] = true


## Someone's name is wanted. The target's always is.
func named(rec: Dictionary) -> bool:
	if is_same(rec, m.target):
		return true
	if not rec.has("appearance"):
		return names["name_npc"]
	if _party.has(int(rec.get("object_id", 0))):
		return names["name_party"]
	var clan := int(m.me.get("clan_id", 0))
	if clan > 0 and int(rec.get("clan_id", 0)) == clan:
		return names["name_clan"]
	return names["name_other"]


func named_me() -> bool:
	return names["name_me"] or bool(m.target.get("self", false))


# ----------------------------------------------------------------- items

func show_drops() -> void:
	for oid in m._ground:
		drop_shown(m._ground[oid]["node"])


func drop_shown(node: Variant) -> void:
	if node != null and is_instance_valid(node):
		(node as Node3D).visible = drops > 0


# ------------------------------------------------- characters shown at once

## Only so many bodies: the target, the party, the pets, and the nearest of
## the rest. One left out keeps its record ("out") but no body: none is
## built for it, one it has is hidden and stands still.
func nearest() -> void:
	var recs: Array = m._npc_records
	if most <= 0 or recs.size() + 1 <= most or m.player == null:
		if _any_out:
			_any_out = false
			for rec in recs:
				set_out(rec, false)
		return
	_any_out = true
	var keep := {}
	if m._plates != null:
		keep[int(m._plates.pet.summon.get("object_id", 0))] = true
		for p in m._plates.party.members:
			keep[int(p["oid"])] = true
			var pet: Dictionary = p.get("pet", {})
			keep[int(pet.get("object_id", pet.get("oid", 0)))] = true
	var here: Vector3 = m.player.global_position
	var rest := []
	for rec in recs:
		if is_same(rec, m.target) or (rec.has("object_id") and keep.has(int(rec["object_id"]))):
			set_out(rec, false)
			continue
		# Those drawn already stay a little longer, so that two at the edge
		# do not take turns.
		var p: Vector3 = rec["pos"]
		rest.append([Vector2(p.x - here.x, p.z - here.z).length() * (1.1 if rec.get("out", false) else 1.0), rec])
	rest.sort_custom(func(a, b) -> bool: return a[0] < b[0])
	for i in rest.size():
		set_out(rest[i][1], i >= most)


func set_out(rec: Dictionary, out: bool) -> void:
	var node = rec.get("node")
	if node != null and is_instance_valid(node) and (out or bool(rec.get("out", false))):
		(node as Node3D).visible = not out
	if out:
		rec["out"] = true
	elif rec.has("out"):
		rec.erase("out")
	else:
		return
	# The lasting effects on it (they follow it, but are not its children).
	var oid := int(rec.get("object_id", 0))
	var fxs: Array = [(m._team_fx.get(oid, {}) as Dictionary).get("fx")]
	fxs.append_array(((m._ave.get(oid, {}) as Dictionary).get("fx", {}) as Dictionary).values())
	for fx in fxs:
		if fx is Node3D and is_instance_valid(fx):
			(fx as Node3D).visible = not out


## It became the target: shown at once.
func show_now(rec: Dictionary) -> void:
	if not bool(rec.get("out", false)):
		return
	set_out(rec, false)
	if rec.get("node") == null and m._npc_root != null:
		if m._gear_ready(rec) if rec.has("appearance") else m._proto_ready(str(rec["glb"])):
			m._spawn_record(rec)


# ----------------------------------------------------------------- gamma

## A colour curve in the picture's own last step; at the plain value it is
## switched off and costs nothing.
func apply_gamma() -> void:
	var env: Environment = m._env
	if env == null:
		return
	if absf(gamma - GAMMA_PLAIN) < 0.01:
		env.adjustment_enabled = false
		env.adjustment_color_correction = null
		return
	var img := Image.create(256, 1, false, Image.FORMAT_RGB8)
	for i in 256:
		var v := pow(i / 255.0, GAMMA_PLAIN / gamma)
		img.set_pixel(i, 0, Color(v, v, v))
	env.adjustment_color_correction = ImageTexture.create_from_image(img)
	env.adjustment_enabled = true


# ------------------------------------------------------------------ tick

func tick(delta: float) -> void:
	_most_t += delta
	if _most_t >= 0.25:
		_most_t = 0.0
		nearest()
	_fps_n += 1
	_fps_t += delta
	if _fps_t < 0.5:
		return
	if auto_res and m._scale_override <= 0.0 and m._debug == 0:
		pace.tick(_fps_n / _fps_t, _fps_t > 2.5 or m._loading_layer != null or not m._teleport.is_empty()
			or m._tile_loading != "")
	_fps_n = 0
	_fps_t = 0.0
