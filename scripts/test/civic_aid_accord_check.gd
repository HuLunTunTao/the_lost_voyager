extends "res://scripts/test/governance_test_kit.gd"

const FIRST := &"qiming_civil"
const SECOND := &"iron_civil"
const FIELD := CivicAffairs.REGION
const FUEL := CivicAffairs.FUEL
const SAVE := "user://v6_duty_and_aid.sav"
var shell: TabletShell

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_AID_STAGE")
	if stage=="resume":
		await _resume()
		await _recall()
	elif stage=="price_guards":
		await _price_guards()
	else:
		await _write()
	done("civic_aid_accord/"+stage)

func _write() -> void:
	var old := OS.get_environment("VOYAGER_AUTHENTIC_V5")
	var digest := FileAccess.get_sha256(old)
	var sample := RpgSaveStore.read(old)
	check(sample.ok and sample.get("migrated_from",0)==5 and FileAccess.get_sha256(old)==digest,"真实 v5 不改文件地迁入 v6："+sample.get("reason",""))
	if not sample.ok: return
	var s: UniverseState = sample.state
	var aid := s.civic_affairs
	check(aid.posture(s)==CivicAffairs.Posture.NEUTRAL and s.ledger.cash(CivicAffairs.ESCROW)==0
		and s.governance.region(FIELD)==null and s.get_well(FIELD).stations.is_empty(),"无站公域政治中立、与观察者何时进入无关")
	if not _settle_legacy_duty(s): return
	s.reputation.record(s,FIRST,&"player",12,"测试受托人的真实已完成资历","aid_fixture/reputation")
	var board := await _accord(s)
	check(board and board.visible,"治理应用在无站公域显示实际条款工作台")
	if not board: return
	_pick(board.get_node("%Side"),FIRST)
	check(not aid.propose(s,&"player",FIRST,CivicAccord.Grade.COOPERATION,12).ok,"未授权不能代公方签")
	(board.get_node("%Authorize") as Button).pressed.emit()
	check(aid.can_represent(s,FIRST) and not aid.can_represent(s,SECOND)
		and not aid.authorize(s,&"xiaohu",SECOND).ok,"实际按钮只授予正当一方、不是治权授权")
	var left := _capital(s,FIRST)
	var right := _capital(s,SECOND)
	s.ledger.external(left.treasury,400,"测试地方公开预算")
	s.ledger.external(right.treasury,400,"测试地方公开预算")
	var duration := board.get_node("%Term") as SpinBox
	duration.value = 12
	(board.get_node("%Send") as Button).pressed.emit()
	var treaty := aid.current
	check(treaty.pending() and aid.posture(s)==CivicAffairs.Posture.NEUTRAL and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"提出合作意向不是生效、安全权限或付款")
	advance(s,2)
	check(treaty.phase==CivicAccord.Phase.COUNTERED and treaty.term==24 and treaty.awaiting==FIRST
		and (board.get_node("%Accept") as Button).visible,"真实对手还价后，实际 UI 只对本方开放确认")
	var l0 := s.ledger.cash(left.treasury)
	var r0 := s.ledger.cash(right.treasury)
	var version := treaty.revision
	check(not aid.respond(s,&"player",FIRST,treaty.id,version-1,&"accept",24).ok,"不能签已失效版本")
	# 先展示上一版，再恢复真实条款；不改后续长流程的任期或修订号。
	var actual_term := treaty.term
	treaty.revision = version-1
	treaty.term = actual_term-1
	board.bind(s,FIELD)
	treaty.revision = version
	treaty.term = actual_term
	(board.get_node("%Accept") as Button).pressed.emit()
	check(treaty.pending() and treaty.revision==version and s.ledger.cash(CivicAffairs.ESCROW)==0
		and s.ledger.cash(left.treasury)==l0 and s.ledger.cash(right.treasury)==r0
		and int(duration.value)==actual_term and String(board.get_node("%Feedback").text).contains("重新核对"),
		"旧答复不签新条款，不扣款并展示新期限；须重新点击")
	(board.get_node("%Accept") as Button).pressed.emit()
	check(treaty.phase==CivicAccord.Phase.ACTIVE and aid.posture(s)==CivicAffairs.Posture.COOPERATION
		and s.ledger.cash(CivicAffairs.ESCROW)==48 and l0-24==s.ledger.cash(left.treasury)
		and r0-24==s.ledger.cash(right.treasury) and same_accounts(s),"双签后原财政各实付 24，援助获得公共预算")
	var company := charter_company(s,"玻璃浅滩民护队")
	var asset := s.enterprise.assets(s,company).front() as ConvoyState
	var port := s.market_for(asset.station)
	port.entries[&"fusion_cell"].stock = 20
	for item in [CivilianProvisioning.FOOD,CivilianProvisioning.WAFER]:
		port.entries[item].stock = 0
	for vessel: ConvoyState in s.economy.fleet.ships.values(): vessel.ready_cycle = 1200
	var duty := await _office(s,company)
	check(duty!=null,"企业资产页挂载真实值班表")
	if not duty: return
	var cap := duty.get_node("%Cap") as SpinBox
	var repeat := duty.get_node("%Repeat") as CheckBox
	cap.value = 1
	var initial := s.ledger.cash(company)
	(duty.get_node("%Schedule") as Button).pressed.emit()
	advance(s,1)
	var plan := aid.plans.get(asset.id) as CivicDutyPlan
	check(plan and plan.job==0 and s.ledger.cash(company)==initial,
		"超过本人单班预算时不采购、不派舰、不占用货运")
	duty = await _office(s,company)
	(duty.get_node("%Stop") as Button).pressed.emit()
	duty = await _office(s,company)
	(duty.get_node("%Cap") as SpinBox).value = 500
	(duty.get_node("%Repeat") as CheckBox).button_pressed = true
	(duty.get_node("%Schedule") as Button).pressed.emit()
	check(not aid.schedule(s,&"player",company,asset.id,true,500).ok,"同一企业不能并发第二个值班表")
	var reference := plan.ref()
	var screen_stock := port.stock_of(FUEL)
	var screen_price := port.buy_price(FUEL)
	var seller := String(port.company_id)
	var inbound := _incoming_cells(s,port.station_id)
	var execution := _before_purchase(s,port,String(company))
	check(duty.get_node("Surface/Detail/Routes/PriceTitle").text=="起航站现价参考","实际 UI 不把起航站当前价格冒充保证价")
	advance(s,1)
	var job := s.civil_ops.jobs.get(asset.id) as CivilianJob
	var purchase := _transaction(s,String(company),reference)
	var receipt := _transaction(s,seller,reference)
	var landed := _landed_cells(s,inbound)
	check(int(execution.stock)-screen_stock==landed and int(execution.quote)==port.buy_price_at_stock(FUEL,execution.stock),
		"在开班采购前的正常二级市场到港可独立重建原料库存和执行报价")
	check(job and plan.job==job.id and s.civil_ops.excluded(asset.id) and execution.seller==seller,
		"成功开班才占用原来的企业船")
	check(purchase.size()==1 and receipt.size()==1 and purchase[0].seq==receipt[0].seq
		and purchase[0].cycle==int(execution.cycle)+1 and purchase[0].actor=="player" and purchase[0].dst==seller
		and purchase[0].delta==-int(execution.quote) and receipt[0].delta==int(execution.quote)
		and plan.price_paid==int(execution.quote) and s.ledger.cash(company)==int(execution.funds)-int(execution.quote)
		and receipt[0].balance==int(execution.seller_funds)+int(execution.quote) and int(execution.quote)<=plan.cap
		and port.stock_of(FUEL)==int(execution.stock)-1 and same_accounts(s),
		"只在开航时从实际库存扣一组电池，企业扣款和实际对手方等额入账，价格不超过授权")
	print("CIVIC FUEL ",JSON.stringify({"initial_stock":screen_stock,"indicative":screen_price,"ordinary_arrivals":landed,
		"pre_purchase":execution,"settled":plan.price_paid,"end_stock":port.stock_of(FUEL),"receipt":purchase}))
	if not job or purchase.is_empty(): return
	advance(s,job.due-s.clock.cycle)
	check(job.phase==CivilianJob.Phase.WORKING and s.civil_ops.field_presence(s).ship==asset.id,"在非作战区域实际上岗")
	await _close()
	RpgSession.state = s
	check(RpgSession.enter_gravity_well(FIELD),"从会话真实进入玻璃浅滩现场")
	for i in 60:
		if current_scene is GravityWellGround: break
		await process_frame
	var save := RpgSession.save_game(SAVE)
	check(save.ok,"共同援助和工作船进入同一实际存档："+save.get("reason",""))
	var record := FileAccess.open("user://v6_aid_expected.txt",FileAccess.WRITE)
	record.store_string("%s/%s/%d/%d/%d/%d/%s" % [company,asset.id,job.id,s.ledger.cash(company),plan.price_paid,purchase[0].seq,seller])
	record.close()

