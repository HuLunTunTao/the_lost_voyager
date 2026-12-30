extends "res://scripts/test/counted_check_tree.gd"

## 真实四进程（房主 A + 来宾 A → 存档 → 房主 B 读档恢复 → 来宾 B 新进程重连）靠泊/买入/重启恢复验收端点
## （由 tools/testing/rpg_net/run_dock_restart.py 启动）：
##   RPG_DR_ROLE=host_a|guest_a|host_b|guest_b、RPG_DR_PORT、RPG_DR_OPERATOR、RPG_DR_TOKEN、RPG_DR_SAVE、
##   RPG_DR_WATCHDOG_MS；host_b/guest_b 另带 driver 从 host_a/guest_a 结果传入的期望值（RPG_DR_EXPECT_*）。
## host_a：真实新局进井 + 开房；等 guest A 正常飞行到站靠泊、买入 compute_chip、幂等重放；写当前格式存档（host_session 含
##   guest_economy/market_versions），校验落盘字节不含令牌/凭据键。
## guest_a：房间页加入 → RpgGuestWell；真实 ShipCommand 飞行到站 → dock（房主校验位置/速度/站点/泊位）→ 买入 compute_chip
##   （command_id=dr-buy-1）→ 同 command_id 重放取回 duplicate 原回执；等房主离开后退出。
## host_b：新进程读档（RpgSession.continue_saved_game）→ 校验存档恢复的来宾钱包/货舱/实际泊位/市场版本与真实库存 →
##   host_net_room 恢复权威会话（新房间令牌，旧令牌不落盘）→ 等 guest B 重连（仍停靠、不重生舰船）→ 重放 duplicate 不改变
##   钱包/货舱/版本/库存 → 停靠中再买入 fusion_cell → 离泊释放泊位并在站外重生舰船。
## guest_b：新进程房间页加入 → welcome resume=true；快照确认钱包/货舱/停靠/泊位/市场版本/库存与重启前一致且无本机舰行 →
##   重放原 command_id 取回 duplicate 原回执且状态不变 → 停靠中买入 fusion_cell → 离泊后本机舰节点在站外出现。
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

func _run() -> void:
	var watchdog_ms := int(_env("RPG_DR_WATCHDOG_MS", "45000"))
	create_timer(float(watchdog_ms) / 1000.0).timeout.connect(func() -> void:
		print("RPG_DR_TIMEOUT ", _env("RPG_DR_ROLE", ""))
		quit(3))
	var role := _env("RPG_DR_ROLE", "")
	match role:
		"host_a":
			await _run_host_a()
		"guest_a":
			await _run_guest_a()
		"host_b":
			await _run_host_b()
		"guest_b":
			await _run_guest_b()
		"host_c":
			await _run_host_c()
		"guest_c":
			await _run_guest_c()
		_:
			print("RPG_DR_ERROR unknown role ", role)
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

func _wait(cond: Callable, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())

## host_b 冻结世界时钟下的按需泵：每轮只轮询网络/出站；仅当权威会话队列有命令时推进 1 tick（世界时钟约只走命令数 tick，
## 避免 12s 星历周期商船补给改变库存，保证重启后库存/版本/重复回执断言确定性）。
func _pump_host_b(s: UniverseState, rt: Node, session: Variant, frames: int = 1) -> void:
	for i in frames:
		if rt != null and is_instance_valid(rt):
			rt._process(0.0)
		if s != null and rt != null and session != null and int(session.queued_count()) > 0:
			s.advance_time(1.0 / 60.0)
			rt._process(0.0)
		OS.delay_msec(3)

