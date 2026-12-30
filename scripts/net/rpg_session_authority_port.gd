class_name RpgSessionAuthorityPort
extends "res://scripts/net/rpg_defense_authority_port.gd"

## 正常 RPG 会话的生产权威端口：真实 UniverseState + RpgDefense + RpgBattleService/BattlefieldHost。
## - 玩家身份：远程操作者由 RpgAuthoritySession 的 hello/token 绑定，操作者 id 即 actor；本机房主固定为 "player"。
## - ShipCommand 消费：通过权威会话校验/排序的输入由 RpgNetPilot 直接写入权威端真实舰船的驾驶员，
##   经 RpgBattleService.advance_clock 随唯一权威时钟（UniverseState.absolute_tick）推进物理与武器。
##   远程操作者舰在首次上线时由本端口用 host.spawn_ship(..., assigned_pilot=RpgNetPilot) 生成到其所在井宿主；
##   断线后保留舰船（不 remove_ship），驾驶员切 autopilot_evacuate 向外撤离且继续受击；重连恢复 player。
## - 按井实际快照：well_snapshot 读取该井 BattlefieldHost.ships() 的真实位置/速度/朝向/HP/护盾/存活，
##   合并 RpgDefense 中本井在册舰（未实体化者）与操作者在线/托管状态，并附带军令簿版本与驻防版本。
## - 业务命令：继承 military_order/garrison_update，并扩展 military_order_edit（append/replace/reorder/withdraw，
##   target_version=军令 version）与 garrison_reinforce（target_version=orders.next_id）；全部按操作者序号+目标版本提交。
## 仅调用现有公开接口，不修改 UniverseState/WorldRuntime/BattlefieldHost/Ship 文件。
const PilotScript := preload("res://scripts/net/rpg_net_pilot.gd")
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")
const BattleScopeScript := preload("res://scripts/entity/battle_scope.gd")

var battle_service: Variant = null
var host_operator: StringName = &"player"
var host_ship_id: StringName = &"player"
var room_name: String = ""
## 断线托管期间每 tick 施加的额外损耗（默认 0：只承受世界中真实敌人的伤害；本机/LAN 验收可显式设 >0 做确定性压力）。
var offline_damage_per_tick: float = 0.0
## 可选按井附近过滤半径（>0 时只下发与观察者舰距离在半径内的舰船；本人舰始终保留）。
var snapshot_radius: float = 0.0
## ship_id -> {ship: Ship, pilot: RpgNetPilot, well: StringName, operator: StringName, death_event_sent: bool, died_connected: bool}
var _net_ships: Dictionary = {}
## ship_id -> 已靠泊来宾舰条目（与 _net_ships 同结构 + station/berth/docked=true；保留同一 Ship 节点不释放，离泊同舰复用）。
var _docked_ships: Dictionary = {}
## ship_id -> 来宾舰持久舰体状态行（纯数据；与 BattlefieldHost.snapshot_state() 的 ships 行字段一致，另含 operator/well/dead/death_event_sent）。
## 太空/停靠/死亡状态均在此保存，随 host_session 端口快照 guest_ships 落盘；重连/离泊/重启不回血不复活。
var _ship_records: Dictionary = {}
var _offline_since: Dictionary = {}
## operator -> 已向原生世界登记为太空玩家的井（来宾在非房主本井时保持该井处于物理层 L0，断线托管期间仍保留）。
var _native_space_players: Dictionary = {}
## 来宾靠泊/离泊权威校验（只认实际舰船位置/速度与站点定义，不依赖房间配置）：
## - 靠泊：舰船实体存活且在本井、距站点 ≤ DOCK_MAX_DISTANCE、速度 ≤ DOCK_MAX_SPEED、站点存在且可停靠、有空闲泊位；
##   成功后舰船从权威世界移除并记录 (docked_station, berth)；离泊：在站点对角外侧（避开站体碰撞）重新生成零速度舰船。
const DOCK_MAX_DISTANCE: float = 220.0
const DOCK_MAX_SPEED: float = 45.0
## 站体碰撞包围盒对角外侧的安全锚位（距站心约 344px，位于站体左侧间隙：直线进站路径穿过站体间隙、+x 推力方向有 >580px 净空）。
const UNDOCK_EXIT_OFFSET := Vector2(-280.0, -200.0)
const SPAWN_OFFSETS := [Vector2(-280.0, -200.0), Vector2(-280.0, 200.0), Vector2(-290.0, -220.0),
	Vector2(-290.0, 220.0), Vector2(-270.0, -180.0), Vector2(-270.0, 180.0)]
const BERTH_COUNT: int = 8
const DEFAULT_GUEST_WALLET: int = 1200
const DEFAULT_GUEST_CARGO_CAPACITY: int = 20

## 远程操作者钱包/货舱/停靠站/泊位（房主玩家仍使用真实 UniverseState.ledger/cargo/docked_station_id；独立存放，不向 operators 记录加键，保持 host_session 端口快照严格校验兼容）。
var operator_wallets: Dictionary = {}
var operator_cargo: Dictionary = {}
var operator_cargo_capacity: Dictionary = {}
var operator_docked_station: Dictionary = {}
## operator -> 泊位号（停靠时 0..BERTH_COUNT-1；未停靠 -1）。只能由权威 dock/undock 命令修改并随 host_session 持久化。
var operator_berth: Dictionary = {}
## 市场版本：key "station/commodity" -> int（每次成功成交 +1；网络 market_trade 的 target_version 与此比对）。
var market_versions: Dictionary = {}
## 政策版本观测缓存（well -> {version, protect_trade, pending, term}），用于 tick 产生 policy_changed 事件（覆盖周期结算等世界时钟侧变化）。
var _policy_seen: Dictionary = {}

func bind_session(s: Variant, p_battle: Variant = null, opts: Dictionary = {}) -> bool:
	var ok := super.bind(s)
	battle_service = p_battle
	host_operator = StringName(opts.get("host_operator", &"player"))
	host_ship_id = StringName(opts.get("host_ship", &"player"))
	offline_damage_per_tick = maxf(0.0, float(opts.get("offline_damage_per_tick", 0.0)))
	snapshot_radius = maxf(0.0, float(opts.get("snapshot_radius", 0.0)))
	_net_ships.clear()
	_docked_ships.clear()
	_ship_records.clear()
	_offline_since.clear()
	_native_space_players.clear()
	operator_wallets.clear()
	operator_cargo.clear()
	operator_cargo_capacity.clear()
	operator_docked_station.clear()
	operator_berth.clear()
	market_versions.clear()
	_policy_seen.clear()
	ship_control[host_ship_id] = &"player"
	return ok

## 原生世界把“井内有太空玩家”作为 L0 物理层依据；远程来宾舰不是原生托管商船/防务/海盗，
## 因此来宾所在井通过公开原生接口 set_space_player 登记一个稳定玩家 ID（避开房主本地 PLAYER_SPACE_ID），
## 使该井进入/保持 L0 物理层（世界桥随后把宿主层同步为 L0 并正常推进）。断线托管期间保留登记，退出房间时撤销。
func _net_native_player_id(operator: StringName) -> int:
	return 900000100 + (absi(hash(String(operator))) % 800000000)

func _set_net_space_player(operator: StringName, well_id: StringName, present: bool) -> bool:
	if state == null or well_id.is_empty():
		return false
	var world: Variant = state.get("world")
	if world == null or not world.has_method("native_simulation") or not world.has_method("writer_token"):
		return false
	var sim: Variant = world.native_simulation()
	if sim == null or not sim.has_method("set_space_player"):
		return false
	var token := int(world.writer_token())
	if token <= 0:
		return false
	var wid := int(world.well_native_id(well_id))
	if wid <= 0:
		return false
	var status := int(sim.set_space_player(token, wid, _net_native_player_id(operator), present))
	return status == 0

func _register_net_space_player(operator: StringName, well_id: StringName) -> void:
	if _native_space_players.has(operator) and StringName(_native_space_players[operator]) == well_id:
		return
	if _native_space_players.has(operator):
		_set_net_space_player(operator, StringName(_native_space_players[operator]), false)
	if _set_net_space_player(operator, well_id, true):
		_native_space_players[operator] = well_id

func configure_operator(operator: StringName, data: Dictionary) -> Dictionary:
	var record: Dictionary = super.configure_operator(operator, data)
	operators[operator]["host_player"] = bool(data.get("host_player", false))
	operators[operator]["title"] = String(data.get("title", String(operator)))
	# 注意：不向 operators[op] 记录添加新键（host_session 端口快照对操作者行做严格键校验）；钱包/货舱/泊位独立存放。
	# 靠泊/离泊只由来宾实际飞行后经权威 dock/undock 命令校验写入；房间配置里的 docked_station 一律忽略（防止伪造靠泊交易）。
	if not bool(data.get("host_player", false)):
		_ensure_guest_economy(operator)
		if data.has("cargo_capacity"):
			operator_cargo_capacity[operator] = maxi(1, int(data.get("cargo_capacity", DEFAULT_GUEST_CARGO_CAPACITY)))
		if data.has("credits"):
			operator_wallets[operator] = int(data.get("credits", DEFAULT_GUEST_WALLET))
		if data.has("cargo"):
			var cargo_copy := {}
			var src: Variant = data.get("cargo", {})
			if src is Dictionary:
				for cid in (src as Dictionary):
					var q := int((src as Dictionary)[cid])
					if q > 0:
						cargo_copy[StringName(String(cid))] = q
			operator_cargo[operator] = cargo_copy
	return (operators[operator] as Dictionary).duplicate(true)

## 初始化来宾经济/泊位默认值（新操作者或旧快照缺 guest_economy 时）：默认未停靠、泊位 -1。
func _ensure_guest_economy(operator: StringName) -> void:
	if not operator_docked_station.has(operator):
		operator_docked_station[operator] = &""
	if not operator_berth.has(operator):
		operator_berth[operator] = -1
	if not operator_cargo_capacity.has(operator):
		operator_cargo_capacity[operator] = DEFAULT_GUEST_CARGO_CAPACITY
	if not operator_wallets.has(operator):
		operator_wallets[operator] = DEFAULT_GUEST_WALLET
	if not operator_cargo.has(operator):
		operator_cargo[operator] = {}

func cleanup() -> void:
	for op in _native_space_players.keys():
		_set_net_space_player(StringName(op), StringName(_native_space_players[op]), false)
	_native_space_players.clear()
	for sid in _net_ships.keys():
		var entry: Dictionary = _net_ships[sid]
		var ship: Variant = entry.get("ship")
		if ship == null or not is_instance_valid(ship):
			continue
		var host: Variant = _host_for(StringName(entry.well))
		if host != null and host.has_method("remove_ship"):
			host.remove_ship(ship, true)
		elif ship.get_parent() != null:
			ship.queue_free()
	for sid2 in _docked_ships.keys():
		var docked_ship: Variant = (_docked_ships[sid2] as Dictionary).get("ship")
		if docked_ship != null and is_instance_valid(docked_ship):
			if (docked_ship as Node).get_parent() != null:
				(docked_ship as Node).get_parent().remove_child(docked_ship)
			(docked_ship as Node).queue_free()
	_net_ships.clear()
	_docked_ships.clear()
	_ship_records.clear()
	_offline_since.clear()
	pending_inputs.clear()
	battle_service = null

## 房主会话快照端口导出/导入：在防务端口占用状态外保存房主/房间、远程舰离线托管起点，
## 以及来宾经济/实际泊位/市场版本（可选键 guest_economy / market_versions；凭据不进入端口快照）。
func export_state() -> Dictionary:
	var base := _export_defense_data()
	var offline_copy := {}
	for sid in _offline_since:
		offline_copy[StringName(String(sid))] = int(_offline_since[sid])
	base["offline_since"] = offline_copy
	var guest_copy := {}
	var op_ids: Array = operators.keys()
	op_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for op_key in op_ids:
		var op_id := StringName(String(op_key))
		if _is_host_op(op_id):
			continue
		_ensure_guest_economy(op_id)
		guest_copy[op_id] = _guest_economy_row(op_id)
	var mv_copy := {}
	var mv_keys: Array = market_versions.keys()
	mv_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for key in mv_keys:
		var v := int(market_versions[key])
		if v >= 0:
			mv_copy[String(key)] = v
	# 来宾舰真实舰体状态：太空/停靠节点实时抓取，死亡记录沿用 death 时快照；仅导出仍登记的操作者主舰。
	_sync_ship_records()
	var ships_copy := {}
	var ship_ids: Array = _ship_records.keys()
	ship_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for sid_key in ship_ids:
		var ship_id := StringName(String(sid_key))
		var row: Variant = _ship_records[sid_key]
		if not row is Dictionary:
			continue
		var op_id := StringName(String((row as Dictionary).get("operator", &"")))
		if not operators.has(op_id) or _is_host_op(op_id):
			continue
		ships_copy[ship_id] = _plain_ship_row(row as Dictionary)
	return {"kind": "session", "data": {"defense": base, "host_operator": host_operator,
		"host_ship": host_ship_id, "room_name": room_name,
		"guest_economy": guest_copy, "market_versions": mv_copy, "guest_ships": ships_copy}}

