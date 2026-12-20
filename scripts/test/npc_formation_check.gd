extends "res://scripts/test/automated_check_tree.gd"

## Headless：编队槽位几何、建筑受击摧毁后网格打通、验收场景 90s 内抵达。

const _Assert := preload("res://scripts/test/check_assert.gd")

const FORMATION_SCRIPT := preload("res://scripts/entity/ship/npc/npc_formation.gd")
const NAV_SCRIPT := preload("res://scripts/entity/ship/npc/npc_nav_grid.gd")
const BUILDING_SCENE := preload("res://scene/entity/building/building.tscn")
const NAV_SCENE := preload("res://scene/test/npc_formation_nav.tscn")

var _failures: PackedStringArray = []
var _world: Node2D
var _grid
var _building: Building
var _nav_root: Node
var _deadline_usec: int = 0
var _probe_frames: int = 0
var _phase: int = 0
## 往返摇摆检测：速度方向相邻采样翻转 > 120° 记一次。
var _vel_prev: Dictionary = {}
var _reversals: Dictionary = {}
var _travel_samples: int = 0


func _initialize() -> void:
	_failures.append_array(_check_wedge_slots())
	if not _failures.is_empty():
		_finish()
		return
	_world = Node2D.new()
	_world.name = "NavProbe"
	root.add_child(_world)
	_grid = NAV_SCRIPT.new()
	_grid.bounds = Rect2(0, 0, 800, 320)
	_grid.cell_size = 32.0
	_grid.clearance = 28.0
	_grid.debug_draw = false
	_world.add_child(_grid)
	_building = BUILDING_SCENE.instantiate() as Building
	_building.blocks = [Rect2(-48, -80, 96, 160)]
	_building.hp_max = 90
	_building.position = Vector2(400, 160)
	_world.add_child(_building)
	_phase = 1
	process_frame.connect(_tick)


func _check_wedge_slots() -> PackedStringArray:
	var failures: PackedStringArray = []
	var f = FORMATION_SCRIPT.new()
	f.spacing = 110.0
	f.shape = 0
	f.anchor_position = Vector2.ZERO
	f.anchor_heading = 0.0
	var b: Vector2 = f.slot_position(1)
	var c: Vector2 = f.slot_position(2)
	var bc := b.distance_to(c)
	_Assert.keep(not (bc < 110.0 * 0.8), "WEDGE slot 1-2 distance %s, expected >= 88" % bc, failures)
	f.anchor_heading = PI * 0.5
	var b2: Vector2 = f.slot_position(1)
	var expected := Vector2(-110.0 * 0.45, -110.0).rotated(PI * 0.5)
	_Assert.keep(not (b2.distance_to(expected) > 1.0), "WEDGE slot 1 did not rotate with heading: %s vs %s" % [b2, expected], failures)
	f.free()
	return failures


func _tick() -> void:
	if _phase == 1:
		_probe_frames += 1
		if _probe_frames < 4:
			return
		_grid.rebuild()
		_phase = 2
		_probe_frames = 0
		return
	if _phase == 2:
		_probe_frames += 1
		if _probe_frames < 2:
			return
		_eval_building_path_then_destroy()
		return
	if _phase == 3:
		_probe_frames += 1
		if _probe_frames < 4:
			return
		_grid.rebuild()
		_phase = 4
		_probe_frames = 0
		return
	if _phase == 4:
		_Assert.keep(not (_grid.is_blocked(Vector2(400, 160))), "building center still blocked after destroy+rebuild", _failures)
		if is_instance_valid(_world):
			_world.queue_free()
		_world = null
		_phase = 5
		return
	if _phase == 5:
		if not _failures.is_empty():
			_finish()
			return
		_start_scene_run()
		_phase = 6
		return
	if _phase == 6:
		_poll_arrival()


