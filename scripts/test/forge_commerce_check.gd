extends "res://scripts/test/supply_route_playthrough_check.gd"

const CASH_OWNER := ForgeCommerce.OWNER
const CASH_EARNED := ForgeCommerce.EARNED
const FORGE_PRIVATE := "user://voyager_forge_private_processing.sav"
const FORGE_SOLD := "user://voyager_forge_private_two_sales.sav"

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_FORGE_COMMERCE_STAGE")
	match mode:
		"natural": _no_player()
		"guards": _fault_checks()
		"write": await _first_lot()
		"resume": await _sell_and_reinvest()
		"done": await _recheck_sold()
		_: check(false,"需要 natural、guards、write、resume 或 done")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("forge_commerce/"+mode)

func _no_player() -> void:
	for seed in [9,47,131,56]:
		var s := UniverseState.create_new(seed)
		advance(s,360)
		var pilot := s.forge_commerce
		check(pilot.batch==0 and pilot.owned_inputs.is_empty() and pilot.owned_output==0 and s.ledger.cash(CASH_EARNED)==0 and pilot.valid_state(s),
			"种子 %d 无玩家交易就不开私单，没有开局资产或空收入"%seed)
		check(s.supply.plant.batches>0 and s.supply.procurement==CivilianSupply.Procurement.FULFILLED and same_accounts(s),
			"种子 %d 的普通三叉产出和原双潮公共采购仍正常"%seed)
		print("FORGE PRIVATE seed=",seed," civilian batches=",s.supply.plant.batches," dedicated paid orders=",pilot.batch)

func _fault_checks() -> void:
	var s := UniverseState.create_new()
	var pilot := s.forge_commerce
	var buyer := s.equity.companies[CASH_OWNER] as CompanyState
	var stamp := s.ledger.sequence
	var market := _public(s)
	check(pilot.input_quote(s).code==&"berth" and pilot.product_quote(s).code==&"berth","离开实际三叉泊位不能向专营柜台买卖")
	# Isolated fault fixture only; the separately exercised player path never assigns cargo/cash or station.
	s.current_well_id = ForgeCommerce.WELL
	s.docked_station_id = ForgeCommerce.STATION
	check(pilot.input_quote(s).code==&"cargo","即使靠港，未持有实物也买不到进料订单")
	s.cargo[ORE] = 3
	s.cargo[CELL] = 1
	var old := pilot.input_quote(s)
	check(old.ok and old.retained==s.enterprise.reserve(s,buyer) and s.ledger.sequence==stamp,"报价只读，真实船队义务的现有准备金不变")
	var available := s.ledger.cash(CASH_OWNER)-int(old.retained)+1
	check(s.ledger.transfer(String(CASH_OWNER),"float",available,"隔离测试：占用经营金","guard/reserve"),"独立控制样本消除可用公司预算")
	stamp = s.ledger.sequence
	check(pilot.input_quote(s).code==&"cash" and not pilot.accept_inputs(s,old.signature).ok \
		and s.ledger.sequence==stamp and s.cargo_qty(ORE)==3 and _public(s)==market,"控制公司经营留存，挑战不扣款或搬货")
	check(s.ledger.transfer("float",String(CASH_OWNER),available,"隔离测试：归还经营金","guard/reserve"),"独立控制样本归还原余额")
	var title := s.facilities.titles[FORGE] as FacilityTitle
	s.set_operator(FORGE,&"stlg")
	check(pilot.input_quote(s).code==&"berth" and not pilot.accept_inputs(s,old.signature).ok,"运营方和设施所有者分离时不挪用钱包")
	s.set_operator(FORGE,CASH_OWNER)
	title.serial += 1
	stamp = s.ledger.sequence
	check(pilot.accept_inputs(s,old.signature).code==&"stale" and s.ledger.sequence==stamp,"产权版本变更会拒绝已有确认单")
	var position := pilot.input_quote(s)
	check(pilot.accept_inputs(s,position.signature).ok,"控制样本完成交货后可试挂起")
	if pilot.phase!=ForgeCommerce.Phase.PROCESSING: return
	title.owner = &"qiming_commerce"
	advance(s,3)
	check(pilot.owned_inputs==ForgeCommerce.INPUTS and pilot.phase==ForgeCommerce.Phase.PROCESSING and pilot.valid_state(s)
		and pilot.product_quote(s).code==&"berth","产权改变时不生产或交付给别的人，保存仍保有真实已付款物料")
	title.owner = CASH_OWNER
	title.serial += 1
	advance(s,1)
	check(pilot.phase==ForgeCommerce.Phase.PRODUCT and pilot.owned_output==3 and s.ledger.cash(CASH_EARNED)==0,
		"原运营权恢复后合法验收，未出售不确认收入")
	var paid_ledger := s.ledger.sequence
	check(not pilot.deliver_output(s,[]).ok and s.ledger.sequence==paid_ledger and s.cargo_qty(PART)==0,"不能绕过实际报价确认")

