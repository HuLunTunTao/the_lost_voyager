extends Control

signal fire_pressed(slot: int)

const FONT := preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
const LABELS := ["Q", "W", "E", "R", "推进", "刹车", "交互", "武器"]
const RADIUS := 146.0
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
	hide()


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


func _center() -> Vector2:
	return Vector2(248, size.y - 245)


func _button_center(button: int) -> Vector2:
	return size - Vector2(365 - (button % 2) * 178, 150 + floori(button / 2.0) * 152)


func handle(event: InputEvent) -> bool:
	if event is InputEventScreenTouch and event.pressed and not event.canceled:
		_sync_context()
		if not visible:
			return false
		var pos: Vector2 = event.position
		if pos.distance_to(_center()) <= RADIUS + 36 and not held(STICK):
			_owners[event.index] = STICK
			_move(pos)
		else:
			for button in _buttons:
				if pos.distance_to(_button_center(button)) > 72:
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
	var button := _owners[event.index]
	if event is InputEventScreenTouch:
		_owners.erase(event.index)
		if button == STICK:
			stick = Vector2.ZERO
	elif button == STICK:
		_move(event.position)
	elif event.position.distance_to(_button_center(button)) > 96:
		_owners.erase(event.index)
	queue_redraw()
	return true


func _move(pos: Vector2) -> void:
	stick = ((pos - _center()) / RADIUS).limit_length()
	if stick.length() < 0.22:
		stick = Vector2.ZERO
	else:
		aim = stick.normalized()


func _draw() -> void:
	var rim := Color(0.52, 0.85, 1.0, 0.8)
	var base := Color(0.03, 0.1, 0.17, 0.68)
	draw_circle(_center(), RADIUS, base)
	draw_circle(_center(), RADIUS, rim, false, 4.0, true)
	draw_circle(_center() + stick * 102.0, 44, rim)
	for button in _buttons:
		var pos := _button_center(button)
		draw_circle(pos, 68, rim if held(button) else base)
		draw_circle(pos, 68, rim, false, 3.0, true)
		draw_string(FONT, pos + Vector2(-64, 14), LABELS[button], HORIZONTAL_ALIGNMENT_CENTER, 128, 40)
