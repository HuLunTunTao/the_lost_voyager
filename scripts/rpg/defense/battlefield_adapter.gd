class_name RpgDefenseBattleAdapter
extends RefCounted

## 防务侧战场适配器：把 BattlefieldHost 的实体/归因事件接到 RpgDefense 的关系判定与袭商案件链。
## 分工：战场 worker 的宿主在选敌/开火前调用 judge("target"/"fire")，在命中结算前调用 judge_hit（block=true 则不扣血），
## 在真实扣盾/扣血后推送 damage_recorded（或由 poll_host 拉取）；本适配器不推进宿主物理、不改宿主舰船数值。
## 监听后只写入 RpgDefense：袭商案件/信誉、受击舰状态、军令失败分支、海盗清剿、犯罪组织编队失能与覆灭事务。
## 事件幂等：同一宿主事件序号只处理一次；重复推送、信号与轮询并用都不会重复立案/扣分/清剿。

const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const GarrisonUtil := preload("res://scripts/rpg/defense/garrison.gd")
const CriminalUtil := preload("res://scripts/rpg/defense/criminals.gd")
const HIT_SLOT := 1
const DESTROYED_SLOT := 2
const EVENT_STRIDE := 8
const LOOT_SERIAL_BASE := 900000
const PROCESSED_LIMIT := 24000
const ADAPTER_VERSION := 1
const MERCHANT_CLASSES := [&"merchant", &"freighter", &"convoy", &"hauler"]

## true 时把 BattlefieldHost 的观测状态镜像到 RpgDefense.observers（L0/observed 井内不凭空生成海盗）。
var mirror_host_observers: bool = true
## true 时宿主 advanced(tick) 顺带调用一次 RpgDefense.advance(s, tick)；世界运行时统一推进时请保持 false（默认）。
var auto_advance_defense: bool = false

var bindings: Dictionary = {}
var ship_entities: Dictionary = {}
var hosts: Dictionary = {}
## 宿主 instance id -> bool：是否监听其伤害/死亡事件（宿主已挂战场侧 RpgBattleDefenseBridge 时默认不重复上报）。
var _listen_hosts: Dictionary = {}
var host_events_seen: Dictionary = {}
var last_host_tick: Dictionary = {}
var processed: Dictionary = {}
var loot_serial: int = 0
var total_events: int = 0
var ignored_events: int = 0
var last_error: String = ""

var _state_ref: WeakRef
var _connections: Dictionary = {}

func setup(s: UniverseState) -> void:
	_state_ref = weakref(s) if s != null else null

func _state() -> UniverseState:
	return _state_ref.get_ref() as UniverseState if _state_ref != null else null

func _defense(s: UniverseState) -> Defense:
	return Defense.of(s) as Defense if s != null else null

func clear() -> void:
	detach_all()
	bindings.clear()
	ship_entities.clear()
	host_events_seen.clear()
	last_host_tick.clear()
	processed.clear()
	loot_serial = 0
	total_events = 0
	ignored_events = 0
	last_error = ""

# ---------------------------------------------------------------------------
# 实体登记：宿主 entity_id（battle_entity_id）→ 责任主体 / 防务舰 / 商船

## 通用登记。options: {ship_id, convoy, org, target_class, merchant, name, squad, well}
func bind_entity(s: UniverseState, entity_key: StringName, actor: StringName = &"", options: Dictionary = {}) -> Dictionary:
	var key := StringName(entity_key)
	if key.is_empty():
		last_error = "empty entity key"
		return {}
	var d := _defense(s)
	var ship_id := StringName(options.get("ship_id", options.get("ship", &"")))
	var convoy_id := StringName(options.get("convoy", &""))
	var ship: Dictionary = d.ships.get(ship_id, {}) if d != null else {}
	var actor_id := StringName(actor)
	if actor_id.is_empty() and not ship.is_empty():
		actor_id = StringName(ship.get("org", &""))
	if actor_id.is_empty() and d != null and d.ships.has(key):
		ship_id = key
		ship = d.ships[key]
		actor_id = StringName(ship.get("org", &""))
	if actor_id.is_empty():
		actor_id = key
	var merchant := bool(options.get("merchant", false))
	if not options.has("merchant") and not ship.is_empty() and StringName(ship.get("class", &"")) in MERCHANT_CLASSES:
		merchant = true
	if not convoy_id.is_empty():
		merchant = true
	var target_class := StringName(options.get("target_class", &""))
	if target_class.is_empty():
		if merchant:
			target_class = &"merchant"
		elif d != null:
			target_class = StringName(d.target_class_of(s, actor_id))
	var display := String(options.get("name", ship.get("name", String(key))))
	var record := {
		"entity": key, "actor": actor_id, "org": StringName(options.get("org", actor_id)), "ship": ship_id,
		"convoy": convoy_id, "squad": StringName(options.get("squad", &"")), "merchant": merchant,
		"target_class": target_class, "display_name": display,
		"host_well": StringName(options.get("well", ship.get("well", &""))),
	}
	bindings[key] = record
	if not ship_id.is_empty():
		ship_entities[ship_id] = key
	return record.duplicate(true)

