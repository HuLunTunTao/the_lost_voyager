extends "res://scripts/test/parts_delivery_test_kit.gd"

const LISTED := &"qiming_commerce"
const CARRIER := &"stlg"
const SEEDS := [9,47,131]
const UNITS := 2
const T1_FILLS := {9:60,47:61,131:62}
var _legacy := false

func _run() -> void:
	RpgSession.set_process(false)
	_legacy = OS.get_environment("VOYAGER_MARKET_FACT_BASELINE")=="1"
	var stage := OS.get_environment("VOYAGER_MARKET_FACT_STAGE")
	for seed: int in SEEDS:
		SimRng.lock_to(seed)
		match stage:
			"write": await _buy_and_observe(seed)
			"resume": await _resume_and_sell(seed)
			"reopen": await _reopen_settled(seed)
			_: check(false,"write/resume/reopen")
		_close()
		if current_scene: current_scene.queue_free()
		await process_frame
	SimRng.unlock()
	done("market_fact/"+stage)

func _slot(label: String, seed: int) -> String:
	return "user://market_fact_%s_%03d.sav" % [label,seed]

func _stock(ticker: StringName = LISTED) -> SpaceNetPanel:
	var host := current_scene as StationInterior
	if not host: return null
	var req := TabletOpenRequest.new(&"finance",&"link",String(ticker))
	req.page = &"stock"
	host.open_tablet(&"finance","",req)
	await _frames()
	var shell := _tablet()
	if not shell: return null
	shell._navigate(req)
	await process_frame
	var finance := shell.get_active_app_node() as SpaceNetPanel
	check(finance!=null and finance.exchange.ticker==ticker and finance.exchange.is_visible_in_tree(),
		"从实际空间站平板证券交易页打开指定上市标的")
	return finance

func _buy_and_observe(seed: int) -> void:
	if seed==47:
		RpgSession.start_new_session()
	else:
		var vanilla := UniverseState.create_new(seed)
		check(RpgSaveStore.write(vanilla,_slot("initial",seed)).ok and RpgSession.continue_saved_game(_slot("initial",seed)).ok,
			"正式继续入口加载未干预的普通初始种子")
	await _frames()
	var s := RpgSession.state
	var ui := await _stock()
	if not s or not ui: return
	var ex := s.exchange
	var firm := s.equity.companies[LISTED] as CompanyState
	var fresh_wallet := s.credits
	var seq := s.ledger.sequence
	var signal_events: Array[Dictionary] = []
	var observe := func() -> void:
		var item: Dictionary = s.news_feed[0]
		if item.get("company",&"")==LISTED and item.get("kind",&"")==&"shortage":
			signal_events.append({"cycle":s.clock.cycle,"headline":item.title,"amount":item.amount,"quoted":ex.prices[LISTED],
				"realized":firm.realized,"event_total":firm.operating_result,"firm_cash":s.ledger.cash(LISTED)})
	s.news_changed.connect(observe)
	ui.exchange.quantity.value = UNITS
	var buy := ex.preview_order(s,LISTED,&"buy",UNITS)
	check(buy.price==80 and buy.value==160 and buy.fee==1 and buy.cash==-161
		and s.credits==UniverseState.INITIAL_CREDITS and s.ledger.sequence==seq and ex.trades.is_empty(),
		"真实平板先显示两股当前估算，未成交前个人和公司都没动钱")
	if not _legacy:
		check(ui.exchange.get_node("%EstimateHeading").text.contains("未成交") and ui.exchange.get_node("%QuoteTiming").text.contains(GameCalendar.short_label(0)),
			"报价来源与读取时段、未成交试算各自明显")
	(ui.exchange.get_node("%Buy") as Button).pressed.emit()
	check(ex.trades.size()==1 and ex.trades[0].action==&"buy" and ex.trades[0].price==80
		and s.credits==fresh_wallet-161 and s.ledger.sequence==seq+1 and s.equity.owners[LISTED].get("player")==float(UNITS),
		"真实成交后才扣 161、入账一次并收到股票")
	var company_rows := s.ledger.journal.history(String(LISTED)).duplicate(true)
	advance(s,1)
	s.news_changed.disconnect(observe)
	await _frames()
	var actual: int = ex.prices[LISTED]
	var signal_text: String = ex.history[LISTED][-1].event
	var bits := ui.exchange.get_node("%OperatingFacts") as OperatingFacts
	var quote := ex.preview_order(s,LISTED,&"sell",UNITS)
	check(signal_events.size()==9 and not signal_text.is_empty() and signal_events.back().headline==signal_text and actual==T1_FILLS[seed] and signal_events.back().quoted==59
		and firm.realized==0 and firm.operating_result==-1620 and firm.consolidated_result<0.0
		and s.ledger.cash(LISTED)==0 and s.ledger.journal.history(String(LISTED))==company_rows
		and s.credits==1039 and ex.trades.size()==1,
		"自然排产缺货事件改模拟报价及两种事件汇总，但没有此企业收支、已实现结算或本人卖出")
	var expected_spread := actual*UNITS-160
	check(quote.value==actual*UNITS and quote.basis==160 and quote.fee==1 and quote.cash==quote.value-1
		and quote.realized==expected_spread and ex.pnl(LISTED)==expected_spread,
		"最新报价不替代上一笔80，持仓只产生账面价差")
	if _legacy:
		print("R27 OLD PREVIEW ",seed," ",ui.exchange.estimate.text.replace("\n"," | ")," facts=",bits.get_node("%Profit").text)
	else:
		check(ui.exchange.price.text.contains("%d Cr / 股" % actual) and ui.exchange.get_node("%QuoteTiming").text.contains(GameCalendar.short_label(1))
			and ui.exchange.get_node("%Signal").text.contains(signal_text) and ui.exchange.get_node("%Signal").tooltip_text.contains("不是成交")
			and ui.exchange.estimate.text.contains("预计价差（未扣手续费）%+d" % expected_spread)
			and not ui.exchange.estimate.text.contains("已实现"),
			"报价按周期并列事件；卖出只试算价差，未冒充已实现")
		_fact_ui(ui,&"qiming_commerce",0,-1620,true)
	print("R27 MARKET ",seed," T=",s.clock.cycle," signals=",signal_events.size()," start=",buy.price," current=",actual,
		" operating_event=",firm.operating_result," actual_result=",firm.realized," ledger_rows=",company_rows.size())
	check(RpgSession.save_game(_slot("hold",seed)).ok,"实际持股和当期预警写盘")

