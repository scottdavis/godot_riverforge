// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Godot Riverforge contributors
//
// Opaque stylized natural Forward+ molten lava shader for Godot 4.8.
// Writes solid opaque depth with no ALPHA or depth texture reads for clean MSAA.
// Expects ribbon UVs with UV.x in 0..1 across the channel and UV.y in 0..steps downstream.
// Optionally supports Waterways-style flowmap atlases via UV2 and i_flowmap.

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx;

group_uniforms Magma;
uniform vec3 lava_cool_color : source_color = vec3(0.55, 0.045, 0.005);
uniform vec3 lava_mid_color : source_color = vec3(1.0, 0.26, 0.015);
uniform vec3 lava_hot_color : source_color = vec3(1.0, 0.84, 0.24);
uniform float emission_energy : hint_range(0.0, 12.0, 0.1) = 3.2;
uniform float lava_roughness : hint_range(0.05, 1.0, 0.02) = 0.36;
uniform float heat_pulse_strength : hint_range(0.0, 0.5, 0.02) = 0.16;

group_uniforms Crust;
uniform vec3 crust_color : source_color = vec3(0.05, 0.042, 0.046);
uniform float crust_roughness : hint_range(0.2, 1.0, 0.02) = 0.88;
uniform float crust_scale : hint_range(0.5, 12.0, 0.25) = 2.5;
uniform float crust_coverage : hint_range(0.0, 1.0, 0.02) = 0.58;
uniform float fissure_width : hint_range(0.02, 0.45, 0.01) = 0.13;
uniform float bank_cooling : hint_range(0.0, 1.0, 0.02) = 0.55;
uniform float normal_strength : hint_range(0.0, 2.0, 0.05) = 0.75;

group_uniforms Flow;
uniform float flow_speed : hint_range(0.0, 2.0, 0.01) = 0.16;
uniform float churn_speed : hint_range(0.0, 2.0, 0.02) = 0.28;
uniform float crust_swell : hint_range(0.0, 0.5, 0.005) = 0.0;

group_uniforms Flowmap;
uniform bool i_valid_flowmap = false;
uniform bool i_basin = false;
uniform float i_fall_duration = 0.0;
uniform int i_uv2_sides = 1;
uniform float i_curve_steps = 1.0;
uniform sampler2D i_flowmap : hint_default_black, filter_linear, repeat_disable;
uniform float flowmap_cycle_length : hint_range(0.25, 4.0, 0.05) = 1.2;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

vec2 hash22(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy);
}

// Quintic value noise returning vec3(value in [0, 1], dVal/dp.x, dVal/dp.y).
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

// Resolves a Y frequency and wrap period for seamless closed loops when i_curve_steps > 1.5.
vec2 resolve_loop_y(float raw_freq_y) {
	if (i_curve_steps > 1.5) {
		float period = max(1.0, round(i_curve_steps * raw_freq_y));
		return vec2(period / i_curve_steps, period);
	}
	return vec2(raw_freq_y, 0.0);
}

// Exact Euclidean Voronoi border distance for broken basalt crust plates.
// Returns vec4(edge_dist, cell_heat_rand, edge_grad_x, edge_grad_y).
vec4 voronoi_crust(vec2 p, float y_period, float jitter_phase) {
	vec2 n = floor(p);
	vec2 f = fract(p);

	vec2 mr = vec2(0.0);
	vec2 mg = vec2(0.0);
	vec2 best_cell = vec2(0.0);
	float md = 8.0;

	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 cell = n + g;
			if (y_period > 0.5) {
				cell.y = mod(cell.y, y_period);
			}
			vec2 h = hash22(cell);
			vec2 o = 0.5 + 0.40 * sin(jitter_phase + 6.2831853 * h);
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < md) {
				md = d;
				mr = r;
				mg = g;
				best_cell = cell;
			}
		}
	}

	float edge_d = 8.0;
	vec2 edge_grad = vec2(0.0);
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = mg + vec2(float(i), float(j));
			vec2 cell = n + g;
			if (y_period > 0.5) {
				cell.y = mod(cell.y, y_period);
			}
			vec2 h = hash22(cell);
			vec2 o = 0.5 + 0.40 * sin(jitter_phase + 6.2831853 * h);
			vec2 r = g + o - f;
			vec2 diff = r - mr;
			float diff_len2 = dot(diff, diff);
			if (diff_len2 > 1e-5) {
				vec2 dir = diff * inversesqrt(diff_len2);
				float d = dot(0.5 * (mr + r), dir);
				if (d < edge_d) {
					edge_d = d;
					// Points away from fissure toward crust interior (+dEdge/dp).
					edge_grad = -dir;
				}
			}
		}
	}

	float cell_rand = hash12(best_cell + vec2(17.3, 9.1));
	return vec4(edge_d, cell_rand, edge_grad.x, edge_grad.y);
}

