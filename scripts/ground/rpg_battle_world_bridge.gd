extends RefCounted

## 战场宿主 ⇄ 原生世界运行时（RpgWorldRuntime / NativeWorldSimulation）桥梁。
## 接口约定（与原生 worker 的 native_world_api.md 一致）：
## - L0/L1/L2：由 BattlefieldHost 单独物理推进实际商船、防务舰/海盗与玩家舰，每 tick 把真实姿态
##   通过 NativeWorldSimulation.set_ship_pose 写回原生；原生在物理层不移动普通船。
## - L3：原生按航迹推进；宿主休眠不推进、不写姿态；L3→物理唤醒时按原生 ship_info 的位置/速度
##   重定位同一批物理实体，不重复生成、不重复结算损失。
## - 真实商船命中/死亡只在这里写回 ConvoyState 与 RpgWorldRuntime：命中同步 hp/attacked，
##   死亡调用 world.report_ship_destroyed(s, "convoy:<id>", "combat") 唯一结算损失并移除原生舰；
##   袭商案件/保护贸易/停火由统一的 RpgDefenseBattleAdapter 处理，不在此重复上报。
## 生命周期：每份 UniverseState 一个桥（meta "battle_world_bridge"），挂在 RpgBattleService 上；
## 只在 world.convoy_authority_enabled() 且原生可用且 world.last_tick()>0 时接管井层与姿态。

const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _DefenseBridge := preload("res://scripts/ground/rpg_battle_defense_bridge.gd")
const _ShipLoadouts := preload("res://scripts/rpg/defense/ship_loadouts.gd")
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const AGGRESSIVE_PROFILE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const META_BRIDGE := &"battle_world_bridge"
const META_ATTACHED := &"world_bridge_attached"
## 与 RpgWorldRuntime._register_static 中站点登记保持一致：站体感知/武器/碰撞半径。
const STATION_SENSOR_RANGE := 900.0
const STATION_WEAPON_RANGE := 900.0
const STATION_HULL_RADIUS := 40.0

var stats: Dictionary = {
	"materialized_convoy": 0,
	"materialized_defense": 0,
	"dematerialized": 0,
	"pose_writes": 0,
	"convoy_hit_events": 0,
	"convoy_deaths": 0,
	"wake_syncs": 0,
	"l3_handoffs": 0,
	"background_hosts": 0,
	"danger_engagements": 0,
	"danger_clears": 0,
	"last_error": "",
}

var _state_ref: WeakRef = null
var _service_ref: WeakRef = null
## 只清理本桥自己上报的危险（外部/测试强制 set_well_danger 不覆盖）。
var _danger_owned: Dictionary = {}
## 事件驱动的层/名册缓存：稳态 tick 不逐井 well_info、不全世界 scan 商船/防务。
var _native_well_ids: Dictionary = {}   # int native wid -> StringName well_id
var _layers: Dictionary = {}            # String(well_id) -> int native layer
var _known_hosts: Dictionary = {}       # String(well_id) -> true
var _dirty_wells: Dictionary = {}       # String(well_id) -> true
var _report_tick: int = -1
var _synced_once: bool = false
var _well_count: int = -1
var _fleet_count: int = -1
var _defense_sig: Dictionary = {}       # String(sid) -> [state, well, station, loadout_id]
var _danger_cache: Dictionary = {}      # String(well_id) -> 候选/敌对配对缓存
var _active_keys: Dictionary = {}       # String(well_id) -> 按井原生物理名册（归一宿主键集合）


static func of(s: Variant, service: Variant) -> RefCounted:
	if s == null or not (s is Object):
		return null
	var holder := s as Object
	var existing: Variant = holder.get_meta(META_BRIDGE) if holder.has_meta(META_BRIDGE) else null
	if existing != null and existing is Object and is_instance_valid(existing):
		(existing as Object).set("_service_ref", weakref(service) if service != null and service is Object else null)
		return existing as RefCounted
	var bridge = (load("res://scripts/ground/rpg_battle_world_bridge.gd") as GDScript).new()
	bridge.setup(s, service)
	holder.set_meta(META_BRIDGE, bridge)
	return bridge as RefCounted


func setup(s: Variant, service: Variant) -> void:
	_state_ref = weakref(s) if s != null and s is Object else null
	_service_ref = weakref(service) if service != null and service is Object else null
	_danger_owned.clear()
	invalidate()


## 读档/恢复或新会话：丢弃层/名册缓存，下一次同步做一次全井层扫描。
func invalidate() -> void:
	_synced_once = false
	_report_tick = -1
	_native_well_ids.clear()
	_layers.clear()
	_known_hosts.clear()
	_dirty_wells.clear()
	_danger_cache.clear()
	_active_keys.clear()
	_defense_sig.clear()
	_well_count = -1
	_fleet_count = -1


func state() -> Variant:
	return _state_ref.get_ref() if _state_ref != null else null


func service() -> Variant:
	return _service_ref.get_ref() if _service_ref != null else null


func runtime() -> Variant:
	var s: Variant = state()
	if s == null or not (s is Object):
		return null
	var w: Variant = (s as Object).get("world")
	if w != null and w is Object and is_instance_valid(w) and (w as Object).has_method(&"convoy_authority_enabled"):
		return w
	return null


func is_active() -> bool:
	var w: Variant = runtime()
	if w == null:
		return false
	if not bool(w.call(&"convoy_authority_enabled")) or not bool(w.call(&"native_available")):
		return false
	return true


func layers_active() -> bool:
	var w: Variant = runtime()
	if w == null or not is_active():
		return false
	return int(w.call(&"last_tick")) > 0 and w.call(&"native_simulation") != null


func _native_layer(wid: int) -> int:
	var w: Variant = runtime()
	if w == null:
		return -1
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return -1
	var info: Variant = sim.call(&"well_info", wid)
	if not (info is Dictionary):
		return -1
	return int((info as Dictionary).get("layer", -1))


func _flying_in_well(info: Dictionary, wid: int) -> bool:
	return not info.is_empty() and String(info.get("location", "")) == "flying" and int(info.get("well", 0)) == wid


func _ship_info(native_key: String) -> Dictionary:
	var w: Variant = runtime()
	if w == null:
		return {}
	var raw: Variant = w.call(&"ship_info_for", native_key)
	return raw if raw is Dictionary else {}


func _native_ship_id(native_key: String) -> int:
	var w: Variant = runtime()
	if w == null:
		return 0
	return int(w.call(&"ship_native_id", native_key))


func _well_native_id(well_id: StringName) -> int:
	var w: Variant = runtime()
	if w == null:
		return 0
	return int(w.call(&"well_native_id", well_id))


func _hosts() -> Dictionary:
	var svc: Variant = service()
	if svc == null or not (svc is Object):
		return {}
	var rows: Variant = (svc as Object).get("_hosts")
	return rows if rows is Dictionary else {}


func _find_host_ship(host: Variant, key: StringName) -> Ship:
	if host == null or key.is_empty():
		return null
	var ships: Array = host.call(&"ships")
	for item in ships:
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == key:
			return ship
	return null


