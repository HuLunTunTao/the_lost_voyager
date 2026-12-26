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

## 班表按船登记：同一公司可为本组织多艘船各保留一张班表（合并后两家的班表都继续有效）。
func ref() -> String:
	return "civil-duty/%s/%s/%d" % [company, ship, rounds + 1]
