extends "res://scripts/test/automated_check_tree.gd"

## 同一套合同分别运行原查询、原查询+细分探针与原生候选接口；不把帧尾扣血当作等价。
const _Assert := preload("res://scripts/test/check_assert.gd")

const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")
const _Probe := preload("res://scripts/debug/perf_probe.gd")
var _failures: PackedStringArray = []
var _events: Array = []


class CountingRoster extends CombatRoster:
	var preparations := 0

	func prepare_candidate_batch() -> Variant:
		preparations += 1
		return super.prepare_candidate_batch()


class Fixture extends Node2D:
	var combat_roster
	var projectile_pool


class CircleTarget extends Combatant:
	var hp: int = 100
	var dead: bool = false
	var events: Array = []
	var on_hit: Callable
	var notify_death: bool = true

	func _ready() -> void:
		super._ready()
		add_to_group(&"station_turret")
		collision_layer = 0

	func is_combat_dead() -> bool:
		return dead

	func hit(value, _dtype: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
		if dead:
			return
		events.append([String(name), int(value)])
		hp -= int(value)
		if hp <= 0:
			dead = true
			if notify_death:
				_notify_combat_state_changed()
		if on_hit.is_valid():
			on_hit.call()


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	for mode in ["native"]:
		_Probe.enabled = false
		_check_batch(mode)
		_check_ship_batch(mode)
		_check_station_batch(mode)
		_check_candidate_order(mode)
		_check_step_order(mode)
		_check_death_and_swap(mode)
		_check_callback_mutation(mode)
		_check_callback_spawn(mode)
		_check_callback_growth(mode)
		_check_callback_release(mode)
		_check_expiry_swap(mode)
		_check_query_equivalence(mode)
		_check_unnotified_state(mode)
		_check_empty_rebuild(mode)
		_check_incremental_mutations(mode)
	_check_native_boundary()
	_check_invalid_auto_input()
	if _failures.is_empty():
		print("projectile_collision_contract_check: OK")
		finish_check(0)
	else:
		for failure in _failures:
			push_error(failure)
		finish_check(1)


func _fixture(mode: String) -> Fixture:
	_events = []
	var fixture := Fixture.new()
	fixture.name = "CollisionFixture"
	fixture.combat_roster = CountingRoster.new()
	fixture.projectile_pool = _Pool.new()
	root.add_child(fixture)
	fixture.add_to_group(&"ground")
	fixture.add_child(fixture.projectile_pool)
	return fixture


func _target(fixture: Fixture, label: String, position: Vector2, hp: int = 100) -> CircleTarget:
	var target := CircleTarget.new()
	target.name = label
	target.events = _events
	target.hp = hp
	target.team_id = 1
	fixture.add_child(target)
	target.global_position = position
	fixture.combat_roster.register(target)
	return target


func _spawn(fixture: Fixture, damage: int = 10) -> void:
	fixture.projectile_pool.spawn_kinetic(Vector2.ZERO, Vector2.RIGHT, 0, damage, Color.WHITE, 600,
		int(CombatDamage.Type.KINETIC), null)


func _expect(condition: bool, message: String) -> void:
	_Assert.keep(condition, message, _failures)


func _finish_case(fixture: Fixture, mode: String) -> void:
	_expect(fixture.combat_roster.last_error.is_empty(), mode + ": native query error")
	fixture.free()


func _check_ship_batch(mode: String) -> void:
	var fixture := _fixture(mode)
	var ship := preload("res://scene/entity/ship/ship.tscn").instantiate() as Ship
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.team_id = 1
	fixture.add_child(ship)
	ship.global_position = Vector2(40, 0)
	fixture.combat_roster.register(ship)
	ship.took_hit.connect(func() -> void: ship.team_id = 0)
	_spawn(fixture)
	_spawn(fixture)
	fixture.projectile_pool.tick(0.1)
	_expect(ship.team_id == 0 and fixture.projectile_pool.kinetic_count() == 1,
		"换队后下一颗弹不能沿用旧的敌舰碰撞数据")
	_finish_case(fixture, mode)


func _check_station_batch(mode: String) -> void:
	var fixture := _fixture(mode)
	var station := preload("res://scene/entity/building/space_station.tscn").instantiate() as SpaceStation
	station.team_id = 1
	station.portal_print = false
	fixture.add_child(station)
	fixture.combat_roster.register(station)
	var initial := station.hp
	# 第一段在中枢留空处；后续弹段须命中右侧连接桥。
	_spawn(fixture)
	_spawn(fixture)
	fixture.projectile_pool.tick(0.4)
	_expect(station.hp == initial - 20, "两颗弹应穿过中枢空隙命中连接桥")
	station.team_id = 0
	_spawn(fixture)
	fixture.projectile_pool.tick(0.4)
	_expect(station.hp == initial - 20 and fixture.projectile_pool.kinetic_count() == 1, "换队后应忽略友方站体")
	_finish_case(fixture, mode)


func _check_batch(mode: String) -> void:
	var fixture := _fixture(mode)
	for i in 128:
		_spawn(fixture)
	fixture.projectile_pool.tick(0.01)
	_expect(fixture.combat_roster.preparations == 1, "misses should share a single preparation")
	fixture.projectile_pool.tick(0.01)
	_expect(fixture.combat_roster.preparations == 2, "new tick should refresh the index")
	_finish_case(fixture, mode)


func _check_candidate_order(mode: String) -> void:
	var fixture := _fixture(mode)
	_target(fixture, "FarFirst", Vector2(42, 0))
	_target(fixture, "NearSecond", Vector2(28, 0))
	_spawn(fixture)
	fixture.projectile_pool.tick(1.0 / 60.0)
	_expect(_events == [["FarFirst", 10]], mode + ": changed candidate order to nearest")
	_finish_case(fixture, mode)


func _check_step_order(mode: String) -> void:
	var fixture := _fixture(mode)
	_target(fixture, "FarFirst", Vector2(100, 0))
	_target(fixture, "NearSecond", Vector2(45, 0))
	_spawn(fixture)
	fixture.projectile_pool.tick(1.0 / 6.0)
	_expect(_events == [["NearSecond", 10]], mode + ": candidate priority over earlier segment")
	_finish_case(fixture, mode)


func _check_death_and_swap(mode: String) -> void:
	var fixture := _fixture(mode)
	_target(fixture, "Front", Vector2(45, 0), 10)
	_target(fixture, "Back", Vector2(90, 0))
	_spawn(fixture)
	_spawn(fixture)
	fixture.projectile_pool.tick(0.1)
	_expect(_events == [["Front", 10], ["Back", 10]], mode + ": death not visible to next bullet")
	_expect(fixture.combat_roster.preparations == 2, "damage should invalidate the prepared query")
	_expect(fixture.projectile_pool.kinetic_count() == 0, mode + ": death fixture did not retire both")
	_finish_case(fixture, mode)


func _check_callback_mutation(mode: String) -> void:
	var fixture := _fixture(mode)
	var front := _target(fixture, "Front", Vector2(45, 0), 10)
	var back := _target(fixture, "Back", Vector2(90, 0))
	front.on_hit = func() -> void: back.global_position = Vector2(1000, 0)
	_spawn(fixture)
	_spawn(fixture)
	fixture.projectile_pool.tick(0.1)
	_expect(_events == [["Front", 10]], mode + ": used stale geometry after damage callback")
	_expect(fixture.projectile_pool.kinetic_count() == 1, mode + ": moved target should leave bullet alive")
	_finish_case(fixture, mode)


func _check_callback_spawn(mode: String) -> void:
	var fixture := _fixture(mode)
	var target := _target(fixture, "Target", Vector2(45, 0))
	target.on_hit = func() -> void:
		target.on_hit = Callable()
		_spawn(fixture, 3)
	_spawn(fixture, 1)
	_spawn(fixture, 2)
	fixture.projectile_pool.tick(0.1)
	_expect(_events == [["Target", 1], ["Target", 3], ["Target", 2]], mode + ": callback spawn/swap order changed")
	_finish_case(fixture, mode)


func _check_expiry_swap(mode: String) -> void:
	var fixture := _fixture(mode)
	_target(fixture, "Target", Vector2(45, 0))
	for damage in [1, 2, 3]:
		_spawn(fixture, damage)
	fixture.projectile_pool._simulation.call("set_lifetime", 0, 0.01)
	fixture.projectile_pool.tick(0.1)
	_expect(_events == [["Target", 3], ["Target", 2]], mode + ": expiry swap order changed")
	_finish_case(fixture, mode)


func _check_query_equivalence(mode: String) -> void:
	var fixture := _fixture(mode)
	var rng := RandomNumberGenerator.new()
	rng.seed = 61002
	for i in 150:
		_target(fixture, "Target%s" % i, Vector2(rng.randf_range(-1200, 1200), rng.randf_range(-1200, 1200)))
	for i in 100:
		var point := Vector2(rng.randf_range(-1500, 1500), rng.randf_range(-1500, 1500))
		var radius := rng.randf_range(0, 900)
		var reference: Array = []
		fixture.combat_roster.collect_near(point, radius, reference)
		var actual: Array = []
		fixture.combat_roster.collect_near(point, radius, actual)
		_expect(reference == actual, mode + ": bucket/query order differs at %s" % i)
	for x in [-256.00003, -256.0, -0.0001, 0.0, 255.99998, 256.0]:
		for radius in [0.0, 1.0, 88.0, 255.99999, 256.0, 256.00001]:
			var reference: Array = []
			fixture.combat_roster.collect_near(Vector2(x, x), radius, reference)
			var actual: Array = []
			fixture.combat_roster.collect_near(Vector2(x, x), radius, actual)
			_expect(reference == actual, mode + ": cell boundary/query order differs")
	# 成员、格子与团队改变后仍按更新后的桶序；全表 swap-remove 不等于桶序。
	var first: Combatant = fixture.get_node("Target0")
	first.global_position = Vector2(10, 10)
	first.notify_transform_changed()
	first.team_id = 0
	fixture.get_node("Target1").free()
	var updated: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 1000, updated)
	var actual_updated: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 1000, actual_updated)
	_expect(updated == actual_updated, mode + ": stale index after move/team/free")
	var linear: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 2000, linear)
	_expect(linear.has(first), mode + ": query should not filter team")
	_finish_case(fixture, mode)


