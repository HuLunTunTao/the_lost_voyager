extends "res://scripts/test/governance_test_kit.gd"

const SITE := FacilityRelief.SITE
const REGION := FacilityRelief.WELL
const GOOD := FacilityRelief.MATERIAL
const PENDING := "user://r09_facility_pending.sav"
const SETTLED := "user://r09_facility_settled.sav"

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_FACILITY_STAGE")
	match stage:
		"write": await _write_contested()
		"resume": await _resume_pending()
		"done": await _read_receipt()
		_: check(false,"必须使用已知测试阶段")
	if current_scene: current_scene.queue_free()
	await process_frame
	done("facility_relief/"+stage)

func _write_contested() -> void:
	var source := OS.get_environment("VOYAGER_AUTHENTIC_V8")
	var fingerprint := FileAccess.get_sha256(source)
	var first := RpgSession.continue_saved_game(source)
	check(first.ok,"从真实旧版现场报告恢复："+first.get("reason",""))
	if not first.ok: return
	var ground := await _current()
	var s := RpgSession.state
	var r := s.governance.region(REGION)
	var market := s.market_for(SITE)
	check(first.get("migrated_from",0)==8 and FileAccess.get_sha256(source)==fingerprint and not s.facility_relief.current()
		and s.enclave_watch.stage==EnclaveWatch.Stage.RELIEVED and r.holder==s.enclave_watch.approved_by,
		"v8→v9 迁移保留现场独立核验，不回填虚假的维护裁决")
	check(ground!=null and s.facility_relief.qualified(s) and s.get_station_operator(SITE)==market.company_id,
		"原版游戏内授权和真实运营登记足以打开本项公共审查")
	if not ground: return
	market.entries[GOOD].stock = maxi(6,market.stock_of(GOOD))
	if s.ledger.cash(r.treasury)<600: s.ledger.external(r.treasury,600,"测试夹具：确保首次有审查经费")
	var desk := await _desk_from_encounter(ground)
	check(desk!=null and desk.is_visible_in_tree() and not (desk.get_node("%File") as Button).disabled
		and not (desk.get_node("%Owner") as Label).text.is_empty() and not (desk.get_node("%Operator") as Label).text.is_empty()
		and not (desk.get_node("%Authority") as Label).text.is_empty(),"原版平板治理页上有三个明确登记主体和可用的告知入口")
	if not desk: return
	var funds := s.ledger.cash(r.treasury)
	var stock := market.stock_of(GOOD)
	var input := desk.get_node("%Offer") as SpinBox
	input.value = 1
	check(not s.facility_relief.file(s,&"xingjian",1).ok,"无权限不得以他人名义发送告知")
	(desk.get_node("%File") as Button).pressed.emit()
	var item := s.facility_relief.current()
	check(item and item.phase==FacilityReliefCase.Phase.NOTICE and not (desk.get_node("%Apply") as Button).visible
		and s.ledger.cash(r.treasury)==funds and stock==market.stock_of(GOOD),"提交实际告知不会动预算和库存，也不能立即执行")
	if not item: return
	var original_revision := item.version
	advance(s,3)
	check(item.phase==FacilityReliefCase.Phase.CONTESTED and (desk.get_node("%Counter") as Button).visible
		and not (desk.get_node("%Apply") as Button).visible and input.value==item.floor and _receipts(s,item).is_empty(),
		"过低补偿触发记录在案的独立异议，真实界面解释原因且不扣款")
	check(not s.facility_relief.respond(s,&"player",item.id,original_revision,&"apply").ok
		and not s.facility_relief.respond(s,&"player",item.id,item.version,&"counter",item.floor-1).ok,
		"缺失修订签名或低于实物补偿下限时都不能绕过")
	(desk.get_node("%Counter") as Button).pressed.emit()
	check(item.phase==FacilityReliefCase.Phase.NOTICE and item.offered==item.floor and item.review==s.clock.cycle+2,
		"同意替代条件只重新通知，尚未批准")
	ground.close_active_modal()
	await process_frame
	var result := RpgSession.save_game(PENDING)
	check(result.ok,"正式游戏存档保留未通过的裁决条件："+result.get("reason",""))
	_withdrawal_and_eligibility(source,s,r.holder)

