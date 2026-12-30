class_name PersonWhereabouts
extends RefCounted

## 已知人物的权威实时位置与活动只读查询。
## 位置只读原生世界模拟（RpgWorldRuntime → NativeWorldSimulation.person_info / ship_info / now），
## 不推进、不唤醒、不消耗随机数；未登记的 NPC 返回「暂无权威实时定位」，绝不把任职辖区或旧航线当实时位置。
## 身份映射与原生世界运行时一致：商船乘员键 "convoy:<ConvoyState.id>"、玩家舰 "player:<active_ship_id>"；
## 同时兼容原生侧未来直接以 person_id 作为键的 pilot_native_id / ship_native_id 查询。

const SOURCE_NATIVE := "native_world"
const SOURCE_NONE := "unavailable"
const UNAVAILABLE_TEXT := "暂无权威实时定位"
const NO_SOURCE_NOTE := "原生世界模拟未接入或尚未登记此人的实时活动记录；不以任职地、挂靠记录或旧航线推断实时位置。"
const NO_ENTRY_NOTE := "未在原生世界模拟中登记实时活动记录；不以任职地、挂靠记录或旧航线推断实时位置。"
const ORDER_PHASE_LABELS := {1: "待出港", 2: "飞往星门", 3: "靠泊/飞向站", 4: "跃迁中", 5: "", 6: ""}
const TIER_LABELS := {"hit": "首次有效命中", "loot": "劫掠货物", "destroyed": "击毁船只"}

