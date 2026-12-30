class_name RpgAuthoritySession
extends RefCounted

## RPG 权威会话核心（独立模块，不依赖 UniverseState / WorldRuntime / 战斗宿主与 SceneTree）：
## - 服务端从 peer 绑定操作者（hello/token/重连接管），所有命令操作者只取绑定结果，忽略客户端自报身份；
## - 业务命令校验：peer 绑定、权限、序号单调、命令 ID/序号幂等去重、目标版本、资源/冲突原子提交；
## - ShipCommand 输入校验：仅本人舰、独立序号流、按 tick 排序应用；
## - 按接收 tick 与稳定顺序（tick, operator, seq）提交：同 tick 抢同一舰/最后一件货仅一份成功，另一份收到拒绝与当前状态；
## - 按井快照（仅操作者当前井，附 online/control/viewer_controls）、可靠事件流（按井或 targets 过滤）、
## - 断线留船（标记离线 + 托管控制，不删除实体，照常受击）与重连（快照优先 + 缺失事件回放/缺口全量重同步）。
const PortBase := preload("res://scripts/net/rpg_authority_port.gd")
const MemoryPort := preload("res://scripts/net/rpg_memory_authority_port.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")
const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")

const VERSION := 1
const DEFAULT_OPTIONS := {
	"max_operators": 8,
	"allow_new_operators": true,
	"operator_tokens": {},
	"require_token": false,
	"allow_takeover": true,
	"snapshot_interval": 6,
	"max_events": 1024,
	"max_receipts": 128,
}

var port: Variant = null
var options: Dictionary = {}
var tick: int = 0
## operator -> {operator, token, online, peer, well, ship, control_mode, permissions?, online_since_tick, disconnected_tick, connected_count}
var operators: Dictionary = {}
## peer_key(String) -> operator
var peers: Dictionary = {}
var peer_info: Dictionary = {}
var peer_by_operator: Dictionary = {}
## operator -> {seq(int): receipt}; 幂等重试返回原始回执
var receipts: Dictionary = {}
## operator -> {command_id(String): seq(int)}
var command_ids: Dictionary = {}
var last_seq: Dictionary = {}
var last_ship_seq: Dictionary = {}
var queue: Array[Dictionary] = []
var events: Array[Dictionary] = []
var event_seq: int = 0
var oldest_event_seq: int = 1
var outbox: Array[Dictionary] = []
var recv_order: int = 0
var snapshot_serial: int = 0
var subscribed_well: Dictionary = {}
var last_snapshot_tick: Dictionary = {}
var stats: Dictionary = {
	"joins": 0, "reconnects": 0, "takeovers": 0, "disconnects": 0, "rejected_binds": 0,
	"commands_received": 0, "commands_applied": 0, "commands_rejected": 0, "duplicates": 0,
	"stale_sequences": 0, "forbidden": 0, "version_conflicts": 0, "conflicts": 0, "spoofed_operator": 0,
	"ship_inputs_received": 0, "ship_inputs_applied": 0, "ship_inputs_rejected": 0, "stale_ship_inputs": 0,
	"snapshots_sent": 0, "events_recorded": 0, "events_sent": 0, "malformed": 0, "ticks": 0,
	"peak_online": 0,
}
var _dirty_wells: Dictionary = {}
var _step_events: Dictionary = {}
var last_error: String = ""

func setup(p_port: Variant = null, p_options: Dictionary = {}) -> void:
	last_error = ""
	port = p_port if p_port != null else MemoryPort.new()
	options = DEFAULT_OPTIONS.duplicate(true)
	for key in p_options:
		options[key] = p_options[key]
	tick = 0
	operators.clear()
	peers.clear()
	peer_info.clear()
	peer_by_operator.clear()
	receipts.clear()
	command_ids.clear()
	last_seq.clear()
	last_ship_seq.clear()
	queue.clear()
	events.clear()
	event_seq = 0
	oldest_event_seq = 1
	outbox.clear()
	recv_order = 0
	snapshot_serial = 0
	subscribed_well.clear()
	last_snapshot_tick.clear()
	_dirty_wells.clear()
	_step_events.clear()
	for key in stats.keys():
		stats[key] = 0

# ---------------------------------------------------------------------------
# 房主会话快照导出/导入（与 RpgHostSessionSnapshot / RpgNetRuntime 对齐）

## 导出权威会话的纯数据状态：未提交命令、回执去重表、序号、事件环与操作者位置/控制；
## 不包含任何令牌/凭据或连接 peer 键（凭据由重开房间时重新配置）。
func export_state() -> Dictionary:
	var opt_copy := {}
	for key in HostSnapshot.OPTION_KEYS:
		if options.has(key):
			opt_copy[key] = _plain_copy(options[key])
	var op_rows := {}
	var op_ids: Array = operators.keys()
	op_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for op_key in op_ids:
		var op: Dictionary = operators[op_key]
		var op_id := StringName(String(op_key))
		op_rows[op_id] = {
			"operator": op_id,
			"online": bool(op.get("online", false)),
			"well": StringName(String(op.get("well", &""))),
			"ship": StringName(String(op.get("ship", &""))),
			"control_mode": StringName(String(op.get("control_mode", &"player"))),
			"online_since_tick": int(op.get("online_since_tick", 0)),
			"disconnected_tick": int(op.get("disconnected_tick", -1)),
			"connected_count": int(op.get("connected_count", 0)),
			"last_event_seq": int(op.get("last_event_seq", 0)),
			"last_seen_tick": int(op.get("last_seen_tick", 0)),
		}
	var receipt_rows := {}
	for op_key in receipts:
		var table: Dictionary = receipts[op_key]
		var row := {}
		for seq_key in table:
			var receipt: Dictionary = table[seq_key]
			row[int(seq_key)] = _plain_copy(receipt)
		receipt_rows[StringName(String(op_key))] = row
	var cmd_id_rows := {}
	for op_key in command_ids:
		var row := {}
		for cid in command_ids[op_key]:
			row[String(cid)] = int(command_ids[op_key][cid])
		cmd_id_rows[StringName(String(op_key))] = row
	var last_rows := {}
	for op_key in last_seq:
		last_rows[StringName(String(op_key))] = int(last_seq[op_key])
	var ship_seq_rows := {}
	for op_key in last_ship_seq:
		ship_seq_rows[StringName(String(op_key))] = int(last_ship_seq[op_key])
	var queue_rows: Array = []
	for item in queue:
		var row := {}
		if String(item.type) == "ship":
			row = {"type": "ship", "operator": StringName(String(item.operator)), "seq": int(item.seq),
				"ship": StringName(String(item.ship)), "input": _plain_copy(item.input),
				"recv_tick": int(item.recv_tick), "recv_order": int(item.recv_order)}
		else:
			row = {"type": "command", "operator": StringName(String(item.operator)), "seq": int(item.seq),
				"kind": StringName(String(item.kind)), "target_version": int(item.target_version),
				"payload": _plain_copy(item.payload), "command_id": String(item.get("command_id", "")),
				"recv_tick": int(item.recv_tick), "recv_order": int(item.recv_order)}
		queue_rows.append(row)
	var event_rows: Array = []
	for ev in events:
		var targets: Array = []
		for target in ev.get("targets", []):
			targets.append(StringName(String(target)))
		event_rows.append({"seq": int(ev.seq), "tick": int(ev.tick), "kind": StringName(String(ev.kind)),
			"well": StringName(String(ev.get("well", &""))), "payload": _plain_copy(ev.get("payload", {})),
			"targets": targets})
	return {"version": HostSnapshot.VERSION, "tick": tick, "options": opt_copy, "operators": op_rows,
		"receipts": receipt_rows, "command_ids": cmd_id_rows, "last_seq": last_rows,
		"last_ship_seq": ship_seq_rows, "queue": queue_rows, "events": event_rows,
		"event_seq": event_seq, "oldest_event_seq": oldest_event_seq, "recv_order": recv_order,
		"snapshot_serial": snapshot_serial}

