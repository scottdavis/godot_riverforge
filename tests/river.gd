extends SceneTree

## Headless SceneTree test suite for RiverforgeRiver.
## Run with: godot --headless --path <repo> --script res://tests/river.gd

const RiverType = preload("res://addons/riverforge/river.gd")

var _failures: Array[String] = []
var _passed_tests: int = 0


func _initialize() -> void:
	call_deferred(&"_run_all_tests")


func _run_all_tests() -> void:
	create_timer(60.0, true, false, true).timeout.connect(func() -> void:
		printerr("Riverforge test timeout")
		quit(1)
	)
	await process_frame
	print("RiverforgeRiver test suite starting...")

	if not RiverType.is_builder_available():
		_test_missing_builder_guard()
		_record_failure(
			"native_builder_available",
			"RiverforgeBuilder GDExtension class is not loaded; build and install the native library before running full tests."
		)
		_finish()
		return

	await _run_case("editor garden", _test_garden)
	await _run_case("wind and buoyancy", _test_waves)
	await _run_case("waterfall", _test_waterfall)
	await _run_case("link_isolation", _test_link_isolation)
	await _run_case("ocean", _test_ocean)
	await _run_case("drawn_lake", _test_drawn_lake)
	await _run_case("live_connection", _test_live_connection)
	await _run_case("connected_ribbon", _test_connected_ribbon)
	await _run_case("joined_basin", _test_basin)
	await _run_case("flow_atlas_and_materials", _test_flow_atlas)
	await _run_case("mounted_scene_and_closed_curve", _test_mounted_loop)
	await _run_case("pre_ready_no_generation", _test_pre_ready_no_generation)
	await _run_case("late_assignment_and_coalescing", _test_late_assignment_and_coalescing)
	await _run_case("live_edits_and_immutability", _test_live_edits_and_immutability)
	await _run_case("distance_width_interpolation", _test_distance_width_interpolation)
	await _run_case("invalid_widths_and_inputs", _test_invalid_widths_and_inputs)
	await _run_case("allocation_bounds", _test_allocation_bounds)
	await _run_case("worker_thread_packed_scene", _test_worker_thread_packed_scene)
	await _run_case("circular_moat_17_points", _test_circular_moat_17_points)

	_finish()


func _finish() -> void:
	if _failures.is_empty():
		print("ALL PASSED (%d tests)" % _passed_tests)
		quit(0)
	else:
		printerr("FAILED (%d failures, %d passed):" % [_failures.size(), _passed_tests])
		for failure: String in _failures:
			printerr("  - %s" % failure)
		quit(1)


func _run_case(test_name: String, fn: Callable) -> void:
	var before_failures: int = _failures.size()
	await fn.call()
	if _failures.size() == before_failures:
		_passed_tests += 1
		print("[PASS] %s" % test_name)
	else:
		printerr("[FAIL] %s" % test_name)


func _record_failure(context: String, message: String) -> void:
	_failures.append("%s: %s" % [context, message])


func _expect(condition: bool, context: String, message: String) -> bool:
	if not condition:
		_record_failure(context, message)
		return false
	return true


func _expect_approx(actual: float, expected: float, tolerance: float, context: String, label: String) -> bool:
	if not is_finite(actual) or absf(actual - expected) > tolerance:
		_record_failure(
			context,
			"%s expected %.4f +/- %.4f, got %.4f" % [label, expected, tolerance, actual]
		)
		return false
	return true


func _make_straight_curve(length: float, point_count: int = 2) -> Curve3D:
	var c: Curve3D = Curve3D.new()
	var count: int = maxi(2, point_count)
	for i: int in range(count):
		var z: float = length * (float(i) / float(count - 1))
		c.add_point(Vector3(0.0, 0.0, z))
	return c


func _make_uniform_widths(count: int, value: float) -> PackedFloat32Array:
	var w: PackedFloat32Array = PackedFloat32Array()
	w.resize(count)
	for i: int in range(count):
		w[i] = value
	return w


func _make_circular_moat_curve(radius: float, segments: int) -> Curve3D:
	var c: Curve3D = Curve3D.new()
	var delta: float = TAU / float(segments)
	var handle_len: float = (4.0 / 3.0) * tan(delta * 0.25) * radius
	var first_pos: Vector3 = Vector3(radius, 0.0, 0.0)
	var first_tangent: Vector3 = Vector3(0.0, 0.0, 1.0)

	for i: int in range(segments + 1):
		var pos: Vector3
		var tangent: Vector3
		if i == 0 or i == segments:
			pos = first_pos
			tangent = first_tangent
		else:
			var angle: float = delta * float(i)
			pos = Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)
			tangent = Vector3(-sin(angle), 0.0, cos(angle))
		var pt_in: Vector3 = Vector3.ZERO if i == 0 else -tangent * handle_len
		var pt_out: Vector3 = Vector3.ZERO if i == segments else tangent * handle_len
		c.add_point(pos, pt_in, pt_out)
	return c


func _validate_mesh_buffers(
	mesh: Mesh,
	context: String,
	expected_rows: int = -1,
	expected_columns: int = -1
) -> Dictionary:
	var result: Dictionary = {}
	if not _expect(mesh is ArrayMesh, context, "mesh must be a non-null ArrayMesh"):
		return result
	var array_mesh: ArrayMesh = mesh as ArrayMesh
	if not _expect(array_mesh.get_surface_count() == 1, context, "expected exactly 1 surface"):
		return result

	var arrays: Array = array_mesh.surface_get_arrays(0)
	var verts_var: Variant = arrays[Mesh.ARRAY_VERTEX]
	var normals_var: Variant = arrays[Mesh.ARRAY_NORMAL]
	var uvs_var: Variant = arrays[Mesh.ARRAY_TEX_UV]
	var indices_var: Variant = arrays[Mesh.ARRAY_INDEX]

	if not _expect(verts_var is PackedVector3Array, context, "missing vertex array"):
		return result
	if not _expect(normals_var is PackedVector3Array, context, "missing normal array"):
		return result
	if not _expect(uvs_var is PackedVector2Array, context, "missing UV array"):
		return result
	if not _expect(indices_var is PackedInt32Array, context, "missing index array"):
		return result

	var verts: PackedVector3Array = verts_var as PackedVector3Array
	var normals: PackedVector3Array = normals_var as PackedVector3Array
	var uvs: PackedVector2Array = uvs_var as PackedVector2Array
	var indices: PackedInt32Array = indices_var as PackedInt32Array

	_expect(verts.size() > 0, context, "vertex array must be non-empty")
	_expect(normals.size() == verts.size(), context, "normal count must match vertex count")
	_expect(uvs.size() == verts.size(), context, "UV count must match vertex count")
	_expect(indices.size() > 0 and indices.size() % 3 == 0, context, "index count must be positive multiple of 3")

	if expected_rows > 0 and expected_columns > 0:
		var expected_verts: int = expected_rows * (expected_columns + 1)
		var expected_indices: int = (expected_rows - 1) * expected_columns * 6
		_expect(
			verts.size() == expected_verts,
			context,
			"expected %d vertices, got %d" % [expected_verts, verts.size()]
		)
		_expect(
			indices.size() == expected_indices,
			context,
			"expected %d indices, got %d" % [expected_indices, indices.size()]
		)

	for i: int in range(verts.size()):
		if not verts[i].is_finite():
			_record_failure(context, "non-finite vertex at index %d" % i)
			break
		if not normals[i].is_finite() or normals[i].y <= 0.5:
			_record_failure(context, "invalid normal %s at index %d" % [str(normals[i]), i])
			break
		if not uvs[i].is_finite():
			_record_failure(context, "non-finite UV at index %d" % i)
			break

	var vert_count: int = verts.size()
	for i: int in range(indices.size()):
		var idx: int = indices[i]
		if idx < 0 or idx >= vert_count:
			_record_failure(context, "index %d out of bounds [0, %d)" % [idx, vert_count])
			break

	result["verts"] = verts
	result["normals"] = normals
	result["uvs"] = uvs
	result["indices"] = indices
	return result


