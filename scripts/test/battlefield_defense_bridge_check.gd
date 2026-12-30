extends "res://scripts/test/automated_check_tree.gd"

## 战场⇄防务桥接：真实扣盾/扣血上报袭商案件、保护贸易生效观察方、停战后在途动能弹/激光/导弹零伤害。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_defense_bridge_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Bridge := preload("res://scripts/ground/rpg_battle_defense_bridge.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const _DefenseSupport := preload("res://scripts/test/defense_test_support.gd")

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _new_host(well_id: StringName, node_name: String) -> BattlefieldHost:
	var host: BattlefieldHost = _Host.new(well_id)
	host.name = node_name
	root.add_child(host)
	return host


func _run() -> void:
	await _check_merchant_attack_and_protection(true)
	await _check_merchant_attack_and_protection(false)
	await _check_ceasefire_in_flight_projectile()
	await _check_ceasefire_in_flight_laser()
	await _check_ceasefire_in_flight_missile()
	await _check_target_gate()
	await _check_npc_first_target_and_lock_gate()
	if failures.is_empty():
		print("battlefield_defense_bridge_check: OK")
		finish_check(0)
	else:
		print("battlefield_defense_bridge_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _make_merchant_world(protected: bool) -> Dictionary:
	var world: Dictionary = _DefenseSupport.new_world(["qiming_hub"] if protected else [])
	var s: UniverseState = world["s"]
	var d: RpgDefense = world["d"]
	s.economy.fleet.add(s, &"merchant_a", "商船甲", &"qiming_commerce", &"qiming_hub", 10)
	return world


func _check_merchant_attack_and_protection(protected: bool) -> void:
	var world := _make_merchant_world(protected)
	var s: UniverseState = world["s"]
	var d: RpgDefense = world["d"]
	var host := _new_host(&"qiming_hub", "HostMerchant%s" % ("On" if protected else "Off"))
	var cmd := _Support.make_command(Vector2.RIGHT)
	cmd.fire_slots[0] = true
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "PlayerShip", _Support.make_pilot(cmd), _Support.make_loadout(500, 0.0), true),
		{"entity_id": &"player"})
	var merchant := host.spawn_ship(_Support.make_ship(2, Vector2(160, 0), "MerchantShip", null, _Support.make_loadout(500, 20.0), false),
		{"entity_id": &"merchant_a"})
	var bridge := _Bridge.attach(s, host, {"player_key": &"player"})
	var company_before := s.reputation.rating(&"qiming_commerce", &"player")
	var gov_before := s.reputation.rating(&"qiming_civil", &"player")
	await physics_frame
	await physics_frame
	for tick in 40:
		host.advance_to(tick)
		if host.last_event_seq() >= 1:
			cmd.fire_slots[0] = false
	_Assert.keep(merchant.hp < 500 or merchant.shield < 20.0, "保护贸易=%s 时玩家未实际命中商船" % str(protected), failures)
	var cases := d.attack_cases_for(&"player", "active")
	_Assert.keep(cases.size() == 1, "保护贸易=%s 袭商案件数 %d，期望 1" % [str(protected), cases.size()], failures)
	_Assert.keep(int(bridge.adapter.total_events) >= 1, "防务适配器未消费真实命中事件：%d" % int(bridge.adapter.total_events), failures)
	var company_after := s.reputation.rating(&"qiming_commerce", &"player")
	var gov_after := s.reputation.rating(&"qiming_civil", &"player")
	print("battlefield_defense_bridge_check: protect=%s company_rating %s->%s gov_rating %s->%s cases=%d" % [
		str(protected), str(company_before), str(company_after), str(gov_before), str(gov_after), cases.size()])
	_Assert.keep(company_after < company_before, "船属组织未扣关系 %s -> %s" % [str(company_before), str(company_after)], failures)
	if protected:
		_Assert.keep(gov_after < gov_before, "保护贸易开启时政府未独立扣关系 %s -> %s" % [str(gov_before), str(gov_after)], failures)
		if not cases.is_empty():
			var record: Dictionary = cases[0]
			_Assert.keep(bool(record.get("snapshot", {}).get("policy_on", false)), "案件首刻快照未记录保护贸易开启", failures)
	else:
		_Assert.keep(gov_after == gov_before, "保护贸易关闭时政府不应因该政策扣分 %s -> %s" % [str(gov_before), str(gov_after)], failures)
		if not cases.is_empty():
			var record2: Dictionary = cases[0]
			_Assert.keep(not bool(record2.get("snapshot", {}).get("policy_on", true)), "案件首刻快照误记保护贸易开启", failures)
	bridge.detach()
	host.queue_free()
	await physics_frame


