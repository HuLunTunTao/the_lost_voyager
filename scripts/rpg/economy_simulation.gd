class_name EconomySimulation
extends RefCounted

const INDUSTRY := {
	"mirror_center": {"synth_milk_tea": -1},
	"silver_ring": {},
	"silent_eye": {"fusion_cell": -1, "compute_chip": -2, "synth_milk_tea": -1},
	"summer_port": {"compute_chip": -1},
	"green_ear": {"compute_chip": -1},
	"sunny_river": {"red_iron_ore": -1, "fusion_cell": -1, "compute_chip": -1, "synth_milk_tea": -3},
	"shepherd": {"compute_chip": -1},
	"ember_fort": {"red_iron_ore": -2, "fusion_cell": -2, "compute_chip": -2, "synth_milk_tea": -1},
	"ash_yard": {"fusion_cell": -1},
	"pier_seven": {"synth_milk_tea": -2},
	"tide_port":{},
	"forge_station":{"synth_milk_tea":-1},
	"qiming_station":{"red_iron_ore":-2},
	"red_iron_station":{"red_iron_ore":4,"fusion_cell":3,"compute_chip":-2,"synth_milk_tea":-1},
	"shattered_outpost":{"red_iron_ore":1,"synth_milk_tea":-2,"compute_chip":-1,"fusion_cell":-1}
}
var fleet := ConvoySimulation.new()
var rng := RandomNumberGenerator.new()
var shortages: Dictionary = {}
## 旧市场的有限矿藏和既有封装电池仓库。负项为当地非工厂需求；加工均单独用工业订单。
var raw_reserves := {"red_iron_station": {&"red_iron_ore":12000,&"fusion_cell":9000},
	"shattered_outpost": {&"red_iron_ore":1800}}

func setup(s: UniverseState, seed_value: int) -> void:
	rng.seed = seed_value
	for market: StationMarketState in s.markets.values():
		s.equity.operates[market.station_id] = market.company_id
	fleet.add(s, &"express1", "星穹快运 01", &"stlg", &"qiming_hub", 8)
	fleet.add(s, &"express2", "星穹快运 02", &"stlg", &"red_iron_belt", 10)
	fleet.add(s, &"iron", "赤铁矿运 01", &"red_iron_mining", &"red_iron_belt", 12)
	fleet.add(s, &"rim", "碎星自由货运", &"shattered_freeport", &"shattered_rim", 6)

func step_second(s: UniverseState) -> void:
	fleet.step(s, rng)


func finish_cycle(s: UniverseState) -> void:
	# 先结清过去 12 秒的简报；交易、利润和试航剧情仍按单趟即时结算。
	s.feed.publish_deliveries(s, s.clock.cycle)
	s.governance.close_period(s)


func begin_cycle(s: UniverseState, now_cycle: int) -> void:
	var reservations := FreightRoutes.material_reservations(s)
	s.ledger.cycle = now_cycle
	s.governance.begin_period(s)
	s.disputes.advance(s)
	s.peer_claims.advance(s)
	s.civil_ops.advance(s)
	s.civic_affairs.advance(s)
	s.public_security.advance(s)
	s.enclave_watch.advance(s)
	s.facility_relief.advance(s)
	s.facilities.advance(s)
	s.corporate_governance.advance(s)
	s.venture.start(s)
	_advance_industry(s)
	s.forge_refit.advance(s,now_cycle)
	s.supply.advance(s,now_cycle)
	s.forge_commerce.advance(s,now_cycle)
	s.refinery.advance(s,now_cycle)
	s.fabrication.advance(s,now_cycle,reservations)
	s.provisioning.advance(s,now_cycle,reservations)
	_rotate_fleet(s, now_cycle, reservations)
	_update_shortages(s)
	s.exchange.close_cycle(s, rng)
	s.enterprise.review(s, reservations)
	s.market_changed.emit()


## INDUSTRY 旧市场的两遍更新：先判能否运行，再按配方增减；有限储备走 release_from_reserve。
func _advance_industry(s: UniverseState) -> void:
	for station in INDUSTRY:
		var market := s.market_for(station)
		if not market:
			continue
		var recipe: Dictionary = INDUSTRY[station]
		var raw: Dictionary = raw_reserves.get(station,{})
		var can_run := true
		var processing: bool = recipe.values().any(func(value: int) -> bool: return value > 0) and raw.is_empty()
		for cid in recipe:
			if not market.has_commodity(cid):
				can_run = false
				break
			var change: int = recipe[cid]
			var stock := market.stock_of(cid)
			if change < 0 and stock < -change:
				can_run = false
			elif processing and change > 0 and 2*market.target_stock_of(cid)-stock < change:
				can_run = false
		for cid in recipe:
			if not market.has_commodity(cid):
				continue
			var change: int = recipe[cid]
			var stock := market.stock_of(cid)
			if change > 0 and raw.has(StringName(cid)):
				var n := market.release_from_reserve(StringName(cid), int(raw[StringName(cid)]), change)
				raw[StringName(cid)] -= n
			elif change > 0 and can_run:
				market.entries[cid].stock += change
			elif change < 0 and (not processing or can_run):
				market.entries[cid].stock = maxi(0,stock+change)


## 船队按原字典顺序与 (i + now_cycle - 1) % size 轮换派单；保留公务预留与已计划目的地例外。
func _rotate_fleet(s: UniverseState, now_cycle: int, reservations: Variant = null) -> void:
	# 轮换调度优先级，避免同一艘船抢走所有高收益航线。
	var all := fleet.ships.values()
	for i in all.size():
		var vessel := all[(i + now_cycle - 1) % all.size()] as ConvoyState
		if vessel == null or int(vessel.phase) != ConvoyState.Phase.DOCKED or vessel.ready_cycle > s.clock.cycle:
			continue
		var reserved := false
		for plan: CivicDutyPlan in s.civic_affairs.plans.values():
			if plan.enabled and plan.ship==vessel.id:
				reserved = true
				break
		if not reserved or not vessel.planned_destination.is_empty():
			fleet.dispatch(s, vessel, reservations)


## 短缺阈值 stock*4 < target、恢复 stock*2 >= target，事件逐条即时结算并写入事件流；
## 同一周期内的多条事件最后合并一次 market_changed 界面通知，避免重复刷新，权威状态仍即时提交。
func _update_shortages(s: UniverseState) -> void:
	var changed_any := false
	for station in INDUSTRY:
		var market := s.market_for(station)
		if not market:
			continue
		for cid in market.entries:
			var stock := market.stock_of(cid)
			var target := market.target_stock_of(cid)
			if stock * 4 < target:
				var key := "%s/%s" % [station, cid]
				if not shortages.has(key):
					shortages[key] = true
					var label := "%s · %s" % [market.station_name, s.commodities[cid].display_name]
					s.record_event(EconomyEvent.new(&"shortage", market.company_id, -180, label + " 供应告急", station), false)
					changed_any = true
			elif stock * 2 >= target:
				var key := "%s/%s" % [station, cid]
				if shortages.has(key):
					shortages.erase(key)
					var label := "%s · %s" % [market.station_name, s.commodities[cid].display_name]
					s.record_event(EconomyEvent.new(&"recovery", market.company_id, 100, label + " 恢复供应", station), false)
					changed_any = true
	if changed_any:
		s.market_changed.emit()
