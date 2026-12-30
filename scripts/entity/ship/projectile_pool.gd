class_name ProjectilePool
extends Node2D

## Ground 上的动能弹池。数值状态在原生模拟里，这里只负责发射、计数和把绘制缓冲交给 MultiMesh。
## 同队接触：只对敌方结算伤害；友军穿过去，避免旧 move_and_collide 卡在友军身上不退役。

const GROUND_GROUP := &"ground"
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Kinetic := preload("res://scripts/entity/ship/projectile_kinetic.gd")
const _Sprites := preload("res://scripts/entity/ship/projectile_sprites.gd")
const REPLICA_STRIDE := 12
## 与 projectile_kinetic.gd 的 DEFAULT_LIFE 保持一致；影子记录只用于把原生命中回调归因到发射者。
const SHOT_LIFE := 5.0

var _kinetic = _Kinetic.new()
var _sprites = _Sprites.new()
var _shots: Array[Dictionary] = []
var _pool_step: int = 0
var _ticking_slot: bool = false
var _tick_dt: float = 1.0 / 60.0
var _launch_serial: int = 0

var _simulation: RefCounted:
	get:
		return _kinetic._simulation

var _multimesh: MultiMesh:
	get:
		return _sprites._multimesh

var simulation_last_error: String:
	get:
		return _kinetic.simulation_last_error
	set(value):
		_kinetic.simulation_last_error = value

var draw_last_error: String:
	get:
		return _sprites.draw_last_error
	set(value):
		_sprites.draw_last_error = value

var draw_failure_count: int:
	get:
		return _sprites.draw_failure_count
	set(value):
		_sprites.draw_failure_count = value


func active_draw_backend() -> String:
	if _sprites._draw_quarantined or _kinetic._simulation_quarantined:
		return "disabled"
	return "native" if _kinetic._simulation != null else "unavailable"


func _ready() -> void:
	z_index = 8
	_sprites.attach(self)


## 活动战场检查点：导出仍在飞行的动能弹（位置、速度、寿命、伤害、阵营、类型、颜色）。
func snapshot_kinetics() -> Array:
	if not _kinetic.ensure(self) or _kinetic._simulation == null:
		return []
	var out: Array = []
	for i in _kinetic.count():
		var info: Dictionary = _kinetic._simulation.call("inspect", i)
		var row := {
			"position": info.get("position", Vector2.ZERO),
			"velocity": info.get("velocity", Vector2.ZERO),
			"life": float(info.get("life", 0.0)),
			"damage": int(info.get("damage", 0)),
			"team": int(info.get("team", 0)),
			"damage_type": int(info.get("damage_type", 0)),
			"color": info.get("color", Color.WHITE),
		}
		if i < _shots.size():
			var shot_source: Variant = _shots[i].get("source", null)
			if shot_source is Dictionary and (shot_source as Dictionary).has("attacker_key"):
				row["owner_key"] = String((shot_source as Dictionary).get("attacker_key", ""))
		out.append(row)
	return out


## 用检查点替换本地弹池；owners 按持久键提供重建后的发射者节点（用于保留原生 owner/host 排除与命中归因）。
func restore_kinetics(rows: Array, owners: Dictionary = {}) -> void:
	if not _kinetic.ensure(self) or _kinetic._simulation == null:
		return
	_kinetic._simulation.call("clear")
	_shots.clear()
	for row in rows:
		if not (row is Dictionary):
			continue
		var pos: Vector2 = row.get("position", Vector2.ZERO)
		var velocity: Vector2 = row.get("velocity", Vector2.ZERO)
		var speed := velocity.length()
		if not pos.is_finite() or not velocity.is_finite() or speed <= 0.0:
			continue
		var owner: Node = null
		var owner_key := String((row as Dictionary).get("owner_key", ""))
		if not owner_key.is_empty() and owners.has(owner_key):
			var candidate: Variant = owners[owner_key]
			if candidate is Node and is_instance_valid(candidate):
				owner = candidate as Node
		var before := _kinetic.count()
		_kinetic.spawn(self, pos, velocity / speed, int(row.get("team", 0)), int(row.get("damage", 0)),
			row.get("color", Color.WHITE), maxi(1, int(round(speed))), int(row.get("damage_type", 0)), owner)
		if _kinetic.count() > before:
			_kinetic._simulation.call("set_lifetime", _kinetic.count() - 1, float(row.get("life", 1.0)))


func idle_count() -> int:
	return _kinetic.idle_count()


func live_count() -> int:
	return kinetic_count()


func kinetic_count() -> int:
	return _kinetic.count()


func kinetic_position(index: int) -> Vector2:
	return _kinetic.position(index)


