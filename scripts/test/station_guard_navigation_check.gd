extends "res://scripts/test/automated_check_tree.gd"

## 按模拟秒计量，不依赖 --fixed-fps 60。用真实站体与炮台，分别验证贴炮脱困、绕港巡逻和僚机离港归队。
const STATION := preload("res://scene/entity/building/space_station.tscn")
const HULL := preload("res://scene/entity/ship/ship.tscn")
const Assert := preload("res://scripts/test/check_assert.gd")

var failures: PackedStringArray = []
var station: SpaceStation


func _initialize() -> void:
	_run.call_deferred()


func _ship(at: Vector2, guard: bool) -> Ship:
	var ship := HULL.instantiate() as Ship
	ship.position = at
	ship.overheat_disabled = true
	ship.weapons_armed = false
	ship.team_id = station.team_id
	if guard:
		ship.npc_profile = NpcProfile.new()
		ship.npc_profile.duty = NpcProfile.Duty.GUARD
		ship.npc_profile.aim_noise_deg = 0.0
	root.add_child(ship)
	return ship


func _touching_port(ship: Ship) -> bool:
	for i in ship.get_slide_collision_count():
		var body := ship.get_slide_collision(i).get_collider()
		if body == station or body is StationTurret:
			return true
	return false


func _run() -> void:
	station = STATION.instantiate() as SpaceStation
	station.position = Vector2(-360, 0)
	station.portal_print = false
	root.add_child(station)
	var safe := station.guard_spawn_point(Vector2.RIGHT, 100)
	var turret := station.get_node("TurretRight2") as StationTurret
	Assert.keep(safe.x >= turret.global_position.x + 130, "巡逻出生点未覆盖炮台", failures)
	var patrol := _ship(turret.global_position + Vector2(57, 0), true)
	var pilot := patrol.get_node("Pilot") as NpcPilot
	pilot.set_guard_target(station)
	patrol.velocity = Vector2(-90, 0)
	var contacts := 0
	var travel := 0.0
	var previous := patrol.position
	var elapsed := 0.0
	# 按模拟秒计量：未传 --fixed-fps 60 时一帧的 delta 更小，按帧数循环会提前结束。
	while elapsed < 20.0:
		await process_frame
		elapsed += root.get_process_delta_time()
		if elapsed > 2.0 and _touching_port(patrol):
			contacts += 1
		travel += previous.distance_to(patrol.position)
		previous = patrol.position
	print("patrol distance=", travel, " elapsed=", elapsed, " contacts_after_2s=", contacts, " end=", patrol.position)
	Assert.keep(contacts == 0, "脱困后仍在撞港", failures)
	Assert.keep(travel > 650 and patrol.position.y > station.position.y + 250, "未绕过右下转角", failures)
	patrol.set_process(false)
	patrol.set_physics_process(false)
	patrol.queue_free()
	await process_frame
	await _check_wingmate()
	station.queue_free()
	if failures.is_empty():
		print("station_guard_navigation_check: OK")
	finish_check(0 if failures.is_empty() else 1)


func _check_wingmate() -> void:
	var player := _ship(station.position + Vector2(500, 0), false)
	var wing := _ship(station.position + Vector2(700, -140), true)
	var pilot := wing.get_node("Pilot") as NpcPilot
	var escort := NpcEscort.new()
	escort.protectee = player
	escort.station = station
	escort.ring_radius = 120
	escort.orbit_speed_deg = 0
	root.add_child(escort)
	escort.members.append(escort.get_path_to(wing))
	escort._orbit_phase = PI
	var projected := false
	var sampled := false
	var contacts := 0
	var elapsed := 0.0
	while elapsed < 8.0:
		await process_frame
		elapsed += root.get_process_delta_time()
		if _touching_port(wing):
			contacts += 1
		if not sampled and elapsed >= 1.5:
			sampled = true
			var state := pilot.native_inspect()
			var goal: Vector2 = state["move_goal"]
			projected = state["port_guidance"] and goal.x > station.position.x + 500
	Assert.keep(sampled and projected and contacts == 0, "僚机未避开港内槽位", failures)
	player.position += Vector2(700, 0)
	elapsed = 0.0
	while elapsed < 14.0:
		await process_frame
		elapsed += root.get_process_delta_time()
		if _touching_port(wing):
			contacts += 1
	var distance := wing.position.distance_to(player.position)
	print("wing contacts=", contacts, " follow_distance=", distance)
	Assert.keep(contacts == 0 and distance < 225 and not pilot.native_inspect()["port_guidance"], "离港未归队", failures)
	escort.queue_free()
	wing.set_process(false)
	wing.set_physics_process(false)
	player.set_process(false)
	player.set_physics_process(false)
	wing.queue_free()
	player.queue_free()
