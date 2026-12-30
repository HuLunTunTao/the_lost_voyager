class_name RpgGarrison
extends RefCounted

## 政府驻防：站点所有者 / 责任政府 / 驻防委托分开保存。调令发出只算在途，抵达且具备战斗能力才计入驻防。
## 站炮不计入舰数；缺编公开；突破最低线须上级紧急命令（由 orders 校验并写入 risk_until）。
const DEFAULT_MIN_SHIPS := 2
const PRIORITY_LABELS := ["常规", "重点", "要塞"]
const MAX_HISTORY := 120

var requirements: Dictionary = {}
## station_id -> {until, order_id, reason, recorded_tick}：突破最低驻防的紧急风险公示。
var risks: Dictionary = {}
var history: Array[Dictionary] = []

func _log(tick: int, action: String, station: StringName, actor: StringName, note: String) -> void:
	history.push_front({"tick": tick, "action": action, "station": station, "actor": actor, "note": note})
	if history.size() > MAX_HISTORY:
		history.pop_back()

func note_risk(station_id: StringName, until: int, order_id: int, reason: String, tick: int) -> void:
	if station_id.is_empty():
		return
	var existing: Dictionary = risks.get(station_id, {})
	if existing.is_empty() or until >= int(existing.get("until", -1)):
		risks[station_id] = {"until": until, "order_id": order_id, "reason": reason, "recorded_tick": tick}

func setup(s: UniverseState, d: Variant) -> void:
	requirements.clear()
	risks.clear()
	history.clear()
	for well: GravityWellDef in s.wells.values():
		var region := s.governance.region(well.well_id)
		if region == null or region.kind != RegionalState.Authority.GOVERNMENT or not region.recognized:
			continue
		var station_id: StringName = well.primary_station_id
		if station_id.is_empty() or s.station_in(well.well_id, station_id) == null:
			continue
		requirements[station_id] = {
			"station": station_id, "well": well.well_id, "owner": region.holder, "government": region.holder,
			"delegate": _default_delegate(s, d, region.holder), "min_ships": DEFAULT_MIN_SHIPS,
			"priority": 1, "active": true, "created_tick": 0, "updated_tick": 0,
		}

static func _default_delegate(s: UniverseState, d: Variant, government: StringName) -> StringName:
	for id: StringName in d.orgs:
		if d.orgs[id].get("kind", &"") == MilitaryOrganization.KIND_GOVERNMENT and d.orgs[id].get("superior", &"") == government:
			return id
	return &""

func requirement(station_id: StringName) -> Dictionary:
	return requirements.get(station_id, {})

## 设置/更新驻防需求。须控制责任政府（政府首脑或表决控制）；委托部队必须是该政府下属组织。
func set_requirement(s: UniverseState, d: Variant, actor: StringName, station_id: StringName, data: Dictionary) -> Dictionary:
	var station := s.get_station(station_id)
	if station == null:
		return {"ok": false, "code": "unknown_station", "reason": "未知站点"}
	var well_id := s.station_well(station_id)
	var existing: Dictionary = requirements.get(station_id, {})
	var government := StringName(data.get("government", existing.get("government", &"")))
	if government.is_empty():
		var region := s.governance.region(well_id)
		if region != null and region.kind == RegionalState.Authority.GOVERNMENT and region.recognized:
			government = region.holder
	if government.is_empty() or not s.governance.governments.has(government):
		return {"ok": false, "code": "no_government", "reason": "未指定有效责任政府"}
	if not OrganizationAccess.new(s, actor).controls(government):
		return {"ok": false, "code": "forbidden", "reason": "只有该政府首脑或控制者可以调整驻防需求"}
	var owner := StringName(data.get("owner", existing.get("owner", government)))
	if owner.is_empty():
		owner = government
	var min_ships := int(data.get("min_ships", existing.get("min_ships", DEFAULT_MIN_SHIPS)))
	if min_ships < 0 or min_ships > 12:
		return {"ok": false, "code": "bad_min", "reason": "最低驻防舰数须在 0～12"}
	var priority := int(data.get("priority", existing.get("priority", 1)))
	if priority < 0 or priority > 2:
		return {"ok": false, "code": "bad_priority", "reason": "增援优先级须为 0～2"}
	var delegate := StringName(data.get("delegate", existing.get("delegate", &"")))
	if not delegate.is_empty():
		var meta := OrganizationAccess.org_meta(s, delegate)
		if meta.is_empty():
			return {"ok": false, "code": "unknown_org", "reason": "委托部队不存在"}
		if not _serves_government(s, d, delegate, government):
			return {"ok": false, "code": "not_subordinate", "reason": "委托部队不是该政府下属军事组织"}
	var active := bool(data.get("active", existing.get("active", true)))
	var record := {
		"station": station_id, "well": well_id, "owner": owner, "government": government, "delegate": delegate,
		"min_ships": min_ships, "priority": priority, "active": active,
		"created_tick": int(existing.get("created_tick", d.tick)), "updated_tick": d.tick,
	}
	requirements[station_id] = record
	_log(d.tick, "set", station_id, actor, "最低 %d 舰 · 委托 %s" % [min_ships, String(delegate) if not delegate.is_empty() else "未指定"])
	return {"ok": true, "code": "ok", "reason": "驻防需求已更新", "requirement": record.duplicate(true)}

