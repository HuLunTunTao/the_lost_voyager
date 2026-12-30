class_name RpgMemoryAuthorityPort
extends "res://scripts/net/rpg_authority_port.gd"

## 独立的内存权威世界端口：只用于协议/ENet/多端验收与示例，不依赖 UniverseState / RpgDefense / WorldRuntime。
## 支持业务命令 claim_ship（占舰，目标版本 + 同 tick 原子冲突）、buy_item（最后一件货竞争）、move_ship（跨井移动），
## ShipCommand 输入（限本人舰），断线留船（断线后按 autopilot_evacuate 托管并继续受击），按井快照与可靠事件。
## 生产接入由 UniverseState/WorldRuntime/RpgDefense 适配器实现同名的 RpgAuthorityPort 方法。

const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")
const CONTROL_PLAYER := &"player"
const CONTROL_OFFLINE := &"autopilot_evacuate"
const CONTROL_WRECK := &"wreck"
const PERM_CLAIM := &"claim"
const PERM_TRADE := &"trade"
const PERM_MOVE := &"move"
const DEFAULT_PERMISSIONS := [&"claim", &"trade", &"move"]

var ships: Dictionary = {}
var items: Dictionary = {}
var operators: Dictionary = {}
var offline_damage_per_tick: int = 0
var hazard_wells: Dictionary = {}

## 批量装载测试世界：{ships:[...], items:[...], operators:{op:{well, ship, ships, permissions}}, offline_damage_per_tick, hazard_wells}
func configure(config: Dictionary) -> void:
	ships.clear()
	items.clear()
	operators.clear()
	offline_damage_per_tick = int(config.get("offline_damage_per_tick", 0))
	hazard_wells = {}
	var raw_hazards: Variant = config.get("hazard_wells", {})
	if raw_hazards is Dictionary:
		for well in raw_hazards:
			var row: Variant = raw_hazards[well]
			if row is Dictionary:
				hazard_wells[StringName(well)] = {"damage": int(row.get("damage", 1)), "period": maxi(1, int(row.get("period", 10))),
					"source": StringName(row.get("source", &"hazard"))}
	for row in config.get("ships", []):
		if row is Dictionary:
			add_ship(row)
	for row in config.get("items", []):
		if row is Dictionary:
			add_item(row)
	var raw_ops: Variant = config.get("operators", {})
	if raw_ops is Dictionary:
		for op_id in raw_ops:
			var data: Dictionary = raw_ops[op_id] if raw_ops[op_id] is Dictionary else {}
			configure_operator(StringName(op_id), data)
	elif raw_ops is Array:
		for row in raw_ops:
			if row is Dictionary:
				configure_operator(StringName(row.get("operator", row.get("id", ""))), row)

func add_ship(data: Dictionary) -> Dictionary:
	var sid := StringName(data.get("id", &""))
	if sid.is_empty():
		return {}
	var hp := int(data.get("hp", data.get("max_hp", 100)))
	var owner := StringName(data.get("owner", &""))
	var record := {
		"id": sid, "name": String(data.get("name", String(sid))), "class": StringName(data.get("class", &"fighter")),
		"well": StringName(data.get("well", &"")), "x": float(data.get("x", 0.0)), "y": float(data.get("y", 0.0)),
		"vx": float(data.get("vx", 0.0)), "vy": float(data.get("vy", 0.0)), "hp": hp,
		"max_hp": int(data.get("max_hp", maxi(hp, 1))), "owner": owner, "order_version": int(data.get("order_version", 1)),
		"destroyed": false, "control": CONTROL_PLAYER if not owner.is_empty() else &"autopilot",
		"last_input": {}, "last_input_tick": -1, "aim": Vector2.RIGHT, "fire_slots": [false, false, false, false],
	}
	ships[sid] = record
	if not owner.is_empty():
		var op := ensure_operator(owner)
		if not (op.ships as Array).has(sid):
			op.ships.append(sid)
		if StringName(op.ship).is_empty():
			op.ship = sid
		if StringName(op.well).is_empty():
			op.well = record.well
	return record

func add_item(data: Dictionary) -> Dictionary:
	var iid := StringName(data.get("id", &""))
	if iid.is_empty():
		return {}
	var record := {"id": iid, "name": String(data.get("name", String(iid))), "well": StringName(data.get("well", &"")),
		"stock": maxi(0, int(data.get("stock", 0))), "price": maxi(0, int(data.get("price", 10))),
		"version": int(data.get("version", 1))}
	items[iid] = record
	return record

