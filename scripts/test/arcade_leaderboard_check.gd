extends "res://scripts/test/counted_check_tree.gd"

## 街机排行榜纯数据检查：计分、排序、留言、容错与清除。必须使用隔离用户目录。

const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("arcade_leaderboard")
		return
	ArcadeLeaderboard.clear()
	_check_scoring()
	_check_new_leaderboard()
	_check_ranking_and_comments()
	_check_copy_and_corruption_fallback()
	_check_invalid_entries()
	_check_capacity_and_normalization()
	_check_clear()
	ArcadeLeaderboard.clear()
	done("arcade_leaderboard")


func _check_scoring() -> void:
	check(ArcadeLeaderboard.compute_score(5, 31, true, 48.2) == 11590, "通关得分：波次、击毁、通关奖励与剩余秒数")
	check(ArcadeLeaderboard.compute_score(2, 7, false, 100.0) == 2700, "失败对局不计通关与剩余时间奖励")
	check(ArcadeLeaderboard.compute_score(-3, -4, false, -5.0) == 0, "负输入按 0 计分")
	check(ArcadeLeaderboard.compute_score(0, 0, true, 0.0) == 3000, "压线通关仍计通关奖励")
	check(ArcadeLeaderboard.format_clock(0) == "00:00" and ArcadeLeaderboard.format_clock(65) == "01:05"
		and ArcadeLeaderboard.format_clock(180) == "03:00" and ArcadeLeaderboard.format_clock(-9) == "00:00",
		"用时格式化为 mm:ss")
	check(ArcadeLeaderboard.format_datetime(1800000000).length() == 16
		and ArcadeLeaderboard.format_datetime(1800000000).contains(":"), "游戏时间格式化为本地日期时间")
	check(ArcadeLeaderboard.sanitize_comment("  第一条\n留言\t ") == "第一条 留言", "留言去掉换行与首尾空白")
	check(ArcadeLeaderboard.sanitize_comment(_long_comment()).length() == ArcadeLeaderboard.MAX_COMMENT_LENGTH,
		"留言按字符截断到上限")


func _check_new_leaderboard() -> void:
	ArcadeLeaderboard.clear()
	check(ArcadeLeaderboard.list_records().is_empty() and ArcadeLeaderboard.count() == 0, "没有文件时排行榜为空")
	var summary := ArcadeLeaderboard.summarize(ArcadeLeaderboard.list_records())
	check(int(summary["count"]) == 0 and int(summary["best_score"]) == 0 and int(summary["wins"]) == 0
		and int(summary["fastest_win_seconds"]) == 0, "空排行榜汇总为零")


func _check_ranking_and_comments() -> void:
	ArcadeLeaderboard.clear()
	var first := ArcadeLeaderboard.add_record(_run_data(5000, 100, true, 1000))
	var second := ArcadeLeaderboard.add_record(_run_data(8000, 120, true, 1001))
	var third := ArcadeLeaderboard.add_record(_run_data(5000, 90, false, 1002))
	check(bool(first["ok"]) and int(first["rank"]) == 1, "第一条战绩入榜")
	check(bool(second["ok"]) and int(second["rank"]) == 1, "更高分占据第 1 名")
	check(bool(third["ok"]) and int(third["rank"]) == 2, "同分时用时更短者排前")
	var records := ArcadeLeaderboard.list_records()
	check(records.size() == 3, "三条战绩全部保留")
	if records.size() != 3:
		return
	check(int(records[0]["score"]) == 8000 and int(records[0]["id"]) == int(second["id"]), "排序首位是最高分")
	check(int(records[1]["id"]) == int(third["id"]) and int(records[2]["id"]) == int(first["id"]), "同分按用时排序")
	check(int(first["id"]) < int(second["id"]) and int(second["id"]) < int(third["id"]), "战绩 id 递增")
	# 同分同用时按游戏时间早者在前；再次写入时 id 仍继续递增。
	var fourth := ArcadeLeaderboard.add_record(_run_data(5000, 90, false, 900))
	records = ArcadeLeaderboard.list_records()
	check(int(fourth["rank"]) == 2 and int(records[1]["id"]) == int(fourth["id"]), "同分同用时更早的对局排前")
	var saved := ArcadeLeaderboard.set_comment(int(first["id"]), "  第一条\n留言  ")
	check(bool(saved["ok"]) and String(saved["comment"]) == "第一条 留言", "留言写入并规范化")
	records = ArcadeLeaderboard.list_records()
	check(String(records[3]["comment"]) == "第一条 留言", "留言写入磁盘")
	saved = ArcadeLeaderboard.set_comment(int(first["id"]), _long_comment())
	check(bool(saved["ok"]) and String(saved["comment"]).length() == ArcadeLeaderboard.MAX_COMMENT_LENGTH, "超长留言截断保存")
	check(not bool(ArcadeLeaderboard.set_comment(999999, "找不到").ok), "不存在的战绩不能写留言")
	var summary := ArcadeLeaderboard.summarize(records)
	check(int(summary["count"]) == 4 and int(summary["best_score"]) == 8000 and int(summary["wins"]) == 2
		and int(summary["fastest_win_seconds"]) == 100, "汇总只统计通关战绩的最快用时")


