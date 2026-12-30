extends RefCounted

## 业务界面（军令平板等）→ 权威会话的统一提交网关。
## - 单机（未开房/未入房）：走原来的进程内命令接口，行为不变；
## - 多人房间（房主或客户端）：走 RpgNetRuntime.submit_ui_command，每个业务命令都带
##   操作者序号（单调 + command_id 幂等）与目标版本（军令簿 next_id / 单条军令 version / 驻防 updated_tick）；
##   服务器按 (recv_tick, operator, seq) 稳定顺序提交，版本冲突回执附当前状态，刷新版本后可重试。
## 客户端没有本地权威世界：默认版本取自只读快照投影（orders_next_id / garrison_versions），也可显式传入。
const RpgSessionNodeName := "RpgSession"

static func active_room() -> Variant:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return null
	var owner_node: Node = (loop as SceneTree).root.get_node_or_null(RpgSessionNodeName)
	if owner_node == null:
		return null
	if owner_node.has_method("net_runtime_or_null"):
		return owner_node.call("net_runtime_or_null")
	return null

static func is_networked() -> bool:
	var r: Variant = active_room()
	return r != null and bool(r.is_room_active())

static func _is_client(r: Variant) -> bool:
	return r != null and bool(r.is_client())

static func _not_in_room() -> Dictionary:
	return {"ok": false, "code": "not_in_room", "reason": "未加入多人房间且无本地权威防务实例"}

static func _order_version(r: Variant, defense: Variant) -> int:
	if _is_client(r):
		return int(r.client_order_version())
	return int(defense.orders.next_id) if defense != null else 0

static func _garrison_version(r: Variant, defense: Variant, station_id: StringName) -> int:
	if _is_client(r):
		return int(r.client_garrison_version(station_id))
	if defense == null:
		return 0
	return int(defense.garrison_requirement(station_id).get("updated_tick", 0))

