class_name RpgShipLoadouts
extends RefCounted

## 防务/海盗/政府守军的明确初始舰型装配目录。
## 舰船记录只持久保存 loadout_id（见 RpgDefense.ships[*].loadout_id）；真正 ShipLoadout 在物化时按目录重建，
## 避免不同舰种都落到 ShipLoadout.make_default，也避免武器/弹药状态成为第二份持久配置。

const PATROL := &"defense_patrol"
const FIGHTER := &"defense_fighter"
const UNARMED := &"defense_unarmed"
const MISSILE_ID := &"defense_light_missile"
const CONFIG_IDS := [PATROL, FIGHTER, UNARMED]
const MERCHANT_CLASSES := [&"merchant", &"freighter", &"convoy", &"hauler", &"transport"]
const WEAPON_IDS := {
	PATROL: [&"rapid_gun", &"overclock_laser", &"ap_cannon", &"arc_ring"],
	FIGHTER: [&"rapid_gun", MISSILE_ID, &"ap_cannon", &"arc_ring"],
	UNARMED: [&"", &"", &"", &""],
}

static var _templates: Dictionary = {}
static var _templates_ready := false


static func _ensure_templates() -> void:
	if _templates_ready:
		return
	_templates_ready = true
	_templates.clear()
	for row: Variant in RpgCatalog.build_weapon_shop():
		if row is Dictionary:
			var id := StringName(String((row as Dictionary).get("id", &"")))
			var def: Variant = (row as Dictionary).get("loadout", null)
			if not id.is_empty() and def is WeaponLoadout:
				_templates[id] = (def as WeaponLoadout).duplicate(true) as WeaponLoadout
	if not _templates.has(MISSILE_ID):
		var missile := WeaponLoadout.new()
		missile.kind = WeaponLoadout.Kind.MISSILE
		missile.damage_type = CombatDamage.Type.EXPLOSIVE
		missile.size = WeaponLoadout.Size.LIGHT
		missile.display_name = "轻型制导导弹"
		missile.max_ammo = 18
		missile.ammo_cost = 1
		missile.ammo_regen_per_sec = 0.15
		missile.damage = 40
		missile.cooldown = 2.2
		missile.bullet_speed = 320
		missile.color = Color(0.55, 0.45, 1.0, 1.0)
		missile.preferred_range = 380.0
		missile.max_range = 850.0
		_templates[MISSILE_ID] = missile


static func is_valid_id(loadout_id: Variant) -> bool:
	return CONFIG_IDS.has(StringName(String(loadout_id)))


static func default_id_for(org_kind: Variant, ship_class: Variant) -> StringName:
	var kind := StringName(String(org_kind))
	var cls := StringName(String(ship_class))
	if MERCHANT_CLASSES.has(cls):
		return UNARMED
	if kind == &"pirate" or kind == &"criminal":
		return FIGHTER
	if cls == &"fighter":
		return FIGHTER
	return PATROL


## 旧记录/缺省绑定归一化：显式合法 loadout_id 原样保留；否则按组织类型与舰种给出明确初始配置。
static func normalize_id(raw: Variant, org_kind: Variant = &"", ship_class: Variant = &"") -> StringName:
	var id := StringName(String(raw))
	if CONFIG_IDS.has(id):
		return id
	return default_id_for(org_kind, ship_class)


static func build(loadout_id: Variant) -> ShipLoadout:
	_ensure_templates()
	var id := normalize_id(loadout_id, &"", &"")
	var loadout := ShipLoadout.make_default()
	var ids: Array = WEAPON_IDS.get(id, WEAPON_IDS[PATROL])
	var defs: Array[WeaponLoadout] = []
	for raw_id: Variant in ids:
		var wid := StringName(String(raw_id))
		if wid.is_empty() or not _templates.has(wid):
			defs.append(null)
		else:
			defs.append((_templates[wid] as WeaponLoadout).duplicate(true) as WeaponLoadout)
	loadout.weapons = defs
	return loadout


## 原生 L3 接触预测使用：该配置实际可开火武器的最大有效距离（近战/无武装为 0）。
static func weapon_reach(loadout_id: Variant) -> float:
	var loadout := build(loadout_id)
	var reach := 0.0
	for raw_def: Variant in loadout.weapons:
		var def := raw_def as WeaponLoadout
		if def != null:
			reach = maxf(reach, def.max_range)
	return reach


## 只读装配摘要（供快照/测试/联机呈现）；不包含运行时弹药/冷却。
static func describe(loadout_id: Variant) -> Dictionary:
	var id := normalize_id(loadout_id, &"", &"")
	var loadout := build(id)
	var rows: Array[Dictionary] = []
	for i in range(loadout.weapons.size()):
		var def := loadout.weapons[i] as WeaponLoadout
		if def == null:
			rows.append({"slot": i, "present": false})
			continue
		rows.append({
			"slot": i, "present": true, "catalog_id": def.catalog_id, "display_name": def.display_name,
			"kind": int(def.kind), "kind_name": _kind_name(def.kind), "size": int(def.size),
			"damage_type": int(def.damage_type), "damage": def.damage, "max_ammo": def.max_ammo,
			"ammo_cost": def.ammo_cost, "ammo_regen_per_sec": def.ammo_regen_per_sec,
			"cooldown": def.cooldown, "max_range": def.max_range, "preferred_range": def.preferred_range,
		})
	return {"id": id, "weapon_reach": weapon_reach(id), "weapons": rows}


static func _kind_name(kind: int) -> String:
	match kind:
		WeaponLoadout.Kind.PROJECTILE:
			return "projectile"
		WeaponLoadout.Kind.LASER:
			return "laser"
		WeaponLoadout.Kind.MELEE:
			return "melee"
		WeaponLoadout.Kind.MISSILE:
			return "missile"
	return "unknown"
