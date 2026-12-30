extends "res://scripts/test/counted_check_tree.gd"

## 来宾舰唯一持久身份与真实舰体状态独立验收（真实 UniverseState + RpgSessionAuthorityPort + 真实 ENet 回环客户端）：
## - 真实受击（Ship.hit）+ 推进/开火产生热量/弹药/冷却后靠泊：保留同一 Ship 节点（不释放/不重建满血），
##   HP/盾/弹药/冷却/热量/朝向/存活状态不丢失；离泊复用同一节点实例（reused=true）且状态一致；重连不恢复损伤。
## - 太空保存重启：host_session 端口快照 guest_ships 保存姿态/HP/盾/弹药/冷却/热量；重启恢复后在记录姿态生成并回写状态
##   （非默认锚位、非满血），同一持久身份 ship_id。
## - 泊位保存重启：停靠中保存（guest_economy 泊位 + guest_ships 舰体）→ 重启后仍停靠不生成舰船 → 离泊按记录重建并恢复状态
##   （非满血），同一 ship_id、站外对角锚位、零速度。
## - 断线期间致命命中：Ship.hit 致死 → 死亡状态持久化、ship_destroyed(offline=true) 仅一次；重连/重启都不复活、不生成新舰，
##   ShipCommand 被拒 forbidden_ship、靠泊被拒 ship_destroyed。
## 运行（独立 HOME）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_guest_ship_state_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")

var _s: UniverseState = null
var _runtime: Variant = null
var _client: Variant = null
var _token := "tok_guest_ship_state"
var _port_num := 0

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_guest_ship_state")
		return
	var ok := await _open_host_session()
	if not ok:
		done("rpg_net_guest_ship_state")
		return
	await _check_damage_dock_undock_reuse()
	await _check_space_save_restart()
	await _check_berth_save_restart()
	await _check_fatal_hit_during_disconnect()
	RpgSession.leave_net_room("ship_state_done")
	check(RpgSession.net_mode() == &"off" and RpgSession.net_runtime_or_null() == null, "退出房间后运行时回到 off")
	done("rpg_net_guest_ship_state")

func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43410

func _open_host_session() -> bool:
	RpgSession.set_process(false)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 40:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null, "正常入口新局进井就绪")
	if ground == null:
		return false
	_s = RpgSession.state
	_s.current_well_id = &"qiming_hub"
	_s.docked_station_id = &"qiming_station"
	await process_frame
	_port_num = _free_port()
	var res: Dictionary = RpgSession.host_net_room({"port": _port_num, "room_name": "ship_state_check",
		"operators": {"guest": {"token": _token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 0.0})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "RpgSession.host_net_room 开房成功（端口 %d）" % _port_num)
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host(), "运行时为房主模式")
	if _runtime == null or not _runtime.is_host():
		return false
	_runtime.set_process(false)
	if not await _connect_client(_port_num):
		check(false, "guest 真实 ENet 客户端连接并就绪")
		return false
	check(_guest_entity() != null, "guest 首次上线生成真实 guest_ship 实体")
	return true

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

func _poll_only(frames: int = 12) -> void:
	for i in frames:
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client != null and is_instance_valid(_client):
			_client.poll()
		OS.delay_msec(2)

func _connect_client(port: int) -> bool:
	if _client != null and is_instance_valid(_client):
		_client.close()
		_client.queue_free()
	_client = null
	_client = ClientScript.new()
	_client.name = "ShipStateCheckClient"
	root.add_child(_client)
	_client.set_process(false)
	var cres: Dictionary = _client.connect_to("127.0.0.1", port, "guest", _token, {"auto_poll": false, "client": "ship_state_check"})
	if not bool(cres.get("ok", false)):
		return false
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty()):
		_poll_only(1)
	if _client == null or not _client.is_ready() or _client.snapshot.is_empty():
		return false
	_poll_only(4)
	return true

func _port() -> Variant:
	return _runtime.port_obj if _runtime != null else null

func _session() -> Variant:
	return _runtime.session if _runtime != null else null

func _station_pos() -> Vector2:
	var st: Variant = _s.get_station(&"qiming_station")
	if st == null:
		return Vector2.ZERO
	var p: Variant = st.get("position")
	return p if p is Vector2 else Vector2.ZERO

func _guest_entity() -> Ship:
	if _runtime == null:
		return null
	var entry: Dictionary = _runtime.port_obj._net_ships.get(&"guest_ship", {})
	var ship: Variant = entry.get("ship")
	if ship != null and is_instance_valid(ship):
		return ship as Ship
	var ground := current_scene as GravityWellGround
	if ground != null and ground._battle_host != null:
		for sh in ground._battle_host.ships():
			if sh != null and is_instance_valid(sh) and sh.has_meta(&"rpg_net_ship") and StringName(String(sh.get_meta(&"rpg_net_ship"))) == &"guest_ship":
				return sh
	return null

func _place_guest_ship(ship: Ship, offset: Vector2, vel: Vector2 = Vector2.ZERO) -> void:
	if ship == null:
		return
	ship.position = _station_pos() + offset
	ship.velocity = vel

