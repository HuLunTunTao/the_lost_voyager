class_name ForgeCommerce
extends RefCounted

## 三叉私有制造柜台。采购、物权、产成品及实收限制在这个订单，不触碰大众市场库存。
const STATION := CivilianSupply.PLANT
const WELL := &"amber_forge"
const OWNER := &"red_iron_mining"
const EARNED := "enterprise:red_iron_mining:forge_reinvestment"
const ORE := CivilianSupply.ORE
const CELL := CivilianSupply.POWER
const OUTPUT := CivilianSupply.COMPONENT
const INPUTS := {ORE:3,CELL:1}
const OUTPUT_QTY := 3
const BUILD_TICKS := 2
const MARKUP_BPS := 1000
const MAX_INPUT := 2500
const MAX_BATCHES := 1000000

enum Phase { INPUTS, PROCESSING, PRODUCT }

var phase := Phase.INPUTS
var batch := 0
var due := 0
var input_cost := 0
var owned_inputs: Dictionary = {}
var owned_output := 0
var earned_total := 0
var reinvested_total := 0
var last_input: Dictionary = {}
var last_sale: Dictionary = {}

func setup(s: UniverseState) -> bool:
	return s.ledger.open(EARNED)

func authorized(s: UniverseState) -> bool:
	var title := s.facilities.titles.get(STATION) as FacilityTitle
	var co := s.equity.companies.get(OWNER) as CompanyState
	return title != null and title.owner==OWNER and s.get_station_operator(STATION)==OWNER and co!=null \
		and not co.managed and co.manager.is_empty() and s.station_well(STATION)==WELL \
		and s.ledger.balances.has(OWNER) and s.ledger.balances.has(EARNED)

func _accessible(s: UniverseState) -> bool:
	var port := s.station_in(WELL,STATION)
	return authorized(s) and port!=null and port.dockable and s.current_well_id==WELL and s.docked_station_id==STATION

func valid_amounts(q: RegionalSaleQuote) -> bool:
	return q.ok and q.gross>0 and q.net>0

static func _fail(code: StringName, message: String) -> Dictionary:
	return {"ok":false,"code":code,"reason":message}

func _signature(s: UniverseState, direction: StringName, q: RegionalSaleQuote, detail: Array) -> Array:
	var title := s.facilities.titles[STATION] as FacilityTitle
	return [direction,batch,phase,s.clock.cycle,title.serial] + q.signature() + detail

## 续批预算只展示当前实物市场的参考买入合同额，不预订下一批报价。
func replacement_input_bid(s: UniverseState) -> Dictionary:
	var market := s.market_for(STATION)
	if not market or not market.has_commodity(ORE) or not market.has_commodity(CELL): return {}
	var ore := int(market.preview_trade(ORE,INPUTS[ORE],false).total)
	var cell := int(market.preview_trade(CELL,INPUTS[CELL],false).total)
	return {"ore":ore,"cell":cell,"gross":ore+cell}

func input_quote(s: UniverseState) -> Dictionary:
	if not _accessible(s): return _fail(&"berth","须实际停靠三叉，且原运营方与设施产权须仍然有效。")
	if phase!=Phase.INPUTS: return _fail(&"busy","前批仍在制造或尚未交付，不重复领料。")
	if batch>=MAX_BATCHES: return _fail(&"limit","批号已满，柜台暂停。")
	var bid := replacement_input_bid(s)
	if bid.is_empty(): return _fail(&"market","原料的现行参照报价无法取得。")
	var ore: int = bid.ore
	var cell: int = bid.cell
	var receipt := s.governance.quote_sale(s,WELL,int(bid.gross))
	if not valid_amounts(receipt) or receipt.gross>MAX_INPUT: return _fail(&"price","原料报价超出本批订单限额。")
	var co := s.equity.companies[OWNER] as CompanyState
	var retained := s.enterprise.reserve(s,co)
	var payer := String(OWNER) if batch==0 else EARNED
	var raw_balance := s.ledger.cash(payer)
	var spendable := maxi(0,raw_balance-retained) if batch==0 else raw_balance
	if batch>0 and s.ledger.cash(OWNER)<retained: spendable = 0
	var has_inputs := s.cargo_qty(ORE)>=int(INPUTS[ORE]) and s.cargo_qty(CELL)>=int(INPUTS[CELL])
	var full := has_inputs and spendable>=receipt.gross
	var message := ""
	var code: StringName = &"ready"
	if not has_inputs:
		code = &"cargo"
		message = "货舱须有 3 组原矿与 1 组电池。"
	elif spendable<receipt.gross:
		code = &"cash"
		message = ("普通公司账户未留足既有经营准备金。" if s.ledger.cash(OWNER)<retained else
			"留足普通经营准备金后，首批预算不足。" if batch==0 else "已实收不足，不从开局经营资金续批。")
	return {"ok":full,"code":code,"reason":message,"receipt":receipt,"ore":ore,"cell":cell,"balance":raw_balance,
		"spendable":spendable,"retained":retained,"payer":payer,
		"signature":_signature(s,&"inputs",receipt,[ore,cell,payer,s.cargo_qty(ORE),s.cargo_qty(CELL)])}

