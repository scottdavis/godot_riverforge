@tool
extends RefCounted
## Interactive 3D click-to-trace shoreline drawer for RiverforgeBasin.
##
## Traces a simple closed polygon on the selected basin's local y = 0 plane,
## rendering live unowned 3D preview geometry (translucent fill, outline lines,
## and vertex/cursor dots) without modifying scene ownership.

signal state_changed

const Basin = preload("res://addons/riverforge/basin.gd")
const Lake = preload("res://addons/riverforge/lake.gd")

const MIN_POINTS := 3
const MAX_POINTS := 256
const CLOSE_PIXEL_RADIUS := 18.0
const MIN_POINT_SPACING := 0.05
const MAX_RAY_DISTANCE := 4000.0
const PREVIEW_NODE_NAME := "__RiverforgeBasinDrawPreview"

const COLOR_FILL := Color(0.14, 0.62, 0.80, 0.38)
const COLOR_EDGE := Color(0.28, 0.94, 1.0, 1.0)
const COLOR_RUBBER_VALID := Color(1.0, 0.90, 0.40, 0.95)
const COLOR_RUBBER_CLOSE := Color(0.32, 0.98, 0.48, 1.0)
const COLOR_RUBBER_INVALID := Color(1.0, 0.34, 0.34, 1.0)
const COLOR_CLOSE_HINT := Color(0.45, 0.88, 1.0, 0.55)
const COLOR_CLOSE_HINT_INVALID := Color(1.0, 0.34, 0.34, 0.72)

var _plugin: EditorPlugin = null
var _basin: Basin = null
var _active: bool = false
var _points: PackedVector2Array = PackedVector2Array()
var _hover_local: Vector2 = Vector2.ZERO
var _has_hover: bool = false
var _hover_closes: bool = false
var _last_error: String = ""
var _camera_pos: Vector3 = Vector3.ZERO
var _has_camera: bool = false

var _preview_root: Node3D = null
var _fill_mi: MeshInstance3D = null
var _outline_mi: MeshInstance3D = null
var _dots_root: Node3D = null
var _cursor_mi: MeshInstance3D = null

var _fill_mat: StandardMaterial3D = null
var _outline_mat: StandardMaterial3D = null
var _dot_mat: StandardMaterial3D = null
var _start_dot_mat: StandardMaterial3D = null
var _close_valid_mat: StandardMaterial3D = null
var _close_invalid_mat: StandardMaterial3D = null
var _cursor_mat: StandardMaterial3D = null
var _dot_mesh: SphereMesh = null


func _init(plugin: EditorPlugin = null) -> void:
	_plugin = plugin


func is_active() -> bool:
	return _active


func is_drawing_basin(basin: Basin) -> bool:
	return _active and basin != null and _basin == basin


func get_basin() -> Basin:
	return _basin if _active else null


func point_count() -> int:
	return _points.size()


func can_commit() -> bool:
	return _active and is_instance_valid(_basin) and _basin.is_inside_tree() and _basin.channels.is_empty() and _is_valid_polygon(_points)


func begin(basin: Basin) -> bool:
	if not is_instance_valid(basin) or not basin.is_inside_tree():
		return false
	if not basin.channels.is_empty():
		_last_error = "Remove existing straight channels before drawing water."
		state_changed.emit()
		return false

	_basin = basin
	_active = true
	_points = PackedVector2Array()
	_hover_local = Vector2.ZERO
	_has_hover = false
	_hover_closes = false
	_last_error = ""

	var viewport := EditorInterface.get_editor_viewport_3d(0)
	if viewport != null:
		var cam := viewport.get_camera_3d()
		if cam != null:
			_camera_pos = cam.global_position
			_has_camera = true

	_ensure_preview_nodes()
	_rebuild_preview()
	state_changed.emit()
	return true


func cancel() -> void:
	var was_active := _active or is_instance_valid(_preview_root) or not _last_error.is_empty()
	_active = false
	_basin = null
	_points = PackedVector2Array()
	_hover_local = Vector2.ZERO
	_has_hover = false
	_hover_closes = false
	_last_error = ""
	_destroy_preview()
	if was_active:
		state_changed.emit()


func cleanup() -> void:
	cancel()
	_plugin = null


func undo_last_point() -> void:
	if not _active or _points.is_empty():
		return
	_points.resize(_points.size() - 1)
	_hover_closes = false
	_last_error = ""
	_rebuild_preview()
	state_changed.emit()


