class_name JurisdictionDisputes
extends RefCounted

## ISA 民事交接试点。谈崩、到期或破坏资格均不改变治权，更不派军或改动企业/工厂资产。
const WELL := GovernanceService.RIM
const MAX_FEE := 3000
const MIN_SERVICE := 3
const MAX_SERVICE := 20
const CIVIC_FARE := 2
const NPC_ACCEPT_MIN := 160
const NPC_ACCEPT_SUPPORT := 6
const NPC_COUNTER_MIN := 60
const ANSWER_DELAY := 2
const WINDOW := 10
const ACCOUNT := "escrow:civilian_handover"
const LIMIT := 20

var cases: Array[JurisdictionCase] = []
var next_id := 1

func _result(ok: bool,text: String) -> Dictionary:
	return {"ok":ok,"reason":text}

func setup(s: UniverseState) -> void:
	s.ledger.open(ACCOUNT)

func current(well: StringName) -> JurisdictionCase:
	if well != WELL or cases.is_empty():
		return null
	return cases.front()

func represents(s: UniverseState, org: StringName) -> bool:
	var govt := s.governance.governments.get(org) as GovernmentState
	if govt:
		return govt.leader == &"player"
	return s.equity.companies.has(org) and s.governance.majority(s,org)

func participants(s: UniverseState, well: StringName) -> Array[StringName]:
	var out: Array[StringName] = []
	var r := s.governance.region(well)
	if well != WELL or not r or not r.recognized:
		return out
	if represents(s,r.holder):
		return out # 本试点不允许同一玩家代理两个签署席位。
	for id in s.governance.governments:
		if id!=r.holder and represents(s,id): out.append(StringName(id))
	for id in s.equity.companies:
		if StringName(id)!=r.holder and s.governance.qualification(s,id).get("ok",false):
			out.append(StringName(id))
	return out

func account(s: UniverseState, applicant: StringName) -> String:
	var govt := s.governance.governments.get(applicant) as GovernmentState
	if govt:
		var region := s.governance.region(govt.capital)
		if region and region.holder==applicant: return region.treasury
		return ""
	return String(applicant) if s.ledger.balances.has(applicant) else ""

func headroom(s: UniverseState, applicant: StringName) -> int:
	var account_id := account(s,applicant)
	var company := s.enterprise.company(s,applicant)
	return maxi(0,s.ledger.cash(account_id)-(s.enterprise.reserve(s,company) if company else 30))

func _fits(fee: int, cycles: int) -> bool:
	return fee>=0 and fee<=MAX_FEE and cycles>=MIN_SERVICE and cycles<=MAX_SERVICE

func propose(s: UniverseState, actor: StringName, well: StringName, applicant: StringName, fee: int, cycles: int) -> Dictionary:
	var r := s.governance.region(well)
	if actor!=&"player" or not participants(s,well).has(applicant) or not r:
		return _result(false,"无独立签署资格；企业须满足现行特许资格")
	var existing := current(well)
	if existing and existing.active():
		return _result(false,"已有待决的交接主张")
	if not r.reservation.is_empty() or r.handover_service_remaining>0 or (r.deadline>=0 and r.deadline-s.clock.cycle<4):
		return _result(false,"本任期即将届满、已预约或仍有港务义务")
	if not _fits(fee,cycles) or headroom(s,applicant)<fee+cycles*CIVIC_FARE:
		return _result(false,"金额超出范围或扣除周转留存后资金不足")
	var item := JurisdictionCase.new()
	item.id = next_id
	next_id += 1
	item.well = well
	item.applicant = applicant
	item.incumbent = r.holder
	item.awaiting = r.holder
	item.term = r.term
	item.opened = s.clock.cycle
	item.reply_after = s.clock.cycle+ANSWER_DELAY
	item.expires = s.clock.cycle+WINDOW if r.deadline<0 else mini(r.deadline-1,s.clock.cycle+WINDOW)
	item.compensation = fee
	item.service_periods = cycles
	item.reason = "已发给现任，等待公开答复；尚未扣款"
	cases.push_front(item)
	if cases.size()>LIMIT: cases.pop_back()
	s.market_changed.emit()
	return _result(true,item.reason)

func respond(s: UniverseState, actor: StringName, id: int, revision: int, decision: StringName,
		fee := 0, cycles := 0) -> Dictionary:
	var item := current(WELL)
	if actor!=&"player" or not item or item.id!=id or item.revision!=revision or not item.active() 			or not represents(s,item.awaiting) or represents(s,item.incumbent if item.awaiting==item.applicant else item.applicant):
		return _result(false,"未获答复权或条款已经变化")
	return _respond(s,item,decision,fee,cycles)

func _valid(s: UniverseState, item: JurisdictionCase) -> bool:
	var r := s.governance.region(item.well)
	return r!=null and r.recognized and r.term==item.term and r.holder==item.incumbent and r.reservation.is_empty()

func _close(s: UniverseState, item: JurisdictionCase, status: int, reason: String) -> Dictionary:
	item.status = status
	item.closed = s.clock.cycle
	item.reason = reason
	item.revision += 1
	var r := s.governance.region(item.well)
	s.tablet.messages.region_event(s.clock.cycle,item.well,item.applicant,r.term if r else 0,
		"民事治权协商 · "+item.title(),item.case_ref())
	s.market_changed.emit()
	return _result(status==JurisdictionCase.Status.ACCEPTED or status==JurisdictionCase.Status.REJECTED,reason)

