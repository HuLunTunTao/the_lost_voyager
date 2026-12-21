class_name GovernmentPeerService
extends RefCounted

## 双边关系是公开且限于一个民用辖区；不产生命令、军事实体、全局敌对或武力接管。
const SCOPES := [&"amber_forge",&"twin_tide"]
const LIMIT := 30
const MIN_ACCEPT := 180
const MIN_COUNTER := 70
const ANSWER_DELAY := 2
const PACT_SHARE := 12
const MIN_RESERVE := 30

enum Relation { ORDINARY, TALKS, LOCAL_DISPUTE, SETTLED, COOPERATION }
enum RackStep { NONE, HEARING, REFERRAL }
var mandates: Dictionary = {}
var cases: Array[PeerClaim] = []
var relations: Dictionary = {}
var next_id := 1
var rack_liaison := RackLiaison.new()

static func relation_label(status: int) -> String:
	return ["正常往来","会谈中（无强制行动）","局部政治争议","已降级／解决","民用合作生效"][status]

func _result(ok: bool,msg: String) -> Dictionary:
	return {"ok":ok,"reason":msg}

func current(well: StringName) -> PeerClaim:
	for item: PeerClaim in cases:
		if item.well==well: return item
	return null

func relation(well: StringName) -> int:
	return int(relations.get(well,{}).get("status",Relation.ORDINARY))

## An effective dispute for new civilian commitments, not the presentation
## phase of the latest proposal. Verify its original authority and same term.
func civilian_dispute_parties(s: UniverseState, well: StringName) -> Array[StringName]:
	var region := s.governance.region(well)
	if not _region_valid(s,region): return []
	var row: Dictionary = relations.get(well,{})
	if row.has("civil_dispute"):
		var standing: Dictionary = row.civil_dispute
		if standing.holder==region.holder and standing.term==region.term:
			return _civic_sides(standing.parties)
		return []
	# Existing saves have no marker. Recover only from a retained applicable
	# refusal/expiry, or a pending ordinary mediation whose filing required one.
	if int(row.get("status",Relation.ORDINARY)) not in [Relation.TALKS,Relation.LOCAL_DISPUTE,Relation.ORDINARY]:
		return []
	var recorded := int(row.get("case_id",0))
	var matched := false
	for item: PeerClaim in cases:
		if item.well!=well or item.id>recorded: continue
		if not matched:
			if item.id!=recorded: return []
			matched = true
		if item.term!=region.term or item.incumbent!=region.holder: return []
		if is_rack_case(item): continue
		if item.status==PeerClaim.Status.AGREED or item.kind==PeerClaim.Kind.PACT: return []
		if (item.kind==PeerClaim.Kind.MEDIATION
				or item.status in [PeerClaim.Status.REJECTED,PeerClaim.Status.EXPIRED]
				or (item.id==recorded and row.status==Relation.LOCAL_DISPUTE)):
			return _civic_sides([item.claimant,item.counterpart])
	return []


func _civic_sides(values: Array) -> Array[StringName]:
	var result: Array[StringName] = []
	result.assign(values)
	return result


func can_mediate_civilian_dispute(s: UniverseState, well: StringName, one: StringName, other: StringName) -> bool:
	var parties := civilian_dispute_parties(s,well)
	return one!=other and parties.has(one) and parties.has(other)


func qualified(s: UniverseState, gov: StringName) -> bool:
	var leader := s.governance.governments.get(gov) as GovernmentState
	return leader!=null and (leader.leader==&"player"
		or leader.offices.get(&"administration",{}).get("holder","")=="player"
		or (mandates.get(gov,false) and s.reputation.rating(gov,&"player")>=12))

func _direct_representative(s: UniverseState, gov: StringName) -> bool:
	var state := s.governance.governments.get(gov) as GovernmentState
	return state!=null and (state.leader==&"player"
		or state.offices.get(&"administration",{}).get("holder","")==&"player")

func conflicting_party(s: UniverseState, gov: StringName) -> StringName:
	for well in SCOPES:
		var pair := available_pair(s,well)
		if not pair.has(gov): continue
		var other := pair[0] if pair[1]==gov else pair[1]
		if qualified(s,other): return other
	return &""

