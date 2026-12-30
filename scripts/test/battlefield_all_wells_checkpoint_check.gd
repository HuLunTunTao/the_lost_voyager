extends "res://scripts/test/counted_check_tree.gd"

## 当前格式所有活动井战斗检查点验收（隔离 HOME）：
## - 两口真实井：无人 L2 井 shattered_rim（世界桥按原生物理名册实体化商船）与来宾观测井 qiming_hub
##   （真实 ENet 房主/来宾端口生成 guest_ship，随 host_session guest_ships 一次性恢复）。
## - 存档经既有 saved_flight["battle_service"] 携带 RpgBattleService.snapshot()（不改存档版本/顶层键/SCHEMA）；
##   重启先恢复世界/防务/房主会话，再由原生世界与持久 ID 建实体并写回全部宿主检查点。
## - 不中断运行与存档重启逐步对照 120 tick：舰船位置/速度/朝向/HP/盾/弹药/冷却/散热/受击计时、
##   在途动能弹与导弹、归因事件逐项一致；来宾舰不重复生成/不被 ship_records 覆盖。
## - 同一击毁只记一次：重启后击毁商船只结算一次；击毁后再次存档重启不重复上报/不重复结算。
## 运行（独立 HOME）：
##   HOME=<临时目录> VOYAGER_TEST_USER_DIR_ISOLATED=1 AUTOMATED_TEST_MUTE_AUDIO=1 \
##   CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_all_wells_checkpoint_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _IRON := CivilianSupply.ORE
const TOK := "tok_all_wells_guest"
const A_WELL := &"shattered_rim"
const B_WELL := &"qiming_hub"
const GUEST_ID := &"guest_ship"
const TARGET_ID := &"express1"
const STEPS := 120

var _client: Variant = null
var _runtime: Variant = null
var _s: UniverseState = null
var _port := 0


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("battlefield_all_wells_checkpoint")
		return
	SimRng.lock_to(4711)
	RpgSession.set_process(false)
	await _check_all_wells_roundtrip()
	await _check_killed_before_save_not_recounted()
	_cleanup()
	SimRng.unlock()
	done("battlefield_all_wells_checkpoint")


func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43610


func _poll(cycles: int = 1) -> void:
	for i in cycles:
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client != null and is_instance_valid(_client):
			_client.poll()
		OS.delay_msec(1)


func _connect() -> bool:
	if _client != null and is_instance_valid(_client):
		_client.close()
		_client.queue_free()
		_client = null
	_client = ClientScript.new()
	_client.name = "AllWellsCheckClient"
	root.add_child(_client)
	_client.set_process(false)
	var res: Dictionary = _client.connect_to("127.0.0.1", _port, "guest", TOK, {"auto_poll": false, "client": "all_wells_check"})
	if not bool(res.get("ok", false)):
		return false
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty()):
		_poll(1)
	return _client != null and _client.is_ready() and not _client.snapshot.is_empty()


func _close_client() -> void:
	if _client != null and is_instance_valid(_client):
		_client.close()
		_client.queue_free()
		_client = null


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


func _prep_convoy(s: UniverseState, id: StringName, from_well: StringName) -> bool:
	var c: ConvoyState = s.economy.fleet.ships.get(id) as ConvoyState
	if c == null:
		return false
	var pair := _cross_well_pair(s, from_well, c.company)
	if pair.size() != 2:
		return false
	var source: StringName = c.station
	if source.is_empty() or s.station_well(source) != from_well:
		source = s.get_well(from_well).primary_station_id
	c.well = from_well
	c.station = source
	c.phase = ConvoyState.Phase.DOCKED
	c.ready_cycle = 0
	c.targeted = false
	c.attacked = false
	c.hp = ConvoyState.HP
	c.quantity = 0
	c.location = Vector2.INF
	c.velocity = Vector2.ZERO
	c.physical = false
	s.ledger.external(c.company, 2000, "验收周转金")
	s.market_for(source).configure_entry(_IRON, 36, 60, 8, 0.6)
	s.market_for(pair[1]).configure_entry(_IRON, 36, 0, 32, 2.1)
	c.planned_destination = pair[0]
	c.planned_station = pair[1]
	s.economy.fleet.dispatch(s, c)
	return true


