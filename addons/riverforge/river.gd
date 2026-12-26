@tool
class_name RiverforgeRiver
extends MeshInstance3D

## Procedural river ribbon mesh node backed by the native RiverforgeBuilder GDExtension.

## Emitted after a mesh change (including invalidation) or a world transform edit.
signal river_changed

const BUILDER_CLASS_NAME: StringName = &"RiverforgeBuilder"
const BUILD_MESH_METHOD: StringName = &"build_mesh"

const MAX_LENGTH_DIVISIONS: int = 64
const MAX_WIDTH_DIVISIONS: int = 64
const MAX_ROWS: int = 65536
const MAX_VERTICES: int = 262144

const MIN_CURVE_LENGTH: float = 1.0e-4
const MIN_SEGMENT_SUBSTEPS: int = 8
const MAX_SEGMENT_SUBSTEPS: int = 64

static var _warned_missing_builder: bool = false

## Centerline curve defining the river path. Closed loops are authored with an
## explicit duplicate endpoint or Curve3D.closed.
@export var curve: Curve3D = null:
	set(value):
		if curve == value:
			return
		if is_inside_tree():
			_disconnect_curve_signal()
		curve = value
		if is_inside_tree():
			_connect_curve_signal()
		_mark_dirty()

## Per-control-point half-widths along the curve (must match curve.point_count
## and contain only strictly positive finite values).
@export var half_widths: PackedFloat32Array = PackedFloat32Array():
	set(value):
		half_widths = value
		_mark_dirty()

## Number of length subdivisions per step along the centerline.
@export_range(1, 64, 1) var length_divisions: int = 3:
	set(value):
		if length_divisions == value:
			return
		length_divisions = value
		_mark_dirty()

## Number of quad subdivisions across the river width.
@export_range(1, 64, 1) var width_divisions: int = 5:
	set(value):
		if width_divisions == value:
			return
		width_divisions = value
		_mark_dirty()

## A template copied to the generated mesh. material_override still takes priority.
@export var river_material: ShaderMaterial:
	set(value):
		if river_material == value:
			return
		river_material = value
		_mark_dirty()

## Optional Terrain3D-style ocean ShaderMaterial with a sea_level float.
## The last section of an open ribbon blends toward that world elevation.
@export var ocean_material: ShaderMaterial:
	set(value):
		ocean_material = value
		_mark_dirty()

## Length of the transition in local units. Zero disables it.
@export_range(0, 500, 0.5, "or_greater") var ocean_blend_length := 12.0:
	set(value):
		ocean_blend_length = value
		_mark_dirty()

## Optional padded UV2 flow atlas. Leave empty for a continuous indexed ribbon.
@export var flow_map: Texture2D:
	set(value):
		if flow_map == value:
			return
		flow_map = value
		_mark_dirty()

## Step count used when baking the map. Zero derives it from the current curve.
@export_range(0, 65535) var baked_steps: int = 0:
	set(value):
		if baked_steps == value:
			return
		baked_steps = value
		_mark_dirty()

const Waterfall = preload("res://addons/riverforge/waterfall.gd")

@export_group("Waterfall")
@export var waterfall_enabled := false:
	set(value):
		waterfall_enabled = value
		_mark_dirty()
@export var waterfall_start := 0:
	set(value):
		waterfall_start = value
		_mark_dirty()
@export var waterfall_end := 1:
	set(value):
		waterfall_end = value
		_mark_dirty()
@export_range(0, 1, 0.01) var impact_foam := 0.9:
	set(value):
		impact_foam = value
		_mark_dirty()
@export_range(0, 1, 0.01) var impact_mist := 0.65:
	set(value):
		impact_mist = value
		_mark_dirty()

var _spray: GPUParticles3D
var _point_count := -1
var _connected_curve: Curve3D = null
var _builder: RefCounted = null
var _ready_called: bool = false
var _dirty: bool = true
var _rebuild_queued: bool = false
var _build_count: int = 0


## Returns true if the native RiverforgeBuilder GDExtension class is loaded.
static func is_builder_available() -> bool:
	return ClassDB.class_exists(BUILDER_CLASS_NAME) and ClassDB.can_instantiate(BUILDER_CLASS_NAME)


