extends RefCounted

## 长跑流式记录：perf 10Hz / agg 1Hz / units 5s / buckets 15s。不在内存攒全量帧。

const _Registry := preload("res://scripts/test/marathon_unit_registry.gd")
const _Census := preload("res://scripts/ground/combat_census.gd")
const _Hooks := preload("res://scripts/showcase/combat_bench_hooks.gd")

const FLUSH_SEC := 30.0
const PERF_FRAME_INTERVAL := 6
const AGG_INTERVAL := 1.0
const UNIT_INTERVAL := 5.0
const BUCKET_SEC := 15.0

var registry = _Registry.new()
var enabled: bool = false

var _ground: Node = null
var _hooks: Node = null
var _fleet: Node = null
var _out_dir: String = ""
var _files: Dictionary = {}
var _frame_idx: int = 0
var _elapsed_s: float = 0.0
var _last_flush_s: float = 0.0
var _next_agg_s: float = 0.0
var _next_unit_s: float = 0.0
var _bucket_index: int = -1
var _bucket_frames: Array[float] = []
var _bucket_process: Array[float] = []
var _bucket_physics: Array[float] = []
var _bucket_draw: Array[float] = []
var _summary_frames: Array[float] = []
var _summary_process: Array[float] = []
var _summary_physics: Array[float] = []
var _line_counts: Dictionary = {}
var _over_16: int = 0
var _over_33: int = 0
var _max_frame_ms: float = 0.0
var _static_registered: bool = false


func begin(ground: Node, out_dir: String, cfg: Dictionary) -> void:
	if ground == null or out_dir.is_empty():
		return
	_ground = ground
	_out_dir = out_dir
	_hooks = _Hooks.host_of(ground)
	_fleet = ground.get_node_or_null("FleetSpawner")
	DirAccess.make_dir_recursive_absolute(_out_dir)
	registry.set_event_sink(_on_registry_event)
	_open_files()
	_write_text("config.json", JSON.stringify(cfg, "\t"))
	_connect_fleet()
	_configure_combat_log()
	enabled = true


func register_static_units() -> void:
	if _static_registered or _ground == null:
		return
	var arena := _ground.get_node_or_null("Arena")
	if arena == null:
		return
	for child in arena.get_children():
		if child is SpaceStation:
			_register_station(child as SpaceStation)
		elif child is Ship and not (child as Ship).is_dead:
			_register_live_ship(child as Ship)
	_static_registered = true


func tick_frame(frame_ms: float, process_ms: float, physics_ms: float, draw_calls: int) -> void:
	if not enabled:
		return
	_elapsed_s += frame_ms / 1000.0
	_frame_idx += 1
	_summary_frames.append(frame_ms)
	_summary_process.append(process_ms)
	_summary_physics.append(physics_ms)
	_max_frame_ms = maxf(_max_frame_ms, frame_ms)
	if frame_ms > 16.67:
		_over_16 += 1
	if frame_ms > 33.33:
		_over_33 += 1
	_bucket_frames.append(frame_ms)
	_bucket_process.append(process_ms)
	_bucket_physics.append(physics_ms)
	_bucket_draw.append(float(draw_calls))
	var bucket_i := int(floor(_elapsed_s / BUCKET_SEC))
	if bucket_i > _bucket_index:
		_close_bucket(_bucket_index)
		_bucket_index = bucket_i
		_bucket_frames.clear()
		_bucket_process.clear()
		_bucket_physics.clear()
		_bucket_draw.clear()
	if _frame_idx % PERF_FRAME_INTERVAL == 0:
		_write_line("perf_frames", "%.3f,%d,%.3f,%.3f,%.3f,%d" % [
			_elapsed_s, _frame_idx, frame_ms, process_ms, physics_ms, int(draw_calls)
		])
	if _elapsed_s >= _next_agg_s:
		_write_agg_row()
		_next_agg_s += AGG_INTERVAL
	if _elapsed_s >= _next_unit_s:
		register_static_units()
		_write_units_row()
		_next_unit_s += UNIT_INTERVAL
	if _elapsed_s - _last_flush_s >= FLUSH_SEC:
		_flush_all()
		_last_flush_s = _elapsed_s


