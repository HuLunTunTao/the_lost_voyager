extends "res://scripts/test/enterprise_checks.gd"

const _Scope := preload("res://scripts/entity/battle_scope.gd")

## 从当前前景宿主查询受管商船的真实持久实体（按 entity_id=ConvoyState.id），不再依赖旧 ConvoyTraffic.live。
func _host_convoy(ground: GravityWellGround, id: StringName) -> Ship:
	if ground == null or not is_instance_valid(ground):
		return null
	var host: Variant = ground.battle_host()
	if host == null:
		return null
	for item in host.ships():
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == id:
			return ship
	return null

func _run() -> void:
	var s := UniverseState.create_new(47,false)
	var ids := setup_firms(s)
	fixture(s)
	var fleet := s.economy.fleet
	var c: ConvoyState = s.enterprise.assets(s,ids[0])[0]
	var before := s.ledger.cash(c.company)
	s.advance_time(12)
	var qty := c.quantity
	var cost := c.cost
	var target := s.market_for(c.destination_station)
	check(qty>0 and s.ledger.cash(c.company)==before-cost-30,"出港资金")
	c.physical = true
	s.advance_time(13)
	check(c.phase==ConvoyState.Phase.OUTBOUND,"前后台重复")
	fleet.arrive(s,c,c.trip)
	s.advance_time(6)
	fleet.arrive(s,c,c.trip,ConvoyState.Phase.OUTBOUND)
	check(c.phase==ConvoyState.Phase.INBOUND,"错误阶段")
	var sale: int = target.preview_trade(c.commodity,qty,false).total
	var stock := target.stock_of(c.commodity)
	fleet.arrive(s,c,c.trip)
	fleet.arrive(s,c,c.trip)
	check(s.ledger.cash(c.company)==before-cost-30+sale and target.stock_of(c.commodity)==stock+qty,"到港结算")
	fixture(s)
	fleet.dispatch(s,c)
	check(c.airborne(),"重新派单")
	s.ledger.external(c.company,-s.ledger.cash(c.company),"测试耗尽")
	fleet.destroy(s,c,c.trip)
	fleet.destroy(s,c,c.trip)
	var co: CompanyState = s.equity.companies[c.company]
	check(c.waiting_repair and co.stats.loss==1 and c.history.size()==2,"待修")
	var loss := co.realized
	s.ledger.external(c.company,400,"测试补资")
	s.advance_time(2)
	check(not c.waiting_repair and co.realized==loss-400 and s.ledger.cash(c.company)==0,"重建费")
	s.advance_time(60)
	check(c.phase==ConvoyState.Phase.DOCKED and c.status=="缺周转金","无钱不能开船")
	var spare := UniverseState.create_new()
	fixture(spare)
	for key in spare.commodities:
		spare.market_for("qiming_station").entries[key].stock = 0
	var empty: ConvoyState = spare.economy.fleet.ships.express1
	spare.economy.fleet.dispatch(spare,empty)
	check(empty.quantity==0 and empty.airborne(),"空载调度")
	spare.economy.fleet.arrive(spare,empty,empty.trip)
	spare.advance_time(6)
	spare.economy.fleet.arrive(spare,empty,empty.trip)
	check(spare.ledger.cash("xiaohu")==1900 and empty.history[0].net==-30,"空载发薪")
	_digest()
	await _physical()
	done("rpg_company_trade")

func _digest() -> void:
	var s := UniverseState.create_new()
	s.feed.record_delivery(EconomyEvent.new(&"delivery", &"stlg", 70, "第 1 趟"), {"qty":6,"sale":710})
	s.feed.record_delivery(EconomyEvent.new(&"delivery", &"stlg", -10, "第 2 趟"), {"qty":8,"sale":410})
	s.feed.record_delivery(EconomyEvent.new(&"delivery", &"red_iron_mining", 30, "其他企业"), {"qty":6,"sale":450})
	check(not s.news_feed[0].has("voyages"),"未结束就发简报")
	s.advance_time(12.0)
	var posts := s.news_feed.filter(func(row): return row.has("voyages") and row.company == &"stlg")
	check(posts.size()==1 and posts[0].amount==60 and posts[0].voyages==2 and posts[0].quantity==14 and posts[0].sales==1120,"企业简报未汇总")
	s.advance_time(12.0)
	var after := s.news_feed.filter(func(row): return row.has("voyages"))
	check(after.size()==2,"简报重复发布或混入别家企业")

func _physical() -> void:
	RpgSession.start_new_session()
	for i in 6:
		await process_frame
	var s := RpgSession.state
	var ids := setup_firms(s)
	fixture(s)
	s.advance_time(12.0)
	var ship: ConvoyState = s.enterprise.assets(s,ids[0])[0]
	var trip := ship.trip
	RpgSession.undock_to_well()
	for i in 7:
		await process_frame
	var ground := current_scene as GravityWellGround
	var node: Ship = null
	var info: Dictionary = {}
	# 真实世界权威推进出港：在宿主中按持久 ID 找到真实商船实体（不再由旧 ConvoyTraffic.live 装饰船体承载）。
	for frame in 900:
		info = s.world.ship_info_for("convoy:%s" % String(ship.id))
		node = _host_convoy(ground, ship.id)
		if node != null and String(info.get("location", "")) == "flying":
			break
		s.advance_time(1.0 / 60.0)
		await process_frame
	check(node != null and ship.physical and String(info.get("location", "")) == "flying"
		and int(info.get("well", 0)) == s.world.well_native_id(&"qiming_hub"), "出港物化")
	if node == null:
		return
	check(_Scope.entity_id_of(node) == ship.id and StringName(node.get_meta(&"battle_role", &"")) == &"convoy"
		and node.get_parent() == ground.battle_host().entities_root, "持久实体键/角色错误")
	RpgSession.dock_station("qiming_station")
	for i in 7:
		await process_frame
	check(ship.trip == trip and ship.history.is_empty() and ship.phase == ConvoyState.Phase.OUTBOUND, "卸载不结算")
	RpgSession.undock_to_well()
	for i in 7:
		await process_frame
	ground = current_scene as GravityWellGround
	node = _host_convoy(ground, ship.id)
	info = s.world.ship_info_for("convoy:%s" % String(ship.id))
	check(ship.trip == trip and ship.phase == ConvoyState.Phase.OUTBOUND
		and (node != null or String(info.get("location", "")) == "transit"), "重入")
	# 真实推进至出港跃迁（OUTBOUND → JUMPING），航次未结算。
	for frame in 1800:
		if ship.phase == ConvoyState.Phase.JUMPING:
			break
		s.advance_time(1.0 / 60.0)
		await process_frame
	check(ship.phase == ConvoyState.Phase.JUMPING and ship.history.is_empty() and ship.trip == trip, "物化出港")
	# 真实跨井航行/抵达/靠泊结算（由原生事件驱动，不再手工把船移到航点触发旧 _traffic._process）。
	var dest: StringName = ship.destination
	var deadline := 0
	while ship.trip == trip and ship.history.is_empty() and deadline < 7200:
		s.advance_time(1.0 / 60.0)
		deadline += 1
	check(ship.phase == ConvoyState.Phase.DOCKED and ship.history.size() == 1 and ship.history[0].sale > 0
		and ship.well == dest, "物化结算")
	# 真实跨井航行耗时随物理航程变化：推进完整一个周期，保证交付进入下一次周期简报。
	s.advance_time(12.0)
	var posts := s.news_feed.filter(func(row): return row.has("voyages") and row.company == ship.company)
	check(posts.size() == 1 and posts[0].amount == ship.history[0].net, "真实交付未进周期简报")
