extends "res://scripts/test/counted_check_tree.gd"

## 正常 RPG 会话权威端口 + 联网运行时进程内验收（真实 UniverseState + RpgDefense + RpgBattleService/BattlefieldHost + 真实 ENet 回环）：
## 开房（房主本地操作者走权威会话）、玩家身份（令牌绑定/自报 operator 被忽略）、按井实际快照（真实井宿主舰船位置/HP）、
## ShipCommand 校验并驱动真实舰船、断线托管（不删船、autopilot_evacuate 撤离、继续受击）、重连快照保留 HP 并补事件、
## 军令平板网关（序号+目标版本、版本冲突附当前状态、驻防版本）、退出房间恢复单机。
## 运行（独立 HOME 临时目录）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_session_port_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

var _s: UniverseState = null
var _d: RpgDefense = null
var _runtime: Variant = null
var _client: Variant = null
var _guest_token := "tok_guest_local"

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_session_port")
		return
	var ready := await _open_normal_well_session()
	if not ready:
		done("rpg_net_session_port")
		return
	await _check_host_room_and_actual_snapshot()
	await _check_guest_identity_and_join_snapshot()
	await _check_ship_command_consumption()
	await _check_offline_hosting_and_reconnect()
	await _check_tablet_gateway_seq_version()
	await _check_leave_room()
	done("rpg_net_session_port")

func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43210

## 正常入口：新游戏直接进井（undock），等真实场景/前景宿主/玩家舰就绪后冻结 RpgSession 自动时钟，由测试按绝对 tick 手动推进。
func _open_normal_well_session() -> bool:
	RpgSession.set_process(false)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 40:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null, "正常入口新局直接进井：GravityWellGround/前景宿主/玩家舰就绪")
	if ground == null or ground._battle_host == null or ground._player == null:
		return false
	_s = RpgSession.state
	check(_s != null and _s.current_well_id == &"qiming_hub", "RpgSession.state 为真实权威 UniverseState（当前井 qiming_hub）")
	_d = _s.defense
	# 权威夹具：guest 任启明卫队直接长官；player 为启明政府首脑（控制卫队上级）；保证两人都有真实军权。
	_s.governance.governments[&"qiming_civil"].leader = &"player"
	_s.military.qiming_guard.commander = &"guest"
	# 冻结物理帧里战斗时钟驱动/场景手工推进对测试的干扰：宿主仍随 state.absolute_tick 手动步进。
	await process_frame
	return true

## 推进真实绝对时钟并驱动房主运行时（每帧小步 → 权威会话 tick 严格跟随 UniverseState.absolute_tick）。
func _pump(frames: int, delta: float = 0.05) -> void:
	for i in frames:
		if _client != null and is_instance_valid(_client):
			_client.poll()
		if _s != null:
			_s.advance_time(delta)
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client != null and is_instance_valid(_client):
			_client.poll()
		OS.delay_msec(2)

func _sync_client_snapshot(max_pumps: int = 10) -> bool:
	for i in max_pumps:
		if _client != null and int(_client.snapshot.get("tick", -1)) == int(_runtime.session.tick):
			return true
		_pump(1)
		_poll_only(4)
	return _client != null and int(_client.snapshot.get("tick", -1)) == int(_runtime.session.tick)

func _sync_local_snapshot(max_pumps: int = 10) -> bool:
	for i in max_pumps:
		if int(_runtime.local_snapshot.get("tick", -1)) == int(_runtime.session.tick):
			return true
		_pump(1)
	return int(_runtime.local_snapshot.get("tick", -1)) == int(_runtime.session.tick)

func _last_ship_ack_msg() -> Dictionary:
	for i in range(_client.inbox.size() - 1, -1, -1):
		var m: Dictionary = _client.inbox[i]
		if String(m.get("t", "")) == "ship_ack":
			return m
	return {}

func _poll_only(frames: int = 12) -> void:
	for i in frames:
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client != null and is_instance_valid(_client):
			_client.poll()
		OS.delay_msec(2)

func _host_ship_row(runtime: Variant, ship_id: StringName, viewer_extra: Dictionary = {}) -> Dictionary:
	var snap: Dictionary = runtime.local_snapshot
	if viewer_extra.get("from_client", false):
		snap = _client.snapshot if _client != null else {}
	for row in snap.get("ships", []):
		if row is Dictionary and StringName(row.get("id", &"")) == ship_id:
			return row
	return {}

func _client_ship_row(ship_id: StringName) -> Dictionary:
	return _client.snapshot_ship(ship_id) if _client != null else {}

