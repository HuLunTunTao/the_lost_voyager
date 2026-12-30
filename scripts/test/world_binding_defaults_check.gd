extends SceneTree

## 原生绑定默认参数回归：省略可选项时使用文档默认值，不沿用上一次解析的临时变量。
## 覆盖 register_ship 省略泊位/vx/vy/depart、profile 缺省字段、add_station 缺省范围、
## add_gate 缺省半径、add_gate_link 缺省 jump_steps/fallback_*，以及用真实新档验证注册商船与双向星门。


func _initialize() -> void:
	if not ClassDB.class_exists(&"NativeWorldSimulation"):
		_fail("NativeWorldSimulation missing")
		return
	var sim: Variant = ClassDB.instantiate(&"NativeWorldSimulation")
	if not bool(sim.configure(47)):
		_fail("configure")
		return
	var token := int(sim.acquire_writer(1))
	if token == 0:
		_fail("writer")
		return
	_ok(sim.add_well(token, 1) == 0 and sim.add_well(token, 2) == 0, "add_well")
	# add_station：只给必填字段，其余取默认（范围 0、船体 40、泊位 4、开放）。
	var st := {"id": 10, "well": 1, "org": 5, "x": 0.0, "y": 0.0}
	_ok(sim.add_station(token, st) == 0, "add_station minimal")
	var sinfo: Dictionary = sim.station_info(10)
	_ok(int(sinfo.berth_capacity) == 4 and bool(sinfo.open) and int(sinfo.berth_used) == 0, "station defaults")
	# 显式范围仍生效。
	_ok(sim.add_station(token, {"id": 11, "well": 2, "org": 5, "x": 300.0, "y": 0.0, "sensor_range": 700.0,
		"weapon_range": 800.0, "hull_radius": 50.0, "dock_radius": 90.0, "berth_capacity": 2, "open": false}) == 0,
		"add_station explicit")
	var s2: Dictionary = sim.station_info(11)
	_ok(int(s2.berth_capacity) == 2 and not bool(s2.open), "station explicit fields")
	# register_ship：省略 berth 自动取最低空泊位（不沿用 station 临时值导致 berth_out_of_range）。
	var prof := {"org": 5}
	_ok(sim.register_ship(token, {"id": 1, "org": 5, "location": "berth", "station": 10, "profile": prof}) == 0,
		"berth ship without berth")
	_ok(sim.register_ship(token, {"id": 2, "org": 5, "location": "berth", "station": 10, "profile": prof}) == 0,
		"second berth ship without berth")
	var a: Dictionary = sim.ship_info(1)
	var b: Dictionary = sim.ship_info(2)
	_ok(String(a.location) == "berth" and int(a.berth) == 0 and int(a.station) == 10, "auto berth 0")
	_ok(String(b.location) == "berth" and int(b.berth) == 1, "auto berth 1")
	var pa: Dictionary = a.profile
	_ok(is_equal_approx(float(pa.cruise_speed), 120.0) and is_equal_approx(float(pa.sensor_range), 600.0)
		and is_equal_approx(float(pa.weapon_reach), 0.0) and is_equal_approx(float(pa.collision_radius), 16.0)
		and is_equal_approx(float(pa.shield_max), 0.0) and is_equal_approx(float(pa.shield_delay_steps), 0.0)
		and is_equal_approx(float(pa.heat_max), 100.0) and is_equal_approx(float(pa.heat), 0.0)
		and is_equal_approx(float(pa.heat_cool_per_sec), 0.0) and int(pa.jump_range_hops) == 1
		and bool(pa.cargo_ready), "profile defaults: %s" % str(pa))
	# 省略 vx/vy 的飞行船、省略 depart_tick 的航道船。
	_ok(sim.register_ship(token, {"id": 3, "org": 5, "location": "flying", "well": 1, "x": 100.0, "y": 50.0,
		"profile": {"org": 5}}) == 0, "flying minimal")
	var f: Dictionary = sim.ship_info(3)
	_ok(is_equal_approx(float(f.x), 100.0) and is_equal_approx(float(f.y), 50.0) and is_equal_approx(float(f.vx), 0.0)
		and is_equal_approx(float(f.vy), 0.0), "flying default velocity")
	# add_gate：省略 radius 默认 100；add_gate_link：省略 jump_steps/fallback_* 默认 0。
	_ok(sim.add_gate(token, {"id": 100, "well": 1, "x": 100.0, "y": 0.0}) == 0, "gate default radius")
	_ok(sim.add_gate(token, {"id": 200, "well": 2, "x": 100.0, "y": 0.0}) == 0, "gate 2")
	_ok(sim.add_gate_link(token, {"gate": 100, "dest_well": 2, "dest_gate": 200}) == 0, "link defaults")
	_ok(sim.add_gate_link(token, {"gate": 200, "dest_well": 1, "dest_gate": 100}) == 0, "reverse link defaults")
	# 用该单向/双向链接真实下发跨井调船：船在星门半径内（默认 100），下一步进入航道。
	_ok(sim.register_ship(token, {"id": 4, "org": 5, "location": "flying", "well": 1, "x": 100.0, "y": 0.0,
		"vx": 0.0, "vy": 0.0, "profile": {"org": 5}}) == 0, "ship near gate")
	_ok(sim.register_person(token, 20) == 0 and sim.place_person_aboard(token, 20, 4, true) == 0, "pilot")
	_ok(sim.order_move_to_station(token, 4, 11) == 0, "cross-well order uses default link")
	var rep: Dictionary = sim.advance(token, 5)
	_ok(int(rep.get("status", -1)) == 0, "advance ok")
	var transit: Dictionary = sim.ship_info(4)
	_ok(String(transit.location) == "transit" and int(transit.to_well) == 2 and int(transit.to_gate) == 200
		and int(transit.arrive_tick) > 5, "default link jumps: %s" % str(transit.get("location", "")))
	# 部分 profile 更新保留其它字段。
	var partial := {"cargo_ready": false}
	_ok(sim.update_ship_profile(token, 1, partial) == 0, "partial profile update")
	var updated: Dictionary = sim.ship_info(1)
	_ok(not bool(updated.profile.cargo_ready) and is_equal_approx(float(updated.profile.cruise_speed), 120.0)
		and is_equal_approx(float(updated.profile.heat_max), 100.0), "partial profile keeps defaults")
	# 快照恢复后同一默认值/位置可继续。
	var snap: Dictionary = sim.snapshot()
	var restored: Variant = ClassDB.instantiate(&"NativeWorldSimulation")
	_ok(bool(restored.restore(snap)), "snapshot restore")
	var rt := int(restored.acquire_writer(1))
	_ok(rt != 0 and int(restored.ship_info(1).get("berth", -1)) == 0, "restored berth")
	print("world_binding_defaults_check: OK")
	quit()


func _ok(condition: bool, label: String) -> void:
	if condition:
		return
	printerr("world_binding_defaults_check: failed at ", label)
	quit(1)


func _fail(step: String) -> void:
	printerr("world_binding_defaults_check: failed at ", step)
	quit(1)
