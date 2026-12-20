class_name GovernmentPeerService
extends RefCounted

## 双边关系是公开且限于一个民用辖区；不产生命令、军事实体、全局敌对或武力接管。
const SCOPES := [&"amber_forge",&"twin_tide"]
const LIMIT := 30
const MIN_ACCEPT := 180
const PACT_SHARE := 12
const MIN_RESERVE := 30

enum Relation { ORDINARY, TALKS, LOCAL_DISPUTE, SETTLED, COOPERATION }
var mandates: Dictionary = {}
var cases: Array[PeerClaim] = []
var relations: Dictionary = {}
var next_id := 1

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

func qualified(s: UniverseState, gov: StringName) -> bool:
	var leader := s.governance.governments.get(gov) as GovernmentState
	return leader!=null and (leader.leader==&"player"
		or leader.offices.get(&"administration",{}).get("holder","")=="player"
		or (mandates.get(gov,false) and s.reputation.rating(gov,&"player")>=12))

func authorize(s: UniverseState, actor: StringName, gov: StringName) -> Dictionary:
	if actor!=&"player" or not s.governance.governments.has(gov) or s.reputation.rating(gov,&"player")<12:
		return _result(false,"此政府仅向已取得公开履约信誉的本人签发试点联络授权")
	mandates[gov] = true
	s.market_changed.emit()
	return _result(true,"已签发限于两个试点辖区的民事联络授权；不是政府首脑或军事任命")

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

func _money(s: UniverseState, r: RegionalState, fee: int) -> bool:
	return r!=null and s.ledger.cash(r.treasury)>=fee+MIN_RESERVE

func propose(s: UniverseState, actor: StringName, gov: StringName, well: StringName, kind: int, fee: int) -> Dictionary:
	var pair := available_pair(s,well)
	if actor!=&"player" or pair.size()!=2 or not pair.has(gov) or not qualified(s,gov):
		return _result(false,"须以本案一方的有效授权出席")
	var other := pair[0] if pair[1]==gov else pair[1]
	if qualified(s,other):
		return _result(false,"同一代理人不得代两方签署")
	return _file(s,well,gov,other,gov,kind,fee)

func invite(s: UniverseState, actor: StringName, well: StringName) -> Dictionary:
	var pair := available_pair(s,well)
	if actor!=&"player" or pair.size()!=2 or not qualified(s,pair[0]) or qualified(s,pair[1]):
		return _result(false,"只有现任方的独立代表可以邀请对方正式提出条件")
	if not _money(s,_capital(s,pair[1]),MIN_ACCEPT):
		return _result(false,"对方未准备好预算，未提出领土主张")
	return _file(s,well,pair[1],pair[0],&"",PeerClaim.Kind.CLAIM,MIN_ACCEPT)

func _file(s: UniverseState, well: StringName, from: StringName, to: StringName, represented: StringName,
		kind: int, fee: int) -> Dictionary:
	var r := s.governance.region(well)
	var previous := current(well)
	if previous and previous.active():
		return _result(false,"该辖区已有待答复的双边案")
	if kind==PeerClaim.Kind.CLAIM:
		if not _neighbors(s,well,from) or from==r.holder or to!=r.holder or fee<0 or fee>2500 or not _money(s,_capital(s,from),fee):
			return _result(false,"申请方须与该区相邻、有非负合法补偿预算且不是现任")
	elif kind==PeerClaim.Kind.MEDIATION:
		if relation(well)!=Relation.LOCAL_DISPUTE:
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
	item.answer_at = s.clock.cycle+2
	item.deadline = s.clock.cycle+10
	item.note = "发起公开会谈；未改变治权，未扣款。"
	cases.push_front(item)
	if cases.size()>LIMIT: cases.pop_back()
	_mark(s,item,Relation.TALKS)
	s.market_changed.emit()
	return _result(true,item.note)

func _mark(s: UniverseState,item: PeerClaim,phase: int) -> void:
	relations[item.well] = {"status":phase,"parties":[item.claimant,item.counterpart],
		"case_id":item.id,"since":s.clock.cycle,"kind":item.kind,"cause":item.note}

