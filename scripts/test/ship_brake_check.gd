extends "res://scripts/test/automated_check_tree.gd"

const FighterExhaust := preload("res://scripts/entity/ship/fighter_exhaust.gd")
const HULL := preload("res://scene/entity/ship/ship.tscn")
const SYNC := preload("res://scene/entity/plane/component/player_input_multiplayer_synchronizer.tscn")
const Assert := preload("res://scripts/test/check_assert.gd")

var failures: PackedStringArray = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var ship := HULL.instantiate() as Ship
	ship.loadout = ShipLoadout.new()
	ship.loadout.weapons.resize(4)
	root.add_child(ship)
	ship.set_process(false)
	var jets: FighterExhaust = ship._exhaust
	jets.set_process(false)
	var cmd := ShipCommand.new()
	cmd.thrusting = true
	cmd.brake_strength = 1.0
	ship._apply_drive_command(cmd)
	ship.velocity = Vector2(0, 200)
	var cooling_before := ship.cooling_remaining
	ship._move(0.1)
	Assert.keep(jets.target == Vector2.RIGHT, "侧滑制动应向惯性方向排气", failures)
	Assert.keep(ship.velocity.is_equal_approx(Vector2(0, 170)), "横向制动或双键优先级错误", failures)
	Assert.keep(ship.cooling_remaining < cooling_before, "制动未升温", failures)
	ship.velocity = Vector2(0, 1)
	ship._move(0.1)
	ship._damp(0.1)
	Assert.keep(ship.velocity == Vector2.ZERO, "制动越过零点", failures)
	ship._move(0.1)
	ship._move(0.1)
	Assert.keep(ship.velocity.is_equal_approx(Vector2(-13, 0)), "持续倒车不稳定", failures)
	Assert.keep(jets.target.x == 0.0 and absf(jets.target.y + ship.loadout.reverse_multiplier) < 0.02,
		"倒车喷口方向或强度错误", failures)
	Assert.keep(JetAudio._owner_thrusting.has(ship.get_instance_id()), "倒车期间应保持推进音", failures)
	cmd.thrusting = false
	cmd.brake_strength = 0.0
	ship._apply_drive_command(cmd)
	ship._move(0.1)
	Assert.keep(jets.target == Vector2.ZERO, "滑行时仍在推进", failures)
	Assert.keep(not JetAudio._owner_thrusting.has(ship.get_instance_id()), "松开制动应结束推进音", failures)
	cmd.brake_strength = 0.5
	ship._apply_drive_command(cmd)
	ship._move(0.1)
	Assert.keep(ship.velocity.x > -13 and ship.velocity.x < 0, "再次按下未制动", failures)
	ship.cooling_remaining = 0.0
	ship.velocity = Vector2(0, 200)
	ship._move(0.1)
	Assert.keep(ship.overheated and ship.velocity.is_equal_approx(Vector2(0, 185)), "过热影响制动", failures)
	_check_serialization(cmd)
	ship.velocity = Vector2.ZERO
	ship._move(0.1)
	Assert.keep(is_equal_approx(ship.velocity.x, -1.95), "过热倒车倍率错误", failures)
	cmd.brake_strength = 0.0
	cmd.thrusting = true
	ship._apply_drive_command(cmd)
	ship.toward_direction = Vector2.RIGHT
	ship.velocity = Vector2.ZERO
	ship._move(0.1)
	ship._move(0.1)
	Assert.keep(is_equal_approx(ship.velocity.x, 12.0), "过热时应持续保留六成推力", failures)
	Assert.keep(absf(jets.target.y - 0.6) < 0.02, "过热尾焰未缩短", failures)
	ship._tick_heat(2.5, 0.0)
	ship._move(0.1)
	Assert.keep(is_equal_approx(ship.velocity.x, 22.0), "散热后未恢复全推力", failures)
	_check_exhaust(ship)
	_check_pilots(ship)
	ship.queue_free()
	if failures.is_empty():
		print("ship_brake_check: OK")
	finish_check(0 if failures.is_empty() else 1)