func _resume() -> void:
	var record := FileAccess.open("user://v6_aid_expected.txt",FileAccess.READ)
	if not record:
		check(false,"独立的第一进程记录未找到")
		return
	var items := record.get_as_text().split("/")
	var result := RpgSaveStore.read(SAVE)
	check(result.ok,"独立 Godot 进程恢复协议、援助款和派遣："+result.get("reason",""))
	if not result.ok: return
	var s: UniverseState = result.state
	check(items.size()==7,"恢复交易时的操作端实证")
	if items.size()!=7: return
	var id := StringName(items[0])
	var aid := s.civic_affairs
	var job := s.civil_ops.jobs.get(StringName(items[1])) as CivilianJob
	var plan := aid.plans.get(StringName(items[1])) as CivicDutyPlan
	check(job and plan and plan.job==int(items[2]) and aid.current.phase==CivicAccord.Phase.ACTIVE
		and job.phase==CivilianJob.Phase.WORKING and s.ledger.cash(id)==int(items[3]),"恢复同一现场和已经支付的电池，不重复采购")
	if not job or not plan: return
	var purchase_ref := "civil-duty/%s/%s/%d" % [id,plan.ship,plan.rounds]
	var purchase := _transaction(s,String(id),purchase_ref)
	var receipt := _transaction(s,items[6],purchase_ref)
	check(purchase.size()==1 and receipt.size()==1 and purchase[0].seq==int(items[5]) and receipt[0].seq==int(items[5])
		and purchase[0].delta==-int(items[4]) and receipt[0].delta==int(items[4]) and plan.price_paid==int(items[4]),
		"独立进程恢复原采购序号、真实成交价和两个既有账户，不重新采购")
	var treaty := aid.current
	var case_id := treaty.id
	advance(s,job.due-s.clock.cycle)
	check(plan.paid_job==job.id and s.ledger.cash(id)==int(items[3])+12 and s.ledger.cash(CivicAffairs.ESCROW)==36 and same_accounts(s),
		"真实现场完成后才给公共补贴；双方各扣 6 Cr，一笔公司入账")
	advance(s,1)
	check(s.ledger.cash(CivicAffairs.ESCROW)==36 and s.ledger.cash(id)==int(items[3])+12
		and _transaction(s,String(id),purchase_ref)==purchase and _transaction(s,items[6],purchase_ref)==receipt
		and _transaction(s,String(id),"%s/duty/%d" % [treaty.ref(),job.id]).size()==1,
		"再次经过同一结算条件不重复采购、不重复拨款")
	var board := await _accord(s)
	_pick(board.get_node("%Side"),FIRST)
	var left := _capital(s,FIRST)
	var right := _capital(s,SECOND)
	var l0 := s.ledger.cash(left.treasury)
	var r0 := s.ledger.cash(right.treasury)
	(board.get_node("%Withdraw") as Button).pressed.emit()
	check(treaty.phase==CivicAccord.Phase.WITHDRAWN and s.ledger.cash(left.treasury)==l0+18
		and s.ledger.cash(right.treasury)==r0+18 and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"退出后按双方原本金库各退其 18，已付款的服务不回滚")
	check(not aid.respond(s,&"player",FIRST,case_id,treaty.revision,&"accept",24).ok,
		"旧公域案在第二个 Godot 进程也不能重复签署")
	(board.get_node("%Grade") as OptionButton).select(1)
	(board.get_node("%Grade") as OptionButton).item_selected.emit(1)
	(board.get_node("%Term") as SpinBox).value = 48
	(board.get_node("%Send") as Button).pressed.emit()
	advance(s,2)
	check(aid.posture(s)==CivicAffairs.Posture.MUTUAL_AID_ALLIANCE and s.public_security.relation(s)==PublicSecurityOrder.Relation.ALLIANCE
		and s.ledger.cash(CivicAffairs.ESCROW)==72
		and s.governance.region(FIELD)==null,"一次成功协作后可签民用联盟，法定治权仍未变化")
	for iteration in 40:
		if aid.current.first_left<36: break
		var asset := s.economy.fleet.ships.get(StringName(items[1])) as ConvoyState
		asset.ready_cycle = 1200
		advance(s,1)
	var grants := s.ledger.journal.history(String(id)).filter(func(row: Dictionary) -> bool: return String(row.ref).begins_with(aid.current.ref()+"/duty/"))
	check(grants.size()==1 and grants[0].amount==20 and aid.current.first_left==26 and aid.current.other_left==26,
		"民用联盟实际提高已验收支援拨款，普通航行与产权不变")
	if aid.current.ends>s.clock.cycle: advance(s,aid.current.ends-s.clock.cycle)
	check(aid.posture(s)==CivicAffairs.Posture.NEUTRAL and aid.current.phase==CivicAccord.Phase.ENDED
		and s.ledger.cash(CivicAffairs.ESCROW)==0,"联盟有期满回归和现金释放")
	check(s.peer_claims.authorize(s,&"player",FIRST).ok and s.peer_claims.propose(s,&"player",FIRST,&"amber_forge",PeerClaim.Kind.CLAIM,0).ok,
		"既有合法局部政治争端与公域权利保持独立")
	advance(s,2)
	check(aid.posture(s)==CivicAffairs.Posture.DISPUTE and not aid.propose(s,&"player",FIRST,CivicAccord.Grade.COOPERATION,24).ok,
		"未解决的局部争议只拦公开援助，不自动占据公域")
	(board.get_node("%Restrict") as Button).pressed.emit()
	check(aid.posture(s)==CivicAffairs.Posture.PUBLIC_RESTRICTION and s.get_well(FIELD).connected_wells.has(&"shattered_rim")
		and not s.market_for(&"qiming_station").entries.is_empty() and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"公开敌对仅暂停公共权限，航路、私有市场和资金保持")
	(board.get_node("%Restrict") as Button).pressed.emit()
	check(aid.posture(s)==CivicAffairs.Posture.DISPUTE and s.governance.region(FIELD)==null,
		"可解除本方限制并回到有记录的争议，不替他方退出")
	await _close()

