class_name RpgPirates
extends RefCounted

## 流动海盗团：按区域池（可用船员、旧船、黑市资金、活跃上限、冷却）定期产生新团伙。
## 入档事件分招募 recruit / 外域入境 entry / 分裂 split，均记录来源与消耗；不随玩家进井生成，
## 不在观测井内或刚清剿的井/航线立即补齐；无可用来源时保持安全。清剿后的原团伙 ID 永不复用。
const REVIEW_TICKS := 720
const OUTFIT_TICKS := 360
const CLEAR_COOLDOWN_TICKS := 3600
const CREW_COST := 4
const HULL_COST := 1
const FUNDS_COST := 150
const BASE_HP := 175
const MAX_POOL_CREW := 12
const MAX_POOL_HULLS := 5
const MAX_POOL_FUNDS := 900
const POOLS := {
	&"shattered_rim": {"crew": 8, "hulls": 3, "funds": 420, "active_cap": 2, "border": true, "trade": 3},
	&"ember_gate": {"crew": 6, "hulls": 2, "funds": 320, "active_cap": 1, "border": true, "trade": 4},
	&"glass_shoal": {"crew": 5, "hulls": 2, "funds": 250, "active_cap": 1, "border": false, "trade": 2},
	&"silt_haven": {"crew": 4, "hulls": 1, "funds": 180, "active_cap": 1, "border": false, "trade": 1},
}

var pools: Dictionary = {}
var crews: Dictionary = {}
var next_crew: int = 1
var next_ship: int = 1
var next_review_tick: int = 0
var metrics: Dictionary = {"spawned": 0, "recruit": 0, "entry": 0, "split": 0, "skipped_no_source": 0,
	"skipped_observed": 0, "skipped_cooldown": 0, "cleared": 0, "raids": 0, "last_cleared_tick": -1,
	"outfit_ticks": OUTFIT_TICKS, "review_ticks": REVIEW_TICKS, "clear_cooldown_ticks": CLEAR_COOLDOWN_TICKS}
var skip_log: Array[Dictionary] = []

func setup(s: UniverseState, d: Variant) -> void:
	pools.clear()
	crews.clear()
	skip_log.clear()
	next_crew = 1
	next_ship = 1
	next_review_tick = REVIEW_TICKS
	metrics = {"spawned": 0, "recruit": 0, "entry": 0, "split": 0, "skipped_no_source": 0,
		"skipped_observed": 0, "skipped_cooldown": 0, "cleared": 0, "raids": 0, "last_cleared_tick": -1,
		"outfit_ticks": OUTFIT_TICKS, "review_ticks": REVIEW_TICKS, "clear_cooldown_ticks": CLEAR_COOLDOWN_TICKS}
	for well_id in POOLS:
		if s.get_well(well_id) == null:
			continue
		var seed: Dictionary = POOLS[well_id]
		pools[well_id] = {"well": well_id, "crew": int(seed.crew), "hulls": int(seed.hulls), "funds": int(seed.funds),
			"active_cap": int(seed.active_cap), "border": bool(seed.border), "trade": int(seed.trade),
			"cooldown_until": 0, "cleared_until": 0, "recent_gain": 0, "pressure": 0, "spawned": 0, "last_cleared_tick": -1}

func _active_count(pool_well: StringName) -> int:
	var total := 0
	for org_id in crews:
		var crew: Dictionary = crews[org_id]
		if crew.source == pool_well and not (crew.state in [&"defeated", &"disbanded"]):
			total += 1
	return total

func active_crews() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for org_id in crews:
		if not (crews[org_id].state in [&"defeated", &"disbanded"]):
			rows.append(crews[org_id])
	return rows

func _log_skip(tick: int, well: StringName, reason: String, code: String) -> void:
	skip_log.push_front({"tick": tick, "well": well, "code": code, "reason": reason})
	if skip_log.size() > 80:
		skip_log.pop_back()

func _observed(d: Variant, well: StringName) -> bool:
	for actor in d.observers:
		if d.observers[actor] == well:
			return true
	return false

