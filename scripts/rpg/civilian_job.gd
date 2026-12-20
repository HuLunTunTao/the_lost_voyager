class_name CivilianJob
extends RefCounted

enum Phase { OUTBOUND, WORKING, RETURNING, AWAITING_PORT, RECOVERING, COMPLETE, LOST }
var id := 0
var ship: StringName
var company: StringName
var site: StringName
var well: StringName
var home: StringName
var arrived_well: StringName
var incident: StringName
var phase := Phase.OUTBOUND
var condition := 100
var due := 0
var expedited := false
var outcome := ""

func label() -> String:
	return ["赴站途中","民用作业","返航","等待可接收港口","修复中","已返回","永久报废"][phase]