var _problem := ""
var _profile_mesh: ArrayMesh
var _basin: Node3D


func profile_mesh() -> ArrayMesh:
	return _profile_mesh


func has_basin() -> bool:
	return is_instance_valid(_basin)


func display_in(basin: Node3D) -> void:
	_basin = basin
	mesh = null if has_basin() else _profile_mesh


func release_from(basin: Node3D) -> void:
	if _basin == basin:
		display_in(null)


func _validate_property(property: Dictionary) -> void:
	if property.name in [&"waterfall_start", &"waterfall_end"] and curve and curve.point_count > 0:
		var choices := PackedStringArray()
		for index in curve.point_count:
			choices.append("Point %d:%d" % [index + 1, index])
		property.hint = PROPERTY_HINT_ENUM
		property.hint_string = ",".join(choices)
	if property.name == &"mesh":
		property.usage = PROPERTY_USAGE_NONE


func _get_configuration_warnings() -> PackedStringArray:
	return PackedStringArray([_problem]) if not _problem.is_empty() else PackedStringArray()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED and is_inside_tree():
		if ocean_material:
			_mark_dirty()
		river_changed.emit()


func _enter_tree() -> void:
	set_notify_transform(true)
	_connect_curve_signal()
	if _ready_called and _dirty:
		_schedule_rebuild()


func _ready() -> void:
	_ready_called = true
	_connect_curve_signal()
	_rebuild_now()


func _exit_tree() -> void:
	# Curve edits while disconnected must be picked up on remount.
	_dirty = true
	_disconnect_curve_signal()
	_rebuild_queued = false
	_builder = null


## Returns how many times this node has executed a mesh rebuild since entering ready.
func get_build_count() -> int:
	return _build_count


## Marks the mesh dirty and schedules a coalesced deferred rebuild once ready.
func request_rebuild() -> void:
	_mark_dirty()


## Rebuilds the mesh immediately when ready and inside the scene tree.
## Before _ready(), only marks the node dirty so no premature generation occurs.
func rebuild() -> void:
	if not _ready_called or not is_inside_tree():
		_dirty = true
		return
	_rebuild_now()


func _mark_dirty() -> void:
	_dirty = true
	_schedule_rebuild()


func _schedule_rebuild() -> void:
	if not _ready_called or not is_inside_tree():
		return
	if _rebuild_queued:
		return
	_rebuild_queued = true
	call_deferred(&"_flush_rebuild")


func _flush_rebuild() -> void:
	_rebuild_queued = false
	if not _ready_called or not is_inside_tree():
		return
	if not _dirty:
		return
	_rebuild_now()


func _on_curve_changed() -> void:
	_mark_dirty()


func _connect_curve_signal() -> void:
	if _connected_curve == curve:
		return
	_disconnect_curve_signal()
	if curve != null:
		if not curve.changed.is_connected(_on_curve_changed):
			curve.changed.connect(_on_curve_changed)
		_connected_curve = curve


func _disconnect_curve_signal() -> void:
	if _connected_curve != null:
		if _connected_curve.changed.is_connected(_on_curve_changed):
			_connected_curve.changed.disconnect(_on_curve_changed)
		_connected_curve = null


func _get_or_create_builder() -> RefCounted:
	if _builder != null:
		return _builder
	if not is_builder_available():
		if not _warned_missing_builder:
			_warned_missing_builder = true
			push_warning(
				"RiverforgeRiver: native class '%s' is unavailable; ensure the Riverforge GDExtension binary is loaded."
				% String(BUILDER_CLASS_NAME)
			)
		return null
	var instance: Variant = ClassDB.instantiate(BUILDER_CLASS_NAME)
	if instance is RefCounted:
		var candidate: RefCounted = instance as RefCounted
		if candidate.has_method(BUILD_MESH_METHOD):
			_builder = candidate
			return _builder
	return null


