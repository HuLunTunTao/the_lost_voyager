extends "res://scripts/test/automated_check_tree.gd"

## Headless：推进器升温、散热与弹药恢复。


const _Assert := preload("res://scripts/test/check_assert.gd")

func _initialize() -> void:
	var failures: PackedStringArray = []
	failures.append_array(_check_heat_tick())
	failures.append_array(_check_ammo_tick())
	failures.append_array(_check_loadout_slower_than_spend())
	if failures.is_empty():
		print("resource_regen_check: OK")
		finish_check(0)
	else:
		for line in failures:
			push_error("resource_regen_check: " + line)
		finish_check(1)


func _check_heat_tick() -> PackedStringArray:
	var failures: PackedStringArray = []
	var ship := Ship.new()
	ship.loadout = ShipLoadout.new()
	ship._tick_heat(2.0, 0.5)
	_Assert.keep(is_equal_approx(ship.heat_ratio, 0.1), "半推升温错误", failures)
	ship._tick_heat(9.0, 1.0)
	_Assert.keep(ship.overheated and ship.heat_ratio == 1.0, "满热未降推", failures)
	ship._tick_heat(2.0, 0.0)
	_Assert.keep(ship.overheated, "冷却不足时提前恢复", failures)
	ship._tick_heat(0.5, 0.0)
	_Assert.keep(not ship.overheated and ship.heat_ratio == 0.5, "冷却至一半未恢复", failures)
	ship._tick_heat(10.0, 0.0)
	_Assert.keep(ship.heat_ratio == 0.0, "热量低于零", failures)
	ship._tick_heat(20.0, 1.0)
	ship.overheat_disabled = true
	ship._tick_heat(1.0, 1.0)
	_Assert.keep(not ship.overheated and ship.heat_ratio == 0.0, "禁用过热仍降推", failures)
	ship.free()
	return failures


func _check_ammo_tick() -> PackedStringArray:
	var failures: PackedStringArray = []
	var weapon := ProjectileWeapon.new()
	if not ("ammo_regen_per_sec" in weapon):
		failures.append("Weapon missing ammo_regen_per_sec")
		weapon.free()
		return failures
	weapon.max_ammo = 40
	weapon.ammo = 20
	weapon.ammo_regen_per_sec = 1.0
	weapon._process(1.0)
	_Assert.keep(not (weapon.ammo != 21), "ammo 20 + 1.0*1.0 should become 21, got %s" % weapon.ammo, failures)
	weapon.ammo = 39
	weapon.ammo_regen_per_sec = 2.0
	weapon._process(2.0)
	_Assert.keep(not (weapon.ammo != 40), "ammo should clamp at max 40, got %s" % weapon.ammo, failures)
	weapon.ammo = 10
	weapon.ammo_regen_per_sec = 0.0
	weapon._process(3.0)
	_Assert.keep(not (weapon.ammo != 10), "zero ammo regen should stay 10, got %s" % weapon.ammo, failures)
	weapon.free()
	return failures


func _check_loadout_slower_than_spend() -> PackedStringArray:
	var failures: PackedStringArray = []
	var made := ShipLoadout.make_default()
	if made.weapons.is_empty() or not ("ammo_regen_per_sec" in made.weapons[0]):
		failures.append("WeaponLoadout missing ammo_regen_per_sec")
		return failures
	for i in made.weapons.size():
		var def: WeaponLoadout = made.weapons[i]
		if def.ammo_regen_per_sec <= 0.0:
			failures.append("weapon %d regen should be > 0" % i)
			continue
		var spend := float(def.ammo_cost) / maxf(def.cooldown, 0.001)
		if def.ammo_regen_per_sec >= spend:
			failures.append("weapon %d regen %s should be slower than spend %s" % [
				i, def.ammo_regen_per_sec, spend
			])
	var weapon := Weapon.new()
	var q: WeaponLoadout = made.weapons[0]
	weapon.configure_from_loadout(q)
	_Assert.keep(not (absf(weapon.ammo_regen_per_sec - q.ammo_regen_per_sec) > 0.001), "configure_from_loadout dropped ammo_regen_per_sec", failures)
	weapon.free()
	return failures
