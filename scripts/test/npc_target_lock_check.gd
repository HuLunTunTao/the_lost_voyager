extends "res://scripts/test/automated_check_tree.gd"

const SHIP := preload("res://scene/entity/ship/ship.tscn")
const _Assert := preload("res://scripts/test/check_assert.gd")

var _failures: PackedStringArray = []
var _pilot: NpcPilot
var _native: RefCounted
var _command: ShipCommand

class RosterGround extends Ground:
	func _ready() -> void:
		add_to_group(&"ground")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_check_lock(Node2D.new())
	_check_lock(RosterGround.new())
	_check_flee_timer()
	_check_flee_weight()
	if _failures.is_empty():
		print("npc_target_lock_check: OK")
	finish_check(0 if _failures.is_empty() else 1)


func _ship(parent: Node, team: int, x: float) -> Ship:
	var ship := SHIP.instantiate() as Ship
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.team_id = team
	ship.position.x = x
	parent.add_child(ship)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	return ship


func _setup_controller(ship: Ship, state: String) -> void:
	_pilot = NpcPilot.new()
	_pilot.profile = NpcProfile.new()
	_pilot.profile.aim_noise_deg = 0.0
	ship.add_child(_pilot)
	_native = ClassDB.instantiate(&"NpcController")
	var rng := RandomNumberGenerator.new()
	rng.seed = 91827
	_Assert.keep(bool(_native.call("setup", _pilot.profile, rng, state)), "native setup rejected", _failures)
	_command = ShipCommand.new()


func _poll(ship: Ship, delta: float) -> Dictionary:
	_Assert.keep(bool(_native.call("poll", ship, _pilot, _command, delta, false)), "native poll rejected", _failures)
	return _native.call("inspect")


func _expect_target(ship: Ship, delta: float, target: Ship, label: String) -> void:
	var expected := target.get_instance_id() if target != null else 0
	var snapshot := _poll(ship, delta)
	_Assert.keep(snapshot["primary_target_id"] == expected, label, _failures)


func _move_ship(ship: Ship, x: float) -> void:
	ship.position.x = x
	ship.notify_transform_changed()


func _check_lock(world: Node2D) -> void:
	root.add_child(world)
	var ship := _ship(world, 0, 0.0)
	var first := _ship(world, 1, 450.0)
	var second := _ship(world, 1, 750.0)
	var station := Building.new()
	station.team_id = 1
	station.invincible = true
	station.position.x = 150.0
	world.add_child(station)
	var ground := world as Ground
	if ground != null:
		ground.combat_roster.rebuild(self)
	_setup_controller(ship, "Attack")

	_expect_target(ship, 1.0, first, "initial selection should prefer a damageable ship")
	_move_ship(second, 220.0)
	_expect_target(ship, 0.75, first, "one challenge should keep the current target")
	_expect_target(ship, 0.75, first, "two challenges must respect the minimum hold")
	_move_ship(second, 750.0)
	_expect_target(ship, 0.75, first, "the invincible station should not break the lock")
	_move_ship(second, 220.0)
	_expect_target(ship, 0.75, first, "an interrupted challenge must start over")
	_expect_target(ship, 0.75, second, "two consecutive challenges should switch the lock")

	_move_ship(first, 80.0)
	_move_ship(second, 450.0)
	_expect_target(ship, 0.75, second, "the previous target should be banned")
	_expect_target(ship, 0.75, second, "the ban should last two seconds")
	_expect_target(ship, 0.75, second, "scans during the ban must not count toward confirmation")
	_expect_target(ship, 0.75, first, "the previous target should be eligible after the ban")

	first.free()
	_expect_target(ship, 0.2, second, "a freed target should be replaced at the next decision")
	second.free()
	station.free()
	_expect_target(ship, 0.2, null, "a freed target should be cleared with no replacement")
	world.free()


func _check_flee_timer() -> void:
	var world := Node2D.new()
	root.add_child(world)
	var ship := _ship(world, 0, 0.0)
	ship.hp = 1.0
	_setup_controller(ship, "Flee")
	var snapshot: Dictionary
	for frame in 252:
		snapshot = _poll(ship, 1.0 / 60.0)
		if frame == 179:
			_Assert.keep(snapshot["state"] == "Flee" and float(snapshot["safe_elapsed"]) >= 2.8,
				"three safe seconds should count as roughly three seconds of retreat", _failures)
	_Assert.keep(snapshot["state"] == "Idle", "retreat should end after four safe seconds", _failures)
	world.free()


func _check_flee_weight() -> void:
	var world := Node2D.new()
	root.add_child(world)
	var ship := _ship(world, 0, 0.0)
	ship.hp = 1.0
	_ship(world, 1, 100.0)
	var ally := _ship(world, 0, 0.0)
	ally.position.y = 100.0
	_setup_controller(ship, "Flee")
	var flee: Vector2 = _poll(ship, 1.0)["flee_direction"]
	_Assert.keep(flee.x < -0.9, "the nearest threat must outweigh a perpendicular ally when fleeing", _failures)
	_Assert.keep(absf(flee.y) < 0.3, "the ally term should only bend the flee heading", _failures)
	world.free()
