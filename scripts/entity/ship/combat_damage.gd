class_name CombatDamage
extends RefCounted

const _Probe := preload("res://scripts/debug/perf_probe.gd")

## 伤害结算：只问「什么类型、减多少」。
## 发射方式（弹体 / 光束 / 圈伤）在 WeaponLoadout.Kind，不在这里。

enum Type {
	UNTYPED, ## 黑洞、危险区等环境伤，不吃装甲
	KINETIC,
	ENERGY,
	EXPLOSIVE, ## 导弹/鱼雷爆炸圈伤；点防拦截尚未做。
}


## 实伤 = round(raw * (1 - resist))；resist 钳在 0..1。UNTYPED 或无配装则原值。
static func mitigated(raw: float, damage_type: Type, loadout: ShipLoadout) -> int:
	var resist := 0.0
	if damage_type != Type.UNTYPED and loadout != null:
		resist = loadout.resist_for(damage_type)
	resist = clampf(resist, 0.0, 1.0)
	return maxi(0, int(round(raw * (1.0 - resist))))


## Combatant 走带类型的 hit 并携带可选受击来源；陨石等遗产仍是单参数 hit。
static func apply_to(collider: Object, raw: float, damage_type: Type, source: Variant = null) -> void:
	if collider == null or not collider.has_method("hit"):
		return
	if not BattleScope.damage_allowed(collider, source):
		return
	var started := _Probe.begin()
	if collider is Combatant:
		if source != null:
			BattleScope.push_damage_source(source)
		(collider as Combatant).hit(raw, damage_type)
		if source != null:
			BattleScope.pop_damage_source()
	else:
		collider.hit(raw)
	_Probe.end(&"CombatDamage.apply", started)
