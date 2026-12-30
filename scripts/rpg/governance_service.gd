class_name GovernanceService
extends RefCounted

const SETUP: RegionalSetup = preload("res://resource/rpg/regional_setup.tres")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const RIM := &"shattered_rim"
const FALLBACK := &"shattered_freeport"
const INITIAL_TERM := 30
const TERM_LENGTH := 120
const WINDOW := 10
const PRICE := 300
const SHARE := 3000
const OPENING_CASH := 60
const COST := [0, 2, 5]
const TAX_LIMIT := 800
const SERVICE := ["节约", "标准", "充足"]
const GOALS := [100, 300, 500]
const NEUTRAL := preload("res://resource/ui/starmap/badges/neutral.svg")
const FREEPORT := preload("res://resource/ui/starmap/badges/shattered_freeport.svg")
const OFFICE_ORDER: Array[StringName] = [&"military",&"economy",&"administration"]
const OFFICE_INFO := {
	&"military": {"title":"军事负责人","skill":"military_skill","salary":20},
	&"economy": {"title":"经济负责人","skill":"economy_skill","salary":15},
	&"administration": {"title":"行政负责人","skill":"administration_skill","salary":10},
}
const OFFICE_SOURCES := [&"public",&"retainer",&"invite"]
const OFFICE_PAYERS := [&"treasury",&"personal"]
const GOVERNMENT_BASE_INFLUENCE := 20
const ENTERPRISE_BASE_INFLUENCE := 20
const INFLUENCE_LIMIT := 100
const INFLUENCE_PRICE := 5
var regions: Dictionary = {}
var governments: Dictionary = {}
var _company_profiles: Dictionary = {}
var _request_id := 0
var _quotes: Dictionary = {}
var influence_points: Dictionary = {}
var tax_enabled := true

func setup(s: UniverseState) -> void:
	for profile in SETUP.governments:
		var officer := PersonDirectory.leader(profile.id)
		s.factions[profile.id] = profile
		# 政府股息在独立账户；地方金库仍独立。
		s.ledger.open(String(profile.id))
		s.equity.government_titles[profile.id] = profile.display_name
		governments[profile.id] = GovernmentState.new(profile,officer)
	for id in SETUP.regional_rules:
		if not s.wells.has(id):
			continue
		var rule: Array = SETUP.regional_rules[id]
		var r := RegionalState.new(id, rule[0], rule[1])
		if id == RIM:
			r.kind = RegionalState.Authority.ENTERPRISE
			r.authority_source = &"authorized"
			r.deadline = INITIAL_TERM
			r.share_bps = SHARE
		else:
			var government: GovernmentState = governments.get(r.holder)
			if government and government.capital.is_empty():
				government.capital = id
		s.ledger.open(r.treasury)
		s.ledger.external(r.treasury, OPENING_CASH, "ISA 初期地方拨款", id)
		r.open_period(0, s.ledger.cash(r.treasury))
		regions[id] = r

func region(id: StringName) -> RegionalState:
	return regions.get(id) as RegionalState

## 区域治权的决策人快照：政府辖区取首脑，企业治权取经理。
func region_authority_context(s: UniverseState, id: StringName, decision: String = "") -> Dictionary:
	var r := region(id)
	if not r:
		return s.actor_context("", "系统自动结算")
	if r.kind == RegionalState.Authority.GOVERNMENT:
		var gov: GovernmentState = governments.get(r.holder)
		var leader := String(gov.leader) if gov else ""
		return s.actor_context(leader, decision if not decision.is_empty() else "政策执行", "政府首脑")
	var co: CompanyState = s.enterprise.company(s, String(r.holder))
	if co == null:
		co = s.equity.companies.get(String(r.holder))
	return s.enterprise.manager_context(s, co, decision if not decision.is_empty() else "企业治权执行")

func account_context(s: UniverseState, account: String, decision: String = "") -> Dictionary:
	if account == "player":
		return s.actor_context("player", decision if not decision.is_empty() else "个人决定")
	var charged := _treasury_region(account)
	if charged:
		return region_authority_context(s, charged.well, decision)
	if governments.has(StringName(account)):
		var gov: GovernmentState = governments[StringName(account)]
		return s.actor_context(String(gov.leader), decision if not decision.is_empty() else "政府首脑决定", "政府首脑")
	var co: CompanyState = s.enterprise.company(s, account)
	if co == null:
		co = s.equity.companies.get(account)
	return s.enterprise.manager_context(s, co, decision if not decision.is_empty() else "经理决定")

func _treasury_region(account: String) -> RegionalState:
	if not account.begins_with("treasury:"):
		return null
	for r: RegionalState in regions.values():
		if r.treasury == account:
			return r
	return null

