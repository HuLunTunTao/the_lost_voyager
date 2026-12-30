extends "res://scripts/test/counted_check_tree.gd"

## 真实市场交易 + 保护贸易政策 + 真实靠泊/离泊网络权威命令（进程内真实 UniverseState + RpgSessionAuthorityPort + 真实 ENet 回环客户端）：
## - 靠泊/离泊：房间配置 docked_station 被忽略；房主校验实际舰船位置/速度/站点/空闲泊位（too_far/too_fast/wrong_well/unknown_station/
##   already_docked/not_docked）；成功入泊移除舰船、分配泊位并产生 operator_docked；离泊释放泊位、站外重生零速度舰船并产生 operator_undocked；
## - 市场：操作者权限(trade)、按井/实际停靠访问、目标版本(市场版本 station/commodity)、货物/余额/货舱校验、同 tick 抢最后一件货仅成交一次、
##   刷新版本重试 sold_out、卖出、幂等重复提交、权限撤销、快照 markets/market_versions/wallet/cargo；
## - 政策：政府首脑权限（guest 初始为 leader；host player 越权 forbidden）、保护贸易批次原子提交（含非法项整批拒绝）、
##   多改动原子 pending、重复提交幂等、旧政策版本 version_conflict、周期结算生效（policy_changed 事件/快照版本与 protect_trade）、
##   撤回批次、失效权限（撤销 guest 首脑后 guest 提交/撤回 forbidden）、host 网关提交/撤回；
## - 退出房间后真实状态保持。
## 运行（独立 HOME）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_trade_policy_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

var _s: UniverseState = null
var _d: RpgDefense = null
var _runtime: Variant = null
var _client: Variant = null
var _guest_token := "tok_guest_trade"
var _gov: StringName = &""
var _guest_wallet_start := 1000

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_trade_policy")
		return
	var ok := await _open_host_session()
	if not ok:
		done("rpg_net_trade_policy")
		return
	await _check_snapshot_and_host_player_trade()
	await _check_guest_dock_and_undock()
	await _check_guest_trade_validation()
	await _check_last_item_race_and_duplicate()
	await _check_policy_atomic_and_permissions()
	await _check_policy_settlement_withdraw_and_revocation()
	await _check_leave_room()
	done("rpg_net_trade_policy")

func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43310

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
	_d = _s.defense
	# 交易/政策夹具：房主停靠启明站；guest 初始为 qiming_hub 所属政府首脑（用于政策发布/撤回与撤销权限测试）。
	_s.current_well_id = &"qiming_hub"
	_s.docked_station_id = &"qiming_station"
	var region: RegionalState = _s.governance.region(&"qiming_hub") as RegionalState
	check(region != null and int(region.kind) == int(RegionalState.Authority.GOVERNMENT), "qiming_hub 为政府直属辖区")
	if region == null:
		return false
	_gov = StringName(region.holder)
	check(_s.governance.governments.has(_gov), "找到 qiming_hub 所属政府 %s" % String(_gov))
	_s.governance.governments[_gov].leader = &"guest"
	# 最后一件货夹具：启明站 red_iron_ore 库存设为 1（真实 StationMarketState）。
	var market: StationMarketState = _s.market_for(&"qiming_station")
	check(market != null and market.has_commodity(&"red_iron_ore") and market.has_commodity(&"compute_chip") and market.has_commodity(&"fusion_cell"), "启明站真实市场挂牌 red_iron_ore/compute_chip/fusion_cell")
	market.entries[&"red_iron_ore"].stock = 1
	await process_frame
	var port := _free_port()
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "trade_policy_check",
		"operators": {"guest": {"token": _guest_token, "well": &"qiming_hub", "docked_station": &"qiming_station",
			"credits": _guest_wallet_start, "cargo": {}, "cargo_capacity": 20}}})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "RpgSession.host_net_room 开房成功（端口 %d）" % port)
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host(), "运行时为房主模式")
	if _runtime == null:
		return false
	_runtime.set_process(false)
	_client = ClientScript.new()
	_client.name = "TradePolicyCheckClient"
	root.add_child(_client)
	_client.set_process(false)
	var cres: Dictionary = _client.connect_to("127.0.0.1", port, "guest", _guest_token, {"auto_poll": false, "client": "trade_policy_check"})
	check(bool(cres.get("ok", false)), "guest 真实 ENet 客户端发起连接")
	var deadline := Time.get_ticks_msec() + 4000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty()):
		_poll_only(1)
	check(_client.is_ready() and StringName(_client.welcome.get("operator", &"")) == &"guest", "guest 握手就绪")
	check(int(_runtime.session.stats.joins) >= 2, "房主本地 player 与远程 guest 均已绑定")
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

func _receipt_after(seq: int) -> Dictionary:
	if _runtime != null and _runtime.local_receipts.has(seq):
		return _runtime.local_receipts[seq]
	return _client.receipt_for(seq) if _client != null else {}

func _guest_send(kind: StringName, payload: Dictionary, target_version: int, opts: Dictionary = {}) -> Dictionary:
	return _client.send_command(kind, payload, target_version, opts)