// Evaluates advecting crust plates, secondary micro-fissures, molten magma churn, and relief gradient.
// Returns vec4(crust_mask, magma_heat, grad_u, grad_v) plus rock_detail output.
vec4 sample_lava_field(vec2 uv, vec2 magma_uv, float bank_cool, float jitter_t, out float rock_detail) {
	// Organic domain warp so basalt plates fracture with jagged natural edges.
	vec2 warp_y = resolve_loop_y(crust_scale * 0.75);
	vec2 warp_scale = vec2(crust_scale * 1.5, warp_y.x);
	vec3 w0 = noise_2d_grad(uv * warp_scale + vec2(1.7, 3.1), warp_y.y);
	vec3 w1 = noise_2d_grad(uv * warp_scale + vec2(8.4, -2.6), warp_y.y);
	vec2 warp = vec2(w0.x - 0.5, w1.x - 0.5) * 0.42;

	// Primary cellular basalt crust plates.
	vec2 cell_y = resolve_loop_y(crust_scale * 1.0);
	vec2 cell_scale = vec2(crust_scale * 2.0, cell_y.x);
	vec4 vor = voronoi_crust(uv * cell_scale + warp, cell_y.y, jitter_t);
	float edge_dist = vor.x;
	float cell_rand = vor.y;
	vec2 edge_grad = vor.zw;

	// Fine craggy rock micro-relief and secondary ember cracks inside plates.
	vec2 rock_y = resolve_loop_y(crust_scale * 3.5);
	vec2 rock_scale = vec2(crust_scale * 7.0, rock_y.x);
	vec3 rock_n = noise_2d_grad(uv * rock_scale + warp * 1.4, rock_y.y);

	vec2 fine_y = resolve_loop_y(crust_scale * 2.2);
	vec2 fine_scale = vec2(crust_scale * 4.4, fine_y.x);
	vec3 crack_n = noise_2d_grad(uv * fine_scale - warp * 1.1 + vec2(5.2, 1.9), fine_y.y);
	float sub_crack = 1.0 - abs(crack_n.x * 2.0 - 1.0);
	sub_crack = pow(clamp(sub_crack, 0.0, 1.0), 7.0);

	// Underlying hotter molten magma flowing slightly faster through fissures.
	vec2 magma_a_y = resolve_loop_y(crust_scale * 1.6);
	vec2 magma_a_scale = vec2(crust_scale * 3.2, magma_a_y.x);
	vec3 magma_a = noise_2d_grad(magma_uv * magma_a_scale + warp * 0.9, magma_a_y.y);
	vec2 magma_b_y = resolve_loop_y(crust_scale * 2.9);
	vec2 magma_b_scale = vec2(crust_scale * 5.8, magma_b_y.x);
	vec3 magma_b = noise_2d_grad(magma_uv * magma_b_scale + vec2(4.1, -3.7), magma_b_y.y);
	float magma_churn = magma_a.x * 0.62 + magma_b.x * 0.38;

	// Break up some hot center plates into smaller drifting islands while thickening cooled banks.
	float coverage_bias = mix(0.28, -0.14, crust_coverage) - bank_cool * 0.16;
	float plate_breakup = (cell_rand - 0.5) * 0.16 + (w0.x - 0.5) * 0.14;
	float local_fissure_w = max(0.015, fissure_width + coverage_bias + plate_breakup);

	// Crisp stepped transition from sunken molten fissure to raised cooled basalt slab.
	float bevel_w = 0.095;
	float crust_mask = smoothstep(local_fissure_w, local_fissure_w + bevel_w, edge_dist);

	// Carve thin glowing ember micro-fissures across warmer/thinner crust plates.
	float sub_crack_vis = sub_crack * (1.0 - bank_cool * 0.55) * (0.45 + 0.55 * (1.0 - cell_rand));
	crust_mask = clamp(crust_mask - sub_crack_vis * 0.72, 0.0, 1.0);

	// Magma temperature: hottest right down the center of wide fissures, cooling toward crust edges.
	float fissure_core = 1.0 - smoothstep(0.0, local_fissure_w * 1.15, edge_dist);
	float rim_ember = (1.0 - smoothstep(local_fissure_w, local_fissure_w + 0.14, edge_dist)) * (1.0 - crust_mask * 0.85);
	float base_heat = max(fissure_core * (0.72 + 0.42 * magma_churn), rim_ember * 0.62);
	base_heat = max(base_heat, sub_crack_vis * (0.58 + 0.32 * magma_churn));
	base_heat *= (1.0 - bank_cool * 0.28);

	// Analytical bevel normal along crust rims + rocky basalt micro-bump + subtle magma ripples.
	// Multiply X by 2.0 to convert from isotropic 2:1 cell space back to ribbon UV space.
	float bevel_slope = smoothstep(local_fissure_w - 0.02, local_fissure_w + bevel_w * 0.5, edge_dist)
		* (1.0 - smoothstep(local_fissure_w + bevel_w * 0.5, local_fissure_w + bevel_w + 0.02, edge_dist));
	vec2 bevel_grad = edge_grad * (bevel_slope * 1.9);
	vec2 rock_grad = (rock_n.yz * 0.55 + crack_n.yz * 0.28) * crust_mask;
	vec2 magma_grad = magma_a.yz * 0.22 * (1.0 - crust_mask);
	vec2 total_grad = (bevel_grad + rock_grad + magma_grad) * vec2(2.0, 1.0);

	rock_detail = rock_n.x * 0.7 + cell_rand * 0.3;
	return vec4(crust_mask, clamp(base_heat, 0.0, 1.25), total_grad.x, total_grad.y);
}

