extends "res://scripts/test/counted_check_tree.gd"

## 真实双进程（房主 + 来宾）市场交易与保护贸易政策验收端点（由 tools/testing/rpg_net/run_trade_policy.py 启动）：
##   RPG_TP_ROLE=host|guest、RPG_TP_PORT、RPG_TP_OPERATOR、RPG_TP_TOKEN、RPG_TP_HOST_MS、RPG_TP_WATCHDOG_MS。
## 房主：真实新游戏进井 + host_net_room（默认回环）；真实 UniverseState 停靠启明站；guest 初始为 qiming_hub 政府首脑；
##   经房主网关（本地对等端）参与抢最后一件货；非首脑发布政策被拒；待 guest 提交后推进星历周期结算；撤销 guest 首脑权限；
##   新首脑 player 经网关提交并撤回政策批次；等待 guest 断线重连与幂等重放；输出真实市场/政策/钱包/统计/性能。
## 来宾：从房间页「加入房间」进入 RpgGuestWell 只读呈现；使用 GuestTradePolicyPanel（同一 RpgNetGateway）抢最后一件货、
##   正常买卖、旧版本/他井校验、硬断线自动重连后幂等重放原 command_id 取回 duplicate 原回执、政策原子批次提交/非法整批拒绝/
##   周期结算后快照与事件、撤回批次、失效权限 forbidden；全程不建本地 UniverseState。
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

func _run() -> void:
	var watchdog_ms := int(_env("RPG_TP_WATCHDOG_MS", "36000"))
	create_timer(float(watchdog_ms) / 1000.0).timeout.connect(func() -> void:
		print("RPG_TP_TIMEOUT ", _env("RPG_TP_ROLE", ""))
		quit(3))
	var role := _env("RPG_TP_ROLE", "")
	if role == "host":
		await _run_host()
	elif role == "guest":
		await _run_guest()
	else:
		print("RPG_TP_ERROR unknown role ", role)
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

func _gov_of_hub(s: UniverseState) -> StringName:
	var region: RegionalState = s.governance.region(&"qiming_hub") as RegionalState
	return StringName(region.holder) if region != null else &"qiming_civil"

# ---------------------------------------------------------------------------
# HOST

