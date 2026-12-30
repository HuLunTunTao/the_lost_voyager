class_name RpgHostSessionSnapshot
extends RefCounted

## 房主会话快照的纯数据编解码与严格校验（主计划第 7 节）。
## 快照只保存权威会话/端口占用状态：未提交命令、回执去重表、事件序号与事件环、操作者与跨井占有；
## 不保存任何凭据（令牌、本地令牌、房间令牌表、连接 peer 键），读取时拒绝含凭据字段的数据。
## 存档接线（RpgSaveStore/RpgSaveValidation）与网络运行时（RpgNetRuntime）共用本模块。

const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

const VERSION := 1
const MAX_DEPTH := 16
const MAX_VALUES := 400000
const MAX_KEYS := 512
const MAX_ARRAY := 8192
const MAX_STRING := 1024
const MAX_NAME := 64
const MAX_QUEUE := 4096
const MAX_OPERATORS := 64
const MAX_SHIP_ENTITIES := 8192
const FORBIDDEN_KEYS := ["token", "operator_tokens", "room_tokens", "local_token", "tokens", "auth_token", "secret", "password"]
const TOP_KEYS := ["version", "session", "port", "runtime"]
const SESSION_KEYS := ["version", "tick", "options", "operators", "receipts", "command_ids", "last_seq",
	"last_ship_seq", "queue", "events", "event_seq", "oldest_event_seq", "recv_order", "snapshot_serial"]
const OPTION_KEYS := ["max_operators", "allow_new_operators", "require_token", "allow_takeover",
	"snapshot_interval", "max_events", "max_receipts"]
const OPERATOR_KEYS := ["operator", "online", "well", "ship", "control_mode", "online_since_tick",
	"disconnected_tick", "connected_count", "last_event_seq", "last_seen_tick"]
const RECEIPT_KEYS := ["t", "v", "seq", "operator", "kind", "target_version", "duplicate", "pending", "ok",
	"code", "reason", "tick", "event_seq", "result", "state"]
const RECEIPT_OPTIONAL_KEYS := ["command_id", "duplicate_original_seq"]
const EVENT_KEYS := ["seq", "tick", "kind", "well", "payload", "targets"]
const RUNTIME_KEYS := ["host_operator", "room_name", "local_next_seq", "local_last_ship_seq"]
const PORT_KINDS := ["base", "memory", "defense", "session"]
const DEFENSE_OPERATOR_KEYS := ["operator", "well", "ship", "ships", "permissions", "control_mode"]
const DEFENSE_OPERATOR_OPTIONAL := ["host_player", "title"]
const GUEST_ECONOMY_KEYS := ["wallet", "cargo", "cargo_capacity", "docked_station", "berth"]
const GUEST_SHIP_KEYS := ["operator", "well", "entity_id", "name", "team", "position", "rotation", "rotation_node",
	"velocity", "hp", "shield", "since_last_hit", "cooling_remaining", "overheated", "weapons_armed", "weapons",
	"dead", "death_event_sent"]
const GUEST_SHIP_WEAPON_KEYS := ["ammo", "cooldown_left", "can_fire", "regen_bank", "sustain_left", "damage_accum", "firing_team"]
const SESSION_PORT_KEYS := ["defense", "host_operator", "host_ship", "room_name"]
const SESSION_PORT_OPTIONAL := ["guest_economy", "market_versions", "guest_ships"]
const MAX_WALLET := 1000000000000
const MAX_CARGO_CAPACITY := 1000000
const MAX_CARGO_STACK := 1000000
const MAX_BERTH_INDEX := 63
const MAX_MARKET_VERSION := 1000000000
const MAX_SHIP_HP := 1000000
const MAX_SHIP_SHIELD := 1000000.0
const MAX_SHIP_AMMO := 1000000

static func capture(session: Variant, port: Variant, runtime: Dictionary = {}) -> Dictionary:
	if session == null or port == null:
		return {}
	var state: Dictionary = session.export_state()
	if state.is_empty(): return {}
	var meta := {
		"host_operator": StringName(runtime.get("host_operator", &"player")),
		"room_name": String(runtime.get("room_name", "")),
		"local_next_seq": int(runtime.get("local_next_seq", 0)),
		"local_last_ship_seq": int(runtime.get("local_last_ship_seq", 0)),
	}
	return {"version": VERSION, "session": state, "port": port.export_state(), "runtime": meta}

## 完整快照校验：成功返回空串，失败返回具体原因。
static func validate(data: Variant) -> String:
	if not data is Dictionary:
		return "host_session_not_dict"
	var dict: Dictionary = data
	var err := _check_keys(dict, TOP_KEYS, [], "host_session")
	if not err.is_empty():
		return err
	if not _is_int(dict.version) or int(dict.version) != VERSION:
		return "host_session_version"
	err = validate_session(dict.session)
	if not err.is_empty():
		return err
	err = validate_port(dict.port)
	if not err.is_empty():
		return err
	err = validate_runtime(dict.runtime)
	if not err.is_empty():
		return err
	return ""

