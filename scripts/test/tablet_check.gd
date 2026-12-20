extends "res://scripts/test/enterprise_checks.gd"

# 入口脚本若 preload 平板壳，会在 Autoload 注册前编译 TabletShell。
const SHELL_PATH := "res://scene/ui/component/tablet/tablet_shell.tscn"


func _joy(button: JoyButton, pressed: bool = true) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	root.push_input(event, true)


func _run() -> void:
	var near := GravityWellDef.new()
	near.install_default_gate()
	near.connected_wells = [&"mid"]
	var mid := GravityWellDef.new()
	mid.install_default_gate()
	mid.connected_wells = [&"near", &"far"]
	var far := GravityWellDef.new()
	far.install_default_gate()
	far.connected_wells = [&"mid"]
	var reach := StarmapReach.measure({&"near": near, &"mid": mid, &"far": far}, &"near")
	check(reach.distance_to(&"near") == 0 and reach.distance_to(&"mid") == 1 and reach.distance_to(&"far") == 2, "航程按跳数计算")
	check(reach.can_reach(&"far", 1) == false and reach.can_reach(&"far", 2) and reach.can_reach(&"far", StarmapReach.UNLIMITED), "1、2 跳和无限距离")
	check(reach.route_to(&"far") == [&"near", &"mid", &"far"], "最短航路")
	check(not StarmapReach.is_valid_range(0) and not StarmapReach.is_valid_range(-2), "拒绝零和非法负数")
	check(StarmapReach.is_valid_range(6) and StarmapReach.is_valid_range(1000000), "有限距离没有固定档位")
	var s := UniverseState.create_new()
	for file in [
		"01-lunar",
		"02-transit",
		"03-binary",
		"04-voyager",
		"05-signal",
		"06-orbit",
		"07-horizon",
		"08-return",
		"09-pulsar",
		"10-sails"
	]:
		var illustration := load("res://resource/ui/tablet/motion/%s.tres" % file) as TabletArtwork
		check(
			illustration != null and illustration.atlas != null and not illustration.layers.is_empty(), "动效资源 " + file
		)
	var before := Engine.time_scale
	var shell = load(SHELL_PATH).instantiate()
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	await process_frame
	check(shell.active_app_id() == &"home", "首次进入桌面")
	check(
		shell.overlay_layer.layer > (shell.get_canvas_layer_node().layer if shell.get_canvas_layer_node() else 0),
		"平板弹层使用更高的独立 CanvasLayer"
	)
	check(shell.overlay_clip.get_global_rect().is_equal_approx(shell.screen.get_global_rect()), "平板弹层裁切跟随屏幕")
	check(shell.overlay_clip.theme == shell.theme, "平板弹层沿用平板主题")
	check(
		shell.desktop.get_node("Grid").get_child_count() == 7
		and shell.manager.definitions.has(&"codex")
		and shell.manager.definitions.has(&"governance")
		and shell.manager.definitions.has(&"funds")
		and s.tablet.desktop.has(&"organization")
		and s.tablet.desktop.has(&"funds"),
		"默认图标去重且组织、权力与资金有入口"
	)
	check(
		shell.dock.get_child(0).name == "Anchored"
		and shell.dock.get_node_or_null("Anchored/quest") != null
		and not s.tablet.desktop.has(&"quest")
		and not s.pins.has(&"quest"),
		"待办固定在 Dock 顶部"
	)
	shell._menu(&"quest")
	check(not shell.menu.get_node("Pin").visible and not shell.menu.get_node("Move").visible, "待办不能移出 Dock")
	shell._dismiss()
	shell._menu(&"enterprise")
	shell._action(&"Pin")
	check(s.pins.size() == 4 and not s.tablet.desktop.has(&"enterprise"), "固定到 Dock")
	var original := s.pins.duplicate()
	shell._menu(&"finance")
	shell._action(&"Move")
	shell._back()
	check(original == s.pins, "取消整理")
	shell._menu(&"finance")
	shell._action(&"Move")
	shell._swap(&"enterprise")
	check(s.pins.has(&"finance") and s.tablet.desktop.has(&"enterprise"), "跨区交换")
	shell.select_app(&"enterprise")
	var app = shell.get_active_app_node()
	app._register()
	app.company_name.text = "流星航运"
	shell.select_app(&"finance")
	check(not app.can_process() and not app.visible, "后台页面暂停")
	_joy(JOY_BUTTON_LEFT_SHOULDER)
	_joy(JOY_BUTTON_LEFT_SHOULDER, false)
	check(shell.get_active_app_node() == app and app.company_name.text == "流星航运", "肩键恢复草稿")
	_joy(JOY_BUTTON_LEFT_SHOULDER)
	shell._shoulder -= 351
	shell._process(0.01)
	_joy(JOY_BUTTON_LEFT_SHOULDER, false)
	check(shell.dock.is_ancestor_of(root.gui_get_focus_owner()) and shell.active_app_id() == &"enterprise", "长按聚焦 Dock")
	_joy(JOY_BUTTON_B)
	_joy(JOY_BUTTON_Y)
	check(shell.inbox.is_visible_in_tree(), "消息快捷键")
	_joy(JOY_BUTTON_B)
	check(not shell.overlay.visible, "返回关闭抽屉")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	check(is_equal_approx(Engine.time_scale, before), "关闭恢复时间")
	shell = load(SHELL_PATH).instantiate()
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	check(shell.active_app_id() == &"enterprise" and shell.get_active_app_node().company_name.text == "流星航运", "重新打开恢复")
	await process_frame
	var dock_rect: Rect2 = shell.dock.get_global_rect()
	var pinned := shell.dock.get_node("Pinned/starmap") as Button
	var launcher_rect := pinned.get_global_rect()
	var system_rect: Rect2 = shell.dock.get_node("home").get_global_rect()
	var enterprise := shell.dock.get_node("Running/enterprise") as Button
	var temporary_rect := enterprise.get_global_rect()
	for id in [&"profile", &"social", &"contacts", &"starmap", &"finance"]:
		shell.select_app(id)
		await process_frame
		check(shell.dock.get_global_rect() == dock_rect, "页面切换改变 Dock 位置")
		check(
			shell.dock.get_node("Pinned/starmap") == pinned and pinned.get_global_rect() == launcher_rect, "固定图标发生重建或移动"
		)
		check(shell.dock.get_node("home").get_global_rect() == system_rect, "Home 位置漂移")
		check(
			shell.dock.get_node("Running/enterprise") == enterprise and enterprise.get_global_rect() == temporary_rect,
			"最近使用顺序导致图标跳动"
		)
	await create_timer(0.3, true, false, true).timeout
	check(
		shell.manager.host.position.is_zero_approx() and is_equal_approx(shell.manager.host.modulate.a, 1.0),
		"快速切换后过渡未复位"
	)
	check(shell.dock.get_node("Running").get_child_count() <= 3, "临时应用容量")
	shell._toggle("Tasks")
	check(shell.tasks.get_node("Cards").get_child_count() == 6, "多任务完整列表")
	shell._close_all()
	check(s.tablet.running.is_empty() and shell.active_app_id() == &"home", "关闭全部应用")
	s.credits = 60000
	for i in 7:
		var result := s.enterprise.register(s, "player", "航运%d" % i, 4000, s.enterprise.quote(s))
		check(result.ok, "登记测试企业")
		check(s.enterprise.buy_ship(s, "player", result.id, "qiming_hub", s.enterprise.quote(s)).ok, "购船")
		s.enterprise.assets(s, result.id)[0].waiting_repair = true
	shell._refresh()
	shell._refresh()
	check(s.tablet.messages.unread(&"enterprise") == 7, "七条提醒完整且无重复")
	check(shell.widgets.get_node("Company/Detail").text == "7 项经营提醒", "桌面提醒计数")
	shell.select_app(&"enterprise")
	var ship_titles: Array[String] = []
	for company_id in s.equity.investments("player"):
		ship_titles.append(s.enterprise.assets(s, str(company_id))[0].title)
	var listed := 0
	for button in shell.get_active_app_node().find_children("*", "Button", true, false):
		for title in ship_titles:
			if button.text.contains(title):
				listed += 1
				break
	check(listed == 7, "企业列表展示全部经营提醒")
	shell.select_app(&"home")
	shell._read_all()
	check(s.tablet.messages.unread() == 0 and s.tablet.messages.entries[0].pending, "已读独立于待办")
	var row: Dictionary = s.tablet.messages.entries[0]
	s.economy.fleet.ships[row.target.vessel].waiting_repair = false
	shell._refresh()
	check(not row.pending, "异常解除")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	var company_id := str(s.equity.investments("player").keys()[0])
	var ship := s.enterprise.assets(s, company_id)[0]
	s.tablet.pages[&"enterprise"] = {
		"query": "不会匹配", "mode": "enterprise", "selected": "", "draft": "", "capital": 0
	}
	var link := TabletOpenRequest.new(&"enterprise", &"message", company_id, str(ship.id), ship.trip)
	var deep = load(SHELL_PATH).instantiate()
	deep.setup(s, {"initial_app": link.app, "request": link})
	root.add_child(deep)
	await process_frame
	var opened = deep.get_active_app_node()
	check(
		opened.selected == company_id and opened.query.is_empty() and opened.asset == str(ship.id),
		"深链保留目标"
	)
	var closed_deep := [false]
	deep.closed.connect(func() -> void: closed_deep[0] = true)
	deep._back()
	check(
		not closed_deep[0] and deep.active_app_id() == &"enterprise" and deep.get_active_app_node().asset.is_empty(),
		"深链返回先退出航次"
	)
	deep.restore_time()
	deep.queue_free()
	await process_frame
	var trade_request := TabletOpenRequest.new(&"trade", &"message", "compute_chip")
	trade_request.station_id = &"qiming_station"
	var denied = load(SHELL_PATH).instantiate()
	denied.setup(s, {"initial_app": &"trade", "request": trade_request})
	root.add_child(denied)
	await process_frame
	check(denied.home.visible and denied.active_app_id() == &"home", "服务应用不可用时留在桌面")
	denied.restore_time()
	denied.queue_free()
	await process_frame
	for i in 5:
		shell = load(SHELL_PATH).instantiate()
		shell.setup(s, {"initial_app": &"starmap", "can_jump": true})
		root.add_child(shell)
		await process_frame
		check(shell.active_app_id() == &"starmap", "交互直达")
		if i == 0:
			var star_map = shell.get_active_app_node()
			check(star_map.distance_to(s.current_well_id) == 0 and star_map.can_reach(&"red_iron_belt"), "默认引擎可达邻井")
			star_map.set_jump_range(9)
			check(star_map.jump_range == 9, "支持超过五跳")
			star_map.set_jump_range(0)
			check(star_map.jump_range == 9, "非法引擎距离不生效")
			star_map.set_jump_range(StarmapReach.UNLIMITED)
			check(star_map.can_reach(&"shattered_rim") and star_map.jump_range == StarmapReach.UNLIMITED, "无限跃迁距离")
			star_map.set_jump_range(1)
			var closed_direct := [false]
			shell.closed.connect(func() -> void: closed_direct[0] = true)
			shell._back()
			check(closed_direct[0], "星图直达按返回关闭")
		shell.restore_time()
		shell.queue_free()
		await process_frame
	check(is_equal_approx(Engine.time_scale, before), "连续开关不改变时间")
	await _check_large_map()
	await _check_quest_board(s)
	done("tablet")