func _cleanup_node(node: Node) -> void:
	if node == null:
		return
	if node.is_inside_tree():
		node.get_parent().remove_child(node)
	node.free()


func _test_missing_builder_guard() -> void:
	var ctx: String = "missing_builder_guard"
	var river: RiverType = RiverType.new()
	river.curve = _make_straight_curve(20.0)
	river.half_widths = _make_uniform_widths(2, 4.0)
	root.add_child(river)
	_expect(river.mesh == null, ctx, "mesh should remain null cleanly when native builder is unavailable")
	_cleanup_node(river)


func _test_pre_ready_no_generation() -> void:
	var ctx: String = "pre_ready_no_generation"
	var river: RiverType = RiverType.new()
	var c: Curve3D = _make_straight_curve(30.0, 3)
	var mat: StandardMaterial3D = StandardMaterial3D.new()

	river.curve = c
	river.half_widths = _make_uniform_widths(3, 5.0)
	river.length_divisions = 3
	river.width_divisions = 5
	river.material_override = mat

	_expect(river.mesh == null, ctx, "mesh must not generate before _ready()")
	_expect(river.get_build_count() == 0, ctx, "build_count must be 0 before _ready()")
	_expect(c.changed.get_connections().is_empty(), ctx, "curve.changed must not connect before entering tree")

	# Mutate curve and call rebuild() before _ready(): still must not generate.
	c.set_point_position(2, Vector3(0.0, 0.0, 35.0))
	river.rebuild()
	_expect(river.mesh == null, ctx, "mesh must remain null when mutated before _ready()")
	_expect(river.get_build_count() == 0, ctx, "build_count must remain 0 before _ready()")

	root.add_child(river)
	_expect(river.get_build_count() == 1, ctx, "mounting should trigger exactly 1 initial build")
	_expect(river.material_override == mat, ctx, "material_override must be preserved on mount")
	_expect(not c.changed.get_connections().is_empty(), ctx, "curve.changed must connect after entering tree")

	# 35m / 5m = 7 steps; rows = 7 * 3 + 1 = 22
	_validate_mesh_buffers(river.mesh, ctx, 22, 5)

	_cleanup_node(river)
	_expect(c.changed.get_connections().is_empty(), ctx, "curve.changed must disconnect on tree exit")


func _test_late_assignment_and_coalescing() -> void:
	var ctx: String = "late_assignment_and_coalescing"
	var river: RiverType = RiverType.new()
	root.add_child(river)

	_expect(river.mesh == null, ctx, "empty river should have null mesh after _ready()")
	var builds_before: int = river.get_build_count()

	var c: Curve3D = _make_straight_curve(40.0, 3)
	var mat: StandardMaterial3D = StandardMaterial3D.new()

	# Multiple mutations in the same frame must coalesce into a single deferred rebuild.
	river.material_override = mat
	river.curve = c
	river.half_widths = _make_uniform_widths(3, 4.0)
	river.length_divisions = 4
	river.width_divisions = 6
	c.set_point_position(2, Vector3(0.0, 0.0, 44.0))

	_expect(
		river.get_build_count() == builds_before,
		ctx,
		"post-ready mutations should defer and coalesce rather than rebuild synchronously"
	)

	await process_frame

	_expect(
		river.get_build_count() == builds_before + 1,
		ctx,
		"expected 1 coalesced rebuild, got %d" % (river.get_build_count() - builds_before)
	)
	_expect(river.material_override == mat, ctx, "material_override must be preserved across late assignment")

	# 44m / 4m = 11 steps; rows = 11 * 4 + 1 = 45
	var data: Dictionary = _validate_mesh_buffers(river.mesh, ctx, 45, 6)
	if not data.is_empty():
		var aabb: AABB = river.mesh.get_aabb()
		_expect_approx(aabb.size.z, 44.0, 0.1, ctx, "late-assigned length")
		_expect_approx(aabb.size.x, 8.0, 0.1, ctx, "late-assigned width")

	_cleanup_node(river)
	_expect(c.changed.get_connections().is_empty(), ctx, "curve.changed must disconnect after cleanup")


