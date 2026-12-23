extends SceneTree

## Headless：CombatBenchHooks 不依赖 Showcase，能隔离、改 roster、给出稳定 snapshot 键。

const _Assert := preload("res://scripts/test/check_assert.gd")

const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const STATION_SCENE := preload("res://scene/entity/building/space_station.tscn")
const _Hooks := preload("res://scripts/showcase/combat_bench_hooks.gd")
const _Roster := preload("res://scripts/ground/combat_roster.gd")
const _Log := preload("res://scripts/showcase/combat_log.gd")

const SNAP_KEYS: PackedStringArray = [
	"elapsed_s", "ships", "ships_visible", "ships_processing", "ships_colliding",
	"ships_can_fire", "turrets", "turrets_physics", "turrets_can_fire", "stations",
	"spawned_ships", "dead_ships", "wave_ships", "restores", "projectiles",
	"kinetics", "lasers", "missiles", "explosions", "pool_idle", "pool_live",
	"roster", "isolate", "reinforcing",
]

var _failures: PackedStringArray = []


class GroundFixture extends Node2D:
	var combat_roster


func _initialize() -> void:
	var ground := GroundFixture.new()
	ground.name = "BenchGround"
	ground.combat_roster = _Roster.new()
	var arena := Node2D.new()
	arena.name = "Arena"
	var clog = _Log.new()
	clog.name = "CombatLog"
	clog.log_path = "user://combat_bench_hooks_check.log"
	clog.log_tag = "bench-check"
	clog.arena_path = NodePath("../Arena")
	clog.fleet_path = NodePath()
	clog.census_hud_path = NodePath()
	clog.census_interval = 0.0
	clog.status_interval = 0.0
	var hooks = _Hooks.new()
	hooks.name = "CombatBenchHooks"
	hooks.arena_path = NodePath("../Arena")
	hooks.fleet_path = NodePath()
	hooks.combat_log_path = NodePath("../CombatLog")
	hooks.background_path = NodePath()
	hooks.celestial_path = NodePath()
	hooks.player_hud_path = NodePath()
	hooks.census_hud_path = NodePath()
	root.add_child(ground)
	ground.add_to_group(_Roster.GROUND_GROUP)
	ground.add_child(arena)
	ground.add_child(clog)
	ground.add_child(hooks)
	process_frame.connect(_after_ready.bind(ground, arena, hooks, clog), CONNECT_ONE_SHOT)


func _after_ready(ground: Node2D, arena: Node2D, hooks, clog) -> void:
	_failures.append_array(_check_hooks(ground, arena, hooks, clog))
	hooks.free()
	clog.free()
	ground.free()
	Weapon.block_laser_and_melee = false
	_finish()


func _check_hooks(ground: Node2D, arena: Node2D, hooks, clog) -> PackedStringArray:
	var failures: PackedStringArray = []
	_Assert.keep(not (_Hooks.host_of(ground) != hooks), "host_of should find CombatBenchHooks child", failures)
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = "BenchFighter"
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	arena.add_child(ship)
	var station := STATION_SCENE.instantiate() as SpaceStation
	station.name = "BenchStation"
	station.process_mode = Node.PROCESS_MODE_DISABLED
	arena.add_child(station)
	clog.watch_ship(ship)
	clog.watch_station(station)
	hooks.configure_benchmark({
		"isolate": {"npcs": "hide"},
	})
	_Assert.keep(not (ship.visible), "npc hide isolate should hide the ship", failures)
	var hide_snap: Dictionary = hooks.benchmark_snapshot()
	_Assert.keep(not (int(hide_snap.get("ships_visible", -1)) != 0), "hidden ship should not count as visible", failures)
	_Assert.keep((hide_snap.get("isolate", {}) as Dictionary).has("npcs"), "snapshot isolate should keep applied modes", failures)
	ship.visible = true
	hooks.configure_benchmark({"isolate": {"npcs": "stop_fire", "weapons": "projectiles_only"}})
	_Assert.keep(bool(ship.get_meta(_Hooks.BLOCK_FIRE, false)), "stop_fire should set bench_block_fire", failures)
	_Assert.keep(Weapon.block_laser_and_melee, "projectiles_only should block laser/melee", failures)
	var fire_snap: Dictionary = hooks.benchmark_snapshot()
	_Assert.keep(not (int(fire_snap.get("ships_can_fire", -1)) != 0), "blocked ship should not count as can_fire", failures)
	_Assert.keep(not (int(fire_snap.get("stations", 0)) < 1), "snapshot should see the station", failures)
	_Assert.keep(not (int(fire_snap.get("dead_ships", -1)) != 0), "dead_ships should read 0 from CombatLog", failures)
	for key in SNAP_KEYS:
		_Assert.keep(fire_snap.has(key), "snapshot missing key %s" % key, failures)
	ship.hp = 0
	ship.is_dead = true
	ship.free()
	var after: Dictionary = hooks.benchmark_snapshot()
	_Assert.keep(not (int(after.get("dead_ships", 0)) != 1), "snapshot dead_ships should follow CombatLog, got %s" % after.get("dead_ships", -1), failures)
	station.free()
	return failures


func _finish() -> void:
	if _failures.is_empty():
		print("combat_bench_hooks_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("combat_bench_hooks_check: " + line)
		quit(1)
