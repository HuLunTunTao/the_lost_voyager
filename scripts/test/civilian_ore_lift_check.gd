extends "res://scripts/test/governance_test_kit.gd"

const M := CivilianOreLift.FROM
const P := CivilianOreLift.TO
const ORE := CivilianOreLift.ITEM
const VESSEL := CivilianOreLift.VESSEL
const OPERATOR := CivilianOreLift.OPERATOR
const PROGRAM := CivilianOreLift.ID
const HELD := "user://voyager_ore_lift_held.sav"
const DELIVERED := "user://voyager_ore_lift_delivered.sav"

func _run() -> void:
	RpgSession.set_process(false)
	var stage := OS.get_environment("VOYAGER_ORE_LIFT_STAGE")
	match stage:
		"natural": _natural()
		"guards":
			_guards()
			_tender_precedence()
		"write":
			_check_migration()
			await _save_held()
		"native": await _save_held()
		"resume": await _resume_held()
		"done": await _done_paid()
		_: check(false,"选择 natural/guards/write/native/resume/done")
	if current_scene: current_scene.queue_free()
	await process_frame
	done("civilian_ore_lift/"+stage)

func _natural() -> void:
	for seed in [9,47,131]:
		var s := UniverseState.create_new(seed)
		var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
		var treasury := s.governance.region(&"amber_forge").treasury
		var arrivals := []
		var seen := {}
		var lifted := 0
		var produced_after := 0
		var late := 0
		var from_port_flow := 0
		var departure := 0
		var balances_ok := true
		var early := []
		var latest := []
		var history_checks := true
		for cycle in range(1,181):
			var old_batches := s.supply.plant.batches
			advance(s,1)
			if not arrivals.is_empty():
				produced_after += s.supply.plant.batches-old_batches
			for row: Dictionary in ship.history:
				var trip_id: int = row.trip
				if seen.has(trip_id): continue
				seen[trip_id] = true
				if row.get("forecast",{}).get("civil_lift")!=PROGRAM: continue
				if row.qty==0:
					departure += 1
					continue
				if row.loss or row.denied: continue
				var ref := "%s/%d" % [ship.id,trip_id]
				var record := _delivery_record(s,ref)
				var fiscal := _journal(s,treasury,ref)
				var proceeds := _journal(s,String(OPERATOR),ref)
				var found_tax := 0
				var found_purchase := 0
				var earned := 0
				for entry in fiscal: found_tax += int(entry.amount)
				for entry in proceeds:
					if entry.reason=="采购": found_purchase += int(entry.amount)
					if entry.reason=="售货": earned += int(entry.amount)
				history_checks = history_checks and row.from_station==M and row.to_station==P and row.item==ORE \
					and row.fee==EnterpriseService.FARE and row.net>=EnterpriseService.FARE and row.qty>=CivilianOreLift.MIN_BATCH \
					and not record.is_empty() and record.origin==M and record.quantity==row.qty and record.actor==OPERATOR \
					and found_purchase==row.cost and found_tax==int(row.receipt.tax) and earned==int(row.receipt.net)
				arrivals.append([cycle,trip_id,row.qty])
				lifted += int(row.qty)
				if cycle>30: late += 1
			for carrier: ConvoyState in s.economy.fleet.ships.values():
				if carrier.station==M or carrier.destination_station==M: from_port_flow += 1
			balances_ok = balances_ok and same_accounts(s) and _escrow(s)
			if cycle in [12,30,180]:
				var obs := [cycle,s.supply.mined,s.market_for(P).stock_of(ORE),s.market_for(P).stock_of(CivilianSupply.POWER),s.supply.plant.batches]
				if cycle<180: early.append(obs)
				else: latest = obs
		check(s.economy.fleet.ships.size()>=4 and s.credits==UniverseState.INITIAL_CREDITS and not s.ledger.sources.has("sys:调试调整"),
			"种子 %d 没有玩家运输、注入资金或替换原舰队"%seed)
		check(arrivals.size()>=3 and late>=1 and lifted>7 and from_port_flow>0 and departure>0,
			"种子 %d 实际完成重复补料，至少一笔晚于第 30 周期，不是开局储备"%seed)
		check(history_checks and balances_ok, "种子 %d 每笔实际货运都有相符的装货价、正净收入、地区税、航费托管与到货记录"%seed)
		check(produced_after>0 and s.supply.plant.batches>2,
			"种子 %d 首批实际矿货之后，真实工厂在电池可用时仍领料完成多个工批"%seed)
		print("ORE NATURAL seed=",seed," arrivals=",arrivals," total=",lifted," late=",late,
			" after_first_production=",produced_after," early=",early," final=",latest,
			" cash=",s.ledger.cash(OPERATOR)," approaches=",departure)

