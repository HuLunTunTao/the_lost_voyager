class_name RpgOrders
extends RefCounted

## 军令与任务链：确定性、按 tick 推进；调船只产生目的地、任务与 ETA，不直接改船的位置。
## 段状态：pending → assemble（集结/航行）→ execute → completed / failed / paused / withdrawn；
## 订单状态：active → completed / failed / withdrawing → withdrawn。单舰同一时刻只被一条主任务占用。
const GarrisonUtil := preload("res://scripts/rpg/defense/garrison.gd")
const KIND_GUARD := &"guard"
const KIND_ESCORT := &"escort"
const KIND_PATROL := &"patrol"
const KIND_REINFORCE := &"reinforce"
const KIND_ATTACK := &"attack"
const KIND_RETURN := &"return"
const KINDS := [KIND_GUARD, KIND_ESCORT, KIND_PATROL, KIND_REINFORCE, KIND_ATTACK, KIND_RETURN]
const KIND_LABELS := {"guard": "守站", "escort": "护航", "patrol": "巡逻", "reinforce": "增援", "attack": "进攻", "return": "返航整补"}
const DEFAULT_DURATION := {"guard": -1, "escort": -1, "patrol": 300, "reinforce": 600, "attack": 600, "return": 0}
const SEGMENT_STATE_LABELS := {"pending": "待命", "assemble": "集结/航行", "execute": "执行", "paused": "暂停",
	"completed": "完成", "failed": "失败", "withdrawn": "撤销", "cancelled": "作废"}
const ORDER_STATE_LABELS := {"active": "执行中", "completed": "完成", "failed": "失败", "withdrawing": "撤回中",
	"withdrawn": "已撤回"}
const IN_WELL_TICKS := 300
const HOP_TICKS := 180
const ESCORT_SEARCH_TICKS := 600
const PURSUIT_LIMIT_TICKS := 1800
const MAX_PREEMPT := 3
const MAX_HISTORY := 240
const DEFAULT_SUPPLY_COST := 25

var orders: Dictionary = {}
var next_id: int = 1

static func kind_label(kind: StringName) -> String:
	return String(KIND_LABELS.get(String(kind), String(kind)))

static func _err(code: String, reason: String, extra: Dictionary = {}) -> Dictionary:
	var result := {"ok": false, "code": code, "reason": reason}
	result.merge(extra, true)
	return result

static func _ok(extra: Dictionary = {}) -> Dictionary:
	var result := {"ok": true, "code": "ok", "reason": ""}
	result.merge(extra, true)
	return result

func _log(order: Dictionary, tick: int, event: String, note: String, extra: Dictionary = {}) -> void:
	var row := {"tick": tick, "event": event, "note": note}
	row.merge(extra, true)
	order.history.push_front(row)
	if order.history.size() > MAX_HISTORY:
		order.history.pop_back()
	order.updated_tick = tick

func current_segment(order: Dictionary) -> Dictionary:
	var index := int(order.get("current", -1))
	var segments: Array = order.get("segments", [])
	if index < 0 or index >= segments.size():
		return {}
	return segments[index]

func _ships_capable(d: Variant, ship_ids: Array) -> Array:
	var result: Array = []
	for sid in ship_ids:
		var ship: Dictionary = d.ships.get(sid, {})
		if not ship.is_empty() and GarrisonUtil._capable(ship):
			result.append(sid)
	return result

func _specs(raw: Variant) -> Array:
	if raw is Dictionary:
		return [raw]
	if raw is Array:
		return raw
	return []

func _normalize_segment(s: UniverseState, d: Variant, org: Dictionary, spec: Dictionary, tick: int,
		options: Dictionary, order_id: int, index: int) -> Dictionary:
	var kind := StringName(spec.get("kind", &"return"))
	var well := StringName(spec.get("well", &""))
	var station := StringName(spec.get("station", &""))
	var convoy := StringName(spec.get("convoy", &""))
	if kind == KIND_RETURN and well.is_empty():
		well = StringName(org.get("home_well", &""))
		if station.is_empty():
			station = StringName(org.get("home_station", &""))
	if kind in [KIND_GUARD, KIND_REINFORCE, KIND_ATTACK] and well.is_empty():
		well = StringName(spec.get("well", org.get("home_well", &"")))
	if kind == KIND_GUARD and station.is_empty() and not well.is_empty():
		var w := s.get_well(well)
		if w != null:
			station = w.primary_station_id
	if kind == KIND_ESCORT and well.is_empty() and not convoy.is_empty():
		var c: ConvoyState = s.economy.fleet.ships.get(convoy) as ConvoyState
		if c != null:
			well = c.well
		elif d.ships.has(convoy):
			well = StringName(d.ships[convoy].get("well", &""))
	var ships: Array = []
	var raw_ships: Variant = spec.get("ships", options.get("ships", []))
	if raw_ships is Array:
		for sid in raw_ships:
			var value := StringName(sid)
			if not value.is_empty() and not ships.has(value):
				ships.append(value)
	var duration_ticks := int(spec.get("duration_ticks", DEFAULT_DURATION.get(String(kind), 0)))
	var emergency := bool(spec.get("emergency", options.get("emergency", false)))
	var emergency_until := int(spec.get("emergency_until", options.get("emergency_until", -1)))
	var on_fail: Variant = spec.get("on_fail", "abort")
	if not (on_fail is String or on_fail is Dictionary):
		on_fail = "abort"
	var waypoints: Array = []
	var raw_waypoints: Variant = spec.get("waypoints", [])
	if raw_waypoints is Array:
		for wp in raw_waypoints:
			waypoints.append(StringName(wp))
	return {
		"id": "ord-%d/%d" % [order_id, index], "index": index, "kind": kind, "state": &"pending", "version": 1,
		"ships": ships, "count": maxi(0, int(spec.get("count", 0))), "well": well, "station": station,
		"convoy": convoy, "target_org": StringName(spec.get("target_org", &"")),
		"target": StringName(spec.get("target", &"")), "target_class": StringName(spec.get("target_class", &"")),
		"waypoints": waypoints, "duration_ticks": duration_ticks, "on_fail": on_fail,
		"emergency": emergency, "emergency_until": emergency_until,
		"pursuit_limit_ticks": int(spec.get("pursuit_limit_ticks", PURSUIT_LIMIT_TICKS)),
		"deadline_tick": int(spec.get("deadline_tick", -1)), "org_version": int(org.get("version", 1)),
		"started_tick": -1, "arrived_tick": -1, "executed_from": -1, "complete_tick": -1, "progress_ticks": 0,
		"eta_tick": -1, "note": "", "fail_reason": "", "move": {}, "preempt": {}, "preempt_count": 0,
		"authority_basis": "", "search_from": -1, "origin": StringName(spec.get("origin", &"command")),
		"relief": bool(spec.get("relief", kind == KIND_GUARD)),
	}