func ensure_operator(operator: StringName) -> Dictionary:
	if not operators.has(operator):
		operators[operator] = {"operator": operator, "well": &"", "ship": &"", "ships": [],
			"permissions": DEFAULT_PERMISSIONS.duplicate(), "control_mode": &"autopilot", "name": String(operator)}
	return operators[operator]

func configure_operator(operator: StringName, data: Dictionary) -> void:
	var record := ensure_operator(operator)
	record.well = StringName(data.get("well", record.well))
	record.ship = StringName(data.get("ship", record.ship))
	record.name = String(data.get("name", record.name))
	if data.has("permissions") and data.permissions is Array:
		var perms: Array = []
		for p in data.permissions:
			perms.append(StringName(p))
		record.permissions = perms
	var extra_ships: Variant = data.get("ships", [])
	if extra_ships is Array:
		for sid in extra_ships:
			var ship_id := StringName(sid)
			if not (record.ships as Array).has(ship_id):
				record.ships.append(ship_id)
	if ships.has(record.ship):
		var ship: Dictionary = ships[record.ship]
		ship.owner = operator
		ship.control = CONTROL_PLAYER
		if StringName(record.well).is_empty():
			record.well = ship.well
		if not (record.ships as Array).has(record.ship):
			(record.ships as Array).append(record.ship)
	record.control_mode = CONTROL_PLAYER

func _has_permission(op: Dictionary, permission: StringName) -> bool:
	var perms: Array = op.get("permissions", DEFAULT_PERMISSIONS)
	return perms.is_empty() or perms.has(&"all") or perms.has(permission)

# ---------------------------------------------------------------------------
# RpgAuthorityPort 实现

func operator_context(operator: StringName, _session: Variant) -> Dictionary:
	if not operators.has(operator):
		return {}
	var op: Dictionary = operators[operator]
	return {"well": StringName(op.well), "ship": StringName(op.ship), "ships": (op.ships as Array).duplicate(),
		"control_mode": StringName(op.control_mode), "name": op.name}

func controls_ship(operator: StringName, ship_id: StringName, _session: Variant) -> bool:
	var ship: Dictionary = ships.get(ship_id, {})
	if ship.is_empty() or bool(ship.destroyed):
		return false
	return StringName(ship.owner) == operator

func command_permission(operator: StringName, command: Dictionary, _session: Variant) -> Dictionary:
	var op: Dictionary = operators.get(operator, {})
	if op.is_empty():
		return {"ok": false, "code": "unknown_operator", "reason": "未知操作者"}
	var kind := StringName(String(command.get("kind", "")))
	var need: StringName = &""
	match kind:
		&"claim_ship":
			need = PERM_CLAIM
		&"buy_item":
			need = PERM_TRADE
		&"move_ship":
			need = PERM_MOVE
		_:
			return {"ok": true, "code": "ok", "reason": ""}
	if need.is_empty() or _has_permission(op, need):
		return {"ok": true, "code": "ok", "reason": ""}
	return {"ok": false, "code": "forbidden", "reason": "操作者 %s 没有权限 %s" % [String(operator), String(need)]}

func command_apply(operator: StringName, command: Dictionary, session: Variant) -> Dictionary:
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	var target_version := int(command.get("target_version", -1))
	match StringName(String(command.get("kind", ""))):
		&"claim_ship":
			return _apply_claim_ship(operator, payload, target_version, session)
		&"buy_item":
			return _apply_buy_item(operator, payload, target_version, session)
		&"move_ship":
			return _apply_move_ship(operator, payload, target_version, session)
	return {"ok": false, "code": "unsupported_command", "reason": "未知业务命令：" + String(command.get("kind", ""))}

func command_state(operator: StringName, command: Dictionary, session: Variant) -> Dictionary:
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	match StringName(String(command.get("kind", ""))):
		&"claim_ship", &"move_ship":
			return _ship_state(ships.get(StringName(String(payload.get("ship_id", ""))), {}), session)
		&"buy_item":
			return _item_state(items.get(StringName(String(payload.get("item_id", ""))), {}))
	return {}