func _plain_ship_row(row: Dictionary) -> Dictionary:
	var weapons_out: Array = []
	var raw_weapons: Variant = row.get("weapons", [])
	if raw_weapons is Array:
		for item in (raw_weapons as Array):
			if item is Dictionary and not (item as Dictionary).is_empty():
				var w: Dictionary = item
				weapons_out.append({"ammo": int(w.get("ammo", 0)), "cooldown_left": float(w.get("cooldown_left", 0.0)),
					"can_fire": bool(w.get("can_fire", false)), "regen_bank": float(w.get("regen_bank", 0.0)),
					"sustain_left": float(w.get("sustain_left", 0.0)), "damage_accum": float(w.get("damage_accum", 0.0)),
					"firing_team": int(w.get("firing_team", -1))})
			else:
				weapons_out.append({})
	while weapons_out.size() < 4:
		weapons_out.append({})
	var pos: Variant = row.get("position", Vector2.ZERO)
	var vel: Variant = row.get("velocity", Vector2.ZERO)
	return {"operator": StringName(String(row.get("operator", &""))), "well": StringName(String(row.get("well", &""))),
		"entity_id": String(row.get("entity_id", "")), "name": String(row.get("name", "")),
		"team": int(row.get("team", 0)),
		"position": pos if pos is Vector2 else Vector2.ZERO, "rotation": float(row.get("rotation", 0.0)),
		"rotation_node": float(row.get("rotation_node", 0.0)), "velocity": vel if vel is Vector2 else Vector2.ZERO,
		"hp": int(row.get("hp", 0)), "shield": float(row.get("shield", 0.0)),
		"since_last_hit": float(row.get("since_last_hit", 0.0)),
		"cooling_remaining": float(row.get("cooling_remaining", 0.0)),
		"overheated": bool(row.get("overheated", false)), "weapons_armed": bool(row.get("weapons_armed", false)),
		"weapons": weapons_out, "dead": bool(row.get("dead", false)), "death_event_sent": bool(row.get("death_event_sent", false))}

func _guest_economy_row(operator: StringName) -> Dictionary:
	var cargo_out := {}
	var map: Variant = operator_cargo.get(operator, {})
	if map is Dictionary:
		for cid in (map as Dictionary):
			var q := int((map as Dictionary)[cid])
			if q > 0:
				cargo_out[String(cid)] = q
	var docked := StringName(String(operator_docked_station.get(operator, &"")))
	var berth := int(operator_berth.get(operator, -1))
	if docked.is_empty():
		berth = -1
	elif berth < 0:
		berth = 0
	return {"wallet": maxi(0, int(operator_wallets.get(operator, DEFAULT_GUEST_WALLET))),
		"cargo": cargo_out, "cargo_capacity": maxi(1, int(operator_cargo_capacity.get(operator, DEFAULT_GUEST_CARGO_CAPACITY))),
		"docked_station": docked, "berth": berth}

func import_state(state: Dictionary) -> bool:
	if not state is Dictionary or String(state.get("kind", "")) != "session":
		return false
	var err := HostSnapshot.validate_port(state)
	if not err.is_empty():
		return false
	var data: Dictionary = state.data
	for op in _native_space_players.keys():
		_set_net_space_player(StringName(op), StringName(_native_space_players[op]), false)
	_native_space_players.clear()
	_import_defense_data(data.defense)
	_offline_since.clear()
	var saved_offline: Dictionary = data.defense.offline_since
	for sid in saved_offline:
		_offline_since[StringName(String(sid))] = int(saved_offline[sid])
	_net_ships.clear()
	_docked_ships.clear()
	_ship_records.clear()
	operator_wallets.clear()
	operator_cargo.clear()
	operator_cargo_capacity.clear()
	operator_docked_station.clear()
	operator_berth.clear()
	market_versions.clear()
	_policy_seen.clear()
	# 旧快照无 guest_economy：来宾从默认钱包/空货舱/未停靠开始；新快照恢复钱包/货舱/容量/实际泊位。
	var saved_economy: Dictionary = data.guest_economy if data.get("guest_economy", null) is Dictionary else {}
	for op_key in operators:
		var op_id := StringName(String(op_key))
		if _is_host_op(op_id):
			continue
		_ensure_guest_economy(op_id)
		var src_row: Variant = null
		if saved_economy.has(op_id):
			src_row = saved_economy[op_id]
		elif saved_economy.has(String(op_id)):
			src_row = saved_economy[String(op_id)]
		if not src_row is Dictionary:
			continue
		var row: Dictionary = src_row
		operator_wallets[op_id] = int(row.get("wallet", DEFAULT_GUEST_WALLET))
		var cargo_map := {}
		var raw_cargo: Variant = row.get("cargo", {})
		if raw_cargo is Dictionary:
			for cid in (raw_cargo as Dictionary):
				var q := int((raw_cargo as Dictionary)[cid])
				if q > 0:
					cargo_map[StringName(String(cid))] = q
		operator_cargo[op_id] = cargo_map
		operator_cargo_capacity[op_id] = int(row.get("cargo_capacity", DEFAULT_GUEST_CARGO_CAPACITY))
		var docked_id := StringName(String(row.get("docked_station", "")))
		operator_docked_station[op_id] = docked_id
		operator_berth[op_id] = -1 if docked_id.is_empty() else int(row.get("berth", 0))
	var saved_mv: Variant = data.get("market_versions", {})
	if saved_mv is Dictionary:
		for key in (saved_mv as Dictionary):
			market_versions[String(key)] = int((saved_mv as Dictionary)[key])
	# 旧快照无 guest_ships：来宾舰首次上线按默认锚位生成；新快照恢复真实舰体状态（HP/盾/弹药/冷却/热量/姿态/死亡）。
	var saved_ships: Variant = data.get("guest_ships", {})
	if saved_ships is Dictionary:
		for sid_key in (saved_ships as Dictionary):
			var sid := StringName(String(sid_key))
			var raw_row: Variant = (saved_ships as Dictionary)[sid_key]
			if not raw_row is Dictionary:
				continue
			var row: Dictionary = _plain_ship_row(raw_row as Dictionary)
			row["operator"] = StringName(String(row.get("operator", &"")))
			row["well"] = StringName(String(row.get("well", &"")))
			_ship_records[sid] = row
	host_operator = StringName(String(data.host_operator))
	host_ship_id = StringName(String(data.host_ship))
	room_name = String(data.room_name)
	return true

# ---------------------------------------------------------------------------
# 查询与本井实际舰船

func _host_for(well_id: StringName) -> Variant:
	if battle_service == null or well_id.is_empty():
		return null
	if battle_service.has_method("get_host"):
		return battle_service.get_host(well_id)
	return null

func _ensure_host(well_id: StringName) -> Variant:
	var host: Variant = _host_for(well_id)
	if host != null:
		return host
	if battle_service != null and battle_service.has_method("create_host"):
		return battle_service.create_host(well_id)
	return null

func _ship_id_of(ship: Variant) -> StringName:
	if ship == null or not is_instance_valid(ship):
		return &""
	if ship.has_meta(&"rpg_net_ship"):
		var meta_id: Variant = ship.get_meta(&"rpg_net_ship")
		if meta_id != null and not String(meta_id).is_empty():
			return StringName(meta_id)
	var eid := BattleScopeScript.entity_id_of(ship)
	if not eid.is_empty():
		return eid
	return StringName(ship.name)

func _ship_alive(ship: Variant) -> bool:
	return ship != null and is_instance_valid(ship) and not bool(ship.is_dead)

func _net_ship_entry(ship_id: StringName) -> Dictionary:
	return _net_ships.get(ship_id, {})

func _host_player_ship() -> Variant:
	if state == null:
		return null
	var host: Variant = _host_for(StringName(state.current_well_id))
	if host == null or not host.has_method("ships"):
		return null
	for ship in host.ships():
		if _ship_alive(ship) and _ship_id_of(ship) == host_ship_id:
			return ship
	return null

func _station_position_of(st: Variant) -> Vector2:
	if st == null:
		return Vector2.ZERO
	var p: Variant = st.get("position")
	return p if p is Vector2 else Vector2.ZERO

func _station_position(station_id: StringName) -> Vector2:
	if state == null or station_id.is_empty():
		return Vector2.ZERO
	return _station_position_of(state.get_station(station_id))

func _primary_station_def(well_id: StringName) -> Variant:
	if state == null or not state.has_method("get_well"):
		return null
	var well: Variant = state.get_well(well_id)
	if well == null:
		return null
	var stations: Variant = well.get("stations")
	if stations is Array and not (stations as Array).is_empty():
		var primary_id := StringName(String(well.get("primary_station_id")))
		for st in (stations as Array):
			if st != null and StringName(String(st.get("station_id"))) == primary_id:
				return st
		return (stations as Array)[0]
	return null

## 远程操作者舰的生成点：优先在本井主要空间站对角外侧安全锚位（距站心 360px，泊位校验半径 220px 之外，
## 且避开站体碰撞包围盒、直线进站路径穿过站体间隙），来宾需正常飞行一小段并减速到靠泊速度内再发 dock 命令，
## 由权威端校验位置/速度/站点/泊位。
func _default_spawn_position(well_id: StringName) -> Vector2:
	var station: Variant = _primary_station_def(well_id)
	if station != null:
		var slot := _net_ships.size() % (SPAWN_OFFSETS as Array).size()
		return _station_position_of(station) + (SPAWN_OFFSETS[slot] as Vector2)
	var host: Variant = _host_for(well_id)
	var anchor: Vector2 = Vector2.ZERO
	var found := false
	if host != null and host.has_method("ships"):
		for other in host.ships():
			if _ship_alive(other):
				anchor = other.position
				found = true
				break
	if not found and state != null and state.has_method("get_well"):
		var well: Variant = state.get_well(well_id)
		if well != null:
			var gate: Variant = well.get("jump_gate_position")
			if gate is Vector2:
				anchor = gate as Vector2
				found = true
	if not found:
		anchor = Vector2(300.0, 0.0)
	return anchor + Vector2(130.0 + 80.0 * float(_net_ships.size()), -90.0 - 30.0 * float(_net_ships.size()))

# ---------------------------------------------------------------------------
# 来宾舰唯一持久身份与真实舰体状态（HP/盾/弹药/冷却/热量/姿态/死亡）
# 状态行字段与 BattlefieldHost.snapshot_state() 的 ships 行一致，另加 operator/well/dead/death_event_sent；
# 停靠时保留同一 Ship 节点（host.remove_ship(ship,false) 暂存），离泊同舰复用；重启后按记录重建并回写状态。

func _ship_record(ship_id: StringName) -> Dictionary:
	return _ship_records.get(ship_id, {})

func _ship_record_dead(ship_id: StringName) -> bool:
	if ship_id.is_empty():
		return false
	var rec: Variant = _ship_records.get(ship_id, null)
	return rec is Dictionary and bool((rec as Dictionary).get("dead", false))

func _sync_ship_records() -> void:
	for sid in _net_ships.keys():
		var entry: Dictionary = _net_ships[sid]
		if bool(entry.get("dead", false)):
			continue
		var ship: Variant = entry.get("ship")
		if not _ship_alive(ship):
			continue
		var ship_id := StringName(String(sid))
		var op_id := StringName(String(entry.get("operator", &"")))
		var row := _capture_ship_row(ship_id, op_id, StringName(entry.get("well", &"")), ship, false, bool(entry.get("death_event_sent", false)))
		if not row.is_empty():
			_ship_records[ship_id] = row
	for sid2 in _docked_ships.keys():
		var entry2: Dictionary = _docked_ships[sid2]
		var ship2: Variant = entry2.get("ship")
		if not _ship_alive(ship2):
			continue
		var ship_id2 := StringName(String(sid2))
		var op_id2 := StringName(String(entry2.get("operator", &"")))
		var row2 := _capture_ship_row(ship_id2, op_id2, StringName(entry2.get("well", &"")), ship2, false, false)
		if not row2.is_empty():
			_ship_records[ship_id2] = row2

func _capture_ship_row(ship_id: StringName, operator: StringName, well: StringName, ship: Variant, dead: bool, death_event_sent: bool) -> Dictionary:
	if ship == null or not is_instance_valid(ship):
		return {}
	var weapon_rows: Array = []
	var slots: Variant = ship.get("weapon_slots")
	if slots is Array:
		for slot in (slots as Array):
			if not is_instance_valid(slot) or not is_instance_valid(slot.get("weapon")):
				weapon_rows.append({})
				continue
			var w: Variant = slot.get("weapon")
			weapon_rows.append({
				"ammo": int(w.get("ammo")),
				"cooldown_left": float(w.get("cooldown_left")),
				"can_fire": bool(w.get("can_fire")),
				"regen_bank": float(w.get("_ammo_regen_bank")),
				"sustain_left": float(w.get("_sustain_left")) if w is LaserWeapon else 0.0,
				"damage_accum": float(w.get("_damage_accum")) if w is LaserWeapon else 0.0,
				"firing_team": int(w.get("_firing_team_id")) if w is LaserWeapon else -1,
			})
	while weapon_rows.size() < 4:
		weapon_rows.append({})
	var rot_node := 0.0
	var rn: Variant = ship.get("rotation_node")
	if rn != null and is_instance_valid(rn):
		rot_node = float(rn.get("rotation"))
	var pos: Variant = ship.get("position")
	var vel: Variant = ship.get("velocity")
	return {
		"operator": operator, "well": well, "entity_id": String(ship_id),
		"name": String(ship.get("name")), "team": int(ship.get("team_id")),
		"position": pos if pos is Vector2 else Vector2.ZERO, "rotation": float(ship.get("rotation")),
		"rotation_node": rot_node, "velocity": vel if vel is Vector2 else Vector2.ZERO,
		"hp": int(ship.get("hp")), "shield": float(ship.get("shield")),
		"since_last_hit": float(ship.get("_since_last_hit")),
		"cooling_remaining": float(ship.get("cooling_remaining")),
		"overheated": bool(ship.get("overheated")),
		"weapons_armed": bool(ship.get("weapons_armed")),
		"weapons": weapon_rows, "dead": dead, "death_event_sent": death_event_sent,
	}

