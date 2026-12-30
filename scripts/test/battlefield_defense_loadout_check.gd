extends "res://scripts/test/automated_check_tree.gd"

## 防务/海盗/政府守军真实装配 + 原生/宿主对接 + 折返弹药冷却 + 真实袭商触发政府防务响应验收。
## 隔离 HOME 运行：
##   HOME=<临时目录> VOYAGER_TEST_USER_DIR_ISOLATED=1 AUTOMATED_TEST_MUTE_AUDIO=1 \
##   CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_defense_loadout_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _ShipLoadouts := preload("res://scripts/rpg/defense/ship_loadouts.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const _IRON := CivilianSupply.ORE

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		push_error("请用隔离用户目录运行防务装配检查")
		finish_check(1)
		return
	SimRng.lock_to(4711)
	_check_bindings_and_persistence()
	await _check_native_host_docking_and_handoff()
	await _check_government_response_real_attack()
	SimRng.unlock()
	if failures.is_empty():
		print("battlefield_defense_loadout_check: OK")
		finish_check(0)
	else:
		print("battlefield_defense_loadout_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _Assert_keep(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error("battlefield_defense_loadout_check: " + message)


func _isolate_fleet(s: UniverseState, keep_convoy: StringName = &"") -> void:
	var sim: Variant = s.world.native_simulation()
	var token: int = s.world.writer_token()
	var fleet: Variant = s.economy.fleet
	if fleet == null:
		return
	var ships: Dictionary = fleet.get("ships")
	for raw_id: Variant in ships.keys():
		if not keep_convoy.is_empty() and StringName(String(raw_id)) == keep_convoy:
			continue
		var sid: int = s.world.ship_native_id("convoy:%s" % String(raw_id))
		if sid > 0 and sim != null:
			sim.destroy_ship(token, sid)
		ships.erase(raw_id)


func _cross_well_pair(s: UniverseState, from_well: StringName, company: StringName) -> Array:
	var def: GravityWellDef = s.get_well(from_well)
	if def == null:
		return []
	for raw: Variant in def.connected_wells:
		var dest := StringName(String(raw))
		var d: GravityWellDef = s.get_well(dest)
		if d == null:
			continue
		for station: WellStationDef in d.stations:
			if station.dockable and s.market_for(station.station_id) != null and s.civil_ops.permits_berth(s, company, station.station_id):
				return [dest, station.station_id]
	return []


func _setup_managed_convoy(s: UniverseState, convoy_id: StringName, from_well: StringName) -> Dictionary:
	var c: ConvoyState = s.economy.fleet.ships.get(convoy_id) as ConvoyState
	if c == null:
		return {}
	var pair := _cross_well_pair(s, from_well, StringName(c.company))
	if pair.size() != 2:
		return {}
	var dest_well: StringName = pair[0]
	var dest_station: StringName = pair[1]
	_isolate_fleet(s, convoy_id)
	var source_station: StringName = c.station
	if source_station.is_empty() or s.station_well(source_station) != from_well:
		var def: GravityWellDef = s.get_well(from_well)
		source_station = def.primary_station_id if def != null else &""
	c.well = from_well
	c.station = source_station
	c.phase = ConvoyState.Phase.DOCKED
	c.ready_cycle = 0
	c.targeted = false
	c.attacked = false
	c.hp = ConvoyState.HP
	c.quantity = 0
	c.location = Vector2.INF
	c.velocity = Vector2.ZERO
	c.physical = false
	s.ledger.external(c.company, 2000, "测试周转金")
	s.governance.tax_enabled = true
	var mine: StationMarketState = s.market_for(source_station)
	var forge: StationMarketState = s.market_for(dest_station)
	if mine == null or forge == null:
		return {}
	mine.configure_entry(_IRON, 36, 60, 8, 0.6)
	forge.configure_entry(_IRON, 36, 0, 32, 2.1)
	c.planned_destination = dest_well
	c.planned_station = dest_station
	s.economy.fleet.dispatch(s, c)
	return {"convoy": c, "dest_well": dest_well, "dest_station": dest_station, "source_station": source_station}


func _ship_pos(s: UniverseState, key: String) -> Vector2:
	var info: Dictionary = s.world.ship_info_for(key)
	return Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))


func _find_host_ship(host: BattlefieldHost, key: StringName) -> Ship:
	if host == null:
		return null
	for item in host.ships():
		if is_instance_valid(item):
			var ship := item as Ship
			if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == key:
				return ship
	return null


func _ammo_of(ship: Ship) -> Array:
	var out: Array = []
	for slot in ship.weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			out.append(int(slot.weapon.ammo))
		else:
			out.append(-1)
	return out


func _cooldown_of(ship: Ship) -> Array:
	var out: Array = []
	for slot in ship.weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			out.append(float(slot.weapon.cooldown_left))
		else:
			out.append(0.0)
	return out


func _arrays_equal(a: Array, b: Array, tolerance: float = 0.0001) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if a[i] is float or b[i] is float:
			if absf(float(a[i]) - float(b[i])) > tolerance:
				return false
		elif int(a[i]) != int(b[i]):
			return false
	return true


