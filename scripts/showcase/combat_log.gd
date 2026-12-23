extends Node

## 战场文件日志：生成/命中/阵亡/站体恢复、定时普查。挂到任意 Ground 下即可。

@export var log_path: String = "user://combat.log"
@export var log_tag: String = "combat"
@export var team_names: PackedStringArray = ["T0-blue", "T1-red", "T2-green"]
@export var census_interval: float = 5.0
@export var status_interval: float = 0.35
@export var hit_log_damage: int = 80
@export var hit_quiet: float = 0.3
@export var hp_band: int = 20
@export var status_header: String = ""
@export var arena_path: NodePath = NodePath("../Arena")
@export var fleet_path: NodePath = NodePath("../FleetSpawner")
@export var census_hud_path: NodePath = NodePath("../CombatCensusHud")
## 控制台回显；压测时应关掉，避免 HIT 刷屏拖慢 CLI
@export var echo_to_console: bool = true
## 每行立刻 flush；压测时应关掉，结束时再刷盘
@export var flush_each_line: bool = true
## 只记录配置、周期统计和退出摘要，跳过逐舰命中监听。
@export var summary_only: bool = false

var dead_ships: int = 0
var restore_count: int = 0
var spawned_stations: int = 0
var resolved_path: String = ""

var _log_file: FileAccess
var _started_usec: int = 0
var _census_acc: float = 0.0
var _last_census_dead := 0
var _status_acc: float = 0.0
var _last_status := ""
var _last_hp: Dictionary = {}
var _last_band: Dictionary = {}
var _last_hit_log_at: Dictionary = {}
var _spawned_at: Dictionary = {}
var _watched_stations: Dictionary = {}


func _ready() -> void:
	_started_usec = Time.get_ticks_usec()
	open_log()
	_connect_fleet()
	_watch_existing()
	set_process(census_interval > 0.0 or status_interval > 0.0)


func _process(delta: float) -> void:
	if census_interval > 0.0:
		_census_acc += delta
		if _census_acc >= census_interval:
			_census_acc = 0.0
			log_census("TICK")
	if status_interval > 0.0:
		_status_acc += delta
		if _status_acc >= status_interval:
			_status_acc = 0.0
			refresh_status()


func _exit_tree() -> void:
	if _log_file:
		write("EXIT ships_spawned=%d wave_ships=%d dead=%d restores=%d" % [
			spawned_count(), wave_count(), dead_ships, restore_count
		])
		close_log()


static func of(root: Node) -> Node:
	if root == null:
		return null
	return root.get_node_or_null("CombatLog")


func elapsed() -> float:
	return float(Time.get_ticks_usec() - _started_usec) / 1_000_000.0


func spawned_count() -> int:
	var fleet := _fleet_node()
	if fleet and "spawned_ships" in fleet:
		return int(fleet.spawned_ships)
	return 0


func wave_count() -> int:
	var fleet := _fleet_node()
	if fleet and "wave_ships" in fleet:
		return int(fleet.wave_ships)
	return 0


func wave_of(team: int) -> int:
	var fleet := _fleet_node()
	if fleet == null or not ("wave_index" in fleet):
		return 0
	var waves: Array = fleet.wave_index
	if team < 0 or team >= waves.size():
		return 0
	return int(waves[team])


func open_log() -> void:
	var abs_path := log_path
	if log_path.begins_with("user://") or log_path.begins_with("res://"):
		abs_path = ProjectSettings.globalize_path(log_path)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	_log_file = FileAccess.open(abs_path, FileAccess.WRITE)
	if _log_file == null:
		var fallback := "res://.godot/combat.log"
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.godot"))
		_log_file = FileAccess.open(fallback, FileAccess.WRITE)
		abs_path = ProjectSettings.globalize_path(fallback)
	if _log_file == null:
		push_error("combat_log: cannot write log (%s)" % FileAccess.get_open_error())
		print("[%s] log file unavailable" % log_tag)
		resolved_path = ""
		return
	resolved_path = abs_path
	print("[%s] log file: %s" % [log_tag, abs_path])


func reopen(path: String) -> void:
	close_log()
	log_path = path
	open_log()


func close_log() -> void:
	if _log_file:
		_log_file.flush()
		_log_file.close()
		_log_file = null


func write(msg: String, to_console: bool = true, flush_now: bool = true) -> void:
	var line := "[%s t=%.1f] %s" % [log_tag, elapsed(), msg]
	if to_console and echo_to_console:
		print(line)
	if _log_file:
		_log_file.store_line(line)
		if flush_now and flush_each_line:
			_log_file.flush()


func watch_ship(ship: Ship) -> void:
	if ship == null:
		return
	var id := ship.get_instance_id()
	if _spawned_at.has(id):
		return
	_last_hp[id] = ship.hp
	_last_band[id] = _hp_band(ship)
	_spawned_at[id] = elapsed()
	if not summary_only and not ship.took_hit.is_connected(_on_ship_hit):
		ship.took_hit.connect(_on_ship_hit.bind(ship))
	if not ship.tree_exiting.is_connected(_on_ship_exiting):
		ship.tree_exiting.connect(_on_ship_exiting.bind(ship))