## 导入权威会话状态（先由端口导入端口占用，再调用本方法）；成功返回 true，失败保留原状态并写入 last_error。
func import_state(data: Dictionary) -> bool:
	last_error = ""
	var err := HostSnapshot.validate_session(data)
	if not err.is_empty():
		last_error = err
		return false
	var tokens: Dictionary = {}
	if options.get("operator_tokens", null) is Dictionary:
		tokens = (options.operator_tokens as Dictionary).duplicate(true)
	var new_options: Dictionary = DEFAULT_OPTIONS.duplicate(true)
	var saved_options: Dictionary = data.options
	for key in saved_options:
		new_options[key] = _plain_copy(saved_options[key])
	new_options["operator_tokens"] = tokens
	var new_operators := {}
	for op_key in data.operators:
		var src: Dictionary = data.operators[op_key]
		var op_id := StringName(String(op_key))
		new_operators[op_id] = {
			"operator": op_id, "token": "", "online": false, "peer": "",
			"well": StringName(String(src.well)), "ship": StringName(String(src.ship)),
			"control_mode": StringName(String(src.control_mode)),
			"online_since_tick": int(src.online_since_tick),
			"disconnected_tick": int(src.disconnected_tick),
			"connected_count": int(src.connected_count),
			"last_event_seq": int(src.last_event_seq),
			"last_seen_tick": int(src.last_seen_tick),
		}
	var new_receipts := {}
	for op_key in data.receipts:
		var op_id := StringName(String(op_key))
		var table := {}
		for seq_key in data.receipts[op_key]:
			var receipt: Dictionary = (data.receipts[op_key][seq_key] as Dictionary).duplicate(true)
			receipt["operator"] = StringName(String(receipt.operator))
			receipt["kind"] = StringName(String(receipt.kind))
			table[int(seq_key)] = receipt
		new_receipts[op_id] = table
	var new_command_ids := {}
	for op_key in data.command_ids:
		var row := {}
		for cid in data.command_ids[op_key]:
			row[String(cid)] = int(data.command_ids[op_key][cid])
		new_command_ids[StringName(String(op_key))] = row
	var new_last := {}
	for op_key in data.last_seq:
		new_last[StringName(String(op_key))] = int(data.last_seq[op_key])
	var new_ship_seq := {}
	for op_key in data.last_ship_seq:
		new_ship_seq[StringName(String(op_key))] = int(data.last_ship_seq[op_key])
	var new_queue: Array[Dictionary] = []
	for item in data.queue:
		var q: Dictionary = (item as Dictionary).duplicate(true)
		q["operator"] = StringName(String(q.operator))
		if String(q.type) == "ship":
			q["ship"] = StringName(String(q.ship))
			q["input"] = _plain_copy(q.input)
		else:
			q["kind"] = StringName(String(q.kind))
			q["payload"] = _plain_copy(q.payload)
		q["peer"] = ""
		q["restored"] = true
		new_queue.append(q)
	var new_events: Array[Dictionary] = []
	for ev in data.events:
		var e: Dictionary = ev
		var targets: Array = []
		for target in e.targets:
			targets.append(StringName(String(target)))
		new_events.append({"seq": int(e.seq), "tick": int(e.tick), "kind": StringName(String(e.kind)),
			"well": StringName(String(e.well)), "payload": _plain_copy(e.payload), "targets": targets})
	# 切换到导入状态；连接/临时调度全部清空（旧 peer 不再有效，重连重新绑定）。
	options = new_options
	tick = int(data.tick)
	operators = new_operators
	receipts = new_receipts
	command_ids = new_command_ids
	last_seq = new_last
	last_ship_seq = new_ship_seq
	queue = new_queue
	events = new_events
	event_seq = int(data.event_seq)
	oldest_event_seq = int(data.oldest_event_seq)
	recv_order = int(data.recv_order)
	snapshot_serial = int(data.snapshot_serial)
	peers.clear()
	peer_info.clear()
	peer_by_operator.clear()
	outbox.clear()
	subscribed_well.clear()
	last_snapshot_tick.clear()
	_dirty_wells.clear()
	_step_events.clear()
	_in_step = false
	# 重启后所有旧连接失效：保存时在线的操作者先离线，舰船由端口进入托管（房主本地与来宾重连时再恢复在线控制）。
	if port != null and port.has_method("on_operator_offline"):
		var restored_ids: Array = operators.keys()
		restored_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for op_id in restored_ids:
			var was_online := bool((data.operators as Dictionary).get(op_id, {}).get("online", false)) \
				if (data.operators as Dictionary).has(op_id) else false
			if not was_online:
				if (data.operators as Dictionary).has(String(op_id)):
					was_online = bool((data.operators as Dictionary)[String(op_id)].get("online", false))
			if not was_online:
				continue
			var hook: Variant = port.on_operator_offline(StringName(op_id), &"host_restart", self)
			if hook is Dictionary and hook.has("control"):
				operators[op_id]["control_mode"] = StringName(hook.control)
	return true

func snapshot_state() -> Dictionary:
	return export_state()

func restore_state(data: Dictionary) -> bool:
	return import_state(data)

func export_host_state() -> Dictionary:
	return export_state()

func import_host_state(data: Dictionary) -> bool:
	return import_state(data)

func snapshot() -> Dictionary:
	return export_state()

func _plain_copy(value: Variant) -> Variant:
	match typeof(value):
		TYPE_DICTIONARY:
			var src: Dictionary = value
			var out := {}
			for key in src:
				out[key] = _plain_copy(src[key])
			return out
		TYPE_ARRAY:
			var out: Array = []
			for item in value:
				out.append(_plain_copy(item))
			return out
	return value

# ---------------------------------------------------------------------------
# 查询辅助

## 将权威会话时钟对齐到宿主已有唯一时钟（开房/读档后会话从当前绝对 tick 继续，不补跑历史步）。
func align_tick(target_tick: int) -> void:
	tick = maxi(tick, target_tick)

func is_operator_online(operator: StringName) -> bool:
	if not operators.has(operator):
		return false
	return bool(operators[operator].get("online", false))

