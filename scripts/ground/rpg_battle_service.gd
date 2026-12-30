class_name RpgBattleService
extends RefCounted

## 多井真实物理战场的会话级服务：按井持有 BattlefieldHost，随世界绝对 tick 一起推进。
## 共享接口约定：无参 new()；setup(s)；advance(s, tick)；snapshot()；restore(s, data)。
## 不直接依赖 UniverseState / RpgWorldRuntime 类型：s 可为任意带 wells/字段的对象或 null。
## 单机会话通过 RpgBattleService.of(s) 取唯一实例：在 SceneTree.root 下挂 RpgBattleHosts 与
## 唯一 60Hz 时钟驱动；世界运行时接管时钟时设 externally_driven = true 并由外部调用 advance(s, tick)。

const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _ClockDriver := preload("res://scripts/ground/rpg_battle_clock_driver.gd")
const _WorldBridge := preload("res://scripts/ground/rpg_battle_world_bridge.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const SNAPSHOT_VERSION := 1
const META_KEY := &"battle"

static var _foreground_ref: WeakRef = null

var physics_hz: int = 60
var externally_driven: bool = false
var now_tick: int = -1
var last_error: String = ""

var _state_ref: WeakRef = null
var _container: Node = null
var _driver: Node = null
var _hosts: Dictionary = {}
var _accumulator: float = 0.0
var _foreground_host: BattlefieldHost = null
var _foreground_well: StringName = &""
## 同绝对 tick 去重：已完成 tick 不重复同步宿主；恢复、进井/新宿主与同 tick 观测通过显式 resync 例外放行。
var _resync_all: bool = false
var _resync_wells: Dictionary = {}
## 本实例已从检查点恢复的井（供场景跳过旧的 saved_flight["battle"] 二次恢复）。
var _restored_wells: Dictionary = {}


## 显式请求下一次 advance_clock 在已完成的同一绝对 tick 上仍执行一次桥接同步（恢复/进井/同 tick 观测）。
func request_resync(well_id: StringName = &"") -> void:
	if well_id.is_empty():
		_resync_all = true
		_resync_wells.clear()
	else:
		_resync_wells[well_id] = true


func resync_requested() -> bool:
	return _resync_all or not _resync_wells.is_empty()


func was_restored(well_id: StringName) -> bool:
	return _restored_wells.has(String(well_id))


func _hosts_behind(target_tick: int) -> bool:
	for well_id in _hosts.keys():
		var host: BattlefieldHost = _hosts.get(well_id)
		if is_instance_valid(host) and host.layer != BattlefieldHost.Layer.L3 and host.world_tick < target_tick:
			return true
	return false


## 单机会话入口：同一 UniverseState 只返回同一服务；首次创建时安装容器与 60Hz 驱动。
static func of(s: Variant) -> RpgBattleService:
	if s == null or not (s is Object):
		return null
	var holder := s as Object
	if holder.has_meta(META_KEY):
		var existing: Variant = holder.get_meta(META_KEY)
		if existing != null and existing is Object and is_instance_valid(existing):
			return existing as RpgBattleService
	var direct: Variant = holder.get("battle")
	if direct is RpgBattleService and is_instance_valid(direct):
		holder.set_meta(META_KEY, direct)
		return direct
	var service := RpgBattleService.new()
	service.setup(s)
	holder.set_meta(META_KEY, service)
	service._ensure_driver()
	return service


func setup(s: Variant = null) -> bool:
	_state_ref = weakref(s) if s != null and s is Object else null
	last_error = ""
	return true


func state() -> Variant:
	return _state_ref.get_ref() if _state_ref != null else null


func set_container(node: Node) -> void:
	if node != null and is_instance_valid(node):
		_container = node


func _ensure_container() -> Node:
	if _container != null and is_instance_valid(_container):
		return _container
	var s: Variant = state()
	if s != null and s is Object:
		var provided: Variant = (s as Object).get("battle_parent")
		if provided is Node and is_instance_valid(provided):
			_container = provided as Node
			return _container
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var root := (loop as SceneTree).root
		_container = root.get_node_or_null("RpgBattleHosts")
		if _container == null:
			_container = Node.new()
			_container.name = "RpgBattleHosts"
			root.add_child(_container)
	return _container


func _ensure_driver() -> void:
	if _driver != null and is_instance_valid(_driver):
		return
	if not (Engine.get_main_loop() is SceneTree):
		return
	var container := _ensure_container()
	if container == null:
		return
	_driver = _ClockDriver.new()
	_driver.name = "BattleClockDriver"
	_driver.set("service_ref", weakref(self))
	_driver.set("state_ref", weakref(state()) if state() != null else null)
	container.add_child(_driver)


## 建井或取已有井宿主。宿主立即进入场景树，随后可 spawn_ship / spawn_station。
func create_host(well_id: StringName, observed: bool = false, parent: Node = null) -> BattlefieldHost:
	if _hosts.has(well_id):
		var existing: BattlefieldHost = _hosts[well_id]
		if is_instance_valid(existing):
			return existing
		_hosts.erase(well_id)
	var host := _Host.new(well_id)
	host.physics_hz = physics_hz
	host.set_observed(observed)
	host.presentation_muted = not observed
	var attach_to: Node = parent if parent != null and is_instance_valid(parent) else _ensure_container()
	if attach_to != null:
		attach_to.add_child(host)
	host.set_meta(&"battle_service", weakref(self))
	_hosts[well_id] = host
	return host


func get_host(well_id: StringName) -> BattlefieldHost:
	if not _hosts.has(well_id):
		return null
	var host: BattlefieldHost = _hosts[well_id]
	if not is_instance_valid(host):
		_hosts.erase(well_id)
		return null
	return host


func has_host(well_id: StringName) -> bool:
	return get_host(well_id) != null


func remove_host(well_id: StringName) -> void:
	var host := get_host(well_id)
	_hosts.erase(well_id)
	if host != null:
		if _foreground_host == host:
			_foreground_host = null
			_foreground_well = &""
			if _foreground_ref != null and _foreground_ref.get_ref() == host:
				_foreground_ref = null
		if host.is_inline_world():
			host.demote_to_viewport_world()
		host.queue_free()


func clear() -> void:
	for well_id in _hosts.keys():
		var host: BattlefieldHost = _hosts[well_id]
		if is_instance_valid(host):
			if host.is_inline_world():
				host.demote_to_viewport_world()
			host.queue_free()
	_hosts.clear()
	_foreground_host = null
	_foreground_well = &""
	_restored_wells.clear()
	if _foreground_ref != null and _foreground_ref.get_ref() == null:
		_foreground_ref = null


func host_ids() -> Array:
	return _hosts.keys()


func host_count() -> int:
	return _hosts.size()


func foreground_root() -> Node2D:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return null
	var root := (loop as SceneTree).root
	var node := root.get_node_or_null("RpgBattleForeground") as Node2D
	if node == null:
		node = Node2D.new()
		node.name = "RpgBattleForeground"
		root.add_child(node)
	return node


func foreground_host() -> BattlefieldHost:
	if _foreground_host != null and is_instance_valid(_foreground_host):
		return _foreground_host
	return null


## 取/建当前观察井的前景宿主：唯一一个井的物理根挂在主视口世界，供场景渲染、输入、传送门和防务桥梁使用。
## 切到别的井时旧前景宿主收回自己的 SubViewport（保留舰船/资源/战斗持续在后台 L1/L2）；换会话/读档时释放旧会话宿主。
func ensure_foreground_host(well_id: StringName, parent: Node2D = null) -> BattlefieldHost:
	# 进井/提升前景观察宿主属于同 tick 同步的显式例外。
	request_resync(well_id)
	if _foreground_host != null and is_instance_valid(_foreground_host) and _foreground_host.well_id == well_id:
		return _foreground_host
	var host := get_host(well_id)
	if host == null:
		host = _Host.new(well_id)
		host.physics_hz = physics_hz
		var container := _ensure_container()
		if container != null:
			container.add_child(host)
		host.set_meta(&"battle_service", weakref(self))
		_hosts[well_id] = host
	# 另一个服务/会话可能在前景根留下旧宿主：会话不同直接释放，同一服务则降级回自己的后台世界。
	var previous: Variant = _foreground_ref.get_ref() if _foreground_ref != null else null
	if previous != null and is_instance_valid(previous) and previous != host:
		var old_host := previous as BattlefieldHost
		var old_service_ref: Variant = old_host.get_meta(&"battle_service", null)
		var old_service: Variant = old_service_ref.get_ref() if old_service_ref is WeakRef else null
		if old_service == self:
			old_host.demote_to_viewport_world()
		else:
			if old_service != null and is_instance_valid(old_service):
				old_service._hosts.erase(old_host.well_id)
				if old_service._foreground_host == old_host:
					old_service._foreground_host = null
					old_service._foreground_well = &""
			# 前景根的物理根已挂到 RpgBattleForeground，不是宿主子节点；先收回自己的 SubViewport 再释放宿主，避免遗留幽灵物理根。
			old_host.demote_to_viewport_world()
			old_host.queue_free()
	var target_parent: Node2D = parent if parent != null and is_instance_valid(parent) else foreground_root()
	host.promote_to_main_world(target_parent)
	host.set_observed(true)
	_foreground_host = host
	_foreground_well = well_id
	_foreground_ref = weakref(host)
	return host


## 唯一权威固定步：把经过的真实时间累积成 1/60 整数步并推进所有井；世界运行时接管时返回 0。
func step(s: Variant = null, delta: float = 0.0) -> int:
	if externally_driven:
		return 0
	if not is_finite(delta) or delta <= 0.0:
		return 0
	if _state_ref == null and s != null and s is Object:
		setup(s)
	var dt := 1.0 / float(maxi(1, physics_hz))
	_accumulator = minf(_accumulator + delta, dt * 8.0)
	var advanced_count := 0
	while _accumulator + 0.000001 >= dt:
		_accumulator -= dt
		now_tick += 1
		# 与权威时钟驱动同用 catch-up：新井首步落在当前绝对步，已有井逐 tick 补齐；不会因跨井切换误报迟到。
		advanced_count += advance_clock(s, now_tick)
	return advanced_count


## 世界时钟入口：每个活动井本 tick 只推进一次；返回实际推进的井数。
func advance(_s: Variant, tick: int) -> int:
	var advanced_count := 0
	for well_id in _hosts.keys():
		var host: BattlefieldHost = _hosts[well_id]
		if not is_instance_valid(host):
			continue
		if host.advance_to(tick):
			advanced_count += 1
	if advanced_count > 0 and tick > now_tick:
		now_tick = tick
	return advanced_count


## 跟随会话权威时钟（UniverseState.absolute_tick）：把每个井补齐到 target；新井首步直接落在当前绝对步。
## 只有一次跳跃超过 MAX_CATCHUP 步（暂停/读档跨度）时才把宿主时钟重定位到 target-1，避免一次推进数百步。
const MAX_CATCHUP_STEPS := 600

## 原生世界运行时 ⇄ 战场宿主桥（商船/防务舰/海盗物理实体化、姿态回写、L2/L3 交接）。
func world_bridge() -> RefCounted:
	var s: Variant = state()
	if s == null or not (s is Object):
		return null
	return _WorldBridge.of(s, self)


## 客户端/非权威端不推进：externally_driven 由房主/世界运行时设 true；客户端不要实例化权威重力井场景。
## 同一绝对 tick 已完成时直接返回 0（不重跑桥接/宿主同步）；只有恢复、进井/新宿主与同 tick 观测显式 resync 例外。
func advance_clock(_s: Variant, target_tick: int) -> int:
	if target_tick < 0:
		return 0
	if target_tick < now_tick:
		return 0
	var resync := _resync_all or not _resync_wells.is_empty()
	if target_tick == now_tick and not resync and not _hosts_behind(target_tick):
		return 0
	_resync_all = false
	_resync_wells.clear()
	var bridge: RefCounted = world_bridge()
	if bridge != null and bridge.has_method(&"sync_before_tick"):
		bridge.call(&"sync_before_tick", _s, target_tick, resync)
	var advanced_count := advance_hosts_to(target_tick)
	if bridge != null and bridge.has_method(&"sync_after_tick"):
		bridge.call(&"sync_after_tick", _s, target_tick, resync)
	if target_tick > now_tick:
		now_tick = target_tick
	return advanced_count


## 只推进宿主物理步（不经过世界桥）：供隔离场景测试/外部时钟停用时兜底，或由世界桥前后包裹。
func advance_hosts_to(target_tick: int) -> int:
	if target_tick < 0:
		return 0
	var advanced_count := 0
	var keys: Array = _hosts.keys()
	for well_id in keys:
		var host: BattlefieldHost = _hosts.get(well_id)
		if not is_instance_valid(host):
			continue
		if host.layer == BattlefieldHost.Layer.L3:
			continue
		if host.world_tick >= target_tick:
			continue
		if host.world_tick < 0:
			if host.advance_to(target_tick):
				advanced_count += 1
			continue
		var gap := target_tick - host.world_tick
		if gap > MAX_CATCHUP_STEPS:
			host.resync_world_tick(target_tick - 1)
		for tick in range(host.world_tick + 1, target_tick + 1):
			if host.advance_to(tick):
				advanced_count += 1
			else:
				break
	if target_tick > now_tick:
		now_tick = target_tick
	return advanced_count


## 远程玩家舰的明确初始舰型配置（只读查询，每次返回独立副本；可经 host.spawn_ship 的 loadout 选项或 ship.loadout 使用）。
static func default_player_loadout(ship_id: StringName = &"starter_fighter") -> ShipLoadout:
	return RpgCatalog.make_initial_loadout(ship_id)


## 舰船装配/武器/散热纯数据快照（供联网来宾呈现与测试；只读，不推进不唤醒）。
## 协议仅允许纯数据：Dictionary/Array/String/StringName/int/float/bool，不含 Resource/Object/Color。
static func ship_combat_snapshot(ship: Ship) -> Dictionary:
	if ship == null:
		return {}
	var loadout_id := String(ship.get_meta(&"loadout_id", &""))
	var ship_class := String(ship.get_meta(&"ship_class", ship.get_meta(&"battle_role", &"")))
	var hull_name := String(ship.get_meta(&"hull_name", loadout_id))
	var weapons: Array[Dictionary] = []
	for i in range(4):
		var slot: WeaponSlot = ship.weapon_slots[i] if i < ship.weapon_slots.size() else null
		var weapon: Weapon = slot.weapon if slot != null and is_instance_valid(slot) and is_instance_valid(slot.weapon) else null
		if weapon == null:
			weapons.append({"slot": i, "present": false, "ready": false})
			continue
		var kind_name := "projectile"
		var max_range := 0.0
		var def: WeaponLoadout = null
		if ship.loadout != null and i < ship.loadout.weapons.size():
			def = ship.loadout.weapons[i]
		if def != null:
			max_range = def.max_range
			match def.kind:
				WeaponLoadout.Kind.LASER:
					kind_name = "laser"
				WeaponLoadout.Kind.MELEE:
					kind_name = "melee"
				WeaponLoadout.Kind.MISSILE:
					kind_name = "missile"
				_:
					kind_name = "projectile"
		elif weapon is LaserWeapon:
			kind_name = "laser"
		elif weapon is MeleeWeapon:
			kind_name = "melee"
		elif weapon is MissileWeapon:
			kind_name = "missile"
		var ready := bool(weapon.can_fire) and bool(weapon.has_ammo_for_shot()) and not ship.overheated
		weapons.append({
			"slot": i, "present": true, "kind": kind_name, "kind_id": int(def.kind) if def != null else 0,
			"display_name": String(weapon.get("display_name")) if weapon.get("display_name") != null else "",
			"ammo": int(weapon.ammo), "ammo_max": int(weapon.max_ammo), "ammo_cost": int(weapon.ammo_cost),
			"ammo_regen_per_sec": float(weapon.ammo_regen_per_sec), "ready": ready,
			"cooldown": float(weapon.cooldown), "cooldown_left": float(weapon.cooldown_left),
			"overheated": bool(ship.overheated), "max_range": max_range,
			"infinite_ammo": bool(ship.infinite_ammo),
		})
	var capacity := maxf(ship.heat_capacity, 1.0)
	return {
		"loadout_id": loadout_id,
		"loadout": {"ship_class": ship_class, "hull_name": hull_name, "loadout_id": loadout_id, "weapons": weapons},
		"weapons": weapons,
		"heat_ratio": float(ship.heat_ratio),
		"cooling_ratio": clampf(float(ship.cooling_remaining) / capacity, 0.0, 1.0),
		"weapons_armed": bool(ship.weapons_armed),
		"infinite_ammo": bool(ship.infinite_ammo),
	}


## 按井真实舰船快照（供联网按井快照/外部只读查询）：不推进、不唤醒。
func well_entities(well_id: StringName) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var host := get_host(well_id)
	if host == null:
		return out
	for item in host.ships():
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null:
			continue
		var role := StringName(ship.get_meta(&"battle_role", &""))
		var row := {
			"entity_key": String(_Scope.entity_id_of(ship)),
			"name": String(ship.name),
			"well_id": String(well_id),
			"role": String(role),
			"team_id": ship.team_id,
			"position": ship.position,
			"velocity": ship.velocity,
			"rotation": ship.rotation_node.rotation if ship.rotation_node != null else ship.rotation,
			"hp": ship.hp,
			"hp_max": ship.hp_max,
			"shield": ship.shield,
			"shield_max": ship.shield_max,
			"is_dead": ship.is_dead,
			"is_player": ship.use_player_pilot or _Scope.entity_id_of(ship) == &"player",
			"infinite_ammo": ship.infinite_ammo,
			"weapons_armed": ship.weapons_armed,
			"entity_id": ship.get_instance_id(),
		}
		row.merge(ship_combat_snapshot(ship), true)
		out.append(row)
	return out


func well_snapshot(well_id: StringName) -> Dictionary:
	var host := get_host(well_id)
	if host == null:
		return {"well_id": String(well_id), "exists": false, "entities": []}
	return {
		"exists": true,
		"well_id": String(well_id),
		"world_tick": host.world_tick,
		"step_count": host.step_count,
		"layer": host.layer,
		"layer_name": host.layer_name(),
		"observed": host.observed,
		"event_seq": host.last_event_seq(),
		"projectiles": host.projectile_pool.kinetic_count() if host.projectile_pool != null else 0,
		"missiles": host.missile_batch.live_count_total() if host.missile_batch != null else 0,
		"entities": well_entities(well_id),
	}


## 远程/外部驾驶员替换（联机权威端把校验后的 ShipCommand 源换成 Pilot 包装）：
## 仅替换驾驶员，不移除舰船；找不到返回 false。
func set_ship_command_source(well_id: StringName, entity_key: StringName, pilot: Pilot) -> bool:
	var host := get_host(well_id)
	if host == null:
		return false
	for item in host.ships():
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == entity_key:
			ship.set_command_source(pilot)
			return true
	return false


func advance_host(well_id: StringName, tick: int) -> bool:
	var host := get_host(well_id)
	var advanced := host.advance_to(tick) if host != null else false
	if advanced and tick > now_tick:
		now_tick = tick
	return advanced


## 读档/直接恢复宿主后把服务时钟抬到宿主当前步，避免下一步被“迟到 tick”拒绝。
func sync_clock_to_hosts() -> void:
	request_resync()
	var highest := now_tick
	for well_id in _hosts.keys():
		var host: BattlefieldHost = _hosts[well_id]
		if is_instance_valid(host) and host.world_tick > highest:
			highest = host.world_tick
	now_tick = highest


func snapshot() -> Dictionary:
	var rows := {}
	for well_id in _hosts.keys():
		var host: BattlefieldHost = _hosts[well_id]
		if is_instance_valid(host):
			rows[String(well_id)] = host.snapshot_state()
	return {
		"version": SNAPSHOT_VERSION,
		"physics_hz": physics_hz,
		"now_tick": now_tick,
		"accumulator": _accumulator,
		"foreground_well": String(_foreground_well),
		"hosts": rows,
	}


## 把检查点写回已有宿主；舰船节点及其持久 ID 由世界运行时重建，本函数只恢复宿主内状态。
func restore(s: Variant, data: Dictionary) -> bool:
	last_error = ""
	if s != null:
		setup(s)
	if data.is_empty() or int(data.get("version", 0)) != SNAPSHOT_VERSION:
		last_error = "unsupported battle snapshot"
		return false
	var rows: Variant = data.get("hosts", {})
	if not (rows is Dictionary):
		last_error = "invalid hosts"
		return false
	var ok := true
	var bridge: RefCounted = null
	if s != null and s is Object:
		bridge = world_bridge()
	for key in (rows as Dictionary):
		var well_id := StringName(String(key))
		var host := get_host(well_id)
		var created := false
		if host == null:
			host = create_host(well_id)
			created = true
		var row: Variant = (rows as Dictionary)[key]
		if not (row is Dictionary):
			last_error = "invalid host row for well %s" % String(well_id)
			ok = false
			continue
		# 先用原生世界与持久 ID 把本井实体物化（商船/防务舰/海盗），再把检查点写回宿主；
		# 场景玩家/巡逻与来宾端口舰船稍后 spawn_ship 时由宿主 pending 行补写，避免先恢复后被清空或重复生成。
		if created and bridge != null and s != null and bridge.has_method(&"materialize_host") and host.ships().is_empty():
			bridge.call(&"materialize_host", host)
		if not host.restore_state(row as Dictionary):
			last_error = "restore failed for well %s: %s" % [String(well_id), host.last_error]
			ok = false
		else:
			_restored_wells[String(well_id)] = true
			if created and s != null:
				# 旧会话的观察者 ID 在新进程无效，清空订阅；当前场景进井后会重新 enter_observer。
				host.subscribers.clear()
	if data.has("now_tick"):
		now_tick = int(data.get("now_tick", -1))
		_accumulator = float(data.get("accumulator", 0.0))
	if data.has("foreground_well"):
		_foreground_well = StringName(String(data.get("foreground_well", "")))
	sync_clock_to_hosts()
	_resync_all = true
	if bridge == null:
		bridge = world_bridge()
	if bridge != null and bridge.has_method(&"invalidate"):
		bridge.call(&"invalidate")
	return ok
