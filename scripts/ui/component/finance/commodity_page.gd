class_name CommodityPage
extends VBoxContainer

const INK := Color("#ffe9bb")
const MINT := Color("#92cbb0")
const RED := Color("#ff806a")
var state: UniverseState

const CELL := preload("res://scene/ui/component/finance/quote_cell.tscn")
@onready var grid: GridContainer = %Prices
@onready var detail: Label = %Traffic

func setup(source: UniverseState) -> void:
	state = source
	grid.columns = state.wells.size() + 2
	_cell("商品", MINT)
	for well: GravityWellDef in state.wells.values():
		_cell(well.display_name, MINT)
	_cell("最优税后价差", MINT)
	for cid in state.commodities:
		_cell(state.commodities[cid].display_name, INK)
		for key in state.wells:
			_cell("", INK)
		_cell("", Color("#efbb69"))

func _cell(value: String, color: Color) -> void:
	var label := CELL.instantiate() as Label
	label.text = value
	label.add_theme_color_override("font_color", color)
	grid.add_child(label)

func refresh() -> void:
	var index := grid.columns
	for cid in state.commodities:
		index += 1
		var best := 0
		var route := "暂无正价差"
		for well: GravityWellDef in state.wells.values():
			var market := state.market_for(well.station_id)
			var cell := grid.get_child(index) as Label
			index += 1
			if not market or not market.has_commodity(cid):
				cell.text = "未挂牌" if market else "无市场"
				cell.tooltip_text = "此站没有该商品的市场报价" if market else "该井没有主站市场"
				cell.add_theme_color_override("font_color",INK)
				continue
			var stock := market.stock_of(cid)
			var target := market.target_stock_of(cid)
			var rate := state.governance.basis_points(well.well_id)
			var gross := market.sell_price(cid)
			cell.text = "%d · %d · %d/%d" % [market.buy_price(cid),gross-GovernanceService.portion(gross,rate,true),stock,target]
			cell.tooltip_text = "买入价 · 单件税后卖价 · 现存/目标；整批税按整单取整"
			cell.add_theme_color_override("font_color", RED if stock*4 < target else INK)
			if stock <= 0:
				continue
			for dest in well.connected_wells:
				var end: GravityWellDef = state.wells[dest]
				var dest_market := state.market_for(end.station_id)
				if not dest_market or not dest_market.has_commodity(cid):
					continue
				var sell := dest_market.sell_price(cid)
				var diff := sell - GovernanceService.portion(sell,state.governance.basis_points(end.well_id),true) - market.buy_price(cid)
				if diff > best:
					best = diff
					var risk := maxi(state.get_well_danger(well.well_id), state.get_well_danger(end.well_id))
					route = "%s → %s\n+%d Cr · %s" % [well.display_name, end.display_name, best, ["安全","中危","高危"][risk]]
		grid.get_child(index).text = route
		index += 1
	var rows := PackedStringArray()
	for c: ConvoyState in state.economy.fleet.ships.values():
		rows.append("%s     %s" % [c.title, c.route(state)])
	detail.text = "\n".join(rows)
