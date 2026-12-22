extends "res://scripts/test/counted_check_tree.gd"

const Fields := preload("res://scripts/rpg/save/civil_field_contract.gd")


func _run() -> void:
	var clock := GameClock.new()
	var calls := {"second": 0, "ending": [], "started": [], "seen": 0}
	clock.second_elapsed.connect(func() -> void: calls.second += 1)
	clock.cycle_ending.connect(func() -> void: calls.ending.append(calls.seen))
	clock.cycle_started.connect(func(cycle: int) -> void:
		calls.started.append(cycle)
		calls.seen = cycle
	)

	clock.advance(0.5)
	check(clock.seconds == 0 and is_equal_approx(clock.remainder, 0.5), "不足一秒只积累余数")
	check(is_equal_approx(clock.cycle_progress(), 0.5 / 12.0), "时钟直接从自身余量给出进度")
	check(calls.second == 0 and calls.ending.is_empty() and calls.started.is_empty(), "未满一秒不发事件")

	clock.advance(0.5)
	check(clock.seconds == 1 and is_zero_approx(clock.remainder) and calls.second == 1, "满一秒发出一次事件")

	clock.advance(11.0)
	check(clock.seconds == 12 and clock.cycle == 1, "12 秒只推进一个周期")
	check(calls.second == 12, "每秒都发 per-second 事件")
	check(calls.ending == [0], "周期结束事件发生在周期编号递增之前")
	check(calls.started == [1], "周期开始事件带新周期")
	check(clock.cycle_progress() == 0.0, "周期开始后进度归零")

	clock.advance(6.0)
	check(clock.cycle == 1 and clock.cycle_progress_percent() == 50, "跨周期后进度继续更新")
	clock.advance(6.0)
	check(clock.cycle == 2 and calls.ending == [0, 1] and calls.started == [1, 2], "第二个周期结束顺序一致")

	var s := UniverseState.create_new()
	check(s.clock is GameClock and s.clock.cycle == 0, "世界状态持有独立时钟")
	s.advance_time(6.0)
	check(s.clock.cycle == 0 and s.clock.cycle_progress_percent() == 50, "世界只推进自己的时钟")
	s.advance_time(6.0)
	check(s.clock.cycle == 1 and s.ledger.cycle == 1, "时钟周期边界仍驱动经济系统")
	check(s.clock.cycle == 1, "经济系统不另行推进周期")
	_check_receipt_at_publication(s)
	_check_notification_restore()
	var small_steps := _offer_transitions(false)
	var large_step := _offer_transitions(true)
	check(small_steps == [[1, true, &"900001"], [2, false, &""]], "短时待办保留产生与过期两次通知")
	check(large_step == small_steps, "跨周期大步与逐秒推进产生相同的待办记录")
	done("game_clock")


func _check_receipt_at_publication(s: UniverseState) -> void:
	var store := s.tablet.messages
	var first := store.entries.size()
	var changed_refs: Array[String] = []
	var posted_refs: Array[String] = []
	var read_ref := func() -> void: changed_refs.append(str(store.entries[0].get("economic_ref", "")))
	var on_post := func(row: Dictionary) -> void: posted_refs.append(str(row.get("economic_ref", "")))
	store.changed.connect(read_ref)
	store.posted.connect(on_post)
	store.economy_receipt(s, "check/cycle/receipt", "民用结算回执", "真实回执的单次推送")
	store.economy_receipt(s, "check/cycle/receipt", "重复回执", "不重复推送")
	store.changed.disconnect(read_ref)
	store.posted.disconnect(on_post)
	check(changed_refs == ["check/cycle/receipt"], "changed 首次发布已有引用，且重复回执不再发信号")
	check(posted_refs == ["check/cycle/receipt"], "posted 首次发布同一个完整引用")
	check(store.entries.size() == first + 1, "相同引用只写入一条回执")