## 登记防务/参战舰船实体：actor/org 缺省取 defense.ships[ship_id].org；商船类自动标 merchant。
func bind_ship_entity(s: UniverseState, entity_key: StringName, ship_id: StringName, options: Dictionary = {}) -> Dictionary:
	var opts := options.duplicate()
	opts["ship_id"] = ship_id
	var d := _defense(s)
	if d != null and d.ships.has(ship_id) and not opts.has("actor"):
		var ship: Dictionary = d.ships[ship_id]
		opts["actor"] = ship.get("org", &"")
		if not opts.has("name"):
			opts["name"] = ship.get("name", String(ship_id))
		if not opts.has("well") and not StringName(ship.get("well", &"")).is_empty():
			opts["well"] = ship.get("well", &"")
		if not opts.has("merchant") and StringName(ship.get("class", &"")) in MERCHANT_CLASSES:
			opts["merchant"] = true
	return bind_entity(s, entity_key, StringName(opts.get("actor", options.get("actor", &""))), opts)

## 登记商船队（ConvoyState）实体：actor=船属公司（ConvoyState.company），target 用 convoy id 便于案件/规避/靠泊查询。
func bind_convoy_entity(s: UniverseState, entity_key: StringName, convoy_id: StringName, options: Dictionary = {}) -> Dictionary:
	var company := StringName(options.get("victim_org", &""))
	var convoy: ConvoyState = s.economy.fleet.ships.get(convoy_id) as ConvoyState if s != null else null
	if company.is_empty() and convoy != null:
		company = convoy.company
	if company.is_empty():
		last_error = "convoy has no company: " + String(convoy_id)
		return {}
	var opts := options.duplicate()
	opts["convoy"] = convoy_id
	opts["merchant"] = true
	opts["target_class"] = &"merchant"
	if convoy != null:
		if not opts.has("name"):
			opts["name"] = convoy.title
		if not opts.has("well"):
			opts["well"] = convoy.well
	var key := entity_key if not entity_key.is_empty() else convoy_id
	return bind_entity(s, key, company, opts)

func unbind_entity(entity_key: StringName) -> bool:
	var key := StringName(entity_key)
	if not bindings.has(key):
		return false
	var record: Dictionary = bindings[key]
	var ship_id := StringName(record.get("ship", &""))
	if not ship_id.is_empty() and StringName(ship_entities.get(ship_id, &"")) == key:
		ship_entities.erase(ship_id)
	bindings.erase(key)
	return true

func get_binding(entity_key: StringName) -> Dictionary:
	return (bindings.get(StringName(entity_key), {}) as Dictionary).duplicate(true)

func entity_key_for_ship(ship_id: StringName) -> StringName:
	return StringName(ship_entities.get(ship_id, &""))

## 解析实体：显式登记优先；否则回退到防务舰 ID / 商船队 ID / 已知主体 ID。
func resolve(s: UniverseState, entity_key: StringName) -> Dictionary:
	var key := StringName(entity_key)
	if key.is_empty():
		return {}
	if bindings.has(key):
		return bindings[key]
	if s == null:
		return {}
	var d := _defense(s)
	if d != null and d.ships.has(key):
		return {"entity": key, "actor": StringName(d.ships[key].get("org", &"")), "org": StringName(d.ships[key].get("org", &"")),
			"ship": key, "convoy": &"", "squad": &"", "merchant": StringName(d.ships[key].get("class", &"")) in MERCHANT_CLASSES,
			"target_class": &"", "display_name": String(d.ships[key].get("name", String(key))),
			"host_well": StringName(d.ships[key].get("well", &"")), "implicit": true}
	if s.economy.fleet.ships.has(key):
		var convoy: ConvoyState = s.economy.fleet.ships[key] as ConvoyState
		if convoy != null and not convoy.company.is_empty():
			return {"entity": key, "actor": convoy.company, "org": convoy.company, "ship": &"", "convoy": key,
				"squad": &"", "merchant": true, "target_class": &"merchant", "display_name": convoy.title,
				"host_well": convoy.well, "implicit": true}
	if d != null and d.orgs.has(key):
		return {"entity": key, "actor": key, "org": key, "ship": &"", "convoy": &"", "squad": &"", "merchant": false,
			"target_class": StringName(d.target_class_of(s, key)), "display_name": String(d.orgs[key].get("title", String(key))),
			"host_well": StringName(d.orgs[key].get("home_well", &"")), "implicit": true}
	if s.military.has(key) or s.equity.companies.has(key) or s.governance.governments.has(key) or s.people.has(String(key)):
		var cls := StringName(d.target_class_of(s, key)) if d != null else &""
		return {"entity": key, "actor": key, "org": key, "ship": &"", "convoy": &"", "squad": &"", "merchant": cls == &"merchant",
			"target_class": cls, "display_name": OrganizationAccess.title(s, key), "host_well": &"", "implicit": true}
	return {}

