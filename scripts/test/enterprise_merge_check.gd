extends "res://scripts/test/enterprise_checks.gd"

var _serial := 0


func _firm(s: UniverseState, title: String, owners: Dictionary, manager: String = "player", cash: int = 0) -> StringName:
	s.credits = maxi(s.credits, 60000)
	_serial += 1
	var result := s.enterprise.register(s, "player", title, 0, s.enterprise.quote(s))
	check(result.ok, "登记合并样本：" + title)
	var id := StringName(result.id)
	s.equity.owners[id] = owners.duplicate()
	s.equity.invalidate()
	var co := s.enterprise.company(s, id)
	co.manager = manager
	if cash > 0:
		check(s.ledger.external(String(id), cash, "夹具经营金"), "样本经营金")
	return id


func _ship(s: UniverseState, company: StringName, actor: String, id: StringName) -> ConvoyState:
	var result := s.enterprise.buy_ship(s, actor, String(company), "qiming_hub", s.enterprise.quote(s))
	check(result.ok, "样本购船：" + String(result.get("reason", "")))
	return s.economy.fleet.ships.get(StringName(result.get("id", ""))) as ConvoyState


## 未委托经营的预定义公司没有经理，购船接口不适用；夹具直接把船登记到它名下。
func _attach_ship(s: UniverseState, company: StringName, id: StringName) -> ConvoyState:
	s.economy.fleet.add(s, id, "夹具货船 " + String(id), company, &"qiming_hub", 8)
	return s.economy.fleet.ships[id] as ConvoyState


func _vote_all(s: UniverseState, proposal: CompanyProposal, choice: int = CompanyProposal.Vote.YES, actor: StringName = &"player") -> void:
	for holder in proposal.eligible.keys():
		if not proposal.is_open():
			break
		if s.corporate_governance.representative_actor(s, StringName(holder)) == actor:
			s.corporate_governance.cast_vote(s, proposal.id, StringName(holder), choice, actor)


func _run() -> void:
	_managed_absorption()
	_cross_holding()
	_protections()
	_rejection_and_unexecuted()
	_npc_ballot()
	_predefined_inheritance()
	_representatives()
	_player_manager_identity()
	_same_cycle_reproposal_and_slots()
	_reverse_rejection()
	_listed_acquirer()
	_venture_after_merger()
	_zero_nav()
	_fractional_threshold()
	_archived_holder_snapshot()
	_civic_plans_both_retained()
	_relief_inheritance()
	done("enterprise_merge")


