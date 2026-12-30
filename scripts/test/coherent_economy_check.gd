extends "res://scripts/test/governance_test_kit.gd"

const Rules := preload("res://scripts/test/civil_economic_invariants.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const W := CivilianSupply.YARD_WELL
const M := CivilianSupply.MINE
const P := CivilianSupply.PLANT
const Y := CivilianSupply.YARD
const IRON := CivilianSupply.ORE
const POWER := CivilianSupply.POWER
const PART := CivilianSupply.COMPONENT
var _screen: TabletShell

func _run() -> void:
	await _player_loop()
	_npc_loop()
	await _secondary_scene()
	_expiry()
	_people()
	_natural()
	_observations()
	done("coherent_economy")

func _open_trade(s: UniverseState, site: StringName) -> TradePanel:
	if is_instance_valid(_screen):
		_screen.restore_time()
		_screen.queue_free()
		await process_frame
	s.current_well_id = s.station_well(site)
	s.docked_station_id = site
	_screen = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	_screen.setup(s,{"station_id":site,"allow_trade":true,"initial_app":&"trade"})
	root.add_child(_screen)
	_screen.select_app(&"trade")
	await process_frame
	var view := _screen.get_active_app_node() as TradePanel
	check(view != null and view._station_id == site,"真实平板接入站点 " + String(site))
	return view

func _trade(panel: TradePanel, item: StringName, qty: int, buy: bool) -> void:
	panel._selected = item
	panel.refresh()
	panel._ticket._set_mode(buy)
	panel._ticket._qty_edit.text = str(qty)
	panel._ticket._qty_edit.text_submitted.emit(str(qty))
	panel._ticket._confirm_btn.pressed.emit()

func _player_loop() -> void:
	var s := UniverseState.create_new()
	var based_fleet := s.economy.fleet
	based_fleet.ships.clear()
	var company := charter_company(s,"岸际货运")
	var co := s.enterprise.company(s,company)
	based_fleet.ships.clear()
	s.credits = 10000
	var r := s.governance.region(W)
	s.ledger.external(r.treasury,-CivilianSupply.PILOT_APPROPRIATION,"测试不拨款")
	var plant := s.market_for(P)
	plant.entries[IRON].stock = 0
	plant.entries[POWER].stock = 0
	advance(s,3)
	check(s.supply.plant.stage == IndustryOrder.Stage.MATERIALS and plant.stock_of(PART) == 0,"零库存三周期不产零件")
	check(s.supply.mined > 0 and s.supply.deposit+s.supply.mined == 480,"矿藏随实际产出扣减")
	check(s.supply.procurement == CivilianSupply.Procurement.UNFUNDED and r.procurement_deliveries == 0,"资金不足不发布也不改善指标")
	# 新局矿站不再凭空带有旧开局库存；用实际矿井周期攒足原测试的 18 组。
	while s.market_for(M).stock_of(IRON)<18 and s.clock.cycle<8:
		advance(s,1)
	check(s.market_for(M).stock_of(IRON)>=18 and s.supply.deposit+s.supply.mined==480,
		"原 18 组验收货量必须先由有限矿藏真正开采")
	var depot := await _open_trade(s,M)
	if not depot:
		return
	check(depot._supply.get_node("%Title").text.contains("开采"),"矿站显示真实来源")
	_trade(depot,IRON,18,true)
	check(s.cargo_qty(IRON) == 18,"实际交易单买矿")
	var forge := await _open_trade(s,P)
	if not forge:
		return
	var iron_review := s.preview_sell(P,IRON,18)
	var cash := s.credits
	_trade(forge,IRON,18,false)
	check(plant.stock_of(IRON) == 18 and s.credits == cash+iron_review.receipt.net,"实际售矿入库并按成交井纳税")
	advance(s,3)
	check(plant.stock_of(PART)==0 and plant.stock_of(IRON)==18,"只有矿仍停工，不半扣矿")
	var iron_port := await _open_trade(s,&"red_iron_station")
	_trade(iron_port,POWER,6,true)
	forge = await _open_trade(s,P)
	_trade(forge,POWER,6,false)
	advance(s,10)
	check(s.supply.plant.batches >= 3 and plant.stock_of(PART) >= 8,"第二种投料送达后恢复生产并验收入库")
	check(forge._supply.get_node("%Status").text != "等待开工","加工站展示实际状态")
	_trade(forge,PART,8,true)
	check(s.cargo_qty(PART) == 8,"民用零件经玩家买卖，不靠脚本刷新")
	var yard := await _open_trade(s,Y)
	yard._supply.get_node("%Commission").pressed.emit()
	check(s.supply.commissioned and yard._supply.get_node("%Inputs").text.contains("8"),"船厂实机控件开工并标缺料")
	advance(s,3)
	check(not s.enterprise.buy_ship(s,"player",co.id,W,s.enterprise.quote(s)).ok,"缺料未发船也不扣款")
	_trade(yard,PART,8,false)
	check(s.market_for(Y).stock_of(PART) == 8,"船厂收到真实零件")
	advance(s,3)
	check(not s.supply.hull_ready(),"施工中不能提前交付")
	advance(s,3)
	check(s.supply.hull_ready() and s.supply.yard.batches == 1 and s.market_for(Y).stock_of(PART) == 0,"验收后产生唯一船体并耗用实物")
	var bought := s.enterprise.buy_ship(s,"player",co.id,W,s.enterprise.quote(s))
	check(bought.ok and based_fleet.ships[bought.id].station == Y,"实际舰队交付到双潮港")
	check(not s.enterprise.buy_ship(s,"player",co.id,W,s.enterprise.quote(s)).ok,"同一序号不能重复交付")
	# 匹配一次足额实物交货；不给施工剩余量或普通市价混算。
	s.ledger.external(r.treasury,800,"测试拨款")
	advance(s,1)
	check(s.supply.procurement == CivilianSupply.Procurement.OPEN and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==660,"金库足额转入专用托管")
	# 潜在投料断点已恢复；再从市场购买一批真实产成品。
	advance(s,5)
	forge = await _open_trade(s,P)
	_trade(forge,PART,6,true)
	check(s.cargo_qty(PART)==6,"采购货源为实际零件")
	yard = await _open_trade(s,Y)
	var cb := yard._supply.get_node("%Contract") as Button
	check(cb.visible and not cb.disabled,"采购单提供真实预览入口")
	cb.pressed.emit()
	var quote := s.preview_sell(Y,PART,6)
	var live_balance := s.ledger.cash(r.treasury)
	cash = s.credits
	var player_notice := []
	s.tablet.messages.posted.connect(func(row: Dictionary):
		if row.get("economic_ref","") == CivilianSupply.CONTRACT_ID:
			player_notice.append(s.cargo_qty(PART) == 0 and not s.supply.trace.is_empty()
				and s.supply.trace.front().ref == CivilianSupply.CONTRACT_ID
				and s.supply.trace.front().action == &"sell" and s.credits == cash + quote.receipt.net))
	for delta: int in [-1, 1]:
		check(s.ledger.external(CivilianSupply.CONTRACT_ACCOUNT, delta, "测试托管边界"), "构造托管边界")
		var sequence := s.ledger.sequence
		var rejected := s.sell_commodity(Y, PART, 6, quote.signature, UniverseState.SaleIntent.TENDER)
		check(not rejected.ok and s.ledger.sequence == sequence and s.credits == cash and s.cargo_qty(PART) == 6
			and s.supply.procurement == CivilianSupply.Procurement.OPEN and player_notice.is_empty(), "有限托管差一元时整单拒绝")
		check(s.ledger.external(CivilianSupply.CONTRACT_ACCOUNT, -delta, "恢复测试托管"), "恢复托管")
	yard._ticket._confirm_btn.pressed.emit()
	check(player_notice == [true], "玩家采购首条通知必须晚于实物、托管、凭据入账")
	check(s.supply.procurement == CivilianSupply.Procurement.FULFILLED and r.procurement_deliveries==1,"只有到站和付款后才达到港务指标")
	check(quote.contract==CivilianSupply.CONTRACT_ID and quote.receipt.well==W and s.credits==cash+quote.receipt.net
		and s.ledger.cash(r.treasury)==live_balance+quote.receipt.retained,"公共单总额、地方税、净额与托管一致")
	check(s.cargo_qty(PART)==0 and s.market_for(Y).stock_of(PART)==0,"实物用于服务，不重复变成现货")
	var receipt_seq := s.ledger.sequence
	yard = await _open_trade(s,Y)
	check(yard._supply.get_node("%Budget").text.contains("已验收") and s.ledger.sequence==receipt_seq,"重开平板不重发钱或交船")
	_screen._navigate(TabletOpenRequest.new(&"enterprise",&"message",co.id))
	await process_frame
	var enterprise = _screen.get_active_app_node()
	if enterprise and enterprise.has_method("_policy"):
		enterprise.section = 5
		enterprise._refresh()
		var toggle := enterprise.find_child("AutoDividendPolicy",true,false) as CheckButton
		check(toggle != null and not toggle.button_pressed,"玩家经理自动派息默认不打开")
		if toggle:
			toggle.button_pressed = true
	else:
		check(false,"实际平板企业入口")
	s.economy.fleet.ships.clear()
	co.expansion = false
	co.realized = 1500
	s.ledger.external(co.id,3000,"测试运营现金")
	var before := s.credits
	var before_paid := co.paid
	s.enterprise.review(s)
	var count := s.tablet.messages.entries.filter(func(row: Dictionary) -> bool: return String(row.get("economic_ref","")).begins_with("dividend/")).size()
	check(co.paid > before_paid and s.credits > before and not co.expansion and count==1,"玩家经理可独立开启，自动入账与一张通知")
	var after := s.ledger.sequence
	var paid_window := Rules.cash_point(s.ledger)
	s.enterprise.review(s)
	check(s.ledger.sequence==after and same_accounts(s),"同周期重审不重复分红且账目守恒")
	var replay_errors := Rules.no_payment(paid_window, Rules.cash_point(s.ledger))
	check(replay_errors.is_empty(), "已结算分红再次审核没有任何账户、分录或外部流量变化：" + ";".join(replay_errors))
	_screen.restore_time()
	_screen.queue_free()
	await process_frame

func _npc_loop() -> void:
	var s := UniverseState.create_new()
	var f := s.economy.fleet
	for well in s.wells:
		s.set_danger(well,0)
	var ship: ConvoyState = f.ships.iron
	f.ships.clear()
	f.ships[ship.id] = ship
	ship.well = &"ember_gate"
	ship.station = M
	ship.planned_destination = &"amber_forge"
	ship.planned_station = P
	var mine := s.market_for(M)
	var forge := s.market_for(P)
	mine.configure_entry(IRON,36,32,8,0.6)
	forge.configure_entry(IRON,36,0,32,2.1)
	var r := s.governance.region(&"amber_forge")
	var before_tax: int = r.activity.tax
	f.dispatch(s,ship)
	check(ship.origin_station==M and ship.destination_station==P and ship.commodity==IRON,"NPC 从真实分站装矿，目的为实际加工站")
	var qty := ship.quantity
	for i in 31:
		s.economy.step_second(s)
	check(ship.phase==ConvoyState.Phase.DOCKED and ship.station==P and forge.stock_of(IRON)==qty,"后台航次结束在真实泊位并入库")
	var history: Dictionary = ship.history.front()
	check(history.from_station==M and history.to_station==P and history.receipt.well==&"amber_forge"
		and r.activity.tax==before_tax+history.receipt.tax,"航次、税区和实际站点一致")
	var stamp := s.ledger.sequence
	f.arrive(s,ship,ship.trip)
	check(stamp==s.ledger.sequence and forge.stock_of(IRON)==qty,"重复抵达回调不重入")
	# 让同一舰队承接真实出价，而非测试直调接受函数。
	var tr := s.governance.region(W)
	s.ledger.external(tr.treasury,850,"测试拨款")
	s.supply.advance(s,1)
	forge.configure_entry(PART,88,20,8,0.45)
	ship.planned_destination = W
	ship.planned_station = Y
	f.dispatch(s,ship)
	check(ship.contract==CivilianSupply.CONTRACT_ID and ship.quantity==CivilianSupply.CONTRACT_QTY,"NPC 真正接单装货")
	check(s.supply.shipment_ref == "%s/%d" % [ship.id,ship.trip]
		and not s.supply.contract_quote(s,Y,PART,6),"在途订单不能被其他船或玩家重复认领")
	var notice := []
	s.tablet.messages.posted.connect(func(row: Dictionary):
		if row.get("economic_ref","") == CivilianSupply.CONTRACT_ID:
			notice.append(ship.phase==ConvoyState.Phase.DOCKED and ship.quantity==0 and ship.contract.is_empty()
				and not ship.history.is_empty() and ship.history.front().contract==CivilianSupply.CONTRACT_ID
				and s.supply.trace.front().ref==CivilianSupply.CONTRACT_ID and tr.procurement_deliveries==1))
	s.ledger.external(CivilianSupply.CONTRACT_ACCOUNT, -1, "测试认领后的短款")
	for i in 31:
		s.economy.step_second(s)
	for balance: int in [659, 661]:
		s.ledger.external(CivilianSupply.CONTRACT_ACCOUNT, balance - s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT), "测试已认领托管边界")
		var sequence := s.ledger.sequence
		f.arrive(s, ship, ship.trip)
		check(s.ledger.sequence == sequence and ship.quantity == CivilianSupply.CONTRACT_QTY and ship.contract == CivilianSupply.CONTRACT_ID
			and s.supply.procurement == CivilianSupply.Procurement.OPEN and notice.is_empty(), "已认领合同差一元时不得转为现货")
	s.ledger.external(CivilianSupply.CONTRACT_ACCOUNT, -1, "恢复认领运单的真实合同款")
	f.arrive(s, ship, ship.trip)
	check(notice==[true],"企业采购通知在航次、税务、运单清理与真实交付痕迹之后")
	check(s.supply.procurement_seller==ship.company and tr.procurement_deliveries==1
		and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==0 and same_accounts(s),"NPC 航次实际履约，金库和服务指标闭环")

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

