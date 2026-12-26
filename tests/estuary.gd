extends SceneTree

func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	create_timer(30).timeout.connect(func() -> void: quit(1))
	var scene := preload("res://demo/estuary.tscn").instantiate()
	root.add_child(scene)
	var joined: Image
	for mode in ["joined", "separate", "raised", "shore", "top"]:
		match mode:
			"separate": _press(scene, KEY_SPACE)
			"raised":
				_press(scene, KEY_SPACE)
				_press(scene, KEY_BRACKETRIGHT)
			"shore", "top": _press(scene, KEY_C)
		for i in 12: await RenderingServer.frame_post_draw
		var river := scene.get_node("River") as MeshInstance3D
		var vertices: PackedVector3Array = river.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		var expected := 0.7 if mode == "separate" else (0.0 if mode == "joined" else 0.1)
		print(mode, " mouth y ", vertices[-1].y)
		if not is_equal_approx(vertices[-1].y, expected):
			quit(1)
			return
		var shot := root.get_texture().get_image()
		if mode == "joined":
			joined = shot
		if mode == "separate":
			var count := 0
			for y in range(15, 31):
				for x in range(30, 60):
					var u := roundi(x * shot.get_width() / 100.0)
					var v := roundi(y * shot.get_height() / 100.0)
					if absf(shot.get_pixel(u,v).g - joined.get_pixel(u,v).g) > 0.06:
						count += 1
			print("Changed mouth samples ", count)
			if count < 15:
				quit(1)
				return
		if "--capture" in OS.get_cmdline_user_args():
			shot.save_png("user://estuary-" + mode + ".png")
			print(ProjectSettings.globalize_path("user://estuary-" + mode + ".png"))
	quit(0)


func _press(scene: Node, key: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = key
	event.pressed = true
	scene.call("_unhandled_key_input", event)
