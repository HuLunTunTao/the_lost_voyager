extends "res://scripts/test/supply_route_playthrough_check.gd"

const SAVE := "user://parts_delivery_once.sav"
const SNAPSHOT := "user://parts_delivery_expect.json"
const TENDER := UniverseState.SaleIntent.TENDER
const SPOT := UniverseState.SaleIntent.MARKET

func _run() -> void:
	RpgSession.set_process(false)
	var stage := OS.get_environment("VOYAGER_PARTS_DELIVERY")
	match stage:
		"race": await _race()
		"complete": await _complete()
		"reopen": await _reopen()
		_: check(false,"须指定公开采购竞争、成交或续档阶段")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("parts_delivery/"+stage)

func _fresh_parts(extra_part := false) -> TradePanel:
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
	if extra_part:
		for wait in 12:
			if s.buy_limits(FORGE,PART).max>=1: break
			advance(s,1)
		if not _trade(from,PART,1,true): return null
		check(s.cargo_qty(PART)==7 and s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY,
			"正常等候下一批买到第七件，有真实剩件验证双击不会误售")
	return await _dock(YARD)

func _race() -> void:
	var yard := await _fresh_parts()
	if not yard: return
	var s := RpgSession.state
	var button := yard._supply.get_node("%Contract") as Button
	check(button.visible and not button.disabled,"普通驻港首次可进公众订单")
	button.pressed.emit()
	var ticket := yard._ticket
	var old_quote := ticket._last_quote.duplicate()
	check(ticket._tender_only and not old_quote.is_empty() and ticket._confirm_btn.text.contains("完成公共采购"),
		"履约票明确固定六件并保持与普通卖出分离")
	for wait in 65:
		if not s.supply.shipment_ref.is_empty(): break
		if s.supply.procurement!=CivilianSupply.Procurement.OPEN: break
		advance(s,1)
	var reserved := s.supply.tender_state(s,&"player")
	check(not s.supply.shipment_ref.is_empty() and reserved==CivilianSupply.TenderState.RESERVED,
		"正常 NPC 航线在玩家预览之后取得托管订单，未注入资金或货物")
	if reserved!=CivilianSupply.TenderState.RESERVED: return
	var ship_label := s.supply.shipment_ref
	var before := _money(s)
	check(button.disabled and not ticket._confirm_btn.visible and ticket._empty_label.text.contains("另一运单"),
		"竞争后停用而不是显示普通现货确认")
	var refused := s.sell_commodity(YARD,PART,6,old_quote,TENDER)
	ticket._set_mode(false)
	check(ticket._tender_only,"失效后仍处于公共交货意图；普通方向操作不会隐式退出")
	ticket._do_trade()
	ticket._do_trade()
	check(not refused.ok and refused.stale and before==_money(s) and s.supply.shipment_ref==ship_label,
		"拒绝过期签名；即使重复确认也不变库存、货舱、现金、台账或 NPC 占用")
	ticket.get_node("%BackToMarket").pressed.emit()
	check(not ticket._tender_only and ticket._preview().contract=="","只有明确选择返回，才看到现货")
	var sale := s.preview_sell(YARD,PART,6,SPOT)
	_set_six(ticket)
	ticket._confirm_btn.pressed.emit()
	check(s.credits==before[0]+sale.receipt.net and s.market_for(YARD).stock_of(PART)==before[2]+6
		and s.cargo_qty(PART)==0 and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==before[4] and s.supply.shipment_ref==ship_label,
		"用户明确选择六件现货，库存正常变化而托管和 NPC 运单不变")
	print("PARTS_RACE T",s.clock.cycle," occupied=",ship_label," spot_received=",sale.receipt.net," unchanged_on_refusal=",before)
	await _stale_manager_order(s,ship_label)