## 该操作者是否在本会话中曾经上线（用于区分“新局尚未加入”与“上线后断线留船托管”）。
func operator_was_online(operator: StringName) -> bool:
	if not operators.has(operator):
		return false
	return int(operators[operator].get("connected_count", 0)) > 0

func operator_record(operator: StringName) -> Dictionary:
	return operators.get(operator, {}).duplicate(true) if operators.has(operator) else {}

func peer_of(operator: StringName) -> String:
	return String(peer_by_operator.get(operator, ""))

func operator_of_peer(peer_key: Variant) -> StringName:
	return StringName(peers.get(String(peer_key), &""))

func queued_count() -> int:
	return queue.size()

func receipts_for(operator: StringName) -> Dictionary:
	return receipts.get(operator, {})

func event_count() -> int:
	return events.size()

func take_outbox() -> Array:
	var rows: Array = outbox.duplicate()
	outbox.clear()
	return rows

func _emit(peer_key: String, message: Dictionary, close_after: bool = false) -> void:
	if peer_key.is_empty():
		return
	var row := {"to": peer_key, "message": message}
	if close_after:
		row["close"] = true
	outbox.append(row)

func _error(peer_key: String, code: String, reason: String, seq: int = 0) -> void:
	_emit(peer_key, {"t": "error", "v": VERSION, "code": code, "reason": reason, "seq": seq})

# ---------------------------------------------------------------------------
# peer → 操作者绑定 / 重连 / 断线

## 处理连接握手：{t:"hello", operator, token?, last_event_seq?, client?}。
func bind_peer(peer_key: Variant, hello: Dictionary, remote: Dictionary = {}) -> Dictionary:
	var key := String(peer_key)
	if key.is_empty():
		return {"ok": false, "code": "bad_peer", "reason": "无效连接标识"}
	if peers.has(key):
		# 同一连接重复 hello：不重建状态，幂等重发 welcome + 快照（不视为新连接/重连）。
		var bound := StringName(peers[key])
		_emit(key, _welcome_message(bound, key, false, "full", 0))
		_send_snapshot(key, bound)
		return {"ok": true, "operator": bound, "peer": key, "resume": false, "resync": "full", "already_bound": true}
	var operator_raw := String(hello.get("operator", ""))
	if not Protocol.valid_operator_id(operator_raw):
		stats.rejected_binds = int(stats.rejected_binds) + 1
		_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "bad_operator", "reason": "操作者 ID 无效（仅小写字母/数字/下划线，1～24 字符）"})
		return {"ok": false, "code": "bad_operator", "reason": "操作者 ID 无效"}
	var operator_id := StringName(operator_raw)
	var token := String(hello.get("token", ""))
	if token.length() > Protocol.MAX_TOKEN_LEN:
		stats.rejected_binds = int(stats.rejected_binds) + 1
		_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "bad_token", "reason": "令牌过长（上限 %d 字符）" % Protocol.MAX_TOKEN_LEN})
		return {"ok": false, "code": "bad_token", "reason": "令牌过长"}
	var client_tag := String(hello.get("client", ""))
	if client_tag.length() > Protocol.MAX_CLIENT_LEN:
		stats.rejected_binds = int(stats.rejected_binds) + 1
		_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "bad_client", "reason": "客户端标识过长（上限 %d 字符）" % Protocol.MAX_CLIENT_LEN})
		return {"ok": false, "code": "bad_client", "reason": "客户端标识过长"}
	var last_event := maxi(0, int(hello.get("last_event_seq", 0)))
	var pre_tokens: Dictionary = options.get("operator_tokens", {})
	var pre_registered := pre_tokens.has(operator_id)
	var require_token := bool(options.get("require_token", false)) or pre_registered
	if require_token:
		if not pre_registered or String(pre_tokens.get(operator_id, "")) != token:
			stats.rejected_binds = int(stats.rejected_binds) + 1
			_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "auth_failed", "reason": "操作者令牌无效"})
			return {"ok": false, "code": "auth_failed", "reason": "操作者令牌无效"}
	var op: Dictionary = operators.get(operator_id, {})
	var resume := false
	var takeover := false
	var old_peer := ""
	if op.is_empty():
		# allow_new_operators=false：仅允许已预注册令牌表的操作者首次加入（require_token 已在上方校验令牌）。
		if not bool(options.get("allow_new_operators", true)) and not pre_registered:
			stats.rejected_binds = int(stats.rejected_binds) + 1
			_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "operator_unknown", "reason": "服务器未开放新操作者"})
			return {"ok": false, "code": "operator_unknown", "reason": "服务器未开放新操作者"}
		if operators.size() >= int(options.get("max_operators", 8)):
			stats.rejected_binds = int(stats.rejected_binds) + 1
			_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "server_full", "reason": "服务器已满"})
			return {"ok": false, "code": "server_full", "reason": "服务器已满"}
		op = {"operator": operator_id, "token": token, "online": true, "peer": key, "well": &"", "ship": &"",
			"control_mode": &"player", "online_since_tick": tick, "disconnected_tick": -1, "connected_count": 1,
			"last_event_seq": last_event, "last_seen_tick": tick}
		operators[operator_id] = op
	else:
		# 已有操作者：令牌校验（首绑时若带令牌则重连必须一致；预注册令牌始终校验）。
		# 从存档恢复的操作者不携带凭据（stored_token 为空），认证只由本次房间配置的预注册令牌表完成。
		var stored_token := String(op.get("token", ""))
		if not stored_token.is_empty() and stored_token != token:
			stats.rejected_binds = int(stats.rejected_binds) + 1
			_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "auth_failed", "reason": "操作者令牌不匹配"})
			return {"ok": false, "code": "auth_failed", "reason": "操作者令牌不匹配"}
		if bool(op.get("online", false)) and String(op.peer) != key:
			# 旧连接仍标记在线：按策略拒绝或由持有有效令牌的新连接接管（真重连常见：旧连接尚未超时）。
			if not bool(options.get("allow_takeover", true)):
				stats.rejected_binds = int(stats.rejected_binds) + 1
				_emit(key, {"t": "welcome", "v": VERSION, "ok": false, "code": "operator_online", "reason": "操作者已在另一连接在线"})
				return {"ok": false, "code": "operator_online", "reason": "操作者已在另一连接在线"}
			old_peer = String(op.peer)
			takeover = true
		resume = true
		op.online = true
		op.peer = key
		op.disconnected_tick = -1
		op.last_event_seq = last_event
		op.connected_count = int(op.get("connected_count", 1)) + 1
	# 接管旧连接：踢下线并丢弃其未提交命令（不触发离线托管，因为操作者仍在线）。
	if takeover and not old_peer.is_empty():
		peers.erase(old_peer)
		peer_info.erase(old_peer)
		_emit(old_peer, {"t": "kicked", "v": VERSION, "reason": "replaced_by_reconnect", "operator": operator_id}, true)
		_drop_queued_for_peer(old_peer)
		stats.takeovers = int(stats.takeovers) + 1
	# 绑定
	peers[key] = operator_id
	peer_by_operator[operator_id] = key
	peer_info[key] = {"connected_tick": tick, "remote": remote.duplicate(true), "operator": operator_id}
	if resume:
		stats.reconnects = int(stats.reconnects) + 1
	else:
		stats.joins = int(stats.joins) + 1
	var online_now := 0
	for other_id in operators:
		if bool(operators[other_id].get("online", false)):
			online_now += 1
	stats.peak_online = maxi(int(stats.get("peak_online", 0)), online_now)
	# 领域回调：恢复控制权；同步操作者位置/所驾舰。
	if port != null and port.has_method("on_operator_online"):
		var hook: Dictionary = port.on_operator_online(operator_id, resume, self)
		if hook is Dictionary and hook.has("control"):
			op.control_mode = StringName(hook.control)
	else:
		op.control_mode = &"player"
	_sync_operator_context(operator_id)
	# 重连同步策略：last_event_seq>0 且事件环未出现缺口 → 快照 + 缺失事件回放；否则全量快照。
	var resync := "full"
	var missed: Array = []
	if resume and last_event > 0:
		var since := _events_since(operator_id, last_event)
		if not bool(since.get("gap", true)):
			resync = "events"
			missed = since.events
	var welcome := _welcome_message(operator_id, key, resume, resync, missed.size())
	_emit(key, welcome)
	var snap := _send_snapshot(key, operator_id, true)
	if resync == "events" and not missed.is_empty():
		_emit(key, {"t": "events", "v": VERSION, "replay": true, "since": last_event, "latest_seq": event_seq, "events": missed})
		stats.events_sent = int(stats.events_sent) + missed.size()
	return {"ok": true, "operator": operator_id, "peer": key, "resume": resume, "takeover": takeover,
		"resync": resync, "missed": missed.size(), "welcome": welcome, "snapshot": snap}