func _guest_receipt_wait(seq: int, timeout_ms: int = 4000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		_pump(1)
		_poll_only(2)
		var r: Dictionary = _client.receipt_for(seq)
		if not r.is_empty():
			return r
	return {}

func _host_receipt_wait(seq: int, timeout_ms: int = 4000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		_pump(1)
		_poll_only(2)
		if _runtime.local_receipts.has(seq):
			return _runtime.local_receipts[seq]
	return {}

func _configure_guest(overrides: Dictionary) -> void:
	# 保留当前钱包/货舱/容量/实际泊位，仅覆盖调用方显式指定的字段（模拟运行期撤销权限/余额/货舱等状态变化）。
	# 注意：docked_station 配置不再被端口接受（防伪造靠泊），停靠只能经权威 dock/undock。
	var port: Variant = _runtime.port_obj
	var data := {"well": &"qiming_hub",
		"credits": int(port._operator_wallet(&"guest")),
		"cargo": (port._operator_cargo_map(&"guest") as Dictionary).duplicate(true),
		"cargo_capacity": int(port._operator_cargo_cap(&"guest")),
		"ships": [&"guest_ship"], "permissions": [&"all"]}
	for k in overrides:
		data[k] = overrides[k]
	port.configure_operator(&"guest", data)
	# 重配后补回 _ship_owner（configure_operator 会重写映射）
	port._ship_owner[&"guest_ship"] = &"guest"

func _station_pos(station: StringName = &"qiming_station") -> Vector2:
	var st: Variant = _s.get_station(station)
	if st == null:
		return Vector2.ZERO
	var p: Variant = st.get("position")
	return p if p is Vector2 else Vector2.ZERO

func _guest_ship_entity() -> Ship:
	var entry: Dictionary = _runtime.port_obj._net_ships.get(&"guest_ship", {})
	var ship: Variant = entry.get("ship")
	return ship as Ship if ship != null and is_instance_valid(ship) else null

func _place_guest_ship(offset: Vector2, vel: Vector2 = Vector2.ZERO, station: StringName = &"qiming_station") -> Ship:
	var ship := _guest_ship_entity()
	if ship == null:
		return null
	ship.position = _station_pos(station) + offset
	ship.velocity = vel
	return ship

func _send_dock(station: StringName = &"qiming_station", opts: Dictionary = {}) -> Dictionary:
	var send: Dictionary = _guest_send(&"dock", {"station": station}, 0, opts)
	if int(send.get("seq", 0)) <= 0:
		return send
	var r := _guest_receipt_wait(int(send.seq))
	return r if not r.is_empty() else send

func _send_undock(opts: Dictionary = {}) -> Dictionary:
	var send: Dictionary = _guest_send(&"undock", {}, 0, opts)
	if int(send.get("seq", 0)) <= 0:
		return send
	var r := _guest_receipt_wait(int(send.seq))
	return r if not r.is_empty() else send

func _sync_guest_view(_timeout_ms: int = 2500) -> void:
	# 推进 2 帧（6 tick = 一个快照周期，必定触发按井快照）并多轮轮询，让 guest 排空积压快照并拿到最新权威状态。
	_pump(2)
	_poll_only(24)

# ---------------------------------------------------------------------------

func _check_snapshot_and_host_player_trade() -> void:
	_poll_only(4)
	var snap: Dictionary = _client.snapshot
	# 房间配置里即使带了 docked_station 也不作为实际靠泊依据：来宾初始必为未停靠（泊位 -1）。
	check(int(snap.get("wallet", -1)) == _guest_wallet_start and snap.get("cargo", null) is Dictionary and (snap.cargo as Dictionary).is_empty() and int(snap.get("cargo_capacity", 0)) == 20 and String(snap.get("docked_station", "")) == "" and int(snap.get("berth", 0)) == -1, "guest 快照带钱包/货舱/容量，且房间配置 docked_station 被忽略（初始未停靠，泊位 -1）")
	var mk: Dictionary = snap.get("market_versions", {})
	check(int(mk.get("qiming_station/red_iron_ore", -1)) == 0 and int(mk.get("qiming_station/fusion_cell", -1)) == 0, "guest 快照带市场版本（red_iron_ore/fusion_cell v0）")
	var markets: Dictionary = snap.get("markets", {})
	check(markets.has("qiming_station") and (markets["qiming_station"] as Dictionary).has("red_iron_ore") and int(markets["qiming_station"]["red_iron_ore"].stock) == 1, "guest 快照带启明站市场行情（red_iron_ore 库存 1）")
	var pv: Dictionary = snap.get("policy_versions", {})
	var ps: Dictionary = snap.get("policy_state", {})
	check(int(pv.get("qiming_hub", -1)) >= 1 and ps.has("qiming_hub") and bool(ps["qiming_hub"].get("protect_trade", true)) == false and int(ps["qiming_hub"].get("pending", -1)) == 0, "guest 快照带政策版本与保护贸易状态（初始未开启、无待生效）")
	check(snap.get("pending_batches", null) is Array and (snap.pending_batches as Array).is_empty() and int(snap.get("clock_cycle", -1)) >= 0, "guest 快照带待生效批次列表与星历周期")
	# ---- 房主玩家（真实 UniverseState 钱包/货舱/市场）经网关买卖 ----
	var credits0 := int(_s.credits)
	var market: StationMarketState = _s.market_for(&"qiming_station")
	var stock0 := market.stock_of(&"fusion_cell")
	var buy: Dictionary = Gateway.market_buy(_s, _d, &"player", &"qiming_station", &"fusion_cell", 1)
	check(bool(buy.get("queued", false)) and int(buy.get("target_version", -1)) == 0, "房主网关买入入队（seq=%d, 市场版本 0）" % int(buy.get("seq", 0)))
	check(market.stock_of(&"fusion_cell") == stock0 and int(_s.credits) == credits0, "入队当帧不提前扣款/出库（权威 tick 提交）")
	var r_buy := _host_receipt_wait(int(buy.seq))
	check(bool(r_buy.get("ok", false)) and StringName(r_buy.get("kind", &"")) == &"market_trade" and int(r_buy.get("result", {}).get("quantity", 0)) == 1 and int(r_buy.get("result", {}).get("spent", 0)) > 0, "房主真实市场买入成功（花费 %d）" % int(r_buy.get("result", {}).get("spent", 0)))
	check(int(_s.credits) == credits0 - int(r_buy.result.spent) and int(_s.cargo.get(&"fusion_cell", 0)) == 1 and market.stock_of(&"fusion_cell") == stock0 - 1, "真实 UniverseState 钱包/货舱/市场库存同步变化")
	check(int(r_buy.get("state", {}).get("version", -1)) == 1 and int(r_buy.get("state", {}).get("stock", -1)) == stock0 - 1, "买入回执附新市场版本 v1 与库存 %d" % (stock0 - 1))
	var ev_seen := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"market_trade" and StringName(ev.payload.get("station", &"")) == &"qiming_station" and StringName(ev.payload.get("commodity", &"")) == &"fusion_cell" and String(ev.payload.get("side", "")) == "buy":
			ev_seen = true
	check(ev_seen, "成交产生 market_trade 可靠事件（同井）")
	var credits1 := int(_s.credits)
	var sell: Dictionary = Gateway.market_sell(_s, _d, &"player", &"qiming_station", &"fusion_cell", 1)
	var r_sell := _host_receipt_wait(int(sell.get("seq", 0)))
	check(bool(r_sell.get("ok", false)) and int(r_sell.get("result", {}).get("gain", 0)) > 0 and int(r_sell.get("state", {}).get("version", -1)) == 2, "房主真实市场卖出成功（入账 %d，市场版本 v2）" % int(r_sell.get("result", {}).get("gain", 0)))
	check(int(_s.credits) == credits1 + int(r_sell.result.gain) and int(_s.cargo.get(&"fusion_cell", 0)) == 0 and market.stock_of(&"fusion_cell") == stock0, "卖出后钱包增加、货舱清空、市场库存恢复")
	# 房主未停靠 → not_docked
	_s.docked_station_id = &""
	var no_dock: Dictionary = Gateway.market_buy(_s, _d, &"player", &"qiming_station", &"compute_chip", 1)
	var r_nodock := _host_receipt_wait(int(no_dock.get("seq", 0)))
	check(not bool(r_nodock.get("ok", true)) and StringName(r_nodock.get("code", &"")) == &"not_docked", "房主在太空中（未停靠）交易被拒 not_docked")
	_s.docked_station_id = &"qiming_station"
	_s.current_well_id = &"red_iron_belt"
	var wrong := Gateway.market_buy(_s, _d, &"player", &"qiming_station", &"compute_chip", 1)
	check(_host_receipt_wait(wrong.seq).get("code") == "wrong_well", "房主离井后不能沿用旧井的房间配置和泊位交易")
	_s.current_well_id = &"qiming_hub"
	_sync_guest_view()
	var gmk: Dictionary = _client.snapshot.get("market_versions", {})
	check(int(gmk.get("qiming_station/fusion_cell", -1)) == 2 and int(_client.snapshot.markets.qiming_station.fusion_cell.stock) == stock0, "guest 快照同步房主交易后的市场版本 v2 与库存")

func _check_guest_dock_and_undock() -> void:
	var port: Variant = _runtime.port_obj
	var station_pos := _station_pos(&"qiming_station")
	var ship0 := _guest_ship_entity()
	check(ship0 != null and ship0.position.distance_to(station_pos) > float(port.DOCK_MAX_DISTANCE), "guest 初始舰在空间站外（%.0f px > %.0f px），需正常飞行靠泊" % [ship0.position.distance_to(station_pos) if ship0 != null else -1.0, float(port.DOCK_MAX_DISTANCE)])
	# 1) 未靠泊时交易被拒 not_docked（房间配置 docked_station 不生效）
	var r_pre: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, 0)
	var rr_pre := _guest_receipt_wait(int(r_pre.get("seq", 0)))
	check(not bool(rr_pre.get("ok", true)) and StringName(rr_pre.get("code", &"")) == &"not_docked", "guest 未实际靠泊时交易被拒 not_docked")
	# 2) 距站过远 → too_far
	var r_far := _send_dock()
	check(not bool(r_far.get("ok", true)) and StringName(r_far.get("code", &"")) == &"too_far" and StringName(r_far.get("operator", &"")) == &"guest" and float(r_far.get("state", {}).get("distance", 0.0)) > float(port.DOCK_MAX_DISTANCE), "距站过远靠泊被拒 too_far（附当前距离 %.0f px）" % float(r_far.get("state", {}).get("distance", 0.0)))
	# 3) 距站够近但速度过快 → too_fast
	var placed_fast := _place_guest_ship(Vector2(120.0, 0.0), Vector2(80.0, 0.0))
	check(placed_fast != null, "测试夹具：把权威端 guest 舰放到站旁并以 80 px/s 飞行")
	var r_fast := _send_dock()
	check(not bool(r_fast.get("ok", true)) and StringName(r_fast.get("code", &"")) == &"too_fast" and float(r_fast.get("state", {}).get("speed", 0.0)) > float(port.DOCK_MAX_SPEED), "航速过快靠泊被拒 too_fast（附当前速度 %.0f px/s）" % float(r_fast.get("state", {}).get("speed", 0.0)))
	# 4) 站点校验：他井站点 wrong_well；未知站点 unknown_station
	_place_guest_ship(Vector2(150.0, 0.0))
	var r_wrong_well := _send_dock(&"red_iron_station")
	check(not bool(r_wrong_well.get("ok", true)) and StringName(r_wrong_well.get("code", &"")) == &"wrong_well", "靠泊他井站点被拒 wrong_well")
	var r_unknown := _send_dock(&"no_such_station")
	check(not bool(r_unknown.get("ok", true)) and StringName(r_unknown.get("code", &"")) == &"unknown_station", "靠泊未知站点被拒 unknown_station")
	check(StringName(port._operator_docked(&"guest")) == &"" and int(port._operator_berth(&"guest")) == -1 and port._net_ships.has(&"guest_ship"), "被拒靠泊不改动实际停靠/泊位/舰船实体")
	# 5) 正常靠泊：站旁 150px 且速度 0 → 成功分配泊位 #0，舰船离开权威世界，状态 docked
	var docked_ship := _place_guest_ship(Vector2(150.0, 0.0), Vector2.ZERO)
	check(docked_ship != null, "测试夹具：把权威端 guest 舰减速停到站旁 150px")
	var r_dock := _send_dock(&"qiming_station", {"command_id": "guest-dock-1"})
	check(bool(r_dock.get("ok", false)) and StringName(r_dock.get("kind", &"")) == &"dock" and StringName(r_dock.get("operator", &"")) == &"guest", "正常靠泊命令成功并返回回执（操作者=guest）")
	check(StringName(r_dock.get("result", {}).get("station", &"")) == &"qiming_station" and int(r_dock.get("result", {}).get("berth", -1)) == 0 and bool(r_dock.get("result", {}).get("docked", false)), "靠泊回执带站点 qiming_station 与泊位 #0")
	check(StringName(r_dock.get("state", {}).get("docked_station", &"")) == &"qiming_station" and int(r_dock.get("state", {}).get("berth", -1)) == 0 and bool(r_dock.get("state", {}).get("docked", false)), "靠泊回执状态显示已停靠/泊位 #0")
	check(StringName(port._operator_docked(&"guest")) == &"qiming_station" and int(port._operator_berth(&"guest")) == 0, "权威端口记录实际停靠站与泊位 #0")
	check(not port._net_ships.has(&"guest_ship"), "靠泊后来宾舰船从权威井移除（不再受太空伤害/托管）")
	var guest_host: Variant = port._host_for(&"qiming_hub")
	var ship_still_in_host := false
	if guest_host != null and guest_host.has_method("ships"):
		for sh in guest_host.ships():
			if sh == docked_ship:
				ship_still_in_host = true
	check(not ship_still_in_host, "真实 BattlefieldHost 不再持有已入泊来宾舰")
	_pump(1)
	_poll_only(6)
	check(StringName(_runtime.session.operators[&"guest"].control_mode) == &"docked", "会话操作者控制方式切换为 docked")
	var r_dock_again := _send_dock()
	check(not bool(r_dock_again.get("ok", true)) and StringName(r_dock_again.get("code", &"")) == &"already_docked", "重复靠泊被拒 already_docked")
	# 停靠中 ShipCommand 被权威端拒绝（不可控制任何舰船）
	var ship_seq_send: Dictionary = _client.send_ship_input(&"guest_ship", {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0})
	_pump(1)
	_poll_only(6)
	var docked_ack: Dictionary = _client.ship_acks.get(int(ship_seq_send.get("seq", 0)), {})
	check(not bool(docked_ack.get("ok", true)) and StringName(docked_ack.get("code", &"")) == &"forbidden_ship", "停靠中来宾 ShipCommand 被拒 forbidden_ship")
	# 可靠事件 operator_docked
	var saw_dock_event := false
	for ev in _client.event_log:
		if StringName(ev.get("kind", &"")) == &"operator_docked" and StringName(ev.get("payload", {}).get("station", &"")) == &"qiming_station" and int(ev.get("payload", {}).get("berth", -1)) == 0:
			saw_dock_event = true
	check(saw_dock_event, "靠泊产生 operator_docked 可靠事件（station/berth）")
	_sync_guest_view()
	var snap_d: Dictionary = _client.snapshot
	check(String(snap_d.get("docked_station", "")) == "qiming_station" and int(snap_d.get("berth", -1)) == 0 and _client.snapshot_ship(&"guest_ship").is_empty(), "guest 快照：停靠启明站/泊位 #0，舰船行已移除")
	var op_rows: Array = snap_d.get("operators", [])
	var guest_control := ""
	for row in op_rows:
		if row is Dictionary and StringName(row.get("operator", &"")) == &"guest":
			guest_control = String(row.get("control", ""))
	check(guest_control == "docked", "guest 快照操作者控制方式 docked")
	# 6) 离泊：释放泊位，在站外 280px 重新生成零速度舰船，控制恢复 player，产生 operator_undocked
	var r_undock := _send_undock({"command_id": "guest-undock-1"})
	check(bool(r_undock.get("ok", false)) and StringName(r_undock.get("kind", &"")) == &"undock", "离泊命令成功并返回回执")
	check(StringName(r_undock.get("result", {}).get("station", &"")) == &"qiming_station" and int(r_undock.get("result", {}).get("previous_berth", -1)) == 0 and int(r_undock.get("result", {}).get("berth", 0)) == -1, "离泊回执带释放站点/原泊位 #0，当前泊位 -1")
	check(StringName(port._operator_docked(&"guest")) == &"" and int(port._operator_berth(&"guest")) == -1, "离泊后权威端口清空停靠与泊位")
	var ship_after := _guest_ship_entity()
	check(ship_after != null and ship_after.position.distance_to(station_pos + Vector2(-280.0, -200.0)) < 3.0, "离泊后在站外对角锚位 344px 重新生成真实舰船（偏差 %.1f px）" % [ship_after.position.distance_to(station_pos + Vector2(-280.0, -200.0)) if ship_after != null else -1.0])
	check(ship_after != null and ship_after.velocity.length() < 1.0, "离泊后舰船初始速度为零")
	_pump(1)
	_poll_only(6)
	check(StringName(_runtime.session.operators[&"guest"].control_mode) == &"player" and StringName(port.ship_control.get(&"guest_ship", &"")) == &"player", "离泊后控制方式恢复 player")
	var saw_undock_event := false
	for ev in _client.event_log:
		if StringName(ev.get("kind", &"")) == &"operator_undocked" and int(ev.get("payload", {}).get("berth", -1)) == 0:
			saw_undock_event = true
	check(saw_undock_event, "离泊产生 operator_undocked 可靠事件（释放泊位 #0）")
	_sync_guest_view()
	var snap_u: Dictionary = _client.snapshot
	check(String(snap_u.get("docked_station", "")) == "" and int(snap_u.get("berth", 0)) == -1 and not _client.snapshot_ship(&"guest_ship").is_empty(), "guest 快照：未停靠/泊位 -1，本机舰行重新出现")
	var r_undock_again := _send_undock()
	check(not bool(r_undock_again.get("ok", true)) and StringName(r_undock_again.get("code", &"")) == &"not_docked", "未停靠时离泊被拒 not_docked")
	var r_after_undock: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, 0)
	var rr_after := _guest_receipt_wait(int(r_after_undock.get("seq", 0)))
	check(not bool(rr_after.get("ok", true)) and StringName(rr_after.get("code", &"")) == &"not_docked", "离泊后太空交易再次被拒 not_docked")
	# 7) 再次靠泊（站旁 150px 静止）→ 重新分配空闲泊位 #0，供后续交易/抢购/政策验收
	_place_guest_ship(Vector2(150.0, 0.0), Vector2.ZERO)
	var r_dock2 := _send_dock(&"qiming_station", {"command_id": "guest-dock-2"})
	check(bool(r_dock2.get("ok", false)) and int(r_dock2.get("result", {}).get("berth", -1)) == 0, "离泊后再次正常靠泊成功（泊位 #0）")
	_sync_guest_view()

