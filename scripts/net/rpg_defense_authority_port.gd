class_name RpgDefenseAuthorityPort
extends "res://scripts/net/rpg_authority_port.gd"

## 生产接线适配器：把 RpgAuthorityPort 业务命令/快照/输入映射到真实 UniverseState + RpgDefense（duck typing）。
## 只调用未修改的公开接口：s.defense.issue_order / set_garrison_requirement / orgs / orders / ships / ship_view、
## OrganizationAccess.military_authority / controls。WorldRuntime 与 BattleHost 的太空托管由对应 worker 消费
## take_ship_inputs() 与离线 control 标记；本适配器不修改 UniverseState / WorldRuntime / 战斗宿主代码。
## 业务命令：
##   kind="military_order": payload {org: StringName, segments: Array|Dictionary, options?: Dictionary}
##       target_version = 下单前 RpgDefense.orders.next_id（军令簿版本）；同 tick 并发仅首条成功，另一条 version_conflict 并附当前状态；
##       刷新版本后重试仍受 RpgDefense 原子预留/权限/交战许可拒绝（如 ship_unavailable）。
##       成功事件：order_issued {order_id, org, actor, type, well}；延迟/到达/完成等由防务/世界时钟继续推进。
##   kind="garrison_update": payload {station: StringName, data: {min_ships?, delegate?, priority?, owner?, government?, active?}}
##       target_version = 驻防需求 updated_tick（不存在为 0）；需控制责任政府。成功事件 garrison_updated。
const Access := preload("res://scripts/rpg/organization_access.gd")
const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")

var state: Variant = null
var defense: Variant = null
## operator -> {operator, well, ship, ships:[...], permissions:[...], control_mode}
var operators: Dictionary = {}
## ship_id -> control（player / autopilot_evacuate）
var ship_control: Dictionary = {}
## ship_id -> 最近一次由权威会话校验过的 ShipCommand（供 WorldRuntime/BattleHost 每 tick 取走）
var pending_inputs: Dictionary = {}
var _ship_owner: Dictionary = {}

func bind(s: Variant) -> bool:
	state = s
	defense = null
	if s != null:
		defense = s.get("defense")
		if defense == null and s.has_meta("defense"):
			defense = s.get_meta("defense")
	operators.clear()
	ship_control.clear()
	pending_inputs.clear()
	_ship_owner.clear()
	return defense != null

## 配置操作者：{well, ship?, ships?: [defense.ship.id], permissions?: [all|order|garrison|ship], control_mode?}
func configure_operator(operator: StringName, data: Dictionary) -> Dictionary:
	var record := {"operator": operator, "well": StringName(data.get("well", &"")), "ship": StringName(data.get("ship", &"")),
		"ships": [], "permissions": [&"all"], "control_mode": &"player"}
	if data.get("permissions", null) is Array:
		var perms: Array = []
		for item in data.permissions:
			perms.append(StringName(item))
		record.permissions = perms
	if data.get("ships", null) is Array:
		for sid in data.ships:
			var ship_id := StringName(sid)
			if not (record.ships as Array).has(ship_id):
				(record.ships as Array).append(ship_id)
			_ship_owner[ship_id] = operator
	if not StringName(record.ship).is_empty() and not (record.ships as Array).has(record.ship):
		(record.ships as Array).append(record.ship)
		_ship_owner[StringName(record.ship)] = operator
	if StringName(record.well).is_empty() and defense != null:
		for sid in record.ships:
			if defense.ships.has(sid) and not StringName(defense.ships[sid].get("well", &"")).is_empty():
				record.well = StringName(defense.ships[sid].well)
				break
	if StringName(record.ship).is_empty() and not (record.ships as Array).is_empty():
		record.ship = StringName(record.ships[0])
	operators[operator] = record
	return record.duplicate(true)

func _has_permission(operator: StringName, perm: StringName) -> bool:
	var op: Dictionary = operators.get(operator, {})
	if op.is_empty():
		return false
	var perms: Array = op.get("permissions", [&"all"])
	return perms.is_empty() or perms.has(&"all") or perms.has(perm)

func _capable(ship: Dictionary) -> bool:
	if ship.is_empty() or int(ship.get("hp", 0)) <= 0:
		return false
	return not (StringName(ship.get("state", &"")) in [&"disabled", &"lost", &"surrender", &"destroyed"])

func operator_context(operator: StringName, _session: Variant) -> Dictionary:
	if not operators.has(operator) or defense == null:
		return {}
	var op: Dictionary = operators[operator]
	var ships: Array = []
	for sid in op.ships:
		if defense.ships.has(sid):
			ships.append(StringName(sid))
	var well := StringName(op.well)
	if well.is_empty() and not ships.is_empty():
		well = StringName(defense.ships[ships[0]].get("well", &""))
	return {"well": well, "ship": StringName(op.ship), "ships": ships, "control_mode": StringName(op.control_mode),
		"name": String(operator)}

