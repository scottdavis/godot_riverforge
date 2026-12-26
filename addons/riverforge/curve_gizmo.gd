@tool
extends EditorNode3DGizmoPlugin

## 3D editor gizmo for RiverforgeRiver: centerline, control points, Bezier
## in/out tangents (distinct colors), and per-point bank half-width handles.

const Ribbon := preload("res://addons/riverforge/river.gd")

const HANDLE_STRIDE: int = 5
const HANDLE_POINT: int = 0
const HANDLE_IN: int = 1
const HANDLE_OUT: int = 2
const HANDLE_BANK_LEFT: int = 3
const HANDLE_BANK_RIGHT: int = 4

const SHAPE_CIRCLE: int = 0
const SHAPE_DIAMOND: int = 1
const SHAPE_SQUARE: int = 2

const MIN_HALF_WIDTH: float = 0.05
const MIN_SUBSTEPS: int = 8
const MAX_SUBSTEPS: int = 32
const SUBSTEP_INTERVAL: float = 0.75
const ZERO_TANGENT_STUB: float = 0.45
const PARALLEL_PLANE_DOT: float = 0.12

const MAT_CENTERLINE_SELECTED: String = "riverforge_centerline_selected"
const MAT_CENTERLINE_UNSELECTED: String = "riverforge_centerline_unselected"
const MAT_TANGENT_IN: String = "riverforge_tangent_in"
const MAT_TANGENT_OUT: String = "riverforge_tangent_out"
const MAT_BANK_BAR: String = "riverforge_bank_bar"
const MAT_HANDLE_POINT: String = "riverforge_handle_point"
const MAT_HANDLE_IN: String = "riverforge_handle_in"
const MAT_HANDLE_OUT: String = "riverforge_handle_out"
const MAT_HANDLE_BANK: String = "riverforge_handle_bank"

const COLOR_CENTERLINE_SELECTED: Color = Color(0.42, 0.96, 1.0, 0.98)
const COLOR_CENTERLINE_UNSELECTED: Color = Color(0.22, 0.78, 0.92, 0.72)
const COLOR_POINT_HANDLE: Color = Color(0.98, 0.99, 1.0, 1.0)
const COLOR_TANGENT_IN: Color = Color(1.0, 0.64, 0.18, 0.92)
const COLOR_TANGENT_OUT: Color = Color(0.98, 0.36, 0.76, 0.92)
const COLOR_BANK: Color = Color(0.28, 0.95, 0.56, 0.88)

var _editor_plugin: EditorPlugin = null
var _suppressed_river: Ribbon = null

var _drag_active: bool = false
var _drag_river: Ribbon = null
var _drag_handle_id: int = -1
var _drag_anchor_local: Vector3 = Vector3.ZERO
var _drag_point_local: Vector3 = Vector3.ZERO
var _drag_bank_axis: Vector3 = Vector3.RIGHT
var _drag_paired_seam: bool = false
var _drag_restore_pair_pos: Vector3 = Vector3.ZERO
var _drag_restore_widths: PackedFloat32Array = PackedFloat32Array()


func _init(plugin: EditorPlugin = null) -> void:
	_editor_plugin = plugin
	_init_materials()


func clear_plugin() -> void:
	_reset_drag_state()
	_suppressed_river = null
	_editor_plugin = null


func set_suppressed_river(river: Ribbon) -> void:
	var previous: Ribbon = _suppressed_river
	if previous == river:
		return
	_suppressed_river = river
	if _drag_active and _drag_river == river:
		_reset_drag_state()
	if is_instance_valid(previous) and previous.is_inside_tree():
		previous.update_gizmos()
	if is_instance_valid(river) and river.is_inside_tree():
		river.update_gizmos()


func _has_gizmo(for_node_3d: Node3D) -> bool:
	return for_node_3d is Ribbon


func _get_gizmo_name() -> String:
	return "RiverforgeRiver"


func _get_priority() -> int:
	return 1


func _is_handle_highlighted(gizmo: EditorNode3DGizmo, handle_id: int, secondary: bool) -> bool:
	if secondary or not _drag_active:
		return false
	return gizmo.get_node_3d() == _drag_river and handle_id == _drag_handle_id


