class_name CivilianSupply
extends RefCounted

const MINE := &"ash_yard"
const PLANT := &"forge_station"
const YARD := &"tide_port"
const YARD_WELL := &"twin_tide"
const COMPONENT := &"freight_component"
const ORE := &"red_iron_ore"
const POWER := &"fusion_cell"
const HULL := &"civilian_freighter"
const POWER_PORT := &"red_iron_station"
const TRACE_LIMIT := 60
const TRADE_ITEMS := {
	MINE:[ORE], PLANT:[ORE,POWER,COMPONENT], YARD:[COMPONENT], POWER_PORT:[POWER],
	CivilianRefinery.SOURCE:[CivilianRefinery.FEED], CivilianRefinery.DEST:[ORE,POWER,CivilianRefinery.FEED]
}
const TRACE_ACTIONS := [&"mine",&"buy",&"sell",&"delivery",&"materials",&"production",&"commission",&"ready",&"handover"]
const MINING_RATE := 4
const CONTRACT_ID := "procurement/twin_tide/dock-reliability/1"
const CONTRACT_ACCOUNT := "escrow:public:twin_tide:1"
const CONTRACT_QTY := 6
const CONTRACT_UNIT := 110
const CONTRACT_TOTAL := CONTRACT_QTY * CONTRACT_UNIT
const CONTRACT_DURATION := 75
const SERVICE_RESERVE := 30
const PILOT_APPROPRIATION := CONTRACT_TOTAL + SERVICE_RESERVE

enum Procurement { UNFUNDED, OPEN, FULFILLED, EXPIRED }
enum TenderState { READY, UNFUNDED, FULFILLED, EXPIRED, RESERVED, UNAVAILABLE, RESTRICTED }
const TENDER_TEXT := {
	TenderState.READY: "已托管，当前可验收",
	TenderState.UNFUNDED: "尚未拨款",
	TenderState.FULFILLED: "本期已验收",
	TenderState.EXPIRED: "已到期，不能验收",
	TenderState.RESERVED: "另一运单已占用",
	TenderState.UNAVAILABLE: "泊位、托管或授权无效",
	TenderState.RESTRICTED: "当前交付方不符合条件",
}

var deposit := 480
var mined := 0
var plant := IndustryOrder.new(PLANT,{ORE:3,POWER:1},COMPONENT,3,1)
var yard := IndustryOrder.new(YARD,{COMPONENT:8},HULL,1,3)
var commissioned := false
var commissioned_for: StringName = &""
var trace: Array[Dictionary] = []
var trace_seq := 0
## 开采流水只在入库发生时更新汇总；不改写原始市场成交记录。
var extraction: Dictionary = {}
var hull_serial := ""
var delivered_hull := ""
var procurement := Procurement.UNFUNDED
var deadline := -1
var procurement_seller := &""
var procurement_term := 0
var shipment_ref := ""
var procurement_receipt: Dictionary = {}
var last_cycle := 0

func configure(s: UniverseState) -> void:
	for id in [PLANT,YARD]:
		var market := s.market_for(id)
		if market:
			market.configure_entry(COMPONENT, s.commodities[COMPONENT].base_price, 0,
				8 if id == PLANT else 25, 0.72 if id == PLANT else 1.45)
	s.ledger.open(CONTRACT_ACCOUNT)
	var r := s.governance.region(YARD_WELL)
	if r and s.market_for(YARD):
		# 独立列账的开局项目拨款；采购本身仍只能支付已托管的地方金库现金。
		s.ledger.external(r.treasury,PILOT_APPROPRIATION,"ISA 港务试点拨款",CONTRACT_ID)
		r.open_period(s.clock.cycle,s.ledger.cash(r.treasury))