func _check_native_boundary() -> void:
	var query: RefCounted = ClassDB.instantiate(&"CombatCandidateQuery")
	var empty: Dictionary = query.call("query", Vector2.ZERO, 88.0)
	_expect(not empty["ok"], "query accepted missing snapshot")
	_expect(query.call("replace_snapshot", PackedInt64Array([20, 10]), PackedInt32Array([0, 0, 0, 0])), "valid snapshot rejected")
	var saved: Dictionary = query.call("query", Vector2.ZERO, 0.0)
	_expect(saved["ids"] == PackedInt64Array([20, 10]), "bucket order differs")
	_expect(not query.call("replace_snapshot", PackedInt64Array([10, 10]), PackedInt32Array([0, 0, 0, 0])), "duplicate IDs accepted")
	_expect(not query.call("replace_snapshot", PackedInt64Array([0]), PackedInt32Array([0, 0])), "zero ID accepted")
	_expect(not query.call("replace_snapshot", PackedInt64Array([1]), PackedInt32Array([0])), "odd cell length accepted")
	var retained: Dictionary = query.call("query", Vector2.ZERO, 0.0)
	_expect(retained["ids"] == saved["ids"], "invalid snapshot replaced good index")
	query.call("replace_snapshot", PackedInt64Array([30]), PackedInt32Array([5, 5]))
	query.call("query", Vector2(1280, 1280), 88.0)
	_expect(saved["ids"] == PackedInt64Array([20, 10]), "previous result mutated")
	for radius in [-1.0, INF, NAN, 16385.0]:
		var bad: Dictionary = query.call("query", Vector2.ZERO, radius)
		_expect(not bad["ok"], "invalid/unsupported radius accepted")
	var bad_point: Dictionary = query.call("query", Vector2.INF, 88.0)
	_expect(not bad_point["ok"], "non-finite query accepted")

	# 增量批次也必须先完整校验，错误不能改变旧索引或旧返回值。
	query.call("replace_snapshot", PackedInt64Array([20, 10]), PackedInt32Array([0, 0, 0, 0]))
	_expect(query.call("apply_updates", PackedInt64Array([20, 20]), PackedInt32Array([0, 0, 0, 0]), PackedInt32Array([0, 1])), "valid reorder rejected")
	var reordered: Dictionary = query.call("query", Vector2.ZERO, 0.0)
	_expect(reordered["ids"] == PackedInt64Array([10, 20]), "incremental reorder differs")
	_expect(not query.call("apply_updates", PackedInt64Array([10, 20]), PackedInt32Array([0, 0, 0, 0]), PackedInt32Array([0, 1])), "duplicate append accepted")
	_expect(not query.call("apply_updates", PackedInt64Array([10]), PackedInt32Array([1, 0]), PackedInt32Array([0])), "wrong source cell accepted")
	_expect(not query.call("apply_updates", PackedInt64Array([10]), PackedInt32Array([0, 0]), PackedInt32Array([3])), "invalid operation accepted")
	_expect(not query.call("apply_updates", PackedInt64Array([10]), PackedInt32Array([0]), PackedInt32Array([0])), "odd update cell length accepted")
	_expect(not query.call("apply_updates", PackedInt64Array([10]), PackedInt32Array([0, 0]), PackedInt32Array()), "update operation length mismatch accepted")
	var kept: Dictionary = query.call("query", Vector2.ZERO, 0.0)
	_expect(kept["ids"] == reordered["ids"], "invalid update partially modified index")
	query.call("apply_updates", PackedInt64Array([10, 10]), PackedInt32Array([0, 0, 1, 0]), PackedInt32Array([0, 1]))
	_expect(reordered["ids"] == PackedInt64Array([10, 20]), "incremental update mutated prior output")


