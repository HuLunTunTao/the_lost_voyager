class_name RpgWorldRuntime
extends RefCounted

## 第 6 章原生世界运行时会话服务：把 UniverseState 的井、站点、星门、商船、防务舰/海盗舰、玩家舰与已知人物
## 镜像到 NativeWorldSimulation（C++17 核心，协议见 AGENTS/plan/native_world_api.md），随绝对 60Hz tick 推进，
## 并随主线存档保存/恢复。共享接口约定：无参 new()、setup(s)、advance(s, abs_tick)、snapshot()、restore(s, data)。
## 原生类尚未加载时其余接口安全空转（snapshot().available=false），不阻塞既有主线与检查。
##
## 权威边界（convoy_authority = true 时由会话启用）：
## - 商船离港、飞行、跃迁、靠泊由原生世界提交；WorldRuntime 把 ship_docked / jump_arrived 等事件写回 ConvoySimulation
##   （arrive 结算只在真实靠泊后发生），损失只来自 report_ship_destroyed（战斗/事件），不再有危险度随机抽签。
## - 防务舰与海盗舰使用 "defense:<ship_id>" 稳定键映射到持久原生舰 ID，按 RpgDefense 的 state/well/station 变更
##   下发靠泊/出港/调船命令（军令由 RpgDefense 权威推进，世界运行时只同步物理位置）。
## - 已知人物（s.people）使用 "person:<id>" 映射；船长/乘员随商船，其余在站内，可站内休息/召回。
## - 战斗服务（RpgBattleService.of(s) 创建后）由本运行时统一按绝对 tick 调用一次 advance_clock，externally_driven=true。

const SNAPSHOT_VERSION := 1
const WRITER_ID := 1
const PLAYER_SPACE_ID := 900000001
const STATION_DOCK_RADIUS := 80.0
const STATION_HULL_RADIUS := 40.0
const STATION_EXIT_OFFSET := 440.0
## 各站体场景按 2 倍缩放；出港点必须落在实际碰撞外缘之外（启明港约 752，小型站约 360~400）。
const STATION_EXIT_OFFSET_QIMING := 820.0
const STATION_EXIT_OFFSET_SMALL := 440.0
const STATION_BERTH_CAPACITY := 64
const GATE_RADIUS := 100.0
const JUMP_STEPS := 360
const CONVOY_CRUISE := 120.0
## 同站商船依次离泊的间隔步数（24 步 = 0.4 s）：避免同站同 tick 派单的多艘船在物理宿主同一出港点重叠互锁。
const CONVOY_DEPART_SPACING_TICKS := 24
const DEFENSE_CRUISE := 140.0
const PLAYER_CRUISE := 120.0
const NATIVE_CLASS := &"NativeWorldSimulation"
const BATTLE_SCRIPT := preload("res://scripts/ground/rpg_battle_service.gd")
const _ShipLoadouts := preload("res://scripts/rpg/defense/ship_loadouts.gd")
const CI_LOC := 0
const CI_WELL := 1
const CI_STATION := 2
const CI_X := 3
const CI_Y := 4
const CI_VX := 5
const CI_VY := 6
const CI_ARRIVE := 7
const CI_END := 8

var last_error := ""

var _state_ref: WeakRef
var _sim: Variant = null
var _token: int = 0
var _available := false
var _seed := 47
var _last_tick := 0
var _convoy_authority := false
var _well_ids: Dictionary = {}
var _well_names: Dictionary = {}
var _station_ids: Dictionary = {}
var _station_keys: Dictionary = {}
var _gate_ids: Dictionary = {}
var _gate_keys: Dictionary = {}
var _ship_ids: Dictionary = {}
var _ship_keys: Dictionary = {}
var _pilot_ids: Dictionary = {}
var _person_ids: Dictionary = {}
var _person_owner: Dictionary = {}
var _defense_rows: Dictionary = {}
var _next_ship_id := 1
var _next_person_id := 1
var _next_station_id := 1
var _next_gate_id := 1
var _last_player_well := 0
var _last_report: Dictionary = {}
var _spawn_ring: Dictionary = {}
## 原生 L3 接触预警的敌对组织对缓存（只存组织原生 ID 对；关系版本/同井组织签名变化才重下发）。
var _hostility_revision := -1
var _hostility_sig := ""
var _hostility_pairs: Dictionary = {}
## 每 tick 同步缓存：商船同步签名/原生 info、防务装配绑定、在航组织脏标记（只加速扫描，不改变权威语义）。
var _convoy_sync_sig: Dictionary = {}
var _convoy_native_info: Dictionary = {}
var _convoy_phase_cache: Dictionary = {}
var _convoy_sync_count_snapshot := -1
var _convoy_keys_count_snapshot := -1
var _convoy_sorted_keys: Array = []
var _convoy_scan_rows: Array = []
var _convoy_scan_cache: Dictionary = {}
var _convoy_dirty_keys: Dictionary = {}
var _convoy_last_sync_tick := 0
var _convoy_last_full_scan_tick := 0
var _convoy_force_full_scan := true
## 原生商船 ID ↔ ConvoyState 的稠密映射与在航名册（仅在名册/阶段变化时重建）。
var _convoy_by_native: Dictionary = {}
var _convoy_ship_ids: Dictionary = {}
var _managed_convoy_ids: Dictionary = {}
var _convoy_key_cache: Dictionary = {}
var _active_convoy_ids: PackedInt64Array = PackedInt64Array()
var _active_convoy_refs: Array = []
var _active_convoys_dirty := true
var _org_names: Dictionary = {}
var _pending_orders: Dictionary = {}
var _depart_cursor: Dictionary = {}
var _ship_gone: Dictionary = {}
var _authored_person_entries: Array = []
var _authored_person_refs: Array = []
var _authored_person_vessels: Array = []
var _person_vessel_cache: Dictionary = {}
var _convoy_captain_snapshot: Dictionary = {}
var _defense_loadout_cache: Dictionary = {}
var _flying_orgs_dirty := true
var _hostility_dyn_sig := ""


static func native_class_available() -> bool:
	return ClassDB.class_exists(NATIVE_CLASS)


static func _org_id(text: Variant) -> int:
	var raw := String(text)
	if raw.is_empty():
		return 1
	return (abs(raw.hash()) % 2000000000) + 1


func _remember_org(text: Variant) -> int:
	var raw := String(text)
	var oid := _org_id(raw)
	if not raw.is_empty():
		_org_names[oid] = StringName(raw)
	return oid


func _state() -> UniverseState:
	return _state_ref.get_ref() as UniverseState if _state_ref != null else null


func _create_sim() -> Variant:
	if not native_class_available():
		return null
	return ClassDB.instantiate(NATIVE_CLASS)


func _issue(result: int, what: String) -> bool:
	if result == 0:
		return true
	if _sim != null:
		last_error = "%s: status=%d (%s)" % [what, result, String(_sim.get_last_error())]
	else:
		last_error = "%s: no native simulation" % what
	return false


func _reset_maps() -> void:
	_well_ids.clear()
	_well_names.clear()
	_station_ids.clear()
	_station_keys.clear()
	_gate_ids.clear()
	_gate_keys.clear()
	_ship_ids.clear()
	_ship_keys.clear()
	_pilot_ids.clear()
	_person_ids.clear()
	_person_owner.clear()
	_defense_rows.clear()
	_next_ship_id = 1
	_next_person_id = 1
	_next_station_id = 1
	_next_gate_id = 1
	_last_player_well = 0
	_last_tick = 0
	_last_report = {}
	_spawn_ring.clear()
	_hostility_revision = -1
	_hostility_sig = ""
	_hostility_pairs.clear()
	_convoy_sync_sig.clear()
	_convoy_native_info.clear()
	_convoy_phase_cache.clear()
	_convoy_sync_count_snapshot = -1
	_convoy_keys_count_snapshot = -1
	_convoy_sorted_keys.clear()
	_convoy_scan_rows.clear()
	_convoy_scan_cache.clear()
	_convoy_dirty_keys.clear()
	_convoy_last_sync_tick = 0
	_convoy_last_full_scan_tick = 0
	_convoy_force_full_scan = true
	_convoy_by_native.clear()
	_convoy_ship_ids.clear()
	_managed_convoy_ids.clear()
	_convoy_key_cache.clear()
	_active_convoy_ids = PackedInt64Array()
	_active_convoy_refs.clear()
	_active_convoys_dirty = true
	_org_names.clear()
	_pending_orders.clear()
	_depart_cursor.clear()
	_ship_gone.clear()
	_authored_person_entries.clear()
	_authored_person_refs.clear()
	_authored_person_vessels.clear()
	_person_vessel_cache.clear()
	_convoy_captain_snapshot.clear()
	_defense_loadout_cache.clear()
	_flying_orgs_dirty = true
	_hostility_dyn_sig = ""
	_token = 0


func _bind_battle(s: Variant, externally: bool = true) -> Variant:
	var service: Variant = _battle_of(s)
	if service != null and externally:
		service.set("externally_driven", true)
	return service


## 新局初始化：映射当前 UniverseState 的全部静态与初始实体。可重复调用（会重建）。
func setup(s: Variant = null) -> bool:
	last_error = ""
	_state_ref = weakref(s) if s != null and s is Object else null
	_reset_maps()
	_sim = _create_sim()
	_available = _sim != null
	if s == null or not (s is Object):
		if _available:
			_sim.configure(_seed)
		return true
	var state := s as Object
	var seed_value: Variant = state.get("world_seed")
	_seed = int(seed_value) if seed_value is int else 47
	if _available:
		if not bool(_sim.configure(_seed)):
			last_error = "configure failed: " + String(_sim.get_last_error())
			_available = false
			_sim = null
			return false
		_token = int(_sim.acquire_writer(WRITER_ID))
		if _token == 0:
			last_error = "writer acquire failed: " + String(_sim.get_last_error())
			_available = false
			_sim = null
			return false
	_build_well_map(state)
	if not _available:
		last_error = "NativeWorldSimulation unavailable; world runtime idle"
		return true
	_register_static(state)
	_register_initial(state)
	_bind_battle(state, true)
	return true


func _build_well_map(state: Object) -> void:
	var wells: Variant = state.get("wells")
	if not (wells is Dictionary):
		return
	var keys: Array = (wells as Dictionary).keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var index := 1
	for raw_key: Variant in keys:
		var name := StringName(raw_key)
		_well_ids[String(name)] = index
		_well_names[index] = name
		index += 1


func _station_exit_offset(station: Variant) -> float:
	if station == null or not (station is Object):
		return STATION_EXIT_OFFSET
	var path := String((station as Object).get("scene_path"))
	if path.ends_with("qiming_port.tscn"):
		return STATION_EXIT_OFFSET_QIMING
	# 空路径使用标准站 space_station.tscn（碰撞外缘约 412），其余小型站约 360~400。
	return STATION_EXIT_OFFSET_SMALL


