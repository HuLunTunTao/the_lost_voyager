class_name CorporateGovernanceService
extends RefCounted

const VOTE_CYCLES := 3
const NPC_SUPPORT_THRESHOLD := 10
const NPC_OPPOSE_THRESHOLD := -10

var proposals: Array[CompanyProposal] = []
var _next_id := 1


func propose_manager(s: UniverseState, company: StringName, proposer: StringName, candidate: StringName) -> Dictionary:
	return _propose(s, company, proposer, CompanyProposal.Kind.APPOINT_MANAGER, candidate)


func propose_dismissal(s: UniverseState, company: StringName, proposer: StringName) -> Dictionary:
	return _propose(s, company, proposer, CompanyProposal.Kind.DISMISS_MANAGER, &"")


func _propose(
	s: UniverseState, company: StringName, proposer: StringName,
	kind: int, candidate: StringName
) -> Dictionary:
	var co := s.enterprise.company(s, String(company))
	if co == null:
		return _fail("企业不存在或不在营")
	var slot := _slot_for_kind(kind)
	for active in active_for(s, company):
		if active.slot == slot:
			return _fail("该企业已有同一事项的待决议案")
	var eligible := _eligible(s, company)
	if float(eligible.get(proposer, 0.0)) <= 0.0:
		return _fail("只有登记股东可以提案")
	if kind == CompanyProposal.Kind.APPOINT_MANAGER:
		var error := s.enterprise.manager_appointment_error(s, company, String(candidate))
		if not error.is_empty():
			return _fail(error)
	elif kind == CompanyProposal.Kind.DISMISS_MANAGER:
		if co.manager.is_empty():
			return _fail("当前没有可罢免的经理")
	else:
		return _fail("不支持的议案")
	var proposal := CompanyProposal.new()
	proposal.id = _next_id
	_next_id += 1
	proposal.company = company
	proposal.kind = kind
	proposal.slot = slot
	proposal.candidate = candidate
	proposal.proposer = proposer
	proposal.created_cycle = s.economy.cycle
	proposal.deadline_cycle = s.economy.cycle + VOTE_CYCLES
	proposal.eligible = eligible
	for holder in eligible:
		if not _can_have_representative(s, holder):
			proposal.no_representative[holder] = true
	proposals.append(proposal)
	s.market_changed.emit()
	return {"ok":true, "code":"ok", "id":proposal.id, "proposal":proposal, "reason":"议案已提交"}


func active_for(s: UniverseState, company: StringName) -> Array[CompanyProposal]:
	var result: Array[CompanyProposal] = []
	for proposal in proposals:
		if proposal.company == company and proposal.is_open():
			result.append(proposal)
	return result


func _slot_for_kind(kind: int) -> StringName:
	match kind:
		CompanyProposal.Kind.APPOINT_MANAGER, CompanyProposal.Kind.DISMISS_MANAGER:
			return &"manager"
	return StringName(str(kind))


func history_for(company: StringName) -> Array[CompanyProposal]:
	var result: Array[CompanyProposal] = []
	for proposal in proposals:
		if proposal.company == company and not proposal.is_open():
			result.append(proposal)
	result.sort_custom(func(a: CompanyProposal, b: CompanyProposal) -> bool: return a.id > b.id)
	return result


func find_proposal(id: int) -> CompanyProposal:
	for proposal in proposals:
		if proposal.id == id:
			return proposal
	return null


## 调试测试点会直接改写股权和经理；不能留下按旧登记日计算的议案。
func discard_company(s: UniverseState, company: StringName) -> void:
	var kept: Array[CompanyProposal] = []
	for proposal in proposals:
		if proposal.company != company:
			kept.append(proposal)
	proposals = kept
	s.market_changed.emit()


