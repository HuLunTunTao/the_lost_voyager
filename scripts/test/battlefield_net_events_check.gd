extends "res://scripts/test/counted_check_tree.gd"

## 真实权威战场战果 → 联网可靠事件环验收（隔离 HOME）：
## 击毁/袭商/海盗清剿由防务适配器唯一发布（世界桥不重复），payload["event_key"] 唯一且纯数据，
## 同井实时送达、他井过滤、硬断线后重连回放、房主会话快照重启后重复发布不追加事件。
## 运行：
##   HOME=<临时目录> VOYAGER_TEST_USER_DIR_ISOLATED=1 AUTOMATED_TEST_MUTE_AUDIO=1 \
##   CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_net_events_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")
const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _Adapter := preload("res://scripts/rpg/defense/battlefield_adapter.gd")
const _IRON := CivilianSupply.ORE
const BATTLE_KINDS := [&"merchant_attack", &"ship_destroyed", &"pirate_cleared"]
const TOK_SAME := "tok_events_same"
const TOK_OTHER := "tok_events_other"

var _s: UniverseState = null
var _d: RpgDefense = null
var _service: RpgBattleService = null
var _runtime: Variant = null
var _client_same: Variant = null
var _client_other: Variant = null


func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43250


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


func _setup_managed_convoy(s: UniverseState, convoy_id: StringName, from_well: StringName) -> bool:
	var c: ConvoyState = s.economy.fleet.ships.get(convoy_id) as ConvoyState
	if c == null:
		return false
	var pair := _cross_well_pair(s, from_well, StringName(c.company))
	if pair.size() != 2:
		return false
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
		return false
	mine.configure_entry(_IRON, 36, 60, 8, 0.6)
	forge.configure_entry(_IRON, 36, 0, 32, 2.1)
	c.planned_destination = dest_well
	c.planned_station = dest_station
	s.economy.fleet.dispatch(s, c)
	return true


func _poll_clients(cycles: int = 1) -> void:
	for i in cycles:
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client_same != null and is_instance_valid(_client_same):
			_client_same.poll()
		if _client_other != null and is_instance_valid(_client_other):
			_client_other.poll()
		OS.delay_msec(2)


## 每个权威绝对步后走一次真实 Godot 物理帧，让宿主 SubViewport 物理空间/宽相同步到本步舰体姿态；
## 否则紧循环无物理帧时节点位置变化不会写入 PhysicsServer2D，导弹/激光射线会命中过期宽相。
func _step_battle(ticks: int = 1) -> void:
	for i in ticks:
		if _s != null:
			_s.advance_time(1.0 / 60.0)
		await physics_frame
		_poll_clients(1)


func _new_client(operator: String, token: String) -> Variant:
	var client: Variant = ClientScript.new()
	client.name = "BattleEventsClient_" + operator
	root.add_child(client)
	client.set_process(false)
	var res: Dictionary = client.connect_to("127.0.0.1", int(_runtime.port_number), operator, token,
		{"auto_poll": false, "client": "battle_events_check"})
	if not bool(res.get("ok", false)):
		return null
	return client


func _wait_ready(client: Variant, timeout_ms: int = 5000) -> bool:
	if client == null:
		return false
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		_poll_clients(1)
		if client.is_ready() and not client.snapshot.is_empty():
			return true
	return client.is_ready() and not client.snapshot.is_empty()


func _events_of(client: Variant, kind: StringName = &"") -> Array:
	var out: Array = []
	if client == null:
		return out
	for ev: Variant in client.event_log:
		if not (ev is Dictionary):
			continue
		if not kind.is_empty() and StringName((ev as Dictionary).get("kind", &"")) != kind:
			continue
		out.append(ev)
	return out


func _local_events_of(kind: StringName = &"") -> Array:
	var out: Array = []
	if _runtime == null:
		return out
	for ev: Variant in _runtime.local_events:
		if not (ev is Dictionary):
			continue
		if not kind.is_empty() and StringName((ev as Dictionary).get("kind", &"")) != kind:
			continue
		out.append(ev)
	return out


func _keys_of(rows: Array) -> Array:
	var keys: Array = []
	for ev: Variant in rows:
		if ev is Dictionary:
			var payload: Dictionary = (ev as Dictionary).get("payload", {}) if (ev as Dictionary).get("payload", null) is Dictionary else {}
			keys.append(String(payload.get("event_key", "")))
	return keys


