extends "res://scripts/test/governance_test_kit.gd"

const AppSettings := preload("res://scripts/ui/external/app_settings.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")


func _run() -> void:
	# 本检查会写手动槽位并删除 user://settings.cfg 与旧版存档；没有隔离用户目录就直接失败。
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用 run_rpg.py 的隔离用户目录运行本检查")
		done("external_ui")
		return
	RpgSaveSlotCatalog.remove_manual(1)
	RpgSession.set_process(false)
	RpgSession.start_new_session()
	await _frames(6)
	var external := preload("res://scene/ui/external/external_ui.tscn").instantiate()
	root.add_child(external)
	await _frames(2)
	check(external._in_game and external._mode == "home" and paused, "游戏内系统菜单暂停并显示首页")
	external._show_saves()
	await _frames(2)
	check(external._preview.is_visible_in_tree(), "存档页显示缩略图区域")
	check(external._preview.stretch_mode == TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		and is_equal_approx(external._preview.custom_minimum_size.x / external._preview.custom_minimum_size.y, 480.0 / 270.0),
		"存档预览按完整 16:9 缩略图显示，不裁切")
	external._confirm.pressed.emit()
	await _frames(3)
	check(RpgSaveSlotCatalog.exists("manual_01"), "系统菜单写入手动槽位")
	check(external._status.text == "已保存" and external._info.text.contains("保存时间"),
		"保存状态与存档详情同时保留")
	check(_row_has_focus(external), "重建槽位列表后焦点仍在新行上")
	external._show_loads()
	await _frames(2)
	check(_row_has_focus(external), "切到读档页后焦点仍在新行上")
	external._delete_selected()
	check(external._status.text.contains("确认删除"), "删除前显示独立确认反馈")
	external._delete_selected()
	await _frames(2)
	check(not RpgSaveSlotCatalog.exists("manual_01") and external._status.text == "已删除手动存档",
		"删除后反馈不会被槽位重建覆盖")
	external._show_settings()
	await _frames(2)
	check(not external._preview.is_visible_in_tree(), "设置页不显示无用占位图")
	external._volume.value = 0.37
	check(external._volume_label.text.contains("37"), "音量滑杆显示百分比")
	_check_channel_volumes(external)
	_check_automatic_mute()
	_check_clear_arcade_records(external)
	check(external._fullscreen.visible == AppSettings.supports_fullscreen(),
		"全屏开关只在支持的平台显示")
	var cancel := InputEventAction.new()
	cancel.action = &"ui_cancel"
	cancel.pressed = true
	external._unhandled_input(cancel)
	await _frames(2)
	check(not is_instance_valid(external) and not paused, "取消操作关闭菜单并恢复暂停状态")

	current_scene._open_external_ui()
	await _frames(2)
	var reopened := root.get_node_or_null("ExternalUi")
	check(reopened != null and reopened._in_game and paused, "站内顶栏的系统入口同样打开系统菜单")
	if reopened:
		reopened.close_panel()
		await _frames(2)
	check(not paused, "再次关闭后站内恢复运行")

	# 游戏内读档：场景已换、菜单自己解暂停，退出时不能再把旧的暂停状态盖回去。
	# 先人为暂停，模拟以后可能出现的第二个暂停源，旧状态才能真正被检验。
	paused = true
	current_scene._open_external_ui()
	await _frames(2)
	var loader := root.get_node_or_null("ExternalUi")
	check(loader != null and paused, "读档前再次打开系统菜单")
	if loader:
		loader._show_saves()
		await _frames(2)
		loader._confirm.pressed.emit()
		await _frames(2)
		check(RpgSaveSlotCatalog.exists("manual_01"), "读档前先在站内写入手动槽位")
		loader._show_loads()
		await _frames(2)
		loader._select_slot("manual_01")
		loader._confirm.pressed.emit()
		await _frames(2)
		check(loader._armed_slot == "manual_01" and loader._confirm.text == "再次确认读取",
			"读档需要二次确认")
		loader._confirm.pressed.emit()
		await _frames(3)
		check(not is_instance_valid(loader) and not paused and RpgSession.state != null,
			"游戏内读档后菜单关闭且不回到暂停")
	# 断言失败时也不能把人为暂停留给后续步骤。
	paused = false
	# 槽位清掉后，后面的旧版存档断言才不受同秒写入的顺序影响。
	check(RpgSaveSlotCatalog.remove_manual(1).ok and not RpgSaveSlotCatalog.exists("manual_01"),
		"读档夹具槽位已清理")

	check(RpgSaveStore.write(RpgSession.state).ok, "准备开始页旧版存档")
	SceneManager.change_scene("start_page")
	await _frames(6)
	check(current_scene._continue_slot == RpgSaveSlotCatalog.LEGACY_ID
		and (current_scene.get_node("Content/Stage/MenuScroll/MenuList/ContinueButton") as Button).visible,
		"开始页继续入口识别旧版存档")
	var settings := current_scene.get_node("Content/Stage/TopRight") as Button
	settings.pressed.emit()
	await _frames(2)
	var start_settings := root.get_node_or_null("ExternalUi")
	check(start_settings != null and start_settings._mode == "settings", "开始页可直接打开设置")
	if start_settings:
		check(not start_settings._nav_save.visible and not start_settings._nav_home.visible,
			"开始页设置隐藏存档与返回标题操作")
		start_settings._unhandled_input(cancel)
		await _frames(2)
		check(not is_instance_valid(start_settings) and not paused, "开始页设置支持取消关闭")
	for file_path in [AppSettings.PATH, RpgSaveStore.SLOT, RpgSaveStore.SLOT + ".bak",
			ArcadeLeaderboard.PATH, ArcadeLeaderboard.PATH + ".bak", ArcadeLeaderboard.PATH + ".tmp"]:
		if FileAccess.file_exists(file_path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
	done("external_ui")


## 设置页清除街机战绩：首次点击只进入确认态，再次点击才清空并刷新已打开的街机页。
func _check_clear_arcade_records(panel: Node) -> void:
	ArcadeLeaderboard.clear()
	check(panel._clear_arcade.visible and panel._clear_arcade.text == "清除街机战绩",
		"设置页提供清除街机战绩按钮")
	panel._clear_arcade.pressed.emit()
	check(panel._status.text.contains("暂无街机战绩"), "空战绩时清除只给出提示")
	ArcadeLeaderboard.add_record({"elapsed_seconds": 42, "time_left_seconds": 138, "won": true,
		"reason": "五波全清！", "waves_cleared": 5, "total_waves": 5, "kills": 31,
		"attack_bonus": 40, "score": 9000}, 1800000000)
	ArcadeLeaderboard.add_record({"elapsed_seconds": 17, "time_left_seconds": 0, "won": false,
		"reason": "飞船坠毁", "waves_cleared": 0, "total_waves": 5, "kills": 2,
		"attack_bonus": 0, "score": 200}, 1800000100)
	check(ArcadeLeaderboard.count() == 2, "清除检查准备两条街机战绩")
	panel._clear_arcade.pressed.emit()
	check(ArcadeLeaderboard.count() == 2 and panel._armed_slot == "clear_arcade"
		and panel._clear_arcade.text == "再次点击确认清除" and panel._status.text.contains("确认"),
		"清除街机战绩需要二次确认")
	panel._clear_arcade.pressed.emit()
	check(ArcadeLeaderboard.count() == 0 and not FileAccess.file_exists(ArcadeLeaderboard.PATH)
		and panel._clear_arcade.text == "清除街机战绩" and panel._status.text == "已清除 2 条街机战绩。"
		and panel._armed_slot.is_empty(), "确认后清除全部街机战绩并反馈")
	panel._clear_arcade.pressed.emit()
	check(ArcadeLeaderboard.count() == 0 and panel._status.text.contains("暂无街机战绩"),
		"清除后再次点击不重复确认")


func _frames(count := 3) -> void:
	for i in count:
		await process_frame


## 旧行若仍在容器里，查找会先命中它并把焦点交给马上被释放的节点。
func _row_has_focus(panel: Node) -> bool:
	var focus := panel.get_viewport().gui_get_focus_owner() as Control
	return focus != null and panel._rows.is_ancestor_of(focus) and not focus.is_queued_for_deletion()


## 设置页按 AppSettings.CHANNELS 动态插入 Music / SFX / UI 滑杆；改一路不得改写另外两路或总音量。
func _check_channel_volumes(panel: Node) -> void:
	var sliders := {}
	for bus in AppSettings.CHANNELS:
		sliders[bus] = _channel_slider(panel, String(AppSettings.CHANNELS[bus]))
		check(sliders[bus] != null, "设置页提供 %s 音量滑杆" % AppSettings.CHANNELS[bus])
	if sliders.values().has(null):
		return
	var master_before := AppSettings.load_volume()
	var levels := {&"Music": 0.21, &"SFX": 0.54, &"UI": 0.83}
	for bus in AppSettings.CHANNELS:
		(sliders[bus] as HSlider).value = float(levels[bus])
	var config := ConfigFile.new()
	check(config.load(AppSettings.PATH) == OK, "分路音量写入本机设置")
	for bus in AppSettings.CHANNELS:
		var index := AudioServer.get_bus_index(bus)
		var level: float = levels[bus]
		var slider := sliders[bus] as HSlider
		var label := slider.get_parent().get_child(0) as Label
		check(is_equal_approx(AudioServer.get_bus_volume_linear(index), level),
			"%s 滑杆立即应用到对应总线" % AppSettings.CHANNELS[bus])
		check(not AudioServer.is_bus_mute(index), "%s 非零音量保持出声" % AppSettings.CHANNELS[bus])
		check(label != null and label.text.contains(str(roundi(level * 100.0))),
			"%s 滑杆显示百分比" % AppSettings.CHANNELS[bus])
		check(is_equal_approx(float(config.get_value("audio", String(bus).to_lower(), -1.0)), level),
			"%s 音量单独持久化" % AppSettings.CHANNELS[bus])
	check(is_equal_approx(AppSettings.load_volume(), master_before)
		and is_equal_approx(float(config.get_value("audio", "master", -1.0)), master_before),
		"分路音量不改写总音量")
	(sliders[&"Music"] as HSlider).value = 0.0
	check(AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Music"))
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"Music")), 0.0),
		"背景音乐拉到 0 时自动静音该总线")
	check(not AudioServer.is_bus_mute(AudioServer.get_bus_index(&"SFX"))
		and not AudioServer.is_bus_mute(AudioServer.get_bus_index(&"UI"))
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"SFX")), 0.54)
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"UI")), 0.83),
		"一路静音不影响其余分路")
	config = ConfigFile.new()
	check(config.load(AppSettings.PATH) == OK
		and is_equal_approx(float(config.get_value("audio", "music", -1.0)), 0.0)
		and is_equal_approx(float(config.get_value("audio", "sfx", -1.0)), 0.54)
		and is_equal_approx(float(config.get_value("audio", "ui", -1.0)), 0.83)
		and is_equal_approx(float(config.get_value("audio", "master", -1.0)), master_before),
		"分路持久化互不影响")
	(sliders[&"SFX"] as HSlider).value = 0.12
	check(is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"Music")), 0.0)
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"UI")), 0.83)
		and is_equal_approx(AppSettings.load_volume(), master_before),
		"改游戏音效不带动音乐、界面或总音量")
	AppSettings.apply_audio()
	check(is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"Music")), 0.0)
		and AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Music"))
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"SFX")), 0.12)
		and is_equal_approx(AudioServer.get_bus_volume_linear(AudioServer.get_bus_index(&"UI")), 0.83),
		"重新应用设置后三路音量仍各自保留")
	for bus in AppSettings.CHANNELS:
		(sliders[bus] as HSlider).value = 1.0


func _channel_slider(panel: Node, title: String) -> HSlider:
	for child in panel._controls.get_children():
		if child is HBoxContainer and child.get_child_count() >= 2:
			var label := child.get_child(0) as Label
			if label != null and label.text.begins_with(title):
				return child.get_child(1) as HSlider
	return null


## 自动化启动只静音 Master，分路音量与真实音频驱动保持可测。
func _check_automatic_mute() -> void:
	var expected := OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1" \
		or not OS.get_environment("SHOWCASE_RUN").is_empty() \
		or _cmdline_requests_mute()
	check(AudioManager.automatic == expected, "自动静音条件与 AudioManager 一致")
	if expected:
		check(AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Master")),
			"自动静音只关闭 Master 输出")
		check(AudioServer.get_bus_index(&"Music") >= 0
			and AudioServer.get_bus_index(&"SFX") >= 0
			and AudioServer.get_bus_index(&"UI") >= 0,
			"自动静音后分路总线仍可单独调节")


func _cmdline_requests_mute() -> bool:
	for arg in OS.get_cmdline_args():
		if arg.ends_with("_benchmark.gd") or arg.ends_with("_bench.gd"):
			return true
	return false