func _segment_errors(s: UniverseState, d: Variant, org: Dictionary, seg: Dictionary, options: Dictionary) -> Array[Dictionary]:
	var errors: Array[Dictionary] = []
	var kind: StringName = seg.kind
	if not KINDS.has(kind):
		errors.append({"code": "bad_kind", "reason": "未知任务类型：" + String(kind)})
		return errors
	if seg.well.is_empty() or s.get_well(seg.well) == null:
		errors.append({"code": "bad_well", "reason": "目标重力井无效"})
		return errors
	if not seg.station.is_empty() and s.station_in(seg.well, seg.station) == null:
		errors.append({"code": "bad_station", "reason": "目标站点不在所选井内"})
	match kind:
		KIND_GUARD:
			if seg.station.is_empty() or s.station_in(seg.well, seg.station) == null:
				errors.append({"code": "bad_station", "reason": "守站任务需要该井内的站"})
		KIND_ESCORT:
			if seg.convoy.is_empty():
				errors.append({"code": "bad_convoy", "reason": "护航任务需要受护船"})
			elif not s.economy.fleet.ships.has(seg.convoy) and not d.ships.has(seg.convoy):
				errors.append({"code": "unknown_convoy", "reason": "受护船不存在"})
		KIND_PATROL, KIND_REINFORCE:
			if seg.duration_ticks < 0:
				errors.append({"code": "bad_duration", "reason": "巡逻/增援需要非负执行时长"})
		KIND_ATTACK:
			if seg.target_org.is_empty() and seg.target.is_empty():
				errors.append({"code": "bad_target", "reason": "进攻任务需要合法目标"})
			elif not seg.target_org.is_empty():
				var target_class: StringName = seg.target_class
				if target_class.is_empty():
					target_class = StringName(d.target_class_of(s, seg.target_org))
				var decision: Dictionary = d.relation_check(s, "attack", org.id, seg.target_org, seg.well, {"target_class": target_class})
				if not bool(decision.get("allowed", false)) or not bool(decision.get("lawful", false)):
					errors.append({"code": "no_engagement_authority",
						"reason": "无交战许可：" + String(decision.get("reason", "默认不攻击")), "decision": decision})
	if seg.duration_ticks < -1:
		errors.append({"code": "bad_duration", "reason": "执行时长无效"})
	var branch: Variant = seg.on_fail
	if branch is String and not (branch in ["abort", "next"]):
		errors.append({"code": "bad_branch", "reason": "失败分支无效"})
	elif branch is Dictionary and (not branch.get("goto", null) is int or int(branch.goto) < 0):
		errors.append({"code": "bad_branch", "reason": "失败分支无效"})
	if bool(seg.emergency):
		if int(seg.emergency_until) <= d.tick:
			errors.append({"code": "emergency_invalid", "reason": "紧急权限必须带明确且未过期的期限"})
		elif not bool(options.get("system", false)) and not _superior_authority(s, d, org, StringName(options.get("actor", &""))):
			errors.append({"code": "emergency_forbidden", "reason": "突破最低驻防须上级（政府/公司控制者）紧急命令"})
	return errors

func garrison_note_risk(shortage: Dictionary, until: int, order_id: int, reason: String, tick: int) -> void:
	var garrison: Variant = _garrison_ref
	if garrison != null:
		garrison.note_risk(StringName(shortage.get("station", &"")), until, order_id, reason, tick)

## 由 RpgDefense 在创建后注入驻防服务引用（避免子服务互相持有）。
var _garrison_ref: Variant

static func _superior_authority(s: UniverseState, d: Variant, org: Dictionary, actor: StringName) -> bool:
	if actor.is_empty():
		return false
	var superior: StringName = org.get("superior", &"")
	if not superior.is_empty() and OrganizationAccess.new(s, actor).controls(superior):
		return true
	# 独立组织由直接长官以紧急权限自决。
	return org.get("commander", &"") == actor and superior.is_empty()

func _ship_problem(s: UniverseState, d: Variant, org_id: StringName, ship: Dictionary) -> String:
	if ship.is_empty():
		return "missing"
	if ship.get("org", &"") != org_id:
		return "fleet"
	if not GarrisonUtil._capable(ship):
		return "damage"
	if int(ship.get("order_id", 0)) != 0:
		# 守站舰可被明确点名调走（受最低驻防/紧急权限约束）；其他任务中的舰才是 busy。
		if _guard_assignment(d, StringName(ship.get("id", &""))).is_empty():
			return "busy"
	return ""

## 舰船当前是否属于某条军令当前守站段（assemble/execute/paused）；返回空字典表示不是守站舰。
func _guard_assignment(d: Variant, ship_id: StringName) -> Dictionary:
	if ship_id.is_empty() or not d.ships.has(ship_id):
		return {}
	var oid := int(d.ships[ship_id].get("order_id", 0))
	if oid <= 0 or not orders.has(oid):
		return {}
	var order: Dictionary = orders[oid]
	if not (order.state in [&"active", &"withdrawing"]):
		return {}
	var seg := current_segment(order)
	if seg.is_empty() or seg.kind != KIND_GUARD or not (seg.ships as Array).has(ship_id):
		return {}
	if not (seg.state in [&"assemble", &"execute", &"paused"]):
		return {}
	return {"order_id": oid, "segment": seg, "order": order}

## 把守站舰调离旧守站段交给新军令；若旧守站段因此无舰，按失败分支处理。
func detach_for_transfer(s: UniverseState, d: Variant, ship_id: StringName, tick: int) -> void:
	var info := _guard_assignment(d, ship_id)
	if info.is_empty():
		return
	var seg: Dictionary = info.segment
	var old_order: Dictionary = info.order
	seg.ships.erase(ship_id)
	seg.move.erase(ship_id)
	d.ships[ship_id].order_id = 0
	_log(old_order, tick, "ship_detached", "%s 被调离守站，改属新军令" % String(ship_id), {"ship": ship_id})
	if _ships_capable(d, seg.ships).is_empty():
		_fail_segment(s, d, old_order, seg, tick, "守站舰被调离，失去守备")

static func problem_label(code: String) -> String:
	match code:
		"missing": return "舰船不存在"
		"fleet": return "不属于该组织"
		"damage": return "战损/失能，不可出动"
		"busy": return "已被其他任务占用"
	return "不可用"

## 预览（纯函数，不占船、不改状态）。options: {count, ships, emergency, emergency_until, system, actor}
func preview(s: UniverseState, d: Variant, actor: StringName, org_id: StringName, raw: Variant,
		options: Dictionary = {}) -> Dictionary:
	var meta := OrganizationAccess.org_meta(s, org_id)
	if meta.is_empty():
		return _err("unknown_org", "未知组织")
	var opts := options.duplicate()
	if not opts.has("actor"):
		opts["actor"] = actor
	var specs := _specs(raw)
	if specs.is_empty():
		return _err("bad_segment", "缺少任务段")
	var tick: int = d.tick
	var segments: Array = []
	var errors: Array[Dictionary] = []
	for i in specs.size():
		if not specs[i] is Dictionary:
			errors.append({"code": "bad_segment", "reason": "任务段格式无效"})
			continue
		segments.append(_normalize_segment(s, d, meta, specs[i], tick, opts, 0, i))
	if not errors.is_empty():
		return _err("bad_segment", String(errors[0].reason), {"errors": errors})
	if StringName(meta.get("status", &"active")) == &"collapsed":
		return _err("org_collapsed", "组织已经覆灭，不能下达军令")
	# 权限：系统/紧急增援可内部发令；否则按实际操作者与军令类型校验。
	var first: Dictionary = segments[0]
	if not bool(opts.get("system", false)):
		var authority: Dictionary = OrganizationAccess.military_authority(s, org_id, actor, first.kind, first.well)
		if not bool(authority.get("ok", false)):
			errors.append({"code": String(authority.get("code", "forbidden")), "reason": String(authority.get("reason", "无军令权限"))})
		else:
			first.authority_basis = String(authority.get("basis", ""))
	else:
		first.authority_basis = "system"
	for seg in segments:
		for item in _segment_errors(s, d, meta, seg, opts):
			errors.append(item)
	# 指定舰船校验（全部段；后段显式舰也要可用或已属本单，此处只对首段与自由舰做预留前检查）。
	var first_ships: Array = (first.ships as Array).duplicate()
	var first_count := int(first.get("count", 0))
	var first_kind: StringName = first.kind
	var first_station: StringName = first.station if first_kind == KIND_GUARD else &""
	for seg in segments:
		if seg == first:
			continue
		for sid in seg.ships:
			var ship: Dictionary = d.ships.get(sid, {})
			var problem := _ship_problem(s, d, org_id, ship)
			if not problem.is_empty():
				errors.append({"code": "ship_unavailable", "reason": "%s：%s（%s）" % [String(sid), problem_label(problem), problem]})
	# 自动选舰（首段）：按预计耗时/ ID 稳定排序，优先当前不守站或守站后不乏编的舰。
	if first_ships.is_empty():
		var candidates: Array = _candidate_ships(s, d, org_id, first, tick)
		var need := maxi(1, first_count if first_count > 0 else 1)
		var guards: Array = []
		for sid in d.org_ships(org_id):
			if not d.garrison.guarding_station(d, sid, tick).is_empty() and int(d.ships[sid].get("order_id", 0)) != 0:
				guards.append(sid)
		if candidates.size() < need:
			var note := "空闲舰不足：需要 %d 艘，可用 %d 艘" % [need, candidates.size()]
			if not guards.is_empty():
				note += "（另有 %d 艘在守站；明确点名调离守站舰需上级紧急权限与期限）" % guards.size()
			errors.append({"code": "insufficient_ships", "reason": note,
				"shortage": {"need": need, "free": candidates.size(), "guarding": guards, "station": first_station}})
		for row in candidates:
			if first_ships.size() >= need:
				break
			first_ships.append(row.ship)
	else:
		for sid in first_ships:
			var ship: Dictionary = d.ships.get(sid, {})
			var problem := _ship_problem(s, d, org_id, ship)
			if not problem.is_empty():
				errors.append({"code": "ship_unavailable", "reason": "%s：%s（%s）" % [String(sid), problem_label(problem), problem]})
	if first_ships.is_empty() and errors.is_empty():
		errors.append({"code": "insufficient_ships", "reason": "没有可用舰船"})
	# 驻防缺口：调走当前守站舰且首段不是同站守站。紧急权限（已校验期限与上级）才允许，并记录风险。
	var removed: Array = []
	for sid in first_ships:
		if first_ships.has(sid):
			var station_now: StringName = d.garrison.guarding_station(d, sid, tick)
			if station_now.is_empty():
				continue
			if first_kind == KIND_GUARD and first_station == station_now:
				continue
			removed.append(sid)
	var shortage: Dictionary = d.garrison.shortage_if_removed(s, d, removed, tick) if not removed.is_empty() else {}
	var emergency := bool(first.emergency)
	if not shortage.is_empty() and not emergency:
		errors.append({"code": "garrison_shortage", "reason": String(shortage.reason), "shortage": shortage})
	# 预览：路线、预计抵达、追击边界、失败分支、交战权限、调走后驻防数、补给费用。
	var preview := _build_preview(s, d, org_id, segments, first_ships, first, tick, shortage, emergency)
	var risk := ""
	if not shortage.is_empty() and emergency:
		risk = "突破最低驻防：%s（至 tick %d）" % [String(shortage.reason), int(first.emergency_until)]
	preview["emergency"] = emergency
	preview["emergency_until"] = int(first.emergency_until)
	preview["risk"] = risk
	var top_shortage: Dictionary = shortage
	if top_shortage.is_empty():
		for item in errors:
			if item.has("shortage") and item.shortage is Dictionary:
				top_shortage = item.shortage
				break
	if not errors.is_empty():
		return _err(String(errors[0].code), String(errors[0].reason), {"errors": errors, "shortage": top_shortage, "preview": preview})
	return _ok({"preview": preview, "shortage": top_shortage, "risk": risk})