func _attach_host(host: Variant, s: Variant) -> void:
	if host == null or not is_instance_valid(host) or bool(host.get_meta(META_ATTACHED, false)):
		return
	# 先确保统一的防务适配器监听本宿主（案件/保护贸易/停火/失能均由它处理）。
	if host.get("defense_bridge") == null:
		_DefenseBridge.attach(s, host, {"player_key": &"player"})
	host.set_meta(META_ATTACHED, true)
	host.set_meta(&"bridge_layer_control", true)
	var damage_cb := Callable(self, "_on_damage_recorded").bind(host)
	if not host.damage_recorded.is_connected(damage_cb):
		host.damage_recorded.connect(damage_cb)
	var died_cb := Callable(self, "_on_combatant_died").bind(host)
	if not host.combatant_died.is_connected(died_cb):
		host.combatant_died.connect(died_cb)


## 供 GravityWellGround 在进井/注册前景宿主后主动补一次物理实体（原生时钟已运行且为物理层时有效）。
func materialize_host(host: Variant) -> void:
	var s: Variant = state()
	if host == null or not is_instance_valid(host) or s == null or not layers_active():
		return
	_attach_host(host, s)
	var well_id: StringName = host.get("well_id")
	var wid := _well_native_id(well_id)
	var layer := _native_layer(wid)
	if layer < 0:
		return
	_native_well_ids[wid] = well_id
	_layers[String(well_id)] = layer
	_known_hosts[String(well_id)] = true
	var was_l3 := int(host.get("layer")) == 3
	if layer == 3 and not was_l3:
		_align_safe_steps(host, wid)
	_set_host_layer(host, layer)
	if layer <= 2:
		if was_l3:
			stats.wake_syncs = int(stats.wake_syncs) + 1
		_reconcile(host, s, wid, layer, true, was_l3)
	else:
		if not was_l3:
			stats.l3_handoffs = int(stats.l3_handoffs) + 1
		_reconcile(host, s, wid, layer, false, false)


func _set_host_layer(host: Variant, layer: int) -> void:
	if layer < 0 or layer > 3:
		return
	if int(host.get("layer")) != layer:
		host.call(&"set_bridge_layer", layer)


func _align_safe_steps(host: Variant, wid: int) -> void:
	var w: Variant = runtime()
	if w == null:
		return
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return
	var native_well: Variant = sim.call(&"well_info", wid)
	if native_well is Dictionary:
		host.set("safe_steps", maxi(int(host.get("safe_steps")), int((native_well as Dictionary).get("safe_steps", 0))))


func _has_host(well_id: StringName) -> bool:
	var hosts: Dictionary = _hosts()
	return hosts.has(well_id) or hosts.has(String(well_id))


func _mark_dirty(well_id: StringName) -> void:
	if not well_id.is_empty():
		_dirty_wells[String(well_id)] = true


func _full_scan(s: Variant, w: Variant, sim: Variant, wells: Dictionary) -> void:
	_native_well_ids.clear()
	_layers.clear()
	for raw_key in wells.keys():
		var well_id := StringName(String(raw_key))
		var wid := _well_native_id(well_id)
		if wid <= 0:
			continue
		_native_well_ids[wid] = well_id
		var info: Variant = sim.call(&"well_info", wid)
		_layers[String(well_id)] = int((info as Dictionary).get("layer", -1)) if info is Dictionary else -1
	_well_count = wells.size()
	_synced_once = true
	var report: Variant = w.call(&"last_report") if w.has_method(&"last_report") else {}
	_report_tick = int((report as Dictionary).get("to_tick", -1)) if report is Dictionary else -1
	for raw_well in _hosts().keys():
		_mark_dirty(StringName(String(raw_well)))
	# 初次/恢复全量扫描：物理层井都要按井活动名册对齐一次（不能只靠后续事件补建后台宿主）。
	for raw_key in _layers.keys():
		if int(_layers.get(raw_key, -1)) >= 0 and int(_layers.get(raw_key, -1)) <= 2:
			_mark_dirty(StringName(String(raw_key)))


## 只消费本 tick 新原生报告里的层变更/名册事件（含 catch-up 多步）；同一报告不重复处理。
func _apply_report_changes(s: Variant, w: Variant, sim: Variant) -> void:
	var report: Variant = w.call(&"last_report") if w.has_method(&"last_report") else {}
	if not (report is Dictionary):
		return
	var rep := report as Dictionary
	var to_tick := int(rep.get("to_tick", -1))
	if to_tick < 0 or to_tick <= _report_tick:
		return
	_report_tick = to_tick
	var changes: Variant = rep.get("layer_changes", [])
	if changes is Array:
		for raw_ch: Variant in (changes as Array):
			if not (raw_ch is Dictionary):
				continue
			var ch := raw_ch as Dictionary
			var wid := int(ch.get("well", 0))
			var well_id: StringName = _native_well_ids.get(wid, &"")
			if well_id.is_empty():
				_synced_once = false
				continue
			_layers[String(well_id)] = int(ch.get("to", -1))
			_mark_dirty(well_id)
	var events: Variant = rep.get("events", [])
	if events is Array:
		for raw_ev: Variant in (events as Array):
			if not (raw_ev is Dictionary):
				continue
			var ev := raw_ev as Dictionary
			var kind := String(ev.get("kind", ""))
			if kind in ["layer_changed", "none", "person_activity_ended", "stale_event_ignored", "cache_released"]:
				continue
			var ew := int(ev.get("well", 0))
			if ew <= 0:
				continue
			var ewell: StringName = _native_well_ids.get(ew, &"")
			if ewell.is_empty():
				continue
			if _has_host(ewell) or int(_layers.get(String(ewell), 3)) <= 2:
				_mark_dirty(ewell)


## 新宿主/进井/恢复时刷新宿主对应原生层并标记需要按井名册对齐；稳态只做 O(宿主数) 检查。
func _refresh_hosts(s: Variant, sim: Variant, resync: bool) -> void:
	var hosts: Dictionary = _hosts()
	if not _known_hosts.is_empty():
		for raw_known: Variant in _known_hosts.keys():
			var known_key := String(raw_known)
			var known_id := StringName(known_key)
			if not hosts.has(known_id) and not hosts.has(known_key):
				_known_hosts.erase(raw_known)
				_dirty_wells.erase(known_key)
				_danger_cache.erase(known_key)
				_active_keys.erase(known_key)
	for raw_well: Variant in hosts.keys():
		var well_id := StringName(String(raw_well))
		var host: Variant = hosts.get(raw_well)
		if host == null or not is_instance_valid(host):
			continue
		var key := String(well_id)
		var is_new := not _known_hosts.has(key)
		if is_new or resync:
			var wid := _well_native_id(well_id)
			var layer := -1
			if wid > 0:
				var info: Variant = sim.call(&"well_info", wid)
				if info is Dictionary:
					layer = int((info as Dictionary).get("layer", -1))
					_native_well_ids[wid] = well_id
			if layer >= 0:
				_layers[key] = layer
			_known_hosts[key] = true
			_mark_dirty(well_id)
		else:
			var cached := int(_layers.get(key, -1))
			if cached >= 0 and int(host.get("layer")) != cached:
				_mark_dirty(well_id)