func _check_guest_trade_validation() -> void:
	var market: StationMarketState = _s.market_for(&"qiming_station")
	# 1) guest 正常买入 compute_chip（带 command_id 供幂等重放）
	var ver := int(_client.snapshot.market_versions.get("qiming_station/compute_chip", 0))
	var stock0 := market.stock_of(&"compute_chip")
	var send1: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver, {"command_id": "guest-chip-buy"})
	var r1 := _guest_receipt_wait(int(send1.seq))
	check(bool(r1.get("ok", false)) and StringName(r1.get("operator", &"")) == &"guest" and int(r1.get("result", {}).get("quantity", 0)) == 1, "guest 买入 compute_chip 成功（操作者=guest）")
	var spent := int(r1.get("result", {}).get("spent", 0))
	var wallet1 := _guest_wallet_start - spent
	check(int(r1.get("result", {}).get("wallet", -1)) == wallet1 and int(r1.get("result", {}).get("cargo", {}).get("compute_chip", 0)) == 1 and market.stock_of(&"compute_chip") == stock0 - 1, "guest 钱包 %d、货舱 compute_chip=1、真实市场库存 -1" % wallet1)
	check(int(r1.get("state", {}).get("version", -1)) == ver + 1 and String(r1.get("state", {}).get("market_key", "")) == "qiming_station/compute_chip", "回执附市场版本 v%d 与 market_key" % (ver + 1))
	# 2) 幂等重复提交（同 seq + 同 command_id）
	var dup_send: Dictionary = _client.send_command(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver, {"seq": int(send1.seq), "command_id": "guest-chip-buy"})
	_poll_only(4)
	var r_dup: Dictionary = _client.receipt_for(int(send1.seq))
	check(bool(dup_send.get("ok", false)) and bool(r_dup.get("duplicate", false)) and bool(r_dup.get("ok", false)) and int(r_dup.get("result", {}).get("spent", -1)) == spent, "重复提交同 seq/command_id 返回 duplicate 原回执")
	check(market.stock_of(&"compute_chip") == stock0 - 1 and int(_runtime.port_obj._operator_wallet(&"guest")) == wallet1, "幂等重放不重复扣款/出库")
	# 3) guest 卖出 compute_chip（目标版本 = ver+1）
	var send_sell: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "sell", "quantity": 1}, ver + 1)
	var r_sell := _guest_receipt_wait(int(send_sell.seq))
	check(bool(r_sell.get("ok", false)) and int(r_sell.get("result", {}).get("gain", 0)) > 0 and int(r_sell.get("state", {}).get("version", -1)) == ver + 2, "guest 卖出 compute_chip 成功（入账 %d，市场版本 v%d）" % [int(r_sell.get("result", {}).get("gain", 0)), ver + 2])
	check(int(r_sell.get("result", {}).get("wallet", -1)) == wallet1 + int(r_sell.result.gain) and (r_sell.result.cargo as Dictionary).is_empty() and market.stock_of(&"compute_chip") == stock0, "guest 卖出后钱包增加、货舱清空、市场库存恢复")
	var wallet_after_sell := int(r_sell.result.wallet)
	# 4) 旧目标版本 → version_conflict 附当前状态（stock/version），不成交
	var stale: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver)
	var r_stale := _guest_receipt_wait(int(stale.seq))
	check(not bool(r_stale.get("ok", true)) and StringName(r_stale.get("code", &"")) == &"version_conflict" and int(r_stale.get("state", {}).get("version", -1)) == ver + 2 and int(r_stale.get("state", {}).get("stock", -1)) == stock0, "旧市场版本提交被拒 version_conflict 并附当前版本 v%d/库存 %d" % [ver + 2, stock0])
	# 5) 余额不足
	_configure_guest({"credits": 1})
	var poor: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver + 2)
	var r_poor := _guest_receipt_wait(int(poor.seq))
	check(not bool(r_poor.get("ok", true)) and StringName(r_poor.get("code", &"")) == &"insufficient_credits" and int(r_poor.get("state", {}).get("version", -1)) == ver + 2 and market.stock_of(&"compute_chip") == stock0, "余额不足被拒 insufficient_credits 且市场不变")
	_configure_guest({"credits": wallet_after_sell})
	# 6) 货舱空间不足
	_configure_guest({"cargo_capacity": 1, "cargo": {&"red_iron_ore": 1}})
	var full: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"red_iron_ore", "side": "buy", "quantity": 1}, 0)
	var r_full := _guest_receipt_wait(int(full.seq))
	check(not bool(r_full.get("ok", true)) and StringName(r_full.get("code", &"")) == &"cargo_full" and market.stock_of(&"red_iron_ore") == 1, "货舱已满被拒 cargo_full 且库存不变")
	_configure_guest({"cargo": {}, "cargo_capacity": 20})
	# 7) 按井访问：他井站点 wrong_well；离泊后未停靠 not_docked，再靠泊恢复
	var wrong: Dictionary = _guest_send(&"market_trade", {"station": &"red_iron_station", "commodity": &"red_iron_ore", "side": "buy", "quantity": 1}, 0)
	var r_wrong := _guest_receipt_wait(int(wrong.seq))
	check(not bool(r_wrong.get("ok", true)) and StringName(r_wrong.get("code", &"")) == &"wrong_well", "guest 在 qiming_hub 交易 red_iron_belt 的站点被拒 wrong_well")
	var r_real_undock := _send_undock()
	check(bool(r_real_undock.get("ok", false)), "guest 实际离泊成功（释放泊位）")
	var undock: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver + 2)
	var r_undock := _guest_receipt_wait(int(undock.seq))
	check(not bool(r_undock.get("ok", true)) and StringName(r_undock.get("code", &"")) == &"not_docked", "guest 离泊后在太空交易被拒 not_docked")
	_place_guest_ship(Vector2(150.0, 0.0), Vector2.ZERO)
	var r_redock := _send_dock(&"qiming_station")
	check(bool(r_redock.get("ok", false)), "guest 再次正常靠泊成功（恢复交易条件）")
	# 8) 失效权限：撤销 trade 权限后交易 forbidden
	_configure_guest({"permissions": [&"order"]})
	var forbid: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"compute_chip", "side": "buy", "quantity": 1}, ver + 2)
	var r_forbid := _guest_receipt_wait(int(forbid.seq))
	check(not bool(r_forbid.get("ok", true)) and StringName(r_forbid.get("code", &"")) == &"forbidden" and market.stock_of(&"compute_chip") == stock0, "撤销 trade 权限后 guest 交易被拒 forbidden")
	_configure_guest({"permissions": [&"all"]})
	# 9) 卖出未持有货物
	var no_own: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"fusion_cell", "side": "sell", "quantity": 1}, 2)
	var r_noown := _guest_receipt_wait(int(no_own.seq))
	check(not bool(r_noown.get("ok", true)) and StringName(r_noown.get("code", &"")) == &"insufficient_cargo", "卖出未持有货物被拒 insufficient_cargo")
	check(int(_runtime.port_obj._operator_wallet(&"guest")) == wallet_after_sell, "所有被拒交易不改变 guest 钱包（仍为 %d）" % wallet_after_sell)
	_sync_guest_view()
	check(int(_client.snapshot.get("wallet", -1)) == wallet_after_sell and int(_client.snapshot.market_versions.get("qiming_station/compute_chip", -1)) == ver + 2, "guest 快照同步最新钱包与市场版本 v%d" % (ver + 2))

