extends "res://scripts/test/enterprise_checks.gd"

const PEOPLE := [&"player", &"xingjian", &"xiaohu", &"bailu", &"lingyin"]
var _company_serial := 0


func _company(s: UniverseState, owners: Dictionary, manager: String = "ajiu") -> StringName:
	s.credits = 20000
	_company_serial += 1
	var result := s.enterprise.register(s, "player", "股东会运输 %d" % _company_serial, 4000, s.enterprise.quote(s))
	check(result.ok, "登记会议样本企业")
	var id := StringName(result.id)
	s.equity.owners[id] = owners.duplicate()
	s.equity.invalidate()
	var co := s.enterprise.company(s, id)
	co.manager = manager
	return id


func _equal_owners() -> Dictionary:
	var owners := {}
	for holder in PEOPLE:
		owners[holder] = 2000.0
	return owners


func _proposal(s: UniverseState, id: StringName, candidate: StringName = &"player") -> CompanyProposal:
	var result := s.corporate_governance.propose_manager(s, id, &"player", candidate)
	check(result.ok, "发起经理任命议案")
	return result.get("proposal") as CompanyProposal


func _vote(s: UniverseState, proposal: CompanyProposal, holder: StringName, choice: int) -> Dictionary:
	var actor := s.corporate_governance.representative_actor(s,holder)
	return s.corporate_governance.cast_vote(s, proposal.id, holder, choice, actor)


func _five_way_and_early_settlement() -> void:
	var s := UniverseState.create_new()
	check(not s.enterprise.has_method("appoint"), "旧直接经理任免入口已移除")
	var id := _company(s, _equal_owners())
	var proposal := _proposal(s, id, &"player")
	check(proposal != null and proposal.eligible.size() == 5, "五名股东各占 20%")
	check(s.corporate_governance.propose_manager(s, id, &"player", &"player").ok == false,
		"同一企业同时只允许一项经理任免议案")
	check(not s.corporate_governance.propose_manager(s,&"missing",&"player",&"lingyin").ok,"非股东不能提案")
	check(_vote(s,proposal,&"player",CompanyProposal.Vote.YES).ok, "玩家投赞成")
	check(proposal.is_open() and s.enterprise.company(s,id).manager == "ajiu", "20% 不能独自通过")
	check(_vote(s,proposal,&"xingjian",CompanyProposal.Vote.YES).ok, "第二名股东赞成")
	check(proposal.is_open() and s.enterprise.company(s,id).manager == "ajiu", "40% 仍不能通过")
	check(_vote(s,proposal,&"xiaohu",CompanyProposal.Vote.NO).ok, "小胡反对")
	check(proposal.is_open(), "40% 赞成 / 20% 反对 / 40% 未投仍可继续")
	check(_vote(s,proposal,&"bailu",CompanyProposal.Vote.YES).ok, "第三名股东赞成")
	check(proposal.status == CompanyProposal.Status.PASSED and proposal.early, "60% 立即通过")
	check(s.enterprise.company(s,id).manager == "player", "通过后新经理立即上任")
	check(proposal.ballots.get(&"lingyin",-1) == CompanyProposal.Vote.UNREACHED, "未及投票不记主动弃权")
	check(proposal.tally().yes == 6000.0 and proposal.tally().unreached == 2000.0, "提前通过票数保持快照")
	check(not _vote(s,proposal,&"lingyin",CompanyProposal.Vote.NO).ok, "提前结算后不能再投")
	check(not _vote(s,proposal,&"player",CompanyProposal.Vote.NO).ok, "已投票不能撤回改票")


