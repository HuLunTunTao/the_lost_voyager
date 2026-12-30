class_name ConvoySimulation
extends RefCounted

var ships: Dictionary = {}

func add(s: UniverseState, id: StringName, title: String, company: StringName, home: StringName, capacity: int, home_station: StringName = &"") -> void:
	var c := ConvoyState.new()
	c.id = id
	c.company = company
	c.title = title
	c.capacity = capacity
	c.well = home
	var main := FreightRoutes.market_at(s,home)
	c.station = home_station if home_station != &"" else (main.station_id if main else &"")
	ships[id] = c
	s.equity.operates[id] = company
	s.equity.invalidate()

func _decision_context(s: UniverseState, co: CompanyState, decision: String = "经理决定") -> Dictionary:
	if co != null and co.managed and not co.manager.is_empty():
		return s.actor_context(co.manager, decision, "经理")
	return s.actor_context("", "系统自动结算")

func dispatch(s: UniverseState, c: ConvoyState, reserved: Variant = null) -> void:
	if c.phase != ConvoyState.Phase.DOCKED or c.ready_cycle > s.clock.cycle or s.civil_ops.excluded(c.id):
		return
	var market := s.market_for(c.station)
	if not market or not s.get_station(c.station).dockable or s.station_well(c.station) != c.well:
		market = FreightRoutes.market_at(s,c.well)
	if not market:
		return
	c.station = market.station_id
	var co: CompanyState = s.equity.companies[c.company]
	if co.managed and co.manager.is_empty():
		c.status = "经理缺位"
		return
	var cash := s.ledger.cash(c.company)
	var risk := int(EnterpriseService.RISKS[co.policy])
	var route := {}
	var reservations: Variant = reserved
	var planned := not c.planned_destination.is_empty()
	var same_well_order := planned and c.planned_destination == c.well
	if same_well_order:
		var target := c.planned_station
		c.planned_destination = &""
		c.planned_station = &""
		if target.is_empty() or target == c.station:
			c.status = "待派单"
			return
		var berth := s.station_in(c.well,target)
		if cash <= EnterpriseService.FARE:
			c.status = "缺周转金"
			return
		if not berth or not berth.dockable or not s.market_for(target) or not s.civil_ops.permits_berth(s,c.company,target):
			c.status = "目的泊位不可用"
			return
		# 同井转泊只付一次航费，不产生跨井贸易、采购或销售。
		route = {"dest":c.well,"from_station":c.station,"to_station":target,"qty":0,"cost":0,"cid":&""}
	elif planned:
		if reservations == null:
			reservations = FreightRoutes.material_reservations(s)
		route = FreightRoutes.best(s,c.well,c.capacity,cash,risk,false,c.planned_destination,c.station,c.planned_station,c.company,reservations)
		c.planned_destination = &""
		c.planned_station = &""
	if route.is_empty() and not same_well_order:
		if reservations == null:
			reservations = FreightRoutes.material_reservations(s)
		route = FreightRoutes.best(s,c.well,c.capacity,cash,risk,false,&"",c.station,&"",c.company,reservations)
	# 显式既有航次优先；现有公共采购比日常通勤优先。
	if not planned and String(route.get("contract","")).is_empty() and CivilianOreLift.entitled(s,c,co):
		var feeder_offer: Dictionary = CivilianOreLift.propose(s,c,co).leg
		if not feeder_offer.is_empty(): route = feeder_offer
	if route.is_empty():
		var high := EnterpriseService.FARE
		if reservations == null:
			reservations = FreightRoutes.material_reservations(s)
		# 从真实装货站空载前往下一井的下一条盈利航线起点。
		for dest in s.wells[c.well].connected_wells:
			var onward := FreightRoutes.best(s,dest,c.capacity,cash-EnterpriseService.FARE,risk,false,&"",&"",&"",c.company,reservations)
			if not onward.is_empty() and onward.score > high:
				high = onward.score
				route = {"dest":dest,"from_station":c.station,"to_station":onward.from_station,"qty":0,"cost":0,"cid":&""}
	if route.is_empty():
		if reservations == null:
			reservations = FreightRoutes.material_reservations(s)
		c.status = "缺周转金" if cash < EnterpriseService.FARE or not FreightRoutes.best(s,c.well,c.capacity,AccountLedger.LIMIT,risk,false,&"",c.station,&"",&"",reservations).is_empty() else "无盈利航线"
		return
	# 船长在站内休息/不在驾驶席时不允许派单（不扣航费、不占航次）。
	if s.world != null and s.world.has_method("can_dispatch_convoy") and not bool(s.world.can_dispatch_convoy(s, c)):
		c.status = "船长不在岗"
		return
	var ref := "%s/%d" % [c.id, c.trip + 1]
	var feeder: StringName = route.get("civil_lift",&"")
	var decision := _decision_context(s, co)
	if feeder==CivilianOreLift.ID:
		decision = s.actor_context("", "赤铁矿业 · 常备矿货通勤")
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
	c.origin_station = route.from_station
	c.destination_station = route.to_station
	c.contract = route.get("contract","")
	if not c.contract.is_empty():
		s.supply.accept_manifest(ref)
	c.commodity = route.cid
	c.quantity = route.qty
	c.forecast = {"gross":route.get("gross",0),"tax":route.get("tax",0)} if c.quantity > 0 else {}
	if feeder==CivilianOreLift.ID:
		c.forecast["civil_lift"] = feeder
		c.forecast["service_stage"] = route.service_stage
	c.cost = market.execute_buy(c.commodity, c.quantity) if c.quantity else 0
	c.origin = c.well
	c.fee = EnterpriseService.FARE
	c.trip_captain = c.captain
	c.status = "航行中"
	if feeder==CivilianOreLift.ID:
		c.status = "灰烬补料 · 接矿" if c.quantity==0 else "灰烬补料 · 矿石在途"
	co.status = "运输"
	c.phase = ConvoyState.Phase.OUTBOUND
	c.remaining = ConvoyState.LEG
	c.trip += 1
	c.attacked = false
	c.targeted = false
	if reservations is Dictionary and c.quantity > 0 and FreightRoutes.bounded_material(c.commodity):
		FreightRoutes.add_material_reservation(reservations, c.destination_station, c.commodity, c.quantity)
	# 交接到世界运行时：只登记目的站/航次并下发调船订单；出港、航线、跃迁、靠泊与损失由原生世界提交。
	if s.world != null and s.world.has_method("on_convoy_dispatched"):
		s.world.on_convoy_dispatched(s, c)
	if c.id == &"trial" and c.quantity > 0:
		s.feed.post(s, EconomyEvent.new(&"venture", c.company, 0, "请求护航 · " + c.route(s)))

