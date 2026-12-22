extends SceneTree

## Headless：左右各 5 座同尺寸炮台；Q/W 两槽；能打非同队舰。

const _Assert := preload("res://scripts/test/check_assert.gd")

const STATION_SCENE := preload("res://scene/entity/building/space_station.tscn")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const _Roster := preload("res://scripts/ground/combat_roster.gd")


class GroundFixture extends Node2D:
	var combat_roster
const PROJECTILE_PATH := "res://scripts/entity/ship/projectile_weapon.gd"
const LASER_PATH := "res://scripts/entity/ship/laser_weapon.gd"
const TURRET_SCALE := Vector2(0.5, 0.5)

var _station: SpaceStation
var _enemy: Ship
var _probe_turret: StationTurret
var _failures: PackedStringArray = []


func _initialize() -> void:
	_station = STATION_SCENE.instantiate() as SpaceStation
	if _station == null:
		_failures.append("space_station.tscn is not a SpaceStation")
		_finish()
		return
	_station.team_id = 0
	var pool_script: GDScript = load("res://scripts/entity/ship/projectile_pool.gd")
	var pool: Node = pool_script.new()
	pool.name = "StationProjectilePool"
	root.add_child(pool)
	pool.add_child(_station)
	# SceneTree -s 里 add_child 的 _ready 会延到第一帧，不能在这里读槽位。
	physics_frame.connect(_after_ready, CONNECT_ONE_SHOT)


func _after_ready() -> void:
	_Assert.keep(not (_station.get_node_or_null("Hull") == null), "missing Hull", _failures)
	var left: Array[StationTurret] = []
	var right: Array[StationTurret] = []
	var turrets: Array[StationTurret] = []
	for child in _station.get_children():
		if child is StationTurret:
			var turret := child as StationTurret
			turrets.append(turret)
			if String(turret.name).begins_with("TurretLeft"):
				left.append(turret)
			elif String(turret.name).begins_with("TurretRight"):
				right.append(turret)
	_Assert.keep(not (left.size() != 5), "left turrets=%d, expected 5" % left.size(), _failures)
	_Assert.keep(not (right.size() != left.size()), "right turrets=%d, expected %d" % [right.size(), left.size()], _failures)
	for turret in turrets:
		if turret.scale != TURRET_SCALE:
			_failures.append("%s scale=%s, expected %s" % [turret.name, turret.scale, TURRET_SCALE])
			break
		if turret.weapon_slots.size() != 2:
			_failures.append("%s slots=%d, expected 2" % [turret.name, turret.weapon_slots.size()])
			break
		var q: Variant = turret.weapon_slots[0].get("weapon")
		var w: Variant = turret.weapon_slots[1].get("weapon")
		if q == null or not is_instance_valid(q) or q.get_script() == null:
			_failures.append("%s missing Q" % turret.name)
			break
		if q.get_script().resource_path != PROJECTILE_PATH:
			_failures.append("%s Q is %s" % [turret.name, q.get_script().resource_path])
			break
		if w == null or not is_instance_valid(w) or w.get_script() == null:
			_failures.append("%s missing W" % turret.name)
			break
		if w.get_script().resource_path != LASER_PATH:
			_failures.append("%s W is %s" % [turret.name, w.get_script().resource_path])
			break
	_failures.append_array(_check_station_invincible())
	if not turrets.is_empty():
		_failures.append_array(_check_turret_target_stagger(turrets[0]))
		_failures.append_array(_check_shared_target_matches_roster(turrets[0]))
		_failures.append_array(_check_turret_infinite_ammo(turrets[0]))
	if left.size() == 5 and right.size() == 5:
		var ys: Array[float] = []
		for turret in left:
			ys.append(turret.position.y)
		ys.sort()
		var step := ys[1] - ys[0]
		for i in range(2, ys.size()):
			if absf((ys[i] - ys[i - 1]) - step) > 0.5:
				_failures.append("left turret y not regular: %s" % ys)
				break
		_Assert.keep(not (absf(left[0].position.x + right[0].position.x) > 0.5), "left/right should be mirrored on x", _failures)
	var portal := _station.get_node_or_null("Portal") as Area2D
	_Assert.keep(not (portal == null), "missing Portal Area2D", _failures)
	var north := _station.get_node_or_null("TurretNorth") as StationTurret
	if north == null or north.get_node_or_null("CollisionShape2D") == null:
		_failures.append("turret missing its own collision")
	elif north.hp <= 0:
		_failures.append("turret hp not initialized")
	else:
		var station_hp := _station.hp
		var before := north.hp
		north.hit(40)
		_Assert.keep(not (north.hp != before - 40), "turret hit did not drop its own hp", _failures)
		_Assert.keep(not (_station.hp != station_hp), "turret hit leaked damage to the station", _failures)
		north.hit(99999)
		_Assert.keep(north.is_destroyed, "turret should wreck at 0 hp", _failures)
		_Assert.keep(not (_station.hp != station_hp or _station.is_destroyed), "wrecking a turret should not wreck the station", _failures)
	_failures.append_array(_check_auto_restore())
	_probe_turret = _station.get_node_or_null("TurretRight2") as StationTurret
	_enemy = SHIP_SCENE.instantiate() as Ship
	_enemy.name = "ProbeHostile"
	_enemy.team_id = 1
	_enemy.global_position = Vector2(560, 0)
	root.add_child(_enemy)
	_station.notify_gate(_enemy, "enter")
	physics_frame.connect(_wait_fire.bind(90), CONNECT_ONE_SHOT)


