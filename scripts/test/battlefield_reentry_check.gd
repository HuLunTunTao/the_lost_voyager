extends "res://scripts/test/automated_check_tree.gd"

## 多井折返连续性与层级切换验收（计划 6.1–6.3、6.10）：
## L0→L1 隐藏 300 步后折返仍为同一实例；NPC 驾驶员/目标/位置/速度/护盾/弹药/冷却连续；
## L1 到期按危险转 L2、连续安全 600 步转 L3、休眠后被观察者或威胁唤醒；检查点恢复后逐步一致。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_reentry_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const AGGRESSIVE_PROFILE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _new_host(well_id: StringName, node_name: String) -> BattlefieldHost:
	var host: BattlefieldHost = _Host.new(well_id)
	host.name = node_name
	root.add_child(host)
	return host


func _aggressive_profile() -> NpcProfile:
	var profile := AGGRESSIVE_PROFILE.duplicate(true) as NpcProfile
	profile.personality = NpcProfile.Personality.AGGRESSIVE
	profile.duty = NpcProfile.Duty.FREE
	profile.flee_hp_ratio = 0.0
	profile.engage_radius = 1000.0
	return profile


func _durable_loadout() -> ShipLoadout:
	var loadout := ShipLoadout.make_default()
	loadout.hp_max = 5000
	loadout.shield_max = 500.0
	loadout.shield_regen_delay = 2.0
	loadout.shield_regen_per_sec = 80.0
	loadout.kinetic_resist = 0.2
	loadout.energy_resist = 0.2
	return loadout


func _ship_state(ship: Ship) -> Dictionary:
	var weapons: Array = []
	for slot in ship.weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			weapons.append({
				"ammo": slot.weapon.ammo,
				"cooldown_left": slot.weapon.cooldown_left,
				"can_fire": slot.weapon.can_fire,
				"extra": slot.weapon.get_script() == null,
			})
	return {
		"position": ship.position,
		"rotation": ship.rotation_node.rotation if ship.rotation_node != null else ship.rotation,
		"velocity": ship.velocity,
		"hp": ship.hp,
		"shield": ship.shield,
		"cooling": ship.cooling_remaining,
		"weapons": weapons,
	}


func _states_equal(a: Dictionary, b: Dictionary, tolerance: float = 0.01) -> bool:
	if int(a["hp"]) != int(b["hp"]):
		return false
	if absf(float(a["shield"]) - float(b["shield"])) > tolerance:
		return false
	if (a["position"] as Vector2).distance_to(b["position"]) > tolerance:
		return false
	if (a["velocity"] as Vector2).distance_to(b["velocity"]) > tolerance:
		return false
	if absf(float(a["cooling"]) - float(b["cooling"])) > tolerance:
		return false
	var aw: Array = a["weapons"]
	var bw: Array = b["weapons"]
	if aw.size() != bw.size():
		return false
	for i in aw.size():
		if int(aw[i]["ammo"]) != int(bw[i]["ammo"]):
			return false
		if absf(float(aw[i]["cooldown_left"]) - float(bw[i]["cooldown_left"])) > tolerance:
			return false
	return true


