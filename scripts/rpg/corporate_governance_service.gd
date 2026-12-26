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


## 吸收合并在双方股东会各立一条互相指向的议案；任一侧建不起来就整体撤回。
func propose_absorption(s: UniverseState, acquirer: StringName, target: StringName) -> Dictionary:
	var ready := s.merger.check(s, acquirer, target)
	if not ready.ok:
		return _fail(ready.reason)
	var first := _propose(
		s, acquirer, player_proposer(s, acquirer), CompanyProposal.Kind.MERGE_ABSORB, target,
		CompanyProposal.Rule.SUPERMAJORITY)
	if not first.ok:
		return first
	var second := _propose(
		s, target, player_proposer(s, target), CompanyProposal.Kind.MERGE_INTO, acquirer,
		CompanyProposal.Rule.SUPERMAJORITY)
	if not second.ok:
		proposals.erase(first.proposal)
		s.market_changed.emit()
		return second
	return {
		"ok":true, "code":"ok", "id":first.id, "proposal":first.proposal,
		"counterpart":second.proposal, "reason":"合并议案已提交双方股东会",
	}


## 玩家可代表的登记股东中表决权最大者；没有可代表的股份时返回空。
func player_proposer(s: UniverseState, company: StringName) -> StringName:
	var best := &""
	var best_weight := 0.0
	var eligible := _eligible(s, company)
	var holders := eligible.keys()
	holders.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	for holder: StringName in holders:
		var weight := float(eligible[holder])
		if weight > best_weight and player_can_instruct(s, holder):
			best = holder
			best_weight = weight
	return best


func _propose(
	s: UniverseState, company: StringName, proposer: StringName,
	kind: int, candidate: StringName, rule: int = CompanyProposal.Rule.ORDINARY
) -> Dictionary:
	var co: CompanyState = s.enterprise.company(s, String(company))
	if co == null and kind in [CompanyProposal.Kind.MERGE_ABSORB, CompanyProposal.Kind.MERGE_INTO]:
		# 合并案也允许未委托经营的存续公司参与；经理任免案仍只限在营企业。
		co = s.enterprise.active(s, String(company))
	if co == null:
		return _fail("企业不存在或不在营")
	var slot := _slot_for_kind(kind)
	if slot_busy(s, company, slot):
		return _fail("该企业已有同一事项的待决议案" if slot != &"merger" else "该企业已有待决或待结算的合并议案")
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
	elif kind == CompanyProposal.Kind.MERGE_ABSORB:
		var verdict := s.merger.check(s, company, candidate)
		if not verdict.ok:
			return _fail(verdict.reason)
	elif kind == CompanyProposal.Kind.MERGE_INTO:
		var verdict := s.merger.check(s, candidate, company)
		if not verdict.ok:
			return _fail(verdict.reason)
	else:
		return _fail("不支持的议案")
	var proposal := CompanyProposal.new()
	proposal.id = _next_id
	_next_id += 1
	proposal.company = company
	proposal.kind = kind
	proposal.slot = slot
	proposal.rule = rule
	proposal.candidate = candidate
	proposal.proposer = proposer
	proposal.created_cycle = s.clock.cycle
	proposal.deadline_cycle = s.clock.cycle + VOTE_CYCLES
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


## 同一事项槽位互斥：待决议案占位；合并案在本方通过后等待对方或尚未结算期间也继续占位，
## 直到双方都通过并执行（或被判未执行）为止，避免同一对公司在同一周期重复立约。
func slot_busy(s: UniverseState, company: StringName, slot: StringName) -> bool:
	for proposal in proposals:
		if proposal.company != company or proposal.slot != slot:
			continue
		if proposal.is_open():
			return true
		if slot != &"merger" or proposal.status != CompanyProposal.Status.PASSED:
			continue
		var acquirer := proposal.company if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.candidate
		var target := proposal.candidate if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.company
		var executed := s.equity.merged(target) and s.equity.survivor(target) == acquirer
		if not executed:
			return true
	return false


func _slot_for_kind(kind: int) -> StringName:
	match kind:
		CompanyProposal.Kind.APPOINT_MANAGER, CompanyProposal.Kind.DISMISS_MANAGER:
			return &"manager"
		CompanyProposal.Kind.MERGE_ABSORB, CompanyProposal.Kind.MERGE_INTO:
			return &"merger"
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
	if s.clock.cycle >= proposal.deadline_cycle:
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


