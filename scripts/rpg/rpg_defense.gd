class_name RpgDefense
extends RefCounted

## 第 3～5 章防务入口：组织与军令、政府驻防、关系与交战规则、袭商案件、流动海盗与具名犯罪组织生命周期。
## 共享生命周期：setup(s) / advance(s, tick 绝对 60Hz 整数步) / snapshot() / restore(s, data) -> bool。
## 不持有 UniverseState 引用；协调方在 UniverseState 注入 defense（过渡/测试用 s.set_meta("defense", d)）。
const RelationTable := preload("res://scripts/rpg/defense/relation_table.gd")
const ShipLoadoutsScript := preload("res://scripts/rpg/defense/ship_loadouts.gd")
const Orders := preload("res://scripts/rpg/defense/orders.gd")
const Garrison := preload("res://scripts/rpg/defense/garrison.gd")
const AttackCases := preload("res://scripts/rpg/defense/attack_cases.gd")
const Pirates := preload("res://scripts/rpg/defense/pirates.gd")
const CriminalOrgs := preload("res://scripts/rpg/defense/criminals.gd")
const ORG_HOMES := {
	&"qiming_guard": [&"qiming_hub", &"qiming_station"],
	&"shield_escort": [&"qiming_hub", &"qiming_station"],
	&"iron_guard": [&"red_iron_belt", &"red_iron_station"],
	&"freeport_guard": [&"shattered_rim", &"shattered_outpost"],
	&"independent_wing": [&"shattered_rim", &"shattered_outpost"],
}
const DEFAULT_SHIPS_PER_ORG := 3
const DEFAULT_SHIP_HP := 120
const DEFAULT_SHIP_SUPPLY := 25
const SNAPSHOT_KEYS := ["tick", "serial", "orgs", "ships", "squads", "contracts", "observers",
	"relations", "orders", "garrison", "attacks", "pirates", "criminals"]

var relations: RelationTable = RelationTable.new()
var orders: Orders = Orders.new()
var garrison: Garrison = Garrison.new()
var attacks: AttackCases = AttackCases.new()
var pirates: Pirates = Pirates.new()
var criminals: CriminalOrgs = CriminalOrgs.new()
## org_id -> {id, kind, title, superior, office, commander, status, version, budget, stronghold, reinforcement,
##            home_well, home_station, founded_tick, note, protected}
var orgs: Dictionary = {}
var ships: Dictionary = {}
var squads: Dictionary = {}
var contracts: Dictionary = {}
## actor -> well_id（观测者所在井；该井内不凭空生成海盗）。
var observers: Dictionary = {}
var tick: int = 0
var serial: int = 1
## 仅以弱引用记住最近一次 setup/restore 注入的世界状态，用于路线耗时查询；不构成引用环。
var _state_ref: WeakRef

func _state() -> UniverseState:
	return _state_ref.get_ref() as UniverseState if _state_ref != null else null

static func of(s: UniverseState) -> RpgDefense:
	return OrganizationAccess.defense_of(s) as RpgDefense

# ---------------------------------------------------------------------------
# 政策读取（协调方注入 s.trade_policy；测试/过渡期用 meta 注入桩）

static func _policy_book(s: UniverseState) -> Variant:
	if s == null:
		return null
	# 权威字段优先；但测试/过渡期显式注入的 meta 桩（无 is_bound_to 的轻量对象）优先于字段，便于隔离验证。
	var field_book: Variant = s.get("trade_policy")
	var meta_book: Variant = s.get_meta("trade_policy") if s.has_meta("trade_policy") else null
	if meta_book != null and not meta_book.has_method("is_bound_to"):
		return meta_book
	if field_book != null:
		return field_book
	return meta_book

static func policy_protects(s: UniverseState, well_id: StringName) -> bool:
	var book: Variant = _policy_book(s)
	if book == null or not book.has_method("protects"):
		return false
	return bool(book.protects(well_id))

static func policy_version(s: UniverseState, well_id: StringName) -> int:
	var book: Variant = _policy_book(s)
	if book == null:
		return 0
	if book.has_method("effective_source"):
		var row: Variant = book.effective_source(well_id, &"protect_trade")
		if row is Dictionary:
			return int(row.get("version", 0))
	if book.has_method("version"):
		return int(book.version(well_id))
	return 0

func policy_snapshot(s: UniverseState, well_id: StringName) -> Dictionary:
	return {"well": well_id, "protected": policy_protects(s, well_id), "version": policy_version(s, well_id),
		"connected": _policy_book(s) != null}

# ---------------------------------------------------------------------------
# 生命周期

func setup(s: UniverseState) -> void:
	_state_ref = weakref(s)
	tick = 0
	serial = 1
	orgs.clear()
	ships.clear()
	squads.clear()
	contracts.clear()
	observers.clear()
	relations = RelationTable.new()
	orders = Orders.new()
	garrison = Garrison.new()
	attacks = AttackCases.new()
	pirates = Pirates.new()
	criminals = CriminalOrgs.new()
	# 接管既有五个军事组织：按上级区分政府军/企业军/独立部队，保留原 ID、长官与职位。
	for id: StringName in s.military:
		var unit: MilitaryOrganization = s.military[id]
		var kind: StringName = MilitaryOrganization.KIND_INDEPENDENT
		var reinforcement: StringName = &"self"
		if s.governance.governments.has(unit.superior):
			kind = MilitaryOrganization.KIND_GOVERNMENT
			reinforcement = &"government"
		elif s.equity.companies.has(unit.superior):
			kind = MilitaryOrganization.KIND_COMPANY
			reinforcement = &"contract"
		var homes: Array = ORG_HOMES.get(id, [&"qiming_hub", &"qiming_station"])
		var home_well: StringName = homes[0] if s.get_well(homes[0]) != null else &""
		var home_station: StringName = homes[1] if not home_well.is_empty() and s.station_in(home_well, homes[1]) != null else &""
		unit.kind = kind
		unit.status = MilitaryOrganization.STATUS_ACTIVE
		unit.version = 1
		unit.budget = 0
		unit.reinforcement = reinforcement
		unit.stronghold = home_station if not home_station.is_empty() else home_well
		unit.founded_tick = 0
		unit.note = ""
		orgs[id] = {"id": id, "kind": kind, "title": unit.title, "superior": unit.superior, "office": unit.office,
			"commander": unit.commander, "status": &"active", "version": 1, "budget": 0,
			"stronghold": unit.stronghold, "reinforcement": reinforcement, "home_well": home_well,
			"home_station": home_station, "founded_tick": 0, "note": "", "protected": false}
	# 默认配舰：每个组织 3 艘（A/B/C）停靠母港，开局可守站/护航/执行其他军令。
	for org_id in orgs:
		var org: Dictionary = orgs[org_id]
		for i in DEFAULT_SHIPS_PER_ORG:
			var suffix: String = ["a", "b", "c"][i]
			var sid := StringName("%s_%s" % [String(org_id), suffix])
			register_ship(s, sid, {"org": org_id, "name": "%s %s" % [String(org.title), String(suffix).to_upper()],
				"class": &"patrol", "armed": true, "hp": DEFAULT_SHIP_HP, "max_hp": DEFAULT_SHIP_HP,
				"well": org.home_well, "station": org.home_station, "state": &"station" if not StringName(org.home_station).is_empty() else &"space"})
	orders._garrison_ref = garrison
	garrison.setup(s, self)
	pirates.setup(s, self)
	criminals.setup(s, self)
	# 政府默认常驻防务：委托首支直属部队的前 min_ships 艘在站舰执行守站（系统军令，开局即在岗）。
	for station_id in garrison.requirements:
		var req: Dictionary = garrison.requirements[station_id]
		var delegate: StringName = req.get("delegate", &"")
		if delegate.is_empty() or not orgs.has(delegate):
			continue
		var guards: Array = []
		for sid in org_ships(delegate):
			var ship: Dictionary = ships[sid]
			if Garrison._capable(ship) and ship.well == req.well and ship.station == req.station and int(ship.order_id) == 0:
				guards.append(sid)
			if guards.size() >= int(req.min_ships):
				break
		if guards.is_empty():
			continue
		var result := orders.issue(s, self, &"system", delegate, {"kind": &"guard", "well": req.well, "station": station_id, "ships": guards},
			{"system": true, "title": "常驻守站"})
		if bool(result.get("ok", false)):
			orders.orders[int(result.order_id)]["system"] = true

