extends "res://scripts/test/counted_check_tree.gd"

## RPG 权威会话真实 ENet（本机 UDP 回环、独立底层 ENetConnection）进程内验收：
## 1) 双客户端同井：握手绑定、同 tick 抢同一舰/最后一件货（一成一拒+当前状态）、幂等重试、按井快照刷新；
## 2) 双客户端不同井：快照/商品/事件互不泄漏；
## 3) 断线与重连：断线留船托管受击、重连先快照后补事件、控制权与输入恢复、在线接管踢旧连接；
## 4) 四客户端两井：两井各一对同 tick 抢舰/抢货、跨井零泄漏、断线重连期间其余三人继续正常。
## 不涉及 UniverseState / WorldRuntime / 战斗宿主（生产桥接见 rpg_net_api.md）。
const ServerScript := preload("res://scripts/net/rpg_authority_server.gd")
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const MemoryPortScript := preload("res://scripts/net/rpg_memory_authority_port.gd")

var _server: ServerScript
var _session: Variant
var _port: Variant
var _clients: Array = []
var _pump_serial: int = 0

func _run() -> void:
	check(ServerScript.is_loopback_address("127.0.0.1") and ServerScript.is_loopback_address("localhost")
		and not ServerScript.is_loopback_address("0.0.0.0") and not ServerScript.is_loopback_address("192.168.1.10"),
		"绑定范围判定：回环为本机默认范围，0.0.0.0/LAN IP 视为显式 LAN 暴露")
	await _scenario_same_well()
	await _scenario_split_wells()
	await _scenario_reconnect_keep_ship()
	await _scenario_four_clients()
	done("rpg_net_enet")

# ---------------------------------------------------------------------------
# 工具

func _pump() -> void:
	_pump_serial += 1
	if _server != null:
		_server.poll_now()
	for client in _clients:
		if client != null and is_instance_valid(client):
			client.poll()

func _wait_until(cond: Callable, timeout_ms: int = 3000) -> bool:
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start <= timeout_ms:
		_pump()
		if bool(cond.call()):
			return true
		OS.delay_msec(1)
	_pump()
	return bool(cond.call())

func _start_server(port: int, world: Dictionary, opts: Dictionary = {}) -> void:
	_port = MemoryPortScript.new()
	_port.configure(world)
	_session = SessionScript.new()
	var sopts := {"max_operators": 8, "allow_new_operators": true, "snapshot_interval": 6}
	for key in opts:
		sopts[key] = opts[key]
	_session.setup(_port, sopts)
	_server = ServerScript.new()
	_server.name = "NetCheckServer%d" % port
	root.add_child(_server)
	_server.set_process(false)
	_clients = []
	var started: Dictionary = _server.start(_session, port, {"auto_tick": false, "auto_poll": false, "max_clients": 8})
	check(bool(started.ok) and String(started.get("bind", "")) == "127.0.0.1" and not bool(started.get("lan", true))
		and not _server.lan_exposed, "ENet 服务端绑定端口 %d 成功且默认只绑回环 127.0.0.1（LAN 需显式选择）" % port)

func _add_client(port: int, operator: String, token: String, client_name: String = "") -> ClientScript:
	var client: ClientScript = ClientScript.new()
	client.name = "NetCheckClient_%s_%s" % [operator, client_name]
	root.add_child(client)
	client.set_process(false)
	_clients.append(client)
	var res: Dictionary = client.connect_to("127.0.0.1", port, operator, token, {"auto_poll": false, "client": client_name if not client_name.is_empty() else operator})
	check(bool(res.ok), "%s 客户端创建本机 ENet 连接" % operator)
	return client

func _wait_ready(client: ClientScript, timeout_ms: int = 4000) -> bool:
	return _wait_until(func() -> bool: return client.is_ready() and not client.snapshot.is_empty() or client.kicked, timeout_ms) and client.is_ready() and not client.kicked

func _wait_receipt(client: ClientScript, seq: int, timeout_ms: int = 3000) -> Dictionary:
	_wait_until(func() -> bool: return client.receipts.has(seq), timeout_ms)
	return client.receipt_for(seq)

func _wait_ship_ack(client: ClientScript, seq: int, timeout_ms: int = 3000) -> Dictionary:
	_wait_until(func() -> bool: return client.ship_acks.has(seq), timeout_ms)
	return client.ship_acks.get(seq, {}).duplicate(true)

func _wait_queued(count: int, timeout_ms: int = 3000) -> bool:
	return _wait_until(func() -> bool: return int(_session.queued_count()) >= count, timeout_ms)

func _stop_all() -> void:
	if _server != null:
		_server.stop()
		_server.queue_free()
		_server = null
	for client in _clients:
		if client != null and is_instance_valid(client):
			client.close()
			client.queue_free()
	_clients = []
	_session = null
	_port = null
	await process_frame
	await process_frame

func _ship_row(client: ClientScript, ship_id: StringName) -> Dictionary:
	return client.snapshot_ship(ship_id)

func _recent_events(client: ClientScript, since_seq: int) -> Array:
	var out: Array = []
	for ev in client.event_log:
		if int(ev.get("seq", 0)) > since_seq:
			out.append(ev)
	return out

# ---------------------------------------------------------------------------
# 1) 双客户端同井