static func validate_runtime(data: Variant) -> String:
	if not data is Dictionary:
		return "runtime_not_dict"
	var dict: Dictionary = data
	var err := _check_keys(dict, RUNTIME_KEYS, [], "runtime")
	if not err.is_empty():
		return err
	if not _valid_operator_id(dict.host_operator):
		return "runtime_host_operator"
	if not (dict.room_name is String) or String(dict.room_name).length() > 512:
		return "runtime_room_name"
	if not _is_int(dict.local_next_seq) or int(dict.local_next_seq) < 0:
		return "runtime_local_next_seq"
	if not _is_int(dict.local_last_ship_seq) or int(dict.local_last_ship_seq) < 0:
		return "runtime_local_last_ship_seq"
	return ""

static func validate_session(data: Variant) -> String:
	if not data is Dictionary:
		return "session_not_dict"
	var dict: Dictionary = data
	var err := _check_keys(dict, SESSION_KEYS, [], "session")
	if not err.is_empty():
		return err
	var plain_state := {"budget": MAX_VALUES, "error": ""}
	if not _plain(dict, 0, plain_state):
		return plain_state.error
	if not _is_int(dict.version) or int(dict.version) != VERSION:
		return "session_version"
	if not _is_int(dict.tick) or int(dict.tick) < 0:
		return "session_tick"
	var tick := int(dict.tick)
	if not _is_int(dict.recv_order) or int(dict.recv_order) < 0:
		return "session_recv_order"
	if not _is_int(dict.snapshot_serial) or int(dict.snapshot_serial) < 0:
		return "session_snapshot_serial"
	if not _is_int(dict.event_seq) or int(dict.event_seq) < 0:
		return "session_event_seq"
	var event_seq := int(dict.event_seq)
	if not _is_int(dict.oldest_event_seq) or int(dict.oldest_event_seq) < 1:
		return "session_oldest_event_seq"
	# 选项（不含 operator_tokens；凭据由 host_room 重开时重新注入）
	if not dict.options is Dictionary:
		return "session_options"
	var options: Dictionary = dict.options
	err = _check_keys(options, OPTION_KEYS, [], "session_options")
	if not err.is_empty():
		return err
	if not _is_int(options.max_operators) or int(options.max_operators) < 1 or int(options.max_operators) > MAX_OPERATORS:
		return "session_option_max_operators"
	if not (options.allow_new_operators is bool) or not (options.require_token is bool) or not (options.allow_takeover is bool):
		return "session_option_bool"
	if not _is_int(options.snapshot_interval) or int(options.snapshot_interval) < 1:
		return "session_option_snapshot_interval"
	if not _is_int(options.max_events) or int(options.max_events) < 4 or int(options.max_events) > MAX_ARRAY:
		return "session_option_max_events"
	if not _is_int(options.max_receipts) or int(options.max_receipts) < 8 or int(options.max_receipts) > 1024:
		return "session_option_max_receipts"
	# 操作者（唯一 ID、位置/舰船引用、控制方式、时间）
	if not dict.operators is Dictionary:
		return "session_operators"
	var operators: Dictionary = dict.operators
	if operators.size() > mini(MAX_OPERATORS, int(options.max_operators)):
		return "session_operators_limit"
	for op_key in operators:
		if not _valid_operator_id(op_key):
			return "session_operator_id"
		var op_id := StringName(String(op_key))
		var op: Variant = operators[op_key]
		if not op is Dictionary:
			return "session_operator_record"
		var row: Dictionary = op
		err = _check_keys(row, OPERATOR_KEYS, [], "session_operator")
		if not err.is_empty():
			return err
		if not _valid_operator_id(row.operator) or StringName(String(row.operator)) != op_id:
			return "session_operator_identity"
		if not (row.online is bool):
			return "session_operator_online"
		if not _name_ok(row.well, true) or not _name_ok(row.ship, true):
			return "session_operator_location"
		if not _name_ok(row.control_mode, false):
			return "session_operator_control"
		if not _is_int(row.online_since_tick) or int(row.online_since_tick) < 0 or int(row.online_since_tick) > tick:
			return "session_operator_online_since"
		if not _is_int(row.disconnected_tick) or int(row.disconnected_tick) < -1 or int(row.disconnected_tick) > tick:
			return "session_operator_disconnected_tick"
		if not _is_int(row.connected_count) or int(row.connected_count) < 0:
			return "session_operator_connected_count"
		if not _is_int(row.last_event_seq) or int(row.last_event_seq) < 0 or int(row.last_event_seq) > event_seq:
			return "session_operator_last_event_seq"
		if not _is_int(row.last_seen_tick) or int(row.last_seen_tick) < 0 or int(row.last_seen_tick) > tick:
			return "session_operator_last_seen_tick"
	# 序号表
	err = _validate_seq_table(dict.last_seq, operators, "last_seq")
	if not err.is_empty():
		return err
	err = _validate_seq_table(dict.last_ship_seq, operators, "last_ship_seq")
	if not err.is_empty():
		return err
	var last_seq: Dictionary = dict.last_seq
	var last_ship_seq: Dictionary = dict.last_ship_seq
	# 队列（未提交业务命令/ShipCommand）
	if not dict.queue is Array:
		return "session_queue"
	var queue: Array = dict.queue
	if queue.size() > MAX_QUEUE:
		return "session_queue_limit"
	var seen_queue := {}
	var seen_order := {}
	for item in queue:
		if not item is Dictionary:
			return "session_queue_item"
		var q: Dictionary = item
		if not _name_ok(q.get("type", null), false):
			return "session_queue_type"
		var qtype := String(q.type)
		if not _valid_operator_id(q.get("operator", null)):
			return "session_queue_operator"
		var op_id := StringName(String(q.operator))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "session_queue_unknown_operator"
		if not _is_int(q.get("seq", null)) or int(q.seq) <= 0:
			return "session_queue_seq"
		var seq := int(q.seq)
		if not _is_int(q.get("recv_tick", null)) or int(q.recv_tick) < 0 or int(q.recv_tick) > tick:
			return "session_queue_recv_tick"
		if not _is_int(q.get("recv_order", null)) or int(q.recv_order) <= 0 or int(q.recv_order) > int(dict.recv_order):
			return "session_queue_recv_order"
		if seen_order.has(q.recv_order): return "session_queue_recv_order"
		seen_order[q.recv_order] = true
		var key := "%s|%s|%d" % [String(op_id), qtype, seq]
		if seen_queue.has(key):
			return "session_queue_duplicate"
		seen_queue[key] = q
		if qtype == "command":
			err = _check_keys(q, ["type", "operator", "seq", "kind", "target_version", "payload", "command_id", "recv_tick", "recv_order"], [], "session_queue_command")
			if not err.is_empty():
				return err
			if not _name_ok(q.kind, false) or String(q.kind).length() > Protocol.MAX_KIND_LEN:
				return "session_queue_kind"
			if not _is_int(q.target_version) or int(q.target_version) < 0:
				return "session_queue_target_version"
			if not q.payload is Dictionary:
				return "session_queue_payload"
			if not (q.command_id is String) or String(q.command_id).length() > Protocol.MAX_COMMAND_ID_LEN:
				return "session_queue_command_id"
			if not _has_seq(last_seq, op_id, seq):
				return "session_queue_seq_mismatch"
		elif qtype == "ship":
			err = _check_keys(q, ["type", "operator", "seq", "ship", "input", "recv_tick", "recv_order"], [], "session_queue_ship")
			if not err.is_empty():
				return err
			if not _name_ok(q.ship, false):
				return "session_queue_ship_id"
			if not q.input is Dictionary:
				return "session_queue_input"
			if not _has_seq(last_ship_seq, op_id, seq):
				return "session_queue_ship_seq_mismatch"
		else:
			return "session_queue_type"
	# 回执表（按操作者/序号唯一；同 command_id 映射）
	if not dict.receipts is Dictionary:
		return "session_receipts"
	var receipts: Dictionary = dict.receipts
	var max_receipts := int(options.max_receipts)
	for op_key in receipts:
		if not _valid_operator_id(op_key):
			return "session_receipts_operator"
		var op_id := StringName(String(op_key))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "session_receipts_unknown_operator"
		var table: Variant = receipts[op_key]
		if not table is Dictionary:
			return "session_receipts_table"
		if (table as Dictionary).size() > max_receipts:
			return "session_receipts_limit"
		for seq_key in table:
			if not _is_int(seq_key) or int(seq_key) <= 0:
				return "session_receipts_seq"
			var seq := int(seq_key)
			if not _has_seq(last_seq, op_id, seq):
				return "session_receipts_seq_mismatch"
			if seen_queue.has("%s|command|%d" % [op_id, seq]): return "session_queue_already_committed"
			var receipt: Variant = table[seq_key]
			if not receipt is Dictionary:
				return "session_receipts_receipt"
			var rr: Dictionary = receipt
			err = _check_keys(rr, RECEIPT_KEYS, RECEIPT_OPTIONAL_KEYS, "session_receipt")
			if not err.is_empty():
				return err
			if rr.t != "receipt" or not _is_int(rr.v) or int(rr.v) != Protocol.VERSION:
				return "session_receipt_header"
			if not _is_int(rr.seq) or int(rr.seq) != seq:
				return "session_receipt_seq"
			if not _valid_operator_id(rr.operator) or StringName(String(rr.operator)) != op_id:
				return "session_receipt_operator"
			if not _name_ok(rr.kind, false):
				return "session_receipt_kind"
			if not _is_int(rr.target_version) or int(rr.target_version) < -1:
				return "session_receipt_target_version"
			if not (rr.duplicate is bool) or rr.duplicate or not (rr.pending is bool) or rr.pending or not (rr.ok is bool):
				return "session_receipt_flags"
			if not (rr.code is String) or String(rr.code).length() > 64:
				return "session_receipt_code"
			if not (rr.reason is String) or String(rr.reason).length() > MAX_STRING:
				return "session_receipt_reason"
			if not _is_int(rr.tick) or int(rr.tick) < 0 or int(rr.tick) > tick:
				return "session_receipt_tick"
			if not _is_int(rr.event_seq) or int(rr.event_seq) < 0 or int(rr.event_seq) > event_seq:
				return "session_receipt_event_seq"
			if not rr.result is Dictionary or not rr.state is Dictionary:
				return "session_receipt_state"
			if rr.has("command_id"):
				if not (rr.command_id is String) or String(rr.command_id).length() > Protocol.MAX_COMMAND_ID_LEN:
					return "session_receipt_command_id"
			if rr.has("duplicate_original_seq"):
				if not _is_int(rr.duplicate_original_seq) or int(rr.duplicate_original_seq) <= 0:
					return "session_receipt_original_seq"
	# command_id -> seq 映射（目标可在队列等待或已有回执）
	if not dict.command_ids is Dictionary:
		return "session_command_ids"
	var command_ids: Dictionary = dict.command_ids
	for op_key in command_ids:
		if not _valid_operator_id(op_key):
			return "session_command_ids_operator"
		var op_id := StringName(String(op_key))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "session_command_ids_unknown_operator"
		var ctable: Variant = command_ids[op_key]
		if not ctable is Dictionary:
			return "session_command_ids_table"
		if (ctable as Dictionary).size() > MAX_KEYS:
			return "session_command_ids_limit"
		var seen_targets := {}
		for cid in ctable:
			if not (cid is String) or String(cid).length() > Protocol.MAX_COMMAND_ID_LEN:
				return "session_command_ids_id"
			var seq: Variant = ctable[cid]
			if not _is_int(seq) or int(seq) <= 0 or not _has_seq(last_seq, op_id, int(seq)):
				return "session_command_ids_seq"
			if seen_targets.has(int(seq)):
				return "session_command_ids_duplicate_seq"
			seen_targets[int(seq)] = true
			var pending: Dictionary = seen_queue.get("%s|command|%d" % [op_id, seq], {})
			if not pending.is_empty() and pending.command_id != cid: return "session_queue_command_id_mismatch"
	# 历史快照可含已经断线丢弃的映射，由导入时清理。仍在排队的命令必须与映射双向一致。
	for q: Dictionary in queue:
		if q.type == "command" and not q.command_id.is_empty() and command_ids.get(q.operator, {}).get(q.command_id) != q.seq:
			return "session_queue_command_id_mismatch"
	# 可靠事件环与事件序号
	if not dict.events is Array:
		return "session_events"
	var events: Array = dict.events
	if events.size() > mini(MAX_ARRAY, maxi(4, int(options.max_events))):
		return "session_events_limit"
	var prev_seq: int = dict.oldest_event_seq - 1
	for ev in events:
		if not ev is Dictionary:
			return "session_event"
		var e: Dictionary = ev
		err = _check_keys(e, EVENT_KEYS, [], "session_event")
		if not err.is_empty():
			return err
		if not _is_int(e.seq) or e.seq != prev_seq + 1:
			return "session_event_seq"
		prev_seq = int(e.seq)
		if not _is_int(e.tick) or int(e.tick) < 0 or int(e.tick) > tick:
			return "session_event_tick"
		if not _name_ok(e.kind, false):
			return "session_event_kind"
		if not _name_ok(e.well, true):
			return "session_event_well"
		if not e.payload is Dictionary:
			return "session_event_payload"
		if not e.targets is Array:
			return "session_event_targets"
		for target in e.targets:
			if not _valid_operator_id(target):
				return "session_event_target"
	if prev_seq != event_seq or (events.is_empty() and event_seq != 0): return "session_event_seq"
	return ""

