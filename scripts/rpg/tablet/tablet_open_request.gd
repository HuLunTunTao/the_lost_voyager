class_name TabletOpenRequest
extends RefCounted

var app: StringName
var source: StringName
var subject: String
var vessel: String
var trip: int
var filter_id: StringName
var page: StringName
var station_id: StringName
var well_id: StringName
var company_id: StringName
var term_id := 0
# 同一应用内跳转时保存来源页，不持有控件引用。
var previous: Dictionary = {}


func _init(
	id: StringName, origin: StringName = &"desktop", target: String = "", ship: String = "", voyage: int = -1
) -> void:
	app = id
	source = origin
	subject = target
	vessel = ship
	trip = voyage