## 构造两井夹具：A 井无人 L2（危险 + 两艘受管商船），B 井来宾观测（express1 + 真实端口 guest_ship）。
func _prepare_two_wells() -> Dictionary:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_s = s
	var keep: Array[StringName] = [&"rim", &"express2", &"express1"]
	var kept := {}
	for id in keep:
		var c: ConvoyState = s.economy.fleet.ships.get(id) as ConvoyState
		if c != null:
			kept[id] = c
	s.economy.fleet.ships.clear()
	for id in keep:
		if kept.has(id):
			s.economy.fleet.ships[id] = kept[id]
	# 清掉默认防务舰（含犯罪组织/守备队），只留两井受管商船用于确定性逐步对照。
	for sid in s.defense.ships.keys():
		var row: Dictionary = s.defense.ships[sid]
		row["state"] = &"destroyed"
		row["hp"] = 0
	var ok_a := _prep_convoy(s, &"rim", A_WELL) and _prep_convoy(s, &"express2", A_WELL)
	var ok_b := _prep_convoy(s, &"express1", B_WELL)
	if not ok_a or not ok_b:
		return {"ok": false}
	var sim: Variant = s.world.native_simulation()
	if sim == null:
		return {"ok": false}
	sim.set_well_danger(s.world.writer_token(), s.world.well_native_id(A_WELL), true)
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	RpgSession.state = s
	_port = _free_port()
	var host_res: Dictionary = RpgSession.host_net_room({"port": _port, "room_name": "all_wells_room",
		"operators": {"guest": {"token": TOK, "well": B_WELL}}})
	if not bool(host_res.get("ok", false)):
		return {"ok": false}
	_runtime = RpgSession.net_runtime_or_null()
	if _runtime == null:
		return {"ok": false}
	_runtime.set_process(false)
	if not _connect():
		return {"ok": false}
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not _runtime.port_obj._net_ships.has(GUEST_ID):
		_poll(1)
	if not _runtime.port_obj._net_ships.has(GUEST_ID):
		return {"ok": false}
	var h_a: BattlefieldHost = null
	var h_b: BattlefieldHost = null
	for i in 300:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		h_a = service.get_host(A_WELL)
		h_b = service.get_host(B_WELL)
		var guest := _guest_ship_in(h_b)
		if h_a != null and h_a.layer == 2 and h_b != null and h_b.layer == 0 and guest != null \
				and String(s.world.ship_info_for("convoy:rim").get("location", "")) == "flying" \
				and String(s.world.ship_info_for("convoy:express2").get("location", "")) == "flying" \
				and String(s.world.ship_info_for("convoy:express1").get("location", "")) == "flying":
			break
	h_a = service.get_host(A_WELL)
	h_b = service.get_host(B_WELL)
	if h_a == null or h_b == null or _guest_ship_in(h_b) == null:
		return {"ok": false}
	return {"ok": true, "state": s, "service": service, "host_a": h_a, "host_b": h_b, "guest": _guest_ship_in(h_b)}


func _guest_ship_in(host: BattlefieldHost) -> Ship:
	if host == null:
		return null
	for sh in host.ships():
		if sh != null and is_instance_valid(sh) and _Scope.entity_id_of(sh) == GUEST_ID:
			return sh
	return null


func _inject_in_flight(host: BattlefieldHost, source: Ship, target: Ship, speed: int, missile_speed: float) -> void:
	if host == null or source == null or target == null:
		return
	var origin := source.position
	var dir := (target.position - origin).normalized()
	var src_key := _Scope.entity_id_of(source)
	host.projectile_pool.spawn_kinetic(origin + dir * 70.0, dir, 1, 30, Color.WHITE, speed, 1, source,
		BattleScope.make_source(&"projectile", source, 1, {"attacker_key": src_key, "attack_serial": 7}))
	var volley: int = int(host.missile_batch.battle_launch_volley(origin, dir * missile_speed, source, target, 51.0, 1, 30, 3))
	host.missile_batch.battle_note_volley_source(volley,
		BattleScope.make_source(&"missile", source, 1, {"attacker_key": src_key}), 1, 30, 3)