func _first_lot() -> void:
	var old_name := OS.get_environment("VOYAGER_AUTHENTIC_V11")
	var checksum := FileAccess.get_sha256(old_name)
	var old := RpgSaveStore.read(old_name)
	check(old.ok and old.get("migrated_from")==11 and not checksum.is_empty() and FileAccess.get_sha256(old_name)==checksum,
		"真正的正式 v11 待卸旧档可迁移，原文件不重写")
	if old.ok:
		var legacy: UniverseState = old.state
		var iron := legacy.economy.fleet.ships[CivilianOreLift.VESSEL] as ConvoyState
		check(CivilianOreLift.waiting_for_market(iron) and iron.quantity>=6 and legacy.forge_commerce.batch==0 \
			and legacy.ledger.cash(CASH_EARNED)==0,"不篡改灰烬船/托管或给旧市场库存确权")
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var co := s.equity.companies[CASH_OWNER] as CompanyState
	check(s.credits==UniverseState.INITIAL_CREDITS and s.ledger.cash(CASH_OWNER)==5000 and s.enterprise.reserve(s,co)==1200,
		"标准新局，不改注册公司的开局经营金或备用金额")
	var quest := await _xingjian()
	check(quest,"从实际对话接受既有取货委托")
	if not quest: return
	var refuel := await _dock(POWERPORT)
	if not refuel or not _trade(refuel,CELL,4,true): return
	if not await _travel(&"qiming_hub") or not _dock_ground(&"qiming_station"): return
	await _frames()
	var money := s.credits
	var rewarded := await _xingjian()
	check(rewarded and s.credits==money+950 and s.cargo_qty(CELL)==0,"靠实际完成的委托增加可用买货款，非测试注资")
	if not rewarded: return
	refuel = await _dock(POWERPORT)
	if not refuel or not _trade(refuel,ORE,6,true) or not _trade(refuel,CELL,2,true): return
	var trade := await _dock(FORGE)
	if not trade: return
	var desk := _open_desk(trade)
	if not desk: return
	var pilot := s.forge_commerce
	var offer := pilot.input_quote(s)
	check(offer.ok and offer.payer==CASH_OWNER and s.ledger.cash(CASH_EARNED)==0,"真实贸易 UI 显示首批从已存在的企业账户支出")
	if not offer.ok: return
	(desk.get_node("%Action") as Button).pressed.emit()
	var expiry := desk.get_node("%Expiry") as Label
	check(expiry.is_visible_in_tree() and expiry.text.contains("本经营周期"),"实际确认单告知只在一周期内有效")
	var held_quote := desk._signed.duplicate()
	advance(s,1)
	var sequence := s.ledger.sequence
	(desk.get_node("%Confirm") as Button).pressed.emit()
	check((desk.get_node("%Confirm") as Button).disabled and not pilot.accept_inputs(s,held_quote).ok \
		and s.ledger.sequence==sequence and s.cargo_qty(ORE)==6,"实机一期后作废报价不发生第二步自动扣款")
	(desk.get_node("%Cancel") as Button).pressed.emit()
	offer = pilot.input_quote(s)
	money = s.credits
	var firm := s.ledger.cash(CASH_OWNER)
	var before := _public(s)
	var total := s.ledger.net
	var note := _button_checkout(desk)
	check(note and pilot.phase==ForgeCommerce.Phase.PROCESSING and pilot.owned_inputs==ForgeCommerce.INPUTS and pilot.owned_output==0,
		"真实签单封存来自玩家实物，不能立刻出售成品")
	if pilot.phase!=ForgeCommerce.Phase.PROCESSING: return
	check(s.cargo_qty(ORE)==3 and s.cargo_qty(CELL)==1 and s.credits==money+pilot.last_input.net \
		and s.ledger.cash(CASH_OWNER)==firm-pilot.last_input.gross and s.ledger.cash(CASH_EARNED)==0 \
		and _valid_tax(s,pilot.last_input) and s.ledger.net==total and _public(s)==before,
		"首批库存、玩家实收、企业扣款和实际地方税准确；公共库存及采购未变")
	sequence = s.ledger.sequence
	check(not pilot.accept_inputs(s,offer.signature).ok and s.ledger.sequence==sequence,"重复提交首批不再消费原料、清算或纳税")
	var saved := RpgSession.save_game(FORGE_PRIVATE)
	check(saved.ok,"实际会话保存有付款和原料的封存批次："+saved.get("reason",""))
	if not saved.ok: return
	var file := FileAccess.open(FORGE_PRIVATE,FileAccess.READ)
	check(file and file.get_32()==RpgSaveStore.MAGIC and file.get_32()==RpgSaveStore.VERSION,"持久化用与实验版不同的正式版本")
	var snapshot := RpgSaveStore.snapshot(s)
	check(snapshot.ok and not RpgSaveStore.from_snapshot(snapshot.data.duplicate(true),11).ok \
		and not RpgSaveStore.from_snapshot(snapshot.data.duplicate(true),12).ok \
		and not RpgSaveStore.from_snapshot(snapshot.data.duplicate(true),13).ok,
		"拒绝伪装为正式 v11 或为未收录实验 12/13 的新交易图")
	var fake: Dictionary = snapshot.data.duplicate(true)
	fake.state.fields.forge_commerce.fields.owned_output = 1
	check(not RpgSaveStore.from_snapshot(fake).ok and RpgSession.state==s,"处理中夹带成品的存档被拒，不替换有效会话")

