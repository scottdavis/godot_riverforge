// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Godot Riverforge contributors
//
// Stylized natural Forward+ river water shader for Godot 4.8.
// Expects ribbon UVs with UV.x in 0..1 across the river and UV.y in 0..steps downstream.
// Optionally supports Waterways-style flowmap atlases via UV2 and i_flowmap.

shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back, specular_schlick_ggx;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest, repeat_disable;

group_uniforms Water;
uniform vec3 shallow_color : source_color = vec3(0.11, 0.54, 0.52);
uniform vec3 deep_color : source_color = vec3(0.012, 0.13, 0.20);
uniform float clarity_depth : hint_range(0.2, 20.0, 0.1) = 3.2;
uniform float depth_fade : hint_range(0.5, 30.0, 0.1) = 5.0;
uniform float refraction_strength : hint_range(0.0, 0.12, 0.002) = 0.028;
uniform float caustics_strength : hint_range(0.0, 1.5, 0.02) = 0.32;
uniform float water_roughness : hint_range(0.01, 0.6, 0.01) = 0.08;
uniform float fresnel_strength : hint_range(0.0, 1.5, 0.02) = 0.85;
uniform float edge_softness : hint_range(0.0, 0.5, 0.01) = 0.06;

group_uniforms Currents;
uniform float flow_speed : hint_range(0.0, 4.0, 0.02) = 0.55;
uniform float wave_scale : hint_range(0.5, 16.0, 0.25) = 3.0;
uniform float normal_strength : hint_range(0.0, 1.5, 0.02) = 0.34;
uniform float current_streak_strength : hint_range(0.0, 1.0, 0.02) = 0.28;
uniform float wave_displacement : hint_range(0.0, 0.5, 0.005) = 0.0;

group_uniforms Foam;
uniform vec3 foam_color : source_color = vec3(0.92, 0.96, 0.97);
uniform float foam_roughness : hint_range(0.1, 1.0, 0.02) = 0.74;
uniform float bank_foam_width : hint_range(0.0, 0.45, 0.01) = 0.16;
uniform float depth_foam_distance : hint_range(0.0, 2.5, 0.02) = 0.42;
uniform float rapids_foam_strength : hint_range(0.0, 1.5, 0.02) = 0.55;

group_uniforms Flowmap;
uniform bool i_valid_flowmap = false;
uniform float i_fall_duration = 0.0;
uniform float i_impact_foam = 0.9;
uniform float i_ocean_span = 0.0;
uniform bool i_basin = false;
uniform int i_uv2_sides = 1;
uniform float i_curve_steps = 1.0;
uniform sampler2D i_flowmap : hint_default_black, filter_linear, repeat_disable;
uniform float flowmap_cycle_length : hint_range(0.25, 4.0, 0.05) = 1.0;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Quintic value noise returning vec3(value in [0, 1], dVal/dp.x, dVal/dp.y).
// When y_period > 0.5, wraps lattice Y seamlessly modulo y_period for closed loops.
vec3 noise_2d_grad(vec2 p, float y_period) {
	vec2 i = floor(p);
	vec2 f = fract(p);

	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);

	float y0 = i.y;
	float y1 = i.y + 1.0;
	if (y_period > 0.5) {
		y0 = mod(y0, y_period);
		y1 = mod(y1, y_period);
	}

	float a = hash12(vec2(i.x, y0));
	float b = hash12(vec2(i.x + 1.0, y0));
	float c = hash12(vec2(i.x, y1));
	float d = hash12(vec2(i.x + 1.0, y1));

	float k0 = a;
	float k1 = b - a;
	float k2 = c - a;
	float k3 = a - b - c + d;

	float val = k0 + k1 * u.x + k2 * u.y + k3 * u.x * u.y;
	vec2 grad = du * vec2(k1 + k3 * u.y, k2 + k3 * u.x);
	return vec3(val, grad);
}

