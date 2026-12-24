extends "res://scripts/test/governance_test_kit.gd"

const FORBIDDEN := ["›", "‹", "−"]
const OUTPUT := &"VOYAGER_WINDOW_OUTPUT"
const RESULT := &"VOYAGER_WINDOW_RESULT"
const SIZE := &"VOYAGER_WINDOW_SIZE"


func _run() -> void:
	var display := DisplayServer.get_name()
	check(display != "headless", "macOS 窗口验收必须使用真实显示后端")
	var expected := OS.get_environment(SIZE)
	for attempt in 200:
		if root.has_focus():
			break
		if attempt % 10 == 0:
			DisplayServer.window_move_to_foreground(root.get_window_id())
		await create_timer(0.05).timeout
	check(root.has_focus(), "真实窗口取得前台焦点后再发送系统输入")
	if not expected.is_empty():
		var parts: Array[int] = [expected.get_slice("x", 0).to_int(), int(expected.get_slice("x", 1))]
		root.size = Vector2i(parts[0], parts[1])
		# The project renders at a fixed 2200x1200 viewport. Change the logical
		# viewport as well so 1280x720 verifies layout, not only a scaled image.
		root.content_scale_size = Vector2i(parts[0], parts[1])
	var size: Vector2i = root.size
	if not expected.is_empty():
		check(size == root.content_scale_size, "窗口与逻辑视口按请求尺寸 %s 启动" % expected)
	var output := OS.get_environment(OUTPUT)
	check(not output.is_empty(), "提供窗口截图目录")
	var s := UniverseState.create_new()
	var region := s.governance.region(&"qiming_hub")
	(s.governance.governments.get(region.holder) as GovernmentState).leader = &"player"
	var firm := charter_company(s, "窗口验收公司")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await _frames(6)
	check(shell.is_visible_in_tree() and shell.size.x > 0 and shell.size.y > 0, "平板外壳在真实窗口中可见")
	_check_shell_bounds(shell)
	await _capture(output, "01_tablet_home")
	_scan_text(shell)

	shell._navigate(GovernanceMoney.request(&"qiming_hub"))
	await _frames(4)
	var dash := shell.get_active_app_node() as RegionalDashboard
	check(dash != null, "真实窗口打开当前任期治理页")
	if not dash:
		await _finish(output)
		return
	var ledger := dash.get_node("%ShowLedger") as Button
	var government := dash.get_node("%ShowGovernment") as Button
	ledger.grab_focus()
	await _frames(2)
	await _mouse_click(ledger)
	check(dash.pane == &"ledger" and (dash.get_node("%Sheet") as Control).is_visible_in_tree(),
		"鼠标点击进入当前任期账本")
	await _capture(output, "02_governance_mouse")
	await _key(KEY_ESCAPE)
	check(dash.pane.is_empty(), "键盘返回关闭账本")

	government.grab_focus()
	await _frames(2)
	await _key(KEY_ENTER)
	check(dash.pane == &"government" and (dash.get_node("%Sheet") as Control).is_visible_in_tree(),
		"键盘确认进入政府面板")
	await _capture(output, "03_governance_keyboard")
	await _key(KEY_ESCAPE)
	check(dash.pane.is_empty(), "键盘返回关闭政府面板")

	ledger.grab_focus()
	await _frames(2)
	var accept := InputEventJoypadButton.new()
	accept.device = 0
	accept.button_index = JOY_BUTTON_A
	check(InputMap.event_is_action(accept, &"ui_accept"), "手柄 A 键映射到界面确认")
	await _joy(JOY_BUTTON_A)
	check(dash.pane == &"ledger", "手柄 A 键确认进入账本")
	await _capture(output, "04_governance_gamepad")
	await _joy(JOY_BUTTON_B)
	check(dash.pane.is_empty(), "手柄 B 键返回概览")
	_scan_text(shell)

	var enterprise := TabletOpenRequest.new(&"enterprise", &"link", String(firm))
	enterprise.page = &"assets"
	shell._navigate(enterprise)
	await _frames(5)
	var panel := shell.get_active_app_node() as EnterprisePanel
	check(panel != null and panel.find_child("CivicDutyDesk", true, false) != null,
		"企业资产页在真实窗口显示值守表")
	await _capture(output, "05_enterprise_assets")
	_check_app_bounds(shell, "企业资产页")
	for tab in panel.get_node("Tabs").get_children():
		var button := tab as Button
		check(button.is_visible_in_tree() and button.get_global_rect().end.x <= panel.get_global_rect().end.x + 1.0,
			"企业页签 %s 完整可见" % button.text)
	_scan_text(shell)

	var stock := TabletOpenRequest.new(&"finance", &"link", "qiming_commerce")
	stock.page = &"stock"
	shell._navigate(stock)
	await _frames(5)
	var finance := shell.get_active_app_node() as SpaceNetPanel
	check(finance != null and finance.exchange.is_visible_in_tree(), "证券页在真实窗口显示标的数据")
	_check_app_bounds(shell, "证券页")
	await _capture(output, "06_stock")
	_scan_text(shell)

	shell._navigate(TabletOpenRequest.new(&"funds", &"link"))
	await _frames(5)
	check(shell.get_active_app_node() != null, "资金页在真实窗口可打开")
	_check_app_bounds(shell, "资金页")
	await _capture(output, "07_funds")
	_scan_text(shell)

	shell.restore_time()
	shell.queue_free()
	await _frames(2)
	SceneManager.change_scene("start_page")
	await _frames(6)
	var settings := current_scene.get_node("Content/SettingsButton") as Button
	await _mouse_click(settings)
	var external := root.get_node_or_null("ExternalUi")
	check(external != null and external._mode == "settings", "开始页设置通过真实点击打开")
	if external:
		_scan_text(external)
		await _capture(output, "08_system_settings")
		await _key(KEY_ESCAPE)
		check(not is_instance_valid(external), "Esc 关闭开始页设置")
		await _mouse_click(settings)
		external = root.get_node_or_null("ExternalUi")
		check(external != null, "重新打开设置验证手柄返回")
		await _joy(JOY_BUTTON_B)
		check(not is_instance_valid(external), "手柄 B 关闭开始页设置")
	await _capture(output, "09_start_page")
	RpgSession.start_new_session()
	await _frames(6)
	var interior := current_scene as StationInterior
	interior.open_tablet(&"profile")
	await _frames(3)
	var auto := RpgSession.autosave("真实窗口缩略图验收", false)
	check(auto.ok, "真实窗口写入自动存档")
	if auto.ok:
		await RpgSession.capture_autosave_thumbnail(String(auto.slot_id))
		check(SceneManager.presented_is_clear(), "自动缩略图等待地名卡完全退出")
		# 截图不再隐藏任何界面，这里只取回平板用于收尾，不再断言它的可见性。
		var tablet := interior.notification_tablet()
		var thumbnail := Image.load_from_file(RpgSaveSlotCatalog.path(String(auto.slot_id), ".png"))
		check(thumbnail != null and thumbnail.get_width() == 480 and thumbnail.get_height() == 270,
			"自动缩略图写入固定预览尺寸")
		if thumbnail:
			var brightness := 0.0
			var samples := 0
			for y in range(0, thumbnail.get_height(), 12):
				for x in range(0, thumbnail.get_width(), 12):
					var pixel := thumbnail.get_pixel(x, y)
					brightness += pixel.r + pixel.g + pixel.b
					samples += 1
			check(samples > 0 and brightness / samples > 0.03, "自动缩略图不是黑幕或地名卡")
		if tablet:
			tablet.restore_time()
			tablet.queue_free()
	await _finish(output)


