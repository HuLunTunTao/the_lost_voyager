class_name FreightRoutes
extends RefCounted

## 旧船坞采购依旧用主站；货运装卸用实际站点，两者不混用。
static func market_at(s: UniverseState, id: StringName) -> StationMarketState:
	var well := s.get_well(id)
	if not well:
		return null
	var station := s.station_in(id, well.station_id)
	if not station or not station.dockable:
		return null
	return s.market_for(station.station_id)

## 每井只读取已登记的可停靠站；一次调度过程中共享端点邻接，价格仍实时重读。
static func station_markets(s: UniverseState, id: StringName) -> Array[StationMarketState]:
	var markets: Array[StationMarketState] = []
	var well := s.get_well(id)
	if well:
		var primary := market_at(s,id)
		if primary: markets.append(primary)
		for station in well.stations:
			if not station.dockable or station.station_id == well.station_id:
				continue
			var market := s.market_for(station.station_id)
			if market: markets.append(market)
	return markets

static func best(s: UniverseState, origin: StringName, cap: int, cash: int, risk: int, cheapest := false,
		only_destination: StringName = &"", from_station: StringName = &"", to_station: StringName = &"", seller: StringName = &"",
		reserved: Variant = null) -> Dictionary:
	var from_well := s.get_well(origin)
	if not from_well or cash <= EnterpriseService.FARE:
		return {}
	var route := {}
	var origins := station_markets(s,origin)
	for dest in from_well.connected_wells:
		if only_destination != &"" and dest != only_destination:
			continue
		for target in station_markets(s,dest):
			if to_station != &"" and target.station_id != to_station:
				continue
			for market in origins:
				if from_station != &"" and market.station_id != from_station:
					continue
				var next := _edge(s, market, target, origin, dest, cap, cash, risk, cheapest,seller,reserved)
				if better(next,route,cheapest):
					route = next
	return route

static func better(next: Dictionary, previous: Dictionary, cheapest: bool) -> bool:
	if next.is_empty():
		return false
	if previous.is_empty():
		return true
	var has_contract := not String(next.get("contract","")).is_empty()
	if not cheapest and has_contract != (not String(previous.get("contract","")).is_empty()):
		return has_contract
	return next.cost < previous.cost if cheapest else next.score > previous.score

static func _edge(s: UniverseState, from_market: StationMarketState, to_market: StationMarketState,
		origin: StringName, dest: StringName, cap: int, cash: int, risk: int, cheapest: bool, seller: StringName = &"",
		reserved: Variant = null) -> Dictionary:
	var route := {}
	var high := 0
	var minimum := AccountLedger.LIMIT
	var contract_route := {}
	var fee := EnterpriseService.FARE + s.get_well_danger(dest) * risk
	var rate := s.governance.basis_points(dest)
	for cid in from_market.entries:
		if not to_market.has_commodity(cid):
			continue
		var reserve_qty := 4 if cid == &"fusion_cell" and origin == &"red_iron_belt" else 0
		var stock := from_market.stock_of(cid)
		var target_stock := to_market.stock_of(cid)
		var available := mini(cap,stock-reserve_qty)
		if bounded_material(cid):
			available = mini(available,material_room(s,to_market,cid,reserved))
		var cost := 0
		var sale := 0
		var from_row: Dictionary = from_market.entries[cid]
		var to_row: Dictionary = to_market.entries[cid]
		var inline_prices: bool = from_market.get_script() == StationMarketState and to_market.get_script() == StationMarketState
		var from_base := float(from_row["base_price"])
		var from_target := float(maxi(1, int(from_row["target_stock"])))
		var from_bias := float(from_row["bias"])
		var to_base := float(to_row["base_price"])
		var to_target := float(maxi(1, int(to_row["target_stock"])))
		var to_bias := float(to_row["bias"])
		for i in available:
			if inline_prices:
				var from_stock := stock - i
				var from_mult := clampf((from_target + 4.0) / (float(maxi(0, from_stock)) + 4.0) * from_bias,
					StationMarketState.MIN_PRICE_MULTIPLIER, StationMarketState.MAX_PRICE_MULTIPLIER)
				cost += maxi(1, int(round(from_base * from_mult)))
			else:
				cost += from_market.buy_price_at_stock(cid, stock - i)
			if cost + EnterpriseService.FARE > cash:
				break
			if inline_prices:
				var sell_stock := target_stock + i + 1
				var sell_mult := clampf((to_target + 4.0) / (float(maxi(0, sell_stock)) + 4.0) * to_bias,
					StationMarketState.MIN_PRICE_MULTIPLIER, StationMarketState.MAX_PRICE_MULTIPLIER)
				var buy_at := maxi(1, int(round(to_base * sell_mult)))
				sale += maxi(1, int(floor(float(buy_at) * StationMarketState.SELL_SPREAD)))
			else:
				sale += to_market.sell_price_at_stock(cid, target_stock + i)
			var procurement := s.supply.contract_quote(s,to_market.station_id,cid,i+1,"",seller) if cid == CivilianSupply.COMPONENT else null
			var gross := procurement.gross if procurement else sale
			var tax := GovernanceService.portion(gross, rate, true)
			var score := gross - tax - cost - fee
			if i < 5 or score <= 0:
				continue
			var priority := procurement != null and not cheapest
			if not priority and not (cost < minimum if cheapest else score > high):
				continue
			var batch := {"dest":dest,"cid":cid,"qty":i+1,"cost":cost,"score":score,"origin":origin,
				"gross":gross,"tax":tax,"from_station":from_market.station_id,"to_station":to_market.station_id,
				"contract":CivilianSupply.CONTRACT_ID if procurement else ""}
			if priority:
				contract_route = batch
			else:
				high = score
				minimum = cost
				route = batch
	return route if contract_route.is_empty() else contract_route

