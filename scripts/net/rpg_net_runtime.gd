class_name RpgNetRuntime
extends Node

## 正常 RPG 会话的联网运行时（挂在 RpgSession 下）：开房（HOST）/ 入房（CLIENT）/ 退出。
## - HOST：房主保留唯一权威 UniverseState（由 RpgSession._process 按真实时间 advance_time 推进），
##   本节点每个 _process 把 RpgAuthoritySession 精确对齐到 state.absolute_tick()：
##   先让 RpgBattleService 各井推进到该绝对 tick，再提交/排序/去重本 tick 输入与业务命令并下发按井快照；
##   RpgAuthorityServer 关闭自带 auto_tick/auto_poll，由本节点手动 poll/flush，不产生第二套时钟。
##   房主本地操作者 "player" 通过服务器本地对等端（local_host，不走 ENet）绑定，平板命令与远程同样走序号+目标版本。
## - CLIENT：不创建也不推进任何本地 UniverseState（RpgSession.state 置空，RpgSession._process 不再推进世界）；
##   只通过 RpgAuthorityClient 接收 welcome/按井实际快照/事件/回执/ShipCommand 回执，写入只读 RpgNetClientView。
##   默认只连回环/显式给出的地址；明文测试令牌只用于本机/LAN 验收，不得用于公网。
const ServerScript := preload("res://scripts/net/rpg_authority_server.gd")
const ClientScript := preload("res://scripts/net/rpg_authority_client.gd")
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const SessionPortScript := preload("res://scripts/net/rpg_session_authority_port.gd")
const ClientViewScript := preload("res://scripts/net/rpg_net_client_view.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")
const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")

signal room_changed(mode: StringName)
signal snapshot_received(snapshot: Dictionary)
signal events_received(events: Array, replay: bool)
signal receipt_received(receipt: Dictionary)
signal ship_ack_received(ack: Dictionary)

const LOCAL_PEER_KEY := "local_host"
const MAX_STEP_CATCHUP := 600

var mode: StringName = &"off"  # off / host / client
var port_number: int = 0
var bind_address: String = ""
var lan_exposed: bool = false
var room_name: String = ""
var host_operator: StringName = &"player"
var last_error: String = ""

## HOST 状态
var port_obj: Variant = null
var session: Variant = null
var server: Variant = null
var battle_service: Variant = null
var state_ref: WeakRef = null
var local_next_seq: int = 0
var local_last_ship_seq: int = 0
var local_welcome: Dictionary = {}
var local_snapshot: Dictionary = {}
var local_events: Array[Dictionary] = []
var local_receipts: Dictionary = {}
## 只分发给发起该命令的界面；退出房间后序号可以重新使用。
var _receipt_callbacks: Dictionary = {}
var _room_generation := 0
var local_ship_acks: Dictionary = {}
var room_tokens: Dictionary = {}
var host_step_count: int = 0
var host_last_target_tick: int = -1
var host_tick_history: Array[int] = []
## 服务端步耗时统计（毫秒）：单 tick 权威会话步（含输入/命令提交/快照构建）与整帧轮询+提交耗时。
var perf_step_ms: Array[float] = []
var perf_frame_ms: Array[float] = []
var perf_ticks: int = 0
var perf_frames: int = 0
var perf_max_ticks_per_frame: int = 0
var perf_catchup_frames: int = 0
var perf_battle_advance_calls: int = 0
var host_session_restored: bool = false

## CLIENT 状态
var client: Variant = null
var view: Variant = null
var client_address: String = "127.0.0.1"
var client_operator: StringName = &""
var client_disconnect_count: int = 0

# ---------------------------------------------------------------------------
# 会话宿主辅助

func _owner_session() -> Variant:
	var p: Variant = get_parent()
	if p != null and p is Object and (p as Object).has_method("net_runtime"):
		return p
	return null

func is_room_active() -> bool:
	return mode == &"host" or mode == &"client"

func is_host() -> bool:
	return mode == &"host"

func is_client() -> bool:
	return mode == &"client"

func is_client_ready() -> bool:
	return mode == &"client" and client != null and client.is_ready()

func client_view() -> Variant:
	return view

func client_order_version() -> int:
	return int(view.orders_next_id) if view != null else 0

func client_order_version_of(order_id: int) -> int:
	return int(view.order_version(order_id)) if view != null else 0

func client_market_version(station: StringName, commodity: StringName) -> int:
	return int(view.market_version(station, commodity)) if view != null else 0

func client_policy_aggregate_version(wells: Array) -> int:
	if view == null:
		return 0
	var total := 0
	for w in wells:
		total += int(view.policy_versions.get(String(w), 0))
	return total

func client_policy_batch_wells(batch_id: int) -> Array:
	return RpgPolicyBook.batch_wells(view.pending_batch(batch_id)) if view != null else []

## 统一版本查询（网关默认 target_version）：房主取真实权威端口当前版本；客户端取只读视图（快照/回执同步）版本。
func market_version_now(station: StringName, commodity: StringName) -> int:
	if is_host():
		return int(port_obj._market_version(station, commodity))
	return client_market_version(station, commodity)