func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var node: Node3D = gizmo.get_node_3d()
	if not (node is Ribbon):
		return
	var river: Ribbon = node as Ribbon
	var curve: Curve3D = river.curve
	if curve == null or curve.point_count <= 0:
		return

	var count: int = curve.point_count
	var paired_seam: bool = _has_paired_seam(curve)
	var implicit_closed: bool = curve.closed and not paired_seam and count >= 2
	var selected: bool = gizmo.is_selected()
	var show_handles: bool = selected and not _is_suppressed(river)

	var center_lines: PackedVector3Array = _build_centerline_segments(curve, implicit_closed)
	if not center_lines.is_empty():
		var line_mat_name: String = MAT_CENTERLINE_SELECTED if selected else MAT_CENTERLINE_UNSELECTED
		gizmo.add_lines(center_lines, get_material(line_mat_name, gizmo), false)
		gizmo.add_collision_segments(center_lines)

	if not show_handles:
		return

	var point_positions: PackedVector3Array = PackedVector3Array()
	var point_ids: PackedInt32Array = PackedInt32Array()

	var in_positions: PackedVector3Array = PackedVector3Array()
	var in_ids: PackedInt32Array = PackedInt32Array()
	var in_lines: PackedVector3Array = PackedVector3Array()

	var out_positions: PackedVector3Array = PackedVector3Array()
	var out_ids: PackedInt32Array = PackedInt32Array()
	var out_lines: PackedVector3Array = PackedVector3Array()

	var bank_positions: PackedVector3Array = PackedVector3Array()
	var bank_ids: PackedInt32Array = PackedInt32Array()
	var bank_lines: PackedVector3Array = PackedVector3Array()

	var widths: PackedFloat32Array = river.half_widths
	var last_index: int = count - 1

	for i: int in range(count):
		var pos: Vector3 = curve.get_point_position(i)
		if not pos.is_finite():
			continue

		var skip_duplicate_seam: bool = paired_seam and i == last_index
		if not skip_duplicate_seam:
			point_positions.append(pos)
			point_ids.append(i * HANDLE_STRIDE + HANDLE_POINT)

			if i < widths.size():
				var half_width: float = widths[i]
				if is_finite(half_width) and half_width > 0.0:
					var side: Vector3 = _compute_bank_side(curve, i, paired_seam, implicit_closed)
					var left_pos: Vector3 = pos + side * half_width
					var right_pos: Vector3 = pos - side * half_width
					bank_lines.append(left_pos)
					bank_lines.append(right_pos)
					bank_positions.append(left_pos)
					bank_ids.append(i * HANDLE_STRIDE + HANDLE_BANK_LEFT)
					bank_positions.append(right_pos)
					bank_ids.append(i * HANDLE_STRIDE + HANDLE_BANK_RIGHT)

		if _has_incoming_segment(i, count, implicit_closed):
			var in_vec: Vector3 = curve.get_point_in(i)
			if in_vec.is_finite():
				if in_vec.length_squared() > 1.0e-6:
					var in_pos: Vector3 = pos + in_vec
					in_lines.append(pos)
					in_lines.append(in_pos)
					in_positions.append(in_pos)
					in_ids.append(i * HANDLE_STRIDE + HANDLE_IN)
				else:
					var stub_in: Vector3 = _zero_tangent_stub_pos(curve, i, true, implicit_closed)
					if stub_in.is_finite() and not stub_in.is_equal_approx(pos):
						in_positions.append(stub_in)
						in_ids.append(i * HANDLE_STRIDE + HANDLE_IN)

		if _has_outgoing_segment(i, count, implicit_closed):
			var out_vec: Vector3 = curve.get_point_out(i)
			if out_vec.is_finite():
				if out_vec.length_squared() > 1.0e-6:
					var out_pos: Vector3 = pos + out_vec
					out_lines.append(pos)
					out_lines.append(out_pos)
					out_positions.append(out_pos)
					out_ids.append(i * HANDLE_STRIDE + HANDLE_OUT)
				else:
					var stub_out: Vector3 = _zero_tangent_stub_pos(curve, i, false, implicit_closed)
					if stub_out.is_finite() and not stub_out.is_equal_approx(pos):
						out_positions.append(stub_out)
						out_ids.append(i * HANDLE_STRIDE + HANDLE_OUT)

	if not bank_lines.is_empty():
		gizmo.add_lines(bank_lines, get_material(MAT_BANK_BAR, gizmo), false)
	if not in_lines.is_empty():
		gizmo.add_lines(in_lines, get_material(MAT_TANGENT_IN, gizmo), false)
	if not out_lines.is_empty():
		gizmo.add_lines(out_lines, get_material(MAT_TANGENT_OUT, gizmo), false)

	if not point_positions.is_empty():
		gizmo.add_handles(point_positions, get_material(MAT_HANDLE_POINT, gizmo), point_ids, false, false)
	if not in_positions.is_empty():
		gizmo.add_handles(in_positions, get_material(MAT_HANDLE_IN, gizmo), in_ids, false, false)
	if not out_positions.is_empty():
		gizmo.add_handles(out_positions, get_material(MAT_HANDLE_OUT, gizmo), out_ids, false, false)
	if not bank_positions.is_empty():
		gizmo.add_handles(bank_positions, get_material(MAT_HANDLE_BANK, gizmo), bank_ids, false, false)


