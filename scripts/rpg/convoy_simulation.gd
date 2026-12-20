class_name ConvoySimulation
extends RefCounted

var ships: Dictionary = {}

func add(s: UniverseState, id: StringName, title: String, company: StringName, home: StringName, capacity: int) -> void:
	var c := ConvoyState.new()
	c.id = id
	c.company = company
	c.title = title
	c.capacity = capacity
	c.well = home
	ships[id] = c
	s.equity.operates[id] = company
	s.equity.invalidate()

func _decision_context(s: UniverseState, co: CompanyState, decision: String = "经理决定") -> Dictionary:
	if co != null and co.managed and not co.manager.is_empty():
		return s.actor_context(co.manager, decision, "经理")
	return s.actor_context("", "系统自动结算")

func dispatch(s: UniverseState, c: ConvoyState) -> void:
	var market := FreightRoutes.market_at(s, c.well)
	if not market:
		return
	if c.phase != ConvoyState.Phase.DOCKED or c.ready_cycle > s.clock.cycle:
		return
	var co: CompanyState = s.equity.companies[c.company]
	if co.managed and co.manager.is_empty():
		c.status = "经理缺位"
		return
	var cash := s.ledger.cash(c.company)
	var risk := int(EnterpriseService.RISKS[co.policy])
	var route := {}
	if c.planned_destination != &"":
		route = FreightRoutes.best(s, c.well, c.capacity, cash, risk, false, c.planned_destination)
		c.planned_destination = &""
	if route.is_empty():
		route = FreightRoutes.best(s, c.well, c.capacity, cash, risk)
	if route.is_empty():
		var high := EnterpriseService.FARE
		for dest in s.wells[c.well].connected_wells:
			var onward := FreightRoutes.best(s, dest, c.capacity, cash - EnterpriseService.FARE, risk)
			if not onward.is_empty() and onward.score > high:
				high = onward.score
				route = {"dest":dest, "qty":0, "cost":0, "cid":&""}
	if route.is_empty():
		c.status = "缺周转金" if cash < EnterpriseService.FARE or not FreightRoutes.best(s, c.well, c.capacity, AccountLedger.LIMIT, risk).is_empty() else "无盈利航线"
		return
	var ref := "%s/%d" % [c.id, c.trip + 1]
	var decision := _decision_context(s, co)
	var rows := [[c.company, "escrow", EnterpriseService.FARE, "航费托管", ref]]
	var contexts := [decision]
	if route.qty > 0:
		if market.preview_trade(route.cid, route.qty, true).total != route.cost:
			return
		rows.append([c.company, "sys:" + str(market.station_id), route.cost, "采购", ref])
		contexts.append(decision)
	if not s.ledger.batch(rows, "", contexts):
		c.status = "扣款失败"
		return
	c.destination = route.dest
	c.commodity = route.cid
	c.quantity = route.qty
	c.forecast = {"gross":route.get("gross",0),"tax":route.get("tax",0)} if c.quantity > 0 else {}
	c.cost = market.execute_buy(c.commodity, c.quantity) if c.quantity else 0
	c.origin = c.well
	c.fee = EnterpriseService.FARE
	c.trip_captain = c.captain
	c.status = "航行中"
	co.status = "运输"
	c.phase = ConvoyState.Phase.OUTBOUND
	c.remaining = ConvoyState.LEG
	c.trip += 1
	c.attacked = false
	c.targeted = false
	if c.id == &"trial" and c.quantity > 0:
		s.feed.post(s, EconomyEvent.new(&"venture", c.company, 0, "请求护航 · " + c.route(s)))

func step(s: UniverseState, rng: RandomNumberGenerator) -> void:
	for c: ConvoyState in ships.values():
		if c.physical or c.phase == ConvoyState.Phase.DOCKED:
			continue
		if c.location.is_finite():
			# 离井后恢复后台推进；下次物化以剩余航程重建位置。
			c.location = Vector2.INF
			c.velocity = Vector2.ZERO
		c.remaining -= 1.0
		if c.phase == ConvoyState.Phase.REBUILD:
			if c.waiting_repair:
				_repair(s, c)
				continue
			if c.remaining <= 0:
				c.hp = ConvoyState.HP
				c.status = "缺周转金" if s.ledger.cash(c.company) < EnterpriseService.FARE else "待派单"
				c.phase = ConvoyState.Phase.DOCKED
		elif c.phase == ConvoyState.Phase.JUMPING:
			if c.remaining <= 0:
				c.well = c.destination
				c.phase = ConvoyState.Phase.INBOUND
				c.remaining = ConvoyState.LEG
		elif c.remaining <= 0:
			var risk := float(maxi(0, s.get_well_danger(c.well))) * 0.055
			if rng.randf() < risk:
				destroy(s, c, c.trip)
			else:
				arrive(s, c, c.trip)

func _release(c: ConvoyState) -> void:
	c.physical = false
	c.location = Vector2.INF
	c.velocity = Vector2.ZERO