## 显式触发一次建档（或由 advance 的复核 tick 自动调用）。event_type: auto / recruit / entry / split。
func register_crew(s: UniverseState, d: Variant, event_type: StringName = &"auto", well_id: StringName = &"") -> Dictionary:
	var tick: int = d.tick
	var skipped: Array[Dictionary] = []
	var best := {}
	var best_score := -1
	var order_keys: Array = pools.keys()
	order_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for key in order_keys:
		if not well_id.is_empty() and key != well_id:
			continue
		var pool: Dictionary = pools[key]
		if _observed(d, key):
			metrics.skipped_observed += 1
			skipped.append({"well": key, "code": "observed", "reason": "观测井内不凭空生成海盗"})
			_log_skip(tick, key, "观测井内不凭空生成海盗", "observed")
			continue
		if tick < int(pool.cleared_until) or tick < int(pool.cooldown_until):
			metrics.skipped_cooldown += 1
			skipped.append({"well": key, "code": "cooldown", "reason": "清剿/入档冷却中"})
			_log_skip(tick, key, "清剿/入档冷却中", "cooldown")
			continue
		if _active_count(key) >= int(pool.active_cap):
			skipped.append({"well": key, "code": "cap", "reason": "该区域活跃团伙已达上限"})
			continue
		# 评估三种来源，选分数最高的合法事件。
		var options: Array[Dictionary] = []
		if int(pool.crew) >= CREW_COST and int(pool.hulls) >= HULL_COST and int(pool.funds) >= FUNDS_COST:
			options.append({"event": &"recruit", "score": float(int(pool.crew) * 4 + int(pool.funds) / 20.0),
				"reason": "据点招募：船员 %d、旧船 %d、黑市资金 %d" % [int(pool.crew), int(pool.hulls), int(pool.funds)]})
		if bool(pool.border) and int(pool.crew) >= 2 and int(pool.hulls) >= 1 and int(pool.funds) >= 60:
			options.append({"event": &"entry", "score": float(int(pool.trade) * 18 + int(pool.funds) / 30.0 + int(pool.recent_gain) / 25.0),
				"reason": "外域入境：边界航路贸易流量 %d、黑市资金 %d、近期劫掠收益 %d" % [int(pool.trade), int(pool.funds), int(pool.recent_gain)]})
		for cid in crews:
			var parent: Dictionary = crews[cid]
			if parent.source == key and not (parent.state in [&"defeated", &"disbanded"]) and int(parent.strength) >= 2 \
					and int(pool.crew) >= 2 and int(pool.funds) >= 50:
				options.append({"event": &"split", "score": float(int(parent.strength) * 16 + int(parent.loot) * 3),
					"reason": "分裂：%s 兵力 %d、赃物 %d" % [String(parent.title), int(parent.strength), int(parent.loot)],
					"parent": cid})
		for option in options:
			if not event_type.is_empty() and event_type != &"auto" and option.event != event_type:
				continue
			if float(option.score) > best_score:
				best_score = float(option.score)
				best = option.duplicate()
				best["well"] = key
		if best.is_empty() and not options.is_empty():
			skipped.append({"well": key, "code": "type", "reason": "没有满足条件的指定事件类型"})
		elif best.is_empty():
			skipped.append({"well": key, "code": "no_source", "reason": "没有可用船员/旧船/资金/分裂来源"})
	if best.is_empty():
		metrics.skipped_no_source += 1
		_log_skip(tick, well_id, "无可用来源，保持安全", "no_source")
		return {"ok": false, "code": "no_source", "reason": "无可用来源，不生成海盗", "spawned": false, "skipped": skipped}
	return _create_crew(s, d, best, tick)

