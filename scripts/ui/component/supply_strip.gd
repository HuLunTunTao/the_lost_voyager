class_name SupplyStrip
extends PanelContainer

signal contract_selected
signal navigate(request: TabletOpenRequest)

var _state: UniverseState
var _station: StringName
var _beneficiaries: Array[StringName] = []
const ACTION_LABELS := {
	&"buy":"离港前采购", &"sell":"到站结算", &"delivery":"商队到站", &"materials":"投入实物",
	&"production":"批次入库", &"commission":"工程登记", &"ready":"船体通过验收", &"handover":"交付企业"
}

func _ready() -> void:
	%Commission.pressed.connect(_commission)
	%TraceToggle.toggled.connect(func(open: bool) -> void: %TraceRows.visible = open)
	%Contract.pressed.connect(contract_selected.emit)
	%PublicWork.pressed.connect(_open_public_work)

func bind(s: UniverseState, station: StringName, public_only := false) -> void:
	_state = s
	_station = station
	visible = station in [CivilianSupply.MINE,CivilianSupply.PLANT,CivilianSupply.YARD,CivilianRefinery.SOURCE,CivilianRefinery.DEST,CivilianFabrication.SOURCE,CivilianFabrication.DEST] and s.market_for(station) != null
	%PublicWork.visible = visible and not public_only and _at_public_work() and not navigate.get_connections().is_empty()
	if %PublicWork.visible:
		%PublicWork.text = "公用堆架工程 · 当前可送审" if s.forge_refit.may_file(s) else "查看公用堆架工程"
	if not visible:
		return
	var chain := s.supply
	%Feeder.visible = not public_only
	%Heading.visible = not public_only
	%Inputs.visible = not public_only
	%OwnerBox.visible = false
	%FeederService.visible = not public_only and station in [CivilianOreLift.FROM,CivilianOreLift.TO]
	if %FeederService.visible: _update_feeder(s)
	%TraceBlock.visible = not public_only and station in [CivilianSupply.MINE,CivilianSupply.PLANT,CivilianSupply.YARD,CivilianRefinery.SOURCE,CivilianRefinery.DEST]
	if %TraceBlock.visible: _update_trace(s,station)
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
	%Feeder.text = "灰烬拆解场   ›   银环供能／三叉冶炼   ›   双潮港"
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
			%OwnerBox.visible = true
			%Owner.visible = not chain.commissioned
			%Reservation.visible = chain.commissioned
			if chain.commissioned:
				%Reservation.text = "公共船体" if chain.commissioned_for.is_empty() else s.equity.title(chain.commissioned_for)
			else:
				_update_beneficiaries(s)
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
			%Inputs.text = "批次 %d  ·  验收后入库" % order.batches if station in [CivilianSupply.PLANT,CivilianRefinery.DEST,CivilianFabrication.DEST] else "船体 %s  ·  企业交付价 %d Cr" % [chain.hull_serial,EnterpriseService.PRICE]

func _at_public_work() -> bool:
	return _state!=null and _station==PublicForgeRefit.STATION and _state.docked_station_id==_station \
		and _state.current_well_id==PublicForgeRefit.WELL and _state.station_in(PublicForgeRefit.WELL,_station)!=null


func _open_public_work() -> void:
	if not %PublicWork.is_visible_in_tree() or not _at_public_work(): return
	var request := GovernanceMoney.request(PublicForgeRefit.WELL,0,&"",&"forge_refit")
	request.station_id = PublicForgeRefit.STATION
	navigate.emit(request)


func _commission() -> void:
	var index: int = %Owner.selected
	if index>=0 and index<_beneficiaries.size():
		_state.supply.commission(_state,_station,_beneficiaries[index])

func _update_beneficiaries(s: UniverseState) -> void:
	var options: Array[StringName] = [&""]
	for id in s.equity.companies:
		var company := s.enterprise.company(s,id)
		if company and company.manager=="player":
			options.append(StringName(id))
	if options==_beneficiaries: return
	_beneficiaries = options
	%Owner.clear()
	for id in _beneficiaries:
		%Owner.add_item("不登记企业（公共船体）" if id.is_empty() else s.equity.title(id))
	%Owner.select(1 if options.size()==2 else 0)

func _update_trace(s: UniverseState, station: StringName) -> void:
	var entries: Array[Dictionary] = []
	for row in s.supply.trace:
		if row.station!=station: continue
		entries.append(row)
		if entries.size()==3: break
	%TraceToggle.text = "近期工程与交货记录"
	%TraceEmpty.visible = entries.is_empty()
	%TraceGrid.visible = not entries.is_empty()
	for i in 3:
		var has_entry := i<entries.size()
		var grid := %TraceGrid as GridContainer
		for j in 3: (grid.get_child(i*3+j) as Label).visible = has_entry
		if not has_entry: continue
		var row := entries[i]
		var commodity: CommodityDef = s.commodities.get(row.item)
		var name_text := commodity.display_name if commodity else "民用货船"
		(grid.get_child(i*3) as Label).text = ACTION_LABELS.get(row.action,"工程")
		(grid.get_child(i*3+1) as Label).text = "%s × %d" % [name_text,row.quantity]
		var mark := "T%d" % row.cycle if row.gross==0 else "%d Cr · 税 %d" % [row.gross,row.tax]
		var entry_ref := grid.get_child(i*3+2) as Label
		entry_ref.text = mark
		entry_ref.tooltip_text = row.ref

func _update_feeder(s: UniverseState) -> void:
	var ship := s.economy.fleet.ships.get(CivilianOreLift.VESSEL) as ConvoyState
	var line := "赤铁矿业补料 · 当前无登记承运船"
	if ship:
		line = "赤铁矿业补料 · 等待足量矿源、仓位与正报价"
		if ship.forecast.get("civil_lift",&"")==CivilianOreLift.ID:
			line = "赤铁矿业补料 · "+ship.status
		for row in ship.history:
			if row.get("forecast",{}).get("civil_lift",&"")==CivilianOreLift.ID and row.qty>0 and not row.loss and not row.denied:
				line += " ｜ 最近交付 %d 组" % row.qty
				break
	%FeederService.text = line

func _update_contract(s: UniverseState, chain: CivilianSupply) -> void:
	var r := s.governance.region(CivilianSupply.YARD_WELL)
	var balance := s.ledger.cash(r.treasury) if r else 0
	var funded := s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)
	var current := chain.tender_state(s,&"player")
	var texts := [
		"待拨款 · 缺 %d Cr（含基础服务留存）" % maxi(0,CivilianSupply.CONTRACT_TOTAL+CivilianSupply.SERVICE_RESERVE-balance),
		"已托管 %d Cr · 收 %d 组 · T%d 前 · %s" % [funded,CivilianSupply.CONTRACT_QTY,chain.deadline,CivilianSupply.TENDER_TEXT[current]],
		"已验收 · 港务服务 +1 · 货款 %d Cr／税 %d Cr" % [chain.procurement_receipt.get("gross",0),chain.procurement_receipt.get("tax",0)],
		"未履约 · 预算已退回金库 · 港务服务不变",
	]
	%Budget.text = texts[chain.procurement]
	%Contract.visible = chain.procurement == CivilianSupply.Procurement.OPEN and not contract_selected.get_connections().is_empty()
	%Contract.disabled = current != CivilianSupply.TenderState.READY or s.docked_station_id != CivilianSupply.YARD \
		or s.current_well_id != CivilianSupply.YARD_WELL or s.cargo_qty(CivilianSupply.COMPONENT) < CivilianSupply.CONTRACT_QTY
