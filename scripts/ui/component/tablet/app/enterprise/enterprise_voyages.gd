extends RefCounted

## 企业航次查询：在途/历史收集、筛选、排序与定向定位。页面仍负责页码、焦点、节点与卡片。
## 只接收显式数据（船列表、商品表、井名表），不持有 EnterprisePanel 或状态。

static func on_voyage(ship: ConvoyState) -> bool:
	return ship.phase in [ConvoyState.Phase.OUTBOUND, ConvoyState.Phase.JUMPING, ConvoyState.Phase.INBOUND]


## 收集在途/历史（当前航次已入历史时不重复），历史按船 ID、同船 trip 倒序。
static func collect(ships: Array, asset: String) -> Dictionary:
	var in_flight: Array[Dictionary] = []
	var history: Array[Dictionary] = []
	for ship: ConvoyState in ships:
		if not asset.is_empty() and asset != ship.id: continue
		if on_voyage(ship) and not ship.history.any(func(entry: Dictionary) -> bool: return int(entry.trip)==ship.trip):
			in_flight.append({"ship":ship,"trip":ship.trip})
		for trip: Dictionary in ship.history:
			history.append({"ship":ship,"trip":int(trip.trip),"entry":trip})
	history.sort_custom(func(a: Dictionary,b: Dictionary) -> bool:
		if a.ship.id == b.ship.id: return a.trip > b.trip
		return String(a.ship.id) < String(b.ship.id))
	return {"in_flight": in_flight, "history": history}


## 定向优先历史再在途；跨船同 trip 时按原列表顺序取先命中者。
static func locate(history: Array[Dictionary], in_flight: Array[Dictionary], trip_target: int) -> Dictionary:
	for item: Dictionary in history:
		if item.trip == trip_target: return item
	for item: Dictionary in in_flight:
		if item.trip == trip_target: return item
	return {}


static func search(item: Dictionary, q: String, commodities: Dictionary, well_names: Dictionary) -> bool:
	if q.is_empty(): return true
	var ship: ConvoyState = item.ship
	var entry: Dictionary = item.get("entry",{})
	var origin: StringName = entry.get("from",ship.origin if not ship.origin.is_empty() else ship.well)
	var destination: StringName = entry.get("to",ship.destination)
	var commodity: StringName = entry.get("item",ship.commodity)
	var good: CommodityDef = commodities.get(commodity)
	var fields := "%s %s %s %s %s %s %s %s #%d" % [
		ship.id,ship.title,origin,well_names.get(origin, String(origin)),destination,
		well_names.get(destination, String(destination)),commodity,
		good.display_name if good else "空载",item.trip]
	for part in q.split(" ",false):
		if not fields.containsn(part): return false
	return true


static func rows(history: Array[Dictionary], in_flight: Array[Dictionary], voyage_filter: int, query: String,
		commodities: Dictionary, well_names: Dictionary) -> Array:
	var result := []
	if voyage_filter != 2: result.append_array(in_flight)
	if voyage_filter != 1: result.append_array(history)
	return result.filter(func(item: Dictionary) -> bool: return search(item, query.strip_edges(), commodities, well_names))
