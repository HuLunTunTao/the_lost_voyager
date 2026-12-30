class_name CivilianProvisioning
extends CivilProvisioningModel

## 游戏适配器：保留原有配置和存档字段；领域层不持有世界引用。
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

func advance(s: UniverseState, cycle: int, reserved: Variant = null) -> void:
	if cycle<=last_cycle: return
	var markets := {}
	var source_room := {}
	for site in SOURCES:
		var market := s.market_for(site)
		markets[site] = market
		var item: StringName = SOURCES[site].item
		if market and market.has_commodity(item):
			source_room[site] = FreightRoutes.material_room(s,market,item,reserved)
	for order: IndustryOrder in orders.values():
		if not markets.has(order.station):
			markets[order.station] = s.market_for(order.station)
	step(cycle,markets,source_room)
