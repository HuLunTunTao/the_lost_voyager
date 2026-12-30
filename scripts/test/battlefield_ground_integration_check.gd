extends "res://scripts/test/counted_check_tree.gd"

## 正常入口集成：GravityWellGround 接入 RpgBattleService/BattlefieldHost 前景宿主，
## 进井不按旧危险度刷海盗、防务海盗实体化、站炮真实开火与归因、击毁不直接发信用点；
## 快速离井/折返保留同一宿主与 NPC 状态；活动战场检查点随 saved_flight 存读档恢复。
## 写入真实自动存档槽。只在隔离的 Godot 用户目录中运行。
## 运行：mlpython3119 tools/testing/run_rpg.py warm --case battlefield_ground_integration

const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const _DefenseSupport := preload("res://scripts/test/defense_test_support.gd")
const SAVE_PATH := "user://test_battle_integration.sav"


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("battlefield_ground_integration")
		return
	# 先建立正常起始场景，避免测试首帧 current_scene 为空造成与真实切场不同的延迟自动存档时序。
	RpgSession.start_new_session(false)
	for i in 6:
		await process_frame
	await _check_normal_entry_autosave()
	await _check_entry_defense_pirates_station_and_no_direct_reward()
	await _check_quick_reentry_continuity()
	await _check_save_load_active_battle()
	await _check_multi_round_fold_reclaim_and_baseline()
	done("battlefield_ground_integration")