func policy_aggregate_version_now(wells: Array) -> int:
	if is_host():
		return int(port_obj.policy_aggregate_version(wells))
	return client_policy_aggregate_version(wells)

func policy_batch_wells_now(batch_id: int) -> Array:
	if is_host():
		var book: Variant = port_obj.state.governance.policy_book(port_obj.state)
		return RpgPolicyBook.batch_wells(book.find_batch(batch_id))
	return client_policy_batch_wells(batch_id)

func client_garrison_version(station_id: StringName) -> int:
	return int(view.garrison_version(station_id)) if view != null else 0

# ---------------------------------------------------------------------------
# HOST：开房 / 退出

func host_room(opts: Dictionary = {}) -> Dictionary:
	var owner_node: Variant = _owner_session()
	if owner_node == null:
		return _fail("no_session_host", "RpgNetRuntime 未挂在 RpgSession 下")
	var s: Variant = owner_node.state
	if s == null or not (s is Object):
		return _fail("no_state", "请先开始新游戏或读取存档，再开启多人房间")
	leave_room("rehost")
	last_error = ""
	host_session_restored = false
	var p := int(opts.get("port", 43100))
	if p <= 0 or p > 65535:
		return _fail("bad_port", "端口必须为 1~65535")
	var bind_addr := String(opts.get("bind_address", ServerScript.LOOPBACK_BIND))
	if bind_addr.strip_edges().is_empty():
		return _fail("bad_bind", "绑定地址不能为空")
	# 读档后若世界存档带有激活的房主会话快照，默认在恢复权威端口后导入；fresh_host_session=true 可显式开新房。
	var saved_snapshot: Dictionary = {}
	var host_state_obj: RpgHostSessionState = s.host_session
	if host_state_obj.active and not bool(opts.get("fresh_host_session", false)):
		saved_snapshot = host_state_obj.snapshot_data()
		var snap_err := HostSnapshot.validate(saved_snapshot)
		if not snap_err.is_empty():
			return _host_abort("bad_host_session", snap_err)
	var saved_room := ""
	if not saved_snapshot.is_empty():
		saved_room = String((saved_snapshot.runtime as Dictionary).get("room_name", ""))
	var requested_room := String(opts.get("room_name", ""))
	if not saved_room.is_empty() and requested_room.is_empty():
		room_name = saved_room
	else:
		room_name = requested_room if not requested_room.is_empty() else "rpg_room"
	if room_name.is_empty():
		room_name = "rpg_room"
	# 解析房间操作者表：{operator: {token?, well?, ship?, ships?, permissions?, title?}}
	var operators_cfg: Dictionary = {}
	var raw_ops: Variant = opts.get("operators", {})
	if raw_ops is Dictionary:
		for key in (raw_ops as Dictionary):
			var op_id := StringName(String(key))
			if op_id.is_empty() or op_id == host_operator:
				continue
			var entry: Dictionary = raw_ops[key] if raw_ops[key] is Dictionary else {}
			operators_cfg[op_id] = entry
	# 恢复的旧操作者即使本次未列出也必须保留占有；为其生成新令牌并纳入房间令牌表（旧令牌不落盘）。
	if not saved_snapshot.is_empty():
		for restored_id in _snapshot_operator_ids(saved_snapshot):
			if restored_id == host_operator or operators_cfg.has(restored_id):
				continue
			operators_cfg[restored_id] = {}
	# 战斗服务（真实井宿主）与生产端口
	battle_service = RpgBattleService.of(s)
	port_obj = SessionPortScript.new()
	port_obj.room_name = room_name
	var bound: bool = port_obj.bind_session(s, battle_service, {
		"host_operator": host_operator, "host_ship": &"player",
		"offline_damage_per_tick": float(opts.get("offline_damage_per_tick", 0.0)),
		"snapshot_radius": float(opts.get("snapshot_radius", 0.0)),
	})
	if not bound:
		return _host_abort("bind_failed", "真实会话缺少 UniverseState.defense")
	if not saved_snapshot.is_empty():
		if not port_obj.import_state(saved_snapshot.port):
			return _host_abort("bad_host_session", "房主会话端口状态无法恢复")
		port_obj.room_name = room_name
		if not port_obj.operators.has(host_operator):
			_configure_operator_defaults(port_obj, s, host_operator, {"ships": [&"player"],
				"title": String(opts.get("host_title", "房主")), "host_player": true})
		for op_id in operators_cfg:
			if not port_obj.operators.has(op_id):
				_configure_operator_defaults(port_obj, s, op_id, operators_cfg[op_id])
	else:
		_configure_operator_defaults(port_obj, s, host_operator, {"ships": [&"player"],
			"title": String(opts.get("host_title", "房主")), "host_player": true})
		for op_id in operators_cfg:
			_configure_operator_defaults(port_obj, s, op_id, operators_cfg[op_id])
	var tokens: Dictionary = {}
	var local_token := "lh_%d" % (Time.get_ticks_usec() & 0x7fffffff)
	tokens[host_operator] = local_token
	for op_id in operators_cfg:
		var entry: Dictionary = operators_cfg[op_id]
		var tok := String(entry.get("token", ""))
		if tok.is_empty():
			tok = "rk_%d_%s" % [Time.get_ticks_usec() & 0xffffff, String(op_id)]
		tokens[op_id] = tok
	room_tokens = tokens.duplicate()
	session = SessionScript.new()
	session.setup(port_obj, {
		"operator_tokens": tokens, "require_token": true, "allow_new_operators": false,
		"max_operators": maxi(1 + operators_cfg.size(), 8), "allow_takeover": bool(opts.get("allow_takeover", true)),
		"snapshot_interval": int(opts.get("snapshot_interval", 6)), "max_events": int(opts.get("max_events", 1024)),
	})
	if not saved_snapshot.is_empty():
		if not session.import_state(saved_snapshot.session):
			return _host_abort("bad_host_session", "房主会话状态无法恢复：" + String(session.last_error))
		_restore_runtime_meta(saved_snapshot.runtime)
		host_session_restored = true
	session.align_tick(int(s.absolute_tick()) if s.has_method("absolute_tick") else 0)
	server = ServerScript.new()
	server.name = "RpgAuthorityServer"
	add_child(server)
	var started: Dictionary = server.start(session, p, {"bind_address": bind_addr, "auto_tick": false, "auto_poll": false,
		"max_clients": maxi(2, operators_cfg.size() + 2)})
	if not bool(started.get("ok", false)):
		var code := String(started.get("code", "bind_failed"))
		var reason := String(started.get("reason", "端口绑定失败"))
		return _host_abort(code, reason)
	server.local_peer_key = LOCAL_PEER_KEY
	port_number = p
	bind_address = String(started.get("bind", bind_addr))
	lan_exposed = bool(started.get("lan", false))
	state_ref = weakref(s)
	# 本地房主对等端绑定（不走 ENet；出站消息进入 server.local_outbox）。
	var local_bind: Dictionary = session.bind_peer(LOCAL_PEER_KEY, {"t": "hello", "v": Protocol.VERSION,
		"operator": String(host_operator), "token": local_token, "last_event_seq": 0, "client": "host_local"})
	if not bool(local_bind.get("ok", false)):
		return _host_abort(String(local_bind.get("code", "local_bind_failed")), "房主本地操作者绑定失败")
	server.flush_outbox()
	_drain_local_outbox()
	mode = &"host"
	host_step_count = 0
	host_last_target_tick = -1
	host_tick_history.clear()
	perf_step_ms.clear()
	perf_frame_ms.clear()
	perf_ticks = 0
	perf_frames = 0
	perf_max_ticks_per_frame = 0
	perf_catchup_frames = 0
	perf_battle_advance_calls = 0
	host_state_obj.bind_runtime(self)
	room_changed.emit(mode)
	var op_names: Array = []
	for op_id in operators_cfg:
		op_names.append(String(op_id))
	return {"ok": true, "mode": "host", "port": port_number, "bind": bind_address, "lan": lan_exposed,
		"room_name": room_name, "host_operator": String(host_operator), "operators": op_names,
		"operator_tokens": room_tokens.duplicate(), "tick": int(session.tick), "restored": host_session_restored,
		"queued_commands": int(session.queued_count()), "event_seq": int(session.event_seq)}