func _candidate_ships(s: UniverseState, d: Variant, org_id: StringName, seg: Dictionary, tick: int) -> Array:
	var rows: Array = []
	for sid in d.org_ships(org_id):
		var ship: Dictionary = d.ships[sid]
		if int(ship.get("order_id", 0)) != 0 or not GarrisonUtil._capable(ship):
			continue
		if ship.get("org", &"") != org_id:
			continue
		var eta: int = d.travel_ticks(StringName(ship.get("well", &"")), StringName(ship.get("station", &"")), seg.well, seg.station)
		if eta < 0:
			continue
		var guarding: StringName = d.garrison.guarding_station(d, sid, tick)
		rows.append({"ship": sid, "eta_ticks": eta, "guarding": guarding})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.eta_ticks != b.eta_ticks:
			return a.eta_ticks < b.eta_ticks
		return String(a.ship) < String(b.ship))
	return rows

func _build_preview(s: UniverseState, d: Variant, org_id: StringName, segments: Array, first_ships: Array,
		first: Dictionary, tick: int, shortage: Dictionary, emergency: bool) -> Dictionary:
	var ship_rows: Array = []
	var eta := tick
	var route: Array = []
	var garrison_after := {}
	for sid in first_ships:
		var ship: Dictionary = d.ships.get(sid, {})
		if ship.is_empty():
			continue
		var from_well := StringName(ship.get("well", &""))
		var from_station := StringName(ship.get("station", &""))
		var travel: int = d.travel_ticks(from_well, from_station, first.well, first.station)
		var ship_route: Array = d.route_between(s, from_well, first.well)
		var arrive_tick := tick + maxi(0, travel)
		eta = maxi(eta, arrive_tick)
		if route.is_empty() or ship_route.size() > route.size():
			route = ship_route
		var guarding: StringName = d.garrison.guarding_station(d, sid, tick)
		if not guarding.is_empty():
			var before: Dictionary = d.garrison.status(s, d, guarding)
			var after_on := maxi(0, int(before.on_count) - 1)
			garrison_after[guarding] = {"station": guarding, "well": before.well, "min_ships": int(before.min_ships),
				"on_before": int(before.on_count), "on_after": after_on, "gap_after": maxi(0, int(before.min_ships) - after_on),
				"relieved_if_guard_same_station": first.kind == KIND_GUARD and first.station == guarding}
		ship_rows.append({"ship": sid, "name": ship.get("name", String(sid)), "from_well": from_well,
			"from_station": from_station, "route": ship_route, "travel_ticks": travel, "arrive_tick": arrive_tick,
			"eta_seconds": float(maxi(0, travel)) / 60.0, "supply_cost": int(ship.get("supply_cost", DEFAULT_SUPPLY_COST))})
	var duration := int(first.duration_ticks)
	if duration >= 0:
		eta += duration
	var supply := 0
	for row in ship_rows:
		supply += int(row.supply_cost)
	var engagement := {}
	if first.kind == KIND_ATTACK and not first.target_org.is_empty():
		var target_class: StringName = first.target_class
		if target_class.is_empty():
			target_class = StringName(d.target_class_of(s, first.target_org))
		engagement = d.relation_check(s, "attack", org_id, first.target_org, first.well, {"target_class": target_class})
	var on_fail_text := "中止并失败"
	if first.on_fail is String and first.on_fail == "next":
		on_fail_text = "跳过本段进入下一段"
	elif first.on_fail is Dictionary:
		var goto := int(first.on_fail.get("goto", -1))
		var label := "返航整补" if goto >= 0 and goto < segments.size() and segments[goto].kind == KIND_RETURN else "指定段"
		on_fail_text = "跳转到第 %d 段（%s）" % [goto + 1, label]
	return {
		"org": org_id, "kind": first.kind, "kind_label": kind_label(first.kind), "ships": first_ships,
		"ship_rows": ship_rows, "route": route, "well": first.well, "station": first.station,
		"eta_tick": eta, "eta_seconds": float(maxi(0, eta - tick)) / 60.0, "duration_ticks": duration,
		"pursuit_limit_ticks": int(first.pursuit_limit_ticks),
		"pursuit_boundary_well": first.well if first.kind == KIND_ATTACK else &"",
		"on_fail": first.on_fail, "on_fail_label": on_fail_text,
		"engagement": {"basis": String(engagement.get("basis", &"")), "lawful": bool(engagement.get("lawful", false)),
			"reason": String(engagement.get("reason", &""))} if not engagement.is_empty() else {},
		"garrison_after": garrison_after, "shortage": shortage, "supply_cost": supply,
		"segments": segments.size(), "only_first_segment_eta": true,
	}

