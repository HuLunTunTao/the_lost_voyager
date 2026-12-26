extends SceneTree

## Headless：装甲按伤害类型减免；槽位按规格拒装；默认 R 是能量近战。


const _Assert := preload("res://scripts/test/check_assert.gd")

func _initialize() -> void:
	var failures: PackedStringArray = []
	failures.append_array(_check_mitigation())
	failures.append_array(_check_untyped_bypasses())
	failures.append_array(_check_ship_hit())
	failures.append_array(_check_slot_compat())
	failures.append_array(_check_default_tags())
	failures.append_array(_check_make_default_aligned())
	if failures.is_empty():
		print("combat_damage_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("combat_damage_check: " + line)
		quit(1)


func _check_mitigation() -> PackedStringArray:
	var failures: PackedStringArray = []
	var loadout := ShipLoadout.new()
	_Assert.keep(not (CombatDamage.mitigated(90.0, CombatDamage.Type.ENERGY, loadout) != 90), "resist 0 should keep 90, got %s" % CombatDamage.mitigated(90.0, CombatDamage.Type.ENERGY, loadout), failures)
	loadout.energy_resist = 0.5
	_Assert.keep(not (CombatDamage.mitigated(90.0, CombatDamage.Type.ENERGY, loadout) != 45), "energy 90 @ 0.5 resist expected 45, got %s" % CombatDamage.mitigated(90.0, CombatDamage.Type.ENERGY, loadout), failures)
	_Assert.keep(not (CombatDamage.mitigated(90.0, CombatDamage.Type.KINETIC, loadout) != 90), "kinetic should ignore energy resist, got %s" % CombatDamage.mitigated(90.0, CombatDamage.Type.KINETIC, loadout), failures)
	return failures


func _check_untyped_bypasses() -> PackedStringArray:
	var failures: PackedStringArray = []
	var loadout := ShipLoadout.new()
	loadout.kinetic_resist = 1.0
	loadout.energy_resist = 1.0
	loadout.explosive_resist = 1.0
	_Assert.keep(not (CombatDamage.mitigated(5.0, CombatDamage.Type.UNTYPED, loadout) != 5), "UNTYPED should ignore armor, got %s" % CombatDamage.mitigated(5.0, CombatDamage.Type.UNTYPED, loadout), failures)
	return failures


func _check_ship_hit() -> PackedStringArray:
	var failures: PackedStringArray = []
	var ship := Ship.new()
	var loadout := ShipLoadout.new()
	loadout.hp_max = 200
	loadout.energy_resist = 0.5
	ship.loadout = loadout
	ship.hp = 200
	ship.hit(90, CombatDamage.Type.ENERGY)
	_Assert.keep(not (ship.hp != 155), "ship energy hit 90 @ 0.5 resist expected hp 155, got %s" % ship.hp, failures)
	ship.hit(30, CombatDamage.Type.KINETIC)
	_Assert.keep(not (ship.hp != 125), "kinetic 30 should be unmitigated, hp %s" % ship.hp, failures)
	ship.hit(10)
	_Assert.keep(not (ship.hp != 115), "untyped hit(10) should bypass armor, hp %s" % ship.hp, failures)
	ship.free()
	return failures


func _check_slot_compat() -> PackedStringArray:
	var failures: PackedStringArray = []
	var fighter := WeaponSlot.new()
	fighter.accepted_sizes = [
		WeaponLoadout.Size.LIGHT,
		WeaponLoadout.Size.MEDIUM,
	]
	var cruiser := WeaponSlot.new()
	cruiser.accepted_sizes = [
		WeaponLoadout.Size.MEDIUM,
		WeaponLoadout.Size.HEAVY,
	]
	var light := WeaponLoadout.new()
	light.size = WeaponLoadout.Size.LIGHT
	var medium := WeaponLoadout.new()
	medium.size = WeaponLoadout.Size.MEDIUM
	var heavy := WeaponLoadout.new()
	heavy.size = WeaponLoadout.Size.HEAVY
	_Assert.keep(not (not fighter.can_accept(light) or not fighter.can_accept(medium) or fighter.can_accept(heavy)), "fighter slot should accept light+medium only", failures)
	_Assert.keep(not (cruiser.can_accept(light) or not cruiser.can_accept(medium) or not cruiser.can_accept(heavy)), "cruiser slot should accept medium+heavy only", failures)
	fighter.apply_definition(heavy)
	_Assert.keep(not (fighter.weapon != null), "fighter slot equipped a rejected heavy weapon", failures)
	fighter.free()
	cruiser.free()
	return failures


func _check_default_tags() -> PackedStringArray:
	var failures: PackedStringArray = []
	var loadout := load("res://resource/ship/default_ship_loadout.tres") as ShipLoadout
	if loadout == null or loadout.weapons.size() < 4:
		failures.append("default_ship_loadout missing 4 weapons")
		return failures
	var q: WeaponLoadout = loadout.weapons[0]
	var w: WeaponLoadout = loadout.weapons[1]
	var e: WeaponLoadout = loadout.weapons[2]
	var r: WeaponLoadout = loadout.weapons[3]
	_Assert.keep(not (q.damage_type != CombatDamage.Type.KINETIC or q.size != WeaponLoadout.Size.LIGHT), "Q should be kinetic light", failures)
	_Assert.keep(not (w.damage_type != CombatDamage.Type.ENERGY or w.size != WeaponLoadout.Size.MEDIUM), "W should be energy medium", failures)
	_Assert.keep(not (e.damage_type != CombatDamage.Type.KINETIC or e.size != WeaponLoadout.Size.LIGHT), "E should be kinetic light", failures)
	_Assert.keep(not (r.kind != WeaponLoadout.Kind.MELEE), "R kind is %s, expected MELEE" % r.kind, failures)
	_Assert.keep(not (r.damage_type != CombatDamage.Type.ENERGY), "R damage_type is %s, expected ENERGY" % r.damage_type, failures)
	_Assert.keep(not (r.size != WeaponLoadout.Size.MEDIUM), "R size is %s, expected MEDIUM" % r.size, failures)
	var cruiser := load("res://resource/ship/battlecruiser_loadout.tres") as ShipLoadout
	if cruiser == null or cruiser.weapons.size() < 4:
		failures.append("battlecruiser_loadout missing 4 weapons")
		return failures
	_Assert.keep(not (cruiser.weapons[0].size != WeaponLoadout.Size.MEDIUM), "cruiser Q should be medium", failures)
	_Assert.keep(cruiser.weapons[1].damage_type == CombatDamage.Type.EXPLOSIVE, "cruiser W damage", failures)
	_Assert.keep(not (cruiser.weapons[2].size != WeaponLoadout.Size.MEDIUM), "cruiser E should be medium", failures)
	_Assert.keep(not (cruiser.weapons[3].size != WeaponLoadout.Size.HEAVY), "cruiser R should be heavy", failures)
	_Assert.keep(not (cruiser.weapons[3].damage_type != CombatDamage.Type.KINETIC), "cruiser R should stay kinetic projectile", failures)
	return failures


func _check_make_default_aligned() -> PackedStringArray:
	var failures: PackedStringArray = []
	var made := ShipLoadout.make_default()
	var tres := load("res://resource/ship/default_ship_loadout.tres") as ShipLoadout
	_Assert.keep(made.hp_max == 500, "make_default hp_max %s, expected 500" % made.hp_max, failures)
	_Assert.keep(is_equal_approx(made.shield_max, 160.0), "make_default shield_max %s, expected 160" % made.shield_max, failures)
	_Assert.keep(tres.hp_max == 3000, "default tres hp_max %s, expected 3000" % tres.hp_max, failures)
	_Assert.keep(is_equal_approx(tres.shield_max, 400.0), "default tres shield_max %s, expected 400" % tres.shield_max, failures)
	_Assert.keep(made.weapons.size() == tres.weapons.size(), "make_default weapon count %s != tres %s" % [made.weapons.size(), tres.weapons.size()], failures)
	for i in mini(made.weapons.size(), tres.weapons.size()):
		var copy := made.weapons[i]
		var source := tres.weapons[i]
		if copy == null or source == null:
			_Assert.keep(copy == source, "make_default weapon %s null mismatch" % i, failures)
			continue
		_Assert.keep(copy != source, "make_default weapon %s aliases the tres" % i, failures)
		_Assert.keep(copy.kind == source.kind and copy.damage == source.damage, "make_default weapon %s diverges from tres" % i, failures)
	_Assert.keep(not (made.weapons[3].damage_type != CombatDamage.Type.ENERGY), "make_default R should be ENERGY", failures)
	_Assert.keep(not (made.weapons[3].kind != WeaponLoadout.Kind.MELEE), "make_default R kind should be MELEE", failures)
	return failures