func _configure_operator_defaults(port: Variant, s: Variant, op_id: StringName, entry: Dictionary) -> void:
	var well_raw := String(entry.get("well", ""))
	var well_id := StringName(well_raw) if not well_raw.is_empty() else StringName(s.current_well_id)
	var ships: Array = []
	if entry.get("ship", null) != null and not String(entry.ship).is_empty():
		ships.append(StringName(String(entry.ship)))
	if entry.get("ships", null) is Array:
		for sid in entry.ships:
			var sid_name := StringName(String(sid))
			if not sid_name.is_empty() and not ships.has(sid_name):
				ships.append(sid_name)
	if ships.is_empty():
		ships.append(StringName(String(op_id) + "_ship"))
	var cfg := {"well": well_id, "ships": ships, "ship": ships[0],
		"permissions": entry.get("permissions", [&"all"]), "title": String(entry.get("title", String(op_id)))}
	if bool(entry.get("host_player", false)):
		cfg["host_player"] = true
	# 市场交易/政策访问与远程操作者初始钱包/货舱配置（独立于 operators 记录存放，不进 host_session 端口快照键集）；
	# 房间配置不接受 docked_station：实际靠泊/泊位只能由来宾飞行后经权威 dock/undock 校验并随 host_session 持久化。
	for extra_key in ["credits", "cargo", "cargo_capacity"]:
		if entry.has(extra_key):
			cfg[extra_key] = entry[extra_key]
	port.configure_operator(op_id, cfg)