## 下达军令（含任务链）。原子预留舰船；两玩家同 tick 抢同一舰只有先到者成功。
func issue(s: UniverseState, d: Variant, actor: StringName, org_id: StringName, raw: Variant,
		options: Dictionary = {}) -> Dictionary:
	var check := preview(s, d, actor, org_id, raw, options)
	if not bool(check.ok):
		return check
	var tick: int = d.tick
	var meta := OrganizationAccess.org_meta(s, org_id)
	var opts := options.duplicate()
	if not opts.has("actor"):
		opts["actor"] = actor
	var system_order := bool(opts.get("system", false))
	var specs := _specs(raw)
	var order_id := next_id
	next_id += 1
	var segments: Array = []
	for i in specs.size():
		var seg := _normalize_segment(s, d, meta, specs[i], tick, opts, order_id, i)
		if i == 0:
			seg.ships = (check.preview.ships as Array).duplicate()
		segments.append(seg)
	# 预留所有显式舰（含后段）；明确点名的守站舰先从旧守站段调离（已通过驻防缺口/紧急权限校验）。
	for seg in segments:
		for sid in seg.ships:
			if d.ships.has(sid):
				if int(d.ships[sid].order_id) != 0 and int(d.ships[sid].order_id) != order_id:
					detach_for_transfer(s, d, sid, tick)
				d.ships[sid].order_id = order_id
	var first: Dictionary = segments[0]
	var order := {
		"id": order_id, "org": org_id, "issuer": &"system" if system_order else actor,
		"title": String(opts.get("title", kind_label(first.kind))), "state": &"active",
		"created_tick": tick, "updated_tick": tick, "segments": segments, "current": -1, "history": [],
		"emergency": bool(first.emergency), "emergency_until": int(first.emergency_until),
		"org_version": int(meta.get("version", 1)),
		"authority": {"superior": meta.get("superior", &""), "commander": meta.get("commander", &"")},
		"version": 1, "type": first.kind, "risk": String(check.get("risk", "")), "system": system_order,
		"relief_of": int(opts.get("relief_of", 0)), "supply_cost": int(check.preview.get("supply_cost", 0)),
		"fail_reason": "",
	}
	orders[order_id] = order
	_log(order, tick, "issued", "%s下达%s军令 #%d" % [
		"系统" if system_order else OrganizationAccess.title(s, actor), kind_label(first.kind), order_id],
		{"actor": order.issuer, "ships": (first.ships as Array).duplicate()})
	if not String(order.risk).is_empty():
		_log(order, tick, "risk", String(order.risk))
		var risk_shortage: Dictionary = check.get("shortage", {})
		if not risk_shortage.is_empty():
			garrison_note_risk(risk_shortage, int(first.emergency_until), order_id, String(order.risk), tick)
	_start_segment(s, d, order, 0, tick)
	if order.state in [&"active", &"withdrawing"]:
		_tick_order(s, d, order, tick)
	return _ok({"order_id": order_id, "segment_id": String(first.id), "state": order.state,
		"eta_tick": int(first.eta_tick), "preview": check.preview, "risk": String(order.risk),
		"shortage": check.get("shortage", {}), "order": view(s, d, order_id)})

func append(s: UniverseState, d: Variant, actor: StringName, order_id: int, spec: Dictionary,
		options: Dictionary = {}) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	if order.state != &"active":
		return _err("not_active", "只能向执行中的军令追加任务段（当前：%s）" % String(ORDER_STATE_LABELS.get(String(order.state), order.state)))
	var tick: int = d.tick
	var meta := OrganizationAccess.org_meta(s, StringName(order.org))
	var opts := options.duplicate()
	if not opts.has("actor"):
		opts["actor"] = actor
	if not bool(order.system):
		var kind := StringName(spec.get("kind", &"return"))
		var authority: Dictionary = OrganizationAccess.military_authority(s, StringName(order.org), actor, kind, StringName(spec.get("well", &"")))
		if not bool(authority.get("ok", false)):
			return _err(String(authority.get("code", "forbidden")), String(authority.get("reason", "无追加权限")))
	var index: int = (order.segments as Array).size()
	var seg := _normalize_segment(s, d, meta, spec, tick, opts, order_id, index)
	var errors := _segment_errors(s, d, meta, seg, {"system": true, "actor": actor})
	if not errors.is_empty():
		return _err(String(errors[0].code), String(errors[0].reason), {"errors": errors})
	for sid in seg.ships:
		var ship: Dictionary = d.ships.get(sid, {})
		if ship.is_empty():
			return _err("ship_unavailable", "舰船不存在：" + String(sid))
		if int(ship.order_id) != 0 and int(ship.order_id) != order_id and _guard_assignment(d, sid).is_empty():
			return _err("ship_busy", "%s：%s" % [String(sid), problem_label("busy")])
		if ship.get("org", &"") != order.org or not GarrisonUtil._capable(ship):
			return _err("ship_unavailable", "%s 不可用" % String(sid))
	for sid in seg.ships:
		if int(d.ships[sid].order_id) != 0 and int(d.ships[sid].order_id) != order_id:
			detach_for_transfer(s, d, sid, tick)
		d.ships[sid].order_id = order_id
	order.segments.append(seg)
	order.version += 1
	_log(order, tick, "appended", "追加任务段 %s（第 %d 段）" % [kind_label(seg.kind), index + 1], {"segment_id": String(seg.id)})
	return _ok({"order_id": order_id, "segment_index": index, "segment_id": String(seg.id), "order": view(s, d, order_id)})

## 仅重排/替换待执行段（完整 segments 下标，必须 > current 且状态 pending）。
func _pending_index_ok(order: Dictionary, index: int) -> bool:
	var segments: Array = order.segments
	if index <= int(order.current) or index < 0 or index >= segments.size():
		return false
	return segments[index].state == &"pending"

func reorder(s: UniverseState, d: Variant, actor: StringName, order_id: int, from_index: int, to_index: int) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	if order.state != &"active":
		return _err("not_active", "只能重排执行中军令的待执行段")
	if not bool(order.system):
		var authority: Dictionary = OrganizationAccess.military_authority(s, StringName(order.org), actor, &"reorder", &"")
		if not bool(authority.get("ok", false)):
			return _err(String(authority.get("code", "forbidden")), String(authority.get("reason", "无重排权限")))
	if not _pending_index_ok(order, from_index) or not _pending_index_ok(order, to_index):
		return _err("bad_index", "只能重排待执行段")
	if from_index == to_index:
		return _ok({"order_id": order_id, "order": view(s, d, order_id)})
	var segments: Array = order.segments
	var moved: Dictionary = segments[from_index]
	segments.remove_at(from_index)
	segments.insert(to_index, moved)
	for i in segments.size():
		segments[i].index = i
		segments[i].id = "ord-%d/%d" % [order_id, i]
	order.version += 1
	_log(order, d.tick, "reordered", "待执行段 %d → %d" % [from_index + 1, to_index + 1])
	return _ok({"order_id": order_id, "order": view(s, d, order_id)})

func replace(s: UniverseState, d: Variant, actor: StringName, order_id: int, index: int, spec: Dictionary,
		options: Dictionary = {}) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	if order.state != &"active":
		return _err("not_active", "只能替换执行中军令的待执行段")
	var meta := OrganizationAccess.org_meta(s, StringName(order.org))
	var opts := options.duplicate()
	if not opts.has("actor"):
		opts["actor"] = actor
	if not bool(order.system):
		var kind := StringName(spec.get("kind", &"return"))
		var authority: Dictionary = OrganizationAccess.military_authority(s, StringName(order.org), actor, kind, StringName(spec.get("well", &"")))
		if not bool(authority.get("ok", false)):
			return _err(String(authority.get("code", "forbidden")), String(authority.get("reason", "无替换权限")))
	if not _pending_index_ok(order, index):
		return _err("bad_index", "只能替换待执行段")
	var fresh := _normalize_segment(s, d, meta, spec, d.tick, opts, order_id, index)
	fresh.id = String(order.segments[index].id)
	var errors := _segment_errors(s, d, meta, fresh, {"system": true, "actor": actor})
	if not errors.is_empty():
		return _err(String(errors[0].code), String(errors[0].reason), {"errors": errors})
	for sid in fresh.ships:
		var ship: Dictionary = d.ships.get(sid, {})
		if ship.is_empty() or ship.get("org", &"") != order.org or not GarrisonUtil._capable(ship):
			return _err("ship_unavailable", "舰船不可用：" + String(sid))
		if int(ship.order_id) != 0 and int(ship.order_id) != order_id and _guard_assignment(d, sid).is_empty():
			return _err("ship_busy", "%s：%s" % [String(sid), problem_label("busy")])
	var old: Dictionary = order.segments[index]
	for sid in old.ships:
		if not (fresh.ships as Array).has(sid) and d.ships.has(sid) and int(d.ships[sid].order_id) == order_id:
			# 仅当没有其他未执行段仍预留该舰时释放。
			var still := false
			for i in range(index + 1, (order.segments as Array).size()):
				if order.segments[i].state == &"pending" and (order.segments[i].ships as Array).has(sid):
					still = true
			if not still:
				d.ships[sid].order_id = 0
	for sid in fresh.ships:
		if int(d.ships[sid].order_id) != 0 and int(d.ships[sid].order_id) != order_id:
			detach_for_transfer(s, d, sid, d.tick)
		d.ships[sid].order_id = order_id
	order.segments[index] = fresh
	order.version += 1
	_log(order, d.tick, "replaced", "替换待执行段 %d 为 %s" % [index + 1, kind_label(fresh.kind)])
	return _ok({"order_id": order_id, "segment_id": String(fresh.id), "order": view(s, d, order_id)})