func _run_host() -> void:
	var run_start := Time.get_ticks_msec()
	var port := int(_env("RPG_TP_PORT", "46700"))
	var operator := _env("RPG_TP_OPERATOR", "guest")
	var token := _env("RPG_TP_TOKEN", "tok_guest")
	var op_name := StringName(operator)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 90:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null, "host: 正常新游戏入口进井就绪")
	if ground == null:
		done("rpg_net_trade_policy_host")
		return
	var s: UniverseState = RpgSession.state
	var d: RpgDefense = s.defense
	var gov := _gov_of_hub(s)
	s.current_well_id = &"qiming_hub"
	s.docked_station_id = &"qiming_station"
	s.governance.governments[gov].leader = op_name
	var market: StationMarketState = s.market_for(&"qiming_station")
	check(market != null and market.has_commodity(&"red_iron_ore") and market.has_commodity(&"compute_chip") and market.has_commodity(&"fusion_cell"), "host: 启明站真实市场挂牌所需商品")
	market.entries[&"red_iron_ore"].stock = 1
	var stock_chip0 := market.stock_of(&"compute_chip")
	var region0: RegionalState = s.governance.region(&"qiming_hub") as RegionalState
	var ver0 := int(region0.version)
	var tax0 := int(region0.tax_bps)
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "dual_trade_policy",
		"operators": {operator: {"token": token, "well": &"qiming_hub", "docked_station": &"qiming_station",
			"credits": 1000, "cargo": {}, "cargo_capacity": 20}}})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "host: RpgSession.host_net_room 开房成功（默认回环）")
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host() and rt.bind_address == "127.0.0.1" and not rt.lan_exposed, "host: 默认仅绑定回环 127.0.0.1")
	if rt == null or not rt.is_host():
		done("rpg_net_trade_policy_host")
		return
	var session: Variant = rt.session
	print("RPG_TP_HOST_READY ", JSON.stringify({"port": port, "operator": operator, "gov": String(gov)}))
	# 1) 等 guest 上线：房间配置里的 docked_station 不伪造靠泊（初始未停靠/泊位 -1），等 guest 正常飞行到站并靠泊后再抢购。
	var online := await _wait(func() -> bool: return session.is_operator_online(op_name), 12000)
	check(online, "host: guest 经真实 ENet 上线")
	check(StringName(rt.port_obj._operator_docked(op_name)) == &"" and int(rt.port_obj._operator_berth(op_name)) == -1,
		"host: 房间配置 docked_station 不伪造靠泊（guest 初始未停靠/泊位 -1）")
	var docked_ok := await _wait(func() -> bool: return StringName(rt.port_obj._operator_docked(op_name)) == &"qiming_station" and int(rt.port_obj._operator_berth(op_name)) >= 0, 18000)
	check(docked_ok and int(rt.port_obj._operator_berth(op_name)) == 0 and not rt.port_obj._net_ships.has(&"guest_ship"),
		"host: guest 正常飞行到站并靠泊启明站（权威泊位 #%d，来宾舰已入泊移出太空）" % int(rt.port_obj._operator_berth(op_name)))
	await create_timer(0.35).timeout
	var host_buy: Dictionary = Gateway.market_buy(s, d, &"player", &"qiming_station", &"red_iron_ore", 1)
	var host_seq := int(host_buy.get("seq", 0))
	var host_race_ok := await _wait(func() -> bool: return rt.local_receipts.has(host_seq), 5000)
	var host_race: Dictionary = rt.local_receipts.get(host_seq, {})
	check(host_race_ok and not host_race.is_empty() and StringName(host_race.get("kind", &"")) == &"market_trade", "host: 房主经网关提交抢购 red_iron_ore 并收到权威回执")
	# 2) 非首脑（player）发布保护贸易 → forbidden
	var forbid_try: Dictionary = Gateway.policy_batch_submit(s, d, &"player", gov, [{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true}])
	var forbid_seq := int(forbid_try.get("seq", 0))
	await _wait(func() -> bool: return rt.local_receipts.has(forbid_seq), 5000)
	var host_forbid: Dictionary = rt.local_receipts.get(forbid_seq, {})
	check(not bool(host_forbid.get("ok", true)) and StringName(host_forbid.get("code", &"")) == &"forbidden", "host: 非首脑 player 发布保护贸易被拒 forbidden")
	# 3) 等 guest 原子提交保护贸易批次（pending）→ 推进两个 6 秒段完成星历周期结算
	var got_pending := await _wait(func() -> bool: return _pending_count(region0) >= 2 and not bool(region0.protect_trade), 12000)
	check(got_pending, "host: guest 原子批次进入待生效（pending=2，保护贸易仍关闭）")
	check(int(region0.tax_bps) == tax0 and int(region0.version) == ver0, "host: 待生效阶段税率/政策版本不变（v%d）" % ver0)
	s.advance_time(6.0)
	await process_frame
	await process_frame
	s.advance_time(6.0)
	await process_frame
	await process_frame
	var settled := await _wait(func() -> bool: return bool(region0.protect_trade) and int(region0.version) == ver0 + 1, 6000)
	check(settled and int(region0.tax_bps) == 200 and _pending_count(region0) == 0, "host: 星历周期结算后保护贸易生效、税率 200、政策版本 v%d" % (ver0 + 1))
	# 4) 等 guest 提交并撤回第二批（protect_trade=false 被撤回，不生效）
	var got_withdraw := await _wait(func() -> bool: return s.governance.policy_batches(s, gov, "withdrawn").size() >= 1, 12000)
	check(got_withdraw and bool(region0.protect_trade) and _pending_count(region0) == 0, "host: guest 提交并撤回第二批后保护贸易保持开启、无待生效")
	# 5) 撤销 guest 政府首脑 → guest 后续发布被拒 forbidden；新首脑 player 经网关提交并撤回 service_level 批次
	s.governance.governments[gov].leader = &"player"
	var guest_forbid := await _wait(func() -> bool: return int(session.stats.forbidden) >= 2, 9000)
	check(guest_forbid and bool(region0.protect_trade), "host: 撤销 guest 首脑后其政策提交被拒 forbidden（累计 forbidden=%d），保护贸易不变" % int(session.stats.forbidden))
	# 清理权限切换瞬间可能残留的待生效批次（新首脑 player 权限撤回）
	for b in s.governance.policy_batches(s, gov, "pending"):
		var lb := int((b as Dictionary).get("id", 0))
		if lb > 0:
			var lw: Dictionary = Gateway.policy_batch_withdraw(s, d, &"player", gov, lb)
			var lws := int(lw.get("seq", 0))
			await _wait(func() -> bool: return rt.local_receipts.has(lws), 5000)
	var h_sub: Dictionary = Gateway.policy_batch_submit(s, d, &"player", gov, [{"well": &"qiming_hub", "policy_id": &"service_level", "value": 2}])
	var h_sub_seq := int(h_sub.get("seq", 0))
	await _wait(func() -> bool: return rt.local_receipts.has(h_sub_seq), 5000)
	var h_sub_receipt: Dictionary = rt.local_receipts.get(h_sub_seq, {})
	var h_batch := int(h_sub_receipt.get("result", {}).get("batch_id", 0))
	check(bool(h_sub_receipt.get("ok", false)) and h_batch > 0 and StringName(h_sub_receipt.get("operator", &"")) == &"player", "host: 新首脑 player 经房主网关提交政策批次 #%d 成功" % h_batch)
	var h_wd: Dictionary = Gateway.policy_batch_withdraw(s, d, &"player", gov, h_batch)
	var h_wd_seq := int(h_wd.get("seq", 0))
	await _wait(func() -> bool: return rt.local_receipts.has(h_wd_seq), 5000)
	var h_wd_receipt: Dictionary = rt.local_receipts.get(h_wd_seq, {})
	check(bool(h_wd_receipt.get("ok", false)) and String(h_wd_receipt.get("result", {}).get("status", "")) == "withdrawn" and _pending_count(region0) == 0, "host: 新首脑 player 经房主网关撤回批次 #%d 成功" % h_batch)
	# 6) 等 guest 断线重连与幂等重放（duplicates 计数增加）
	var reconnected := await _wait(func() -> bool: return int(session.stats.disconnects) >= 1 and int(session.stats.reconnects) >= 1 and int(session.stats.duplicates) >= 1, 16000)
	check(reconnected, "host: 记录 guest 断线/重连与重复提交幂等（disconnects=%d, reconnects=%d, duplicates=%d）" % [int(session.stats.disconnects), int(session.stats.reconnects), int(session.stats.duplicates)])
	# 7) 保持房间到 host_ms，汇总真实状态
	var host_ms := int(_env("RPG_TP_HOST_MS", "22000"))
	var remaining := host_ms - (Time.get_ticks_msec() - run_start)
	if remaining > 0:
		await create_timer(float(remaining) / 1000.0).timeout
	var perf: Dictionary = rt.perf_summary()
	check(int(perf.ticks) > 120 and float(perf.step_avg_ms) < 8.0, "host: 服务端步耗时正常（ticks=%d, step_avg=%.3fms）" % [int(perf.ticks), float(perf.step_avg_ms)])
	var summary := {"role": "host", "ok": true, "port": port, "operator": operator, "gov": String(gov),
		"race_ok": bool(host_race.get("ok", false)), "race_code": String(host_race.get("code", "")),
		"race_state": _clean(host_race.get("state", {})), "race_result": _clean(host_race.get("result", {})),
		"host_forbid_code": String(host_forbid.get("code", "")),
		"market_stock": {"red_iron_ore": market.stock_of(&"red_iron_ore"), "compute_chip": market.stock_of(&"compute_chip"), "fusion_cell": market.stock_of(&"fusion_cell")},
		"stock_chip0": stock_chip0,
		"market_versions": _clean(rt.port_obj.market_versions),
		"guest_docked": String(rt.port_obj._operator_docked(op_name)), "guest_berth": int(rt.port_obj._operator_berth(op_name)),
		"guest_ship_present": rt.port_obj._net_ships.has(&"guest_ship"),
		"host_wallet": int(s.credits), "host_cargo": _clean(s.cargo),
		"guest_wallet": int(rt.port_obj.operator_wallets.get(op_name, -1)), "guest_cargo": _clean(rt.port_obj.operator_cargo.get(op_name, {})),
		"protect_trade": bool(region0.protect_trade), "tax_bps": int(region0.tax_bps), "policy_version": int(region0.version), "policy_version0": ver0,
		"service_level": int(region0.service), "pending": _pending_count(region0),
		"batches_withdrawn": s.governance.policy_batches(s, gov, "withdrawn").size(),
		"h_sub_ok": bool(h_sub_receipt.get("ok", false)), "h_wd_ok": bool(h_wd_receipt.get("ok", false)), "h_batch": h_batch,
		"stats": _clean(session.stats), "network": _clean(rt.server.network_stats), "perf": _clean(perf),
		"checks": checks, "failures": failures}
	print("RPG_TP_RESULT ", JSON.stringify(summary))
	RpgSession.leave_net_room("host_done")
	await create_timer(0.3).timeout
	done("rpg_net_trade_policy_host")

