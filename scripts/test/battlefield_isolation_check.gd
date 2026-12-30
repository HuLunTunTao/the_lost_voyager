extends "res://scripts/test/automated_check_tree.gd"

## 多井最小可复现隔离：两个独立 World2D 中相同坐标的舰船、名册与射线互不可见。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_isolation_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Roster := preload("res://scripts/ground/combat_roster.gd")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _make_ship(team: int, pos: Vector2, ship_name: String) -> Ship:
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = ship_name
	ship.team_id = team
	ship.position = pos
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.weapons_armed = false
	return ship


func _run() -> void:
	var failures: PackedStringArray = []
	var host_a: BattlefieldHost = _Host.new(&"well_a")
	var host_b: BattlefieldHost = _Host.new(&"well_b")
	host_a.name = "HostA"
	host_b.name = "HostB"
	root.add_child(host_a)
	root.add_child(host_b)
	# 独立 World2D：不共享彼此，也不共享测试根视口。
	var world_a := host_a.well_root.get_world_2d()
	var world_b := host_b.well_root.get_world_2d()
	_Assert.keep(world_a != world_b, "两井共享了同一个 World2D", failures)
	_Assert.keep(world_a != root.world_2d and world_b != root.world_2d, "井世界退回了根视口 World2D", failures)

	# 完全相同的坐标、名称、队伍分别放进两口井。
	var a_ally := host_a.spawn_ship(_make_ship(0, Vector2.ZERO, "Ally"), {"entity_id": &"a_ally"})
	var a_enemy := host_a.spawn_ship(_make_ship(1, Vector2(200, 0), "Enemy"), {"entity_id": &"a_enemy"})
	var b_ally := host_b.spawn_ship(_make_ship(0, Vector2.ZERO, "Ally"), {"entity_id": &"b_ally"})
	var b_enemy := host_b.spawn_ship(_make_ship(1, Vector2(200, 0), "Enemy"), {"entity_id": &"b_enemy"})
	await physics_frame
	await physics_frame

	# 名册隔离。
	_Assert.keep(host_a.roster.ships.size() == 2, "A 井名册应只有 2 艘，实际 %d" % host_a.roster.ships.size(), failures)
	_Assert.keep(host_b.roster.ships.size() == 2, "B 井名册应只有 2 艘，实际 %d" % host_b.roster.ships.size(), failures)
	_Assert.keep(host_a.roster.nearest_hostile_ship(Vector2.ZERO, 0, 5000.0) == a_enemy, "A 井最近敌舰串到别井", failures)
	_Assert.keep(host_b.roster.nearest_hostile_ship(Vector2.ZERO, 0, 5000.0) == b_enemy, "B 井最近敌舰串到别井", failures)
	_Assert.keep(_Roster.from_node(a_enemy) == host_a.roster, "A 井舰船解析到错误名册", failures)
	_Assert.keep(_Roster.from_node(b_enemy) == host_b.roster, "B 井舰船解析到错误名册", failures)
	_Assert.keep(a_enemy.get("_combat_roster") == host_a.roster, "A 井舰船未绑定本井名册", failures)
	_Assert.keep(b_enemy.get("_combat_roster") == host_b.roster, "B 井舰船未绑定本井名册", failures)

	# 物理空间隔离：同一射线的命中体只能来自各自井。
	var query := PhysicsRayQueryParameters2D.create(Vector2(-60, 0), Vector2(400, 0), 6, [a_ally.get_rid()])
	var hit_a := world_a.direct_space_state.intersect_ray(query)
	var query_b := PhysicsRayQueryParameters2D.create(Vector2(-60, 0), Vector2(400, 0), 6, [b_ally.get_rid()])
	var hit_b := world_b.direct_space_state.intersect_ray(query_b)
	_Assert.keep(hit_a.get("collider") == a_enemy, "A 井射线命中 %s，期望 a_enemy" % str(hit_a.get("collider")), failures)
	_Assert.keep(hit_b.get("collider") == b_enemy, "B 井射线命中 %s，期望 b_enemy" % str(hit_b.get("collider")), failures)

	# 手动固定步移动只推进本井实体。
	for tick in 30:
		host_a.advance_to(tick)
	a_ally.velocity = Vector2.ZERO
	_Assert.keep(a_enemy.global_position == Vector2(200, 0) or b_enemy.global_position == Vector2(200, 0), "无关舰位置异常", failures)
	_Assert.keep(b_ally.global_position == Vector2.ZERO and b_enemy.global_position == Vector2(200, 0) \
		and b_ally.velocity == Vector2.ZERO, "推进 A 井改变了 B 井实体", failures)
	# 重复/迟到 tick 不得再次推进。
	_Assert.keep(host_a.world_tick == 29 and host_a.step_count == 30, "A 井 tick 计数 %d/%d" % [host_a.world_tick, host_a.step_count], failures)
	_Assert.keep(not host_a.advance_to(29), "重复 tick 29 未被拒绝", failures)
	_Assert.keep(host_b.world_tick == -1 and host_b.step_count == 0, "B 井被 A 井推进带动", failures)

	# 静态物理世界互不可见：A 井移除敌舰不应影响 B 井射线。
	a_enemy.get_parent().remove_child(a_enemy)
	await physics_frame
	await physics_frame
	var hit_a2 := world_a.direct_space_state.intersect_ray(query)
	var hit_b2 := world_b.direct_space_state.intersect_ray(query_b)
	_Assert.keep(hit_a2.is_empty(), "A 井移除目标后射线仍命中 %s" % str(hit_a2.get("collider")), failures)
	_Assert.keep(hit_b2.get("collider") == b_enemy, "A 井移除目标破坏了 B 井射线", failures)
	if b_ally == null or a_ally == null:
		failures.append("舰船工厂返回空")
	a_enemy.free()
	if failures.is_empty():
		print("battlefield_isolation_check: OK (2 wells, same coords)")
		finish_check(0)
	else:
		print("battlefield_isolation_check: FAIL (%d)" % failures.size())
		finish_check(1)
