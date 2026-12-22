extends "res://scripts/test/forge_commerce_test_kit.gd"

const FACTORY := "user://voyager_r16_paid_third_forge.sav"
const SHIPYARD := "user://voyager_r16_issued_private_parts.sav"
const DELIVERY := "user://voyager_r16_private_components_handover.sav"
const MANIFEST := "user://voyager_r16_manifest.json"

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_PRIVATE_YARD_STAGE")
	match mode:
		"inputs": await _produce(false)
		"early": await _produce(true)
		"yard": await _issue()
		"handover": await _buy_hull()
		"reopen": await _finish()
		_: check(false,"输入 inputs、early、yard、handover 或 reopen")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("private_batch_shipyard/"+mode)

func _produce(early: bool) -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	check(s.credits==UniverseState.INITIAL_CREDITS and s.cargo_qty(PART)==0 and s.forge_commerce.batch==0 and s.ledger.cash(CASH_EARNED)==0,
		"标准新局无样品零件、特殊资金或私有订单")
	var quest := await _xingjian()
	check(quest and s.quest_for(&"quest_startup_cells").status==RpgQuestState.Status.ACTIVE,"在真实中庭对话接任务")
	if not quest: return
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,CELL,4,true): return
	if not await _travel(&"qiming_hub") or not _dock_ground(&"qiming_station"): return
	await _frames()
	var before := s.credits
	var rewarded := await _xingjian()
	check(rewarded and s.credits==before+950 and s.cargo_qty(CELL)==0 and s.cargo_qty(PART)==0,"既有任务真实交货结算，不添加测试信用点")
	if not rewarded: return
	var working := s.credits
	red = await _dock(POWERPORT)
	if not red or not _trade(red,ORE,9,true) or not _trade(red,CELL,3,true): return
	var raw_cost := working-s.credits
	var purchases := _purchases(s)
	check(purchases.size()==3 and s.cargo_qty(ORE)==9 and s.cargo_qty(CELL)==3,"常规实机市场采购仅三笔，取得三批可交付原料")
	var forge := await _dock(FORGE)
	if not forge: return
	var desk := _open_desk(forge)
	if not desk: return
	if not early: advance(s,1)
	var acq: Array = []
	var outputs: Array = []
	for n in range(1,4):
		var q := s.forge_commerce.input_quote(s)
		check(q.ok and q.payer==(CASH_OWNER if n==1 else CASH_EARNED),"真实第 %d 批资金来源正确"%n)
		if not q.ok or not _button_checkout(desk): return
		var bill := s.forge_commerce.last_input.duplicate()
		acq.append(bill)
		check(s.forge_commerce.batch==n and s.forge_commerce.phase==ForgeCommerce.Phase.PROCESSING \
			and s.cargo_qty(PART)==3*(n-1) and _valid_tax(s,bill),"实物缴清、购料税已缴、在制阶段没有多给零件")
		if n==3:
			check(s.cargo_qty(PART)==6 and s.cargo_qty(ORE)==0 and s.cargo_qty(CELL)==0 and _same_purchases(s,purchases),
				"第三批在制时只有两次实际购买的六件成品，九矿三电都已有归属")
			_put({"working":working,"raw":raw_cost,"purchases":purchases,"acq":acq,"paid":outputs})
			var saved := RpgSession.save_game(FACTORY)
			check(saved.ok,"从实际三叉终端保存第三批已付料但未验收："+saved.get("reason",""))
			return
		advance(s,ForgeCommerce.BUILD_TICKS)
		if early:
			var before_sale := desk.get_node("%Replacement") as Label
			check(before_sale.is_visible_in_tree() and before_sale.text.contains("预计专账 554") and before_sale.text.contains("下批原料参考 594") \
				and before_sale.text.contains("差 40") and before_sale.text.contains("不锁价"),
				"实售前预算说明是条件性的，明确本单预计回款不足下一批现价")
		if not _buy_private(s,desk): return
		outputs.append(s.forge_commerce.last_sale.duplicate())
		check(s.cargo_qty(PART)==n*3 and _same_purchases(s,purchases),"一次实机私有购买只多三件，没有额外普通市场采购")
		if early:
			_early_probe(s,desk,bill)
			return

