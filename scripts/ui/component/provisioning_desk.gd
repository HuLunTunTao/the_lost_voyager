class_name ProvisioningDesk
extends PanelContainer

const ROW := preload("res://scene/ui/component/tablet/app/trade/production_batch_row.tscn")
var _cards := {}

func _ready() -> void:
	%Details.hide()
	%Fold.toggled.connect(func(open: bool) -> void: %Details.visible = open)

func _source(s: UniverseState, site: StringName) -> void:
	%Source.visible = CivilianProvisioning.SOURCES.has(site) or site==&"red_iron_station"
	if CivilianProvisioning.SOURCES.has(site):
		var source: Dictionary = CivilianProvisioning.SOURCES[site]
		%SourceTitle.text = source.origin
		%Reserve.text = "%d / %d 组" % [s.provisioning.stored[site],source.limit]
	elif site==&"red_iron_station":
		%SourceTitle.text = "已在地的封装电池库 · 不是赤铁矿副产品"
		%Reserve.text = "%d / 9000 组" % s.economy.raw_reserves.get(String(site),{}).get(&"fusion_cell",0)

func bind(s: UniverseState, site: StringName) -> void:
	_source(s,site)
	var market := s.market_for(site)
	if not market: return
	for key in CivilianProvisioning.RECIPES:
		var spec: Dictionary = CivilianProvisioning.RECIPES[key]
		if spec.site!=site: continue
		var order := s.provisioning.orders[key] as IndustryOrder
		if not _cards.has(key):
			var row := ROW.instantiate() as VBoxContainer
			%Orders.add_child(row)
			_cards[key] = row
		var card: VBoxContainer = _cards[key]
		var desc := s.commodities[order.output] as CommodityDef
		var stage := String(["待料","施工","验收","入库"][order.stage])
		card.get_node("Heading/Name").text = spec.label
		card.get_node("Heading/Count").text = "%s · %d 批" % [stage,order.batches]
		card.get_node("Batch").value = order.stage
		var parts := PackedStringArray()
		for item in order.inputs:
			parts.append("%s  %d / %d" % [s.commodities[item].display_name,market.stock_of(item),order.inputs[item]])
		card.get_node("Inputs").text = ("现有 / 每批投料：" if order.stage==IndustryOrder.Stage.MATERIALS else "下一批备料：")+"   ·   ".join(parts)
		card.get_node("Output").text = "每批交付 %d 组%s · 现货 %d" % [order.quantity,desc.display_name,market.stock_of(order.output)]
