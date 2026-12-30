class_name RpgCriminalOrgs
extends RefCounted

## 具名犯罪组织：active → weakened → collapsed。覆灭三条件同时满足：
## 1) 全部犯罪据点被占/关闭；2) 全部补员渠道被切断；3) 剩余可作战编队全部失能或投降。
## 外派/跃迁/受雇资产按可战计；在修/在建仅当确实能恢复战力（will_restore、funded、基地有效、未过处置期限）才阻止终局。
## 覆灭提交前在同一世界版本复查；事务撤销未执行军令/招募/建造/旧授权，处理投降舰与战利品，并保留不可复用的历史 ID。
const ACTIVE := &"active"
const WEAKENED := &"weakened"
const COLLAPSED := &"collapsed"
const SQUAD_CAPABLE := [&"ready", &"deployed", &"transit"]
const SQUAD_WORK := [&"repairing", &"building"]
const SQUAD_DEAD := [&"surrendered", &"disabled", &"destroyed", &"cancelled", &"lost"]
const WORK_GRACE_TICKS := 600
const WORK_COST := 100
const RECRUIT_COST := 60
const MAX_HISTORY := 160

var orgs: Dictionary = {}
var collapse_log: Array[Dictionary] = []
var history: Array[Dictionary] = []

func _log(tick: int, org_id: StringName, event: String, note: String, extra: Dictionary = {}) -> void:
	var row := {"tick": tick, "org": org_id, "event": event, "note": note}
	row.merge(extra, true)
	history.push_front(row)
	if history.size() > MAX_HISTORY:
		history.pop_back()

func setup(s: UniverseState, d: Variant) -> void:
	orgs.clear()
	collapse_log.clear()
	history.clear()
	register(s, d, {
		"id": &"crimson_chain", "title": "赤链会", "funds": 420, "home_well": &"shattered_rim", "protected": true,
		"strongholds": [
			{"id": &"red_anchor", "title": "赤锚坞", "well": &"shattered_rim"},
			{"id": &"glass_cache", "title": "玻璃浅滩暗库", "well": &"glass_shoal"},
		],
		"channels": [
			{"id": &"dock_recruits", "kind": &"recruit", "title": "黑市招募"},
			{"id": &"smuggler_run", "kind": &"supply", "title": "走私补给线"},
		],
		"squads": [
			{"id": &"chain_first", "title": "赤链一队", "state": &"ready", "ships": [
				{"id": &"chain_a", "well": &"shattered_rim", "hp": 140}, {"id": &"chain_b", "well": &"shattered_rim", "hp": 140}]},
			{"id": &"chain_second", "title": "赤链二队", "state": &"deployed", "ships": [
				{"id": &"chain_c", "well": &"shattered_rim", "hp": 140}]},
			{"id": &"chain_third", "title": "赤链三队（船坞维修）", "state": &"repairing", "ships": [
				{"id": &"chain_d", "well": &"shattered_rim", "hp": 60}],
				"work": {"kind": &"repair", "funded": true, "facility_ok": true, "will_restore": true, "base": &"red_anchor", "grace_until": -1}},
		],
		"assets": [],
	})

