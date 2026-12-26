class_name RpgCatalog
extends RefCounted

## 静态内容目录（重力井、大宗商品、武器商店、舰体目录、僚机与首版任务）。
## 全部按调用构造新鲜副本，避免在静态变量上持有 Resource 引发退出泄漏。

const SHIP_FIGHTER_SCENE_PATH := "res://scene/entity/ship/ship.tscn"
const SHIP_CRUISER_SCENE_PATH := "res://scene/entity/ship/battlecruiser_ship.tscn"
const LASER_WEAPON_SCENE_PATH := "res://scene/entity/ship/laser_weapon.tscn"
const MELEE_WEAPON_SCENE_PATH := "res://scene/entity/ship/melee_weapon.tscn"
const FIGHTER_FRAMES_PATH := "res://resource/sprite/ship/small/ship_20.tres"
const CRUISER_FRAMES_PATH := "res://resource/sprite/ship/klaed/battlecruiser_hull_frames.tres"
const STATION_GIRL_SHEET_PATH := "res://resource/sprite/rpg/station_girl_glasses_sheet.png"


static func build_commodities() -> Dictionary:
	var items := {}
	for path: String in ["res://resource/rpg/commodities/red_iron_ore.tres", "res://resource/rpg/commodities/fusion_cell.tres", "res://resource/rpg/commodities/compute_chip.tres", "res://resource/rpg/commodities/synth_milk_tea.tres", "res://resource/rpg/commodities/freight_component.tres","res://resource/rpg/commodities/fusion_feedstock.tres","res://resource/rpg/commodities/recovered_substrate.tres","res://resource/rpg/commodities/culture_base.tres"]:
		var item := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as CommodityDef
		items[item.id] = item
	return items


const WORLD_CATALOG := "res://resource/rpg/knowledge/world_catalog.json"


static func _world_rows() -> Array:
	var rows: Variant = JSON.parse_string(FileAccess.get_file_as_string(WORLD_CATALOG))
	if not rows is Dictionary or rows.get("schema",0) != 2 or not rows.get("wells") is Array:
		push_error("世界索引缺失或损坏，请重建: "+WORLD_CATALOG)
		return []
	return rows.wells


static func scene_path_for(well_id: StringName) -> String:
	for row: Dictionary in _world_rows():
		if StringName(row.get("well_id","")) == well_id:
			# A known official row without a scene must not be treated as a fixture.
			return String(row.get("scene_path","")) if not String(row.get("scene_path","")).is_empty() else "res://scene/world/wells/__missing__.tscn"
	return ""


