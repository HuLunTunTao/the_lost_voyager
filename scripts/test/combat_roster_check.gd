extends "res://scripts/test/automated_check_tree.gd"

## 无窗口模式：增量名册、空间查询和共享桶缓存必须与线性答案一致。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Roster := preload("res://scripts/ground/combat_roster.gd")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
var _entities: Array = []


func _initialize() -> void:
	var failures: PackedStringArray = []
	var roster = _Roster.new()
	roster.detailed_stats_enabled = true
	var ships: Array = []
	_entities = ships
	var placements: Array = [
		{"pos": Vector2(0, 0), "team": 0},
		{"pos": Vector2(400, 40), "team": 1},
		{"pos": Vector2(-900, 80), "team": 1},
		{"pos": Vector2(1800, -50), "team": 2},
		{"pos": Vector2(80, 1200), "team": 0},
		{"pos": Vector2(80, 1240), "team": 2},
	]
	for item in placements:
		var ship: Ship = SHIP_SCENE.instantiate()
		ship.team_id = int(item.team)
		ship.npc_profile = null
		ship.use_player_pilot = false
		root.add_child(ship)
		ship.global_position = item.pos
		ship.set_process(false)
		ship.set_physics_process(false)
		ships.append(ship)
	process_frame.connect(func() -> void:
		roster.rebuild(root.get_tree())
		_Assert.keep(not (roster.ships.size() != ships.size()), "roster ships %s != spawned %s" % [roster.ships.size(), ships.size()], failures)
		var queries: Array = [
			{"from": Vector2(0, 0), "team": 0, "range": 500.0},
			{"from": Vector2(0, 0), "team": 0, "range": 2500.0},
			{"from": Vector2(400, 40), "team": 1, "range": 2000.0},
			{"from": Vector2(2000, 2000), "team": 0, "range": 400.0},
			{"from": Vector2(80, 1220), "team": 0, "range": 300.0},
		]
		for q in queries:
			var grid_hit: Ship = roster.nearest_hostile_ship(q.from, q.team, q.range)
			var linear_hit := _linear_ship(roster, q.from, q.team, q.range)
			_Assert.keep(not (grid_hit != linear_hit), "ship nearest mismatch from=%s team=%s range=%s" % [q.from, q.team, q.range], failures)
			var except: Combatant = ships[0]
			var grid_c: Combatant = roster.nearest_hostile_combatant(q.from, q.team, except)
			var linear_c := _linear_combatant(roster, q.from, q.team, except)
			_Assert.keep(not (grid_c != linear_c), "combatant nearest mismatch from=%s team=%s" % [q.from, q.team], failures)

		var near_a: Array = []
		var near_b: Array = []
		roster.collect_near(Vector2(0, 0), 500.0, near_a)
		roster.for_each_near(Vector2(0, 0), 500.0, func(c: Combatant) -> void: near_b.append(c))
		if near_a.size() != near_b.size():
			failures.append("collect_near size %s != for_each_near %s" % [near_a.size(), near_b.size()])
		else:
			for i in near_a.size():
				if near_a[i] != near_b[i]:
					failures.append("collect_near order mismatch at %s" % i)
					break
		_Assert.keep(not (int(roster.index_version) <= 0), "index_version should increase after rebuild", failures)

		# 缓存只保存格子顺序，不保存最终目标。单位在同一格内移动后，
		# 下一次查询必须立即看到新位置，无需使索引失效。
		var cached_from := Vector2(0, 0)
		var cached_before: Ship = roster.nearest_hostile_ship(cached_from, 0, 2500.0)
		ships[1].global_position = Vector2(450, 40)
		ships[1].notify_transform_changed()
		roster.tick(root.get_tree())
		var cached_after: Ship = roster.nearest_hostile_ship(cached_from, 0, 2500.0)
		var linear_after := _linear_ship(roster, cached_from, 0, 2500.0)
		_Assert.keep(not (cached_after != linear_after or cached_before == null), "same-cell move returned stale nearest ship", failures)

		# 跨越格子边界时，同时更新舰船和战斗单位索引。
		ships[1].global_position = Vector2(1024, 1024)
		ships[1].notify_transform_changed()
		roster.tick(root.get_tree())
		var moved_hit: Ship = roster.nearest_hostile_ship(Vector2(1024, 1000), 0, 500.0)
		_Assert.keep(not (moved_hit != ships[1]), "cross-cell move was not reflected in ship index hit=%s pos=%s stats=%s" % [moved_hit, ships[1].global_position, roster.get_query_stats()], failures)

		# 换队以及死亡/复活都作为增量状态变化处理。
		ships[2].team_id = 0
		roster.tick(root.get_tree())
		_Assert.keep(not (roster.nearest_hostile_ship(ships[0].global_position, 1, 3000.0) == ships[2]), "team change left stale hostile ship", failures)
		ships[2].is_dead = true
		ships[2]._notify_combat_state_changed()
		roster.tick(root.get_tree())
		_Assert.keep(not (roster.ships.has(ships[2]) or roster.combatants.has(ships[2])), "dead ship remained in roster", failures)
		ships[2].is_dead = false
		roster.mark_combat_state_dirty(ships[2])
		roster.tick(root.get_tree())
		_Assert.keep(roster.ships.has(ships[2]), "revived ship was not re-registered", failures)

		_check_team_buckets(roster, failures)
		# 注销再注册后，数组交换删除的顺序不一定是首次注册顺序。
		for ship in ships:
			ship.team_id = 0
		ships[1].team_id = 1
		ships[2].team_id = 1
		ships[1].global_position = Vector2(-100, 0)
		ships[2].global_position = Vector2(100, 0)
		_Assert.keep(roster.nearest_hostile_combatant(Vector2.ZERO, 0, null) == ships[1], "同距按注册顺序", failures)
		_Assert.keep(roster.nearest_hostile_combatant(Vector2.ZERO, 0, ships[1]) == ships[2], "排除自身", failures)
		# 构造旧的提前结束反例，不从名册读取参照。
		ships[0].global_position = Vector2(-1, 128)
		ships[0].team_id = 1
		ships[1].global_position = Vector2(-1, 257)
		ships[1].team_id = 1
		ships[2].global_position = Vector2(257, 128)
		ships[2].team_id = 2
		for ship in ships:
			ship.force_update_transform()
		for mode in 3:
			var pos := Vector2(250, 128)
			_Assert.keep(not (roster.nearest_hostile_ship(pos, 0, 1000.0) != ships[2]), "early exit counterexample mode=%d" % mode, failures)
			_Assert.keep(not (roster.nearest_hostile_ship(pos, 0, 7.0) != null), "strict range boundary mode=%d" % mode, failures)
		var rng := RandomNumberGenerator.new()
		rng.seed = 81921
		for trial in 300:
			for ship in ships:
				ship.global_position = Vector2(rng.randf_range(-20000, 20000), rng.randf_range(-20000, 20000))
				ship.team_id = rng.randi_range(0, 2)
				ship.force_update_transform()
			var pos := Vector2(rng.randf_range(-20000, 20000), rng.randf_range(-20000, 20000))
			# 最近敌舰查询封顶 16383px，和原生 cell radius 64 一致。
			_Assert.keep(not (roster.nearest_hostile_combatant(pos, 0, null) != _linear_combatant(roster, pos, 0, null)), "random nearest mismatch", failures)
			_check_team_buckets(roster, failures)
		# 保留诊断用线性模式，便于 A/B 对照。
		for q in queries:
			var linear_mode_hit: Ship = roster.nearest_hostile_ship(q.from, q.team, q.range)
			var expected := _linear_ship(roster, q.from, q.team, q.range)
			_Assert.keep(not (linear_mode_hit != expected), "forced linear mode mismatch from=%s team=%s" % [q.from, q.team], failures)
		for ship in ships:
			if is_instance_valid(ship):
				ship.free()
		if failures.is_empty():
			print("combat_roster_check: OK")
			finish_check(0)
		else:
			for line in failures:
				push_error("combat_roster_check: " + line)
			finish_check(1)
	, CONNECT_ONE_SHOT)


