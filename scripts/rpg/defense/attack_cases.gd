class_name RpgAttackCases
extends RefCounted

## 袭商案件：首次可归责的非法有效命中（含护盾）或实际强制夺货成立；同一受害船、责任人、连续袭击共享案件 ID。
## 船属组织必响应；当地政府按事发首刻快照的政府、任期、保护贸易政策版本独立裁决。
const DISENGAGE_TICKS := 600
const PURSUIT_LIMIT_TICKS := 1800
const TIER_ORDER := {"hit": 0, "loot": 1, "destroyed": 2}

var cases: Dictionary = {}
var next_id: int = 1
## "attacker:event" -> 首次回执摘要；持久化于 snapshot，不依赖最近 512 条信誉证据。
var receipts: Dictionary = {}

func _receipt_key(attacker: StringName, event_id: int) -> String:
	return "%s:%d" % [attacker, event_id]

func _reply(ok: bool, code: String, reason: String, extra: Dictionary = {}) -> Dictionary:
	var result := {"ok": ok, "code": code, "reason": reason, "duplicate": false, "opened": false,
		"case_id": 0, "kind": "", "tier": "", "observer_deltas": {}, "victim_response": {},
		"government_response": {}}
	result.merge(extra, true)
	return result

func event_count() -> int:
	var total := 0
	for cid in cases:
		total += (cases[cid].events as Array).size()
	return total

