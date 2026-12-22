extends RefCounted

## 股东会展示计算：无节点依赖的议案文案、状态色与表决分布。
## 投票/提案/罢免仍由企业页原入口调用 CorporateGovernanceService，不在界面算权限或多数门槛。

const GOLD := Color("#f0d490")
const MINT := Color("#89dbcc")
const PALE := Color("#b4ced6")
const INK := Color("#e5eee9")
const NO := Color("#ff9b83")
const MUTED := Color("#738d96")


static func vote_parts(votes: Dictionary) -> Array[Dictionary]:
	var parts: Array[Dictionary] = [
		{"label":"赞成","value":float(votes.get("yes",0.0)),"color":MINT},
		{"label":"反对","value":float(votes.get("no",0.0)),"color":NO},
		{"label":"主动弃权","value":float(votes.get("abstain",0.0)),"color":GOLD},
	]
	for key in ["pending","unreached","unvoted","no_representative"]:
		var value := float(votes.get(key,0.0))
		if value <= 0.0:
			continue
		var label: String = {
			"pending":"未投票","unreached":"未及投票",
			"unvoted":"逾期未投","no_representative":"无表决代表",
		}[key]
		parts.append({"label":label,"value":value,"color":MUTED})
	return parts


static func proposal_subject(proposal: CompanyProposal, state: UniverseState) -> String:
	if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER:
		return "任命 %s 为企业经理" % OrganizationAccess.title(state,proposal.candidate)
	return "罢免现任经理"


static func proposal_short(proposal: CompanyProposal, state: UniverseState) -> String:
	if proposal.kind == CompanyProposal.Kind.APPOINT_MANAGER:
		return "任命 " + OrganizationAccess.title(state,proposal.candidate)
	return "罢免经理"


static func status_color(proposal: CompanyProposal) -> Color:
	if proposal.status == CompanyProposal.Status.PASSED:
		return MINT
	if proposal.status == CompanyProposal.Status.REJECTED:
		return NO
	if proposal.status == CompanyProposal.Status.UNEXECUTED:
		return GOLD
	return GOLD


static func rule_label(proposal: CompanyProposal) -> String:
	return "重大议案 · 至少三分之二" if proposal.rule == CompanyProposal.Rule.SUPERMAJORITY else "普通议案 · 超过 50%"