## 撤回：撤销待执行段；当前段撤销后把仍有作战能力的舰转入返航段，抵达母港后才算撤回完成。
func withdraw(s: UniverseState, d: Variant, actor: StringName, order_id: int, options: Dictionary = {}) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	if not (order.state in [&"active", &"withdrawing"]):
		return _err("not_active", "军令已经结束：" + String(ORDER_STATE_LABELS.get(String(order.state), order.state)))
	var tick: int = d.tick
	var system_withdraw := bool(options.get("system", false))
	var seg := current_segment(order)
	if not system_withdraw:
		var authority: Dictionary = OrganizationAccess.military_authority(s, StringName(order.org), actor, &"withdraw",
			StringName(seg.get("well", &"")))
		if not bool(authority.get("ok", false)):
			return _err(String(authority.get("code", "forbidden")), String(authority.get("reason", "无撤回权限")))
	if seg.is_empty() and order.state == &"active":
		_finish_order(s, d, order, &"withdrawn", tick, "无当前任务段")
		return _ok({"order_id": order_id, "state": order.state, "order": view(s, d, order_id)})
	# 调走守军造成最低驻防缺口：仅上级紧急权限 + 明确期限可放行。
	if not seg.is_empty() and seg.kind == KIND_GUARD and seg.state == &"execute":
		var shortage: Dictionary = d.garrison.shortage_if_removed(s, d, _ships_capable(d, seg.ships), tick)
		if not shortage.is_empty():
			var emergency := bool(options.get("emergency", false)) and int(options.get("emergency_until", -1)) > tick \
				and _superior_authority(s, d, OrganizationAccess.org_meta(s, StringName(order.org)), actor)
			if not emergency and not system_withdraw:
				return _err("garrison_shortage", String(shortage.reason), {"shortage": shortage})
			if emergency:
				_log(order, tick, "risk", "紧急撤回守军：%s（至 tick %d）" % [String(shortage.reason), int(options.emergency_until)])
				d.garrison.note_risk(StringName(shortage.station), int(options.emergency_until), order_id,
					"紧急撤回守军：" + String(shortage.reason), tick)
	# 待执行段全部作废。
	for i in range(int(order.current) + 1, (order.segments as Array).size()):
		var pending: Dictionary = order.segments[i]
		if pending.state == &"pending":
			pending.state = &"withdrawn"
			pending.note = "随军令撤回撤销"
			_release_ships(d, order, pending, false)
	# 当前段撤销，记录并准备返航。
	var capable: Array = []
	if not seg.is_empty() and seg.state in [&"pending", &"assemble", &"execute", &"paused"] and seg.state != &"withdrawn":
		capable = _ships_capable(d, seg.ships)
		if seg.state == &"paused":
			seg.preempt = {}
		seg.state = &"withdrawn"
		seg.note = String(options.get("reason", "指挥层撤回"))
		_log(order, tick, "segment_withdrawn", "撤回当前段 %s：%s" % [kind_label(seg.kind), String(seg.note)], {"segment_id": String(seg.id)})
		_release_ships(d, order, seg, false)
	order.current = -1
	# 返航：把实际在途/在场舰送回组织母港；期间状态为 withdrawing。
	if not capable.is_empty():
		if order.state == &"withdrawing":
			# 已在撤回返航途中再次撤回：只保留仍在途/未失能的舰重新规划返航。
			capable = _ships_capable(d, capable)
		if not capable.is_empty():
			var meta := OrganizationAccess.org_meta(s, StringName(order.org))
			var home_well := StringName(meta.get("home_well", &""))
			var home_station := StringName(meta.get("home_station", &""))
			# 本井或附近无母港数据时返航到当前井。
			if home_well.is_empty():
				var first_ship: Dictionary = d.ships.get(capable[0], {})
				home_well = StringName(first_ship.get("well", &""))
			var return_index: int = (order.segments as Array).size()
			var spec := {"kind": "return", "ships": capable, "well": home_well, "station": home_station,
				"duration_ticks": 0, "on_fail": "abort", "origin": &"withdraw"}
			var ret := _normalize_segment(s, d, meta, spec, tick, {"emergency": false}, order_id, return_index)
			ret.authority_basis = "return"
			for sid in ret.ships:
				if d.ships.has(sid):
					d.ships[sid].order_id = order_id
			order.segments.append(ret)
			order.state = &"withdrawing"
			order.version += 1
			_log(order, tick, "returning", "撤回后返航待命（%d 艘）" % ret.ships.size())
			_start_segment(s, d, order, return_index, tick)
			if order.state == &"withdrawing":
				_tick_order(s, d, order, tick)
	else:
		_finish_order(s, d, order, &"withdrawn", tick, String(options.get("reason", "指挥层撤回")))
	return _ok({"order_id": order_id, "state": order.state, "eta_tick": int(current_segment(order).get("eta_tick", -1)),
		"order": view(s, d, order_id)})

func _finish_order(s: UniverseState, d: Variant, order: Dictionary, state: StringName, tick: int, reason: String) -> void:
	var final_state := state
	if state == &"completed" and order.state == &"withdrawing":
		final_state = &"withdrawn"
	for seg in order.segments:
		_release_ships(d, order, seg, false, true)
	order.state = final_state
	order.current = -1
	if final_state in [&"failed", &"withdrawn"]:
		order.fail_reason = reason
	_log(order, tick, "order_" + String(final_state), reason if not reason.is_empty() else String(ORDER_STATE_LABELS.get(String(final_state), final_state)))

## 释放某段预留舰；保留仍被本单后续待执行段显式列出的舰。
func _release_ships(d: Variant, order: Dictionary, seg: Dictionary, _all: bool, force_all: bool = false) -> void:
	for sid in seg.ships:
		if not d.ships.has(sid):
			continue
		var ship: Dictionary = d.ships[sid]
		if int(ship.get("order_id", 0)) != int(order.id):
			continue
		if force_all:
			ship.order_id = 0
			continue
		var keep := false
		for other in order.segments:
			if other == seg:
				continue
			if other.state == &"pending" and (other.ships as Array).has(sid):
				keep = true
				break
		if not keep:
			ship.order_id = 0

func _start_segment(s: UniverseState, d: Variant, order: Dictionary, start_index: int, tick: int) -> bool:
	var segments: Array = order.segments
	var index := start_index
	while index < segments.size() and segments[index].state != &"pending":
		index += 1
	if index >= segments.size():
		_finish_order(s, d, order, &"completed", tick, "任务链完成")
		return false
	var seg: Dictionary = segments[index]
	order.current = index
	seg.index = index
	var meta := OrganizationAccess.org_meta(s, StringName(order.org))
	if seg.ships.is_empty():
		var need := maxi(1, int(seg.get("count", 0)) if int(seg.get("count", 0)) > 0 else 1)
		var candidates := _candidate_ships(s, d, StringName(order.org), seg, tick)
		for row in candidates:
			if seg.ships.size() >= need:
				break
			seg.ships.append(row.ship)
			d.ships[row.ship].order_id = order.id
		if seg.ships.is_empty() or (int(seg.get("count", 0)) > 0 and (seg.ships as Array).size() < need):
			_fail_segment(s, d, order, seg, tick, "可用舰船不足（需要 %d，可用 %d）" % [need, (seg.ships as Array).size()])
			return false
	var errors := _segment_errors(s, d, meta, seg, {"system": true, "actor": order.issuer})
	if not errors.is_empty():
		_fail_segment(s, d, order, seg, tick, String(errors[0].reason))
		return false
	seg.state = &"assemble"
	seg.started_tick = tick
	seg.move = {}
	seg.fail_reason = ""
	seg.note = ""
	var eta := tick
	var movers := 0
	for sid in seg.ships:
		var ship: Dictionary = d.ships.get(sid, {})
		if ship.is_empty() or not GarrisonUtil._capable(ship):
			continue
		ship.order_id = order.id
		var from_well := StringName(ship.get("well", &""))
		var from_station := StringName(ship.get("station", &""))
		var route: Array = d.route_between(s, from_well, seg.well)
		var travel: int = d.travel_ticks(from_well, from_station, seg.well, seg.station)
		if route.is_empty() or travel < 0:
			_fail_segment(s, d, order, seg, tick, "无可用航路：" + String(sid))
			return false
		movers += 1
		var arrive_tick := tick + travel
		eta = maxi(eta, arrive_tick)
		seg.move[sid] = {"route": route, "from_well": from_well, "from_station": from_station,
			"dest_well": seg.well, "dest_station": seg.station, "depart_tick": tick, "eta_tick": arrive_tick,
			"hops": maxi(0, route.size() - 1), "arrived": false}
		if travel > 0:
			ship.state = &"transit"
			ship.dest_well = seg.well
			ship.dest_station = seg.station
			ship.eta_tick = arrive_tick
			ship.route = route
	if movers == 0:
		_fail_segment(s, d, order, seg, tick, "没有可出动的舰船")
		return false
	seg.eta_tick = eta + maxi(0, int(seg.duration_ticks)) if int(seg.duration_ticks) >= 0 else eta
	_log(order, tick, "segment_started", "%s：%d 艘，预计 %s 抵达 %s" % [
		kind_label(seg.kind), movers, _seconds_text(eta - tick), _place_name(s, seg.well, seg.station)],
		{"segment_id": String(seg.id), "ships": (seg.ships as Array).duplicate()})
	return true

