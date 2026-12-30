extends SceneTree

## 真实本机多进程 ENet 验收端点（由 tools/testing/rpg_net/run.py 启动多个独立 Godot 进程）：
##   RPG_NET_ROLE=server|client、RPG_NET_SCENARIO、RPG_NET_PORT、RPG_NET_OPERATOR、RPG_NET_TOKEN、
##   RPG_NET_SERVER_MS（服务端存活时长）、RPG_NET_WATCHDOG_MS（端点超时退出）。
## 只依赖 scripts/net/ 独立网络模块，不加载 UniverseState/WorldRuntime/战斗宿主；每端输出一行
## `RPG_NET_RESULT <json>` 供驱动进程断言。真实独立进程 + 真实 ENet UDP 回环。
const ServerScript := preload("res://scripts/net/rpg_authority_server.gd")
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const MemoryPortScript := preload("res://scripts/net/rpg_memory_authority_port.gd")

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var watchdog_ms := int(_env("RPG_NET_WATCHDOG_MS", "18000"))
	create_timer(float(watchdog_ms) / 1000.0).timeout.connect(func() -> void:
		print("RPG_NET_TIMEOUT ", _env("RPG_NET_ROLE", ""), " ", _env("RPG_NET_OPERATOR", ""))
		quit(3))
	var role := _env("RPG_NET_ROLE", "")
	var scenario := _env("RPG_NET_SCENARIO", "")
	if role == "server":
		await _run_server(scenario)
	elif role == "client":
		await _run_client(scenario)
	else:
		print("RPG_NET_ERROR unknown role")
		quit(2)

func _env(key: String, fallback: String) -> String:
	var value := OS.get_environment(key)
	return value if not value.is_empty() else fallback

