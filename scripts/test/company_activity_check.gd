extends "res://scripts/test/enterprise_checks.gd"

const Activity := preload("res://scripts/rpg/company_activity.gd")

func _run() -> void:
	var s := WellTestFixtures.multi()
	var ids := setup_firms(s)
	var parent: StringName = ids[0]
	var child: StringName = ids[1]
	var rim := GovernanceService.RIM
	s.equity.companies[parent].title = "启明联合运输"
	s.equity.companies[child].title = "外环航运"
	var idle := s.enterprise.register(s,"player","新港运输",0,s.enterprise.quote(s))
	check(idle.ok and Activity.new(s,idle.id).tags.has("Empty"),"未交船的运输公司不推断为货运")
	check(Activity.new(s,&"qiming_shield").tags.has("Military"),"军事组织生成安保标签")
	var activity := Activity.new(s,parent)
	check(activity.tags.has("Freight") and not activity.tags.has("Station"),"货船驻港不等于运营站点")
	var ship := activity.fleet[0]
	var phase := ship.phase
	ship.phase = ConvoyState.Phase.JUMPING
	check(activity.fleet_distribution() == {&"@jump":1},"跃迁不重复计入出发地")
	ship.phase = ConvoyState.Phase.REBUILD
	check(activity.fleet_distribution() == {&"@rebuild":1},"重建单列")
	ship.phase = phase
	check(s.governance.force_transfer(s,rim,child),"企业取得治权")
	s.equity.owners[child] = {parent:6000.0,"xiaohu":4000.0}
	s.equity.invalidate()
	activity = Activity.new(s,parent)
	check(activity.tags.has("Holding") and activity.tags.has("Subsidiary") and activity.direct.is_empty(),"控股公司治权独立标识")
	check(Activity.new(s,child).tags.has("Charter"),"直接持有标签")
	var shell: TabletShell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate()
	shell.setup(s,{"station_id":s.docked_station_id})
	root.add_child(shell)
	shell._navigate(TabletOpenRequest.new(&"enterprise",&"link",parent))
	var panel := shell.get_active_app_node() as EnterprisePanel
	await process_frame
	check(panel.get_node("CompanyTags/Subsidiary").is_visible_in_tree(),"经营页间接治权标签")
	check(s.set_operator(&"qiming_station",parent),"变更站点运营方")
	await process_frame
	await process_frame
	check(panel.get_node("CompanyTags/Station").is_visible_in_tree(),"站点运营动态更新")
	await _capture("business")
	var region := panel.main.find_child("RegionSummary",true,false) as RegionSummary
	check(region != null,"经营页显示控股企业的治权摘要")
	if region:
		region.get_node("%Open").pressed.emit()
		check(shell.active_app_id() == &"governance" and shell.get_active_app_node().well_id == rim,"跳转实际治权区域")
		shell.go_back()
	panel = shell.get_active_app_node()
	for well in ["red_iron_belt","qiming_hub"]:
		check(s.enterprise.buy_ship(s,"player",parent,well,s.enterprise.quote(s)).ok,"跨井交付货船")
	activity = Activity.new(s,parent)
	check(activity.fleet_distribution() == {&"qiming_hub":2,&"red_iron_belt":1},"按实际位置统计三艘货船")
	panel._tab(EnterprisePanel.Section.ASSETS)
	check(panel.main.has_node("FleetDistribution"),"资产页展示货船分布")
	check(panel.main.has_node("OperatedStations"),"运营站点与船体分开展示")
	await _capture("distribution")
	shell._navigate(TabletOpenRequest.new(&"organization",&"link",KnowledgeRef.key("company",parent)))
	var page := shell.get_active_app_node()
	check(page.get_node("CompanyTags/Subsidiary").is_visible_in_tree(),"组织档案复用业务标签")
	await _capture("company_profile")
	check(s.equity.transfer(child,parent,"xiaohu",1000),"降至半数")
	s.market_changed.emit()
	await process_frame
	await process_frame
	check(not page.get_node("CompanyTags/Subsidiary").visible and page.get_node("CompanyTags/Investment").visible,"失控后仅保留参股")
	s.governance.region(rim).deadline = s.economy.cycle
	check(Activity.new(s,child).direct.is_empty(),"到期治权不计入现有业务")
	shell.queue_free()
	await process_frame
	done("COMPANY_ACTIVITY")

func _capture(label: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await create_timer(0.35).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://.godot/"+label+".png")