## 逐步对照采样：舰船（位置/速度/朝向/HP/盾/弹药/冷却/散热/受击计时）、在途弹丸/导弹、归因事件。
func _trace(host: BattlefieldHost) -> Dictionary:
	var ships := {}
	if host != null:
		for sh in host.ships():
			var k := String(_Scope.entity_id_of(sh))
			if k.is_empty():
				k = String(sh.name)
			var ws: Array = []
			for slot in sh.weapon_slots:
				if slot != null and is_instance_valid(slot) and slot.weapon != null:
					ws.append([int(slot.weapon.ammo), snappedf(float(slot.weapon.cooldown_left), 0.0001)])
			ships[k] = {
				"hp": sh.hp, "shield": snappedf(sh.shield, 0.01), "pos": sh.position, "vel": sh.velocity,
				"rot": sh.rotation, "rotn": sh.rotation_node.rotation if sh.rotation_node != null else 0.0,
				"ws": ws, "cool": snappedf(sh.cooling_remaining, 0.01), "hit": snappedf(sh._since_last_hit, 0.01),
			}
	var evs: Array = []
	if host != null:
		for ev in host.get_damage_events():
			evs.append([int(ev["seq"]), int(ev["tick"]), String(ev["attacker_key"]), String(ev["target_key"]),
				int(ev["hull_damage"]), snappedf(float(ev["shield_damage"]), 0.01), String(ev["source_kind"]),
				bool(ev.get("lethal", false))])
	var mis: Array = []
	if host != null:
		for m in host.missile_batch.get("_battle_missiles"):
			mis.append([m.get("position"), m.get("velocity"), snappedf(float(m.get("age", 0.0)), 0.0001)])
	return {
		"tick": host.world_tick if host != null else -1,
		"ships": ships,
		"events": evs,
		"proj": host.projectile_pool.kinetic_count() if host != null else -1,
		"proj_rows": host.projectile_pool.snapshot_kinetics() if host != null else [],
		"mis": mis,
	}


func _trace_without_ship(trace: Dictionary, ship_key: String) -> Dictionary:
	var copy := trace.duplicate(true)
	(copy["ships"] as Dictionary).erase(ship_key)
	return copy


func _event_summary(trace: Dictionary) -> String:
	var rows: Array = []
	for ev in (trace.get("events", []) as Array):
		rows.append("%s>%s/%s/%s/%d/%d/%s/%s" % [str(ev[0]), str(ev[1]), str(ev[2]), str(ev[3]), int(ev[4]),
			int(round(float(ev[5]) * 100.0)), str(ev[6]), str(ev[7])])
	return "|".join(rows)


func _trace_equal(a: Dictionary, b: Dictionary, tag: String) -> bool:
	if a["tick"] != b["tick"]:
		check(false, "%s tick 不一致：%s vs %s" % [tag, str(a["tick"]), str(b["tick"])])
		return false
	if a["proj"] != b["proj"] or (a["mis"] as Array).size() != (b["mis"] as Array).size():
		check(false, "%s 在途数不一致：弹丸 %s/%s 导弹 %s/%s" % [tag, str(a["proj"]), str(b["proj"]),
			str((a["mis"] as Array).size()), str((b["mis"] as Array).size())])
		return false
	var sa: Dictionary = a["ships"]
	var sb: Dictionary = b["ships"]
	if sa.size() != sb.size():
		check(false, "%s 舰船数不一致：%s vs %s" % [tag, str(sa.keys()), str(sb.keys())])
		return false
	for key in sa:
		if not sb.has(key):
			check(false, "%s 缺少舰船 %s" % [tag, key])
			return false
		if sa[key] != sb[key]:
			check(false, "%s 舰船 %s 状态不一致：%s vs %s" % [tag, key, str(sa[key]), str(sb[key])])
			return false
	if _event_summary(a) != _event_summary(b):
		check(false, "%s 归因事件不一致：%s vs %s" % [tag, _event_summary(a), _event_summary(b)])
		return false
	return true


func _ship_destroyed_events_in_runtime(runtime: Variant, ship_id: StringName) -> int:
	if runtime == null or not is_instance_valid(runtime):
		return 0
	var count := 0
	for ev: Variant in runtime.local_events:
		if not (ev is Dictionary):
			continue
		if StringName((ev as Dictionary).get("kind", &"")) != &"ship_destroyed":
			continue
		var payload: Variant = (ev as Dictionary).get("payload", {})
		if payload is Dictionary and StringName(String((payload as Dictionary).get("ship", ""))) == ship_id:
			count += 1
	return count


func _session_destroyed_events(runtime: Variant, ship_id: StringName) -> int:
	if runtime == null or not is_instance_valid(runtime) or runtime.session == null:
		return 0
	var rows: Variant = runtime.session.events
	if not (rows is Array):
		return 0
	var count := 0
	for ev: Variant in (rows as Array):
		if not (ev is Dictionary):
			continue
		if StringName((ev as Dictionary).get("kind", &"")) != &"ship_destroyed":
			continue
		var payload: Variant = (ev as Dictionary).get("payload", {})
		if payload is Dictionary and StringName(String((payload as Dictionary).get("ship", ""))) == ship_id:
			count += 1
	return count


