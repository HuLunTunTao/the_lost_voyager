extends "res://scripts/test/automated_check_tree.gd"

## Headless：护航槽位几何、战后不穿心、跟随半径、护卫挡弹。

const _Assert := preload("res://scripts/test/check_assert.gd")

const ESCORT_SCRIPT := preload("res://scripts/entity/ship/npc/npc_escort.gd")
const ESCORT_SCENE := preload("res://scene/test/npc_escort_test.tscn")
const SHIP_DIAMETER := 46.0
const TIME_SCALE := 1.0
const BOOST_HP := 8000
## 按模拟秒计量，使用正常游戏时间步；不让 headless 渲染帧数决定战后观察时长。
const WARMUP_SECONDS := 2.0
const COMBAT_SECONDS := 6.0
const PEACE_SECONDS := 20.0
const PEACE_SETTLE_SECONDS := 10.0
const PEACE_RAM_GRACE_SECONDS := 3.0
const MIN_SAMPLES := 80

var _failures: PackedStringArray = []
var _scene: Node
var _frames: int = 0
var _elapsed_sec: float = 0.0
var _peace_start_sec: float = 0.0
var _lag_sec: Dictionary = {}
var _orange_hits: int = 0
var _escort_hits: int = 0
var _sample_n: int = 0
var _min_dist: float = INF
var _max_dist: float = 0.0
var _peace_min_dist: float = INF
var _peace_min_name: String = ""
var _wiped: bool = false
var _done: bool = false


class CruisePilot extends Pilot:
	var cruise_dir: Vector2 = Vector2.RIGHT
	var cruise_speed: float = 180.0

	func poll_command(ship: Node2D) -> ShipCommand:
		command.aim_direction = cruise_dir
		if ship is Ship:
			command.thrusting = (ship as Ship).speed() < cruise_speed
		else:
			command.thrusting = true
		for i in 4:
			command.fire_slots[i] = false
			command.fire_held[i] = false
		return command


func _initialize() -> void:
	_failures.append_array(_check_geometry())
	if not _failures.is_empty():
		_finish()
		return
	_scene = ESCORT_SCENE.instantiate()
	var player := _scene.get_node_or_null("PlayerShip") as Ship
	if player:
		player.use_player_pilot = false
	root.add_child(_scene)
	Engine.time_scale = TIME_SCALE
	process_frame.connect(_poll)


func _check_geometry() -> PackedStringArray:
	var failures: PackedStringArray = []
	var e = ESCORT_SCRIPT.new()
	e.ring_radius = 110.0
	e.threat_arc_deg = 200.0
	e.orbit_speed_deg = 40.0
	e.debug_slot_count = 5
	e.snap_geometry(false)
	var min_pair := INF
	for i in 5:
		for j in range(i + 1, 5):
			var d: float = e.slot_position(i).distance_to(e.slot_position(j))
			min_pair = minf(min_pair, d)
	_Assert.keep(not (min_pair < SHIP_DIAMETER), "ring slot spacing %s < ship diameter %s" % [min_pair, SHIP_DIAMETER], failures)
	var a0: float = e.slot_angle(0)
	e._tick(0.5)
	var a1: float = e.slot_angle(0)
	var da := wrapf(a1 - a0, -PI, PI)
	_Assert.keep(not (da <= 0.0), "orbit angle did not advance: %s -> %s (da=%s)" % [a0, a1, da], failures)
	e.snap_geometry(true, Vector2.RIGHT)
	var half := deg_to_rad(e.threat_arc_deg * 0.5)
	for i in 5:
		var err := absf(wrapf(e.slot_angle(i), -PI, PI))
		_Assert.keep(not (err > half + 0.02), "threat-arc slot %s angle %s deg exceeds half-arc" % [i, rad_to_deg(err)], failures)
	e.free()
	failures.append_array(_check_contour_keepout())
	return failures


