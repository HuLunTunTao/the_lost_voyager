extends "res://scripts/test/governance_test_kit.gd"

const Stepper = preload("res://scripts/debug/rpg_clock_stepper.gd")
const SAVE := "user://time_probe.sav"
const LIMIT := GameClock.PERIOD * 6
const GOAL := 1

func _run() -> void:
	var mode := OS.get_environment("VOYAGER_TIME_PROBE")
	if mode=="reopen":
		var restored := RpgSaveStore.read(SAVE)
		check(restored.ok,"独立新进程打开真实快进测试档")
		if restored.ok:
			var restored_state: UniverseState = restored.state
			var restored_proof := _proof(restored_state, "reopen", restored_state.clock.seconds)
			check(not String(restored_proof.digest).is_empty(),"新进程取得同一完整状态数据")
			print("FAST_FORWARD_PROOF ",JSON.stringify(restored_proof))
		done("rpg_fast_forward/reopen")
		return
	check(mode in ["frame","layer"],"指定 frame 或 layer 的隔离快测")
	if mode not in ["frame","layer"]:
		done("rpg_fast_forward")
		return
	RpgSession.set_process(false)
	var t0 := Time.get_ticks_msec()
	await _check_debug_page()
	var model := UniverseState.create_new(47)
	var start := model.clock.seconds
	var ui_start := Time.get_ticks_msec()
	# A real Godot timer while the RPG world is stopped; a native frame driver can hurry it.
	await create_timer(1.0).timeout
	var ui_ms := Time.get_ticks_msec()-ui_start
	check(model.clock.seconds==start,"Godot 界面计时不碰独立世界时钟")
	var model_begin := Time.get_ticks_msec()
	var goal := func(s: UniverseState) -> bool: return s.supply.plant.batches>=GOAL
	if mode=="frame":
		while not goal.call(model) and model.clock.seconds-start<LIMIT:
			await process_frame
			model.advance_time(root.get_process_delta_time())
		check(goal.call(model),"基准路径在真实帧步进中等到工厂完成")
	else:
		var result := Stepper.until(model,goal,LIMIT)
		check(result.ok and result.elapsed==model.clock.seconds-start,"项目快进停在指定真实入库批次")
	var model_ms := Time.get_ticks_msec()-model_begin
	check(model.supply.plant.batches==GOAL and model.clock.seconds-start<=LIMIT,"不多结算下一份产出")
	var check_zero := Stepper.until(model,goal,12)
	check(check_zero.ok and check_zero.elapsed==0,"已到达条件时不重复推进或扣款")
	var deadline := Stepper.until(model,func(_s:UniverseState)->bool: return false,0)
	check(not deadline.ok and deadline.reason==&"limit" and deadline.elapsed==0,"到达限额不额外处理一个游戏秒")
	var reference := UniverseState.create_new(47)
	reference.advance_time(float(model.clock.seconds-start))
	var before := _evidence(model)
	check(not before.is_empty() and before==_evidence(reference),"和原游戏时钟独立推进到同一个秒，完整账本、市场、舰队和任务图一致")
	var saved := RpgSaveStore.write(model,SAVE)
	var loaded := RpgSaveStore.read(SAVE)
	check(saved.ok and loaded.ok and _evidence(loaded.state)==before,"真实写盘再打开保留同一张状态图")
	var proof := _proof(model,mode,model.clock.seconds-start)
	proof["ui_wall_ms"] = ui_ms
	proof["model_wall_ms"] = model_ms
	proof["probe_wall_ms"] = Time.get_ticks_msec()-t0
	print("FAST_FORWARD_PROOF ",JSON.stringify(proof))
	done("rpg_fast_forward")

func _proof(s: UniverseState, mode: String, elapsed: int) -> Dictionary:
	return {"mode":mode,"seconds":elapsed,"cycle":s.clock.cycle,"batches":s.supply.plant.batches,
		"paid_rows":s.ledger.sequence,"stock":s.market_for(CivilianSupply.PLANT).stock_of(CivilianSupply.COMPONENT),
		"digest":_evidence(s)}