## 防务名册很小：只跟踪状态/井/站/装配变化，变化时按井触发一次对齐（不逐舰调用原生）。
func _scan_defense_roster(s: Variant) -> void:
	var state_obj := s as Object
	var defense: Variant = state_obj.get("defense")
	var rows: Variant = defense.get("ships") if defense != null and defense is Object else null
	if not (rows is Dictionary):
		if not _defense_sig.is_empty():
			_defense_sig.clear()
			_danger_cache.clear()
		return
	var ship_rows := rows as Dictionary
	var new_sig: Dictionary = {}
	var changed := false
	var changed_wells := {}
	for raw_sid: Variant in ship_rows.keys():
		var sid := String(raw_sid)
		var row: Variant = ship_rows[raw_sid]
		if not (row is Dictionary):
			continue
		var rd := row as Dictionary
		var sig: Array = [StringName(rd.get("state", &"")), StringName(rd.get("well", &"")),
			StringName(rd.get("station", &"")), StringName(rd.get("loadout_id", &""))]
		new_sig[sid] = sig
		var old: Variant = _defense_sig.get(sid, null)
		if old == null or old != sig:
			changed = true
			var nw := StringName(sig[1])
			if not nw.is_empty():
				changed_wells[String(nw)] = true
				if _has_host(nw) or int(_layers.get(String(nw), 3)) <= 2:
					_mark_dirty(nw)
			if old is Array:
				var ow := StringName((old as Array)[1])
				if not ow.is_empty():
					changed_wells[String(ow)] = true
					if _has_host(ow) or int(_layers.get(String(ow), 3)) <= 2:
						_mark_dirty(ow)
	if new_sig.size() != _defense_sig.size():
		changed = true
		for sid: Variant in _defense_sig.keys():
			if not new_sig.has(sid):
				var ow2 := StringName((_defense_sig[sid] as Array)[1])
				if not ow2.is_empty():
					changed_wells[String(ow2)] = true
					if _has_host(ow2) or int(_layers.get(String(ow2), 3)) <= 2:
						_mark_dirty(ow2)
	if changed:
		_defense_sig = new_sig
		# 只让受影响井重建威胁候选缓存；其它井名册/关系未变，保留其缓存。
		for changed_key: Variant in changed_wells.keys():
			_danger_cache.erase(String(changed_key))


func _check_fleet_count(s: Variant) -> void:
	var fleet: Variant = _fleet_of(s as Object)
	var count := 0
	if fleet != null:
		var ships: Variant = fleet.get("ships")
		if ships is Dictionary:
			count = (ships as Dictionary).size()
	if _fleet_count < 0:
		_fleet_count = count
		return
	if count != _fleet_count:
		_fleet_count = count
		for raw_well: Variant in _hosts().keys():
			_mark_dirty(StringName(String(raw_well)))


func sync_before_tick(s: Variant, _target_tick: int, resync: bool = false) -> void:
	if s == null or not is_active():
		return
	_state_ref = weakref(s)
	if not layers_active():
		return
	var svc: Variant = service()
	if svc == null:
		return
	var state_obj := s as Object
	var wells: Variant = state_obj.get("wells")
	if not (wells is Dictionary):
		return
	var w: Variant = runtime()
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return
	if not _synced_once or _well_count != (wells as Dictionary).size():
		_full_scan(s, w, sim, wells as Dictionary)
	else:
		_apply_report_changes(s, w, sim)
		if not _synced_once:
			_full_scan(s, w, sim, wells as Dictionary)
	_refresh_hosts(s, sim, resync)
	_scan_defense_roster(s)
	_check_fleet_count(s)
	_process_dirty_wells(s, sim, svc)


func _process_dirty_wells(s: Variant, sim: Variant, svc: Variant) -> void:
	if _dirty_wells.is_empty():
		return
	var keys: Array = _dirty_wells.keys()
	_dirty_wells.clear()
	for raw_key: Variant in keys:
		var well_id := StringName(String(raw_key))
		var wid := _well_native_id(well_id)
		if wid <= 0:
			continue
		var layer := int(_layers.get(String(well_id), -1))
		var host: Variant = svc.call(&"get_host", well_id)
		if host == null:
			if layer < 0 or layer > 2:
				continue
			if not _well_has_flying_managed(s, well_id, wid):
				continue
			host = svc.call(&"create_host", well_id, false)
			if host == null:
				continue
			stats.background_hosts = int(stats.background_hosts) + 1
			_known_hosts[String(well_id)] = true
			_native_well_ids[wid] = well_id
		if not is_instance_valid(host):
			continue
		_attach_host(host, s)
		if layer < 0:
			continue
		var was_l3 := int(host.get("layer")) == 3
		# 原生因安全步数计满切回 L3 时宿主本 tick 不再走物理步：把宿主的展示用安全步对齐到原生权威值。
		if layer == 3 and not was_l3:
			_align_safe_steps(host, wid)
		_set_host_layer(host, layer)
		if layer <= 2:
			if was_l3:
				stats.wake_syncs = int(stats.wake_syncs) + 1
			_reconcile(host, s, wid, layer, true, was_l3)
		else:
			if not was_l3:
				stats.l3_handoffs = int(stats.l3_handoffs) + 1
			_active_keys.erase(String(well_id))
			_reconcile(host, s, wid, layer, false, false)


func sync_after_tick(s: Variant, _target_tick: int, _resync: bool = false) -> void:
	if s == null or not layers_active():
		return
	var svc: Variant = service()
	if svc == null:
		return
	var state_obj := s as Object
	if state_obj.get("economy") == null:
		return
	var w: Variant = runtime()
	if w == null:
		return
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return
	var hosts: Dictionary = _hosts()
	var well_ids: Array = hosts.keys()
	for raw_well: Variant in well_ids:
		var well_id := StringName(String(raw_well))
		var host: Variant = hosts.get(raw_well)
		if host == null or not is_instance_valid(host):
			continue
		var wid := _well_native_id(well_id)
		var layer := int(_layers.get(String(well_id), -1))
		if layer < 0:
			layer = _native_layer(wid)
			if layer >= 0:
				_layers[String(well_id)] = layer
		if layer < 0:
			continue
		if int(host.get("layer")) != layer:
			_set_host_layer(host, layer)
		if layer <= 2:
			var roster_sig := _write_poses(host, s, wid, w, sim)
			# 真实敌对接触/持续威胁才上报危险；接触结束自动撤销，让原生 safe_steps 计满后回 L3。
			_sync_well_danger(host, s, wid, well_id, roster_sig)
		else:
			# L3：宿主休眠，不推进物理也不写姿态；仅撤销本桥危险。
			_release_owned_danger(s, wid, well_id)