func cast_vote(
	s: UniverseState, proposal_id: int, holder: StringName, choice: int, actor: StringName = &"player"
) -> Dictionary:
	var proposal := find_proposal(proposal_id)
	if proposal == null:
		return _fail("议案不存在")
	if not proposal.is_open():
		return _fail("议案已结束")
	if s.economy.cycle >= proposal.deadline_cycle:
		return _fail("议案已截止")
	if not proposal.eligible.has(holder):
		return _fail("不在本议案登记股东名册")
	if proposal.no_representative.has(holder):
		return _fail("该股东没有表决代表")
	if _representative_actor(s, holder) != actor:
		return _fail("只有该股东的代表可以投票")
	if proposal.ballots.has(holder):
		return _fail("已投票，不能撤回或改票")
	if choice not in [CompanyProposal.Vote.YES, CompanyProposal.Vote.NO, CompanyProposal.Vote.ABSTAIN]:
		return _fail("投票选项无效")
	proposal.ballots[holder] = choice
	_evaluate(s, proposal, true)
	s.market_changed.emit()
	return {
		"ok":true, "code":"ok",
		"reason":"已投票" if proposal.is_open() else _closed_reason(proposal),
		"finished":not proposal.is_open(),
	}


## 每周期推进一次。已到期先结算；未到期的让尚未表态的 NPC 代表按固定顺序投票。
func advance(s: UniverseState) -> void:
	var changed := false
	for proposal in proposals:
		if not proposal.is_open():
			continue
		if s.economy.cycle >= proposal.deadline_cycle:
			_close(s, proposal, proposal.passes(), false)
			changed = true
			continue
		var pending: Array[StringName] = []
		for holder in proposal.eligible:
			if proposal.ballots.has(holder) or proposal.no_representative.has(holder):
				continue
			var actor := _representative_actor(s, holder)
			if actor.is_empty() or actor == &"player":
				continue
			pending.append(holder)
		pending.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
		for holder in pending:
			if not proposal.is_open():
				break
			var actor := _representative_actor(s, holder)
			if actor.is_empty() or actor == &"player":
				continue
			var ballot := _npc_ballot(s, proposal, actor)
			proposal.ballots[holder] = int(ballot.choice)
			proposal.ballot_reasons[holder] = String(ballot.reason)
			_evaluate(s, proposal, true)
			changed = true
	if changed:
		s.market_changed.emit()


func _evaluate(s: UniverseState, proposal: CompanyProposal, early: bool) -> void:
	if not proposal.is_open():
		return
	if proposal.passes():
		_close(s, proposal, true, early)
	elif not proposal.still_possible():
		_close(s, proposal, false, early)


func _close(s: UniverseState, proposal: CompanyProposal, passed: bool, early: bool) -> void:
	if not proposal.is_open():
		return
	for holder in proposal.eligible:
		if proposal.ballots.has(holder) or proposal.no_representative.has(holder):
			continue
		proposal.ballots[holder] = (
			CompanyProposal.Vote.UNREACHED if early else CompanyProposal.Vote.UNVOTED
		)
	proposal.closed_cycle = s.economy.cycle
	proposal.early = early
	proposal.status = CompanyProposal.Status.PASSED if passed else CompanyProposal.Status.REJECTED
	if not passed:
		proposal.reason = "提前否决" if early else "截止未通过"
		return
	proposal.reason = "提前通过" if early else "截止通过"
	if not _apply(s, proposal):
		proposal.status = CompanyProposal.Status.UNEXECUTED


func _apply(s: UniverseState, proposal: CompanyProposal) -> bool:
	if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER:
		var result := s.enterprise.apply_manager_appointment(s, proposal.company, String(proposal.candidate))
		if not bool(result.get("ok", false)):
			proposal.reason = "通过但未执行：" + String(result.get("reason", "候选人不符合资格"))
			return false
		return true
	var dismissal := s.enterprise.apply_manager_dismissal(s, proposal.company)
	if not bool(dismissal.get("ok", false)):
		proposal.reason = "通过但未执行：" + String(dismissal.get("reason", "经理任免失败"))
		return false
	return true


func _eligible(s: UniverseState, company: StringName) -> Dictionary:
	var result := {}
	for holder in s.equity.owners.get(company, {}):
		var weight := float(s.equity.owners[company][holder])
		if weight > 0.0:
			result[StringName(holder)] = weight
	return result


func _can_have_representative(s: UniverseState, holder: StringName) -> bool:
	if holder == &"player" or s.people.has(holder):
		return true
	if s.governance.governments.has(holder):
		return true
	return s.enterprise.company(s, String(holder)) != null


func player_can_instruct(s: UniverseState, holder: StringName) -> bool:
	return _representative_actor(s, holder) == &"player"


## 玩家是否对某个持有人有投票/提案资格（当前状态）。
func player_has_interest(s: UniverseState, company: StringName) -> bool:
	for holder in s.equity.owners.get(company, {}):
		if float(s.equity.owners[company][holder]) > 0.0 and player_can_instruct(s, StringName(holder)):
			return true
	return false


