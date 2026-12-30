extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := WellTestFixtures.multi()
	check(s.equity.shareholders(&"qiming_shield") == {"qiming_civil":6000.0,"fund":4000.0},"盾卫公司初始股权")
	check(s.military.shield_escort.superior == &"qiming_shield","护航队隶属盾卫公司")
	check(not OrganizationAccess.new(s).commands(s.military.shield_escort),"初始玩家无护航队指挥权")
	var ids := setup_firms(s)
	s.equity.companies[ids[1]].title = "启明航运"
	var gov: GovernmentState = s.governance.governments[&"qiming_civil"]
	var old := gov.leader
	gov.leader = &"player"
	s.equity.owners[ids[0]] = {"qiming_civil":6000.0,"xiaohu":4000.0}
	s.equity.owners[ids[1]] = {ids[0]:3000.0,"qiming_civil":2500.0,"xiaohu":4500.0}
	s.equity.invalidate()
	var government := s.equity.portfolio(&"qiming_civil").filter(func(row: Dictionary) -> bool: return ids.has(row.id))
	check(government.size() == 2 and government[0].id == ids[0] and government[0].kind == 0,"政府直接控股")
	check(government.size() == 2 and government[1].id == ids[1] and government[1].kind == 1
			and government[1].direct == 2500 and government[1].votes == 5500,"政府组合控制与直接持股分列")
	var subsidiary := s.equity.portfolio(ids[0])
	check(subsidiary.size() == 1 and subsidiary[0].kind == 2,"企业不借用政府表决权")
	var graph := EquityGraph.new()
	graph.owners["startup"] = {"player":3000.0,"holding":5000.0,"xiaohu":2000.0}
	graph.owners["holding"] = {"player":10000.0}
	graph.invalidate()
	var portfolio := graph.portfolio(&"holding")
	check(portfolio.filter(func(row: Dictionary) -> bool: return row.id == "startup" and row.kind == 2).size() == 1,
			"恰好半数和玩家个人持股不计入企业控制")
	check(graph.portfolio(&"spv").is_empty() and graph.majority_holder(&"shattered_freeport").is_empty(),"代持未披露")
	check(graph.portfolio(&"stlg").size() == 1,"交叉持股不重复列出主体")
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
	check(access.commands(s.military.shield_escort),"首脑通过公司指挥护航队")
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
		"组织与权力进入桌面入口")
	shell.select_app(&"profile")
	shell.get_active_app_node().get_node("Captain/Organizations").pressed.emit()
	var page := shell.get_active_app_node()
	check(page.get_node("%Rows").get_child_count() >= 5,"组织入口")
	check(shell.manager.definitions[&"organization"].title == "组织与权力" and page.get_node("%Title").text == "组织与权力","桌面和首页名称一致")
	check(page.get_node("%Badge").texture == shell.manager.definitions[&"organization"].icon,"首页和桌面图标一致")
	await _capture("power")
	page._select("指挥关系")
	check(page.get_node("%Rows").get_child_count() >= 2,"指挥关系列出直接任职和政府直属单位")
	page._select("职务一览")
	check(page.get_node("%Rows").get_child_count() >= 3,"职务一览列出首脑、指挥官和经理")
	page._select("我的组织")
	shell.manager._codex_link("faction/qiming_civil","")
	page = shell.get_active_app_node()
	check(page.subject == "faction/qiming_civil","政府关键词")
	await _capture("government")
	page._select("政府投资")
	check(page.get_node("%Rows").get_child_count() == 4,"政府投资展示直接和间接控制")
	await _capture("investments")
	page.get_node("%Rows").get_child(1).pressed.emit()
	check(shell.get_active_app_node().subject == KnowledgeRef.key("company",ids[0]),"政府投资进入企业")
	shell.go_back()
	page = shell.get_active_app_node()
	check(page.section == "政府投资","返回政府投资")
	page._select("政府内阁")
	check(page.get_node("%Cabinet").visible,"复用内阁")
	page._select("行政概况")
	check(not page.get_node("%Side").visible and page.get_node("%Government").visible,"政府通栏布局")
	var government_tabs: Array[String] = []
	for button: Button in page.get_node("%Tabs").get_children():
		government_tabs.append(button.text)
	check(government_tabs == ["行政概况", "政府内阁", "政府政策", "军事力量", "政府投资"],
		"政府组织页签包含统一政策入口")
	page._toggle_regions()
	var grid := page.get_node("%Rows").find_children("*","GridContainer",true,false)[0] as GridContainer
	var direct_regions := 0
	for territory: RegionalState in s.governance.regions.values():
		if territory.holder==&"qiming_civil" and territory.kind==RegionalState.Authority.GOVERNMENT:
			direct_regions += 1
	check(direct_regions >= 2 and grid.columns == 3 and grid.get_child_count() == direct_regions,
		"展开正式辖区逐条对应游戏状态，不硬编码旧世界数量")
	check(is_instance_valid(page._region_toggle) and page._region_toggle.has_focus(),"展开后键盘焦点留在实际辖区开关")
	grid.get_child(0).pressed.emit()
	check(shell.active_app_id() == &"governance","辖区进入区域治理")
	shell.go_back()
	page = shell.get_active_app_node()
	check(page._expanded,"治理返回时保留展开状态")
	page._select("军事力量")
	var groups := page.get_node("%Rows").find_children("*","GridContainer",true,false)
	check(groups.size() == 2 and groups[0].get_child_count() == 1 and groups[1].get_child_count() == 1,"政府直属与企业下属分组")
	groups[1].get_child(0).pressed.emit()
	check(shell.get_active_app_node().subject == "military/shield_escort","通过政府进入企业下属部队")
	shell.go_back()
	page = shell.get_active_app_node()
	check(page.section == "军事力量","返回军事力量")
	grid = page.get_node("%Rows").find_children("*","GridContainer",true,false)[0]
	grid.get_child(0).pressed.emit()
	page = shell.get_active_app_node()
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
	shell._navigate(TabletOpenRequest.new(&"enterprise",&"link",ids[0]))
	var panel := shell.get_active_app_node() as EnterprisePanel
	check(panel.main.has_node("Investments"),"经营概览展示对外投资")
	await _capture("enterprise")
	panel._tab(EnterprisePanel.Section.INVESTMENTS)
	panel.main.get_child(2).pressed.emit()
	check(shell.get_active_app_node().selected == ids[1],"投资行打开有权经营的企业")
	shell.go_back()
	panel = shell.get_active_app_node()
	check(panel.selected == ids[0] and panel.section == EnterprisePanel.Section.INVESTMENTS,"返回上级企业投资页")
	panel._list_all()
	await _capture("companies")
	panel._select_investor(panel._investors.find(&"qiming_civil"))
	# 组合里除两家委托经营企业外还有未委托经营的启明盾卫：它现在也开放股东会，故列表多一行。
	check(panel.main.get_child_count() == 4 and panel._managed_ids.has("qiming_shield"),"政府投资筛选包含间接控制企业与未委托经营参股公司")
	panel._select_investor(panel._investors.find(ids[0]))
	check(panel.main.get_child_count() == 2,"企业投资筛选仅含自身投资")
	panel.main.get_child(1).get_child(0).pressed.emit()
	shell.go_back()
	panel = shell.get_active_app_node()
	check(panel.investor == ids[0],"返回投资列表保留持股主体")
	shell.go_back()
	check(pass_manager(s, StringName(ids[1]), &"lingyin", &"qiming_civil").ok
		and s.enterprise.company(s,ids[1]).manager=="lingyin","间接控股任免")
	gov.leader = old
	check(not OrganizationAccess.new(s).commands(s.military.shield_escort),"卸任后失去护航队指挥权")
	check(not OrganizationAccess.new(s).controls(ids[1]),"卸任且经理不传递表决权")
	check(not s.governance.majority(s,ids[1]),"卸任后治理表决失去来源")
	check(not s.corporate_governance.player_can_instruct(s,&"qiming_civil"),"卸任后政府票不再由玩家代表")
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
	await _government_layout_check()
	_dividend_chain_check()
	done("ORGANIZATION")