func _test_live_edits_and_immutability() -> void:
	var ctx: String = "live_edits_and_immutability"
	var river: RiverType = RiverType.new()
	var curve_a: Curve3D = _make_straight_curve(20.0, 2)
	var authored_widths: PackedFloat32Array = PackedFloat32Array([3.0, 5.0])
	var mat: StandardMaterial3D = StandardMaterial3D.new()

	river.curve = curve_a
	river.half_widths = authored_widths
	river.length_divisions = 3
	river.width_divisions = 5
	river.material_override = mat
	root.add_child(river)

	_validate_mesh_buffers(river.mesh, ctx)

	# In-place curve edit via curve.changed.
	var builds_before: int = river.get_build_count()
	curve_a.set_point_position(1, Vector3(0.0, 0.0, 40.0))
	curve_a.set_point_out(0, Vector3(2.0, 0.0, 10.0))
	await process_frame

	_expect(river.get_build_count() == builds_before + 1, ctx, "curve.changed edits should coalesce into 1 rebuild")
	var edited_data: Dictionary = _validate_mesh_buffers(river.mesh, ctx)
	if river.mesh != null:
		_expect(river.mesh.get_aabb().size.z > 39.5, ctx, "mesh should reflect extended curve")

	# Verify authored data was never mutated.
	_expect(river.half_widths.size() == 2, ctx, "authored half_widths length must not be mutated")
	_expect_approx(river.half_widths[0], 3.0, 1.0e-5, ctx, "authored half_widths[0]")
	_expect_approx(river.half_widths[1], 5.0, 1.0e-5, ctx, "authored half_widths[1]")
	_expect(curve_a.point_count == 2, ctx, "authored curve point_count must not be mutated")
	_expect(river.length_divisions == 3, ctx, "authored length_divisions must not be mutated")
	_expect(river.width_divisions == 5, ctx, "authored width_divisions must not be mutated")
	_expect(river.material_override == mat, ctx, "material_override must remain intact")

	# Width and subdivision edits.
	river.half_widths = PackedFloat32Array([6.0, 8.0])
	river.width_divisions = 8
	await process_frame
	var resized_data: Dictionary = _validate_mesh_buffers(river.mesh, ctx)
	if not edited_data.is_empty() and not resized_data.is_empty():
		var prev_verts: PackedVector3Array = edited_data["verts"] as PackedVector3Array
		var new_verts: PackedVector3Array = resized_data["verts"] as PackedVector3Array
		_expect(new_verts.size() != prev_verts.size(), ctx, "width_divisions change should update mesh geometry")
	if river.mesh != null:
		_expect(river.mesh.get_aabb().size.x >= 15.5, ctx, "mesh width should reflect updated half_widths")

	# Swap curve to curve_b: old curve_a must be disconnected.
	var curve_b: Curve3D = _make_straight_curve(25.0, 2)
	river.curve = curve_b
	await process_frame
	_expect(curve_a.changed.get_connections().is_empty(), ctx, "swapped-out curve must disconnect changed signal")

	var builds_after_swap: int = river.get_build_count()
	curve_a.set_point_position(1, Vector3(0.0, 0.0, 99.0))
	await process_frame
	_expect(river.get_build_count() == builds_after_swap, ctx, "mutating disconnected old curve must not trigger rebuild")

	# Mutating active curve_b must trigger rebuild.
	curve_b.set_point_position(1, Vector3(0.0, 0.0, 50.0))
	await process_frame
	_expect(river.get_build_count() == builds_after_swap + 1, ctx, "mutating active curve_b must trigger rebuild")

	# Clearing curve must clear mesh and disconnect signal.
	river.curve = null
	await process_frame
	_expect(river.mesh == null, ctx, "setting curve = null must clear mesh")
	_expect(curve_b.changed.get_connections().is_empty(), ctx, "clearing curve must disconnect changed signal")

	_cleanup_node(river)


func _test_distance_width_interpolation() -> void:
	var ctx: String = "distance_width_interpolation"
	# Non-uniformly spaced control points: p1 is at z=10 (9.09% of length), not z=55 (50%).
	var c: Curve3D = Curve3D.new()
	c.add_point(Vector3(0.0, 0.0, 0.0))
	c.add_point(Vector3(0.0, 0.0, 10.0))
	c.add_point(Vector3(0.0, 0.0, 110.0))

	var river: RiverType = RiverType.new()
	river.curve = c
	river.half_widths = PackedFloat32Array([2.0, 10.0, 10.0])
	river.length_divisions = 4
	river.width_divisions = 2
	root.add_child(river)

	var data: Dictionary = _validate_mesh_buffers(river.mesh, ctx)
	if not data.is_empty():
		var verts: PackedVector3Array = data["verts"] as PackedVector3Array
		var max_x_start: float = 0.0
		var max_x_z5: float = 0.0
		var max_x_z55: float = 0.0
		var max_x_end: float = 0.0
		var found_z5: bool = false
		var found_z55: bool = false

		for v: Vector3 in verts:
			var abs_x: float = absf(v.x)
			if absf(v.z) < 0.05:
				max_x_start = maxf(max_x_start, abs_x)
			elif absf(v.z - 5.0) < 1.5:
				found_z5 = true
				max_x_z5 = maxf(max_x_z5, abs_x)
			elif absf(v.z - 55.0) < 2.0:
				found_z55 = true
				max_x_z55 = maxf(max_x_z55, abs_x)
			elif absf(v.z - 110.0) < 0.05:
				max_x_end = maxf(max_x_end, abs_x)

		_expect_approx(max_x_start, 2.0, 0.05, ctx, "half-width at z=0")
		_expect(found_z5, ctx, "expected samples near z=5")
		if found_z5:
			# At z in [3.5, 6.5], linear interpolation between 2.0 (z=0) and 10.0 (z=10) is in [4.8, 7.2].
			_expect_approx(max_x_z5, 6.0, 1.3, ctx, "distance-interpolated half-width near z=5")
		_expect(found_z55, ctx, "expected samples near z=55")
		if found_z55:
			# Index-based interpolation would wrongly give ~6.0 here; distance-based gives 10.0.
			_expect_approx(max_x_z55, 10.0, 0.05, ctx, "distance-interpolated half-width at z=55")
		_expect_approx(max_x_end, 10.0, 0.05, ctx, "half-width at z=110")

	_cleanup_node(river)


func _test_invalid_widths_and_inputs() -> void:
	var ctx: String = "invalid_widths_and_inputs"
	var river: RiverType = RiverType.new()
	var valid_curve: Curve3D = _make_straight_curve(30.0, 3)
	var valid_widths: PackedFloat32Array = _make_uniform_widths(3, 5.0)
	var mat: StandardMaterial3D = StandardMaterial3D.new()

	river.curve = valid_curve
	river.half_widths = valid_widths
	river.material_override = mat
	root.add_child(river)
	_expect(river.mesh != null, ctx, "initial valid river should build a mesh")

	var invalid_cases: Array[Dictionary] = [
		{"name": "empty", "widths": PackedFloat32Array()},
		{"name": "too_short", "widths": PackedFloat32Array([5.0, 5.0])},
		{"name": "too_long", "widths": PackedFloat32Array([5.0, 5.0, 5.0, 5.0])},
		{"name": "zero", "widths": PackedFloat32Array([5.0, 0.0, 5.0])},
		{"name": "negative", "widths": PackedFloat32Array([5.0, -2.5, 5.0])},
		{"name": "nan", "widths": PackedFloat32Array([5.0, NAN, 5.0])},
		{"name": "inf", "widths": PackedFloat32Array([5.0, INF, 5.0])},
	]

	for entry: Dictionary in invalid_cases:
		var case_name: String = entry["name"] as String
		var bad_widths: PackedFloat32Array = entry["widths"] as PackedFloat32Array
		var expected_size: int = bad_widths.size()
		river.half_widths = bad_widths
		await process_frame
		_expect(river.mesh == null, ctx, "invalid widths (%s) must clear mesh to null" % case_name)
		_expect(river.half_widths.size() == expected_size, ctx, "invalid widths (%s) must not be mutated" % case_name)
		_expect(river.material_override == mat, ctx, "material_override must survive invalid widths (%s)" % case_name)

	# Degenerate curves: 0 points, 1 point, and zero-length 2-point curve.
	var empty_curve: Curve3D = Curve3D.new()
	river.curve = empty_curve
	river.half_widths = PackedFloat32Array()
	await process_frame
	_expect(river.mesh == null, ctx, "0-point curve must produce null mesh")

	var one_point_curve: Curve3D = Curve3D.new()
	one_point_curve.add_point(Vector3.ZERO)
	river.curve = one_point_curve
	river.half_widths = PackedFloat32Array([4.0])
	await process_frame
	_expect(river.mesh == null, ctx, "1-point curve must produce null mesh")

	var zero_len_curve: Curve3D = Curve3D.new()
	zero_len_curve.add_point(Vector3(1.0, 2.0, 3.0))
	zero_len_curve.add_point(Vector3(1.0, 2.0, 3.0))
	river.curve = zero_len_curve
	river.half_widths = PackedFloat32Array([4.0, 4.0])
	await process_frame
	_expect(river.mesh == null, ctx, "zero-length curve must produce null mesh")

	# Recovery back to valid inputs.
	river.curve = valid_curve
	river.half_widths = valid_widths
	await process_frame
	_validate_mesh_buffers(river.mesh, ctx)
	_expect(river.material_override == mat, ctx, "material_override must survive recovery")

	root.remove_child(river)
	valid_curve.set_point_position(0, Vector3(0, 12, 0))
	root.add_child(river)
	await process_frame
	_expect(river.mesh != null and river.mesh.get_aabb().end.y >= 12.0, ctx, "remount must reflect detached edits")

	_cleanup_node(river)


