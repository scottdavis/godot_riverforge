extends SceneTree
## Run with --fixed-fps 60. A 20 m free fall projected at 32 pixels per metre.


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	root.size = Vector2i(1280, 720)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.keep_aspect = Camera3D.KEEP_WIDTH
	cam.size = 40
	cam.position = Vector3(0, 10, 35)
	cam.make_current()
	var sun := DirectionalLight3D.new()
	sun.rotation.x = -0.35
	root.add_child(sun)
	var river := preload("res://addons/riverforge/river.gd").new()
	river.curve = Curve3D.new()
	river.curve.add_point(Vector3(0, 20, -3))
	river.curve.add_point(Vector3(0, 0, 0))
	river.half_widths = PackedFloat32Array([10, 10])
	river.waterfall_enabled = true
	river.waterfall_start = 0
	river.waterfall_end = 1
	river.impact_mist = 0
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://addons/riverforge/lava.gdshader")
	river.river_material = mat
	root.add_child(river)
	for i in 40:
		await RenderingServer.frame_post_draw
	var a := root.get_texture().get_image()
	for i in 6:
		await RenderingServer.frame_post_draw
	var b := root.get_texture().get_image()
	if a.get_size() != Vector2i(1280, 720) or not river.mesh:
		quit(1)
		return

	# Find the vertical offset that best aligns each band after 0.1 seconds.
	# Measure across the sheet to avoid confusing one dark raft with another.
	var failed := false
	for row: int in [120, 270, 470]:
		var best := INF
		var shift := 0
		var original := 0.0
		for offset in range(-65, 66):
			var error := 0.0
			for x in range(405, 875, 3):
				for y in range(row - 10, row + 11, 2):
					var diff := a.get_pixel(x, y) - b.get_pixel(x, y + offset)
					error += absf(diff.r) + absf(diff.g)
			if offset == 0:
				original = error
			if error < best:
				best = error
				shift = offset
		# The lip projects to row 40. v = sqrt(2gh), dy = v dt + g dt^2 / 2.
		var height := (row - 40) / 32.0
		var expected := 32.0 * (sqrt(2.0 * 9.81 * height) * 0.1 + 0.04905)
		print("Row ", row, " moved ", shift, " px, expected ", expected)
		if best >= original * 0.7 or absf(shift - expected) > 6.0:
			failed = true
	quit(1 if failed else 0)
