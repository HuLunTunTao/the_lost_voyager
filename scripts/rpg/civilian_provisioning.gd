class_name CivilianProvisioning
extends RefCounted

const FOOD := &"culture_base"
const DRINK := &"synth_milk_tea"
const BATTERY := &"fusion_cell"
const WAFER := &"recovered_substrate"
const CHIP := &"compute_chip"
const GAS := &"fusion_feedstock"
const ORE := &"red_iron_ore"
const SOURCES := {
	&"green_ear": {"item":FOOD,"limit":900,"rate":5,"target":18,"origin":"青穗备案培养原浆，来自既有培养批次"},
	&"summer_port": {"item":FOOD,"limit":360,"rate":3,"target":14,"origin":"长夏港冷库既有培养原浆，按批释放"},
	&"pier_seven": {"item":WAFER,"limit":410,"rate":4,"target":14,"origin":"第七码头有凭证的旧基片库，按量出库"},
}
const RECIPES := {
	&"green_drink":{"site":&"green_ear","inputs":{FOOD:2,BATTERY:1},"item":DRINK,"qty":4,"label":"青穗民用灌装"},
	&"summer_drink":{"site":&"summer_port","inputs":{FOOD:2,BATTERY:1},"item":DRINK,"qty":4,"label":"长夏港灌装"},
	&"tide_drink":{"site":&"tide_port","inputs":{FOOD:2,BATTERY:1},"item":DRINK,"qty":4,"label":"双潮港饮料厂"},
	&"qiming_drink":{"site":&"qiming_station","inputs":{FOOD:2,BATTERY:1},"item":DRINK,"qty":4,"label":"启明港饮料厂"},
	&"qiming_chip":{"site":&"qiming_station","inputs":{WAFER:2,BATTERY:1},"item":CHIP,"qty":3,"label":"启明港民用芯片加工"},
	&"pier_chip":{"site":&"pier_seven","inputs":{WAFER:2,BATTERY:1},"item":CHIP,"qty":3,"label":"第七码头民用芯片加工"},
	&"shepherd_cell":{"site":&"shepherd","inputs":{GAS:2,ORE:1},"item":BATTERY,"qty":3,"label":"牧神民用电池精炼"},
}
var stored: Dictionary = {}
var orders: Dictionary = {}
var last_cycle := 0

func _init() -> void:
	for site in SOURCES:
		stored[site] = SOURCES[site].limit
	for id in RECIPES:
		var recipe: Dictionary = RECIPES[id]
		orders[id] = IndustryOrder.new(recipe.site,recipe.inputs.duplicate(),recipe.item,recipe.qty,1)

func active_at(site: StringName) -> bool:
	if SOURCES.has(site): return true
	for recipe: Dictionary in RECIPES.values():
		if recipe.site==site: return true
	return false

func configure(s: UniverseState) -> void:
	for site in SOURCES:
		var source: Dictionary = SOURCES[site]
		_enable_market(s,site,source.item,source.target,0.67)
	for recipe: Dictionary in RECIPES.values():
		for item in recipe.inputs:
			_enable_market(s,recipe.site,item,20,1.48)

func _enable_market(s: UniverseState, site: StringName, item: StringName, target: int, bias: float) -> void:
	var market := s.market_for(site)
	if market and not market.has_commodity(item):
		market.configure_entry(item,s.commodities[item].base_price,0,target,bias)

func advance(s: UniverseState, cycle: int) -> void:
	if cycle<=last_cycle: return
	last_cycle = cycle
	for site in SOURCES:
		var market := s.market_for(site)
		var manifest: Dictionary = SOURCES[site]
		if not market or not market.has_commodity(manifest.item): continue
		var count := mini(stored[site],mini(manifest.rate,FreightRoutes.material_room(s,market,manifest.item)))
		market.entries[manifest.item].stock += count
		stored[site] -= count
	for id in RECIPES:
		var order := orders[id] as IndustryOrder
		var market := s.market_for(order.station)
		if not market or not market.has_commodity(order.output): continue
		if order.stage==IndustryOrder.Stage.COMPLETE: order.stage = IndustryOrder.Stage.MATERIALS
		if order.advance(market,cycle,market.stock_of(order.output)+order.quantity<=2*market.target_stock_of(order.output)):
			market.entries[order.output].stock += order.quantity
