extends "res://scripts/test/governance_test_kit.gd"

const PEER_WELL := &"amber_forge"
const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"


func _run() -> void:
	await _dispute_archive()
	await _peer_archive()
	done("governance_archive")


func _open(shell: TabletShell, well: StringName) -> RegionalDashboard:
	var request := TabletOpenRequest.new(&"governance", &"link", String(well))
	request.well_id = well
	shell._navigate(request)
	await process_frame
	return shell.get_active_app_node() as RegionalDashboard


func _dispute_archive() -> void:
	var s := UniverseState.create_new()
	var firm := charter_company(s, "案卷航路")
	check(s.disputes.propose(s, &"player", JurisdictionDisputes.WELL, firm, 0, 5).ok,
		"建立真实民事待决案")
	advance(s, 2)
	var item := s.disputes.current(JurisdictionDisputes.WELL)
	var notice := _notice(s, item.case_ref())
	check(item.status == JurisdictionCase.Status.REJECTED and not notice.is_empty()
		and notice.target.vessel == item.case_ref() and notice.target.term_id == 1,
		"民事结案通知保存案号和当时任期")
	var decoded := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(RpgSaveStore.snapshot(s).data)))
	check(decoded.ok and _notice(decoded.state, item.case_ref()).get("target", null) != null
		and _notice(decoded.state, item.case_ref()).target.vessel == item.case_ref(),
		"案号随既有通知字段读档保留")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	check(shell.open_notification(notice.target), "从真实民事通知按案号打开")
	await process_frame
	var dash := shell.get_active_app_node() as RegionalDashboard
	var archive := dash.get_node("%CaseArchive") as Control if dash else null
	var copy := String(dash.get_node("%ArchiveText").text) if dash else ""
	check(dash != null and dash._show_stale and archive != null and archive.is_visible_in_tree()
		and copy.contains(item.case_ref()) and copy.contains("已拒绝")
		and copy.contains("任期 1") and copy.contains("补偿 0 Cr")
		and not (dash.get_node("%CurrentActions") as Control).is_visible_in_tree(),
		"通知按案号展示对应历史回执，且旧页没有当前操作入口")
	var old_term := s.governance.region(JurisdictionDisputes.WELL).term
	s.governance.region(JurisdictionDisputes.WELL).term += 1
	s.tablet.messages.region_event(s.clock.cycle, JurisdictionDisputes.WELL, firm, old_term, "区域已交接")
	var old_notice: Dictionary = s.tablet.messages.entries.front()
	check(old_notice.target.vessel.is_empty() and shell.open_notification(old_notice.target),
		"无案号旧通知仍能打开公开概况")
	await process_frame
	dash = shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._show_stale and dash._focused_case.is_empty()
		and not (dash.get_node("%CaseArchive") as Control).is_visible_in_tree()
		and not (dash.get_node("%CurrentActions") as Control).is_visible_in_tree(),
		"无案号旧通知不猜测当前案，也不开放现任操作")
	dash = await _open(shell, JurisdictionDisputes.WELL)
	var desk := dash.get_node("%DisputeDesk") as DisputeDesk if dash else null
	var history := String(desk.get_node("%History").text) if desk else ""
	check(desk != null and desk.visible and not dash._show_stale
		and history.contains("#001") and history.contains("已拒绝")
		and history.contains("任期 1"),
		"当前民事工作台保留有界只读历史案卷列表")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _peer_archive() -> void:
	var s := UniverseState.create_new()
	var service := s.peer_claims
	check(s.reputation.record(s, LEFT, &"player", 12, "测试具名履约资历", "archive/peer")
		and service.authorize(s, &"player", LEFT).ok
		and service.propose(s, &"player", LEFT, PEER_WELL, PeerClaim.Kind.CLAIM, 0).ok,
		"建立真实双边待决案")
	advance(s, 2)
	var item := service.current(PEER_WELL)
	var notice := _notice(s, item.case_ref())
	check(item.status == PeerClaim.Status.REJECTED and not notice.is_empty()
		and notice.target.vessel == item.case_ref(),
		"双边结案通知保存对应案号")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	check(shell.open_notification(notice.target), "从真实双边通知按案号打开")
	await process_frame
	var dash := shell.get_active_app_node() as RegionalDashboard
	var copy := String(dash.get_node("%ArchiveText").text) if dash else ""
	check(dash != null and dash._show_stale and (dash.get_node("%CaseArchive") as Control).is_visible_in_tree()
		and copy.contains(item.case_ref()) and copy.contains("拒绝")
		and copy.contains("移交主张") and copy.contains("任期 1")
		and not (dash.get_node("%CurrentActions") as Control).is_visible_in_tree(),
		"双边旧通知展示该案号对应回执，不落到当前操作")
	dash = await _open(shell, PEER_WELL)
	var desk := dash.get_node("%PeerDesk") as GovernmentPeerDesk if dash else null
	var history := String(desk.get_node("%History").text) if desk else ""
	check(desk != null and desk.visible and not dash._show_stale
		and history.contains("#001") and history.contains("移交主张")
		and history.contains("拒绝") and history.contains("任期 1"),
		"当前双边工作台保留有界只读历史案卷列表")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _notice(s: UniverseState, ref: String) -> Dictionary:
	for row in s.tablet.messages.entries:
		var target := row.target as TabletOpenRequest
		if target and target.vessel == ref:
			return row
	return {}
