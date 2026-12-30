extends "res://scripts/test/counted_check_tree.gd"

## 真实 RPG 会话双进程验收端点（由 tools/testing/rpg_net/run_session.py 启动：每端独立 Godot 进程 + 独立 HOME 临时用户目录）。
##   RPG_SESSION_ROLE=host|client、RPG_SESSION_PORT、RPG_SESSION_OPERATOR、RPG_SESSION_TOKEN、
##   RPG_SESSION_HOST_MS、RPG_SESSION_WATCHDOG_MS。
## 房主：正常新游戏入口进井（GravityWellGround + 真实 BattlefieldHost），RpgSession 自动 _process 以真实时间推进唯一权威
##   UniverseState，runtime 把 RpgAuthoritySession 精确对齐到 absolute_tick；接待真实 ENet 客户端，验证按井实际快照、
##   ShipCommand 驱动真实舰船、断线托管受击不删船、重连保留 HP、guest 真实军令、房主平板网关序号+版本与版本冲突。
## 客户端：RpgSession.join_net_room 加入后 RpgSession.state 恒为 null（不持有/不推进本地权威世界），只读快照投影；
##   发送 ShipCommand 推动房主真实舰船并看到快照更新；硬断线→重连先快照后补事件；经权威提交军令/过期版本/越权。
## 两端各输出一行 `RPG_SESSION_RESULT <json>`，驱动进程做跨端一致性断言。
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

func _run() -> void:
	var watchdog_ms := int(_env("RPG_SESSION_WATCHDOG_MS", "26000"))
	create_timer(float(watchdog_ms) / 1000.0).timeout.connect(func() -> void:
		print("RPG_SESSION_TIMEOUT ", _env("RPG_SESSION_ROLE", ""))
		quit(3))
	var role := _env("RPG_SESSION_ROLE", "")
	if role == "host":
		await _run_host()
	elif role == "client":
		await _run_client()
	else:
		print("RPG_SESSION_ERROR unknown role ", role)
		quit(2)

func _env(key: String, fallback: String) -> String:
	var value := OS.get_environment(key)
	return value if not value.is_empty() else fallback

func _clean(value: Variant) -> Variant:
	match typeof(value):
		TYPE_STRING_NAME:
			return String(value)
		TYPE_VECTOR2:
			var vec: Vector2 = value
			return [vec.x, vec.y]
		TYPE_DICTIONARY:
			var out := {}
			for k in (value as Dictionary):
				out[String(k)] = _clean((value as Dictionary)[k])
			return out
		TYPE_ARRAY:
			var arr: Array = []
			for item in (value as Array):
				arr.append(_clean(item))
			return arr
	return value

func _meta_str(obj: Object, key: StringName) -> String:
	return String(obj.get_meta(key)) if obj != null and obj.has_meta(key) else ""

func _find_host_ship(host_ground: BattlefieldHost, ship_id: StringName) -> Ship:
	for sh in host_ground.ships():
		if sh != null and is_instance_valid(sh) and StringName(_meta_str(sh, &"rpg_net_ship")) == ship_id:
			return sh
	return null

func _snapshot_row(snap: Dictionary, ship_id: StringName) -> Dictionary:
	for row in snap.get("ships", []):
		if row is Dictionary and StringName(row.get("id", &"")) == ship_id:
			return row
	return {}

func _find_order_by_actor(d: RpgDefense, actor: StringName) -> int:
	for oid in d.orders.orders:
		var order: Dictionary = d.orders.orders[oid]
		if StringName(order.get("issuer", &"")) == actor and StringName(order.get("org", &"")) == &"qiming_guard":
			return int(oid)
	return 0

func _gateway_issue(s: UniverseState, d: RpgDefense, actor: StringName, org_id: StringName, segments: Variant, options: Dictionary, target_version: int = -1) -> Dictionary:
	return Gateway.issue_order(s, d, actor, org_id, segments, options, target_version)

# ---------------------------------------------------------------------------
# HOST