// Resolves a Y frequency and lattice wrap period so closed-loop seams stay invisible
// when i_curve_steps > 1.5, without artificial tiling when i_curve_steps defaults to 1.0.
vec2 resolve_loop_y(float raw_freq_y) {
	if (i_curve_steps > 1.5) {
		float period = max(1.0, round(i_curve_steps * raw_freq_y));
		return vec2(period / i_curve_steps, period);
	}
	return vec2(raw_freq_y, 0.0);
}

// Evaluates multi-layer water waves, analytical UV height gradient, current streaks, and foam mask noise.
// Returns vec4(wave_height, grad_u, grad_v, foam_cell) plus streak and caustics outputs.
vec4 sample_water_field(vec2 uv, vec2 flow_vec, float t_shift, out float streak_out, out float caustics_out) {
	// Broad warp for organic undulating current lanes drifting slightly slower than surface ripples.
	vec2 warp_y = resolve_loop_y(wave_scale * 0.45);
	vec2 warp_scale = vec2(i_basin ? 2.0 * warp_y.x : wave_scale * 1.1, warp_y.x);
	vec2 warp_base = uv + flow_vec * (t_shift * 0.30);
	vec3 w0 = noise_2d_grad(warp_base * warp_scale, warp_y.y);
	vec3 w1 = noise_2d_grad(warp_base * warp_scale + vec2(4.7, 2.3), warp_y.y);
	vec2 warp_uv = vec2(w0.x - 0.5, w1.x - 0.5) * 0.14;

	// Layer 1: Primary elongated downstream swells.
	vec2 l1_y = resolve_loop_y(wave_scale * 0.85);
	vec2 l1_scale = vec2(i_basin ? 2.0 * l1_y.x : wave_scale * 3.2, l1_y.x);
	vec3 n1 = noise_2d_grad((uv + warp_uv) * l1_scale, l1_y.y);

	// Layer 2: Cross-current medium ripples advecting faster along the active flow vector.
	vec2 l2_y = resolve_loop_y(wave_scale * 1.85);
	vec2 l2_scale = vec2(i_basin ? 2.0 * l2_y.x : wave_scale * 4.8, l2_y.x);
	vec2 uv_l2 = uv - flow_vec * (t_shift * 0.35) - warp_uv * 0.7;
	vec3 n2 = noise_2d_grad(uv_l2 * l2_scale + vec2(11.3, 0.0), l2_y.y);

	// Layer 3: Crisp high-frequency capillary ripples for sunlight glints.
	vec2 l3_y = resolve_loop_y(wave_scale * 3.6);
	vec2 l3_scale = vec2(i_basin ? 2.0 * l3_y.x : wave_scale * 8.4, l3_y.x);
	vec2 uv_l3 = uv - flow_vec * (t_shift * 0.65) + warp_uv * 0.4;
	vec3 n3 = noise_2d_grad(uv_l3 * l3_scale + vec2(-6.1, 0.0), l3_y.y);

	// Layer 4: Elongated current streaks and lacy foam breakup.
	vec2 st_y = resolve_loop_y(wave_scale * 0.55);
	vec2 st_scale = vec2(i_basin ? 2.0 * st_y.x : wave_scale * 5.6, st_y.x);
	vec3 ns = noise_2d_grad((uv + warp_uv * 1.25) * st_scale + vec2(3.1, 0.0), st_y.y);

	float height = n1.x * 0.52 + n2.x * 0.31 + n3.x * 0.17;
	vec2 grad = (n1.yz * l1_scale) * 0.52
		+ (n2.yz * l2_scale) * 0.31
		+ (n3.yz * l3_scale) * 0.17;
	// Normalize gradient scale so normal_strength remains consistent across wave_scale values.
	grad /= max(wave_scale * 3.2, 1.0);

	// Ridge-shaped current streaks along flow direction.
	float ridge = 1.0 - abs(ns.x * 2.0 - 1.0);
	streak_out = pow(clamp(ridge, 0.0, 1.0), 3.0) * (0.55 + 0.45 * n2.x);

	// Dappled underwater caustic network from sharp dual-layer wave interference.
	float c_a = 1.0 - abs(n1.x * 2.0 - 1.0);
	float c_b = 1.0 - abs(n2.x * 2.0 - 1.0);
	caustics_out = pow(clamp(c_a * c_b, 0.0, 1.0), 2.2) * 2.4;

	// Lacy foam pattern combining broad breakup with finer cellular holes.
	float foam_cell = clamp(n2.x * 0.58 + n3.x * 0.42 + (ns.x - 0.5) * 0.25, 0.0, 1.0);
	return vec4(height, grad.x, grad.y, foam_cell);
}

