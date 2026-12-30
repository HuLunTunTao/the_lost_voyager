class_name MeleeWeapon
extends Weapon

## 瞬时近战圈伤：半径随船体最大长度缩放。判定为与敌船体相交。
## Kind 是 MELEE（圈伤、不需对准）；伤害类型是 ENERGY，与光束同吃能量抗。

const PULSE_SCENE: PackedScene = preload("res://scene/vfx/melee_pulse.tscn")
const SHIP_GROUP := &"plane"
const HULL_RANGE_SCALE := 2.51
const _Roster := preload("res://scripts/ground/combat_roster.gd")

var display_name: String = "近战圈"
var damage: int = 90
var color: Color = Color(0.2, 1.0, 0.35, 1.0)


func configure_from_loadout(def: WeaponLoadout) -> void:
	super.configure_from_loadout(def)
	if def == null:
		return
	if def.damage > 0:
		damage = def.damage
	color = def.color


static func pulse_radius_for_ship(ship: Ship) -> float:
	if ship == null:
		return 0.0
	return ship.hull_max_length() * 0.5 * HULL_RANGE_SCALE


static func can_reach(attacker: Ship, target: Ship) -> bool:
	if attacker == null or target == null:
		return false
	var reach := pulse_radius_for_ship(attacker) + target.hull_radius()
	return attacker.global_position.distance_squared_to(target.global_position) <= reach * reach


func _do_fire(owner_ship: Node, _direction: Vector2, team_id: int) -> void:
	if _is_damage_authority():
		_hit_area(owner_ship, team_id)
	_broadcast_pulse()


func _hit_area(owner_ship: Node, team_id: int) -> void:
	if owner_ship == null or not owner_ship.is_inside_tree():
		return
	var started := _Probe.begin()
	var origin := (owner_ship as Node2D).global_position if owner_ship is Node2D else global_position
	var pulse_r := pulse_radius_for_ship(owner_ship as Ship) if owner_ship is Ship else 0.0
	var source := build_damage_source(owner_ship, &"melee", team_id, {"pulse_serial": _attack_serial})
	var roster = _Roster.from_node(owner_ship)
	if roster:
		roster.for_each_hostile_ship(origin, team_id, pulse_r + 128.0, func(other: Ship) -> void:
			if other == owner_ship:
				return
			if origin.distance_to(other.global_position) > pulse_r + other.hull_radius():
				return
			CombatDamage.apply_to(other, float(damage), damage_type, source)
		)
	else:
		for node in owner_ship.get_tree().get_nodes_in_group(SHIP_GROUP):
			if node == owner_ship or not is_instance_valid(node) or not (node is Ship):
				continue
			var other := node as Ship
			if other.is_dead or other.team_id == team_id:
				continue
			if origin.distance_to(other.global_position) > pulse_r + other.hull_radius():
				continue
			CombatDamage.apply_to(other, float(damage), damage_type, source)
	_Probe.end(&"MeleeWeapon.hit_area", started)


func _broadcast_pulse() -> void:
	if is_inside_tree() and multiplayer.multiplayer_peer != null:
		_play_pulse.rpc()
	else:
		_play_pulse()


@rpc("authority", "call_local", "reliable")
func _play_pulse() -> void:
	if BattleScope.is_muted(self):
		return
	var started := _Probe.begin()
	var host := _find_owner_ship()
	if host == null:
		host = self
	var pulse := PULSE_SCENE.instantiate() as Node2D
	host.add_child(pulse)
	pulse.position = Vector2.ZERO
	var radius := pulse_radius_for_ship(host as Ship) if host is Ship else 32.0
	if pulse.has_method("play"):
		pulse.play(radius, color)
	_Probe.end(&"MeleeWeapon.pulse_vfx", started)