func remove_requirement(s: UniverseState, d: Variant, actor: StringName, station_id: StringName) -> Dictionary:
	var req: Dictionary = requirements.get(station_id, {})
	if req.is_empty():
		return {"ok": false, "code": "unknown_requirement", "reason": "该站没有驻防需求"}
	if not OrganizationAccess.new(s, actor).controls(StringName(req.government)):
		return {"ok": false, "code": "forbidden", "reason": "只有责任政府首脑或控制者可以撤销驻防需求"}
	requirements.erase(station_id)
	_log(d.tick, "remove", station_id, actor, "撤销常驻防务需求")
	return {"ok": true, "code": "ok", "reason": "已撤销驻防需求"}

func delegate_garrison(s: UniverseState, d: Variant, actor: StringName, station_id: StringName, org_id: StringName) -> Dictionary:
	return set_requirement(s, d, actor, station_id, {"delegate": org_id})

static func _serves_government(s: UniverseState, d: Variant, org_id: StringName, government: StringName) -> bool:
	var current := org_id
	for _i in 8:
		if current.is_empty():
			return false
		if current == government:
			return true
		if d.orgs.has(current):
			current = StringName(d.orgs[current].get("superior", &""))
		elif s.military.has(current):
			current = s.military[current].superior
		else:
			return false
	return false

static func _capable(ship: Dictionary) -> bool:
	return bool(ship.get("armed", true)) and int(ship.get("hp", 0)) > 0 \
		and not (StringName(ship.get("state", &"")) in [&"disabled", &"lost", &"surrender"])

static func guard_station(seg: Dictionary) -> StringName:
	if seg.get("kind", &"") != &"guard":
		return &""
	var station: StringName = seg.get("station", &"")
	return station

## 统计某站的守站编组（当前守站段在 assemble/execute/paused 的订单）。
func _guard_groups(d: Variant, station_id: StringName) -> Array[Dictionary]:
	var groups: Array[Dictionary] = []
	var req: Dictionary = requirements.get(station_id, {})
	var delegate: StringName = req.get("delegate", &"")
	for oid in d.orders.orders:
		var order: Dictionary = d.orders.orders[oid]
		if not (order.state in [&"active", &"withdrawing"]):
			continue
		var seg: Dictionary = d.orders.current_segment(order)
		if seg.is_empty() or guard_station(seg) != station_id:
			continue
		if not (seg.state in [&"assemble", &"execute", &"paused"]):
			continue
		if not delegate.is_empty() and order.org != delegate:
			continue
		var arrived: Array = []
		var transit: Array = []
		for sid in seg.get("ships", []):
			var ship: Dictionary = d.ships.get(sid, {})
			if ship.is_empty() or not _capable(ship):
				continue
			var seg_move: Dictionary = seg.get("move", {}).get(sid, {})
			if not seg_move.is_empty() and int(seg_move.get("eta_tick", 0)) > d.tick:
				transit.append(sid)
			elif StringName(ship.get("state", &"")) == &"station" and ship.get("station", &"") == station_id:
				arrived.append(sid)
			else:
				transit.append(sid)
		groups.append({"order_id": int(order.id), "segment": seg, "arrived": arrived, "transit": transit,
			"state": seg.state, "executed_from": int(seg.get("executed_from", 0)), "emergency": bool(seg.get("emergency", false)),
			"emergency_until": int(seg.get("emergency_until", -1)), "org": order.org})
	return groups

