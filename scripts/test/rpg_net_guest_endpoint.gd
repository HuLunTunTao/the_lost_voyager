extends "res://scripts/test/counted_check_tree.gd"

## 真实 RPG 会话来宾只读重力井验收端点（由 tools/testing/rpg_net/run_guest.py 启动多个独立 Godot 进程 + 独立 HOME 临时目录）：
##   RPG_GUEST_ROLE=host|guest、RPG_GUEST_SCENARIO=same_well|split_wells|four_endpoints、RPG_GUEST_PORT、
##   RPG_GUEST_OPERATOR、RPG_GUEST_TOKEN、RPG_GUEST_HOST_MS、RPG_GUEST_WATCHDOG_MS。
## 房主：真实新游戏进井 + host_net_room（默认回环）→ 唯一权威时钟；验证各来宾舰在正确井宿主生成、被来宾 ShipCommand 驱动、
##   按井快照隔离（同井/分井）、来宾经同一网关的军令/版本冲突/越权、断线托管与重连、服务端步耗时统计。
## 来宾：从正常房间页「加入房间」按钮进入来宾只读重力井场景（RpgGuestWell）→ 不建本地 UniverseState / RpgBattleService /
##   BattlefieldHost / 不结算命中；按权威快照位置插值、相机跟随本机舰、复用现有美术与输入、HUD 连接状态、自动重连、
##   防务客户端指令经同一 RpgNetGateway；输出平滑度/快照延迟/快照间隔等实测指标。
const GuestScene: PackedScene = preload("res://scene/ground/rpg_guest_well.tscn")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

func _run() -> void:
	var watchdog_ms := int(_env("RPG_GUEST_WATCHDOG_MS", "42000"))
	create_timer(float(watchdog_ms) / 1000.0).timeout.connect(func() -> void:
		print("RPG_GUEST_TIMEOUT ", _env("RPG_GUEST_ROLE", ""), " ", _env("RPG_GUEST_OPERATOR", ""))
		quit(3))
	var role := _env("RPG_GUEST_ROLE", "")
	if role == "host":
		await _run_host()
	elif role == "guest":
		await _run_guest()
	else:
		print("RPG_GUEST_ERROR unknown role ", role)
		quit(2)

func _env(key: String, fallback: String) -> String:
	var value := OS.get_environment(key)
	return value if not value.is_empty() else fallback

func _scenario_guests(scenario: String) -> Dictionary:
	match scenario:
		"same_well":
			return {"guest": &"qiming_hub"}
		"split_wells":
			return {"guest": &"red_iron_belt"}
		"four_endpoints":
			return {"g1": &"qiming_hub", "g2": &"qiming_hub", "g3": &"red_iron_belt"}
	return {}

func _scenario_commander(scenario: String) -> String:
	return "g1" if scenario == "four_endpoints" else "guest"

func _scenario_reconnector(scenario: String) -> String:
	return "g2" if scenario == "four_endpoints" else "guest"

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

func _snapshot_ids(snap: Dictionary) -> Array:
	var ids: Array = []
	for row in snap.get("ships", []):
		if row is Dictionary:
			ids.append(StringName(row.get("id", &"")))
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return ids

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

func _guest_well_host(rt: Node, well_id: StringName) -> BattlefieldHost:
	if rt == null or rt.battle_service == null:
		return null
	return rt.battle_service.get_host(well_id)

# ---------------------------------------------------------------------------
# HOST