func _rebuild_now() -> void:
	_dirty = false
	_rebuild_queued = false
	_build_count += 1
	var previous := _problem
	_problem = "Check the curve for collapsed segments, vertical slopes or invalid sampling dimensions."
	if is_instance_valid(_spray):
		_spray.queue_free()
		_spray = null
	_profile_mesh = _build_river_mesh()
	if _profile_mesh and waterfall_enabled and impact_mist > 0:
		var pool := curve.get_point_position(waterfall_end)
		var across := Waterfall.heading(curve, waterfall_start, waterfall_end).cross(Vector3.UP)
		_spray = Waterfall.mist(pool, across, half_widths[waterfall_end], impact_mist)
		add_child(_spray, false, Node.INTERNAL_MODE_BACK)
	var point_count := curve.point_count if curve else 0
	if Engine.is_editor_hint() and _point_count != point_count:
		_point_count = point_count
		notify_property_list_changed()
	mesh = null if has_basin() else _profile_mesh
	river_changed.emit()
	if Engine.is_editor_hint() and is_inside_tree():
		update_gizmos()
	if _profile_mesh != null:
		_problem = ""
	if previous != _problem:
		update_configuration_warnings()
		if not Engine.is_editor_hint() and not _problem.is_empty():
			push_warning(_problem)


