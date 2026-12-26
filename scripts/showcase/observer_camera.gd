extends Camera2D

## 调试观测者：观察 / 跟踪 / 操作。观察时不显示玩家 HUD；左键选舰或炮塔。
const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")

enum Mode { OBSERVE, FOLLOW, CONTROL }

const ARROWS: Array[Key] = [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]
const DIR_OF: Dictionary = {
	KEY_LEFT: Vector2.LEFT,
	KEY_RIGHT: Vector2.RIGHT,
	KEY_UP: Vector2.UP,
	KEY_DOWN: Vector2.DOWN,
}
const PICK_MASK := 6
const _Notify := preload("res://scripts/ui/hud/notification_hud.gd")

@export var move_speed: float = 520.0
@export var sprint_multiplier: float = 2.6
@export var double_tap_ms: int = 280
@export var zoom_step: float = CameraZoom.STEP
@export var zoom_min: float = 0.18
@export var zoom_max: float = CameraZoom.MAX
@export var zoom_smooth: float = CameraZoom.SMOOTH
@export var pick_radius: float = 72.0
@export var player_hud_path: NodePath = NodePath("../PlayerHud")
@export var census_hud_path: NodePath = NodePath("../CombatCensusHud")
@export var ui_toggle_key: Key = KEY_H

var mode: Mode = Mode.OBSERVE
var subject: Node = null

var _target_zoom: float = 0.5
var _last_press_ms: Dictionary = {}
var _sprint: Dictionary = {}
var _last_notify_key: String = ""
var _ui_hidden: bool = false
var _points: Dictionary[int, Vector2] = {}
var _tap_origin := Vector2.ZERO
var _can_pick := false


func _ready() -> void:
	_target_zoom = clampf(zoom.x, zoom_min, zoom_max)
	zoom = Vector2(_target_zoom, _target_zoom)
	make_current()
	call_deferred("_sync_view")


func _exit_tree() -> void:
	_release_control()
	_disconnect_subject()


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		var mouse := event as InputEventMouseButton
		if mouse.button_index == MOUSE_BUTTON_WHEEL_UP:
			_nudge_zoom(true)
			get_viewport().set_input_as_handled()
		elif mouse.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_nudge_zoom(false)
			get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed:
		var key := event as InputEventKey
		if _is_zoom_in_key(key):
			_nudge_zoom(true)
			get_viewport().set_input_as_handled()
		elif _is_zoom_out_key(key):
			_nudge_zoom(false)
			get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		if mode != Mode.CONTROL:
			_gesture(event)
		return
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if mouse.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if mouse.pressed and mouse.button_index == MOUSE_BUTTON_LEFT and mode != Mode.CONTROL:
			var unit := try_pick_at(get_global_mouse_position())
			if unit and select_unit(unit):
				get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.echo:
		return
	if key.pressed and key.keycode == KEY_F and mode == Mode.FOLLOW:
		enter_control()
		get_viewport().set_input_as_handled()
		return
	if key.pressed and key.keycode == KEY_ESCAPE and mode != Mode.OBSERVE:
		step_back()
		get_viewport().set_input_as_handled()
		return
	if key.pressed and key.keycode == ui_toggle_key:
		toggle_ui_hidden()
		get_viewport().set_input_as_handled()
		return
	if not ARROWS.has(key.keycode):
		return
	if key.pressed:
		var now := Time.get_ticks_msec()
		var prev: int = int(_last_press_ms.get(key.keycode, -99999))
		if now - prev <= double_tap_ms:
			_sprint[key.keycode] = true
		_last_press_ms[key.keycode] = now
	else:
		_sprint[key.keycode] = false
	get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED]:
		_points.clear()


func _gesture(event: InputEvent) -> void:
	var index: int = event.index
	var pos: Vector2 = event.position
	if event is InputEventScreenTouch:
		if event.pressed:
			_can_pick = _points.is_empty()
			_tap_origin = pos
			_points[index] = pos
		elif _points.erase(index) and _can_pick and not event.canceled:
			var unit := try_pick_at(get_canvas_transform().affine_inverse() * pos)
			if unit:
				select_unit(unit)
	elif _points.has(index):
		var prev := _points[index]
		_points[index] = pos
		if _points.size() == 2:
			var other := _points.values()[1 if _points.keys()[0] == index else 0] as Vector2
			var ratio := pos.distance_to(other) / maxf(1.0, prev.distance_to(other))
			_target_zoom = clampf(_target_zoom * ratio, zoom_min, zoom_max)
		elif _points.size() == 1 and (not _can_pick or pos.distance_to(_tap_origin) > 16):
			_can_pick = false
			if mode == Mode.OBSERVE:
				global_position -= (pos - prev) / zoom.x