func profile(s: UniverseState, id: StringName) -> WellFactionDef:
	var r := region(id)
	if not r:
		return null
	if r.kind == RegionalState.Authority.GOVERNMENT:
		return s.factions.get(r.holder) as WellFactionDef
	if not _company_profiles.has(r.holder):
		var data := WellFactionDef.new()
		data.id = r.holder
		data.display_name = s.equity.title(r.holder)
		data.badge = FREEPORT if r.holder == FALLBACK else NEUTRAL
		data.color = Color("#e7b96a")
		data.summary = "ISA 授权的企业治权"
		_company_profiles[r.holder] = data
	return _company_profiles[r.holder]

func holder_ref(id: StringName) -> String:
	var r := region(id)
	if not r:
		return ""
	return KnowledgeRef.key("company" if r.kind == RegionalState.Authority.ENTERPRISE else "faction", r.holder)

func treasury_balance(s: UniverseState, id: StringName) -> int:
	var r := region(id)
	return s.ledger.cash(r.treasury) if r else 0

func government_balance(s: UniverseState, id: StringName) -> int:
	var balance := 0
	for r: RegionalState in regions.values():
		if r.kind == RegionalState.Authority.GOVERNMENT and r.holder == id:
			balance += s.ledger.cash(r.treasury)
	return balance

func office(s: UniverseState, gov_id: StringName, role: StringName) -> Dictionary:
	var government: GovernmentState = governments.get(gov_id)
	return government.offices.get(role,{}) if government else {}

func office_holder(s: UniverseState, gov_id: StringName, role: StringName) -> PersonState:
	var slot := office(s,gov_id,role)
	return s.people.get(String(slot.get("holder",""))) as PersonState

func office_effect(s: UniverseState, gov_id: StringName, role: StringName) -> int:
	var holder := office_holder(s,gov_id,role)
	var info: Dictionary = OFFICE_INFO.get(role,{})
	if not holder or info.is_empty():
		return 0
	return floori(clampi(int(holder.get(String(info.skill))),0,100) / 5.0)

func government_influence(s: UniverseState, gov_id: StringName) -> int:
	if not governments.has(gov_id):
		return 0
	var total := GOVERNMENT_BASE_INFLUENCE
	for role in OFFICE_ORDER:
		total += office_effect(s,gov_id,role)
	return mini(total,INFLUENCE_LIMIT)

func influence_of(s: UniverseState, well_id: StringName, org_id: StringName) -> int:
	var r := region(well_id)
	if not r:
		return 0
	var total := int(influence_points.get(well_id,{}).get(org_id,0))
	if r.holder == org_id:
		total += government_influence(s,org_id) if r.kind == RegionalState.Authority.GOVERNMENT else ENTERPRISE_BASE_INFLUENCE
	return clampi(total,0,INFLUENCE_LIMIT)

func influence_table(s: UniverseState, well_id: StringName) -> Array[Dictionary]:
	var r := region(well_id)
	if not r:
		return []
	var ids := {r.holder:true}
	for id in influence_points.get(well_id,{}):
		ids[id] = true
	var rows: Array[Dictionary] = []
	for id in ids:
		var score := influence_of(s,well_id,StringName(id))
		if score > 0:
			rows.append({"id":StringName(id),"score":score})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.score) != int(b.score): return int(a.score) > int(b.score)
		return String(a.id) < String(b.id))
	return rows

func polity_name(s: UniverseState, id: StringName) -> String:
	var government: GovernmentState = governments.get(id)
	return government.profile.display_name if government else s.equity.title(id)

func project_influence(s: UniverseState, org_id: StringName, well_id: StringName, points: int, payer: StringName = &"") -> Dictionary:
	if not s.wells.has(well_id) or points <= 0:
		return _failure("区域或影响力点数无效")
	if not governments.has(org_id) and not s.equity.visible(org_id):
		return _failure("未知的治权组织")
	var before := influence_of(s,well_id,org_id)
	if before >= INFLUENCE_LIMIT:
		return _failure("影响力已达上限")
	var accepted := mini(points,INFLUENCE_LIMIT-before)
	var cost := accepted * INFLUENCE_PRICE
	var account := payer
	if account.is_empty():
		if governments.has(org_id):
			var government: GovernmentState = governments[org_id]
			var capital := region(government.capital)
			account = StringName(capital.treasury) if capital else &""
		else:
			account = org_id
	var payer_account := String(account)
	var context := account_context(s, payer_account, "政府首脑决定" if governments.has(org_id) else "经理决定")
	if not RegionalState.pay_classified(s.ledger,_treasury_region(payer_account),payer_account,cost,
			RegionalState.INFLUENCE_EXPENSE,"%s/%s" % [org_id,well_id],context):
		return _failure("影响力预算不足")
	if not influence_points.has(well_id):
		influence_points[well_id] = {}
	var bonus: Dictionary = influence_points[well_id]
	bonus[org_id] = int(bonus.get(org_id,0)) + accepted
	s.market_changed.emit()
	return _success("已投射 %d 点影响力，支出 %d Cr" % [accepted,cost])