func _check_last_item_race_and_duplicate() -> void:
	var market: StationMarketState = _s.market_for(&"qiming_station")
	market.entries[&"red_iron_ore"].stock = 1
	_runtime.port_obj.market_versions["qiming_station/red_iron_ore"] = 0
	_sync_guest_view()
	check(int(_client.snapshot.market_versions.get("qiming_station/red_iron_ore", -1)) == 0 and int(_client.snapshot.markets.qiming_station.red_iron_ore.stock) == 1, "抢购前 guest 快照：red_iron_ore 库存 1 / 市场版本 v0")
	var host_credits0 := int(_s.credits)
	var guest_wallet0 := int(_runtime.port_obj._operator_wallet(&"guest"))
	# 同一 tick 内房主 player（本地对等端）与 guest（真实 ENet）同时以 target_version=0 抢最后一件 red_iron_ore。
	var host_buy: Dictionary = Gateway.market_buy(_s, _d, &"player", &"qiming_station", &"red_iron_ore", 1)
	var guest_buy: Dictionary = _guest_send(&"market_trade", {"station": &"qiming_station", "commodity": &"red_iron_ore", "side": "buy", "quantity": 1}, 0, {"command_id": "race-guest-last"})
	check(bool(host_buy.get("queued", false)) and int(host_buy.get("target_version", -1)) == 0 and bool(guest_buy.get("ok", false)), "房主与 guest 同 tick 以市场版本 0 提交买入")
	# 先把 guest 包收进服务端队列（recv_tick 相同），再推进权威 tick 提交。
	_poll_only(4)
	_pump(1)
	_poll_only(4)
	var hr := _receipt_after(int(host_buy.seq))
	var gr: Dictionary = _client.receipt_for(int(guest_buy.seq))
	check(not hr.is_empty() and not gr.is_empty(), "同 tick 两笔交易均收到权威回执")
	# operator 排序 "guest" < "player"：guest 先提交成功，房主收到 version_conflict + 当前状态（库存 0 / v1）。
	check(bool(gr.get("ok", false)) and StringName(gr.get("operator", &"")) == &"guest", "同 tick 抢最后一件货：guest 成交（仅一份成功）")
	check(not bool(hr.get("ok", true)) and StringName(hr.get("code", &"")) == &"version_conflict" and int(hr.get("state", {}).get("stock", -1)) == 0 and int(hr.get("state", {}).get("version", -1)) == 1, "房主被拒 version_conflict 并收到当前状态（库存 0 / 市场版本 v1）")
	check(market.stock_of(&"red_iron_ore") == 0, "真实市场库存归零（只成交一次）")
	var guest_spent := int(gr.get("result", {}).get("spent", 0))
	check(int(_runtime.port_obj._operator_wallet(&"guest")) == guest_wallet0 - guest_spent and int(_runtime.port_obj._operator_cargo_qty(&"guest", &"red_iron_ore")) == 1, "仅 guest 扣款并得到货物（red_iron_ore ×1）")
	check(int(_s.credits) == host_credits0 and int(_s.cargo.get(&"red_iron_ore", 0)) == 0, "房主钱包/货舱未变化（失败交易不扣款）")
	# 房主刷新版本后重试：库存不足（sold_out），仍附当前状态
	var retry: Dictionary = Gateway.market_buy(_s, _d, &"player", &"qiming_station", &"red_iron_ore", 1, 1)
	var rr := _host_receipt_wait(int(retry.get("seq", 0)))
	check(not bool(rr.get("ok", true)) and StringName(rr.get("code", &"")) == &"sold_out" and int(rr.get("state", {}).get("stock", -1)) == 0 and int(rr.get("state", {}).get("version", -1)) == 1, "房主刷新市场版本重试被拒 sold_out 并附当前状态（库存 0 / v1）")
	check(int(_s.credits) == host_credits0 and market.stock_of(&"red_iron_ore") == 0, "重试失败不产生第二次成交")
	# guest 幂等重放（换 seq 同 command_id）：duplicate 原回执，不重复扣款/出库
	var dup_send: Dictionary = _client.send_command(&"market_trade", {"station": &"qiming_station", "commodity": &"red_iron_ore", "side": "buy", "quantity": 1}, 0, {"command_id": "race-guest-last"})
	_pump(1)
	_poll_only(4)
	var r_dup: Dictionary = _client.receipt_for(int(dup_send.seq))
	check(bool(r_dup.get("duplicate", false)) and bool(r_dup.get("ok", false)) and int(r_dup.get("duplicate_original_seq", 0)) == int(guest_buy.seq), "guest 换 seq 重放同 command_id 返回 duplicate 原回执（original_seq=%d）" % int(guest_buy.seq))
	check(int(_runtime.port_obj._operator_wallet(&"guest")) == guest_wallet0 - guest_spent and int(_runtime.port_obj._operator_cargo_qty(&"guest", &"red_iron_ore")) == 1 and market.stock_of(&"red_iron_ore") == 0, "幂等重放不重复成交")
	_sync_guest_view()
	check(int(_client.snapshot.get("wallet", -1)) == guest_wallet0 - guest_spent and int(_client.snapshot.market_versions.get("qiming_station/red_iron_ore", -1)) == 1 and int(_client.snapshot.markets.qiming_station.red_iron_ore.stock) == 0, "guest 快照同步成交后钱包/市场版本 v1/库存 0")