func _check_contour_keepout() -> PackedStringArray:
	var failures: PackedStringArray = []
	var hull_script: GDScript = preload("res://scripts/entity/ship/npc/npc_hull.gd")
	var rect := RectangleShape2D.new()
	rect.size = Vector2(400, 80)
	var xf := Transform2D.IDENTITY
	var inflate := 20.0
	var q_side: Dictionary = hull_script.query_shape(rect, xf, Vector2(300, 0), inflate)
	_Assert.keep(not (q_side.get("sdf", -999.0) < 50.0 or q_side.get("sdf", 999.0) > 110.0), "rect right-side sdf expected ~80, got %s" % q_side.get("sdf"), failures)
	var n_side: Vector2 = q_side.get("normal", Vector2.ZERO)
	_Assert.keep(not (n_side.x < 0.9), "rect right-side normal should face +X, got %s" % n_side, failures)
	var hit: Vector2 = hull_script.ray_surface(rect, xf, Vector2.ZERO, Vector2.RIGHT, inflate)
	_Assert.keep(not (absf(hit.x - 220.0) > 3.0 or absf(hit.y) > 3.0), "rect ray along +X should hit dilated face at x=220, got %s" % hit, failures)
	var q_in: Dictionary = hull_script.query_shape(rect, xf, Vector2(0, 10), inflate)
	var n_in: Vector2 = q_in.get("normal", Vector2.ZERO)
	_Assert.keep(not (n_in.y < 0.9), "inside thin rect, outward normal should be +Y, got %s sdf=%s" % [n_in, q_in.get("sdf")], failures)
	var circ := CircleShape2D.new()
	circ.radius = 23.0
	var hit_c: Vector2 = hull_script.ray_surface(circ, xf, Vector2.ZERO, Vector2.RIGHT, 117.0)
	_Assert.keep(not (absf(hit_c.x - 140.0) > 2.0), "circle dilated ray should stay at r=140, got %s" % hit_c, failures)
	return failures


func _prepare_runtime() -> void:
	var player := _scene.get_node_or_null("PlayerShip") as Ship
	if player == null:
		_failures.append("PlayerShip missing")
		return
	_replace_player_pilot(player)
	player.took_hit.connect(_on_orange_hit)
	_boost_ship(player)
	var escorts := _scene.get_node_or_null("Escorts")
	if escorts:
		for child in escorts.get_children():
			if child is Ship:
				_boost_ship(child)
				(child as Ship).took_hit.connect(_on_escort_hit)
	var enemies := _scene.get_node_or_null("Enemies")
	if enemies:
		for child in enemies.get_children():
			if child is Ship:
				_boost_ship(child)


func _replace_player_pilot(player: Ship) -> void:
	var old := player.get_node_or_null("Pilot")
	var cruise := CruisePilot.new()
	cruise.name = "Pilot"
	if old:
		player.remove_child(old)
		old.queue_free()
	player.add_child(cruise)
	player._pilot = cruise


func _ensure_boosts() -> void:
	if _scene == null or not _scene.is_inside_tree():
		return
	var player := _scene.get_node_or_null("PlayerShip")
	if player is Ship:
		var p := player as Ship
		if not (p._pilot is CruisePilot):
			_replace_player_pilot(p)
		if p.hp_max < BOOST_HP:
			_boost_ship(p)
	for node in _scene.get_tree().get_nodes_in_group("plane"):
		if node is Ship and (node as Ship).hp_max < BOOST_HP:
			_boost_ship(node)


func _boost_ship(ship: Ship) -> void:
	ship.loadout = ship.loadout.duplicate() as ShipLoadout
	ship.loadout.hp_max = BOOST_HP
	ship.hp = BOOST_HP


func _on_orange_hit() -> void:
	_orange_hits += 1


func _on_escort_hit() -> void:
	_escort_hits += 1


func _wipe_enemies() -> void:
	var enemies := _scene.get_node_or_null("Enemies")
	if enemies == null:
		return
	for child in enemies.get_children():
		if child is Ship and not (child as Ship).is_dead:
			var ship := child as Ship
			# 护盾先于船体吸收伤害；必须覆盖两者，才能验证真正无威胁的战后阶段。
			ship.hit(float(ship.hp) + ship.shield + 1.0, CombatDamage.Type.UNTYPED)
			_Assert.keep(ship.is_dead, "enemy survived peace-phase cleanup: " + String(ship.name), _failures)