func controls_ship(operator: StringName, ship_id: StringName, _session: Variant) -> bool:
	if defense == null or not operators.has(operator):
		return false
	var op: Dictionary = operators[operator]
	if not (op.ships as Array).has(ship_id) or not defense.ships.has(ship_id):
		return false
	return _capable(defense.ships[ship_id])

func _first_segment(segments: Variant) -> Dictionary:
	if segments is Dictionary:
		return segments
	if segments is Array and not (segments as Array).is_empty() and segments[0] is Dictionary:
		return segments[0]
	return {}

func _manager_ship_well() -> StringName:
	return &""

func command_permission(operator: StringName, command: Dictionary, _session: Variant) -> Dictionary:
	if defense == null or state == null:
		return {"ok": false, "code": "no_defense", "reason": "未绑定 UniverseState/RpgDefense"}
	if not operators.has(operator):
		return {"ok": false, "code": "forbidden", "reason": "操作者未登记舰队/驻地"}
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	match StringName(String(command.get("kind", ""))):
		&"military_order":
			if not _has_permission(operator, &"order"):
				return {"ok": false, "code": "forbidden", "reason": "无军令权限"}
			var org_id := StringName(String(payload.get("org", "")))
			var seg := _first_segment(payload.get("segments", []))
			var kind := StringName(String(seg.get("kind", "")))
			var well_id := StringName(String(seg.get("well", "")))
			var auth: Dictionary = Access.military_authority(state, org_id, operator, kind, well_id)
			if not bool(auth.get("ok", false)):
				return {"ok": false, "code": String(auth.get("code", "forbidden")), "reason": String(auth.get("reason", "无军令权限"))}
			return {"ok": true, "code": "ok", "reason": ""}
		&"garrison_update":
			if not _has_permission(operator, &"garrison"):
				return {"ok": false, "code": "forbidden", "reason": "无驻防设置权限"}
			var station_id := StringName(String(payload.get("station", "")))
			var req: Dictionary = defense.garrison_requirement(station_id)
			var government: StringName = StringName(req.get("government", StringName(String((payload.get("data", {}) as Dictionary).get("government", "")))))
			if government.is_empty() or not s_has_government(government):
				return {"ok": false, "code": "unknown_requirement", "reason": "未知驻防需求"}
			if not Access.new(state, operator).controls(government):
				return {"ok": false, "code": "forbidden", "reason": "只有责任政府首脑或控制者可调整驻防需求"}
			return {"ok": true, "code": "ok", "reason": ""}
	return {"ok": true, "code": "ok", "reason": ""}

func s_has_government(government: StringName) -> bool:
	if state == null:
		return false
	var govs: Variant = state.governance.governments
	return govs is Dictionary and (govs as Dictionary).has(government)

func _order_state(org_id: StringName, payload: Dictionary, command: Dictionary) -> Dictionary:
	var next_id := int(defense.orders.next_id) if defense != null else 0
	var org_version := 1
	if defense != null and defense.orgs.has(org_id):
		org_version = int(defense.orgs[org_id].get("version", 1))
	var state_row := {"next_order_id": next_id, "org_version": org_version, "target_version_kind": "orders_next_id"}
	if defense != null and defense.orgs.has(org_id):
		state_row["org_status"] = StringName(defense.orgs[org_id].get("status", &"active"))
	return state_row

func _garrison_version(station_id: StringName) -> int:
	if defense == null:
		return 0
	var req: Dictionary = defense.garrison_requirement(station_id)
	return int(req.get("updated_tick", 0)) if not req.is_empty() else 0