func _check_exhaust(ship: Ship) -> void:
	var jets: FighterExhaust = ship._exhaust
	Assert.keep(jets.target == Vector2.DOWN, "正常推进未恢复满推力", failures)
	jets.advance(0.02, PI - 0.01)
	Assert.keep(jets.flow.y > 0.0 and jets.flow.y < 1.0, "点火未渐入", failures)
	jets.advance(0.1, -PI + 0.01)
	Assert.keep(jets.turn > 0.0 and jets.turn < 0.1, "跨 ±PI 时转向喷口错误", failures)
	ship.thrust_strength = 0.5
	ship._move(0.01)
	jets.advance(0.1, 0.0)
	Assert.keep(jets.flow == Vector2(0, 0.5), "半推力未缩短尾焰", failures)
	ship.is_thrusting = false
	ship._move(0.01)
	jets.advance(0.02, 0.0)
	Assert.keep(jets.flow.y > 0.0 and jets.flow.y < 0.5, "熄火未渐退", failures)
	jets.advance(0.2, 0.0)
	Assert.keep(jets.flow == Vector2.ZERO and jets.turn == 0.0, "熄火后有残余喷流", failures)


func _check_serialization(cmd: ShipCommand) -> void:
	var replica := preload("res://scene/entity/ship/multiplayer_ship.tscn").instantiate()
	var state_sync := replica.get_node("MultiplayerSynchronizer") as MultiplayerSynchronizer
	var config := state_sync.replication_config
	for path in [^".:cooling_remaining", ^".:overheated", ^"RotationNode/AnimatedSprite2D/Exhaust:target"]:
		Assert.keep(config.has_property(path) and config.property_get_spawn(path)
			and config.property_get_replication_mode(path) == SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE,
			"联机推进器状态同步配置缺失 %s" % path, failures)
	replica.free()
	var sync := SYNC.instantiate()
	sync.write_command(cmd)
	var received: ShipCommand = sync.to_command()
	Assert.keep(received.brake_strength == 0.5, "联机命令丢失模拟制动", failures)
	sync.free()
	var path := "user://brake_check.jsonl"
	CombatReplay.begin_record(path)
	CombatReplay.advance_physics()
	CombatReplay.record("Brake", cmd)
	CombatReplay.flush()
	Assert.keep(CombatReplay.begin_playback(path) == OK, "无法读取回放", failures)
	CombatReplay.advance_physics()
	Assert.keep(CombatReplay.command_for("Brake").brake_strength == 0.5, "回放丢失制动", failures)
	CombatReplay.reset()


func _check_pilots(ship: Ship) -> void:
	ship.overheat_disabled = true
	var convoy := ConvoyPilot.new()
	ship.add_child(convoy)
	convoy.waypoint = ship.position + Vector2(800, 0)
	ship.velocity = Vector2(230, 0)
	Assert.keep(convoy.poll_command(ship).brake_strength > 0.0, "商船超速未制动", failures)
	ship.velocity = Vector2.ZERO
	Assert.keep(convoy.poll_command(ship).brake_strength == 0.0, "商船停车后误倒车", failures)
	var npc := NpcPilot.new()
	npc.profile = NpcProfile.new()
	var slot := NpcFormation.new()
	root.add_child(slot)
	slot.anchor_position = ship.position + Vector2(800, 0)
	npc.set_formation(slot, 0)
	ship.add_child(npc)
	ship.velocity = Vector2(-180, 0)
	var order := npc.poll_command(ship)
	Assert.keep(order.brake_strength > 0.0 and not order.thrusting, "编队急转未制动", failures)
	ship.velocity = Vector2.ZERO
	Assert.keep(npc.poll_command(ship).brake_strength == 0.0, "编队停车后未松刹车", failures)
	slot.queue_free()
