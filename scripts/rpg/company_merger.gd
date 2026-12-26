class_name CompanyMergerService
extends RefCounted

## 吸收合并：双方股东会各以三分之二表决通过后，在周期边界按净资产折股过户。
## 被吸收方保留登记、账户与历史流水，只是不再有股权行；一切在营资产改记吸收方。
## 协议本身不落盘：两条互相指向的合并议案就是协议的全部状态，旧存档无需迁移。

const REF_PREFIX := "merger"

## 主体身份绑定的预定义公司不可被吸收：治权兜底、创投轮次与常备通勤都直接引用原 ID。
const PROTECTED_TARGETS := {
	&"shattered_freeport": "碎星自由港是企业治权的兜底主体，不能被吸收",
	&"startup": "星见动力仍受创投轮次协议约束，不能被吸收",
	&"red_iron_mining": "赤铁矿业的常备矿货通勤、私有柜台与公共堆架资格绑定原主体，不能被吸收",
}
const PROTECTED_PARTIES := {
	&"float": "流通股池不是经营主体，不参与合并",
	&"spv": "离岸代持主体不参与合并",
}


static func _fail(reason: String) -> Dictionary:
	return {"ok":false, "code":"rejected", "reason":reason}


## 议案标题只解析对方名称；界面、消息中心与测试共用同一处措辞。
static func describe(s: UniverseState, proposal: CompanyProposal, short := false) -> String:
	match proposal.kind:
		CompanyProposal.Kind.APPOINT_MANAGER:
			var who := OrganizationAccess.title(s, proposal.candidate)
			if short:
				return "任命 " + who
			return "任命 %s 为企业经理" % who
		CompanyProposal.Kind.DISMISS_MANAGER:
			return "罢免经理" if short else "罢免现任经理"
		CompanyProposal.Kind.MERGE_ABSORB:
			if short:
				return "吸收 " + s.equity.title(proposal.candidate)
			return "吸收合并 %s" % s.equity.title(proposal.candidate)
		CompanyProposal.Kind.MERGE_INTO:
			if short:
				return "并入 " + s.equity.title(proposal.candidate)
			return "并入 %s" % s.equity.title(proposal.candidate)
	return "未知议案"


## 净资产口径：账面现金加在营货船的标准船价。公开、可复核，不含未实现损益。
func net_assets(s: UniverseState, id: StringName) -> int:
	return s.ledger.cash(String(id)) + EnterpriseService.PRICE * s.enterprise.assets(s, String(id)).size()


## 折股比例：被吸收方每一股换多少股吸收方。
## 吸收方净资产为零而被吸收方为正时记为 INF：其原股东不保留股份；双方都为零时按一比一。
func exchange_ratio(left: int, right: int) -> float:
	if left <= 0:
		return 1.0 if right <= 0 else INF
	return float(right) / float(left)


func ratio(s: UniverseState, acquirer: StringName, target: StringName) -> float:
	return exchange_ratio(net_assets(s, acquirer), net_assets(s, target))


## 折股比例的可读文本；零资产吸收方没有有限比例。
static func ratio_text(rate: float) -> String:
	if is_inf(rate):
		return "吸收方净资产为零，原股东不保留股份"
	return "%.4f:1" % rate


## 合并的合法性判定，不涉及谁有提案权。提案与执行前都重新核对。
func check(s: UniverseState, acquirer: StringName, target: StringName) -> Dictionary:
	if acquirer == target:
		return _fail("不能与自身合并")
	if PROTECTED_PARTIES.has(acquirer):
		return _fail(PROTECTED_PARTIES[acquirer])
	if PROTECTED_PARTIES.has(target):
		return _fail(PROTECTED_PARTIES[target])
	if s.enterprise.active(s, String(acquirer)) == null:
		return _fail("吸收方不是存续企业")
	if s.enterprise.active(s, String(target)) == null:
		return _fail("被吸收方不存在或已并入其他企业")
	if PROTECTED_TARGETS.has(target):
		return _fail(PROTECTED_TARGETS[target])
	# 上市公司的股份由交易所持仓账本集中登记；折股产生的小数股份无法与整数持仓自动对齐。
	if StockExchange.BASE.has(acquirer):
		return _fail("上市公司暂不能作为吸收方（交易所持仓无法随折股入账），可由其他公司吸收")
	if s.exchange.positions.has(target):
		return _fail("被吸收方仍有未平仓的证券持仓，须先平仓")
	if s.equity.merged_row(acquirer, target, ratio(s, acquirer, target)).is_empty():
		return _fail("双方互为唯一股东，没有其他股东可以承接股份")
	return {"ok":true, "code":"ok", "reason":""}