func _check_copy_and_corruption_fallback() -> void:
	var records := ArcadeLeaderboard.list_records()
	if records.is_empty():
		check(false, "准备容错检查前应有战绩")
		return
	records[0]["score"] = 1
	check(int(ArcadeLeaderboard.list_records()[0]["score"]) != 1, "list_records 返回副本，外部修改不回写")
	# 每次保存会把上一份有效文件轮换为 .bak；主文件损坏时应回退到备份。
	var count_before := ArcadeLeaderboard.count()
	var backup_exists := FileAccess.file_exists(ArcadeLeaderboard.PATH + ".bak")
	check(backup_exists, "多次保存后生成备份文件")
	_write_text(ArcadeLeaderboard.PATH, "{ broken json")
	var recovered := ArcadeLeaderboard.list_records()
	check(backup_exists and recovered.size() == count_before, "主文件损坏时回退到上一份有效备份")
	var added := ArcadeLeaderboard.add_record(_run_data(7000, 80, true, 2000))
	check(bool(added["ok"]), "损坏恢复后仍能写入新战绩")
	check(int(ArcadeLeaderboard.list_records()[0]["score"]) == 8000, "恢复后新写入的战绩参与排序")
	# 主文件与备份都损坏时按空排行榜处理，不崩溃也不阻塞下一局。
	_write_text(ArcadeLeaderboard.PATH, "not json")
	_write_text(ArcadeLeaderboard.PATH + ".bak", "[]")
	check(ArcadeLeaderboard.list_records().is_empty(), "主文件与备份都无效时返回空排行榜")
	added = ArcadeLeaderboard.add_record(_run_data(3000, 50, false, 3000))
	check(bool(added["ok"]) and ArcadeLeaderboard.count() == 1, "全部损坏后可重新开始记录")


func _check_invalid_entries() -> void:
	ArcadeLeaderboard.clear()
	_write_text(ArcadeLeaderboard.PATH, JSON.stringify({
		"version": 1,
		"next_id": 20,
		"records": [
			{"score": "99999", "comment": 123},
			{"id": "abc", "score": 123},
			"bad",
			{"id": 2.0, "score": 4500.0, "won": 1, "elapsed_seconds": 61.0, "comment": "有效\n留言"},
		],
	}))
	var records := ArcadeLeaderboard.list_records()
	check(records.size() == 1, "过滤缺 id、非数字 id 或非字典的无效条目")
	if records.size() == 1:
		var record := records[0]
		check(int(record["id"]) == 2 and int(record["score"]) == 4500 and not bool(record["won"])
			and String(record["comment"]) == "有效 留言" and int(record["elapsed_seconds"]) == 61,
			"有效条目转换为整数并规范化字段")
	var added := ArcadeLeaderboard.add_record(_run_data(100, 10, false, 4000))
	check(int(added["id"]) == 20, "新战绩沿用文件里的 next_id")
	_write_text(ArcadeLeaderboard.PATH, JSON.stringify({
		"version": 1, "next_id": 1,
		"records": [{"id": 7, "score": 100}, {"id": 3, "score": 200}],
	}))
	added = ArcadeLeaderboard.add_record(_run_data(100, 10, false, 4100))
	check(int(added["id"]) == 8, "next_id 小于最大 id 时取最大 id + 1")


