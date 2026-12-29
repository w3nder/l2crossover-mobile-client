extends Node3D
##
## One weapon hit, as the desktop client draws it: LineageEffect.p_u002_a,
## the attack_effect Npcgrp gives virtually every NPC (10474 of 10476),
## rebuilt from that class's three emitters.
##
##   Spark      SpriteEmitter, fx_m_t0061 (8x8 sheet, random cell 17-20):
##              15 streaks along their velocity, 0.2-0.4 x 1.8-3.5 times a
##              size curve 1.5 -> 2.0 -> 0.3, flying out along +X at 50-120
##              and +-80 sideways from a 4-unit sphere, falling at 200 u/s^2,
##              0.6 s, fading from 0.115 s; additive (DrawStyle Brighten)
##   SparkCone  MeshEmitter, LineageEffectsStaticmeshes.sparkredcone00 (ray
##              fan fx_m_t0064): 0.3 long by 0.18 wide times a curve
##              2.2 -> 3.0 -> 3.5 -> 4.0, a random turn about its axis,
##              colour 0.7-0.8, 0.4 s, fading from 0.035 s
##   wave2      MeshEmitter, LineageEffectsStaticmeshes.shockwave00 (a flared
##              ring on the burst quarter of fx_m_t0006): 0.15 times
##              1.45 -> 1.8 -> 2.0 -> 2.2, opacity 0.49, 0.25 s, fading from
##              0.0375 s, set 3 units back
##
## Size curves run in RELATIVE time (fractions of the life), held before
## their first point and after their last. +X of this node is the effect's
## X: main.gd points it from the target back at the attacker, so the spray
## comes out of the side that was struck. A critical is drawn half again
## as large.

const DIR := "res://fx/"
const LIFE := 0.65

static var _meshes := {}
static var _mats := {}

var _t := 0.0
var _scale := 1.0
var _cone: MeshInstance3D = null
var _wave: MeshInstance3D = null
var _cone_mat: StandardMaterial3D = null
var _wave_mat: StandardMaterial3D = null


## `at` is where the blow lands, `back` points from there at the attacker.
static func spawn(parent: Node, at: Vector3, back: Vector3, crit: bool) -> void:
	var fx := new()
	fx._scale = 1.5 if crit else 1.0
	parent.add_child(fx)
	fx.global_position = at
	var x := back
	x.y = 0.0
	x = x.normalized() if x.length() > 0.001 else Vector3.BACK
	var y := Vector3.UP
	fx.global_basis = Basis(x, y, x.cross(y))
	fx._build()


static func _material(tex: String) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	m.disable_fog = true
	m.albedo_texture = load(DIR + tex + ".png")
	return m


## A UModel pskx turned JSON (Unreal X forward, Y right, Z up) as a mesh in
## this node's frame (X forward, Y up).
static func _mesh(name: String) -> ArrayMesh:
	if _meshes.has(name):
		return _meshes[name]
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(DIR + name + ".json"))
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	for p in data["points"]:
		verts.append(Vector3(p[0], p[2], p[1]))
	for uv in data["uvs"]:
		uvs.append(Vector2(uv[0], uv[1]))
	var idx := PackedInt32Array()
	for t in data["tris"]:
		idx.append_array([int(t[0]), int(t[1]), int(t[2])])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_meshes[name] = mesh
	return mesh