func advance(s: UniverseState, new_tick: int) -> void:
	if new_tick <= tick:
		return
	tick = new_tick
	relations.expire(tick)
	orders.advance(s, self, tick)
	attacks.advance(s, self, tick)
	pirates.advance(s, self, tick)
	criminals.advance(s, self, tick)

func _next_serial() -> int:
	serial += 1
	return serial - 1

# ---------------------------------------------------------------------------
# 组织与舰船登记

func has_actor(key: StringName) -> bool:
	return orgs.has(key) and orgs[key].get("kind", &"") in [&"pirate", &"criminal"]

func is_actor_key(key: StringName) -> bool:
	return has_actor(key)

func is_org_collapsed(s: UniverseState, org_id: StringName) -> bool:
	if criminals.orgs.has(org_id) and criminals.orgs[org_id].status == CriminalOrgs.COLLAPSED:
		return true
	if not orgs.has(org_id):
		return false
	var status: StringName = orgs[org_id].get("status", &"active")
	if status == &"collapsed":
		return true
	if pirates.crews.has(org_id) and pirates.crews[org_id].state in [&"defeated", &"disbanded"]:
		return true
	return false

static func _kind_of_state(s: UniverseState, actor: StringName) -> String:
	if s.governance.governments.has(actor):
		return "government"
	if s.military.has(actor):
		return "military"
	if s.equity.companies.has(actor):
		return "company"
	if s.people.has(String(actor)):
		return "person"
	return "other"

## 登记/合并组织元数据，并同步到 state.military 的 MilitaryOrganization（若存在）。
func register_org_meta(s: UniverseState, org_id: StringName, data: Dictionary) -> Dictionary:
	var org: Dictionary = orgs.get(org_id, {}).duplicate(true)
	if org.is_empty():
		var kind_text := _kind_of_state(s, org_id)
		var kind: StringName = &"independent"
		var superior: StringName = &""
		var title := OrganizationAccess.title(s, org_id)
		var office := ""
		var commander: StringName = &""
		var reinforcement: StringName = &"self"
		if s.military.has(org_id):
			var unit: MilitaryOrganization = s.military[org_id]
			superior = unit.superior
			office = unit.office
			commander = unit.commander
			kind = MilitaryOrganization.KIND_GOVERNMENT if s.governance.governments.has(superior) \
				else MilitaryOrganization.KIND_COMPANY if s.equity.companies.has(superior) else MilitaryOrganization.KIND_INDEPENDENT
			reinforcement = &"government" if kind == MilitaryOrganization.KIND_GOVERNMENT else (&"contract" if kind == MilitaryOrganization.KIND_COMPANY else &"self")
		elif kind_text == "government":
			kind = &"government"
			reinforcement = &"government"
			var gov: GovernmentState = s.governance.governments[org_id]
			office = "政府首脑"
			commander = gov.leader
			if not gov.capital.is_empty():
				var well := s.get_well(gov.capital)
				if well != null:
					title = well.display_name + "政府"
		elif kind_text == "company":
			kind = &"company"
			reinforcement = &"contract"
		var home_well := StringName(orgs.get(org_id, {}).get("home_well", &""))
		if home_well.is_empty():
			for well: GravityWellDef in s.wells.values():
				if s.market_for(well.primary_station_id) != null and s.market_for(well.primary_station_id).company_id == org_id:
					home_well = well.well_id
					break
		var home_station := &""
		if not home_well.is_empty():
			var w := s.get_well(home_well)
			if w != null:
				home_station = w.primary_station_id
		org = {"id": org_id, "kind": kind, "title": title, "superior": superior, "office": office,
			"commander": commander, "status": &"active", "version": 1, "budget": 0, "stronghold": home_station if not home_station.is_empty() else home_well,
			"reinforcement": reinforcement, "home_well": home_well, "home_station": home_station,
			"founded_tick": tick, "note": "", "protected": false}
	for key in data:
		if key in ["id", "status", "version"]:
			continue
		org[key] = data[key]
	orgs[org_id] = org
	_apply_org_to_military(s, org_id)
	return org

func _apply_org_to_military(s: UniverseState, org_id: StringName) -> void:
	if s == null or not s.military.has(org_id) or not orgs.has(org_id):
		return
	var unit: MilitaryOrganization = s.military[org_id]
	var org: Dictionary = orgs[org_id]
	unit.kind = StringName(org.get("kind", unit.kind))
	unit.status = StringName(org.get("status", unit.status))
	unit.version = int(org.get("version", unit.version))
	unit.budget = int(org.get("budget", unit.budget))
	unit.stronghold = StringName(org.get("stronghold", unit.stronghold))
	unit.reinforcement = StringName(org.get("reinforcement", unit.reinforcement))
	unit.founded_tick = int(org.get("founded_tick", unit.founded_tick))
	unit.note = String(org.get("note", unit.note))

func _apply_org_fields_to_military(s: UniverseState) -> void:
	for org_id in orgs:
		_apply_org_to_military(s, StringName(org_id))

func mark_org_status(org_id: StringName, status: StringName, now: int = -1) -> void:
	if not orgs.has(org_id):
		return
	orgs[org_id]["status"] = status
	orgs[org_id]["updated_tick"] = tick if now < 0 else now

func org(org_id: StringName) -> Dictionary:
	return orgs.get(org_id, {})

## 站点被世界拆除（动态退役/损毁）时调用：丢弃该站的常驻驻防需求，避免快照引用不存在的站。
func on_station_removed(_s: UniverseState, station_id: StringName) -> void:
	if garrison != null and garrison.requirements.has(station_id):
		garrison.requirements.erase(station_id)