# ---------------------------------------------------------------------------
# 判定入口（宿主在选敌/开火前调用；命中前调用 judge_hit）

## action ∈ protect / target / fire / damage / attack。context 透传 {manual, target_class, fired_under}。
func judge(s: UniverseState, action: String, attacker_entity: StringName, target_entity: StringName,
		well_id: StringName = &"", context: Dictionary = {}) -> Dictionary:
	var manual := bool(context.get("manual", false))
	var a_key := StringName(attacker_entity)
	var t_key := StringName(target_entity)
	var d := _defense(s)
	if d == null:
		return {"allowed": false, "lawful": false, "basis": "no_defense", "reason": "世界状态未接入 RpgDefense",
			"rule_id": 0, "prohibition": false, "manual": manual, "well": well_id, "attacker": &"", "target": &"",
			"attacker_entity": a_key, "target_entity": t_key, "revision": 0, "target_class": &"", "merchant_target": false}
	var a := resolve(s, a_key)
	var t := resolve(s, t_key)
	var well := StringName(well_id)
	if well.is_empty():
		well = StringName(context.get("well_id", &""))
	if well.is_empty():
		well = StringName(a.get("host_well", &""))
	if well.is_empty():
		well = StringName(t.get("host_well", &""))
	if well.is_empty():
		well = s.current_well_id
	if action == "protect":
		if a.is_empty() or t.is_empty():
			return {"allowed": false, "lawful": false, "basis": "unknown_entity", "reason": "未登记的战场实体",
				"rule_id": 0, "prohibition": false, "manual": manual, "well": well, "attacker": StringName(a.get("actor", &"")),
				"target": StringName(t.get("actor", &"")), "attacker_entity": a_key, "target_entity": t_key,
				"revision": d.relation_revision(), "target_class": &"", "merchant_target": false}
	var ctx := context.duplicate()
	if not ctx.has("target_class") or StringName(ctx.get("target_class", &"")).is_empty():
		ctx["target_class"] = StringName(t.get("target_class", &""))
	if a.is_empty():
		return {"allowed": false, "lawful": false, "basis": "unknown_attacker", "reason": "未登记攻击者实体",
			"rule_id": 0, "prohibition": false, "manual": manual, "well": well, "attacker": &"",
			"target": StringName(t.get("actor", &"")), "attacker_entity": a_key, "target_entity": t_key,
			"revision": d.relation_revision(), "target_class": StringName(ctx.get("target_class", &"")),
			"merchant_target": bool(t.get("merchant", false))}
	if t.is_empty():
		return {"allowed": manual, "lawful": false, "basis": "unknown_target", "reason": "未登记目标实体（仅允许显式开火）",
			"rule_id": 0, "prohibition": false, "manual": manual, "well": well, "attacker": StringName(a.get("actor", &"")),
			"target": &"", "attacker_entity": a_key, "target_entity": t_key, "revision": d.relation_revision(),
			"target_class": &"", "merchant_target": false, "unregistered_target": true}
	var result := d.relation_check(s, action, StringName(a.actor), StringName(t.actor), well, ctx)
	result["attacker"] = StringName(a.actor)
	result["target"] = StringName(t.actor)
	result["attacker_entity"] = a_key
	result["target_entity"] = t_key
	result["attacker_ship"] = StringName(a.get("ship", &""))
	result["target_ship"] = StringName(t.get("ship", &""))
	result["well"] = well
	result["revision"] = d.relation_revision()
	result["target_class"] = StringName(ctx.get("target_class", &""))
	result["merchant_target"] = bool(t.get("merchant", false))
	result["manual"] = manual
	return result

func can_protect(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"") -> bool:
	return bool(judge(s, "protect", attacker_entity, target_entity, well_id).get("allowed", false))

func can_target(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"", context: Dictionary = {}) -> bool:
	return bool(judge(s, "target", attacker_entity, target_entity, well_id, context).get("allowed", false))

func can_fire(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"", context: Dictionary = {}) -> bool:
	return bool(judge(s, "fire", attacker_entity, target_entity, well_id, context).get("allowed", false))

func can_damage(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"", context: Dictionary = {}) -> bool:
	return bool(judge(s, "damage", attacker_entity, target_entity, well_id, context).get("allowed", false))

