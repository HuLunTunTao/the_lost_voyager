extends RefCounted

## 飞行场景共享镜头缩放控制器：输入、平滑、范围与标签文案由 RPG 重力井和街机模式共用。
const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")
const JOY_RATE: float = 1.2

signal changed(target: float)

var camera: Camera2D
var _current: float = CameraZoom.MIN
var _target: float = CameraZoom.MIN
var _pinch_points: Dictionary[int, Vector2] = {}
var _pinch_distance: float = 0.0


func bind(view: Camera2D, initial: float) -> void:
	camera = view
	_current = CameraZoom.clamp_zoom(initial)
	_target = _current
	_apply()


func current() -> float:
	return _current


func target() -> float:
	return _target


func label() -> String:
	return "镜头 %.1fx %s" % [_target, InputPrompt.bracket(&"camera_zoom")]


func set_target(value: float, smooth: bool = true) -> void:
	if not is_finite(value):
		return
	var clamped := CameraZoom.clamp_zoom(value)
	if is_equal_approx(clamped, _target):
		if not smooth:
			_current = clamped
			_apply()
		return
	_target = clamped
	if not smooth:
		_current = clamped
		_apply()
	changed.emit(_target)


func toggle() -> void:
	var middle := (CameraZoom.MIN + CameraZoom.MAX) * 0.5
	set_target(CameraZoom.MIN if _target >= middle else CameraZoom.MAX)


func adjust(factor: float) -> void:
	if not is_finite(factor):
		return
	set_target(_target * factor)


func tick(delta: float) -> void:
	apply_axis(PlayerInputService.camera_zoom_axis(), delta)
	advance(delta)


func advance(delta: float) -> void:
	if is_equal_approx(_current, _target):
		return
	_current = CameraZoom.smooth(_current, _target, delta)
	if absf(_current - _target) < CameraZoom.EPSILON:
		_current = _target
	_apply()


func apply_axis(axis: float, delta: float) -> void:
	if not is_finite(axis):
		return
	var magnitude := absf(axis)
	if magnitude <= PlayerInputService.STICK_DEADZONE:
		return
	var strength := (magnitude - PlayerInputService.STICK_DEADZONE) / (1.0 - PlayerInputService.STICK_DEADZONE)
	# 右摇杆向上（负 Y）放大，向下缩小；按推杆幅度决定速率。
	var direction := -1.0 if axis > 0.0 else 1.0
	adjust(exp(direction * strength * JOY_RATE * delta))


func reset_pinch() -> void:
	_pinch_points.clear()
	_pinch_distance = 0.0


func handle_input(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed and not touch.canceled and not PlayerInputService.touch_pad.owns_touch(touch.index):
			_pinch_points[touch.index] = touch.position
			_pinch_distance = _pinch_span()
			return _pinch_points.size() >= 2
		if not touch.pressed or touch.canceled:
			var was_pinching := _pinch_points.size() >= 2
			if _pinch_points.erase(touch.index):
				_pinch_distance = _pinch_span()
				return was_pinching
		return false
	if event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		if not _pinch_points.has(drag.index):
			return false
		_pinch_points[drag.index] = drag.position
		if _pinch_points.size() < 2:
			return false
		var span := _pinch_span()
		if _pinch_distance > 1.0 and span > 1.0:
			adjust(span / _pinch_distance)
		_pinch_distance = span
		return true
	if event is InputEventJoypadButton:
		var joy := event as InputEventJoypadButton
		if joy.pressed and joy.button_index == JOY_BUTTON_LEFT_SHOULDER:
			toggle()
			return true
		return false
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if not mouse.pressed or mouse.device == InputEvent.DEVICE_ID_EMULATION:
			return false
		if mouse.button_index == MOUSE_BUTTON_WHEEL_UP:
			adjust(CameraZoom.STEP)
			return true
		if mouse.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			adjust(1.0 / CameraZoom.STEP)
			return true
		return false
	if event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return false
		if key.keycode in [KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]:
			adjust(CameraZoom.STEP)
			return true
		if key.keycode in [KEY_MINUS, KEY_KP_SUBTRACT]:
			adjust(1.0 / CameraZoom.STEP)
			return true
	return false


func _apply() -> void:
	if camera != null:
		camera.zoom = Vector2(_current, _current)


func _pinch_span() -> float:
	if _pinch_points.size() < 2:
		return 0.0
	var points := _pinch_points.values()
	return (points[0] as Vector2).distance_to(points[1] as Vector2)
