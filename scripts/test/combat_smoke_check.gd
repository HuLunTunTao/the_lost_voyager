extends "res://scripts/test/automated_check_tree.gd"

## 本地冒烟：原生战斗类能加载，名册查询和动能弹池绘制与当前原生路径一致。

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Roster := preload("res://scripts/ground/combat_roster.gd")
const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const _NATIVE := ["ProjectileSimulation", "CombatCandidateQuery", "NpcController", "CombatHull", "LaserParticles"]
const _SPRITE_OFFSET := Vector2(7.0, -0.5)


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	var failures: PackedStringArray = []
	var missing := false
	for native_name in _NATIVE:
		if not ClassDB.class_exists(native_name):
			_Assert.keep(false, "%s 未加载" % native_name, failures)
			missing = true
	if missing:
		finish_check(2)
		return
	_check_roster(failures)
	_check_pool(failures)
	if failures.is_empty():
		print("combat_smoke_check: OK")
		finish_check(0)
	else:
		print("combat_smoke_check: FAIL")
		finish_check(1)


func _check_roster(failures: PackedStringArray) -> void:
	var roster = _Roster.new()
	var ally := _ship(0, Vector2.ZERO)
	var enemy := _ship(1, Vector2(300, 0))
	roster.rebuild(root.get_tree())
	_Assert.keep(roster.ships.size() == 2, "名册舰数 %s" % roster.ships.size(), failures)
	var near: Array = []
	roster.collect_near(Vector2.ZERO, 500.0, near)
	_Assert.keep(near.size() == 2, "collect_near 得到 %s" % near.size(), failures)
	var hostile: Ship = roster.nearest_hostile_ship(Vector2.ZERO, 0, 500.0)
	_Assert.keep(hostile == enemy, "最近敌舰应为另一队", failures)
	_Assert.keep(String(roster.last_error).is_empty(), "名册错误 %s" % roster.last_error, failures)
	ally.queue_free()
	enemy.queue_free()


func _check_pool(failures: PackedStringArray) -> void:
	var pool = _Pool.new()
	root.add_child(pool)
	var origin := Vector2(100, -20)
	var tint := Color(0.2, 0.4, 0.6, 0.8)
	pool.spawn_kinetic(origin, Vector2.RIGHT, 0, 10, tint, 0, 1, null)
	_Assert.keep(pool.kinetic_count() == 1, "动能弹数量 %s" % pool.kinetic_count(), failures)
	_Assert.keep(pool.active_draw_backend() == "native", "绘制后端 %s" % pool.active_draw_backend(), failures)
	var pos: Vector2 = pool.kinetic_position(0)
	_Assert.keep(pos.distance_to(origin) < 0.01, "生成位置 %s" % pos, failures)
	pool._upload_sprites()
	var mesh: MultiMesh = pool._multimesh
	_Assert.keep(mesh != null and mesh.visible_instance_count == 1, "绘制实例数不对", failures)
	if mesh != null and mesh.buffer.size() >= 12:
		var drawn := Vector2(mesh.buffer[3], mesh.buffer[7])
		_Assert.keep(drawn.distance_to(origin + _SPRITE_OFFSET) < 0.05, "弹体原点 %s" % drawn, failures)
		_Assert.keep(absf(mesh.buffer[8] - tint.r) < 0.01 and absf(mesh.buffer[11] - tint.a) < 0.01,
			"弹体颜色没有写入缓冲", failures)
		_Assert.keep(_covers(mesh.custom_aabb, origin), "custom_aabb 没有盖住弹体", failures)
	else:
		_Assert.keep(false, "原生绘制缓冲为空", failures)
	if pool._simulation != null:
		pool._simulation.call("clear")
	pool._upload_sprites()
	_Assert.keep(pool.kinetic_count() == 0, "清空后仍有动能弹", failures)
	if mesh != null:
		_Assert.keep(mesh.custom_aabb.size.x == 0.0 and mesh.custom_aabb.size.y == 0.0,
			"清空后 custom_aabb %s" % mesh.custom_aabb, failures)
	pool.queue_free()


func _ship(team: int, pos: Vector2) -> Ship:
	var ship: Ship = SHIP_SCENE.instantiate()
	ship.team_id = team
	ship.npc_profile = null
	ship.use_player_pilot = false
	root.add_child(ship)
	ship.global_position = pos
	ship.set_process(false)
	ship.set_physics_process(false)
	return ship


func _covers(aabb: AABB, point: Vector2) -> bool:
	if aabb.size.x <= 0.0 or aabb.size.y <= 0.0:
		return false
	var min_v := Vector2(aabb.position.x, aabb.position.y)
	var max_v := min_v + Vector2(aabb.size.x, aabb.size.y)
	return point.x >= min_v.x and point.y >= min_v.y and point.x <= max_v.x and point.y <= max_v.y
