extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var kb := s.knowledge()
	var id := s.current_well().primary_station_id
	var old_key := KnowledgeRef.key("station",id)
	kb.toggle(old_key)
	var market := s.market_for(id)
	var first_operator := s.get_station_operator(id)
	var other := &"red_iron_mining" if first_operator != &"red_iron_mining" else &"qiming_commerce"
	var rev := s.equity.revision
	check(not s.set_operator(id,&"not_a_registered_company") and s.equity.revision == rev
		and market.company_id == first_operator and s.equity.operates[id] == first_operator,"非法市场身份不产生半更新")
	check(s.set_operator(id,other) and s.equity.operates[id] == other and market.company_id == other
		and s.equity.revision == rev+1,"站点经济事实、关联资产和刷新代数一起生效")
	var deed := s.facilities.titles.get(&"forge_station") as FacilityTitle
	check(deed != null and not s.remove_station(&"forge_station") and s.get_station(&"forge_station") != null
		and s.facilities.titles.get(&"forge_station") == deed,"仍有厂房产权的站点不允许直接退役")
	check(s.remove_station(id),"移除旧站")
	check(not kb.can_open(old_key) and not s.markets.has(id) and not s.equity.operates.has(id),"旧词条与旧行情同步失效")
	var new_st := WellStationDef.new()
	new_st.station_id = id
	new_st.display_name = "启明综合空间站"
	check(not s.add_station(s.current_well_id,new_st),"拒绝复用旧 ID")
	new_st.station_id = s.allocate_station_id()
	check(s.add_station(s.current_well_id,new_st),"新同名站")
	var nk := KnowledgeRef.key("station",new_st.station_id)
	check(kb.can_open(nk) and not kb.favorites.has(nk),"收藏不串站")
	s.set_operator(new_st.station_id,&"red_iron_mining")
	check(kb.entry(nk).links.values().has("company/red_iron_mining"),"实时运营方")
	s.set_operator(new_st.station_id,&"qiming_commerce")
	check(not kb.entry("company/red_iron_mining").links.values().has(nk),"旧反向关系消失")
	check(not kb.can_open("company/spv") and kb.search("离岸 SPV").is_empty(),"不可发现隐藏企业")
	s.equity.revealed = true
	check(kb.can_open("company/spv"),"披露生效")
	s.equity.revealed = false
	check(not kb.can_open("company/spv"),"撤销立即生效")
	done("knowledge_dynamic")