func _early_probe(s: UniverseState,desk: ForgeCommerceDesk,bill: Dictionary) -> void:
	var start := s.forge_commerce.input_quote(s)
	var earned := s.ledger.cash(CASH_EARNED)
	var seq := s.ledger.sequence
	var notice := desk.get_node("%Replacement") as Label
	check(notice.is_visible_in_tree() and notice.text.contains("当前专账 554") and notice.text.contains("差 40") \
		and start.code==&"cash" and start.receipt.gross>earned and not s.forge_commerce.accept_inputs(s,start.signature).ok \
		and s.ledger.sequence==seq and s.cargo_qty(ORE)==6 and s.cargo_qty(CELL)==2,
		"实收 554 与下批报价 594 的差额在柜台显示；经营金没有被偷偷动用")
	var ready_at := -1
	var samples: Array = []
	for i in 64:
		var q := s.forge_commerce.input_quote(s)
		var spot := int((q.receipt as RegionalSaleQuote).gross) if q.has("receipt") else -1
		if samples.is_empty() or samples.back()[1]!=spot: samples.append([s.clock.cycle,spot,q.code])
		if q.ok:
			ready_at = s.clock.cycle
			break
		advance(s,1)
	print("R16 EARLY REINVEST ",JSON.stringify({"initial_cost":bill.gross,"spent_at":bill.cycle,"earned":earned,
		"earliest_affordable_cycle":ready_at,"last_checked":s.clock.cycle,"prices":samples}))
	check(ready_at==48 and s.ledger.cash(CASH_EARNED)==earned and s.forge_commerce.batch==1 and s.cargo_qty(PART)==3,
		"原样种子自然等待 46 个周期才再次付得起，期间不付款、不转移货物")