func _wait_fire(frames_left: int) -> void:
	if _enemy == null:
		_failures.append("enemy missing")
		_finish()
		return
	if _enemy_was_hurt() and _probe_was_hit():
		_finish()
		return
	if frames_left <= 0:
		_Assert.keep(_enemy_was_hurt(), "turrets never damaged a hostile ship", _failures)
		_Assert.keep(_probe_was_hit(), "ray from outside did not hit a turret first", _failures)
		_finish()
		return
	physics_frame.connect(_wait_fire.bind(frames_left - 1), CONNECT_ONE_SHOT)


func _check_turret_target_stagger(turret: StationTurret) -> PackedStringArray:
	var failures: PackedStringArray = []
	_Assert.keep(not (turret.get("TARGET_REFRESH_EVERY") != 3), "StationTurret.TARGET_REFRESH_EVERY should be 3", failures)
	if not ("_cached_target" in turret):
		failures.append("StationTurret missing _cached_target")
		return failures
	var first := SHIP_SCENE.instantiate() as Ship
	first.name = "StaggerNear"
	first.team_id = 1
	first.use_player_pilot = false
	first.global_position = turret.global_position + Vector2(400, 0)
	root.add_child(first)
	var second := SHIP_SCENE.instantiate() as Ship
	second.name = "StaggerFar"
	second.team_id = 1
	second.use_player_pilot = false
	second.global_position = turret.global_position + Vector2(900, 0)
	root.add_child(second)
	turret._physics_process(0.016)
	_Assert.keep(not (turret._cached_target != first), "turret should acquire nearer ship first", failures)
	var phase := int(turret.get_instance_id() % 3)
	turret._scan_age = 31 - phase
	second.global_position = turret.global_position + Vector2(120, 0)
	turret._physics_process(0.016)
	_Assert.keep(not (turret._cached_target == second), "turret should keep cached target between refresh frames", failures)
	first.free()
	second.free()
	return failures


func _check_shared_target_matches_roster(turret: StationTurret) -> PackedStringArray:
	var failures: PackedStringArray = []
	var station := turret.get_parent()
	if not (station is SpaceStation):
		failures.append("turret parent should be SpaceStation")
		return failures
	var ground := GroundFixture.new()
	ground.name = "SharedTargetGround"
	ground.combat_roster = _Roster.new()
	root.add_child(ground)
	ground.add_to_group("ground")
	var ships: Array[Ship] = []
	var offsets: Array[Vector2] = [
		Vector2(380, 40),
		Vector2(900, -80),
		Vector2(-700, 120),
		Vector2(220, 1600),
	]
	for i in offsets.size():
		var ship := SHIP_SCENE.instantiate() as Ship
		ship.name = "SharedHostile%s" % i
		ship.team_id = 1
		ship.use_player_pilot = false
		ship.npc_profile = null
		root.add_child(ship)
		ship.global_position = turret.global_position + offsets[i]
		ship.set_process(false)
		ship.set_physics_process(false)
		ships.append(ship)
	ground.combat_roster.rebuild(root.get_tree())
	(station as SpaceStation)._roster = ground.combat_roster
	(station as SpaceStation)._hostile_tick = -1
	var shared: Ship = (station as SpaceStation).nearest_hostile_for(turret)
	var linear: Ship = ground.combat_roster.nearest_hostile_ship(turret.global_position, turret.team_id, turret.engage_radius)
	_Assert.keep(not (shared != linear), "shared turret target %s != roster %s" % [shared, linear], failures)
	var targets: Array[Ship] = []
	var index := CombatRoster.new()
	for ship in ships:
		ground.combat_roster.unregister(ship)
		index.register(ship)
	index.unregister(ships[0])
	ships[3].global_position = Vector2(300, 0)
	ships[1].global_position = Vector2(-300, 0)
	ships[2].global_position = Vector2(900, 0)
	for ship in ships.slice(1):
		index.mark_transform_dirty(ship)
	index.collect_station_ships(Vector2.ZERO, 0, 300, targets)
	_Assert.keep(targets == [ships[3], ships[1]], "站内候选未保持交换删除后的顺序", failures)
	_Assert.keep(CombatCandidateQuery.nearest_station_ship(targets, Vector2.ZERO, 0, 300) == null, "射程边界应排除", failures)
	_Assert.keep(CombatCandidateQuery.nearest_station_ship(targets, Vector2.ZERO, 0, 301) == ships[3], "同距目标应选首舰", failures)
	ships[3].team_id = 0
	_Assert.keep(CombatCandidateQuery.nearest_station_ship(targets, Vector2.ZERO, 0, 301) == ships[1], "候选换队后应立即排除", failures)
	for ship in ships:
		if is_instance_valid(ship):
			ship.free()
	ground.free()
	(station as SpaceStation)._roster = null
	(station as SpaceStation)._hostile_candidates.clear()
	(station as SpaceStation)._hostile_tick = -1
	return failures