func _wait_b(s: UniverseState, rt: Node, session: Variant, cond: Callable, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		_pump_host_b(s, rt, session, 1)
		await process_frame
	return bool(cond.call())

func _wait_ground(timeout_frames: int = 90) -> GravityWellGround:
	for i in timeout_frames:
		await process_frame
		var ground := current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			return ground
	return null

func _read_bytes(path: String) -> PackedByteArray:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return PackedByteArray()
	return file.get_buffer(file.get_length())

func _bytes_contain(bytes: PackedByteArray, text: String) -> bool:
	if text.is_empty():
		return false
	var needle := text.to_utf8_buffer()
	if needle.is_empty() or bytes.size() < needle.size():
		return false
	for i in range(0, bytes.size() - needle.size() + 1):
		var matched := true
		for j in needle.size():
			if bytes[i + j] != needle[j]:
				matched = false
				break
		if matched:
			return true
	return false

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

func _new_token() -> String:
	return "tok_guest_a_dr"

func _new_token_b() -> String:
	return "tok_guest_b_dr"

func _new_token_c() -> String:
	return "tok_guest_c_dr"

# ---------------------------------------------------------------------------
# 来宾飞行/靠泊辅助（真实 ShipCommand + 同一网关 dock/undock）

func _own_row(v: Variant, guest: Node) -> Dictionary:
	var sid: StringName = guest.own_ship_id()
	if sid.is_empty() and v != null:
		sid = v.own_ship_id()
	if sid.is_empty():
		return {}
	return v.ship(sid)

func _station_row(v: Variant, station_id: StringName) -> Dictionary:
	var rows: Variant = v.snapshot.get("stations", [])
	if rows is Array:
		for st in (rows as Array):
			if st is Dictionary and StringName(st.get("id", &"")) == station_id:
				return st
	return {}

func _fly_and_dock(guest: Node, room: Node, station_id: StringName, target_dist: float = 150.0, timeout_ms: int = 10000) -> Dictionary:
	var v: Variant = room.view
	var st_row := _station_row(v, station_id)
	if st_row.is_empty():
		return {"ok": false, "reason": "no_station_row"}
	var st_pos := Vector2(float(st_row.get("x", 0.0)), float(st_row.get("y", 0.0)))
	var start_ms := Time.get_ticks_msec()
	var deadline := start_ms + timeout_ms
	var phase := "approach"
	var last_send := -1000
	var next_dock_ms := 0
	var sent := 0
	var last_dist := -1.0
	var last_speed := -1.0
	var last_code := ""
	var cmd := ShipCommand.new()
	while Time.get_ticks_msec() < deadline:
		if v.is_docked() and String(v.docked_station) == String(station_id):
			return {"ok": true, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": last_dist, "speed": last_speed, "last_code": last_code}
		var row := _own_row(v, guest)
		if not row.is_empty():
			var pos := Vector2(float(row.get("x", 0.0)), float(row.get("y", 0.0)))
			var vel := Vector2(float(row.get("vx", 0.0)), float(row.get("vy", 0.0)))
			var to_station := st_pos - pos
			var dist := to_station.length()
			var speed := vel.length()
			last_dist = dist
			last_speed = speed
			if phase == "approach" and dist <= target_dist:
				phase = "brake"
			if phase == "brake" and speed <= 12.0:
				phase = "ready"
			if phase == "approach":
				cmd.aim_direction = to_station.normalized() if dist > 0.001 else Vector2.RIGHT
				cmd.thrusting = true
				cmd.thrust_strength = 1.0
				cmd.brake_strength = 0.0
				cmd.brake_only = false
			elif phase == "brake":
				cmd.thrusting = false
				cmd.thrust_strength = 0.0
				cmd.brake_strength = 1.0
				cmd.brake_only = false
			else:
				cmd.thrusting = false
				cmd.thrust_strength = 0.0
				cmd.brake_strength = 0.0
				cmd.brake_only = false
			var now := Time.get_ticks_msec()
			if phase == "ready":
				if now >= next_dock_ms:
					guest.send_command_now(cmd)
					sent += 1
					var dock_req: Dictionary = guest.request_dock(station_id)
					var seq := int(dock_req.get("seq", 0))
					next_dock_ms = now + 600
					var wait_until := Time.get_ticks_msec() + 700
					var receipt: Dictionary = {}
					while Time.get_ticks_msec() < wait_until:
						if seq > 0:
							receipt = v.last_receipt_for(seq)
						if not receipt.is_empty():
							break
						await process_frame
					if bool(receipt.get("ok", false)):
						return {"ok": true, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": dist, "speed": speed,
							"receipt": receipt, "last_code": String(receipt.get("code", ""))}
					last_code = String(receipt.get("code", "timeout"))
					if last_code == "too_far":
						phase = "approach"
					elif last_code == "too_fast":
						phase = "brake"
			elif now - last_send >= 40:
				guest.send_command_now(cmd)
				sent += 1
				last_send = now
		await process_frame
	return {"ok": false, "sent": sent, "ms": Time.get_ticks_msec() - start_ms, "distance": last_dist, "speed": last_speed, "last_code": last_code}

func _wait_panel_receipt(panel: Variant, seq: int, timeout_ms: int = 6000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if int(panel.last_receipt.get("seq", 0)) == seq and not panel.last_receipt.is_empty():
			return panel.last_receipt
		await process_frame
	return {}

func _wait_view_receipt(room: Node, seq: int, timeout_ms: int = 6000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		var r: Dictionary = room.view.last_receipt_for(seq)
		if not r.is_empty():
			return r
		await process_frame
	return {}

func _wait_guest_cond(_guest: Node, cond: Callable, timeout_ms: int = 8000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())

## 房间页正常入口加入并进入 RpgGuestWell；返回 guest 节点或 null。
func _join_via_room_page(port: int, operator: String, token: String) -> Node:
	SceneManager.change_scene("rpg_net_room_page")
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "RpgNetRoomPage":
			break
	var page := current_scene
	check(page != null and page.name == "RpgNetRoomPage", "guest: 正常入口房间页加载")
	if page == null or page.name != "RpgNetRoomPage":
		return null
	var addr_edit := page.find_child("JoinAddress", true, false) as LineEdit
	var port_edit := page.find_child("JoinPort", true, false) as LineEdit
	var op_edit := page.find_child("JoinOperator", true, false) as LineEdit
	var token_edit := page.find_child("JoinToken", true, false) as LineEdit
	var join_btn := page.find_child("JoinRoomButton", true, false) as Button
	check(addr_edit != null and port_edit != null and op_edit != null and token_edit != null and join_btn != null, "guest: 房间页入房控件就绪")
	if join_btn == null:
		return null
	addr_edit.text = "127.0.0.1"
	port_edit.text = str(port)
	op_edit.text = operator
	token_edit.text = token
	join_btn.pressed.emit()
	for i in 60:
		await process_frame
		if current_scene != null and current_scene.has_method("trade_policy_panel"):
			break
	var guest: Node = current_scene
	check(guest != null and guest.name == "RpgGuestWell", "guest: 加入后进入来宾只读重力井 RpgGuestWell")
	return guest

# ---------------------------------------------------------------------------
# HOST A：新局开房 → 等 guest A 靠泊/买入/重放 → 写当前格式存档

func _run_host_a() -> void:
	var port := int(_env("RPG_DR_PORT", "46800"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var token := _env("RPG_DR_TOKEN", _new_token())
	var save_path := _env("RPG_DR_SAVE", "")
	var op_name := StringName(operator)
	RpgSession.start_new_session(false)
	var ground := await _wait_ground()
	check(ground != null, "host_a: 正常新游戏进井就绪")
	if ground == null:
		done("rpg_net_dock_restart_host_a")
		return
	var s: UniverseState = RpgSession.state
	var market: StationMarketState = s.market_for(&"qiming_station")
	check(market != null and market.has_commodity(&"compute_chip") and market.has_commodity(&"fusion_cell"), "host_a: 启明站真实市场挂牌 compute_chip/fusion_cell")
	var stock_chip0 := market.stock_of(&"compute_chip")
	var stock_cell0 := market.stock_of(&"fusion_cell")
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "dock_restart_room",
		"operators": {operator: {"token": token, "well": &"qiming_hub", "docked_station": &"qiming_station",
			"credits": 1000, "cargo": {}, "cargo_capacity": 20}}})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "host_a: RpgSession.host_net_room 开房成功（默认回环）")
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host() and rt.bind_address == "127.0.0.1" and not rt.lan_exposed, "host_a: 默认仅绑定回环 127.0.0.1")
	if rt == null or not rt.is_host():
		done("rpg_net_dock_restart_host_a")
		return
	var session: Variant = rt.session
	print("RPG_DR_HOST_READY ", JSON.stringify({"role": "host_a", "port": port, "operator": operator}))
	var online := await _wait(func() -> bool: return session.is_operator_online(op_name), 14000)
	check(online, "host_a: guest 经真实 ENet 上线")
	check(StringName(rt.port_obj._operator_docked(op_name)) == &"" and int(rt.port_obj._operator_berth(op_name)) == -1,
		"host_a: 房间配置 docked_station 不伪造靠泊（guest 初始未停靠/泊位 -1）")
	# 太空阶段：真实受击 + 可辨识舰体状态 → 写“太空保存”存档（供 host_c/guest_c 重启恢复验收）
	var space_save_path := _env("RPG_DR_SAVE_SPACE", "")
	var space_saved := false
	var space_ship_row: Dictionary = {}
	var ship_ready := await _wait(func() -> bool: return rt.port_obj._net_ships.has(&"guest_ship") and rt.port_obj._ship_alive((rt.port_obj._net_ships[&"guest_ship"] as Dictionary).get("ship")), 10000)
	check(ship_ready, "host_a: guest_ship 在太空生成")
	if ship_ready:
		var ent: Variant = (rt.port_obj._net_ships[&"guest_ship"] as Dictionary).get("ship")
		ent.hit(180.0, CombatDamage.Type.KINETIC)
		ent.weapon_slots[0].weapon.ammo = 4
		ent.weapon_slots[0].weapon.cooldown_left = 2.0
		ent.cooling_remaining = 40.0
		ent.overheated = true
		ent.weapons_armed = false
		ent.rotation = 0.31
		check(int(ent.hp) < 500 and float(ent.shield) <= 0.0, "host_a: guest 太空实际受击（HP %d/盾 %.0f）" % [int(ent.hp), float(ent.shield)])
		if not space_save_path.is_empty():
			await create_timer(0.12).timeout
			var space_res: Dictionary = RpgSession.save_game(space_save_path)
			space_saved = bool(space_res.get("ok", false)) and FileAccess.file_exists(space_save_path)
			check(space_saved, "host_a: 太空受损状态写入当前格式存档（%s）" % space_save_path)
			var space_bytes := _read_bytes(space_save_path)
			check(space_bytes.size() > 0 and not _bytes_contain(space_bytes, token), "host_a: 太空存档落盘字节不含来宾令牌明文")
			var space_ships: Variant = (s.host_session.data.port.data as Dictionary).get("guest_ships", null)
			if space_ships is Dictionary:
				var raw_space: Variant = (space_ships as Dictionary).get(&"guest_ship", (space_ships as Dictionary).get("guest_ship", null))
				if raw_space is Dictionary:
					space_ship_row = _clean(raw_space)
			check(not space_ship_row.is_empty() and int(space_ship_row.get("hp", -1)) < 500 and not bool(space_ship_row.get("dead", true)) and int(space_ship_row.get("weapons", [{}])[0].get("ammo", -1)) == 4,
				"host_a: 太空存档 guest_ships 保存受损舰体（HP %d/盾 %.1f/弹药 4）" % [int(space_ship_row.get("hp", -1)), float(space_ship_row.get("shield", -1.0))])
	var ready := await _wait(func() -> bool:
		return StringName(rt.port_obj._operator_docked(op_name)) == &"qiming_station" \
			and int(rt.port_obj._operator_berth(op_name)) == 0 \
			and int(rt.port_obj._operator_wallet(op_name)) < 1000 \
			and int(rt.port_obj._operator_cargo_qty(op_name, &"compute_chip")) == 1 \
			and int(rt.port_obj._market_version(&"qiming_station", &"compute_chip")) == 1, 22000)
	check(ready, "host_a: guest 已实际靠泊（泊位 #%d）并买入 compute_chip（钱包 %d/货舱 %d）" % [int(rt.port_obj._operator_berth(op_name)), int(rt.port_obj._operator_wallet(op_name)), int(rt.port_obj._operator_cargo_qty(op_name, &"compute_chip"))])
	check(not rt.port_obj._net_ships.has(&"guest_ship"), "host_a: 靠泊后 guest_ship 已入泊移出太空")
	# 等 guest 的幂等重放到达（duplicates>=1）后再存档，确保存档覆盖原始回执/command_id 映射。
	var dup_seen := await _wait(func() -> bool: return int(session.stats.duplicates) >= 1, 8000)
	check(dup_seen, "host_a: guest 同 command_id 幂等重放已到达（duplicates=%d）" % int(session.stats.duplicates))
	await create_timer(0.25).timeout
	var guest_wallet := int(rt.port_obj._operator_wallet(op_name))
	var guest_cargo: Dictionary = _clean(rt.port_obj.operator_cargo.get(op_name, {}))
	var guest_berth := int(rt.port_obj._operator_berth(op_name))
	var guest_docked := String(rt.port_obj._operator_docked(op_name))
	var mv: Dictionary = _clean(rt.port_obj.market_versions)
	var stock_chip_saved := market.stock_of(&"compute_chip")
	var stock_cell_saved := market.stock_of(&"fusion_cell")
	var save_res: Dictionary = RpgSession.save_game(save_path)
	check(bool(save_res.get("ok", false)) and FileAccess.file_exists(save_path), "host_a: 当前格式存档写入成功（%s）" % save_path)
	var hs_data: Dictionary = s.host_session.data
	check(bool(s.host_session.active) and String(hs_data.port.kind) == "session" and hs_data.port.data.has("guest_economy") and hs_data.port.data.has("market_versions"),
		"host_a: 存档 host_session 端口快照含 guest_economy/market_versions")
	var ge: Dictionary = {}
	var ge_raw: Variant = hs_data.port.data.guest_economy
	if ge_raw is Dictionary:
		if (ge_raw as Dictionary).has(op_name):
			ge = (ge_raw as Dictionary)[op_name]
		elif (ge_raw as Dictionary).has(String(op_name)):
			ge = (ge_raw as Dictionary)[String(op_name)]
	check(int(ge.get("wallet", -1)) == guest_wallet and int(ge.get("berth", -1)) == guest_berth and String(ge.get("docked_station", "")) == guest_docked and int((ge.get("cargo", {}) as Dictionary).get("compute_chip", 0)) == 1 and int(ge.get("cargo_capacity", 0)) == 20,
		"host_a: 快照持久化 guest 钱包 %d/货舱 compute_chip=1/停靠 %s/泊位 #%d" % [guest_wallet, guest_docked, guest_berth])
	check(int(hs_data.port.data.market_versions.get("qiming_station/compute_chip", -1)) == 1, "host_a: 快照持久化市场版本 compute_chip v1")
	var bytes := _read_bytes(save_path)
	var host_token := String(rt.room_tokens.get(&"player", ""))
	check(bytes.size() > 0 and not _bytes_contain(bytes, token) and not _bytes_contain(bytes, host_token), "host_a: 落盘字节不含 guest/房主令牌明文")
	check(not _has_key(hs_data, "token") and not _has_key(hs_data, "operator_tokens") and not _has_key(hs_data.port.data, "token"), "host_a: 快照无 token/operator_tokens 凭据字段")
	var berth_ship_row: Dictionary = _clean(rt.port_obj._ship_record(&"guest_ship"))
	check(not berth_ship_row.is_empty() and int(berth_ship_row.get("hp", -1)) == int(space_ship_row.get("hp", -2)) and int(berth_ship_row.get("hp", -1)) < 500 and not bool(berth_ship_row.get("dead", true)),
		"host_a: 泊位存档保留太空受击后的 HP（%d，未回满 500）" % int(berth_ship_row.get("hp", -1)))
	var berth_w0: Array = berth_ship_row.get("weapons", []) if berth_ship_row.get("weapons", []) is Array else []
	check(berth_w0.size() == 4 and int(berth_w0[0].get("ammo", -1)) > 0 and not bool(berth_ship_row.get("weapons_armed", true)), "host_a: 泊位存档保留弹药 %d/武器保险关闭" % (int(berth_w0[0].get("ammo", -1)) if berth_w0.size() > 0 else -1))
	var summary := {"role": "host_a", "ok": true, "port": port, "operator": operator, "save_path": save_path,
		"space_save_path": space_save_path, "space_saved": space_saved, "space_ship": space_ship_row, "berth_ship": berth_ship_row,
		"guest_wallet": guest_wallet, "guest_cargo": guest_cargo, "guest_docked": guest_docked, "guest_berth": guest_berth,
		"market_versions": mv, "stock_chip0": stock_chip0, "stock_chip": stock_chip_saved,
		"stock_cell0": stock_cell0, "stock_cell": stock_cell_saved,
		"save_bytes": bytes.size(), "has_no_token": not _bytes_contain(bytes, token),
		"stats": _clean(session.stats), "checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_a_saved")
	await create_timer(0.4).timeout
	done("rpg_net_dock_restart_host_a")

# ---------------------------------------------------------------------------
# GUEST A：正常飞行到站靠泊 → 买入 compute_chip → 幂等重放 → 等房主离开

func _run_guest_a() -> void:
	var port := int(_env("RPG_DR_PORT", "46800"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var token := _env("RPG_DR_TOKEN", _new_token())
	var op_name := StringName(operator)
	var guest: Node = await _join_via_room_page(port, operator, token)
	if guest == null:
		done("rpg_net_dock_restart_guest_a")
		return
	guest.poll_local_input = false
	guest.set_auto_reconnect(false)
	check(RpgSession.state == null and RpgSession.net_client_active and root.get_node_or_null("RpgBattleHosts") == null, "guest_a: 不持有本地 UniverseState / 无本地战斗宿主")
	var room: Node = guest.room()
	check(room != null and room.is_client() and Gateway.is_networked(), "guest_a: 客户端运行时与网关房间模式就绪")
	var panel: Variant = guest.trade_policy_panel()
	var ready_ok := await _wait_guest_cond(guest, func() -> bool: return guest.status() == &"connected" and guest.own_ship_id() == &"guest_ship", 12000)
	check(ready_ok, "guest_a: 连接就绪并识别本机舰 guest_ship")
	var v: Variant = room.view
	var snap_ok := await _wait_guest_cond(guest, func() -> bool: return int(v.wallet) == 1000 and not v.markets.is_empty() and int(v.market_version(&"qiming_station", &"compute_chip")) == 0, 6000)
	check(snap_ok and v.docked_station == "" and int(v.berth) == -1 and int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1)) > 0, "guest_a: 初始未停靠（泊位 -1），compute_chip v0 有库存")
	var stock_chip0 := int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1))
	var dock_flow: Dictionary = await _fly_and_dock(guest, room, &"qiming_station")
	var dock_receipt: Dictionary = dock_flow.get("receipt", {}) if dock_flow.get("receipt", {}) is Dictionary else {}
	check(bool(dock_flow.get("ok", false)) and bool(dock_receipt.get("ok", false)) and StringName(dock_receipt.get("result", {}).get("station", &"")) == &"qiming_station" and int(dock_receipt.get("result", {}).get("berth", -1)) == 0,
		"guest_a: 正常飞行到站并靠泊成功（输入 %d 条，%.1fs，泊位 #%d）" % [int(dock_flow.get("sent", 0)), float(dock_flow.get("ms", 0)) / 1000.0, int(dock_receipt.get("result", {}).get("berth", -1))])
	var docked_sync := await _wait_guest_cond(guest, func() -> bool: return v.is_docked() and String(v.docked_station) == "qiming_station" and int(v.berth) == 0 and v.ship(guest.own_ship_id()).is_empty(), 4000)
	check(docked_sync and guest.is_docked() and int(guest.berth()) == 0, "guest_a: 快照/场景确认停靠启明站/泊位 #0，本机舰行移除")
	var buy_sub: Dictionary = panel.submit_buy(&"qiming_station", &"compute_chip", 1, -1, {"command_id": "dr-buy-1"})
	var buy_seq := int(buy_sub.get("seq", 0))
	var buy_receipt: Dictionary = await _wait_panel_receipt(panel, buy_seq)
	check(bool(buy_receipt.get("ok", false)) and int(buy_receipt.get("result", {}).get("quantity", 0)) == 1 and int(buy_receipt.get("state", {}).get("version", -1)) == 1, "guest_a: 靠泊后买入 compute_chip 成功（市场版本 v1）")
	var buy_spent := int(buy_receipt.get("result", {}).get("spent", 0))
	var buy_wallet := int(buy_receipt.get("result", {}).get("wallet", -1))
	var stock_chip1 := int(buy_receipt.get("state", {}).get("stock", -1))
	check(buy_spent > 0 and buy_wallet == 1000 - buy_spent and int(buy_receipt.get("result", {}).get("cargo", {}).get("compute_chip", 0)) == 1 and stock_chip1 == stock_chip0 - 1, "guest_a: 钱包 %d、货舱 compute_chip=1、真实库存 %d→%d" % [buy_wallet, stock_chip0, stock_chip1])
	# 同 command_id 换 seq 重放 → duplicate 原回执，不重复扣款/出库/推进版本
	await create_timer(0.2).timeout
	var dup_send: Dictionary = room.submit_command(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, 0, {"command_id": "dr-buy-1"})
	var dup_seq := int(dup_send.get("seq", 0))
	var dup_receipt: Dictionary = await _wait_view_receipt(room, dup_seq)
	check(bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)) and int(dup_receipt.get("duplicate_original_seq", 0)) == buy_seq and int(dup_receipt.get("result", {}).get("spent", -1)) == buy_spent, "guest_a: 同 command_id 重放返回 duplicate 原回执（original_seq=%d，spent=%d）" % [buy_seq, buy_spent])
	await create_timer(0.35).timeout
	check(int(v.wallet) == buy_wallet and int(v.cargo.get("compute_chip", 0)) == 1 and int(v.market_version(&"qiming_station", &"compute_chip")) == 1 and int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1)) == stock_chip1, "guest_a: 幂等重放后钱包/货舱/市场版本/库存不变")
	var summary := {"role": "guest_a", "ok": true, "operator": operator, "buy_seq": buy_seq, "buy_spent": buy_spent,
		"buy_wallet": buy_wallet, "buy_cargo": _clean(buy_receipt.get("result", {}).get("cargo", {})),
		"stock_chip0": stock_chip0, "stock_chip": stock_chip1, "market_version": int(v.market_version(&"qiming_station", &"compute_chip")),
		"dock_ok": bool(dock_flow.get("ok", false)), "dock_berth": int(dock_receipt.get("result", {}).get("berth", -1)),
		"dock_flight_ms": int(dock_flow.get("ms", 0)), "dock_sent": int(dock_flow.get("sent", 0)),
		"dup_ok": bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)),
		"dup_original_seq": int(dup_receipt.get("duplicate_original_seq", 0)),
		"wallet": int(v.wallet), "cargo": _clean(v.cargo), "docked_station": String(v.docked_station), "berth": int(v.berth),
		"local_state_null": RpgSession.state == null, "no_battle_hosts": root.get_node_or_null("RpgBattleHosts") == null,
		"checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	# 等房主 A 存档后离开（服务器停止 → 客户端断开）再退出。
	var gone := await _wait_guest_cond(guest, func() -> bool: return guest.status() != &"connected" and not room.is_client_ready(), 14000)
	check(gone, "guest_a: 房主离开房间后客户端断开")
	guest.leave_to_title()
	for i in 30:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	done("rpg_net_dock_restart_guest_a")

