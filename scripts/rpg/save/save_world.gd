class_name RpgSaveWorld
extends RefCounted

const STATION_PREFABS := ["","res://scene/entity/building/space_station.tscn",
	"res://scene/entity/building/qiming_port.tscn","res://scene/entity/building/station_cross.tscn",
	"res://scene/entity/building/station_trident.tscn"]
const STATION_FIELDS := ["display_name","position","company_id","dockable","walkable","greeting"]
const WELL_FIELDS := ["display_name","subtitle","summary","map_position","danger_level","connected_wells","primary_station_id","controlling_faction_id"]

static func _known_ids(sequence: Array) -> Array:
	var sorted := []
	for value in sequence:
		if not (value is String or value is StringName):
			return []
		sorted.append(String(value))
	sorted.sort()
	return sorted

static func catalog(s: UniverseState) -> Array:
	return [_known_ids(s.wells.keys()),_known_ids(s.commodities.keys()),_known_ids(s.ship_catalog.keys())]

static func compatible_config(expected: Array, saved: Variant) -> bool:
	if not saved is Array or saved.size()!=expected.size():
		return false
	for i in expected.size():
		if not saved[i] is Array or _known_ids(saved[i])!=expected[i]:
			return false
	return true

static func _fields(node: Object, names: Array) -> Dictionary:
	var out := {}
	for field in names:
		out[field] = node.get(field)
	return out

static func capture(s: UniverseState) -> Dictionary:
	var worlds := {}
	for id: StringName in s.wells:
		var well := s.get_well(id)
		var row := _fields(well,WELL_FIELDS)
		row["focus"] = well.visual.preview_focus_id
		row["icon"] = well.visual.icon_target_id
		var stations := {}
		for site: WellStationDef in well.stations:
			var fields := _fields(site,STATION_FIELDS)
			fields["prefab"] = STATION_PREFABS.find(site.scene_path)
			if fields.prefab < 0:
				return {}
			stations[site.station_id] = fields
		row["stations"] = stations
		worlds[id] = row
	return worlds

static func restore(s: UniverseState, world: Dictionary) -> bool:
	if world.size() != s.wells.size():
		return false
	for key in world:
		if not key is StringName or not s.wells.has(key) or not world[key] is Dictionary:
			return false
		var well := s.get_well(key)
		var row: Dictionary = world[key]
		if row.size()!=WELL_FIELDS.size()+3 or not row.get("stations") is Dictionary or row.stations.size()>80:
			return false
		for field in WELL_FIELDS:
			var val: Variant = row.get(field)
			if typeof(val) != typeof(well.get(field)):
				return false
			if field == "connected_wells":
				var peers: Array[StringName] = []
				for peer in val:
					if not peer is StringName: return false
					peers.append(peer)
				well.connected_wells = peers
			else:
				well.set(field,val)
		if not row.get("focus") is StringName or not row.get("icon") is StringName:
			return false
		well.visual.preview_focus_id = row.focus
		well.visual.icon_target_id = row.icon
		var stations: Array[WellStationDef] = []
		for id in row.stations:
			if not id is StringName or String(id).length()>100 or not row.stations[id] is Dictionary:
				return false
			var props: Dictionary = row.stations[id]
			var prefab: Variant = props.get("prefab")
			if props.size()!=STATION_FIELDS.size()+1 or not prefab is int or prefab<0 or prefab>=STATION_PREFABS.size():
				return false
			var old := s.station_in(key,id)
			var site := old if old else WellStationDef.new()
			site.station_id = id
			site.scene_path = STATION_PREFABS[prefab]
			for f in STATION_FIELDS:
				if typeof(props.get(f)) != typeof(site.get(f)): return false
				site.set(f,props[f])
			if not site.position.is_finite():
				return false
			stations.append(site)
		well.stations = stations
	return s.reindex_world().is_empty()

## 只初始化普通内容。新治权、产权或矿储拥有自己的迁移与资金规则；
## 不用新游戏的金库、公司、船队或账本覆盖玩家原有进度。
static func ordinary_well_defaults(s: UniverseState, ids: Array[StringName]) -> Dictionary:
	var markets := {}
	for id in ids:
		if s.governance.regions.has(id):
			return {"ok":false}
		var well := s.get_well(id)
		if not well:
			return {"ok":false}
		for site: WellStationDef in well.stations:
			if s.facilities.titles.has(site.station_id) or s.economy.raw_reserves.has(String(site.station_id)):
				return {"ok":false}
			if s.markets.has(site.station_id):
				markets[site.station_id] = s.markets[site.station_id]
	return {"ok":true,"markets":markets}

static func attach_new_well_markets(s: UniverseState, markets: Dictionary) -> bool:
	for id in markets:
		var market := markets[id] as StationMarketState
		if not market or not s.get_station(id) or s.markets.has(id) or s.equity.operates.has(id) \
				or not s.equity.companies.has(market.company_id):
			return false
	for id in markets:
		s.markets[id] = markets[id]
		s.equity.operates[id] = markets[id].company_id
	return true

## 始终从本地可信配置重建装配；只储存本地配置的键，不把场景或数值脚本放入存档。
static func _templates(s: UniverseState) -> Dictionary:
	var out := {}
	for row: Dictionary in s.weapon_shop:
		out["shop/"+String(row.id)] = row.loadout
	for id in s.ship_catalog:
		var base := RpgCatalog.make_initial_loadout(id)
		for i in base.weapons.size():
			if base.weapons[i]:
				out["ship/%s/%d" % [id,i]] = base.weapons[i]
	return out

static func _equipped(templates: Dictionary, parts: Array) -> Variant:
	var out := []
	for part: WeaponLoadout in parts:
		if part == null:
			out.append("")
			continue
		var key := ""
		if part.catalog_id != &"" and templates.has("shop/" + String(part.catalog_id)):
			key = "shop/" + String(part.catalog_id)
		else:
			for id in templates:
				var base: WeaponLoadout = templates[id]
				if base.display_name == part.display_name and base.kind == part.kind and base.size == part.size:
					key = id
					break
		if key.is_empty(): return null
		out.append(key)
	return out

static func capture_assets(s: UniverseState) -> Dictionary:
	var templates := _templates(s)
	var ships := {}
	for id in s.owned_ships:
		var ship := s.owned_ships[id] as ShipLoadout
		if not ship or not s.ship_catalog.has(id): return {}
		var parts: Variant = _equipped(templates,ship.weapons)
		if parts == null: return {}
		ships[id] = parts
	var inventory: Variant = _equipped(templates,s.owned_weapons)
	return {"ships":ships,"inventory":inventory} if inventory != null else {}

static func _parts(templates: Dictionary, ids: Array, destination: Array[WeaponLoadout]) -> bool:
	destination.clear()
	for token in ids:
		if not token is String or (not token.is_empty() and not templates.has(token)): return false
		destination.append(null if token.is_empty() else templates[token].duplicate(true) as WeaponLoadout)
	return true

static func restore_assets(s: UniverseState, data: Dictionary) -> bool:
	if data.size()!=2 or not data.get("ships") is Dictionary or not data.get("inventory") is Array or data.inventory.size()>300:
		return false
	var templates := _templates(s)
	var ships := {}
	for id in data.ships:
		if not s.ship_catalog.has(id) or not data.ships[id] is Array or data.ships[id].size()>4:
			return false
		var ship := RpgCatalog.make_initial_loadout(id)
		if not _parts(templates,data.ships[id],ship.weapons): return false
		ships[id] = ship
	if not ships.has(s.active_ship_id) or not _parts(templates,data.inventory,s.owned_weapons):
		return false
	s.owned_ships = ships
	return true