static func query(s: UniverseState, person_id: String, viewer: String = "player") -> Dictionary:
	var result := _blank(person_id)
	if s == null:
		result.summary = "世界状态不存在"
		return result
	var person: PersonState = s.people.get(person_id) as PersonState
	if person == null and person_id != "player":
		result.known = false
		result.summary = "未知人物，暂无可用定位"
		return result
	if person != null and person_id != "player" and not person.known and viewer != person_id:
		result.known = false
		result.summary = "尚未与查看者建立联系，暂无可用定位"
		return result
	var runtime: Variant = s.get("world")
	if runtime == null or not (runtime is Object):
		result.summary = UNAVAILABLE_TEXT + "（世界模拟未接入；不以任职地或旧航线推断）"
		return result
	var runtime_object := runtime as Object
	if runtime_object.has_method("native_available") and not bool(runtime_object.call("native_available")):
		result.summary = UNAVAILABLE_TEXT + "（原生世界模拟未接入；不以任职地或旧航线推断）"
		return result
	var sim: Variant = runtime_object.call("native_simulation") if runtime_object.has_method("native_simulation") else null
	if sim == null or not (sim is Object) or not (sim as Object).has_method("person_info") \
			or not (sim as Object).has_method("ship_info"):
		result.summary = UNAVAILABLE_TEXT + "（原生世界模拟未接入；不以任职地或旧航线推断）"
		return result
	var sim_object := sim as Object
	var ids := _resolve_identity(s, runtime_object, person_id, person)
	result.convoy = ids.convoy_id
	result.native_person_id = int(ids.person)
	result.native_ship_id = int(ids.ship)
	result.ship_name = String(ids.ship_name)
	var now := int(sim_object.call("now")) if sim_object.has_method("now") else 0
	result.observed_tick = now
	var person_info: Dictionary = {}
	# 与原生 worker 新增的 RpgWorldRuntime 只读查询对齐：优先 runtime.person_info(person_id)，再回退原生 person_info(id)。
	if runtime_object.has_method("person_info"):
		var raw_runtime_person: Variant = runtime_object.call("person_info", person_id)
		if raw_runtime_person is Dictionary:
			person_info = raw_runtime_person
	if person_info.is_empty() and int(ids.person) > 0:
		var raw_person: Variant = sim_object.call("person_info", int(ids.person))
		if raw_person is Dictionary:
			person_info = raw_person
	var ship_id := int(ids.ship)
	var person_kind := String(person_info.get("kind", "none"))
	if person_kind == "aboard" and int(person_info.get("ship", 0)) > 0:
		ship_id = int(person_info.get("ship", 0))
	var ship_info: Dictionary = {}
	if ship_id > 0:
		var raw_ship: Variant = sim_object.call("ship_info", ship_id)
		if raw_ship is Dictionary:
			ship_info = raw_ship
	if person_info.is_empty() and ship_info.is_empty():
		result.summary = UNAVAILABLE_TEXT + "：" + NO_ENTRY_NOTE
		return result
	if person_kind == "none" and ship_info.is_empty():
		result.summary = UNAVAILABLE_TEXT + "：" + NO_ENTRY_NOTE
		return result
	result.ok = true
	result.source = SOURCE_NATIVE
	result.source_label = "原生世界模拟"
	result.native_ship_id = ship_id
	result.order_phase = int(ship_info.get("order_phase", 0))
	result.layer = int(ship_info.get("layer", -1))
	var convoy: ConvoyState = s.economy.fleet.ships.get(StringName(String(result.convoy))) as ConvoyState if not result.convoy.is_empty() else null
	# 位置：严格按原生 person_info / ship_info 当前步结果分类。
	var resting := bool(person_info.get("busy", false)) \
		and (int(person_info.get("busy_until_tick", 0)) <= 0 or int(person_info.get("busy_until_tick", 0)) > now)
	var busy_until := int(person_info.get("busy_until_tick", 0))
	var base_activity_kind := "unknown"
	var base_activity := "活动未知"
	if person_kind == "station":
		var parts := _station_parts(runtime_object, int(person_info.get("station", 0)))
		result.station = parts[1]
		result.well = parts[0] if not parts[0].is_empty() else _well_from_native(s, runtime_object, int(person_info.get("well", 0)))
		result.room = int(person_info.get("room", 0))
		result.location_kind = "station"
		var room_text := "站内公共区" if result.room <= 0 else "房间 %d" % result.room
		result.location_text = _join(["站内", _well_display(s, result.well), _station_display(s, result.station), room_text])
		base_activity_kind = "station"
		base_activity = "站内活动"
	elif person_kind == "well_entity":
		result.well = _well_from_native(s, runtime_object, int(person_info.get("well", 0)))
		result.location_kind = "well_entity"
		result.location_text = _join(["井内独立实体", _well_display(s, result.well)])
		base_activity_kind = "well_entity"
		base_activity = "井内待援/独立活动"
	elif not ship_info.is_empty():
		_fill_ship_location(s, runtime_object, ship_info, result, convoy)
		base_activity_kind = result.location_kind
		base_activity = "靠泊待命" if result.location_kind == "berth" else "飞行中"
		if result.location_kind == "transit":
			base_activity_kind = "jumping"
			base_activity = _transit_activity(ship_info, now)
		elif result.location_kind == "berth":
			var order_phase := int(ship_info.get("order_phase", 0))
			var blocked := int(ship_info.get("blocked", 0))
			if int(ship_info.get("transit_suspended", 0)) != 0:
				base_activity_kind = "berth"
				base_activity = "靠泊待命"
			elif order_phase == 1:
				base_activity_kind = "berth"
				base_activity = "待出港"
			elif convoy != null and convoy.waiting_repair:
				base_activity_kind = "berth"
				base_activity = "维修待命"
			elif convoy != null and int(convoy.phase) == ConvoyState.Phase.DOCKED:
				base_activity_kind = "trading"
				base_activity = "靠泊交易/装卸"
			elif order_phase in [2, 3] and blocked > 0:
				base_activity_kind = "berth"
				base_activity = "等待出港/靠泊（%s）" % String(ship_info.get("blocked_name", "受阻"))
		elif result.location_kind == "flying":
			base_activity_kind = "flying"
			base_activity = "井内飞行中" if int(ship_info.get("layer", 3)) < 3 else "航迹航行中"
			if int(ship_info.get("blocked", 0)) > 0:
				base_activity = "航行受阻（%s）" % String(ship_info.get("blocked_name", "受阻"))
	else:
		result.ok = false
		result.source = SOURCE_NONE
		result.source_label = "无实时来源"
		result.location_text = UNAVAILABLE_TEXT
		result.summary = UNAVAILABLE_TEXT + "：" + NO_ENTRY_NOTE
		return result
	# 活动：袭商案件（防务权威记录）> 休息（原生 person busy）> 位置/订单推导。
	var case_info := _active_case(s, person_id, convoy, person)
	if String(case_info.get("kind", "")) == "combat":
		result.activity_kind = "combat"
		result.case_id = int(case_info.get("case_id", 0))
		result.case_tier = String(case_info.get("tier", ""))
		result.threat = "被追缉"
		result.activity = "交战中（%s）" % _case_suffix(result.case_id, result.case_tier)
	elif String(case_info.get("kind", "")) == "evade":
		result.activity_kind = "evade"
		result.case_id = int(case_info.get("case_id", 0))
		result.case_tier = String(case_info.get("tier", ""))
		result.threat = "规避追击"
		var suffix := _case_suffix(result.case_id, result.case_tier)
		result.activity = "正在规避追击" + ("（%s）" % suffix if not suffix.is_empty() else "")
	elif resting:
		result.activity_kind = "resting"
		result.activity = "休息中" + ("（至 tick %d）" % busy_until if busy_until > 0 else "")
	else:
		result.activity_kind = base_activity_kind
		result.activity = base_activity
	result.summary = _join([result.location_text, result.activity])
	return result