func _register_static(state: Object) -> void:
	for index in _well_names:
		var well_id: StringName = _well_names[index]
		_issue(int(_sim.add_well(_token, int(index))), "add_well")
		var def: Variant = state.call("get_well", well_id)
		if def == null:
			continue
		for station: Variant in def.stations:
			var sid := _next_station_id
			_next_station_id += 1
			var key := "%s|%s" % [String(well_id), String(station.station_id)]
			_station_ids[key] = sid
			_station_keys[sid] = [well_id, station.station_id]
			var pos: Vector2 = station.position
			# 出港点取站体朝井心一侧，距离按站体场景碰撞外缘计算，确保物理宿主生成时不在站体碰撞内。
			var inward := -pos.normalized() if pos.length() > 1.0 else Vector2(1.0, 0.0)
			var org_text: StringName = station.company_id
			var exit_offset := _station_exit_offset(station)
			var definition := {
				"id": sid, "well": int(index), "org": _remember_org(org_text),
				"x": float(pos.x), "y": float(pos.y),
				"sensor_range": 900.0, "weapon_range": 900.0, "hull_radius": STATION_HULL_RADIUS,
				"dock_radius": STATION_DOCK_RADIUS, "berth_capacity": STATION_BERTH_CAPACITY,
				"exit_offset_x": float(inward.x * exit_offset),
				"exit_offset_y": float(inward.y * exit_offset),
				"open": bool(station.dockable),
			}
			_issue(int(_sim.add_station(_token, definition)), "add_station")
		for gate: Variant in def.gates:
			var gid := _next_gate_id
			_next_gate_id += 1
			var gkey := "%s|%s" % [String(well_id), String(gate.id)]
			_gate_ids[gkey] = gid
			_gate_keys[gid] = [well_id, gate.id]
			var gpos: Vector2 = gate.position
			var gdef := {
				"id": gid, "well": int(index),
				"x": float(gpos.x), "y": float(gpos.y), "radius": GATE_RADIUS,
			}
			_issue(int(_sim.add_gate(_token, gdef)), "add_gate")
	# 星门链接：按井定义的 connected_wells 双向补齐（同一对井只登记一次）。
	var linked := {}
	for index in _well_names:
		var well_id: StringName = _well_names[index]
		var def: Variant = state.call("get_well", well_id)
		if def == null:
			continue
		for raw_other: Variant in def.connected_wells:
			var other := StringName(raw_other)
			if other == well_id or not _well_ids.has(String(other)):
				continue
			for pair: Array in [[well_id, other], [other, well_id]]:
				var a: StringName = pair[0]
				var b: StringName = pair[1]
				var pair_key := "%s>%s" % [String(a), String(b)]
				if linked.has(pair_key):
					continue
				var from_gate := _first_gate(a)
				var to_gate := _first_gate(b)
				if from_gate <= 0 or to_gate <= 0:
					continue
				linked[pair_key] = true
				var link := {"gate": from_gate, "dest_well": int(_well_ids[String(b)]), "dest_gate": to_gate,
					"jump_steps": JUMP_STEPS, "fallback_well": 0, "fallback_gate": 0}
				_issue(int(_sim.add_gate_link(_token, link)), "add_gate_link")


func _first_gate(well_id: StringName) -> int:
	for gid in _gate_keys:
		var row: Array = _gate_keys[gid]
		if row[0] == well_id:
			return int(gid)
	return 0


func _station_int(well_id: StringName, station_id: StringName) -> int:
	if String(station_id).is_empty():
		return 0
	return int(_station_ids.get("%s|%s" % [String(well_id), String(station_id)], 0))


func _station_for(station_id: StringName) -> int:
	for key: Variant in _station_ids:
		var parts := String(key).split("|")
		if parts.size() > 1 and parts[1] == String(station_id):
			return int(_station_ids[key])
	return 0


func _well_int(well_id: Variant) -> int:
	return int(_well_ids.get(String(StringName(String(well_id))), 0))


func _set_ship_key(key: String, ship_id: int) -> void:
	_ship_ids[key] = ship_id
	_ship_keys[ship_id] = key
	for old: Variant in _ship_keys.keys():
		if int(old) == ship_id and String(_ship_keys[old]) != key:
			_ship_keys.erase(old)


func _invalidate_ship_key(key: String) -> void:
	var old_id := int(_ship_ids.get(key, 0))
	if _ship_ids.has(key):
		_ship_keys.erase(old_id)
		_ship_ids.erase(key)
	if key.begins_with("convoy:"):
		var raw_id := StringName(key.substr(7))
		if int(_convoy_ship_ids.get(raw_id, 0)) == old_id:
			_convoy_ship_ids.erase(raw_id)
			_managed_convoy_ids.erase(raw_id)
		if old_id > 0 and _convoy_by_native.has(old_id):
			_convoy_by_native.erase(old_id)
		if old_id > 0 and not _active_convoys_dirty:
			var ai := _active_convoy_ids.find(old_id)
			if ai >= 0:
				_active_convoy_ids.remove_at(ai)
				_active_convoy_refs.remove_at(ai)
		var inv_row: Variant = _convoy_scan_cache.get(raw_id)
		if inv_row is Array:
			var ir: Array = inv_row
			ir[4] = 0
			ir[2] = -999
			ir[3] = null
		_convoy_dirty_keys[raw_id] = true
	_convoy_sync_sig.erase(key)
	_convoy_native_info.erase(key)
	_convoy_phase_cache.erase(key)
	_ship_gone.erase(key)
	_defense_loadout_cache.erase(key)
	_flying_orgs_dirty = true

func _convoy_sig(c: ConvoyState) -> Array:
	return [int(c.phase), c.well, c.station, c.origin, c.origin_station, c.company]

func _convoy_sig_equal(cached: Array, c: ConvoyState) -> bool:
	return not cached.is_empty() and int(cached[0]) == int(c.phase) and cached[1] == c.well \
		and cached[2] == c.station and cached[3] == c.origin and cached[4] == c.origin_station and cached[5] == c.company

func _convoy_captain_map(convoy_ships: Dictionary) -> Dictionary:
	var out := {}
	for cid: Variant in convoy_ships:
		var convoy: Variant = convoy_ships[cid]
		if convoy == null:
			continue
		var cap := String(convoy.captain)
		if not cap.is_empty() and not out.has(cap):
			out[cap] = "convoy:%s" % String(cid)
	return out

func _store_convoy_info(key: String, loc: String, well_native: int, station_native: int, px: float, py: float,
		vx: float, vy: float, arrive: int, end_tick: int) -> void:
	var old: Array = _convoy_native_info.get(key, [])
	if old.is_empty() or String(old[CI_LOC]) != loc or int(old[CI_WELL]) != well_native:
		_flying_orgs_dirty = true
	_convoy_native_info[key] = [loc, well_native, station_native, px, py, vx, vy, arrive, end_tick]

func _store_convoy_info_dict(key: String, info: Dictionary) -> void:
	_store_convoy_info(key, String(info.get("location", "")), int(info.get("well", 0)), int(info.get("station", 0)),
		float(info.get("x", 0.0)), float(info.get("y", 0.0)), float(info.get("vx", 0.0)), float(info.get("vy", 0.0)),
		int(info.get("arrive_tick", -1)), int(info.get("trajectory_end_tick", -1)))


func _station_room_default(s: Object, person_id: String) -> int:
	var person: Variant = s.get("people")
	if person is Dictionary and (person as Dictionary).has(person_id):
		var row: Variant = (person as Dictionary)[person_id]
		if row != null and not String(row.employer).is_empty():
			return 1
	return 2


func _default_station_native(s: Object) -> int:
	var qiming := _station_int(&"qiming_hub", &"qiming_station")
	if qiming > 0:
		return qiming
	for key: Variant in _station_ids:
		return int(_station_ids[key])
	return 0


func _register_ship_native(key: String, org: int, well_id: StringName, station_id: StringName, docked: bool,
						   position: Vector2, velocity: Vector2, cruise: float, reallocate: bool = false,
						   weapon_reach: float = 0.0) -> int:
	var ship_id := int(_ship_ids.get(key, 0))
	if not reallocate and ship_id > 0 and not _sim.ship_info(ship_id).is_empty():
		return ship_id
	_invalidate_ship_key(key)
	_next_ship_id += 1
	ship_id = _next_ship_id - 1
	_set_ship_key(key, ship_id)
	if key.begins_with("convoy:"):
		var raw_convoy_id := StringName(key.substr(7))
		_convoy_ship_ids[raw_convoy_id] = ship_id
		_managed_convoy_ids[raw_convoy_id] = true
	var profile := {
		"org": org, "cruise_speed": cruise, "sensor_range": 600.0, "weapon_reach": maxf(0.0, weapon_reach),
		"collision_radius": 16.0, "shield_max": 0.0, "shield": 0.0, "shield_regen_per_sec": 0.0,
		"shield_delay_steps": 0, "heat_max": 100.0, "heat": 0.0, "heat_cool_per_sec": 0.0,
		"jump_range_hops": 1, "cargo_ready": true,
	}
	var init := {"id": ship_id, "org": org, "profile": profile}
	var station_native := _station_int(well_id, station_id)
	if docked and station_native > 0:
		init["location"] = "berth"
		init["station"] = station_native
		init["berth"] = -1
	else:
		var well_native := _well_int(well_id)
		if well_native <= 0 and not _well_names.is_empty():
			well_native = int(_well_names.keys()[0])
		if well_native <= 0:
			_invalidate_ship_key(key)
			return 0
		init["location"] = "flying"
		init["well"] = well_native
		var px := position.x if position.is_finite() else 0.0
		var py := position.y if position.is_finite() else 0.0
		var vx := velocity.x if velocity.is_finite() else 0.0
		var vy := velocity.y if velocity.is_finite() else 0.0
		if px == 0.0 and py == 0.0 and vx == 0.0 and vy == 0.0:
			# 无显式位姿的井内舰船（防务/海盗在太空等）按黄金角环形停泊，避免同坐标重叠触发碰撞预警。
			var slot := int(_spawn_ring.get(well_native, 0))
			_spawn_ring[well_native] = slot + 1
			var angle := 0.61 + float(slot) * 2.39996323
			var radius := 720.0 + float(slot % 4) * 70.0
			px = cos(angle) * radius
			py = sin(angle) * radius
		init["x"] = px
		init["y"] = py
		init["vx"] = vx
		init["vy"] = vy
	if not _issue(int(_sim.register_ship(_token, init)), "register_ship:" + key):
		_invalidate_ship_key(key)
		return 0
	if key.begins_with("convoy:"):
		var raw_id := StringName(key.substr(7))
		_convoy_ship_ids[raw_id] = ship_id
		_store_convoy_info(key, String(init.get("location", "")), int(init.get("well", 0)), int(init.get("station", 0)),
			float(init.get("x", 0.0)), float(init.get("y", 0.0)), float(init.get("vx", 0.0)), float(init.get("vy", 0.0)), -1, -1)
	return ship_id


func _allocate_pilot_person(pilot_key: String) -> int:
	var person_id := int(_person_ids.get(pilot_key, 0))
	if person_id > 0:
		return person_id
	person_id = _next_person_id
	_next_person_id += 1
	if not _issue(int(_sim.register_person(_token, person_id)), "register_person:" + pilot_key):
		return 0
	_person_ids[pilot_key] = person_id
	return person_id


func _ensure_dedicated_pilot(key: String, ship_id: int) -> int:
	if _pilot_ids.has(key):
		var existing := int(_pilot_ids[key])
		var existing_info: Dictionary = _sim.person_info(existing)
		if not existing_info.is_empty() and String(existing_info.get("kind", "")) == "aboard" \
				and int(existing_info.get("ship", 0)) == ship_id:
			return existing
	# 专用驾驶员：优先复用仍在站内/空闲的旧驾驶员；随毁船成为救生舱等不可登船状态时另建新人物，不覆盖旧记录。
	var pilot_key := "pilot:" + key
	var person_id := int(_person_ids.get(pilot_key, 0))
	if person_id > 0:
		var pinfo: Dictionary = _sim.person_info(person_id)
		var kind := String(pinfo.get("kind", ""))
		var ship_info: Dictionary = _sim.ship_info(ship_id)
		var reusable := kind == "none" or (kind == "station" and String(ship_info.get("location", "")) == "berth" \
			and int(pinfo.get("station", 0)) == int(ship_info.get("station", 0)))
		if not pinfo.is_empty() and not reusable:
			pilot_key = "pilot:%s#%d" % [key, _next_person_id]
			person_id = 0
	if person_id <= 0:
		person_id = _allocate_pilot_person(pilot_key)
		if person_id <= 0:
			return 0
	_person_owner[pilot_key] = key
	if not _issue(int(_sim.place_person_aboard(_token, person_id, ship_id, true)), "place_person_aboard:" + key):
		return 0
	_pilot_ids[key] = person_id
	_pilot_ids[pilot_key] = person_id
	return person_id