## 命中结算前的复核：宿主在真正扣盾/扣血前调用，block=true 时不得结算本次伤害。
## source: {manual, fired_under, well_id}；返回 {allow, block, block_hard, illegal, lawful, prohibition, basis, reason, ...}。
func judge_hit(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"",
		source: Dictionary = {}) -> Dictionary:
	var ctx := {"manual": bool(source.get("manual", false))}
	if source.has("fired_under"):
		ctx["fired_under"] = source.fired_under
	if source.has("target_class"):
		ctx["target_class"] = source.target_class
	var res := judge(s, "damage", attacker_entity, target_entity, well_id, ctx)
	var basis := String(res.get("basis", ""))
	if basis == "no_defense":
		res["allow"] = true
		res["block"] = false
		res["block_hard"] = false
		res["illegal"] = false
		res["unregistered"] = true
		return res
	if basis in ["unknown_attacker", "unknown_entity"]:
		# 无来源/环境伤（黑洞、危险区）或双方未登记：不经过交战许可，宿主按原规则结算且不进入袭商案件链。
		res["allow"] = true
		res["lawful"] = false
		res["block"] = false
		res["block_hard"] = false
		res["illegal"] = false
		res["unregistered"] = true
		res["reason"] = "无来源/未登记攻击者：不适用交战许可（环境或未知来源）"
		return res
	if basis == "unknown_target":
		res["allow"] = true
		res["block"] = false
		res["block_hard"] = false
		res["illegal"] = false
		res["unregistered"] = true
		return res
	res["fired_under"] = int(ctx.get("fired_under", -1))
	var allow := bool(res.get("allowed", false))
	res["allow"] = allow
	res["block"] = not allow
	res["block_hard"] = bool(res.get("prohibition", false))
	res["illegal"] = basis == "illegal_attack"
	return res

func should_block_damage(s: UniverseState, attacker_entity: StringName, target_entity: StringName, well_id: StringName = &"",
		source: Dictionary = {}) -> bool:
	return bool(judge_hit(s, attacker_entity, target_entity, well_id, source).get("block", false))

# ---------------------------------------------------------------------------
# 宿主监听

## 监听宿主归因事件（damage_recorded / combatant_died / advanced / layer_changed）。可重复调用（幂等）。
func attach_host(s: UniverseState, host: Node, options: Dictionary = {}) -> bool:
	if host == null or not is_instance_valid(host):
		last_error = "invalid host"
		return false
	if s != null:
		_state_ref = weakref(s)
	var hid := host.get_instance_id()
	if hosts.has(hid) and hosts[hid] == host:
		return true
	if options.has("mirror_host_observers"):
		mirror_host_observers = bool(options.mirror_host_observers)
	if options.has("auto_advance_defense"):
		auto_advance_defense = bool(options.auto_advance_defense)
	# 若宿主已挂战场侧桥接（RpgBattleDefenseBridge：宿主侧闸门 + 上报），默认不重复监听伤害事件，避免同一次命中双报；
	# 仍保留 advanced/layer_changed 以镜像观测井。可用 options.listen_damage 显式覆盖。
	var existing_bridge: Variant = host.get("defense_bridge")
	var listen: bool = bool(options.get("listen_damage", existing_bridge == null))
	var conns := {}
	var rows: Array = [["advanced", "_on_host_advanced"], ["layer_changed", "_on_layer_changed"]]
	if bool(listen):
		rows = [["damage_recorded", "_on_damage_recorded"], ["combatant_died", "_on_combatant_died"]] + rows
	for row in rows:
		var sig: StringName = StringName(row[0])
		if not host.has_signal(sig):
			continue
		var callable := Callable(self, row[1]).bind(host)
		if not host.is_connected(sig, callable):
			host.connect(sig, callable)
		conns[row[0]] = callable
	_connections[hid] = conns
	_listen_hosts[hid] = bool(listen)
	hosts[hid] = host
	host_events_seen[hid] = int(host.call("last_event_seq")) if host.has_method("last_event_seq") else 0
	if host.has_method("ships") or host.get("layer") != null:
		_sync_host_observer(s, host, hid)
	return true

func detach_host(host: Node) -> void:
	if host == null or not is_instance_valid(host):
		return
	var hid := host.get_instance_id()
	_drop_host_connection(host, hid)
	hosts.erase(hid)
	_listen_hosts.erase(hid)
	host_events_seen.erase(hid)
	last_host_tick.erase(hid)

func detach_all() -> void:
	for hid in hosts.keys():
		var host: Variant = hosts.get(hid)
		if host != null and is_instance_valid(host):
			_drop_host_connection(host as Node, int(hid))
	hosts.clear()
	_listen_hosts.clear()
	host_events_seen.clear()
	last_host_tick.clear()

func _drop_host_connection(host: Node, hid: int) -> void:
	var conns: Dictionary = _connections.get(hid, {})
	for sig in conns:
		var callable: Callable = conns[sig]
		if host.is_connected(StringName(sig), callable):
			host.disconnect(StringName(sig), callable)
	_connections.erase(hid)

func _sync_host_observer(s: UniverseState, host: Node, _hid: int) -> void:
	if not mirror_host_observers or s == null:
		return
	var d := _defense(s)
	if d == null:
		return
	var well := StringName(String(host.get("well_id"))) if host.get("well_id") != null else &""
	if well.is_empty():
		return
	var observer_key := StringName("battlefield:%s" % String(well))
	var layer_value: Variant = host.get("layer")
	var observed: Variant = host.get("observed")
	var subscribers: Variant = host.get("subscribers")
	var has_subscriber: bool = subscribers is Dictionary and not (subscribers as Dictionary).is_empty()
	# enter_observer 先登记 subscribers 再切 L0，随后才 set_observed(true)；以 L0 且（已观测或有订阅者）为准。
	var active := int(layer_value) == 0 and (bool(observed) or has_subscriber)
	if active:
		d.set_observer(s, observer_key, well)
	else:
		d.clear_observer(s, observer_key)