func _secondary_scene() -> void:
	RpgSession.start_new_session()
	for frame in 8:
		await process_frame
	var s := RpgSession.state
	var f := s.economy.fleet
	var ship: ConvoyState = f.ships.iron
	f.ships.clear()
	f.ships[ship.id] = ship
	ship.well = &"ember_gate"
	ship.station = M
	ship.planned_destination = &"amber_forge"
	ship.planned_station = P
	s.market_for(M).configure_entry(IRON,36,32,8,0.6)
	s.market_for(P).configure_entry(IRON,36,0,32,2.1)
	f.dispatch(s,ship)
	check(RpgSession.enter_gravity_well(&"ember_gate"),"进入正式烬门实景")
	for frame in 8:
		await process_frame
	var ground := current_scene as GravityWellGround
	if not ground:
		check(false,"烬门正式场景未加载")
		return
	var port := ground._traffic.endpoint(ship)
	var node := _host_convoy(ground, ship.id)
	var info: Dictionary = s.world.ship_info_for("convoy:%s" % String(ship.id))
	check(port != null and port.entity_id == M and port != ground._station
		and node != null and ship.physical
		and String(info.get("location", "")) == "flying"
		and int(info.get("well", 0)) == s.world.well_native_id(&"ember_gate"),
		"NPC 船体从主站以外的灰烬泊位物化")
	if not port:
		return
	ground._player.global_position = port.global_position + Vector2(260,0)
	ground.request_dock()
	for frame in 3:
		await process_frame
	var tablet := ground.notification_tablet()
	var trade := tablet.get_active_app_node() as TradePanel if tablet else null
	check(s.docked_station_id == M and trade and trade._station_id == M and trade._supply.visible,
		"真实靠泊操作打开分站交易所和生产条")
	if tablet:
		tablet.restore_time()