func _apply_claim_ship(operator: StringName, payload: Dictionary, target_version: int, session: Variant) -> Dictionary:
	var ship_id := StringName(String(payload.get("ship_id", "")))
	var ship: Dictionary = ships.get(ship_id, {})
	if ship.is_empty():
		return {"ok": false, "code": "unknown_ship", "reason": "目标舰不存在：" + String(ship_id)}
	if bool(ship.destroyed):
		return {"ok": false, "code": "ship_destroyed", "reason": "目标舰已损毁", "state": _ship_state(ship, session)}
	var version := int(ship.order_version)
	if target_version != version:
		return {"ok": false, "code": "version_conflict",
			"reason": "目标版本已变化：当前 v%d，提交 v%d" % [version, target_version], "state": _ship_state(ship, session)}
	var op: Dictionary = ensure_operator(operator)
	if StringName(op.well).is_empty() or StringName(op.well) != StringName(ship.well):
		return {"ok": false, "code": "not_in_well", "reason": "目标舰不在操作者当前井", "state": _ship_state(ship, session)}
	var owner := StringName(ship.owner)
	if not owner.is_empty() and owner != operator:
		return {"ok": false, "code": "ship_busy",
			"reason": "%s 已被 %s 占用（当前状态 v%d）" % [ship.name, String(owner), version], "state": _ship_state(ship, session)}
	if owner == operator:
		return {"ok": true, "code": "already_owned", "reason": "已由本人占用", "state": _ship_state(ship, session),
			"result": {"ship": ship_id, "owner": operator, "order_version": version, "already": true}}
	ship.owner = operator
	ship.order_version = version + 1
	ship.control = CONTROL_PLAYER
	if not (op.ships as Array).has(ship_id):
		(op.ships as Array).append(ship_id)
	if StringName(op.ship).is_empty():
		op.ship = ship_id
	var state := _ship_state(ship, session)
	return {"ok": true, "code": "ok", "reason": "", "state": state,
		"result": {"ship": ship_id, "owner": operator, "order_version": int(ship.order_version), "state": state},
		"events": [{"kind": &"ship_claimed", "well": StringName(ship.well),
			"payload": {"ship": ship_id, "owner": operator, "order_version": int(ship.order_version)}}]}

func _apply_buy_item(operator: StringName, payload: Dictionary, target_version: int, session: Variant) -> Dictionary:
	var item_id := StringName(String(payload.get("item_id", "")))
	var item: Dictionary = items.get(item_id, {})
	if item.is_empty():
		return {"ok": false, "code": "unknown_item", "reason": "商品不存在：" + String(item_id)}
	var qty := int(payload.get("qty", 1))
	if qty <= 0 or qty > 999:
		return {"ok": false, "code": "bad_qty", "reason": "数量无效", "state": _item_state(item)}
	var version := int(item.version)
	if target_version != version:
		return {"ok": false, "code": "version_conflict",
			"reason": "商品版本已变化：当前 v%d，提交 v%d" % [version, target_version], "state": _item_state(item)}
	var op: Dictionary = ensure_operator(operator)
	if StringName(op.well).is_empty() or StringName(op.well) != StringName(item.well):
		return {"ok": false, "code": "not_in_well", "reason": "商品不在操作者当前井", "state": _item_state(item)}
	if int(item.stock) < qty:
		return {"ok": false, "code": "sold_out", "reason": "库存不足：剩余 %d，请求 %d" % [int(item.stock), qty], "state": _item_state(item)}
	item.stock = int(item.stock) - qty
	item.version = version + 1
	var state := _item_state(item)
	return {"ok": true, "code": "ok", "reason": "", "state": state,
		"result": {"item": item_id, "buyer": operator, "qty": qty, "remaining": int(item.stock), "version": int(item.version), "state": state},
		"events": [{"kind": &"item_sold", "well": StringName(item.well),
			"payload": {"item": item_id, "buyer": operator, "qty": qty, "remaining": int(item.stock), "version": int(item.version)}}]}