func _run_host() -> void:
	var run_start := Time.get_ticks_msec()
	var port := int(_env("RPG_SESSION_PORT", "46500"))
	var operator := _env("RPG_SESSION_OPERATOR", "guest")
	var token := _env("RPG_SESSION_TOKEN", "tok_guest")
	var op_name := StringName(operator)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 90:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null, "host: 正常新游戏入口直接进井（GravityWellGround/前景宿主/玩家舰就绪）")
	if ground == null or ground._battle_host == null:
		done("rpg_net_session_host")
		return
	var s: UniverseState = RpgSession.state
	var d: RpgDefense = s.defense
	s.governance.governments[&"qiming_civil"].leader = &"player"
	s.military.qiming_guard.commander = op_name
	check(RpgSession.is_processing(), "host: RpgSession 自动时钟开启（真实时间推进唯一权威世界）")
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "real_dual",
		"operators": {operator: {"token": token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 1.5})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "host: RpgSession.host_net_room 正常开房成功")
	check(String(res.get("bind", "")) == "127.0.0.1" and not bool(res.get("lan", true)), "host: 默认只绑定回环 127.0.0.1（LAN 需显式选择）")
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host(), "host: 运行时为房主模式")
	if rt == null or not rt.is_host():
		done("rpg_net_session_host")
		return
	var session: Variant = rt.session
	var host_ground: BattlefieldHost = ground._battle_host
	print("RPG_SESSION_HOST_READY ", JSON.stringify({"port": port, "pid": OS.get_process_id(), "tick": int(session.tick)}))
	var ship_id := StringName(operator + "_ship")
	# 1) 等待 guest 加入并生成真实舰船
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 9000 and not (session.is_operator_online(op_name) and rt.port_obj._net_ships.has(ship_id)):
		await process_frame
	var guest_ship: Ship = _find_host_ship(host_ground, ship_id)
	check(session.is_operator_online(op_name) and guest_ship != null and is_instance_valid(guest_ship), "host: 真实 ENet 客户端 guest 加入并在房主井宿主生成 guest_ship")
	if guest_ship == null:
		done("rpg_net_session_host")
		return
	var start_pos := guest_ship.position
	var start_tick := int(session.tick)
	# 2) 等 guest ShipCommand 生效（真实舰船移动）
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000 and not (guest_ship.position.distance_to(start_pos) > 12.0 and guest_ship.velocity.x > 8.0):
		await process_frame
	check(guest_ship.position.distance_to(start_pos) > 12.0 and guest_ship.velocity.x > 8.0, "host: guest ShipCommand 经权威会话驱动真实舰船移动（位移 %.1f, vx=%.1f）" % [guest_ship.position.distance_to(start_pos), guest_ship.velocity.x])
	check(int(session.tick) > start_tick and int(s.absolute_tick()) >= int(session.tick) and int(session.stats.ticks) > 0, "host: 权威会话 tick 跟随唯一权威时钟 absolute_tick（session=%d, state=%d）" % [int(session.tick), int(s.absolute_tick())])
	var snap_row := _snapshot_row(rt.local_snapshot, ship_id)
	check(not snap_row.is_empty() and snap_row.has("x") and snap_row.has("y") and bool(snap_row.get("online", false)) and not bool(snap_row.get("viewer_controls", true)) and StringName(snap_row.get("control", &"")) == &"player", "host: 按井实际快照含 guest_ship（真实坐标、在线、控制 player、非房主本人 viewer_controls=false）")
	var online_snapshot: Dictionary = rt.local_snapshot.duplicate(true)
	# 2.5) 房主平板网关先做一次驻防下限调整（min_ships=1）：既验证平板命令走序号+版本，
	#      也产生同井可靠事件让客户端事件游标 > 0（重连走“快照 + 缺失事件回放”），并让卫队守站舰 B 可被长官调出。
	var early_g: Dictionary = Gateway.garrison_update(s, d, &"player", &"qiming_station", {"min_ships": 1})
	var early_seq := int(early_g.get("seq", 0))
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 4000 and not rt.local_receipts.has(early_seq):
		await process_frame
	var early_receipt: Dictionary = rt.local_receipts.get(early_seq, {})
	check(bool(early_receipt.get("ok", false)) and int(early_receipt.get("target_version", -1)) == 0 and int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "host: 房主平板网关驻防设置（min_ships=1）按序号+目标版本提交成功")
	await create_timer(0.35).timeout
	# 3) 等 guest 硬断线：托管不删船、继续受击
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 9000 and session.is_operator_online(op_name):
		await process_frame
	check(not session.is_operator_online(op_name) and StringName(session.operators[op_name].control_mode) == &"autopilot_evacuate", "host: 检测 guest 断线并转 autopilot_evacuate")
	# 断线事件使本井变脏，房主本地观察者应很快收到 offline/autopilot_evacuate 快照（重连前验证）。
	var off_row: Dictionary = {}
	for i in 40:
		await process_frame
		off_row = _snapshot_row(rt.local_snapshot, ship_id)
		if not off_row.is_empty() and not bool(off_row.get("online", true)) and StringName(off_row.get("control", &"")) == &"autopilot_evacuate":
			break
	check(not off_row.is_empty() and not bool(off_row.get("online", true)) and StringName(off_row.get("control", &"")) == &"autopilot_evacuate" and int(off_row.get("hp", -1)) > 0, "host: 房主按井快照显示离线舰 online=false control=autopilot_evacuate（HP=%d，仍在 ships）" % int(off_row.get("hp", -1)))
	await process_frame
	var off_pos := guest_ship.position
	var off_hp := int(guest_ship.hp)
	var off_shield := float(guest_ship.shield)
	await create_timer(1.6).timeout
	var after_hp := int(guest_ship.hp)
	var after_shield := float(guest_ship.shield)
	var after_pos := guest_ship.position
	check(is_instance_valid(guest_ship) and not guest_ship.is_dead and host_ground.ships().has(guest_ship), "host: 断线托管期间 guest_ship 保留在真实井宿主且存活（未因掉线移除）")
	check(float(after_hp) + after_shield < float(off_hp) + off_shield - 1.0, "host: 断线托管期间继续受击（HP+盾 %.1f -> %.1f）" % [float(off_hp) + off_shield, float(after_hp) + after_shield])
	check(after_pos.distance_to(off_pos) > 9.0, "host: 托管撤离驾驶员驱动真实舰船向外移动（位移 %.1f）" % after_pos.distance_to(off_pos))
	# 4) 等 guest 重连：恢复控制、保留受击后 HP
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 9000 and not (session.is_operator_online(op_name) and StringName(session.operators[op_name].control_mode) == &"player"):
		await process_frame
	check(session.is_operator_online(op_name) and int(session.stats.reconnects) >= 1, "host: guest 重连恢复在线（reconnects=%d）" % int(session.stats.reconnects))
	var rec_row: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 3000:
		await process_frame
		rec_row = _snapshot_row(rt.local_snapshot, ship_id)
		if not rec_row.is_empty() and bool(rec_row.get("online", false)) and StringName(rec_row.get("control", &"")) == &"player":
			break
	check(not rec_row.is_empty() and bool(rec_row.get("online", false)) and StringName(rec_row.get("control", &"")) == &"player" and int(rec_row.get("hp", -1)) == int(guest_ship.hp), "host: 重连后按井快照恢复 online=true control=player 且保留受击后 HP=%d" % int(guest_ship.hp))
	check(StringName(rt.port_obj.ship_control.get(ship_id, &"")) == &"player", "host: 重连后端口控制恢复 player")
	# 5) 等 guest 真实军令提交成功
	t0 = Time.get_ticks_msec()
	var guest_order_id := 0
	while Time.get_ticks_msec() - t0 < 9000:
		guest_order_id = _find_order_by_actor(d, op_name)
		if guest_order_id > 0:
			break
		await process_frame
	check(guest_order_id > 0 and int(d.ships[&"qiming_guard_b"].order_id) == guest_order_id, "host: guest 军令由真实 RpgDefense 提交成功（order_id=%d，预留 qiming_guard_b）" % guest_order_id)
	# 6) 房主平板网关（序号+目标版本）与过期版本冲突
	var base_next := int(d.orders.next_id)
	var player_segs := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 300}]
	var gw: Dictionary = _gateway_issue(s, d, &"player", &"qiming_guard", player_segs, {"title": "房主平板巡逻"})
	var gw_seq := int(gw.get("seq", 0))
	check(bool(gw.get("queued", false)) and gw_seq > 0, "host: 房主平板网关提交入队（seq=%d，提交前不立即改军令簿）" % gw_seq)
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 4000 and not rt.local_receipts.has(gw_seq):
		await process_frame
	var gw_receipt: Dictionary = rt.local_receipts.get(gw_seq, {})
	check(bool(gw_receipt.get("ok", false)) and int(gw_receipt.get("target_version", -1)) == base_next and int(gw_receipt.get("result", {}).get("order_id", 0)) == base_next, "host: 房主平板网关军令按序号+目标版本提交成功（seq=%d, target_version=%d, order #%d）" % [gw_seq, base_next, base_next])
	var stale_gw: Dictionary = _gateway_issue(s, d, &"player", &"qiming_guard", player_segs, {}, base_next)
	var stale_seq := int(stale_gw.get("seq", 0))
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 4000 and not rt.local_receipts.has(stale_seq):
		await process_frame
	var stale_receipt: Dictionary = rt.local_receipts.get(stale_seq, {})
	check(not bool(stale_receipt.get("ok", true)) and StringName(stale_receipt.get("code", &"")) == &"version_conflict" and int(stale_receipt.get("state", {}).get("next_order_id", -1)) == base_next + 1, "host: 平板过期目标版本被拒 version_conflict 并附当前版本 %d" % (base_next + 1))
	# 7) 保持房间运行到 host_ms，供 guest 完成全部检查。
	var host_ms := int(_env("RPG_SESSION_HOST_MS", "15000"))
	var remaining := host_ms - (Time.get_ticks_msec() - run_start)
	if remaining > 0:
		await create_timer(float(remaining) / 1000.0).timeout
	var guest_alive_end := guest_ship != null and is_instance_valid(guest_ship) and not guest_ship.is_dead
	var guest_hp_end := int(guest_ship.hp) if guest_ship != null and is_instance_valid(guest_ship) else 0
	var guest_pos_end: Array = [guest_ship.position.x, guest_ship.position.y] if guest_ship != null and is_instance_valid(guest_ship) else []
	var summary := {"role": "host", "ok": true, "port": port, "operator": operator,
		"session_tick": int(session.tick), "state_tick": int(s.absolute_tick()),
		"guest_order_id": guest_order_id, "player_order_id": base_next, "player_order_version": base_next,
		"offline_hp_after": after_hp, "offline_shield_after": after_shield,
		"reconnect_hp": int(rec_row.get("hp", -1)), "reconnect_shield": float(rec_row.get("shield", -1.0)),
		"guest_ship_hp_end": guest_hp_end, "guest_ship_alive_end": guest_alive_end, "guest_ship_pos": guest_pos_end,
		"stats": _clean(session.stats), "network": _clean(rt.server.network_stats),
		"local_snapshot": _clean(rt.local_snapshot), "online_snapshot": _clean(online_snapshot),
		"checks": checks, "failures": failures}
	print("RPG_SESSION_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_done")
	await create_timer(0.3).timeout
	done("rpg_net_session_host")

