extends Node3D
##
## One LineageEffect.<fx> played once - the desktop's skill, level-up and
## class-change effects - from converter/effect_export.py's
## res://tiles/fx/effects/<fx>.json (textures tex/, meshes mesh/, all raw
## files so a content pack carries them without an import step).
##
## Sprite and mesh sub-emitters simulated the UE2 way on the CPU, each
## drawn as one MultiMesh: nothing spawns before its InitialDelay; without
## AutomaticInitialSpawning a burst at InitialParticlesPerSecond up to
## MaxParticles, then ParticlesPerSecond; RespawnDeadParticles off = each
## slot lives once (nearly every effect). Particles of a Relative
## coordinate system ride the effect (which follows its character);
## Independent ones stay where they were born. Colour / size curves in
## relative time with their repeat counts, fades, velocity loss, start
## shapes, spin (meshes on three axes: yaw X, pitch Y, roll Z), sprites
## sized width x height and turned along their velocity (UseDirectionAs
## Up), the whole effect spinning (bRotEmitter). Positions are L2 units in
## the effect's frame (x forward, z up), swapped into the world's axes.
## The node frees itself when every sub-emitter is done (looping ones stop
## at max_time). Vertex-mesh emitters (VertMeshEmitter: Hydro Blast's
## water ring) are mesh particles whose mesh steps through its animation
## frames at the mesh's own rate. Beams and trails (beam_export.py) are
## bands turned to the eye, their points worked out here each frame.
##
##   Effect.play(parent, "e_u004_a", feet, basis, follow_node)

const Emitters := preload("res://fx/emitters.gd")
const DIR := "res://tiles/fx/"

const SPRITE_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled, %s;
uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 cells = vec2(1.0);
uniform int facing = 0;   // 0 faces the camera, 1 lies in the instance's basis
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
	vec2 q = VERTEX.xy * INSTANCE_CUSTOM.zw;
	vec2 v = mat2(vec2(c, s), vec2(-s, c)) * q;
	if (facing == 0) {
		vec3 world = MODEL_MATRIX[3].xyz + INV_VIEW_MATRIX[0].xyz * v.x + INV_VIEW_MATRIX[1].xyz * v.y;
		POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(world, 1.0);
	} else {
		VERTEX = vec3(v, 0.0);
	}
	tint = COLOR;
}
void fragment() {
	vec4 t = texture(tex, UV);
	%s
}
"""

const MESH_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled, %s;
uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_enable;
varying vec4 tint;
void vertex() {
	tint = COLOR;
}
void fragment() {
	vec4 t = texture(tex, UV);
	%s
}
"""

