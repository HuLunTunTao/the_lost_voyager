class_name EconomySimulation
extends RefCounted

const PERIOD := 12
const INDUSTRY := {
	"tide_port":{"fusion_cell":-2,"synth_milk_tea":2},
	"forge_station":{"red_iron_ore":-2,"fusion_cell":2,"synth_milk_tea":-1},
	"qiming_station":{"compute_chip":3,"synth_milk_tea":3,"red_iron_ore":-2,"fusion_cell":-2},
	"red_iron_station":{"red_iron_ore":4,"fusion_cell":3,"compute_chip":-2,"synth_milk_tea":-1},
	"shattered_outpost":{"red_iron_ore":1,"synth_milk_tea":-2,"compute_chip":-1,"fusion_cell":-1}
}
var fleet := ConvoySimulation.new()
var rng := RandomNumberGenerator.new()
var cycle := 0
var seconds := 0
var remainder := 0.0
var shortages: Dictionary = {}

func setup(s: UniverseState, seed_value: int) -> void:
	rng.seed = seed_value
	for market: StationMarketState in s.markets.values():
		s.equity.operates[market.station_id] = market.company_id
	fleet.add(s, &"express1", "星穹快运 01", &"stlg", &"qiming_hub", 8)
	fleet.add(s, &"express2", "星穹快运 02", &"stlg", &"red_iron_belt", 10)
	fleet.add(s, &"iron", "赤铁矿运 01", &"red_iron_mining", &"red_iron_belt", 12)
	fleet.add(s, &"rim", "碎星自由货运", &"shattered_freeport", &"shattered_rim", 6)

func advance(s: UniverseState, delta: float) -> void:
	if not is_finite(delta) or delta <= 0:
		return
	remainder += delta
	while remainder >= 1.0:
		remainder -= 1.0
		seconds += 1
		fleet.step(s, rng)
		if seconds % PERIOD == 0:
			_tick(s)


func cycle_progress() -> float:
	return clampf((float(seconds % PERIOD) + remainder) / float(PERIOD), 0.0, 1.0)


func cycle_progress_percent() -> int:
	return mini(99, floori(cycle_progress() * 100.0))


func _tick(s: UniverseState) -> void:
	# 先结清过去 12 秒的简报；交易、利润和试航剧情仍按单趟即时结算。
	s.feed.publish_deliveries(s, cycle)
	s.governance.close_period(s)
	cycle += 1
	s.ledger.cycle = cycle
	s.governance.begin_period(s)
	s.corporate_governance.advance(s)
	s.venture.start(s)
	for station in INDUSTRY:
		var market := s.market_for(station)
		if not market:
			continue
		for cid in INDUSTRY[station]:
			var change: int = INDUSTRY[station][cid]
			var stock := market.stock_of(cid)
			var cap := market.target_stock_of(cid) * 2
			market.entries[cid].stock = clampi(stock + change, 0, maxi(stock, cap))
	# 轮换调度优先级，避免同一艘船抢走所有高收益航线。
	var all := fleet.ships.values()
	for i in all.size():
		fleet.dispatch(s, all[(i + cycle - 1) % all.size()])
	for station in INDUSTRY:
		var market := s.market_for(station)
		if not market:
			continue
		for cid in s.commodities:
			var key := "%s/%s" % [station, cid]
			var stock := market.stock_of(cid)
			var target := market.target_stock_of(cid)
			var label := "%s · %s" % [market.station_name, s.commodities[cid].display_name]
			if stock * 4 < target and not shortages.has(key):
				shortages[key] = true
				s.record_event(EconomyEvent.new(&"shortage", market.company_id, -180, label + " 供应告急", station))
			elif stock * 2 >= target and shortages.has(key):
				shortages.erase(key)
				s.record_event(EconomyEvent.new(&"recovery", market.company_id, 100, label + " 恢复供应", station))
	s.exchange.close_cycle(s, rng)
	s.enterprise.review(s)
	s.market_changed.emit()