func office_source_valid(s: UniverseState, person: PersonState, source: StringName) -> bool:
	match source:
		&"public":
			var entry := PersonDirectory.authored(StringName(person.id))
			return entry!=null and entry.office_applicant
		&"retainer": return person.known
		&"invite": return person.can_manage_enterprise
	return false

func office_candidates(s: UniverseState, source: StringName) -> Array[String]:
	var ids: Array[String] = []
	for person: PersonState in s.people.values():
		if person.id == "player" or person.job != "待聘" or not person.employer.is_empty():
			continue
		if has_assignment(person.id) or not office_source_valid(s,person,source):
			continue
		ids.append(person.id)
	ids.sort()
	return ids

func appoint_office(s: UniverseState, actor: StringName, gov_id: StringName, role: StringName, person_id: String, source: StringName, payer: StringName) -> Dictionary:
	var government: GovernmentState = governments.get(gov_id)
	if not government:
		return _failure("政府不存在")
	if actor != government.leader:
		return _failure("只有政府首脑可任免负责人")
	if not OFFICE_INFO.has(role):
		return _failure("负责人岗位无效")
	if source not in OFFICE_SOURCES or payer not in OFFICE_PAYERS:
		return _failure("招募来源或薪水来源无效")
	var person: PersonState = s.people.get(person_id)
	if not person or person.id == "player":
		return _failure("无效人选")
	if person.job != "待聘" or not person.employer.is_empty() or has_assignment(person.id):
		return _failure("岗位冲突")
	if not office_source_valid(s,person,source):
		return _failure("该人选不属于此招募来源")
	_release_office(s,gov_id,role)
	var info: Dictionary = OFFICE_INFO[role]
	government.offices[role] = {"holder":person.id, "source":source, "payer":payer, "salary":int(info.salary), "since":s.clock.cycle}
	person.job = String(info.title)
	person.known = true
	s.market_changed.emit()
	return _success("%s 就任%s" % [person.title,info.title])

func dismiss_office(s: UniverseState, actor: StringName, gov_id: StringName, role: StringName) -> Dictionary:
	var government: GovernmentState = governments.get(gov_id)
	if not government:
		return _failure("政府不存在")
	if actor != government.leader:
		return _failure("只有政府首脑可任免负责人")
	if not OFFICE_INFO.has(role):
		return _failure("负责人岗位无效")
	if String(government.offices.get(role,{}).get("holder","")).is_empty():
		return _failure("该岗位已经空缺")
	_release_office(s,gov_id,role)
	s.market_changed.emit()
	return _success("已撤任%s" % String(OFFICE_INFO[role].title))

func _release_office(s: UniverseState, gov_id: StringName, role: StringName) -> void:
	var government: GovernmentState = governments.get(gov_id)
	if not government:
		return
	var slot: Dictionary = government.offices.get(role,{})
	var holder_id := String(slot.get("holder",""))
	if not holder_id.is_empty():
		var holder: PersonState = s.people.get(holder_id)
		if holder and holder.job == String(OFFICE_INFO[role].title):
			holder.job = "待聘"
	government.offices[role] = {"holder":"", "source":&"", "payer":&"", "salary":0}

func _pay_offices(s: UniverseState) -> void:
	for gov_id: StringName in governments:
		var government: GovernmentState = governments[gov_id]
		for role in OFFICE_ORDER:
			var slot: Dictionary = government.offices.get(role,{})
			var holder_id := String(slot.get("holder",""))
			if holder_id.is_empty():
				continue
			var holder: PersonState = s.people.get(holder_id)
			if not holder or holder.job != String(OFFICE_INFO[role].title):
				_release_office(s,gov_id,role)
				continue
			var salary := int(slot.get("salary",0))
			var payer := StringName(slot.get("payer",&"treasury"))
			var account := ""
			var capital: RegionalState
			if payer == &"personal":
				account = "player"
			elif payer == &"treasury":
				capital = region(government.capital)
				if capital:
					account = capital.treasury
			var context := s.actor_context(String(government.leader),
				"个人代付" if payer == &"personal" else "政府首脑决定", "政府首脑")
			if not RegionalState.pay_classified(s.ledger,capital,account,salary,
					RegionalState.OFFICE_EXPENSE,"%s/%s" % [gov_id,role],context):
				_release_office(s,gov_id,role)