func _resume_and_sell(seed: int) -> void:
	var loaded := RpgSession.continue_saved_game(_slot("hold",seed))
	check(loaded.ok,"独立进程读回买入及未兑现价差")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var ui := await _stock()
	if not ui: return
	ui.exchange.quantity.value = UNITS
	var ex := s.exchange
	var preview := ex.preview_order(s,LISTED,&"sell",UNITS)
	var price_at_fill: int = T1_FILLS[seed]
	var cash := price_at_fill*UNITS-1
	var spread := price_at_fill*UNITS-160
	check(s.credits==1039 and ex.pnl(LISTED)==spread and ex.positions[LISTED].qty==UNITS
		and ex.trades.size()==1 and ex.trades[0].price==80 and preview.price==price_at_fill,
		"原80入仓凭条、当前报价与待售持仓同次有效，不在打开时结算")
	var net_before := s.ledger.net
	var seq := s.ledger.sequence
	(ui.exchange.get_node("%Sell") as Button).pressed.emit()
	var fill: Dictionary = ex.trades[0]
	var paid := _journal(s,"player",String(LISTED)+"/sell")
	check(fill.action==&"sell" and fill.price==price_at_fill and fill.value==price_at_fill*UNITS and fill.basis==160 and fill.fee==1
		and fill.cash==cash and fill.realized==spread and not ex.positions.has(LISTED) and s.credits==1039+cash
		and s.ledger.sequence==seq+1 and s.ledger.net==net_before+cash and paid.size()==1 and paid[0].amount==cash and same_accounts(s),
		"普通界面真实卖出同价同费，历史、个人余额、一次证券清算互相对账")
	if _legacy:
		print("R27 OLD FILL ",seed," ",ui.exchange.ledger.text.replace("\n"," | "))
	else:
		check(ui.exchange.ledger.text.contains("2 股 × %d Cr" % price_at_fill) and ui.exchange.ledger.text.contains("现金实记 +%d Cr" % cash)
			and ui.exchange.ledger.text.contains("已成交价差（未扣手续费）%+d" % spread)
			and ui.exchange.ledger.text.contains("2 股 × 80 Cr"),"真实卖出和旧买入各录原价，实际价差不能被旧字段的零覆盖")
	var old_fill := fill.duplicate(true)
	# 快船完成在途首航后留港待命，隔离后续碎星战损对承运公司盈利的影响。
	var fleet := s.economy.fleet.ships
	var resume_cycles := {}
	var stop_cycle := s.clock.cycle + CivilianSupply.CONTRACT_DURATION
	for ship: ConvoyState in fleet.values():
		if ship.company == CARRIER:
			resume_cycles[ship.id] = ship.ready_cycle
			ship.ready_cycle = stop_cycle + 1
	# 矿运可能延迟工厂生产。逐秒推进完整合同期，避免跨周期大步触发战场重同步。
	for i in CivilianSupply.CONTRACT_DURATION * GameClock.PERIOD:
		if s.supply.procurement in [CivilianSupply.Procurement.FULFILLED, CivilianSupply.Procurement.EXPIRED]: break
		if s.supply.shipment_ref.is_empty(): _offer_parts_carrier(s)
		s.advance_time(1.0)
	for id in resume_cycles: fleet[id].ready_cycle = resume_cycles[id]
	await _frames()
	var shipping := s.supply.procurement_receipt
	var true_cargo := s.equity.companies[CARRIER] as CompanyState
	var sale_rows := _journal(s,String(CARRIER),CivilianSupply.CONTRACT_ID)
	var deliveries: Array[Dictionary] = []
	for ship: ConvoyState in fleet.values():
		if ship.company == CARRIER:
			for trip in ship.history:
				if trip.contract == CivilianSupply.CONTRACT_ID: deliveries.append(trip)
	check(s.supply.procurement==CivilianSupply.Procurement.FULFILLED and s.clock.cycle<s.supply.deadline
		and deliveries.size()==1 and deliveries[0].from_station==FORGE and deliveries[0].to_station==YARD
		and deliveries[0].net==647-deliveries[0].cost-deliveries[0].fee and deliveries[0].net>0,
		"唯一一次公共交付由冶炼站运至船坞，扣除进价和航费后仍有盈利")
	check(s.supply.procurement_seller==CARRIER and shipping.gross==660 and shipping.tax==13 and shipping.net==647
		and sale_rows.any(func(row: Dictionary) -> bool: return row.dst==String(CARRIER) and row.amount==647)
		and true_cargo.realized>0, "承运人真实交付、公共合同与实收，和缺货信号不是一类")
	check(ex.trades[0]==old_fill and ex.prices[LISTED]!=old_fill.price and s.credits==1039+cash,
		"随后多个周期的价格变化不重算原成交或凭条净额")
	var saved := RpgSession.save_game(_slot("sold",seed))
	check(saved.ok,"同一场景正式保存真实成交与后续行情")
	print("R27 TRADE ",seed," paid=",old_fill.cash," basis=",old_fill.basis," raw=",old_fill.value-old_fill.basis,
		" post_mark=",ex.prices[LISTED]," listed_firm_realized=",s.equity.companies[LISTED].realized,
		" actual_public_receipt=",shipping," stlg_realized=",true_cargo.realized," cycle=",s.clock.cycle," deadline=",s.supply.deadline)

