class_name CivicAffairs
extends RefCounted

## 只约束本公开民用补贴／援助计划。不会更改治权、战争、私人物资采购或普通航行。
const REGION := CivilianOperations.FIELD
const PARTIES := [&"qiming_civil",&"iron_civil"]
const ESCROW := "civic_aid_budget"
const FUEL := &"fusion_cell"
const MIN_CASH := 30
const MIN_TERM := 24
const MAX_TERM := 72
const PLAN_LIMIT := 64
enum Posture { NEUTRAL, DISPUTE, PUBLIC_RESTRICTION, COOPERATION, MUTUAL_AID_ALLIANCE }
var mandate: Dictionary = {}
var restrictions: Dictionary = {}
var current: CivicAccord
var previous: Array[CivicAccord] = []
var next_id := 1
var qualified_for_alliance := false
var plans: Dictionary = {}

func _init() -> void:
	current = CivicAccord.new()
	current.phase = CivicAccord.Phase.ENDED

func setup(s: UniverseState) -> void:
	s.ledger.open(ESCROW)

static func posture_title(value: int) -> String:
	return ["中立公域","局部政务争议","公开敌对／暂停援助","民用合作","民用互助联盟"][value]

func posture(s: UniverseState) -> int:
	if not restrictions.is_empty(): return Posture.PUBLIC_RESTRICTION
	if current.phase==CivicAccord.Phase.ACTIVE and s.clock.cycle<current.ends:
		return Posture.MUTUAL_AID_ALLIANCE if current.grade==CivicAccord.Grade.MUTUAL_AID_ALLIANCE else Posture.COOPERATION
	if _intake_disputed(s): return Posture.DISPUTE
	return Posture.NEUTRAL

func _wider_public_restriction(s: UniverseState) -> bool:
	return s.public_security.relation_state==PublicSecurityOrder.Relation.GLOBAL_WAR


## Already signed aid keeps the original termination rule: an explicit
## applicable dispute, never an unsigned discussion or expired old authority.
func _has_dispute(s: UniverseState) -> bool:
	return _intake_disputed(s,true)


## Inquiry or unsigned counterterms cannot create a new bilateral entitlement.
func _intake_disputed(s: UniverseState, explicit_only := false) -> bool:
	if _wider_public_restriction(s): return true
	for site in GovernmentPeerService.SCOPES:
		if explicit_only and s.peer_claims.relation(site)!=GovernmentPeerService.Relation.LOCAL_DISPUTE:
			continue
		var sides := s.peer_claims.civilian_dispute_parties(s,site)
		if sides.has(PARTIES[0]) and sides.has(PARTIES[1]): return true
	return false


func _result(ok: bool, detail: String) -> Dictionary:
	return {"ok":ok,"reason":detail}

func _other(id: StringName) -> StringName:
	return PARTIES[1] if id==PARTIES[0] else PARTIES[0]

func can_represent(s: UniverseState, govt: StringName) -> bool:
	var g := s.governance.governments.get(govt) as GovernmentState
	if not g or not PARTIES.has(govt): return false
	return g.leader==&"player" or g.offices.get(&"administration",{}).get("holder","")=="player" \
			or (mandate.has(govt) and s.reputation.rating(govt,&"player")>=12)

func authorize(s: UniverseState, actor: StringName, govt: StringName) -> Dictionary:
	if actor!=&"player" or not PARTIES.has(govt) or s.reputation.rating(govt,&"player")<12:
		return _result(false,"只为具名履约信誉达到 +12 的本人授予此公域援助联络权")
	if can_represent(s,_other(govt)):
		return _result(false,"同一人不能为双方签署")
	mandate[govt] = true
	s.market_changed.emit()
	return _result(true,"只授权公开民用援助，不授予治权或其他行动权")

func _side(s: UniverseState,actor: StringName,gov: StringName) -> bool:
	return actor==&"player" and PARTIES.has(gov) and can_represent(s,gov) and not can_represent(s,_other(gov))

func _capital(s: UniverseState, id: StringName) -> RegionalState:
	var g := s.governance.governments.get(id) as GovernmentState
	var capital := s.governance.region(g.capital) if g else null
	return capital if capital and capital.holder==id and capital.kind==RegionalState.Authority.GOVERNMENT else null

func share(grade: int) -> int:
	return 36 if grade==CivicAccord.Grade.MUTUAL_AID_ALLIANCE else 24

func fee(grade: int) -> int:
	return 20 if grade==CivicAccord.Grade.MUTUAL_AID_ALLIANCE else 12

func _share(grade: int) -> int:
	return share(grade)

func _fee(grade: int) -> int:
	return fee(grade)