func _snapshot_operator_ids(snapshot: Dictionary) -> Array:
	var found := {}
	var sess: Variant = snapshot.get("session", null)
	if sess is Dictionary and sess.get("operators", null) is Dictionary:
		for key in sess.operators:
			if Protocol.valid_operator_id(String(key)):
				found[StringName(String(key))] = true
	var port_data: Variant = snapshot.get("port", null)
	if port_data is Dictionary and port_data.get("data", null) is Dictionary:
		var kind := String(port_data.get("kind", ""))
		var data: Dictionary = port_data.data
		var ops: Variant = null
		if kind == "session" and data.get("defense", null) is Dictionary:
			ops = (data.defense as Dictionary).get("operators", null)
		elif data.get("operators", null) is Dictionary:
			ops = data.operators
		if ops is Dictionary:
			for key in ops:
				if Protocol.valid_operator_id(String(key)):
					found[StringName(String(key))] = true
	var out: Array = found.keys()
	out.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return out

func _restore_runtime_meta(meta: Dictionary) -> void:
	local_next_seq = int(meta.get("local_next_seq", 0))
	local_last_ship_seq = int(meta.get("local_last_ship_seq", 0))
	local_receipts.clear()
	if session != null and session.receipts.has(host_operator):
		var table: Dictionary = session.receipts[host_operator]
		for seq_key in table:
			local_receipts[int(seq_key)] = (table[seq_key] as Dictionary).duplicate(true)

## 导出当前房主会话快照（纯数据、不含凭据）；供 RpgHostSessionState/RpgSaveStore 存档接线与独立测试使用。
func export_host_session() -> Dictionary:
	if mode != &"host" or session == null or port_obj == null:
		return {}
	return HostSnapshot.capture(session, port_obj, {"host_operator": host_operator, "room_name": room_name,
		"local_next_seq": local_next_seq, "local_last_ship_seq": local_last_ship_seq})

## 导入房主会话快照到当前已创建端口/会话的运行时（先端口权威占用，再会话去重/队列/事件序号）；不含凭据。
func import_host_session(data: Dictionary) -> Dictionary:
	if mode != &"host" or session == null or port_obj == null:
		return _fail("not_host", "当前不是房主房间")
	if session.is_stepping(): return _fail("tick_in_progress", "正在提交本帧命令")
	var err := HostSnapshot.validate(data)
	if not err.is_empty():
		return _fail("bad_host_session", err)
	if not port_obj.import_state(data.port):
		return _fail("bad_host_session", "房主会话端口状态无法恢复")
	port_obj.room_name = room_name
	if not session.import_state(data.session):
		return _fail("bad_host_session", "房主会话状态无法恢复：" + String(session.last_error))
	_restore_runtime_meta(data.runtime)
	host_session_restored = true
	return {"ok": true, "restored": true, "tick": int(session.tick), "queued_commands": int(session.queued_count()),
		"event_seq": int(session.event_seq)}

func export_host_state() -> Dictionary:
	return export_host_session()

func import_host_state(data: Dictionary) -> Dictionary:
	return import_host_session(data)

func capture_host_session() -> Dictionary:
	return export_host_session()

func restore_host_session(data: Dictionary) -> Dictionary:
	return import_host_session(data)

func _host_abort(code: String, reason: String) -> Dictionary:
	if server != null:
		server.stop()
		server.queue_free()
		server = null
	if port_obj != null:
		port_obj.cleanup()
		port_obj = null
	session = null
	battle_service = null
	state_ref = null
	mode = &"off"
	last_error = "%s: %s" % [code, reason]
	return {"ok": false, "code": code, "reason": reason}

## 房主自己的业务命令（平板等）：与远程同样进入权威会话（序号单调、command_id 幂等、目标版本校验），
## 结果通过本地对等端出站队列在后续 _process 或下次 tick 以回执返回。
func submit_ui_command(kind: StringName, payload: Dictionary, target_version: int, opts: Dictionary = {}) -> Dictionary:
	if mode == &"host":
		return _submit_local_command(kind, payload, target_version, opts)
	if mode == &"client":
		if client == null or not client.is_ready():
			return {"ok": false, "code": "not_connected", "reason": "尚未加入房间"}
		var res: Dictionary = client.send_command(kind, payload, target_version, opts)
		if bool(res.get("ok", false)):
			return _queued_request(res.seq, kind, client_operator, target_version)
		return {"ok": false, "code": String(res.get("code", "send_failed")), "reason": "发送失败"}
	return {"ok": false, "code": "not_in_room", "reason": "当前为单机会话，未加入多人房间"}

func _submit_local_command(kind: StringName, payload: Dictionary, target_version: int, opts: Dictionary = {}) -> Dictionary:
	if session == null or server == null:
		return {"ok": false, "code": "not_host", "reason": "房间未开启"}
	var seq := int(opts.get("seq", local_next_seq + 1))
	if seq <= 0:
		return {"ok": false, "code": "bad_seq", "reason": "序号必须为正整数"}
	var env := {"t": "cmd", "v": Protocol.VERSION, "seq": seq, "kind": kind, "target_version": target_version,
		"payload": payload.duplicate(true)}
	if opts.has("command_id"):
		env["command_id"] = String(opts.command_id)
	var res: Dictionary = session.receive_command(LOCAL_PEER_KEY, env)
	# 先对齐序号，再通知可能同步提交下一条命令的监听者。格式错误不占用序号。
	local_next_seq = maxi(local_next_seq, int(session.last_seq.get(host_operator, 0)))
	if res.get("duplicate", false):
		local_next_seq = maxi(local_next_seq, seq)
	if res.get("pending", false):
		return _queued_request(res.duplicate_original_seq, res.kind, host_operator, res.target_version)
	if res.get("queued", false):
		return _queued_request(seq, kind, host_operator, target_version)
	server.flush_outbox()
	_drain_local_outbox()
	return res

