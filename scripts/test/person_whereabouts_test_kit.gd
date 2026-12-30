extends "res://scripts/test/counted_check_tree.gd"

## 人物实时位置/活动与人物档案历史法规回归夹具：真实原生世界映射 + 防务/政策簿。
const Whereabouts := preload("res://scripts/rpg/person_whereabouts.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")

func _cycles(s: UniverseState, count: int) -> void:
	s.advance_time(float(count * GameClock.PERIOD))

func _printed(node: Node) -> String:
	var content := PackedStringArray()
	for child in node.find_children("*", "Label", true, false):
		if child.is_visible_in_tree():
			content.append((child as Label).text)
	return "\n".join(content)

func _ship_profile(org_id: int) -> Dictionary:
	return {"org": org_id, "cruise_speed": 120.0, "sensor_range": 600.0, "weapon_reach": 0.0,
		"collision_radius": 16.0, "shield_max": 0.0, "shield": 0.0, "shield_regen_per_sec": 0.0,
		"shield_delay_steps": 0, "heat_max": 100.0, "heat": 0.0, "heat_cool_per_sec": 0.0,
		"jump_range_hops": 1, "cargo_ready": true}

func _station_native_id(s: UniverseState, well: StringName, station: StringName) -> int:
	var ids: Variant = s.world.get("_station_ids")
	if ids is Dictionary:
		return int((ids as Dictionary).get("%s|%s" % [String(well), String(station)], 0))
	return 0

func _well_native_id(s: UniverseState, well: StringName) -> int:
	return int(s.world.well_native_id(well))

func _register_berth(sim: Variant, token: int, init: Dictionary) -> bool:
	for slot in 8:
		init["berth"] = slot
		if int(sim.register_ship(token, init)) == 0:
			return true
	return false

func _register_flying(sim: Variant, token: int, init: Dictionary, well_native: int) -> bool:
	init["location"] = "flying"
	init["well"] = well_native
	init["x"] = 0.0
	init["y"] = 0.0
	init["vx"] = 0.0
	init["vy"] = 0.0
	return int(sim.register_ship(token, init)) == 0