func command_apply(operator: StringName, command: Dictionary, session: Variant) -> Dictionary:
	if defense == null or state == null:
		return {"ok": false, "code": "no_defense", "reason": "未绑定 UniverseState/RpgDefense"}
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	var expected := int(command.get("target_version", -1))
	match StringName(String(command.get("kind", ""))):
		&"military_order":
			var org_id := StringName(String(payload.get("org", "")))
			if not defense.orgs.has(org_id):
				return {"ok": false, "code": "unknown_org", "reason": "未知组织：" + String(org_id), "state": _order_state(org_id, payload, command)}
			var current_next := int(defense.orders.next_id)
			if expected != current_next:
				var state_now := _order_state(org_id, payload, command)
				return {"ok": false, "code": "version_conflict",
					"reason": "军令簿版本已变化：当前 next_order_id=%d，提交 target_version=%d" % [current_next, expected], "state": state_now}
			var segments: Variant = payload.get("segments", [])
			var options: Dictionary = payload.get("options", {}) if payload.get("options", {}) is Dictionary else {}
			var result: Variant = defense.issue_order(state, operator, org_id, segments, options)
			var res: Dictionary = result if result is Dictionary else {"ok": false, "code": "rejected", "reason": "issue_order 无返回"}
			var state_after := _order_state(org_id, payload, command)
			if not bool(res.get("ok", false)):
				return {"ok": false, "code": String(res.get("code", "rejected")), "reason": String(res.get("reason", "")), "state": state_after}
			var first := _first_segment(segments)
			var well_id := StringName(String(first.get("well", "")))
			var order_id := int(res.get("order_id", 0))
			return {"ok": true, "code": "ok", "reason": "",
				"result": {"order_id": order_id, "segment_id": String(res.get("segment_id", "")), "state": String(res.get("state", "")),
					"eta_tick": int(res.get("eta_tick", -1)), "risk": String(res.get("risk", "")), "state_after": state_after},
				"state": state_after,
				"events": [{"kind": &"order_issued", "well": well_id,
					"payload": {"order_id": order_id, "org": org_id, "actor": operator, "type": String(first.get("kind", "")),
						"eta_tick": int(res.get("eta_tick", -1)), "next_order_id": int(state_after.next_order_id)}}]}
		&"garrison_update":
			var station_id := StringName(String(payload.get("station", "")))
			var current_ver := _garrison_version(station_id)
			if expected != current_ver:
				return {"ok": false, "code": "version_conflict",
					"reason": "驻防需求版本已变化：当前 %d，提交 %d" % [current_ver, expected], "state": _garrison_state(station_id)}
			var data: Dictionary = payload.get("data", {}) if payload.get("data", {}) is Dictionary else {}
			var gres: Variant = defense.set_garrison_requirement(state, operator, station_id, data)
			var g: Dictionary = gres if gres is Dictionary else {"ok": false, "code": "rejected", "reason": ""}
			var st := _garrison_state(station_id)
			if not bool(g.get("ok", false)):
				return {"ok": false, "code": String(g.get("code", "rejected")), "reason": String(g.get("reason", "")), "state": st}
			var req: Dictionary = defense.garrison_requirement(station_id)
			return {"ok": true, "code": "ok", "reason": String(g.get("reason", "")),
				"result": {"station": station_id, "requirement": req.duplicate(true), "state_after": st}, "state": st,
				"events": [{"kind": &"garrison_updated", "well": StringName(req.get("well", &"")),
					"payload": {"station": station_id, "actor": operator, "min_ships": int(req.get("min_ships", 0)),
						"delegate": StringName(req.get("delegate", &"")), "priority": int(req.get("priority", 1))}}]}
	return {"ok": false, "code": "unsupported_command", "reason": "RpgDefenseAuthorityPort 不支持的业务命令：" + String(command.get("kind", ""))}

func _garrison_state(station_id: StringName) -> Dictionary:
	if defense == null:
		return {}
	var req: Dictionary = defense.garrison_requirement(station_id)
	if req.is_empty():
		return {"station": station_id, "updated_tick": 0, "exists": false}
	var st: Dictionary = defense.garrison_status(state, station_id) if state != null else {}
	return {"station": station_id, "updated_tick": int(req.get("updated_tick", 0)),
		"min_ships": int(req.get("min_ships", 0)), "delegate": StringName(req.get("delegate", &"")),
		"priority": int(req.get("priority", 1)), "well": StringName(req.get("well", &"")), "exists": true,
		"on_count": int(st.get("on_count", 0)), "gap": int(st.get("gap", 0))}

func command_state(_operator: StringName, command: Dictionary, _session: Variant) -> Dictionary:
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	match StringName(String(command.get("kind", ""))):
		&"military_order":
			return _order_state(StringName(String(payload.get("org", ""))), payload, command)
		&"garrison_update":
			return _garrison_state(StringName(String(payload.get("station", ""))))
	return {}

func apply_ship_input(operator: StringName, ship_id: StringName, input: Dictionary, tick: int, _session: Variant) -> Dictionary:
	if defense == null or not defense.ships.has(ship_id):
		return {"ok": false, "code": "unknown_ship", "reason": "未知舰船"}
	if not controls_ship(operator, ship_id, _session):
		return {"ok": false, "code": "forbidden_ship", "reason": "该舰不由操作者控制"}
	var ship: Dictionary = defense.ships[ship_id]
	var well := StringName(ship.get("well", &""))
	pending_inputs[ship_id] = {"operator": operator, "ship": ship_id, "input": input.duplicate(true), "tick": tick, "well": well}
	return {"ok": true, "code": "ok", "reason": "", "result": {"ship": ship_id, "tick": tick, "well": well, "operator": operator}}