func _linear_ship(_roster, from: Vector2, team_id: int, max_range: float) -> Ship:
	var best: Ship = null
	var best_d := max_range * max_range
	for ship in _entities:
		if not is_instance_valid(ship) or ship.is_dead or ship.team_id == team_id:
			continue
		var d := from.distance_squared_to(ship.global_position)
		if d < best_d:
			best_d = d
			best = ship
	return best


func _linear_combatant(_roster, from: Vector2, team_id: int, except: Combatant) -> Combatant:
	var best: Combatant = null
	# 与 CombatRoster.nearest_hostile_combatant 的原生半径上限一致。
	var best_d := 16383.0 * 16383.0
	for other in _entities:
		var live := Combatant.live(other)
		if live == null or live == except or live.team_id == team_id:
			continue
		var d := live.global_position.distance_squared_to(from)
		if d < best_d:
			best_d = d
			best = live
	return best


func _check_team_buckets(roster, failures: PackedStringArray) -> void:
	for ship in _entities:
		if not is_instance_valid(ship) or ship.is_dead:
			continue
		_Assert.keep(not (roster.ships.count(ship) != 1 or roster.combatants.count(ship) != 1), "missing/duplicate live member", failures)
		for team in roster.ships_by_team:
			var count: int = roster.ships_by_team[team].count(ship)
			_Assert.keep(not (count != (1 if team == ship.team_id else 0)), "stale/duplicate team member", failures)