func _reopen_settled(seed: int) -> void:
	var path := _slot("sold",seed)
	var sha := FileAccess.get_sha256(path)
	var loaded := RpgSession.continue_saved_game(path)
	check(loaded.ok,"第三独立进程重开真正买卖和公共交货收据")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var ui := await _stock()
	if not ui: return
	var seq := s.ledger.sequence
	var original: int = T1_FILLS[seed]
	check(s.supply.procurement_seller==CARRIER and s.supply.procurement_receipt.net==647
		and _journal(s,String(CARRIER),CivilianSupply.CONTRACT_ID).filter(
			func(row: Dictionary) -> bool: return row.dst==String(CARRIER) and row.amount==647).size()==1,
		"重开后公共采购实收凭条仍与唯一一笔入账相符")
	check(s.credits==1038+original*UNITS and s.exchange.trades.size()==2 and s.exchange.trades[0].price==original
		and s.exchange.prices[LISTED]!=original and _journal(s,"player",String(LISTED)+"/sell").size()==1
		and FileAccess.get_sha256(path)==sha,"重开不将最新报价用作历史成交，也不重复结算或写回来源档")
	if not _legacy:
		_fact_ui(ui,LISTED,s.equity.companies[LISTED].realized,s.equity.companies[LISTED].operating_result,true)
	ui.get_node("%EyeTab").pressed.emit()
	ui.select_company(LISTED)
	await _frames()
	var text := ui.eye.detail.text
	var shell := _tablet()
	shell._navigate(TabletOpenRequest.new(&"organization",&"link",KnowledgeRef.key("company",LISTED)))
	await _frames()
	var org := shell.get_active_app_node()
	var labeled := []
	if org:
		for item in org.find_children("*","Label",true,false):
			if item.is_visible_in_tree(): labeled.append(item.text)
	if _legacy:
		print("R27 OLD ORG ",seed," eye=",text," company=",labeled.filter(func(item: String) -> bool: return item.contains("营业损益")))
	else:
		check(text.contains("已实现结算") and not text.contains("合并损益") and org!=null
			and not labeled.any(func(item: String) -> bool: return item.contains("营业损益") or item.contains("合并损益")),
			"股权和组织两处不再将折算事件值称作营业或合并财报")
		var org_card: OperatingFacts
		for part in org.find_children("*","VBoxContainer",true,false):
			if part is OperatingFacts: org_card = part
		check(org_card!=null and org_card.get_node("%Cash").text.contains("未向") and org_card.get_node("%SignalFacts").text.contains("本企业"),
			"组织资料同一事实卡无额外披露现金")
		if org_card:
			org_card.bind(s,&"startup")
			check(org_card.get_node("%Quote").text.contains("未上市"),"未上市/缺数据，不推算市值或报价")
	check(s.ledger.sequence==seq and s.exchange.trades.size()==2,"股权、组织及财务只读页不产生新的订单")

func _fact_ui(ui: SpaceNetPanel,id: StringName,actual: int,events: int,restricted: bool) -> void:
	var card := ui.exchange.get_node("%OperatingFacts") as OperatingFacts
	check(ui.exchange.ticker==id and card.get_node("%Profit").text.begins_with("%+d Cr" % actual)
		and card.get_node("%SignalFacts").text.contains("%+d" % events)
		and (not restricted or card.get_node("%Cash").text.contains("未向")),
		"经营事实只读已实现结算，事件累计另列，未披露现金保持限制")
