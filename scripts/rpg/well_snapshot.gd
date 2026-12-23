class_name WellSnapshot
extends RefCounted

## 只保留可序列化的值，稳定排序保证换序不改变主体和缓存键。
static func values_of(resource: Resource) -> Dictionary:
	var result := {}
	for prop in resource.get_property_list():
		if prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE and prop.usage & PROPERTY_USAGE_STORAGE:
			result[String(prop.name)] = resource.get(prop.name)
	return result


static func _star_layer(star: WellStarDef) -> Dictionary:
	var look := values_of(star)
	for key in ["id", "display_name", "position", "offset", "diameter", "codex_notes"]:
		look.erase(key)
	return {"id": star.id, "kind": "star", "position": star.position, "offset": star.offset, "diameter": star.diameter, "look": look}


static func _planet_layer(p: WellPlanetDef) -> Dictionary:
	return {"id": p.id, "kind": "planet", "position": p.position, "offset": p.offset, "diameter": p.diameter, "look": values_of(p.appearance)}


static func single_planet(w: GravityWellDef, id: StringName) -> Dictionary:
	for planet in w.planets:
		if planet.id == id:
			return {"focus": id, "layers": [_planet_layer(planet)], "kind": &"planet", "id": w.well_id}
	return {}


static func single_star(w: GravityWellDef, id: StringName) -> Dictionary:
	for star in w.stars:
		if star.id == id:
			return {"focus": id, "layers": [_star_layer(star)], "kind": &"star", "id": w.well_id}
	return {}


static func resolve(w: GravityWellDef, kind: StringName) -> Dictionary:
	var items := {}
	var planets: Array[Dictionary] = []
	var stars: Array[Dictionary] = []
	var stations: Array[Dictionary] = []
	for p in w.planets:
		var d := _planet_layer(p)
		items[p.id] = d
		planets.append(d)
	for star in w.stars:
		var d := _star_layer(star)
		items[star.id] = d
		stars.append(d)
	for station in w.stations:
		var d := {"id": station.station_id, "kind": "station", "position": station.position, "texture": station.artwork.resource_path if station.artwork else "", "diameter": 1.0}
		items[station.station_id] = d
		stations.append(d)
	for group in [planets, stars]:
		group.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return a.diameter > b.diameter if a.diameter != b.diameter else String(a.id) < String(b.id))
	stations.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if (a.id == w.primary_station_id) != (b.id == w.primary_station_id):
			return a.id == w.primary_station_id
		return String(a.id) < String(b.id))
	var preview := kind == &"preview"
	var wanted := w.visual.preview_focus_id if preview else w.visual.icon_target_id
	var focus: Dictionary = items.get(wanted, {})
	if focus.is_empty() and not preview:
		focus = items.get(w.primary_station_id, {})
	for group in [planets, stars, stations]:
		if focus.is_empty() and not group.is_empty():
			focus = group[0]
	var layers: Array[Dictionary] = []
	var station_badge: StringName = &""
	if preview:
		var seen := {}
		for d in stars + planets + stations:
			if seen.has(d.id):
				continue
			seen[d.id] = true
			layers.append(d)
	elif not focus.is_empty():
		# 图标主体是站时，改画行星或恒星，站只作为左下角角标。
		if String(focus.get("kind", "")) == "station":
			var body: Dictionary = {}
			if not planets.is_empty():
				body = planets[0]
			elif not stars.is_empty():
				body = stars[0]
			if not body.is_empty():
				station_badge = focus.id
				focus = body
				layers.append(body)
				layers.append(items[station_badge])
			else:
				layers.append(focus)
		else:
			layers.append(focus)
	var result := {"focus": focus.get("id", &""), "layers": layers, "kind": kind, "id": w.well_id}
	if preview:
		result["composition"] = w.visual.composition.duplicate(true)
		result["ambient"] = w.ambient_tint
		result["nebula"] = values_of(w.nebula) if w.nebula else {}
	elif station_badge != &"":
		result["station_badge"] = station_badge
	return result


static func placeholder(w: GravityWellDef, data: Dictionary, kind: StringName) -> Texture2D:
	if kind == &"preview" and w.visual.custom_portrait: return w.visual.custom_portrait
	if kind != &"preview" and w.visual.custom_icon: return w.visual.custom_icon
	for p in w.planets:
		if p.id == data.focus: return p.still
	for station in w.stations:
		if station.station_id == data.focus: return station.artwork
	return null


static func canonical(value: Variant) -> String:
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		var entries := PackedStringArray()
		for k in keys: entries.append(var_to_str(k) + ":" + canonical(value[k]))
		return "{" + ",".join(entries) + "}"
	if value is Array:
		var entries := PackedStringArray()
		for item in value: entries.append(canonical(item))
		return "[" + ",".join(entries) + "]"
	return var_to_str(value)