func _register_initial(state: Object) -> void:
	# 1) 先登记全部舰船（驾驶员稍后绑定：已知人物优先，缺失时才创建专用驾驶员）。
	var convoy_keys: Array = []
	var fleet: Variant = state.get("economy")
	if fleet != null and fleet.get("fleet") != null and fleet.get("fleet").get("ships") is Dictionary:
		var ships: Dictionary = fleet.get("fleet").get("ships")
		var keys: Array = ships.keys()
		keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for raw_key: Variant in keys:
			var convoy: Variant = ships[raw_key]
			if convoy == null:
				continue
			var key := "convoy:%s" % String(raw_key)
			convoy_keys.append(key)
			# ConvoyState.Phase.DOCKED == 0；停靠且站点已登记才作为泊位船，其余按井内飞行镜像。
			var docked := int(convoy.phase) == 0
			if _register_ship_native(key, _remember_org(convoy.company), convoy.well, convoy.station, docked,
					convoy.location, convoy.velocity, CONVOY_CRUISE) > 0:
				_convoy_sync_sig[key] = _convoy_sig(convoy)
				_convoy_phase_cache[key] = int(convoy.phase)
	# 玩家舰。
	var active: Variant = state.get("active_ship_id")
	if active is StringName and not String(active).is_empty():
		var docked_station: StringName = state.get("docked_station_id")
		var current_well: StringName = state.get("current_well_id")
		var key := "player:%s" % String(active)
		if not docked_station.is_empty():
			var station_well: StringName = state.call("station_well", docked_station)
			if not station_well.is_empty():
				_register_ship_native(key, _remember_org("player"), station_well, docked_station, true, Vector2.ZERO,
					Vector2.ZERO, PLAYER_CRUISE)
			else:
				_register_ship_native(key, _remember_org("player"), current_well, &"", false, Vector2.ZERO, Vector2.ZERO,
					PLAYER_CRUISE)
		elif not current_well.is_empty():
			_register_ship_native(key, _org_id("player"), current_well, &"", false, Vector2.ZERO, Vector2.ZERO,
				PLAYER_CRUISE)
	# 防务舰与海盗舰（按 RpgDefense.ships 初始状态镜像）。
	if state.get("defense") != null:
		_sync_defense(state, true)
	# 2) 登记已知人物并落位（玩家/船长随船驾驶，挂靠商船当乘员，其余在站内）。
	_register_authored_persons(state)
	# 3) 仍缺驾驶员的舰船补专用驾驶员。
	for key: Variant in _ship_ids.keys():
		var ship_key := String(key)
		var ship_id := int(_ship_ids[key])
		if _pilot_ids.has(ship_key) and not _sim.person_info(int(_pilot_ids[ship_key])).is_empty():
			continue
		_ensure_dedicated_pilot(ship_key, ship_id)


func _government_capital_station(state: Object, pid: String) -> int:
	var governance_row: Variant = state.get("governance")
	if governance_row == null or not (governance_row.get("governments") is Dictionary):
		return 0
	for raw_gov: Variant in governance_row.get("governments"):
		var gov: Variant = governance_row.get("governments")[raw_gov]
		if gov == null or String(gov.leader) != pid:
			continue
		var capital_well := StringName(String(gov.capital))
		if capital_well.is_empty():
			continue
		var def: Variant = state.call("get_well", capital_well)
		if def == null:
			continue
		var station_id: StringName = def.primary_station_id
		if station_id.is_empty() and not def.stations.is_empty():
			station_id = def.stations[0].station_id
		var station_native := _station_int(capital_well, station_id)
		if station_native > 0:
			return station_native
	return 0


func _authored_person_station(state: Object, pid: String, _person: Variant, authored: Variant) -> int:
	# 首脑在自己的首府站（政府首府辖区的主站）；现场互动人物在启明站；其余无位置记录者保持未定位。
	var capital := _government_capital_station(state, pid)
	if capital > 0:
		return capital
	if authored != null and not String(authored.interaction_id).is_empty():
		var qiming := _station_int(&"qiming_hub", &"qiming_station")
		if qiming > 0:
			return qiming
		return _default_station_native(state)
	return 0


func _allocate_native_person(pid: String) -> int:
	if _person_ids.has(pid):
		return int(_person_ids[pid])
	var native_pid := _next_person_id
	_next_person_id += 1
	if not _issue(int(_sim.register_person(_token, native_pid)), "register_person:" + pid):
		return 0
	_person_ids[pid] = native_pid
	_pilot_ids[pid] = native_pid
	if pid != "player" and not pid.begins_with("pilot:"):
		_authored_person_entries.append(pid)
	return native_pid


func _register_authored_persons(state: Object) -> void:
	var people: Variant = state.get("people")
	var person_ids: Array = []
	if people is Dictionary:
		for raw: Variant in (people as Dictionary).keys():
			person_ids.append(String(raw))
	if not person_ids.has("player"):
		person_ids.append("player")
	person_ids.sort()
	var convoy_ships: Dictionary = {}
	var economy_row: Variant = state.get("economy")
	if economy_row != null and economy_row.get("fleet") != null and economy_row.get("fleet").get("ships") is Dictionary:
		convoy_ships = economy_row.get("fleet").get("ships")
	var captain_map := _convoy_captain_map(convoy_ships)
	for pid: String in person_ids:
		var person: Variant = (people as Dictionary).get(pid) if people is Dictionary else null
		if pid != "player":
			_person_vessel_cache[pid] = String(person.vessel) if person != null else ""
		var authored: Variant = PersonDirectory.authored(StringName(pid)) if pid != "player" else null
		# 先判定落位；没有作者在场事实、首府或船位记录的人物保持未登记（联系人查询返回“暂无权威实时定位”）。
		if pid == "player":
			var active: Variant = state.get("active_ship_id")
			var pkey := "player:%s" % String(active)
			var pship := int(_ship_ids.get(pkey, 0))
			if pship <= 0:
				continue
			var player_native := _allocate_native_person(pid)
			if player_native <= 0:
				continue
			if _issue(int(_sim.place_person_aboard(_token, player_native, pship, true)), "player_pilot"):
				_pilot_ids[pkey] = player_native
				_person_owner[pid] = pkey
			continue
		var owner_key: String = String(captain_map.get(pid, ""))
		var as_pilot := not owner_key.is_empty()
		if owner_key.is_empty() and person != null:
			var vessel := String(person.vessel)
			if not vessel.is_empty() and convoy_ships.has(StringName(vessel)):
				owner_key = "convoy:%s" % vessel
		if not owner_key.is_empty() and _ship_ids.has(owner_key):
			var native_pid := _allocate_native_person(pid)
			if native_pid <= 0:
				continue
			if _issue(int(_sim.place_person_aboard(_token, native_pid, int(_ship_ids[owner_key]), as_pilot)), "place_person_aboard:" + pid):
				_person_owner[pid] = owner_key
				if as_pilot:
					_pilot_ids[owner_key] = native_pid
			continue
		var station_native := _authored_person_station(state, pid, person, authored)
		if station_native <= 0:
			continue
		var native_person := _allocate_native_person(pid)
		if native_person <= 0:
			continue
		_person_owner[pid] = ""
		_issue(int(_sim.place_person_station(_token, native_person, station_native, _station_room_default(state, pid), 0)),
			"place_person_station:" + pid)
	_convoy_sync_count_snapshot = convoy_ships.size()
	_convoy_captain_snapshot = captain_map


func _sync_authored_persons(state: Object) -> void:
	if not _available or _person_ids.is_empty():
		return
	var people: Variant = state.get("people")
	var fleet: Variant = state.get("economy")
	var convoy_ships: Dictionary = {}
	if fleet != null and fleet.get("fleet") != null and fleet.get("fleet").get("ships") is Dictionary:
		convoy_ships = fleet.get("fleet").get("ships")
	# 玩家座驾变更。
	var active: Variant = state.get("active_ship_id")
	var player_key := "player:%s" % String(active)
	var player_native := int(_person_ids.get("player", 0))
	if player_native > 0 and _ship_ids.has(player_key) and String(_person_owner.get("player", "")) != player_key:
		if _issue(int(_sim.place_person_aboard(_token, player_native, int(_ship_ids[player_key]), true)), "player_pilot"):
			_person_owner["player"] = player_key
			_pilot_ids[player_key] = player_native
	if _authored_person_entries.is_empty():
		return
	# 人物引用/挂靠船缓存：未变化时只做定长数组比较，避免每 tick 对 4000 人物做字典查找与字符串分配。
	var authored_count := _authored_person_entries.size()
	if _authored_person_refs.size() != authored_count:
		_authored_person_refs.clear()
		_authored_person_vessels.clear()
		for pid0: String in _authored_person_entries:
			var p0: Variant = (people as Dictionary).get(pid0) if people is Dictionary else null
			_authored_person_refs.append(p0)
			_authored_person_vessels.append(String(p0.vessel) if p0 != null else "")
	var changed_vessels := {}
	for i in authored_count:
		var person_i: Variant = _authored_person_refs[i]
		var vessel_i: String = String(person_i.vessel) if person_i != null else ""
		if String(_authored_person_vessels[i]) != vessel_i:
			_authored_person_vessels[i] = vessel_i
			var pid_changed: String = String(_authored_person_entries[i])
			_person_vessel_cache[pid_changed] = vessel_i
			changed_vessels[pid_changed] = true
	# 船长索引与商船名单：只有商船数量或人物挂靠船变化时才重建 4000 船索引，未变化保持缓存。
	var convoy_count := convoy_ships.size()
	var convoy_changed := convoy_count != _convoy_sync_count_snapshot
	var captain_map: Dictionary = _convoy_captain_snapshot
	if convoy_changed or not changed_vessels.is_empty():
		captain_map = _convoy_captain_map(convoy_ships)
		convoy_changed = convoy_changed or captain_map != _convoy_captain_snapshot
		if convoy_changed:
			_convoy_sync_count_snapshot = convoy_count
			_convoy_captain_snapshot = captain_map
	if not convoy_changed and changed_vessels.is_empty():
		return
	for pid: String in _authored_person_entries:
		if not convoy_changed and not changed_vessels.has(pid):
			continue
		var native_pid := int(_person_ids.get(pid, 0))
		if native_pid <= 0:
			continue
		var owner_key: String = String(captain_map.get(pid, ""))
		var as_pilot := not owner_key.is_empty()
		var person: Variant = (people as Dictionary).get(pid) if people is Dictionary else null
		if owner_key.is_empty() and person != null:
			var vessel := String(person.vessel)
			if not vessel.is_empty() and convoy_ships.has(StringName(vessel)):
				owner_key = "convoy:%s" % vessel
		var previous := String(_person_owner.get(pid, ""))
		if owner_key == previous:
			continue
		if not owner_key.is_empty() and _ship_ids.has(owner_key):
			if _issue(int(_sim.place_person_aboard(_token, native_pid, int(_ship_ids[owner_key]), as_pilot)), "person_owner_change"):
				_person_owner[pid] = owner_key
				if as_pilot:
					_pilot_ids[owner_key] = native_pid
		elif owner_key.is_empty() and not previous.is_empty():
			# 船长/挂靠变更：离开原船进入站内公共区。
			var station_native := _default_station_native(state)
			if station_native > 0:
				var info: Dictionary = _sim.person_info(native_pid)
				if String(info.get("kind", "")) == "aboard" and _issue(int(_sim.place_person_station(_token, native_pid, station_native, 1, 0)), "person_leave_ship"):
					_person_owner[pid] = ""
					if int(_pilot_ids.get(previous, 0)) == native_pid:
						_pilot_ids.erase(previous)