## 预先给出折股比例、合并后股权行与承继清单；不改动任何状态。
func preview(s: UniverseState, acquirer: StringName, target: StringName) -> Dictionary:
	var verdict := check(s, acquirer, target)
	if not verdict.ok:
		return verdict
	var left := net_assets(s, acquirer)
	var right := net_assets(s, target)
	var rate := exchange_ratio(left, right)
	var after := s.equity.merged_row(acquirer, target, rate)
	var was_acquirer: Dictionary = s.equity.owners.get(String(acquirer), {})
	var was_target: Dictionary = s.equity.owners.get(String(target), {})
	var ids := {}
	for holder in was_acquirer:
		ids[String(holder)] = true
	for holder in was_target:
		ids[String(holder)] = true
	var sorted := ids.keys()
	sorted.sort()
	var rows: Array[Dictionary] = []
	for holder: String in sorted:
		rows.append({
			"holder": StringName(holder),
			"acquirer": float(was_acquirer.get(holder, 0.0)),
			"target": float(was_target.get(holder, 0.0)),
			"after": float(after.get(holder, 0.0)),
		})
	return {
		"ok":true, "code":"ok", "acquirer":acquirer, "target":target,
		"acquirer_assets":left, "target_assets":right, "ratio":rate,
		"holders":rows, "inherited":_inherited(s, acquirer, target),
	}


func propose(s: UniverseState, acquirer: StringName, target: StringName) -> Dictionary:
	return s.corporate_governance.propose_absorption(s, acquirer, target)


## 协议中的对方议案：双方议案在提交时连续编号（吸收案在前、并入案在后）且互相指向。
## 用相邻编号配对，避免同一周期内旧协议被否决后重新提交时误配到旧议案。
func counterpart(governance: CorporateGovernanceService, proposal: CompanyProposal) -> CompanyProposal:
	if not proposal.is_merger():
		return null
	var expected := proposal.id + 1 if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.id - 1
	for other in governance.proposals:
		if other.id != expected or other.kind == proposal.kind:
			continue
		if String(other.company) == String(proposal.candidate) \
				and String(other.candidate) == String(proposal.company) \
				and other.created_cycle == proposal.created_cycle:
			return other
	return null


## 该议案是否已经生效（被吸收方已归档且承继方正是本方）。
func executed(s: UniverseState, proposal: CompanyProposal) -> bool:
	var acquirer := proposal.company if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.candidate
	var target := proposal.candidate if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.company
	return s.equity.merged(target) and s.equity.survivor(target) == acquirer


## 每周期在股东会表决之后运行：单方通过的协议作废，双方通过的协议执行。
## 两侧都做收尾：一方被否决、协议失效或主体已被并入时，另一方已通过的议案改记未执行。
func advance(s: UniverseState) -> void:
	var governance := s.corporate_governance
	var pending: Array[CompanyProposal] = governance.proposals.duplicate()
	for proposal in pending:
		if not proposal.is_merger():
			continue
		var other := counterpart(governance, proposal)
		if proposal.is_open():
			if not s.equity.owners.has(String(proposal.company)):
				governance.abort(s, proposal, "本公司已并入其他企业，议案作废")
			elif not s.equity.owners.has(String(proposal.candidate)):
				governance.abort(s, proposal, "对方企业已并入其他公司，协议作废")
			elif other == null or (not other.is_open() and other.status != CompanyProposal.Status.PASSED):
				governance.abort(s, proposal, "对方股东会未通过合并，协议作废")
			continue
		if proposal.status != CompanyProposal.Status.PASSED or executed(s, proposal):
			continue
		var acquirer := proposal.company if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.candidate
		var target := proposal.candidate if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB else proposal.company
		if not s.equity.owners.has(String(proposal.company)):
			governance.mark_unexecuted(s, proposal, "本公司已并入其他企业")
			continue
		if not s.equity.owners.has(String(acquirer)):
			governance.mark_unexecuted(s, proposal, "吸收方已并入其他企业")
			continue
		if not s.equity.owners.has(String(target)):
			governance.mark_unexecuted(s, proposal, "被吸收方已并入其他企业")
			continue
		if other == null:
			governance.mark_unexecuted(s, proposal, "合并协议已失效")
			continue
		if other.is_open():
			continue
		if other.status != CompanyProposal.Status.PASSED:
			governance.mark_unexecuted(s, proposal, "对方股东会未通过合并")
			continue
		# 双方都已通过：由吸收案一侧执行一次；并入案在吸收案之后编号，轮到它时已记为生效。
		if proposal.kind == CompanyProposal.Kind.MERGE_ABSORB:
			execute(s, proposal, other)


