extends Node3D
## A finite grid uses Terrain3D's example material without the native clipmap.
const RiverType = preload("res://addons/riverforge/river.gd")
@onready var river: RiverType = $River
@onready var camera: Camera3D = $Camera
var sea: ShaderMaterial
var caption := Label.new()
var view := 0
var span: float


func _ready() -> void:
	sea = river.ocean_material.duplicate() as ShaderMaterial
	$Ocean.material_override = sea
	river.ocean_material = sea
	span = river.ocean_blend_length
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	env.sky.sky_material = ProceduralSkyMaterial.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("b4d0e0")
	env.ambient_light_energy = 0.52
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_density = 0.002
	env.fog_light_color = Color("b1d1de")
	var environment := WorldEnvironment.new()
	environment.environment = env
	add_child(environment)
	_beach()
	var panel := PanelContainer.new()
	panel.position = Vector2(18, 18)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.025, 0.07, 0.1, 0.88)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	panel.add_child(caption)
	add_child(panel)
	_refresh()


func _refresh() -> void:
	var locations := [Vector3(6, 12, 18), Vector3(9, 3, -10), Vector3(0, 31, 2)]
	camera.position = locations[view]
	camera.look_at(Vector3(0, 0, 1))
	caption.text = "Riverforge  /  Terrain3D     %s     Sea level %.2f m\nSpace  Blend     C  Camera     [  ]  Tide" % [
		"Joined" if river.ocean_blend_length > 0 else "Separate", float(sea.get_shader_parameter("sea_level"))]


func _unhandled_key_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	match event.keycode:
		KEY_C:
			view = (view + 1) % 3
		KEY_SPACE:
			river.ocean_blend_length = span if river.ocean_blend_length == 0 else 0.0
		KEY_BRACKETLEFT, KEY_BRACKETRIGHT:
			var change := -0.1 if event.keycode == KEY_BRACKETLEFT else 0.1
			var level := float(sea.get_shader_parameter("sea_level"))
			sea.set_shader_parameter("sea_level", clampf(level + change, -0.5, 0.5))
			river.request_rebuild()
	_refresh()


func _height(x: float, z: float) -> float:
	var bank := absf(x + 3.0 * smoothstep(13, 26, z)) - (2.9 + 1.4 * smoothstep(13, 1, z) + 1.8 * smoothstep(2, -6, z))
	var coast := z + 3.1 * sin(absf(x) * 0.24) + 0.8 * cos(x * 0.5)
	var slope := 0.65 + maxf(0, z) * 0.043
	var rough := 0.24 * sin(x * 2 + z) * cos(z * 1.3) + 0.4 * sin(z + x * 0.4)
	return minf(slope + clampf(bank * 1.4, -3.8, 2.3) + rough * smoothstep(0, 2, bank), -3.5 + smoothstep(-8, 5, coast) * (6.8 + rough))


func _beach() -> void:
	var grid := PlaneMesh.new()
	grid.size = Vector2(110, 110)
	grid.subdivide_width = 299
	grid.subdivide_depth = 299
	var arrays := grid.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var colors := PackedColorArray()
	for i in verts.size():
		var p := verts[i]
		var h := _height(p.x, p.z) - 0.4 * maxf(0.0, -p.z-12.0)
		verts[i].y = h
		normals[i] = Vector3(h - _height(p.x+0.1, p.z), 0.1, h - _height(p.x, p.z+0.1)).normalized()
		colors.append(Color("c7ae86").lerp(Color("526846"), smoothstep(1.1, 3.5, h)))
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var beach := MeshInstance3D.new()
	beach.mesh = mesh
	var sand := StandardMaterial3D.new()
	sand.vertex_color_use_as_albedo = true
	sand.vertex_color_is_srgb = true
	beach.material_override = sand
	add_child(beach)
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var stone := SphereMesh.new()
	stone.rings = 4
	stone.radial_segments = 7
	var basalt := StandardMaterial3D.new()
	basalt.albedo_color = Color("635e56")
	stone.material = basalt
	for i in 340:
		var z := rng.randf_range(-6, 24)
		var x := rng.randf_range(4, 22) * (-1 if i % 2 else 1)
		var rock := MeshInstance3D.new()
		rock.mesh = stone
		rock.position = Vector3(x, _height(x, z)-0.2, z)
		rock.rotation = Vector3(rng.randf(), rng.randf()*TAU, rng.randf())
		var size := rng.randf_range(0.2, 1.7)
		rock.scale = Vector3(size*1.4, size*0.5, size)
		add_child(rock)