func _managed_absorption() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "甲航运", {"player":7000.0, "xingjian":3000.0}, "player", 4000)
	var ship_a := _ship(s, a, "player", &"")
	var b := _firm(s, "乙航运", {"player":7000.0, "xiaohu":3000.0}, "ajiu", 2600)
	var ship_b := _ship(s, b, "ajiu", &"")
	check(ship_a != null and ship_b != null, "双方各有货船")
	var left := s.enterprise.company(s, a)
	var right := s.enterprise.company(s, b)
	s.people.ajiu.employer = String(b)
	s.people.ajiu.job = "经理"
	right.realized = 300
	right.paid = 150
	right.payouts = {"xiaohu":150}
	var cash_a := s.ledger.cash(a)
	var cash_b := s.ledger.cash(b)
	var value_a := cash_a + 1200
	var value_b := cash_b + 1200
	var plan := s.merger.preview(s, a, b)
	check(plan.ok and plan.acquirer_assets == value_a and plan.target_assets == value_b, "预览按账面现金加在营货船估值")
	check(is_equal_approx(float(plan.ratio), float(value_b) / float(value_a)), "折股比例等于双方净资产比")
	var result := s.merger.propose(s, a, b)
	check(result.ok, "双方股东会收到合并议案：" + String(result.get("reason", "")))
	var absorb: CompanyProposal = result.get("proposal")
	var into: CompanyProposal = result.get("counterpart")
	check(absorb != null and into != null and absorb.kind == CompanyProposal.Kind.MERGE_ABSORB
		and into.kind == CompanyProposal.Kind.MERGE_INTO and into.company == b and into.candidate == a,
		"两条议案互相指向")
	check(absorb.rule == CompanyProposal.Rule.SUPERMAJORITY and absorb.slot == &"merger" and into.slot == &"merger",
		"合并案使用绝对多数与独立合并槽位")
	check(not s.merger.propose(s, b, a).ok, "合并槽位占用时不能另起协议")
	check(not s.merger.propose(s, a, a).ok, "不能与自身合并")
	check(not s.merger.propose(s, a, &"shattered_freeport").ok, "受保护主体不能成为被吸收方")
	_vote_all(s, absorb, CompanyProposal.Vote.YES)
	check(absorb.status == CompanyProposal.Status.PASSED and into.is_open(), "吸收方 70% 提前通过，被吸收方仍待表决")
	s.corporate_governance.advance(s)
	check(not s.equity.merged(b) and s.ledger.cash(b) == cash_b, "单方通过不执行合并")
	check(s.corporate_governance.active_for(s, b).size() == 1, "被吸收方议案仍在待决议程")
	_vote_all(s, into, CompanyProposal.Vote.YES)
	check(into.status == CompanyProposal.Status.PASSED, "被吸收方 70% 通过")
	s.corporate_governance.advance(s)
	check(s.equity.merged(b) and not s.equity.owners.has(b) and s.equity.survivor(b) == a, "周期边界执行后仅余吸收方股权行")
	check(absorb.reason.contains("合并生效") and into.reason.contains("合并生效"), "双方议案记为生效")
	var ratio := float(value_b) / float(value_a)
	var after: Dictionary = s.equity.owners[a]
	var total := 0.0
	for holder in after:
		total += float(after[holder])
	check(is_equal_approx(total, EquityGraph.TOTAL), "合并后股本合计仍为一万股")
	check(is_equal_approx(float(after.get("player",0.0)), (7000.0 + 7000.0 * ratio) / (1.0 + ratio)), "玩家按双方持股折股")
	check(is_equal_approx(float(after.get("xingjian",0.0)), 3000.0 / (1.0 + ratio)), "吸收方原股东按比例保留")
	check(s.ledger.cash(b) == 0 and s.ledger.cash(a) == cash_a + cash_b, "被吸收方现金全额转入吸收方且账户保留")
	check(ship_b.company == a and s.equity.operates.get(ship_b.id) == a and ship_a.company == a, "货船与经营索引随主体承继")
	check(s.enterprise.company(s, b) == null and s.enterprise.active(s, b) == null, "被吸收方不再是存续企业")
	check(s.people.ajiu.employer.is_empty() and s.people.ajiu.job == "待聘", "被吸收方经理卸任待聘")
	check(left.realized == 300 and left.paid == 150 and int(left.payouts.get("xiaohu",0)) == 150, "累计利润与派息记录并入")
	check(right.manager.is_empty() and right.status.contains("已并入"), "被吸收方保留登记并标记已并入")
	check(RpgSaveValidation.check(s).is_empty(), "合并后状态通过存档一致性校验：" + RpgSaveValidation.check(s))
	var saved := RpgSaveStore.snapshot(s)
	check(saved.ok, "合并后可生成快照")
	if saved.ok:
		var loaded := RpgSaveStore.from_snapshot(saved.data)
		check(loaded.ok, "合并后快照可读回：" + String(loaded.get("reason", "")))
		if loaded.ok:
			var back: UniverseState = loaded.state
			check(back.equity.merged(b) and back.equity.survivor(b) == a and back.equity.owners[a].size() == after.size(),
				"读档后合并空壳与承继关系保留")
			check(not back.ledger.balances.get(b, 1) and back.economy.fleet.ships[ship_b.id].company == a, "读档后账本与船队保持合并结果")
			check(back.enterprise.company(back, String(b)) == null and back.enterprise.active(back, String(a)) != null,
				"读档后被吸收方仍不可经营，吸收方存续")
	check(s.tablet.messages.entries.any(func(row: Dictionary) -> bool: return row.get("economic_ref", "") == "merger/%s/%d" % [String(b), s.clock.cycle]),
		"合并生效写入一份经济回执")


func _cross_holding() -> void:
	var s := UniverseState.create_new()
	var a := _firm(s, "丙航运", {}, "player", 2500)
	var b := _firm(s, "丁航运", {}, "player", 1500)
	# A 持有 B 两成，B 持有 A 两成；其余八成都在玩家手里，足以提前通过双方议案。
	s.equity.owners[a] = {b: 2000.0, &"player": 8000.0}
	s.equity.owners[b] = {a: 2000.0, &"player": 8000.0}
	s.equity.invalidate()
	var weights := s.equity.merged_row(a, b, 0.6)
	var total := 0.0
	for holder in weights:
		total += float(weights[holder])
	check(is_equal_approx(total, EquityGraph.TOTAL), "互持折股后股本仍合计一万")
	check(not weights.has(a) and not weights.has(String(a)) and not weights.has(b) and not weights.has(String(b)), "双方互持股份在合并中注销")
	check(is_equal_approx(float(weights.get("player", 0.0)), EquityGraph.TOTAL), "外部股东承接全部注销后的股份")
	var result := s.merger.propose(s, a, b)
	check(result.ok, "互持双方可提交合并：" + String(result.get("reason", "")))
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b), "互持结构完成合并")
	var owners: Dictionary = s.equity.owners[a]
	var sum := 0.0
	for holder in owners:
		sum += float(owners[holder])
	check(is_equal_approx(sum, EquityGraph.TOTAL), "互持注销后归一化到一万")
	check(owners.size() == 1 and is_equal_approx(float(owners.get("player", 0.0)), EquityGraph.TOTAL), "唯一外部股东承接全部股份")
	check(RpgSaveValidation.check(s).is_empty(), "互持合并后存档校验通过：" + RpgSaveValidation.check(s))