func _create_crew(s: UniverseState, d: Variant, pick: Dictionary, tick: int) -> Dictionary:
	var well: StringName = pick.well
	var event: StringName = pick.event
	var pool: Dictionary = pools[well]
	var org_id := StringName("pirate_%d" % next_crew)
	next_crew += 1
	var title := "流动海盗团 %d" % (next_crew - 1)
	var ship_count := 1
	var take_crew := CREW_COST
	var take_hulls := HULL_COST
	var take_funds := FUNDS_COST
	if event == &"entry":
		take_crew = 2
		take_hulls = 1
		take_funds = 60
	elif event == &"split":
		take_crew = 2
		take_hulls = 1
		take_funds = 50
		var parent: Dictionary = crews.get(pick.parent, {})
		if not parent.is_empty():
			parent.strength = maxi(1, int(parent.strength) - 1)
			var share := int(floor(float(parent.loot) * 0.5))
			parent.loot = maxi(0, int(parent.loot) - share)
			title = String(parent.title) + "·分裂队"
			pick["parent_share"] = share
	pool.crew = maxi(0, int(pool.crew) - take_crew)
	pool.hulls = maxi(0, int(pool.hulls) - take_hulls)
	pool.funds = maxi(0, int(pool.funds) - take_funds)
	pool.spawned = int(pool.spawned) + 1
	pool.recent_gain = 0
	var ships: Array = []
	for i in ship_count:
		var sid := StringName("pirate_ship_%d" % next_ship)
		next_ship += 1
		ships.append(sid)
		d.register_ship(s, sid, {"org": org_id, "name": "%s 海盗艇 %d" % [title, i + 1], "class": &"fighter",
			"armed": true, "hp": BASE_HP, "max_hp": BASE_HP, "well": well, "station": &"", "state": &"station",
			"supply_cost": 20})
	var record := {"tick": tick, "event": event, "well": well, "source": "%s 区域池" % String(well),
		"reason": String(pick.get("reason", "")), "score": float(pick.get("score", 0.0)), "crew_cost": take_crew,
		"hull_cost": take_hulls, "funds_cost": take_funds, "parent": pick.get("parent", &""),
		"parent_share": int(pick.get("parent_share", 0)), "org": org_id, "ships": ships.duplicate()}
	var crew := {"id": org_id, "org": org_id, "title": title, "source": well, "well": well,
		"state": &"outfitting", "outfit_until": tick + OUTFIT_TICKS, "ships": ships, "strength": ship_count,
		"loot": int(pick.get("parent_share", 0)), "created_tick": tick, "event": event, "record": [record],
		"last_seen_tick": tick, "origin_record": record.duplicate(true)}
	crews[org_id] = crew
	# 组织登记：活跃、可劫掠商船，但与受保护的具名犯罪组织双向互不攻击（硬禁令）。
	d.register_org_meta(s, org_id, {"kind": &"pirate", "title": title, "superior": &"", "office": "头目",
		"commander": &"", "status": &"active", "version": 1, "budget": int(pool.funds), "stronghold": well,
		"reinforcement": &"plunder", "home_well": well, "home_station": &"", "founded_tick": tick, "protected": false})
	d.relations.set_plunder(org_id, true, [&"merchant"])
	for cid in d.orgs:
		if cid != org_id and d.orgs[cid].get("kind", &"") == &"criminal" and bool(d.orgs[cid].get("protected", true)) \
				and d.orgs[cid].get("status", &"active") != &"collapsed":
			d.relations.add_non_aggression(org_id, cid, &"", -1, -1, "pirate_criminal_pact")
	pool.cooldown_until = tick + OUTFIT_TICKS
	metrics.spawned = int(metrics.spawned) + 1
	metrics[String(event)] = int(metrics.get(String(event), 0)) + 1
	return {"ok": true, "code": "ok", "spawned": true, "org_id": org_id, "event": event, "well": well,
		"title": title, "ships": ships.duplicate(), "record": record.duplicate(true)}

func note_gain(d: Variant, attacker: StringName, qty: int, tick: int) -> void:
	if not crews.has(attacker):
		return
	var crew: Dictionary = crews[attacker]
	if crew.state in [&"defeated", &"disbanded"]:
		return
	crew.loot = int(crew.loot) + maxi(0, qty) * 10
	crew.state = &"raiding"
	crew.last_seen_tick = tick
	metrics.raids = int(metrics.raids) + 1
	if pools.has(crew.source):
		pools[crew.source].recent_gain = int(pools[crew.source].recent_gain) + maxi(0, qty)

func advance(s: UniverseState, d: Variant, tick: int) -> void:
	for org_id in crews:
		var crew: Dictionary = crews[org_id]
		if crew.state == &"outfitting" and tick >= int(crew.outfit_until):
			crew.state = &"patrolling"
			var org: Dictionary = d.orgs.get(org_id, {})
			if not org.is_empty():
				org["note"] = "整备完成，开始沿航路活动"
	if next_review_tick <= 0:
		next_review_tick = int(metrics.review_ticks)
	if tick < next_review_tick:
		return
	while next_review_tick <= tick:
		next_review_tick += int(metrics.review_ticks)
	# 区域池自然恢复：贸易流量高、治安压力大的区域恢复更快；被清剿后进入冷却。
	for well_id in pools:
		var pool: Dictionary = pools[well_id]
		if tick < int(pool.cleared_until) or tick < int(pool.cooldown_until):
			continue
		var traffic := 0
		for ship: ConvoyState in s.economy.fleet.ships.values():
			if ship.well == well_id:
				traffic += 1
		pool.trade = clampi(1 + traffic * 2, 1, 9)
		pool.crew = mini(MAX_POOL_CREW, int(pool.crew) + (1 if int(pool.trade) >= 3 else 0))
		pool.hulls = mini(MAX_POOL_HULLS, int(pool.hulls) + (1 if tick % (int(metrics.review_ticks) * 8) < int(metrics.review_ticks) else 0))
		pool.funds = mini(MAX_POOL_FUNDS, int(pool.funds) + 25)
	# 每个复核 tick 最多一次自动建档；没有满足条件的来源就保持安全。
	register_crew(s, d, &"auto", &"")