func _expiry() -> void:
	var s := UniverseState.create_new()
	var r := s.governance.region(W)
	s.ledger.external(r.treasury,750,"测试拨款")
	var before := s.ledger.cash(r.treasury)
	s.supply.advance(s,1)
	var old_quote := s.supply.contract_quote(s,Y,PART,6)
	s.current_well_id = W
	s.docked_station_id = Y
	s.cargo[PART] = CivilianSupply.CONTRACT_QTY
	var signed := s.preview_sell(Y, PART, CivilianSupply.CONTRACT_QTY, UniverseState.SaleIntent.TENDER)
	check(signed.ok and signed.get("contract") == CivilianSupply.CONTRACT_ID, "在到期前以实际港口和足额库存获得采购签字单")
	s.supply.advance(s,s.supply.deadline)
	check(old_quote != null and s.supply.procurement==CivilianSupply.Procurement.EXPIRED
		and s.ledger.cash(r.treasury)==before and r.procurement_deliveries==0,"逾期资金完全退回，不改善指标")
	check(r.activity.procurement_reserved==CivilianSupply.CONTRACT_TOTAL
		and r.activity.procurement_refund==CivilianSupply.CONTRACT_TOTAL,"财政周期单独记托管和退回")
	check(not s.supply.contract_quote(s,Y,PART,6),"过期报价不能支付")
	if signed.ok:
		var rejected_point := Rules.cash_point(s.ledger)
		var cargo_before := s.cargo_qty(PART)
		var stock_before := s.market_for(Y).stock_of(PART)
		var denied := s.sell_commodity(Y, PART, CivilianSupply.CONTRACT_QTY, signed.signature, UniverseState.SaleIntent.TENDER)
		var errors := Rules.no_payment(rejected_point, Rules.cash_point(s.ledger))
		check(not denied.ok and denied.get("stale", false) and errors.is_empty()
			and s.cargo_qty(PART) == cargo_before and s.market_for(Y).stock_of(PART) == stock_before,
			"已过期签字单不能变成现货成交、写账或移交库存：" + ";".join(errors))

