extends SceneTree
## Runnable wind and buoyancy showcase using RiverforgeWaves on demo/river.tscn.
## Run with: godot --path . --script res://demo/buoyancy.gd

const Waves = preload("res://addons/riverforge/waves.gd")
const River = preload("res://addons/riverforge/river.gd")

const WIND := Vector2(5.2, 10.8)
const WAVE_MAX_HEIGHT := 0.28
const WAVE_WAVELENGTH := 6.8
const WAVE_FULL_WIND := 12.0

const PILING_POS := Vector3(1.45, 0.0, 1.05)
const RAFT_ANCHOR := Vector3(1.55, 0.0, 2.65)
const RAFT_YAW := 0.32
const BUOY_ANCHOR := Vector3(-0.45, 0.0, -0.15)

var _demo: Node3D
var _camera: Camera3D
var _rig: _BuoyancyRig


func _initialize() -> void:
	call_deferred(&"_setup")


func _setup() -> void:
	var packed := load("res://demo/river.tscn") as PackedScene
	_demo = packed.instantiate() as Node3D
	root.add_child(_demo)
	current_scene = _demo

	var caption: Variant = _demo.get(&"caption")
	if caption is CanvasItem:
		(caption as CanvasItem).visible = false

	_tune_environment()

	var stream: River = _demo.get(&"stream") as River
	var water: ShaderMaterial = _demo.get(&"water") as ShaderMaterial
	if water != null:
		water.set_shader_parameter(&"bank_foam_width", 0.055)
		water.set_shader_parameter(&"depth_foam_distance", 0.13)
		water.set_shader_parameter(&"foam_color", Color("bdd8d4"))
		water.set_shader_parameter(&"rapids_foam_strength", 0.58)
		water.set_shader_parameter(&"water_roughness", 0.055)
		water.set_shader_parameter(&"fresnel_strength", 0.95)
		water.set_shader_parameter(&"caustics_strength", 0.40)

	stream.width_divisions = 12
	stream.length_divisions = 10
	stream.rebuild()

	var waves := Waves.new()
	waves.name = "WindWaves"
	waves.wind = WIND
	waves.max_height = WAVE_MAX_HEIGHT
	waves.wavelength = WAVE_WAVELENGTH
	waves.full_wind = WAVE_FULL_WIND
	stream.add_child(waves)

	_camera = _demo.get(&"camera") as Camera3D
	_camera.fov = 39.0
	_camera.near = 0.1
	_camera.far = 160.0
	_camera.make_current()

	var props := Node3D.new()
	props.name = "BuoyancyProps"
	_demo.add_child(props)

	var piling_ring := _build_gauge_piling(props)
	var raft_parts: Dictionary = _build_wooden_raft(props)
	var buoy_parts: Dictionary = _build_cork_buoy(props)
	var rope_mesh := ArrayMesh.new()
	var rope_node := MeshInstance3D.new()
	rope_node.name = "MooringRope"
	rope_node.mesh = rope_mesh
	rope_node.material_override = _make_mat(Color("a68d67"), 0.92, 0.0)
	rope_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	props.add_child(rope_node)

	_rig = _BuoyancyRig.new()
	_rig.name = "BuoyancyRig"
	_rig.process_physics_priority = 10
	_rig.waves = waves
	_rig.camera = _camera
	_rig.raft = raft_parts["root"] as Node3D
	_rig.raft_cleat = raft_parts["cleat"] as Node3D
	_rig.pennant_pivot = raft_parts["pennant_pivot"] as Node3D
	_rig.pennant_mesh = raft_parts["pennant_mesh"] as ArrayMesh
	_rig.buoy = buoy_parts["root"] as Node3D
	_rig.buoy_ribbon_pivot = buoy_parts["ribbon_pivot"] as Node3D
	_rig.buoy_ribbon_mesh = buoy_parts["ribbon_mesh"] as ArrayMesh
	_rig.piling_ring = piling_ring
	_rig.rope_mesh = rope_mesh
	_rig.wind = WIND
	_rig.raft_anchor = RAFT_ANCHOR
	_rig.raft_yaw = RAFT_YAW
	_rig.buoy_anchor = BUOY_ANCHOR
	_demo.add_child(_rig)
	_rig.snap_initial()


