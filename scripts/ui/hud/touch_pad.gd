extends Control

signal fire_pressed(slot: int)

const FONT := preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
const LABELS := ["Q", "W", "E", "R", "推进", "刹车", "交互", "武器"]
const RADIUS := 146.0
const STICK_HIT_RADIUS := RADIUS + 36.0
const BUTTON_HIT_RADIUS := 72.0
const STICK := -1
var stick := Vector2.ZERO
var aim := Vector2.ZERO
var _owners: Dictionary[int, int] = {}
var _buttons: Array[int] = []
var _scene_id := 0
var _service: Node


func _ready() -> void:
	_service = get_parent().get_parent()
	mouse_filter = MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	resized.connect(reset)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	hide()


func _on_safe_rect_changed(_rect: Rect2) -> void:
	reset()


func _safe_rect() -> Rect2:
	var viewport_rect := SafeArea.rect_for(get_viewport())
	return get_global_transform_with_canvas().affine_inverse() * viewport_rect


func _process(_delta: float) -> void:
	if not visible and InputPrompt.last_device != InputPrompt.Device.TOUCH:
		return
	_sync_context()


func _sync_context() -> void:
	var scene := get_tree().current_scene
	var id := scene.get_instance_id() if scene else 0
	var buttons: Array[int] = []
	if scene and InputPrompt.last_device == InputPrompt.Device.TOUCH and not _service.has_open_modal():
		var camera := scene.get_node_or_null("ObserverCamera")
		if scene is StationInterior and _service.current_mode() == _service.InputMode.STATION_WALK:
			buttons.assign([6])
		elif scene is Ground and _service.current_mode() == _service.InputMode.SPACE_FLIGHT and (not camera or camera.mode == camera.Mode.CONTROL):
			buttons.assign([0, 1, 2, 3, 4, 5])
			if scene is GravityWellGround:
				buttons.append_array([6, 7])
	if id != _scene_id or buttons != _buttons:
		reset()
		_scene_id = id
		_buttons = buttons
		visible = not buttons.is_empty()
		queue_redraw()


func reset() -> void:
	_owners.clear()
	stick = Vector2.ZERO
	aim = Vector2.ZERO
	queue_redraw()


func held(button: int) -> bool:
	return _owners.find_key(button) != null


func owns_touch(index: int) -> bool:
	return _owners.has(index)


func has_stick() -> bool:
	return _buttons.has(0)


func _center() -> Vector2:
	var safe := _safe_rect()
	return safe.position + Vector2(248 * _controls_scale(), safe.size.y - 245 * _controls_scale())


func _button_center(button: int) -> Vector2:
	return _safe_rect().end - Vector2(365 - (button % 2) * 178, 150 + floori(button / 2.0) * 152) * _controls_scale()


func _controls_scale() -> float:
	var bounds := _safe_rect().size
	# 左侧摇杆与四排按键各自保留完整命中圈，窄窗口时同步缩放视觉与触点。
	return minf(1.0, minf(bounds.x / 900.0, bounds.y / 700.0))


func notification_bottom() -> float:
	# 普通通知靠左，给摇杆及其命中圈留出空间。
	return (get_global_transform_with_canvas() * (_center() - Vector2(0, STICK_HIT_RADIUS * _controls_scale()))).y - 12.0


func handle(event: InputEvent) -> bool:
	if event is InputEventScreenTouch and event.pressed and not event.canceled:
		_sync_context()
		if not visible:
			return false
		var pos := _event_position(make_input_local(event))
		var safe := _safe_rect()
		if not safe.has_point(pos):
			return false
		var controls_scale := _controls_scale()
		if pos.distance_to(_center()) <= STICK_HIT_RADIUS * controls_scale and not held(STICK):
			_owners[event.index] = STICK
			_move(pos)
		else:
			for button in _buttons:
				if pos.distance_to(_button_center(button)) > BUTTON_HIT_RADIUS * controls_scale:
					continue
				_owners[event.index] = button
				if button < 4:
					fire_pressed.emit(button)
				elif button >= 6:
					_service.touch_action.emit(&"interact" if button == 6 else &"toggle_weapons")
					return true
				break
		queue_redraw()
		return _owners.has(event.index)
	if not _owners.has(event.index):
		return false
	var local_position := _event_position(make_input_local(event))
	var controls_scale := _controls_scale()
	var button := _owners[event.index]
	if event is InputEventScreenTouch:
		_owners.erase(event.index)
		if button == STICK:
			stick = Vector2.ZERO
	elif button == STICK:
		var safe := _safe_rect()
		_move(local_position.clamp(safe.position, safe.end))
	elif not _safe_rect().has_point(local_position) or local_position.distance_to(_button_center(button)) > 96 * controls_scale:
		_owners.erase(event.index)
	queue_redraw()
	return true


func _event_position(event: InputEvent) -> Vector2:
	if event is InputEventScreenTouch:
		return event.position
	if event is InputEventScreenDrag:
		return event.position
	return Vector2.ZERO


func _move(pos: Vector2) -> void:
	stick = ((pos - _center()) / (RADIUS * _controls_scale())).limit_length()
	if stick.length() < 0.22:
		stick = Vector2.ZERO
	else:
		aim = stick.normalized()


func _draw() -> void:
	var rim := Color(0.52, 0.85, 1.0, 0.8)
	var base := Color(0.03, 0.1, 0.17, 0.68)
	var controls_scale := _controls_scale()
	draw_circle(_center(), RADIUS * controls_scale, base)
	draw_circle(_center(), RADIUS * controls_scale, rim, false, 4.0 * controls_scale, true)
	draw_circle(_center() + stick * 102.0 * controls_scale, 44 * controls_scale, rim)
	for button in _buttons:
		var pos := _button_center(button)
		draw_circle(pos, 68 * controls_scale, rim if held(button) else base)
		draw_circle(pos, 68 * controls_scale, rim, false, 3.0 * controls_scale, true)
		draw_set_transform(pos, 0.0, Vector2.ONE * controls_scale)
		draw_string(FONT, Vector2(-64, 14), LABELS[button], HORIZONTAL_ALIGNMENT_CENTER, 128, 40)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
