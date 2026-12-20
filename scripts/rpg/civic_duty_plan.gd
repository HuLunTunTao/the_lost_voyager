class_name CivicDutyPlan
extends RefCounted

var company: StringName
var ship: StringName
var actor: StringName
var enabled := false
var repeat := false
var cap := 0
var held := 0
var price_paid := 0
var home: StringName
var due := 0
var job := 0
var paid_job := 0
var rounds := 0
var note := ""

func ref() -> String:
	return "civil-duty/%s/%d" % [company,rounds+1]