func spawn_kinetic(
	origin: Vector2,
	direction: Vector2,
	team_id: int,
	damage: int,
	color: Color,
	speed: int,
	damage_type: int,
	owner: Node,
	source: Dictionary = {}
) -> void:
	var before := _kinetic.count()
	_kinetic.spawn(self, origin, direction, team_id, damage, color, speed, damage_type, owner)
	if _kinetic.count() > before:
		_note_shot(origin, direction, team_id, damage, speed, damage_type, owner, source)


## 权威端数值副本：位置、速度、寿命、伤害、阵营、伤害类型、颜色。Join 只拿来绘制。
func capture_kinetics() -> PackedFloat32Array:
	if not _kinetic.ensure(self) or _kinetic._simulation == null:
		return PackedFloat32Array()
	var n := _kinetic.count()
	var out := PackedFloat32Array()
	out.resize(n * REPLICA_STRIDE)
	for i in n:
		var info: Dictionary = _kinetic._simulation.call("inspect", i)
		var pos: Vector2 = info.get("position", Vector2.ZERO)
		var vel: Vector2 = info.get("velocity", Vector2.ZERO)
		var color: Color = info.get("color", Color.WHITE)
		var o := i * REPLICA_STRIDE
		out[o] = pos.x
		out[o + 1] = pos.y
		out[o + 2] = vel.x
		out[o + 3] = vel.y
		out[o + 4] = float(info.get("life", 0.0))
		out[o + 5] = float(info.get("damage", 0))
		out[o + 6] = float(info.get("team", 0))
		out[o + 7] = float(info.get("damage_type", 0))
		out[o + 8] = color.r
		out[o + 9] = color.g
		out[o + 10] = color.b
		out[o + 11] = color.a
	return out


## 用权威快照替换本地弹。不在这里推进模拟，避免 Join 再结算一次伤害。
func apply_replica(payload: PackedFloat32Array) -> void:
	if payload.size() % REPLICA_STRIDE != 0:
		push_error("ProjectilePool: replica stride %s" % payload.size())
		return
	if not _kinetic.ensure(self) or _kinetic._simulation == null:
		return
	_kinetic._simulation.call("clear")
	var n := int(payload.size() / REPLICA_STRIDE)
	for i in n:
		var o := i * REPLICA_STRIDE
		var pos := Vector2(payload[o], payload[o + 1])
		var vel := Vector2(payload[o + 2], payload[o + 3])
		var speed := vel.length()
		var direction := Vector2.RIGHT if speed <= 0.001 else vel / speed
		var before := _kinetic.count()
		_kinetic.spawn(
			self,
			pos,
			direction,
			int(payload[o + 6]),
			int(payload[o + 5]),
			Color(payload[o + 8], payload[o + 9], payload[o + 10], payload[o + 11]),
			int(round(speed)),
			int(payload[o + 7]),
			null
		)
		if _kinetic.count() == before:
			continue
		_kinetic._simulation.call("set_lifetime", _kinetic.count() - 1, float(payload[o + 4]))
	_upload_sprites()


## Join 没有新快照时仍按当前原生状态提交 MultiMesh。
func present() -> void:
	if not _kinetic.ensure(self):
		return
	_upload_sprites()


func tick(delta: float) -> void:
	var sim_started := _Probe.begin()
	if not _kinetic.ensure(self):
		return
	_tick_dt = delta
	if current_shot_step() < 0:
		_pool_step += 1
	_prune_shots()
	_ticking_slot = true
	var ok := _kinetic.advance(self, delta)
	_ticking_slot = false
	if not ok:
		return
	_Probe.end(&"ProjectilePool.sim", sim_started)
	# 无人观察井只推进数值与命中，不构建 MultiMesh 缓冲。
	if BattleScope.is_muted(self):
		return
	var upload_started := _Probe.begin()
	_upload_sprites()
	_Probe.end(&"ProjectilePool.upload", upload_started)


## 当前绝对步：宿主用世界 tick，街机用弹池自己的物理步计数。
func current_shot_step() -> int:
	var host := BattleScope.host_of(self)
	return int(host.get("world_tick")) if host != null else -1


func shot_count() -> int:
	return _shots.size()


