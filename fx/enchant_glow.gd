extends RefCounted
##
## The weapon enchant glow, as the desktop's native FNWeaponEffect draws it
## (data: fx/enchant_glow_data.gd, from converter/enchant_glow_export.py).
##
## From +4 (env.int EnchantMeshShow) the weapon wears its EnchantedMesh:
## LineageWeapons.rangesample, a sphere of radius 13, stretched and moved
## along the blade by the weapon's Weapongrp junk2A (scale xyz, offset xyz),
## drawn Brighten (added) with Enchant_Aura001_Shader01. That material
## fades between the level's two colours (R1G1B1 / R2G2B2) and multiplies
## them by a soft aura lobe (a TexEnvMap of Aura001_Cube, jittered by a
## TexRotator), at the level's Opacity. Here the sphere is a SphereMesh and
## the lobe is computed: brightest where the surface faces the camera,
## fading out at the rim, so it reads as a halo around the blade.
## From +7 (EnchantEffectShow) the weapon's own sparkle effect
## (Weapongrp effA, effB on a dual's left piece: LineageEffect.c_u0xx)
## runs along the blade too, at junk1A's offset and scale.
## The Infinity (hero) weapons run theirs (LineageEffect.e_u092_a..n, the
## hero glow) at every enchant level, as the desktop shows them.
##
## The node lives under the weapon's socket, in the blade's frame (x from
## the grip towards the tip, main._blade_basis), so it swings with the
## weapon and goes away with it.
##
##   EnchantGlow.apply(socket, blade_basis, item_id, enchant, left)

const Data := preload("res://fx/enchant_glow_data.gd")
const Effect := preload("res://fx/effect.gd")
const NODE := "EnchantGlow"
const SPHERE_RADIUS := 13.0

const SHADER := """
shader_type spatial;
render_mode blend_add, unshaded, cull_back, depth_draw_never, shadows_disabled, fog_disabled;
uniform vec3 c1 : source_color;
uniform vec3 c2 : source_color;
uniform float opacity = 0.5;
void vertex() {
	// Pulled a few units towards the camera: where the halo hugs the blade
	// its surface and the weapon's are nearly the same depth, and a phone's
	// depth buffer flips between them every frame (flicker). Additive, so
	// drawing slightly in front costs nothing.
	vec4 v = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float d = length(v.xyz);
	v.xyz -= v.xyz / max(d, 0.001) * min(6.0, max(d - 5.0, 0.0)); // never past the near plane (4)
	POSITION = PROJECTION_MATRIX * v;
}
void fragment() {
	// Aura001_Cube read by camera-space reflection: one face carries a soft
	// round lobe (white in the middle, black ~45 degrees out), turned by the
	// TexRotator to point back at the camera. The PC also jitters it a few
	// degrees at ~7.6 Hz; at a phone's frame rate that strobes, so it is left
	// out. The reflection turns twice as fast as the normal, so only the
	// part of the sphere facing the camera lights up: a core along the
	// blade, not the whole egg.
	vec3 n = normalize(NORMAL);
	float c = clamp(dot(n, normalize(VIEW)), 0.0, 1.0);
	float a = 2.0 * acos(c);
	float g = smoothstep(0.0, 1.0, clamp(1.0 - a / 1.3, 0.0, 1.0));
	// FadeColor: colour 1 <-> colour 2, one second each way.
	float f = 0.5 + 0.5 * sin(TIME * 3.14159);
	ALBEDO = mix(c1, c2, f) * g * opacity;
}
"""

static var _shader: Shader = null
static var _sphere: SphereMesh = null