func _respond(s: UniverseState, item: JurisdictionCase, decision: StringName, fee := 0, cycles := 0) -> Dictionary:
	if not item.active() or not _valid(s,item):
		return _result(false,"现任或任期已改变")
	if s.clock.cycle>=item.expires:
		return _close(s,item,JurisdictionCase.Status.EXPIRED,"期限已过；治权不变")
	match decision:
		&"reject":
			return _close(s,item,JurisdictionCase.Status.REJECTED,"拒绝条款；治权、资产和资金不变")
		&"counter":
			if item.revision>=5 or not _fits(fee,cycles):
				return _result(false,"还价次数或范围超限")
			if item.awaiting==item.applicant and headroom(s,item.applicant)<fee+cycles*CIVIC_FARE:
				return _result(false,"申请人没有足够资金承诺")
			item.compensation = fee
			item.service_periods = cycles
			item.awaiting = item.incumbent if item.awaiting==item.applicant else item.applicant
			item.reply_after = s.clock.cycle+ANSWER_DELAY
			item.revision += 1
			item.status = JurisdictionCase.Status.COUNTERED
			item.reason = "已发新条款；原条款失效，尚未交接"
			s.market_changed.emit()
			return _result(true,item.reason)
		&"accept":
			return _execute(s,item)
	return _result(false,"不支持的回应")

func _execute(s: UniverseState, item: JurisdictionCase) -> Dictionary:
	var r := s.governance.region(item.well)
	var payer := account(s,item.applicant)
	var receiver := account(s,item.incumbent)
	var govt := s.governance.governments.has(item.applicant)
	var bond := item.service_periods*CIVIC_FARE
	if (not govt and not s.governance.qualification(s,item.applicant).get("ok",false)) 			or payer.is_empty() or receiver.is_empty() or payer==receiver or headroom(s,item.applicant)<item.compensation+bond 			or r.handover_service_remaining!=0 or s.ledger.cash(ACCOUNT)!=0:
		return _result(false,"交接资格、资金或托管已变化；未扣款")
	var rows := []
	if item.compensation>0:
		rows.append([payer,receiver,item.compensation,"民事交接 · 补偿",item.case_ref()])
	rows.append([payer,ACCOUNT,bond,"民事交接 · 港务资金托管",item.case_ref()])
	var context := s.governance.account_context(s,payer,"双方签署有条款交接")
	var contexts := []
	for i in rows.size(): contexts.append(context)
	if not s.ledger.batch(rows,"",contexts):
		return _result(false,"托管或补偿入账失败；未交接")
	# 只按真实出资和收款账户记入对应辖区财政，公司出资不冒充地方财政支出。
	for region: RegionalState in s.governance.regions.values():
		if region.treasury == payer:
			region.activity["handover_paid"] = int(region.activity.get("handover_paid",0)) + item.compensation + bond
		if region.treasury == receiver:
			region.activity["handover_received"] = int(region.activity.get("handover_received",0)) + item.compensation
	# 改任期前锁定回应；不同于一键占领，账本与状态只在双方同意后写入一次。
	item.status = JurisdictionCase.Status.ACCEPTED
	r.handover_service_remaining = item.service_periods
	r.handover_service_reference = item.case_ref()
	s.governance._transition(s,r,item.applicant,not govt,&"authorized" if not govt else &"government")
	s.reputation.record(s,item.incumbent,item.applicant,6,"双方签署并付清民事交接",item.case_ref())
	s.reputation.record(s,item.applicant,item.incumbent,6,"遵守民事交接并确认新任期",item.case_ref())
	return _close(s,item,JurisdictionCase.Status.ACCEPTED,"补偿已入账，民用港务服务已足额托管；站点运营和公司资产不变")

func advance(s: UniverseState) -> void:
	var item := current(WELL)
	if not item or not item.active(): return
	if not _valid(s,item):
		_close(s,item,JurisdictionCase.Status.SUPERSEDED,"合法任期已变化；主张终止，未扣款")
		return
	if s.clock.cycle>=item.expires:
		_close(s,item,JurisdictionCase.Status.EXPIRED,"双方未同意；无强制移交或冲突")
		return
	if s.clock.cycle<item.reply_after or represents(s,item.awaiting): return
	var minimum := NPC_ACCEPT_MIN
	var support := NPC_ACCEPT_SUPPORT
	if item.compensation>=minimum and item.service_periods>=support:
		var result := _respond(s,item,&"accept")
		if not result.ok:
			_close(s,item,JurisdictionCase.Status.SUPERSEDED,result.reason)
	elif item.compensation>=NPC_COUNTER_MIN and item.revision<5:
		_respond(s,item,&"counter",maxi(minimum,item.compensation),maxi(support,item.service_periods))
	else:
		_respond(s,item,&"reject")

func close_service_period(s: UniverseState,r: RegionalState) -> void:
	if r.well!=WELL or r.handover_service_remaining<=0:
		return
	if s.ledger.transfer(ACCOUNT,"sys:民用港务服务",CIVIC_FARE,"交接港务 · 当期服务",r.handover_service_reference,
			s.actor_context("","按双方协议自动结算")):
		r.handover_service_remaining -= 1
		r.handover_service_periods += 1
		# 港务费从原签署时已托管的资金逐期支付；这里不再是辖区金库的新支出。
