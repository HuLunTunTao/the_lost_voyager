extends RefCounted

## 客户端只读快照投影（不持有、不推进任何本地 UniverseState）：
## 记录 welcome / 本井快照（舰船实际位置、HP、在线/托管、订单簿版本）/ 事件去重日志 / 回执 / ShipCommand 回执。
## 由 RpgNetRuntime 在加入房间时创建并随入站消息更新；测试与客户端界面只读这里的数据。

var operator_id: StringName = &""
var connected: bool = false
var ready: bool = false
var welcome: Dictionary = {}
var snapshot: Dictionary = {}
## ship_id(StringName) -> 本井舰船行
var ships: Dictionary = {}
## operator -> 操作者行（在线/所驾舰/控制方式）
var operators: Dictionary = {}
var events: Array[Dictionary] = []
var receipts: Array[Dictionary] = []
var ship_acks: Array[Dictionary] = []
var tick: int = 0
var event_seq: int = 0
var snapshot_seq: int = 0
var snapshot_count: int = 0
var well: StringName = &""
var orders_next_id: int = 0
var garrison_versions: Dictionary = {}
var room_info: Dictionary = {}
var replay_events: int = 0
## 最近一次快照的接收时刻（Time.get_ticks_msec）与延迟统计（毫秒，墙钟差：本机接收 - 服务端发送时间戳）。
var last_snapshot_recv_ms: int = -1
var last_snapshot_latency_ms: float = -1.0
var snapshot_latency_samples: Array[float] = []
var snapshot_interval_samples: Array[float] = []
## 从权威回执/快照观察到的军令单条版本（order_id -> version），供客户端军令编辑默认目标版本。
var order_versions: Dictionary = {}
## 市场/政策/钱包视图（来自权威快照与回执）：市场版本 key "station/commodity" -> int；政策版本 well -> int。
var markets: Dictionary = {}
var market_versions: Dictionary = {}
var policy_versions: Dictionary = {}
var policy_state: Dictionary = {}
var pending_batches: Array = []
var wallet: int = 0
var cargo: Dictionary = {}
var cargo_capacity: int = 0
var used_cargo: int = 0
var docked_station: String = ""
var berth: int = -1
var clock_cycle: int = 0
var _prev_snapshot_recv_ms: int = -1
var _seen_events: Dictionary = {}

func reset() -> void:
	operator_id = &""
	connected = false
	ready = false
	welcome = {}
	snapshot = {}
	ships.clear()
	operators.clear()
	events.clear()
	receipts.clear()
	ship_acks.clear()
	tick = 0
	event_seq = 0
	snapshot_seq = 0
	snapshot_count = 0
	well = &""
	orders_next_id = 0
	garrison_versions.clear()
	room_info.clear()
	replay_events = 0
	last_snapshot_recv_ms = -1
	last_snapshot_latency_ms = -1.0
	snapshot_latency_samples.clear()
	snapshot_interval_samples.clear()
	order_versions.clear()
	markets.clear()
	market_versions.clear()
	policy_versions.clear()
	policy_state.clear()
	pending_batches.clear()
	wallet = 0
	cargo.clear()
	cargo_capacity = 0
	used_cargo = 0
	docked_station = ""
	berth = -1
	clock_cycle = 0
	_prev_snapshot_recv_ms = -1
	_seen_events.clear()

func prepare_join(operator: StringName) -> void:
	reset()
	operator_id = operator

func apply_welcome(msg: Dictionary) -> void:
	if not bool(msg.get("ok", false)):
		return
	ready = true
	connected = true
	welcome = msg.duplicate(true)
	well = StringName(msg.get("well", &""))
	tick = int(msg.get("tick", tick))
	event_seq = int(msg.get("event_seq", 0))
	if String(msg.get("resync", "full")) == "full":
		order_versions.clear()
		_seen_events.clear()
		events.clear()
		replay_events = 0