## A UseMeshBlendMode mesh whose own material is a Shader drawn Normal
## (effect_export.mesh_look): opaque, its diffuse alpha only masking the
## gold cube-map shine (the quest guide's disk and arrow).
const SOLID_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, fog_disabled;
uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float spec = 0.0;
varying vec3 wpos;
void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	vec4 t = texture(tex, UV);
	float mask = spec > 1.5 ? t.a : 1.0;
	float on = min(spec, 1.0);
	float glint = 0.55 + 0.45 * sin(TIME * 2.0 + (wpos.x + wpos.z) * 0.08);
	vec3 gold = vec3(1.0, 0.78, 0.36) * glint * mask * on;
	ALBEDO = t.rgb * mix(vec3(1.0), vec3(1.0, 0.86, 0.55), on * 0.6) * 0.85 + gold * 0.45;
}
"""

static var _defs := {}
static var _textures := {}
static var _mesh_data := {}
static var _meshes := {}
## Vertex-mesh animation: mesh key -> {"meshes": [ArrayMesh per frame], "fps"}.
static var _vframes := {}
static var _shaders := {}
static var _solid: Shader = null
static var _quad: QuadMesh = null

## The character the effect rides (AttachOn Trail / a bone), or null.
var follow: Node3D = null
var follow_offset := Vector3.ZERO    # in the follow node's frame
var bone_skel: Skeleton3D = null
var bone := -1
## Found again when the body under `follow` was built anew ("" = by `bone` alone).
var bone_name := ""
## Gone with the character it rides (worn effects: hero, Nevit, event looks).
var dies_with := false
var fx_scale := 1.0
var size_mul := 1.0              # particles only (abnormal-state effects: readable on a phone)
var sprite_mul := 1.0            # sprites only, not mesh parts (mesh-less NPCs: fx_npcs.gd)
var glow_mul := 1.0              # additive sprites' brightness (mesh-less NPCs: fx_npcs.gd)
var projectile := false           # flying (skill_fx._fly): its trail spreads along the way
var carried := false              # riding a bone: all particles follow it
var _went := Vector3.ZERO         # a projectile: its step since the last frame
var _last_at := Vector3.INF
var orient_node: Node3D = null     # a weapon socket the effect takes its frame from
var orient_fix := Basis.IDENTITY   # socket frame -> effect frame (x along the blade)
var max_time := 12.0
## Kept up for as long as it lives (team circles, abnormal effects): an
## emitter whose particles came in one initial burst refills its dead ones
## (RespawnDeadParticles), as the desktop keeps them for minutes.
var looping := false
## Worn for good (the quest guide): its respawning parts (RespawnDeadParticles,
## no ParticlesPerSecond) come back when they die, its one-shot spawn-in
## burst plays once (looping would replay the burst too).
var sustain := false
## Riding a character but turned this way instead of its facing (the quest
## guide e_u088_a points at the target); INF = the character's facing.
var yaw_override := INF
## Added to the character's facing when riding it (skill_fx: PI / 2, so the
## effect's own forward - Unreal's +X - is the character's forward).
var follow_yaw_offset := 0.0
var _base := Basis.IDENTITY
var _rot := Vector3.ZERO             # accumulated bRotEmitter (UE units)
var _rot_rate := Vector3.ZERO
var _subs: Array = []
var _time := 0.0


## The parsed effects/<name>.json, {} when it is not there (not
## downloaded, or never exported).
static func definition(name: String) -> Dictionary:
	if _defs.has(name):
		return _defs[name]
	var path := DIR + "effects/" + name + ".json"
	if not FileAccess.file_exists(path):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary:
		return {}
	_defs[name] = d
	return d


## Start `name` at `at` (world) facing `basis`; with `follow_node` it
## rides that node (keeping today's offset from it).
static func play(parent: Node, name: String, at: Vector3, basis: Basis,
		follow_node: Node3D = null, scale := 1.0, projectile := false, carried := false) -> Node3D:
	var d := definition(name)
	if d.is_empty():
		return null
	var fx = new()
	fx.name = "fx_" + name
	fx.fx_scale = scale
	fx.projectile = projectile
	fx.carried = carried
	fx.follow = follow_node
	parent.add_child(fx)
	fx.global_transform = Transform3D(basis, at)
	fx._base = basis
	if follow_node != null:
		fx.follow_offset = follow_node.global_transform.basis.inverse() * (at - follow_node.global_position)
	fx._setup(d)
	return fx


## The bone `bone_name` of the body it rides (spelled "Bip01 Spine2" or
## "bip01_spine2" by race).
func _find_bone() -> void:
	bone_skel = null
	bone = -1
	if follow == null:
		return
	var want := bone_name.to_lower().replace(" ", "").replace("_", "")
	for n in follow.find_children("*", "Skeleton3D", true, false):
		var sk := n as Skeleton3D
		for b in sk.get_bone_count():
			if sk.get_bone_name(b).to_lower().replace(" ", "").replace("_", "") == want:
				bone_skel = sk
				bone = b
				return


func _setup(d: Dictionary) -> void:
	var r = d.get("rot_per_second")
	if r is Array and r.size() == 3:
		_rot_rate = Vector3(float(r[0]), float(r[1]), float(r[2]))
	var at_list := {}                # place in the file -> sub-emitter (a trail's leader)
	var place := -1
	for e in d.get("emitters", []):
		place += 1
		var kind := str(e.get("kind", ""))
		if kind == "beam" or kind == "trail":
			var bt := _texture(str(e.get("Texture", ""))) if str(e.get("Texture", "")) != "" else null
			if bt != null:
				_subs.append(_make_band(e, bt, at_list.get(int(e.get("attach", -1)), {})))
			continue
		var before := _subs.size()
		if kind == "sprite" and str(e.get("Texture", "")) != "":
			var t := _texture(str(e["Texture"]))
			if t != null:
				_subs.append(_make(e, t, null))
		# white_Protect01: a ball whose own material is none (the hero's aura,
		# Nevit): untextured it would be a solid disc.
		elif (kind == "mesh" or kind == "vertmesh") and str(e.get("Mesh", "")) != "" and str(e["Mesh"]) != "white_Protect01":
			var own := bool(e.get("UseMeshBlendMode", kind == "vertmesh"))
			var m := _mesh(str(e["Mesh"]), int(e.get("DrawStyle", 3)), own)
			if m != null:
				var sub := _make(e, null, m)
				var key := "%s@%d%s" % [str(e["Mesh"]), int(e.get("DrawStyle", 3)), "o" if own else ""]
				if _vframes.has(key):
					sub["vframes"] = _vframes[key]
					sub["vf"] = -1
				_subs.append(sub)
		if _subs.size() > before:
			at_list[place] = _subs[-1]


static func _texture(file: String) -> Texture2D:
	if _textures.has(file):
		return _textures[file]
	var path := DIR + "tex/" + file
	var t: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			img.generate_mipmaps()
			t = ImageTexture.create_from_image(img)
	_textures[file] = t
	return t


static func _shader(kind: String, style: int) -> Shader:
	if not Emitters.BLENDS.has(style):
		style = 3
	var key := "%s%d" % [kind, style]
	if not _shaders.has(key):
		var sh := Shader.new()
		sh.code = (SPRITE_SHADER if kind == "sprite" else MESH_SHADER) % [
			Emitters.BLENDS[style][0], Emitters.BLENDS[style][1]]
		_shaders[key] = sh
	return _shaders[key]


## An effect mesh (Unreal axes, swapped into the world's) with a material
## per section in the emitter's blend.
static func _mesh(name: String, style: int, own := false) -> ArrayMesh:
	var key := "%s@%d%s" % [name, style, "o" if own else ""]
	if _meshes.has(key):
		return _meshes[key]
	var path := DIR + "mesh/" + name + ".json"
	var mesh: ArrayMesh = null
	if FileAccess.file_exists(path):
		var data = JSON.parse_string(FileAccess.get_file_as_string(path))
		if data is Dictionary:
			var verts := PackedVector3Array()
			for p in data["points"]:
				verts.append(Vector3(p[0], p[2], p[1]))
			var uvs := PackedVector2Array()
			for uv in data["uvs"]:
				uvs.append(Vector2(uv[0], uv[1]))
			if uvs.size() != verts.size():
				uvs.resize(verts.size())
			var all: Array = data["indices"]
			mesh = ArrayMesh.new()
			for sec in data["sections"]:
				var first := int(sec[0])
				var count := int(sec[1])
				if count <= 0 or first + count > all.size():
					continue
				var idx := PackedInt32Array()
				for k in range(first, first + count):
					idx.append(int(all[k]))
				var arrays := []
				arrays.resize(Mesh.ARRAY_MAX)
				arrays[Mesh.ARRAY_VERTEX] = verts
				arrays[Mesh.ARRAY_TEX_UV] = uvs
				arrays[Mesh.ARRAY_INDEX] = idx
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
				var m := ShaderMaterial.new()
				var look: Variant = sec[3] if sec.size() > 3 else null
				if own and look is Dictionary and int(look.get("solid", 0)) == 1:
					if _solid == null:
						_solid = Shader.new()
						_solid.code = SOLID_SHADER
					m.shader = _solid
					m.set_shader_parameter("spec", float(look.get("spec", 0)))
					mesh.set_meta("solid", true)
				elif own and look is Dictionary and int(look.get("blend", 0)) == 1:
					# Its own Shader, alpha-blended by an Opacity map,
					# whatever the emitter's draw style.
					m.shader = _shader("mesh", 1)
				else:
					m.shader = _shader("mesh", style)
				var t := _texture(str(sec[2])) if str(sec[2]) != "" else null
				if t != null:
					m.set_shader_parameter("tex", t)
				mesh.surface_set_material(mesh.get_surface_count() - 1, m)
			if mesh.get_surface_count() == 0:
				mesh = null
			elif data.has("frames"):
				# A vertex mesh: the same triangles, UVs and materials with
				# each frame's points.
				var list := []
				for fr in data["frames"]:
					var pts: Array = fr
					var fv := PackedVector3Array()
					fv.resize(pts.size() / 3)
					for k in fv.size():
						fv[k] = Vector3(float(pts[k * 3]), float(pts[k * 3 + 2]), float(pts[k * 3 + 1]))
					var fm := ArrayMesh.new()
					for si in mesh.get_surface_count():
						var arr := mesh.surface_get_arrays(si)
						arr[Mesh.ARRAY_VERTEX] = fv
						fm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
						fm.surface_set_material(si, mesh.surface_get_material(si))
					list.append(fm)
				if not list.is_empty():
					_vframes[key] = {"meshes": list, "fps": maxf(float(data.get("fps", 30.0)), 1.0)}
	_meshes[key] = mesh
	return mesh


static func _rng(r) -> float:
	if r is Array and r.size() == 2:
		return randf_range(float(r[0]), float(r[1]))
	return 0.0


static func _r3(r) -> Vector3:
	if not r is Array or r.size() != 3:
		return Vector3.ZERO
	return Vector3(_rng(r[0]), _rng(r[1]), _rng(r[2]))


static func _v3(a, fallback := Vector3.ZERO) -> Vector3:
	if not a is Array or a.size() != 3:
		return fallback
	return Vector3(float(a[0]), float(a[1]), float(a[2]))


## L2 (x, y, z-up) -> world (x, z-up -> y).
static func _w(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, v.y)


func _make(e: Dictionary, tex: Texture2D, mesh: ArrayMesh) -> Dictionary:
	var n := clampi(int(e.get("MaxParticles", 10)), 1, 300)
	# 1 (relative: rides the effect) is ParticleEmitter's default in this client; 0 independent, 4 spray.
	var local := int(e.get("CoordinateSystem", 1)) in [1, 3, 5]
	# Riding a hand bone (a soulshot's glow on the weapon): every particle
	# moves with it, or the glow stays where the weapon was.
	if carried:
		local = true
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	var style := int(e.get("DrawStyle", 3))
	if mesh != null:
		mm.mesh = mesh
	else:
		if _quad == null:
			_quad = QuadMesh.new()
			_quad.size = Vector2(1, 1)
		mm.mesh = _quad
	mm.instance_count = n
	# Nothing drawn until the first tick fills the buffer: unset instances
	# are identity transforms - every mesh at full size (a 650-unit
	# spirit_fire00) at the effect's origin for one frame, the white
	# flash of a spell's first frame.
	mm.visible_instance_count = 0
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var flat := int(e.get("UseDirectionAs", 0)) == 4
	if mesh == null:
		var m := ShaderMaterial.new()
		m.shader = _shader("sprite", style)
		m.set_shader_parameter("tex", tex)
		var u := maxi(int(e.get("TextureUSubdivisions", 0)), 1)
		var v := maxi(int(e.get("TextureVSubdivisions", 0)), 1)
		m.set_shader_parameter("cells", Vector2(u, v))
		m.set_shader_parameter("facing", 1 if flat else 0)
		mmi.material_override = m
	add_child(mmi)
	if not local:
		mmi.top_level = true
		mmi.global_transform = Transform3D.IDENTITY
	mm.custom_aabb = AABB(Vector3.ONE * -3000.0, Vector3.ONE * 6000.0) if local else \
		AABB(global_position - Vector3.ONE * 3000.0, Vector3.ONE * 6000.0)
	var loss := Vector3.ZERO
	var lr = e.get("VelocityLossRange")
	if lr is Array and lr.size() == 3:
		loss = _w(Vector3((lr[0][0] + lr[0][1]) * 0.5, (lr[1][0] + lr[1][1]) * 0.5,
			(lr[2][0] + lr[2][1]) * 0.5))
	var s := {"e": e, "mesh": mesh != null, "solid": mesh != null and mesh.has_meta("solid"), "mm": mm, "n": n, "local": local, "flat": flat,
		"delay": maxf(_rng(e.get("InitialDelay", [0, 0])), 0.0), "t": 0.0, "spawned": 0,
		"acc": 0.0, "done": false, "loss": loss,
		"cells": maxi(int(e.get("TextureUSubdivisions", 0)), 1) * maxi(int(e.get("TextureVSubdivisions", 0)), 1),
		"pos": PackedVector3Array(), "vel": PackedVector3Array(), "age": PackedFloat32Array(),
		"life": PackedFloat32Array(), "alive": PackedByteArray(), "size": PackedVector3Array(),
		"spin": PackedVector3Array(), "spin_rate": PackedVector3Array(), "tint": PackedColorArray(),
		"frame": PackedFloat32Array(), "rev": PackedFloat32Array(), "buf": PackedFloat32Array()}
	for k in ["pos", "vel", "age", "life", "alive", "size", "spin", "spin_rate", "tint", "frame", "rev"]:
		s[k].resize(n)
	s["buf"].resize(n * 20)
	return s


## A particle's start in the effect's frame (L2 axes), as UE2 places it.
func _start_local(e: Dictionary) -> Vector3:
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
	return local + _v3(e.get("StartLocationOffset"))


func _spawn(s: Dictionary, i: int) -> void:
	var e: Dictionary = s["e"]
	var start := _start_local(e)
	var vel := _r3(e.get("StartVelocityRange"))
	match int(e.get("GetVelocityDirectionFrom", 0)):
		1:
			vel = start.normalized() * vel
		2:
			vel = -start.normalized() * vel
	var p := _w(start) * fx_scale
	var v := _w(vel) * fx_scale
	if not s["local"]:
		p = global_transform * p
		v = global_transform.basis * v
	s["pos"][i] = p
	s["vel"][i] = v
	s["age"][i] = 0.0
	s["life"][i] = maxf(_rng(e.get("Lifetime", [4.0, 4.0])), 0.05)
	s["alive"][i] = 1
	var sz = e.get("StartSizeRange", [[100, 100], [100, 100], [100, 100]])
	var x := _rng(sz[0])
	var size := Vector3(x, x, x) if e.get("UniformSize", false) else Vector3(x, _rng(sz[1]), _rng(sz[2]))
	s["size"][i] = size * fx_scale * size_mul * (1.0 if s["mesh"] else sprite_mul)
	var spin := Vector3.ZERO
	var rate := Vector3.ZERO
	if e.get("SpinParticles", false):
		spin = _r3(e.get("StartSpinRange", [[0, 0], [0, 0], [0, 0]]))
		rate = _r3(e.get("SpinsPerSecondRange", [[0, 0], [0, 0], [0, 0]]))
		var cw := _v3(e.get("SpinCCWorCW"), Vector3(0.5, 0.5, 0.5))
		for a in 3:
			if randf() >= cw[a]:
				rate[a] = -rate[a]
	s["spin"][i] = spin
	s["spin_rate"][i] = rate
	s["rev"][i] = _rng(e.get("RevolutionsPerSecondRange", [[0, 0], [0, 0], [0, 0]])[2]) * TAU \
		if e.get("UseRevolution", false) else 0.0
	var cm = e.get("ColorMultiplierRange")
	# The mesh's own material ignores the particle colour (UE2: no
	# UseParticleColor) - the quest guide's 0.2 would draw it black.
	s["tint"][i] = Color(_rng(cm[0]), _rng(cm[1]), _rng(cm[2]), 1.0) if cm is Array and not s["solid"] \
		else Color(1, 1, 1, 1)
	var cells: int = s["cells"]
	var first := int(e.get("SubdivisionStart", 0))
	var last := int(e.get("SubdivisionEnd", 0))
	if last <= 0:
		last = cells
	# A cell past the texture's (a_u004_a: start 1 on an undivided
	# texture) is the whole texture, as on the desktop.
	s["frame"][i] = clampf(float(randi_range(first, maxi(first, last - 1))) \
		if e.get("UseRandomSubdivision", false) else float(first), 0.0, float(cells - 1))
	s["spawned"] = int(s["spawned"]) + 1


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


static func _rep(t: float, repeats: float) -> float:
	return fmod(t * (repeats + 1.0), 1.0) if repeats > 0.0 else t


func _process(delta: float) -> void:
	delta = minf(delta, 0.1)
	_time += delta
	# Ride the character: its position, its facing.
	if follow != null:
		if not is_instance_valid(follow):
			follow = null
			if dies_with:
				queue_free()
				return
		else:
			var at := follow.global_transform * follow_offset
			if bone_name != "" and not is_instance_valid(bone_skel):
				_find_bone()
			if bone_skel != null and bone >= 0 and is_instance_valid(bone_skel):
				at = (bone_skel.global_transform * bone_skel.get_bone_global_pose(bone)).origin
			_base = Basis(Vector3.UP, (follow.global_rotation.y + follow_yaw_offset) if yaw_override == INF else yaw_override)
			# Riding a weapon: its grip, and the effect's forward (x) along
			# the blade towards the tip (orient_fix, main._fx_on_hand).
			if orient_node != null and is_instance_valid(orient_node):
				at = orient_node.global_position
				_base = orient_node.global_transform.basis.orthonormalized() * orient_fix
			# Its world-space particles move with the character too (the
			# level-up column, a buff's sparkles): born in the world they
			# were left behind, a trail along the way it walked. They keep
			# their own facing - only carried by the step, not turned.
			var step := at - global_position
			if step != Vector3.ZERO and step.length_squared() < 250000.0:
				for s in _subs:
					if s.has("band"):
						if not s["local"]:
							_carry_band(s, step)
					elif not s["local"]:
						var pos = s["pos"]
						for i in int(s["n"]):
							pos[i] = pos[i] + step
						s["pos"] = pos
			global_position = at
	# a projectile is moved by skill_fx: how far since the last frame
	if projectile:
		_went = global_position - _last_at if _last_at != Vector3.INF else Vector3.ZERO
		_last_at = global_position
	if _rot_rate != Vector3.ZERO:
		_rot += _rot_rate * delta
	global_transform.basis = _base * Emitters._ue_basis([_rot.x, _rot.y, _rot.z]) \
		if _rot_rate != Vector3.ZERO else _base
	var all_done := true
	var cam := get_viewport().get_camera_3d()
	for s in _subs:
		if not s["done"]:
			if s.has("band"):
				_tick_band(s, delta, cam)
			else:
				_tick(s, delta, cam)
			if not s["done"]:
				all_done = false
	if all_done or _time > max_time:
		queue_free()


func _tick(s: Dictionary, delta: float, cam: Camera3D) -> void:
	var e: Dictionary = s["e"]
	var n: int = s["n"]
	s["t"] = float(s["t"]) + delta
	if float(s["t"]) < float(s["delay"]):
		(s["mm"] as MultiMesh).visible_instance_count = 0
		return
	(s["mm"] as MultiMesh).visible_instance_count = -1
	# A vertex mesh: its animation frame, looping at the mesh's rate.
	if s.has("vframes"):
		var vl: Array = s["vframes"]["meshes"]
		var vi := int((float(s["t"]) - float(s["delay"])) * float(s["vframes"]["fps"])) % vl.size()
		if vi != int(s["vf"]):
			s["vf"] = vi
			(s["mm"] as MultiMesh).mesh = vl[vi]
	# Spawning.
	var respawn: bool = e.get("RespawnDeadParticles", true)
	var auto: bool = e.get("AutomaticInitialSpawning", true)
	var life_r: Array = e.get("Lifetime", [4.0, 4.0])
	var rate := 0.0
	if auto:
		rate = n / maxf((float(life_r[0]) + float(life_r[1])) * 0.5, 0.05)
	else:
		rate = float(e.get("InitialParticlesPerSecond", 0.0)) if int(s["spawned"]) < n \
			else float(e.get("ParticlesPerSecond", 0.0))
	var want := 0
	if not respawn and int(s["spawned"]) >= n:
		rate = 0.0
	if rate > 0.0:
		s["acc"] = float(s["acc"]) + rate * delta
		want = int(s["acc"])
		s["acc"] = float(s["acc"]) - want
	elif not auto and int(s["spawned"]) == 0 and float(e.get("ParticlesPerSecond", 0.0)) <= 0.0:
		want = n
	elif (looping or sustain) and respawn and not auto and float(e.get("ParticlesPerSecond", 0.0)) <= 0.0:
		want = n
	if want > 0:
		var many := maxi(want, 1)
		for i in n:
			if want <= 0:
				break
			if s["alive"][i] == 0 and (respawn or int(s["spawned"]) < n):
				_spawn(s, i)
				# what a flying thing leaves in the world lies along its way, not all in one
				# place (the engine: + velocity * SpawnTime)
				if projectile and not s["local"] and _went != Vector3.ZERO:
					s["pos"][i] = s["pos"][i] - _went * ((want - randf()) / many)
				want -= 1
	# Motion and looks.
	var opacity := float(e.get("Opacity", 1.0))
	var fade_in: float = float(e.get("FadeInEndTime", 0.0)) if e.get("FadeIn", false) else 0.0
	var fade_out: float = float(e.get("FadeOutStartTime", 0.0)) if e.get("FadeOut", false) else -1.0
	var color_curve: Array = e.get("ColorScale", []) if e.get("UseColorScale", false) else []
	var size_curve: Array = e.get("SizeScale", []) if e.get("UseSizeScale", false) else []
	# A curve that does not start at 0 starts from the particle's own size.
	if not size_curve.is_empty() and float(size_curve[0][0]) > 0.0:
		size_curve = [[0.0, 1.0]] + size_curve
	var crep := float(e.get("ColorScaleRepeats", 0.0))
	var srep := float(e.get("SizeScaleRepeats", 0.0))
	var acc := _w(_v3(e.get("Acceleration"))) * fx_scale
	if not s["local"]:
		acc = global_transform.basis * acc
	var loss: Vector3 = s["loss"]
	var cells: int = s["cells"]
	var first := int(e.get("SubdivisionStart", 0))
	var last := int(e.get("SubdivisionEnd", 0))
	if last <= 0:
		last = cells
	var animate: bool = not e.get("UseRandomSubdivision", false) and last - first > 1
	var dir_as := int(e.get("UseDirectionAs", 0))
	var flat: bool = s["flat"]
	var flat_basis := Basis.IDENTITY
	if flat:
		var normal := _w(_v3(e.get("ProjectionNormal"), Vector3(0, 0, 1))).normalized()
		var x := normal.cross(Vector3.UP)
		x = Vector3.RIGHT if x.length() < 0.01 else x.normalized()
		flat_basis = Basis(x, normal.cross(x).normalized(), normal)
	var cam_inv := cam.global_transform.basis.inverse() if cam != null else Basis.IDENTITY
	var to_world := global_transform.basis if s["local"] else Basis.IDENTITY
	var buf: PackedFloat32Array = s["buf"]
	var any_alive := false
	for i in n:
		var o := i * 20
		if s["alive"][i] == 0:
			for k in 12:
				buf[o + k] = 0.0
			continue
		var age: float = s["age"][i] + delta
		var life: float = s["life"][i]
		if age >= life:
			s["alive"][i] = 0
			for k in 12:
				buf[o + k] = 0.0
			continue
		any_alive = true
		s["age"][i] = age
		var vel: Vector3 = s["vel"][i] + acc * delta
		vel -= vel * loss * delta
		s["vel"][i] = vel
		var p: Vector3 = s["pos"][i] + vel * delta
		var rev: float = s["rev"][i]
		if rev != 0.0:
			var c0 := Vector3.ZERO if s["local"] else global_position
			p = c0 + (p - c0).rotated(Vector3.UP, rev * delta)
		s["pos"][i] = p
		s["spin"][i] = s["spin"][i] + s["spin_rate"][i] * delta
		var t := age / life
		var grow := 1.0
		if not size_curve.is_empty():
			grow = float(_curve_at(size_curve, _rep(t, srep)))
		var c: Color = s["tint"][i]
		if not color_curve.is_empty():
			var cc: Array = _curve_at(color_curve, _rep(t, crep))
			c = Color(c.r * cc[0], c.g * cc[1], c.b * cc[2], cc[3])
		var a := opacity * c.a
		if glow_mul != 1.0 and not s["mesh"] and int(e.get("DrawStyle", 3)) in [3, 6]:
			a *= glow_mul
		if fade_in > 0.0 and age < fade_in:
			a *= age / fade_in
		if fade_out >= 0.0 and age > fade_out and life > fade_out:
			a *= clampf(1.0 - (age - fade_out) / (life - fade_out), 0.0, 1.0)
		var size: Vector3 = s["size"][i] * grow
		var spin: Vector3 = s["spin"][i]
		var b := Basis.IDENTITY
		var cz := 0.0
		var cw := 0.0
		var custom_spin := 0.0
		if s["mesh"]:
			# Mesh particles: spin as a rotator in turns - X yaw (about the
			# vertical: the level-up column spins upright), Y pitch, Z roll
			# (the class change's MeshFlow is pitched by a fixed Y 0.25) -
			# sized per axis (L2 x, y, z -> world x, z, y).
			b = Emitters._ue_basis([spin.y * 65536.0, spin.x * 65536.0, spin.z * 65536.0]) \
				* Basis.from_scale(Vector3(size.x, size.z, size.y))
		else:
			cz = size.x
			cw = size.y
			custom_spin = spin.x * TAU
			if dir_as in [1, 2, 3] and cam != null:
				# The sprite's up along its motion as the camera sees it.
				var vc := cam_inv * (to_world * vel)
				if vc.length() > 0.001:
					custom_spin = atan2(-vc.x, vc.y)
			if flat:
				b = flat_basis
		var frame: float = s["frame"][i]
		if animate:
			frame = float(first + mini(int(t * (last - first)), last - first - 1))
		buf[o] = b.x.x; buf[o + 1] = b.y.x; buf[o + 2] = b.z.x; buf[o + 3] = p.x
		buf[o + 4] = b.x.y; buf[o + 5] = b.y.y; buf[o + 6] = b.z.y; buf[o + 7] = p.y
		buf[o + 8] = b.x.z; buf[o + 9] = b.y.z; buf[o + 10] = b.z.z; buf[o + 11] = p.z
		buf[o + 12] = c.r; buf[o + 13] = c.g; buf[o + 14] = c.b; buf[o + 15] = a
		buf[o + 16] = frame; buf[o + 17] = custom_spin; buf[o + 18] = cz; buf[o + 19] = cw
	s["buf"] = buf
	(s["mm"] as MultiMesh).buffer = buf
	if not any_alive and not respawn and int(s["spawned"]) >= n:
		if looping:
			# A one-shot burst worn as a state (poison's a_u000_a): again.
			s["spawned"] = 0
			s["acc"] = 0.0
		else:
			s["done"] = true


# ---------------------------------------------------------- beams, trails

func _make_band(e: Dictionary, tex: Texture2D, leader: Dictionary) -> Dictionary:
	var beam := str(e.get("kind", "")) == "beam"
	var n := clampi(int(e.get("MaxParticles", 10)), 1, 24) if beam else 1
	var pts := clampi(int(e.get("LowFrequencyPoints", 3)) + 1, 2, 16) if beam \
		else clampi(int(e.get("MaxPointsPerTrail", 30)), 8, 60)
	var im := ImmediateMesh.new()
	var mi := MeshInstance3D.new()
	mi.mesh = im
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var m := ShaderMaterial.new()
	m.shader = _shader("mesh", int(e.get("DrawStyle", 3)))
	m.set_shader_parameter("tex", tex)
	mi.material_override = m
	add_child(mi)
	mi.top_level = true
	mi.global_transform = Transform3D.IDENTITY
	mi.custom_aabb = AABB(global_position - Vector3.ONE * 3000.0, Vector3.ONE * 6000.0)
	var bands := []
	bands.resize(n)
	return {"e": e, "band": beam, "im": im, "mi": mi, "n": n, "pts": pts, "leader": leader,
		"local": carried or int(e.get("CoordinateSystem", 1)) in [1, 3, 5],
		"delay": maxf(_rng(e.get("InitialDelay", [0, 0])), 0.0),
		"t": 0.0, "acc": 0.0, "spawned": 0, "done": false, "bands": bands, "lines": {}}


func _carry_band(s: Dictionary, step: Vector3) -> void:
	for b in s["bands"]:
		if b != null:
			b["p"] += step
	if (s["leader"] as Dictionary).is_empty():
		return      # a trail of the character itself is the way it walked
	for k in s["lines"]:
		for q in s["lines"][k]:
			q[0] += step


## [colour, size] of a band at `age` of `life`.
func _band_look(e: Dictionary, age: float, life: float) -> Array:
	var t := clampf(age / life, 0.0, 1.0)
	var c := Color(1, 1, 1, float(e.get("Opacity", 1.0)))
	var cc: Array = e.get("ColorScale", []) if e.get("UseColorScale", false) else []
	if not cc.is_empty():
		var k: Array = _curve_at(cc, _rep(t, float(e.get("ColorScaleRepeats", 0.0))))
		c = Color(k[0], k[1], k[2], c.a * float(k[3]))
	var fade_in: float = float(e.get("FadeInEndTime", 0.0)) if e.get("FadeIn", false) else 0.0
	var fade_out: float = float(e.get("FadeOutStartTime", 0.0)) if e.get("FadeOut", false) else -1.0
	if fade_in > 0.0 and age < fade_in:
		c.a *= age / fade_in
	if fade_out >= 0.0 and age > fade_out and life > fade_out:
		c.a *= clampf(1.0 - (age - fade_out) / (life - fade_out), 0.0, 1.0)
	var grow := 1.0
	var sc: Array = e.get("SizeScale", []) if e.get("UseSizeScale", false) else []
	if not sc.is_empty():
		if float(sc[0][0]) > 0.0:
			sc = [[0.0, 1.0]] + sc
		grow = float(_curve_at(sc, _rep(t, float(e.get("SizeScaleRepeats", 0.0)))))
	return [c, grow]


## One band through `line`; a trail is thin and faint at its old end.
func _add_band(out: Array, line: Array, width: float, c: Color, eye: Vector3, us: float, trail: bool) -> void:
	var n := line.size()
	if n < 2:
		return
	var prev := []
	for k in n:
		var p: Vector3 = line[k]
		var along: Vector3 = (line[mini(n - 1, k + 1)] as Vector3) - (line[maxi(0, k - 1)] as Vector3)
		var side := along.cross(eye - p)
		side = side.normalized() if side.length_squared() > 0.000001 else Vector3.ZERO
		var t := float(k) / float(n - 1)
		var w := width * (0.25 + 0.75 * t) if trail else width
		var col := Color(c.r, c.g, c.b, c.a * t) if trail else c
		var row := [p + side * w, p - side * w, t * us, col]
		if k > 0:
			out.append([prev, row])
		prev = row


func _draw_bands(s: Dictionary, quads: Array) -> void:
	var im: ImmediateMesh = s["im"]
	im.clear_surfaces()
	if quads.is_empty():
		return
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for q in quads:
		var a: Array = q[0]
		var b: Array = q[1]
		for v in [[a, 0], [a, 1], [b, 0], [b, 0], [a, 1], [b, 1]]:
			var r: Array = v[0]
			im.surface_set_color(r[3])
			im.surface_set_uv(Vector2(float(r[2]), float(v[1])))
			im.surface_add_vertex(r[v[1]])
	im.surface_end()


func _tick_band(s: Dictionary, delta: float, cam: Camera3D) -> void:
	var e: Dictionary = s["e"]
	s["t"] = float(s["t"]) + delta
	if float(s["t"]) < float(s["delay"]) or cam == null:
		return
	var eye := cam.global_position
	if s["local"] or follow != null:
		(s["mi"] as MeshInstance3D).custom_aabb = AABB(global_position - Vector3.ONE * 3000.0, Vector3.ONE * 6000.0)
	var quads := []
	var life_r: Array = e.get("Lifetime", [4.0, 4.0])
	if not s["band"]:
		# A trail: where its leader has been.
		var now: float = s["t"]
		var keep := float(e.get("PointLifeTime", 1.0))
		if keep <= 0.0:
			keep = 1.0
		var life := maxf(keep, _rng(life_r))
		var heads := []
		var leader: Dictionary = s["leader"]
		if leader.is_empty():
			heads.append([0, global_position + global_transform.basis * (_w(_v3(e.get("StartLocationOffset"))) * fx_scale), 0.0])
		else:
			for i in int(leader["n"]):
				if leader["alive"][i] != 0 and heads.size() < 8:
					var lp: Vector3 = leader["pos"][i]
					heads.append([i, global_transform * lp if leader["local"] else lp, float(leader["life"][i])])
		var lines: Dictionary = s["lines"]
		var held := {}
		for h in heads:
			held[h[0]] = h[1]
			var l: Array = lines.get(h[0], [])
			if not l.is_empty() and l[-1][2] != h[2]:
				l = []           # another particle in its place
			if l.is_empty() or (l[-1][0] as Vector3).distance_to(h[1]) > maxf(0.5, float(e.get("DistanceThreshold", 5.0))):
				l.append([h[1], now, h[2]])
			lines[h[0]] = l
		var look := _band_look(e, minf(now - float(s["delay"]), life * 0.5), life)
		var any := false
		for k in lines.keys():
			var l2: Array = lines[k]
			while not l2.is_empty() and now - float(l2[0][1]) > keep:
				l2.pop_front()
			while l2.size() > int(s["pts"]) - 1:
				l2.pop_front()
			if l2.is_empty():
				if not held.has(k):
					lines.erase(k)
				continue
			any = true
			var tl := []
			for q in l2:
				tl.append(q[0])
			if held.has(k):
				tl.append(held[k])
			var ts = e.get("StartSizeRange", [[5, 5], [5, 5], [5, 5]])
			_add_band(quads, tl, _rng(ts[0]) * fx_scale * size_mul * float(look[1]), look[0], eye, 1.0, true)
		_draw_bands(s, quads)
		if not any and _time > 0.5 and not e.get("RespawnDeadParticles", true) and now - float(s["delay"]) > life:
			s["done"] = true
		return
	var respawn: bool = e.get("RespawnDeadParticles", true)
	var auto: bool = e.get("AutomaticInitialSpawning", true)
	var n: int = s["n"]
	var rate := 0.0
	if auto:
		rate = n / maxf((float(life_r[0]) + float(life_r[1])) * 0.5, 0.05)
	else:
		rate = float(e.get("InitialParticlesPerSecond", 0.0)) if int(s["spawned"]) < n \
			else float(e.get("ParticlesPerSecond", 0.0))
	if not respawn and int(s["spawned"]) >= n:
		rate = 0.0
	s["acc"] = float(s["acc"]) + rate * delta
	var want := int(s["acc"])
	s["acc"] = float(s["acc"]) - want
	var bands: Array = s["bands"]
	for i in n:
		if want <= 0:
			break
		if bands[i] == null and (respawn or int(s["spawned"]) < n):
			bands[i] = _spawn_beam(s)
			s["spawned"] = int(s["spawned"]) + 1
			want -= 1
	var alive := 0
	var hf = e.get("HighFrequencyNoiseRange")
	var us := absf(float(e.get("BeamTextureUScale", 1.0)))
	if us == 0.0:
		us = 1.0
	for i in n:
		if bands[i] == null:
			continue
		var b: Dictionary = bands[i]
		b["age"] = float(b["age"]) + delta
		if float(b["age"]) >= float(b["life"]):
			bands[i] = null
			continue
		alive += 1
		b["p"] = (b["p"] as Vector3) + (b["v"] as Vector3) * delta
		var bl := _band_look(e, float(b["age"]), float(b["life"]))
		var line := []
		var count: int = (b["line"] as Array).size()
		for j in count:
			var d: Vector3 = b["line"][j]
			if hf is Array and j > 0 and j < count - 1:
				d += _w(_r3(hf)) * fx_scale
			var p: Vector3 = (b["p"] as Vector3) + d
			line.append(global_transform * p if s["local"] else p)
		var c: Color = bl[0]
		var tint: Color = b["tint"]
		_add_band(quads, line, float(b["size"]) * float(bl[1]) * 0.5,
			Color(c.r * tint.r, c.g * tint.g, c.b * tint.b, c.a), eye, us, false)
	_draw_bands(s, quads)
	if alive == 0 and not respawn and int(s["spawned"]) >= n:
		if looping:
			s["spawned"] = 0
			s["acc"] = 0.0
		else:
			s["done"] = true


func _spawn_beam(s: Dictionary) -> Dictionary:
	var e: Dictionary = s["e"]
	var start := _start_local(e)
	var vel := _r3(e.get("StartVelocityRange"))
	match int(e.get("GetVelocityDirectionFrom", 0)):
		1:
			vel = start.normalized() * vel
		2:
			vel = -start.normalized() * vel
	var p := _w(start) * fx_scale
	var v := _w(vel) * fx_scale
	if not s["local"]:
		p = global_transform * p
		v = global_transform.basis * v
	var end := Vector3.ZERO
	var ends: Array = e.get("BeamEndPoints", [])
	if not ends.is_empty() and int(e.get("DetermineEndPointBy", 0)) >= 2:
		end = _w(_r3(ends[randi() % ends.size()])) * fx_scale
		if not s["local"]:
			end = global_transform.basis * end
	else:
		var dist := _rng(e.get("BeamDistanceRange", [100, 100])) * fx_scale
		end = (v.normalized() if v.length() > 0.01 else Vector3.UP) * dist
	var line := []
	var pts: int = s["pts"]
	var lf = e.get("LowFrequencyNoiseRange")
	for j in pts:
		var t := float(j) / float(pts - 1)
		var free: bool = j > 0 and (j < pts - 1 or e.get("NoiseDeterminesEndPoint", false))
		line.append(end * t + (_w(_r3(lf)) * fx_scale if free else Vector3.ZERO))
	var sz = e.get("StartSizeRange", [[100, 100], [100, 100], [100, 100]])
	var cm = e.get("ColorMultiplierRange")
	return {"p": p, "v": v, "age": 0.0, "life": maxf(_rng(e.get("Lifetime", [4.0, 4.0])), 0.05), "line": line,
		"size": _rng(sz[0]) * fx_scale * size_mul,
		"tint": Color(_rng(cm[0]), _rng(cm[1]), _rng(cm[2])) if cm is Array else Color.WHITE}