## 把战斗检查点 ships 行写回真实 Ship（与 BattlefieldHost._apply_ship_row 语义一致；只调用现有公开/既有字段）。
func _apply_ship_row(ship: Variant, row: Dictionary) -> void:
	if ship == null or not is_instance_valid(ship) or row.is_empty():
		return
	if row.get("position", null) is Vector2:
		ship.position = row.position
	ship.rotation = float(row.get("rotation", ship.rotation))
	if ship.rotation_node != null:
		ship.rotation_node.rotation = float(row.get("rotation_node", ship.rotation_node.rotation))
	if row.get("velocity", null) is Vector2:
		ship.velocity = row.velocity
	ship.hp = clampi(int(row.get("hp", ship.hp)), 0, ship.hp_max)
	ship.shield = clampf(float(row.get("shield", ship.shield)), 0.0, ship.shield_max)
	ship._since_last_hit = maxf(0.0, float(row.get("since_last_hit", ship._since_last_hit)))
	ship.cooling_remaining = clampf(float(row.get("cooling_remaining", ship.cooling_remaining)), 0.0, ship.heat_capacity)
	ship.overheated = bool(row.get("overheated", ship.overheated))
	ship.weapons_armed = bool(row.get("weapons_armed", ship.weapons_armed))
	ship.notify_transform_changed()
	var weapon_rows: Variant = row.get("weapons", [])
	if weapon_rows is Array:
		for i in mini((weapon_rows as Array).size(), ship.weapon_slots.size()):
			var w_row: Variant = (weapon_rows as Array)[i]
			if not (w_row is Dictionary) or (w_row as Dictionary).is_empty():
				continue
			var slot: Variant = ship.weapon_slots[i]
			if slot == null or not is_instance_valid(slot) or not is_instance_valid(slot.get("weapon")):
				continue
			var w: Variant = slot.get("weapon")
			var wr: Dictionary = w_row
			w.set("ammo", clampi(int(wr.get("ammo", int(w.get("ammo")))), 0, int(w.get("max_ammo"))))
			w.set("cooldown_left", maxf(0.0, float(wr.get("cooldown_left", float(w.get("cooldown_left"))))))
			w.set("can_fire", bool(wr.get("can_fire", bool(w.get("can_fire")))))
			w.set("_ammo_regen_bank", float(wr.get("regen_bank", float(w.get("_ammo_regen_bank")))))
			if w is LaserWeapon:
				(w as LaserWeapon).restore_battle_state(float(wr.get("sustain_left", 0.0)), float(wr.get("damage_accum", 0.0)), int(wr.get("firing_team", -1)))

func _new_net_ship_node(operator: StringName, ship_id: StringName) -> Ship:
	var packed: PackedScene = load(RpgCatalog.SHIP_FIGHTER_SCENE_PATH) as PackedScene
	if packed == null:
		return null
	var ship := packed.instantiate() as Ship
	if ship == null:
		return null
	ship.name = "NetPlayer_" + String(ship_id)
	ship.team_id = 0
	ship.use_player_pilot = false
	ship.weapons_armed = true
	var loadout := ShipLoadout.make_default()
	loadout.hp_max = maxi(loadout.hp_max, 260)
	loadout.shield_max = maxf(loadout.shield_max, 40.0)
	ship.loadout = loadout
	return ship

func _connect_net_ship_died(ship: Variant, ship_id: StringName, entry: Dictionary) -> void:
	if ship == null or not is_instance_valid(ship) or bool(entry.get("died_connected", false)):
		return
	ship.died.connect(_on_net_ship_died.bind(ship_id))
	entry["died_connected"] = true

## 恢复/停靠时把驾驶员瞄准方向对齐当前船体朝向，避免恢复后下一 tick 被默认 aim 拉回 +x（保持太空姿态）。
func _set_pilot_aim(pilot: Variant, angle: float) -> void:
	if pilot == null or not is_instance_valid(pilot):
		return
	var cmd: Variant = pilot.get("command")
	if cmd is ShipCommand:
		(cmd as ShipCommand).aim_direction = Vector2.from_angle(angle)

## 真实舰船死亡回调（致命命中在战斗推进或断线托管压力中同步触发）：立即抓取死亡状态并持久化，之后重连/离泊/重启都不复活。
func _on_net_ship_died(ship_id: StringName) -> void:
	var entry: Dictionary = _net_ships.get(ship_id, {})
	if entry.is_empty() or bool(entry.get("dead", false)):
		return
	entry["dead"] = true
	entry["offline_at_death"] = StringName(ship_control.get(ship_id, &"")) == &"autopilot_evacuate"
	var ship: Variant = entry.get("ship")
	var operator := StringName(String(entry.get("operator", &"")))
	var well := StringName(String(entry.get("well", &"")))
	if ship != null and is_instance_valid(ship):
		var row := _capture_ship_row(ship_id, operator, well, ship, true, false)
		if not row.is_empty():
			_ship_records[ship_id] = row
	_set_ship_control(ship_id, &"dead")
	_offline_since.erase(ship_id)
	pending_inputs.erase(ship_id)

## 战斗桥已通过 RpgNetRuntime.publish_event 发布过该舰的 ship_destroyed（带 event_key）时，端口不再重复发布同名事件。
func _session_has_ship_destroyed(session: Variant, ship_id: StringName) -> bool:
	if session == null:
		return false
	var rows: Variant = session.get("events")
	if not rows is Array:
		return false
	for i in range((rows as Array).size() - 1, -1, -1):
		var ev: Variant = (rows as Array)[i]
		if not ev is Dictionary:
			continue
		if StringName((ev as Dictionary).get("kind", &"")) != &"ship_destroyed":
			continue
		var payload: Variant = (ev as Dictionary).get("payload", {})
		if payload is Dictionary and StringName(String((payload as Dictionary).get("ship", ""))) == ship_id:
			return true
	return false

func _handle_net_ship_death(ship_id: StringName, entry: Dictionary, events: Array, session: Variant = null) -> void:
	if not bool(entry.get("dead", false)):
		entry["dead"] = true
	if not bool(entry.get("death_event_sent", false)):
		entry["death_event_sent"] = true
		var rec: Dictionary = _ship_records.get(ship_id, {})
		if not rec.is_empty():
			rec["dead"] = true
			rec["death_event_sent"] = true
			_ship_records[ship_id] = rec
		var operator := StringName(String(entry.get("operator", &"")))
		var was_offline := bool(entry.get("offline_at_death", false)) or StringName(ship_control.get(ship_id, &"")) == &"autopilot_evacuate"
		if operators.has(operator):
			(operators[operator] as Dictionary).control_mode = &"dead"
		if session != null and session.operators.has(operator):
			session.operators[operator].control_mode = &"dead"
		_set_ship_control(ship_id, &"dead")
		if not _session_has_ship_destroyed(session, ship_id):
			events.append({"kind": &"ship_destroyed", "well": StringName(String(entry.get("well", &""))),
				"payload": {"ship": ship_id, "operator": operator, "offline": was_offline}})
	_net_ships.erase(ship_id)
	_offline_since.erase(ship_id)
	pending_inputs.erase(ship_id)

func _spawn_net_ship(operator: StringName, ship_id: StringName, well: StringName, ship: Ship, pilot: Variant,
		spawn_pos: Vector2, record: Dictionary, apply_record: bool, override_pose: bool) -> Dictionary:
	var host: Variant = _ensure_host(well)
	if host == null:
		return {}
	var scene_path := RpgCatalog.SHIP_FIGHTER_SCENE_PATH
	var spawned: Variant = host.spawn_ship(ship, {
		"name": ship.name, "team": 0, "position": spawn_pos, "entity_id": ship_id, "role": &"player",
		"pilot": pilot, "weapons_armed": bool(ship.weapons_armed),
		"meta": {"rpg_net_operator": operator, "rpg_net_ship": ship_id},
	})
	if spawned == null:
		return {}
	if apply_record and not record.is_empty():
		_apply_ship_row(spawned, record)
		if ship.rotation_node != null and record.has("rotation_node"):
			_set_pilot_aim(pilot, float(record.get("rotation_node", 0.0)))
	if override_pose:
		spawned.position = spawn_pos
		spawned.velocity = Vector2.ZERO
	var entry := {"ship": spawned, "pilot": pilot, "well": well, "operator": operator,
		"death_event_sent": false, "died_connected": false, "scene_path": scene_path}
	_connect_net_ship_died(spawned, ship_id, entry)
	_net_ships[ship_id] = entry
	_set_ship_control(ship_id, &"player")
	_ship_owner[ship_id] = operator
	_register_net_space_player(operator, well)
	var captured := _capture_ship_row(ship_id, operator, well, spawned, false, false)
	if not captured.is_empty():
		_ship_records[ship_id] = captured
	return entry

## 远程操作者上线时在其所在井生成/恢复真实玩家舰（持久 entity id = ship_id，驾驶员 = RpgNetPilot）。
## - 已有存活舰：直接复用；
## - 已有持久舰体记录（重启恢复）：在记录姿态生成并回写 HP/盾/弹药/冷却/热量（不回血）；
## - 记录为死亡：不生成（死亡状态持久，重连/重启不复活）；
## - 首次上线无记录：在主要空间站对角安全锚位生成并记录。
func _ensure_operator_ship(operator: StringName, spawn_override: Variant = null) -> Dictionary:
	if not operators.has(operator) or state == null:
		return {}
	var op: Dictionary = operators[operator]
	if bool(op.get("host_player", false)):
		return {}
	if not _operator_docked(operator).is_empty():
		return {}
	var ship_id := StringName(op.get("ship", &""))
	if ship_id.is_empty():
		return {}
	if _net_ships.has(ship_id):
		var existing: Dictionary = _net_ships[ship_id]
		if bool(existing.get("dead", false)) or _ship_record_dead(ship_id):
			return {}
		if _ship_alive(existing.get("ship")):
			return existing
		_net_ships.erase(ship_id)
	if _ship_record_dead(ship_id):
		return {}
	var record: Dictionary = _ship_records.get(ship_id, {})
	var well := StringName(op.get("well", &""))
	if not record.is_empty() and not StringName(String(record.get("well", &""))).is_empty():
		well = StringName(String(record.get("well", &"")))
	if well.is_empty():
		well = StringName(state.current_well_id)
		op.well = well
	var host: Variant = _ensure_host(well)
	if host == null:
		return {}
	var ship := _new_net_ship_node(operator, ship_id)
	if ship == null:
		return {}
	var pilot: Variant = PilotScript.new()
	pilot.ship_id = ship_id
	pilot.operator_id = operator
	var has_record := not record.is_empty() and record.get("position", null) is Vector2
	var spawn_pos := _default_spawn_position(well)
	if has_record and not (spawn_override is Vector2):
		spawn_pos = record.position
	elif spawn_override is Vector2:
		spawn_pos = spawn_override as Vector2
	var entry := _spawn_net_ship(operator, ship_id, well, ship, pilot, spawn_pos, record, has_record, spawn_override is Vector2)
	if entry.is_empty():
		ship.queue_free()
		return {}
	return entry

func _set_ship_control(ship_id: StringName, control: StringName) -> void:
	ship_control[ship_id] = control

# ---------------------------------------------------------------------------
# RpgAuthorityPort 实现

func operator_context(operator: StringName, _session: Variant) -> Dictionary:
	if not operators.has(operator) or state == null:
		return {}
	var op: Dictionary = operators[operator]
	var ships: Array = []
	for sid in op.ships:
		var id := StringName(sid)
		if defense != null and defense.ships.has(id):
			ships.append(id)
		elif _net_ships.has(id) or _docked_ships.has(id) or (id == host_ship_id and bool(op.get("host_player", false))):
			ships.append(id)
	var well := StringName(op.get("well", &""))
	if well.is_empty():
		well = StringName(state.current_well_id)
	var control_mode := StringName(op.get("control_mode", &"player"))
	var primary_ship := StringName(op.get("ship", &""))
	if not bool(op.get("host_player", false)):
		if _ship_record_dead(primary_ship):
			control_mode = &"dead"
		elif not _operator_docked(operator).is_empty():
			control_mode = &"docked"
	return {"well": well, "ship": primary_ship, "ships": ships,
		"control_mode": control_mode, "name": String(operator)}

