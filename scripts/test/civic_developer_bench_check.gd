extends "res://scripts/test/governance_test_kit.gd"

var _test_tools: CanvasLayer
var _points: RpgDeveloperTestPoints
var _bench: Control
var _original: UniverseState
var _tabs: TabContainer
var _baseline: PackedByteArray
var _main_hash: String
var _backup_hash: String
var _original_scale: float
var _original_notice_serial: int

func _run() -> void:
	RpgSession.start_new_session()
	await _frames()
	_original=RpgSession.state
	if not _original or not current_scene is StationInterior:
		check(false,"通过真实驻站新局启动验收")
		done("civic_developer_bench")
		return
	var first := RpgSession.save_game()
	var second := RpgSession.save_game()
	_main_hash=FileAccess.get_sha256(RpgSaveStore.SLOT)
	_backup_hash=FileAccess.get_sha256(RpgSaveStore.SLOT+".bak")
	_original_scale=Engine.time_scale
	check(first.ok and second.ok and not _main_hash.is_empty() and not _backup_hash.is_empty(),
		"只在本测试进程的隔离 XDG 中生成真实普通主档与备份")
	_test_tools=(current_scene as StationInterior).get("_developer_tools")
	_key(KEY_F10)
	await _frames()
	check(_test_tools and _test_tools.get("_open") and PlayerInputService.top_modal()==&"developer_tools",
		"真实 F10 事件打开驻站开发者工具并锁定驻站移动")
	_tabs=_test_tools.find_children("*","TabContainer",true,false)[0] as TabContainer
	var index := -1
	for i in _tabs.get_tab_count():
		if _tabs.get_tab_title(i)=="测试点": index=i
	if index<0:
		check(false,"已有 F10 测试点页签保留")
		done("civic_developer_bench")
		return
	_tabs.current_tab=index
	await _frames()
	_points=_test_tools.find_child("DeveloperTestPoints",true,false) as RpgDeveloperTestPoints
	check(_points and _points.get_node("%Legacy/Hint").text.contains("直接改写当前会话") and _points._civil_entry.is_visible_in_tree(),
		"驻站页并列提示旧测试点会改写与新沙盘不会改写，不混用操作")
	_baseline=_encoded(_original)
	_original_notice_serial=_notice_serial()
	var old_selection := _points._point.selected
	_click(_points._civil_entry)
	_bench=_points.get("_civil_panel") as Control
	check(_bench and _bench.is_visible_in_tree() and not RpgSession.is_processing() and not _points._legacy.visible,
		"真实鼠标进入沙盘，原会话暂停而未进入任何测试世界")
	if not _bench:
		done("civic_developer_bench")
		return
	await _frames()
	_check_original("打开沙盘期间")
	await _funding()
	await _consent()
	await _freight()
	var back := _bench.get_node("%Back") as Button
	_click(back)
	check(not is_instance_valid(_points.get("_civil_panel")) and RpgSession.is_processing()
		and _points._legacy.visible and _points._point.selected==old_selection and PlayerInputService.top_modal()==&"developer_tools",
		"退出沙盘恢复原控制、原页签和旧测试点选择，不关闭上级 F10")
	_check_original("原路退出（同一帧）")
	await _frames() # Container relayout after revealing the legacy controls.
	_baseline=_encoded(_original)
	_click(_points._civil_entry)
	_bench=_points.get("_civil_panel") as Control
	check(_bench and _sandbox()==null and (_bench.get_node("%Advance") as Button).disabled,"再次进入没有遗留临时存档或旧阶段")
	await _frames()
	_choose_case(1)
	var lab := _bench
	check(_sandbox()!=null,"离开页签前有真实非空临时沙盘")
	_tabs.current_tab=0
	check(not is_instance_valid(_points.get("_civil_panel")) and RpgSession.is_processing()
		and lab.get("_exercise").get("_sandbox")==null,"切换 F10 页签也丢弃临时状态并归还时钟")
	_check_original("切换页签（同一帧）")
	_tabs.current_tab=index
	await _frames()
	_baseline=_encoded(_original)
	_click(_points._civil_entry)
	_bench=_points.get("_civil_panel") as Control
	await _frames()
	_choose_case(2)
	var closing_lab := _bench
	check(_sandbox()!=null,"关闭 F10 前有真实非空临时沙盘")
	_key(KEY_F10)
	check(not is_instance_valid(_points.get("_civil_panel")) and RpgSession.is_processing()
		and PlayerInputService.top_modal()!=&"developer_tools" and closing_lab.get("_exercise").get("_sandbox")==null,
		"F10 收起上级窗口也清除沙盘并恢复普通处理")
	_check_original("F10 收起（同一帧）")
	var clock_before := _original.clock.remainder
	await create_timer(0.055).timeout
	check(_original.clock.remainder!=clock_before and RpgSession.state==_original,
		"离开沙盘后真实原会话恢复正常时钟")
	RpgSession.undock_to_well()
	await _frames()
	if current_scene is GravityWellGround:
		var flight := (current_scene as GravityWellGround).get("_developer_tools") as CanvasLayer
		var flight_points := flight.find_child("DeveloperTestPoints",true,false) as RpgDeveloperTestPoints
		check(flight_points and not flight_points.offer_civil_bench and not flight_points._civil_entry.visible,
			"正常离港后的飞行 F10 未提供驻站临时沙盘")
	else:
		check(false,"真实离港进入普通飞行上下文")
	if current_scene: current_scene.queue_free()
	await _frames()
	done("civic_developer_bench")


