class_name RegionalState
extends RefCounted

enum Authority { GOVERNMENT, ENTERPRISE }

const INFLUENCE_EXPENSE := "influence_investment"
const OFFICE_EXPENSE := "office_salary"
const EXPENSE_LABELS := {
	INFLUENCE_EXPENSE: "区域影响力投资",
	OFFICE_EXPENSE: "政府负责人薪酬",
}

var well: StringName
var treasury: String
var holder: StringName
var kind := Authority.GOVERNMENT
## government / authorized / conquest，区分授权企业治权与企业强制接管。
var authority_source := &"government"
var recognized := true
var issuer := &"isa"
var start := 0
var deadline := -1
var term := 1
var tax_bps := 0
var share_bps := 0
var service := 1
var version := 1
var pending: Dictionary = {}
var reservation: Dictionary = {}
var administrator: StringName
var assigning_manager: StringName
var mandate := 1
var strategy := 1
var strong := 0
var weak := 0
var improvement := 0
## 实物采购验收改善的独立港务服务指标，不改安全或军事实体。
var procurement_deliveries := 0
var handover_service_remaining := 0
var handover_service_periods := 0
var handover_service_reference := ""
var note := ""
var periods: Array[Dictionary] = []
var terms: Array[Dictionary] = []
var activity: Dictionary

func _init(id: StringName, control: StringName, bps: int) -> void:
	well = id
	holder = control
	treasury = "treasury:" + String(id)
	tax_bps = bps
	open_period(0,0)

func open_period(cycle: int, balance: int) -> void:
	activity = {"cycle":cycle,"opening":balance,"sales":0,"units":0,"arrivals":0,"gross":0,
		"tax":0,"share":0,"retained":0,"cost":0,"procurement_reserved":0,"procurement_refund":0,
		"handover_service_cost":0,"handover_paid":0,"handover_received":0,"peer_paid":0,"peer_received":0,
		"facility_paid":0,"facility_received":0,"aid_paid":0,"aid_refunded":0,
		"rack_refit_reserved":0,"rack_refit_refunded":0,"closing":balance,"actual":-1,"planned":service,
		"rate":tax_bps,"version":version,"term":term,
		INFLUENCE_EXPENSE:0,OFFICE_EXPENSE:0,"classified_from_opening":true}

func close_period(balance: int, actual_service: int, service_cost: int) -> void:
	activity["actual"] = actual_service
	activity["cost"] = service_cost
	activity["closing"] = balance
	periods.push_back(activity)
	if periods.size() > 60:
		periods.pop_front()

## 预算先按账本余额开期，随后在原次序执行薪酬与政策，最后同步本期适用的政策。
func sync_period_policy() -> void:
	activity["planned"] = service
	activity["rate"] = tax_bps
	activity["version"] = version
	activity["term"] = term

## 用实际付款账户归账。个人或企业支付仍写原账户流水，但不算作地方财政。
static func pay_classified(ledger: AccountLedger, charged_region: RegionalState, payer: String,
		amount: int, purpose: String, ref: String, decision: Dictionary) -> bool:
	if payer.is_empty() or amount < 0 or not EXPENSE_LABELS.has(purpose):
		return false
	if amount == 0:
		return ledger.balances.has(payer)
	var context := decision.duplicate()
	context["purpose_code"] = purpose
	if not ledger.external(payer,-amount,EXPENSE_LABELS[purpose],ref,context):
		return false
	if charged_region != null and charged_region.treasury == payer:
		# 旧档正在进行的周期可能缺分类：仅累计本次已知实付，不反推历史。
		var row := charged_region.activity
		row[purpose] = int(row.get(purpose,0)) + amount
	return true