func _register_convoy_ship(state: Object, c: ConvoyState) -> int:
	var key := "convoy:%s" % String(c.id)
	# 若旧原生舰已毁/缺失，分配新 ID（保持同一镜像键，不重用已退役 ID）。
	var docked := not c.station.is_empty() and int(c.phase) != ConvoyState.Phase.JUMPING \
		and int(c.phase) != ConvoyState.Phase.INBOUND
	var ship_id := _register_ship_native(key, _remember_org(c.company), c.well, c.station, docked, c.location, c.velocity,
		CONVOY_CRUISE, true)
	if ship_id <= 0:
		return 0
	_ship_gone.erase(key)
	c.native_gone = false
	_convoy_sync_sig[key] = _convoy_sig(c)
	_convoy_phase_cache[key] = int(c.phase)
	_convoy_ship_ids[c.id] = ship_id
	_managed_convoy_ids[c.id] = true
	_convoy_by_native[ship_id] = c
	_convoy_key_cache[c.id] = key
	var reg_row: Variant = _convoy_scan_cache.get(c.id)
	if reg_row is Array:
		var rr: Array = reg_row
		rr[0] = c
		rr[1] = key
		rr[2] = int(c.phase)
		rr[3] = _convoy_sync_sig[key]
		rr[4] = ship_id
	_flying_orgs_dirty = true
	var phase_new := int(c.phase)
	if phase_new == ConvoyState.Phase.OUTBOUND or phase_new == ConvoyState.Phase.JUMPING or phase_new == ConvoyState.Phase.INBOUND:
		_active_convoy_add(ship_id, c)
	# 若该船是某已知人物（船长）的座驾，绑定其人物；否则用专用驾驶员。
	# 优先用 ConvoyState.captain 直接命中（4000 人场景下避免每次登记扫描全部人物）；未命中再回退原扫描。
	var captain_owner := ""
	var cap := String(c.captain)
	if not cap.is_empty() and String(_person_owner.get(cap, "")) == key and _person_ids.has(cap):
		captain_owner = cap
	if captain_owner.is_empty():
		var people: Variant = state.get("people")
		if people is Dictionary:
			for raw: Variant in (people as Dictionary).keys():
				var candidate_id := String(raw)
				if candidate_id.begins_with("pilot:"):
					continue
				var owner := String(_person_owner.get(candidate_id, ""))
				if owner == key:
					captain_owner = candidate_id
					break
	var crewed := false
	if not captain_owner.is_empty() and _person_ids.has(captain_owner):
		var native_pid := int(_person_ids[captain_owner])
		var pinfo: Dictionary = _sim.person_info(native_pid)
		# 船长在站内（停靠同站）可重新上船任驾驶；已随毁船成为井内救生舱的暂不自动回船，先给新船补专用驾驶员。
		if String(pinfo.get("kind", "")) in ["station", "aboard"]:
			if int(_sim.place_person_aboard(_token, native_pid, ship_id, true)) == 0:
				_pilot_ids[key] = native_pid
				_person_owner[captain_owner] = key
				crewed = true
	if not crewed:
		_ensure_dedicated_pilot(key, ship_id)
	return ship_id


## 派单前检查：接管模式下要求原生商船当前有在驾驶席的驾驶员（站内休息/失联时拒绝新航次）。
func can_dispatch_convoy(s: Variant, c: ConvoyState) -> bool:
	if s == null or c == null or not _convoy_authority or not _available:
		return true
	var key := "convoy:%s" % String(c.id)
	var ship_id := int(_ship_ids.get(key, 0))
	if ship_id <= 0 or _sim.ship_info(ship_id).is_empty():
		return true
	var info: Dictionary = _sim.ship_info(ship_id)
	var pilot := int(info.get("pilot", 0))
	if pilot <= 0:
		return false
	var pinfo: Dictionary = _sim.person_info(pilot)
	return String(pinfo.get("kind", "")) == "aboard" and int(pinfo.get("ship", 0)) == ship_id


func _issue_convoy_order(c: ConvoyState, ship_id: int) -> bool:
	var dest_station := _station_int(c.destination, c.destination_station)
	if dest_station <= 0:
		last_error = "convoy destination station not registered: %s/%s" % [String(c.destination), String(c.destination_station)]
		return false
	var status := int(_sim.order_move_to_station(_token, ship_id, dest_station, int(c.trip), 0))
	if status != 0:
		last_error = "order_move_to_station(convoy): " + String(_sim.get_last_error())
		return false
	return true


## 同站离泊排队：先登记订单时刻，按站轮流间隔在后续 tick 下发；避免多艘船同 tick 共用唯一出港点。
func _schedule_convoy_order(c: ConvoyState, from_tick: int = -1) -> bool:
	if c == null or c.id.is_empty():
		return false
	var key := "convoy:%s" % String(c.id)
	if _pending_orders.has(key):
		return true
	var station_key := "%s|%s" % [String(c.well), String(c.station)]
	var base_tick := from_tick if from_tick >= 0 else _last_tick + 1
	var not_before := maxi(base_tick, int(_depart_cursor.get(station_key, 0)))
	_pending_orders[key] = [not_before, station_key]
	_depart_cursor[station_key] = not_before + CONVOY_DEPART_SPACING_TICKS
	return true


## 每个权威 tick 在下发前把到号订单交给原生世界；重复派单/已离泊/已取消的待发订单安全丢弃。
func _flush_convoy_orders(state: Object, abs_tick: int) -> void:
	if _pending_orders.is_empty():
		return
	var fleet: Variant = state.get("economy")
	if fleet == null or fleet.get("fleet") == null or not fleet.get("fleet").get("ships") is Dictionary:
		_pending_orders.clear()
		return
	var ships: Dictionary = fleet.get("fleet").get("ships")
	var ready: Array = []
	for raw_key: Variant in _pending_orders.keys():
		var row: Array = _pending_orders[raw_key]
		if int(row[0]) <= abs_tick:
			ready.append([int(row[0]), String(raw_key)])
	ready.sort_custom(func(a: Array, b: Array) -> bool:
		return a[0] < b[0] if a[0] != b[0] else a[1] < b[1])
	for item: Array in ready:
		var key: String = item[1]
		if not _pending_orders.has(key):
			continue
		_pending_orders.erase(key)
		var c := ships.get(StringName(key.substr(7))) as ConvoyState
		if c == null or int(c.phase) != ConvoyState.Phase.OUTBOUND:
			continue
		var ship_id := int(_ship_ids.get(key, 0))
		if ship_id <= 0:
			continue
		var info: Dictionary = _sim.ship_info(ship_id)
		if info.is_empty() or String(info.get("location", "")) == "transit":
			continue
		if int(info.get("order_phase", 0)) in [1, 2, 3, 4]:
			continue
		_issue_convoy_order(c, ship_id)


## 批量预取原生舰船信息：读档/恢复后 _convoy_native_info 为空时用一次 ships_dense 代替逐舰 ship_info。
func _prefetch_convoy_native_info(keys: Array, ships: Dictionary) -> void:
	if not _available or _sim == null or not _sim.has_method("ships_dense"):
		return
	if keys.size() <= 64 or _convoy_native_info.size() * 2 >= keys.size():
		return
	var ids := PackedInt64Array()
	var key_list: Array = []
	var gone_empty := _ship_gone.is_empty()
	for raw_key: Variant in keys:
		var c: ConvoyState = ships.get(raw_key) as ConvoyState
		if c == null:
			continue
		var phase := int(c.phase)
		if phase != ConvoyState.Phase.DOCKED and phase != ConvoyState.Phase.OUTBOUND:
			continue
		var sid := int(_convoy_ship_ids.get(raw_key, 0))
		if sid <= 0:
			continue
		if c.native_gone:
			continue
		ids.append(sid)
		key_list.append(raw_key)
	if ids.is_empty():
		return
	var dense: Dictionary = _sim.ships_dense(ids)
	var locs: PackedInt32Array = dense.get("loc", PackedInt32Array())
	var wells: PackedInt64Array = dense.get("well", PackedInt64Array())
	var stations: PackedInt64Array = dense.get("station", PackedInt64Array())
	var xs: PackedFloat64Array = dense.get("x", PackedFloat64Array())
	var ys: PackedFloat64Array = dense.get("y", PackedFloat64Array())
	var vxs: PackedFloat64Array = dense.get("vx", PackedFloat64Array())
	var vys: PackedFloat64Array = dense.get("vy", PackedFloat64Array())
	var arrives: PackedInt64Array = dense.get("arrive_tick", PackedInt64Array())
	var traj_ends: PackedInt64Array = dense.get("trajectory_end_tick", PackedInt64Array())
	if locs.size() != ids.size():
		return
	var added := false
	for i in ids.size():
		var raw_key: Variant = key_list[i]
		var key := String(_convoy_key_cache.get(raw_key, ""))
		if key.is_empty():
			key = "convoy:%s" % String(raw_key)
			_convoy_key_cache[raw_key] = key
		var loc_int := locs[i]
		if loc_int == 0:
			# 原生查无此舰（缺失/未登记）：不写入缓存，主循环回退 ship_info/重新登记路径，保持原语义。
			continue
		var loc := "none"
		if loc_int == 1:
			loc = "berth"
		elif loc_int == 2:
			loc = "flying"
		elif loc_int == 3:
			loc = "transit"
		_convoy_native_info[key] = [loc, int(wells[i]), int(stations[i]), xs[i], ys[i], vxs[i], vys[i],
			int(arrives[i]), int(traj_ends[i])]
		added = true
	if added:
		_flying_orgs_dirty = true