func _abort_order(s: UniverseState, d: Variant, order: Dictionary, tick: int, reason: String) -> void:
	var segments: Array = order.segments
	for i in range(int(order.current) + 1, segments.size()):
		var pending: Dictionary = segments[i]
		if pending.state == &"pending":
			pending.state = &"cancelled"
			pending.note = "军令失败，未执行段作废"
			_release_ships(d, order, pending, false)
	order.current = -1
	_finish_order(s, d, order, &"failed", tick, reason)

func _fail_segment(s: UniverseState, d: Variant, order: Dictionary, seg: Dictionary, tick: int, reason: String) -> void:
	if seg.state in [&"failed", &"cancelled", &"completed", &"withdrawn"]:
		return
	seg.state = &"failed"
	seg.fail_reason = reason
	seg.note = reason
	_log(order, tick, "segment_failed", "%s失败：%s" % [kind_label(seg.kind), reason],
		{"segment_id": String(seg.id), "reason": reason})
	_release_ships(d, order, seg, false)
	var current_index := int(seg.index)
	var branch: Variant = seg.on_fail
	if branch is String and branch == "next":
		_start_segment(s, d, order, current_index + 1, tick)
	elif branch is Dictionary:
		var goto := int(branch.get("goto", -1))
		if goto > current_index and goto < (order.segments as Array).size():
			for i in range(current_index + 1, goto):
				var skipped: Dictionary = order.segments[i]
				if skipped.state == &"pending":
					skipped.state = &"cancelled"
					skipped.note = "失败分支跳过"
					_release_ships(d, order, skipped, false)
			_start_segment(s, d, order, goto, tick)
		else:
			_abort_order(s, d, order, tick, reason)
	else:
		_abort_order(s, d, order, tick, reason)

func _complete_segment(s: UniverseState, d: Variant, order: Dictionary, seg: Dictionary, tick: int, reason: String) -> void:
	if seg.state == &"completed":
		return
	seg.state = &"completed"
	seg.note = reason
	_log(order, tick, "segment_completed", "%s完成：%s" % [kind_label(seg.kind), reason],
		{"segment_id": String(seg.id), "reason": reason})
	_release_ships(d, order, seg, false)
	order.current = -1
	if order.state == &"withdrawing":
		for item in order.segments:
			if item.state == &"pending":
				item.state = &"withdrawn"
				_release_ships(d, order, item, false)
		_finish_order(s, d, order, &"withdrawn", tick, reason)
		return
	_start_segment(s, d, order, int(seg.index) + 1, tick)

## 守站交班：新守军抵达并开始执行同站守站时，旧守军才释放（之前一直在岗，驻防数不减）。
func _handover(s: UniverseState, d: Variant, order: Dictionary, seg: Dictionary, tick: int) -> void:
	if StringName(seg.station).is_empty() or not bool(seg.get("relief", true)):
		return
	var releases: Array = []
	for oid in orders:
		var other: Dictionary = orders[oid]
		if int(other.id) == int(order.id) or not (other.state in [&"active", &"withdrawing"]):
			continue
		var oseg := current_segment(other)
		if oseg.is_empty() or oseg.kind != KIND_GUARD or oseg.state != &"execute" or oseg.station != seg.station:
			continue
		var older: bool = int(oseg.executed_from) < int(seg.executed_from) \
			or (int(oseg.executed_from) == int(seg.executed_from) and int(other.id) < int(order.id))
		if older:
			releases.append(int(other.id))
	for oid in releases:
		var other: Dictionary = orders[oid]
		if other.state != &"active":
			continue
		var oseg := current_segment(other)
		if not oseg.is_empty() and oseg.state == &"execute" and oseg.kind == KIND_GUARD:
			_complete_segment(s, d, other, oseg, tick, "交班完成：新守军已抵达")

func _escort_check(s: UniverseState, d: Variant, order: Dictionary, seg: Dictionary, tick: int) -> Dictionary:
	var convoy_id: StringName = seg.convoy
	var convoy: ConvoyState = s.economy.fleet.ships.get(convoy_id) as ConvoyState
	var ship: Dictionary = d.ships.get(convoy_id, {})
	if convoy == null and ship.is_empty():
		if int(seg.search_from) < 0:
			seg.search_from = tick
			_log(order, tick, "escort_search", "受护船 %s 失踪，开始搜寻" % String(convoy_id))
		if tick - int(seg.search_from) >= ESCORT_SEARCH_TICKS:
			return {"failed": true, "reason": "受护船失踪超时，确认被毁，转救援"}
		return {"searching": true}
	seg.search_from = -1
	if convoy != null:
		if convoy.hp <= 0:
			return {"failed": true, "reason": "受护船被毁，转救援"}
		if not StringName(seg.station).is_empty() and convoy.well == seg.well and convoy.station == seg.station \
				and convoy.phase == ConvoyState.Phase.DOCKED:
			return {"completed": true, "reason": "受护船已靠泊目的站"}
	else:
		if not GarrisonUtil._capable(ship):
			return {"failed": true, "reason": "受护船被毁，转救援"}
	return {"ok": true}