static func _blank(person_id: String) -> Dictionary:
	return {
		"ok": false,
		"known": true,
		"person_id": person_id,
		"source": SOURCE_NONE,
		"source_label": "无实时来源",
		"observed_tick": 0,
		"native_person_id": 0,
		"native_ship_id": 0,
		"convoy": &"",
		"ship_name": "",
		"well": &"",
		"well_name": "",
		"station": &"",
		"station_name": "",
		"berth": -1,
		"room": 0,
		"from_well": &"",
		"to_well": &"",
		"arrive_tick": -1,
		"location_kind": "",
		"activity_kind": "unknown",
		"layer": -1,
		"order_phase": 0,
		"location_text": UNAVAILABLE_TEXT,
		"activity": "未知",
		"summary": UNAVAILABLE_TEXT + "：" + NO_SOURCE_NOTE,
		"threat": "",
		"case_id": 0,
		"case_tier": "",
	}

static func _native_id(runtime: Object, method: String, key: String) -> int:
	if runtime == null or key.is_empty() or not runtime.has_method(method):
		return 0
	return int(runtime.call(method, key))

static func _resolve_identity(s: UniverseState, runtime: Object, person_id: String, person: PersonState) -> Dictionary:
	var out := {"person": 0, "ship": 0, "convoy_id": &"", "ship_name": "", "key": ""}
	# 原生侧已支持直接按人物 ID 映射（person_native_id / pilot_native_id），优先采用。
	var direct_person_api := runtime.has_method("person_native_id") and runtime.has_method("person_info")
	out.person = _native_id(runtime, "person_native_id", person_id)
	if out.person <= 0:
		out.person = _native_id(runtime, "pilot_native_id", person_id)
	if direct_person_api and out.person <= 0:
		# 运行时维护全量人物身份表：不在表中的人物不借用同商船专用驾驶员的位置。
		return out
	var direct_ship := _native_id(runtime, "ship_native_id", person_id)
	if direct_ship > 0:
		out.ship = direct_ship
	if person_id == "player":
		var key := "player:%s" % String(s.active_ship_id)
		out.key = key
		if out.ship <= 0:
			out.ship = _native_id(runtime, "ship_native_id", key)
		if out.person <= 0 and not direct_person_api:
			out.person = _native_id(runtime, "pilot_native_id", key)
		var info: Dictionary = s.active_ship_info()
		out.ship_name = String(info.get("name", "当前座驾"))
		return out
	var convoy: ConvoyState = null
	var keys: Array = s.economy.fleet.ships.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	# 船长/当班船长优先，其次人物档案挂靠的商船。
	for raw_key: Variant in keys:
		var candidate := s.economy.fleet.ships[raw_key] as ConvoyState
		if candidate == null:
			continue
		if candidate.captain == person_id or candidate.trip_captain == person_id:
			convoy = candidate
			break
	if convoy == null and person != null and not person.vessel.is_empty():
		convoy = s.economy.fleet.ships.get(StringName(person.vessel)) as ConvoyState
		if convoy == null:
			# 人物挂靠键不是商船时仍按运行时键约定尝试 pilot_native_id("convoy:<vessel>")。
			var fallback_key := "convoy:%s" % person.vessel
			var fallback_ship := _native_id(runtime, "ship_native_id", fallback_key)
			var fallback_person := _native_id(runtime, "pilot_native_id", fallback_key) if not direct_person_api else 0
			if fallback_ship > 0 or fallback_person > 0:
				out.key = fallback_key
				out.convoy_id = StringName(person.vessel)
				if out.ship <= 0:
					out.ship = fallback_ship
				if out.person <= 0:
					out.person = fallback_person
			return out
	if convoy != null:
		out.convoy_id = convoy.id
		out.ship_name = convoy.title
		var key := "convoy:%s" % String(convoy.id)
		out.key = key
		if out.ship <= 0:
			out.ship = _native_id(runtime, "ship_native_id", key)
		if out.person <= 0 and not direct_person_api:
			out.person = _native_id(runtime, "pilot_native_id", key)
	return out