func _client_send_ship(ship_id: StringName, input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	if _client == null:
		return {"ok": false, "code": "no_client"}
	return _client.send_ship_input(ship_id, ShipInput.sanitize(input), opts)

func _new_client(operator: String, token: String) -> Dictionary:
	_client = ClientScript.new()
	_client.name = "SessionPortCheckClient"
	root.add_child(_client)
	_client.set_process(false)
	var res: Dictionary = _client.connect_to("127.0.0.1", int(_runtime.port_number), operator, token, {"auto_poll": false, "client": "port_check"})
	return res

# ---------------------------------------------------------------------------

func _check_host_room_and_actual_snapshot() -> void:
	check(not Gateway.is_networked() and RpgSession.net_runtime_or_null() == null, "开房前为单机：网关走进程内接口")
	var port := _free_port()
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "port_check_room",
		"operators": {"guest": {"token": _guest_token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 2.0})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host" and int(res.get("port", 0)) == port, "RpgSession.host_net_room 正常开房成功（端口 %d）" % port)
	check(String(res.get("bind", "")) == "127.0.0.1" and not bool(res.get("lan", true)), "正常入口默认只绑回环 127.0.0.1（LAN 需显式选择）")
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host() and Gateway.is_networked(), "开房后 net_runtime_or_null/网关 均为房间模式")
	_runtime.set_process(false)
	var session: Variant = _runtime.session
	check(session != null and int(session.tick) == int(_s.absolute_tick()), "权威会话初始 tick 对齐已有唯一权威时钟 absolute_tick=%d" % int(_s.absolute_tick()))
	check(session.stats.joins >= 1 and session.stats.ticks == 0, "房主本地操作者已绑定（不走 ENet），会话尚未自推 tick")
	check(_runtime.local_welcome.get("ok", false) == true and StringName(_runtime.local_welcome.get("operator", &"")) == &"player", "房主本地对等端收到 welcome(operator=player)")
	var local: Variant = _runtime.port_obj
	check(local != null and local.operators.has(&"guest") and local.operators.guest.host_player != true, "端口登记 guest 远程操作者及主机玩家")
	# 按井实际快照：真实井宿主舰船（玩家舰）位置/HP/朝向；remote 舰尚未上线不出现。
	var snap: Dictionary = _runtime.local_snapshot
	check(StringName(snap.get("well", &"")) == &"qiming_hub" and int(snap.get("tick", -1)) == int(session.tick), "房主快照为本井 qiming_hub 且 tick 与会话一致")
	check(int(snap.get("orders_next_id", -1)) == int(_d.orders.next_id), "快照携带军令簿版本 orders_next_id=%d" % int(_d.orders.next_id))
	check(snap.get("garrison_versions", {}) is Dictionary and int((snap.garrison_versions as Dictionary).get("qiming_station", -1)) == int(_d.garrison_requirement(&"qiming_station").get("updated_tick", 0)), "快照携带驻防版本 garrison_versions[qiming_station]")
	var player_row := _host_ship_row(_runtime, &"player")
	var ground_player: Ship = (current_scene as GravityWellGround)._player
	check(not player_row.is_empty() and player_row.has("x") and player_row.has("y") and player_row.has("vx") and player_row.has("vy"), "按井实际快照含真实玩家舰位置/速度字段")
	check(not player_row.is_empty() and is_equal_approx(float(player_row.x), ground_player.position.x) and is_equal_approx(float(player_row.y), ground_player.position.y) and int(player_row.hp) == int(ground_player.hp), "快照坐标/HP 来自真实 BattlefieldHost 玩家舰（非静态防务表）")
	check(StringName(player_row.get("operator", &"")) == &"player" and bool(player_row.get("online", false)) and bool(player_row.get("viewer_controls", false)) and StringName(player_row.get("control", &"")) == &"player", "房主本人舰行：operator=player online viewer_controls control=player")
	check(not player_row.has("orders_next_id") and player_row.order_id == 0 and player_row.order_version == 0, "军令簿版本只在快照顶层，未接令玩家舰的单令编号与版本为零")
	# 本井快照只含本井：不含赤铁/碎星边缘防务舰。
	var foreign := false
	for row in snap.ships:
		if StringName(row.get("well", &"")) != &"qiming_hub":
			foreign = true
	check(not foreign, "本井快照不含其他井舰船")
	# guest 未上线时不在 ships 中（未生成实体）。
	var has_guest_early := false
	for row in snap.ships:
		if StringName(row.get("id", &"")) == &"guest_ship":
			has_guest_early = true
	check(not has_guest_early, "guest 首次上线前不在房主井内生成舰船")

func _check_guest_identity_and_join_snapshot() -> void:
	var bad: Dictionary = _new_client("guest", "wrong_token")
	check(bool(bad.get("ok", false)), "guest 客户端传输层创建本机 ENet 连接")
	_poll_only(20)
	check(not _client.is_ready() and _client.last_error.contains("auth_failed"), "错误令牌入房被拒 auth_failed（玩家身份由令牌绑定）")
	_client.close()
	_client.queue_free()
	_client = null
	var res := _new_client("guest", _guest_token)
	check(bool(res.get("ok", false)), "guest 客户端用正确令牌连接")
	var deadline := Time.get_ticks_msec() + 4000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty()):
		_poll_only(1)
	check(_client.is_ready() and StringName(_client.welcome.operator) == &"guest" and String(_client.welcome.resync) == "full", "guest 握手成功 welcome(operator=guest, resync=full)")
	var snap: Dictionary = _client.snapshot
	check(StringName(snap.get("well", &"")) == &"qiming_hub" and int(snap.get("orders_next_id", -1)) == int(_d.orders.next_id), "guest 首份快照为本井且带军令簿版本")
	var guest_row := _client_ship_row(&"guest_ship")
	check(not guest_row.is_empty() and guest_row.has("x") and guest_row.has("y") and int(guest_row.hp) > 0 and bool(guest_row.alive), "guest 上线后房主真实井宿主生成 guest_ship 并出现在按井实际快照")
	check(StringName(guest_row.get("operator", &"")) == &"guest" and bool(guest_row.get("online", false)) and bool(guest_row.get("viewer_controls", false)) and StringName(guest_row.get("control", &"")) == &"player", "guest 本人舰行：operator=guest online viewer_controls control=player")
	var seen_player := _client_ship_row(&"player")
	check(not seen_player.is_empty() and StringName(seen_player.get("operator", &"")) == &"player" and not bool(seen_player.get("viewer_controls", true)) and bool(seen_player.get("online", false)), "guest 快照可见房主舰（operator=player, online, 但 viewer_controls=false）")
	var host_ground: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	var guest_entity: Ship = null
	for sh in host_ground.ships():
		if sh != null and is_instance_valid(sh) and StringName(String(_meta_str(sh, &"rpg_net_ship"))) == &"guest_ship":
			guest_entity = sh
	check(guest_entity != null and StringName(_meta_str(guest_entity, &"rpg_net_operator")) == &"guest", "房主 BattlefieldHost 真实持有 guest_ship 实体并标记操作者归属")
	var ops: Array = snap.get("operators", [])
	var online_ops: Array = []
	for row in ops:
		if row is Dictionary and bool(row.get("online", false)):
			online_ops.append(StringName(row.get("operator", &"")))
	check(online_ops.has(&"player") and online_ops.has(&"guest"), "本井操作者在在线/ship 列表同时含 player 与 guest")
	# 自报 operator 被忽略：guest 发送 command 冒充 player → 仍按 guest 执行并计数 spoofed。
	_runtime.set_process(false)
	var spoof_ref: Dictionary = _client.send_command(&"bogus_kind", {"x": 1}, 0, {"spoof_operator": "player"})
	_poll_only(4)
	_pump(4)
	var sp_receipt: Dictionary = _client.receipt_for(int(spoof_ref.seq))
	check(not sp_receipt.is_empty() and StringName(sp_receipt.get("operator", &"")) == &"guest", "业务命令自报 operator=player 被忽略，回执 operator 仍为绑定的 guest")
	check(int(_runtime.session.stats.spoofed_operator) >= 1, "自报身份不一致计入 spoofed_operator 统计")
	check(String(sp_receipt.get("code", "")) == "unsupported_command", "guest 无 handler 的业务命令被真实端口拒绝 unsupported_command")