func commit() -> bool:
	if not _active or not is_instance_valid(_basin) or not _basin.is_inside_tree():
		cancel()
		return false
	if not _basin.channels.is_empty():
		_last_error = "Remove existing straight channels before committing drawn water."
		state_changed.emit()
		return false
	if _points.size() < MIN_POINTS:
		_last_error = "Place at least %d points before finishing." % MIN_POINTS
		state_changed.emit()
		return false
	if _points.size() > MAX_POINTS:
		_last_error = "Shoreline cannot exceed %d points." % MAX_POINTS
		state_changed.emit()
		return false
	if not _is_valid_polygon(_points):
		_last_error = "Outline must be a simple non-intersecting polygon."
		state_changed.emit()
		return false

	var target: Basin = _basin
	var previous: PackedVector2Array = target.shoreline.duplicate()
	var committed: PackedVector2Array = _points.duplicate()
	var action_name: String = "Redraw basin water" if not previous.is_empty() else "Draw basin water"

	if _plugin != null:
		var history: EditorUndoRedoManager = _plugin.get_undo_redo()
		history.create_action(action_name, UndoRedo.MERGE_DISABLE, target)
		history.add_do_property(target, &"shoreline", committed)
		history.add_undo_property(target, &"shoreline", previous)
		history.commit_action()
	else:
		target.shoreline = committed

	cancel()
	return true


func get_status_text() -> String:
	if not _last_error.is_empty():
		return _last_error
	if not _active:
		return ""
	var count := _points.size()
	if count == 0:
		return "Click on the basin plane to place point 1. Esc cancels."
	if count < MIN_POINTS:
		return "%d pt(s) placed. Click %d more to fill. Backspace removes, Esc cancels." % [count, MIN_POINTS - count]
	var valid := _is_valid_polygon(_points)
	if count >= MAX_POINTS:
		if valid:
			return "%d / %d pts (max). Click first point or press Enter to finish." % [count, MAX_POINTS]
		return "%d / %d pts (max, invalid outline). Press Backspace to remove points." % [count, MAX_POINTS]
	if _hover_closes:
		if valid:
			return "%d pts. Click first point or press Enter to finish." % count
		return "%d pts. Outline self-intersects; press Backspace to remove points." % count
	if valid:
		return "%d pts. Click first point or press Enter to finish. Backspace removes, Esc cancels." % count
	return "%d pts (invalid outline). Keep tracing or press Backspace to remove points." % count


func draw_overlay(overlay: Control) -> void:
	if not _active or not is_instance_valid(_basin) or not _basin.is_inside_tree():
		return
	var font := ThemeDB.fallback_font
	var font_size := 14
	var text := "Draw Water: " + get_status_text()
	var text_size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var rect := Rect2(14.0, 44.0, maxf(320.0, text_size.x + 28.0), 34.0)
	var border_col := COLOR_EDGE
	if not _last_error.is_empty() or (_points.size() >= MIN_POINTS and not _is_valid_polygon(_points)):
		border_col = COLOR_RUBBER_INVALID
	elif _hover_closes and _points.size() >= MIN_POINTS:
		border_col = COLOR_RUBBER_CLOSE
	overlay.draw_rect(rect, Color(0.03, 0.07, 0.11, 0.9))
	overlay.draw_rect(rect, border_col, false, 1.5)
	overlay.draw_string(font, Vector2(rect.position.x + 12.0, rect.position.y + 22.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)


func handle_input(camera: Camera3D, event: InputEvent) -> int:
	if not _active:
		return EditorPlugin.AFTER_GUI_INPUT_PASS
	if not is_instance_valid(_basin) or not _basin.is_inside_tree():
		cancel()
		return EditorPlugin.AFTER_GUI_INPUT_PASS
	if camera == null:
		return EditorPlugin.AFTER_GUI_INPUT_PASS

	_camera_pos = camera.global_position
	_has_camera = true

	# Never block 3D viewport camera navigation (RMB freelook, MMB orbit/pan).
	if Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) or Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE):
		return EditorPlugin.AFTER_GUI_INPUT_PASS

	if event is InputEventKey:
		var key_event := event as InputEventKey
		if not key_event.pressed:
			return EditorPlugin.AFTER_GUI_INPUT_PASS
		if key_event.keycode == KEY_ESCAPE:
			if not key_event.echo:
				cancel()
			return EditorPlugin.AFTER_GUI_INPUT_STOP
		if key_event.keycode == KEY_ENTER or key_event.keycode == KEY_KP_ENTER:
			if not key_event.echo:
				commit()
			return EditorPlugin.AFTER_GUI_INPUT_STOP
		if key_event.keycode == KEY_BACKSPACE or key_event.keycode == KEY_DELETE:
			if not _points.is_empty():
				undo_last_point()
			return EditorPlugin.AFTER_GUI_INPUT_STOP
		if key_event.keycode == KEY_Z and key_event.ctrl_pressed and not key_event.shift_pressed and not key_event.alt_pressed:
			if not _points.is_empty():
				undo_last_point()
				return EditorPlugin.AFTER_GUI_INPUT_STOP
		return EditorPlugin.AFTER_GUI_INPUT_PASS

	if event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		_update_hover(camera, motion.position)
		return EditorPlugin.AFTER_GUI_INPUT_PASS

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			return EditorPlugin.AFTER_GUI_INPUT_PASS
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and not mb.alt_pressed and not mb.ctrl_pressed and not mb.shift_pressed:
			_update_hover(camera, mb.position)
			if _hover_closes and _points.size() >= MIN_POINTS:
				commit()
				return EditorPlugin.AFTER_GUI_INPUT_STOP
			if _has_hover:
				_try_add_point(_hover_local)
			return EditorPlugin.AFTER_GUI_INPUT_STOP

	return EditorPlugin.AFTER_GUI_INPUT_PASS


