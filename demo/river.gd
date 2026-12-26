extends Node3D

const River = preload("res://addons/riverforge/river.gd")

var basin := preload("res://addons/riverforge/basin.gd").new()
var landscape := Node3D.new()
var camera := Camera3D.new()
var stream := River.new()
var water := ShaderMaterial.new()
var lava := ShaderMaterial.new()
var caption := Label.new()


func _ready() -> void:
	var sky := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("152a36")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("b3d9ee")
	env.ambient_light_energy = 0.48
	env.glow_enabled = true
	env.glow_intensity = 0.75
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	sky.environment = env
	add_child(sky)
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-38, -48, 0)
	sun.light_color = Color("ffdfaa")
	sun.light_energy = 1.6
	sun.shadow_enabled = true
	add_child(sun)

	var path := Curve3D.new()
	var widths := PackedFloat32Array()
	for i in range(-12, 13):
		var z := i * 2.0
		var handle := Vector3(0.8 * cos(z * 0.32), 0, 1) * (2.0 / 3.0)
		path.add_point(Vector3(2.5 * sin(z * 0.32), 0, z), -handle, handle)
		widths.append(2.1 + 0.45 * sin(z * 0.55))
	get_viewport().msaa_3d = Viewport.MSAA_4X
	stream.curve = path
	stream.half_widths = widths
	stream.length_divisions = 8
	water.shader = preload("res://addons/riverforge/water.gdshader")
	lava.shader = preload("res://addons/riverforge/lava.gdshader")
	water.set_shader_parameter("bank_foam_width", 0.055)
	water.set_shader_parameter("depth_foam_distance", 0.12)
	water.set_shader_parameter("foam_color", Color("adccc7"))
	lava.set_shader_parameter("fissure_width", 0.085)
	lava.set_shader_parameter("crust_scale", 3.5)
	stream.river_material = water
	add_child(landscape)
	landscape.add_child(stream)

	# A continuous bed keeps the stream grounded between the stones.
	var bed := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(90, 90)
	plane.subdivide_width = 200
	plane.subdivide_depth = 200
	var arrays := plane.get_mesh_arrays()
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	for i in points.size():
		var p := points[i]
		var across := absf(p.x - 2.5 * sin(p.z * 0.32)) / (2.1 + 0.45 * sin(p.z * 0.55))
		points[i].y = -0.04 - 2.2 * (1.0 - smoothstep(0.05, 1.0, across))
	arrays[Mesh.ARRAY_VERTEX] = points
	var floor_mesh := ArrayMesh.new()
	floor_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	bed.mesh = floor_mesh
	var silt := StandardMaterial3D.new()
	silt.albedo_color = Color("475350")
	bed.material_override = silt
	landscape.add_child(bed)

	# Place faceted stones along both banks.
	var rng := RandomNumberGenerator.new()
	rng.seed = 27
	var stone := SphereMesh.new()
	stone.radial_segments = 7
	stone.rings = 3
	var rock := StandardMaterial3D.new()
	rock.albedo_color = Color("586974")
	stone.material = rock
	for i in 620:
		var z := rng.randf_range(-23, 23)
		var x := rng.randf_range(-21, 21)
		if absf(x - 2.5 * sin(z * 0.32)) < 2.8 + 0.45 * sin(z * 0.55):
			continue
		var node := MeshInstance3D.new()
		node.mesh = stone
		node.position = Vector3(x, -0.45, z)
		node.rotation.y = rng.randf_range(0, TAU)
		node.scale = Vector3(rng.randf_range(1.1, 3.2), rng.randf_range(1.0, 2.8), rng.randf_range(1.4, 3.2))
		landscape.add_child(node)
	# Small submerged stones make the difference in transmission visible.
	for i in 160:
		var z := rng.randf_range(-13, 13)
		var side := -1.0 if i % 2 else 1.0
		var across := rng.randf_range(0.62, 0.95)
		var node := MeshInstance3D.new()
		node.mesh = stone
		node.position = Vector3(2.5 * sin(z * 0.32) + side * across * (2.1 + 0.45 * sin(z * 0.55)), -0.46, z)
		node.scale = Vector3(rng.randf_range(0.3, 1.0), 0.72, rng.randf_range(0.3, 1.1))
		landscape.add_child(node)
	basin.outer_radius = 7
	basin.inner_radius = 3.5
	basin.channels = PackedVector3Array([Vector3(224, 1.4, -20), Vector3(54, 1.2, 20)])
	basin.basin_material = water
	add_child(basin)
	var bottom := MeshInstance3D.new()
	var flat := PlaneMesh.new()
	flat.size = Vector2(100, 100)
	bottom.mesh = flat
	bottom.position.y = -1.5
	bottom.material_override = silt
	basin.add_child(bottom)
	for i in 200:
		var angle := rng.randf_range(0, TAU)
		var radius := rng.randf_range(0, 3.0) if i < 50 else rng.randf_range(7.6, 16)
		var point := Vector3(cos(angle), 0, sin(angle)) * radius
		if radius > 7 and absf(point.x - point.z) < 4.0:
			continue
		var node := MeshInstance3D.new()
		node.mesh = stone
		node.position = point - Vector3.UP * 0.34
		node.scale = Vector3.ONE * rng.randf_range(1.0, 2.5)
		basin.add_child(node)
	add_child(camera)
	_layout("--basin" in OS.get_cmdline_user_args())
	camera.fov = 56
	camera.look_at(Vector3.ZERO)
	camera.make_current()
	caption.position = Vector2(24, 20)
	caption.add_theme_font_size_override("font_size", 18)
	caption.add_theme_constant_override("outline_size", 5)
	add_child(caption)
	_show_surface("--lava" in OS.get_cmdline_user_args())


func _layout(joined: bool) -> void:
	basin.visible = joined
	landscape.visible = not joined
	camera.position = Vector3(-5, 16, 10) if joined else Vector3(5, 10, 8)
	camera.look_at(Vector3.ZERO)


func _show_surface(molten: bool) -> void:
	stream.river_material = lava if molten else water
	basin.basin_material = stream.river_material
	$Sun.light_energy = 0.2 if molten else 1.6
	caption.text = "Lava    /    Space for water" if molten else "Water    /    Space for lava"
	caption.text += "    /    B for river" if basin.visible else "    /    B for moat"


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			_show_surface(stream.river_material == water)
		elif event.keycode == KEY_B:
			_layout(not basin.visible)
			_show_surface(stream.river_material == lava)