func _check_ship_command_consumption() -> void:
	var host_ground: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	var guest_entity: Ship = _find_host_ship(host_ground, &"guest_ship")
	check(guest_entity != null and not guest_entity.is_dead, "消费前 guest_ship 实体有效")
	var before_pos := guest_entity.position
	var initial_velocity := guest_entity.velocity
	guest_entity.velocity = Vector2(60.0, 0.0)
	guest_entity._slide_step(1.0 / 60.0)
	guest_entity._slide_step(1.0 / 30.0)
	check(guest_entity.position.distance_to(before_pos + Vector2(3, 0)) < 0.01 and guest_entity.velocity == Vector2(60, 0),
		"同一引擎帧内手动推进两个不同步长，位移按模拟秒累计且无碰撞时速度不漂移")
	guest_entity.position = before_pos
	guest_entity.velocity = initial_velocity
	var input := {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0, "brake_strength": 0.0, "brake_only": false,
		"fire_slots": [false, false, false, false], "fire_held": [false, false, false, false]}
	var sent: Dictionary = _client_send_ship(&"guest_ship", input)
	check(bool(sent.get("ok", false)) and int(sent.get("seq", 0)) == 1, "客户端发送 ShipCommand（独立序号 seq=1）")
	_pump(3)
	_poll_only(8)
	check(int(_runtime.session.stats.ship_inputs_received) >= 1 and int(_runtime.session.stats.ship_inputs_applied) >= 1, "房主权威会话收到并应用 ShipCommand")
	var ack: Dictionary = _client.ship_acks.get(int(sent.seq), {})
	check(bool(ack.get("ok", false)) and StringName(ack.get("ship", &"")) == &"guest_ship" and StringName(ack.get("operator", &"")) == &"guest" and StringName(ack.get("code", &"")) == "ok", "客户端收到 ship_ack(ok, guest_ship)")
	var port_obj: Variant = _runtime.port_obj
	var consumed: Dictionary = port_obj.take_ship_inputs()
	check(consumed.has(&"guest_ship") and StringName(consumed.guest_ship.operator) == &"guest" and bool(consumed.guest_ship.input.thrusting) and int(consumed.guest_ship.tick) >= 1, "take_ship_inputs 可取走经权威校验的 ShipCommand（规范化字段/操作者/权威 tick）")
	# 推进若干帧：真实舰船应被 ShipCommand 推动（位置/速度变化），客户端按井快照随之更新。
	_pump(18, 0.05)
	_sync_client_snapshot()
	var moved := guest_entity.position.distance_to(before_pos)
	check(moved > 5.0 and guest_entity.velocity.x > 5.0, "真实井宿主 guest_ship 按权威 ShipCommand 推进（位移 %.1f px, vx=%.1f）" % [moved, guest_entity.velocity.x])
	var row: Dictionary = _client_ship_row(&"guest_ship")
	check(not row.is_empty() and is_equal_approx(float(row.x), guest_entity.position.x) and is_equal_approx(float(row.vx), guest_entity.velocity.x), "客户端按井快照（tick 对齐后）反映 guest_ship 真实新位置/速度")
	check(float(row.x) > float(before_pos.x) + 1.0, "快照位置沿 aim=+x 推进方向更新（x=%.1f）" % float(row.x))
	# 越权：guest 试图控制房主舰 player → forbidden_ship。
	var f_res: Dictionary = _client_send_ship(&"player", {"thrusting": true, "thrust_strength": 1.0})
	_pump(3)
	_poll_only(8)
	var f_ack: Dictionary = _client.ship_acks.get(int(f_res.seq), {})
	check(not bool(f_ack.get("ok", true)) and StringName(f_ack.get("code", &"")) == "forbidden_ship", "guest 控制房主舰 player 被拒 forbidden_ship")
	# 过期 ShipCommand 序号：同一序号重发 → stale_sequence。
	_client_send_ship(&"guest_ship", {"thrusting": false}, {"seq": int(f_res.seq)})
	_pump(3)
	_poll_only(8)
	var stale_ack: Dictionary = _last_ship_ack_msg()
	check(int(stale_ack.get("seq", -1)) == int(f_res.seq) and bool(stale_ack.get("stale", false)) and StringName(stale_ack.get("code", &"")) == "stale_sequence", "ShipCommand 重复序号被拒 stale_sequence")
	# 制动输入：制动强度 1.0，真实舰船速度应明显下降。
	var speed_before_brake := guest_entity.velocity.length()
	var brake: Dictionary = _client_send_ship(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": false, "brake_strength": 1.0, "brake_only": false})
	check(bool(brake.get("ok", false)), "客户端发送制动 ShipCommand")
	_pump(12, 0.05)
	_poll_only(8)
	var brake_ack: Dictionary = _client.ship_acks.get(int(brake.seq), {})
	check(bool(brake_ack.get("ok", false)) and StringName(brake_ack.get("code", &"")) == "ok", "制动 ShipCommand 回执 ok")
	check(guest_entity.velocity.length() < speed_before_brake - 1.0 or guest_entity.velocity.length() < 20.0, "制动输入生效：真实舰船速度 %.1f -> %.1f" % [speed_before_brake, guest_entity.velocity.length()])

func _meta_str(obj: Object, key: StringName) -> String:
	return String(obj.get_meta(key)) if obj != null and obj.has_meta(key) else ""

func _find_host_ship(host_ground: BattlefieldHost, ship_id: StringName) -> Ship:
	for sh in host_ground.ships():
		if sh != null and is_instance_valid(sh) and StringName(String(_meta_str(sh, &"rpg_net_ship"))) == String(ship_id):
			return sh
	return null

func _check_offline_hosting_and_reconnect() -> void:
	var host_ground: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	var guest_entity: Ship = _find_host_ship(host_ground, &"guest_ship")
	check(guest_entity != null and not guest_entity.is_dead, "断线前 guest_ship 实体存活")
	_poll_only(8)
	var hp_before := int(guest_entity.hp)
	var shield_before := float(guest_entity.shield)
	var pos_before := guest_entity.position
	# 先产生一条同井可靠事件（驻防设置），让客户端事件游标 > 0，确保重连走“快照 + 缺失事件回放”路径。
	var pre_event: Dictionary = Gateway.garrison_update(_s, _d, &"player", &"qiming_station", {"priority": 2})
	_pump(2)
	_poll_only(8)
	var pre_receipt: Dictionary = _receipt_after(int(pre_event.get("seq", 0)))
	check(bool(pre_receipt.get("ok", false)) and int(_client.last_event_seq) > 0, "断线前产生可靠事件并使客户端事件游标 > 0（last_event_seq=%d）" % int(_client.last_event_seq))
	var ev_before: int = int(_client.last_event_seq)
	# 硬断线：保留客户端 last_event_seq/事件日志/快照，用于重连验证。
	_client.hard_disconnect()
	check(_client.state == &"disconnected", "客户端硬断线（保留 last_event_seq 与事件日志）")
	_pump(8, 0.05)
	_poll_only(4)
	var session: Variant = _runtime.session
	check(not bool(session.operators[&"guest"].get("online", true)) and StringName(session.operators[&"guest"].get("control_mode", &"")) == &"autopilot_evacuate", "服务端检测断线：guest 离线并转 autopilot_evacuate")
	check(StringName(_runtime.port_obj.ship_control.get(&"guest_ship", &"")) == &"autopilot_evacuate", "端口标记 guest_ship 控制方式 autopilot_evacuate")
	var still_in_host := false
	for sh in host_ground.ships():
		if sh == guest_entity and is_instance_valid(sh):
			still_in_host = true
	check(still_in_host and not guest_entity.is_dead, "断线不删船：guest_ship 仍在房主 BattlefieldHost 舰船列表")
	# 推进约 2 秒：托管撤离移动 + 继续受击（offline_damage_per_tick=2 压力损耗）。
	_pump(40, 0.05)
	_poll_only(4)
	_sync_local_snapshot()
	var hp_after := int(guest_entity.hp)
	var shield_after := float(guest_entity.shield)
	check(float(hp_after) + shield_after < float(hp_before) + shield_before, "断线托管期间继续受击：HP+盾 %.1f -> %.1f" % [float(hp_before) + shield_before, float(hp_after) + shield_after])
	check(guest_entity.position.distance_to(pos_before) > 20.0, "托管撤离驾驶员驱动真实舰船向外移动（位移 %.1f px）" % guest_entity.position.distance_to(pos_before))
	check(not guest_entity.is_dead, "托管压力下舰船仍存活（未因掉线被移除）")
	# 房主本地快照（观察者视角）立即反映离线行：online=false / control=autopilot_evacuate / HP 下降且仍在 ships 中。
	var host_view_row := _host_ship_row(_runtime, &"guest_ship")
	check(not host_view_row.is_empty() and not bool(host_view_row.get("online", true)) and StringName(host_view_row.get("control", &"")) == &"autopilot_evacuate", "房主按井快照显示离线舰 online=false control=autopilot_evacuate（仍在 ships）")
	check(not host_view_row.is_empty() and int(host_view_row.get("hp", hp_before)) == int(guest_entity.hp) and is_equal_approx(float(host_view_row.get("shield", 0.0)), float(guest_entity.shield)), "房主快照 HP/盾为托管受击后的真实值")
	# 断线事件可靠入环（operator_offline）。
	var offline_ev_seen := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"operator_offline" and StringName(ev.payload.get("operator", &"")) == &"guest":
			offline_ev_seen = true
	check(offline_ev_seen, "断线产生 operator_offline 可靠事件（托管策略与原因）")
	# 重连：客户端 reconnect()（保留 last_event_seq），服务端先快照后补事件。
	var rec: Dictionary = _client.reconnect({"auto_poll": false})
	check(bool(rec.get("ok", false)), "客户端保留游标发起重连")
	var deadline := Time.get_ticks_msec() + 4000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty() and bool(_client.welcome.get("resume", false)) and String(_client.welcome.get("resync", "")) == "events"):
		_poll_only(1)
	check(_client.is_ready() and bool(_client.welcome.get("resume", false)) and String(_client.welcome.get("resync", "")) == "events", "重连欢迎帧 resume=true resync=events（事件环无缺口）")
	var rec_row := _client_ship_row(&"guest_ship")
	check(not rec_row.is_empty() and bool(rec_row.get("online", false)) and StringName(rec_row.get("control", &"")) == &"player" and bool(rec_row.get("viewer_controls", false)), "重连先拿到的最新快照：guest_ship 在线/控制恢复/可操作")
	check(not rec_row.is_empty() and int(rec_row.get("hp", -1)) == int(guest_entity.hp) and is_equal_approx(float(rec_row.get("shield", -1.0)), float(guest_entity.shield)), "重连快照保留断线期间受击后的 HP/盾（未重置）")
	var replay_kinds: Array = []
	for ev in _client.event_log:
		replay_kinds.append(StringName(ev.get("kind", &"")))
	check(replay_kinds.has(&"operator_offline") and int(_client.stats.replays) >= 1, "重连补发断线期间缺失事件（含 operator_offline，replay=%d）" % int(_client.stats.replays))
	check(int(_client.last_event_seq) >= ev_before, "重连后客户端事件游标连续推进")
	check(StringName(_runtime.session.operators[&"guest"].control_mode) == &"player" and StringName(_runtime.port_obj.ship_control.get(&"guest_ship", &"")) == &"player", "端口控制方式恢复 player")
	# 重连后 ShipCommand 继续可用（序号对齐 welcome.next_ship_seq，不发生 stale）。
	_poll_only(4)
	var pos_rec := guest_entity.position
	var next_ship_seq := int(_client.welcome.get("next_ship_seq", 1))
	var s2: Dictionary = _client_send_ship(&"guest_ship", {"aim": Vector2(0, -1), "thrusting": true, "thrust_strength": 1.0})
	check(bool(s2.get("ok", false)) and int(s2.get("seq", 0)) == next_ship_seq, "重连后 ShipCommand 序号按 welcome.next_ship_seq 对齐（seq=%d）" % int(s2.get("seq", 0)))
	_pump(18, 0.05)
	_poll_only(8)
	var s2_ack: Dictionary = _client.ship_acks.get(int(s2.seq), {})
	check(bool(s2_ack.get("ok", false)) and StringName(s2_ack.get("code", &"")) == "ok", "重连后 ShipCommand 通过校验并生效")
	check(guest_entity.position.distance_to(pos_rec) > 8.0, "重连后真实舰船继续按 ShipCommand 移动（位移 %.1f px）" % guest_entity.position.distance_to(pos_rec))

