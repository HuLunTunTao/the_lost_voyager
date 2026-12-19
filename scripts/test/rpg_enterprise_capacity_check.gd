extends "res://scripts/test/enterprise_checks.gd"

class MeteredMarket extends StationMarketState:
	var meter: Dictionary

	func buy_price_at_stock(cid: StringName, stock: int) -> int:
		meter.reads += 1
		return super.buy_price_at_stock(cid, stock)

	func sell_price_at_stock(cid: StringName, stock: int) -> int:
		meter.reads += 1
		return super.sell_price_at_stock(cid, stock)

func _run() -> void:
	_authorization_and_selectors()
	_real_expansion()
	_capital_and_revalidation()
	_many_wells()
	done("rpg_enterprise_capacity")

func _world(count: int, meter: Dictionary = {}) -> UniverseState:
	var s := UniverseState.create_new()
	for original: GravityWellDef in s.wells.values():
		original.connected_wells.clear()
	for i in count:
		var well := GravityWellDef.new()
		well.well_id = _well(i)
		well.display_name = "测试井 %d" % i
		well.map_position = Vector2(i * 480.0, 12.0)
		well.install_default_gate()
		var other := i + 1 if i % 2 == 0 else i - 1
		if other < count:
			well.connected_wells.append(_well(other))
		var station := WellStationDef.new()
		station.station_id = StringName("cap_station_%d" % i)
		station.display_name = "测试港 %d" % i
		well.stations.append(station)
		well.primary_station_id = station.station_id
		s.wells[well.well_id] = well
		var market: StationMarketState
		if not meter.is_empty():
			var metered := MeteredMarket.new()
			metered.meter = meter
			market = metered
		else:
			market = StationMarketState.new()
		market.station_id = station.station_id
		market.station_name = station.display_name
		market.company_id = &"qiming_commerce"
		s.markets[station.station_id] = market
	check(s.reindex_world().is_empty(), "合成重力井索引")
	for i in count:
		_price(s, i, i % 2 == 0)
	return s

func _well(i: int) -> StringName:
	return StringName("cap_well_%03d" % i)

func _price(s: UniverseState, i: int, source: bool, base := 100, reverse := false) -> void:
	var m := FreightRoutes.market_at(s, _well(i))
	m.configure_entry(&"compute_chip", base, 70 if source else 1, 18, 0.6 if source else 1.8)
	m.configure_entry(&"red_iron_ore", base, 70 if reverse and not source else 1, 18, 0.6 if reverse and not source else 1.8)

func _firm(s: UniverseState, name_text: String, manager := "ajiu", capital := 6000, expand := true) -> String:
	s.credits = capital + EnterpriseService.FEE
	var service := s.enterprise
	var result := service.register(s, "player", name_text, capital, service.quote(s))
	check(result.ok, "企业注册")
	var id: String = result.id
	check(service.policy(s, "player", id, 2, expand).ok, "设置扩张授权")
	if manager != "player":
		check(pass_manager(s, StringName(id), StringName(manager)).ok, "委托经理")
	return id

