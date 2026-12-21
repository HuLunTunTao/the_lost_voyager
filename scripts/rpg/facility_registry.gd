class_name FacilityRegistry
extends RefCounted

## 试点产权仅指工厂地上资产。站点经营属市场运营方，地区属法定辖区，本登记不会修改两者。
const ASSETS := {
	&"forge_station":{"seed_owner":&"red_iron_mining","minimum":800,"label":"三叉冶炼厂房","transferable":false},
	&"silver_ring":{"seed_owner":&"qiming_commerce","minimum":950,"label":"银环民用精炼装置","transferable":false},
}

var titles: Dictionary = {}
var offers: Array[FacilityOffer] = []
var next_id := 1

func setup(s: UniverseState) -> void:
	for station in ASSETS:
		if titles.has(station) or not s.get_station(station): continue
		var title := FacilityTitle.new()
		title.station = station
		title.owner = ASSETS[station].seed_owner
		titles[station] = title

func _result(ok: bool,msg: String) -> Dictionary:
	return {"ok":ok,"reason":msg}

func can_sign(s: UniverseState, org: StringName) -> bool:
	var government := s.governance.governments.get(org) as GovernmentState
	if government: return government.leader==&"player"
	var company := s.enterprise.company(s,org)
	return company!=null and company.manager=="player" and s.governance.majority(s,org)

func transfer_open(station: StringName) -> bool:
	return bool(ASSETS.get(station,{}).get("transferable",true))

func protected_reason() -> String:
	return "当前 MVP 不开放该资产产权过户：产权不等于运营权或治权。在再出售、经营授权和停用柜台规则齐备前，登记台只提供只读信息。"

func buyers(s: UniverseState, station: StringName) -> Array[StringName]:
	var out: Array[StringName] = []
	var title := titles.get(station) as FacilityTitle
	if not title or not transfer_open(station) or can_sign(s,title.owner): return out
	for group: Dictionary in [s.governance.governments,s.equity.companies]:
		for id in group:
			if can_sign(s,id) and id!=title.owner: out.append(StringName(id))
	return out

func current(station: StringName) -> FacilityOffer:
	for offer in offers:
		if offer.station==station: return offer
	return null

func _capital(s: UniverseState, org: StringName) -> RegionalState:
	var govt := s.governance.governments.get(org) as GovernmentState
	if not govt: return null
	var region := s.governance.region(govt.capital)
	return region if region and region.holder==org else null

func _wallet(s: UniverseState, org: StringName) -> String:
	if s.governance.governments.has(org):
		var capital := _capital(s,org)
		return capital.treasury if capital else ""
	return String(org) if s.ledger.balances.has(org) else ""

func available(s: UniverseState, org: StringName) -> int:
	var company := s.enterprise.company(s,org)
	var reserve := s.enterprise.reserve(s,company) if company else 30
	return maxi(0,s.ledger.cash(_wallet(s,org))-reserve)

## No title settlement may strand physical stock that belongs to the incumbent private producer.
func title_transfer_block(s: UniverseState,site: StringName) -> String:
	var manufacturing := s.forge_commerce
	if not transfer_open(site):
		if site==ForgeCommerce.STATION and (not manufacturing.owned_inputs.is_empty() or manufacturing.owned_output>0) \
				and not manufacturing.authorized(s):
			return "原企业已付款的批次因历史产权或运营条件不符而暂停。本登记不会改回产权、移交库存或退款。%s" % protected_reason()
		return protected_reason()
	if site!=ForgeCommerce.STATION:
		return ""
	if manufacturing.owned_inputs.is_empty() and manufacturing.owned_output<=0:
		return ""
	if not manufacturing.authorized(s):
		return "原企业已付款的批次因产权或运营条件不符而暂停。本登记不会改回产权、移交库存或退款。"
	return "原企业仍持有已付款原料或未售成品。私有批次全部交付后，才可办理厂房过户。"


func purchase_offer(s: UniverseState,actor: StringName,site: StringName,buyer: StringName,amount: int) -> Dictionary:
	var title := titles.get(site) as FacilityTitle
	if actor!=&"player" or not s.get_station(site) or not title or not buyers(s,site).has(buyer):
		return _result(false,protected_reason() if not transfer_open(site) else "只有可代表买方且无角色冲突者可以递交书面收购")
	var blocked := title_transfer_block(s,site)
	if not blocked.is_empty():
		return _result(false,blocked)
	var existing := current(site)
	if existing and existing.active():
		return _result(false,"还有未关闭的产权报价")
	if amount<1 or amount>6000 or available(s,buyer)<amount:
		return _result(false,"补偿超出上限或买方资金不足")
	var item := FacilityOffer.new()
	item.id = next_id
	next_id += 1
	item.station = site
	item.seller = title.owner
	item.buyer = buyer
	item.awaiting = title.owner
	item.title_serial = title.serial
	item.compensation = amount
	item.answer_at = s.clock.cycle+2
	item.deadline = s.clock.cycle+10
	item.note = "发给登记产权人，等待自愿答复；尚未扣款"
	offers.push_front(item)
	if offers.size()>30: offers.pop_back()
	s.market_changed.emit()
	return _result(true,item.note)

