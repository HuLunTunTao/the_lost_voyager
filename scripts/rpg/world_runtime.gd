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
var _hostility_sig: Dictionary = {}
var _hostility_pairs: Dictionary = {}
## 每 tick 同步缓存：商船同步签名、防务装配绑定、在航组织脏标记（只加速扫描，不改变权威语义）。
var _convoy_sync_sig: Dictionary = {}
var _convoy_keys_count_snapshot := -1
var _convoy_dirty_keys: Dictionary = {}
var _convoy_last_sync_tick := 0
var _convoy_last_full_scan_tick := 0

## 只登记原生世界仍持有的商船；_ship_ids 则保留退役 ID，读档后也不能重用。
var _convoy_ship_ids: Dictionary = {}
var _active_convoy_ids: PackedInt64Array = PackedInt64Array()
var _active_convoy_refs: Array = []
var _active_convoys_dirty := true
var _org_names: Dictionary = {}
var _pending_orders: Dictionary = {}
var _depart_cursor: Dictionary = {}
var _crew_changes: Dictionary = {}
var _crew_dirty := false
var _defense_loadout_cache: Dictionary = {}
var _flying_orgs_dirty := true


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
	_hostility_sig.clear()
	_hostility_pairs.clear()
	_convoy_sync_sig.clear()
	_convoy_keys_count_snapshot = -1
	_convoy_dirty_keys.clear()
	_convoy_last_sync_tick = 0
	_convoy_last_full_scan_tick = 0
	_convoy_ship_ids.clear()
	_active_convoy_ids = PackedInt64Array()
	_active_convoy_refs.clear()
	_active_convoys_dirty = true
	_org_names.clear()
	_pending_orders.clear()
	_depart_cursor.clear()
	_crew_changes.clear()
	_crew_dirty = false
	_defense_loadout_cache.clear()
	_flying_orgs_dirty = true
	_token = 0


func _bind_battle(s: Variant) -> RpgBattleService:
	var service := BATTLE_SCRIPT.existing(s)
	if service: service.externally_driven = true
	return service


## 新局初始化：映射当前 UniverseState 的全部静态与初始实体。可重复调用（会重建）。
func setup(s: Variant = null, migrating := false) -> bool:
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
	if migrating: _last_tick = state.absolute_tick()
	var seed_value: Variant = state.get("world_seed")
	_seed = int(seed_value) if seed_value is int else 47
	if _available:
		if not bool(_sim.configure(_seed, {"initial_tick": _last_tick})):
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
	_register_initial(state, migrating)
	_bind_battle(state)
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
	return int(_well_ids.get(well_id, 0))


func _set_ship_key(key: String, ship_id: int) -> void:
	_ship_ids[key] = ship_id
	_ship_keys[ship_id] = key
	if key.begins_with("convoy:"):
		_convoy_ship_ids[StringName(key.substr(7))] = ship_id


func _invalidate_ship_key(key: String, retired := false) -> void:
	var old_id := int(_ship_ids.get(key, 0))
	if not retired:
		_ship_keys.erase(old_id)
		_ship_ids.erase(key)
	if key.begins_with("convoy:"):
		var raw_id := StringName(key.substr(7))
		_convoy_ship_ids.erase(raw_id)
		if old_id > 0: _active_convoy_remove(old_id, null)
		_convoy_dirty_keys[raw_id] = true
	_convoy_sync_sig.erase(key)
	_defense_loadout_cache.erase(key)
	_flying_orgs_dirty = true

func _convoy_sig(c: ConvoyState) -> Array:
	return [int(c.phase), c.well, c.station, c.origin, c.origin_station, c.company]

func _crew_changed(pid: String) -> void:
	if pid == "player": return
	_crew_changes[pid] = true
	_crew_dirty = true


func _watch_captain(c: ConvoyState) -> void:
	if not c.captain_changed.is_connected(_crew_changed):
		c.captain_changed.connect(_crew_changed)


func _convoy_captain_map(convoy_ships: Dictionary) -> Dictionary:
	var out := {}
	for c: ConvoyState in convoy_ships.values():
		if not c.captain.is_empty() and not out.has(c.captain):
			out[c.captain] = "convoy:" + String(c.id)
	return out