func _guards() -> void:
	var s := UniverseState.create_new()
	var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
	var firm := s.equity.companies[OPERATOR] as CompanyState
	var other: ConvoyState = s.economy.fleet.ships[&"express1"]
	var unassigned := CivilianOreLift.propose(s,other,s.equity.companies[other.company])
	check(unassigned.code==&"authority","其他运营船保持原有的地区政策与航次")
	# Only the fault probes control availability. Natural playthroughs
	# and disk tests use complete live markets and normal time.
	ship.ready_cycle = 99
	advance(s,5)
	ship.ready_cycle = s.clock.cycle
	ship.well = s.station_well(M)
	ship.station = M
	var dst := s.market_for(P)
	var source := s.market_for(M)
	var mine_stock := source.stock_of(ORE)
	var forge_stock := dst.stock_of(ORE)
	var before := s.ledger.sequence
	var eligible := CivilianOreLift.propose(s,ship,firm)
	check(eligible.code==&"delivery" and eligible.leg.from_station==M and eligible.leg.to_station==P,
		"实际补料报价绑定灰烬具体码头，不能在井主站凭空装货")
	source.entries[ORE].stock = CivilianOreLift.MINE_RESERVE
	check(CivilianOreLift.propose(s,ship,firm).code==&"stock" and source.stock_of(ORE)==CivilianOreLift.MINE_RESERVE,
		"货源耗尽时不打破本地剩货、不伪造装货")
	source.entries[ORE].stock = mine_stock
	dst.entries[ORE].stock = CivilianOreLift.FORGE_BUFFER
	check(CivilianOreLift.propose(s,ship,firm).code==&"capacity","仓位满时暂缓；仓位约束同时考虑在途")
	dst.entries[ORE].stock = forge_stock
	ship.planned_destination = &"shattered_rim"
	check(CivilianOreLift.propose(s,ship,firm).code==&"occupied","明确的在先派单不被试点重写")
	ship.planned_destination = &""
	s.get_station(P).dockable = false
	check(CivilianOreLift.propose(s,ship,firm).code==&"berth","未开放的真实泊位不能出货")
	s.get_station(P).dockable = true
	firm.managed = true
	firm.manager = "player"
	check(CivilianOreLift.propose(s,ship,firm).code==&"authority","公司或船改为玩家管理时不接管")
	firm.manager = ""
	firm.managed = false
	check(s.ledger.sequence==before and ship.trip==0,"计划探索没有现金支出、货权转移或派单")
	# Drain only this isolated fault fixture to prove no standing float or subsidy.
	s.ledger.external(String(OPERATOR),-s.ledger.cash(OPERATOR),"隔离测试：运营资金不足")
	before = s.ledger.sequence
	check(CivilianOreLift.propose(s,ship,firm).code==&"cash","无权动用政府或他人资金来凑航次")
	s.economy.fleet.dispatch(s,ship)
	check(s.ledger.sequence==before and ship.trip==0 and s.ledger.cash(OPERATOR)==0 and source.stock_of(ORE)==mine_stock,
		"资金不足时正常派单也不会因试点扣货或伪造资金")

