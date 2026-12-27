class_name ShipLoadout
extends Resource

@export_range(0.5, 1.5) var engine_pitch: float = 1.0

## 跃迁引擎航程。正整数代表最多跳数，-1 表示无限航程。
@export var jump_range_hops: int = 1

## 船体属性来源。工厂保留自己的 HP 和盾；四槽武器从默认资源复制，不在代码里再写一套。
@export var hp_max: int = 500
@export var shield_max: float = 160.0
@export var shield_regen_delay: float = 3.0
@export var shield_regen_per_sec: float = 80.0
## 推进器热容量。
@export_range(1.0, 100000.0) var heat_capacity: float = 100.0
## 满推每秒增加的热量。
@export_range(0.1, 1000.0, 0.1) var heat_per_second: float = 10.0
## 停推时每秒散去的热量。
@export_range(0.1, 1000.0, 0.1) var cooling_per_second: float = 20.0
## 过热时保留的推进加速度比例。
@export_range(0.1, 1.0, 0.05) var overheated_thrust_ratio: float = 0.6
@export var propulsion_acceleration: float = 100.0
## 制动加速度相对主推进的倍率，随航速从此值的 50% 增至 100%。
@export_range(1.0, 8.0, 0.1) var brake_multiplier: float = 3.0
## 达到最大制动力的速度（像素/秒）。
@export_range(1.0, 1000.0, 1.0) var full_brake_speed: float = 200.0
## 停稳后持续按住反向喷气时的推进倍率。
@export_range(0.0, 1.0, 0.05) var reverse_multiplier: float = 0.65
@export var rotation_speed: float = 10.0
@export var zeta: float = 25.0
## 0..1。默认全 0，手感与无装甲时一致；测试里再单独赋值。
@export var kinetic_resist: float = 0.0
@export var energy_resist: float = 0.0
@export var explosive_resist: float = 0.0
@export var weapons: Array[WeaponLoadout] = []


func resist_for(damage_type: CombatDamage.Type) -> float:
	match damage_type:
		CombatDamage.Type.KINETIC:
			return kinetic_resist
		CombatDamage.Type.ENERGY:
			return energy_resist
		CombatDamage.Type.EXPLOSIVE:
			return explosive_resist
		_:
			return 0.0


static func make_default() -> ShipLoadout:
	var loadout := ShipLoadout.new()
	loadout.hp_max = 500
	loadout.shield_max = 160.0
	loadout.shield_regen_delay = 3.0
	loadout.shield_regen_per_sec = 80.0
	loadout.propulsion_acceleration = 100.0
	loadout.rotation_speed = 10.0
	loadout.zeta = 25.0
	# load() 而不是 preload：默认资源的脚本就是本类，互相 preload 会在冷导入时成环。
	var source := load("res://resource/ship/default_ship_loadout.tres") as ShipLoadout
	if source == null:
		push_error("ShipLoadout.make_default: missing default_ship_loadout.tres")
		return loadout
	var copied: Array[WeaponLoadout] = []
	for weapon in source.weapons:
		if weapon == null:
			copied.append(null)
		else:
			copied.append(weapon.duplicate(true) as WeaponLoadout)
	loadout.weapons = copied
	return loadout