func _lethal_events_for(host: BattlefieldHost, target_key: StringName) -> int:
	var count := 0
	if host == null:
		return 0
	for ev in host.get_damage_events():
		if bool(ev.get("lethal", false)) and StringName(ev.get("target_key", &"")) == target_key:
			count += 1
	return count


func _check_all_wells_roundtrip() -> void:
	var setup := await _prepare_two_wells()
	check(bool(setup.get("ok", false)), "两井夹具就绪：无人 L2 shattered_rim + 来宾观测 qiming_hub")
	if not bool(setup.get("ok", false)):
		return
	var s: UniverseState = setup["state"]
	var service: RpgBattleService = setup["service"]
	var h_a: BattlefieldHost = setup["host_a"]
	var h_b: BattlefieldHost = setup["host_b"]
	var guest: Ship = setup["guest"]
	check(h_a.layer == 2 and not h_a.observed and h_a.presentation_muted, "A 井为无人 L2 后台宿主")
	check(h_b.layer == 0 and _guest_ship_in(h_b) == guest, "B 井为来宾观测宿主且 guest_ship 在册")
	var keys_a: Array = []
	for sh in h_a.ships():
		keys_a.append(String(_Scope.entity_id_of(sh)))
	keys_a.sort()
	check(keys_a == ["express2", "rim"], "A 井按原生世界名册实体化受管商船：%s" % str(keys_a))
	check(h_b.ships().size() == 2, "B 井含 express1 与 guest_ship：%d" % h_b.ships().size())

	# 来宾舰可辨识受损/弹药/冷却/热量/姿态状态（经 host_session guest_ships 一次性记录）。
	guest.hp = 177
	guest.shield = 12.5
	guest.weapon_slots[0].weapon.ammo = 7
	guest.weapon_slots[0].weapon.cooldown_left = 0.75
	guest.cooling_remaining = 55.0
	guest.position = Vector2(-310.0, -140.0)
	guest.velocity = Vector2(12.0, -8.0)
	guest.notify_transform_changed()
	var target_b: Ship = null
	for sh in h_b.ships():
		if _Scope.entity_id_of(sh) == TARGET_ID:
			target_b = sh
			break
	check(target_b != null, "B 井找到 express1 目标")
	if target_b == null:
		return
	# 目标低血量：对比窗口内真实被击毁一次（用于同一击毁只记一次验收）。
	target_b.hp = 60
	var source_a: Ship = null
	var target_a: Ship = null
	for sh in h_a.ships():
		var k := _Scope.entity_id_of(sh)
		if k == &"express2":
			source_a = sh
		elif k == &"rim":
			target_a = sh
	check(source_a != null and target_a != null, "A 井找到在途弹源/目标商船")
	if source_a == null or target_a == null:
		return
	# 两井都放入真实在途动能弹 + 导弹齐射（A 井无人 L2，B 井来宾观测）。
	_inject_in_flight(h_a, source_a, target_a, 1000, 600.0)
	_inject_in_flight(h_b, guest, target_b, 1000, 600.0)
	check(h_a.projectile_pool.kinetic_count() >= 1 and int(h_a.missile_batch.live_count_total()) == 6,
		"A 井在途弹丸/导弹就绪")
	check(h_b.projectile_pool.kinetic_count() >= 1 and int(h_b.missile_batch.live_count_total()) == 6,
		"B 井在途弹丸/导弹就绪")

	# 当前格式存档：saved_flight 携带 RpgBattleService 全井检查点（不改版本/顶层键/SCHEMA），
	# 房主会话快照保存一次性 guest_ships 舰体记录。
	var snap: Dictionary = RpgSaveStore.snapshot(s)
	check(bool(snap.get("ok", false)), "两井活动战场当前格式存档快照成功：" + String(snap.get("reason", "")))
	if not bool(snap.get("ok", false)):
		return
	var snapshot_data: Dictionary = snap["data"]
	var blob: Dictionary = snapshot_data["state"]["fields"]["saved_flight"]
	check(blob.has("battle_service") and bool(blob.get("battle_only", false)),
		"存档 saved_flight 携带全部活动井 battle_service 检查点（无场景时用 battle_only 占位通过既有校验）")
	var guest_rows: Variant = (s.host_session.data.port.data as Dictionary).get("guest_ships", null)
	check(guest_rows is Dictionary and (guest_rows as Dictionary).has(GUEST_ID), "host_session 快照含一次性 guest_ships 记录")
	var save_a := _trace(h_a)
	var save_b := _trace(h_b)
	var save_tick_a := h_a.world_tick
	var save_tick_b := h_b.world_tick
	var co_before: int = s.equity.companies[&"stlg"].stats.loss

	# 不中断基线：继续 120 tick 并记录逐 tick 采样（express1 应在窗口内被真实击毁）。
	var baseline_a: Array = []
	var baseline_b: Array = []
	for i in STEPS:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		baseline_a.append(_trace(h_a))
		baseline_b.append(_trace(h_b))
	var base_loss: int = s.equity.companies[&"stlg"].stats.loss
	var base_bridge: Variant = service.world_bridge()
	check(base_loss == co_before + 1, "不中断基线：商船击毁仅结算一次公司损失（%d -> %d）" % [co_before, base_loss])
	check(base_bridge != null and int(base_bridge.stats.convoy_deaths) == 1, "不中断基线：世界桥死亡上报恰好 1 次")
	check(_lethal_events_for(h_b, TARGET_ID) == 1, "不中断基线：宿主致命归因事件恰好 1 条")
	var base_runtime_events := _ship_destroyed_events_in_runtime(_runtime, TARGET_ID)
	check(base_runtime_events == 1, "不中断基线：联网事件环 ship_destroyed 恰好 1 条")
	check((baseline_a[STEPS - 1]["events"] as Array).size() >= 1 and (baseline_b[STEPS - 1]["events"] as Array).size() >= 1,
		"两井在途弹丸/导弹均产生真实命中归因事件（A=%d B=%d）" % [
			(baseline_a[STEPS - 1]["events"] as Array).size(), (baseline_b[STEPS - 1]["events"] as Array).size()])
	# 事件归因覆盖在途弹丸与导弹（A 井与 B 井）。
	check(_event_has_kind(baseline_a[STEPS - 1]["events"], "express2", &"projectile")
		or _event_has_kind(baseline_a[STEPS - 1]["events"], "express2", &"missile"),
		"A 井命中归因保留发射者持久键 express2")
	check(_event_has_kind(baseline_b[STEPS - 1]["events"], "guest_ship", &"projectile")
		and _event_has_kind(baseline_b[STEPS - 1]["events"], "guest_ship", &"missile"),
		"B 井命中归因保留来宾持久键 guest_ship（弹丸与导弹）")

	# 存档重启：新会话经 RpgSaveStore.from_snapshot 恢复世界/防务/房主会话与全部活动井战斗检查点。
	_close_client()
	RpgSession.leave_net_room("all_wells_restart")
	var loaded: Dictionary = RpgSaveStore.from_snapshot(snapshot_data)
	check(bool(loaded.get("ok", false)), "存档重启读档成功：" + String(loaded.get("reason", "")))
	if not bool(loaded.get("ok", false)):
		return
	var s2: UniverseState = loaded.state
	var service2: RpgBattleService = _Service.of(s2)
	var h_a2: BattlefieldHost = service2.get_host(A_WELL)
	var h_b2: BattlefieldHost = service2.get_host(B_WELL)
	check(h_a2 != null and h_b2 != null, "读档后重建全部活动井宿主（A/B）")
	if h_a2 == null or h_b2 == null:
		return
	check(h_a2.world_tick == save_tick_a and h_b2.world_tick == save_tick_b,
		"读档后宿主时钟停在存档步不双推进：A %d/%d B %d/%d" % [h_a2.world_tick, save_tick_a, h_b2.world_tick, save_tick_b])
	# 原生世界与持久 ID 先建实体，再写回战斗检查点：A 井商船与 B 井商船已在宿主中，状态/在途物与存档一致；
	# 来宾舰由真实端口在重连时按一次性 guest_ships 记录生成，读档瞬间不提前实体化。
	check(_trace_equal(save_a, _trace(h_a2), "读档瞬间 A 井"), "A 井恢复瞬间状态与检查点一致")
	check(_guest_ship_in(h_b2) == null and _has_host_ship(h_b2, TARGET_ID), "B 井读档瞬间仅恢复原生商船，来宾舰等待端口重连")
	var save_b_no_guest := _trace_without_ship(save_b, String(GUEST_ID))
	check(_trace_equal(save_b_no_guest, _trace(h_b2), "读档瞬间 B 井"), "B 井读档瞬间状态与检查点一致（不含待恢复来宾舰）")
	# 来宾舰尚未生成（不提前生成/不重复），等真实端口重连后按一次性 ship_records 恢复。
	RpgSession.state = s2
	_port = _free_port()
	var restored_res: Dictionary = RpgSession.host_net_room({"port": _port, "room_name": "all_wells_room",
		"operators": {"guest": {"token": TOK, "well": B_WELL}}})
	check(bool(restored_res.get("ok", false)) and bool(restored_res.get("restored", false)),
		"重启后恢复房主会话快照（restored=true）")
	_runtime = RpgSession.net_runtime_or_null()
	if _runtime == null:
		check(false, "重启后房主运行时可用")
		return
	_runtime.set_process(false)
	check(_runtime.port_obj._net_ships.is_empty() and _guest_ship_in(h_b2) == null,
		"重启后未提前生成来宾舰（等待一次性 guest_ships 记录恢复）")
	if not _connect():
		check(false, "重启后来宾真实 ENet 重连成功")
		return
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and _guest_ship_in(h_b2) == null:
		_poll(1)
	var guest2: Ship = _guest_ship_in(h_b2)
	check(guest2 != null, "重启重连后按同一持久身份生成 guest_ship")
	if guest2 == null:
		return
	var guest_count := 0
	for sh in h_b2.ships():
		if _Scope.entity_id_of(sh) == GUEST_ID:
			guest_count += 1
	check(guest_count == 1, "来宾舰不重复生成：%d" % guest_count)
	check(guest2.hp == 177 and absf(guest2.shield - 12.5) < 0.01 and int(guest2.weapon_slots[0].weapon.ammo) == 7
		and absf(float(guest2.weapon_slots[0].weapon.cooldown_left) - 0.75) < 0.05 and absf(guest2.cooling_remaining - 55.0) < 0.05,
		"来宾舰伤害/弹药/冷却/热量由一次性 ship_records 与宿主检查点协调恢复，不被覆盖：hp=%d shield=%.2f ammo=%d cd=%.2f cool=%.1f" % [
			guest2.hp, guest2.shield, int(guest2.weapon_slots[0].weapon.ammo), float(guest2.weapon_slots[0].weapon.cooldown_left), guest2.cooling_remaining])
	check(guest2.position.distance_to(Vector2(-310.0, -140.0)) < 1.0 and guest2.velocity.distance_to(Vector2(12.0, -8.0)) < 0.5,
		"来宾舰姿态恢复且未被覆盖：%s %s" % [str(guest2.position), str(guest2.velocity)])
	check(_trace_equal(save_b, _trace(h_b2), "来宾重连后 B 井"), "来宾重连后 B 井仍与检查点一致")
	# 重启后逐步对照 120 tick（先让新宿主物理空间同步一帧，不推进时钟）。
	await physics_frame
	for i in STEPS:
		s2.advance_time(1.0 / 60.0)
		await physics_frame
		if not _trace_equal(baseline_a[i], _trace(h_a2), "重启后 A 井第 %d tick" % (i + 1)):
			return
		if not _trace_equal(baseline_b[i], _trace(h_b2), "重启后 B 井第 %d tick" % (i + 1)):
			return
	check(h_a2.world_tick == save_tick_a + STEPS and h_b2.world_tick == save_tick_b + STEPS,
		"重启后每 tick 只推进一次（A %d B %d）" % [h_a2.world_tick, h_b2.world_tick])
	var restored_loss: int = s2.equity.companies[&"stlg"].stats.loss
	var bridge2: Variant = service2.world_bridge()
	check(restored_loss == co_before + 1 and restored_loss == base_loss, "重启后续跑商船击毁只结算一次公司损失：%d" % restored_loss)
	check(bridge2 != null and int(bridge2.stats.convoy_deaths) == 1, "重启后续跑世界桥死亡上报恰好 1 次")
	check(_lethal_events_for(h_b2, TARGET_ID) == 1, "重启后续跑宿主致命归因事件恰好 1 条")
	check(_ship_destroyed_events_in_runtime(_runtime, TARGET_ID) == 1, "重启后续跑联网 ship_destroyed 事件恰好 1 条")
	check(_event_has_kind(_trace(h_b2)["events"], "guest_ship", &"projectile")
		and _event_has_kind(_trace(h_b2)["events"], "guest_ship", &"missile"),
		"重启后 B 井在途弹丸/导弹命中归因仍指向 guest_ship")

	# 击毁后再存档重启：已结算击毁不得重复上报/重复结算。
	var snap2: Dictionary = RpgSaveStore.snapshot(s2)
	check(bool(snap2.get("ok", false)), "击毁后再次保存当前格式存档成功")
	if not bool(snap2.get("ok", false)):
		return
	_close_client()
	RpgSession.leave_net_room("all_wells_restart_after_kill")
	var loaded2: Dictionary = RpgSaveStore.from_snapshot(snap2["data"])
	check(bool(loaded2.get("ok", false)), "击毁后存档再次读档成功：" + String(loaded2.get("reason", "")))
	if not bool(loaded2.get("ok", false)):
		return
	var s3: UniverseState = loaded2.state
	check(not s2.world.manages_convoy(TARGET_ID) and not s3.world.manages_convoy(TARGET_ID),
		"击毁后重建中的商船在存读档两侧均不属于原生在航名册")
	var service3: RpgBattleService = _Service.of(s3)
	var h_a3: BattlefieldHost = service3.get_host(A_WELL)
	var h_b3: BattlefieldHost = service3.get_host(B_WELL)
	check(h_a3 != null and h_b3 != null, "击毁后读档重建两井宿主")
	if h_a3 == null or h_b3 == null:
		return
	var loss_before3: int = s3.equity.companies[&"stlg"].stats.loss
	check(loss_before3 == restored_loss, "击毁后读档保留已结算损失（%d）" % loss_before3)
	check(_lethal_events_for(h_b3, TARGET_ID) == 1, "击毁后读档保留唯一致命事件，不重复触发")
	RpgSession.state = s3
	_port = _free_port()
	var restored3: Dictionary = RpgSession.host_net_room({"port": _port, "room_name": "all_wells_room",
		"operators": {"guest": {"token": TOK, "well": B_WELL}}})
	check(bool(restored3.get("ok", false)) and bool(restored3.get("restored", false)), "击毁后读档恢复房主会话")
	_runtime = RpgSession.net_runtime_or_null()
	if _runtime == null:
		check(false, "击毁后读档房主运行时可用")
		return
	_runtime.set_process(false)
	if not _connect():
		check(false, "击毁后读档来宾重连成功")
		return
	deadline = Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and _guest_ship_in(h_b3) == null:
		_poll(1)
	check(_guest_ship_in(h_b3) != null, "击毁后读档来宾舰恢复")
	var session_destroyed_before := _session_destroyed_events(_runtime, TARGET_ID)
	check(session_destroyed_before == 1, "击毁后读档房主会话事件环保留唯一 ship_destroyed（%d）" % session_destroyed_before)
	var events_before3 := _ship_destroyed_events_in_runtime(_runtime, TARGET_ID)
	# 重连回放不产生重复事件；继续推进 60 tick 也不重复结算/不重复上报。
	for i in 60:
		s3.advance_time(1.0 / 60.0)
		await physics_frame
	check(_session_destroyed_events(_runtime, TARGET_ID) == 1, "击毁后读档续跑房主会话事件环不追加重复 ship_destroyed")
	check(s3.equity.companies[&"stlg"].stats.loss == loss_before3, "击毁后读档续跑不重复结算公司损失")
	var bridge3: Variant = service3.world_bridge()
	check(bridge3 != null and int(bridge3.stats.convoy_deaths) == 0, "击毁后读档续跑世界桥不再上报死亡")
	check(_lethal_events_for(h_b3, TARGET_ID) == 1, "击毁后读档续跑不产生第二条致命事件")
	var seen_events := {}
	var duplicate := false
	for ev: Variant in _runtime.local_events:
		if not (ev is Dictionary):
			continue
		var key := "%s:%s" % [str((ev as Dictionary).get("seq", 0)), str((ev as Dictionary).get("kind", ""))]
		if seen_events.has(key):
			duplicate = true
			break
		seen_events[key] = true
	check(not duplicate, "击毁后读档续跑事件环无重复 seq/kind")
	check(_ship_destroyed_events_in_runtime(_runtime, TARGET_ID) <= 1, "击毁后读档续跑 ship_destroyed 事件不重复")