func _build_river_mesh() -> ArrayMesh:
	if curve == null:
		_problem = "Assign a Curve3D."
		return null

	var point_count: int = curve.point_count
	if point_count < 2:
		_problem = "Add at least two curve points."
		return null
	if half_widths.size() != point_count:
		_problem = "Supply one half-width per curve point."
		return null

	for i: int in range(point_count):
		var w: float = half_widths[i]
		if not is_finite(w) or w <= 0.0:
			_problem = "Half-widths must be positive and finite."
			return null
		if not curve.get_point_position(i).is_finite():
			return null
		if not curve.get_point_in(i).is_finite():
			return null
		if not curve.get_point_out(i).is_finite():
			return null

		# Godot cannot bake a frame for a collapsed segment.
		if i > 0 and curve.get_point_position(i) == curve.get_point_position(i - 1) \
				and curve.get_point_in(i).is_zero_approx() and curve.get_point_out(i - 1).is_zero_approx():
			return null

	var path := curve
	var widths := half_widths
	var repeated := path.get_point_position(0).is_equal_approx(path.get_point_position(point_count - 1))
	if repeated and not is_equal_approx(widths[0], widths[point_count - 1]):
		_problem = "Repeat the first half-width at the loop seam."
		return null
	if path.closed:
		# Normalize both loop representations without editing the shared curve.
		path = curve.duplicate() as Curve3D
		path.closed = false
		if not repeated:
			path.add_point(path.get_point_position(0), path.get_point_in(0))
			widths = half_widths.duplicate()
			widths.append(widths[0])
			point_count += 1

	var baked_length: float = path.get_baked_length()
	if not is_finite(baked_length) or baked_length < MIN_CURVE_LENGTH:
		return null

	var control_distances: PackedFloat32Array = _compute_control_point_distances(path, baked_length)
	if control_distances.size() != point_count:
		return null

	var avg_half_width: float = _compute_average_half_width(control_distances, widths, baked_length)
	if not is_finite(avg_half_width) or avg_half_width <= 0.0:
		return null

	var effective_length_divisions: int = clampi(length_divisions, 1, MAX_LENGTH_DIVISIONS)
	var effective_width_divisions: int = clampi(width_divisions, 1, MAX_WIDTH_DIVISIONS)

	var verts_per_row: int = effective_width_divisions + 1
	var max_rows_for_budget: int = mini(
		MAX_ROWS,
		floori(float(MAX_VERTICES) / float(verts_per_row))
	)
	if max_rows_for_budget < 2:
		return null

	var max_steps_for_budget: int = maxi(
		1,
		floori(float(max_rows_for_budget - 1) / float(effective_length_divisions))
	)
	var length_over_width: float = baked_length / avg_half_width
	if not is_finite(length_over_width):
		return null
	var rounded_steps: float = roundf(length_over_width)
	if not is_finite(rounded_steps):
		return null

	if flow_map != null:
		# Each tile needs both end rows, including copies at UV2 seams.
		max_steps_for_budget = mini(max_steps_for_budget, floori(
			float(MAX_VERTICES) / float(verts_per_row * (effective_length_divisions + 1))
		))
		if baked_steps < 0 or baked_steps > max_steps_for_budget:
			_problem = "The baked atlas exceeds the mesh budget. Reduce subdivisions or rebake."
			return null
		if baked_steps > 0:
			rounded_steps = float(baked_steps)

	var steps_int: int = int(clampf(maxf(1.0, rounded_steps), 1.0, float(max_steps_for_budget)))
	var rows: int = steps_int * effective_length_divisions + 1
	if rows < 2 or rows > max_rows_for_budget:
		return null

	var sampled_points: PackedVector3Array = PackedVector3Array()
	var sampled_widths: PackedFloat32Array = PackedFloat32Array()
	if sampled_points.resize(rows) != OK or sampled_widths.resize(rows) != OK:
		return null

	var first_pos: Vector3 = path.get_point_position(0)
	var last_pos: Vector3 = path.get_point_position(point_count - 1)
	var is_closed_loop: bool = first_pos.is_equal_approx(last_pos)

	var ocean_span := 0.0
	var ocean_y := 0.0
	if ocean_material and ocean_blend_length > 0.0:
		var level: Variant = ocean_material.get_shader_parameter(&"sea_level")
		if not (level is float or level is int) or not is_finite(float(level)):
			_problem = "Choose an ocean material with a numeric sea_level parameter."
			return null
		if is_closed_loop or waterfall_enabled or not global_basis.y.normalized().is_equal_approx(Vector3.UP):
			_problem = "Ocean mouths require an upright open river without a waterfall."
			return null
		ocean_span = minf(ocean_blend_length, baked_length)
		ocean_y = (float(level) - global_position.y) / global_basis.y.y

	var last_row: int = rows - 1
	var inv_last_row: float = 1.0 / float(last_row)
	var seg: int = 0
	var last_seg: int = point_count - 2

	for row_idx: int in range(rows):
		var dist: float
		var sample_pos: Vector3
		var sample_width: float

		if row_idx == 0:
			dist = 0.0
			sample_pos = first_pos
			sample_width = widths[0]
		elif row_idx == last_row:
			dist = baked_length
			sample_pos = first_pos if is_closed_loop else last_pos
			sample_width = widths[point_count - 1]
		else:
			dist = baked_length * (float(row_idx) * inv_last_row)
			sample_pos = path.sample_baked(dist, false)
			while seg < last_seg and dist > control_distances[seg + 1]:
				seg += 1
			var d0: float = control_distances[seg]
			var d1: float = control_distances[seg + 1]
			var span: float = d1 - d0
			if span <= 1.0e-6:
				sample_width = widths[seg + 1]
			else:
				var alpha: float = clampf((dist - d0) / span, 0.0, 1.0)
				sample_width = lerpf(widths[seg], widths[seg + 1], alpha)

		if not sample_pos.is_finite() or not is_finite(sample_width) or sample_width <= 0.0:
			return null

		if ocean_span > 0.0:
			var blend := smoothstep(baked_length - ocean_span, baked_length, dist)
			sample_pos.y = lerpf(sample_pos.y, ocean_y, blend)
		sampled_points[row_idx] = sample_pos
		sampled_widths[row_idx] = sample_width

	if waterfall_enabled:
		if waterfall_start < 0 or waterfall_end <= waterfall_start or waterfall_end >= curve.point_count or is_closed_loop:
			_problem = "Choose a lip and a later landing point on an open river."
			return null
		var drop := path.get_point_position(waterfall_start).y - path.get_point_position(waterfall_end).y
		if drop < 0.1 or flow_map or material_override:
			_problem = "Waterfalls require a descending span, no baked atlas and no material override."
			return null
		var sheet := Waterfall.build(path, widths, control_distances, sampled_points, sampled_widths, waterfall_start, waterfall_end, effective_width_divisions, steps_int)
		if sheet:
			var water := river_material.duplicate() as ShaderMaterial if river_material else ShaderMaterial.new()
			if not water.shader:
				water.shader = preload("res://addons/riverforge/water.gdshader")
			water.set_shader_parameter(&"i_fall_duration", sqrt(2.0 * drop / 9.81))
			water.set_shader_parameter(&"i_impact_foam", impact_foam)
			water.set_shader_parameter(&"i_valid_flowmap", false)
			water.set_shader_parameter(&"i_basin", false)
			water.set_shader_parameter(&"i_curve_steps", float(steps_int))
			sheet.surface_set_material(0, water)
		return sheet

	var builder: RefCounted = _get_or_create_builder()
	if builder == null:
		_problem = "Install the Riverforge native library for this platform."
		return null

	var method := BUILD_MESH_METHOD if flow_map == null else &"build_flow_mesh"
	if not builder.has_method(method):
		_problem = "Update the Riverforge native library to use flow maps."
		return null
	var built: Variant = builder.call(
		method,
		sampled_points,
		sampled_widths,
		effective_width_divisions,
		float(steps_int)
	)
	if built is ArrayMesh:
		if river_material != null or ocean_span > 0.0:
			var local := river_material.duplicate() as ShaderMaterial if river_material else ShaderMaterial.new()
			if ocean_span > 0.0:
				if not local.shader:
					local.shader = preload("res://addons/riverforge/water.gdshader")
				local.set_shader_parameter(&"i_ocean_span", ocean_span * steps_int / baked_length)
				local.render_priority = mini(ocean_material.render_priority + 1, 127)
			local.set_shader_parameter(&"i_curve_steps", float(steps_int))
			local.set_shader_parameter(&"i_uv2_sides", ceili(sqrt(float(steps_int))))
			local.set_shader_parameter(&"i_valid_flowmap", flow_map != null)
			if flow_map != null:
				local.set_shader_parameter(&"i_flowmap", flow_map)
			built.surface_set_material(0, local)
		return built as ArrayMesh
	return null