func basis_points(id: StringName) -> int:
	return CivilSaleSettlement.rate_for(region(id), tax_enabled)

static func portion(amount: int, bps: int, rounded := false) -> int:
	return CivilSaleSettlement.portion(amount, bps, rounded)

func quote_sale(s: UniverseState, id: StringName, gross: int) -> RegionalSaleQuote:
	return CivilSaleSettlement.quote_sale(id, gross, s.wells.has(id), region(id), tax_enabled)

func append_payment(rows: Array, quote: RegionalSaleQuote, station: StringName, seller: StringName, ref: String, reason: String,
		s: UniverseState = null, seller_context: Dictionary = {}, contexts: Array = [], payer: String = "") -> void:
	var authority := region_authority_context(s, quote.well) if s != null else {}
	CivilSaleSettlement.append_payment(rows, quote, station, seller, ref, reason, seller_context, authority, contexts, payer)

## 仅在账本、库存与货舱付款完成后调用一次。
func record_sale(s: UniverseState, quote: RegionalSaleQuote, quantity: int, convoy: bool) -> void:
	var r := region(quote.well)
	if not r:
		return
	r.activity.sales += 1
	r.activity.units += quantity
	r.activity.arrivals += int(convoy)
	r.activity.gross += quote.gross
	_record_tax(s,quote)

## Private factory orders owe the same local tax without recording spot-market units or arrivals.
func record_private_tax(s: UniverseState, quote: RegionalSaleQuote) -> void:
	var r := region(quote.well)
	if not r: return
	r.activity["private_gross"] = int(r.activity.get("private_gross",0)) + quote.gross
	_record_tax(s,quote)

func record_construction_tax(s: UniverseState, quote: RegionalSaleQuote) -> void:
	var r := region(quote.well)
	if not r: return
	r.activity["rack_refit_gross"] = int(r.activity.get("rack_refit_gross",0)) + quote.gross
	_record_tax(s,quote)

func _record_tax(s: UniverseState, quote: RegionalSaleQuote) -> void:
	var r := region(quote.well)
	if not r: return
	r.activity.tax += quote.tax
	r.activity.share += quote.share
	r.activity.retained += quote.retained
	if quote.share > 0:
		_service_profit(s, quote.holder, quote.share)

func _service_profit(s: UniverseState, company: StringName, amount: int) -> void:
	var co: CompanyState = s.equity.companies.get(company)
	if co:
		co.realized += amount
		s.equity.settle(company, amount) # 不触发试航、发货或行情事件。

func is_open(r: RegionalState, cycle: int) -> bool:
	return r and r.kind == RegionalState.Authority.ENTERPRISE and r.well == RIM and r.deadline >= 0 and cycle >= r.deadline - WINDOW and cycle < r.deadline

## 企业治权使用有效表决权，不再只检查玩家个人直接持股。
func majority(s: UniverseState, id: StringName, access: OrganizationAccess = null) -> bool:
	return (access if access else OrganizationAccess.new(s)).controls(id)

func charter_fee(s: UniverseState, id: StringName) -> int:
	# 公开履约产生信誉，不可用区域影响力抵扣。
	var score := s.reputation.rating(CivicReputation.ISA,id)
	return PRICE-30 if score>=12 else (PRICE+50 if score<=CivicReputation.BAR else PRICE)

func qualification(s: UniverseState, id: StringName) -> Dictionary:
	var co := s.enterprise.company(s, id)
	if not co:
		return {}
	var fleet := s.enterprise.assets(s, id)
	var ships := fleet.filter(func(ship: ConvoyState) -> bool: return not ship.waiting_repair and ship.phase != ConvoyState.Phase.REBUILD and not s.civil_ops.excluded(ship.id)).size()
	var trips: int = co.stats.deliveries
	var balance := s.ledger.cash(id)
	var reserve := s.enterprise.reserve(s, co)
	var review_fee := charter_fee(s,id)
	var enough := balance >= review_fee + reserve
	var control := majority(s, id)
	var ready := bool(ships > 0 and trips >= 3 and enough and control and not co.manager.is_empty())
	return {"id":id,"control":control,"ships":ships,"trips":trips,"cash":balance,
		"reserve":reserve,"fee":review_fee,"shortfall":maxi(0,review_fee+reserve-balance),"ok":ready}

func _failure(reason: String) -> Dictionary:
	return {"ok":false,"reason":reason}

func _success(reason: String) -> Dictionary:
	return {"ok":true,"reason":reason}

