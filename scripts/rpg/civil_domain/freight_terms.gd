class_name CivilFreightTerms
extends RefCounted

## 正常民用有货航次。仅定义金额与付款计划，不签发资金、触碰库存或判断船舶状态。
const FARE := 30
const WAGE := 20

static func reservation(payer: String, escrow: String, ref: String) -> Array:
	return [payer,escrow,FARE,"航费托管",ref]

static func completed(escrow: String, captain: String, operations: String, ref: String) -> Array:
	var legs := []
	var wage := 0 if captain.is_empty() else WAGE
	if wage:
		legs.append([escrow,captain,wage,"船长工资",ref])
	legs.append([escrow,operations,FARE-wage,"运营费",ref])
	return legs
