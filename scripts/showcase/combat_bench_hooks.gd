extends Node

## 正式压测钩子：隔离层、缩放单位、snapshot。挂到任意 Ground 下。

const TURRET_SCENE: PackedScene = preload("res://scene/entity/building/station_turret.tscn")
const AGGRESSIVE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const _Census := preload("res://scripts/ground/combat_census.gd")
const BLOCK_FIRE := &"bench_block_fire"

@export var arena_path: NodePath = NodePath("../Arena")
@export var fleet_path: NodePath = NodePath("../FleetSpawner")
@export var combat_log_path: NodePath = NodePath("../CombatLog")
@export var background_path: NodePath = NodePath("../BackgroundLayer/SpaceBackground")
@export var celestial_path: NodePath = NodePath("../CelestialLayer")
@export var player_hud_path: NodePath = NodePath("../PlayerHud")
@export var census_hud_path: NodePath = NodePath("../CombatCensusHud")
@export var turret_scene: PackedScene = TURRET_SCENE
@export var extra_npc_profile: NpcProfile = AGGRESSIVE

var isolate_applied: Dictionary = {}
var extra_npcs: int = 0
var _started_usec: int = 0


func _ready() -> void:
	_started_usec = Time.get_ticks_usec()


func _exit_tree() -> void:
	Weapon.block_laser_and_melee = false


static func host_of(root: Node) -> Node:
	if root == null:
		return null
	var child := root.get_node_or_null("CombatBenchHooks")
	if child != null:
		return child
	if root.has_method("configure_benchmark"):
		return root
	return root


func configure_benchmark(opts: Dictionary) -> void:
	var roster = _roster()
	var roster_opts: Dictionary = opts.get("combat_roster", {})
	if opts.has("log_path"):
		var clog := _combat_log()
		if clog and clog.has_method("reopen"):
			clog.call("reopen", String(opts["log_path"]))
	var isolate: Dictionary = opts.get("isolate", {})
	isolate_applied = isolate.duplicate(true)
	if isolate.has("background"):
		_apply_isolate(_node(background_path), String(isolate["background"]))
	if isolate.has("celestial"):
		_apply_isolate(_node(celestial_path), String(isolate["celestial"]))
	if isolate.has("portal"):
		for station in _all_stations():
			_apply_isolate(station.get_node_or_null("Portal"), String(isolate["portal"]))
	if isolate.has("hud"):
		_apply_isolate(_node(player_hud_path), String(isolate["hud"]))
		_apply_isolate(_node(census_hud_path), String(isolate["hud"]))
	if isolate.has("stations"):
		for station in _all_stations():
			_apply_isolate(station, String(isolate["stations"]))
	if isolate.has("npcs"):
		var npc_mode := String(isolate["npcs"])
		var fleet := _fleet_node()
		if npc_mode == "stop_script" and fleet and "reinforcing" in fleet:
			fleet.reinforcing = false
		var arena := _arena()
		if arena:
			for child in arena.get_children():
				if child is Ship:
					_apply_isolate(child, npc_mode)
	if isolate.has("turrets"):
		for turret in _station_turrets():
			_apply_isolate(turret, String(isolate["turrets"]))
	if isolate.has("weapons"):
		_apply_weapon_isolate(String(isolate["weapons"]))
	if opts.has("turret_count"):
		_scale_turrets(int(opts["turret_count"]))
	if opts.has("npc_count"):
		_scale_npcs(int(opts["npc_count"]))
	if opts.has("reinforcement_mode"):
		_apply_reinforcement_mode(String(opts["reinforcement_mode"]))