func _crew_owner(person: PersonState, captains: Dictionary, ships: Dictionary) -> String:
	if captains.has(person.id): return captains[person.id]
	return "convoy:" + person.vessel if ships.has(person.vessel) else ""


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
	return ship_id


func _ensure_dedicated_pilot(key: String, ship_id: int) -> int:
	if _pilot_ids.has(key):
		var existing := int(_pilot_ids[key])
		var existing_info: Dictionary = _sim.person_info(existing)
		if existing_info.get("ship") == ship_id and _sim.ship_info(ship_id).pilot == existing:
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
		person_id = _allocate_native_person(pilot_key)
		if person_id <= 0:
			return 0
	_person_owner[pilot_key] = key
	if not _issue(int(_sim.place_person_aboard(_token, person_id, ship_id, true)), "place_person_aboard:" + key):
		return 0
	_pilot_ids[key] = person_id
	return person_id


func _register_initial(state: UniverseState, migrating: bool) -> void:
	# 先登记舰船，人物落位后再给空驾驶席补专用驾驶员。
	var ships := state.economy.fleet.ships
	var keys := ships.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for id in keys:
		var c: ConvoyState = ships[id]
		_watch_captain(c)
		# 旧航次没有原生订单。保留原航段与剩余时长，首次靠泊后才进入原生名册。
		if c.phase == ConvoyState.Phase.REBUILD or (migrating and c.phase != ConvoyState.Phase.DOCKED): continue
		var key := "convoy:" + String(id)
		if _register_ship_native(key, _remember_org(c.company), c.well, c.station, c.phase == ConvoyState.Phase.DOCKED,
				c.location, c.velocity, CONVOY_CRUISE) > 0:
			_convoy_sync_sig[key] = _convoy_sig(c)
	# 玩家舰。
	if not state.active_ship_id.is_empty():
		var station := state.docked_station_id
		var well := state.station_well(station) if not station.is_empty() else &""
		_register_ship_native("player:" + String(state.active_ship_id), _remember_org(&"player"),
			state.current_well_id if well.is_empty() else well, station, not well.is_empty(),
			Vector2.ZERO, Vector2.ZERO, PLAYER_CRUISE)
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
	return native_pid


func _register_authored_persons(state: UniverseState) -> void:
	var person_ids := state.people.keys()
	if not person_ids.has("player"): person_ids.append("player")
	person_ids.sort()
	var convoy_ships := state.economy.fleet.ships
	var captain_map := _convoy_captain_map(convoy_ships)
	for pid: String in person_ids:
		var person: PersonState = state.people.get(pid)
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
		var owner_key := _crew_owner(person, captain_map, convoy_ships)
		var as_pilot := captain_map.has(pid)
		if not owner_key.is_empty():
			var native_pid := _allocate_native_person(pid)
			if native_pid <= 0:
				continue
			if not _ship_ids.has(owner_key):
				_person_owner[pid] = owner_key
				_crew_changed(pid)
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
	_watch_crew(state)


func _watch_crew(state: UniverseState, restoring := false) -> void:
	for person: PersonState in state.people.values():
		if not person.vessel_changed.is_connected(_crew_changed):
			person.vessel_changed.connect(_crew_changed)
		if restoring and (_person_ids.has(person.id) or not person.vessel.is_empty()): _crew_changed(person.id)


## 只有同站的专用替班员可以让出驾驶席；不挤走其他船长，也不把异站人员传送过来。
func _board_crew(pid: int, info: Dictionary, owner: String, pilot: bool) -> bool:
	var ship := ship_info_for(owner)
	if ship.is_empty() or ship.location != "berth": return false
	if info.kind != "none" and info.station != ship.station: return false
	if pilot and ship.pilot != 0 and ship.pilot != pid:
		var substitute := String(_person_ids.find_key(ship.pilot))
		if not substitute.begins_with("pilot:"): return false
		if not _issue(_sim.place_person_station(_token, ship.pilot, ship.station, 1, 0), "release_pilot"): return false
	if not _issue(_sim.place_person_aboard(_token, pid, ship.id, pilot), "board_crew"):
		if pilot: _ensure_dedicated_pilot(owner, ship.id)
		return false
	if pilot: _pilot_ids[owner] = pid
	return true


