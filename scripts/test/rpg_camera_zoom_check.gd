extends "res://scripts/test/governance_test_kit.gd"

const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")
const CivilFields := preload("res://scripts/rpg/save/civil_field_contract.gd")
const ObserverCameraScene := preload("res://scene/showcase/observer_camera.tscn")
const ZOOM_MIN := CameraZoom.MIN
const ZOOM_MAX := CameraZoom.MAX


func _frames(count := 4) -> void:
	for i in count:
		await process_frame


func _touch(index: int, position: Vector2, pressed: bool = true) -> InputEventScreenTouch:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = position
	event.pressed = pressed
	return event


func _drag(index: int, position: Vector2) -> InputEventScreenDrag:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = position
	return event


func _wheel(up: bool) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.pressed = true
	event.button_index = MOUSE_BUTTON_WHEEL_UP if up else MOUSE_BUTTON_WHEEL_DOWN
	return event


func _key(keycode: Key) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.pressed = true
	return event


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_camera_zoom")
		return
	RpgSession.set_process(false)
	RpgSession.start_new_session(false)
	await _frames(8)
	var ground := current_scene as GravityWellGround
	check(ground != null, "新局应直接进入重力井飞行")
	if ground == null:
		done("rpg_camera_zoom")
		return
	var camera := ground._camera as Camera2D
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN) and is_equal_approx(camera.zoom.x, ZOOM_MIN),
		"默认镜头为 a=1.0")
	check(ground._zoom_btn != null and ground._zoom_btn.text.begins_with("镜头 1.0x"), "飞行顶栏提供镜头档位按钮")
	var observer = ObserverCameraScene.instantiate()
	check(is_equal_approx(float(observer.get("zoom_max")), ZOOM_MAX)
		and is_equal_approx(float(observer.get("zoom_step")), CameraZoom.STEP)
		and is_equal_approx(float(observer.get("zoom_smooth")), CameraZoom.SMOOTH),
		"三阵营观察相机共用缩放范围、步进与平滑参数")
	observer.free()
	check(CivilFields.audit_registry(RpgSaveGraph.new().SCHEMA).is_empty(), "新增镜头字段的存档权属审计通过")

	# 平滑：目标立即切换，实际镜头按观察相机同一指数曲线推进。
	ground.set_camera_zoom(ZOOM_MAX)
	check(is_equal_approx(ground._state.camera_zoom, ZOOM_MAX), "缩放目标写入会话状态")
	ground._advance_camera_zoom(0.016)
	check(camera.zoom.x > ZOOM_MIN and camera.zoom.x < ZOOM_MAX, "镜头缩放有中间帧而不是硬跳")
	for i in 300:
		ground._advance_camera_zoom(0.016)
	check(is_equal_approx(camera.zoom.x, ZOOM_MAX), "平滑收敛到 b=2.8")

	# 范围钳制与按钮在 a/b 间切换。
	ground.set_camera_zoom(10.0, false)
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MAX) and is_equal_approx(camera.zoom.x, ZOOM_MAX),
		"放大上限锁在 2.8")
	ground.set_camera_zoom(-5.0, false)
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN) and is_equal_approx(camera.zoom.x, ZOOM_MIN),
		"缩小下限锁在 1.0")
	ground._zoom_btn.pressed.emit()
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MAX), "镜头按钮从 a 切到 b")
	ground._zoom_btn.pressed.emit()
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN), "镜头按钮从 b 切回 a")

	# 桌面滚轮与 +/- 键。
	ground._unhandled_input(_wheel(true))
	check(ground.camera_zoom_target() > ZOOM_MIN, "滚轮向上放大")
	var after_up := ground.camera_zoom_target()
	ground._unhandled_input(_wheel(false))
	check(ground.camera_zoom_target() < after_up, "滚轮向下缩小")
	ground.set_camera_zoom(ZOOM_MIN, false)
	ground._unhandled_input(_key(KEY_EQUAL))
	check(ground.camera_zoom_target() > ZOOM_MIN, "加号键放大")
	ground.set_camera_zoom(ZOOM_MIN, false)
	ground._unhandled_input(_key(KEY_MINUS))
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN), "减号键不会低于 a")

	# 手柄：L1/LB 在 a/b 间切换，右摇杆上下连续缩放。
	PlayerInputService.set_prompt_device(InputPrompt.Device.JOY, InputPrompt.JoyStyle.PLAYSTATION)
	check(InputPrompt.action_label(&"camera_zoom") == "L1", "PS 手柄镜头提示为 L1")
	PlayerInputService.set_prompt_device(InputPrompt.Device.JOY, InputPrompt.JoyStyle.XBOX)
	check(InputPrompt.action_label(&"camera_zoom") == "LB" and ground._zoom_btn.text.contains("LB"),
		"Xbox 手柄镜头提示为 LB 并同步到顶栏")
	ground.set_camera_zoom(ZOOM_MIN, false)
	var shoulder := InputEventJoypadButton.new()
	shoulder.button_index = JOY_BUTTON_LEFT_SHOULDER
	shoulder.pressed = true
	ground._unhandled_input(shoulder)
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MAX), "手柄肩键从 a 切到 b")
	ground._unhandled_input(shoulder)
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN), "手柄肩键从 b 切回 a")
	check(PlayerInputService._actions.has(&"camera_zoom_axis"), "手柄右摇杆缩放动作已注册")
	var right_stick_registered := false
	for input in PlayerInputService._joy_inputs:
		if input.get("axis") == JOY_AXIS_RIGHT_Y:
			right_stick_registered = true
	check(right_stick_registered, "右摇杆 Y 轴已注册到 GUIDE 输入")
	check(is_equal_approx(PlayerInputService.camera_zoom_axis(), 0.0), "无手柄输入时缩放轴为 0")
	PlayerInputService.push_modal(&"zoom_test")
	check(is_equal_approx(PlayerInputService.camera_zoom_axis(), 0.0), "模态下缩放轴归零")
	PlayerInputService.pop_modal(&"zoom_test")
	ground.set_camera_zoom(ZOOM_MIN, false)
	ground._apply_camera_zoom_axis(-1.0, 0.1)
	check(ground.camera_zoom_target() > ZOOM_MIN, "手柄右摇杆向上放大")
	var before_down := ground.camera_zoom_target()
	ground._apply_camera_zoom_axis(1.0, 0.1)
	check(ground.camera_zoom_target() < before_down, "手柄右摇杆向下缩小")
	var before_dead := ground.camera_zoom_target()
	ground._apply_camera_zoom_axis(0.1, 0.1)
	check(is_equal_approx(ground.camera_zoom_target(), before_dead), "手柄右摇杆死区不缩放")
	ground.set_camera_zoom(NAN)
	check(is_finite(ground.camera_zoom_target()), "非有限缩放目标被忽略")
	ground.set_camera_zoom(ZOOM_MIN, false)
	var view_wheel := _wheel(true)
	view_wheel.position = Vector2(800, 450)
	view_wheel.global_position = view_wheel.position
	root.push_input(view_wheel, true)
	await process_frame
	check(ground.camera_zoom_target() > ZOOM_MIN, "真实视口滚轮事件放大")
	ground.set_camera_zoom(ZOOM_MIN, false)
	var real_shoulder := InputEventJoypadButton.new()
	real_shoulder.button_index = JOY_BUTTON_LEFT_SHOULDER
	real_shoulder.pressed = true
	root.push_input(real_shoulder, true)
	await process_frame
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MAX), "真实视口 L1 事件切换 a/b")
	var real_shoulder_up := InputEventJoypadButton.new()
	real_shoulder_up.button_index = JOY_BUTTON_LEFT_SHOULDER
	real_shoulder_up.pressed = false
	root.push_input(real_shoulder_up, true)
	await process_frame

	# 手机双指捏合：两指张开放大，且被摇杆占用的手指不参与捏合。
	ground.set_camera_zoom(ZOOM_MIN, false)
	ground._unhandled_input(_touch(10, Vector2(100, 100)))
	ground._unhandled_input(_touch(11, Vector2(200, 100)))
	ground._unhandled_input(_drag(11, Vector2(300, 100)))
	check(is_equal_approx(ground.camera_zoom_target(), 2.0), "双指张开按距离比例放大")
	ground._unhandled_input(_touch(10, Vector2(100, 100), false))
	ground._unhandled_input(_touch(11, Vector2(300, 100), false))
	ground._unhandled_input(_drag(11, Vector2(400, 100)))
	check(is_equal_approx(ground.camera_zoom_target(), 2.0), "抬手后结束捏合")
	PlayerInputService.set_prompt_device(InputPrompt.Device.TOUCH)
	await _frames(3)
	var pad := PlayerInputService.touch_pad
	var stick_touch := _touch(20, pad._center())
	check(pad.handle(stick_touch) and pad.owns_touch(20), "摇杆触点被虚拟按键占用")
	ground.set_camera_zoom(ZOOM_MIN, false)
	ground._unhandled_input(_touch(21, Vector2(500, 500)))
	ground._unhandled_input(_drag(21, Vector2(650, 500)))
	check(is_equal_approx(ground.camera_zoom_target(), ZOOM_MIN), "摇杆按住时单指拖动不会误触缩放")
	pad.handle(_touch(20, pad._center(), false))
	ground._unhandled_input(_touch(21, Vector2(650, 500), false))
	PlayerInputService.set_prompt_device(InputPrompt.Device.KEYBOARD)
	await _frames(2)

	# 跨重力井与站内往返持续，站内相机本身不改。
	ground.set_camera_zoom(2.3, false)
	check(RpgSession.enter_gravity_well(&"amber_forge"), "跃迁到另一重力井")
	await _frames(8)
	ground = current_scene as GravityWellGround
	check(ground != null and is_equal_approx(ground.camera_zoom_target(), 2.3)
		and is_equal_approx((ground._camera as Camera2D).zoom.x, 2.3), "跨重力井保持缩放")
	check(RpgSession.enter_gravity_well(&"qiming_hub"), "回到启明港重力井")
	await _frames(8)
	check(RpgSession.dock_station(&"qiming_station"), "停靠可行走空间站")
	await _frames(8)
	var station := current_scene as StationInterior
	check(station != null and is_equal_approx(RpgSession.state.camera_zoom, 2.3), "进站后缩放值保留")
	var avatar := station.get_avatar() if station != null else null
	var station_camera := avatar.get_node_or_null("Camera2D") as Camera2D if avatar != null else null
	check(station_camera != null and is_equal_approx(station_camera.zoom.x, 1.2), "站内步行相机不随飞行缩放改变")
	RpgSession.undock_to_well()
	await _frames(8)
	ground = current_scene as GravityWellGround
	check(ground != null and is_equal_approx(ground.camera_zoom_target(), 2.3), "出港后恢复飞行缩放")

	# 每个存档独立：不同槽位保存不同缩放，读档恢复各自值。
	ground.set_camera_zoom(2.8, false)
	check(RpgSession.save_manual_slot(1).ok, "写入手动档 1")
	ground.set_camera_zoom(1.4, false)
	check(RpgSession.save_manual_slot(2).ok, "写入手动档 2")
	check(RpgSession.load_slot("manual_01").ok, "读取手动档 1")
	await _frames(8)
	ground = current_scene as GravityWellGround
	check(ground != null and is_equal_approx(ground.camera_zoom_target(), 2.8)
		and is_equal_approx((ground._camera as Camera2D).zoom.x, 2.8), "存档 1 恢复自己的缩放")
	check(RpgSession.load_slot("manual_02").ok, "读取手动档 2")
	await _frames(8)
	ground = current_scene as GravityWellGround
	check(ground != null and is_equal_approx(ground.camera_zoom_target(), 1.4)
		and is_equal_approx((ground._camera as Camera2D).zoom.x, 1.4), "存档 2 恢复自己的缩放")

	# 旧载荷没有镜头字段时默认 a；非法值被拒绝。
	var snapshot := RpgSaveStore.snapshot(RpgSession.state)
	check(snapshot.ok, "生成当前存档快照")
	if snapshot.ok:
		var legacy: Dictionary = snapshot.data.duplicate(true)
		legacy.erase("camera_zoom")
		var old := RpgSaveStore.from_snapshot(legacy)
		check(old.ok and is_equal_approx(old.state.camera_zoom, ZOOM_MIN), "无镜头字段的旧载荷默认 a")
		var oldest: Dictionary = legacy.duplicate(true)
		oldest.erase("slot_metadata")
		var old10 := RpgSaveStore.from_snapshot(oldest)
		check(old10.ok and is_equal_approx(old10.state.camera_zoom, ZOOM_MIN), "十键历史载荷仍可读取并默认 a")
		var bad: Dictionary = snapshot.data.duplicate(true)
		bad["camera_zoom"] = 9.0
		check(not RpgSaveStore.from_snapshot(bad).ok, "超出范围的存档缩放被拒绝")
		for invalid in [0.5, "2.8", true]:
			var bad_value: Dictionary = snapshot.data.duplicate(true)
			bad_value["camera_zoom"] = invalid
			check(not RpgSaveStore.from_snapshot(bad_value).ok, "非法存档缩放被拒绝：%s" % str(invalid))
		var broken: Dictionary = snapshot.data.duplicate(true)
		broken["camera_zoom"] = NAN
		check(not RpgSaveStore.from_snapshot(broken).ok, "非有限存档缩放被拒绝")
		var unknown: Dictionary = snapshot.data.duplicate(true)
		unknown.erase("camera_zoom")
		unknown["unknown_key"] = 1
		check(not RpgSaveStore.from_snapshot(unknown).ok, "未知顶层载荷键被拒绝")
	var save_path := "user://test_zoom_invalid.sav"
	var live := RpgSession.state
	check(RpgSaveStore.write(live, save_path).ok, "写入有效缩放存档")
	var before_bytes := FileAccess.get_file_as_bytes(save_path)
	var old_zoom := live.camera_zoom
	live.camera_zoom = 9.0
	var failed_write := RpgSaveStore.write(live, save_path)
	live.camera_zoom = old_zoom
	check(not failed_write.ok and FileAccess.get_file_as_bytes(save_path) == before_bytes,
		"非法缩放写盘失败且不改动已有存档")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(save_path))

	# 街机模式复用同一套缩放控制器，并通过本机设置跨局/跨重启保留。
	SceneManager.change_scene("recruitment_ground")
	await _frames(8)
	var arcade := current_scene as RecruitmentGround
	check(arcade != null and is_equal_approx(arcade.camera_zoom_target(), ZOOM_MIN),
		"街机模式默认镜头为 a=1.0")
	if arcade != null:
		var arcade_hud := arcade.player_hud as RecruitmentHud
		check(arcade_hud != null and arcade_hud._zoom_button != null
			and arcade_hud._zoom_button.text.begins_with("镜头 1.0x"),
			"街机 HUD 提供镜头档位按钮")
		arcade_hud._zoom_button.pressed.emit()
		check(is_equal_approx(arcade.camera_zoom_target(), ZOOM_MAX), "街机镜头按钮从 a 切到 b")
		check(arcade_hud._zoom_button.text.begins_with("镜头 2.8x"), "街机镜头按钮文字同步")
		arcade.set_camera_zoom(ZOOM_MIN, false)
		var arcade_wheel := _wheel(true)
		arcade_wheel.position = Vector2(800, 450)
		arcade_wheel.global_position = arcade_wheel.position
		root.push_input(arcade_wheel, true)
		await process_frame
		check(arcade.camera_zoom_target() > ZOOM_MIN, "街机真实视口滚轮事件放大")
		arcade.set_camera_zoom(2.3, false)
		SceneManager.change_scene("start_page")
		await _frames(6)
		SceneManager.change_scene("recruitment_ground")
		await _frames(8)
		var arcade_again := current_scene as RecruitmentGround
		check(arcade_again != null and is_equal_approx(arcade_again.camera_zoom_target(), 2.3)
			and is_equal_approx((arcade_again.get_node("Camera2D") as Camera2D).zoom.x, 2.3),
			"街机重开/重进保留缩放")
		if arcade_again != null:
			arcade_again.set_camera_zoom(ZOOM_MAX, false)
			await _frames(2)
			check(is_equal_approx((arcade_again.get_node("Camera2D") as Camera2D).zoom.x, ZOOM_MAX),
				"街机镜头可放大到 b=2.8")
	if FileAccess.file_exists("user://settings.cfg"):
		DirAccess.remove_absolute(ProjectSettings.globalize_path("user://settings.cfg"))
	RpgSaveSlotCatalog.remove_manual(1)
	RpgSaveSlotCatalog.remove_manual(2)
	done("rpg_camera_zoom")
