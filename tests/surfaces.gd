extends SceneTree
## Requires a graphical renderer. Both surfaces cover the same submerged panel.
const River = preload("res://addons/riverforge/river.gd")
var river := River.new()
var panel := StandardMaterial3D.new()
var failed := false


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	create_timer(45.0, true, false, true).timeout.connect(func() -> void: quit(1))
	root.size = Vector2i(640, 360)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.position = Vector3(0, 5, 0)
	camera.rotation.x = -PI / 2.0
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 5.0
	camera.make_current()
	var sun := DirectionalLight3D.new()
	sun.rotation.x = -1.1
	root.add_child(sun)
	var bed := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(15, 15)
	bed.mesh = plane
	bed.position.y = -0.25
	panel.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bed.material_override = panel
	root.add_child(bed)
	var curve := Curve3D.new()
	curve.add_point(Vector3(0, 0, 8))
	curve.add_point(Vector3(0, 0, -8))
	river.curve = curve
	river.half_widths = PackedFloat32Array([3, 3])
	root.add_child(river)
	# Freeze shader time while switching the panel between red and blue.
	Engine.time_scale = 0.0
	var basin := preload("res://addons/riverforge/basin.gd").new()
	basin.inner_radius = 0
	basin.outer_radius = 4
	basin.channels = PackedVector3Array([Vector3(0, 2, -5)])
	# Put the inlet seam through the middle of the sampled panel.
	basin.position.x = -4
	root.add_child(basin)
	for joined in [false, true]:
		river.visible = not joined
		basin.visible = joined
		for aa in [Viewport.MSAA_DISABLED, Viewport.MSAA_4X]:
			root.msaa_3d = aa
			for surface in ["water", "lava"]:
				var mat := ShaderMaterial.new()
				mat.shader = load("res://addons/riverforge/%s.gdshader" % surface)
				river.river_material = mat
				basin.basin_material = mat
				var red := await _capture(Color.RED)
				var blue := await _capture(Color.BLUE)
				var delta := 0.0
				var count := 0
				for y in range(90, 270, 4):
					for x in range(240, 400, 4):
						var diff := red.get_pixel(x, y) - blue.get_pixel(x, y)
						delta += absf(diff.r) + absf(diff.b)
						count += 1
				delta /= count
				print("inlet " if joined else "river ", surface, " MSAA mode ", aa, " panel delta ", delta)
				if not basin.mesh or not river.mesh or (surface == "water" and delta < 0.1) or (surface == "lava" and delta > 0.01):
					failed = true
	basin.hide()
	river.show()
	var water := ShaderMaterial.new()
	water.shader = preload("res://addons/riverforge/water.gdshader")
	river.river_material = water
	var waves := preload("res://addons/riverforge/waves.gd").new()
	river.add_child(waves)
	waves.set_physics_process(false)
	var calm := await _capture(Color.RED)
	waves.wind = Vector2(12, 0)
	waves.wavelength = 8
	waves.max_height = 0.4
	waves._physics_process(0.5)
	var windy := await _capture(Color.RED)
	var moved := 0
	for y in range(90, 270, 4):
		for x in range(220, 420, 4):
			if absf(calm.get_pixel(x, y).r - windy.get_pixel(x, y).r) > 0.02:
				moved += 1
	print("Wind changed ", moved, " samples")
	if moved < 100:
		failed = true
	waves.wind = Vector2.ZERO
	waves._physics_process(0)
	bed.position.y = -6
	camera.position.y = -1
	var clear := await _capture(Color.RED)
	waves.underwater_enabled = true
	var submerged := await _capture(Color.RED)
	var loss := clear.get_pixel(320, 180).r - submerged.get_pixel(320, 180).r
	waves.water_depth = 0.5
	var below := await _capture(Color.RED)
	print("Underwater red attenuation ", loss)
	if loss < 0.15 or absf(clear.get_pixel(320, 180).r - below.get_pixel(320, 180).r) > 0.01:
		failed = true
	waves.free()
	Engine.time_scale = 1.0
	basin.hide()
	river.show()
	river.river_material = null
	river.curve = Curve3D.new()
	river.curve.add_point(Vector3(0, 5, -2))
	river.curve.add_point(Vector3(0, 0, 0))
	river.waterfall_enabled = true
	river.impact_mist = 0
	camera.position = Vector3(0, 2.5, 10)
	camera.rotation = Vector3.ZERO
	camera.size = 6
	var first := await _capture(Color.BLACK)
	await create_timer(0.25).timeout
	var later := await _capture(Color.BLACK)
	var changed := 0
	for y in range(80, 280, 4):
		for x in range(220, 420, 4):
			if absf(first.get_pixel(x, y).g - later.get_pixel(x, y).g) > 0.02:
				changed += 1
	print("Animated waterfall samples ", changed, " / 2500")
	if not river.mesh or changed < 100:
		failed = true
	# Isolate transport from flicker and procedural crust deformation.
	var lava := ShaderMaterial.new()
	lava.shader = preload("res://addons/riverforge/lava.gdshader")
	lava.set_shader_parameter("heat_pulse_strength", 0.0)
	lava.set_shader_parameter("churn_speed", 0.0)
	river.river_material = lava
	for speed in [0.0, 0.16]:
		lava.set_shader_parameter("flow_speed", speed)
		river.request_rebuild()
		first = await _capture(Color.BLACK)
		await create_timer(0.25).timeout
		later = await _capture(Color.BLACK)
		changed = 0
		for y in range(80, 280, 4):
			for x in range(220, 420, 4):
				if absf(first.get_pixel(x, y).r - later.get_pixel(x, y).r) > 0.02:
					changed += 1
		print("Lava fall at speed ", speed, " changed ", changed, " / 2500")
		if (speed == 0.0 and changed > 5) or (speed > 0.0 and changed < 100):
			failed = true
	quit(1 if failed else 0)


func _capture(color: Color) -> Image:
	panel.albedo_color = color
	for frame in 8:
		await RenderingServer.frame_post_draw
	return root.get_texture().get_image()
