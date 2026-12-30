class_name RpgAuthorityClient
extends Node

## RPG 权威会话的 ENet 客户端传输节点（底层 ENetConnection，独立于街机管道）。
## 连接后自动发 hello（携带 operator/token/last_event_seq），维护最近快照、事件日志（按 seq 去重）、回执表；
## 支持硬断线保状态与 reconnect()（用同一 operator/token/last_event_seq 重连，接收快照 + 缺失事件回放）。
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

signal message_received(message: Dictionary)
signal snapshot_received(snapshot: Dictionary)
signal receipt_received(receipt: Dictionary)
signal ship_ack_received(ack: Dictionary)
signal connection_changed(connected: bool)

var enet: ENetConnection = null
var peer: ENetPacketPeer = null
var state: StringName = &"disconnected"  # disconnected / connecting / connected / ready
var operator: StringName = &""
var token: String = ""
var client_name: String = "godot-client"
var host_address: String = "127.0.0.1"
var port: int = 0
var auto_poll: bool = true
var next_seq: int = 0
var next_ship_seq: int = 0
var last_sent_seq: int = 0
var last_sent_ship_seq: int = 0
var last_event_seq: int = 0
var welcome: Dictionary = {}
var snapshot: Dictionary = {}
var event_log: Array[Dictionary] = []
var receipts: Dictionary = {}
var ship_acks: Dictionary = {}
var inbox: Array[Dictionary] = []
var kicked: bool = false
var last_error: String = ""
var last_pong: Dictionary = {}
var connect_count: int = 0
var stats: Dictionary = {"packets_in": 0, "packets_out": 0, "snapshots": 0, "events": 0, "replays": 0,
	"receipts": 0, "ship_acks": 0, "errors": 0, "welcome": 0, "kicked": 0}
var _event_seen: Dictionary = {}

func _exit_tree() -> void:
	close()

func connect_to(address: String, p_port: int, p_operator: String, p_token: String = "", opts: Dictionary = {}) -> Dictionary:
	close()
	_reset_session_state()
	host_address = address
	port = p_port
	operator = StringName(p_operator)
	token = p_token
	client_name = String(opts.get("client", "godot-client"))
	auto_poll = bool(opts.get("auto_poll", true))
	if not bool(opts.get("keep_event_seq", false)):
		last_event_seq = 0
	return _open_transport()

## 断线保状态重连：保留 operator/token、last_event_seq、快照、事件日志与回执，仅重建 ENet 连接。
func reconnect(opts: Dictionary = {}) -> Dictionary:
	if operator.is_empty():
		return {"ok": false, "code": "not_configured", "reason": "尚未配置操作者"}
	auto_poll = bool(opts.get("auto_poll", auto_poll))
	return _open_transport()

func _reset_session_state() -> void:
	next_seq = 0
	next_ship_seq = 0
	last_sent_seq = 0
	last_sent_ship_seq = 0
	last_event_seq = 0
	welcome = {}
	snapshot = {}
	event_log.clear()
	_event_seen.clear()
	receipts.clear()
	ship_acks.clear()
	inbox.clear()
	kicked = false
	last_error = ""
	last_pong = {}

func _open_transport() -> Dictionary:
	if enet != null:
		close_transport_only()
	enet = ENetConnection.new()
	var err: int = enet.create_host(1)
	if err != OK:
		last_error = "create_host failed: %d" % err
		enet = null
		state = &"disconnected"
		return {"ok": false, "code": "host_failed", "reason": last_error}
	peer = enet.connect_to_host(host_address, port, 1, 0)
	if peer == null:
		last_error = "connect_to_host failed"
		enet.destroy()
		enet = null
		state = &"disconnected"
		return {"ok": false, "code": "connect_failed", "reason": last_error}
	state = &"connecting"
	kicked = false
	return {"ok": true, "state": state, "address": host_address, "port": port, "operator": operator}

func close_transport_only() -> void:
	if peer != null:
		if peer.has_method("peer_disconnect_now"):
			peer.peer_disconnect_now(0)
		else:
			peer.peer_disconnect(0)
		peer = null
	if enet != null:
		enet.destroy()
		enet = null
	state = &"disconnected"

## 关闭连接并清理全部会话状态。
func close() -> void:
	close_transport_only()
	_reset_session_state()

## 模拟网络断开（硬断线）：关闭底层 ENet 但保留 last_event_seq/快照/事件日志，供 reconnect() 使用。
func hard_disconnect() -> void:
	close_transport_only()

func _process(_delta: float) -> void:
	if auto_poll and enet != null and state in [&"connecting", &"connected", &"ready"]:
		poll()