func _stale_manager_order(s: UniverseState, ref: String) -> void:
	var c := s.economy.fleet.ships.get(ref.get_slice("/",0)) as ConvoyState
	if not c:
		check(false,"正式发运必须有真实承运船")
		return
	var co := s.equity.companies.get(c.company) as CompanyState
	# 只在测试中模拟新任经理与 ISA 民事交接；货、资金和运单都由真实玩法产生。
	co.managed = true
	co.manager = "player"
	var cid := CivilianSupply.CONTRACT_ID
	var escrow := CivilianSupply.CONTRACT_ACCOUNT
	var event := cid+"/withdraw/"+ref
	var r := s.governance.region(CivilianSupply.YARD_WELL)
	var term := r.term
	var incoming := &"iron_civil"
	var before := [s.ledger.sequence,s.ledger.cash(escrow),c.quantity,s.reputation.events.size()]
	check(not s.enterprise.withdraw_public_contract(s,"xiaohu",co.id,c.id,c.trip).ok
		and not s.enterprise.withdraw_public_contract(s,"player",co.id,c.id,c.trip+1).ok
		and before==[s.ledger.sequence,s.ledger.cash(escrow),c.quantity,s.reputation.events.size()]
		and s.supply.shipment_ref==ref,"未授权人及不匹配航次不能撤回真实有效的公共订单")
	check(s.supply.has_active_manifest(s,ref) and r.holder!=incoming
		and s.governance.force_transfer(s,CivilianSupply.YARD_WELL,incoming) and r.term==term+1,
		"已真实装运的公共订单在隔离民事交接中失去原任期")
	var outcome := s.enterprise.withdraw_public_contract(s,"player",co.id,c.id,c.trip)
	check(not outcome.ok and outcome.reason.contains("订单已失效") and c.contract==cid
		and s.supply.shipment_ref==ref and before==[s.ledger.sequence,s.ledger.cash(escrow),c.quantity,s.reputation.events.size()]
		and not s.reputation.events.any(func(row: Dictionary) -> bool: return row.ref==event),
		"过期确认不能主动撤回、释放在途占用或向新/旧机构假记信誉扣分")
	advance(s,1)
	check(s.supply.procurement==CivilianSupply.Procurement.EXPIRED and s.supply.shipment_ref.is_empty()
		and s.ledger.cash(escrow)==0 and c.quantity==before[2],
		"正常财务周期退款并释放占用，承运人自己的货物不跟着托管一起消失")


func _complete() -> void:
	var yard := await _fresh_parts(true)
	if not yard: return
	var s := RpgSession.state
	yard._selected = PART
	yard.refresh()
	var ticket := yard._ticket
	ticket._set_mode(false)
	_set_six(ticket)
	var spot := ticket._preview()
	var offered := s.preview_sell(YARD,PART,6,TENDER)
	check(spot.ok and spot.contract=="" and offered.ok and offered.contract==CivilianSupply.CONTRACT_ID
		and ticket._confirm_btn.text.contains("确认卖出") and not ticket._tender_only,
		"即使托管仍开放，正好六件的普通报价也不自动认领它")
	var before := _money(s)
	var wrong := s.sell_commodity(YARD,PART,6,offered.signature,SPOT)
	check(not wrong.ok and wrong.stale and before==_money(s),"公共签名不能拿来成交现货")
	var same_money: Array = spot.signature.duplicate()
	same_money[-1] = CivilianSupply.CONTRACT_ID
	var same_looking := s.sell_commodity(YARD,PART,6,same_money,SPOT)
	check(not same_looking.ok and same_looking.stale and before==_money(s),
		"即使显示金额、税率和数量完全相同，意图标识不同仍拒绝旧签名")
	(yard._supply.get_node("%Contract") as Button).pressed.emit()
	check(ticket._tender_only and ticket._preview().receipt.net==offered.receipt.net,"独立的公众交货按钮使用同一已托管报价")
	ticket._confirm_btn.pressed.emit()
	check(s.supply.procurement==CivilianSupply.Procurement.FULFILLED and s.supply.procurement_seller==&"player"
		and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==0 and s.credits==before[0]+offered.receipt.net
		and s.cargo_qty(PART)==1 and s.market_for(YARD).stock_of(PART)==before[2]
		and s.governance.region(CivilianSupply.YARD_WELL).procurement_deliveries==1,
		"六件实耗、托管结清、净收到账、未进入八件造船市场")
	check(s.supply.procurement_receipt.gross==660 and s.supply.procurement_receipt.tax==offered.receipt.tax
		and s.supply.procurement_receipt.net==offered.receipt.net and same_accounts(s),"税、毛净与总账同一笔")
	var checked_out := _money(s)
	check(ticket._tender_only and not ticket._confirm_btn.visible and ticket._empty_label.text.contains("已验收")
		and ticket._empty_label.text.contains(GovernanceMoney.amount(offered.receipt.net)),
		"成功后停留在可核账的只读验收票，不换成活跃的现货出售按钮")
	ticket._do_trade()
	ticket._do_trade()
	check(checked_out==_money(s) and s.cargo_qty(PART)==1,"重复确认不出售真实揣在舱内的第七件")
	# At this terminal closing the tablet actually undocks; save at the real berth while it is open.
	check(s.docked_station_id==YARD,"保存时仍在双潮的真实货运终端")
	var file := FileAccess.open(SNAPSHOT,FileAccess.WRITE)
	if file: file.store_string(JSON.stringify(_money(s)))
	check(file!=null and RpgSession.save_game(SAVE).ok,"真实成交后从原泊位写盘")
	ticket.get_node("%BackToMarket").pressed.emit()
	check(not ticket._tender_only and ticket._preview().quantity==1 and ticket._preview().contract==""
		and before[1] == s.cargo_qty(PART)+6 and checked_out==_money(s),
		"成功后玩家仍可主动看剩件现货，切换预览不动剩件")
	print("PARTS_PAID T",s.clock.cycle," gross=",offered.receipt.gross," tax=",offered.receipt.tax," net=",offered.receipt.net)
	_close()
	await _frames()
	await _ordinary_while_open()

