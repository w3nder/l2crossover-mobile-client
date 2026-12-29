shader_type spatial;
render_mode cull_back, diffuse_lambert, specular_disabled;

// Terrain splatting.
//
// Each layer texture repeats every 128 world units, 256 times across a tile,
// so the layers cannot be baked into one image and are blended here instead.
// Diffuse layers and their masks live in two texture arrays, which keeps the
// sampler count at two no matter how many layers a tile has. Mobile fragment
// shaders only guarantee 16 texture units, so one sampler per layer would cap
// us at eight and waste the budget.

uniform sampler2DArray layer_diffuse : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// The masks need mipmaps as much as the diffuse layers do. Sampling them with
// plain `filter_linear` aliases badly once a terrain quad is smaller than a
// mask texel, so the blend weights flicker between layers as the camera moves
// and the distant ground crawls with pixel noise.
uniform sampler2DArray layer_alpha : filter_linear_mipmap_anisotropic, repeat_disable;

uniform int layer_count = 1;
// xy = world-to-uv scale, zw = world-to-uv offset, one per layer.
uniform vec4 layer_uv[16];
// Tile extent in world units, for the mask lookup: xy = min corner, zw = size.
uniform vec4 tile_rect;
// Placed lights baked over the tile by terrain_export.py, encoded as
// 1 - light / bake_gain, so a missing map (white) means unlit.
uniform sampler2D light_map : hint_default_white, filter_linear, repeat_disable;
uniform float bake_gain = 0.0;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	// The mesh is built in raw Lineage 2 units with Y up, so world XZ here are
	// the game's X and Y.
	vec2 wxy = vec2(world_pos.x, world_pos.z);
	vec2 mask_uv = (wxy - tile_rect.xy) / tile_rect.zw;

	vec3 col = texture(layer_diffuse,
		vec3(wxy * layer_uv[0].xy + layer_uv[0].zw, 0.0)).rgb;

	for (int i = 1; i < layer_count; i++) {
		float w = texture(layer_alpha, vec3(mask_uv, float(i))).r;
		if (w <= 0.003) {
			continue;
		}
		vec3 c = texture(layer_diffuse,
			vec3(wxy * layer_uv[i].xy + layer_uv[i].zw, float(i))).rgb;
		col = mix(col, c, w);
	}

	ALBEDO = col;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	EMISSION = col * (vec3(1.0) - texture(light_map, mask_uv).rgb) * bake_gain;
}
