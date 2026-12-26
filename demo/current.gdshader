shader_type spatial;

void fragment() {
	float bank = abs(UV.x * 2.0 - 1.0);
	float phase = UV.y * 17.0 - TIME * 3.2 + 2.0 * sin(UV.x * 12.0 + UV.y);
	float ripple = sin(phase) * sin(phase * 0.47 + UV.x * 32.0);
	float shallows = smoothstep(0.25, 1.0, bank + ripple * 0.08);
	ALBEDO = mix(vec3(0.012, 0.14, 0.21), vec3(0.08, 0.62, 0.56), shallows);
	ALBEDO += 0.33 * smoothstep(0.93, 1.0, bank + ripple * 0.08);
	ROUGHNESS = 0.32 + ripple * 0.12;
}