# ---------------------------------------------------------------------------
# HOST B：读档 → 校验恢复的来宾钱包/货舱/泊位/市场版本 → 开房恢复 → 等 guest B

func _run_host_b() -> void:
	var port := int(_env("RPG_DR_PORT", "46810"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var new_token := _env("RPG_DR_TOKEN", _new_token_b())
	var old_token := _env("RPG_DR_OLD_TOKEN", _new_token())
	var save_path := _env("RPG_DR_SAVE", "")
	var exp_wallet := int(_env("RPG_DR_EXPECT_WALLET", "-1"))
	var exp_berth := int(_env("RPG_DR_EXPECT_BERTH", "-1"))
	var exp_buy_seq := int(_env("RPG_DR_EXPECT_BUY_SEQ", "-1"))
	var exp_spent := int(_env("RPG_DR_EXPECT_SPENT", "-1"))
	var exp_stock_chip := int(_env("RPG_DR_EXPECT_STOCK_CHIP", "-1"))
	var exp_stock_cell := int(_env("RPG_DR_EXPECT_STOCK_CELL", "-1"))
	var exp_ver := int(_env("RPG_DR_EXPECT_VER", "-1"))
	var exp_ship_hp := int(_env("RPG_DR_EXPECT_SHIP_HP", "-1"))
	var exp_ship_shield := float(_env("RPG_DR_EXPECT_SHIP_SHIELD", "-1"))
	var exp_ship_ammo0 := int(_env("RPG_DR_EXPECT_SHIP_AMMO0", "-1"))
	var exp_ship_cooling := float(_env("RPG_DR_EXPECT_SHIP_COOLING", "-1"))
	var exp_ship_rotation := float(_env("RPG_DR_EXPECT_SHIP_ROTATION", "-999"))
	var exp_ship_rot_node := float(_env("RPG_DR_EXPECT_SHIP_ROT_NODE", "-999"))
	var exp_ship_overheated := int(_env("RPG_DR_EXPECT_SHIP_OVERHEATED", "-1")) == 1
	var exp_ship_armed := int(_env("RPG_DR_EXPECT_SHIP_ARMED", "-1")) == 1
	var op_name := StringName(operator)
	var bytes := _read_bytes(save_path)
	check(bytes.size() > 0 and not _bytes_contain(bytes, old_token) and not _bytes_contain(bytes, new_token), "host_b: 存档落盘字节不含新旧来宾令牌明文")
	var loaded: Dictionary = RpgSession.continue_saved_game(save_path)
	check(bool(loaded.get("ok", false)), "host_b: 新进程读档进入新的权威世界（当前格式存档）")
	var ground := await _wait_ground()
	check(ground != null, "host_b: 读档后真实重力井/前景宿主/玩家舰就绪")
	if ground == null:
		done("rpg_net_dock_restart_host_b")
		return
	var s: UniverseState = RpgSession.state
	var market: StationMarketState = s.market_for(&"qiming_station")
	check(s != null and s.host_session != null and bool(s.host_session.active), "host_b: 读档带回激活的房主会话快照")
	check(s != null and s.host_session != null and s.host_session.data.port.kind == "session" and s.host_session.data.port.data.has("guest_economy") and s.host_session.data.port.data.has("market_versions"), "host_b: 读档恢复 guest_economy/market_versions 可选端口字段")
	check(market != null and market.stock_of(&"compute_chip") == exp_stock_chip and market.stock_of(&"fusion_cell") == exp_stock_cell, "host_b: 读档恢复真实市场库存（compute_chip=%d，fusion_cell=%d）" % [market.stock_of(&"compute_chip") if market != null else -1, market.stock_of(&"fusion_cell") if market != null else -1])
	var rt: Node = RpgSession.net_runtime_or_null()
	if rt == null:
		rt = RpgSession.net_runtime()
	RpgSession.set_process(false)
	var restored_res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "dock_restart_room",
		"operators": {operator: {"token": new_token, "well": &"qiming_hub"}}})
	check(bool(restored_res.get("ok", false)) and bool(restored_res.get("restored", false)), "host_b: host_net_room 恢复房主会话（restored=true，使用新房间令牌）")
	rt = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host() and rt.bind_address == "127.0.0.1" and not rt.lan_exposed, "host_b: 恢复后房主运行时默认仅绑定回环")
	if rt == null or not rt.is_host():
		done("rpg_net_dock_restart_host_b")
		return
	rt.set_process(false)
	var port_obj: Variant = rt.port_obj
	var session: Variant = rt.session
	check(int(port_obj._operator_wallet(op_name)) == exp_wallet and int(port_obj._operator_cargo_qty(op_name, &"compute_chip")) == 1 and int(port_obj._operator_cargo_cap(op_name)) == 20,
		"host_b: 恢复 guest 钱包 %d/货舱 compute_chip=1/容量 20" % exp_wallet)
	check(StringName(port_obj._operator_docked(op_name)) == &"qiming_station" and int(port_obj._operator_berth(op_name)) == exp_berth, "host_b: 恢复 guest 实际停靠启明站/泊位 #%d" % exp_berth)
	check(int(port_obj._market_version(&"qiming_station", &"compute_chip")) == exp_ver and int(port_obj._market_version(&"qiming_station", &"fusion_cell")) == 0, "host_b: 恢复市场版本 compute_chip v%d/fusion_cell v0" % exp_ver)
	check(not session.is_operator_online(op_name) and StringName(session.operators[op_name].control_mode) == &"docked" and not port_obj._net_ships.has(&"guest_ship"), "host_b: 重启后 guest 初始离线且保持停靠（未重生舰船）")
	var restored_ship: Dictionary = port_obj._ship_record(&"guest_ship")
	var restored_w0: Array = restored_ship.get("weapons", []) if restored_ship.get("weapons", []) is Array else []
	check(not restored_ship.is_empty() and int(restored_ship.get("hp", -1)) == exp_ship_hp and exp_ship_hp < 500 and not bool(restored_ship.get("dead", true)),
		"host_b: 读档恢复泊位受损舰体 HP %d（未回满 500）" % int(restored_ship.get("hp", -1)))
	check(is_equal_approx(float(restored_ship.get("shield", -1.0)), exp_ship_shield) and restored_w0.size() == 4 and int(restored_w0[0].get("ammo", -1)) == exp_ship_ammo0,
		"host_b: 读档恢复泊位舰体盾 %.1f/弹药 %d" % [float(restored_ship.get("shield", -1.0)), int(restored_w0[0].get("ammo", -1)) if restored_w0.size() > 0 else -1])
	check(absf(float(restored_ship.get("cooling_remaining", -1.0)) - exp_ship_cooling) < 0.01 and bool(restored_ship.get("overheated", false)) == exp_ship_overheated and bool(restored_ship.get("weapons_armed", true)) == exp_ship_armed,
		"host_b: 读档恢复泊位舰体散热 %.1f/过热 %s/武器保险 %s" % [float(restored_ship.get("cooling_remaining", -1.0)), str(restored_ship.get("overheated", false)), str(not bool(restored_ship.get("weapons_armed", true)))])
	check(is_equal_approx(float(restored_ship.get("rotation", 0.0)), exp_ship_rotation) and is_equal_approx(float(restored_ship.get("rotation_node", 0.0)), exp_ship_rot_node),
		"host_b: 读档恢复泊位舰体朝向（根 %.2f/船体 %.2f）" % [float(restored_ship.get("rotation", -1.0)), float(restored_ship.get("rotation_node", -1.0))])
	check(session.receipts.has(op_name) and session.receipts[op_name].has(exp_buy_seq) and bool(session.receipts[op_name][exp_buy_seq].ok) and int(session.receipts[op_name][exp_buy_seq].result.get("spent", -1)) == exp_spent, "host_b: 恢复原始买入回执（seq=%d，spent=%d）" % [exp_buy_seq, exp_spent])
	check(session.command_ids.has(op_name) and int(session.command_ids[op_name].get("dr-buy-1", 0)) == exp_buy_seq, "host_b: 恢复 command_id=dr-buy-1 幂等映射")
	print("RPG_DR_HOST_READY ", JSON.stringify({"role": "host_b", "port": port, "operator": operator}))
	var online := await _wait_b(s, rt, session, func() -> bool: return session.is_operator_online(op_name), 14000)
	check(online, "host_b: guest B 新进程经真实 ENet 重连上线")
	check(StringName(port_obj._operator_docked(op_name)) == &"qiming_station" and int(port_obj._operator_berth(op_name)) == exp_berth and StringName(session.operators[op_name].control_mode) == &"docked" and not port_obj._net_ships.has(&"guest_ship"),
		"host_b: 停靠中的 guest B 重连后保持实际泊位且不生成舰船")
	# 等 guest B 幂等重放到达（不推进世界时钟）→ 状态不变（此时 guest B 尚未买入 fusion_cell）
	var dup_seen := await _wait_b(s, rt, session, func() -> bool: return int(session.stats.duplicates) >= 1, 8000)
	check(dup_seen, "host_b: guest B 重放同 command_id 已到达（duplicates=%d）" % int(session.stats.duplicates))
	_pump_host_b(s, rt, session, 4)
	var orig_receipt: Dictionary = session.receipts.get(op_name, {}).get(exp_buy_seq, {})
	check(not orig_receipt.is_empty() and bool(orig_receipt.get("ok", false)) and not bool(orig_receipt.get("duplicate", false)) and int(orig_receipt.get("result", {}).get("spent", -1)) == exp_spent and int(session.command_ids.get(op_name, {}).get("dr-buy-1", 0)) == exp_buy_seq,
		"host_b: 重启后原回执与 command_id 映射保持（seq=%d，spent=%d，重放返回 duplicate 由 guest_b 核对）" % [exp_buy_seq, exp_spent])
	check(int(port_obj._operator_wallet(op_name)) == exp_wallet and int(port_obj._operator_cargo_qty(op_name, &"compute_chip")) == 1 and int(port_obj._operator_cargo_qty(op_name, &"fusion_cell")) == 0 and int(port_obj._market_version(&"qiming_station", &"compute_chip")) == exp_ver and market.stock_of(&"compute_chip") == exp_stock_chip,
		"host_b: 重启后幂等重放不重复扣款/出库/推进市场版本（钱包 %d，compute_chip v%d 库存 %d）" % [exp_wallet, exp_ver, exp_stock_chip])
	# 等 guest B 在停靠状态下买入 fusion_cell 并离泊
	var bought := await _wait_b(s, rt, session, func() -> bool: return int(port_obj._market_version(&"qiming_station", &"fusion_cell")) == 1 and int(port_obj._operator_cargo_qty(op_name, &"fusion_cell")) == 1, 10000)
	check(bought, "host_b: 重启后 guest B 停靠中买入 fusion_cell 成功（市场版本 v1，货舱 fusion_cell=1）")
	var fusion_receipt: Dictionary = {}
	var fusion_seq := 0
	for seq_key in session.receipts.get(op_name, {}):
		var rr2: Dictionary = session.receipts[op_name][seq_key]
		if StringName(rr2.get("kind", &"")) == &"market_trade" and StringName(rr2.get("result", {}).get("commodity", &"")) == &"fusion_cell" and bool(rr2.get("ok", false)) and not bool(rr2.get("duplicate", false)):
			fusion_receipt = rr2
			fusion_seq = int(seq_key)
	var fusion_spent := int(fusion_receipt.get("result", {}).get("spent", 0))
	var wallet_after := int(port_obj._operator_wallet(op_name))
	check(not fusion_receipt.is_empty() and fusion_spent > 0 and wallet_after == exp_wallet - fusion_spent, "host_b: 重启后买入 fusion_cell 花费 %d，钱包 %d→%d" % [fusion_spent, exp_wallet, wallet_after])
	check(market.stock_of(&"fusion_cell") == exp_stock_cell - 1 and int(port_obj._market_version(&"qiming_station", &"compute_chip")) == exp_ver, "host_b: fusion_cell 真实库存 %d→%d，compute_chip 版本/库存不受影响" % [exp_stock_cell, market.stock_of(&"fusion_cell")])
	var undocked := await _wait_b(s, rt, session, func() -> bool: return StringName(port_obj._operator_docked(op_name)) == &"" and int(port_obj._operator_berth(op_name)) == -1 and port_obj._net_ships.has(&"guest_ship"), 8000)
	_pump_host_b(s, rt, session, 2)
	var ship_entry: Dictionary = port_obj._net_ships.get(&"guest_ship", {})
	var ship_entity: Variant = ship_entry.get("ship")
	var station_pos: Vector2 = port_obj._station_position(&"qiming_station")
	var ship_dist := float((ship_entity as Node2D).position.distance_to(station_pos + Vector2(-280.0, -200.0))) if ship_entity != null and is_instance_valid(ship_entity) else -1.0
	check(undocked and ship_dist >= 0.0 and ship_dist < 12.0, "host_b: guest B 离泊后泊位释放并在站外对角锚位 344px 重生舰船（偏差 %.1f px）" % ship_dist)
	var undock_ship_row: Dictionary = _clean(port_obj._ship_record(&"guest_ship"))
	var undock_w0: Array = undock_ship_row.get("weapons", []) if undock_ship_row.get("weapons", []) is Array else []
	check(ship_entity != null and is_instance_valid(ship_entity) and int((ship_entity as Ship).hp) == exp_ship_hp and int((ship_entity as Ship).hp) < (ship_entity as Ship).hp_max,
		"host_b: 重启后离泊重建舰体保留受损 HP %d（未满血 %d）" % [int((ship_entity as Ship).hp) if ship_entity != null and is_instance_valid(ship_entity) else -1, int((ship_entity as Ship).hp_max) if ship_entity != null and is_instance_valid(ship_entity) else -1])
	check(undock_w0.size() == 4 and int(undock_w0[0].get("ammo", -1)) == exp_ship_ammo0 and bool(undock_ship_row.get("weapons_armed", true)) == exp_ship_armed and bool(undock_ship_row.get("overheated", false)) == exp_ship_overheated,
		"host_b: 重启后离泊重建保留弹药 %d/过热/武器保险" % (int(undock_w0[0].get("ammo", -1)) if undock_w0.size() > 0 else -1))
	check(absf(float(undock_ship_row.get("cooling_remaining", -1.0)) - exp_ship_cooling) < 12.0 and is_equal_approx(float(undock_ship_row.get("rotation", 0.0)), exp_ship_rotation) and is_equal_approx(float(undock_ship_row.get("rotation_node", 0.0)), exp_ship_rot_node),
		"host_b: 重启后离泊重建保留散热 %.1f/朝向（根 %.2f/船体 %.2f）" % [float(undock_ship_row.get("cooling_remaining", -1.0)), float(undock_ship_row.get("rotation", -1.0)), float(undock_ship_row.get("rotation_node", -1.0))])
	var summary := {"role": "host_b", "ok": true, "port": port, "operator": operator, "restored": bool(restored_res.get("restored", false)),
		"restored_wallet": exp_wallet, "restored_berth": exp_berth, "restored_docked": "qiming_station",
		"restored_versions": _clean(port_obj.market_versions), "restored_stock_chip": exp_stock_chip, "restored_stock_cell": exp_stock_cell,
		"restored_ship": restored_ship, "undock_ship": undock_ship_row,
		"dup_ok": dup_seen and not orig_receipt.is_empty() and bool(orig_receipt.get("ok", false)) and int(session.command_ids.get(op_name, {}).get("dr-buy-1", 0)) == exp_buy_seq,
		"dup_original_seq": exp_buy_seq, "dup_spent": int(orig_receipt.get("result", {}).get("spent", -1)),
		"wallet_after_dup": exp_wallet, "fusion_seq": fusion_seq, "fusion_spent": fusion_spent,
		"wallet_after": wallet_after, "cargo_after": _clean(port_obj.operator_cargo.get(op_name, {})),
		"market_versions_after": _clean(port_obj.market_versions), "stock_chip_after": market.stock_of(&"compute_chip"),
		"stock_cell_after": market.stock_of(&"fusion_cell"), "undock_ok": undocked, "ship_dist": ship_dist,
		"docked_after": String(port_obj._operator_docked(op_name)), "berth_after": int(port_obj._operator_berth(op_name)),
		"stats": _clean(session.stats), "checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_b_done")
	await create_timer(0.4).timeout
	done("rpg_net_dock_restart_host_b")