func _welcome_message(operator_id: StringName, peer_key: String, resume: bool, resync: String, missed_count: int) -> Dictionary:
	var op: Dictionary = operators.get(operator_id, {})
	var online_ops: Array = []
	for oid in operators:
		if bool(operators[oid].get("online", false)):
			online_ops.append(oid)
	online_ops.sort()
	return {"t": "welcome", "v": VERSION, "ok": true, "operator": operator_id, "peer": peer_key, "tick": tick,
		"resume": resume, "resync": resync, "event_seq": event_seq, "well": StringName(op.get("well", &"")),
		"ship": StringName(op.get("ship", &"")), "control": StringName(op.get("control_mode", &"player")),
		"online_operators": online_ops, "missed_event_count": missed_count, "snapshot_interval": int(options.snapshot_interval),
		"tokens_required": bool(options.require_token),
		"next_seq": int(last_seq.get(operator_id, 0)) + 1, "next_ship_seq": int(last_ship_seq.get(operator_id, 0)) + 1}

## 连接断开：操作者转离线但保留全部世界状态（断线留船）。返回离线信息。
func unbind_peer(peer_key: Variant, reason: String = "disconnected") -> Dictionary:
	var key := String(peer_key)
	if not peers.has(key):
		return {"ok": false, "code": "unknown_peer", "reason": "连接未绑定操作者"}
	var operator_id := StringName(peers[key])
	peers.erase(key)
	peer_info.erase(key)
	var op: Dictionary = operators.get(operator_id, {})
	if op.is_empty() or String(op.peer) != key:
		return {"ok": false, "code": "stale_peer", "reason": "连接已被接管或过期"}
	peer_by_operator.erase(operator_id)
	op.online = false
	op.peer = ""
	op.disconnected_tick = tick
	op.last_seen_tick = tick
	var dropped := _drop_queued_for_operator(operator_id)
	# 领域回调：舰船保留，转入托管（自动规避/撤离），照常参与 tick 与受击。
	var control: StringName = &"autopilot_evacuate"
	if port != null and port.has_method("on_operator_offline"):
		var hook: Dictionary = port.on_operator_offline(operator_id, StringName(reason), self)
		if hook is Dictionary and hook.has("control"):
			control = StringName(hook.control)
	op.control_mode = control
	stats.disconnects = int(stats.disconnects) + 1
	var event := record_event(&"operator_offline", StringName(op.well),
		{"operator": operator_id, "ship": StringName(op.ship), "control": control, "reason": StringName(reason)})
	# 同井在线观察者立即拿到新快照（offline/autopilot）与事件。
	_broadcast_snapshots(tick)
	return {"ok": true, "operator": operator_id, "ship": StringName(op.ship), "well": StringName(op.well),
		"control": control, "dropped_commands": dropped, "event": Protocol.public_event(event)}

func _drop_queued_for_peer(peer_key: String) -> int:
	var dropped := 0
	for i in range(queue.size() - 1, -1, -1):
		if String(queue[i].peer) == peer_key:
			queue.remove_at(i)
			dropped += 1
	return dropped

func _drop_queued_for_operator(operator_id: StringName) -> int:
	var dropped := 0
	for i in range(queue.size() - 1, -1, -1):
		if StringName(queue[i].operator) == operator_id:
			queue.remove_at(i)
			dropped += 1
	return dropped

func _sync_operator_context(operator_id: StringName) -> void:
	if not operators.has(operator_id) or port == null or not port.has_method("operator_context"):
		return
	var ctx: Variant = port.operator_context(operator_id, self)
	if not ctx is Dictionary:
		return
	var op: Dictionary = operators[operator_id]
	if ctx.has("well"):
		op.well = StringName(ctx.well)
	if ctx.has("ship"):
		op.ship = StringName(ctx.ship)
	if bool(op.online) and ctx.has("control_mode"):
		var cm := StringName(ctx.control_mode)
		if not cm.is_empty():
			op.control_mode = cm

# ---------------------------------------------------------------------------
# 入站消息

func handle_packet(peer_key: Variant, message: Dictionary) -> Dictionary:
	if message.is_empty():
		stats.malformed = int(stats.malformed) + 1
		_error(String(peer_key), "malformed", "消息为空或无法解码")
		return {"ok": false, "code": "malformed"}
	var type := String(message.get("t", ""))
	if int(message.get("v", VERSION)) != VERSION:
		_error(String(peer_key), "bad_version", "协议版本不匹配")
		return {"ok": false, "code": "bad_version"}
	match type:
		"hello":
			return bind_peer(peer_key, message)
		"cmd":
			return receive_command(peer_key, message)
		"ship":
			return receive_ship_input(peer_key, message)
		"ack":
			return _handle_ack(peer_key, message)
		"ping":
			_emit(String(peer_key), {"t": "pong", "v": VERSION, "nonce": message.get("nonce", 0), "tick": tick})
			return {"ok": true, "code": "ok"}
	stats.malformed = int(stats.malformed) + 1
	_error(String(peer_key), "unknown_type", "未知消息类型：" + type)
	return {"ok": false, "code": "unknown_type"}

func _handle_ack(peer_key: Variant, message: Dictionary) -> Dictionary:
	var operator_id := operator_of_peer(peer_key)
	if operator_id.is_empty():
		return {"ok": false, "code": "unbound_peer"}
	var op: Dictionary = operators[operator_id]
	op.last_event_seq = maxi(int(op.get("last_event_seq", 0)), int(message.get("seq", 0)))
	return {"ok": true, "code": "ok"}