func host_count() -> int:
	return hosts.size()

## 当前适配器是否监听该宿主的伤害/死亡事件（宿主已有战场侧桥接且未显式覆盖时为 false）。
func is_listening_to(host: Node) -> bool:
	if host == null or not is_instance_valid(host):
		return false
	return bool(_listen_hosts.get(host.get_instance_id(), false))

func _on_damage_recorded(event: Dictionary, host: Node) -> void:
	if not is_listening_to(host):
		return
	var s := _state()
	if s == null:
		return
	handle_damage_event(s, event, host)

func _on_combatant_died(event: Dictionary, host: Node) -> void:
	# 致命伤害事件先经 damage_recorded 处理（含 destroyed 升级）；此处保证只经 combatant_died 到达时也不漏结算。
	_on_damage_recorded(event, host)

func _on_host_advanced(tick: int, host: Node) -> void:
	last_host_tick[host.get_instance_id()] = tick
	if not auto_advance_defense:
		return
	var s := _state()
	if s == null:
		return
	var d := _defense(s)
	if d != null:
		d.advance(s, tick)

func _on_layer_changed(_well_id: StringName, _layer: int, host: Node) -> void:
	_sync_host_observer(_state(), host, host.get_instance_id())

## 轮询宿主事件（不使用信号时）：只处理上次 seen 之后的新事件；与信号并用不会重复结算。
func poll_host(s: UniverseState, host: Node) -> int:
	if s == null or host == null or not is_instance_valid(host):
		return 0
	_state_ref = weakref(s)
	if not hosts.has(host.get_instance_id()):
		attach_host(s, host)
	if not host.has_method("get_damage_events"):
		return 0
	var hid := host.get_instance_id()
	var seen := int(host_events_seen.get(hid, 0))
	if not is_listening_to(host):
		# 宿主由战场侧桥接处理事件；轮询只推进游标，不重复上报。
		host_events_seen[hid] = int(host.call("last_event_seq")) if host.has_method("last_event_seq") else seen
		return 0
	var applied := 0
	for event in host.call("get_damage_events", seen):
		if not event is Dictionary:
			continue
		var result := handle_damage_event(s, event, host)
		if bool(result.get("ok", false)) and not bool(result.get("duplicate", false)):
			applied += 1
		seen = maxi(seen, int(event.get("seq", 0)))
	host_events_seen[hid] = seen
	return applied

# ---------------------------------------------------------------------------
# 归因事件处理（信号/轮询共用）

func ingest_event(s: UniverseState, event: Dictionary, host: Node = null) -> Dictionary:
	if s != null:
		_state_ref = weakref(s)
	return handle_damage_event(s, event, host)