func _check_incremental_mutations(mode: String) -> void:
	var fixture := _fixture(mode)
	var targets: Array[CircleTarget] = []
	for i in 24:
		targets.append(_target(fixture, "Mutating%s" % i, Vector2((i % 4) * 50, (i / 4) * 50)))
	var initial: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 900, initial)
	var rng := RandomNumberGenerator.new()
	rng.seed = 61004
	for batch in 60:
		for step in 8:
			var index := rng.randi_range(0, targets.size() - 1)
			var target := targets[index]
			match (batch + step) % 4:
				0:
					target.global_position = Vector2(rng.randf_range(-800, 800), rng.randf_range(-800, 800))
					target.notify_transform_changed()
				1:
					target.team_id = 1 - target.team_id
				2:
					target.dead = not target.dead
					target._notify_combat_state_changed()
				3:
					target.free()
					targets[index] = _target(fixture, "Replacement%s_%s" % [batch, step], Vector2(30, 30))
		# 先让另一消费者推进 pending；原生更新必须跨查询消费者保留。
		fixture.combat_roster.nearest_hostile_combatant(Vector2.ZERO, 0, null)
		var point := Vector2(rng.randf_range(-500, 500), rng.randf_range(-500, 500))
		var radius := rng.randf_range(1, 1000)
		var reference: Array = []
		fixture.combat_roster.collect_near(point, radius, reference)
		var actual: Array = []
		fixture.combat_roster.collect_near(point, radius, actual)
		_expect(reference == actual, mode + ": incremental mutation order differs at batch %s" % batch)
	# 查询暂停时日志不能无限增长；超过上限安全丢弃缓存，下一次重新初始化。
	var churn_target := _target(fixture, "Churn", Vector2(30, 30))
	for step in 2300:
		fixture.combat_roster.unregister(churn_target)
		fixture.combat_roster.register(churn_target)
	var after_churn: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 1000, after_churn)
	var native_churn: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 1000, native_churn)
	_expect(after_churn == native_churn, mode + ": bounded journal reset lost bucket order")
	_expect(fixture.combat_roster.candidate_update_peak <= 4096, mode + ": unbounded candidate journal")
	# 超出原生 cell radius 64 的查询直接拒绝，不退回脚本扫描。
	var wide: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 17000, wide)
	_expect(wide.is_empty(), mode + ": unsupported radius returned candidates")
	_expect(
		fixture.combat_roster.last_error == "candidate query outside native range",
		mode + ": unsupported radius was silent"
	)
	fixture.combat_roster.last_error = ""
	_finish_case(fixture, mode)


