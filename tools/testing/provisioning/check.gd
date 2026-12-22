extends SceneTree

const Model := preload("res://provisioning_model.gd")
const GOODS := [Model.FOOD,Model.DRINK,Model.BATTERY,Model.WAFER,Model.CHIP,Model.GAS,Model.ORE]
var failures := 0
var checks := 0

func _init() -> void:
	var started := Time.get_ticks_usec()
	_boundaries()
	var a := _replay(47,4096)
	var b := _replay(47,4096)
	var c := _replay(91,4096)
	_check(a == b,"same external inputs must reproduce every observed state")
	_check(a != c,"different external inputs must exercise different histories")
	print("PROVISIONING: cycles=3x4096 checks=%d first=%s second=%s model_ms=%.1f" %
		[checks, a, c, (Time.get_ticks_usec()-started)/1000.0])
	if failures==0: print("PROVISIONING PASS")
	quit(0 if failures==0 else 1)

func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		if failures<10: printerr("FAIL: ",label)
		failures += 1

func _market(site: StringName, start: int) -> StationMarketState:
	var market := StationMarketState.new()
	market.station_id = site
	for item in GOODS: market.configure_entry(item,30,start,20)
	return market

func _boundaries() -> void:
	var sim := Model.new()
	var m := _market(&"green_ear",0)
	var markets := {m.station_id:m}
	var capped := {m.station_id:1}
	m.entries[Model.BATTERY].stock = 1
	sim.step(1,markets,capped)
	_check(m.stock_of(Model.FOOD)==1 and sim.stored[m.station_id]==899,"arrival-reserved room limits source release")
	var frozen := _snapshot(sim,markets)
	sim.step(1,markets)
	sim.step(0,markets)
	_check(frozen==_snapshot(sim,markets),"duplicate/backward clocks do not consume or produce")
	sim.step(2,markets)
	var order := sim.orders[&"green_drink"] as IndustryOrder
	_check(order.stage==IndustryOrder.Stage.BUILDING and m.stock_of(Model.FOOD)==4 and m.stock_of(Model.BATTERY)==0,"newly released feed usable in same cycle")
	sim.step(8,{})
	_check(order.stage==IndustryOrder.Stage.BUILDING and sim.last_cycle==8,"absent station must not silently receive missing cycles")
	sim.step(9,markets)
	m.entries[Model.DRINK].stock = 38
	sim.step(10,markets)
	_check(order.stage==IndustryOrder.Stage.INSPECTION and order.batches==0,"no delivery if whole output cannot fit")
	m.entries[Model.DRINK].stock = 36
	sim.step(11,markets)
	_check(order.batches==1 and m.stock_of(Model.DRINK)==40,"exactly enough downstream room; one delivery")
	sim.step(12,markets)
	_check(order.stage==IndustryOrder.Stage.MATERIALS and order.batches==1,"finished order reopened without double credit")
	var competing := Model.new()
	var port := _market(&"qiming_station",0)
	port.entries[Model.FOOD].stock = 2
	port.entries[Model.BATTERY].stock = 1
	port.entries[Model.WAFER].stock = 2
	competing.step(1,{port.station_id:port})
	_check(competing.orders.qiming_drink.stage==IndustryOrder.Stage.BUILDING and
		competing.orders.qiming_chip.stage==IndustryOrder.Stage.MATERIALS and port.stock_of(Model.WAFER)==2,
		"shared scarce battery goes to the first authored line only")

## 同一份库存观测既做逐物料守恒，也写入历史摘要；不要为同一断言再扫描一遍全部库存。
func _snapshot(sim: Model, markets: Dictionary, totals: Dictionary = {}) -> String:
	var row := [sim.last_cycle,sim.stored.values()]
	for o: IndustryOrder in sim.orders.values(): row.append([o.stage,o.next_cycle,o.batches])
	for m: StationMarketState in markets.values():
		var values := []
		for item in GOODS:
			var stock := m.stock_of(item)
			values.append(stock)
			if totals.has(item): totals[item] += stock
		row.append(values)
	return JSON.stringify(row)

func _replay(seed_value: int, length: int) -> String:
	# Only outside deliveries/withdrawals are generated here; all production is the shipped model.
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var sim := Model.new()
	var markets := {}
	for recipe: Dictionary in Model.RECIPES.values():
		if not markets.has(recipe.site): markets[recipe.site] = _market(recipe.site,5)
	var available := {}
	for item in GOODS: available[item] = markets.size()*5
	for site in Model.SOURCES: available[Model.SOURCES[site].item] += int(sim.stored[site])
	var sites := markets.keys()
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	for cycle in range(1,length+1):
		var site: StringName = sites[rng.randi_range(0,sites.size()-1)]
		var market := markets[site] as StationMarketState
		var item: StringName = GOODS[rng.randi_range(0,GOODS.size()-1)]
		var delta := maxi(-market.stock_of(item),rng.randi_range(-4,4))
		market.entries[item].stock += delta
		available[item] += delta
		var visible := markets
		if cycle%17==0:
			visible = markets.duplicate()
			visible.erase(site)
		sim.step(cycle,visible,{&"summer_port":0 if cycle%3 else 2})
		var actual := {}
		for good in GOODS: actual[good] = 0
		var observation := _snapshot(sim,markets,actual)
		for source in Model.SOURCES: actual[Model.SOURCES[source].item] += int(sim.stored[source])
		var expected := available.duplicate()
		for order: IndustryOrder in sim.orders.values():
			var starts := order.batches + int(order.stage in [IndustryOrder.Stage.BUILDING,IndustryOrder.Stage.INSPECTION])
			for good in order.inputs: expected[good] -= starts*int(order.inputs[good])
			expected[order.output] += order.quantity*order.batches
		_check(actual==expected,"material balance at cycle %d" % cycle)
		digest.update((observation+"\n").to_utf8_buffer())
	return digest.finish().hex_encode()