func _recall() -> void:
	var s := UniverseState.create_new()
	var id := charter_company(s,"临时民用协助队")
	var rival := charter_company(s,"第二值班公司")
	var other_ship := s.enterprise.assets(s,rival).front() as ConvoyState
	var ship := s.enterprise.assets(s,id).front() as ConvoyState
	s.market_for(ship.station).entries[&"fusion_cell"].stock = 20
	for unit: ConvoyState in s.economy.fleet.ships.values(): unit.ready_cycle = 600
	var desk := await _office(s,id)
	(desk.get_node("%Cap") as SpinBox).value = 500
	(desk.get_node("%Repeat") as CheckBox).button_pressed = true
	(desk.get_node("%Schedule") as Button).pressed.emit()
	var other_cash := s.ledger.cash(rival)
	check(s.civic_affairs.schedule(s,&"player",rival,other_ship.id,true,500).ok,"第二组织可登记待命")
	advance(s,1)
	check(s.civic_affairs.plans[other_ship.id].job==0 and s.ledger.cash(rival)==other_cash,
		"两个授权组织争同一值班窗口，只派一船，不重复买补给")
	s.enterprise.company(s,rival).manager = "bailu"
	var plan := s.civic_affairs.plans.get(ship.id) as CivicDutyPlan
	var job := s.civil_ops.jobs.get(ship.id) as CivilianJob
	check(plan and job and job.phase==CivilianJob.Phase.OUTBOUND,"第二家公司可独立安排自费非战斗值守")
	if not job: return
	var fuel_payment := s.ledger.cash(id)
	desk = await _office(s,id)
	(desk.get_node("%Stop") as Button).pressed.emit()
	check(not plan.enabled and job.phase==CivilianJob.Phase.RETURNING and s.civil_ops.field.status==4
		and not s.civil_ops.incidents.has(CivilianOperations.FIELD_TASK) and s.ledger.cash(id)==fuel_payment,
		"正式撤回停止排班和名册并安排安全返航；没有当场凭空退款")
	advance(s,8)
	check(not s.civic_affairs.plans[other_ship.id].enabled and s.ledger.cash(rival)==other_cash,"当值经理更换暂停后续开班授权")
	var expenses := s.ledger.journal.history(String(id)).filter(func(row: Dictionary) -> bool: return String(row.ref).begins_with("civil-duty/"))
	check(job.phase==CivilianJob.Phase.COMPLETE and not s.civil_ops.excluded(ship.id)
		and expenses.size()==1 and expenses[0].amount==plan.price_paid and plan.paid_job==0 and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"船返港可恢复正常货运；援助账簿仅有原补给，不重复扣或虚构退款与奖励")
	await _close()