func _receipt_after(seq: int) -> Dictionary:
	if _runtime != null and _runtime.local_receipts.has(seq):
		return _runtime.local_receipts[seq]
	return _client.receipt_for(seq) if _client != null else {}

func _check_tablet_gateway_seq_version() -> void:
	var d: RpgDefense = _d
	var base_next: int = int(d.orders.next_id)
	var segs := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600}]
	var res: Dictionary = Gateway.issue_order(_s, d, &"player", &"qiming_guard", segs, {"title": "平板巡逻"})
	check(bool(res.get("ok", false)) and bool(res.get("queued", true)) and int(res.get("seq", 0)) >= 1, "军令平板网关：房主下达军令先入权威会话队列（seq=%d）" % int(res.get("seq", 0)))
	check(int(d.orders.next_id) == base_next, "命令入队当帧不改真实军令簿（权威 tick 提交前）")
	_pump(1)
	var local_receipt: Dictionary = _receipt_after(int(res.seq))
	check(bool(local_receipt.get("ok", false)) and StringName(local_receipt.get("kind", &"")) == &"military_order" and int(local_receipt.get("result", {}).get("order_id", 0)) == base_next, "下一权威 tick 提交成功，房主收到回执 order_id=#%d" % base_next)
	check(StringName(local_receipt.get("operator", &"")) == &"player" and int(local_receipt.get("target_version", -1)) == base_next, "回执带操作者 player 与提交目标版本 %d" % base_next)
	check(int(d.orders.next_id) == base_next + 1 and int(d.ships[&"qiming_guard_c"].order_id) == base_next, "真实 RpgDefense 生成军令 #%d 并原子预留 qiming_guard_c" % base_next)
	check(int(_runtime.local_snapshot.get("orders_next_id", -1)) == base_next + 1, "同 tick 房主本地快照刷新军令簿版本为 %d" % (base_next + 1))
	var order_ev := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"order_issued" and int(ev.payload.get("order_id", 0)) == base_next:
			order_ev = true
	check(order_ev, "军令签发产生 order_issued 可靠事件")
	# 过期目标版本：被拒 version_conflict 并附当前状态 next_order_id。
	var stale_ver: Dictionary = Gateway.issue_order(_s, d, &"player", &"qiming_guard", segs, {"title": "平板巡逻"}, base_next)
	_pump(1)
	var stale_receipt: Dictionary = _receipt_after(int(stale_ver.seq))
	check(not bool(stale_receipt.get("ok", true)) and StringName(stale_receipt.get("code", &"")) == "version_conflict", "过期目标版本提交被拒 version_conflict")
	check(int(stale_receipt.get("state", {}).get("next_order_id", -1)) == base_next + 1, "version_conflict 回执附当前状态 next_order_id=%d" % (base_next + 1))
	check(int(d.orders.next_id) == base_next + 1, "版本冲突不改动真实军令簿")
	# 刷新版本重试同一 C 舰：版本通过后仍受真实防务原子预留拒绝 ship_unavailable（C 已被占用）。
	var retry: Dictionary = Gateway.issue_order(_s, d, &"player", &"qiming_guard", segs, {"title": "平板巡逻"}, int(stale_receipt.state.next_order_id))
	_pump(1)
	var retry_receipt: Dictionary = _receipt_after(int(retry.seq))
	check(not bool(retry_receipt.get("ok", true)) and StringName(retry_receipt.get("code", &"")) == "ship_unavailable" and String(retry_receipt.get("reason", "")).contains("已被其他任务占用"), "刷新版本重试仍被真实防务拒绝 ship_unavailable（原子预留）")
	# 正常成功路径 + command_id 幂等重放：房主（启明政府首脑）指挥控股企业护航队空闲舰 shield_escort_c。
	var base2: int = int(d.orders.next_id)
	var segs2 := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"shield_escort_c"], "duration_ticks": 300}]
	var ok2: Dictionary = Gateway.issue_order(_s, d, &"player", &"shield_escort", segs2, {"title": "护航队巡逻"}, base2, {"command_id": "tablet-shield-1"})
	_pump(1)
	var ok2_receipt: Dictionary = _receipt_after(int(ok2.seq))
	check(bool(ok2_receipt.get("ok", false)) and int(ok2_receipt.get("result", {}).get("order_id", 0)) == base2, "房主经控股企业下达护航队巡逻令成功 #%d" % base2)
	check(int(d.orders.next_id) == base2 + 1 and int(d.ships[&"shield_escort_c"].order_id) == base2, "真实护航队舰被军令 #%d 预留" % base2)
	var replay_dup: Dictionary = _runtime.submit_ui_command(&"military_order", {"org": &"shield_escort", "segments": segs2, "options": {"title": "护航队巡逻"}}, base2, {"command_id": "tablet-shield-1"})
	check(bool(replay_dup.get("duplicate", false)) and bool(replay_dup.get("ok", false)) and int(replay_dup.get("result", {}).get("order_id", 0)) == base2, "同 command_id 幂等重放返回 duplicate 原回执 order_id=#%d" % base2)
	check(int(d.orders.next_id) == base2 + 1, "幂等重放不新增军令")
	# 过期序号 → stale_sequence，不执行（先跳号提交一条成功命令抬高 last_seq，再补一个未处理过的中间序号）。
	var jump_seq: int = int(_runtime.local_next_seq) + 10
	var jump_res: Dictionary = _runtime.submit_ui_command(&"garrison_update", {"station": &"qiming_station", "data": {"priority": 1}}, int(d.garrison_requirement(&"qiming_station").get("updated_tick", 0)), {"seq": jump_seq})
	_pump(1)
	var jump_receipt: Dictionary = _receipt_after(int(jump_res.get("seq", 0)))
	check(bool(jump_receipt.get("ok", false)) and int(jump_receipt.get("seq", 0)) == jump_seq, "显式跳号 seq=%d 的业务命令成功（推进 last_seq）" % jump_seq)
	var stale_res: Dictionary = _runtime.submit_ui_command(&"military_order", {"org": &"shield_escort", "segments": segs2}, base2, {"seq": jump_seq - 5})
	check(not bool(stale_res.get("ok", true)) and StringName(stale_res.get("code", &"")) == "stale_sequence", "平板命令旧序号（间隔未处理序号 seq=%d）被拒 stale_sequence" % (jump_seq - 5))
	# ---- 驻防版本：先合法修改一次得到非零 updated_tick；过旧版本被拒；刷新后成功并更新快照版本 ----
	var g_first: Dictionary = Gateway.garrison_update(_s, d, &"player", &"qiming_station", {"min_ships": 1})
	check(bool(g_first.get("queued", false)), "房主驻防设置首次经网关入队")
	_pump(1)
	var g_first_receipt: Dictionary = _receipt_after(int(g_first.seq))
	check(bool(g_first_receipt.get("ok", false)), "驻防首次修改成功（目标版本=原 requirement.updated_tick）")
	var g1: int = int(d.garrison_requirement(&"qiming_station").get("updated_tick", 0))
	check(g1 > 0 and int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "驻防需求 updated_tick 前进到 %d，min_ships=1" % g1)
	var g_stale: Dictionary = Gateway.garrison_update(_s, d, &"player", &"qiming_station", {"min_ships": 2}, g1 - 1)
	_pump(1)
	var g_stale_receipt: Dictionary = _receipt_after(int(g_stale.seq))
	check(not bool(g_stale_receipt.get("ok", true)) and StringName(g_stale_receipt.get("code", &"")) == "version_conflict" and int(g_stale_receipt.get("state", {}).get("updated_tick", -1)) == g1, "驻防设置过期版本被拒 version_conflict 并附当前 updated_tick=%d" % g1)
	check(int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "被拒的驻防修改不改动需求")
	var g_ok: Dictionary = Gateway.garrison_update(_s, d, &"player", &"qiming_station", {"min_ships": 3, "priority": 2})
	_pump(1)
	var g_receipt: Dictionary = _receipt_after(int(g_ok.seq))
	check(bool(g_receipt.get("ok", false)) and int(g_receipt.get("result", {}).get("requirement", {}).get("min_ships", 0)) == 3, "刷新版本后驻防修改成功 min_ships=3")
	var g_req: Dictionary = d.garrison_requirement(&"qiming_station")
	check(int(g_req.min_ships) == 3 and int(g_req.priority) == 2, "真实驻防需求生效（min_ships=3, priority=2）")
	var g2: int = int(g_req.get("updated_tick", 0))
	check(g2 > g1, "驻防 updated_tick 前进 %d -> %d" % [g1, g2])
	var g_ev_ok := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"garrison_updated":
			g_ev_ok = true
	check(g_ev_ok, "驻防修改产生 garrison_updated 可靠事件")
	# ---- 远程 guest 经真实 ENet 客户端发送：身份=guest；版本取自自己快照；成功后快照版本刷新 ----
	var synced := false
	for i in 30:
		_pump(1)
		_poll_only(2)
		if int(_client.snapshot.get("orders_next_id", -1)) == int(d.orders.next_id) and int(_client.snapshot.get("garrison_versions", {}).get("qiming_station", -1)) == g2:
			synced = true
			break
	check(synced, "guest 快照同步到最新军令簿版本 %d 与驻防版本 %d" % [int(d.orders.next_id), g2])
	# 先把驻防下限调回 1（仍走网关版本），使卫队守站舰 B 可被长官合法调出执行巡逻。
	var relax: Dictionary = Gateway.garrison_update(_s, d, &"player", &"qiming_station", {"min_ships": 1})
	_pump(1)
	var relax_receipt: Dictionary = _receipt_after(int(relax.get("seq", 0)))
	check(bool(relax_receipt.get("ok", false)) and int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "房主将驻防下限调回 1（仍按 updated_tick 版本提交成功）")
	var g3: int = int(d.garrison_requirement(&"qiming_station").get("updated_tick", 0))
	var synced_relax := false
	for i in 30:
		_pump(1)
		_poll_only(2)
		if int(_client.snapshot.get("garrison_versions", {}).get("qiming_station", -1)) == g3 and int(_client.snapshot.get("orders_next_id", -1)) == int(d.orders.next_id):
			synced_relax = true
			break
	check(synced_relax, "guest 快照同步驻防版本 %d" % g3)
	var before_next := int(d.orders.next_id)
	var segs_b := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_b"], "duration_ticks": 300}]
	var client_send: Dictionary = _client.send_command(&"military_order", {"org": &"qiming_guard", "segments": segs_b, "options": {"title": "guest 巡逻"}}, int(_client.snapshot.get("orders_next_id", 0)))
	check(bool(client_send.get("ok", false)) and int(client_send.get("seq", 0)) == 2, "guest 客户端发送军令 command（seq=2, target_version=%d）" % int(_client.snapshot.get("orders_next_id", 0)))
	_pump(3)
	_poll_only(10)
	var guest_receipt: Dictionary = _client.receipt_for(int(client_send.seq))
	check(not guest_receipt.is_empty() and StringName(guest_receipt.get("operator", &"")) == &"guest" and bool(guest_receipt.get("ok", false)), "guest（启明卫队直接长官）军令经权威校验成功，回执 operator=guest")
	check(bool(guest_receipt.get("ok", false)) and int(guest_receipt.get("result", {}).get("order_id", 0)) == before_next, "guest 军令 order_id=#%d" % before_next)
	check(int(d.orders.next_id) == before_next + 1 and int(d.ships[&"qiming_guard_b"].order_id) == before_next, "真实 RpgDefense 生成 guest 军令并预留 qiming_guard_b")
	var synced2 := false
	for i in 30:
		_pump(1)
		_poll_only(2)
		if int(_client.snapshot.get("orders_next_id", -1)) == before_next + 1 and int(_client_ship_row(&"qiming_guard_b").get("order_id", 0)) == before_next:
			synced2 = true
			break
	check(synced2, "guest 收到刷新后的按井快照：orders_next_id=%d 且 qiming_guard_b.order_id=%d" % [before_next + 1, before_next])
	var projection := preload("res://scripts/net/rpg_net_client_view.gd").new()
	projection.apply_receipt(guest_receipt)
	check(projection.order_version(before_next) == d.order(before_next).version, "仅凭下达回执即可确定第一次撤回的版本")
	projection.reset()
	projection.apply_snapshot(_client.snapshot)
	check(projection.order_version(before_next) == d.order(before_next).version, "重连后仅凭本井舰船快照也可确定军令版本")
	# guest 用旧版本再下单 → version_conflict；刷新版本后同一 B 舰被 atomic 占用 → ship_unavailable。
	var g2_send: Dictionary = _client.send_command(&"military_order", {"org": &"qiming_guard", "segments": segs_b}, before_next)
	_pump(3)
	_poll_only(10)
	var g2_receipt: Dictionary = _client.receipt_for(int(g2_send.seq))
	var g2_state: Dictionary = g2_receipt.get("state", {}) if g2_receipt.get("state", {}) is Dictionary else {}
	check(not bool(g2_receipt.get("ok", true)) and StringName(g2_receipt.get("code", &"")) == "version_conflict" and int(g2_state.get("next_order_id", -1)) == before_next + 1, "guest 旧目标版本被拒 version_conflict 并附当前 next_order_id=%d" % (before_next + 1))
	var current_version := int(g2_state.get("next_order_id", d.orders.next_id))
	var g3_send: Dictionary = _client.send_command(&"military_order", {"org": &"qiming_guard", "segments": segs_b}, current_version)
	_pump(3)
	_poll_only(10)
	var g3_receipt: Dictionary = _client.receipt_for(int(g3_send.seq))
	check(not bool(g3_receipt.get("ok", true)) and StringName(g3_receipt.get("code", &"")) == &"ship_unavailable" and String(g3_receipt.get("reason", "")).contains("已被其他任务占用"), "guest 刷新版本后重试已被原子预留的 B 舰被拒 ship_unavailable")
	# guest 权限拒绝：修改政府驻防（非政府首脑）与指挥独立舰团 → forbidden。
	var g_guest: Dictionary = _client.send_command(&"garrison_update", {"station": &"qiming_station", "data": {"min_ships": 1}}, int(_client.snapshot.get("garrison_versions", {}).get("qiming_station", 0)))
	_pump(3)
	_poll_only(10)
	var g_guest_receipt: Dictionary = _client.receipt_for(int(g_guest.seq))
	check(not bool(g_guest_receipt.get("ok", true)) and StringName(g_guest_receipt.get("code", &"")) == &"forbidden" and StringName(g_guest_receipt.get("operator", &"")) == &"guest", "guest 修改政府驻防被拒 forbidden（真实权限复核，操作者=guest）")
	check(int(d.garrison_requirement(&"qiming_station").min_ships) == 1, "被拒的 guest 驻防命令不改动真实需求")
	var ind: Dictionary = _client.send_command(&"military_order", {"org": &"independent_wing", "segments": [{"kind": &"patrol", "well": &"shattered_rim", "ships": [&"independent_wing_c"], "duration_ticks": 60}]}, int(_client.snapshot.get("orders_next_id", 0)))
	_pump(3)
	_poll_only(10)
	var ind_receipt: Dictionary = _client.receipt_for(int(ind.seq))
	check(not bool(ind_receipt.get("ok", true)) and StringName(ind_receipt.get("code", &"")) == &"forbidden", "guest 指挥独立舰团被拒 forbidden")
	# 客户端命令序号持续单调：下一条命令自动取下一个 seq；服务端仍按绑定身份 guest 复核权限。
	var expected_seq: int = int(_client.next_seq) + 1
	var via_client: Dictionary = _client.send_command(&"garrison_update", {"station": &"qiming_station", "data": {"min_ships": 1}}, int(_client.snapshot.get("garrison_versions", {}).get("qiming_station", 0)))
	_pump(3)
	_poll_only(10)
	check(bool(via_client.get("ok", false)) and int(via_client.get("seq", 0)) == expected_seq and int(via_client.get("seq", 0)) > int(ind.seq), "客户端命令序号持续单调（seq=%d）" % int(via_client.get("seq", 0)))
	var via_receipt: Dictionary = _client.receipt_for(int(via_client.seq))
	check(not bool(via_receipt.get("ok", true)) and StringName(via_receipt.get("code", &"")) == &"forbidden" and StringName(via_receipt.get("operator", &"")) == &"guest", "客户端命令由服务端按绑定身份 guest 复核权限（forbidden）")
	# 军令编辑：房主平板 append/replace/reorder/withdraw 走序号+单条军令 version。
	var edit_order_id := base2
	var edit_base_version: int = int(d.order(edit_order_id).get("version", 0))
	var extra := {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"shield_escort_a"], "duration_ticks": 120}
	var prior_assignment: int = d.ships.shield_escort_a.order_id
	var bad_batch := Gateway.edit_order(_s, d, &"player", &"append", edit_order_id,
		{"segments": [extra, extra.merged({"duration_ticks": -2}, true)]}, {}, edit_base_version)
	_pump(1)
	var failed := _receipt_after(bad_batch.seq)
	check(not failed.ok and failed.code == "bad_duration" and d.order(edit_order_id).segments.size() == 1
		and d.order(edit_order_id).version == edit_base_version and d.ships.shield_escort_a.order_id == prior_assignment,
		"追加第二段校验失败时，首段、军令版本和舰船预留均不变")
	var edit_res: Dictionary = Gateway.edit_order(_s, d, &"player", &"append", edit_order_id, {"segment": extra}, {}, edit_base_version)
	_pump(1)
	var edit_receipt: Dictionary = _receipt_after(int(edit_res.get("seq", 0)))
	check(bool(edit_receipt.get("ok", false)) and StringName(edit_receipt.get("kind", &"")) == &"military_order_edit" and int(edit_receipt.get("result", {}).get("order_version", 0)) == edit_base_version + 1, "军令编辑 append 经网关按单条军令版本提交成功（v%d -> v%d）" % [edit_base_version, int(edit_receipt.get("result", {}).get("order_version", 0))])
	var version_after_edit: int = int(d.order(edit_order_id).get("version", 0))
	check(d.order(edit_order_id).get("segments", []).size() == 2 and version_after_edit == edit_base_version + 1, "真实军令追加第二段成功且版本 +1")
	var stale_edit: Dictionary = Gateway.edit_order(_s, d, &"player", &"append", edit_order_id, {"segment": {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"shield_escort_b"], "duration_ticks": 120}}, {}, edit_base_version)
	_pump(1)
	var stale_edit_receipt: Dictionary = _receipt_after(int(stale_edit.get("seq", 0)))
	check(not bool(stale_edit_receipt.get("ok", true)) and StringName(stale_edit_receipt.get("code", &"")) == &"version_conflict" and int(stale_edit_receipt.get("state", {}).get("order_version", -1)) == version_after_edit, "旧军令版本编辑被拒 version_conflict 并附当前 order_version=%d" % version_after_edit)
	check(d.order(edit_order_id).get("segments", []).size() == 2, "被拒的旧版本编辑不改动军令")
	var wd_res: Dictionary = Gateway.edit_order(_s, d, &"player", &"withdraw", edit_order_id, {}, {}, version_after_edit)
	_pump(1)
	var wd_receipt: Dictionary = _receipt_after(int(wd_res.get("seq", 0)))
	check(bool(wd_receipt.get("ok", false)) and StringName(wd_receipt.get("kind", &"")) == &"military_order_edit", "撤回军令经网关按版本提交成功")
	check(StringName(d.order(edit_order_id).get("state", &"")) in [&"withdrawn", &"withdrawing"], "真实军令进入撤回/返航状态（%s）" % String(d.order(edit_order_id).get("state", &"")))