## 登记具名犯罪组织。重复 ID 返回失败；新组织与全部活跃海盗团双向写入硬性互不攻击协定。
func register(s: UniverseState, d: Variant, data: Dictionary) -> Dictionary:
	var org_id := StringName(data.get("id", &""))
	if org_id.is_empty() or orgs.has(org_id):
		return {"ok": false, "code": "bad_org", "reason": "犯罪组织 ID 无效或已存在"}
	var tick: int = d.tick
	var protected_flag := bool(data.get("protected", true))
	var org := {
		"id": org_id, "org": org_id, "title": String(data.get("title", String(org_id))), "kind": &"criminal",
		"status": ACTIVE, "version": int(data.get("version", 1)), "protected": protected_flag,
		"funds": int(data.get("funds", 300)), "home_well": StringName(data.get("home_well", &"")),
		"strongholds": {}, "channels": {}, "squads": {}, "assets": {}, "created_tick": tick,
		"collapsed_tick": -1, "collapse_record": {}, "last_basis": {},
	}
	for row in _rows(data.get("strongholds", [])):
		var sid := StringName(row.get("id", &""))
		if sid.is_empty():
			continue
		org.strongholds[sid] = {"id": sid, "title": String(row.get("title", String(sid))),
			"well": StringName(row.get("well", &"")), "status": StringName(row.get("status", &"open")), "capability": 1}
	for row in _rows(data.get("channels", [])):
		var cid := StringName(row.get("id", &""))
		if cid.is_empty():
			continue
		org.channels[cid] = {"id": cid, "title": String(row.get("title", String(cid))),
			"kind": StringName(row.get("kind", &"supply")), "status": StringName(row.get("status", &"open"))}
	var ship_serial := 1
	for row in _rows(data.get("squads", [])):
		var qid := StringName(row.get("id", &""))
		if qid.is_empty():
			continue
		var ships: Array = []
		for item in row.get("ships", []):
			if item is Dictionary:
				var ship_id := StringName(item.get("id", &""))
				if ship_id.is_empty():
					ship_id = StringName("%s_ship_%d" % [String(qid), ship_serial])
					ship_serial += 1
				ships.append(ship_id)
				if not d.ships.has(ship_id):
					var hp := int(item.get("hp", 140))
					d.register_ship(s, ship_id, {"org": org_id, "name": "%s 舰 %d" % [String(org.title), ships.size()],
						"class": &"fighter", "armed": true, "hp": hp, "max_hp": 140,
						"well": StringName(item.get("well", data.get("home_well", &""))), "station": &"", "state": &"station"})
			else:
				ships.append(StringName(item))
		var state := StringName(row.get("state", &"ready"))
		var squad := {"id": qid, "org": org_id, "title": String(row.get("title", String(qid))), "ships": ships,
			"state": state, "work": {}, "last_known_well": StringName(row.get("well", data.get("home_well", &"")))}
		if row.get("work", null) is Dictionary:
			squad.work = _normalize_work(row.work, &"")
		elif state in SQUAD_WORK:
			squad.work = _normalize_work({}, &"")
		org.squads[qid] = squad
	for row in _rows(data.get("assets", [])):
		var aid := StringName(row.get("id", &""))
		if aid.is_empty():
			continue
		org.assets[aid] = {"id": aid, "title": String(row.get("title", String(aid))), "kind": StringName(row.get("kind", &"warship")),
			"combat_capable": bool(row.get("combat_capable", true)), "state": StringName(row.get("state", &"active")),
			"until_tick": int(row.get("until_tick", -1)), "well": StringName(row.get("well", &""))}
	orgs[org_id] = org
	d.register_org_meta(s, org_id, {"kind": &"criminal", "title": String(org.title), "superior": &"",
		"office": "首脑", "commander": StringName(data.get("commander", &"")), "status": ACTIVE,
		"version": int(org.version), "budget": int(org.funds), "stronghold": _first_stronghold(org),
		"reinforcement": &"criminal", "home_well": org.home_well, "home_station": &"", "founded_tick": tick,
		"protected": protected_flag})
	if protected_flag:
		for other in d.orgs.keys():
			if other != org_id and d.orgs[other].get("kind", &"") == &"pirate":
				d.relations.add_non_aggression(org_id, other, &"", -1, -1, "pirate_criminal_pact")
	return {"ok": true, "code": "ok", "reason": "已登记犯罪组织", "org": org.duplicate(true)}

static func _rows(value: Variant) -> Array:
	if value is Array:
		return value
	if value is Dictionary:
		var result: Array = []
		for key in value:
			if value[key] is Dictionary:
				var row: Dictionary = (value[key] as Dictionary).duplicate()
				if not row.has("id"):
					row["id"] = key
				result.append(row)
		return result
	return []

static func _first_stronghold(org: Dictionary) -> StringName:
	for sid in org.strongholds:
		if not (org.strongholds[sid].status in [&"disabled", &"closed", &"occupied"]):
			return StringName(sid)
	return &""

static func _normalize_work(source: Dictionary, base: StringName) -> Dictionary:
	return {"kind": StringName(source.get("kind", &"repair")), "funded": bool(source.get("funded", true)),
		"facility_ok": bool(source.get("facility_ok", true)), "will_restore": bool(source.get("will_restore", true)),
		"base": StringName(source.get("base", base)), "grace_until": int(source.get("grace_until", -1))}

