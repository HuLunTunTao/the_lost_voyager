extends "res://scripts/test/governance_test_kit.gd"

const EXPECTED := "user://test_expected_restart.bin"
const BAD := "user://test_incompatible.sav"
const Y := CivilianSupply.YARD
const P := CivilianSupply.PLANT
const W := CivilianSupply.YARD_WELL
const PART := CivilianSupply.COMPONENT

func _run() -> void:
	var mode := OS.get_environment("VOYAGER_SAVE_STAGE")
	if mode=="write":
		await _write_phase()
	elif mode=="resume":
		await _resume_phase()
	else:
		check(false,"请用独立用户目录先运行 write 后运行 resume")
	done("rpg_save_restart/"+mode)

func _frames(count := 8) -> void:
	for i in count:
		await process_frame

func _prepared() -> UniverseState:
	RpgSession.set_process(false)
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	s.credits = 12000
	for well in s.wells: s.set_danger(well,0)
	for ship: ConvoyState in s.economy.fleet.ships.values(): ship.ready_cycle = 1000
	var e := s.enterprise
	var formed := e.register(s,"player","在途运输",7500,e.quote(s))
	check(formed.ok,"实际公司登记")
	var id: StringName = formed.id
	var bought := e.buy_ship(s,"player",id,"amber_forge",e.quote(s))
	check(bought.ok,"通过购船流程成立测试船队")
	var ship: ConvoyState = s.economy.fleet.ships[bought.id]
	ship.ready_cycle = 1000
	check(e.policy(s,"player",id,1,false).ok and e.set_auto_dividend(s,"player",id,true).ok,"公司设置独立自动派息")
	advance(s,1)
	check(s.supply.procurement==CivilianSupply.Procurement.OPEN and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==660,"真实公共项目足额托管")
	s.current_well_id = W
	s.docked_station_id = Y
	check(s.supply.commission(s,Y),"实际开工")
	s.cargo[PART] = 8
	check(s.sell_commodity(Y,PART,8).ok,"现货真实入库，不给军备任何功能")
	advance(s,1)
	check(s.supply.yard.stage==IndustryOrder.Stage.BUILDING and s.market_for(Y).stock_of(PART)==0,"部分工程已领料正在施工")
	s.current_well_id = &"qiming_hub"
	s.docked_station_id = &"qiming_station"
	s.market_for(P).configure_entry(PART,s.commodities[PART].base_price,20,8,0.45)
	ship.ready_cycle = s.clock.cycle
	ship.planned_destination = W
	ship.planned_station = Y
	s.economy.fleet.dispatch(s,ship)
	check(ship.phase==ConvoyState.Phase.OUTBOUND and ship.quantity==6 and s.supply.shipment_ref==str(ship.id)+"/1",
		"真实下单后带货起航、锁定公共项目")
	s.advance_time(0.625)
	for second in 40:
		s.advance_time(1.0)
		if ship.phase == ConvoyState.Phase.JUMPING: break
	check(ship.phase==ConvoyState.Phase.JUMPING and is_equal_approx(s.clock.remainder,0.625)
		and s.world.ship_info_for("convoy:"+String(ship.id)).location=="transit","在跃迁与分数时钟时截取快照")
	s.knowledge().favorites.append("well/twin_tide")
	return s

func _outcome(s: UniverseState, id: StringName) -> Dictionary:
	var ship := s.economy.fleet.ships.values().filter(func(c: ConvoyState) -> bool: return c.company==id).front() as ConvoyState
	var co := s.enterprise.company(s,id)
	return {"clock":[s.clock.cycle,s.clock.seconds,s.clock.remainder],"rng":s.economy.rng.state,
		"balances":s.ledger.balances.duplicate(),"seq":s.ledger.sequence,"journal":s.ledger.journal.recorded,
		"shipment":str(s.supply.shipment_ref),"receipt":s.supply.procurement_receipt.duplicate(),
		"project":s.supply.yard.stage,"plant":s.supply.plant.stage,"paid":co.paid,"payout":co.payouts.duplicate(),
		"trip":ship.history.duplicate(true),"dock_stock":s.market_for(Y).stock_of(PART),
		"service":s.governance.region(W).procurement_deliveries,"delivered_hull":s.supply.delivered_hull}

func _complete(s: UniverseState) -> StringName:
	var co := s.enterprise.company(s,&"isa_000001")
	# 让靠泊入账先于下一次周期审议，保留六周期观察窗口。
	for second in 6 * GameClock.PERIOD: s.advance_time(1.0)
	check(s.supply.procurement==CivilianSupply.Procurement.FULFILLED and s.governance.region(W).procurement_deliveries==1,
		"实际抵达后仅一笔采购与一次服务提升")
	check(co.paid>0 and co.realized>0 and s.tablet.messages.entries.filter(
		func(row: Dictionary) -> bool: return String(row.get("economic_ref","")).begins_with("dividend/isa_000001/")).size()==1,
		"同一真实运单利润触发一次自动派息")
	check(s.supply.hull_ready(),"施工与验收按原期限完成")
	var funds := s.ledger.cash(co.id)
	var delivered := s.enterprise.buy_ship(s,"player",co.id,W,s.enterprise.quote(s))
	check(delivered.ok and s.ledger.cash(co.id)==funds-EnterpriseService.PRICE,"通过真正购船入口完成唯一交船")
	check(same_accounts(s),"所有余额仍守恒")
	return co.id