func _protections() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "戊航运", {"player":10000.0}, "player", 3000)
	check(not s.merger.check(s, a, &"shattered_freeport").ok, "自由港不可被吸收")
	check(not s.merger.check(s, a, &"startup").ok, "星见动力不可被吸收")
	check(not s.merger.check(s, a, &"red_iron_mining").ok, "赤铁矿业不可被吸收")
	check(not s.merger.check(s, a, &"spv").ok and not s.merger.check(s, &"spv", a).ok, "离岸代持主体不参与合并")
	check(not s.merger.check(s, a, &"nonexistent").ok, "不存在的主体不能合并")
	check(s.merger.check(s, a, &"mirror_info").ok, "普通预定义公司可以作为被吸收方")
	var before := s.corporate_governance.proposals.size()
	check(not s.merger.propose(s, &"mirror_info", a).ok and s.corporate_governance.proposals.size() == before,
		"玩家没有表决权时不能发起合并，也不留下半份议案")
	check(not s.merger.propose(s, a, &"mirror_info").ok and s.corporate_governance.proposals.size() == before
		and s.corporate_governance.active_for(s, a).is_empty(),
		"被吸收方没有玩家可代表的股东时整体撤回，吸收方不残留单方议案")
	s.credits = 5000
	var bought := s.exchange.order(s, &"stlg", &"buy", 10)
	check(not bought.contains("不足") and s.exchange.positions.has(&"stlg"), "夹具持有星穹物流未平仓多头")
	check(not s.merger.check(s, a, &"stlg").ok, "被吸收方仍有未平仓持仓时拒绝合并")
	s.exchange.order(s, &"stlg", &"sell", 10)
	check(not s.exchange.positions.has(&"stlg") and s.merger.check(s, a, &"stlg").ok, "平仓后可合并上市的被吸收方")


func _rejection_and_unexecuted() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "己航运", {"player":7000.0, "xingjian":3000.0}, "player", 2000)
	var b := _firm(s, "庚航运", {"player":7000.0, "xiaohu":3000.0}, "player", 2000)
	var result := s.merger.propose(s, a, b)
	check(result.ok, "否决样本提交合并")
	if not result.ok:
		return
	var absorb: CompanyProposal = result.proposal
	var into: CompanyProposal = result.counterpart
	_vote_all(s, absorb, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(not s.equity.merged(b), "对方未表决时不执行")
	var owners_b: Dictionary = s.equity.owners[b].duplicate()
	_vote_all(s, into, CompanyProposal.Vote.NO)
	check(into.status == CompanyProposal.Status.REJECTED, "被吸收方 70% 反对提前否决")
	s.corporate_governance.advance(s)
	check(absorb.status == CompanyProposal.Status.UNEXECUTED and absorb.reason.contains("对方股东会未通过"), "对方否决后本方已通过议案记为未执行")
	check(into.status == CompanyProposal.Status.REJECTED, "被否决方保留否决结论")
	check(s.equity.owners[b] == owners_b and not s.equity.merged(b) and s.equity.owners.has(a), "协议作废后双方公司与股权保持原样")
	check(s.ledger.cash(b) == 2000 and RpgSaveValidation.check(s).is_empty(), "协议作废不移动资金")


func _npc_ballot() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "辛航运", {"player":7000.0, "xingjian":3000.0}, "player", 2000)
	var b := _firm(s, "壬航运", {"ajiu":7000.0, "player":3000.0}, "ajiu", 2000)
	s.people.ajiu.employer = String(b)
	s.people.ajiu.job = "经理"
	var result := s.merger.propose(s, a, b)
	check(result.ok, "NPC 表决样本提交合并")
	if not result.ok:
		return
	var absorb: CompanyProposal = result.proposal
	var into: CompanyProposal = result.counterpart
	_vote_all(s, absorb, CompanyProposal.Vote.YES)
	check(absorb.status == CompanyProposal.Status.PASSED, "吸收方提前通过")
	_vote_all(s, into, CompanyProposal.Vote.YES)
	check(into.is_open() and into.tally().yes == 3000.0, "被吸收方玩家 30% 赞成仍需 NPC 票")
	s.corporate_governance.advance(s)
	check(into.status == CompanyProposal.Status.REJECTED and int(into.ballots.get(&"ajiu",-1)) == CompanyProposal.Vote.NO,
		"被吸收方经理作为股东反对被吸收")
	check(String(into.ballot_reasons.get(&"ajiu", "")).contains("并入后不再担任经理"), "NPC 投票理由可解释")
	check(absorb.status == CompanyProposal.Status.UNEXECUTED and not s.equity.merged(b), "NPC 否决后不执行合并")