func _enemy_was_hurt() -> bool:
	if _enemy == null:
		return false
	if _enemy.hp < _enemy.hp_max:
		return true
	return _enemy.shield_max > 0.0 and _enemy.shield < _enemy.shield_max


func _probe_was_hit() -> bool:
	if _probe_turret == null or not _station.is_inside_tree():
		return true
	var space := _station.get_world_2d().direct_space_state
	var query := PhysicsRayQueryParameters2D.create(Vector2(700, 0), Vector2(300, 0))
	query.collision_mask = 4
	query.collide_with_bodies = true
	var hit := space.intersect_ray(query)
	return not hit.is_empty() and hit.collider is StationTurret


func _check_auto_restore() -> PackedStringArray:
	var failures: PackedStringArray = []
	_Assert.keep(not (_station.auto_restore), "packed station should leave auto_restore off", failures)
	_Assert.keep(not (_station.try_auto_restore()), "disabled auto restore should not fire", failures)
	_station.auto_restore = true
	_station.restore_while_standing = false
	var north := _station.get_node_or_null("TurretNorth") as StationTurret
	if north and north.is_destroyed:
		if not _station.try_auto_restore():
			failures.append("wrecked turret should trigger auto restore")
		elif north.is_destroyed:
			failures.append("auto restore should revive wrecked turret")
	else:
		_station.hit(_station.hp_max)
		_Assert.keep(_station.is_destroyed, "station should wreck for restore test", failures)
		_Assert.keep(_station.try_auto_restore(), "wrecked station should auto restore", failures)
		_Assert.keep(not (_station.is_destroyed), "auto restore should clear station wreck", failures)
	_station.restore_while_standing = false
	_Assert.keep(not (_station.try_auto_restore()), "healthy station should skip when restore_while_standing=false", failures)
	_station.auto_restore = false
	return failures


func _check_station_invincible() -> PackedStringArray:
	var failures: PackedStringArray = []
	var hp_before := _station.hp
	_station.invincible = true
	_station.hit(99999)
	_Assert.keep(not (_station.hp != hp_before), "invincible station should ignore hit damage", failures)
	_station.invincible = false
	return failures


func _check_turret_infinite_ammo(turret: StationTurret) -> PackedStringArray:
	var failures: PackedStringArray = []
	_station.turret_infinite_ammo = true
	_Assert.keep(turret.infinite_ammo, "station turret_infinite_ammo should apply to turrets", failures)
	var weapon: Weapon = turret.weapon_slots[0].weapon if not turret.weapon_slots.is_empty() else null
	if weapon == null:
		failures.append("turret infinite ammo check missing weapon")
		return failures
	weapon.ammo = weapon.ammo_cost
	_Assert.keep(weapon.has_ammo_for_shot(), "infinite ammo turret should pass has_ammo_for_shot", failures)
	if weapon.try_fire(turret, Vector2.RIGHT, turret.team_id):
		_Assert.keep(not (weapon.ammo != weapon.ammo_cost), "infinite ammo turret try_fire should not consume ammo", failures)
	else:
		failures.append("infinite ammo turret kinetic try_fire failed without a projectile pool")
	_station.turret_invincible = true
	var hp_before := turret.hp
	turret.hit(99999)
	_Assert.keep(not (turret.hp != hp_before), "turret_invincible should apply to turrets", failures)
	_station.turret_invincible = false
	turret.invincible = false
	return failures


func _finish() -> void:
	if _failures.is_empty():
		print("space_station_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("space_station_check: " + line)
		quit(1)