## 执行吸收合并。先清账再过户：股权过户不可回退，现金转移失败时不得留下半合并状态。
func execute(s: UniverseState, absorb: CompanyProposal, into: CompanyProposal) -> Dictionary:
	var acquirer_id := absorb.company
	var target_id := absorb.candidate
	var verdict := check(s, acquirer_id, target_id)
	if not verdict.ok:
		s.corporate_governance.mark_unexecuted(s, absorb, verdict.reason)
		s.corporate_governance.mark_unexecuted(s, into, verdict.reason)
		return _fail(verdict.reason)
	var acquirer := String(acquirer_id)
	var target := String(target_id)
	var left := s.enterprise.active(s, acquirer)
	var right := s.enterprise.active(s, target)
	var rate := exchange_ratio(net_assets(s, acquirer_id), net_assets(s, target_id))
	var ref := "%s/%s/%d" % [REF_PREFIX, target, s.clock.cycle]
	var cash := s.ledger.cash(target)
	if cash > 0 and not s.ledger.transfer(
			target, acquirer, cash, "企业合并", ref, s.actor_context("", "股东会决议 · 企业合并")):
		s.corporate_governance.mark_unexecuted(s, absorb, "合并现金未入账")
		s.corporate_governance.mark_unexecuted(s, into, "合并现金未入账")
		return _fail("合并现金未入账，合并未执行")
	s.equity.merge_owners(acquirer_id, target_id, rate)
	var moved_ships := _inherit_fleet(s, acquirer_id, target)
	_inherit_stations(s, acquirer_id, target_id)
	_inherit_governance(s, acquirer_id, target_id, left)
	_inherit_assets(s, acquirer_id, target_id, ref)
	_inherit_people(s, acquirer, target, left, right)
	_inherit_reputation(s, acquirer_id, target_id)
	_inherit_books(left, right)
	if left.managed and left.status == "等待首艘船" and moved_ships > 0:
		left.status = "待派单"
	right.manager = ""
	right.status = "已并入 " + left.title
	# 被吸收方的其他待决议案已无主体可表决；历史决议保留供查阅。
	for proposal in s.corporate_governance.proposals.duplicate():
		if proposal.is_open() and String(proposal.company) == target:
			s.corporate_governance.abort(s, proposal, "企业已并入，议案作废")
	absorb.reason = "已吸收 %s · 合并生效" % right.title
	into.reason = "已并入 %s · 合并生效" % left.title
	s.feed.inherit_company(target, acquirer)
	s.push_news("ISA 登记", "%s 吸收合并 %s" % [left.title, right.title],
		"折股比例 %s；%s 的股东按比例成为 %s 的股东。" % [ratio_text(rate), right.title, left.title],
		{"company": acquirer_id})
	var target_request := TabletOpenRequest.new(&"enterprise", &"message", acquirer)
	target_request.page = &"meeting"
	s.tablet.messages.economy_receipt(s, ref, "企业合并生效",
		"%s 吸收 %s · 折股比例 %s · 转入现金 %d Cr" % [left.title, right.title, ratio_text(rate), cash], target_request)
	s.market_changed.emit()
	s.knowledge_changed.emit()
	s.autosave_requested.emit("企业合并：" + left.title)
	return {"ok":true, "code":"ok", "id":acquirer, "ratio":rate, "reason":"合并生效：%s 吸收 %s" % [left.title, right.title]}