func advance(s: UniverseState, cycle: int) -> void:
	if cycle <= last_cycle:
		return
	last_cycle = cycle
	var mine := s.market_for(MINE)
	if mine and mine.has_commodity(ORE):
		var output := mini(MINING_RATE, mini(deposit, maxi(0, 2 * mine.target_stock_of(ORE) - mine.stock_of(ORE))))
		mine.entries[ORE].stock += output
		deposit -= output
		mined += output
		if output>0:
			if extraction.is_empty():
				extraction = _record(s,&"mine",MINE,ORE,output,"mining/ash_yard")
			extraction["total"] = mined
			extraction["quantity"] = output
			extraction["cycle"] = cycle
	var factory := s.market_for(PLANT)
	if factory and plant.stage == IndustryOrder.Stage.COMPLETE:
		plant.stage = IndustryOrder.Stage.MATERIALS
	var plant_before := plant.stage
	if factory and plant.advance(factory,cycle,factory.stock_of(COMPONENT) <= s.forge_refit.capacity(s) - plant.quantity):
		factory.entries[COMPONENT].stock += plant.quantity
		note_processing(s,plant,true)
	elif plant_before==IndustryOrder.Stage.MATERIALS and plant.stage==IndustryOrder.Stage.BUILDING:
		_materials(s,plant)
	var yard_before := yard.stage
	if commissioned and yard.advance(s.market_for(YARD),cycle,true):
		hull_serial = "TIDE-F001"
		_record(s,&"ready",YARD,HULL,1,_batch_ref(YARD,1))
		s.tablet.messages.economy_receipt(s,"shipyard/"+hull_serial,"民用货船通过验收","双潮转运站 · 工程 %s 可交付" % hull_serial)
	elif yard_before==IndustryOrder.Stage.MATERIALS and yard.stage==IndustryOrder.Stage.BUILDING:
		_materials(s,yard)
	_update_procurement(s,cycle)

func commission(s: UniverseState, station: StringName, beneficiary: StringName = &"") -> bool:
	if station != YARD or s.docked_station_id != station or s.current_well_id != YARD_WELL or not s.market_for(station) or commissioned:
		return false
	if not beneficiary.is_empty():
		var charter := s.enterprise.company(s,beneficiary)
		if not charter or charter.manager!="player":
			return false
	commissioned = true
	commissioned_for = beneficiary
	var registered := _record(s,&"commission",YARD,HULL,1,_batch_ref(YARD,1))
	registered["actor"] = beneficiary if not beneficiary.is_empty() else &"player"
	s.market_changed.emit()
	return true

func hull_ready() -> bool:
	return not hull_serial.is_empty() and delivered_hull.is_empty()

func can_claim_hull(company: StringName) -> bool:
	return hull_ready() and (commissioned_for.is_empty() or commissioned_for==company)

func note_handover(s: UniverseState, company: StringName, ship: StringName, price: int) -> void:
	delivered_hull = String(ship)
	var receipt := _record(s,&"handover",YARD,HULL,1,String(ship))
	receipt["actor"] = company
	receipt["gross"] = price

func _batch_ref(station: StringName, ordinal: int) -> String:
	return "industry/%s/%04d" % [station,ordinal]

func note_processing(s: UniverseState, order: IndustryOrder, completed: bool) -> void:
	if completed:
		var row := _record(s,&"production",order.station,order.output,order.quantity,_batch_ref(order.station,order.batches))
		row["batch"] = order.batches
	else:
		_materials(s,order)

## 银环私有出厂批次只记录实际扣料和交付，不冒充公共产线或公共库存。
func note_private_refinery(s: UniverseState, ref: String, inputs: Dictionary, output: StringName, quantity: int,
		buyer: StringName, seller: StringName, quote: RegionalSaleQuote) -> void:
	var used := _record(s,&"materials",CivilianRefinery.DEST,output,quantity,ref)
	used["inputs"] = inputs.duplicate()
	used["actor"] = buyer
	used["origin"] = seller
	used["gross"] = quote.gross
	used["tax"] = quote.tax
	used["net"] = quote.net
	var made := _record(s,&"production",CivilianRefinery.DEST,output,quantity,ref)
	made["actor"] = buyer
	made["origin"] = seller
	made["gross"] = quote.gross
	made["tax"] = quote.tax
	made["net"] = quote.net

