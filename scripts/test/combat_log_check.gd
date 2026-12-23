extends SceneTree

## Headless：CombatLog 不依赖 Showcase，能写文件、记命中/阵亡/站恢复。

const _Assert := preload("res://scripts/test/check_assert.gd")

const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const STATION_SCENE := preload("res://scene/entity/building/space_station.tscn")
const _Log := preload("res://scripts/showcase/combat_log.gd")
const HUD_SCENE := preload("res://scene/ui/hud/combat_census_hud.tscn")

const LOG_PATH := "user://combat_log_check.log"

var _failures: PackedStringArray = []


func _initialize() -> void:
	var abs_path := ProjectSettings.globalize_path(LOG_PATH)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	if FileAccess.file_exists(abs_path):
		DirAccess.remove_absolute(abs_path)
	var host := Node2D.new()
	host.name = "LogHost"
	var arena := Node2D.new()
	arena.name = "Arena"
	var clog = _Log.new()
	clog.name = "CombatLog"
	clog.log_path = LOG_PATH
	clog.log_tag = "check"
	clog.arena_path = NodePath("../Arena")
	clog.fleet_path = NodePath()
	clog.census_hud_path = NodePath("../CombatCensusHud")
	clog.census_interval = 0.0
	clog.status_interval = 0.0
	clog.status_header = "log-check"
	clog.hit_log_damage = 10
	clog.hit_quiet = 0.0
	root.add_child(host)
	host.add_child(arena)
	host.add_child(clog)
	process_frame.connect(_after_ready.bind(host, arena, clog), CONNECT_ONE_SHOT)


func _after_ready(host: Node2D, arena: Node2D, clog) -> void:
	_failures.append_array(_check_log(host, arena, clog))
	clog.free()
	host.free()
	_finish()


func _check_log(host: Node2D, arena: Node2D, clog) -> PackedStringArray:
	var failures: PackedStringArray = []
	if String(clog.resolved_path).is_empty():
		failures.append("CombatLog did not open a file")
		return failures
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = "LogFighter"
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	arena.add_child(ship)
	clog.watch_ship(ship)
	var before := ship.hp
	ship.hp = maxi(before - 90, 1)
	ship.took_hit.emit()
	var station := STATION_SCENE.instantiate() as SpaceStation
	station.name = "LogStation"
	station.process_mode = Node.PROCESS_MODE_DISABLED
	arena.add_child(station)
	clog.watch_station(station)
	_Assert.keep(not (int(clog.spawned_stations) != 1), "watch_station should count 1, got %s" % clog.spawned_stations, failures)
	station.destroyed.emit()
	station.restored.emit(40, true, 2)
	_Assert.keep(not (int(clog.restore_count) != 1), "restore_count should be 1, got %s" % clog.restore_count, failures)
	ship.hp = 0
	ship.is_dead = true
	ship.free()
	_Assert.keep(not (int(clog.dead_ships) != 1), "dead_ships should be 1, got %s" % clog.dead_ships, failures)
	var hud := HUD_SCENE.instantiate()
	hud.name = "CombatCensusHud"
	host.add_child(hud)
	clog.refresh_status()
	if hud.extra_label == null or not "log-check" in String(hud.extra_label.text):
		failures.append("status extra text missing, got %s" % [
			hud.extra_label.text if hud.extra_label else "null"
		])
	hud.free()
	station.free()
	clog.close_log()
	var text := FileAccess.get_file_as_string(clog.resolved_path)
	for token in ["STATION", "HIT", "DEAD", "DOWN", "RESTORE"]:
		_Assert.keep(token in text, "log missing %s, got: %s" % [token, text], failures)
	return failures


func _finish() -> void:
	if _failures.is_empty():
		print("combat_log_check: OK")
		quit(0)
	else:
		for line in _failures:
			push_error("combat_log_check: " + line)
		quit(1)