func _inherited(s: UniverseState, acquirer: StringName, target: StringName) -> Array[String]:
	var out: Array[String] = []
	var right := s.enterprise.active(s, String(target))
	var left := s.enterprise.active(s, String(acquirer))
	out.append("账面现金 %d Cr" % s.ledger.cash(String(target)))
	var ships := s.enterprise.assets(s, String(target)).size()
	if ships > 0:
		out.append("在营货船 %d 艘" % ships)
	var stations := 0
	for well: GravityWellDef in s.wells.values():
		for station: WellStationDef in well.stations:
			if s.get_station_operator(station.station_id) == target:
				stations += 1
	if stations > 0:
		out.append("运营站点 %d 处" % stations)
	for region: RegionalState in s.governance.regions.values():
		if region.kind == RegionalState.Authority.ENTERPRISE and String(region.holder) == String(target):
			out.append("企业治权 %s（任期不变）" % s.get_well(region.well).display_name)
		if not region.reservation.is_empty() and String(region.reservation.get("company", "")) == String(target):
			out.append("已预约的下一任治权 %s" % s.get_well(region.well).display_name)
	var units := 0
	for unit: MilitaryOrganization in s.military.values():
		if String(unit.superior) == String(target):
			units += 1
	if units > 0:
		out.append("直属军事组织 %d 支" % units)
	var titles := 0
	for site in s.facilities.titles:
		if String((s.facilities.titles[site] as FacilityTitle).owner) == String(target):
			titles += 1
	if titles > 0:
		out.append("地上资产产权 %d 处" % titles)
	var duty := 0
	for plan: CivicDutyPlan in s.civic_affairs.plans.values():
		if String(plan.company) == String(target):
			duty += 1
	if duty > 0:
		out.append("公域值守班表 %d 张（按原班表继续执行）" % duty)
	if String(s.supply.commissioned_for) == String(target):
		out.append("双潮货船工程委托")
	out.append("已实现利润 %d Cr · 已派股息 %d Cr" % [right.realized, right.paid])
	if not right.manager.is_empty() and right.manager != left.manager:
		if right.manager == "player":
			out.append("你作为被吸收方经理的职务随之结束")
		else:
			out.append("%s 不再担任经理，转为待聘" % OrganizationAccess.title(s, StringName(right.manager)))
	return out


func _inherit_fleet(s: UniverseState, acquirer_id: StringName, target: String) -> int:
	var moved := 0
	for ship: ConvoyState in s.economy.fleet.ships.values():
		if String(ship.company) != target:
			continue
		ship.company = acquirer_id
		moved += 1
		var job := s.civil_ops.jobs.get(ship.id) as CivilianJob
		if job:
			job.company = acquirer_id
	for key in s.equity.operates:
		if String(s.equity.operates[key]) == target:
			s.equity.operates[key] = acquirer_id
	for key in s.civil_ops.incidents:
		var entry: Dictionary = s.civil_ops.incidents[key]
		if String(entry.get("company", "")) == target:
			entry["company"] = acquirer_id
	# 班表按船登记，各自保留原班表内容（在班/候补、价格上限、受控电池、在途任务与已得补贴）；
	# 随货船一并改记存续公司，合并后两家公司的班表并存，不丢弃任何一张。
	for plan: CivicDutyPlan in s.civic_affairs.plans.values():
		if String(plan.company) == target:
			plan.company = acquirer_id
	return moved


func _inherit_stations(s: UniverseState, acquirer_id: StringName, target_id: StringName) -> void:
	for well: GravityWellDef in s.wells.values():
		for station: WellStationDef in well.stations:
			if s.get_station_operator(station.station_id) == target_id:
				s.set_operator(station.station_id, acquirer_id)


func _inherit_governance(s: UniverseState, acquirer_id: StringName, target_id: StringName, left: CompanyState) -> void:
	for region: RegionalState in s.governance.regions.values():
		if region.kind == RegionalState.Authority.ENTERPRISE and String(region.holder) == String(target_id):
			region.holder = acquirer_id
			s.governance._company_profiles.erase(target_id)
			if region.assigning_manager != StringName(left.manager) or left.manager.is_empty():
				s.governance.manager_changed(s, acquirer_id)
			s.governance._notice(s, region, "企业合并 · 治权由存续公司承继", acquirer_id, region.term)
			s.well_changed.emit(region.well, UniverseState.Change.INFO)
		if not region.reservation.is_empty() and String(region.reservation.get("company", "")) == String(target_id):
			region.reservation["company"] = acquirer_id
		var points: Dictionary = s.governance.influence_points.get(region.well, {})
		if points.has(target_id):
			points[acquirer_id] = int(points.get(acquirer_id, 0)) + int(points[target_id])
			points.erase(target_id)
	s.governance._quotes.erase(target_id)
	var dispute := s.disputes.current(JurisdictionDisputes.WELL)
	if dispute == null or not dispute.active():
		return
	var applicant := String(dispute.applicant) == String(target_id)
	var incumbent := String(dispute.incumbent) == String(target_id)
	if not applicant and not incumbent:
		return
	var other := dispute.incumbent if applicant else dispute.applicant
	if String(other) == String(acquirer_id):
		s.disputes._close(s, dispute, JurisdictionCase.Status.SUPERSEDED, "一方已并入对方，签署主体重合；主张终止，未扣款")
		return
	if applicant:
		dispute.applicant = acquirer_id
	else:
		dispute.incumbent = acquirer_id
	if String(dispute.awaiting) == String(target_id):
		dispute.awaiting = acquirer_id