func _test_allocation_bounds() -> void:
	var ctx: String = "allocation_bounds"
	var river: RiverType = RiverType.new()
	river.curve = _make_straight_curve(1000.0, 2)
	river.half_widths = PackedFloat32Array([0.001, 0.001])
	river.length_divisions = 1000
	river.width_divisions = 1000
	root.add_child(river)

	var data: Dictionary = _validate_mesh_buffers(river.mesh, ctx)
	if not data.is_empty():
		var verts: PackedVector3Array = data["verts"] as PackedVector3Array
		_expect(
			verts.size() <= RiverType.MAX_VERTICES,
			ctx,
			"vertex count %d exceeded MAX_VERTICES %d" % [verts.size(), RiverType.MAX_VERTICES]
		)

	# Authored values must remain untouched despite internal clamping.
	_expect(river.length_divisions == 1000, ctx, "authored length_divisions must not be mutated by bounds")
	_expect(river.width_divisions == 1000, ctx, "authored width_divisions must not be mutated by bounds")
	_expect_approx(river.half_widths[0], 0.001, 1.0e-7, ctx, "authored half_widths[0] must not be mutated")

	_cleanup_node(river)


static func _worker_instantiate_scene(packed: PackedScene) -> Node:
	return packed.instantiate()


func _test_worker_thread_packed_scene() -> void:
	var ctx: String = "worker_thread_packed_scene"

	# Build a PackedScene containing a RiverforgeRiver that has never entered the tree
	# (so packed mesh == null and every instance must generate on main-thread mount).
	var template_root: Node3D = Node3D.new()
	template_root.name = "RiverSceneRoot"
	var shared_curve: Curve3D = _make_straight_curve(60.0, 4)
	var shared_mat: StandardMaterial3D = StandardMaterial3D.new()

	var template_river: RiverType = RiverType.new()
	template_river.name = "River"
	template_river.curve = shared_curve
	template_river.half_widths = _make_uniform_widths(4, 6.0)
	template_river.length_divisions = 3
	template_river.width_divisions = 5
	template_river.material_override = shared_mat
	template_root.add_child(template_river)
	template_river.owner = template_root

	_expect(template_river.mesh == null, ctx, "template river must not generate before packing")
	_expect(template_river.get_build_count() == 0, ctx, "template build_count must be 0")

	var packed: PackedScene = PackedScene.new()
	var pack_err: Error = packed.pack(template_root)
	template_root.free()
	if not _expect(pack_err == OK, ctx, "PackedScene.pack() failed with error %d" % int(pack_err)):
		return

	# 60m / 6m = 10 steps; rows = 10 * 3 + 1 = 31
	const EXPECTED_ROWS: int = 31
	const EXPECTED_COLS: int = 5
	const ROUNDS: int = 6
	const WORKERS_PER_ROUND: int = 4

	for round_idx: int in range(ROUNDS):
		var threads: Array[Thread] = []
		var started_ok: bool = true
		for worker_idx: int in range(WORKERS_PER_ROUND):
			var thread: Thread = Thread.new()
			var start_err: Error = thread.start(_worker_instantiate_scene.bind(packed))
			if not _expect(start_err == OK, ctx, "Thread.start failed on round %d worker %d" % [round_idx, worker_idx]):
				started_ok = false
				break
			threads.append(thread)

		var instances: Array[Node3D] = []
		for thread: Thread in threads:
			var inst_var: Variant = thread.wait_to_finish()
			if _expect(inst_var is Node3D, ctx, "worker thread must return Node3D instance"):
				instances.append(inst_var as Node3D)

		if not started_ok:
			for inst: Node3D in instances:
				inst.free()
			return

		# Verify worker instantiation performed zero mesh generation, then mount on main thread.
		for inst: Node3D in instances:
			var child_node: Node = inst.get_node_or_null("River")
			if not _expect(child_node is RiverType, ctx, "instantiated scene missing River child"):
				continue
			var river: RiverType = child_node as RiverType
			_expect(river.mesh == null, ctx, "worker-instantiated river must not generate mesh off main thread")
			_expect(river.get_build_count() == 0, ctx, "worker-instantiated build_count must be 0 before mount")

			root.add_child(inst)
			_expect(river.get_build_count() == 1, ctx, "main-thread mount must build once")
			_expect(river.material_override == shared_mat, ctx, "packed material_override must be preserved")
			_validate_mesh_buffers(river.mesh, ctx, EXPECTED_ROWS, EXPECTED_COLS)

		await process_frame

		# Unload all instances cleanly on main thread via queue_free().
		for inst: Node3D in instances:
			inst.queue_free()

		await process_frame

		for inst: Node3D in instances:
			_expect(not is_instance_valid(inst), ctx, "unloaded scene instance must be freed on main thread")

	_expect(
		shared_curve.changed.get_connections().is_empty(),
		ctx,
		"shared packed Curve3D must have zero leaked changed connections after all unloads"
	)