func _issue() -> void:
	var result := RpgSession.continue_saved_game(FACTORY)
	check(result.ok,"另一进程从正式三叉终端保存位置恢复："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var m := _read_manifest()
	check(s.docked_station_id==FORGE and s.forge_commerce.phase==ForgeCommerce.Phase.PROCESSING \
		and s.forge_commerce.batch==3 and s.forge_commerce.owned_inputs==ForgeCommerce.INPUTS \
		and s.cargo_qty(PART)==6 and _same_purchases(s,m.purchases),"三叉恢复已付封存而不是伪造第三组成品，已购买的六件仍在")
	advance(s,ForgeCommerce.BUILD_TICKS)
	var desk := await _reopen_desk()
	if not desk or not _buy_private(s,desk): return
	m.paid.append(s.forge_commerce.last_sale.duplicate())
	check(s.cargo_qty(PART)==9 and _same_purchases(s,m.purchases) and _private_receipts(s,m),
		"九件来自三张相同法律对手方的实售发票；逐笔 reconcile 玩家卖方款与税而非普通市场取得")
	if not await _travel(&"qiming_hub") or not _dock_ground(&"qiming_station"): return
	await _frames()
	var before := s.credits
	var company := await _charter()
	check(not company.is_empty() and s.credits==before-EnterpriseService.FEE,"由实际玩家现金缴原价登记费，登记原有企业系统")
	if company.is_empty(): return
	m.company = String(company)
	m.fee = before-s.credits
	var yard := await _dock(YARD)
	if not yard: return
	var pick := yard._supply.get_node("%Owner") as OptionButton
	check(pick.selected>=0 and yard._supply._beneficiaries[pick.selected]==company,"真实船厂选择本玩家登记的受益公司")
	if pick.selected<0 or yard._supply._beneficiaries[pick.selected]!=company: return
	(yard._supply.get_node("%Commission") as Button).pressed.emit()
	var stock := s.market_for(YARD)
	check(s.supply.commissioned_for==company and s.supply.yard.stage==IndustryOrder.Stage.MATERIALS \
		and stock.stock_of(PART)==0 and s.cargo_qty(PART)==9,"接单时船坞确实空仓，随后无可混入的旧零件")
	if stock.stock_of(PART)!=0: return
	var cash := s.credits
	if not _trade(yard,PART,8,false): return
	var sale := _trace(s,YARD,&"sell",PART)
	check(sale.quantity==8 and s.cargo_qty(PART)==1 and stock.stock_of(PART)==8 and s.credits==cash+sale.net \
		and _taxed(s,sale,&"twin_tide") and sale.ref!=CivilianSupply.CONTRACT_ID,
		"八件经真实玩家普通销售入空仓，双潮正常纳税，不领取旧六件公共采购款")
	var arrived := s.clock.cycle
	var isolated := true
	for second in GameClock.PERIOD+2:
		if s.supply.yard.stage!=IndustryOrder.Stage.MATERIALS: break
		if stock.stock_of(PART)!=8: isolated=false
		s.advance_time(1.0)
	var issued := _trace(s,YARD,&"materials",CivilianSupply.HULL)
	check(isolated and s.supply.yard.stage==IndustryOrder.Stage.BUILDING and stock.stock_of(PART)==0 \
		and issued.get("inputs",{})=={PART:8} and issued.cycle>arrived and s.cargo_qty(PART)==1 \
		and _same_purchases(s,m.purchases),
		"逐秒证明空仓受领的八件没有被其他来源混入，随后恰好耗尽，玩家另留一件")
	var spot := s.preview_sell(YARD,PART,1)
	check(spot.ok and spot.quantity==1 and s.cargo_qty(PART)==1,"仅记录剩余一件的当时卖方报价，不实际卖出")
	m.yard_sale = sale.duplicate(true)
	m.yard_cash = s.credits
	m.issued = issued.get("ref","")
	m.unrealized_net = int(spot.get("receipt",{}).get("net",0))
	m.isolated = isolated and stock.stock_of(PART)==0
	_budget(m)
	_put(m)
	check(s.credits>=EnterpriseService.PRICE,"原始条件下真实售款与周转完成后够付 1,200 Cr 原船价")
	var saved := RpgSession.save_game(SHIPYARD)
	check(saved.ok,"官方磁盘保存已耗料尚未造完的独立企业船体："+saved.get("reason",""))

func _buy_hull() -> void:
	var result := RpgSession.continue_saved_game(SHIPYARD)
	check(result.ok,"第三个独立进程用正式场景恢复施工："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var m := _read_manifest()
	var co := StringName(m.company)
	check(s.docked_station_id==YARD and s.supply.commissioned_for==co and s.supply.yard.stage==IndustryOrder.Stage.BUILDING \
		and s.cargo_qty(PART)==1 and s.ledger.cash(co)==0 and s.credits==int(m.yard_cash) and _private_receipts(s,m) and m.isolated,
		"真实三叉发票、双潮受益人、未完工工序及一件原私有余货跨进程均匹配")
	var issued := _trace(s,YARD,&"materials",CivilianSupply.HULL)
	check(issued.ref==m.issued and issued.inputs=={PART:8},"原八件耗用单仍是同一批，不复补耗料")
	advance(s,s.supply.yard.next_cycle-s.clock.cycle)
	check(s.supply.yard.stage==IndustryOrder.Stage.INSPECTION and not s.supply.hull_ready(),"读档按原工期先验收")
	advance(s,1)
	check(s.supply.hull_ready() and s.supply.can_claim_hull(co) and not s.supply.can_claim_hull(&"stlg") \
		and s.supply.hull_serial=="TIDE-F001" and _trace(s,YARD,&"ready",CivilianSupply.HULL).ref==m.issued,
		"同一批序列完成；受益企业登记恰当，其他企业无领取权")
	if s.credits<EnterpriseService.PRICE: return
	var app := await _company_page(co,&"money")
	if not app:
		check(false,"未打开正式企业财务页")
		return
	var financed := _contribute(app)
	check(financed and s.ledger.cash(co)==EnterpriseService.PRICE and s.credits==int(m.yard_cash)-EnterpriseService.PRICE,
		"玩家通过正式企业财务和确认单从自己的实际余额转入全部船价")
	if not financed or s.ledger.cash(co)!=EnterpriseService.PRICE: return
	var asset := await _company_page(co)
	var button := asset.find_child("ConfirmShipPurchase",true,false) as Button if asset else null
	check(button and not button.disabled,"企业资产页提供合法唯一的交船操作")
	if not button or button.disabled: return
	button.pressed.emit()
	(asset.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
	var id := s.supply.delivered_hull
	var ship := s.economy.fleet.ships.get(id) as ConvoyState
	check(ship and ship.company==co and s.equity.operates[id]==co and ship.station==YARD and s.ledger.cash(co)==0 \
		and s.cargo_qty(PART)==1 and _journal(s,String(co),id).size()==1,
		"交船恰好一次实际扣企业船价，产权登记到真实企业和双潮，玩家仍保留一件")
	if not ship: return
	m.hull = id
	m.final_cash = s.credits
	m.price = EnterpriseService.PRICE
	_budget(m)
	_put(m)
	var saved := RpgSession.save_game(DELIVERY)
	check(saved.ok,"保存已扣款且单次依法交付的船体："+saved.get("reason",""))

func _finish() -> void:
	var result := RpgSession.continue_saved_game(DELIVERY)
	check(result.ok,"第四个独立进程重启核对最终成交："+result.get("reason",""))
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var m := _read_manifest()
	var co := StringName(m.company)
	var ship := s.economy.fleet.ships.get(StringName(m.hull)) as ConvoyState
	var delivered := _trace(s,YARD,&"handover",CivilianSupply.HULL)
	var seq := s.ledger.sequence
	var fleet := s.economy.fleet.ships.size()
	check(ship and ship.company==co and s.supply.hull_serial=="TIDE-F001" and delivered.ref==m.hull \
		and delivered.actor==co and delivered.gross==int(m.price) and s.credits==int(m.final_cash) \
		and s.cargo_qty(PART)==1 and _private_receipts(s,m),
		"最终登记、价格、发票、余货和先前的真实资金在第四进程保持")
	check(not s.supply.hull_ready() and not s.supply.can_claim_hull(co) \
		and not s.enterprise.buy_ship(s,"player",String(co),String(CivilianSupply.YARD_WELL),s.enterprise.quote(s)).ok \
		and s.ledger.sequence==seq and s.economy.fleet.ships.size()==fleet and _journal(s,String(co),m.hull).size()==1,
		"同一旧船体无法再次领取，重复确认不写账不再增加船")
	check(same_accounts(s) and not s.ledger.sources.has("sys:调试调整") and _same_purchases(s,m.purchases),
		"全流程既没有测试拨款，也没有普通市场零件买入，账本守恒")

func _contribute(panel: EnterprisePanel) -> bool:
	for node in panel.main.find_children("*","Button",true,false):
		if (node as Button).text=="同比补资":
			(node as Button).pressed.emit()
			var spins := panel.main.find_children("*","SpinBox",true,false)
			if spins.is_empty(): return false
			(spins[0] as SpinBox).value = EnterpriseService.PRICE
			for preview in panel.main.find_children("*","Button",true,false):
				if (preview as Button).text=="预览":
					(preview as Button).pressed.emit()
					(panel.get_node("Confirm/Actions/Yes") as Button).pressed.emit()
					return true
			return false
	return false

func _purchases(s: UniverseState) -> Array:
	var out: Array = []
	for row: Dictionary in s.ledger.journal.history("player"):
		if row.reason=="商品采购": out.append(String(row.ref))
	out.sort()
	return out

func _same_purchases(s: UniverseState,refs: Array) -> bool:
	return refs.size()==3 and _purchases(s)==refs

func _private_receipts(s: UniverseState,m: Dictionary) -> bool:
	if m.paid.size()!=3: return false
	var treasury := s.governance.region(ForgeCommerce.WELL).treasury
	for i in 3:
		var sale: Dictionary = m.paid[i]
		if sale.ref!="forge/private/%d/product"%(i+1): return false
		var seller_count := 0
		var tax_count := 0
		var net := 0
		var tax := 0
		for e: Dictionary in _journal(s,"player",String(sale.ref)):
			if e.src!="player": return false
			if e.dst==CASH_OWNER and e.reason=="三叉私有批次 · 成品交付":
				seller_count += 1
				net += int(e.amount)
			elif e.dst==treasury and e.reason=="商品税 · 地方留存":
				tax_count += 1
				tax += int(e.amount)
			else: return false
		if seller_count!=1 or tax_count!=1 or net!=int(sale.net) or tax!=int(sale.tax) \
				or net+tax!=int(sale.gross) or not _valid_tax(s,sale):
			return false
	return true

func _read_manifest() -> Dictionary:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST))
	return data if data is Dictionary else {}

func _put(m: Dictionary) -> void:
	var f := FileAccess.open(MANIFEST,FileAccess.WRITE)
	if f: f.store_string(JSON.stringify(m))
	else: check(false,"无法保存独立读取的测试证据")

func _budget(m: Dictionary) -> void:
	var income := 0
	var paid := 0
	for row in m.acq: income += int(row.net)
	for row in m.paid: paid += int(row.gross)
	var raw := int(m.raw)
	var out := int(m.yard_sale.net)
	print("R16 PLAYER ECONOMICS ",JSON.stringify({"working_after_quest":m.working,"raw_cost":raw,"forge_input_cash_received":income,
		"forge_output_cash_paid":paid,"yard_gross":m.yard_sale.gross,"yard_tax":m.yard_sale.tax,"yard_net":out,
		"cash_flow_trade_before_registration":out-raw+income-paid,"registration":m.fee,
		"cash_flow_after_registration":out-raw+income-paid-int(m.fee),"unsold_qty":1,"unsold_reference":m.unrealized_net,
		"after_yard":m.yard_cash,"ship_paid":m.get("price",0),"after_hull":m.get("final_cash",-1)}))