func _sync_authored_persons(state: UniverseState) -> void:
	var player_key := "player:" + String(state.active_ship_id)
	var player := person_native_id("player")
	if player > 0 and _ship_ids.has(player_key) and _person_owner.get("player") != player_key:
		if _issue(_sim.place_person_aboard(_token, player, _ship_ids[player_key], true), "player_pilot"):
			_person_owner["player"] = player_key
			_pilot_ids[player_key] = player
	if not _crew_dirty: return
	_crew_dirty = false
	if _crew_changes.is_empty(): return
	var ships := state.economy.fleet.ships
	var captains := _convoy_captain_map(ships)
	for pid: String in _crew_changes.keys():
		var person: PersonState = state.people.get(pid)
		_crew_changes.erase(pid)
		if not person: continue
		var previous: String = _person_owner.get(pid, "")
		var owner := _crew_owner(person, captains, ships)
		if previous.is_empty() and owner.is_empty(): continue
		var native_pid := _allocate_native_person(pid)
		if native_pid == 0: continue
		var info := person_info(pid)
		if info.kind == "well_entity": continue
		var pilot := captains.has(pid)
		var was_pilot := pilot_native_id(previous) == native_pid
		# 休息不改变任职。迁移旧航次时人物尚未落位，须等原船首次靠泊。
		if previous == owner and info.kind != "none" and was_pilot == pilot: continue
		var ready := true
		if owner.is_empty():
			if info.kind == "aboard":
				ready = info.station > 0 and _issue(_sim.place_person_station(_token, native_pid, info.station, 1, 0), "person_leave_ship")
		else:
			ready = _board_crew(native_pid, info, owner, pilot)
		if not ready:
			# 等下一次靠泊、登记或换岗再试，航行中无需每步扫描船长表。
			_crew_changes[pid] = true
			continue
		_person_owner[pid] = owner
		if was_pilot and (previous != owner or not pilot):
			_pilot_ids.erase(previous)
			var old_ship := ship_info_for(previous)
			if not old_ship.is_empty() and old_ship.pilot == 0:
				_ensure_dedicated_pilot(previous, old_ship.id)


func _register_convoy_ship(c: ConvoyState) -> int:
	_watch_captain(c)
	var key := "convoy:%s" % String(c.id)
	# 若旧原生舰已毁/缺失，分配新 ID（保持同一镜像键，不重用已退役 ID）。
	var docked := not c.station.is_empty() and int(c.phase) != ConvoyState.Phase.JUMPING \
		and int(c.phase) != ConvoyState.Phase.INBOUND
	var ship_id := _register_ship_native(key, _remember_org(c.company), c.well, c.station, docked, c.location, c.velocity,
		CONVOY_CRUISE, true)
	if ship_id <= 0:
		return 0
	_crew_dirty = true
	_convoy_sync_sig[key] = _convoy_sig(c)
	if c.airborne() or c.phase == ConvoyState.Phase.JUMPING:
		_active_convoy_add(ship_id, c)
	# 只有实际船长能恢复驾驶席；挂靠乘员和救生舱中的人员不能自动接任。
	var captain := person_native_id(c.captain)
	if captain > 0 and _person_owner.get(c.captain) == key and person_info(c.captain).kind == "none" \
			and _sim.place_person_aboard(_token, captain, ship_id, true) == 0:
		_pilot_ids[key] = captain
	else:
		_ensure_dedicated_pilot(key, ship_id)
	return ship_id


## 派单前检查：接管模式下要求原生商船当前有在驾驶席的驾驶员（站内休息/失联时拒绝新航次）。
func can_dispatch_convoy(s: Variant, c: ConvoyState) -> bool:
	if s == null or c == null or not _convoy_authority or not _available:
		return true
	var key := "convoy:%s" % String(c.id)
	var ship_id := int(_ship_ids.get(key, 0))
	var info := ship_info_for(key)
	if info.is_empty():
		return true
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