func _work_active(sq: Dictionary, tick: int, org: Dictionary) -> bool:
	if not (sq.state in SQUAD_WORK):
		return false
	var work: Dictionary = sq.work
	if work.is_empty() or not bool(work.get("will_restore", false)):
		return false
	if not bool(work.get("funded", false)) or not bool(work.get("facility_ok", false)):
		return false
	var base: StringName = work.get("base", &"")
	if not base.is_empty():
		var hold: Dictionary = org.strongholds.get(base, {})
		if hold.is_empty() or hold.status in [&"disabled", &"closed", &"occupied"]:
			work["facility_ok"] = false
			return false
	var grace := int(work.get("grace_until", -1))
	if grace >= 0 and tick > grace:
		return false
	return true

func _squad_capable(sq: Dictionary) -> bool:
	return (sq.state in SQUAD_CAPABLE) and not (sq.ships as Array).is_empty()

func _asset_blocking(asset: Dictionary, tick: int) -> bool:
	if not bool(asset.get("combat_capable", false)) or asset.get("state", &"active") != &"active":
		return false
	var until := int(asset.get("until_tick", -1))
	return until < 0 or tick < until

## 核验覆灭条件；每次据点/渠道/编队/资产/资金变化后由 _after_change 调用，提交前复查版本。
func check(s: UniverseState, d: Variant, org_id: StringName, tick: int = -1, auto_commit: bool = true,
		expected_version: int = -1, cause: String = "") -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	var now: int = d.tick if tick < 0 else tick
	if org.status == COLLAPSED:
		return {"ok": true, "ready": true, "collapsed": true, "status": COLLAPSED, "org_id": org_id,
			"version": int(org.version), "blocking": [], "conditions": {"strongholds_closed": true, "channels_cut": true, "squads_incapable": true},
			"reason": "组织已经覆灭"}
	var strongholds_open: Array = []
	for sid in org.strongholds:
		if not (org.strongholds[sid].status in [&"disabled", &"closed", &"occupied"]):
			strongholds_open.append(sid)
	var channels_open: Array = []
	for cid in org.channels:
		if org.channels[cid].status != &"cut":
			channels_open.append(cid)
	var blocking: Array = []
	var work_pending: Array = []
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		if _squad_capable(sq):
			blocking.append({"type": "squad", "id": qid, "state": sq.state})
		elif sq.state in SQUAD_WORK:
			if _work_active(sq, now, org):
				blocking.append({"type": "work", "id": qid, "state": sq.state})
			else:
				work_pending.append(qid)
	for aid in org.assets:
		if _asset_blocking(org.assets[aid], now):
			blocking.append({"type": "asset", "id": aid, "state": org.assets[aid].state})
	var strongholds_closed := strongholds_open.is_empty()
	var channels_cut := channels_open.is_empty()
	var squads_incapable := blocking.is_empty()
	var ready := strongholds_closed and channels_cut and squads_incapable
	var any_met := strongholds_closed or channels_cut or squads_incapable
	var basis := {
		"tick": now, "strongholds_closed": strongholds_closed, "channels_cut": channels_cut,
		"squads_incapable": squads_incapable, "strongholds_open": strongholds_open,
		"channels_open": channels_open, "blocking": blocking.duplicate(true), "work_pending": work_pending,
		"funds": int(org.funds), "version": int(org.version),
	}
	org.last_basis = basis
	var why := ""
	if not strongholds_closed:
		why = "仍有 %d 处犯罪据点未关闭" % strongholds_open.size()
	elif not channels_cut:
		why = "仍有 %d 条补员渠道未切断" % channels_open.size()
	elif not squads_incapable:
		why = "仍有 %d 项可战编队/在修在建/受雇资产阻止终局" % blocking.size()
	var result := {"ok": true, "ready": ready, "collapsed": false, "org_id": org_id, "status": org.status,
		"version": int(org.version), "blocking": blocking.duplicate(true), "work_pending": work_pending,
		"conditions": {"strongholds_closed": strongholds_closed, "channels_cut": channels_cut, "squads_incapable": squads_incapable},
		"strongholds_open": strongholds_open, "channels_open": channels_open, "reason": why}
	if ready and auto_commit:
		if expected_version >= 0 and int(org.version) != expected_version:
			# 终局提交前复查：版本已变化，放弃本次提交并重算。
			return check(s, d, org_id, now, false)
		var committed := commit_collapse(s, d, org, now, {"cause": cause, "automatic": true})
		return {"ok": bool(committed.ok), "ready": true, "collapsed": bool(committed.ok), "org_id": org_id,
			"status": org.status, "version": int(org.version), "blocking": [], "work_pending": work_pending,
			"conditions": result.conditions, "reason": String(committed.get("reason", "")), "record": committed.get("record", {})}
	if not ready:
		var next_status := WEAKENED if any_met else ACTIVE
		if org.status != next_status:
			org.status = next_status
			d.mark_org_status(org_id, next_status, now)
			_log(now, org_id, "status", "组织状态变为 " + String(next_status) + "：" + why)
		result.status = org.status
	return result

