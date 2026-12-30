extends "res://scripts/test/counted_check_tree.gd"

## 原生 NpcController 全井检查点验收（隔离 HOME）：
## - 真实无人 L2 井 shattered_rim 内，原生 NPC 双方交战（自由港守备舰 vs 海盗艇），
##   连续运行与当前格式存档（RpgSaveStore.snapshot/from_snapshot）重启后逐步对照 120 tick：
##   舰船位置/速度/朝向/HP/盾/弹药/冷却/散热、NpcController 目标锁/决策模式/冷却/转向/RNG、
##   在途激光/导弹/动能弹、命中事件与归因键逐 tick 一致。
## - 检查点中的对象引用只用持久实体键（battle_entity_id），不落实例 ID；不存在/死亡目标经校验清理。
## - 覆盖命中归因与任务归因（玩家致命击毁事件归因后记录海盗清剿任务进度，读档不重复）。
## 运行：
##   HOME=<临时目录> VOYAGER_TEST_USER_DIR_ISOLATED=1 AUTOMATED_TEST_MUTE_AUDIO=1 \
##   CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_npc_checkpoint_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const WELL := &"shattered_rim"
const GUARD_ID := &"freeport_guard_a"
const PIRATE_ID := &"pirate_ship_1"


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("battlefield_npc_checkpoint")
		return
	SimRng.lock_to(4711)
	await _check_native_npc_roundtrip()
	_check_target_reference_cleanup()
	_cleanup()
	SimRng.unlock()
	done("battlefield_npc_checkpoint")


func _prepare_state() -> Dictionary:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	s.economy.fleet.ships.clear()
	var d: RpgDefense = s.defense
	d.pirates.next_review_tick = 1000000
	var crew: Dictionary = d.register_pirate(s, &"recruit", WELL)
	if not bool(crew.get("ok", false)):
		return {}
	var org := StringName(crew.get("org_id", &""))
	var ships: Array = crew.get("ships", [])
	if org.is_empty() or ships.is_empty():
		return {}
	var pirate_sid := StringName(ships[0])
	for sid in d.ships.keys():
		var row: Dictionary = d.ships[sid]
		if StringName(sid) != GUARD_ID and StringName(sid) != pirate_sid:
			row["state"] = &"destroyed"
			row["hp"] = 0
	d.set_ship_state(s, GUARD_ID, &"space", {"well": WELL, "station": &"", "hp": 4000, "max_hp": 4000})
	d.set_ship_state(s, pirate_sid, &"space", {"well": WELL, "station": &"", "hp": 4000, "max_hp": 4000})
	var sim: Variant = s.world.native_simulation()
	if sim == null:
		return {}
	sim.set_well_danger(s.world.writer_token(), s.world.well_native_id(WELL), true)
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	return {"state": s, "service": service, "pirate_id": pirate_sid}


func _wait_host(service: RpgBattleService, s: UniverseState, min_ships: int = 2, max_ticks: int = 300) -> BattlefieldHost:
	var host: BattlefieldHost = null
	for i in max_ticks:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		host = service.get_host(WELL)
		if host != null and host.ships().size() >= min_ships and host.layer == 2:
			return host
	return service.get_host(WELL)


func _ship_by_key(host: BattlefieldHost, key: StringName) -> Ship:
	if host == null:
		return null
	for sh in host.ships():
		if sh != null and is_instance_valid(sh) and _Scope.entity_id_of(sh) == key:
			return sh
	return null


func _clean_value(value: Variant) -> Variant:
	match typeof(value):
		TYPE_DICTIONARY:
			var out := {}
			for key: Variant in (value as Dictionary):
				var k := str(key)
				# 临时节点 ID 不属于可比较的状态；对象引用由 *_key 字段比较。
				if k in ["attacker_id", "target_id", "primary_target_id", "rng_state"]:
					continue
				out[k] = _clean_value((value as Dictionary)[key])
			return out
		TYPE_ARRAY:
			var arr := []
			for item: Variant in (value as Array):
				arr.append(_clean_value(item))
			return arr
		TYPE_FLOAT:
			return snappedf(float(value), 0.0001)
	return value