# ---------------------------------------------------------------------------
# GUEST B：新进程重连（仍停靠）→ 快照核对 → 重放 duplicate → 停靠中买入 → 离泊

func _run_guest_b() -> void:
	var port := int(_env("RPG_DR_PORT", "46810"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var token := _env("RPG_DR_TOKEN", _new_token_b())
	var op_name := StringName(operator)
	var exp_wallet := int(_env("RPG_DR_EXPECT_WALLET", "-1"))
	var exp_berth := int(_env("RPG_DR_EXPECT_BERTH", "-1"))
	var exp_buy_seq := int(_env("RPG_DR_EXPECT_BUY_SEQ", "-1"))
	var exp_spent := int(_env("RPG_DR_EXPECT_SPENT", "-1"))
	var exp_stock_chip := int(_env("RPG_DR_EXPECT_STOCK_CHIP", "-1"))
	var exp_stock_cell := int(_env("RPG_DR_EXPECT_STOCK_CELL", "-1"))
	var exp_ver := int(_env("RPG_DR_EXPECT_VER", "-1"))
	var exp_ship_hp := int(_env("RPG_DR_EXPECT_SHIP_HP", "-1"))
	var exp_ship_shield := float(_env("RPG_DR_EXPECT_SHIP_SHIELD", "-1"))
	var exp_ship_rot_node := float(_env("RPG_DR_EXPECT_SHIP_ROT_NODE", "-999"))
	var exp_ship_armed := int(_env("RPG_DR_EXPECT_SHIP_ARMED", "-1")) == 1
	var guest: Node = await _join_via_room_page(port, operator, token)
	if guest == null:
		done("rpg_net_dock_restart_guest_b")
		return
	guest.poll_local_input = false
	guest.set_auto_reconnect(false)
	check(RpgSession.state == null and RpgSession.net_client_active and root.get_node_or_null("RpgBattleHosts") == null, "guest_b: 不持有本地 UniverseState / 无本地战斗宿主")
	var room: Node = guest.room()
	check(room != null and room.is_client() and Gateway.is_networked(), "guest_b: 客户端运行时与网关房间模式就绪")
	var panel: Variant = guest.trade_policy_panel()
	var ready_ok := await _wait_guest_cond(guest, func() -> bool: return guest.status() == &"connected" and guest.own_ship_id() == &"guest_ship", 12000)
	check(ready_ok, "guest_b: 连接就绪并识别本机舰 guest_ship")
	var v: Variant = room.view
	check(bool(v.welcome.get("resume", false)) and StringName(v.welcome.get("operator", &"")) == op_name, "guest_b: 新进程重连为恢复会话（welcome resume=true）")
	var snap_ok := await _wait_guest_cond(guest, func() -> bool: return int(v.wallet) == exp_wallet and not v.markets.is_empty() and v.is_docked(), 6000)
	var restored_wallet := int(v.wallet)
	var restored_cargo: Dictionary = _clean(v.cargo)
	var restored_ver_compute := int(v.market_version(&"qiming_station", &"compute_chip"))
	var restored_ver_cell := int(v.market_version(&"qiming_station", &"fusion_cell"))
	var restored_stock_chip := int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1))
	var restored_stock_cell := int(v.market_row(&"qiming_station", &"fusion_cell").get("stock", -1))
	check(snap_ok and String(v.docked_station) == "qiming_station" and int(v.berth) == exp_berth and int(v.cargo.get("compute_chip", 0)) == 1 and int(v.cargo_capacity) == 20,
		"guest_b: 重启后快照恢复钱包 %d/货舱 compute_chip=1/容量 20/停靠启明站/泊位 #%d" % [exp_wallet, exp_berth])
	check(restored_ver_compute == exp_ver and restored_stock_chip == exp_stock_chip and restored_stock_cell == exp_stock_cell and restored_ver_cell == 0,
		"guest_b: 重启后快照恢复市场版本 compute_chip v%d/fusion_cell v0 与真实库存 compute_chip=%d/fusion_cell=%d" % [exp_ver, exp_stock_chip, exp_stock_cell])
	check(v.ship(guest.own_ship_id()).is_empty() and guest.is_docked() and String(guest.docked_station()) == "qiming_station" and int(guest.berth()) == exp_berth,
		"guest_b: 重连后仍保持停靠（无本机舰行、场景 docked/泊位一致）")
	# 1) 重放重启前的原 command_id（新 seq）→ duplicate 原回执；状态不重复变化
	var dup_send: Dictionary = room.submit_command(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, 0, {"command_id": "dr-buy-1"})
	var dup_seq := int(dup_send.get("seq", 0))
	var dup_receipt: Dictionary = await _wait_view_receipt(room, dup_seq)
	check(bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)) and int(dup_receipt.get("duplicate_original_seq", 0)) == exp_buy_seq and int(dup_receipt.get("result", {}).get("spent", -1)) == exp_spent,
		"guest_b: 重启后重放原 command_id 取回 duplicate 原回执（original_seq=%d，spent=%d）" % [exp_buy_seq, exp_spent])
	await create_timer(0.5).timeout
	check(int(v.wallet) == exp_wallet and int(v.cargo.get("compute_chip", 0)) == 1 and int(v.cargo.get("fusion_cell", 0)) == 0 and int(v.market_version(&"qiming_station", &"compute_chip")) == exp_ver and int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1)) == exp_stock_chip,
		"guest_b: 重启后幂等重放不重复扣款/出库/推进版本（钱包 %d，compute_chip v%d 库存 %d）" % [exp_wallet, exp_ver, exp_stock_chip])
	# 2) 停靠状态持久化后无需重新靠泊即可继续交易：买入 fusion_cell
	var buy2_sub: Dictionary = panel.submit_buy(&"qiming_station", &"fusion_cell", 1, -1, {"command_id": "dr-buy-2"})
	var buy2_seq := int(buy2_sub.get("seq", 0))
	var buy2_receipt: Dictionary = await _wait_panel_receipt(panel, buy2_seq)
	check(bool(buy2_receipt.get("ok", false)) and int(buy2_receipt.get("result", {}).get("quantity", 0)) == 1 and int(buy2_receipt.get("state", {}).get("version", -1)) == 1, "guest_b: 重启后停靠中买入 fusion_cell 成功（市场版本 v1）")
	var buy2_spent := int(buy2_receipt.get("result", {}).get("spent", 0))
	var buy2_wallet := int(buy2_receipt.get("result", {}).get("wallet", -1))
	check(buy2_spent > 0 and buy2_wallet == exp_wallet - buy2_spent and int(buy2_receipt.get("result", {}).get("cargo", {}).get("fusion_cell", 0)) == 1 and int(buy2_receipt.get("state", {}).get("stock", -1)) == exp_stock_cell - 1, "guest_b: 买入 fusion_cell 花费 %d，钱包 %d→%d，库存 %d→%d" % [buy2_spent, exp_wallet, buy2_wallet, exp_stock_cell, exp_stock_cell - 1])
	await create_timer(0.3).timeout
	check(int(v.wallet) == buy2_wallet and int(v.cargo.get("compute_chip", 0)) == 1 and int(v.cargo.get("fusion_cell", 0)) == 1 and int(v.market_version(&"qiming_station", &"compute_chip")) == exp_ver, "guest_b: 快照同步最新钱包/货舱（compute_chip=1,fusion_cell=1）且 compute_chip 版本不变 v%d" % exp_ver)
	# 3) 重启后离泊：释放持久化泊位，站外重新生成本机舰节点
	var undock_req: Dictionary = guest.request_undock()
	var undock_seq := int(undock_req.get("seq", 0))
	var undock_receipt: Dictionary = await _wait_view_receipt(room, undock_seq)
	check(bool(undock_receipt.get("ok", false)) and StringName(undock_receipt.get("kind", &"")) == &"undock" and int(undock_receipt.get("result", {}).get("previous_berth", -1)) == exp_berth and int(undock_receipt.get("result", {}).get("berth", 0)) == -1,
		"guest_b: 重启后离泊成功（释放泊位 #%d，当前泊位 -1）" % exp_berth)
	var undocked_sync := await _wait_guest_cond(guest, func() -> bool: return not v.is_docked() and int(v.berth) == -1 and not v.ship(guest.own_ship_id()).is_empty() and not guest.is_docked(), 5000)
	var undock_row := _own_row(v, guest)
	var undock_st := _station_row(v, &"qiming_station")
	var undock_pos := Vector2(float(undock_row.get("x", 0.0)), float(undock_row.get("y", 0.0)))
	var undock_st_pos := Vector2(float(undock_st.get("x", 0.0)), float(undock_st.get("y", 0.0)))
	check(undocked_sync and undock_row.has("x") and undock_pos.distance_to(undock_st_pos + Vector2(-280.0, -200.0)) < 12.0, "guest_b: 离泊快照未停靠/泊位 -1，本机舰在站外对角锚位 344px 重生（偏差 %.0f px）" % undock_pos.distance_to(undock_st_pos + Vector2(-280.0, -200.0)))
	var own_attached := await _wait_guest_cond(guest, func() -> bool: return guest.own_node() != null and is_instance_valid(guest.own_node()) and guest.own_node().visible, 4000)
	check(own_attached and guest.ship_node(guest.own_ship_id()) == guest.own_node(), "guest_b: 离泊后场景接回本机舰呈现节点（docked 重连后首次出现行）")
	var undock_hp := int(undock_row.get("hp", -1))
	var undock_shield := float(undock_row.get("shield", -1.0))
	var undock_rot := float(undock_row.get("rotation", -999.0))
	check(undock_hp == exp_ship_hp and exp_ship_hp < 500 and absf(undock_shield - exp_ship_shield) < 2.0,
		"guest_b: 重启离泊后本机舰快照保留受损 HP %d/盾 %.1f（未回满）" % [undock_hp, undock_shield])
	check(absf(undock_rot - exp_ship_rot_node) < 0.08 and bool(undock_row.get("weapons_armed", true)) == exp_ship_armed and bool(undock_row.get("alive", false)),
		"guest_b: 重启离泊后本机舰快照保留朝向 %.2f/武器保险 %s/存活" % [undock_rot, str(not bool(undock_row.get("weapons_armed", true)))])
	var summary := {"role": "guest_b", "ok": true, "operator": operator,
		"resume": bool(v.welcome.get("resume", false)), "wallet_restored": restored_wallet, "berth_restored": exp_berth,
		"restored_cargo": restored_cargo, "restored_stock_chip": restored_stock_chip, "restored_stock_cell": restored_stock_cell,
		"restored_ver_compute": restored_ver_compute, "restored_ver_cell": restored_ver_cell,
		"undock_hp": undock_hp, "undock_shield": undock_shield, "undock_rot": undock_rot,
		"undock_weapons_armed": bool(undock_row.get("weapons_armed", true)), "undock_row": _clean(undock_row),
		"dup_ok": bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)),
		"dup_original_seq": int(dup_receipt.get("duplicate_original_seq", 0)), "dup_spent": int(dup_receipt.get("result", {}).get("spent", -1)),
		"buy2_ok": bool(buy2_receipt.get("ok", false)), "buy2_spent": buy2_spent, "buy2_wallet": buy2_wallet,
		"wallet": int(v.wallet), "cargo": _clean(v.cargo), "market_version_compute": int(v.market_version(&"qiming_station", &"compute_chip")),
		"market_version_cell": int(v.market_version(&"qiming_station", &"fusion_cell")),
		"stock_chip": int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1)),
		"stock_cell": int(v.market_row(&"qiming_station", &"fusion_cell").get("stock", -1)),
		"undock_ok": bool(undock_receipt.get("ok", false)), "own_attached": own_attached,
		"local_state_null": RpgSession.state == null, "no_battle_hosts": root.get_node_or_null("RpgBattleHosts") == null,
		"checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	guest.leave_to_title()
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	check(current_scene != null and current_scene.name == "StartPage" and RpgSession.net_mode() == &"off" and RpgSession.state == null, "guest_b: 离开房间返回标题页并清理客户端运行时")
	done("rpg_net_dock_restart_guest_b")

