extends MeshInstance3D
##
## A worn cloak: the mantle and the cloth (converter/accessory_export.py) on
## the body's skeleton. The cloth sways in its vertex shader; UV2.x says how
## far down a point hangs (0 mantle .. 1 hem). It flies when its wearer walks
## or runs and comes down slowly (the browser client's crowd.js / actors.js).

const CODE := "shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_disabled;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float alpha_scissor_threshold = 0.35;
instance uniform vec2 sway = vec2(0.0);     // how hard it flies (0..1), its clock
void vertex() {
	float k = UV2.x;
	float b = sway.x;
	float ph = sway.y;
	VERTEX.z += k * k * (b * 6.0 + (0.5 + b * 1.3) * sin(ph - k * 3.0)) + k * 0.8;
	VERTEX.x += k * k * (0.5 + b * 0.7) * sin(ph * 0.7 + k * 2.0 + VERTEX.x * 0.2);
	VERTEX.y = max(VERTEX.y + k * k * b * 2.0, min(VERTEX.y, 1.0));
}
void fragment() {
	vec4 t = texture(albedo_tex, UV);
	ALBEDO = t.rgb;
	ROUGHNESS = 0.9;
%s}
"
const CUT := "	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;
"

static var _shaders := {}

var anim: AnimationPlayer = null
var _fly := 0.0
var _clock := randf() * TAU


static func material(tex: Texture2D, cut: bool) -> ShaderMaterial:
	if not _shaders.has(cut):
		var sh := Shader.new()
		sh.code = CODE % (CUT if cut else "")
		_shaders[cut] = sh
	var m := ShaderMaterial.new()
	m.shader = _shaders[cut]
	m.set_shader_parameter("albedo_tex", tex)
	return m


func _process(delta: float) -> void:
	# Not animated (turned to stone, far away): the cloth holds still too.
	if not is_visible_in_tree() or (anim != null and not anim.active):
		return
	var want := 0.0
	if anim != null:
		var low := String(anim.current_animation).to_lower()
		if low.begins_with("run"):
			want = 1.0
		elif low.begins_with("walk") or (low.begins_with("swim") and not low.begins_with("swimwait")):
			want = 0.5
	var dt := minf(delta, 0.1)
	_fly += (want - _fly) * minf(1.0, dt * 5.0)
	_clock = fmod(_clock + dt * (2.0 + _fly * 6.0), TAU * 10.0)
	set_instance_shader_parameter("sway", Vector2(_fly, _clock))