func _pending_item(operator_id: StringName, seq: int) -> Dictionary:
	for item in queue:
		if StringName(item.operator) == operator_id and int(item.seq) == seq and String(item.type) == "command":
			return item
	return {}

## 业务命令入站：{t:"cmd", seq, kind, target_version, payload, command_id?}。立即做绑定/格式/幂等/序号校验并入队。
func receive_command(peer_key: Variant, envelope: Dictionary) -> Dictionary:
	var key := String(peer_key)
	if not peers.has(key):
		_error(key, "unbound_peer", "尚未绑定操作者")
		return {"ok": false, "code": "unbound_peer", "reason": "尚未绑定操作者"}
	var operator_id := StringName(peers[key])
	if envelope.has("operator") and StringName(String(envelope.operator)) != operator_id:
		stats.spoofed_operator = int(stats.spoofed_operator) + 1
	var seq := int(envelope.get("seq", -1))
	var kind := StringName(String(envelope.get("kind", "")))
	if kind.length() > Protocol.MAX_KIND_LEN:
		return _reject_and_store(key, operator_id, seq, StringName(kind.substr(0, Protocol.MAX_KIND_LEN)), -1, "bad_command",
			"命令类型过长（上限 %d 字符）" % Protocol.MAX_KIND_LEN)
	if seq <= 0:
		var bad := _make_receipt(operator_id, seq, kind, false, "bad_seq", "序号必须为正整数", -1, {}, {})
		_emit(key, bad)
		return bad
	if kind.is_empty():
		return _reject_and_store(key, operator_id, seq, kind, -1, "bad_command", "缺少命令类型")
	var raw_version: Variant = envelope.get("target_version", null)
	if raw_version == null or not (raw_version is int) or int(raw_version) < 0:
		return _reject_and_store(key, operator_id, seq, kind, -1, "bad_target_version", "缺少有效的 target_version")
	var target_version := int(raw_version)
	var payload: Dictionary = {}
	if envelope.has("payload"):
		if not envelope.payload is Dictionary:
			return _reject_and_store(key, operator_id, seq, kind, target_version, "bad_payload", "payload 必须为字典")
		payload = envelope.payload
		if not Protocol.valid_plain(payload):
			return _reject_and_store(key, operator_id, seq, kind, target_version, "bad_payload",
				"payload 含非法值：仅允许纯数据，字符串值≤%d、StringName≤%d、键≤%d" % [Protocol.MAX_STRING_LEN, Protocol.MAX_NAME_LEN, Protocol.MAX_KEY_LEN])
	var command_id := String(envelope.get("command_id", ""))
	if command_id.length() > Protocol.MAX_COMMAND_ID_LEN:
		return _reject_and_store(key, operator_id, seq, kind, target_version, "bad_command_id",
			"command_id 过长（上限 %d 字符）" % Protocol.MAX_COMMAND_ID_LEN)
	# 幂等 1：command_id 已提交过（即使客户端换了 seq）→ 返回原回执 duplicate。
	if not command_id.is_empty() and command_ids.has(operator_id) and (command_ids[operator_id] as Dictionary).has(command_id):
		var prev_seq := int(command_ids[operator_id][command_id])
		var prior: Dictionary = receipts.get(operator_id, {}).get(prev_seq, {})
		if not prior.is_empty():
			var dup_id := _duplicate_receipt(prior, seq, command_id)
			_emit(key, dup_id)
			stats.duplicates = int(stats.duplicates) + 1
			return dup_id
	# 幂等 2：同序号已处理（成功或失败回执）→ 原回执 duplicate。
	var op_receipts: Dictionary = receipts.get(operator_id, {})
	if op_receipts.has(seq):
		var dup := _duplicate_receipt(op_receipts[seq], seq, command_id)
		_emit(key, dup)
		stats.duplicates = int(stats.duplicates) + 1
		return dup
	# 幂等 3：同序号正在队列等待本 tick 提交（提交前重试）→ 返回 pending 幂等占位，不重复入队。
	var pending := _pending_item(operator_id, seq)
	if not pending.is_empty():
		var pend := {"t": "receipt", "v": VERSION, "seq": seq, "operator": operator_id, "kind": pending.kind,
			"target_version": int(pending.target_version), "duplicate": true, "pending": true, "ok": true, "code": "pending",
			"reason": "命令已在等待 tick 提交，不重复入队", "tick": tick, "event_seq": event_seq, "result": {}, "state": {}}
		_emit(key, pend)
		stats.duplicates = int(stats.duplicates) + 1
		return pend
	# 序号单调：小于等于已接受的最大序号视为过期（乱序/重放/换命令重试）。
	var last := int(last_seq.get(operator_id, 0))
	if seq <= last:
		stats.stale_sequences = int(stats.stale_sequences) + 1
		var stale := _make_receipt(operator_id, seq, kind, false, "stale_sequence",
			"序号过期：已接受最大序号 %d，收到 %d" % [last, seq], target_version, {}, {})
		_store_receipt(operator_id, seq, stale)
		_emit(key, stale)
		return stale
	# 接受序号并入队，等待下一个 tick 按 (recv_tick, operator, seq) 稳定顺序原子提交。
	last_seq[operator_id] = seq
	if not command_id.is_empty():
		if not command_ids.has(operator_id):
			command_ids[operator_id] = {}
		command_ids[operator_id][command_id] = seq
	recv_order += 1
	var item := {"type": "command", "operator": operator_id, "peer": key, "seq": seq, "kind": kind,
		"target_version": target_version, "payload": payload.duplicate(true), "command_id": command_id,
		"recv_tick": tick, "recv_order": recv_order}
	queue.append(item)
	stats.commands_received = int(stats.commands_received) + 1
	return {"ok": true, "queued": true, "seq": seq, "operator": operator_id, "recv_tick": tick}