func _check_capacity_and_normalization() -> void:
	ArcadeLeaderboard.clear()
	for i in ArcadeLeaderboard.MAX_RECORDS + 5:
		ArcadeLeaderboard.add_record(_run_data((i + 1) * 10, 100, false, 5000 + i))
	check(ArcadeLeaderboard.count() == ArcadeLeaderboard.MAX_RECORDS, "排行榜只保留前 %d 条" % ArcadeLeaderboard.MAX_RECORDS)
	var records := ArcadeLeaderboard.list_records()
	check(int(records[0]["score"]) == (ArcadeLeaderboard.MAX_RECORDS + 5) * 10
		and int(records[records.size() - 1]["score"]) == 60, "超限后保留分数最高的记录")
	var low := ArcadeLeaderboard.add_record(_run_data(10, 100, false, 6000))
	check(int(low["rank"]) == 0 and not bool(low["ok"]) and ArcadeLeaderboard.count() == ArcadeLeaderboard.MAX_RECORDS,
		"低分新战绩不会挤掉已有记录")
	check(ArcadeLeaderboard.latest_record().id == low.id, "上局未入榜仍能读取")
	ArcadeLeaderboard.set_comment(records[0].id, "更新旧留言")
	check(ArcadeLeaderboard.latest_record().id == low.id, "更新留言不改变上局")
	var weird := ArcadeLeaderboard.add_record({
		"elapsed_seconds": "abc", "time_left_seconds": -5, "won": "yes", "reason": 42,
		"waves_cleared": -1, "kills": 2.0, "attack_bonus": null, "score": -100, "comment": ["x"],
	})
	var saved: Dictionary = weird.get("record", {})
	check(not bool(weird["ok"]) and int(weird["rank"]) == 0, "0 分异常对局无法挤进已满的排行榜")
	check(int(saved.get("score", -1)) == 0 and int(saved.get("elapsed_seconds", -1)) == 0
		and int(saved.get("time_left_seconds", -1)) == 0 and not bool(saved.get("won", true))
		and String(saved.get("reason", "x")) == "" and int(saved.get("waves_cleared", -1)) == 0
		and int(saved.get("kills", -1)) == 2 and int(saved.get("attack_bonus", -1)) == 0
		and String(saved.get("comment", "x")) == "", "异常字段按默认值清洗")


func _check_clear() -> void:
	var before := ArcadeLeaderboard.count()
	check(before > 0, "清除前存在战绩")
	var result := ArcadeLeaderboard.clear()
	check(bool(result["ok"]) and int(result["removed"]) == before, "清除返回删除条数")
	check(ArcadeLeaderboard.latest_record().is_empty(), "清除战绩也清除上局")
	check(ArcadeLeaderboard.count() == 0 and not FileAccess.file_exists(ArcadeLeaderboard.PATH)
		and not FileAccess.file_exists(ArcadeLeaderboard.PATH + ".bak"), "清除后主文件与备份都不存在")
	result = ArcadeLeaderboard.clear()
	check(bool(result["ok"]) and int(result["removed"]) == 0, "重复清除安全返回 0 条")


func _run_data(score: int, elapsed: int, won: bool, played_at: int) -> Dictionary:
	return {
		"played_at": played_at,
		"elapsed_seconds": elapsed,
		"time_left_seconds": 48 if won else 0,
		"won": won,
		"reason": "五波全清！" if won else "时间到",
		"waves_cleared": 5 if won else 1,
		"total_waves": 5,
		"kills": 31 if won else 4,
		"attack_bonus": 40,
		"score": score,
	}


func _long_comment() -> String:
	return "一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥春夏秋冬东南西北上下左右"


func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(text)
		file.close()