func _predefined_inheritance() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "癸航运", {"player":7000.0, "xingjian":3000.0}, "player", 3000)
	# 被吸收方选用启明盾卫（预定义、未委托经营）：玩家持七成即可代表表决。
	var b := StringName("qiming_shield")
	s.equity.owners[b] = {&"player":7000.0, &"fund":3000.0}
	s.equity.invalidate()
	var ship_b := _attach_ship(s, b, &"shield_ship")
	check(s.set_operator(&"qiming_station", b), "夹具把启明站市场划给被吸收方")
	check(s.governance.force_transfer(s, &"shattered_rim", b), "夹具把碎星边缘企业治权交给被吸收方")
	var deadline := s.governance.region(&"shattered_rim").deadline
	check(s.reputation.record(s, &"isa", b, 12, "公共补给按期交付", "merge-fixture/1"), "夹具信誉记录")
	s.facilities.titles[&"silver_ring"].owner = b
	var plan := CivicDutyPlan.new()
	plan.company = b
	plan.ship = ship_b.id
	plan.actor = &"player"
	plan.cap = 100
	plan.enabled = false
	s.civic_affairs.plans[ship_b.id] = plan
	var job := CivilianJob.new()
	job.id = s.civil_ops.next_id
	s.civil_ops.next_id += 1
	job.ship = ship_b.id
	job.company = b
	job.well = &"qiming_hub"
	job.home = &"qiming_station"
	job.arrived_well = &"qiming_hub"
	job.incident = CivilianOperations.FIELD_TASK
	job.due = s.clock.cycle + 4
	s.civil_ops.jobs[ship_b.id] = job
	s.supply.commissioned = true
	s.supply.commissioned_for = b
	var before_issue := RpgSaveValidation.check(s)
	check(before_issue.is_empty(), "合并前夹具通过校验：" + before_issue)
	var result := s.merger.propose(s, a, b)
	check(result.ok, "可对预定义公司发起合并：" + String(result.get("reason", "")))
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	check(result.counterpart.status == CompanyProposal.Status.PASSED, "预定义公司股东会 70% 通过并入")
	s.corporate_governance.advance(s)
	check(s.equity.merged(b) and s.equity.survivor(b) == a, "预定义公司完成并入")
	check(ship_b.company == a, "被吸收方货船转入存续公司")
	check(s.get_station_operator(&"qiming_station") == a and s.markets[&"qiming_station"].company_id == a
		and s.equity.operates.get(&"qiming_station") == a, "站点与市场运营承继")
	var rim: RegionalState = s.governance.region(&"shattered_rim")
	check(rim.holder == a and rim.kind == RegionalState.Authority.ENTERPRISE and rim.deadline == deadline, "企业治权连同任期一并承继")
	check(s.governance.profile(s, &"shattered_rim").id == a, "治权资料改记存续公司")
	check(s.military[&"shield_escort"].superior == a, "直属军事组织改隶存续公司")
	check(s.reputation.rating(&"isa", a) == 12 and s.reputation.rating(&"isa", b) == 0, "信誉记入存续公司")
	var deed: FacilityTitle = s.facilities.titles[&"silver_ring"]
	check(deed.owner == a and deed.serial == 2 and deed.source == "merger/%s/%d" % [String(b), s.clock.cycle], "地上资产产权换发承继登记")
	check(s.civic_affairs.plans.has(ship_b.id) and s.civic_affairs.plans[ship_b.id].company == a, "公域值守班表改记存续公司")
	check(s.civil_ops.jobs[ship_b.id].company == a, "在途民用派遣随船改记存续公司")
	check(s.supply.commissioned_for == a, "双潮货船工程委托由存续公司承接")
	check(s.enterprise.company(s, b) == null, "预定义被吸收方不再作为在营企业")
	var issue := RpgSaveValidation.check(s)
	check(issue.is_empty(), "承继后存档一致性校验通过：" + issue)
	# 上市目标：星穹物流无未平仓持仓时并入后，其股票不能再买入。
	var listed := _firm(s, "甲子航运", {"player":8000.0, "xingjian":2000.0}, "player", 2000)
	s.equity.owners[&"stlg"] = {&"player":7000.0, &"float":3000.0}
	s.equity.invalidate()
	var second := s.merger.propose(s, listed, &"stlg")
	check(second.ok, "可对上市预定义公司发起合并：" + String(second.get("reason", "")))
	if second.ok:
		_vote_all(s, second.proposal, CompanyProposal.Vote.YES)
		_vote_all(s, second.counterpart, CompanyProposal.Vote.YES)
		s.corporate_governance.advance(s)
		check(s.equity.merged(&"stlg") and s.equity.survivor(&"stlg") == listed, "星穹物流并入存续公司")
		check(s.economy.fleet.ships.express1.company == listed and s.people.xiaohu.employer == String(listed), "星穹物流的船与船长随主体承继")
		check(s.exchange.order(s, &"stlg", &"buy", 1) == "该证券已退市", "退市股票不能再下单")
		var after := RpgSaveValidation.check(s)
		check(after.is_empty(), "上市目标合并后存档校验通过：" + after)