func _get_handle_name(gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool) -> String:
	var river: Ribbon = _get_river(gizmo)
	if river == null or river.curve == null:
		return ""
	var point_idx: int = handle_id / HANDLE_STRIDE
	var kind: int = handle_id % HANDLE_STRIDE
	var count: int = river.curve.point_count
	if point_idx < 0 or point_idx >= count:
		return ""
	var paired_seam: bool = _has_paired_seam(river.curve)
	var is_seam: bool = paired_seam and (point_idx == 0 or point_idx == count - 1)
	match kind:
		HANDLE_POINT:
			return "Loop Seam Point 1 & %d" % count if is_seam else "Point %d" % (point_idx + 1)
		HANDLE_IN:
			return "Point %d In Tangent" % (point_idx + 1)
		HANDLE_OUT:
			return "Point %d Out Tangent" % (point_idx + 1)
		HANDLE_BANK_LEFT, HANDLE_BANK_RIGHT:
			return "Loop Seam Half-Width" if is_seam else "Point %d Half-Width" % (point_idx + 1)
	return ""


func _get_handle_value(gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool) -> Variant:
	var river: Ribbon = _get_river(gizmo)
	if river == null or river.curve == null:
		return null
	var curve: Curve3D = river.curve
	var point_idx: int = handle_id / HANDLE_STRIDE
	var kind: int = handle_id % HANDLE_STRIDE
	if point_idx < 0 or point_idx >= curve.point_count:
		return null
	match kind:
		HANDLE_POINT:
			return curve.get_point_position(point_idx)
		HANDLE_IN:
			return curve.get_point_in(point_idx)
		HANDLE_OUT:
			return curve.get_point_out(point_idx)
		HANDLE_BANK_LEFT, HANDLE_BANK_RIGHT:
			if point_idx < river.half_widths.size():
				return river.half_widths[point_idx]
			return null
	return null


func _begin_handle_action(gizmo: EditorNode3DGizmo, handle_id: int, secondary: bool) -> void:
	_reset_drag_state()
	if secondary:
		return
	var river: Ribbon = _get_river(gizmo)
	if river == null or _is_suppressed(river) or river.curve == null:
		return
	_capture_drag_state(river, handle_id)


func _set_handle(gizmo: EditorNode3DGizmo, handle_id: int, secondary: bool, camera: Camera3D, screen_pos: Vector2) -> void:
	if secondary or camera == null:
		return
	var river: Ribbon = _get_river(gizmo)
	if river == null or _is_suppressed(river) or river.curve == null:
		return
	var curve: Curve3D = river.curve
	var point_idx: int = handle_id / HANDLE_STRIDE
	var kind: int = handle_id % HANDLE_STRIDE
	if point_idx < 0 or point_idx >= curve.point_count:
		return
	if is_zero_approx(river.global_transform.basis.determinant()):
		return

	if not _drag_active or _drag_river != river or _drag_handle_id != handle_id:
		_capture_drag_state(river, handle_id)

	var ray_origin_global: Vector3 = camera.project_ray_origin(screen_pos)
	var ray_dir_global: Vector3 = camera.project_ray_normal(screen_pos)
	var inv_xform: Transform3D = river.global_transform.affine_inverse()
	var local_origin: Vector3 = inv_xform * ray_origin_global
	var local_dir_raw: Vector3 = inv_xform.basis * ray_dir_global
	if local_dir_raw.length_squared() < 1.0e-12:
		return
	var local_dir: Vector3 = local_dir_raw.normalized()

	match kind:
		HANDLE_POINT:
			var target_local: Variant = _project_handle_drag(
				river,
				inv_xform,
				camera,
				ray_origin_global,
				ray_dir_global,
				local_origin,
				local_dir,
				_drag_anchor_local
			)
			if not (target_local is Vector3):
				return
			var next_pos: Vector3 = target_local as Vector3
			if not next_pos.is_finite():
				return
			curve.set_point_position(point_idx, next_pos)
			var pair_idx: int = _paired_index(point_idx, curve.point_count, _drag_paired_seam)
			if pair_idx >= 0:
				curve.set_point_position(pair_idx, next_pos)
			river.update_gizmos()

		HANDLE_IN:
			var target_in: Variant = _project_handle_drag(
				river,
				inv_xform,
				camera,
				ray_origin_global,
				ray_dir_global,
				local_origin,
				local_dir,
				_drag_anchor_local
			)
			if not (target_in is Vector3):
				return
			var next_in: Vector3 = (target_in as Vector3) - _drag_point_local
			if not next_in.is_finite():
				return
			curve.set_point_in(point_idx, next_in)
			river.update_gizmos()

		HANDLE_OUT:
			var target_out: Variant = _project_handle_drag(
				river,
				inv_xform,
				camera,
				ray_origin_global,
				ray_dir_global,
				local_origin,
				local_dir,
				_drag_anchor_local
			)
			if not (target_out is Vector3):
				return
			var next_out: Vector3 = (target_out as Vector3) - _drag_point_local
			if not next_out.is_finite():
				return
			curve.set_point_out(point_idx, next_out)
			river.update_gizmos()

		HANDLE_BANK_LEFT, HANDLE_BANK_RIGHT:
			if point_idx >= river.half_widths.size():
				return
			var projected: Variant = _project_bank_width(local_origin, local_dir, _drag_point_local, _drag_bank_axis)
			if not (projected is float):
				return
			var next_width: float = maxf(MIN_HALF_WIDTH, float(projected))
			if not is_finite(next_width):
				return
			var next_widths: PackedFloat32Array = river.half_widths.duplicate()
			next_widths[point_idx] = next_width
			var pair_idx: int = _paired_index(point_idx, curve.point_count, _drag_paired_seam)
			if pair_idx >= 0 and pair_idx < next_widths.size():
				next_widths[pair_idx] = next_width
			river.half_widths = next_widths
			river.update_gizmos()