func _test_circular_moat_17_points() -> void:
	var ctx: String = "circular_moat_17_points"
	const RADIUS: float = 171.0
	const SEGMENTS: int = 16
	const HALF_WIDTH: float = 43.0

	var moat_curve: Curve3D = _make_circular_moat_curve(RADIUS, SEGMENTS)
	var moat_widths: PackedFloat32Array = _make_uniform_widths(SEGMENTS + 1, HALF_WIDTH)
	var mat: StandardMaterial3D = StandardMaterial3D.new()

	_expect(moat_curve.point_count == 17, ctx, "moat curve must have 17 control points")
	_expect(
		moat_curve.get_point_position(0).is_equal_approx(moat_curve.get_point_position(16)),
		ctx,
		"moat curve must have explicit duplicate endpoint"
	)

	var baked_length: float = moat_curve.get_baked_length()
	var expected_circumference: float = TAU * RADIUS
	_expect_approx(baked_length, expected_circumference, expected_circumference * 0.01, ctx, "moat circumference")

	var expected_steps: int = maxi(1, int(roundf(baked_length / HALF_WIDTH)))
	var expected_rows: int = expected_steps * 3 + 1

	var river: RiverType = RiverType.new()
	river.curve = moat_curve
	river.half_widths = moat_widths
	river.length_divisions = 3
	river.width_divisions = 5
	river.material_override = mat
	root.add_child(river)

	_expect(river.material_override == mat, ctx, "moat material_override must be preserved")
	var data: Dictionary = _validate_mesh_buffers(river.mesh, ctx, expected_rows, 5)
	if not data.is_empty():
		var verts: PackedVector3Array = data["verts"] as PackedVector3Array
		var normals: PackedVector3Array = data["normals"] as PackedVector3Array
		var uvs: PackedVector2Array = data["uvs"] as PackedVector2Array

		var verts_per_row: int = river.width_divisions + 1
		var last_row_offset: int = (expected_rows - 1) * verts_per_row

		# Closed-loop seam: first and last rows match in 3D position and normal, with distinct V coordinates.
		for col: int in range(verts_per_row):
			var v0: Vector3 = verts[col]
			var v1: Vector3 = verts[last_row_offset + col]
			_expect(
				v0.distance_to(v1) < 1.0e-3,
				ctx,
				"closed moat seam position mismatch at col %d: %s vs %s" % [col, str(v0), str(v1)]
			)
			var n0: Vector3 = normals[col]
			var n1: Vector3 = normals[last_row_offset + col]
			_expect(
				n0.distance_to(n1) < 1.0e-3,
				ctx,
				"closed moat seam normal mismatch at col %d" % col
			)
			_expect_approx(uvs[col].y, 0.0, 1.0e-3, ctx, "seam start UV.y col %d" % col)
			_expect_approx(uvs[last_row_offset + col].y, float(expected_steps), 1.0e-2, ctx, "seam end UV.y col %d" % col)

		# Verify annular band radii: inner ~128m, outer ~214m, flat on Y=0.
		var min_r: float = INF
		var max_r: float = 0.0
		for v: Vector3 in verts:
			var r: float = Vector2(v.x, v.z).length()
			min_r = minf(min_r, r)
			max_r = maxf(max_r, r)
			if absf(v.y) > 0.05:
				_record_failure(ctx, "moat vertex deviated from Y=0: %s" % str(v))
				break

		_expect_approx(min_r, RADIUS - HALF_WIDTH, 1.5, ctx, "moat inner radius")
		_expect_approx(max_r, RADIUS + HALF_WIDTH, 1.5, ctx, "moat outer radius")

		var aabb: AABB = river.mesh.get_aabb()
		var expected_outer_diameter: float = (RADIUS + HALF_WIDTH) * 2.0
		_expect_approx(aabb.size.x, expected_outer_diameter, 3.0, ctx, "moat AABB width X")
		_expect_approx(aabb.size.z, expected_outer_diameter, 3.0, ctx, "moat AABB width Z")
		_expect(aabb.size.y < 0.1, ctx, "moat AABB Y size should be near zero")

	# Verify closed-loop distance-based width variation works cleanly without mutating authored data.
	var varied_widths: PackedFloat32Array = _make_uniform_widths(SEGMENTS + 1, HALF_WIDTH)
	varied_widths[8] = 60.0
	river.half_widths = varied_widths
	await process_frame
	_validate_mesh_buffers(river.mesh, ctx)
	_expect_approx(river.half_widths[8], 60.0, 1.0e-5, ctx, "varied moat authored width preserved")
	if river.mesh != null:
		_expect(river.mesh.get_aabb().size.x > (RADIUS + HALF_WIDTH) * 2.0 + 10.0, ctx, "varied moat should widen on opposite side")

	_cleanup_node(river)
	_expect(moat_curve.changed.get_connections().is_empty(), ctx, "moat curve.changed must disconnect on unload")


func _test_mounted_loop() -> void:
	var ctx := "mounted_scene_and_closed_curve"
	var river := RiverType.new()
	var path := _make_circular_moat_curve(20.0, 8)
	path.set_point_in(0, path.get_point_in(8))
	path.remove_point(8)
	path.closed = true
	river.curve = path
	river.half_widths = PackedFloat32Array([1, 2, 3, 2, 1, 2, 3, 2])
	root.add_child(river)
	var scene := PackedScene.new()
	_expect(scene.pack(river) == OK, ctx, "pack mounted loop")
	var copy := scene.instantiate() as RiverType
	_expect(copy.mesh == null, ctx, "generated mesh was serialized")
	_expect(copy.curve.closed and copy.curve.point_count == 8, ctx, "authored closed curve changed")
	root.add_child(copy)
	var buffers := _validate_mesh_buffers(copy.mesh, ctx)
	if not buffers.is_empty():
		var verts: PackedVector3Array = buffers["verts"]
		var stride := copy.width_divisions + 1
		for i in stride:
			_expect(verts[i].is_equal_approx(verts[verts.size() - stride + i]), ctx, "loop seam")
		_expect_approx(verts[0].distance_to(verts[stride - 1]), 2.0, 0.01, ctx, "first width")
	_cleanup_node(copy)
	_cleanup_node(river)