func _repair(s: UniverseState, c: ConvoyState) -> bool:
	var co: CompanyState = s.equity.companies[c.company]
	if (co.managed and co.manager.is_empty()) or not s.ledger.external(c.company, -EnterpriseService.REPAIR, "重建", "%s/%d" % [c.id,c.trip], _decision_context(s, co)):
		c.waiting_repair = true
		c.status = "待修 · 需 400 Cr 或任命经理"
		c.remaining = 0.0
		return false
	c.waiting_repair = false
	c.remaining = 60.0
	c.status = "重建中"
	co.realized -= EnterpriseService.REPAIR
	if not c.history.is_empty() and c.history.front().trip == c.trip and c.history.front().loss:
		c.history.front().repair = EnterpriseService.REPAIR
		c.history.front().net -= EnterpriseService.REPAIR
	return true

func _settle(s: UniverseState, c: ConvoyState, lost: bool) -> bool:
	var co: CompanyState = s.equity.companies[c.company]
	var market := s.market_for(s.wells[c.well].station_id)
	var ref := "%s/%d" % [c.id, c.trip]
	var sale := 0
	var receipt: RegionalSaleQuote
	var wage := 0
	var rows := []
	var contexts := []
	var decision := _decision_context(s, co)
	if not lost and c.quantity > 0 and not market:
		c.status = "泊位不可用"
		return false
	if not lost and c.quantity > 0:
		var gross: int = market.preview_trade(c.commodity,c.quantity,false).total
		receipt = s.governance.quote_sale(s,c.well,gross)
		if not receipt.ok or not market.has_commodity(c.commodity):
			c.status = "结算失败"
			return false
		sale = receipt.net
		s.governance.append_payment(rows,receipt,market.station_id,c.company,ref,"售货",s,decision,contexts)
		if not c.trip_captain.is_empty() and c.fee > 0:
			wage = EnterpriseService.WAGE
			rows.append(["escrow", c.trip_captain, wage, "船长工资", ref])
			contexts.append(decision)
	if c.fee > wage:
		rows.append(["escrow", "sys:运营", c.fee - wage, "运营费", ref])
		contexts.append(decision)
	if not s.ledger.batch(rows, "", contexts):
		c.status = "结算失败"
		return false
	_release(c)
	var result := sale - c.cost - c.fee
	co.realized += result
	co.stats.wages += wage
	var repair := 0
	if lost:
		c.phase = ConvoyState.Phase.REBUILD
		c.hp = 0
		co.stats.loss += 1
		if _repair(s, c):
			repair = EnterpriseService.REPAIR
	else:
		c.phase = ConvoyState.Phase.DOCKED
		c.hp = ConvoyState.HP
		c.status = "待派单"
		if receipt:
			market.execute_sell(c.commodity, c.quantity)
			s.governance.record_sale(s,receipt,c.quantity,true)
			co.stats.sales += c.quantity
			co.stats.deliveries += 1
			co.stats.last_sale = s.clock.cycle
		else:
			co.stats.empty += 1
	if c.quantity > 0:
		co.completed.push_front(result - repair)
		co.completed.resize(mini(3, co.completed.size()))
	c.history.push_front({"trip":c.trip,"from":c.origin,"to":c.destination,"item":c.commodity,
		"qty":c.quantity,"cost":c.cost,"fee":c.fee,"sale":sale,"loss":lost,"net":result-repair,
		"repair":repair,"wage":wage,"captain":c.trip_captain,
		"forecast":c.forecast, "receipt":receipt.snapshot() if receipt else {}})
	if c.history.size() > 20:
		c.history.pop_back()
	c.quantity = 0
	c.forecast = {}
	c.cost = 0
	c.fee = 0
	c.trip_captain = ""
	return true

func arrive(s: UniverseState, c: ConvoyState, trip: int, phase: int = -1) -> void:
	if trip != c.trip or not c.airborne() or (phase != -1 and phase != c.phase):
		return
	if c.phase == ConvoyState.Phase.OUTBOUND:
		_release(c)
		c.phase = ConvoyState.Phase.JUMPING
		c.remaining = ConvoyState.JUMP_SECONDS
		return
	if not _settle(s, c, false):
		return
	var row: Dictionary = c.history.front()
	if row.qty > 0:
		s.record_event(EconomyEvent.new(&"delivery", c.company, row.net, "%s 抵达%s · 损益 %+d Cr" % [c.title, s.wells[c.well].display_name, row.net], c.id))
	if c.captain == "xiaohu":
		s.enterprise.consider(s)
	s.market_changed.emit()

func destroy(s: UniverseState, c: ConvoyState, trip: int, phase: int = -1) -> int:
	if trip != c.trip or not c.airborne() or (phase != -1 and phase != c.phase):
		return 0
	var loot := 0
	if c.targeted and c.physical and c.quantity > 0:
		var volume: int = s.commodities[c.commodity].cargo_volume
		loot = mini(c.quantity / 2, s.free_cargo() / maxi(1, volume))
	if not _settle(s, c, true):
		return 0
	if loot > 0:
		s.salvage(c.commodity, loot)
	var row: Dictionary = c.history.front()
	var event := EconomyEvent.new(&"loss", c.company, row.net, "%s 在%s被毁 · 本次损失 %d Cr" % [c.title, s.wells[c.well].display_name, -row.net], c.id)
	s.record_event(event)
	return loot