func controls_ship(operator: StringName, ship_id: StringName, session: Variant) -> bool:
	if state == null or not operators.has(operator):
		return false
	var op: Dictionary = operators[operator]
	if not (op.ships as Array).has(ship_id):
		return false
	# 停靠中/已毁的来宾不控制任何舰船（ShipCommand 拒绝；须先 undock 离泊；死亡状态不复活）。
	if not bool(op.get("host_player", false)):
		if not _operator_docked(operator).is_empty() or _ship_record_dead(ship_id):
			return false
	if bool(op.get("host_player", false)) and ship_id == host_ship_id:
		return _ship_alive(_host_player_ship())
	if defense != null and defense.ships.has(ship_id):
		return _capable(defense.ships[ship_id]) and StringName(ship_control.get(ship_id, &"autopilot")) == &"player"
	var entry: Dictionary = _net_ship_entry(ship_id)
	if entry.is_empty() or bool(entry.get("dead", false)):
		return false
	return _ship_alive(entry.get("ship")) and StringName(ship_control.get(ship_id, &"")) == &"player"

func apply_ship_input(operator: StringName, ship_id: StringName, input: Dictionary, tick: int, session: Variant) -> Dictionary:
	if not controls_ship(operator, ship_id, session):
		return {"ok": false, "code": "forbidden_ship", "reason": "该舰不由操作者控制或不可用"}
	var normalized: Dictionary = ShipInput.sanitize(input)
	var entry: Dictionary = _net_ship_entry(ship_id)
	if not entry.is_empty():
		var pilot: Variant = entry.get("pilot")
		if pilot != null and is_instance_valid(pilot) and pilot.has_method("set_authoritative_input"):
			pilot.set_authoritative_input(normalized)
	var well := &""
	if not entry.is_empty():
		well = StringName(entry.well)
	elif state != null:
		well = StringName(state.current_well_id)
	pending_inputs[ship_id] = {"operator": operator, "ship": ship_id, "input": normalized.duplicate(true), "tick": tick, "well": well}
	return {"ok": true, "code": "ok", "reason": "", "result": {"ship": ship_id, "tick": tick, "well": well, "operator": operator}}

func on_operator_online(operator: StringName, _resume: bool, session: Variant) -> Dictionary:
	if not operators.has(operator):
		return {"control": "player"}
	var op: Dictionary = operators[operator]
	if bool(op.get("host_player", false)):
		op.control_mode = &"player"
		_set_ship_control(host_ship_id, &"player")
		return {"control": "player"}
	if not _operator_docked(operator).is_empty():
		# 停靠中（含重启恢复后）重连：保持实际泊位，不生成舰船，控制方式 docked。
		op.control_mode = &"docked"
		var docked_ship := StringName(op.get("ship", &""))
		if not docked_ship.is_empty():
			_set_ship_control(docked_ship, &"docked")
		return {"control": "docked"}
	var ship_id := StringName(op.get("ship", &""))
	if _ship_record_dead(ship_id):
		# 死亡状态持久：重连/重启不复活，不生成新舰。
		op.control_mode = &"dead"
		_set_ship_control(ship_id, &"dead")
		return {"control": "dead"}
	_ensure_operator_ship(operator)
	op.control_mode = &"player"
	for sid in op.ships:
		var id := StringName(sid)
		_set_ship_control(id, &"player")
		_offline_since.erase(id)
		var entry: Dictionary = _net_ship_entry(id)
		if not entry.is_empty():
			var pilot: Variant = entry.get("pilot")
			if pilot != null and is_instance_valid(pilot) and pilot.has_method("set_evacuating"):
				pilot.set_evacuating(false)
	return {"control": "player"}

func on_operator_offline(operator: StringName, _reason: StringName, session: Variant) -> Dictionary:
	if not operators.has(operator):
		return {"control": &"autopilot_evacuate"}
	var op: Dictionary = operators[operator]
	if bool(op.get("host_player", false)):
		return {"control": "player"}
	if not _operator_docked(operator).is_empty():
		# 停靠中的来宾离线：保持停靠与泊位（无舰船可托管/受击），重连仍停靠。
		op.control_mode = &"docked"
		return {"control": "docked"}
	if _ship_record_dead(StringName(op.get("ship", &""))):
		op.control_mode = &"dead"
		return {"control": "dead"}
	op.control_mode = &"autopilot_evacuate"
	var now_tick := int(session.tick) if session != null else 0
	for sid in op.ships:
		var id := StringName(sid)
		if not _net_ships.has(id) and (defense == null or not defense.ships.has(id)):
			continue
		_set_ship_control(id, &"autopilot_evacuate")
		_offline_since[id] = now_tick
		var entry: Dictionary = _net_ship_entry(id)
		if not entry.is_empty():
			var pilot: Variant = entry.get("pilot")
			if pilot != null and is_instance_valid(pilot) and pilot.has_method("set_evacuating"):
				pilot.set_evacuating(true)
	return {"control": &"autopilot_evacuate"}

## 权威会话每 tick 调用：断线托管压力（可配）与真实战果事件；舰船不因掉线移除；死亡状态持久化（不复活）。
func tick(_tick: int, _session: Variant) -> Array:
	var events: Array = []
	for sid in _net_ships.keys():
		var entry: Dictionary = _net_ships[sid]
		var ship_id := StringName(String(sid))
		if bool(entry.get("dead", false)) or _ship_record_dead(ship_id):
			_handle_net_ship_death(ship_id, entry, events, _session)
			continue
		var ship: Variant = entry.get("ship")
		if ship == null or not is_instance_valid(ship):
			continue
		var offline: bool = StringName(ship_control.get(ship_id, &"")) == &"autopilot_evacuate"
		if offline and offline_damage_per_tick > 0.0 and not bool(ship.is_dead):
			ship.hit(offline_damage_per_tick, CombatDamage.Type.UNTYPED)
		if bool(entry.get("dead", false)) or _ship_record_dead(ship_id) or (is_instance_valid(ship) and bool(ship.is_dead)):
			_handle_net_ship_death(ship_id, entry, events, _session)
	# 死亡记录已落盘但尚未发事件（如存档发生在死亡与 tick 之间）：补发一次 ship_destroyed。
	for rec_sid in _ship_records.keys():
		var rec: Variant = _ship_records[rec_sid]
		if not rec is Dictionary:
			continue
		if bool((rec as Dictionary).get("dead", false)) and not bool((rec as Dictionary).get("death_event_sent", false)):
			var rec_id := StringName(String(rec_sid))
			if _net_ships.has(rec_id):
				continue
			(rec as Dictionary)["death_event_sent"] = true
			_ship_records[rec_id] = rec
			var rec_op := StringName(String((rec as Dictionary).get("operator", &"")))
			if _session != null and _session.operators.has(rec_op):
				_session.operators[rec_op].control_mode = &"dead"
			if not _session_has_ship_destroyed(_session, rec_id):
				events.append({"kind": &"ship_destroyed", "well": StringName(String((rec as Dictionary).get("well", &""))),
					"payload": {"ship": rec_id, "operator": rec_op, "offline": bool((rec as Dictionary).get("offline_at_death", false))}})
	# 政策版本/保护贸易/待生效数量/任期变化 → 可靠事件（覆盖周期结算生效等世界时钟侧变化；首 tick 只建立基线）。
	if state != null and state.governance != null:
		var seen_now := {}
		for w in state.governance.regions:
			var r: RegionalState = state.governance.regions[w] as RegionalState
			if r == null:
				continue
			var sig := {"version": int(r.version), "protect_trade": bool(r.protect_trade), "pending": _pending_count(r), "term": int(r.term)}
			seen_now[w] = sig
			if _policy_seen.is_empty():
				continue
			var prev: Dictionary = _policy_seen.get(w, {})
			if prev.is_empty() or int(prev.version) != int(sig.version) or bool(prev.protect_trade) != bool(sig.protect_trade) or int(prev.pending) != int(sig.pending) or int(prev.term) != int(sig.term):
				events.append({"kind": &"policy_changed", "well": StringName(w),
					"payload": {"well": StringName(w), "version": int(sig.version), "protect_trade": bool(sig.protect_trade), "pending": int(sig.pending), "term": int(sig.term), "holder": String(r.holder)}})
		_policy_seen = seen_now
	return events

func _operator_for_ship(ship: Variant, sid: StringName, existing: Dictionary) -> StringName:
	var meta_op: Variant = ship.get_meta(&"rpg_net_operator") if ship.has_meta(&"rpg_net_operator") else null
	if meta_op != null and not String(meta_op).is_empty():
		return StringName(meta_op)
	if sid == host_ship_id and operators.has(host_operator):
		return host_operator
	if _ship_owner.has(sid):
		return StringName(_ship_owner[sid])
	if not existing.is_empty() and not StringName(existing.get("operator", &"")).is_empty():
		return StringName(existing.operator)
	return &""

func _host_ship_row(ship: Variant, sid: StringName, well_id: StringName, viewer: StringName, viewer_ships: Array,
		existing: Dictionary, session: Variant) -> Dictionary:
	var pos: Vector2 = ship.position
	var vel: Vector2 = ship.velocity
	var operator_id := _operator_for_ship(ship, sid, existing)
	var online := false
	if not operator_id.is_empty():
		online = bool(session.is_operator_online(operator_id)) if session != null else true
	var control := StringName(ship_control.get(sid, &"npc"))
	if operator_id.is_empty():
		control = &"npc"
	var alive: bool = not bool(ship.is_dead)
	var row: Dictionary = existing.duplicate(true)
	if row.is_empty():
		row = {"id": sid, "name": String(ship.name), "class": &"fighter", "well": well_id, "station": &"",
			"owner": operator_id, "operator": operator_id, "order_version": 0, "order_id": 0, "state": &"space"}
	row["id"] = sid
	row["well"] = well_id
	row["x"] = pos.x
	row["y"] = pos.y
	row["vx"] = vel.x
	row["vy"] = vel.y
	# 船体朝向在 rotation_node 上（根节点 rotation 恒为 0）；来宾呈现按此旋转船体。
	row["rotation"] = float(ship.rotation_node.rotation) if ship.rotation_node != null else float(ship.rotation)
	row["hp"] = int(ship.hp)
	row["max_hp"] = int(ship.hp_max)
	row["shield"] = float(ship.shield)
	row["max_shield"] = float(ship.shield_max)
	row["alive"] = alive
	row["present"] = true
	row["team"] = int(ship.team_id)
	row["role"] = StringName(ship.get_meta(&"battle_role", &"")) if ship.has_meta(&"battle_role") else &""
	row["operator"] = operator_id
	row["online"] = online
	row["control"] = control
	row["destroyed"] = not alive
	row["viewer_controls"] = viewer == operator_id and (viewer_ships as Array).has(sid) and online and alive and control == &"player"
	row["weapons_armed"] = bool(ship.weapons_armed)
	# 只读呈现所需的船体场景路径（来宾不加载 UniverseState，按快照选择同款舰船美术）。
	var scene_path := ""
	if sid == host_ship_id and state != null and state.has_method("active_ship_info"):
		scene_path = String(state.active_ship_info().get("scene_path", ""))
	elif _net_ships.has(sid):
		scene_path = String((_net_ships[sid] as Dictionary).get("scene_path", ""))
	row["scene_path"] = scene_path if not scene_path.is_empty() else RpgCatalog.SHIP_FIGHTER_SCENE_PATH
	return row

func _garrison_versions() -> Dictionary:
	var out := {}
	if defense == null:
		return out
	var garrison: Variant = defense.get("garrison")
	if garrison == null:
		return out
	var reqs: Variant = garrison.get("requirements")
	if reqs is Dictionary:
		for station in (reqs as Dictionary):
			var row: Variant = reqs[station]
			if row is Dictionary:
				out[String(station)] = int(row.get("updated_tick", 0))
	return out

func _well_art(well_id: StringName) -> Dictionary:
	var out := {"well_name": String(well_id), "theme": {}, "stations": [], "gate": {}}
	if state == null or not state.has_method("get_well"):
		return out
	var well: Variant = state.get_well(well_id)
	if well == null:
		return out
	var display_name: Variant = well.get("display_name")
	if display_name != null and not String(display_name).is_empty():
		out["well_name"] = String(display_name)
	var tint: Variant = well.get("ambient_tint")
	if tint is Color:
		var c: Color = tint
		out["theme"] = {"bg_color": [c.r, c.g, c.b, c.a]}
	var station_rows: Array = []
	var stations: Variant = well.get("stations")
	if stations is Array:
		var primary_id: StringName = StringName(String(well.get("primary_station_id")))
		for st in (stations as Array):
			if st == null:
				continue
			var pos: Variant = st.get("position")
			var p: Vector2 = pos if pos is Vector2 else Vector2.ZERO
			station_rows.append({"id": StringName(String(st.get("station_id"))), "name": String(st.get("display_name")),
				"x": p.x, "y": p.y, "primary": StringName(String(st.get("station_id"))) == primary_id})
	out["stations"] = station_rows
	var gate: Variant = well.get("jump_gate_position")
	if gate is Vector2:
		var gp: Vector2 = gate
		out["gate"] = {"x": gp.x, "y": gp.y, "name": "星图跃迁门"}
	return out

