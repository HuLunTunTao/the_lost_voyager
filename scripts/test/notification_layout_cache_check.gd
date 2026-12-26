extends SceneTree

const HUD_SCENE := preload("res://scene/ui/hud/notification_hud.tscn")

class Probe extends NotificationHud:
	var measurements := 0

	func _fit_label(label: Label, text: String, width: float, font_size: int, max_lines: int) -> void:
		measurements += 1
		super._fit_label(label, text, width, font_size, max_lines)

var _checks := 0
var _failures := 0
var _routes := 0
var _region := Rect2(10, 50, 570, 260)
var _compact := false
var _allowed := true
var _button := Button.new()
var _hud: Probe


func _initialize() -> void:
	_run.call_deferred()


func _check(value: bool, hint: String) -> void:
	_checks += 1
	if not value:
		_failures += 1
		push_error(hint)


func _layout() -> Dictionary:
	return {"region": _region, "compact": _compact, "button": _button,
		"plate": func(_width: float, _tint: Color, _icon: Texture2D, _id: int) -> void: pass}


func _test_key(code: Key, pressed: bool) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = pressed
	return event


func _install_bindings() -> void:
	for action in [&"open_notification", &"dismiss_notification"]:
		if not InputMap.has_action(action):
			InputMap.add_action(action)
		InputMap.action_erase_events(action)
	InputMap.action_add_event(&"open_notification", _test_key(KEY_J, false))
	InputMap.action_add_event(&"dismiss_notification", _test_key(KEY_K, false))
	var pad := InputEventJoypadButton.new()
	pad.device = -1
	pad.button_index = JOY_BUTTON_RIGHT_STICK
	InputMap.action_add_event(&"open_notification", pad)


func _tick(seconds: float) -> void:
	_hud._last_usec = Time.get_ticks_usec() - roundi(seconds * 1000000.0)
	_hud._process(0.0)


func _steady() -> void:
	_tick(0.03)
	await process_frame
	_tick(0.03)
	await process_frame


