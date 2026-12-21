class_name CivilianRefinery
extends RefCounted

const SOURCE := &"shepherd"
const DEST := &"silver_ring"
const FEED := &"fusion_feedstock"
const FUEL := &"fusion_cell"
const ORE := &"red_iron_ore"
const CAPACITY := 420
const RATE := 4

var reserve := CAPACITY
var harvested := 0
var batch := IndustryOrder.new(DEST,{FEED:2,ORE:1},FUEL,3,1)
var last_cycle := 0

func _reply(ok: bool,reason: String) -> Dictionary:
	return {"ok":ok,"reason":reason}

## 下一批原料按牧神与赤铁公开买入价估算，再加一次真实航费作为周转下限。
func replenishment(s: UniverseState) -> Dictionary:
	var feed_market := s.market_for(SOURCE)
	var ore_market := s.market_for(&"red_iron_station")
	var feed_unit := feed_market.buy_price(FEED) if feed_market and feed_market.has_commodity(FEED) else 0
	var ore_unit := ore_market.buy_price(ORE) if ore_market and ore_market.has_commodity(ORE) else 0
	var inputs := feed_unit*2 + ore_unit
	var turnover := EnterpriseService.FARE
	return {"feed_unit":feed_unit,"ore_unit":ore_unit,"inputs":inputs,"turnover":turnover,
		"required":inputs+turnover}

## 银环出厂批次只接受实际到料、具名买方与在站值守船；报价不改库存、账本或产权。
func factory_quote(s: UniverseState, company: StringName, ship_id: StringName) -> Dictionary:
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	var plan := s.civic_affairs.plans.get(company) as CivicDutyPlan
	var market := s.market_for(DEST)
	var co := s.enterprise.company(s,company)
	var seller := s.get_station_operator(DEST)
	if not co or co.manager!="player" or not ship or ship.company!=company:
		return _reply(false,"只有当值经理可为本企业货船办理出厂交接")
	if not ship or ship.phase!=ConvoyState.Phase.DOCKED or ship.station!=DEST or ship.well!=s.station_well(DEST):
		return _reply(false,"货船须实际停靠银环能源站")
	if not plan or not plan.enabled or plan.ship!=ship_id:
		return _reply(false,"须先为该船登记合法值守班表")
	if plan.held!=0:
		return _reply(false,"本班受控库存尚有 %d 组电池，先完成实耗再下新批次" % plan.held)
	if s.current_well_id!=s.station_well(DEST) or s.docked_station_id!=DEST:
		return _reply(false,"须本人实际停靠银环交付原料，不能远程调用旧库存")
	if s.cargo_qty(FEED)<2 or s.cargo_qty(ORE)<1:
		return _reply(false,"本人货舱须有实际到货的 2 组牧神原料和 1 组矿石；公共旧库存不计")
	if not market or not market.has_commodity(FUEL):
		return _reply(false,"银环电池报价不可用")
	if seller.is_empty() or seller==company:
		return _reply(false,"买卖双方同账户不形成市场收入，不能按出厂销售结算")
	var stock := market.stock_of(FUEL)
	var gross := 0
	for i in batch.quantity:
		gross += market.buy_price_at_stock(FUEL,stock+i)
	var quote := s.governance.quote_sale(s,s.station_well(DEST),gross)
	if not quote.ok or quote.gross<1 or quote.net<1:
		return _reply(false,"银环出厂报价无效")
	var unit := ceili(float(gross)/batch.quantity)
	if unit>plan.cap:
		return _reply(false,"每组织出价 %d Cr 超出值守授权上限 %d Cr" % [unit,plan.cap])
	var reserve := s.enterprise.reserve(s,co)
	if s.ledger.cash(company)-gross<reserve:
		return _reply(false,"付款后不足经营准备金 %d Cr" % reserve)
	var next := replenishment(s)
	var margin := quote.net-int(next.required)
	return {"ok":true,"reason":"报价有效：%d 组电池，毛额 %d Cr，税 %d Cr，实收 %d Cr" % [
		batch.quantity,quote.gross,quote.tax,quote.net],"quote":quote,"gross":quote.gross,
		"tax":quote.tax,"net":quote.net,"unit":unit,"reserve":reserve,
		"available":s.ledger.cash(company)-reserve,"seller":seller,
		"next_feed_unit":next.feed_unit,"next_ore_unit":next.ore_unit,
		"next_inputs":next.inputs,"turnover":next.turnover,"next_required":next.required,
		"margin":margin,"covers_next":margin>=0}