func _tick_order(s: UniverseState, d: Variant, order: Dictionary, tick: int) -> void:
	var loops := 0
	while order.state in [&"active", &"withdrawing"] and loops < 24:
		loops += 1
		var seg := current_segment(order)
		if seg.is_empty():
			_finish_order(s, d, order, &"completed", tick, "任务链完成")
			break
		if int(seg.deadline_tick) >= 0 and tick > int(seg.deadline_tick) and seg.state in [&"assemble", &"execute", &"paused"]:
			_fail_segment(s, d, order, seg, tick, "超过命令期限，任务段失败")
			continue
		if seg.state == &"paused":
			var until := int(seg.preempt.get("until", -1))
			if until >= 0 and tick >= until:
				var resumed := resume(s, d, int(order.id), tick)
				if not bool(resumed.get("ok", false)):
					continue
			else:
				break
		elif seg.state == &"assemble":
			var all_arrived := true
			var capable_count := 0
			for sid in seg.ships:
				var ship: Dictionary = d.ships.get(sid, {})
				if ship.is_empty() or not GarrisonUtil._capable(ship):
					continue
				capable_count += 1
				var mv: Dictionary = seg.move.get(sid, {})
				if mv.is_empty():
					continue
				if int(mv.eta_tick) <= tick:
					if not bool(mv.get("arrived", false)):
						mv["arrived"] = true
						ship.well = StringName(mv.dest_well)
						ship.station = StringName(mv.dest_station)
						ship.state = &"station" if not StringName(mv.dest_station).is_empty() else &"space"
						ship.dest_well = &""
						ship.dest_station = &""
						ship.eta_tick = -1
						ship.route = []
						_log(order, tick, "ship_arrived", "%s 抵达 %s" % [ship.get("name", String(sid)),
							_place_name(s, seg.well, seg.station)], {"ship": sid})
				else:
					all_arrived = false
			if capable_count == 0:
				_fail_segment(s, d, order, seg, tick, "失去可作战舰船")
				continue
			if not all_arrived:
				break
			seg.state = &"execute"
			seg.arrived_tick = tick
			seg.executed_from = tick
			seg.progress_ticks = 0
			seg.complete_tick = tick + int(seg.duration_ticks) if int(seg.duration_ticks) >= 0 else -1
			seg.eta_tick = int(seg.complete_tick) if int(seg.complete_tick) >= 0 else tick
			seg.search_from = -1
			_log(order, tick, "segment_executing", "%s开始执行（%s）" % [kind_label(seg.kind), _place_name(s, seg.well, seg.station)],
				{"segment_id": String(seg.id)})
			if seg.kind == KIND_GUARD:
				_handover(s, d, order, seg, tick)
				break
			continue
		elif seg.state == &"execute":
			if int(seg.executed_from) >= 0:
				seg.progress_ticks = maxi(0, tick - int(seg.executed_from))
			match seg.kind:
				KIND_GUARD:
					break
				KIND_ATTACK:
					if not StringName(seg.target_org).is_empty():
						var tclass: StringName = seg.target_class
						if tclass.is_empty():
							tclass = StringName(d.target_class_of(s, seg.target_org))
						var decision: Dictionary = d.relation_check(s, "attack", order.org, seg.target_org, seg.well,
							{"target_class": tclass})
						if not (bool(decision.get("allowed", false)) and bool(decision.get("lawful", false))):
							_fail_segment(s, d, order, seg, tick, "交战许可失效：" + String(decision.get("reason", "停战或授权撤销")))
							continue
					if not StringName(seg.target).is_empty():
						var target_ship: Dictionary = d.ships.get(seg.target, {})
						if not target_ship.is_empty() and StringName(target_ship.get("state", &"")) in [&"disabled", &"surrender", &"lost", &"destroyed"]:
							_complete_segment(s, d, order, seg, tick, "目标失能")
							continue
						var target_convoy: ConvoyState = s.economy.fleet.ships.get(seg.target) as ConvoyState
						if target_convoy != null and target_convoy.hp <= 0:
							_complete_segment(s, d, order, seg, tick, "目标失能")
							continue
					if int(seg.complete_tick) >= 0 and tick >= int(seg.complete_tick):
						_complete_segment(s, d, order, seg, tick, "进攻任务期满")
						continue
					break
				KIND_ESCORT:
					var escort := _escort_check(s, d, order, seg, tick)
					if bool(escort.get("failed", false)):
						_fail_segment(s, d, order, seg, tick, String(escort.get("reason", "护航失败")))
						continue
					if bool(escort.get("completed", false)):
						_complete_segment(s, d, order, seg, tick, String(escort.get("reason", "护航完成")))
						continue
					if int(seg.complete_tick) >= 0 and tick >= int(seg.complete_tick):
						_complete_segment(s, d, order, seg, tick, "护航期满")
						continue
					break
				_:
					if int(seg.complete_tick) >= 0 and tick >= int(seg.complete_tick):
						_complete_segment(s, d, order, seg, tick, "%s完成" % kind_label(seg.kind))
						continue
					break
		else:
			break

## 世界步推进：先重验授权，再推进到达/执行/失败分支/交接/抢占到期。
func advance(s: UniverseState, d: Variant, tick: int) -> Array:
	var cancelled := revalidate(s, d, tick)
	for oid in orders.keys():
		var order: Dictionary = orders[oid]
		if not (order.state in [&"active", &"withdrawing"]):
			continue
		_tick_order(s, d, order, tick)
	return cancelled

func revalidate(s: UniverseState, d: Variant, tick: int) -> Array:
	var cancelled: Array = []
	for oid in orders.keys():
		var order: Dictionary = orders[oid]
		if order.state != &"active" or bool(order.system) or order.issuer == &"system":
			continue
		var meta := OrganizationAccess.org_meta(s, StringName(order.org))
		if meta.is_empty() or StringName(meta.get("status", &"active")) == MilitaryOrganization.STATUS_COLLAPSED:
			_cancel_whole(s, d, order, tick, "组织已覆灭或不存在", cancelled)
			continue
		if int(order.org_version) != int(meta.get("version", 1)):
			_cancel_whole(s, d, order, tick, "组织版本已变更，旧军令作废", cancelled)
			continue
		var seg := current_segment(order)
		var authority: Dictionary = OrganizationAccess.military_authority(s, StringName(order.org), order.issuer,
			StringName(seg.get("kind", &"any")), StringName(seg.get("well", &"")))
		if not bool(authority.get("ok", false)):
			_cancel_whole(s, d, order, tick, "授权已变更：" + String(authority.get("reason", "无军令权限")), cancelled)
	return cancelled

func _cancel_whole(s: UniverseState, d: Variant, order: Dictionary, tick: int, reason: String, cancelled: Array) -> void:
	var seg := current_segment(order)
	if not seg.is_empty() and seg.state in [&"pending", &"assemble", &"execute", &"paused"]:
		seg.state = &"failed"
		seg.fail_reason = reason
		seg.note = reason
		seg.preempt = {}
		_log(order, tick, "segment_failed", "复核失败：" + reason, {"segment_id": String(seg.id), "reason": reason})
	for item in order.segments:
		if item != seg and item.state == &"pending":
			item.state = &"cancelled"
			item.note = "军令复核失败，未执行段作废"
	order.current = -1
	order.state = &"failed"
	order.fail_reason = reason
	# 释放本单所有预留舰（位置保持在实际所在地，不瞬移）。
	for item in order.segments:
		_release_ships(d, order, item, false, true)
	_log(order, tick, "order_failed", reason)
	cancelled.append(int(order.id))

## 紧急规避/自卫抢占：持久化原段进度与释放条件（override_ticks 后到期自动恢复），同一段最多抢占 MAX_PREEMPT 次。
func preempt(s: UniverseState, d: Variant, order_id: int, reason: String, override_ticks: int, tick: int = -1) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	if order.state != &"active":
		return _err("not_active", "只能抢占执行中的军令")
	var now: int = d.tick if tick < 0 else tick
	var seg := current_segment(order)
	if seg.is_empty() or not (seg.state in [&"assemble", &"execute"]):
		return _err("not_preemptable", "当前任务段不可抢占")
	if int(seg.preempt_count) >= MAX_PREEMPT:
		return _err("preempt_loop", "同一任务段抢占次数过多，禁止循环抢占")
	if override_ticks <= 0:
		return _err("bad_duration", "抢占覆盖时长须大于 0")
	var remaining := int(seg.complete_tick) - now if int(seg.complete_tick) >= 0 else -1
	seg.preempt = {"previous_state": seg.state, "until": now + override_ticks, "reason": reason,
		"remaining": remaining, "paused_at": now, "override_ticks": override_ticks}
	seg.state = &"paused"
	seg.preempt_count = int(seg.preempt_count) + 1
	order.version += 1
	_log(order, now, "preempted", "紧急抢占 %s：%s" % [_seconds_text(override_ticks), reason], {"override_ticks": override_ticks})
	return _ok({"order_id": order_id, "until": now + override_ticks, "order": view(s, d, order_id)})

## 抢占结束：重新校验授权/交战许可/舰船后恢复；校验失败走失败分支。
func resume(s: UniverseState, d: Variant, order_id: int, tick: int = -1) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return _err("unknown_order", "军令不存在")
	var now: int = d.tick if tick < 0 else tick
	var seg := current_segment(order)
	if seg.is_empty() or seg.state != &"paused":
		return _err("not_paused", "当前任务段未暂停")
	var pre: Dictionary = seg.preempt
	seg.preempt = {}
	var meta := OrganizationAccess.org_meta(s, StringName(order.org))
	var errors := _segment_errors(s, d, meta, seg, {"system": true, "actor": order.issuer})
	if not errors.is_empty():
		var why := "恢复校验失败：" + String(errors[0].reason)
		_fail_segment(s, d, order, seg, now, why)
		if order.state in [&"active", &"withdrawing"]:
			_tick_order(s, d, order, now)
		return _err("resume_failed", why, {"order": view(s, d, order_id)})
	seg.state = StringName(pre.get("previous_state", &"execute"))
	if seg.state == &"execute" and int(pre.get("remaining", -1)) >= 0:
		seg.complete_tick = now + int(pre.remaining)
		seg.eta_tick = int(seg.complete_tick)
	seg.note = "抢占结束，重新校验后恢复"
	order.version += 1
	_log(order, now, "resumed", "抢占结束，恢复%s" % kind_label(seg.kind))
	_tick_order(s, d, order, now)
	return _ok({"order_id": order_id, "state": order.state, "order": view(s, d, order_id)})

