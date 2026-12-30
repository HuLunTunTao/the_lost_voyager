extends "res://scripts/test/automated_check_tree.gd"

## 战斗宿主与原生 RpgWorldRuntime/NativeWorldSimulation 的 L1/L2/L3 交接对照（不改原生运行时文件）：
## 同一 UniverseState 绝对 60Hz tick 同时推进双方，逐 tick 比较 qiming_hub 的井层：
## 1) 安全离井：L0→L1→L3（L1 到期且连续安全 >=600 步），逐 tick 零层差；
## 2) 危险离井：L0→L1→L2（L1 到期时仍有威胁）→ 解除危险 600 安全步 → L3；
## 3) 已回收 L3 休眠井由外部威胁同步唤醒到 L2，再安全回 L3。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_layer_handoff_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _WELL := &"qiming_hub"
const _OTHER := &"shattered_rim"
const L1_STEPS := 1800
const SAFE_STEPS := 600

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _native_layer(s: UniverseState, well: StringName) -> int:
	var sim: Variant = s.world.native_simulation() if s.world != null else null
	if sim == null:
		return -1
	return int(sim.well_info(s.world.well_native_id(well)).get("layer", -1))


func _enter(s: UniverseState, well: StringName, mode: StringName) -> GravityWellGround:
	await process_frame
	RpgSession.state = s
	RpgSession.set_process(false)
	RpgSession.enter_gravity_well(well, mode)
	var ground: GravityWellGround = null
	for i in 12:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._well != null:
			break
	await process_frame
	return ground


## 在玩家井内推进 30 个权威 tick，使原生世界与宿主都进入 L0 并共享同一离场步。
func _warm_in_l0(s: UniverseState, host: BattlefieldHost, service, ticks: int = 30) -> void:
	for i in ticks:
		s.advance_time(1.0 / 60.0)
		service.advance(s, s.absolute_tick())