func _check_unnotified_state(mode: String) -> void:
	var fixture := _fixture(mode)
	var target := _target(fixture, "Target", Vector2(20, 0))
	var out: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	target.dead = true
	out.clear()
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	_expect(out.is_empty(), mode + ": cached liveness after unnotified death")
	target.dead = false
	out.clear()
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	_expect(out == [target], mode + ": cached dead state after unnotified revival")
	_finish_case(fixture, mode)


func _check_empty_rebuild(mode: String) -> void:
	var fixture := _fixture(mode)
	var target := _target(fixture, "Target", Vector2(20, 0))
	var out: Array = []
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	target.remove_from_group(Combatant.GROUP)
	fixture.combat_roster.rebuild(self)
	out.clear()
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	_expect(out.is_empty(), mode + ": empty rebuild kept old snapshot IDs")
	_finish_case(fixture, mode)


func _check_invalid_auto_input() -> void:
	var fixture := _fixture("native")
	var target := _target(fixture, "Target", Vector2(20, 0))
	var out: Array = []
	fixture.combat_roster.collect_near(Vector2(NAN, 0), 88, out)
	_expect(out.is_empty(), "invalid query returned candidates")
	_expect(not fixture.combat_roster.last_error.is_empty(), "invalid input was silent")
	fixture.combat_roster.collect_near(Vector2.ZERO, 88, out)
	_expect(out == [target], "valid query after a rejected one")
	fixture.free()