func _player_manager_identity() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "丙寅航运", {"player":7000.0, "xingjian":3000.0}, "player", 1500)
	var b := _firm(s, "丁卯航运", {"player":7000.0, "xiaohu":3000.0}, "player", 1500)
	var job_before: String = s.people.player.job
	var result := s.merger.propose(s, a, b)
	check(result.ok, "玩家兼任双方经理时提交合并：" + String(result.get("reason", "")))
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b), "玩家兼任经理的双方完成合并")
	check(s.people.player.job == job_before and s.people.player.employer.is_empty(), "玩家舰长身份与任职记录不被合并改写")
	check(s.enterprise.company(s, a).manager == "player", "存续公司经理仍为玩家")
	check(RpgSaveValidation.check(s).is_empty(), "玩家兼任经理合并后存档校验通过：" + RpgSaveValidation.check(s))


func _representatives() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "乙丑航运", {"player":10000.0}, "player", 2000)
	check(not s.corporate_governance.player_can_instruct(s, &"holding"), "玩家未控股的未委托经营公司不归玩家代表")
	check(s.corporate_governance.player_can_instruct(s, &"player"), "玩家本人始终可表决")
	var fund := StringName("fund")
	s.equity.owners[fund] = {&"player":7000.0, &"xingjian":3000.0}
	s.equity.invalidate()
	check(s.corporate_governance.player_can_instruct(s, fund), "玩家控股的未委托经营公司由玩家表决")
	check(s.enterprise.meetable(s, String(fund)), "有表决权的未委托经营公司可进入股东会")
	check(s.enterprise.meetable(s, "stlg") == false, "无表决权的预定义公司不进入股东会")
	var result := s.merger.propose(s, a, fund)
	check(result.ok, "通过控股的未委托经营公司发起合并：" + String(result.get("reason", "")))
	if result.ok:
		_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
		_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
		check(result.counterpart.status == CompanyProposal.Status.PASSED, "控股公司股东会由玩家代表通过")
		s.corporate_governance.advance(s)
		check(s.equity.merged(fund) and s.equity.survivor(fund) == a, "控股公司并入存续公司")
		check(s.equity.owners["mirror_info"].has(a) and s.equity.owners["summer_food"].has(a)
			and not s.equity.owners["mirror_info"].has(fund),
			"被吸收方对所持企业的股权投资由存续公司承接")
		var issue := RpgSaveValidation.check(s)
		check(issue.is_empty(), "投资承继后存档校验通过：" + issue)


func _same_cycle_reproposal_and_slots() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "甲寅航运", {"player":7000.0, "xingjian":3000.0}, "player", 2000)
	var b := _firm(s, "乙卯航运", {"player":7000.0, "xiaohu":3000.0}, "player", 2000)
	var first := s.merger.propose(s, a, b)
	check(first.ok, "同周期重提样本首次提交")
	if not first.ok:
		return
	_vote_all(s, first.proposal, CompanyProposal.Vote.NO)
	_vote_all(s, first.counterpart, CompanyProposal.Vote.NO)
	check(first.proposal.status == CompanyProposal.Status.REJECTED and first.counterpart.status == CompanyProposal.Status.REJECTED, "双方反对后协议否决")
	s.corporate_governance.advance(s)
	check(not s.equity.merged(b), "否决后不合并")
	var second := s.merger.propose(s, a, b)
	check(second.ok, "同一周期内可重新提交合并：" + String(second.get("reason", "")))
	if not second.ok:
		return
	check(s.merger.counterpart(s.corporate_governance, second.proposal) == second.counterpart
		and s.merger.counterpart(s.corporate_governance, second.counterpart) == second.proposal,
		"重提后的议案与本次对方配对，而不是配到同周期的旧议案")
	_vote_all(s, second.proposal, CompanyProposal.Vote.YES)
	check(second.proposal.status == CompanyProposal.Status.PASSED, "重提议案吸收方通过")
	var third := _firm(s, "丙辰航运", {"player":10000.0}, "player", 1000)
	check(not s.merger.propose(s, a, third).ok, "吸收方通过待结算期间合并槽位仍占位")
	check(not s.merger.propose(s, b, third).ok, "被吸收方待表决期间合并槽位占位")
	check(not s.merger.propose(s, a, b).ok, "同一对公司在协议存续期间不能重复立约")
	s.corporate_governance.advance(s)
	check(not s.equity.merged(b) and second.proposal.status == CompanyProposal.Status.PASSED, "对方未通过前继续等待")
	_vote_all(s, second.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b) and s.equity.survivor(b) == a, "重提协议在双方通过后执行")
	var fourth := s.merger.propose(s, a, third)
	check(fourth.ok, "合并生效后槽位释放，可再发起下一宗合并：" + String(fourth.get("reason", "")))


