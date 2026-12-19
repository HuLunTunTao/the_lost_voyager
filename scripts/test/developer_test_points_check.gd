extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var tools := preload("res://scripts/debug/rpg_developer_tools.gd").new() as CanvasLayer
	tools.setup_station(s)
	root.add_child(tools)
	await process_frame
	var tabs := tools.find_children("*","TabContainer",true,false)
	var has_tab := false
	for tab in tabs:
		for i in tab.get_tab_count():
			if tab.get_tab_title(i) == "测试点":
				has_tab = true
	check(has_tab and tools.find_child("DeveloperTestPoints",true,false) != null,"开发者工具接入测试点页签")
	var panel := tools.find_child("DeveloperTestPoints",true,false) as RpgDeveloperTestPoints
	check(panel != null and panel._point.item_count == RpgDeveloperTestPoints.POINTS.size(),
		"测试点下拉列出全部测试点")
	panel._apply_button.pressed.emit()
	check(OrganizationAccess.new(s).controls(RpgDeveloperTestPoints.FREIGHT),"测试点页按钮应用当前选择")
	var capture := OS.get_environment("DEVELOPER_POINTS_CAPTURE")
	if not capture.is_empty():
		for tab in tabs:
			for i in tab.get_tab_count():
				if tab.get_tab_title(i) == "测试点":
					tab.current_tab = i
		tools.call("_set_open",true)
		await process_frame
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(capture)
	tools.queue_free()
	await process_frame

	var freight := RpgDeveloperTestPoints.FREIGHT
	var holding := RpgDeveloperTestPoints.HOLDING
	var warehouse := RpgDeveloperTestPoints.WAREHOUSE
	check(RpgDeveloperTestPoints.POINTS.size()==23,"测试点目录完整")
	check(RpgDeveloperTestPoints.apply_point(s,&"control_personal").ok,"个人控股测试点")
	check(OrganizationAccess.new(s).controls(freight)
		and s.equity.owners[freight].get("player",0)==6500,"个人 65% 取得控制")
	RpgDeveloperTestPoints.apply_point(s,&"control_joint_government")
	check(s.governance.governments[&"qiming_civil"].leader==&"player"
		and OrganizationAccess.new(s).controls(freight)
		and s.equity.owners[freight].get("player",0)==2000,"政府 31% + 个人 20% 联合控股")
	check(OrganizationAccess.controller_name(s,freight)=="自由舰长（表决控制）","联合控制者标签")
	RpgDeveloperTestPoints.apply_point(s,&"control_chain")
	var exposure: Dictionary = s.equity.exposure(freight).weights
	check(OrganizationAccess.new(s).controls(holding) and OrganizationAccess.new(s).controls(freight)
		and is_equal_approx(float(exposure.get(&"player",exposure.get("player",0.0))),0.2601),
		"两级 51% 控股且穿透 26.01%")
	RpgDeveloperTestPoints.apply_point(s,&"control_half")
	check(not OrganizationAccess.new(s).controls(freight)
		and s.equity.owners[freight].get("player",0)==5000,"50/50 不推定控制")

	RpgDeveloperTestPoints.apply_point(s,&"finance_dividend_ready")
	var co: CompanyState = s.equity.companies[freight]
	check(co.realized==1000 and s.enterprise.distributable(s,co)>0,"可分红测试点")
	RpgDeveloperTestPoints.apply_point(s,&"finance_loss")
	check(s.equity.companies[freight].realized==-500
		and s.enterprise.distributable(s,s.equity.companies[freight])==0,"亏损测试点不能分红")
	RpgDeveloperTestPoints.apply_point(s,&"finance_dividend_chain")
	var parent: CompanyState = s.equity.companies[holding]
	var child: CompanyState = s.equity.companies[freight]
	check(s.enterprise.distributable(s,child)>=100,"子公司可分红测试点")
	check(s.enterprise._pay_dividend(s,child,100).ok and parent.realized==60,
		"子公司股息进入上层已实现利润")
	check(s.enterprise.distributable(s,parent)>=60,"上层公司可继续分红")

	RpgDeveloperTestPoints.apply_point(s,&"government_leader")
	check(s.governance.governments[&"qiming_civil"].leader==&"player","玩家政府首脑测试点")
	RpgDeveloperTestPoints.apply_point(s,&"two_governments")
	check(s.governance.governments[&"qiming_civil"].leader==&"player"
		and s.governance.governments[&"iron_civil"].leader==&"player","多政府测试点")
	RpgDeveloperTestPoints.apply_point(s,&"charter_window")
	var rim := s.governance.region(GovernanceService.RIM)
	check(s.governance.is_open(rim,s.economy.cycle)
		and s.governance.qualification(s,freight).get("ok",false),"企业治权申请测试点")
	RpgDeveloperTestPoints.apply_point(s,&"force_takeover")
	var required := int(s.governance.conquest_quote(s,freight,&"qiming_hub").get("required",0))
	check(required>0 and s.governance.influence_of(s,&"qiming_hub",freight)==required,"强制接管就绪测试点")
	RpgDeveloperTestPoints.apply_point(s,&"influence_seven")
	check(s.governance.influence_table(s,&"qiming_hub").size()==7,"七组织影响力测试点")
	check(s.governance.region(&"qiming_hub").holder==&"qiming_civil","影响力测试点恢复启明港政府")

	RpgDeveloperTestPoints.apply_point(s,&"control_three_level")
	var chain_access := OrganizationAccess.new(s)
	check(chain_access.controls(holding) and chain_access.controls(freight)
		and chain_access.controls(warehouse),"三级控股测试点")
	var chain_weights: Dictionary = s.equity.exposure(warehouse).weights
	check(is_equal_approx(float(chain_weights.get(&"player",chain_weights.get("player",0.0))),0.132651),
		"三级控股穿透约 13.27%")
	RpgDeveloperTestPoints.apply_point(s,&"control_two_governments_joint")
	var two_gov_access := OrganizationAccess.new(s)
	check(two_gov_access.controls(freight) and two_gov_access.sources.get(freight,{}).size()==2,
		"两个政府联合控股测试点")
	RpgDeveloperTestPoints.apply_point(s,&"control_cross_cycle")
	check(not OrganizationAccess.new(s).controls(holding)
		and not OrganizationAccess.new(s).controls(freight),"循环持股不产生控制")
	RpgDeveloperTestPoints.apply_point(s,&"control_equal_no_manager")
	check(s.equity.companies[freight].manager.is_empty()
		and not OrganizationAccess.new(s).controls(freight),"50/50 缺经理测试点")
	RpgDeveloperTestPoints.apply_point(s,&"finance_dividend_cooldown")
	check(s.equity.companies[freight].paid==300
		and s.enterprise.distributable(s,s.equity.companies[freight])==0,"分红冷却测试点")
	RpgDeveloperTestPoints.apply_point(s,&"finance_loss_with_paid")
	check(s.equity.companies[freight].realized==-500
		and s.equity.companies[freight].paid==300
		and s.enterprise.distributable(s,s.equity.companies[freight])==0,"亏损且历史派息测试点")
	RpgDeveloperTestPoints.apply_point(s,&"finance_rounding")
	var rounding_co: CompanyState = s.equity.companies[freight]
	check(s.enterprise.distributable(s,rounding_co)==101,"余数场景可派 101")
	var before_rounding := s.credits
	check(s.enterprise.distribute(s,"player",freight,101,s.enterprise.quote(s)).ok
		and s.credits==before_rounding+86,"85/15 分红余数入账")
	RpgDeveloperTestPoints.apply_point(s,&"governance_high_defense")
	check(s.governance.government_influence(s,&"qiming_civil")==67
		and s.governance.influence_of(s,&"qiming_hub",freight)==82,"高门槛强制接管测试点")
	RpgDeveloperTestPoints.apply_point(s,&"governance_pending_policy")
	var policy_region := s.governance.region(&"qiming_hub")
	check(policy_region.tax_bps==400 and policy_region.service==1
		and int(policy_region.pending.get("rate",0))==600,"待生效政策测试点")
	RpgDeveloperTestPoints.apply_point(s,&"governance_takeover_done")
	check(s.governance.region(&"qiming_hub").holder==freight
		and s.governance.region(&"qiming_hub").authority_source==&"conquest"
		and not s.governance.region(&"qiming_hub").recognized,"强制接管完成测试点")
	RpgDeveloperTestPoints.apply_point(s,&"shareholder_five_way")
	var five_result := s.corporate_governance.propose_manager(s,freight,&"player",&"player")
	check(five_result.ok,"五人各 20% 可发起经理议案")
	if five_result.ok:
		s.corporate_governance.cast_vote(s,five_result.id,&"player",CompanyProposal.Vote.YES)
		s.corporate_governance.advance(s)
		check(five_result.proposal.status==CompanyProposal.Status.PASSED
			and s.enterprise.company(s,freight).manager=="player","五人各 20% 的 60% 赞成立即通过")
	done("developer_test_points")