func well_snapshot(session: Variant, well_id: StringName, viewer: StringName) -> Dictionary:
	var snap := {"ships": [], "orders_next_id": int(defense.orders.next_id) if defense != null else 0,
		"garrison_versions": _garrison_versions(), "room": {"name": room_name, "host": String(host_operator)}}
	if defense == null or state == null:
		return snap
	var art := _well_art(well_id)
	for key in art:
		snap[key] = art[key]
	for key in _market_snapshot(well_id, viewer):
		snap[key] = _market_snapshot(well_id, viewer)[key]
	for key in _policy_snapshot(well_id, viewer):
		snap[key] = _policy_snapshot(well_id, viewer)[key]
	var rows: Dictionary = {}
	var base: Dictionary = super.well_snapshot(session, well_id, viewer)
	if base.get("ships", []) is Array:
		for row in base.ships:
			if row is Dictionary and row.has("id"):
				rows[StringName(row.id)] = (row as Dictionary).duplicate(true)
	var viewer_ships: Array = []
	if operators.has(viewer) and operators[viewer].get("ships", null) is Array:
		viewer_ships = operators[viewer].ships
	var host: Variant = _host_for(well_id)
	if host != null and host.has_method("ships"):
		for ship in host.ships():
			if ship == null or not is_instance_valid(ship) or bool(ship.is_dead):
				continue
			var sid := _ship_id_of(ship)
			if sid.is_empty():
				continue
			var existing: Dictionary = rows.get(sid, {})
			rows[sid] = _host_ship_row(ship, sid, well_id, viewer, viewer_ships, existing, session)
	var ids: Array = rows.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var out_rows: Array = []
	if snapshot_radius > 0.0:
		var anchor_ok := false
		var anchor_x := 0.0
		var anchor_y := 0.0
		for sid in ids:
			var r: Dictionary = rows[sid]
			if (viewer_ships as Array).has(sid) and r.has("x") and r.has("y"):
				anchor_x = float(r.x)
				anchor_y = float(r.y)
				anchor_ok = true
				break
		for sid in ids:
			var row: Dictionary = rows[sid]
			if anchor_ok and not (viewer_ships as Array).has(sid) and row.has("x") and row.has("y"):
				var dx := float(row.x) - anchor_x
				var dy := float(row.y) - anchor_y
				if dx * dx + dy * dy > snapshot_radius * snapshot_radius:
					continue
			out_rows.append(row)
	else:
		for sid in ids:
			out_rows.append(rows[sid])
	snap["ships"] = out_rows
	return snap

# ---------------------------------------------------------------------------
# 业务命令：继承 military_order / garrison_update，扩展军令编辑与驻防增援（全部带目标版本）

func _order_edit_state(order_id: int, org_id: StringName) -> Dictionary:
	var next_id := int(defense.orders.next_id) if defense != null else 0
	var org_version := 1
	if defense != null and defense.orgs.has(org_id):
		org_version = int(defense.orgs[org_id].get("version", 1))
	var order_version := 0
	if defense != null and order_id > 0:
		var order: Dictionary = defense.order(order_id)
		if not order.is_empty():
			order_version = int(order.get("version", 0))
	return {"next_order_id": next_id, "order_id": order_id, "order_version": order_version,
		"org_version": org_version, "target_version_kind": "order_version"}

func _reinforce_state(station_id: StringName) -> Dictionary:
	var st: Dictionary = _garrison_state(station_id)
	st["next_order_id"] = int(defense.orders.next_id) if defense != null else 0
	st["target_version_kind"] = "orders_next_id"
	return st

func command_permission(operator: StringName, command: Dictionary, session: Variant) -> Dictionary:
	var kind := StringName(String(command.get("kind", "")))
	if kind == &"military_order" or kind == &"garrison_update":
		return super.command_permission(operator, command, session)
	if defense == null or state == null:
		return {"ok": false, "code": "no_defense", "reason": "未绑定 UniverseState/RpgDefense"}
	if not operators.has(operator):
		return {"ok": false, "code": "forbidden", "reason": "操作者未登记舰队/驻地"}
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	match kind:
		&"military_order_edit":
			if not _has_permission(operator, &"order"):
				return {"ok": false, "code": "forbidden", "reason": "无军令权限"}
			var order_id := int(payload.get("order_id", 0))
			var order: Dictionary = defense.order(order_id)
			if order.is_empty():
				return {"ok": true, "code": "ok", "reason": ""}
			var op_name := StringName(String(payload.get("op", "")))
			var auth_kind := op_name
			if op_name == &"append" or op_name == &"replace":
				var segs: Variant = payload.get("segments", payload.get("segment", {}))
				var first_seg: Dictionary = _first_segment(segs)
				auth_kind = StringName(String(first_seg.get("kind", &"")))
				if auth_kind.is_empty():
					auth_kind = &"any"
			var seg_now: Dictionary = defense.orders.current_segment(order)
			var well_id := StringName(String(seg_now.get("well", &"")))
			var auth: Dictionary = Access.military_authority(state, StringName(order.get("org", &"")), operator, auth_kind, well_id)
			if not bool(auth.get("ok", false)):
				return {"ok": false, "code": String(auth.get("code", "forbidden")), "reason": String(auth.get("reason", "无军令权限"))}
			return {"ok": true, "code": "ok", "reason": ""}
		&"garrison_reinforce":
			if not _has_permission(operator, &"garrison"):
				return {"ok": false, "code": "forbidden", "reason": "无驻防增援权限"}
			var station_id := StringName(String(payload.get("station", "")))
			var req: Dictionary = defense.garrison_requirement(station_id)
			if req.is_empty():
				return {"ok": false, "code": "unknown_requirement", "reason": "未知驻防需求"}
			var delegate := StringName(req.get("delegate", &""))
			if delegate.is_empty():
				return {"ok": false, "code": "no_delegate", "reason": "该站尚未指定委托部队"}
			if not Access.can_command_org(state, delegate, operator):
				return {"ok": false, "code": "forbidden", "reason": "无权调度该委托部队"}
			return {"ok": true, "code": "ok", "reason": ""}
		&"market_trade":
			if not _has_permission(operator, &"trade"):
				return {"ok": false, "code": "forbidden", "reason": "无交易权限"}
			var station := StringName(String(payload.get("station", "")))
			var commodity := StringName(String(payload.get("commodity", "")))
			var side := String(payload.get("side", ""))
			if station.is_empty() or commodity.is_empty() or not (side in ["buy", "sell"]):
				return {"ok": true, "code": "ok", "reason": ""}
			var market := state.market_for(station) as StationMarketState
			if market == null or not market.has_commodity(commodity):
				return {"ok": true, "code": "ok", "reason": ""}
			var st_well := StringName(state.station_well(station))
			var op_well := _operator_well(operator)
			if st_well.is_empty() or op_well != st_well:
				return {"ok": false, "code": "wrong_well", "reason": "只能在本井空间站交易（当前井 %s，站点井 %s）" % [String(op_well), String(st_well)]}
			var docked := _operator_docked(operator)
			if docked != station:
				return {"ok": false, "code": "not_docked", "reason": "须停靠在目标空间站才能交易（当前停靠：%s）" % (String(docked) if not docked.is_empty() else "太空中")}
			return {"ok": true, "code": "ok", "reason": ""}
		&"dock":
			if _is_host_op(operator):
				return {"ok": false, "code": "not_supported", "reason": "房主玩家使用原生场景靠泊，不走远程靠泊命令"}
			return {"ok": true, "code": "ok", "reason": ""}
		&"undock":
			if _is_host_op(operator):
				return {"ok": false, "code": "not_supported", "reason": "房主玩家使用原生场景离泊，不走远程离泊命令"}
			return {"ok": true, "code": "ok", "reason": ""}
		&"policy_batch_submit":
			if not _has_permission(operator, &"policy"):
				return {"ok": false, "code": "forbidden", "reason": "无政策权限"}
			var gov := StringName(String(payload.get("government", "")))
			var changes: Variant = payload.get("changes", [])
			if gov.is_empty() or not (changes is Array) or (changes as Array).is_empty():
				return {"ok": true, "code": "ok", "reason": ""}
			var book: Variant = state.governance.policy_book(state)
			for c in (changes as Array):
				if not (c is Dictionary) or not (c as Dictionary).has("well") or not (c as Dictionary).has("policy_id") or not (c as Dictionary).has("value"):
					return {"ok": true, "code": "ok", "reason": ""}
				var well := StringName(String((c as Dictionary).get("well", "")))
				var pid := StringName(String((c as Dictionary).get("policy_id", "")))
				var r: RegionalState = state.governance.region(well) as RegionalState
				var defn: Variant = book.definition(pid) if book != null else null
				if r == null or defn == null:
					return {"ok": true, "code": "ok", "reason": ""}
				if StringName(r.holder) != gov:
					return {"ok": false, "code": "forbidden", "reason": "目标井 %s 不属于该政府或治权主体（当前持有：%s）" % [String(well), String(r.holder)]}
				if not book.actor_has_permission(state, r, operator, defn):
					return {"ok": false, "code": "forbidden", "reason": "越权：没有 %s 的立法或治理权限" % String(well)}
			return {"ok": true, "code": "ok", "reason": ""}
		&"policy_batch_withdraw":
			if not _has_permission(operator, &"policy"):
				return {"ok": false, "code": "forbidden", "reason": "无政策权限"}
			var gov2 := StringName(String(payload.get("government", "")))
			var batch_id := int(payload.get("batch_id", 0))
			var book2: Variant = state.governance.policy_book(state)
			var batch: Dictionary = book2.find_batch(batch_id) if book2 != null else {}
			if batch.is_empty() or StringName(String(batch.get("government", ""))) != gov2:
				return {"ok": true, "code": "ok", "reason": ""}
			if String(batch.get("status", "")) != "pending":
				return {"ok": true, "code": "ok", "reason": ""}
			var changes2: Array = batch.get("changes", [])
			if changes2.is_empty():
				return {"ok": true, "code": "ok", "reason": ""}
			var first: Dictionary = changes2[0]
			var r2: RegionalState = state.governance.region(StringName(String(first.get("well", "")))) as RegionalState
			var def2: Variant = book2.definition(StringName(String(first.get("policy_id", ""))))
			if r2 == null or def2 == null:
				return {"ok": true, "code": "ok", "reason": ""}
			if not book2.actor_has_permission(state, r2, operator, def2):
				return {"ok": false, "code": "forbidden", "reason": "无权撤回该政策批次"}
			return {"ok": true, "code": "ok", "reason": ""}
	return {"ok": true, "code": "ok", "reason": ""}

func command_apply(operator: StringName, command: Dictionary, session: Variant) -> Dictionary:
	var kind := StringName(String(command.get("kind", "")))
	if kind == &"military_order" or kind == &"garrison_update":
		return super.command_apply(operator, command, session)
	if defense == null or state == null:
		return {"ok": false, "code": "no_defense", "reason": "未绑定 UniverseState/RpgDefense"}
	var payload: Dictionary = command.get("payload", {}) if command.get("payload", {}) is Dictionary else {}
	var expected := int(command.get("target_version", -1))
	match kind:
		&"dock":
			return _apply_dock(operator, payload)
		&"undock":
			return _apply_undock(operator)
		&"market_trade":
			return _apply_market_trade(operator, payload, expected)
		&"policy_batch_submit":
			return _apply_policy_batch_submit(operator, command, payload, expected)
		&"policy_batch_withdraw":
			return _apply_policy_batch_withdraw(operator, payload, expected)
		&"military_order_edit":
			var order_id := int(payload.get("order_id", 0))
			var order: Dictionary = defense.order(order_id)
			if order.is_empty():
				return {"ok": false, "code": "unknown_order", "reason": "军令不存在", "state": _order_edit_state(order_id, &"")}
			var org_id := StringName(order.get("org", &""))
			var current_ver := int(order.get("version", 0))
			if expected != current_ver:
				return {"ok": false, "code": "version_conflict",
					"reason": "军令 #%d 版本已变化：当前 v%d，提交 v%d" % [order_id, current_ver, expected],
					"state": _order_edit_state(order_id, org_id)}
			var op_name := StringName(String(payload.get("op", "")))
			var options: Dictionary = payload.get("options", {}) if payload.get("options", {}) is Dictionary else {}
			var res: Dictionary = {}
			match op_name:
				&"append":
					var segs: Variant = payload.get("segments", null)
					var spec_rows: Array = []
					if segs is Array:
						spec_rows = segs as Array
					else:
						spec_rows = [payload.get("segment", {})]
					if spec_rows.is_empty():
						res = {"ok": false, "code": "bad_payload", "reason": "缺少追加的任务段"}
					for spec in spec_rows:
						if not (spec is Dictionary):
							res = {"ok": false, "code": "bad_payload", "reason": "任务段必须为字典"}
							break
						res = defense.append_segment(state, operator, order_id, spec, options)
						if not bool(res.get("ok", false)):
							break
				&"replace":
					var spec2: Variant = payload.get("segment", payload.get("segments", {}))
					if spec2 is Array:
						var arr2: Array = spec2
						spec2 = arr2[0] if not arr2.is_empty() else {}
					res = defense.replace_segment(state, operator, order_id, int(payload.get("index", -1)), spec2, options)
				&"reorder":
					res = defense.reorder_segment(state, operator, order_id, int(payload.get("from_index", -1)), int(payload.get("to_index", -1)))
				&"withdraw":
					res = defense.withdraw_order(state, operator, order_id, options)
				_:
					res = {"ok": false, "code": "unsupported_edit", "reason": "未知军令编辑操作：" + String(op_name)}
			var order_after: Dictionary = defense.order(order_id)
			var state_after := _order_edit_state(order_id, org_id)
			if not bool(res.get("ok", false)):
				return {"ok": false, "code": String(res.get("code", "rejected")), "reason": String(res.get("reason", "")), "state": state_after}
			var well_id := &""
			if not order_after.is_empty():
				var seg_now: Dictionary = defense.orders.current_segment(order_after)
				well_id = StringName(String(seg_now.get("well", &"")))
				if well_id.is_empty() and order_after.get("segments", []) is Array and not (order_after.segments as Array).is_empty():
					var first_seg: Dictionary = order_after.segments[0]
					well_id = StringName(String(first_seg.get("well", &"")))
			var new_ver := int(order_after.get("version", current_ver))
			return {"ok": true, "code": "ok", "reason": "",
				"result": {"order_id": order_id, "op": String(op_name), "order_version": new_ver,
					"state": String(order_after.get("state", &"")), "state_after": state_after},
				"state": state_after,
				"events": [{"kind": &"order_edited", "well": well_id,
					"payload": {"order_id": order_id, "op": String(op_name), "actor": operator, "org": org_id,
						"order_version": new_ver, "next_order_id": int(defense.orders.next_id)}}]}
		&"garrison_reinforce":
			var current_next := int(defense.orders.next_id)
			var station_id := StringName(String(payload.get("station", "")))
			if expected != current_next:
				return {"ok": false, "code": "version_conflict",
					"reason": "军令簿版本已变化：当前 %d，提交 %d" % [current_next, expected], "state": _reinforce_state(station_id)}
			var opts: Dictionary = payload.get("options", {}) if payload.get("options", {}) is Dictionary else {}
			var rres: Dictionary = defense.request_reinforcement(state, operator, station_id, opts)
			var st_after := _reinforce_state(station_id)
			if not bool(rres.get("ok", false)):
				return {"ok": false, "code": String(rres.get("code", "rejected")), "reason": String(rres.get("reason", "")), "state": st_after}
			var req_after: Dictionary = defense.garrison_requirement(station_id)
			var delegate := StringName(req_after.get("delegate", &""))
			var r_well := StringName(req_after.get("well", &""))
			return {"ok": true, "code": "ok", "reason": String(rres.get("reason", "")),
				"result": {"order_id": int(rres.get("order_id", 0)), "segment_id": String(rres.get("segment_id", "")),
					"state": String(rres.get("state", "")), "eta_tick": int(rres.get("eta_tick", -1)),
					"delegate": delegate, "state_after": st_after},
				"state": st_after,
				"events": [{"kind": &"order_issued", "well": r_well,
					"payload": {"order_id": int(rres.get("order_id", 0)), "org": delegate, "actor": operator,
						"type": "guard", "eta_tick": int(rres.get("eta_tick", -1)),
						"next_order_id": int(defense.orders.next_id), "reinforcement": true}}]}
	return {"ok": false, "code": "unsupported_command", "reason": "RpgSessionAuthorityPort 不支持的业务命令：" + String(command.get("kind", ""))}