func _sync_convoys(state: Object, pre_advance: bool, abs_tick: int = -1) -> void:
	if not _convoy_authority:
		return
	var fleet: Variant = state.get("economy")
	if fleet == null or fleet.get("fleet") == null or not fleet.get("fleet").get("ships") is Dictionary:
		return
	var ships: Dictionary = fleet.get("fleet").get("ships")
	var size_now := ships.size()
	var full_scan := _convoy_force_full_scan or _convoy_keys_count_snapshot < 0 or size_now != _convoy_keys_count_snapshot
	if not full_scan and abs_tick > 0:
		if _convoy_last_sync_tick > 0 and abs_tick - _convoy_last_sync_tick > 1:
			full_scan = true
		elif _convoy_last_full_scan_tick > 0 and abs_tick - _convoy_last_full_scan_tick >= 600:
			full_scan = true
	if not full_scan and _convoy_dirty_keys.is_empty():
		if abs_tick > 0:
			_convoy_last_sync_tick = abs_tick
		return
	var keys: Array
	if full_scan:
		if _convoy_force_full_scan or _convoy_keys_count_snapshot != size_now or _convoy_sorted_keys.size() != size_now \
				or _convoy_scan_rows.size() != size_now:
			keys = ships.keys()
			keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
			_convoy_sorted_keys = keys.duplicate()
			_convoy_scan_rows.clear()
			_convoy_scan_cache.clear()
			for rk: Variant in keys:
				var cc: ConvoyState = ships.get(rk) as ConvoyState
				var kk: String = String(_convoy_key_cache.get(rk, ""))
				if kk.is_empty():
					kk = "convoy:%s" % String(rk)
					_convoy_key_cache[rk] = kk
				var sid0 := int(_convoy_ship_ids.get(rk, 0))
				var ph0 := int(_convoy_phase_cache.get(kk, -999))
				var sig0: Variant = _convoy_sync_sig.get(kk)
				var row0: Array = [cc, kk, ph0, sig0, sid0, rk]
				_convoy_scan_rows.append(row0)
				_convoy_scan_cache[rk] = row0
		else:
			keys = _convoy_sorted_keys
		_convoy_keys_count_snapshot = size_now
		_convoy_dirty_keys.clear()
		_convoy_force_full_scan = false
		if abs_tick > 0:
			_convoy_last_full_scan_tick = abs_tick
		_prefetch_convoy_native_info(keys, ships)
	else:
		keys = _convoy_dirty_keys.keys()
		keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		_convoy_dirty_keys.clear()
	if abs_tick > 0:
		_convoy_last_sync_tick = abs_tick
	var scan_rows: Array = _convoy_scan_rows if full_scan else []
	for idx in keys.size():
		var raw_key: Variant = keys[idx]
		var row: Array = scan_rows[idx] if full_scan else []
		var c: ConvoyState
		var key: String
		var phase: int
		var ship_id: int
		if full_scan:
			c = row[0] as ConvoyState
			if c == null:
				continue
			key = String(row[1])
			phase = int(c.phase)
			ship_id = int(row[4])
		else:
			c = ships.get(raw_key) as ConvoyState
			if c == null:
				continue
			key = String(_convoy_key_cache.get(raw_key, ""))
			if key.is_empty():
				key = "convoy:%s" % String(raw_key)
				_convoy_key_cache[raw_key] = key
			phase = int(c.phase)
			ship_id = int(_convoy_ship_ids.get(raw_key, 0))
		if ship_id <= 0 or c.native_gone:
			# 新商船或重建后的船：按当前状态登记（重建阶段不登记，回到 DOCKED 后登记）。
			if phase == ConvoyState.Phase.DOCKED or (ship_id <= 0 and phase != ConvoyState.Phase.REBUILD):
				var registered := _register_convoy_ship(state, c)
				# 派单时泊位暂满等原因未能登记、后续补登记的离港船，必须补发调船订单，避免停在泊位永不出发。
				if registered > 0 and phase == ConvoyState.Phase.OUTBOUND:
					var fresh: Dictionary = _sim.ship_info(registered)
					if String(fresh.get("location", "")) == "berth" and not _pending_orders.has(key):
						_schedule_convoy_order(c)
				if full_scan and not row.is_empty():
					row[4] = int(_convoy_ship_ids.get(raw_key, 0))
					row[2] = int(_convoy_phase_cache.get(key, phase))
					row[3] = _convoy_sync_sig.get(key)
			continue
		var cached_phase := int(row[2]) if full_scan else int(_convoy_phase_cache.get(key, -999))
		if cached_phase != phase:
			_convoy_phase_cache[key] = phase
			if full_scan:
				row[2] = phase
			else:
				var rp: Variant = _convoy_scan_cache.get(raw_key)
				if rp is Array:
					var rpa: Array = rp
					rpa[2] = phase
					rpa[4] = ship_id
			var old_active := cached_phase == ConvoyState.Phase.OUTBOUND or cached_phase == ConvoyState.Phase.JUMPING or cached_phase == ConvoyState.Phase.INBOUND
			var new_active := phase == ConvoyState.Phase.OUTBOUND or phase == ConvoyState.Phase.JUMPING or phase == ConvoyState.Phase.INBOUND
			if new_active and not old_active:
				_active_convoy_add(ship_id, c)
			elif old_active and not new_active:
				_active_convoy_remove(ship_id, c)
			_flying_orgs_dirty = true
		if not pre_advance:
			continue
		if phase != ConvoyState.Phase.DOCKED and phase != ConvoyState.Phase.OUTBOUND:
			continue
		var cached_sig: Variant = row[3] if full_scan else _convoy_sync_sig.get(key)
		if cached_sig is Array and (cached_sig as Array).size() >= 6:
			var cs: Array = cached_sig
			if int(cs[0]) == phase and cs[1] == c.well and cs[2] == c.station and cs[3] == c.origin \
					and cs[4] == c.origin_station and cs[5] == c.company:
				continue
		var new_sig := _convoy_sig(c)
		_convoy_sync_sig[key] = new_sig
		if full_scan:
			row[3] = new_sig
		else:
			var rs: Variant = _convoy_scan_cache.get(raw_key)
			if rs is Array:
				var rsa: Array = rs
				rsa[2] = phase
				rsa[3] = new_sig
				rsa[4] = ship_id
		_flying_orgs_dirty = true
		var cache_v: Variant = _convoy_native_info.get(key)
		var cache: Array
		if cache_v is Array and not (cache_v as Array).is_empty():
			cache = cache_v
		else:
			var raw_info: Dictionary = _sim.ship_info(ship_id)
			if raw_info.is_empty():
				if phase == ConvoyState.Phase.DOCKED:
					_register_convoy_ship(state, c)
				continue
			_store_convoy_info_dict(key, raw_info)
			cache = _convoy_native_info[key]
		var location := String(cache[CI_LOC])
		if phase == ConvoyState.Phase.DOCKED and not c.station.is_empty() and location == "berth":
			# 外部（存档夹具/维修）把靠泊商船改到别的井或泊位：按权威 ConvoyState 泊位重建镜像，不移动飞行中的船。
			var want_station := _station_int(c.well, c.station)
			if want_station > 0 and int(cache[CI_STATION]) != want_station:
				_issue(int(_sim.destroy_ship(_token, ship_id)), "convoy_reconcile_berth")
				_register_convoy_ship(state, c)
		elif phase == ConvoyState.Phase.OUTBOUND and location == "berth":
			# 派单后尚未离港：若权威记录把起运泊位放在别的井/站（如外部重置到分站），先在正确泊位重建镜像并重新下发订单。
			var origin_station := _station_int(c.origin, c.origin_station)
			if origin_station <= 0:
				origin_station = _station_int(c.well, c.station)
			if origin_station > 0 and int(cache[CI_STATION]) != origin_station:
				_issue(int(_sim.destroy_ship(_token, ship_id)), "convoy_reconcile_origin")
				var rebuilt := _register_convoy_ship(state, c)
				if rebuilt > 0:
					_schedule_convoy_order(c)
			elif not _pending_orders.has(key):
				# 读档/外部同步后泊位船处于 OUTBOUND 但原生没有活动订单时补排队，避免永远停在泊位。
				var raw_now: Dictionary = _sim.ship_info(ship_id)
				if not raw_now.is_empty() and String(raw_now.get("location", "")) == "berth" \
						and int(raw_now.get("order_phase", 0)) in [0, 5, 6]:
					_schedule_convoy_order(c)

func _sync_defense(state: Object, initial: bool = false) -> void:
	var defense: Variant = state.get("defense")
	if defense == null or not defense is Object or not (defense is Object):
		return
	var rows: Variant = defense.get("ships")
	if not (rows is Dictionary):
		return
	var sids: Array = (rows as Dictionary).keys()
	sids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for raw_sid: Variant in sids:
		var sid := StringName(String(raw_sid))
		var row: Dictionary = rows[raw_sid]
		var key := "defense:%s" % String(sid)
		var state_name := String(row.get("state", ""))
		var well_id := StringName(String(row.get("well", "")))
		var station_id := StringName(String(row.get("station", "")))
		# 持久装配绑定（旧记录按组织类型/舰种补写）；原生 L3 预测的 weapon_reach 与宿主真实装配一致。
		# 缓存按 (loadout_id 原值, org, class) 命中，未变化时不重复 normalize/weapon_reach 查表。
		var org_id := StringName(String(row.get("org", &"")))
		var ship_class: Variant = row.get("class", &"")
		var raw_loadout: Variant = row.get("loadout_id", &"")
		var cached: Array = _defense_loadout_cache.get(key, [])
		var loadout_id: StringName
		var weapon_reach := 0.0
		if not cached.is_empty() and cached[0] == raw_loadout and cached[1] == org_id and cached[2] == ship_class:
			loadout_id = cached[3]
			weapon_reach = float(cached[4])
		else:
			if (defense as Object).has_method(&"ensure_ship_loadout"):
				loadout_id = StringName(String(defense.call(&"ensure_ship_loadout", sid)))
			else:
				var org_kind: Variant = defense.call(&"org", org_id).get("kind", &"") \
					if (defense as Object).has_method(&"org") else &""
				loadout_id = _ShipLoadouts.normalize_id(raw_loadout, org_kind, ship_class)
			weapon_reach = _ShipLoadouts.weapon_reach(loadout_id)
			_defense_loadout_cache[key] = [row.get("loadout_id", raw_loadout), org_id, ship_class, loadout_id, weapon_reach]
		var sig := [state_name, String(well_id), String(station_id), String(loadout_id)]
		if _defense_rows.get(key, []) == sig and not initial:
			continue
		_defense_rows[key] = sig
		_flying_orgs_dirty = true
		var terminal := state_name in ["destroyed", "lost"]
		if terminal:
			var dead_id := int(_ship_ids.get(key, 0))
			if dead_id > 0 and not _sim.ship_info(dead_id).is_empty():
				_issue(int(_sim.destroy_ship(_token, dead_id)), "defense_ship_destroyed")
				_ship_gone[key] = true
			continue
		var stationed := state_name in ["station", "docked", "repair", "disabled", "surrender"]
		var desired_station := _station_int(well_id, station_id) if stationed else 0
		if not _ship_ids.has(key) or bool(_ship_gone.get(key, false)) or _sim.ship_info(int(_ship_ids.get(key, 0))).is_empty():
			var pos := Vector2.ZERO
			if desired_station > 0:
				pos = Vector2.ZERO
			var org_id_native := _remember_org(row.get("org", &""))
			var new_id := _register_ship_native(key, org_id_native, well_id, station_id, desired_station > 0, pos, Vector2.ZERO,
				DEFENSE_CRUISE, true, weapon_reach)
			if new_id > 0:
				_ship_gone.erase(key)
				_ensure_dedicated_pilot(key, new_id)
			continue
		var ship_id := int(_ship_ids[key])
		var info: Dictionary = _sim.ship_info(ship_id)
		var location := String(info.get("location", ""))
		# 已有原生舰：装配绑定变化时同步 profile 的 weapon_reach（预测与宿主接触包络一致）。
		var profile_now: Dictionary = info.get("profile", {}) if info.get("profile", null) is Dictionary else {}
		if absf(float(profile_now.get("weapon_reach", 0.0)) - weapon_reach) > 0.001:
			_issue(int(_sim.update_ship_profile(_token, ship_id, {"weapon_reach": weapon_reach})), "defense_profile:" + key)
		if desired_station > 0:
			if location == "berth" and int(info.get("station", 0)) == desired_station:
				continue
			if location == "transit":
				continue
			_issue(int(_sim.order_move_to_station(_token, ship_id, desired_station, 0, 0)), "defense_move:" + key)
			_flying_orgs_dirty = true
		else:
			if location == "berth":
				_issue(int(_sim.order_undock(_token, ship_id, 0)), "defense_undock:" + key)
				_flying_orgs_dirty = true
			# 飞行中/航道中的井变化由 RpgDefense 军令与战斗宿主负责；镜像只跟随 state/station 变化下发动作。


## 把实际关系（RpgDefense.relation_check）同步为原生 L3 接触预警的敌对组织对。
## 只对同井共同出现的组织求值：任一方向存在合法攻击许可且不存在停战/互保等硬禁令才算可能开火；
## 距离由原生预测按实际航迹/感知/武器范围判定，不按“井里有海盗/敌舰”常驻 L2。
func _hostility_dynamic_sig(state: Object, defense: Variant) -> String:
	var parts: PackedStringArray = []
	if defense != null and defense is Object:
		var rows: Variant = (defense as Object).get("ships")
		if rows is Dictionary:
			var sids: Array = (rows as Dictionary).keys()
			sids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
			for raw_sid: Variant in sids:
				var sid := StringName(String(raw_sid))
				var row: Dictionary = rows[raw_sid]
				var st := String(row.get("state", ""))
				if st in ["destroyed", "lost", "surrender", "disabled"]:
					parts.append("%s|off" % String(sid))
					continue
				var native_id := int(_ship_ids.get("defense:%s" % String(sid), 0))
				var loc := ""
				var well_native := 0
				if native_id > 0:
					var info: Dictionary = _sim.ship_info(native_id)
					loc = String(info.get("location", ""))
					well_native = int(info.get("well", 0))
				parts.append("%s|%s|%d|%s" % [String(sid), loc, well_native, String(row.get("org", &""))])
	var active: Variant = state.get("active_ship_id")
	if active is StringName and not String(active).is_empty():
		var pkey := "player:%s" % String(active)
		var pn := int(_ship_ids.get(pkey, 0))
		var ploc := ""
		var pwell := 0
		if pn > 0:
			var pinfo: Dictionary = _sim.ship_info(pn)
			ploc = String(pinfo.get("location", ""))
			pwell = int(pinfo.get("well", 0))
		parts.append("player|%s|%d" % [ploc, pwell])
	return ",".join(parts)

