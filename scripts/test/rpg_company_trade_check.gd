extends "res://scripts/test/enterprise_checks.gd"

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
	var target := s.market_for(s.wells[c.destination].station_id)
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
	# 启明港共用接驳口，前船驶离后才会放行同批的下一艘。
	for frame in 600:
		if ground._traffic.live.has(ship.id):
			break
		await physics_frame
	check(ground._traffic.live.has(ship.id) and ship.physical,"出港物化")
	if not ground._traffic.live.has(ship.id):
		return
	var node: Ship = ground._traffic.live[ship.id]
	check(node.get_node("Manifest").text.contains(ship.title),"新船挂牌")
	RpgSession.dock_station("qiming_station")
	for i in 7:
		await process_frame
	check(not ship.physical and ship.trip==trip,"卸载不结算")
	RpgSession.undock_to_well()
	for i in 7:
		await process_frame
	ground = current_scene as GravityWellGround
	check(ship.physical and ship.trip==trip and ground._traffic.live.has(ship.id),"重入")
	node = ground._traffic.live[ship.id]
	node.position = node.get_node("Pilot").waypoint
	ground._traffic._process(0.0)
	check(ship.phase==ConvoyState.Phase.JUMPING and ship.history.is_empty(),"物化出港")
	s.advance_time(6.0)
	RpgSession.enter_gravity_well(ship.destination)
	for i in 7:
		await process_frame
	ground = current_scene as GravityWellGround
	check(ground._traffic.live.has(ship.id) and ship.trip==trip,"跨井同一航次")
	node = ground._traffic.live[ship.id]
	node.position = node.get_node("Pilot").waypoint
	ground._traffic._process(0.0)
	check(ship.phase==ConvoyState.Phase.DOCKED and ship.history.size()==1 and ship.history[0].sale>0,"物化结算")
	s.advance_time(6.0)
	var posts := s.news_feed.filter(func(row): return row.has("voyages") and row.company == ship.company)
	check(posts.size()==1 and posts[0].amount==ship.history[0].net,"真实交付未进周期简报")
