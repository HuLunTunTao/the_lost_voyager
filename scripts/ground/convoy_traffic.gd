class_name ConvoyTraffic
extends Node

signal notice(message: String)
const HULL := preload("res://scene/entity/ship/ship.tscn")
var state: UniverseState
var well: StringName
var root: Node2D
var live: Dictionary = {}
var station: SpaceStation
var station_nodes: Dictionary = {}
var gate: Vector2
var _routes: Dictionary = {}
var _waiting: Dictionary = {}

func _process(_delta: float) -> void:
	for c: ConvoyState in state.economy.fleet.ships.values():
		if not c.airborne() or c.well != well or CivilianOreLift.waiting_for_market(c):
			continue
		var port := endpoint(c)
		if not is_instance_valid(port) or port.is_destroyed:
			continue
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

func nearest(player: Ship) -> StringName:
	var best := 600.0
	var result: StringName = &""
	for id in live:
		var distance := player.position.distance_to(live[id].position)
		if distance < best and not state.economy.fleet.ships[id].targeted:
			result = id
			best = distance
	return result

func raid(id: StringName, player: Ship) -> void:
	if not live.has(id) or nearest(player) != id:
		return
	var ship: Ship = live[id]
	var c: ConvoyState = state.economy.fleet.ships[id]
	c.targeted = true
	ship.team_id = 2
	ship.get_node("Manifest").modulate = Color.SALMON
	notice.emit("已选定劫掠目标 · " + c.title)
