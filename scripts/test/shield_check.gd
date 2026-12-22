extends SceneTree

## Headless：伤害先打盾；盾破后才扣 HP；停手一段时间后盾快回。


const _Assert := preload("res://scripts/test/check_assert.gd")

func _initialize() -> void:
	var failures: PackedStringArray = []
	failures.append_array(_check_absorb())
	failures.append_array(_check_overflow())
	failures.append_array(_check_regen())
	if failures.is_empty():
		print("shield_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("shield_check: " + line)
		quit(1)


func _check_absorb() -> PackedStringArray:
	var failures: PackedStringArray = []
	var ship := _make_ship(200, 80)
	ship.hit(30, CombatDamage.Type.KINETIC)
	_Assert.keep(not (ship.hp != 200), "shield should eat 30, hp stayed 200, got %s" % ship.hp, failures)
	_Assert.keep(not (absf(ship.shield - 50.0) > 0.01), "shield 80-30 should be 50, got %s" % ship.shield, failures)
	ship.free()
	return failures


func _check_overflow() -> PackedStringArray:
	var failures: PackedStringArray = []
	var ship := _make_ship(200, 50)
	ship.hit(80, CombatDamage.Type.KINETIC)
	_Assert.keep(not (absf(ship.shield) > 0.01), "overflow should empty shield, got %s" % ship.shield, failures)
	_Assert.keep(not (ship.hp != 170), "overflow 80-50 should drop hp to 170, got %s" % ship.hp, failures)
	ship.free()
	return failures


func _check_regen() -> PackedStringArray:
	var failures: PackedStringArray = []
	var ship := _make_ship(200, 80)
	ship.loadout.shield_regen_delay = 1.0
	ship.loadout.shield_regen_per_sec = 40.0
	ship.hit(40, CombatDamage.Type.KINETIC)
	ship._tick_shield(0.5)
	_Assert.keep(not (absf(ship.shield - 40.0) > 0.01), "regen should wait for delay, shield %s" % ship.shield, failures)
	ship._tick_shield(0.6)
	_Assert.keep(not (ship.shield <= 40.0 + 0.01), "after delay shield should start regen, got %s" % ship.shield, failures)
	_Assert.keep(not (ship.shield > 80.0 + 0.01), "shield exceeded max: %s" % ship.shield, failures)
	var before: float = ship.shield
	ship.hit(1, CombatDamage.Type.KINETIC)
	ship._tick_shield(0.5)
	_Assert.keep(not (ship.shield > before - 1.0 + 0.01), "new hit should stop regen", failures)
	ship.free()
	return failures


func _make_ship(hp_max: int, shield_max: float) -> Ship:
	var ship := Ship.new()
	ship.loadout = ShipLoadout.new()
	ship.loadout.hp_max = hp_max
	ship.hp = hp_max
	ship.loadout.shield_max = shield_max
	ship.shield = shield_max
	return ship