func _nudge_zoom(zoom_in: bool) -> void:
	if zoom_in:
		_target_zoom = clampf(_target_zoom * zoom_step, zoom_min, zoom_max)
	else:
		_target_zoom = clampf(_target_zoom / zoom_step, zoom_min, zoom_max)


func _is_zoom_in_key(key: InputEventKey) -> bool:
	return key.keycode == KEY_EQUAL or key.keycode == KEY_PLUS or key.keycode == KEY_KP_ADD


func _is_zoom_out_key(key: InputEventKey) -> bool:
	return key.keycode == KEY_MINUS or key.keycode == KEY_KP_SUBTRACT


func _process(delta: float) -> void:
	if _subject_gone():
		_observe()
	var z := CameraZoom.smooth(zoom.x, _target_zoom, delta, zoom_smooth)
	zoom = Vector2(z, z)
	if mode != Mode.OBSERVE and is_instance_valid(subject) and subject is Node2D:
		global_position = (subject as Node2D).global_position
		return
	var motion := Vector2.ZERO
	var sprinting := false
	for key in ARROWS:
		if not Input.is_physical_key_pressed(key):
			_sprint[key] = false
			continue
		motion += DIR_OF[key]
		if _sprint.get(key, false):
			sprinting = true
	if motion == Vector2.ZERO:
		return
	var speed := move_speed * (sprint_multiplier if sprinting else 1.0)
	# 世界速度随缩放加大，拉远时扫图不会变肉。
	global_position += motion.normalized() * (speed / maxf(z, 0.05)) * delta


func select_unit(unit: Node) -> bool:
	if not _is_selectable(unit):
		return false
	if mode == Mode.CONTROL:
		_release_control()
	_bind_subject(unit)
	mode = Mode.FOLLOW
	_sync_view()
	return true


func enter_control() -> bool:
	if mode != Mode.FOLLOW or not _is_selectable(subject):
		return false
	_possess()
	mode = Mode.CONTROL
	_sync_view()
	return true


func step_back() -> void:
	if mode == Mode.CONTROL:
		_release_control()
		mode = Mode.FOLLOW
		_sync_view()
		return
	if mode == Mode.FOLLOW:
		_observe()


func toggle_ui_hidden() -> bool:
	_ui_hidden = not _ui_hidden
	_apply_ui_hidden()
	return _ui_hidden


func set_ui_hidden(hidden: bool) -> void:
	if _ui_hidden == hidden:
		return
	_ui_hidden = hidden
	_apply_ui_hidden()


func try_pick_at(world_pos: Vector2) -> Node:
	var best: Node = null
	var best_d := INF
	var space := get_world_2d().direct_space_state if get_world_2d() else null
	if space:
		var query := PhysicsPointQueryParameters2D.new()
		query.position = world_pos
		query.collision_mask = PICK_MASK
		query.collide_with_bodies = true
		query.collide_with_areas = false
		for hit in space.intersect_point(query, 16):
			var unit := _as_selectable(hit.get("collider"))
			if unit == null or not (unit is Node2D):
				continue
			var d := world_pos.distance_squared_to((unit as Node2D).global_position)
			if d < best_d:
				best_d = d
				best = unit
	if best:
		return best
	var radius_sq := pick_radius * pick_radius
	if not is_inside_tree():
		return null
	for node in get_tree().get_nodes_in_group(&"plane"):
		best = _closer_selectable(best, node, world_pos, radius_sq)
	for node in get_tree().get_nodes_in_group(&"station_turret"):
		best = _closer_selectable(best, node, world_pos, radius_sq)
	return best


func _closer_selectable(current: Node, node: Node, world_pos: Vector2, radius_sq: float) -> Node:
	var unit := _as_selectable(node)
	if unit == null or not (unit is Node2D):
		return current
	var d := world_pos.distance_squared_to((unit as Node2D).global_position)
	if d > radius_sq:
		return current
	if current == null:
		return unit
	if d < world_pos.distance_squared_to((current as Node2D).global_position):
		return unit
	return current


func _observe() -> void:
	_release_control()
	_disconnect_subject()
	subject = null
	mode = Mode.OBSERVE
	_sync_view()


func _possess() -> void:
	if subject is Ship:
		(subject as Ship).set_player_controlled(true)
	elif subject is StationTurret:
		(subject as StationTurret).player_controlled = true


func _release_control() -> void:
	if subject is Ship and is_instance_valid(subject):
		(subject as Ship).set_player_controlled(false)
	elif subject is StationTurret and is_instance_valid(subject):
		(subject as StationTurret).player_controlled = false