func apply_disconnected() -> void:
	connected = false
	ready = false
	# 断线/重连造成的长间隔不计入快照间隔统计（重连首份快照后重新开始测量）。
	_prev_snapshot_recv_ms = -1

func apply_snapshot(msg: Dictionary) -> void:
	var now_ms := Time.get_ticks_msec()
	if _prev_snapshot_recv_ms >= 0:
		snapshot_interval_samples.append(float(now_ms - _prev_snapshot_recv_ms))
		if snapshot_interval_samples.size() > 240:
			snapshot_interval_samples.pop_front()
	_prev_snapshot_recv_ms = now_ms
	last_snapshot_recv_ms = now_ms
	if msg.has("server_ms"):
		var latency := Time.get_unix_time_from_system() * 1000.0 - float(msg.server_ms)
		if is_finite(latency) and latency >= -50.0 and latency < 60000.0:
			last_snapshot_latency_ms = maxf(0.0, latency)
			snapshot_latency_samples.append(last_snapshot_latency_ms)
			if snapshot_latency_samples.size() > 240:
				snapshot_latency_samples.pop_front()
	snapshot = msg.duplicate(true)
	snapshot_count += 1
	snapshot_seq = int(msg.get("snapshot_seq", snapshot_seq))
	tick = int(msg.get("tick", tick))
	event_seq = maxi(event_seq, int(msg.get("event_seq", 0)))
	well = StringName(msg.get("well", &""))
	ships.clear()
	if msg.get("ships") is Array:
		for row in msg.ships:
			if row is Dictionary and row.has("id"):
				ships[StringName(row.id)] = (row as Dictionary).duplicate(true)
				if int(row.get("order_id", 0)) > 0 and int(row.get("order_version", 0)) > 0:
					order_versions[int(row.order_id)] = int(row.order_version)
	operators.clear()
	if msg.get("operators") is Array:
		for row in msg.operators:
			if row is Dictionary and row.has("operator"):
				operators[StringName(row.operator)] = (row as Dictionary).duplicate(true)
	if msg.has("orders_next_id"):
		orders_next_id = int(msg.orders_next_id)
	if msg.get("garrison_versions", null) is Dictionary:
		garrison_versions = (msg.garrison_versions as Dictionary).duplicate(true)
	if msg.get("room", null) is Dictionary:
		room_info = (msg.room as Dictionary).duplicate(true)
	if msg.get("markets", null) is Dictionary:
		markets = (msg.markets as Dictionary).duplicate(true)
	if msg.get("market_versions", null) is Dictionary:
		market_versions = (msg.market_versions as Dictionary).duplicate(true)
	if msg.get("policy_versions", null) is Dictionary:
		policy_versions = (msg.policy_versions as Dictionary).duplicate(true)
	if msg.get("policy_state", null) is Dictionary:
		policy_state = (msg.policy_state as Dictionary).duplicate(true)
	if msg.get("pending_batches", null) is Array:
		pending_batches = (msg.pending_batches as Array).duplicate(true)
	if msg.has("wallet"):
		wallet = int(msg.wallet)
	if msg.get("cargo", null) is Dictionary:
		cargo = (msg.cargo as Dictionary).duplicate(true)
	if msg.has("cargo_capacity"):
		cargo_capacity = int(msg.cargo_capacity)
	if msg.has("used_cargo"):
		used_cargo = int(msg.used_cargo)
	if msg.has("docked_station"):
		docked_station = String(msg.docked_station)
	if msg.has("berth"):
		berth = int(msg.berth)
	if docked_station.is_empty():
		berth = -1
	if msg.has("clock_cycle"):
		clock_cycle = int(msg.clock_cycle)

func is_docked() -> bool:
	return not docked_station.is_empty()

func apply_events(msg: Dictionary) -> Array:
	var added := RpgAuthorityClient.collect_events(msg, events, _seen_events)
	if not added.is_empty():
		event_seq = maxi(event_seq, int(events.back().seq))
		if msg.get("replay", false):
			replay_events += added.size()
	event_seq = maxi(event_seq, int(msg.get("latest_seq", 0)))
	return added

