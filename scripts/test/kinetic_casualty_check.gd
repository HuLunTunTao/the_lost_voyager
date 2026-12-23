extends SceneTree

## Headless：projectiles_only 混战约 25s，确认舰/站/炮塔 HP 下降或出现阵亡。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Config := preload("res://scripts/test/space_showcase_bench_config.gd")
const _Rng := preload("res://scripts/debug/sim_rng.gd")
const _Hooks := preload("res://scripts/showcase/combat_bench_hooks.gd")


func _initialize() -> void:
	_Rng.lock_to(1)
	seed(1)
	var packed := load(_Config.SHOWCASE_SCENE) as PackedScene
	if packed == null:
		push_error("kinetic_casualty_check: missing showcase scene")
		quit(1)
		return
	var ground: Node = packed.instantiate()
	root.add_child(ground)
	current_scene = ground
	process_frame.connect(_after_ready.bind(ground), CONNECT_ONE_SHOT)


func _after_ready(ground: Node) -> void:
	await physics_frame
	await process_frame
	var hooks := _Hooks.host_of(ground)
	if hooks and hooks.has_method("configure_benchmark"):
		hooks.call("configure_benchmark", {"isolate": {"weapons": "projectiles_only"}})
	await process_frame
	var start := _totals(ground)
	print("kinetic_casualty_check start=%s" % JSON.stringify(start))
	var started := Time.get_ticks_usec()
	while float(Time.get_ticks_usec() - started) / 1000000.0 < 25.0:
		await process_frame
	var end := _totals(ground)
	print("kinetic_casualty_check end=%s" % JSON.stringify(end))
	var start_avg := float(start["ship_hp"]) / maxf(float(start["ships_live"]), 1.0)
	var end_avg := float(end["ship_hp"]) / maxf(float(end["ships_live"]), 1.0)
	var ship_hurt := end_avg < start_avg - 1.0 or int(end["dead_ships"]) > int(start["dead_ships"])
	var station_hurt := int(end["station_hp"]) < int(start["station_hp"])
	var turret_hurt := int(end["turret_hp"]) < int(start["turret_hp"]) or int(end["turret_wrecks"]) > int(start["turret_wrecks"])
	var saw_shots := int(end["projectiles"]) > 0 or int(start["projectiles"]) > 0 or int(end["peak_live"]) > 0
	var failures: PackedStringArray = []
	_Assert.keep(ship_hurt, "ships did not lose HP or die", failures)
	_Assert.keep(not (not station_hurt and not turret_hurt), "stations/turrets did not lose HP or wreck", failures)
	_Assert.keep(saw_shots, "no kinetic projectiles observed", failures)
	if failures.is_empty():
		print("kinetic_casualty_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("kinetic_casualty_check: " + line)
		quit(1)


func _totals(ground: Node) -> Dictionary:
	var ship_hp := 0
	var station_hp := 0
	var turret_hp := 0
	var turret_live := 0
	var turret_wrecks := 0
	var ships_live := 0
	var tree := ground.get_tree()
	if tree:
		for node in tree.get_nodes_in_group(&"plane"):
			if node is Ship and not (node as Ship).is_dead:
				ships_live += 1
				ship_hp += (node as Ship).hp
		for node in tree.get_nodes_in_group(&"combatant"):
			if node is SpaceStation:
				station_hp += (node as SpaceStation).hp
			elif node is StationTurret:
				var turret := node as StationTurret
				if turret.is_destroyed:
					turret_wrecks += 1
				else:
					turret_live += 1
					turret_hp += turret.hp
	var snap: Dictionary = {}
	var hooks := _Hooks.host_of(ground)
	if hooks and hooks.has_method("benchmark_snapshot"):
		snap = hooks.call("benchmark_snapshot")
	return {
		"ship_hp": ship_hp,
		"station_hp": station_hp,
		"turret_hp": turret_hp,
		"turret_live": turret_live,
		"turret_wrecks": turret_wrecks,
		"ships_live": ships_live,
		"dead_ships": int(snap.get("dead_ships", 0)),
		"projectiles": int(snap.get("projectiles", 0)),
		"peak_live": int(snap.get("pool_live", 0)),
	}