func _check_quest_board(s: UniverseState) -> void:
	check(s.accept_quest(&"quest_startup_cells"), "接下电池委托")
	var shell = load(SHELL_PATH).instantiate()
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	check(shell.dock.get_node("Anchored/quest/Count").text == "1", "待办图标显示未读")
	shell.select_app(&"quest")
	await process_frame
	var board = shell.get_active_app_node()
	check(board.selected == "quest_startup_cells", "待办打开已接任务")
	check(board.get_node("DetailHost/Sheet/Content/Title").text == "小明的种子轮电池", "待办详情")
	check(board.get_node("DetailHost/Sheet/Content/Giver").text.contains("小明"), "待办写明委托人")
	check(board.get_node("DetailHost/Sheet/Content/ProgressText").text == "0 / 4", "待办进度")
	check(board.get_node("List/Header/Count").text == "1 项未结", "待办计数")
	var cells := board.get_node("List/Scroll/Rows/Quest_quest_startup_cells") as Button
	check(cells != null and cells.get_node("Body/Status").text == "进行中", "待办列出进行中的任务")
	shell.select_app(&"profile")
	var profile = shell.get_active_app_node()
	check(profile.get_node("Log/Title").text == "货舱", "货舱标题")
	check(not profile.get_node("Log/Scroll/Details").text.contains("任务日志"), "个人不再收录任务日志")
	shell._navigate(TabletOpenRequest.new(&"quest", &"message", "quest_startup_cells"))
	await process_frame
	check(
		shell.active_app_id() == &"quest" and shell.get_active_app_node().selected == "quest_startup_cells",
		"消息请求打开对应任务"
	)
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _check_large_map() -> void:
	var preview := load("res://scene/test/starmap_200_test.tscn").instantiate() as Control
	root.add_child(preview)
	await process_frame
	var panel := preview.get_node("Layout/Starmap") as StarmapPanel
	var canvas := panel.get_map_canvas()
	check(panel._well_buttons.size() == 200, "测试星域包含 200 个重力井")
	var layout := preview.get_node("Layout/Tools/LayoutMode") as OptionButton
	var icons := preview.get_node("Layout/Tools/Icons") as CheckButton
	var mixed := panel._positions.duplicate()
	layout.item_selected.emit(0)
	check(panel._positions != mixed and panel._positions[&"well_000"] == mixed[&"well_000"], "手工与混合布局共用固定锚点")
	var manual := panel._positions.duplicate()
	layout.item_selected.emit(2)
	check(panel._positions.size() == 200 and panel._positions != manual, "全自动布局覆盖所有节点")
	layout.item_selected.emit(0)
	check(panel._positions == manual, "自动排布不改写手工坐标")
	layout.item_selected.emit(1)
	check(panel._positions == mixed, "混合布局可重现")
	var planet := canvas.get_node("WellBtn_well_000")
	check(planet.z_index == 0, "星图图标不通过 z_index 跨出画布")
	icons.button_pressed = false
	check(not planet.get_node("Icon").visible and planet.get_node("Star").visible, "关闭图标恢复圆点")
	icons.button_pressed = true
	check(planet.get_node("Icon").visible and not planet.get_node("Star").visible, "星球隐藏原圆点")
	panel._select_well(&"well_000")
	var portrait := panel.get_node("Layout/Side/Portrait") as FieldDiagram
	check(portrait.subject == "well/well_000" and portrait._preview_kind == &"preview" and portrait.still == panel._visuals.detail_texture_for(portrait,&"well_000",&"preview"), "详情使用所选井的系统示意")
	panel._select_well(&"well_001")
	check(portrait.subject == "well/well_001" and portrait._preview_id == &"well_001", "切换目的地刷新系统示意")
	var anchor := panel.well_screen_center(&"well_108")
	panel._zoom_at(anchor, 1.5)
	var zoom := panel.get_node("ZoomPlayer") as AnimationPlayer
	zoom.advance(0.1)
	check(panel._zoom > 1.0 and panel._zoom < 1.5, "缩放有中间帧")
	zoom.advance(0.1)
	check(anchor.is_equal_approx(panel.well_screen_center(&"well_108")), "缩放固定鼠标锚点")
	panel._fit_map()
	var target: StringName
	for id in panel._well_buttons:
		if panel.distance_to(id) == 7:
			target = id
			break
	check(not target.is_empty(), "测试星域有七跳目标")
	if not target.is_empty():
		panel._select_well(target)
		check(panel.route_to(target).is_empty() and panel.route_to(target, true).size() == 8, "六跳引擎只预览七跳航路")
		check(canvas.get_node("Selected").visible and not canvas.get_node("Dash").visible, "超程可选中，光标隐藏")
		panel.set_jump_range(7)
		check(panel.can_reach(target) and canvas.get_node("Dash").visible, "七跳引擎点亮整条航路")
		check(panel.can_depart_to(target), "七跳引擎允许一次启航")
	panel.set_jump_range(StarmapReach.UNLIMITED)
	check(not panel.can_reach(&"well_199"), "无限航程仍不能抵达独立航网")
	preview.queue_free()
	await process_frame