func can_revoke_mandate(s: UniverseState, gov: StringName) -> bool:
	return mandates.has(gov) and not _direct_representative(s,gov)

func authorize(s: UniverseState, actor: StringName, gov: StringName) -> Dictionary:
	if actor!=&"player" or not s.governance.governments.has(gov) or s.reputation.rating(gov,&"player")<12:
		return _result(false,"此政府仅向已取得公开履约信誉的本人签发试点联络授权")
	if not conflicting_party(s,gov).is_empty():
		return _result(false,"同一人不能为双方签署")
	mandates[gov] = true
	s.market_changed.emit()
	return _result(true,"已签发限于两个试点辖区的民事联络授权；不是政府首脑或军事任命")

func revoke_mandate(s: UniverseState, actor: StringName, gov: StringName) -> Dictionary:
	if actor!=&"player" or not s.governance.governments.has(gov) or not mandates.has(gov):
		return _result(false,"没有可撤回的本方民事联络授权")
	if _direct_representative(s,gov):
		return _result(false,"现任政府首脑或官员身份不能通过撤回联络授权解除")
	mandates.erase(gov)
	for item: PeerClaim in cases:
		if item.active() and not is_rack_case(item) and item.player_signatory==gov:
			_finish(s,item,PeerClaim.Status.SUPERSEDED,Relation.ORDINARY,
				"本方撤回民事联络授权；待决案失效，无付款或移交。")
	s.market_changed.emit()
	return _result(true,"已撤回本方民事联络授权；既有待决案失效，其他授权不受影响")

func rack_offer(s: UniverseState, well: StringName, gov: StringName) -> Array[int]:
	if well!=PublicForgeRefit.WELL or gov!=PublicForgeRefit.GOVERNMENT or qualified(s,gov) or not s.reputation.permits(gov,&"player"):
		return []
	if rack_liaison.phase!=RackLiaison.Phase.NONE: return []
	return s.forge_refit.liaison_evidence(s)


func apply_rack_liaison(s: UniverseState, actor: StringName, well: StringName, gov: StringName,
		project: String, expected: Array[int]) -> Dictionary:
	var proof := rack_offer(s,well,gov)
	if actor!=&"player" or project!=s.forge_refit.project_ref() or proof.is_empty() or proof!=expected:
		return _result(false,"须是本任期已完工的实名材料验收；无有效新申请。")
	var docket := RackLiaison.new()
	docket.project = project
	docket.person = actor
	docket.authority = gov
	docket.signer = PublicForgeRefit.SIGNER
	docket.well = well
	docket.term = s.forge_refit.term
	docket.evidence = proof
	docket.phase = RackLiaison.Phase.REVIEW
	docket.filed = s.clock.cycle
	rack_liaison = docket
	s.market_changed.emit()
	return _result(true,"已向赤铁自治政府现任签署人送审，只申请琥珀炉本任期听证联络。")


func _review_rack(s: UniverseState) -> void:
	var docket := rack_liaison
	if not docket or docket.phase!=RackLiaison.Phase.REVIEW or s.clock.cycle<docket.filed+RackLiaison.REVIEW_TICKS: return
	docket.reviewed = s.clock.cycle
	docket.phase = RackLiaison.Phase.ISSUED if docket.same_term(s) \
		and s.forge_refit.liaison_evidence(s)==docket.evidence else RackLiaison.Phase.DENIED
	s.market_changed.emit()


func rack_active(s: UniverseState, well: StringName, gov: StringName) -> bool:
	return rack_liaison!=null and well==rack_liaison.well and gov==rack_liaison.authority \
		and rack_liaison.phase==RackLiaison.Phase.ISSUED and rack_liaison.same_term(s)


func _rack_pair(s: UniverseState, well: StringName, gov: StringName) -> Array[StringName]:
	if not rack_active(s,well,gov) or qualified(s,gov):
		return []
	var pair := available_pair(s,well)
	return pair if pair.size()==2 and pair[0]==gov and not qualified(s,pair[1]) else []