func product_quote(s: UniverseState) -> Dictionary:
	if not _accessible(s): return _fail(&"berth","须实际停靠三叉，且原运营方与设施产权须仍然有效。")
	if phase!=Phase.PRODUCT or owned_output!=OUTPUT_QTY or input_cost<1:
		return _fail(&"stock","本柜台没有已验收、可独立交付的私有零件。")
	var def := s.commodities.get(OUTPUT) as CommodityDef
	if not def: return _fail(&"stock","零件商品登记暂不可用。")
	var minimum := input_cost + maxi(1,ceili(float(input_cost*MARKUP_BPS)/10000.0))
	var rate := s.governance.basis_points(WELL)
	var gross := ceili(10000.0*minimum/float(10000-rate))
	# 税额四舍五入时选可覆盖成本和公开附加价的最低实际总额。
	if (gross-1)-GovernanceService.portion(gross-1,rate,true)>=minimum: gross -= 1
	var receipt := s.governance.quote_sale(s,WELL,gross)
	if not valid_amounts(receipt): return _fail(&"price","无法结算本批成交价。")
	var space := def.cargo_volume*OUTPUT_QTY
	var code: StringName = &"ready"
	var message := ""
	if s.free_cargo()<space:
		code = &"space"
		message = "玩家货舱空间不足。"
	elif s.credits<receipt.gross:
		code = &"cash"
		message = "玩家实有信用点不足。"
	return {"ok":code==&"ready","code":code,"reason":message,"receipt":receipt,"cost":input_cost,
		"signature":_signature(s,&"product",receipt,[owned_output,input_cost])}

func accept_inputs(s: UniverseState, expected: Array) -> Dictionary:
	var q := input_quote(s)
	if not q.ok: return _fail(q.code,q.reason)
	if expected.is_empty() or q.signature!=expected: return _fail(&"stale","原料、税率或批号已变化，请重新查看确认单。")
	var receipt := q.receipt as RegionalSaleQuote
	var reference := "forge/private/%d/inputs" % (batch+1)
	var rows: Array = []
	var contexts: Array = []
	s.governance.append_payment(rows,receipt,STATION,&"player",reference,"三叉私有批次 · 原料实收",s,
		s.governance.account_context(s,String(OWNER),"原料采购合同"),contexts,String(q.payer))
	if not s.ledger.batch(rows,"",contexts): return _fail(&"ledger","付款未入账，货舱未动。")
	for item in INPUTS:
		var left := s.cargo_qty(item)-int(INPUTS[item])
		if left==0: s.cargo.erase(item)
		else: s.cargo[item] = left
	if batch>0: reinvested_total += receipt.gross
	batch += 1
	input_cost = receipt.gross
	owned_inputs = INPUTS.duplicate()
	owned_output = 0
	phase = Phase.PROCESSING
	due = s.clock.cycle+BUILD_TICKS
	last_input = _invoice(s,receipt,reference,String(q.payer),&"player")
	s.governance.record_private_tax(s,receipt)
	s._sync_cargo_quests()
	s.market_changed.emit()
	return {"ok":true,"reason":"已支付原料货款并封存公司批料。","receipt":last_input.duplicate()}

func advance(s: UniverseState, cycle: int) -> void:
	# 产权或运营权改变则暂停：原批次仍归原付款人，不交给新产权方。
	if phase!=Phase.PROCESSING or cycle<due or not authorized(s): return
	owned_inputs.clear()
	owned_output = OUTPUT_QTY
	due = 0
	phase = Phase.PRODUCT
	# EconomySimulation 在本周期末统一刷新市场视图，不改变普通市场记录。

