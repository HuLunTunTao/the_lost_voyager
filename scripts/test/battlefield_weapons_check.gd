extends "res://scripts/test/automated_check_tree.gd"

## 多井真实武器与归因验收：Q 动能弹、W 持续激光、R 近战圈、导弹齐射、站炮隔离与受击源字段。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_weapons_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _new_host(well_id: StringName, node_name: String) -> BattlefieldHost:
	var host: BattlefieldHost = _Host.new(well_id)
	host.name = node_name
	root.add_child(host)
	return host


func _run() -> void:
	await _check_kinetic_attribution()
	await _check_same_coords_fire_isolation()
	await _check_laser()
	await _check_melee()
	await _check_missile()
	await _check_turret_isolation()
	await _check_standalone_turret()
	await _check_same_coords_weapon_isolation()
	if failures.is_empty():
		print("battlefield_weapons_check: OK")
		finish_check(0)
	else:
		print("battlefield_weapons_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _check_kinetic_attribution() -> void:
	var host := _new_host(&"alpha", "HostKinetic")
	var cmd := _Support.make_command(Vector2.RIGHT)
	cmd.fire_slots[0] = true
	var shooter := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"shooter"})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(160, 0), "Target", null,
		_Support.make_loadout(500, 20.0, 0.2, 0.25, 0.0), false), {"entity_id": &"target"})
	await physics_frame
	await physics_frame
	var q_slot: WeaponSlot = shooter.weapon_slots[0]
	var ammo_before := q_slot.weapon.ammo
	for tick in 120:
		host.advance_to(tick)
		if host.last_event_seq() >= 1:
			break
	var events := host.get_damage_events()
	_Assert.keep(events.size() == 1, "Q 命中应只有 1 条归因事件，实际 %d" % events.size(), failures)
	if events.is_empty():
		host.queue_free()
		return
	var event: Dictionary = events[0]
	_Assert.keep(int(event["seq"]) == 1, "首条事件序号 %s" % str(event["seq"]), failures)
	_Assert.keep(StringName(event["well_id"]) == &"alpha", "事件井 %s" % str(event["well_id"]), failures)
	_Assert.keep(int(event["tick"]) == host.world_tick, "事件 tick %s != %s" % [event["tick"], host.world_tick], failures)
	_Assert.keep(StringName(event["source_kind"]) == &"projectile", "来源类型 %s" % str(event["source_kind"]), failures)
	_Assert.keep(String(event["confidence"]) == "exact", "弹道归因置信度 %s" % str(event["confidence"]), failures)
	_Assert.keep(int(event["attacker_id"]) == shooter.get_instance_id(), "攻击者 id 错误", failures)
	_Assert.keep(StringName(event["attacker_key"]) == &"shooter", "攻击者持久键 %s" % str(event["attacker_key"]), failures)
	_Assert.keep(int(event["slot"]) == 0, "来源槽位 %s" % str(event["slot"]), failures)
	_Assert.keep(int(event["attack_serial"]) == 1, "攻击序号 %s" % str(event["attack_serial"]), failures)
	_Assert.keep(int(event["target_id"]) == target.get_instance_id(), "目标 id 错误", failures)
	_Assert.keep(StringName(event["target_key"]) == &"target", "目标持久键 %s" % str(event["target_key"]), failures)
	_Assert.keep(int(event["damage_type"]) == int(CombatDamage.Type.KINETIC), "伤害类型 %s" % str(event["damage_type"]), failures)
	_Assert.keep(int(event["mitigated"]) == 24, "动能 30 对 20%% 抗性应为 24，实际 %s" % str(event["mitigated"]), failures)
	_Assert.keep(is_equal_approx(float(event["shield_damage"]), 20.0), "扣盾 %s" % str(event["shield_damage"]), failures)
	_Assert.keep(int(event["hull_damage"]) == 4, "扣血 %s" % str(event["hull_damage"]), failures)
	_Assert.keep(not bool(event["lethal"]), "首击不应致死", failures)
	_Assert.keep(target.hp == 496, "Q 命中后目标 HP %d，期望 496" % target.hp, failures)
	_Assert.keep(is_zero_approx(target.shield), "Q 命中后目标盾 %.3f，期望 0" % target.shield, failures)
	_Assert.keep(q_slot.weapon.ammo == ammo_before - 1, "Q 实际扣弹 %d -> %d" % [ammo_before, q_slot.weapon.ammo], failures)
	host.queue_free()


