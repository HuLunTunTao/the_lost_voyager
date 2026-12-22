class_name WorldStationIndex
extends RefCounted

## 纯派生目录。构建期间仅读取世界定义和已退役 ID，不触碰会话或发出信号。
## 校验失败时只返回诊断，不暴露半成品映射。
var by_id: Dictionary = {}
var well_by_station: Dictionary = {}
var errors := PackedStringArray()


static func build(wells: Dictionary, factions: Dictionary, retired_ids: Dictionary) -> WorldStationIndex:
	var result := WorldStationIndex.new()
	for fid in factions:
		var faction := factions[fid] as WellFactionDef
		if not faction or faction.id != fid or String(fid).is_empty(): result.errors.append("factions[%s].id" % fid)
	var owners := {}
	var stations_by_id := {}
	for key in wells:
		var w := wells.get(key) as GravityWellDef
		if not w or w.well_id != key or String(key).is_empty():
			result.errors.append("%s.well_id" % key)
			continue
		if not w.map_position.is_finite():
			result.errors.append("%s.position" % key)
		# Formal sources must supply exactly one gate. Pure data fixtures
		# can opt into their own explicitly initialized gate.
		var gate := w.main_gate()
		if w.gates.size() > 1 or (gate and (gate.id.is_empty() or not gate.position.is_finite())):
			result.errors.append("%s.gates" % key)
		if w.danger_level < 0 or w.danger_level > 2:
			result.errors.append("%s.danger_level" % key)
		if w.controlling_faction_id != &"" and not factions.has(w.controlling_faction_id):
			result.errors.append("%s.controlling_faction_id" % key)
		var targets := {}
		var bodies: Array = []
		bodies.append_array(w.stars)
		bodies.append_array(w.planets)
		for body in bodies:
			if not body or body.id == &"" or targets.has(body.id) or not is_finite(body.diameter) or body.diameter <= 0.0 or not body.position.is_finite() or not body.offset.is_finite() or (body is WellPlanetDef and body.appearance == null):
				result.errors.append("%s.bodies" % key)
				continue
			targets[body.id] = true
		for station in w.stations:
			if not station or station.station_id == &"" or not station.position.is_finite() or targets.has(station.station_id) or owners.has(station.station_id) or retired_ids.has(station.station_id):
				result.errors.append("%s.stations" % key)
				continue
			targets[station.station_id] = true
			owners[station.station_id] = key
			stations_by_id[station.station_id] = station
		if w.primary_station_id != &"" and not w.primary():
			result.errors.append("%s.primary_station_id" % key)
		if not w.visual or (w.visual.icon_target_id != &"" and not targets.has(w.visual.icon_target_id)) or (w.visual.preview_focus_id != &"" and not targets.has(w.visual.preview_focus_id)):
			result.errors.append("%s.visual" % key)
		var seen := {}
		for edge in w.connected_wells:
			if not wells.has(edge) or seen.has(edge) or edge == key:
				result.errors.append("%s.connected_wells[%s]" % [key, edge])
			seen[edge] = true
	if result.errors.is_empty():
		result.by_id = stations_by_id
		result.well_by_station = owners
	return result
