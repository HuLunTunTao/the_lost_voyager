extends "res://scripts/test/enterprise_checks.gd"


func _contains_label(node: Node, value: String) -> bool:
	for item in node.find_children("*","Label",true,false):
		if item.is_visible_in_tree() and item.text.contains(value):
			return true
	return false


func _press(node: Node, label: String) -> void:
	for item in node.find_children("*","Button",true,false):
		if item is Button and item.is_visible_in_tree() and item.text == label and not item.disabled:
			item.pressed.emit()
			return


func _run() -> void:
	var s := UniverseState.create_new()
	s.credits = 20000
	var registered := s.enterprise.register(s,"player","启明联合运输",4000,s.enterprise.quote(s))
	check(registered.ok,"登记股东会界面企业")
	var id := StringName(registered.id)
	s.equity.owners[id] = {
		&"player":2000.0,&"xingjian":2000.0,&"xiaohu":2000.0,&"bailu":2000.0,&"lingyin":2000.0,
	}
	s.equity.invalidate()
	var company := s.enterprise.company(s,id)
	company.manager = "xiaohu"
	s.people.xingjian.health_of_relation = 20
	s.people.bailu.health_of_relation = 20

	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	await process_frame
	shell._navigate(TabletOpenRequest.new(&"enterprise",&"link",String(id)))
	await process_frame
	var panel := shell.get_active_app_node() as EnterprisePanel
	check(panel != null and panel.selected == String(id),"少数股东可打开企业详情")
	check(panel.TABS.size() == 8 and panel.TABS[EnterprisePanel.Section.MEETINGS] == "股东会",
		"企业详情提供股东会页签")
	check(panel.get_node("Tabs").get_child_count() == panel.section_count(), "股东会页签有真实节点")
	panel._tab(EnterprisePanel.Section.MEETINGS)
	check(panel.section == EnterprisePanel.Section.MEETINGS,"打开股东会页")
	check(panel.find_child("ShareholderRegister",true,false) != null,"展示登记股东名册")
	check(panel.find_child("OpenManagerPicker",true,false) != null,"20% 股东能发起经理议案")
	_press(panel,"发起经理任命议案")
	var picker := panel.find_child("ManagerPicker",true,false)
	check(picker != null and picker.is_visible_in_tree(),"发起议案使用真实候选人选择器")
	var candidate := panel.find_child("Candidate_player",true,false)
	check(candidate != null,"候选列表包含玩家本人")
	if candidate == null:
		shell.queue_free()
		await process_frame
		done("shareholder_meeting_ui")
		return
	var appoint := candidate.find_child("Appoint",true,false) as Button
	check(appoint != null and not appoint.disabled,"玩家可被提名为经理")
	if appoint:
		appoint.pressed.emit()
	check(panel.pending,"提交议案前先确认")
	panel.get_node("Confirm/Actions/Yes").pressed.emit()
	await process_frame
	check(panel.section == EnterprisePanel.Section.MEETINGS,"提交后返回股东会")
	check(company.manager == "xiaohu","议案未表决前不更换经理")
	check(not s.corporate_governance.active_for(s,id).is_empty(),"议案进入待表决")
	var active_count := s.corporate_governance.active_for(s,id).size()
	panel.get_node("Confirm/Actions/Yes").pressed.emit()
	await process_frame
	check(s.corporate_governance.active_for(s,id).size() == active_count, "重复确认不重复提交议案")
	var proposal: CompanyProposal = s.corporate_governance.active_for(s,id)[0]
	check(_contains_label(panel,GameCalendar.short_label(proposal.created_cycle))
		and _contains_label(panel,GameCalendar.short_label(proposal.deadline_cycle)),
		"股东会议案显示星历提出与截止日期")
	check(panel.find_child("VoteYes_player",true,false) != null,"股东可对名册份额投赞成")
	check(panel.find_child("VoteNo_player",true,false) != null and panel.find_child("VoteAbstain_player",true,false) != null,
		"股东可投反对或主动弃权")
	check(panel.find_child("OpenDismissal",true,false) != null,"可发起经理罢免议案")
	var capture := OS.get_environment("SHAREHOLDER_MEETING_CAPTURE")
	if not capture.is_empty():
		await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(capture)
	var capture_lower := OS.get_environment("SHAREHOLDER_MEETING_CAPTURE_LOWER")
	if not capture_lower.is_empty():
		var scroll := panel.get_node("Scroll") as ScrollContainer
		scroll.scroll_vertical = 100000
		await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(capture_lower)
		scroll.scroll_vertical = 0
	_press(panel,"赞成")
	await process_frame
	check(proposal.ballots.get(&"player",-1) == CompanyProposal.Vote.YES, "玩家赞成票入册")
	var tally_before := proposal.tally()
	panel._meeting_vote(proposal.id,&"player",CompanyProposal.Vote.NO)
	check(proposal.ballots.get(&"player",-1) == CompanyProposal.Vote.YES and proposal.tally() == tally_before,
		"重复表决不改变已投选票与计票")
	check(company.manager == "xiaohu","20% 赞成不能通过经理议案")
	check(not s.corporate_governance.active_for(s,id).is_empty(),"20% 赞成后仍待其他股东")
	s.corporate_governance.cast_vote(s,proposal.id,&"bailu",CompanyProposal.Vote.YES,&"bailu")
	s.corporate_governance.cast_vote(s,proposal.id,&"xingjian",CompanyProposal.Vote.YES,&"xingjian")
	s.tablet.messages.sync(s)
	await process_frame
	await process_frame
	check(company.manager == "player","两名其他股东支持后 60% 通过并把玩家送到经理岗位")
	check(proposal.ballots.get(&"lingyin",-1) == CompanyProposal.Vote.UNREACHED
		and proposal.ballots.get(&"xiaohu",-1) == CompanyProposal.Vote.UNREACHED,
		"提前通过后未投票股东保留未及投票")
	check(panel.find_child("ShareholderHistory",true,false) != null
		and _contains_label(panel,"未及投票"),"历史决议展示未及投票")
	check(panel.find_child("VoteYes_player",true,false) == null,"提前结算后投票按钮消失")

	var notice := {}
	for row in s.tablet.messages.entries:
		if row.target.app == &"enterprise" and row.target.subject == String(id) and row.target.page == &"meeting":
			notice = row
			break
	check(not notice.is_empty(),"股东会通知进入消息中心")
	if not notice.is_empty():
		check(notice.summary.contains("通过"),"结算后通知摘要更新")
		shell._navigate(notice.target)
		await process_frame
		check(shell.get_active_app_node() is EnterprisePanel
			and (shell.get_active_app_node() as EnterprisePanel).section == EnterprisePanel.Section.MEETINGS,
			"通知深链打开股东会页")
	var another := s.corporate_governance.propose_manager(s,id,&"player",&"lingyin")
	check(another.ok,"可再发起下一项经理议案")
	if another.ok:
		var other := CompanyProposal.new()
		other.id = 9001
		other.company = id
		other.kind = CompanyProposal.Kind.DISMISS_MANAGER
		other.slot = &"future_other_motion"
		other.proposer = &"player"
		other.eligible = another.proposal.eligible.duplicate()
		other.created_cycle = s.clock.cycle
		other.deadline_cycle = s.clock.cycle + 3
		s.corporate_governance.proposals.append(other)
		panel._refresh()
		await process_frame
		check(panel.find_child("ProposalAgenda",true,false) != null,"多个待决议案显示议程切换条")
		var agenda_one := panel.find_child("AgendaProposal_%04d" % another.id,true,false) as Button
		var agenda_two := panel.find_child("AgendaProposal_9001",true,false) as Button
		check(agenda_one != null and agenda_two != null,"每个待决议案都有独立入口")
		if agenda_two:
			agenda_two.pressed.emit()
			await process_frame
			check(panel._meeting_focus_id == 9001
				and panel.find_child("Proposal_9001",true,false) != null
				and panel.find_child("Proposal_%04d" % another.id,true,false) == null,
				"切换议程只展开选中的议案")
		for i in range(2,6):
			var more := CompanyProposal.new()
			more.id = 9000 + i
			more.company = id
			more.kind = CompanyProposal.Kind.DISMISS_MANAGER
			more.slot = &"future_more_%d" % i
			more.proposer = &"player"
			more.eligible = another.proposal.eligible.duplicate()
			more.created_cycle = s.clock.cycle
			more.deadline_cycle = s.clock.cycle + 3
			s.corporate_governance.proposals.append(more)
		panel._refresh()
		await process_frame
		check(panel.find_child("ProposalAgendaScroll",true,false) != null,"议案多于 4 项时议程收进纵向滚动区")
	var capture_done := OS.get_environment("SHAREHOLDER_MEETING_CAPTURE_DONE")
	if not capture_done.is_empty():
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(capture_done)
	shell.queue_free()
	await process_frame
	done("shareholder_meeting_ui")