func buy_factory_batch(s: UniverseState, actor: StringName, company: StringName, ship_id: StringName) -> Dictionary:
	if actor!=&"player":
		return _reply(false,"只有玩家本人可确认具名企业出厂付款")
	var q := factory_quote(s,company,ship_id)
	if not q.ok:
		return q
	var quote := q.quote as RegionalSaleQuote
	var market := s.market_for(DEST)
	var plan := s.civic_affairs.plans.get(company) as CivicDutyPlan
	var seller := StringName(q.seller)
	var ref := "refinery/private/%d" % (s.ledger.sequence+1)
	var rows := []
	var contexts := []
	var seller_company := s.enterprise.company(s,seller)
	var seller_context := s.enterprise.manager_context(s,seller_company,"银环精炼出厂销售") \
		if seller_company else s.actor_context("", "银环精炼出厂结算")
	s.governance.append_payment(rows,quote,DEST,seller,ref,"银环电池出厂批次",s,seller_context,contexts,String(company))
	if not s.ledger.batch(rows,"",contexts):
		return _reply(false,"出厂付款未入账；原料、库存和产权未动")
	var feed_left := s.cargo_qty(FEED)-2
	if feed_left==0: s.cargo.erase(FEED)
	else: s.cargo[FEED] = feed_left
	var ore_left := s.cargo_qty(ORE)-1
	if ore_left==0: s.cargo.erase(ORE)
	else: s.cargo[ORE] = ore_left
	s._sync_cargo_quests()
	s.governance.record_private_tax(s,quote)
	s.supply.note_private_refinery(s,ref,{FEED:2,ORE:1},FUEL,batch.quantity,company,seller,quote)
	plan.held += batch.quantity
	plan.home = DEST
	plan.price_paid = ceili(float(quote.gross)/batch.quantity)
	plan.note = "银环出厂批次 %s 已交付 %d 组受控电池；付款 %d Cr，未进入公共库存" % [
		ref,batch.quantity,quote.gross]
	s.market_changed.emit()
	return {"ok":true,"reason":plan.note,"ref":ref,"gross":quote.gross,"tax":quote.tax,
		"net":quote.net,"quantity":batch.quantity,"held":plan.held,
		"next_inputs":q.next_inputs,"turnover":q.turnover,"next_required":q.next_required,
		"margin":q.margin,"covers_next":q.covers_next}

func configure(s: UniverseState) -> void:
	var source := s.market_for(SOURCE)
	var target := s.market_for(DEST)
	if source and not source.has_commodity(FEED):
		source.configure_entry(FEED,s.commodities[FEED].base_price,12,12,0.70)
	if target and not target.has_commodity(FEED):
		target.configure_entry(FEED,s.commodities[FEED].base_price,0,22,1.45)

func advance(s: UniverseState, cycle: int) -> void:
	if cycle<=last_cycle: return
	last_cycle = cycle
	var source := s.market_for(SOURCE)
	if source and source.has_commodity(FEED):
		var units := mini(reserve,mini(RATE,maxi(0,2*source.target_stock_of(FEED)-source.stock_of(FEED))))
		source.entries[FEED].stock += units
		harvested += units
		reserve -= units
	var target := s.market_for(DEST)
	if target:
		if batch.stage==IndustryOrder.Stage.COMPLETE:
			batch.stage = IndustryOrder.Stage.MATERIALS
		var before := batch.stage
		if batch.advance(target,cycle,target.stock_of(FUEL)+batch.quantity<=2*target.target_stock_of(FUEL)):
			target.entries[FUEL].stock += batch.quantity
			s.supply.note_processing(s,batch,true)
		elif before==IndustryOrder.Stage.MATERIALS and batch.stage==IndustryOrder.Stage.BUILDING:
			s.supply.note_processing(s,batch,false)
