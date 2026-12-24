extends "res://scripts/test/counted_check_tree.gd"


func _run() -> void:
	# 本检查会清空 user:// 下的全部槽位和旧版存档；没有隔离用户目录就直接失败，不碰日常存档。
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用 run_rpg.py 的隔离用户目录运行本检查")
		done("save_slot_catalog")
		return
	_clear_slots()
	var state := UniverseState.create_new()
	check(RpgSaveSlotCatalog.save_manual(state, 1).ok, "写入第一个手动槽位")
	var first_meta := RpgSaveSlotCatalog.metadata("manual_01")
	check(first_meta.get("credits") is int and first_meta.get("cycle") is int,
		"列表信息把 JSON 里的整数还原成整数")
	state.clock.seconds += 1.0
	check(RpgSaveSlotCatalog.save_auto(state, "测试自动档 1").ok, "写入第一个自动槽位")
	check(RpgSaveSlotCatalog.save_manual(state, 2).ok, "写入第二个手动槽位")
	check(RpgSaveSlotCatalog.newest() == "manual_02", "最新档比较不偏向自动槽位")
	check(RpgSaveSlotCatalog.save_auto(state, "测试自动档 2").ok, "写入第二个自动槽位")
	check(RpgSaveSlotCatalog.newest() == "auto_02", "较新的自动槽位成为最新档")
	check(RpgSaveSlotCatalog.save_auto(state, "测试自动档 3").ok, "写满三个自动槽位")
	var rotated := RpgSaveSlotCatalog.save_auto(state, "测试轮换")
	check(rotated.ok and rotated.get("slot_id") == "auto_01", "第四次自动保存轮换最旧槽位")
	check(RpgSaveSlotCatalog.newest_auto() == "auto_01", "自动槽位按序号识别最新档")

	var manual_path := RpgSaveSlotCatalog.path("manual_02")
	var renamed := DirAccess.rename_absolute(ProjectSettings.globalize_path(manual_path),
		ProjectSettings.globalize_path(manual_path + ".bak"))
	check(renamed == OK, "构造只剩有效备份的手动槽位")
	var backup_entry := _entry("manual_02")
	check(backup_entry.get("exists", false) and backup_entry.get("backup_exists", false),
		"主档缺失时目录仍显示备份可恢复")
	var recovered := RpgSaveSlotCatalog.read_slot("manual_02")
	check(recovered.ok and recovered.get("recovered", false), "槽位读取接口恢复有效备份")

	check(RpgSaveStore.write(state).ok, "写入旧版单文件存档")
	var legacy_text := String(RpgSaveSlotCatalog.metadata(RpgSaveSlotCatalog.LEGACY_ID).get("saved_at_text", ""))
	check(legacy_text.contains(" ") and not legacy_text.contains("T"),
		"旧版存档时间与槽位同样按本机时区显示")
	for entry in RpgSaveSlotCatalog.list():
		if entry.kind != "legacy":
			_set_saved_at(String(entry.slot_id), 1.0)
	check(RpgSaveSlotCatalog.newest() == RpgSaveSlotCatalog.LEGACY_ID,
		"旧版存档按文件时间参与最新档比较")
	_set_saved_at("manual_02", Time.get_unix_time_from_system() + 10.0)
	check(RpgSaveSlotCatalog.newest() == "manual_02", "仅备份的新槽位仍参与最新档比较")
	check(RpgSaveSlotCatalog.read_slot(RpgSaveSlotCatalog.LEGACY_ID).ok, "旧版存档通过统一槽位接口读取")
	var legacy_stamp := int(RpgSaveSlotCatalog.metadata(RpgSaveSlotCatalog.LEGACY_ID).get("saved_at", 0))
	_set_saved_at("manual_02", float(legacy_stamp) + 0.5)
	check(RpgSaveSlotCatalog.newest() == RpgSaveSlotCatalog.LEGACY_ID,
		"同一秒内更早写完的槽位不会压过旧版存档")
	_set_saved_at("manual_02", float(legacy_stamp) + 1.5)
	check(RpgSaveSlotCatalog.newest() == "manual_02", "跨过这一秒后槽位成为最新档")
	var stale := FileAccess.open(RpgSaveSlotCatalog.path("manual_01", ".png"), FileAccess.WRITE)
	if stale:
		stale.store_8(0)
		stale.close()
	check(RpgSaveSlotCatalog.save_manual(state, 1).ok and not FileAccess.file_exists(RpgSaveSlotCatalog.path("manual_01", ".png")),
		"覆盖槽位后旧预览图不再代表新内容")
	_clear_slots()
	check(not RpgSaveSlotCatalog.exists("manual_02") and not RpgSaveSlotCatalog.exists(RpgSaveSlotCatalog.LEGACY_ID),
		"测试槽位与旧版夹具清理完成")
	done("save_slot_catalog")


func _entry(slot_id: String) -> Dictionary:
	for entry in RpgSaveSlotCatalog.list():
		if entry.slot_id == slot_id:
			return entry
	return {}


func _set_saved_at(slot_id: String, stamp: float) -> void:
	var meta := RpgSaveSlotCatalog.metadata(slot_id)
	if meta.is_empty(): return
	meta["saved_at"] = stamp
	var file := FileAccess.open(RpgSaveSlotCatalog.path(slot_id, ".json"), FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify(meta))
		file.close()


func _clear_slots() -> void:
	for kind in ["auto", "manual"]:
		var count := RpgSaveSlotCatalog.AUTO_COUNT if kind == "auto" else RpgSaveSlotCatalog.MANUAL_COUNT
		for index in range(1, count + 1):
			var slot_id := RpgSaveSlotCatalog.id(kind, index)
			for suffix in [".sav", ".sav.bak", ".json", ".png"]:
				var file_path := RpgSaveSlotCatalog.path(slot_id, suffix)
				if FileAccess.file_exists(file_path):
					DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
	for file_path in [RpgSaveStore.SLOT, RpgSaveStore.SLOT + ".bak"]:
		if FileAccess.file_exists(file_path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