func _run() -> void:
	_install_bindings()
	InputPrompt.force_device(InputPrompt.Device.KEYBOARD)
	_button.size = Vector2(100, 34)
	_button.position = Vector2(1, 1)
	root.add_child(_button)
	var view := HUD_SCENE.instantiate()
	view.set_script(Probe)
	_hud = view as Probe
	root.add_child(_hud)
	_hud.set_process(false)
	_hud.configure(_layout, func(_target: TabletOpenRequest) -> bool: return _allowed,
		func(_target: TabletOpenRequest, _message: Dictionary) -> bool:
			_routes += 1
			return true
	)
	var req := TabletOpenRequest.new(&"trade")
	_hud.push("民用货运回执", "保持文字与操作提示", 3.0, NotificationHud.Style.FINANCE, true, req)
	await _steady()
	var start := _hud.measurements
	var initial_value := _hud._progress.value
	var fill := _hud._progress.get_theme_stylebox("fill")
	var card := _hud._panel
	for n in 8:
		_tick(0.01)
		await process_frame
	_check(_hud.measurements == start, "稳定帧不能重新测量文字")
	_check(_hud._progress.get_theme_stylebox("fill") == fill, "稳定帧复用现有样式")
	_check(_hud._progress.value < initial_value and _hud._progress.value > 0.0, "倒计时独立更新")
	_check(_hud._panel == card and _hud._key.text == "[J] 打开", "原卡片和键盘操作指引保留")

	var ticks := {"count": 0}
	_hud._progress.value_changed.connect(func(_value: float) -> void: ticks.count += 1)
	_region.size.x = 510.0
	_tick(0.01)
	_check(_hud.measurements > start and is_equal_approx(_hud._panel.size.x, 510.0)
		and is_equal_approx(_hud._stack.size.x, 510.0), "缩窄后重排且不超出可用区域")
	_check(ticks.count == 1, "重排与逐帧计时同帧仅发一次进度信号")
	start = _hud.measurements
	_region.position.x += 20.0
	_tick(0.01)
	_check(_hud.measurements == start and is_equal_approx(_hud._reveal.position.x, _region.position.x),
		"位置移动更新布局避让，但不重复测量相同宽度")

	_hud._title.add_theme_font_override("font", SystemFont.new())
	_tick(0.01)
	_check(_hud.measurements > start, "外部主题替换取消原测量缓存")
	start = _hud.measurements
	InputPrompt.force_device(InputPrompt.Device.JOY)
	_tick(0.01)
	_check(_hud.measurements > start and _hud._key.text == "[R3] 打开", "手柄设备变化刷新真实按键")
	start = _hud.measurements
	_allowed = false
	_tick(0.01)
	_check(_hud.measurements > start and not _hud._key.visible, "不可跳转时不展示操作提示")
	_allowed = true

	_compact = true
	_region.size = Vector2(500, 90)
	_button.grab_focus()
	_tick(0.3)
	_check(_hud._reveal.clip_contents and _hud._key.visible, "平板聚焦时保留手柄提示")
	start = _hud.measurements
	_button.release_focus()
	_tick(0.01)
	_check(_hud.measurements > start and not _hud._key.visible, "平板失焦刷新按键可见状态")
	start = _hud.measurements
	_button.grab_focus()
	_tick(0.01)
	_check(_hud.measurements > start and _hud._key.visible, "平板重新聚焦恢复提示")
	_region.size = Vector2(100, 30)
	var remaining: float = _hud._visible[0].remaining
	_tick(0.2)
	_check(not _hud.is_showing() and is_equal_approx(_hud._visible[0].remaining, remaining),
		"无安全空间仍隐藏卡片且暂停倒计时")
	_region.size = Vector2(500, 90)
	_tick(0.3)
	_check(_hud.is_showing(), "安全空间恢复后继续显示")
	_tick(3.2)
	_tick(0.2)
	_check(not _hud.is_showing() and _hud._visible.is_empty(), "平板定时到期后收回并移除临时卡片")
	_hud.push("关闭提示", "", 0.0, NotificationHud.Style.FINANCE, true, req)
	_tick(0.3)
	var open_copy := _hud._key.text
	var close_label := _hud._panel.find_child("Close", true, false) as Label
	var close_copy := close_label.text
	_hud._dismiss()
	_button.release_focus()
	_tick(0.03)
	_check(_hud._key.visible and _hud._key.text == open_copy and close_label.text == close_copy,
		"正在关闭的卡片失焦也不会闪动重排提示")
	_tick(0.3)
	_check(_hud._visible.is_empty(), "手动关闭仍按原动画结束")

	_compact = false
	_region.size = Vector2(570, 260)
	InputPrompt.force_device(InputPrompt.Device.KEYBOARD)
	_hud.push("键盘回执", "", 0.0, NotificationHud.Style.FINANCE, true, req)
	_tick(0.2)
	root.push_input(_test_key(KEY_J, true))
	root.push_input(_test_key(KEY_J, false))
	_check(_routes == 1 and not _hud.is_showing(), "真实 HUD 键盘事件只打开一次")
	_hud.push("手柄回执", "", 0.0, NotificationHud.Style.FINANCE, true, req)
	_tick(0.2)
	var pad := InputEventJoypadButton.new()
	pad.button_index = JOY_BUTTON_RIGHT_STICK
	pad.pressed = true
	root.push_input(pad)
	pad = pad.duplicate()
	pad.pressed = false
	root.push_input(pad)
	_check(_routes == 2 and not _hud.is_showing(), "真实 HUD 手柄事件只打开一次")

	_hud.push("指针回执", "", 0.0, NotificationHud.Style.FINANCE, true, req)
	_tick(0.2)
	await process_frame
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = _hud._panel.get_global_rect().get_center()
	click.pressed = true
	root.push_input(click, true)
	click = click.duplicate()
	click.pressed = false
	root.push_input(click, true)
	_check(_routes == 3 and not _hud.is_showing(), "真实 HUD 鼠标事件只打开一次")

	_hud.queue_free()
	_button.queue_free()
	print("notification_layout_cache COMPLETE checks=", _checks, " failures=", _failures)
	quit(1 if _failures else 0)