func propose(s: UniverseState,actor: StringName,gov: StringName,grade: int,term: int) -> Dictionary:
	if not _side(s,actor,gov) or current.pending() or current.phase==CivicAccord.Phase.ACTIVE \
			or not restrictions.is_empty() or _intake_disputed(s):
		return _result(false,"需要本方独立授权、可协商的公开关系，且没有未结束协议")
	if grade not in [CivicAccord.Grade.COOPERATION,CivicAccord.Grade.MUTUAL_AID_ALLIANCE] \
			or (grade==CivicAccord.Grade.MUTUAL_AID_ALLIANCE and not qualified_for_alliance) or term<12 or term>MAX_TERM:
		return _result(false,"须已有一次双方协作资助且真实完工的任务，才可签民用互助联盟；期限 12～72 周期")
	var left := _capital(s,gov)
	if not left or s.ledger.cash(left.treasury)<MIN_CASH+_share(grade):
		return _result(false,"本方资金不足；没有发出承诺")
	if current.id>0:
		previous.push_front(current)
		if previous.size()>24: previous.pop_back()
	current = CivicAccord.new()
	current.id = next_id
	next_id += 1
	current.first = gov
	current.other = _other(gov)
	current.awaiting = current.other
	current.representative = gov
	current.grade = grade
	current.term = term
	current.answer = s.clock.cycle+2
	current.deadline = s.clock.cycle+10
	current.note = "玻璃浅滩公域承诺待回应，双方尚未付款"
	s.market_changed.emit()
	return _result(true,current.note)

func respond(s: UniverseState,actor: StringName,side: StringName,id: int,revision: int,choice: StringName,term: int) -> Dictionary:
	if not _side(s,actor,side) or not current.pending() or current.awaiting!=side \
			or current.id!=id or current.revision!=revision or s.clock.cycle>=current.deadline:
		return _result(false,"当前主体没有这份条款的答复权")
	return _reply(s,choice,term)

func _reply(s: UniverseState,choice: StringName,term: int = MIN_TERM) -> Dictionary:
	match choice:
		&"decline":
			return _close(s,CivicAccord.Phase.DECLINED,"未同意公共援助；无资金移动、无治权变化")
		&"counter":
			if term<12 or term>MAX_TERM or current.revision>=4: return _result(false,"还价期限须为 12～72 周期")
			current.awaiting = current.other if current.awaiting==current.first else current.first
			current.term = term
			current.revision += 1
			current.answer = s.clock.cycle+2
			current.phase = CivicAccord.Phase.COUNTERED
			current.note = "公开的新期限待对方签署；原条款不生效"
			s.market_changed.emit()
			return _result(true,current.note)
		&"accept":
			return _activate(s)
	return _result(false,"未知回复")

func _activate(s: UniverseState) -> Dictionary:
	if not current.pending() or not can_represent(s,current.representative) or _intake_disputed(s) or not restrictions.is_empty():
		return _result(false,"当前政治状态下未取得共同公开许可")
	var left := _capital(s,current.first)
	var right := _capital(s,current.other)
	var contribution := _share(current.grade)
	if not left or not right or s.ledger.cash(left.treasury)<MIN_CASH+contribution or s.ledger.cash(right.treasury)<MIN_CASH+contribution:
		return _result(false,"某一方公共预算不足：双方均不扣款、承诺未生效")
	var rows := [[left.treasury,ESCROW,contribution,"公域民用援助托管",current.ref()],
		[right.treasury,ESCROW,contribution,"公域民用援助托管",current.ref()]]
	if not s.ledger.batch(rows,"",[s.governance.region_authority_context(s,left.well),s.governance.region_authority_context(s,right.well)]):
		return _result(false,"扣款失败；双方未缴")
	left.activity.aid_paid += contribution
	right.activity.aid_paid += contribution
	current.first_left = contribution
	current.other_left = contribution
	current.starts = s.clock.cycle
	current.ends = s.clock.cycle+current.term
	return _close(s,CivicAccord.Phase.ACTIVE,"双方已实付托管，仅可用于当前公域合格支援船，不转移地区或资产")

func _close(s: UniverseState,phase: int,note: String) -> Dictionary:
	current.phase = phase
	current.revision += 1
	current.note = note
	s.market_changed.emit()
	return _result(true,note)

func withdraw(s: UniverseState,actor: StringName,gov: StringName) -> Dictionary:
	if not _side(s,actor,gov) or not (current.pending() or current.phase==CivicAccord.Phase.ACTIVE):
		return _result(false,"没有本方可撤出的公域承诺")
	if current.phase==CivicAccord.Phase.ACTIVE and not _refund(s): return _result(false,"资金未能按原金库返还")
	return _close(s,CivicAccord.Phase.WITHDRAWN,"退出公域援助；已结服务保持，未花预算退回原金库")