func _check_policy_atomic_and_permissions() -> void:
	var region: RegionalState = _s.governance.region(&"qiming_hub") as RegionalState
	var ver0 := int(region.version)
	var cycle0 := int(_s.clock.cycle)
	var tax0 := int(region.tax_bps)
	# 1) 非首脑（host player）发布保护贸易 → forbidden
	var host_try: Dictionary = Gateway.policy_batch_submit(_s, _d, &"player", _gov, [{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true}])
	var hrec := _host_receipt_wait(int(host_try.get("seq", 0)))
	check(not bool(hrec.get("ok", true)) and StringName(hrec.get("code", &"")) == &"forbidden" and int(region.version) == ver0 and not bool(region.protect_trade), "非政府首脑（player）发布保护贸易被拒 forbidden，政策不变")
	# 2) 原子批次：同一合法井上两个改动，其中 tax_rate 非法值 → 整批拒绝，不产生待生效批次/不改政策
	var bad_batch: Array = [
		{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true},
		{"well": &"qiming_hub", "policy_id": &"tax_rate", "value": 99999},
	]
	var bad_send: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": bad_batch}, ver0)
	var r_bad := _guest_receipt_wait(int(bad_send.seq))
	check(not bool(r_bad.get("ok", true)) and StringName(r_bad.get("code", &"")) == &"invalid_change" and int(r_bad.get("state", {}).get("policy_versions", {}).get("qiming_hub", -1)) == ver0, "政策批次含非法改动被整批拒绝 invalid_change 并附当前政策版本 v%d" % ver0)
	check(_s.governance.policy_batches(_s, _gov, "pending").is_empty() and not bool(region.protect_trade) and region.pending_count() == 0 and int(region.version) == ver0, "原子拒绝不留下待生效项/批次（pending=0，保护贸易仍未开启）")
	# 3) 跨政府井改动 → forbidden（目标井不属于该政府）
	var foreign: Array = [{"well": &"red_iron_belt", "policy_id": &"protect_trade", "value": true}]
	var f_send: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": foreign}, int(_runtime.port_obj.policy_aggregate_version([&"red_iron_belt"])))
	var r_foreign := _guest_receipt_wait(int(f_send.seq))
	check(not bool(r_foreign.get("ok", true)) and StringName(r_foreign.get("code", &"")) == &"forbidden", "对他政府辖区发布保护贸易被拒 forbidden")
	# 4) guest（政府首脑）原子提交保护贸易 + 交易税率两改动
	var good_batch: Array = [
		{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true},
		{"well": &"qiming_hub", "policy_id": &"tax_rate", "value": 200},
	]
	var g_send: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": good_batch}, ver0, {"command_id": "guest-protect-batch-1"})
	var r_good := _guest_receipt_wait(int(g_send.seq))
	var batch_id := int(r_good.get("result", {}).get("batch_id", 0))
	check(bool(r_good.get("ok", false)) and batch_id > 0 and StringName(r_good.get("operator", &"")) == &"guest" and String(r_good.get("result", {}).get("status", "")) == "pending", "guest（政府首脑）原子提交保护贸易+税率批次 #%d 成功（pending）" % batch_id)
	check(int(r_good.get("result", {}).get("effective_cycle", -1)) == cycle0 + 1 and (r_good.get("result", {}).get("wells", []) as Array) == ["qiming_hub"], "批次生效星历=%d（当前星历+1），涉及井 qiming_hub" % (cycle0 + 1))
	check(region.pending_count() == 2 and not bool(region.protect_trade) and int(region.tax_bps) == tax0 and int(region.version) == ver0, "待生效 2 项尚未生效：保护贸易仍关闭、税率仍为 %d%%、政策版本仍 v%d" % [tax0 / 100, ver0])
	var ev_sub := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"policy_batch_submitted" and int(ev.payload.get("batch_id", 0)) == batch_id and StringName(ev.get("well", &"")) == &"qiming_hub":
			ev_sub = true
	check(ev_sub, "批次提交产生 policy_batch_submitted 可靠事件（qiming_hub）")
	_sync_guest_view()
	check(_client.snapshot.get("pending_batches", []).size() == 1 and int(_client.snapshot.pending_batches[0].id) == batch_id and int(_client.snapshot.policy_state.qiming_hub.pending) == 2 and bool(_client.snapshot.policy_state.qiming_hub.protect_trade) == false, "guest 快照同步待生效批次 #%d（2 项，保护贸易仍 false）" % batch_id)
	# 5) 幂等重放同 command_id（同 seq 或换 seq）→ duplicate 原回执，不新增批次
	var dup_send: Dictionary = _client.send_command(&"policy_batch_submit", {"government": _gov, "changes": good_batch}, ver0, {"command_id": "guest-protect-batch-1"})
	_pump(1)
	_poll_only(4)
	var r_dup: Dictionary = _client.receipt_for(int(dup_send.seq))
	check(bool(r_dup.get("duplicate", false)) and bool(r_dup.get("ok", false)) and int(r_dup.get("result", {}).get("batch_id", 0)) == batch_id, "同 command_id 重放返回 duplicate 原回执（批次 #%d）" % batch_id)
	check(_s.governance.policy_batches(_s, _gov, "pending").size() == 1, "幂等重放不新增待生效批次")
	# 6) 旧政策版本提交另一改动 → version_conflict 附当前政策版本
	var stale_send: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": [{"well": &"qiming_hub", "policy_id": &"service_level", "value": 2}]}, ver0 - 1 if ver0 > 0 else 0)
	if int(stale_send.get("seq", 0)) > 0:
		var r_stale := _guest_receipt_wait(int(stale_send.seq))
		check(not bool(r_stale.get("ok", true)) and StringName(r_stale.get("code", &"")) == &"version_conflict" and int(r_stale.get("state", {}).get("policy_versions", {}).get("qiming_hub", -1)) == ver0, "旧政策版本提交被拒 version_conflict 并附当前政策版本 v%d" % ver0)
		check(_s.governance.policy_batches(_s, _gov, "pending").size() == 1, "版本冲突不新增批次")
	else:
		check(false, "旧政策版本提交应返回回执")