## 下达军令（issue）。target_version 默认=当前军令簿 next_id。
static func issue_order(state: Variant, defense: Variant, actor: StringName, org_id: StringName, segments: Variant,
		options: Dictionary = {}, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if defense == null:
			return _not_in_room()
		return defense.issue_order(state, actor, org_id, segments, options)
	var ver := target_version if target_version >= 0 else _order_version(r, defense)
	return r.submit_ui_command(&"military_order", {"org": org_id, "segments": segments, "options": options}, ver, opts)

## 编辑已有军令：op ∈ append / replace / reorder / withdraw。target_version 默认=该军令当前 version（客户端需显式传入）。
static func edit_order(state: Variant, defense: Variant, actor: StringName, op: StringName, order_id: int,
		data: Dictionary = {}, options: Dictionary = {}, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if defense == null:
			return _not_in_room()
		match op:
			&"append":
				var segs: Variant = data.get("segments", data.get("segment", {}))
				var spec_rows: Array = segs if segs is Array else [segs]
				var res: Dictionary = {"ok": false, "code": "bad_payload", "reason": "缺少追加的任务段"}
				for spec in spec_rows:
					res = defense.append_segment(state, actor, order_id, spec, options)
					if not bool(res.get("ok", false)):
						break
				return res
			&"replace":
				var spec: Variant = data.get("segment", data.get("segments", {}))
				return defense.replace_segment(state, actor, order_id, int(data.get("index", -1)), spec, options)
			&"reorder":
				return defense.reorder_segment(state, actor, order_id, int(data.get("from_index", -1)), int(data.get("to_index", -1)))
			&"withdraw":
				return defense.withdraw_order(state, actor, order_id, options)
		return {"ok": false, "code": "unsupported_edit", "reason": "未知军令编辑操作：" + String(op)}
	var ver := target_version
	if ver < 0:
		if _is_client(r):
			# 客户端没有本地军令簿：默认版本取只读视图中从权威回执/快照观察到的该军令版本（未知为 0）。
			ver = int(r.client_order_version_of(order_id))
		else:
			var order: Dictionary = defense.order(order_id) if defense != null else {}
			ver = int(order.get("version", 0))
	var payload := {"op": String(op), "order_id": order_id}
	for key in data:
		payload[key] = data[key]
	if not options.is_empty():
		payload["options"] = options
	return r.submit_ui_command(&"military_order_edit", payload, ver, opts)

## 修改驻防需求。target_version 默认=requirement.updated_tick（不存在为 0）。
static func garrison_update(state: Variant, defense: Variant, actor: StringName, station_id: StringName, data: Dictionary,
		target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if defense == null:
			return _not_in_room()
		return defense.set_garrison_requirement(state, actor, station_id, data)
	var ver := target_version if target_version >= 0 else _garrison_version(r, defense, station_id)
	return r.submit_ui_command(&"garrison_update", {"station": station_id, "data": data}, ver, opts)

## 请求驻防增援（会签发一条新军令，target_version=orders.next_id）。
static func request_reinforcement(state: Variant, defense: Variant, actor: StringName, station_id: StringName,
		options: Dictionary = {}, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if defense == null:
			return _not_in_room()
		return defense.request_reinforcement(state, actor, station_id, options)
	var ver := target_version if target_version >= 0 else _order_version(r, defense)
	return r.submit_ui_command(&"garrison_reinforce", {"station": station_id, "options": options}, ver, opts)

## 用于界面显示：提交是否为异步排队（房主本地也在下一权威 tick 提交并回执）。
static func is_queued_result(res: Dictionary) -> bool:
	return bool(res.get("queued", false))


## 真实市场交易（买入/卖出）：房间内走权威会话（target_version=市场版本 "station/commodity"），单机走原进程内接口。
static func market_trade(state: Variant, defense: Variant, actor: StringName, station: StringName, commodity: StringName,
		side: String, quantity: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if state == null:
			return _not_in_room()
		if side == "buy":
			return state.buy_commodity(station, commodity, quantity)
		return state.sell_commodity(station, commodity, quantity, [], UniverseState.SaleIntent.MARKET)
	var ver := target_version if target_version >= 0 else int(r.market_version_now(station, commodity))
	return r.submit_ui_command(&"market_trade", {"station": station, "commodity": commodity, "side": side, "quantity": quantity}, ver, opts)

static func market_buy(state: Variant, defense: Variant, actor: StringName, station: StringName, commodity: StringName,
		quantity: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	return market_trade(state, defense, actor, station, commodity, "buy", quantity, target_version, opts)

static func market_sell(state: Variant, defense: Variant, actor: StringName, station: StringName, commodity: StringName,
		quantity: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	return market_trade(state, defense, actor, station, commodity, "sell", quantity, target_version, opts)

## 来宾靠泊/离泊（经同一权威网关；房主端按实际舰船位置/速度/站点/泊位校验，房间配置不能指定停靠）。
static func dock_station(station: StringName, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		return _not_in_room()
	return r.submit_ui_command(&"dock", {"station": station}, 0, opts)

static func undock_station(opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		return _not_in_room()
	return r.submit_ui_command(&"undock", {}, 0, opts)

## 政策批次（保护贸易等）：原子提交整批改动；target_version=受影响井政策版本之和（缺省由网关查询）。
static func policy_batch_submit(state: Variant, defense: Variant, actor: StringName, government: StringName,
		changes: Variant, options: Dictionary = {}, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if state == null:
			return _not_in_room()
		return state.governance.submit_policy_batch(state, government, actor, changes, options)
	var wells: Array = []
	if changes is Array:
		for c in (changes as Array):
			if c is Dictionary and (c as Dictionary).has("well"):
				var w := StringName(String((c as Dictionary).get("well", "")))
				if not w.is_empty() and not wells.has(w):
					wells.append(w)
	var ver := target_version if target_version >= 0 else int(r.policy_aggregate_version_now(wells))
	return r.submit_ui_command(&"policy_batch_submit", {"government": government, "changes": changes, "options": options}, ver, opts)

static func policy_batch_withdraw(state: Variant, defense: Variant, actor: StringName, government: StringName,
		batch_id: int, reason: String = "", target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var r: Variant = active_room()
	if r == null or not bool(r.is_room_active()):
		if state == null:
			return _not_in_room()
		return state.governance.withdraw_policy_batch(state, government, actor, batch_id, reason)
	var ver := target_version
	if ver < 0:
		var wells: Array = r.policy_batch_wells_now(batch_id)
		ver = int(r.policy_aggregate_version_now(wells))
	return r.submit_ui_command(&"policy_batch_withdraw", {"government": government, "batch_id": batch_id, "reason": reason}, ver, opts)