func _world_for(scenario: String) -> Dictionary:
	match scenario:
		"same_well_race":
			return {
				"operators": {
					"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"]},
					"beta": {"well": &"qiming_hub", "ship": &"beta_ship", "permissions": [&"all"]},
				},
				"ships": [
					{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"alpha"},
					{"id": &"beta_ship", "name": "乙舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"beta"},
					{"id": &"shared_ship", "name": "争抢舰", "well": &"qiming_hub", "hp": 60, "max_hp": 60, "owner": &""},
					{"id": &"far_ship", "name": "他井舰", "well": &"red_iron_belt", "hp": 60, "max_hp": 60, "owner": &""},
				],
				"items": [
					{"id": &"last_item", "name": "最后一件货", "well": &"qiming_hub", "stock": 1, "price": 30, "version": 1},
					{"id": &"far_item", "name": "他井货", "well": &"red_iron_belt", "stock": 3, "price": 5, "version": 1},
				],
			}
		"split_wells":
			return {
				"operators": {
					"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"]},
					"gamma": {"well": &"red_iron_belt", "ship": &"gamma_ship", "permissions": [&"all"]},
				},
				"ships": [
					{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &"alpha"},
					{"id": &"hub_free", "name": "启明待占", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &""},
					{"id": &"gamma_ship", "name": "丙舰", "well": &"red_iron_belt", "hp": 300, "max_hp": 300, "owner": &"gamma"},
					{"id": &"belt_free", "name": "赤铁待占", "well": &"red_iron_belt", "hp": 300, "max_hp": 300, "owner": &""},
				],
				"items": [
					{"id": &"hub_item", "name": "启明货", "well": &"qiming_hub", "stock": 2, "price": 10, "version": 1},
					{"id": &"belt_item", "name": "赤铁货", "well": &"red_iron_belt", "stock": 2, "price": 10, "version": 1},
				],
				"hazard_wells": {"qiming_hub": {"damage": 1, "period": 20, "source": &"hub_hazard"}},
			}
		"reconnect_keep":
			return {
				"operators": {
					"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"]},
					"beta": {"well": &"qiming_hub", "ship": &"beta_ship", "permissions": [&"all"]},
				},
				"ships": [
					{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &"alpha"},
					{"id": &"beta_ship", "name": "乙舰", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &"beta"},
					{"id": &"shared_ship", "name": "争抢舰", "well": &"qiming_hub", "hp": 60, "max_hp": 60, "owner": &""},
				],
				"items": [{"id": &"last_item", "name": "货", "well": &"qiming_hub", "stock": 1, "price": 10, "version": 1}],
				"offline_damage_per_tick": 1,
				"hazard_wells": {"qiming_hub": {"damage": 1, "period": 60, "source": &"hub_hazard"}},
			}
		"four_endpoints":
			return {
				"operators": {
					"a1": {"well": &"qiming_hub", "ship": &"a1_ship", "permissions": [&"all"]},
					"a2": {"well": &"qiming_hub", "ship": &"a2_ship", "permissions": [&"all"]},
					"b1": {"well": &"red_iron_belt", "ship": &"b1_ship", "permissions": [&"all"]},
					"b2": {"well": &"red_iron_belt", "ship": &"b2_ship", "permissions": [&"all"]},
				},
				"ships": [
					{"id": &"a1_ship", "name": "甲一", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &"a1"},
					{"id": &"a2_ship", "name": "甲二", "well": &"qiming_hub", "hp": 300, "max_hp": 300, "owner": &"a2"},
					{"id": &"race_hub", "name": "启明争抢舰", "well": &"qiming_hub", "hp": 50, "max_hp": 50, "owner": &""},
					{"id": &"b1_ship", "name": "乙一", "well": &"red_iron_belt", "hp": 300, "max_hp": 300, "owner": &"b1"},
					{"id": &"b2_ship", "name": "乙二", "well": &"red_iron_belt", "hp": 300, "max_hp": 300, "owner": &"b2"},
					{"id": &"race_belt", "name": "赤铁争抢舰", "well": &"red_iron_belt", "hp": 50, "max_hp": 50, "owner": &""},
				],
				"items": [
					{"id": &"hub_item", "name": "启明货", "well": &"qiming_hub", "stock": 1, "price": 10, "version": 1},
					{"id": &"belt_item", "name": "赤铁货", "well": &"red_iron_belt", "stock": 1, "price": 10, "version": 1},
					{"id": &"belt_spare", "name": "赤铁备货", "well": &"red_iron_belt", "stock": 5, "price": 10, "version": 1},
				],
				"offline_damage_per_tick": 1,
			}
	return {}

func _run_server(scenario: String) -> void:
	var port := int(_env("RPG_NET_PORT", "46400"))
	var world := _world_for(scenario)
	if world.is_empty():
		print("RPG_NET_ERROR unknown scenario ", scenario)
		quit(2)
		return
	var port_obj: Variant = MemoryPortScript.new()
	port_obj.configure(world)
	var tokens := {}
	var raw_ops: Dictionary = world.get("operators", {})
	for op in raw_ops:
		tokens[StringName(op)] = "tok_" + String(op)
	var session: Variant = SessionScript.new()
	session.setup(port_obj, {"operator_tokens": tokens, "require_token": true, "max_operators": 8, "snapshot_interval": 6})
	var server: Variant = ServerScript.new()
	server.name = "EndpointServer"
	root.add_child(server)
	var started: Dictionary = server.start(session, port, {"auto_tick": true, "auto_poll": true, "max_clients": 8, "bind_address": "127.0.0.1"})
	if not bool(started.get("ok", false)):
		print("RPG_NET_ERROR server start failed: ", started)
		quit(2)
		return
	print("RPG_NET_SERVER_READY port=", port, " scenario=", scenario)
	var duration_ms := int(_env("RPG_NET_SERVER_MS", "6000"))
	await create_timer(float(duration_ms) / 1000.0).timeout
	var summary := {"role": "server", "scenario": scenario, "tick": int(session.tick), "stats": _clean(session.stats),
		"network": _clean(server.network_stats), "online": _online_ops(session),
		"cases": {"attack_cases": 0}}
	server.stop()
	server.queue_free()
	print("RPG_NET_SERVER " + JSON.stringify(summary))
	quit(0)