func receive_ship_input(peer_key: Variant, envelope: Dictionary) -> Dictionary:
	var key := String(peer_key)
	if not peers.has(key):
		_error(key, "unbound_peer", "尚未绑定操作者")
		return {"ok": false, "code": "unbound_peer"}
	var operator_id := StringName(peers[key])
	if envelope.has("operator") and StringName(String(envelope.operator)) != operator_id:
		stats.spoofed_operator = int(stats.spoofed_operator) + 1
	var seq := int(envelope.get("seq", -1))
	var ship_raw := String(envelope.get("ship", ""))
	var ship_id := StringName(ship_raw)
	if seq <= 0 or ship_id.is_empty() or ship_raw.length() > Protocol.MAX_NAME_LEN:
		var bad := {"t": "ship_ack", "v": VERSION, "seq": seq, "operator": operator_id, "ship": ship_id, "ok": false,
			"code": "bad_input", "reason": "ShipCommand 缺少有效 seq 或 ship（舰船标识上限 %d 字符）" % Protocol.MAX_NAME_LEN, "tick": tick}
		_emit(key, bad)
		return bad
	if envelope.has("input") and not (envelope.input is Dictionary):
		var bad_input := {"t": "ship_ack", "v": VERSION, "seq": seq, "operator": operator_id, "ship": ship_id, "ok": false,
			"code": "bad_input", "reason": "ShipCommand input 必须为字典", "tick": tick}
		_emit(key, bad_input)
		return bad_input
	var input: Dictionary = envelope.input if envelope.get("input", {}) is Dictionary else {}
	if not Protocol.valid_plain(input):
		var bad_value := {"t": "ship_ack", "v": VERSION, "seq": seq, "operator": operator_id, "ship": ship_id, "ok": false,
			"code": "bad_input", "reason": "ShipCommand input 含非法值或超长字符串", "tick": tick}
		_emit(key, bad_value)
		return bad_value
	var last := int(last_ship_seq.get(operator_id, 0))
	if seq <= last:
		stats.stale_ship_inputs = int(stats.stale_ship_inputs) + 1
		var ack := {"t": "ship_ack", "v": VERSION, "seq": seq, "operator": operator_id, "ship": ship_id, "ok": false,
			"code": "stale_sequence", "stale": true, "reason": "ShipCommand 序号过期", "tick": tick}
		_emit(key, ack)
		return ack
	last_ship_seq[operator_id] = seq
	recv_order += 1
	queue.append({"type": "ship", "operator": operator_id, "peer": key, "seq": seq, "ship": ship_id,
		"input": input.duplicate(true), "recv_tick": tick, "recv_order": recv_order})
	stats.ship_inputs_received = int(stats.ship_inputs_received) + 1
	return {"ok": true, "queued": true, "seq": seq, "ship": ship_id, "operator": operator_id, "recv_tick": tick}

# ---------------------------------------------------------------------------
# 回执构造/幂等

func _make_receipt(operator_id: StringName, seq: int, kind: StringName, ok: bool, code: String, reason: String,
		target_version: int, result: Dictionary, state: Dictionary) -> Dictionary:
	return {"t": "receipt", "v": VERSION, "seq": seq, "operator": operator_id, "kind": kind, "target_version": target_version,
		"duplicate": false, "pending": false, "ok": ok, "code": code, "reason": reason, "tick": tick,
		"event_seq": event_seq, "result": result.duplicate(true), "state": state.duplicate(true)}

func _reject_and_store(key: String, operator_id: StringName, seq: int, kind: StringName, target_version: int,
		code: String, reason: String) -> Dictionary:
	# 信封级格式错误（缺类型/payload 非字典/target_version 非法）即时拒绝但不占用序号/不写回执表，
	# 客户端修正后可用同一序号重发（避免畸形包污染正常序号空间）。
	var receipt := _make_receipt(operator_id, seq, kind, false, code, reason, target_version, {}, {})
	_emit(key, receipt)
	return receipt

func _duplicate_receipt(prior: Dictionary, seq: int, command_id: String) -> Dictionary:
	var dup := prior.duplicate(true)
	dup["duplicate"] = true
	dup["duplicate_original_seq"] = int(prior.get("seq", seq))
	# 回执序号取本次请求序号（客户端按请求序号匹配等待项）；原始序号保留在 duplicate_original_seq。
	dup["seq"] = seq
	dup["pending"] = false
	if not command_id.is_empty():
		dup["command_id"] = command_id
	return dup

func _store_receipt(operator_id: StringName, seq: int, receipt: Dictionary) -> void:
	if not receipts.has(operator_id):
		receipts[operator_id] = {}
	var table: Dictionary = receipts[operator_id]
	table[seq] = receipt
	var limit := maxi(8, int(options.get("max_receipts", 128)))
	while table.size() > limit:
		var oldest_key: Variant = table.keys()[0]
		table.erase(oldest_key)
		# 同步清理 command_id 映射，避免指向已淘汰回执。
		if command_ids.has(operator_id):
			for cid in (command_ids[operator_id] as Dictionary).keys():
				if int(command_ids[operator_id][cid]) == int(oldest_key):
					command_ids[operator_id].erase(cid)

# ---------------------------------------------------------------------------
# Tick 推进：提交本 tick 输入/命令 → 领域 tick → 事件广播 → 快照

## 推进到目标 tick（默认下一 tick）；每步一次。返回本次推进报告（含回执摘要）。
func advance_tick(target_tick: int = -1) -> Dictionary:
	var from := tick
	var to := target_tick if target_tick >= 0 else tick + 1
	if to <= tick:
		return {"ok": true, "noop": true, "from": from, "to": tick, "receipts": 0, "applied": 0, "rejected": 0}
	var applied := 0
	var rejected := 0
	for t in range(tick + 1, to + 1):
		var step := _step(t)
		applied += int(step.applied)
		rejected += int(step.rejected)
	return {"ok": true, "from": from, "to": tick, "applied": applied, "rejected": rejected, "tick": tick}

func _step(t: int) -> Dictionary:
	tick = t
	stats.ticks = int(stats.ticks) + 1
	_dirty_wells.clear()
	_step_events.clear()
	_in_step = true
	var ships: Array = []
	var commands: Array = []
	for item in queue:
		if String(item.type) == "ship":
			ships.append(item)
		else:
			commands.append(item)
	queue.clear()
	# 稳定顺序：ShipCommand 按到达顺序（recv_tick, recv_order）；业务命令按 (recv_tick, operator, seq)。
	ships.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.recv_tick) != int(b.recv_tick):
			return int(a.recv_tick) < int(b.recv_tick)
		return int(a.recv_order) < int(b.recv_order))
	commands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.recv_tick) != int(b.recv_tick):
			return int(a.recv_tick) < int(b.recv_tick)
		if String(a.operator) != String(b.operator):
			return String(a.operator) < String(b.operator)
		return int(a.seq) < int(b.seq))
	var applied := 0
	var rejected := 0
	for item in ships:
		if _commit_ship(item, t):
			applied += 1
		else:
			rejected += 1
	for item in commands:
		if _commit_command(item, t):
			applied += 1
		else:
			rejected += 1
	# 同步操作者上下文（位置/所驾舰/控制方式变化）。
	var op_ids: Array = operators.keys()
	op_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for op_id in op_ids:
		_sync_operator_context(StringName(op_id))
	# 领域 tick（世界推进/环境/托管受击等），事件立即入环并按井/定向广播。
	if port != null and port.has_method("tick"):
		var specs: Variant = port.tick(t, self)
		if specs is Array:
			for spec in specs:
				if spec is Dictionary:
					var targets: Array = []
					var raw_targets: Variant = spec.get("targets", [])
					if raw_targets is Array:
						for target in raw_targets:
							targets.append(StringName(target))
					record_event(StringName(spec.get("kind", &"event")), StringName(spec.get("well", &"")), spec.get("payload", {}), targets)
	# 快照：新井/脏井/心跳间隔。
	_broadcast_snapshots(t)
	# 刷新本 tick 累积的事件消息（每连接一条批量 events）。
	_in_step = false
	_flush_step_events()
	return {"applied": applied, "rejected": rejected}