func _scenario_same_well() -> void:
	var port := 46301
	_start_server(port, {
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
	}, {"operator_tokens": {"alpha": "ka", "beta": "kb"}, "require_token": true})
	var a := _add_client(port, "alpha", "ka", "A")
	var b := _add_client(port, "beta", "kb", "B")
	check(_wait_ready(a) and _wait_ready(b), "双客户端经真实 ENet 完成握手并收到首份快照")
	check(bool(a.welcome.ok) and a.welcome.operator == &"alpha" and bool(b.welcome.ok) and b.welcome.operator == &"beta", "服务端按 hello 令牌把两个 peer 分别绑定到 alpha/beta")
	check(not bool(a.welcome.resume) and a.welcome.resync == "full", "首次连接走 full 快照")
	var a_ids := a.snapshot_ship_ids()
	var b_ids := b.snapshot_ship_ids()
	check(a_ids == [&"alpha_ship", &"beta_ship", &"shared_ship"] and b_ids == a_ids, "同井两客户端收到完全一致的 3 艘本井舰快照（无 far_ship）")
	check(a.snapshot.you.operator == &"alpha" and a.snapshot.you.ship == &"alpha_ship" and bool(a.snapshot.you.online), "alpha 本人视图正确")
	check(b.snapshot.you.operator == &"beta" and b.snapshot.you.ship == &"beta_ship", "beta 本人视图正确")
	check(a.snapshot.items.size() == 1 and a.snapshot.items[0].id == &"last_item", "同井快照只含本井商品（无 far_item）")
	check(int(_ship_row(a, &"shared_ship").order_version) == 1 and StringName(_ship_row(a, &"shared_ship").owner).is_empty(), "争抢舰初始空闲 v1")
	# 同 tick 抢同一艘舰：两个客户端在服务端 tick 推进前都发出 claim_ship。
	var s_a := a.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"command_id": "race-alpha"})
	var s_b := b.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"command_id": "race-beta"})
	check(bool(s_a.ok) and bool(s_b.ok) and int(s_a.seq) == 1 and int(s_b.seq) == 1, "两客户端各自发出 seq=1 的抢舰命令")
	check(_wait_queued(2), "服务端在同一个 tick 队列收到两条抢舰命令")
	var tick_before: int = int(_session.tick)
	_server.advance_to(tick_before + 1)
	var ra := _wait_receipt(a, 1)
	var rb := _wait_receipt(b, 1)
	check(int(ra.get("tick", -1)) == tick_before + 1 and int(rb.get("tick", -1)) == tick_before + 1, "两份回执来自同一权威 tick")
	check(bool(ra.ok) and ra.operator == &"alpha" and ra.result.owner == &"alpha" and int(ra.result.order_version) == 2, "同 tick 抢舰：alpha（稳定顺序在前）成功占用并升版")
	check(not bool(rb.ok) and rb.code == "version_conflict" and rb.state.owner == &"alpha" and int(rb.state.order_version) == 2, "beta 被拒并收到当前状态（owner=alpha, v2）")
	check(StringName(_port.ships[&"shared_ship"].owner) == &"alpha" and int(_port.ships[&"shared_ship"].order_version) == 2, "权威世界只提交一次（版本仅 +1）")
	# 同 tick 快照：两客户端收到 shared_ship 归属 alpha 的新快照。
	check(_wait_until(func() -> bool: return StringName(_ship_row(a, &"shared_ship").owner) == &"alpha" and bool(_ship_row(a, &"shared_ship").viewer_controls)), "alpha 客户端收到快照：shared_ship 归 alpha 且 viewer_controls=true")
	check(_wait_until(func() -> bool: return StringName(_ship_row(b, &"shared_ship").owner) == &"alpha" and not bool(_ship_row(b, &"shared_ship").viewer_controls) and int(_ship_row(b, &"shared_ship").order_version) == 2), "beta 客户端快照同步：shared_ship 归 alpha、viewer_controls=false、v2")
	# 幂等重发：胜者用原 seq/command_id 重发，败者用原 seq 重发 → duplicate 原回执，不重复执行。
	a.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"seq": 1, "command_id": "race-alpha"})
	b.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"seq": 1, "command_id": "race-beta"})
	check(_wait_until(func() -> bool: return bool(a.receipts.get(1, {}).get("duplicate", false)) and bool(b.receipts.get(1, {}).get("duplicate", false)), 3000), "两客户端重发原命令均收到 duplicate 回执")
	check(bool(a.receipts[1].ok) and a.receipts[1].result.owner == &"alpha" and not bool(b.receipts[1].ok) and b.receipts[1].code == "version_conflict", "duplicate 回执保持原始结果/拒绝原因")
	check(int(_port.ships[&"shared_ship"].order_version) == 2 and int(_session.stats.duplicates) >= 2 and int(_session.stats.commands_applied) == 1 and int(_session.stats.commands_rejected) == 1, "网络重试不重复执行/不重复升级版本（服务端统计 applied=1 rejected=1）")
	# 胜者换新 seq 但同 command_id 重发（客户端重连后可能这样重试）→ 仍返回原回执，不占新序号。
	a.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"seq": 2, "command_id": "race-alpha"})
	check(_wait_until(func() -> bool: return bool(a.receipts.get(2, {}).get("duplicate", false)), 3000), "胜者换新序号但同 command_id 重试返回 duplicate 原回执")
	check(int(a.receipts[2].duplicate_original_seq) == 1 and int(_port.ships[&"shared_ship"].order_version) == 2 and int(a.next_seq) == 2, "幂等键命中不改版本且客户端新序号 2 未被服务端消耗")
	# 最后一件货：alpha（seq3，seq2 仅用于上面的幂等键重试）与 beta（seq2）同 tick 抢购。
	check(bool(a.send_command(&"buy_item", {"item_id": &"last_item", "qty": 1}, 1, {"seq": 3, "command_id": "buy-a"}).ok), "alpha 用 seq3 发出购买最后一件货")
	check(bool(b.send_command(&"buy_item", {"item_id": &"last_item", "qty": 1}, 1, {"seq": 2, "command_id": "buy-b"}).ok), "beta 用 seq2 发出购买最后一件货")
	check(_wait_queued(2), "两条购买命令同 tick 入队")
	_server.advance_to(int(_session.tick) + 1)
	var ba := _wait_receipt(a, 3)
	var bb := _wait_receipt(b, 2)
	check(bool(ba.ok) and int(ba.result.remaining) == 0 and int(ba.result.version) == 2, "最后一件货由 alpha 成交（剩余 0，v2）")
	check(not bool(bb.ok) and bb.code == "version_conflict" and int(bb.state.stock) == 0 and int(bb.state.version) == 2, "beta 被拒并收到当前库存状态（stock=0, v2）")
	check(int(_port.items[&"last_item"].stock) == 0, "库存只扣减一次")
	# 事件：同井两客户端都收到唯一一条 item_sold（同 seq）。
	check(_wait_until(func() -> bool: return a.event_kinds().count(&"item_sold") == 1 and b.event_kinds().count(&"item_sold") == 1, 3000), "item_sold 可靠事件同井各收到一次")
	var ev_a := a.event_log.filter(func(ev: Dictionary) -> bool: return ev.kind == &"item_sold")
	var ev_b := b.event_log.filter(func(ev: Dictionary) -> bool: return ev.kind == &"item_sold")
	check(int(ev_a[0].seq) == int(ev_b[0].seq) and ev_a[0].payload.buyer == &"alpha" and int(ev_a[0].payload.remaining) == 0, "两客户端收到的 item_sold 是同一事件序号（无重复成交）")
	# 购买后的库存快照。
	check(_wait_until(func() -> bool: return a.snapshot.get("items", []).size() == 1 and int(a.snapshot.items[0].stock) == 0, 3000), "同井快照刷新库存为 0")
	# 客户端自报 operator：beta 冒充 alpha 发 claim（另一艘需要新舰，这里用 shared_ship 已占，结果应是按 beta 身份拒绝而不是被 alpha 身份接受）。
	check(bool(b.send_command(&"claim_ship", {"ship_id": &"beta_ship"}, 1, {"seq": 3, "spoof_operator": "alpha"}).ok), "beta 自报 operator=alpha 发送命令")
	check(_wait_queued(1), "自报身份命令入队（按 peer 绑定 beta）")
	_server.advance_to(int(_session.tick) + 1)
	var spoof_rb := _wait_receipt(b, 3)
	check(not spoof_rb.is_empty() and spoof_rb.operator == &"beta" and bool(spoof_rb.ok) and spoof_rb.code == "already_owned" and int(_session.stats.spoofed_operator) >= 1, "服务端按 peer 绑定取操作者 beta，忽略自报 alpha（beta 对本人舰返回 already_owned）")
	check(StringName(_port.ships[&"beta_ship"].owner) == &"beta", "自报身份未改变领域归属")
	check(int(_server.network_stats.packets_in) >= 4 and int(_server.network_stats.packets_out) >= 4 and int(_server.network_stats.connects) == 2, "真实 ENet 收发包与连接计数正常（connects=2）")
	await _stop_all()