func _build() -> void:
	if _mats.is_empty():
		_mats["cone"] = _material("fx_m_t0064")
		_mats["wave"] = _material("fx_m_t0006")
		var sm := _material("fx_m_t0061")
		# Camera-facing streaks stretched along their velocity (align_y),
		# one cell of the 8x8 sheet each.
		sm.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		sm.particles_anim_h_frames = 8
		sm.particles_anim_v_frames = 8
		sm.particles_anim_loop = false
		sm.vertex_color_use_as_albedo = true
		_mats["spark"] = sm

	# Each blow fades on its own: private copies of the two mesh materials.
	_cone_mat = _mats["cone"].duplicate()
	_cone = MeshInstance3D.new()
	_cone.mesh = _mesh("sparkredcone00")
	_cone.material_override = _cone_mat
	_cone.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cone.rotation.x = randf() * TAU
	add_child(_cone)

	_wave_mat = _mats["wave"].duplicate()
	_wave = MeshInstance3D.new()
	_wave.mesh = _mesh("shockwave00")
	_wave.material_override = _wave_mat
	_wave.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_wave.position = Vector3(-3.0, 0.0, 0.0)
	_wave.rotation.x = randf() * TAU
	add_child(_wave)

	var sparks := CPUParticles3D.new()
	sparks.one_shot = true
	sparks.explosiveness = 1.0
	sparks.amount = 15
	sparks.lifetime = 0.6
	sparks.local_coords = false
	sparks.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	sparks.emission_sphere_radius = 4.0
	# X 50-120 out, +-80 across: a cone of about 45 degrees round +X.
	sparks.direction = Vector3(1.0, 0.0, 0.0)
	sparks.spread = 45.0
	sparks.initial_velocity_min = 60.0 * _scale
	sparks.initial_velocity_max = 140.0 * _scale
	sparks.gravity = Vector3(0.0, -200.0, 0.0)
	sparks.particle_flag_align_y = true
	sparks.scale_amount_min = 1.0 * _scale
	sparks.scale_amount_max = 1.0 * _scale
	var size := Curve.new()
	size.add_point(Vector2(0.0, 1.5 / 2.0))
	size.add_point(Vector2(0.37, 1.0))
	size.add_point(Vector2(1.0, 0.3 / 2.0))
	sparks.scale_amount_curve = size
	# Cells 17-20 of 64, picked at random and held (no animation).
	sparks.anim_offset_min = 17.0 / 64.0
	sparks.anim_offset_max = 20.99 / 64.0
	sparks.anim_speed_min = 0.0
	sparks.anim_speed_max = 0.0
	var quad := QuadMesh.new()
	# 0.3 x 2.6 (the ranges' middles) at the curve's peak of 2.
	quad.size = Vector2(0.6, 5.3)
	quad.material = _mats["spark"]
	sparks.mesh = quad
	var fade := Gradient.new()
	fade.set_offset(0, 0.0)
	fade.set_color(0, Color(1, 1, 1, 1))
	fade.set_offset(1, 1.0)
	fade.set_color(1, Color(1, 1, 1, 0))
	fade.add_point(0.19, Color(1, 1, 1, 1))
	sparks.color_ramp = fade
	add_child(sparks)
	sparks.emitting = true
	_step(0.0)


func _process(delta: float) -> void:
	_t += delta
	if _t >= LIFE:
		queue_free()
		return
	_step(_t)


func _step(t: float) -> void:
	var k := _scale
	# SparkCone: non-uniform, 0.3 along its axis and 0.18 across.
	var c := _curve(t / 0.4, [[0.15, 2.2], [0.31, 3.0], [0.59, 3.5], [1.0, 4.0]])
	_cone.scale = Vector3(0.3 * c, 0.18 * c, 0.18 * c) * k
	var ca := _fade(t, 0.035, 0.4) * 0.75
	_cone_mat.albedo_color = Color(ca, ca, ca * 1.07, ca)
	_cone.visible = ca > 0.0
	# wave2.
	var w := _curve(t / 0.25, [[0.09, 1.45], [0.23, 1.8], [0.62, 2.0], [1.0, 2.2]])
	_wave.scale = Vector3.ONE * 0.15 * w * k
	var wa := _fade(t, 0.0375, 0.25) * 0.49
	_wave_mat.albedo_color = Color(wa, wa, wa, wa)
	_wave.visible = wa > 0.0


## 1 until `from`, then linearly to 0 at `life` (seconds).
static func _fade(t: float, from: float, life: float) -> float:
	if t <= from:
		return 1.0
	return clampf(1.0 - (t - from) / (life - from), 0.0, 1.0)


## Piecewise-linear [relative time, value] curve, held outside its points.
static func _curve(x: float, pts: Array) -> float:
	if x <= pts[0][0]:
		return pts[0][1]
	for i in range(1, pts.size()):
		if x <= pts[i][0]:
			var a: Array = pts[i - 1]
			var b: Array = pts[i]
			return lerpf(a[1], b[1], (x - a[0]) / (b[0] - a[0]))
	return pts[-1][1]
