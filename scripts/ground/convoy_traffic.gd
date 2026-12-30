class_name ConvoyTraffic
extends Node

signal notice(message: String)
const HULL := preload("res://scene/entity/ship/ship.tscn")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
var state: UniverseState
var well: StringName
var root: Node2D
var live: Dictionary = {}
var station: SpaceStation
var station_nodes: Dictionary = {}
var gate: Vector2
## 多井前景宿主（可选）：设置后商船由宿主生成与固定步推进，持久键=ConvoyState.id 供防务归因。
var host = null
var _routes: Dictionary = {}
var _waiting: Dictionary = {}
## 上次全量扫描时的舰队规模：原生接管且 live 为空时，仅规模变化（新增/清空未登记船）才重扫一次。
var _fleet_seen_count: int = -1
var _fleet_unmanaged: bool = false

func _world_manages_convoys() -> bool:
	var world: Variant = state.world if state != null else null
	return world != null and world is Object and is_instance_valid(world) \
		and world.has_method("convoy_authority_enabled") and world.has_method("native_available") \
		and bool(world.convoy_authority_enabled()) and bool(world.native_available())


func _process(_delta: float) -> void:
	# 原生世界接管商船且本井没有旧路径装饰船时，不为全世界 4000 商船逐艘调用 manages_convoy/ship_info；
	# 发现未登记旧路径船（或舰队规模变化）时恢复逐艘检查，仍可为未托管商船生成船体。
	var managed_mode := _world_manages_convoys()
	if managed_mode and live.is_empty():
		var count := state.economy.fleet.ships.size()
		if count != _fleet_seen_count:
			_fleet_seen_count = count
			_fleet_unmanaged = false
		elif not _fleet_unmanaged:
			return
	for c: ConvoyState in state.economy.fleet.ships.values():
		# 世界运行时接管的商船：由 BattlefieldHost 在 L0/L1/L2 以真实舰船物理推进（原生 L3 航迹），
		# 场景不再生成任何装饰船体，也不触发旧到达/抽签结算（arrive/destroy 由世界运行时事件与桥接唯一提交）。
		if managed_mode and bool(state.world.manages_convoy(c.id)):
			if live.has(c.id):
				var stale: Ship = live[c.id]
				live.erase(c.id)
				if is_instance_valid(stale) and not stale.is_queued_for_deletion():
					stale.queue_free()
				c.physical = false
			continue
		if managed_mode and not bool(state.world.manages_convoy(c.id)):
			_fleet_unmanaged = true
		if not c.airborne() or c.well != well or CivilianOreLift.waiting_for_market(c):
			continue
		var port := endpoint(c)
		if not is_instance_valid(port) or port.is_destroyed:
			continue
		if live.has(c.id) and not is_instance_valid(live[c.id]):
			live.erase(c.id)
		if not live.has(c.id) and not _spawn(c,port):
			continue
		var ship: Ship = live[c.id]
		var pilot := ship.get_node("Pilot") as ConvoyPilot
		var distance := ship.global_position.distance_to(pilot.waypoint)
		c.hp = ship.hp
		c.location = ship.position
		c.velocity = ship.velocity
		var arrived := distance < 60.0
		if pilot.route:
			var length := pilot.route.get_baked_length()
			c.remaining = ConvoyState.LEG * (1.0 - pilot.route.get_closest_offset(ship.global_position) / length)
			if c.phase == ConvoyState.Phase.INBOUND:
				var inside: bool = port.get_node("Portal").overlaps_body(ship)
				# 进入光圈后才淡出，抵达泊位后再交货。
				ship.modulate.a = smoothstep(12.0, 65.0, distance) if inside else 1.0
				arrived = inside and distance < 16.0
		else:
			c.remaining = clampf(distance / ConvoyPilot.CRUISE_SPEED, 1.0, ConvoyState.LEG)
		if arrived:
			live.erase(c.id)
			ship.set_process(false)
			ship.queue_free()
			state.economy.fleet.arrive(state, c, c.trip)

func _exit_tree() -> void:
	release_ships()