func status(s: UniverseState, d: Variant, station_id: StringName) -> Dictionary:
	var req: Dictionary = requirements.get(station_id, {})
	if req.is_empty():
		return {}
	var groups := _guard_groups(d, station_id)
	var on_station: Array = []
	var in_transit: Array = []
	var risk_until := -1
	var risk_reason := ""
	if risks.has(station_id) and int(risks[station_id].get("until", -1)) > d.tick:
		risk_until = int(risks[station_id].until)
		risk_reason = String(risks[station_id].get("reason", ""))
	var handover: Array = []
	for group in groups:
		# 逐舰按实际抵达判定：抵达且在站具备战斗力即计入在岗（即使同段其余舰仍在集结）；未抵达才算在途。
		for sid in group.arrived:
			if not on_station.has(sid):
				on_station.append(sid)
		for sid in group.transit:
			if not in_transit.has(sid):
				in_transit.append(sid)
		if group.state == &"execute" and group.emergency and int(group.emergency_until) > d.tick:
			risk_until = maxi(risk_until, int(group.emergency_until))
		if group.state == &"assemble":
			handover.append(int(group.order_id))
	var min_ships := int(req.get("min_ships", 0))
	var on_count := on_station.size()
	var transit_count := in_transit.size()
	var gap := maxi(0, min_ships - on_count)
	return {
		"station": station_id, "well": req.get("well", &""), "government": req.get("government", &""),
		"owner": req.get("owner", &""), "delegate": req.get("delegate", &""), "min_ships": min_ships,
		"priority": int(req.get("priority", 1)), "active": bool(req.get("active", true)),
		"on_station": on_station, "in_transit": in_transit, "on_count": on_count, "transit_count": transit_count,
		"gap": gap, "satisfied": gap == 0, "protected": d.policy_protects(s, StringName(req.get("well", &""))),
		"risk_until": risk_until, "risk_reason": risk_reason, "handover": handover,
		"note": "在岗 %d / 最低 %d，在途 %d，缺编 %d" % [on_count, min_ships, transit_count, gap],
	}

## 若 removed 舰离开驻防，预计缺口；无缺口返回空字典。只统计订单当前守站段。
func shortage_if_removed(s: UniverseState, d: Variant, removed: Array, tick: int) -> Dictionary:
	var by_station := {}
	for sid in removed:
		var station_id := _guarding_station(d, sid, tick)
		if station_id.is_empty():
			continue
		if not by_station.has(station_id):
			by_station[station_id] = []
		by_station[station_id].append(sid)
	var worst := {}
	for station_id in by_station:
		if not requirements.has(station_id):
			continue
		var st := status(s, d, station_id)
		if st.is_empty() or not bool(st.active):
			continue
		var leaving := 0
		for sid in by_station[station_id]:
			if (st.on_station as Array).has(sid):
				leaving += 1
		var remaining := int(st.on_count) - leaving + int(st.transit_count)
		var min_ships := int(st.min_ships)
		if remaining < min_ships:
			var row := {"station": station_id, "well": st.well, "government": st.government, "delegate": st.delegate,
				"min_ships": min_ships, "on_count": int(st.on_count), "transit_count": int(st.transit_count),
				"remaining": remaining, "gap": min_ships - remaining, "removed": by_station[station_id]}
			if worst.is_empty() or int(row.gap) > int(worst.get("gap", 0)):
				worst = row
	if worst.is_empty():
		return {}
	worst["reason"] = "调走驻防舰将使 %s 守军降至 %d，低于最低驻防 %d（缺 %d 艘）" % [
		String(OrganizationAccess.title(s, StringName(worst.station))), int(worst.remaining), int(worst.min_ships), int(worst.gap)]
	return worst

func _guarding_station(d: Variant, ship_id: StringName, tick: int) -> StringName:
	for oid in d.orders.orders:
		var order: Dictionary = d.orders.orders[oid]
		if not (order.state in [&"active", &"withdrawing"]):
			continue
		var seg: Dictionary = d.orders.current_segment(order)
		if seg.is_empty() or seg.kind != &"guard" or seg.state != &"execute":
			continue
		if not (seg.get("ships", []) as Array).has(ship_id):
			continue
		var station_id := guard_station(seg)
		if station_id.is_empty():
			continue
		var ship: Dictionary = d.ships.get(ship_id, {})
		if ship.get("state", &"") == &"station" and ship.get("station", &"") == station_id:
			return station_id
	return &""

## 某舰当前是否在岗守站（供界面显示调走后驻防数）。
func guarding_station(d: Variant, ship_id: StringName, tick: int = -1) -> StringName:
	return _guarding_station(d, ship_id, d.tick if tick < 0 else tick)