func _check_same_coords_fire_isolation() -> void:
	var host_a := _new_host(&"iso_a", "HostIsoA")
	var host_b := _new_host(&"iso_b", "HostIsoB")
	var cmd_a := _Support.make_command(Vector2.RIGHT)
	cmd_a.fire_slots[0] = true
	var cmd_b := _Support.make_command(Vector2.RIGHT)
	var shooter_a := host_a.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd_a),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"shooter"})
	var target_a := host_a.spawn_ship(_Support.make_ship(1, Vector2(160, 0), "Target", null,
		_Support.make_loadout(500, 20.0, 0.2, 0.25, 0.0), false), {"entity_id": &"target"})
	var shooter_b := host_b.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd_b),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"shooter"})
	var target_b := host_b.spawn_ship(_Support.make_ship(1, Vector2(160, 0), "Target", null,
		_Support.make_loadout(500, 20.0, 0.2, 0.25, 0.0), false), {"entity_id": &"target"})
	await physics_frame
	await physics_frame
	var fired_tick := -1
	for tick in 60:
		host_a.advance_to(tick)
		host_b.advance_to(tick)
		if fired_tick < 0 and host_a.last_event_seq() >= 1:
			# 首击成立后立即停火，避免 0.5 秒冷却后的第二发干扰对照。
			cmd_a.fire_slots[0] = false
			fired_tick = tick
	_Assert.keep(host_a.last_event_seq() == 1, "A 井应命中 1 次，实际 %d" % host_a.last_event_seq(), failures)
	_Assert.keep(host_b.last_event_seq() == 0, "B 井未开火却出现 %d 条受击" % host_b.last_event_seq(), failures)
	_Assert.keep(target_a.hp == 496 and is_zero_approx(target_a.shield), "A 井目标 %d/%.1f" % [target_a.hp, target_a.shield], failures)
	_Assert.keep(target_b.hp == 500 and is_equal_approx(target_b.shield, 20.0), "B 井同坐标目标被串井伤害 %d/%.1f" % [target_b.hp, target_b.shield], failures)
	var events_a := host_a.get_damage_events()
	if not events_a.is_empty():
		_Assert.keep(int(events_a[0]["target_id"]) == target_a.get_instance_id(), "A 井事件目标指向别井", failures)
		_Assert.keep(int(events_a[0]["attacker_id"]) == shooter_a.get_instance_id(), "A 井事件攻击者指向别井", failures)
	# 停掉 A 井开火，改由 B 井同坐标同名称舰开火：命中只能落在 B 井。
	cmd_a.fire_slots[0] = false
	cmd_b.fire_slots[0] = true
	for tick in range(60, 140):
		host_a.advance_to(tick)
		host_b.advance_to(tick)
	_Assert.keep(host_a.last_event_seq() == 1, "B 井开火后 A 井新增受击事件", failures)
	_Assert.keep(host_b.last_event_seq() >= 1, "B 井同坐标开火未命中", failures)
	_Assert.keep(target_a.hp == 496 and is_zero_approx(target_a.shield), "A 井目标被 B 井同坐标火力串伤", failures)
	_Assert.keep(target_b.hp < 500, "B 井目标未受伤 HP %d" % target_b.hp, failures)
	for event in host_b.get_damage_events():
		_Assert.keep(StringName(event["well_id"]) == &"iso_b", "B 井事件井标记 %s" % str(event["well_id"]), failures)
		_Assert.keep(int(event["attacker_id"]) == shooter_b.get_instance_id(), "B 井事件攻击者指向别井", failures)
		_Assert.keep(int(event["target_id"]) == target_b.get_instance_id(), "B 井事件目标指向别井", failures)
	host_a.queue_free()
	host_b.queue_free()