func _well_has_flying_managed(s: Variant, well_id: StringName, wid: int) -> bool:
	var w: Variant = runtime()
	if w != null and w.has_method(&"well_managed_facts"):
		var raw: Variant = w.call(&"well_managed_facts", well_id)
		if raw is Dictionary:
			var facts := raw as Dictionary
			var keys: Variant = facts.get("keys", [])
			var roles: Variant = facts.get("roles", [])
			if keys is Array and roles is Array:
				for i in range((keys as Array).size()):
					var rawk := String((keys as Array)[i])
					if rawk.begins_with("player:"):
						continue
					var role := StringName(String((roles as Array)[i])) if i < (roles as Array).size() else &""
					if role == &"convoy" or role == &"defense" or role == &"pirate":
						return true
				return false
	var state_obj := s as Object
	var fleet: Variant = _fleet_of(state_obj)
	if fleet != null:
		var ships: Dictionary = fleet.get("ships")
		for raw_id: Variant in ships.keys():
			var c := ships[raw_id] as ConvoyState
			if c == null:
				continue
			if _flying_in_well(_ship_info("convoy:%s" % String(raw_id)), wid):
				return true
	var defense: Variant = state_obj.get("defense")
	if defense != null and defense is Object:
		var rows: Variant = (defense as Object).get("ships")
		if rows is Dictionary:
			for raw_sid: Variant in (rows as Dictionary).keys():
				if _flying_in_well(_ship_info("defense:%s" % String(raw_sid)), wid):
					return true
	return false


func _fleet_of(state_obj: Object) -> Variant:
	var eco: Variant = state_obj.get("economy")
	if eco == null or not (eco is Object):
		return null
	return (eco as Object).get("fleet")


func _reconcile(host: Variant, s: Variant, wid: int, layer: int, allow_materialize: bool, pull_pose: bool) -> void:
	var w: Variant = runtime()
	if layer <= 2 and w != null and w.has_method(&"well_managed_facts"):
		var raw: Variant = w.call(&"well_managed_facts", host.get("well_id"))
		if raw is Dictionary:
			_reconcile_physical_facts(host, s, wid, layer, allow_materialize, pull_pose, raw as Dictionary)
			return
	_reconcile_legacy(host, s, wid, layer, allow_materialize, pull_pose)


## 按井批量事实行：keys/roles/x/y/vx/vy 并行数组 -> host 实体键到行（player:<id> 归一为 player）。
func _facts_rows(facts: Dictionary) -> Dictionary:
	var rows: Dictionary = {}
	var keys: Variant = facts.get("keys", [])
	if not (keys is Array):
		return rows
	var roles: Variant = facts.get("roles", [])
	var xs: Variant = facts.get("x", null)
	var ys: Variant = facts.get("y", null)
	var vxs: Variant = facts.get("vx", null)
	var vys: Variant = facts.get("vy", null)
	var key_arr := keys as Array
	var role_arr: Array = roles as Array if roles is Array else []
	for i in range(key_arr.size()):
		var raw := String(key_arr[i])
		if raw.is_empty():
			continue
		var role := StringName(String(role_arr[i])) if i < role_arr.size() else &""
		# 原生键带类型前缀（convoy:<id>/defense:<id>/player:<active>），宿主实体键是去前缀的持久 ID。
		var host_key := StringName(raw)
		if raw.begins_with("player:"):
			host_key = &"player"
			role = &"player"
		elif raw.begins_with("convoy:"):
			host_key = StringName(raw.substr(7))
		elif raw.begins_with("defense:"):
			host_key = StringName(raw.substr(8))
		var row := {"role": role, "x": 0.0, "y": 0.0, "vx": 0.0, "vy": 0.0}
		if xs != null and i < xs.size():
			row["x"] = float(xs[i])
		if ys != null and i < ys.size():
			row["y"] = float(ys[i])
		if vxs != null and i < vxs.size():
			row["vx"] = float(vxs[i])
		if vys != null and i < vys.size():
			row["vy"] = float(vys[i])
		rows[host_key] = row
	return rows


## 物理层按井活动名册对齐：只处理该井实际在航船，不扫全世界商船/防务。
func _reconcile_physical_facts(host: Variant, s: Variant, wid: int, layer: int,
		allow_materialize: bool, pull_pose: bool, facts: Dictionary) -> void:
	var state_obj := s as Object
	var fleet: Variant = _fleet_of(state_obj)
	var fleet_ships: Variant = fleet.get("ships") if fleet != null else null
	var defense: Variant = state_obj.get("defense")
	var defense_ships: Variant = defense.get("ships") if defense != null and defense is Object else null
	var active := _facts_rows(facts)
	_active_keys[String(host.get("well_id"))] = active
	var existing: Dictionary = {}
	var ships: Array = host.call(&"ships")
	for item: Variant in ships:
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null:
			continue
		var role := StringName(ship.get_meta(&"battle_role", &""))
		var key := _Scope.entity_id_of(ship)
		if not key.is_empty():
			existing[key] = ship
		if ship.is_dead:
			continue
		if role != &"convoy" and role != &"defense" and role != &"pirate":
			continue
		var row: Variant = active.get(key, null)
		if role == &"convoy":
			var c: ConvoyState = null
			if fleet_ships is Dictionary and (fleet_ships as Dictionary).has(key):
				c = (fleet_ships as Dictionary)[key] as ConvoyState
			if c == null:
				_remove_host_ship(host, ship, null)
				existing.erase(key)
				continue
			if row == null:
				# 未由原生世界接管的旧路径商船（世界权威关闭或测试后加船未登记）由 ConvoyTraffic 本地管理，桥不回收。
				var info := _ship_info("convoy:%s" % String(key))
				var managed := bool(runtime().call(&"manages_convoy", key))
				if info.is_empty() and not managed and c.airborne():
					continue
				_remove_host_ship(host, ship, c)
				existing.erase(key)
				continue
			if pull_pose:
				var rd := row as Dictionary
				ship.position = Vector2(float(rd.get("x", 0.0)), float(rd.get("y", 0.0)))
				ship.velocity = Vector2(float(rd.get("vx", 0.0)), float(rd.get("vy", 0.0)))
			c.physical = true
		else:
			var row_def: Dictionary = {}
			if defense_ships is Dictionary and (defense_ships as Dictionary).has(key):
				row_def = (defense_ships as Dictionary)[key] as Dictionary
			var st := StringName(row_def.get("state", &""))
			if row_def.is_empty() or st in [&"destroyed", &"lost", &"surrender", &"disabled"] or row == null:
				_remove_host_ship(host, ship, null)
				existing.erase(key)
				continue
			if pull_pose:
				var rd2 := row as Dictionary
				ship.position = Vector2(float(rd2.get("x", 0.0)), float(rd2.get("y", 0.0)))
				ship.velocity = Vector2(float(rd2.get("vx", 0.0)), float(rd2.get("vy", 0.0)))
	if not allow_materialize or layer > 2:
		return
	for raw_key: Variant in active.keys():
		var row2: Dictionary = active[raw_key]
		var role2 := StringName(row2.get("role", &""))
		if role2 != &"convoy" and role2 != &"defense" and role2 != &"pirate":
			continue
		var ship_key := StringName(String(raw_key))
		if existing.has(ship_key):
			continue
		if role2 == &"convoy":
			var c2: ConvoyState = null
			if fleet_ships is Dictionary and (fleet_ships as Dictionary).has(ship_key):
				c2 = (fleet_ships as Dictionary)[ship_key] as ConvoyState
			if c2 == null:
				continue
			_spawn_convoy_ship(host, s, c2, row2)
		else:
			var row3: Dictionary = {}
			if defense_ships is Dictionary and (defense_ships as Dictionary).has(ship_key):
				row3 = (defense_ships as Dictionary)[ship_key] as Dictionary
			if row3.is_empty():
				continue
			var st3 := StringName(row3.get("state", &""))
			if st3 in [&"destroyed", &"lost", &"surrender", &"disabled"]:
				continue
			_spawn_defense_ship(host, s, ship_key, row3, row2)