func _try_add_point(local_xz: Vector2) -> void:
	if _points.size() >= MAX_POINTS:
		_last_error = "Maximum %d points reached. Click first point or press Enter to finish." % MAX_POINTS
		state_changed.emit()
		return
	if not _points.is_empty() and local_xz.distance_to(_points[_points.size() - 1]) < MIN_POINT_SPACING:
		return
	_points.append(local_xz)
	_last_error = ""
	_rebuild_preview()
	state_changed.emit()


func _is_valid_polygon(points: PackedVector2Array) -> bool:
	if points.size() < MIN_POINTS or points.size() > MAX_POINTS:
		return false
	return Lake.valid(points)


func _update_hover(camera: Camera3D, mouse_pos: Vector2) -> void:
	var prev_closes := _hover_closes
	_hover_closes = false

	if _points.size() >= MIN_POINTS:
		var first_world := _basin.to_global(Vector3(_points[0].x, 0.0, _points[0].y))
		if not camera.is_position_behind(first_world):
			if camera.unproject_position(first_world).distance_to(mouse_pos) <= CLOSE_PIXEL_RADIUS:
				_hover_closes = true
				_hover_local = _points[0]
				_has_hover = true
				_rebuild_preview()
				if prev_closes != _hover_closes:
					state_changed.emit()
				return

	var hit: Variant = _raycast_basin_plane(camera, mouse_pos)
	if hit is Vector2:
		_hover_local = hit as Vector2
		_has_hover = true
	else:
		_has_hover = false

	_rebuild_preview()
	if prev_closes != _hover_closes:
		state_changed.emit()


func _raycast_basin_plane(camera: Camera3D, mouse_pos: Vector2) -> Variant:
	if not is_instance_valid(_basin) or not _basin.is_inside_tree():
		return null
	if is_zero_approx(_basin.global_basis.determinant()):
		return null
	var world_origin := camera.project_ray_origin(mouse_pos)
	var world_dir := camera.project_ray_normal(mouse_pos)
	var inv_xform := _basin.global_transform.affine_inverse()
	var local_origin := inv_xform * world_origin
	var local_dir := inv_xform.basis * world_dir
	if local_dir.length_squared() < 1e-12:
		return null
	var hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(local_origin, local_dir)
	if not (hit is Vector3):
		return null
	var local_hit := hit as Vector3
	var world_hit := _basin.to_global(local_hit)
	if world_origin.distance_to(world_hit) > MAX_RAY_DISTANCE:
		return null
	return Vector2(local_hit.x, local_hit.z)


func _ensure_preview_resources() -> void:
	if _fill_mat == null:
		_fill_mat = StandardMaterial3D.new()
		_fill_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_fill_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_fill_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		_fill_mat.albedo_color = COLOR_FILL
		_fill_mat.render_priority = 10

	if _outline_mat == null:
		_outline_mat = StandardMaterial3D.new()
		_outline_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_outline_mat.vertex_color_use_as_albedo = true
		_outline_mat.no_depth_test = true
		_outline_mat.render_priority = 12

	if _dot_mat == null:
		_dot_mat = _make_dot_material(Color(0.28, 0.94, 1.0, 1.0), 13)
	if _start_dot_mat == null:
		_start_dot_mat = _make_dot_material(Color(1.0, 0.85, 0.25, 1.0), 14)
	if _close_valid_mat == null:
		_close_valid_mat = _make_dot_material(COLOR_RUBBER_CLOSE, 14)
	if _close_invalid_mat == null:
		_close_invalid_mat = _make_dot_material(COLOR_RUBBER_INVALID, 14)
	if _cursor_mat == null:
		_cursor_mat = _make_dot_material(Color(1.0, 1.0, 1.0, 0.95), 14)

	if _dot_mesh == null:
		_dot_mesh = SphereMesh.new()
		_dot_mesh.radius = 0.5
		_dot_mesh.height = 1.0
		_dot_mesh.radial_segments = 12
		_dot_mesh.rings = 6