func _check_laser() -> void:
	var host := _new_host(&"laser_well", "HostLaser")
	var cmd := _Support.make_command(Vector2.RIGHT)
	cmd.fire_slots[1] = true
	var shooter := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "LaserShip", _Support.make_pilot(cmd),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"laser_ship"})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(200, 0), "LaserTarget", null,
		_Support.make_loadout(500, 0.0, 0.0, 0.25, 0.0), false), {"entity_id": &"laser_target"})
	await physics_frame
	await physics_frame
	for tick in 70:
		host.advance_to(tick)
	var events := _Support.events_for(host, target, &"laser")
	var total := int(_Support.sum_field(events, "hull_damage"))
	print("battlefield_weapons_check: laser pulses=%d total_hull=%d hp=%d" % [events.size(), total, target.hp])
	# 光束以 7000 px/s 生长（每步约 116.7），200 距离目标在第 2 次建束后才命中；
	# 1 秒持续期内第 2..59 步逐物理步结算，共 58 步，每步 round(300/60 * 0.75) = 4。
	_Assert.keep(events.size() == 58, "一次 1 秒 W 光束应结算 58 个物理步，实际 %d" % events.size(), failures)
	_Assert.keep(total == 58 * 4, "W 每步 4 点共 %d，实际 %d" % [58 * 4, total], failures)
	_Assert.keep(target.hp == 500 - total, "W 命中后 HP %d，期望 %d" % [target.hp, 500 - total], failures)
	_Assert.keep(target.shield == 0.0, "无盾目标不应有盾", failures)
	var serials := {}
	for event in events:
		_Assert.keep(int(event["mitigated"]) == 4, "每步激光减抗后应为 4，实际 %s" % str(event["mitigated"]), failures)
		_Assert.keep(int(event["attack_serial"]) == 1, "同一束光共享攻击序号 1，实际 %s" % str(event["attack_serial"]), failures)
		_Assert.keep(int(event["slot"]) == 1, "激光槽位 %s" % str(event["slot"]), failures)
		_Assert.keep(int(event["attacker_id"]) == shooter.get_instance_id(), "激光攻击者错误", failures)
		_Assert.keep(String(event["confidence"]) == "exact", "激光归因置信度 %s" % str(event["confidence"]), failures)
		serials[int(event["pulse_serial"])] = true
	_Assert.keep(serials.size() == events.size(), "激光脉冲序号不唯一", failures)
	var w_slot: WeaponSlot = shooter.weapon_slots[1]
	_Assert.keep(w_slot.weapon is LaserWeapon, "W 槽不是 LaserWeapon", failures)
	# 开火扣 10，70 步（1.1667 秒）× 1.2/秒 回复整数 1 点，余数留在 bank。
	_Assert.keep(w_slot.weapon.ammo == 91, "70 步后 W 弹量应为 100-10+1=91，实际 %s" % str(w_slot.weapon.ammo), failures)
	# 第二阶段：20 个物理步后（0.333 秒）光束应已结束，不再新增伤害。
	var seq_after := host.last_event_seq()
	for tick in range(70, 75):
		host.advance_to(tick)
	_Assert.keep(host.last_event_seq() == seq_after, "W 光束结束后仍在结算伤害", failures)
	host.queue_free()


func _check_melee() -> void:
	var host := _new_host(&"melee_well", "HostMelee")
	var cmd := _Support.make_command(Vector2.RIGHT)
	cmd.fire_slots[3] = true
	var shooter := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "MeleeShip", _Support.make_pilot(cmd),
		_Support.make_loadout(500, 0.0), true), {"entity_id": &"melee_ship"})
	var near := host.spawn_ship(_Support.make_ship(1, Vector2(70, 0), "MeleeNear", null,
		_Support.make_loadout(500, 0.0, 0.0, 0.25, 0.0), false), {"entity_id": &"melee_near"})
	var far := host.spawn_ship(_Support.make_ship(1, Vector2(140, 0), "MeleeFar", null,
		_Support.make_loadout(500, 0.0, 0.0, 0.25, 0.0), false), {"entity_id": &"melee_far"})
	await physics_frame
	await physics_frame
	for tick in 5:
		host.advance_to(tick)
	var near_events := _Support.events_for(host, near, &"melee")
	var far_events := _Support.events_for(host, far, &"melee")
	_Assert.keep(near_events.size() == 1, "R 近战圈应对近目标结算 1 次，实际 %d" % near_events.size(), failures)
	_Assert.keep(far_events.is_empty(), "R 近战圈越界命中远目标 %d 次" % far_events.size(), failures)
	if not near_events.is_empty():
		var event: Dictionary = near_events[0]
		_Assert.keep(int(event["mitigated"]) == 68, "R 90 能量对 25%% 抗性应为 68，实际 %s" % str(event["mitigated"]), failures)
		_Assert.keep(int(event["hull_damage"]) == 68, "R 扣血 %s" % str(event["hull_damage"]), failures)
		_Assert.keep(int(event["pulse_serial"]) == int(event["attack_serial"]), "R 脉冲序号应等于攻击序号", failures)
		_Assert.keep(int(event["attacker_id"]) == shooter.get_instance_id(), "R 攻击者错误", failures)
	_Assert.keep(near.hp == 432, "R 命中后近目标 HP %d，期望 432" % near.hp, failures)
	_Assert.keep(far.hp == 500, "R 未命中目标 HP %d" % far.hp, failures)
	host.queue_free()