# The last second settles ordinary convoys before the next cycle's civic plan. This
# emits after old-cycle reports and before the new-cycle purchase/artisan tick.
func _before_purchase(s: UniverseState,port: StationMarketState,buyer: String) -> Dictionary:
	var sample := {}
	s.clock.cycle_ending.connect(func() -> void:
		var preview := port.preview_trade(FUEL,1,true)
		sample.merge({"cycle":s.clock.cycle,"stock":preview.stock_before,"quote":preview.total,
			"funds":s.ledger.cash(buyer),"seller":String(port.company_id),"seller_funds":s.ledger.cash(port.company_id)})
	,CONNECT_ONE_SHOT)
	return sample

func _incoming_cells(s: UniverseState,destination: StringName) -> Dictionary:
	var trips := {}
	for ship: ConvoyState in s.economy.fleet.ships.values():
		if ship.airborne() and ship.destination_station==destination and ship.commodity==FUEL and ship.quantity>0:
			trips[ship.id] = ship.trip
	return trips

func _landed_cells(s: UniverseState,trips: Dictionary) -> int:
	var quantity := 0
	for id: StringName in trips:
		var ship := s.economy.fleet.ships[id] as ConvoyState
		for voyage: Dictionary in ship.history:
			if voyage.trip==trips[id] and not voyage.denied and not voyage.loss and not voyage.receipt.is_empty():
				quantity += int(voyage.qty)
	return quantity