func _truce_pair(host_name: String, shooter_key: StringName, target_key: StringName, target_pos: Vector2) -> Array:
	var world: Dictionary = _DefenseSupport.new_world([])
	var s: UniverseState = world["s"]
	var d: RpgDefense = world["d"]
	# 先有合法战争许可，确保停战前的攻击不受默认不攻击规则影响。
	d.declare_war(s, &"qiming_civil", &"iron_civil", &"qiming_hub", [], -1, 1, "fixture")
	var host := _new_host(&"qiming_hub", host_name)
	var cmd := _Support.make_command(Vector2.RIGHT)
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd), _Support.make_loadout(500, 0.0), true),
		{"entity_id": shooter_key})
	var target := host.spawn_ship(_Support.make_ship(1, target_pos, "Target", null, _Support.make_loadout(860, 0.0), false),
		{"entity_id": target_key})
	var bridge = _Bridge.attach(s, host, {"player_key": &"__nobody__", "station_actor_key": shooter_key})
	return [world, host, cmd, bridge, target]


func _check_ceasefire_in_flight_projectile() -> void:
	var ctx := _truce_pair("HostTruceProjectile", &"qiming_civil", &"iron_civil", Vector2(220, 0))
	var s: UniverseState = ctx[0]["s"]
	var d: RpgDefense = ctx[0]["d"]
	var host: BattlefieldHost = ctx[1]
	var cmd: ShipCommand = ctx[2]
	var bridge = ctx[3]
	var target: Ship = ctx[4]
	await physics_frame
	await physics_frame
	cmd.fire_slots[0] = true
	host.advance_to(0)
	cmd.fire_slots[0] = false
	# 让子弹在途中飞行 4 步，再签停战；命中时复核应被硬禁令拦截。
	for tick in range(1, 5):
		host.advance_to(tick)
	_Assert.keep(host.projectile_pool.kinetic_count() > 0, "停战前应已有在途动能弹", failures)
	var rule := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 7, "fixture")
	_Assert.keep(rule > 0, "写入停战规则失败", failures)
	for tick in range(5, 60):
		host.advance_to(tick)
	_Assert.keep(target.hp == 860 and is_zero_approx(target.shield), "停战后在途动能弹仍造成伤害 hp=%d shield=%.1f" % [target.hp, target.shield], failures)
	_Assert.keep(host.damage_event_count() == 0, "停战后在途动能弹仍写入伤害事件 %d" % host.damage_event_count(), failures)
	_Assert.keep(int(bridge.stats.blocked_damage) > 0, "受击闸门未记录停战拦截", failures)
	print("battlefield_defense_bridge_check: ceasefire projectile blocked=%d target=%d" % [int(bridge.stats.blocked_damage), target.hp])
	bridge.detach()
	host.queue_free()
	await physics_frame


func _check_ceasefire_in_flight_laser() -> void:
	var ctx := _truce_pair("HostTruceLaser", &"qiming_civil", &"iron_civil", Vector2(160, 0))
	var s: UniverseState = ctx[0]["s"]
	var d: RpgDefense = ctx[0]["d"]
	var host: BattlefieldHost = ctx[1]
	var cmd: ShipCommand = ctx[2]
	var bridge = ctx[3]
	var target: Ship = ctx[4]
	await physics_frame
	await physics_frame
	cmd.fire_slots[1] = true
	for tick in 10:
		host.advance_to(tick)
	cmd.fire_slots[1] = false
	var hp_at_truce := target.hp
	_Assert.keep(hp_at_truce < 860, "激光在停战前未命中，hp=%d" % hp_at_truce, failures)
	var seq_at_truce := host.last_event_seq()
	var rule := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 8, "fixture")
	_Assert.keep(rule > 0, "写入激光停战规则失败", failures)
	for tick in range(10, 60):
		host.advance_to(tick)
	_Assert.keep(target.hp == hp_at_truce, "停战生效后持续激光仍扣血 %d -> %d" % [hp_at_truce, target.hp], failures)
	_Assert.keep(host.last_event_seq() == seq_at_truce, "停战生效后持续激光仍产生事件", failures)
	_Assert.keep(int(bridge.stats.blocked_damage) > 0, "激光停战未触发受击闸门", failures)
	print("battlefield_defense_bridge_check: ceasefire laser hp=%d blocked=%d" % [target.hp, int(bridge.stats.blocked_damage)])
	bridge.detach()
	host.queue_free()
	await physics_frame