// Reconstructs view-space position from a Forward+ Reverse-Z depth sample.
bool reconstruct_view_pos(vec2 screen_uv, float raw_depth, mat4 inv_proj, out vec3 view_pos) {
	if (raw_depth <= 1e-6) {
		view_pos = vec3(0.0, 0.0, -1000.0);
		return false;
	}
	vec3 ndc = vec3(screen_uv * 2.0 - 1.0, raw_depth);
	vec4 clip_view = inv_proj * vec4(ndc, 1.0);
	if (abs(clip_view.w) <= 1e-6) {
		view_pos = vec3(0.0, 0.0, -1000.0);
		return false;
	}
	view_pos = clip_view.xyz / clip_view.w;
	return true;
}

// Orthonormal tangent basis aligned with (UV.x, UV.y) in view space;
// requires no vertex tangent attribute on the ribbon mesh.
void build_uv_basis(vec3 view_pos, vec3 view_normal, vec2 uv, out vec3 tangent, out vec3 bitangent) {
	vec3 dp1 = dFdx(view_pos);
	vec3 dp2 = dFdy(view_pos);
	vec2 duv1 = dFdx(uv);
	vec2 duv2 = dFdy(uv);

	vec3 dp2perp = cross(dp2, view_normal);
	vec3 dp1perp = cross(view_normal, dp1);
	vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
	vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;

	float inv_max = inversesqrt(max(max(dot(t, t), dot(b, b)), 1e-10));
	tangent = t * inv_max;
	bitangent = b * inv_max;
}

// Wave vector in world XZ, amplitude in metres and physics phase.
instance uniform vec4 rf_waves = vec4(0.0, 0.0, 0.0, -1.0);
void vertex() {
	if (rf_waves.w >= 0.0) {
		float pin = i_basin ? COLOR.b : sin(clamp(UV.x, 0.0, 1.0) * PI);
		mat3 basis = mat3(MODEL_MATRIX);
		float phase = dot((basis * VERTEX).xz, rf_waves.xy) - rf_waves.w;
		float amplitude = rf_waves.z * pin;
		VERTEX += inverse(basis) * vec3(0.0, amplitude * sin(phase), 0.0);
		vec2 slope = amplitude * cos(phase) * rf_waves.xy;
		NORMAL = normalize(NORMAL - transpose(basis) * vec3(slope.x, 0.0, slope.y));
	} else if (wave_displacement > 1e-5) {
		float bank_pin = i_basin ? COLOR.b : sin(clamp(UV.x, 0.0, 1.0) * PI);
		vec2 frequency = wave_scale * 1.4 * vec2(1.0, 1.73);
		if (!i_basin && i_curve_steps > 0.0) {
			frequency = max(vec2(1.0), round(frequency * i_curve_steps / TAU)) * TAU / i_curve_steps;
		}
		vec2 phases = UV.y * frequency - TIME * flow_speed * 2.4 * vec2(1.0, 1.73);
		float phase = phases.x;
		float swell = sin(phase + sin(UV.x * 6.2831853) * 0.7) * 0.65
			+ sin(phases.y - UV.x * 9.424778) * 0.35;
		VERTEX += NORMAL * (swell * wave_displacement * bank_pin);
	}
}