func _frames() -> void:
	for i in 8: await process_frame


func _key(code: Key) -> void:
	var a := InputEventKey.new()
	a.keycode=code
	a.physical_keycode=code
	a.pressed=true
	root.push_input(a,true)
	var b := a.duplicate() as InputEventKey
	b.pressed=false
	root.push_input(b,true)


func _click(button: Button) -> void:
	var a := InputEventMouseButton.new()
	a.button_index=MOUSE_BUTTON_LEFT
	a.position=button.get_global_transform_with_canvas()*Vector2(button.size*0.5)
	a.global_position=a.position
	a.pressed=true
	root.push_input(a,true)
	var b := a.duplicate() as InputEventMouseButton
	b.pressed=false
	root.push_input(b,true)


func _encoded(s: UniverseState) -> PackedByteArray:
	var snap := RpgSaveStore.snapshot(s)
	return var_to_bytes(snap.data) if snap.ok else PackedByteArray()


func _check_original(where: String) -> void:
	check(RpgSession.state==_original and not _baseline.is_empty()
		and _encoded(_original)==_baseline and is_equal_approx(Engine.time_scale,_original_scale),
		where+"：原会话完整存档编码（含时钟、台账、通知、档案设置）逐字不变")
	check(FileAccess.get_sha256(RpgSaveStore.SLOT)==_main_hash and FileAccess.get_sha256(RpgSaveStore.SLOT+".bak")==_backup_hash,
		where+"：普通主存档和备份散列均未改变")
	check(_notice_serial()==_original_notice_serial,where+"：scratch 交易/政务没有发到全局通知 HUD")


func _notice_serial() -> int:
	var hud := NotificationService.peek_hud()
	return int(hud.get("_serial")) if hud else 0


func _sandbox() -> UniverseState:
	return _bench.get("_exercise").get("_sandbox") as UniverseState if is_instance_valid(_bench) else null


func _choose_case(index: int) -> void:
	var picker := _bench.get_node("%Cases") as OptionButton
	picker.select(index)
	picker.item_selected.emit(index)
	var reset := _bench.get_node("%Reset") as Button
	reset.grab_focus()
	_key(KEY_SPACE)


func _next() -> void:
	var run := _bench.get_node("%Advance") as Button
	run.grab_focus()
	_key(KEY_SPACE)


func _funding() -> void:
	_choose_case(0)
	await _frames()
	var s := _sandbox()
	if not s:
		check(false,"实际按钮键盘路径载入拨款沙盘")
		return
	check(s!=_original and s.clock.cycle==240 and s.ledger.cash(PublicForgeRefit.TREASURY)==553
		and s.forge_refit.material_price(s)==340 and s.forge_refit.fiscal_reserve(s)==60,
		"自然世界到 T240，单独移账得到 553、正式报价与保留门槛")
	var attempted := RpgSaveStore.write(s,RpgSaveStore.SLOT)
	var extra_path := "user://civil_bench_must_not_write.sav"
	check(not RpgSaveStore.snapshot(s).ok and not attempted.ok and not RpgSaveStore.write(s,extra_path).ok
		and not FileAccess.file_exists(extra_path) and not FileAccess.file_exists(RpgSaveStore.SLOT+".temp"),
		"由实际写入入口按临时会话身份阻止覆盖主档和另存")
	var initial_seq := s.ledger.sequence
	_next()
	check(s.forge_refit.phase==PublicForgeRefit.Phase.FILED and s.ledger.sequence==initial_seq
		and s.ledger.cash(PublicForgeRefit.TREASURY)==553 and s.ledger.cash(PublicForgeRefit.ESCROW)==0,
		"键盘提交真实办理只送签，既不扣款也不托管")
	_next()
	var row: Array = s.ledger.journal.history(PublicForgeRefit.TREASURY).filter(func(e: Dictionary) -> bool:
		return e.reason=="公共安保" and int(e.seq)>initial_seq)
	check(s.forge_refit.phase==PublicForgeRefit.Phase.REJECTED and s.forge_refit.last_reason==&"no_funds"
		and s.ledger.cash(PublicForgeRefit.TREASURY)==549 and row.size()==2 and row[0].delta==-2 and row[1].delta==-2,
		"两张真实周期账单 2+2，549 缺 1，政府拒绝且零托管")
	check((_bench.get_node("%Headline") as Label).text.contains("未拨款") and _fact("审核时金库／差额").contains("549 Cr ／ -1 Cr"),
		"实际读数明确拒绝和审核时 −1，不混成申报时余额")
	for variant in [554,555]:
		_next() # Rebuild a genuinely separate scratch starting from the same vanilla state.
		s=_sandbox()
		check(s.ledger.cash(PublicForgeRefit.TREASURY)==variant and s.ledger.cash(PublicForgeRefit.ESCROW)==0,
			"重建对照只有自己的起点，未复用上一个工程阶段")
		_next()
		_next()
		check(s.forge_refit.phase==PublicForgeRefit.Phase.FUNDED and s.ledger.cash(PublicForgeRefit.ESCROW)==490
			and s.ledger.cash(PublicForgeRefit.TREASURY)==variant-494
			and _fact("审核时金库／差额").contains("%d Cr ／ %+d Cr" % [variant-4,variant-554]),
			"550 / 551 正常政府审核足额托管，分别剩 60 / 61")
	var previous := s
	var reset := _bench.get_node("%Reset") as Button
	reset.grab_focus()
	_key(KEY_SPACE)
	check(_sandbox()!=previous and _sandbox().ledger.cash(PublicForgeRefit.TREASURY)==553,
		"重置只新建种子 47 沙盘并还原第一变体")
	_check_original("拨款三种审核及重置")