func _offer_transitions(batched: bool) -> Array[Array]:
	var s := UniverseState.create_new()
	# 两个世界注入同一个可过期的真实企业报价；到期仍由正式周期结算处理。
	var offer := {"id": 900001, "status": "待答复", "until": 2}
	s.enterprise.offer = offer
	s.enterprise.inbox.append(offer)
	var seen: Array[Array] = []
	s.tablet.messages.posted.connect(func(row: Dictionary) -> void:
		if row.title == "合伙邀请 #900001":
			seen.append([row.cycle, row.pending, row.target.page])
	)
	if batched:
		s.advance_time(3.0 * GameClock.PERIOD)
	else:
		for second in 3 * GameClock.PERIOD:
			s.advance_time(1.0)
	var rows := s.tablet.messages.entries.filter(func(row: Dictionary) -> bool: return row.title == "合伙邀请 #900001")
	check(rows.size() == 2 and rows.all(func(row: Dictionary) -> bool: return not row.pending),
		"快进后历史保留两项，已过期待办不可重复执行")
	return seen


## 存档读写门禁：三个索引共享正文，但坏的末尾索引不能污染已存在的会话。
func _check_notification_restore() -> void:
	var store := TabletNotificationStore.new()
	var quest := RpgQuestState.new()
	store.quest_update(1, quest, "已接受")
	store.quest_update(2, quest, "有进展")
	var newer: Dictionary = store.entries[0]
	var older: Dictionary = store.entries[1]
	var valid := {"_active": {"one": older.id}, "_offers": {7: older.id}, "_meetings": {8: newer.id}}
	check(Fields.audit_script("messages", TabletNotificationStore).is_empty()
		and Fields.audit_script("tablet", TabletSessionState).is_empty(), "通知、平板实例属性完整分类")
	check(store.restore_reference_ids(valid) and store.save_reference_ids() == valid, "仅凭现有通知 ID 恢复所有索引")
	check(is_same(store._active.get("one"), older) and is_same(store._offers.get(7), older)
		and is_same(store._meetings.get(8), newer), "同一通知的多个索引别名指向 entries 中的原记录")
	var invalid := {"_active": {"replacement": newer.id}, "_offers": {}, "_meetings": {8: 9999}}
	check(not store.restore_reference_ids(invalid), "最后一个映射含未知通知应拒绝")
	check(store.save_reference_ids() == valid and is_same(store._active.get("one"), older)
		and is_same(store._meetings.get(8), newer), "拒绝时所有原有引用保持不变")
	var empty := {"_active": {}, "_offers": {}, "_meetings": {}}
	check(store.restore_reference_ids(empty) and store.save_reference_ids() == empty
		and store.entries.size() == 2, "合法空索引不清除通知正文")
	check(store.restore_reference_ids(valid) and store.save_reference_ids() == valid, "重新恢复有效索引供坏行校验")
	store.quest_update(3, quest, "第三条")
	var third: Dictionary = store.entries[0]
	check(third.id == 3 and store._serial == 3, "新增通知的 ID 与序号连续")
	var baseline := store.save_reference_ids()
	var bad_rows: Array = []
	var duplicate: Dictionary = third.duplicate()
	duplicate.id = older.id
	bad_rows.append(["重复通知 ID", duplicate])
	var zero: Dictionary = third.duplicate()
	zero.id = 0
	bad_rows.append(["非正通知 ID", zero])
	var future: Dictionary = third.duplicate()
	future.id = 999
	bad_rows.append(["超出序号的 ID", future])
	var bad_target: Dictionary = third.duplicate()
	bad_target.target = {}
	bad_rows.append(["非请求目标", bad_target])
	var bad_pending: Dictionary = third.duplicate()
	bad_pending.pending = 1
	bad_rows.append(["非布尔 pending", bad_pending])
	var bad_read: Dictionary = third.duplicate()
	bad_read.read = "false"
	bad_rows.append(["非布尔 read", bad_read])
	for item in bad_rows:
		store.entries.append(item[1])
		check(not store.restore_reference_ids(valid) and store.save_reference_ids() == baseline
			and is_same(store._active.get("one"), older) and is_same(store._meetings.get(8), newer),
			"%s 应拒绝且原索引不变" % item[0])
		store.entries.pop_back()
	check(not store.restore_reference_ids({"_active": {}, "_offers": {}}) and store.save_reference_ids() == baseline
		and is_same(store._active.get("one"), older) and is_same(store._meetings.get(8), newer),
		"缺任一索引映射应拒绝且原索引不变")