func _make_dot_material(color: Color, priority: int) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.no_depth_test = true
	mat.render_priority = priority
	mat.albedo_color = color
	return mat


func _ensure_preview_nodes() -> void:
	_ensure_preview_resources()
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return
	if is_instance_valid(_preview_root) and _preview_root.get_parent() == root:
		return

	_destroy_preview()
	var stale := root.get_node_or_null(PREVIEW_NODE_NAME)
	if stale != null and stale.owner == null:
		stale.free()

	_preview_root = Node3D.new()
	_preview_root.name = PREVIEW_NODE_NAME
	_preview_root.top_level = true
	root.add_child(_preview_root)

	_fill_mi = MeshInstance3D.new()
	_fill_mi.name = "FillPreview"
	_fill_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_fill_mi.material_override = _fill_mat
	_preview_root.add_child(_fill_mi)

	_outline_mi = MeshInstance3D.new()
	_outline_mi.name = "OutlinePreview"
	_outline_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_outline_mi.material_override = _outline_mat
	_preview_root.add_child(_outline_mi)

	_dots_root = Node3D.new()
	_dots_root.name = "VertexDots"
	_preview_root.add_child(_dots_root)

	_cursor_mi = MeshInstance3D.new()
	_cursor_mi.name = "CursorDot"
	_cursor_mi.mesh = _dot_mesh
	_cursor_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cursor_mi.material_override = _cursor_mat
	_cursor_mi.visible = false
	_preview_root.add_child(_cursor_mi)


func _destroy_preview() -> void:
	if is_instance_valid(_preview_root):
		_preview_root.queue_free()
	_preview_root = null
	_fill_mi = null
	_outline_mi = null
	_dots_root = null
	_cursor_mi = null