func _transaction(s: UniverseState,id: String,reference: String) -> Array:
	return s.ledger.journal.history(id).filter(func(row: Dictionary) -> bool: return row.ref==reference)

func _settle_legacy_duty(s: UniverseState) -> bool:
	var existing := s.civil_ops.field_presence(s)
	if OS.get_environment("VOYAGER_AID_EXPECT_OCCUPIED")=="1":
		check(existing.ship!=&"","确实由旧可执行文件保存了正在上岗的现场船")
		if existing.ship==&"": return false
	if existing.ship==&"": return true
	var original := s.civil_ops.jobs.get(existing.ship) as CivilianJob
	var company := charter_company(s,"旧船尚在时的候补测试")
	var new_ship := s.enterprise.assets(s,company).front() as ConvoyState
	new_ship.ready_cycle = 1200
	var before := s.ledger.cash(company)
	var aid := s.civic_affairs
	check(original and original.phase==CivilianJob.Phase.WORKING and aid.schedule(s,&"player",company,new_ship.id,false,500).ok,
		"遗留派驻有效，第二企业只能登记候补")
	if not original: return false
	var plan := aid.plans[new_ship.id] as CivicDutyPlan
	var reference := plan.ref()
	advance(s,1)
	check(s.civil_ops.field_presence(s).ship==existing.ship and s.civil_ops.excluded(original.ship)
		and not s.civil_ops.excluded(new_ship.id) and plan.job==0 and plan.held==0
		and s.ledger.cash(company)==before and _transaction(s,String(company),reference).is_empty(),
		"已有现场船时不占候补船、不买电池、不产生重复班次")
	check(aid.stop(s,&"player",company).ok,"只撤回候补，不撤回旧船")
	for i in 48:
		if s.civil_ops.available(s,CivilianOperations.FIELD_TASK): break
		advance(s,1)
	check(original.phase==CivilianJob.Phase.COMPLETE and not s.civil_ops.excluded(original.ship)
		and s.civil_ops.available(s,CivilianOperations.FIELD_TASK) and int(s.civil_ops.field.last_report)>=0
		and int(s.civil_ops.field.departures)==int(existing.departures),
		"自己完成并返航，期满才开放下一班；没有直接清掉历史或生成新船")
	return s.civil_ops.available(s,CivilianOperations.FIELD_TASK)