func _eval_building_path_then_destroy() -> void:
	if _grid == null or _building == null:
		_failures.append("nav probe missing nodes")
		_phase = 5
		return
	_Assert.keep(_grid.is_blocked(Vector2(400, 160)), "building center should be blocked before destroy", _failures)
	var path_before: PackedVector2Array = _grid.find_path(Vector2(40, 160), Vector2(760, 160))
	if path_before.is_empty():
		_failures.append("path around intact building is empty")
	else:
		for p in path_before:
			if _grid.is_blocked(p):
				_failures.append("path point %s is solid" % p)
				break
	var hp_before := _building.hp
	_building.hit(30)
	_Assert.keep(not (_building.hp != hp_before - 30), "building hit did not subtract HP: %s -> %s" % [hp_before, _building.hp], _failures)
	while _building.hp > 0 and not _building.is_destroyed:
		_building.hit(40)
	_Assert.keep(_building.is_destroyed, "building did not destroy at HP 0", _failures)
	var any_col_on := false
	for child in _building.get_children():
		if child is CollisionShape2D and not (child as CollisionShape2D).disabled:
			any_col_on = true
	_Assert.keep(not (any_col_on), "destroyed building still has enabled CollisionShape2D", _failures)
	_phase = 3
	_probe_frames = 0


func _start_scene_run() -> void:
	_nav_root = NAV_SCENE.instantiate()
	root.add_child(_nav_root)
	Engine.time_scale = 6.0
	_deadline_usec = Time.get_ticks_usec() + 16_000_000


func _poll_arrival() -> void:
	if _nav_root == null:
		_failures.append("nav scene missing")
		_finish()
		return
	if Time.get_ticks_usec() > _deadline_usec:
		var formation := _nav_root.get_node_or_null("Formation")
		var grid := _nav_root.get_node_or_null("NavGrid")
		var extra := ""
		if formation:
			extra += " arrived=%s cruise=%s anchor=%s path_i=%s pathn=%s" % [
				formation.is_arrived(),
				formation.cruising,
				formation.anchor_position,
				formation._path_i,
				formation._path.size(),
			]
		if grid:
			extra += " last_path=%s" % grid.last_path.size()
		for node in _nav_root.get_tree().get_nodes_in_group("plane"):
			if node is Ship:
				var p = node.get_node_or_null("Pilot")
				var st := ""
				if p and p.has_method("current_mode_name"):
					st = str(p.current_mode_name())
				extra += " | %s pos=%s cooling=%.0f state=%s" % [node.name, node.global_position, node.cooling_remaining, st]
		_failures.append("formation did not arrive within 90s game time%s" % extra)
		_finish()
		return
	var formation := _nav_root.get_node_or_null("Formation")
	if formation == null or not formation.has_method("is_arrived"):
		_failures.append("Formation node missing")
		_finish()
		return
	for node in _nav_root.get_tree().get_nodes_in_group("plane"):
		if node is Ship and (node as Ship).is_dead:
			_failures.append("a ship died during formation travel")
			_finish()
			return
	_sample_reversals()
	if formation.is_arrived():
		print("npc_formation_check arrived=true samples=%s reversals=%s" % [_travel_samples, _reversals])
		for name in _reversals:
			# 起步占位允许 1 次；巡航中再逆着锚点飞就是往返摇摆回归。
			_Assert.keep(not (int(_reversals[name]) > 2), "%s flew against the anchor %s times during travel (expected <= 2)" % [name, _reversals[name]], _failures)
		_finish()


## 「往返」= 锚点在前进时，成员却以明显速度逆着锚点航向飞。按进入该状态的次数计。
func _sample_reversals() -> void:
	_travel_samples += 1
	var formation := _nav_root.get_node_or_null("Formation")
	if formation == null:
		return
	var anchor_v: Vector2 = formation.anchor_velocity
	if anchor_v.length() < 30.0:
		return
	for node in _nav_root.get_tree().get_nodes_in_group("plane"):
		if not (node is Ship):
			continue
		var ship := node as Ship
		var v := ship.velocity
		var key := String(ship.name)
		var against := v.length() > 30.0 and v.dot(anchor_v) < 0.0
		if against and not bool(_vel_prev.get(key, false)):
			_reversals[key] = int(_reversals.get(key, 0)) + 1
			print("  reversal %s sample=%s pos=%s speed=%.0f anchor=%s" % [key, _travel_samples, ship.global_position, v.length(), formation.anchor_position])
		_vel_prev[key] = against


func _finish() -> void:
	# 结束后仍会泵事件循环收尾；必须先断开采样，避免访问待删除的夹具。
	if process_frame.is_connected(_tick):
		process_frame.disconnect(_tick)
	Engine.time_scale = 1.0
	if _failures.is_empty():
		print("npc_formation_check: OK")
		finish_check(0)
	else:
		print("npc_formation_check: FAIL")
		for line in _failures:
			print("  - ", line)
		finish_check(1)