func _sync_hostility(state: Object) -> void:
	if not _available or _sim == null or _token == 0:
		return
	var defense: Variant = state.get("defense")
	if defense == null or not (defense is Object) or not (defense as Object).has_method(&"relation_check"):
		return
	var revision := int((defense as Object).call(&"relation_revision")) if (defense as Object).has_method(&"relation_revision") else 0
	var dyn_sig := _hostility_dynamic_sig(state, defense)
	if dyn_sig != _hostility_dyn_sig:
		_hostility_dyn_sig = dyn_sig
		_flying_orgs_dirty = true
	if not _flying_orgs_dirty and revision == _hostility_revision:
		return
	var per_well := _flying_orgs_by_well(state)
	# 站点是静态对象：同井有在航组织时一并参与船-站接触判定。
	for raw_well: Variant in per_well.keys():
		var well_id := StringName(String(raw_well))
		var def: Variant = state.call(&"get_well", well_id) if state.has_method(&"get_well") else null
		if def == null:
			continue
		var rows: Dictionary = per_well[raw_well]
		for station: Variant in def.stations:
			if station == null:
				continue
			var company := StringName(station.company_id)
			if not company.is_empty():
				rows[company] = true
	# 同井组织签名（含关系版本）：无变化时跳过，避免每 tick 重算/标脏 L3 预测。
	var sig_parts: PackedStringArray = []
	var well_keys: Array = per_well.keys()
	well_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for raw_well: Variant in well_keys:
		var orgs: Dictionary = per_well[raw_well]
		var org_keys: Array = orgs.keys()
		org_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for raw_org: Variant in org_keys:
			sig_parts.append("%s|%s" % [String(raw_well), String(raw_org)])
	var sig := "v%d;%s" % [revision, ",".join(sig_parts)]
	if sig == _hostility_sig and revision == _hostility_revision:
		_flying_orgs_dirty = false
		return
	var desired: Dictionary = {}
	for raw_well: Variant in well_keys:
		var well_id := StringName(String(raw_well))
		var orgs: Dictionary = per_well[raw_well]
		var org_keys: Array = orgs.keys()
		org_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for i in range(org_keys.size()):
			var a_key := StringName(String(org_keys[i]))
			var a_id := _remember_org(a_key)
			var a_class := _hostility_target_class(state, defense, a_key)
			for j in range(i + 1, org_keys.size()):
				var b_key := StringName(String(org_keys[j]))
				var b_id := _remember_org(b_key)
				if a_id == b_id:
					continue
				var b_class := _hostility_target_class(state, defense, b_key)
				var dec_ab: Variant = defense.call(&"relation_check", state, "attack", a_key, b_key, well_id,
					{"target_class": b_class})
				var dec_ba: Variant = defense.call(&"relation_check", state, "attack", b_key, a_key, well_id,
					{"target_class": a_class})
				var ab: Dictionary = dec_ab if dec_ab is Dictionary else {}
				var ba: Dictionary = dec_ba if dec_ba is Dictionary else {}
				# 硬禁令（停战/互不攻击/剧情保护/同方）优先：任一方向被禁止则整对不进入预警。
				if bool(ab.get("prohibition", false)) or bool(ba.get("prohibition", false)):
					continue
				if not (bool(ab.get("allowed", false)) or bool(ba.get("allowed", false))):
					continue
				var lo := mini(a_id, b_id)
				var hi := maxi(a_id, b_id)
				desired["%d:%d" % [lo, hi]] = [lo, hi]
	# 只下发差异，避免重复 set_hostility 让全部 L3 井变脏。
	var ok := true
	for raw_key: Variant in _hostility_pairs.keys():
		if desired.has(raw_key):
			continue
		var ids: Array = _hostility_pairs[raw_key]
		if not _issue(int(_sim.set_hostility(_token, int(ids[0]), int(ids[1]), false)), "set_hostility_off"):
			ok = false
			continue
		_hostility_pairs.erase(raw_key)
	for raw_key: Variant in desired.keys():
		if _hostility_pairs.has(raw_key):
			continue
		var ids2: Array = desired[raw_key]
		if not _issue(int(_sim.set_hostility(_token, int(ids2[0]), int(ids2[1]), true)), "set_hostility_on"):
			ok = false
			continue
		_hostility_pairs[raw_key] = ids2.duplicate()
	if ok:
		_hostility_revision = revision
		_hostility_sig = sig
		_flying_orgs_dirty = false


func _hostility_target_class(state: Object, defense: Variant, actor: StringName) -> StringName:
	if defense != null and defense is Object and (defense as Object).has_method(&"target_class_of"):
		var raw: Variant = defense.call(&"target_class_of", state, actor)
		return StringName(String(raw))
	return &""


## 当前有在航舰船的井 → 组织集合（直接读原生在航名册的 (well,org) 去重对；旧库回退逐舰查询）。
func _flying_orgs_by_well(state: Object) -> Dictionary:
	var per_well: Dictionary = {}
	if _sim != null and _sim.has_method("active_well_org_pairs"):
		var pairs: Dictionary = _sim.active_well_org_pairs()
		var wells: PackedInt64Array = pairs.get("wells", PackedInt64Array())
		var orgs: PackedInt64Array = pairs.get("orgs", PackedInt64Array())
		for i in wells.size():
			var well_id := StringName(String(_well_names.get(int(wells[i]), &"")))
			var org_val: Variant = _org_names.get(int(orgs[i]), null)
			if well_id.is_empty() or org_val == null:
				continue
			_add_well_org(per_well, well_id, StringName(org_val))
		return per_well
	var fleet: Variant = state.get("economy")
	if fleet != null and fleet.get("fleet") != null and fleet.get("fleet").get("ships") is Dictionary:
		var convoys: Dictionary = fleet.get("fleet").get("ships")
		for raw_key: Variant in convoys.keys():
			var c: ConvoyState = convoys[raw_key] as ConvoyState
			if c == null or not c.airborne():
				continue
			var key := "convoy:%s" % String(raw_key)
			var cache: Array = _convoy_native_info.get(key, [])
			if cache.is_empty():
				var ship_id := int(_ship_ids.get(key, 0))
				if ship_id <= 0:
					continue
				var raw_info: Dictionary = _sim.ship_info(ship_id)
				if raw_info.is_empty():
					continue
				_store_convoy_info_dict(key, raw_info)
				cache = _convoy_native_info[key]
			if String(cache[CI_LOC]) != "flying":
				continue
			var well_id := StringName(String(_well_names.get(int(cache[CI_WELL]), &"")))
			if not well_id.is_empty() and not c.company.is_empty():
				_add_well_org(per_well, well_id, c.company)
	var defense: Variant = state.get("defense")
	if defense != null and defense is Object and (defense as Object).get("ships") is Dictionary:
		var rows: Dictionary = (defense as Object).get("ships")
		for raw_sid: Variant in rows.keys():
			var row: Dictionary = rows[raw_sid] as Dictionary
			var st := StringName(row.get("state", &""))
			if st in [&"destroyed", &"lost", &"surrender", &"disabled"]:
				continue
			var info2 := ship_info_for("defense:%s" % String(raw_sid))
			if String(info2.get("location", "")) != "flying":
				continue
			var well_id2 := StringName(String(_well_names.get(int(info2.get("well", 0)), &"")))
			var org_id := StringName(row.get("org", &""))
			if not well_id2.is_empty() and not org_id.is_empty():
				_add_well_org(per_well, well_id2, org_id)
	var active: Variant = state.get("active_ship_id")
	if active is StringName and not String(active).is_empty():
		var pinfo := ship_info_for("player:%s" % String(active))
		if String(pinfo.get("location", "")) == "flying":
			var pwell := StringName(String(_well_names.get(int(pinfo.get("well", 0)), &"")))
			if not pwell.is_empty():
				_add_well_org(per_well, pwell, &"player")
	return per_well


func _add_well_org(per_well: Dictionary, well_id: StringName, org_id: StringName) -> void:
	var key := String(well_id)
	if not per_well.has(key):
		per_well[key] = {}
	(per_well[key] as Dictionary)[org_id] = true


func _sync_player_space(state: Object) -> void:
	if not _available or _token == 0:
		return
	var target_well := 0
	var docked: Variant = state.get("docked_station_id")
	if docked is StringName and String(docked).is_empty():
		target_well = _well_int(state.get("current_well_id"))
	if target_well == _last_player_well:
		return
	_flying_orgs_dirty = true
	if _last_player_well > 0:
		_issue(int(_sim.set_space_player(_token, _last_player_well, PLAYER_SPACE_ID, false)), "set_space_player")
	if target_well > 0:
		_issue(int(_sim.set_space_player(_token, target_well, PLAYER_SPACE_ID, true)), "set_space_player")
	_last_player_well = target_well


func _convoy_of_ship(ship_id: int) -> ConvoyState:
	var key := String(_ship_keys.get(ship_id, ""))
	if not key.begins_with("convoy:"):
		return null
	var state := _state()
	if state == null or state.economy == null or state.economy.fleet == null:
		return null
	return state.economy.fleet.ships.get(StringName(key.substr(7))) as ConvoyState


func _process_events(state: Object, report: Dictionary, abs_tick: int) -> void:
	var events: Variant = report.get("events", [])
	if not (events is Array):
		return
	for raw: Variant in (events as Array):
		if not (raw is Dictionary):
			continue
		var event: Dictionary = raw
		var kind := String(event.get("kind", ""))
		var ship_id := int(event.get("ship", 0))
		var key := String(_ship_keys.get(ship_id, ""))
		if not key.begins_with("convoy:"):
			continue
		var c: ConvoyState = _convoy_of_ship(ship_id)
		if c == null:
			continue
		_convoy_dirty_keys[StringName(key.substr(7))] = true
		if kind in ["ship_undocked", "jump_started", "jump_arrived", "ship_docked", "order_blocked"]:
			_flying_orgs_dirty = true
			_convoy_native_info.erase(key)
			_convoy_phase_cache.erase(key)
		match kind:
			"ship_undocked":
				if int(c.phase) == ConvoyState.Phase.OUTBOUND:
					c.status = "航行中"
			"jump_started":
				# 真实进入星门航道：OUTBOUND → JUMPING（UI/存档与旧路径阶段一致），抵达由 jump_arrived 提交。
				if int(c.phase) == ConvoyState.Phase.OUTBOUND:
					c.phase = ConvoyState.Phase.JUMPING
					c.remaining = maxf(1.0, float(int(event.get("amount", abs_tick)) - abs_tick) / 60.0)
			"jump_arrived":
				var to_well := StringName(String(_well_names.get(int(event.get("well", 0)), c.destination)))
				if not to_well.is_empty() and to_well == c.destination and int(c.phase) in [ConvoyState.Phase.OUTBOUND, ConvoyState.Phase.JUMPING]:
					c.well = to_well
					c.phase = ConvoyState.Phase.INBOUND
					c.remaining = ConvoyState.LEG
			"ship_docked":
				var station_native := int(event.get("station", 0))
				var parts: Variant = _station_keys.get(station_native, [])
				var dock_well := StringName(String(parts[0])) if parts is Array and (parts as Array).size() > 0 else c.well
				var dock_station := StringName(String(parts[1])) if parts is Array and (parts as Array).size() > 1 else &""
				if dock_station == c.destination_station and dock_well == c.destination and int(c.phase) == ConvoyState.Phase.OUTBOUND:
					c.well = dock_well
					c.phase = ConvoyState.Phase.INBOUND
				# 真实靠泊后由 ConvoySimulation.arrive 计算结算并回到 DOCKED/REBUILD。
				if int(c.phase) == ConvoyState.Phase.INBOUND:
					var fleet: Variant = state.get("economy").get("fleet") if state.get("economy") != null else null
					if fleet != null and fleet.has_method("arrive"):
						fleet.call("arrive", state, c, c.trip, ConvoyState.Phase.INBOUND)
					var phase_after := int(c.phase)
					if phase_after != ConvoyState.Phase.OUTBOUND and phase_after != ConvoyState.Phase.JUMPING \
							and phase_after != ConvoyState.Phase.INBOUND:
						_active_convoy_remove(ship_id, c)
			"order_blocked":
				if int(c.phase) == ConvoyState.Phase.OUTBOUND:
					c.status = "等待航路"
			_:
				pass