func _run() -> void:
	if not ClassDB.class_exists(&"NativeWorldSimulation"):
		failures.append("NativeWorldSimulation unavailable")
	await _check_safe_handoff()
	await _check_danger_handoff()
	await _check_l3_threat_wake()
	if failures.is_empty():
		print("battlefield_layer_handoff_check: OK")
		finish_check(0)
	else:
		print("battlefield_layer_handoff_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _check_safe_handoff() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_Assert_keep(s.world != null and s.world.native_available(), "原生世界运行时不可用")
	if s.world == null or not s.world.native_available():
		return
	var ground := await _enter(s, _WELL, &"undock")
	var host: BattlefieldHost = ground._battle_host
	var service = ground._battle_service
	service.externally_driven = true
	await _warm_in_l0(s, host, service, 30)
	_Assert_keep(host.layer == 0 and _native_layer(s, _WELL) == 0, "热身阶段宿主/原生应同为 L0：%d/%d" % [host.layer, _native_layer(s, _WELL)])
	await _enter(s, _OTHER, &"jump_gate")
	var base := s.absolute_tick()
	host.resync_world_tick(base - 1)
	var other_host: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	other_host.resync_world_tick(base - 1)
	var transitions: Array = []
	var last_host := host.layer
	var last_native := _native_layer(s, _WELL)
	var mismatches := 0
	var l3_at := -1
	for i in 2000:
		s.advance_time(1.0 / 60.0)
		var tick := s.absolute_tick()
		service.advance(s, tick)
		var native := _native_layer(s, _WELL)
		if native != last_native:
			transitions.append([tick - base, "native", native])
			last_native = native
		if host.layer != last_host:
			transitions.append([tick - base, "host", host.layer, "safe", host.safe_steps])
			last_host = host.layer
		if native != host.layer:
			mismatches += 1
		if host.layer == 3 and native == 3:
			l3_at = tick - base
			break
	_Assert_keep(l3_at > 0, "安全离井未在 2000 步内双方进入 L3：host=%d native=%d" % [host.layer, _native_layer(s, _WELL)])
	_Assert_keep(mismatches == 0, "安全离井 L1→L3 逐 tick 层差 %d 次" % mismatches)
	_Assert_keep(l3_at >= L1_STEPS - 2 and l3_at <= L1_STEPS + 2, "安全离井 L3 交接步 %d，期望约 %d" % [l3_at, L1_STEPS])
	_Assert_keep(host.safe_steps >= SAFE_STEPS, "进入 L3 时安全步 %d < %d" % [host.safe_steps, SAFE_STEPS])
	print("battlefield_layer_handoff_check: safe L0->L1->L3 at +%d transitions=%s mismatches=%d" % [l3_at, str(transitions), mismatches])


func _check_danger_handoff() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	if s.world == null or not s.world.native_available():
		return
	var ground := await _enter(s, _WELL, &"undock")
	var host: BattlefieldHost = ground._battle_host
	var service = ground._battle_service
	service.externally_driven = true
	await _warm_in_l0(s, host, service, 30)
	await _enter(s, _OTHER, &"jump_gate")
	var base := s.absolute_tick()
	host.resync_world_tick(base - 1)
	var other_host: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	other_host.resync_world_tick(base - 1)
	var sim: Variant = s.world.native_simulation()
	var wid: int = s.world.well_native_id(_WELL)
	var transitions: Array = []
	var last_host := host.layer
	var last_native := _native_layer(s, _WELL)
	var mismatches := 0
	var l2_at := -1
	var danger_tick := L1_STEPS - 150
	for i in 2000:
		if i == danger_tick:
			host.notify_threat()
			sim.set_well_danger(s.world.writer_token(), wid, true)
			transitions.append([i, "danger_on"])
		s.advance_time(1.0 / 60.0)
		var tick := s.absolute_tick()
		service.advance(s, tick)
		var native := _native_layer(s, _WELL)
		if native != last_native:
			transitions.append([tick - base, "native", native])
			last_native = native
		if host.layer != last_host:
			transitions.append([tick - base, "host", host.layer, "safe", host.safe_steps])
			last_host = host.layer
		if native != host.layer:
			mismatches += 1
		if host.layer == 2 and native == 2:
			l2_at = tick - base
			break
	_Assert_keep(l2_at > 0, "危险离井未在 2000 步内双方进入 L2：host=%d native=%d" % [host.layer, _native_layer(s, _WELL)])
	_Assert_keep(mismatches == 0, "危险离井 L1→L2 逐 tick 层差 %d 次" % mismatches)
	_Assert_keep(l2_at >= L1_STEPS - 2 and l2_at <= L1_STEPS + 2, "危险离井 L2 交接步 %d，期望约 %d" % [l2_at, L1_STEPS])
	# 同步解除危险：双方连续安全 600 步后一起回 L3。
	host.set("_threat_remaining", 0)
	sim.set_well_danger(s.world.writer_token(), wid, false)
	var l3_at := -1
	var release_base := s.absolute_tick()
	last_host = host.layer
	last_native = _native_layer(s, _WELL)
	for i in 900:
		s.advance_time(1.0 / 60.0)
		var tick := s.absolute_tick()
		service.advance(s, tick)
		var native := _native_layer(s, _WELL)
		if native != last_native:
			transitions.append([tick - base, "native", native])
			last_native = native
		if host.layer != last_host:
			transitions.append([tick - base, "host", host.layer, "safe", host.safe_steps])
			last_host = host.layer
		if native != host.layer:
			mismatches += 1
		if host.layer == 3 and native == 3:
			l3_at = tick - release_base
			break
	_Assert_keep(l3_at > 0, "解除危险后未在 900 步内双方回到 L3")
	_Assert_keep(mismatches == 0, "危险解除 L2→L3 逐 tick 层差 %d 次" % mismatches)
	_Assert_keep(l3_at >= SAFE_STEPS - 2 and l3_at <= SAFE_STEPS + 2, "L2→L3 安全交接步 %d，期望约 %d" % [l3_at, SAFE_STEPS])
	_Assert_keep(host.safe_steps >= SAFE_STEPS, "L2→L3 时宿主安全步 %d" % host.safe_steps)
	print("battlefield_layer_handoff_check: danger L0->L1->L2 at +%d, release->L3 after %d transitions=%s mismatches=%d" % [
		l2_at, l3_at, str(transitions), mismatches])


func _check_l3_threat_wake() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	if s.world == null or not s.world.native_available():
		return
	var ground := await _enter(s, _WELL, &"undock")
	var host: BattlefieldHost = ground._battle_host
	var service = ground._battle_service
	service.externally_driven = true
	await _warm_in_l0(s, host, service, 30)
	await _enter(s, _OTHER, &"jump_gate")
	var base := s.absolute_tick()
	host.resync_world_tick(base - 1)
	var other_host: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	other_host.resync_world_tick(base - 1)
	var sim: Variant = s.world.native_simulation()
	var wid: int = s.world.well_native_id(_WELL)
	var l3_at := -1
	for i in 2000:
		s.advance_time(1.0 / 60.0)
		var tick := s.absolute_tick()
		service.advance(s, tick)
		if host.layer == 3 and _native_layer(s, _WELL) == 3:
			l3_at = tick - base
			break
	_Assert_keep(l3_at > 0, "唤醒测试未先进入双方 L3")
	if l3_at <= 0:
		return
	# L3 休眠井由外部威胁同步唤醒到 L2：下一 tick 双方都应为 L2。
	host.notify_threat()
	sim.set_well_danger(s.world.writer_token(), wid, true)
	var mismatches := 0
	var woke_at := -1
	for i in 4:
		s.advance_time(1.0 / 60.0)
		var tick := s.absolute_tick()
		service.advance(s, tick)
		var native := _native_layer(s, _WELL)
		if native != host.layer:
			mismatches += 1
		if host.layer == 2 and native == 2:
			woke_at = i + 1
			break
	_Assert_keep(woke_at == 1 and mismatches == 0, "L3→L2 威胁唤醒未在同一 tick 对齐：woke_at=%d mismatches=%d host=%d native=%d" % [woke_at, mismatches, host.layer, _native_layer(s, _WELL)])
	print("battlefield_layer_handoff_check: L3 at +%d, synchronized threat wake L3->L2 tick=%d" % [l3_at, woke_at])


func _Assert_keep(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error("battlefield_layer_handoff_check: " + message)