func _after_change(s: UniverseState, d: Variant, org: Dictionary, tick: int, cause: String) -> Dictionary:
	# 资金/基地变化后：给失去支撑的在修/在建订单设置限期处置，再核验终局。
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		if not (sq.state in SQUAD_WORK) or sq.work.is_empty():
			continue
		var work: Dictionary = sq.work
		if not bool(work.get("facility_ok", true)) or not bool(work.get("funded", true)):
			if int(work.get("grace_until", -1)) < 0:
				work["grace_until"] = tick + WORK_GRACE_TICKS
				_log(tick, org.id, "work_grace", "%s 失去资金/基地，限期 %d tick 内处置" % [String(sq.title), WORK_GRACE_TICKS])
	return check(s, d, StringName(org.id), tick, true, -1, cause)

func disable_stronghold(s: UniverseState, d: Variant, org_id: StringName, stronghold_id: StringName, by: StringName = &"",
		tick: int = -1, status: StringName = &"disabled") -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	if not org.strongholds.has(stronghold_id):
		return {"ok": false, "code": "unknown_stronghold", "reason": "未知犯罪据点"}
	if not (status in [&"disabled", &"closed", &"occupied"]):
		return {"ok": false, "code": "bad_status", "reason": "据点处置状态无效"}
	var now: int = d.tick if tick < 0 else tick
	var hold: Dictionary = org.strongholds[stronghold_id]
	if hold.status in [&"disabled", &"closed", &"occupied"]:
		return {"ok": false, "code": "already_closed", "reason": "据点已经关闭"}
	hold.status = status
	hold.capability = 0
	hold["closed_tick"] = now
	hold["closed_by"] = by
	_log(now, org_id, "stronghold", "%s 被%s：%s" % [String(hold.title), "占领" if status == &"occupied" else "关闭", String(by)])
	var checked := _after_change(s, d, org, now, "stronghold:" + String(stronghold_id))
	return {"ok": true, "code": "ok", "reason": "据点已" + ("占领" if status == &"occupied" else "关闭"),
		"org_id": org_id, "stronghold": stronghold_id, "check": checked}