## 正常切场（不直接替换会话、不关闭 RpgSession 处理）下验证自动存档成功且含新井战场检查点。
func _check_normal_entry_autosave() -> void:
	var s0 := RpgSession.state
	check(RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate"), "正常流程进入 shattered_rim")
	for i in 8:
		await process_frame
	var ground := current_scene as GravityWellGround
	check(ground != null and ground._battle_host != null and RpgSession.state == s0, "正常流程新井场景与宿主就绪")
	await process_frame
	await process_frame
	var newest := RpgSaveSlotCatalog.newest_auto()
	var meta: Dictionary = RpgSaveSlotCatalog.metadata(newest)
	check(not newest.is_empty() and String(meta.get("reason", "")).contains("shattered_rim"),
		"正常切场自动存档成功且原因指向新井：slot=%s reason=%s" % [newest, String(meta.get("reason", ""))])
	var loaded: Dictionary = RpgSaveSlotCatalog.read_slot(newest)
	check(bool(loaded.get("ok", false)) and loaded.state.current_well_id == &"shattered_rim"
		and loaded.state.saved_flight.get("battle") is Dictionary,
		"自动存档包含新井与活动战场检查点：ok=%s well=%s" % [str(loaded.get("ok", false)), str(loaded.get("state").current_well_id if loaded.get("state") != null else "null")])
	# 回到起始井并等待自动存档收尾，避免后续夹具直接替换会话时仍有 pending 切场协程。
	RpgSession.enter_gravity_well(&"qiming_hub", &"undock")
	for i in 6:
		await process_frame


func _enter_well(s: UniverseState, well_id: StringName, mode: StringName = &"jump_gate") -> GravityWellGround:
	# 等上一段切场及其延迟自动存档完成，再替换会话/进入新井（正常玩家操作不会同帧连续切两次）。
	await process_frame
	RpgSession.state = s
	RpgSession.set_process(false)
	check(RpgSession.enter_gravity_well(well_id, mode), "进入重力井 " + String(well_id))
	var ground: GravityWellGround = null
	for i in 16:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._well != null and ground._battle_host != null:
			break
	# 再等一帧让 _autosave_after_scene 这类 deferred 收尾完成。
	await process_frame
	check(ground != null and is_instance_valid(ground), "当前场景不是 GravityWellGround")
	return ground


func _check_entry_defense_pirates_station_and_no_direct_reward() -> void:
	var s: UniverseState = UniverseState.create_new()
	var d: RpgDefense = s.defense
	# 在未观测井建档一个 3 艘海盗团（持久防务舰 ID pirate_ship_1..3），同时把旧危险度调高验证不再按旧数量现刷。
	var crew: Dictionary = d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(crew.get("ok", false)), "防务海盗团建档")
	for danger in [1, 3, 7]:
		s.set_danger(&"shattered_rim", danger)
	var credits_before := s.credits
	check(s.accept_quest(&"quest_rim_pirates"), "接取碎星海盗悬赏")
	var rim_quest := s.quest_for(&"quest_rim_pirates")
	check(rim_quest != null and rim_quest.progress == 0, "悬赏任务初始进度为 0")
	var ground := await _enter_well(s, &"shattered_rim", &"jump_gate")
	var host: BattlefieldHost = ground._battle_host
	check(host != null and host.observed and host.layer == BattlefieldHost.Layer.L0 and not host.presentation_muted, "进井建立前景 L0 观察宿主")
	check(host.is_inline_world() and host.well_root.get_parent() == host._inline_parent, "前景宿主物理根在主视口世界")
	check(host.entities_root == ground._ships_root, "场景 Ships 根指向宿主实体根")
	check(ground._player != null and ground._player.get_parent() == host.entities_root, "玩家舰归属前景宿主")
	check(ground._player.use_player_pilot and is_instance_valid(ground._player), "玩家舰保留本地驾驶")
	check(host.roster == ground.combat_roster and host.projectile_pool == ground.projectile_pool, "场景复用宿主名册与弹池")
	# 站体/站炮仍是场景节点（传送门/标签可玩），但被前景宿主接纳并手工固定步。
	check(ground._station != null and host._stations.has(ground._station), "场景空间站已纳入宿主")
	check(not ground._station.is_in_group(&"obstacle"), "场景空间站不再留在全局 obstacle 组")
	var turret_count := 0
	for child in ground._station.get_children():
		if child is StationTurret:
			turret_count += 1
			check(host._turrets.is_empty() and host.roster.combatants.has(child), "站炮注册进宿主名册")
	check(turret_count > 0, "场景站含炮台")
	# 海盗只来自防务建档的实体，而不是旧危险度：数量与防务团舰船一致、持久键一致、team 1。
	var pirates := ground.get_pirates()
	var crew_ships: Array = d.org_ships(crew.org_id)
	check(pirates.size() == crew_ships.size() and pirates.size() >= 1, "进井实体化防务海盗应与防务团舰数一致：%d vs %d" % [pirates.size(), crew_ships.size()])
	var keys := {}
	for ship in pirates:
		keys[String(BattleScope.entity_id_of(ship))] = true
		check(ship.team_id == 1 and StringName(ship.get_meta(&"battle_role", &"")) == &"pirate", "海盗舰队伍/角色标记")
	for sid in crew_ships:
		check(keys.has(String(sid)), "防务海盗舰 %s 未实体化到战场：%s" % [String(sid), str(keys.keys())])
	# 观测镜像写入 RpgDefense.observers；船锚适配器统一桥接。
	check(d.observers.get(&"battlefield:shattered_rim", &"") == &"shattered_rim", "L0 观测井镜像到防务")
	check(host.defense_bridge != null and host.damage_gate.is_valid() and host.target_gate.is_valid(), "统一防务桥接已安装闸门")
	# 推进真实物理：站炮与海盗交火，归因事件来自本井炮台/海盗。
	# 统一桥接对象就是防务适配器本体（host.defense_bridge），统计/事件/幂等均归它所有。
	var bridge: Variant = host.defense_bridge
	var pirate_ships: Array = ground.get_pirates().duplicate()
	var ticks_before := host.step_count
	for i in 24:
		await physics_frame
	check(host.step_count > ticks_before, "场景物理帧推进前景宿主")
	var station_kills := 0
	for ship in pirate_ships:
		if not is_instance_valid(ship) or ship.is_dead:
			station_kills += 1
	check(station_kills >= 1, "站炮未在 24 步内独杀至少一艘海盗")
	check(s.credits == credits_before, "站炮独杀海盗不直接发信用点（%d -> %d）" % [credits_before, s.credits])
	check(s.quest_for(&"quest_rim_pirates").progress == 0, "站炮独杀海盗不记玩家任务战果：%d" % s.quest_for(&"quest_rim_pirates").progress)
	var turret_events := 0
	var pirate_events := 0
	for event in host.get_damage_events():
		if StringName(event["attacker_key"]).contains("/"):
			turret_events += 1
			check(StringName(event["source_kind"]) in [&"projectile", &"laser"], "站炮事件来源类型")
		if keys.has(String(event["attacker_key"])) and StringName(event["source_kind"]) in [&"projectile", &"laser", &"melee"]:
			pirate_events += 1
		check(StringName(event["well_id"]) == &"shattered_rim", "事件井标记")
	check(bridge != null and bridge.has_method(&"judge_hit") and int(bridge.total_events) > 0, "防务适配器消费真实战场事件：%s" % str(bridge.total_events if bridge != null and bridge.has_method(&"judge_hit") else "n/a"))
	check(turret_events > 0, "站炮真实开火并归因（事件 %d）" % turret_events)
	# 站炮真实击毁不直接发信用点；再补一艘玩家致命击毁验证真实受击归因与任务记账入口。
	check(s.credits == credits_before, "站炮击毁海盗不再由场景直接发信用点（%d -> %d）" % [credits_before, s.credits])
	var victim: Ship = host.spawn_ship(_Support.make_ship(1, Vector2(320, 60), "QuestPirate", null, _Support.make_loadout(50, 0.0), false),
		{"entity_id": &"quest_test_pirate", "role": &"pirate"})
	victim.died.connect(ground._on_pirate_died.bind(victim))
	var victim_id := victim.get_instance_id()
	CombatDamage.apply_to(victim, 999.0, CombatDamage.Type.KINETIC,
		BattleScope.make_source(&"projectile", ground._player, 0, {"attacker_key": &"player", "weapon": &"测试"}))
	await process_frame
	check(s.credits == credits_before, "玩家击毁海盗不再由场景直接发信用点（%d -> %d）" % [credits_before, s.credits])
	check(s.quest_for(&"quest_rim_pirates").progress == 1, "玩家亲自致命击毁后才记任务战果：%d" % s.quest_for(&"quest_rim_pirates").progress)
	var lethal_player := false
	for event in host.get_damage_events():
		if int(event["target_id"]) == victim_id and bool(event["lethal"]) \
				and StringName(event["attacker_key"]) == &"player":
			lethal_player = true
	check(lethal_player, "玩家致命击毁写入真实归因事件")
	check(host.damage_event_count() > 0 and host.last_event_seq() >= host.damage_event_count(), "归因事件序号有效")
	# 离开场景：观察者移出、玩家舰撤离本井，旧井进入 L1 继续由服务推进。
	var leaving_observer_id: StringName = ground._observer_id
	RpgSession.enter_gravity_well(&"qiming_hub", &"jump_gate")
	for i in 5:
		await process_frame
	check(not host.subscribers.has(leaving_observer_id), "离场后观察者从宿主移除")
	check(host.layer == BattlefieldHost.Layer.L1, "离场后进入 L1，实际 %s" % host.layer_name())
	check(host.ship_count() <= 6 and not _host_has_key(host, &"player"), "玩家舰随离场撤离旧井，不留幽灵舰")