func can_convene_rack(s: UniverseState, well: StringName, gov: StringName) -> bool:
	var pair := _rack_pair(s,well,gov)
	var prior := current(well)
	return not pair.is_empty() and rack_liaison.hearing==0 and relation(well)==Relation.ORDINARY \
		and (not prior or not prior.active()) and _money(s,_capital(s,pair[1]),MIN_ACCEPT)


func convene_rack(s: UniverseState, actor: StringName, well: StringName, gov: StringName, project: String) -> Dictionary:
	if actor!=&"player" or not can_convene_rack(s,well,gov) or project!=rack_liaison.project:
		return _result(false,"本任期权限、对方预算或听证案号不符；未发案。")
	var pair := _rack_pair(s,well,gov)
	return _file(s,well,pair[1],gov,gov,PeerClaim.Kind.CLAIM,MIN_ACCEPT,RackStep.HEARING)


func can_refer_rack(s: UniverseState, well: StringName, gov: StringName, item: PeerClaim) -> bool:
	return item!=null and not _rack_pair(s,well,gov).is_empty() and item.id==rack_liaison.hearing \
		and rack_liaison.referral==0 and item.active() and item.kind==PeerClaim.Kind.CLAIM \
		and item.awaiting==gov and s.clock.cycle<item.deadline and _valid(s,item)


func refer_rack(s: UniverseState, actor: StringName, well: StringName, gov: StringName,
		case_id: int, revision: int) -> Dictionary:
	var item := current(well)
	if actor!=&"player" or not can_refer_rack(s,well,gov,item) or item.id!=case_id or item.revision!=revision:
		return _result(false,"仅可转送该案卷的当前未签署提案；没有批准或驳回。")
	# Record the referral, not a sovereign rejection. The original proposal can never settle.
	item.status = PeerClaim.Status.SUPERSEDED
	item.revision += 1
	item.closed = s.clock.cycle
	item.note = "联络员登记意见并转送调停。原条件未获批准或驳回，无移交与付款。"
	return _file(s,well,gov,item.claimant,gov,PeerClaim.Kind.MEDIATION,0,RackStep.REFERRAL)


func is_rack_case(item: PeerClaim) -> bool:
	return rack_liaison!=null and item.id in [rack_liaison.hearing,rack_liaison.referral]


func valid_rack_state(s: UniverseState) -> bool:
	if not rack_liaison: return true
	if not rack_liaison.valid_state(s) or rack_liaison.hearing>=next_id or rack_liaison.referral>=next_id:
		return false
	for item: PeerClaim in cases:
		if not is_rack_case(item): continue
		var hearing := item.id==rack_liaison.hearing
		if item.well!=rack_liaison.well or item.term!=rack_liaison.term or item.incumbent!=rack_liaison.authority \
				or item.player_signatory!=rack_liaison.authority or item.status==PeerClaim.Status.COUNTERED \
				or item.status==PeerClaim.Status.REJECTED or item.opened<rack_liaison.reviewed:
			return false
		if hearing:
			if item.kind!=PeerClaim.Kind.CLAIM or item.counterpart!=rack_liaison.authority \
					or item.awaiting!=rack_liaison.authority or item.amount!=MIN_ACCEPT or item.status==PeerClaim.Status.AGREED:
				return false
		elif item.kind!=PeerClaim.Kind.MEDIATION or item.claimant!=rack_liaison.authority \
				or item.awaiting!=item.counterpart or item.amount!=0:
			return false
	return true


func _region_valid(s: UniverseState, r: RegionalState) -> bool:
	if not r or r.well not in SCOPES or not r.recognized or r.kind!=RegionalState.Authority.GOVERNMENT:
		return false
	for gov: GovernmentState in s.governance.governments.values():
		if gov.capital==r.well: return false
	return true

func _neighbors(s: UniverseState, well: StringName, gov: StringName) -> bool:
	var definition := s.get_well(well)
	if not definition: return false
	for near in definition.connected_wells:
		var regional := s.governance.region(near)
		if regional and regional.holder==gov and regional.kind==RegionalState.Authority.GOVERNMENT: return true
	return false