func _online_ops(session: Variant) -> Array:
	var out: Array = []
	for op in session.operators:
		if bool(session.operators[op].get("online", false)):
			out.append(String(op))
	out.sort()
	return out

# ---------------------------------------------------------------------------
# 客户端

func _new_client(operator: String) -> Variant:
	var client: Variant = ClientScript.new()
	client.name = "EndpointClient_" + operator
	root.add_child(client)
	return client

func _wait(cond: Callable, timeout_s: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())

func _connect_client(client: Variant, port: int, operator: String, token: String) -> bool:
	var res: Dictionary = client.connect_to("127.0.0.1", port, operator, token, {"auto_poll": true, "client": operator})
	if not bool(res.get("ok", false)):
		return false
	return await _wait(func() -> bool: return client.is_ready() and not client.snapshot.is_empty(), 6.0)

func _wait_receipt(client: Variant, seq: int, timeout_s: float = 5.0) -> Dictionary:
	if seq <= 0:
		return {}
	await _wait(func() -> bool: return client.receipts.has(seq) and not bool(client.receipts[seq].get("pending", false)), timeout_s)
	return client.receipt_for(seq)

func _wait_ack(client: Variant, seq: int, timeout_s: float = 5.0) -> Dictionary:
	if seq <= 0:
		return {}
	await _wait(func() -> bool: return client.ship_acks.has(seq), timeout_s)
	return client.ship_acks.get(seq, {}).duplicate(true)

func _clean(value: Variant) -> Variant:
	if value is Dictionary:
		var out := {}
		for key in value:
			out[String(key)] = _clean(value[key])
		return out
	if value is Array:
		var arr: Array = []
		for item in value:
			arr.append(_clean(item))
		return arr
	if value is StringName:
		return String(value)
	if value is Vector2:
		return {"x": value.x, "y": value.y}
	if value is float:
		return snappedf(value, 0.0001)
	return value

func _event_rows(client: Variant) -> Array:
	var rows: Array = []
	for ev in client.event_log:
		rows.append({"seq": int(ev.seq), "kind": String(ev.kind), "well": String(ev.well), "payload": _clean(ev.payload)})
	return rows

func _items(snapshot: Dictionary) -> Array:
	var out: Array = []
	for item in snapshot.get("items", []):
		out.append({"id": String(item.id), "stock": int(item.stock), "version": int(item.version)})
	return out

func _finish(result: Dictionary, code: int = 0) -> void:
	print("RPG_NET_RESULT " + JSON.stringify(_clean(result)))
	quit(code)

func _run_client(scenario: String) -> void:
	var port := int(_env("RPG_NET_PORT", "46400"))
	var operator := _env("RPG_NET_OPERATOR", "")
	var token := _env("RPG_NET_TOKEN", "tok_" + operator)
	var client: Variant = _new_client(operator)
	var ok := await _connect_client(client, port, operator, token)
	if not ok:
		_finish({"scenario": scenario, "operator": operator, "ready": false, "error": client.last_error}, 1)
		return
	match scenario:
		"same_well_race":
			await _client_same_well(client, scenario, operator)
		"split_wells":
			await _client_split_wells(client, scenario, operator)
		"reconnect_keep":
			await _client_reconnect_keep(client, scenario, operator)
		"four_endpoints":
			await _client_four(client, scenario, operator)
		_:
			_finish({"scenario": scenario, "operator": operator, "error": "unknown scenario"}, 2)

