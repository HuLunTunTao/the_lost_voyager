extends "res://scripts/test/counted_check_tree.gd"

## 房主会话快照持久化独立验收（主计划第 7 节）：
## 1) 纯网络状态编解码：未提交业务命令/ShipCommand、回执去重表、事件序号与事件环、操作者与跨井占有跨“重启”恢复；
##    重连先快照后补事件；重复指令只返回原回执且不重复应用；凭据不进入快照且含凭据字段被拒绝。
## 2) 当前格式存档接线：RpgSaveStore 快照/写入/回读/拒绝（缺少或伪造房主快照、凭据字段），读档后先恢复权威世界。
## 3) 真实房主运行时（UniverseState + RpgDefense + ENet 回环）：开房→真实命令回执→排队未提交命令→存档→
##    停服读档→host_net_room 恢复权威状态→来宾重连/补事件/重复指令幂等→未提交命令下一 tick 提交。
## 运行（独立 HOME 临时目录）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_host_save_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const Snapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const MemoryPort := preload("res://scripts/net/rpg_memory_authority_port.gd")
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

const SAVE_PATH := "user://host_session_save_check.sav"
var _mem_snapshot: Dictionary = {}
var _s: UniverseState = null
var _runtime: Variant = null
var _client: Variant = null
var _guest_token := "tok_host_save_guest"
var _alpha_token := "tok_alpha_secret_9f3"
var _beta_token := "tok_beta_secret_7c2"

class HostProbe:
	var calls := 0
	var payload: Dictionary

	func is_host() -> bool: return true

	func export_host_session() -> Dictionary:
		calls += 1
		return payload

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_host_save")
		return
	_test_codec_and_memory_restart()
	_test_save_store_wiring()
	var ready := await _test_real_host_restart()
	check(ready, "真实房主运行时重启验收完成")
	RpgSession.reset()
	done("rpg_net_host_save")

# ---------------------------------------------------------------------------
# 1) 纯网络状态编解码与内存权威世界跨井占用

