class_name GovernanceService
extends RefCounted

const SETUP: RegionalSetup = preload("res://resource/rpg/regional_setup.tres")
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
const CONQUEST_MIN_INFLUENCE := 35
const CONQUEST_MARGIN := 15
const CONQUEST_COST := 120
const OFFICE_APPLICANTS := [
	{"id":"office_applicant_0","name":"林岚","military":78,"economy":42,"administration":50},
	{"id":"office_applicant_1","name":"梁澈","military":45,"economy":80,"administration":48},
	{"id":"office_applicant_2","name":"闻舒","military":38,"economy":52,"administration":82},
	{"id":"office_applicant_3","name":"陆原","military":60,"economy":60,"administration":60},
	{"id":"office_applicant_4","name":"秦禾","military":70,"economy":45,"administration":72},
	{"id":"office_applicant_5","name":"柏川","military":52,"economy":74,"administration":40},
]
const PERSON_SKILLS := {
	"player":[50,55,60],
	"xiaohu":[35,70,55],
	"lingyin":[30,68,55],
	"ajiu":[72,38,45],
	"bailu":[45,55,68],
	"xingjian":[40,78,65],
}

var regions: Dictionary = {}
var governments: Dictionary = {}
var _company_profiles: Dictionary = {}
var _request_id := 0
var _quotes: Dictionary = {}
var influence_points: Dictionary = {}
var tax_enabled := true

func setup(s: UniverseState) -> void:
	for i in SETUP.governments.size():
		var profile := SETUP.governments[i]
		var officer := StringName("administration_" + String(profile.id))
		var person := PersonState.new(officer, "温岚" if i == 0 else "闻铸", 50)
		person.known = true
		person.job = "政府首脑"
		person.military_skill = 55 if i == 0 else 68
		person.economy_skill = 60 if i == 0 else 52
		person.administration_skill = 72 if i == 0 else 60
		s.people[officer] = person
		s.factions[profile.id] = profile
		# 政府持股收益独立入账，不计入玩家余额或重复计入辖区金库。
		s.ledger.open(String(profile.id))
		s.equity.government_titles[profile.id] = profile.display_name
		governments[profile.id] = GovernmentState.new(profile, officer)
	for id in PERSON_SKILLS:
		if not s.people.has(id):
			continue
		var abilities: Array = PERSON_SKILLS[id]
		var person: PersonState = s.people[id]
		person.military_skill = int(abilities[0])
		person.economy_skill = int(abilities[1])
		person.administration_skill = int(abilities[2])
	for entry in OFFICE_APPLICANTS:
		var applicant := PersonState.new(String(entry.id),String(entry.name),50)
		applicant.military_skill = int(entry.military)
		applicant.economy_skill = int(entry.economy)
		applicant.administration_skill = int(entry.administration)
		s.people[applicant.id] = applicant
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
	for r: RegionalState in regions.values():
		if r.treasury == account:
			return region_authority_context(s, r.well, decision)
	if governments.has(StringName(account)):
		var gov: GovernmentState = governments[StringName(account)]
		return s.actor_context(String(gov.leader), decision if not decision.is_empty() else "政府首脑决定", "政府首脑")
	var co: CompanyState = s.enterprise.company(s, account)
	if co == null:
		co = s.equity.companies.get(account)
	return s.enterprise.manager_context(s, co, decision if not decision.is_empty() else "经理决定")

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
	if account.is_empty() or s.ledger.cash(String(account)) < cost:
		return _failure("影响力预算不足")
	var context := account_context(s, String(account), "政府首脑决定" if governments.has(org_id) else "经理决定")
	if not s.ledger.external(String(account),-cost,"区域影响力投资","%s/%s" % [org_id,well_id], context):
		return _failure("影响力预算不足")
	if not influence_points.has(well_id):
		influence_points[well_id] = {}
	var bonus: Dictionary = influence_points[well_id]
	bonus[org_id] = int(bonus.get(org_id,0)) + accepted
	s.market_changed.emit()
	return _success("已投射 %d 点影响力，支出 %d Cr" % [accepted,cost])

func office_source_valid(s: UniverseState, person: PersonState, source: StringName) -> bool:
	match source:
		&"public": return person.id.begins_with("office_applicant_")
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
			if payer == &"personal":
				account = "player"
			elif payer == &"treasury":
				var capital := region(government.capital)
				if capital:
					account = capital.treasury
			var context := s.actor_context(String(government.leader), "政府首脑决定", "政府首脑")
			if account.is_empty() or s.ledger.cash(account) < salary or not s.ledger.external(account,-salary,"政府负责人薪酬","%s/%s" % [gov_id,role], context):
				_release_office(s,gov_id,role)

