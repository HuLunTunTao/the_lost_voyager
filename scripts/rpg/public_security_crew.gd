class_name PublicSecurityCrew
extends RefCounted

enum Phase { READY, TRANSIT, ON_DUTY, RETURNING, AWAITING_PORT, REPAIR, LOST }
var id: StringName
var owner: StringName
var title := ""
var location: StringName
var base: StringName
var target: StringName
var phase := Phase.READY
var condition := 100
var due := 0
var progress := 0
var expedited := false
var result := ""
var completed := 0

func label() -> String:
	return ["可排班","前往值守区","公共安保值勤","撤回／返港","等待有效泊位","港内修复","永久损失"][phase]