func _commit_handle(gizmo: EditorNode3DGizmo, handle_id: int, secondary: bool, restore: Variant, cancel: bool) -> void:
	if secondary:
		_reset_drag_state()
		return
	var river: Ribbon = _get_river(gizmo)
	if river == null or river.curve == null:
		_reset_drag_state()
		return
	var curve: Curve3D = river.curve
	var point_idx: int = handle_id / HANDLE_STRIDE
	var kind: int = handle_id % HANDLE_STRIDE
	if point_idx < 0 or point_idx >= curve.point_count:
		_reset_drag_state()
		return

	var matches_drag: bool = _drag_active and _drag_river == river and _drag_handle_id == handle_id
	var paired_seam: bool = _drag_paired_seam if matches_drag else _has_paired_seam(curve)
	var pair_idx: int = _paired_index(point_idx, curve.point_count, paired_seam)

	if cancel:
		match kind:
			HANDLE_POINT:
				if restore is Vector3:
					var old_pos: Vector3 = restore as Vector3
					curve.set_point_position(point_idx, old_pos)
					if pair_idx >= 0:
						var old_pair: Vector3 = _drag_restore_pair_pos if matches_drag else old_pos
						curve.set_point_position(pair_idx, old_pair)
			HANDLE_IN:
				if restore is Vector3:
					curve.set_point_in(point_idx, restore as Vector3)
			HANDLE_OUT:
				if restore is Vector3:
					curve.set_point_out(point_idx, restore as Vector3)
			HANDLE_BANK_LEFT, HANDLE_BANK_RIGHT:
				if matches_drag and not _drag_restore_widths.is_empty():
					river.half_widths = _drag_restore_widths.duplicate()
				elif restore is float and point_idx < river.half_widths.size():
					var reverted: PackedFloat32Array = river.half_widths.duplicate()
					reverted[point_idx] = float(restore)
					if pair_idx >= 0 and pair_idx < reverted.size():
						reverted[pair_idx] = float(restore)
					river.half_widths = reverted
		river.update_gizmos()
		_reset_drag_state()
		return

	if _editor_plugin == null:
		_reset_drag_state()
		return
	var undo_redo: EditorUndoRedoManager = _editor_plugin.get_undo_redo()
	if undo_redo == null:
		_reset_drag_state()
		return

	match kind:
		HANDLE_POINT:
			if restore is Vector3:
				var old_pos: Vector3 = restore as Vector3
				var new_pos: Vector3 = curve.get_point_position(point_idx)
				if not new_pos.is_equal_approx(old_pos):
					undo_redo.create_action("Move River Curve Point", UndoRedo.MERGE_DISABLE, curve)
					undo_redo.add_do_method(curve, &"set_point_position", point_idx, new_pos)
					undo_redo.add_undo_method(curve, &"set_point_position", point_idx, old_pos)
					if pair_idx >= 0:
						var old_pair: Vector3 = _drag_restore_pair_pos if matches_drag else old_pos
						undo_redo.add_do_method(curve, &"set_point_position", pair_idx, new_pos)
						undo_redo.add_undo_method(curve, &"set_point_position", pair_idx, old_pair)
					undo_redo.commit_action()
					river.update_gizmos()

		HANDLE_IN:
			if restore is Vector3:
				var old_in: Vector3 = restore as Vector3
				var new_in: Vector3 = curve.get_point_in(point_idx)
				if not new_in.is_equal_approx(old_in):
					undo_redo.create_action("Edit River In Tangent", UndoRedo.MERGE_DISABLE, curve)
					undo_redo.add_do_method(curve, &"set_point_in", point_idx, new_in)
					undo_redo.add_undo_method(curve, &"set_point_in", point_idx, old_in)
					undo_redo.commit_action()
					river.update_gizmos()

		HANDLE_OUT:
			if restore is Vector3:
				var old_out: Vector3 = restore as Vector3
				var new_out: Vector3 = curve.get_point_out(point_idx)
				if not new_out.is_equal_approx(old_out):
					undo_redo.create_action("Edit River Out Tangent", UndoRedo.MERGE_DISABLE, curve)
					undo_redo.add_do_method(curve, &"set_point_out", point_idx, new_out)
					undo_redo.add_undo_method(curve, &"set_point_out", point_idx, old_out)
					undo_redo.commit_action()
					river.update_gizmos()

		HANDLE_BANK_LEFT, HANDLE_BANK_RIGHT:
			var old_widths: PackedFloat32Array = _drag_restore_widths.duplicate() if matches_drag else PackedFloat32Array()
			if old_widths.is_empty() and restore is float and point_idx < river.half_widths.size():
				old_widths = river.half_widths.duplicate()
				old_widths[point_idx] = float(restore)
				if pair_idx >= 0 and pair_idx < old_widths.size():
					old_widths[pair_idx] = float(restore)
			var new_widths: PackedFloat32Array = river.half_widths.duplicate()
			if not old_widths.is_empty() and not _widths_equal(old_widths, new_widths):
				undo_redo.create_action("Edit River Bank Width", UndoRedo.MERGE_DISABLE, river)
				undo_redo.add_do_property(river, &"half_widths", new_widths)
				undo_redo.add_undo_property(river, &"half_widths", old_widths)
				undo_redo.add_do_method(river, &"update_gizmos")
				undo_redo.add_undo_method(river, &"update_gizmos")
				undo_redo.commit_action()

	_reset_drag_state()