func basis_points(id: StringName) -> int:
	var r := region(id)
	return r.tax_bps if r and tax_enabled else 0

## 先折算整万、再算余数，整单四舍五入；避免按件或浮点小数重复舍入。
@warning_ignore("integer_division")
static func portion(amount: int, bps: int, rounded := false) -> int:
	return amount / 10000 * bps + ((amount % 10000) * bps + (5000 if rounded else 0)) / 10000

func quote_sale(s: UniverseState, id: StringName, gross: int) -> RegionalSaleQuote:
	var result := RegionalSaleQuote.new()
	result.well = id
	if not s.wells.has(id) or gross < 0 or gross > AccountLedger.LIMIT:
		return result
	result.ok = true
	result.gross = gross
	result.net = gross
	var r := region(id)
	if not r:
		return result
	result.treasury = r.treasury
	result.holder = r.holder
	result.term = r.term
	result.version = r.version
	result.rate = basis_points(id)
	result.tax = portion(gross,result.rate,true)
	result.net = gross - result.tax
	result.share = portion(result.tax,r.share_bps) if r.kind == RegionalState.Authority.ENTERPRISE else 0
	result.retained = result.tax - result.share
	return result

func append_payment(rows: Array, quote: RegionalSaleQuote, station: StringName, seller: StringName, ref: String, reason: String,
		s: UniverseState = null, seller_context: Dictionary = {}, contexts: Array = []) -> void:
	var source := "sys:" + String(station)
	var authority := region_authority_context(s, quote.well) if s != null else {}
	if quote.net > 0:
		rows.append([source, seller, quote.net, reason, ref])
		contexts.append(seller_context)
	if quote.retained > 0:
		rows.append([source, quote.treasury, quote.retained, "商品税 · 地方留存", ref])
		contexts.append(authority)
	if quote.share > 0:
		rows.append([source, quote.holder, quote.share, "商品税 · 企业分成", ref])
		contexts.append(authority)

## 仅在账本、库存与货舱付款完成后调用一次。
func record_sale(s: UniverseState, quote: RegionalSaleQuote, quantity: int, convoy: bool) -> void:
	var r := region(quote.well)
	if not r:
		return
	r.activity.sales += 1
	r.activity.units += quantity
	r.activity.arrivals += int(convoy)
	r.activity.gross += quote.gross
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

func qualification(s: UniverseState, id: StringName) -> Dictionary:
	var co := s.enterprise.company(s, id)
	if not co:
		return {}
	var fleet := s.enterprise.assets(s, id)
	var ships := fleet.filter(func(ship: ConvoyState) -> bool: return not ship.waiting_repair and ship.phase != ConvoyState.Phase.REBUILD).size()
	var trips: int = co.stats.deliveries
	var balance := s.ledger.cash(id)
	var reserve := s.enterprise.reserve(s, co)
	var enough := balance >= PRICE + reserve
	var control := majority(s, id)
	var ready := bool(ships > 0 and trips >= 3 and enough and control and not co.manager.is_empty())
	return {"id":id,"control":control,"ships":ships,"trips":trips,"cash":balance,
		"reserve":reserve,"shortfall":maxi(0,PRICE+reserve-balance),"ok":ready}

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
		"end":r.deadline+TERM_LENGTH,"fee":PRICE,"share":SHARE,"serial":_request_id}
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
	if q.is_empty() or not q.ok:
		return _failure("资格或余额已变化，请核对")
	if not s.ledger.external(company,-PRICE,"ISA 企业治权费",_term_ref(r), s.actor_context("player", "股东决定", "控股股东")):
		return _failure("付款失败，未预约")
	_service_profit(s, company,-PRICE)
	r.reservation = {"company":company,"fee":PRICE,"ref":_term_ref(r)}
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

func conquest_quote(s: UniverseState, company: StringName, well_id: StringName) -> Dictionary:
	var r := region(well_id)
	if not r:
		return _failure("该重力井没有可接管的治权")
	if not s.equity.companies.has(company):
		return _failure("企业不存在")
	var defense := influence_of(s,well_id,r.holder)
	var required := maxi(CONQUEST_MIN_INFLUENCE,defense+CONQUEST_MARGIN)
	return {
		"ok":true, "well":well_id, "holder":r.holder, "defense":defense,
		"required":required, "current":influence_of(s,well_id,company), "cost":CONQUEST_COST,
	}