static func validate_port(port: Variant) -> String:
	if not port is Dictionary:
		return "port_not_dict"
	var dict: Dictionary = port
	var err := _check_keys(dict, ["kind", "data"], [], "port")
	if not err.is_empty():
		return err
	if not (dict.kind is String) or not PORT_KINDS.has(String(dict.kind)):
		return "port_kind"
	if not dict.data is Dictionary:
		return "port_data"
	var state := {"budget": MAX_VALUES, "error": ""}
	if not _plain(dict, 0, state):
		return state.error
	var kind := String(dict.kind)
	var data: Dictionary = dict.data
	match kind:
		"base":
			if not data.is_empty():
				return "port_base_data"
		"memory":
			return _validate_memory_port(data)
		"defense":
			return _validate_defense_data(data, false)
		"session":
			if not _check_keys(data, SESSION_PORT_KEYS, SESSION_PORT_OPTIONAL, "port_session").is_empty():
				return "port_session_keys"
			if not data.defense is Dictionary:
				return "port_session_defense"
			err = _validate_defense_data(data.defense, false)
			if not err.is_empty():
				return err
			if not _valid_operator_id(data.host_operator):
				return "port_session_host_operator"
			if not _name_ok(data.host_ship, false):
				return "port_session_host_ship"
			if not (data.room_name is String) or String(data.room_name).length() > 512:
				return "port_session_room_name"
			# 可选来宾经济/泊位/市场版本（旧快照缺省视为空；严格校验纯数据/范围/泊位唯一，凭据键已由 _plain 拒绝）。
			if data.has("guest_economy"):
				err = _validate_guest_economy(data.guest_economy, data.defense.operators)
				if not err.is_empty():
					return err
			if data.has("market_versions"):
				err = _validate_market_versions(data.market_versions)
				if not err.is_empty():
					return err
			# 可选来宾舰真实舰体状态（与 BattlefieldHost 检查点 ships 行字段一致 + operator/well/dead/death_event_sent）。
			if data.has("guest_ships"):
				err = _validate_guest_ships(data.guest_ships, data.defense.operators)
				if not err.is_empty():
					return err
	return ""

