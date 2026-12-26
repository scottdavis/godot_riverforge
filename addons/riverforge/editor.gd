@tool
extends EditorPlugin

const Ribbon = preload("res://addons/riverforge/river.gd")
const Basin = preload("res://addons/riverforge/basin.gd")
const CurveGizmo = preload("res://addons/riverforge/curve_gizmo.gd")
var inspector := FlowInspector.new()
var curve_gizmo: CurveGizmo = null
var _selected_rivers: Array[Ribbon] = []
var placing: Connections
var picking: Ribbon
var camera_view: Camera3D
var lip := -1


class FlowInspector extends EditorInspectorPlugin:
	var plugin: EditorPlugin

	func _can_handle(object: Object) -> bool:
		return object is Basin or object is Ribbon

	func _parse_property(_object: Object, _type: Variant.Type, name: String, _hint: PropertyHint, _hint_text: String, _usage: int, _wide: bool) -> bool:
		if _object is Ribbon and name == "waterfall_enabled":
			var select := Button.new()
			select.text = "Pick waterfall on curve"
			select.tooltip_text = "Click the lip, then a lower downstream landing point. Escape cancels."
			select.pressed.connect(plugin.pick_fall.bind(_object))
			add_custom_control(select)
			return false
		if name != "channels":
			return false
		var controls := Connections.new()
		controls.plugin = plugin
		add_property_editor(name, controls)
		return true


