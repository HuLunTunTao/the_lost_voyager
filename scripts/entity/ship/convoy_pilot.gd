class_name ConvoyPilot
extends Pilot

const CRUISE_SPEED := 150.0
# 畅通时两次查询间最多巡航 15 px；绕行时更快重新检查原航线。
const CLEAR_INTERVAL := 0.1
const DETOUR_INTERVAL := 0.05
const MAX_PROBE_TRAVEL := CRUISE_SPEED * CLEAR_INTERVAL

var waypoint: Vector2
var route: Curve2D
var _navigation: RefCounted
var _probe_left := 0.0
var _last_waypoint := Vector2.INF
var _last_probe_position := Vector2.INF
var _detour := Vector2.ZERO
var _touching := false
var _yielding := false


func _ready() -> void:
	_navigation = ClassDB.instantiate(&"NpcController") as RefCounted
	if _navigation == null or not _navigation.has_method(&"avoid_motion"):
		push_error("ConvoyPilot 需要带有 avoid_motion 的原生 NpcController，请重新构建战斗扩展")
		_navigation = null


func poll_command(node: Node2D) -> ShipCommand:
	command.brake_strength = 0.0
	if _navigation == null:
		command.thrusting = false
		return command
	var ship := node as Ship
	var delta := get_physics_process_delta_time() if Engine.is_in_physics_frame() else get_process_delta_time()
	var battle_host := BattleScope.host_of(self)
	if battle_host != null:
		delta = float(battle_host.call("step_delta"))
	_probe_left -= delta
	if route:
		# 沿弯道前视，避免把转角后的站壁当成需要绕行的障碍。
		var progress := route.get_closest_offset(ship.global_position)
		var target := route.sample_baked(minf(progress + 45.0, route.get_baked_length()))
		var desired := (target - ship.global_position).limit_length(45.0) * (CRUISE_SPEED / 45.0)
		if _probe_left <= 0.0:
			_yielding = _must_yield(ship, desired, progress)
			_probe_left = DETOUR_INTERVAL
		if _yielding:
			command.thrusting = false
			command.aim_direction = desired.normalized()
			command.brake_strength = 1.0 if ship.velocity.length() > 2.0 else 0.0
			return command
		return _steer(ship, desired)
	var direction := (waypoint - ship.global_position).normalized()
	# 预测沿航线的碰撞，不能拿抵消惯性的喷气方向当作航向。
	var direct := direction * CRUISE_SPEED
	var touching := ship.get_slide_collision_count() > 0
	var travel_sq := ship.global_position.distance_squared_to(_last_probe_position)
	var moved_far := travel_sq >= MAX_PROBE_TRAVEL * MAX_PROBE_TRAVEL
	if _probe_left <= 0.0 or moved_far or waypoint != _last_waypoint or (touching and not _touching):
		var course: Vector2 = _navigation.call(&"avoid_motion", ship, direct)
		_detour = Vector2.ZERO if course == direct else course
		_probe_left = CLEAR_INTERVAL if _detour == Vector2.ZERO else DETOUR_INTERVAL
		_last_waypoint = waypoint
		_last_probe_position = ship.global_position
	_touching = touching
	var desired := direct if _detour == Vector2.ZERO else _detour
	return _steer(ship, desired)


func _steer(ship: Ship, desired: Vector2) -> ShipCommand:
	var correction := desired - ship.velocity
	# 只有惯性明显妨碍转向或超速时才刹车。低速松开，避免绕障时误入倒车。
	var speed := ship.velocity.length()
	if speed > CRUISE_SPEED + 8.0 or (speed > 40.0 and ship.velocity.dot(desired) < speed * CRUISE_SPEED * 0.4):
		command.brake_strength = clampf((speed - CRUISE_SPEED) / 40.0, 0.25, 1.0) if _detour == Vector2.ZERO else 1.0
		command.thrusting = false
		command.aim_direction = desired.normalized()
		return command
	command.thrusting = correction.length_squared() > 16.0
	command.aim_direction = correction.normalized() if command.thrusting else desired.normalized()
	return command


# 在交叉口预估两船最近距离，先让横穿的巡逻舰通过。跟船只看前方，避免相互等待。
func _must_yield(ship: Ship, desired: Vector2, progress: float) -> bool:
	var forward := desired.normalized()
	for node in ship.get_parent().get_children():
		var other := node as Ship
		if not other or other == ship or other.is_dead:
			continue
		var delta := other.global_position - ship.global_position
		if delta.length_squared() > 260.0 * 260.0 or delta.dot(forward) < 15.0:
			continue
		var clearance := ship.hull_radius() + other.hull_radius() + 18.0
		for step in range(1, 5):
			var t := step * 0.2
			var ahead := route.sample_baked(minf(progress + CRUISE_SPEED * t, route.get_baked_length()))
			if ahead.distance_squared_to(other.global_position + other.velocity * t) < clearance * clearance:
				return true
	return false