## 统一入口：event 字段见 AGENTS/plan/defense_api.md。
func report(s: UniverseState, d: Variant, event: Dictionary) -> Dictionary:
	if not event is Dictionary:
		return _reply(false, "bad_event", "事件格式无效")
	var attacker := StringName(event.get("attacker", &""))
	if attacker.is_empty():
		return _reply(false, "bad_event", "缺少责任人")
	if not CivicReputation.valid_actor(s, attacker):
		return _reply(false, "unknown_attacker", "责任人不是有效主体")
	var kind := String(event.get("kind", "hit"))
	if not TIER_ORDER.has(kind):
		return _reply(false, "bad_kind", "未知侵害阶段：" + kind)
	var target := StringName(event.get("target", &""))
	var victim_org := StringName(event.get("victim_org", &""))
	if victim_org.is_empty():
		var convoy: ConvoyState = s.economy.fleet.ships.get(target) as ConvoyState
		if convoy != null:
			victim_org = convoy.company
		elif s.equity.companies.has(target) or s.governance.governments.has(target):
			victim_org = target
	if victim_org.is_empty() or not CivicReputation.valid_actor(s, victim_org):
		return _reply(false, "unknown_victim", "无法确定船属组织")
	var well := StringName(event.get("well", &""))
	if well.is_empty():
		var convoy_well: ConvoyState = s.economy.fleet.ships.get(target) as ConvoyState
		if convoy_well != null and convoy_well.well != &"":
			well = convoy_well.well
		elif target != &"" and d.ships.has(target):
			well = StringName(d.ships[target].get("well", s.current_well_id))
		else:
			well = s.current_well_id
	if not s.get_well(well):
		return _reply(false, "bad_well", "事发井无效")
	var tick := int(event.get("tick", d.tick))
	# 非有效命中/未实际夺货：不成立、不扣分、不开案。
	if kind == "hit" and event.has("damage") and int(event.get("damage", 0)) <= 0:
		return _reply(true, "ignored", "未造成实际扣盾或扣血，不构成有效命中")
	if kind == "loot" and event.has("qty") and int(event.get("qty", 0)) <= 0:
		return _reply(true, "ignored", "未实际强制夺货")
	# 显式合法（自卫/作战）不触发；规则判定为合法作战同样不触发。
	if bool(event.get("lawful", false)):
		return _reply(true, "ignored", "合法行动，不构成袭商")
	var decision: Dictionary = d.relation_check(s, "damage", attacker, victim_org, well,
		{"target_class": &"merchant", "manual": true})
	if bool(decision.get("prohibition", false)):
		return _reply(false, "prohibited", "硬禁令禁止该攻击：" + String(decision.reason))
	var basis := String(decision.get("basis", ""))
	if bool(decision.get("lawful", false)) and basis in ["war", "wanted", "self_defense", "escort"]:
		return _reply(true, "ignored", "合法作战依据（%s），不构成袭商" % basis)
	# 幂等：同一责任人事件序号只提交一次。
	var event_id := int(event.get("event", -1))
	var attacker_org := StringName(d.attacker_org_of(s, attacker))
	if event_id >= 0:
		var key := _receipt_key(attacker, event_id)
		if receipts.has(key):
			var prior: Dictionary = receipts[key]
			var prior_case: Dictionary = cases.get(int(prior.case_id), {})
			return _reply(true, "duplicate", "重复提交的事件，不重复扣分或追加响应", {
				"duplicate": true, "case_id": int(prior.case_id), "kind": String(prior.kind),
				"tier": String(prior_case.get("tier", "")), "original": prior.duplicate(true),
				"case": prior_case.duplicate(true)})
	# 同一受害船 + 责任人 + 连续袭击共享案件；案件结案后再次袭击另案。
	var case_id := _active_case(attacker, victim_org, target)
	var opened := case_id == 0
	if opened:
		case_id = next_id
		next_id += 1
		cases[case_id] = _open_case(s, d, case_id, attacker, attacker_org, victim_org, target, well, tick, event)
	var record: Dictionary = cases[case_id]
	# 升级阶段（不降级）。
	var prior_tier := String(record.tier)
	var rank := int(TIER_ORDER[kind])
	var current_rank := int(TIER_ORDER[prior_tier]) if TIER_ORDER.has(prior_tier) else -1
	if rank > current_rank:
		record.tier = kind
	record.last_event_tick = tick
	if not String(record.snapshot.well).is_empty() and record.snapshot.well != well:
		if not (record.other_wells as Array).has(well):
			record.other_wells.append(well)
	var deltas := _escalate(s, d, record, kind, tick)
	var entry := {"event": event_id, "kind": kind, "tick": tick, "well": well,
		"weapon": StringName(event.get("weapon", &"")), "order": int(event.get("order", 0)),
		"damage": int(event.get("damage", 0)), "qty": int(event.get("qty", 0)), "deltas": deltas.duplicate()}
	record.events.append(entry)
	if event_id >= 0:
		receipts[_receipt_key(attacker, event_id)] = {"case_id": case_id, "kind": kind, "tick": tick,
			"opened": opened, "event": event_id}
	if kind == "destroyed":
		# 目标被毁结案，但保留自卫/通缉许可到追缉期限（expire_tick 自动到期），追击不因商船已毁而中断。
		_close(d, record, tick, "目标被毁", true)
	elif kind == "loot":
		d.note_raid_gain(attacker, int(event.get("qty", 0)), tick)
	var result := _reply(true, "ok", "已立案" if opened else "已计入同一案件", {
		"case_id": case_id, "opened": opened, "kind": kind, "tier": String(record.tier),
		"observer_deltas": deltas, "victim_response": (record.victim_response as Dictionary).duplicate(true),
		"government_response": (record.government_response as Dictionary).duplicate(true),
		"case": record.duplicate(true)})
	return result

func _active_case(attacker: StringName, victim_org: StringName, target: StringName) -> int:
	for cid in cases:
		var record: Dictionary = cases[cid]
		if record.status == &"active" and record.attacker == attacker and record.victim_org == victim_org \
				and record.target == target:
			return int(cid)
	return 0