func charter_quote(s: UniverseState, id: StringName, company: StringName) -> Dictionary:
	var r := region(id)
	if not is_open(r,s.clock.cycle):
		return _failure("本任期的申请窗口尚未开放或已经关闭")
	if not r.reservation.is_empty():
		return _failure("下一任已经预约")
	var q := qualification(s, company)
	if q.is_empty() or not q.ok:
		return _failure("需要控制该企业、在营货船、三次载货交付及足够周转资金")
	_request_id += 1
	var quote := {"ok":true,"well":id,"company":company,"term":r.term,"start":r.deadline,
		"end":r.deadline+TERM_LENGTH,"fee":q.fee,"share":SHARE,"serial":_request_id}
	_quotes[company] = quote.duplicate(true)
	return quote

func reserve_charter(s: UniverseState, request: Dictionary) -> Dictionary:
	var company := StringName(request.get("company",""))
	if not _quotes.has(company) or request != _quotes[company]:
		return _failure("报价无效或已使用，请重新预览")
	_quotes.erase(company)
	var r := region(request.well)
	if not is_open(r,s.clock.cycle) or r.term != request.term or not r.reservation.is_empty():
		return _failure("任期或名额已经变化")
	var q := qualification(s, company)
	if q.is_empty() or not q.ok or q.fee!=request.fee:
		return _failure("资格、信誉报价或余额已变化，请核对")
	if not s.ledger.external(company,-int(request.fee),"ISA 企业治权费",_term_ref(r), s.actor_context("player", "股东决定", "控股股东")):
		return _failure("付款失败，未预约")
	_service_profit(s,company,-int(request.fee))
	r.reservation = {"company":company,"fee":request.fee,"ref":_term_ref(r)}
	_notice(s,r,"已预约下一任企业治权",company,r.term+1)
	s.market_changed.emit()
	return _success("已预约，须等现任届满后接管")

func _term_ref(r: RegionalState) -> String:
	return "%s/%d" % [r.well,r.term]

func _restore_fee(s: UniverseState, r: RegionalState) -> bool:
	if r.reservation.is_empty():
		return true
	var booked := r.reservation
	if not s.ledger.external(booked.company,booked.fee,"ISA 企业治权退款",booked.ref, s.actor_context("", "系统自动结算")):
		return false
	_service_profit(s,booked.company,booked.fee)
	r.reservation = {}
	_notice(s,r,"提前移交 · 企业治权费已退款",booked.company,r.term)
	return true

## 只供剧情/诊断的 ISA 受控交接；失败不改任期、不遗失退款。
func force_transfer(s: UniverseState, id: StringName, to: StringName) -> bool:
	var r := region(id)
	if not r or (not s.factions.has(to) and not s.equity.visible(to)):
		return false
	var as_company := s.equity.companies.has(to)
	if as_company and (id != RIM or not s.ledger.balances.has(to)):
		return false
	if not as_company and not s.factions.has(to):
		return false
	if not _restore_fee(s,r):
		return false
	_transition(s,r,to,as_company,&"authorized" if as_company else &"government")
	s.market_changed.emit()
	return true

## 暂停即时接管：保留合法特许、剧情交接及既有存量记录。
func conquest_quote(_s: UniverseState, _company: StringName, _well_id: StringName) -> Dictionary:
	return _failure("即时接管未开放；当前仅支持依法授权和任期交接")

func occupy(s: UniverseState, company: StringName, well_id: StringName) -> Dictionary:
	return conquest_quote(s,company,well_id)

func _transition(s: UniverseState, r: RegionalState, to: StringName, as_company: bool, origin: StringName = &"authorized") -> void:
	var previous := r.holder
	r.terms.push_front({"holder":previous,"start":r.start,"end":s.clock.cycle,"term":r.term})
	if r.terms.size() > 24:
		r.terms.pop_back()
	r.term += 1
	r.version += 1
	r.mandate += 1
	r.holder = to
	r.kind = RegionalState.Authority.ENTERPRISE if as_company else RegionalState.Authority.GOVERNMENT
	r.authority_source = origin if as_company else &"government"
	r.recognized = origin != &"conquest"
	r.start = s.clock.cycle
	r.deadline = s.clock.cycle + TERM_LENGTH if as_company and origin != &"conquest" else -1
	r.share_bps = SHARE if as_company else 0
	_clear_region_pending(s, r, "治权交接，待生效批次失效")
	if as_company:
		r.protect_trade = false
	r.pending = {}
	r.reservation = {}
	r.administrator = &""
	r.assigning_manager = &""
	r.note = "强制接管；延续已生效政策" if origin == &"conquest" else "任期交接；延续已生效政策"
	PolicyBook.for_state(s).record_holder_change(s, r, previous, origin)
	# 与所有权和主站公司完全独立。旧持有者也收到回收提示。
	_notice(s,r,"区域已交接",previous,r.term-1)
	s.well_changed.emit(r.well,UniverseState.Change.INFO)

