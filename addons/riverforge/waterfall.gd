@tool
extends RefCounted

static func heading(path: Curve3D, start: int, end: int) -> Vector3:
	var lip := path.get_point_position(start)
	var pool := path.get_point_position(end)
	var span := pool - lip
	span.y = 0
	var direction := span.normalized()
	if span.length() < 0.01:
		if start > 0:
			direction = lip - path.get_point_position(start - 1)
		elif end + 1 < path.point_count:
			direction = path.get_point_position(end + 1) - pool
		direction.y = 0
		direction = Vector3.FORWARD if direction.is_zero_approx() else direction.normalized()
	return direction


## A continuous strip. The selected span follows a ballistic arc instead of
## a steep spline, so even a vertical drop has a defined cross-stream axis.
static func build(path: Curve3D, widths: PackedFloat32Array, distances: PackedFloat32Array,
		points: PackedVector3Array, sizes: PackedFloat32Array, start: int, end: int,
		columns: int, steps: int) -> ArrayMesh:
	var lip := path.get_point_position(start)
	var pool := path.get_point_position(end)
	var span := pool - lip
	span.y = 0
	var direction := heading(path, start, end)
	var spacing := distances[-1] / (points.size() - 1)
	var centers := PackedVector3Array()
	var radii := PackedFloat32Array()
	for i in points.size():
		if i * spacing >= distances[start] - 0.001:
			break
		centers.append(points[i])
		radii.append(sizes[i])
	var first := centers.size()
	var count := clampi(ceili(lip.distance_to(pool) * 3.0), 32, 256)
	var bow := minf((lip.y - pool.y) * 0.08, widths[start] * 0.6)
	for i in count + 1:
		var t := float(i) / count
		var p := lip + span * t
		p.y = lerpf(lip.y, pool.y, t * t)
		p += direction * (4.0 * bow * t * (1.0 - t))
		centers.append(p)
		radii.append(lerpf(widths[start], widths[end], t) * (1.0 - 0.08 * sin(PI * t)))
	var last := centers.size() - 1
	for i in points.size():
		if i * spacing > distances[end] + 0.001:
			centers.append(points[i])
			radii.append(sizes[i])
	if centers.size() * (columns + 1) > 262144:
		return null
	var arc := PackedFloat32Array([0.0])
	for i in range(1, centers.size()):
		arc.append(arc[-1] + centers[i].distance_to(centers[i - 1]))
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uv := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	for i in centers.size():
		var ahead := centers[mini(i + 1, centers.size() - 1)] - centers[i]
		var behind := centers[i] - centers[maxi(i - 1, 0)]
		var forward := (ahead.normalized() + behind.normalized()).normalized()
		var side := direction.cross(Vector3.UP) if i >= first and i <= last else forward.cross(Vector3.UP).normalized()
		var normal := side.cross(forward).normalized()
		if normal.is_zero_approx():
			return null
		# R = flight time, G = sheet coverage, B = impact foam.
		var flight := clampf(float(i - first) / count, 0, 1)
		var coverage := smoothstep(arc[first] - widths[start] * 0.4, arc[first], arc[i])
		coverage *= 1.0 - smoothstep(arc[last], arc[last] + widths[end], arc[i])
		var impact := 1.0 - smoothstep(0.0, widths[end] * 1.6, absf(arc[i] - arc[last]))
		for j in columns + 1:
			var u := float(j) / columns
			var a := vertices.size()
			vertices.append(centers[i] + side * ((1.0 - 2.0 * u) * radii[i]))
			normals.append(normal)
			tangents.append_array(PackedFloat32Array([-side.x, 0, -side.z, 1]))
			uv.append(Vector2(u, steps * arc[i] / arc[-1]))
			colors.append(Color(flight, coverage, impact))
			if i < centers.size() - 1 and j < columns:
				var c := a + columns + 1
				indices.append_array(PackedInt32Array([a, a + 1, c, a + 1, c + 1, c]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh if mesh.get_surface_count() else null


static func mist(pool: Vector3, across: Vector3, width: float, strength: float) -> GPUParticles3D:
	var spray := GPUParticles3D.new()
	spray.name = "ImpactMist"
	spray.position = pool + Vector3.UP * 0.12
	spray.rotation.y = atan2(-across.z, across.x)
	spray.amount = clampi(ceili(32 * width), 24, 256)
	spray.lifetime = 1.9
	spray.preprocess = 1.9
	spray.local_coords = true
	spray.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	spray.visibility_aabb = AABB(Vector3(-width - 4, -3, -5), Vector3(2 * width + 8, 10, 10))
	var motion := ParticleProcessMaterial.new()
	motion.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	motion.emission_box_extents = Vector3(width * 0.94, 0.08, 0.35)
	motion.direction = Vector3.UP
	motion.spread = 62
	motion.initial_velocity_min = 0.5
	motion.initial_velocity_max = 1.9
	motion.gravity = Vector3(0, -0.36, 0)
	motion.scale_min = 0.45
	motion.scale_max = 1.4
	var fade := Gradient.new()
	fade.offsets = PackedFloat32Array([0, 0.15, 1])
	fade.colors = PackedColorArray([Color.TRANSPARENT, Color.WHITE, Color.TRANSPARENT])
	var ramp := GradientTexture1D.new()
	ramp.gradient = fade
	motion.color_ramp = ramp
	spray.process_material = motion
	var cloud := GradientTexture2D.new()
	cloud.fill = GradientTexture2D.FILL_RADIAL
	cloud.fill_from = Vector2(0.5, 0.5)
	cloud.fill_to = Vector2(1, 0.5)
	cloud.gradient = Gradient.new()
	cloud.gradient.colors = PackedColorArray([Color.WHITE, Color(1, 1, 1, 0)])
	var fog := StandardMaterial3D.new()
	fog.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	fog.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fog.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	fog.vertex_color_use_as_albedo = true
	fog.albedo_texture = cloud
	fog.albedo_color = Color(0.75, 0.9, 1, strength * 0.18)
	var quad := QuadMesh.new()
	quad.size = Vector2(1.6, 1.6)
	quad.material = fog
	spray.draw_pass_1 = quad
	return spray