func _run() -> void:
	await _check_l1_leave_and_return_npc()
	await _check_layer_transitions()
	await _check_checkpoint_restore()
	await _check_same_coords_ai_isolation()
	if failures.is_empty():
		print("battlefield_reentry_check: OK")
		finish_check(0)
	else:
		print("battlefield_reentry_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _check_l1_leave_and_return_npc() -> void:
	SimRng.lock_to(4711)
	var host := _new_host(&"reentry_well", "HostReentry")
	host.enter_observer(&"p1")
	var profile := _aggressive_profile()
	var blue := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Blue", null, _durable_loadout(), true),
		{"entity_id": &"blue", "profile": profile})
	var red := host.spawn_ship(_Support.make_ship(1, Vector2(450, 0), "Red", null, _durable_loadout(), true),
		{"entity_id": &"red", "profile": profile})
	blue.overheat_disabled = true
	red.overheat_disabled = true
	await physics_frame
	await physics_frame
	_Assert.keep(host.layer == BattlefieldHost.Layer.L0, "观察者进入后应为 L0，实际 %s" % host.layer_name(), failures)
	_Assert.keep(not host.presentation_muted and host.observed, "L0 应打开表现", failures)
	for tick in 95:
		host.advance_to(tick)
	# 记录离场前身份与状态；NPC 战斗应已产生真实伤害。
	var blue_pilot: NpcPilot = blue.get_node_or_null("Pilot") as NpcPilot
	var red_pilot: NpcPilot = red.get_node_or_null("Pilot") as NpcPilot
	_Assert.keep(blue_pilot != null and red_pilot != null, "NPC 舰缺少 NpcPilot", failures)
	if blue_pilot == null or red_pilot == null:
		host.queue_free()
		return
	_Assert.keep(blue_pilot.active_decision_backend() == "native", "NPC 决策后端不是 native", failures)
	var blue_controller_id := blue_pilot._native_controller.get_instance_id()
	var red_controller_id := red_pilot._native_controller.get_instance_id()
	var blue_pilot_id := blue_pilot.get_instance_id()
	var blue_ship_id := blue.get_instance_id()
	var red_ship_id := red.get_instance_id()
	var created_before: int = NpcPilot.native_created
	var seq_before_leave := host.last_event_seq()
	var events_before := host.damage_event_count()
	var blue_pos_before_leave := blue.position
	var blue_vel_before_leave := blue.velocity
	var blue_state_leave := _ship_state(blue)
	var red_state_leave := _ship_state(red)
	var blue_inspect_a := blue_pilot.native_inspect()
	var red_inspect_a := red_pilot.native_inspect()
	_Assert.keep(not blue_inspect_a.is_empty() and not red_inspect_a.is_empty(), "原生 NPC 无法 inspect", failures)
	_Assert.keep(seq_before_leave > 0, "前 95 步 NPC 混战没有产生真实伤害", failures)

	# 最后一位观察者离场：进入 L1，关闭表现，但原实例继续 60Hz。
	host.leave_observer(&"p1")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1, "离场后应为 L1，实际 %s" % host.layer_name(), failures)
	_Assert.keep(host.l1_remaining_steps() == 1800, "L1 首轮保留应为 1800 步，实际 %d" % host.l1_remaining_steps(), failures)
	_Assert.keep(host.presentation_muted and not host.observed, "L1 应静音并关闭表现", failures)
	var leave_tick := host.world_tick
	var blue_after_one := {}
	for tick in range(95, 95 + 300):
		_Assert.keep(host.advance_to(tick), "L1 第 %d 步推进失败：%s" % [tick, host.last_error], failures)
		if tick == 95:
			blue_after_one = _ship_state(blue)
	_Assert.keep(host.world_tick == leave_tick + 300, "隐藏 300 步后 world_tick=%d，期望 %d" % [host.world_tick, leave_tick + 300], failures)
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1, "300 步未到 1800 不应离开 L1", failures)
	_Assert.keep(host.l1_remaining_steps() == 1500, "离场 300 步后 L1 剩余 %d，期望 1500" % host.l1_remaining_steps(), failures)
	_Assert.keep(is_instance_valid(host) and is_instance_valid(blue) and is_instance_valid(red), "折返前舰船被释放", failures)
	_Assert.keep(blue.get_instance_id() == blue_ship_id and red.get_instance_id() == red_ship_id, "舰船实例被重建", failures)
	_Assert.keep(blue_pilot.get_instance_id() == blue_pilot_id, "NPC 驾驶员实例被重建", failures)
	_Assert.keep(blue_pilot._native_controller.get_instance_id() == blue_controller_id \
		and red_pilot._native_controller.get_instance_id() == red_controller_id, "原生 NpcController 被重新初始化", failures)
	_Assert.keep(NpcPilot.native_created == created_before, "隐藏期间新建了 NpcController：%d -> %d" % [created_before, NpcPilot.native_created], failures)
	# 隐藏第一步位置/速度连续（未瞬移、未回出生点）。
	var step_move := (blue_after_one["position"] as Vector2).distance_to(blue_pos_before_leave)
	_Assert.keep(step_move > 0.0 and step_move < 30.0, "离场后首步位移 %.2f 不连续" % step_move, failures)
	_Assert.keep((blue_after_one["velocity"] as Vector2).distance_to(blue_vel_before_leave) < 30.0, "离场后首步速度跳变", failures)
	# 隐藏期间的状态不是出生满值；护盾/血量/弹药/冷却按连续时钟演化。
	var blue_state_hidden := _ship_state(blue)
	var red_state_hidden := _ship_state(red)
	_Assert.keep(blue.position.distance_to(Vector2.ZERO) > 5.0 or red.position.distance_to(Vector2(450, 0)) > 5.0, "NPC 混战位置没有演化", failures)
	var changed := not _states_equal(blue_state_leave, blue_state_hidden, 0.0) or not _states_equal(red_state_leave, red_state_hidden, 0.0)
	_Assert.keep(changed, "隐藏 300 步内状态没有演化", failures)
	# 归因事件：隐藏期间新增事件序号严格递增、不重复、tick 落在隐藏窗口内。
	var events_hidden := host.get_damage_events(seq_before_leave)
	var prev_seq := seq_before_leave
	var all_in_window := true
	for event in events_hidden:
		if int(event["seq"]) <= prev_seq:
			all_in_window = false
		prev_seq = int(event["seq"])
		if int(event["tick"]) <= leave_tick or int(event["tick"]) > host.world_tick:
			all_in_window = false
		if StringName(event["well_id"]) != &"reentry_well":
			all_in_window = false
	_Assert.keep(all_in_window, "隐藏期间事件序号或 tick 窗口不连续", failures)
	_Assert.keep(host.damage_event_count() == events_before + events_hidden.size(), "隐藏期间事件计数不一致", failures)
	_Assert.keep(host.last_event_seq() == prev_seq, "事件序号与最后事件不一致", failures)
	var blue_inspect_b := blue_pilot.native_inspect()
	var red_inspect_b := red_pilot.native_inspect()
	_Assert.keep(not blue_inspect_b.is_empty() and not red_inspect_b.is_empty(), "折返前原生控制器失效", failures)

	# 折返：同一实例从 L1 取消回收，直接回 L0，剩余保留清零。
	host.enter_observer(&"p1")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L0, "300 步折返后应为 L0，实际 %s" % host.layer_name(), failures)
	_Assert.keep(host.observed and not host.presentation_muted, "折返后应恢复观察状态", failures)
	_Assert.keep(host.l1_remaining_steps() == 0, "折返后 L1 计时未清零", failures)
	_Assert.keep(host.subscriber_count() == 1, "折返后订阅数 %d" % host.subscriber_count(), failures)
	_Assert.keep(host.last_event_seq() == prev_seq, "折返瞬间重复提交了事件", failures)
	var resume_tick := host.world_tick
	var blue_pos_return := blue.position
	var blue_state_return := _ship_state(blue)
	_Assert.keep(host.advance_to(resume_tick + 1), "折返后下一步推进失败", failures)
	var blue_step := blue.position.distance_to(blue_pos_return)
	_Assert.keep(blue_step < 30.0, "折返后首步位移 %.2f 不连续" % blue_step, failures)
	_Assert.keep(host.world_tick == resume_tick + 1, "折返后 tick 不连续", failures)
	# 回到 L0 后继续 60 步，实例、驾驶员、原生控制器仍不变且不重复事件。
	for tick in range(resume_tick + 2, resume_tick + 62):
		host.advance_to(tick)
	_Assert.keep(blue.get_instance_id() == blue_ship_id and blue_pilot._native_controller.get_instance_id() == blue_controller_id, "折返后实例或控制器被替换", failures)
	_Assert.keep(NpcPilot.native_created == created_before, "折返后新建了 NpcController", failures)
	var seq_after := host.last_event_seq()
	var check_seq := 0
	var monotonic := true
	for event in host.get_damage_events():
		if int(event["seq"]) <= check_seq:
			monotonic = false
		check_seq = int(event["seq"])
	_Assert.keep(monotonic and check_seq == seq_after, "折返后事件序号不单调或重复", failures)
	_Assert.keep(not blue_state_return.is_empty(), "折返前状态记录为空", failures)
	print("battlefield_reentry_check: L1 reentry events=%d (before=%d, hidden=%d, after=%d) hp=%.0f/%.0f shield=%.1f/%.1f" % [
		seq_after, seq_before_leave, events_hidden.size(), seq_after - prev_seq, float(blue.hp), float(red.hp), blue.shield, red.shield])
	host.queue_free()
	SimRng.unlock()