void fragment() {
	// Resolve flow vector in UV space (+V downstream).
	vec2 flow_vec = vec2(0.0, 1.0);
	if (i_basin) {
		flow_vec = UV2 * vec2(0.5, 1.0);
	} else if (i_valid_flowmap) {
		float sides = max(float(i_uv2_sides), 1.0);
		vec2 flow_uv = (UV2 * sides + 1.0) / (sides + 2.0);
		flow_vec = texture(i_flowmap, flow_uv).rg * 2.0 - 1.0;
	}
	float flow_mag = i_basin ? length(UV2) : length(flow_vec);

	// Sample animated water field: continuous downstream scrolling by default,
	// or dual-phase flow advection when a spatially varying flowmap is active.
	vec4 field;
	float current_streaks = 0.0;
	float caustics = 0.0;
	if (i_valid_flowmap || i_basin) {
		float cycle_len = max(flowmap_cycle_length, 0.25);
		float cycle_t = TIME * (flow_speed / cycle_len);
		float phase0 = fract(cycle_t);
		float phase1 = fract(cycle_t + 0.5);
		float blend = abs(2.0 * phase0 - 1.0);

		vec2 uv0 = UV - flow_vec * ((phase0 - 0.5) * cycle_len);
		vec2 uv1 = UV - flow_vec * ((phase1 - 0.5) * cycle_len) + vec2(0.37, 0.71);

		float s0 = 0.0;
		float c0 = 0.0;
		float s1 = 0.0;
		float c1 = 0.0;
		vec4 f0 = sample_water_field(uv0, flow_vec, (phase0 - 0.5) * cycle_len, s0, c0);
		vec4 f1 = sample_water_field(uv1, flow_vec, (phase1 - 0.5) * cycle_len, s1, c1);

		field = mix(f0, f1, blend);
		current_streaks = mix(s0, s1, blend);
		caustics = mix(c0, c1, blend);
	} else {
		float travel = TIME * flow_speed;
		field = sample_water_field(UV - flow_vec * travel, flow_vec, travel, current_streaks, caustics);
	}

	float wave_height = field.x;
	vec2 wave_grad = field.yz;
	float foam_cell = field.w;

	// Build perturbed view-space surface normal aligned to UV.
	vec3 geom_normal = normalize(NORMAL);
	vec3 world_geom_normal = normalize((INV_VIEW_MATRIX * vec4(geom_normal, 0.0)).xyz);
	vec3 uv_tangent;
	vec3 uv_bitangent;
	build_uv_basis(VERTEX, geom_normal, UV, uv_tangent, uv_bitangent);

	vec3 water_normal = normalize(
		geom_normal - (uv_tangent * wave_grad.x + uv_bitangent * wave_grad.y) * normal_strength
	);

	// Reconstruct unrefracted riverbed depth behind the water surface.
	vec3 water_world_pos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
	vec3 base_scene_view;
	bool has_scene_depth = reconstruct_view_pos(SCREEN_UV, raw_depth, INV_PROJECTION_MATRIX, base_scene_view);

	float base_ray_depth = has_scene_depth ? max(VERTEX.z - base_scene_view.z, 0.0) : max(depth_fade * 3.0, 12.0);
	float base_normal_depth = base_ray_depth;
	if (has_scene_depth) {
		vec3 base_scene_world = (INV_VIEW_MATRIX * vec4(base_scene_view, 1.0)).xyz;
		// Perpendicular depth along the ribbon's upward surface normal stays positive even on sloped rapids.
		base_normal_depth = max(dot(water_world_pos - base_scene_world, world_geom_normal), 0.0);
	}

	// Compute depth-attenuated screen-space refraction with foreground bleed rejection.
	float view_dist = max(-VERTEX.z, 0.5);
	float refract_fade = has_scene_depth
		? smoothstep(0.0, 0.35, base_ray_depth) / (1.0 + view_dist * 0.12)
		: 0.0;
	vec2 normal_delta_xy = (water_normal - geom_normal).xy;
	vec2 screen_offset = vec2(normal_delta_xy.x, -normal_delta_xy.y) * refraction_strength * refract_fade;
	vec2 refracted_uv = clamp(SCREEN_UV + screen_offset, vec2(0.001), vec2(0.999));

	float refracted_raw_depth = texture(depth_texture, refracted_uv).r;
	vec3 refracted_scene_view;
	bool refracted_has_depth = reconstruct_view_pos(refracted_uv, refracted_raw_depth, INV_PROJECTION_MATRIX, refracted_scene_view);
	float refracted_ray_depth = refracted_has_depth ? (VERTEX.z - refracted_scene_view.z) : base_ray_depth;

	vec2 sample_screen_uv = SCREEN_UV;
	float optical_depth = base_ray_depth;
	float normal_depth = base_normal_depth;
	if (refracted_has_depth && refracted_ray_depth > 0.0) {
		sample_screen_uv = refracted_uv;
		optical_depth = refracted_ray_depth;
		vec3 refracted_world = (INV_VIEW_MATRIX * vec4(refracted_scene_view, 1.0)).xyz;
		normal_depth = max(dot(water_world_pos - refracted_world, world_geom_normal), 0.0);
	}

	vec3 refracted_bg = textureLod(screen_texture, sample_screen_uv, 0.0).rgb;

	// Soft waterline feathering at zero-depth terrain intersections.
	float edge_fade = (has_scene_depth && edge_softness > 1e-4)
		? smoothstep(0.0, edge_softness, base_normal_depth)
		: 1.0;

	// Bank proximity: 0.0 at UV.x = 0 or 1, 1.0 along centerline.
	float bank_dist = i_basin ? COLOR.b : min(UV.x, 1.0 - UV.x) * 2.0;
	float bank_shallow_hint = 1.0 - smoothstep(0.0, 0.38, bank_dist);

	// Blend optical path length with perpendicular depth so grazing angles keep natural clarity.
	float effective_depth = mix(normal_depth, optical_depth, 0.45);

	// Channel-selective Beer-Lambert transmittance (red absorbs fastest, teal/blue deepest).
	vec3 extinction = vec3(2.45, 0.96, 0.72) / max(clarity_depth, 0.05);
	vec3 transmittance = exp(-effective_depth * extinction);
	if (!has_scene_depth) {
		transmittance = vec3(0.0);
	}
	transmittance = mix(vec3(1.0), transmittance, edge_fade);

	// Shallow-to-deep teal water body color.
	float depth_t = 1.0 - exp(-effective_depth / max(depth_fade, 0.1));
	depth_t = clamp(depth_t - bank_shallow_hint * 0.22, 0.0, 1.0);
	vec3 water_body = mix(shallow_color, deep_color, depth_t);

	// Add subtle bright turquoise current streaks riding down the active channel.
	float channel_mask = smoothstep(0.05, 0.35, bank_dist);
	float flow_boost = clamp(flow_mag, 0.2, 1.6);
	float streak_mask = current_streaks * channel_mask * flow_boost * current_streak_strength;
	water_body = mix(water_body, shallow_color * 1.45 + vec3(0.06, 0.12, 0.12), clamp(streak_mask, 0.0, 0.65));

	// Subtle sunlit caustics visible on shallow riverbeds.
	float caustic_fade = has_scene_depth
		? exp(-effective_depth / max(clarity_depth * 0.65, 0.1)) * edge_fade
		: 0.0;
	vec3 lit_bed = refracted_bg + refracted_bg * (caustics * caustics_strength * caustic_fade * vec3(0.85, 1.0, 0.98));

	// Bank foam (UV.x edges), shoreline/obstacle contact foam (depth), and rapids/slope foam.
	float bank_foam = 0.0;
	if (bank_foam_width > 1e-4) {
		float bank_zone = 1.0 - smoothstep(0.0, bank_foam_width * 2.0, bank_dist);
		float bank_lacy = bank_zone + (foam_cell - 0.5) * 0.55 + (wave_height - 0.5) * 0.18;
		bank_foam = smoothstep(0.46, 0.76, bank_lacy) * smoothstep(0.0, 0.18, bank_zone);
	}

	float depth_foam = 0.0;
	if (has_scene_depth && depth_foam_distance > 1e-4) {
		float shore_zone = 1.0 - smoothstep(0.0, depth_foam_distance, normal_depth);
		float shore_wave = sin(normal_depth * 14.0 - TIME * flow_speed * 4.5 + foam_cell * 6.0) * 0.16;
		float shore_lacy = shore_zone + shore_wave + (foam_cell - 0.45) * 0.52;
		depth_foam = smoothstep(0.48, 0.78, shore_lacy) * shore_zone;
	}

	// Extra frothy streaks on steeper sloped rapids and sharp current crests.
	float slope_rapids = clamp((1.0 - world_geom_normal.y) * 5.5, 0.0, 1.0);
	float crest_foam = smoothstep(0.62, 0.90, current_streaks * 0.7 + foam_cell * 0.45 + slope_rapids * 0.55)
		* (0.28 + 0.72 * slope_rapids)
		* rapids_foam_strength
		* clamp(flow_mag, 0.0, 1.5);

	float foam_mask = clamp(max(bank_foam, depth_foam) + crest_foam * 0.85, 0.0, 1.0);
	foam_mask *= edge_fade;
	if (i_fall_duration > 0.0) {
		// Flight-time UVs stretch the rivulets as gravity accelerates the sheet.
		float travel = COLOR.r * i_fall_duration - TIME;
		float streak = noise_2d_grad(vec2(UV.x * 38.0, travel * 3.2), 0.0).x;
		float spray = noise_2d_grad(vec2(UV.x * 83.0 + streak, travel * 9.0), 0.0).x;
		float air = smoothstep(0.23, 0.82, streak * 0.7 + spray * 0.3);
		float veil = COLOR.g * (0.22 + 0.65 * air);
		float churn = noise_2d_grad(vec2(UV.x * 14.0, UV.y * 6.0 - TIME * 1.5), 0.0).x;
		float boil = smoothstep(0.1, 0.88, COLOR.b + (churn - 0.5) * 0.55) * i_impact_foam * (0.45 + 0.65 * churn);
		foam_mask = mix(foam_mask, veil, COLOR.g);
		foam_mask = clamp(max(foam_mask, boil), 0.0, 1.0);
		water_body = mix(water_body, shallow_color, COLOR.g * 0.8);
		transmittance *= 1.0 - 0.65 * COLOR.g;
	}

	// Fresnel reflection factor (attenuated right at the zero-depth shoreline and on foam).
	float ndotv = clamp(dot(water_normal, VIEW), 0.0, 1.0);
	float fresnel = clamp((0.02 + 0.98 * pow(1.0 - ndotv, 5.0)) * fresnel_strength, 0.0, 0.95);
	fresnel *= edge_fade * (1.0 - foam_mask);

	// Let the existing ocean show through the last section of the ribbon.
	ALPHA = 1.0;
	if (!i_basin && i_ocean_span > 0.0) {
		float remaining = (i_curve_steps - UV.y) / i_ocean_span;
		// Fade before wave crests cross the ribbon and soften its widening banks.
		float edge = min(UV.x, 1.0 - UV.x);
		ALPHA = smoothstep(0.28, 1.0, remaining);
		ALPHA *= mix(smoothstep(0.0, 0.24, edge), 1.0, smoothstep(0.7, 1.0, remaining));
		if (ALPHA < 0.001) { discard; }
	}

	// Energy-conserving water scatter + transmitted refracted bed + opaque sunlit foam.
	vec3 scatter_albedo = water_body * (vec3(1.0) - transmittance);
	vec3 transmitted_bed = lit_bed * transmittance * (1.0 - fresnel);

	NORMAL = normalize(mix(water_normal, geom_normal, foam_mask * 0.65));
	ALBEDO = mix(scatter_albedo, foam_color, foam_mask);
	EMISSION = transmitted_bed * (1.0 - foam_mask);
	METALLIC = 0.0;
	ROUGHNESS = mix(clamp(water_roughness + (1.0 - wave_height) * 0.03, 0.01, 0.9), foam_roughness, foam_mask);
	SPECULAR = mix(0.55, 0.18, foam_mask) * edge_fade;
}