func available_pair(s: UniverseState, well: StringName) -> Array[StringName]:
	var out: Array[StringName] = []
	var r := s.governance.region(well)
	if not _region_valid(s,r): return out
	# 在既有关系中保留对方身份；即使辖区已合法交接，也可继续调停或签订合作。
	var previous: Dictionary = relations.get(well,{})
	var old: Array = previous.get("parties",[])
	var bid: StringName
	for id in s.governance.governments:
		if id==r.holder: continue
		if _neighbors(s,well,id) or old.has(id):
			bid = id
			break
	if bid!=&"": out.assign([r.holder,bid])
	return out

func _capital(s: UniverseState, gov: StringName) -> RegionalState:
	var entity := s.governance.governments.get(gov) as GovernmentState
	if not entity: return null
	var r := s.governance.region(entity.capital)
	return r if r and r.holder==gov and r.kind==RegionalState.Authority.GOVERNMENT else null

func capital_account(s: UniverseState, gov: StringName) -> String:
	var capital := _capital(s,gov)
	return capital.treasury if capital else ""

func _money(s: UniverseState, r: RegionalState, fee: int) -> bool:
	return r!=null and s.ledger.cash(r.treasury)>=fee+MIN_RESERVE

func propose(s: UniverseState, actor: StringName, gov: StringName, well: StringName, kind: int, fee: int) -> Dictionary:
	var pair := available_pair(s,well)
	if actor!=&"player" or pair.size()!=2 or not pair.has(gov) or not qualified(s,gov):
		return _result(false,"须以本案一方的有效授权出席")
	var other := pair[0] if pair[1]==gov else pair[1]
	if qualified(s,other):
		return _result(false,"同一代理人不得代两方签署")
	var previous := current(well)
	var r := s.governance.region(well)
	if previous and previous.active() and previous.kind==PeerClaim.Kind.INVITE \
			and previous.awaiting==gov and r and previous.term==r.term and previous.incumbent==r.holder:
		_close_invitation(s,previous,PeerClaim.Status.SUPERSEDED,
			"受邀方已独立提出正式条件；原邀请不构成同意。")
	return _file(s,well,gov,other,gov,kind,fee)

func invite(s: UniverseState, actor: StringName, well: StringName) -> Dictionary:
	var pair := available_pair(s,well)
	if actor!=&"player" or pair.size()!=2 or not qualified(s,pair[0]) or qualified(s,pair[1]):
		return _result(false,"只有现任方的独立代表可以邀请对方正式提出条件")
	var previous := current(well)
	if previous and previous.active():
		return _result(false,"该辖区已有待答复的双边案或邀请")
	if not _money(s,_capital(s,pair[1]),MIN_ACCEPT):
		return _result(false,"对方未准备好预算，未提出领土主张")
	var r := s.governance.region(well)
	var item := PeerClaim.new()
	item.id = next_id
	next_id += 1
	item.well = well
	item.incumbent = r.holder
	item.claimant = pair[0]
	item.counterpart = pair[1]
	item.awaiting = pair[1]
	item.player_signatory = pair[0]
	item.term = r.term
	item.kind = PeerClaim.Kind.INVITE
	item.amount = 0
	item.opened = s.clock.cycle
	item.answer_at = s.clock.cycle+ANSWER_DELAY
	item.deadline = s.clock.cycle+10
	item.note = "已请对方独立提出正式条件；邀请不是主张、授权或同意，尚未立案、无付款或移交。"
	cases.push_front(item)
	if cases.size()>LIMIT: cases.pop_back()
	s.market_changed.emit()
	return _result(true,item.note)

func _close_invitation(s: UniverseState,item: PeerClaim,status: int,msg: String) -> Dictionary:
	item.status = status
	item.revision += 1
	item.closed = s.clock.cycle
	item.note = msg
	s.market_changed.emit()
	return _result(status==PeerClaim.Status.REJECTED,msg)

