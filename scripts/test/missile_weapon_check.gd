extends "res://scripts/test/automated_check_tree.gd"

const _Assert := preload("res://scripts/test/check_assert.gd")
const CRUISER := preload("res://scene/entity/ship/battlecruiser_ship.tscn")
const FIGHTER := preload("res://scene/entity/ship/ship.tscn")

var _failures: PackedStringArray = []
var _ship: Ship
var _cmd := ShipCommand.new()


func _spawn(scene: PackedScene, point: Vector2, team: int) -> Ship:
	var ship := scene.instantiate() as Ship
	ship.team_id = team
	ship.position = point
	current_scene.add_child(ship)
	ship.set_process(false)
	ship.set_physics_process(false)
	return ship


func _press(seconds: float) -> void:
	_cmd.fire_slots[1] = true
	_cmd.fire_held[1] = true
	_ship._try_fire(_cmd, seconds)
	_cmd.fire_slots[1] = false
	_cmd.fire_held[1] = false
	_ship._try_fire(_cmd, 0.016)


func _initialize() -> void:
	var stage := Node2D.new()
	root.add_child(stage)
	current_scene = stage
	_ship = _spawn(CRUISER, Vector2.ZERO, 0)
	var target := _spawn(CRUISER, Vector2(300, 0), 1)
	var ally := _spawn(FIGHTER, Vector2(140, 0), 0)
	var hud := preload("res://scene/ui/hud/player_hud.tscn").instantiate() as ShipAmmoHud
	stage.add_child(hud)
	hud.subject = _ship
	var weapon := _ship.weapon_slots[1].weapon as MissileWeapon
	await physics_frame
	await physics_frame
	_ship.rotation_node.rotation = 0
	_press(0.2)
	_Assert.keep(not weapon.has_lock(), "friendly must block lock", _failures)
	ally.position = Vector2(300, 72)
	await physics_frame
	_press(0.2)
	_Assert.keep(weapon.lock_target == target and weapon.ammo == 18, "lock without firing", _failures)
	hud.refresh()
	_Assert.keep(hud.get_node("MissileLockMarker").visible and hud.slot_rows[1].state == WeaponSlotHud.State.LOCKED,
			"target marker or W status missing", _failures)
	target.position.x = 950
	_ship._try_fire(_cmd, 0.016)
	_Assert.keep(not weapon.has_lock(), "out-of-range lock", _failures)
	target.position.x = 300
	await physics_frame
	_press(0.2)
	_ship.rotation_node.rotation = PI
	_press(0.2)
	_Assert.keep(not weapon.has_lock() and weapon.ammo == 18, "hold to retarget", _failures)
	_ship.rotation_node.rotation = 0
	_press(0.2)
	_ship.set_weapons_armed(false)
	_Assert.keep(not weapon.has_lock(), "disarm must cancel lock", _failures)
	_ship.set_weapons_armed(true)
	_press(0.2)
	_press(0.04)
	var batch := stage.get_node_or_null("MissileBatch") as MissileSimulation
	_Assert.keep(batch != null and batch.get_live_count() == 6, "native volley missing", _failures)
	_Assert.keep(weapon.ammo == 17 and not weapon.can_fire and not weapon.has_lock(), "volley cost", _failures)
	if batch:
		hud.refresh()
		_Assert.keep(not hud.get_node("MissileLockMarker").visible and hud.slot_rows[1].shots == 17,
				"HUD after volley", _failures)
		hud.subject = null
		_press(0.2)
		_press(0.04)
		_Assert.keep(batch.get_live_count() == 6 and weapon.ammo == 17, "cooldown bypass", _failures)
		var health := target.hp + target.shield
		var friendly_health := ally.hp + ally.shield
		target.position.y += 60
		# 同一处的两艘无碰撞舰只受溅射，独立验证阵营过滤。
		var splash := _spawn(FIGHTER, Vector2(238, 48), 2)
		splash.collision_layer = 0
		ally.collision_layer = 0
		ally.position = splash.position
		var splash_health := splash.hp + splash.shield
		for i in 95:
			await physics_frame
		_Assert.keep(target.hp + target.shield < health, "moving target missed", _failures)
		_Assert.keep(not is_instance_valid(splash) or splash.hp + splash.shield < splash_health,
				"enemy splash damage missing", _failures)
		_Assert.keep(ally.hp + ally.shield == friendly_health, "friendly damage", _failures)
		weapon.can_fire = true
		weapon.lock_target = target
		_Assert.keep(weapon.try_fire(_ship, Vector2.RIGHT, 0), "second launch", _failures)
		target.queue_free()
		_ship.queue_free()
		for i in 220:
			await physics_frame
		_Assert.keep(batch.get_live_count() == 0 and batch.get_motion_stats(false).detonated == 12,
				"lost targets must expire exactly once", _failures)
	if _failures.is_empty():
		print("missile_weapon_check: OK")
	finish_check(0 if _failures.is_empty() else 1)