func _apply_move_ship(operator: StringName, payload: Dictionary, target_version: int, session: Variant) -> Dictionary:
	var ship_id := StringName(String(payload.get("ship_id", "")))
	var ship: Dictionary = ships.get(ship_id, {})
	if ship.is_empty():
		return {"ok": false, "code": "unknown_ship", "reason": "目标舰不存在：" + String(ship_id)}
	if bool(ship.destroyed):
		return {"ok": false, "code": "ship_destroyed", "reason": "目标舰已损毁", "state": _ship_state(ship, session)}
	if StringName(ship.owner) != operator:
		return {"ok": false, "code": "not_owner", "reason": "只能调动本人舰船", "state": _ship_state(ship, session)}
	var version := int(ship.order_version)
	if target_version != version:
		return {"ok": false, "code": "version_conflict", "reason": "目标版本已变化：当前 v%d，提交 v%d" % [version, target_version], "state": _ship_state(ship, session)}
	var well := StringName(String(payload.get("well_id", "")))
	if well.is_empty():
		return {"ok": false, "code": "bad_well", "reason": "目标井无效", "state": _ship_state(ship, session)}
	ship.well = well
	ship.order_version = version + 1
	ship.x = float(payload.get("x", ship.x))
	ship.y = float(payload.get("y", ship.y))
	ship.vx = float(payload.get("vx", ship.vx))
	ship.vy = float(payload.get("vy", ship.vy))
	var op: Dictionary = ensure_operator(operator)
	if StringName(op.ship) == ship_id:
		op.well = well
	var state := _ship_state(ship, session)
	return {"ok": true, "code": "ok", "reason": "", "state": state,
		"result": {"ship": ship_id, "owner": operator, "well": well, "order_version": int(ship.order_version), "state": state},
		"events": [{"kind": &"ship_moved", "well": well, "payload": {"ship": ship_id, "owner": operator, "from_well": StringName(payload.get("from_well", &"")),
			"to_well": well, "version": int(ship.order_version)}}]}

func _ship_state(ship: Dictionary, session: Variant) -> Dictionary:
	if ship.is_empty():
		return {}
	var owner := StringName(ship.owner)
	var online := false
	if not owner.is_empty() and session != null and session.has_method("is_operator_online"):
		online = bool(session.is_operator_online(owner))
	return {"ship": StringName(ship.id), "name": ship.name, "well": StringName(ship.well), "owner": owner,
		"online": online, "control": StringName(ship.control), "order_version": int(ship.order_version),
		"hp": int(ship.hp), "max_hp": int(ship.max_hp), "x": float(ship.x), "y": float(ship.y), "destroyed": bool(ship.destroyed)}

func _item_state(item: Dictionary) -> Dictionary:
	if item.is_empty():
		return {}
	return {"item": StringName(item.id), "name": item.name, "well": StringName(item.well), "stock": int(item.stock),
		"price": int(item.price), "version": int(item.version)}

func apply_ship_input(operator: StringName, ship_id: StringName, input: Dictionary, tick: int, _session: Variant) -> Dictionary:
	var ship: Dictionary = ships.get(ship_id, {})
	if ship.is_empty():
		return {"ok": false, "code": "unknown_ship", "reason": "未知舰船"}
	if bool(ship.destroyed):
		return {"ok": false, "code": "ship_destroyed", "reason": "舰船已损毁"}
	if StringName(ship.owner) != operator:
		return {"ok": false, "code": "forbidden_ship", "reason": "该舰不由操作者控制"}
	var thrust := Vector2.ZERO
	var raw: Variant = input.get("thrust", input.get("move", Vector2.ZERO))
	if raw is Vector2:
		thrust = raw
	elif raw is Dictionary:
		thrust = Vector2(float(raw.get("x", 0.0)), float(raw.get("y", 0.0)))
	thrust = Vector2(clampf(thrust.x, -1.0, 1.0), clampf(thrust.y, -1.0, 1.0))
	var speed := maxf(0.0, float(input.get("speed", 120.0)))
	var aim := Vector2.RIGHT
	if input.get("aim", Vector2.RIGHT) is Vector2:
		aim = input.get("aim", Vector2.RIGHT)
	var slots: Array = [false, false, false, false]
	if input.get("fire_slots", []) is Array:
		for i in mini(4, (input.get("fire_slots", []) as Array).size()):
			slots[i] = bool(input.fire_slots[i])
	ship.vx = thrust.x * speed
	ship.vy = thrust.y * speed
	ship.aim = aim
	ship.fire_slots = slots
	ship.last_input = {"thrust": thrust, "aim": aim, "fire_slots": slots.duplicate(), "speed": speed}
	ship.last_input_tick = tick
	return {"ok": true, "code": "ok", "reason": "", "result": {"ship": ship_id, "tick": tick, "x": float(ship.x), "y": float(ship.y),
		"vx": float(ship.vx), "vy": float(ship.vy), "thrust": thrust}}