static func _compute_control_point_distances(
	source_curve: Curve3D,
	baked_length: float
) -> PackedFloat32Array:
	var point_count: int = source_curve.point_count
	var distances: PackedFloat32Array = PackedFloat32Array()
	if point_count < 2 or distances.resize(point_count) != OK:
		return PackedFloat32Array()

	var safe_interval: float = maxf(source_curve.bake_interval, 0.05)
	var cumulative: float = 0.0
	distances[0] = 0.0

	for seg_idx: int in range(point_count - 1):
		var p0: Vector3 = source_curve.get_point_position(seg_idx)
		var p1: Vector3 = p0 + source_curve.get_point_out(seg_idx)
		var p3: Vector3 = source_curve.get_point_position(seg_idx + 1)
		var p2: Vector3 = p3 + source_curve.get_point_in(seg_idx + 1)

		var poly_len: float = p0.distance_to(p1) + p1.distance_to(p2) + p2.distance_to(p3)
		var seg_len: float = 0.0
		if is_finite(poly_len) and poly_len > 0.0:
			var substeps: int = int(clampf(
				ceilf(poly_len / safe_interval),
				float(MIN_SEGMENT_SUBSTEPS),
				float(MAX_SEGMENT_SUBSTEPS)
			))
			var prev: Vector3 = p0
			var inv_substeps: float = 1.0 / float(substeps)
			for step_idx: int in range(1, substeps + 1):
				var curr: Vector3 = p3 if step_idx == substeps else source_curve.sample(seg_idx, float(step_idx) * inv_substeps)
				seg_len += prev.distance_to(curr)
				prev = curr

		if not is_finite(seg_len):
			return PackedFloat32Array()
		cumulative += seg_len
		distances[seg_idx + 1] = cumulative

	if not is_finite(cumulative) or cumulative <= 0.0:
		return PackedFloat32Array()

	var distance_scale: float = baked_length / cumulative
	if not is_finite(distance_scale):
		return PackedFloat32Array()

	for i: int in range(1, point_count - 1):
		distances[i] = clampf(distances[i] * distance_scale, distances[i - 1], baked_length)
	distances[point_count - 1] = baked_length
	return distances


static func _compute_average_half_width(
	control_distances: PackedFloat32Array,
	widths: PackedFloat32Array,
	baked_length: float
) -> float:
	var point_count: int = widths.size()
	if point_count < 2 or control_distances.size() != point_count or baked_length <= 0.0:
		return 0.0

	var weighted_sum: float = 0.0
	for seg_idx: int in range(point_count - 1):
		var span: float = control_distances[seg_idx + 1] - control_distances[seg_idx]
		if span > 0.0:
			weighted_sum += 0.5 * (widths[seg_idx] + widths[seg_idx + 1]) * span

	if not is_finite(weighted_sum) or weighted_sum <= 0.0:
		return 0.0
	return weighted_sum / baked_length
