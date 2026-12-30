extends "res://scripts/test/enterprise_checks.gd"


func _run() -> void:
	RpgSession.start_new_session()
	for i in 6:
		await process_frame
	RpgSession.set_process(false)
	var s := RpgSession.state
	var fleet := s.economy.fleet
	fleet.ships.clear()
	for i in 8:
		var id := StringName("freight%d" % i)
		fleet.add(s, id, str(id), &"qiming_commerce", &"qiming_hub", 10)
		var c: ConvoyState = fleet.ships[id]
		# 真实跨井航次夹具：从赤铁矿带驶入启明港；仅设合法起讫井，保留无分站字段的旧表现路径。
		c.origin = &"red_iron_belt"
		c.destination = c.well
		c.phase = ConvoyState.Phase.INBOUND
		c.remaining = ConvoyState.LEG
		c.quantity = 1
		c.commodity = &"red_iron_ore"
	RpgSession.undock_to_well()
	for i in 7:
		await process_frame
	var ground := current_scene as GravityWellGround
	var portal := ground._station.get_node("Portal") as Area2D
	check(portal.overlaps_body(ground._player), "玩家未从接驳区出港")
	var patrol := ground._ships_root.get_node("PatrolShip1") as Ship
	var crossed := false
	var contacts := 0
	var inbound := {}
	var outbound := {}
	var early_fade := false
	var cargo_contacts := 0
	# 玩家停在出生点。让第二艘巡逻舰从北侧绕过东舷，同时覆盖货船进出港。
	for frame in 4200:
		await physics_frame
		if patrol.get_slide_collision_count() > 0:
			contacts += 1
		if patrol.position.x > ground._station.position.x and patrol.position.y > 100.0:
			crossed = true
		for id in ground._traffic.live:
			var ship: Ship = ground._traffic.live[id]
			if ship.get_slide_collision_count() > 0:
				cargo_contacts += 1
			if ship.modulate.a < 1.0 and not portal.overlaps_body(ship):
				early_fade = true
			if portal.overlaps_body(ship) and ship.global_position.distance_to(portal.global_position) < 50.0:
				if frame < 2100:
					inbound[id] = true
				else:
					outbound[id] = true
		if frame == 2100:
			for c: ConvoyState in fleet.ships.values():
				check(c.phase == ConvoyState.Phase.DOCKED and c.history.size() == 1, "未进港 " + c.title)
				if c.phase == ConvoyState.Phase.DOCKED:
					c.phase = ConvoyState.Phase.OUTBOUND
					c.destination = &"red_iron_belt"
					c.remaining = ConvoyState.LEG
					c.trip += 1
	for c: ConvoyState in fleet.ships.values():
		check(c.phase == ConvoyState.Phase.JUMPING and not c.physical, "未出港 " + c.title)
	check(inbound.size() == 8 and outbound.size() == 8, "货船未全部经过中央接驳区")
	check(not early_fade, "货船在接驳区外提前淡出")
	check(cargo_contacts == 0, "货船碰撞帧数 %d" % cargo_contacts)
	check(crossed and contacts == 0, "巡逻舰未顺利绕过东舷，碰撞帧数 %d" % contacts)
	done("qiming_traffic")
