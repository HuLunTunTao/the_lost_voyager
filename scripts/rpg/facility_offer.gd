class_name FacilityOffer
extends RefCounted

enum Status { OFFER, COUNTER, TRANSFERRED, REJECTED, EXPIRED }
var id := 0
var station: StringName
var seller: StringName
var buyer: StringName
var awaiting: StringName
var revised := 1
var title_serial := 1
var compensation := 0
var deadline := 0
var answer_at := 0
var status := Status.OFFER
var note := ""

func active() -> bool:
	return status in [Status.OFFER,Status.COUNTER]

func label() -> String:
	return ["等待答复","卖方还价","已登记转让","拒绝","到期未转让"][status]

func case_ref() -> String:
	return "facility/%s/%d" % [station,id]