func finish(wall_s: float) -> Dictionary:
	if not enabled:
		return {}
	register_static_units()
	_close_bucket(_bucket_index)
	_flush_all()
	for key in _files.keys():
		var file: FileAccess = _files[key]
		if file:
			file.close()
	_files.clear()
	enabled = false
	var count := _summary_frames.size()
	var mean_fps := float(count) / maxf(wall_s, 0.000001)
	return {
		"marathon": true,
		"wall_s": wall_s,
		"sample_count": count,
		"mean_fps": mean_fps,
		"avg_frame_ms": _average(_summary_frames),
		"p95_frame_ms": _percentile(_summary_frames, 0.95),
		"p99_frame_ms": _percentile(_summary_frames, 0.99),
		"max_frame_ms": _max_frame_ms,
		"over_16_67": _over_16,
		"over_33_33": _over_33,
		"avg_process_ms": _average(_summary_process),
		"avg_physics_ms": _average(_summary_physics),
		"line_counts": _line_counts.duplicate(true),
	}


func _open_files() -> void:
	_files["perf_frames"] = _open_csv("perf_frames.csv", "t_s,frame_idx,wall_ms,process_ms,physics_ms,draw_calls")
	_files["perf_agg"] = _open_csv("perf_agg.csv", "t_s,ships,fighters,cruisers,turrets,stations,kinetics,lasers,missiles,explosions,pool_live,objects,nodes,dead_ships,spawned_ships")
	_files["units"] = _open_csv("units.csv", "t_s,uid,kind,team,x,y,hp,hp_max,state,flags")
	_files["buckets"] = _open_csv("buckets.csv", "bucket_start_s,frames,mean_ms,p95_ms,max_ms,ships,projectiles,kinetics,lasers,missiles,explosions")
	_files["events"] = _open_csv("events.csv", "t_s,event,uid,kind,team,x,y,detail")
	_files["unit_registry"] = _open_csv("unit_registry.jsonl", "")
	_line_counts = {
		"perf_frames": 0,
		"perf_agg": 0,
		"units": 0,
		"buckets": 0,
		"events": 0,
		"unit_registry": 0,
	}


func _open_csv(name: String, header: String) -> FileAccess:
	var path := "%s/%s" % [_out_dir, name]
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("marathon_recorder: cannot open %s" % path)
		return null
	if not header.is_empty():
		file.store_line(header)
	return file


func _connect_fleet() -> void:
	if _fleet == null:
		return
	if _fleet.has_signal("ship_spawned") and not _fleet.ship_spawned.is_connected(_on_ship_spawned):
		_fleet.ship_spawned.connect(_on_ship_spawned)
	if _fleet.has_signal("unit_died") and not _fleet.unit_died.is_connected(_on_fleet_unit_died):
		_fleet.unit_died.connect(_on_fleet_unit_died)


func _configure_combat_log() -> void:
	var clog := _ground.get_node_or_null("CombatLog")
	if clog:
		clog.set("census_interval", 0.0)
		clog.set("hit_log_damage", 999999)


func _on_ship_spawned(ship: Ship, is_cruiser: bool, _is_wave: bool) -> void:
	if ship == null:
		return
	var kind := "cruiser" if is_cruiser else "fighter"
	var uid: String = registry.uid_of(ship)
	if uid.is_empty():
		uid = ship.name
		registry.assign_ship(ship, uid, kind, ship.team_id, _elapsed_s)
	_emit_event("spawn", uid, kind, ship.team_id, ship.global_position, {"replace": false})


func _on_fleet_unit_died(uid: String, team: int, kind: String, pos: Vector2, recipe: Dictionary) -> void:
	registry.mark_despawn(uid, _elapsed_s, pos)
	_emit_event("death", uid, kind, team, pos, {})
	var delay := 0.5
	if _fleet and "replace_delay_sec" in _fleet:
		delay = float(_fleet.replace_delay_sec)
	_emit_event("replace_scheduled", uid, kind, team, pos, {"delay_s": delay})