func _reverse_rejection() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "丁巳航运", {"player":7000.0, "xingjian":3000.0}, "player", 2000)
	var b := _firm(s, "戊午航运", {"player":7000.0, "xiaohu":3000.0}, "player", 2000)
	var result := s.merger.propose(s, a, b)
	check(result.ok, "反向否决样本提交")
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.NO)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	check(result.proposal.status == CompanyProposal.Status.REJECTED and result.counterpart.status == CompanyProposal.Status.PASSED,
		"吸收方否决而被吸收方通过")
	s.corporate_governance.advance(s)
	check(result.proposal.status == CompanyProposal.Status.REJECTED, "吸收方保留否决结论")
	check(result.counterpart.status == CompanyProposal.Status.UNEXECUTED and result.counterpart.reason.contains("对方股东会未通过"),
		"被吸收方已通过议案在对方否决后结算为未执行，不悬置在等待中")
	check(not s.equity.merged(b) and s.equity.owners.has(a) and s.equity.owners.has(b), "反向否决不改变双方公司")


func _listed_acquirer() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "己未航运", {"player":10000.0}, "player", 2000)
	for listed in [&"stlg", &"qiming_commerce"]:
		var verdict := s.merger.check(s, listed, a)
		check(not verdict.ok and String(verdict.reason).contains("上市公司"), "上市公司不能作为吸收方：" + String(listed))
	check(s.merger.check(s, a, &"stlg").ok, "非上市公司仍可吸收上市目标")


func _venture_after_merger() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	s.story_flags["xingjian_angel_voucher"] = true
	s.venture.start(s)
	check(s.venture.active and s.economy.fleet.ships.has(&"trial"), "创投试航已开启")
	s.equity.owners["startup"] = {&"player":7000.0, &"xingjian":3000.0}
	s.equity.owners["stlg"] = {&"player":7000.0, &"float":3000.0}
	s.equity.invalidate()
	var result := s.merger.propose(s, &"startup", &"stlg")
	check(result.ok, "星见动力可作为吸收方：" + String(result.get("reason", "")))
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(&"stlg") and s.equity.survivor(&"stlg") == &"startup", "星见动力吸收星穹物流")
	var express := s.economy.fleet.ships.express1 as ConvoyState
	check(express.company == &"startup", "并入货船改记星见动力")
	express.history.push_front({"trip":1,"qty":6,"sale":300,"net":120})
	s.record_event(EconomyEvent.new(&"delivery", &"startup", 120, "并入货船交付", express.id))
	check(s.venture.trials == 0 and not s.venture.series_a, "并入货船的交付不推进创投试航")
	var trial := s.economy.fleet.ships.trial as ConvoyState
	trial.history.push_front({"trip":1,"qty":4,"sale":200,"net":60})
	s.record_event(EconomyEvent.new(&"delivery", &"startup", 60, "试航号交付", trial.id))
	check(s.venture.trials == 1, "试航号自己的交付仍推进创投轮次")