func _check_layer_transitions() -> void:
	var host := _new_host(&"layer_well", "HostLayer")
	host.enter_observer(&"p1")
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Idle", null, _Support.make_loadout(500, 0.0), false), {"entity_id": &"idle"})
	await physics_frame
	await physics_frame
	# L0 运行 10 步后离场 → L1。
	for tick in 10:
		host.advance_to(tick)
	host.leave_observer(&"p1")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1 and host.l1_remaining_steps() == 1800, "离场未进入 L1/1800", failures)
	# 1799 步时到达外部接触威胁：到期那一步应转 L2 而不是 L3。
	for tick in range(10, 10 + 1799):
		host.advance_to(tick)
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1, "L1 提前 1 步过期", failures)
	_Assert.keep(host.l1_remaining_steps() == 1, "L1 剩余应为 1，实际 %d" % host.l1_remaining_steps(), failures)
	host.notify_threat()
	host.advance_to(host.world_tick + 1)
	_Assert.keep(host.layer == BattlefieldHost.Layer.L2, "有威胁时 L1 到期应转 L2，实际 %s" % host.layer_name(), failures)
	var l2_start_tick := host.world_tick
	# L2 内无实际开火，威胁窗口 600 步加连续安全 600 步后转 L3 休眠。
	var guard := 0
	while host.layer == BattlefieldHost.Layer.L2 and guard < 2000:
		host.advance_to(host.world_tick + 1)
		guard += 1
	_Assert.keep(host.layer == BattlefieldHost.Layer.L3, "L2 连续安全 600 步后未转 L3（%d 步）" % guard, failures)
	_Assert.keep(guard >= 600 and guard <= 1300, "L2→L3 用时 %d 步不符合 600 安全步模型" % guard, failures)
	_Assert.keep(host.safe_steps == 600, "进入 L3 时 safe_steps=%d，期望 600" % host.safe_steps, failures)
	_Assert.keep(host.world_tick > l2_start_tick, "L2 期间物理未推进", failures)
	# L3 休眠：不再推进物理，重复/后续 clock tick 直接拒绝。
	var frozen_tick := host.world_tick
	_Assert.keep(not host.advance_to(frozen_tick + 1), "L3 休眠仍推进物理", failures)
	_Assert.keep(host.world_tick == frozen_tick, "L3 拒绝推进却改了 tick", failures)
	# 威胁唤醒：下一次世界 tick 恢复 L2，tick 跳到当前世界步。
	host.notify_threat()
	_Assert.keep(host.layer == BattlefieldHost.Layer.L2, "L3 威胁未唤醒到 L2", failures)
	_Assert.keep(host.advance_to(frozen_tick + 5), "L3 唤醒后首步失败：%s" % host.last_error, failures)
	_Assert.keep(host.world_tick == frozen_tick + 5 and host.layer == BattlefieldHost.Layer.L2, "L3 唤醒后 tick/层 %d/%s" % [host.world_tick, host.layer_name()], failures)
	# 观察者抵达直接接管 L2 → L0，保持原实例。
	var idle := host.ships()[0]
	var idle_id := idle.get_instance_id()
	host.enter_observer(&"p2")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L0 and host.observed, "L2 玩家抵达未转 L0", failures)
	_Assert.keep(host.advance_to(host.world_tick + 1), "L0 接管后推进失败", failures)
	_Assert.keep(host.ships()[0].get_instance_id() == idle_id, "L2→L0 重建了舰船", failures)
	# 再次离场重新计 1800 步；中途折返取消回收，再离场重新从 1800 开始。
	for tick in 5:
		host.advance_to(host.world_tick + 1)
	host.leave_observer(&"p2")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1 and host.l1_remaining_steps() == 1800, "第二次离场未重新计 1800", failures)
	for tick in 300:
		host.advance_to(host.world_tick + 1)
	_Assert.keep(host.l1_remaining_steps() == 1500, "第二次离场 300 步后剩余 %d" % host.l1_remaining_steps(), failures)
	host.enter_observer(&"p2")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L0 and host.l1_remaining_steps() == 0, "中途折返未取消回收", failures)
	host.leave_observer(&"p2")
	_Assert.keep(host.layer == BattlefieldHost.Layer.L1 and host.l1_remaining_steps() == 1800, "折返后再次离场未从 1800 重新计时", failures)
	host.queue_free()