func handle_damage_event(s: UniverseState, event: Dictionary, host: Node = null) -> Dictionary:
	if s == null or not event is Dictionary:
		return {"ok": false, "reason": "bad_event"}
	var d := _defense(s)
	var hid := host.get_instance_id() if host != null and is_instance_valid(host) else 0
	var host_tag := "h%d" % hid if hid != 0 else "direct"
	var seq := int(event.get("seq", 0))
	if seq <= 0 and hid == 0:
		# 直接投喂且无序号：分配内部负序号仅用于适配器去重（不写入持久回执）。
		loot_serial += 1
		seq = -loot_serial
	var key := "%s:%d:hit" % [host_tag, seq]
	if processed.has(key):
		return {"ok": true, "duplicate": true, "seq": seq}
	processed[key] = true
	if processed.size() > PROCESSED_LIMIT:
		processed.clear()
		processed[key] = true
	total_events += 1
	var well := StringName(event.get("well_id", &""))
	if well.is_empty():
		well = s.current_well_id
	var tick := int(event.get("tick", d.tick if d != null else 0))
	var a_key := StringName(event.get("attacker_key", &""))
	if a_key.is_empty():
		a_key = StringName(String(event.get("attacker_name", "")))
	var t_key := StringName(event.get("target_key", &""))
	if t_key.is_empty():
		t_key = StringName(String(event.get("target_name", "")))
	var effective := maxf(0.0, float(event.get("shield_damage", 0.0))) + float(maxi(0, int(event.get("hull_damage", 0))))
	var lethal := bool(event.get("lethal", false))
	if effective <= 0.0 and not lethal:
		ignored_events += 1
		return {"ok": true, "duplicate": false, "ignored": true, "seq": seq, "reason": "无实际扣盾或扣血"}
	var a := resolve(s, a_key)
	var t := resolve(s, t_key)
	var result := {"ok": true, "duplicate": false, "seq": seq, "well": well, "tick": tick, "effective": effective,
		"lethal": lethal, "attacker": StringName(a.get("actor", &"")), "target": StringName(t.get("actor", &"")),
		"attacker_entity": a_key, "target_entity": t_key, "ship_update": {}, "attack_hit": {}, "attack_destroyed": {},
		"pirate_cleared": {}, "criminal": {}}
	if d == null:
		ignored_events += 1
		result["reason"] = "no_defense"
		return result
	# 1) 目标防务舰 HP/状态同步（失能/损失会通知军令失败分支）。
	var t_actor := StringName(t.get("actor", &""))
	var t_ship := StringName(t.get("ship", &""))
	if not t_ship.is_empty() and d.ships.has(t_ship):
		var ship: Dictionary = d.ships[t_ship]
		var hp_after := int(event.get("hp_after", ship.get("hp", 0)))
		if lethal or hp_after <= 0:
			var next_state: StringName = &"lost" if lethal else &"disabled"
			var updated := d.set_ship_state(s, t_ship, next_state, {"hp": 0 if lethal else maxi(0, hp_after)})
			result.ship_update = {"ship": t_ship, "state": next_state, "ok": bool(updated.get("ok", false))}
		else:
			ship.hp = clampi(hp_after, 0, int(ship.max_hp))
			if event.has("shield_after") and ship.has("shield"):
				ship.shield = float(event.shield_after)
			result.ship_update = {"ship": t_ship, "hp": hp_after, "state": ship.get("state", &"")}
	# 2) 袭商案件链（仅商船目标且攻击者/受害者可解析；合法自卫/作战在 report_attack 内过滤）。
	if not a.is_empty() and not t.is_empty() and bool(t.get("merchant", false)) and not StringName(t.get("actor", &"")).is_empty():
		var target_id := StringName(t.get("convoy", &""))
		if target_id.is_empty():
			target_id = t_ship if not t_ship.is_empty() else t_key
		var attacker_actor := StringName(a.get("actor", &""))
		var base := {"attacker": attacker_actor, "ship": StringName(a.get("ship", &"")), "target": target_id,
			"victim_org": StringName(t.get("actor", &"")), "well": well, "tick": tick,
			"weapon": StringName(event.get("weapon", &"")), "damage": effective}
		var hit_event := seq * EVENT_STRIDE + HIT_SLOT if seq > 0 else -1
		base["event"] = hit_event
		base["kind"] = &"hit"
		result.attack_hit = d.report_attack(s, base)
		if lethal:
			var destroyed := base.duplicate()
			destroyed["kind"] = &"destroyed"
			destroyed["event"] = seq * EVENT_STRIDE + DESTROYED_SLOT if seq > 0 else -1
			result.attack_destroyed = d.report_attack(s, destroyed)
	# 3) 致命事件：海盗清剿 / 犯罪组织编队失能（最后一次失能可触发覆灭事务）。
	if lethal and not t_actor.is_empty():
		if d.pirates.crews.has(t_actor):
			result.pirate_cleared = d.record_pirate_cleared(s, t_actor, StringName(a.get("actor", &"")), tick)
		elif d.criminals.orgs.has(t_actor):
			result.criminal = _notify_criminal_ship_lost(s, d, t_actor, t, t_ship, t_key, tick)
	# 4) 真实权威战果发布（唯一路径：仅适配器发布，世界桥不重复发布；无活动房主会话时为空操作）。
	_publish_damage_results(s, event, well, tick, a, t, result)
	return result

## 房间权威端战果发布：只通过 RpgNetRuntime.publish_event(kind, well_id, payload, targets=[])，targets 留空由会话按井过滤。
func _net_runtime_host() -> Variant:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return null
	var session_node := (loop as SceneTree).root.get_node_or_null("RpgSession")
	if session_node == null or not session_node.has_method(&"net_runtime_or_null"):
		return null
	var runtime: Variant = session_node.call(&"net_runtime_or_null")
	if runtime == null or not (runtime is Object) or not is_instance_valid(runtime):
		return null
	if not (runtime as Object).has_method(&"is_host") or not bool((runtime as Object).call(&"is_host")):
		return null
	return runtime


func _battle_event_key(tag: String, well: StringName, parts: Array) -> String:
	var raw := "battle:%s:%s" % [tag, str(well)]
	for part: Variant in parts:
		raw += ":" + str(part)
	if raw.length() > 64:
		# 事件键上限 64：超长时用稳定 SHA-256 截断，仍保持跨重启确定性与低碰撞。
		raw = "b:" + raw.sha256_text().substr(0, 62)
	return raw


func _publish_battle_event(kind: StringName, well: StringName, payload: Dictionary) -> Dictionary:
	var runtime: Variant = _net_runtime_host()
	if runtime == null:
		return {}
	if well.is_empty():
		return {}
	if not payload.has("event_key") or str(payload.get("event_key", "")).is_empty():
		return {}
	return runtime.call(&"publish_event", kind, well, payload.duplicate(true), [])


func _attack_result_publishable(result: Dictionary) -> bool:
	if result.is_empty() or not bool(result.get("ok", false)):
		return false
	if str(result.get("code", "")) != "ok":
		return false
	return int(result.get("case_id", 0)) > 0


