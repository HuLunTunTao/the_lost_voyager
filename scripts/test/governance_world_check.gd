extends "res://scripts/test/governance_test_kit.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var gst := s.governance
	check(gst.regions.size()==8 and gst.governments.size()==2,"初始八井归属")
	for pair in [[&"qiming_hub",400],[&"twin_tide",200],[&"red_iron_belt",300],[&"amber_forge",500],[&"shattered_rim",100],
		[&"mirror_sea",300],[&"ever_summer",200],[&"ember_gate",500]]:
		check(gst.basis_points(pair[0])==pair[1] and s.get_controlling_faction(pair[0])!=null,"归属与税率")
	check(gst.government_balance(s,&"qiming_civil")==4*gst.OPENING_CASH+CivilianSupply.PILOT_APPROPRIATION,"启明四井财政汇总（含单列港务试点款）")
	check(s.get_station_operator(&"tide_port")==s.get_station_operator(&"qiming_station"),"经营与归属独立")
	check(s.knowledge().entry("faction/qiming_civil").links.values().has("well/twin_tide"),"资料反向索引")
	var extra := GravityWellDef.new()
	extra.well_id = &"fixture_empty"
	s.wells[extra.well_id] = extra
	check(gst.quote_sale(s,extra.well_id,1200).net==1200 and not gst.quote_sale(s,&"not_a_well",1200).ok,"未配置井免税、未知井失败")
	var previous := s.get_station_operator(&"shattered_outpost")
	var original := gst.treasury_balance(s,&"shattered_rim")
	check(s.set_control(&"shattered_rim",&"iron_civil"),"受控移交")
	check(s.knowledge().entry("faction/iron_civil").links.values().has("well/shattered_rim"),"新主体反向链接")
	check(not s.knowledge().entry("company/shattered_freeport").links.has("管理区域|well/shattered_rim"),"无旧主体反向链接")
	s.current_well_id=&"twin_tide"
	s.current_well_id=&"shattered_rim"
	check(s.get_controlling_faction(s.current_well_id).id==&"iron_civil" and s.get_station_operator(&"shattered_outpost")==previous,"跨井保留、主站经营不变")
	check(gst.treasury_balance(s,&"shattered_rim")==original,"财政不随持有人变化")
	check(UniverseState.create_new().get_controlling_faction(&"shattered_rim").id==&"shattered_freeport","新局恢复初始授权")
	done("governance_world")