func _price_guards() -> void:
	var s := UniverseState.create_new()
	var company := charter_company(s,"市价变动测试组织")
	var ship := s.enterprise.assets(s,company).front() as ConvoyState
	var port := s.market_for(ship.station)
	var aid := s.civic_affairs
	for vessel: ConvoyState in s.economy.fleet.ships.values(): vessel.ready_cycle = 1200
	s.current_well_id = s.station_well(ship.station)
	s.docked_station_id = ship.station
	# Explicit availability fixture. The market-changing trade itself uses the real
	# public buy entrypoint, pays actual credits and moves cargo to the player.
	port.entries[FUEL].stock = 20
	var displayed := port.buy_price(FUEL)
	var desk := await _office(s,company)
	check(desk and desk.get_node("%Price").text.begins_with("%d Cr" % displayed),"成交前显示港口现价参考")
	if not desk: return
	(desk.get_node("%Cap") as SpinBox).value = displayed
	(desk.get_node("%Schedule") as Button).pressed.emit()
	var plan := aid.plans.get(ship.id) as CivicDutyPlan
	if not plan:
		check(false,"启动有明确价格上限的值班")
		return
	var reference := plan.ref()
	var firm_cash := s.ledger.cash(company)
	var player_cash := s.credits
	var player_cells := s.cargo_qty(FUEL)
	var trade := s.buy_commodity(ship.station,FUEL,1)
	check(trade.ok and trade.spent==displayed and s.credits==player_cash-displayed
		and s.cargo_qty(FUEL)==player_cells+1 and port.stock_of(FUEL)==19 and port.buy_price(FUEL)>displayed,
		"实际普通交易用独立资金增加玩家货物，市场稀缺涨价，不与该班重复扣款")
	var execution := _before_purchase(s,port,String(company))
	advance(s,1)
	check(int(execution.quote)>plan.cap and plan.enabled and plan.job==0 and plan.held==0
		and port.stock_of(FUEL)==int(execution.stock) and s.ledger.cash(company)==firm_cash
		and _transaction(s,String(company),reference).is_empty() and not s.civil_ops.excluded(ship.id),
		"市场涨价跨授权上限时不带走最后检查到的货、不扣公司账、不占船")
	check(aid.stop(s,&"player",company).ok,"关掉原价格条件")
	var quote := port.buy_price(FUEL)
	var reserve := s.enterprise.reserve(s,s.enterprise.company(s,company))
	var limit := reserve+quote-1
	check(s.ledger.transfer(String(company),"player",s.ledger.cash(company)-limit,"隔离测试：保留金不足对照","price-guard-fixture"),
		"构造只差 1 Cr 的对照，不增发资金")
	check(aid.schedule(s,&"player",company,ship.id,false,500).ok,"报价上限足够但余额要单独审核")
	execution = _before_purchase(s,port,String(company))
	advance(s,1)
	check(int(execution.quote)<=plan.cap and int(execution.funds)<reserve+int(execution.quote)
		and plan.job==0 and plan.held==0 and s.ledger.cash(company)==limit
		and port.stock_of(FUEL)==int(execution.stock) and _transaction(s,String(company),reference).is_empty(),
		"现金不够留足准备金时不采购、不派船")
	check(aid.stop(s,&"player",company).ok,"切换到独立缺货条件")
	port.entries[FUEL].stock = 0 # separate unavailable-stock presentation fixture
	desk = await _office(s,company)
	check(desk.get_node("%Price").text=="当前无可购电池" and aid.hint(s,company,ship.id).cost==0,
		"缺货时界面不给虚假可执行价格")
	check(aid.schedule(s,&"player",company,ship.id,false,500).ok,"缺货可表达候补意向但未承诺买入")
	execution = _before_purchase(s,port,String(company))
	advance(s,1)
	check(int(execution.stock)==0 and int(execution.quote)==0 and plan.job==0 and plan.held==0
		and _transaction(s,String(company),reference).is_empty() and same_accounts(s),
		"没有实际货源不会扣款或占用船只")
	await _close()

func _capital(s: UniverseState,who: StringName) -> RegionalState:
	return s.governance.region(s.governance.governments[who].capital)

func _pick(button: OptionButton,id: StringName) -> void:
	for i in button.item_count:
		if button.get_item_metadata(i)==id:
			button.select(i)
			button.item_selected.emit(i)
			break

func _close() -> void:
	if is_instance_valid(shell):
		shell.restore_time()
		shell.queue_free()
		await process_frame

func _open(s: UniverseState,request: TabletOpenRequest) -> void:
	await _close()
	shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	shell._navigate(request)
	await process_frame

func _accord(s: UniverseState) -> CivicAccordDesk:
	var request := TabletOpenRequest.new(&"governance",&"link",String(FIELD))
	request.well_id = FIELD
	await _open(s,request)
	return shell.get_active_app_node().get_node("%CivicAccord") as CivicAccordDesk

func _office(s: UniverseState,id: StringName) -> CivicDutyDesk:
	var request := TabletOpenRequest.new(&"enterprise",&"link",id)
	request.page = &"assets"
	await _open(s,request)
	var app := shell.get_active_app_node()
	return app.find_child("CivicDutyDesk",true,false) as CivicDutyDesk