func _init_materials() -> void:
	_add_line_material(MAT_CENTERLINE_SELECTED, COLOR_CENTERLINE_SELECTED, 126)
	_add_line_material(MAT_CENTERLINE_UNSELECTED, COLOR_CENTERLINE_UNSELECTED, 125)
	_add_line_material(MAT_TANGENT_IN, COLOR_TANGENT_IN, 126)
	_add_line_material(MAT_TANGENT_OUT, COLOR_TANGENT_OUT, 126)
	_add_line_material(MAT_BANK_BAR, COLOR_BANK, 125)

	var ui_scale: float = 1.0
	if Engine.is_editor_hint():
		ui_scale = clampf(EditorInterface.get_editor_scale(), 1.0, 2.5)
	var point_px: int = roundi(16.0 * ui_scale)
	var sub_px: int = roundi(14.0 * ui_scale)

	create_handle_material(MAT_HANDLE_POINT, false, _make_handle_texture(SHAPE_CIRCLE, COLOR_POINT_HANDLE, point_px))
	create_handle_material(MAT_HANDLE_IN, false, _make_handle_texture(SHAPE_DIAMOND, COLOR_TANGENT_IN, sub_px))
	create_handle_material(MAT_HANDLE_OUT, false, _make_handle_texture(SHAPE_DIAMOND, COLOR_TANGENT_OUT, sub_px))
	create_handle_material(MAT_HANDLE_BANK, false, _make_handle_texture(SHAPE_SQUARE, COLOR_BANK, sub_px))


func _add_line_material(mat_name: String, color: Color, priority: int) -> void:
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = color
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	mat.render_priority = priority
	add_material(mat_name, mat)