func _open_case(s: UniverseState, d: Variant, case_id: int, attacker: StringName, attacker_org: StringName,
		victim_org: StringName, target: StringName, well: StringName, tick: int, event: Dictionary) -> Dictionary:
	# 事发首刻快照：政府、任期、已生效政策版本、政府对船东关系。后续政策/任期变化不改写本案。
	var gov := &""
	var gov_term := 0
	var gov_region_version := 0
	var region := s.governance.region(well)
	if region != null and region.kind == RegionalState.Authority.GOVERNMENT and region.recognized:
		gov = region.holder
		gov_term = region.term
		gov_region_version = region.version
	var policy_on: bool = gov != &"" and d.policy_protects(s, well)
	var policy_version: int = d.policy_version(s, well) if policy_on else 0
	var victim_attitude := &"neutral"
	if gov != &"":
		victim_attitude = d.attitude(s, gov, victim_org, well, tick)
	var merged := gov != &"" and gov == victim_org
	var record := {
		"id": case_id, "attacker": attacker, "attacker_org": attacker_org, "ship": StringName(event.get("ship", &"")),
		"target": target, "victim_org": victim_org, "well": well, "other_wells": [],
		"status": &"active", "opened_tick": tick, "last_event_tick": tick, "closed_tick": -1, "close_reason": "",
		"tier": "", "events": [], "observers": {}, "deltas": {},
		"snapshot": {"well": well, "government": gov, "government_term": gov_term,
			"government_region_version": gov_region_version, "policy_on": policy_on,
			"policy_version": policy_version, "victim_attitude": victim_attitude, "merged": merged,
			"order": int(event.get("order", 0)), "weapon": StringName(event.get("weapon", &"")),
			"ship": StringName(event.get("ship", &"")), "target": target},
		"victim_response": {}, "government_response": {}, "self_defense_rule": 0, "hostile_rule": 0,
		"pursuit_deadline": tick + PURSUIT_LIMIT_TICKS, "responses_at": tick,
	}
	# 观察者：船属组织必扣；当地政府仅在政策开启、船东非明确敌对时扣；同一主体只扣一次（取较重档）。
	if not merged:
		record.observers[victim_org] = {"role": "owner", "observer": victim_org}
	if gov != &"" and policy_on and victim_attitude != &"hostile":
		if merged:
			record.observers[gov] = {"role": "owner_and_government", "observer": gov}
		else:
			record.observers[gov] = {"role": "government", "observer": gov}
	# 船属组织必响应：登记自卫权与敌对事件，派出现场/最近兵力，缺兵如实记录。
	record.victim_response = _respond_owner(s, d, record, attacker, victim_org, target, well, tick)
	record.government_response = _respond_government(s, d, record, attacker, victim_org, target, well, tick, gov,
		policy_on, victim_attitude, merged)
	return record

func _respond_owner(s: UniverseState, d: Variant, record: Dictionary, attacker: StringName, victim_org: StringName,
		target: StringName, well: StringName, tick: int) -> Dictionary:
	var result := {
		"applicable": true, "dispatched": false, "kind": "victim_org", "org": victim_org,
		"jurisdiction": well, "cross_border": false, "deadline_tick": tick + PURSUIT_LIMIT_TICKS,
		"eta_ticks": -1, "ships": [], "order_id": 0, "rally": false, "evade": false, "reason": "",
	}
	var rule_id: int = d.relations.add_self_defense(victim_org, attacker, well, [],
		tick + PURSUIT_LIMIT_TICKS, -1, "attack_case:%d" % record.id)
	record.self_defense_rule = rule_id
	record.hostile_rule = d.relations.set_attitude(victim_org, attacker, &"hostile", well, -1, -1, "attack_case:%d" % record.id)
	# 无武装商船规避求救（目标本身是否武装由船记录决定）。
	var vessel: Dictionary = d.ships.get(target, {})
	if vessel.is_empty():
		var convoy: ConvoyState = s.economy.fleet.ships.get(target) as ConvoyState
		if convoy != null and not d.has_armed_ship_of(victim_org):
			result.evade = true
	elif not bool(vessel.get("armed", false)):
		result.evade = true
	# 附近可战所属舰，或最近可用编队（沿井图）。无兵记录未响应，不生成援军。
	var found: Array = d.find_response_ships(s, victim_org, well, false, tick)
	if not found.is_empty():
		var chosen_single: Dictionary = found[0]
		var eta := int(chosen_single.eta_ticks)
		if eta <= PURSUIT_LIMIT_TICKS:
			var ship_ids: Array = [chosen_single.ship.id]
			# 同井最多再带一艘在场可战舰，超过追击期限的不带。
			for row in found:
				if ship_ids.size() >= 2:
					break
				if int(row.eta_ticks) == 0 and not ship_ids.has(row.ship.id):
					ship_ids.append(row.ship.id)
			var order_result: Dictionary = d.dispatch_intercept(s, victim_org, ship_ids, attacker, well, tick, "attack_case:%d" % record.id)
			result.dispatched = bool(order_result.get("ok", false))
			result.ships = ship_ids
			result.order_id = int(order_result.get("order_id", 0))
			result.eta_ticks = eta
			result.kind = "in_well" if eta == 0 else "nearest_intercept"
			result.reason = "" if result.dispatched else String(order_result.get("reason", "拦截军令未能下达"))
		else:
			result.reason = "最近可用兵力无法在追缉期限内抵达"
	else:
		result.reason = "无在场或可用兵力，记录未响应（不生成援军）"
	return result