func _write_phase() -> void:
	var s := await _prepared()
	var interior := current_scene as StationInterior
	interior.open_tablet(&"profile")
	await _frames(3)
	var shell := interior.notification_tablet()
	var save := shell.status.get_node("SaveGame") as Button
	check(save.visible,"真实平板中可保存")
	save.pressed.emit()
	await _frames(2)
	var external := root.get_node_or_null("ExternalUi")
	check(external != null and external._mode == "save", "平板保存按钮打开手动槽位界面")
	if external == null: return
	external._confirm.pressed.emit()
	await _frames(2)
	var loaded := RpgSaveSlotCatalog.read_slot("manual_01")
	check(loaded.ok,"平板写盘后可通过真实读取接口 "+str(loaded.get("reason","")) + " · " + save.tooltip_text)
	if not loaded.ok: return
	check(external._status.text == "已保存" and external._info.text.contains("保存时间"),
		"保存反馈不会覆盖手动槽位详情")
	external.close_panel()
	await _frames(2)
	check(loaded.state.supply.yard.next_cycle==s.supply.yard.next_cycle
		and loaded.state.supply.shipment_ref==s.supply.shipment_ref and loaded.state.clock.remainder==s.clock.remainder,
		"在途单、计时器和未完成工程精确落盘")
	var capture := RpgSaveStore.snapshot(s)
	var damaged: Dictionary = capture.data.duplicate(true)
	damaged.state.fields.clock.fields.seconds = -1
	check(not RpgSaveStore.from_snapshot(damaged).ok,"类型正确但逻辑无效的存档被拒绝")
	damaged.state.fields.clock.fields.seconds = s.clock.seconds
	damaged.state.fields.clock[&"@voyager.object"] = "UnknownScript"
	check(not RpgSaveStore.from_snapshot(damaged).ok,"白名单外对象被拒绝")
	var after := _complete(s)
	var file := FileAccess.open(EXPECTED,FileAccess.WRITE)
	file.store_var(_outcome(s,after))
	file.close()

func _resume_phase() -> void:
	# 两进程续跑都使用相同的模拟增量；屏幕帧不额外注入墙钟。
	RpgSession.set_process(false)
	check(FileAccess.file_exists(EXPECTED),"新进程发现独立记录的不中断结果")
	SceneManager.change_scene("start_page")
	await _frames()
	var screen := current_scene
	var btn := screen.get_node("Content/Stage/MenuScroll/MenuList/ContinueButton") as Button
	check(btn.visible,"重新启动的标题页识别存档")
	btn.pressed.emit()
	await _frames()
	check(current_scene is StationInterior and RpgSession.state!=null,"标题继续进入真实 RPG 场景")
	var s := RpgSession.state
	if not s: return
	RpgSession.set_process(false)
	check(s.supply.procurement==CivilianSupply.Procurement.OPEN and s.supply.yard.stage==IndustryOrder.Stage.BUILDING
		and s.knowledge().favorites.has("well/twin_tide"),"加载时没有提前结算，保留待定工作和收藏")
	var after := _complete(s)
	var file := FileAccess.open(EXPECTED,FileAccess.READ)
	var observed := _outcome(s,after)
	var expected: Variant = file.get_var(false) if file else null
	if expected is Dictionary and expected!=observed:
		for key in observed:
			if observed[key]!=expected.get(key): print("resume mismatch: ",key," actual=",observed[key]," expected=",expected.get(key))
	check(expected is Dictionary and observed==expected,"跨两个 Godot 进程，后续总账、时钟、RNG、路程、税、服务、分红与不中断完全一致")
	if file: file.close()
	var snapshot := _outcome(s,after)
	check(RpgSaveStore.write(s).ok and RpgSaveStore.write(s).ok,"完成后的状态有主档与上个有效版本")
	var raw := FileAccess.open(RpgSaveStore.SLOT,FileAccess.WRITE)
	raw.store_8(0x01)
	raw.close()
	var recovered := RpgSaveStore.read()
	check(recovered.ok and recovered.recovered and _outcome(recovered.state,after)==snapshot,"残缺主档仅回落有效备份")
	var loaded := RpgSession.continue_saved_game()
	await _frames()
	check(loaded.ok and loaded.recovered,"继续读取备份成功")
	s = RpgSession.state
	var co := s.enterprise.company(s,after)
	var before := s.ledger.sequence
	var old_paid := co.paid
	var ship := s.economy.fleet.ships.values().filter(func(c: ConvoyState) -> bool: return c.company==after).front() as ConvoyState
	s.economy.fleet.arrive(s,ship,1)
	check(not s.enterprise.buy_ship(s,"player",co.id,W,s.enterprise.quote(s)).ok,"读档后不能重复交付同一货船")
	s.enterprise.review(s)
	check(s.governance.region(W).procurement_deliveries==1 and co.paid==old_paid and s.ledger.sequence==before,
		"回档重入不重复派息、不重扣税款/服务或货船")
	var incompatible := FileAccess.open(BAD,FileAccess.WRITE)
	incompatible.store_32(RpgSaveStore.MAGIC)
	incompatible.store_32(99999)
	incompatible.store_buffer(PackedByteArray([0]).duplicate())
	for i in 40: incompatible.store_8(0)
	incompatible.close()
	var digest := FileAccess.get_sha256(BAD)
	var rejected := RpgSession.continue_saved_game(BAD)
	check(not rejected.ok and RpgSession.state==s and s.ledger.sequence==before and FileAccess.get_sha256(BAD)==digest,
		"未知版本不替换现场进度，也不覆盖文件")
