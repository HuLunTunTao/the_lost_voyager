extends "res://scripts/test/automated_check_tree.gd"

## 在途导弹检查点头尾对照：连续运行 vs 同实例恢复 vs 新实例读档恢复。
## 运行：
##   AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_missile_checkpoint_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Assert := preload("res://scripts/test/check_assert.gd")
const _Host := preload("res://scripts/ground/battlefield_host.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")

const HEAD_TICK := 30
const TAIL_END := 200

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _missile_loadout() -> ShipLoadout:
	var loadout := _Support.make_loadout(500, 0.0)
	var default_def: WeaponLoadout = load("res://resource/ship/default_ship_loadout.tres").weapons[0]
	loadout.weapons[0] = _Support.make_missile_def(default_def)
	return loadout


func _build_arena(well_id: StringName, node_name: String) -> BattlefieldHost:
	var host: BattlefieldHost = _Host.new(well_id)
	host.name = node_name
	root.add_child(host)
	var cmd := _Support.make_command(Vector2.RIGHT)
	host.spawn_ship(_Support.make_ship(0, Vector2.ZERO, "MissileShip", _Support.make_pilot(cmd), _missile_loadout(), true),
		{"entity_id": &"missile_ship"})
	host.spawn_ship(_Support.make_ship(1, Vector2(700, 0), "MissileTarget", null,
		_Support.make_loadout(2000, 100.0, 0.0, 0.0, 0.25), false), {"entity_id": &"missile_target"})
	return host


func _trigger(cmd: ShipCommand, tick: int) -> void:
	cmd.fire_held[0] = tick <= 1 or (tick >= 3 and tick <= 7)
	cmd.fire_slots[0] = tick == 8


func _tail_summary(host: BattlefieldHost, since_seq: int) -> Dictionary:
	var events: Array = []
	for event in host.get_damage_events(since_seq):
		events.append({
			"seq": int(event["seq"]), "tick": int(event["tick"]), "source_kind": String(event["source_kind"]),
			"attacker_key": String(event["attacker_key"]), "target_key": String(event["target_key"]),
			"volley_id": int(event.get("volley_id", 0)), "volley": int(event.get("volley", 0)),
			"mitigated": int(event["mitigated"]), "shield_damage": float(event["shield_damage"]),
			"hull_damage": int(event["hull_damage"]), "lethal": bool(event["lethal"]),
		})
	var ships: Array = []
	for ship in host.ships():
		ships.append({"key": String(ship.get_meta(&"battle_entity_id", &"")), "pos": ship.position, "vel": ship.velocity,
			"hp": ship.hp, "shield": ship.shield})
	var target := ship_by_key(host, &"missile_target")
	return {
		"events": events, "ships": ships, "live": int(host.missile_batch.live_count_total()),
		"target_hp": target.hp if target != null else -1, "target_shield": target.shield if target != null else -1.0,
		"seq": host.last_event_seq(),
	}


func ship_by_key(host: BattlefieldHost, key: StringName) -> Ship:
	for ship in host.ships():
		if StringName(ship.get_meta(&"battle_entity_id", &"")) == key:
			return ship
	return null