func view(s: UniverseState, d: Variant, government: StringName) -> Dictionary:
	var stations: Array[Dictionary] = []
	var on_total := 0
	var transit_total := 0
	var gap_total := 0
	var protected_wells: Array = []
	for station_id in requirements:
		var req: Dictionary = requirements[station_id]
		if req.government != government:
			continue
		var st := status(s, d, station_id)
		stations.append(st)
		on_total += int(st.on_count)
		transit_total += int(st.transit_count)
		gap_total += int(st.gap)
		if bool(st.protected) and not protected_wells.has(st.well):
			protected_wells.append(st.well)
	return {"government": government, "stations": stations, "on_count": on_total, "transit_count": transit_total,
		"gap": gap_total, "protected_wells": protected_wells, "requirements": stations.size()}

func draft_reinforcement(s: UniverseState, d: Variant, actor: StringName, station_id: StringName, options: Dictionary = {}) -> Dictionary:
	var req: Dictionary = requirements.get(station_id, {})
	if req.is_empty():
		return {"ok": false, "code": "unknown_requirement", "reason": "该站没有驻防需求"}
	var st := status(s, d, station_id)
	var well: StringName = req.well
	var candidates: Array[Dictionary] = []
	var government: StringName = req.government
	var delegate: StringName = req.delegate
	# 优先同委托部队，其次同一政府其他下属部队；不抽走会造成别站缺编的守站舰。
	var orgs: Array[StringName] = []
	if not delegate.is_empty():
		orgs.append(delegate)
	for oid: StringName in d.orgs:
		if d.orgs[oid].get("kind", &"") == MilitaryOrganization.KIND_GOVERNMENT and d.orgs[oid].get("superior", &"") == government and not orgs.has(oid):
			orgs.append(oid)
	for org_id in orgs:
		for sid in d.org_ships(org_id):
			var ship: Dictionary = d.ships[sid]
			if not _capable(ship):
				continue
			if ship.get("order_id", 0) != 0:
				continue
			if d.garrison.guarding_station(d, sid) != &"":
				continue
			var route: Array = d.route_between(s, StringName(ship.get("well", &"")), well)
			if route.is_empty():
				continue
			var eta: int = d.travel_ticks(StringName(ship.get("well", &"")), StringName(ship.get("station", &"")), well, station_id)
			candidates.append({"ship": sid, "org": org_id, "eta_ticks": eta, "hops": maxi(0, route.size() - 1), "well": ship.get("well", &"")})
	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a.eta_ticks < b.eta_ticks if a.eta_ticks != b.eta_ticks else String(a.ship) < String(b.ship))
	var suggested: Array = []
	var eta_ticks := -1
	for row in candidates:
		if suggested.size() >= maxi(1, int(st.gap)):
			break
		suggested.append(row.ship)
		eta_ticks = maxi(eta_ticks, int(row.eta_ticks))
	var allowed := actor.is_empty() or OrganizationAccess.can_command_org(s, delegate, actor) \
		or OrganizationAccess.new(s, actor).controls(government)
	return {"ok": true, "code": "ok", "reason": "" if not suggested.is_empty() else "暂无可用增援舰",
		"station": station_id, "well": well, "government": government, "delegate": delegate,
		"gap": int(st.gap), "on_count": int(st.on_count), "transit_count": int(st.transit_count),
		"available": candidates, "suggested": suggested, "eta_ticks": eta_ticks, "authorized": allowed,
		"protected": bool(st.protected)}

func snapshot() -> Dictionary:
	return {"requirements": requirements.duplicate(true), "history": history.duplicate(true), "risks": risks.duplicate(true)}

func restore(s: UniverseState, data: Dictionary) -> bool:
	if not data is Dictionary or not data.get("requirements", null) is Dictionary or not data.get("history", null) is Array:
		return false
	var loaded := {}
	for key in data.requirements:
		var row: Variant = data.requirements[key]
		if not row is Dictionary:
			return false
		for field in ["station", "well", "government", "delegate", "min_ships", "priority", "active"]:
			if not row.has(field):
				return false
		if not row.station is StringName or not row.well is StringName or not row.government is StringName \
				or not row.delegate is StringName or not row.min_ships is int or not row.priority is int \
				or not row.active is bool:
			return false
		if s.get_station(row.station) == null or s.station_well(row.station) != row.well:
			return false
		if int(row.min_ships) < 0 or int(row.priority) < 0 or int(row.priority) > 2:
			return false
		loaded[row.station] = row.duplicate(true)
	requirements = loaded
	var loaded_history: Array[Dictionary] = []
	for row: Variant in (data.history as Array):
		if not row is Dictionary:
			return false
		loaded_history.append((row as Dictionary).duplicate(true))
	history = loaded_history
	risks = (data.risks as Dictionary).duplicate(true) if data.get("risks", {}) is Dictionary else {}
	return true