func is_ready() -> bool:
	return state == &"ready"

## 轮询 ENet 事件并处理入站消息；返回处理的消息数。
func poll() -> int:
	if enet == null:
		return 0
	var handled := 0
	var guard := 0
	while guard < 256:
		guard += 1
		if enet == null:
			break
		var ev: Array = enet.service(0)
		if ev.is_empty():
			break
		var etype: int = int(ev[0])
		if etype == ENetConnection.EVENT_NONE or etype == ENetConnection.EVENT_ERROR:
			break
		var event_peer: ENetPacketPeer = ev[1] if ev.size() > 1 and ev[1] is ENetPacketPeer else null
		match etype:
			ENetConnection.EVENT_CONNECT:
				if event_peer != null:
					peer = event_peer
				state = &"connected"
				connect_count += 1
				_send_hello()
				connection_changed.emit(true)
			ENetConnection.EVENT_DISCONNECT:
				state = &"disconnected"
				peer = null
				connection_changed.emit(false)
				break
			ENetConnection.EVENT_RECEIVE:
				if event_peer != null:
					peer = event_peer
				if peer != null:
					var bytes: PackedByteArray = peer.get_packet()
					stats.packets_in = int(stats.packets_in) + 1
					var msg := Protocol.decode(bytes)
					if msg.is_empty():
						stats.errors = int(stats.errors) + 1
					else:
						_handle_message(msg)
						handled += 1
						if enet == null:
							break
	return handled

func _send(message: Dictionary) -> bool:
	if peer == null:
		last_error = "not_connected"
		return false
	var bytes := Protocol.encode(message)
	if bytes.is_empty():
		last_error = "encode_failed"
		return false
	var err: int = peer.send(0, bytes, Protocol.RELIABLE_FLAG)
	if err != OK:
		last_error = "send_failed:%d" % err
		return false
	stats.packets_out = int(stats.packets_out) + 1
	return true

func _send_hello() -> bool:
	return _send({"t": "hello", "v": Protocol.VERSION, "operator": String(operator), "token": token,
		"last_event_seq": last_event_seq, "client": client_name})

## 发送业务命令：自动分配下一个序号（opts.seq 可显式指定用于重试/过期测试，opts.command_id 用于幂等键）。
func send_command(kind: StringName, payload: Dictionary = {}, target_version: int = 0, opts: Dictionary = {}) -> Dictionary:
	if state != &"connected" and state != &"ready":
		return {"ok": false, "code": "not_connected", "reason": "尚未连接"}
	var explicit := opts.has("seq")
	var seq: int = int(opts.seq) if explicit else next_seq + 1
	if seq <= 0:
		return {"ok": false, "code": "bad_seq", "reason": "序号必须为正整数"}
	var msg := {"t": "cmd", "v": Protocol.VERSION, "seq": seq, "kind": kind, "target_version": target_version,
		"payload": payload.duplicate(true)}
	if opts.has("command_id"):
		msg["command_id"] = String(opts.command_id)
	if opts.has("spoof_operator"):
		msg["operator"] = String(opts.spoof_operator)
	var ok := _send(msg)
	if ok:
		next_seq = maxi(next_seq, seq)
		last_sent_seq = seq
	return {"ok": ok, "seq": seq, "code": "ok" if ok else last_error}