func _materials(s: UniverseState, order: IndustryOrder) -> void:
	var row := _record(s,&"materials",order.station,order.output,order.quantity,_batch_ref(order.station,order.batches+1))
	row["inputs"] = order.inputs.duplicate()

func _record(s: UniverseState, action: StringName, station: StringName, item: StringName, quantity: int, reference: String) -> Dictionary:
	trace_seq += 1
	var row := {"id":trace_seq,"cycle":s.clock.cycle,"action":action,"station":station,"item":item,
		"quantity":quantity,"ref":reference,"actor":&"","origin":&"","gross":0,"tax":0,"net":0,"inputs":{},"batch":0}
	if action!=&"mine":
		trace.push_front(row)
		if trace.size()>TRACE_LIMIT: trace.pop_back()
	return row

func note_trade(s: UniverseState, action: StringName, station: StringName, item: StringName,
		quantity: int, reference: String, actor: StringName, gross: int, tax: int, net: int, origin: StringName = &"") -> void:
	if action not in [&"buy",&"sell",&"delivery"] or not TRADE_ITEMS.get(station,[]).has(item):
		return
	var row := _record(s,action,station,item,quantity,reference)
	row["actor"] = actor
	row["origin"] = origin
	row["gross"] = gross
	row["tax"] = tax
	row["net"] = net

func _update_procurement(s: UniverseState, cycle: int) -> void:
	var r := s.governance.region(YARD_WELL)
	if not r:
		return
	if procurement == Procurement.OPEN:
		if cycle >= deadline or not s.market_for(YARD) or r.kind != RegionalState.Authority.GOVERNMENT or r.term != procurement_term:
			if _funds_exact(s) and s.ledger.transfer(CONTRACT_ACCOUNT,r.treasury,CONTRACT_TOTAL,"公共采购 · 未履约退款",CONTRACT_ID):
				r.activity.procurement_refund += CONTRACT_TOTAL
				procurement = Procurement.EXPIRED
				shipment_ref = ""
		return
	if procurement != Procurement.UNFUNDED or r.kind != RegionalState.Authority.GOVERNMENT or not s.market_for(YARD):
		return
	# 不能为了采购耗光基本服务储备。
	if s.ledger.cash(r.treasury) >= CONTRACT_TOTAL + SERVICE_RESERVE and s.ledger.transfer(r.treasury,CONTRACT_ACCOUNT,CONTRACT_TOTAL,
			"公共采购 · 托管",CONTRACT_ID,s.governance.region_authority_context(s,YARD_WELL,"公共采购")):
		r.activity.procurement_reserved += CONTRACT_TOTAL
		procurement = Procurement.OPEN
		deadline = cycle + CONTRACT_DURATION
		procurement_term = r.term

## 每份合同只有一个固定额度的专户；不把短款当作过期、也不只退回溢款的一部分。
func _funds_exact(s: UniverseState) -> bool:
	return s.ledger.cash(CONTRACT_ACCOUNT) == CONTRACT_TOTAL


## 已认领且仍有效的运单在托管金额异常时留货，不能悄悄降级成现货卖单。
func manifest_payment_blocked(s: UniverseState, ref: String) -> bool:
	if procurement != Procurement.OPEN or ref.is_empty() or ref != shipment_ref or s.clock.cycle >= deadline:
		return false
	var region := s.governance.region(YARD_WELL)
	return region != null and region.kind == RegionalState.Authority.GOVERNMENT and region.term == procurement_term \
		and not _funds_exact(s)