func note_route_cleared(s: UniverseState, d: Variant, well_id: StringName, tick: int = -1) -> void:
	if not pools.has(well_id):
		return
	var now: int = d.tick if tick < 0 else tick
	var until := now + int(metrics.clear_cooldown_ticks)
	pools[well_id].cleared_until = maxi(int(pools[well_id].cleared_until), until)
	_log_skip(now, well_id, "航线刚被清剿，冷却至 tick %d" % until, "route_cleared")

## 清剿：原团伙永久失能，ID 不复用；区域池记录冷却，不额外刷船补员。
func record_cleared(s: UniverseState, d: Variant, org_id: StringName, killer: StringName = &"", tick: int = -1) -> Dictionary:
	if not crews.has(org_id):
		return {"ok": false, "code": "unknown_crew", "reason": "未知海盗团伙"}
	var now: int = d.tick if tick < 0 else tick
	var crew: Dictionary = crews[org_id]
	if crew.state in [&"defeated", &"disbanded"]:
		return {"ok": true, "code": "already_cleared", "reason": "该团伙已被清剿", "org_id": org_id}
	crew.state = &"defeated"
	crew.last_seen_tick = now
	crew.record.push_front({"tick": now, "event": "cleared", "killer": killer, "well": crew.well})
	var pool: Dictionary = pools.get(crew.source, {})
	if not pool.is_empty():
		pool.cooldown_until = maxi(int(pool.cooldown_until), now + int(metrics.clear_cooldown_ticks))
		pool.cleared_until = maxi(int(pool.cleared_until), now + int(metrics.clear_cooldown_ticks))
		pool.recent_gain = 0
		pool.last_cleared_tick = now
	metrics.cleared = int(metrics.cleared) + 1
	metrics.last_cleared_tick = now
	for sid in crew.ships:
		if d.ships.has(sid):
			d.ships[sid].state = &"lost"
			d.ships[sid].hp = 0
			d.ships[sid].order_id = 0
	d.mark_org_status(org_id, &"defeated", now)
	d.orders.cancel_for_org(s, d, org_id, now, "海盗团伙被清剿")
	return {"ok": true, "code": "ok", "org_id": org_id, "cleared_tick": now, "cooldown_until": now + int(metrics.clear_cooldown_ticks)}

func pool_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for well_id in pools:
		var row: Dictionary = (pools[well_id] as Dictionary).duplicate(true)
		row["active"] = _active_count(well_id)
		rows.append(row)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a.well) < String(b.well))
	return rows

func crew_rows(active_only: bool = false) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for org_id in crews:
		var crew: Dictionary = crews[org_id]
		if active_only and crew.state in [&"defeated", &"disbanded"]:
			continue
		rows.append(crew.duplicate(true))
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.created_tick) > int(b.created_tick) if a.created_tick != b.created_tick else String(a.org) < String(b.org))
	return rows

func snapshot() -> Dictionary:
	return {"pools": pools.duplicate(true), "crews": crews.duplicate(true), "next_crew": next_crew,
		"next_ship": next_ship, "next_review_tick": next_review_tick, "metrics": metrics.duplicate(true),
		"skip_log": skip_log.duplicate(true)}

func restore(data: Dictionary) -> bool:
	if not data is Dictionary or not data.get("pools", null) is Dictionary or not data.get("crews", null) is Dictionary:
		return false
	if not data.get("next_crew", null) is int or not data.get("next_ship", null) is int \
			or not data.get("next_review_tick", null) is int or not data.get("metrics", null) is Dictionary \
			or not data.get("skip_log", null) is Array:
		return false
	if int(data.next_crew) < 1 or int(data.next_ship) < 1:
		return false
	pools = data.pools.duplicate(true)
	crews = data.crews.duplicate(true)
	next_crew = int(data.next_crew)
	next_ship = int(data.next_ship)
	next_review_tick = int(data.next_review_tick)
	metrics = data.metrics.duplicate(true)
	var loaded_skip: Array[Dictionary] = []
	for row: Variant in (data.skip_log as Array):
		if not row is Dictionary:
			return false
		loaded_skip.append((row as Dictionary).duplicate(true))
	skip_log = loaded_skip
	return true