func _authorization_and_selectors() -> void:
	var s := _world(2)
	var svc := s.enterprise
	var id := _firm(s, "禁止扩张", "ajiu", 6000, false)
	var cash := s.ledger.cash(id)
	s.advance_economy(12.0)
	check(svc.assets(s, id).is_empty() and s.ledger.cash(id) == cash, "禁扩张不得自动购首船")
	check(pass_manager(s, StringName(id), &"player").ok, "撤回委托")
	check(svc.buy_ship(s, "player", id, _well(0), svc.quote(s)).ok, "未授权自动扩张不应阻止手动购船")
	check(svc.can_deliver_to(s, _well(0)) and not svc.can_deliver_to(s,&"missing"), "交付井必须存在且有主站市场")
	var station: WellStationDef = s.wells[_well(0)].primary()
	station.dockable = false
	check(not svc.can_deliver_to(s, _well(0)) and s.market_for(station.station_id) != null,
		"有市场但关闭接驳的主站不合格")
	check(not svc.buy_ship(s, "player", id, _well(0), svc.quote(s)).ok and svc.assets(s,id).size()==1,
		"不能绕过选择器向不可接驳的主站下单")
	station.dockable = true
	s.wells[_well(0)].primary_station_id = &""
	check(not svc.can_deliver_to(s, _well(0)), "二级市场不能充作企业主站")
	check(not svc.buy_ship(s, "player", id, _well(0), svc.quote(s)).ok, "执行时必须再次校验井")
	var p := PersonState.new("fixture_manager", "测试经理", 50)
	s.people[p.id] = p
	check(not svc.manager_roster(s).has(p.id) and not pass_manager(s, StringName(id), StringName(p.id)).ok,"非经理角色")
	p.can_manage_enterprise = true
	check(svc.manager_roster(s).has(p.id) and svc.manager_roster(s).has("bailu") and not svc.manager_roster(s).has("player"), "选择器应包含数据角色而非固定候选列表")
	check(pass_manager(s, StringName(id), StringName(p.id)).ok,"真正可委任的候选数据可进入经理岗位")
	check(not pass_manager(s, StringName(id), &"missing").ok, "不存在的候选人")

func _real_trip(s: UniverseState, ship: ConvoyState) -> void:
	var fleet := s.economy.fleet
	fleet.dispatch(s, ship)
	check(ship.phase == ConvoyState.Phase.OUTBOUND and ship.quantity >= 6, "真实发货")
	if ship.phase != ConvoyState.Phase.OUTBOUND:
		return
	fleet.arrive(s, ship, ship.trip, ConvoyState.Phase.OUTBOUND)
	for i in 6:
		fleet.step(s, s.economy.rng)
	fleet.arrive(s, ship, ship.trip, ConvoyState.Phase.INBOUND)
	check(ship.phase == ConvoyState.Phase.DOCKED and ship.history[0].net > 0, "真实交付且正利润")

func _real_expansion() -> void:
	var s := _world(4)
	var service := s.enterprise
	var id := _firm(s,"需真实三趟","player")
	check(service.buy_ship(s,"player",id,_well(0),service.quote(s)).ok, "首船")
	check(pass_manager(s, StringName(id), &"ajiu").ok, "三趟前委托")
	var co := service.company(s,id)
	var ship := service.assets(s,id)[0]
	s.economy.cycle = 1
	for i in 3:
		_price(s,0,true,100,true)
		_price(s,1,false,100,true)
		_real_trip(s,ship)
		if i < 2:
			service.review(s)
			check(service.assets(s,id).size()==1,"未满三趟不扩张")
	check(co.completed.size() == 3 and co.completed.min() > 0 and ship.history.size() == 3,"最近三趟来自已结算航运")
	# 另家公司占据便宜正向航线，排除该航线；反向市场没有任何货源。
	_price(s,0,true)
	_price(s,1,false)
	s.economy.fleet.add(s,&"fixture_busy","占线测试",&"stlg",_well(0),8)
	var busy: ConvoyState = s.economy.fleet.ships.fixture_busy
	s.economy.fleet.dispatch(s,busy)
	check(busy.quantity>=6 and busy.destination==_well(1),"占线来自另一家正在发货的企业")
	_price(s,2,true)
	_price(s,3,false)
	ship.waiting_repair = true
	ship.phase = ConvoyState.Phase.REBUILD
	service.review(s)
	check(service.assets(s,id).size()==1,"尚有修理负债不得扩张")
	ship.waiting_repair = false
	ship.phase = ConvoyState.Phase.DOCKED
	var before := s.ledger.cash(id)
	service.review(s)
	var assets := service.assets(s,id)
	check(assets.size()==2 and assets.back().well==_well(2) and assets.back().planned_destination==_well(3),"应扩往未服务的盈利航线")
	check(s.ledger.cash(id) <= before - EnterpriseService.PRICE,"企业出资购船")
	service.review(s)
	check(service.assets(s,id).size()==2,"同周期禁止第二次扩张")
	s.economy.cycle += 1
	service.review(s)
	check(service.assets(s,id).size()==2,"不得重复预订等待派单的航线")
	var new_ship: ConvoyState = assets.back()
	s.economy.fleet.dispatch(s,new_ship)
	check(new_ship.destination==_well(3) and new_ship.quantity>=6,"新船应服从实际选择的有向航线")

