class_name ProjectilePool
extends Node2D

## Ground 上的动能弹池。数值状态在原生模拟里，这里只负责发射、计数和把绘制缓冲交给 MultiMesh。
## 同队接触：只对敌方结算伤害；友军穿过去，避免旧 move_and_collide 卡在友军身上不退役。

const GROUND_GROUP := &"ground"
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Kinetic := preload("res://scripts/entity/ship/projectile_kinetic.gd")
const _Sprites := preload("res://scripts/entity/ship/projectile_sprites.gd")
const REPLICA_STRIDE := 12

var _kinetic = _Kinetic.new()
var _sprites = _Sprites.new()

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
	owner: Node
) -> void:
	_kinetic.spawn(self, origin, direction, team_id, damage, color, speed, damage_type, owner)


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
	if not _kinetic.advance(self, delta):
		return
	_Probe.end(&"ProjectilePool.sim", sim_started)
	var upload_started := _Probe.begin()
	_upload_sprites()
	_Probe.end(&"ProjectilePool.upload", upload_started)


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
	CombatDamage.apply_to(target, damage, damage_type as CombatDamage.Type)