static func _validate_guest_economy(data: Variant, operators: Dictionary) -> String:
	if not data is Dictionary:
		return "port_session_guest_economy"
	var table: Dictionary = data
	if table.size() > MAX_OPERATORS:
		return "port_session_guest_economy_limit"
	var berth_slots := {}
	for op_key in table:
		if not _valid_operator_id(op_key):
			return "port_session_guest_economy_operator"
		var op_id := StringName(String(op_key))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "port_session_guest_economy_unknown_operator"
		var row: Variant = table[op_key]
		if not row is Dictionary:
			return "port_session_guest_economy_row"
		var r: Dictionary = row
		var err := _check_keys(r, GUEST_ECONOMY_KEYS, [], "port_session_guest_economy_row")
		if not err.is_empty():
			return "port_session_guest_economy_keys"
		if not _is_int(r.wallet) or int(r.wallet) < 0 or int(r.wallet) > MAX_WALLET:
			return "port_session_guest_economy_wallet"
		if not _is_int(r.cargo_capacity) or int(r.cargo_capacity) < 1 or int(r.cargo_capacity) > MAX_CARGO_CAPACITY:
			return "port_session_guest_economy_capacity"
		if not _name_ok(r.docked_station, true):
			return "port_session_guest_economy_station"
		if not _is_int(r.berth) or int(r.berth) < -1 or int(r.berth) > MAX_BERTH_INDEX:
			return "port_session_guest_economy_berth"
		var station_text := String(r.docked_station)
		if station_text.is_empty():
			if int(r.berth) != -1:
				return "port_session_guest_economy_berth"
		else:
			if int(r.berth) < 0:
				return "port_session_guest_economy_berth"
			var slot := "%s#%d" % [station_text, int(r.berth)]
			if berth_slots.has(slot):
				return "port_session_guest_economy_berth_conflict"
			berth_slots[slot] = true
		if not r.cargo is Dictionary:
			return "port_session_guest_economy_cargo"
		var cargo: Dictionary = r.cargo
		if cargo.size() > MAX_KEYS:
			return "port_session_guest_economy_cargo_limit"
		for cid in cargo:
			if not _name_ok(cid, false) or String(cid).contains("/"):
				return "port_session_guest_economy_cargo_item"
			if not _is_int(cargo[cid]) or int(cargo[cid]) <= 0 or int(cargo[cid]) > MAX_CARGO_STACK:
				return "port_session_guest_economy_cargo_qty"
	return ""