func _check_bindings_and_persistence() -> void:
	var s := UniverseState.create_new()
	if s == null or s.defense == null:
		_Assert_keep(false, "无法创建装配持久化测试世界")
		return
	var d: RpgDefense = s.defense
	_Assert_keep(StringName(d.ship(&"qiming_guard_a").get("loadout_id", &"")) == _ShipLoadouts.PATROL,
		"政府军事组织默认舰应绑定巡逻舰装配：%s" % str(d.ship(&"qiming_guard_a").get("loadout_id", &"")))
	_Assert_keep(StringName(d.ship(&"freeport_guard_a").get("loadout_id", &"")) == _ShipLoadouts.PATROL,
		"企业军事组织默认舰应绑定巡逻舰装配")
	_Assert_keep(StringName(d.ship(&"chain_a").get("loadout_id", &"")) == _ShipLoadouts.FIGHTER,
		"犯罪组织舰应绑定战机装配：%s" % str(d.ship(&"chain_a").get("loadout_id", &"")))
	var crew: Dictionary = d.register_pirate(s, &"recruit", &"glass_shoal")
	_Assert_keep(bool(crew.get("ok", false)), "海盗团建档失败")
	if bool(crew.get("ok", false)):
		var pid := StringName((crew.get("ships", []) as Array)[0])
		_Assert_keep(StringName(d.ship(pid).get("loadout_id", &"")) == _ShipLoadouts.FIGHTER,
			"海盗艇应绑定战机装配：%s" % str(d.ship(pid).get("loadout_id", &"")))
	var patrol_desc: Dictionary = _ShipLoadouts.describe(_ShipLoadouts.PATROL)
	var fighter_desc: Dictionary = _ShipLoadouts.describe(_ShipLoadouts.FIGHTER)
	_Assert_keep(float(patrol_desc.weapon_reach) == 1400.0, "巡逻舰配置武器可达应 1400：%s" % str(patrol_desc.weapon_reach))
	_Assert_keep(float(fighter_desc.weapon_reach) == 900.0, "战机配置武器可达应 900：%s" % str(fighter_desc.weapon_reach))
	var p_kinds: Array = []
	for w: Variant in patrol_desc.weapons:
		if w is Dictionary and bool((w as Dictionary).get("present", false)):
			p_kinds.append(String((w as Dictionary).get("kind_name", "")))
	var f_kinds: Array = []
	for w: Variant in fighter_desc.weapons:
		if w is Dictionary and bool((w as Dictionary).get("present", false)):
			f_kinds.append(String((w as Dictionary).get("kind_name", "")))
	_Assert_keep(p_kinds.has("laser") and not p_kinds.has("missile"), "巡逻舰配置应含激光不含导弹：%s" % str(p_kinds))
	_Assert_keep(f_kinds.has("missile") and not f_kinds.has("laser"), "战机配置应含导弹不含激光：%s" % str(f_kinds))
	# 两份构建互相独立（修改一份不污染模板/另一份）。
	var built_a: ShipLoadout = _ShipLoadouts.build(_ShipLoadouts.PATROL)
	var built_b: ShipLoadout = _ShipLoadouts.build(_ShipLoadouts.PATROL)
	built_a.weapons[0].max_ammo = 1
	_Assert_keep(int(built_b.weapons[0].max_ammo) == 60 and int(_ShipLoadouts.build(_ShipLoadouts.PATROL).weapons[0].max_ammo) == 60,
		"装配构建共享了可变模板")
	# 持久绑定：snapshot/restore 保留 loadout_id；旧档缺字段按组织类型/舰种回填。
	var snap: Dictionary = d.snapshot()
	var restored := RpgDefense.new()
	_Assert_keep(restored.restore(s, snap), "RpgDefense 快照恢复失败")
	_Assert_keep(StringName(restored.ship(&"qiming_guard_a").get("loadout_id", &"")) == _ShipLoadouts.PATROL
		and StringName(restored.ship(&"chain_a").get("loadout_id", &"")) == _ShipLoadouts.FIGHTER,
		"快照恢复丢失 loadout_id 持久绑定")
	var legacy: Dictionary = snap.duplicate(true)
	(legacy.ships as Dictionary)[&"qiming_guard_b"].erase("loadout_id")
	(legacy.ships as Dictionary)[&"chain_b"].erase("loadout_id")
	var migrated := RpgDefense.new()
	_Assert_keep(migrated.restore(s, legacy), "旧档（缺 loadout_id）恢复失败")
	_Assert_keep(StringName(migrated.ship(&"qiming_guard_b").get("loadout_id", &"")) == _ShipLoadouts.PATROL
		and StringName(migrated.ship(&"chain_b").get("loadout_id", &"")) == _ShipLoadouts.FIGHTER,
		"旧档缺 loadout_id 未按组织类型/舰种回填")
	print("battlefield_defense_loadout_check: bindings patrol=%s fighter=%s" % [str(p_kinds), str(f_kinds)])