func _queued_request(seq: int, kind: StringName, operator: StringName, version: int) -> Dictionary:
	return {"ok": true, "queued": true, "seq": seq, "code": "queued", "operator": operator, "kind": kind,
		"target_version": version, "room_generation": _room_generation}

func watch_receipt(request: Dictionary, callback: Callable) -> bool:
	if request.get("room_generation") != _room_generation:
		return false
	var entry: Dictionary = _receipt_callbacks.get_or_add(request.seq, {"kind": request.kind, "operator": request.operator, "callbacks": []})
	if entry.kind != request.kind or entry.operator != request.operator:
		return false
	if not entry.callbacks.has(callback):
		entry.callbacks.append(callback)
	return true

func _notify_receipt(msg: Dictionary) -> void:
	var seq := int(msg.get("seq", 0))
	var entry: Dictionary = _receipt_callbacks.get(seq, {})
	if not entry.is_empty() and msg.get("kind") == entry.kind and msg.get("operator") == entry.operator:
		var pending := bool(msg.get("pending", false))
		var original := int(msg.get("duplicate_original_seq", seq))
		if not pending or original != seq:
			_receipt_callbacks.erase(seq)
			var generation := _room_generation
			for callback: Callable in entry.callbacks:
				if generation != _room_generation:
					return
				if pending:
					# 换序号重试只收到 pending，最终回执仍使用首次提交的序号。
					watch_receipt({"seq": original, "kind": entry.kind, "operator": entry.operator, "room_generation": generation}, callback)
				elif callback.is_valid():
					callback.call(msg)
	receipt_received.emit(msg)

func _drain_local_outbox() -> void:
	if server == null:
		return
	var source: Node = server
	var rows: Array = server.take_local_outbox()
	for msg in rows:
		if source != server:
			break
		if msg is Dictionary:
			_handle_local_message(msg)

func _handle_local_message(msg: Dictionary) -> void:
	var t := String(msg.get("t", ""))
	match t:
		"welcome":
			if bool(msg.get("ok", false)):
				local_welcome = msg.duplicate(true)
				local_next_seq = maxi(local_next_seq, int(msg.get("next_seq", 1)) - 1)
				local_last_ship_seq = maxi(local_last_ship_seq, int(msg.get("next_ship_seq", 1)) - 1)
		"snapshot":
			local_snapshot = msg.duplicate(true)
			snapshot_received.emit(msg)
		"receipt":
			if not bool(msg.get("pending", false)):
				local_receipts[int(msg.get("seq", 0))] = msg.duplicate(true)
			_notify_receipt(msg)
		"events":
			var rows: Array = msg.get("events", []) if msg.get("events", []) is Array else []
			for ev in rows:
				if ev is Dictionary:
					local_events.append((ev as Dictionary).duplicate(true))
			events_received.emit(rows, bool(msg.get("replay", false)))
		"ship_ack":
			local_ship_acks[int(msg.get("seq", 0))] = msg.duplicate(true)
			ship_ack_received.emit(msg)
		"error":
			last_error = "%s: %s" % [String(msg.get("code", "")), String(msg.get("reason", ""))]