func _sell_and_reinvest() -> void:
	var result := RpgSession.continue_saved_game(FORGE_PRIVATE)
	check(result.ok,"另一进程用正式会话加载相同已付款批次："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var pilot := s.forge_commerce
	check(s.docked_station_id==FORGE and pilot.phase==ForgeCommerce.Phase.PROCESSING \
		and pilot.owned_inputs==ForgeCommerce.INPUTS and pilot.batch==1 and pilot.earned_total==0,
		"在同一实际站点恢复制造中的实货，不提前释放或记收入")
	advance(s,1)
	check(pilot.phase==ForgeCommerce.Phase.PROCESSING and not pilot.product_quote(s).ok,"提前一周期仍不可买")
	advance(s,1)
	check(pilot.phase==ForgeCommerce.Phase.PRODUCT and pilot.owned_inputs.is_empty() and pilot.owned_output==3 \
		and s.ledger.cash(CASH_EARNED)==0,"投料用完恰好验收三件，待交易不记钱")
	var desk := await _reopen_desk()
	if not desk: return
	var first := _buy_private(s,desk)
	if not first: return
	var first_income: int = pilot.last_sale.net
	var first_cost: int = pilot.last_input.gross
	var pricing: Dictionary = s.market_for(FORGE).entries[ORE]
	var old_base: int = pricing.base_price
	pricing.base_price = 200
	var high := pilot.input_quote(s)
	var sequence := s.ledger.sequence
	var cargo_count := s.cargo_qty(ORE)
	check(high.code==&"cash" and high.get("payer","")==CASH_EARNED and not pilot.accept_inputs(s,high.get("signature",[])).ok \
		and s.ledger.sequence==sequence and s.cargo_qty(ORE)==cargo_count,"隔离高价报价证明实收不足时不偷用企业开局经营金")
	pricing.base_price = old_base
	desk.bind(s)
	var replenish := pilot.input_quote(s)
	for t in 20:
		if replenish.ok: break
		advance(s,1)
		replenish = pilot.input_quote(s)
	check(replenish.ok and replenish.payer==CASH_EARNED and s.ledger.cash(CASH_EARNED)==first_income,
		"现实报价允许用首批真正卖到的钱而非公司最初持有款采购新实物")
	if not replenish.ok: return
	var firm := s.ledger.cash(CASH_OWNER)
	var before := _public(s)
	var money := s.credits
	check(_button_checkout(desk) and pilot.batch==2 and pilot.owned_inputs==ForgeCommerce.INPUTS,"通过同一实际柜台签第二批原料单")
	if pilot.batch!=2: return
	var inv := pilot.last_input
	check(inv.from==CASH_EARNED and int(inv.gross)<=first_income and pilot.reinvested_total==inv.gross \
		and s.ledger.cash(CASH_EARNED)==first_income-inv.gross and s.ledger.cash(CASH_OWNER)==firm \
		and s.credits==money+inv.net and _valid_tax(s,inv) and _public(s)==before \
		and s.cargo_qty(ORE)==0 and s.cargo_qty(CELL)==0,"再投入只出已实收专账，现金、税和第二组原料同步守恒")
	print("FORGE REINVEST first_cost=",first_cost," first_net=",first_income," replacement=",inv.gross," extra=",s.ledger.cash(CASH_EARNED))
	advance(s,2)
	if not _buy_private(s,desk): return
	check(pilot.batch==2 and s.cargo_qty(PART)==6 and pilot.phase==ForgeCommerce.Phase.INPUTS \
		and pilot.earned_total==first_income+pilot.last_sale.net and pilot.valid_state(s) and same_accounts(s),
		"真实购买了两批共六件，权益和第二次收入查得到账本，非免费赠送")
	var save := RpgSession.save_game(FORGE_SOLD)
	check(save.ok,"保存真实已支付两批状态："+save.get("reason",""))

func _recheck_sold() -> void:
	var result := RpgSession.continue_saved_game(FORGE_SOLD)
	check(result.ok,"第三个独立进程恢复两次实收存档："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var pilot := s.forge_commerce
	var mark := s.ledger.sequence
	var earned := s.ledger.cash(CASH_EARNED)
	var firm := s.ledger.cash(CASH_OWNER)
	var pub := _public(s)
	var receipt := pilot.last_sale.duplicate()
	check(s.cargo_qty(PART)==6 and pilot.batch==2 and pilot.owned_output==0 and _valid_tax(s,receipt),
		"已结批次没有再次释放货物，原税保持一条")
	check(not pilot.deliver_output(s,[]).ok and not pilot.accept_inputs(s,[]).ok and s.ledger.sequence==mark \
		and s.ledger.cash(CASH_OWNER)==firm and s.ledger.cash(CASH_EARNED)==earned and _public(s)==pub,
		"重复买和领料确认不能重复记钱、税或移动公共库")
	check(s.ledger.cash(CASH_EARNED)==pilot.earned_total-pilot.reinvested_total \
		and not s.ledger.sources.has("sys:调试调整") and same_accounts(s),"累计现金与原真实资金来源保持可追溯")

func _open_desk(trade: TradePanel) -> ForgeCommerceDesk:
	var desk := trade._forge_desk
	check(desk!=null and desk.is_visible_in_tree(),"真实三叉大宗交易页内独立的私有批次柜台")
	if desk:
		var expand := desk.get_node("%Expand") as Button
		expand.button_pressed = true
	return desk

func _reopen_desk() -> ForgeCommerceDesk:
	if current_scene is StationInterior:
		(current_scene as StationInterior)._open_trade_panel()
		await _frames()
	var tablet := _tablet()
	var trade := tablet.get_active_app_node() as TradePanel if tablet else null
	check(trade!=null,"实际非步行站接入的平板在存档恢复后重新打开贸易页")
	return _open_desk(trade) if trade else null

func _button_checkout(desk: ForgeCommerceDesk) -> bool:
	var confirm := desk.get_node("%Confirm") as Button
	(desk.get_node("%Action") as Button).pressed.emit()
	if desk._signed.is_empty() or confirm.disabled: return false
	confirm.pressed.emit()
	return (desk.get_node("%Feedback") as Label).visible

func _buy_private(s: UniverseState,desk: ForgeCommerceDesk) -> bool:
	var pilot := s.forge_commerce
	var offer := pilot.product_quote(s)
	check(offer.ok and offer.receipt.gross<=s.credits,"用户拥有实际信用点和货舱可支付整批公司商品")
	if not offer.ok: return false
	var funds := s.credits
	var firm := s.ledger.cash(CASH_OWNER)
	var earned := s.ledger.cash(CASH_EARNED)
	var total := s.ledger.net
	var before := _public(s)
	var units := s.cargo_qty(PART)
	var success := _button_checkout(desk)
	var receipt := pilot.last_sale
	var book := _journal(s,String(CASH_OWNER),receipt.get("ref",""))
	var retained := _journal(s,CASH_EARNED,receipt.get("ref",""))
	check(success and pilot.phase==ForgeCommerce.Phase.INPUTS and s.cargo_qty(PART)==units+3 \
		and s.credits==funds-receipt.gross and s.ledger.net==total and s.ledger.cash(CASH_OWNER)==firm \
		and s.ledger.cash(CASH_EARNED)==earned+receipt.net and _public(s)==before \
		and _valid_tax(s,receipt) and book.size()==2 and retained.size()==1 \
		and book.any(func(row: Dictionary) -> bool: return row.src=="player" and row.dst==CASH_OWNER and row.amount==receipt.net) \
		and retained[0].src==CASH_OWNER and retained[0].dst==CASH_EARNED,
		"私有成交只从实际玩家支付，经营方收款后专账划转一次，单税，无公共货物")
	print("FORGE ACTUAL SALE ",JSON.stringify(receipt))
	var mark := s.ledger.sequence
	check(not pilot.deliver_output(s,offer.signature).ok and s.ledger.sequence==mark,"重放原实际购买单不重付")
	return success and pilot.phase==ForgeCommerce.Phase.INPUTS

func _valid_tax(s: UniverseState, receipt: Dictionary) -> bool:
	var rows := _journal(s,s.governance.region(ForgeCommerce.WELL).treasury,receipt.ref)
	return receipt.tax>0 and receipt.gross-receipt.tax==receipt.net and rows.size()==1 and rows[0].amount==receipt.tax \
		and rows[0].src==receipt.from and rows[0].reason=="商品税 · 地方留存"

func _public(s: UniverseState) -> Array:
	var market := s.market_for(FORGE)
	return [market.stock_of(ORE),market.stock_of(CELL),market.stock_of(PART),s.supply.procurement,
		s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT),s.supply.trace_seq,s.supply.plant.batches,
		s.governance.region(ForgeCommerce.WELL).activity.sales,s.governance.region(ForgeCommerce.WELL).activity.units]