func director_valid(s: UniverseState, r: RegionalState) -> bool:
	var co := s.enterprise.company(s,r.holder)
	var p: PersonState = s.people.get(r.administrator)
	return co != null and not co.manager.is_empty() and co.manager == r.assigning_manager and p != null and p.job == "待聘" and p.employer.is_empty()

func can_manage(s: UniverseState, r: RegionalState, actor: StringName = &"player") -> bool:
	if not r:
		return false
	if r.kind == RegionalState.Authority.GOVERNMENT:
		var government: GovernmentState = governments.get(r.holder)
		return government != null and actor == government.leader
	if r.deadline >= 0 and s.clock.cycle >= r.deadline:
		return false
	var co := s.enterprise.company(s,r.holder)
	return co != null and not actor.is_empty() and (co.manager == actor or (r.administrator == actor and director_valid(s,r)))

func has_assignment(person: StringName) -> bool:
	for r: RegionalState in regions.values():
		if not person.is_empty() and r.administrator == person:
			return true
	for government: GovernmentState in governments.values():
		for role in OFFICE_ORDER:
			if String(government.offices.get(role,{}).get("holder","")) == String(person):
				return true
	return false

func delegates(s: UniverseState, r: RegionalState) -> Array[String]:
	var list: Array[String] = []
	for id in s.enterprise.manager_roster(s):
		var candidate: PersonState = s.people[id]
		var occupied := false
		for other: RegionalState in regions.values():
			if other != r and other.administrator == id:
				occupied = true
		if candidate.job == "待聘" and candidate.employer.is_empty() and not occupied:
			list.append(id)
	return list

func assign(s: UniverseState, id: StringName, term: int, representative: StringName, strategy: int) -> Dictionary:
	var r := region(id)
	if not r or r.kind != RegionalState.Authority.ENTERPRISE or r.term != term or not majority(s,r.holder) or (r.deadline >= 0 and s.clock.cycle >= r.deadline):
		return _failure("只有控制该企业方可任免")
	if strategy < 0 or strategy > 2:
		return _failure("方针无效")
	if representative != &"" and not delegates(s,r).has(String(representative)):
		return _failure("候选人的岗位已变化")
	var co := s.enterprise.company(s,r.holder)
	if not co or co.manager.is_empty():
		return _failure("企业经理缺位")
	r.administrator = representative
	r.assigning_manager = co.manager
	r.strategy = strategy
	r.mandate += 1
	r.version += 1
	_clear_region_pending(s, r, "企业治权委派变化，待生效批次失效")
	r.pending = {}
	r.note = "恢复企业亲管" if representative.is_empty() else "已委派 · 等待首轮营业数据"
	_notice(s,r,r.note,r.holder,r.term)
	s.market_changed.emit()
	return _success(r.note)

func manager_changed(s: UniverseState, id: StringName) -> void:
	for r: RegionalState in regions.values():
		if r.holder == id and r.kind == RegionalState.Authority.ENTERPRISE:
			r.administrator = &""
			r.assigning_manager = &""
			r.version += 1
			r.mandate += 1
			_clear_region_pending(s, r, "经理变更，待生效批次失效")
			r.pending = {}
			r.note = "经理变更，旧授权及草案已撤销"
			_notice(s,r,r.note,id,r.term)

## 兼容旧编辑器与调用方的增量入口：只提交与现行值不同的税率/服务项，走统一批次预检与排程。
func policy(s: UniverseState, id: StringName, actor: StringName, term: int, version: int, bps: int, budget: int) -> Dictionary:
	var r := region(id)
	if not r or not can_manage(s,r,actor) or r.term != term or r.version != version:
		return _failure("权限、任期或报价已改变")
	if r.deadline >= 0 and s.clock.cycle+1 >= r.deadline:
		return _failure("本任期已没有可生效周期")
	if bps < 0 or bps > TAX_LIMIT or bps % 100 != 0 or budget < 0 or budget >= COST.size():
		return _failure("政策范围无效")
	var changes: Array[Dictionary] = []
	if bps != r.tax_bps:
		changes.append({"well": r.well, "policy_id": PolicyBook.TAX, "value": bps, "old": r.tax_bps})
	if budget != r.service:
		changes.append({"well": r.well, "policy_id": PolicyBook.SERVICE, "value": budget, "old": r.service})
	if changes.is_empty():
		return _success("现行政策已满足方针，无需排程")
	var result := submit_policy_batch(s, r.holder, actor, changes, {
		"term": term, "strict_version": true, "version": version,
		"effective_cycle": s.clock.cycle + 1, "source": "legacy_policy",
	})
	if not bool(result.get("ok", false)):
		return _failure(String(result.get("reason", "政策排程失败")))
	return _success(String(result.get("reason", "政策已排程")))