## 兼容回退/ L3 休眠对齐：沿用逐舰原生 ship_info，但用一次宿主名册映射避免 O(船数²) 查找。
func _reconcile_legacy(host: Variant, s: Variant, wid: int, layer: int, allow_materialize: bool, pull_pose: bool) -> void:
	var state_obj := s as Object
	var fleet: Variant = _fleet_of(state_obj)
	var fleet_ships: Variant = fleet.get("ships") if fleet != null else null
	var defense: Variant = state_obj.get("defense")
	var defense_ships: Variant = defense.get("ships") if defense != null and defense is Object else null
	var existing: Dictionary = {}
	var ships: Array = host.call(&"ships")
	for item: Variant in ships:
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null:
			continue
		var key := _Scope.entity_id_of(ship)
		if not key.is_empty():
			existing[key] = ship
		if ship.is_dead:
			continue
		var role := StringName(ship.get_meta(&"battle_role", &""))
		if role == &"convoy":
			var c: ConvoyState = null
			if fleet_ships is Dictionary and (fleet_ships as Dictionary).has(key):
				c = (fleet_ships as Dictionary)[key] as ConvoyState
			if c == null:
				_remove_host_ship(host, ship, null)
				existing.erase(key)
				continue
			var info := _ship_info("convoy:%s" % String(key))
			if not _flying_in_well(info, wid):
				# 未由原生世界接管的旧路径商船（世界权威关闭或测试后加船未登记）由 ConvoyTraffic 本地管理，桥不回收。
				var managed := bool(runtime().call(&"manages_convoy", key))
				if info.is_empty() and not managed and c.airborne():
					continue
				_remove_host_ship(host, ship, c)
				existing.erase(key)
				continue
			if pull_pose:
				ship.position = Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))
				ship.velocity = Vector2(float(info.get("vx", 0.0)), float(info.get("vy", 0.0)))
			c.physical = true
		elif role == &"defense" or role == &"pirate":
			var row: Dictionary = {}
			if defense_ships is Dictionary and (defense_ships as Dictionary).has(key):
				row = (defense_ships as Dictionary)[key] as Dictionary
			var st := StringName(row.get("state", &""))
			var info2 := _ship_info("defense:%s" % String(key))
			if row.is_empty() or st in [&"destroyed", &"lost", &"surrender", &"disabled"] or not _flying_in_well(info2, wid):
				_remove_host_ship(host, ship, null)
				existing.erase(key)
				continue
			if pull_pose:
				ship.position = Vector2(float(info2.get("x", 0.0)), float(info2.get("y", 0.0)))
				ship.velocity = Vector2(float(info2.get("vx", 0.0)), float(info2.get("vy", 0.0)))
	# 2) 缺失的托管实体：仅在物理层 0/1/2 生成真实舰船（L3 不生成，由原生航迹推进）。
	if not allow_materialize or layer > 2:
		return
	if fleet_ships is Dictionary:
		for raw_id: Variant in (fleet_ships as Dictionary).keys():
			var c2 := (fleet_ships as Dictionary)[raw_id] as ConvoyState
			if c2 == null:
				continue
			var key2 := StringName(String(raw_id))
			if existing.has(key2):
				continue
			var info3 := _ship_info("convoy:%s" % String(raw_id))
			if not _flying_in_well(info3, wid):
				continue
			var spawned := _spawn_convoy_ship(host, s, c2, info3)
			if spawned != null:
				existing[key2] = spawned
	if defense_ships is Dictionary:
		for raw_sid: Variant in (defense_ships as Dictionary).keys():
			var sid := StringName(String(raw_sid))
			if existing.has(sid):
				continue
			var row2: Dictionary = (defense_ships as Dictionary)[raw_sid] as Dictionary
			var st2 := StringName(row2.get("state", &""))
			if st2 in [&"destroyed", &"lost", &"surrender", &"disabled"]:
				continue
			var info4 := _ship_info("defense:%s" % String(raw_sid))
			if not _flying_in_well(info4, wid):
				continue
			var spawned2 := _spawn_defense_ship(host, s, sid, row2, info4)
			if spawned2 != null:
				existing[sid] = spawned2


func _remove_host_ship(host: Variant, ship: Ship, convoy: ConvoyState) -> void:
	if host == null or ship == null or not is_instance_valid(ship):
		return
	host.call(&"remove_ship", ship, true)
	if convoy != null:
		convoy.physical = false
		convoy.location = Vector2.INF
		convoy.velocity = Vector2.ZERO
	stats.dematerialized = int(stats.dematerialized) + 1


func _convoy_waypoint(s: Variant, c: ConvoyState) -> Vector2:
	var state_obj := s as Object
	if c.phase == ConvoyState.Phase.OUTBOUND:
		var well_def: Variant = state_obj.call(&"get_well", c.well)
		if well_def != null and well_def is Object:
			return well_def.get("jump_gate_position")
	if c.phase == ConvoyState.Phase.INBOUND:
		var station: Variant = null
		if not c.destination_station.is_empty():
			station = state_obj.call(&"station_in", c.well, c.destination_station)
		if station == null:
			station = state_obj.call(&"station_in", c.well, c.origin_station)
		if station != null and station is Object:
			return (station as Object).get("position")
		if not c.station.is_empty():
			var st: Variant = state_obj.call(&"get_station", c.station)
			if st != null and st is Object:
				return (st as Object).get("position")
	var fallback: Variant = state_obj.call(&"get_well", c.well)
	if fallback != null and fallback is Object:
		return fallback.get("jump_gate_position")
	return Vector2.ZERO


func _spawn_convoy_ship(host: Variant, s: Variant, c: ConvoyState, info: Dictionary) -> Ship:
	var pos := Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))
	var vel := Vector2(float(info.get("vx", 0.0)), float(info.get("vy", 0.0)))
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = "Convoy_%s" % String(c.id)
	ship.team_id = 2 if c.targeted else 0
	ship.hull_tint = Color("#ffbe65") if c.id != &"trial" else Color("#ca91ff")
	var pilot := ConvoyPilot.new()
	pilot.route = null
	pilot.waypoint = _convoy_waypoint(s, c)
	var loadout := ShipLoadout.new()
	loadout.weapons.resize(4)
	loadout.hp_max = ConvoyState.HP
	loadout.propulsion_acceleration = 310.0
	loadout.shield_max = 0.0
	loadout.zeta = 25.0
	var spawned: Ship = host.call(&"spawn_ship", ship, {
		"name": ship.name, "team": ship.team_id, "position": pos, "velocity": vel, "pilot": pilot,
		"entity_id": StringName(String(c.id)), "role": &"convoy", "overheat_disabled": true,
		"weapons_armed": false, "loadout": loadout, "hull_tint": ship.hull_tint,
	})
	if spawned == null:
		return null
	spawned.hp = clampi(int(c.hp), 1, spawned.hp_max)
	c.physical = true
	c.location = pos
	c.velocity = vel
	stats.materialized_convoy = int(stats.materialized_convoy) + 1
	return spawned