func _close(s: UniverseState,item: FacilityOffer,phase: int,msg: String) -> Dictionary:
	item.status = phase
	item.revised += 1
	item.note = msg
	s.market_changed.emit()
	return _result(phase==FacilityOffer.Status.TRANSFERRED or phase==FacilityOffer.Status.REJECTED,msg)

func respond(s: UniverseState,actor: StringName,site: StringName,id: int,revision: int,accept: bool) -> Dictionary:
	var item := current(site)
	if actor!=&"player" or not item or item.id!=id or item.revised!=revision or not item.active() 			or not can_sign(s,item.awaiting) or can_sign(s,item.seller if item.awaiting==item.buyer else item.buyer):
		return _result(false,"报价或答复权已无效")
	if not transfer_open(item.station):
		return _close(s,item,FacilityOffer.Status.REJECTED,protected_reason())
	if not accept:
		return _close(s,item,FacilityOffer.Status.REJECTED,"拒绝民用产权条款；原所有权和运营保持不变")
	return _transfer(s,item)

func _transfer(s: UniverseState,item: FacilityOffer) -> Dictionary:
	if not transfer_open(item.station):
		return _close(s,item,FacilityOffer.Status.REJECTED,protected_reason())
	var blocked := title_transfer_block(s,item.station)
	if not blocked.is_empty():
		return _result(false,blocked)
	var title := titles.get(item.station) as FacilityTitle
	if not title or not s.get_station(item.station) or title.serial!=item.title_serial or title.owner!=item.seller 			or not can_sign(s,item.buyer) or can_sign(s,item.seller) or s.clock.cycle>=item.deadline 			or available(s,item.buyer)<item.compensation:
		return _result(false,"产权版本、签署资格或补偿资金失效；未过户")
	var src := _wallet(s,item.buyer)
	var dst := _wallet(s,item.seller)
	if src.is_empty() or dst.is_empty() or src==dst or not s.ledger.transfer(src,dst,item.compensation,
			"民用产权转让补偿",item.case_ref(),s.governance.account_context(s,src,"双方确认自愿资产转让")):
		return _result(false,"补偿入账失败；未过户")
	var left := _capital(s,item.buyer)
	var right := _capital(s,item.seller)
	if left: left.activity.facility_paid += item.compensation
	if right: right.activity.facility_received += item.compensation
	title.owner = item.buyer
	title.serial += 1
	title.date = s.clock.cycle
	title.source = item.case_ref()
	s.reputation.record(s,item.seller,item.buyer,5,"按约支付产权转让补偿",item.case_ref())
	return _close(s,item,FacilityOffer.Status.TRANSFERRED,"产权登记完成；原站点经营方、治权、市场与项目库存不变")

func advance(s: UniverseState) -> void:
	for item in offers:
		if not item.active(): continue
		var title := titles.get(item.station) as FacilityTitle
		if not transfer_open(item.station):
			_close(s,item,FacilityOffer.Status.EXPIRED,protected_reason())
		elif s.clock.cycle>=item.deadline or not title or not s.get_station(item.station) or title.serial!=item.title_serial:
			_close(s,item,FacilityOffer.Status.EXPIRED,"报价到期或站点不可登记，未过户")
		# Defer a pending NPC answer while the private stock is held; the original deadline still applies.
		elif title_transfer_block(s,item.station).is_empty() and s.clock.cycle>=item.answer_at \
				and item.awaiting==item.seller and not can_sign(s,item.seller):
			var minimum := int(ASSETS[item.station].minimum)
			if item.compensation>=minimum:
				var result := _transfer(s,item)
				if not result.ok: _close(s,item,FacilityOffer.Status.EXPIRED,result.reason)
			elif item.compensation*2>=minimum:
				item.compensation = minimum
				item.revised += 1
				item.awaiting = item.buyer
				item.status = FacilityOffer.Status.COUNTER
				item.note = "产权人私权不变；已公开新的补偿条件"
				s.market_changed.emit()
			else:
				_close(s,item,FacilityOffer.Status.REJECTED,"产权人拒绝补偿，未发生任何资产变更")