func _people() -> void:
	var s := UniverseState.create_new()
	check(PersonDirectory.validate(s).is_empty(),"所有正式人物引用有效")
	check(PersonDirectory.for_interactable(&"npc_lingyin")=="lingyin"
		and PersonDirectory.for_interactable(&"anonymous_customer").is_empty(),"具名互动归一但匿名人群无需记录")
	var q := s.quest_for(&"quest_startup_cells")
	check(q.giver_person_id==&"xingjian" and PersonDirectory.title(s,"xingjian")=="小明","剧情和任职复用同一人 ID")
	s.people.erase("xingjian")
	check(PersonDirectory.validate(s).has("quest/quest_startup_cells → xingjian"),"漏注册人员有明确诊断")

func _natural() -> void:
	for seed in [9,47,131]:
		var s := UniverseState.create_new(seed)
		advance(s,180)
		var tracks := 0
		for ship: ConvoyState in s.economy.fleet.ships.values():
			tracks += ship.history.filter(func(trip: Dictionary) -> bool: return trip.get("from_station","") == M or trip.get("to_station","") == M).size()
		print("coherent natural seed=",seed," mined=",s.supply.mined," production=",s.supply.plant.batches,
			" procurement=",s.supply.procurement," match_mine_last20=",tracks)
		check(s.supply.mined > 0 and s.supply.plant.batches > 0 and same_accounts(s),"自然种子经济可运行")