class Connections extends EditorProperty:
	var plugin: EditorPlugin
	var rows := VBoxContainer.new()
	var help := Label.new()
	var direction := 0
	var picker := OptionButton.new()

	func _init() -> void:
		var panel := VBoxContainer.new()
		add_child(panel)
		set_bottom_editor(panel)
		var actions := HBoxContainer.new()
		panel.add_child(actions)
		_button(actions, "Add inlet", _begin.bind(-1))
		_button(actions, "Add outlet", _begin.bind(1))
		help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		panel.add_child(help)
		panel.add_child(picker)
		_button(panel, "Connect river", _connect_river)
		picker.tooltip_text = "Follow the nearest end as the river changes. The basin material covers the entire joined surface."
		panel.add_child(rows)
		cancel()

	func _button(parent: Control, title: String, action: Callable) -> void:
		var button := Button.new()
		button.text = title
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(action)
		parent.add_child(button)

	func _begin(sign_value: int) -> void:
		if is_instance_valid(plugin.placing):
			plugin.placing.cancel()
		plugin.placing = self
		direction = sign_value
		help.text = "Click beyond the outer bank to place the %s end. Right-click or Esc cancels." % ("inlet" if direction < 0 else "outlet")

	func cancel() -> void:
		direction = 0
		help.text = "Inlets flow toward the basin. Outlets flow away."

	func place(point: Vector3) -> void:
		var basin := get_edited_object() as Basin
		var distance := point.length() - basin.outer_radius
		if distance < 0.05:
			help.text = "Click farther outside the basin to set the channel length."
			return
		var next := basin.channels.duplicate()
		next.append(Vector3(rad_to_deg(atan2(point.z, point.x)), maxf(0.05, basin.outer_radius * 0.1), direction * distance))
		if _commit(next):
			cancel()

	func _connect_river() -> void:
		if picker.selected < 0:
			help.text = "Add a visible RiverforgeRiver in this scene first."
			return
		var basin := get_edited_object() as Basin
		var source := basin.get_node_or_null(picker.get_item_metadata(picker.selected)) as Ribbon
		if not source or not source.visible or source.has_basin():
			help.text = "Select a visible river."
			return
		var link := basin.snapshot_river(source)
		if link.is_empty():
			help.text = "Use an open, level river at the basin height with an end outside the bank."
			return
		var next := basin.connections.duplicate()
		next.append({"source": link.source})
		_edit_links(next, false)

	func _disconnect_river(path: NodePath) -> void:
		var basin := get_edited_object() as Basin
		var next := basin.connections.duplicate()
		var index := next.find_custom(func(item: Dictionary) -> bool: return item.source == path)
		if index < 0:
			return
		next.remove_at(index)
		_edit_links(next, true)

	func _edit_links(next: Array[Dictionary], restore: bool) -> void:
		var basin := get_edited_object() as Basin
		if not restore and not basin.build_candidate(basin.channels, next):
			help.text = "Cannot join here. Separate the mouths or straighten the approach."
			return
		var history := plugin.get_undo_redo()
		history.create_action("Disconnect river" if restore else "Connect river", UndoRedo.MERGE_DISABLE, basin)
		history.add_do_property(basin, "connections", next)
		history.add_undo_property(basin, "connections", basin.connections.duplicate())
		history.commit_action()
		_update_property()

	func _commit(next: PackedVector3Array) -> bool:
		var basin := get_edited_object() as Basin
		if next.size() > 32:
			help.text = "A basin supports up to 32 connections."
			return false
		for i in next.size():
			var a := next[i]
			if a.y > basin.outer_radius * 0.8:
				help.text = "Reduce the half-width to at most 80% of the outer radius."
				return false
			for j in i:
				var b := next[j]
				var gap := absf(wrapf(deg_to_rad(a.x - b.x), -PI, PI))
				if gap <= asin(a.y / basin.outer_radius) + asin(b.y / basin.outer_radius) + 0.00001:
					help.text = "These mouths overlap. Move them apart or reduce their width."
					return false
		if not basin.connections.is_empty() and not basin.build_candidate(next, basin.connections):
			help.text = "Move this mouth away from the connected rivers."
			return false
		var history := plugin.get_undo_redo()
		history.create_action("Edit basin connections", UndoRedo.MERGE_DISABLE, basin)
		history.add_do_property(basin, "channels", next)
		history.add_undo_property(basin, "channels", basin.channels.duplicate())
		history.commit_action()
		_update_property()
		return true

	func _change(index: int, component: int, value: float) -> void:
		var basin := get_edited_object() as Basin
		var next := basin.channels.duplicate()
		if component < 0:
			next.remove_at(index)
		else:
			next[index][component] = value
		cancel()
		if not _commit(next):
			_update_property()

	func _refresh_links() -> void:
		if is_inside_tree() and is_instance_valid(get_edited_object()):
			_update_property()

	func _update_property() -> void:
		for child in rows.get_children():
			rows.remove_child(child)
			child.queue_free()
		var basin := get_edited_object() as Basin
		if not basin.links_updated.is_connected(_refresh_links):
			basin.links_updated.connect(_refresh_links, CONNECT_DEFERRED)
		picker.clear()
		var scene := EditorInterface.get_edited_scene_root()
		if scene and basin.is_inside_tree():
			for node in scene.find_children("*", "MeshInstance3D", true, false):
				if node is Ribbon and node.visible and not node.has_basin() and node.owner == scene and not node.is_ancestor_of(basin):
					picker.add_item(str(scene.get_path_to(node)))
					picker.set_item_metadata(picker.item_count - 1, basin.get_path_to(node))
		for i in basin.connections.size():
			var link := basin.connections[i]
			var source := basin.get_node_or_null(link.source) as Ribbon
			var profile := basin.snapshot_river(source) if source else {}
			var port: Vector3 = profile.get("port", Vector3.ZERO)
			var label := Label.new()
			label.text = "%s   %s" % ["Unavailable" if profile.is_empty() else ("Inlet" if port.z < 0 else "Outlet"), link.source]
			rows.add_child(label)
			_button(rows, "Disconnect", _disconnect_river.bind(link.source))
		for i in basin.channels.size():
			var port := basin.channels[i]
			var header := Label.new()
			header.text = "%d   %s" % [i + 1, "Inlet" if port.z < 0 else "Outlet"]
			rows.add_child(header)
			for axis in 3:
				var field := SpinBox.new()
				field.min_value = -360 if axis == 0 else 0.05
				field.max_value = 360 if axis == 0 else 100000
				field.step = 0.01
				field.prefix = ["Heading", "Half-width", "Length"][axis]
				field.suffix = "°" if axis == 0 else "m"
				field.value = absf(port.z) if axis == 2 else port[axis]
				field.update_on_text_changed = false
				field.value_changed.connect(_numeric.bind(i, axis, signf(port.z)))
				rows.add_child(field)
			var actions := HBoxContainer.new()
			rows.add_child(actions)
			_button(actions, "Reverse", _change.bind(i, 2, -port.z))
			_button(actions, "Remove", _change.bind(i, -1, 0.0))

	func _numeric(value: float, index: int, axis: int, sign_value: float) -> void:
		_change(index, axis, value * sign_value if axis == 2 else value)


func _enter_tree() -> void:
	inspector.plugin = self
	add_inspector_plugin(inspector)
	curve_gizmo = CurveGizmo.new(self)
	add_node_3d_gizmo_plugin(curve_gizmo)
	var selection: EditorSelection = EditorInterface.get_selection()
	if selection != null and not selection.selection_changed.is_connected(_on_selection_changed):
		selection.selection_changed.connect(_on_selection_changed)
	_on_selection_changed()


func _exit_tree() -> void:
	_stop_pick()
	var selection: EditorSelection = EditorInterface.get_selection()
	if selection != null and selection.selection_changed.is_connected(_on_selection_changed):
		selection.selection_changed.disconnect(_on_selection_changed)
	if curve_gizmo != null:
		remove_node_3d_gizmo_plugin(curve_gizmo)
		curve_gizmo.clear_plugin()
		curve_gizmo = null
	_selected_rivers.clear()
	remove_inspector_plugin(inspector)
	inspector.plugin = null