func _respond_government(s: UniverseState, d: Variant, record: Dictionary, attacker: StringName, victim_org: StringName,
		target: StringName, well: StringName, tick: int, gov: StringName, policy_on: bool,
		victim_attitude: StringName, merged: bool) -> Dictionary:
	var result := {
		"applicable": false, "dispatched": false, "kind": "government", "authority": gov,
		"government": gov, "well": well, "term": int(record.snapshot.government_term),
		"policy_on": policy_on, "policy_version": int(record.snapshot.policy_version),
		"victim_attitude": victim_attitude, "merged_observer": merged,
		"jurisdiction": well, "cross_border": false, "deadline_tick": tick + PURSUIT_LIMIT_TICKS,
		"eta_ticks": -1, "ships": [], "order_id": 0, "reason": "",
	}
	if gov == &"":
		result.reason = "事发井无有效政府（企业治权/未认可/无辖区）"
		return result
	if victim_attitude == &"hostile":
		result.reason = "政府对船东为明确敌对，不适用保护贸易"
		return result
	if not policy_on:
		result.reason = "事发时保护贸易政策未生效"
		return result
	result.applicable = true
	# 有授权（政策已生效+辖区仍在手）、有兵力且可及时抵达才出击；遵守最低驻防，不越境。
	if gov != victim_org:
		record["wanted_rule"] = d.relations.add_wanted(gov, attacker, well, [], tick + PURSUIT_LIMIT_TICKS, -1, "attack_case:%d" % record.id)
	var found: Array = d.find_response_ships(s, gov, well, true, tick)
	if found.is_empty():
		result.reason = "驻防约束下无可用政府兵力"
		return result
	var pick: Dictionary = found[0]
	var eta := int(pick.eta_ticks)
	if eta > PURSUIT_LIMIT_TICKS:
		result.reason = "可用政府兵力无法在追缉期限内抵达"
		return result
	var order_result: Dictionary = d.dispatch_intercept(s, gov, [pick.ship.id], attacker, well, tick, "attack_case:%d" % record.id)
	result.ships = [pick.ship.id]
	result.order_id = int(order_result.get("order_id", 0))
	result.eta_ticks = eta
	result.dispatched = bool(order_result.get("ok", false))
	result.reason = "" if result.dispatched else String(order_result.get("reason", "执法军令未能下达"))
	return result

## 同一观察方取最重值、只补差额；返回本次实际请求的扣分增量。
func _escalate(s: UniverseState, d: Variant, record: Dictionary, kind: String, tick: int) -> Dictionary:
	var deltas := {}
	var tier_rank := int(TIER_ORDER[kind])
	for observer in record.observers:
		var info: Dictionary = record.observers[observer]
		var role := String(info.role)
		var is_gov_part := role == "government"
		var targets := {"hit": CivicReputation.ATTACK_HIT_GOVERNMENT if is_gov_part else CivicReputation.ATTACK_HIT_OWNER,
			"loot": CivicReputation.ATTACK_LOOT_GOVERNMENT if is_gov_part else CivicReputation.ATTACK_LOOT_OWNER,
			"destroyed": CivicReputation.ATTACK_DESTROYED_GOVERNMENT if is_gov_part else CivicReputation.ATTACK_DESTROYED_OWNER}
		# record.tier 只升不降；按已达最高阶段决定累计目标，仅当本次阶段推进时补差额。
		var effective_tier := String(record.tier)
		var target_delta := -int(targets[effective_tier])
		var already := int(info.get("deducted", 0))
		var missing := target_delta - already
		if missing <= 0:
			continue
		var reason := _reason_for(role, effective_tier)
		var ref := "attack/%d/%s/%s" % [int(record.id), role, effective_tier]
		var applied: bool = s.reputation.record(s, StringName(observer), record.attacker, -missing, reason, ref)
		info.deducted = target_delta
		info.last_tier = effective_tier
		if applied:
			deltas[observer] = -missing
		else:
			# 同一扣分引用已经写入过（读档/重试），不重复计入增量。
			deltas[observer] = 0
	if not deltas.is_empty():
		record.deltas[tick] = deltas.duplicate()
	return deltas

