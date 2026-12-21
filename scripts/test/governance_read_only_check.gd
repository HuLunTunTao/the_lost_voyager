extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"


func _run() -> void:
	var s := UniverseState.create_new()
	var region := s.governance.region(WELL)
	# Owned civil fixture: grant authority to the current representative, then advance the term.
	var government := s.governance.governments.get(region.holder) as GovernmentState
	government.leader = &"player"
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame

	var original_term := region.term
	s.tablet.messages.region_event(s.clock.cycle,WELL,&"",original_term,"行政任期提示")
	var old_notice := s.tablet.messages.entries.front().target as TabletOpenRequest
	check(shell.open_notification(old_notice),"从实际通知打开当时有效的治理页")
	await process_frame
	var dash := shell.get_active_app_node() as RegionalDashboard
	if not dash:
		shell.restore_time()
		shell.queue_free()
		done("governance_read_only")
		return
	check(_current_actions(dash).is_visible_in_tree() and dash.get_node("%Policy").is_visible_in_tree(),
		"任期仍有效时，合格现任代表使用原有操作台")

	region.term += 1
	region.version += 1
	s.market_changed.emit()
	await process_frame
	_check_read_only(dash,"页面展示期间跨任期")
	check(shell.open_notification(old_notice),"原通知仍可打开只读页面")
	await process_frame
	dash = shell.get_active_app_node() as RegionalDashboard
	_check_read_only(dash,"再次打开旧任期通知")

	var wanted := 300 if region.tax_bps!=300 else 400
	var before := s.ledger.sequence
	dash._show(&"government")
	dash._save_policy(region.term,region.version,wanted,region.service)
	check(dash.pane.is_empty() and region.pending.is_empty() and s.ledger.sequence==before,
		"旧入口不能打开现任表单，也不能处理已排队的宿主操作")

	shell._navigate(GovernanceMoney.request(WELL))
	await process_frame
	dash = shell.get_active_app_node() as RegionalDashboard
	check(not dash._show_stale and _current_actions(dash).is_visible_in_tree()
		and _current_actions(dash).process_mode==Node.PROCESS_MODE_INHERIT,
		"明确从当前区域进入时恢复现任工作台")
	var editor := dash.get_node("%Policy") as RegionalPolicyEditor
	check(editor.is_visible_in_tree() and not String(dash.get_node("%Feedback").text).contains("旧任期"),
		"当前入口正常开放且不保留历史告警")
	(editor.get_node("%Rate") as SpinBox).value = float(wanted)/100.0
	editor.get_node("%Apply").pressed.emit()
	check(region.pending.get("rate",0)==wanted and s.ledger.sequence==before,
		"原有按钮仍能为当前任期合法排程，旧入口没有产生该副作用")

	shell.go_back()
	await process_frame
	dash = shell.get_active_app_node() as RegionalDashboard
	_check_read_only(dash,"从当前页返回旧入口仍是只读")
	check(dash._focused_term==original_term,"导航快照保留入口任期")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	done("governance_read_only")


func _current_actions(dash: RegionalDashboard) -> Control:
	return dash.get_node("%CurrentActions") as Control


func _check_read_only(dash: RegionalDashboard, context: String) -> void:
	var actions := _current_actions(dash)
	check(dash._show_stale and not actions.is_visible_in_tree() and actions.process_mode==Node.PROCESS_MODE_DISABLED
		and actions.get_child_count()==7 and not dash.get_node("%Tabs").is_visible_in_tree()
		and not dash.get_node("%Sheet").is_visible_in_tree() and not dash.get_node("%Confirm").is_visible_in_tree(),
		context+"：一个宿主边界关闭所有当前工作区、管理页签与确认")
	check(dash.get_node("%Chart").is_visible_in_tree() and String(dash.get_node("%Feedback").text).contains("旧任期"),
		context+"：公开概况和历史入口说明仍在")
