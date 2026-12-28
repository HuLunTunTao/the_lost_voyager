extends RefCounted

## 街机模式历史战绩与留言。数据只保存在本机 user://arcade_leaderboard.json，
## 读取时容忍缺字段与坏备份；排序固定为得分高者在前，同分用时短者在前。

const PATH := "user://arcade_leaderboard.json"
const VERSION := 1
const MAX_RECORDS := 100
const MAX_COMMENT_LENGTH := 40
const MAX_REASON_LENGTH := 24
const MAX_FILE_BYTES := 512 * 1024
const SCORE_PER_WAVE := 1000
const SCORE_PER_KILL := 100
const SCORE_VICTORY := 3000
const SCORE_PER_SECOND_LEFT := 10


## 一局得分：每守住一波 1000，每击毁一艘 100；通关另加 3000 与剩余每秒 10。
static func compute_score(waves_cleared: int, kills: int, won: bool, time_left_seconds: float) -> int:
	var score := maxi(0, waves_cleared) * SCORE_PER_WAVE + maxi(0, kills) * SCORE_PER_KILL
	if won:
		var seconds_left := maxi(0, int(ceil(maxf(0.0, time_left_seconds))))
		score += SCORE_VICTORY + seconds_left * SCORE_PER_SECOND_LEFT
	return score


static func sanitize_comment(text: String) -> String:
	return _sanitize_text(text, MAX_COMMENT_LENGTH)


static func format_datetime(stamp: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var parts := Time.get_datetime_dict_from_unix_time(stamp + bias * 60)
	return "%04d-%02d-%02d %02d:%02d" % [parts.year, parts.month, parts.day, parts.hour, parts.minute]


static func format_clock(seconds: int) -> String:
	var value := maxi(0, seconds)
	return "%02d:%02d" % [value / 60, value % 60]


## 写入一局已结束的挑战；rank 从 1 开始，0 表示没有进入前 MAX_RECORDS 名。
static func add_record(run: Dictionary, played_at: int = 0) -> Dictionary:
	var data := _load()
	var records: Array = data["records"]
	# 显式参数优先；其次用调用方放进 run 的游戏时间；都没有才取当前时间。
	var stamp := played_at
	if stamp <= 0:
		stamp = maxi(0, _to_int(run.get("played_at"), 0))
	if stamp <= 0:
		stamp = int(Time.get_unix_time_from_system())
	var record := {
		"id": int(data["next_id"]),
		"played_at": stamp,
		"elapsed_seconds": maxi(0, _to_int(run.get("elapsed_seconds"), 0)),
		"time_left_seconds": maxi(0, _to_int(run.get("time_left_seconds"), 0)),
		"won": run.get("won", false) is bool and bool(run.get("won", false)),
		"reason": _sanitize_text(_text(run.get("reason", "")), MAX_REASON_LENGTH),
		"waves_cleared": maxi(0, _to_int(run.get("waves_cleared"), 0)),
		"total_waves": maxi(0, _to_int(run.get("total_waves"), 0)),
		"kills": maxi(0, _to_int(run.get("kills"), 0)),
		"attack_bonus": maxi(0, _to_int(run.get("attack_bonus"), 0)),
		"score": maxi(0, _to_int(run.get("score"), 0)),
		"comment": sanitize_comment(_text(run.get("comment", ""))),
	}
	data["next_id"] = int(record["id"]) + 1
	records.append(record)
	_sort_records(records)
	if records.size() > MAX_RECORDS:
		records.resize(MAX_RECORDS)
	data["records"] = records
	var rank := _rank_of(records, int(record["id"]))
	# 未入榜时仍保留一局供主页展示，不改变榜单容量和排名。
	data["unranked_last"] = record if rank == 0 else {}
	var saved := _save(data)
	return {"ok": saved and rank > 0, "saved": saved, "id": int(record["id"]), "rank": rank, "record": record.duplicate(true)}


## 更新指定战绩的留言；留言只保留单行并截断到 MAX_COMMENT_LENGTH。
static func set_comment(id: int, comment: String) -> Dictionary:
	var data := _load()
	var records: Array = data["records"]
	var cleaned := sanitize_comment(comment)
	for record in records:
		if int(record["id"]) != id:
			continue
		if String(record.get("comment", "")) == cleaned:
			return {"ok": true, "comment": cleaned, "record": record.duplicate(true)}
		record["comment"] = cleaned
		var saved := _save(data)
		return {"ok": saved, "comment": cleaned, "record": record.duplicate(true)}
	return {"ok": false, "comment": "", "record": {}}


static func list_records() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for record in _load()["records"]:
		out.append((record as Dictionary).duplicate(true))
	return out


## 同一秒内也可用递增的对局编号区分先后，兼容仅保存排行榜的旧文件。
static func latest_record() -> Dictionary:
	var data := _load()
	var latest: Dictionary = data.get("unranked_last", {})
	for record: Dictionary in data["records"]:
		if int(record["id"]) > int(latest.get("id", 0)):
			latest = record
	return latest


static func count() -> int:
	return (_load()["records"] as Array).size()


static func summarize(records: Array) -> Dictionary:
	var best := 0
	var wins := 0
	var fastest := 0
	for record in records:
		if not record is Dictionary:
			continue
		best = maxi(best, _to_int(record.get("score"), 0))
		if record.get("won", false) is bool and bool(record.get("won", false)):
			wins += 1
			var elapsed := maxi(0, _to_int(record.get("elapsed_seconds"), 0))
			if fastest <= 0 or elapsed < fastest:
				fastest = elapsed
	return {"count": records.size(), "best_score": best, "wins": wins, "fastest_win_seconds": fastest}


static func clear() -> Dictionary:
	var removed := count()
	var ok := true
	for path in [PATH, PATH + ".bak", PATH + ".tmp"]:
		if not FileAccess.file_exists(path):
			continue
		if DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) != OK:
			ok = false
	return {"ok": ok, "removed": removed}