func _zero_nav() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	check(s.merger.exchange_ratio(0, 0) == 1.0, "双方零净资产按一比一折股")
	check(is_inf(s.merger.exchange_ratio(0, 1200)), "吸收方零资产时被吸收方股东承接全部")
	check(s.merger.exchange_ratio(1200, 0) == 0.0, "被吸收方零资产时不发行股份")
	var a := _firm(s, "庚申航运", {"player":7000.0, "bailu":3000.0}, "player", 0)
	var b := _firm(s, "辛酉航运", {"player":7000.0, "xiaohu":3000.0}, "player", 1200)
	check(s.merger.net_assets(s, a) == 0 and s.merger.net_assets(s, b) == 1200, "零资产夹具")
	var result := s.merger.propose(s, a, b)
	check(result.ok, "零资产吸收方可以合并")
	if result.ok:
		_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
		_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
		s.corporate_governance.advance(s)
		var owners: Dictionary = s.equity.owners[a]
		check(s.equity.merged(b) and not owners.has("bailu") and is_equal_approx(float(owners.get("player",0.0)), 7000.0)
			and is_equal_approx(float(owners.get("xiaohu",0.0)), 3000.0), "零资产吸收方原股东不保留股份，被吸收方股东按原比例持股")
		check(RpgSaveValidation.check(s).is_empty(), "零资产合并后存档校验通过：" + RpgSaveValidation.check(s))
	var c := _firm(s, "壬戌航运", {"player":7000.0, "bailu":3000.0}, "player", 0)
	var d := _firm(s, "癸亥航运", {"player":7000.0, "xingjian":3000.0}, "player", 0)
	var flat := s.merger.propose(s, c, d)
	check(flat.ok, "双方零资产可提交合并")
	if flat.ok:
		_vote_all(s, flat.proposal, CompanyProposal.Vote.YES)
		_vote_all(s, flat.counterpart, CompanyProposal.Vote.YES)
		s.corporate_governance.advance(s)
		var owners: Dictionary = s.equity.owners[c]
		check(is_equal_approx(float(owners.get("player",0.0)), 7000.0) and is_equal_approx(float(owners.get("bailu",0.0)), 1500.0)
			and is_equal_approx(float(owners.get("xingjian",0.0)), 1500.0), "双方零资产按一比一折股")
	var e := _firm(s, "甲子二航运", {"player":7000.0, "bailu":3000.0}, "player", 1200)
	var f := _firm(s, "乙丑二航运", {"player":7000.0, "xingjian":3000.0}, "player", 0)
	var bought := s.merger.propose(s, e, f)
	check(bought.ok, "被吸收方零资产可提交合并")
	if bought.ok:
		_vote_all(s, bought.proposal, CompanyProposal.Vote.YES)
		_vote_all(s, bought.counterpart, CompanyProposal.Vote.YES)
		s.corporate_governance.advance(s)
		var owners: Dictionary = s.equity.owners[e]
		check(s.equity.merged(f) and owners.size() == 2 and is_equal_approx(float(owners.get("player",0.0)), 7000.0)
			and is_equal_approx(float(owners.get("bailu",0.0)), 3000.0) and not owners.has("xingjian"),
			"被吸收方零资产时其股东不保留零权重行")


func _fractional_threshold() -> void:
	var p := CompanyProposal.new()
	p.rule = CompanyProposal.Rule.SUPERMAJORITY
	p.eligible = {&"a": 6666.6, &"b": 3333.4}
	p.ballots = {&"a": CompanyProposal.Vote.YES}
	check(not p.passes(), "小数表决权差一点三分之二不能进位通过")
	p.eligible = {&"a": 6666.7, &"b": 3333.3}
	check(p.passes(), "小数表决权达到三分之二通过")
	p.rule = CompanyProposal.Rule.ORDINARY
	p.eligible = {&"a": 5000.4, &"b": 4999.6}
	p.ballots = {&"a": CompanyProposal.Vote.YES}
	check(p.passes(), "小数表决权超过一半通过")
	p.eligible = {&"a": 5000.0, &"b": 5000.0}
	check(not p.passes(), "恰好一半不通过")


func _archived_holder_snapshot() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "丙寅二航运", {"player":7000.0, "xingjian":3000.0}, "player", 2000)
	var b := _firm(s, "丁卯二航运", {"player":7000.0, "xiaohu":3000.0}, "player", 2000)
	var c := _firm(s, "戊辰二航运", {b: 7000.0, &"xiaohu": 3000.0}, "ajiu", 1000)
	var proposal_result := s.corporate_governance.propose_manager(s, c, &"xiaohu", &"lingyin")
	check(proposal_result.ok, "第三方公司经理议案已提交")
	if not proposal_result.ok:
		return
	var proposal: CompanyProposal = proposal_result.proposal
	check(not proposal.no_representative.has(b), "被吸收方在登记日是有效表决代表")
	var merge := s.merger.propose(s, a, b)
	check(merge.ok, "被吸收方同时提交合并")
	if not merge.ok:
		return
	_vote_all(s, merge.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, merge.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b) and s.equity.owners[c].has(a), "合并后被吸收方对第三方的持股由存续公司承继")
	check(s.corporate_governance.representative_actor(s, b) == &"player", "登记日快照里的被吸收股东由存续公司代表承继表决")
	var vote := s.corporate_governance.cast_vote(s, proposal.id, b, CompanyProposal.Vote.YES)
	check(vote.ok and proposal.status == CompanyProposal.Status.PASSED and s.enterprise.company(s, c).manager == "lingyin",
		"承继代表可投出被吸收方在旧议案中的登记日票")