## 房主为本地玩家舰提交 ShipCommand（测试/本机输入可选走同一权威校验；真实本地驾驶仍由 PlayerMousePilot 直接读输入）。
func submit_local_ship_input(ship_id: StringName, input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	if mode != &"host" or session == null:
		return {"ok": false, "code": "not_host"}
	var seq := int(opts.seq) if opts.has("seq") else local_last_ship_seq + 1
	if seq <= 0:
		return {"ok": false, "code": "bad_seq"}
	var res: Dictionary = session.receive_ship_input(LOCAL_PEER_KEY, {"t": "ship", "v": Protocol.VERSION, "seq": seq,
		"ship": ship_id, "input": ShipInput.sanitize(input)})
	server.flush_outbox()
	_drain_local_outbox()
	if bool(res.get("queued", false)):
		local_last_ship_seq = maxi(local_last_ship_seq, seq)
		return {"ok": true, "queued": true, "seq": seq, "code": "queued"}
	local_last_ship_seq = maxi(local_last_ship_seq, seq)
	return res

# ---------------------------------------------------------------------------
# CLIENT：入房 / 重连 / 发送

func join_room(address: String, p_port: int, operator: String, token: String = "", opts: Dictionary = {}) -> Dictionary:
	var owner_node: Variant = _owner_session()
	if owner_node == null:
		return _fail("no_session_host", "RpgNetRuntime 未挂在 RpgSession 下")
	var addr := address.strip_edges()
	if addr.is_empty():
		addr = "127.0.0.1"
	if not Protocol.valid_operator_id(operator):
		return _fail("bad_operator", "操作者 ID 无效（仅小写字母/数字/下划线，1~24 字符）")
	if token.length() > Protocol.MAX_TOKEN_LEN:
		return _fail("bad_token", "加入令牌过长")
	if p_port <= 0 or p_port > 65535:
		return _fail("bad_port", "端口必须为 1~65535")
	leave_room("rejoin")
	last_error = ""
	# 客户端不保留、不推进本地权威世界：加入前清空本地会话状态（RpgSession._process 随之不再推进任何世界）。
	if owner_node.state != null:
		owner_node.set("state", null)
	owner_node.set("net_client_active", true)
	view = ClientViewScript.new()
	view.prepare_join(StringName(operator))
	client = ClientScript.new()
	client.name = "RpgAuthorityClient"
	add_child(client)
	client.set_process(false)
	client.message_received.connect(_on_client_message)
	client.connection_changed.connect(_on_client_connection)
	var res: Dictionary = client.connect_to(addr, p_port, operator, token, {"auto_poll": false, "client": String(opts.get("client", "rpg-client"))})
	if not bool(res.get("ok", false)):
		var code := String(res.get("code", "connect_failed"))
		var reason := String(res.get("reason", "连接失败"))
		client.queue_free()
		client = null
		view = null
		owner_node.set("net_client_active", false)
		return _fail(code, reason)
	mode = &"client"
	client_address = addr
	port_number = p_port
	bind_address = addr
	lan_exposed = not ServerScript.is_loopback_address(addr)
	client_operator = StringName(operator)
	room_name = String(opts.get("room_name", ""))
	client_disconnect_count = 0
	room_changed.emit(mode)
	return {"ok": true, "mode": "client", "address": addr, "port": p_port, "operator": operator, "lan": lan_exposed}

func _on_client_connection(connected: bool) -> void:
	if not connected:
		_clear_receipts()
		if view != null:
			view.apply_disconnected()

func reconnect_room() -> Dictionary:
	if mode != &"client" or client == null:
		return {"ok": false, "code": "not_client", "reason": "未加入房间"}
	var res: Dictionary = client.reconnect({"auto_poll": false})
	if bool(res.get("ok", false)):
		last_error = ""
		_on_client_connection(false)
		client_disconnect_count += 1
	return res

## 模拟网络硬断线（保留客户端 last_event_seq/事件日志等，用于验证断线托管与重连先快照后补事件）。
func hard_disconnect_client() -> void:
	if mode != &"client" or client == null:
		return
	client.hard_disconnect()
	client_disconnect_count += 1
	_on_client_connection(false)

func _on_client_message(msg: Dictionary) -> void:
	if view == null:
		return
	var t := String(msg.get("t", ""))
	match t:
		"welcome":
			if bool(msg.get("ok", false)):
				view.apply_welcome(msg)
				client_operator = StringName(msg.get("operator", client_operator))
				view.operator_id = client_operator
			else:
				last_error = "%s: %s" % [String(msg.get("code", "rejected")), String(msg.get("reason", ""))]
		"snapshot":
			view.apply_snapshot(msg)
			snapshot_received.emit(msg)
		"events":
			var added: Array = view.apply_events(msg)
			events_received.emit(added, bool(msg.get("replay", false)))
		"receipt":
			view.apply_receipt(msg)
			_notify_receipt(msg)
		"ship_ack":
			view.apply_ship_ack(msg)
			ship_ack_received.emit(msg)
		"kicked":
			_on_client_connection(false)
			last_error = "kicked: " + String(msg.get("reason", ""))
		"error":
			last_error = "%s: %s" % [String(msg.get("code", "")), String(msg.get("reason", ""))]

func send_ship_command(ship_id: StringName, input: Dictionary, opts: Dictionary = {}) -> Dictionary:
	if mode != &"client" or client == null:
		return {"ok": false, "code": "not_client", "reason": "仅入房客户端可发送 ShipCommand"}
	var res: Dictionary = client.send_ship_input(ship_id, ShipInput.sanitize(input), opts)
	if not bool(res.get("ok", false)):
		last_error = "send_ship_input: " + String(res.get("code", "failed"))
	return res

func submit_command(kind: StringName, payload: Dictionary, target_version: int, opts: Dictionary = {}) -> Dictionary:
	return submit_ui_command(kind, payload, target_version, opts)

## 战果/经济结果发布接口（供战斗/世界运行时 worker 在权威端调用，仅房主生效）：
## 把一条已由权威世界确认的结果（如 ship_destroyed / convoy_lost / trade_settled / policy_effect）写入可靠事件环，
## 同井在线操作者实时收到 events 帧，重连按 last_event_seq 回放（缺口则降级全量快照），并标记该井脏以尽快下发按井快照。
## 返回公开事件副本；非房主或会话未就绪返回空字典。payload 必须是协议允许的纯数据（字符串/数字/布尔/Vector2/数组/字典）。
func publish_event(kind: StringName, well_id: StringName = &"", payload: Dictionary = {}, targets: Array = []) -> Dictionary:
	if mode != &"host" or session == null:
		return {}
	var ev: Dictionary = session.record_event(kind, well_id, payload, targets)
	if server != null:
		server.flush_outbox()
		_drain_local_outbox()
	return Protocol.public_event(ev)

# ---------------------------------------------------------------------------
# 退出

func _clear_receipts() -> void:
	_room_generation += 1
	_receipt_callbacks.clear()

func leave_room(reason: String = "user") -> void:
	if mode == &"off" and server == null and client == null and port_obj == null:
		return
	var was := mode
	if was == &"host" and state_ref != null:
		var host_state: UniverseState = state_ref.get_ref()
		if host_state: host_state.host_session.deactivate(self)
	if server != null:
		server.stop()
		server.queue_free()
		server = null
	if client != null:
		client.close()
		client.queue_free()
		client = null
	if port_obj != null:
		port_obj.cleanup()
		port_obj = null
	var owner_node: Variant = _owner_session()
	if owner_node != null and owner_node.get("net_client_active") != false:
		owner_node.set("net_client_active", false)
	session = null
	battle_service = null
	state_ref = null
	view = null
	mode = &"off"
	port_number = 0
	bind_address = ""
	lan_exposed = false
	room_name = ""
	client_address = "127.0.0.1"
	client_operator = &""
	local_next_seq = 0
	local_last_ship_seq = 0
	local_welcome = {}
	local_snapshot = {}
	local_events.clear()
	_clear_receipts()
	local_receipts.clear()
	local_ship_acks.clear()
	room_tokens.clear()
	host_step_count = 0
	host_last_target_tick = -1
	host_tick_history.clear()
	host_session_restored = false
	host_operator = &"player"
	if was != &"off" or reason.is_empty():
		room_changed.emit(&"off")

func _exit_tree() -> void:
	leave_room("exit")

# ---------------------------------------------------------------------------
# 每帧驱动

func _process(_delta: float) -> void:
	if mode == &"host":
		_host_poll_and_step()
	elif mode == &"client":
		if client != null:
			client.poll()

## 房主唯一权威时钟步进：会话 tick 跟随 UniverseState.absolute_tick()；每 tick 先推进真实井宿主再提交输入/命令/快照。
func _host_poll_and_step() -> void:
	if server == null or session == null:
		return
	var s: Variant = state_ref.get_ref() if state_ref != null else null
	if s == null or not is_instance_valid(s):
		return
	var frame_start := Time.get_ticks_usec()
	server.poll_now()
	var target := int(s.absolute_tick()) if s.has_method("absolute_tick") else int(session.tick) + 1
	var stepped := 0
	if target > int(session.tick):
		var from_tick := int(session.tick)
		if target - from_tick > MAX_STEP_CATCHUP:
			# 大跨度（读档/长时间暂停）：不补跑历史，直接对齐到当前绝对 tick。
			session.align_tick(target)
			if battle_service != null and battle_service.has_method("advance_clock") and int(battle_service.now_tick) < target:
				battle_service.advance_clock(s, target)
				perf_battle_advance_calls += 1
			perf_catchup_frames += 1
			host_step_count += 1
			host_last_target_tick = target
		else:
			for t in range(from_tick + 1, target + 1):
				# 世界运行时（或场景物理兜底）已把战场宿主推进到该绝对 tick 时不再重复调用，避免双跑世界桥前后同步。
				if battle_service != null and battle_service.has_method("advance_clock") and int(battle_service.now_tick) < t:
					battle_service.advance_clock(s, t)
					perf_battle_advance_calls += 1
				var step_start := Time.get_ticks_usec()
				session.advance_tick(t)
				_record_perf_step(float(Time.get_ticks_usec() - step_start) / 1000.0)
				stepped += 1
				host_step_count += 1
			host_last_target_tick = target
			host_tick_history.append(target)
			if host_tick_history.size() > 64:
				host_tick_history.pop_front()
	server.flush_outbox()
	_drain_local_outbox()
	perf_frames += 1
	perf_max_ticks_per_frame = maxi(perf_max_ticks_per_frame, stepped)
	_record_perf_frame(float(Time.get_ticks_usec() - frame_start) / 1000.0)

const PERF_SAMPLE_LIMIT := 1200

func _record_perf_step(ms: float) -> void:
	perf_ticks += 1
	perf_step_ms.append(ms)
	if perf_step_ms.size() > PERF_SAMPLE_LIMIT:
		perf_step_ms.pop_front()

func _record_perf_frame(ms: float) -> void:
	perf_frame_ms.append(ms)
	if perf_frame_ms.size() > PERF_SAMPLE_LIMIT:
		perf_frame_ms.pop_front()

func _perf_stats(samples: Array[float]) -> Dictionary:
	if samples.is_empty():
		return {"avg_ms": 0.0, "max_ms": 0.0, "p95_ms": 0.0, "samples": 0}
	var sorted: Array[float] = samples.duplicate()
	sorted.sort()
	var total := 0.0
	for v in sorted:
		total += v
	var idx := clampi(int(ceil(float(sorted.size()) * 0.95)) - 1, 0, sorted.size() - 1)
	return {"avg_ms": total / float(sorted.size()), "max_ms": sorted[sorted.size() - 1], "p95_ms": sorted[idx], "samples": sorted.size()}

## 服务端步耗时/帧耗时汇总（供房主诊断、房间页与多进程验收读取）。
func perf_summary() -> Dictionary:
	var step := _perf_stats(perf_step_ms)
	var frame := _perf_stats(perf_frame_ms)
	var elapsed_s := 0.0
	if perf_frames > 0 and perf_ticks > 0:
		elapsed_s = float(perf_ticks) / 60.0
	return {"ticks": perf_ticks, "frames": perf_frames, "step_avg_ms": step.avg_ms, "step_max_ms": step.max_ms,
		"step_p95_ms": step.p95_ms, "step_samples": step.samples, "frame_avg_ms": frame.avg_ms,
		"frame_max_ms": frame.max_ms, "frame_p95_ms": frame.p95_ms, "max_ticks_per_frame": perf_max_ticks_per_frame,
		"catchup_frames": perf_catchup_frames, "battle_advance_calls": perf_battle_advance_calls,
		"expected_seconds_at_60hz": elapsed_s}

# ---------------------------------------------------------------------------
# 查询/诊断

func room_summary() -> Dictionary:
	var out := {"mode": String(mode), "active": is_room_active(), "port": port_number, "bind": bind_address,
		"lan": lan_exposed, "room_name": room_name, "host_operator": String(host_operator), "last_error": last_error}
	if mode == &"host" and session != null and server != null:
		var s: Variant = state_ref.get_ref() if state_ref != null else null
		out["tick"] = int(session.tick)
		out["state_tick"] = int(s.absolute_tick()) if s != null and s.has_method("absolute_tick") else -1
		out["online_operators"] = _session_online_ops()
		out["connections"] = int(server.connection_count())
		out["stats"] = (session.stats as Dictionary).duplicate(true)
		out["network"] = (server.network_stats as Dictionary).duplicate(true)
		out["operators"] = _session_operator_rows()
		out["ships"] = local_snapshot.get("ships", [])
		out["snapshot"] = local_snapshot
		out["receipts"] = local_receipts.size()
		out["ship_acks"] = local_ship_acks.size()
		out["events"] = local_events.size()
		out["orders_next_id"] = int(local_snapshot.get("orders_next_id", 0))
		out["perf"] = perf_summary()
	elif mode == &"client" and view != null and client != null:
		out["tick"] = int(view.tick)
		out["well"] = String(view.well)
		out["ready"] = bool(view.ready)
		out["connected"] = bool(client.state in [&"connected", &"ready"])
		out["client_state"] = String(client.state)
		out["operator"] = String(view.operator_id)
		out["ships"] = view.ships
		out["operators"] = view.operators
		out["snapshot"] = view.snapshot
		out["orders_next_id"] = int(view.orders_next_id)
		out["garrison_versions"] = view.garrison_versions.duplicate(true)
		out["markets"] = view.markets.duplicate(true)
		out["market_versions"] = view.market_versions.duplicate(true)
		out["policy_versions"] = view.policy_versions.duplicate(true)
		out["policy_state"] = view.policy_state.duplicate(true)
		out["pending_batches"] = view.pending_batches.duplicate(true)
		out["wallet"] = int(view.wallet)
		out["cargo"] = view.cargo.duplicate(true)
		out["cargo_capacity"] = int(view.cargo_capacity)
		out["used_cargo"] = int(view.used_cargo)
		out["docked_station"] = String(view.docked_station)
		out["berth"] = int(view.berth)
		out["clock_cycle"] = int(view.clock_cycle)
		out["events"] = view.events.size()
		out["receipts"] = view.receipts.size()
		out["ship_acks"] = view.ship_acks.size()
		out["replay_events"] = int(view.replay_events)
		out["disconnect_count"] = client_disconnect_count
		out["last_receipt"] = view.last_receipt()
		out["last_ship_ack"] = view.last_ship_ack()
	return out

func _session_online_ops() -> Array:
	var out: Array = []
	if session == null:
		return out
	for oid in session.operators:
		if bool(session.operators[oid].get("online", false)):
			out.append(String(oid))
	out.sort()
	return out

func _session_operator_rows() -> Array:
	var out: Array = []
	if session == null:
		return out
	var ids: Array = session.operators.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for oid in ids:
		var op: Dictionary = session.operators[oid]
		out.append({"operator": StringName(oid), "online": bool(op.get("online", false)),
			"well": StringName(op.get("well", &"")), "ship": StringName(op.get("ship", &"")),
			"control": StringName(op.get("control_mode", &"player"))})
	return out

func _fail(code: String, reason: String) -> Dictionary:
	last_error = "%s: %s" % [code, reason]
	return {"ok": false, "code": code, "reason": reason}
