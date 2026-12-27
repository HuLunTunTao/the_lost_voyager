class_name Weapon
extends Node2D

const _Probe := preload("res://scripts/debug/perf_probe.gd")

var shot_sound := &"cannon"
var max_ammo: int = 30
var ammo: int = 30
var ammo_cost: int = 1
var ammo_regen_per_sec: float = 0.4
var cooldown: float = 0.5
var can_fire: bool = true
var cooldown_left: float = 0.0
var damage_type: CombatDamage.Type = CombatDamage.Type.KINETIC
var _ammo_regen_bank: float = 0.0
## Showcase isolate：关掉激光/近战圈伤，只留弹幕与导弹。默认关。
static var block_laser_and_melee: bool = false


func configure_from_loadout(def: WeaponLoadout) -> void:
	if def == null:
		return
	var named := def.display_name.strip_edges()
	if not named.is_empty():
		set("display_name", named)
	max_ammo = def.max_ammo
	ammo = def.max_ammo
	ammo_cost = maxi(1, def.ammo_cost)
	ammo_regen_per_sec = maxf(0.0, def.ammo_regen_per_sec)
	cooldown = def.cooldown
	damage_type = def.damage_type
	shot_sound = &"heavy" if def.size >= WeaponLoadout.Size.HEAVY else &"cannon"
	if damage_type == CombatDamage.Type.ENERGY:
		shot_sound = &"plasma"
	if def.kind == WeaponLoadout.Kind.MELEE:
		shot_sound = &"melee"
	if def.shot_sound != "auto":
		shot_sound = StringName(def.shot_sound)
	_ammo_regen_bank = 0.0
	_refresh_idle_process()


func _enter_tree() -> void:
	_refresh_idle_process()


## 恢复跨场景保存的弹药量，不重置冷却状态，也不超过上限。
func restore_ammo(value: int) -> void:
	if value < 0:
		return
	ammo = clampi(value, 0, max_ammo)
	_ammo_regen_bank = 0.0
	_refresh_idle_process()


func ammo_percent() -> int:
	if max_ammo <= 0:
		return 0
	if _owner_infinite_ammo():
		return 100
	return int(100.0 * float(ammo) / float(max_ammo))


func has_ammo_for_shot() -> bool:
	return ammo >= ammo_cost or _owner_infinite_ammo()


func try_fire(owner_ship: Node, direction: Vector2, team_id: int) -> bool:
	if block_laser_and_melee and (self is LaserWeapon or self is MeleeWeapon):
		return false
	if not can_fire or not has_ammo_for_shot():
		return false
	var started := _Probe.begin()
	if not _owner_infinite_ammo():
		ammo -= ammo_cost
	can_fire = false
	cooldown_left = cooldown
	_refresh_idle_process()
	_do_fire(owner_ship, direction, team_id)
	if is_inside_tree() and not (self is LaserWeapon or self is MissileWeapon):
		JetAudio.event(shot_sound, global_position, owner_ship is Ship and owner_ship.use_player_pilot)
	_Probe.bump(&"weapon.fire")
	_Probe.end(&"Weapon.fire", started)
	return true


func _do_fire(_owner_ship: Node, _direction: Vector2, _team_id: int) -> void:
	push_error("not implemented")


func _process(delta: float) -> void:
	if CombatReplay.uses_fixed_tick:
		_refresh_idle_process()
		return
	_tick_supply(delta)


func _physics_process(delta: float) -> void:
	if CombatReplay.uses_fixed_tick:
		_tick_supply(delta)
	else:
		_refresh_idle_process()


func _tick_supply(delta: float) -> void:
	_tick_ammo_regen(delta)
	if not can_fire:
		cooldown_left -= delta
		if cooldown_left > 0.0:
			return # 冷却未结束时保持当前调度。
		can_fire = true
		cooldown_left = 0.0
	_refresh_idle_process()


func _refresh_idle_process() -> void:
	var need := (not can_fire) or (ammo < max_ammo and ammo_regen_per_sec > 0.0)
	set_process(need and not CombatReplay.uses_fixed_tick)
	set_physics_process((need and CombatReplay.uses_fixed_tick) or _needs_physics_effect())


func _needs_physics_effect() -> bool:
	return false


func _tick_ammo_regen(delta: float) -> void:
	if ammo_regen_per_sec <= 0.0 or ammo >= max_ammo:
		_ammo_regen_bank = 0.0
		return
	_ammo_regen_bank += ammo_regen_per_sec * delta
	var gained := int(_ammo_regen_bank)
	if gained <= 0:
		return
	_ammo_regen_bank -= float(gained)
	ammo = mini(max_ammo, ammo + gained)
	if ammo >= max_ammo:
		_ammo_regen_bank = 0.0


func _find_owner_ship() -> Node:
	var node: Node = self
	while node:
		if node is Ship:
			return node
		# 炮台也是武器主人，但不能在这里 `is StationTurret`，会和配装资源互相 preload。
		if node.has_method("host_body") and node.has_method("facing_direction"):
			return node
		node = node.get_parent()
	return null


func _owner_infinite_ammo() -> bool:
	var owner := _find_owner_ship()
	if owner is Ship:
		return (owner as Ship).infinite_ammo
	if owner is StationTurret:
		return (owner as StationTurret).infinite_ammo
	return false


func _is_damage_authority() -> bool:
	if not is_inside_tree():
		return true
	if multiplayer.multiplayer_peer == null:
		return true
	return is_multiplayer_authority()
