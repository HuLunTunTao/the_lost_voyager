extends SceneTree

## Headless：FleetSpawner 不依赖 Showcase，能刷初始舰、波次增援与 REPLACE home 补员。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Spawner := preload("res://scripts/ground/fleet_spawner.gd")
const AGGRESSIVE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")

var _failures: PackedStringArray = []


func _initialize() -> void:
	var host := Node2D.new()
	host.name = "Arena"
	root.add_child(host)
	var spawner = _Spawner.new()
	spawner.name = "FleetSpawner"
	spawner.spawn_parent_path = NodePath("../Arena")
	spawner.team_count = 2
	spawner.initial_fighters = 2
	spawner.initial_cruisers = 1
	spawner.guards_per_team = 0
	spawner.fighter_hp = 200
	spawner.cruiser_hp = 400
	spawner.fighter_profile = AGGRESSIVE
	spawner.guard_profile = AGGRESSIVE
	spawner.reinforcing = false
	spawner.reinforcement_mode = _Spawner.ReinforcementMode.WAVES
	spawner.wave_min = 5
	spawner.wave_max = 5
	spawner.wave_first_delay = 0.0
	spawner.wave_interval = 0.01
	spawner.wave_team_stagger = 0.0
	root.add_child(spawner)
	process_frame.connect(_after_ready.bind(spawner, host), CONNECT_ONE_SHOT)


func _after_ready(spawner, host: Node2D) -> void:
	_failures.append_array(_check_spawner(spawner, host))
	spawner.free()
	host.free()
	_run_replace_check.call_deferred()


func _check_spawner(spawner, host: Node2D) -> PackedStringArray:
	var failures: PackedStringArray = []
	spawner.spawn_initial()
	var expected: int = (int(spawner.initial_fighters) + int(spawner.initial_cruisers)) * int(spawner.team_count)
	_Assert.keep(not (int(spawner.spawned_ships) != expected), "initial spawned %s expected %s" % [spawner.spawned_ships, expected], failures)
	var fighters := 0
	var cruisers := 0
	for child in host.get_children():
		if child is BattlecruiserShip:
			cruisers += 1
		elif child is Ship:
			fighters += 1
	_Assert.keep(not (fighters != spawner.initial_fighters * spawner.team_count), "fighters %s expected %s" % [fighters, spawner.initial_fighters * spawner.team_count], failures)
	_Assert.keep(not (cruisers != spawner.initial_cruisers * spawner.team_count), "cruisers %s expected %s" % [cruisers, spawner.initial_cruisers * spawner.team_count], failures)
	var hp_ok := false
	for child in host.get_children():
		if child is Ship and not (child is BattlecruiserShip) and (child as Ship).hp_max == 200:
			hp_ok = true
			break
	_Assert.keep(hp_ok, "fighter hp_max should follow fighter_hp", failures)
	spawner.tick_waves(0.02)
	_Assert.keep(not (int(spawner.wave_ships) != 0), "waves should not fire while reinforcing is off", failures)
	spawner.reinforcing = true
	spawner.tick_waves(0.02)
	_Assert.keep(not (int(spawner.wave_ships) != spawner.wave_min * spawner.team_count), "wave ships %s expected %s" % [spawner.wave_ships, spawner.wave_min * spawner.team_count], failures)
	_Assert.keep(not (int(spawner.wave_index[0]) != 1), "wave index should advance", failures)
	return failures


func _run_replace_check() -> void:
	await _check_spawn_supply_flags()
	await _check_replace_mode()
	_finish()