func release_ships() -> void:
	for id in _waiting:
		state.economy.fleet.ships[id].physical = false
	_waiting.clear()
	_routes.clear()
	# 子节点退出顺序不保证船体仍存活，使用最后一次同步的数值。
	for id in live:
		state.economy.fleet.ships[id].physical = false
		# 宿主舰船不随场景自动释放：离井时归还 L4，由下次进井按 ConvoyState 进度重建。
		if host != null and is_instance_valid(live[id]) and not live[id].is_queued_for_deletion():
			live[id].queue_free()
	live.clear()


func endpoint(c: ConvoyState) -> SpaceStation:
	var id := c.origin_station if c.phase == ConvoyState.Phase.OUTBOUND else c.destination_station
	return station if id == &"" else station_nodes.get(id) as SpaceStation

func _route(outbound: bool, port: SpaceStation) -> Curve2D:
	var path := port.get_node_or_null("Portal/Outbound" if outbound else "Portal/Inbound") as Path2D
	if not path:
		return null
	var endpoint := root.to_global(gate) + Vector2(0, 105 if outbound else -105)
	var key := [outbound, path.global_transform, endpoint]
	if _routes.has(key):
		return _routes[key]
	# 场景航线从接驳区向外绘制，入港时反向采样，共用同一条曲线。
	var route := Curve2D.new()
	if not outbound:
		route.add_point(endpoint)
	var curve := path.curve
	for i in curve.point_count:
		var k := i if outbound else curve.point_count - 1 - i
		var before := curve.get_point_in(k) if outbound else curve.get_point_out(k)
		var after := curve.get_point_out(k) if outbound else curve.get_point_in(k)
		route.add_point(path.to_global(curve.get_point_position(k)),
			path.global_transform.basis_xform(before), path.global_transform.basis_xform(after))
	if outbound:
		route.add_point(endpoint)
	_routes[key] = route
	return route


