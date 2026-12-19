class_name CompanyProposal
extends RefCounted

enum Kind { APPOINT_MANAGER, DISMISS_MANAGER }
enum Status { OPEN, PASSED, REJECTED, UNEXECUTED }
enum Rule { ORDINARY, SUPERMAJORITY }
enum Vote { YES, NO, ABSTAIN, UNREACHED, UNVOTED }

var id := 0
var company: StringName
var kind := Kind.APPOINT_MANAGER
var candidate: StringName
var proposer: StringName
## 决议主体先固定为股东会，后续董事会接入时只替换这个入口。
var body: StringName = &"shareholders"
## 同一 slot 的议案互斥；不同 slot 的事项可以同时进入待决议程。
var slot: StringName = &"manager"
var rule := Rule.ORDINARY
var created_cycle := 0
var deadline_cycle := 0
## 登记日快照，持有人 -> 表决权。
var eligible: Dictionary = {}
## 持有人 -> 已投出的票。缺席表示仍可投。
var ballots: Dictionary = {}
## 持有人 -> NPC 给出的投票理由，仅用于界面解释，不参与结算。
var ballot_reasons: Dictionary = {}
## 没有可表态代表的持有人；从提案创建起锁定弃权。
var no_representative: Dictionary = {}
var status := Status.OPEN
var closed_cycle := -1
var early := false
var reason := ""


func is_open() -> bool:
	return status == Status.OPEN


func status_label() -> String:
	match status:
		Status.OPEN:
			return "表决中"
		Status.PASSED:
			return "通过"
		Status.REJECTED:
			return "否决"
		Status.UNEXECUTED:
			return "通过但未执行"
	return "未知"


func tally() -> Dictionary:
	var result := {
		"eligible":0.0, "yes":0.0, "no":0.0, "abstain":0.0,
		"unreached":0.0, "unvoted":0.0, "pending":0.0, "no_representative":0.0,
	}
	for holder in eligible:
		var weight := float(eligible[holder])
		result.eligible += weight
		if no_representative.has(holder):
			result.no_representative += weight
			continue
		if not ballots.has(holder):
			result.pending += weight
			continue
		match int(ballots[holder]):
			Vote.YES:
				result.yes += weight
			Vote.NO:
				result.no += weight
			Vote.ABSTAIN:
				result.abstain += weight
			Vote.UNREACHED:
				result.unreached += weight
			Vote.UNVOTED:
				result.unvoted += weight
	return result


func passes() -> bool:
	var votes := tally()
	var yes := roundi(float(votes.yes))
	var eligible := roundi(float(votes.eligible))
	if rule == Rule.SUPERMAJORITY:
		return yes * 3 >= eligible * 2
	return yes * 2 > eligible


func still_possible() -> bool:
	var votes := tally()
	var yes := roundi(float(votes.yes))
	var pending := roundi(float(votes.pending))
	var eligible := roundi(float(votes.eligible))
	if rule == Rule.SUPERMAJORITY:
		return (yes + pending) * 3 >= eligible * 2
	return (yes + pending) * 2 > eligible