## 合并协议中的一方未通过、失效或主体已不在时，另一方的待决合并议案随之作废。
func abort(s: UniverseState, proposal: CompanyProposal, reason: String) -> void:
	if proposal == null or not proposal.is_open():
		return
	_close(s, proposal, false, false)
	if proposal.status == CompanyProposal.Status.REJECTED:
		proposal.reason = reason
	s.market_changed.emit()


## 已通过但无法执行（对方未通过、协议失效或资产条件变化）时改记为通过但未执行。
## 已被否决的对方议案保持原判，不因协议失败改写其结果。
func mark_unexecuted(s: UniverseState, proposal: CompanyProposal, reason: String) -> void:
	if proposal == null or proposal.status != CompanyProposal.Status.PASSED:
		return
	proposal.status = CompanyProposal.Status.UNEXECUTED
	proposal.reason = "通过但未执行：" + reason
	s.market_changed.emit()


## 每周期推进一次。已到期先结算；未到期的让尚未表态的 NPC 代表按固定顺序投票。
func advance(s: UniverseState) -> void:
	var changed := false
	for proposal in proposals:
		if not proposal.is_open():
			continue
		if s.clock.cycle >= proposal.deadline_cycle:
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
	# 合并协议在所有议案完成本周期表决后再统一处理：作废单方协议或执行双方通过。
	s.merger.advance(s)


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
	proposal.closed_cycle = s.clock.cycle
	proposal.early = early
	proposal.status = CompanyProposal.Status.PASSED if passed else CompanyProposal.Status.REJECTED
	if not passed:
		proposal.reason = "提前否决" if early else "截止未通过"
		return
	proposal.reason = "提前通过" if early else "截止通过"
	if proposal.is_merger():
		# 合并案通过后不在此刻执行；须等对方股东会也通过，再由合并服务在周期边界过户。
		proposal.reason = "本方通过，等待对方股东会"
		return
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
	return not _representative_actor(s, holder).is_empty()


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
	if s.equity.merged(holder):
		# 登记日快照中的被吸收股东，由存续公司的代表承继表决。
		var heir := s.equity.survivor(holder)
		if heir.is_empty() or heir == holder:
			return &""
		return _representative_actor(s, heir)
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
		# 未委托经营的持股公司没有经理；玩家控股时由玩家行使表决权。
		if s.enterprise.active(s, String(holder)) != null and OrganizationAccess.new(s).controls(holder):
			return &"player"
		return &""
	var manager := StringName(co.manager)
	if manager == &"player" or s.people.has(manager):
		return manager
	return &""


func _npc_ballot(s: UniverseState, proposal: CompanyProposal, actor: StringName) -> Dictionary:
	var co := s.enterprise.company(s, String(proposal.company))
	if co == null and proposal.is_merger():
		# 未委托经营的存续公司没有经理，但登记股东仍可表决合并案。
		co = s.enterprise.active(s, String(proposal.company))
	var voter: PersonState = s.people.get(actor)
	if co == null or voter == null:
		return {"choice":CompanyProposal.Vote.ABSTAIN, "reason":"无投票人"}
	if proposal.is_merger():
		return _merger_ballot(s, proposal, co, voter)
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


## 合并案的 NPC 立场：按净资产折股时各方持股价值不变，倾向只取决于职务和与提案人的关系。
func _merger_ballot(s: UniverseState, proposal: CompanyProposal, co: CompanyState, voter: PersonState) -> Dictionary:
	var target := String(proposal.company) if proposal.kind == CompanyProposal.Kind.MERGE_INTO else String(proposal.candidate)
	var score := 0
	var reasons := PackedStringArray()
	if proposal.proposer == &"player" and voter.health_of_relation != 0:
		score += clampi(voter.health_of_relation, -50, 50)
		reasons.append("与提案人关系 %+d" % voter.health_of_relation)
	if voter.id == co.manager and String(proposal.company) == target:
		score -= 40
		reasons.append("并入后不再担任经理")
	elif voter.id == co.manager:
		score += 10
		reasons.append("合并扩大经营规模")
	else:
		reasons.append("按净资产折股，持股价值不变")
	var choice := CompanyProposal.Vote.ABSTAIN
	if score >= NPC_SUPPORT_THRESHOLD:
		choice = CompanyProposal.Vote.YES
	elif score <= NPC_OPPOSE_THRESHOLD:
		choice = CompanyProposal.Vote.NO
	return {"choice":choice, "reason":"、".join(reasons)}


func _closed_reason(proposal: CompanyProposal) -> String:
	return proposal.reason


func _fail(reason: String) -> Dictionary:
	return {"ok":false, "code":"rejected", "reason":reason}