func _rebuild_preview() -> void:
	if not _active or not is_instance_valid(_basin) or not _basin.is_inside_tree():
		return
	_ensure_preview_nodes()
	if not is_instance_valid(_preview_root):
		return

	var up_vec := _basin.global_transform.basis.y
	var up_world := up_vec.normalized() if up_vec.length_squared() > 1e-8 else Vector3.UP
	var fill_lift := up_world * 0.02
	var line_lift := up_world * 0.06

	# 1. Live translucent water surface fill.
	var candidate := _points.duplicate()
	if _has_hover and not _hover_closes and _points.size() >= 2 and _points.size() < MAX_POINTS:
		if _hover_local.distance_to(_points[_points.size() - 1]) >= MIN_POINT_SPACING:
			candidate.append(_hover_local)

	var preview_invalid := false
	var fill_poly := PackedVector2Array()
	var fill_tris := PackedInt32Array()
	if candidate.size() >= MIN_POINTS:
		if _is_valid_polygon(candidate):
			fill_tris = Geometry2D.triangulate_polygon(candidate)
			if not fill_tris.is_empty():
				fill_poly = candidate
		if fill_poly.is_empty():
			preview_invalid = true
			if _points.size() >= MIN_POINTS and _is_valid_polygon(_points):
				var base_tris := Geometry2D.triangulate_polygon(_points)
				if not base_tris.is_empty():
					fill_poly = _points
					fill_tris = base_tris

	if not fill_tris.is_empty():
		var verts := PackedVector3Array()
		verts.resize(fill_tris.size())
		for i in fill_tris.size():
			var pt := fill_poly[fill_tris[i]]
			verts[i] = _basin.to_global(Vector3(pt.x, 0.0, pt.y)) + fill_lift
		var normals := PackedVector3Array()
		normals.resize(verts.size())
		normals.fill(up_world)
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = normals
		var arr_mesh := ArrayMesh.new()
		arr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		_fill_mi.mesh = arr_mesh
		_fill_mi.visible = true
	else:
		_fill_mi.mesh = null
		_fill_mi.visible = false

	# 2. Shoreline outline and live rubber-band lines.
	var imm := ImmediateMesh.new()
	var has_lines := false
	if _points.size() >= 2 or (_points.size() == 1 and _has_hover):
		imm.surface_begin(Mesh.PRIMITIVE_LINES)
		has_lines = true
		for i in range(_points.size() - 1):
			var a := _basin.to_global(Vector3(_points[i].x, 0.0, _points[i].y)) + line_lift
			var b := _basin.to_global(Vector3(_points[i + 1].x, 0.0, _points[i + 1].y)) + line_lift
			imm.surface_set_color(COLOR_EDGE)
			imm.surface_add_vertex(a)
			imm.surface_set_color(COLOR_EDGE)
			imm.surface_add_vertex(b)

		if _has_hover and not _points.is_empty():
			var last_local := _points[_points.size() - 1]
			var last_world := _basin.to_global(Vector3(last_local.x, 0.0, last_local.y)) + line_lift
			var cur_world := _basin.to_global(Vector3(_hover_local.x, 0.0, _hover_local.y)) + line_lift
			var at_limit := not _hover_closes and _points.size() >= MAX_POINTS
			var rubber_col := COLOR_RUBBER_INVALID if (preview_invalid or at_limit) else (COLOR_RUBBER_CLOSE if _hover_closes else COLOR_RUBBER_VALID)
			imm.surface_set_color(rubber_col)
			imm.surface_add_vertex(last_world)
			imm.surface_set_color(rubber_col)
			imm.surface_add_vertex(cur_world)

			if _points.size() >= 2 and not _hover_closes:
				var first_world := _basin.to_global(Vector3(_points[0].x, 0.0, _points[0].y)) + line_lift
				var close_col := COLOR_CLOSE_HINT_INVALID if (preview_invalid or at_limit) else COLOR_CLOSE_HINT
				imm.surface_set_color(close_col)
				imm.surface_add_vertex(cur_world)
				imm.surface_set_color(close_col)
				imm.surface_add_vertex(first_world)
		elif _points.size() >= MIN_POINTS:
			var last_local2 := _points[_points.size() - 1]
			var last_world2 := _basin.to_global(Vector3(last_local2.x, 0.0, last_local2.y)) + line_lift
			var first_world2 := _basin.to_global(Vector3(_points[0].x, 0.0, _points[0].y)) + line_lift
			var loop_col := COLOR_CLOSE_HINT_INVALID if preview_invalid else COLOR_CLOSE_HINT
			imm.surface_set_color(loop_col)
			imm.surface_add_vertex(last_world2)
			imm.surface_set_color(loop_col)
			imm.surface_add_vertex(first_world2)
		imm.surface_end()
	_outline_mi.mesh = imm if has_lines else null
	_outline_mi.visible = has_lines

	# 3. Vertex dots.
	var dot_count := _dots_root.get_child_count()
	while dot_count > _points.size():
		var extra := _dots_root.get_child(dot_count - 1)
		_dots_root.remove_child(extra)
		extra.queue_free()
		dot_count -= 1
	while dot_count < _points.size():
		var dot := MeshInstance3D.new()
		dot.mesh = _dot_mesh
		dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_dots_root.add_child(dot)
		dot_count += 1

	for i in _points.size():
		var dot := _dots_root.get_child(i) as MeshInstance3D
		var wp := _basin.to_global(Vector3(_points[i].x, 0.0, _points[i].y)) + line_lift
		dot.global_position = wp
		var scale_val := _dot_scale_for(wp)
		if i == 0:
			if _hover_closes:
				dot.material_override = _close_invalid_mat if preview_invalid else _close_valid_mat
				dot.scale = Vector3.ONE * (scale_val * 1.65)
			else:
				dot.material_override = _start_dot_mat
				dot.scale = Vector3.ONE * (scale_val * 1.3)
		else:
			dot.material_override = _dot_mat
			dot.scale = Vector3.ONE * scale_val

	# 4. Cursor dot.
	if _has_hover and not _hover_closes:
		var cp := _basin.to_global(Vector3(_hover_local.x, 0.0, _hover_local.y)) + line_lift
		_cursor_mi.global_position = cp
		_cursor_mi.scale = Vector3.ONE * (_dot_scale_for(cp) * 1.1)
		_cursor_mi.visible = true
	else:
		_cursor_mi.visible = false


func _dot_scale_for(world_pos: Vector3) -> float:
	if not _has_camera:
		return 0.5
	return clampf(_camera_pos.distance_to(world_pos) * 0.014, 0.12, 2.5)