func _active_convoy_add(ship_id: int, c: ConvoyState) -> void:
	if _active_convoys_dirty or c == null or ship_id <= 0:
		return
	if _active_convoy_refs.has(c):
		return
	_active_convoy_ids.append(ship_id)
	_active_convoy_refs.append(c)


func _active_convoy_remove(ship_id: int, c: ConvoyState) -> void:
	if _active_convoys_dirty:
		return
	var idx := _active_convoy_refs.find(c) if c != null else -1
	if idx < 0 and ship_id > 0:
		idx = _active_convoy_ids.find(ship_id)
	if idx >= 0:
		_active_convoy_refs.remove_at(idx)
		_active_convoy_ids.remove_at(idx)


func _rebuild_active_convoys(state: Object) -> void:
	_active_convoy_ids = PackedInt64Array()
	_active_convoy_refs.clear()
	_convoy_by_native.clear()
	var fleet: Variant = state.get("economy")
	if fleet != null and fleet.get("fleet") != null and fleet.get("fleet").get("ships") is Dictionary:
		var ships: Dictionary = fleet.get("fleet").get("ships")
		for raw_c: Variant in ships.values():
			var c: ConvoyState = raw_c as ConvoyState
			if c == null:
				continue
			var ship_id := int(_convoy_ship_ids.get(c.id, 0))
			if ship_id <= 0:
				continue
			var ph := int(c.phase)
			if ph == ConvoyState.Phase.OUTBOUND or ph == ConvoyState.Phase.JUMPING or ph == ConvoyState.Phase.INBOUND:
				_active_convoy_ids.append(ship_id)
				_active_convoy_refs.append(c)
	_active_convoys_dirty = false


func _post_sync_convoys(state: Object, abs_tick: int) -> void:
	if not _convoy_authority:
		return
	if _active_convoys_dirty:
		_rebuild_active_convoys(state)
	var count := _active_convoy_ids.size()
	if count == 0:
		return
	if not _sim.has_method("ships_dense"):
		# 旧原生库回退：逐舰 ship_info（新库使用稠密批量读，按输入顺序对齐）。
		var fleet0: Variant = state.get("economy")
		if fleet0 == null or fleet0.get("fleet") == null or not fleet0.get("fleet").get("ships") is Dictionary:
			return
		var ships0: Dictionary = fleet0.get("fleet").get("ships")
		for i in count:
			var c0: ConvoyState = _active_convoy_refs[i]
			if c0 == null or (not c0.airborne() and int(c0.phase) != ConvoyState.Phase.JUMPING):
				_active_convoys_dirty = true
				continue
			var info0: Dictionary = _sim.ship_info(int(_active_convoy_ids[i]))
			if info0.is_empty():
				continue
			if String(info0.get("location", "")) == "transit":
				c0.remaining = maxf(1.0, float(int(info0.get("arrive_tick", abs_tick)) - abs_tick) / 60.0)
			elif String(info0.get("location", "")) == "flying":
				c0.location = Vector2(float(info0.get("x", 0.0)), float(info0.get("y", 0.0)))
				c0.velocity = Vector2(float(info0.get("vx", 0.0)), float(info0.get("vy", 0.0)))
				var eta0 := int(info0.get("trajectory_end_tick", -1))
				if eta0 >= 0:
					c0.remaining = clampf(float(eta0 - abs_tick) / 60.0, 0.0, ConvoyState.LEG)
		return
	var dense: Dictionary
	if _sim.has_method("ships_motion_dense"):
		dense = _sim.ships_motion_dense(_active_convoy_ids)
	else:
		dense = _sim.ships_dense(_active_convoy_ids)
	var locs: PackedInt32Array = dense.get("loc", PackedInt32Array())
	var xs: PackedFloat64Array = dense.get("x", PackedFloat64Array())
	var ys: PackedFloat64Array = dense.get("y", PackedFloat64Array())
	var vxs: PackedFloat64Array = dense.get("vx", PackedFloat64Array())
	var vys: PackedFloat64Array = dense.get("vy", PackedFloat64Array())
	var arrives: PackedInt64Array = dense.get("arrive_tick", PackedInt64Array())
	var traj_ends: PackedInt64Array = dense.get("trajectory_end_tick", PackedInt64Array())
	if locs.size() != count:
		return
	for i in count:
		var c: ConvoyState = _active_convoy_refs[i]
		if c == null:
			_active_convoys_dirty = true
			continue
		var ph := int(c.phase)
		if ph != ConvoyState.Phase.OUTBOUND and ph != ConvoyState.Phase.INBOUND and ph != ConvoyState.Phase.JUMPING:
			_active_convoys_dirty = true
			continue
		var loc := locs[i]
		if loc == 3:
			c.remaining = maxf(1.0, float(arrives[i] - abs_tick) / 60.0)
		elif loc == 2:
			# 位置单一权威：L2/L3 的商船坐标与速度始终取原生权威值（L2 物理步后由战斗桥再回写当前步姿态）。
			c.location = Vector2(xs[i], ys[i])
			c.velocity = Vector2(vxs[i], vys[i])
			var eta := traj_ends[i]
			if eta >= 0:
				c.remaining = clampf(float(eta - abs_tick) / 60.0, 0.0, ConvoyState.LEG)


## 绝对 60Hz 整数步入口（唯一推进者）：同步外部事实 → 原生推进一次 → 事件回写 → 战斗服务按同一 tick 推进一步。
## 同一或更小 tick 幂等返回 0；返回原生状态码（无原生类时恒 0）。
func advance(s: Variant = null, abs_tick: int = 0) -> int:
	if s != null and s is Object:
		_state_ref = weakref(s)
	if abs_tick <= _last_tick:
		return 0
	_last_tick = abs_tick
	if not _available or _sim == null:
		return 0
	if s != null and s is Object:
		var state := s as Object
		_sync_player_space(state)
		if _convoy_authority:
			_sync_convoys(state, true, abs_tick)
			_flush_convoy_orders(state, abs_tick)
		_sync_authored_persons(state)
		_sync_defense(state)
		_sync_hostility(state)
	var report: Dictionary = _sim.advance(_token, abs_tick)
	var status := int(report.get("status", 0))
	if status == 5:
		# 写权令牌失效（例如外部恢复过快照）：重新获取一次，保持主线继续推进。
		_token = int(_sim.acquire_writer(WRITER_ID))
		if _token != 0:
			report = _sim.advance(_token, abs_tick)
			status = int(report.get("status", 0))
	if status == 0:
		_last_report = report
		if s != null and s is Object:
			_process_events(s as Object, report, abs_tick)
			_post_sync_convoys(s as Object, abs_tick)
	else:
		last_error = "advance: " + String(report.get("error", ""))
	# 战斗服务与原生世界共用同一绝对 tick：每个 tick 只在这里推进一次全部活动井宿主。
	var battle: Variant = _battle_of(s)
	if battle != null:
		battle.set("externally_driven", true)
		if battle.has_method("advance_clock"):
			battle.call("advance_clock", s, abs_tick)
	return status


func _battle_of(s: Variant) -> Variant:
	if s == null or not (s is Object):
		return null
	var state := s as Object
	var service: Variant = null
	if state.has_meta(&"battle"):
		service = state.get_meta(&"battle")
	if service == null:
		service = state.get("battle")
	if service == null or not (service is Object) or not is_instance_valid(service):
		return null
	return service


func last_report() -> Dictionary:
	return _last_report


func well_native_id(well_id: StringName) -> int:
	return _well_int(well_id)


func ship_native_id(key: String) -> int:
	return int(_ship_ids.get(key, 0))


func pilot_native_id(key: String) -> int:
	return int(_pilot_ids.get(key, 0))


func person_native_id(person_id: String) -> int:
	return int(_person_ids.get(person_id, 0))


func native_available() -> bool:
	return _available


func last_tick() -> int:
	return _last_tick


func native_simulation() -> Variant:
	return _sim


func writer_token() -> int:
	return _token


## 会话启用：商船离港/转泊/跨井/靠泊/损失由原生世界权威推进（由 RpgSession 新局与读档后调用）。
func enable_convoy_authority(enabled: bool = true) -> void:
	_convoy_authority = enabled


func convoy_authority_enabled() -> bool:
	return _convoy_authority


func manages_convoy(convoy_id: Variant) -> bool:
	if not _convoy_authority or not _available or _token == 0:
		return false
	var raw_id: StringName
	if convoy_id is StringName:
		raw_id = convoy_id
	else:
		raw_id = StringName(String(convoy_id))
	return _managed_convoy_ids.has(raw_id)


## 批量快速路径：ConvoySimulation.step 直接查表跳过原生接管商船，避免每游戏秒 4000 次函数调用/字符串拼接。
func managed_convoy_ids() -> Dictionary:
	if not _convoy_authority or not _available or _token == 0:
		return {}
	return _managed_convoy_ids


## ConvoySimulation.dispatch 完成扣款与航次字段后调用：只登记/下发调船订单，不直接改船位置。
## 离开泊位、航线、跃迁与靠泊都由原生世界在后续 tick 提交；失败时返回 false 由调用方记录状态。
func on_convoy_dispatched(s: Variant, c: ConvoyState) -> bool:
	if s == null or not (s is Object) or c == null or not _convoy_authority:
		return false
	if not _available or _token == 0:
		return false
	_state_ref = weakref(s)
	var key := "convoy:%s" % String(c.id)
	var ship_id := int(_ship_ids.get(key, 0))
	var info: Dictionary = _sim.ship_info(ship_id) if ship_id > 0 else {}
	if info.is_empty():
		ship_id = _register_convoy_ship(s as Object, c)
		if ship_id <= 0:
			return false
		info = _sim.ship_info(ship_id)
	if String(info.get("location", "")) == "transit":
		return false
	_convoy_dirty_keys[c.id] = true
	# 只排队，不直接下发：同站多船按间隔依次离泊，避免共用唯一出港点在物理宿主重叠互锁。
	var current_tick := _last_tick + 1
	if (s as Object).has_method(&"absolute_tick"):
		current_tick = int((s as Object).call(&"absolute_tick"))
	return _schedule_convoy_order(c, current_tick)


## 商船/舰船损失的唯一入口：先按真实船体状态记损失结算，再从原生世界移除（乘员转站内/井内救生舱）。
func report_ship_destroyed(s: Variant, key: String, cause: String = "combat") -> bool:
	if s == null or not (s is Object) or not _available or _token == 0:
		return false
	_state_ref = weakref(s)
	var state := s as Object
	var ship_id := int(_ship_ids.get(key, 0))
	if ship_id <= 0 or _sim.ship_info(ship_id).is_empty():
		return false
	if key.begins_with("convoy:"):
		var fleet: Variant = state.get("economy").get("fleet") if state.get("economy") != null else null
		if fleet == null:
			return false
		var c: ConvoyState = fleet.get("ships").get(StringName(key.substr(7))) as ConvoyState
		if c == null:
			return false
		if c.airborne():
			fleet.call("destroy", state, c, c.trip)
		if _sim.ship_info(ship_id).is_empty():
			return true
	var info: Dictionary = _sim.ship_info(ship_id)
	if String(info.get("location", "")) == "transit":
		# 航道中有乘员时核心拒绝直接销毁；先显式挂起再等待抵达，避免跨井重复攻击与乘员丢失。
		last_error = "cannot destroy ship with crew in transit: " + key
		return false
	var status := int(_sim.destroy_ship(_token, ship_id))
	if status != 0:
		last_error = "destroy_ship: " + String(_sim.get_last_error())
		return false
	_ship_gone[key] = true
	_convoy_native_info.erase(key)
	_convoy_sync_sig.erase(key)
	_convoy_phase_cache.erase(key)
	if key.begins_with("convoy:"):
		var destroyed_id := StringName(key.substr(7))
		_managed_convoy_ids.erase(destroyed_id)
		var destroyed_convoy: ConvoyState = null
		var destroyed_fleet: Variant = state.get("economy")
		if destroyed_fleet != null and destroyed_fleet.get("fleet") != null and destroyed_fleet.get("fleet").get("ships") is Dictionary:
			destroyed_convoy = destroyed_fleet.get("fleet").get("ships").get(destroyed_id) as ConvoyState
		if destroyed_convoy != null:
			destroyed_convoy.native_gone = true
		_active_convoy_remove(ship_id, destroyed_convoy)
	_defense_loadout_cache.erase(key)
	_flying_orgs_dirty = true
	if key.begins_with("defense:"):
		_defense_rows[key] = ["destroyed", "", ""]
	return true