func _test_flow_atlas() -> void:
	var ctx := "flow_atlas_and_materials"
	var template := ShaderMaterial.new()
	template.shader = load("res://addons/riverforge/water.gdshader")
	template.set_shader_parameter("i_curve_steps", 99.0)
	var texture := ImageTexture.create_from_image(Image.create(8, 8, false, Image.FORMAT_RGBA8))
	var path := Curve3D.new()
	path.add_point(Vector3.ZERO)
	path.add_point(Vector3.FORWARD * 12.0)
	var river := RiverType.new()
	river.curve = path
	river.half_widths = PackedFloat32Array([2.0, 2.0])
	river.river_material = template
	river.flow_map = texture
	river.baked_steps = 5
	river.width_divisions = 2
	river.length_divisions = 3
	root.add_child(river)
	var other := RiverType.new()
	other.curve = path
	other.half_widths = river.half_widths
	other.river_material = template
	root.add_child(other)
	if not _expect(river.mesh != null and other.mesh != null, ctx, "native builders returned meshes"):
		_cleanup_node(river)
		_cleanup_node(other)
		return
	var local := river.mesh.surface_get_material(0) as ShaderMaterial
	var plain := other.mesh.surface_get_material(0) as ShaderMaterial
	_expect(local != plain and template != local, ctx, "shared material was reused")
	_expect(template.get_shader_parameter("i_curve_steps") == 99.0, ctx, "template was mutated")
	_expect(local.get_shader_parameter("i_curve_steps") == 5.0, ctx, "baked steps ignored")
	_expect(plain.get_shader_parameter("i_curve_steps") == 6.0, ctx, "automatic step count changed")
	_expect(local.get_shader_parameter("i_uv2_sides") == 3, ctx, "atlas side")
	_expect(local.get_shader_parameter("i_flowmap") == texture, ctx, "missing flow map")
	_expect(local.get_shader_parameter("i_valid_flowmap") == true, ctx, "map disabled")
	_expect(plain.get_shader_parameter("i_valid_flowmap") == false, ctx, "unmapped river uses atlas")
	for surface: Mesh in [other.mesh, river.mesh]:
		var arrays := surface.surface_get_arrays(0)
		var tangents: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT]
		_expect(tangents.size() == surface.surface_get_array_len(0) * 4, ctx, "missing tangent frame")
		if tangents.size() >= 4:
			var tangent := Vector3(tangents[0], tangents[1], tangents[2])
			_expect(tangent.dot(Vector3.LEFT) > 0.99, ctx, "tangent must follow increasing U")
			_expect((Vector3.UP.cross(tangent) * tangents[3]).dot(Vector3.BACK) > 0.99, ctx, "binormal must match PlaneMesh")
	var data := river.mesh.surface_get_arrays(0)
	var atlas: PackedVector2Array = data[Mesh.ARRAY_TEX_UV2]
	var uv: PackedVector2Array = data[Mesh.ARRAY_TEX_UV]
	var indices: PackedInt32Array = data[Mesh.ARRAY_INDEX]
	_expect(indices.size() == 5 * 3 * 2 * 6, ctx, "unexpected triangle count")
	for i in range(0, indices.size(), 3):
		var step := floori((uv[indices[i]].y + uv[indices[i+1]].y + uv[indices[i+2]].y) / 3.0)
		var cell := Vector2(floori(float(step) / 3.0), step % 3)
		for j in 3:
			var idx := indices[i+j]
			var expected := (cell + Vector2(uv[idx].x, uv[idx].y - step)) / 3.0
			_expect(atlas[idx].distance_to(expected) < 0.001, ctx, "triangle crosses flow tiles")
	river.flow_map = null
	await process_frame
	_expect(river.mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV2] == null, ctx, "stale atlas")
	_expect(river.mesh.surface_get_material(0).get_shader_parameter("i_valid_flowmap") == false, ctx, "stale material")
	_cleanup_node(other)
	_cleanup_node(river)

func _test_basin() -> void:
	const CASE := "joined_basin"
	var basin := preload("res://addons/riverforge/basin.gd").new()
	basin.channels = PackedVector3Array([Vector3(0, 2, -8), Vector3(90, 1, 6)])
	var template := ShaderMaterial.new()
	template.shader = preload("res://addons/riverforge/lava.gdshader")
	basin.basin_material = template
	_expect(basin.mesh == null, CASE, "Generated before mount")
	root.add_child(basin)
	if not _expect(basin.mesh != null, CASE, "Missing basin mesh"):
		basin.free()
		return
	var surface := basin.mesh.surface_get_material(0) as ShaderMaterial
	_expect(surface != template and surface.get_shader_parameter("i_basin") == true, CASE, "Missing private basin material")
	var arrays := basin.mesh.surface_get_arrays(0)
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var inlet := false
	var outlet := false
	var min_radius := INF
	for i in points.size():
		min_radius = minf(min_radius, points[i].length())
		if points[i].is_equal_approx(Vector3(18, 0, 0)):
			inlet = colors[i].r < 0.01
		if points[i].is_equal_approx(Vector3(0, 0, 16)):
			outlet = colors[i].g > 0.99
	_expect(inlet and outlet, CASE, "Incorrect channel direction or extent")
	_expect_approx(min_radius, 5, 0.001, CASE, "Island radius")
	basin.inner_radius = 0
	await process_frame
	_expect(basin.mesh.get_faces().has(Vector3.ZERO), CASE, "Disk center missing")
	basin.free()

func _test_connected_ribbon() -> void:
	const CASE := "connected_ribbon"
	var basin := preload("res://addons/riverforge/basin.gd").new()
	var river := RiverType.new()
	river.curve = Curve3D.new()
	river.curve.add_point(Vector3(0, 0, 0))
	river.curve.add_point(Vector3(6, 0, 1))
	river.curve.add_point(Vector3(16, 0, 1))
	river.position = Vector3(-24, 0, 0)
	river.half_widths = PackedFloat32Array([1.4, 1.2, 1.0])
	root.add_child(river)
	root.add_child(basin)
	var link := basin.snapshot_river(river)
	if _expect(not link.is_empty(), CASE, "Failed to derive mouth from transformed river"):
		var port: Vector3 = link.port
		_expect(port.z < 0, CASE, "Wrong end selected")
		basin.connections = [link]
		await process_frame
		if _expect(basin.mesh != null, CASE, "Missing joined mesh"):
			var data := basin.mesh.surface_get_arrays(0)
			var points: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
			var velocity: PackedVector2Array = data[Mesh.ARRAY_TEX_UV2]
			var indices: PackedInt32Array = data[Mesh.ARRAY_INDEX]
			var seam := {}
			for offset in range(0, indices.size(), 3):
				for j in 3:
					var u := indices[offset + j]
					var v := indices[offset + (j + 1) % 3]
					if absf(points[u].length() - 10) > 0.001 or absf(points[v].length() - 10) > 0.001:
						continue
					if absf(wrapf(atan2(points[u].z, points[u].x) - deg_to_rad(port.x), -PI, PI)) > asin(port.y / 10.0) + 0.00001:
						continue
					var key := Vector2i(mini(u, v), maxi(u, v))
					seam[key] = int(seam.get(key, 0)) + 1
			_expect(seam.values().count(2) == 12, CASE, "Expected 12 welded edges across curved river mouth")
			_expect(velocity[-7].x > 0.9, CASE, "Incoming current should follow the river")
			_expect(basin.mesh.get_aabb().position.x < -23.9, CASE, "Lost the far end")
			_expect(basin.mesh.get_surface_count() == 1, CASE, "Separate surfaces at join")
	river.position.y = 1
	_expect(basin.snapshot_river(river).is_empty(), CASE, "Accepted mismatched elevations")
	river.free()
	basin.free()