static func _validate_guest_ships(data: Variant, operators: Dictionary) -> String:
	if not data is Dictionary:
		return "port_session_guest_ships"
	var table: Dictionary = data
	if table.size() > MAX_OPERATORS:
		return "port_session_guest_ships_limit"
	var seen_ops := {}
	for ship_key in table:
		if not _name_ok(ship_key, false):
			return "port_session_guest_ship_id"
		var ship_id := StringName(String(ship_key))
		var row: Variant = table[ship_key]
		if not row is Dictionary:
			return "port_session_guest_ship_row"
		var r: Dictionary = row
		var err := _check_keys(r, GUEST_SHIP_KEYS, [], "port_session_guest_ship")
		if not err.is_empty():
			return "port_session_guest_ship_keys"
		if not _valid_operator_id(r.operator):
			return "port_session_guest_ship_operator"
		var op_id := StringName(String(r.operator))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "port_session_guest_ship_unknown_operator"
		if seen_ops.has(op_id):
			return "port_session_guest_ship_duplicate_operator"
		seen_ops[op_id] = true
		var op_row: Variant = operators.get(op_id, operators.get(String(op_id), null))
		if not op_row is Dictionary:
			return "port_session_guest_ship_unknown_operator"
		var op_dict: Dictionary = op_row
		var primary := StringName(String(op_dict.get("ship", &"")))
		var owned := primary == ship_id
		if not owned and op_dict.get("ships", null) is Array:
			for sid_item in (op_dict.ships as Array):
				if StringName(String(sid_item)) == ship_id:
					owned = true
					break
		if not owned:
			return "port_session_guest_ship_owner"
		if not _name_ok(r.well, false):
			return "port_session_guest_ship_well"
		if not _name_ok(r.entity_id, false) or StringName(String(r.entity_id)) != ship_id:
			return "port_session_guest_ship_entity"
		if not (r.name is String) or String(r.name).length() > 512:
			return "port_session_guest_ship_name"
		if not _is_int(r.team) or int(r.team) < -1 or int(r.team) > 1000:
			return "port_session_guest_ship_team"
		if not r.position is Vector2 or not (r.position as Vector2).is_finite():
			return "port_session_guest_ship_position"
		if not r.velocity is Vector2 or not (r.velocity as Vector2).is_finite():
			return "port_session_guest_ship_velocity"
		if not _finite_number(r.rotation) or not _finite_number(r.rotation_node):
			return "port_session_guest_ship_rotation"
		if not _is_int(r.hp) or int(r.hp) < 0 or int(r.hp) > MAX_SHIP_HP:
			return "port_session_guest_ship_hp"
		if not _finite_number(r.shield) or float(r.shield) < 0.0 or float(r.shield) > MAX_SHIP_SHIELD:
			return "port_session_guest_ship_shield"
		if not _finite_number(r.since_last_hit) or float(r.since_last_hit) < 0.0:
			return "port_session_guest_ship_since_last_hit"
		if not _finite_number(r.cooling_remaining) or float(r.cooling_remaining) < 0.0 or float(r.cooling_remaining) > MAX_SHIP_HP:
			return "port_session_guest_ship_cooling"
		if not (r.overheated is bool) or not (r.weapons_armed is bool) or not (r.dead is bool) or not (r.death_event_sent is bool):
			return "port_session_guest_ship_flags"
		if not r.weapons is Array or (r.weapons as Array).size() != 4:
			return "port_session_guest_ship_weapons"
		for w_item in (r.weapons as Array):
			if not w_item is Dictionary:
				return "port_session_guest_ship_weapon"
			var w: Dictionary = w_item
			if w.is_empty():
				continue
			err = _check_keys(w, GUEST_SHIP_WEAPON_KEYS, [], "port_session_guest_ship_weapon")
			if not err.is_empty():
				return "port_session_guest_ship_weapon_keys"
			if not _is_int(w.ammo) or int(w.ammo) < 0 or int(w.ammo) > MAX_SHIP_AMMO:
				return "port_session_guest_ship_weapon_ammo"
			if not _finite_number(w.cooldown_left) or float(w.cooldown_left) < 0.0:
				return "port_session_guest_ship_weapon_cooldown"
			if not (w.can_fire is bool):
				return "port_session_guest_ship_weapon_can_fire"
			if not _finite_number(w.regen_bank) or not _finite_number(w.sustain_left) or not _finite_number(w.damage_accum):
				return "port_session_guest_ship_weapon_floats"
			if not _is_int(w.firing_team) or int(w.firing_team) < -1 or int(w.firing_team) > 1000:
				return "port_session_guest_ship_weapon_firing_team"
	return ""