## E01：固定 seed 的可比较业务投影（只读；不建第二个模拟器，大整数不经浮点 JSON 往返）。
func _projection_text(s: UniverseState) -> String:
	return JSON.stringify(_projection_value(s))


func _projection_value(s: UniverseState) -> Dictionary:
	var balances := []
	for account in s.ledger.balances:
		balances.append([str(account), int(s.ledger.balances[account])])
	var journal := []
	for account in s.ledger.journal.entries:
		for row: Dictionary in s.ledger.journal.entries[account]:
			journal.append([str(account), int(row.get("seq", 0)), int(row.get("cycle", 0)),
				str(row.get("src", "")), str(row.get("dst", "")), int(row.get("amount", 0)),
				str(row.get("reason", "")), str(row.get("ref", ""))])
	var regions := []
	for wid in s.governance.regions:
		var region := s.governance.regions[wid] as RegionalState
		regions.append([str(wid), region.tax_bps, int(region.activity.get("tax", 0)),
			int(region.activity.get("share", 0)), int(region.activity.get("retained", 0)),
			int(region.activity.get("closing", 0)), int(region.procurement_deliveries), str(region.treasury)])
	var markets := []
	for station in s.markets:
		var market := s.market_for(station) as StationMarketState
		var entries := []
		for cid in market.entries:
			entries.append([str(cid), int(market.entries[cid]["stock"]), int(market.entries[cid]["target_stock"])])
		markets.append([str(station), str(market.company_id), entries])
	var trace := []
	for row: Dictionary in s.supply.trace:
		trace.append([int(row.id), int(row.cycle), str(row.action), str(row.station), str(row.item),
			int(row.quantity), str(row.ref), int(row.gross), int(row.tax), int(row.net)])
	var fleet := []
	for id in s.economy.fleet.ships:
		var c := s.economy.fleet.ships[id] as ConvoyState
		fleet.append([str(id), c.trip, int(c.phase), c.fee, c.remaining, c.quantity,
			str(c.well), str(c.destination), str(c.station), str(c.contract), str(c.commodity)])
	var notices := []
	for row: Dictionary in s.tablet.messages.entries:
		notices.append([int(row.id), str(row.kind), str(row.get("economic_ref", "")),
			str(row.target.app), str(row.target.page), str(row.target.filter_id), str(row.target.subject)])
	return {
		"clock": [s.clock.cycle, s.clock.seconds, s.clock.remainder],
		"ledger": [s.ledger.cycle, s.ledger.sequence, s.ledger.net, balances, journal],
		"regions": regions,
		"markets": markets,
		"supply": [s.supply.deposit, s.supply.mined, s.supply.plant.stage, s.supply.plant.batches,
			s.supply.yard.stage, s.supply.yard.batches, s.supply.procurement, s.supply.deadline,
			s.supply.hull_serial, s.supply.delivered_hull, s.supply.commissioned, trace],
		"fleet": fleet,
		"equity": [s.equity.revision, s.equity.owners],
		"notices": notices,
		"rng": [s.economy.rng.seed, s.economy.rng.state],
	}


