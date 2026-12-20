class_name CivilianOreLift
extends RefCounted

## 赤铁矿业既有货船按公开行情补料，不新增拨款、库存、特权或玩家船舶调度。
const VESSEL := &"iron"
const OPERATOR := &"red_iron_mining"
const ID := &"ash_forge_ore"
const FROM := CivilianSupply.MINE
const TO := CivilianSupply.PLANT
const ITEM := CivilianSupply.ORE
const MIN_BATCH := 6
const MINE_RESERVE := 4
const FORGE_BUFFER := 12

static func entitled(s: UniverseState, c: ConvoyState, co: CompanyState) -> bool:
	return c.id==VESSEL and c.company==OPERATOR and co!=null and not co.managed \
		and co.manager!="player" and c.captain!="player" and s.equity.operates.get(c.id)==OPERATOR

## 纯实时报价：真正扣款、库存、卸货仍归原商队逻辑；条件不符可继续普通买卖。
static func propose(s: UniverseState,c: ConvoyState,co: CompanyState) -> Dictionary:
	if not entitled(s,c,co): return _none(&"authority")
	if c.phase!=ConvoyState.Phase.DOCKED or c.ready_cycle>s.clock.cycle or not c.planned_destination.is_empty() \
			or s.civil_ops.excluded(c.id):
		return _none(&"occupied")
	var origin := s.station_well(FROM)
	var dest := s.station_well(TO)
	var load_port := s.get_station(FROM)
	var unload_port := s.get_station(TO)
	var source := s.market_for(FROM)
	var target := s.market_for(TO)
	if origin.is_empty() or dest.is_empty() or not load_port or not unload_port or not load_port.dockable or not unload_port.dockable \
			or not source or not target or not source.has_commodity(ITEM) or not target.has_commodity(ITEM) \
			or not s.get_well(origin).connected_wells.has(dest) or not s.get_well(dest).connected_wells.has(origin):
		return _none(&"berth")

	# Stop ahead of market saturation; incoming ordinary freight counts too.
	var remaining := FORGE_BUFFER-target.stock_of(ITEM)
	for craft: ConvoyState in s.economy.fleet.ships.values():
		if craft.quantity>0 and craft.commodity==ITEM and craft.destination_station==TO \
				and craft.phase in [ConvoyState.Phase.OUTBOUND,ConvoyState.Phase.JUMPING,ConvoyState.Phase.INBOUND]:
			remaining -= craft.quantity
	if remaining<MIN_BATCH or c.capacity<MIN_BATCH: return _none(&"capacity")
	var max_qty := mini(c.capacity,mini(remaining,source.stock_of(ITEM)-MINE_RESERVE))
	if max_qty<MIN_BATCH: return _none(&"stock")

	var hops: Array[StringName] = []
	if c.well==origin and c.station!=FROM:
		# 烬门主站不是灰烬的装运码头，不能井内瞬移读写别站仓库。
		hops = [origin,dest,origin]
	elif c.well!=origin:
		hops = StarmapReach.measure(s.wells,c.well).route_to(origin)
		if hops.size()<2 or hops.size()>3: return _none(&"unreachable")

	var onward: StationMarketState
	if not hops.is_empty():
		onward = source if hops[1]==origin else FreightRoutes.market_at(s,hops[1])
		if not onward: return _none(&"berth")
	var cash := s.ledger.cash(OPERATOR)
	var approach := maxi(0,hops.size()-1)
	var cash_fares := (approach+2)*EnterpriseService.FARE
	var risk_price := int(EnterpriseService.RISKS[co.policy])
	# 算入真实空载接矿、顺路返程及通常的区间波动估计；不承诺零风险。
	var risk_wells := s.get_well_danger(origin)+s.get_well_danger(dest)
	for i in range(1,hops.size()): risk_wells += s.get_well_danger(hops[i])
	var best := {}
	var can_fund := false
	for n in range(MIN_BATCH,max_qty+1):
		var cost: int = source.preview_trade(ITEM,n,true).total
		if cost+cash_fares>cash: break
		can_fund = true
		var gross: int = target.preview_trade(ITEM,n,false).total
		var sale := s.governance.quote_sale(s,dest,gross)
		if not sale.ok: continue
		var surplus := sale.net-cost-cash_fares-risk_wells*risk_price
		if surplus<=0 or (not best.is_empty() and surplus<=int(best.score)): continue
		best = {"dest":dest,"cid":ITEM,"qty":n,"cost":cost,"score":surplus,"gross":gross,"tax":sale.tax,
			"from_station":FROM,"to_station":TO,"civil_lift":ID,"service_stage":&"delivery"}
	if best.is_empty(): return _none(&"margin" if can_fund else &"cash")
	if onward:
		return {"code":&"approach","leg":{"dest":hops[1],"cid":&"","qty":0,"cost":0,
			"from_station":c.station,"to_station":onward.station_id,"civil_lift":ID,"service_stage":&"approach"}}
	return {"code":&"delivery","leg":best}

static func _none(code: StringName) -> Dictionary:
	return {"code":code,"leg":{}}

static func waiting_for_market(ship: ConvoyState) -> bool:
	return ship.forecast.get("civil_lift",&"")==ID and not StringName(ship.forecast.get("hold",&"")).is_empty()

static func docking_problem(s: UniverseState, ship: ConvoyState) -> StringName:
	var port := s.station_in(ship.well,TO)
	var target := s.market_for(TO)
	if ship.destination_station!=TO or not port or not port.dockable or not target or not target.has_commodity(ITEM):
		return &"berth"
	if ship.commodity!=ITEM or ship.quantity<1 or target.stock_of(ITEM)+ship.quantity>FORGE_BUFFER:
		return &"capacity"
	var sales := target.preview_trade(ITEM,ship.quantity,false)
	var payable := s.governance.quote_sale(s,ship.well,int(sales.total))
	if not payable.ok or payable.net<ship.cost+ship.fee+EnterpriseService.FARE:
		return &"margin"
	return &""

static func dock_caption(reason: StringName) -> String:
	match reason:
		&"berth": return "补料待卸 · 泊位未开放"
		&"capacity": return "补料待卸 · 工厂仓位不足"
		&"margin": return "补料待卸 · 到站行情不足"
	return "补料待核对"