func _check_shell_bounds(shell: TabletShell) -> void:
	var screen := shell.get_node("TabletBezel/Screen") as Control
	var status := shell.get_node("TabletBezel/Screen/ScreenLayout/Status") as Control
	var dock := shell.get_node("TabletBezel/Screen/Dock") as Control
	var screen_rect := screen.get_global_rect()
	var status_rect := status.get_global_rect()
	var dock_rect := _visual_rect(dock)
	check(dock_rect.position.y >= status_rect.end.y - 1.0, "窄窗口 Dock 不遮挡状态栏操作")
	for path in ["Bar/Nav/Back", "Bar/Nav/Forward", "Bar/Inbox/Messages", "Bar/Close"]:
		var control := status.get_node_or_null(path) as Control
		check(control != null and control.is_visible_in_tree()
			and control.get_global_rect().end.x <= screen_rect.end.x + 1.0,
			"状态栏 %s 完整保留在屏幕内" % path)


func _check_app_bounds(shell: TabletShell, label: String) -> void:
	var view := shell.get_active_app_node()
	var screen := shell.get_node("TabletBezel/Screen") as Control
	var screen_rect := screen.get_global_rect()
	check(view != null and view.get_global_rect().position.x >= screen_rect.position.x
		and view.get_global_rect().position.y >= screen_rect.position.y
		and view.get_global_rect().end.x <= screen_rect.end.x + 1.0
		and view.get_global_rect().end.y <= screen_rect.end.y + 1.0,
		label + "：应用根节点没有超出内容宿主")