func watch_station(station: SpaceStation) -> void:
	if station == null:
		return
	var id := station.get_instance_id()
	if _watched_stations.has(id):
		return
	_watched_stations[id] = true
	spawned_stations += 1
	if not station.destroyed.is_connected(_on_station_destroyed):
		station.destroyed.connect(_on_station_destroyed.bind(station))
	if not station.restored.is_connected(_on_station_restored):
		station.restored.connect(_on_station_restored.bind(station))
	if summary_only:
		return
	write("STATION  %s  team=%d hp=%d/%d pos=(%.0f,%.0f) turrets=%d" % [
		station.name, station.team_id, station.hp, station.hp_max,
		station.position.x, station.position.y, _turret_count(station)
	])


func log_census(tag: String) -> void:
	var n := _team_count()
	var alive: Array[int] = []
	var hp_sum: Array[int] = []
	var hp_max_sum: Array[int] = []
	alive.resize(n)
	hp_sum.resize(n)
	hp_max_sum.resize(n)
	var arena := _arena()
	if arena:
		for node in arena.get_children():
			if not (node is Ship) or (node as Ship).is_dead:
				continue
			var ship := node as Ship
			var team := clampi(ship.team_id, 0, n - 1)
			alive[team] += 1
			hp_sum[team] += ship.hp
			hp_max_sum[team] += ship.hp_max
	var parts: PackedStringArray = []
	for team in n:
		parts.append("%s ships=%d hp=%d/%d" % [
			_team_label(team), alive[team], hp_sum[team], hp_max_sum[team]
		])
	if summary_only:
		var line := "%s fps=%d alive=%s spawned=%d dead=%d" % [
			tag, Engine.get_frames_per_second(), str(alive), spawned_count(), dead_ships
		]
		var hooks := get_node_or_null("../CombatBenchHooks")
		if hooks:
			var snap: Dictionary = hooks.call("benchmark_snapshot")
			for key in ["attack", "idle", "flee", "return", "guard", "travel", "outside", "projectiles"]:
				line += " %s=%d" % [key, snap[key]]
			line += " radius_p95=%.1f radius_max=%.1f" % [snap.radius_p95, snap.radius_max]
		write(line + " dead_delta=%d" % (dead_ships - _last_census_dead), false)
		_last_census_dead = dead_ships
		return
	var station_bits: PackedStringArray = []
	for station in _all_stations():
		var live_turrets := 0
		for turret in _station_turrets_of(station):
			if not turret.is_destroyed:
				live_turrets += 1
		station_bits.append("%s hp=%d/%d t=%d/%d%s" % [
			station.name,
			station.hp,
			station.hp_max,
			live_turrets,
			_turret_count(station),
			" DEAD" if station.is_destroyed else "",
		])
	write("%s  %s  spawned=%d dead=%d waves=%s  |  %s" % [
		tag,
		"  ".join(parts),
		spawned_count(),
		dead_ships,
		_wave_bits(n),
		"  ".join(station_bits),
	])


func refresh_status() -> void:
	var n := _team_count()
	var team_alive: Array[int] = []
	var team_hp: Array[int] = []
	var team_hp_max: Array[int] = []
	team_alive.resize(n)
	team_hp.resize(n)
	team_hp_max.resize(n)
	var arena := _arena()
	if arena:
		for node in arena.get_children():
			if not (node is Ship) or (node as Ship).is_dead:
				continue
			var ship := node as Ship
			var team := clampi(ship.team_id, 0, n - 1)
			team_alive[team] += 1
			team_hp[team] += ship.hp
			team_hp_max[team] += ship.hp_max
	var lines: PackedStringArray = []
	if status_header.is_empty():
		lines.append("t=%.1f" % elapsed())
	else:
		lines.append("%s  t=%.1f" % [status_header, elapsed()])
	for team in n:
		lines.append("%s  舰 %d  hp %d/%d  波次 %d" % [
			_team_label(team), team_alive[team], team_hp[team], team_hp_max[team], wave_of(team)
		])
	lines.append("累计生成 %d  阵亡 %d  站恢复 %d  日志 %s" % [
		spawned_count(), dead_ships, restore_count, log_path
	])
	var text := "\n".join(lines)
	if text == _last_status:
		return
	_last_status = text
	var hud := _census_hud()
	if hud and hud.has_method("set_extra_text"):
		hud.call("set_extra_text", text)


func _connect_fleet() -> void:
	var fleet := _fleet_node()
	if fleet == null:
		return
	if fleet.has_signal("ship_spawned") and not fleet.ship_spawned.is_connected(_on_fleet_ship_spawned):
		fleet.ship_spawned.connect(_on_fleet_ship_spawned)
	if fleet.has_signal("wave_spawned") and not fleet.wave_spawned.is_connected(_on_fleet_wave_spawned):
		fleet.wave_spawned.connect(_on_fleet_wave_spawned)