## 增量和全量扫描只在选取待查船号时不同。周期扫描重新读取名册，避免同数量换船后沿用旧对象。
func _sync_convoys(state: UniverseState, abs_tick: int) -> void:
	var ships := state.economy.fleet.ships
	var full := ships.size() != _convoy_keys_count_snapshot or abs_tick - _convoy_last_sync_tick > 1 \
		or abs_tick - _convoy_last_full_scan_tick >= 600
	_convoy_last_sync_tick = abs_tick
	if not full and _convoy_dirty_keys.is_empty(): return
	var keys := ships.keys() if full else _convoy_dirty_keys.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	_convoy_dirty_keys.clear()
	if full:
		_convoy_keys_count_snapshot = ships.size()
		_convoy_last_full_scan_tick = abs_tick
		_active_convoys_dirty = true
	for id in keys:
		var c: ConvoyState = ships.get(id)
		if not c or c.phase == ConvoyState.Phase.REBUILD: continue
		var key := "convoy:%s" % String(id)
		var ship_id := int(_convoy_ship_ids.get(id, 0))
		if ship_id <= 0:
			# 新派单由 on_convoy_dispatched 同步登记；没有原生舰的在途运单仍按原航次推进。
			if c.phase == ConvoyState.Phase.DOCKED: _register_convoy_ship(c)
			continue
		var sig := _convoy_sig(c)
		if _convoy_sync_sig.get(key) == sig: continue
		_convoy_sync_sig[key] = sig
		_flying_orgs_dirty = true
		if c.phase == ConvoyState.Phase.DOCKED:
			_active_convoy_remove(ship_id, c)
		else:
			_active_convoy_add(ship_id, c)
			if c.phase != ConvoyState.Phase.OUTBOUND: continue
		var info := ship_info_for(key)
		var leaving := c.phase == ConvoyState.Phase.OUTBOUND
		if not info.is_empty():
			if info.location != "berth": continue
			var station := _station_int(c.origin, c.origin_station) if leaving else 0
			if station <= 0: station = _station_int(c.well, c.station)
			if station <= 0 or info.station == station:
				# 恢复时尚未发出的离泊请求不在原生订单中，需要重新排队。
				if leaving and int(info.get("order_phase", 0)) in [0, 5, 6]: _schedule_convoy_order(c)
				continue
			if not _issue(_sim.destroy_ship(_token, ship_id), "convoy_reconcile_berth"):
				_convoy_sync_sig.erase(key)
				continue
		if _register_convoy_ship(c) > 0 and leaving: _schedule_convoy_order(c)