func on_operator_online(operator: StringName, _resume: bool, _session: Variant) -> Dictionary:
	var op: Dictionary = ensure_operator(operator)
	op.control_mode = CONTROL_PLAYER
	for sid in op.ships:
		if ships.has(sid) and not bool(ships[sid].destroyed):
			ships[sid].control = CONTROL_PLAYER
	return {"control": "player"}

func on_operator_offline(operator: StringName, _reason: StringName, _session: Variant) -> Dictionary:
	var op: Dictionary = operators.get(operator, {})
	if op.is_empty():
		return {"control": "autopilot_evacuate"}
	op.control_mode = CONTROL_OFFLINE
	for sid in op.ships:
		if ships.has(sid) and not bool(ships[sid].destroyed):
			ships[sid].control = CONTROL_OFFLINE
	return {"control": "autopilot_evacuate"}

func tick(tick: int, session: Variant) -> Array:
	var specs: Array = []
	var ids: Array = ships.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for sid in ids:
		var ship: Dictionary = ships[sid]
		if bool(ship.destroyed):
			continue
		if not is_zero_approx(float(ship.vx)) or not is_zero_approx(float(ship.vy)):
			ship.x = float(ship.x) + float(ship.vx) / 60.0
			ship.y = float(ship.y) + float(ship.vy) / 60.0
		var owner := StringName(ship.owner)
		if offline_damage_per_tick > 0 and not owner.is_empty():
			var online := bool(session.is_operator_online(owner)) if session != null and session.has_method("is_operator_online") else false
			# 仅对“曾经上线后断线”的操作者舰船施加断线托管受击；新局尚未加入的操作者不算断线。
			var was_online := bool(session.operator_was_online(owner)) if session != null and session.has_method("operator_was_online") else true
			if not online and was_online:
				specs.append_array(_damage(ship, offline_damage_per_tick, &"offline_evacuation", tick))
		var hazard: Dictionary = hazard_wells.get(StringName(ship.well), {})
		if not hazard.is_empty():
			var period := maxi(1, int(hazard.get("period", 10)))
			if tick % period == 0:
				specs.append_array(_damage(ship, maxi(1, int(hazard.get("damage", 1))), StringName(hazard.get("source", &"hazard")), tick))
	return specs

func _damage(ship: Dictionary, amount: int, source: StringName, tick: int) -> Array:
	if bool(ship.destroyed):
		return []
	var before := int(ship.hp)
	ship.hp = maxi(0, before - maxi(0, amount))
	var specs: Array = [{"kind": &"ship_damaged", "well": StringName(ship.well),
		"payload": {"ship": StringName(ship.id), "amount": before - int(ship.hp), "hp": int(ship.hp),
			"max_hp": int(ship.max_hp), "source": source, "tick": tick}}]
	if int(ship.hp) <= 0 and not bool(ship.destroyed):
		ship.destroyed = true
		ship.control = CONTROL_WRECK
		ship.vx = 0.0
		ship.vy = 0.0
		specs.append({"kind": &"ship_destroyed", "well": StringName(ship.well),
			"payload": {"ship": StringName(ship.id), "source": source, "tick": tick}})
	return specs

## 测试/集成辅助：对某舰施加真实伤害，立即通过 session.record_event 发布事件（不经过 tick）。
func damage_ship(ship_id: StringName, amount: int, source: StringName, session: Variant, tick: int = -1) -> Dictionary:
	var ship: Dictionary = ships.get(ship_id, {})
	if ship.is_empty():
		return {"ok": false, "reason": "unknown_ship"}
	var at_tick := tick if tick >= 0 else int(session.tick)
	var specs := _damage(ship, amount, source, at_tick)
	var recorded: Array = []
	for spec in specs:
		recorded.append(session.record_event(StringName(spec.kind), StringName(spec.well), spec.payload))
	return {"ok": true, "ship": ship_id, "hp": int(ship.hp), "max_hp": int(ship.max_hp), "destroyed": bool(ship.destroyed), "events": recorded}

