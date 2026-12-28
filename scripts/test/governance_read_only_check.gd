extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"
const EXPECTED := "user://governance_readonly_expected.bin"


func _run() -> void:
	var mode := OS.get_environment("VOYAGER_GOV_READONLY_STAGE")
	if mode == "resume":
		await _resume()
	elif mode == "write" or mode.is_empty():
		await _write()
	else:
		check(false, "VOYAGER_GOV_READONLY_STAGE 只接受 write 或 resume")
	done("governance_read_only/" + (mode if not mode.is_empty() else "run"))


func _frames(count := 4) -> void:
	for i in count:
		await process_frame


func _snapshot(s: UniverseState) -> Dictionary:
	var region := s.governance.region(WELL)
	var cases: Array = []
	for item in s.disputes.cases:
		cases.append([item.id, item.status, item.revision, item.term])
	return {
		"term": region.term,
		"holder": region.holder,
		"version": region.version,
		"pending": region.pending.duplicate(true),
		"terms": region.terms.duplicate(true),
		"sequence": s.ledger.sequence,
		"balances": s.ledger.balances.duplicate(true),
		"cases": cases,
		"read_only": s.forge_refit.phase,
	}


func _write() -> void:
	RpgSession.set_process(false)
	RpgSession.start_new_session()
	await _frames(8)
	var s := RpgSession.state
	check(s != null, "建立可保存的正常游戏会话")
	if not s:
		return
	var region := s.governance.region(WELL)
	var government := s.governance.governments.get(region.holder) as GovernmentState
	government.leader = &"player"
	var original_term := region.term
	check(s.governance.force_transfer(s, WELL, region.holder)
		and region.term == original_term + 1,
		"由真实任期交接产生旧任期通知")
	var old_notice: Dictionary = {}
	for row in s.tablet.messages.entries:
		var target := row.target as TabletOpenRequest
		if row.title == "区域已交接" and target and target.well_id == WELL \
				and target.term_id == original_term:
			old_notice = row
			break
	check(not old_notice.is_empty(), "消息中心保存真实交接通知及其旧任期号")
	if old_notice.is_empty():
		return

	var interior := current_scene as StationInterior
	check(interior != null, "正常会话处于可保存的停靠场景")
	if not interior:
		return
	interior.open_tablet(&"profile")
	await _frames()
	var shell := interior.notification_tablet()
	shell.inbox_button.pressed.emit()
	await _frames()
	var entry := shell.inbox.get_node_or_null(
		"Scroll/List/Message%d" % int(old_notice.id)) as Button
	check(entry != null and entry.is_visible_in_tree() and not entry.disabled,
		"能从真实消息中心点开旧任期通知")
	if not entry:
		return
	entry.pressed.emit()
	await _frames()
	var dash := shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._show_stale, "旧任期通知进入只读治理页")
	if not dash:
		return
	_check_read_only(dash, "保存前旧任期入口")
	_check_host_blocks(dash, s)

	var save := shell.status.get_node("SaveGame") as Button
	check(save.visible, "真实平板显示保存按钮")
	save.pressed.emit()
	await _frames(2)
	var external := root.get_node_or_null("ExternalUi")
	check(external != null and external._mode == "save", "平板保存进入统一手动槽位")
	if external == null: return
	external._confirm.pressed.emit()
	await _frames(2)
	var loaded := RpgSaveSlotCatalog.read_slot("manual_01")
	check(loaded.ok and loaded.state.governance.region(WELL).term == region.term,
		"正常保存后主档可读且保留新任期")
	external.close_panel()
	await _frames(2)
	var expected := _snapshot(s)
	expected["notice_id"] = int(old_notice.id)
	var file := FileAccess.open(EXPECTED, FileAccess.WRITE)
	if file:
		file.store_var(expected)
		file.close()
	check(FileAccess.file_exists(EXPECTED), "写入独立进程核对快照")
	await _check_current_entry(shell, s)


