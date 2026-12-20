class_name FacilityRelief
extends RefCounted

## 仅限本作对银环在册民用设施的一次有偿维护窗口。它既不接管运营也不更改产权或治权。
const SITE := &"silver_ring"
const WELL := &"mirror_sea"
const MATERIAL := CivilianRefinery.FUEL
const RESERVE := 30
var cases: Array[FacilityReliefCase] = []
var next_id := 1
var served_episode := 0
var units_used := 0

func current() -> FacilityReliefCase:
	return cases.front() if not cases.is_empty() else null

func _answer(ok: bool, text: String) -> Dictionary:
	return {"ok":ok,"reason":text}

func qualified(s: UniverseState) -> bool:
	var territory := s.governance.region(WELL)
	var title := s.facilities.titles.get(SITE) as FacilityTitle
	if not territory or not territory.recognized or territory.kind!=RegionalState.Authority.GOVERNMENT \
			or not title or not s.public_security.qualified(s,territory.holder):
		return false
	for party in PublicSecurityOrder.PARTIES:
		if party!=territory.holder and s.public_security.qualified(s,party): return false
	var operator := s.get_station_operator(SITE)
	var firm := s.enterprise.company(s,operator)
	return not s.facilities.can_sign(s,title.owner) and (not firm or firm.manager!="player")

func _cause(s: UniverseState, territory: RegionalState) -> bool:
	var watch := s.enclave_watch
	return watch.stage==EnclaveWatch.Stage.RELIEVED and watch.approved_by==territory.holder and watch.episode>served_episode

func _still_current(s: UniverseState, item: FacilityReliefCase) -> bool:
	var territory := s.governance.region(WELL)
	var title := s.facilities.titles.get(SITE) as FacilityTitle
	return territory!=null and title!=null and territory.recognized and territory.holder==item.authority \
			and territory.term==item.period and title.serial==item.title_serial and title.owner==item.owner \
			and s.get_station_operator(SITE)==item.operator and s.get_station(SITE)!=null and qualified(s)

func _publish(s: UniverseState,item: FacilityReliefCase,stage: int,message: String) -> Dictionary:
	item.phase = stage
	item.version += 1
	item.note = message
	s.market_changed.emit()
	return _answer(true,message)

func file(s: UniverseState,actor: StringName,intended: int) -> Dictionary:
	var old := current()
	var territory := s.governance.region(WELL)
	var title := s.facilities.titles.get(SITE) as FacilityTitle
	var market := s.market_for(SITE)
	if actor!=&"player" or not qualified(s) or (old and old.pending()) or not territory or not _cause(s,territory) \
			or not market or market.stock_of(MATERIAL)<1:
		return _answer(false,"须本地独立公共协调权、由本方核验的现场报告、登记完整的场站和可供使用的一组电池。")
	if intended<1 or intended>500 or s.ledger.cash(territory.treasury)<intended+RESERVE:
		return _answer(false,"补偿必须在 1～500 Cr 且留足账面公共准备金。")
	var remedy := FacilityReliefCase.new()
	remedy.id = next_id
	next_id += 1
	remedy.owner = title.owner
	remedy.operator = market.company_id
	remedy.authority = territory.holder
	remedy.period = territory.term
	remedy.title_serial = title.serial
	remedy.event = s.enclave_watch.episode
	remedy.offered = intended
	remedy.floor = market.buy_price(MATERIAL)+10
	remedy.review = s.clock.cycle+3
	remedy.deadline = s.clock.cycle+12
	remedy.note = "已向产权人和经营者送达：只审查本次公共维护的一组电池；未生效、未付款，也不变更法定权属。"
	cases.push_front(remedy)
	if cases.size()>24: cases.pop_back()
	s.market_changed.emit()
	return _answer(true,remedy.note)

func respond(s: UniverseState,actor: StringName,id: int,version: int,action: StringName,amount: int = 0) -> Dictionary:
	var item := current()
	if actor!=&"player" or not item or item.id!=id or item.version!=version or not item.pending() \
			or not _still_current(s,item) or s.clock.cycle>=item.deadline:
		return _answer(false,"告知、权限、设施登记版本或期限不符；没有扣款或行动。")
	if action==&"withdraw":
		return _publish(s,item,FacilityReliefCase.Phase.WITHDRAWN,"公共申请人撤回；不扣款、不改变库存或权属。")
	if action==&"counter" and item.phase==FacilityReliefCase.Phase.CONTESTED:
		var territory := s.governance.region(WELL)
		if amount<item.floor or amount>500 or s.ledger.cash(territory.treasury)<amount+RESERVE:
			return _answer(false,"不能跳过异议：修订补偿低于审查条件或政府没有足够预算。")
		item.offered = amount
		item.review = s.clock.cycle+2
		return _publish(s,item,FacilityReliefCase.Phase.NOTICE,"修订条件重新送达，须等待同一独立审查。")
	if action==&"apply" and item.phase==FacilityReliefCase.Phase.APPROVED:
		return _perform(s,item)
	return _answer(false,"审查未通过；没有立即执行维护。")

func _perform(s: UniverseState, item: FacilityReliefCase) -> Dictionary:
	var territory := s.governance.region(WELL)
	var market := s.market_for(SITE)
	if not market or market.company_id!=item.operator or market.stock_of(MATERIAL)<1 \
			or s.ledger.cash(territory.treasury)<item.offered+RESERVE:
		return _answer(false,"实物不在库或预算已不足；没有付款也没有使用。")
	if not s.ledger.transfer(territory.treasury,String(item.operator),item.offered,
			"公域维护依法补偿",item.receipt_ref(),s.governance.region_authority_context(s,WELL,"已告知、异议处理及独立审查")):
		return _answer(false,"补偿没有入账；不执行公共维护。")
	territory.activity.facility_paid += item.offered
	market.entries[MATERIAL].stock -= 1
	item.paid = item.offered
	served_episode = item.event
	units_used += 1
	s.public_security.pressure = maxi(0,s.public_security.pressure-5)
	return _publish(s,item,FacilityReliefCase.Phase.APPLIED,"一组电池用于公域设备维护，实际补偿已付给经营者；产权、运营和治权保持不变。")

func advance(s: UniverseState) -> void:
	var item := current()
	if not item or not item.pending(): return
	if not _still_current(s,item):
		_publish(s,item,FacilityReliefCase.Phase.INVALID,"登记主体、权限或辖区任期变化，告知失效且没有执行。")
	elif s.clock.cycle>=item.deadline:
		_publish(s,item,FacilityReliefCase.Phase.EXPIRED,"审查期限届满；原库存、余额和三类权利保持。")
	elif item.phase==FacilityReliefCase.Phase.NOTICE and s.clock.cycle>=item.review:
		if item.offered<item.floor:
			_publish(s,item,FacilityReliefCase.Phase.CONTESTED,"场站经营方提出异议；独立记录的一组实物供给及维护补偿不足，须修订或撤回。")
		else:
			_publish(s,item,FacilityReliefCase.Phase.APPROVED,"产权人与经营者告知期结束，独立审查承认该项有偿维护条件；等待明确执行。")
