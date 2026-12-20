class_name CompanyState
extends RefCounted

var id: StringName
var title: String
var operating_result: int = 0
var consolidated_result: float = 0.0

func _init(key: StringName, label: String) -> void:
	id = key
	title = label

## 新登记公司由同一股权图索引，现金只在 ICB 账户。
var managed := false
var manager := ""
var policy := 1
var expansion := true
var auto_dividend := false
var auto_dividend_configured := false
var status := "等待首艘船"
var realized := 0
var paid := 0
var payouts := {}
var contributed := {}
var last_dividend := -10
var last_expansion := -1
var completed: Array[int] = []
var stats := {"sales":0, "deliveries":0, "empty":0, "loss":0, "wages":0, "ships":0, "last_sale":0}