func apply_receipt(msg: Dictionary) -> void:
	if bool(msg.get("pending", false)):
		return
	receipts.append((msg as Dictionary).duplicate(true))
	if receipts.size() > 256:
		receipts.pop_front()
	# 幂等重放返回原始成交时的状态，仍供界面查询，但不能覆盖此后的交易或快照。
	if msg.get("duplicate", false) or int(msg.get("tick", tick)) < tick:
		return
	# 回执附带当前状态：同步订单簿/驻防/单条军令版本，便于下一次提交使用最新 target_version。
	var detail: Variant = msg.get("result", null)
	if detail is Dictionary:
		var detail_now: Dictionary = detail
		if detail_now.has("order_id") and detail_now.has("order_version"):
			order_versions[int(detail_now.order_id)] = int(detail_now.order_version)
		if bool(msg.get("ok", false)):
			# 提交回执可能早于下一份快照；立即撤回时需要这些井来计算目标版本。
			if detail_now.has("batch_id") and not detail_now.get("duplicate", false):
				var batch_id := int(detail_now.batch_id)
				if msg.get("kind") == &"policy_batch_submit" and detail_now.get("status") == "pending" and pending_batch(batch_id).is_empty():
					var batch := detail_now.duplicate(true)
					batch.id = batch_id
					pending_batches.append(batch)
				elif msg.get("kind") == &"policy_batch_withdraw":
					pending_batches.erase(pending_batch(batch_id))
			if detail_now.has("wallet"):
				wallet = int(detail_now.wallet)
			if detail_now.get("cargo", null) is Dictionary:
				cargo = (detail_now.cargo as Dictionary).duplicate(true)
				used_cargo = int(detail_now.get("used_cargo", used_cargo))
			if detail_now.has("market_version") and detail_now.has("station") and detail_now.has("commodity"):
				var mkey := "%s/%s" % [String(detail_now.station), String(detail_now.commodity)]
				var mver := int(detail_now.market_version)
				market_versions[mkey] = mver
				if not markets.has(String(detail_now.station)) or not (markets[String(detail_now.station)] is Dictionary):
					markets[String(detail_now.station)] = {}
				var st_row: Variant = (markets[String(detail_now.station)] as Dictionary).get(String(detail_now.commodity), null)
				var row2: Dictionary = (st_row as Dictionary).duplicate(true) if st_row is Dictionary else {}
				row2["version"] = mver
				if detail_now.has("stock_after"):
					row2["stock"] = int(detail_now.stock_after)
				(markets[String(detail_now.station)] as Dictionary)[String(detail_now.commodity)] = row2
	var st: Variant = msg.get("state", null)
	if st is Dictionary:
		var state_now: Dictionary = st
		if state_now.has("next_order_id"):
			orders_next_id = maxi(orders_next_id, int(state_now.next_order_id))
		if state_now.has("station") and state_now.has("updated_tick"):
			garrison_versions[String(StringName(state_now.station))] = int(state_now.updated_tick)
		if state_now.has("order_id") and state_now.has("order_version"):
			var oid_now := int(state_now.order_id)
			if oid_now > 0:
				order_versions[oid_now] = int(state_now.order_version)
		if state_now.has("market_key"):
			var mk := String(state_now.market_key)
			market_versions[mk] = int(state_now.get("version", 0))
			if state_now.has("station") and state_now.has("commodity"):
				if not markets.has(String(state_now.station)) or not (markets[String(state_now.station)] is Dictionary):
					markets[String(state_now.station)] = {}
				(markets[String(state_now.station)] as Dictionary)[String(state_now.commodity)] = {"stock": int(state_now.get("stock", 0)), "buy_price": int(state_now.get("buy_price", 0)), "sell_price": int(state_now.get("sell_price", 0)), "version": int(state_now.get("version", 0))}
		if state_now.get("policy_versions", null) is Dictionary:
			for w in (state_now.policy_versions as Dictionary):
				policy_versions[String(w)] = int((state_now.policy_versions as Dictionary)[w])
		if state_now.get("policy_state", null) is Dictionary:
			for w in (state_now.policy_state as Dictionary):
				policy_state[String(w)] = (state_now.policy_state as Dictionary)[w]