func _client_same_well(client: Variant, scenario: String, operator: String) -> void:
	var result := {"scenario": scenario, "operator": operator, "ready": true,
		"initial_snapshot_ships": _clean(client.snapshot_ship_ids()), "initial_items": _items(client.snapshot),
		"welcome": _clean(client.welcome)}
	var send1: Dictionary = client.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"command_id": "race-" + operator})
	var claim := await _wait_receipt(client, int(send1.get("seq", -1)))
	result["claim_receipt"] = claim
	# 重放同 seq + 同 command_id：应返回 duplicate 原回执。
	client.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"seq": int(send1.get("seq", -1)), "command_id": "race-" + operator})
	await _wait(func() -> bool: return bool(client.receipts.get(int(send1.get("seq", -1)), {}).get("duplicate", false)), 4.0)
	result["claim_dup"] = client.receipt_for(int(send1.get("seq", -1)))
	var send2: Dictionary = client.send_command(&"buy_item", {"item_id": &"last_item", "qty": 1}, 1, {"command_id": "buy-" + operator})
	var buy := await _wait_receipt(client, int(send2.get("seq", -1)))
	result["buy_receipt"] = buy
	var winner := operator if bool(claim.get("ok", false)) else String(claim.get("state", {}).get("owner", ""))
	await _wait(func() -> bool:
		var row: Dictionary = client.snapshot_ship(&"shared_ship")
		var items: Array = client.snapshot.get("items", [])
		return StringName(row.get("owner", &"")) == StringName(winner) and int(row.get("order_version", 0)) == 2 and not items.is_empty() and int(items[0].get("stock", -1)) == 0, 4.0)
	await _wait(func() -> bool: return client.event_kinds().has(&"item_sold"), 3.0)
	await create_timer(0.15).timeout
	result["final_ship"] = _clean(client.snapshot_ship(&"shared_ship"))
	result["final_items"] = _items(client.snapshot)
	result["events"] = _event_rows(client)
	result["client_stats"] = _clean(client.stats)
	result["next_seq"] = int(client.next_seq)
	_finish(result)

func _client_split_wells(client: Variant, scenario: String, operator: String) -> void:
	var result := {"scenario": scenario, "operator": operator, "ready": true,
		"initial_snapshot_ships": _clean(client.snapshot_ship_ids()), "initial_items": _items(client.snapshot),
		"snapshot_well": String(client.snapshot.get("well", ""))}
	if operator == "alpha":
		await _wait(func() -> bool: return int(client.snapshot_ship(&"alpha_ship").get("hp", 300)) < 300 and client.event_kinds().has(&"ship_damaged"), 4.0)
		result["alpha_hp"] = int(client.snapshot_ship(&"alpha_ship").get("hp", 0))
		var s: Dictionary = client.send_command(&"buy_item", {"item_id": &"belt_item", "qty": 1}, 1)
		result["cross_receipt"] = await _wait_receipt(client, int(s.get("seq", -1)))
		await create_timer(0.2).timeout
		result["final_items"] = _items(client.snapshot)
	else:
		# gamma 在赤铁：等待足够时间观察是否被启明井 hazard 事件污染。
		await create_timer(0.35).timeout
		result["gamma_hp_before"] = int(client.snapshot_ship(&"gamma_ship").get("hp", 0))
		var s: Dictionary = client.send_command(&"buy_item", {"item_id": &"belt_item", "qty": 1}, 1)
		result["buy_receipt"] = await _wait_receipt(client, int(s.get("seq", -1)))
		await _wait(func() -> bool:
			var items: Array = client.snapshot.get("items", [])
			return not items.is_empty() and int(items[0].get("stock", -1)) == 1 and client.event_kinds().has(&"item_sold"), 4.0)
		await create_timer(0.15).timeout
		result["gamma_hp_after"] = int(client.snapshot_ship(&"gamma_ship").get("hp", 0))
	result["final_snapshot_ships"] = _clean(client.snapshot_ship_ids())
	result["final_items"] = _items(client.snapshot)
	result["final_items_snapshot"] = _items(client.snapshot)
	result["events"] = _event_rows(client)
	result["client_stats"] = _clean(client.stats)
	_finish(result)