func _check_missile() -> void:
	var host := _new_host(&"missile_well", "HostMissile")
	var loadout := _Support.make_loadout(500, 0.0)
	var default_def: WeaponLoadout = load("res://resource/ship/default_ship_loadout.tres").weapons[0]
	loadout.weapons[0] = _Support.make_missile_def(default_def)
	var cmd := _Support.make_command(Vector2.RIGHT)
	var shooter := host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "MissileShip", _Support.make_pilot(cmd),
		loadout, true), {"entity_id": &"missile_ship"})
	var target := host.spawn_ship(_Support.make_ship(1, Vector2(300, 0), "MissileTarget", null,
		_Support.make_loadout(1000, 0.0, 0.0, 0.0, 0.25), false), {"entity_id": &"missile_target"})
	await physics_frame
	await physics_frame
	var missile := shooter.weapon_slots[0].weapon as MissileWeapon
	_Assert.keep(missile != null, "槽 0 未装成 MissileWeapon", failures)
	if missile == null:
		host.queue_free()
		return
	for tick in 9:
		# 先短按锁定（涂瞄准），松开；再短按（<0.16s）并松开开火。
		if tick <= 1:
			cmd.fire_held[0] = true
			cmd.fire_slots[0] = false
		elif tick == 2:
			cmd.fire_held[0] = false
			cmd.fire_slots[0] = false
		elif tick <= 7:
			cmd.fire_held[0] = true
			cmd.fire_slots[0] = false
		else:
			cmd.fire_held[0] = false
			cmd.fire_slots[0] = true
		host.advance_to(tick)
	var live := int(host.missile_batch.live_count_total())
	var launched := bool(target == missile.lock_target) or live > 0
	_Assert.keep(live == 6, "制导导弹齐射后应有 6 枚在飞，实际 %d" % live, failures)
	_Assert.keep(launched, "导弹未锁定目标或未发射", failures)
	_Assert.keep(host.get_damage_events().is_empty(), "导弹尚未命中就出现伤害事件", failures)
	cmd.fire_slots[0] = false
	for tick in range(9, 200):
		host.advance_to(tick)
	var events := _Support.events_for(host, target, &"missile")
	var total := int(_Support.sum_field(events, "hull_damage"))
	print("battlefield_weapons_check: missile detonations=%d total_hull=%d hp=%d live=%d" % [events.size(), total, target.hp, int(host.missile_batch.live_count_total())])
	_Assert.keep(events.size() >= 1, "导弹未对目标造成伤害", failures)
	_Assert.keep(target.hp == 1000 - total, "导弹后 HP %d != 1000 - %d" % [target.hp, total], failures)
	for event in events:
		_Assert.keep(int(event["mitigated"]) == 23, "导弹 30 爆炸对 25%% 抗性应为 23，实际 %s" % str(event["mitigated"]), failures)
		_Assert.keep(int(event["hull_damage"]) == 23, "导弹扣血 %s" % str(event["hull_damage"]), failures)
		_Assert.keep(int(event["attacker_id"]) == shooter.get_instance_id(), "导弹攻击者错误", failures)
		_Assert.keep(StringName(event["source_kind"]) == &"missile", "导弹来源类型 %s" % str(event["source_kind"]), failures)
		_Assert.keep(String(event["confidence"]) == "exact", "单齐射导弹归因应为 exact，实际 %s" % str(event["confidence"]), failures)
		_Assert.keep(int(event["volley"]) == 6, "导弹齐射标记 %s" % str(event["volley"]), failures)
	host.queue_free()