func occupy(s: UniverseState, company: StringName, well_id: StringName) -> Dictionary:
	var r := region(well_id)
	if not r:
		return _failure("该重力井没有可接管的治权")
	var co := s.enterprise.company(s,company)
	if not co:
		return _failure("只有玩家在营企业可发动强制接管")
	if not majority(s,company):
		return _failure("需要控制该企业")
	if r.holder == company:
		return _failure("该企业已经在治理此区域")
	var quote := conquest_quote(s,company,well_id)
	if not quote.ok:
		return quote
	if int(quote.current) < int(quote.required):
		return _failure("影响力不足：现有 %d，需要 %d" % [quote.current,quote.required])
	var available := s.enterprise.assets(s,company).filter(
		func(ship: ConvoyState) -> bool: return not ship.waiting_repair and ship.phase != ConvoyState.Phase.REBUILD).size()
	if available <= 0:
		return _failure("没有可出动的货船")
	if s.ledger.cash(company) < CONQUEST_COST:
		return _failure("强制接管预算不足")
	if not _restore_fee(s,r):
		return _failure("无法处理现有企业授权预约")
	if not s.ledger.external(company,-CONQUEST_COST,"强制接管",_term_ref(r), s.actor_context("player", "股东决定", "控股股东")):
		return _failure("强制接管预算不足")
	_service_profit(s,company,-CONQUEST_COST)
	_transition(s,r,company,true,&"conquest")
	s.market_changed.emit()
	return _success("%s 已强制接管 %s" % [s.equity.title(company),s.get_well(well_id).display_name])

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
	r.pending = {}
	r.reservation = {}
	r.administrator = &""
	r.assigning_manager = &""
	r.note = "强制接管；延续已生效政策" if origin == &"conquest" else "任期交接；延续已生效政策"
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
			r.pending = {}
			r.note = "经理变更，旧授权及草案已撤销"
			_notice(s,r,r.note,id,r.term)

func policy(s: UniverseState, id: StringName, actor: StringName, term: int, version: int, bps: int, budget: int) -> Dictionary:
	var r := region(id)
	if not r or not can_manage(s,r,actor) or r.term != term or r.version != version:
		return _failure("权限、任期或报价已改变")
	if r.deadline >= 0 and s.clock.cycle+1 >= r.deadline:
		return _failure("本任期已没有可生效周期")
	if bps < 0 or bps > TAX_LIMIT or bps % 100 != 0 or budget < 0 or budget >= COST.size():
		return _failure("政策范围无效")
	if not r.pending.is_empty() and r.pending.actor != actor:
		return _failure("已有另一名获权人提交的待生效政策")
	r.version += 1
	r.pending = {"actor":actor,"rate":bps,"service":budget,"cycle":s.clock.cycle+1,
		"term":r.term,"mandate":r.mandate}
	return _success("政策已排程，星历 %s 生效" % GameCalendar.short_label(s.clock.cycle+1))

func _notice(s: UniverseState, r: RegionalState, title: String, company: StringName, requested_term: int) -> void:
	s.tablet.messages.region_event(s.clock.cycle,r.well,company,requested_term,title)

func close_period(s: UniverseState) -> void:
	for r: RegionalState in regions.values():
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
		r.activity.actual = actual
		r.activity.cost = COST[actual]
		r.activity.closing = s.ledger.cash(r.treasury)
		r.periods.push_back(r.activity)
		if r.periods.size() > 60:
			r.periods.pop_front()
		if dirty:
			s.well_changed.emit(r.well, UniverseState.Change.INFO)

func begin_period(s: UniverseState) -> void:
	var cycle := s.clock.cycle
	_pay_offices(s)
	for r: RegionalState in regions.values():
		if r.deadline == cycle:
			_transition(s,r,r.reservation.get("company",FALLBACK),true)
		if r.deadline >= 0 and cycle == r.deadline-WINDOW:
			_notice(s,r,"下一任企业治权开放申请",r.holder,r.term)
		if r.administrator != &"" and not director_valid(s,r):
			manager_changed(s,r.holder)
		if not r.pending.is_empty() and r.pending.cycle <= cycle:
			var next := r.pending
			r.pending = {}
			if next.term == r.term and next.mandate == r.mandate and can_manage(s,r,next.actor):
				r.tax_bps = next.rate
				r.service = next.service
				r.version += 1
				_notice(s,r,"区域政策已生效",r.holder,r.term)
		r.open_period(cycle,s.ledger.cash(r.treasury))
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
	var result := policy(s,r.well,r.administrator,r.term,r.version,target,next)
	r.note = "近五期公共留存 %d Cr；已按方针排程" % income if result.ok else result.reason

func transactions(s: UniverseState, r: RegionalState, offset: int, kind: int = 0) -> Array:
	if not can_manage(s,r):
		return []
	var rows: Array = s.ledger.history.get(r.treasury, [])
	if kind != 0:
		rows = rows.filter(func(row: Dictionary) -> bool: return (row.dst == r.treasury) == (kind == 1))
	return rows.slice(maxi(0,offset)*12,maxi(0,offset)*12+12)