static func _sanitize_text(text: String, max_length: int) -> String:
	var cleaned := ""
	for character in text:
		cleaned += " " if character in ["\n", "\r", "\t"] else character
	cleaned = cleaned.strip_edges()
	if cleaned.length() > max_length:
		cleaned = cleaned.substr(0, max_length).strip_edges()
	return cleaned


static func _to_int(value: Variant, fallback: int = 0) -> int:
	if value is int:
		return value
	if value is float and is_finite(value):
		return int(clampf(value, -9.0e15, 9.0e15))
	return fallback


static func _text(value: Variant) -> String:
	return value if value is String else ""


static func _normalize_record(entry: Variant) -> Dictionary:
	if not entry is Dictionary:
		return {}
	var id := _to_int(entry.get("id"), 0)
	if id <= 0:
		return {}
	var won: Variant = entry.get("won", false)
	return {
		"id": id,
		"played_at": maxi(0, _to_int(entry.get("played_at"), 0)),
		"elapsed_seconds": maxi(0, _to_int(entry.get("elapsed_seconds"), 0)),
		"time_left_seconds": maxi(0, _to_int(entry.get("time_left_seconds"), 0)),
		"won": won is bool and bool(won),
		"reason": _sanitize_text(_text(entry.get("reason", "")), MAX_REASON_LENGTH),
		"waves_cleared": maxi(0, _to_int(entry.get("waves_cleared"), 0)),
		"total_waves": maxi(0, _to_int(entry.get("total_waves"), 0)),
		"kills": maxi(0, _to_int(entry.get("kills"), 0)),
		"attack_bonus": maxi(0, _to_int(entry.get("attack_bonus"), 0)),
		"score": maxi(0, _to_int(entry.get("score"), 0)),
		"comment": sanitize_comment(_text(entry.get("comment", ""))),
	}


static func _sort_records(records: Array) -> void:
	records.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["score"]) != int(b["score"]):
			return int(a["score"]) > int(b["score"])
		if int(a["elapsed_seconds"]) != int(b["elapsed_seconds"]):
			return int(a["elapsed_seconds"]) < int(b["elapsed_seconds"])
		if int(a["played_at"]) != int(b["played_at"]):
			return int(a["played_at"]) < int(b["played_at"])
		return int(a["id"]) < int(b["id"]))


static func _rank_of(records: Array, id: int) -> int:
	for i in records.size():
		if int((records[i] as Dictionary)["id"]) == id:
			return i + 1
	return 0


static func _load() -> Dictionary:
	for path in [PATH, PATH + ".bak"]:
		var data := _read_file(path)
		if not data.is_empty():
			return data
	return {"next_id": 1, "records": []}


static func _read_file(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	if file.get_length() > MAX_FILE_BYTES:
		file.close()
		return {}
	var text := file.get_as_text()
	file.close()
	# 用 JSON 实例解析，避免损坏文件把引擎错误日志刷到控制台。
	var json := JSON.new()
	if json.parse(text) != OK:
		return {}
	var parsed: Variant = json.data
	if not parsed is Dictionary:
		return {}
	var raw_records: Variant = parsed.get("records", null)
	if not raw_records is Array:
		return {}
	var records: Array = []
	var max_id := 0
	for entry in raw_records:
		var record := _normalize_record(entry)
		if record.is_empty():
			continue
		max_id = maxi(max_id, int(record["id"]))
		records.append(record)
	_sort_records(records)
	if records.size() > MAX_RECORDS:
		records.resize(MAX_RECORDS)
	var next_id := maxi(1, _to_int(parsed.get("next_id"), 1))
	var last := _normalize_record(parsed.get("unranked_last"))
	return {"next_id": maxi(next_id, max_id + 1), "records": records, "unranked_last": last}


static func _save(data: Dictionary) -> bool:
	var payload := {"version": VERSION, "next_id": int(data.get("next_id", 1)), "records": data.get("records", [])}
	if not data.get("unranked_last", {}).is_empty():
		payload["unranked_last"] = data["unranked_last"]
	var tmp := PATH + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(payload, "\t"))
	file.close()
	# 先读回临时文件确认有效，再替换主文件；写入失败时上一份记录与备份保持不变。
	if _read_file(tmp).is_empty():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
		return false
	if FileAccess.file_exists(PATH):
		if FileAccess.file_exists(PATH + ".bak"):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH + ".bak"))
		if DirAccess.rename_absolute(ProjectSettings.globalize_path(PATH), ProjectSettings.globalize_path(PATH + ".bak")) != OK:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
			return false
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(PATH)) == OK