func step(s: UniverseState, rng: RandomNumberGenerator) -> void:
	var world: Variant = s.world
	var fast_managed: bool = world != null and world.has_method("managed_convoy_ids")
	var managed_ids: Dictionary = world.managed_convoy_ids() if fast_managed else {}
	var legacy_managed: bool = not fast_managed and world != null and world.has_method("manages_convoy")
	for c: ConvoyState in ships.values():
		if c.physical or c.phase == ConvoyState.Phase.DOCKED:
			continue
		# 原生世界运行时接管商船后，离港/航行/跃迁/靠泊/损失都由真实世界步提交；旧计时与危险度抽签不再参与。
		# 仅重建（REBUILD）仍走旧维修计时，完成后由运行时重新登记泊位船。
		if c.phase != ConvoyState.Phase.REBUILD:
			if fast_managed and managed_ids.has(c.id):
				continue
			if legacy_managed and bool(world.manages_convoy(c.id)):
				continue
		if CivilianOreLift.waiting_for_market(c):
			c.remaining -= 1.0
			if c.remaining<=0: arrive(s,c,c.trip,ConvoyState.Phase.INBOUND)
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
			# 不再按井危险度随机抽签损毁；未由原生世界接管的商船仅按旧航段计时抵达。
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

func _settle(s: UniverseState, c: ConvoyState, lost: bool, denied := false, tender_notice: Array[Callable] = []) -> bool:
	var co: CompanyState = s.equity.companies[c.company]
	var market := s.market_for(c.destination_station)
	if not lost and market and s.station_well(market.station_id) != c.well:
		return false
	# 兼容仅设置了井的旧调试夹具，正式派单始终绑定具体站。
	if c.destination_station == &"":
		market = FreightRoutes.market_at(s,c.well)
	var ref := "%s/%d" % [c.id, c.trip]
	var sale := 0
	var receipt: RegionalSaleQuote
	var procurement := false
	var wage := 0
	var rows := []
	var contexts := []
	var decision := _decision_context(s, co)
	if c.forecast.get("civil_lift", &"")==CivilianOreLift.ID:
		decision = s.actor_context("", "赤铁矿业 · 常备矿货通勤")
	if not lost and c.quantity > 0 and not market:
		c.status = "泊位不可用"
		return false
	if not lost and c.quantity > 0:
		if c.contract == CivilianSupply.CONTRACT_ID:
			if s.supply.manifest_payment_blocked(s, ref):
				c.status = "公共采购托管金额不符，保留原运单"
				return false
			receipt = s.supply.contract_quote(s,market.station_id,c.commodity,c.quantity,ref,c.company)
			procurement = receipt != null
		if not procurement:
			var gross: int = market.preview_trade(c.commodity,c.quantity,false).total
			receipt = s.governance.quote_sale(s,s.station_well(market.station_id),gross)
		if not receipt.ok or not market.has_commodity(c.commodity):
			c.status = "结算失败"
			return false
		sale = receipt.net
		s.governance.append_payment(rows,receipt,market.station_id,c.company,CivilianSupply.CONTRACT_ID if procurement else ref,
			"公共采购 · 履约" if procurement else "售货",s,decision,contexts,CivilianSupply.CONTRACT_ACCOUNT if procurement else "")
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
	if not procurement and not c.contract.is_empty():
		s.supply.release_manifest(ref)
	var result := sale - c.cost - c.fee
	co.realized += result
	co.stats.wages += wage
	var repair := 0
	if lost and not denied:
		c.phase = ConvoyState.Phase.REBUILD
		c.hp = 0
		co.stats.loss += 1
		if _repair(s, c):
			repair = EnterpriseService.REPAIR
	else:
		c.phase = ConvoyState.Phase.DOCKED
		c.hp = ConvoyState.HP
		c.status = "目的泊位关闭 · 货物未交付" if denied else "待派单"
		if denied:
			co.stats.loss += 1
		c.station = market.station_id if market else c.destination_station
		if receipt:
			if not procurement:
				market.execute_sell(c.commodity,c.quantity)
			s.governance.record_sale(s,receipt,c.quantity,true)
			s.supply.note_trade(s,&"delivery",market.station_id,c.commodity,c.quantity,
				CivilianSupply.CONTRACT_ID if procurement else ref,c.company,receipt.gross,receipt.tax,receipt.net,c.origin_station)
			co.stats.sales += c.quantity
			co.stats.deliveries += 1
			co.stats.last_sale = s.clock.cycle
		elif not denied:
			co.stats.empty += 1
	if c.quantity > 0:
		co.completed.push_front(result - repair)
		co.completed.resize(mini(3, co.completed.size()))
	c.history.push_front({"trip":c.trip,"from":c.origin,"to":c.destination,"item":c.commodity,
		"qty":c.quantity,"cost":c.cost,"fee":c.fee,"sale":sale,"loss":lost,"net":result-repair,
		"repair":repair,"wage":wage,"captain":c.trip_captain,"denied":denied,
		"from_station":c.origin_station,"to_station":c.destination_station,
		"contract":CivilianSupply.CONTRACT_ID if procurement else "",
		"forecast":c.forecast, "receipt":receipt.snapshot() if receipt else {}})
	if c.history.size() > 20:
		c.history.pop_back()
	c.quantity = 0
	c.contract = ""
	c.forecast = {}
	c.cost = 0
	c.fee = 0
	c.trip_captain = ""
	if procurement:
		var notify := s.supply.accept_delivery(s, c.company, receipt)
		if notify.is_valid():
			tender_notice.append(notify)
	return true

