extends "res://scripts/test/automated_check_tree.gd"

const HULL := preload("res://scene/entity/ship/ship.tscn")
const GOAL := Vector2(650, 0)


class FixedSlot extends Node2D:
	var anchor_velocity := Vector2.ZERO
	var nav_grid: NpcNavGrid

	func is_arrived() -> bool:
		return false

	func slot_position(_slot: int) -> Vector2:
		return GOAL


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var failures: PackedStringArray = []
	for scenario in ["clear", "cruise", "contact", "formation"]:
		var arena := Node2D.new()
		root.add_child(arena)
		# 同队、静止、正中心挡路，不依赖敌对目标感知或导航网格。
		var blocker := HULL.instantiate() as Ship
		blocker.position.x = 46.05 if scenario == "contact" else 260.0
		if scenario == "clear":
			blocker.position.y = 400.0
		blocker.use_player_pilot = true
		arena.add_child(blocker)
		blocker.set_process(false)
		blocker.set_physics_process(false)
		var ship := HULL.instantiate() as Ship
		ship.loadout = ShipLoadout.new()
		ship.loadout.weapons.resize(4)
		ship.loadout.propulsion_acceleration = 310.0
		ship.overheat_disabled = true
		ship.weapons_armed = false
		if scenario == "formation":
			var slot := FixedSlot.new()
			arena.add_child(slot)
			var pilot := NpcPilot.new()
			pilot.profile = NpcProfile.new()
			pilot.profile.max_speed = 250.0
			pilot.profile.aim_noise_deg = 0.0
			pilot.set_formation(slot, 0)
			ship.assigned_pilot = pilot
		else:
			var convoy := ConvoyPilot.new()
			convoy.waypoint = GOAL
			ship.assigned_pilot = convoy
		arena.add_child(ship)
		var steered_early := false
		var passed := false
		var arrived := false
		var frames := 0
		for _frame in 600:
			await process_frame
			frames += 1
			if ship.position.x < blocker.position.x - 55.0 and absf(ship.position.y) > 3.0:
				steered_early = true
			if ship.position.x > blocker.position.x + 50.0:
				passed = true
			if ship.position.distance_to(GOAL) < 60.0:
				arrived = true
				break
		if not passed or (scenario != "formation" and not arrived):
			failures.append("%s 未绕过挡船或未返航线，位置 %s" % [scenario, ship.position])
		if scenario == "cruise" and not steered_early:
			failures.append("商船未在接触前转向")
		# 只在场景结束时读取一次计数，避免逐帧构造 inspect 字典。
		if scenario == "formation":
			var npc := ship.get_node("Pilot") as NpcPilot
			var sweeps := int(npc.native_inspect().get("motion_sweeps", -1))
			if sweeps <= 0 or sweeps > npc.full_poll_count * 3:
				failures.append("编队扫掠次数异常 %d / %d 次决策" % [sweeps, npc.full_poll_count])
		elif scenario == "clear":
			var trader := ship.get_node("Pilot") as ConvoyPilot
			var stats: Dictionary = {}
			if trader._navigation != null:
				stats = trader._navigation.call(&"inspect")
			var sweeps := int(stats.get("motion_sweeps", -1))
			# 固定 60 FPS 下允许位移提前触发，逐帧查询应失败。
			if sweeps <= 0 or sweeps > ceili(frames / 5.0) + 1:
				failures.append("畅通航线扫掠次数异常 %d / %d 帧" % [sweeps, frames])
		arena.queue_free()
		await process_frame
	if failures.is_empty():
		print("npc_avoidance_check: OK")
	else:
		for failure in failures:
			printerr(failure)
	finish_check(0 if failures.is_empty() else 1)