func _spawn_defense_ship(host: Variant, s: Variant, sid: StringName, row: Dictionary, info: Dictionary) -> Ship:
	var pos := Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))
	var vel := Vector2(float(info.get("vx", 0.0)), float(info.get("vy", 0.0)))
	var state_obj := s as Object
	var defense: Variant = state_obj.get("defense")
	var org_id := StringName(row.get("org", &""))
	var org_kind := &""
	if defense != null and defense is Object:
		var org: Dictionary = defense.call(&"org", org_id)
		org_kind = StringName(org.get("kind", &""))
	var hostile := org_kind in [&"pirate", &"criminal"]
	var profile := AGGRESSIVE_PROFILE.duplicate(true) as NpcProfile
	profile.personality = NpcProfile.Personality.AGGRESSIVE
	profile.duty = NpcProfile.Duty.FREE
	profile.flee_hp_ratio = 0.0
	profile.engage_radius = 1300.0
	# 持久舰型装配绑定：优先使用防务记录里的 loadout_id；旧记录/缺省按组织类型与舰种归一化并回写。
	var loadout_id := &""
	if defense != null and defense is Object and (defense as Object).has_method(&"ensure_ship_loadout"):
		loadout_id = StringName(String(defense.call(&"ensure_ship_loadout", sid)))
	else:
		loadout_id = _ShipLoadouts.normalize_id(row.get("loadout_id", &""), org_kind, row.get("class", &""))
	var loadout: ShipLoadout = _ShipLoadouts.build(loadout_id)
	var hp_max := maxi(100, int(row.get("max_hp", row.get("hp", 100))))
	loadout.hp_max = hp_max
	loadout.shield_max = maxf(0.0, float(row.get("shield", 0.0)))
	var armed := bool(row.get("armed", true))
	var ship_class := StringName(row.get("class", &"fighter"))
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = String(row.get("name", String(sid)))
	ship.team_id = 1 if hostile else 0
	ship.hull_tint = Color(1.0, 0.45, 0.5, 1.0) if hostile else Color(0.62, 0.86, 1.0, 1.0)
	var meta := {
		"loadout_id": loadout_id, "ship_class": ship_class, "hull_name": String(row.get("name", String(sid))),
	}
	if hostile:
		meta["pirate_org"] = org_id
	var options := {
		"name": ship.name, "team": ship.team_id, "position": pos, "velocity": vel, "profile": profile,
		"entity_id": sid, "role": &"pirate" if org_kind == &"pirate" else &"defense",
		"overheat_disabled": true, "infinite_ammo": false, "weapons_armed": armed,
		"loadout": loadout, "hull_tint": ship.hull_tint, "meta": meta,
	}
	var spawned: Ship = host.call(&"spawn_ship", ship, options)
	if spawned == null:
		return null
	spawned.hp = clampi(int(row.get("hp", hp_max)), 1, hp_max)
	if org_kind == &"pirate":
		# 前台场景已打开时，把世界桥生成/重建的海盗舰接回场景的玩家击毁归因入口（_on_pirate_died）。
		var ground_ref: Variant = host.get_meta(&"ground_scene", null) if host.has_meta(&"ground_scene") else null
		if ground_ref is WeakRef:
			var ground_obj: Variant = (ground_ref as WeakRef).get_ref()
			if ground_obj != null and is_instance_valid(ground_obj) and (ground_obj as Object).has_method(&"_on_pirate_died"):
				spawned.died.connect(Callable(ground_obj, &"_on_pirate_died").bind(spawned))
	# 海盗建档默认 state=station 且无泊位；实体化到战场时切为 space，让防务记录与击毁结算一致。
	if defense != null and defense is Object and hostile:
		var st := StringName(row.get("state", &""))
		if st in [&"station", &"docked", &"outfitting"] and String(row.get("station", "")).is_empty():
			defense.call(&"set_ship_state", s, sid, &"space", {"well": host.get("well_id"), "hp": spawned.hp})
	stats.materialized_defense = int(stats.materialized_defense) + 1
	return spawned


## 物理层姿态回写：优先原生批量 set_ship_poses_batch（整批校验失败退回逐舰），不逐舰 ship_info。
## 返回宿主当前名册签名，供危险缓存判断是否需要重建候选/敌对配对。
func _write_poses(host: Variant, s: Variant, wid: int, w: Variant, sim: Variant) -> int:
	var state_obj := s as Object
	var token := int(w.call(&"writer_token"))
	var fleet: Variant = _fleet_of(state_obj)
	var fleet_ships: Variant = fleet.get("ships") if fleet != null else null
	var defense: Variant = state_obj.get("defense")
	var defense_ships: Variant = defense.get("ships") if defense != null and defense is Object else null
	var active_id := String(state_obj.get("active_ship_id"))
	var current_well := StringName(String(state_obj.get("current_well_id")))
	var docked := StringName(String(state_obj.get("docked_station_id")))
	var host_well: StringName = host.get("well_id")
	# 只写回原生物理名册里仍在航的舰（如玩家靠泊/未在航时不进 batch，避免整批被拒）。
	var active_set: Variant = _active_keys.get(String(host_well), null)
	if active_set == null and w.has_method(&"well_managed_facts"):
		var facts_raw: Variant = w.call(&"well_managed_facts", host_well)
		if facts_raw is Dictionary:
			var facts_map := _facts_rows(facts_raw as Dictionary)
			_active_keys[String(host_well)] = facts_map
			active_set = facts_map
	var use_batch: bool = token != 0 and bool(w.has_method(&"write_ship_poses")) and bool(sim.has_method(&"set_ship_poses_batch"))
	var batch_ids := PackedInt64Array()
	var batch_xs := PackedFloat64Array()
	var batch_ys := PackedFloat64Array()
	var batch_vxs := PackedFloat64Array()
	var batch_vys := PackedFloat64Array()
	var batch_ships: Array = []
	var roster_sig := 0
	var ships: Array = host.call(&"ships")
	for item: Variant in ships:
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null:
			continue
		roster_sig = (roster_sig * 31 + int(ship.get_instance_id())) & 0x7fffffffffffffff
		if ship.is_dead:
			continue
		var key := _Scope.entity_id_of(ship)
		if key.is_empty():
			continue
		if active_set is Dictionary and not (active_set as Dictionary).has(key):
			continue
		var native_key := ""
		var role := StringName(ship.get_meta(&"battle_role", &""))
		if key == &"player":
			if docked.is_empty() and current_well == host_well:
				native_key = "player:%s" % active_id
		elif role == &"convoy":
			if fleet_ships is Dictionary and (fleet_ships as Dictionary).has(key):
				native_key = "convoy:%s" % String(key)
				var c := (fleet_ships as Dictionary)[key] as ConvoyState
				if c != null:
					c.location = ship.position
					c.velocity = ship.velocity
					c.physical = true
					var want_team := 2 if c.targeted else 0
					if ship.team_id != want_team:
						ship.team_id = want_team
		elif (role == &"defense" or role == &"pirate") and defense_ships is Dictionary and (defense_ships as Dictionary).has(key):
			native_key = "defense:%s" % String(key)
		if native_key.is_empty():
			continue
		var ship_id := _native_ship_id(native_key)
		if ship_id <= 0:
			continue
		if use_batch:
			batch_ids.append(ship_id)
			batch_xs.append(ship.position.x)
			batch_ys.append(ship.position.y)
			batch_vxs.append(ship.velocity.x)
			batch_vys.append(ship.velocity.y)
			batch_ships.append(ship)
		else:
			if token == 0:
				continue
			var status := int(sim.call(&"set_ship_pose", token, ship_id, ship.position.x, ship.position.y,
				ship.velocity.x, ship.velocity.y))
			if status == 0:
				stats.pose_writes = int(stats.pose_writes) + 1
			elif String(stats.last_error).is_empty():
				stats.last_error = String(sim.call(&"get_last_error"))
	if use_batch and not batch_ids.is_empty():
		var bstatus := int(w.call(&"write_ship_poses", batch_ids, batch_xs, batch_ys, batch_vxs, batch_vys))
		if bstatus == 0:
			stats.pose_writes = int(stats.pose_writes) + batch_ids.size()
		else:
			if String(stats.last_error).is_empty():
				stats.last_error = String(sim.call(&"get_last_error"))
			for i in range(batch_ships.size()):
				var sh := batch_ships[i] as Ship
				if sh == null or not is_instance_valid(sh):
					continue
				var st := int(sim.call(&"set_ship_pose", token, batch_ids[i], batch_xs[i], batch_ys[i],
					batch_vxs[i], batch_vys[i]))
				if st == 0:
					stats.pose_writes = int(stats.pose_writes) + 1
	return roster_sig