# ---------------------------------------------------------------------------
# 真实市场交易 / 保护贸易政策批次（网络权威命令；单机接口不变）

func _is_host_op(operator: StringName) -> bool:
	return operators.has(operator) and bool((operators[operator] as Dictionary).get("host_player", false))

func _operator_well(operator: StringName) -> StringName:
	if not operators.has(operator):
		return &""
	var w := StringName(String((operators[operator] as Dictionary).get("well", &"")))
	if w.is_empty() and _is_host_op(operator) and state != null:
		w = StringName(state.current_well_id)
	return w

func _operator_docked(operator: StringName) -> StringName:
	if not operators.has(operator):
		return &""
	if _is_host_op(operator) and state != null:
		return StringName(state.docked_station_id)
	return StringName(String(operator_docked_station.get(operator, &"")))

func _operator_berth(operator: StringName) -> int:
	if not operators.has(operator):
		return -1
	if _is_host_op(operator):
		return -1
	if StringName(String(operator_docked_station.get(operator, &""))).is_empty():
		return -1
	return int(operator_berth.get(operator, -1))

func _operator_wallet(operator: StringName) -> int:
	if _is_host_op(operator) and state != null:
		return int(state.credits)
	return int(operator_wallets.get(operator, DEFAULT_GUEST_WALLET))

func _operator_cargo_map(operator: StringName) -> Dictionary:
	if _is_host_op(operator) and state != null:
		return state.cargo
	if not operator_cargo.has(operator):
		operator_cargo[operator] = {}
	return operator_cargo[operator]

func _operator_cargo_qty(operator: StringName, commodity: StringName) -> int:
	return int(_operator_cargo_map(operator).get(commodity, 0))

func _operator_cargo_cap(operator: StringName) -> int:
	if _is_host_op(operator) and state != null:
		return int(state.cargo_capacity())
	return int(operator_cargo_capacity.get(operator, DEFAULT_GUEST_CARGO_CAPACITY))

func _operator_used_cargo(operator: StringName) -> int:
	var map := _operator_cargo_map(operator)
	var total := 0
	for cid in map:
		var q := int(map[cid])
		if q <= 0:
			continue
		var def: Variant = state.commodities.get(cid) if state != null else null
		var vol := int(def.cargo_volume) if def != null else 1
		total += q * vol
	return total

func _operator_cargo_snapshot(operator: StringName) -> Dictionary:
	var out := {}
	var map := _operator_cargo_map(operator)
	for cid in map:
		var q := int(map[cid])
		if q > 0:
			out[String(cid)] = q
	return out

func _market_key(station: StringName, commodity: StringName) -> String:
	return "%s/%s" % [String(station), String(commodity)]

func _market_version(station: StringName, commodity: StringName) -> int:
	return int(market_versions.get(_market_key(station, commodity), 0))

func _market_state(station: StringName, commodity: StringName) -> Dictionary:
	var out := {"station": String(station), "commodity": String(commodity), "market_key": _market_key(station, commodity),
		"version": _market_version(station, commodity), "stock": 0, "buy_price": 0, "sell_price": 0}
	if state != null:
		var market := state.market_for(station) as StationMarketState
		if market != null and market.has_commodity(commodity):
			out["stock"] = market.stock_of(commodity)
			out["buy_price"] = market.buy_price(commodity)
			out["sell_price"] = market.sell_price(commodity)
	return out

func _bump_market_version(station: StringName, commodity: StringName) -> int:
	var key := _market_key(station, commodity)
	var v := int(market_versions.get(key, 0)) + 1
	market_versions[key] = v
	return v

func _market_snapshot(well_id: StringName, operator: StringName) -> Dictionary:
	var markets := {}
	var versions := {}
	if state != null and state.has_method("get_well"):
		var well: Variant = state.get_well(well_id)
		if well != null:
			var stations: Variant = well.get("stations")
			if stations is Array:
				for st in (stations as Array):
					if st == null:
						continue
					var sid := StringName(String(st.get("station_id")))
					var market := state.market_for(sid) as StationMarketState
					if market == null:
						continue
					var rows := {}
					var cids: Array = market.entries.keys()
					cids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
					for cid in cids:
						var v := _market_version(sid, StringName(cid))
						rows[String(cid)] = {"stock": market.stock_of(cid), "buy_price": market.buy_price(cid), "sell_price": market.sell_price(cid), "version": v}
						versions[_market_key(sid, StringName(cid))] = v
					markets[String(sid)] = rows
	return {"markets": markets, "market_versions": versions, "wallet": _operator_wallet(operator),
		"cargo": _operator_cargo_snapshot(operator), "cargo_capacity": _operator_cargo_cap(operator),
		"used_cargo": _operator_used_cargo(operator), "docked_station": String(_operator_docked(operator)),
		"berth": _operator_berth(operator),
		"clock_cycle": int(state.clock.cycle) if state != null else 0}

func _pending_count(r: RegionalState) -> int:
	var pending: Variant = r.get("pending")
	if pending is Dictionary and (pending as Dictionary).get("items") is Dictionary:
		var items: Dictionary = (pending as Dictionary).items
		var total := 0
		for key in items:
			var arr: Variant = items[key]
			if arr is Array:
				total += (arr as Array).size()
		return total
	return 0

func _policy_state_row(r: RegionalState) -> Dictionary:
	return {"version": int(r.version), "term": int(r.term), "protect_trade": bool(r.protect_trade), "pending": _pending_count(r),
		"holder": String(r.holder), "kind": "government" if int(r.kind) == int(RegionalState.Authority.GOVERNMENT) else "enterprise",
		"tax_rate": int(r.tax_bps), "service_level": int(r.service)}

func _policy_versions_all() -> Dictionary:
	var out := {}
	if state == null or state.governance == null:
		return out
	for w in state.governance.regions:
		var r: RegionalState = state.governance.regions[w] as RegionalState
		if r != null:
			out[String(w)] = int(r.version)
	return out

func _policy_state_all() -> Dictionary:
	var out := {}
	if state == null or state.governance == null:
		return out
	for w in state.governance.regions:
		var r: RegionalState = state.governance.regions[w] as RegionalState
		if r != null:
			out[String(w)] = _policy_state_row(r)
	return out

func _pending_batches_compact() -> Array:
	var out: Array = []
	if state == null or state.governance == null:
		return out
	var rows: Array = state.governance.policy_batches(state, &"", "pending")
	for b in rows:
		if not (b is Dictionary):
			continue
		var wells: Array = []
		for w in (b as Dictionary).get("wells", []):
			wells.append(String(w))
		var changes: Array = []
		for c in (b as Dictionary).get("changes", []):
			if c is Dictionary:
				changes.append({"well": String((c as Dictionary).get("well", "")), "policy_id": String((c as Dictionary).get("policy_id", "")),
					"value": (c as Dictionary).get("value", null), "old": (c as Dictionary).get("old", null)})
		out.append({"id": int((b as Dictionary).get("id", 0)), "government": String((b as Dictionary).get("government", "")),
			"wells": wells, "effective_cycle": int((b as Dictionary).get("effective_cycle", 0)),
			"status": String((b as Dictionary).get("status", "")), "issuer": String((b as Dictionary).get("issuer", "")), "changes": changes})
	return out

func _policy_wells_of_changes(changes: Variant) -> Array:
	var wells: Array = []
	if changes is Array:
		for c in (changes as Array):
			if c is Dictionary and (c as Dictionary).has("well"):
				var w := StringName(String((c as Dictionary).get("well", "")))
				if not w.is_empty() and not wells.has(w):
					wells.append(w)
	return wells

func _policy_aggregate_version(wells: Array) -> int:
	var total := 0
	if state == null or state.governance == null:
		return 0
	for w in wells:
		var r: RegionalState = state.governance.region(StringName(String(w))) as RegionalState
		if r != null:
			total += int(r.version)
	return total

func _policy_state_for_wells(wells: Array) -> Dictionary:
	var versions := {}
	var rows := {}
	if state != null and state.governance != null:
		for w in wells:
			var r: RegionalState = state.governance.region(StringName(String(w))) as RegionalState
			if r == null:
				continue
			versions[String(w)] = int(r.version)
			rows[String(w)] = _policy_state_row(r)
	return {"policy_versions": versions, "policy_state": rows}

func _policy_snapshot(_well_id: StringName, _operator: StringName) -> Dictionary:
	return {"policy_versions": _policy_versions_all(), "policy_state": _policy_state_all(), "pending_batches": _pending_batches_compact()}

## 供网关/测试查询当前政策聚合版本（受影响井 version 之和）与市场版本。
func policy_aggregate_version(wells: Array) -> int:
	return _policy_aggregate_version(wells)

# ---------------------------------------------------------------------------
# 来宾靠泊 / 离泊（权威校验实际舰船位置/速度/站点/泊位；房间配置不能指定停靠）

func _station_berth_in_use(station: StringName, berth: int) -> bool:
	for op_key in operators:
		var op_id := StringName(String(op_key))
		if _is_host_op(op_id):
			continue
		if StringName(String(operator_docked_station.get(op_id, &""))) == station and int(operator_berth.get(op_id, -1)) == berth:
			return true
	return false

func _allocate_berth(station: StringName) -> int:
	for b in BERTH_COUNT:
		if not _station_berth_in_use(station, b):
			return b
	return -1

func _dock_state(operator: StringName, target_station: StringName = &"") -> Dictionary:
	var well := _operator_well(operator)
	var docked := _operator_docked(operator)
	var berth := _operator_berth(operator)
	var ship_id := StringName((operators.get(operator, {}) as Dictionary).get("ship", &""))
	var out := {"operator": operator, "well": well, "station": target_station if not target_station.is_empty() else docked,
		"ship": ship_id, "docked": not docked.is_empty(), "docked_station": docked, "berth": berth,
		"dead": _ship_record_dead(ship_id), "max_distance": DOCK_MAX_DISTANCE, "max_speed": DOCK_MAX_SPEED}
	var entry: Dictionary = _net_ship_entry(ship_id)
	var ship: Variant = entry.get("ship")
	if ship != null and is_instance_valid(ship):
		out["x"] = float(ship.position.x)
		out["y"] = float(ship.position.y)
		out["speed"] = float(ship.velocity.length())
		if docked.is_empty() and state != null:
			var st_id := target_station if not target_station.is_empty() else &""
			if not st_id.is_empty() and state.get_station(st_id) != null:
				out["distance"] = float(ship.position.distance_to(_station_position(st_id)))
	elif not docked.is_empty():
		out["speed"] = 0.0
		out["distance"] = 0.0
	return out