func deliver_output(s: UniverseState, expected: Array) -> Dictionary:
	var q := product_quote(s)
	if not q.ok: return _fail(q.code,q.reason)
	if expected.is_empty() or q.signature!=expected: return _fail(&"stale","买方货舱、税率或批号已变化，请重新查看确认单。")
	var receipt := q.receipt as RegionalSaleQuote
	var reference := "forge/private/%d/product" % batch
	var rows: Array = []
	var contexts: Array = []
	var consent := s.actor_context("player","确认购买企业自产件")
	s.governance.append_payment(rows,receipt,STATION,OWNER,reference,"三叉私有批次 · 成品交付",s,consent,contexts,"player")
	# 先让实收归公司；同一原子分录从普通账户划入该企业的实收专账。未曾产生成本的开局金不能进入。
	rows.append([String(OWNER),EARNED,receipt.net,"三叉私有批次 · 实收留存",reference])
	contexts.append(s.governance.account_context(s,String(OWNER),"专用于下一批原料采购"))
	if not s.ledger.batch(rows,"",contexts): return _fail(&"ledger","付款未入账，货物未交付。")
	s.cargo[OUTPUT] = s.cargo_qty(OUTPUT)+owned_output
	earned_total += receipt.net
	last_sale = _invoice(s,receipt,reference,"player",OWNER)
	s.governance.record_private_tax(s,receipt)
	owned_output = 0
	input_cost = 0
	phase = Phase.INPUTS
	s.market_changed.emit()
	return {"ok":true,"reason":"已交付企业私有零件；实收记入再采购专账。","receipt":last_sale.duplicate()}

func _invoice(s: UniverseState,q: RegionalSaleQuote,reference: String,source: String,recipient: StringName) -> Dictionary:
	return {"batch":batch,"cycle":s.clock.cycle,"ref":reference,"from":source,"to":recipient,
		"gross":q.gross,"tax":q.tax,"net":q.net}

func _valid_invoice(row: Dictionary, prefix: String, buyer: String, seller: StringName, clock: int) -> bool:
	if row.size()!=8 or not row.get("batch") is int or not row.get("cycle") is int or not row.get("gross") is int \
			or not row.get("tax") is int or not row.get("net") is int:
		return false
	return row.batch>0 and row.batch<=batch and row.cycle>=0 and row.cycle<=clock \
		and row.get("ref")==("forge/private/%d/" % row.batch)+prefix and row.get("from")==buyer and row.get("to")==seller \
		and row.gross>=1 and row.gross<=MAX_INPUT*2 and row.net>0 and row.tax>=0 and row.net+row.tax==row.gross

func valid_state(s: UniverseState) -> bool:
	if not s.ledger.balances.has(EARNED) or s.ledger.cash(EARNED)!=earned_total-reinvested_total \
			or batch<0 or batch>MAX_BATCHES or earned_total<0 or earned_total>MAX_BATCHES*MAX_INPUT*2 \
			or reinvested_total<0 or reinvested_total>earned_total or phase not in [Phase.INPUTS,Phase.PROCESSING,Phase.PRODUCT]:
		return false
	if batch==0:
		return phase==Phase.INPUTS and due==0 and input_cost==0 and owned_inputs.is_empty() and owned_output==0 \
			and earned_total==0 and reinvested_total==0 and last_input.is_empty() and last_sale.is_empty()
	if not _valid_invoice(last_input,"inputs",String(OWNER) if batch==1 else EARNED,&"player",s.clock.cycle) \
			or last_input.batch!=batch or last_input.gross>MAX_INPUT:
		return false
	var last_closed := batch-int(phase!=Phase.INPUTS)
	if last_closed==0:
		if not last_sale.is_empty() or earned_total!=0: return false
	elif not _valid_invoice(last_sale,"product","player",OWNER,s.clock.cycle) or last_sale.batch!=last_closed \
			or earned_total<last_sale.net:
		return false
	if phase==Phase.INPUTS:
		return input_cost==0 and due==0 and owned_inputs.is_empty() and owned_output==0 and last_sale.cycle>=last_input.cycle
	if input_cost!=last_input.gross:
		return false
	if phase==Phase.PROCESSING:
		return due==last_input.cycle+BUILD_TICKS and owned_inputs==INPUTS and owned_output==0
	return due==0 and owned_inputs.is_empty() and owned_output==OUTPUT_QTY