func _on_selection_changed() -> void:
	var previous: Array[Ribbon] = _selected_rivers
	var current: Array[Ribbon] = []
	var selection: EditorSelection = EditorInterface.get_selection()
	if selection != null:
		for node: Node in selection.get_selected_nodes():
			if node is Ribbon:
				current.append(node as Ribbon)
	_selected_rivers = current
	for river: Ribbon in previous:
		if is_instance_valid(river) and river.is_inside_tree() and river not in current:
			river.update_gizmos()
	for river: Ribbon in current:
		if is_instance_valid(river) and river.is_inside_tree():
			river.update_gizmos()


func _handles(object: Object) -> bool:
	return object is Basin or object is Ribbon


func _edit(object: Object) -> void:
	if object != picking:
		_stop_pick()
	if object is Ribbon:
		var river: Ribbon = object as Ribbon
		if river.is_inside_tree():
			river.update_gizmos()


func pick_fall(river: Ribbon) -> void:
	if not river.curve or river.curve.point_count < 2:
		push_warning("Create at least two curve points before selecting a waterfall.")
		return
	picking = river
	lip = -1
	if curve_gizmo != null:
		curve_gizmo.set_suppressed_river(river)
	camera_view = EditorInterface.get_editor_viewport_3d(0).get_camera_3d()
	update_overlays()


func _stop_pick() -> void:
	picking = null
	lip = -1
	if curve_gizmo != null:
		curve_gizmo.set_suppressed_river(null)
	if is_inside_tree():
		update_overlays()


func _forward_3d_draw_over_viewport(overlay: Control) -> void:
	if not is_instance_valid(picking) or not picking.is_inside_tree() or not picking.curve or not is_instance_valid(camera_view):
		return
	var font := ThemeDB.fallback_font
	var title := "Pick the lip" if lip < 0 else "Pick a lower point downstream"
	overlay.draw_rect(Rect2(14, 44, 360, 36), Color(0.03, 0.07, 0.11, 0.9))
	overlay.draw_string(font, Vector2(26, 68), title + "    /    Esc cancels")
	for i in picking.curve.point_count:
		var point := picking.to_global(picking.curve.get_point_position(i))
		if camera_view.is_position_behind(point):
			continue
		var pixel := camera_view.unproject_position(point)
		var color := Color("65e1d3") if _can_pick(i) else Color("82959b")
		overlay.draw_circle(pixel, 14, Color("0c1823"))
		overlay.draw_arc(pixel, 13, 0, TAU, 32, Color.ORANGE if i == lip else color, 2, true)
		overlay.draw_string(font, pixel + Vector2(-14, 5), str(i + 1), HORIZONTAL_ALIGNMENT_CENTER, 28, 13)


func _can_pick(i: int) -> bool:
	var path := picking.curve
	if lip < 0:
		return i < path.point_count - 1
	return i > lip and path.get_point_position(i).y <= path.get_point_position(lip).y - 0.1


func _pick_point(camera: Camera3D, pixel: Vector2) -> void:
	var nearest := -1
	var distance := 18.0
	for i in picking.curve.point_count:
		var point := picking.to_global(picking.curve.get_point_position(i))
		if not _can_pick(i) or camera.is_position_behind(point):
			continue
		var separation := camera.unproject_position(point).distance_to(pixel)
		if separation < distance:
			nearest = i
			distance = separation
	if nearest < 0:
		return
	if lip < 0:
		lip = nearest
		update_overlays()
		return
	var history := get_undo_redo()
	history.create_action("Set waterfall span", UndoRedo.MERGE_DISABLE, picking)
	var values := {"waterfall_start": lip, "waterfall_end": nearest, "waterfall_enabled": true}
	for key: String in values:
		history.add_do_property(picking, key, values[key])
		history.add_undo_property(picking, key, picking.get(key))
	history.commit_action()
	_stop_pick()


func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
	if is_instance_valid(picking) and picking.is_inside_tree():
		camera_view = camera
		if not picking.curve or event.is_action_pressed("ui_cancel") or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed):
			_stop_pick()
			return AFTER_GUI_INPUT_STOP
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_pick_point(camera, event.position)
			return AFTER_GUI_INPUT_STOP
		update_overlays()
		return AFTER_GUI_INPUT_PASS
	if not is_instance_valid(placing) or not placing.is_inside_tree() or not placing.direction:
		return AFTER_GUI_INPUT_PASS
	if event.is_action_pressed("ui_cancel") or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed):
		placing.cancel()
		return AFTER_GUI_INPUT_STOP
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		var basin := placing.get_edited_object() as Basin
		if not is_instance_valid(basin) or not basin.is_inside_tree():
			return AFTER_GUI_INPUT_PASS
		var origin := basin.to_local(camera.project_ray_origin(event.position))
		var ray := basin.global_basis.inverse() * camera.project_ray_normal(event.position)
		var hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(origin, ray)
		if hit is Vector3:
			placing.place(hit)
		return AFTER_GUI_INPUT_STOP
	return AFTER_GUI_INPUT_PASS