func _advance_cycle(steps: int = 2) -> void:
	# 每个 6 秒（360 tick）分段推进，确保房主运行时逐 tick 步进并触发 port.tick 政策变化事件。
	for i in steps:
		_s.advance_time(6.0)
		_pump(1)
		_poll_only(24)

func _check_policy_settlement_withdraw_and_revocation() -> void:
	var region: RegionalState = _s.governance.region(&"qiming_hub") as RegionalState
	var ver0 := int(region.version)
	var pending0: Array = _s.governance.policy_batches(_s, _gov, "pending")
	var batch_id := int(pending0[0].id) if not pending0.is_empty() else 0
	check(batch_id > 0 and int(_s.clock.cycle) >= 0, "待生效批次 #%d 待结算" % batch_id)
	_advance_cycle(2)
	check(bool(region.protect_trade) and int(region.tax_bps) == 200 and int(region.version) == ver0 + 1, "周期结算后保护贸易生效、税率 200、政策版本 v%d -> v%d" % [ver0, int(region.version)])
	check(_s.governance.policy_batches(_s, _gov, "pending").is_empty() and region.pending_count() == 0, "结算后无待生效批次")
	var ev_changed := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"policy_changed" and StringName(ev.get("well", &"")) == &"qiming_hub" and bool(ev.payload.get("protect_trade", false)) == true and int(ev.payload.get("version", 0)) == ver0 + 1:
			ev_changed = true
	check(ev_changed, "周期结算产生 policy_changed 可靠事件（qiming_hub 保护贸易生效 v%d）" % (ver0 + 1))
	_sync_guest_view()
	var gps: Dictionary = _client.snapshot.get("policy_state", {})
	check(bool(gps.get("qiming_hub", {}).get("protect_trade", false)) and int(gps.get("qiming_hub", {}).get("version", -1)) == ver0 + 1 and (gps.get("qiming_hub", {}).get("pending", -1) == 0) and (_client.snapshot.get("pending_batches", []) as Array).is_empty(), "guest 快照同步结算结果：保护贸易 true、版本 v%d、待生效 0" % (ver0 + 1))
	var g_events: Array = _client.event_kinds()
	check(g_events.has(&"policy_batch_submitted") and g_events.has(&"policy_changed"), "guest 收到 policy_batch_submitted 与 policy_changed 可靠事件")
	# ---- 发布 → 撤回（guest 仍为首脑）----
	var ver1 := int(region.version)
	var sub2: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": [{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": false}]}, ver1)
	var r_sub2 := _guest_receipt_wait(int(sub2.seq))
	var batch2 := int(r_sub2.get("result", {}).get("batch_id", 0))
	check(bool(r_sub2.get("ok", false)) and batch2 > 0 and int(region.version) == ver1, "guest 提交保护贸易撤回批次 #%d（pending，版本不变 v%d）" % [batch2, ver1])
	var wd: Dictionary = _guest_send(&"policy_batch_withdraw", {"government": _gov, "batch_id": batch2, "reason": "来宾撤回"}, ver1)
	var r_wd := _guest_receipt_wait(int(wd.seq))
	check(bool(r_wd.get("ok", false)) and String(r_wd.get("result", {}).get("status", "")) == "withdrawn" and int(r_wd.get("result", {}).get("batch_id", 0)) == batch2, "guest 撤回待生效批次 #%d 成功（withdrawn）" % batch2)
	check(_s.governance.policy_batches(_s, _gov, "pending").is_empty() and bool(region.protect_trade) and int(region.version) == ver1, "撤回后待生效清空，保护贸易保持开启")
	var ev_wd := false
	for ev in _runtime.local_events:
		if StringName(ev.get("kind", &"")) == &"policy_batch_withdrawn" and int(ev.payload.get("batch_id", 0)) == batch2:
			ev_wd = true
	check(ev_wd, "撤回产生 policy_batch_withdrawn 可靠事件")
	var wd_again: Dictionary = _guest_send(&"policy_batch_withdraw", {"government": _gov, "batch_id": batch2}, ver1)
	var r_again := _guest_receipt_wait(int(wd_again.seq))
	check(not bool(r_again.get("ok", true)) and StringName(r_again.get("code", &"")) == &"not_pending", "重复撤回已撤回批次被拒 not_pending")
	_advance_cycle(2)
	check(bool(region.protect_trade) and int(region.version) == ver1, "撤回批次在下一周期不生效（保护贸易仍开启、版本不变 v%d）" % ver1)
	# ---- 失效权限：撤销 guest 首脑 → guest 发布/撤回 forbidden；新首脑 player 可发布/撤回 ----
	_s.governance.governments[_gov].leader = &"player"
	var rev_sub: Dictionary = _guest_send(&"policy_batch_submit", {"government": _gov, "changes": [{"well": &"qiming_hub", "policy_id": &"protect_trade", "value": false}]}, ver1)
	var r_rev := _guest_receipt_wait(int(rev_sub.seq))
	check(not bool(r_rev.get("ok", true)) and StringName(r_rev.get("code", &"")) == &"forbidden" and bool(region.protect_trade) and _s.governance.policy_batches(_s, _gov, "pending").is_empty(), "撤销 guest 首脑后 guest 发布保护贸易被拒 forbidden，政策不变")
	# 新首脑 player 经房主网关发布（service_level=2）→ pending #3
	var stale_base := Gateway.policy_batch_submit(_s, _d, &"player", _gov,
		[{"well": &"qiming_hub", "policy_id": &"service_level", "value": 2}], {"base_versions": {"qiming_hub": ver0}})
	check(_host_receipt_wait(stale_base.seq).code == "version_conflict", "网关 options 中的逐井版本也须复核")
	var h_sub: Dictionary = Gateway.policy_batch_submit(_s, _d, &"player", _gov,
		[{"well": &"qiming_hub", "policy_id": &"service_level", "value": 2}], {}, -1, {"command_id": "guest-protect-batch-1"})
	var r_hsub := _host_receipt_wait(int(h_sub.get("seq", 0)))
	var batch3 := int(r_hsub.get("result", {}).get("batch_id", 0))
	check(bool(r_hsub.get("ok", false)) and batch3 > batch2 and StringName(r_hsub.get("operator", &"")) == &"player", "新首脑 player 使用与来宾相同的 command_id，独立创建政策批次 #%d" % batch3)
	var rev_wd: Dictionary = _guest_send(&"policy_batch_withdraw", {"government": _gov, "batch_id": batch3}, ver1)
	var r_revwd := _guest_receipt_wait(int(rev_wd.seq))
	check(not bool(r_revwd.get("ok", true)) and StringName(r_revwd.get("code", &"")) == &"forbidden" and _s.governance.policy_batches(_s, _gov, "pending").size() == 1, "失效权限的 guest 撤回批次 #%d 被拒 forbidden，批次仍在" % batch3)
	var h_wd: Dictionary = Gateway.policy_batch_withdraw(_s, _d, &"player", _gov, batch3)
	var r_hwd := _host_receipt_wait(int(h_wd.get("seq", 0)))
	check(bool(r_hwd.get("ok", false)) and String(r_hwd.get("result", {}).get("status", "")) == "withdrawn" and _s.governance.policy_batches(_s, _gov, "pending").is_empty(), "首脑 player 经房主网关撤回批次 #%d 成功" % batch3)
	_advance_cycle(2)
	check(int(region.service) == 1 and bool(region.protect_trade), "被撤回的 service_level 批次不生效（仍为标准 1，保护贸易保持开启）")

func _check_leave_room() -> void:
	RpgSession.leave_net_room("trade_policy_done")
	check(RpgSession.net_mode() == &"off" and RpgSession.net_runtime_or_null() == null, "退出房间后运行时回到 off")
	check(RpgSession.state == _s and _s != null and bool((_s.governance.region(&"qiming_hub") as RegionalState).protect_trade), "退出后真实 UniverseState 与保护贸易状态保留")