func _file(s: UniverseState, well: StringName, from: StringName, to: StringName, represented: StringName,
		kind: int, fee: int, rack_step := RackStep.NONE) -> Dictionary:
	var r := s.governance.region(well)
	var previous := current(well)
	if previous and previous.active():
		return _result(false,"该辖区已有待答复的双边案")
	if kind==PeerClaim.Kind.CLAIM:
		if not _neighbors(s,well,from) or from==r.holder or to!=r.holder or fee<0 or fee>2500 or not _money(s,_capital(s,from),fee):
			return _result(false,"申请方须与该区相邻、有非负合法补偿预算且不是现任")
	elif kind==PeerClaim.Kind.MEDIATION:
		if rack_step!=RackStep.REFERRAL and not can_mediate_civilian_dispute(s,well,from,to):
			return _result(false,"只有公开的局部争议可提出调停")
		fee = 0
	elif kind==PeerClaim.Kind.PACT:
		if relation(well)!=Relation.SETTLED:
			return _result(false,"合作须基于已解决的公开关系")
		fee = PACT_SHARE
	else:
		return _result(false,"未知双边议题")
	var item := PeerClaim.new()
	item.id = next_id
	next_id += 1
	item.well = well
	item.incumbent = r.holder
	item.claimant = from
	item.counterpart = to
	item.awaiting = to
	item.player_signatory = represented
	item.term = r.term
	item.kind = kind
	item.amount = fee
	item.opened = s.clock.cycle
	item.answer_at = s.clock.cycle+ANSWER_DELAY
	item.deadline = s.clock.cycle+10
	item.note = "发起公开会谈；未改变治权，未扣款。"
	if rack_step==RackStep.HEARING:
		rack_liaison.hearing = item.id
		item.note = "本期联络员召开公开听证；对方条件待转送，无移交、付款或代签。"
	elif rack_step==RackStep.REFERRAL:
		rack_liaison.referral = item.id
		item.note = "转送双方零补偿调停；仅能清理本区公开会谈，不移交治权或拨款。"
	cases.push_front(item)
	if cases.size()>LIMIT: cases.pop_back()
	_mark(s,item,Relation.TALKS)
	s.market_changed.emit()
	return _result(true,item.note)

func _mark(s: UniverseState,item: PeerClaim,phase: int) -> void:
	var standing := civilian_dispute_parties(s,item.well)
	var region := s.governance.region(item.well)
	var record := {"status":phase,"parties":[item.claimant,item.counterpart],
		"case_id":item.id,"since":s.clock.cycle,"kind":item.kind,"cause":item.note}
	if _region_valid(s,region) and region.term==item.term and region.holder==item.incumbent:
		if phase==Relation.LOCAL_DISPUTE:
			standing.assign([item.claimant,item.counterpart])
		elif not is_rack_case(item) and item.status==PeerClaim.Status.AGREED \
				and standing.has(item.claimant) and standing.has(item.counterpart):
			standing.clear()
		if not standing.is_empty():
			record["civil_dispute"] = {"term":region.term,"holder":region.holder,"parties":standing}
	relations[item.well] = record

func respond(s: UniverseState,actor: StringName,well: StringName,case_id: int,revision: int,reply: StringName,fee := 0) -> Dictionary:
	var item := current(well)
	if actor!=&"player" or not item or item.id!=case_id or item.revision!=revision or not item.active() or is_rack_case(item) 			or not qualified(s,item.awaiting) or qualified(s,item.claimant if item.awaiting==item.counterpart else item.counterpart):
		return _result(false,"当前代表没有本版本答复权")
	return _respond(s,item,reply,fee)

func _valid(s: UniverseState,item: PeerClaim) -> bool:
	var r := s.governance.region(item.well)
	if is_rack_case(item):
		var pair := _rack_pair(s,item.well,item.player_signatory)
		var expected_kind := PeerClaim.Kind.CLAIM if item.id==rack_liaison.hearing else PeerClaim.Kind.MEDIATION
		return not pair.is_empty() and _region_valid(s,r) and r.term==item.term and r.holder==item.incumbent \
			and item.kind==expected_kind and (expected_kind==PeerClaim.Kind.CLAIM or item.amount==0) \
			and item.claimant in pair and item.counterpart in pair
	var represented := item.player_signatory
	# Published pending invitations alone could leave this field empty. Their
	# recorded incumbent is the counterpart invited to give an actual answer.
	# Preserve the serialized historical case; only a pending response rechecks it.
	if represented==&"" and item.kind==PeerClaim.Kind.CLAIM and item.counterpart==item.incumbent:
		represented = item.incumbent
	if item.kind==PeerClaim.Kind.INVITE:
		return _region_valid(s,r) and r.term==item.term and r.holder==item.incumbent \
			and item.amount==0 and item.awaiting==item.counterpart and represented==item.claimant \
			and qualified(s,represented)
	return _region_valid(s,r) and r.term==item.term and r.holder==item.incumbent \
		and represented in [item.claimant,item.counterpart] and qualified(s,represented)