# ---------------------------------------------------------------------------
# CLIENT

func _run_client() -> void:
	var port := int(_env("RPG_SESSION_PORT", "46500"))
	var operator := _env("RPG_SESSION_OPERATOR", "guest")
	var token := _env("RPG_SESSION_TOKEN", "tok_guest")
	var op_name := StringName(operator)
	var ship_id := StringName(operator + "_ship")
	var res: Dictionary = RpgSession.join_net_room("127.0.0.1", port, operator, token, {"client": "session_endpoint_client"})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "client", "client: RpgSession.join_net_room 正常入房（本机回环）")
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_client(), "client: 运行时为客户端模式")
	check(RpgSession.state == null and RpgSession.net_client_active, "client: 入房后 RpgSession.state 为空且标记 net_client_active（不持有本地权威世界）")
	if rt == null or not rt.is_client():
		done("rpg_net_session_client")
		return
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 9000 and not (rt.is_client_ready() and not rt.view.snapshot.is_empty()):
		await process_frame
	check(rt.is_client_ready() and not rt.view.snapshot.is_empty(), "client: 握手就绪并收到首份按井实际快照")
	if not rt.is_client_ready() or rt.view.snapshot.is_empty():
		done("rpg_net_session_client")
		return
	var v: Variant = rt.client_view()
	check(StringName(v.welcome.get("operator", &"")) == op_name and String(v.welcome.get("resync", "")) == "full" and StringName(v.welcome.get("ship", &"")) == ship_id, "client: welcome 绑定 operator=%s ship=%s resync=full" % [operator, String(ship_id)])
	check(StringName(v.well) == &"qiming_hub" and int(v.tick) > 0, "client: 快照为本井 qiming_hub 且 tick=%d（来自房主唯一权威时钟）" % int(v.tick))
	var own: Dictionary = v.ship(ship_id)
	check(not own.is_empty() and own.has("x") and own.has("y") and int(own.get("hp", 0)) > 0 and bool(own.get("alive", false)) and bool(own.get("viewer_controls", false)) and StringName(own.get("operator", &"")) == op_name, "client: 本人舰 %s 在按井实际快照中（真实坐标/HP/可操作/操作者=guest）" % String(ship_id))
	var host_row: Dictionary = v.ship(&"player")
	check(not host_row.is_empty() and StringName(host_row.get("operator", &"")) == &"player" and bool(host_row.get("online", false)) and not bool(host_row.get("viewer_controls", true)), "client: 快照含房主舰 player（online、viewer_controls=false）")
	check(v.operators.has(&"player") and v.operators.has(op_name) and v.online_operators().has(&"player") and v.online_operators().has(op_name), "client: 本井操作者在线列表含 player 与 guest")
	check(int(v.orders_next_id) > 0, "client: 快照携带军令簿版本 orders_next_id=%d" % int(v.orders_next_id))
	# 客户端不推进本地权威世界：等待 0.4 秒真实帧，本地无 UniverseState，tick 只随房主快照增长。
	var tick_first := int(v.tick)
	var t1 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t1 < 400:
		await process_frame
	check(RpgSession.state == null and RpgSession.net_client_active and RpgSession.net_mode() == &"client", "client: 0.4 秒后本地仍无 UniverseState（客户端不推进本地权威世界）")
	check(int(v.tick) > tick_first, "client: 快照 tick 随房主权威时钟前进（%d -> %d）" % [tick_first, int(v.tick)])
	# ShipCommand：推动房主真实舰船，快照随之更新
	var start_x := float(v.ship(ship_id).get("x", 0.0))
	var sent: Dictionary = rt.send_ship_command(ship_id, {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0})
	check(bool(sent.get("ok", false)) and int(sent.get("seq", 0)) == 1, "client: 发送 ShipCommand（seq=1）")
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 6000 and not (bool(v.last_ship_ack().get("ok", false)) and float(v.ship(ship_id).get("x", start_x)) > start_x + 12.0):
		await process_frame
	check(bool(v.last_ship_ack().get("ok", false)) and StringName(v.last_ship_ack().get("ship", &"")) == ship_id and StringName(v.last_ship_ack().get("operator", &"")) == op_name, "client: 收到 ShipCommand 回执 ok（ship=%s, operator=guest）" % String(ship_id))
	check(float(v.ship(ship_id).get("x", start_x)) > start_x + 12.0, "client: 按井快照显示本人舰真实位移（x %.1f -> %.1f）" % [start_x, float(v.ship(ship_id).get("x", start_x))])
	# 断线前先收到至少一条房主可靠事件（房主平板驻防设置），让客户端事件游标 > 0，重连走“快照 + 缺失事件回放”。
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 6000 and int(v.event_seq) == 0:
		await process_frame
	check(int(v.event_seq) > 0 and v.event_kinds().has(&"garrison_updated"), "client: 断线前收到房主权威事件 garrison_updated（event_seq=%d）" % int(v.event_seq))
	# 硬断线：保留游标，等房主托管受击后重连
	var pre_ship: Dictionary = v.ship(ship_id)
	var hp_before := float(pre_ship.get("hp", 0)) + float(pre_ship.get("shield", 0.0))
	rt.hard_disconnect_client()
	check(not bool(v.connected) and rt.client != null and rt.client.state == &"disconnected", "client: 模拟硬断线（保留 last_event_seq 与事件日志）")
	await create_timer(2.2).timeout
	check(RpgSession.state == null, "client: 断线等待期间本地仍无 UniverseState")
	var rec: Dictionary = rt.reconnect_room()
	check(bool(rec.get("ok", false)), "client: 发起重连")
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 9000 and not (rt.is_client_ready() and bool(v.welcome.get("resume", false)) and String(v.welcome.get("resync", "")) == "events" and bool(v.ship(ship_id).get("online", false)) and v.events.size() > 0):
		await process_frame
	check(rt.is_client_ready() and bool(v.welcome.get("resume", false)) and String(v.welcome.get("resync", "")) == "events", "client: 重连欢迎帧 resume=true resync=events")
	var rec_own: Dictionary = v.ship(ship_id)
	check(not rec_own.is_empty() and bool(rec_own.get("online", false)) and StringName(rec_own.get("control", &"")) == &"player" and bool(rec_own.get("viewer_controls", false)), "client: 重连首份快照恢复本人舰在线/控制 player/可操作")
	var hp_only_after := float(rec_own.get("hp", 0))
	var shield_after := float(rec_own.get("shield", 0.0))
	var hp_after := hp_only_after + shield_after
	check(hp_after < hp_before - 1.0, "client: 重连快照保留断线托管受击后的 HP+盾（%.1f -> %.1f）" % [hp_before, hp_after])
	check(v.event_kinds().has(&"operator_offline") and int(v.replay_events) >= 1, "client: 重连补发断线期间缺失事件 operator_offline（replay=%d）" % int(v.replay_events))
	check(int(v.event_seq) >= int(v.welcome.get("event_seq", 0)) and v.ready, "client: 重连后事件游标与欢迎帧一致（event_seq=%d）" % int(v.event_seq))
	# 重连后 ShipCommand 继续可用（序号按 welcome.next_ship_seq 对齐）
	var y_before := float(v.ship(ship_id).get("y", 0.0))
	var s2: Dictionary = rt.send_ship_command(ship_id, {"aim": Vector2(0, -1), "thrusting": true, "thrust_strength": 1.0})
	check(bool(s2.get("ok", false)) and int(s2.get("seq", 0)) == 2, "client: 重连后 ShipCommand 序号对齐 welcome.next_ship_seq（seq=%d）" % int(s2.get("seq", 0)))
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 6000 and not (bool(v.last_ship_ack().get("ok", false)) and int(v.last_ship_ack().get("seq", 0)) == 2 and float(v.ship(ship_id).get("y", y_before)) < y_before - 8.0):
		await process_frame
	check(bool(v.last_ship_ack().get("ok", false)) and int(v.last_ship_ack().get("seq", 0)) == 2 and float(v.ship(ship_id).get("y", y_before)) < y_before - 8.0, "client: 重连后 ShipCommand 生效且快照 y 沿 -y 移动（%.1f -> %.1f）" % [y_before, float(v.ship(ship_id).get("y", y_before))])
	# guest 经权威提交军令（真实 RpgDefense）
	var target := int(v.orders_next_id)
	var segs_b := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_b"], "duration_ticks": 300}]
	var order_send: Dictionary = rt.submit_command(&"military_order", {"org": &"qiming_guard", "segments": segs_b, "options": {"title": "guest 巡逻"}}, target)
	check(bool(order_send.get("ok", false)) and bool(order_send.get("queued", true)) and int(order_send.get("seq", 0)) == 1, "client: 经权威提交军令（seq=1, target_version=%d）" % target)
	var order_receipt: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000:
		order_receipt = v.last_receipt_for(int(order_send.get("seq", 0)))
		if not order_receipt.is_empty():
			break
		await process_frame
	var order_id := int(order_receipt.get("result", {}).get("order_id", 0))
	check(bool(order_receipt.get("ok", false)) and StringName(order_receipt.get("operator", &"")) == op_name and order_id > 0, "client: guest 军令提交成功，回执 operator=guest order_id=%d" % order_id)
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000 and not (int(v.orders_next_id) == order_id + 1 and int(v.ship(&"qiming_guard_b").get("order_id", 0)) == order_id):
		await process_frame
	check(int(v.orders_next_id) == order_id + 1 and int(v.ship(&"qiming_guard_b").get("order_id", 0)) == order_id, "client: 收到刷新后的按井快照（orders_next_id=%d，qiming_guard_b.order_id=%d）" % [int(v.orders_next_id), int(v.ship(&"qiming_guard_b").get("order_id", 0))])
	# 过期目标版本被拒 version_conflict 并附当前状态
	var old_send: Dictionary = rt.submit_command(&"military_order", {"org": &"qiming_guard", "segments": segs_b}, order_id)
	var old_receipt: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000:
		old_receipt = v.last_receipt_for(int(old_send.get("seq", 0)))
		if not old_receipt.is_empty():
			break
		await process_frame
	var conflict_next := int(old_receipt.get("state", {}).get("next_order_id", -1))
	check(not bool(old_receipt.get("ok", true)) and StringName(old_receipt.get("code", &"")) == &"version_conflict" and conflict_next >= order_id + 1 and conflict_next <= int(v.orders_next_id), "client: 旧目标版本 %d 被拒 version_conflict 并附当前 next_order_id=%d（最新快照 v%d）" % [order_id, conflict_next, int(v.orders_next_id)])
	# 越权：guest 修改政府驻防被拒 forbidden
	var g_send: Dictionary = rt.submit_command(&"garrison_update", {"station": &"qiming_station", "data": {"min_ships": 1}}, int(v.garrison_versions.get("qiming_station", 0)))
	var g_receipt: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000:
		g_receipt = v.last_receipt_for(int(g_send.get("seq", 0)))
		if not g_receipt.is_empty():
			break
		await process_frame
	check(not bool(g_receipt.get("ok", true)) and StringName(g_receipt.get("code", &"")) == &"forbidden" and StringName(g_receipt.get("operator", &"")) == op_name, "client: guest 修改政府驻防被拒 forbidden（操作者=guest）")
	var summary := {"role": "client", "ok": true, "operator": operator, "ship_id": String(ship_id),
		"tick": int(v.tick), "orders_next_id": int(v.orders_next_id), "order_id": order_id,
		"order_seq": int(order_send.get("seq", 0)), "order_ok": bool(order_receipt.get("ok", false)),
		"hp_before": hp_before, "hp_after": hp_after, "hp_only_after": hp_only_after, "shield_after": shield_after, "replay_events": int(v.replay_events),
		"event_kinds": _clean(v.event_kinds()), "ship_x": float(v.ship(ship_id).get("x", 0.0)), "ship_y": float(v.ship(ship_id).get("y", 0.0)),
		"welcome": _clean(v.welcome), "ship_ids": _clean(v.ship_ids()),
		"local_state_null": RpgSession.state == null, "checks": checks, "failures": failures}
	print("RPG_SESSION_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("client_done")
	await process_frame
	done("rpg_net_session_client")