// Evaluates blackbody-inspired molten magma color ramp from smoldering red to yellow-white core.
vec3 sample_magma_color(float heat) {
	float h = clamp(heat, 0.0, 1.25);
	vec3 low_to_mid = mix(lava_cool_color, lava_mid_color, smoothstep(0.08, 0.56, h));
	return mix(low_to_mid, lava_hot_color, smoothstep(0.56, 1.02, h));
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

void vertex() {
	if (crust_swell > 1e-5) {
		float bank_pin = i_basin ? COLOR.b : sin(clamp(UV.x, 0.0, 1.0) * PI);
		vec2 frequency = crust_scale * 1.1 * vec2(1.0, 0.63);
		if (!i_basin && i_curve_steps > 0.0) {
			frequency = max(vec2(1.0), round(frequency * i_curve_steps / TAU)) * TAU / i_curve_steps;
		}
		vec2 phases = UV.y * frequency - TIME * flow_speed * 2.0 * vec2(1.0, 0.63);
		float phase = phases.x;
		float heave = sin(phase + sin(UV.x * 6.2831853) * 0.6) * 0.7
			+ cos(phases.y + UV.x * 5.0) * 0.3;
		VERTEX += NORMAL * (heave * crust_swell * bank_pin);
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

	// Bank cooling: lava cools and crusts thicker near UV.x = 0 and UV.x = 1.
	float bank_dist = i_basin ? COLOR.b : min(UV.x, 1.0 - UV.x) * 2.0;
	float bank_cool = (1.0 - smoothstep(0.0, 0.42, bank_dist)) * bank_cooling;
	float jitter_t = TIME * churn_speed;

	// Advect crust and underlying magma continuously by default, or via dual-phase
	// flowmap advection when i_valid_flowmap is enabled.
	vec4 field;
	float rock_detail = 0.5;
	if (i_valid_flowmap || i_basin) {
		float cycle_len = max(flowmap_cycle_length, 0.25);
		float cycle_t = TIME * (flow_speed / cycle_len);
		float phase0 = fract(cycle_t);
		float phase1 = fract(cycle_t + 0.5);
		float blend = abs(2.0 * phase0 - 1.0);

		float off0 = (phase0 - 0.5) * cycle_len;
		float off1 = (phase1 - 0.5) * cycle_len;

		vec2 uv0 = UV - flow_vec * off0;
		vec2 uv1 = UV - flow_vec * off1 + vec2(0.41, 0.67);
		vec2 magma_uv0 = UV - flow_vec * (off0 * 1.38);
		vec2 magma_uv1 = UV - flow_vec * (off1 * 1.38) + vec2(0.41, 0.67);

		float rd0 = 0.5;
		float rd1 = 0.5;
		vec4 f0 = sample_lava_field(uv0, magma_uv0, bank_cool, jitter_t, rd0);
		vec4 f1 = sample_lava_field(uv1, magma_uv1, bank_cool, jitter_t, rd1);

		field = mix(f0, f1, blend);
		rock_detail = mix(rd0, rd1, blend);
	} else if (i_fall_duration > 0.0 && COLOR.g > 0.0) {
		// Equal increments of red cover increasing distances down the parabola.
		// At the default speed a crust patch traverses the drop in i_fall_duration.
		float flight = COLOR.r * i_fall_duration;
		float clock = TIME * (flow_speed / 0.16);
		vec2 crust = vec2(UV.x, (flight - clock) * 0.32);
		vec2 magma = vec2(UV.x, (flight - clock) * 0.44);
		field = sample_lava_field(crust, magma, bank_cool, jitter_t, rock_detail);
		// Crossfade samples at the lip and runout. Interpolating scroll rates
		// instead would stretch the pattern more every second.
		if (COLOR.g < 1.0) {
			float detail = 0.5;
			vec2 offset = flow_vec * TIME * flow_speed;
			vec4 river = sample_lava_field(UV - offset, UV - offset * 1.38, bank_cool, jitter_t, detail);
			field = mix(river, field, COLOR.g);
			rock_detail = mix(detail, rock_detail, COLOR.g);
		}
	} else {
		float travel = TIME * flow_speed;
		vec2 crust_uv = UV - flow_vec * travel;
		vec2 magma_uv = UV - flow_vec * (travel * 1.38);
		field = sample_lava_field(crust_uv, magma_uv, bank_cool, jitter_t, rock_detail);
	}

	float crust_mask = clamp(field.x, 0.0, 1.0);
	float heat = field.y;
	vec2 surf_grad = field.zw;

	// Subtle slow heat pulse inside glowing fissures.
	float pulse = 1.0 + sin(TIME * (1.2 + churn_speed * 2.0) + rock_detail * 6.2831853) * heat_pulse_strength;
	float glowing_heat = clamp(heat * pulse, 0.0, 1.35);

	// Sculpted 3D normal for raised basalt slabs and beveled fissure edges.
	vec3 geom_normal = normalize(NORMAL);
	vec3 uv_tangent;
	vec3 uv_bitangent;
	build_uv_basis(VERTEX, geom_normal, UV, uv_tangent, uv_bitangent);

	NORMAL = normalize(
		geom_normal - (uv_tangent * surf_grad.x + uv_bitangent * surf_grad.y) * normal_strength
	);

	// Dark varied volcanic basalt albedo on crust, smoldering red-orange base in fissures.
	vec3 rock_albedo = crust_color * (0.72 + 0.58 * rock_detail);
	vec3 magma_rgb = sample_magma_color(glowing_heat);

	// Strong incandescent emission in open fissures and glowing crust rims, dark on thick crust.
	float emit_mask = smoothstep(0.06, 0.92, glowing_heat) * (1.0 - crust_mask * 0.92);
	float ember_bleed = smoothstep(0.05, 0.35, glowing_heat) * (1.0 - crust_mask * 0.7) * 0.25;

	ALBEDO = mix(magma_rgb * 0.28, rock_albedo, crust_mask);
	EMISSION = magma_rgb * (emit_mask * emission_energy + ember_bleed * emission_energy * 0.45);
	METALLIC = 0.0;
	ROUGHNESS = mix(lava_roughness, clamp(crust_roughness + (rock_detail - 0.5) * 0.14, 0.2, 1.0), crust_mask);
	SPECULAR = mix(0.45, 0.22, crust_mask);
	AO = mix(1.0, 0.72 + 0.28 * rock_detail, crust_mask);
}