func _spawn(c: ConvoyState, port: SpaceStation) -> bool:
	var outbound := c.phase == ConvoyState.Phase.OUTBOUND
	var route := _route(outbound,port)
	var progress := 1.0 - c.remaining / ConvoyState.LEG
	var destination: Vector2
	var spawn := c.location
	if route:
		destination = route.get_point_position(route.point_count - 1)
		if not spawn.is_finite():
			spawn = root.to_local(route.sample_baked(route.get_baked_length() * progress))
			# 同批起航时逐艘放行，候船期间仍由本井负责，避免后台重复推进。
			for node in root.get_children():
				var other := node as Ship
				if not other or other.is_dead:
					continue
				var clearance := 165.0 if other.assigned_pilot is ConvoyPilot else other.hull_radius() + 30.0
				if other.position.distance_to(spawn) < clearance:
					c.physical = true
					_waiting[c.id] = true
					return false
		_waiting.erase(c.id)
	else:
		var lane := Vector2(0, (state.economy.fleet.ships.keys().find(c.id) % 7 - 2) * 105.0)
		var start := root.to_local(port.global_position) + Vector2(520, 0) + lane
		var end := gate + lane
		destination = root.to_global(end if outbound else start)
		if not spawn.is_finite():
			spawn = (start if outbound else end).lerp(root.to_local(destination), progress)
	var pilot := ConvoyPilot.new()
	pilot.route = route
	pilot.waypoint = destination
	var ship := HULL.instantiate() as Ship
	ship.name = "Convoy_" + String(c.id)
	ship.use_player_pilot = false
	ship.assigned_pilot = pilot
	ship.team_id = 2 if c.targeted else 0
	ship.hull_tint = Color("#ffbe65") if c.id != &"trial" else Color("#ca91ff")
	ship.overheat_disabled = true
	ship.weapons_armed = false
	ship.loadout = ShipLoadout.new()
	ship.loadout.weapons.resize(4)
	ship.loadout.hp_max = ConvoyState.HP
	ship.loadout.propulsion_acceleration = 310
	ship.loadout.shield_max = 0
	ship.position = spawn
	ship.velocity = c.velocity
	if host != null and is_instance_valid(host):
		ship = host.spawn_ship(ship, {
			"name": ship.name, "team": ship.team_id, "position": spawn, "entity_id": c.id, "role": &"convoy",
			"overheat_disabled": true, "weapons_armed": false, "loadout": ship.loadout,
		})
	else:
		root.add_child(ship)
	ship.hp = c.hp
	c.physical = true
	live[c.id] = ship
	var tag := Label.new()
	tag.name = "Manifest"
	tag.position = Vector2(-220, -96)
	tag.size.x = 440
	tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tag.add_theme_font_override("font", preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf"))
	tag.add_theme_font_size_override("font_size", 17)
	tag.add_theme_constant_override("outline_size", 5)
	tag.add_theme_color_override("font_outline_color", Color("#071820"))
	tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tag.text = "%s · %s\n%s" % [state.equity.title(c.company), c.title, c.route(state)]
	tag.modulate = Color.SALMON if c.targeted else Color("#ffe2a8")
	ship.add_child(tag)
	ship.took_hit.connect(_attack.bind(c))
	ship.died.connect(_destroy.bind(c, c.trip, c.phase, ship))
	return true

func _attack(c: ConvoyState) -> void:
	c.hp = live[c.id].hp
	if not c.attacked:
		c.attacked = true
		state.feed.post(state, EconomyEvent.new(&"attack", c.company, 0, c.title + " 遭遇袭击", c.id))

func _destroy(c: ConvoyState, trip: int, phase: int, vessel: Ship) -> void:
	if live.get(c.id) != vessel or c.trip != trip or c.phase != phase:
		return
	live.erase(c.id)
	var loot := state.economy.fleet.destroy(state, c, trip, phase)
	notice.emit("%s 被毁 · 回收 %d 件货物" % [c.title, loot])

## 宿主内由世界桥物理推进的受管商船（entity_id = ConvoyState.id）。
func managed_ship(id: StringName) -> Ship:
	if host == null or not is_instance_valid(host):
		return null
	for item in host.ships():
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship == null or ship.is_dead:
			continue
		if StringName(ship.get_meta(&"battle_role", &"")) == &"convoy" and _Scope.entity_id_of(ship) == id:
			return ship
	return null

func nearest(player: Ship) -> StringName:
	var best := 600.0
	var result: StringName = &""
	for id in live:
		if not is_instance_valid(live[id]):
			continue
		var distance := player.position.distance_to(live[id].position)
		if distance < best and not state.economy.fleet.ships[id].targeted:
			result = id
			best = distance
	# 原生世界接管商船：本井物理层商船都已在宿主名册内，只扫描宿主实际商船，不全世界逐艘 managed_ship 查找。
	if _world_manages_convoys() and host != null and is_instance_valid(host):
		for item in host.ships():
			if not is_instance_valid(item):
				continue
			var ship := item as Ship
			if ship == null or ship.is_dead:
				continue
			if StringName(ship.get_meta(&"battle_role", &"")) != &"convoy":
				continue
			var cid := _Scope.entity_id_of(ship)
			if cid.is_empty() or live.has(cid):
				continue
			var c := state.economy.fleet.ships.get(cid) as ConvoyState
			if c == null or c.targeted:
				continue
			var distance2 := player.position.distance_to(ship.position)
			if distance2 < best:
				result = cid
				best = distance2
		return result
	for raw_id in state.economy.fleet.ships.keys():
		var cid := StringName(String(raw_id))
		var c := state.economy.fleet.ships[raw_id] as ConvoyState
		if c == null or c.targeted or live.has(cid):
			continue
		var vessel := managed_ship(cid)
		if vessel == null:
			continue
		var distance2 := player.position.distance_to(vessel.position)
		if distance2 < best:
			result = cid
			best = distance2
	return result

func raid(id: StringName, player: Ship) -> void:
	if nearest(player) != id:
		return
	var ship: Ship = live.get(id) as Ship if live.has(id) else managed_ship(id)
	if ship == null or not is_instance_valid(ship):
		return
	var c: ConvoyState = state.economy.fleet.ships[id]
	c.targeted = true
	ship.team_id = 2
	if ship.get_node_or_null("Manifest") != null:
		(ship.get_node("Manifest") as Label).modulate = Color.SALMON
	notice.emit("已选定劫掠目标 · " + c.title)