func _publish_merchant_attack(well: StringName, result: Dictionary, event: Dictionary, tick: int) -> void:
	if not _attack_result_publishable(result):
		return
	var case_row: Dictionary = result.get("case", {}) if result.get("case", null) is Dictionary else {}
	var case_id := int(result.get("case_id", case_row.get("id", 0)))
	var tier := str(result.get("tier", case_row.get("tier", "")))
	var snapshot: Dictionary = case_row.get("snapshot", {}) if case_row.get("snapshot", null) is Dictionary else {}
	var gov_resp: Dictionary = case_row.get("government_response", {}) if case_row.get("government_response", null) is Dictionary else {}
	var key := _battle_event_key("merchant_attack", well, [case_id, tier])
	var payload := {
		"event_key": key,
		"well": str(well),
		"tick": tick,
		"case_id": case_id,
		"tier": tier,
		"kind": str(result.get("kind", "")),
		"opened": bool(result.get("opened", false)),
		"attacker": str(case_row.get("attacker", event.get("attacker", &""))),
		"attacker_key": str(event.get("attacker_key", &"")),
		"ship": str(case_row.get("ship", &"")) if not str(case_row.get("ship", &"")).is_empty() else str(event.get("ship", event.get("attacker_key", &""))),
		"target": str(case_row.get("target", event.get("target", &""))),
		"victim_org": str(case_row.get("victim_org", event.get("victim_org", &""))),
		"weapon": str(event.get("weapon", snapshot.get("weapon", &""))),
		"damage": float(event.get("damage", 0.0)),
		"qty": int(event.get("qty", 0)),
		"policy_on": bool(snapshot.get("policy_on", false)),
		"government": str(snapshot.get("government", &"")),
		"government_dispatched": bool(gov_resp.get("dispatched", false)),
	}
	_publish_battle_event(&"merchant_attack", well, payload)


func _publish_ship_destroyed(event: Dictionary, well: StringName, tick: int, a: Dictionary, t: Dictionary) -> void:
	if not bool(event.get("lethal", false)):
		return
	if StringName(event.get("target_kind", &"")) != &"ship":
		return
	var ship_key := str(event.get("target_key", &""))
	if ship_key.is_empty():
		ship_key = str(event.get("target_name", ""))
	if ship_key.is_empty():
		return
	var key := _battle_event_key("ship_destroyed", well, [ship_key, tick])
	var payload := {
		"event_key": key,
		"well": str(well),
		"tick": tick,
		"ship": ship_key,
		"name": str(event.get("target_name", ship_key)),
		"target_org": str(t.get("actor", &"")),
		"attacker": str(a.get("actor", &"")),
		"attacker_key": str(event.get("attacker_key", &"")),
		"attacker_ship": str(a.get("ship", &"")),
		"attacker_name": str(event.get("attacker_name", "")),
		"weapon": str(event.get("weapon", &"")),
		"source_kind": str(event.get("source_kind", &"")),
		"hull_damage": int(event.get("hull_damage", 0)),
		"shield_damage": float(event.get("shield_damage", 0.0)),
	}
	_publish_battle_event(&"ship_destroyed", well, payload)


func _publish_pirate_cleared(event: Dictionary, well: StringName, tick: int, cleared: Dictionary, a: Dictionary) -> void:
	if cleared.is_empty() or not bool(cleared.get("ok", false)) or str(cleared.get("code", "")) != "ok":
		return
	var org_id := str(cleared.get("org_id", &""))
	if org_id.is_empty():
		return
	var cleared_tick := int(cleared.get("cleared_tick", tick))
	var key := _battle_event_key("pirate_cleared", well, [org_id, cleared_tick])
	var payload := {
		"event_key": key,
		"well": str(well),
		"tick": tick,
		"org_id": org_id,
		"killer": str(cleared.get("killer", a.get("actor", &""))),
		"attacker": str(a.get("actor", &"")),
		"attacker_key": str(event.get("attacker_key", &"")),
		"attacker_ship": str(a.get("ship", &"")),
		"target": str(event.get("target_key", &"")),
		"cleared_tick": cleared_tick,
		"cooldown_until": int(cleared.get("cooldown_until", -1)),
	}
	_publish_battle_event(&"pirate_cleared", well, payload)


func _publish_damage_results(s: UniverseState, event: Dictionary, well: StringName, tick: int,
		a: Dictionary, t: Dictionary, result: Dictionary) -> void:
	if s == null or event.is_empty():
		return
	var destroyed_attack: Dictionary = result.get("attack_destroyed", {}) if result.get("attack_destroyed", null) is Dictionary else {}
	var hit_attack: Dictionary = result.get("attack_hit", {}) if result.get("attack_hit", null) is Dictionary else {}
	if _attack_result_publishable(destroyed_attack):
		_publish_merchant_attack(well, destroyed_attack, event, tick)
	elif bool(event.get("lethal", false)) == false and _attack_result_publishable(hit_attack) and bool(hit_attack.get("opened", false)):
		_publish_merchant_attack(well, hit_attack, event, tick)
	_publish_ship_destroyed(event, well, tick, a, t)
	var cleared: Dictionary = result.get("pirate_cleared", {}) if result.get("pirate_cleared", null) is Dictionary else {}
	_publish_pirate_cleared(event, well, tick, cleared, a)