func _check_leave_room() -> void:
	RpgSession.leave_net_room("test_done")
	check(RpgSession.net_runtime_or_null() == null and RpgSession.net_mode() == &"off", "leave_net_room 退出房间，运行时回到 off")
	check(RpgSession.state == _s and _s != null, "房主退出房间后保留本地正常 RPG 会话（状态不丢失）")
	check(not Gateway.is_networked(), "退出后网关回到单机进程内路径")
	var host_ground: BattlefieldHost = (current_scene as GravityWellGround)._battle_host
	check(_find_host_ship(host_ground, &"guest_ship") == null, "退出房间清理远程玩家舰（不残留幽灵舰）")
	var player_still := false
	for sh in host_ground.ships():
		if sh != null and is_instance_valid(sh) and StringName(String(_meta_str(sh, &"battle_entity_id"))) == "player":
			player_still = true
	check(player_still or host_ground.ship_count() >= 1, "房主本地玩家舰仍在真实井宿主中")
	# 退出后可再次开房（旧服务端已销毁、端口可重新绑定；无令牌操作者表也允许开房但拒绝新操作者）。
	var again_port := _free_port()
	var again: Dictionary = RpgSession.host_net_room({"port": again_port, "operators": {}})
	check(bool(again.get("ok", false)), "退出后可再次开房（端口重新绑定成功）")
	RpgSession.leave_net_room("final")
	check(RpgSession.net_mode() == &"off" and RpgSession.net_runtime_or_null() == null, "再次退出清理完成")
