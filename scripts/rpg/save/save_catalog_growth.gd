class_name RpgSaveCatalogGrowth
extends RefCounted

## 目录不以数量判断兼容；所有原 ID 都必须仍存在。位置依次是重力井、商品、舰型。
static func plan(current: Array, saved: Variant) -> Dictionary:
	if not saved is Array or current.size() != 3 or saved.size() != 3:
		return {}
	var missing_from_save: Array[Array] = []
	for i in current.size():
		var authored := _ids(current[i])
		var archived := _ids(saved[i])
		if authored.is_empty() or archived.is_empty():
			return {}
		for id in archived:
			if not authored.has(id):
				return {}
		var growth: Array[StringName] = []
		for id: StringName in authored:
			if not archived.has(id):
				growth.append(id)
		growth.sort()
		missing_from_save.append(growth)
	return {"wells": missing_from_save[0], "commodities": missing_from_save[1], "ship_models": missing_from_save[2]}


## 只接入经过 `plan` 确认的新井，不改老井记录、老站状态和已有航线。
static func reconcile_world(saved: Dictionary, authored: Dictionary, added: Array[StringName]) -> Dictionary:
	if saved.size() + added.size() != authored.size():
		return {}
	var membership := {}
	for id in added:
		if saved.has(id) or not authored.get(id) is Dictionary or membership.has(id):
			return {}
		membership[id] = true
	for id in saved:
		if not id is StringName or not saved[id] is Dictionary or not authored.get(id) is Dictionary:
			return {}
		if not saved[id].get("connected_wells") is Array or not authored[id].get("connected_wells") is Array:
			return {}
		for peer in saved[id].connected_wells:
			if not peer is StringName or not saved.has(peer):
				return {}
	var world := saved.duplicate(true)
	for id: StringName in saved:
		for peer: StringName in authored[id].connected_wells:
			if membership.has(peer) and not world[id].connected_wells.has(peer):
				world[id].connected_wells.append(peer)
	for id in added:
		world[id] = authored[id].duplicate(true)
	return world


static func _ids(values: Variant) -> Dictionary:
	if not values is Array:
		return {}
	var ids := {}
	for value in values:
		if not (value is String or value is StringName):
			return {}
		var text := String(value)
		var id := StringName(value)
		if text.is_empty() or text.strip_edges() != text or ids.has(id):
			return {}
		ids[id] = true
	return ids