func _finish(s: UniverseState,item: PeerClaim,status: int,state: int,msg: String) -> Dictionary:
	item.status = status
	item.revision += 1
	item.closed = s.clock.cycle
	item.note = msg
	_mark(s,item,state)
	s.tablet.messages.region_event(s.clock.cycle,item.well,&"",s.governance.region(item.well).term,
		"政府双边 · "+item.status_label(),item.case_ref())
	s.market_changed.emit()
	return _result(status in [PeerClaim.Status.AGREED,PeerClaim.Status.REJECTED],msg)

func _respond(s: UniverseState,item: PeerClaim,reply: StringName,fee := 0) -> Dictionary:
	if not item.active() or not _valid(s,item): return _result(false,"法定任期或代表权变化")
	if s.clock.cycle>=item.deadline: return _result(false,"回应期限已过")
	match reply:
		&"reject":
			if item.kind==PeerClaim.Kind.INVITE:
				return _close_invitation(s,item,PeerClaim.Status.REJECTED,
					"受邀方拒绝邀请；没有正式主张、付款、移交或新增争议。")
			var state := Relation.SETTLED if item.kind==PeerClaim.Kind.PACT else Relation.LOCAL_DISPUTE
			return _finish(s,item,PeerClaim.Status.REJECTED,state,"拒绝提案。现任、站点运营、资产与资金均不变。")
		&"counter":
			if item.kind!=PeerClaim.Kind.CLAIM or item.revision>=5 or fee<0 or fee>2500 					or (item.awaiting==item.claimant and not _money(s,_capital(s,item.claimant),fee)):
				return _result(false,"此条款不能还价，或超出本方财力/范围")
			item.amount = fee
			item.awaiting = item.claimant if item.awaiting==item.counterpart else item.counterpart
			item.revision += 1
			item.answer_at = s.clock.cycle+ANSWER_DELAY
			item.status = PeerClaim.Status.COUNTERED
			item.note = "新补偿条件已公开，旧报价失效。"
			s.market_changed.emit()
			return _result(true,item.note)
		&"accept":
			if item.kind==PeerClaim.Kind.INVITE:
				return _result(false,"邀请不是正式条款，须由受邀方另行提出主张")
			return _execute(s,item)
	return _result(false,"未知答复")

func _execute(s: UniverseState,item: PeerClaim) -> Dictionary:
	var rack_only := is_rack_case(item)
	if rack_only and (item.kind!=PeerClaim.Kind.MEDIATION or item.amount!=0):
		return _result(false,"联络员案卷不能签署治权或资金条款。")
	var r := s.governance.region(item.well)
	var left := _capital(s,item.claimant)
	var right := _capital(s,item.counterpart)
	var ref := item.case_ref()
	var state := Relation.ORDINARY if rack_only else Relation.SETTLED
	var reason := "双方确认调停意见，原条件未签署；不进入移交或港务合作。" if rack_only \
		else "双方签署调停，撤下局部争议；现任和资产不变。"
	match item.kind:
		PeerClaim.Kind.CLAIM:
			if not _money(s,left,item.amount) or not right:
				return _result(false,"补偿未获有效地方预算；未发生交接")
			if item.amount>0:
				if not s.ledger.transfer(left.treasury,right.treasury,item.amount,"双边法定交接补偿",ref,
						s.governance.region_authority_context(s,left.well,"双边条款已获同意")):
					return _result(false,"补偿入账失败，未发生交接")
				left.activity.peer_paid += item.amount
				right.activity.peer_received += item.amount
			item.status = PeerClaim.Status.AGREED
			s.governance._transition(s,r,item.claimant,false,&"government")
			reason = "双方同意后完成法定交接；站点经营、股份和其他辖区不变。"
		PeerClaim.Kind.PACT:
			if not _money(s,left,PACT_SHARE) or not _money(s,right,PACT_SHARE):
				return _result(false,"双方资金不足，合作尚未开始")
			var rows := [[left.treasury,r.treasury,PACT_SHARE,"双边民用港务共担",ref],
				[right.treasury,r.treasury,PACT_SHARE,"双边民用港务共担",ref]]
			if not s.ledger.batch(rows,"",[s.governance.region_authority_context(s,left.well),
					s.governance.region_authority_context(s,right.well)]):
				return _result(false,"共担资金未全额入账")
			left.activity.peer_paid += PACT_SHARE
			right.activity.peer_paid += PACT_SHARE
			r.activity.peer_received += 2*PACT_SHARE
			state = Relation.COOPERATION
			reason = "签署互惠港务合作，各 12 Cr 入试点地方金库；不转让治权。"
	if not rack_only:
		s.reputation.record(s,item.claimant,item.counterpart,5,"有归因的公开双边签署",ref)
		s.reputation.record(s,item.counterpart,item.claimant,5,"有归因的公开双边签署",ref)
	return _finish(s,item,PeerClaim.Status.AGREED,state,reason)