func _dock_validation(operator: StringName, payload: Dictionary) -> Dictionary:
	if state == null or not operators.has(operator):
		return {"ok": false, "code": "forbidden", "reason": "操作者未登记舰队/驻地", "state": {}}
	if _is_host_op(operator):
		return {"ok": false, "code": "not_supported", "reason": "房主玩家使用原生场景靠泊，不走远程靠泊命令", "state": _dock_state(operator)}
	var station := StringName(String(payload.get("station", "")))
	if station.is_empty():
		return {"ok": false, "code": "bad_payload", "reason": "靠泊命令缺少 station", "state": _dock_state(operator)}
	var well := _operator_well(operator)
	if well.is_empty():
		return {"ok": false, "code": "no_well", "reason": "操作者不在任何重力井", "state": _dock_state(operator, station)}
	var st: Variant = state.station_in(well, station)
	if st == null:
		if state.get_station(station) != null:
			return {"ok": false, "code": "wrong_well", "reason": "只能停靠本井空间站（当前井 %s，站点 %s 不在本井）" % [String(well), String(station)], "state": _dock_state(operator, station)}
		return {"ok": false, "code": "unknown_station", "reason": "未知空间站：" + String(station), "state": _dock_state(operator, station)}
	var dockable_flag: Variant = st.get("dockable")
	if dockable_flag != null and not bool(dockable_flag):
		return {"ok": false, "code": "not_dockable", "reason": "该空间站不可停靠", "state": _dock_state(operator, station)}
	var already := _operator_docked(operator)
	if not already.is_empty():
		return {"ok": false, "code": "already_docked", "reason": "已停靠在 %s（泊位 %d）" % [String(already), _operator_berth(operator)], "state": _dock_state(operator, station)}
	var op: Dictionary = operators[operator]
	var ship_id := StringName(op.get("ship", &""))
	if ship_id.is_empty():
		return {"ok": false, "code": "no_ship", "reason": "操作者没有可用舰船", "state": _dock_state(operator, station)}
	if _ship_record_dead(ship_id):
		return {"ok": false, "code": "ship_destroyed", "reason": "本机舰已毁，无法靠泊", "state": _dock_state(operator, station)}
	var entry: Dictionary = _net_ship_entry(ship_id)
	var ship: Variant = entry.get("ship")
	if entry.is_empty() or bool(entry.get("dead", false)) or not _ship_alive(ship):
		return {"ok": false, "code": "ship_unavailable", "reason": "本机舰不在当前井或不可用", "state": _dock_state(operator, station)}
	if StringName(entry.get("well", &"")) != well:
		return {"ok": false, "code": "wrong_well", "reason": "本机舰不在当前井", "state": _dock_state(operator, station)}
	var st_pos := _station_position_of(st)
	var dist := float(ship.position.distance_to(st_pos))
	var speed := float(ship.velocity.length())
	var state_row := _dock_state(operator, station)
	state_row["distance"] = dist
	state_row["speed"] = speed
	if dist > DOCK_MAX_DISTANCE:
		return {"ok": false, "code": "too_far", "reason": "距空间站 %.0f px，须进入 %.0f px 靠泊范围" % [dist, DOCK_MAX_DISTANCE], "state": state_row}
	if speed > DOCK_MAX_SPEED:
		return {"ok": false, "code": "too_fast", "reason": "航速 %.0f px/s 过快，须减速至 %.0f px/s 以下才能靠泊" % [speed, DOCK_MAX_SPEED], "state": state_row}
	var berth := _allocate_berth(station)
	if berth < 0:
		return {"ok": false, "code": "no_berth", "reason": "空间站泊位已满", "state": state_row}
	return {"ok": true, "code": "ok", "reason": "", "station": station, "well": well, "ship": ship_id,
		"berth": berth, "distance": dist, "speed": speed, "state": state_row}

func _apply_dock(operator: StringName, payload: Dictionary) -> Dictionary:
	var chk := _dock_validation(operator, payload)
	if not bool(chk.get("ok", false)):
		return {"ok": false, "code": String(chk.get("code", "rejected")), "reason": String(chk.get("reason", "")),
			"state": chk.get("state", _dock_state(operator))}
	var station := StringName(String(chk.station))
	var well := StringName(String(chk.well))
	var ship_id := StringName(String(chk.ship))
	var berth := int(chk.berth)
	var entry: Dictionary = _net_ships.get(ship_id, {})
	var ship: Variant = entry.get("ship")
	if entry.is_empty() or not _ship_alive(ship):
		return {"ok": false, "code": "ship_unavailable", "reason": "本机舰不在当前井或不可用", "state": _dock_state(operator)}
	# 抓取入泊前的真实舰体状态并持久化；保留同一 Ship 节点（不释放）停靠暂存，离泊时同舰复用。
	var record := _capture_ship_row(ship_id, operator, well, ship, false, false)
	if not record.is_empty():
		_ship_records[ship_id] = record
	var dock_pilot: Variant = entry.get("pilot")
	if ship.rotation_node != null:
		_set_pilot_aim(dock_pilot, ship.rotation_node.rotation)
	var host: Variant = _host_for(well)
	if host != null and host.has_method("remove_ship"):
		host.remove_ship(ship, false)
	elif (ship as Node).get_parent() != null:
		(ship as Node).get_parent().remove_child(ship)
	_net_ships.erase(ship_id)
	entry["ship"] = ship
	entry["docked"] = true
	entry["station"] = station
	entry["berth"] = berth
	entry["dead"] = false
	_docked_ships[ship_id] = entry
	_offline_since.erase(ship_id)
	pending_inputs.erase(ship_id)
	_set_ship_control(ship_id, &"docked")
	operator_docked_station[operator] = station
	operator_berth[operator] = berth
	_set_net_space_player(operator, well, false)
	_native_space_players.erase(operator)
	if operators.has(operator):
		(operators[operator] as Dictionary).control_mode = &"docked"
	return {"ok": true, "code": "ok", "reason": "",
		"result": {"station": station, "berth": berth, "ship": ship_id, "well": well, "docked": true,
			"hp": int(ship.hp), "shield": float(ship.shield)},
		"state": _dock_state(operator),
		"events": [{"kind": &"operator_docked", "well": well,
			"payload": {"operator": operator, "station": station, "berth": berth, "ship": ship_id}}]}

func _apply_undock(operator: StringName) -> Dictionary:
	if state == null or not operators.has(operator):
		return {"ok": false, "code": "forbidden", "reason": "操作者未登记舰队/驻地", "state": {}}
	if _is_host_op(operator):
		return {"ok": false, "code": "not_supported", "reason": "房主玩家使用原生场景离泊，不走远程离泊命令", "state": _dock_state(operator)}
	var station := _operator_docked(operator)
	if station.is_empty():
		return {"ok": false, "code": "not_docked", "reason": "当前未停靠，无法离泊", "state": _dock_state(operator)}
	var old_berth := _operator_berth(operator)
	var well := _operator_well(operator)
	var op: Dictionary = operators[operator]
	var ship_id := StringName(op.get("ship", &""))
	var exit_pos := _station_position(station) + UNDOCK_EXIT_OFFSET
	var docked_entry: Dictionary = _docked_ships.get(ship_id, {})
	var entry: Dictionary = {}
	var spawned: Variant = null
	var reused_node := false
	# 1) 同一会话内：复用靠泊时暂存的同一 Ship 节点（HP/盾/弹药/冷却/热量/朝向保持，不重建满血新舰）。
	if not docked_entry.is_empty():
		var kept: Variant = docked_entry.get("ship")
		if _ship_alive(kept) and StringName(String(docked_entry.get("operator", &""))) == operator:
			var host: Variant = _ensure_host(well)
			if host != null:
				var pilot: Variant = docked_entry.get("pilot")
				if pilot != null and is_instance_valid(pilot):
					if pilot.has_method("set_evacuating"):
						pilot.set_evacuating(false)
					if kept.rotation_node != null:
						_set_pilot_aim(pilot, kept.rotation_node.rotation)
				var spawned_same: Variant = host.spawn_ship(kept, {
					"name": kept.name, "team": 0, "position": exit_pos, "entity_id": ship_id, "role": &"player",
					"pilot": pilot, "weapons_armed": bool(kept.weapons_armed),
					"meta": {"rpg_net_operator": operator, "rpg_net_ship": ship_id},
				})
				if spawned_same != null:
					spawned_same.position = exit_pos
					spawned_same.velocity = Vector2.ZERO
					spawned = spawned_same
					reused_node = true
					docked_entry["docked"] = false
					docked_entry.erase("station")
					docked_entry.erase("berth")
					docked_entry["dead"] = false
					docked_entry["death_event_sent"] = false
					_connect_net_ship_died(spawned_same, ship_id, docked_entry)
					entry = docked_entry
	# 2) 重启后首次离泊（内存中无停靠节点）或停靠节点不可用：按持久舰体记录重建并回写状态（不回血），
	#    位置/速度覆盖为站外对角锚位、速度为零。
	if entry.is_empty():
		var record: Dictionary = _ship_records.get(ship_id, {})
		if bool(record.get("dead", false)):
			return {"ok": false, "code": "ship_destroyed", "reason": "本机舰已毁，无法离泊", "state": _dock_state(operator)}
		var host2: Variant = _ensure_host(well)
		if host2 != null:
			var ship := _new_net_ship_node(operator, ship_id)
			if ship != null:
				var pilot2: Variant = PilotScript.new()
				pilot2.ship_id = ship_id
				pilot2.operator_id = operator
				var has_record := not record.is_empty() and record.get("position", null) is Vector2
				var rebuilt := _spawn_net_ship(operator, ship_id, well, ship, pilot2, exit_pos, record, has_record, true)
				if not rebuilt.is_empty():
					entry = rebuilt
					spawned = rebuilt.get("ship")
				else:
					ship.queue_free()
	if entry.is_empty() or spawned == null:
		return {"ok": false, "code": "spawn_failed", "reason": "离泊时无法生成舰船", "state": _dock_state(operator)}
	_docked_ships.erase(ship_id)
	operator_docked_station[operator] = &""
	operator_berth[operator] = -1
	op.control_mode = &"player"
	_net_ships[ship_id] = entry
	_set_ship_control(ship_id, &"player")
	_ship_owner[ship_id] = operator
	_offline_since.erase(ship_id)
	pending_inputs.erase(ship_id)
	_register_net_space_player(operator, well)
	var captured := _capture_ship_row(ship_id, operator, well, spawned, false, false)
	if not captured.is_empty():
		_ship_records[ship_id] = captured
	return {"ok": true, "code": "ok", "reason": "",
		"result": {"station": station, "berth": -1, "previous_berth": old_berth, "ship": ship_id, "well": well,
			"docked": false, "x": exit_pos.x, "y": exit_pos.y, "reused": reused_node,
			"hp": int(spawned.hp), "shield": float(spawned.shield)},
		"state": _dock_state(operator),
		"events": [{"kind": &"operator_undocked", "well": well,
			"payload": {"operator": operator, "station": station, "berth": old_berth, "ship": ship_id}}]}

