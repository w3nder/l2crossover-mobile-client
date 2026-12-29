extends Node3D
##
## A map's particle effects, played back from converter/emitter_export.py's
## <map>.emitters.json: every Emitter actor's sprite emitters, simulated the
## UE2 way on the CPU and drawn as one MultiMesh of camera-facing quads each.
##
## Per particle, as ParticleEmitter does it: a start position from the
## emitter's shape (box, sphere or polar ranges, plus StartLocationOffset),
## a start velocity from StartVelocityRange, Acceleration, a lifetime from
## LifetimeRange; size StartSizeRange times the SizeScale curve, colour
## ColorMultiplierRange times the ColorScale curve times Opacity, faded in
## until FadeInEndTime and out from FadeOutStartTime (seconds of age);
## spin from StartSpinRange / SpinsPerSecondRange (revolutions), orbiting
## the emitter when UseRevolution; the texture's USubdivisions x
## VSubdivisions cells picked at random, fixed, or run through over the
## life. Curves are in relative time (0..1 of the life). DrawStyle picks
## the blend: 3 Translucent and 6 Brighten add, 1 AlphaBlend mixes,
## 2 Modulated multiplies, 5 Darken subtracts.
##
## Every emitter starts warmed up (ages spread over one life) and respawns
## its dead, which is what a looping ambient effect looks like at any
## moment. Beam, trail and mesh emitters are not drawn yet.

const SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled, %s;
uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 cells = vec2(1.0);
uniform int facing = 0;   // 0 camera, 1 lying in the instance's own basis
// Depth fog as a fade: added light must not turn into fog colour, it has
// to vanish into the distance like UE2 fogs its translucent sprites.
uniform vec2 fog_range = vec2(0.0);
varying vec4 tint;
void vertex() {
	float frame = INSTANCE_CUSTOM.x;
	// UE2 numbers a sheet's cells down each column first (fx_m_t0067:
	// a 2x4 sheet whose cells 2-3 are the two wisp cells of its left
	// column, not the bottom of the orb that spans the top four).
	vec2 cell = vec2(floor(frame / cells.y), mod(frame, cells.y));
	UV = (UV + cell) / cells;
	float c = cos(INSTANCE_CUSTOM.y);
	float s = sin(INSTANCE_CUSTOM.y);
	vec2 v = mat2(vec2(c, s), vec2(-s, c)) * VERTEX.xy;
	if (facing == 0) {
		float size = length(MODEL_MATRIX[0].xyz);
		vec3 world = MODEL_MATRIX[3].xyz
			+ (INV_VIEW_MATRIX[0].xyz * v.x + INV_VIEW_MATRIX[1].xyz * v.y) * size;
		POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(world, 1.0);
	} else {
		VERTEX = vec3(v, 0.0);
	}
	tint = COLOR;
	if (fog_range.y > fog_range.x) {
		vec4 view = VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0);
		tint.a *= 1.0 - clamp((-view.z - fog_range.x) / (fog_range.y - fog_range.x), 0.0, 1.0);
	}
}
void fragment() {
	vec4 t = texture(tex, UV);
	%s
}
"""
## [render_mode blend, fragment body] per DrawStyle.
const BLENDS := {
	0: ["blend_mix", "ALBEDO = t.rgb * tint.rgb; ALPHA = t.a * tint.a; ALPHA_SCISSOR_THRESHOLD = 0.5;"],
	1: ["blend_mix", "ALBEDO = t.rgb * tint.rgb; ALPHA = t.a * tint.a;"],
	2: ["blend_mul", "ALBEDO = mix(vec3(1.0), t.rgb * tint.rgb, tint.a);"],
	3: ["blend_add", "ALBEDO = t.rgb * tint.rgb * tint.a; ALPHA = 1.0;"],
	4: ["blend_mix", "ALBEDO = t.rgb * tint.rgb; ALPHA = t.a * tint.a;"],
	5: ["blend_sub", "ALBEDO = t.rgb * tint.rgb * tint.a; ALPHA = 1.0;"],
	6: ["blend_add", "ALBEDO = t.rgb * tint.rgb * tint.a * t.a; ALPHA = 1.0;"],
}

const BRIGHTEN_SCALE := 0.5
static var _shaders := {}
static var _quad: QuadMesh = null
## World-unit depth fog to fade by (begin, end); set before load_file.
var fog_range := Vector2.ZERO
## Emitter actor names to leave out (tests: --lobby-fx-skip=Emitter39,...).
var skip: PackedStringArray = PackedStringArray()

var _subs: Array = []    # one Dictionary per sprite emitter
var _cam: Camera3D = null
var active := true


## Build from the JSON; `dir` holds fx/<texture>.png. `near`/`radius`
## (world units) keep only emitters close to a point.
func load_file(path: String, near := Vector3.INF, radius := 0.0) -> int:
	if not FileAccess.file_exists(path):
		return 0
	var items = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not items is Array:
		return 0
	var dir := path.get_base_dir().path_join("fx")
	var textures := {}
	for it in items:
		var at_l2: Array = it["location"]
		var origin := Vector3(at_l2[0], at_l2[2], at_l2[1])
		if near != Vector3.INF and origin.distance_to(near) > radius:
			continue
		if str(it.get("name", "")) in skip:
			continue
		var rot: Array = it.get("rotation", [0, 0, 0])
		var basis := _ue_basis(rot)
		for e in it["emitters"]:
			if e.get("kind", "") != "sprite" or str(e.get("Texture", "")) == "":
				continue
			var file: String = e["Texture"]
			if not textures.has(file):
				textures[file] = _texture(dir.path_join(file))
			if textures[file] == null:
				continue
			_subs.append(_build(e, origin, basis, float(it.get("draw_scale", 1.0)), textures[file]))
	return _subs.size()


static func _texture(path: String) -> Texture2D:
	if ResourceLoader.exists(path):
		return load(path)
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


## UE2 rotator (65536 per turn; pitch about Y, yaw about Z, roll about X)
## as a basis in the world's swapped axes.
static func _ue_basis(rot: Array) -> Basis:
	var k := TAU / 65536.0
	var pitch := float(rot[0]) * k
	var yaw := float(rot[1]) * k
	var roll := float(rot[2]) * k
	# In L2 space (x, y, z-up): R = Yaw(z) * Pitch(y) * Roll(x).
	var b := Basis(Vector3(0, 0, 1), yaw) * Basis(Vector3(0, 1, 0), -pitch) * Basis(Vector3(1, 0, 0), roll)
	# Swap y and z on both sides to move it into world space.
	var sw := Basis(Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0))
	return sw * b * sw


static func _material(style: int, tex: Texture2D, u: int, v: int, flat: bool) -> ShaderMaterial:
	if not BLENDS.has(style):
		style = 3
	if not _shaders.has(style):
		var sh := Shader.new()
		sh.code = SHADER % [BLENDS[style][0], BLENDS[style][1]]
		_shaders[style] = sh
	var m := ShaderMaterial.new()
	m.shader = _shaders[style]
	m.set_shader_parameter("tex", tex)
	m.set_shader_parameter("cells", Vector2(maxi(u, 1), maxi(v, 1)))
	m.set_shader_parameter("facing", 1 if flat else 0)
	return m


## How many particles are alive at once: MaxParticles, or fewer when a
## spawn rate is set (ParticlesPerSecond, or InitialParticlesPerSecond with
## AutomaticInitialSpawning off) that cannot keep that many going.
## Map effects' particle budget by graphics quality (main.gd sets it): a
## phone cannot simulate 800-drop rain sheets at full count.
static var budget := 1.0


static func _alive(e: Dictionary) -> int:
	var n := clampi(int(clampf(float(e.get("MaxParticles", 10)) * budget, 1.0, 400.0)), 1, 400)
	var life: Array = e.get("Lifetime", [4.0, 4.0])
	var avg := (float(life[0]) + float(life[1])) * 0.5
	var rate := float(e.get("ParticlesPerSecond", 0.0))
	if rate <= 0.0 and not e.get("AutomaticInitialSpawning", true):
		rate = float(e.get("InitialParticlesPerSecond", 0.0))
	if rate > 0.0:
		n = mini(n, maxi(1, ceili(rate * avg)))
	return n


static func _rng(r) -> float:
	if r is Array and r.size() == 2:
		return randf_range(float(r[0]), float(r[1]))
	return 0.0


static func _r3(r, fallback := Vector3.ZERO) -> Vector3:
	if not r is Array or r.size() != 3:
		return fallback
	return Vector3(_rng(r[0]), _rng(r[1]), _rng(r[2]))


static func _v3(a, fallback := Vector3.ZERO) -> Vector3:
	if not a is Array or a.size() != 3:
		return fallback
	return Vector3(a[0], a[1], a[2])


## L2 (x, y, z-up) direction or offset -> world (x, z-up -> y).
static func _w(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, v.y)


func _build(e: Dictionary, origin: Vector3, basis: Basis, scale: float, tex: Texture2D) -> Dictionary:
	var n := _alive(e)
	var u := int(e.get("TextureUSubdivisions", 0))
	var v := int(e.get("TextureVSubdivisions", 0))
	var flat := int(e.get("UseDirectionAs", 0)) == 4
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(1, 1)   # StartSize is the sprite's full width
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _quad
	mm.instance_count = n
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _material(int(e.get("DrawStyle", 3)), tex, u, v, flat)
	mmi.material_override.set_shader_parameter("fog_range", fog_range)
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	var s := {"e": e, "mm": mm, "mmi": mmi, "n": n, "origin": origin, "basis": basis,
		"scale": scale, "cells": maxi(u, 1) * maxi(v, 1),
		"pos": PackedVector3Array(), "vel": PackedVector3Array(),
		"age": PackedFloat32Array(), "life": PackedFloat32Array(),
		"size": PackedFloat32Array(), "spin": PackedFloat32Array(),
		"spin_rate": PackedFloat32Array(), "frame": PackedFloat32Array(),
		"rev": PackedFloat32Array(), "tint": PackedColorArray(),
		"acc": basis * _w(_v3(e.get("Acceleration"))) * scale,
		"flat": flat, "buf": PackedFloat32Array()}
	s["normal"] = (basis * _w(_v3(e.get("ProjectionNormal"), Vector3(0, 0, 1)))).normalized()
	for arr in ["pos", "vel", "age", "life", "size", "spin", "spin_rate", "frame", "rev", "tint"]:
		s[arr].resize(n)
	s["buf"].resize(n * 20)
	# Warmed up: ages spread over one life, as if it had been running.
	for i in n:
		_spawn(s, i)
		s["age"][i] = randf() * s["life"][i]
		_advance(s, i, s["age"][i])
	# Bounds for culling: generous box around the emitter's reach.
	var reach := 200.0
	var lr = e.get("StartLocationRange")
	if lr is Array:
		for axis in lr:
			reach = maxf(reach, maxf(absf(axis[0]), absf(axis[1])))
	var pr = e.get("StartLocationPolarRange")
	if pr is Array:
		reach = maxf(reach, absf(pr[2][1]))
	var vr = e.get("StartVelocityRange")
	var life_max: float = (e.get("Lifetime", [4.0, 4.0]) as Array)[1]
	if vr is Array:
		for axis in vr:
			reach += maxf(absf(axis[0]), absf(axis[1])) * life_max
	reach += float((e.get("StartSizeRange", [[100, 100]]) as Array)[0][1]) * 3.0
	reach *= scale
	mm.custom_aabb = AABB(origin - Vector3.ONE * reach, Vector3.ONE * reach * 2.0)
	return s


func _spawn(s: Dictionary, i: int) -> void:
	var e: Dictionary = s["e"]
	var local := Vector3.ZERO
	match int(e.get("StartLocationShape", 0)):
		1:
			var r := _rng(e.get("SphereRadiusRange", [0, 0]))
			local = Vector3(randf_range(-1, 1), randf_range(-1, 1), randf_range(-1, 1)).normalized() * r
		2:
			var pr = e.get("StartLocationPolarRange", [[0, 0], [0, 0], [0, 0]])
			var theta := deg_to_rad(_rng(pr[0]))
			var phi := deg_to_rad(_rng(pr[1]))
			var rad := _rng(pr[2])
			local = Vector3(cos(theta) * sin(phi), sin(theta) * sin(phi), cos(phi)) * rad
		_:
			local = _r3(e.get("StartLocationRange"))
	local += _v3(e.get("StartLocationOffset"))
	var basis: Basis = s["basis"]
	var sc: float = s["scale"]
	s["pos"][i] = s["origin"] + basis * _w(local) * sc
	s["vel"][i] = basis * _w(_r3(e.get("StartVelocityRange"))) * sc
	s["age"][i] = 0.0
	s["life"][i] = maxf(_rng(e.get("Lifetime", [4.0, 4.0])), 0.05)
	var sz = e.get("StartSizeRange", [[100, 100], [100, 100], [100, 100]])
	s["size"][i] = maxf(_rng(sz[0]), 0.1) * sc
	s["spin"][i] = 0.0
	s["spin_rate"][i] = 0.0
	if e.get("SpinParticles", false):
		s["spin"][i] = _rng(e.get("StartSpinRange", [[0, 0]])[0]) * TAU
		s["spin_rate"][i] = _rng(e.get("SpinsPerSecondRange", [[0, 0]])[0]) * TAU \
			* (1.0 if randf() < 0.5 or float((e.get("SpinCCWorCW", [1, 1, 1]) as Array)[0]) >= 1.0 else -1.0)
	s["rev"][i] = 0.0
	if e.get("UseRevolution", false):
		s["rev"][i] = _rng(e.get("RevolutionsPerSecondRange", [[0, 0], [0, 0], [0, 0]])[2]) * TAU
	var cm = e.get("ColorMultiplierRange")
	var c := Color(1, 1, 1, 1)
	if cm is Array:
		c = Color(_rng(cm[0]), _rng(cm[1]), _rng(cm[2]), 1.0)
	s["tint"][i] = c
	var cells: int = s["cells"]
	var start := int(e.get("SubdivisionStart", 0))
	var end := int(e.get("SubdivisionEnd", 0))
	if end <= 0:
		end = cells
	if e.get("UseRandomSubdivision", false):
		s["frame"][i] = float(randi_range(start, maxi(start, end - 1)))
	else:
		s["frame"][i] = float(start)


func _advance(s: Dictionary, i: int, dt: float) -> void:
	var vel: Vector3 = s["vel"][i] + s["acc"] * dt
	s["vel"][i] = vel
	var p: Vector3 = s["pos"][i] + vel * dt
	var rev: float = s["rev"][i]
	if rev != 0.0:
		var o: Vector3 = s["origin"]
		p = o + (p - o).rotated(Vector3.UP, rev * dt)
	s["pos"][i] = p
	s["spin"][i] += s["spin_rate"][i] * dt


static func _curve_at(curve: Array, t: float):
	if curve.is_empty():
		return null
	if t <= float(curve[0][0]):
		return curve[0][1]
	for k in range(1, curve.size()):
		if t <= float(curve[k][0]):
			var a: Array = curve[k - 1]
			var b: Array = curve[k]
			var f := (t - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.0001)
			if a[1] is Array:
				return [lerpf(a[1][0], b[1][0], f), lerpf(a[1][1], b[1][1], f),
					lerpf(a[1][2], b[1][2], f), lerpf(a[1][3], b[1][3], f)]
			return lerpf(a[1], b[1], f)
	return curve[-1][1]


const MAX_NEAR := 160

## Only emitters within `radius` of `at` (world) are drawn and simulated:
## a tile's fires, torches and smoke cost CPU per particle per frame.
func cull(at: Vector3, radius: float) -> void:
	var r2 := radius * radius
	var near: Array = []
	for s in _subs:
		var d := (s["origin"] as Vector3).distance_squared_to(at)
		(s["mmi"] as MultiMeshInstance3D).visible = d < r2
		if d < r2:
			near.append([d, s["mmi"]])
	# Never more than MAX_NEAR at once, the nearest: the Hellfire dungeon has
	# 800 in reach (10 fps on a PC); no H5 town has more than 120.
	if near.size() > MAX_NEAR:
		near.sort_custom(func(a, b) -> bool: return a[0] < b[0])
		for i in range(MAX_NEAR, near.size()):
			(near[i][1] as MultiMeshInstance3D).visible = false


func _process(delta: float) -> void:
	if not active or _subs.is_empty():
		return
	delta = minf(delta, 0.1)
	for s in _subs:
		if not (s["mmi"] as MultiMeshInstance3D).visible:
			continue
		_tick(s, delta)


func _tick(s: Dictionary, delta: float) -> void:
	var e: Dictionary = s["e"]
	var n: int = s["n"]
	var buf: PackedFloat32Array = s["buf"]
	var opacity := float(e.get("Opacity", 1.0))
	if int(e.get("DrawStyle", 3)) == 6:
		# Brighten sprites (the lobby's big drifting cloud puffs) stack far
		# brighter here than on the desktop; half matches its haze.
		opacity *= BRIGHTEN_SCALE
	var fade_in: float = float(e.get("FadeInEndTime", 0.0)) if e.get("FadeIn", false) else 0.0
	var fade_out: float = float(e.get("FadeOutStartTime", 0.0)) if e.get("FadeOut", false) else -1.0
	var color_curve: Array = e.get("ColorScale", []) if e.get("UseColorScale", false) else []
	var size_curve: Array = e.get("SizeScale", []) if e.get("UseSizeScale", false) else []
	# A curve that does not start at 0 starts from the particle's own size.
	if not size_curve.is_empty() and float(size_curve[0][0]) > 0.0:
		size_curve = [[0.0, 1.0]] + size_curve
	var cells: int = s["cells"]
	var start := int(e.get("SubdivisionStart", 0))
	var end := int(e.get("SubdivisionEnd", 0))
	if end <= 0:
		end = cells
	var animate: bool = not e.get("UseRandomSubdivision", false) and end - start > 1
	var flat: bool = s["flat"]
	var normal: Vector3 = s["normal"]
	var flat_basis := Basis.IDENTITY
	if flat:
		var x := normal.cross(Vector3.UP)
		if x.length() < 0.01:
			x = Vector3.RIGHT
		x = x.normalized()
		flat_basis = Basis(x, normal.cross(x).normalized(), normal)
	for i in n:
		var age: float = s["age"][i] + delta
		var life: float = s["life"][i]
		if age >= life:
			_spawn(s, i)
			age = fmod(age - life, s["life"][i])
		s["age"][i] = age
		_advance(s, i, delta)
		var t := age / life
		var size: float = s["size"][i]
		if not size_curve.is_empty():
			size *= float(_curve_at(size_curve, t))
		var c: Color = s["tint"][i]
		if not color_curve.is_empty():
			var cc: Array = _curve_at(color_curve, t)
			c = Color(c.r * cc[0], c.g * cc[1], c.b * cc[2], cc[3])
		var a := opacity * c.a
		if fade_in > 0.0 and age < fade_in:
			a *= age / fade_in
		if fade_out >= 0.0 and age > fade_out and life > fade_out:
			a *= clampf(1.0 - (age - fade_out) / (life - fade_out), 0.0, 1.0)
		var frame: float = s["frame"][i]
		if animate:
			frame = float(start + mini(int(t * (end - start)), end - start - 1))
		var p: Vector3 = s["pos"][i]
		var b := flat_basis.scaled(Vector3(size, size, size)) if flat else Basis.from_scale(Vector3(size, size, size))
		var o := i * 20
		buf[o] = b.x.x; buf[o + 1] = b.y.x; buf[o + 2] = b.z.x; buf[o + 3] = p.x
		buf[o + 4] = b.x.y; buf[o + 5] = b.y.y; buf[o + 6] = b.z.y; buf[o + 7] = p.y
		buf[o + 8] = b.x.z; buf[o + 9] = b.y.z; buf[o + 10] = b.z.z; buf[o + 11] = p.z
		buf[o + 12] = c.r; buf[o + 13] = c.g; buf[o + 14] = c.b; buf[o + 15] = a
		buf[o + 16] = frame; buf[o + 17] = s["spin"][i]; buf[o + 18] = 0.0; buf[o + 19] = 0.0
	s["buf"] = buf
	(s["mm"] as MultiMesh).buffer = buf