func register_ship(s: UniverseState, ship_id: StringName, data: Dictionary) -> Dictionary:
	if s != null:
		_state_ref = weakref(s)
	if ships.has(ship_id):
		return ships[ship_id]
	var org_id := StringName(data.get("org", &""))
	if not org_id.is_empty() and not orgs.has(org_id):
		register_org_meta(s, org_id, {})
	var meta: Dictionary = orgs.get(org_id, {})
	var well_id := StringName(data.get("well", meta.get("home_well", &"")))
	var station := StringName(data.get("station", &""))
	var hp := int(data.get("hp", DEFAULT_SHIP_HP))
	var ship_class := StringName(data.get("class", &"fighter"))
	var record := {
		"id": ship_id, "org": org_id, "name": String(data.get("name", String(ship_id))),
		"class": ship_class, "armed": bool(data.get("armed", true)),
		"hp": hp, "max_hp": int(data.get("max_hp", maxi(hp, DEFAULT_SHIP_HP))), "state": StringName(data.get("state", &"station")),
		"well": well_id, "station": station, "order_id": 0, "squad": StringName(data.get("squad", &"")),
		"supply_cost": int(data.get("supply_cost", DEFAULT_SHIP_SUPPLY)), "route": [],
		"dest_well": &"", "dest_station": &"", "eta_tick": -1, "crew": int(data.get("crew", 1)),
		# 明确初始舰型装配的持久绑定；缺省按组织类型/舰种归一化，不把具体 ShipLoadout 写进防务记录。
		"loadout_id": ShipLoadoutsScript.normalize_id(data.get("loadout_id", &""), meta.get("kind", &""), ship_class),
	}
	ships[ship_id] = record
	return record

func ship(ship_id: StringName) -> Dictionary:
	return ships.get(ship_id, {})

## 归一化并返回某舰的持久舰型装配绑定；旧记录/外部直接改写的行在首次读取时补写 loadout_id。
func ensure_ship_loadout(ship_id: StringName) -> StringName:
	if not ships.has(ship_id):
		return &""
	var vessel: Dictionary = ships[ship_id]
	var org_id := StringName(vessel.get("org", &""))
	var org_kind: Variant = orgs.get(org_id, {}).get("kind", &"") if orgs.has(org_id) else &""
	var loadout_id: StringName = ShipLoadoutsScript.normalize_id(vessel.get("loadout_id", &""), org_kind, vessel.get("class", &""))
	vessel["loadout_id"] = loadout_id
	return loadout_id

func set_squad(s: UniverseState, squad_id: StringName, data: Dictionary) -> Dictionary:
	var org_id := StringName(data.get("org", &""))
	var ship_ids: Array = []
	if data.get("ships", []) is Array:
		for sid in data.ships:
			var value := StringName(sid)
			if ships.has(value):
				ship_ids.append(value)
				ships[value].squad = squad_id
	var meta: Dictionary = orgs.get(org_id, {})
	var record := {
		"id": squad_id, "org": org_id, "name": String(data.get("name", String(squad_id))),
		"ships": ship_ids, "leader": StringName(data.get("leader", ship_ids[0] if not ship_ids.is_empty() else &"")),
		"home_well": StringName(data.get("home_well", meta.get("home_well", &""))),
		"home_station": StringName(data.get("home_station", meta.get("home_station", &""))),
		"rally_well": StringName(data.get("rally_well", meta.get("home_well", &""))),
		"rally_station": StringName(data.get("rally_station", meta.get("home_station", &""))),
	}
	squads[squad_id] = record
	return record

func squad(squad_id: StringName) -> Dictionary:
	return squads.get(squad_id, {})

## 舰船状态反馈（战场/离屏模拟结算后调用）：disabled / lost / surrender / station / space / repair / transit。
func set_ship_state(s: UniverseState, ship_id: StringName, state: StringName, data: Dictionary = {}) -> Dictionary:
	if not ships.has(ship_id):
		return {"ok": false, "code": "unknown_ship", "reason": "未知舰船"}
	var valid := [&"docked", &"station", &"space", &"transit", &"repair", &"disabled", &"lost", &"surrender", &"destroyed"]
	if not valid.has(state):
		return {"ok": false, "code": "bad_state", "reason": "舰船状态无效"}
	var ship: Dictionary = ships[ship_id]
	for key in ["hp", "max_hp", "well", "station", "armed", "fuel", "shield"]:
		if data.has(key):
			ship[key] = data[key]
	ship.hp = clampi(int(ship.hp), 0, int(ship.max_hp))
	ship.state = state
	if state in [&"station", &"docked", &"space", &"repair", &"disabled", &"surrender", &"lost", &"destroyed"]:
		if state != &"transit":
			ship.dest_well = &""
			ship.dest_station = &""
			ship.eta_tick = -1
			ship.route = []
	orders.notify_ship_state(s, self, ship_id, state, tick)
	return {"ok": true, "code": "ok", "reason": "", "ship": ship.duplicate(true)}

func org_ships(org_id: StringName) -> Array:
	var ids: Array = []
	for sid in ships:
		if ships[sid].org == org_id:
			ids.append(sid)
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return ids

func free_ships(s: UniverseState, org_id: StringName) -> Array:
	var result: Array = []
	for sid in org_ships(org_id):
		var ship: Dictionary = ships[sid]
		if not Garrison._capable(ship) or int(ship.order_id) != 0:
			continue
		if garrison.guarding_station(self, sid, tick) != &"":
			continue
		result.append(sid)
	return result

func has_armed_ship_of(org_id: StringName) -> bool:
	for sid in ships:
		if ships[sid].org == org_id and bool(ships[sid].armed) and int(ships[sid].hp) > 0:
			return true
	return false

func set_observer(s: UniverseState, actor: StringName, well_id: StringName) -> void:
	if well_id.is_empty() or s.get_well(well_id) == null:
		observers.erase(actor)
	else:
		observers[actor] = well_id

func clear_observer(s: UniverseState, actor: StringName) -> void:
	observers.erase(actor)

# ---------------------------------------------------------------------------
# 主体归并、继承与关系查询

## 舰船/商船 → 所属组织或责任主体；人物/组织原样返回。
func belligerent_of(s: UniverseState, actor: StringName) -> StringName:
	if ships.has(actor):
		var org_id: StringName = ships[actor].get("org", &"")
		if not org_id.is_empty():
			return org_id
	if s.economy.fleet.ships.has(actor):
		var convoy: ConvoyState = s.economy.fleet.ships[actor] as ConvoyState
		if convoy != null and not convoy.company.is_empty():
			return convoy.company
	return actor

func attacker_org_of(s: UniverseState, actor: StringName) -> StringName:
	if orgs.has(actor):
		return actor
	if s.military.has(actor) or s.equity.companies.has(actor) or s.governance.governments.has(actor):
		return actor
	if ships.has(actor):
		return StringName(ships[actor].get("org", &""))
	return &""

