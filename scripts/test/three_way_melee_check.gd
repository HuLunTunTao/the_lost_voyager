extends SceneTree

## Headless：三方混战场能装载，21 艘船、三队、障碍、加厚血量都在。

const _Assert := preload("res://scripts/test/check_assert.gd")

const SCENE_PATH := "res://scene/test/three_way_melee.tscn"
const EXPECTED_SHIPS := 21
const FIGHTER_HP := 900
const CRUISER_HP := 2800

var _root: Node
var _failures: PackedStringArray = []


func _initialize() -> void:
	var packed := load(SCENE_PATH) as PackedScene
	if packed == null:
		_failures.append("three_way_melee.tscn failed to load")
		_finish()
		return
	_root = packed.instantiate()
	root.add_child(_root)
	physics_frame.connect(_check_spawn, CONNECT_ONE_SHOT)


func _check_spawn() -> void:
	physics_frame.connect(_assert_world, CONNECT_ONE_SHOT)


func _assert_world() -> void:
	var ships: Array[Ship] = []
	for node in root.get_tree().get_nodes_in_group("plane"):
		if node is Ship and not (node as Ship).is_dead:
			ships.append(node as Ship)
	_Assert.keep(not (ships.size() != EXPECTED_SHIPS), "ships=%d, expected %d" % [ships.size(), EXPECTED_SHIPS], _failures)
	var by_team: Array[int] = [0, 0, 0]
	var fighters := 0
	var cruisers := 0
	for ship in ships:
		var team := clampi(ship.team_id, 0, 2)
		by_team[team] += 1
		if ship is BattlecruiserShip:
			cruisers += 1
			_Assert.keep(not (ship.hp_max != CRUISER_HP), "%s cruiser hp_max=%d, expected %d" % [ship.name, ship.hp_max, CRUISER_HP], _failures)
		else:
			fighters += 1
			_Assert.keep(not (ship.hp_max != FIGHTER_HP), "%s fighter hp_max=%d, expected %d" % [ship.name, ship.hp_max, FIGHTER_HP], _failures)
		_Assert.keep(not (ship.heat_capacity < 400.0), "%s heat_capacity=%.0f, expected >= 400" % [ship.name, ship.heat_capacity], _failures)
	for team in 3:
		_Assert.keep(not (by_team[team] != 7), "team %d has %d ships, expected 7" % [team, by_team[team]], _failures)
	_Assert.keep(not (fighters != 15), "fighters=%d, expected 15" % fighters, _failures)
	_Assert.keep(not (cruisers != 6), "cruisers=%d, expected 6" % cruisers, _failures)
	var player := _root.get_node_or_null("Arena/PlayerShip")
	if player == null or not (player is Ship) or (player as Ship).team_id != 0:
		_failures.append("missing team-0 PlayerShip")
	elif not (player as Ship).use_player_pilot:
		_failures.append("PlayerShip is not player-piloted")
	var obstacles := root.get_tree().get_nodes_in_group("obstacle")
	_Assert.keep(not (obstacles.size() < 10), "obstacles=%d, expected >= 10" % obstacles.size(), _failures)
	var log_path := ProjectSettings.globalize_path("user://three_way_melee.log")
	if not FileAccess.file_exists("user://three_way_melee.log"):
		_failures.append("missing log file at %s" % log_path)
	else:
		var text := FileAccess.get_file_as_string("user://three_way_melee.log")
		_Assert.keep(text.contains("START"), "log missing START", _failures)
		_Assert.keep(text.contains("SPAWN"), "log missing SPAWN", _failures)
	_finish()


func _finish() -> void:
	if _failures.is_empty():
		print("three_way_melee_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("three_way_melee_check: " + line)
		quit(1)
