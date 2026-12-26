shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_draw_never, depth_test_disabled;

uniform sampler2D scene_color : hint_screen_texture, repeat_disable, filter_linear;
uniform sampler2D scene_depth : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 tint : source_color = vec3(0.03, 0.34, 0.38);
uniform vec3 absorption = vec3(0.42, 0.15, 0.10);
uniform float submersion;
uniform float water_depth;

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	float z = textureLod(scene_depth, SCREEN_UV, 0.0).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, z, 1.0);
	vec3 p = view.xyz / max(view.w, 0.000001);
	bool ortho = PROJECTION_MATRIX[3][3] != 0.0;
	vec3 ray = mat3(INV_VIEW_MATRIX) * (ortho ? vec3(0.0, 0.0, -1.0) : normalize(p));
	float travel = ortho ? -p.z : length(p);
	// Limit extinction to the submerged part of a ray leaving the water.
	if (ray.y > 0.0001) {
		travel = min(travel, submersion / ray.y);
	} else if (water_depth > 0.0 && ray.y < -0.0001) {
		travel = min(travel, (water_depth - submersion) / -ray.y);
	}
	vec3 transmission = exp(-max(absorption, vec3(0.0)) * max(travel, 0.0));
	vec3 scene = textureLod(scene_color, SCREEN_UV, 0.0).rgb;
	ALBEDO = mix(tint * exp(-0.055 * submersion), scene, transmission);
	ALPHA = smoothstep(0.0, 0.12, submersion);
}