## 站内休息：人物离开驾驶席进入站内房间并在 until_tick 醒来（旧休息事件到期按版本失效）。
func place_person_rest(s: Variant, person_id: String, station_id: StringName, room: int, until_tick: int) -> bool:
	if s == null or not (s is Object) or not _available:
		return false
	_state_ref = weakref(s)
	var native_pid := int(_person_ids.get(person_id, 0))
	if native_pid <= 0:
		return false
	var station_native := _station_for(station_id)
	if station_native <= 0:
		last_error = "unknown station: " + String(station_id)
		return false
	var status := int(_sim.person_go_rest(_token, native_pid, station_native, room, until_tick))
	if status != 0:
		last_error = "person_go_rest: " + String(_sim.get_last_error())
		return false
	return true


## 召回站内人员回指定舰船（as_pilot 时占用驾驶席）；原休息事件因活动版本递增而失效。
func recall_person(s: Variant, person_id: String, ship_key: String, as_pilot: bool = true) -> bool:
	if s == null or not (s is Object) or not _available:
		return false
	_state_ref = weakref(s)
	var native_pid := int(_person_ids.get(person_id, 0))
	var ship_id := int(_ship_ids.get(ship_key, 0))
	if native_pid <= 0 or ship_id <= 0:
		return false
	var status := int(_sim.recall_person(_token, native_pid, ship_id, as_pilot))
	if status != 0:
		last_error = "recall_person: " + String(_sim.get_last_error())
		return false
	_person_owner[person_id] = ship_key
	if as_pilot:
		_pilot_ids[ship_key] = native_pid
	return true


## 只读实时位置查询（不推进/不唤醒）：返回原生 person_info；供联系人/其他模块读取已登记人物。
func person_info(person_id: String) -> Dictionary:
	var native_pid := int(_person_ids.get(person_id, 0))
	if not _available or _sim == null or native_pid <= 0:
		return {}
	var raw: Variant = _sim.person_info(native_pid)
	return raw if raw is Dictionary else {}


func ship_info_for(key: String) -> Dictionary:
	var ship_id := int(_ship_ids.get(key, 0))
	if not _available or _sim == null or ship_id <= 0:
		return {}
	var raw: Variant = _sim.ship_info(ship_id)
	return raw if raw is Dictionary else {}


func ship_key_for_native_id(ship_id: int) -> String:
	return String(_ship_keys.get(ship_id, ""))


## 批量物理姿态写回（同一 writer token；全部校验通过才提交，失败不留下半更新）。
func write_ship_poses(ids: PackedInt64Array, xs: PackedFloat64Array, ys: PackedFloat64Array,
		vxs: PackedFloat64Array, vys: PackedFloat64Array) -> int:
	if not _available or _sim == null or _token == 0:
		last_error = "write_ship_poses: native world unavailable"
		return 4
	if not _sim.has_method("set_ship_poses_batch"):
		last_error = "write_ship_poses: batch API unavailable"
		return 4
	var status := int(_sim.set_ship_poses_batch(_token, ids, xs, ys, vxs, vys))
	if status != 0:
		_issue(status, "set_ship_poses_batch")
	return status


## 按井物理层在航名册/事实（供战斗桥按井批量读取，避免全世界逐舰 ship_info）。
## 返回并行 Packed 数组 + keys/actors/roles；井为 L3 时（默认 max_layer=2）返回空名册。
func well_managed_facts(well_id: StringName, max_layer: int = 2) -> Dictionary:
	if not _available or _sim == null or _token == 0:
		return {}
	var wid := _well_int(well_id)
	if wid <= 0 or not _sim.has_method("well_ships_dense"):
		return {}
	var dense: Dictionary = _sim.well_ships_dense(wid, max_layer)
	if dense.is_empty():
		_issue(int(_sim.get_last_status()), "well_ships_dense")
		return {}
	var ids: PackedInt64Array = dense.get("ids", PackedInt64Array())
	var orgs: PackedInt64Array = dense.get("org", PackedInt64Array())
	var keys: Array = []
	var actors: Array = []
	var roles: Array = []
	var st := _state()
	var defense_rows: Variant = st.defense.ships if st != null and st.defense != null else {}
	var defense_svc: Variant = st.defense if st != null else null
	for i in ids.size():
		var key := String(_ship_keys.get(int(ids[i]), ""))
		keys.append(key)
		var org_val: Variant = _org_names.get(int(orgs[i]), &"")
		actors.append(StringName(org_val))
		var role: StringName = &""
		if key.begins_with("convoy:"):
			role = &"convoy"
		elif key.begins_with("player:"):
			role = &"player"
		elif key.begins_with("defense:"):
			role = &"defense"
			var sid := StringName(key.substr(8))
			var row: Dictionary = (defense_rows as Dictionary).get(sid, {}) if defense_rows is Dictionary else {}
			if defense_svc != null and defense_svc.has_method(&"org"):
				var org_row: Variant = defense_svc.call(&"org", StringName(row.get("org", &"")))
				if org_row is Dictionary and StringName((org_row as Dictionary).get("kind", &"")) == &"pirate":
					role = &"pirate"
		roles.append(role)
	dense["well_id"] = well_id
	dense["well_native"] = wid
	dense["keys"] = keys
	dense["actors"] = actors
	dense["roles"] = roles
	return dense


## 确定性存档载荷：全部映射与原生文本快照；恢复后自增计数器由映射最大值重建。
func snapshot() -> Dictionary:
	return {
		"version": SNAPSHOT_VERSION,
		"seed": _seed,
		"available": _available,
		"last_tick": _last_tick,
		"convoy_authority": _convoy_authority,
		"well_ids": _well_ids.duplicate(true),
		"station_ids": _station_ids.duplicate(true),
		"gate_ids": _gate_ids.duplicate(true),
		"ship_ids": _ship_ids.duplicate(true),
		"pilot_ids": _pilot_ids.duplicate(true),
		"person_ids": _person_ids.duplicate(true),
		"person_owner": _person_owner.duplicate(true),
		"defense_rows": _defense_rows.duplicate(true),
		"native": _sim.snapshot() if _available and _sim != null else {},
	}


func restore(s: Variant = null, data: Dictionary = {}) -> bool:
	last_error = ""
	_state_ref = weakref(s) if s != null and s is Object else null
	if not data is Dictionary or data.is_empty() or int(data.get("version", 0)) != SNAPSHOT_VERSION:
		last_error = "unsupported world snapshot"
		return false
	if not data.get("seed") is int or not data.get("available") is bool or not data.get("last_tick") is int \
			or int(data.last_tick) < 0:
		last_error = "invalid world snapshot header"
		return false
	for key: String in ["well_ids", "station_ids", "gate_ids", "ship_ids", "pilot_ids", "person_ids", "person_owner",
			"defense_rows", "native"]:
		if not data.get(key) is Dictionary:
			last_error = "invalid world snapshot field: " + key
			return false
	_reset_maps()
	_seed = int(data.seed)
	_last_tick = int(data.last_tick)
	_convoy_authority = bool(data.get("convoy_authority", false))
	for raw: Variant in (data.well_ids as Dictionary):
		var value := int(data.well_ids[raw])
		_well_ids[String(raw)] = value
		_well_names[value] = StringName(String(raw))
	for raw: Variant in (data.station_ids as Dictionary):
		var value := int(data.station_ids[raw])
		_station_ids[String(raw)] = value
		var parts := String(raw).split("|")
		_station_keys[value] = [StringName(parts[0]), StringName(parts[1]) if parts.size() > 1 else &""]
	for raw: Variant in (data.gate_ids as Dictionary):
		var value := int(data.gate_ids[raw])
		_gate_ids[String(raw)] = value
		var parts := String(raw).split("|")
		_gate_keys[value] = [StringName(parts[0]), StringName(parts[1]) if parts.size() > 1 else &""]
	for raw: Variant in (data.ship_ids as Dictionary):
		var value := int(data.ship_ids[raw])
		var ship_key := String(raw)
		_set_ship_key(ship_key, value)
		if ship_key.begins_with("convoy:"):
			var raw_convoy_id := StringName(ship_key.substr(7))
			_convoy_ship_ids[raw_convoy_id] = value
			_managed_convoy_ids[raw_convoy_id] = true
		_next_ship_id = maxi(_next_ship_id, value + 1)
	for raw: Variant in (data.pilot_ids as Dictionary):
		var value := int(data.pilot_ids[raw])
		_pilot_ids[String(raw)] = value
		_next_person_id = maxi(_next_person_id, value + 1)
	for raw: Variant in (data.person_ids as Dictionary):
		var value := int(data.person_ids[raw])
		_person_ids[String(raw)] = value
		_next_person_id = maxi(_next_person_id, value + 1)
	for raw: Variant in (data.person_owner as Dictionary):
		_person_owner[String(raw)] = String(data.person_owner[raw])
	for raw: Variant in (data.defense_rows as Dictionary):
		var row: Variant = data.defense_rows[raw]
		_defense_rows[String(raw)] = (row as Array).duplicate(true) if row is Array else []
	for value: Variant in _station_ids.values():
		_next_station_id = maxi(_next_station_id, int(value) + 1)
	for value: Variant in _gate_ids.values():
		_next_gate_id = maxi(_next_gate_id, int(value) + 1)
	_sim = _create_sim()
	if bool(data.available):
		if _sim == null:
			last_error = "NativeWorldSimulation unavailable for saved world snapshot"
			_available = false
			return false
		if not bool(_sim.restore(data.native)):
			last_error = "native snapshot restore failed: " + String(_sim.get_last_error())
			_sim = null
			_available = false
			return false
		_token = int(_sim.acquire_writer(WRITER_ID))
		if _token == 0:
			last_error = "writer acquire failed after restore"
			_sim = null
			_available = false
			return false
		_available = true
		_restore_spawn_ring_from_native()
	else:
		_sim = null
		_available = false
	_bind_battle(s, true)
	last_error = ""
	return true


## 读档后从原生快照中的实际环形位姿恢复每井 spawn 计数，保证之后新登记的无位姿舰船与未读档世界位置一致。
func _restore_spawn_ring_from_native() -> void:
	if not _available or _sim == null:
		return
	for raw_id: Variant in _ship_ids.values():
		var sid := int(raw_id)
		var info: Dictionary = _sim.ship_info(sid)
		if info.is_empty() or String(info.get("location", "")) != "flying":
			continue
		var well_native := int(info.get("well", 0))
		if well_native <= 0:
			continue
		var pos := Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))
		for slot in range(0, 512):
			var angle := 0.61 + float(slot) * 2.39996323
			var radius := 720.0 + float(slot % 4) * 70.0
			if pos.distance_squared_to(Vector2(cos(angle), sin(angle)) * radius) < 4.0:
				_spawn_ring[well_native] = maxi(int(_spawn_ring.get(well_native, 0)), slot + 1)
				break