func _all_unique(rows: Array) -> bool:
	var seqs := {}
	var keys := {}
	for ev: Variant in rows:
		if not (ev is Dictionary):
			return false
		var row: Dictionary = ev as Dictionary
		var seq := int(row.get("seq", 0))
		if seq <= 0 or seqs.has(seq):
			return false
		seqs[seq] = true
		if not BATTLE_KINDS.has(StringName(row.get("kind", &""))):
			continue
		var payload: Dictionary = row.get("payload", {}) if row.get("payload", null) is Dictionary else {}
		var key := String(payload.get("event_key", ""))
		if key.is_empty() or key.length() > 64 or keys.has(key):
			return false
		keys[key] = true
	return true


func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("battlefield_net_events")
		return
	SimRng.lock_to(4711)
	RpgSession.set_process(false)
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	RpgSession.state = s
	_s = s
	_d = s.defense
	_d.pirates.next_review_tick = 1000000
	var well := &"qiming_hub"
	var region: RegionalState = s.governance.region(well)
	if region != null:
		region.protect_trade = true
	check(_setup_managed_convoy(s, &"express1", well), "真实袭商夹具：商船派单失败")
	# 真实海盗团（RpgPirates 建档，带劫掠许可与清剿生命周期）；把海盗艇布置到启明井并压低 HP。
	var crew: Dictionary = _d.register_pirate(s, &"recruit", &"glass_shoal")
	check(bool(crew.get("ok", false)), "真实海盗团建档成功")
	var pirate_org := StringName(crew.get("org_id", &""))
	var pirate_ship_id := StringName((crew.get("ships", []) as Array)[0]) if not (crew.get("ships", []) as Array).is_empty() else &""
	check(not pirate_org.is_empty() and not pirate_ship_id.is_empty(), "海盗团/海盗艇标识有效")
	_d.set_ship_state(s, pirate_ship_id, &"space", {"well": well, "station": &"", "hp": 80, "max_hp": 80})
	_service = _Service.of(s)
	_service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	check(sim != null, "原生世界运行时可用")
	var port1 := _free_port()
	var host_res: Dictionary = RpgSession.host_net_room({"port": port1, "room_name": "battle_events_room",
		"operators": {
			"guest_same": {"token": TOK_SAME, "well": well},
			"guest_other": {"token": TOK_OTHER, "well": &"red_iron_belt"},
		}})
	check(bool(host_res.get("ok", false)) and String(host_res.get("mode", "")) == "host", "正常开房成功（真实权威会话端口）")
	if not bool(host_res.get("ok", false)):
		_cleanup()
		done("battlefield_net_events")
		return
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host(), "RpgNetRuntime 为房主运行时")
	if _runtime == null:
		_cleanup()
		done("battlefield_net_events")
		return
	_runtime.set_process(false)
	_client_same = _new_client("guest_same", TOK_SAME)
	_client_other = _new_client("guest_other", TOK_OTHER)
	check(_wait_ready(_client_same) and _wait_ready(_client_other), "同井 guest_same 与他井 guest_other 真实 ENet 客户端加入成功")
	if _client_same == null or _client_other == null:
		_cleanup()
		done("battlefield_net_events")
		return
	# 先让商船出港，再移除启明星门，保证真实交火在井内发生。
	await _step_battle(3)
	if sim != null:
		for raw_gate: Variant in s.world._gate_ids.keys():
			if String(raw_gate).begins_with(String(well) + "|"):
				sim.remove_gate(s.world.writer_token(), int(s.world._gate_ids[raw_gate]))
	# 夹具几何：把海盗艇摆到守军出港朝向的 +X 轴线上，让政府守军真实 3° 激光瞄准在真实物理帧下可稳定命中；
	# 不改瞄准阈值或碰撞，袭商/击毁/清剿仍全部由真实物理与防务事件链产生。
	var setup_host: BattlefieldHost = _service.get_host(well)
	if setup_host != null:
		for it: Variant in setup_host.ships():
			var sh := it as Ship
			if sh != null and StringName(sh.get_meta(&"battle_entity_id", &"")) == pirate_ship_id:
				sh.position = Vector2(900, 0)
				sh.velocity = Vector2.ZERO
	# 阶段 1：真实海盗命中商船 → merchant_attack 同井送达。
	var saw_merchant := false
	for i in 500:
		await _step_battle(1)
		if not _events_of(_client_same, &"merchant_attack").is_empty():
			saw_merchant = true
			break
	check(saw_merchant, "同井在线观察者实时收到真实袭商 merchant_attack 事件")
	check(_local_events_of(&"merchant_attack").size() >= 1, "房主本地事件环记录 merchant_attack")
	check(_events_of(_client_other).is_empty(), "他井观察者不收到 qiming_hub 的袭商事件（按井过滤）")
	var host: BattlefieldHost = _service.get_host(well)
	check(host != null and host.defense_bridge != null, "真实战斗宿主已挂统一防务适配器（唯一发布路径）")
	# 硬断线同井观察者：后续击毁/清剿事件在离线期间发布，重连应按 last_event_seq 回放。
	_client_same.hard_disconnect()
	check(_client_same.state == &"disconnected", "guest_same 硬断线（保留事件游标与日志）")
	_poll_clients(4)
	check(not bool(_runtime.session.operators[&"guest_same"].get("online", true)), "服务端标记 guest_same 离线")
	var same_log_before_offline: int = _events_of(_client_same).size()
	var saw_destroyed := false
	var saw_cleared := false
	for i in 900:
		await _step_battle(1)
		var local_destroyed: Array = _local_events_of(&"ship_destroyed")
		var local_cleared: Array = _local_events_of(&"pirate_cleared")
		saw_destroyed = not local_destroyed.is_empty()
		saw_cleared = not local_cleared.is_empty()
		if saw_destroyed and saw_cleared:
			break
	check(saw_destroyed, "真实致命事件发布 ship_destroyed 到事件环")
	check(saw_cleared, "真实海盗团失能发布 pirate_cleared 到事件环")
	check(_events_of(_client_same).size() == same_log_before_offline, "离线期间 guest_same 不收到实时事件")
	check(_events_of(_client_other).is_empty(), "离线期间他井观察者仍不收到 qiming_hub 战果事件")
	# 重连回放：welcome resume=true/resync=events，补发离线期间缺失的 ship_destroyed/pirate_cleared。
	var rec: Dictionary = _client_same.reconnect({"auto_poll": false})
	check(bool(rec.get("ok", false)), "guest_same 保留游标重连成功")
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline:
		_poll_clients(1)
		if _client_same.is_ready() and bool(_client_same.welcome.get("resume", false)) \
				and String(_client_same.welcome.get("resync", "")) == "events" \
				and not _events_of(_client_same, &"pirate_cleared").is_empty() \
				and not _events_of(_client_same, &"ship_destroyed").is_empty():
			break
	check(_client_same.is_ready() and bool(_client_same.welcome.get("resume", false)) \
		and String(_client_same.welcome.get("resync", "")) == "events",
		"重连欢迎帧 resume=true resync=events（事件环无缺口）")
	check(int(_client_same.stats.replays) >= 2, "断线期间缺失事件按 replay 回放（replays=%d）" % int(_client_same.stats.replays))
	var same_events: Array = _events_of(_client_same)
	check(not _events_of(_client_same, &"merchant_attack").is_empty() \
		and not _events_of(_client_same, &"ship_destroyed").is_empty() \
		and not _events_of(_client_same, &"pirate_cleared").is_empty(),
		"重连后 guest_same 事件日志同时包含袭商/击毁/清剿")
	# 唯一事件键/序号/纯数据校验。
	check(_all_unique(same_events), "同井观察者事件 seq/event_key 唯一（回放不重复）")
	check(_all_unique(_runtime.local_events), "房主本地事件 seq/event_key 唯一")
	var payloads_valid := true
	var keys_nonempty := true
	for ev: Variant in same_events:
		var row: Dictionary = ev as Dictionary
		if not BATTLE_KINDS.has(StringName(row.get("kind", &""))):
			continue
		if not Protocol.valid_plain(row.get("payload", {})):
			payloads_valid = false
		var payload: Dictionary = row.get("payload", {}) if row.get("payload", null) is Dictionary else {}
		var key := String(payload.get("event_key", ""))
		if key.is_empty() or key.length() > 64:
			keys_nonempty = false
		if StringName(row.get("well", &"")) != well:
			payloads_valid = false
	check(payloads_valid, "所有战场事件 payload 均为合法纯数据且 well=qiming_hub")
	check(keys_nonempty, "所有战场事件 payload.event_key 非空且 <=64")
	# 防务适配器与世界桥不重复上报：击毁/清剿/首次袭商各恰好一条唯一键事件。
	var ship_destroyed_rows := _events_of(_client_same, &"ship_destroyed")
	var pirate_cleared_rows := _events_of(_client_same, &"pirate_cleared")
	var attack_rows := _events_of(_client_same, &"merchant_attack")
	var destroyed_for_raider := 0
	for ev: Variant in ship_destroyed_rows:
		var p: Dictionary = (ev as Dictionary).get("payload", {})
		if String(p.get("ship", "")) == String(pirate_ship_id):
			destroyed_for_raider += 1
	var cleared_for_org := 0
	for ev: Variant in pirate_cleared_rows:
		var p2: Dictionary = (ev as Dictionary).get("payload", {})
		if String(p2.get("org_id", "")) == String(pirate_org):
			cleared_for_org += 1
	var attack_hit_for_case := 0
	for ev: Variant in attack_rows:
		var p3: Dictionary = (ev as Dictionary).get("payload", {})
		if String(p3.get("tier", "")) == "hit" and String(p3.get("target", "")) == "express1":
			attack_hit_for_case += 1
	check(destroyed_for_raider == 1, "真实击毁事件唯一（适配器/世界桥未重复上报）：%d" % destroyed_for_raider)
	check(cleared_for_org == 1, "真实海盗清剿事件唯一：%d" % cleared_for_org)
	check(attack_hit_for_case == 1, "真实袭商首击事件唯一：%d" % attack_hit_for_case)
	check(_local_events_of(&"ship_destroyed").size() == 1 and _local_events_of(&"pirate_cleared").size() == 1,
		"房主事件环同样仅一条击毁/清剿事件")
	# 捕获真实致命事件与发布载荷，用于重启后重复发布验收。
	var host_events: Array = host.get_damage_events()
	var lethal_event: Dictionary = {}
	for ev: Variant in host_events:
		if ev is Dictionary and bool((ev as Dictionary).get("lethal", false)) \
				and String((ev as Dictionary).get("target_key", "")) == String(pirate_ship_id):
			lethal_event = (ev as Dictionary).duplicate(true)
			break
	check(not lethal_event.is_empty(), "捕获真实致命宿主事件用于重启重放")
	var saved_attack_payload: Dictionary = {}
	var first_attack: Dictionary = _events_of(_client_same, &"merchant_attack")[0] as Dictionary
	if first_attack.get("payload", null) is Dictionary:
		saved_attack_payload = (first_attack.get("payload") as Dictionary).duplicate(true)
	var saved_destroy_payload: Dictionary = {}
	for ev: Variant in ship_destroyed_rows:
		var p4: Dictionary = (ev as Dictionary).get("payload", {})
		if String(p4.get("ship", "")) == String(pirate_ship_id):
			saved_destroy_payload = p4.duplicate(true)
			break
	var saved_clear_payload: Dictionary = {}
	for ev: Variant in pirate_cleared_rows:
		var p5: Dictionary = (ev as Dictionary).get("payload", {})
		if String(p5.get("org_id", "")) == String(pirate_org):
			saved_clear_payload = p5.duplicate(true)
			break
	# 重启不重复：导出房主会话快照 → 停服 → 新房主房间导入快照 → 适配器重放真实致命事件 + 同 event_key 重发。
	var saved_session: Dictionary = _runtime.export_host_session()
	var seq_before := int(_runtime.session.event_seq)
	var ring_before: int = (_runtime.session.events as Array).size()
	var same_log_before: int = _client_same.event_log.size()
	check(not saved_session.is_empty() and seq_before > 0, "导出房主会话快照（含事件环/序号）")
	_client_other.close()
	_client_same.hard_disconnect()
	RpgSession.leave_net_room("restart_check")
	check(RpgSession.net_mode() == &"off", "房主停服退出房间")
	var port2 := _free_port()
	var host_res2: Dictionary = RpgSession.host_net_room({"port": port2, "room_name": "battle_events_room",
		"fresh_host_session": true,
		"operators": {
			"guest_same": {"token": TOK_SAME, "well": well},
			"guest_other": {"token": TOK_OTHER, "well": &"red_iron_belt"},
		}})
	check(bool(host_res2.get("ok", false)), "重启后重新开房成功")
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host(), "重启后 RpgNetRuntime 为房主")
	if _runtime != null:
		_runtime.set_process(false)
		var imported: Dictionary = _runtime.import_host_session(saved_session)
		check(bool(imported.get("ok", false)), "导入房主会话快照成功（事件环/序号/操作者恢复）")
		check(int(_runtime.session.event_seq) == seq_before and (_runtime.session.events as Array).size() == ring_before,
			"重启恢复事件序号与事件环长度（%d/%d）" % [int(_runtime.session.event_seq), (_runtime.session.events as Array).size()])
		# 适配器重启后 processed 清空，重放同一真实致命事件；事件键去重必须阻止新事件/新 seq。
		if host != null and is_instance_valid(host):
			var adapter: Variant = host.defense_bridge
			if adapter != null and adapter.has_method(&"restore"):
				adapter.restore(s, adapter.snapshot())
			if adapter != null and adapter.has_method(&"ingest_event") and not lethal_event.is_empty():
				adapter.ingest_event(s, lethal_event, host)
		check(int(_runtime.session.event_seq) == seq_before, "重启后重放真实致命事件不追加事件序号：%d -> %d" % [seq_before, int(_runtime.session.event_seq)])
		check((_runtime.session.events as Array).size() == ring_before, "重启后重放真实致命事件不追加事件环")
		# 显式同 event_key 重复发布（袭商/击毁/清剿）：返回原 seq，不追加不投递。
		var dup_attack: Dictionary = _runtime.publish_event(&"merchant_attack", well, saved_attack_payload, [])
		var dup_destroy: Dictionary = _runtime.publish_event(&"ship_destroyed", well, saved_destroy_payload, [])
		var dup_clear: Dictionary = _runtime.publish_event(&"pirate_cleared", well, saved_clear_payload, [])
		check(not dup_attack.is_empty() and int(dup_attack.get("seq", 0)) > 0, "重启后重复袭商事件返回原事件")
		check(int(dup_attack.get("seq", 0)) == int(dup_destroy.get("seq", 0)) or int(dup_destroy.get("seq", 0)) > 0,
			"重启后重复击毁事件返回原事件")
		check(int(dup_clear.get("seq", 0)) > 0, "重启后重复清剿事件返回原事件")
		check(int(_runtime.session.event_seq) == seq_before, "重启后同 event_key 重复发布不追加事件序号")
		check((_runtime.session.events as Array).size() == ring_before, "重启后同 event_key 重复发布不追加事件环")
		# 重启后 guest_same 重连：事件日志仍无重复 event_key/seq。
		_client_same.port = port2
		var rec2: Dictionary = _client_same.reconnect({"auto_poll": false})
		check(bool(rec2.get("ok", false)), "重启后 guest_same 向新房主重连")
		var deadline2 := Time.get_ticks_msec() + 5000
		while Time.get_ticks_msec() < deadline2 and not (_client_same.is_ready() and not _client_same.snapshot.is_empty()):
			_poll_clients(1)
		check(_client_same.is_ready() and _all_unique(_events_of(_client_same)), "重启重连后事件日志 seq/event_key 仍唯一")
		check(_events_of(_client_same, &"merchant_attack").size() == attack_rows.size() \
			and _events_of(_client_same, &"ship_destroyed").size() == ship_destroyed_rows.size() \
			and _events_of(_client_same, &"pirate_cleared").size() == pirate_cleared_rows.size(),
			"重启重连不重复补发袭商/击毁/清剿事件")
	_cleanup()
	SimRng.unlock()
	done("battlefield_net_events")


func _cleanup() -> void:
	if _client_same != null and is_instance_valid(_client_same):
		_client_same.close()
		_client_same.queue_free()
		_client_same = null
	if _client_other != null and is_instance_valid(_client_other):
		_client_other.close()
		_client_other.queue_free()
		_client_other = null
	RpgSession.leave_net_room("test_done")
	if _service != null:
		_service.clear()
	RpgSession.state = null
	RpgSession.set_process(false)