static func opportunity(s: UniverseState, risk: int, reserved: Variant = null) -> Dictionary:
	var route := {}
	var res: Variant = reserved if reserved != null else material_reservations(s)
	for well in s.wells:
		var result := best(s, well, EnterpriseService.CAP, AccountLedger.LIMIT, risk, true, &"", &"", &"", &"", res)
		if not result.is_empty() and (route.is_empty() or result.cost < route.cost):
			route = result
	return route

## 每条有向航线只保留成本最低的盈利批次，维持原始边顺序打破同价平局。
## 仅在一次经理审议里复用，每次审议重新读取实时市场。
static func lanes(s: UniverseState, risk: int, reserved: Variant = null) -> Array[Dictionary]:
	var markets := {}
	for id in s.wells:
		var dockable := station_markets(s,id)
		if not dockable.is_empty():
			markets[id] = dockable
	var res: Variant = reserved if reserved != null else material_reservations(s)
	var results: Array[Dictionary] = []
	for id in markets:
		for dest in s.get_well(id).connected_wells:
			if not markets.has(dest):
				continue
			var route := {}
			for source: StationMarketState in markets[id]:
				for target: StationMarketState in markets[dest]:
					var candidate := _edge(s,source,target,id,dest,EnterpriseService.CAP,AccountLedger.LIMIT,risk,true,&"",res)
					if better(candidate,route,true):
						route = candidate
			if not route.is_empty():
				route.order = results.size()
				results.append(route)
	results.sort_custom(func(a, b): return a.order < b.order if a.cost == b.cost else a.cost < b.cost)
	return results

static func lane_key(origin: StringName, dest: StringName) -> String:
	return "%d:%s%s" % [origin.length(), origin, dest]

## 实物货源的仓位扣除已经装运的数量；预订仓容约束同样适用于玩家。
static func bounded_material(item: StringName) -> bool:
	return item == CivilianRefinery.FEED or item == CivilianFabrication.FEED or item == CivilianProvisioning.FOOD

static func material_room(s: UniverseState, station: StationMarketState, item: StringName, reserved: Variant = null) -> int:
	var room := 2*station.target_stock_of(item)-station.stock_of(item)
	if reserved is Dictionary:
		var by_item: Dictionary = (reserved as Dictionary).get(station.station_id, {})
		room -= int(by_item.get(item, 0))
		return maxi(0,room)
	for vessel: ConvoyState in s.economy.fleet.ships.values():
		if vessel.destination_station==station.station_id and vessel.commodity==item and vessel.quantity>0 \
				and vessel.phase in [ConvoyState.Phase.OUTBOUND,ConvoyState.Phase.JUMPING,ConvoyState.Phase.INBOUND]:
			room -= vessel.quantity
	return maxi(0,room)

## 一次审议/派单批共享的在途占用索引：station StringName -> item StringName -> 在途数量。
## 与 material_room 的逐船统计口径完全一致；调用方在派单提交后增量更新，避免每条边重复扫描全船队。
static func material_reservations(s: UniverseState) -> Dictionary:
	var out := {}
	var fleet: Variant = s.get("economy")
	if fleet == null or fleet.get("fleet") == null:
		return out
	var ships: Dictionary = fleet.get("fleet").get("ships")
	if ships == null:
		return out
	var feed_refinery := CivilianRefinery.FEED
	var feed_fabrication := CivilianFabrication.FEED
	var food := CivilianProvisioning.FOOD
	var p_out := ConvoyState.Phase.OUTBOUND
	var p_jumping := ConvoyState.Phase.JUMPING
	var p_inbound := ConvoyState.Phase.INBOUND
	for vessel: ConvoyState in ships.values():
		if vessel.quantity <= 0:
			continue
		var cid: StringName = vessel.commodity
		if cid != feed_refinery and cid != feed_fabrication and cid != food:
			continue
		var ph: int = vessel.phase
		if ph != p_out and ph != p_jumping and ph != p_inbound:
			continue
		var station: StringName = vessel.destination_station
		var by_item: Dictionary = out.get(station, {})
		by_item[cid] = int(by_item.get(cid, 0)) + vessel.quantity
		out[station] = by_item
	return out

static func add_material_reservation(reserved: Dictionary, station: StringName, item: StringName, quantity: int) -> void:
	if quantity <= 0:
		return
	var by_item: Dictionary = reserved.get(station, {})
	by_item[item] = int(by_item.get(item, 0)) + quantity
	reserved[station] = by_item