## 房主会话快照端口导出/导入：保存内存世界（舰船/商品/操作者/跨井占有/危险井/离线托管压力）。
func export_state() -> Dictionary:
	return {"kind": "memory", "data": {
		"ships": ships.duplicate(true),
		"items": items.duplicate(true),
		"operators": operators.duplicate(true),
		"offline_damage_per_tick": offline_damage_per_tick,
		"hazard_wells": hazard_wells.duplicate(true),
	}}

func import_state(state: Dictionary) -> bool:
	if not state is Dictionary or String(state.get("kind", "")) != "memory":
		return false
	var err := HostSnapshot.validate_port(state)
	if not err.is_empty():
		return false
	var data: Dictionary = state.data
	ships.clear()
	items.clear()
	operators.clear()
	hazard_wells.clear()
	for key in data.ships:
		var src: Dictionary = data.ships[key]
		var row: Dictionary = src.duplicate(true)
		row.id = StringName(String(row.id))
		row.class = StringName(String(row.class))
		row.well = StringName(String(row.well))
		row.owner = StringName(String(row.owner))
		row.control = StringName(String(row.control))
		row.aim = Vector2(row.aim)
		row.fire_slots = (row.fire_slots as Array).duplicate()
		if row.has("fire_held"):
			row.fire_held = (row.fire_held as Array).duplicate()
		if row.last_input is Dictionary:
			var li: Dictionary = (row.last_input as Dictionary).duplicate(true)
			if li.get("thrust") is Vector2:
				li["thrust"] = Vector2(li.thrust)
			if li.get("aim") is Vector2:
				li["aim"] = Vector2(li.aim)
			if li.get("fire_slots") is Array:
				li["fire_slots"] = (li.fire_slots as Array).duplicate()
			row.last_input = li
		ships[row.id] = row
	for key in data.items:
		var src: Dictionary = data.items[key]
		var row: Dictionary = src.duplicate(true)
		row.id = StringName(String(row.id))
		row.well = StringName(String(row.well))
		items[row.id] = row
	for key in data.operators:
		var src: Dictionary = data.operators[key]
		var row: Dictionary = src.duplicate(true)
		row.operator = StringName(String(row.operator))
		row.well = StringName(String(row.well))
		row.ship = StringName(String(row.ship))
		row.control_mode = StringName(String(row.control_mode))
		var ship_ids: Array = []
		for sid in row.ships:
			ship_ids.append(StringName(String(sid)))
		row.ships = ship_ids
		var perms: Array = []
		for perm in row.permissions:
			perms.append(StringName(String(perm)))
		row.permissions = perms
		operators[row.operator] = row
	for key in data.hazard_wells:
		var src: Dictionary = data.hazard_wells[key]
		hazard_wells[StringName(String(key))] = {"damage": int(src.damage), "period": int(src.period),
			"source": StringName(String(src.source))}
	offline_damage_per_tick = int(data.offline_damage_per_tick)
	return true

func well_snapshot(session: Variant, well_id: StringName, viewer: StringName) -> Dictionary:
	var ship_ids: Array = ships.keys()
	ship_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var rows: Array = []
	for sid in ship_ids:
		var ship: Dictionary = ships[sid]
		if StringName(ship.well) != well_id:
			continue
		var owner := StringName(ship.owner)
		var online := false
		if not owner.is_empty() and session != null and session.has_method("is_operator_online"):
			online = bool(session.is_operator_online(owner))
		rows.append({"id": StringName(ship.id), "name": ship.name, "class": StringName(ship.class), "well": well_id,
			"x": float(ship.x), "y": float(ship.y), "vx": float(ship.vx), "vy": float(ship.vy), "hp": int(ship.hp),
			"max_hp": int(ship.max_hp), "owner": owner, "operator": owner, "online": online, "control": StringName(ship.control),
			"order_version": int(ship.order_version), "destroyed": bool(ship.destroyed),
			"viewer_controls": owner == viewer and online and not bool(ship.destroyed)})
	var item_ids: Array = items.keys()
	item_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var item_rows: Array = []
	for iid in item_ids:
		var item: Dictionary = items[iid]
		if StringName(item.well) == well_id:
			item_rows.append({"id": StringName(item.id), "name": item.name, "well": well_id, "stock": int(item.stock),
				"price": int(item.price), "version": int(item.version)})
	return {"ships": rows, "items": item_rows}