func _withdrawal_and_eligibility(source: String, scope: UniverseState, holder: StringName) -> void:
	var clone := RpgSaveStore.read(source)
	check(clone.ok,"可在隔离样本测试授权撤销和期限")
	if not clone.ok: return
	var s: UniverseState = clone.state
	var r := s.governance.region(REGION)
	var market := s.market_for(SITE)
	market.entries[GOOD].stock = maxi(6,market.stock_of(GOOD))
	if s.ledger.cash(r.treasury)<600: s.ledger.external(r.treasury,600,"测试夹具：确保告知预算")
	var title := s.facilities.titles[SITE] as FacilityTitle
	check(s.facility_relief.file(s,&"player",90).ok,"完整原始证据允许发送另一个独立测试告知")
	var item := s.facility_relief.current()
	if not item: return
	title.serial += 1
	advance(s,1)
	check(item.phase==FacilityReliefCase.Phase.INVALID and not s.facility_relief.respond(s,&"player",item.id,item.version,&"apply").ok
		and _receipts(s,item).is_empty() and scope.governance.region(REGION).holder==holder,
		"登记版次变化会自动撤销告知；隔离样本不污染真实游戏局")
	check(s.facility_relief.file(s,&"player",90).ok,"未执行的告知不消耗现场依据")
	item = s.facility_relief.current()
	advance(s,item.deadline-s.clock.cycle)
	check(item.phase==FacilityReliefCase.Phase.EXPIRED and _receipts(s,item).is_empty()
		and s.facility_relief.units_used==0,"到期无执行，不消耗电池、不支付补偿")

func _resume_pending() -> void:
	var pending := RpgSession.continue_saved_game(PENDING)
	check(pending.ok,"新游戏进程从未通过的裁决续玩："+pending.get("reason",""))
	if not pending.ok: return
	var ground := await _current()
	if not ground:
		check(false,"官方存档没有恢复原现场")
		return
	var s := RpgSession.state
	var r := s.governance.region(REGION)
	var title := s.facilities.titles[SITE] as FacilityTitle
	var item := s.facility_relief.current()
	var desk := await _desk(ground)
	check(desk and item and item.phase==FacilityReliefCase.Phase.NOTICE and not (desk.get_node("%Apply") as Button).visible
		and _receipts(s,item).is_empty(),"跨进程仍需完整通知期，不补发补偿")
	if not desk or not item: return
	advance(s,item.review-s.clock.cycle)
	check(item.phase==FacilityReliefCase.Phase.APPROVED and (desk.get_node("%Apply") as Button).visible,
		"游戏时间独立审查后，玩家才看见明确执行入口")
	var market := s.market_for(SITE)
	var operator := s.get_station_operator(SITE)
	var owner := title.owner
	var serial_number := title.serial
	var holder := r.holder
	var government_cash := s.ledger.cash(r.treasury)
	var operator_cash := s.ledger.cash(String(operator))
	var stock := market.stock_of(GOOD)
	var pressure := s.public_security.pressure
	var paid_before := int(r.activity.facility_paid)
	var version_before := item.version
	# 一次故障注入只隔离库存守卫，其余交易必须从真实 UI 完成。
	market.entries[GOOD].stock = 0
	(desk.get_node("%Apply") as Button).pressed.emit()
	check(item.phase==FacilityReliefCase.Phase.APPROVED and s.ledger.cash(r.treasury)==government_cash and _receipts(s,item).is_empty(),
		"批准后若没有真实货物，操作失败且没有扣款")
	market.entries[GOOD].stock = stock
	(desk.get_node("%Apply") as Button).pressed.emit()
	check(item.phase==FacilityReliefCase.Phase.APPLIED and item.paid==item.offered and s.facility_relief.units_used==1,
		"真实治理按钮只执行一次，给出可验证的支付和一组维护物料")
	check(s.ledger.cash(r.treasury)==government_cash-item.paid and s.ledger.cash(String(operator))==operator_cash+item.paid
		and market.stock_of(GOOD)==stock-1 and r.activity.facility_paid==paid_before+item.paid
		and s.public_security.pressure==maxi(0,pressure-5) and same_accounts(s),"逐项核对统一总账、实物与实际维护状态")
	check(owner==title.owner and serial_number==title.serial and operator==s.get_station_operator(SITE) and holder==r.holder,
		"公共维护既没有改变设施产权、经营方，也没有改变政府辖区")
	check(_receipts(s,item).size()==1 and not s.facility_relief.respond(s,&"player",item.id,version_before,&"apply").ok
		and not s.facility_relief.file(s,&"player",item.offered).ok,"原报告只能形成一项已付措施，无重复执行和重复告知")
	ground.close_active_modal()
	await process_frame
	var result := RpgSession.save_game(SETTLED)
	check(result.ok,"正式游戏存档保留完结记录："+result.get("reason",""))

