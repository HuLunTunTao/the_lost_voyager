class_name ProjectileWeapon
extends Weapon

## 弹体武器。伤害类型通常是 KINETIC；规格由 WeaponLoadout.size 决定能否进槽。
## 只走 Ground 上的原生弹池。没有弹池时在扣弹前失败，不再实例化节点弹。

const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")

var display_name: String = "脉冲弹"
var damage: int = 30
var bullet_speed: int = 600
var color: Color = Color(0.35, 0.65, 1.0, 1.0)
var _pool = null


func configure_from_loadout(def: WeaponLoadout) -> void:
	super.configure_from_loadout(def)
	if def == null:
		return
	damage = def.damage
	bullet_speed = def.bullet_speed
	color = def.color


func try_fire(owner_ship: Node, direction: Vector2, team_id: int) -> bool:
	if not _has_pool():
		push_error("ProjectileWeapon: missing ProjectilePool before spending ammo")
		return false
	return super.try_fire(owner_ship, direction, team_id)


func _do_fire(owner_ship: Node, direction: Vector2, team_id: int) -> void:
	var started := _Probe.begin()
	if not _has_pool():
		push_error("ProjectileWeapon: missing ProjectilePool")
		_Probe.end(&"ProjectileWeapon.spawn", started)
		return
	var source := build_damage_source(owner_ship, &"projectile", team_id)
	_pool.spawn_kinetic(
		global_position,
		direction,
		team_id,
		damage,
		color,
		bullet_speed,
		int(damage_type),
		owner_ship,
		source
	)
	_Probe.end(&"ProjectileWeapon.spawn", started)


func _has_pool() -> bool:
	if _pool == null or not is_instance_valid(_pool):
		_pool = _Pool.from_node(self)
	return _pool != null and _pool.has_method("spawn_kinetic")