func _civic_plans_both_retained() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "己巳二航运", {"player":7000.0, "xingjian":3000.0}, "player", 2600)
	var ship_a := _ship(s, a, "player", &"")
	var b := _firm(s, "庚午二航运", {"player":7000.0, "xiaohu":3000.0}, "player", 2600)
	var ship_b := _ship(s, b, "player", &"")
	var idle := CivicDutyPlan.new()
	idle.company = a
	idle.ship = ship_a.id
	idle.actor = &"player"
	idle.cap = 120
	idle.enabled = false
	s.civic_affairs.plans[ship_a.id] = idle
	var running := CivicDutyPlan.new()
	running.company = b
	running.ship = ship_b.id
	running.actor = &"player"
	running.cap = 300
	running.enabled = true
	running.repeat = true
	running.held = 1
	running.due = s.clock.cycle + 1
	var job := CivilianJob.new()
	job.id = s.civil_ops.next_id
	s.civil_ops.next_id += 1
	job.ship = ship_b.id
	job.company = b
	job.well = &"qiming_hub"
	job.home = &"qiming_station"
	job.arrived_well = &"qiming_hub"
	job.incident = CivilianOperations.FIELD_TASK
	job.due = s.clock.cycle + 4
	s.civil_ops.jobs[ship_b.id] = job
	running.job = job.id
	s.civic_affairs.plans[ship_b.id] = running
	check(RpgSaveValidation.check(s).is_empty(), "班表夹具通过校验：" + RpgSaveValidation.check(s))
	var result := s.merger.propose(s, a, b)
	check(result.ok, "双班表样本提交合并")
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b), "双班表样本完成合并")
	check(s.civic_affairs.plans.size() == 2 and s.civic_affairs.plans.has(ship_a.id) and s.civic_affairs.plans.has(ship_b.id),
		"合并后两家公司的班表并存，不丢弃任何一张")
	var kept_a := s.civic_affairs.plans[ship_a.id] as CivicDutyPlan
	var kept_b := s.civic_affairs.plans[ship_b.id] as CivicDutyPlan
	check(kept_a != null and kept_b != null and kept_a.company == a and kept_b.company == a, "两张班表都改记存续公司")
	check(kept_a != null and kept_a.ship == ship_a.id and kept_a.cap == 120 and not kept_a.enabled, "原吸收方班表内容不变")
	check(kept_b != null and kept_b.ship == ship_b.id and kept_b.cap == 300 and kept_b.enabled and kept_b.repeat
		and kept_b.held == 1 and kept_b.job == job.id, "原被吸收方班表保留在班状态、授权上限、受控电池与在途任务")
	check(s.civil_ops.jobs[ship_b.id].company == a, "在途任务随船与班表改记存续公司")
	check(kept_b != null and kept_b.ref() == "civil-duty/%s/%s/%d" % [a, ship_b.id, 1], "班表流水引用含船号并随承继公司更新")
	check(RpgSaveValidation.check(s).is_empty(), "双班表承继后存档校验通过：" + RpgSaveValidation.check(s))


func _relief_inheritance() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var a := _firm(s, "辛未二航运", {"player":7000.0, "xingjian":3000.0}, "player", 3000)
	var b := _firm(s, "壬申二航运", {"player":7000.0, "xiaohu":3000.0}, "player", 3000)
	var deed: FacilityTitle = s.facilities.titles[&"silver_ring"]
	check(s.set_operator(&"silver_ring", b), "夹具把银环站点市场划给被吸收方")
	deed.owner = b
	var item := FacilityReliefCase.new()
	item.id = s.facility_relief.next_id
	s.facility_relief.next_id += 1
	item.phase = FacilityReliefCase.Phase.NOTICE
	item.owner = b
	item.operator = b
	item.authority = &"qiming_civil"
	item.period = 1
	item.title_serial = deed.serial
	item.event = 1
	item.offered = 10
	item.floor = 5
	item.review = s.clock.cycle + 3
	item.deadline = s.clock.cycle + 12
	item.note = "夹具维护告知"
	s.facility_relief.cases.push_front(item)
	check(RpgSaveValidation.check(s).is_empty(), "维护告知夹具通过校验：" + RpgSaveValidation.check(s))
	var result := s.merger.propose(s, a, b)
	check(result.ok, "维护告知样本提交合并")
	if not result.ok:
		return
	_vote_all(s, result.proposal, CompanyProposal.Vote.YES)
	_vote_all(s, result.counterpart, CompanyProposal.Vote.YES)
	s.corporate_governance.advance(s)
	check(s.equity.merged(b), "维护告知样本完成合并")
	check(deed.owner == a and deed.serial == 2, "产权换发承继登记")
	check(item.owner == a and item.operator == a and item.title_serial == deed.serial, "在册维护告知随产权换号继续有效")
	check(RpgSaveValidation.check(s).is_empty(), "维护告知承继后存档校验通过：" + RpgSaveValidation.check(s))
