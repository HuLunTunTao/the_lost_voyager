class_name FacilityReliefCase
extends RefCounted

enum Phase { NOTICE, CONTESTED, APPROVED, APPLIED, EXPIRED, WITHDRAWN, INVALID }
var id := 0
var version := 1
var phase := Phase.NOTICE
var owner: StringName
var operator: StringName
var authority: StringName
var period := 0
var title_serial := 0
var event := 0
var offered := 0
var floor := 0
var review := 0
var deadline := 0
var paid := 0
var note := ""

func pending() -> bool:
	return phase in [Phase.NOTICE,Phase.CONTESTED,Phase.APPROVED]

func label() -> String:
	return ["告知与待审","产权／经营方异议","独立审查通过","生效并付款","到期未用料","申请撤回","证件或资格失效"][phase]

func receipt_ref() -> String:
	return "civil_remedy/%02d" % id