func _inherit_assets(s: UniverseState, acquirer_id: StringName, target_id: StringName, ref: String) -> void:
	for unit: MilitaryOrganization in s.military.values():
		if String(unit.superior) == String(target_id):
			unit.superior = acquirer_id
	# 产权随主体承继并换发新登记序号；在册的维护告知同步换号，继续按原条件审查。
	# 其他引用旧序号的报价自然失效：产权人已变，旧报价不再有约束力。
	for site in s.facilities.titles:
		var deed := s.facilities.titles[site] as FacilityTitle
		if String(deed.owner) == String(target_id):
			deed.owner = acquirer_id
			deed.serial += 1
			deed.date = s.clock.cycle
			deed.source = ref
	for item: FacilityReliefCase in s.facility_relief.cases:
		if String(item.owner) == String(target_id):
			item.owner = acquirer_id
		if String(item.operator) == String(target_id):
			item.operator = acquirer_id
		var site := FacilityRelief.SITE
		if s.facilities.titles.has(site):
			var deed := s.facilities.titles[site] as FacilityTitle
			if deed.source == ref and item.title_serial == deed.serial - 1:
				item.title_serial = deed.serial
	if String(s.supply.commissioned_for) == String(target_id):
		s.supply.commissioned_for = acquirer_id


func _inherit_people(s: UniverseState, acquirer: String, target: String, left: CompanyState, right: CompanyState) -> void:
	for person: PersonState in s.people.values():
		# 玩家本人的舰长身份不因企业并入而改写；只有 NPC 任职记录随主体迁移。
		if person.id == "player" or person.employer != target:
			continue
		if person.id == right.manager and person.id != left.manager:
			person.employer = ""
			person.job = "待聘"
		else:
			person.employer = acquirer


func _inherit_reputation(s: UniverseState, acquirer_id: StringName, target_id: StringName) -> void:
	var scores := s.reputation.scores
	var observed: Dictionary = scores.get(target_id, {}).duplicate()
	scores.erase(target_id)
	for observer in scores.keys():
		var row: Dictionary = scores[observer]
		if not row.has(target_id):
			continue
		var rating := int(row[target_id])
		row.erase(target_id)
		if String(observer) != String(acquirer_id):
			row[acquirer_id] = clampi(int(row.get(acquirer_id, 0)) + rating, -100, 100)
	if not observed.is_empty():
		if not scores.has(acquirer_id):
			scores[acquirer_id] = {}
		var mine: Dictionary = scores[acquirer_id]
		for subject in observed:
			if String(subject) != String(acquirer_id):
				mine[subject] = clampi(int(mine.get(subject, 0)) + int(observed[subject]), -100, 100)
	for event: Dictionary in s.reputation.events:
		if String(event.get("observer", "")) == String(target_id):
			event["observer"] = acquirer_id
		if String(event.get("subject", "")) == String(target_id):
			event["subject"] = acquirer_id
	var evidence: Array[String] = []
	for key: String in s.reputation.evidence:
		var parts := key.split("/", false, 3)
		if parts.size() == 3:
			if parts[0] == String(target_id):
				parts[0] = String(acquirer_id)
			if parts[1] == String(target_id):
				parts[1] = String(acquirer_id)
			key = "/".join(parts)
		if not evidence.has(key):
			evidence.append(key)
	s.reputation.evidence = evidence


## 存续公司承接累计账目；近三次载货交付记录仍只认本公司的航次，避免借合并立刻扩船。
func _inherit_books(left: CompanyState, right: CompanyState) -> void:
	left.realized += right.realized
	left.paid += right.paid
	left.operating_result += right.operating_result
	left.last_dividend = maxi(left.last_dividend, right.last_dividend)
	left.last_expansion = maxi(left.last_expansion, right.last_expansion)
	for holder in right.payouts:
		left.payouts[holder] = int(left.payouts.get(holder, 0)) + int(right.payouts[holder])
	for holder in right.contributed:
		left.contributed[holder] = int(left.contributed.get(holder, 0)) + int(right.contributed[holder])
	for key in left.stats:
		if key == "last_sale":
			left.stats[key] = maxi(int(left.stats[key]), int(right.stats.get(key, 0)))
		else:
			left.stats[key] = int(left.stats[key]) + int(right.stats.get(key, 0))