## For briefing at another port as well as at the receiving dock. This does not reserve a manifest.
func tender_state(s: UniverseState, seller: StringName = &"", claimant := "") -> TenderState:
	match procurement:
		Procurement.UNFUNDED: return TenderState.UNFUNDED
		Procurement.FULFILLED: return TenderState.FULFILLED
		Procurement.EXPIRED: return TenderState.EXPIRED
	if s.clock.cycle >= deadline: return TenderState.EXPIRED
	var r := s.governance.region(YARD_WELL)
	if not s.market_for(YARD) or not _funds_exact(s) \
		or not r or r.kind != RegionalState.Authority.GOVERNMENT or r.term != procurement_term:
		return TenderState.UNAVAILABLE
	if not shipment_ref.is_empty() and shipment_ref != claimant:
		return TenderState.RESERVED
	if seller != &"" and not s.reputation.permits(r.holder,seller):
		return TenderState.RESTRICTED
	return TenderState.READY

## Match the live obligation, not the historical intent on a ship still at sea.
func has_active_manifest(s: UniverseState, ref: String) -> bool:
	return not ref.is_empty() and shipment_ref == ref and tender_state(s,&"",ref) == TenderState.READY


func contract_quote(s: UniverseState, station: StringName, item: StringName, quantity: int, claimant := "", seller: StringName = &"") -> RegionalSaleQuote:
	if station != YARD or item != COMPONENT or quantity != CONTRACT_QTY or tender_state(s,seller,claimant) != TenderState.READY:
		return null
	return s.governance.quote_sale(s,YARD_WELL,CONTRACT_TOTAL)

func accept_manifest(ref: String) -> void:
	if procurement == Procurement.OPEN and shipment_ref.is_empty():
		shipment_ref = ref

func release_manifest(ref: String) -> void:
	if shipment_ref == ref:
		shipment_ref = ""

## 只有同一批的实物交割和托管付款均已入账，才可将公共订单核销。
## 成功时把通知交还本次调用；外层先提交自己的货舱、航次和企业事件，最后同步发布。
func accept_delivery(s: UniverseState, seller: StringName, receipt: RegionalSaleQuote) -> Callable:
	if procurement != Procurement.OPEN or not receipt or not receipt.ok or receipt.well != YARD_WELL \
		or receipt.gross != CONTRACT_TOTAL or s.ledger.cash(CONTRACT_ACCOUNT) != 0 or trace.is_empty():
		return Callable()
	var delivery := trace.front() as Dictionary
	if delivery.ref != CONTRACT_ID or delivery.actor != seller or delivery.station != YARD \
		or delivery.item != COMPONENT or delivery.quantity != CONTRACT_QTY or delivery.action not in [&"sell", &"delivery"] \
		or delivery.gross != receipt.gross or delivery.tax != receipt.tax or delivery.net != receipt.net:
		return Callable()
	# 托管是单笔专户。仅余额为零也可能是退款；核对本次实际支出的收款方与金额。
	var paid_to := {}
	for row: Dictionary in s.ledger.history.get(CONTRACT_ACCOUNT, []):
		if row.src != CONTRACT_ACCOUNT or row.ref != CONTRACT_ID:
			break
		var recipient := String(row.dst)
		paid_to[recipient] = int(paid_to.get(recipient, 0)) + int(row.amount)
	var r := s.governance.region(YARD_WELL)
	if not r or r.kind != RegionalState.Authority.GOVERNMENT or r.term != procurement_term:
		return Callable()
	var due := s.governance.quote_sale(s, YARD_WELL, CONTRACT_TOTAL)
	if receipt.snapshot() != due.snapshot():
		return Callable()
	var expected := {String(seller): due.net}
	if due.retained > 0:
		expected[due.treasury] = int(expected.get(due.treasury, 0)) + due.retained
	if paid_to != expected:
		return Callable()
	procurement = Procurement.FULFILLED
	shipment_ref = ""
	procurement_seller = seller
	procurement_receipt = receipt.snapshot()
	r.procurement_deliveries += 1
	s.reputation.public_contract(s,r.holder,seller,true,CONTRACT_ID)
	return _notify_delivery.bind(s)


func _notify_delivery(s: UniverseState) -> void:
	s.well_changed.emit(YARD_WELL,UniverseState.Change.INFO)
	s.tablet.messages.economy_receipt(s,CONTRACT_ID,"公共采购已验收","双潮转运站 · 港务补给服务 +1")
