extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := WellTestFixtures.multi()
	var ids := setup_firms(s)
	s.equity.companies[ids[1]].title = "启明航运"
	var gov: GovernmentState = s.governance.governments[&"qiming_civil"]
	var old := gov.leader
	gov.leader = &"player"
	s.equity.owners[ids[0]] = {"qiming_civil":6000.0,"xiaohu":4000.0}
	s.equity.owners[ids[1]] = {ids[0]:3000.0,"qiming_civil":2500.0,"xiaohu":4500.0}
	s.equity.invalidate()
	var access := OrganizationAccess.new(s)
	check(access.controls(ids[1]),"组合间接控股")
	check(s.governance.majority(s,ids[1]),"治理表决认可组合间接控制")
	check(bool(s.governance.qualification(s,ids[1]).get("control",false)),"间接控制企业进入治权资格")
	check(OrganizationAccess.controller_name(s,ids[1])=="自由舰长（表决控制）","控制者标签采用有效表决权")
	var sheet := (load("res://scene/ui/component/tablet/app/governance/influence_sheet.tscn") as PackedScene).instantiate() as InfluenceSheet
	root.add_child(sheet)
	sheet.bind(s,&"qiming_hub")
	await process_frame
	var companies := sheet.get_node("%Company") as OptionButton
	var listed := false
	for i in companies.item_count:
		if companies.get_item_metadata(i) == ids[1]:
			listed = true
	check(listed,"影响力面板列出间接控制企业")
	sheet.queue_free()
	await process_frame
	check(access.commands(s.military.qiming_guard),"政府直属卫队")
	check(not access.commands(s.military.independent_wing),"独立组织")
	var before := s.credits
	check(s.enterprise._pay_dividend(s,s.equity.companies[ids[0]],100).ok,"政府参与分红")
	check(s.ledger.cash("qiming_civil") == 60 and s.credits == before,"政府分红独立入账")
	check(not access.controls("stlg") and not access.controls("red_iron_mining"),"交叉持股不产生控制")
	check(not OrganizationAccess.supports(s,"company/spv"),"隐藏代持")
	s.military.independent_wing.commander = &"player"
	check(access.commands(s.military.independent_wing),"独立组织指挥职务")
	var shell: TabletShell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate()
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	await process_frame
	check(s.tablet.desktop.has(&"organization") and shell.manager.available(&"organization"),
		"组织管理进入桌面入口")
	shell.select_app(&"profile")
	shell.get_active_app_node().get_node("Captain/Organizations").pressed.emit()
	var page := shell.get_active_app_node()
	check(page.get_node("%Rows").get_child_count() >= 5,"组织入口")
	shell.manager._codex_link("faction/qiming_civil","")
	page = shell.get_active_app_node()
	check(page.subject == "faction/qiming_civil","政府关键词")
	await _capture("government")
	page._select("内阁")
	check(page.get_node("%Cabinet").visible,"复用内阁")
	page._select("概况")
	var links := page.get_node("%Rows").find_children("*","LinkButton",true,false)
	links[0].pressed.emit()
	check(shell.active_app_id() == &"governance","辖区进入区域治理")
	shell.go_back()
	page = shell.get_active_app_node()
	page._select("组织关系")
	page._go("military/qiming_guard")
	check(page.subject == "military/qiming_guard","军职")
	await _capture("military")
	page.get_node("%Codex").pressed.emit()
	check(shell.get_active_app_node() is CodexPage,"军事知识库")
	shell.get_active_app_node().get_node("%Organization").pressed.emit()
	check(shell.get_active_app_node().subject == "military/qiming_guard","知识库返回详情")
	shell.manager._codex_link(KnowledgeRef.key("company",ids[1]),"")
	page = shell.get_active_app_node()
	check(page.get_node("%Pie").entries.size() == 3,"实际股东")
	await _capture("company")
	page._select("股东")
	page._eye()
	check(shell.active_app_id() == &"finance" and s.equity.visible("qiming_civil"),"股权图识别政府股东")
	shell.go_back()
	page = shell.get_active_app_node()
	check(page.section == "股东","恢复股东页签")
	page._select("概况")
	for row in page.get_node("%Rows").get_children():
		var labels := row.find_children("*","Label",true,false)
		if not labels.is_empty() and labels[0].text == "人事":
			row.find_children("*","LinkButton",true,false)[0].pressed.emit()
			break
	check(shell.get_active_app_node().section == EnterprisePanel.Section.PEOPLE,"间接控制企业任免")
	shell.go_back()
	check(shell.get_active_app_node().subject == KnowledgeRef.key("company",ids[1]),"返回组织")
	check(s.enterprise.appoint(s,"player",ids[1],"lingyin").ok,"间接控股任免")
	gov.leader = old
	check(not OrganizationAccess.new(s).controls(ids[1]),"卸任且经理不传递表决权")
	check(not s.governance.majority(s,ids[1]),"卸任后治理表决失去来源")
	check(not s.enterprise.appoint(s,"player",ids[1],"player").ok,"拒绝过期权限")
	s.equity.owners[ids[0]] = {"player":5000.0,"xiaohu":5000.0}
	check(not OrganizationAccess.new(s).controls(ids[0]),"半数不能传递控制")
	check(not s.governance.majority(s,ids[0]),"半数不能取得治理控制")
	page = shell.get_active_app_node()
	page.refresh()
	check(page.get_node("%Rows").find_children("*","LinkButton",true,false).is_empty(),"卸任后企业只读")
	page.open_subject("company/shattered_freeport")
	check(page.get_node("%Rows").find_children("*","LinkButton",true,false).size() >= 2,"企业治权和军事组织")
	page.open_subject("company/holding")
	page.open_subject("military/independent_wing")
	page.open_subject("mine")
	page._select("全部组织")
	await _capture("directory")
	shell.queue_free()
	await process_frame
	_dividend_chain_check()
	done("ORGANIZATION")

func _dividend_chain_check() -> void:
	var s := WellTestFixtures.multi()
	var ids := setup_firms(s)
	var parent: CompanyState = s.equity.companies[ids[0]]
	var child: CompanyState = s.equity.companies[ids[1]]
	check(s.ledger.balances.has("float"),"流通股池有收款账户")
	s.equity.owners[ids[1]] = {ids[0]:2000.0,"player":8000.0}
	s.equity.invalidate()
	var parent_realized := int(parent.realized)
	var paid := s.enterprise._pay_dividend(s,child,100)
	check(paid.ok and parent.realized==parent_realized+20,"公司股东股息计入已实现利润")
	check(s.enterprise.distributable(s,parent)>=20,"上层公司可把收到的股息纳入可分配额")
	var credits := s.credits
	var out := s.enterprise.distribute(s,"player",ids[0],20,s.enterprise.quote(s))
	check(out.ok and s.credits==credits+20,"上层公司可继续向自己的股东派息")

func _capture(label: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await create_timer(0.6).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://.godot/"+label+".png")
