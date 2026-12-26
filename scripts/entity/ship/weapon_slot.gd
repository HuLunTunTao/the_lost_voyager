class_name WeaponSlot
extends Node2D

const _Probe := preload("res://scripts/debug/perf_probe.gd")

## 这个硬点能装的规格。不匹配则拒装，避免巡洋重炮塞进战机槽却无声失败。
@export var accepted_sizes: Array[WeaponLoadout.Size] = [
	WeaponLoadout.Size.LIGHT,
	WeaponLoadout.Size.MEDIUM,
]

signal weapon_changed

var weapon: Weapon:
	set(value):
		if weapon != value:
			weapon = value
			weapon_changed.emit()

var max_ammo: int:
	get:
		return weapon.max_ammo if is_instance_valid(weapon) else 0

@export var ammo: int:
	get:
		return weapon.ammo if is_instance_valid(weapon) else 0
	set(value):
		if is_instance_valid(weapon):
			weapon.ammo = value


func can_accept(def: WeaponLoadout) -> bool:
	if def == null:
		return false
	return accepted_sizes.has(def.size)


func clear_weapon() -> void:
	if is_instance_valid(weapon):
		if weapon.get_parent() == self:
			remove_child(weapon)
		weapon.queue_free()
	weapon = null


func apply_definition(def: WeaponLoadout) -> void:
	if def == null:
		clear_weapon()
		return
	if not can_accept(def):
		push_error("WeaponSlot %s rejects size %s" % [name, def.size])
		return
	_ensure_weapon(def)
	weapon.configure_from_loadout(def)


func ammo_percent() -> int:
	if not is_instance_valid(weapon):
		return 0
	return weapon.ammo_percent()


func try_fire(direction: Vector2, team_id: int) -> bool:
	if not is_instance_valid(weapon) or not weapon.can_fire:
		return false
	var started := _Probe.begin()
	var fired := weapon.try_fire(_find_owner_ship(), direction, team_id)
	_Probe.end(&"WeaponSlot.try_fire", started)
	return fired


func _ensure_weapon(def: WeaponLoadout) -> void:
	if not is_instance_valid(weapon):
		weapon = _find_weapon_child()
	if is_instance_valid(weapon) and _matches_kind(weapon, def):
		return
	if is_instance_valid(weapon):
		clear_weapon()
	weapon = _instantiate_weapon(def)
	weapon.name = "Weapon"
	add_child(weapon)


func _matches_kind(existing: Weapon, def: WeaponLoadout) -> bool:
	match def.kind:
		WeaponLoadout.Kind.LASER:
			return existing is LaserWeapon
		WeaponLoadout.Kind.MISSILE:
			return existing is MissileWeapon
		WeaponLoadout.Kind.MELEE:
			return existing is MeleeWeapon
		_:
			return existing is ProjectileWeapon


func _find_weapon_child() -> Weapon:
	for child in get_children():
		if child is Weapon:
			return child
	return null


func _instantiate_weapon(def: WeaponLoadout) -> Weapon:
	if def.weapon_scene != null:
		var node := def.weapon_scene.instantiate()
		if node is Weapon:
			return node
		push_error("WeaponLoadout.weapon_scene is not a Weapon")
		if is_instance_valid(node):
			node.free()
	match def.kind:
		WeaponLoadout.Kind.LASER:
			return LaserWeapon.new()
		WeaponLoadout.Kind.MISSILE:
			return MissileWeapon.new()
		WeaponLoadout.Kind.MELEE:
			return MeleeWeapon.new()
		_:
			return ProjectileWeapon.new()


func _find_owner_ship() -> Node:
	var node: Node = self
	while node:
		if node is Ship:
			return node
		if node.has_method("host_body") and node.has_method("facing_direction"):
			return node
		node = node.get_parent()
	return null