func _threshold_edges() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"player":4000.0,"xiaohu":2000.0,"xingjian":4000.0})
	var proposal := _proposal(s, id, &"player")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	_vote(s,proposal,&"xiaohu",CompanyProposal.Vote.NO)
	_vote(s,proposal,&"xingjian",CompanyProposal.Vote.ABSTAIN)
	check(proposal.status == CompanyProposal.Status.REJECTED and proposal.early, "40/20/40 主动弃权立即否决")
	check(proposal.ballots[&"xingjian"] == CompanyProposal.Vote.ABSTAIN, "主动弃权保留为独立状态")

	id = _company(s,{"player":2000.0,"xiaohu":6000.0,"xingjian":2000.0})
	proposal = _proposal(s, id, &"player")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	_vote(s,proposal,&"xiaohu",CompanyProposal.Vote.NO)
	check(proposal.status == CompanyProposal.Status.REJECTED and proposal.early, "20/60/20 立即否决")
	check(proposal.ballots[&"xingjian"] == CompanyProposal.Vote.UNREACHED, "提前否决也不会把未投记弃权")

	id = _company(s,{"player":5000.0,"xiaohu":5000.0})
	proposal = _proposal(s, id, &"player")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	check(proposal.is_open(), "恰好 50% 不能通过")
	_vote(s,proposal,&"xiaohu",CompanyProposal.Vote.ABSTAIN)
	check(proposal.status == CompanyProposal.Status.REJECTED, "50% 赞成在截止时仍不能通过")

	id = _company(s,{"player":6000.0,"xiaohu":4000.0})
	proposal = _proposal(s, id, &"player")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	check(proposal.status == CompanyProposal.Status.PASSED and proposal.early, "60% 一张赞成票立即通过")
	check(proposal.ballots[&"xiaohu"] == CompanyProposal.Vote.UNREACHED, "绝对多数通过时未投者为未及投票")

	var major := CompanyProposal.new()
	major.rule = CompanyProposal.Rule.SUPERMAJORITY
	major.eligible = {&"a":6666.0,&"b":3333.0}
	major.ballots = {&"a":CompanyProposal.Vote.YES}
	check(major.passes(), "至少 2/3 边界通过")
	major.ballots = {&"a":CompanyProposal.Vote.NO,&"b":CompanyProposal.Vote.ABSTAIN}
	check(not major.passes() and not major.still_possible(), "重大议案反对与弃权超过三分之一否决")
	major.ballots = {&"a":CompanyProposal.Vote.YES,&"b":CompanyProposal.Vote.ABSTAIN}
	check(major.passes(), "恰好三分之二仍通过")
	major.eligible = {&"a":5000.0,&"b":5000.0}
	major.ballots = {&"a":CompanyProposal.Vote.YES}
	check(not major.passes() and major.still_possible(), "重大议案尚可补票时不能提前否决")

	id = _company(s,{"player":5000.0,"xiaohu":2000.0,"float":3000.0})
	proposal = _proposal(s, id, &"player")
	check(proposal.no_representative.has(&"float") and proposal.tally().no_representative == 3000.0,
		"流通股池计入总表决权但锁定无表决代表")
	check(not s.corporate_governance.player_can_instruct(s,&"float"), "流通股池不能由玩家代表")


func _snapshot_and_deadline() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"player":4000.0,"xingjian":6000.0})
	var proposal := _proposal(s, id, &"player")
	s.equity.owners[id] = {&"xiaohu":10000.0}
	s.equity.invalidate()
	check(not _vote(s,proposal,&"xiaohu",CompanyProposal.Vote.YES).ok, "新股东不在登记名册不能投")
	check(_vote(s,proposal,&"player",CompanyProposal.Vote.YES).ok, "原股东仍按登记日份额投票")
	s.economy.cycle = proposal.deadline_cycle
	s.corporate_governance.advance(s)
	check(proposal.status == CompanyProposal.Status.REJECTED, "截止后按登记日快照结算")
	check(proposal.ballots[&"xingjian"] == CompanyProposal.Vote.UNVOTED, "截止时未投记为逾期未投")
	check(not _vote(s,proposal,&"player",CompanyProposal.Vote.NO).ok, "截止后不能继续投")

	id = _company(s,{"player":7000.0,"xiaohu":3000.0})
	proposal = _proposal(s, id, &"player")
	s.economy.cycle += 3
	s.corporate_governance.advance(s)
	check(proposal.status == CompanyProposal.Status.REJECTED and proposal.ballots[&"player"] == CompanyProposal.Vote.UNVOTED,
		"逾期未投到期按弃权结算")