func _government_layout_check() -> void:
	var s := WellTestFixtures.multi()
	var id := &"qiming_civil"
	var shell: TabletShell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate()
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	shell._navigate(TabletOpenRequest.new(&"organization",&"link","faction/qiming_civil"))
	var page := shell.get_active_app_node()
	await process_frame
	await _capture("qiming_initial")
	page._select("军事力量")
	await _capture("qiming_forces")
	page._select("行政概况")
	s.governance.region(&"red_iron_belt").holder = id
	s.military[&"patrol"] = MilitaryOrganization.new(&"patrol","边境巡逻队",id,"指挥官",&"xiaohu")
	s.equity.owners["startup"] = {id:10000.0}
	s.equity.owners["stlg"] = {id:6800.0,"float":3200.0}
	s.equity.owners["fund"] = {id:1000.0,"tycoon":9000.0}
	s.equity.invalidate()
	page.refresh()
	var grids := page.get_node("%Rows").find_children("*","GridContainer",true,false)
	check(grids.size() == 3 and grids[0].get_child_count() == 3 and grids[1].get_child_count() == 2
			and grids[2].get_child_count() == 2,"行政概况三列辖区、两列军事与控股企业")
	check(grids[2].get_child(0).tooltip_text.contains("全资") and grids[2].get_child(1).tooltip_text.contains("68.00%"),"全资与直接控股")
	check(page.get_node("%Rows").get_child(-1).get_child(0).text.contains("另有 1 家参股企业"),"参股单独计数")
	await _capture("government_full")
	var rim := GovernanceService.RIM
	var balance := s.governance.government_balance(s,id)
	check(s.governance.force_transfer(s,rim,&"red_iron_mining"),"测试多层控股企业取得治权")
	page.refresh()
	page._toggle_regions()
	grids = page.get_node("%Rows").find_children("*","GridContainer",true,false)
	check(grids.size() == 4 and grids[1].get_child(0).tooltip_text.contains("赤铁矿业"),"间接控制的治权单列实际持有者")
	check(s.governance.government_balance(s,id) == balance,"企业治权不并入政府金库")
	check(not s.governance.can_manage(s,s.governance.region(rim),s.governance.governments[id].leader),"首脑不自动担任企业治权管理人")
	await _capture("qiming_charter")
	s.governance.region(rim).deadline = s.clock.cycle
	page.refresh()
	check(page.get_node("%Rows").find_children("*","GridContainer",true,false).size() == 3,"排除到期企业治权")
	s.governance.region(rim).deadline += 5
	s.equity.owners["stlg"] = {id:5000.0,"float":5000.0}
	s.equity.owners["qiming_shield"] = {id:5000.0,"fund":5000.0}
	s.equity.invalidate()
	page.refresh()
	grids = page.get_node("%Rows").find_children("*","GridContainer",true,false)
	check(grids.size() == 3 and grids[1].get_child(1).tooltip_text.contains("政府直属"),"降至半数移除间接治权与企业部队")
	page.get_node("%Rows").get_child(-1).get_child(1).pressed.emit()
	check(page.section == "政府投资","概况进入完整投资页")
	page.get_node("%Directory").pressed.emit()
	check(shell.get_active_app_node().section == "我的组织","政府返回我的组织")
	shell.queue_free()
	await process_frame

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