func _check_checkpoint_restore() -> void:
	# 同时覆盖共享接口：RpgBattleService.new()/setup/advance/snapshot/restore。
	var service: RpgBattleService = _Service.new()
	_Assert.keep(service.setup(null), "RpgBattleService.setup 失败", failures)
	var container := Node.new()
	container.name = "CheckpointContainer"
	root.add_child(container)
	service.set_container(container)
	var host := service.create_host(&"checkpoint_well", true, container)
	_Assert.keep(host != null and service.has_host(&"checkpoint_well") and service.get_host(&"checkpoint_well") == host, "服务未登记宿主", failures)
	var cmd := _Support.make_command(Vector2.RIGHT)
	cmd.thrusting = true
	cmd.fire_slots[0] = true
	var shooter := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "CheckShooter", _Support.make_pilot(cmd),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"shooter"})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(260, 0), "CheckTarget", null,
		_Support.make_loadout(500, 80.0, 0.1, 0.2, 0.0), false), {"entity_id": &"target"})
	await physics_frame
	await physics_frame
	for tick in 100:
		service.advance(null, tick)
	var checkpoint := service.snapshot()
	var host_row: Dictionary = (checkpoint.get("hosts", {}) as Dictionary).get("checkpoint_well", {})
	_Assert.keep(int(checkpoint.get("version", 0)) == 1 and host_row.get("ships", []).size() == 2, "服务检查点缺少舰船状态", failures)
	var baseline := {}
	for ship in host.ships():
		baseline[ship.name] = _ship_state(ship)
	for tick in range(100, 130):
		service.advance(null, tick)
	var expected := {}
	for ship in host.ships():
		expected[ship.name] = _ship_state(ship)
	var expected_seq := host.last_event_seq()
	_Assert.keep(service.restore(null, checkpoint), "服务 restore 失败：%s" % service.last_error, failures)
	_Assert.keep(host.world_tick == 99 and host.last_event_seq() == int(host_row["event_seq"]), "恢复后 tick/序号 %d/%d" % [host.world_tick, host.last_event_seq()], failures)
	for ship in host.ships():
		var restored := _ship_state(ship)
		_Assert.keep(_states_equal(restored, baseline[ship.name], 0.001), "恢复后 %s 状态未回到检查点" % ship.name, failures)
	for tick in range(100, 130):
		service.advance(null, tick)
	var mismatch := ""
	for ship in host.ships():
		if not _states_equal(_ship_state(ship), expected[ship.name], 0.01):
			mismatch = ship.name
	_Assert.keep(mismatch.is_empty(), "检查点恢复后 30 步与连续运行不一致：%s" % mismatch, failures)
	_Assert.keep(host.last_event_seq() == expected_seq, "恢复后 30 步事件序号 %d != %d" % [host.last_event_seq(), expected_seq], failures)
	# 迟到 tick 不得重复推进。
	_Assert.keep(service.advance(null, 129) == 0 and host.world_tick == 129, "服务对迟到 tick 重复推进", failures)
	_Assert.keep(service.advance(null, 130) == 1 and host.world_tick == 130, "服务未按新 tick 推进", failures)
	_Assert.keep(service.restore(null, {}) == false, "服务接受了空检查点", failures)
	print("battlefield_reentry_check: checkpoint restore 30 steps exact=%s shooter_ammo=%d target_hp=%d" % [
		str(mismatch.is_empty()), shooter.weapon_slots[0].weapon.ammo, target.hp])
	service.clear()
	container.queue_free()
	await physics_frame


