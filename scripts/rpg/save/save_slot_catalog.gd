class_name RpgSaveSlotCatalog
extends RefCounted

const ROOT := "user://voyager_rpg_saves"
const AUTO_COUNT := 3
const MANUAL_COUNT := 15
const LEGACY_ID := "legacy"

static func id(kind: String, index: int) -> String:
	if kind == "auto" and index >= 1 and index <= AUTO_COUNT:
		return "auto_%02d" % index
	if kind == "manual" and index >= 1 and index <= MANUAL_COUNT:
		return "manual_%02d" % index
	return ""

static func path(slot_id: String, suffix := ".sav") -> String:
	if slot_id == LEGACY_ID:
		if suffix == ".sav": return RpgSaveStore.SLOT
		if suffix == ".png": return ROOT.path_join("legacy.png")
		return ""
	if not _valid_id(slot_id):
		return ""
	return ROOT.path_join(slot_id + suffix)


static func exists(slot_id: String) -> bool:
	var save_path := path(slot_id)
	return not save_path.is_empty() and RpgSaveStore.available(save_path)

static func _valid_id(slot_id: String) -> bool:
	for i in range(1, AUTO_COUNT + 1):
		if slot_id == id("auto", i): return true
	for i in range(1, MANUAL_COUNT + 1):
		if slot_id == id("manual", i): return true
	return false

static func _metadata_path(slot_id: String) -> String:
	return path(slot_id, ".json")

static func metadata(slot_id: String) -> Dictionary:
	if slot_id == LEGACY_ID:
		if not exists(slot_id): return {}
		var stamp := _modified_time(RpgSaveStore.SLOT)
		return {"slot_id":LEGACY_ID,"kind":"legacy","name":"旧版存档","sequence":0,
			"saved_at":stamp,"saved_at_text":_local_text(stamp)}
	var file_path := _metadata_path(slot_id)
	if file_path.is_empty() or not FileAccess.file_exists(file_path):
		return {}
	var file := FileAccess.open(file_path, FileAccess.READ)
	if not file: return {}
	var value: Variant = JSON.parse_string(file.get_as_text())
	if not value is Dictionary or value.get("slot_id") != slot_id: return {}
	return _restored_integers(value)


## JSON 把整数一律读成 float，界面直接打印会出现 12.0 和 15000.0 Cr，读回时还原成整数。
static func _restored_integers(meta: Dictionary) -> Dictionary:
	var out := {}
	for key in meta:
		var value: Variant = meta[key]
		out[key] = int(value) if value is float and value == floorf(value) and absf(value) < 9.0e15 else value
	return out


## 槽位信息按本机时区写时间；旧版存档只有文件时间，这里换算成同一格式，避免列表里两种写法。
static func _local_text(stamp: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	return Time.get_datetime_string_from_datetime_dict(Time.get_datetime_dict_from_unix_time(stamp + bias * 60), true)


static func _modified_time(save_path: String) -> int:
	var stamp := 0
	if FileAccess.file_exists(save_path):
		stamp = maxi(stamp, int(FileAccess.get_modified_time(save_path)))
	if FileAccess.file_exists(save_path + ".bak"):
		stamp = maxi(stamp, int(FileAccess.get_modified_time(save_path + ".bak")))
	return stamp

static func list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for kind in ["auto", "manual"]:
		var count: int = AUTO_COUNT if kind == "auto" else MANUAL_COUNT
		for i in range(1, count + 1):
			var slot_id := id(kind, i)
			var save_path := path(slot_id)
			var meta := metadata(slot_id)
			out.append({"slot_id":slot_id,"kind":kind,"index":i,
				"exists":exists(slot_id),"metadata":meta,
				"thumbnail":path(slot_id,".png"),"backup_exists":FileAccess.file_exists(save_path + ".bak")})
	if exists(LEGACY_ID):
		out.append({"slot_id":LEGACY_ID,"kind":"legacy","index":0,"exists":true,
			"metadata":metadata(LEGACY_ID),"thumbnail":path(LEGACY_ID,".png"),
			"backup_exists":FileAccess.file_exists(RpgSaveStore.SLOT + ".bak")})
	return out

static func _write_metadata(slot_id: String, meta: Dictionary) -> bool:
	var tmp := _metadata_path(slot_id) + ".temp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if not file: return false
	file.store_string(JSON.stringify(meta, "\t"))
	file.flush()
	file.close()
	var final := _metadata_path(slot_id)
	var tmp_path := ProjectSettings.globalize_path(tmp)
	var final_path := ProjectSettings.globalize_path(final)
	# POSIX 的 rename 直接原子覆盖；目标已存在时会失败的平台退回先删后改名。
	if DirAccess.rename_absolute(tmp_path, final_path) == OK:
		return true
	if not FileAccess.file_exists(final):
		return false
	DirAccess.remove_absolute(final_path)
	return DirAccess.rename_absolute(tmp_path, final_path) == OK

static func describe(state: UniverseState, slot_id: String, kind: String, reason: String) -> Dictionary:
	var well := state.current_well()
	var station := state.get_station(state.docked_station_id) if not state.docked_station_id.is_empty() else null
	var ship_info := state.active_ship_info()
	var slot_name := "自动存档 %d" % int(slot_id.substr(5)) if kind == "auto" else "手动存档 %d" % int(slot_id.substr(7))
	var sequence := 1
	for i in range(1, AUTO_COUNT + 1): sequence = maxi(sequence, int(metadata(id("auto", i)).get("sequence", 0)) + 1)
	for i in range(1, MANUAL_COUNT + 1): sequence = maxi(sequence, int(metadata(id("manual", i)).get("sequence", 0)) + 1)
	return {"slot_id":slot_id,"kind":kind,"name":slot_name,"reason":reason,"sequence":sequence,
		"saved_at":Time.get_unix_time_from_system(),"saved_at_text":Time.get_datetime_string_from_system(false, true),
		"cycle":state.clock.cycle,"play_time_seconds":state.clock.seconds,
		"well_id":state.current_well_id,"well_name":well.display_name if well else String(state.current_well_id),
		"station_id":state.docked_station_id,"station_name":station.display_name if station else "",
		"scene_kind":"station" if station else "flight",
		"ship_id":state.active_ship_id,
		"ship_name":String(ship_info.get("name", String(state.active_ship_id))),
		"credits":state.credits,"ship_count":state.owned_ships.size(),"weapon_count":state.owned_weapons.size(),
		"unread_count":state.tablet.messages.unread(),
		"format_version":RpgSaveStore.VERSION}

static func _save_one(state: UniverseState, slot_id: String, kind: String, reason: String) -> Dictionary:
	var save_path := path(slot_id)
	if save_path.is_empty(): return {"ok":false,"reason":"存档位置无效"}
	var directory := DirAccess.open(ROOT)
	if directory == null:
		var directory_error := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT))
		if directory_error != OK:
			return {"ok":false,"reason":"无法创建存档目录"}
	var meta := describe(state, slot_id, kind, reason)
	var result := RpgSaveStore.write(state, save_path, meta)
	if not result.ok: return result
	result["slot_id"] = slot_id
	# 槽位内容已经换掉，旧预览图不能再代表它；新图由调用方在保存后截取。
	var preview := path(slot_id, ".png")
	if FileAccess.file_exists(preview):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(preview))
	# 存档本体已经落盘，列表信息写失败只能算警告：报失败会让玩家以为槽位没被覆盖。
	if not _write_metadata(slot_id, meta):
		result["reason"] = String(result.get("reason", "已保存")) + "；列表信息写入失败"
	return result