func _capture_drag_state(river: Ribbon, handle_id: int) -> void:
	var curve: Curve3D = river.curve
	if curve == null:
		return
	var point_idx: int = handle_id / HANDLE_STRIDE
	var kind: int = handle_id % HANDLE_STRIDE
	if point_idx < 0 or point_idx >= curve.point_count:
		return

	var count: int = curve.point_count
	var paired_seam: bool = _has_paired_seam(curve)
	var implicit_closed: bool = curve.closed and not paired_seam and count >= 2
	var pos: Vector3 = curve.get_point_position(point_idx)

	_drag_active = true
	_drag_river = river
	_drag_handle_id = handle_id
	_drag_point_local = pos
	_drag_paired_seam = paired_seam
	_drag_restore_widths = river.half_widths.duplicate()

	var pair_idx: int = _paired_index(point_idx, count, paired_seam)
	_drag_restore_pair_pos = curve.get_point_position(pair_idx) if pair_idx >= 0 else pos

	match kind:
		HANDLE_POINT:
			_drag_anchor_local = pos
		HANDLE_IN:
			var in_vec: Vector3 = curve.get_point_in(point_idx)
			if in_vec.length_squared() > 1.0e-6:
				_drag_anchor_local = pos + in_vec
			else:
				_drag_anchor_local = _zero_tangent_stub_pos(curve, point_idx, true, implicit_closed)
		HANDLE_OUT:
			var out_vec: Vector3 = curve.get_point_out(point_idx)
			if out_vec.length_squared() > 1.0e-6:
				_drag_anchor_local = pos + out_vec
			else:
				_drag_anchor_local = _zero_tangent_stub_pos(curve, point_idx, false, implicit_closed)
		HANDLE_BANK_LEFT:
			_drag_bank_axis = _compute_bank_side(curve, point_idx, paired_seam, implicit_closed)
			var width_left: float = river.half_widths[point_idx] if point_idx < river.half_widths.size() else 1.0
			_drag_anchor_local = pos + _drag_bank_axis * width_left
		HANDLE_BANK_RIGHT:
			_drag_bank_axis = -_compute_bank_side(curve, point_idx, paired_seam, implicit_closed)
			var width_right: float = river.half_widths[point_idx] if point_idx < river.half_widths.size() else 1.0
			_drag_anchor_local = pos + _drag_bank_axis * width_right


func _reset_drag_state() -> void:
	_drag_active = false
	_drag_river = null
	_drag_handle_id = -1
	_drag_anchor_local = Vector3.ZERO
	_drag_point_local = Vector3.ZERO
	_drag_bank_axis = Vector3.RIGHT
	_drag_paired_seam = false
	_drag_restore_pair_pos = Vector3.ZERO
	_drag_restore_widths = PackedFloat32Array()


func _is_suppressed(river: Ribbon) -> bool:
	return river != null and river == _suppressed_river


static func _get_river(gizmo: EditorNode3DGizmo) -> Ribbon:
	if gizmo == null:
		return null
	var node: Node3D = gizmo.get_node_3d()
	return node as Ribbon if node is Ribbon else null


static func _has_paired_seam(curve: Curve3D) -> bool:
	if curve == null or curve.point_count < 3:
		return false
	var first_pos: Vector3 = curve.get_point_position(0)
	var last_pos: Vector3 = curve.get_point_position(curve.point_count - 1)
	return first_pos.is_finite() and last_pos.is_finite() and first_pos.is_equal_approx(last_pos)


static func _paired_index(point_idx: int, point_count: int, paired_seam: bool) -> int:
	if not paired_seam or point_count < 3:
		return -1
	if point_idx == 0:
		return point_count - 1
	if point_idx == point_count - 1:
		return 0
	return -1


static func _has_incoming_segment(index: int, count: int, implicit_closed: bool) -> bool:
	return count >= 2 and (index > 0 or implicit_closed)


static func _has_outgoing_segment(index: int, count: int, implicit_closed: bool) -> bool:
	return count >= 2 and (index < count - 1 or implicit_closed)