func restrict(s: UniverseState,actor: StringName,gov: StringName,enable: bool) -> Dictionary:
	if not _side(s,actor,gov) or (enable and (not _intake_disputed(s) or current.phase==CivicAccord.Phase.ACTIVE)):
		return _result(false,"只可在确有公开争议且无现行协议时限制公共援助")
	if enable:
		restrictions[gov] = {"cycle":s.clock.cycle,"reason":"关联辖区公开政务争议；冻结签署和补贴资格"}
	else:
		restrictions.erase(gov)
	s.market_changed.emit()
	return _result(true,"仅调整公域援助权限，普通航线和当地归属不变")

func _refund(s: UniverseState) -> bool:
	var left := _capital(s,current.first)
	var right := _capital(s,current.other)
	var rows := []
	if current.first_left>0: rows.append([ESCROW,left.treasury if left else String(current.first),current.first_left,"未用公共援助退款",current.ref()])
	if current.other_left>0: rows.append([ESCROW,right.treasury if right else String(current.other),current.other_left,"未用公共援助退款",current.ref()])
	if not rows.is_empty() and not s.ledger.batch(rows): return false
	if left: left.activity.aid_refunded += current.first_left
	if right: right.activity.aid_refunded += current.other_left
	current.first_left = 0
	current.other_left = 0
	return true

func _payer(s: UniverseState,plan: CivicDutyPlan) -> CompanyState:
	var building := s.enterprise.company(s,plan.company)
	return building if building and plan.actor==&"player" and building.manager=="player" else null

func hint(s: UniverseState,company: StringName,ship_id: StringName) -> Dictionary:
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	if not ship or ship.company!=company: return {"reachable":false,"cost":0,"cycles":0,"site":&""}
	var market := s.market_for(ship.station)
	var distance: int = s.civil_ops.reachable(s,ship.well).get(REGION,-1)
	var quote := market.preview_trade(FUEL,1,true) if market else {}
	return {"reachable":distance>=0,"cost":quote.get("total",0),"cycles":maxi(1,2*distance),"site":ship.station}

func schedule(s: UniverseState,actor: StringName,company: StringName,ship_id: StringName,repeat: bool,cap: int) -> Dictionary:
	var firm := s.enterprise.company(s,company)
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	if actor!=&"player" or not firm or firm.manager!="player" or not ship or ship.company!=company or cap<1 or cap>500:
		return _result(false,"只有当值经理可为本组织货船排班，单次电池价格上限 1～500 Cr")
	# 班表以船号为键：每艘船各有一张班表，合并后原属两家公司的班表可并存于存续公司名下。
	var plan := plans.get(ship_id) as CivicDutyPlan
	if plan and (plan.enabled or s.civil_ops.excluded(plan.ship)):
		return _result(false,"该船已有班表或仍在作业，先停止前一班或等它返港")
	if not plan:
		if plans.size()>=PLAN_LIMIT: return _result(false,"班表上限已达")
		plan = CivicDutyPlan.new()
		plans[ship_id] = plan
	plan.company = company
	plan.ship = ship_id
	plan.actor = actor
	plan.enabled = true
	plan.repeat = repeat
	plan.cap = cap
	plan.due = s.clock.cycle+1
	plan.note = "已授权等待复核；分配成功前不采购、不占用普通航次"
	s.market_changed.emit()
	return _result(true,plan.note)


## 停止指定船的班表；不指定船号时停止该公司全部在班班表。
func stop(s: UniverseState,actor: StringName,company: StringName,ship_id: StringName = &"") -> Dictionary:
	if actor!=&"player":
		return _result(false,"没有可取消的本人班表")
	var targets: Array[CivicDutyPlan] = []
	if not ship_id.is_empty():
		var chosen := plans.get(ship_id) as CivicDutyPlan
		if chosen and chosen.company==company: targets.append(chosen)
	else:
		for plan: CivicDutyPlan in plans.values():
			if plan.company==company: targets.append(plan)
	var stopped := false
	var note := ""
	for plan in targets:
		if not _payer(s,plan) or not plan.enabled:
			continue
		var job := s.civil_ops.jobs.get(plan.ship) as CivilianJob
		if job and job.id==plan.job: s.civil_ops.recall_field(s,plan.ship,"授权主管撤回本班")
		plan.enabled = false
		plan.note = "已停止后续采购与排班；已出发的船安全返航，已消耗补给不凭空退回"
		stopped = true
		note = plan.note
	if not stopped:
		return _result(false,"没有可取消的本人班表")
	s.market_changed.emit()
	return _result(true,note)

