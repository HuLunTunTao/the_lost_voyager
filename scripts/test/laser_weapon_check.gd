extends SceneTree

## Headless sanity check: W is LaserWeapon, ammo 10%/shot, Q stays ProjectileWeapon.


const _Assert := preload("res://scripts/test/check_assert.gd")

var _ship: Ship


func _initialize() -> void:
	var ship_scene := load("res://scene/entity/ship/ship.tscn") as PackedScene
	var ground := Ground.new()
	ground.name = "LaserCheckGround"
	root.add_child(ground)
	_ship = ship_scene.instantiate() as Ship
	ground.add_child(_ship)
	process_frame.connect(_run_check, CONNECT_ONE_SHOT)


func _run_check() -> void:
	var failures: PackedStringArray = []
	var loadout := load("res://resource/ship/default_ship_loadout.tres") as ShipLoadout
	if loadout == null or loadout.weapons.size() < 4:
		failures.append("default_ship_loadout missing 4 weapons")
		_finish(failures)
		return
	var w_def: WeaponLoadout = loadout.weapons[1]
	_Assert.keep(not (w_def.kind != WeaponLoadout.Kind.LASER), "W kind is %s, expected LASER" % w_def.kind, failures)
	_Assert.keep(not (w_def.damage_type != CombatDamage.Type.ENERGY), "W damage_type is %s, expected ENERGY" % w_def.damage_type, failures)
	_Assert.keep(not (w_def.size != WeaponLoadout.Size.MEDIUM), "W size is %s, expected MEDIUM" % w_def.size, failures)
	_Assert.keep(not (w_def.cooldown != 2.0), "W cooldown is %s, expected 2.0" % w_def.cooldown, failures)
	_Assert.keep(not (w_def.max_ammo != 100), "W max_ammo is %s, expected 100" % w_def.max_ammo, failures)
	_Assert.keep(not (w_def.ammo_cost != 10), "W ammo_cost is %s, expected 10 (10%%)" % w_def.ammo_cost, failures)
	var q_def: WeaponLoadout = loadout.weapons[0]
	_Assert.keep(not (q_def.kind != WeaponLoadout.Kind.PROJECTILE), "Q kind is %s, expected PROJECTILE" % q_def.kind, failures)
	_Assert.keep(not (q_def.damage_type != CombatDamage.Type.KINETIC), "Q damage_type is %s, expected KINETIC" % q_def.damage_type, failures)
	_Assert.keep(not (q_def.size != WeaponLoadout.Size.LIGHT), "Q size is %s, expected LIGHT" % q_def.size, failures)

	var ship := _ship
	if ship == null or ship.weapon_slots.size() < 2:
		failures.append("ship has %s slots" % (ship.weapon_slots.size() if ship else -1))
		_finish(failures)
		return
	var q_slot: WeaponSlot = ship.weapon_slots[0]
	var w_slot: WeaponSlot = ship.weapon_slots[1]
	_Assert.keep((q_slot.weapon is ProjectileWeapon), "Q weapon is %s, expected ProjectileWeapon" % q_slot.weapon, failures)
	if not (w_slot.weapon is LaserWeapon):
		failures.append("W weapon is %s, expected LaserWeapon" % w_slot.weapon)
	else:
		var laser: LaserWeapon = w_slot.weapon
		_Assert.keep(not (laser.max_ammo != 100 or laser.ammo != 100), "W ammo start %s/%s, expected 100/100" % [laser.ammo, laser.max_ammo], failures)
		_Assert.keep(not (laser.ammo_cost != 10), "W runtime ammo_cost %s, expected 10" % laser.ammo_cost, failures)
		_Assert.keep(not (laser.cooldown != 2.0), "W runtime cooldown %s, expected 2.0" % laser.cooldown, failures)
		var beam := laser.get_node_or_null("LaserBeam2D") as LaserBeam2D
		_Assert.keep(not (beam == null), "W missing transplanted LaserBeam2D child", failures)
		var fired := w_slot.try_fire(Vector2.RIGHT, 0)
		if not fired:
			failures.append("first W try_fire failed")
		elif beam != null and not beam.is_casting:
			failures.append("W LaserBeam2D is_casting is false after fire")
		_Assert.keep(not (laser.ammo != 90), "after one shot ammo is %s, expected 90" % laser.ammo, failures)
		_Assert.keep(not (laser.ammo_percent() != 90), "after one shot percent is %s, expected 90" % laser.ammo_percent(), failures)
		_Assert.keep(not (laser.can_fire), "W can_fire still true during 2s cooldown", failures)
		var fired_again := w_slot.try_fire(Vector2.RIGHT, 0)
		_Assert.keep(not (fired_again), "second W try_fire succeeded during cooldown", failures)
		_Assert.keep(not (laser.ammo != 90), "cooldown shot consumed extra ammo: %s" % laser.ammo, failures)
		laser.ammo = 0
		laser.can_fire = true
		_Assert.keep(not (w_slot.try_fire(Vector2.RIGHT, 0)), "empty W slot was allowed to fire", failures)

	if q_slot.weapon is ProjectileWeapon:
		var proj: ProjectileWeapon = q_slot.weapon
		_Assert.keep(not (proj.ammo_cost != 1), "Q ammo_cost is %s, expected 1" % proj.ammo_cost, failures)
		_Assert.keep(not (proj.color.b < 0.5 or proj.color.r > 0.6), "Q color is not blue-ish: %s" % proj.color, failures)
		var q_ammo := proj.ammo
		if not q_slot.try_fire(Vector2.RIGHT, 0):
			failures.append("Q try_fire failed")
		elif proj.ammo != q_ammo - 1:
			failures.append("Q ammo delta %s, expected 1" % (q_ammo - proj.ammo))

	_check_fixed_clock(failures)
	_finish(failures)


func _check_fixed_clock(failures: PackedStringArray) -> void:
	CombatReplay.uses_fixed_tick = true
	var laser := LaserWeapon.new()
	laser.cooldown = 2.0
	laser.ammo_regen_per_sec = 1.0
	_ship.add_child(laser)
	_Assert.keep(laser.try_fire(_ship, Vector2.RIGHT, 0), "fixed laser failed", failures)
	_Assert.keep(laser.is_physics_processing() and not laser.is_processing(), "two supply clocks", failures)
	laser._process(0.5)
	_Assert.keep(laser.cooldown_left == 2.0, "render frame advanced fixed cooldown", failures)
	laser._physics_process(1.0)
	_Assert.keep(not laser._beam.is_casting and laser.is_physics_processing(), "beam stopped cooldown", failures)
	_Assert.keep(laser.ammo == laser.max_ammo and laser.cooldown_left == 1.0, "fixed supply drift", failures)
	laser._physics_process(1.0)
	_Assert.keep(laser.can_fire and not laser.is_physics_processing(), "fixed cooldown did not sleep", failures)
	laser.free()
	CombatReplay.reset()


func _finish(failures: PackedStringArray) -> void:
	if failures.is_empty():
		print("laser_weapon_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("laser_weapon_check: " + line)
		quit(1)