func _commit_ship(item: Dictionary, t: int) -> bool:
	var operator_id := StringName(item.operator)
	var op: Dictionary = operators.get(operator_id, {})
	var peer := String(op.get("peer", ""))
	var online := not op.is_empty() and bool(op.get("online", false))
	var restored := bool(item.get("restored", false))
	var alive: bool = not op.is_empty() and (restored or (online and peer == String(item.peer)))
	var target_peer := peer if online else ""
	if not alive:
		stats.ship_inputs_rejected = int(stats.ship_inputs_rejected) + 1
		if not peer.is_empty() and online:
			_emit(target_peer, {"t": "ship_ack", "v": VERSION, "seq": int(item.seq), "operator": operator_id, "ship": StringName(item.ship),
				"ok": false, "code": "cancelled_disconnect", "reason": "连接已变更，输入作废", "tick": t})
		return false
	var ship_id := StringName(item.ship)
	var controlled := false
	if port != null and port.has_method("controls_ship"):
		controlled = bool(port.controls_ship(operator_id, ship_id, self))
	if not controlled:
		stats.ship_inputs_rejected = int(stats.ship_inputs_rejected) + 1
		_emit(target_peer, {"t": "ship_ack", "v": VERSION, "seq": int(item.seq), "operator": operator_id, "ship": ship_id,
			"ok": false, "code": "forbidden_ship", "reason": "该舰不由操作者控制", "tick": t})
		return false
	var result: Dictionary = {"ok": true, "code": "ok", "reason": "", "result": {}}
	if port != null and port.has_method("apply_ship_input"):
		var raw: Variant = port.apply_ship_input(operator_id, ship_id, item.input, t, self)
		if raw is Dictionary:
			result = raw
	if not bool(result.get("ok", false)):
		stats.ship_inputs_rejected = int(stats.ship_inputs_rejected) + 1
	else:
		stats.ship_inputs_applied = int(stats.ship_inputs_applied) + 1
	_emit(target_peer, {"t": "ship_ack", "v": VERSION, "seq": int(item.seq), "operator": operator_id, "ship": ship_id,
		"ok": bool(result.get("ok", false)), "code": String(result.get("code", "ok")), "reason": String(result.get("reason", "")),
		"tick": t, "result": result.get("result", {})})
	return bool(result.get("ok", false))

func _commit_command(item: Dictionary, t: int) -> bool:
	var operator_id := StringName(item.operator)
	var op: Dictionary = operators.get(operator_id, {})
	var peer := String(op.get("peer", ""))
	var online := not op.is_empty() and bool(op.get("online", false))
	var restored := bool(item.get("restored", false))
	var seq := int(item.seq)
	var kind := StringName(item.kind)
	var alive: bool = not op.is_empty() and (restored or (online and peer == String(item.peer)))
	var target_peer := peer if online else ""
	if not alive:
		var cancelled := _make_receipt(operator_id, seq, kind, false, "cancelled_disconnect", "命令排队期间连接已断开/被接管，未执行", int(item.target_version), {}, {})
		_store_receipt(operator_id, seq, cancelled)
		stats.commands_rejected = int(stats.commands_rejected) + 1
		return false
	var command := {"kind": kind, "payload": item.payload, "target_version": int(item.target_version),
		"seq": seq, "operator": operator_id, "command_id": item.command_id}
	# 提交前复核权限（排队期间任免/控制权可能变化）。
	var permitted := true
	var perm_code := "ok"
	var perm_reason := ""
	if port != null and port.has_method("command_permission"):
		var perm: Variant = port.command_permission(operator_id, command, self)
		if perm is Dictionary:
			permitted = bool(perm.get("ok", false))
			perm_code = String(perm.get("code", "forbidden"))
			perm_reason = String(perm.get("reason", ""))
	var receipt: Dictionary
	if not permitted:
		stats.commands_rejected = int(stats.commands_rejected) + 1
		stats.forbidden = int(stats.forbidden) + 1
		var state := _command_state(operator_id, command)
		receipt = _make_receipt(operator_id, seq, kind, false, perm_code, perm_reason, int(item.target_version), {}, state)
	else:
		var applied := {"ok": false, "code": "unsupported_command", "reason": "端口未实现业务命令"}
		if port != null and port.has_method("command_apply"):
			var raw: Variant = port.command_apply(operator_id, command, self)
			if raw is Dictionary:
				applied = raw
		var ok := bool(applied.get("ok", false))
		if ok:
			stats.commands_applied = int(stats.commands_applied) + 1
		else:
			stats.commands_rejected = int(stats.commands_rejected) + 1
			var code := String(applied.get("code", "rejected"))
			if code == "version_conflict":
				stats.version_conflicts = int(stats.version_conflicts) + 1
			elif code in ["ship_busy", "sold_out", "already_claimed"]:
				stats.conflicts = int(stats.conflicts) + 1
		# 先发布命令产生的事件，再生成回执（回执 event_seq 覆盖本命令事件之后）。
		var produced: Variant = applied.get("events", [])
		if produced is Array:
			for spec in produced:
				if spec is Dictionary:
					var targets: Array = []
					var raw_targets: Variant = spec.get("targets", [])
					if raw_targets is Array:
						for target in raw_targets:
							targets.append(StringName(target))
					record_event(StringName(spec.get("kind", &"event")), StringName(spec.get("well", &"")), spec.get("payload", {}), targets)
		var result_dict: Dictionary = applied.get("result", {}) if applied.get("result", {}) is Dictionary else {}
		var state_dict: Dictionary = applied.get("state", {}) if applied.get("state", {}) is Dictionary else {}
		if state_dict.is_empty() and not ok:
			state_dict = _command_state(operator_id, command)
		receipt = _make_receipt(operator_id, seq, kind, ok, String(applied.get("code", "ok" if ok else "rejected")),
			String(applied.get("reason", "")), int(item.target_version), result_dict, state_dict)
		receipt["event_seq"] = event_seq
		if ok:
			# 成功命令影响的目标井立即标脏：同井观察者下一次快照即可看到新归属/库存。
			for ev_spec in produced:
				if ev_spec is Dictionary and not StringName(ev_spec.get("well", &"")).is_empty():
					_dirty_wells[StringName(ev_spec.well)] = true
			if receipt.state.has("well"):
				_dirty_wells[StringName(receipt.state.well)] = true
			_sync_operator_context(operator_id)
	_store_receipt(operator_id, seq, receipt)
	_emit(target_peer, receipt)
	return bool(receipt.ok)

func _command_state(operator_id: StringName, command: Dictionary) -> Dictionary:
	if port == null or not port.has_method("command_state"):
		return {}
	var raw: Variant = port.command_state(operator_id, command, self)
	return (raw as Dictionary).duplicate(true) if raw is Dictionary else {}

# ---------------------------------------------------------------------------
# 可靠事件环与广播