static func build_gravity_wells() -> Dictionary:
	var wells := {}
	for row: Dictionary in _world_rows():
		var path := String(row.get("definition_path",""))
		var expected := StringName(row.get("well_id",""))
		if path.is_empty() or expected.is_empty():
			push_error("世界索引条目缺少定义或井 ID")
			continue
		var well := ResourceLoader.load(path, "Resource", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as GravityWellDef
		if not well or well.well_id != expected:
			push_error("重力井定义不匹配: "+path)
			continue
		wells[well.well_id] = well
	return wells

static func _catalog_station(wells: Dictionary, id: StringName) -> WellStationDef:
	for well: GravityWellDef in wells.values():
		for station in well.stations:
			if station.station_id == id: return station
	return null


# 每站按同一商品顺序指定开局库存，后续供需由 EconomySimulation 按周期结算。
const STOCK_ORDER := [&"red_iron_ore", &"fusion_cell", &"compute_chip", &"synth_milk_tea"]
const OPENING_STOCK := {
	&"mirror_center": [14, 5, 27, 13],
	&"silver_ring": [0, 0, 14, 14],
	&"silent_eye": [14, 10, 5, 11],
	&"summer_port": [15, 11, 8, 24],
	&"green_ear": [13, 4, 9, 28],
	&"sunny_river": [12, 10, 11, 4],
	&"shepherd": [8, 28, 10, 12],
	&"ember_fort": [5, 5, 5, 10],
	&"ash_yard": [0, 9, 14, 11],
	&"pier_seven": [12, 21, 22, 6],
}


static func build_markets(commodities: Dictionary, wells: Dictionary) -> Dictionary:
	var markets: Dictionary = {}

	var qiming_m := StationMarketState.new()
	qiming_m.station_id = &"qiming_station"
	var qiming_m_station := _catalog_station(wells,qiming_m.station_id)
	if qiming_m_station:
		qiming_m.station_name = qiming_m_station.display_name
		qiming_m.company_id = qiming_m_station.company_id
	qiming_m.configure_entry(&"red_iron_ore", commodities[&"red_iron_ore"].base_price, 6, 18, 1.15)
	qiming_m.configure_entry(&"fusion_cell", commodities[&"fusion_cell"].base_price, 5, 16, 1.18)
	qiming_m.configure_entry(&"compute_chip", commodities[&"compute_chip"].base_price, 26, 14, 0.85)
	qiming_m.configure_entry(&"synth_milk_tea", commodities[&"synth_milk_tea"].base_price, 22, 14, 0.88)
	if qiming_m_station: markets[qiming_m.station_id] = qiming_m

	var iron_m := StationMarketState.new()
	iron_m.station_id = &"red_iron_station"
	var iron_m_station := _catalog_station(wells,iron_m.station_id)
	if iron_m_station:
		iron_m.station_name = iron_m_station.display_name
		iron_m.company_id = iron_m_station.company_id
	iron_m.configure_entry(&"red_iron_ore", commodities[&"red_iron_ore"].base_price, 24, 14, 0.86)
	iron_m.configure_entry(&"fusion_cell", commodities[&"fusion_cell"].base_price, 22, 14, 0.88)
	iron_m.configure_entry(&"compute_chip", commodities[&"compute_chip"].base_price, 5, 16, 1.18)
	iron_m.configure_entry(&"synth_milk_tea", commodities[&"synth_milk_tea"].base_price, 9, 14, 1.05)
	if iron_m_station: markets[iron_m.station_id] = iron_m

	var rim_m := StationMarketState.new()
	rim_m.station_id = &"shattered_outpost"
	var rim_m_station := _catalog_station(wells,rim_m.station_id)
	if rim_m_station:
		rim_m.station_name = rim_m_station.display_name
		rim_m.company_id = rim_m_station.company_id
	rim_m.configure_entry(&"red_iron_ore", commodities[&"red_iron_ore"].base_price, 12, 14, 1.0)
	rim_m.configure_entry(&"fusion_cell", commodities[&"fusion_cell"].base_price, 10, 14, 1.05)
	rim_m.configure_entry(&"compute_chip", commodities[&"compute_chip"].base_price, 7, 16, 1.12)
	rim_m.configure_entry(&"synth_milk_tea", commodities[&"synth_milk_tea"].base_price, 3, 16, 1.28)
	if rim_m_station: markets[rim_m.station_id] = rim_m

	for id: StringName in [&"tide_port", &"forge_station"]:
		var station := _catalog_station(wells, id)
		if not station:
			continue
		var market := StationMarketState.new()
		market.station_id = id
		market.station_name = station.display_name
		market.company_id = station.company_id
		var cold_storage := id == &"tide_port"
		market.configure_entry(&"red_iron_ore", commodities[&"red_iron_ore"].base_price, 14 if cold_storage else 7, 16)
		market.configure_entry(&"fusion_cell", commodities[&"fusion_cell"].base_price, 8 if cold_storage else 21, 16)
		market.configure_entry(&"compute_chip", commodities[&"compute_chip"].base_price, 15 if cold_storage else 10, 14)
		market.configure_entry(&"synth_milk_tea", commodities[&"synth_milk_tea"].base_price, 21 if cold_storage else 8, 14)
		markets[id] = market
	for id: StringName in OPENING_STOCK:
		var station := _catalog_station(wells, id)
		if not station:
			continue
		var market := StationMarketState.new()
		market.station_id = id
		market.station_name = station.display_name
		market.company_id = station.company_id
		for i in STOCK_ORDER.size():
			var commodity: StringName = STOCK_ORDER[i]
			market.configure_entry(commodity, commodities[commodity].base_price, OPENING_STOCK[id][i], 16)
		markets[id] = market
	return markets


static func build_ship_catalog() -> Dictionary:
	return {
		&"starter_fighter": {
			"id": &"starter_fighter",
			"name": "二手苍隼战机",
			"scene_path": SHIP_FIGHTER_SCENE_PATH,
			"frames_path": FIGHTER_FRAMES_PATH,
			"price": 0,
			"cargo_capacity": 20,
			"accepted_sizes": [WeaponLoadout.Size.LIGHT, WeaponLoadout.Size.MEDIUM],
			"summary": "大厂 N+1 赔偿金购入的轻型战机。四槽接受轻/中型武器，灵活好上手。",
		},
		&"battlecruiser": {
			"id": &"battlecruiser",
			"name": "星穹战列巡洋舰",
			"scene_path": SHIP_CRUISER_SCENE_PATH,
			"frames_path": CRUISER_FRAMES_PATH,
			"price": 3200,
			"cargo_capacity": 45,
			"accepted_sizes": [WeaponLoadout.Size.MEDIUM, WeaponLoadout.Size.HEAVY],
			"summary": "重装火力平台与大货舱。四槽接受中/重型武器，可挂载重型轨道炮。",
		},
	}


static func make_initial_loadout(ship_id: StringName) -> ShipLoadout:
	if ship_id == &"battlecruiser":
		var cruiser_disk := load("res://resource/ship/battlecruiser_loadout.tres") as ShipLoadout
		if cruiser_disk != null:
			var copied := cruiser_disk.duplicate(true) as ShipLoadout
			copied.hp_max = 1800
			copied.shield_max = 260.0
			return copied
	var fighter := ShipLoadout.make_default()
	fighter.hp_max = 800
	fighter.shield_max = 180.0
	return fighter


static func build_weapon_shop() -> Array[Dictionary]:
	var laser_scene := load(LASER_WEAPON_SCENE_PATH) as PackedScene
	var melee_scene := load(MELEE_WEAPON_SCENE_PATH) as PackedScene

	var rapid_gun := WeaponLoadout.new()
	rapid_gun.kind = WeaponLoadout.Kind.PROJECTILE
	rapid_gun.damage_type = CombatDamage.Type.KINETIC
	rapid_gun.size = WeaponLoadout.Size.LIGHT
	rapid_gun.display_name = "轻型速射机炮"
	rapid_gun.max_ammo = 60
	rapid_gun.ammo_cost = 1
	rapid_gun.ammo_regen_per_sec = 2.4
	rapid_gun.damage = 28
	rapid_gun.cooldown = 0.18
	rapid_gun.bullet_speed = 760
	rapid_gun.color = Color(0.45, 0.92, 1.0, 1.0)

	var ap_cannon := WeaponLoadout.new()
	ap_cannon.kind = WeaponLoadout.Kind.PROJECTILE
	ap_cannon.damage_type = CombatDamage.Type.KINETIC
	ap_cannon.size = WeaponLoadout.Size.LIGHT
	ap_cannon.display_name = "轻型穿甲重弹"
	ap_cannon.max_ammo = 36
	ap_cannon.ammo_cost = 1
	ap_cannon.ammo_regen_per_sec = 1.2
	ap_cannon.damage = 58
	ap_cannon.cooldown = 0.42
	ap_cannon.bullet_speed = 820
	ap_cannon.color = Color(1.0, 0.72, 0.25, 1.0)

	var overclock_laser := WeaponLoadout.new()
	overclock_laser.kind = WeaponLoadout.Kind.LASER
	overclock_laser.damage_type = CombatDamage.Type.ENERGY
	overclock_laser.size = WeaponLoadout.Size.MEDIUM
	overclock_laser.weapon_scene = laser_scene
	overclock_laser.display_name = "中型过载激光"
	overclock_laser.max_ammo = 100
	overclock_laser.ammo_cost = 8
	overclock_laser.ammo_regen_per_sec = 1.8
	overclock_laser.damage = 380
	overclock_laser.cooldown = 1.4
	overclock_laser.color = Color(0.25, 0.85, 1.0, 1.0)
	overclock_laser.preferred_range = 300.0
	overclock_laser.max_range = 1400.0

	var arc_ring := WeaponLoadout.new()
	arc_ring.kind = WeaponLoadout.Kind.MELEE
	arc_ring.damage_type = CombatDamage.Type.ENERGY
	arc_ring.size = WeaponLoadout.Size.MEDIUM
	arc_ring.weapon_scene = melee_scene
	arc_ring.display_name = "中型高压电弧环"
	arc_ring.max_ammo = 20
	arc_ring.ammo_cost = 1
	arc_ring.ammo_regen_per_sec = 0.45
	arc_ring.damage = 145
	arc_ring.cooldown = 0.9
	arc_ring.color = Color(0.35, 1.0, 0.65, 1.0)
	arc_ring.preferred_range = 0.0
	arc_ring.max_range = 0.0

	var heavy_railgun := WeaponLoadout.new()
	heavy_railgun.kind = WeaponLoadout.Kind.PROJECTILE
	heavy_railgun.damage_type = CombatDamage.Type.KINETIC
	heavy_railgun.size = WeaponLoadout.Size.HEAVY
	heavy_railgun.display_name = "重型轨道主炮"
	heavy_railgun.max_ammo = 32
	heavy_railgun.ammo_cost = 1
	heavy_railgun.ammo_regen_per_sec = 1.0
	heavy_railgun.damage = 135
	heavy_railgun.cooldown = 0.55
	heavy_railgun.bullet_speed = 980
	heavy_railgun.color = Color(1.0, 0.92, 0.3, 1.0)
	heavy_railgun.preferred_range = 700.0
	heavy_railgun.max_range = 1300.0

	return [
		{
			"id": &"rapid_gun",
			"price": 420,
			"loadout": rapid_gun,
			"summary": "轻型动能 · 高射速压制",
		},
		{
			"id": &"ap_cannon",
			"price": 520,
			"loadout": ap_cannon,
			"summary": "轻型动能 · 高单发穿透",
		},
		{
			"id": &"overclock_laser",
			"price": 780,
			"loadout": overclock_laser,
			"summary": "中型能量 · 高 DPS 聚焦光束",
		},
		{
			"id": &"arc_ring",
			"price": 660,
			"loadout": arc_ring,
			"summary": "中型能量 · 贴身清杂电弧",
		},
		{
			"id": &"heavy_railgun",
			"price": 1150,
			"loadout": heavy_railgun,
			"summary": "重型动能 · 仅巡洋舰硬点可装",
		},
	]


static func build_wingmate_catalog() -> Dictionary:
	return {
		&"bailu": {
			"id": &"bailu",
			"name": "小蓝",
			"title": "前大厂测试机师 · 负债僚机",
			"hire_cost": 300,
			"tint": Color(0.62, 0.88, 1.0, 1.0),
			"summary": "被星际大厂优化后背着船贷兼职护航。火力靠谱，绝不白干。",
		},
	}


static func build_quests() -> Dictionary:
	var quests: Dictionary = {}

	var q_cells := RpgQuestState.new()
	q_cells.quest_id = &"quest_startup_cells"
	q_cells.title = "小明的种子轮电池"
	q_cells.description = "从赤铁矿带采购 4 组「廉价聚变电池」带回启明港交给创业少女小明。"
	q_cells.giver_person_id = &"xingjian"
	q_cells.target = 4
	q_cells.reward_credits = 950
	q_cells.reward_note = "获得 950 信用点 + 「星见动力」原始股凭证"
	quests[q_cells.quest_id] = q_cells

	var q_pirates := RpgQuestState.new()
	q_pirates.quest_id = &"quest_rim_pirates"
	q_pirates.title = "清理碎星边缘劫掠者"
	q_pirates.description = "前往碎星边缘击毁 3 艘海盗舰，回启明港酒馆向小方交付赏金。"
	q_pirates.giver_person_id = &"ajiu"
	q_pirates.target = 3
	q_pirates.reward_credits = 1400
	q_pirates.reward_note = "获得 1,400 信用点"
	quests[q_pirates.quest_id] = q_pirates

	return quests


static func size_label(size: WeaponLoadout.Size) -> String:
	match size:
		WeaponLoadout.Size.LIGHT:
			return "轻型"
		WeaponLoadout.Size.MEDIUM:
			return "中型"
		WeaponLoadout.Size.HEAVY:
			return "重型"
		WeaponLoadout.Size.SUPER_HEAVY:
			return "超重"
		_:
			return "未知"


static func kind_label(kind: WeaponLoadout.Kind) -> String:
	match kind:
		WeaponLoadout.Kind.PROJECTILE:
			return "弹体"
		WeaponLoadout.Kind.LASER:
			return "激光"
		WeaponLoadout.Kind.MISSILE:
			return "导弹"
		WeaponLoadout.Kind.MELEE:
			return "近战"
		_:
			return "未知"
