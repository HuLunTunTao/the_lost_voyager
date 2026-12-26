extends "res://scripts/test/governance_test_kit.gd"

const AppSettings := preload("res://scripts/ui/external/app_settings.gd")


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
		and (current_scene.get_node("Content/ContinueButton") as Button).visible,
		"开始页继续入口识别旧版存档")
	var settings := current_scene.get_node("Content/SettingsButton") as Button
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
	for file_path in [AppSettings.PATH, RpgSaveStore.SLOT, RpgSaveStore.SLOT + ".bak"]:
		if FileAccess.file_exists(file_path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
	done("external_ui")


func _frames(count := 3) -> void:
	for i in count:
		await process_frame


## 旧行若仍在容器里，查找会先命中它并把焦点交给马上被释放的节点。
func _row_has_focus(panel: Node) -> bool:
	var focus := panel.get_viewport().gui_get_focus_owner() as Control
	return focus != null and panel._rows.is_ancestor_of(focus) and not focus.is_queued_for_deletion()