func _host_has_key(host: BattlefieldHost, key: StringName) -> bool:
	for ship in host.ships():
		if is_instance_valid(ship) and BattleScope.entity_id_of(ship) == key:
			return true
	return false


func _check_quick_reentry_continuity() -> void:
	var s: UniverseState = UniverseState.create_new()
	var credits_before := s.credits
	var ground := await _enter_well(s, &"qiming_hub", &"undock")
	var host: BattlefieldHost = ground._battle_host
	var service = ground._battle_service
	check(host != null and service != null, "进井取得前景宿主与服务")
	var host_id := host.get_instance_id()
	var patrol: Ship = null
	for ship in host.ships():
		if StringName(ship.get_meta(&"battle_role", &"")) == &"patrol":
			patrol = ship
			break
	check(patrol != null, "找到常驻巡逻舰")
	if patrol == null or host == null:
		return
	var pilot: NpcPilot = patrol.get_node_or_null("Pilot") as NpcPilot
	check(pilot != null and pilot.active_decision_backend() == "native", "巡逻舰使用原生 NPC 决策")
	var pilot_id := pilot.get_instance_id()
	var controller_id := pilot._native_controller.get_instance_id()
	var created_before: int = NpcPilot.native_created
	# 人为让巡逻舰进入交战状态并产生一次真实受击/弹药变化，再离井 5 秒折返。
	patrol.hp = 333
	patrol.shield = 41.0
	patrol.weapon_slots[0].weapon.ammo = 17
	patrol.weapon_slots[0].weapon.cooldown_left = 0.35
	var old_player_id := ground._player.get_instance_id()
	ground._player.position = Vector2(-200, 120)
	ground._player.hp = 611
	ground._player.shield = 55.0
	ground._player.weapon_slots[0].weapon.ammo = 23
	ground._player.weapon_slots[0].weapon.cooldown_left = 0.25
	# 玩家射出一枚在途动能弹（固定方向），离场后它应继续飞行/命中。
	var toward := Vector2.RIGHT
	var pool: ProjectilePool = host.projectile_pool
	pool.spawn_kinetic(ground._player.global_position, toward, 0, 30, Color.WHITE, 600, 1, ground._player,
		BattleScope.make_source(&"projectile", ground._player, 0, {"attacker_key": &"player", "attack_serial": 1}))
	check(pool.kinetic_count() >= 1, "离场前存在在途动能弹")
	var pos_before_leave := patrol.position
	var vel_before_leave := patrol.velocity
	var steps_before_leave := host.step_count
	var tick_before_leave := host.world_tick
	# 对齐会话时钟到当前宿主步（测试停用了 RpgSession._process，正常游戏由它推进同一权威时钟）。
	if tick_before_leave > s.absolute_tick():
		s.advance_time(float(tick_before_leave - s.absolute_tick()) / 60.0)
		await physics_frame
	tick_before_leave = host.world_tick
	steps_before_leave = host.step_count
	# 切换到另一口井：旧井宿主收回自己的 SubViewport 后台继续，玩家舰撤出旧井。
	# 正常切场由输入/空闲回调触发；测试从物理帧恢复后先回到空闲帧再切，避免延迟自动存档撞上未发布的 current_scene。
	await process_frame
	RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate")
	for i in 5:
		await process_frame
	var other_ground := current_scene as GravityWellGround
	check(other_ground != null and other_ground._battle_host != host, "新井使用另一前景宿主")
	check(host.layer == BattlefieldHost.Layer.L1 and not host.is_inline_world(), "旧井 L1 后台收回 SubViewport")
	check(not _host_has_key(host, &"player"), "旧井不再保留玩家舰实例")
	# 离开 5 秒：手动推进会话权威时钟 300 步，服务驱动旧井后台继续 60Hz。
	s.advance_time(5.0)
	for i in 4:
		await physics_frame
	check(host.world_tick >= tick_before_leave + 298, "离井 5 秒旧井应推进约 300 步：%d -> %d" % [tick_before_leave, host.world_tick])
	check(host.step_count >= steps_before_leave + 298, "旧井 step_count 连续推进：%d -> %d" % [steps_before_leave, host.step_count])
	var patrol_id := patrol.get_instance_id()
	check(is_instance_valid(patrol) and patrol.get_instance_id() == patrol_id, "巡逻舰未被重建")
	check(patrol.position.is_finite() and patrol.position.distance_to(pos_before_leave) <= 2500.0, "旧井 NPC 位置连续且未瞬移：%s -> %s" % [str(pos_before_leave), str(patrol.position)])
	check(pilot._native_controller.get_instance_id() == controller_id, "旧井 NPC 原生控制器未重建")
	check(NpcPilot.native_created == created_before, "后台 L1 未新建 NpcController")
	check(patrol.weapon_slots[0].weapon.ammo < patrol.weapon_slots[0].weapon.max_ammo, "旧井 NPC 弹药未被重置回满：%d/%d" % [patrol.weapon_slots[0].weapon.ammo, patrol.weapon_slots[0].weapon.max_ammo])
	check(patrol.weapon_slots[0].weapon.cooldown_left <= 0.3501, "旧井 NPC 冷却未被重置增大：%.3f" % patrol.weapon_slots[0].weapon.cooldown_left)
	var patrol_hp_before_return := patrol.hp
	var patrol_ammo_before_return := patrol.weapon_slots[0].weapon.ammo
	var patrol_cd_before_return := patrol.weapon_slots[0].weapon.cooldown_left
	var patrol_pos_before_return := patrol.position
	var patrol_vel_before_return := patrol.velocity
	# 5 秒内折返原井（同一会话）：同一宿主实例提升回前景，L0 取消回收。
	await process_frame
	check(RpgSession.enter_gravity_well(&"qiming_hub", &"jump_gate"), "5 秒后折返原井")
	for i in 6:
		await process_frame
	var return_ground := current_scene as GravityWellGround
	check(return_ground != null and return_ground._battle_host == host, "折返复用同一宿主实例")
	check(host.get_instance_id() == host_id, "折返宿主实例 ID 不变")
	check(host.layer == BattlefieldHost.Layer.L0 and host.observed and not host.presentation_muted, "折返回到 L0 并恢复表现")
	check(host.is_inline_world(), "折返宿主重新提升到主视口世界")
	check(host.l1_remaining_steps() == 0, "折返取消 L1 回收计时")
	# 巡逻舰仍是同一实例，位置/速度/护盾/弹药/冷却连续（不重新初始化）。
	check(is_instance_valid(patrol) and patrol.get_instance_id() == patrol_id, "折返后巡逻舰仍是同一实例")
	check(patrol.position.distance_to(patrol_pos_before_return) < 40.0, "折返后 NPC 位置连续")
	check(patrol.velocity.distance_to(patrol_vel_before_return) < 30.0, "折返后 NPC 速度连续")
	check(NpcPilot.native_created == created_before, "折返未重建 NpcController")
	check(patrol.weapon_slots[0].weapon.ammo < patrol.weapon_slots[0].weapon.max_ammo, "折返后弹药未重置回满：%d/%d" % [patrol.weapon_slots[0].weapon.ammo, patrol.weapon_slots[0].weapon.max_ammo])
	check(patrol.hp <= patrol_hp_before_return or patrol.hp == 333, "折返后巡逻舰 HP 延续")
	check(return_ground._player != null and return_ground._player.get_parent() == host.entities_root, "折返后玩家舰归属同一前景宿主")
	check(return_ground._player.get_instance_id() != old_player_id, "折返玩家舰按入口在新宿主内重建，旧实例已随离场移除")
	check(s.credits == credits_before, "防务/巡逻未直接发放信用点")
	check(RpgSession.state == s, "会话状态保持")


