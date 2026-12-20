class_name PartsRouteBrief
extends PanelContainer

const PART := CivilianSupply.COMPONENT
const SOURCE := CivilianSupply.PLANT
const TARGET := CivilianSupply.YARD
const TARGET_WELL := CivilianSupply.YARD_WELL
const READY_INK := Color("#92cbb0")
const WAIT_INK := Color("#efbb69")
var _state: UniverseState

func _ready() -> void:
	%Expand.toggled.connect(func(open: bool) -> void:
		%Details.visible = open
		if open and _state: bind(_state)
	)

func bind(s: UniverseState) -> void:
	_state = s
	var target := s.station_in(TARGET_WELL,TARGET)
	var status := s.supply.tender_state(s,&"player")
	var name_text := target.display_name if target else "双潮转运站"
	%Expand.text = "零件出港指引  /  "+name_text
	if not %Details.visible: return
	var source := s.market_for(SOURCE)
	var target_market := s.market_for(TARGET)
	var distance := StarmapReach.measure(s.wells,s.station_well(SOURCE)).distance_to(TARGET_WELL)
	var active_range := s.active_jump_range()
	var direct := distance >= 0 and (active_range == StarmapReach.UNLIMITED or distance <= active_range)
	%Route.text = "前往 %s · %s" % [name_text,"未发现连通航线" if distance < 0 else ("%d 跳" % distance)+("（当前舰船可一程到达）" if direct else "（超出当前单程范围）")]
	if not target or not target.dockable or not target_market:
		%Route.text = "双潮转运站 · 当前无可用停靠市场"
	%Route.modulate = READY_INK if direct and target and target.dockable and target_market else WAIT_INK
	var lot := CivilianSupply.CONTRACT_QTY
	var held := s.cargo_qty(PART)
	var needed := maxi(0,lot-held)
	%LocalStock.text = "现货 %d 组 · 舱内 %d 组" % [source.stock_of(PART) if source else 0,held]
	var next_bundle := s.preview_buy(SOURCE,PART,needed) if needed > 0 else {}
	if needed == 0:
		%LoadCost.text = "舱内已够 6 组；既有成本不计入本表"
	elif next_bundle.get("quantity",0) == needed:
		%LoadCost.text = "补齐 %d 组，当前购入价 %s" % [needed,GovernanceMoney.amount(next_bundle.total)]
	else:
		%LoadCost.text = "还需 %d 组；当前最多能买 %d 组（库存／空间／信用点）" % [needed,int(next_bundle.get("quantity",0))]
	var tender := s.supply.contract_quote(s,TARGET,PART,lot,"",&"player") if target and target.dockable else null
	%Tender.text = CivilianSupply.TENDER_TEXT[status]
	if tender != null and tender.ok:
		%Tender.text = "%d 组 · 净 %s（税 %s） · T%d 前" % [lot,GovernanceMoney.amount(tender.net),GovernanceMoney.amount(tender.tax),s.supply.deadline]
	elif not target or not target.dockable:
		%Tender.text = "交付泊位不可用"
	%Tender.modulate = READY_INK if tender and tender.ok else WAIT_INK
	%Spot.text = "双潮现货不可报价"
	if target and target.dockable and target_market and target_market.has_commodity(PART):
		var quote := s.governance.quote_sale(s,TARGET_WELL,int(target_market.preview_trade(PART,lot,false).total))
		if quote.ok:
			%Spot.text = "%d 组 · 当前净价 %s（税 %s）" % [lot,GovernanceMoney.amount(quote.net),GovernanceMoney.amount(quote.tax)]
	%Yard.text = _yard_status(s,target_market)

func _yard_status(s: UniverseState, market: StationMarketState) -> String:
	var required := int(s.supply.yard.inputs[PART])
	if not market: return "船厂市场不可用"
	if not s.supply.commissioned: return "尚未开工；登记后需 %d 组现货" % required
	match s.supply.yard.stage:
		IndustryOrder.Stage.MATERIALS:
			var missing := s.supply.yard.missing(market,PART)
			return "还缺 %d 组站内现货；公共采购不供船厂" % missing if missing else "站内现货已齐，等待正式领料"
		IndustryOrder.Stage.BUILDING, IndustryOrder.Stage.INSPECTION:
			return "零件已领用；不需再交"
		_:
			return "本舰工程已验收；不再领料"