static func _well_from_native(s: UniverseState, runtime: Object, native_id: int) -> StringName:
	if native_id <= 0 or runtime == null:
		return &""
	if runtime.has_method("well_native_id"):
		for raw_key: Variant in s.wells:
			var well_id := StringName(String(raw_key))
			if int(runtime.call("well_native_id", well_id)) == native_id:
				return well_id
	var names: Variant = runtime.get("_well_names")
	if names is Dictionary and (names as Dictionary).has(native_id):
		return StringName(String((names as Dictionary)[native_id]))
	return &""

static func _station_parts(runtime: Object, native_id: int) -> Array:
	if native_id <= 0 or runtime == null:
		return [&"", &""]
	var keys: Variant = runtime.get("_station_keys")
	if keys is Dictionary and (keys as Dictionary).has(native_id):
		var row: Variant = (keys as Dictionary)[native_id]
		if row is Array and (row as Array).size() >= 2:
			return [StringName(String(row[0])), StringName(String(row[1]))]
	var ids: Variant = runtime.get("_station_ids")
	if ids is Dictionary:
		for key: Variant in ids:
			if int((ids as Dictionary)[key]) == native_id:
				var parts := String(key).split("|")
				return [StringName(parts[0]), StringName(parts[1]) if parts.size() > 1 else &""]
	return [&"", &""]

static func _well_display(s: UniverseState, well_id: StringName) -> String:
	if well_id.is_empty():
		return ""
	var well: GravityWellDef = s.get_well(well_id)
	return well.display_name if well != null else String(well_id)

static func _station_display(s: UniverseState, station_id: StringName) -> String:
	if station_id.is_empty():
		return ""
	var station: WellStationDef = s.get_station(station_id)
	return station.display_name if station != null else String(station_id)

static func _join(parts: Array, prefix: String = "") -> String:
	var kept := PackedStringArray()
	for part: Variant in parts:
		var text := String(part)
		if not text.is_empty():
			kept.append(text)
	if not prefix.is_empty():
		if kept.is_empty() or kept[0] != prefix:
			kept.insert(0, prefix)
	return " · ".join(kept)

static func _fill_ship_location(s: UniverseState, runtime: Object, ship_info: Dictionary, result: Dictionary, convoy: ConvoyState) -> void:
	var location := String(ship_info.get("location", ""))
	var current_well := _well_from_native(s, runtime, int(ship_info.get("well", 0)))
	if location == "berth":
		var parts := _station_parts(runtime, int(ship_info.get("station", 0)))
		result.station = parts[1]
		result.well = parts[0] if not parts[0].is_empty() else current_well
		result.berth = int(ship_info.get("berth", -1))
		result.location_kind = "berth"
		var pieces: Array = ["已靠泊", _well_display(s, result.well), _station_display(s, result.station)]
		if result.berth >= 0:
			pieces.append("泊位 %d" % result.berth)
		result.location_text = _join(pieces)
	elif location == "flying":
		result.well = current_well
		result.location_kind = "flying"
		var destination := _destination_text(s, runtime, ship_info, current_well)
		var pieces: Array = [_well_display(s, result.well), "井内飞行" if int(ship_info.get("layer", 3)) < 3 else "航迹飞行", destination]
		result.location_text = _join(pieces)
	elif location == "transit":
		result.location_kind = "transit"
		result.from_well = _well_from_native(s, runtime, int(ship_info.get("from_well", 0)))
		result.to_well = _well_from_native(s, runtime, int(ship_info.get("to_well", 0)))
		result.arrive_tick = int(ship_info.get("arrive_tick", -1))
		result.well = result.to_well if not result.to_well.is_empty() else result.from_well
		var route := "%s → %s" % [_well_display(s, result.from_well), _well_display(s, result.to_well)]
		result.location_text = _join(["跃迁航道", route])
	else:
		result.location_kind = "unknown"
		result.location_text = _join([_well_display(s, current_well), "位置状态未知"])