func _tune_environment() -> void:
	for child: Node in _demo.get_children():
		if child is WorldEnvironment:
			var env: Environment = (child as WorldEnvironment).environment
			var sky := Sky.new()
			var sky_mat := ProceduralSkyMaterial.new()
			sky_mat.sky_top_color = Color("142e40")
			sky_mat.sky_horizon_color = Color("466b7e")
			sky_mat.sky_curve = 0.26
			sky_mat.ground_bottom_color = Color("16272e")
			sky_mat.ground_horizon_color = Color("3a535d")
			sky_mat.ground_curve = 0.10
			sky_mat.sun_angle_max = 18.0
			sky_mat.sun_curve = 0.08
			sky.sky_material = sky_mat
			env.background_mode = Environment.BG_SKY
			env.sky = sky
			env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
			env.ambient_light_sky_contribution = 0.65
			env.ambient_light_energy = 0.48
			env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
			env.fog_enabled = true
			env.fog_light_color = Color("3f5f70")
			env.fog_light_energy = 0.85
			env.fog_sun_scatter = 0.18
			env.fog_density = 0.011
			env.fog_sky_affect = 0.35
			env.glow_enabled = true
			env.glow_intensity = 0.50
			env.glow_bloom = 0.06
			env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
		elif child is DirectionalLight3D:
			var sun := child as DirectionalLight3D
			sun.light_energy = 1.75
			sun.shadow_enabled = true
			sun.directional_shadow_max_distance = 42.0
			sun.shadow_bias = 0.03