func _check_native_host_docking_and_handoff() -> void:
	var s := UniverseState.create_new()
	if s == null or s.world == null:
		_Assert_keep(false, "无法创建装配交接测试世界")
		return
	s.world.enable_convoy_authority(true)
	_isolate_fleet(s)
	var d: RpgDefense = s.defense
	d.pirates.next_review_tick = 1000000
	var well := &"glass_shoal"
	d.register_ship(s, &"loadout_patrol", {"org": &"shattered_freeport", "name": "装配验收巡防舰", "class": &"patrol",
		"loadout_id": _ShipLoadouts.PATROL, "armed": true, "hp": 50000, "max_hp": 50000,
		"well": well, "station": &"", "state": &"space"})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var token: int = s.world.writer_token()
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var patrol_nid: int = s.world.ship_native_id("defense:loadout_patrol")
	_Assert_keep(patrol_nid > 0, "巡防舰未登记进原生世界")
	if patrol_nid <= 0:
		return
	var patrol_info0: Dictionary = s.world.ship_info_for("defense:loadout_patrol")
	var patrol_prof0: Dictionary = patrol_info0.get("profile", {}) if patrol_info0.get("profile", null) is Dictionary else {}
	_Assert_keep(absf(float(patrol_prof0.get("weapon_reach", 0.0)) - 1400.0) < 0.01,
		"原生 profile 未使用巡逻舰装配武器可达：%s" % str(patrol_prof0.get("weapon_reach", 0.0)))
	_Assert_keep(sim.set_trajectory_to(token, patrol_nid, 2500.0, 1200.0, 600.0) == 0, "设置巡防舰 L3 航迹失败")
	for i in 380:
		s.advance_time(1.0 / 60.0)
	d.register_org_meta(s, &"test_pirate", {"kind": &"pirate", "title": "装配验收海盗", "home_well": well,
		"home_station": &"", "status": &"active", "version": 1})
	d.set_plunder(s, &"test_pirate", true, [&"merchant"])
	d.register_ship(s, &"loadout_fighter", {"org": &"test_pirate", "name": "装配验收海盗艇", "class": &"fighter",
		"loadout_id": _ShipLoadouts.FIGHTER, "armed": true, "hp": 50000, "max_hp": 50000,
		"well": well, "station": &"", "state": &"space"})
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var fighter_nid: int = s.world.ship_native_id("defense:loadout_fighter")
	var fighter_info0: Dictionary = s.world.ship_info_for("defense:loadout_fighter")
	var fighter_prof0: Dictionary = fighter_info0.get("profile", {}) if fighter_info0.get("profile", null) is Dictionary else {}
	_Assert_keep(fighter_nid > 0 and absf(float(fighter_prof0.get("weapon_reach", 0.0)) - 900.0) < 0.01,
		"原生 profile 未使用海盗战机装配武器可达：%s" % str(fighter_prof0.get("weapon_reach", 0.0)))
	var p_pos := _ship_pos(s, "defense:loadout_patrol")
	var f_pos := _ship_pos(s, "defense:loadout_fighter")
	_Assert_keep(f_pos.distance_to(p_pos) > 1400.0, "初始距离应在接触半径外：%.1f" % f_pos.distance_to(p_pos))
	# 真实 L3 航迹逼近，由原生接触预测唤醒 L2 并物化到后台宿主。
	_Assert_keep(sim.set_trajectory_to(token, fighter_nid, p_pos.x, p_pos.y, 300.0) == 0, "设置海盗逼近航迹失败")
	var wake_reason := -1
	for i in 900:
		s.advance_time(1.0 / 60.0)
		for ch: Variant in s.world.last_report().get("layer_changes", []):
			if ch is Dictionary and int((ch as Dictionary).get("well", 0)) == wid and int((ch as Dictionary).get("to", -1)) == 2:
				wake_reason = int((ch as Dictionary).get("reason", -1))
		if int(sim.well_info(wid).get("layer", -1)) == 2:
			break
	var host: BattlefieldHost = service.get_host(well)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 2 and host != null and wake_reason == 5,
		"真实接触未按预测唤醒 L2：layer=%d host=%s reason=%d" % [int(sim.well_info(wid).get("layer", -1)), str(host), wake_reason])
	if host == null:
		return
	var patrol_ship: Ship = _find_host_ship(host, &"loadout_patrol")
	var fighter_ship: Ship = _find_host_ship(host, &"loadout_fighter")
	_Assert_keep(patrol_ship != null and fighter_ship != null, "宿主未物化两种装配的真实舰船")
	if patrol_ship == null or fighter_ship == null:
		return
	_Assert_keep(StringName(patrol_ship.get_meta(&"loadout_id", &"")) == _ShipLoadouts.PATROL
		and StringName(fighter_ship.get_meta(&"loadout_id", &"")) == _ShipLoadouts.FIGHTER,
		"宿主舰船未保留持久 loadout_id")
	_Assert_keep(not patrol_ship.infinite_ammo and not fighter_ship.infinite_ammo, "防务/海盗舰仍启用无限弹药")
	_Assert_keep(patrol_ship.weapon_slots.size() == 4 and patrol_ship.weapon_slots[1].weapon is LaserWeapon,
		"巡逻舰宿主槽位 1 应为真实激光武器")
	_Assert_keep(fighter_ship.weapon_slots.size() == 4 and fighter_ship.weapon_slots[1].weapon is MissileWeapon,
		"海盗战机宿主槽位 1 应为真实导弹武器")
	var p_ammo_max := [int(patrol_ship.weapon_slots[0].weapon.max_ammo), int(patrol_ship.weapon_slots[1].weapon.max_ammo)]
	var f_ammo_max := [int(fighter_ship.weapon_slots[0].weapon.max_ammo), int(fighter_ship.weapon_slots[1].weapon.max_ammo)]
	_Assert_keep(p_ammo_max == [60, 100] and f_ammo_max == [60, 18],
		"两种装配弹药上限不符合目录：%s vs %s" % [str(p_ammo_max), str(f_ammo_max)])
	var p_iid := patrol_ship.get_instance_id()
	var f_iid := fighter_ship.get_instance_id()
	await physics_frame
	# 固定指令驾驶员做确定性实弹验收：两舰保持间距，同时用各自真实装配开火（不是直接造命中）。
	patrol_ship.position = Vector2(-150.0, 0.0)
	patrol_ship.velocity = Vector2.ZERO
	patrol_ship.rotation_node.rotation = 0.0
	fighter_ship.position = Vector2(150.0, 0.0)
	fighter_ship.velocity = Vector2.ZERO
	fighter_ship.rotation_node.rotation = PI
	var p_cmd := _Support.make_command(Vector2.RIGHT)
	var f_cmd := _Support.make_command(Vector2.LEFT)
	for k in 3:
		p_cmd.fire_slots[k] = true
		f_cmd.fire_slots[k] = true
	patrol_ship.set_command_source(_Support.make_pilot(p_cmd))
	fighter_ship.set_command_source(_Support.make_pilot(f_cmd))
	await physics_frame
	var both_fired := false
	var cooldown_seen := false
	var patrol_laser_fired := false
	var fighter_missile_fired := false
	for i in 1800:
		# 导弹走真实的按住锁定→松开释放输入模式；其余槽位持续开火。
		var missile_phase := i % 8
		f_cmd.fire_held[1] = missile_phase < 6
		f_cmd.fire_slots[1] = missile_phase == 6
		s.advance_time(1.0 / 60.0)
		if not is_instance_valid(patrol_ship) or not is_instance_valid(fighter_ship) or patrol_ship.is_dead or fighter_ship.is_dead:
			break
		var pa := _ammo_of(patrol_ship)
		var fa := _ammo_of(fighter_ship)
		var pc := _cooldown_of(patrol_ship)
		var fc := _cooldown_of(fighter_ship)
		if int(pa[1]) < 100:
			patrol_laser_fired = true
		if int(fa[1]) < 18:
			fighter_missile_fired = true
		var p_used := int(pa[0]) < 60 or int(pa[1]) < 100 or int(pa[2]) < 36
		var f_used := int(fa[0]) < 60 or int(fa[1]) < 18 or int(fa[2]) < 36
		if p_used and f_used:
			both_fired = true
			for v in pc:
				if float(v) > 0.0:
					cooldown_seen = true
			for v in fc:
				if float(v) > 0.0:
					cooldown_seen = true
			if patrol_laser_fired and fighter_missile_fired and cooldown_seen and int(pa[0]) <= 8 and int(fa[0]) <= 8 and int(fa[1]) <= 8 and int(pa[1]) <= 60:
				break
	_Assert_keep(both_fired, "两种配置未在真实交火中消耗实弹：patrol=%s fighter=%s" % [str(_ammo_of(patrol_ship)), str(_ammo_of(fighter_ship))])
	_Assert_keep(patrol_laser_fired, "巡逻舰激光槽未真实开火消耗弹药：%s" % str(_ammo_of(patrol_ship)))
	_Assert_keep(fighter_missile_fired, "海盗战机导弹槽未真实开火消耗弹药：%s" % str(_ammo_of(fighter_ship)))
	_Assert_keep(cooldown_seen, "真实开火未观察到武器冷却计时")
	_Assert_keep(not patrol_ship.infinite_ammo and not fighter_ship.infinite_ammo, "交火中仍为无限弹药")
	# 停战结束接敌：600 安全步后回 L3，宿主休眠；L3 期间弹药/冷却不再变化。
	var truce_id: int = d.set_truce(s, &"test_pirate", &"shattered_freeport", well, -1, -1, "fixture")
	_Assert_keep(truce_id > 0, "写入停战关系失败")
	var to_l3 := 0
	for i in 900:
		s.advance_time(1.0 / 60.0)
		to_l3 += 1
		if int(sim.well_info(wid).get("layer", -1)) == 3:
			break
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3 and host.layer == 3, "接敌结束未回到 L3：native=%d host=%d" % [int(sim.well_info(wid).get("layer", -1)), host.layer])
	_Assert_keep(to_l3 >= 598 and to_l3 <= 604, "L2→L3 安全步数应约 600，实际 %d" % to_l3)
	var p_ammo_l3 := _ammo_of(patrol_ship)
	var f_ammo_l3 := _ammo_of(fighter_ship)
	var p_cd_l3 := _cooldown_of(patrol_ship)
	var f_cd_l3 := _cooldown_of(fighter_ship)
	var p_nonfull := false
	for k in range(3):
		if int(p_ammo_l3[k]) < int(patrol_ship.weapon_slots[k].weapon.max_ammo):
			p_nonfull = true
	var f_nonfull := false
	for k in range(3):
		if int(f_ammo_l3[k]) < int(fighter_ship.weapon_slots[k].weapon.max_ammo):
			f_nonfull = true
	_Assert_keep(p_nonfull, "巡逻舰 L3 弹药应保持消耗后的非满状态：%s" % str(p_ammo_l3))
	_Assert_keep(f_nonfull, "海盗战机 L3 弹药应保持消耗后的非满状态：%s" % str(f_ammo_l3))
	var host_tick_l3 := host.world_tick
	var pose_l3 := int(service.world_bridge().stats.pose_writes)
	for i in 60:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(host.layer == 3 and host.world_tick == host_tick_l3 and int(service.world_bridge().stats.pose_writes) == pose_l3,
		"L3 休眠期间宿主仍推进/写姿态")
	_Assert_keep(_arrays_equal(_ammo_of(patrol_ship), p_ammo_l3) and _arrays_equal(_ammo_of(fighter_ship), f_ammo_l3),
		"L3 休眠期间弹药发生变化")
	_Assert_keep(_arrays_equal(_cooldown_of(patrol_ship), p_cd_l3) and _arrays_equal(_cooldown_of(fighter_ship), f_cd_l3),
		"L3 休眠期间冷却发生变化")
	# 解除停战并再次逼近：L3→L2 唤醒复用同一批实体，装配/弹药/冷却原样保留（不重建、不重置满弹）。
	var removed: bool = d.remove_relation(s, truce_id)
	_Assert_keep(removed, "移除停战关系失败")
	patrol_ship.set_command_source(null)
	fighter_ship.set_command_source(null)
	sim.set_trajectory(token, patrol_nid, 0.0, 0.0, -1)
	var p_l3 := _ship_pos(s, "defense:loadout_patrol")
	var f_l3 := _ship_pos(s, "defense:loadout_fighter")
	var pid_now: int = s.world.ship_native_id("defense:loadout_fighter")
	var approach_dist := p_l3.distance_to(f_l3)
	var approach_speed := maxf(800.0, approach_dist / 5.0)
	_Assert_keep(sim.set_trajectory_to(token, pid_now, p_l3.x, p_l3.y, approach_speed) == 0, "设置 L3 再次逼近航迹失败")
	var wake2_reason := -1
	for i in 600:
		s.advance_time(1.0 / 60.0)
		for ch2: Variant in s.world.last_report().get("layer_changes", []):
			if ch2 is Dictionary and int((ch2 as Dictionary).get("well", 0)) == wid and int((ch2 as Dictionary).get("to", -1)) == 2:
				wake2_reason = int((ch2 as Dictionary).get("reason", -1))
		if int(sim.well_info(wid).get("layer", -1)) == 2:
			break
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 2 and host.layer == 2 and wake2_reason == 5,
		"L3 再次接触未按预测唤醒：layer=%d host=%d reason=%d" % [int(sim.well_info(wid).get("layer", -1)), host.layer, wake2_reason])
	_Assert_keep(_find_host_ship(host, &"loadout_patrol") == patrol_ship and _find_host_ship(host, &"loadout_fighter") == fighter_ship
		and patrol_ship.get_instance_id() == p_iid and fighter_ship.get_instance_id() == f_iid,
		"L3→L2 折返后舰船实体被重建/替换")
	_Assert_keep(StringName(patrol_ship.get_meta(&"loadout_id", &"")) == _ShipLoadouts.PATROL
		and StringName(fighter_ship.get_meta(&"loadout_id", &"")) == _ShipLoadouts.FIGHTER
		and patrol_ship.weapon_slots[1].weapon is LaserWeapon and fighter_ship.weapon_slots[1].weapon is MissileWeapon,
		"折返后装配/武器类型被重置")
	var p_ammo_wake := _ammo_of(patrol_ship)
	var f_ammo_wake := _ammo_of(fighter_ship)
	_Assert_keep(int(p_ammo_wake[1]) < 100 and int(p_ammo_wake[1]) <= int(p_ammo_l3[1]) + 2,
		"折返唤醒后巡逻舰激光弹药被重置：%s -> %s" % [str(p_ammo_l3), str(p_ammo_wake)])
	_Assert_keep(int(f_ammo_wake[1]) < 18 and int(f_ammo_wake[1]) <= int(f_ammo_l3[1]) + 1,
		"折返唤醒后海盗导弹弹药被重置：%s -> %s" % [str(f_ammo_l3), str(f_ammo_wake)])
	var p_cd_wake := _cooldown_of(patrol_ship)
	var f_cd_wake := _cooldown_of(fighter_ship)
	var cd_valid := true
	for k in range(4):
		if is_instance_valid(patrol_ship.weapon_slots[k]) and is_instance_valid(patrol_ship.weapon_slots[k].weapon):
			if float(p_cd_wake[k]) < 0.0 or float(p_cd_wake[k]) > float(patrol_ship.weapon_slots[k].weapon.cooldown) + 0.001:
				cd_valid = false
		if is_instance_valid(fighter_ship.weapon_slots[k]) and is_instance_valid(fighter_ship.weapon_slots[k].weapon):
			if float(f_cd_wake[k]) < 0.0 or float(f_cd_wake[k]) > float(fighter_ship.weapon_slots[k].weapon.cooldown) + 0.001:
				cd_valid = false
	_Assert_keep(cd_valid, "折返唤醒后冷却计时越界：patrol %s->%s fighter %s->%s" % [str(p_cd_l3), str(p_cd_wake), str(f_cd_l3), str(f_cd_wake)])
	var cd_not_reset := true
	for k in range(4):
		if float(p_cd_wake[k]) > maxf(float(p_cd_l3[k]), 0.05) + 0.001:
			cd_not_reset = false
		if float(f_cd_wake[k]) > maxf(float(f_cd_l3[k]), 0.05) + 0.001:
			cd_not_reset = false
	_Assert_keep(cd_not_reset, "折返唤醒后冷却被重置为满冷却：patrol %s->%s fighter %s->%s" % [str(p_cd_l3), str(p_cd_wake), str(f_cd_l3), str(f_cd_wake)])
	_Assert_keep(int(service.world_bridge().stats.materialized_defense) == 2,
		"L3→L2 折返重复物化防务舰：%s" % str(service.world_bridge().stats.materialized_defense))
	# 原生/宿主对接快照：well_entities 暴露纯数据装配与弹药/冷却字段。
	var entities: Array[Dictionary] = service.well_entities(well)
	var seen_patrol := false
	var seen_fighter := false
	for row in entities:
		if StringName(String(row.get("entity_key", ""))) == &"loadout_patrol":
			seen_patrol = true
			var snap_loadout: Dictionary = row.get("loadout", {}) if row.get("loadout", null) is Dictionary else {}
			_Assert_keep(StringName(String(row.get("loadout_id", ""))) == _ShipLoadouts.PATROL and snap_loadout.has("weapons")
				and (snap_loadout.get("weapons", []) as Array).size() == 4 and row.has("heat_ratio") and row.has("cooling_ratio")
				and bool(row.get("weapons_armed", false)) == true,
				"well_entities 未暴露巡逻舰装配/冷却纯数据")
		elif StringName(String(row.get("entity_key", ""))) == &"loadout_fighter":
			seen_fighter = true
			var snap_loadout2: Dictionary = row.get("loadout", {}) if row.get("loadout", null) is Dictionary else {}
			_Assert_keep(StringName(String(row.get("loadout_id", ""))) == _ShipLoadouts.FIGHTER and snap_loadout2.has("weapons")
				and (snap_loadout2.get("weapons", []) as Array).size() == 4,
				"well_entities 未暴露海盗战机装配纯数据")
	_Assert_keep(seen_patrol and seen_fighter, "well_entities 缺少两种装配舰船")
	print("battlefield_defense_loadout_check: docking+handoff ammo patrol=%s fighter=%s to_l3=%d" % [str(p_ammo_l3), str(f_ammo_l3), to_l3])
	service.clear()