func _test_codec_and_memory_restart() -> void:
	var port := MemoryPort.new()
	port.configure({
		"ships": [
			{"id": &"alpha_ship", "name": "Alpha", "class": &"fighter", "well": &"well_a", "x": 10.0, "y": 20.0,
				"vx": 1.0, "vy": 0.0, "hp": 90, "max_hp": 100, "owner": &"alpha", "order_version": 1},
			{"id": &"beta_ship", "name": "Beta", "class": &"fighter", "well": &"well_b", "x": 30.0, "y": 40.0,
				"vx": 0.0, "vy": 1.0, "hp": 80, "max_hp": 100, "owner": &"beta", "order_version": 1},
			{"id": &"cargo_ship", "name": "Cargo", "class": &"freighter", "well": &"well_b", "x": 50.0, "y": 60.0,
				"vx": 0.0, "vy": 0.0, "hp": 70, "max_hp": 100, "owner": &"", "order_version": 1},
		],
		"items": [
			{"id": &"last_item", "name": "Last", "well": &"well_b", "stock": 1, "price": 10, "version": 1},
			{"id": &"queued_item", "name": "Queued", "well": &"well_b", "stock": 2, "price": 20, "version": 1},
		],
		"operators": {
			&"alpha": {"well": &"well_a", "ship": &"alpha_ship", "ships": [&"alpha_ship"],
				"permissions": [&"claim", &"trade", &"move"]},
			&"beta": {"well": &"well_b", "ship": &"beta_ship", "ships": [&"beta_ship"],
				"permissions": [&"trade", &"move"]},
		},
		"offline_damage_per_tick": 2,
		"hazard_wells": {&"well_a": {"damage": 1, "period": 10, "source": &"test_hazard"}},
	})
	var opts := {"operator_tokens": {"alpha": _alpha_token, "beta": _beta_token}, "require_token": true,
		"max_operators": 8, "max_events": 8, "max_receipts": 32}
	var session: Variant = SessionScript.new()
	session.setup(port, opts)
	var hello_a := {"t": "hello", "v": Protocol.VERSION, "operator": "alpha", "token": _alpha_token,
		"last_event_seq": 0, "client": "check_a"}
	var hello_b := {"t": "hello", "v": Protocol.VERSION, "operator": "beta", "token": _beta_token,
		"last_event_seq": 0, "client": "check_b"}
	check(bool(session.bind_peer("pa", hello_a).get("ok", false)), "内存端口 alpha 绑定成功")
	check(bool(session.bind_peer("pb", hello_b).get("ok", false)), "内存端口 beta 绑定成功")
	session.advance_tick(1)
	# alpha 跨井移动：从 well_a 到 well_b（占用与舰船井一起保存）
	var move_res: Dictionary = session.receive_command("pa", {"t": "cmd", "v": Protocol.VERSION, "seq": 1,
		"kind": &"move_ship", "target_version": 1,
		"payload": {"ship_id": &"alpha_ship", "well_id": &"well_b", "x": 300.0, "y": 40.0, "from_well": &"well_a"},
		"command_id": "move-1"})
	check(bool(move_res.get("queued", false)), "alpha 跨井命令进入未提交队列")
	session.advance_tick(2)
	var move_receipt: Dictionary = session.receipts.get(&"alpha", {}).get(1, {})
	check(bool(move_receipt.get("ok", false)) and int(move_receipt.get("result", {}).get("order_version", 0)) == 2,
		"alpha 跨井命令提交成功并生成回执")
	check(StringName(port.ships[&"alpha_ship"].well) == &"well_b" and StringName(port.operators[&"alpha"].well) == &"well_b"
		and StringName(session.operators[&"alpha"].well) == &"well_b", "alpha 跨井占有在权威状态中生效（well_b）")
	# beta 买最后一件货成功（生成 item_sold 事件）
	var buy_res: Dictionary = session.receive_command("pb", {"t": "cmd", "v": Protocol.VERSION, "seq": 1,
		"kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"last_item", "qty": 1}, "command_id": "buy-1"})
	check(bool(buy_res.get("queued", false)), "beta 购买命令进入队列")
	session.advance_tick(3)
	var buy_receipt: Dictionary = session.receipts.get(&"beta", {}).get(1, {})
	check(bool(buy_receipt.get("ok", false)) and int(port.items[&"last_item"].stock) == 0, "beta 购买成功且库存归零")
	var saved_event_seq := int(session.event_seq)
	check(saved_event_seq >= 2 and int(session.oldest_event_seq) == 1, "事件序号与事件环已推进（event_seq=%d）" % saved_event_seq)
	# 未提交业务命令：beta 买 queued_item（尚未 advance_tick）
	var queued_buy: Dictionary = session.receive_command("pb", {"t": "cmd", "v": Protocol.VERSION, "seq": 2,
		"kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"queued_item", "qty": 1},
		"command_id": "queued-buy"})
	check(bool(queued_buy.get("queued", false)) and session.queued_count() == 1, "保存前存在未提交业务命令（queued_count=1）")
	# 未提交 ShipCommand：alpha 推进输入
	var queued_ship: Dictionary = session.receive_ship_input("pa", {"t": "ship", "v": Protocol.VERSION, "seq": 1,
		"ship": &"alpha_ship", "input": {"aim": Vector2(1, 0), "thrusting": true, "thrust_strength": 1.0,
			"brake_strength": 0.0, "brake_only": false, "fire_slots": [false, false, false, false],
			"fire_held": [false, false, false, false]}})
	check(bool(queued_ship.get("queued", false)) and session.queued_count() == 2, "保存前存在未提交 ShipCommand（queued_count=2）")
	var snap: Dictionary = Snapshot.capture(session, port, {"host_operator": &"alpha", "room_name": "mem_room",
		"local_next_seq": 2, "local_last_ship_seq": 1})
	var snap_err := Snapshot.validate(snap)
	check(not snap.is_empty() and snap_err.is_empty(), "房主会话快照导出通过严格校验")
	check(_no_secret(snap, _alpha_token) and _no_secret(snap, _beta_token), "快照不包含任何操作者令牌明文")
	check(not _has_key(snap, "token") and not _has_key(snap, "operator_tokens"), "快照不含 token/operator_tokens 字段")
	var forged: Dictionary = snap.duplicate(true)
	forged.session.operators[&"alpha"]["token"] = "leaked"
	check(not Snapshot.validate(forged).is_empty(), "含凭据字段的房主会话快照被拒绝")
	var forged2: Dictionary = snap.duplicate(true)
	forged2.session.operators[&"alpha"]["online_since_tick"] = -5
	check(not Snapshot.validate(forged2).is_empty(), "含非法时间的房主会话快照被拒绝")
	var forged3: Dictionary = snap.duplicate(true)
	forged3.session.queue[0].operator = &"ghost"
	check(not Snapshot.validate(forged3).is_empty(), "引用未知操作者的队列快照被拒绝")
	var bad := snap.duplicate(true)
	bad.session.command_ids[&"beta"].erase("queued-buy")
	check(not Snapshot.validate(bad).is_empty(), "排队中的命令号缺失无法保证重试幂等，拒绝恢复")
	bad.session.command_ids[&"beta"]["wrong"] = 2
	check(not Snapshot.validate(bad).is_empty(), "排队命令和幂等键冲突拒绝恢复")
	bad = snap.duplicate(true)
	bad.session.receipts[&"beta"][2] = bad.session.receipts[&"beta"][1].merged({"seq": 2}, true)
	check(not Snapshot.validate(bad).is_empty(), "已有回执的序号不能同时在业务队列中")
	bad = snap.duplicate(true)
	bad.session.events.pop_back()
	check(not Snapshot.validate(bad).is_empty(), "事件环尾部缺失时拒绝恢复")
	_mem_snapshot = snap.duplicate(true)

	# 模拟房主重启：新内存端口 + 新会话，仅重新注入令牌配置（凭据来自房间配置，不来自存档）
	var port2 := MemoryPort.new()
	var session2: Variant = SessionScript.new()
	session2.setup(port2, opts)
	check(port2.import_state(snap.port), "重启后导入内存端口权威状态成功")
	var previous: Dictionary = snap.session.duplicate(true)
	previous.last_seq[&"alpha"] = 2
	previous.command_ids[&"alpha"]["dropped"] = 2
	check(session2.import_state(previous), "重启后导入会话状态成功（队列/回执/事件/操作者）")
	check(not session2.command_ids[&"alpha"].has("dropped") and session2.last_seq[&"alpha"] == 2,
		"清理旧版本断线撤单残留的命令号，保留已消耗序号")
	check(int(session2.tick) == 3 and int(session2.event_seq) == saved_event_seq
		and int(session2.oldest_event_seq) == int(session.oldest_event_seq), "重启后 tick/事件序号/事件环恢复一致")
	check(session2.queued_count() == 2, "重启后未提交业务命令与 ShipCommand 仍在队列")
	check(session2.receipts.has(&"alpha") and int(session2.receipts[&"alpha"][1].seq) == 1
		and bool(session2.receipts[&"alpha"][1].ok), "重启后回执表恢复（alpha seq1）")
	check(session2.command_ids.has(&"alpha") and int(session2.command_ids[&"alpha"].get("move-1", 0)) == 1,
		"重启后 command_id 幂等映射恢复")
	check(int(session2.last_seq.get(&"beta", 0)) == 2 and int(session2.last_ship_seq.get(&"alpha", 0)) == 1,
		"重启后业务/ShipCommand 序号表恢复")
	check(not session2.is_operator_online(&"alpha") and not session2.is_operator_online(&"beta"),
		"重启后旧连接全部失效，操作者初始为离线")
	check(String(session2.operators[&"alpha"].token) == "" and String(session2.operators[&"beta"].token) == "",
		"重启后会话操作者记录不携带令牌")
	check(session2.options.operator_tokens.get("alpha", "") == _alpha_token
		and session2.options.operator_tokens.get("beta", "") == _beta_token,
		"重启认证仅使用本次房间配置注入的令牌表")
	check(StringName(port2.ships[&"alpha_ship"].well) == &"well_b" and StringName(port2.operators[&"alpha"].well) == &"well_b"
		and StringName(port2.operators[&"alpha"].ship) == &"alpha_ship"
		and StringName(port2.operators[&"beta"].ship) == &"beta_ship"
		and StringName(port2.ships[&"beta_ship"].owner) == &"beta",
		"重启后跨井占有/舰船归属恢复（alpha_ship 在 well_b，beta_ship 属 beta）")
	check(int(port2.items[&"last_item"].stock) == 0 and int(port2.items[&"queued_item"].stock) == 2
		and int(port2.offline_damage_per_tick) == 2 and port2.hazard_wells.has(&"well_a"),
		"重启后内存世界商品/危险井/离线压力恢复")
	# 来宾重连：先收到快照，再按 last_event_seq 补发缺失事件；重复指令只返回原回执。
	var reconnect_a: Dictionary = session2.bind_peer("pa_new", {"t": "hello", "v": Protocol.VERSION,
		"operator": "alpha", "token": _alpha_token, "last_event_seq": 1, "client": "check_a2"})
	check(bool(reconnect_a.get("ok", false)) and bool(reconnect_a.get("resume", false))
		and String(reconnect_a.get("resync", "")) == "events", "alpha 重连恢复 resume=true/resync=events")
	var out_a: Array = session2.take_outbox()
	check(out_a.size() >= 3 and String(out_a[0].message.t) == "welcome" and String(out_a[1].message.t) == "snapshot"
		and String(out_a[2].message.t) == "events", "alpha 重连帧序 welcome→snapshot→events")
	check(int(out_a[2].message.events.size()) >= 1 and int(out_a[2].message.events[0].seq) == 2
		and StringName(out_a[2].message.events[0].kind) == &"item_sold", "alpha 重连补发缺失事件 item_sold(seq=2)")
	check(session2.is_operator_online(&"alpha") and StringName(session2.operators[&"alpha"].control_mode) == &"player"
		and StringName(port2.ships[&"alpha_ship"].control) == &"player", "alpha 重连恢复在线与控制 player")
	var before_version := int(port2.ships[&"alpha_ship"].order_version)
	var before_events := int(session2.event_seq)
	var before_x := float(port2.ships[&"alpha_ship"].x)
	var dup_a: Dictionary = session2.receive_command("pa_new", {"t": "cmd", "v": Protocol.VERSION, "seq": 1,
		"kind": &"move_ship", "target_version": 1,
		"payload": {"ship_id": &"alpha_ship", "well_id": &"well_b", "x": 999.0, "y": 999.0}, "command_id": "move-1"})
	check(bool(dup_a.get("duplicate", false)) and int(dup_a.get("duplicate_original_seq", 0)) == 1
		and bool(dup_a.get("ok", false)) and int(dup_a.get("result", {}).get("order_version", 0)) == 2,
		"重启后重复指令（同 seq）返回原回执 duplicate 且保留原结果")
	check(int(port2.ships[&"alpha_ship"].order_version) == before_version and int(session2.event_seq) == before_events
		and is_equal_approx(float(port2.ships[&"alpha_ship"].x), before_x),
		"重复指令未重新应用（版本/事件/坐标不变）")
	var dup_id: Dictionary = session2.receive_command("pa_new", {"t": "cmd", "v": Protocol.VERSION, "seq": 7,
		"kind": &"move_ship", "target_version": 1,
		"payload": {"ship_id": &"alpha_ship", "well_id": &"well_b"}, "command_id": "move-1"})
	check(bool(dup_id.get("duplicate", false)) and int(dup_id.get("duplicate_original_seq", 0)) == 1
		and int(dup_id.get("seq", 0)) == 7, "重启后同 command_id 换 seq 重发仍返回原回执")
	# beta 重连（last_event_seq=0 → full）后，下一 tick 提交保存的未提交命令
	var reconnect_b: Dictionary = session2.bind_peer("pb_new", {"t": "hello", "v": Protocol.VERSION,
		"operator": "beta", "token": _beta_token, "last_event_seq": 0, "client": "check_b2"})
	check(bool(reconnect_b.get("ok", false)) and bool(reconnect_b.get("resume", false))
		and String(reconnect_b.get("resync", "")) == "full", "beta 重连 last_event_seq=0 走全量快照")
	session2.take_outbox()
	var stock_before := int(port2.items[&"queued_item"].stock)
	var retry: Dictionary = session2.receive_command("pb_new", {"kind": &"buy_item", "seq": 3, "target_version": 1, "command_id": "queued-buy"})
	check(retry.get("pending", false) and retry.duplicate_original_seq == 2 and session2.queued_count() == 2,
		"恢复后首次 tick 前换序号重试，仍由原排队命令执行一次")
	var report: Dictionary = session2.advance_tick(int(session2.tick) + 1)
	check(session2.queued_count() == 0, "重启后未提交队列在下一 tick 提交完成")
	check(int(port2.items[&"queued_item"].stock) == stock_before - 1, "保存的未提交购买命令只执行一次（库存 2→1）")
	var queued_receipt: Dictionary = session2.receipts.get(&"beta", {}).get(2, {})
	check(bool(queued_receipt.get("ok", false)) and String(queued_receipt.get("code", "")) == "ok",
		"保存的未提交命令生成回执（beta seq2 ok）")
	check(int(port2.ships[&"alpha_ship"].last_input_tick) == int(session2.tick),
		"保存的未提交 ShipCommand 在重连后按 tick 应用")
	var out_after: Array = session2.take_outbox()
	var saw_ship_ack := false
	for row in out_after:
		if String(row.message.get("t", "")) == "ship_ack" and int(row.message.get("seq", 0)) == 1:
			saw_ship_ack = bool(row.message.get("ok", false))
	check(saw_ship_ack, "保存的未提交 ShipCommand 返回 ship_ack ok")
	var dup_queued: Dictionary = session2.receive_command("pb_new", {"t": "cmd", "v": Protocol.VERSION, "seq": 2,
		"kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"queued_item", "qty": 1},
		"command_id": "queued-buy"})
	check(bool(dup_queued.get("duplicate", false)) and bool(dup_queued.get("ok", false))
		and int(dup_queued.get("duplicate_original_seq", 0)) == 2 and int(port2.items[&"queued_item"].stock) == stock_before - 1,
		"已提交的未提交命令重发返回原回执且不重复扣库存")

func _no_secret(value: Variant, secret: String) -> bool:
	if secret.is_empty():
		return true
	match typeof(value):
		TYPE_STRING, TYPE_STRING_NAME:
			return not String(value).contains(secret)
		TYPE_DICTIONARY:
			for key in (value as Dictionary):
				if not _no_secret(key, secret) or not _no_secret((value as Dictionary)[key], secret):
					return false
			return true
		TYPE_ARRAY:
			for item in (value as Array):
				if not _no_secret(item, secret):
					return false
			return true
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
# 2) 当前格式存档接线（RpgSaveStore / RpgSaveValidation）

func _test_save_store_wiring() -> void:
	var s := UniverseState.create_new()
	var snap: Dictionary = RpgSaveStore.snapshot(s)
	check(bool(snap.get("ok", false)) and snap.data.has("host_session"), "当前格式快照包含 host_session 槽位")
	var inactive: Dictionary = snap.data.host_session
	check(not bool(inactive.active) and (inactive.data as Dictionary).is_empty(), "单机/未开房快照房主会话未激活且数据为空")
	check(bool(RpgSaveStore.from_snapshot(snap.data).ok), "未激活房主会话快照可正常读回")
	var missing: Dictionary = snap.data.duplicate(true)
	missing.erase("host_session")
	check(not bool(RpgSaveStore.from_snapshot(missing).ok), "当前格式缺少 host_session 被拒绝（不做旧档迁移）")
	var bad_blob: Dictionary = snap.data.duplicate(true)
	bad_blob["host_session"] = {"version": 1, "active": true, "data": {"version": 1}}
	check(not bool(RpgSaveStore.from_snapshot(bad_blob).ok), "损坏的房主会话快照在存档读档时被拒绝")
	var bad_type: Dictionary = snap.data.duplicate(true)
	bad_type["host_session"] = "not-a-dict"
	check(not bool(RpgSaveStore.from_snapshot(bad_type).ok), "类型错误的房主会话快照被拒绝")
	# 将上面导出的真实内存房主快照接入 UniverseState 存档，验证往返与凭据剥离
	check(bool(s.host_session.restore(s, {"version": 1, "active": true, "data": _mem_snapshot})), "有效房主会话快照可写入世界状态槽位")
	var active_snap: Dictionary = RpgSaveStore.snapshot(s)
	check(bool(active_snap.get("ok", false)) and bool(active_snap.data.host_session.active), "含激活房主会话的世界快照生成成功")
	check(_no_secret(active_snap.data, _alpha_token) and _no_secret(active_snap.data, _beta_token),
		"普通世界存档不包含任何房主会话凭据")
	check(bool(RpgSaveStore.write(s, SAVE_PATH).ok), "含房主会话快照的当前格式存档写入并回读成功")
	var file := FileAccess.open(SAVE_PATH, FileAccess.READ)
	var bytes: PackedByteArray = file.get_buffer(file.get_length()) if file != null else PackedByteArray()
	check(bytes.size() > 0 and not _bytes_contain(bytes, _alpha_token) and not _bytes_contain(bytes, _beta_token),
		"落盘字节中不出现房主会话令牌明文")
	var read_back: Dictionary = RpgSaveStore.read(SAVE_PATH)
	check(bool(read_back.get("ok", false)), "含房主会话快照的存档可读回")
	if bool(read_back.get("ok", false)):
		var loaded: UniverseState = read_back.state
		check(loaded.host_session != null and bool(loaded.host_session.active), "读档恢复激活的房主会话快照")
		check(int(loaded.host_session.data.session.tick) == 3 and int(loaded.host_session.data.session.event_seq) == int(_mem_snapshot.session.event_seq)
			and (loaded.host_session.data.session.queue as Array).size() == 2,
			"读档恢复房主会话未提交队列/事件序号/回执去重状态")
		check(StringName(loaded.host_session.data.port.data.operators[&"alpha"].well) == &"well_b",
			"读档恢复跨井占有（alpha→well_b）")
	# 篡改/夹带凭据的快照在存档读档与一致性校验中均被拒绝
	var forged_data: Dictionary = _mem_snapshot.duplicate(true)
	forged_data.session.operators[&"alpha"]["token"] = "leak"
	forged_data.port.data.ships[&"alpha_ship"].last_input["token"] = "leak"
	var forged_state := UniverseState.create_new()
	check(not bool(forged_state.host_session.restore(forged_state, {"version": 1, "active": true, "data": forged_data})),
		"夹带凭据字段的房主会话快照不能进入世界状态")
	# 伪造绕过 restore 直接赋值后，存档快照与一致性校验都应拒绝
	var tampered := UniverseState.create_new()
	tampered.host_session.active = true
	tampered.host_session.data = forged_data
	check(not bool(RpgSaveStore.snapshot(tampered).ok), "一致性校验拒绝夹带凭据的房主会话快照写档")
	check(RpgSaveValidation.check(tampered) == "房主会话快照", "RpgSaveValidation 校验房主会话快照")
	var probe := HostProbe.new()
	probe.payload = _mem_snapshot
	s.host_session.bind_runtime(probe)
	check(RpgSaveStore.snapshot(s).ok and probe.calls == 1, "写档只导出一次房主快照")
	probe.payload = forged_data
	check(not RpgSaveStore.snapshot(s).ok and probe.calls == 2, "导出无效时拒绝写档，不回退到上次缓存")
	check(not s.host_session.restore(s, {}) and s.host_session.snapshot().is_empty() and probe.calls == 3,
		"拒绝损坏数据不解除当前房主绑定")
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))

