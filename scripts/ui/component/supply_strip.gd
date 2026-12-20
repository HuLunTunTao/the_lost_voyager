class_name SupplyStrip
extends PanelContainer

signal contract_selected
var _state: UniverseState
var _station: StringName

func _ready() -> void:
	%Commission.pressed.connect(func() -> void: _state.supply.commission(_state,_station))
	%Contract.pressed.connect(contract_selected.emit)

func bind(s: UniverseState, station: StringName, public_only := false) -> void:
	_state = s
	_station = station
	visible = station in [CivilianSupply.MINE,CivilianSupply.PLANT,CivilianSupply.YARD,CivilianRefinery.SOURCE,CivilianRefinery.DEST,CivilianFabrication.SOURCE,CivilianFabrication.DEST] and s.market_for(station) != null
	if not visible:
		return
	var chain := s.supply
	%Feeder.visible = not public_only
	%Heading.visible = not public_only
	%Inputs.visible = not public_only
	if public_only:
		%Commission.visible = false
		%Progress.visible = false
		%Public.visible = true
		_update_contract(s,chain)
		return
	var market := s.market_for(station)
	%Commission.visible = false
	%Contract.visible = false
	%Public.visible = station == CivilianSupply.YARD
	%Progress.visible = true
	%Progress.max_value = 3
	%Feeder.text = "灰烬拆解场   ›   琥珀熔炉   ›   双潮港"
	var order: IndustryOrder
	match station:
		CivilianSupply.MINE:
			%Title.text = "01   赤铁矿开采"
			%Status.text = "已开采 %d · 剩余矿藏 %d" % [chain.mined,chain.deposit]
			%Inputs.text = "每周期最多 %d 组；满仓暂停。开局库存为既有储备。" % CivilianSupply.MINING_RATE
			%Progress.max_value = chain.mined + chain.deposit
			%Progress.value = chain.mined
		CivilianSupply.PLANT:
			%Title.text = "02   民用船舶零件厂"
			order = chain.plant
		CivilianRefinery.SOURCE:
			%Feeder.text = "牧神采集站   ›   银环能源站"
			%Title.text = "01   聚变气团采集"
			%Status.text = "已采集 %d · 剩余储量 %d" % [s.refinery.harvested,s.refinery.reserve]
			%Inputs.text = "每周期最多 %d 组；既有库存与实际采集分开。" % CivilianRefinery.RATE
			%Progress.max_value = CivilianRefinery.CAPACITY
			%Progress.value = s.refinery.harvested
		CivilianRefinery.DEST:
			%Feeder.text = "牧神采集站   ›   银环能源站"
			%Title.text = "02   民用聚变燃料精炼"
			order = s.refinery.batch
		CivilianFabrication.SOURCE:
			%Feeder.text = "晴川居住站   ›   镜海星网中心"
			%Title.text = "01   民用基片回收"
			%Status.text = "已分拣 %d · 剩余 %d" % [s.fabrication.reclaimed,s.fabrication.reserve]
			%Inputs.text = "每周期最多 %d 组；满仓停工，不会凭空生料。" % CivilianFabrication.RATE
			%Progress.max_value = CivilianFabrication.CAPACITY
			%Progress.value = s.fabrication.reclaimed
		CivilianFabrication.DEST:
			%Feeder.text = "晴川居住站   ›   镜海星网中心"
			%Title.text = "02   民用芯片制造"
			order = s.fabrication.batch
		CivilianSupply.YARD:
			%Title.text = "03   民用货船工程"
			order = chain.yard
			%Commission.visible = not chain.commissioned
			%Commission.disabled = s.docked_station_id != station or s.current_well_id != CivilianSupply.YARD_WELL
			_update_contract(s,chain)
	if order:
		%Progress.value = order.stage
		%Status.text = ["备料","施工","验收","已完成"][order.stage]
		if station == CivilianSupply.YARD and not chain.commissioned:
			%Status.text = "等待开工"
		elif station == CivilianSupply.YARD and chain.hull_ready():
			%Status.text = "通过验收 · 企业管理可购船"
		elif station == CivilianSupply.YARD and not chain.delivered_hull.is_empty():
			%Status.text = "已交付 · " + chain.hull_serial
		var missing := PackedStringArray()
		for cid in order.inputs:
			var qty := order.missing(market,cid)
			if qty > 0:
				missing.append("%s %d" % [s.commodities[cid].display_name,qty])
		%Inputs.text = "缺料：%s" % "、".join(missing) if not missing.is_empty() else "材料已齐；验收前不出货。"
		if order.stage == IndustryOrder.Stage.COMPLETE:
			%Inputs.text = "批次 %d  ·  验收后入库" % order.batches if station in [CivilianSupply.PLANT,CivilianRefinery.DEST,CivilianFabrication.DEST] else "船体编号  " + chain.hull_serial

func _update_contract(s: UniverseState, chain: CivilianSupply) -> void:
	var r := s.governance.region(CivilianSupply.YARD_WELL)
	var balance := s.ledger.cash(r.treasury) if r else 0
	var funded := s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)
	var texts := [
		"待拨款 · 缺 %d Cr（含基础服务留存）" % maxi(0,CivilianSupply.CONTRACT_TOTAL+CivilianSupply.SERVICE_RESERVE-balance),
		"已托管 %d Cr · 收 %d 组零件 · 第 %d 周期前交付" % [funded,CivilianSupply.CONTRACT_QTY,chain.deadline],
		"已验收 · 港务服务 +1 · 货款 %d Cr／税 %d Cr" % [chain.procurement_receipt.get("gross",0),chain.procurement_receipt.get("tax",0)],
		"未履约 · 预算已退回金库 · 港务服务不变",
	]
	%Budget.text = texts[chain.procurement]
	%Contract.visible = chain.procurement == CivilianSupply.Procurement.OPEN and not contract_selected.get_connections().is_empty()
	%Contract.disabled = s.cargo_qty(CivilianSupply.COMPONENT) < CivilianSupply.CONTRACT_QTY