static func _make_mat(color: Color, roughness: float, metallic: float, emission: Color = Color.BLACK, emission_energy: float = 0.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = roughness
	mat.metallic = metallic
	if emission_energy > 0.0:
		mat.emission_enabled = true
		mat.emission = emission
		mat.emission_energy_multiplier = emission_energy
	return mat


static func _add_mesh(parent: Node3D, mesh: Mesh, mat: Material, pos: Vector3 = Vector3.ZERO, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	parent.add_child(mi)
	return mi


func _build_gauge_piling(parent: Node3D) -> Node3D:
	var post_root := Node3D.new()
	post_root.name = "WaveGaugePiling"
	post_root.position = PILING_POS
	parent.add_child(post_root)

	var dark_wood := _make_mat(Color("45372b"), 0.90, 0.0)
	var wet_wood := _make_mat(Color("2f261e"), 0.55, 0.0)
	var iron := _make_mat(Color("2d3238"), 0.45, 0.80)
	var ivory := _make_mat(Color("f2ecdd"), 0.62, 0.0)
	var crimson := _make_mat(Color("a82c24"), 0.58, 0.0)
	var brass := _make_mat(Color("d9a84c"), 0.28, 0.82)

	# Main timber piling planted deep into the riverbed.
	var submerged := CylinderMesh.new()
	submerged.top_radius = 0.112
	submerged.bottom_radius = 0.125
	submerged.height = 2.4
	submerged.radial_segments = 20
	_add_mesh(post_root, submerged, wet_wood, Vector3(0.0, -1.25, 0.0))

	var upper := CylinderMesh.new()
	upper.top_radius = 0.104
	upper.bottom_radius = 0.112
	upper.height = 1.12
	upper.radial_segments = 20
	_add_mesh(post_root, upper, dark_wood, Vector3(0.0, 0.50, 0.0))

	# Weathered beveled cap and iron reinforcement band at top.
	var cap := CylinderMesh.new()
	cap.top_radius = 0.088
	cap.bottom_radius = 0.108
	cap.height = 0.06
	cap.radial_segments = 20
	_add_mesh(post_root, cap, dark_wood, Vector3(0.0, 1.08, 0.0))

	var top_band := CylinderMesh.new()
	top_band.top_radius = 0.112
	top_band.bottom_radius = 0.112
	top_band.height = 0.055
	top_band.radial_segments = 20
	_add_mesh(post_root, top_band, iron, Vector3(0.0, 0.92, 0.0))

	# Crisp 10 cm alternating graduation bands around the piling from -0.45 m to +0.65 m.
	for idx: int in range(-4, 7):
		var band_y: float = float(idx) * 0.10
		var band := CylinderMesh.new()
		band.top_radius = 0.116
		band.bottom_radius = 0.116
		band.height = 0.096
		band.radial_segments = 24
		var mat: StandardMaterial3D = ivory if (idx % 2 == 0) else crimson
		_add_mesh(post_root, band, mat, Vector3(0.0, band_y, 0.0))

	# Calm mean-waterline brass reference ring at y = 0.00 m.
	var zero_ring := TorusMesh.new()
	zero_ring.inner_radius = 0.106
	zero_ring.outer_radius = 0.129
	zero_ring.rings = 24
	zero_ring.ring_segments = 12
	_add_mesh(post_root, zero_ring, brass, Vector3(0.0, 0.0, 0.0))

	# Thin dark separator ticks at +/- 0.20 m and +/- 0.40 m for instant reading.
	for tick_y: float in [-0.40, -0.20, 0.20, 0.40]:
		var tick := TorusMesh.new()
		tick.inner_radius = 0.108
		tick.outer_radius = 0.123
		tick.rings = 24
		tick.ring_segments = 10
		_add_mesh(post_root, tick, iron, Vector3(0.0, tick_y, 0.0))

	# Flat painted gauge board mounted on the camera-facing side of the piling.
	var board_holder := Node3D.new()
	board_holder.rotation.y = 0.72
	post_root.add_child(board_holder)

	var board_back := BoxMesh.new()
	board_back.size = Vector3(0.14, 1.14, 0.026)
	_add_mesh(board_holder, board_back, dark_wood, Vector3(0.0, 0.10, 0.116))

	for idx: int in range(-4, 7):
		var seg_y: float = float(idx) * 0.10
		var left_box := BoxMesh.new()
		left_box.size = Vector3(0.058, 0.098, 0.012)
		var right_box := BoxMesh.new()
		right_box.size = Vector3(0.058, 0.098, 0.012)
		var even: bool = (idx % 2 == 0)
		_add_mesh(board_holder, left_box, ivory if even else crimson, Vector3(-0.030, seg_y, 0.130))
		_add_mesh(board_holder, right_box, crimson if even else ivory, Vector3(0.030, seg_y, 0.130))

	var zero_bar := BoxMesh.new()
	zero_bar.size = Vector3(0.148, 0.022, 0.020)
	_add_mesh(board_holder, zero_bar, brass, Vector3(0.0, 0.0, 0.134))

	# Iron mooring bracket and ring facing the raft.
	var ring_anchor := Node3D.new()
	ring_anchor.name = "MooringRing"
	var to_raft := (RAFT_ANCHOR - PILING_POS).normalized()
	ring_anchor.position = Vector3(to_raft.x * 0.145, 0.56, to_raft.z * 0.145)
	post_root.add_child(ring_anchor)

	var collar := CylinderMesh.new()
	collar.top_radius = 0.118
	collar.bottom_radius = 0.118
	collar.height = 0.045
	collar.radial_segments = 20
	_add_mesh(post_root, collar, iron, Vector3(0.0, 0.56, 0.0))

	var ring := TorusMesh.new()
	ring.inner_radius = 0.028
	ring.outer_radius = 0.045
	ring.rings = 16
	ring.ring_segments = 10
	_add_mesh(ring_anchor, ring, iron, Vector3.ZERO, Vector3(PI * 0.5, atan2(to_raft.x, to_raft.z), 0.0))

	return ring_anchor


func _build_wooden_raft(parent: Node3D) -> Dictionary:
	var raft := Node3D.new()
	raft.name = "WoodenRaft"
	raft.position = RAFT_ANCHOR
	raft.rotation.y = RAFT_YAW
	parent.add_child(raft)

	var log_colors: Array[Color] = [
		Color("7c5334"),
		Color("6c472c"),
		Color("865c3b"),
		Color("724c30"),
		Color("7e5536"),
	]
	var log_lengths: Array[float] = [1.42, 1.50, 1.54, 1.48, 1.40]
	var end_grain := _make_mat(Color("9a734c"), 0.88, 0.0)
	var plank_mat := _make_mat(Color("8f6743"), 0.84, 0.0)
	var trim_wood := _make_mat(Color("5b3d26"), 0.88, 0.0)
	var crate_panel := _make_mat(Color("a37c52"), 0.85, 0.0)
	var rope_mat := _make_mat(Color("b09872"), 0.94, 0.0)
	var iron := _make_mat(Color("2f343a"), 0.45, 0.80)
	var brass := _make_mat(Color("c99842"), 0.28, 0.85)
	var lantern_glass := _make_mat(Color("ffe0a3"), 0.15, 0.0, Color("ffbe59"), 2.5)
	var pennant_mat := _make_mat(Color("c43929"), 0.72, 0.0)
	pennant_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	# Five lashed cedar hull logs.
	for i: int in range(5):
		var lx: float = (float(i) - 2.0) * 0.215
		var length: float = log_lengths[i]
		var mat := _make_mat(log_colors[i], 0.86, 0.0)
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.106
		cyl.bottom_radius = 0.109
		cyl.height = length
		cyl.radial_segments = 16
		_add_mesh(raft, cyl, mat, Vector3(lx, 0.0, 0.0), Vector3(PI * 0.5, 0.0, 0.0))

		# Sawn end-grain caps on fore and aft ends.
		var cap := CylinderMesh.new()
		cap.top_radius = 0.095
		cap.bottom_radius = 0.095
		cap.height = 0.012
		cap.radial_segments = 16
		_add_mesh(raft, cap, end_grain, Vector3(lx, 0.0, length * 0.5 + 0.002), Vector3(PI * 0.5, 0.0, 0.0))
		_add_mesh(raft, cap, end_grain, Vector3(lx, 0.0, -length * 0.5 - 0.002), Vector3(PI * 0.5, 0.0, 0.0))

	# Transverse cross-beams fore and aft.
	var beam := BoxMesh.new()
	beam.size = Vector3(1.06, 0.055, 0.105)
	for bz: float in [-0.46, 0.46]:
		_add_mesh(raft, beam, trim_wood, Vector3(0.0, 0.125, bz))
		# Rope lashings around the outer and middle logs.
		for lx: float in [-0.43, 0.0, 0.43]:
			var wrap := TorusMesh.new()
			wrap.inner_radius = 0.102
			wrap.outer_radius = 0.126
			wrap.rings = 16
			wrap.ring_segments = 8
			_add_mesh(raft, wrap, rope_mat, Vector3(lx, 0.025, bz), Vector3(PI * 0.5, 0.0, 0.0))

	# Deck planks across the middle of the raft.
	for p: int in range(4):
		var px: float = (float(p) - 1.5) * 0.23
		var plank := BoxMesh.new()
		plank.size = Vector3(0.195, 0.028, 1.06)
		_add_mesh(raft, plank, plank_mat, Vector3(px, 0.165, 0.0))

	# Bow mooring cleat.
	var cleat := Node3D.new()
	cleat.name = "BowCleat"
	cleat.position = Vector3(-0.08, 0.195, -0.50)
	raft.add_child(cleat)

	var cleat_bar := BoxMesh.new()
	cleat_bar.size = Vector3(0.16, 0.028, 0.036)
	_add_mesh(cleat, cleat_bar, trim_wood, Vector3(0.0, 0.032, 0.0))
	var cleat_post := CylinderMesh.new()
	cleat_post.top_radius = 0.015
	cleat_post.bottom_radius = 0.018
	cleat_post.height = 0.04
	cleat_post.radial_segments = 10
	_add_mesh(cleat, cleat_post, trim_wood, Vector3(-0.035, 0.01, 0.0))
	_add_mesh(cleat, cleat_post, trim_wood, Vector3(0.035, 0.01, 0.0))

	# Small slatted wooden cargo crate aft-left.
	var crate_root := Node3D.new()
	crate_root.position = Vector3(-0.20, 0.18, 0.24)
	crate_root.rotation.y = 0.24
	raft.add_child(crate_root)

	var crate_core := BoxMesh.new()
	crate_core.size = Vector3(0.32, 0.24, 0.28)
	_add_mesh(crate_root, crate_core, crate_panel, Vector3(0.0, 0.12, 0.0))

	var rail_x := BoxMesh.new()
	rail_x.size = Vector3(0.35, 0.032, 0.31)
	_add_mesh(crate_root, rail_x, trim_wood, Vector3(0.0, 0.018, 0.0))
	_add_mesh(crate_root, rail_x, trim_wood, Vector3(0.0, 0.224, 0.0))

	var corner_post := BoxMesh.new()
	corner_post.size = Vector3(0.034, 0.25, 0.034)
	for cx: float in [-0.158, 0.158]:
		for cz: float in [-0.138, 0.138]:
			_add_mesh(crate_root, corner_post, trim_wood, Vector3(cx, 0.125, cz))

	# Coiled hemp rope on the fore-right deck.
	for coil: int in range(3):
		var c_mesh := TorusMesh.new()
		c_mesh.inner_radius = 0.055 - float(coil) * 0.008
		c_mesh.outer_radius = 0.092 - float(coil) * 0.006
		c_mesh.rings = 18
		c_mesh.ring_segments = 8
		_add_mesh(raft, c_mesh, rope_mat, Vector3(0.24, 0.19 + float(coil) * 0.022, -0.26))

	# Slender wooden mast with iron step collar.
	var mast_pos := Vector3(0.14, 0.175, -0.06)
	var mast_socket := BoxMesh.new()
	mast_socket.size = Vector3(0.13, 0.06, 0.13)
	_add_mesh(raft, mast_socket, trim_wood, mast_pos + Vector3(0.0, 0.03, 0.0))

	var mast := CylinderMesh.new()
	mast.top_radius = 0.019
	mast.bottom_radius = 0.029
	mast.height = 1.28
	mast.radial_segments = 14
	_add_mesh(raft, mast, trim_wood, mast_pos + Vector3(0.0, 0.64, 0.0))

	for my: float in [0.16, 0.94]:
		var m_band := CylinderMesh.new()
		m_band.top_radius = 0.029
		m_band.bottom_radius = 0.029
		m_band.height = 0.035
		m_band.radial_segments = 14
		_add_mesh(raft, m_band, iron, mast_pos + Vector3(0.0, my, 0.0))

	var finial := SphereMesh.new()
	finial.radius = 0.032
	finial.height = 0.064
	_add_mesh(raft, finial, brass, mast_pos + Vector3(0.0, 1.30, 0.0))

	# Short cross-arm with brass river lantern.
	var arm := CylinderMesh.new()
	arm.top_radius = 0.013
	arm.bottom_radius = 0.015
	arm.height = 0.30
	arm.radial_segments = 10
	_add_mesh(raft, arm, trim_wood, mast_pos + Vector3(-0.12, 0.94, 0.0), Vector3(0.0, 0.0, PI * 0.5))

	var lantern := Node3D.new()
	lantern.position = mast_pos + Vector3(-0.24, 0.80, 0.0)
	raft.add_child(lantern)

	var l_base := CylinderMesh.new()
	l_base.top_radius = 0.055
	l_base.bottom_radius = 0.062
	l_base.height = 0.028
	l_base.radial_segments = 12
	_add_mesh(lantern, l_base, brass, Vector3(0.0, -0.075, 0.0))

	var l_cap := CylinderMesh.new()
	l_cap.top_radius = 0.018
	l_cap.bottom_radius = 0.068
	l_cap.height = 0.052
	l_cap.radial_segments = 12
	_add_mesh(lantern, l_cap, brass, Vector3(0.0, 0.088, 0.0))

	var l_core := CylinderMesh.new()
	l_core.top_radius = 0.044
	l_core.bottom_radius = 0.044
	l_core.height = 0.12
	l_core.radial_segments = 12
	_add_mesh(lantern, l_core, lantern_glass, Vector3.ZERO)

	var l_strut := CylinderMesh.new()
	l_strut.top_radius = 0.005
	l_strut.bottom_radius = 0.005
	l_strut.height = 0.14
	l_strut.radial_segments = 6
	for a_idx: int in range(4):
		var ang: float = float(a_idx) * PI * 0.5 + PI * 0.25
		_add_mesh(lantern, l_strut, brass, Vector3(cos(ang) * 0.05, 0.0, sin(ang) * 0.05))

	var lamp_light := OmniLight3D.new()
	lamp_light.light_color = Color("ffc878")
	lamp_light.light_energy = 0.45
	lamp_light.light_specular = 0.20
	lamp_light.omni_range = 3.0
	lamp_light.omni_attenuation = 1.8
	lamp_light.shadow_enabled = false
	lantern.add_child(lamp_light)

	# Dynamic cloth wind pennant near the top of the mast.
	var pennant_pivot := Node3D.new()
	pennant_pivot.name = "WindPennantPivot"
	pennant_pivot.position = mast_pos + Vector3(0.0, 1.18, 0.0)
	raft.add_child(pennant_pivot)

	var pennant_mesh := ArrayMesh.new()
	var pennant_mi := MeshInstance3D.new()
	pennant_mi.mesh = pennant_mesh
	pennant_mi.material_override = pennant_mat
	pennant_pivot.add_child(pennant_mi)

	return {
		"root": raft,
		"cleat": cleat,
		"pennant_pivot": pennant_pivot,
		"pennant_mesh": pennant_mesh,
	}


func _build_cork_buoy(parent: Node3D) -> Dictionary:
	var buoy := Node3D.new()
	buoy.name = "CorkBuoy"
	buoy.position = BUOY_ANCHOR
	buoy.scale = Vector3.ONE * 1.15
	parent.add_child(buoy)

	var cork_light := _make_mat(Color("c49660"), 0.90, 0.0)
	var cork_dark := _make_mat(Color("a87b48"), 0.92, 0.0)
	var crimson := _make_mat(Color("b8352a"), 0.48, 0.0)
	var ivory := _make_mat(Color("f0eadb"), 0.55, 0.0)
	var iron := _make_mat(Color("2b3036"), 0.42, 0.82)
	var brass := _make_mat(Color("d8a64a"), 0.26, 0.85)
	var ribbon_mat := _make_mat(Color("e8b948"), 0.65, 0.0)
	ribbon_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	# Submerged ballast keel below waterline (visible refracted through clear water).
	var keel := CylinderMesh.new()
	keel.top_radius = 0.16
	keel.bottom_radius = 0.05
	keel.height = 0.34
	keel.radial_segments = 18
	_add_mesh(buoy, keel, iron, Vector3(0.0, -0.22, 0.0))

	# Stacked cork float rings separated by iron bands.
	var ring_specs: Array[Array] = [
		[-0.04, 0.23, 0.21, 0.085, cork_dark],
		[0.045, 0.245, 0.235, 0.085, cork_light],
		[0.125, 0.22, 0.24, 0.08, cork_dark],
	]
	for spec: Array in ring_specs:
		var cyl := CylinderMesh.new()
		cyl.top_radius = float(spec[1])
		cyl.bottom_radius = float(spec[2])
		cyl.height = float(spec[3])
		cyl.radial_segments = 22
		_add_mesh(buoy, cyl, spec[4] as Material, Vector3(0.0, float(spec[0]), 0.0))

	for by: float in [0.002, 0.088]:
		var strap := TorusMesh.new()
		strap.inner_radius = 0.222
		strap.outer_radius = 0.252
		strap.rings = 24
		strap.ring_segments = 10
		_add_mesh(buoy, strap, iron, Vector3(0.0, by, 0.0))

	# Painted red-and-ivory conical collar above the cork rings.
	var cone_low := CylinderMesh.new()
	cone_low.top_radius = 0.155
	cone_low.bottom_radius = 0.21
	cone_low.height = 0.10
	cone_low.radial_segments = 22
	_add_mesh(buoy, cone_low, crimson, Vector3(0.0, 0.21, 0.0))

	var cone_hi := CylinderMesh.new()
	cone_hi.top_radius = 0.08
	cone_hi.bottom_radius = 0.155
	cone_hi.height = 0.09
	cone_hi.radial_segments = 22
	_add_mesh(buoy, cone_hi, ivory, Vector3(0.0, 0.30, 0.0))

	# Slender spindle mast with crossed brass cage daymark.
	var spindle := CylinderMesh.new()
	spindle.top_radius = 0.015
	spindle.bottom_radius = 0.022
	spindle.height = 0.88
	spindle.radial_segments = 12
	_add_mesh(buoy, spindle, iron, Vector3(0.0, 0.72, 0.0))

	for rot_y: float in [0.0, PI * 0.5]:
		var hoop := TorusMesh.new()
		hoop.inner_radius = 0.088
		hoop.outer_radius = 0.105
		hoop.rings = 20
		hoop.ring_segments = 8
		_add_mesh(buoy, hoop, brass, Vector3(0.0, 1.02, 0.0), Vector3(PI * 0.5, rot_y, 0.0))

	var top_orb := SphereMesh.new()
	top_orb.radius = 0.044
	top_orb.height = 0.088
	_add_mesh(buoy, top_orb, crimson, Vector3(0.0, 1.16, 0.0))

	var ribbon_pivot := Node3D.new()
	ribbon_pivot.position = Vector3(0.0, 0.86, 0.0)
	buoy.add_child(ribbon_pivot)

	var ribbon_mesh := ArrayMesh.new()
	var ribbon_mi := MeshInstance3D.new()
	ribbon_mi.mesh = ribbon_mesh
	ribbon_mi.material_override = ribbon_mat
	ribbon_pivot.add_child(ribbon_mi)

	return {
		"root": buoy,
		"ribbon_pivot": ribbon_pivot,
		"ribbon_mesh": ribbon_mesh,
	}


class _BuoyancyRig extends Node:
	var waves: Node
	var camera: Camera3D
	var raft: Node3D
	var raft_cleat: Node3D
	var pennant_pivot: Node3D
	var pennant_mesh: ArrayMesh
	var buoy: Node3D
	var buoy_ribbon_pivot: Node3D
	var buoy_ribbon_mesh: ArrayMesh
	var piling_ring: Node3D
	var rope_mesh: ArrayMesh
	var wind: Vector2
	var raft_anchor: Vector3
	var raft_yaw: float
	var buoy_anchor: Vector3

	var _time := 0.0
	var _raft_normal := Vector3.UP
	var _buoy_normal := Vector3.UP
	var _raft_height := 0.0
	var _buoy_height := 0.0
	var _initialized := false

	const CAM_START := Vector3(5.05, 2.75, 5.25)
	const CAM_END := Vector3(4.55, 2.68, 5.65)
	const CAM_TARGET := Vector3(1.10, 0.14, 1.30)

	func _unhandled_key_input(event: InputEvent) -> void:
		if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
			get_tree().quit()

	func snap_initial() -> void:
		_initialized = false
		_update_scene(0.0)

	func _physics_process(delta: float) -> void:
		_time += delta
		_update_scene(delta)

	func _update_scene(delta: float) -> void:
		var wind_dir := Vector3(wind.x, 0.0, wind.y).normalized()
		var blend: float = 1.0 if (not _initialized or delta <= 0.0) else (1.0 - exp(-14.0 * delta))

		# Update raft using sample_surface across its hull footprint.
		var raft_yaw_basis := Basis(Vector3.UP, raft_yaw + sin(_time * 0.65) * 0.035)
		var c_sample: Dictionary = waves.call(&"sample_surface", raft_anchor)
		if not c_sample.is_empty():
			var c_vel: Vector3 = c_sample["velocity"] as Vector3
			# Subtle horizontal orbital wave surge along the wind axis.
			var surge: float = clampf(-c_vel.y * 0.095, -0.10, 0.10)
			var raft_xz := raft_anchor + wind_dir * surge
			var offsets: Array[Vector3] = [
				Vector3.ZERO,
				Vector3(0.0, 0.0, -0.58),
				Vector3(0.0, 0.0, 0.58),
				Vector3(-0.42, 0.0, 0.0),
				Vector3(0.42, 0.0, 0.0),
			]
			var weights: Array[float] = [0.36, 0.16, 0.16, 0.16, 0.16]
			var sum_h := 0.0
			var sum_w := 0.0
			var h_pts: Array[float] = [0.0, 0.0, 0.0, 0.0, 0.0]
			var center_n: Vector3 = c_sample["normal"] as Vector3
			for i: int in range(offsets.size()):
				var wp: Vector3 = raft_xz + raft_yaw_basis * offsets[i]
				var sp: Dictionary = waves.call(&"sample_surface", wp)
				if not sp.is_empty():
					var sh: float = float(sp["height"])
					h_pts[i] = sh
					sum_h += sh * weights[i]
					sum_w += weights[i]
					if i == 0:
						center_n = sp["normal"] as Vector3
				else:
					h_pts[i] = float(c_sample["height"])
			var target_h: float = (sum_h / maxf(sum_w, 0.001)) - 0.015
			var fore_vec: Vector3 = raft_yaw_basis * Vector3(0.0, h_pts[1] - h_pts[2], -1.16)
			var side_vec: Vector3 = raft_yaw_basis * Vector3(0.84, h_pts[4] - h_pts[3], 0.0)
			var hull_n: Vector3 = fore_vec.cross(side_vec).normalized()
			if hull_n.y < 0.0:
				hull_n = -hull_n
			var target_n: Vector3 = hull_n.lerp(center_n, 0.35).normalized()

			_raft_height = lerpf(_raft_height, target_h, blend) if _initialized else target_h
			_raft_normal = _raft_normal.slerp(target_n, blend).normalized() if _initialized else target_n
			raft.global_position = Vector3(raft_xz.x, _raft_height, raft_xz.z)
			var tilt := Quaternion(Vector3.UP, _raft_normal)
			raft.global_basis = Basis(tilt) * raft_yaw_basis

		# Update upstream cork buoy directly from sample_surface.
		var b_sample: Dictionary = waves.call(&"sample_surface", buoy_anchor)
		if not b_sample.is_empty():
			var b_vel: Vector3 = b_sample["velocity"] as Vector3
			var b_surge: float = clampf(-b_vel.y * 0.10, -0.10, 0.10)
			var buoy_xz := buoy_anchor + wind_dir * b_surge
			var bs: Dictionary = waves.call(&"sample_surface", buoy_xz)
			if bs.is_empty():
				bs = b_sample
			var target_bh: float = float(bs["height"]) - 0.015
			var target_bn: Vector3 = (bs["normal"] as Vector3).normalized()
			_buoy_height = lerpf(_buoy_height, target_bh, blend) if _initialized else target_bh
			_buoy_normal = _buoy_normal.slerp(target_bn, blend).normalized() if _initialized else target_bn
			buoy.global_position = Vector3(buoy_xz.x, _buoy_height, buoy_xz.z)
			var b_tilt := Quaternion(Vector3.UP, _buoy_normal)
			buoy.global_basis = Basis(b_tilt) * Basis(Vector3.UP, sin(_time * 0.5) * 0.15)

		_initialized = true

		# Align wind pennants downwind in world space and animate cloth ripple.
		_orient_downwind(pennant_pivot, wind_dir)
		_update_flag_mesh(pennant_mesh, 0.64, 0.17, 14, _time, 0.0)
		_orient_downwind(buoy_ribbon_pivot, wind_dir)
		_update_flag_mesh(buoy_ribbon_mesh, 0.34, 0.065, 10, _time, 1.9)

		# Update slack catenary mooring rope between fixed piling and bobbing raft.
		_update_rope_mesh(piling_ring.global_position, raft_cleat.global_position + Vector3(0.0, 0.03, 0.0))

		# Gentle continuous camera parallax glide.
		var cam_t: float = 0.5 - 0.5 * cos(_time * (PI / 6.5))
		camera.global_position = CAM_START.lerp(CAM_END, cam_t)
		camera.look_at(CAM_TARGET, Vector3.UP)

	func _orient_downwind(pivot: Node3D, wind_dir: Vector3) -> void:
		var fwd := wind_dir.normalized()
		var right := Vector3.UP.cross(fwd).normalized()
		var up := fwd.cross(right).normalized()
		pivot.global_basis = Basis(right, up, fwd)

	func _update_flag_mesh(mesh: ArrayMesh, length: float, height: float, segs: int, t: float, phase_offset: float) -> void:
		var verts := PackedVector3Array()
		var normals := PackedVector3Array()
		var indices := PackedInt32Array()
		var speed: float = wind.length()
		for i: int in range(segs + 1):
			var u: float = float(i) / float(segs)
			var z: float = u * length
			var half_h: float = height * 0.5 * lerpf(1.0, 0.16, u)
			var wave_x: float = sin(u * 8.5 - t * (speed * 0.95) + phase_offset) * 0.055 * pow(u, 1.25)
			wave_x += sin(u * 15.0 - t * (speed * 1.45) + phase_offset * 1.7) * 0.018 * u
			var droop_y: float = -0.025 * u * u
			verts.append(Vector3(wave_x, half_h + droop_y, z))
			verts.append(Vector3(wave_x, -half_h + droop_y, z))
			var slope: float = cos(u * 8.5 - t * (speed * 0.95) + phase_offset) * 0.35 * u
			var n := Vector3(1.0, 0.0, -slope).normalized()
			normals.append(n)
			normals.append(n)
			if i < segs:
				var base: int = i * 2
				indices.append(base)
				indices.append(base + 2)
				indices.append(base + 1)
				indices.append(base + 1)
				indices.append(base + 2)
				indices.append(base + 3)
		mesh.clear_surfaces()
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_INDEX] = indices
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	func _update_rope_mesh(a: Vector3, b: Vector3) -> void:
		var segs := 18
		var sides := 6
		var radius := 0.014
		var dist: float = a.distance_to(b)
		var rope_len: float = 1.36
		var slack: float = maxf(0.05, sqrt(maxf(0.0, rope_len * rope_len - dist * dist)) * 0.34)
		var centers: Array[Vector3] = []
		for i: int in range(segs + 1):
			var u: float = float(i) / float(segs)
			var p: Vector3 = a.lerp(b, u)
			p.y -= sin(u * PI) * slack
			centers.append(p)
		var verts := PackedVector3Array()
		var normals := PackedVector3Array()
		var indices := PackedInt32Array()
		for i: int in range(segs + 1):
			var prev_p: Vector3 = centers[maxi(i - 1, 0)]
			var next_p: Vector3 = centers[mini(i + 1, segs)]
			var tang: Vector3 = (next_p - prev_p).normalized()
			var ref_up := Vector3.UP if absf(tang.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
			var side_a: Vector3 = tang.cross(ref_up).normalized()
			var side_b: Vector3 = side_a.cross(tang).normalized()
			for s: int in range(sides):
				var ang: float = float(s) * TAU / float(sides)
				var n: Vector3 = side_a * cos(ang) + side_b * sin(ang)
				verts.append(centers[i] + n * radius)
				normals.append(n)
			if i < segs:
				var row0: int = i * sides
				var row1: int = (i + 1) * sides
				for s: int in range(sides):
					var sn: int = (s + 1) % sides
					indices.append(row0 + s)
					indices.append(row1 + s)
					indices.append(row0 + sn)
					indices.append(row0 + sn)
					indices.append(row1 + s)
					indices.append(row1 + sn)
		rope_mesh.clear_surfaces()
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_INDEX] = indices
		rope_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