static func _reason_for(role: String, tier: String) -> String:
	var gov_part := role == "government"
	match tier:
		"hit":
			return "保护贸易执法：袭击受保护商船（首次命中）" if gov_part else "袭击商船（首次有效命中）"
		"loot":
			return "保护贸易执法：劫掠受保护商船货物" if gov_part else "袭击商船（劫掠货物）"
	return "保护贸易执法：击毁受保护商船" if gov_part else "袭击商船（击毁商船）"

func advance(s: UniverseState, d: Variant, tick: int) -> void:
	for cid in cases:
		var record: Dictionary = cases[cid]
		if record.status != &"active":
			continue
		if tick - int(record.last_event_tick) >= DISENGAGE_TICKS:
			close(s, d, int(cid), "连续脱战，案件结案", tick)

func close(s: UniverseState, d: Variant, case_id: int, reason: String = "", tick: int = -1) -> Dictionary:
	if not cases.has(case_id):
		return {"ok": false, "code": "unknown_case", "reason": "案件不存在"}
	var record: Dictionary = cases[case_id]
	if record.status == &"closed":
		return {"ok": true, "code": "already_closed", "reason": "案件已经结案", "case": record.duplicate(true)}
	_close(d, record, d.tick if tick < 0 else tick, reason if not reason.is_empty() else "依法结案")
	return {"ok": true, "code": "ok", "reason": String(record.close_reason), "case": record.duplicate(true)}

func _close(d: Variant, record: Dictionary, tick: int, reason: String, keep_pursuit: bool = false) -> void:
	if record.status == &"closed":
		return
	record.status = &"closed"
	record.closed_tick = tick
	record.close_reason = reason
	if keep_pursuit:
		# 目标被毁后追击许可继续到追缉期限（relations.expire 按 expire_tick 清理）；案件本身已结案不可再升级。
		record["pursuit_ended"] = false
		return
	# 脱战/依法结案后停止主动追击许可；长期关系损失（信誉与敌对态度）保留。
	var rule_id := int(record.get("self_defense_rule", 0))
	if rule_id > 0:
		d.relations.remove_rule(rule_id)
		record.self_defense_rule = 0
	var wanted_id := int(record.get("wanted_rule", 0))
	if wanted_id > 0:
		d.relations.remove_rule(wanted_id)
		record.wanted_rule = 0
	record["pursuit_ended"] = true

func find(case_id: int) -> Dictionary:
	return cases.get(case_id, {})

func for_attacker(attacker: StringName = &"", status: String = "") -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for cid in cases:
		var record: Dictionary = cases[cid]
		if not attacker.is_empty() and record.attacker != attacker:
			continue
		if not status.is_empty() and String(record.status) != status:
			continue
		rows.append(record)
	return rows

func snapshot() -> Dictionary:
	return {"cases": cases.duplicate(true), "next_id": next_id, "receipts": receipts.duplicate(true)}

func restore(data: Dictionary) -> bool:
	if not data is Dictionary or not data.get("cases", null) is Dictionary or not data.get("next_id", null) is int \
			or not data.get("receipts", null) is Dictionary:
		return false
	if int(data.next_id) < 1:
		return false
	var loaded := {}
	for key in data.cases:
		var row: Variant = data.cases[key]
		if not row is Dictionary or not row.get("id", null) is int or int(row.id) >= int(data.next_id):
			return false
		for field in ["attacker", "victim_org", "target", "well", "status", "opened_tick", "last_event_tick",
				"tier", "events", "observers", "snapshot", "victim_response", "government_response"]:
			if not row.has(field):
				return false
		if not row.attacker is StringName or not row.victim_org is StringName or not row.target is StringName \
				or not row.well is StringName or not row.events is Array or not row.observers is Dictionary \
				or not row.snapshot is Dictionary:
			return false
		loaded[int(row.id)] = row.duplicate(true)
	cases = loaded
	next_id = int(data.next_id)
	receipts = data.receipts.duplicate(true)
	return true
