class_name RiverforgeWaves
extends Node
## Add under a water ribbon or basin. Wind is world XZ velocity in m/s.
## The game supplies forces. This node only describes the moving surface.
@export var wind := Vector2.ZERO
@export_range(0, 1, 0.01) var max_height := 0.18
@export_range(1, 200, 0.5) var wavelength := 18.0
@export_range(0.1, 40, 0.1) var full_wind := 12.0

@export_group("Submersion")
## Vertical water column in world meters. Zero leaves the bottom unbounded.
@export_range(0, 1000, 0.1, "or_greater") var water_depth := 4.0
@export var underwater_enabled := false:
	set(value):
		underwater_enabled = value
		set_process(value)
		if not value and _overlay:
			_overlay.hide()
## Optional full-screen spatial material receiving submersion and water_depth.
@export var underwater_material: ShaderMaterial:
	set(value):
		underwater_material = value
		if _overlay:
			_overlay.material_override = _make_material()

var _overlay: MeshInstance3D
var _surface: MeshInstance3D
var _phase := 0.0
var _wave := Vector4.ZERO
var _omega := 0.0
var _mesh: Mesh
var _transform: Transform3D
var _vertices := PackedVector3Array()
var _pins := PackedFloat32Array()
var _indices := PackedInt32Array()
var _cells := {}
var _large: Array[int] = []
const Basin = preload("res://addons/riverforge/basin.gd")
const River = preload("res://addons/riverforge/river.gd")
const CELL := 24.0

func _ready() -> void:
	set_process(underwater_enabled)
	_surface = get_parent() as MeshInstance3D
	if not (_surface is River or _surface is Basin):
		push_warning("Waves need a Riverforge river or basin parent.")
		_surface = null
		set_physics_process(false)
		return
	set_physics_process(true)
	_physics_process(0.0)


func _exit_tree() -> void:
	if is_instance_valid(_surface):
		_surface.set_instance_shader_parameter(&"rf_waves", null)
	if _overlay:
		_overlay.hide()
	_mesh = null
	_cells.clear()
	request_ready()


func _physics_process(delta: float) -> void:
	var k := TAU / maxf(wavelength, 1.0)
	var dir := wind.normalized() * k
	var amplitude := clampf(wind.length() / maxf(0.1, full_wind), 0, 1) * max_height
	_omega = sqrt(9.81 * k)
	_phase = fposmod(_phase + delta * _omega, TAU)
	_wave = Vector4(dir.x, dir.y, amplitude, _phase)
	_surface.extra_cull_margin = maxf(_surface.extra_cull_margin, max_height)
	_surface.set_instance_shader_parameter(&"rf_waves", _wave)


func _cell(p: Vector3) -> Vector2i:
	return Vector2i(floori(p.x / CELL), floori(p.z / CELL))


# Build the index only when the first floating body asks for it.
func _index() -> void:
	_mesh = _surface.mesh
	_transform = _surface.global_transform
	var arrays := _mesh.surface_get_arrays(0)
	_vertices = _transform * (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)
	_indices = arrays[Mesh.ARRAY_INDEX]
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var basin := _surface is Basin
	_pins.resize(_vertices.size())
	for i in _vertices.size():
		_pins[i] = arrays[Mesh.ARRAY_COLOR][i].b if basin else sin(PI * uv[i].x)
	_cells.clear()
	_large.clear()
	for i in range(0, _indices.size(), 3):
		var a := _vertices[_indices[i]]
		var b := _vertices[_indices[i + 1]]
		var c := _vertices[_indices[i + 2]]
		var lo := _cell(a.min(b).min(c))
		var hi := _cell(a.max(b).max(c))
		if (hi.x - lo.x + 1) * (hi.y - lo.y + 1) > 64:
			_large.append(i)
			continue
		for x in range(lo.x, hi.x + 1):
			for z in range(lo.y, hi.y + 1):
				var cell := Vector2i(x, z)
				if not _cells.has(cell):
					_cells[cell] = []
				_cells[cell].append(i)


## Empty outside the rendered footprint. Sample the basin for joined rivers.
## Velocity is vertical wave motion, excluding downstream current and wind drift.
func sample_surface(world: Vector3) -> Dictionary:
	if not is_inside_tree() or not _surface or not _surface.is_visible_in_tree() or not _surface.mesh:
		return {}
	if _mesh != _surface.mesh or _transform != _surface.global_transform:
		_index()
	var anchor := _transform.origin
	for offset: int in _cells.get(_cell(world), []) + _large:
		var a := _vertices[_indices[offset]]
		var b := _vertices[_indices[offset + 1]]
		var c := _vertices[_indices[offset + 2]]
		var ab := Vector2(b.x - a.x, b.z - a.z)
		var ac := Vector2(c.x - a.x, c.z - a.z)
		var ap := Vector2(world.x - a.x, world.z - a.z)
		var determinant := ab.cross(ac)
		if absf(determinant) < 0.000001:
			continue
		var u := ap.cross(ac) / determinant
		var v := ab.cross(ap) / determinant
		if minf(minf(u, v), 1.0 - u - v) < -0.00001:
			continue
		var weights := Vector3(1.0 - u - v, u, v)
		var corners := PackedVector3Array([a, b, c])
		var height := 0.0
		var speed := 0.0
		for j in 3:
			var p := corners[j] - anchor
			var phase := p.x * _wave.x + p.z * _wave.y - _wave.w
			var amplitude := _pins[_indices[offset + j]] * _wave.z
			corners[j].y += amplitude * sin(phase)
			height += weights[j] * corners[j].y
			speed -= weights[j] * amplitude * _omega * cos(phase)
		var n := (corners[2] - corners[0]).cross(corners[1] - corners[0]).normalized()
		return {"height": height, "normal": n if n.y >= 0 else -n, "velocity": Vector3.UP * speed}
	return {}

## Positive distance below the moving surface, zero outside the water volume.
func depth_at(world: Vector3) -> float:
	var sample := sample_surface(world)
	if sample.is_empty():
		return 0.0
	var depth := float(sample.height) - world.y
	return maxf(0.0, depth) if water_depth <= 0.0 or depth <= water_depth else 0.0


func _make_material() -> ShaderMaterial:
	if underwater_material and underwater_material.shader:
		return underwater_material.duplicate() as ShaderMaterial
	var material := ShaderMaterial.new()
	material.shader = preload("res://addons/riverforge/underwater.gdshader")
	material.render_priority = 100
	return material


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d()
	var depth := depth_at(camera.get_camera_transform().origin) if camera and underwater_enabled else 0.0
	if depth <= 0.0:
		if _overlay:
			_overlay.hide()
		return
	if not _overlay:
		_overlay = MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(2, 2)
		_overlay.mesh = quad
		_overlay.top_level = true
		_overlay.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_overlay.ignore_occlusion_culling = true
		_overlay.material_override = _make_material()
		add_child(_overlay, false, Node.INTERNAL_MODE_BACK)
	var material := _overlay.material_override as ShaderMaterial
	material.set_shader_parameter(&"submersion", depth)
	material.set_shader_parameter(&"water_depth", water_depth)
	_overlay.global_transform = camera.get_camera_transform().translated_local(Vector3(0, 0, -camera.near - 0.5))
	_overlay.show()
