@tool
extends RefCounted
## Shoreline geometry in basin-local XZ. All surfaces share one planar UV frame.

static func valid(points: PackedVector2Array) -> bool:
	var count := points.size()
	if count < 3 or count > 256:
		return false
	for p in points:
		if not p.is_finite():
			return false
	for i in count:
		var a := points[i]
		var b := points[(i + 1) % count]
		if a.distance_to(b) < 0.01:
			return false
		for j in range(i + 1, count):
			if j == i + 1 or (i == 0 and j == count - 1):
				continue
			var c := points[j]
			var d := points[(j + 1) % count]
			if maxf(a.x, b.x) < minf(c.x, d.x) or maxf(c.x, d.x) < minf(a.x, b.x):
				continue
			if maxf(a.y, b.y) < minf(c.y, d.y) or maxf(c.y, d.y) < minf(a.y, b.y):
				continue
			if Geometry2D.segment_intersects_segment(a, b, c, d) != null:
				return false
			if Geometry2D.get_closest_point_to_segment(a, c, d).is_equal_approx(a) or Geometry2D.get_closest_point_to_segment(c, a, b).is_equal_approx(c):
				return false
	return not Geometry2D.triangulate_polygon(points).is_empty()


static func profile(shore: PackedVector2Array, positions: PackedVector3Array, columns: int, transform: Transform3D) -> Dictionary:
	var left := PackedVector2Array()
	var right := PackedVector2Array()
	for i in range(0, positions.size(), columns):
		var a := transform * positions[i]
		var b := transform * positions[i + columns - 1]
		left.append(Vector2(a.x, a.z))
		right.append(Vector2(b.x, b.z))
	if left.size() < 2 or left.size() > 4096:
		return {}
	var start := (left[0] + right[0]) * 0.5
	var end := (left[-1] + right[-1]) * 0.5
	var incoming := Geometry2D.is_point_in_polygon(end, shore)
	if Geometry2D.is_point_in_polygon(start, shore) == incoming:
		return {}
	# Sample the original banks, including variable widths. Retain a bounded
	# set of velocity segments in downstream order for the material.
	var currents: Array[Vector4] = []
	var max_width := 0.0
	var widths := PackedFloat32Array()
	var step := ceili((left.size() - 1) / 64.0)
	for i in range(0, left.size() - 1, step):
		var j := mini(i + step, left.size() - 1)
		var a := (left[i] + right[i]) * 0.5
		var b := (left[j] + right[j]) * 0.5
		currents.append(Vector4(a.x, a.y, b.x, b.y))
		widths.append(left[i].distance_to(right[i]) * 0.5)
		max_width = maxf(max_width, widths[-1])
	var bounds := Rect2(left[0], Vector2.ZERO)
	for p in left:
		bounds = bounds.expand(p)
	for p in right:
		bounds = bounds.expand(p)
	right.reverse()
	left.append_array(right)
	return {"bounds": bounds.grow(max_width * 3.0), "outline": left, "currents": currents, "widths": widths, "port": Vector3(0, 0, -1 if incoming else 1)}


static func build(shore: PackedVector2Array, profiles: Array[Dictionary], scale: float) -> ArrayMesh:
	if not valid(shore) or profiles.size() > 32 or not is_finite(scale) or scale <= 0:
		return null
	var outline := shore
	for link in profiles:
		var merged := Geometry2D.merge_polygons(outline, link.outline)
		if merged.size() != 1 or merged[0].size() > 4096:
			return null
		outline = merged[0]
	var indices := Geometry2D.triangulate_polygon(outline)
	if indices.is_empty():
		return null
	# Shared midpoint indices prevent cracks under vertex displacement.
	var points := outline.duplicate()
	var edges := {}
	for i in points.size():
		edges[_key(i, (i + 1) % points.size())] = true
	for level in 5:
		if indices.size() > 4800:
			break
		var next := PackedInt32Array()
		var split := {}
		var rim := {}
		for i in range(0, indices.size(), 3):
			var a := indices[i]
			var b := indices[i + 1]
			var c := indices[i + 2]
			var ab := _midpoint(a, b, points, split, edges, rim)
			var bc := _midpoint(b, c, points, split, edges, rim)
			var ca := _midpoint(c, a, points, split, edges, rim)
			next.append_array(PackedInt32Array([a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca]))
		indices = next
		edges = rim
	var banks := {}
	for edge: Vector2i in edges:
		banks[edge.x] = true
		banks[edge.y] = true
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uv := PackedVector2Array()
	var flow := PackedVector2Array()
	var colors := PackedColorArray()
	for i in points.size():
		var p := points[i]
		var pin := 0.0 if banks.has(i) else 1.0
		vertices.append(Vector3(p.x, 0, p.y))
		normals.append(Vector3.UP)
		tangents.append_array(PackedFloat32Array([1, 0, 0, 1]))
		uv.append(Vector2(p.x * 0.5, p.y) / scale)
		colors.append(Color(0, 0, pin, 1))
		flow.append(_velocity(p, profiles) if pin > 0.0 else Vector2.ZERO)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = flow
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh if mesh.get_surface_count() == 1 else null


static func _key(a: int, b: int) -> Vector2i:
	return Vector2i(mini(a, b), maxi(a, b))


static func _midpoint(a: int, b: int, points: PackedVector2Array, split: Dictionary, edges: Dictionary, rim: Dictionary) -> int:
	var key := _key(a, b)
	if not split.has(key):
		var idx := points.size()
		points.append((points[a] + points[b]) * 0.5)
		split[key] = idx
		if edges.has(key):
			rim[_key(a, idx)] = true
			rim[_key(idx, b)] = true
	return split[key]


static func _velocity(p: Vector2, profiles: Array[Dictionary]) -> Vector2:
	var result := Vector2.ZERO
	for link in profiles:
		var bounds: Rect2 = link.bounds
		if not bounds.has_point(p):
			continue
		var strongest := Vector2.ZERO
		var currents: Array[Vector4] = link.currents
		var widths: PackedFloat32Array = link.widths
		for i in currents.size():
			var s := currents[i]
			var a := Vector2(s.x, s.y)
			var b := Vector2(s.z, s.w)
			var distance := p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b))
			var weight := 1.0 - smoothstep(widths[i] * 0.5, widths[i] * 3.0, distance)
			if weight > strongest.length():
				strongest = a.direction_to(b) * weight
		result += strongest
	return result.limit_length(1.0)