func _check_turret_isolation() -> void:
	var host_a := _new_host(&"turret_a", "HostTurretA")
	var host_b := _new_host(&"turret_b", "HostTurretB")
	var station_a := _Support.STATION_SCENE.instantiate() as SpaceStation
	var station_b := _Support.STATION_SCENE.instantiate() as SpaceStation
	host_a.spawn_station(station_a, {"position": Vector2.ZERO, "team": 0, "entity_id": &"station_a"})
	host_b.spawn_station(station_b, {"position": Vector2.ZERO, "team": 0, "entity_id": &"station_b"})
	# 两口井同一个坐标：A 井是队 1 敌舰，B 井是队 0 友舰（B 站炮不得攻击，A 站炮不得跨井命中）。
	var enemy_a := host_a.spawn_ship(_Support.make_ship(1, Vector2(700, 0), "Contact", null,
		_Support.make_loadout(3000, 0.0), false), {"entity_id": &"contact"})
	var ally_b := host_b.spawn_ship(_Support.make_ship(0, Vector2(700, 0), "Contact", null,
		_Support.make_loadout(3000, 0.0), false), {"entity_id": &"contact"})
	await physics_frame
	await physics_frame
	for tick in 240:
		host_a.advance_to(tick)
		host_b.advance_to(tick)
	var events_a := host_a.get_damage_events()
	print("battlefield_weapons_check: turret A events=%d enemy_hp=%d/%d allyB_hp=%d" % [events_a.size(), enemy_a.hp, enemy_a.hp_max, ally_b.hp])
	_Assert.keep(events_a.size() > 0, "A 井站炮 4 秒内未命中敌舰", failures)
	_Assert.keep(enemy_a.hp < 3000, "A 井敌舰未受伤 HP %d" % enemy_a.hp, failures)
	_Assert.keep(host_b.get_damage_events().is_empty(), "B 井站炮攻击了同队舰或出现跨井事件 %d" % host_b.get_damage_events().size(), failures)
	_Assert.keep(ally_b.hp == 3000 and is_zero_approx(ally_b.shield), "B 井同坐标友舰被误伤 %d" % ally_b.hp, failures)
	var kinds := {}
	for event in events_a:
		_Assert.keep(StringName(event["well_id"]) == &"turret_a", "站炮事件井标记 %s" % str(event["well_id"]), failures)
		_Assert.keep(int(event["target_id"]) == enemy_a.get_instance_id(), "站炮事件目标非 A 井敌舰", failures)
		kinds[StringName(event["source_kind"])] = true
	_Assert.keep(kinds.has(&"projectile"), "站炮没有动能弹命中归因", failures)
	_Assert.keep(kinds.has(&"laser"), "站炮没有激光命中归因", failures)
	# 站炮与站体不得把本井建筑留在全局 obstacle 组，避免跨井阻挡其他井 NPC。
	_Assert.keep(not station_a.is_in_group(&"obstacle") and not station_b.is_in_group(&"obstacle"), "井内空间站仍留在全局 obstacle 组", failures)
	host_a.queue_free()
	host_b.queue_free()


## 同一坐标下分别只让 A 井开火：Q/W/R/导弹的命中只能落在 A 井目标，B 井同坐标目标零伤害零事件。
func _check_same_coords_weapon_isolation() -> void:
	await _same_coords_weapon(&"projectile", 0, false, 60)
	await _same_coords_weapon(&"laser", 1, false, 70)
	await _same_coords_weapon(&"melee", 3, false, 6)
	await _same_coords_weapon(&"missile", 0, true, 140)


func _missile_trigger(cmd: ShipCommand, tick: int) -> void:
	cmd.fire_held[0] = tick <= 1 or (tick >= 3 and tick <= 7)
	cmd.fire_slots[0] = tick == 8