func policy_book(s: UniverseState) -> RpgPolicyBook:
	return PolicyBook.for_state(s)

## 统一政策查询：面板、财政复核与模拟执行器都经这里读取现行政策与登记定义。
func policy_definitions(s: UniverseState) -> Array:
	return policy_book(s).definitions()

func policy_value(s: UniverseState, well_id: StringName, policy_id: StringName) -> Variant:
	return policy_book(s).effective(well_id, policy_id)

func protects_trade(s: UniverseState, well_id: StringName) -> bool:
	return policy_book(s).protects(well_id)

func policy_snapshot_at(s: UniverseState, well_id: StringName, cycle: int, policy_id: StringName = &"") -> Dictionary:
	return policy_book(s).policy_snapshot_at(well_id, cycle, policy_id)

func pending_policies(s: UniverseState, government_id: StringName = &"", well_id: StringName = &"") -> Array[Dictionary]:
	return policy_book(s).pending_policies(government_id, well_id)

func policy_batches(s: UniverseState, government_id: StringName = &"", status: String = "") -> Array[Dictionary]:
	return policy_book(s).policy_batches(government_id, status)

func policy_history(s: UniverseState, government_id: StringName = &"", filters: Dictionary = {}) -> Array[Dictionary]:
	return policy_book(s).policy_history(government_id, filters)

func preview_policy_batch(s: UniverseState, government_id: StringName, actor: StringName, changes: Variant,
		options: Dictionary = {}) -> Dictionary:
	return policy_book(s).preview_batch(s, government_id, actor, changes, options)

func submit_policy_batch(s: UniverseState, government_id: StringName, actor: StringName, changes: Variant,
		options: Dictionary = {}) -> Dictionary:
	return policy_book(s).submit_batch(s, government_id, actor, changes, options)

func withdraw_policy_batch(s: UniverseState, government_id: StringName, actor: StringName, batch_id: int,
		reason: String = "") -> Dictionary:
	var batch := policy_book(s).find_batch(batch_id)
	if batch.is_empty() or batch.government != government_id:
		return _failure("政策批次不存在")
	return policy_book(s).withdraw_batch(s, batch_id, actor, reason)

## 当前政府直属辖区（只含正式政府治权，不把企业治权计入政府辖区）。
func government_wells(s: UniverseState, government_id: StringName) -> Array[StringName]:
	var wells: Array[StringName] = []
	for r: RegionalState in regions.values():
		if r.kind == RegionalState.Authority.GOVERNMENT and r.holder == government_id:
			wells.append(r.well)
	wells.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	return wells

## 当前操作者对某政府政策面板的权限：辖区治权与专项立法权分别判断，指挥军事组织不授予立法权。
func policy_permissions(s: UniverseState, government_id: StringName, actor: StringName = &"player") -> Dictionary:
	var government: GovernmentState = governments.get(government_id)
	if not government:
		return {"ok": false, "can_view": false, "can_legislate": false, "government": government_id,
			"wells": [], "reason": "政府不存在"}
	var wells := government_wells(s, government_id)
	var legislature := not actor.is_empty() and actor == government.leader
	return {
		"ok": true,
		"can_view": true,
		"can_legislate": legislature,
		"government": government_id,
		"leader": government.leader,
		"wells": wells,
		"reason": "政府首脑：可提出、撤回政策批次" if legislature else "公开档案：可查阅现行政策、待生效批次与历史，不能发布",
	}

## 防务可响应兵力查询：优先读取协调端注入的 defense.policy_readiness(government_id, well_id)，未接入时只报站点数。
func policy_readiness(s: UniverseState, government_id: StringName, well_id: StringName) -> Dictionary:
	return policy_book(s).readiness_for(s, government_id, well_id)

func _clear_region_pending(s: UniverseState, r: RegionalState, reason: String) -> void:
	if r == null:
		return
	var items: Variant = r.pending.get("items", {})
	if items is Dictionary and not (items as Dictionary).is_empty():
		PolicyBook.for_state(s).void_pending_for_region(s, r.well, reason)
	r.pending = {}

func _notice(s: UniverseState, r: RegionalState, title: String, company: StringName, requested_term: int) -> void:
	s.tablet.messages.region_event(s.clock.cycle,r.well,company,requested_term,title)