static func _validate_market_versions(data: Variant) -> String:
	if not data is Dictionary:
		return "port_session_market_versions"
	var table: Dictionary = data
	if table.size() > MAX_KEYS:
		return "port_session_market_versions_limit"
	for key in table:
		if not (key is String or key is StringName):
			return "port_session_market_versions_key"
		var parts := String(key).split("/")
		if parts.size() != 2 or not _name_ok(parts[0], false) or not _name_ok(parts[1], false):
			return "port_session_market_versions_key"
		var value: Variant = table[key]
		if not _is_int(value) or int(value) < 0 or int(value) > MAX_MARKET_VERSION:
			return "port_session_market_versions_value"
	return ""

static func _validate_memory_port(data: Dictionary) -> String:
	var err := _check_keys(data, ["ships", "items", "operators", "offline_damage_per_tick", "hazard_wells"], [], "port_memory")
	if not err.is_empty():
		return err
	if not _is_int(data.offline_damage_per_tick) or int(data.offline_damage_per_tick) < 0:
		return "port_memory_offline_damage"
	if not data.ships is Dictionary or not data.items is Dictionary or not data.operators is Dictionary or not data.hazard_wells is Dictionary:
		return "port_memory_tables"
	var ships: Dictionary = data.ships
	var items: Dictionary = data.items
	var operators: Dictionary = data.operators
	var hazards: Dictionary = data.hazard_wells
	if ships.size() > MAX_SHIP_ENTITIES or items.size() > MAX_KEYS or operators.size() > MAX_OPERATORS or hazards.size() > MAX_KEYS:
		return "port_memory_limit"
	var ship_owner := {}
	var owned_ships := {}
	for op_key in operators:
		if not _valid_operator_id(op_key):
			return "port_memory_operator_id"
		var op_id := StringName(String(op_key))
		var op: Variant = operators[op_key]
		if not op is Dictionary:
			return "port_memory_operator"
		var row: Dictionary = op
		err = _check_keys(row, ["operator", "well", "ship", "ships", "permissions", "control_mode", "name"], [], "port_memory_operator")
		if not err.is_empty():
			return err
		if not _valid_operator_id(row.operator) or StringName(String(row.operator)) != op_id:
			return "port_memory_operator_identity"
		if not _name_ok(row.well, true) or not _name_ok(row.ship, true) or not _name_ok(row.control_mode, false):
			return "port_memory_operator_fields"
		if not (row.name is String) or String(row.name).length() > 512:
			return "port_memory_operator_name"
		if not row.permissions is Array or not row.ships is Array:
			return "port_memory_operator_arrays"
		for perm in row.permissions:
			if not _name_ok(perm, false):
				return "port_memory_permission"
		for sid in row.ships:
			if not _name_ok(sid, false):
				return "port_memory_operator_ship"
			var ship_id := StringName(String(sid))
			if owned_ships.has(ship_id):
				return "port_memory_duplicate_ship_owner"
			owned_ships[ship_id] = op_id
		if not StringName(String(row.ship)).is_empty():
			if not (row.ships as Array).has(row.ship) and not _array_has_name(row.ships, row.ship):
				return "port_memory_primary_ship_missing"
	for ship_key in ships:
		if not _name_ok(ship_key, false):
			return "port_memory_ship_id"
		var ship_id := StringName(String(ship_key))
		var ship: Variant = ships[ship_key]
		if not ship is Dictionary:
			return "port_memory_ship"
		var row: Dictionary = ship
		err = _check_keys(row, ["id", "name", "class", "well", "x", "y", "vx", "vy", "hp", "max_hp", "owner",
			"order_version", "destroyed", "control", "last_input", "last_input_tick", "aim", "fire_slots"], ["fire_held"], "port_memory_ship")
		if not err.is_empty():
			return err
		if not _name_ok(row.id, false) or StringName(String(row.id)) != ship_id:
			return "port_memory_ship_identity"
		if not (row.name is String) or String(row.name).length() > 512 or not _name_ok(row.class, false) or not _name_ok(row.well, true):
			return "port_memory_ship_fields"
		for field in ["x", "y", "vx", "vy"]:
			if not _finite_number(row[field]):
				return "port_memory_ship_position"
		if not _is_int(row.hp) or not _is_int(row.max_hp) or int(row.hp) < 0 or int(row.max_hp) < 1 or int(row.hp) > int(row.max_hp):
			return "port_memory_ship_hp"
		if not _valid_operator_id(row.owner) and not (row.owner is String and String(row.owner).is_empty()) and not (row.owner is StringName and String(row.owner).is_empty()):
			return "port_memory_ship_owner"
		var owner_name := String(row.owner)
		if not owner_name.is_empty() and not operators.has(StringName(owner_name)) and not operators.has(owner_name):
			return "port_memory_unknown_owner"
		if not owner_name.is_empty():
			ship_owner[ship_id] = StringName(owner_name)
		if not _is_int(row.order_version) or int(row.order_version) < 0:
			return "port_memory_order_version"
		if not (row.destroyed is bool) or not _name_ok(row.control, false):
			return "port_memory_ship_state"
		if not row.last_input is Dictionary or not row.aim is Vector2 or not (row.aim as Vector2).is_finite():
			return "port_memory_ship_input"
		if not _is_int(row.last_input_tick) or int(row.last_input_tick) < -1:
			return "port_memory_ship_input_tick"
		if not _slot_array(row.fire_slots) or (row.has("fire_held") and not _slot_array(row.fire_held)):
			return "port_memory_ship_slots"
		if not owner_name.is_empty() and not owned_ships.has(ship_id):
			return "port_memory_owner_ship_missing"
		if not owner_name.is_empty() and StringName(owned_ships[ship_id]) != StringName(owner_name):
			return "port_memory_owner_mismatch"
	for ship_id in owned_ships:
		if not ships.has(ship_id) and not ships.has(String(ship_id)):
			return "port_memory_operator_ship_unknown"
	for item_key in items:
		if not _name_ok(item_key, false):
			return "port_memory_item_id"
		var item: Variant = items[item_key]
		if not item is Dictionary:
			return "port_memory_item"
		var row: Dictionary = item
		err = _check_keys(row, ["id", "name", "well", "stock", "price", "version"], [], "port_memory_item")
		if not err.is_empty():
			return err
		if not _name_ok(row.id, false) or StringName(String(row.id)) != StringName(String(item_key)):
			return "port_memory_item_identity"
		if not (row.name is String) or String(row.name).length() > 512 or not _name_ok(row.well, true):
			return "port_memory_item_fields"
		if not _is_int(row.stock) or int(row.stock) < 0 or not _is_int(row.price) or int(row.price) < 0 or not _is_int(row.version) or int(row.version) < 0:
			return "port_memory_item_values"
	for well_key in hazards:
		if not _name_ok(well_key, false):
			return "port_memory_hazard_well"
		var hz: Variant = hazards[well_key]
		if not hz is Dictionary:
			return "port_memory_hazard"
		var hrow: Dictionary = hz
		err = _check_keys(hrow, ["damage", "period", "source"], [], "port_memory_hazard")
		if not err.is_empty():
			return err
		if not _is_int(hrow.damage) or int(hrow.damage) < 1 or not _is_int(hrow.period) or int(hrow.period) < 1 or not _name_ok(hrow.source, false):
			return "port_memory_hazard_values"
	return ""