## 舰船状态变化回调（战损/失能/投降/丢失）：通知当前任务段，必要时走失败分支。
func notify_ship_state(s: UniverseState, d: Variant, ship_id: StringName, to_state: StringName, tick: int) -> void:
	var ship: Dictionary = d.ships.get(ship_id, {})
	if ship.is_empty():
		return
	var oid := int(ship.get("order_id", 0))
	if oid <= 0 or not orders.has(oid):
		return
	var order: Dictionary = orders[oid]
	if not (order.state in [&"active", &"withdrawing"]):
		return
	var seg := current_segment(order)
	if seg.is_empty() or not (seg.ships as Array).has(ship_id):
		return
	if to_state in [&"disabled", &"lost", &"surrender", &"destroyed"]:
		if seg.kind == KIND_ESCORT and seg.convoy == ship_id:
			_fail_segment(s, d, order, seg, tick, "受护船被毁，转救援")
			_tick_order(s, d, order, tick)
			return
		var still_capable := 0
		for sid in seg.ships:
			if sid == ship_id:
				continue
			if GarrisonUtil._capable(d.ships.get(sid, {})):
				still_capable += 1
		if still_capable == 0:
			_fail_segment(s, d, order, seg, tick, "失去作战能力（%s）" % String(ship_id))
			_tick_order(s, d, order, tick)

func _place_name(s: UniverseState, well_id: StringName, station_id: StringName) -> String:
	var well := s.get_well(well_id)
	var well_name := well.display_name if well != null else String(well_id)
	if station_id.is_empty():
		return well_name
	var station := s.get_station(station_id)
	return "%s·%s" % [well_name, station.display_name if station != null else String(station_id)]

static func _seconds_text(ticks: int) -> String:
	return "%.1f 秒" % (float(maxi(0, ticks)) / 60.0)

func segment_view(s: UniverseState, d: Variant, seg: Dictionary) -> Dictionary:
	if seg.is_empty():
		return {}
	var ships: Array = []
	for sid in seg.ships:
		var ship: Dictionary = d.ships.get(sid, {})
		ships.append({"id": sid, "name": ship.get("name", String(sid)), "state": ship.get("state", &""),
			"well": ship.get("well", &""), "station": ship.get("station", &""), "hp": int(ship.get("hp", 0)),
			"max_hp": int(ship.get("max_hp", 0)), "eta_tick": int(ship.get("eta_tick", -1))})
	var eta_tick := int(seg.get("eta_tick", -1))
	return {
		"id": String(seg.id), "index": int(seg.get("index", 0)), "kind": seg.kind, "kind_label": kind_label(seg.kind),
		"state": seg.state, "state_label": String(SEGMENT_STATE_LABELS.get(String(seg.state), seg.state)),
		"ships": ships, "well": seg.well, "well_name": _place_name(s, seg.well, &""), "station": seg.station,
		"station_name": _place_name(s, seg.well, seg.station), "convoy": seg.convoy, "target_org": seg.target_org,
		"target": seg.target, "duration_ticks": int(seg.duration_ticks), "on_fail": seg.on_fail,
		"progress_ticks": int(seg.progress_ticks), "eta_tick": eta_tick,
		"eta_seconds": maxf(0.0, float(eta_tick - int(d.tick)) / 60.0) if eta_tick >= 0 else -1.0,
		"complete_tick": int(seg.complete_tick), "executed_from": int(seg.executed_from),
		"fail_reason": seg.fail_reason, "note": seg.note, "emergency": bool(seg.emergency),
		"emergency_until": int(seg.emergency_until), "paused_until": int(seg.preempt.get("until", -1)),
		"preempt_reason": String(seg.preempt.get("reason", "")), "preempt_count": int(seg.preempt_count),
	}

func view(s: UniverseState, d: Variant, order_id: int) -> Dictionary:
	var order: Dictionary = orders.get(order_id, {})
	if order.is_empty():
		return {}
	var seg := current_segment(order)
	var next_seg := {}
	for i in range(int(order.current) + 1, (order.segments as Array).size()):
		if order.segments[i].state == &"pending":
			next_seg = segment_view(s, d, order.segments[i])
			break
	var segs: Array = []
	for item in order.segments:
		segs.append(segment_view(s, d, item))
	var progress := 0.0
	if not seg.is_empty() and seg.state == &"execute" and int(seg.complete_tick) >= 0 \
			and int(seg.complete_tick) > int(seg.executed_from):
		progress = clampf(float(int(d.tick) - int(seg.executed_from)) / float(int(seg.complete_tick) - int(seg.executed_from)), 0.0, 1.0)
	var eta_tick := int(seg.get("eta_tick", -1)) if not seg.is_empty() else -1
	return {
		"id": int(order.id), "org": order.org, "org_title": OrganizationAccess.title(s, StringName(order.org)),
		"type": order.type, "type_label": kind_label(order.type), "title": order.title, "state": order.state,
		"state_label": String(ORDER_STATE_LABELS.get(String(order.state), order.state)), "issuer": order.issuer,
		"created_tick": int(order.created_tick), "updated_tick": int(order.updated_tick),
		"current_index": int(order.current), "current": segment_view(s, d, seg), "next": next_seg, "segments": segs,
		"ships": (seg.ships as Array).duplicate() if not seg.is_empty() else [],
		"progress": progress, "eta_tick": eta_tick,
		"eta_seconds": maxf(0.0, float(eta_tick - int(d.tick)) / 60.0) if eta_tick >= 0 else -1.0,
		"fail_reason": String(seg.get("fail_reason", "")) if not seg.is_empty() and not String(seg.get("fail_reason", "")).is_empty() else String(order.get("fail_reason", "")),
		"history": (order.history as Array).duplicate(true), "emergency": bool(order.emergency),
		"emergency_until": int(order.emergency_until), "risk": order.risk, "version": int(order.version),
		"system": bool(order.system), "supply_cost": int(order.supply_cost),
	}

func for_org(org_id: StringName, include_finished: bool = true) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for oid in orders:
		var order: Dictionary = orders[oid]
		if order.org != org_id:
			continue
		if not include_finished and not (order.state in [&"active", &"withdrawing"]):
			continue
		rows.append(order)
	return rows

## 组织覆灭/取消时系统撤销其全部未执行军令。
func cancel_for_org(s: UniverseState, d: Variant, org_id: StringName, tick: int, reason: String) -> Array:
	var cancelled: Array = []
	for oid in orders.keys():
		var order: Dictionary = orders[oid]
		if order.org != org_id or not (order.state in [&"active", &"withdrawing"]):
			continue
		var seg := current_segment(order)
		if not seg.is_empty() and seg.state in [&"pending", &"assemble", &"execute", &"paused"]:
			seg.state = &"failed"
			seg.fail_reason = reason
			seg.note = reason
			seg.preempt = {}
			_log(order, tick, "segment_failed", "组织覆灭：" + reason, {"segment_id": String(seg.id), "reason": reason})
		for item in order.segments:
			if item != seg and item.state == &"pending":
				item.state = &"cancelled"
				item.note = "组织覆灭，未执行段作废"
			_release_ships(d, order, item, false, true)
		order.current = -1
		order.state = &"failed"
		order.fail_reason = reason
		order.updated_tick = tick
		_log(order, tick, "order_failed", reason)
		cancelled.append(int(order.id))
	return cancelled

func snapshot() -> Dictionary:
	return {"orders": orders.duplicate(true), "next_id": next_id}

func restore(data: Dictionary) -> bool:
	if not data is Dictionary or not data.get("orders", null) is Dictionary or not data.get("next_id", null) is int:
		return false
	if int(data.next_id) < 1:
		return false
	var loaded := {}
	for key in data.orders:
		var row: Variant = data.orders[key]
		if not row is Dictionary or not row.get("id", null) is int or int(row.id) >= int(data.next_id):
			return false
		for field in ["org", "issuer", "state", "segments", "current", "history", "created_tick", "updated_tick"]:
			if not row.has(field):
				return false
		if not row.org is StringName or not row.issuer is StringName or not row.segments is Array or not row.current is int:
			return false
		if int(row.current) < -1 or int(row.current) >= (row.segments as Array).size():
			return false
		loaded[int(row.id)] = row.duplicate(true)
	orders = loaded
	next_id = int(data.next_id)
	return true