func _same_coords_weapon(kind: StringName, slot: int, missile: bool, ticks: int) -> void:
	var host_a := _new_host(StringName("wiso_%s_a" % String(kind)), "HostWiso%sA" % String(kind).capitalize())
	var host_b := _new_host(StringName("wiso_%s_b" % String(kind)), "HostWiso%sB" % String(kind).capitalize())
	var cmd_a := _Support.make_command(Vector2.RIGHT)
	var cmd_b := _Support.make_command(Vector2.RIGHT)
	var load_a := _Support.make_loadout(500, 0.0)
	var load_b := _Support.make_loadout(500, 0.0)
	if missile:
		var default_def: WeaponLoadout = load("res://resource/ship/default_ship_loadout.tres").weapons[0]
		load_a.weapons[0] = _Support.make_missile_def(default_def)
		load_b.weapons[0] = _Support.make_missile_def(default_def)
	else:
		cmd_a.fire_slots[slot] = true
	var shooter_a := host_a.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd_a), load_a, true),
		{"entity_id": &"shooter"})
	var target_a := host_a.spawn_ship(_Support.make_ship(1, Vector2(70, 0), "Target", null, _Support.make_loadout(2000, 100.0), false),
		{"entity_id": &"target"})
	var shooter_b := host_b.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Shooter", _Support.make_pilot(cmd_b), load_b, true),
		{"entity_id": &"shooter"})
	var target_b := host_b.spawn_ship(_Support.make_ship(1, Vector2(70, 0), "Target", null, _Support.make_loadout(2000, 100.0), false),
		{"entity_id": &"target"})
	await physics_frame
	await physics_frame
	for tick in ticks:
		if missile:
			# 只有 A 井下达导弹锁定/发射指令；B 井同坐标同名称舰保持无输入。
			_missile_trigger(cmd_a, tick)
		host_a.advance_to(tick)
		host_b.advance_to(tick)
	var events_a := host_a.get_damage_events()
	var events_b := host_b.get_damage_events()
	var label := String(kind)
	_Assert.keep(events_a.size() > 0, "%s 同坐标隔离：A 井开火未命中（%d 事件）" % [label, events_a.size()], failures)
	_Assert.keep(target_a.hp < 2000 or target_a.shield < 100.0, "%s 同坐标隔离：A 井目标未受伤" % label, failures)
	_Assert.keep(events_b.is_empty(), "%s 同坐标隔离：B 井未开火却出现 %d 条事件" % [label, events_b.size()], failures)
	_Assert.keep(target_b.hp == 2000 and is_equal_approx(target_b.shield, 100.0), "%s 同坐标隔离：B 井目标被串井伤害 %d/%.1f" % [label, target_b.hp, target_b.shield], failures)
	for event in events_a:
		_Assert.keep(StringName(event["source_kind"]) == kind, "%s 事件来源类型 %s" % [label, str(event["source_kind"])], failures)
		_Assert.keep(StringName(event["well_id"]) == host_a.well_id, "%s 事件井标记 %s" % [label, str(event["well_id"])], failures)
		_Assert.keep(int(event["attacker_id"]) == shooter_a.get_instance_id(), "%s 事件攻击者指向别井" % label, failures)
		_Assert.keep(int(event["target_id"]) == target_a.get_instance_id(), "%s 事件目标指向别井" % label, failures)
	print("battlefield_weapons_check: same-coords %s isolation events_a=%d target_a=%d/%.0f target_b=%d/%.0f" % [
		label, events_a.size(), target_a.hp, target_a.shield, target_b.hp, target_b.shield])
	host_a.queue_free()
	host_b.queue_free()


func _check_standalone_turret() -> void:
	var host := _new_host(&"standalone_turret", "HostStandaloneTurret")
	var turret_scene := load("res://scene/entity/building/station_turret.tscn") as PackedScene
	var turret := turret_scene.instantiate() as StationTurret
	host.add_turret(turret, {"position": Vector2.ZERO, "team": 0, "entity_id": &"solo_turret", "infinite_ammo": true})
	var enemy := host.spawn_ship(_Support.make_ship(1, Vector2(300, 0), "SoloTarget", null,
		_Support.make_loadout(2000, 0.0), false), {"entity_id": &"solo_target"})
	await physics_frame
	await physics_frame
	for tick in 150:
		host.advance_to(tick)
	var events := _Support.events_for(host, enemy)
	var kinds := {}
	for event in events:
		kinds[StringName(event["source_kind"])] = true
		_Assert.keep(int(event["attacker_id"]) == turret.get_instance_id(), "独立炮台事件攻击者错误", failures)
		_Assert.keep(int(event["target_id"]) == enemy.get_instance_id(), "独立炮台事件目标错误", failures)
	print("battlefield_weapons_check: standalone turret events=%d kinds=%s enemy_hp=%d" % [events.size(), str(kinds.keys()), enemy.hp])
	_Assert.keep(events.size() > 0 and enemy.hp < 2000, "独立炮台未命中敌舰", failures)
	_Assert.keep(kinds.has(&"projectile"), "独立炮台未产生动能弹归因", failures)
	host.queue_free()