func _bind_subject(unit: Node) -> void:
	if subject == unit:
		return
	_disconnect_subject()
	subject = unit
	if subject == null:
		return
	if not subject.tree_exiting.is_connected(_on_subject_exiting):
		subject.tree_exiting.connect(_on_subject_exiting)
	if subject is StationTurret:
		var turret := subject as StationTurret
		if not turret.wrecked.is_connected(_on_subject_exiting):
			turret.wrecked.connect(_on_subject_exiting)


func _disconnect_subject() -> void:
	if subject == null or not is_instance_valid(subject):
		subject = null
		return
	if subject.tree_exiting.is_connected(_on_subject_exiting):
		subject.tree_exiting.disconnect(_on_subject_exiting)
	if subject is StationTurret:
		var turret := subject as StationTurret
		if turret.wrecked.is_connected(_on_subject_exiting):
			turret.wrecked.disconnect(_on_subject_exiting)
	subject = null


func _on_subject_exiting() -> void:
	_observe()


func _subject_gone() -> bool:
	return mode != Mode.OBSERVE and not _is_selectable(subject)


func _is_selectable(unit: Node) -> bool:
	if unit == null or not is_instance_valid(unit):
		return false
	if unit is Ship:
		return not (unit as Ship).is_dead
	if unit is StationTurret:
		return not (unit as StationTurret).is_destroyed
	return false


func _as_selectable(node: Variant) -> Node:
	var walk: Node = node as Node
	while walk:
		if _is_selectable(walk):
			return walk
		walk = walk.get_parent()
	return null


func _sync_view() -> void:
	if not is_inside_tree():
		return
	_points.clear()
	var bar := get_node_or_null("../Tools/Bar")
	if bar:
		bar.get_node("ControlUnit").visible = mode == Mode.FOLLOW
		bar.get_node("Back").visible = mode != Mode.OBSERVE
	var hud := _hud()
	var show := not _ui_hidden and mode != Mode.OBSERVE and _is_selectable(subject)
	if hud:
		_set_hud_visible(hud, show)
		if hud is ShipAmmoHud:
			(hud as ShipAmmoHud).subject = subject if show else null
	if show and subject is Node2D:
		global_position = (subject as Node2D).global_position
	_notify_mode_change()


func _apply_ui_hidden() -> void:
	var census := _census_hud()
	if census and census.has_method("set_overlay_visible"):
		census.call("set_overlay_visible", not _ui_hidden)
	elif census is CanvasItem:
		(census as CanvasItem).visible = not _ui_hidden
	_sync_view()
	_notify_ui_hidden()


func _notify_ui_hidden() -> void:
	var svc := get_tree().root.get_node_or_null("NotificationService") if get_tree() else null
	if svc == null:
		return
	svc.call(
		"show",
		"HUD",
		"已隐藏 · H 恢复" if _ui_hidden else "已显示",
		2.0,
		_Notify.Style.NEUTRAL,
	)


func _notify_mode_change() -> void:
	var key := _mode_notify_key()
	if key == _last_notify_key:
		return
	_last_notify_key = key
	var svc := get_tree().root.get_node_or_null("NotificationService") if get_tree() else null
	if svc == null:
		return
	match mode:
		Mode.OBSERVE:
			svc.call(
				"show",
				"观察模式",
				"左键选择单位 · 滚轮缩放 · 方向键平移 · H 隐藏 HUD",
				3.0,
				_Notify.Style.NEUTRAL,
			)
		Mode.FOLLOW:
			svc.call(
				"show",
				"跟踪 · %s" % _subject_label(),
				"F 接管操作 · Esc 返回观察",
				3.2,
				_Notify.Style.TRACK,
			)
		Mode.CONTROL:
			svc.call(
				"show",
				"操作中 · %s" % _subject_label(),
				"Esc 返回跟踪",
				0.0,
				_Notify.Style.CONTROL,
			)


func _mode_notify_key() -> String:
	var sid := str(subject.get_instance_id()) if is_instance_valid(subject) else "none"
	return "%s:%s" % [mode, sid]


func _subject_label() -> String:
	if not is_instance_valid(subject):
		return "单位"
	if subject is StationTurret:
		return "炮台"
	return subject.name


func _hud() -> Node:
	if player_hud_path.is_empty():
		return null
	return get_node_or_null(player_hud_path)


func _census_hud() -> Node:
	if census_hud_path.is_empty():
		return null
	return get_node_or_null(census_hud_path)


func _set_hud_visible(hud: Node, on: bool) -> void:
	if hud is CanvasLayer:
		(hud as CanvasLayer).visible = on
	elif hud is CanvasItem:
		(hud as CanvasItem).visible = on