## 组织沿上级继承：[actor, superior, ..., 控制主体]；企业按 >50% 表决权归并到控股政府/企业。
func lineage(s: UniverseState, actor: StringName) -> Array:
	var chain: Array = []
	var current := actor
	for _i in 10:
		if current.is_empty() or chain.has(current):
			break
		chain.append(current)
		if s.military.has(current):
			var superior: StringName = s.military[current].superior
			if not superior.is_empty():
				current = superior
				continue
			break
		if orgs.has(current):
			var parent: StringName = orgs[current].get("superior", &"")
			if not parent.is_empty():
				current = parent
				continue
			break
		if s.equity.companies.has(current):
			var owners: Dictionary = s.equity.owners.get(current, {})
			var best_holder := &""
			var best_units := 0.0
			for holder in owners:
				if StringName(holder) == &"float":
					continue
				var units := float(owners[holder])
				if units > best_units:
					best_units = units
					best_holder = StringName(holder)
			if not best_holder.is_empty() and best_units > EquityGraph.TOTAL / 2.0 and best_holder != current \
					and (s.governance.governments.has(best_holder) or s.equity.companies.has(best_holder) or orgs.has(best_holder)):
				current = best_holder
				continue
		break
	return chain if not chain.is_empty() else [actor]

func target_class_of(s: UniverseState, actor: StringName) -> String:
	if s.military.has(actor):
		return "military"
	if orgs.has(actor) and not s.governance.governments.has(actor):
		match StringName(orgs[actor].get("kind", &"")):
			&"criminal": return "criminal"
			&"pirate": return "pirate"
			&"government": return "government"
			&"company": return "merchant"
			&"independent": return "military"
	if s.governance.governments.has(actor):
		return "government"
	if s.equity.companies.has(actor):
		return "merchant"
	if s.people.has(String(actor)):
		return "person"
	if s.economy.fleet.ships.has(actor):
		return "merchant"
	return "other"

## 统一交战规则判定；actor/target 可为人物、组织或舰船/商船 ID。
func relation_check(s: UniverseState, action: String, actor: StringName, target: StringName, well_id: StringName,
		context: Dictionary = {}) -> Dictionary:
	var ctx := context.duplicate()
	if not ctx.has("target_class") or StringName(ctx.get("target_class", &"")).is_empty():
		ctx["target_class"] = StringName(target_class_of(s, belligerent_of(s, target)))
	var a := belligerent_of(s, actor)
	var t := belligerent_of(s, target)
	return relations.check(action, lineage(s, a), lineage(s, t), a, t, well_id, ctx, tick)

func can_protect(s: UniverseState, actor: StringName, target: StringName, well_id: StringName) -> bool:
	return bool(relation_check(s, "protect", actor, target, well_id).get("allowed", false))

func can_target(s: UniverseState, actor: StringName, target: StringName, well_id: StringName, context: Dictionary = {}) -> bool:
	return bool(relation_check(s, "target", actor, target, well_id, context).get("allowed", false))

func can_fire(s: UniverseState, actor: StringName, target: StringName, well_id: StringName, context: Dictionary = {}) -> bool:
	return bool(relation_check(s, "fire", actor, target, well_id, context).get("allowed", false))

func can_damage(s: UniverseState, actor: StringName, target: StringName, well_id: StringName, context: Dictionary = {}) -> bool:
	return bool(relation_check(s, "damage", actor, target, well_id, context).get("allowed", false))

func attack_decision(s: UniverseState, actor: StringName, target: StringName, well_id: StringName, context: Dictionary = {}) -> Dictionary:
	return relation_check(s, "attack", actor, target, well_id, context)