func _sole_owner_and_dismissal() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"player":10000.0})
	var proposal := _proposal(s, id, &"lingyin")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	check(proposal.status == CompanyProposal.Status.PASSED and s.enterprise.company(s,id).manager == "lingyin",
		"独资一张赞成票立即决定")
	var dismissed := s.corporate_governance.propose_dismissal(s,id,&"player")
	check(dismissed.ok, "可发起经理罢免案")
	_vote(s,dismissed.proposal,&"player",CompanyProposal.Vote.YES)
	check(dismissed.proposal.status == CompanyProposal.Status.PASSED and s.enterprise.company(s,id).manager.is_empty(),
		"独资罢免后经理空缺")
	check(s.enterprise.company(s,id).status == "经理缺位", "罢免保留经理缺位状态")
	check(not s.corporate_governance.propose_dismissal(s,id,&"player").ok, "经理空缺时不能重复罢免")
	var reappointed := s.corporate_governance.propose_manager(s,id,&"player",&"lingyin")
	check(reappointed.ok,"空缺期间仍可发起经理任命")
	if reappointed.ok:
		_vote(s,reappointed.proposal,&"player",CompanyProposal.Vote.YES)
		check(s.enterprise.company(s,id).manager=="lingyin"
			and s.enterprise.company(s,id).status=="待派单","重新任命清除经理缺位状态")


func _unexecuted_appointment() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"player":6000.0,"xiaohu":4000.0})
	var proposal := _proposal(s, id, &"lingyin")
	s.people.lingyin.job = "在职"
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	check(proposal.status == CompanyProposal.Status.UNEXECUTED, "通过后资格失效标记未执行")
	check(s.enterprise.company(s,id).manager == "ajiu", "未执行不改变现任经理")
	check(proposal.reason.contains("未执行"), "保留未执行原因")


func _entity_voters_and_npc() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"qiming_civil":6000.0,"player":4000.0})
	s.governance.governments[&"qiming_civil"].leader = &"player"
	var proposal := _proposal(s, id, &"player")
	check(s.corporate_governance.player_can_instruct(s,&"qiming_civil"), "政府首脑代表政府投票")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	_vote(s,proposal,&"qiming_civil",CompanyProposal.Vote.YES)
	check(proposal.status == CompanyProposal.Status.PASSED, "政府 60% 加个人 40% 过半数")

	id = _company(s,{"player":4000.0,"xingjian":6000.0})
	proposal = _proposal(s, id, &"player")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(proposal.status != CompanyProposal.Status.OPEN, "NPC 股东在推进时自动投票")
	check(proposal.tally().pending == 0.0, "NPC 投完无未决票")

	id = _company(s,{"holding":10000.0})
	var holding := s.enterprise.company(s,&"holding")
	check(holding == null, "静态股权表不是在营企业")
	check(s.corporate_governance.player_has_interest(s,id) == false, "不可代表的企业股东不计给玩家")

	var parent_id := _company(s,{"player":10000.0})
	var parent := s.enterprise.company(s,parent_id)
	parent.manager = "player"
	id = _company(s,{parent_id:6000.0,"player":4000.0})
	proposal = _proposal(s, id, &"player")
	check(s.corporate_governance.player_can_instruct(s,parent_id), "经理是玩家时企业股东由经理投票")
	_vote(s,proposal,&"player",CompanyProposal.Vote.YES)
	_vote(s,proposal,parent_id,CompanyProposal.Vote.YES)
	check(proposal.status == CompanyProposal.Status.PASSED, "企业股东的经理投票可直接通过")
	parent.manager = "bailu"
	check(not s.corporate_governance.player_can_instruct(s,parent_id), "经理换成 NPC 后企业票不自动归玩家")


func _different_slots_can_coexist() -> void:
	var s := UniverseState.create_new()
	var id := _company(s,{"player":10000.0})
	var first := _proposal(s, id, &"lingyin")
	check(first != null and first.slot == &"manager", "经理任免占经理事项槽位")
	var other := CompanyProposal.new()
	other.id = 9001
	other.company = id
	other.kind = CompanyProposal.Kind.DISMISS_MANAGER
	other.slot = &"future_other_motion"
	other.eligible = first.eligible.duplicate()
	other.created_cycle = s.economy.cycle
	other.deadline_cycle = s.economy.cycle + 3
	s.corporate_governance.proposals.append(other)
	check(s.corporate_governance.active_for(s,id).size() == 2, "未来不同事项可以同时进入待决议程")
	check(not s.corporate_governance.propose_manager(s,id,&"player",&"bailu").ok,
		"同一经理事项槽位仍然互斥")


func _run() -> void:
	_five_way_and_early_settlement()
	_threshold_edges()
	_snapshot_and_deadline()
	_sole_owner_and_dismissal()
	_unexecuted_appointment()
	_entity_voters_and_npc()
	_different_slots_can_coexist()
	done("shareholder_meeting")