func _check_same_coords_ai_isolation() -> void:
	SimRng.lock_to(9901)
	var host_a := _new_host(&"ai_a", "HostAiA")
	var host_b := _new_host(&"ai_b", "HostAiB")
	var ships := []
	for host: BattlefieldHost in [host_a, host_b]:
		var profile := _aggressive_profile()
		var blue: Ship = host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Blue", null, _Support.make_loadout(2000, 100.0), true),
			{"entity_id": &"blue", "profile": profile})
		var red: Ship = host.spawn_ship(_Support.make_ship(1, Vector2(420, 0), "Red", null, _Support.make_loadout(2000, 100.0), true),
			{"entity_id": &"red", "profile": profile})
		ships.append([blue, red])
	await physics_frame
	await physics_frame
	var blue_pilot_a := ships[0][0].get_node("Pilot") as NpcPilot
	var blue_pilot_b := ships[1][0].get_node("Pilot") as NpcPilot
	_Assert.keep(blue_pilot_a._stream_name() != blue_pilot_b._stream_name(), "同名舰跨井共享 NPC 随机流名 %s" % blue_pilot_a._stream_name(), failures)
	for tick in 600:
		host_a.advance_to(tick)
		host_b.advance_to(tick)
	var ids_a := {ships[0][0].get_instance_id(): true, ships[0][1].get_instance_id(): true}
	var ids_b := {ships[1][0].get_instance_id(): true, ships[1][1].get_instance_id(): true}
	var events_a := host_a.get_damage_events()
	var events_b := host_b.get_damage_events()
	_Assert.keep(events_a.size() > 0 and events_b.size() > 0, "两口井同坐标 NPC 混战未各自产生命中 %d/%d" % [events_a.size(), events_b.size()], failures)
	for event in events_a:
		var own := ids_a.has(int(event["target_id"])) and ids_a.has(int(event["attacker_id"]))
		var well_ok := StringName(event["well_id"]) == &"ai_a"
		if not own or not well_ok:
			failures.append("A 井 NPC 事件跨界：target=%s attacker=%s well=%s" % [event["target_id"], event["attacker_id"], event["well_id"]])
			break
	for event in events_b:
		var own := ids_b.has(int(event["target_id"])) and ids_b.has(int(event["attacker_id"]))
		var well_ok := StringName(event["well_id"]) == &"ai_b"
		if not own or not well_ok:
			failures.append("B 井 NPC 事件跨界：target=%s attacker=%s well=%s" % [event["target_id"], event["attacker_id"], event["well_id"]])
			break
	print("battlefield_reentry_check: NPC same-coords isolation events A=%d B=%d hp A=%.0f/%.0f B=%.0f/%.0f" % [
		events_a.size(), events_b.size(), float(ships[0][0].hp), float(ships[0][1].hp), float(ships[1][0].hp), float(ships[1][1].hp)])
	host_a.queue_free()
	host_b.queue_free()
	SimRng.unlock()