# ---------------------------------------------------------------------------
# 2) 双客户端不同井

func _scenario_split_wells() -> void:
	var port := 46302
	_start_server(port, {
		"operators": {
			"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"]},
			"gamma": {"well": &"red_iron_belt", "ship": &"gamma_ship", "permissions": [&"all"]},
		},
		"ships": [
			{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"alpha"},
			{"id": &"hub_free", "name": "启明待占", "well": &"qiming_hub", "hp": 50, "max_hp": 50, "owner": &""},
			{"id": &"gamma_ship", "name": "丙舰", "well": &"red_iron_belt", "hp": 100, "max_hp": 100, "owner": &"gamma"},
			{"id": &"belt_free", "name": "赤铁待占", "well": &"red_iron_belt", "hp": 50, "max_hp": 50, "owner": &""},
		],
		"items": [
			{"id": &"hub_item", "name": "启明货", "well": &"qiming_hub", "stock": 2, "price": 10, "version": 1},
			{"id": &"belt_item", "name": "赤铁货", "well": &"red_iron_belt", "stock": 2, "price": 10, "version": 1},
		],
		"hazard_wells": {"qiming_hub": {"damage": 3, "period": 5, "source": &"hub_hazard"}},
	})
	var a := _add_client(port, "alpha", "", "A")
	var g := _add_client(port, "gamma", "", "G")
	check(_wait_ready(a) and _wait_ready(g), "不同井两客户端经 ENet 完成握手")
	check(a.snapshot_ship_ids() == [&"alpha_ship", &"hub_free"] and g.snapshot_ship_ids() == [&"belt_free", &"gamma_ship"], "按井快照互不泄漏：启明客户端只见启明舰，赤铁客户端只见赤铁舰")
	check(a.snapshot.well == &"qiming_hub" and g.snapshot.well == &"red_iron_belt", "快照 well 与各客户端所在井一致")
	check(a.snapshot.items.size() == 1 and a.snapshot.items[0].id == &"hub_item" and g.snapshot.items.size() == 1 and g.snapshot.items[0].id == &"belt_item", "商品快照按井隔离")
	# 启明井事件只到 alpha，不到 gamma。
	var e_hub: Dictionary = _session.record_event(&"hub_news", &"qiming_hub", {"text": "启明消息"})
	_server.flush_outbox()
	check(_wait_until(func() -> bool: return a.event_kinds().has(&"hub_news"), 3000), "启明井事件送达 alpha")
	OS.delay_msec(40)
	_pump()
	check(not g.event_kinds().has(&"hub_news") and g.event_log.is_empty(), "启明井事件不送达不同井的 gamma")
	# 领域 tick：启明井每 5 tick hazard -3；gamma 在赤铁不受影响。
	_server.advance_to(5)
	check(_wait_until(func() -> bool: return int(_ship_row(a, &"alpha_ship").hp) == 97 and a.event_kinds().has(&"ship_damaged"), 3000), "启明井 hazard 事件与 HP 快照只达 alpha")
	check(int(_port.ships[&"gamma_ship"].hp) == 100 and not g.event_kinds().has(&"ship_damaged") and g.event_log.is_empty(), "赤铁矿带舰船/客户端不受启明井 hazard 事件影响")
	# gamma 在赤铁买货：回执与 item_sold 事件仅 gamma 收到。
	check(bool(g.send_command(&"buy_item", {"item_id": &"belt_item", "qty": 1}, 1).ok), "gamma 购买赤铁货")
	check(_wait_queued(1), "购买命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var gr := _wait_receipt(g, 1)
	check(bool(gr.ok) and int(gr.result.remaining) == 1 and int(gr.result.version) == 2, "gamma 购买成功（剩余 1，v2）")
	check(_wait_until(func() -> bool: return g.event_kinds().has(&"item_sold"), 3000), "gamma 收到本井 item_sold 事件")
	check(_wait_until(func() -> bool: return g.snapshot.get("items", []).size() == 1 and int(g.snapshot.items[0].stock) == 1, 3000), "gamma 快照刷新库存为 1")
	OS.delay_msec(30)
	_pump()
	check(not a.event_kinds().has(&"item_sold"), "赤铁井 item_sold 事件不泄漏到启明井 alpha")
	check(not a.snapshot_ship_ids().has(&"gamma_ship") and not a.snapshot_ship_ids().has(&"belt_free"), "事件与快照均无跨井实体泄漏")
	# 跨井命令：alpha 尝试购买赤铁货 → not_in_well；尝试占赤铁舰 → not_in_well。
	check(bool(a.send_command(&"buy_item", {"item_id": &"belt_item", "qty": 1}, 2, {"seq": 2}).ok), "alpha 跨井购买请求发出")
	check(_wait_queued(1), "跨井命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var cross := _wait_receipt(a, 2)
	check(not cross.is_empty() and not bool(cross.ok) and cross.code == "not_in_well" and int(cross.state.stock) == 1, "跨井购买被拒 not_in_well 并回报当前库存状态")
	check(bool(a.send_command(&"claim_ship", {"ship_id": &"belt_free"}, 1, {"seq": 3}).ok), "alpha 跨井占舰请求发出")
	check(_wait_queued(1), "跨井占舰命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var cross2 := _wait_receipt(a, 3)
	check(not cross2.is_empty() and not bool(cross2.ok) and cross2.code == "not_in_well" and StringName(_port.ships[&"belt_free"].owner).is_empty(), "跨井占舰被拒 not_in_well 且不改归属")
	await _stop_all()

# ---------------------------------------------------------------------------
# 3) 断线留船与重连

func _scenario_reconnect_keep_ship() -> void:
	var port := 46303
	_start_server(port, {
		"operators": {
			"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"]},
			"beta": {"well": &"qiming_hub", "ship": &"beta_ship", "permissions": [&"all"]},
		},
		"ships": [
			{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"alpha"},
			{"id": &"beta_ship", "name": "乙舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"beta"},
			{"id": &"shared_ship", "name": "争抢舰", "well": &"qiming_hub", "hp": 60, "max_hp": 60, "owner": &""},
		],
		"items": [{"id": &"last_item", "name": "货", "well": &"qiming_hub", "stock": 1, "price": 10, "version": 1}],
		"offline_damage_per_tick": 1,
		"hazard_wells": {"qiming_hub": {"damage": 2, "period": 5, "source": &"hub_hazard"}},
	}, {"operator_tokens": {"alpha": "ka", "beta": "kb"}, "require_token": true})
	var a := _add_client(port, "alpha", "ka", "A")
	var b := _add_client(port, "beta", "kb", "B")
	check(_wait_ready(a) and _wait_ready(b), "断线场景：alpha/beta 经 ENet 握手就绪")
	# beta 先正常打一条命令拿回执与快照。
	check(bool(b.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 1, {"command_id": "b-claim"}).ok), "beta 在线占舰命令发出")
	check(_wait_queued(1), "占舰命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var b_rec := _wait_receipt(b, 1)
	check(bool(b_rec.ok) and b_rec.result.owner == &"beta", "beta 在线占舰成功")
	check(_wait_until(func() -> bool: return StringName(_ship_row(a, &"shared_ship").owner) == &"beta", 3000), "alpha 收到 beta 占舰快照")
	var last_ack: int = b.last_event_seq
	check(last_ack >= 1, "beta 已确认到事件序号 %d" % last_ack)
	# 硬断线（关闭 ENet 传输，保留客户端持久状态用于重连）。
	b.hard_disconnect()
	check(not b.is_ready(), "beta 客户端硬断线后本地不再就绪")
	check(_wait_until(func() -> bool: return not bool(_session.is_operator_online(&"beta")) and _session.peer_of(&"beta") == "", 4000), "服务端检测到 beta 断线并标记离线")
	check(bool(_port.ships.has(&"beta_ship")) and StringName(_port.ships[&"beta_ship"].control) == &"autopilot_evacuate", "断线留船：beta_ship 保留并转 autopilot_evacuate 托管")
	check(_wait_until(func() -> bool: return a.event_kinds().has(&"operator_offline"), 3000), "同井在线 alpha 收到 operator_offline 事件")
	check(_wait_until(func() -> bool: return not _ship_row(a, &"beta_ship").is_empty() and not bool(_ship_row(a, &"beta_ship").online) and StringName(_ship_row(a, &"beta_ship").control) == &"autopilot_evacuate", 3000), "alpha 快照显示 beta_ship 仍在本井且 online=false/autopilot_evacuate")
	# 推进 12 tick：beta 离线每 tick -1，且启明港 hazard 在 tick 5、10 各 -2 → 共 -16。
	var hp_before: int = int(_port.ships[&"beta_ship"].hp)
	var tick_start: int = int(_session.tick)
	_server.advance_to(tick_start + 12)
	_pump()
	var hp_after: int = int(_port.ships[&"beta_ship"].hp)
	check(hp_after == hp_before - 12 - 4, "断线 12 tick 内 beta_ship 持续受击（离线托管 -12 与启明港 hazard -4 共 -16，实际 %d→%d）" % [hp_before, hp_after])
	check(_port.ships.has(&"beta_ship") and not bool(_port.ships[&"beta_ship"].destroyed), "断线期间 beta_ship 未被移除/重置")
	# 在线观察者 alpha 的快照持续更新 beta_ship HP（不因托管而隐身）。
	check(_wait_until(func() -> bool: return int(_ship_row(a, &"beta_ship").hp) == hp_after and not bool(_ship_row(a, &"beta_ship").online), 4000), "alpha 快照实时反映离线托管中的 beta_ship 受击后 HP")
	# 重连：保留 operator/token/last_event_seq 重新建立 ENet 连接。
	var inbox_before: int = b.inbox.size()
	var re := b.reconnect({"auto_poll": false})
	check(bool(re.ok), "beta 客户端用原 operator/token/last_event_seq 发起重连")
	check(_wait_until(func() -> bool: return b.is_ready() and b.inbox.size() >= inbox_before + 3, 4000), "重连后收到 welcome/snapshot/events 三帧")
	check(bool(b.welcome.resume) and b.welcome.resync == "events" and int(b.welcome.missed_event_count) >= 1 and not b.kicked, "重连 welcome：resume=true, resync=events, 有缺失事件")
	check(_ship_row(b, &"beta_ship").hp == hp_after or int(_ship_row(b, &"beta_ship").hp) == int(_port.ships[&"beta_ship"].hp), "重连快照中的 beta_ship HP 与权威一致（受击后未重置）")
	var more: Array = b.inbox.slice(inbox_before)
	check(more.size() >= 3 and String(more[0].get("t", "")) == "welcome" and String(more[1].get("t", "")) == "snapshot" and String(more[2].get("t", "")) == "events", "重连帧顺序：welcome → snapshot → events（先拿快照再补事件）")
	check(bool(more[2].get("replay", false)) and int(more[2].get("since", -1)) == last_ack, "补发事件标记 replay=true 且 since=客户端已确认序号")
	var replay_rows: Array = more[2].events
	check(replay_rows.size() >= 1 and int(replay_rows.back().seq) == int(_session.event_seq), "补发事件覆盖到当前事件序号")
	var b_events: Array = b.event_log
	var has_offline := false
	var has_damage := false
	var seq_ordered := true
	var prev := 0
	for ev in b_events:
		if int(ev.seq) <= prev and prev != 0:
			seq_ordered = false
		prev = int(ev.seq)
		if ev.kind == &"operator_offline":
			has_offline = true
		if ev.kind == &"ship_damaged" and StringName(ev.payload.ship) == &"beta_ship":
			has_damage = true
	check(seq_ordered and has_offline and has_damage, "重连后事件日志按序号去重有序，含 offline 与自身受击回放")
	check(int(b.last_event_seq) == int(_session.event_seq), "客户端游标推进到最新事件序号")
	# 快照与在线状态恢复。
	var b_row: Dictionary = _ship_row(b, &"beta_ship")
	check(bool(b_row.online) and StringName(b_row.control) == &"player" and bool(b_row.viewer_controls) and StringName(b_row.owner) == &"beta", "重连快照恢复 beta_ship online/control=player 与本人控制视图")
	check(StringName(_port.ships[&"beta_ship"].control) == &"player" and StringName(_port.ships[&"shared_ship"].owner) == &"beta", "领域状态保留（控制权恢复，之前占的 shared_ship 仍属 beta）")
	# 重连后 ShipCommand 与业务命令继续工作；序号可延续（ship_seq 从 0→1 或客户端 next 继续）。
	var s_ship: Dictionary = b.send_ship_input(&"beta_ship", {"thrust": Vector2(0, -1), "speed": 60.0})
	check(bool(s_ship.ok), "重连后 beta 发送 ShipCommand")
	check(_wait_queued(1), "ShipCommand 入队")
	_server.advance_to(int(_session.tick) + 1)
	var ack := _wait_ship_ack(b, int(s_ship.seq))
	check(bool(ack.get("ok", false)) and int(ack.get("seq", 0)) == int(s_ship.seq), "重连后 ShipCommand 正常应用并回 ack")
	check(is_equal_approx(float(_port.ships[&"beta_ship"].vy), -60.0), "重连后 ShipCommand 写入领域（vy=-60）")
	check(bool(b.send_command(&"buy_item", {"item_id": &"last_item"}, 1, {"command_id": "b-buy"}).ok), "重连后 beta 购买商品")
	check(_wait_queued(1), "购买命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var buy_rec := _wait_receipt(b, 2)
	check(bool(buy_rec.ok) and int(buy_rec.result.remaining) == 0, "重连后业务命令成功（购买最后一件货）")
	# 在线接管：beta 仍在线时新客户端 B2 用同一操作者+令牌重连，服务器踢掉旧连接 B。
	var seq_now: int = b.last_event_seq
	var b2 := _add_client(port, "beta", "kb", "B2")
	check(_wait_until(func() -> bool: return b2.is_ready() or b2.kicked, 4000), "第二连接以同一操作者 beta+令牌接入")
	check(b2.is_ready() and bool(b2.welcome.ok) and bool(b2.welcome.resume), "服务器把第二连接视为 beta 的重连接管")
	check(_wait_until(func() -> bool: return b.kicked and not b.is_ready(), 4000), "旧连接 B 收到 kicked 并断开")
	check(StringName(_session.peer_of(&"beta")) != "" and _session.peer_of(&"beta") != "" and bool(_session.is_operator_online(&"beta")), "beta 绑定已迁移到新连接且保持在线")
	check(int(_session.stats.takeovers) >= 1, "服务端记录重连接管次数")
	# 新连接继续可发命令。
	check(int(b2.welcome.get("next_seq", 0)) == 3 and b2.next_seq == 2, "接管 welcome 告知已接受最大序号，新连接下一序号对齐为 3")
	check(bool(b2.send_command(&"claim_ship", {"ship_id": &"shared_ship"}, 2).ok), "接管后的新连接可继续发送命令")
	check(_wait_queued(1), "接管后命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var b2_rec := _wait_receipt(b2, 3)
	check(not b2_rec.is_empty() and bool(b2_rec.ok) and b2_rec.code == "already_owned", "接管连接命令得到权威回执（seq3，shared_ship 仍属 beta）")
	await _stop_all()

# ---------------------------------------------------------------------------
# 4) 四客户端两井

func _scenario_four_clients() -> void:
	var port := 46304
	_start_server(port, {
		"operators": {
			"a1": {"well": &"qiming_hub", "ship": &"a1_ship", "permissions": [&"all"]},
			"a2": {"well": &"qiming_hub", "ship": &"a2_ship", "permissions": [&"all"]},
			"b1": {"well": &"red_iron_belt", "ship": &"b1_ship", "permissions": [&"all"]},
			"b2": {"well": &"red_iron_belt", "ship": &"b2_ship", "permissions": [&"all"]},
		},
		"ships": [
			{"id": &"a1_ship", "name": "甲一", "well": &"qiming_hub", "hp": 80, "max_hp": 80, "owner": &"a1"},
			{"id": &"a2_ship", "name": "甲二", "well": &"qiming_hub", "hp": 80, "max_hp": 80, "owner": &"a2"},
			{"id": &"race_hub", "name": "启明争抢舰", "well": &"qiming_hub", "hp": 50, "max_hp": 50, "owner": &""},
			{"id": &"b1_ship", "name": "乙一", "well": &"red_iron_belt", "hp": 80, "max_hp": 80, "owner": &"b1"},
			{"id": &"b2_ship", "name": "乙二", "well": &"red_iron_belt", "hp": 80, "max_hp": 80, "owner": &"b2"},
			{"id": &"race_belt", "name": "赤铁争抢舰", "well": &"red_iron_belt", "hp": 50, "max_hp": 50, "owner": &""},
		],
		"items": [
			{"id": &"hub_item", "name": "启明货", "well": &"qiming_hub", "stock": 1, "price": 10, "version": 1},
			{"id": &"belt_item", "name": "赤铁货", "well": &"red_iron_belt", "stock": 1, "price": 10, "version": 1},
			{"id": &"belt_spare", "name": "赤铁备货", "well": &"red_iron_belt", "stock": 5, "price": 10, "version": 1},
		],
		"offline_damage_per_tick": 1,
	})
	var ca1 := _add_client(port, "a1", "", "A1")
	var ca2 := _add_client(port, "a2", "", "A2")
	var cb1 := _add_client(port, "b1", "", "B1")
	var cb2 := _add_client(port, "b2", "", "B2")
	var all_ready := true
	for client in [ca1, ca2, cb1, cb2]:
		all_ready = _wait_ready(client) and all_ready
	check(all_ready and int(_server.network_stats.connects) == 4 and int(_session.operators.size()) == 4, "四客户端经真实 ENet 同时在线（4 连接/4 操作者）")
	var hub_ids := [&"a1_ship", &"a2_ship", &"race_hub"]
	var belt_ids := [&"b1_ship", &"b2_ship", &"race_belt"]
	check(ca1.snapshot_ship_ids() == hub_ids and ca2.snapshot_ship_ids() == hub_ids, "启明井两客户端快照仅含启明井 3 舰")
	check(cb1.snapshot_ship_ids() == belt_ids and cb2.snapshot_ship_ids() == belt_ids, "赤铁井两客户端快照仅含赤铁井 3 舰")
	check(ca1.snapshot.items.size() == 1 and ca1.snapshot.items[0].id == &"hub_item" and cb1.snapshot.items.size() == 2 and cb2.snapshot.items[1].id == &"belt_spare", "四端商品快照按井隔离")
	check(ca1.snapshot.you.operator == &"a1" and ca2.snapshot.you.operator == &"a2" and cb1.snapshot.you.operator == &"b1" and cb2.snapshot.you.operator == &"b2", "四端本人视图各自独立")
	# 两井同时抢舰：四个 claim 同 tick 入队（每井一对）。
	check(bool(ca1.send_command(&"claim_ship", {"ship_id": &"race_hub"}, 1, {"command_id": "a1-hub"}).ok), "a1 抢启明争抢舰")
	check(bool(ca2.send_command(&"claim_ship", {"ship_id": &"race_hub"}, 1, {"command_id": "a2-hub"}).ok), "a2 抢启明争抢舰")
	check(bool(cb1.send_command(&"claim_ship", {"ship_id": &"race_belt"}, 1, {"command_id": "b1-belt"}).ok), "b1 抢赤铁争抢舰")
	check(bool(cb2.send_command(&"claim_ship", {"ship_id": &"race_belt"}, 1, {"command_id": "b2-belt"}).ok), "b2 抢赤铁争抢舰")
	check(_wait_queued(4), "四条抢舰命令同一 tick 入队")
	_server.advance_to(int(_session.tick) + 1)
	var ra1 := _wait_receipt(ca1, 1)
	var ra2 := _wait_receipt(ca2, 1)
	var rb1 := _wait_receipt(cb1, 1)
	var rb2 := _wait_receipt(cb2, 1)
	check(bool(ra1.ok) and ra1.result.owner == &"a1" and not bool(ra2.ok) and ra2.code == "version_conflict" and ra2.state.owner == &"a1", "启明井同 tick 抢舰：a1 成功、a2 收到 version_conflict 与当前状态")
	check(bool(rb1.ok) and rb1.result.owner == &"b1" and not bool(rb2.ok) and rb2.code == "version_conflict" and rb2.state.owner == &"b1", "赤铁井同 tick 抢舰：b1 成功、b2 收到 version_conflict 与当前状态")
	check(StringName(_port.ships[&"race_hub"].owner) == &"a1" and StringName(_port.ships[&"race_belt"].owner) == &"b1" and int(_session.stats.commands_applied) == 2 and int(_session.stats.commands_rejected) == 2, "两井各只提交一份成功占用（共 applied=2 rejected=2）")
	check(_wait_until(func() -> bool: return StringName(_ship_row(ca2, &"race_hub").owner) == &"a1" and not bool(_ship_row(ca2, &"race_hub").viewer_controls), 3000), "a2 快照刷新 race_hub 归 a1（viewer_controls=false）")
	check(_wait_until(func() -> bool: return StringName(_ship_row(cb2, &"race_belt").owner) == &"b1" and not bool(_ship_row(cb2, &"race_belt").viewer_controls), 3000), "b2 快照刷新 race_belt 归 b1（viewer_controls=false）")
	# 两井同时抢最后一件货。
	check(bool(ca1.send_command(&"buy_item", {"item_id": &"hub_item"}, 1, {"command_id": "a1-buy"}).ok), "a1 抢启明最后一件货")
	check(bool(ca2.send_command(&"buy_item", {"item_id": &"hub_item"}, 1, {"command_id": "a2-buy"}).ok), "a2 抢启明最后一件货")
	check(bool(cb1.send_command(&"buy_item", {"item_id": &"belt_item"}, 1, {"command_id": "b1-buy"}).ok), "b1 抢赤铁最后一件货")
	check(bool(cb2.send_command(&"buy_item", {"item_id": &"belt_item"}, 1, {"command_id": "b2-buy"}).ok), "b2 抢赤铁最后一件货")
	check(_wait_queued(4), "四条购买命令同一 tick 入队")
	_server.advance_to(int(_session.tick) + 1)
	var ba1 := _wait_receipt(ca1, 2)
	var ba2 := _wait_receipt(ca2, 2)
	var bb1 := _wait_receipt(cb1, 2)
	var bb2 := _wait_receipt(cb2, 2)
	check(bool(ba1.ok) and int(ba1.result.remaining) == 0 and not bool(ba2.ok) and ba2.state.stock == 0, "启明井最后一件货由 a1 成交、a2 收到 stock=0 状态")
	check(bool(bb1.ok) and int(bb1.result.remaining) == 0 and not bool(bb2.ok) and bb2.state.stock == 0, "赤铁井最后一件货由 b1 成交、b2 收到 stock=0 状态")
	check(int(_port.items[&"hub_item"].stock) == 0 and int(_port.items[&"belt_item"].stock) == 0 and int(_port.items[&"belt_spare"].stock) == 5, "两井库存各只扣一次，备货不受影响")
	# 事件按井归档：启明 item_sold(seq) 只到 a1/a2；赤铁 item_sold 只到 b1/b2。
	_wait_until(func() -> bool: return ca1.event_kinds().has(&"item_sold") and ca2.event_kinds().has(&"item_sold") and cb1.event_kinds().has(&"item_sold") and cb2.event_kinds().has(&"item_sold"), 3000)
	OS.delay_msec(30)
	_pump()
	check(not ca1.event_kinds().has(&"ship_claimed") or ca1.event_log.all(func(ev: Dictionary) -> bool: return StringName(ev.get("well", &"")) == &"qiming_hub"), "a1 收到的可靠事件全部属于启明井（无赤铁井事件）")
	check(cb2.event_log.all(func(ev: Dictionary) -> bool: return StringName(ev.get("well", &"")) == &"red_iron_belt"), "b2 收到的可靠事件全部属于赤铁井（无启明井事件）")
	# a2 断线：离线留船受击；其余三人继续正常（b1 购买备货、a1 发 ship input）。
	var a2_hp_before: int = int(_port.ships[&"a2_ship"].hp)
	ca2.hard_disconnect()
	check(_wait_until(func() -> bool: return not bool(_session.is_operator_online(&"a2")), 4000), "a2 断线被服务端检测")
	check(bool(_port.ships.has(&"a2_ship")) and StringName(_port.ships[&"a2_ship"].control) == &"autopilot_evacuate", "a2 断线留船并转托管")
	_server.advance_to(int(_session.tick) + 6)
	_pump()
	check(int(_port.ships[&"a2_ship"].hp) == a2_hp_before - 6, "a2 离线 6 tick 内 a2_ship 持续受击（-6）")
	check(_wait_until(func() -> bool: return not bool(_ship_row(ca1, &"a2_ship").online) and int(_ship_row(ca1, &"a2_ship").hp) == a2_hp_before - 6, 4000), "同井 a1 快照显示 a2_ship 离线托管且 HP 下降")
	# 其余三人继续：b1 买备货（seq2 被拒过，用 seq3），a1 发 ShipCommand。
	check(bool(cb1.send_command(&"buy_item", {"item_id": &"belt_spare", "qty": 2}, 1, {"command_id": "b1-spare"}).ok), "b1 在 a2 断线期间购买备货")
	check(_wait_queued(1), "备货购买入队")
	_server.advance_to(int(_session.tick) + 1)
	var spare_rec := _wait_receipt(cb1, 3)
	check(bool(spare_rec.ok) and int(spare_rec.result.remaining) == 3, "b1 购买备货成功（剩余 3），其余井不受 a2 断线影响")
	var a1_input: Dictionary = ca1.send_ship_input(&"a1_ship", {"thrust": Vector2(1, 0), "speed": 60.0})
	check(bool(a1_input.ok), "a1 在 a2 断线期间发送 ShipCommand")
	check(_wait_queued(1), "a1 ShipCommand 入队")
	_server.advance_to(int(_session.tick) + 1)
	var a1_ack := _wait_ship_ack(ca1, int(a1_input.seq))
	check(bool(a1_ack.get("ok", false)) and is_equal_approx(float(_port.ships[&"a1_ship"].vx), 60.0), "a1 ShipCommand 正常应用（vx=60）")
	# a2 重连（客户端保留 last_event_seq/快照/日志）。
	var a2_hp_reconnect: int = int(_port.ships[&"a2_ship"].hp)
	# 注意：a2 断线期间错过若干事件；其 last_event_seq 停留在断线前 → 重连应走 events 回放。
	var re2 := ca2.reconnect({"auto_poll": false})
	check(bool(re2.ok), "a2 发起重连")
	check(_wait_until(func() -> bool: return ca2.is_ready(), 4000), "a2 重连成功就绪")
	check(bool(ca2.welcome.resume) and ca2.welcome.resync == "events" and int(ca2.welcome.missed_event_count) >= 1, "a2 重连：resume=true, resync=events, 有缺失事件")
	var a2_replay: Array = []
	for msg in ca2.inbox:
		if String(msg.get("t", "")) == "events" and bool(msg.get("replay", false)):
			a2_replay = msg.events
	var replay_got_damage := false
	for ev in a2_replay:
		if ev.kind == &"ship_damaged" and StringName(ev.payload.ship) == &"a2_ship":
			replay_got_damage = true
	check(replay_got_damage, "a2 重连回放包含自身离线受击事件")
	var a2_row: Dictionary = _ship_row(ca2, &"a2_ship")
	check(bool(a2_row.online) and StringName(a2_row.control) == &"player" and int(a2_row.hp) == a2_hp_reconnect and a2_hp_reconnect < a2_hp_before, "a2 重连快照：a2_ship 在线/本人控制/HP 为离线持续受击后的当前值")
	check(ca2.snapshot_ship_ids() == hub_ids, "a2 重连后仍只收到启明井快照")
	# a2 重连后继续发命令（旧 seq=2 已用，用 seq=3）：购买启明最后一件货已售罄 → 得到权威拒绝。
	check(bool(ca2.send_command(&"buy_item", {"item_id": &"hub_item"}, 2).ok), "a2 重连后发送新命令")
	check(_wait_queued(1), "a2 新命令入队")
	_server.advance_to(int(_session.tick) + 1)
	var a2_final := _wait_receipt(ca2, 3)
	check(not bool(a2_final.ok) and a2_final.code == "sold_out" and int(a2_final.state.stock) == 0, "a2 重连后命令按当前权威状态裁决（sold_out, stock=0）")
	check(int(_server.network_stats.connects) == 5 and int(_session.stats.reconnects) == 1 and int(_session.stats.disconnects) == 1, "四端统计：5 次 ENet 连接、1 次重连、1 次断线")
	await _stop_all()