## 取走并清空自上次调用以来通过权威会话校验的 ShipCommand（WorldRuntime/BattleHost 宿主每 tick 消费）。
func take_ship_inputs() -> Dictionary:
	var out := pending_inputs.duplicate(true)
	pending_inputs.clear()
	return out

func on_operator_online(operator: StringName, _resume: bool, _session: Variant) -> Dictionary:
	if operators.has(operator):
		operators[operator].control_mode = &"player"
		for sid in operators[operator].ships:
			ship_control[StringName(sid)] = &"player"
	return {"control": "player"}

func on_operator_offline(operator: StringName, _reason: StringName, _session: Variant) -> Dictionary:
	if operators.has(operator):
		operators[operator].control_mode = &"autopilot_evacuate"
		for sid in operators[operator].ships:
			ship_control[StringName(sid)] = &"autopilot_evacuate"
	return {"control": "autopilot_evacuate"}

func tick(_tick: int, _session: Variant) -> Array:
	return []

## 房主会话快照端口导出/导入：保存操作者配置、舰船控制与跨井占有映射（世界本体由 UniverseState 存档保存）。
func _export_defense_data() -> Dictionary:
	var op_copy := {}
	for op_key in operators:
		var src: Dictionary = operators[op_key]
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
		if row.has("host_player"):
			row.host_player = bool(row.host_player)
		if row.has("title"):
			row.title = String(row.title)
		op_copy[StringName(String(op_key))] = row
	var control_copy := {}
	for sid in ship_control:
		control_copy[StringName(String(sid))] = StringName(String(ship_control[sid]))
	var owner_copy := {}
	for sid in _ship_owner:
		owner_copy[StringName(String(sid))] = StringName(String(_ship_owner[sid]))
	return {"operators": op_copy, "ship_control": control_copy, "ship_owner": owner_copy, "offline_since": {}}

func export_state() -> Dictionary:
	return {"kind": "defense", "data": _export_defense_data()}

func _import_defense_data(data: Dictionary) -> void:
	operators.clear()
	ship_control.clear()
	pending_inputs.clear()
	_ship_owner.clear()
	for op_key in data.operators:
		var src: Dictionary = data.operators[op_key]
		var row: Dictionary = src.duplicate(true)
		var op_id := StringName(String(row.operator))
		row.operator = op_id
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
		if row.has("host_player"):
			row.host_player = bool(row.host_player)
		if row.has("title"):
			row.title = String(row.title)
		operators[op_id] = row
		for sid in ship_ids:
			_ship_owner[StringName(String(sid))] = op_id
	for sid in data.ship_control:
		ship_control[StringName(String(sid))] = StringName(String(data.ship_control[sid]))
	for sid in data.ship_owner:
		_ship_owner[StringName(String(sid))] = StringName(String(data.ship_owner[sid]))

func import_state(state: Dictionary) -> bool:
	if not state is Dictionary or String(state.get("kind", "")) != "defense":
		return false
	var err := HostSnapshot.validate_port(state)
	if not err.is_empty():
		return false
	_import_defense_data(state.data)
	return true

func well_snapshot(session: Variant, well_id: StringName, viewer: StringName) -> Dictionary:
	if defense == null or state == null:
		return {"ships": []}
	var viewer_ships: Array = []
	if operators.has(viewer):
		viewer_ships = operators[viewer].ships
	var ship_ids: Array = defense.ships.keys()
	ship_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var rows: Array = []
	for sid in ship_ids:
		var ship: Dictionary = defense.ships[sid]
		if StringName(ship.get("well", &"")) != well_id:
			continue
		var org_id := StringName(ship.get("org", &""))
		var operator_id := StringName(_ship_owner.get(StringName(sid), org_id))
		var online := bool(session.is_operator_online(operator_id)) if session != null else false
		var state_name := StringName(ship.get("state", &"station"))
		rows.append({"id": StringName(sid), "name": String(ship.get("name", String(sid))), "class": StringName(ship.get("class", &"fighter")),
			"well": well_id, "station": StringName(ship.get("station", &"")), "hp": int(ship.get("hp", 0)),
			"max_hp": int(ship.get("max_hp", 0)), "owner": org_id, "operator": operator_id, "online": online,
			"control": StringName(ship_control.get(StringName(sid), &"autopilot")), "order_version": int(ship.get("order_version", 0)),
			"destroyed": state_name in [&"lost", &"disabled", &"destroyed", &"surrender"],
			"viewer_controls": (viewer_ships as Array).has(sid) and online and _capable(ship),
			"state": state_name, "order_id": int(ship.get("order_id", 0))})
	return {"ships": rows}