func _sync_defense(state: UniverseState, initial: bool = false) -> void:
	var defense: RpgDefense = state.defense
	if not defense: return
	var rows := defense.ships
	var sids: Array = rows.keys()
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
			loadout_id = defense.ensure_ship_loadout(sid)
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
			continue
		var stationed := state_name in ["station", "docked", "repair", "disabled", "surrender"]
		var desired_station := _station_int(well_id, station_id) if stationed else 0
		var info := ship_info_for(key)
		if info.is_empty():
			var org_id_native := _remember_org(row.get("org", &""))
			var new_id := _register_ship_native(key, org_id_native, well_id, station_id, desired_station > 0, Vector2.ZERO, Vector2.ZERO,
				DEFENSE_CRUISE, true, weapon_reach)
			if new_id > 0:
				_ensure_dedicated_pilot(key, new_id)
			continue
		var ship_id := int(_ship_ids[key])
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
func _sync_hostility(state: UniverseState) -> void:
	var defense: RpgDefense = state.defense
	if not defense: return
	var revision := defense.relation_revision()
	if not _flying_orgs_dirty and revision == _hostility_revision:
		return
	var per_well := _flying_orgs_by_well()
	# 只处理有在航舰船的井，静态站点参与同一份候选名册。
	var well_keys := per_well.keys()
	well_keys.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	for well_id: StringName in well_keys:
		var orgs: Dictionary = per_well[well_id]
		for station: WellStationDef in state.get_well(well_id).stations:
			if not station.company_id.is_empty(): orgs[station.company_id] = true
		var ordered := orgs.keys()
		ordered.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
		per_well[well_id] = ordered
	if revision == _hostility_revision and per_well == _hostility_sig:
		_flying_orgs_dirty = false
		return
	var desired := {}
	for well_id: StringName in well_keys:
		var orgs: Array = per_well[well_id]
		for i in orgs.size():
			var a: StringName = orgs[i]
			var a_id := _remember_org(a)
			var a_class := defense.target_class_of(state, a)
			for j in range(i + 1, orgs.size()):
				var b: StringName = orgs[j]
				var b_id := _remember_org(b)
				if a_id == b_id: continue
				var ab := defense.attack_decision(state, a, b, well_id, {"target_class": defense.target_class_of(state, b)})
				var ba := defense.attack_decision(state, b, a, well_id, {"target_class": a_class})
				if ab.get("prohibition", false) or ba.get("prohibition", false): continue
				if ab.get("allowed", false) or ba.get("allowed", false):
					var pair := [mini(a_id, b_id), maxi(a_id, b_id)]
					desired["%d:%d" % pair] = pair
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
		_hostility_sig = per_well
		_flying_orgs_dirty = false


## 原生在航名册已按井和组织去重，缺少舰船的空井无需参与接触判定。
func _flying_orgs_by_well() -> Dictionary:
	var per_well := {}
	var pairs: Dictionary = _sim.active_well_org_pairs()
	var wells: PackedInt64Array = pairs.wells
	var orgs: PackedInt64Array = pairs.orgs
	for i in wells.size():
		var well_id: StringName = _well_names.get(wells[i], &"")
		var org: StringName = _org_names.get(orgs[i], &"")
		if well_id.is_empty() or org.is_empty(): continue
		if not per_well.has(well_id): per_well[well_id] = {}
		per_well[well_id][org] = true
	return per_well


func _sync_player_space(state: Object) -> void:
	if not _available or _token == 0:
		return
	var target_well := 0
	var docked: Variant = state.get("docked_station_id")
	if docked is StringName and String(docked).is_empty():
		target_well = _well_int(state.get("current_well_id"))
	if _last_player_well < 0:
		# 读档时玩家有可能刚切换场景，还未把进出站同步到原生快照。只清理本地玩家的旧登记。
		for wid: int in _well_names:
			if wid != target_well: _issue(_sim.set_space_player(_token, wid, PLAYER_SPACE_ID, false), "restore_space_player")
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


func _process_events(state: UniverseState, report: Dictionary, abs_tick: int) -> void:
	for event: Dictionary in report.events:
		var kind: String = event.kind
		# 商船、防务舰和玩家舰共用原生位置事件，不必每步逐舰查询来判断名册变化。
		if kind in ["ship_undocked", "jump_started", "jump_arrived", "ship_docked", "ship_destroyed"]:
			_flying_orgs_dirty = true
		var ship_id: int = event.ship
		var c := _convoy_of_ship(ship_id)
		if not c: continue
		_convoy_dirty_keys[c.id] = true
		_convoy_sync_sig.erase(_ship_keys[ship_id])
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
				_crew_dirty = true
				# 原生靠泊事件带有下单时的航次；旧航次或其他泊位不能结算当前运单。
				if event.other != c.trip or event.station != _station_int(c.destination, c.destination_station): continue
				if c.phase == ConvoyState.Phase.OUTBOUND:
					c.well = c.destination
					c.phase = ConvoyState.Phase.INBOUND
				if c.phase == ConvoyState.Phase.INBOUND:
					state.economy.fleet.arrive(state, c, event.other, ConvoyState.Phase.INBOUND)
					if not c.airborne(): _active_convoy_remove(ship_id, c)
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