func _event_has_kind(events: Array, attacker_key: String, source_kind: StringName) -> bool:
	for ev: Variant in events:
		if not (ev is Array) or (ev as Array).size() < 7:
			continue
		if String(ev[2]) == attacker_key and StringName(String(ev[6])) == source_kind:
			return true
	return false


func _check_killed_before_save_not_recounted() -> void:
	# 独立小夹具：真实无人 L2 井（商船 + 海盗）在存档前发生击毁；重启后不得重复结算/重复上报。
	_close_client()
	RpgSession.leave_net_room("pre_kill")
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_s = s
	var keep: Array[StringName] = [&"rim"]
	var rim: ConvoyState = s.economy.fleet.ships.get(&"rim") as ConvoyState
	if rim == null:
		check(false, "击毁前存档夹具：缺少 rim 商船")
		return
	s.economy.fleet.ships.clear()
	s.economy.fleet.ships[&"rim"] = rim
	for sid in s.defense.ships.keys():
		var row: Dictionary = s.defense.ships[sid]
		row["state"] = &"destroyed"
		row["hp"] = 0
	var ok := _prep_convoy(s, &"rim", A_WELL)
	check(ok, "击毁前存档夹具：碎星商船派单")
	if not ok:
		return
	var sim: Variant = s.world.native_simulation()
	sim.set_well_danger(s.world.writer_token(), s.world.well_native_id(A_WELL), true)
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var host: BattlefieldHost = null
	for i in 180:
		s.advance_time(1.0 / 60.0)
		await physics_frame
		host = service.get_host(A_WELL)
		if host != null and host.layer == 2 and String(s.world.ship_info_for("convoy:rim").get("location", "")) == "flying":
			break
	check(host != null, "击毁前存档夹具：L2 宿主与商船实体化")
	if host == null:
		return
	var convoy_ship: Ship = null
	for sh in host.ships():
		if _Scope.entity_id_of(sh) == &"rim":
			convoy_ship = sh
			break
	check(convoy_ship != null, "击毁前存档夹具：找到商船实体")
	if convoy_ship == null:
		return
	var co_before: int = s.equity.companies[rim.company].stats.loss
	CombatDamage.apply_to(convoy_ship, 9999.0, CombatDamage.Type.KINETIC,
		BattleScope.make_source(&"projectile", null, 1, {"attacker_key": &"pre_kill_raider", "attacker_name": "存档前击毁者"}))
	await process_frame
	check(s.equity.companies[rim.company].stats.loss == co_before + 1, "存档前真实击毁结算公司损失一次")
	check(int(service.world_bridge().stats.convoy_deaths) == 1, "存档前世界桥死亡上报一次")
	check(_lethal_events_for(host, &"rim") == 1, "存档前宿主致命事件一条")
	var snap: Dictionary = RpgSaveStore.snapshot(s)
	check(bool(snap.get("ok", false)), "击毁后存档成功")
	if not bool(snap.get("ok", false)):
		return
	var loaded: Dictionary = RpgSaveStore.from_snapshot(snap["data"])
	check(bool(loaded.get("ok", false)), "击毁后存档读档成功")
	if not bool(loaded.get("ok", false)):
		return
	var s2: UniverseState = loaded.state
	var service2: RpgBattleService = _Service.of(s2)
	var host2: BattlefieldHost = service2.get_host(A_WELL)
	check(host2 != null, "击毁后读档重建 L2 宿主")
	if host2 == null:
		return
	check(s2.equity.companies[rim.company].stats.loss == co_before + 1, "读档后已结算击毁损失保持一次")
	check(int(service2.world_bridge().stats.convoy_deaths) == 0, "读档瞬间不重复上报死亡")
	check(_lethal_events_for(host2, &"rim") == 1, "读档恢复唯一致命事件历史")
	check(not _has_host_ship(host2, &"rim"), "已毁商船不被原生世界重新实体化")
	for i in 60:
		s2.advance_time(1.0 / 60.0)
		await physics_frame
	check(s2.equity.companies[rim.company].stats.loss == co_before + 1, "读档后续跑不重复结算击毁损失")
	check(int(service2.world_bridge().stats.convoy_deaths) == 0, "读档后续跑不重复上报死亡")
	check(_lethal_events_for(host2, &"rim") == 1, "读档后续跑不追加致命事件")


func _has_host_ship(host: BattlefieldHost, key: StringName) -> bool:
	if host == null:
		return false
	for sh in host.ships():
		if sh != null and is_instance_valid(sh) and _Scope.entity_id_of(sh) == key:
			return true
	return false


func _cleanup() -> void:
	_close_client()
	RpgSession.leave_net_room("all_wells_done")
	_runtime = null
	RpgSession.state = null
	RpgSession.set_process(false)