func _apply_market_trade(operator: StringName, payload: Dictionary, expected: int) -> Dictionary:
	var station := StringName(String(payload.get("station", "")))
	var commodity := StringName(String(payload.get("commodity", "")))
	var side := String(payload.get("side", ""))
	var qty_raw: Variant = payload.get("quantity", 0)
	if station.is_empty() or commodity.is_empty() or not (side in ["buy", "sell"]) or not (qty_raw is int) or int(qty_raw) <= 0:
		return {"ok": false, "code": "bad_payload", "reason": "交易命令字段无效（station/commodity/side/quantity）"}
	var qty := int(qty_raw)
	var market := state.market_for(station) as StationMarketState
	var def := state.commodities.get(commodity) as CommodityDef
	if market == null or def == null or not market.has_commodity(commodity):
		return {"ok": false, "code": "bad_payload", "reason": "站点未挂牌该商品", "state": _market_state(station, commodity)}
	var st_well := StringName(state.station_well(station))
	if _operator_well(operator) != st_well:
		return {"ok": false, "code": "wrong_well", "reason": "只能在本井空间站交易（当前井 %s，站点井 %s）" % [String(_operator_well(operator)), String(st_well)], "state": _market_state(station, commodity)}
	if _operator_docked(operator) != station:
		return {"ok": false, "code": "not_docked", "reason": "须停靠在目标空间站才能交易", "state": _market_state(station, commodity)}
	var current := _market_version(station, commodity)
	if expected != current:
		return {"ok": false, "code": "version_conflict", "reason": "市场版本已变化：当前 v%d，提交 v%d" % [current, expected], "state": _market_state(station, commodity)}
	var host_op := _is_host_op(operator)
	if side == "buy":
		var stock := market.stock_of(commodity)
		if stock < qty:
			var code_buy := "sold_out" if stock <= 0 else "insufficient_stock"
			return {"ok": false, "code": code_buy, "reason": "站点库存不足（剩余 %d，需要 %d）" % [stock, qty], "state": _market_state(station, commodity)}
		if host_op:
			var res: Dictionary = PlayerMarketTrade.buy_commodity(state, station, commodity, qty)
			if not bool(res.get("ok", false)):
				var reason := String(res.get("reason", "购买失败"))
				var code := "rejected"
				if reason.contains("库存不足"):
					code = "sold_out" if stock <= 0 else "insufficient_stock"
				elif reason.contains("货舱"):
					code = "cargo_full"
				elif reason.contains("信用点"):
					code = "insufficient_credits"
				return {"ok": false, "code": code, "reason": reason, "state": _market_state(station, commodity)}
			var ver := _bump_market_version(station, commodity)
			var st_after := _market_state(station, commodity)
			return {"ok": true, "code": "ok", "reason": "",
				"result": {"side": "buy", "station": station, "commodity": commodity, "quantity": qty, "spent": int(res.get("spent", 0)),
					"ref": String(res.get("ref", "")), "wallet": int(state.credits), "cargo": _operator_cargo_snapshot(operator),
					"market_version": ver, "stock_after": int(st_after.stock)},
				"state": st_after,
				"events": [{"kind": &"market_trade", "well": st_well, "payload": {"station": station, "commodity": commodity, "side": "buy",
					"quantity": qty, "total": int(res.get("spent", 0)), "operator": operator, "actor": operator, "market_version": ver,
					"stock_after": int(st_after.stock), "ref": String(res.get("ref", ""))}}]}
		var need_vol := qty * maxi(1, int(def.cargo_volume))
		var cap := _operator_cargo_cap(operator)
		var used := _operator_used_cargo(operator)
		if used + need_vol > cap:
			return {"ok": false, "code": "cargo_full", "reason": "货舱剩余空间不足（已用 %d/%d，需要 %d）" % [used, cap, need_vol], "state": _market_state(station, commodity)}
		var preview_cost := int(market.preview_trade(commodity, qty, true).total)
		var wallet := _operator_wallet(operator)
		if preview_cost > wallet:
			return {"ok": false, "code": "insufficient_credits", "reason": "信用点不足（需要 %d，持有 %d）" % [preview_cost, wallet], "state": _market_state(station, commodity)}
		var spent := market.execute_buy(commodity, qty)
		operator_wallets[operator] = wallet - spent
		var cmap := _operator_cargo_map(operator)
		cmap[commodity] = int(cmap.get(commodity, 0)) + qty
		var ver2 := _bump_market_version(station, commodity)
		var st_after2 := _market_state(station, commodity)
		var ref := "net-buy/%s/%s/%s/%d" % [String(operator), String(station), String(commodity), ver2]
		return {"ok": true, "code": "ok", "reason": "",
			"result": {"side": "buy", "station": station, "commodity": commodity, "quantity": qty, "spent": spent, "ref": ref,
				"wallet": int(operator_wallets[operator]), "cargo": _operator_cargo_snapshot(operator), "market_version": ver2,
				"stock_after": int(st_after2.stock)},
			"state": st_after2,
			"events": [{"kind": &"market_trade", "well": st_well, "payload": {"station": station, "commodity": commodity, "side": "buy",
				"quantity": qty, "total": spent, "operator": operator, "actor": operator, "market_version": ver2,
				"stock_after": int(st_after2.stock), "ref": ref}}]}
	var owned := _operator_cargo_qty(operator, commodity)
	if owned < qty:
		return {"ok": false, "code": "insufficient_cargo", "reason": "货舱内数量不足（持有 %d，需要 %d）" % [owned, qty], "state": _market_state(station, commodity)}
	if host_op:
		if qty > PlayerMarketTrade.sell_limit(state, station, commodity):
			return {"ok": false, "code": "cargo_blocked", "reason": "燃料原料仓位不足（已预留在途货物）", "state": _market_state(station, commodity)}
		var res2: Dictionary = PlayerMarketTrade.sell_commodity(state, station, commodity, qty, [], UniverseState.SaleIntent.MARKET)
		if not bool(res2.get("ok", false)):
			return {"ok": false, "code": "rejected", "reason": String(res2.get("reason", "出售失败")), "state": _market_state(station, commodity)}
		var ver3 := _bump_market_version(station, commodity)
		var st_after3 := _market_state(station, commodity)
		return {"ok": true, "code": "ok", "reason": "",
			"result": {"side": "sell", "station": station, "commodity": commodity, "quantity": qty, "gain": int(res2.get("gain", 0)),
				"gross": int(res2.get("gross", 0)), "tax": int(res2.get("tax", 0)), "ref": String(res2.get("ref", "")),
				"wallet": int(state.credits), "cargo": _operator_cargo_snapshot(operator), "market_version": ver3, "stock_after": int(st_after3.stock)},
			"state": st_after3,
			"events": [{"kind": &"market_trade", "well": st_well, "payload": {"station": station, "commodity": commodity, "side": "sell",
				"quantity": qty, "total": int(res2.get("gain", 0)), "operator": operator, "actor": operator, "market_version": ver3,
				"stock_after": int(st_after3.stock), "ref": String(res2.get("ref", ""))}}]}
	var allowed := owned
	if FreightRoutes.bounded_material(commodity):
		allowed = mini(owned, FreightRoutes.material_room(state, market, commodity))
	if qty > allowed:
		return {"ok": false, "code": "cargo_blocked", "reason": "燃料原料仓位不足（已预留在途货物，可卖 %d）" % allowed, "state": _market_state(station, commodity)}
	var quote := market.preview_trade(commodity, qty, false)
	var gain := int(quote.total)
	market.execute_sell(commodity, qty)
	var cmap2 := _operator_cargo_map(operator)
	var left := int(cmap2.get(commodity, 0)) - qty
	if left <= 0:
		cmap2.erase(commodity)
	else:
		cmap2[commodity] = left
	operator_wallets[operator] = _operator_wallet(operator) + gain
	var ver4 := _bump_market_version(station, commodity)
	var st_after4 := _market_state(station, commodity)
	var ref2 := "net-sell/%s/%s/%s/%d" % [String(operator), String(station), String(commodity), ver4]
	return {"ok": true, "code": "ok", "reason": "",
		"result": {"side": "sell", "station": station, "commodity": commodity, "quantity": qty, "gain": gain, "gross": gain, "tax": 0,
			"ref": ref2, "wallet": int(operator_wallets[operator]), "cargo": _operator_cargo_snapshot(operator), "market_version": ver4,
			"stock_after": int(st_after4.stock)},
		"state": st_after4,
		"events": [{"kind": &"market_trade", "well": st_well, "payload": {"station": station, "commodity": commodity, "side": "sell",
			"quantity": qty, "total": gain, "operator": operator, "actor": operator, "market_version": ver4,
			"stock_after": int(st_after4.stock), "ref": ref2}}]}

func _apply_policy_batch_submit(operator: StringName, command: Dictionary, payload: Dictionary, expected: int) -> Dictionary:
	var gov := StringName(String(payload.get("government", "")))
	var changes: Variant = payload.get("changes", [])
	if gov.is_empty() or not (changes is Array) or (changes as Array).is_empty():
		return {"ok": false, "code": "bad_payload", "reason": "政策命令缺少 government 或 changes"}
	var wells := _policy_wells_of_changes(changes)
	if wells.is_empty():
		return {"ok": false, "code": "bad_payload", "reason": "政策改动项格式无效"}
	var agg := _policy_aggregate_version(wells)
	if expected != agg:
		return {"ok": false, "code": "version_conflict", "reason": "政策版本已变化：当前 v%d，提交 v%d" % [agg, expected], "state": _policy_state_for_wells(wells)}
	var base_versions_in: Variant = payload.get("base_versions", null)
	if base_versions_in is Dictionary:
		for w in wells:
			var r: RegionalState = state.governance.region(StringName(String(w))) as RegionalState
			if r == null:
				continue
			if (base_versions_in as Dictionary).has(String(w)) and int((base_versions_in as Dictionary)[String(w)]) != int(r.version):
				return {"ok": false, "code": "version_conflict",
					"reason": "井 %s 政策版本已变化：当前 v%d，提交 v%d" % [String(w), int(r.version), int((base_versions_in as Dictionary)[String(w)])],
					"state": _policy_state_for_wells(wells)}
	var opts_in: Dictionary = payload.get("options", {}) if payload.get("options", {}) is Dictionary else {}
	var opts := {"effective_cycle": int(opts_in.get("effective_cycle", int(state.clock.cycle) + 1)),
		"reason": String(opts_in.get("reason", "")), "source": "net_gateway"}
	var base_now := {}
	for w in wells:
		var r2: RegionalState = state.governance.region(StringName(String(w))) as RegionalState
		if r2 != null:
			base_now[String(w)] = int(r2.version)
	opts["base_versions"] = base_now
	var cid := String(command.get("command_id", ""))
	if not cid.is_empty():
		opts["command_id"] = "net:" + cid
	var res: Dictionary = state.governance.submit_policy_batch(state, gov, operator, changes, opts)
	var state_now := _policy_state_for_wells(wells)
	if not bool(res.get("ok", false)):
		var code := "rejected"
		var errors: Variant = res.get("errors", [])
		if errors is Array and not (errors as Array).is_empty() and (errors as Array)[0] is Dictionary:
			var ec := String(((errors as Array)[0] as Dictionary).get("code", ""))
			match ec:
				"unauthorized", "foreign_well":
					code = "forbidden"
				"stale_version":
					code = "version_conflict"
				"noop":
					code = "noop"
				"conflict":
					code = "conflict"
				"missing_region", "unknown_policy", "illegal_value", "duplicate_item", "mixed_authority", "authority_not_applicable", "stale_old", "stale_term", "term_expired", "condition_failed", "missing_condition":
					code = "invalid_change"
				_:
					code = ec if not ec.is_empty() else "rejected"
		return {"ok": false, "code": code, "reason": String(res.get("reason", "政策批次提交失败")), "state": state_now,
			"errors": (res.get("errors", []) as Array).duplicate(true) if res.get("errors", []) is Array else []}
	var batch_id := int(res.get("batch_id", res.get("id", 0)))
	var batch_wells: Array = res.get("wells", wells) if res.get("wells", wells) is Array else wells
	var well_names: Array = []
	for w in batch_wells:
		well_names.append(String(w))
	var events: Array = []
	if not bool(res.get("duplicate", false)):
		for w in batch_wells:
			events.append({"kind": &"policy_batch_submitted", "well": StringName(String(w)),
				"payload": {"batch_id": batch_id, "government": gov, "issuer": operator,
					"effective_cycle": int(res.get("effective_cycle", 0)), "status": String(res.get("status", "")),
					"kind": String(res.get("kind", "")), "wells": well_names.duplicate()}})
	return {"ok": true, "code": "ok", "reason": String(res.get("reason", "")),
		"result": {"batch_id": batch_id, "government": gov, "kind": String(res.get("kind", "")), "wells": well_names,
			"effective_cycle": int(res.get("effective_cycle", 0)), "proposed_cycle": int(res.get("proposed_cycle", 0)),
			"status": String(res.get("status", "pending")), "duplicate": bool(res.get("duplicate", false)),
			"warnings": (res.get("warnings", []) as Array).duplicate(true) if res.get("warnings", []) is Array else []},
		"state": state_now, "events": events}

func _apply_policy_batch_withdraw(operator: StringName, payload: Dictionary, expected: int) -> Dictionary:
	var gov := StringName(String(payload.get("government", "")))
	var batch_id := int(payload.get("batch_id", 0))
	var book: Variant = state.governance.policy_book(state)
	var batch: Dictionary = book.find_batch(batch_id) if book != null else {}
	if batch.is_empty() or StringName(String(batch.get("government", ""))) != gov:
		return {"ok": false, "code": "unknown_batch", "reason": "政策批次不存在", "state": _policy_state_all()}
	var wells: Array = []
	for w in batch.get("wells", []):
		wells.append(StringName(String(w)))
	var state_now := _policy_state_for_wells(wells)
	if String(batch.get("status", "")) != "pending":
		return {"ok": false, "code": "not_pending", "reason": "批次已不是待生效状态（当前 %s）" % String(batch.get("status", "")), "state": state_now}
	var agg := _policy_aggregate_version(wells)
	if expected != agg:
		return {"ok": false, "code": "version_conflict", "reason": "政策版本已变化：当前 v%d，提交 v%d" % [agg, expected], "state": state_now}
	var reason := String(payload.get("reason", ""))
	var res: Dictionary = state.governance.withdraw_policy_batch(state, gov, operator, batch_id, reason)
	var state_after := _policy_state_for_wells(wells)
	if not bool(res.get("ok", false)):
		var rsn := String(res.get("reason", "撤回失败"))
		return {"ok": false, "code": "forbidden" if rsn.contains("无权") else "rejected", "reason": rsn, "state": state_after}
	var events: Array = []
	for w in wells:
		events.append({"kind": &"policy_batch_withdrawn", "well": w,
			"payload": {"batch_id": batch_id, "government": gov, "actor": operator, "status": String(res.get("status", "withdrawn")),
				"cycle": int(res.get("cycle", 0)), "effective_cycle": int(res.get("effective_cycle", 0)), "reason": String(res.get("reason", ""))}})
	return {"ok": true, "code": "ok", "reason": String(res.get("reason", "")),
		"result": {"batch_id": batch_id, "status": String(res.get("status", "withdrawn")), "cycle": int(res.get("cycle", 0)),
			"effective_cycle": int(res.get("effective_cycle", 0))},
		"state": state_after, "events": events}