func _check_spawn_supply_flags() -> void:
	var host := Node2D.new()
	host.name = "SupplyArena"
	root.add_child(host)
	var spawner = _Spawner.new()
	spawner.name = "SupplySpawner"
	spawner.spawn_parent_path = NodePath("../SupplyArena")
	spawner.team_count = 1
	spawner.initial_fighters = 1
	spawner.initial_cruisers = 0
	spawner.guards_per_team = 0
	spawner.fighter_hp = 200
	spawner.fighter_profile = AGGRESSIVE
	spawner.spawn_overheat_disabled = true
	spawner.spawn_infinite_ammo = true
	root.add_child(spawner)
	spawner.spawn_initial()
	if host.get_child_count() != 1:
		_failures.append("supply setup should spawn 1 ship")
		spawner.free()
		host.free()
		return
	var ship := host.get_child(0) as Ship
	_Assert.keep(ship.overheat_disabled, "spawn_overheat_disabled should apply to spawned ship", _failures)
	_Assert.keep(ship.infinite_ammo, "spawn_infinite_ammo should apply to spawned ship", _failures)
	ship.cooling_remaining = 1.0
	ship.is_thrusting = true
	ship._tick_heat(1.0, 1.0)
	_Assert.keep(not (absf(ship.cooling_remaining - ship.heat_capacity) > 0.001), "overheat-disabled ship should stay at full cooling after thrust", _failures)
	var weapon: Weapon = ship.weapon_slots[0].weapon if not ship.weapon_slots.is_empty() else null
	if weapon:
		weapon.ammo = weapon.ammo_cost
		_Assert.keep(weapon.has_ammo_for_shot(), "infinite ammo weapon should pass has_ammo_for_shot", _failures)
		var ground := Ground.new()
		ground.name = "SupplyProjectileGround"
		root.add_child(ground)
		if weapon.try_fire(ship, Vector2.RIGHT, ship.team_id):
			_Assert.keep(not (weapon.ammo != weapon.ammo_cost), "infinite ammo try_fire should not consume ammo", _failures)
		else:
			_failures.append("infinite ammo kinetic try_fire failed without a projectile pool")
		ground.free()
	spawner.free()
	host.free()
	await process_frame


func _check_replace_mode() -> void:
	var host := Node2D.new()
	host.name = "ReplaceArena"
	root.add_child(host)
	var spawner = _Spawner.new()
	spawner.name = "ReplaceSpawner"
	spawner.spawn_parent_path = NodePath("../ReplaceArena")
	spawner.team_count = 1
	spawner.initial_fighters = 1
	spawner.initial_cruisers = 0
	spawner.guards_per_team = 0
	spawner.fighter_hp = 200
	spawner.fighter_profile = AGGRESSIVE
	spawner.reinforcing = true
	spawner.reinforcement_mode = _Spawner.ReinforcementMode.REPLACE
	spawner.replace_delay_sec = 0.05
	root.add_child(spawner)
	spawner.spawn_initial()
	if host.get_child_count() != 1:
		_failures.append("replace setup should spawn 1 ship, got %d" % host.get_child_count())
		spawner.free()
		host.free()
		return
	var ship := host.get_child(0) as Ship
	var death_pos := ship.global_position
	var home_pos := spawner._replace_spawn_pos(0, false, String(ship.get_meta(_Spawner.FLEET_UID, ship.name)))
	var spawned_before := int(spawner.spawned_ships)
	ship.hit(99999)
	for _i in 8:
		await process_frame
	_Assert.keep(not (host.get_child_count() != 1), "replace mode should keep 1 live ship, got %d" % host.get_child_count(), _failures)
	_Assert.keep(not (int(spawner.wave_ships) != 0), "replace mode should not spawn wave ships", _failures)
	_Assert.keep(not (int(spawner.spawned_ships) <= spawned_before), "replace mode should increment spawned_ships after respawn", _failures)
	var replacement := host.get_child(0) as Ship
	if replacement.global_position.distance_to(home_pos) > 1.0:
		_failures.append("replacement should spawn at fleet home slot, not death pos (home dist %.1f death dist %.1f)" % [
			replacement.global_position.distance_to(home_pos),
			replacement.global_position.distance_to(death_pos),
		])
	spawner.tick_waves(1.0)
	_Assert.keep(not (int(spawner.wave_ships) != 0), "replace mode tick_waves should stay idle", _failures)
	spawner.free()
	host.free()


func _finish() -> void:
	if _failures.is_empty():
		print("fleet_spawner_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("fleet_spawner_check: " + line)
		quit(1)