func arrive(s: UniverseState, c: ConvoyState, trip: int, phase: int = -1) -> void:
	if trip != c.trip or not c.airborne() or (phase != -1 and phase != c.phase):
		return
	if c.phase == ConvoyState.Phase.OUTBOUND:
		_release(c)
		c.phase = ConvoyState.Phase.JUMPING
		c.remaining = ConvoyState.JUMP_SECONDS
		return
	if c.quantity>0 and c.forecast.get("civil_lift",&"")==CivilianOreLift.ID:
		var blocked := CivilianOreLift.docking_problem(s,c)
		if not blocked.is_empty():
			var changed: bool = c.forecast.get("hold",&"")!=blocked
			# 货留在原船和原航费托管中，到港后等下一次报价，并不反复驶入。
			_release(c)
			c.forecast["hold"] = blocked
			c.remaining = float(GameClock.PERIOD)
			c.status = CivilianOreLift.dock_caption(blocked)
			if changed: s.market_changed.emit()
			return
	if c.destination_station != &"" and (not s.market_for(c.destination_station) or not s.get_station(c.destination_station).dockable):
		if _settle(s,c,true,true):
			c.station = &""
			c.ready_cycle = s.clock.cycle+1
			var failed: Dictionary = c.history.front()
			if failed.qty > 0:
				s.record_event(EconomyEvent.new(&"loss",c.company,failed.net,c.title+" · 目的泊位不可用，未交货",c.id))
			else:
				s.market_changed.emit()
		return
	var tender_notice: Array[Callable] = []
	if not _settle(s, c, false, false, tender_notice):
		if CivilianOreLift.waiting_for_market(c): c.remaining = float(GameClock.PERIOD)
		return
	var row: Dictionary = c.history.front()
	if row.qty > 0:
		s.record_event(EconomyEvent.new(&"delivery", c.company, row.net, "%s 抵达%s · 损益 %+d Cr" % [c.title, c.station_name(s,c.station,c.well), row.net], c.id))
	# 航次、公司损益和市场事件均已写入，订阅者此刻可安全读取一致视图。
	for notify in tender_notice:
		notify.call()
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