func _check_save_load_active_battle() -> void:
	var s: UniverseState = UniverseState.create_new()
	var ground := await _enter_well(s, &"qiming_hub", &"undock")
	var host: BattlefieldHost = ground._battle_host
	check(host != null, "存读档前取得前景宿主")
	if host == null:
		return
	# 设置玩家与巡逻舰非默认状态、位置、弹药、冷却与护盾，并放入在途动能弹与导弹记录。
	var player := ground._player
	player.position = Vector2(-123.0, 87.0)
	player.velocity = Vector2(12.0, -7.0)
	player.rotation = 0.35
	player.hp = 377
	player.shield = 64.0
	player._since_last_hit = 1.25
	player.weapon_slots[0].weapon.ammo = 11
	player.weapon_slots[0].weapon.cooldown_left = 0.4
	player.weapon_slots[0].weapon.can_fire = false
	var patrol: Ship = null
	for ship in host.ships():
		if StringName(ship.get_meta(&"battle_role", &"")) == &"patrol":
			patrol = ship
			break
	check(patrol != null, "存读档前找到巡逻舰")
	var patrol_key := BattleScope.entity_id_of(patrol) if patrol != null else &""
	if patrol != null:
		patrol.position = Vector2(210.0, -140.0)
		patrol.velocity = Vector2(-9.0, 4.0)
		patrol.hp = 289
		patrol.shield = 23.5
		patrol.weapon_slots[0].weapon.ammo = 13
		patrol.weapon_slots[0].weapon.cooldown_left = 0.3
	# 在途动能弹与在途导弹记录（头/尾导弹对照由 battlefield_missile_checkpoint_check 覆盖）。
	var shot_origin := Vector2(-50.0, 40.0)
	host.projectile_pool.spawn_kinetic(shot_origin, Vector2.RIGHT, 0, 30, Color.WHITE, 600, 1, player,
		BattleScope.make_source(&"projectile", player, 0, {"attacker_key": &"player", "attack_serial": 2}))
	host.missile_batch.battle_launch_volley(shot_origin, Vector2.RIGHT * 420.0, player, patrol, 51.0, 0, 30, 3)
	host.missile_batch.battle_note_volley_source(1, BattleScope.make_source(&"missile", player, 0, {"attacker_key": &"player"}), 0, 30, 3)
	var host_id_before := host.get_instance_id()
	# 在保存同一帧直接抓取宿主检查点作为期望值（save_game 内部同步调用 capture_save_position）。
	var expected_snapshot: Dictionary = host.snapshot_state()
	var expected_player := {"position": player.position, "velocity": player.velocity, "hp": player.hp,
		"shield": player.shield, "ammo": player.weapon_slots[0].weapon.ammo, "cooldown": player.weapon_slots[0].weapon.cooldown_left}
	var expected_patrol := {"position": patrol.position, "velocity": patrol.velocity, "hp": patrol.hp,
		"shield": patrol.shield, "ammo": patrol.weapon_slots[0].weapon.ammo, "cooldown": patrol.weapon_slots[0].weapon.cooldown_left}
	var capture := ground.capture_save_position()
	check(capture.get("battle") is Dictionary and (capture["battle"]["missiles"]["missiles"] as Array).size() == 6,
		"capture_save_position 携带含在途导弹的战场检查点")
	var saved_result: Dictionary = RpgSession.save_game(SAVE_PATH)
	check(saved_result.get("ok", false), "活动战场存档写入成功：" + String(saved_result.get("reason", "")))
	var tick_before := int(expected_snapshot["world_tick"])
	var step_before := int(expected_snapshot["step_count"])
	var event_seq_before := int(expected_snapshot["event_seq"])
	# 读档到新会话/新场景。
	var loaded: Dictionary = RpgSession.continue_saved_game(SAVE_PATH)
	check(bool(loaded.get("ok", false)), "活动战场读档成功：" + String(loaded.get("reason", "")))
	for i in 6:
		await process_frame
	var s2 := RpgSession.state
	var ground2 := current_scene as GravityWellGround
	check(s2 != null and s2 != s and ground2 != null, "读档生成新会话与新场景")
	if ground2 == null or s2 == null:
		return
	var host2: BattlefieldHost = ground2._battle_host
	check(host2 != null and host2.get_instance_id() != host_id_before, "读档建立新的活动战场宿主")
	# 读档后新场景已运行若干帧：用“保存步 + 读档后推进步数”核对连续推进与状态恢复，而不是要求仍停在保存瞬间。
	var elapsed_ticks := host2.world_tick - tick_before
	check(elapsed_ticks >= 0 and elapsed_ticks <= 30, "读档后宿主从保存步继续推进：保存 %d，读档后 %d（+%d）" % [tick_before, host2.world_tick, elapsed_ticks])
	check(host2.step_count - step_before == elapsed_ticks, "读档后 step_count 与绝对步同步续增：%d vs %d" % [host2.step_count - step_before, elapsed_ticks])
	check(host2.last_event_seq() >= event_seq_before, "读档恢复归因序号且不回退：%d >= %d" % [host2.last_event_seq(), event_seq_before])
	var player2 := ground2._player
	var drift_bound := 1.0 + 0.25 * float(elapsed_ticks)
	check(player2.position.distance_to(expected_player.position) <= drift_bound, "读档恢复玩家位置并连续漂移：%s vs %s (+%d 步)" % [str(player2.position), str(expected_player.position), elapsed_ticks])
	var vel_bound := 0.5 + 0.4 * float(elapsed_ticks)
	check(player2.velocity.distance_to(expected_player.velocity) <= vel_bound, "读档恢复玩家速度（阻尼连续）：%s vs %s，容差 %.2f" % [str(player2.velocity), str(expected_player.velocity), vel_bound])
	check(absf(player2.rotation - 0.35) < 0.01, "读档恢复玩家朝向")
	check(player2.hp == 377 and absf(player2.shield - 64.0) < 0.05, "读档恢复玩家船体/护盾：%d/%.1f" % [player2.hp, player2.shield])
	check(absf(player2._since_last_hit - (1.25 + float(elapsed_ticks) / 60.0)) < 0.08, "读档恢复受击计时并随步数延续：%.2f" % player2._since_last_hit)
	var cd_expected := maxf(0.0, 0.4 - float(elapsed_ticks) / 60.0)
	check(player2.weapon_slots[0].weapon.ammo >= 11 and player2.weapon_slots[0].weapon.ammo <= 12, "读档恢复玩家弹药并允许回复余量：%d" % player2.weapon_slots[0].weapon.ammo)
	check(absf(player2.weapon_slots[0].weapon.cooldown_left - cd_expected) < 0.05, "读档恢复玩家冷却并随步数递减：%.3f vs %.3f" % [player2.weapon_slots[0].weapon.cooldown_left, cd_expected])
	var patrol2: Ship = null
	for ship in host2.ships():
		if BattleScope.entity_id_of(ship) == patrol_key:
			patrol2 = ship
			break
	check(patrol2 != null, "读档按持久键恢复巡逻舰状态")
	if patrol2 != null and patrol != null:
		var npc_pos_bound := 1.0 + 8.0 * float(elapsed_ticks)
		var npc_vel_bound := 0.5 + 5.0 * float(elapsed_ticks)
		check(patrol2.position.distance_to(expected_patrol.position) <= npc_pos_bound and patrol2.velocity.distance_to(expected_patrol.velocity) <= npc_vel_bound, "读档恢复巡逻舰位置/速度并连续演化：位置差 %.2f/容差 %.1f，速度差 %.2f/容差 %.1f" % [patrol2.position.distance_to(expected_patrol.position), npc_pos_bound, patrol2.velocity.distance_to(expected_patrol.velocity), npc_vel_bound])
		check(patrol2.hp == int(expected_patrol.hp) and patrol2.shield >= float(expected_patrol.shield) - 0.05 and patrol2.shield <= float(expected_patrol.shield) + 1.5 * float(elapsed_ticks) + 0.5, "读档恢复巡逻舰 HP/护盾并连续回复：%d/%.1f" % [patrol2.hp, patrol2.shield])
		check(patrol2.weapon_slots[0].weapon.ammo >= int(expected_patrol.ammo) - 1 and patrol2.weapon_slots[0].weapon.ammo < patrol2.weapon_slots[0].weapon.max_ammo, "读档恢复巡逻舰弹药未重置回满：%d" % patrol2.weapon_slots[0].weapon.ammo)
		check(patrol2.weapon_slots[0].weapon.cooldown_left <= float(expected_patrol.cooldown) + 0.05, "读档恢复巡逻舰冷却未重置为满冷却：%.3f" % patrol2.weapon_slots[0].weapon.cooldown_left)
	check(host2.projectile_pool.kinetic_count() >= 1, "读档恢复在途动能弹：%d" % host2.projectile_pool.kinetic_count())
	check(int(host2.missile_batch.live_count_total()) == 6, "读档恢复在途导弹：%d" % int(host2.missile_batch.live_count_total()))
	# 读档后继续推进：飞行物真实前进，旧宿主不再被前景驱动。
	await physics_frame
	await physics_frame
	check(host2.world_tick > tick_before or host2.projectile_pool.kinetic_count() > 0, "读档后战场继续推进")
	check(not host2.is_inline_world() or host2.well_root.get_parent() == host2._inline_parent, "新宿主前景连接有效")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))