func _consent() -> void:
	var previous := _sandbox()
	_choose_case(1)
	await _frames()
	var s := _sandbox()
	if not s:
		check(false,"载入旧代表资格沙盘")
		return
	var r := s.governance.region(PublicForgeRefit.WELL)
	var item := s.peer_claims.current(PublicForgeRefit.WELL)
	var old_term := r.term
	var holder := r.holder
	var owner: StringName = s.facilities.titles[PublicForgeRefit.STATION].owner
	var operator := s.get_station_operator(PublicForgeRefit.STATION)
	check(s!=previous and item and item.active() and item.player_signatory==holder and item.amount==180,
		"实际已受理的双方旧提案依赖原代表；没有假造历史同意")
	_next()
	check(item.active() and not s.peer_claims.qualified(s,holder) and (_bench.get_node("%Note") as Label).text.contains("没有本版本答复权"),
		"撤权后即使试答复也由真正授权服务拒绝")
	_next()
	var treasury := s.governance.region(s.governance.governments[item.claimant].capital).treasury
	check(item.status==PeerClaim.Status.SUPERSEDED and r.term==old_term and r.holder==holder
		and s.facilities.titles[PublicForgeRefit.STATION].owner==owner and s.get_station_operator(PublicForgeRefit.STATION)==operator
		and not s.ledger.journal.history(treasury).any(func(e: Dictionary) -> bool: return e.ref==item.case_ref())
		and _fact("本案账上付款")=="0 Cr","真实答复点关闭，辖区、任期、产权和本案付款不变")
	_check_original("旧代表资格撤销及答复")


func _freight() -> void:
	_choose_case(2)
	await _frames()
	var s := _sandbox()
	if not s:
		check(false,"载入双潮货运沙盘")
		return
	var ref := s.supply.shipment_ref
	var ship := s.economy.fleet.ships.get(ref.get_slice("/",0)) as ConvoyState
	var r := s.governance.region(CivilianSupply.YARD_WELL)
	var escrow := CivilianSupply.CONTRACT_ACCOUNT
	var term := r.term
	check(ship and ship.quantity==6 and s.ledger.cash(escrow)==660 and s.supply.has_active_manifest(s,ref),
		"真正资金、承运、自有六件取自真实自然发运")
	var departure := ship.trip
	_next()
	check(r.term==term+1 and s.supply.shipment_ref==ref and ship.quantity==6 and s.ledger.cash(escrow)==660,
		"交接立即使旧订单失效，钱货各暂存")
	_next()
	check(_fact("撤回信誉事件")=="0" and s.supply.shipment_ref==ref and ship.quantity==6 and s.ledger.cash(escrow)==660,
		"显式旧撤回被拒绝，未记分也不释放货物")
	_next()
	check(s.ledger.cash(escrow)==0 and s.supply.shipment_ref.is_empty() and ship.quantity==6
		and s.ledger.journal.history(escrow).any(func(e: Dictionary) -> bool: return e.src==escrow and e.dst==r.treasury and e.amount==660),
		"一次真实 660 退同一地区账户，在途实货仍归承运人")
	_next()
	var rows := ship.history.filter(func(e: Dictionary) -> bool: return e.trip==departure)
	check(rows.size()==1 and rows[0].contract=="" and rows[0].qty==6
		and rows[0].receipt.term==r.term and rows[0].receipt.holder==r.holder and _fact("实际结算／契约")=="普通市场"
		and s.supply.procurement_receipt.is_empty(),"既有普通到货结算未变作旧公共履约")
	check((_bench.get_node("%Advance") as Button).disabled,"已完成的临时用例不会用同一个确认下第二个单")
	_check_original("旧运单换届、退款和独立到货")


func _fact(title: String) -> String:
	var grid := _bench.get_node("%Facts") as GridContainer
	for index in range(0,grid.get_child_count(),2):
		if grid.get_child(index).text==title: return grid.get_child(index+1).text
	return ""
