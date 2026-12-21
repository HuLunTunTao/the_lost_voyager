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
	for suffix in ["", ".bak"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH + suffix))
	for entry in preserved:
		DirAccess.remove_absolute(root.path_join(String(entry)))
	done("save_corrupt_preservation")