static func _validate_defense_data(data: Dictionary, _session_kind: bool = false) -> String:
	var err := _check_keys(data, ["operators", "ship_control", "ship_owner", "offline_since"], [], "port_defense")
	if not err.is_empty():
		return err
	if not data.operators is Dictionary or not data.ship_control is Dictionary or not data.ship_owner is Dictionary or not data.offline_since is Dictionary:
		return "port_defense_tables"
	var operators: Dictionary = data.operators
	var ship_control: Dictionary = data.ship_control
	var ship_owner: Dictionary = data.ship_owner
	var offline_since: Dictionary = data.offline_since
	if operators.size() > MAX_OPERATORS or ship_control.size() > MAX_SHIP_ENTITIES or ship_owner.size() > MAX_SHIP_ENTITIES or offline_since.size() > MAX_SHIP_ENTITIES:
		return "port_defense_limit"
	var owned_ships := {}
	for op_key in operators:
		if not _valid_operator_id(op_key):
			return "port_defense_operator_id"
		var op_id := StringName(String(op_key))
		var op: Variant = operators[op_key]
		if not op is Dictionary:
			return "port_defense_operator"
		var row: Dictionary = op
		err = _check_keys(row, DEFENSE_OPERATOR_KEYS, DEFENSE_OPERATOR_OPTIONAL, "port_defense_operator")
		if not err.is_empty():
			return err
		if not _valid_operator_id(row.operator) or StringName(String(row.operator)) != op_id:
			return "port_defense_operator_identity"
		if not _name_ok(row.well, true) or not _name_ok(row.ship, true) or not _name_ok(row.control_mode, false):
			return "port_defense_operator_fields"
		if not row.permissions is Array or not row.ships is Array:
			return "port_defense_operator_arrays"
		for perm in row.permissions:
			if not _name_ok(perm, false):
				return "port_defense_permission"
		for sid in row.ships:
			if not _name_ok(sid, false):
				return "port_defense_ship_name"
			var sid_name := StringName(String(sid))
			if owned_ships.has(sid_name):
				return "port_defense_duplicate_ship_owner"
			owned_ships[sid_name] = op_id
		if row.has("host_player") and not (row.host_player is bool):
			return "port_defense_host_player"
		if row.has("title") and (not (row.title is String) or String(row.title).length() > 512):
			return "port_defense_title"
	for sid_key in ship_control:
		if not _name_ok(sid_key, false):
			return "port_defense_control_ship"
		if not _name_ok(ship_control[sid_key], false):
			return "port_defense_control_mode"
	for sid_key in ship_owner:
		if not _name_ok(sid_key, false) or not _valid_operator_id(ship_owner[sid_key]):
			return "port_defense_owner_row"
		var owner_id := StringName(String(ship_owner[sid_key]))
		if not operators.has(owner_id) and not operators.has(String(owner_id)):
			return "port_defense_owner_unknown"
	for sid_key in offline_since:
		if not _name_ok(sid_key, false) or not _is_int(offline_since[sid_key]) or int(offline_since[sid_key]) < 0:
			return "port_defense_offline_row"
	for ship_id in owned_ships:
		var owner := StringName(String(owned_ships[ship_id]))
		if not ship_owner.has(ship_id) and not ship_owner.has(String(ship_id)):
			return "port_defense_owner_missing"
		var mapped := StringName(ship_owner[ship_id])
		if mapped != owner:
			return "port_defense_owner_mismatch"
	return ""