func close_period(s: UniverseState) -> void:
	for r: RegionalState in regions.values():
		s.disputes.close_service_period(s,r)
		var actual := r.service
		var before := s.ledger.cash(r.treasury)
		while actual > 0 and COST[actual] > before:
			actual -= 1
		if actual > 0 and not s.ledger.external(r.treasury,-COST[actual],"公共安保",_term_ref(r), region_authority_context(s, r.well)):
			actual = 0
		if actual == 2:
			r.strong = mini(5,r.strong+1)
			r.weak = 0
		else:
			r.weak = mini(5,r.weak+1)
			r.strong = 0
		var next := r.improvement
		if r.strong >= 5: next = 1
		if r.weak >= 5: next = 0
		var dirty := next != r.improvement
		r.improvement = next
		r.close_period(s.ledger.cash(r.treasury),actual,COST[actual])
		if dirty:
			s.well_changed.emit(r.well, UniverseState.Change.INFO)

func begin_period(s: UniverseState) -> void:
	var cycle := s.clock.cycle
	for r: RegionalState in regions.values():
		r.open_period(cycle,s.ledger.cash(r.treasury))
	_pay_offices(s)
	# 先处理治权、任期与委派变化，再统一复核全部待生效批次；整批通过才一次提交全部值与版本。
	for r: RegionalState in regions.values():
		if r.deadline == cycle:
			_transition(s,r,r.reservation.get("company",FALLBACK),true)
		if r.deadline >= 0 and cycle == r.deadline-WINDOW:
			_notice(s,r,"下一任企业治权开放申请",r.holder,r.term)
		if r.administrator != &"" and not director_valid(s,r):
			manager_changed(s,r.holder)
	PolicyBook.for_state(s).on_cycle_started(s)
	for r: RegionalState in regions.values():
		r.sync_pending_view()
		r.sync_period_policy()
		if cycle % 5 == 0 and r.administrator != &"" and director_valid(s,r):
			_review(s,r)

func _review(s: UniverseState, r: RegionalState) -> void:
	var recent := r.periods.slice(-5)
	var income := 0
	var gross := 0
	for row in recent:
		income += int(row.retained)
		gross += int(row.gross)
	if gross == 0 or recent.is_empty():
		r.note = "近五期无成交；维持现行政策"
		return
	var next := r.service
	var available := mini(floori(float(s.ledger.cash(r.treasury))/5.0),floori(float(income)/recent.size()))
	if next < 2 and available >= COST[next+1]:
		next += 1
	elif next > 0 and available < COST[next]:
		next -= 1
	var target: int = GOALS[r.strategy]
	if target == r.tax_bps and next == r.service:
		r.note = "现行税率与服务水平满足方针"
		return
	# 自动财政复核只提交有差异的增量项，不重写其他待生效项（如玩家提交的保护贸易）。
	var changes: Array[Dictionary] = []
	if target != r.tax_bps:
		changes.append({"well": r.well, "policy_id": PolicyBook.TAX, "value": target, "old": r.tax_bps})
	if next != r.service:
		changes.append({"well": r.well, "policy_id": PolicyBook.SERVICE, "value": next, "old": r.service})
	if changes.is_empty():
		r.note = "现行税率与服务水平满足方针"
		return
	var options := {"term": r.term, "effective_cycle": s.clock.cycle + 1, "source": "fiscal_review"}
	var result := submit_policy_batch(s, r.holder, r.administrator, changes, options)
	var deferred := ""
	if not bool(result.get("ok", false)) and changes.size() > 1:
		# 某一项已被其他获权人占用时，其余互不相干的项仍可单独提交，绝不覆盖同项。
		var accepted := 0
		var reasons: Array[String] = []
		for change: Dictionary in changes:
			var single := submit_policy_batch(s, r.holder, r.administrator, [change], options)
			if bool(single.get("ok", false)):
				accepted += 1
				changes = [change]
			else:
				reasons.append(String(single.get("reason", "排程失败")))
		if accepted > 0:
			result = _success("部分排程")
			deferred = "；另有 %d 项暂缓：%s" % [reasons.size(), "；".join(reasons)]
	if bool(result.get("ok", false)):
		r.note = "近五期公共留存 %d Cr；已按方针排程%s" % [income, deferred]
	else:
		r.note = "自动复核暂缓：%s" % String(result.get("reason", "排程失败"))

func transactions(s: UniverseState, r: RegionalState, offset: int, kind: int = 0) -> Array:
	if not can_manage(s,r):
		return []
	var rows: Array = s.ledger.history.get(r.treasury, [])
	if kind != 0:
		rows = rows.filter(func(row: Dictionary) -> bool: return (row.dst == r.treasury) == (kind == 1))
	return rows.slice(maxi(0,offset)*12,maxi(0,offset)*12+12)