# ---------------------------------------------------------------------------
# HOST C：读“太空受损保存” → 校验恢复的舰体姿态/HP/盾/弹药/冷却/热量 → 开房恢复 → 等 guest C 重连

func _run_host_c() -> void:
	var port := int(_env("RPG_DR_PORT", "46820"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var new_token := _env("RPG_DR_TOKEN", _new_token_c())
	var old_token := _env("RPG_DR_OLD_TOKEN", _new_token())
	var save_space := _env("RPG_DR_SAVE_SPACE", "")
	var exp_hp := int(_env("RPG_DR_EXPECT_SHIP_HP", "-1"))
	var exp_shield := float(_env("RPG_DR_EXPECT_SHIP_SHIELD", "-1"))
	var exp_ammo0 := int(_env("RPG_DR_EXPECT_SHIP_AMMO0", "-1"))
	var exp_cooling := float(_env("RPG_DR_EXPECT_SHIP_COOLING", "-1"))
	var exp_rot := float(_env("RPG_DR_EXPECT_SHIP_ROTATION", "-999"))
	var exp_rot_node := float(_env("RPG_DR_EXPECT_SHIP_ROT_NODE", "-999"))
	var exp_px := float(_env("RPG_DR_EXPECT_SHIP_PX", "-99999"))
	var exp_py := float(_env("RPG_DR_EXPECT_SHIP_PY", "-99999"))
	var exp_vx := float(_env("RPG_DR_EXPECT_SHIP_VX", "-99999"))
	var exp_vy := float(_env("RPG_DR_EXPECT_SHIP_VY", "-99999"))
	var exp_overheated := int(_env("RPG_DR_EXPECT_SHIP_OVERHEATED", "-1")) == 1
	var exp_armed := int(_env("RPG_DR_EXPECT_SHIP_ARMED", "-1")) == 1
	var op_name := StringName(operator)
	var bytes := _read_bytes(save_space)
	check(bytes.size() > 0 and not _bytes_contain(bytes, new_token) and (old_token.is_empty() or not _bytes_contain(bytes, old_token)), "host_c: 太空存档落盘字节不含来宾令牌明文")
	var loaded: Dictionary = RpgSession.continue_saved_game(save_space)
	check(bool(loaded.get("ok", false)), "host_c: 新进程读档进入新的权威世界（太空保存）")
	var ground := await _wait_ground()
	check(ground != null, "host_c: 读档后真实重力井/前景宿主/玩家舰就绪")
	if ground == null:
		done("rpg_net_dock_restart_host_c")
		return
	var s: UniverseState = RpgSession.state
	check(s != null and s.host_session != null and bool(s.host_session.active), "host_c: 读档带回激活的房主会话快照")
	var saved_row: Dictionary = {}
	var ships_blob: Variant = (s.host_session.data.port.data as Dictionary).get("guest_ships", null)
	if ships_blob is Dictionary:
		var raw: Variant = (ships_blob as Dictionary).get(&"guest_ship", (ships_blob as Dictionary).get("guest_ship", null))
		if raw is Dictionary:
			saved_row = raw
	check(not saved_row.is_empty() and int(saved_row.get("hp", -1)) == exp_hp and exp_hp < 500 and not bool(saved_row.get("dead", true)), "host_c: 太空存档恢复受损舰体 HP %d（未回满 500）" % int(saved_row.get("hp", -1)))
	var sw: Array = saved_row.get("weapons", []) if saved_row.get("weapons", []) is Array else []
	check(is_equal_approx(float(saved_row.get("shield", -1.0)), exp_shield) and sw.size() == 4 and int(sw[0].get("ammo", -1)) == exp_ammo0 and absf(float(saved_row.get("cooling_remaining", -1.0)) - exp_cooling) < 0.01,
		"host_c: 太空存档恢复盾 %.1f/弹药 %d/散热 %.1f" % [float(saved_row.get("shield", -1.0)), int(sw[0].get("ammo", -1)) if sw.size() > 0 else -1, float(saved_row.get("cooling_remaining", -1.0))])
	check((saved_row.get("position", Vector2.ZERO) as Vector2).distance_to(Vector2(exp_px, exp_py)) < 1.0 and (saved_row.get("velocity", Vector2.ZERO) as Vector2).distance_to(Vector2(exp_vx, exp_vy)) < 1.0 and is_equal_approx(float(saved_row.get("rotation", 0.0)), exp_rot) and is_equal_approx(float(saved_row.get("rotation_node", 0.0)), exp_rot_node),
		"host_c: 太空存档恢复姿态（位置/速度/根朝向/船体朝向）")
	check(bool(saved_row.get("overheated", false)) == exp_overheated and bool(saved_row.get("weapons_armed", true)) == exp_armed, "host_c: 太空存档恢复过热/武器保险")
	var econ_blob: Variant = (s.host_session.data.port.data as Dictionary).get("guest_economy", null)
	var econ_row: Dictionary = {}
	if econ_blob is Dictionary:
		econ_row = (econ_blob as Dictionary).get(&"guest", (econ_blob as Dictionary).get("guest", {}))
	check(String(econ_row.get("docked_station", "")) == "" and int(econ_row.get("berth", 0)) == -1, "host_c: 太空存档为未停靠/泊位 -1")
	var rt: Node = RpgSession.net_runtime_or_null()
	if rt == null:
		rt = RpgSession.net_runtime()
	RpgSession.set_process(false)
	var restored_res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "dock_restart_room",
		"operators": {operator: {"token": new_token, "well": &"qiming_hub"}}})
	check(bool(restored_res.get("ok", false)) and bool(restored_res.get("restored", false)), "host_c: host_net_room 恢复太空存档房主会话（restored=true，使用新房间令牌）")
	rt = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host() and rt.bind_address == "127.0.0.1" and not rt.lan_exposed, "host_c: 恢复后房主运行时默认仅绑定回环")
	if rt == null or not rt.is_host():
		done("rpg_net_dock_restart_host_c")
		return
	rt.set_process(false)
	var port_obj: Variant = rt.port_obj
	var session: Variant = rt.session
	check(port_obj._ship_records.has(&"guest_ship") and int(port_obj._ship_record(&"guest_ship").get("hp", -1)) == exp_hp and not port_obj._ship_record_dead(&"guest_ship"), "host_c: 端口恢复太空受损舰体记录（HP %d）" % exp_hp)
	check(port_obj._net_ships.is_empty() and not session.is_operator_online(op_name), "host_c: 重启后 guest 初始离线未提前生成舰船")
	print("RPG_DR_HOST_READY ", JSON.stringify({"role": "host_c", "port": port, "operator": operator}))
	var online := await _wait_b(s, rt, session, func() -> bool: return session.is_operator_online(op_name), 14000)
	check(online, "host_c: guest C 新进程经真实 ENet 重连上线")
	var spawned := await _wait_b(s, rt, session, func() -> bool: return port_obj._net_ships.has(&"guest_ship") and port_obj._ship_alive((port_obj._net_ships[&"guest_ship"] as Dictionary).get("ship")), 6000)
	check(spawned, "host_c: 重连后在记录姿态生成真实 guest_ship 实体")
	var ent: Variant = (port_obj._net_ships.get(&"guest_ship", {}) as Dictionary).get("ship") if spawned else null
	check(ent != null and is_instance_valid(ent), "host_c: 恢复的 guest_ship 实体有效")
	if ent != null and is_instance_valid(ent):
		var sh: Ship = ent as Ship
		var w0: Variant = sh.weapon_slots[0].weapon if sh.weapon_slots.size() > 0 else null
		var saved_w0: Dictionary = (sw[0] as Dictionary) if sw.size() > 0 and sw[0] is Dictionary else {}
		check(int(sh.hp) == exp_hp and int(sh.hp) < sh.hp_max and is_equal_approx(sh.shield, exp_shield), "host_c: 恢复真实舰体 HP %d/盾 %.1f（未满血 %d）" % [int(sh.hp), sh.shield, sh.hp_max])
		check(sh.position.distance_to(Vector2(exp_px, exp_py)) < 1.0 and sh.velocity.distance_to(Vector2(exp_vx, exp_vy)) < 1.0, "host_c: 恢复太空姿态位置/速度与保存一致")
		check(is_equal_approx(sh.rotation, exp_rot) and sh.rotation_node != null and is_equal_approx(sh.rotation_node.rotation, exp_rot_node), "host_c: 恢复朝向（根 %.2f/船体 %.2f）" % [sh.rotation, sh.rotation_node.rotation if sh.rotation_node != null else -1.0])
		check(w0 != null and int(w0.ammo) == exp_ammo0 and absf(float(w0.cooldown_left) - float(saved_w0.get("cooldown_left", 0.0))) < 0.05 and absf(float(sh.cooling_remaining) - exp_cooling) < 0.5,
			"host_c: 恢复弹药 %d/冷却 %.2f/散热 %.1f" % [int(w0.ammo) if w0 != null else -1, float(w0.cooldown_left) if w0 != null else -1.0, float(sh.cooling_remaining)])
		check(sh.overheated == exp_overheated and sh.weapons_armed == exp_armed and not sh.is_dead, "host_c: 恢复过热/武器保险/存活")
	await create_timer(0.4).timeout
	var summary := {"role": "host_c", "ok": true, "port": port, "operator": operator, "restored": bool(restored_res.get("restored", false)),
		"restored_hp": exp_hp, "restored_shield": exp_shield, "restored_ammo0": exp_ammo0,
		"restored_ship": _clean(port_obj._ship_record(&"guest_ship")),
		"stats": _clean(session.stats), "checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_c_done")
	await create_timer(0.4).timeout
	done("rpg_net_dock_restart_host_c")

