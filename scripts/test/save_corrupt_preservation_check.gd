extends "res://scripts/test/governance_test_kit.gd"

const PATH := "user://corrupt_preservation.sav"


func _run() -> void:
	var s := UniverseState.create_new()
	check(RpgSaveStore.write(s, PATH).ok, "建立第一版有效主档")
	s.clock.seconds += 1.0
	s.clock.cycle = floori(s.clock.seconds / GameClock.PERIOD)
	s.ledger.cycle = s.clock.cycle
	check(RpgSaveStore.write(s, PATH).ok, "第二次保存建立上一个有效备份")
	var backup_before := FileAccess.get_file_as_bytes(PATH + ".bak")
	var corrupted := PackedByteArray([0x01, 0x02, 0x03, 0x04])
	var file := FileAccess.open(PATH, FileAccess.WRITE)
	file.store_buffer(corrupted)
	file.close()
	var recovered := RpgSaveStore.read(PATH)
	check(recovered.ok and recovered.get("recovered", false), "损坏主档先回落上一个有效备份")
	s.clock.seconds += 1.0
	s.clock.cycle = floori(s.clock.seconds / GameClock.PERIOD)
	s.ledger.cycle = s.clock.cycle
	var root := ProjectSettings.globalize_path("user://")
	var name_prefix := PATH.get_file() + ".corrupt-"
	var written := RpgSaveStore.write(s, PATH)
	var preserved: Array = []
	for entry in DirAccess.get_files_at(root):
		if entry.begins_with(name_prefix):
			preserved.append(entry)
	check(written.ok and String(written.get("preserved_corrupt", "")).get_file().begins_with(name_prefix),
		"修复写入明确返回被保留的损坏主档路径")
	check(preserved.size()==1 and FileAccess.get_file_as_bytes(root.path_join(String(preserved[0])))==corrupted,
		"损坏字节未被删除或改写")
	check(RpgSaveStore.read(PATH).ok and not RpgSaveStore.read(PATH).get("recovered", false)
		and FileAccess.get_file_as_bytes(PATH + ".bak")==backup_before,
		"新主档有效且旧备份保持不变")
	# N06：多重错误按原调用顺序先报哪条、合法边界、失败后原主档/备份/会话不变。
	var probe := UniverseState.create_new()
	var any_market: StationMarketState = probe.markets.values()[0]
	var any_key: StringName = any_market.entries.keys()[0]
	any_market.entries[any_key]["stock"] = -1
	probe.quests[&"quest_startup_cells"].target = 0
	probe.equity.owners["holding"]["tycoon"] = 10001.0
	check(RpgSaveValidation.check(probe) == "市场库存或报价", "多重错误按原顺序先报市场库存")
	any_market.entries[any_key]["stock"] = 10000000
	check(RpgSaveValidation.check(probe) == "任务与奖励状态", "市场合法边界通过后先报任务错误")
	probe.quests[&"quest_startup_cells"].target = 1
	check(RpgSaveValidation.check(probe) == "股权比例", "任务合法后先报股权比例错误")
	probe.equity.owners["holding"]["tycoon"] = 9999.0
	check(RpgSaveValidation.check(probe) == "股份总数", "股权合法范围但总数不足报股份总数")
	probe.equity.owners["holding"]["tycoon"] = 10000.0
	check(RpgSaveValidation.check(probe) == "", "合法边界（stock=10000000/target=1/TOTAL）通过")
	any_market.entries[any_key]["stock"] = 0
	any_market.entries[any_key]["target_stock"] = 1
	probe.economy.raw_reserves["red_iron_station"][&"red_iron_ore"] = 10000000
	check(RpgSaveValidation.check(probe) == "", "库存 0 / 目标 1 / 储量上界通过")
	probe.economy.raw_reserves["red_iron_station"][&"red_iron_ore"] = 10000001
	check(RpgSaveValidation.check(probe) == "原料储量", "原料储量超过上界报错")
	var main_before := FileAccess.get_file_as_bytes(PATH)
	var backup_now := FileAccess.get_file_as_bytes(PATH + ".bak")
	var session_before := RpgSession.state
	var failed := RpgSaveStore.write(probe, PATH)
	check(not failed.ok and String(failed.reason).contains("存档一致性校验失败"), "校验失败拒绝写入")
	check(FileAccess.get_file_as_bytes(PATH) == main_before and FileAccess.get_file_as_bytes(PATH + ".bak") == backup_now
		and is_same(RpgSession.state, session_before), "校验失败后原主档、备份与会话不变")
	for suffix in ["", ".bak"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH + suffix))
	for entry in preserved:
		DirAccess.remove_absolute(root.path_join(String(entry)))
	done("save_corrupt_preservation")