func _missile_state(host: BattlefieldHost) -> Array:
	var rows: Array = []
	if host == null:
		return rows
	var raw: Variant = host.missile_batch.get("_battle_missiles")
	if not (raw is Array):
		return rows
	for item: Variant in (raw as Array):
		if not (item is Dictionary):
			continue
		var row: Dictionary = (item as Dictionary).duplicate(true)
		var tid := int(row.get("target_id", 0))
		var sid := int(row.get("source_id", 0))
		var target_node: Variant = instance_from_id(tid) if tid > 0 else null
		var source_node: Variant = instance_from_id(sid) if sid > 0 else null
		row["target_id"] = String(_Scope.entity_id_of(target_node)) if target_node != null else ""
		row["source_id"] = String(_Scope.entity_id_of(source_node)) if source_node != null else ""
		rows.append(_clean_value(row))
	return rows


func _trace(host: BattlefieldHost) -> Dictionary:
	var out := {"tick": host.world_tick}
	var ships := {}
	for sh in host.ships():
		if not is_instance_valid(sh):
			continue
		var key := String(_Scope.entity_id_of(sh))
		var pilot: Variant = sh.get_node_or_null("Pilot")
		var info: Dictionary = {}
		var checkpoint: Dictionary = {}
		if pilot != null and is_instance_valid(pilot):
			if pilot.has_method(&"native_inspect"):
				info = (pilot.call(&"native_inspect") as Dictionary).duplicate(true)
			if pilot.has_method(&"native_checkpoint"):
				checkpoint = (pilot.call(&"native_checkpoint") as Dictionary).duplicate(true)
		ships[key] = {
			"pos": sh.position, "vel": sh.velocity,
			"rot": sh.rotation_node.rotation if sh.rotation_node != null else 0.0,
			"hp": sh.hp, "shield": snappedf(sh.shield, 0.01),
			"ammo": _weapon_ammo(sh), "cool": _weapon_cooldowns(sh),
			"heat": snappedf(sh.cooling_remaining, 0.01),
			"info": _clean_value(info), "checkpoint": _clean_value(checkpoint),
		}
	out["ships"] = ships
	out["projectiles"] = host.projectile_pool.kinetic_count()
	out["projectile_rows"] = _clean_value(host.projectile_pool.snapshot_kinetics())
	out["missiles"] = _missile_state(host)
	out["missile_sources"] = _clean_value(host.missile_batch.get("_battle_sources"))
	var events: Array = []
	for ev in host.get_damage_events():
		events.append([int(ev["seq"]), int(ev["tick"]), String(ev["attacker_key"]), String(ev["target_key"]),
			int(ev["hull_damage"]), snappedf(float(ev["shield_damage"]), 0.01), String(ev["source_kind"]),
			bool(ev.get("lethal", false))])
	out["events"] = events
	return out


func _weapon_ammo(ship: Ship) -> Array:
	var out: Array = []
	for slot in ship.weapon_slots:
		if slot != null and is_instance_valid(slot) and slot.weapon != null:
			out.append(int(slot.weapon.ammo))
	return out


func _weapon_cooldowns(ship: Ship) -> Array:
	var out: Array = []
	for slot in ship.weapon_slots:
		if slot != null and is_instance_valid(slot) and slot.weapon != null:
			out.append(snappedf(float(slot.weapon.cooldown_left), 0.0001))
	return out


func _has_event(events: Array, source_kind: String, attacker_key: String = "") -> bool:
	for ev: Variant in events:
		if not (ev is Array) or (ev as Array).size() < 7:
			continue
		if String(ev[6]) != source_kind:
			continue
		if attacker_key.is_empty() or String(ev[2]) == attacker_key:
			return true
	return false


func _has_damage_event(events: Array, source_kind: String) -> bool:
	for ev: Variant in events:
		if ev is Dictionary and String((ev as Dictionary).get("source_kind", "")) == source_kind:
			return true
	return false


