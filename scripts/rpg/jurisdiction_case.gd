class_name JurisdictionCase
extends RefCounted

enum Status { PROPOSED, COUNTERED, ACCEPTED, REJECTED, EXPIRED, SUPERSEDED }
var id := 0
var well: StringName
var applicant: StringName
var incumbent: StringName
var awaiting: StringName
var term := 0
var revision := 1
var opened := 0
var reply_after := 0
var expires := 0
var compensation := 0
var service_periods := 5
var status := Status.PROPOSED
var closed := -1
var reason := ""

func active() -> bool:
	return status in [Status.PROPOSED,Status.COUNTERED]

func title() -> String:
	return ["待答复","已有还价","双方签署","已拒绝","已到期","原任期已变"][status]

func case_ref() -> String:
	return "civilian-dispute/%s/%d" % [well,id]
