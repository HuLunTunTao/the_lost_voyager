extends "res://scripts/test/governance_test_kit.gd"

const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"
const FIRST := &"qiming_civil"


func _run() -> void:
	await _receipt_without_target()
	_save_validation_representatives()
	_influence_copy()
	done("governance_edges")


func _influence_copy() -> void:
	var sheet := load("res://scene/ui/component/tablet/app/governance/influence_sheet.tscn").instantiate() as InfluenceSheet
	root.add_child(sheet)
	var hint := sheet.get_node("%Hint") as Label
	check(hint.text.contains("当前不开放强制接管") and not hint.text.contains("120 Cr"),
		"影响力说明不再宣传已经关闭的强制接管")
	sheet.queue_free()


func _receipt_without_target() -> void:
	var s := UniverseState.create_new()
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	var notices: Array[String] = []
	shell.data_changed.connect(func(text: String) -> void: notices.append(text))
	s.tablet.messages.economy_receipt(s, "civilian/edge-receipt", "民用货船通过验收", "验收回执仅提示，无跳转目标。")
	var row: Dictionary = s.tablet.messages.entries.front()
	var before := shell.manager.active
	shell.inbox_button.pressed.emit()
	await process_frame
	var entry := shell.inbox.get_node_or_null("Scroll/List/Message%d" % int(row.id)) as Button
	check(entry != null and entry.is_visible_in_tree(), "真实消息中心列出无跳转经济回执")
	if entry:
		entry.pressed.emit()
		await process_frame
	check(row.read and shell.manager.active == before and not notices.has("原站点已断开"),
		"点击无跳转回执只标已读，不误报断站、不切换页面")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _save_validation_representatives() -> void:
	var s := UniverseState.create_new()
	check(s.reputation.record(s, LEFT, &"player", 12, "测试具名履约资历", "edges/peer")
		and s.peer_claims.authorize(s, &"player", LEFT).ok
		and s.peer_claims.propose(s, &"player", LEFT, &"amber_forge", PeerClaim.Kind.CLAIM, 0).ok,
		"建立正常双边待决案")
	var item := s.peer_claims.current(&"amber_forge")
	var signer := item.player_signatory
	item.player_signatory = &"isa"
	var peer_bad := "user://edge_bad_peer.sav"
	check(not RpgSaveStore.write(s, peer_bad).ok and not FileAccess.file_exists(peer_bad),
		"待决双边案代表不属于双方时拒绝写档")
	item.player_signatory = signer

	check(s.reputation.record(s, FIRST, &"player", 12, "测试公域资历", "edges/aid")
		and s.civic_affairs.authorize(s, &"player", FIRST).ok
		and s.civic_affairs.propose(s, &"player", FIRST, CivicAccord.Grade.COOPERATION, 24).ok,
		"建立正常待答公域援助承诺")
	var treaty := s.civic_affairs.current
	var representative := treaty.representative
	treaty.representative = RIGHT if FIRST == LEFT else LEFT
	var aid_bad := "user://edge_bad_aid.sav"
	check(not RpgSaveStore.write(s, aid_bad).ok and not FileAccess.file_exists(aid_bad),
		"待答公域承诺代表与提案方不一致时拒绝写档")
	treaty.representative = representative

	var firm := charter_company(s, "边界核对")
	check(s.disputes.propose(s, &"player", JurisdictionDisputes.WELL, firm, 0, 5).ok,
		"建立正常民事待决案")
	var dispute := s.disputes.current(JurisdictionDisputes.WELL)
	var applicant := dispute.applicant
	dispute.applicant = &"not_an_organization"
	var dispute_bad := "user://edge_bad_dispute.sav"
	check(not RpgSaveStore.write(s, dispute_bad).ok and not FileAccess.file_exists(dispute_bad),
		"民事待决案双方不是已知组织时拒绝写档")
	dispute.applicant = applicant