func _target_class_of(s: Variant, defense: Variant, actor: StringName) -> StringName:
	if defense != null and defense is Object and (defense as Object).has_method(&"target_class_of"):
		var raw: Variant = defense.call(&"target_class_of", s, actor)
		return StringName(String(raw))
	return &""


func _relation_may_attack(s: Variant, defense: Variant, a: StringName, b: StringName, well_id: StringName,
		class_a: StringName, class_b: StringName) -> bool:
	if defense == null or not (defense is Object) or not (defense as Object).has_method(&"relation_check"):
		return false
	if a.is_empty() or b.is_empty() or a == b:
		return false
	var d1: Variant = defense.call(&"relation_check", s, "attack", a, b, well_id, {"target_class": class_b})
	if d1 is Dictionary and bool((d1 as Dictionary).get("allowed", false)):
		return true
	var d2: Variant = defense.call(&"relation_check", s, "attack", b, a, well_id, {"target_class": class_a})
	return d2 is Dictionary and bool((d2 as Dictionary).get("allowed", false))


## 宿主真实舰船 → 责任主体/目标类别/原生 profile 包络。非原生托管实体（如街机桩）不参与。
func _host_ship_threat(s: Variant, ship: Ship) -> Dictionary:
	if ship == null or ship.is_dead:
		return {}
	var key := _Scope.entity_id_of(ship)
	var role := StringName(ship.get_meta(&"battle_role", &""))
	var actor := &""
	var target_class := &""
	var native_key := ""
	if key == &"player" or role == &"player":
		actor = &"player"
		target_class = &"person"
		var active: Variant = (s as Object).get("active_ship_id")
		if active != null and not String(active).is_empty():
			native_key = "player:%s" % String(active)
	elif role == &"convoy":
		var fleet: Variant = _fleet_of(s as Object)
		if fleet == null or not (fleet.get("ships") as Dictionary).has(key):
			return {}
		var c := (fleet.get("ships") as Dictionary)[key] as ConvoyState
		if c == null:
			return {}
		actor = c.company
		target_class = &"merchant"
		native_key = "convoy:%s" % String(key)
	elif role == &"defense" or role == &"pirate":
		var defense: Variant = (s as Object).get("defense")
		if defense == null or not (defense is Object) or not ((defense as Object).get("ships") as Dictionary).has(key):
			return {}
		var row: Dictionary = ((defense as Object).get("ships") as Dictionary)[key] as Dictionary
		actor = StringName(row.get("org", &""))
		target_class = _target_class_of(s, defense, actor)
		native_key = "defense:%s" % String(key)
	else:
		return {}
	if actor.is_empty():
		return {}
	var info := _ship_info(native_key) if not native_key.is_empty() else {}
	var prof: Dictionary = info.get("profile", {}) if info is Dictionary else {}
	var sensor := float(prof.get("sensor_range", 600.0))
	var weapon := float(prof.get("weapon_reach", 0.0))
	var collision := float(prof.get("collision_radius", 16.0))
	return {"actor": actor, "target_class": target_class, "sensor": sensor, "weapon": weapon, "collision": collision}


## 同一轮缓存构建内按 (主体, 目标类别) 去重关系判定：同公司多舰只求值一次，跨舰/站共享结果。
func _relation_may_attack_cached(s: Variant, defense: Variant, well_id: StringName, actor_a: StringName,
		class_a: StringName, actor_b: StringName, class_b: StringName, cache: Dictionary) -> bool:
	var a_text := String(actor_a)
	var b_text := String(actor_b)
	var ca_text := String(class_a)
	var cb_text := String(class_b)
	var key := ""
	var swap := false
	if a_text < b_text or (a_text == b_text and ca_text <= cb_text):
		key = a_text + "\u001f" + ca_text + "\u001f" + b_text + "\u001f" + cb_text
	else:
		key = b_text + "\u001f" + cb_text + "\u001f" + a_text + "\u001f" + ca_text
		swap = true
	if cache.has(key):
		return bool(cache[key])
	var result := false
	if swap:
		result = _relation_may_attack(s, defense, actor_b, actor_a, well_id, class_b, class_a)
	else:
		result = _relation_may_attack(s, defense, actor_a, actor_b, well_id, class_a, class_b)
	cache[key] = result
	return result


## 构建/刷新危险候选缓存：只收宿主实际舰船与站体，按不同主体预先求值一次敌对配对；
## 同主体商船队不逐对调用关系判定，稳态每 tick 只做少量距离比较。
func _build_danger_cache(host: Variant, s: Variant, well_id: StringName, roster_sig: int, rev: int) -> Dictionary:
	var state_obj := s as Object
	var defense: Variant = state_obj.get("defense")
	var ships: Array = []
	var raw_ships: Array = host.call(&"ships")
	for item: Variant in raw_ships:
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null or ship.is_dead:
			continue
		var info := _host_ship_threat(s, ship)
		if info.is_empty():
			continue
		info["ship"] = ship
		ships.append(info)
	var stations: Array = []
	var well_def: Variant = state_obj.call(&"get_well", well_id) if state_obj.has_method(&"get_well") else null
	if well_def != null and well_def is Object:
		for station: Variant in well_def.get("stations"):
			if station == null:
				continue
			var company := StringName(station.company_id)
			if company.is_empty():
				continue
			stations.append({"actor": company, "target_class": _target_class_of(s, defense, company),
				"pos": station.position, "sensor": STATION_SENSOR_RANGE, "weapon": STATION_WEAPON_RANGE,
				"collision": STATION_HULL_RADIUS})
	var pairs: Array = []
	var any_hostile := false
	var relation_cache := {}
	for i in range(ships.size()):
		var a: Dictionary = ships[i]
		var actor_a := StringName(a.actor)
		var class_a := StringName(a.target_class)
		for j in range(i + 1, ships.size()):
			var b: Dictionary = ships[j]
			if actor_a == StringName(b.actor):
				continue
			if not _relation_may_attack_cached(s, defense, well_id, actor_a, class_a,
					StringName(b.actor), StringName(b.target_class), relation_cache):
				continue
			any_hostile = true
			var radius := maxf(maxf(float(a.sensor), float(b.sensor)), maxf(float(a.weapon), float(b.weapon)))
			radius = maxf(radius, float(a.collision) + float(b.collision))
			pairs.append([0, i, j, radius])
		for j in range(stations.size()):
			var st: Dictionary = stations[j]
			if actor_a == StringName(st.actor):
				continue
			if not _relation_may_attack_cached(s, defense, well_id, actor_a, class_a,
					StringName(st.actor), StringName(st.target_class), relation_cache):
				continue
			any_hostile = true
			var sradius := maxf(maxf(float(a.sensor), float(st.sensor)), maxf(float(a.weapon), float(st.weapon)))
			sradius = maxf(sradius, float(a.collision) + float(st.collision))
			pairs.append([1, i, j, sradius])
	return {"host_id": host.get_instance_id(), "roster_sig": roster_sig, "rev": rev,
		"ships": ships, "stations": stations, "pairs": pairs, "any_hostile": any_hostile}