func _watch_existing() -> void:
	var arena := _arena()
	if arena == null:
		return
	for child in arena.get_children():
		if child is Ship:
			watch_ship(child as Ship)
		elif child is SpaceStation:
			watch_station(child as SpaceStation)


func _on_fleet_ship_spawned(ship: Ship, is_cruiser: bool, _is_wave: bool) -> void:
	if ship == null:
		return
	watch_ship(ship)
	if summary_only:
		return
	write("SPAWN  %s  team=%d hp=%d/%d pos=(%.0f,%.0f)%s" % [
		ship.name, ship.team_id, ship.hp, ship.hp_max, ship.position.x, ship.position.y,
		"  CRUISER" if is_cruiser else ""
	])


func _on_fleet_wave_spawned(team: int, wave_i: int, count: int) -> void:
	write("WAVE  %s  n=%d  #%d" % [_team_label(team), count, wave_i])


func _on_ship_hit(ship: Ship) -> void:
	if not is_instance_valid(ship):
		return
	var id := ship.get_instance_id()
	var prev: int = int(_last_hp.get(id, ship.hp_max))
	var dmg := prev - ship.hp
	_last_hp[id] = ship.hp
	var band := _hp_band(ship)
	var prev_band: int = int(_last_band.get(id, 99))
	_last_band[id] = band
	var lethal := ship.hp <= 0
	if not lethal and band == prev_band:
		if dmg < hit_log_damage:
			return
		var last_at := float(_last_hit_log_at.get(id, -999.0))
		if (elapsed() - last_at) < hit_quiet:
			return
	_last_hit_log_at[id] = elapsed()
	write("HIT   %s  %d/%d  (-%d)  %d%%" % [
		ship.name, ship.hp, ship.hp_max, dmg, _hp_pct(ship)
	], false, false)


func _on_ship_exiting(ship: Ship) -> void:
	if ship == null:
		return
	var id := ship.get_instance_id()
	if ship.is_dead or ship.hp <= 0:
		dead_ships += 1
	if not summary_only and (ship.is_dead or ship.hp <= 0):
		var lived := elapsed() - float(_spawned_at.get(id, 0.0))
		write("DEAD  %s  team=%d  hp=%d/%d  lived=%.1fs  dead_total=%d" % [
			ship.name, ship.team_id, ship.hp, ship.hp_max, lived, dead_ships
		], true, true)
	_last_hp.erase(id)
	_last_band.erase(id)
	_last_hit_log_at.erase(id)
	_spawned_at.erase(id)


func _on_station_destroyed(station: SpaceStation) -> void:
	write("DOWN  %s  team=%d  station wrecked" % [station.name, station.team_id], true, true)


func _on_station_restored(
		hp_before: int,
		was_dead: bool,
		turrets_revived: int,
		station: SpaceStation
	) -> void:
	restore_count += 1
	if summary_only:
		return
	write("RESTORE  %s  team=%d  hp %d->%d/%d  was_dead=%s  turrets_revived=%d/%d" % [
		station.name,
		station.team_id,
		hp_before,
		station.hp,
		station.hp_max,
		str(was_dead),
		turrets_revived,
		_turret_count(station),
	])


func _arena() -> Node:
	if arena_path.is_empty():
		return null
	return get_node_or_null(arena_path)


func _fleet_node() -> Node:
	if fleet_path.is_empty():
		return null
	return get_node_or_null(fleet_path)


func _census_hud() -> Node:
	if census_hud_path.is_empty():
		return null
	return get_node_or_null(census_hud_path)


func _team_count() -> int:
	var fleet := _fleet_node()
	if fleet and "team_count" in fleet:
		return maxi(int(fleet.team_count), 1)
	return maxi(team_names.size(), 1)


func _team_label(team: int) -> String:
	if team >= 0 and team < team_names.size():
		return team_names[team]
	return "T%s" % team


func _wave_bits(n: int) -> String:
	var bits: PackedStringArray = []
	for team in n:
		bits.append(str(wave_of(team)))
	return "/".join(bits)


func _all_stations() -> Array[SpaceStation]:
	var list: Array[SpaceStation] = []
	var arena := _arena()
	if arena == null:
		return list
	for child in arena.get_children():
		if child is SpaceStation:
			list.append(child as SpaceStation)
	return list


func _station_turrets_of(station: Node) -> Array[StationTurret]:
	var list: Array[StationTurret] = []
	if station == null:
		return list
	for child in station.get_children():
		if child is StationTurret:
			list.append(child as StationTurret)
	return list


func _turret_count(station: Node) -> int:
	return _station_turrets_of(station).size()


func _hp_band(ship: Ship) -> int:
	if ship.hp_max <= 0:
		return 0
	return int(ceil(100.0 * float(maxi(ship.hp, 0)) / float(ship.hp_max) / float(hp_band)))


func _hp_pct(ship: Ship) -> int:
	if ship.hp_max <= 0:
		return 0
	return int(100.0 * float(ship.hp) / float(ship.hp_max))