func _bytes_contain(bytes: PackedByteArray, text: String) -> bool:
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

# ---------------------------------------------------------------------------
# 3) 真实房主运行时重启/重连（占位，后续补齐）

func _test_real_host_restart() -> bool:
	RpgSession.set_process(false)
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 60:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null and ground._player != null,
		"真实入口：新局直接进井（GravityWellGround/前景宿主/玩家舰就绪）")
	if ground == null or ground._battle_host == null or ground._player == null:
		return false
	_s = RpgSession.state
	check(_s != null and _s.current_well_id == &"qiming_hub", "真实房主权威世界为 UniverseState（qiming_hub）")
	_s.governance.governments[&"qiming_civil"].leader = &"player"
	_s.military.qiming_guard.commander = &"guest"
	_s.military.shield_escort.commander = &"guest"
	await process_frame
	var port_a := _free_port()
	var host_res: Dictionary = RpgSession.host_net_room({"port": port_a, "room_name": "host_save_room",
		"operators": {"guest": {"token": _guest_token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 1.0})
	check(bool(host_res.get("ok", false)) and bool(host_res.get("mode", "") == "host") and not bool(host_res.get("restored", true)),
		"新局开房成功（非恢复，restored=false）")
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host(), "真实房主运行时处于 host 模式")
	if _runtime == null or not _runtime.is_host():
		return false
	_runtime.set_process(false)
	var session: Variant = _runtime.session
	var base_next := int(_s.defense.orders.next_id)
	# 真实 ENet 客户端（来宾）加入
	_client = ClientScript.new()
	_client.name = "HostSaveCheckClient"
	root.add_child(_client)
	_client.set_process(false)
	var conn: Dictionary = _client.connect_to("127.0.0.1", port_a, "guest", _guest_token,
		{"auto_poll": false, "client": "host_save_check"})
	check(bool(conn.get("ok", false)), "来宾客户端连接本机回环 ENet 端口")
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and not _client.snapshot.is_empty()):
		_poll_only(1)
	check(_client.is_ready() and StringName(_client.welcome.get("operator", &"")) == &"guest"
		and String(_client.welcome.get("resync", "")) == "full", "来宾首次握手成功（resync=full）")
	# 1) 已提交真实军令（产生回执、事件、真实防务版本推进）
	var segs_c := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600}]
	var cmd1: Dictionary = _client.send_command(&"military_order",
		{"org": &"qiming_guard", "segments": segs_c, "options": {"title": "save check order 1"}},
		base_next, {"command_id": "real-save-order-1"})
	check(bool(cmd1.get("ok", false)) and int(cmd1.get("seq", 0)) == 1, "来宾发送真实军令（seq=1，目标版本 %d）" % base_next)
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000 and _client.receipt_for(1).is_empty():
		_pump(1)
	var receipt1: Dictionary = _client.receipt_for(1)
	check(bool(receipt1.get("ok", false)) and int(receipt1.get("result", {}).get("order_id", 0)) == base_next,
		"真实军令提交成功并收到回执（order_id=#%d）" % base_next)
	check(int(_s.defense.orders.next_id) == base_next + 1 and int(_s.defense.ships[&"qiming_guard_c"].order_id) == base_next,
		"真实防务军令簿与卫队 C 舰预留生效（next_id=%d）" % (base_next + 1))
	var saved_order_id := base_next
	var saved_event_seq := int(session.event_seq)
	var guest_cursor_before := int(_client.last_event_seq)
	# 确保状态与权威会话处于同一 tick，再投递“未提交命令”（仅 poll，不推进世界/会话 tick）
	var abs_tick := int(_s.absolute_tick())
	while int(session.tick) < abs_tick:
		_runtime._process(0.0)
		_poll_only(1)
		abs_tick = int(_s.absolute_tick())
	var next_version := int(_s.defense.orders.next_id)
	var segs_b := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"shield_escort_c"], "duration_ticks": 300}]
	var cmd2: Dictionary = _client.send_command(&"military_order",
		{"org": &"shield_escort", "segments": segs_b, "options": {"title": "save check queued order 2"}},
		next_version, {"command_id": "real-save-queued-2"})
	check(bool(cmd2.get("ok", false)) and int(cmd2.get("seq", 0)) == 2, "来宾发送第二条军令（seq=2，尚未提交）")
	# 仅轮询传输层让权威会话收包入队，不调用 advance_tick / 不推进世界时钟
	for i in 40:
		_runtime.server.poll_now()
		_runtime._drain_local_outbox()
		_client.poll()
		if int(session.queued_count()) >= 1:
			break
		OS.delay_msec(2)
	check(int(session.queued_count()) == 1, "保存前权威会话队列含未提交命令（queued_count=1）")
	check(int(_s.defense.orders.next_id) == next_version, "未提交命令尚未改动真实防务军令簿")
	# 再记录一个客户端尚未收到的事件，验证重启重连“先快照后补事件”
	var marker_ev: Dictionary = session.record_event(&"save_marker", &"qiming_hub", {"marker": 1})
	var marker_seq := int(marker_ev.seq)
	check(marker_seq == int(session.event_seq) and marker_seq > guest_cursor_before,
		"保存前生成客户端尚未收到的事件 save_marker(seq=%d)" % marker_seq)
	# 2) 当前格式世界存档（房主会话快照随普通存档保存，不含凭据）
	var snap: Dictionary = RpgSaveStore.snapshot(_s)
	check(bool(snap.get("ok", false)) and snap.data.has("host_session"), "真实房主会话生成当前格式存档快照")
	var hs_blob: Dictionary = snap.data.host_session
	check(bool(hs_blob.get("active", false)), "存档中的房主会话槽位处于激活状态")
	var hs_data: Dictionary = hs_blob.data
	check(int(hs_data.session.tick) == int(session.tick) and int(hs_data.session.event_seq) == marker_seq
		and (hs_data.session.queue as Array).size() == 1, "存档保存 tick/事件序号/未提交命令")
	check(hs_data.session.receipts.has(&"guest") and hs_data.session.receipts[&"guest"].has(1),
		"存档保存来宾回执去重表（guest seq1）")
	check(hs_data.session.operators.has(&"guest") and StringName(hs_data.session.operators[&"guest"].well) == &"qiming_hub"
		and StringName(hs_data.session.operators[&"guest"].ship) == &"guest_ship",
		"存档保存操作者位置/舰船占用（guest→qiming_hub/guest_ship）")
	check(hs_data.port.kind == "session" and hs_data.port.data.defense.operators.has(&"guest")
		and StringName(hs_data.port.data.defense.ship_owner[&"guest_ship"]) == &"guest",
		"存档保存真实会话端口操作者/舰船占有映射")
	check(_no_secret(snap.data, _guest_token) and _no_secret(snap.data, String(_runtime.room_tokens[&"player"]))
		and not _has_key(snap.data, "token") and not _has_key(snap.data, "operator_tokens"),
		"真实世界存档快照不包含来宾/房主令牌与凭据字段")
	check(bool(RpgSaveStore.write(_s, SAVE_PATH).ok), "真实房主会话写入当前格式存档文件并回读校验通过")
	var file := FileAccess.open(SAVE_PATH, FileAccess.READ)
	var bytes: PackedByteArray = file.get_buffer(file.get_length()) if file != null else PackedByteArray()
	check(bytes.size() > 0 and not _bytes_contain(bytes, _guest_token)
		and not _bytes_contain(bytes, String(_runtime.room_tokens[&"player"])),
		"真实存档落盘字节不包含任何房间令牌明文")
	# 3) 房主停服/重启：先恢复权威世界，再由 host_net_room 恢复权威会话状态，再允许来宾重连
	_client.hard_disconnect()
	RpgSession.leave_net_room("host_restart")
	check(RpgSession.net_mode() == &"off", "模拟房主停服退出房间")
	var loaded: Dictionary = RpgSession.continue_saved_game(SAVE_PATH)
	check(bool(loaded.get("ok", false)), "读档进入新的权威世界（先恢复 UniverseState/防务/世界运行时）")
	var ground2: GravityWellGround = null
	for i in 80:
		await process_frame
		ground2 = current_scene as GravityWellGround
		if ground2 != null and is_instance_valid(ground2) and ground2._battle_host != null and ground2._player != null:
			break
	check(ground2 != null and ground2._battle_host != null and ground2._player != null, "读档后真实重力井/前景宿主/玩家舰就绪")
	if ground2 == null or ground2._battle_host == null:
		return false
	_s = RpgSession.state
	check(_s != null and _s.host_session != null and bool(_s.host_session.active)
		and int(_s.host_session.data.session.event_seq) == marker_seq
		and (_s.host_session.data.session.queue as Array).size() == 1,
		"读档先恢复权威世界，并带回激活的房主会话快照（队列/事件序号保留）")
	check(int(_s.defense.orders.next_id) == next_version and int(_s.defense.ships[&"qiming_guard_c"].order_id) == saved_order_id,
		"读档恢复真实防务军令簿与已预留卫队舰（next_id=%d）" % next_version)
	RpgSession.set_process(false)
	_runtime = RpgSession.net_runtime_or_null()
	if _runtime == null:
		_runtime = RpgSession.net_runtime()
	_runtime.set_process(false)
	var port_b := _free_port()
	var restored_res: Dictionary = RpgSession.host_net_room({"port": port_b, "room_name": "host_save_room",
		"operators": {"guest": {"token": _guest_token, "well": &"qiming_hub"}}, "offline_damage_per_tick": 1.0})
	check(bool(restored_res.get("ok", false)) and bool(restored_res.get("restored", false)),
		"重启后 host_net_room 恢复房主会话（restored=true）")
	_runtime = RpgSession.net_runtime_or_null()
	check(_runtime != null and _runtime.is_host() and int(restored_res.get("queued_commands", -1)) == 1
		and int(restored_res.get("event_seq", -1)) == marker_seq,
		"重启后权威会话恢复未提交队列与事件序号（queued=1, event_seq=%d）" % marker_seq)
	_runtime.set_process(false)
	session = _runtime.session
	check(int(session.tick) == int(_s.host_session.data.session.tick) or int(session.tick) == int(_s.absolute_tick()),
		"重启后会话 tick 对齐权威世界 tick（%d）" % int(session.tick))
	check(session.receipts.has(&"guest") and session.receipts[&"guest"].has(1)
		and bool(session.receipts[&"guest"][1].ok), "重启后回执去重表恢复（guest seq1）")
	check(session.command_ids.has(&"guest") and int(session.command_ids[&"guest"].get("real-save-order-1", 0)) == 1
		and int(session.command_ids[&"guest"].get("real-save-queued-2", 0)) == 2,
		"重启后 command_id 幂等映射恢复")
	check(not session.is_operator_online(&"guest") and StringName(session.operators[&"guest"].well) == &"qiming_hub"
		and StringName(session.operators[&"guest"].ship) == &"guest_ship",
		"重启后操作者初始离线且位置/舰船占用保留")
	check(_runtime.port_obj._ship_owner.get(&"guest_ship", &"") == &"guest"
		and (_runtime.port_obj.operators[&"guest"].ships as Array).has(&"guest_ship"),
		"重启后真实会话端口跨井占有/舰船归属恢复（guest_ship→guest）")
	check(int(_s.defense.orders.next_id) == next_version, "重启恢复权威状态阶段未提前执行未提交命令")
	# 4) 来宾重连：先快照，再补发保存前未收到的事件；恢复在线与控制；重复指令只返原回执
	_client.port = port_b
	var rec: Dictionary = _client.reconnect({"auto_poll": false})
	check(bool(rec.get("ok", false)), "来宾客户端向重启后的房主发起重连")
	deadline = Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not (_client.is_ready() and bool(_client.welcome.get("resume", false))
		and String(_client.welcome.get("resync", "")) == "events"):
		_poll_only(1)
	check(_client.is_ready() and bool(_client.welcome.get("resume", false))
		and String(_client.welcome.get("resync", "")) == "events", "重启后重连 welcome resume=true/resync=events")
	var saw_marker := false
	for ev in _client.event_log:
		if int(ev.get("seq", 0)) == marker_seq and StringName(ev.get("kind", &"")) == &"save_marker":
			saw_marker = true
	check(saw_marker and int(_client.stats.replays) >= 1, "重连先收快照再补发缺失事件 save_marker(seq=%d)" % marker_seq)
	var rec_row: Dictionary = _client.snapshot_ship(&"guest_ship")
	check(not rec_row.is_empty() and StringName(rec_row.get("operator", &"")) == &"guest"
		and bool(rec_row.get("online", false)) and bool(rec_row.get("viewer_controls", false))
		and StringName(rec_row.get("control", &"")) == &"player",
		"重启重连恢复 guest_ship 真实实体在线/控制/可操作")
	# 重复已提交指令：同 seq 重发只返回原回执，不新增军令/事件/版本
	var events_before_dup := int(session.event_seq)
	var next_before_dup := int(_s.defense.orders.next_id)
	var dup_send: Dictionary = _client.send_command(&"military_order",
		{"org": &"qiming_guard", "segments": segs_c, "options": {"title": "save check order 1"}},
		base_next, {"seq": 1, "command_id": "real-save-order-1"})
	check(bool(dup_send.get("ok", false)), "重启后重复指令发送成功")
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 3000:
		_poll_only(1)
		var rr: Dictionary = _client.receipt_for(1)
		if bool(rr.get("duplicate", false)):
			break
	var dup_receipt: Dictionary = _client.receipt_for(1)
	check(bool(dup_receipt.get("duplicate", false)) and int(dup_receipt.get("duplicate_original_seq", 0)) == 1
		and bool(dup_receipt.get("ok", false)) and int(dup_receipt.get("result", {}).get("order_id", 0)) == saved_order_id,
		"重启后重复指令只返回原回执（duplicate=true, 原 order_id=#%d）" % saved_order_id)
	check(int(_s.defense.orders.next_id) == next_before_dup and int(session.event_seq) == events_before_dup,
		"重启后重复指令未新增军令/事件")
	# 5) 保存的未提交命令在重连后下一权威 tick 提交，且之后重复重发仍返回原回执
	var queued_before := int(session.queued_count())
	check(queued_before == 1, "重连后未提交队列仍等待提交（queued_count=1）")
	var abs_before := int(_s.absolute_tick())
	for i in 10:
		_s.advance_time(1.0 / 60.0)
		_runtime._process(0.0)
		_poll_only(1)
		if int(_s.absolute_tick()) > abs_before:
			break
	deadline = Time.get_ticks_msec() + 4000
	var rec2: Dictionary = {}
	while Time.get_ticks_msec() < deadline:
		_poll_only(1)
		rec2 = _client.receipt_for(2)
		if not rec2.is_empty() and not bool(rec2.get("pending", false)):
			break
	check(int(session.queued_count()) == 0, "重启后保存的未提交命令在下一 tick 提交完成")
	check(bool(rec2.get("ok", false)) and StringName(rec2.get("operator", &"")) == &"guest"
		and int(rec2.get("result", {}).get("order_id", 0)) == next_version,
		"保存的未提交军令提交成功并生成回执（order_id=#%d）" % next_version)
	check(int(_s.defense.orders.next_id) == next_version + 1 and int(_s.defense.ships[&"shield_escort_c"].order_id) == next_version,
		"真实防务军令簿推进到 %d 并预留护航队 C 舰" % (next_version + 1))
	var next_after_commit := int(_s.defense.orders.next_id)
	var dup2: Dictionary = _client.send_command(&"military_order",
		{"org": &"shield_escort", "segments": segs_b, "options": {"title": "save check queued order 2"}},
		next_version, {"seq": 2, "command_id": "real-save-queued-2"})
	check(bool(dup2.get("ok", false)), "重发已提交的保存命令")
	deadline = Time.get_ticks_msec() + 3000
	var rec2_dup: Dictionary = {}
	while Time.get_ticks_msec() < deadline:
		_poll_only(1)
		rec2_dup = _client.receipt_for(2)
		if bool(rec2_dup.get("duplicate", false)):
			break
	check(bool(rec2_dup.get("duplicate", false)) and int(rec2_dup.get("duplicate_original_seq", 0)) == 2
		and int(rec2_dup.get("result", {}).get("order_id", 0)) == next_version
		and int(_s.defense.orders.next_id) == next_after_commit,
		"已提交的保存命令重发返回原回执且不重复新增军令")
	# 清理
	if _client != null and is_instance_valid(_client):
		_client.close()
		_client.queue_free()
		_client = null
	RpgSession.leave_net_room("check_done")
	await process_frame
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	return true

func _free_port() -> int:
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var p := udp.get_local_port() if err == OK else 0
	udp.close()
	return p if p > 0 else 43210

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

func _poll_only(frames: int = 1) -> void:
	for i in frames:
		if _runtime != null and is_instance_valid(_runtime):
			_runtime._process(0.0)
		if _client != null and is_instance_valid(_client):
			_client.poll()
		OS.delay_msec(3)
