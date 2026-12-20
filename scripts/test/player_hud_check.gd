extends "res://scripts/test/automated_check_tree.gd"

## Headless：弹药/热量条、武器名、槽位提示、CD/空仓两种不可用。

const _Assert := preload("res://scripts/test/check_assert.gd")

var _failures: PackedStringArray = []
var _ship: Ship
var _hud: ShipAmmoHud


func _initialize() -> void:
	_failures.append_array(_check_display_names())
	_failures.append_array(_check_slot_prompts())
	var hud_scene := load("res://scene/ui/hud/player_hud.tscn") as PackedScene
	var ship_scene := load("res://scene/entity/ship/ship.tscn") as PackedScene
	if hud_scene == null or ship_scene == null:
		_failures.append("missing hud or ship scene")
		_finish()
		return
	_ship = ship_scene.instantiate() as Ship
	_hud = hud_scene.instantiate() as ShipAmmoHud
	root.add_child(_ship)
	root.add_child(_hud)
	process_frame.connect(_after_ready, CONNECT_ONE_SHOT)


func _check_display_names() -> PackedStringArray:
	var failures: PackedStringArray = []
	var made := ShipLoadout.make_default()
	var expected: PackedStringArray = ["脉冲弹", "聚焦激光", "脉冲弹", "近战圈"]
	if made.weapons.size() < 4:
		failures.append("make_default missing weapons")
		return failures
	for i in 4:
		var def: WeaponLoadout = made.weapons[i]
		if not ("display_name" in def) or String(def.display_name).is_empty():
			failures.append("weapon %d missing display_name" % i)
		elif def.display_name != expected[i]:
			failures.append("weapon %d name '%s', expected '%s'" % [i, def.display_name, expected[i]])
	var laser := LaserWeapon.new()
	_Assert.keep(not (laser.display_name != "聚焦激光"), "LaserWeapon default name '%s', expected 聚焦激光" % laser.display_name, failures)
	var unnamed := WeaponLoadout.new()
	unnamed.kind = WeaponLoadout.Kind.LASER
	laser.configure_from_loadout(unnamed)
	_Assert.keep(not (laser.display_name != "聚焦激光"), "empty loadout should keep weapon name, got '%s'" % laser.display_name, failures)
	var renamed := WeaponLoadout.new()
	renamed.display_name = "重型远程弹"
	var shot := ProjectileWeapon.new()
	shot.configure_from_loadout(renamed)
	_Assert.keep(not (shot.display_name != "重型远程弹"), "loadout override should rename, got '%s'" % shot.display_name, failures)
	laser.free()
	shot.free()
	return failures


func _check_slot_prompts() -> PackedStringArray:
	var failures: PackedStringArray = []
	InputPrompt.last_device = InputPrompt.Device.KEYBOARD
	_Assert.keep(not (InputPrompt.slot_label(0) != "Q"), "keyboard slot 0 is '%s', expected Q" % InputPrompt.slot_label(0), failures)
	_Assert.keep(not (InputPrompt.slot_label(1) != "W"), "keyboard slot 1 is '%s', expected W" % InputPrompt.slot_label(1), failures)
	InputPrompt.last_device = InputPrompt.Device.JOY
	var joy_expected: PackedStringArray = ["X", "Y", "A", "B"]
	for i in 4:
		var got := InputPrompt.slot_label(i)
		_Assert.keep(not (got != joy_expected[i]), "joy slot %d is '%s', expected %s" % [i, got, joy_expected[i]], failures)
	return failures


func _after_ready() -> void:
	_failures.append_array(_check_hud_states())
	_finish()


func _finish() -> void:
	if _failures.is_empty():
		print("player_hud_check: OK")
		finish_check(0)
	else:
		for line in _failures:
			push_error("player_hud_check: " + line)
		finish_check(1)


func _check_hud_states() -> PackedStringArray:
	var failures: PackedStringArray = []
	InputPrompt.last_device = InputPrompt.Device.KEYBOARD
	if _hud == null or _ship == null:
		failures.append("hud or ship missing")
		return failures
	_hud.subject = _ship
	if _ship.weapon_slots.size() < 1 or _ship.weapon_slots[0].weapon == null:
		failures.append("ship weapons not ready")
		return failures
	if _hud.slot_rows.size() < 4:
		failures.append("expected 4 slot rows")
		return failures
	var q: Weapon = _ship.weapon_slots[0].weapon
	_hud.refresh()
	var row0: WeaponSlotHud = _hud.slot_rows[0]
	_Assert.keep(not (row0.weapon_name != "脉冲弹"), "HUD Q name '%s', expected 脉冲弹" % row0.weapon_name, failures)
	_Assert.keep(not (row0.shots != 40), "HUD Q shots %s, expected 40" % row0.shots, failures)
	_Assert.keep(not (row0.state != WeaponSlotHud.State.READY), "full Q should be READY", failures)
	_Assert.keep(not (row0.prompt_text != "Q"), "HUD prompt '%s', expected Q" % row0.prompt_text, failures)
	var ready_h := row0.get_combined_minimum_size().y
	q.can_fire = false
	q.cooldown_left = 0.4
	_hud.refresh()
	_Assert.keep(not (row0.state != WeaponSlotHud.State.COOLDOWN), "cooling Q should be COOLDOWN", failures)
	_Assert.keep(not (absf(row0.get_combined_minimum_size().y - ready_h) > 0.5), "cooldown changed slot height %s -> %s" % [ready_h, row0.get_combined_minimum_size().y], failures)
	q.can_fire = true
	q.ammo = 0
	_hud.refresh()
	_Assert.keep(not (row0.state != WeaponSlotHud.State.DRY), "empty Q should be DRY", failures)
	_Assert.keep(not (row0.shots != 0), "empty Q shots should be 0", failures)
	_Assert.keep(not (absf(row0.get_combined_minimum_size().y - ready_h) > 0.5), "dry changed slot height %s -> %s" % [ready_h, row0.get_combined_minimum_size().y], failures)
	_ship.cooling_remaining = 75.0
	_hud.refresh()
	if _hud.heat_row == null:
		failures.append("missing heat_row")
	elif absf(_hud.heat_row.ratio - 0.25) > 0.01:
		failures.append("heat ratio %s, expected 0.25" % _hud.heat_row.ratio)
	_ship._tick_heat(12.0, 1.0)
	_hud.refresh()
	_Assert.keep(_hud.heat_row.get_node("Top/Name").text.contains("过热"), "未显示过热提示", failures)
	_ship._tick_heat(5.0, 0.0)
	_hud.refresh()
	_Assert.keep(_hud.heat_row.get_node("Top/Name").text == "推进器热量", "冷却后提示未清除", failures)
	if _hud.vitality == null:
		failures.append("missing vitality HUD")
	else:
		_hud.refresh()
		_Assert.keep(not (absf(_hud.vitality.hp_ratio - 1.0) > 0.01), "full ship hp_ratio %s, expected 1" % _hud.vitality.hp_ratio, failures)
		_Assert.keep(not (_ship.shield_max > 0.0 and absf(_hud.vitality.shield_ratio - 1.0) > 0.01), "full ship shield_ratio %s, expected 1" % _hud.vitality.shield_ratio, failures)
	_ship.free()
	_ship = null
	_hud.refresh()
	if _hud.vitality == null:
		failures.append("vitality HUD vanished after ship free")
	elif absf(_hud.vitality.hp_ratio) > 0.01:
		failures.append("freed ship should zero vitality, got %s" % _hud.vitality.hp_ratio)
	return failures