func _notify_criminal_ship_lost(s: UniverseState, d: Defense, org_id: StringName, target: Dictionary, ship_id: StringName,
		entity_key: StringName, tick: int) -> Dictionary:
	var org: Dictionary = d.criminals.orgs[org_id]
	if org.status == CriminalUtil.COLLAPSED:
		return {}
	var squad_id := StringName(target.get("squad", &""))
	if squad_id.is_empty() or not org.squads.has(squad_id):
		for qid in org.squads:
			if (org.squads[qid].ships as Array).has(ship_id):
				squad_id = StringName(qid)
				break
	if squad_id.is_empty() or not org.squads.has(squad_id):
		if org.squads.has(entity_key):
			squad_id = entity_key
		else:
			return {}
	var squad: Dictionary = org.squads[squad_id]
	if not ship_id.is_empty():
		for sid in squad.ships:
			if sid == ship_id:
				continue
			var other: Dictionary = d.ships.get(sid, {})
			if not other.is_empty() and GarrisonUtil._capable(other):
				# 同编队仍有其他在册可战舰：本次只记录单舰损失，编队整队失能留待最后一舰。
				return {"squad": squad_id, "waiting_for": sid}
	var res: Dictionary = d.set_squad_state(s, org_id, squad_id, &"destroyed", {}, tick)
	return {"squad": squad_id, "result": res}

## 实际强制夺货（Lua/脚本逻辑或离屏结算提交）：仅商船目标；event 可由调用方指定，否则用内部序号避免与战斗事件冲突。
func report_cargo_seized(s: UniverseState, attacker_entity: StringName, target_entity: StringName, qty: int,
		source: Dictionary = {}) -> Dictionary:
	var d := _defense(s)
	if d == null or s == null:
		return {"ok": false, "code": "no_defense", "reason": "未接入 RpgDefense"}
	var a := resolve(s, StringName(attacker_entity))
	var t := resolve(s, StringName(target_entity))
	if a.is_empty() or t.is_empty() or not bool(t.get("merchant", false)):
		return {"ok": false, "code": "bad_target", "reason": "夺货只能对已登记商船实体提交"}
	var target_id := StringName(t.get("convoy", &""))
	if target_id.is_empty():
		target_id = StringName(t.get("ship", &""))
	if target_id.is_empty():
		target_id = StringName(target_entity)
	var well := StringName(source.get("well_id", source.get("well", &"")))
	if well.is_empty():
		well = StringName(t.get("host_well", s.current_well_id))
	var event_id := int(source.get("event", -1))
	if event_id < 0:
		loot_serial += 1
		event_id = LOOT_SERIAL_BASE + loot_serial
	var evt := {"attacker": StringName(a.actor), "ship": StringName(a.get("ship", &"")), "target": target_id,
		"victim_org": StringName(t.actor), "well": well, "tick": int(source.get("tick", d.tick)), "event": event_id,
		"kind": &"loot", "qty": qty, "weapon": StringName(source.get("weapon", &""))}
	var res: Dictionary = d.report_attack(s, evt)
	if _attack_result_publishable(res):
		var publish_evt := {"attacker_key": attacker_entity, "attacker": a.actor, "ship": a.get("ship", &""),
			"target": target_id, "victim_org": t.actor, "well": well, "tick": int(evt.tick), "qty": qty,
			"weapon": source.get("weapon", &"")}
		_publish_merchant_attack(well, res, publish_evt, int(evt.tick))
	return res

# ---------------------------------------------------------------------------
# 快照（只保存实体绑定；宿主订阅与已处理序号由世界运行时重连后重建）

func snapshot() -> Dictionary:
	return {"version": ADAPTER_VERSION, "bindings": bindings.duplicate(true), "ship_entities": ship_entities.duplicate(true),
		"loot_serial": loot_serial}

func restore(s: UniverseState, data: Dictionary) -> bool:
	if not data is Dictionary or int(data.get("version", 0)) != ADAPTER_VERSION:
		return false
	if not data.get("bindings", null) is Dictionary or not data.get("ship_entities", null) is Dictionary:
		return false
	var loaded := {}
	for key in data.bindings:
		var row: Variant = data.bindings[key]
		if not row is Dictionary or not row.get("entity", null) is StringName or not row.get("actor", null) is StringName:
			return false
		if not row.get("ship", null) is StringName or not row.get("convoy", null) is StringName \
				or not row.get("target_class", null) is StringName or not row.get("merchant", null) is bool:
			return false
		loaded[StringName(row.entity)] = (row as Dictionary).duplicate(true)
	var ships := {}
	for key in data.ship_entities:
		ships[StringName(key)] = StringName(data.ship_entities[key])
	if s != null:
		_state_ref = weakref(s)
	detach_all()
	bindings = loaded
	ship_entities = ships
	loot_serial = maxi(0, int(data.get("loot_serial", 0)))
	processed.clear()
	return true