func _resume() -> void:
	RpgSession.set_process(false)
	check(FileAccess.file_exists(EXPECTED), "新进程发现保存前写下的核对快照")
	if not FileAccess.file_exists(EXPECTED):
		return
	var file := FileAccess.open(EXPECTED, FileAccess.READ)
	var expected: Variant = file.get_var(false) if file else null
	if file:
		file.close()
	check(expected is Dictionary, "核对快照格式有效")
	if not expected is Dictionary:
		return
	SceneManager.change_scene("start_page")
	await _frames(8)
	var screen := current_scene
	var btn := screen.get_node_or_null("Content/Stage/MenuScroll/MenuList/ContinueButton") as Button
	check(btn != null and btn.visible, "重新启动的标题页识别正常存档")
	if not btn:
		return
	btn.pressed.emit()
	await _frames(8)
	var s := RpgSession.state
	check(current_scene is StationInterior and s != null, "从真实继续入口读回 RPG 场景")
	if not s:
		return
	RpgSession.set_process(false)
	var interior := current_scene as StationInterior
	interior.open_tablet(&"profile")
	await _frames()
	var shell := interior.notification_tablet()
	shell.inbox_button.pressed.emit()
	await _frames()
	var entry := shell.inbox.get_node_or_null(
		"Scroll/List/Message%d" % int(expected.notice_id)) as Button
	check(entry != null and entry.is_visible_in_tree() and not entry.disabled,
		"独立进程从消息中心重开同一条旧通知")
	if not entry:
		return
	entry.pressed.emit()
	await _frames()
	var dash := shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._show_stale, "读档后旧通知仍进入只读治理页")
	if not dash:
		return
	_check_read_only(dash, "独立进程重开旧通知")
	_check_host_blocks(dash, s)
	check(_snapshot(s) == _without_notice(expected),
		"旧通知及其入口未改写任期、治权、账本、当前案或工程状态")
	await _check_current_entry(shell, s)
	shell.restore_time()
	shell.queue_free()
	await _frames()


func _without_notice(expected: Dictionary) -> Dictionary:
	var copy := expected.duplicate(true)
	copy.erase("notice_id")
	return copy


func _check_host_blocks(dash: RegionalDashboard, s: UniverseState) -> void:
	var wanted := 300 if s.governance.region(WELL).tax_bps != 300 else 400
	var before := s.ledger.sequence
	dash._show(&"government")
	dash._save_policy(s.governance.region(WELL).term, s.governance.region(WELL).version,
		wanted, s.governance.region(WELL).service)
	check(dash.pane.is_empty() and s.governance.region(WELL).pending.is_empty()
		and s.ledger.sequence == before,
		"旧入口不能打开现任表单，也不能处理已排队的宿主操作")


func _check_current_entry(shell: TabletShell, s: UniverseState) -> void:
	shell._navigate(GovernanceMoney.request(WELL))
	await _frames()
	var dash := shell.get_active_app_node() as RegionalDashboard
	check(dash != null and not dash._show_stale
		and _current_actions(dash).is_visible_in_tree()
		and _current_actions(dash).process_mode == Node.PROCESS_MODE_INHERIT,
		"明确从当前区域进入时恢复现任工作台")
	if not dash:
		return
	var region := s.governance.region(WELL)
	var editor := dash.get_node("%Policy") as RegionalPolicyEditor
	check(editor.is_visible_in_tree() and not String(dash.get_node("%Feedback").text).contains("旧任期"),
		"当前入口正常开放且不保留历史告警")
	if not editor.is_visible_in_tree():
		return
	var wanted := 300 if region.tax_bps != 300 else 400
	var before := s.ledger.sequence
	(editor.get_node("%Rate") as SpinBox).value = float(wanted) / 100.0
	editor.get_node("%Apply").pressed.emit()
	check(region.pending.get("rate", 0) == wanted and s.ledger.sequence == before,
		"原有按钮仍能为当前任期合法排程，旧入口没有产生该副作用")


func _current_actions(dash: RegionalDashboard) -> Control:
	return dash.get_node("%CurrentActions") as Control


func _check_read_only(dash: RegionalDashboard, context: String) -> void:
	var actions := _current_actions(dash)
	check(dash._show_stale and not actions.is_visible_in_tree()
		and actions.process_mode == Node.PROCESS_MODE_DISABLED
		and actions.get_child_count() == 7 and not dash.get_node("%Tabs").is_visible_in_tree()
		and not dash.get_node("%Sheet").is_visible_in_tree()
		and not dash.get_node("%Confirm").is_visible_in_tree(),
		context + "：一个宿主边界关闭所有当前工作区、管理页签与确认")
	check(dash.get_node("%Chart").is_visible_in_tree()
		and String(dash.get_node("%Feedback").text).contains("旧任期"),
		context + "：公开概况和历史入口说明仍在")
