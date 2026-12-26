@tool
class_name RiverforgeBasin
extends MeshInstance3D
## Flat drawn lake, circular pool or moat with joined radial channels, in local XZ.
## Each channel is (heading degrees from +X toward +Z, half-width, signed length).
## Negative lengths feed the basin. Positive lengths drain it.

const Lake = preload("res://addons/riverforge/lake.gd")

## Ordered local XZ points. Empty selects the circular basin.
@export var shoreline := PackedVector2Array():
	set(value):
		shoreline = value
		_schedule()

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

const Ribbon = preload("res://addons/riverforge/river.gd")

## Persist paths only. Old scene snapshots are upgraded without resolving
## any nodes until the basin and its siblings have entered the tree.
@export_storage var connections: Array[Dictionary] = []:
	set(value):
		var paths: Array[Dictionary] = []
		for link in value:
			var entry := {"source": NodePath(link.get("source", ""))}
			if link.has("samples") or link.get("restore_visibility", false):
				entry.restore_visibility = true
			paths.append(entry)
		connections = paths
		_schedule()


func snapshot_river(river: Ribbon) -> Dictionary:
	if not river or not river.is_inside_tree() or not river.profile_mesh():
		return {}
	var columns := clampi(int(river.get("width_divisions")), 1, 64) + 1
	var positions: PackedVector3Array = river.profile_mesh().surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	if positions.size() % columns != 0:
		return {}
	if is_zero_approx(global_basis.determinant()):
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
	if not shoreline.is_empty():
		var drawn := Lake.profile(shoreline, positions, columns, transform_to_basin)
		if not drawn.is_empty():
			drawn.source = get_path_to(river)
		return drawn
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
	if samples.size() > 4096:
		var reduced := PackedVector3Array()
		for i in 4096:
			reduced.append(samples[roundi(i * (samples.size() - 1.0) / 4095.0)])
		samples = reduced
	var first := samples[0]
	var port := Vector3(rad_to_deg(atan2(first.y, first.x)), first.z, -1 if incoming else 1)
	return {"port": port, "samples": samples, "source": get_path_to(river)}


func build_candidate(straight: PackedVector3Array, links: Array[Dictionary]) -> ArrayMesh:
	var profiles: Array[Dictionary] = []
	for link in links:
		var source := get_node_or_null(link.source) as Ribbon
		if not source or not source.is_inside_tree():
			continue
		var profile := snapshot_river(source)
		if profile.is_empty():
			return null
		profiles.append(profile)
	return _build_profiles(straight, profiles)


func _build_profiles(straight: PackedVector3Array, profiles: Array[Dictionary]) -> ArrayMesh:
	if not shoreline.is_empty():
		return Lake.build(shoreline, profiles, texture_scale) if straight.is_empty() else null
	if not ClassDB.class_exists(&"RiverforgeBasinBuilder") or not ClassDB.can_instantiate(&"RiverforgeBasinBuilder"):
		return null
	var builder := ClassDB.instantiate(&"RiverforgeBasinBuilder") as RefCounted
	var ports := straight.duplicate()
	var paths: Array[PackedVector3Array] = []
	for profile in profiles:
		ports.append(profile.port)
		paths.append(profile.samples)
	return builder.call(&"build_basin", inner_radius, outer_radius, segments, ports, circulation, texture_scale, paths) as ArrayMesh


func _live_mesh() -> ArrayMesh:
	_joined.clear()
	var profiles: Array[Dictionary] = []
	var skipped := PackedStringArray()
	for path: NodePath in _sources:
		var source := _sources[path] as Ribbon
		if not source or not source.is_inside_tree():
			continue
		var profile := snapshot_river(source)
		if profile.is_empty():
			skipped.append(str(path))
		else:
			profile.source = path
			profiles.append(profile)
	var candidate := _build_profiles(channels, profiles)
	# Normal case is one native build. On a fold or overlap, retry in
	# connection order so a bad mouth cannot erase the rest of the basin.
	if not candidate and not profiles.is_empty():
		var accepted: Array[Dictionary] = []
		candidate = _build_profiles(channels, accepted)
		if not candidate:
			return null
		for profile in profiles:
			accepted.append(profile)
			var trial := _build_profiles(channels, accepted)
			if trial:
				candidate = trial
			else:
				accepted.pop_back()
				skipped.append(str(profile.source))
		profiles = accepted
	if candidate:
		for profile in profiles:
			_joined.append(_sources[profile.source])
	if not skipped.is_empty():
		_problem = "Drawing separately until the elevation and mouth fit: " + ", ".join(skipped)
	return candidate