static func _build_centerline_segments(curve: Curve3D, implicit_closed: bool) -> PackedVector3Array:
	var lines: PackedVector3Array = PackedVector3Array()
	var count: int = curve.point_count
	if count < 2:
		return lines

	var segment_count: int = count if implicit_closed else count - 1
	for seg: int in range(segment_count):
		var next_idx: int = (seg + 1) % count
		var p0: Vector3 = curve.get_point_position(seg)
		var out_vec: Vector3 = curve.get_point_out(seg)
		var p3: Vector3 = curve.get_point_position(next_idx)
		var in_vec: Vector3 = curve.get_point_in(next_idx)
		if not p0.is_finite() or not out_vec.is_finite() or not p3.is_finite() or not in_vec.is_finite():
			continue
		var p1: Vector3 = p0 + out_vec
		var p2: Vector3 = p3 + in_vec
		var poly_len: float = p0.distance_to(p1) + p1.distance_to(p2) + p2.distance_to(p3)
		if not is_finite(poly_len) or poly_len <= 1.0e-5:
			continue
		var substeps: int = clampi(ceili(poly_len / SUBSTEP_INTERVAL), MIN_SUBSTEPS, MAX_SUBSTEPS)
		var inv_substeps: float = 1.0 / float(substeps)
		var prev: Vector3 = p0
		for step: int in range(1, substeps + 1):
			var curr: Vector3 = p3 if step == substeps else _eval_cubic(p0, p1, p2, p3, float(step) * inv_substeps)
			if curr.is_finite() and not curr.is_equal_approx(prev):
				lines.append(prev)
				lines.append(curr)
				prev = curr
	return lines