func _run_host() -> void:
	var run_start := Time.get_ticks_msec()
	var scenario := _env("RPG_GUEST_SCENARIO", "same_well")
	var port := int(_env("RPG_GUEST_PORT", "46600"))
	var guest_wells := _scenario_guests(scenario)
	var commander := _scenario_commander(scenario)
	var reconnector := _scenario_reconnector(scenario)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 90:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null, "host[%s]: 正常新游戏入口直接进井（前景宿主/玩家舰就绪）" % scenario)
	if ground == null or ground._battle_host == null:
		done("rpg_net_guest_host")
		return
	var s: UniverseState = RpgSession.state
	var d: RpgDefense = s.defense
	s.governance.governments[&"qiming_civil"].leader = &"player"
	s.military.qiming_guard.commander = StringName(commander)
	var operators: Dictionary = {}
	var op_names: Array = []
	for op in guest_wells:
		operators[op] = {"token": "tok_" + String(op), "well": guest_wells[op]}
		op_names.append(String(op))
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": scenario, "operators": operators,
		"offline_damage_per_tick": 1.0, "snapshot_interval": 6})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "host[%s]: RpgSession.host_net_room 开房成功" % scenario)
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host() and rt.bind_address == "127.0.0.1" and not rt.lan_exposed, "host[%s]: 默认仅绑定回环 127.0.0.1" % scenario)
	if rt == null or not rt.is_host():
		done("rpg_net_guest_host")
		return
	var session: Variant = rt.session
	var host_ground: BattlefieldHost = ground._battle_host
	# 房主平板网关先下调驻防下限到 1（真实提交、带序号+版本），使卫队守站舰 B 可被长官调出执行巡逻。
	var early_g: Dictionary = Gateway.garrison_update(s, d, &"player", &"qiming_station", {"min_ships": 1})
	var early_seq := int(early_g.get("seq", 0))
	var t_early := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_early < 4000 and not rt.local_receipts.has(early_seq):
		await process_frame
	check(bool(rt.local_receipts.get(early_seq, {}).get("ok", false)) and int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "host[%s]: 房主平板网关先提交驻防下限=1（序号+目标版本）" % scenario)
	print("RPG_GUEST_HOST_READY ", JSON.stringify({"port": port, "scenario": scenario, "operators": op_names, "tick": int(session.tick)}))
	# 1) 等全部来宾加入并在各自井生成真实舰船
	var t0 := Time.get_ticks_msec()
	var all_spawned := false
	while Time.get_ticks_msec() - t0 < 14000:
		all_spawned = true
		for op in guest_wells:
			var op_name := StringName(String(op))
			var ship_id := StringName(String(op) + "_ship")
			var well_id: StringName = guest_wells[op]
			var g_host := _guest_well_host(rt, well_id)
			if not (session.is_operator_online(op_name) and rt.port_obj._net_ships.has(ship_id) and g_host != null and _find_host_ship(g_host, ship_id) != null):
				all_spawned = false
				break
		if all_spawned:
			break
		await process_frame
	check(all_spawned, "host[%s]: 全部来宾经真实 ENet 加入并在各自井宿主生成真实玩家舰" % scenario)
	if not all_spawned:
		done("rpg_net_guest_host")
		return
	# 记录初始位置并等待来宾场景的 ShipCommand 驱动真实舰船移动（每次重新按井宿主+持久键查找，避免持有已释放引用）
	var start_pos: Dictionary = {}
	for op in guest_wells:
		var ship_id := StringName(String(op) + "_ship")
		var well_id: StringName = guest_wells[op]
		var ship := _find_host_ship(_guest_well_host(rt, well_id), ship_id)
		start_pos[String(op)] = ship.position if ship != null else Vector2.ZERO
	var moves: Dictionary = {}
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 14000:
		var all_moved := true
		for op in guest_wells:
			var ship_id := StringName(String(op) + "_ship")
			var well_id: StringName = guest_wells[op]
			var ship := _find_host_ship(_guest_well_host(rt, well_id), ship_id)
			var moved := ship != null and is_instance_valid(ship) and ship.position.distance_to(start_pos[String(op)]) > 22.0 and ship.velocity.length() > 8.0
			moves[String(op)] = moved
			if not moved:
				all_moved = false
		if all_moved:
			break
		await process_frame
	for op in guest_wells:
		check(bool(moves.get(String(op), false)), "host[%s]: 来宾 %s 的 ShipCommand 经权威会话驱动 %s 井真实舰船移动" % [scenario, String(op), String(guest_wells[op])])
	# 2) 按井快照隔离：房主本井快照 / 各来宾井快照
	await process_frame
	var host_snap: Dictionary = rt.local_snapshot.duplicate(true)
	var host_ids := _snapshot_ids(host_snap)
	check(host_ids.has(&"player"), "host[%s]: 房主本井快照含真实玩家舰 player" % scenario)
	for op in guest_wells:
		var ship_id := StringName(String(op) + "_ship")
		if guest_wells[op] == &"qiming_hub":
			check(host_ids.has(ship_id), "host[%s]: 房主 qiming_hub 快照含同井来宾舰 %s" % [scenario, String(ship_id)])
			var row := _snapshot_row(host_snap, ship_id)
			check(StringName(row.get("operator", &"")) == StringName(String(op)) and bool(row.get("online", false)) and StringName(row.get("control", &"")) == &"player" and not bool(row.get("viewer_controls", true)), "host[%s]: 快照行 %s 归属/在线/控制正确且非房主本人" % [scenario, String(ship_id)])
		else:
			check(not host_ids.has(ship_id), "host[%s]: 房主 qiming_hub 快照不含他井来宾舰 %s（按井隔离）" % [scenario, String(ship_id)])
	var guest_well_snapshots: Dictionary = {}
	for op in guest_wells:
		var op_name := StringName(String(op))
		var well_id: StringName = guest_wells[op]
		if well_id == &"qiming_hub":
			continue
		var wsnap: Dictionary = session.build_snapshot(op_name).duplicate(true)
		guest_well_snapshots[String(op)] = _clean({"well": String(wsnap.get("well", &"")), "ship_ids": _clean(_snapshot_ids(wsnap))})
		var wids := _snapshot_ids(wsnap)
		check(wids.has(StringName(String(op) + "_ship")) and not wids.has(&"player"), "host[%s]: 分井快照 %s 含本井来宾舰 %s 且不含房主舰 player" % [scenario, String(op), String(op) + "_ship"])
		for other in guest_wells:
			if other != op and guest_wells[other] != well_id:
				check(not wids.has(StringName(String(other) + "_ship")), "host[%s]: 分井快照 %s 不含另一井来宾舰 %s" % [scenario, String(op), String(other) + "_ship"])
	# 3) 来宾经同一网关的军令：长官成功，其余 forbidden
	var order_actor := StringName(commander)
	t0 = Time.get_ticks_msec()
	var order_id := 0
	while Time.get_ticks_msec() - t0 < 14000:
		order_id = _find_order_by_actor(d, order_actor)
		if order_id > 0:
			break
		await process_frame
	check(order_id > 0 and int(d.ships[&"qiming_guard_b"].order_id) == order_id, "host[%s]: 来宾 %s 的军令由真实 RpgDefense 提交成功（order_id=%d，预留 qiming_guard_b）" % [scenario, String(order_actor), order_id])
	# 4) 断线与重连（指定来宾模拟断线后自动重连）
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 14000 and not (int(session.stats.disconnects) >= 1 and int(session.stats.reconnects) >= 1):
		await process_frame
	check(int(session.stats.disconnects) >= 1 and int(session.stats.reconnects) >= 1, "host[%s]: 检测到来宾断线与重连（disconnects=%d, reconnects=%d）" % [scenario, int(session.stats.disconnects), int(session.stats.reconnects)])
	check(session.is_operator_online(StringName(reconnector)) and StringName(session.operators[StringName(reconnector)].control_mode) == &"player", "host[%s]: 重连后 %s 恢复在线与 player 控制" % [scenario, reconnector])
	# 等长官的旧版本冲突 + 越权驻防/其他来宾 forbidden 全部到达
	var expect_forbidden := 1 + (2 if scenario == "four_endpoints" else 0)
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 12000 and not (int(session.stats.version_conflicts) >= 1 and int(session.stats.forbidden) >= expect_forbidden):
		await process_frame
	check(int(session.stats.version_conflicts) >= 1, "host[%s]: 来宾经网关提交的旧目标版本被拒 version_conflict（%d 次）" % [scenario, int(session.stats.version_conflicts)])
	check(int(session.stats.forbidden) >= expect_forbidden, "host[%s]: 来宾越权/非长官防务指令被拒 forbidden（%d 次）" % [scenario, int(session.stats.forbidden)])
	# 5) 保持房间运行到 host_ms，供来宾完成平滑度/延迟/重连检查；结束前记录性能统计
	var host_ms := int(_env("RPG_GUEST_HOST_MS", "24000"))
	var remaining := host_ms - (Time.get_ticks_msec() - run_start)
	if remaining > 0:
		await create_timer(float(remaining) / 1000.0).timeout
	var perf: Dictionary = rt.perf_summary()
	var move_summary: Dictionary = {}
	var entity_summary: Dictionary = {}
	for op in guest_wells:
		var ship_id := StringName(String(op) + "_ship")
		var well_id: StringName = guest_wells[op]
		var ship := _find_host_ship(_guest_well_host(rt, well_id), ship_id)
		move_summary[String(op)] = bool(moves.get(String(op), false))
		if ship != null and is_instance_valid(ship) and not ship.is_dead:
			entity_summary[String(op)] = {"well": String(well_id), "pos": [ship.position.x, ship.position.y], "vel": [ship.velocity.x, ship.velocity.y], "hp": int(ship.hp)}
	check(int(perf.ticks) > 120 and int(perf.step_samples) > 120, "host[%s]: 服务端步耗时采样充足（ticks=%d, samples=%d）" % [scenario, int(perf.ticks), int(perf.step_samples)])
	check(float(perf.step_avg_ms) < 8.0 and float(perf.step_p95_ms) < 24.0 and float(perf.frame_avg_ms) < 16.0, "host[%s]: 服务端步耗时在预算内（step_avg=%.3fms p95=%.3fms max=%.3fms frame_avg=%.3fms）" % [scenario, float(perf.step_avg_ms), float(perf.step_p95_ms), float(perf.step_max_ms), float(perf.frame_avg_ms)])
	var summary := {"role": "host", "ok": true, "scenario": scenario, "port": port, "guests": guest_wells.keys(), "commander": commander, "reconnector": reconnector,
		"order_id": order_id, "session_tick": int(session.tick), "state_tick": int(s.absolute_tick()),
		"stats": _clean(session.stats), "network": _clean(rt.server.network_stats), "perf": _clean(perf),
		"moves": move_summary, "entities": entity_summary, "host_well": "qiming_hub", "host_snapshot_ids": _clean(host_ids),
		"guest_well_snapshots": guest_well_snapshots, "checks": checks, "failures": failures}
	print("RPG_GUEST_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_done")
	await create_timer(0.3).timeout
	done("rpg_net_guest_host")