func _client_reconnect_keep(client: Variant, scenario: String, operator: String) -> void:
	var result := {"scenario": scenario, "operator": operator, "ready": true}
	if operator == "alpha":
		result["initial_snapshot_ships"] = _clean(client.snapshot_ship_ids())
		# 观察者：等待 beta 断线事件、beta_ship 转离线托管并受击。
		await _wait(func() -> bool:
			if not client.event_kinds().has(&"operator_offline"):
				return false
			var row: Dictionary = client.snapshot_ship(&"beta_ship")
			return not row.is_empty() and not bool(row.get("online", true)) and int(row.get("hp", 100)) < 100, 7.0)
		await create_timer(0.3).timeout
		result["saw_offline_event"] = client.event_kinds().has(&"operator_offline")
		result["beta_row"] = _clean(client.snapshot_ship(&"beta_ship"))
		result["beta_damage_events"] = client.event_log.filter(func(ev: Dictionary) -> bool: return ev.kind == &"ship_damaged" and StringName(ev.payload.get("ship", &"")) == &"beta_ship").size()
		result["events"] = _event_rows(client)
		_finish(result)
		return
	# beta：在线占舰 → 记下游标与 HP → 硬断线 → 等待离线受击 → 重连（保留 last_event_seq）。
	result["initial_hp"] = int(client.snapshot_ship(&"beta_ship").get("hp", 0))
	var claim_send: Dictionary = client.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"command_id": "beta-claim"})
	var claim := await _wait_receipt(client, int(claim_send.seq))
	result["claim_receipt"] = claim
	await _wait(func() -> bool: return StringName(client.snapshot_ship(&"shared_ship").get("owner", &"")) == &"beta", 3.0)
	var last_ack: int = int(client.last_event_seq)
	result["last_ack"] = last_ack
	client.hard_disconnect()
	await create_timer(0.7).timeout
	var inbox_before: int = client.inbox.size()
	var re: Dictionary = client.reconnect({"auto_poll": true})
	result["reconnect_call"] = _clean(re)
	var ready_again := await _wait(func() -> bool: return client.is_ready() and client.inbox.size() >= inbox_before + 3, 6.0)
	result["ready_again"] = ready_again
	result["welcome"] = _clean(client.welcome)
	var more: Array = []
	var replay_events: Array = []
	for i in range(inbox_before, client.inbox.size()):
		var msg: Dictionary = client.inbox[i]
		more.append(String(msg.get("t", "")))
		if String(msg.get("t", "")) == "events" and bool(msg.get("replay", false)):
			for ev in msg.events:
				replay_events.append({"seq": int(ev.seq), "kind": String(ev.kind), "well": String(ev.well), "payload": _clean(ev.payload)})
	result["reconnect_frames"] = more
	result["replay_events"] = replay_events
	result["snapshot_beta"] = _clean(client.snapshot_ship(&"beta_ship"))
	result["snapshot_shared"] = _clean(client.snapshot_ship(&"shared_ship"))
	result["your"] = _clean(client.snapshot.get("you", {}))
	# 重连后 ShipCommand 与业务命令继续可用（序号延续/对齐）。
	var ack_send: Dictionary = client.send_ship_input(&"beta_ship", {"thrust": Vector2(1, 0), "speed": 60.0})
	result["ship_send"] = ack_send
	result["ship_ack"] = await _wait_ack(client, int(ack_send.get("seq", -1)))
	await create_timer(0.15).timeout
	result["snapshot_beta_after_move"] = _clean(client.snapshot_ship(&"beta_ship"))
	var buy_send: Dictionary = client.send_command(&"buy_item", {"item_id": &"last_item", "qty": 1}, 1, {"command_id": "beta-buy"})
	var buy := await _wait_receipt(client, int(buy_send.get("seq", -1)))
	result["buy_receipt"] = buy
	result["events"] = _event_rows(client)
	result["client_stats"] = _clean(client.stats)
	result["next_seq"] = int(client.next_seq)
	_finish(result)