func send_ship_input(ship_id: StringName, input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	if state != &"connected" and state != &"ready":
		return {"ok": false, "code": "not_connected", "reason": "尚未连接"}
	var explicit := opts.has("seq")
	var seq: int = int(opts.seq) if explicit else next_ship_seq + 1
	var msg := {"t": "ship", "v": Protocol.VERSION, "seq": seq, "ship": ship_id, "input": input.duplicate(true)}
	if opts.has("spoof_operator"):
		msg["operator"] = String(opts.spoof_operator)
	var ok := _send(msg)
	if ok:
		next_ship_seq = maxi(next_ship_seq, seq)
		last_sent_ship_seq = seq
	return {"ok": ok, "seq": seq, "code": "ok" if ok else last_error}

func send_ping(nonce: int = 1) -> bool:
	return _send({"t": "ping", "v": Protocol.VERSION, "nonce": nonce})

func send_ack_event(seq: int = -1) -> bool:
	var value := seq if seq >= 0 else last_event_seq
	return _send({"t": "ack", "v": Protocol.VERSION, "seq": value})

func _handle_message(msg: Dictionary) -> void:
	inbox.append(msg)
	if inbox.size() > 2048:
		inbox.pop_front()
	var t := String(msg.get("t", ""))
	match t:
		"welcome":
			if bool(msg.get("ok", false)):
				welcome = msg
				state = &"ready"
				# 服务端告知该操作者已接受的最大业务/输入序号，客户端（含新连接接管重连）据此对齐下一序号。
				next_seq = maxi(next_seq, int(msg.get("next_seq", 1)) - 1)
				next_ship_seq = maxi(next_ship_seq, int(msg.get("next_ship_seq", 1)) - 1)
				stats.welcome = int(stats.welcome) + 1
				if String(msg.get("resync", "full")) == "full":
					# 全量重同步：清空本地事件去重集与旧日志，等待紧随其后的权威快照。
					last_event_seq = 0
					_event_seen.clear()
					event_log.clear()
			else:
				last_error = "%s: %s" % [String(msg.get("code", "rejected")), String(msg.get("reason", ""))]
				stats.errors = int(stats.errors) + 1
		"receipt":
			var seq := int(msg.get("seq", 0))
			if not bool(msg.get("pending", false)):
				receipts[seq] = msg
				stats.receipts = int(stats.receipts) + 1
			receipt_received.emit(msg)
		"ship_ack":
			var ack_seq := int(msg.get("seq", 0))
			if not bool(msg.get("stale", false)):
				ship_acks[ack_seq] = msg
			stats.ship_acks = int(stats.ship_acks) + 1
			ship_ack_received.emit(msg)
		"snapshot":
			snapshot = msg
			stats.snapshots = int(stats.snapshots) + 1
			var snap_seq := int(msg.get("event_seq", 0))
			if snap_seq > last_event_seq:
				last_event_seq = snap_seq
			snapshot_received.emit(msg)
		"events":
			var added := collect_events(msg, event_log, _event_seen)
			if not added.is_empty():
				last_event_seq = maxi(last_event_seq, int(event_log.back().seq))
				stats.events += added.size()
				if msg.get("replay", false):
					stats.replays += added.size()
		"kicked":
			kicked = true
			last_error = "kicked: " + String(msg.get("reason", ""))
			stats.kicked = int(stats.kicked) + 1
			close_transport_only()
		"pong":
			last_pong = msg
		"error":
			stats.errors = int(stats.errors) + 1
			last_error = "%s: %s" % [String(msg.get("code", "")), String(msg.get("reason", ""))]
	message_received.emit(msg)

## 日志按序号排列，给界面发送的新增事件保留包内顺序。常规递增流无需反复排序整个日志。
static func collect_events(msg: Dictionary, log_rows: Array[Dictionary], seen: Dictionary) -> Array[Dictionary]:
	var added: Array[Dictionary] = []
	if not msg.get("events") is Array:
		return added
	var unordered := false
	for ev in msg.events:
		if not ev is Dictionary:
			continue
		var seq := int(ev.get("seq", 0))
		if seq <= 0 or seen.has(seq):
			continue
		seen[seq] = true
		unordered = unordered or (not log_rows.is_empty() and int(log_rows.back().seq) > seq)
		var copy: Dictionary = ev.duplicate(true)
		log_rows.append(copy)
		added.append(copy)
	if unordered:
		log_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.seq) < int(b.seq))
	return added

# ---------------------------------------------------------------------------
# 测试/调用便利查询

func receipt_for(seq: int) -> Dictionary:
	return receipts.get(seq, {}).duplicate(true)

func snapshot_ship(ship_id: StringName) -> Dictionary:
	for row in snapshot.get("ships", []):
		if row is Dictionary and StringName(row.get("id", &"")) == ship_id:
			return (row as Dictionary).duplicate(true)
	return {}

func snapshot_ship_ids() -> Array:
	var ids: Array = []
	for row in snapshot.get("ships", []):
		if row is Dictionary:
			ids.append(StringName(row.get("id", &"")))
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return ids

func snapshot_operator(operator_id: StringName) -> Dictionary:
	for row in snapshot.get("operators", []):
		if row is Dictionary and StringName(row.get("operator", &"")) == operator_id:
			return (row as Dictionary).duplicate(true)
	return {}

func event_kinds(since_seq: int = 0) -> Array:
	var kinds: Array = []
	for ev in event_log:
		if int(ev.get("seq", 0)) > since_seq:
			kinds.append(StringName(ev.get("kind", &"")))
	return kinds

func event_seqs() -> Array:
	var seqs: Array = []
	for ev in event_log:
		seqs.append(int(ev.get("seq", 0)))
	return seqs

func clear_inbox() -> void:
	inbox.clear()