func _test_live_connection() -> void:
	const CASE := "live_connection"
	var scene := Node3D.new()
	var basin := preload("res://addons/riverforge/basin.gd").new()
	basin.name = "Moat"
	scene.add_child(basin)
	basin.owner = scene
	var source := RiverType.new()
	source.name = "Inlet"
	scene.add_child(source)
	source.owner = scene
	source.curve = Curve3D.new()
	source.curve.add_point(Vector3(24, 0, 0))
	source.curve.add_point(Vector3(8, 0, 0))
	source.half_widths = PackedFloat32Array([1, 1])
	basin.connections = [{"source": NodePath("../Inlet")}]
	root.add_child(scene)
	for i in 3: await process_frame
	_expect(source.mesh == null and basin.mesh.get_aabb().end.x > 23.9, CASE, "Mount order or duplicate geometry")
	source.curve.set_point_position(0, Vector3(30, 0, 0))
	source.half_widths = PackedFloat32Array([2, 2])
	for i in 3: await process_frame
	_expect_approx(basin.mesh.get_aabb().end.x, 30, 0.01, CASE, "Curve edit")
	_expect(basin.mesh.get_faces().has(Vector3(30, 0, 2)), CASE, "Width edit")
	basin.outer_radius = 15
	for i in 2: await process_frame
	_expect_approx(basin.mesh.get_aabb().position.x, -15, 0.01, CASE, "Retrim after radius change")
	source.position.y = 2
	for i in 3: await process_frame
	_expect(basin.mesh != null and source.mesh != null and not basin._get_configuration_warnings().is_empty(), CASE, "Transient invalid edit")
	source.position = Vector3(3, 0, 0)
	for i in 3: await process_frame
	_expect_approx(basin.mesh.get_aabb().end.x, 33, 0.01, CASE, "Transform recovery")
	basin.hide()
	_expect(source.mesh != null, CASE, "Hidden basin orphaned source")
	basin.show()
	source.name = "Renamed"
	for i in 3: await process_frame
	_expect(basin.connections[0].source == NodePath("../Renamed"), CASE, "Rename")
	scene.remove_child(source)
	for i in 3: await process_frame
	_expect_approx(basin.mesh.get_aabb().end.x, 15, 0.01, CASE, "Unloaded mouth")
	scene.add_child(source)
	source.owner = scene
	for i in 3: await process_frame
	_expect_approx(basin.mesh.get_aabb().end.x, 33, 0.01, CASE, "Remounted source")
	var packed := PackedScene.new()
	_expect(packed.pack(scene) == OK, CASE, "Pack scene")
	basin.free()
	_expect(source.mesh != null and source.river_changed.get_connections().is_empty(), CASE, "Delete cleanup")
	scene.free()
	var loaded := packed.instantiate()
	root.add_child(loaded)
	for i in 3: await process_frame
	var restored := loaded.get_node("Moat") as MeshInstance3D
	_expect_approx(restored.mesh.get_aabb().end.x, 33, 0.01, CASE, "Saved live link")
	loaded.free()

func _test_waterfall() -> void:
	const CASE := "waterfall"
	var fall := RiverType.new()
	fall.curve = Curve3D.new()
	for p: Vector3 in [Vector3(0, 6, -9), Vector3(0, 6, 0), Vector3.ZERO, Vector3(0, 0, 9)]:
		fall.curve.add_point(p)
	fall.half_widths = PackedFloat32Array([1, 1, 1, 2])
	fall.waterfall_start = 1
	fall.waterfall_end = 2
	fall.waterfall_enabled = true
	root.add_child(fall)
	if _expect(fall.mesh != null, CASE, "Vertical drop failed"):
		var faces := fall.mesh.get_faces()
		var valid := true
		for i in range(0, faces.size(), 3):
			if (faces[i + 1] - faces[i]).cross(faces[i + 2] - faces[i]).length_squared() < 0.00000001:
				valid = false
		_expect(valid, CASE, "Collapsed triangle")
		_expect(fall.get_child_count(true) == 1 and fall.get_child_count() == 0, CASE, "Missing internal mist")
		fall.curve.set_point_position(2, Vector3(0.003, 0, 0))
		for i in 3: await process_frame
		var mist := fall.get_child(0, true) as GPUParticles3D
		_expect(absf(mist.basis.x.x) > 0.999, CASE, "Mist ignored lip direction")
		fall.curve.set_point_position(2, Vector3(0, 0, 2))
		for i in 3: await process_frame
		var spray := fall.get_child(0, true) as GPUParticles3D
		_expect_approx(spray.position.z, 2, 0.001, CASE, "Mist tracks landing")
		fall.impact_mist = 0
		fall.impact_foam = 0
		for i in 3: await process_frame
		_expect(fall.get_child_count(true) == 0, CASE, "Disabled mist still present")
		var water := fall.mesh.surface_get_material(0) as ShaderMaterial
		_expect(water.get_shader_parameter("i_impact_foam") == 0.0, CASE, "Foam setting")
		var custom := ShaderMaterial.new()
		custom.shader = preload("res://addons/riverforge/lava.gdshader")
		fall.river_material = custom
		await process_frame
		var applied := fall.mesh.surface_get_material(0) as ShaderMaterial
		_expect(applied.shader == custom.shader, CASE, "Custom shader replaced")
		var drop := fall.curve.get_point_position(1).y - fall.curve.get_point_position(2).y
		_expect(is_equal_approx(applied.get_shader_parameter("i_fall_duration"), sqrt(2.0 * drop / 9.81)), CASE, "Lava flight time")
		fall.waterfall_end = 1
		await process_frame
		_expect(fall.mesh == null, CASE, "Invalid span accepted")
		fall.waterfall_enabled = false
		await process_frame
		_expect(fall.mesh != null, CASE, "Did not restore ribbon")
	fall.free()


func _test_link_isolation() -> void:
	const CASE := "link_isolation"
	var scene := Node3D.new()
	var basin := preload("res://addons/riverforge/basin.gd").new()
	basin.name = "Pool"
	scene.add_child(basin)
	basin.owner = scene
	basin.channels = PackedVector3Array([Vector3(90, 1, 6)])
	basin.connections = [{"source": NodePath("../A"), "samples": PackedVector3Array()}, {"source": NodePath("../B")}]
	for id in ["A", "B"]:
		var river := RiverType.new()
		river.name = id
		river.curve = Curve3D.new()
		river.curve.add_point(Vector3(24, 0, 0))
		river.curve.add_point(Vector3(8, 0, 0))
		river.half_widths = PackedFloat32Array([1, 1])
		river.visible = id != "A"
		if id == "B":
			river.position.y = 2
			river.rotation.y = PI
		scene.add_child(river)
		river.owner = scene
	var packed := PackedScene.new()
	_expect(packed.pack(scene) == OK, CASE, "Pack old hidden ribbon")
	scene.free()
	var loaded := packed.instantiate()
	root.add_child(loaded)
	for i in 3: await process_frame
	const BasinType = preload("res://addons/riverforge/basin.gd")
	var pool := loaded.get_node("Pool") as BasinType
	var a := loaded.get_node("A") as MeshInstance3D
	var b := loaded.get_node("B") as MeshInstance3D
	if _expect(pool.mesh != null, CASE, "Invalid link blanked basin on load"):
		_expect(pool.mesh.get_aabb().end.z > 15.9 and pool.mesh.get_aabb().end.x > 23.9, CASE, "Lost channel or valid connection")
		_expect(a.visible and a.mesh == null and b.mesh != null, CASE, "Wrong source suppressed")
		b.position.y = 0
		for i in 3: await process_frame
		_expect(b.mesh == null and pool.mesh.get_aabb().position.x < -23.9, CASE, "Repaired source did not reconnect")
		b.rotation.y = 0
		for i in 3: await process_frame
		_expect(pool.mesh != null and a.mesh == null and b.mesh != null, CASE, "Mouth conflict broke first link")
		pool.connections = []
		for i in 2: await process_frame
		_expect(a.visible and a.mesh != null, CASE, "Legacy river hidden after disconnect")
	loaded.free()


