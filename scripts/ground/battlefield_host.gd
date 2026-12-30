class_name BattlefieldHost
extends Node

## 单个重力井的独立真实物理战场宿主（计划 6.1–6.3、6.10）。
## 每个宿主自带 SubViewport（独立 World2D）、名册、弹池、导弹批次、表现接收器和逐井状态；
## 由外部世界时钟调用 advance_to(tick) 以绝对 60Hz 整数步推进，不依赖全局 current_scene。
## 街机 Ground 不创建也不引用本类，行为保持不变。

signal advanced(tick: int)
signal damage_recorded(event: Dictionary)
signal combatant_died(event: Dictionary)
signal layer_changed(well_id: StringName, layer: int)

enum Layer { L0, L1, L2, L3 }

const _Roster := preload("res://scripts/ground/combat_roster.gd")
const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")
const _MissileBatch := preload("res://scripts/entity/ship/missile_batch.gd")
const _LaserVfxBatch := preload("res://scripts/vfx/laser_vfx_batch.gd")
const _PresentationSink := preload("res://scripts/ground/battle_presentation_sink.gd")
const _WellRoot := preload("res://scripts/ground/battle_well_root.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _Replay := preload("res://scripts/debug/combat_replay.gd")

## 首轮参数（计划 6.2 / 6.3）：L1 保留 30 秒，L2 连续安全 10 秒回 L3。
const L1_RETENTION_STEPS := 1800
const SAFE_STEPS_FOR_L3 := 600
const DEFAULT_PHYSICS_HZ := 60
const MAX_EVENT_HISTORY := 20000

var well_id: StringName = &""
## 已完成的最后一个绝对世界步；-1 表示尚未推进。迟到/重复 tick 会被拒绝。
var world_tick: int = -1
var step_count: int = 0
var physics_hz: int = DEFAULT_PHYSICS_HZ
## 宿主内实体跳过自身引擎步进，由本宿主显式调用 step_battle。
var manual_stepping: bool = true
## 无人观察（L1/L2）为 true：关闭声音、爆炸与粒子，只保留物理和命中。
var presentation_muted: bool = true
var observed: bool = false
var layer: int = Layer.L0
var subscribers: Dictionary = {}
var safe_steps: int = 0
var last_error: String = ""

var roster: CombatRoster
var viewport: SubViewport
var well_root: BattleWellRoot
var entities_root: Node2D
var projectile_pool: ProjectilePool
var missile_batch
var laser_vfx_batch
## 可选交战规则闸门（防务桥接）：命中前复核当前禁令；选敌时过滤非法目标。
## 回调签名：damage_gate(target: Object, source: Dictionary) -> bool；target_gate(attacker: Combatant或null, candidate: Combatant) -> bool。
var damage_gate: Callable = Callable()
var target_gate: Callable = Callable()
var defense_bridge: Variant = null
## 站炮/建筑开火方在防务系统中的主体键（如站点公司/政府）；为空时桥接放行站炮默认目标。
var station_actor_key: StringName = &""

var _ships: Array[Ship] = []
var _stations: Array[SpaceStation] = []
var _turrets: Array[StationTurret] = []
var _presentation_sink
var _presentation_batch
## 前景观察模式：well_root 直接挂在主视口世界（由 GravityWellGround 场景观察），而不是休眠用 SubViewport。
var inline_world: bool = false
var _inline_parent: Node = null
## 场景侧也把自己的表现属性（laser_vfx_batch）指向当前井；切观察状态时一并切换。
var _scene_roots: Array[Node] = []
var _event_seq: int = 0
var _attack_serial: int = 0
var _events: Array[Dictionary] = []
var _deaths: Array[Dictionary] = []
var _pending_combatants: Array[Combatant] = []
## 读档恢复时尚未实体化的舰船检查点行（持久键 -> ships 行），在 spawn_ship 时补写。
var _pending_ship_rows: Dictionary = {}
## 读档恢复时旧实例 ID -> 持久键，等对应舰船重建后重映射导弹/弹丸/事件引用。
var _pending_entity_remap: Dictionary = {}
var _last_combat_tick: int = -1
var _threat_remaining: int = 0
var _l1_remaining: int = 0
var _resume_pending: bool = false


func _init(p_well_id: StringName = &"") -> void:
	well_id = p_well_id
	name = "BattlefieldHost_%s" % String(p_well_id) if not p_well_id.is_empty() else "BattlefieldHost"
	add_to_group(&"battle_host")
	_build()


func _build() -> void:
	viewport = SubViewport.new()
	viewport.name = "WorldViewport"
	viewport.size = Vector2i(64, 64)
	viewport.disable_3d = true
	viewport.gui_disable_input = true
	viewport.handle_input_locally = false
	# 多井后台井不渲染到屏幕；L0 画面由后续观察者接管同一实例。
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(viewport)

	well_root = _WellRoot.new()
	well_root.name = "WellRoot"
	well_root.add_to_group(&"ground")
	well_root.set("battle_host", self)
	viewport.add_child(well_root)

	roster = _Roster.new()
	roster.owning_host = self
	projectile_pool = _Pool.new()
	projectile_pool.name = "ProjectilePool"
	well_root.add_child(projectile_pool)

	entities_root = Node2D.new()
	entities_root.name = "Entities"
	# 太空站本体的传送门辉光/炮塔在 z=1/2，舰船必须压在站体装饰之上，但仍低于弹池（z=8）与黑洞（z=10）。
	entities_root.z_index = 3
	well_root.add_child(entities_root)

	missile_batch = _MissileBatch.new()
	missile_batch.name = "MissileBatch"
	well_root.add_child(missile_batch)

	_presentation_sink = _PresentationSink.new()
	well_root.set("combat_roster", roster)
	well_root.set("projectile_pool", projectile_pool)
	well_root.set("missile_batch", missile_batch)
	well_root.set("laser_vfx_batch", _presentation_sink)
	laser_vfx_batch = _presentation_sink
	_Scope.bind_tree(self, self)


func step_delta() -> float:
	return 1.0 / float(maxi(1, physics_hz))


## 长时间暂停/读档后把绝对步对齐到新时钟（不补跑缺失步，下一 tick 正常推进）；由世界时钟驱动在跨度超限时调用。
func resync_world_tick(tick: int) -> void:
	if tick > world_tick:
		world_tick = tick
		last_error = ""


# ---------------------------------------------------------------------------
# 实体装配：舰船、空间站/炮台。所有配置在 add_child 之前写入，保证 _ready 看到最终参数。
# ---------------------------------------------------------------------------

func spawn_ship(ship: Ship, options: Dictionary = {}) -> Ship:
	if ship == null:
		return null
	ship.name = String(options.get("name", ship.name))
	ship.team_id = int(options.get("team", ship.team_id))
	# 只有前景观察宿主（GravityWellGround）显式声明 player=true 时才创建本地玩家驾驶员。
	ship.use_player_pilot = bool(options.get("player", false))
	ship.position = options.get("position", ship.position)
	ship.rotation = float(options.get("rotation", ship.rotation))
	ship.velocity = options.get("velocity", ship.velocity)
	if options.has("loadout") and options["loadout"] != null:
		ship.loadout = options["loadout"]
	if options.has("profile"):
		ship.npc_profile = options["profile"]
	if options.has("pilot"):
		ship.assigned_pilot = options["pilot"]
	ship.overheat_disabled = bool(options.get("overheat_disabled", ship.overheat_disabled))
	ship.infinite_ammo = bool(options.get("infinite_ammo", ship.infinite_ammo))
	ship.weapons_armed = bool(options.get("weapons_armed", ship.weapons_armed))
	if options.has("hull_tint"):
		ship.hull_tint = options["hull_tint"]
	var entity_id: StringName = StringName(String(options.get("entity_id", "")))
	if not entity_id.is_empty():
		_Scope.set_entity_id(ship, entity_id)
	if options.has("role"):
		ship.set_meta(&"battle_role", StringName(String(options["role"])))
	if options.has("meta") and options["meta"] is Dictionary:
		for key in options["meta"]:
			ship.set_meta(StringName(String(key)), options["meta"][key])
	# 入树前写入宿主 meta，让 _ready 创建的驾驶员/武器/光束立刻识别本井（随机流、手动步、表现静音）。
	ship.set_meta(_Scope.META_HOST, self)
	entities_root.add_child(ship)
	_Scope.bind_tree(ship, self)
	_register_combatant(ship)
	if not _ships.has(ship):
		_ships.append(ship)
		if not ship.died.is_connected(_on_ship_died):
			ship.died.connect(_on_ship_died.bind(ship))
	# 读档恢复：按持久键延后到场的舰船（场景玩家/巡逻/来宾端口重建等）在入场时写回检查点行，
	# 并把检查点里指向旧实例 ID 的在途导弹/弹丸归因/事件引用重映射到新实例。
	var spawned_key := _ship_key(ship)
	if not spawned_key.is_empty():
		if _pending_ship_rows.has(spawned_key):
			var pending_row: Variant = _pending_ship_rows[spawned_key]
			_pending_ship_rows.erase(spawned_key)
			if pending_row is Dictionary:
				_apply_ship_row(ship, pending_row as Dictionary)
				_refresh_ship_lasers(ship)
		_apply_pending_entity_remaps_for(spawned_key, ship.get_instance_id())
	return ship


func spawn_station(station: SpaceStation, options: Dictionary = {}) -> SpaceStation:
	if station == null:
		return null
	station.name = String(options.get("name", station.name))
	station.team_id = int(options.get("team", station.team_id))
	station.position = options.get("position", station.position)
	station.invincible = bool(options.get("invincible", true))
	station.turret_invincible = bool(options.get("turret_invincible", false))
	station.turret_infinite_ammo = bool(options.get("turret_infinite_ammo", true))
	station.portal_print = false
	station.auto_restore = false
	var entity_id: StringName = StringName(String(options.get("entity_id", "")))
	if not entity_id.is_empty():
		_Scope.set_entity_id(station, entity_id)
	station.set_meta(_Scope.META_HOST, self)
	entities_root.add_child(station)
	_Scope.bind_tree(station, self)
	# 原生 NPC blocker 与寻路仍用全树 obstacle 组；同坐标多井的站若留在组里会跨井遮挡。
	station.remove_from_group(&"obstacle")
	station.set_physics_process(false)
	station.set_process(false)
	_register_combatant(station)
	for child in station.get_children():
		if child is StationTurret:
			if not entity_id.is_empty() and _Scope.entity_id_of(child).is_empty():
				_Scope.set_entity_id(child, StringName("%s/%s" % [String(entity_id), String(child.name)]))
			_register_combatant(child as StationTurret)
			(child as StationTurret).set_physics_process(false)
	if not _stations.has(station):
		_stations.append(station)
	return station


func add_turret(turret: StationTurret, options: Dictionary = {}) -> StationTurret:
	if turret == null:
		return null
	turret.name = String(options.get("name", turret.name))
	turret.team_id = int(options.get("team", turret.team_id))
	turret.position = options.get("position", turret.position)
	turret.invincible = bool(options.get("invincible", false))
	turret.infinite_ammo = bool(options.get("infinite_ammo", true))
	var entity_id: StringName = StringName(String(options.get("entity_id", "")))
	if not entity_id.is_empty():
		_Scope.set_entity_id(turret, entity_id)
	turret.set_meta(_Scope.META_HOST, self)
	entities_root.add_child(turret)
	_Scope.bind_tree(turret, self)
	turret.set_physics_process(false)
	_register_combatant(turret)
	if not _turrets.has(turret):
		_turrets.append(turret)
	return turret


## 其他可攻击单位（建筑、独立炮台）注册入口；调用方负责入树并绑定宿主 meta 前置条件。
func register_combatant(combatant: Combatant) -> void:
	if combatant == null:
		return
	if not combatant.has_meta(_Scope.META_HOST):
		_Scope.bind_tree(combatant, self)
	combatant.set_physics_process(false)
	_register_combatant(combatant)


## 接纳场景内（主视口世界）的空间站及其炮台进入本井名册与手动固定步；用于 GravityWellGround 保留场景站体/传送门。
func adopt_scene_station(station: SpaceStation, root: Node = null) -> SpaceStation:
	if station == null or not is_instance_valid(station):
		return null
	if root != null and is_instance_valid(root) and not _scene_roots.has(root):
		_scene_roots.append(root)
	_Scope.bind_tree(station, self)
	station.remove_from_group(&"obstacle")
	station.set_physics_process(false)
	station.set_process(false)
	_register_combatant(station)
	for child in station.get_children():
		if child is StationTurret:
			if _Scope.entity_id_of(child).is_empty():
				var station_key := _Scope.entity_id_of(station)
				if not station_key.is_empty():
					_Scope.set_entity_id(child, StringName("%s/%s" % [String(station_key), String(child.name)]))
			_register_combatant(child as StationTurret)
			(child as StationTurret).set_physics_process(false)
	if not _stations.has(station):
		_stations.append(station)
	return station


func adopt_scene_root(root: Node) -> void:
	if root != null and is_instance_valid(root) and not _scene_roots.has(root):
		_scene_roots.append(root)
		_Scope.bind_tree(root, self)


func _register_combatant(combatant: Combatant) -> void:
	if combatant == null or not is_instance_valid(combatant):
		return
	if not combatant.is_inside_tree():
		# 宿主在入树前装配时先记下，首步前统一同步注册，避免依赖延迟回调。
		if not _pending_combatants.has(combatant):
			_pending_combatants.append(combatant)
		return
	roster.register(combatant)


func _flush_pending_combatants() -> void:
	if _pending_combatants.is_empty():
		return
	for i in range(_pending_combatants.size() - 1, -1, -1):
		var combatant := _pending_combatants[i]
		if not is_instance_valid(combatant) or combatant.is_queued_for_deletion():
			_pending_combatants.remove_at(i)
			continue
		if combatant.is_inside_tree():
			roster.register(combatant)
			_pending_combatants.remove_at(i)


## 把舰船从本井移除（玩家离场/靠泊/跃迁时随观察场景撤离，不再作为本井 L1 幽灵舰保留）。
func remove_ship(ship: Ship, free_node: bool = true) -> void:
	if ship == null or not is_instance_valid(ship):
		return
	_ships.erase(ship)
	if roster != null:
		roster.unregister(ship)
	var parent := ship.get_parent()
	if parent != null:
		parent.remove_child(ship)
	if free_node:
		ship.queue_free()


func _on_ship_died(_ship: Ship) -> void:
	_last_combat_tick = world_tick


func next_attack_serial() -> int:
	_attack_serial += 1
	return _attack_serial


func allows_damage(target: Object, source: Variant) -> bool:
	if not damage_gate.is_valid():
		return true
	return bool(damage_gate.call(target, source))


func allows_target(attacker: Combatant, candidate: Combatant) -> bool:
	if not target_gate.is_valid() or candidate == null:
		return true
	return bool(target_gate.call(attacker, candidate))


# ---------------------------------------------------------------------------
# 推进与层级
# ---------------------------------------------------------------------------

## 推进到绝对世界步 tick。必须逐 tick 连续调用；重复或迟到的 tick 返回 false 且不重复结算。
func advance_to(tick: int) -> bool:
	if tick <= world_tick:
		return false
	if layer == Layer.L3:
		return false
	if world_tick >= 0 and tick != world_tick + 1:
		if _resume_pending:
			world_tick = tick - 1
			_resume_pending = false
		else:
			last_error = "non-consecutive tick %d after %d" % [tick, world_tick]
			push_error("BattlefieldHost(%s): %s" % [String(well_id), last_error])
			return false
	elif _resume_pending:
		_resume_pending = false
	world_tick = tick
	_step_once(step_delta())
	step_count += 1
	_after_step()
	advanced.emit(tick)
	return true


func _step_once(dt: float) -> void:
	_flush_pending_combatants()
	# 与街机固定步同序：先弹池，再舰船（含各自武器/光束），再站与炮台，最后导弹批次。
	projectile_pool.tick(dt)
	for ship in _ships:
		if is_instance_valid(ship) and not ship.is_dead:
			ship.step_battle(dt)
	for station in _stations:
		if is_instance_valid(station):
			station.step_battle(dt)
	for turret in _turrets:
		if is_instance_valid(turret) and not turret.is_destroyed:
			turret.step_battle(dt)
	missile_batch.step_battle(dt)


func _after_step() -> void:
	roster.flush()
	_prune_lists()
	if _threat_remaining > 0:
		_threat_remaining -= 1
	var danger := danger_active()
	if danger:
		safe_steps = 0
	else:
		safe_steps += 1
	# 原生世界运行时桥接管井层时（L0/L1/L2/L3 由原生报告驱动），宿主不再自行做 L1 到期/L2→L3 切换。
	if has_meta(&"bridge_layer_control"):
		return
	if layer == Layer.L1:
		_l1_remaining -= 1
		if _l1_remaining <= 0:
			_l1_remaining = 0
			if danger or safe_steps < SAFE_STEPS_FOR_L3:
				_set_layer(Layer.L2)
			else:
				_set_layer(Layer.L3)
	elif layer == Layer.L2:
		if not danger and safe_steps >= SAFE_STEPS_FOR_L3:
			_set_layer(Layer.L3)


func _prune_lists() -> void:
	for i in range(_ships.size() - 1, -1, -1):
		if not is_instance_valid(_ships[i]) or _ships[i].is_dead:
			# 已毁舰保留到实际释放；先移出推进列表，名册由其 _exit_tree / 状态通知清理。
			_ships.remove_at(i)
	for i in range(_stations.size() - 1, -1, -1):
		if not is_instance_valid(_stations[i]):
			_stations.remove_at(i)
	for i in range(_turrets.size() - 1, -1, -1):
		if not is_instance_valid(_turrets[i]):
			_turrets.remove_at(i)
	for i in range(_scene_roots.size() - 1, -1, -1):
		if not is_instance_valid(_scene_roots[i]):
			_scene_roots.remove_at(i)


## 是否仍有具体威胁：在途弹/导弹、正在持续的光束、近期真实伤害或外部接触预警。
func danger_active() -> bool:
	if _threat_remaining > 0:
		return true
	if _last_combat_tick >= 0 and world_tick - _last_combat_tick < SAFE_STEPS_FOR_L3:
		return true
	if projectile_pool != null and projectile_pool.kinetic_count() > 0:
		return true
	if missile_batch != null and int(missile_batch.live_count_total()) > 0:
		return true
	for ship in _ships:
		if not is_instance_valid(ship) or ship.is_dead:
			continue
		for slot in ship.weapon_slots:
			if is_instance_valid(slot) and is_instance_valid(slot.weapon) and slot.weapon is LaserWeapon:
				if float((slot.weapon as LaserWeapon).get("_sustain_left")) > 0.0:
					return true
	return false


func layer_name() -> String:
	match layer:
		Layer.L0:
			return "L0"
		Layer.L1:
			return "L1"
		Layer.L2:
			return "L2"
		_:
			return "L3"


func subscriber_count() -> int:
	return subscribers.size()


func add_subscriber(observer_id: Variant) -> void:
	subscribers[observer_id] = true


## 同 tick 观测/进井：通知服务在已完成 tick 上放行一次桥接同步（显式例外）。
func _request_service_resync() -> void:
	var ref: Variant = get_meta(&"battle_service", null)
	var svc: Variant = ref.get_ref() if ref is WeakRef else null
	if svc != null and is_instance_valid(svc) and (svc as Object).has_method(&"request_resync"):
		(svc as Object).call(&"request_resync", well_id)


## 玩家进入本井太空：直接接管原实例进入 L0，取消折返回收与休眠。
func enter_observer(observer_id: Variant) -> void:
	if layer == Layer.L3:
		_resume_pending = true
	subscribers[observer_id] = true
	_l1_remaining = 0
	_set_layer(Layer.L0)
	set_observed(true)
	_request_service_resync()


## 最后一位太空观察者离开：进入 L1，保留原物理实例 1800 步（30 秒），关闭画面与声音。
func leave_observer(observer_id: Variant) -> void:
	subscribers.erase(observer_id)
	if subscribers.is_empty() and layer == Layer.L0:
		_l1_remaining = L1_RETENTION_STEPS
		_set_layer(Layer.L1)
		set_observed(false)


## 外部接触预警/有效攻击命令：立即从 L3 或 L1 到期路径进入 L2。
func notify_threat() -> void:
	_threat_remaining = SAFE_STEPS_FOR_L3
	safe_steps = 0
	if layer == Layer.L3:
		_resume_pending = true
		_set_layer(Layer.L2)
	elif layer == Layer.L0:
		# L0 不需要切换；只记录威胁，便于离开后 L1 到期判定。
		pass


func l1_remaining_steps() -> int:
	return _l1_remaining if layer == Layer.L1 else 0


func _set_layer(new_layer: int) -> void:
	if layer == new_layer:
		return
	layer = new_layer
	layer_changed.emit(well_id, layer)


# ---------------------------------------------------------------------------
# 观察状态与表现隔离
# ---------------------------------------------------------------------------

## 原生世界运行时桥设置本井层（0/1/2 物理，3 休眠）；L3→物理时允许下一世界 tick 直接续上。
func set_bridge_layer(new_layer: int) -> void:
	if new_layer < Layer.L0 or new_layer > Layer.L3:
		return
	if new_layer == layer:
		return
	var was_l3 := layer == Layer.L3
	layer = new_layer
	if was_l3 and new_layer != Layer.L3:
		_resume_pending = true
	layer_changed.emit(well_id, layer)


func set_observed(on: bool) -> void:
	var was_observed := observed
	observed = on
	presentation_muted = not on
	if on:
		_ensure_presentation_batch()
		if not was_observed:
			_request_service_resync()
	else:
		_drop_presentation_batch()


func _ensure_presentation_batch() -> void:
	if _presentation_batch != null and is_instance_valid(_presentation_batch):
		return
	var batch := _LaserVfxBatch.new()
	batch.name = "LaserVfxBatch"
	well_root.add_child(batch)
	# 表现批次保持未处理，只接收 sync_beam 数据；若宿主之后嵌入渲染视口再由观察者打开。
	batch.set_process(false)
	_Scope.bind_tree(batch, self)
	_presentation_batch = batch
	_apply_presentation_target(batch)


func _drop_presentation_batch() -> void:
	if _presentation_batch != null and is_instance_valid(_presentation_batch):
		_presentation_batch.queue_free()
	_presentation_batch = null
	_apply_presentation_target(_presentation_sink)


func _apply_presentation_target(target: Variant) -> void:
	well_root.set("laser_vfx_batch", target)
	laser_vfx_batch = target
	for root in _scene_roots:
		if is_instance_valid(root):
			root.set("laser_vfx_batch", target)
	_rebind_laser_batches(target)


func _rebind_laser_batches(target: Variant) -> void:
	for ship in _ships:
		if is_instance_valid(ship):
			_rebind_subtree(ship, target)
	for station in _stations:
		if is_instance_valid(station):
			_rebind_subtree(station, target)
	for turret in _turrets:
		if is_instance_valid(turret):
			_rebind_subtree(turret, target)
	for root in _scene_roots:
		if is_instance_valid(root):
			_rebind_subtree(root, target)


func _rebind_subtree(node: Node, target: Variant) -> void:
	if node is LaserWeapon:
		(node as LaserWeapon).rebind_presentation_batch(target)
	for child in node.get_children():
		_rebind_subtree(child, target)


## 把本井物理根提升到主视口世界（前景观察，由场景渲染/输入），或收回到自己的 SubViewport（后台 L1/L2）。
## 迁移时保留舰船/导弹/激光状态；在途动能弹先导出再重灌，名册按新世界重新登记并刷新光束表现批次。
func promote_to_main_world(parent: Node2D) -> void:
	if parent == null or not is_instance_valid(parent):
		return
	inline_world = true
	_inline_parent = parent
	_reparent_well_root(parent)


func demote_to_viewport_world() -> void:
	inline_world = false
	_inline_parent = null
	_reparent_well_root(viewport)


func is_inline_world() -> bool:
	return inline_world


func _reparent_well_root(new_parent: Node) -> void:
	if well_root.get_parent() == new_parent:
		return
	var shots: Array = projectile_pool.snapshot_kinetics() if projectile_pool != null else []
	# 标记换世界期间保留 NpcPilot 的原生控制器（不因 reparent 触发 _exit_tree 而丢弃锁定/状态）。
	well_root.set_meta(&"battle_reparenting", true)
	var old_parent := well_root.get_parent()
	if old_parent != null:
		old_parent.remove_child(well_root)
	new_parent.add_child(well_root)
	well_root.remove_meta(&"battle_reparenting")
	_Scope.bind_tree(well_root, self)
	_pending_combatants.clear()
	roster.rebuild_under(entities_root)
	for station in _stations:
		if is_instance_valid(station) and station.is_inside_tree():
			_register_combatant(station)
			for child in station.get_children():
				if child is StationTurret and (child as StationTurret).is_inside_tree():
					_register_combatant(child as StationTurret)
	for turret in _turrets:
		if is_instance_valid(turret) and turret.is_inside_tree():
			_register_combatant(turret)
	if projectile_pool != null:
		projectile_pool.restore_kinetics(shots)
	var target: Variant = _presentation_batch if _presentation_batch != null and is_instance_valid(_presentation_batch) else _presentation_sink
	_apply_presentation_target(target)


func ship_count() -> int:
	return _ships.size()


func ships() -> Array[Ship]:
	return _ships.duplicate()


func station_count() -> int:
	return _stations.size()


func stations() -> Array[SpaceStation]:
	return _stations.duplicate()


# ---------------------------------------------------------------------------
# 受击源归因
# ---------------------------------------------------------------------------

## 记录一次真实伤害（扣盾/扣血）并补齐井、tick、目标、序号字段；返回完整事件。
func record_damage_event(target: Object, source: Dictionary, details: Dictionary) -> Dictionary:
	_event_seq += 1
	_last_combat_tick = world_tick
	var node := target as Node if target is Node else null
	var kind: StringName = &"unknown"
	if target is Ship:
		kind = &"ship"
	elif target is StationTurret:
		kind = &"turret"
	elif target is Building:
		kind = &"building"
	var event := {
		"seq": _event_seq,
		"well_id": well_id,
		"tick": world_tick,
		"source_kind": &"unknown",
		"confidence": "unknown",
		"attacker_id": 0,
		"attacker_name": "",
		"attacker_key": &"",
		"team": 0,
		"weapon": &"",
		"slot": -1,
		"attack_serial": 0,
		"shot_serial": 0,
		"pulse_serial": 0,
		"volley": 0,
		"volley_id": 0,
		"target_id": target.get_instance_id() if target != null and is_instance_valid(target) else 0,
		"target_name": String(node.name) if node != null else "",
		"target_key": _Scope.entity_id_of(target),
		"target_kind": kind,
	}
	if source != null:
		for key in source:
			event[key] = source[key]
	for key in details:
		event[key] = details[key]
	if node != null:
		event["target_id"] = node.get_instance_id()
		event["target_name"] = String(node.name)
		event["target_key"] = _Scope.entity_id_of(node)
	event["well_id"] = well_id
	event["tick"] = world_tick
	event["seq"] = _event_seq
	_events.append(event)
	if _events.size() > MAX_EVENT_HISTORY:
		_events = _events.slice(_events.size() - MAX_EVENT_HISTORY)
	damage_recorded.emit(event)
	if bool(event.get("lethal", false)):
		_deaths.append(event.duplicate())
		combatant_died.emit(event)
	return event


func last_event_seq() -> int:
	return _event_seq


func damage_event_count() -> int:
	return _events.size()


## 返回序号大于 since_seq 的归因事件副本（按发生时序）。
func get_damage_events(since_seq: int = 0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for event in _events:
		if int(event["seq"]) > since_seq:
			out.append(event.duplicate())
	return out


func drain_damage_events() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for event in _events:
		out.append(event.duplicate())
	_events.clear()
	return out


func deaths() -> Array[Dictionary]:
	return _deaths.duplicate(true)


# ---------------------------------------------------------------------------
# 快照/恢复（活动战场检查点）。在途导弹与正在持续的光束尚未序列化，见 battle_api.md。
# ---------------------------------------------------------------------------

func snapshot_state() -> Dictionary:
	var ship_rows: Array = []
	for ship in _ships:
		if not is_instance_valid(ship) or ship.is_dead:
			continue
		var weapon_rows: Array = []
		for slot in ship.weapon_slots:
			if not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
				weapon_rows.append({})
				continue
			var w: Weapon = slot.weapon
			var weapon_row := {
				"ammo": w.ammo,
				"cooldown_left": w.cooldown_left,
				"can_fire": w.can_fire,
				"regen_bank": w._ammo_regen_bank,
				"sustain_left": float(w.get("_sustain_left")) if w is LaserWeapon else 0.0,
				"damage_accum": float(w.get("_damage_accum")) if w is LaserWeapon else 0.0,
				"firing_team": int(w.get("_firing_team_id")) if w is LaserWeapon else -1,
			}
			if w is LaserWeapon:
				var beam_state: Dictionary = (w as LaserWeapon).export_battle_beam()
				weapon_row["beam_target"] = beam_state.get("target_position", Vector2.ZERO)
				weapon_row["pulse_serial"] = int(beam_state.get("pulse_serial", 0))
			weapon_rows.append(weapon_row)
		ship_rows.append({
			"entity_id": String(_Scope.entity_id_of(ship)),
			"name": String(ship.name),
			"team": ship.team_id,
			"position": ship.position,
			"rotation": ship.rotation,
			"rotation_node": ship.rotation_node.rotation if ship.rotation_node != null else 0.0,
			"velocity": ship.velocity,
			"hp": ship.hp,
			"shield": ship.shield,
			"since_last_hit": ship._since_last_hit,
			"cooling_remaining": ship.cooling_remaining,
			"overheated": ship.overheated,
			"weapons_armed": ship.weapons_armed,
			"weapons": weapon_rows,
			"drive": {
				"toward_direction": ship.toward_direction,
				"is_thrusting": ship.is_thrusting,
				"thrust_strength": ship.thrust_strength,
				"brake_strength": ship.brake_strength,
				"_reversing": ship._reversing,
				"_brake_only": ship._brake_only,
				"_jet_direction": ship._jet_direction,
				"_wall_contact_normal": ship._wall_contact_normal,
				"audio_power": ship.audio_power,
				"on_safe_area": ship.on_safe_area,
				"is_in_black_hole": ship.is_in_black_hole,
			},
			"pilot_state": _snapshot_pilot_state(ship),
		})
	var shots: Array = []
	if projectile_pool != null:
		shots = projectile_pool.snapshot_kinetics()
	var entity_ids := {}
	for ship in _ships:
		if not is_instance_valid(ship):
			continue
		var ship_key := _ship_key(ship)
		if not ship_key.is_empty():
			entity_ids[str(ship.get_instance_id())] = ship_key
	var projectile_shots: Array = []
	var projectile_launch_serial := 0
	if projectile_pool != null:
		var raw_shots: Variant = projectile_pool.get("_shots")
		if raw_shots is Array:
			projectile_shots = (raw_shots as Array).duplicate(true)
		projectile_launch_serial = int(projectile_pool.get("_launch_serial"))
	return {
		"well_id": String(well_id),
		"world_tick": world_tick,
		"step_count": step_count,
		"physics_hz": physics_hz,
		"layer": layer,
		"observed": observed,
		"subscribers": subscribers.keys(),
		"safe_steps": safe_steps,
		"l1_remaining": _l1_remaining,
		"event_seq": _event_seq,
		"attack_serial": _attack_serial,
		"last_combat_tick": _last_combat_tick,
		"threat_remaining": _threat_remaining,
		"ships": ship_rows,
		"projectiles": shots,
		"projectile_shots": projectile_shots,
		"projectile_launch_serial": projectile_launch_serial,
		"missiles": missile_batch.battle_snapshot() if missile_batch != null and missile_batch.has_method("battle_snapshot") else {},
		"events": _events.duplicate(true),
		"deaths": _deaths.duplicate(true),
		"entity_ids": entity_ids,
	}


func restore_state(data: Dictionary) -> bool:
	if data.is_empty():
		last_error = "empty host snapshot"
		return false
	if String(data.get("well_id", String(well_id))) != String(well_id):
		last_error = "well id mismatch"
		return false
	world_tick = int(data.get("world_tick", -1))
	step_count = int(data.get("step_count", 0))
	physics_hz = int(data.get("physics_hz", DEFAULT_PHYSICS_HZ))
	if physics_hz <= 0 or physics_hz > 1000:
		last_error = "invalid physics_hz"
		return false
	_event_seq = int(data.get("event_seq", 0))
	_attack_serial = int(data.get("attack_serial", 0))
	_last_combat_tick = int(data.get("last_combat_tick", -1))
	_threat_remaining = int(data.get("threat_remaining", 0))
	_resume_pending = false
	safe_steps = int(data.get("safe_steps", 0))
	_l1_remaining = int(data.get("l1_remaining", 0))
	var saved_layer := int(data.get("layer", Layer.L0))
	if saved_layer < Layer.L0 or saved_layer > Layer.L3:
		last_error = "invalid layer"
		return false
	layer = saved_layer
	_events.clear()
	for row in data.get("events", []):
		if row is Dictionary:
			_events.append((row as Dictionary).duplicate(true))
	_deaths.clear()
	var raw_deaths: Variant = data.get("deaths", [])
	if raw_deaths is Array:
		for row in (raw_deaths as Array):
			if row is Dictionary:
				_deaths.append((row as Dictionary).duplicate(true))
	_pending_ship_rows.clear()
	_pending_entity_remap.clear()
	var by_key := {}
	for ship in _ships:
		if is_instance_valid(ship):
			by_key[_ship_key(ship)] = ship
	var saved_ship_rows: Variant = data.get("ships", [])
	if saved_ship_rows is Array:
		for row in (saved_ship_rows as Array):
			if not (row is Dictionary):
				continue
			var key := String((row as Dictionary).get("entity_id", ""))
			if key.is_empty():
				key = String((row as Dictionary).get("name", ""))
			if by_key.has(key):
				_apply_ship_row(by_key[key] as Ship, row as Dictionary)
			else:
				# 实体尚未重建（场景玩家/巡逻或来宾端口稍后生成）：保留行，待 spawn_ship 时补写。
				_pending_ship_rows[key] = (row as Dictionary).duplicate(true)
	# 旧实例 ID → 新实例 ID：已到场的舰船立即重映射；未到场的保留待 spawn_ship 时处理。
	var new_by_key := {}
	var owner_nodes := {}
	for ship in _ships:
		if is_instance_valid(ship):
			var ship_key := _ship_key(ship)
			new_by_key[ship_key] = ship
			owner_nodes[ship_key] = ship
	if projectile_pool != null:
		projectile_pool.restore_kinetics(data.get("projectiles", []), owner_nodes)
		var live_shots: Variant = projectile_pool.get("_shots")
		if live_shots is Array:
			(live_shots as Array).clear()
			var saved_shots: Variant = data.get("projectile_shots", [])
			if saved_shots is Array:
				for shot_row in (saved_shots as Array):
					if shot_row is Dictionary:
						(live_shots as Array).append((shot_row as Dictionary).duplicate(true))
		if data.has("projectile_launch_serial"):
			projectile_pool.set("_launch_serial", int(data.get("projectile_launch_serial", 0)))
	if missile_batch != null and missile_batch.has_method("battle_restore"):
		missile_batch.battle_restore(data.get("missiles", {}))
	var saved_entity_ids: Variant = data.get("entity_ids", {})
	if saved_entity_ids is Dictionary:
		for raw_old_id in (saved_entity_ids as Dictionary):
			var old_id := int(str(raw_old_id))
			var entity_key := String((saved_entity_ids as Dictionary)[raw_old_id])
			if old_id <= 0 or entity_key.is_empty():
				continue
			if new_by_key.has(entity_key):
				_remap_entity_references(old_id, (new_by_key[entity_key] as Ship).get_instance_id())
			else:
				_pending_entity_remap[old_id] = entity_key
	subscribers.clear()
	for observer in data.get("subscribers", []):
		subscribers[observer] = true
	observed = bool(data.get("observed", not subscribers.is_empty()))
	presentation_muted = not observed
	if observed:
		_ensure_presentation_batch()
	else:
		_drop_presentation_batch()
	# 防务适配器按宿主事件序号去重：恢复后把游标抬到已恢复的最后序号，避免轮询重放旧事件。
	if defense_bridge != null and defense_bridge is Object:
		var seen: Variant = defense_bridge.get("host_events_seen")
		if seen is Dictionary:
			(seen as Dictionary)[get_instance_id()] = _event_seq
	_refresh_restored_lasers()
	return true


func _refresh_restored_lasers() -> void:
	for ship in _ships:
		if is_instance_valid(ship):
			_refresh_ship_lasers(ship)


func _refresh_ship_lasers(ship: Ship) -> void:
	if ship == null or not is_instance_valid(ship):
		return
	for slot in ship.weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon) and slot.weapon is LaserWeapon:
			(slot.weapon as LaserWeapon).refresh_battle_beam()


func _apply_ship_row(ship: Ship, row: Dictionary) -> void:
	if ship == null:
		return
	ship.position = row.get("position", ship.position)
	ship.rotation = float(row.get("rotation", ship.rotation))
	if ship.rotation_node != null:
		ship.rotation_node.rotation = float(row.get("rotation_node", ship.rotation_node.rotation))
	ship.velocity = row.get("velocity", ship.velocity)
	ship.hp = int(row.get("hp", ship.hp))
	ship.shield = float(row.get("shield", ship.shield))
	ship._since_last_hit = float(row.get("since_last_hit", ship._since_last_hit))
	ship.cooling_remaining = float(row.get("cooling_remaining", ship.cooling_remaining))
	ship.overheated = bool(row.get("overheated", ship.overheated))
	ship.weapons_armed = bool(row.get("weapons_armed", ship.weapons_armed))
	var drive: Variant = row.get("drive", null)
	if drive is Dictionary:
		var d := drive as Dictionary
		if d.get("toward_direction", null) is Vector2:
			ship.toward_direction = d["toward_direction"]
		ship.is_thrusting = bool(d.get("is_thrusting", ship.is_thrusting))
		ship.thrust_strength = float(d.get("thrust_strength", ship.thrust_strength))
		ship.brake_strength = float(d.get("brake_strength", ship.brake_strength))
		ship._reversing = bool(d.get("_reversing", ship._reversing))
		ship._brake_only = bool(d.get("_brake_only", ship._brake_only))
		if d.get("_jet_direction", null) is Vector2:
			ship._jet_direction = d["_jet_direction"]
		if d.get("_wall_contact_normal", null) is Vector2:
			ship._wall_contact_normal = d["_wall_contact_normal"]
		ship.audio_power = float(d.get("audio_power", ship.audio_power))
		ship.on_safe_area = bool(d.get("on_safe_area", ship.on_safe_area))
		ship.is_in_black_hole = bool(d.get("is_in_black_hole", ship.is_in_black_hole))
	var pilot_state: Variant = row.get("pilot_state", null)
	if pilot_state is Dictionary:
		_restore_pilot_state(ship, pilot_state as Dictionary)
	ship.notify_transform_changed()
	var weapon_rows: Array = row.get("weapons", [])
	for i in mini(weapon_rows.size(), ship.weapon_slots.size()):
		var w_row: Variant = weapon_rows[i]
		if not (w_row is Dictionary) or (w_row as Dictionary).is_empty():
			continue
		var slot := ship.weapon_slots[i]
		if not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
			continue
		var w: Weapon = slot.weapon
		var wr := w_row as Dictionary
		w.ammo = clampi(int(wr.get("ammo", w.ammo)), 0, w.max_ammo)
		w.cooldown_left = float(wr.get("cooldown_left", w.cooldown_left))
		w.can_fire = bool(wr.get("can_fire", w.can_fire))
		w._ammo_regen_bank = float(wr.get("regen_bank", w._ammo_regen_bank))
		if w is LaserWeapon:
			(w as LaserWeapon).restore_battle_state(
				float(wr.get("sustain_left", 0.0)),
				float(wr.get("damage_accum", 0.0)),
				int(wr.get("firing_team", -1)),
				wr.get("beam_target", Vector2.ZERO) as Vector2,
				int(wr.get("pulse_serial", -1)))

func _pilot_property(pilot: Object, prop: String) -> bool:
	if pilot == null:
		return false
	for info in pilot.get_property_list():
		if String(info.get("name", "")) == prop:
			return true
	return false


func _snapshot_pilot_state(ship: Ship) -> Dictionary:
	if ship == null or not is_instance_valid(ship):
		return {}
	var pilot: Variant = ship.get_node_or_null("Pilot")
	if pilot == null or not is_instance_valid(pilot) or not (pilot is Object):
		return {}
	var out := {}
	var cmd: Variant = pilot.get("command") if _pilot_property(pilot, "command") else null
	if cmd is ShipCommand:
		var command := cmd as ShipCommand
		out["command"] = {
			"aim_direction": command.aim_direction,
			"thrusting": command.thrusting,
			"thrust_strength": command.thrust_strength,
			"brake_strength": command.brake_strength,
			"brake_only": command.brake_only,
			"fire_slots": command.fire_slots.duplicate(),
			"fire_held": command.fire_held.duplicate(),
		}
	# 商船驾驶员（ConvoyPilot）局部导航/探针状态；重启后恢复可保持与不中断运行逐步一致。
	for prop in ["waypoint", "_probe_left", "_last_waypoint", "_last_probe_position", "_detour", "_touching", "_yielding"]:
		if _pilot_property(pilot, prop):
			var value: Variant = pilot.get(prop)
			if value is Vector2 or value is float or value is int or value is bool:
				out[prop] = value
	# 断线托管来宾的撤离步数/威胁点（RpgNetPilot）。
	for prop in ["_evac_steps", "evacuating", "threat_position", "has_threat", "evacuate_origin"]:
		if _pilot_property(pilot, prop):
			var value2: Variant = pilot.get(prop)
			if value2 is Vector2 or value2 is float or value2 is int or value2 is bool:
				out[prop] = value2
	# 原生 NpcController 检查点（目标锁/决策模式/冷却/RNG/转向状态）；对象引用只保存持久实体键。
	if pilot.has_method(&"native_checkpoint"):
		var npc_state: Variant = pilot.call(&"native_checkpoint")
		if npc_state is Dictionary and not (npc_state as Dictionary).is_empty():
			out["native_npc"] = (npc_state as Dictionary).duplicate(true)
	return out


func _restore_pilot_state(ship: Ship, state: Dictionary) -> void:
	if ship == null or not is_instance_valid(ship) or state.is_empty():
		return
	var pilot: Variant = ship.get_node_or_null("Pilot")
	if pilot == null or not is_instance_valid(pilot) or not (pilot is Object):
		return
	var cmd_state: Variant = state.get("command", null)
	if cmd_state is Dictionary and _pilot_property(pilot, "command"):
		var command: Variant = pilot.get("command")
		if command is ShipCommand:
			var c := command as ShipCommand
			var cs := cmd_state as Dictionary
			if cs.get("aim_direction", null) is Vector2:
				c.aim_direction = cs["aim_direction"]
			c.thrusting = bool(cs.get("thrusting", c.thrusting))
			c.thrust_strength = float(cs.get("thrust_strength", c.thrust_strength))
			c.brake_strength = float(cs.get("brake_strength", c.brake_strength))
			c.brake_only = bool(cs.get("brake_only", c.brake_only))
			var fs: Variant = cs.get("fire_slots", null)
			if fs is Array and (fs as Array).size() == c.fire_slots.size():
				for i in c.fire_slots.size():
					c.fire_slots[i] = bool((fs as Array)[i])
			var fh: Variant = cs.get("fire_held", null)
			if fh is Array and (fh as Array).size() == c.fire_held.size():
				for i in c.fire_held.size():
					c.fire_held[i] = bool((fh as Array)[i])
	for prop in ["waypoint", "_probe_left", "_last_waypoint", "_last_probe_position", "_detour", "_touching", "_yielding",
			"_evac_steps", "evacuating", "threat_position", "has_threat", "evacuate_origin"]:
		if state.has(prop) and _pilot_property(pilot, prop):
			pilot.set(prop, state[prop])
	var native_state: Variant = state.get("native_npc", null)
	if native_state is Dictionary and not (native_state as Dictionary).is_empty() and pilot.has_method(&"native_restore_checkpoint"):
		pilot.call(&"native_restore_checkpoint", native_state as Dictionary, ship, entity_refs())


## 宿主实体持久键 -> 当前节点（供原生 NPC 检查点按持久键解析目标/障碍/保护对象）。
func entity_refs() -> Dictionary:
	var refs := {}
	for ship in _ships:
		if not is_instance_valid(ship):
			continue
		var ship_key := _ship_key(ship)
		if not ship_key.is_empty():
			refs[ship_key] = ship
	for station in _stations:
		if not is_instance_valid(station):
			continue
		var station_key := String(_Scope.entity_id_of(station))
		if not station_key.is_empty():
			refs[station_key] = station
	for turret in _turrets:
		if not is_instance_valid(turret):
			continue
		var turret_key := String(_Scope.entity_id_of(turret))
		if not turret_key.is_empty():
			refs[turret_key] = turret
	return refs


func _ship_key(ship: Ship) -> String:
	if ship == null or not is_instance_valid(ship):
		return ""
	var entity := _Scope.entity_id_of(ship)
	return String(entity) if not entity.is_empty() else String(ship.name)


## 把旧实例 ID 的引用改写到重建后的新实例 ID：宿主事件/死亡记录、在途导弹目标/发射者、在途动能弹归因。
func _remap_entity_references(old_id: int, new_id: int) -> void:
	if old_id <= 0 or new_id <= 0 or old_id == new_id:
		return
	for event in _events:
		if int(event.get("attacker_id", 0)) == old_id:
			event["attacker_id"] = new_id
		if int(event.get("target_id", 0)) == old_id:
			event["target_id"] = new_id
	for event in _deaths:
		if int(event.get("attacker_id", 0)) == old_id:
			event["attacker_id"] = new_id
		if int(event.get("target_id", 0)) == old_id:
			event["target_id"] = new_id
	if missile_batch != null:
		var missiles: Variant = missile_batch.get("_battle_missiles")
		if missiles is Array:
			for item in (missiles as Array):
				if not (item is Dictionary):
					continue
				var m := item as Dictionary
				if int(m.get("target_id", 0)) == old_id:
					m["target_id"] = new_id
				if int(m.get("source_id", 0)) == old_id:
					m["source_id"] = new_id
		var sources: Variant = missile_batch.get("_battle_sources")
		if sources is Dictionary:
			for volley_key in (sources as Dictionary):
				var entry: Variant = (sources as Dictionary)[volley_key]
				if not (entry is Dictionary):
					continue
				var source: Variant = (entry as Dictionary).get("source", null)
				if source is Dictionary and int((source as Dictionary).get("attacker_id", 0)) == old_id:
					(source as Dictionary)["attacker_id"] = new_id
	if projectile_pool != null:
		var shots: Variant = projectile_pool.get("_shots")
		if shots is Array:
			for item in (shots as Array):
				if not (item is Dictionary):
					continue
				var source2: Variant = (item as Dictionary).get("source", null)
				if source2 is Dictionary and int((source2 as Dictionary).get("attacker_id", 0)) == old_id:
					(source2 as Dictionary)["attacker_id"] = new_id


func _apply_pending_entity_remaps_for(entity_key: String, new_id: int) -> void:
	if entity_key.is_empty() or new_id <= 0 or _pending_entity_remap.is_empty():
		return
	var matched: Array = []
	for old_id in _pending_entity_remap.keys():
		if String(_pending_entity_remap[old_id]) == entity_key:
			matched.append(old_id)
	for old_id in matched:
		_pending_entity_remap.erase(old_id)
		_remap_entity_references(int(old_id), new_id)
