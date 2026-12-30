extends "res://scripts/test/supply_route_test_kit.gd"

## 零件交付系列共享夹具：parts / civic_dispute / person_posting 共用。
## 具体用例的 _run、阶段函数与断言留在各自脚本。

const TENDER := UniverseState.SaleIntent.TENDER
const SPOT := UniverseState.SaleIntent.MARKET

## 开局船队可能都在战区。只安排一艘空船，选线、支付、装货和认领均交给正常调度。
func _offer_parts_carrier(s: UniverseState) -> void:
	var fleet := s.economy.fleet
	var carrier := &"parts_carrier"
	if not fleet.ships.has(carrier) and s.market_for(FORGE).stock_of(PART) >= 9:
		fleet.add(s, carrier, "零件货运", &"stlg", s.station_well(FORGE), 8, FORGE)

func _fresh_parts(extra_part := false, restock := false) -> TradePanel:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var from := await _dock(FORGE)
	if not from: return null
	var brief := from._parts_route
	check(is_instance_valid(brief) and not brief.get_node("%Details").visible,"真正驻港平板有独立可折叠出港信息")
	brief.get_node("%Expand").button_pressed = true
	await process_frame
	check(brief.get_node("%Tender").text.contains("尚未拨款") and brief.get_node("%LocalStock").text.contains("现货 0"),
		"新局无零件、无托管，不显示幽灵报价")
	var before := _money(s)
	var held := s.cargo_qty(PART)
	brief.bind(s)
	check(_money(s)==before and s.cargo_qty(PART)==held and s.supply.shipment_ref.is_empty(),
		"展开及刷新不买、不锁货、不占单")
	for wait in 20:
		if s.buy_limits(FORGE,PART).max>=CivilianSupply.CONTRACT_QTY:
			break
		advance(s,1)
	var fits: bool = s.buy_limits(FORGE,PART).max>=CivilianSupply.CONTRACT_QTY
	check(fits and s.supply.plant.batches>=2 and s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY,
		"普通新局的真实生产、玩家初始资金和开放托管构成可选生意")
	if not fits: return null
	var real_quote := s.supply.contract_quote(s,YARD,PART,CivilianSupply.CONTRACT_QTY,"",&"player")
	var before_sale := s.preview_buy(FORGE,PART,CivilianSupply.CONTRACT_QTY)
	var destination_quote := s.governance.quote_sale(s,CivilianSupply.YARD_WELL,
		int(s.market_for(YARD).preview_trade(PART,CivilianSupply.CONTRACT_QTY,false).total))
	check(real_quote!=null and brief.get_node("%Tender").text.contains(GovernanceMoney.amount(real_quote.net))
		and brief.get_node("%Spot").text.contains(GovernanceMoney.amount(destination_quote.net))
		and brief.get_node("%LoadCost").text.contains(GovernanceMoney.amount(before_sale.total)),
		"三叉同屏展示真实补货总额、双潮净额和两种不同价格")
	check(brief.get_node("%Yard").text.contains("8") and brief.get_node("%Route").text.contains("跳"),
		"另列未开工的八件民用船，星图距离只是参考")
	if not _trade(from,PART,CivilianSupply.CONTRACT_QTY,true): return null
	check(brief.get_node("%LoadCost").text.contains("已够 6") and s.supply.shipment_ref.is_empty(),
		"买六组真入舱，没替后续订单预留")
	var aboard := _money(s)
	check(not s.preview_sell(YARD,PART,6,TENDER).ok and not s.sell_commodity(YARD,PART,6,[],TENDER).ok
		and _money(s)==aboard,"有实货但尚未到双潮，不允许远程占单或成交")
	# 首两批耗尽开局矿料。用真实市场补料，不依赖途经战区的运矿船准时抵达。
	if extra_part or restock:
		var mine := await _dock(MINE)
		var ore := 3 if extra_part else 9
		for wait in 6:
			if s.buy_limits(MINE, ORE).max >= ore: break
			advance(s, 1)
		if not mine or not _trade(mine, ORE, ore, true): return null
		from = await _dock(FORGE)
		if not from or not _trade(from, ORE, ore, false): return null
	if extra_part:
		for wait in 12:
			if s.buy_limits(FORGE,PART).max>=1: break
			advance(s,1)
		if not _trade(from,PART,1,true): return null
		check(s.cargo_qty(PART)==7 and s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY,
			"正常等候下一批买到第七件，有真实剩件验证双击不会误售")
	return await _dock(YARD)

func _money(s: UniverseState) -> Array:
	return [s.credits,s.cargo_qty(PART),s.market_for(YARD).stock_of(PART),s.ledger.sequence,
		s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT),s.ledger.cash(s.governance.region(CivilianSupply.YARD_WELL).treasury)]