func _pending_count(r: RegionalState) -> int:
	var pending: Variant = r.get("pending")
	if pending is Dictionary and (pending as Dictionary).get("items") is Dictionary:
		var total := 0
		for key in (pending as Dictionary).items:
			var arr: Variant = (pending as Dictionary).items[key]
			if arr is Array:
				total += (arr as Array).size()
		return total
	return 0

# ---------------------------------------------------------------------------
# GUEST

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

func _wait_guest_cond(guest: Node, cond: Callable, timeout_ms: int = 8000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())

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

## 正常飞行到站并靠泊：经 guest.send_command_now 发送真实 ShipCommand（朝站推进 → 制动减速 → 中性停推），
## 再由 guest.request_dock（同一权威网关）提交 dock 命令，由房主校验位置/速度/站点/泊位；被拒则按原因修正后重试。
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
					# 先发一条中性输入停推，再经同一网关请求靠泊，等待回执；被拒则按原因调整后重试。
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

func _run_guest() -> void:
	var port := int(_env("RPG_TP_PORT", "46700"))
	var operator := _env("RPG_TP_OPERATOR", "guest")
	var token := _env("RPG_TP_TOKEN", "tok_guest")
	var op_name := StringName(operator)
	var gov_env := _env("RPG_TP_GOV", "")
	var gov := StringName(gov_env) if not gov_env.is_empty() else &""
	# 1) 正常入口：房间页 → 点「加入房间」→ 来宾只读重力井
	SceneManager.change_scene("rpg_net_room_page")
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "RpgNetRoomPage":
			break
	var page := current_scene
	check(page != null and page.name == "RpgNetRoomPage", "guest: 正常入口房间页加载")
	if page == null or page.name != "RpgNetRoomPage":
		done("rpg_net_trade_policy_client")
		return
	var addr_edit := page.find_child("JoinAddress", true, false) as LineEdit
	var port_edit := page.find_child("JoinPort", true, false) as LineEdit
	var op_edit := page.find_child("JoinOperator", true, false) as LineEdit
	var token_edit := page.find_child("JoinToken", true, false) as LineEdit
	var join_btn := page.find_child("JoinRoomButton", true, false) as Button
	check(addr_edit != null and port_edit != null and op_edit != null and token_edit != null and join_btn != null, "guest: 房间页入房控件就绪")
	if join_btn == null:
		done("rpg_net_trade_policy_client")
		return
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
	if guest == null or guest.name != "RpgGuestWell":
		done("rpg_net_trade_policy_client")
		return
	guest.poll_local_input = false
	guest.set_auto_reconnect(true)
	guest.auto_reconnect_delay_ms = 1200
	check(RpgSession.state == null and RpgSession.net_client_active and root.get_node_or_null("RpgBattleHosts") == null, "guest: 不持有本地 UniverseState / 无本地战斗宿主")
	var room: Node = guest.room()
	check(room != null and room.is_client() and Gateway.is_networked(), "guest: 客户端运行时与网关房间模式就绪")
	var panel: Variant = guest.trade_policy_panel()
	check(panel != null and panel.visible == false and guest.find_child("TradePolicyButton", true, false) is Button, "guest: HUD 提供「贸易/政策」面板按钮（默认隐藏）")
	var ready_ok := await _wait_guest_cond(guest, func() -> bool: return guest.status() == &"connected" and guest.own_ship_id() == &"guest_ship", 12000)
	check(ready_ok, "guest: 连接就绪并识别本机舰 guest_ship")
	var v: Variant = room.view
	var snap_ok := await _wait_guest_cond(guest, func() -> bool: return int(v.wallet) == 1000 and not v.markets.is_empty() and not v.policy_state.is_empty(), 6000)
	# 房间配置带 docked_station 也不伪造实际靠泊：来宾初始必为未停靠（泊位 -1）。
	check(snap_ok and v.docked_station == "" and int(v.berth) == -1 and int(v.cargo_capacity) == 20 and int(v.market_version(&"qiming_station", &"red_iron_ore")) == 0 and int(v.market_row(&"qiming_station", &"red_iron_ore").get("stock", -1)) == 1, "guest: 快照带钱包 1000/货舱容量 20/初始未停靠（配置 docked_station 被忽略，泊位 -1）/市场 v0 库存 1")
	check(int(v.policy_row(&"qiming_hub").get("version", -1)) >= 1 and bool(v.policy_row(&"qiming_hub").get("protect_trade", true)) == false and int(v.clock_cycle) >= 0, "guest: 快照带政策版本与保护贸易初始关闭状态")
	if gov.is_empty():
		gov = StringName(String(v.policy_row(&"qiming_hub").get("holder", "qiming_civil")))
	check(not gov.is_empty(), "guest: 从快照确认 qiming_hub 所属政府 %s" % String(gov))
	# 1) 未实际靠泊时交易被拒 not_docked
	var pre_sub: Dictionary = panel.submit_buy(&"qiming_station", &"red_iron_ore", 1)
	var pre_receipt: Dictionary = await _wait_panel_receipt(panel, int(pre_sub.get("seq", 0)))
	check(not bool(pre_receipt.get("ok", true)) and StringName(pre_receipt.get("code", &"")) == &"not_docked", "guest: 未实际靠泊时交易被拒 not_docked")
	# 2) 正常飞行到站（真实 ShipCommand：推进→制动→停稳）后经同一网关靠泊；房主校验位置/速度/站点/泊位
	check(guest.is_docked() == false and int(guest.berth()) == -1 and guest.find_child("DockButton", true, false) is Button and guest.find_child("UndockButton", true, false) is Button, "guest: 场景未停靠状态与 HUD「靠泊/离泊」按钮就绪")
	var dock_flow: Dictionary = await _fly_and_dock(guest, room, &"qiming_station")
	var dock_receipt: Dictionary = dock_flow.get("receipt", {}) if dock_flow.get("receipt", {}) is Dictionary else {}
	check(bool(dock_flow.get("ok", false)) and bool(dock_receipt.get("ok", false)) and StringName(dock_receipt.get("operator", &"")) == op_name and StringName(dock_receipt.get("result", {}).get("station", &"")) == &"qiming_station" and int(dock_receipt.get("result", {}).get("berth", -1)) >= 0, "guest: 正常飞行到站（输入 %d 条，%.1fs）并靠泊成功（泊位 #%d）" % [int(dock_flow.get("sent", 0)), float(dock_flow.get("ms", 0)) / 1000.0, int(dock_receipt.get("result", {}).get("berth", -1))])
	var docked_sync := await _wait_guest_cond(guest, func() -> bool: return v.is_docked() and v.docked_station == "qiming_station" and int(v.berth) >= 0 and v.ship(guest.own_ship_id()).is_empty(), 4000)
	check(docked_sync and guest.is_docked() and String(guest.docked_station()) == "qiming_station" and int(guest.berth()) == int(v.berth), "guest: 快照/场景同步停靠启明站/泊位 #%d，本机舰行已入泊移除" % int(v.berth))
	var dock_button := guest.find_child("DockButton", true, false) as Button
	var undock_button := guest.find_child("UndockButton", true, false) as Button
	var hud_dock_ok := await _wait_guest_cond(guest, func() -> bool: return dock_button != null and dock_button.disabled and undock_button != null and not undock_button.disabled, 2500)
	check(hud_dock_ok, "guest: 停靠后 HUD 靠泊禁用、离泊可用")
	# 3) 抢最后一件货（与房主同时以市场版本 0 提交）
	var race_sub: Dictionary = panel.submit_buy(&"qiming_station", &"red_iron_ore", 1)
	var race_seq := int(race_sub.get("seq", 0))
	check(bool(race_sub.get("queued", false)) and int(race_sub.get("target_version", -1)) == 0, "guest: 面板经同一网关提交抢购 red_iron_ore（seq=%d, 市场版本 0）" % race_seq)
	var race_receipt: Dictionary = await _wait_panel_receipt(panel, race_seq)
	check(not race_receipt.is_empty() and StringName(race_receipt.get("operator", &"")) == op_name, "guest: 抢购收到权威回执（操作者=guest）")
	var race_ok := bool(race_receipt.get("ok", false))
	var race_code := String(race_receipt.get("code", ""))
	# 4) 正常买卖 + 旧版本/他井校验
	await create_timer(0.35).timeout
	var buy_sub: Dictionary = panel.submit_buy(&"qiming_station", &"compute_chip", 1, -1, {"command_id": "guest-reconnect-buy"})
	var buy_seq := int(buy_sub.get("seq", 0))
	var buy_receipt: Dictionary = await _wait_panel_receipt(panel, buy_seq)
	check(bool(buy_receipt.get("ok", false)) and StringName(buy_receipt.get("kind", &"")) == &"market_trade" and int(buy_receipt.get("result", {}).get("quantity", 0)) == 1, "guest: 买入 compute_chip 经网关成功（seq=%d）" % buy_seq)
	var buy_spent := int(buy_receipt.get("result", {}).get("spent", 0))
	var buy_wallet := int(buy_receipt.get("result", {}).get("wallet", -1))
	check(int(buy_receipt.get("result", {}).get("cargo", {}).get("compute_chip", 0)) == 1 and int(buy_receipt.get("state", {}).get("stock", -1)) >= 0 and int(buy_receipt.get("state", {}).get("version", -1)) >= 1, "guest: 回执带新钱包 %d、货舱 compute_chip=1 与市场新版本 v%d" % [buy_wallet, int(buy_receipt.get("state", {}).get("version", 0))])
	# 旧版本买入 → version_conflict 附当前状态
	var stale_sub: Dictionary = panel.submit_buy(&"qiming_station", &"compute_chip", 1, 0)
	var stale_receipt: Dictionary = await _wait_panel_receipt(panel, int(stale_sub.get("seq", 0)))
	check(not bool(stale_receipt.get("ok", true)) and StringName(stale_receipt.get("code", &"")) == &"version_conflict" and int(stale_receipt.get("state", {}).get("version", -1)) >= 1, "guest: 旧市场版本买入被拒 version_conflict 并附当前状态")
	# 他井站点 → wrong_well
	var wrong_sub: Dictionary = panel.submit_buy(&"red_iron_station", &"red_iron_ore", 1, 0)
	var wrong_receipt: Dictionary = await _wait_panel_receipt(panel, int(wrong_sub.get("seq", 0)))
	check(not bool(wrong_receipt.get("ok", true)) and StringName(wrong_receipt.get("code", &"")) == &"wrong_well", "guest: 在 qiming_hub 交易他井 red_iron_station 被拒 wrong_well")
	# 4b) 离泊 → 站外重新生成舰船、交易 not_docked → 再正常飞行靠泊
	var undock_req: Dictionary = guest.request_undock()
	var undock_seq := int(undock_req.get("seq", 0))
	var undock_receipt: Dictionary = await _wait_view_receipt(room, undock_seq)
	check(bool(undock_receipt.get("ok", false)) and StringName(undock_receipt.get("kind", &"")) == &"undock" and int(undock_receipt.get("result", {}).get("previous_berth", -1)) >= 0 and int(undock_receipt.get("result", {}).get("berth", 0)) == -1, "guest: 离泊成功（释放泊位 #%d，当前泊位 -1）" % int(undock_receipt.get("result", {}).get("previous_berth", -1)))
	var undocked_sync := await _wait_guest_cond(guest, func() -> bool: return not v.is_docked() and int(v.berth) == -1 and not v.ship(guest.own_ship_id()).is_empty() and not guest.is_docked(), 5000)
	var undock_row := _own_row(v, guest)
	var undock_st := _station_row(v, &"qiming_station")
	var undock_pos := Vector2(float(undock_row.get("x", 0.0)), float(undock_row.get("y", 0.0)))
	var undock_st_pos := Vector2(float(undock_st.get("x", 0.0)), float(undock_st.get("y", 0.0)))
	check(undocked_sync and undock_row.has("x") and undock_pos.distance_to(undock_st_pos + Vector2(-280.0, -200.0)) < 12.0 and Vector2(float(undock_row.get("vx", 0.0)), float(undock_row.get("vy", 0.0))).length() < 2.0, "guest: 离泊快照：未停靠/泊位 -1，本机舰在站外对角锚位 344px 重新生成且静止（偏差 %.0f px）" % undock_pos.distance_to(undock_st_pos + Vector2(-280.0, -200.0)))
	var undocked_trade_sub: Dictionary = panel.submit_buy(&"qiming_station", &"compute_chip", 1)
	var undocked_trade_receipt: Dictionary = await _wait_panel_receipt(panel, int(undocked_trade_sub.get("seq", 0)))
	check(not bool(undocked_trade_receipt.get("ok", true)) and StringName(undocked_trade_receipt.get("code", &"")) == &"not_docked", "guest: 离泊后在太空交易被拒 not_docked")
	var redock_flow: Dictionary = await _fly_and_dock(guest, room, &"qiming_station")
	var redock_receipt: Dictionary = redock_flow.get("receipt", {}) if redock_flow.get("receipt", {}) is Dictionary else {}
	check(bool(redock_flow.get("ok", false)) and bool(redock_receipt.get("ok", false)) and int(redock_receipt.get("result", {}).get("berth", -1)) >= 0, "guest: 离泊后再次正常飞行到站靠泊成功（泊位 #%d）" % int(redock_receipt.get("result", {}).get("berth", -1)))
	var redock_sync := await _wait_guest_cond(guest, func() -> bool: return v.is_docked() and String(v.docked_station) == "qiming_station" and v.ship(guest.own_ship_id()).is_empty(), 4000)
	check(redock_sync, "guest: 再次靠泊后快照确认停靠/泊位并移除本机舰行")
	# 5) 硬断线 → 自动重连 → 重连后幂等重放原 command_id 取回 duplicate 原回执
	var before_disc: Dictionary = guest.metrics()
	guest.simulate_disconnect()
	await create_timer(0.3).timeout
	check(guest.status() != &"connected", "guest: 模拟断线后状态提示中断/重连（%s）" % guest.status_text())
	var reconnected := await _wait_guest_cond(guest, func() -> bool: return guest.status() == &"connected", 9000)
	check(reconnected, "guest: 自动重连恢复连接")
	var resumed := await _wait_guest_cond(guest, func() -> bool: return int(v.snapshot_count) > int(before_disc.snapshot_count) and bool(v.welcome.get("resume", false)), 5000)
	check(resumed, "guest: 重连后欢迎帧 resume=true 并收到新快照")
	var dup_send: Dictionary = room.submit_command(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, 0, {"seq": buy_seq, "command_id": "guest-reconnect-buy"})
	# 视图里已保留断线前的原回执（同 seq）；等待重连后新到的 duplicate 回执（duplicate=true）。
	var dup_receipt: Dictionary = {}
	var dup_deadline := Time.get_ticks_msec() + 6000
	while Time.get_ticks_msec() < dup_deadline:
		var r_now: Dictionary = room.view.last_receipt_for(buy_seq)
		if bool(r_now.get("duplicate", false)):
			dup_receipt = r_now
			break
		await process_frame
	check(bool(dup_send.get("queued", false)) and bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)) and int(dup_receipt.get("duplicate_original_seq", 0)) == buy_seq and int(dup_receipt.get("result", {}).get("spent", -1)) == buy_spent, "guest: 重连后同 command_id/seq 重放返回 duplicate 原回执（original_seq=%d，spent=%d）" % [buy_seq, buy_spent])
	# 等快照同步后确认钱包/库存未被重复扣减
	await create_timer(0.4).timeout
	check(int(v.wallet) == buy_wallet and int(v.cargo.get("compute_chip", 0)) == 1, "guest: 重连幂等重放不重复扣款（钱包 %d，货舱 compute_chip=1）" % buy_wallet)
	# 5) 政策：guest 为政府首脑 → 非法批次整批拒绝 → 合法保护贸易+税率批次 pending → 结算生效 → 提交/撤回批次 → 失效权限 forbidden
	var inv_changes: Array = [
		{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true},
		{"well": &"qiming_hub", "policy_id": &"tax_rate", "value": 99999},
	]
	var inv_sub: Dictionary = panel.submit_policy_changes(gov, inv_changes)
	var inv_receipt: Dictionary = await _wait_panel_receipt(panel, int(inv_sub.get("seq", 0)))
	check(not bool(inv_receipt.get("ok", true)) and StringName(inv_receipt.get("code", &"")) == &"invalid_change" and v.pending_batches.is_empty(), "guest: 政策批次含非法项被整批拒绝 invalid_change（无待生效批次）")
	var pver0 := int(v.policy_version(&"qiming_hub"))
	var good_changes: Array = [
		{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true},
		{"well": &"qiming_hub", "policy_id": &"tax_rate", "value": 200},
	]
	var p_sub: Dictionary = panel.submit_policy_changes(gov, good_changes, -1, {"command_id": "guest-policy-1"})
	var p_seq := int(p_sub.get("seq", 0))
	var p_receipt: Dictionary = await _wait_panel_receipt(panel, p_seq)
	var batch1 := int(p_receipt.get("result", {}).get("batch_id", 0))
	check(bool(p_receipt.get("ok", false)) and batch1 > 0 and String(p_receipt.get("result", {}).get("status", "")) == "pending" and int(p_receipt.get("result", {}).get("effective_cycle", -1)) == int(v.clock_cycle) + 1, "guest: 原子提交保护贸易+税率批次 #%d（pending，星历 %d 生效）" % [batch1, int(p_receipt.get("result", {}).get("effective_cycle", 0))])
	var p_dup: Dictionary = room.submit_command(&"policy_batch_submit", {"government": gov, "changes": good_changes, "options": {"effective_cycle": int(v.clock_cycle) + 1, "source": "guest_trade_policy_panel"}}, pver0, {"command_id": "guest-policy-1"})
	var p_dup_receipt: Dictionary = await _wait_view_receipt(room, int(p_dup.get("seq", 0)))
	check(bool(p_dup_receipt.get("duplicate", false)) and bool(p_dup_receipt.get("ok", false)) and int(p_dup_receipt.get("result", {}).get("batch_id", 0)) == batch1, "guest: 同 command_id 重放政策批次返回 duplicate 原回执（#%d）" % batch1)
	# 等房主推进星历周期结算（host 端在检测到 pending 后 advance_time 12s）
	var settled_ok := await _wait_guest_cond(guest, func() -> bool: return bool(v.policy_row(&"qiming_hub").get("protect_trade", false)) and int(v.policy_version(&"qiming_hub")) == pver0 + 1 and int(v.policy_row(&"qiming_hub").get("pending", -1)) == 0 and v.pending_batches.is_empty(), 14000)
	check(settled_ok and int(v.policy_row(&"qiming_hub").get("tax_rate", -1)) == 200, "guest: 快照同步周期结算结果（保护贸易 true、税率 200、政策版本 v%d、待生效 0）" % (pver0 + 1))
	var kinds: Array = v.event_kinds()
	check(kinds.has(&"policy_batch_submitted") and kinds.has(&"policy_changed"), "guest: 收到 policy_batch_submitted 与 policy_changed 可靠事件")
	# 第二批：提交保护贸易=false 后立即撤回 → 不生效
	var ver1 := int(v.policy_version(&"qiming_hub"))
	var b2_sub: Dictionary = panel.submit_protect_trade(gov, &"qiming_hub", false)
	var b2_receipt: Dictionary = await _wait_panel_receipt(panel, int(b2_sub.get("seq", 0)))
	var batch2 := int(b2_receipt.get("result", {}).get("batch_id", 0))
	check(bool(b2_receipt.get("ok", false)) and batch2 > 0, "guest: 提交保护贸易撤回批次 #%d（pending）" % batch2)
	var wd_sub: Dictionary = panel.submit_withdraw(gov, batch2)
	var wd_receipt: Dictionary = await _wait_panel_receipt(panel, int(wd_sub.get("seq", 0)))
	check(bool(wd_receipt.get("ok", false)) and String(wd_receipt.get("result", {}).get("status", "")) == "withdrawn" and int(wd_receipt.get("result", {}).get("batch_id", 0)) == batch2, "guest: 撤回批次 #%d 成功（withdrawn）" % batch2)
	var wd_synced := await _wait_guest_cond(guest, func() -> bool: return v.pending_batches.is_empty() and bool(v.policy_row(&"qiming_hub").get("protect_trade", false)) and int(v.policy_version(&"qiming_hub")) == ver1, 5000)
	check(wd_synced, "guest: 撤回后快照待生效清空、保护贸易保持开启")
	# 失效权限：房主撤销 guest 首脑 → guest 再提交政策被拒 forbidden（等房主切换后再试，失败重试几次）
	var rev_ok := false
	var rev_code := ""
	var deadline := Time.get_ticks_msec() + 9000
	while Time.get_ticks_msec() < deadline:
		var rev_sub: Dictionary = panel.submit_protect_trade(gov, &"qiming_hub", false)
		var rev_receipt: Dictionary = await _wait_panel_receipt(panel, int(rev_sub.get("seq", 0)))
		rev_code = String(rev_receipt.get("code", ""))
		if not bool(rev_receipt.get("ok", true)) and StringName(rev_receipt.get("code", &"")) == &"forbidden":
			rev_ok = true
			break
		# 若房主尚未撤销首脑，可能提交出新的 pending 批次：撤回它后稍等重试
		if bool(rev_receipt.get("ok", false)):
			var extra_batch := int(rev_receipt.get("result", {}).get("batch_id", 0))
			if extra_batch > 0:
				var wd_extra: Dictionary = panel.submit_withdraw(gov, extra_batch)
				await _wait_panel_receipt(panel, int(wd_extra.get("seq", 0)))
		await create_timer(0.25).timeout
	check(rev_ok, "guest: 首脑权限被撤销后提交保护贸易被拒 forbidden（%s）" % rev_code)
	var final_metrics: Dictionary = guest.metrics()
	var summary := {"role": "guest", "ok": true, "operator": operator, "gov": String(gov),
		"race_ok": race_ok, "race_code": race_code, "race_state": _clean(race_receipt.get("state", {})), "race_result": _clean(race_receipt.get("result", {})),
		"buy_ok": bool(buy_receipt.get("ok", false)), "buy_seq": buy_seq, "buy_spent": buy_spent, "buy_wallet": buy_wallet,
		"dup_ok": bool(dup_receipt.get("duplicate", false)) and bool(dup_receipt.get("ok", false)), "dup_original_seq": int(dup_receipt.get("duplicate_original_seq", 0)),
		"stale_code": String(stale_receipt.get("code", "")), "wrong_well_code": String(wrong_receipt.get("code", "")),
		"policy_invalid_code": String(inv_receipt.get("code", "")), "batch1": batch1, "policy_dup_ok": bool(p_dup_receipt.get("duplicate", false)),
		"settled_ok": settled_ok, "policy_version0": pver0, "policy_version": int(v.policy_version(&"qiming_hub")),
		"protect_trade": bool(v.policy_row(&"qiming_hub").get("protect_trade", false)), "tax_rate": int(v.policy_row(&"qiming_hub").get("tax_rate", -1)),
		"batch2": batch2, "withdraw_ok": bool(wd_receipt.get("ok", false)), "revoked_forbidden_ok": rev_ok,
		"pre_dock_code": String(pre_receipt.get("code", "")), "dock_ok": bool(dock_flow.get("ok", false)),
		"dock_berth": int(dock_receipt.get("result", {}).get("berth", -1)), "dock_flight_ms": int(dock_flow.get("ms", 0)),
		"dock_sent": int(dock_flow.get("sent", 0)), "undock_ok": bool(undock_receipt.get("ok", false)),
		"undocked_trade_code": String(undocked_trade_receipt.get("code", "")), "redock_ok": bool(redock_flow.get("ok", false)),
		"redock_berth": int(redock_receipt.get("result", {}).get("berth", -1)),
		"docked_station": String(v.docked_station), "berth": int(v.berth),
		"wallet": int(v.wallet), "cargo": _clean(v.cargo), "compute_chip_stock": int(v.market_row(&"qiming_station", &"compute_chip").get("stock", -1)),
		"red_iron_ore_stock": int(v.market_row(&"qiming_station", &"red_iron_ore").get("stock", -1)),
		"reconnect_ok": reconnected and resumed, "disconnect_count": int(final_metrics.disconnect_count), "reconnect_ok_count": int(final_metrics.reconnect_ok_count),
		"local_state_null": RpgSession.state == null, "no_battle_hosts": root.get_node_or_null("RpgBattleHosts") == null,
		"checks": checks, "failures": failures}
	print("RPG_TP_RESULT ", JSON.stringify(summary))
	guest.leave_to_title()
	for i in 40:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	check(current_scene != null and current_scene.name == "StartPage" and RpgSession.net_mode() == &"off" and RpgSession.state == null, "guest: 离开房间返回标题页并清理客户端运行时")
	done("rpg_net_trade_policy_client")
