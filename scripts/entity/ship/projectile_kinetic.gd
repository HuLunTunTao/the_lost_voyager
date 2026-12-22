extends RefCounted

## 动能弹的原生模拟和静态目标刷新。绘制提交和伤害回调仍由 ProjectilePool 转发。

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Platform := preload("res://scripts/combat/combat_platform.gd")
const GROUND_GROUP := &"ground"
const DEFAULT_LIFE := 5.0
const STATIC_OBSTACLE_REFRESH := 15

var simulation_last_error: String = ""
var _buildings: Array = []
var _loose_obstacles: Array = []
var _space: PhysicsDirectSpaceState2D = null
var _static_index_version: int = -1
var _static_refresh_age: int = 0
var _static_ready: bool = false
var _simulation: RefCounted
var _simulation_resolved: bool = false
var _simulation_quarantined: bool = false


func ensure(pool) -> bool:
	if _simulation_quarantined:
		return false
	if _simulation_resolved:
		return _simulation != null
	_simulation_resolved = true
	if _Platform.missing_native(&"ProjectileSimulation"):
		fail(pool, "ProjectileSimulation unavailable")
		return false
	_simulation = ClassDB.instantiate(&"ProjectileSimulation") as RefCounted
	if _simulation == null:
		fail(pool, "ProjectileSimulation unavailable")
		return false
	return true


func fail(pool, message: String) -> void:
	simulation_last_error = message
	_simulation_quarantined = true
	_simulation = null
	var mesh := _mesh(pool)
	if mesh != null:
		mesh.visible_instance_count = 0
	push_error("ProjectilePool simulation: " + message)
	# 与原池一致：不在树里时只报错，不退出。
	if pool != null and pool.is_inside_tree() and _Platform.missing_native(&"ProjectileSimulation"):
		pool.get_tree().quit(2)


func spawn(pool, origin: Vector2, direction: Vector2, team_id: int, damage: int, color: Color, speed: int, damage_type: int, owner: Node) -> void:
	if not ensure(pool):
		return
	if _simulation != null:
		var owner_id := 0
		var host_id := 0
		if is_instance_valid(owner):
			owner_id = owner.get_instance_id()
			host_id = owner_id
			if owner.has_method("host_body"):
				var found: Variant = owner.call("host_body")
				if found is Node and is_instance_valid(found):
					host_id = found.get_instance_id()
		var ok: bool = _simulation.call("spawn", {"origin": origin, "direction": direction,
			"team": team_id, "damage": damage, "color": color, "speed": speed,
			"damage_type": damage_type, "owner": owner_id, "host": host_id, "life": DEFAULT_LIFE})
		if not ok:
			fail(pool, String(_simulation.call("get_last_error")))
			return
		_Probe.bump(&"projectile.acquire")
		_Probe.note_peak(&"projectile.live", float(pool.live_count()))
		return
	fail(pool, "ProjectileSimulation unavailable")


## 推进原生模拟。模拟对象在回调期间被换掉时返回 false，调用方必须停在这一步。
func advance(pool, delta: float) -> bool:
	if _simulation == null:
		return true
	var roster = null
	# 与脚本链一致：没有数组弹时不推进障碍刷新时钟。
	if count() > 0:
		roster = _roster(pool)
		_refresh_static_targets(pool, roster)
	var simulation := _simulation # 保活至主线程回调返回；退出树可清空成员。
	var ok: bool = simulation.call("tick", delta, roster, _buildings, _space, pool)
	if _simulation != simulation:
		return false
	_Probe.bump(&"projectile.release", int(simulation.call("retired_count")))
	if not ok:
		fail(pool, String(simulation.call("get_last_error")))
	return true


func release_native() -> void:
	if _simulation != null:
		_simulation.call("clear")
	_simulation = null
	_simulation_resolved = false


func reset_static() -> void:
	_static_ready = false
	_static_index_version = -1


func count() -> int:
	return int(_simulation.call("count")) if _simulation != null else 0


func idle_count() -> int:
	return int(_simulation.call("idle_count")) if _simulation != null else 0


func position(index: int) -> Vector2:
	if _simulation == null:
		return Vector2.INF
	return _simulation.call("position", index)


func _refresh_static_targets(pool, roster) -> void:
	_static_refresh_age += 1
	var version := -1
	if roster != null:
		version = int(roster.index_version)
	var membership_changed := version != _static_index_version
	var obstacle_due := (_static_refresh_age % STATIC_OBSTACLE_REFRESH) == 1
	if _static_ready and not membership_changed and not obstacle_due:
		return
	if membership_changed:
		_buildings.clear()
		if roster != null:
			for other in roster.combatants:
				if other is Building and Combatant.live(other) != null:
					_buildings.append(other)
		_static_index_version = version
	_loose_obstacles.clear()
	_space = null
	if not pool.is_inside_tree():
		return
	var tree := pool.get_tree() as SceneTree
	if tree == null:
		return
	for node in tree.get_nodes_in_group("obstacle"):
		if node is Combatant or not is_instance_valid(node):
			continue
		_loose_obstacles.append(node)
	if not _loose_obstacles.is_empty():
		var world := pool.get_world_2d() as World2D
		if world != null:
			_space = world.direct_space_state
	_static_ready = true


func _roster(pool):
	var parent := pool.get_parent() as Node
	if parent != null:
		var roster = parent.get("combat_roster")
		if roster != null:
			return roster
	if pool.is_inside_tree():
		var ground := pool.get_tree().get_first_node_in_group(GROUND_GROUP) as Node
		if ground != null:
			return ground.get("combat_roster")
	return null


func _mesh(pool) -> MultiMesh:
	var sprites := pool.get_node_or_null("ProjectileSprites") as MultiMeshInstance2D
	if sprites == null:
		return null
	return sprites.multimesh