func _run() -> void:
	var host := _build_arena(&"missile_cp", "HostMissileCheckpoint")
	var cmd: ShipCommand = ship_by_key(host, &"missile_ship").get_node("Pilot").command
	await physics_frame
	await physics_frame
	for tick in HEAD_TICK + 1:
		_trigger(cmd, tick)
		host.advance_to(tick)
	var head_seq := host.last_event_seq()
	var live_head := int(host.missile_batch.live_count_total())
	_Assert.keep(live_head == 6, "检查点头部在途导弹应为 6，实际 %d" % live_head, failures)
	_Assert.keep(head_seq == 0, "检查点头部导弹不应已命中，实际事件 %d" % head_seq, failures)
	var head := host.snapshot_state()
	var head_missiles: Dictionary = head.get("missiles", {})
	var head_rows: Array = head_missiles.get("missiles", [])
	_Assert.keep(head_rows.size() == 6, "检查点未导出一致数量的在途导弹：%d" % head_rows.size(), failures)
	var head_ages: Array[float] = []
	for row in head_rows:
		head_ages.append(float(row.get("age", -1.0)))
		_Assert.keep((row.get("position", Vector2.INF) as Vector2).is_finite(), "检查点导弹位置非有限", failures)
		_Assert.keep(float(row.get("age", -1.0)) > 0.0, "检查点导弹年龄未推进", failures)
	var head_target_hp := ship_by_key(host, &"missile_target").hp
	var head_target_shield := ship_by_key(host, &"missile_target").shield

	# 连续运行尾段（不恢复）。
	for tick in range(HEAD_TICK + 1, TAIL_END + 1):
		host.advance_to(tick)
	var continuous := _tail_summary(host, head_seq)
	_Assert.keep(continuous["events"].size() >= 1, "连续运行尾段导弹未引爆命中", failures)
	_Assert.keep(int(continuous["live"]) == 0, "连续运行尾段结束仍在途 %d 枚" % int(continuous["live"]), failures)
	var total_hull := 0
	for event in continuous["events"]:
		total_hull += int(event["hull_damage"])
	_Assert.keep(int(continuous["target_hp"]) == 2000 - total_hull, "连续运行尾段目标 HP %d 与事件扣血 %d 不符" % [int(continuous["target_hp"]), total_hull], failures)

	# 同一实例恢复到检查点（头），再跑同长度尾段。
	_Assert.keep(host.restore_state(head), "同实例 restore_state 失败：%s" % host.last_error, failures)
	_Assert.keep(host.world_tick == HEAD_TICK, "恢复后 world_tick=%d，期望 %d" % [host.world_tick, HEAD_TICK], failures)
	_Assert.keep(int(host.missile_batch.live_count_total()) == 6, "恢复后未还原 6 枚在途导弹：%d" % int(host.missile_batch.live_count_total()), failures)
	_Assert.keep(ship_by_key(host, &"missile_target").hp == head_target_hp \
		and is_equal_approx(ship_by_key(host, &"missile_target").shield, head_target_shield), "恢复后头部目标状态与检查点不一致", failures)
	var restored_snapshot: Dictionary = host.missile_batch.battle_snapshot()
	var restored_rows: Array = restored_snapshot.get("missiles", [])
	_Assert.keep(restored_rows.size() == 6, "恢复后导弹行数 %d" % restored_rows.size(), failures)
	for i in mini(restored_rows.size(), head_rows.size()):
		_Assert.keep((restored_rows[i]["position"] as Vector2).distance_to(head_rows[i]["position"]) < 0.001 \
			and is_equal_approx(float(restored_rows[i]["age"]), float(head_rows[i]["age"])), "第 %d 枚导弹头部位置/年龄未原样恢复" % i, failures)
	# 恢复后不重复提交头部之前的事件，立即读 seq 应与头部一致。
	_Assert.keep(host.last_event_seq() == head_seq and host.get_damage_events(head_seq).is_empty(), "恢复后重复提交了头部事件", failures)
	for tick in range(HEAD_TICK + 1, TAIL_END + 1):
		host.advance_to(tick)
	var restored_tail := _tail_summary(host, head_seq)
	_Assert.keep(_same_rows(restored_tail["events"], continuous["events"]), "同实例恢复尾段事件与连续运行不一致", failures)
	_Assert.keep(_same_ships(restored_tail["ships"], continuous["ships"]), "同实例恢复尾段舰船状态与连续运行不一致", failures)
	_Assert.keep(int(restored_tail["live"]) == int(continuous["live"]), "同实例恢复尾段在途数 %d != %d" % [int(restored_tail["live"]), int(continuous["live"])], failures)

	# 全新实例读档：同名/同持久键舰船重建后载入同一检查点，尾段仍应与连续运行一致。
	var fresh := _build_arena(&"missile_cp", "HostMissileCheckpointFresh")
	await physics_frame
	await physics_frame
	_Assert.keep(fresh.restore_state(head), "新实例 restore_state 失败：%s" % fresh.last_error, failures)
	for tick in range(HEAD_TICK + 1, TAIL_END + 1):
		fresh.advance_to(tick)
	var fresh_tail := _tail_summary(fresh, head_seq)
	_Assert.keep(_same_rows(fresh_tail["events"], continuous["events"]), "新实例读档尾段事件与连续运行不一致", failures)
	_Assert.keep(_same_ships(fresh_tail["ships"], continuous["ships"]), "新实例读档尾段舰船状态与连续运行不一致", failures)
	_Assert.keep(int(fresh_tail["live"]) == 0, "新实例读档尾段仍在途 %d" % int(fresh_tail["live"]), failures)
	print("battlefield_missile_checkpoint_check: head tick=%d live=%d ages=%.3f..%.3f tail events=%d total_hull=%d target_hp=%d continuous==restored==fresh:%s" % [
		HEAD_TICK, live_head, head_ages.min(), head_ages.max(), continuous["events"].size(), total_hull,
		int(continuous["target_hp"]), str(_same_rows(fresh_tail["events"], continuous["events"]) and _same_ships(fresh_tail["ships"], continuous["ships"]))])
	fresh.queue_free()
	host.queue_free()
	if failures.is_empty():
		print("battlefield_missile_checkpoint_check: OK")
		finish_check(0)
	else:
		print("battlefield_missile_checkpoint_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _same_rows(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not (a[i] is Dictionary) or not (b[i] is Dictionary):
			return false
		var da: Dictionary = a[i]
		var db: Dictionary = b[i]
		if da.size() != db.size():
			return false
		for key in da:
			if key == "shield_damage":
				if absf(float(da[key]) - float(db[key])) > 0.001:
					return false
			elif da[key] != db[key]:
				return false
	return true


func _same_ships(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		var sa: Dictionary = a[i]
		var sb: Dictionary = b[i]
		if sa["key"] != sb["key"] or int(sa["hp"]) != int(sb["hp"]):
			return false
		if absf(float(sa["shield"]) - float(sb["shield"])) > 0.001:
			return false
		if (sa["pos"] as Vector2).distance_to(sb["pos"]) > 0.01 or (sa["vel"] as Vector2).distance_to(sb["vel"]) > 0.01:
			return false
	return true