func _test_waves() -> void:
	var river := RiverType.new()
	river.curve = Curve3D.new()
	river.curve.add_point(Vector3.ZERO)
	river.curve.add_point(Vector3(0, 0, -12))
	river.half_widths = PackedFloat32Array([2, 2])
	river.width_divisions = 4
	river.position = Vector3(40, 3, 12)
	river.rotation.y = PI / 2
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://addons/riverforge/water.gdshader")
	river.river_material = mat
	root.add_child(river)
	var waves := preload("res://addons/riverforge/waves.gd").new()
	river.add_child(waves)
	var center := river.to_global(Vector3(0, 0, -6))
	_expect_approx(waves.sample_surface(center).height, 3, 0.001, "waves", "calm")
	waves.wind = Vector2(12, 0)
	waves.wavelength = 24
	waves._physics_process(0)
	var hit := waves.sample_surface(center)
	_expect_approx(hit.height, 3 - waves.max_height, 0.001, "waves", "world heading")
	_expect(hit.normal.y > 0.95, "waves", "upward normal")
	_expect_approx(waves.sample_surface(river.to_global(Vector3(2, 0, -6))).height, 3, 0.001, "waves", "pinned bank")
	_expect(waves.sample_surface(center + Vector3.BACK * 3).is_empty(), "waves", "outside")
	waves._physics_process(0.5)
	hit = waves.sample_surface(center)
	var speed: float = hit.velocity.y
	waves._physics_process(0.001)
	_expect_approx((waves.sample_surface(center).height - hit.height) / 0.001, speed, 0.002, "waves", "vertical speed")
	river.position.x += 100
	_expect(waves.sample_surface(center).is_empty(), "waves", "move")
	river.free()
	var basin := preload("res://addons/riverforge/basin.gd").new()
	basin.outer_radius = 10
	basin.inner_radius = 3
	root.add_child(basin)
	waves = preload("res://addons/riverforge/waves.gd").new()
	basin.add_child(waves)
	_expect(waves.sample_surface(Vector3.ZERO).is_empty(), "waves", "island")
	_expect(not waves.sample_surface(Vector3(6, 0, 0)).is_empty(), "waves", "annulus")
	basin.free()


func _test_garden() -> void:
	const BasinType = preload("res://addons/riverforge/basin.gd")
	var scene := preload("res://demo/editor_garden.tscn").instantiate()
	root.add_child(scene)
	await process_frame
	var pool := scene.get_node("Moat") as BasinType
	var feeder := scene.get_node("NorthFork") as RiverType
	for child in scene.get_children():
		_expect(child.mesh != null, "garden", "missing surface " + str(child.name))
	pool.connections = [{"source": pool.get_path_to(feeder)}]
	await process_frame
	await process_frame
	_expect(feeder.has_basin() and not feeder.mesh, "garden", "feeder should join the moat")
	var original := pool.mesh
	feeder.curve.set_point_position(0, Vector3(-1, 0, -8))
	await process_frame
	await process_frame
	_expect(feeder.has_basin() and pool.mesh != original and pool.mesh != null, "garden", "moved inlet should stay joined")
	scene.free()


func _test_drawn_lake() -> void:
	const CASE := "drawn_lake"
	const Lake = preload("res://addons/riverforge/lake.gd")
	const Basin = preload("res://addons/riverforge/basin.gd")
	var scene := preload("res://demo/lake.tscn").instantiate()
	var basin := scene.get_node("Lake") as Basin
	var river := scene.get_node("Feeder") as RiverType
	var waves := preload("res://addons/riverforge/waves.gd").new()
	basin.add_child(waves)
	root.add_child(scene)
	for i in 3: await process_frame
	_expect(not Lake.valid(PackedVector2Array([Vector2.ZERO, Vector2.ONE, Vector2.DOWN, Vector2.RIGHT])), CASE, "Crossing edges")
	_expect(river.mesh == null and basin.mesh != null, CASE, "Join feeder")
	_expect(not waves.sample_surface(Vector3(-77, 0, -6)).is_empty(), CASE, "Upstream")
	_expect(not waves.sample_surface(Vector3(-60, 0, -3)).is_empty(), CASE, "Mouth")
	_expect(not waves.sample_surface(Vector3.ZERO).is_empty(), CASE, "Lake center")
	_expect(waves.sample_surface(Vector3(-8, 0, 18)).is_empty(), CASE, "Concave bank")
	var arrays := basin.mesh.surface_get_arrays(0)
	var current: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var inflow := false
	for velocity in current:
		if velocity.x > 0.8:
			inflow = true
	_expect_approx(waves.depth_at(Vector3(0,-2,0)), 2, 0.001, CASE, "Submerged depth")
	_expect(waves.depth_at(Vector3(0,-5,0)) == 0 and waves.depth_at(Vector3(-8,-1,18)) == 0, CASE, "Dry bank and below bottom")
	waves.water_depth = 0
	_expect(waves.depth_at(Vector3(0,-5,0)) == 5, CASE, "Unlimited depth")
	_expect(inflow, CASE, "Downstream velocity")
	var faces := basin.mesh.get_faces()
	for i in range(0, faces.size(), 3):
		if (faces[i+2] - faces[i]).cross(faces[i+1] - faces[i]).y <= 0:
			_expect(false, CASE, "Winding")
			break
	river.curve.set_point_position(2, Vector3(-65, 0, 0))
	for i in 3: await process_frame
	_expect(river.mesh != null and basin.mesh != null, CASE, "Detached fallback")
	river.curve.set_point_position(2, Vector3(-42, 0, 0))
	var reverse := basin.shoreline.duplicate()
	reverse.reverse()
	basin.shoreline = reverse
	for i in 3: await process_frame
	_expect(river.mesh == null and basin.mesh != null, CASE, "Reverse shoreline and rejoin")
	scene.free()


func _test_ocean() -> void:
	const CASE := "ocean"
	var river := RiverType.new()
	river.curve = Curve3D.new()
	river.curve.add_point(Vector3.ZERO)
	river.curve.add_point(Vector3(30, 0, 0))
	river.half_widths = PackedFloat32Array([1, 3])
	river.position.y = 8
	river.scale = Vector3(1, 2, 1)
	var ocean := ShaderMaterial.new()
	ocean.shader = Shader.new()
	ocean.shader.code = "shader_type spatial; uniform float sea_level;"
	ocean.set_shader_parameter("sea_level", 5.0)
	river.ocean_material = ocean
	root.add_child(river)
	for i in 3: await process_frame
	for y in [8, 11]:
		river.position.y = y
		for i in 3: await process_frame
		var vertices: PackedVector3Array = river.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		_expect_approx(river.to_global(vertices[-1]).y, 5, 0.001, CASE, "Sea level")
		_expect_approx(river.to_global(vertices[0]).y, y, 0.001, CASE, "Upstream")
	_expect(river.curve.get_point_position(1).y == 0, CASE, "Preserve curve")
	river.free()