func _poll() -> void:
	if _done:
		return
	if _scene == null:
		_failures.append("escort scene missing")
		_finish()
		return
	_frames += 1
	if _frames == 3:
		_prepare_runtime()
	_elapsed_sec += _scene.get_process_delta_time()
	if _elapsed_sec < WARMUP_SECONDS:
		return
	if not _wiped:
		_ensure_boosts()
	if not _wiped and _elapsed_sec >= WARMUP_SECONDS + COMBAT_SECONDS:
		_wipe_enemies()
		_wiped = true
		_peace_start_sec = _elapsed_sec
	var dt := _scene.get_process_delta_time()
	var peace_seconds := _elapsed_sec - _peace_start_sec if _wiped else 0.0
	var count_peace_ram := _wiped and peace_seconds >= PEACE_RAM_GRACE_SECONDS
	var count_lag := _wiped and peace_seconds >= PEACE_SETTLE_SECONDS
	_sample_follow(dt, count_peace_ram, count_lag)
	if _wiped and peace_seconds >= PEACE_SECONDS:
		_eval_runtime()
		_finish()


func _sample_follow(dt: float, count_peace_ram: bool, count_lag: bool) -> void:
	var player_node := _scene.get_node_or_null("PlayerShip")
	var escort_node = _scene.get_node_or_null("Escort")
	if player_node == null or escort_node == null or not (player_node is Ship):
		return
	var player := player_node as Ship
	var radius: float = escort_node.ring_radius_px
	if radius < 1.0:
		radius = escort_node.ring_radius
	var lo := radius * 0.5
	var hi := radius * 1.8
	var escorts := _scene.get_node_or_null("Escorts")
	if escorts == null:
		return
	_sample_n += 1
	var member_ships: Array = []
	if escort_node.get("members") != null:
		for path in escort_node.members:
			var node = escort_node.get_node_or_null(path)
			if node:
				member_ships.append(node)
	if member_ships.is_empty():
		member_ships = escorts.get_children()
	for child in member_ships:
		if not (child is Ship) or (child as Ship).is_dead:
			continue
		var ship := child as Ship
		var dist := ship.global_position.distance_to(player.global_position)
		_min_dist = minf(_min_dist, dist)
		_max_dist = maxf(_max_dist, dist)
		if count_peace_ram and dist < _peace_min_dist:
			_peace_min_dist = dist
			_peace_min_name = String(ship.name)
		if count_lag:
			var key := String(ship.name)
			if dist < lo or dist > hi:
				_lag_sec[key] = float(_lag_sec.get(key, 0.0)) + dt
		if player.is_dead:
			_failures.append("protectee died during escort follow")
			_finish()
			return


func _eval_runtime() -> void:
	print("escort clock total_seconds=%.3f peace_seconds=%.3f scale=%.1f" % [_elapsed_sec, _elapsed_sec - _peace_start_sec, Engine.time_scale])
	print("npc_escort_check follow samples=%s dist=[%.1f, %.1f] peace_min=%.1f (%s) orange_hits=%s escort_hits=%s lag=%s" % [
		_sample_n, _min_dist, _max_dist, _peace_min_dist, _peace_min_name, _orange_hits, _escort_hits, _lag_sec
	])
	_Assert.keep(not (_sample_n < MIN_SAMPLES), "follow sampler only ran %s times, expected >= %s" % [_sample_n, MIN_SAMPLES], _failures)
	_Assert.keep(not (_peace_min_dist < SHIP_DIAMETER), "escorts rammed protectee after threats died (min dist %.1f)" % _peace_min_dist, _failures)
	for key in _lag_sec:
		_Assert.keep(not (float(_lag_sec[key]) > 5.0), "%s left the ring for %.2fs (expected <= 5)" % [key, _lag_sec[key]], _failures)
	_Assert.keep(not (_escort_hits <= 0), "escorts took 0 hits, expected to block incoming fire", _failures)
	_Assert.keep(not (_orange_hits >= _escort_hits), "protectee hits %s >= escort hits %s" % [_orange_hits, _escort_hits], _failures)


func _finish() -> void:
	if _done:
		return
	_done = true
	Engine.time_scale = 1.0
	if is_instance_valid(_scene):
		_scene.queue_free()
		_scene = null
	if _failures.is_empty():
		print("npc_escort_check: OK")
		finish_check(0)
	else:
		print("npc_escort_check: FAIL")
		for line in _failures:
			print("  - ", line)
		finish_check(1)