static func _eval_cubic(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u: float = 1.0 - t
	var u2: float = u * u
	var t2: float = t * t
	return (u2 * u) * p0 + (3.0 * u2 * t) * p1 + (3.0 * u * t2) * p2 + (t2 * t) * p3


static func _zero_tangent_stub_pos(curve: Curve3D, index: int, is_in: bool, implicit_closed: bool) -> Vector3:
	var count: int = curve.point_count
	var pos: Vector3 = curve.get_point_position(index)
	var neighbor_idx: int = -1
	if is_in:
		if index > 0:
			neighbor_idx = index - 1
		elif implicit_closed:
			neighbor_idx = count - 1
	else:
		if index < count - 1:
			neighbor_idx = index + 1
		elif implicit_closed:
			neighbor_idx = 0
	if neighbor_idx < 0:
		return pos
	var neighbor_pos: Vector3 = curve.get_point_position(neighbor_idx)
	if not neighbor_pos.is_finite():
		return pos
	var delta: Vector3 = neighbor_pos - pos
	var dist: float = delta.length()
	if dist <= 1.0e-4:
		return pos
	var stub_len: float = minf(ZERO_TANGENT_STUB, dist * 0.15)
	return pos + (delta / dist) * stub_len


static func _compute_bank_side(curve: Curve3D, index: int, paired_seam: bool, implicit_closed: bool) -> Vector3:
	var count: int = curve.point_count
	if count < 2:
		return Vector3.RIGHT
	var pos: Vector3 = curve.get_point_position(index)

	var t_in: Vector3 = Vector3.ZERO
	var t_out: Vector3 = Vector3.ZERO

	# Incoming tangent direction (pointing forward along stream flow).
	var in_src: int = -1
	var prev_idx: int = -1
	if index > 0:
		in_src = index
		prev_idx = index - 1
	elif paired_seam:
		in_src = count - 1
		prev_idx = count - 2
	elif implicit_closed:
		in_src = 0
		prev_idx = count - 1

	if in_src >= 0 and prev_idx >= 0:
		var in_vec: Vector3 = curve.get_point_in(in_src)
		if in_vec.is_finite() and in_vec.length_squared() > 1.0e-6:
			t_in = (-in_vec).normalized()
		else:
			var prev_pos: Vector3 = curve.get_point_position(prev_idx)
			var prev_out: Vector3 = curve.get_point_out(prev_idx)
			var ref_pos: Vector3 = prev_pos + prev_out if prev_out.is_finite() else prev_pos
			var delta_in: Vector3 = pos - ref_pos
			if delta_in.length_squared() <= 1.0e-6:
				delta_in = pos - prev_pos
			if delta_in.is_finite() and delta_in.length_squared() > 1.0e-6:
				t_in = delta_in.normalized()

	# Outgoing tangent direction (pointing forward along stream flow).
	var next_idx: int = -1
	if index < count - 1:
		next_idx = index + 1
	elif implicit_closed:
		next_idx = 0

	if next_idx >= 0:
		var out_vec: Vector3 = curve.get_point_out(index)
		if out_vec.is_finite() and out_vec.length_squared() > 1.0e-6:
			t_out = out_vec.normalized()
		else:
			var next_pos: Vector3 = curve.get_point_position(next_idx)
			var next_in: Vector3 = curve.get_point_in(next_idx)
			var ref_next: Vector3 = next_pos + next_in if next_in.is_finite() else next_pos
			var delta_out: Vector3 = ref_next - pos
			if delta_out.length_squared() <= 1.0e-6:
				delta_out = next_pos - pos
			if delta_out.is_finite() and delta_out.length_squared() > 1.0e-6:
				t_out = delta_out.normalized()

	var forward: Vector3 = t_in + t_out
	if forward.length_squared() < 1.0e-6:
		forward = t_out if t_out.length_squared() > 1.0e-6 else t_in
	var side: Vector3 = forward.cross(Vector3.UP)
	if side.length_squared() < 1.0e-6:
		return Vector3.RIGHT
	return side.normalized()


static func _project_handle_drag(
	river: Ribbon,
	inv_xform: Transform3D,
	camera: Camera3D,
	ray_origin_global: Vector3,
	ray_dir_global: Vector3,
	local_origin: Vector3,
	local_dir: Vector3,
	anchor_local: Vector3
) -> Variant:
	if Input.is_key_pressed(KEY_SHIFT):
		var axis_t: Variant = _closest_param_on_axis(anchor_local, Vector3.UP, local_origin, local_dir)
		if axis_t is float:
			return anchor_local + Vector3.UP * float(axis_t)

	if absf(local_dir.y) >= PARALLEL_PLANE_DOT:
		var hit_local: Variant = Plane(Vector3.UP, anchor_local.y).intersects_ray(local_origin, local_dir)
		if hit_local is Vector3:
			return hit_local

	var anchor_global: Vector3 = river.global_transform * anchor_local
	var cam_plane: Plane = Plane(camera.global_basis.z, anchor_global)
	var hit_global: Variant = cam_plane.intersects_ray(ray_origin_global, ray_dir_global)
	if hit_global is Vector3:
		return inv_xform * (hit_global as Vector3)
	return null


static func _project_bank_width(
	local_origin: Vector3,
	local_dir: Vector3,
	point_local: Vector3,
	bank_axis: Vector3
) -> Variant:
	var axis_param: Variant = _closest_param_on_axis(point_local, bank_axis, local_origin, local_dir)
	if axis_param is float:
		return float(axis_param)
	if absf(local_dir.y) >= PARALLEL_PLANE_DOT:
		var hit_local: Variant = Plane(Vector3.UP, point_local.y).intersects_ray(local_origin, local_dir)
		if hit_local is Vector3:
			return ((hit_local as Vector3) - point_local).dot(bank_axis)
	return null


static func _closest_param_on_axis(
	axis_origin: Vector3,
	axis_dir: Vector3,
	ray_origin: Vector3,
	ray_dir: Vector3
) -> Variant:
	var d1: Vector3 = axis_dir.normalized()
	var d2: Vector3 = ray_dir.normalized()
	var w0: Vector3 = axis_origin - ray_origin
	var b: float = d1.dot(d2)
	var denom: float = 1.0 - b * b
	if denom < 1.0e-4:
		return null
	var d: float = d1.dot(w0)
	var e: float = d2.dot(w0)
	var ray_t: float = (e - b * d) / denom
	if ray_t <= 0.0:
		return null
	return (b * e - d) / denom


static func _widths_equal(a: PackedFloat32Array, b: PackedFloat32Array) -> bool:
	if a.size() != b.size():
		return false
	for i: int in range(a.size()):
		if not is_equal_approx(a[i], b[i]):
			return false
	return true


static func _make_handle_texture(shape: int, fill: Color, size: int) -> ImageTexture:
	var px: int = clampi(size, 10, 48)
	var img: Image = Image.create(px, px, false, Image.FORMAT_RGBA8)
	var half: float = float(px) * 0.5
	var outline: Color = Color(0.05, 0.09, 0.14, 1.0)
	var border_px: float = maxf(1.5, float(px) * 0.11)

	for y: int in range(px):
		var ny: float = (float(y) + 0.5) / half - 1.0
		for x: int in range(px):
			var nx: float = (float(x) + 0.5) / half - 1.0
			var dist_px: float = 0.0
			match shape:
				SHAPE_CIRCLE:
					dist_px = (Vector2(nx, ny).length() - 0.80) * half
				SHAPE_DIAMOND:
					dist_px = ((absf(nx) + absf(ny)) - 0.88) * half * 0.70710678
				SHAPE_SQUARE:
					dist_px = (maxf(absf(nx), absf(ny)) - 0.72) * half
			var outer_alpha: float = clampf(0.5 - dist_px, 0.0, 1.0)
			if outer_alpha <= 0.0:
				img.set_pixel(x, y, Color(0.0, 0.0, 0.0, 0.0))
				continue
			var fill_blend: float = clampf(0.5 - (dist_px + border_px), 0.0, 1.0)
			var col: Color = outline.lerp(fill, fill_blend)
			col.a = outer_alpha
			img.set_pixel(x, y, col)

	return ImageTexture.create_from_image(img)