func benchmark_snapshot(include_activity: bool = true) -> Dictionary:
	var activity := {"attack": 0, "idle": 0, "flee": 0, "return": 0, "guard": 0, "travel": 0, "outside": 0}
	var radii := PackedFloat32Array()
	var ships_visible := 0
	var ships_processing := 0
	var ships_colliding := 0
	var ships_can_fire := 0
	var arena := _arena()
	if arena:
		for child in arena.get_children():
			if not (child is Ship) or (child as Ship).is_dead:
				continue
			var ship := child as Ship
			if include_activity and ship.process_mode != Node.PROCESS_MODE_DISABLED:
				var radius := ship.global_position.length()
				radii.append(radius)
				if ship.npc_profile and ship.npc_profile.arena_radii.z > 0 and radius > ship.npc_profile.arena_radii.z:
					activity.outside += 1
				var pilot := ship.get_node_or_null("Pilot") as NpcPilot
				if pilot and pilot.active_decision_backend() == "native":
					activity[pilot.current_mode_name().to_lower()] += 1
			if ship.visible:
				ships_visible += 1
			if ship.process_mode != Node.PROCESS_MODE_DISABLED:
				ships_processing += 1
			if ship.collision_layer != 0 or ship.collision_mask != 0:
				ships_colliding += 1
			if not bool(ship.get_meta(BLOCK_FIRE, false)):
				ships_can_fire += 1
	var active_turrets := 0
	var turrets_physics := 0
	var turrets_can_fire := 0
	for turret in _station_turrets():
		if turret.is_destroyed:
			continue
		if turret.process_mode != Node.PROCESS_MODE_DISABLED:
			active_turrets += 1
		if turret.is_physics_processing():
			turrets_physics += 1
		if not bool(turret.get_meta(BLOCK_FIRE, false)):
			turrets_can_fire += 1
	var field: Dictionary = _Census.capture(self)
	var projectiles := int(field.get("pool_live", 0))
	if projectiles <= 0:
		projectiles = int(field.get("kinetics", 0))
	var roster_snapshot: Dictionary = {}
	var roster = _roster()
	if roster != null and roster.has_method("get_query_stats"):
		roster_snapshot = roster.get_query_stats()
	var clog := _combat_log()
	var fleet := _fleet_node()
	var snapshot := {
		"elapsed_s": _elapsed(),
		"ships": ships_processing,
		"ships_visible": ships_visible,
		"ships_processing": ships_processing,
		"ships_colliding": ships_colliding,
		"ships_can_fire": ships_can_fire,
		"turrets": active_turrets,
		"turrets_physics": turrets_physics,
		"turrets_can_fire": turrets_can_fire,
		"stations": _all_stations().size(),
		"spawned_ships": int(fleet.spawned_ships) if fleet and "spawned_ships" in fleet else 0,
		"dead_ships": int(clog.dead_ships) if clog and "dead_ships" in clog else 0,
		"wave_ships": int(fleet.wave_ships) if fleet and "wave_ships" in fleet else 0,
		"restores": int(clog.restore_count) if clog and "restore_count" in clog else 0,
		"projectiles": projectiles,
		"kinetics": int(field.get("kinetics", 0)),
		"lasers": int(field.get("lasers", 0)),
		"missiles": int(field.get("missiles", 0)),
		"explosions": int(field.get("explosions", 0)),
		"pool_idle": int(field.get("pool_idle", 0)),
		"pool_live": int(field.get("pool_live", 0)),
		"roster": roster_snapshot,
		"isolate": isolate_applied,
		"reinforcing": bool(fleet.reinforcing) if fleet and "reinforcing" in fleet else false,
		"reinforcement_mode": _reinforcement_mode_token(fleet),
	}
	if include_activity:
		radii.sort()
		activity.radius_p95 = radii[ceili(0.95 * radii.size()) - 1] if not radii.is_empty() else 0.0
		activity.radius_max = radii[-1] if not radii.is_empty() else 0.0
		snapshot.merge(activity)
	return snapshot


func _apply_isolate(node: Node, mode: String) -> void:
	if node == null:
		return
	match mode:
		"hide":
			_set_node_visible(node, false)
		"stop_script":
			node.process_mode = Node.PROCESS_MODE_DISABLED
			_set_node_visible(node, false)
		"stop_physics":
			node.set_physics_process(false)
			for child in node.get_children():
				child.set_physics_process(false)
		"stop_collision":
			_set_collision_enabled(node, false)
		"stop_fire":
			node.set_meta(BLOCK_FIRE, true)
		_:
			push_warning("combat_bench_hooks: unknown isolate mode %s" % mode)


func _apply_weapon_isolate(mode: String) -> void:
	match mode:
		"projectiles_only":
			Weapon.block_laser_and_melee = true
			_stop_active_beams()
		_:
			push_warning("combat_bench_hooks: unknown weapon isolate %s" % mode)


func _stop_active_beams() -> void:
	var arena := _arena()
	if arena:
		for child in arena.get_children():
			if child is Ship:
				_stop_ship_beams(child as Ship)
	for turret in _station_turrets():
		if turret.has_method("_stop_laser_weapons"):
			turret.call("_stop_laser_weapons")


func _stop_ship_beams(ship: Ship) -> void:
	for slot in ship.weapon_slots:
		if slot == null or not is_instance_valid(slot.weapon):
			continue
		if slot.weapon is LaserWeapon:
			(slot.weapon as LaserWeapon).stop_casting()