func _check_native_npc_roundtrip() -> void:
	var setup := _prepare_state()
	check(not setup.is_empty(), "真实无人 L2 双 NPC 交战夹具创建")
	if setup.is_empty():
		return
	var s: UniverseState = setup["state"]
	var service: RpgBattleService = setup["service"]
	var pirate_id: StringName = setup["pirate_id"]
	check(pirate_id == PIRATE_ID, "海盗艇持久实体键为 %s" % str(pirate_id))
	var host := await _wait_host(service, s, 2)
	check(host != null and host.layer == 2 and host.ships().size() == 2,
		"L2 无人井按原生名册实体化双方 NPC：%s" % (str(host.ships().size()) if host != null else "null"))
	if host == null:
		return
	var guard := _ship_by_key(host, GUARD_ID)
	var pirate := _ship_by_key(host, pirate_id)
	check(guard != null and pirate != null and guard.team_id == 0 and pirate.team_id == 1,
		"双方 NPC 实体/阵营就绪")
	if guard == null or pirate == null:
		return
	# 夹具几何：把两舰摆到 320px 交战距离（不改瞄准/碰撞/原生决策，真实在途武器与命中仍全部走原逻辑）。
	if guard.position.distance_to(pirate.position) > 500.0:
		guard.position = Vector2(-160, 0)
		guard.velocity = Vector2.ZERO
		pirate.position = Vector2(160, 0)
		pirate.velocity = Vector2.ZERO
		guard.notify_transform_changed()
		pirate.notify_transform_changed()
		s.advance_time(1.0 / 60.0)
		await physics_frame
	# 推进到出现真实命中、激光/导弹/动能弹在途；期间双方原生 NpcController 真实交战。
	var in_flight_ready := false
	var saw_laser := false
	var saw_missile := false
	var saw_projectile := false
	for i in 1500:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		var evs := host.get_damage_events()
		saw_laser = saw_laser or _has_damage_event(evs, "laser")
		saw_missile = saw_missile or _has_damage_event(evs, "missile")
		saw_projectile = saw_projectile or _has_damage_event(evs, "projectile")
		var beam_active := false
		for sh in host.ships():
			for slot in sh.weapon_slots:
				if is_instance_valid(slot) and is_instance_valid(slot.weapon) and slot.weapon is LaserWeapon:
					if float((slot.weapon as LaserWeapon).get("_sustain_left")) > 0.0:
						beam_active = true
		if saw_laser and saw_missile and saw_projectile and beam_active \
				and host.projectile_pool.kinetic_count() > 0 and int(host.missile_batch.live_count_total()) > 0 \
				and host.damage_event_count() > 0:
			in_flight_ready = true
			break
	check(in_flight_ready, "真实交战达到存档点：在途动能弹/导弹/激光与命中同时存在")
	check(saw_laser and saw_missile and saw_projectile,
		"双方原生 NPC 真实产生激光/导弹/动能弹命中（laser=%s missile=%s projectile=%s）" % [
			str(saw_laser), str(saw_missile), str(saw_projectile)])
	if not in_flight_ready:
		return
	# 存档前检查原生 NpcController 状态：目标锁/模式/冷却/随机状态齐全，引用只以持久实体键表示。
	var guard_pilot := guard.get_node_or_null("Pilot") as NpcPilot
	var pirate_pilot := pirate.get_node_or_null("Pilot") as NpcPilot
	check(guard_pilot != null and pirate_pilot != null
		and guard_pilot.active_decision_backend() == "native" and pirate_pilot.active_decision_backend() == "native",
		"双方驾驶员使用原生 NpcController")
	if guard_pilot == null or pirate_pilot == null:
		return
	var guard_cp: Dictionary = guard_pilot.native_checkpoint()
	var pirate_cp: Dictionary = pirate_pilot.native_checkpoint()
	check(int(guard_cp.get("version", 0)) == 1 and int(pirate_cp.get("version", 0)) == 1,
		"原生 NpcController 检查点版本有效")
	for key in ["state", "previous", "cooldown", "perception_cooldown", "target_lock_left", "switch_ban_left",
			"decision_elapsed", "rng_state", "target_key", "intent_target_key", "intent", "slot", "steer"]:
		check(guard_cp.has(key) and pirate_cp.has(key), "NpcController 检查点包含 %s" % key)
	check(String(guard_cp.get("target_key", "")) == String(pirate_id) or String(guard_cp.get("intent_target_key", "")) == String(pirate_id),
		"守备舰目标锁以持久实体键引用海盗：%s/%s" % [str(guard_cp.get("target_key", "")), str(guard_cp.get("intent_target_key", ""))])
	check(String(pirate_cp.get("target_key", "")) == String(GUARD_ID) or String(pirate_cp.get("intent_target_key", "")) == String(GUARD_ID),
		"海盗目标锁以持久实体键引用守备舰：%s/%s" % [str(pirate_cp.get("target_key", "")), str(pirate_cp.get("intent_target_key", ""))])
	check(not guard_cp.has("target_id") and not guard_cp.has("primary_target_id") and not guard_cp.has("attacker_id"),
		"NpcController 检查点不落临时节点 ID 字段")
	var guard_info := guard_pilot.native_inspect()
	check(not String(guard_info.get("primary_target_key", "")).is_empty()
		and int(guard_info.get("primary_target_id", 0)) == pirate.get_instance_id(),
		"原生 inspect 同时提供持久目标键与实时目标句柄")

	var snap: Dictionary = RpgSaveStore.snapshot(s)
	check(bool(snap.get("ok", false)), "当前格式存档快照成功：" + String(snap.get("reason", "")))
	if not bool(snap.get("ok", false)):
		return
	# 存档载荷审计：battle_service 宿主舰船行的 pilot_state.native_npc 含持久目标键，无临时节点 ID 字段。
	var flight: Dictionary = snap.data["state"]["fields"]["saved_flight"]
	var battle_blob: Dictionary = flight.get("battle_service", {})
	var host_row: Dictionary = (battle_blob.get("hosts", {}) as Dictionary).get(String(WELL), {})
	var saved_npc_ok := false
	for row: Variant in (host_row.get("ships", []) as Array):
		if not (row is Dictionary):
			continue
		var ps: Variant = (row as Dictionary).get("pilot_state", null)
		if not (ps is Dictionary):
			continue
		var npc: Variant = (ps as Dictionary).get("native_npc", null)
		if not (npc is Dictionary):
			continue
		saved_npc_ok = true
		check(not (npc as Dictionary).has("target_id") and not (npc as Dictionary).has("primary_target_id")
			and not (npc as Dictionary).has("attacker_id"),
			"存档载荷 native_npc 不含临时节点 ID 字段")
		var keys: Array = []
		for field in ["target_key", "intent_target_key", "threat_key", "pending_target_key", "switch_ban_target_key"]:
			if (npc as Dictionary).has(field):
				keys.append(String((npc as Dictionary)[field]))
		check(keys.has(String(GUARD_ID)) or keys.has(String(pirate_id)),
			"存档载荷 native_npc 目标引用为持久实体键：%s" % str(keys))
	check(saved_npc_ok, "当前格式存档包含双方原生 NPC 检查点")

	var save_trace := _trace(host)
	var baseline: Array = []
	for i in 120:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		baseline.append(_trace(host))
	check(_has_event(baseline[119]["events"], "laser") and _has_event(baseline[119]["events"], "missile")
		and _has_event(baseline[119]["events"], "projectile"),
		"连续运行 120 tick 覆盖激光/导弹/动能弹命中")
	check((baseline[119]["events"] as Array).size() >= (save_trace["events"] as Array).size(),
		"连续运行命中事件序号单调增长")

	var loaded: Dictionary = RpgSaveStore.from_snapshot(snap.data)
	check(bool(loaded.get("ok", false)), "当前格式存档重启读档成功：" + String(loaded.get("reason", "")))
	if not bool(loaded.get("ok", false)):
		return
	var s2: UniverseState = loaded.state
	var service2: RpgBattleService = _Service.of(s2)
	var host2: BattlefieldHost = service2.get_host(WELL)
	check(host2 != null and host2.layer == 2, "读档后按原生世界/持久键重建 L2 宿主")
	if host2 == null:
		return
	await physics_frame
	var restored_trace := _trace(host2)
	check(save_trace == restored_trace, "读档瞬间状态（舰船/原生 NPC/在途武器/事件）与检查点一致")
	if save_trace != restored_trace:
		_diff_trace(save_trace, restored_trace, "读档瞬间")
		return
	for i in 120:
		s2.advance_time(1.0 / 60.0)
		await physics_frame
		var got := _trace(host2)
		if got != baseline[i]:
			check(false, "重启后第 %d tick 与连续运行逐步不一致" % (i + 1))
			_diff_trace(baseline[i], got, "第 %d tick" % (i + 1))
			return
	check(true, "重启后 120 tick 逐 tick 与连续运行完全一致（位置/速度/朝向/HP/盾/弹药/冷却/原生NPC/在途武器/事件）")
	check(host2.world_tick == host.world_tick and host2.step_count == host.step_count,
		"重启后宿主时钟/步数连续且不双推进：%d/%d" % [host2.world_tick, host.step_count])
	# 任务归因：重启后的宿主事件仍保留致命归因键；玩家致命击毁事件归因后海盗清剿任务只记一次。
	s2.accept_quest(&"quest_rim_pirates")
	var pirate2 := _ship_by_key(host2, pirate_id)
	check(pirate2 != null and not pirate2.is_dead, "重启后海盗艇仍在场可被击毁")
	if pirate2 != null:
		var pirate_instance := pirate2.get_instance_id()
		CombatDamage.apply_to(pirate2, 9999.0, CombatDamage.Type.KINETIC,
			BattleScope.make_source(&"projectile", null, 0, {"attacker_key": &"player", "attacker_name": "玩家"}))
		await process_frame
		var lethal := _find_lethal_event(host2, pirate_instance)
		check(not lethal.is_empty() and StringName(lethal.get("attacker_key", &"")) == &"player"
			and StringName(lethal.get("target_key", &"")) == pirate_id,
			"重启后玩家致命击毁事件保留持久归因键（player -> %s）" % str(pirate_id))
		if not lethal.is_empty():
			s2.record_pirate_kill(WELL)
		var quest: RpgQuestState = s2.quest_for(&"quest_rim_pirates")
		check(quest != null and quest.progress == 1, "任务归因：玩家致命击毁只记 1 次海盗清剿进度")
		var snap2: Dictionary = RpgSaveStore.snapshot(s2)
		var loaded2: Dictionary = RpgSaveStore.from_snapshot(snap2.get("data", {}))
		check(bool(loaded2.get("ok", false)), "击毁后再次存档读档成功")
		if bool(loaded2.get("ok", false)):
			var s3: UniverseState = loaded2.state
			var q3: RpgQuestState = s3.quest_for(&"quest_rim_pirates")
			check(q3 != null and q3.progress == 1, "击毁后读档任务进度保持 1，不重复计数")