func _on_registry_event(event: String, uid: String, kind: String, team: int, pos: Vector2, detail: Dictionary) -> void:
	if event == "register":
		var row := {
			"uid": uid,
			"kind": kind,
			"team": team,
			"spawn_t": _elapsed_s,
			"extra": detail,
		}
		_write_line("unit_registry", JSON.stringify(row))


func _register_station(station: SpaceStation) -> void:
	var uid: String = registry.uid_of(station)
	if uid.is_empty():
		uid = station.name
		station.set_meta(_Registry.FLEET_UID, uid)
	registry.register(uid, "station", station.team_id, _elapsed_s, {"node_name": station.name})
	for child in station.get_children():
		if child is StationTurret:
			_register_turret(child as StationTurret, station)


func _register_turret(turret: StationTurret, station: SpaceStation) -> void:
	var uid: String = registry.uid_of(turret)
	if uid.is_empty():
		uid = "%s-%s" % [station.name, turret.name]
		turret.set_meta(_Registry.FLEET_UID, uid)
	registry.register(uid, "turret", turret.team_id, _elapsed_s, {"station": station.name})


func _register_live_ship(ship: Ship) -> void:
	if ship.is_dead:
		return
	var kind := "cruiser" if ship is BattlecruiserShip else "fighter"
	var uid: String = registry.uid_of(ship)
	if uid.is_empty():
		uid = ship.name
	registry.assign_ship(ship, uid, kind, ship.team_id, _elapsed_s)


func _write_agg_row() -> void:
	var snap: Dictionary = _Census.capture(_ground)
	if _hooks and _hooks.has_method("benchmark_snapshot"):
		var hook_snap: Dictionary = _hooks.call("benchmark_snapshot")
		for key in ["spawned_ships", "dead_ships", "wave_ships"]:
			if hook_snap.has(key):
				snap[key] = hook_snap[key]
	_write_line("perf_agg", "%.3f,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d" % [
		_elapsed_s,
		int(snap.get("fighters", 0)) + int(snap.get("cruisers", 0)),
		int(snap.get("fighters", 0)),
		int(snap.get("cruisers", 0)),
		int(snap.get("turrets", 0)),
		int(snap.get("stations", 0)),
		int(snap.get("kinetics", 0)),
		int(snap.get("lasers", 0)),
		int(snap.get("missiles", 0)),
		int(snap.get("explosions", 0)),
		int(snap.get("pool_live", 0)),
		int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		int(snap.get("dead_ships", 0)),
		int(snap.get("spawned_ships", 0)),
	])


func _write_units_row() -> void:
	var arena := _ground.get_node_or_null("Arena")
	if arena == null:
		return
	for child in arena.get_children():
		if child is Ship and not (child as Ship).is_dead:
			_write_ship_unit(child as Ship)
		elif child is SpaceStation:
			_write_station_unit(child as SpaceStation)
	for station in arena.get_children():
		if station is SpaceStation:
			for child in station.get_children():
				if child is StationTurret:
					_write_turret_unit(child as StationTurret)


func _write_ship_unit(ship: Ship) -> void:
	var uid: String = registry.uid_of(ship)
	if uid.is_empty():
		return
	var kind := "cruiser" if ship is BattlecruiserShip else "fighter"
	_write_line("units", "%.3f,%s,%s,%d,%.2f,%.2f,%d,%d,%s,%s" % [
		_elapsed_s, uid, kind, ship.team_id,
		ship.global_position.x, ship.global_position.y,
		ship.hp, ship.hp_max,
		_ship_state(ship), _ship_flags(ship),
	])


func _write_station_unit(station: SpaceStation) -> void:
	var uid: String = registry.uid_of(station)
	if uid.is_empty():
		return
	var state := "dead" if station.is_destroyed else "alive"
	_write_line("units", "%.3f,%s,station,%d,%.2f,%.2f,%d,%d,%s,%s" % [
		_elapsed_s, uid, station.team_id,
		station.global_position.x, station.global_position.y,
		station.hp, station.hp_max, state, _station_flags(station),
	])