## 记录可靠事件：入全局环（供重连回放），并按井/定向投递给在线操作者。返回事件本身。
## 去重：payload["event_key"]（String/StringName，非空且 ≤64 字符）在同一事件环内唯一；
## 若当前事件环（含 host_session 恢复的事件环）已有同 key 事件，直接返回该已有事件，不追加 seq、不再次投递/标脏。
func record_event(kind: StringName, well_id: StringName = &"", payload: Dictionary = {}, targets: Array = []) -> Dictionary:
	var key := _event_dedupe_key(payload)
	if not key.is_empty():
		for existing in events:
			if _event_dedupe_key(existing.get("payload", {})) == key:
				return existing
	event_seq += 1
	var ev := {"seq": event_seq, "tick": tick, "kind": kind, "well": well_id, "payload": payload.duplicate(true),
		"targets": targets.duplicate()}
	events.append(ev)
	var limit := maxi(4, int(options.get("max_events", 1024)))
	while events.size() > limit:
		events.pop_front()
	oldest_event_seq = int(events[0].seq) if not events.is_empty() else event_seq + 1
	stats.events_recorded = int(stats.events_recorded) + 1
	if not well_id.is_empty():
		_dirty_wells[well_id] = true
	_deliver_live(ev)
	return ev

const EVENT_KEY_MAX_LEN := 64

func _event_dedupe_key(payload: Variant) -> String:
	if not payload is Dictionary:
		return ""
	var raw: Variant = (payload as Dictionary).get("event_key", null)
	if not (raw is String or raw is StringName):
		return ""
	var text := String(raw)
	if text.is_empty() or text.length() > EVENT_KEY_MAX_LEN:
		return ""
	return text

func _should_deliver(operator_id: StringName, ev: Dictionary) -> bool:
	var targets: Array = ev.get("targets", [])
	if not targets.is_empty():
		return targets.has(operator_id)
	var well_id := StringName(ev.get("well", &""))
	if well_id.is_empty():
		return true
	var op: Dictionary = operators.get(operator_id, {})
	return not op.is_empty() and StringName(op.get("well", &"")) == well_id

func _deliver_live(ev: Dictionary) -> void:
	var public := Protocol.public_event(ev)
	for op_id in operators:
		var op: Dictionary = operators[op_id]
		if not bool(op.get("online", false)):
			continue
		if not _should_deliver(StringName(op_id), ev):
			continue
		var peer := String(op.peer)
		if _in_step:
			if not _step_events.has(peer):
				_step_events[peer] = []
			(_step_events[peer] as Array).append(public)
		else:
			_emit(peer, {"t": "events", "v": VERSION, "replay": false, "latest_seq": event_seq, "events": [public]})
			stats.events_sent = int(stats.events_sent) + 1

var _in_step: bool = false

func _flush_step_events() -> void:
	if _step_events.is_empty():
		return
	for peer in _step_events:
		var rows: Array = _step_events[peer]
		if rows.is_empty():
			continue
		_emit(String(peer), {"t": "events", "v": VERSION, "replay": false, "latest_seq": event_seq, "events": rows})
		stats.events_sent = int(stats.events_sent) + rows.size()
	_step_events.clear()

func _events_since(operator_id: StringName, since_seq: int) -> Dictionary:
	if since_seq > event_seq:
		return {"gap": true, "events": [], "oldest": oldest_event_seq, "latest": event_seq, "reason": "client ahead of server"}
	if since_seq < oldest_event_seq - 1:
		return {"gap": true, "events": [], "oldest": oldest_event_seq, "latest": event_seq, "reason": "history trimmed"}
	var out: Array = []
	for ev in events:
		if int(ev.seq) > since_seq and _should_deliver(operator_id, ev):
			out.append(Protocol.public_event(ev))
	return {"gap": false, "events": out, "oldest": oldest_event_seq, "latest": event_seq}

# ---------------------------------------------------------------------------
# 快照

## 构建操作者当前井的快照：仅含本井舰船（拒绝端口返回的跨井舰）、本井操作者在线/托管状态、本人视图。
func build_snapshot(operator_id: StringName) -> Dictionary:
	var op: Dictionary = operators.get(operator_id, {})
	if op.is_empty():
		return {}
	var well_id := StringName(op.get("well", &""))
	var data: Dictionary = {}
	if port != null and port.has_method("well_snapshot"):
		var raw: Variant = port.well_snapshot(self, well_id, operator_id)
		if raw is Dictionary:
			data = raw
	var ships: Array = []
	if data.get("ships", []) is Array:
		for row in data.ships:
			if not row is Dictionary:
				continue
			if row.has("well") and StringName(row.well) != well_id:
				continue
			ships.append((row as Dictionary).duplicate(true))
	var op_rows: Array = []
	var ids: Array = operators.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for oid in ids:
		var other: Dictionary = operators[oid]
		if StringName(other.get("well", &"")) != well_id:
			continue
		op_rows.append({"operator": StringName(oid), "online": bool(other.get("online", false)),
			"ship": StringName(other.get("ship", &"")), "control": StringName(other.get("control_mode", &"autopilot_evacuate")),
			"well": well_id})
	snapshot_serial += 1
	var snap := {"t": "snapshot", "v": VERSION, "well": well_id, "tick": tick, "event_seq": event_seq,
		"snapshot_seq": snapshot_serial,
		"you": {"operator": operator_id, "online": bool(op.get("online", false)), "ship": StringName(op.get("ship", &"")),
			"control": StringName(op.get("control_mode", &"player")), "well": well_id},
		"operators": op_rows, "ships": ships}
	for key in ["objects", "items", "stations", "notes", "orders_next_id", "garrison_versions", "room", "defense",
			"theme", "gate", "well_name", "markets", "market_versions", "wallet", "cargo", "cargo_capacity", "used_cargo",
			"docked_station", "berth", "policy_versions", "policy_state", "pending_batches", "clock_cycle"]:
		if data.has(key):
			var val: Variant = data[key]
			snap[key] = val.duplicate(true) if val is Array or val is Dictionary else val
	return snap

func _send_snapshot(peer_key: String, operator_id: StringName, force: bool = false) -> Dictionary:
	if peer_key.is_empty() or not operators.has(operator_id):
		return {}
	var op: Dictionary = operators[operator_id]
	if not bool(op.get("online", false)):
		return {}
	var snap := build_snapshot(operator_id)
	# 墙钟毫秒时间戳（同机/同 LAN 两端共用系统时钟）供客户端统计快照延迟；不参与任何权威判定。
	snap["server_ms"] = int(Time.get_unix_time_from_system() * 1000.0)
	_emit(peer_key, snap)
	subscribed_well[operator_id] = StringName(op.get("well", &""))
	last_snapshot_tick[operator_id] = tick
	stats.snapshots_sent = int(stats.snapshots_sent) + 1
	return snap

func _broadcast_snapshots(t: int) -> void:
	var interval := maxi(1, int(options.get("snapshot_interval", 6)))
	var ids: Array = operators.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for oid in ids:
		var operator_id := StringName(oid)
		var op: Dictionary = operators[oid]
		if not bool(op.get("online", false)):
			continue
		var well_id := StringName(op.get("well", &""))
		var well_changed: bool = not subscribed_well.has(operator_id) or StringName(subscribed_well[operator_id]) != well_id
		var dirty: bool = _dirty_wells.has(well_id)
		var due: bool = t - int(last_snapshot_tick.get(operator_id, -999999)) >= interval
		if well_changed or dirty or due:
			_send_snapshot(String(op.peer), operator_id)