func set_truce(s: UniverseState, a: StringName, b: StringName, well_id: StringName = &"", expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.set_truce(a, b, well_id, expire_tick, version, source)

func declare_war(s: UniverseState, a: StringName, b: StringName, well_id: StringName = &"", classes: Array = [], expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.declare_war(a, b, well_id, classes, expire_tick, version, source)

func add_non_aggression(s: UniverseState, a: StringName, b: StringName, well_id: StringName = &"", expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.add_non_aggression(a, b, well_id, expire_tick, version, source)

func add_wanted(s: UniverseState, authority: StringName, offender: StringName, well_id: StringName = &"", classes: Array = [], expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.add_wanted(authority, offender, well_id, classes, expire_tick, version, source)

func add_self_defense(s: UniverseState, defender: StringName, attacker: StringName, well_id: StringName = &"", expire_tick: int = -1, classes: Array = [], version: int = -1, source: String = "") -> int:
	return relations.add_self_defense(defender, attacker, well_id, classes, expire_tick, version, source)

func authorize_escort(s: UniverseState, escort: StringName, protected_org: StringName, well_id: StringName = &"", expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.authorize_escort(escort, protected_org, well_id, expire_tick, version, source)

func set_plunder(s: UniverseState, org_id: StringName, enabled: bool = true, classes: Array = [&"merchant"]) -> void:
	relations.set_plunder(org_id, enabled, classes)

func set_story_protection(s: UniverseState, actor_id: StringName, is_protected: bool, reason: String = "") -> void:
	relations.set_story_protection(actor_id, is_protected, reason)

func set_attitude(s: UniverseState, a: StringName, b: StringName, attitude: StringName, well_id: StringName = &"", expire_tick: int = -1, version: int = -1, source: String = "") -> int:
	return relations.set_attitude(a, b, attitude, well_id, expire_tick, version, source)

func remove_relation(s: UniverseState, rule_id: int) -> bool:
	return relations.remove_rule(rule_id)

func attitude(s: UniverseState, a: StringName, b: StringName, well_id: StringName = &"", at_tick: int = -1) -> StringName:
	var when: int = tick if at_tick < 0 else at_tick
	var left := belligerent_of(s, a)
	var right := belligerent_of(s, b)
	return relations.attitude_raw(lineage(s, left), lineage(s, right), well_id, when)

func relation_revision() -> int:
	return relations.revision

func relations_summary(s: UniverseState) -> Array[Dictionary]:
	var rows := relations.summary()
	for row in rows:
		if row.get("a", &"") != &"":
			row["a_title"] = OrganizationAccess.title(s, StringName(row.a))
		if row.get("b", &"") != &"":
			row["b_title"] = OrganizationAccess.title(s, StringName(row.b))
	return rows

func legal_targets(s: UniverseState, org_id: StringName, well_id: StringName, target_class: StringName = &"") -> Array[Dictionary]:
	var seen := {}
	var candidates: Array = []
	for id in orgs:
		candidates.append(id)
	for id in s.military:
		candidates.append(id)
	for id in s.equity.companies:
		candidates.append(id)
	for id in s.governance.governments:
		candidates.append(id)
	var rows: Array[Dictionary] = []
	for id in candidates:
		if id == org_id or seen.has(id):
			continue
		seen[id] = true
		var cls := target_class if not target_class.is_empty() else StringName(target_class_of(s, id))
		var decision := relation_check(s, "attack", org_id, id, well_id, {"target_class": cls})
		if bool(decision.get("allowed", false)) and bool(decision.get("lawful", false)):
			rows.append({"id": id, "title": OrganizationAccess.title(s, id), "kind": target_class_of(s, id),
				"basis": String(decision.get("basis", "")), "reason": String(decision.get("reason", ""))})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a.title) < String(b.title))
	return rows

# ---------------------------------------------------------------------------
# 袭商案件与响应调度

func report_attack(s: UniverseState, event: Dictionary) -> Dictionary:
	return attacks.report(s, self, event)

func report_merchant_attack(s: UniverseState, event: Dictionary) -> Dictionary:
	return attacks.report(s, self, event)

func attack_case(case_id: int) -> Dictionary:
	return attacks.find(case_id)

func attack_cases_for(attacker: StringName = &"", status: String = "") -> Array[Dictionary]:
	return attacks.for_attacker(attacker, status)

func close_attack_case(s: UniverseState, case_id: int, reason: String = "") -> Dictionary:
	return attacks.close(s, self, case_id, reason)

func case_view(s: UniverseState, case_id: int, viewer: StringName = &"player") -> Dictionary:
	var record: Dictionary = attacks.find(case_id)
	if record.is_empty():
		return {}
	var view_data := record.duplicate(true)
	view_data["attacker_title"] = OrganizationAccess.title(s, StringName(record.attacker))
	view_data["victim_title"] = OrganizationAccess.title(s, StringName(record.victim_org))
	view_data["target_title"] = OrganizationAccess.title(s, StringName(record.target))
	view_data["well_name"] = s.get_well(StringName(record.well)).display_name if s.get_well(StringName(record.well)) != null else String(record.well)
	var gov: StringName = record.snapshot.get("government", &"")
	view_data["government_title"] = OrganizationAccess.title(s, gov) if not gov.is_empty() else "无有效政府"
	var rows: Array = []
	for observer in record.observers:
		rows.append({"observer": observer, "title": OrganizationAccess.title(s, StringName(observer)),
			"role": record.observers[observer].role, "rating": s.reputation.rating(StringName(observer), record.attacker),
			"deducted": int(record.observers[observer].get("deducted", 0)),
			"history": s.reputation.history_for(StringName(observer), record.attacker, 4)})
	view_data["reputation_rows"] = rows
	return view_data

## 搜索响应兵力：政府侧遵守最低驻防且只派空闲舰；船属组织侧优先空闲所属舰/受托部队。
func find_response_ships(s: UniverseState, side_id: StringName, well_id: StringName, as_government: bool, now: int) -> Array:
	var rows: Array = []
	for sid in ships:
		var vessel: Dictionary = ships[sid]
		if not Garrison._capable(vessel) or int(vessel.order_id) != 0:
			continue
		var chain := lineage(s, StringName(vessel.org))
		if as_government:
			if not chain.has(side_id):
				continue
			if not garrison.shortage_if_removed(s, self, [sid], now).is_empty():
				continue
		else:
			if StringName(vessel.org) != side_id and not chain.has(side_id):
				continue
			if not garrison.guarding_station(self, sid, now).is_empty():
				continue
		var from_well := StringName(vessel.get("well", &""))
		var travel := travel_ticks(from_well, StringName(vessel.get("station", &"")), well_id, &"")
		if travel < 0:
			continue
		var route := route_between(s, from_well, well_id)
		rows.append({"ship": vessel, "eta_ticks": travel, "hops": maxi(0, route.size() - 1)})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.eta_ticks) != int(b.eta_ticks):
			return int(a.eta_ticks) < int(b.eta_ticks)
		return String(a.ship.id) < String(b.ship.id))
	return rows

## 把反击/执法落实为系统进攻军令（不瞬移；按实际航程与交战许可推进）。
func dispatch_intercept(s: UniverseState, side_id: StringName, ship_ids: Array, attacker: StringName, well_id: StringName,
		now: int, source: String = "") -> Dictionary:
	if ship_ids.is_empty():
		return {"ok": false, "reason": "没有可派出的舰船"}
	for sid in ship_ids:
		if not ships.has(sid):
			return {"ok": false, "reason": "响应舰不存在：" + String(sid)}
	var org_id := StringName(ships[ship_ids[0]].get("org", &""))
	if org_id.is_empty():
		return {"ok": false, "reason": "响应舰无所属组织"}
	if not orgs.has(org_id):
		register_org_meta(s, org_id, {})
	var target_org := attacker_org_of(s, attacker)
	if target_org.is_empty():
		target_org = attacker
	var result := orders.issue(s, self, &"system", org_id, {"kind": &"attack", "well": well_id, "ships": ship_ids,
		"target_org": target_org, "duration_ticks": Orders.PURSUIT_LIMIT_TICKS, "on_fail": "abort",
		"pursuit_limit_ticks": Orders.PURSUIT_LIMIT_TICKS},
		{"system": true, "title": ("保护贸易执法" if source.begins_with("attack_case") and target_org != side_id else "自卫反击")})
	if not bool(result.get("ok", false)):
		return {"ok": false, "reason": String(result.get("reason", "响应军令未能下达")), "code": String(result.get("code", ""))}
	return {"ok": true, "order_id": int(result.order_id), "eta_tick": int(result.get("eta_tick", -1))}

func note_raid_gain(attacker: StringName, qty: int, now: int) -> void:
	pirates.note_gain(self, attacker, qty, now)

# ---------------------------------------------------------------------------
# 军令接口

func preview_order(s: UniverseState, actor: StringName, org_id: StringName, segments: Variant, options: Dictionary = {}) -> Dictionary:
	return orders.preview(s, self, actor, org_id, segments, options)

func issue_order(s: UniverseState, actor: StringName, org_id: StringName, segments: Variant, options: Dictionary = {}) -> Dictionary:
	return orders.issue(s, self, actor, org_id, segments, options)

func append_segment(s: UniverseState, actor: StringName, order_id: int, spec: Dictionary, options: Dictionary = {}) -> Dictionary:
	return orders.append(s, self, actor, order_id, spec, options)

func reorder_segment(s: UniverseState, actor: StringName, order_id: int, from_index: int, to_index: int) -> Dictionary:
	return orders.reorder(s, self, actor, order_id, from_index, to_index)

func replace_segment(s: UniverseState, actor: StringName, order_id: int, index: int, spec: Dictionary, options: Dictionary = {}) -> Dictionary:
	return orders.replace(s, self, actor, order_id, index, spec, options)

func withdraw_order(s: UniverseState, actor: StringName, order_id: int, options: Dictionary = {}) -> Dictionary:
	return orders.withdraw(s, self, actor, order_id, options)

## 权限检查和执行按相同优先级解析单段与批量参数。
static func edit_segments(op: StringName, data: Dictionary) -> Array:
	var raw: Variant = data.get("segment", data.get("segments")) if op == &"replace" else data.get("segments", data.get("segment"))
	return raw if raw is Array else [raw]

## 单机和权威会话共用编辑入口；批量追加由军令簿一次校验、按段提交。
func edit_order(s: UniverseState, actor: StringName, op: StringName, order_id: int,
		data: Dictionary, options: Dictionary) -> Dictionary:
	match op:
		&"append":
			return orders.append(s, self, actor, order_id, edit_segments(op, data), options)
		&"replace":
			var rows := edit_segments(op, data)
			if rows.is_empty() or not rows[0] is Dictionary or not data.get("index") is int:
				return {"ok": false, "code": "bad_payload", "reason": "替换需要有效的任务段和索引"}
			return replace_segment(s, actor, order_id, data.index, rows[0], options)
		&"reorder":
			if not data.get("from_index") is int or not data.get("to_index") is int:
				return {"ok": false, "code": "bad_payload", "reason": "重排需要有效的任务段索引"}
			return reorder_segment(s, actor, order_id, data.from_index, data.to_index)
		&"withdraw":
			return withdraw_order(s, actor, order_id, options)
	return {"ok": false, "code": "unsupported_edit", "reason": "未知军令编辑操作：" + String(op)}

func order(order_id: int) -> Dictionary:
	return orders.orders.get(order_id, {})

func orders_for(org_id: StringName, include_finished: bool = true) -> Array[Dictionary]:
	return orders.for_org(org_id, include_finished)

func order_view(s: UniverseState, order_id: int) -> Dictionary:
	return orders.view(s, self, order_id)

func order_history(order_id: int) -> Array:
	var record: Dictionary = orders.orders.get(order_id, {})
	return (record.get("history", []) as Array).duplicate(true) if not record.is_empty() else []

func preempt_order(s: UniverseState, order_id: int, reason: String, override_ticks: int, at_tick: int = -1) -> Dictionary:
	return orders.preempt(s, self, order_id, reason, override_ticks, at_tick)

func resume_order(s: UniverseState, order_id: int, at_tick: int = -1) -> Dictionary:
	return orders.resume(s, self, order_id, at_tick)

func revalidate_orders(s: UniverseState, at_tick: int = -1) -> Array:
	return orders.revalidate(s, self, tick if at_tick < 0 else at_tick)

## 雇佣合同：政府/企业（或其控制者）可据此向独立/企业组织下达指定类型军令（可限定井与期限）。
func hire_contract(s: UniverseState, actor: StringName, client: StringName, org_id: StringName, types: Array = [],
		well_id: StringName = &"", expire_tick: int = -1) -> Dictionary:
	var meta := OrganizationAccess.org_meta(s, org_id)
	if meta.is_empty():
		return {"ok": false, "code": "unknown_org", "reason": "未知组织"}
	if actor != &"system" and client != actor and not OrganizationAccess.new(s, actor).controls(client):
		return {"ok": false, "code": "forbidden", "reason": "只有委托方本人或其控制者可以签订雇佣合同"}
	if expire_tick >= 0 and expire_tick <= tick:
		return {"ok": false, "code": "bad_expiry", "reason": "合同期限必须晚于当前 tick"}
	var cid := "contract-%d" % _next_serial()
	var normalized: Array = []
	for item in types:
		normalized.append(StringName(item))
	contracts[cid] = {"id": cid, "client": client, "org": org_id, "types": normalized, "well": well_id,
		"expire_tick": expire_tick, "active": true, "created_tick": tick}
	return {"ok": true, "code": "ok", "reason": "雇佣合同已登记", "contract_id": cid, "contract": contracts[cid].duplicate(true)}

func cancel_contract(s: UniverseState, actor: StringName, contract_id: String) -> Dictionary:
	if not contracts.has(contract_id):
		return {"ok": false, "code": "unknown_contract", "reason": "合同不存在"}
	var contract: Dictionary = contracts[contract_id]
	var client: StringName = contract.get("client", &"")
	if actor != &"system" and actor != client and not OrganizationAccess.new(s, actor).controls(client) \
			and actor != StringName(contract.get("org", &"")):
		return {"ok": false, "code": "forbidden", "reason": "无权撤销该合同"}
	contract.active = false
	contract["cancelled_tick"] = tick
	return {"ok": true, "code": "ok", "reason": "合同已撤销"}

# ---------------------------------------------------------------------------
# 驻防接口

func garrison_requirement(station_id: StringName) -> Dictionary:
	return garrison.requirement(station_id)

func set_garrison_requirement(s: UniverseState, actor: StringName, station_id: StringName, data: Dictionary) -> Dictionary:
	return garrison.set_requirement(s, self, actor, station_id, data)

func remove_garrison_requirement(s: UniverseState, actor: StringName, station_id: StringName) -> Dictionary:
	return garrison.remove_requirement(s, self, actor, station_id)

func delegate_garrison(s: UniverseState, actor: StringName, station_id: StringName, org_id: StringName) -> Dictionary:
	return garrison.delegate_garrison(s, self, actor, station_id, org_id)

func garrison_status(s: UniverseState, station_id: StringName) -> Dictionary:
	return garrison.status(s, self, station_id)

func garrison_view(s: UniverseState, government_id: StringName) -> Dictionary:
	return garrison.view(s, self, government_id)

func reinforcement_draft(s: UniverseState, actor: StringName, station_id: StringName, options: Dictionary = {}) -> Dictionary:
	return garrison.draft_reinforcement(s, self, actor, station_id, options)

func request_reinforcement(s: UniverseState, actor: StringName, station_id: StringName, options: Dictionary = {}) -> Dictionary:
	var draft := reinforcement_draft(s, actor, station_id, options)
	if not bool(draft.get("ok", false)):
		return draft
	var ships: Array = options.get("ships", draft.get("suggested", []))
	if ships.is_empty():
		return {"ok": false, "code": "no_reinforcement", "reason": String(draft.get("reason", "暂无可用增援舰")), "draft": draft}
	var delegate: StringName = draft.get("delegate", &"")
	if delegate.is_empty():
		return {"ok": false, "code": "no_delegate", "reason": "该站尚未指定委托部队", "draft": draft}
	# 驻防增援以守站段抵达并计入在岗；relief=false 只增援不顶替原守军。
	var result := issue_order(s, actor, delegate, {"kind": &"guard", "well": draft.well, "station": station_id,
		"ships": ships, "relief": false}, {"title": "增援 " + OrganizationAccess.title(s, station_id)})
	result["draft"] = draft
	return result

# ---------------------------------------------------------------------------
# 海盗与犯罪组织接口

func pirate_pools() -> Array[Dictionary]:
	return pirates.pool_rows()

func pirate_crews(active_only: bool = false) -> Array[Dictionary]:
	return pirates.crew_rows(active_only)

func pirate_metrics() -> Dictionary:
	var result: Dictionary = pirates.metrics.duplicate(true)
	result["active_crews"] = pirates.active_crews().size()
	result["total_crews"] = pirates.crews.size()
	result["skip_reasons"] = pirates.skip_log.slice(0, 8)
	return result

func register_pirate(s: UniverseState, event_type: StringName = &"auto", well_id: StringName = &"") -> Dictionary:
	return pirates.register_crew(s, self, event_type, well_id)

func note_route_cleared(s: UniverseState, well_id: StringName, at_tick: int = -1) -> void:
	pirates.note_route_cleared(s, self, well_id, at_tick)

func record_pirate_cleared(s: UniverseState, org_id: StringName, killer: StringName = &"", at_tick: int = -1) -> Dictionary:
	return pirates.record_cleared(s, self, org_id, killer, at_tick)

func criminal_orgs() -> Array:
	return criminals.orgs.keys()

func criminal_org(org_id: StringName) -> Dictionary:
	return criminals.orgs.get(org_id, {})

func register_criminal_org(s: UniverseState, data: Dictionary) -> Dictionary:
	return criminals.register(s, self, data)

func disable_stronghold(s: UniverseState, org_id: StringName, stronghold_id: StringName, by: StringName = &"",
		at_tick: int = -1, status: StringName = &"disabled") -> Dictionary:
	return criminals.disable_stronghold(s, self, org_id, stronghold_id, by, at_tick, status)

func cut_channel(s: UniverseState, org_id: StringName, channel_id: StringName, by: StringName = &"", at_tick: int = -1) -> Dictionary:
	return criminals.cut_channel(s, self, org_id, channel_id, by, at_tick)

func set_squad_state(s: UniverseState, org_id: StringName, squad_id: StringName, state: StringName,
		data: Dictionary = {}, at_tick: int = -1) -> Dictionary:
	return criminals.set_squad_state(s, self, org_id, squad_id, state, data, at_tick)

func set_org_funds(s: UniverseState, org_id: StringName, funds: int, at_tick: int = -1) -> Dictionary:
	return criminals.set_org_funds(s, self, org_id, funds, at_tick)

func set_org_asset(s: UniverseState, org_id: StringName, asset_id: StringName, state: StringName,
		data: Dictionary = {}, at_tick: int = -1) -> Dictionary:
	return criminals.set_asset(s, self, org_id, asset_id, state, data, at_tick)

func collapse_check(s: UniverseState, org_id: StringName, at_tick: int = -1) -> Dictionary:
	return criminals.check(s, self, org_id, tick if at_tick < 0 else at_tick, false)

func collapse_org(s: UniverseState, actor: StringName, org_id: StringName, options: Dictionary = {}, at_tick: int = -1) -> Dictionary:
	return criminals.collapse(s, self, actor, org_id, options, at_tick)

func criminal_info(s: UniverseState, org_id: StringName, viewer: StringName = &"player", reveal: bool = false) -> Dictionary:
	return criminals.info(s, self, org_id, viewer, reveal)

func apply_criminal_recruit(s: UniverseState, org_id: StringName, expected_version: int, at_tick: int = -1) -> Dictionary:
	return criminals.apply_recruit_event(s, self, org_id, expected_version, at_tick)

# ---------------------------------------------------------------------------
# 路线、舰船/组织视图

func route_between(s: UniverseState, from_well: StringName, to_well: StringName) -> Array:
	if from_well.is_empty() or to_well.is_empty() or s.get_well(from_well) == null or s.get_well(to_well) == null:
		return []
	if from_well == to_well:
		return [from_well]
	var queue: Array = [from_well]
	var prev := {from_well: &""}
	var offset := 0
	while offset < queue.size():
		var current: StringName = queue[offset]
		offset += 1
		if current == to_well:
			break
		var node := s.get_well(current)
		if node == null:
			continue
		var neighbors: Array = (node.connected_wells as Array).duplicate()
		neighbors.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for next in neighbors:
			var next_well := StringName(next)
			if prev.has(next_well) or s.get_well(next_well) == null:
				continue
			prev[next_well] = current
			queue.append(next_well)
	if not prev.has(to_well):
		return []
	var path: Array = []
	var walk: StringName = to_well
	while not walk.is_empty():
		path.push_front(walk)
		walk = prev[walk]
	return path

## 同井移动 IN_WELL_TICKS；跨井每跳 HOP_TICKS，目的为站时再加 IN_WELL_TICKS 入站；无航路返回 -1。
func travel_ticks(from_well: StringName, from_station: StringName, to_well: StringName, to_station: StringName) -> int:
	if from_well.is_empty() or to_well.is_empty():
		return -1
	if from_well == to_well:
		if to_station.is_empty() or from_station == to_station:
			return 0
		return Orders.IN_WELL_TICKS
	var state := _state()
	if state == null:
		return -1
	var path := route_between(state, from_well, to_well)
	if path.is_empty():
		return -1
	return (path.size() - 1) * Orders.HOP_TICKS + (0 if to_station.is_empty() else Orders.IN_WELL_TICKS)

func ship_view(s: UniverseState, ship_id: StringName) -> Dictionary:
	if not ships.has(ship_id):
		return {}
	var vessel: Dictionary = ships[ship_id]
	var row := vessel.duplicate(true)
	var org_id: StringName = vessel.get("org", &"")
	row["org_title"] = OrganizationAccess.title(s, org_id) if not org_id.is_empty() else ""
	row["well_name"] = s.get_well(StringName(vessel.well)).display_name if s.get_well(StringName(vessel.well)) != null else String(vessel.well)
	row["station_name"] = s.get_station(StringName(vessel.station)).display_name if s.get_station(StringName(vessel.station)) != null else ""
	var available := true
	var reason := ""
	var guarding: StringName = garrison.guarding_station(self, ship_id, tick)
	if not Garrison._capable(vessel):
		available = false
		reason = "战损/失能"
	elif int(vessel.get("order_id", 0)) != 0:
		var order_record: Dictionary = orders.orders.get(int(vessel.order_id), {})
		var seg: Dictionary = orders.current_segment(order_record) if not order_record.is_empty() else {}
		if not guarding.is_empty():
			# 守站舰可被明确勾选调走，但会在预览中触发驻防缺口/紧急权限校验。
			reason = "守站中（调离需检查最低驻防）"
		else:
			available = false
			reason = "任务中：%s（%s）" % [Orders.kind_label(seg.get("kind", &"return")) if not seg.is_empty() else "任务",
				String(Orders.ORDER_STATE_LABELS.get(String(order_record.get("state", &"")), order_record.get("state", "")))]
	row["available"] = available
	row["unavailable_reason"] = reason
	row["guarding_station"] = guarding
	row["guarding_name"] = OrganizationAccess.title(s, guarding) if not guarding.is_empty() else ""
	row["task_label"] = _task_label(s, vessel)
	if int(vessel.get("order_id", 0)) != 0 and orders.orders.has(int(vessel.order_id)):
		var order_view := orders.view(s, self, int(vessel.order_id))
		row["order_state"] = order_view.get("state_label", "")
		row["order_type_label"] = order_view.get("type_label", "")
		row["order_eta_tick"] = int(order_view.get("eta_tick", -1))
		row["order_eta_seconds"] = float(order_view.get("eta_seconds", -1.0))
		row["order_current_label"] = String(order_view.get("current", {}).get("kind_label", ""))
		row["order_next_label"] = String(order_view.get("next", {}).get("kind_label", "")) if not order_view.get("next", {}).is_empty() else ""
		row["order_eta_label"] = _eta_label(int(order_view.get("eta_tick", -1)), String(order_view.get("state", &"")))
	return row

func _eta_label(eta_tick: int, state: StringName) -> String:
	if state == &"withdrawing":
		return "返航中，%.1f 秒" % (float(maxi(0, eta_tick - tick)) / 60.0) if eta_tick >= 0 else "返航中"
	if eta_tick < 0:
		return "持续执行"
	if eta_tick <= tick:
		return "已抵达"
	return "%.1f 秒" % (float(eta_tick - tick) / 60.0)

func _task_label(s: UniverseState, vessel: Dictionary) -> String:
	var hp := int(vessel.get("hp", 0))
	var state: StringName = vessel.get("state", &"")
	if state in [&"disabled", &"lost", &"surrender", &"destroyed"]:
		return {"disabled": "失能", "lost": "损毁", "surrender": "投降", "destroyed": "击毁"}.get(String(state), "失能")
	if state == &"transit":
		var dest := String(vessel.get("dest_well", &""))
		var station := String(vessel.get("dest_station", &""))
		var target := OrganizationAccess.title(s, StringName(dest))
		if not StringName(station).is_empty():
			target += "·" + OrganizationAccess.title(s, StringName(station))
		return "航行中 → " + target
	if int(vessel.get("order_id", 0)) != 0 and orders.orders.has(int(vessel.order_id)):
		var order_record: Dictionary = orders.orders[int(vessel.order_id)]
		var seg: Dictionary = orders.current_segment(order_record)
		if not seg.is_empty():
			return "%s · %s" % [Orders.kind_label(seg.kind), String(Orders.SEGMENT_STATE_LABELS.get(String(seg.state), seg.state))]
	return "待命（HP %d）" % hp

func org_view(s: UniverseState, org_id: StringName, viewer: StringName = &"player") -> Dictionary:
	var meta: Dictionary = orgs.get(org_id, {})
	if meta.is_empty():
		return {}
	var rows: Array = []
	for sid in org_ships(org_id):
		rows.append(ship_view(s, sid))
	var squad_rows: Array = []
	for qid in squads:
		if squads[qid].org == org_id:
			squad_rows.append(squads[qid].duplicate(true))
	var garrison_rows: Array = []
	for station_id in garrison.requirements:
		var req: Dictionary = garrison.requirements[station_id]
		if req.get("delegate", &"") == org_id or (req.get("government", &"") == org_id):
			garrison_rows.append(garrison.status(s, self, station_id))
	var can_command := OrganizationAccess.can_command_org(s, org_id, viewer)
	var result := {"org": org_id, "meta": meta.duplicate(true), "title": OrganizationAccess.title(s, org_id),
		"can_command": can_command, "role": "指挥官" if can_command else "公开档案", "ships": rows,
		"squads": squad_rows, "garrisons": garrison_rows,
		"free_ships": free_ships(s, org_id) if can_command else [],
		"orders": orders.for_org(org_id, true).size(), "active_orders": orders.for_org(org_id, false).size(),
		"collapse": criminal_info(s, org_id, viewer) if criminals.orgs.has(org_id) else {}}
	return result

# ---------------------------------------------------------------------------
# 快照与恢复

func snapshot() -> Dictionary:
	return {"tick": tick, "serial": serial, "orgs": orgs.duplicate(true), "ships": ships.duplicate(true),
		"squads": squads.duplicate(true), "contracts": contracts.duplicate(true), "observers": observers.duplicate(true),
		"relations": relations.snapshot(), "orders": orders.snapshot(), "garrison": garrison.snapshot(),
		"attacks": attacks.snapshot(), "pirates": pirates.snapshot(), "criminals": criminals.snapshot()}

func restore(s: UniverseState, data: Dictionary) -> bool:
	if not data is Dictionary:
		return false
	for key in SNAPSHOT_KEYS:
		if not data.has(key):
			return false
	if not data.tick is int or int(data.tick) < 0 or not data.serial is int or int(data.serial) < 1:
		return false
	for key in ["orgs", "ships", "squads", "contracts", "observers"]:
		if not data[key] is Dictionary:
			return false
	for key in ["relations", "orders", "garrison", "attacks", "pirates", "criminals"]:
		if not data[key] is Dictionary:
			return false
	# 先在临时对象里完整校验，任一失败不破坏当前状态。
	var rel := RelationTable.new()
	if not rel.restore(data.relations):
		return false
	var ord := Orders.new()
	if not ord.restore(data.orders):
		return false
	var gar := Garrison.new()
	if not gar.restore(s, data.garrison):
		return false
	var att := AttackCases.new()
	if not att.restore(data.attacks):
		return false
	var pir := Pirates.new()
	if not pir.restore(data.pirates):
		return false
	var cri := CriminalOrgs.new()
	var orgs_copy: Dictionary = data.orgs.duplicate(true)
	for org_id in orgs_copy:
		var row: Variant = orgs_copy[org_id]
		if not row is Dictionary or not row.get("id", null) is StringName or not row.get("status", null) is StringName:
			return false
		for field in ["kind", "title", "version", "budget"]:
			if not row.has(field):
				return false
		if StringName(row.id) != StringName(org_id):
			return false
	var ships_copy: Dictionary = data.ships.duplicate(true)
	for sid in ships_copy:
		var vessel: Variant = ships_copy[sid]
		if not vessel is Dictionary:
			return false
		for field in ["id", "org", "state", "hp", "max_hp", "well", "station", "order_id"]:
			if not vessel.has(field):
				return false
		if not vessel.id is StringName or not vessel.org is StringName or not vessel.state is StringName \
				or not vessel.hp is int or not vessel.max_hp is int or not vessel.order_id is int:
			return false
	# 校验通过后一次性提交。
	_state_ref = weakref(s)
	relations = rel
	orders = ord
	orders._garrison_ref = gar
	garrison = gar
	attacks = att
	pirates = pir
	criminals = cri
	tick = int(data.tick)
	serial = int(data.serial)
	orgs = orgs_copy
	ships = ships_copy
	# 旧档补写持久装配绑定（只存 loadout_id；实际 ShipLoadout 由 RpgShipLoadouts 按目录重建）。
	for sid in ships:
		var vessel_row: Dictionary = ships[sid]
		var vessel_org := StringName(vessel_row.get("org", &""))
		var org_kind: Variant = orgs.get(vessel_org, {}).get("kind", &"") if orgs.has(vessel_org) else &""
		vessel_row["loadout_id"] = ShipLoadoutsScript.normalize_id(vessel_row.get("loadout_id", &""), org_kind,
			vessel_row.get("class", &""))
	squads = data.squads.duplicate(true)
	contracts = data.contracts.duplicate(true)
	observers = data.observers.duplicate(true)
	if not criminals.restore(s, self, data.criminals):
		return false
	# 重建舰船预留索引：只由活动/撤回中军令的未执行段占用。
	for sid in ships:
		ships[sid].order_id = 0
	for oid in orders.orders:
		var order: Dictionary = orders.orders[oid]
		if not (order.state in [&"active", &"withdrawing"]):
			continue
		for seg in order.segments:
			if seg.state in [&"pending", &"assemble", &"execute", &"paused"]:
				for sid in seg.ships:
					if ships.has(sid):
						ships[sid].order_id = int(order.id)
	_apply_org_fields_to_military(s)
	return true