func _ordinary_while_open() -> void:
	var yard := await _fresh_parts()
	if not yard: return
	var s := RpgSession.state
	yard._selected = PART
	yard.refresh()
	var ticket := yard._ticket
	ticket._set_mode(false)
	_set_six(ticket)
	var sale := ticket._preview()
	var before := _money(s)
	check(s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY and sale.ok
		and sale.contract=="","新开局正常现货确认，不是关闭后才会选现货")
	ticket._confirm_btn.pressed.emit()
	check(s.cargo_qty(PART)==0 and s.credits==before[0]+sale.receipt.net and s.market_for(YARD).stock_of(PART)==before[2]+6
		and s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==660
		and s.governance.region(CivilianSupply.YARD_WELL).procurement_deliveries==0,
		"实际出售六件入普通库存，未改变开放托管或领取公共服务")
	print("PARTS_SPOT_OPEN T",s.clock.cycle," net=",sale.receipt.net," escrow=",s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT))

func _reopen() -> void:
	var result := RpgSession.continue_saved_game(SAVE)
	check(result.ok,"第二独立 Godot 过程打开真实交付存档")
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var expected := FileAccess.get_file_as_string(SNAPSHOT)
	var before := _money(s)
	check(expected==JSON.stringify(before) and s.supply.procurement==CivilianSupply.Procurement.FULFILLED
		and s.supply.procurement_receipt.gross==660 and s.supply.procurement_seller==&"player" and s.cargo_qty(PART)==1
		and s.governance.region(CivilianSupply.YARD_WELL).procurement_deliveries==1,
		"重启保持实际扣件、收款、库存、台账与原收据")
	if current_scene is StationInterior:
		(current_scene as StationInterior)._open_trade_panel()
		await _frames()
	var shell := _tablet()
	var yard := shell.get_active_app_node() as TradePanel if shell else null
	check(yard and yard._supply.get_node("%Budget").text.contains("已验收") and not yard._supply.get_node("%Contract").visible,
		"真实重开平板不会重复展示可领取的订单")
	check(not s.sell_commodity(YARD,PART,6,[],TENDER).ok and before==_money(s),"拒绝第二次交货且所有账户及实物维持原样")

func _set_six(ticket: TradeTicketPanel) -> void:
	ticket._qty_edit.text = "6"
	ticket._qty_edit.text_submitted.emit("6")

func _money(s: UniverseState) -> Array:
	return [s.credits,s.cargo_qty(PART),s.market_for(YARD).stock_of(PART),s.ledger.sequence,
		s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT),s.ledger.cash(s.governance.region(CivilianSupply.YARD_WELL).treasury)]