static func save_manual(state: UniverseState, index: int, reason := "手动保存") -> Dictionary:
	var slot_id := id("manual", index)
	if slot_id.is_empty(): return {"ok":false,"reason":"手动存档位置无效"}
	return _save_one(state, slot_id, "manual", reason)

static func save_auto(state: UniverseState, reason: String) -> Dictionary:
	var entries := []
	for i in range(1, AUTO_COUNT + 1):
		var slot_id := id("auto", i)
		var meta := metadata(slot_id)
		entries.append({"id":slot_id,"sequence":int(meta.get("sequence",0)),"exists":exists(slot_id)})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.exists != b.exists: return not a.exists
		return a.sequence < b.sequence)
	var target: String = entries[0].id
	return _save_one(state, target, "auto", reason)

static func newest_auto() -> String:
	return _newest_kind("auto")


static func newest_manual() -> String:
	return _newest_kind("manual")


static func _newest_kind(kind: String) -> String:
	var best := ""
	var newest := -1
	var count := AUTO_COUNT if kind == "auto" else MANUAL_COUNT
	for i in range(1, count + 1):
		var slot_id := id(kind, i)
		if not exists(slot_id): continue
		var meta := metadata(slot_id)
		var stamp := int(meta.get("sequence", meta.get("saved_at", 0)))
		if stamp > newest:
			newest = stamp
			best = slot_id
	return best


## 自动与手动档共用递增序号；legacy 只能按文件时间参与比较。
static func newest() -> String:
	var best := ""
	var newest_time := -1.0
	var newest_sequence := -1
	for entry in list():
		if not entry.exists: continue
		var slot_id := String(entry.slot_id)
		var meta: Dictionary = entry.metadata
		var stamp := float(meta.get("saved_at", 0.0))
		var from_file := slot_id == LEGACY_ID or stamp <= 0.0
		if from_file:
			stamp = float(_modified_time(path(slot_id))) + 0.999
		# 槽位时间取自写盘开始，带小数；文件时间只有整秒，写盘完成时刻落在这一秒的某一刻，
		# 所以按秒末比较，避免同一秒里更晚写完的档案被更早开始的槽位压过。
		var sequence := int(meta.get("sequence", 0))
		if stamp > newest_time or (is_equal_approx(stamp, newest_time) and sequence > newest_sequence):
			newest_time = stamp
			newest_sequence = sequence
			best = slot_id
	return best


static func read_slot(slot_id: String) -> Dictionary:
	var save_path := path(slot_id)
	return {"ok":false,"reason":"存档位置无效"} if save_path.is_empty() else RpgSaveStore.read(save_path)

static func remove_manual(index: int) -> Dictionary:
	var slot_id := id("manual", index)
	if slot_id.is_empty(): return {"ok":false,"reason":"手动存档位置无效"}
	for suffix in [".sav", ".sav.bak", ".json", ".png"]:
		var file_path := path(slot_id, suffix)
		if FileAccess.file_exists(file_path):
			var err := DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
			if err != OK: return {"ok":false,"reason":"无法删除该手动存档"}
	return {"ok":true,"reason":"已删除手动存档"}