func _note_shot(origin: Vector2, direction: Vector2, team_id: int, damage: int, speed: int, damage_type: int, owner: Node, source: Dictionary) -> void:
	var dir := direction
	if dir.length_squared() < 0.0001:
		dir = Vector2.RIGHT
	else:
		dir = dir.normalized()
	var step := current_shot_step()
	if step < 0:
		step = _pool_step
	_launch_serial += 1
	var info: Dictionary = source.duplicate() if source != null else {}
	info["source_kind"] = info.get("source_kind", &"projectile")
	info["attacker_id"] = owner.get_instance_id() if is_instance_valid(owner) else int(info.get("attacker_id", 0))
	if is_instance_valid(owner) and not info.has("attacker_name"):
		info["attacker_name"] = String(owner.name)
	if is_instance_valid(owner) and not info.has("attacker_key"):
		info["attacker_key"] = BattleScope.entity_id_of(owner)
	info["attack_serial"] = info.get("attack_serial", _launch_serial)
	info["shot_serial"] = _launch_serial
	_shots.append({
		"spawn_step": step,
		"origin": origin,
		"velocity": dir * float(speed),
		"team": team_id,
		"damage": damage,
		"damage_type": damage_type,
		"source": info,
	})


func _prune_shots() -> void:
	if _shots.is_empty():
		return
	var step := current_shot_step()
	if step < 0:
		step = _pool_step
	for i in range(_shots.size() - 1, -1, -1):
		var shot: Dictionary = _shots[i]
		var elapsed := float(step - int(shot["spawn_step"])) * _tick_dt
		if elapsed >= SHOT_LIFE:
			_shots.remove_at(i)


## 原生弹池命中回调只给目标/伤害/类型；按步进位置与目标几何匹配最近的影子弹道以归因发射者。
func _match_shot(target: Object, damage: float, damage_type: int) -> Dictionary:
	if _shots.is_empty() or not (target is Node2D):
		return {"source_kind": &"projectile", "confidence": "unknown"}
	var node := target as Node2D
	var target_pos := node.global_position
	if not target_pos.is_finite():
		return {"source_kind": &"projectile", "confidence": "unknown"}
	var target_team := int(node.get("team_id")) if node.get("team_id") != null else -2147483648
	var radius := 37.0
	if target is Ship:
		radius = (target as Ship).hull_radius() + 7.0
	elif target is StationTurret:
		var scl := node.global_scale
		radius = 30.0 * maxf(absf(scl.x), absf(scl.y)) + 7.0
	var step := current_shot_step()
	if step < 0:
		step = _pool_step
	var best := -1
	var best_distance := INF
	var candidates := 0
	var want_damage := int(round(damage))
	for i in _shots.size():
		var shot: Dictionary = _shots[i]
		if int(shot["damage"]) != want_damage or int(shot["damage_type"]) != damage_type:
			continue
		if int(shot["team"]) == target_team:
			continue
		var elapsed := float(step - 1 - int(shot["spawn_step"])) * _tick_dt
		var velocity: Vector2 = shot["velocity"]
		var a: Vector2 = (shot["origin"] as Vector2) + velocity * elapsed
		var b := a + velocity * _tick_dt
		var nearest := Geometry2D.get_closest_point_to_segment(target_pos, a, b)
		var d := nearest.distance_to(target_pos)
		if d > radius + 1.0:
			continue
		candidates += 1
		if d < best_distance:
			best_distance = d
			best = i
	if best < 0:
		return {"source_kind": &"projectile", "confidence": "unknown"}
	var matched: Dictionary = _shots[best]
	_shots.remove_at(best)
	var source: Dictionary = (matched["source"] as Dictionary).duplicate()
	source["confidence"] = "exact" if candidates == 1 else "inferred"
	return source


func _upload_sprites() -> void:
	_sprites.upload(self, _kinetic)


func _exit_tree() -> void:
	_kinetic.release_native()
	_kinetic.reset_static()
	_sprites.reset()


static func from_node(node: Node):
	if node == null:
		return null
	if node.has_meta(&"projectile_pool"):
		var cached = node.get_meta(&"projectile_pool")
		if cached != null and is_instance_valid(cached):
			return cached
	if not node.is_inside_tree():
		return null
	var walk: Node = node
	while walk:
		if walk is ProjectilePool:
			return walk
		if walk.is_in_group(GROUND_GROUP) and walk.get("projectile_pool") != null:
			return walk.get("projectile_pool")
		walk = walk.get_parent()
	var ground := node.get_tree().get_first_node_in_group(GROUND_GROUP)
	if ground != null and ground.get("projectile_pool") != null:
		return ground.get("projectile_pool")
	return null


func active_simulation_backend() -> String:
	if _kinetic._simulation_quarantined:
		return "disabled"
	return "native" if _kinetic._simulation != null else "unavailable"


func _native_apply_damage(target: Object, damage: float, damage_type: int) -> void:
	var source := _match_shot(target, damage, damage_type)
	CombatDamage.apply_to(target, damage, damage_type as CombatDamage.Type, source)