func _observations() -> void:
	for seed: int in [47, 9, 131]:
		var s := UniverseState.create_new(seed)
		var fresh := _projection_text(s)
		check(not fresh.is_empty(), "E01 %d 新局投影" % seed)
		var quote := s.preview_sell(P, IRON, 2)
		s.preview_buy(M, IRON, 2)
		check(not quote.is_empty() and _projection_text(s) == fresh, "E01 %d 交易预览不写状态" % seed)
		var rejected := s.sell_commodity(P, IRON, 2)
		check(not rejected.ok and _projection_text(s) == fresh, "E01 %d 失败交易没有部分结算" % seed)
		s.advance_time(12.0)
		var after_12 := _projection_text(s)
		check(after_12 != fresh, "E01 %d 跨 12 秒状态变化" % seed)
		var stepwise := UniverseState.create_new(seed)
		for i in 12:
			stepwise.advance_time(1.0)
		check(_projection_text(stepwise) == after_12, "E01 %d 周期相同的快进与逐秒观察一致" % seed)
		for i in 3:
			s.advance_time(12.0)
		var multi := _projection_text(s)
		var delivered := false
		for ship: ConvoyState in s.economy.fleet.ships.values():
			if ship.history.is_empty():
				continue
			var stamp := _projection_text(s)
			s.economy.fleet.arrive(s, ship, int(ship.history.front().trip))
			check(_projection_text(s) == stamp, "E01 %d 同一交货不重复结算" % seed)
			delivered = true
			break
		check(delivered, "E01 %d 多周期内有实际交付可复核" % seed)
		var saved := RpgSaveStore.snapshot(s)
		check(saved.ok, "E01 %d 写档快照成功" % seed)
		if not saved.ok:
			continue
		var loaded := RpgSaveStore.from_snapshot(saved.data)
		check(loaded.ok, "E01 %d 写档可读" % seed)
		if not loaded.ok:
			continue
		var reloaded: UniverseState = loaded.state
		var before_reload := _projection_value(s)
		var after_reload := _projection_value(reloaded)
		for key in before_reload:
			if JSON.stringify(before_reload[key]) != JSON.stringify(after_reload[key]):
				print("E01 DIFF seed=", seed, " key=", key)
				print("  before=", JSON.stringify(before_reload[key]).substr(0, 400))
				print("  after =", JSON.stringify(after_reload[key]).substr(0, 400))
		check(_projection_text(reloaded) == multi, "E01 %d 写档再读业务投影一致" % seed)
		reloaded.advance_time(12.0)
		var continued := _projection_text(reloaded)
		check(continued != multi, "E01 %d 读档继续推进" % seed)
		print("E01 seed=", seed, " fresh=", fresh.sha256_text(), " after12=", after_12.sha256_text(),
			" multi=", multi.sha256_text(), " continued=", continued.sha256_text())