func _check_ceasefire_in_flight_missile() -> void:
	var world: Dictionary = _DefenseSupport.new_world([])
	var s: UniverseState = world["s"]
	var d: RpgDefense = world["d"]
	var host := _new_host(&"qiming_hub", "HostTruceMissile")
	var cmd := _Support.make_command(Vector2.RIGHT)
	var loadout := _Support.make_loadout(500, 0.0)
	var default_def: WeaponLoadout = load("res://resource/ship/default_ship_loadout.tres").weapons[0]
	loadout.weapons[0] = _Support.make_missile_def(default_def)
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd), loadout, true),
		{"entity_id": &"qiming_civil"})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(700, 0), "Target", null, _Support.make_loadout(860, 0.0, 0.0, 0.0, 0.25), false),
		{"entity_id": &"iron_civil"})
	var bridge := _Bridge.attach(s, host, {"player_key": &"__nobody__"})
	await physics_frame
	await physics_frame
	for tick in 9:
		cmd.fire_held[0] = tick <= 1 or (tick >= 3 and tick <= 7)
		cmd.fire_slots[0] = tick == 8
		host.advance_to(tick)
	cmd.fire_slots[0] = false
	cmd.fire_held[0] = false
	_Assert.keep(int(host.missile_batch.live_count_total()) == 6, "导弹未进入在途状态", failures)
	var rule := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 9, "fixture")
	_Assert.keep(rule > 0, "写入导弹停战规则失败", failures)
	for tick in range(9, 240):
		host.advance_to(tick)
	_Assert.keep(int(host.missile_batch.live_count_total()) == 0, "停战后在途导弹未正常引爆", failures)
	_Assert.keep(target.hp == 860 and host.damage_event_count() == 0, "停战后在途导弹仍造成伤害 hp=%d events=%d" % [target.hp, host.damage_event_count()], failures)
	_Assert.keep(int(bridge.stats.blocked_damage) >= 1, "导弹停战未触发受击闸门", failures)
	print("battlefield_defense_bridge_check: ceasefire missile blocked=%d target=%d" % [int(bridge.stats.blocked_damage), target.hp])
	bridge.detach()
	host.queue_free()
	await physics_frame


func _check_target_gate() -> void:
	var ctx := _truce_pair("HostTargetGate", &"qiming_civil", &"iron_civil", Vector2(300, 0))
	var s: UniverseState = ctx[0]["s"]
	var d: RpgDefense = ctx[0]["d"]
	var host: BattlefieldHost = ctx[1]
	var bridge = ctx[3]
	await physics_frame
	await physics_frame
	var shooter := host.ships()[0]
	var target := host.ships()[1]
	var rule := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 10, "fixture")
	_Assert.keep(rule > 0, "选敌测试停战规则写入失败", failures)
	_Assert.keep(host.roster.nearest_hostile_combatant(Vector2.ZERO, 0, shooter) == null, "停战目标未被选敌闸门过滤", failures)
	_Assert.keep(host.roster.nearest_hostile_ship(Vector2.ZERO, 0, 2000.0) == null, "nearest_hostile_ship 未过滤停战目标", failures)
	d.remove_relation(s, rule)
	_Assert.keep(host.roster.nearest_hostile_combatant(Vector2.ZERO, 0, shooter) == target, "移除停战后目标未恢复", failures)
	_Assert.keep(host.roster.nearest_hostile_ship(Vector2.ZERO, 0, 2000.0) == target, "移除停战后 nearest_hostile_ship 未恢复", failures)
	_Assert.keep(int(bridge.stats.blocked_targets) >= 2, "选敌闸门未记录拦截次数 %d" % int(bridge.stats.blocked_targets), failures)
	print("battlefield_defense_bridge_check: target gate blocked=%d" % int(bridge.stats.blocked_targets))
	bridge.detach()
	host.queue_free()
	await physics_frame