## Put the glow for `enchant` on the weapon hanging from `socket` (replacing
## any glow it wore); below +4, or for a weapon without data, just remove it.
static func apply(socket: Node3D, blade: Basis, item_id: int, enchant: int, left: bool) -> void:
	if socket == null or not is_instance_valid(socket):
		return
	var old := socket.get_node_or_null(NODE)
	if old != null:
		socket.remove_child(old)
		old.queue_free()
	var hero := (item_id >= 6611 and item_id <= 6621) or (item_id >= 9388 and item_id <= 9390)
	if not Data.WEAPONS.has(item_id) or (enchant < Data.MESH_SHOW and not hero):
		return
	var p: Array = Data.PARAMS[Data.WEAPONS[item_id]]
	var row: Array = Data.LEVELS[enchant] if enchant < Data.LEVELS.size() else Data.PAST
	# The weapon's own origin: the holder _arm put under the socket (a hand
	# bone's offset on rigs without weapon sockets).
	var origin := Vector3.ZERO
	for c in socket.get_children():
		if c is Node3D:
			origin = (c as Node3D).position
			break
	# The weapon's render layers (main._character_layers) for the halo too.
	var layers := 1
	for c in socket.find_children("*", "MeshInstance3D", true, false):
		layers = (c as MeshInstance3D).layers
		break
	var root := Node3D.new()
	root.name = NODE
	root.transform = Transform3D(blade, origin)
	socket.add_child(root)

	# Weapongrp junk2A = glow scale xyz + offset xyz; for a two-weapon set (p[13] == 1: dual swords, dual daggers, fists)
	# it is the right weapon's scale xyz + the left one's, with no offset: the glow goes on the middle of each blade.
	var two := p.size() > 13 and int(p[13]) == 1
	var scale := Vector3(float(p[10]), float(p[11]), float(p[12])) if two and left else Vector3(float(p[7]), float(p[8]), float(p[9]))
	if scale.x <= 0.0 or scale.y <= 0.0 or scale.z <= 0.0:
		scale = Vector3.ONE
	if enchant >= Data.MESH_SHOW:
		_halo(root, socket, blade, origin, p, row, two, left, scale, layers)

	if enchant >= Data.FX_SHOW or hero:
		var fx_i := int(p[1]) if left and int(p[1]) >= 0 else int(p[0])
		if fx_i >= 0 and fx_i < Data.FX.size():
			var marker := Node3D.new()
			marker.name = "sparkle"
			# junk1A = offset xyz, scale; for a two-weapon set the right one's
			# offset xyz, then the left one's xy, and no scale (Infinity Wing
			# {5;0;0;5;0} drew five times too big when read as a scale).
			marker.position = Vector3(float(p[5]), float(p[6]), float(p[4])) if two and left \
				else Vector3(float(p[2]), float(p[3]), float(p[4]))
			root.add_child(marker)
			_sparkle(marker, str(Data.FX[fx_i]), float(p[5]) if not two and float(p[5]) > 0.0 else 1.0)


## The glow mesh (from +4): a sphere stretched along the blade, drawn added.
static func _halo(root: Node3D, socket: Node3D, blade: Basis, origin: Vector3, p: Array, row: Array, two: bool,
		left: bool, scale: Vector3, layers: int) -> void:
	var halo := MeshInstance3D.new()
	halo.name = "halo"
	halo.mesh = _sphere_mesh()
	halo.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	halo.position = Vector3(_blade_middle(socket, blade, origin), 0.0, 0.0) if two else Vector3(float(p[10]), float(p[11]), float(p[12]))
	halo.scale = scale
	var mat := ShaderMaterial.new()
	mat.shader = _glow_shader()
	mat.set_shader_parameter("c1", Color8(int(row[0]), int(row[1]), int(row[2])))
	mat.set_shader_parameter("c2", Color8(int(row[3]), int(row[4]), int(row[5])))
	mat.set_shader_parameter("opacity", float(row[6]))
	halo.material_override = mat
	halo.layers = layers
	root.add_child(halo)


## Halfway along the weapon on the blade axis, measured from the weapon's origin (the glow's frame).
static func _blade_middle(socket: Node3D, blade: Basis, origin: Vector3) -> float:
	var inv := socket.global_transform.affine_inverse()
	var lo := INF
	var hi := -INF
	for c in socket.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = c
		if mi.name == "halo":
			continue
		var box := mi.get_aabb()
		for k in 8:
			var d := blade.x.dot(inv * (mi.global_transform * box.get_endpoint(k)) - origin)
			lo = minf(lo, d)
			hi = maxf(hi, d)
	return 0.0 if lo == INF else (lo + hi) * 0.5


## The weapon's particle effect, kept up for as long as the weapon is worn
## (it is a child of the glow: freed with it).
static func _sparkle(marker: Node3D, fx_name: String, scale: float) -> void:
	var content := marker.get_node_or_null("/root/Content")
	if content != null:
		await content.ensure_files(["res://tiles/fx/effects/%s.json" % fx_name])
	if not is_instance_valid(marker) or not marker.is_inside_tree():
		return
	var fx = Effect.play(marker, fx_name, marker.global_position, marker.global_basis, marker, scale, false, true)
	if fx == null:
		return
	fx.orient_node = marker
	fx.orient_fix = Basis.IDENTITY
	fx.looping = true
	fx.max_time = INF


static func _glow_shader() -> Shader:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = SHADER
	return _shader


static func _sphere_mesh() -> SphereMesh:
	if _sphere == null:
		_sphere = SphereMesh.new()
		_sphere.radius = SPHERE_RADIUS
		_sphere.height = SPHERE_RADIUS * 2.0
		_sphere.radial_segments = 24
		_sphere.rings = 12
	return _sphere
