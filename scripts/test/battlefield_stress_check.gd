extends "res://scripts/test/automated_check_tree.gd"

## 多井真实压力场景（无头，参数化）。默认跑 2 井 × 20 舰 × 120 步的冒烟配置；
## 正式性能矩阵由集中测试使用环境变量驱动（1/2/4/8 井 × 20/60/150 舰/井）：
##   BATTLE_STRESS_WELLS=1,2,4,8 BATTLE_STRESS_SHIPS=20,60,150 BATTLE_STRESS_TICKS=300 BATTLE_STRESS_MODE=combat
## 每口井坐标、名称完全相同，全部使用同一套 NPC 配置与真实弹池/导弹/名册，校验事件不跨井。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_stress_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const AGGRESSIVE_PROFILE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _int_list(name: String, fallback: String) -> Array[int]:
	var text := OS.get_environment(name).strip_edges()
	if text.is_empty():
		text = fallback
	var out: Array[int] = []
	for part in text.split(",", false):
		var value := int(part.strip_edges())
		if value > 0:
			out.append(value)
	if out.is_empty():
		out.append(int(fallback))
	return out


func _run() -> void:
	var wells_list := _int_list("BATTLE_STRESS_WELLS", "2")
	var ships_list := _int_list("BATTLE_STRESS_SHIPS", "20")
	var ticks := int(OS.get_environment("BATTLE_STRESS_TICKS")) if not OS.get_environment("BATTLE_STRESS_TICKS").is_empty() else 120
	ticks = clampi(ticks, 1, 3600)
	var mode := OS.get_environment("BATTLE_STRESS_MODE").strip_edges()
	if mode.is_empty():
		mode = "combat"
	print("battlefield_stress_check: matrix wells=%s ships=%s ticks=%d mode=%s" % [str(wells_list), str(ships_list), ticks, mode])
	for wells in wells_list:
		for ships_per_well in ships_list:
			await _run_config(wells, ships_per_well, ticks, mode)
	if failures.is_empty():
		print("battlefield_stress_check: OK")
		finish_check(0)
	else:
		print("battlefield_stress_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _run_config(well_count: int, ships_per_well: int, ticks: int, mode: String) -> void:
	var container := Node.new()
	container.name = "Stress_%d_%d" % [well_count, ships_per_well]
	root.add_child(container)
	var profile := AGGRESSIVE_PROFILE.duplicate(true) as NpcProfile
	profile.personality = NpcProfile.Personality.AGGRESSIVE
	profile.duty = NpcProfile.Duty.FREE
	profile.flee_hp_ratio = 0.0
	profile.engage_radius = 1600.0
	var hosts: Array[BattlefieldHost] = []
	var ship_ids: Array = []
	var host_events_start: Array[int] = []
	var hostile := mode != "peace"
	var spawned_at := Time.get_ticks_usec()
	for w in well_count:
		var host: BattlefieldHost = _Host.new(StringName("stress_%d" % w))
		host.name = "StressHost%d" % w
		container.add_child(host)
		hosts.append(host)
		host_events_start.append(host.last_event_seq())
		var ids := {}
		for i in ships_per_well:
			var team := (i % 2) if hostile else 0
			var angle := TAU * float(i) / float(maxi(1, ships_per_well))
			var radius := 380.0 + 170.0 * float(i % 3)
			var pos := Vector2.from_angle(angle) * radius
			var loadout := _Support.make_loadout(900, 140.0, 0.1, 0.1, 0.0)
			var ship: Ship = host.spawn_ship(
				_Support.make_ship(team, pos, "Ship%d" % i, null, loadout, true),
				{"entity_id": StringName("ship_%d" % i), "profile": profile, "infinite_ammo": true})
			ship.overheat_disabled = true
			ids[ship.get_instance_id()] = true
		ship_ids.append(ids)
	await physics_frame
	await physics_frame
	var started := Time.get_ticks_usec()
	var tick := 0
	for t in ticks:
		tick = t
		for host in hosts:
			host.advance_to(tick)
	var elapsed_us := Time.get_ticks_usec() - started
	var total_events := 0
	var total_alive := 0
	var cross_well := 0
	var per_well_events: Array[int] = []
	for w in hosts.size():
		var host := hosts[w]
		var ids: Dictionary = ship_ids[w]
		var events := host.get_damage_events(host_events_start[w])
		per_well_events.append(events.size())
		total_events += events.size()
		for ship in host.ships():
			if is_instance_valid(ship) and not ship.is_dead:
				total_alive += 1
		for event in events:
			if int(event["target_id"]) != 0 and not ids.has(int(event["target_id"])):
				cross_well += 1
			if int(event["attacker_id"]) != 0 and not ids.has(int(event["attacker_id"])):
				cross_well += 1
			if StringName(event["well_id"]) != host.well_id:
				cross_well += 1
			if not is_finite(float(event["hull_damage"])) or not is_finite(float(event["shield_damage"])):
				cross_well += 1
	var total_ships := well_count * ships_per_well
	var ms_total := float(elapsed_us) / 1000.0
	var ms_per_tick := ms_total / float(ticks)
	print("battlefield_stress_check: wells=%d ships_per_well=%d total_ships=%d ticks=%d sim_ms=%.2f ms_per_tick=%.3f us_per_ship_tick=%.1f events=%d events_per_well=%s alive=%d spawn_ms=%.1f mode=%s" % [
		well_count, ships_per_well, total_ships, ticks, ms_total, ms_per_tick,
		float(elapsed_us) / float(maxi(1, total_ships * ticks)), total_events, str(per_well_events), total_alive,
		float(Time.get_ticks_usec() - spawned_at) / 1000.0, mode])
	_Assert.keep(cross_well == 0, "%d井×%d舰：出现 %d 个跨井/非法事件" % [well_count, ships_per_well, cross_well], failures)
	_Assert.keep(total_alive <= total_ships, "%d井×%d舰：存活数 %d 超过总数" % [well_count, ships_per_well, total_alive], failures)
	if hostile and ships_per_well >= 4 and ticks >= 120:
		_Assert.keep(total_events > 0, "%d井×%d舰：%d 步内没有真实命中事件" % [well_count, ships_per_well, ticks], failures)
	if not hostile:
		_Assert.keep(total_events == 0, "%d井×%d舰：和平模式出现 %d 条伤害事件" % [well_count, ships_per_well, total_events], failures)
	# 下一批配置前释放整组宿主与其世界。
	container.queue_free()
	await physics_frame
	await physics_frame