func _read_receipt() -> void:
	var read := RpgSession.continue_saved_game(SETTLED)
	check(read.ok,"第三个游戏进程可恢复已付存档："+read.get("reason",""))
	if not read.ok: return
	var ground := await _current()
	if not ground:
		check(false,"官方存档没有恢复原现场")
		return
	var s := RpgSession.state
	var item := s.facility_relief.current()
	var desk := await _desk(ground)
	check(desk and item and item.phase==FacilityReliefCase.Phase.APPLIED and item.paid>0
		and (desk.get_node("%Compensation") as Label).text.contains("已付") and not (desk.get_node("%Apply") as Button).visible,
		"真正恢复后呈现已付，不给第二个执行按钮")
	if not item: return
	var store := s.market_for(SITE).stock_of(GOOD)
	var treasury := s.governance.region(REGION).treasury
	var cash := s.ledger.cash(treasury)
	check(s.facility_relief.units_used==1 and _receipts(s,item).size()==1
		and not s.facility_relief.respond(s,&"player",item.id,item.version,&"apply").ok
		and s.market_for(SITE).stock_of(GOOD)==store and s.ledger.cash(treasury)==cash,
		"第三进程同一裁决不可重放、没有第二笔赔付或第二次用料")
	ground.close_active_modal()
	await process_frame

func _receipts(s: UniverseState,item: FacilityReliefCase) -> Array:
	return s.ledger.journal.history(s.governance.region(REGION).treasury).filter(
		func(row: Dictionary) -> bool: return row.ref==item.receipt_ref())

func _desk_from_encounter(ground: GravityWellGround) -> FacilityReliefDesk:
	var contact := ground._top_bar.find_child("EnclaveContact",true,false) as Button
	if not contact or not contact.visible: return null
	contact.pressed.emit()
	await process_frame
	var exchange := ground._active_modal as EnclaveExchange
	if not exchange: return null
	var follow := exchange.get_node("%FollowUp") as Button
	if not follow.visible: return null
	follow.pressed.emit()
	await process_frame
	var shell := ground._active_modal as TabletShell
	return shell.get_active_app_node().get_node("%FacilityRelief") as FacilityReliefDesk if shell else null

func _desk(ground: GravityWellGround) -> FacilityReliefDesk:
	var req := TabletOpenRequest.new(&"governance",&"link",String(REGION))
	req.well_id = REGION
	ground.open_tablet(&"governance",false,{"request":req})
	await process_frame
	var shell := ground._active_modal as TabletShell
	return shell.get_active_app_node().get_node("%FacilityRelief") as FacilityReliefDesk if shell else null

func _current() -> GravityWellGround:
	for frame in 90:
		var ground := current_scene as GravityWellGround
		if ground and ground._well and ground._well.well_id==EnclaveWatch.SITE: return ground
		await process_frame
	return null