## 正常入口多轮折返、未观测回收（L1 到期→L3 休眠）、重新接管，并记录宿主数量/事件/内存基线。
func _check_multi_round_fold_reclaim_and_baseline() -> void:
	var s: UniverseState = UniverseState.create_new()
	var ground := await _enter_well(s, &"qiming_hub", &"undock")
	var host: BattlefieldHost = ground._battle_host
	var service = ground._battle_service
	check(host != null and service != null, "多轮折返前取得前景宿主")
	if host == null:
		return
	var host_id := host.get_instance_id()
	check(service.host_count() == 1, "首井宿主数应为 1，实际 %d" % service.host_count())
	# 测试停用了 RpgSession._process：先把会话时钟对齐到宿主当前步（正常游戏由 RpgSession 每帧推进同一权威时钟）。
	if host.world_tick > s.absolute_tick():
		s.advance_time(float(host.world_tick - s.absolute_tick()) / 60.0)
		for i in 2:
			await physics_frame
		await process_frame
	var events_start := host.last_event_seq()
	var memory_before := OS.get_static_memory_usage()
	var round_ticks: Array[int] = []
	var round_events: Array[int] = []
	for round_index in 4:
		# 隔离场景测试停用了 RpgSession 时钟：每轮先把权威时钟对齐到宿主/服务当前步，避免本地兜底步造成时钟漂移。
		var aligned_tick := maxi(host.world_tick, int(service.now_tick))
		if aligned_tick > s.absolute_tick():
			s.advance_time(float(aligned_tick - s.absolute_tick()) / 60.0)
		var tick_before := host.world_tick
		# 离井去另一口井：旧井转 L1 后台并收回自己的 SubViewport。
		await process_frame
		check(RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate"), "第 %d 轮离井" % round_index)
		for i in 8:
			await process_frame
		var other := current_scene as GravityWellGround
		check(other != null and other._battle_host != host, "第 %d 轮另一口井使用另一宿主" % round_index)
		check(host.layer == BattlefieldHost.Layer.L1 and not host.is_inline_world() and host.presentation_muted,
			"第 %d 轮离井后进入 L1 静音后台" % round_index)
		check(not host.subscribers.has(ground._observer_id) if is_instance_valid(ground) else true, "离井后旧场景观察者移除")
		# 离开 2 秒：会话权威时钟推进 120 步，旧井后台继续（同步世界推进后立即采样，避免夹具物理兜底步混入）。
		s.advance_time(2.0)
		var tick_after_leave := host.world_tick
		for i in 3:
			await physics_frame
		check(tick_after_leave >= tick_before + 118, "第 %d 轮离井 2 秒旧井应推进约 120 步：%d -> %d" % [round_index, tick_before, tick_after_leave])
		# 折返原井：同一宿主提升回前景 L0，观察者/表现恢复，订阅只保留当前场景一个。
		await process_frame
		check(RpgSession.enter_gravity_well(&"qiming_hub", &"jump_gate"), "第 %d 轮折返原井" % round_index)
		for i in 8:
			await process_frame
		var back := current_scene as GravityWellGround
		check(back != null and back._battle_host == host and host.get_instance_id() == host_id, "第 %d 轮折返复用同一宿主实例" % round_index)
		check(host.layer == BattlefieldHost.Layer.L0 and host.observed and not host.presentation_muted and host.is_inline_world(),
			"第 %d 轮折返恢复前景 L0" % round_index)
		check(host.subscriber_count() == 1, "第 %d 轮折返后订阅数应为 1，实际 %d" % [round_index, host.subscriber_count()])
		check(service.host_count() == 2, "第 %d 轮宿主数应稳定为 2（每访问井一个），实际 %d" % [round_index, service.host_count()])
		check(host.last_event_seq() >= events_start, "第 %d 轮事件序号不回退" % round_index)
		round_ticks.append(host.world_tick)
		round_events.append(host.last_event_seq())
	# 未观测回收：离井后按 5 秒一段推进时钟，L1 保留 1800 步到期且连续安全 600 步→L3 休眠。
	await process_frame
	check(RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate"), "进入未观测回收阶段")
	for i in 8:
		await process_frame
	check(host.layer == BattlefieldHost.Layer.L1, "回收阶段起点为 L1")
	var reclaim_chunk := -1
	for chunk in 10:
		s.advance_time(5.0)
		for i in 3:
			await physics_frame
		if host.layer == BattlefieldHost.Layer.L3:
			reclaim_chunk = chunk + 1
			break
	check(host.layer == BattlefieldHost.Layer.L3 and reclaim_chunk > 0, "未观测井 L1 到期且安全后回收为 L3 休眠（第 %d 段）" % reclaim_chunk)
	check(reclaim_chunk >= 5 and reclaim_chunk <= 7, "L1 保留 1800 步约 6 段 5 秒后回收，实际 %d 段" % reclaim_chunk)
	check(host.l1_remaining_steps() == 0 and host.safe_steps >= 600, "L3 休眠时 L1 计时清零且安全步 >=600")
	var frozen_tick := host.world_tick
	s.advance_time(5.0)
	for i in 3:
		await physics_frame
	check(host.world_tick == frozen_tick, "L3 休眠后时钟继续走但物理宿主不再推进：%d vs %d" % [host.world_tick, frozen_tick])
	check(not host.advance_to(frozen_tick + 1), "L3 休眠宿主拒绝直接推进")
	check(service.host_count() == 2, "未观测回收不新建/泄漏宿主：%d" % service.host_count())
	# 重新进入已回收井：同一宿主被唤醒回 L0，玩家舰重建并恢复推进。
	await process_frame
	check(RpgSession.enter_gravity_well(&"qiming_hub", &"jump_gate"), "重新进入已回收井")
	for i in 8:
		await process_frame
	var resumed := current_scene as GravityWellGround
	check(resumed != null and resumed._battle_host == host and host.layer == BattlefieldHost.Layer.L0 and host.observed,
		"已回收井重新进入时同一宿主唤醒回 L0")
	check(resumed._player != null and resumed._player.get_parent() == host.entities_root, "已回收井重新进入后玩家舰归属该宿主")
	var resume_tick := host.world_tick
	s.advance_time(1.0)
	for i in 3:
		await physics_frame
	check(host.world_tick > resume_tick, "唤醒后宿主恢复推进：%d -> %d" % [resume_tick, host.world_tick])
	check(service.host_count() == 2, "完整多轮折返后宿主数仍为 2，实际 %d" % service.host_count())
	var memory_after := OS.get_static_memory_usage()
	var memory_delta := memory_after - memory_before
	var events_end := host.last_event_seq()
	check(memory_delta < 64 * 1024 * 1024, "多轮折返/回收后静态内存增量受控：%.2f MB" % (float(memory_delta) / 1048576.0))
	check(events_end >= events_start, "全程事件序号单调：%d -> %d" % [events_start, events_end])
	check(_count_foreground_hosts() == 1, "前景根只保留当前井 1 个物理根，实际 %d" % _count_foreground_hosts())
	print("battlefield_ground_integration: fold rounds=4 round_ticks=%s round_events=%s hosts=%d foreground_hosts=%d events=%d->%d reclaimed_chunk=%d reclaim_tick=%d memory_before=%.2fMB memory_after=%.2fMB delta=%.2fMB" % [
		str(round_ticks), str(round_events), service.host_count(), _count_foreground_hosts(), events_start, events_end,
		reclaim_chunk, frozen_tick, float(memory_before) / 1048576.0, float(memory_after) / 1048576.0, float(memory_delta) / 1048576.0])


func _count_foreground_hosts() -> int:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return 0
	var root_node := (loop as SceneTree).root
	var fg := root_node.get_node_or_null("RpgBattleForeground")
	return fg.get_child_count() if fg != null else 0
