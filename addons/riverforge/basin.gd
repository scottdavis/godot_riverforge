@tool
class_name RiverforgeBasin
extends MeshInstance3D
## Flat circular pool or moat with joined radial channels, in local XZ.
## Each channel is (heading degrees from +X toward +Z, half-width, signed length).
## Negative lengths feed the basin. Positive lengths drain it.

@export_range(0, 100000, 0.1) var inner_radius := 5.0:
	set(value):
		inner_radius = value
		_schedule()
@export_range(0.1, 100000, 0.1) var outer_radius := 10.0:
	set(value):
		outer_radius = value
		_schedule()
@export_range(16, 2048) var segments := 128:
	set(value):
		segments = value
		_schedule()
@export var channels := PackedVector3Array():
	set(value):
		channels = value
		_schedule()
@export_range(-1, 1, 0.01) var circulation := 0.0:
	set(value):
		circulation = value
		_schedule()
@export_range(0.01, 10000, 0.01) var texture_scale := 2.5:
	set(value):
		texture_scale = value
		_schedule()
@export var basin_material: ShaderMaterial:
	set(value):
		basin_material = value
		_schedule()

## Snapshots are stored in basin space, so loading a scene never depends on
## a sibling finishing its own mesh generation first.
@export_storage var connections: Array[Dictionary] = []:
	set(value):
		connections = value
		_schedule()


func snapshot_river(river: MeshInstance3D) -> Dictionary:
	if not river.is_inside_tree() or not river.mesh or not river.mesh.get_surface_count():
		return {}
	var columns := clampi(int(river.get("width_divisions")), 1, 64) + 1
	var positions: PackedVector3Array = river.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	if positions.size() % columns != 0 or positions.size() > columns * 8192:
		return {}
	var transform_to_basin := global_transform.affine_inverse() * river.global_transform
	var samples := PackedVector3Array()
	for offset in range(0, positions.size(), columns):
		var left := transform_to_basin * positions[offset]
		var right := transform_to_basin * positions[offset + columns - 1]
		if maxf(absf(left.y), absf(right.y)) > 0.01:
			return {}
		var point := (left + right) * 0.5
		var sample := Vector3(point.x, point.z, left.distance_to(right) * 0.5)
		if samples.is_empty() or not samples[-1].is_equal_approx(sample):
			samples.append(sample)
	if samples.size() < 2 or samples[0].is_equal_approx(samples[-1]):
		return {}
	var incoming := Vector2(samples[-1].x, samples[-1].y).length() < Vector2(samples[0].x, samples[0].y).length()
	if incoming:
		samples.reverse()
	# Trim the submerged end. Leave room for the curved rim to transition
	# to a full cross-section without turning the inside bank backwards.
	var start := 0
	while start < samples.size():
		var row := samples[start]
		if Vector2(row.x, row.y).length() > outer_radius + row.z * 0.75:
			break
		start += 1
	if start >= samples.size():
		return {}
	samples = samples.slice(start)
	var first := samples[0]
	var port := Vector3(rad_to_deg(atan2(first.y, first.x)), first.z, -1 if incoming else 1)
	return {"port": port, "samples": samples, "source": get_path_to(river)}


func build_candidate(straight: PackedVector3Array, links: Array[Dictionary]) -> ArrayMesh:
	if not ClassDB.class_exists(&"RiverforgeBasinBuilder") or not ClassDB.can_instantiate(&"RiverforgeBasinBuilder"):
		return null
	var builder := ClassDB.instantiate(&"RiverforgeBasinBuilder") as RefCounted
	var ports := straight.duplicate()
	var profiles: Array[PackedVector3Array] = []
	for link in links:
		ports.append(link.port)
		profiles.append(link.samples)
	return builder.call(&"build_basin", inner_radius, outer_radius, segments, ports, circulation, texture_scale, profiles) as ArrayMesh


var _queued := false
var _problem := ""


func _validate_property(property: Dictionary) -> void:
	if property.name == &"mesh":
		property.usage = PROPERTY_USAGE_NONE


func _get_configuration_warnings() -> PackedStringArray:
	return PackedStringArray([_problem]) if not _problem.is_empty() else PackedStringArray()


func _schedule() -> void:
	if is_inside_tree() and is_node_ready() and not _queued:
		_queued = true
		_flush.call_deferred()


func _flush() -> void:
	if _queued and is_inside_tree():
		rebuild()


func _ready() -> void:
	rebuild()


func _exit_tree() -> void:
	_queued = false
	request_ready()


func rebuild() -> void:
	if not is_inside_tree():
		return
	_queued = false
	mesh = null
	if not ClassDB.class_exists(&"RiverforgeBasinBuilder"):
		_problem = "Install a Riverforge native library with basin support."
	else:
		mesh = build_candidate(channels, connections)
		if mesh == null:
			_problem = "Check radius, channel dimensions and overlapping mouths."
		else:
			_problem = ""
			var surface := basin_material.duplicate() as ShaderMaterial if basin_material else ShaderMaterial.new()
			if surface.shader == null:
				surface.shader = preload("res://addons/riverforge/water.gdshader")
			surface.set_shader_parameter(&"i_basin", true)
			surface.set_shader_parameter(&"i_valid_flowmap", false)
			surface.set_shader_parameter(&"i_curve_steps", 1.0)
			mesh.surface_set_material(0, surface)
	update_configuration_warnings()