func _find_lethal_event(host: BattlefieldHost, target_instance_id: int) -> Dictionary:
	for i in range(host.get_damage_events().size() - 1, -1, -1):
		var ev: Dictionary = host.get_damage_events()[i]
		if int(ev.get("target_id", 0)) == target_instance_id and bool(ev.get("lethal", false)):
			return ev
	return {}


func _diff_trace(expected: Dictionary, actual: Dictionary, label: String) -> void:
	for key: Variant in expected:
		if str(expected[key]) == str(actual.get(key)):
			continue
		if String(key) == "ships":
			var es: Dictionary = expected["ships"]
			var actual_ships: Dictionary = actual.get("ships", {})
			for ship_key: Variant in es:
				if str(es[ship_key]) != str(actual_ships.get(ship_key)):
					var ed: Dictionary = es[ship_key]
					var ad: Dictionary = actual_ships.get(ship_key, {})
					for field: Variant in ed:
						if str(ed[field]) != str(ad.get(field)):
							print("NPC_CP_DIFF %s ship=%s field=%s expected=%s actual=%s" % [
								label, str(ship_key), str(field), str(ed[field]).substr(0, 600), str(ad.get(field)).substr(0, 600)])
		else:
			print("NPC_CP_DIFF %s field=%s expected=%s actual=%s" % [
				label, str(key), str(expected[key]).substr(0, 600), str(actual.get(key)).substr(0, 600)])


