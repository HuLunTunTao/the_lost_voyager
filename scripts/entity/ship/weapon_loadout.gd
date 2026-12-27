class_name WeaponLoadout
extends Resource

## 发射方式：实例化哪种子类、NPC 是否对准、距离怎么算。
## 不是伤害类型，也不是槽位规格。
enum Kind {
	PROJECTILE,
	LASER,
	MELEE,
	MISSILE,
}

## 槽位硬点规格。战机槽只吃轻/中；巡洋槽只吃中/重。
enum Size {
	LIGHT,
	MEDIUM,
	HEAVY,
	SUPER_HEAVY,
}

## 商店型号，遗产装备可为空。
@export var catalog_id: StringName
@export var kind: Kind = Kind.PROJECTILE
## 装甲按这个减免；近战圈伤也标 ENERGY，与光束同类。
@export var damage_type: CombatDamage.Type = CombatDamage.Type.KINETIC
@export var size: Size = Size.LIGHT
@export_enum("auto", "cannon", "heavy", "plasma", "melee") var shot_sound := "auto"
@export var weapon_scene: PackedScene
## 可选覆盖。空着则用 Weapon 子类自己的名字。
@export var display_name: String = ""
@export var max_ammo: int = 30
## 每发消耗。激光 W 用 10/100（10%）。
@export var ammo_cost: int = 1
## 战斗中也回；应小于 ammo_cost / cooldown，连射时净消耗。
@export var ammo_regen_per_sec: float = 0.4
## 弹体命中、激光每秒或近战脉冲的单次伤害。
@export var damage: int = 30
@export var cooldown: float = 0.5
## 弹体初速。
@export var bullet_speed: int = 600
@export var color: Color = Color(0.35, 0.65, 1.0, 1.0)
## AI 用：理想交战距离与最大有效距离。近战的 max_range 即脉冲半径。
@export var preferred_range: float = 450.0
@export var max_range: float = 900.0