func _sync_well_danger(host: Variant, s: Variant, wid: int, well_id: StringName, roster_sig: int) -> void:
	var w: Variant = runtime()
	if w == null:
		return
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return
	var token := int(w.call(&"writer_token"))
	if token <= 0:
		return
	var key := String(well_id)
	var defense: Variant = (s as Object).get("defense")
	var rev := -1
	if defense != null and defense is Object and (defense as Object).has_method(&"relation_revision"):
		rev = int((defense as Object).call(&"relation_revision"))
	var cache: Dictionary = _danger_cache.get(key, {})
	if cache.is_empty() or int(cache.get("host_id", 0)) != host.get_instance_id() \
			or int(cache.get("roster_sig", 0)) != roster_sig or int(cache.get("rev", -2)) != rev:
		cache = _build_danger_cache(host, s, well_id, roster_sig, rev)
		_danger_cache[key] = cache
	var danger := false
	var pairs: Array = cache.get("pairs", [])
	if not pairs.is_empty():
		var ships: Array = cache.get("ships", [])
		var stations: Array = cache.get("stations", [])
		for raw_pair: Variant in pairs:
			var pair: Array = raw_pair
			var a: Dictionary = ships[int(pair[1])]
			var ship_a := a.get("ship") as Ship
			if ship_a == null or not is_instance_valid(ship_a):
				continue
			var radius := float(pair[3])
			if int(pair[0]) == 0:
				var b: Dictionary = ships[int(pair[2])]
				var ship_b := b.get("ship") as Ship
				if ship_b == null or not is_instance_valid(ship_b):
					continue
				if ship_a.position.distance_to(ship_b.position) <= radius:
					danger = true
					break
			else:
				var st: Dictionary = stations[int(pair[2])]
				if ship_a.position.distance_to(st.pos) <= radius:
					danger = true
					break
	if not danger and bool(cache.get("any_hostile", false)):
		# 在途弹体/导弹仍属具体威胁，等它们离场后再开始安全计数。
		var projectiles := int(host.get("projectile_pool").kinetic_count()) if host.get("projectile_pool") != null and host.get("projectile_pool").has_method(&"kinetic_count") else 0
		var missiles := int(host.get("missile_batch").live_count_total()) if host.get("missile_batch") != null and host.get("missile_batch").has_method(&"live_count_total") else 0
		if projectiles > 0 or missiles > 0:
			danger = true
	var owned := bool(_danger_owned.get(key, false))
	if danger:
		if not owned:
			var status := int(sim.call(&"set_well_danger", token, wid, true))
			if status == 0:
				_danger_owned[key] = true
				stats.danger_engagements = int(stats.danger_engagements) + 1
			elif String(stats.last_error).is_empty():
				stats.last_error = String(sim.call(&"get_last_error"))
	elif owned:
		var status2 := int(sim.call(&"set_well_danger", token, wid, false))
		if status2 == 0:
			_danger_owned.erase(key)
			stats.danger_clears = int(stats.danger_clears) + 1
		elif String(stats.last_error).is_empty():
			stats.last_error = String(sim.call(&"get_last_error"))


func _release_owned_danger(s: Variant, wid: int, well_id: StringName) -> void:
	var key := String(well_id)
	if not bool(_danger_owned.get(key, false)):
		return
	var w: Variant = runtime()
	if w == null:
		return
	var sim: Variant = w.call(&"native_simulation")
	if sim == null:
		return
	var token := int(w.call(&"writer_token"))
	if token <= 0:
		return
	if int(sim.call(&"set_well_danger", token, wid, false)) == 0:
		_danger_owned.erase(key)
		stats.danger_clears = int(stats.danger_clears) + 1


func _on_damage_recorded(event: Dictionary, _host: Variant) -> void:
	var s: Variant = state()
	if s == null or not is_active():
		return
	var state_obj := s as Object
	var fleet: Variant = _fleet_of(state_obj)
	if fleet == null:
		return
	var target_key := StringName(event.get("target_key", &""))
	if target_key.is_empty() or not fleet.get("ships").has(target_key):
		return
	var c := fleet.get("ships")[target_key] as ConvoyState
	if c == null:
		return
	stats.convoy_hit_events = int(stats.convoy_hit_events) + 1
	c.hp = clampi(int(event.get("hp_after", c.hp)), 0, ConvoyState.HP)
	if not c.attacked:
		c.attacked = true
		_post_attack_feed(state_obj, c)


func _post_attack_feed(state_obj: Object, c: ConvoyState) -> void:
	var feed: Variant = state_obj.get("feed")
	if feed != null and feed is Object and feed.has_method(&"post"):
		feed.call(&"post", state_obj, EconomyEvent.new(&"attack", c.company, 0, c.title + " 遭遇袭击", c.id))


func _on_combatant_died(event: Dictionary, _host: Variant) -> void:
	var s: Variant = state()
	if s == null:
		return
	var state_obj := s as Object
	var fleet: Variant = _fleet_of(state_obj)
	if fleet == null:
		return
	var target_key := StringName(event.get("target_key", &""))
	if target_key.is_empty() or not fleet.get("ships").has(target_key):
		return
	var c := fleet.get("ships")[target_key] as ConvoyState
	if c == null:
		return
	# 唯一死亡上报：同一商船只结算一次；已由别处结算（非 airborne）直接跳过。
	if not c.airborne():
		return
	var w: Variant = runtime()
	var reported := false
	if w != null:
		reported = bool(w.call(&"report_ship_destroyed", s, "convoy:%s" % String(target_key), "combat"))
	if not reported and c.airborne():
		# 原生船已不存在（例如回退/异常重建期间）仍保证只结算一次真实损失。
		var loot: int = int(fleet.call(&"destroy", s, c, c.trip))
		if loot > 0:
			pass
	c.physical = false
	c.location = Vector2.INF
	c.velocity = Vector2.ZERO
	stats.convoy_deaths = int(stats.convoy_deaths) + 1