func _tender_precedence() -> void:
	# 隔离派单竞争：同一艘既有货船面对真实托管的采购和真实补矿报价。
	var s := UniverseState.create_new()
	var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
	ship.ready_cycle = 99
	advance(s,5)
	var company := s.equity.companies[OPERATOR] as CompanyState
	ship.ready_cycle = s.clock.cycle
	ship.well = s.station_well(P)
	ship.station = P
	var market := s.market_for(P)
	var item := CivilianSupply.COMPONENT
	market.entries[item].stock = 2*market.target_stock_of(item)
	var pilot := CivilianOreLift.propose(s,ship,company)
	var offer := FreightRoutes.best(s,ship.well,ship.capacity,s.ledger.cash(ship.company),int(EnterpriseService.RISKS[company.policy]),
		false,&"",ship.station,&"",ship.company)
	print("ORE guards pilot=",pilot.code," priorOffer=",offer.get("contract","")," funded=",s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT))
	check(pilot.code==&"approach" and offer.get("contract","")==CivilianSupply.CONTRACT_ID
		and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==CivilianSupply.CONTRACT_TOTAL,
		"同一艘船同时可跑确实存在的补矿报价及已真实托管的公共采购")
	s.economy.fleet.dispatch(s,ship)
	check(ship.contract==CivilianSupply.CONTRACT_ID and ship.quantity==CivilianSupply.CONTRACT_QTY
		and ship.destination_station==CivilianSupply.YARD and ship.forecast.get("civil_lift",&"")!=PROGRAM,
		"已有公采的真实派单优先；补矿试点不抢占")

func _check_migration() -> void:
	var old_path := OS.get_environment("VOYAGER_AUTHENTIC_V10")
	var digest := FileAccess.get_sha256(old_path)
	var old := RpgSaveStore.read(old_path)
	check(old.ok and old.get("migrated_from",0)==10 and FileAccess.get_sha256(old_path)==digest,"第十轮真实 v10 文件迁移但原档不改写 "+str(old.get("reason","")))
	if old.ok:
		var old_state: UniverseState = old.state
		check(old_state.supply.yard.stage==IndustryOrder.Stage.BUILDING and not old_state.supply.commissioned_for.is_empty()
			and not old_state.economy.fleet.ships[VESSEL].forecast.has("civil_lift"),
			"旧档未验收委托和原船保留，没有为旧船伪造通勤任务")
		_check_old_voyages(old_state)

func _check_old_voyages(s: UniverseState) -> void:
	var tick := s.absolute_tick()
	check(s.world.native_simulation().now()==tick and s.trade_policy.tick()==tick and s.defense.tick==tick,
		"旧世界从存档时钟初始化，不回演历史")
	var underway := {}
	for c: ConvoyState in s.economy.fleet.ships.values():
		if c.airborne() or c.phase == ConvoyState.Phase.JUMPING:
			underway[c.id] = [c.trip, c.phase, c.remaining, c.quantity, c.fee, c.destination_station]
	var upgraded := "user://upgraded_v10.sav"
	s.world.enable_convoy_authority()
	var written := RpgSaveStore.write(s, upgraded)
	var loaded := RpgSaveStore.read(upgraded)
	check(written.ok and loaded.ok and loaded.migrated_from==0 and not underway.is_empty(),
		"有在途货物的旧档可按当前格式重写读回 "+str(written.get("reason","")))
	if not written.ok or not loaded.ok: return
	var resumed: UniverseState = loaded.state
	check(resumed.ledger.balances==s.ledger.balances and resumed.ledger.sequence==s.ledger.sequence,
		"迁移重写不改变托管、账户和流水")
	for id in underway:
		var c: ConvoyState = resumed.economy.fleet.ships[id]
		check(underway[id]==[c.trip, c.phase, c.remaining, c.quantity, c.fee, c.destination_station]
			and not resumed.world.manages_convoy(id), "保留未完成航段及货物："+String(id))
	for second in int(2 * ConvoyState.LEG + ConvoyState.JUMP_SECONDS): resumed.advance_time(1.0)
	for id in underway:
		var c: ConvoyState = resumed.economy.fleet.ships[id]
		var original: Array = underway[id]
		var rows := c.history.filter(func(row: Dictionary) -> bool: return row.trip == original[0])
		check(rows.size()==1 and rows[0].qty==original[3] and rows[0].fee==original[4]
			and rows[0].to_station==original[5] and resumed.world.manages_convoy(id),
			"旧航次只结算一次，靠泊后由原生世界接管："+String(id))
	check(same_accounts(resumed) and RpgSaveValidation.check(resumed).is_empty(), "接管后总账和在途托管一致")