func _check_npc_first_target_and_lock_gate() -> void:
	var world: Dictionary = _DefenseSupport.new_world([])
	var s: UniverseState = world["s"]
	var d: RpgDefense = world["d"]
	d.declare_war(s, &"qiming_civil", &"iron_civil", &"qiming_hub", [], -1, 1, "fixture")
	var host := _new_host(&"qiming_hub", "HostNpcGate")
	var profile: NpcProfile = (load("res://resource/ship/npc/aggressive.tres") as NpcProfile).duplicate(true)
	profile.personality = NpcProfile.Personality.AGGRESSIVE
	profile.duty = NpcProfile.Duty.FREE
	profile.flee_hp_ratio = 0.0
	profile.engage_radius = 900.0
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "NpcShooter", null, _Support.make_loadout(500, 0.0), true),
		{"entity_id": &"qiming_civil", "profile": profile})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(300, 0), "NpcTarget", null, _Support.make_loadout(860, 0.0), false),
		{"entity_id": &"iron_civil"})
	var bridge = _Bridge.attach(s, host, {"player_key": &"__nobody__", "station_actor_key": &"qiming_civil"})
	await physics_frame
	await physics_frame
	var shooter := host.ships()[0]
	var pilot := shooter.get_node("Pilot") as NpcPilot
	_Assert.keep(pilot != null and pilot.active_decision_backend() == "native", "NPC 驾驶员不是原生后端", failures)
	if pilot == null:
		return
	var rule := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 11, "fixture")
	_Assert.keep(rule > 0, "NPC 首次选敌停战规则写入失败", failures)
	# 首次选敌：停战生效时原生感知扫描应找不到合法目标，也不开火。
	for tick in 120:
		host.advance_to(tick)
	var initial_info: Dictionary = pilot.native_inspect()
	_Assert.keep(int(initial_info.get("primary_target_id", 0)) == 0 and int(initial_info.get("target_id", 0)) == 0,
		"NPC 首次选敌未被闸门过滤：%s" % str(initial_info.get("primary_target_id", -1)), failures)
	_Assert.keep(host.get_damage_events().is_empty() and target.hp == 860, "NPC 对停战目标开火或造成伤害", failures)
	# 解除停战后 NPC 正常索敌并交火。
	d.remove_relation(s, rule)
	var acquired_tick := -1
	for tick in range(120, 420):
		host.advance_to(tick)
		var info: Dictionary = pilot.native_inspect()
		if acquired_tick < 0 and int(info.get("primary_target_id", 0)) == target.get_instance_id():
			acquired_tick = tick
		if host.last_event_seq() >= 1 and acquired_tick >= 0:
			break
	_Assert.keep(acquired_tick >= 0, "解除停战后 NPC 未重新选中目标", failures)
	_Assert.keep(host.last_event_seq() >= 1 and target.hp < 860, "解除停战后 NPC 未命中目标 hp=%d events=%d" % [target.hp, host.last_event_seq()], failures)
	# 已锁定目标：交火中再签停战，锁定期内本步射击应被清空/光束停止，且无新增伤害事件。
	var seq_locked := host.last_event_seq()
	var hp_locked := target.hp
	var rule2 := d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", -1, 12, "fixture")
	_Assert.keep(rule2 > 0, "锁定目标停战规则写入失败", failures)
	var denied_seen := 0
	var fire_suppressed := true
	for tick in range(host.world_tick + 1, host.world_tick + 121):
		host.advance_to(tick)
		if pilot.target_gate_denied:
			denied_seen += 1
			for flag in pilot.command.fire_slots:
				if flag:
					fire_suppressed = false
	_Assert.keep(denied_seen > 0, "已锁定目标停战后闸门未触发", failures)
	_Assert.keep(fire_suppressed, "已锁定目标停战期间仍提交开火指令", failures)
	_Assert.keep(host.last_event_seq() == seq_locked and target.hp == hp_locked, "已锁定目标停战后仍产生伤害：hp %d->%d seq %d->%d" % [hp_locked, target.hp, seq_locked, host.last_event_seq()], failures)
	# 再次解除停战：NPC 继续交火，事件恢复且不重复。
	d.remove_relation(s, rule2)
	var seq_before_resume := host.last_event_seq()
	for tick in range(host.world_tick + 1, host.world_tick + 240):
		host.advance_to(tick)
		if host.last_event_seq() > seq_before_resume:
			break
	_Assert.keep(host.last_event_seq() > seq_before_resume, "解除停战后已锁定 NPC 未恢复交火", failures)
	var last_seq := 0
	var monotonic := true
	for event in host.get_damage_events():
		if int(event["seq"]) <= last_seq:
			monotonic = false
		last_seq = int(event["seq"])
	_Assert.keep(monotonic and last_seq == host.last_event_seq(), "NPC 停火/恢复期间事件序号重复或乱序", failures)
	print("battlefield_defense_bridge_check: NPC gate acquired_tick=%d denied_ticks=%d events=%d blocked_damage=%d blocked_targets=%d" % [
		acquired_tick, denied_seen, host.last_event_seq(), int(bridge.stats.blocked_damage), int(bridge.stats.blocked_targets)])
	bridge.detach()
	host.queue_free()
	await physics_frame