func _visual_rect(control: Control) -> Rect2:
	var transform := control.get_global_transform_with_canvas()
	return Rect2(transform.origin, Vector2(transform.x.length() * control.size.x,
		transform.y.length() * control.size.y))


func _frames(count := 3) -> void:
	for i in count:
		await process_frame


func _capture(output: String, name_text: String) -> void:
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check(image != null and image.get_width() > 0 and image.get_height() > 0, "截图 %s 有实际像素" % name_text)
	if image != null:
		image.save_png(output.path_join(name_text + ".png"))


func _key(code: Key) -> void:
	var down := InputEventKey.new()
	down.keycode = code
	down.physical_keycode = code
	down.pressed = true
	Input.parse_input_event(down)
	await _frames(2)
	var up := InputEventKey.new()
	up.keycode = code
	up.physical_keycode = code
	up.pressed = false
	Input.parse_input_event(up)
	await _frames(3)


func _joy(button: JoyButton) -> void:
	var down := InputEventJoypadButton.new()
	down.device = 0
	down.button_index = button
	down.pressed = true
	root.push_input(down)
	await _frames(2)
	var up := InputEventJoypadButton.new()
	up.device = 0
	up.button_index = button
	up.pressed = false
	root.push_input(up)
	await _frames(3)


func _mouse_click(control: Control) -> void:
	var position := control.get_global_rect().get_center()
	var motion := InputEventMouseMotion.new()
	motion.position = position
	motion.global_position = position
	Input.parse_input_event(motion)
	await _frames(2)
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	down.position = position
	down.global_position = position
	Input.parse_input_event(down)
	await _frames(2)
	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	up.position = position
	up.global_position = position
	Input.parse_input_event(up)
	await _frames(3)


func _scan_text(root_node: Node) -> void:
	var bad: Array[String] = []
	for node in root_node.find_children("*", "Control", true, false):
		var control := node as Control
		if not control.is_visible_in_tree():
			continue
		for property in ["text", "tooltip_text", "accessibility_name"]:
			var value: Variant = control.get(property)
			if value == null:
				continue
			var text := str(value)
			for glyph in FORBIDDEN:
				if text.contains(glyph):
					bad.append(String(control.get_path()) + ":" + glyph)
	check(bad.is_empty(), "可见界面文字不使用像素字体缺失的 ›、‹、−")
	if not bad.is_empty():
		print("WINDOW GLYPHS ",bad)


func _finish(output: String) -> void:
	var result_path := OS.get_environment(RESULT)
	if not result_path.is_empty():
		var files: Array[String] = []
		for name_text in ["01_tablet_home","02_governance_mouse","03_governance_keyboard",
				"04_governance_gamepad","05_enterprise_assets","06_stock","07_funds","08_system_settings","09_start_page"]:
			var path := output.path_join(name_text + ".png")
			if FileAccess.file_exists(path):
				files.append(path)
		var file := FileAccess.open(result_path, FileAccess.WRITE)
		if file:
			file.store_string(JSON.stringify({
				"ok": failures == 0,
				"checks": checks,
				"failures": failures,
				"display": DisplayServer.get_name(),
				"size": [root.size.x, root.size.y],
				"focused": root.has_focus(),
				"connected_joypads": Input.get_connected_joypads(),
				"screenshots": files,
			}))
			file.close()
	done("rpg_macos_window")