func _route_plan(s: UniverseState,plan: CivicDutyPlan) -> void:
	var firm := _payer(s,plan)
	if not firm:
		plan.enabled = false
		plan.note = "经理授权失效，已停止后续采购"
		return
	var ship := s.economy.fleet.ships.get(plan.ship) as ConvoyState
	if ship and not ship.planned_destination.is_empty():
		plan.note = "等待已排程靠泊或航次完成；未扣款"
		return
	if not ship or not s.civil_ops.can_start(s,"player",plan.company,plan.ship,CivilianOperations.FIELD_TASK).ok:
		plan.note = "等待目的区域可用和本船真实靠泊；未扣款"
		return
	if plan.held>0 and plan.home!=ship.station:
		plan.note = "已有电池在原补给站待领；不会重复买入"
		return
	var from_stock := plan.held>0
	if plan.held==0:
		var port := s.market_for(ship.station)
		var offer := port.preview_trade(FUEL,1,true)
		if offer.quantity!=1 or offer.total>plan.cap or s.ledger.cash(plan.company)<int(offer.total)+s.enterprise.reserve(s,firm):
			plan.note = "补给无库存、超过授权预算或营运准备金不足；未扣款"
			return
		if plan.company!=port.company_id and not s.ledger.transfer(String(plan.company),String(port.company_id),offer.total,
				"公域值守航次实物电池",plan.ref(),s.enterprise.manager_context(s,firm,"依本人保存的民用排班复核")):
			plan.note = "真实补给采购未过账，未派遣"
			return
		port.execute_buy(FUEL,1)
		plan.price_paid = offer.total
		plan.home = ship.station
		plan.held = 1
	var result := s.civil_ops.start(s,"player",plan.company,plan.ship,CivilianOperations.FIELD_TASK,false)
	if not result.ok:
		plan.enabled = false
		plan.note = "已购的电池留在本班名下，没有开航"
		return
	if from_stock:
		plan.held -= 1
	else:
		plan.held = 0
	plan.rounds += 1
	plan.job = s.civil_ops.jobs[plan.ship].id
	plan.note = "已耗用一组真实电池并出发，候补舰没有扣款"

func _grant(s: UniverseState,plan: CivicDutyPlan) -> void:
	if current.phase!=CivicAccord.Phase.ACTIVE or s.clock.cycle>=current.ends or _has_dispute(s) or not restrictions.is_empty() \
			or not s.reputation.permits(current.first,plan.company) or not s.reputation.permits(current.other,plan.company):
		return
	var portion := _fee(current.grade) >> 1
	if current.first_left<portion or current.other_left<portion: return
	if not s.ledger.transfer(ESCROW,String(plan.company),portion*2,"已完成公域支援补贴",
			"%s/duty/%d" % [current.ref(),plan.job],s.actor_context("","双边公共承诺自动核准")): return
	current.first_left -= portion
	current.other_left -= portion
	plan.paid_job = plan.job
	if current.grade==CivicAccord.Grade.COOPERATION: qualified_for_alliance = true

func advance(s: UniverseState) -> void:
	if current.pending():
		if s.clock.cycle>=current.deadline or not can_represent(s,current.representative) or not restrictions.is_empty() or _intake_disputed(s):
			_close(s,CivicAccord.Phase.ENDED,"提案到期、权限或政务状态变化；未扣款")
		elif s.clock.cycle>=current.answer and not can_represent(s,current.awaiting):
			if current.term<MIN_TERM and current.revision<4:
				_reply(s,&"counter",MIN_TERM)
			else:
				var reply := _reply(s,&"accept")
				if not reply.ok: _close(s,CivicAccord.Phase.DECLINED,reply.reason)
	elif current.phase==CivicAccord.Phase.ACTIVE and (s.clock.cycle>=current.ends or _has_dispute(s)):
		if _refund(s): _close(s,CivicAccord.Phase.ENDED,"公开承诺结束；余额已退还双方，普通航线照常")
	for plan: CivicDutyPlan in plans.values():
		var actual := s.civil_ops.jobs.get(plan.ship) as CivilianJob
		var bulletin: Dictionary = s.civil_ops.incidents.get(CivilianOperations.FIELD_TASK,{})
		if actual and actual.id==plan.job:
			if bulletin.get("assigned",0)==plan.job and bulletin.get("resolved",false) and plan.paid_job!=plan.job \
					and int(bulletin.get("last_cycle",-1))>=current.starts:
				_grant(s,plan)
			if actual.phase not in [CivilianJob.Phase.COMPLETE,CivilianJob.Phase.LOST]:
				continue
			plan.job = 0
			plan.due = s.clock.cycle+24
			plan.enabled = plan.enabled and plan.repeat
			plan.note = "本班已结束；未来排班仍需核验船只、补给与当值权限"
		if plan.enabled and s.clock.cycle>=plan.due: _route_plan(s,plan)