func cut_channel(s: UniverseState, d: Variant, org_id: StringName, channel_id: StringName, by: StringName = &"", tick: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	if not org.channels.has(channel_id):
		return {"ok": false, "code": "unknown_channel", "reason": "未知补员渠道"}
	var now: int = d.tick if tick < 0 else tick
	var channel: Dictionary = org.channels[channel_id]
	if channel.status == &"cut":
		return {"ok": false, "code": "already_cut", "reason": "渠道已经切断"}
	channel.status = &"cut"
	channel["cut_tick"] = now
	channel["cut_by"] = by
	_log(now, org_id, "channel", "%s 已切断（%s）" % [String(channel.title), String(by)])
	var checked := _after_change(s, d, org, now, "channel:" + String(channel_id))
	return {"ok": true, "code": "ok", "reason": "补员渠道已切断", "org_id": org_id, "channel": channel_id, "check": checked}

func set_squad_state(s: UniverseState, d: Variant, org_id: StringName, squad_id: StringName, state: StringName,
		data: Dictionary = {}, tick: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	if not org.squads.has(squad_id):
		return {"ok": false, "code": "unknown_squad", "reason": "未知编队"}
	var valid := [&"ready", &"deployed", &"transit", &"repairing", &"building", &"surrendered", &"disabled", &"destroyed", &"cancelled"]
	if not valid.has(state):
		return {"ok": false, "code": "bad_state", "reason": "编队状态无效"}
	var now: int = d.tick if tick < 0 else tick
	var sq: Dictionary = org.squads[squad_id]
	sq.state = state
	if state in SQUAD_WORK:
		var work_data: Dictionary = data.get("work", data) if data.get("work", data) is Dictionary else {}
		sq.work = _normalize_work(work_data, _first_stronghold(org))
	else:
		sq.work = {}
	if data.has("last_known_well"):
		sq.last_known_well = StringName(data.last_known_well)
	for sid in sq.ships:
		if not d.ships.has(sid):
			continue
		var ship: Dictionary = d.ships[sid]
		match state:
			&"surrendered": ship.state = &"surrender"
			&"disabled": ship.state = &"disabled"
			&"destroyed", &"lost": ship.state = &"lost"; ship.hp = 0
			&"cancelled": ship.state = &"disabled"
	_log(now, org_id, "squad", "%s 状态：" % String(sq.title) + String(state))
	var checked := _after_change(s, d, org, now, "squad:" + String(squad_id) + ":" + String(state))
	return {"ok": true, "code": "ok", "reason": "编队状态已更新", "org_id": org_id, "squad": squad_id, "state": state, "check": checked}

func set_org_funds(s: UniverseState, d: Variant, org_id: StringName, funds: int, tick: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if funds < 0:
		return {"ok": false, "code": "bad_funds", "reason": "资金不能为负"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	var now: int = d.tick if tick < 0 else tick
	org.funds = funds
	d.orgs[org_id]["budget"] = funds
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		if sq.state in SQUAD_WORK and not sq.work.is_empty():
			sq.work["funded"] = funds >= WORK_COST
	_log(now, org_id, "funds", "资金调整为 %d Cr" % funds)
	var checked := _after_change(s, d, org, now, "funds")
	return {"ok": true, "code": "ok", "reason": "资金已更新", "org_id": org_id, "funds": funds, "check": checked}

func set_asset(s: UniverseState, d: Variant, org_id: StringName, asset_id: StringName, state: StringName,
		data: Dictionary = {}, tick: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	if not org.assets.has(asset_id):
		return {"ok": false, "code": "unknown_asset", "reason": "未知资产"}
	var now: int = d.tick if tick < 0 else tick
	var asset: Dictionary = org.assets[asset_id]
	asset.state = state
	for key in ["combat_capable", "until_tick", "kind", "title"]:
		if data.has(key):
			asset[key] = data[key]
	_log(now, org_id, "asset", "%s 状态：%s" % [String(asset.title), String(state)])
	var checked := _after_change(s, d, org, now, "asset:" + String(asset_id))
	return {"ok": true, "code": "ok", "reason": "资产状态已更新", "check": checked}

func advance(s: UniverseState, d: Variant, tick: int) -> void:
	for org_id in orgs:
		var org: Dictionary = orgs[org_id]
		if org.status == COLLAPSED:
			continue
		var changed := false
		for aid in org.assets:
			var asset: Dictionary = org.assets[aid]
			var until := int(asset.get("until_tick", -1))
			if asset.state == &"active" and until >= 0 and tick >= until:
				asset.state = &"expired"
				changed = true
				_log(tick, org_id, "asset_expired", "%s 到期" % String(asset.title))
		for qid in org.squads:
			var sq: Dictionary = org.squads[qid]
			if not (sq.state in SQUAD_WORK) or sq.work.is_empty():
				continue
			var work: Dictionary = sq.work
			var unsupported := not bool(work.get("funded", true)) or not bool(work.get("facility_ok", true))
			if not unsupported and not bool(work.get("facility_ok", false)):
				unsupported = true
			var grace := int(work.get("grace_until", -1))
			if unsupported and grace < 0:
				# 失去资金/基地支撑的维修建造订单限期处置，到期自动取消。
				work["grace_until"] = tick + WORK_GRACE_TICKS
				grace = int(work.grace_until)
				_log(tick, org_id, "work_grace", "%s 失去资金/基地，限期 %d tick 内处置" % [String(sq.title), WORK_GRACE_TICKS])
			if unsupported and grace >= 0 and tick > grace:
				sq.state = &"cancelled"
				sq.work = {}
				changed = true
				_log(tick, org_id, "work_cancelled", "%s 的%s订单逾期未处置，已取消" % [String(sq.title), String(work.get("kind", &"repair"))])
		var before: StringName = org.status
		var checked := check(s, d, org_id, tick, true, -1, "advance")
		if bool(checked.get("collapsed", false)):
			continue
		if changed and org.status == before:
			_log(tick, org_id, "review", "周期核验：未满足覆灭条件")

## 旧招募事件：组织已覆灭或版本过期即拒绝（旧队列/重放不得复活组织或补员）。
func apply_recruit_event(s: UniverseState, d: Variant, org_id: StringName, expected_version: int, tick: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "collapsed", "reason": "组织已经覆灭，拒绝旧招募事件"}
	if expected_version != int(org.version):
		return {"ok": false, "code": "stale_version", "reason": "组织版本已变更，拒绝过期招募事件"}
	var now: int = d.tick if tick < 0 else tick
	for cid in org.channels:
		if org.channels[cid].status == &"open" and org.channels[cid].kind == &"recruit":
			if int(org.funds) < RECRUIT_COST:
				return {"ok": false, "code": "no_funds", "reason": "资金不足，无法招募"}
			if _first_stronghold(org).is_empty():
				return {"ok": false, "code": "no_base", "reason": "无可用据点，无法招募"}
			org.funds = int(org.funds) - RECRUIT_COST
			d.orgs[org_id]["budget"] = int(org.funds)
			var qid := StringName("%s_recruit_%d" % [String(org_id), int(org.created_tick) + (org.squads as Dictionary).size() + 1])
			var ship_id := StringName("%s_ship_r%d" % [String(org_id), (org.squads as Dictionary).size() + 1])
			var home := _first_stronghold(org)
			d.register_ship(s, ship_id, {"org": org_id, "name": "%s 新募舰" % String(org.title), "class": &"fighter",
				"armed": true, "hp": 140, "max_hp": 140, "well": StringName(org.strongholds[home].well), "station": &"", "state": &"station"})
			org.squads[qid] = {"id": qid, "org": org_id, "title": "新募编队", "ships": [ship_id], "state": &"ready",
				"work": {}, "last_known_well": StringName(org.strongholds[home].well)}
			_log(now, org_id, "recruit", "招募新编队（依据版本 %d）" % expected_version)
			return {"ok": true, "code": "ok", "reason": "招募成功", "squad_id": qid, "ship_id": ship_id}
	return {"ok": false, "code": "no_channel", "reason": "没有开放的招募渠道"}

## 手动触发覆灭（仍须三条件满足并复查版本）。options: {captor, loot, announce}
func collapse(s: UniverseState, d: Variant, actor: StringName, org_id: StringName, options: Dictionary = {},
		tick: int = -1, expected_version: int = -1) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知犯罪组织"}
	if org.status == COLLAPSED:
		return {"ok": false, "code": "org_collapsed", "reason": "组织已经覆灭"}
	var now: int = d.tick if tick < 0 else tick
	var checked := check(s, d, org_id, now, false)
	if not bool(checked.get("ready", false)):
		return {"ok": false, "code": "not_ready", "reason": "覆灭条件未同时满足：" + String(checked.get("reason", "")),
			"blocking": checked.get("blocking", []), "conditions": checked.get("conditions", {})}
	if expected_version >= 0 and int(org.version) != expected_version:
		return {"ok": false, "code": "stale_version", "reason": "组织版本已变更，请重新核验"}
	var opts := options.duplicate()
	if actor != &"" and not opts.has("actor"):
		opts["actor"] = actor
	var committed := commit_collapse(s, d, org, now, opts)
	return committed

func commit_collapse(s: UniverseState, d: Variant, org: Dictionary, tick: int, options: Dictionary) -> Dictionary:
	var org_id := StringName(org.id)
	# 提交前复查：版本与三条件必须仍成立。
	var recheck := check(s, d, org_id, tick, false)
	if not bool(recheck.get("ready", false)):
		return {"ok": false, "code": "not_ready", "reason": "复查未通过：" + String(recheck.get("reason", ""))}
	var version_before := int(org.version)
	var actor := StringName(options.get("actor", options.get("captor", &"")))
	var captor := StringName(options.get("captor", actor))
	var squads_before: Array = []
	var ships_before: Array = []
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		squads_before.append({"id": qid, "state": sq.state, "ships": (sq.ships as Array).duplicate()})
		for sid in sq.ships:
			ships_before.append(sid)
	var cancelled_orders: Array = d.orders.cancel_for_org(s, d, org_id, tick, "组织覆灭，军令作废")
	# 未执行的招募/建造与旧授权全部撤销；投降舰、幸存者与战利品登记。
	var cancelled_work: Array = []
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		if sq.state in SQUAD_WORK or sq.state == &"ready" or sq.state == &"deployed" or sq.state == &"transit":
			var was_work: bool = sq.state in SQUAD_WORK
			sq.state = &"surrendered"
			sq.work = {}
			if was_work:
				cancelled_work.append(qid)
			for sid in sq.ships:
				if d.ships.has(sid) and not (d.ships[sid].state in [&"lost", &"destroyed"]):
					d.ships[sid].state = &"surrender"
					d.ships[sid].order_id = 0
	for aid in org.assets:
		org.assets[aid].state = &"expired"
	for cid in d.contracts:
		if d.contracts[cid].get("org", &"") == org_id:
			d.contracts[cid]["active"] = false
	# 撤销该组织相关授权/关系（保留长期信誉损失与 pacts 中其他方）。
	for rid in d.relations.rules.keys():
		var rule: Dictionary = d.relations.rules[rid]
		if rule.a == org_id or rule.b == org_id:
			d.relations.remove_rule(int(rid))
	d.relations.set_plunder(org_id, false)
	org.status = COLLAPSED
	org.collapsed_tick = tick
	org.version = version_before + 1
	var loot := int(options.get("loot", maxi(0, int(org.funds))))
	org.funds = 0
	var survivors := 0
	for qid in org.squads:
		if org.squads[qid].state in [&"surrendered"]:
			survivors += 1
	var record := {
		"org": org_id, "title": String(org.title), "tick": tick, "actor": actor, "captor": captor,
		"version_before": version_before, "version": int(org.version),
		"basis": (recheck.get("conditions", {}) as Dictionary).duplicate(true),
		"strongholds": _stronghold_rows(org), "channels": _channel_rows(org), "squads": squads_before,
		"assets": _asset_rows(org), "cancelled_orders": cancelled_orders, "cancelled_work": cancelled_work,
		"ships": ships_before, "surrendered_squads": survivors, "survivors": survivors * 2,
		"loot": loot, "funds_seized": loot, "note": "覆灭事务完成：历史 ID 保留且不可复用，旧队列按版本拒绝执行",
	}
	org.collapse_record = record
	collapse_log.push_front(record.duplicate(true))
	_log(tick, org_id, "collapsed", "组织覆灭：%s" % String(org.title), {"captor": captor, "loot": loot})
	d.mark_org_status(org_id, COLLAPSED, tick)
	d.orgs[org_id]["version"] = int(org.version)
	d.orgs[org_id]["budget"] = 0
	d.orgs[org_id]["note"] = "已覆灭（tick %d）" % tick
	return {"ok": true, "code": "collapsed", "reason": "组织已覆灭", "org_id": org_id, "record": record.duplicate(true),
		"cancelled_orders": cancelled_orders, "cancelled_work": cancelled_work, "version": int(org.version)}

static func _stronghold_rows(org: Dictionary) -> Array:
	var rows: Array = []
	for sid in org.strongholds:
		var hold: Dictionary = org.strongholds[sid]
		rows.append({"id": sid, "title": hold.title, "well": hold.well, "status": hold.status, "capability": int(hold.capability)})
	return rows

static func _channel_rows(org: Dictionary) -> Array:
	var rows: Array = []
	for cid in org.channels:
		var channel: Dictionary = org.channels[cid]
		rows.append({"id": cid, "title": channel.title, "kind": channel.kind, "status": channel.status})
	return rows

static func _asset_rows(org: Dictionary) -> Array:
	var rows: Array = []
	for aid in org.assets:
		var asset: Dictionary = org.assets[aid]
		rows.append({"id": aid, "title": asset.title, "kind": asset.kind, "state": asset.state,
			"combat_capable": bool(asset.combat_capable), "until_tick": int(asset.until_tick)})
	return rows

## 情报视图：残余据点、最后已知舰队、覆灭依据。未掌握的位置不泄露坐标（显示“未知”）。
func info(s: UniverseState, d: Variant, org_id: StringName, viewer: StringName = &"player", reveal: bool = false) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {})
	if org.is_empty():
		return {}
	var can_see: bool = reveal or d.orgs.get(org_id, {}).get("commander", &"") == viewer or viewer == &"isa"
	var strongholds: Array = []
	for row in _stronghold_rows(org):
		strongholds.append(row)
	var fleets: Array = []
	for qid in org.squads:
		var sq: Dictionary = org.squads[qid]
		var known: bool = can_see or org.status != COLLAPSED
		var well: StringName = StringName(sq.get("last_known_well", org.home_well))
		fleets.append({"id": qid, "title": sq.title, "state": sq.state, "ships": (sq.ships as Array).size(),
			"well": well if known else &"", "well_label": (s.get_well(well).display_name if s.get_well(well) != null else String(well)) if known else "未知",
			"known": known})
	var check := check(s, d, org_id, d.tick, false)
	var record: Dictionary = org.collapse_record
	var public_record := {}
	if not record.is_empty():
		public_record = {"tick": int(record.tick), "actor": record.actor, "captor": record.captor,
			"basis": record.basis, "survivors": int(record.survivors), "loot": int(record.loot),
			"surrendered_squads": int(record.surrendered_squads), "cancelled_orders": record.cancelled_orders}
	return {"org": org_id, "title": String(org.title), "status": org.status, "version": int(org.version),
		"protected": bool(org.protected), "funds": int(org.funds) if (can_see or org.status != COLLAPSED) else 0,
		"strongholds": strongholds, "channels": _channel_rows(org), "fleets": fleets, "assets": _asset_rows(org),
		"collapse_basis": check.get("conditions", {}), "blocking": check.get("blocking", []),
		"remaining_strongholds": check.get("strongholds_open", []), "remaining_channels": check.get("channels_open", []),
		"collapse_record": public_record, "collapse_log_size": collapse_log.size()}

func org_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for org_id in orgs:
		rows.append(orgs[org_id])
	return rows

func snapshot() -> Dictionary:
	return {"orgs": orgs.duplicate(true), "collapse_log": collapse_log.duplicate(true), "history": history.duplicate(true)}

func restore(s: UniverseState, d: Variant, data: Dictionary) -> bool:
	if not data is Dictionary or not data.get("orgs", null) is Dictionary or not data.get("collapse_log", null) is Array \
			or not data.get("history", null) is Array:
		return false
	var loaded := {}
	for key in data.orgs:
		var row: Variant = data.orgs[key]
		if not row is Dictionary:
			return false
		for field in ["id", "title", "status", "version", "funds", "strongholds", "channels", "squads", "assets"]:
			if not row.has(field):
				return false
		if not row.id is StringName or not row.title is String or not row.status is StringName \
				or not row.version is int or not row.funds is int or not row.strongholds is Dictionary \
				or not row.channels is Dictionary or not row.squads is Dictionary or not row.assets is Dictionary:
			return false
		if not (row.status in [ACTIVE, WEAKENED, COLLAPSED]):
			return false
		loaded[row.id] = row.duplicate(true)
	orgs = loaded
	var loaded_collapse: Array[Dictionary] = []
	for row: Variant in (data.collapse_log as Array):
		if not row is Dictionary:
			return false
		loaded_collapse.append((row as Dictionary).duplicate(true))
	collapse_log = loaded_collapse
	var loaded_history: Array[Dictionary] = []
	for row: Variant in (data.history as Array):
		if not row is Dictionary:
			return false
		loaded_history.append((row as Dictionary).duplicate(true))
	history = loaded_history
	# 恢复犯罪组织在 defense.orgs 的登记；已随快照恢复的元数据原样保留，只校正与组织状态相关字段。
	for org_id in orgs:
		var org: Dictionary = orgs[org_id]
		var existing: Dictionary = d.orgs.get(org_id, {})
		var meta: Dictionary = existing.duplicate(true)
		if meta.is_empty():
			meta = {"id": org_id, "kind": &"criminal", "title": String(org.title), "superior": &"", "office": "首脑",
				"commander": &"", "stronghold": _first_stronghold(org), "reinforcement": &"criminal",
				"home_well": StringName(org.get("home_well", &"")), "home_station": &"", "founded_tick": int(org.get("created_tick", 0)),
				"protected": bool(org.get("protected", true)), "note": ""}
		meta["kind"] = &"criminal"
		meta["title"] = String(org.title)
		meta["status"] = StringName(org.status)
		meta["version"] = int(org.version)
		meta["budget"] = int(org.funds)
		d.orgs[org_id] = meta
	return true
