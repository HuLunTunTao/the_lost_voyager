extends "res://scripts/test/automated_check_tree.gd"

## Headless：综合场景含太空站、多队飞船、行星/恒星与 Parallax2D。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Census := preload("res://scripts/ground/combat_census.gd")

const EXPECTED_SHIPS := 150
const EXPECTED_FIGHTERS_PER_TEAM := 48
const EXPECTED_CRUISERS_PER_TEAM := 2

var _failures: PackedStringArray = []
var _ground: Node


func _initialize() -> void:
	var packed := load("res://scene/test/space_showcase_test.tscn") as PackedScene
	if packed == null:
		_failures.append("missing space_showcase_test.tscn")
		_finish()
		return
	_ground = packed.instantiate()
	if _ground == null or _ground.get_script() == null:
		_failures.append("scene root missing script")
		_finish()
		return
	root.add_child(_ground)
	process_frame.connect(_after_ready, CONNECT_ONE_SHOT)


func _after_ready() -> void:
	_failures.append_array(_check_scene())
	_finish()


func _check_scene() -> PackedStringArray:
	var failures: PackedStringArray = []
	var arena := _ground.get_node_or_null("Arena")
	_Assert.keep(not (arena == null), "missing Arena", failures)
	_Assert.keep(not (arena and arena.get_node_or_null("PlayerShip") != null), "PlayerShip should be removed; observer-only", failures)

	var station_count := 0
	var npc_count := 0
	var teams: Dictionary = {}
	if arena:
		for child in arena.get_children():
			if child is SpaceStation:
				station_count += 1
			if child is Ship:
				npc_count += 1
				var tid: int = child.team_id
				teams[tid] = int(teams.get(tid, 0)) + 1
	_Assert.keep(not (station_count < 6), "expected at least 6 stations, got %d" % station_count, failures)
	_Assert.keep(not (npc_count < EXPECTED_SHIPS), "expected %d spawned NPC ships, got %d" % [EXPECTED_SHIPS, npc_count], failures)
	for team in 3:
		if not teams.has(team):
			failures.append("missing ships on team %d" % team)
		elif int(teams[team]) != EXPECTED_FIGHTERS_PER_TEAM + EXPECTED_CRUISERS_PER_TEAM:
			failures.append("team %d expected %d ships, got %d" % [
				team, EXPECTED_FIGHTERS_PER_TEAM + EXPECTED_CRUISERS_PER_TEAM, int(teams[team])
			])

	var celestial := _ground.get_node_or_null("CelestialLayer")
	if celestial == null:
		failures.append("missing CelestialLayer")
	else:
		_Assert.keep(not (celestial.get_node_or_null("PlanetParallax/SpacePlanet") == null), "missing background planet", failures)
		_Assert.keep(not (celestial.get_node_or_null("StarParallax/SpaceStar") == null), "missing background star", failures)
		var planet_parallax := celestial.get_node_or_null("PlanetParallax") as Parallax2D
		var star_parallax := celestial.get_node_or_null("StarParallax") as Parallax2D
		if planet_parallax == null:
			failures.append("PlanetParallax missing Parallax2D")
		elif star_parallax == null:
			failures.append("StarParallax missing Parallax2D")
		elif planet_parallax.scroll_scale.x <= star_parallax.scroll_scale.x:
			failures.append("planet scroll_scale should exceed star scroll_scale")

	_Assert.keep(not (_ground.get_node_or_null("ObserverCamera") == null), "missing ObserverCamera", failures)
	var player_hud := _ground.get_node_or_null("PlayerHud")
	if player_hud == null:
		failures.append("missing PlayerHud")
	elif player_hud.visible:
		failures.append("observer start should hide PlayerHud")
	if _ground.get_node_or_null("FleetSpawner") == null:
		failures.append("missing FleetSpawner")
	else:
		var fleet = _ground.get_node("FleetSpawner")
		_Assert.keep(not (int(fleet.spawned_ships) < EXPECTED_SHIPS), "FleetSpawner should have spawned %d ships, got %s" % [EXPECTED_SHIPS, fleet.spawned_ships], failures)
		_Assert.keep(not (int(fleet.reinforcement_mode) != FleetSpawner.ReinforcementMode.REPLACE), "FleetSpawner should use REPLACE reinforcement", failures)
		_Assert.keep(not (int(fleet.guards_per_team) != 0), "FleetSpawner guards_per_team should be 0", failures)
	_Assert.keep(not (_ground.get_node_or_null("CombatLog") == null), "missing CombatLog", failures)
	_Assert.keep(not (_ground.get_node_or_null("CombatBenchHooks") == null), "missing CombatBenchHooks", failures)
	var live_restore := 0
	if arena:
		for child in arena.get_children():
			if child is SpaceStation and bool(child.get("auto_restore")):
				live_restore += 1
	_Assert.keep(not (live_restore < 6), "showcase stations should enable auto_restore, got %d" % live_restore, failures)
	if not ("combat_roster" in _ground) or _ground.combat_roster == null:
		failures.append("Ground missing combat_roster")
	else:
		var roster = _ground.combat_roster
		if not roster.has_method("for_each_hostile_ship"):
			failures.append("CombatRoster missing for_each_hostile_ship")
		else:
			_ground.combat_roster.rebuild(_ground.get_tree())
			var seen: Array = [0]
			roster.for_each_hostile_ship(Vector2.ZERO, 0, 20000.0, func(ship): seen[0] = int(seen[0]) + 1)
			_Assert.keep(not (int(seen[0]) < 1), "for_each_hostile_ship saw no hostiles", failures)
	_Assert.keep(not (not ("projectile_pool" in _ground) or _ground.projectile_pool == null), "Ground missing projectile_pool", failures)

	var hud := _ground.get_node_or_null("CombatCensusHud")
	if hud == null:
		failures.append("missing CombatCensusHud")
	else:
		hud.refresh(true)
		var clog = _ground.get_node_or_null("CombatLog")
		if clog and clog.has_method("refresh_status"):
			clog.call("refresh_status")
		var census_text := String(hud.census_label.text) if hud.census_label else ""
		for token in ["单位", "小船", "大船", "炮台", "太空站", "弹幕", "激光", "导弹", "爆炸", "ms"]:
			_Assert.keep(token in census_text, "census overlay missing %s, got: %s" % [token, census_text], failures)
		_Assert.keep(not (hud.fps_label == null or not "FPS" in String(hud.fps_label.text)), "census FPS label missing", failures)
		var extra := String(hud.extra_label.text) if hud.extra_label else ""
		_Assert.keep("三阵营混战" in extra, "showcase extra text missing, got: %s" % extra, failures)
		var field: Dictionary = _Census.capture(_ground)
		var expected_units := (
			int(field.get("fighters", 0))
			+ int(field.get("cruisers", 0))
			+ int(field.get("turrets", 0))
			+ int(field.get("stations", 0))
			+ int(field.get("buildings", 0))
		)
		_Assert.keep(not (int(field.get("units", -1)) != expected_units), "units should equal live fighters+cruisers+turrets+stations+buildings", failures)
		_Assert.keep(not (int(field.get("fighters", 0)) < 1), "expected live fighters in census, got %s" % field, failures)
		_Assert.keep(not (int(field.get("cruisers", 0)) < 1), "expected live cruisers in census, got %s" % field, failures)
		_Assert.keep(not (int(field.get("stations", 0)) < 6), "expected 6 live stations in census, got %s" % field.get("stations", 0), failures)
		_Assert.keep(not (int(field.get("turrets", 0)) < 1), "expected live turrets in census, got %s" % field, failures)

	if failures.is_empty():
		_check_arena(arena, failures)
	# 帧信号内结束采样，交由帧尾删除，避免打断仍在更新的渲染材质。
	_ground.queue_free()
	return failures