func _capital_and_revalidation() -> void:
	var s := _world(4)
	var svc := s.enterprise
	var id := _firm(s, "需预留真实周转金", "ajiu", 2200)
	s.economy.fleet.add(s,&"fixture_cheapest","占线",&"stlg",_well(0),8)
	var busy: ConvoyState = s.economy.fleet.ships.fixture_cheapest
	s.economy.fleet.dispatch(s,busy)
	_price(s,2,true,600)
	_price(s,3,false,600)
	var was := s.ledger.cash(id)
	svc.review(s)
	check(svc.assets(s,id).is_empty() and s.ledger.cash(id)==was, "候选航线采购款高于通用最低周转金；不能硬买")
	s.ledger.external(id,5000,"测试额外资金",id)
	svc.review(s)
	var assets := svc.assets(s,id)
	check(assets.size()==1 and assets[0].well == _well(2), "资金足后才能购买")
	var market := FreightRoutes.market_at(s, _well(2))
	market.entries[&"compute_chip"].stock = 0
	s.economy.cycle += 1
	var before := s.ledger.cash(id)
	s.economy.fleet.dispatch(s, assets[0])
	check(assets[0].phase == ConvoyState.Phase.DOCKED and assets[0].planned_destination == &"" and s.ledger.cash(id)==before, "预约不是承诺，库存变化后不得以陈旧报价开船")
	# 下次审议须实时取值，不能保留上次周期的全域候选列表。
	var second := _firm(s,"下一周期检查","lingyin",6000)
	svc.review(s)
	check(svc.assets(s,second).is_empty(),"第二次经理审议不得缓存消失的航线")

func _scale_run(company_count: int) -> Dictionary:
	var meter := {"reads":0}
	var s := _world(212,meter)
	var ids := []
	for i in company_count:
		var manager := PersonState.new("fixture_%03d" % i, "测试经理 %d" % i, 85)
		manager.can_manage_enterprise = true
		s.people[manager.id] = manager
		ids.append(_firm(s,"测试企业 %d" % i,manager.id))
	meter.reads = 0
	var start := Time.get_ticks_usec()
	s.enterprise.review(s)
	var elapsed := Time.get_ticks_usec() - start
	var routes := []
	for id in ids:
		var owned := s.enterprise.assets(s,id)
		check(owned.size()==1,"有充分未服务航线时可购首船")
		if not owned.is_empty():
			routes.append(FreightRoutes.lane_key(owned[0].well,owned[0].planned_destination))
	var unique := {}
	for key in routes:
		unique[key] = true
	check(routes.size()==company_count and routes.size()==unique.size(),"同周期不同企业不抢同一条航线")
	return {"reads":meter.reads,"duration_us":elapsed,"routes":routes}

func _many_wells() -> void:
	var one := _scale_run(1)
	var many := _scale_run(24)
	var rerun := _scale_run(24)
	check(one.reads > 0 and one.reads == many.reads and many.reads == rerun.reads,"同方针只扫描一次，与企业数无关")
	check(many.reads <= 212 * 2 * 2 * EnterpriseService.CAP and many.routes == rerun.routes, "报价读取有界、匹配稳定")
	print("rpg_enterprise_capacity measured reads 1/24 firms: ",one.reads," / ",many.reads,
		"; 212 markets, 212 directed edges, wall us: ",one.duration_us," / ",many.duration_us)