static func _validate_seq_table(table: Variant, operators: Dictionary, label: String) -> String:
	if not table is Dictionary:
		return "session_%s" % label
	for op_key in table:
		if not _valid_operator_id(op_key):
			return "session_%s_operator" % label
		var op_id := StringName(String(op_key))
		if not operators.has(op_id) and not operators.has(String(op_id)):
			return "session_%s_unknown_operator" % label
		var val: Variant = table[op_key]
		if not _is_int(val) or int(val) < 0:
			return "session_%s_value" % label
	return ""

static func _array_has_name(arr: Array, value: Variant) -> bool:
	for item in arr:
		if StringName(String(item)) == StringName(String(value)):
			return true
	return false

static func _has_seq(table: Dictionary, op_id: StringName, seq: int) -> bool:
	# 两张序号表都已经过 _validate_seq_table 的类型及范围校验。
	return table.get(op_id, 0) >= seq

static func _check_keys(dict: Dictionary, required: Array, optional: Array, label: String) -> String:
	for key in required:
		if not dict.has(key):
			return "%s_missing_%s" % [label, String(key)]
	for key in dict:
		if not (key is String) and not (key is StringName):
			return "%s_key_type" % label
		var name := String(key)
		if not required.has(name) and not optional.has(name):
			return "%s_unknown_%s" % [label, name]
	return ""

static func _plain(value: Variant, depth: int, state: Dictionary) -> bool:
	if depth > MAX_DEPTH:
		state.error = "plain_depth"
		return false
	state.budget = int(state.budget) - 1
	if int(state.budget) < 0:
		state.error = "plain_budget"
		return false
	match typeof(value):
		TYPE_NIL, TYPE_BOOL:
			return true
		TYPE_INT:
			return true
		TYPE_FLOAT:
			if not is_finite(float(value)):
				state.error = "plain_float"
				return false
			return true
		TYPE_STRING:
			if String(value).length() > MAX_STRING:
				state.error = "plain_string"
				return false
			return true
		TYPE_STRING_NAME:
			if String(value).length() > MAX_NAME * 2:
				state.error = "plain_string_name"
				return false
			return true
		TYPE_VECTOR2:
			if not (value as Vector2).is_finite():
				state.error = "plain_vector2"
				return false
			return true
		TYPE_ARRAY:
			var arr: Array = value
			if arr.size() > MAX_ARRAY:
				state.error = "plain_array"
				return false
			for item in arr:
				if not _plain(item, depth + 1, state):
					return false
			return true
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			if dict.size() > MAX_KEYS:
				state.error = "plain_keys"
				return false
			for key in dict:
				var kt := typeof(key)
				if kt == TYPE_INT:
					pass
				elif kt == TYPE_STRING or kt == TYPE_STRING_NAME:
					var key_text := String(key)
					if key_text.length() > 128:
						state.error = "plain_key_len"
						return false
					var lower := key_text.to_lower()
					if FORBIDDEN_KEYS.has(lower):
						state.error = "credential_field_%s" % lower
						return false
				else:
					state.error = "plain_key_type"
					return false
				if not _plain(dict[key], depth + 1, state):
					return false
			return true
	state.error = "plain_type_%d" % typeof(value)
	return false

static func _is_int(value: Variant) -> bool:
	return typeof(value) == TYPE_INT

static func _finite_number(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	return typeof(value) == TYPE_FLOAT and is_finite(float(value))

static func _name_ok(value: Variant, allow_empty: bool) -> bool:
	if not (value is String or value is StringName):
		return false
	var text := String(value)
	if text.length() > MAX_NAME:
		return false
	return allow_empty or not text.is_empty()

static func _valid_operator_id(value: Variant) -> bool:
	if not (value is String or value is StringName):
		return false
	return Protocol.valid_operator_id(String(value))

static func _slot_array(value: Variant) -> bool:
	if not value is Array:
		return false
	var arr: Array = value
	if arr.size() != 4:
		return false
	for item in arr:
		if not (item is bool):
			return false
	return true