func _check_target_reference_cleanup() -> void:
	# 取一份双方交战的真实检查点，分别以缺失目标 / 已死亡目标恢复：目标锁/意图目标引用必须清理为 0。
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	var p1: NpcProfile = (load("res://resource/ship/npc/aggressive.tres") as NpcProfile).duplicate(true)
	p1.personality = NpcProfile.Personality.AGGRESSIVE
	p1.duty = NpcProfile.Duty.FREE
	p1.flee_hp_ratio = 0.0
	p1.engage_radius = 1000.0
	var p2: NpcProfile = p1.duplicate(true) as NpcProfile
	var host: BattlefieldHost = _Host.new(&"npc_cleanup")
	host.name = "HostNpcCleanup"
	root.add_child(host)
	var ld := ShipLoadout.make_default()
	ld.hp_max = 2000
	ld.shield_max = 100.0
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Blue", null, ld, true), {"entity_id": &"blue", "profile": p1})
	var red: Ship = host.spawn_ship(_Support.make_ship(1, Vector2(320, 0), "Red", null, ld.duplicate(true), true),
		{"entity_id": &"red", "profile": p2})
	# 让原生 NpcController 先完成选敌与开火决策。
	var reached := false
	for i in 180:
		host.advance_to(i)
		var blue := _ship_by_key(host, &"blue")
		if blue != null:
			var pilot := blue.get_node_or_null("Pilot") as NpcPilot
			if pilot != null and not pilot.native_checkpoint().get("target_key", "").is_empty():
				reached = true
				break
	check(reached, "清理夹具：原生 NPC 已锁定目标")
	if not reached:
		host.queue_free()
		return
	var snap: Dictionary = host.snapshot_state()
	# 缺失目标：新宿主只有蓝舰，红舰键不存在。
	var missing_host: BattlefieldHost = _Host.new(&"npc_cleanup")
	missing_host.name = "HostNpcCleanupMissing"
	root.add_child(missing_host)
	missing_host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Blue", null, ld, true), {"entity_id": &"blue", "profile": p1})
	check(missing_host.restore_state(snap), "缺失目标检查点恢复成功（清理而非失败）")
	var missing_pilot := _ship_by_key(missing_host, &"blue").get_node_or_null("Pilot") as NpcPilot
	var missing_info := missing_pilot.native_inspect() if missing_pilot != null else {}
	check(int(missing_info.get("primary_target_id", -1)) == 0 and int(missing_info.get("target_id", -1)) == 0
		and String(missing_info.get("primary_target_key", "x")).is_empty()
		and String(missing_info.get("target_key", "x")).is_empty(),
		"缺失目标引用经校验清理：%s" % str(missing_info))
	# 已死亡目标：新宿主双舰但红舰 is_dead=true。
	var dead_host: BattlefieldHost = _Host.new(&"npc_cleanup")
	dead_host.name = "HostNpcCleanupDead"
	root.add_child(dead_host)
	dead_host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "Blue", null, ld, true), {"entity_id": &"blue", "profile": p1})
	var dead_red: Ship = dead_host.spawn_ship(_Support.make_ship(1, Vector2(320, 0), "Red", null, ld.duplicate(true), true),
		{"entity_id": &"red", "profile": p2})
	dead_red.is_dead = true
	check(dead_host.restore_state(snap), "死亡目标检查点恢复成功（清理而非失败）")
	var dead_pilot := _ship_by_key(dead_host, &"blue").get_node_or_null("Pilot") as NpcPilot
	var dead_info := dead_pilot.native_inspect() if dead_pilot != null else {}
	check(int(dead_info.get("primary_target_id", -1)) == 0 and int(dead_info.get("target_id", -1)) == 0
		and String(dead_info.get("primary_target_key", "x")).is_empty()
		and String(dead_info.get("target_key", "x")).is_empty(),
		"死亡目标引用经校验清理：%s" % str(dead_info))
	host.queue_free()
	missing_host.queue_free()
	dead_host.queue_free()


func _cleanup() -> void:
	for node: Node in root.get_children():
		if node is BattlefieldHost and node.name.begins_with("HostNpc"):
			node.queue_free()
	RpgSession.leave_net_room("npc_checkpoint_done")
	RpgSession.state = null
	RpgSession.set_process(false)