func apply_ship_ack(msg: Dictionary) -> void:
	ship_acks.append((msg as Dictionary).duplicate(true))
	if ship_acks.size() > 256:
		ship_acks.pop_front()

func ship(ship_id: StringName) -> Dictionary:
	return (ships.get(ship_id, {}) as Dictionary).duplicate(true)

func ship_ids() -> Array:
	var ids: Array = ships.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return ids

func own_ship_id() -> StringName:
	return StringName(welcome.get("ship", &""))

func own_ship() -> Dictionary:
	return ship(own_ship_id())

func operator_row(operator: StringName) -> Dictionary:
	return (operators.get(operator, {}) as Dictionary).duplicate(true)

func online_operators() -> Array:
	var out: Array = []
	for oid in operators:
		if bool(operators[oid].get("online", false)):
			out.append(StringName(oid))
	out.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return out

func last_receipt_for(seq: int) -> Dictionary:
	for i in range(receipts.size() - 1, -1, -1):
		if int(receipts[i].get("seq", 0)) == seq:
			return receipts[i].duplicate(true)
	return {}

func last_receipt() -> Dictionary:
	if receipts.is_empty():
		return {}
	return (receipts[receipts.size() - 1] as Dictionary).duplicate(true)

func last_ship_ack() -> Dictionary:
	if ship_acks.is_empty():
		return {}
	return (ship_acks[ship_acks.size() - 1] as Dictionary).duplicate(true)

func event_kinds() -> Array:
	var out: Array = []
	for ev in events:
		out.append(StringName(ev.get("kind", &"")))
	return out

func garrison_version(station_id: StringName) -> int:
	return int(garrison_versions.get(String(station_id), 0))

func order_version(order_id: int) -> int:
	return int(order_versions.get(order_id, 0))

func market_version(station: StringName, commodity: StringName) -> int:
	return int(market_versions.get("%s/%s" % [String(station), String(commodity)], 0))

func market_row(station: StringName, commodity: StringName) -> Dictionary:
	if markets.has(String(station)) and markets[String(station)] is Dictionary:
		var row: Variant = (markets[String(station)] as Dictionary).get(String(commodity), null)
		if row is Dictionary:
			return (row as Dictionary).duplicate(true)
	return {}

func policy_version(well_id: StringName) -> int:
	return int(policy_versions.get(String(well_id), 0))

func policy_row(well_id: StringName) -> Dictionary:
	var row: Variant = policy_state.get(String(well_id), null)
	return (row as Dictionary).duplicate(true) if row is Dictionary else {}

func pending_batch(batch_id: int) -> Dictionary:
	for b in pending_batches:
		if b is Dictionary and int((b as Dictionary).get("id", 0)) == batch_id:
			return (b as Dictionary).duplicate(true)
	return {}

func latency_avg_ms() -> float:
	if snapshot_latency_samples.is_empty():
		return -1.0
	var total := 0.0
	for v in snapshot_latency_samples:
		total += v
	return total / float(snapshot_latency_samples.size())

func latency_max_ms() -> float:
	var best := -1.0
	for v in snapshot_latency_samples:
		best = maxf(best, v)
	return best

func interval_avg_ms() -> float:
	if snapshot_interval_samples.is_empty():
		return -1.0
	var total := 0.0
	for v in snapshot_interval_samples:
		total += v
	return total / float(snapshot_interval_samples.size())

func interval_max_ms() -> float:
	var best := 0.0
	for v in snapshot_interval_samples:
		best = maxf(best, v)
	return best