static func _destination_text(s: UniverseState, runtime: Object, ship_info: Dictionary, current_well: StringName) -> String:
	var dest_station_native := int(ship_info.get("dest_station", 0))
	var dest_well_native := int(ship_info.get("dest_well", 0))
	var targets: Array = []
	if dest_well_native > 0:
		var dest_well := _well_from_native(s, runtime, dest_well_native)
		if not dest_well.is_empty() and dest_well != current_well:
			targets.append(_well_display(s, dest_well))
	if dest_station_native > 0:
		var parts := _station_parts(runtime, dest_station_native)
		var station_name := _station_display(s, parts[1])
		if not station_name.is_empty():
			targets.append(station_name)
	if targets.is_empty():
		if int(ship_info.get("gate", 0)) > 0:
			return "飞往星门"
		return ""
	return "飞往 " + _join(targets)

static func _transit_activity(ship_info: Dictionary, now: int) -> String:
	if int(ship_info.get("transit_suspended", 0)) != 0:
		return "跃迁受阻，等待备用出口"
	if int(ship_info.get("transit_waiting", 0)) != 0:
		return "等待跃迁出口"
	var arrive := int(ship_info.get("arrive_tick", -1))
	if arrive > now:
		return "跃迁中（预计 tick %d 抵达）" % arrive
	return "跃迁中"

static func _case_suffix(case_id: int, tier: String) -> String:
	var pieces: Array = []
	if case_id > 0:
		pieces.append("案件 #%d" % case_id)
	if not tier.is_empty():
		pieces.append(String(TIER_LABELS.get(tier, tier)))
	return _join(pieces)

static func _active_case(s: UniverseState, person_id: String, convoy: ConvoyState, person: PersonState) -> Dictionary:
	var defense: Variant = s.get("defense")
	if defense == null and s.has_meta("defense"):
		defense = s.get_meta("defense")
	var combat: Dictionary = {}
	var evade: Dictionary = {}
	if defense is Object and (defense as Object).has_method("attack_cases_for"):
		var rows: Variant = (defense as Object).call("attack_cases_for", &"", "active")
		if rows is Array:
			for raw: Variant in rows:
				if not raw is Dictionary:
					continue
				var record: Dictionary = raw
				var case_id := int(record.get("id", 0))
				if case_id <= 0:
					continue
				var attacker := StringName(String(record.get("attacker", &"")))
				if attacker == StringName(person_id) and combat.is_empty():
					combat = {"case_id": case_id, "tier": String(record.get("tier", ""))}
				var target := StringName(String(record.get("target", &"")))
				var victim_org := StringName(String(record.get("victim_org", &"")))
				var ship_id := StringName(String(record.get("ship", &"")))
				var involved := target == StringName(person_id) or victim_org == StringName(person_id) \
					or (not ship_id.is_empty() and ship_id == StringName(person_id))
				if convoy != null and (target == convoy.id or (not ship_id.is_empty() and ship_id == convoy.id)):
					involved = true
				if person != null and not person.vessel.is_empty() and target == StringName(person.vessel):
					involved = true
				if involved and evade.is_empty():
					evade = {"case_id": case_id, "tier": String(record.get("tier", ""))}
	if not combat.is_empty():
		combat["kind"] = "combat"
		return combat
	if not evade.is_empty():
		evade["kind"] = "evade"
		return evade
	# 防务案件服务缺席或尚未立案时，只用商船当前实际受袭标志，不读取旧航线。
	if convoy != null:
		if convoy.targeted or convoy.attacked:
			return {"kind": "evade", "case_id": 0, "tier": ""}
	return {}

## 联系人/人物档案显示用的活动标签：类型稳定，便于 UI 与测试区分。
static func activity_chip(view: Dictionary) -> String:
	if not bool(view.get("ok", false)):
		return UNAVAILABLE_TEXT
	match String(view.get("activity_kind", "")):
		"combat": return "战斗"
		"evade": return "躲避"
		"resting": return "休息"
		"trading": return "交易"
		"jumping": return "跃迁"
		"flying": return "飞行"
		"berth": return "靠泊"
		"station": return "站内"
		"well_entity": return "井内"
	return "未知"