func _save_held() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
	var mine := s.market_for(M)
	var on_board := false
	var key := "convoy:" + String(VESSEL)
	# 待卸验收从实际装矿开始；接矿途中反复遭劫会令准备阶段无法完成。
	var relations: RpgRelationTable = s.defense.relations
	var protection: Variant = relations.story_protection.get(OPERATOR)
	relations.set_story_protection(OPERATOR, true, "待卸验收接矿")
	for elapsed in 430:
		var mined0 := s.supply.mined
		var store0 := mine.stock_of(ORE)
		var own_trip := ship.trip
		var trips := {}
		for other: ConvoyState in s.economy.fleet.ships.values(): trips[other.id] = other.trip
		s.advance_time(1)
		if ship.trip>own_trip and ship.quantity>0 and ship.forecast.get("civil_lift",&"")==PROGRAM:
			var total := 0
			for other: ConvoyState in s.economy.fleet.ships.values():
				if other.trip>int(trips.get(other.id,0)) and other.origin_station==M and other.commodity==ORE:
					total += other.quantity
			on_board = true
			check(mine.stock_of(ORE)==store0+(s.supply.mined-mined0)-total and ship.destination_station==P
				and ship.phase==ConvoyState.Phase.OUTBOUND and _escrow(s),
				"真实起航立刻从灰烬实物库存扣除，还在船上且锁定普通航费")
			break
	relations.set_story_protection(OPERATOR, protection != null, str(protection))
	check(on_board,"不用编辑经济状态自然获得真实在途载矿船")
	if not on_board: return
	var crossed := false
	for sec in 120:
		if ship.phase==ConvoyState.Phase.JUMPING and s.world.ship_info_for(key).get("location")=="transit":
			crossed = true
		if ship.phase==ConvoyState.Phase.INBOUND: break
		s.advance_time(1)
	check(crossed and ship.phase==ConvoyState.Phase.INBOUND and ship.well==s.station_well(P)
		and s.world.ship_info_for(key).get("location")=="flying",
		"同船实际经过离港和星门阶段，尚未入港给钱或付税")
	if ship.phase!=ConvoyState.Phase.INBOUND: return
	var station := s.get_station(P)
	var market := s.market_for(P)
	var initial := market.stock_of(ORE)
	var trip := ship.trip
	var ref := "%s/%d" % [ship.id,trip]
	# Fault probes don't create a successful delivery. They simulate distinct
	# kinds of unavailability while the same real cargo is still aboard.
	station.dockable = false
	check(CivilianOreLift.docking_problem(s,ship)==&"berth","实际抵达也重核该泊位，不使用主站代交")
	station.dockable = true
	market.entries[ORE].stock = CivilianOreLift.FORGE_BUFFER
	check(CivilianOreLift.docking_problem(s,ship)==&"capacity","到站时若被别的到货占满，不硬塞仓库")
	market.entries[ORE].stock = initial
	var base_price: int = market.entries[ORE].base_price
	market.entries[ORE].base_price = 1
	check(CivilianOreLift.docking_problem(s,ship)==&"margin","实际到站移动的价格仍需要足够支付本航与空程余量")
	market.entries[ORE].base_price = base_price
	station.dockable = false
	for sec in 120:
		if CivilianOreLift.waiting_for_market(ship): break
		s.advance_time(1)
	var paying := _journal(s,String(OPERATOR),ref)
	check(s.world.manages_convoy(VESSEL) and s.world.ship_info_for(key).get("location")=="berth"
		and ship.quantity>=CivilianOreLift.MIN_BATCH and CivilianOreLift.waiting_for_market(ship)
		and paying.size()==2 and _delivery_record(s,ref).is_empty() and _escrow(s),
		"原生靠泊后关闭泊位留货、保留同一航费托管，无出售或场站入库")
	var saved := RpgSession.save_game(HELD)
	check(saved.ok,"从真实 RPG 会话写入停靠前待卸档："+saved.get("reason",""))
	if saved.ok:
		var header := FileAccess.open(HELD,FileAccess.READ)
		check(header and header.get_32()==RpgSaveStore.MAGIC and header.get_32()==RpgSaveStore.VERSION,
			"新版待卸存档标记现有版本，不能被不会处理待卸的 v10 当成兼容文件")
		var graph := RpgSaveStore.snapshot(s)
		check(graph.ok and not RpgSaveStore.from_snapshot(graph.data,10).ok,
			"伪称 v10 的新型待卸流程会被拒绝，不覆盖旧会话")