# No per-frame polling. The scene tree is watched for arrivals only while
# a referenced river is missing, e.g. during streamed unload/remount.
signal links_updated
var _displayed: Array = []
var _joined: Array = []
var _sources: Dictionary = {}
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


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED and not connections.is_empty():
		_schedule()


func _ready() -> void:
	set_notify_transform(true)
	if not visibility_changed.is_connected(_refresh_display):
		visibility_changed.connect(_refresh_display)
	rebuild()


func _source_added(node: Node) -> void:
	if node is Ribbon and _sources.has(get_path_to(node)):
		_schedule()


func _renamed(_node: Node) -> void:
	var changed := false
	for link in connections:
		if not is_instance_valid(_sources.get(link.source)):
			continue
		var source := _sources.get(link.source) as Ribbon
		if is_instance_valid(source) and source.is_inside_tree():
			var path := get_path_to(source)
			if path != link.source:
				link.source = path
				changed = true
	if changed:
		_schedule()


func _unbind() -> void:
	for path: NodePath in _sources:
		if not is_instance_valid(_sources[path]):
			continue
		var source := _sources[path] as Ribbon
		if source.river_changed.is_connected(_schedule):
			source.river_changed.disconnect(_schedule)
			source.tree_exited.disconnect(_schedule)
	_sources.clear()
	var tree := get_tree()
	if tree.node_added.is_connected(_source_added):
		tree.node_added.disconnect(_source_added)
	if tree.node_renamed.is_connected(_renamed):
		tree.node_renamed.disconnect(_renamed)


func _bind() -> bool:
	_unbind()
	var missing := false
	for link in connections:
		var path: NodePath = link.source
		if _sources.has(path):
			continue
		var source := get_node_or_null(path) as Ribbon
		_sources[path] = source
		if not source or not source.is_inside_tree():
			missing = true
			continue
		if link.erase("restore_visibility"):
			source.visible = true
		source.river_changed.connect(_schedule)
		source.tree_exited.connect(_schedule)
	if missing:
		get_tree().node_added.connect(_source_added)
	if not connections.is_empty():
		get_tree().node_renamed.connect(_renamed)
	return missing


func _refresh_display() -> void:
	var desired: Array = _joined.duplicate() if is_visible_in_tree() and mesh else []
	for old in _displayed:
		if is_instance_valid(old) and not desired.has(old):
			old.release_from(self)
	for source in desired:
		if is_instance_valid(source) and not source.has_basin():
			source.display_in(self)
	_displayed = desired


func _exit_tree() -> void:
	_joined.clear()
	_unbind()
	_refresh_display()
	_queued = false
	request_ready()


func rebuild() -> void:
	if not is_inside_tree():
		return
	_queued = false
	var missing := _bind()
	_problem = "A connected river is missing. Its mouth will return when it loads." if missing else ""
	var candidate := _live_mesh()
	if not candidate:
		_problem = "Check the river profile, elevation, basin dimensions and mouth spacing."
		if not shoreline.is_empty():
			_problem = "Draw a simple shoreline with 3 to 256 points and remove radial channels."
		elif not ClassDB.class_exists(&"RiverforgeBasinBuilder"):
			_problem = "Install a Riverforge native library with basin support."
		mesh = null
	else:
		var surface := basin_material.duplicate() as ShaderMaterial if basin_material else ShaderMaterial.new()
		if surface.shader == null:
			surface.shader = preload("res://addons/riverforge/water.gdshader")
		surface.set_shader_parameter(&"i_basin", true)
		surface.set_shader_parameter(&"i_valid_flowmap", false)
		surface.set_shader_parameter(&"i_curve_steps", 1.0)
		candidate.surface_set_material(0, surface)
		mesh = candidate
	_refresh_display()
	update_configuration_warnings()
	links_updated.emit()