func _check_government_response_real_attack() -> void:
	# 三种情形各自独立状态：保护贸易开→政府派舰到场并合法反击；关→不派舰；停战→不派舰/不反击。
	for mode in ["on", "off", "truce"]:
		var s := UniverseState.create_new()
		if s == null or s.world == null:
			_Assert_keep(false, "无法创建政府响应测试世界")
			return
		s.world.enable_convoy_authority(true)
		var d: RpgDefense = s.defense
		d.pirates.next_review_tick = 1000000
		var well := &"qiming_hub"
		var region: RegionalState = s.governance.region(well)
		if region != null:
			region.protect_trade = mode != "off"
		_Assert_keep(RpgDefense.policy_protects(s, well) == (mode != "off"), "保护贸易开关未生效(%s)" % mode)
		var setup := _setup_managed_convoy(s, &"express1", well)
		_Assert_keep(not setup.is_empty(), "政府响应用例(%s)：商船派单失败" % mode)
		if setup.is_empty():
			continue
		var convoy: ConvoyState = setup["convoy"]
		# 真实海盗组织与海盗艇在启明井，劫掠许可与商船目标形成实际敌对关系。
		d.register_org_meta(s, &"gov_test_pirate", {"kind": &"pirate", "title": "袭商测试海盗", "home_well": well,
			"home_station": &"", "status": &"active", "version": 1})
		d.set_plunder(s, &"gov_test_pirate", true, [&"merchant"])
		d.register_ship(s, &"gov_test_raider", {"org": &"gov_test_pirate", "name": "袭商测试海盗艇", "class": &"fighter",
			"armed": true, "hp": 600, "max_hp": 600, "well": well, "station": &"", "state": &"space"})
		if mode == "truce":
			var truce_id: int = d.set_truce(s, &"qiming_civil", &"gov_test_pirate", well, -1, -1, "fixture")
			_Assert_keep(truce_id > 0, "政府停战用例：写入停战失败")
		var service: RpgBattleService = _Service.of(s)
		service.externally_driven = true
		var sim: Variant = s.world.native_simulation()
		# 先让商船完成出港（WAIT_UNDOCK→飞行），再移除启明星门避免其在真实交火前跃迁离井；袭击/派舰/反击仍走真实流程。
		for i in 3:
			s.advance_time(1.0 / 60.0)
		if sim != null:
			for raw_gate: Variant in s.world._gate_ids.keys():
				if String(raw_gate).begins_with(String(well) + "|"):
					sim.remove_gate(s.world.writer_token(), int(s.world._gate_ids[raw_gate]))
		var host: BattlefieldHost = null
		# 夹具几何：把海盗艇摆到守军出港朝向的 +X 轴线上（真实在途/交战仍由宿主物理步推进），
		# 让守军真实 3° 激光瞄准在无头测试的真实物理帧下可稳定对准；不改瞄准阈值或碰撞。
		var fixture_host: BattlefieldHost = service.get_host(well)
		if fixture_host != null:
			var fixture_pirate := _find_host_ship(fixture_host, &"gov_test_raider")
			if fixture_pirate != null:
				fixture_pirate.position = Vector2(900, 0)
				fixture_pirate.velocity = Vector2.ZERO
		var case_seen := false
		var guard_in_host := false
		var guard_events := 0
		var seen_guard_seq := 0
		var guard_ship: Ship = null
		var pirate_ship: Ship = null
		var guard_first_event: Dictionary = {}
		var pirate_inflight_hit: Dictionary = {}
		var guard_native_flying := false
		var host_physics_waited := false
		var guard_physics_waited := false
		for i in 700:
			s.advance_time(1.0 / 60.0)
			await physics_frame
			host = service.get_host(well)
			if host != null and not host_physics_waited:
				host_physics_waited = true
				await physics_frame
			var cases: Array = d.attack_cases_for()
			if not cases.is_empty():
				case_seen = true
			if host != null:
				guard_ship = _find_host_ship(host, &"qiming_guard_c")
				pirate_ship = _find_host_ship(host, &"gov_test_raider")
				if guard_ship != null:
					guard_in_host = true
					if not guard_native_flying:
						var ginfo: Dictionary = s.world.ship_info_for("defense:qiming_guard_c")
						guard_native_flying = not ginfo.is_empty() and String(ginfo.get("location", "")) == "flying" \
							and int(ginfo.get("well", 0)) == int(s.world.well_native_id(well))
					if not guard_physics_waited:
						guard_physics_waited = true
						await physics_frame
				var events: Array = host.get_damage_events(seen_guard_seq)
				for ev: Variant in events:
					if ev is Dictionary:
						seen_guard_seq = maxi(seen_guard_seq, int((ev as Dictionary).get("seq", 0)))
						var ev_dict := ev as Dictionary
						var ev_att := StringName(ev_dict.get("attacker_key", &""))
						var ev_tgt := StringName(ev_dict.get("target_key", &""))
						if ev_att == &"qiming_guard_c":
							guard_events += 1
							if guard_first_event.is_empty():
								guard_first_event = ev_dict.duplicate(true)
						elif ev_att == &"gov_test_raider" and ev_tgt == &"express1" and pirate_inflight_hit.is_empty():
							var sk := StringName(ev_dict.get("source_kind", &""))
							if sk in [&"missile", &"projectile"]:
								pirate_inflight_hit = ev_dict.duplicate(true)
			if case_seen and guard_in_host and guard_events > 0:
				break
		_Assert_keep(case_seen, "真实袭商(%s)未进入袭商案件链" % mode)
		if case_seen:
			var case_row: Dictionary = d.attack_case(1)
			var gov_resp: Dictionary = case_row.get("government_response", {}) if case_row.get("government_response", null) is Dictionary else {}
			var attacker_org := StringName(case_row.get("attacker", &""))
			if mode == "on":
				_Assert_keep(bool(case_row.get("snapshot", {}).get("policy_on", false)) and bool(gov_resp.get("applicable", false)),
					"保护贸易开启时袭商案件/政府响应应适用：%s" % str(gov_resp))
				_Assert_keep(bool(gov_resp.get("dispatched", false)) and Array(gov_resp.get("ships", [])) == [&"qiming_guard_c"]
					and int(gov_resp.get("order_id", 0)) > 0,
					"保护贸易开启时政府未派空闲守军 C 舰：%s" % str(gov_resp))
				_Assert_keep(StringName(d.ship(&"qiming_guard_c").get("state", &"")) == &"space"
					and int(d.ship(&"qiming_guard_c").get("order_id", 0)) != 0 or guard_in_host,
					"政府守军 C 舰未从驻地出动到场：%s" % str(d.ship(&"qiming_guard_c")))
				_Assert_keep(guard_in_host and guard_ship != null, "政府守军 C 舰未在战场宿主实体化到场")
				_Assert_keep(guard_native_flying, "政府守军未从原生出港（location=flying）后实体化到场")
				_Assert_keep(not pirate_inflight_hit.is_empty(),
					"袭商海盗未产生真实在途弹命中商船事件（导弹/动能弹）")
				if not pirate_inflight_hit.is_empty():
					_Assert_keep(String(pirate_inflight_hit.get("confidence", "")) == "exact"
						and int(pirate_inflight_hit.get("hull_damage", 0)) > 0,
						"真实在途弹命中数据不完整：%s" % str(pirate_inflight_hit))
				_Assert_keep(not guard_first_event.is_empty(), "政府守军未产生真实命中事件")
				if not guard_first_event.is_empty():
					var gsk := StringName(guard_first_event.get("source_kind", &""))
					_Assert_keep(gsk in [&"laser", &"projectile"] and String(guard_first_event.get("confidence", "")) == "exact"
						and (int(guard_first_event.get("hull_damage", 0)) > 0 or float(guard_first_event.get("shield_damage", 0.0)) > 0.0),
						"政府守军真实命中事件来源/伤害异常：%s" % str(guard_first_event))
				if guard_ship != null:
					_Assert_keep(StringName(guard_ship.get_meta(&"loadout_id", &"")) == _ShipLoadouts.PATROL
						and not guard_ship.infinite_ammo and guard_ship.weapon_slots.size() == 4
						and guard_ship.weapon_slots[1].weapon is LaserWeapon,
						"到场政府守军未使用巡逻舰真实装配/仍无限弹药")
					_Assert_keep(d.relation_check(s, "attack", &"qiming_guard", attacker_org, well,
						{"target_class": &"pirate"}).get("allowed", false) or d.relation_check(s, "damage", &"qiming_guard", attacker_org, well,
						{"target_class": &"pirate"}).get("allowed", false),
						"政府反击缺少合法交战依据")
				_Assert_keep(guard_events > 0, "到场的政府守军未在合法条件下真实反击（无 qiming_guard_c 伤害事件）")
				_Assert_keep(guard_ship != null and not guard_ship.infinite_ammo and (_ammo_of(guard_ship)[0] < 60 or _ammo_of(guard_ship)[1] < 100),
					"政府守军真实反击未消耗弹药：%s" % str(_ammo_of(guard_ship) if guard_ship != null else []))
			elif mode == "off":
				_Assert_keep(not bool(case_row.get("snapshot", {}).get("policy_on", true)) and not bool(gov_resp.get("applicable", true)),
					"保护贸易关闭时政府响应不应适用：%s" % str(gov_resp))
				_Assert_keep(not bool(gov_resp.get("dispatched", true)) and (gov_resp.get("ships", []) as Array).is_empty()
					and String(gov_resp.get("reason", "")).contains("未生效"),
					"保护贸易关闭时不应派政府守军：%s" % str(gov_resp))
				_Assert_keep(not guard_in_host and guard_events == 0 and StringName(d.ship(&"qiming_guard_c").get("state", &"")) == &"station",
					"保护贸易关闭时政府守军仍出动/反击")
			elif mode == "truce":
				_Assert_keep(bool(case_row.get("snapshot", {}).get("policy_on", false)) and bool(gov_resp.get("applicable", false)),
					"停战用例：保护贸易/政府响应基础状态错误：%s" % str(gov_resp))
				_Assert_keep(not bool(gov_resp.get("dispatched", true)) and guard_events == 0 and not guard_in_host,
					"政府与海盗停战下仍派舰/反击：%s" % str(gov_resp))
				_Assert_keep(String(gov_resp.get("reason", "")).contains("停战"), "停战阻断政府反击未记录停战原因：%s" % str(gov_resp.get("reason", "")))
				_Assert_keep(StringName(d.ship(&"qiming_guard_c").get("state", &"")) == &"station"
					and int(d.ship(&"qiming_guard_c").get("order_id", 0)) == 0,
					"停战下政府守军 C 舰仍被派出/占用")
			print("battlefield_defense_loadout_check: gov response %s case=%s tier=%s policy=%s gov_disp=%s guard_events=%d" % [
				mode, str(case_seen), str(case_row.get("tier", "")), str(case_row.get("snapshot", {}).get("policy_on", false)),
				str(gov_resp.get("dispatched", false)), guard_events])
		service.clear()