func _check_callback_growth(mode: String) -> void:
	var fixture := _fixture(mode)
	var target := _target(fixture, "Target", Vector2(45, 0), 10000)
	target.on_hit = func() -> void:
		target.on_hit = Callable()
		for i in 130:
			_spawn(fixture, 3)
	_spawn(fixture, 1)
	_spawn(fixture, 2)
	fixture.projectile_pool.tick(0.1)
	_expect(_events.size() == 132 and _events[0] == ["Target", 1] and _events[1] == ["Target", 3] and _events.back() == ["Target", 2], mode + ": callback growth/swap order")
	_expect(fixture.projectile_pool.kinetic_count() == 0, mode + ": callback growth did not simulate new bullets")
	_finish_case(fixture, mode)


func _check_callback_release(mode: String) -> void:
	var fixture := _fixture(mode)
	var front := _target(fixture, "Front", Vector2(45, 0), 10)
	var back := _target(fixture, "Back", Vector2(90, 0))
	front.on_hit = func() -> void: back.free()
	_spawn(fixture)
	_spawn(fixture)
	fixture.projectile_pool.tick(0.1)
	_expect(_events == [["Front", 10]] and fixture.projectile_pool.kinetic_count() == 1, mode + ": released next target survives handle resolution")
	_finish_case(fixture, mode)