func _rebuild_active_convoys(state: UniverseState) -> void:
	_active_convoy_ids.clear()
	_active_convoy_refs.clear()
	for c: ConvoyState in state.economy.fleet.ships.values():
		if not c.airborne() and c.phase != ConvoyState.Phase.JUMPING: continue
		var ship_id := int(_convoy_ship_ids.get(c.id, 0))
		if ship_id > 0:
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
	var dense: Dictionary = _sim.ships_motion_dense(_active_convoy_ids)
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
			_sync_convoys(state, abs_tick)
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
	var battle := _bind_battle(s)
	if battle: battle.advance_clock(s, abs_tick)
	return status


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
	return managed_convoy_ids().has(convoy_id)


## 批量快速路径：ConvoySimulation.step 直接查表跳过原生接管商船，避免每游戏秒 4000 次函数调用/字符串拼接。
func managed_convoy_ids() -> Dictionary:
	if not _convoy_authority or not _available or _token == 0:
		return {}
	return _convoy_ship_ids


## 旧档在途和重建船首次靠泊后，下一步即登记，无需等周期性扫描。
func on_convoy_docked(c: ConvoyState) -> void:
	if not _convoy_ship_ids.has(c.id): _convoy_dirty_keys[c.id] = true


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
		ship_id = _register_convoy_ship(c)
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
	if not s is UniverseState or _token == 0:
		return false
	var state := s as UniverseState
	var ship_id := ship_native_id(key)
	var info := ship_info_for(key)
	if info.is_empty() or state != _state():
		return false
	if info.location == "transit":
		last_error = "cannot destroy ship with crew in transit: " + key
		return false
	if key.begins_with("convoy:"):
		var c := _convoy_of_ship(ship_id)
		if not c: return false
		if c.airborne():
			state.economy.fleet.destroy(state, c, c.trip)
			if c.airborne(): return false
			# 损失通知允许重入，回调可能已回收原舰或登记新舰。
			if ship_native_id(key) != ship_id or not _convoy_ship_ids.has(c.id): return true
	if not _issue(_sim.destroy_ship(_token, ship_id), "destroy_ship"): return false
	_invalidate_ship_key(key, true)
	_crew_dirty = true
	_pending_orders.erase(key)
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
	if int(data.get("version", 0)) != SNAPSHOT_VERSION:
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
		var value: Variant = data.ship_ids[raw]
		if not value is int or value <= 0 or _ship_keys.has(value):
			last_error = "invalid or duplicate native ship id"
			return false
		_set_ship_key(String(raw), value)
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
		_restore_native_indexes()
	else:
		_sim = null
		_available = false
	_bind_battle(s)
	last_error = ""
	return true


## 派生索引不写入存档。原生快照保留敌对关系，首步同步也必须能撤销已失效的关系。
func _restore_native_indexes() -> void:
	var pairs: PackedInt64Array = _sim.hostile_pairs()
	for i in range(0, pairs.size(), 2):
		var ids := [pairs[i], pairs[i+1]]
		_hostility_pairs["%d:%d" % ids] = ids
	var state := _state()
	if state:
		_remember_org(&"player")
		var ships := state.economy.fleet.ships
		for c: ConvoyState in ships.values():
			_remember_org(c.company)
			_watch_captain(c)
		# 存档可能发生在任职变化与下一次靠泊之间，按当前任职和原生归属复核一次。
		_watch_crew(state, true)
		_last_player_well = -1
		if state.defense:
			for row: Dictionary in state.defense.ships.values(): _remember_org(row.get("org", &""))
		for well in state.wells.values():
			for station: WellStationDef in well.stations: _remember_org(station.company_id)
	for key: String in _ship_ids:
		var sid: int = _ship_ids[key]
		var info: Dictionary = _sim.ship_info(sid)
		if info.is_empty():
			if key.begins_with("convoy:"): _convoy_ship_ids.erase(StringName(key.substr(7)))
			continue
		if info.location != "flying":
			if state and info.location == "berth" and key.begins_with("convoy:"):
				var c := _convoy_of_ship(sid)
				if c and c.phase == ConvoyState.Phase.DOCKED and info.station == _station_int(c.well, c.station):
					_convoy_sync_sig[key] = _convoy_sig(c)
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
