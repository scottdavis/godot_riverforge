extends Node3D

const River = preload("res://addons/riverforge/river.gd")

func _ready() -> void:
	var sky := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("152a36")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("b3d9ee")
	env.ambient_light_energy = 0.48
	sky.environment = env
	add_child(sky)
	var sun := DirectionalLight3D.new()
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
	var stream := River.new()
	stream.curve = path
	stream.half_widths = widths
	stream.length_divisions = 8
	var water := ShaderMaterial.new()
	water.shader = preload("res://demo/current.gdshader")
	stream.material_override = water
	add_child(stream)

	# A continuous bed keeps the stream grounded between the stones.
	var bed := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(90, 90)
	bed.mesh = plane
	bed.position.y = -0.045
	var silt := StandardMaterial3D.new()
	silt.albedo_color = Color("475350")
	bed.material_override = silt
	add_child(bed)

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
		add_child(node)
	var camera := Camera3D.new()
	add_child(camera)
	camera.position = Vector3(5, 10, 8)
	camera.fov = 56
	camera.look_at(Vector3.ZERO)
	camera.make_current()
