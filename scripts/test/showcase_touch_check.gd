extends "res://scripts/test/automated_check_tree.gd"

var _failures: PackedStringArray = []


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures.append(message)


func _touch(index: int, pos: Vector2, pressed: bool = true) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = pos
	event.pressed = pressed
	root.push_input(event, true)


func _initialize() -> void:
	SceneManager.change_scene("start_page")
	await scene_changed
	_check(not current_scene.has_node("Content/ShowcaseButton"), "showcase still on home")
	current_scene.get_node("Content/Stage/BottomRight").pressed.emit()
	await scene_changed
	current_scene.get_node("Content/Stage/MenuScroll/MenuList/ShowcaseButton").pressed.emit()
	await scene_changed
	var bar := current_scene.get_node("Tools/Bar")
	var sample := bar.get_node("Sample")
	if OS.get_environment("SHOWCASE_WALL_CHECK") == "1":
		sample.pressed.emit()
		while sample.disabled:
			await process_frame
		var actual: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(sample.saved_path))
		_check(actual.status == "complete" and actual.wall_s >= 12 and actual.frames > 0, "wall sample")
		print("sample wall_s=", actual.wall_s, " frames=", actual.frames, " file=", sample.saved_path)
	sample.pressed.emit()
	var first: int = sample._warmup_end
	for frame in 721:
		sample._sample(first + roundi(frame * 1e6 / 60.0))
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(sample.saved_path))
	_check(data.status == "complete" and data.frames == 720 and data.mean_fps == 60.0 and data.p95_ms < 17, "sample")
	_check(data.frame_ms.size() == 720 and data.timeline.size() == 12, "frame and second samples")
	_check(data.timeline[-1].frames == 720 and data.timeline[-1].s == 12.0, "timeline boundary")
	DirAccess.remove_absolute(sample.saved_path)
	sample.pressed.emit()
	sample.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	data = JSON.parse_string(FileAccess.get_file_as_string(sample.saved_path))
	_check(data.status == "interrupted" and not data.has("mean_fps"), "pause")
	DirAccess.remove_absolute(sample.saved_path)
	bar.get_node("Stats").pressed.emit()
	_check(not current_scene.get_node("CombatCensusHud").overlay_visible, "overlay still visible")
	var cam := current_scene.get_node("ObserverCamera")
	_touch(0, Vector2(700, 650))
	var drag := InputEventScreenDrag.new()
	drag.position = Vector2(900, 650)
	root.push_input(drag, true)
	_touch(0, drag.position, false)
	_check(cam.position.x < -100, "camera drag")
	var ship := current_scene.get_node("Arena").get_children().filter(func(node: Node) -> bool: return node is Ship)[0] as Ship
	_check(cam.select_unit(ship), "select")
	bar.get_node("ControlUnit").pressed.emit()
	var pad := PlayerInputService.touch_pad
	PlayerInputService.discard_pending_presses(ship)
	_touch(0, pad._center() + Vector2.DOWN * 120)
	_touch(1, pad._button_center(0))
	_touch(2, pad._button_center(4))
	_check(PlayerInputService.current_aim_direction(ship).is_equal_approx(Vector2.DOWN), "aim")
	_check(PlayerInputService.consume_fire_slot(ship, 0) and not PlayerInputService.consume_fire_slot(ship, 0), "trigger once")
	_check(PlayerInputService.fire_slot_zero_held() and PlayerInputService.is_throttle_active(), "multi-touch")
	_touch(2, Vector2.ZERO, false)
	_check(not PlayerInputService.is_throttle_active() and pad.held(0), "independent release")
	var mouse := InputEventMouseButton.new()
	mouse.pressed = true
	mouse.device = InputEvent.DEVICE_ID_EMULATION
	PlayerInputService.note_input(mouse)
	_check(pad.held(0), "emulated mouse stole focus")
	mouse.device = 0
	PlayerInputService.note_input(mouse)
	_check(not pad.held(0) and pad.stick == Vector2.ZERO, "mouse switch")
	_touch(1, pad._button_center(2))
	var joy := InputEventJoypadButton.new()
	joy.pressed = true
	PlayerInputService.note_input(joy)
	_check(not pad.held(2) and InputPrompt.last_device == InputPrompt.Device.JOY, "controller switch")
	_touch(1, pad._button_center(1))
	PlayerInputService.push_modal(&"test")
	PlayerInputService.pop_modal(&"test")
	_check(not pad.held(1) and not PlayerInputService.consume_fire_slot(ship, 1), "modal reset")
	bar.get_node("Home").pressed.emit()
	await scene_changed
	_check(current_scene.name == &"StartPage", "home")
	for failure in _failures:
		push_error(failure)
	if _failures.is_empty():
		print("showcase_touch_check: OK")
	finish_check(int(not _failures.is_empty()))