func _check_arena(arena: Node, failures: PackedStringArray) -> void:
	var fleet := _ground.get_node("FleetSpawner") as FleetSpawner
	var hooks := _ground.get_node("CombatBenchHooks")
	for profile in [fleet.fighter_profile, fleet.guard_profile, hooks.extra_npc_profile]:
		_Assert.keep(profile.flee_hp_ratio == 0 and profile.arena_radii == Vector3(2000, 2200, 2600), "invalid arena profile", failures)
	for profile in [_ground.AGGRESSIVE, _ground.GUARD]:
		_Assert.keep(profile.flee_hp_ratio > 0 and profile.arena_radii == Vector3.ZERO, "shared profile mutated", failures)
	var ship: Ship
	for child in arena.get_children():
		if child is Ship:
			var recipe: Dictionary = child.get_meta(FleetSpawner.FLEET_SPAWN_RECIPE)
			_Assert.keep(recipe.profile == fleet.fighter_profile, "replacement lost arena profile", failures)
			ship = child
	var pilot := ship.get_node("Pilot") as NpcPilot
	ship.hp = 1
	# 用固定位置驱动完整决策，独立验证进出边界和低血量行为。
	for radius in [3000, 2100, 1000]:
		ship.global_position = Vector2(radius, 0)
		var ok := pilot._native_controller.poll(ship, pilot, pilot.command, 1.0, false)
		var expected := "RETURN" if radius > 2000 else "ATTACK"
		_Assert.keep(ok and pilot.current_mode_name() == expected, "expected %s at %d: %s" % [expected, radius, pilot.current_mode_name()], failures)
		if radius == 3000:
			var snap: Dictionary = hooks.call("benchmark_snapshot")
			_Assert.keep(snap.outside == 1 and snap["return"] == 1 and snap.flee == 0, "incorrect mode census", failures)
			_Assert.keep(snap.radius_max == 3000 and snap.radius_p95 < 2600, "incorrect radius census", failures)
			_Assert.keep(pilot.native_inspect().move_goal == Vector2.ZERO, "return goal should be world origin", failures)
			# 模拟外漂时仍按住倒车，验证下一条驾驶指令实际消除惯性。
			ship.rotation_node.rotation = PI
			ship.velocity = Vector2(160, 0)
			ship._reversing = true
			pilot._native_controller.poll(ship, pilot, pilot.command, 1.0, false)
			var cmd := pilot.poll_command(ship)
			_Assert.keep(cmd.brake_only, "return must cancel reverse", failures)
			cmd.brake_strength = 1.0
			ship._apply_drive_command(cmd)
			ship._move(1.0 / 60.0)
			_Assert.keep(ship.velocity.length() < 160, "return accelerated outward", failures)
			ship.velocity = Vector2.ZERO
			ship._move(1.0 / 60.0)
			_Assert.keep(ship.velocity.is_zero_approx(), "held brake restarted reverse", failures)


func _finish() -> void:
	if _failures.is_empty():
		print("space_showcase_check: OK")
		finish_check(0)
	else:
		for line in _failures:
			push_error("space_showcase_check: " + line)
		finish_check(1)