func _write_turret_unit(turret: StationTurret) -> void:
	var uid: String = registry.uid_of(turret)
	if uid.is_empty():
		return
	var state := "wreck" if turret.is_destroyed else "active"
	_write_line("units", "%.3f,%s,turret,%d,%.2f,%.2f,%d,%d,%s,%s" % [
		_elapsed_s, uid, turret.team_id,
		turret.global_position.x, turret.global_position.y,
		turret.hp, turret.hp_max, state, _turret_flags(turret),
	])


func _close_bucket(index: int) -> void:
	if index < 0 or _bucket_frames.is_empty():
		return
	var snap: Dictionary = {}
	if _hooks and _hooks.has_method("benchmark_snapshot"):
		snap = _hooks.call("benchmark_snapshot")
	var max_ms := 0.0
	for ms in _bucket_frames:
		max_ms = maxf(max_ms, ms)
	_write_line("buckets", "%d,%d,%.3f,%.3f,%.3f,%d,%d,%d,%d,%d,%d" % [
		int(index * BUCKET_SEC),
		_bucket_frames.size(),
		_average(_bucket_frames),
		_percentile(_bucket_frames, 0.95),
		max_ms,
		int(snap.get("ships", 0)),
		int(snap.get("projectiles", 0)),
		int(snap.get("kinetics", 0)),
		int(snap.get("lasers", 0)),
		int(snap.get("missiles", 0)),
		int(snap.get("explosions", 0)),
	])


func _emit_event(event: String, uid: String, kind: String, team: int, pos: Vector2, detail: Dictionary) -> void:
	_write_line("events", "%.3f,%s,%s,%s,%d,%.2f,%.2f,%s" % [
		_elapsed_s, event, uid, kind, team, pos.x, pos.y, JSON.stringify(detail),
	])


func _ship_state(ship: Ship) -> String:
	var pilot := ship.get_node_or_null("Pilot")
	if pilot != null and pilot.has_method("current_mode_name"):
		return String(pilot.call("current_mode_name"))
	return "IDLE"


func _ship_flags(ship: Ship) -> String:
	var parts: PackedStringArray = []
	if ship.overheat_disabled:
		parts.append("overheat_off")
	if ship.infinite_ammo:
		parts.append("inf_ammo")
	if ship.invincible:
		parts.append("inv")
	return "+".join(parts)


func _station_flags(station: SpaceStation) -> String:
	var parts: PackedStringArray = []
	if station.invincible:
		parts.append("inv")
	if station.turret_infinite_ammo:
		parts.append("inf_ammo")
	if station.turret_invincible:
		parts.append("turret_inv")
	return "+".join(parts)


func _turret_flags(turret: StationTurret) -> String:
	var parts: PackedStringArray = []
	if turret.infinite_ammo:
		parts.append("inf_ammo")
	if turret.invincible:
		parts.append("inv")
	return "+".join(parts)


func _write_line(name: String, line: String) -> void:
	var file: FileAccess = _files.get(name)
	if file == null:
		return
	file.store_line(line)
	_line_counts[name] = int(_line_counts.get(name, 0)) + 1


func _write_text(name: String, text: String) -> void:
	var path := "%s/%s" % [_out_dir, name]
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string(text)


func _flush_all() -> void:
	for key in _files.keys():
		var file: FileAccess = _files[key]
		if file:
			file.flush()


func _average(samples: Array[float]) -> float:
	if samples.is_empty():
		return 0.0
	var total := 0.0
	for sample in samples:
		total += sample
	return total / float(samples.size())


func _percentile(samples: Array[float], p: float) -> float:
	if samples.is_empty():
		return 0.0
	var sorted := samples.duplicate()
	sorted.sort()
	var index := clampi(int(floor(float(sorted.size() - 1) * p)), 0, sorted.size() - 1)
	return sorted[index]