# ---------------------------------------------------------------------------
# GUEST

func _well_for(scenario: String, operator: String) -> StringName:
	var map := _scenario_guests(scenario)
	return map.get(operator, &"qiming_hub")

func _run_guest() -> void:
	var scenario := _env("RPG_GUEST_SCENARIO", "same_well")
	var port := int(_env("RPG_GUEST_PORT", "46600"))
	var operator := _env("RPG_GUEST_OPERATOR", "guest")
	var token := _env("RPG_GUEST_TOKEN", "tok_" + operator)
	var op_name := StringName(operator)
	var own_id := StringName(operator + "_ship")
	var expected_well := _well_for(scenario, operator)
	var commander := _scenario_commander(scenario)
	var reconnector := _scenario_reconnector(scenario)
	# 1) 正常入口：房间页 → 点「加入房间」→ 自动进入来宾只读重力井场景
	SceneManager.change_scene("rpg_net_room_page")
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "RpgNetRoomPage":
			break
	var page := current_scene
	check(page != null and page.name == "RpgNetRoomPage", "guest[%s]: 正常入口房间页加载" % operator)
	if page == null or page.name != "RpgNetRoomPage":
		done("rpg_net_guest_client")
		return
	var addr_edit := page.find_child("JoinAddress", true, false) as LineEdit
	var port_edit := page.find_child("JoinPort", true, false) as LineEdit
	var op_edit := page.find_child("JoinOperator", true, false) as LineEdit
	var token_edit := page.find_child("JoinToken", true, false) as LineEdit
	var join_btn := page.find_child("JoinRoomButton", true, false) as Button
	check(addr_edit != null and port_edit != null and op_edit != null and token_edit != null and join_btn != null, "guest[%s]: 房间页提供入房控件" % operator)
	if addr_edit == null or port_edit == null or op_edit == null or token_edit == null or join_btn == null:
		done("rpg_net_guest_client")
		return
	addr_edit.text = "127.0.0.1"
	port_edit.text = str(port)
	op_edit.text = operator
	token_edit.text = token
	join_btn.pressed.emit()
	for i in 60:
		await process_frame
		if current_scene != null and current_scene.has_method("metrics") and current_scene.has_method("simulate_disconnect"):
			break
	var guest: Node = current_scene
	check(guest != null and guest.name == "RpgGuestWell", "guest[%s]: 点「加入房间」后进入来宾只读重力井场景 RpgGuestWell" % operator)
	if guest == null or guest.name != "RpgGuestWell":
		done("rpg_net_guest_client")
		return
	guest.set_auto_reconnect(true)
	guest.auto_reconnect_delay_ms = 1400
	check(RpgSession.state == null and RpgSession.net_client_active and RpgSession.net_mode() == &"client", "guest[%s]: 入房后 RpgSession.state 为空、net_client_active（不持有本地权威世界）" % operator)
	check(root.get_node_or_null("RpgBattleHosts") == null, "guest[%s]: 来宾进程未创建 RpgBattleHosts/RpgBattleService（不结算命中）" % operator)
	var room: Node = guest.room()
	check(room != null and room.is_client() and Gateway.is_networked(), "guest[%s]: 来宾场景使用客户端运行时且网关为房间模式" % operator)
	# 2) 等连接就绪 + 本机舰出现
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 12000 and not (guest.status() == &"connected" and guest.own_ship_id() == own_id and guest.own_node() != null):
		await process_frame
	check(guest.status() == &"connected" and guest.is_connected_ready(), "guest[%s]: 连接就绪（HUD 状态=已连接）" % operator)
	check(guest.own_ship_id() == own_id and guest.own_node() != null and is_instance_valid(guest.own_node()), "guest[%s]: 权威快照中识别本机舰 %s 并创建只读呈现节点" % [operator, String(own_id)])
	# 就绪后先按默认 poll_local_input=true 让 _process 调 PlayerInputService.write_command（复用现有输入采集），再关闭轮询改由 send_command_now 驱动。
	await process_frame
	await process_frame
	var preview0: Dictionary = guest.poll_command_preview()
	check(not preview0.is_empty() and preview0.has("aim") and preview0.has("thrusting") and preview0.has("fire_slots") and (preview0.get("fire_slots", []) as Array).size() == 4, "guest[%s]: 复用 PlayerInputService.write_command 采集本机 ShipCommand 纯数据预览（含 aim/thrust/fire 槽）" % operator)
	guest.poll_local_input = false
	check(guest.well_id() == expected_well, "guest[%s]: 呈现井为 %s（快照 well=%s）" % [operator, String(expected_well), String(guest.well_id())])
	var own_node: Ship = guest.own_node()
	check(own_node != null and own_node.is_processing() == false and own_node.is_physics_processing() == false and not own_node.has_meta(&"battle_host"), "guest[%s]: 本机舰呈现节点关闭 process/physics 且未注册战斗宿主（不本地模拟/不结算命中）" % operator)
	check(RpgSession.state == null and root.get_node_or_null("RpgBattleHosts") == null, "guest[%s]: 就绪后仍无本地 UniverseState / RpgBattleHosts" % operator)
	if scenario == "four_endpoints" and (operator == "g1" or operator == "g2"):
		# 两位同井来宾加入有先后：等同井另一位的舰船也出现在权威快照后再做隔离断言。
		t0 = Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 8000:
			var now_ids: Array = guest.snapshot_ship_ids()
			if now_ids.has(&"g1_ship") and now_ids.has(&"g2_ship"):
				break
			await process_frame
	var ids0: Array = guest.snapshot_ship_ids()
	check(ids0.has(own_id), "guest[%s]: 按井快照含本机舰 %s" % [operator, String(own_id)])
	check(ids0.has(&"player") == (expected_well == &"qiming_hub"), "guest[%s]: 房主舰 player 仅在同井快照可见（期望 %s，实际 %s）" % [operator, str(expected_well == &"qiming_hub"), str(ids0.has(&"player"))])
	if scenario == "four_endpoints":
		if operator == "g1" or operator == "g2":
			check(ids0.has(&"g1_ship") and ids0.has(&"g2_ship") and not ids0.has(&"g3_ship"), "guest[%s]: 同井（qiming_hub）快照含 g1_ship/g2_ship 且不含他井 g3_ship" % operator)
		else:
			check(ids0.has(&"g3_ship") and not ids0.has(&"player") and not ids0.has(&"g1_ship") and not ids0.has(&"g2_ship"), "guest[g3]: 分井（red_iron_belt）快照只含 g3_ship，不含 qiming_hub 的 player/g1/g2")
	elif scenario == "split_wells":
		check(not ids0.has(&"player") and not ids0.has(&"qiming_guard_a") and not ids0.has(&"qiming_guard_b"), "guest[%s]: 分井快照不含 qiming_hub 的 player/卫队舰" % operator)
	# 相机：绑定本机舰、成为当前相机并跟随
	for i in 30:
		await process_frame
	var m_cam: Dictionary = guest.metrics()
	var cam0: Array = m_cam.camera
	var own0: Array = m_cam.own_pos
	check(cam0.size() == 2 and own0.size() == 2 and Vector2(cam0[0], cam0[1]).distance_to(Vector2(own0[0], own0[1])) < 90.0, "guest[%s]: 相机平滑跟随本机舰（距离 %.1f px）" % [operator, Vector2(cam0[0], cam0[1]).distance_to(Vector2(own0[0], own0[1]))])
	var cam_node := guest.get_node_or_null("Camera2D") as Camera2D
	check(cam_node != null and cam_node.is_current(), "guest[%s]: 场景 Camera2D 为当前相机" % operator)
	check(m_cam.hud_status_text.contains("已连接") and m_cam.status_text.contains("已连接"), "guest[%s]: HUD 连接状态显示已连接" % operator)
	# 3) 输入：复用 ShipCommand 纯数据上送（真实输入路径同 send_command_now），观察插值移动与平滑度/延迟
	var start_x := float(own0[0])
	var cmd := ShipCommand.new()
	cmd.aim_direction = Vector2(1, 0)
	cmd.thrusting = true
	cmd.thrust_strength = 1.0
	var sent: Dictionary = guest.send_command_now(cmd)
	check(bool(sent.get("ok", false)) and int(sent.get("seq", 0)) >= 1, "guest[%s]: 本机舰 ShipCommand 上送权威端（seq=%d）" % [operator, int(sent.get("seq", 0))])
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000:
		var mm: Dictionary = guest.metrics()
		var op_pos: Array = mm.own_pos
		if op_pos.size() == 2 and float(op_pos[0]) > start_x + 45.0 and int(mm.input_acks_ok) >= 1 and int(mm.own_steps) >= 70:
			break
		await process_frame
	var mv: Dictionary = guest.metrics()
	check(int(mv.input_acks_ok) >= 1 and bool(mv.last_ack.get("ok", false)) and StringName(mv.last_ack.get("ship", &"")) == own_id, "guest[%s]: 收到权威 ShipCommand 回执 ok（ship=%s）" % [operator, String(own_id)])
	check(float(mv.own_pos[0]) > start_x + 45.0, "guest[%s]: 本机舰只读呈现位置随权威快照插值前进（x %.1f -> %.1f）" % [operator, start_x, float(mv.own_pos[0])])
	# 平滑度指标
	var own_steps := int(mv.own_steps)
	var buffered := int(mv.buffered_frames)
	var extrap := int(mv.extrapolated_frames)
	var hold := int(mv.hold_frames)
	var buffered_ratio := float(buffered) / float(maxi(1, buffered + extrap + hold))
	check(own_steps >= 60, "guest[%s]: 插值帧步样本充足（own_steps=%d, moving=%d）" % [operator, own_steps, int(mv.moving_steps)])
	check(float(mv.moving_step_avg_px) > 0.1 and float(mv.step_max_px) <= 12.0, "guest[%s]: 位置插值平滑（移动帧 avg=%.3fpx median=%.3fpx p95=%.3fpx / 全部帧 max=%.3fpx，阈值 max<=12）" % [operator, float(mv.moving_step_avg_px), float(mv.moving_step_median_px), float(mv.moving_step_p95_px), float(mv.step_max_px)])
	check(int(mv.jump_frames) == 0, "guest[%s]: 无跳变帧（jump_frames=%d，阈值 %.2fpx）" % [operator, int(mv.jump_frames), float(mv.jump_threshold_px)])
	check(buffered_ratio >= 0.55 and buffered >= 20, "guest[%s]: 多数帧处于样本缓冲插值（buffered=%d/%d = %.0f%%，extrap=%d hold=%d）" % [operator, buffered, buffered + extrap + hold, buffered_ratio * 100.0, extrap, hold])
	check(int(mv.snapshot_count) >= 10, "guest[%s]: 收到权威快照 %d 份" % [operator, int(mv.snapshot_count)])
	var lat_avg := float(mv.snapshot_latency_avg_ms)
	var lat_max := float(mv.snapshot_latency_max_ms)
	check(lat_avg >= 0.0 and lat_avg <= 80.0 and lat_max <= 300.0, "guest[%s]: 快照延迟在预算内（avg=%.1fms max=%.1fms）" % [operator, lat_avg, lat_max])
	var int_avg := float(mv.snapshot_interval_avg_ms)
	var int_max := float(mv.snapshot_interval_max_ms)
	check(int_avg >= 50.0 and int_avg <= 220.0 and int_max <= 700.0, "guest[%s]: 快照间隔符合 10Hz 节奏（avg=%.1fms max=%.1fms）" % [operator, int_avg, int_max])
	check(int(mv.last_snapshot_age_ms) >= 0 and int(mv.last_snapshot_age_ms) <= 350, "guest[%s]: 距上次快照 %d ms（持续接收）" % [operator, int(mv.last_snapshot_age_ms)])
	# 相机移动后仍跟随
	var cam1: Array = mv.camera
	var own1: Array = mv.own_pos
	check(Vector2(cam1[0], cam1[1]).distance_to(Vector2(own1[0], own1[1])) < 90.0, "guest[%s]: 移动后相机仍跟随本机舰（距离 %.1f px）" % [operator, Vector2(cam1[0], cam1[1]).distance_to(Vector2(own1[0], own1[1]))])
	# 停火/制动输入（让本机舰减速，避免撞井边界影响后续重连观察）
	var stop_cmd := ShipCommand.new()
	stop_cmd.aim_direction = Vector2(1, 0)
	stop_cmd.thrusting = false
	stop_cmd.brake_strength = 1.0
	guest.send_command_now(stop_cmd)
	# 4) 指定来宾：模拟断线 → 状态提示 → 自动重连恢复（先快照后补事件/全量）
	var reconnect_ok := false
	if operator == reconnector:
		var before: Dictionary = guest.metrics()
		guest.simulate_disconnect()
		await create_timer(0.35).timeout
		var mid: Dictionary = guest.metrics()
		check(mid.status != "connected" and (String(mid.status_text).contains("连接中断") or String(mid.status_text).contains("重连")), "guest[%s]: 断线后连接状态提示中断/重连（%s）" % [operator, String(mid.status_text)])
		var banner := guest.find_child("GuestBanner", true, false) as Label
		check(banner != null and banner.visible, "guest[%s]: 断线后显示连接状态横幅" % operator)
		t0 = Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 9000 and guest.status() != &"connected":
			await process_frame
		check(guest.status() == &"connected", "guest[%s]: 自动重连恢复连接（attempts=%d）" % [operator, int(guest.metrics().reconnect_attempts)])
		# 等重连后的首份快照
		for i in 40:
			await process_frame
			var after_now: Dictionary = guest.metrics()
			if int(after_now.snapshot_count) > int(before.snapshot_count) and bool(after_now.own_online) and String(after_now.own_control) == "player":
				break
		var after: Dictionary = guest.metrics()
		check(int(after.disconnect_count) >= 1 and int(after.reconnect_ok_count) >= 1, "guest[%s]: 记录断线 %d 次、重连成功 %d 次" % [operator, int(after.disconnect_count), int(after.reconnect_ok_count)])
		check(int(after.snapshot_count) > int(before.snapshot_count) and bool(after.own_online) and String(after.own_control) == "player", "guest[%s]: 重连后先收到权威快照并恢复本机舰在线/控制 player" % operator)
		check(bool(guest.room().view.welcome.get("resume", false)), "guest[%s]: 重连欢迎帧 resume=true" % operator)
		for i in 40:
			await process_frame
			if guest.metrics().hud_status_text.contains("已连接") and not banner.visible:
				break
		check(guest.metrics().hud_status_text.contains("已连接") and not banner.visible, "guest[%s]: 重连后 HUD 恢复已连接并隐藏横幅" % operator)
		check(RpgSession.state == null and root.get_node_or_null("RpgBattleHosts") == null, "guest[%s]: 重连后仍无本地 UniverseState / RpgBattleHosts" % operator)
		reconnect_ok = true
	# 5) 防务客户端指令经同一网关（面板 → RpgNetGateway → 权威会话序号+目标版本）
	var panel: Variant = guest.defense_panel()
	var defense_ok := false
	var defense_forbidden_ok := false
	var old_conflict_ok := false
	var order_id := 0
	var order_seq := 0
	var order_version := -1
	if operator == commander:
		var pre: Dictionary = guest.metrics()
		var segs := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_b"], "duration_ticks": 300}]
		var submit: Dictionary = panel.submit_order(&"qiming_guard", [&"qiming_guard_b"], &"qiming_hub", &"patrol", 300)
		order_seq = int(submit.get("seq", 0))
		order_version = int(submit.get("target_version", -1))
		check(bool(submit.get("queued", false)) and order_seq >= 1 and order_version == int(pre.orders_next_id), "guest[%s]: 防务面板经同一网关提交军令（seq=%d, target_version=%d=快照军令簿版本）" % [operator, order_seq, order_version])
		t0 = Time.get_ticks_msec()
		var receipt: Dictionary = {}
		while Time.get_ticks_msec() - t0 < 6000:
			if int(panel.last_receipt.get("seq", 0)) == order_seq:
				receipt = panel.last_receipt
				break
			await process_frame
		order_id = int(receipt.get("result", {}).get("order_id", 0))
		check(bool(receipt.get("ok", false)) and StringName(receipt.get("operator", &"")) == op_name and order_id > 0, "guest[%s]: 权威回执 ok，操作者=guest，order_id=#%d" % [operator, order_id])
		check(guest.room().client_order_version_of(order_id) == 1, "guest[%s]: 本井或跨井签发后可按单令版本 v1 编辑" % operator)
		if expected_well == &"qiming_hub":
			t0 = Time.get_ticks_msec()
			while Time.get_ticks_msec() - t0 < 5000 and not (int(guest.metrics().orders_next_id) == order_id + 1 and int(guest.room().view.ship(&"qiming_guard_b").get("order_id", 0)) == order_id):
				await process_frame
			var post: Dictionary = guest.metrics()
			check(int(post.orders_next_id) == order_id + 1 and int(guest.room().view.ship(&"qiming_guard_b").get("order_id", 0)) == order_id, "guest[%s]: 快照同步军令簿版本 %d 且 qiming_guard_b.order_id=%d" % [operator, int(post.orders_next_id), order_id])
		else:
			# 分井来宾看不到 qiming_hub 的舰船行，但权威回执已证明同一网关提交成功。
			check(panel.notice_text().contains("成功"), "guest[%s]: 分井来宾防务面板显示权威回执成功（%s）" % [operator, panel.notice_text()])
		defense_ok = true
		# 旧目标版本：同一网关提交旧版本 → version_conflict 并附当前状态
		var old_send: Dictionary = guest.room().submit_command(&"military_order", {"org": &"qiming_guard", "segments": segs}, order_version)
		t0 = Time.get_ticks_msec()
		var old_receipt: Dictionary = {}
		while Time.get_ticks_msec() - t0 < 6000:
			old_receipt = guest.room().view.last_receipt_for(int(old_send.get("seq", 0)))
			if not old_receipt.is_empty():
				break
			await process_frame
		var conflict_next := int(old_receipt.get("state", {}).get("next_order_id", -1))
		old_conflict_ok = not bool(old_receipt.get("ok", true)) and StringName(old_receipt.get("code", &"")) == &"version_conflict" and conflict_next >= order_id + 1
		check(old_conflict_ok, "guest[%s]: 旧目标版本 %d 经权威被拒 version_conflict 并附当前 next_order_id=%d" % [operator, order_version, conflict_next])
		# 越权驻防（非政府首脑）→ forbidden
		var g_submit: Dictionary = panel.submit_garrison(&"qiming_station", 1)
		t0 = Time.get_ticks_msec()
		var g_receipt: Dictionary = {}
		while Time.get_ticks_msec() - t0 < 6000:
			if int(panel.last_receipt.get("seq", 0)) == int(g_submit.get("seq", 0)):
				g_receipt = panel.last_receipt
				break
			await process_frame
		defense_forbidden_ok = not bool(g_receipt.get("ok", true)) and StringName(g_receipt.get("code", &"")) == &"forbidden"
		check(defense_forbidden_ok, "guest[%s]: 防务面板驻防设置经同一网关提交被拒 forbidden（操作者=guest）" % operator)
	else:
		# 非长官来宾：同一网关提交军令被权威按绑定身份拒绝 forbidden
		var sub: Dictionary = panel.submit_order(&"qiming_guard", [&"qiming_guard_b"], &"qiming_hub", &"patrol", 300)
		t0 = Time.get_ticks_msec()
		var receipt2: Dictionary = {}
		while Time.get_ticks_msec() - t0 < 6000:
			if int(panel.last_receipt.get("seq", 0)) == int(sub.get("seq", 0)):
				receipt2 = panel.last_receipt
				break
			await process_frame
		defense_forbidden_ok = not bool(receipt2.get("ok", true)) and StringName(receipt2.get("code", &"")) == &"forbidden" and StringName(receipt2.get("operator", &"")) == op_name
		check(defense_forbidden_ok, "guest[%s]: 防务面板经同一网关提交军令被拒 forbidden（操作者=%s）" % [operator, operator])
	var final_metrics: Dictionary = guest.metrics()
	var summary := {"role": "guest", "ok": true, "scenario": scenario, "operator": operator, "well": String(final_metrics.well), "own_ship": String(own_id),
		"metrics": _clean(final_metrics), "order_id": order_id, "order_seq": order_seq, "order_version": order_version,
		"defense_ok": defense_ok, "defense_forbidden_ok": defense_forbidden_ok, "old_conflict_ok": old_conflict_ok, "reconnect_ok": reconnect_ok,
		"local_state_null": RpgSession.state == null, "no_battle_hosts": root.get_node_or_null("RpgBattleHosts") == null,
		"checks": checks, "failures": failures}
	print("RPG_GUEST_RESULT ", JSON.stringify(summary))
	# 6) 离开房间回标题：房间运行时清理、客户端不留下本地状态
	guest.leave_to_title()
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	check(current_scene != null and current_scene.name == "StartPage" and RpgSession.net_mode() == &"off" and RpgSession.state == null, "guest[%s]: 离开房间返回标题页并清理客户端运行时（无本地状态残留）" % operator)
	done("rpg_net_guest_client")