## 登记日快照里仍有玩家可投的票（持有后卖出也仍可投当前议案）。
func player_has_snapshot_ballot(s: UniverseState, company: StringName) -> bool:
	for proposal in proposals:
		if proposal.company != company or not proposal.is_open():
			continue
		for holder in proposal.eligible:
			if player_can_instruct(s, holder):
				return true
	return false


func player_vote_weight(s: UniverseState, proposal: CompanyProposal) -> float:
	var weight := 0.0
	for holder in proposal.eligible:
		if not proposal.no_representative.has(holder) and player_can_instruct(s, holder):
			weight += float(proposal.eligible[holder])
	return weight


func player_pending_weight(s: UniverseState, proposal: CompanyProposal) -> float:
	var weight := 0.0
	for holder in proposal.eligible:
		if (
			not proposal.ballots.has(holder)
			and not proposal.no_representative.has(holder)
			and player_can_instruct(s, holder)
		):
			weight += float(proposal.eligible[holder])
	return weight


func representative_actor(s: UniverseState, holder: StringName) -> StringName:
	return _representative_actor(s, holder)


func _representative_actor(s: UniverseState, holder: StringName) -> StringName:
	if holder == &"player":
		return &"player"
	if s.people.has(holder):
		return holder
	if s.governance.governments.has(holder):
		var government: GovernmentState = s.governance.governments[holder]
		if government.leader == &"player" or s.people.has(government.leader):
			return government.leader
		return &""
	var co := s.enterprise.company(s, String(holder))
	if co == null:
		return &""
	var manager := StringName(co.manager)
	if manager == &"player" or s.people.has(manager):
		return manager
	return &""


func _npc_ballot(s: UniverseState, proposal: CompanyProposal, actor: StringName) -> Dictionary:
	var co := s.enterprise.company(s, String(proposal.company))
	var voter: PersonState = s.people.get(actor)
	if co == null or voter == null:
		return {"choice":CompanyProposal.Vote.ABSTAIN, "reason":"无投票人"}
	if actor == proposal.candidate:
		return {"choice":CompanyProposal.Vote.YES, "reason":"提名自己"}
	if actor == StringName(co.manager) and proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER:
		return {"choice":CompanyProposal.Vote.NO, "reason":"现任经理被改任"}
	if actor == StringName(co.manager) and proposal.kind == CompanyProposal.Kind.DISMISS_MANAGER:
		return {"choice":CompanyProposal.Vote.NO, "reason":"反对罢免自己"}
	if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER:
		var error := s.enterprise.manager_appointment_error(s, proposal.company, String(proposal.candidate))
		if not error.is_empty():
			return {"choice":CompanyProposal.Vote.NO, "reason":error}
	var score := 0
	var reasons := PackedStringArray()
	if proposal.proposer == &"player" and voter.health_of_relation != 0:
		score += clampi(voter.health_of_relation, -50, 50)
		reasons.append("与提案人关系 %+d" % voter.health_of_relation)
	if co.manager.is_empty():
		score += 20
		reasons.append("经理空缺")
	elif co.realized < 0:
		score += 10
		reasons.append("当前经营亏损")
	elif co.realized > 0:
		score -= 10
		reasons.append("当前经营有盈利")
	if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER and proposal.candidate != &"player":
		var candidate: PersonState = s.people.get(proposal.candidate)
		if candidate != null and candidate.can_manage_enterprise:
			score += 5
			reasons.append("候选人有经理资格")
	var choice := CompanyProposal.Vote.ABSTAIN
	if score >= NPC_SUPPORT_THRESHOLD:
		choice = CompanyProposal.Vote.YES
	elif score <= NPC_OPPOSE_THRESHOLD:
		choice = CompanyProposal.Vote.NO
	if reasons.is_empty():
		reasons.append("没有明确倾向")
	return {"choice":choice, "reason":"、".join(reasons)}


func npc_ballot(s: UniverseState, proposal: CompanyProposal, actor: StringName) -> Dictionary:
	return _npc_ballot(s, proposal, actor)


func _closed_reason(proposal: CompanyProposal) -> String:
	return proposal.reason


func _fail(reason: String) -> Dictionary:
	return {"ok":false, "code":"rejected", "reason":reason}