func _client_four(client: Variant, scenario: String, operator: String) -> void:
	var in_hub := operator.begins_with("a")
	var race_ship := &"race_hub" if in_hub else &"race_belt"
	var race_item := &"hub_item" if in_hub else &"belt_item"
	var result := {"scenario": scenario, "operator": operator, "ready": true,
		"initial_snapshot_ships": _clean(client.snapshot_ship_ids()), "initial_items": _items(client.snapshot),
		"snapshot_well": String(client.snapshot.get("well", ""))}
	var race_send: Dictionary = client.send_command(&"claim_ship", {"ship_id": race_ship}, 1, {"command_id": race_item + "-" + operator})
	var race := await _wait_receipt(client, int(race_send.get("seq", -1)))
	result["race_receipt"] = race
	var buy_send: Dictionary = client.send_command(&"buy_item", {"item_id": race_item, "qty": 1}, 1, {"command_id": "buy-" + race_item + "-" + operator})
	var buy := await _wait_receipt(client, int(buy_send.get("seq", -1)))
	result["buy_receipt"] = buy
	if in_hub and operator == "a2":
		# a2 断线留船 500ms（离线每 tick 受击 -1）→ 重连快照/缺失事件回放 → 重连后再下单验证权威状态。
		await _wait(func() -> bool: return StringName(client.snapshot_ship(race_ship).get("owner", &"")) == (&"a2" if bool(race.get("ok", false)) else &"a1") and client.event_kinds().has(&"item_sold"), 4.0)
		await create_timer(0.1).timeout
		result["hp_before_offline"] = int(client.snapshot_ship(&"a2_ship").get("hp", 0))
		result["last_ack"] = int(client.last_event_seq)
		client.hard_disconnect()
		await create_timer(0.5).timeout
		var inbox_before: int = client.inbox.size()
		var re: Dictionary = client.reconnect({"auto_poll": true})
		result["reconnect_call"] = _clean(re)
		result["ready_again"] = await _wait(func() -> bool: return client.is_ready() and client.inbox.size() >= inbox_before + 3, 6.0)
		result["welcome"] = _clean(client.welcome)
		var replay_events: Array = []
		for i in range(inbox_before, client.inbox.size()):
			var msg: Dictionary = client.inbox[i]
			if String(msg.get("t", "")) == "events" and bool(msg.get("replay", false)):
				for ev in msg.events:
					replay_events.append({"seq": int(ev.seq), "kind": String(ev.kind), "well": String(ev.well), "payload": _clean(ev.payload)})
		result["replay_events"] = replay_events
		result["snapshot_a2"] = _clean(client.snapshot_ship(&"a2_ship"))
		# 重连后用下一序号再买已售罄的 hub_item → 权威拒绝并带当前状态。
		var after_send: Dictionary = client.send_command(&"buy_item", {"item_id": &"hub_item", "qty": 1}, 2, {"command_id": "after-reconnect"})
		result["after_reconnect_receipt"] = await _wait_receipt(client, int(after_send.get("seq", -1)))
	elif not in_hub and operator == "b1":
		await create_timer(0.1).timeout
		var spare_send: Dictionary = client.send_command(&"buy_item", {"item_id": &"belt_spare", "qty": 2}, 1, {"command_id": "spare-b1"})
		result["spare_receipt"] = await _wait_receipt(client, int(spare_send.get("seq", -1)))
	var winner := operator if bool(race.get("ok", false)) else String(race.get("state", {}).get("owner", ""))
	await _wait(func() -> bool:
		var row: Dictionary = client.snapshot_ship(race_ship)
		var items: Array = client.snapshot.get("items", [])
		var item_ok := false
		for item in items:
			if StringName(item.id) == race_item:
				item_ok = int(item.stock) == 0
		return StringName(row.get("owner", &"")) == StringName(winner) and int(row.get("order_version", 0)) == 2 and item_ok, 4.0)
	await _wait(func() -> bool: return client.event_kinds().has(&"item_sold") and client.snapshot.get("items", []).size() >= 1, 4.0)
	await create_timer(0.2).timeout
	result["final_race_ship"] = _clean(client.snapshot_ship(race_ship))
	result["final_items"] = _items(client.snapshot)
	result["final_snapshot_ships"] = _clean(client.snapshot_ship_ids())
	result["events"] = _event_rows(client)
	result["client_stats"] = _clean(client.stats)
	result["next_seq"] = int(client.next_seq)
	_finish(result)