func advance(s: UniverseState) -> void:
	_review_rack(s)
	for item: PeerClaim in cases:
		if not item.active(): continue
		if item.kind==PeerClaim.Kind.INVITE:
			if not _valid(s,item):
				_close_invitation(s,item,PeerClaim.Status.SUPERSEDED,
					"任期或邀请方代表权已变化；邀请失效，未产生正式主张或付款。")
			elif s.clock.cycle>=item.deadline:
				_close_invitation(s,item,PeerClaim.Status.EXPIRED,
					"邀请到期；受邀方未提出正式条件，无付款或移交。")
			elif s.clock.cycle>=item.answer_at and not qualified(s,item.counterpart):
				var invited := _capital(s,item.counterpart)
				if not _money(s,invited,MIN_ACCEPT):
					_close_invitation(s,item,PeerClaim.Status.EXPIRED,
						"受邀方未准备正式条件预算；邀请结束，未产生主张或付款。")
				else:
					_close_invitation(s,item,PeerClaim.Status.SUPERSEDED,
						"受邀方已独立提出正式条件；原邀请不是同意。")
					_file(s,item.well,item.counterpart,item.claimant,item.claimant,
						PeerClaim.Kind.CLAIM,MIN_ACCEPT)
			continue
		if not _valid(s,item):
			_finish(s,item,PeerClaim.Status.SUPERSEDED,Relation.ORDINARY,"任期或联络权已变；旧案失效，无付款。")
		elif s.clock.cycle>=item.deadline:
			var expired_relation := Relation.ORDINARY if is_rack_case(item) else (Relation.LOCAL_DISPUTE if item.kind!=PeerClaim.Kind.PACT else Relation.SETTLED)
			_finish(s,item,PeerClaim.Status.EXPIRED,expired_relation,
				"听证或调停到期，原条件未签署；没有移交。" if is_rack_case(item) else "双方未签署；不发生移交，争议仅限该辖区。")
		elif s.clock.cycle>=item.answer_at and not qualified(s,item.awaiting):
			# A limited hearing waits only for a referral. Never convert the unsigned
			# original terms into automatic agreement by an NPC.
			if is_rack_case(item) and item.kind==PeerClaim.Kind.CLAIM: continue
			if item.kind!=PeerClaim.Kind.CLAIM or item.amount>=MIN_ACCEPT:
				var result := _respond(s,item,&"accept")
				if not result.ok:
					var failed_relation := Relation.ORDINARY if is_rack_case(item) else (Relation.LOCAL_DISPUTE if item.kind!=PeerClaim.Kind.PACT else Relation.SETTLED)
					_finish(s,item,PeerClaim.Status.SUPERSEDED,failed_relation,result.reason)
			elif item.amount>=MIN_COUNTER and item.revision<5:
				_respond(s,item,&"counter",MIN_ACCEPT)
			else:
				_respond(s,item,&"reject")