func _guest_receipt_wait(seq: int, timeout_ms: int = 4000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		_pump(1)
		_poll_only(2)
		var r: Dictionary = _client.receipt_for(seq)
		if not r.is_empty():
			return r
	return {}

func _send_dock(station: StringName = &"qiming_station", opts: Dictionary = {}) -> Dictionary:
	var send: Dictionary = _client.send_command(&"dock", {"station": station}, 0, opts)
	if int(send.get("seq", 0)) <= 0:
		return send
	var r := _guest_receipt_wait(int(send.seq))
	return r if not r.is_empty() else send

func _send_undock(opts: Dictionary = {}) -> Dictionary:
	var send: Dictionary = _client.send_command(&"undock", {}, 0, opts)
	if int(send.get("seq", 0)) <= 0:
		return send
	var r := _guest_receipt_wait(int(send.seq))
	return r if not r.is_empty() else send

func _capture_saved() -> Dictionary:
	var saved: Dictionary = _runtime.export_host_session()
	return saved

func _restart_host(saved: Dictionary, new_port: int) -> bool:
	if _client != null and is_instance_valid(_client):
		_client.close()
		_client.queue_free()
		_client = null
	RpgSession.leave_net_room("ship_state_restart")
	var blob := {"version": 1, "active": true, "data": saved.duplicate(true)}
	if not bool(_s.host_session.restore(_s, blob)):
		return false
	var res: Dictionary = RpgSession.host_net_room({"port": new_port, "room_name": "ship_state_check",
		"operators": {"guest": {"token": _token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 0.0})
	if not bool(res.get("ok", false)) or not bool(res.get("restored", false)):
		return false
	_port_num = new_port
	_runtime = RpgSession.net_runtime_or_null()
	if _runtime == null:
		return false
	_runtime.set_process(false)
	return true

func _has_key(value: Variant, forbidden: String) -> bool:
	match typeof(value):
		TYPE_DICTIONARY:
			for key in (value as Dictionary):
				if str(key).to_lower() == forbidden or _has_key((value as Dictionary)[key], forbidden):
					return true
			return false
		TYPE_ARRAY:
			for item in (value as Array):
				if _has_key(item, forbidden):
					return true
			return false
	return false

# ---------------------------------------------------------------------------

func _check_damage_dock_undock_reuse() -> void:
	var port: Variant = _port()
	var ship: Ship = _guest_entity()
	check(ship != null and not ship.is_dead, "初始 guest_ship 实体有效")
	if ship == null:
		return
	var hp0 := int(ship.hp)
	var shield0 := float(ship.shield)
	# 1) 真实受击：护盾先吸收，再扣船体
	ship.hit(260.0, CombatDamage.Type.KINETIC)
	var hp_hit := int(ship.hp)
	var shield_hit := float(ship.shield)
	check(hp_hit < hp0 and shield_hit <= 0.0 and float(hp_hit) + shield_hit < float(hp0) + shield0, "实际受击生效：HP %d→%d，盾 %.0f→%.0f" % [hp0, hp_hit, shield0, shield_hit])
	# 2) 真实推进 + 开火：产生热量、弹药消耗与武器冷却
	var fire: Dictionary = _client.send_ship_input(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0,
		"brake_strength": 0.0, "brake_only": false, "fire_slots": [true, false, false, false], "fire_held": [false, false, false, false]})
	check(bool(fire.get("ok", false)), "guest 发送推进+开火 ShipCommand")
	_pump(8, 0.05)
	_poll_only(4)
	var w0: Variant = ship.weapon_slots[0].weapon
	var w0_max_ammo := int(w0.max_ammo)
	var ammo_after_fire := int(w0.ammo)
	var cool_after_thrust := float(ship.cooling_remaining)
	check(ammo_after_fire < w0_max_ammo or float(w0.cooldown_left) > 0.0, "真实开火消耗弹药/进入冷却（弹药 %d/%d，冷却 %.2f）" % [ammo_after_fire, w0_max_ammo, float(w0.cooldown_left)])
	check(cool_after_thrust < float(ship.heat_capacity), "真实推进消耗散热余量（%.1f/%.1f）" % [cool_after_thrust, float(ship.heat_capacity)])
	# 3) 固定可辨识状态（供跨靠泊/离泊/重启断言）：冷却/热量/朝向/第二槽弹药
	# 先发送一条中性瞄准指令对齐朝向（避免恢复/停靠后默认 aim=+x 把船体朝向拉回）。
	_client.send_ship_input(&"guest_ship", {"aim": Vector2.from_angle(0.75), "thrusting": false, "thrust_strength": 0.0,
		"brake_strength": 0.0, "brake_only": false, "fire_slots": [false, false, false, false], "fire_held": [false, false, false, false]})
	_pump(1, 0.05)
	_poll_only(4)
	w0.cooldown_left = 2.5
	if ship.weapon_slots.size() > 1 and is_instance_valid(ship.weapon_slots[1].weapon):
		ship.weapon_slots[1].weapon.ammo = 5
	ship.cooling_remaining = 37.0
	ship.overheated = true
	ship.weapons_armed = false
	ship.rotation = 0.25
	if ship.rotation_node != null:
		ship.rotation_node.rotation = 0.75
	var instance_id := ship.get_instance_id()
	_place_guest_ship(ship, Vector2(150.0, 0.0), Vector2.ZERO)
	var r_dock := _send_dock(&"qiming_station", {"command_id": "ship-state-dock-1"})
	check(bool(r_dock.get("ok", false)) and int(r_dock.get("result", {}).get("hp", -1)) == hp_hit and is_equal_approx(float(r_dock.get("result", {}).get("shield", -1.0)), shield_hit),
		"受击后靠泊成功且回执带真实 HP %d/盾 %.0f" % [int(r_dock.get("result", {}).get("hp", -1)), float(r_dock.get("result", {}).get("shield", -1.0))])
	check(not port._net_ships.has(&"guest_ship") and port._docked_ships.has(&"guest_ship"), "靠泊后舰船从太空列表移入停靠暂存（_docked_ships）")
	var docked_entry: Dictionary = port._docked_ships.get(&"guest_ship", {})
	var docked_node: Variant = docked_entry.get("ship")
	check(docked_node != null and is_instance_valid(docked_node) and (docked_node as Ship).get_instance_id() == instance_id, "靠泊保留同一 Ship 节点实例（未删除/未重建）")
	check(not (docked_node as Ship).is_inside_tree() and not _host_has_guest_ship(), "靠泊后同一 Ship 节点已从真实 BattlefieldHost 移出树（不再受太空伤害）")
	var rec_dock: Dictionary = port._ship_record(&"guest_ship")
	check(not rec_dock.is_empty() and not bool(rec_dock.get("dead", true)) and int(rec_dock.get("hp", -1)) == hp_hit and is_equal_approx(float(rec_dock.get("shield", -1.0)), shield_hit), "靠泊快照记录真实舰体 HP %d/盾 %.0f/存活" % [int(rec_dock.get("hp", -1)), float(rec_dock.get("shield", -1.0))])
	var rec_weapons: Array = rec_dock.get("weapons", [])
	check(rec_weapons.size() == 4 and int(rec_weapons[0].get("ammo", -1)) == ammo_after_fire and int(rec_weapons[1].get("ammo", -1)) == 5 and float(rec_weapons[0].get("cooldown_left", 0.0)) > 2.0,
		"靠泊快照记录弹药/冷却（槽0 弹药 %d/冷却 %.2f，槽1 弹药 %d）" % [int(rec_weapons[0].get("ammo", -1)) if rec_weapons.size() > 0 else -1, float(rec_weapons[0].get("cooldown_left", -1.0)) if rec_weapons.size() > 0 else -1.0, int(rec_weapons[1].get("ammo", -1)) if rec_weapons.size() > 1 else -1])
	check(float(rec_dock.get("cooling_remaining", 100.0)) < 80.0 and bool(rec_dock.get("overheated", false)) and not bool(rec_dock.get("weapons_armed", true)), "靠泊快照记录散热余量 %.1f/过热/武器保险" % float(rec_dock.get("cooling_remaining", -1.0)))
	check(is_equal_approx(float(rec_dock.get("rotation", 0.0)), 0.25) and is_equal_approx(float(rec_dock.get("rotation_node", 0.0)), 0.75), "靠泊快照记录真实朝向（根 %.2f / 船体 %.2f）" % [float(rec_dock.get("rotation", -1.0)), float(rec_dock.get("rotation_node", -1.0))])
	_sync_view_after_wait()
	check(String(_client.snapshot.get("docked_station", "")) == "qiming_station" and int(_client.snapshot.get("berth", -1)) == 0 and _client.snapshot_ship(&"guest_ship").is_empty(), "靠泊快照：停靠启明站/泊位 #0，舰船行移除")
	# 4) 离泊复用同一节点：HP/盾/弹药/冷却/热量/朝向保持，位置为站外对角锚位、零速度
	var r_undock := _send_undock({"command_id": "ship-state-undock-1"})
	check(bool(r_undock.get("ok", false)) and bool(r_undock.get("result", {}).get("reused", false)) and int(r_undock.get("result", {}).get("hp", -1)) == hp_hit and is_equal_approx(float(r_undock.get("result", {}).get("shield", -1.0)), shield_hit),
		"离泊复用同一舰船节点（reused=true）且 HP/盾保持 %d/%.0f" % [int(r_undock.get("result", {}).get("hp", -1)), float(r_undock.get("result", {}).get("shield", -1.0))])
	var ship_after: Ship = _guest_entity()
	check(ship_after != null and ship_after.get_instance_id() == instance_id, "离泊后仍为同一 Ship 实例（未满血重建）")
	if ship_after != null:
		check(int(ship_after.hp) == hp_hit and is_equal_approx(ship_after.shield, shield_hit), "离泊后 HP/盾未恢复（%d/%.0f）" % [int(ship_after.hp), ship_after.shield])
		check(int(ship_after.weapon_slots[0].weapon.ammo) == ammo_after_fire and int(ship_after.weapon_slots[1].weapon.ammo) == 5, "离泊后弹药保持（槽0 %d，槽1 %d）" % [int(ship_after.weapon_slots[0].weapon.ammo), int(ship_after.weapon_slots[1].weapon.ammo)])
		check(float(ship_after.weapon_slots[0].weapon.cooldown_left) > 1.5 and float(ship_after.weapon_slots[0].weapon.cooldown_left) <= 2.5, "离泊后武器冷却保持（%.2f，未清零）" % float(ship_after.weapon_slots[0].weapon.cooldown_left))
		check(float(ship_after.cooling_remaining) >= 37.0 and float(ship_after.cooling_remaining) < 80.0 and ship_after.overheated and not ship_after.weapons_armed, "离泊后散热余量/过热/武器保险保持（%.1f/过热 %s/保险 %s）" % [float(ship_after.cooling_remaining), str(ship_after.overheated), str(not ship_after.weapons_armed)])
		check(is_equal_approx(ship_after.rotation, 0.25) and ship_after.rotation_node != null and is_equal_approx(ship_after.rotation_node.rotation, 0.75), "离泊后朝向保持（根 %.2f / 船体 %.2f）" % [ship_after.rotation, ship_after.rotation_node.rotation if ship_after.rotation_node != null else -1.0])
		check(ship_after.position.distance_to(_station_pos() + Vector2(-280.0, -200.0)) < 6.0 and ship_after.velocity.length() < 1.0, "离泊后位于站外对角锚位且速度为零（偏差 %.1f px）" % ship_after.position.distance_to(_station_pos() + Vector2(-280.0, -200.0)))
	var rec_after: Dictionary = port._ship_record(&"guest_ship")
	check(int(rec_after.get("hp", -1)) == hp_hit and not bool(rec_after.get("dead", true)) and (rec_after.get("position", Vector2.ZERO) as Vector2).distance_to(_station_pos() + Vector2(-280.0, -200.0)) < 8.0, "离泊后记录更新为站外锚位且 HP/存活保持")
	# 5) 离泊后 ShipCommand 可继续控制同一舰船（真实位移）
	_poll_only(4)
	var pos_before := ship_after.position if ship_after != null else Vector2.ZERO
	var thrust: Dictionary = _client.send_ship_input(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0})
	_pump(14, 0.05)
	_poll_only(4)
	var ack: Dictionary = _client.ship_acks.get(int(thrust.get("seq", 0)), {})
	check(bool(ack.get("ok", false)) and StringName(ack.get("code", &"")) == "ok", "离泊后 ShipCommand 回执 ok")
	check(ship_after != null and ship_after.position.distance_to(pos_before) > 3.0, "离泊后同一舰船按 ShipCommand 真实移动（位移 %.1f px）" % [ship_after.position.distance_to(pos_before) if ship_after != null else -1.0])
	# 6) 重连不恢复损伤：硬断线后重连仍是同一实体/同一 HP/盾/弹药/冷却/热量
	_client.hard_disconnect()
	_pump(2, 0.05)
	_poll_only(4)
	check(not bool(_session().operators[&"guest"].get("online", true)), "硬断线后 guest 离线")
	check(await _connect_client(_port_num), "受损后 guest 重连成功")
	var ship_re: Ship = _guest_entity()
	check(ship_re != null and ship_re.get_instance_id() == instance_id and not ship_re.is_dead, "重连后仍是同一受损 Ship 实体（未重建/未复活）")
	if ship_re != null:
		check(int(ship_re.hp) == hp_hit and is_equal_approx(ship_re.shield, shield_hit) and int(ship_re.weapon_slots[0].weapon.ammo) == ammo_after_fire and float(ship_re.cooling_remaining) < 80.0 and ship_re.overheated,
			"重连后 HP/盾/弹药/热量未恢复（HP %d/盾 %.0f/弹药 %d/散热 %.1f）" % [int(ship_re.hp), ship_re.shield, int(ship_re.weapon_slots[0].weapon.ammo), float(ship_re.cooling_remaining)])

func _sync_view_after_wait() -> void:
	_pump(1, 0.05)
	_poll_only(8)

func _host_has_guest_ship() -> bool:
	var ground := current_scene as GravityWellGround
	if ground == null or ground._battle_host == null:
		return false
	for sh in ground._battle_host.ships():
		if sh != null and is_instance_valid(sh) and sh.has_meta(&"rpg_net_ship") and StringName(String(sh.get_meta(&"rpg_net_ship"))) == &"guest_ship":
			return true
	return false

func _check_space_save_restart() -> void:
	var port: Variant = _port()
	var ship: Ship = _guest_entity()
	check(ship != null and not ship.is_dead, "太空保存前 guest_ship 有效")
	if ship == null:
		return
	# 再次实际受击 + 设置可辨识姿态/武器/热量状态
	var hp_before := int(ship.hp)
	ship.hit(140.0, CombatDamage.Type.KINETIC)
	var exp_hp := int(ship.hp)
	var exp_shield := float(ship.shield)
	check(exp_hp < hp_before, "太空保存前再次实际受击（HP %d→%d）" % [hp_before, exp_hp])
	var exp_pos := _station_pos() + Vector2(360.0, -260.0)
	var exp_vel := Vector2(23.0, -11.0)
	ship.position = exp_pos
	ship.velocity = exp_vel
	ship.rotation = 0.77
	if ship.rotation_node != null:
		ship.rotation_node.rotation = 1.23
	ship.cooling_remaining = 48.0
	ship.overheated = true
	ship.weapons_armed = false
	ship.weapon_slots[0].weapon.ammo = 4
	ship.weapon_slots[0].weapon.cooldown_left = 1.75
	if ship.weapon_slots.size() > 2 and is_instance_valid(ship.weapon_slots[2].weapon):
		ship.weapon_slots[2].weapon.ammo = 9
	var saved := _capture_saved()
	check(HostSnapshot.validate(saved).is_empty(), "太空状态 host_session 快照通过严格校验")
	var saved_row: Dictionary = {}
	var ships_blob: Variant = (saved.port.data as Dictionary).get("guest_ships", null)
	if ships_blob is Dictionary:
		saved_row = (ships_blob as Dictionary).get(&"guest_ship", (ships_blob as Dictionary).get("guest_ship", {}))
	check(not saved_row.is_empty() and int(saved_row.get("hp", -1)) == exp_hp and is_equal_approx(float(saved_row.get("shield", -1.0)), exp_shield) and not bool(saved_row.get("dead", true)), "太空快照 guest_ships 保存真实 HP %d/盾 %.0f/存活" % [exp_hp, exp_shield])
	check((saved_row.get("position", Vector2.ZERO) as Vector2).is_equal_approx(exp_pos) and (saved_row.get("velocity", Vector2.ZERO) as Vector2).is_equal_approx(exp_vel) and is_equal_approx(float(saved_row.get("rotation", 0.0)), 0.77) and is_equal_approx(float(saved_row.get("rotation_node", 0.0)), 1.23), "太空快照保存姿态（位置/速度/根朝向/船体朝向）")
	var saved_weapons: Array = saved_row.get("weapons", [])
	check(saved_weapons.size() == 4 and int(saved_weapons[0].get("ammo", -1)) == 4 and is_equal_approx(float(saved_weapons[0].get("cooldown_left", 0.0)), 1.75) and int(saved_weapons[2].get("ammo", -1)) == 9, "太空快照保存弹药与冷却（槽0 4/1.75，槽2 9）")
	check(is_equal_approx(float(saved_row.get("cooling_remaining", 0.0)), 48.0) and bool(saved_row.get("overheated", false)) and not bool(saved_row.get("weapons_armed", true)), "太空快照保存散热余量 48/过热/武器保险")
	check(not _has_key(saved, "token") and not _has_key(saved, "operator_tokens"), "太空快照不含 token/operator_tokens 凭据键")
	# 重启：leave → host_session.restore → host_net_room(restored=true) → 新客户端重连
	var port2 := _free_port()
	check(await _restart_host(saved, port2), "太空保存后重启恢复房主会话（restored=true）")
	port = _port()
	check(port._ship_records.has(&"guest_ship") and int(port._ship_record(&"guest_ship").get("hp", -1)) == exp_hp and is_equal_approx(float(port._ship_record(&"guest_ship").get("shield", -1.0)), exp_shield), "重启后端口恢复舰体记录（HP %d/盾 %.0f）" % [exp_hp, exp_shield])
	check(port._net_ships.is_empty() and port._docked_ships.is_empty(), "重启后未提前生成来宾舰（等待操作者上线恢复）")
	check(await _connect_client(port2), "太空保存重启后 guest 新连接重连成功")
	var ship_re: Ship = _guest_entity()
	check(ship_re != null and not ship_re.is_dead and ship_re.has_meta(&"rpg_net_ship") and StringName(String(ship_re.get_meta(&"rpg_net_ship"))) == &"guest_ship", "重启重连后按同一持久身份 guest_ship 恢复舰船实体")
	if ship_re != null:
		check(ship_re.position.is_equal_approx(exp_pos) and ship_re.velocity.is_equal_approx(exp_vel), "重启后恢复太空姿态（位置/速度与保存一致，非默认锚位）")
		check(is_equal_approx(ship_re.rotation, 0.77) and ship_re.rotation_node != null and is_equal_approx(ship_re.rotation_node.rotation, 1.23), "重启后恢复朝向（根 0.77 / 船体 1.23）")
		check(int(ship_re.hp) == exp_hp and is_equal_approx(ship_re.shield, exp_shield) and exp_hp < ship_re.hp_max, "重启后 HP/盾保持受损值（%d/%.0f，未满血 %d）" % [int(ship_re.hp), ship_re.shield, ship_re.hp_max])
		check(int(ship_re.weapon_slots[0].weapon.ammo) == 4 and int(ship_re.weapon_slots[2].weapon.ammo) == 9 and absf(float(ship_re.weapon_slots[0].weapon.cooldown_left) - 1.75) < 0.2, "重启后弹药/冷却保持（槽0 4/%.2f，槽2 9）" % float(ship_re.weapon_slots[0].weapon.cooldown_left))
		check(absf(float(ship_re.cooling_remaining) - 48.0) < 1.0 and ship_re.overheated and not ship_re.weapons_armed, "重启后散热余量/过热/武器保险保持（%.1f/过热 %s/保险 %s）" % [float(ship_re.cooling_remaining), str(ship_re.overheated), str(not ship_re.weapons_armed)])
	var snap_row: Dictionary = _client.snapshot_ship(&"guest_ship")
	check(not snap_row.is_empty() and int(snap_row.get("hp", -1)) == exp_hp and is_equal_approx(float(snap_row.get("shield", -1.0)), exp_shield) and bool(snap_row.get("alive", false)), "重启后按井快照显示真实受损 HP/盾（%d/%.0f）" % [int(snap_row.get("hp", -1)), float(snap_row.get("shield", -1.0))])
	_pump(1, 0.05)
	_poll_only(4)
	check(ship_re != null and is_instance_valid(ship_re) and not ship_re.is_dead and int(ship_re.hp) == exp_hp, "重启恢复后推进 tick 不恢复损伤/不复活")

func _check_berth_save_restart() -> void:
	var port: Variant = _port()
	var ship: Ship = _guest_entity()
	check(ship != null and not ship.is_dead, "泊位保存前 guest_ship 有效")
	if ship == null:
		return
	var hp_before := int(ship.hp)
	ship.hit(80.0, CombatDamage.Type.KINETIC)
	var exp_hp := int(ship.hp)
	var exp_shield := float(ship.shield)
	check(exp_hp < hp_before, "泊位保存前实际受击（HP %d→%d）" % [hp_before, exp_hp])
	_client.send_ship_input(&"guest_ship", {"aim": Vector2.from_angle(0.66), "thrusting": false, "thrust_strength": 0.0,
		"brake_strength": 0.0, "brake_only": false, "fire_slots": [false, false, false, false], "fire_held": [false, false, false, false]})
	_pump(1, 0.05)
	_poll_only(4)
	ship.rotation = 0.33
	if ship.rotation_node != null:
		ship.rotation_node.rotation = 0.66
	ship.cooling_remaining = 37.0
	ship.overheated = true
	ship.weapons_armed = false
	ship.weapon_slots[0].weapon.ammo = 2
	ship.weapon_slots[0].weapon.cooldown_left = 2.25
	if ship.weapon_slots.size() > 1 and is_instance_valid(ship.weapon_slots[1].weapon):
		ship.weapon_slots[1].weapon.ammo = 6
	_place_guest_ship(ship, Vector2(150.0, 0.0), Vector2.ZERO)
	var r_dock := _send_dock(&"qiming_station", {"command_id": "ship-state-dock-2"})
	check(bool(r_dock.get("ok", false)) and int(r_dock.get("result", {}).get("berth", -1)) == 0, "受损舰靠泊启明站（泊位 #0）")
	var rec_dock: Dictionary = port._ship_record(&"guest_ship")
	check(int(rec_dock.get("hp", -1)) == exp_hp and is_equal_approx(float(rec_dock.get("shield", -1.0)), exp_shield) and float(rec_dock.get("cooling_remaining", 0.0)) < 80.0 and int(rec_dock.get("weapons", [{}])[0].get("ammo", -1)) == 2, "停靠记录含真实受损舰体（HP %d/盾 %.0f/散热 %.1f/弹药 2）" % [int(rec_dock.get("hp", -1)), float(rec_dock.get("shield", -1.0)), float(rec_dock.get("cooling_remaining", -1.0))])
	var saved := _capture_saved()
	check(HostSnapshot.validate(saved).is_empty(), "泊位状态 host_session 快照通过严格校验")
	var saved_row: Dictionary = {}
	var ships_blob: Variant = (saved.port.data as Dictionary).get("guest_ships", null)
	if ships_blob is Dictionary:
		saved_row = (ships_blob as Dictionary).get(&"guest_ship", (ships_blob as Dictionary).get("guest_ship", {}))
	var econ_blob: Variant = (saved.port.data as Dictionary).get("guest_economy", null)
	var econ_row: Dictionary = {}
	if econ_blob is Dictionary:
		econ_row = (econ_blob as Dictionary).get(&"guest", (econ_blob as Dictionary).get("guest", {}))
	check(not saved_row.is_empty() and int(saved_row.get("hp", -1)) == exp_hp and not bool(saved_row.get("dead", true)) and String(econ_row.get("docked_station", "")) == "qiming_station" and int(econ_row.get("berth", -1)) == 0,
		"泊位快照同时保存停靠/泊位与真实受损舰体（HP %d/盾 %.0f）" % [int(saved_row.get("hp", -1)), float(saved_row.get("shield", -1.0))])
	var port2 := _free_port()
	check(await _restart_host(saved, port2), "泊位保存后重启恢复房主会话（restored=true）")
	port = _port()
	check(StringName(port._operator_docked(&"guest")) == &"qiming_station" and int(port._operator_berth(&"guest")) == 0, "重启后恢复实际停靠/泊位 #0")
	check(port._ship_records.has(&"guest_ship") and int(port._ship_record(&"guest_ship").get("hp", -1)) == exp_hp and is_equal_approx(float(port._ship_record(&"guest_ship").get("shield", -1.0)), exp_shield), "重启后恢复泊位舰体记录（HP %d/盾 %.0f）" % [exp_hp, exp_shield])
	check(port._docked_ships.is_empty() and port._net_ships.is_empty(), "重启后泊位来宾无内存节点/未提前生成舰船")
	check(await _connect_client(port2), "泊位保存重启后 guest 新连接重连成功")
	check(String(_client.snapshot.get("docked_station", "")) == "qiming_station" and int(_client.snapshot.get("berth", -1)) == 0 and _client.snapshot_ship(&"guest_ship").is_empty(), "重连后仍停靠（快照停靠/泊位 #0，无本机舰行）")
	check(port._net_ships.is_empty() and port._docked_ships.is_empty() and StringName(_session().operators[&"guest"].control_mode) == &"docked", "重连后保持停靠且未生成舰船（control=docked）")
	var r_undock := _send_undock({"command_id": "ship-state-undock-2"})
	check(bool(r_undock.get("ok", false)) and not bool(r_undock.get("result", {}).get("reused", true)) and int(r_undock.get("result", {}).get("previous_berth", -1)) == 0 and int(r_undock.get("result", {}).get("hp", -1)) == exp_hp,
		"重启后离泊按记录重建（reused=false）并保留 HP %d/原泊位 #0" % int(r_undock.get("result", {}).get("hp", -1)))
	var ship_re: Ship = _guest_entity()
	check(ship_re != null and not ship_re.is_dead and ship_re.has_meta(&"rpg_net_ship") and StringName(String(ship_re.get_meta(&"rpg_net_ship"))) == &"guest_ship", "重启后离泊重建同一持久身份 guest_ship")
	if ship_re != null:
		check(ship_re.position.distance_to(_station_pos() + Vector2(-280.0, -200.0)) < 6.0 and ship_re.velocity.length() < 1.0, "重启后离泊位于站外对角锚位且速度为零（偏差 %.1f px）" % ship_re.position.distance_to(_station_pos() + Vector2(-280.0, -200.0)))
		check(int(ship_re.hp) == exp_hp and is_equal_approx(ship_re.shield, exp_shield) and exp_hp < ship_re.hp_max, "重启后离泊保留受损 HP/盾（%d/%.0f，未满血 %d）" % [int(ship_re.hp), ship_re.shield, ship_re.hp_max])
		check(int(ship_re.weapon_slots[0].weapon.ammo) == 2 and int(ship_re.weapon_slots[1].weapon.ammo) == 6 and float(ship_re.weapon_slots[0].weapon.cooldown_left) > 1.5 and float(ship_re.weapon_slots[0].weapon.cooldown_left) <= 2.25, "重启后离泊保留弹药/冷却（槽0 2/%.2f，槽1 6）" % float(ship_re.weapon_slots[0].weapon.cooldown_left))
		check(float(ship_re.cooling_remaining) >= 30.0 and float(ship_re.cooling_remaining) < 80.0 and ship_re.overheated and not ship_re.weapons_armed, "重启后离泊保留散热余量/过热/武器保险（%.1f/过热 %s/保险 %s）" % [float(ship_re.cooling_remaining), str(ship_re.overheated), str(not ship_re.weapons_armed)])
		check(is_equal_approx(ship_re.rotation, 0.33) and ship_re.rotation_node != null and is_equal_approx(ship_re.rotation_node.rotation, 0.66), "重启后离泊保留朝向（根 %.2f / 船体 %.2f）" % [ship_re.rotation, ship_re.rotation_node.rotation if ship_re.rotation_node != null else -1.0])
	var rec_after: Dictionary = port._ship_record(&"guest_ship")
	check(int(rec_after.get("hp", -1)) == exp_hp and not bool(rec_after.get("dead", true)) and (rec_after.get("position", Vector2.ZERO) as Vector2).distance_to(_station_pos() + Vector2(-280.0, -200.0)) < 8.0, "重启后离泊记录更新为站外锚位且 HP/存活保持")

func _check_fatal_hit_during_disconnect() -> void:
	var port: Variant = _port()
	var ship: Ship = _guest_entity()
	check(ship != null and not ship.is_dead, "致命命中测试前 guest_ship 有效")
	if ship == null:
		return
	# 断线（托管撤离中）期间遭致命命中
	_client.hard_disconnect()
	_pump(4, 0.05)
	_poll_only(6)
	check(not bool(_session().operators[&"guest"].get("online", true)) and StringName(_session().operators[&"guest"].control_mode) == &"autopilot_evacuate", "断线后 guest 离线并转 autopilot_evacuate")
	check(StringName(port.ship_control.get(&"guest_ship", &"")) == &"autopilot_evacuate", "断线托管期间端口控制方式 autopilot_evacuate")
	ship.hit(99999.0, CombatDamage.Type.KINETIC)
	check(ship.is_dead, "断线期间致命命中使真实舰船死亡")
	check(port._ship_record_dead(&"guest_ship") and bool(port._ship_record(&"guest_ship").get("dead", false)) and not bool(port._ship_record(&"guest_ship").get("death_event_sent", true)), "死亡回调立即持久化死亡状态（dead=true，事件待发）")
	check(StringName(port.ship_control.get(&"guest_ship", &"")) == &"dead", "死亡后端口控制方式 dead")
	_pump(1, 0.05)
	_poll_only(4)
	check(not port._net_ships.has(&"guest_ship") and bool(port._ship_record(&"guest_ship").get("death_event_sent", false)), "死亡后舰船移出太空列表并标记事件已发")
	check(StringName(_session().operators[&"guest"].control_mode) == &"dead", "会话操作者控制方式切 dead")
	var destroyed_count := 0
	var destroyed_has_key := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"ship_destroyed" and StringName(String(ev.get("payload", {}).get("ship", ""))) == &"guest_ship":
			destroyed_count += 1
			if (ev.get("payload", {}) as Dictionary).has("event_key"):
				destroyed_has_key = true
	check(destroyed_count == 1, "断线期间致命命中只产生一次 ship_destroyed 可靠事件（%s）" % ("战斗桥事件" if destroyed_has_key else "端口事件"))
	_pump(2, 0.05)
	_poll_only(4)
	var destroyed_again := 0
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"ship_destroyed" and StringName(String(ev.get("payload", {}).get("ship", ""))) == &"guest_ship":
			destroyed_again += 1
	check(destroyed_again == 1, "死亡事件不重复发布")
	# 重连不复活
	check(await _connect_client(_port_num), "死亡后 guest 重连成功")
	check(StringName(_session().operators[&"guest"].control_mode) == &"dead", "重连后会话控制方式仍为 dead")
	check(_guest_entity() == null and port._net_ships.is_empty() and port._docked_ships.is_empty(), "重连后不生成新舰（死亡不复活）")
	check(_client.snapshot_ship(&"guest_ship").is_empty(), "重连快照不含存活本机舰行")
	check(not port.controls_ship(&"guest", &"guest_ship", _session()), "死亡后 controls_ship=false")
	var s_send: Dictionary = _client.send_ship_input(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": true})
	_pump(1, 0.05)
	_poll_only(6)
	var dead_ack: Dictionary = _client.ship_acks.get(int(s_send.get("seq", 0)), {})
	check(not bool(dead_ack.get("ok", true)) and StringName(dead_ack.get("code", &"")) == &"forbidden_ship", "死亡后 ShipCommand 被拒 forbidden_ship")
	var dock_send: Dictionary = _client.send_command(&"dock", {"station": &"qiming_station"}, 0)
	var dock_receipt := _guest_receipt_wait(int(dock_send.get("seq", 0)))
	check(not bool(dock_receipt.get("ok", true)) and StringName(dock_receipt.get("code", &"")) == &"ship_destroyed", "死亡后靠泊命令被拒 ship_destroyed")
	check(_guest_entity() == null and not _host_has_guest_ship(), "死亡后无任何存活/新生成 guest_ship 实体")
	# 死亡状态随存档重启持久：仍不复活
	var saved := _capture_saved()
	check(HostSnapshot.validate(saved).is_empty(), "死亡状态 host_session 快照通过严格校验")
	var saved_row: Dictionary = {}
	var ships_blob: Variant = (saved.port.data as Dictionary).get("guest_ships", null)
	if ships_blob is Dictionary:
		saved_row = (ships_blob as Dictionary).get(&"guest_ship", (ships_blob as Dictionary).get("guest_ship", {}))
	check(not saved_row.is_empty() and bool(saved_row.get("dead", false)) and bool(saved_row.get("death_event_sent", false)), "死亡快照 guest_ships 保存 dead=true/death_event_sent=true")
	var port2 := _free_port()
	check(await _restart_host(saved, port2), "死亡状态保存后重启恢复房主会话（restored=true）")
	port = _port()
	check(port._ship_record_dead(&"guest_ship") and port._net_ships.is_empty() and port._docked_ships.is_empty(), "重启后死亡状态恢复且不生成舰船")
	check(StringName(_session().operators[&"guest"].control_mode) == &"dead", "重启后操作者控制方式恢复 dead")
	check(await _connect_client(port2), "死亡状态重启后 guest 重连成功")
	check(StringName(_session().operators[&"guest"].control_mode) == &"dead" and _guest_entity() == null and port._net_ships.is_empty() and _guest_entity() == null, "重启重连后仍死亡不复活、不生成新舰")
	check(_client.snapshot_ship(&"guest_ship").is_empty(), "重启重连快照仍无存活本机舰行")
	check(not port.controls_ship(&"guest", &"guest_ship", _session()), "重启后死亡舰 controls_ship=false")
	var s2: Dictionary = _client.send_ship_input(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": true})
	_pump(1, 0.05)
	_poll_only(6)
	var dead_ack2: Dictionary = _client.ship_acks.get(int(s2.get("seq", 0)), {})
	check(not bool(dead_ack2.get("ok", true)) and StringName(dead_ack2.get("code", &"")) == &"forbidden_ship", "重启后死亡舰 ShipCommand 仍被拒 forbidden_ship")
	var after_restart_destroyed := 0
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"ship_destroyed" and StringName(String(ev.get("payload", {}).get("ship", ""))) == &"guest_ship":
			after_restart_destroyed += 1
	check(after_restart_destroyed == 0, "重启后不重复发布已记录的 ship_destroyed 事件")