# ---------------------------------------------------------------------------
# GUEST C：新进程重连太空保存 → 快照/本机舰呈现恢复姿态与受损 HP

func _run_guest_c() -> void:
	var port := int(_env("RPG_DR_PORT", "46820"))
	var operator := _env("RPG_DR_OPERATOR", "guest")
	var token := _env("RPG_DR_TOKEN", _new_token_c())
	var exp_hp := int(_env("RPG_DR_EXPECT_SHIP_HP", "-1"))
	var exp_shield := float(_env("RPG_DR_EXPECT_SHIP_SHIELD", "-1"))
	var exp_px := float(_env("RPG_DR_EXPECT_SHIP_PX", "-99999"))
	var exp_py := float(_env("RPG_DR_EXPECT_SHIP_PY", "-99999"))
	var exp_vx := float(_env("RPG_DR_EXPECT_SHIP_VX", "-99999"))
	var exp_vy := float(_env("RPG_DR_EXPECT_SHIP_VY", "-99999"))
	var exp_rot_node := float(_env("RPG_DR_EXPECT_SHIP_ROT_NODE", "-999"))
	var guest: Node = await _join_via_room_page(port, operator, token)
	if guest == null:
		done("rpg_net_dock_restart_guest_c")
		return
	guest.poll_local_input = false
	guest.set_auto_reconnect(false)
	check(RpgSession.state == null and RpgSession.net_client_active and root.get_node_or_null("RpgBattleHosts") == null, "guest_c: 不持有本地 UniverseState / 无本地战斗宿主")
	var room: Node = guest.room()
	check(room != null and room.is_client() and Gateway.is_networked(), "guest_c: 客户端运行时与网关房间模式就绪")
	var ready_ok := await _wait_guest_cond(guest, func() -> bool: return guest.status() == &"connected" and guest.own_ship_id() == &"guest_ship", 12000)
	check(ready_ok, "guest_c: 连接就绪并识别本机舰 guest_ship")
	var v: Variant = room.view
	check(bool(v.welcome.get("resume", false)) and StringName(v.welcome.get("operator", &"")) == StringName(operator), "guest_c: 新进程重连为恢复会话（welcome resume=true）")
	var snap_ok := await _wait_guest_cond(guest, func() -> bool: return not v.ship(guest.own_ship_id()).is_empty(), 6000)
	var row: Dictionary = _own_row(v, guest)
	var pos := Vector2(float(row.get("x", 0.0)), float(row.get("y", 0.0)))
	var vel := Vector2(float(row.get("vx", 0.0)), float(row.get("vy", 0.0)))
	check(snap_ok and row.has("x") and int(row.get("hp", -1)) == exp_hp and exp_hp < 500 and absf(float(row.get("shield", -1.0)) - exp_shield) < 1.0,
		"guest_c: 重启重连快照恢复太空受损 HP %d/盾 %.1f（未回满 500）" % [int(row.get("hp", -1)), float(row.get("shield", -1.0))])
	check(pos.distance_to(Vector2(exp_px, exp_py)) < 6.0 and vel.distance_to(Vector2(exp_vx, exp_vy)) < 4.0, "guest_c: 重启重连快照恢复太空姿态位置/速度（位置偏差 %.1f px）" % pos.distance_to(Vector2(exp_px, exp_py)))
	check(absf(float(row.get("rotation", -999.0)) - exp_rot_node) < 0.1 and bool(row.get("alive", false)) and bool(row.get("viewer_controls", false)) and String(v.docked_station) == "" and int(v.berth) == -1,
		"guest_c: 重启重连快照恢复朝向 %.2f/存活/可操作且未停靠" % float(row.get("rotation", -999.0)))
	var node_ok := await _wait_guest_cond(guest, func() -> bool: return guest.own_node() != null and is_instance_valid(guest.own_node()) and guest.own_node().visible and not guest.own_node().is_dead, 4000)
	check(node_ok and int(guest.own_node().hp) == exp_hp, "guest_c: 重启重连后本机舰呈现节点有效且 HP 保持 %d" % int(guest.own_node().hp))
	var summary := {"role": "guest_c", "ok": true, "operator": operator, "resume": bool(v.welcome.get("resume", false)),
		"row": _clean(row), "own_hp": int(guest.own_node().hp) if guest.own_node() != null else -1,
		"local_state_null": RpgSession.state == null, "no_battle_hosts": root.get_node_or_null("RpgBattleHosts") == null,
		"checks": checks, "failures": failures}
	print("RPG_DR_RESULT ", JSON.stringify(summary))
	var gone := await _wait_guest_cond(guest, func() -> bool: return guest.status() != &"connected" and not room.is_client_ready(), 14000)
	check(gone, "guest_c: 房主离开房间后客户端断开")
	guest.leave_to_title()
	for i in 30:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	done("rpg_net_dock_restart_guest_c")
