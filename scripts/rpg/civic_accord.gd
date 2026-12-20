class_name CivicAccord
extends RefCounted

enum Phase { OFFERED, COUNTERED, ACTIVE, DECLINED, ENDED, WITHDRAWN }
enum Grade { COOPERATION, MUTUAL_AID_ALLIANCE }
var id := 0
var first: StringName
var other: StringName
var awaiting: StringName
var representative: StringName
var grade := Grade.COOPERATION
var phase := Phase.OFFERED
var revision := 1
var term := 0
var answer := 0
var deadline := 0
var starts := -1
var ends := -1
var first_left := 0
var other_left := 0
var note := ""

func pending() -> bool:
	return phase in [Phase.OFFERED,Phase.COUNTERED]

func ref() -> String:
	return "aid-accord/%d" % id