func _evidence(s: UniverseState) -> String:
	var snap := RpgSaveStore.snapshot(s)
	if not snap.ok: return ""
	# Frame scheduling can leave a sub-second remainder; retain every completed second and every domain entry.
	snap.data.state.fields.clock.fields.remainder = 0.0
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(var_to_bytes(snap.data))
	return hash.finish().hex_encode()

func _check_debug_page() -> void:
	RpgSession.start_new_session()
	for _frame in 6:
		await process_frame
	var station := current_scene as StationInterior
	check(station!=null and RpgSession.state!=null,"真实场景停靠后才可操作开发者面板")
	if not station or not RpgSession.state: return
	check(not RpgSession.debug_advance_clock(1).ok and not RpgSession.set_debug_time_scale(2),"未开启开发者模态时拒绝操作")
	var tools := station._developer_tools
	check(is_instance_valid(tools),"调试版加载现有 F10 面板")
	if not is_instance_valid(tools): return
	tools.call("_set_open",true)
	var tabs: TabContainer = null
	for node in tools.find_children("*","TabContainer",true,false):
		var candidate := node as TabContainer
		for i in candidate.get_tab_count():
			if candidate.get_tab_title(i)=="时间":
				tabs = candidate
				tabs.current_tab = i
				break
		if tabs: break
	check(tabs!=null and tools.find_child("DebugTimeStatus",true,false)!=null,"现有 F10 面板存在独立时间页")
	if not tabs:
		tools.call("close")
		return
	var second := RpgSession.state.clock.seconds
	tools.call("_set_time_speed",2)
	check(is_equal_approx(Engine.time_scale,2.0) and RpgSession.debug_time_scale()==2,"实际按钮入口启用 Godot 2×")
	check(not RpgSession.debug_advance_clock(1).ok and RpgSession.state.clock.seconds==second,"Godot 倍速时拒绝额外的手动世界时钟")
	tabs.current_tab = (tabs.current_tab+1) % tabs.get_tab_count()
	check(is_equal_approx(Engine.time_scale,1.0),"离开时间页立即恢复默认")
	for i in tabs.get_tab_count():
		if tabs.get_tab_title(i)=="时间":
			tabs.current_tab = i
			break
	PlayerInputService.push_modal(&"time_probe_overlay")
	check(not RpgSession.debug_advance_clock(1).ok,"非开发者顶层模态拒绝步进")
	PlayerInputService.pop_modal(&"time_probe_overlay")
	var step := RpgSession.debug_advance_clock(1)
	check(step.ok and step.elapsed==GameClock.PERIOD and RpgSession.state.clock.seconds==second+GameClock.PERIOD,
		"F10 按一个周期精确推进 12 秒且保持原有 _process 关闭")
	RpgSession.set_process(true)
	var denied := Stepper.until(RpgSession.state,func(_s:UniverseState)->bool: return false,12,RpgSession)
	RpgSession.set_process(false)
	check(denied.reason==&"live_clock" and denied.elapsed==0,"自动驱动仍在运行时直接步进被挡住")
	tools.call("_set_time_speed",4)
	tools.call("close")
	check(is_equal_approx(Engine.time_scale,1.0),"关闭面板清理倍率")
	# Separately validate tablet's slower modal cannot remember a developer multiplier as its base.
	tools.call("_set_open",true)
	tools.call("_set_time_speed",2)
	station.open_tablet(&"home")
	await process_frame
	var tablet := station.notification_tablet()
	check(is_instance_valid(tablet) and is_equal_approx(Engine.time_scale,0.2),"平板接管前先撤销开发者倍率，再按平板自身规则减速")
	station.close_active_modal()
	await process_frame
	check(is_equal_approx(Engine.time_scale,1.0),"退出平板不会突然恢复开发者倍速")
	station.queue_free()
	await process_frame