func _set_node_visible(node: Node, on: bool) -> void:
	if node is CanvasItem:
		(node as CanvasItem).visible = on
	elif node is CanvasLayer:
		(node as CanvasLayer).visible = on


func _set_collision_enabled(node: Node, on: bool) -> void:
	if node is CollisionObject2D:
		var body := node as CollisionObject2D
		if on:
			return
		body.collision_layer = 0
		body.collision_mask = 0
		if body is Area2D:
			(body as Area2D).monitoring = false
			(body as Area2D).monitorable = false
	for child in node.get_children():
		_set_collision_enabled(child, on)


func _scale_turrets(count: int) -> void:
	var turrets := _station_turrets()
	if count <= 0:
		for turret in turrets:
			turret.process_mode = Node.PROCESS_MODE_DISABLED
			turret.visible = false
			turret.set_physics_process(false)
		return
	for i in turrets.size():
		var on := i < count
		turrets[i].visible = on
		turrets[i].process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
		turrets[i].set_physics_process(on)
	var stations := _all_stations()
	var station := stations[0] if not stations.is_empty() else null
	if station == null or turret_scene == null:
		return
	var extra := count - turrets.size()
	for i in extra:
		var clone := turret_scene.instantiate() as StationTurret
		if clone == null:
			continue
		var angle := TAU * float(i) / float(maxi(extra, 1))
		clone.position = Vector2.from_angle(angle) * (280.0 + float(i % 6) * 18.0)
		clone.scale = Vector2(0.5, 0.5)
		clone.name = "BenchTurret%d" % i
		station.add_child(clone)


func _scale_npcs(count: int) -> void:
	var npcs: Array[Ship] = []
	var arena := _arena()
	if arena:
		for child in arena.get_children():
			if child is Ship:
				npcs.append(child as Ship)
	var fleet := _fleet_node()
	if count <= 0:
		if fleet and "reinforcing" in fleet:
			fleet.reinforcing = false
		_set_npc_process(false)
		return
	for i in npcs.size():
		var on := i < count
		npcs[i].visible = on
		npcs[i].process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
	var extra := count - npcs.size()
	var teams := 3
	if fleet and "team_count" in fleet:
		teams = maxi(int(fleet.team_count), 1)
	for i in extra:
		var team := i % teams
		var pos := Vector2(420 + (i % 8) * 70, -200 + (i / 8) * 80)
		if fleet and fleet.has_method("spawn_ship"):
			fleet.call("spawn_ship", "BenchNpc%d" % i, team, extra_npc_profile, pos, NodePath(), false, false)
		extra_npcs += 1


func _set_npc_process(on: bool) -> void:
	var arena := _arena()
	if arena == null:
		return
	for child in arena.get_children():
		if child is Ship:
			child.process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
			(child as CanvasItem).visible = on


func _elapsed() -> float:
	var clog := _combat_log()
	if clog and clog.has_method("elapsed"):
		return float(clog.call("elapsed"))
	return float(Time.get_ticks_usec() - _started_usec) / 1_000_000.0


func _ground() -> Node:
	return get_parent()


func _roster():
	var ground := _ground()
	if ground and "combat_roster" in ground:
		return ground.combat_roster
	return null


func _arena() -> Node:
	return _node(arena_path)


func _fleet_node() -> Node:
	return _node(fleet_path)


func _combat_log() -> Node:
	return _node(combat_log_path)


func _node(path: NodePath) -> Node:
	if path.is_empty():
		return null
	return get_node_or_null(path)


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


func _station_turrets() -> Array[StationTurret]:
	var list: Array[StationTurret] = []
	for station in _all_stations():
		list.append_array(_station_turrets_of(station))
	return list


func _apply_reinforcement_mode(token: String) -> void:
	var fleet := _fleet_node()
	if fleet == null or not ("reinforcement_mode" in fleet):
		return
	match token:
		"replace":
			fleet.reinforcement_mode = FleetSpawner.ReinforcementMode.REPLACE
		"waves":
			fleet.reinforcement_mode = FleetSpawner.ReinforcementMode.WAVES
		_:
			push_warning("CombatBenchHooks: unknown reinforcement_mode %s" % token)


func _reinforcement_mode_token(fleet: Node) -> String:
	if fleet == null or not ("reinforcement_mode" in fleet):
		return "waves"
	if int(fleet.reinforcement_mode) == FleetSpawner.ReinforcementMode.REPLACE:
		return "replace"
	return "waves"