func _resume_held() -> void:
	var result := RpgSession.continue_saved_game(HELD)
	check(result.ok,"独立进程读取同一船贷货和托管："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
	var target := s.market_for(P)
	var station := s.get_station(P)
	var ref := "%s/%d" % [ship.id,ship.trip]
	var initial := target.stock_of(ORE)
	var n := ship.quantity
	var seq := s.ledger.sequence
	check(not station.dockable and n>=CivilianOreLift.MIN_BATCH and CivilianOreLift.waiting_for_market(ship)
		and _delivery_record(s,ref).is_empty() and _escrow(s),"等待状态、原货数、真实关闭泊位和航费一起恢复")
	s.economy.fleet.arrive(s,ship,ship.trip,ConvoyState.Phase.INBOUND)
	check(ship.quantity==n and s.ledger.sequence==seq and target.stock_of(ORE)==initial,
		"相同的早到或重复通知不结算")
	station.dockable = true
	check(CivilianOreLift.docking_problem(s,ship).is_empty(),"泊位重新开放后现货条件仍由服务重新核验")
	var price: int = target.entries[ORE].base_price
	target.entries[ORE].base_price = 1
	for sec in int(ship.remaining): s.advance_time(1)
	check(s.world.manages_convoy(VESSEL) and ship.forecast.get("hold")==&"margin" and ship.quantity==n
		and _delivery_record(s,ref).is_empty() and _escrow(s),"已靠泊的船按期复核行情，亏损时继续待卸")
	target.entries[ORE].base_price = price
	# 在秒结算后、周期工厂领料和下一次派单前，核对本次确切入库量。
	var trip := ship.trip
	for sec in GameClock.PERIOD - 1: s.advance_time(1)
	check(ship.quantity==n and ship.trip==trip and _delivery_record(s,ref).is_empty(),"复核周期未到，不能提前交货")
	initial = target.stock_of(ORE)
	s.clock.second_elapsed.connect(func() -> void:
		check(ship.phase==ConvoyState.Phase.DOCKED and ship.station==P and ship.quantity==0 and target.stock_of(ORE)==initial+n,
			"到期自动卸货时按原货量入库"), CONNECT_ONE_SHOT)
	s.advance_time(1)
	var receipt := _delivery_record(s,ref)
	check(receipt.get("station")==P and receipt.get("quantity")==n and _journal(s,s.governance.region(s.station_well(P)).treasury,ref).size()==1,
		"按原货量成交、原航次写一笔地区税，且只给三叉正式码头入库存")
	seq = s.ledger.sequence
	initial = target.stock_of(ORE)
	s.economy.fleet.arrive(s,ship,trip,ConvoyState.Phase.INBOUND)
	check(s.ledger.sequence==seq and target.stock_of(ORE)==initial and _escrow(s) and same_accounts(s),"后续重复到达无第二次交货及付款")
	var saved := RpgSession.save_game(DELIVERED)
	check(saved.ok,"正式会话再次保存真实完成航次："+saved.get("reason",""))

func _done_paid() -> void:
	var result := RpgSession.continue_saved_game(DELIVERED)
	check(result.ok,"第三个进程打开已成交航次："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var ship: ConvoyState = s.economy.fleet.ships[VESSEL]
	var target := s.market_for(P)
	var trip := int(ship.history.front().trip)
	var ref := "%s/%d" % [ship.id,trip]
	var initial := target.stock_of(ORE)
	var seq := s.ledger.sequence
	var charges := _journal(s,s.governance.region(s.station_well(P)).treasury,ref).size()
	s.economy.fleet.arrive(s,ship,trip,ConvoyState.Phase.INBOUND)
	check(charges==1 and not _delivery_record(s,ref).is_empty() and target.stock_of(ORE)==initial
		and s.ledger.sequence==seq and _escrow(s),"跨进程后不能重播收入、税和矿货")

func _escrow(s: UniverseState) -> bool:
	var planned := 0
	for ship: ConvoyState in s.economy.fleet.ships.values(): planned += ship.fee
	return planned==s.ledger.cash("escrow")

func _journal(s: UniverseState, account: String, reference: String) -> Array:
	return s.ledger.journal.history(account).filter(func(row: Dictionary) -> bool: return row.ref==reference)

func _delivery_record(s: UniverseState, reference: String) -> Dictionary:
	for row in s.supply.trace:
		if row.action==&"delivery" and row.ref==reference: return row
	return {}

func _frames() -> void:
	for i in 12: await process_frame