## 测试夹具：原生核心仍缺少默认泊位参数时，为已映射但未成功登记的商船/玩家舰补齐真实原生实体并绑定已知人物；
## 原生运行时自行登记成功时本夹具自动跳过，不修改 world_runtime.gd。
func _prepare_native_world(s: UniverseState) -> bool:
	if not s.world.native_available():
		return false
	var runtime: Variant = s.world
	var sim: Variant = runtime.native_simulation()
	var token: int = int(runtime.writer_token())
	if sim == null or token == 0:
		return false
	var ship_ids: Dictionary = runtime.get("_ship_ids")
	var ship_keys: Dictionary = runtime.get("_ship_keys")
	var pilot_ids: Dictionary = runtime.get("_pilot_ids")
	var person_ids: Dictionary = runtime.get("_person_ids")
	var person_owner: Dictionary = runtime.get("_person_owner")
	var next_ship: int = int(runtime.get("_next_ship_id"))
	var keys: Array[String] = ["convoy:express1", "convoy:express2", "convoy:iron", "convoy:rim",
		"player:%s" % String(s.active_ship_id)]
	for key: String in keys:
		var existing := int(ship_ids.get(key, 0))
		if existing > 0 and not (sim.ship_info(existing) as Dictionary).is_empty():
			next_ship = maxi(next_ship, existing + 1)
			continue
		var ship_id := existing if existing > 0 else next_ship
		if existing <= 0:
			next_ship += 1
		var init := {"id": ship_id, "org": 1000 + ship_id, "profile": _ship_profile(1000 + ship_id)}
		var registered := false
		if key.begins_with("convoy:"):
			var convoy: ConvoyState = s.economy.fleet.ships.get(StringName(key.substr(7))) as ConvoyState
			if convoy != null and int(convoy.phase) == ConvoyState.Phase.DOCKED and not String(convoy.station).is_empty():
				var station_id := _station_native_id(s, convoy.well, convoy.station)
				if station_id > 0:
					init["location"] = "berth"
					init["station"] = station_id
					registered = _register_berth(sim, token, init)
			if not registered:
				registered = _register_flying(sim, token, init, _well_native_id(s, convoy.well if convoy != null else s.current_well_id))
		else:
			if not String(s.docked_station_id).is_empty():
				var station_well: StringName = s.station_well(s.docked_station_id)
				var station_id := _station_native_id(s, station_well, s.docked_station_id)
				if station_id > 0:
					init["location"] = "berth"
					init["station"] = station_id
					registered = _register_berth(sim, token, init)
			if not registered:
				registered = _register_flying(sim, token, init, _well_native_id(s, s.current_well_id))
		if registered:
			ship_ids[key] = ship_id
			ship_keys[ship_id] = key
	# 玩家：若初始登记因缺舰未上船，直接原生安置并同步运行时映射。
	var player_key := "player:%s" % String(s.active_ship_id)
	if ship_ids.has(player_key) and person_ids.has("player"):
		var player_ship := int(ship_ids[player_key])
		var player_native := int(person_ids["player"])
		var player_info: Dictionary = sim.person_info(player_native)
		if String(player_info.get("kind", "none")) != "aboard" or int(player_info.get("ship", 0)) != player_ship:
			if player_info.is_empty():
				sim.register_person(token, player_native)
				player_info = sim.person_info(player_native)
			if String(player_info.get("kind", "none")) != "aboard" and sim.place_person_aboard(token, player_native, player_ship, true) == 0:
				pass
			pilot_ids[player_key] = player_native
			pilot_ids["player"] = player_native
			person_owner["player"] = player_key
	# 小胡：若初始因缺舰被放在站内，召回同站停靠的 express1；若仍在别处则不改动。
	if ship_ids.has("convoy:express1") and person_ids.has("xiaohu"):
		var convoy_ship := int(ship_ids["convoy:express1"])
		var hu_native := int(person_ids["xiaohu"])
		var hu_info: Dictionary = sim.person_info(hu_native)
		if String(hu_info.get("kind", "none")) != "aboard" or int(hu_info.get("ship", 0)) != convoy_ship:
			if String(hu_info.get("kind", "")) == "station":
				runtime.call("recall_person", s, "xiaohu", "convoy:express1", true)
			else:
				sim.place_person_aboard(token, hu_native, convoy_ship, true)
			pilot_ids["convoy:express1"] = hu_native
			pilot_ids["xiaohu"] = hu_native
			person_owner["xiaohu"] = "convoy:express1"
	runtime.set("_ship_ids", ship_ids)
	runtime.set("_ship_keys", ship_keys)
	runtime.set("_next_ship_id", maxi(next_ship, int(runtime.get("_next_ship_id"))))
	runtime.set("_pilot_ids", pilot_ids)
	runtime.set("_person_owner", person_owner)
	_ensure_gate_links(s, runtime, sim, token)
	return true

## 测试夹具：核心仍缺省 fallback_* 参数时补齐井间星门链接，使跨井调船真实进入跃迁航道；已存在时忽略重复错误。
func _ensure_gate_links(s: UniverseState, runtime: Variant, sim: Variant, token: int) -> void:
	var gate_ids: Variant = runtime.get("_gate_ids")
	if not (gate_ids is Dictionary):
		return
	for raw_well: Variant in s.wells:
		var well_id := StringName(String(raw_well))
		var def: GravityWellDef = s.get_well(well_id)
		if def == null:
			continue
		var from_gate := 0
		for gkey: Variant in gate_ids:
			if String(gkey).begins_with(String(well_id) + "|"):
				from_gate = int((gate_ids as Dictionary)[gkey])
				break
		if from_gate <= 0:
			continue
		for raw_other: Variant in def.connected_wells:
			var other := StringName(String(raw_other))
			var to_well := int(runtime.well_native_id(other))
			var to_gate := 0
			for gkey: Variant in gate_ids:
				if String(gkey).begins_with(String(other) + "|"):
					to_gate = int((gate_ids as Dictionary)[gkey])
					break
			if to_well <= 0 or to_gate <= 0:
				continue
			sim.add_gate_link(token, {"gate": from_gate, "dest_well": to_well, "dest_gate": to_gate,
				"jump_steps": 360, "fallback_well": 0, "fallback_gate": 0})

func _inject_services(s: UniverseState) -> void:
	# UniverseState.create_new 已注入三服务；确保 meta 镜像与字段指向同一实例。
	s.set_meta("trade_policy", s.trade_policy)
	s.set_meta("defense", s.defense)