func respond(s: UniverseState,actor: StringName,well: StringName,case_id: int,revision: int,reply: StringName,fee := 0) -> Dictionary:
	var item := current(well)
	if actor!=&"player" or not item or item.id!=case_id or item.revision!=revision or not item.active() 			or not qualified(s,item.awaiting) or qualified(s,item.claimant if item.awaiting==item.counterpart else item.counterpart):
		return _result(false,"当前代表没有本版本答复权")
	return _respond(s,item,reply,fee)

func _valid(s: UniverseState,item: PeerClaim) -> bool:
	var r := s.governance.region(item.well)
	return _region_valid(s,r) and r.term==item.term and r.holder==item.incumbent 		and (item.player_signatory==&"" or qualified(s,item.player_signatory))

func _finish(s: UniverseState,item: PeerClaim,status: int,state: int,msg: String) -> Dictionary:
	item.status = status
	item.revision += 1
	item.closed = s.clock.cycle
	item.note = msg
	_mark(s,item,state)
	s.tablet.messages.region_event(s.clock.cycle,item.well,&"",s.governance.region(item.well).term,"政府双边 · "+item.status_label())
	s.market_changed.emit()
	return _result(status in [PeerClaim.Status.AGREED,PeerClaim.Status.REJECTED],msg)

func _respond(s: UniverseState,item: PeerClaim,reply: StringName,fee := 0) -> Dictionary:
	if not item.active() or not _valid(s,item): return _result(false,"法定任期或代表权变化")
	if s.clock.cycle>=item.deadline: return _result(false,"回应期限已过")
	match reply:
		&"reject":
			var state := Relation.SETTLED if item.kind==PeerClaim.Kind.PACT else Relation.LOCAL_DISPUTE
			return _finish(s,item,PeerClaim.Status.REJECTED,state,"拒绝提案。现任、站点运营、资产与资金均不变。")
		&"counter":
			if item.kind!=PeerClaim.Kind.CLAIM or item.revision>=5 or fee<0 or fee>2500 					or (item.awaiting==item.claimant and not _money(s,_capital(s,item.claimant),fee)):
				return _result(false,"此条款不能还价，或超出本方财力/范围")
			item.amount = fee
			item.awaiting = item.claimant if item.awaiting==item.counterpart else item.counterpart
			item.revision += 1
			item.answer_at = s.clock.cycle+2
			item.status = PeerClaim.Status.COUNTERED
			item.note = "新补偿条件已公开，旧报价失效。"
			s.market_changed.emit()
			return _result(true,item.note)
		&"accept":
			return _execute(s,item)
	return _result(false,"未知答复")

func _execute(s: UniverseState,item: PeerClaim) -> Dictionary:
	var r := s.governance.region(item.well)
	var left := _capital(s,item.claimant)
	var right := _capital(s,item.counterpart)
	var ref := item.case_ref()
	var state := Relation.SETTLED
	var reason := "双方签署调停，撤下局部争议；现任和资产不变。"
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
	s.reputation.record(s,item.claimant,item.counterpart,5,"有归因的公开双边签署",ref)
	s.reputation.record(s,item.counterpart,item.claimant,5,"有归因的公开双边签署",ref)
	return _finish(s,item,PeerClaim.Status.AGREED,state,reason)

func advance(s: UniverseState) -> void:
	for item: PeerClaim in cases:
		if not item.active(): continue
		if not _valid(s,item):
			_finish(s,item,PeerClaim.Status.SUPERSEDED,Relation.ORDINARY,"任期或联络权已变；旧案失效，无付款。")
		elif s.clock.cycle>=item.deadline:
			_finish(s,item,PeerClaim.Status.EXPIRED,Relation.LOCAL_DISPUTE if item.kind!=PeerClaim.Kind.PACT else Relation.SETTLED,
				"双方未签署；不发生移交，争议仅限该辖区。")
		elif s.clock.cycle>=item.answer_at and not qualified(s,item.awaiting):
			if item.kind!=PeerClaim.Kind.CLAIM or item.amount>=MIN_ACCEPT:
				var result := _respond(s,item,&"accept")
				if not result.ok:
					_finish(s,item,PeerClaim.Status.SUPERSEDED,Relation.LOCAL_DISPUTE if item.kind!=PeerClaim.Kind.PACT else Relation.SETTLED,result.reason)
			elif item.amount>=70 and item.revision<5:
				_respond(s,item,&"counter",MIN_ACCEPT)
			else:
				_respond(s,item,&"reject")
