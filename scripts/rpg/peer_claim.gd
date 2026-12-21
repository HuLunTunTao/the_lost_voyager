class_name PeerClaim
extends RefCounted

enum Kind { CLAIM, MEDIATION, PACT, INVITE }
enum Status { FILED, COUNTERED, AGREED, REJECTED, EXPIRED, SUPERSEDED }
var id := 0
var well: StringName
var claimant: StringName
var counterpart: StringName
var incumbent: StringName
var awaiting: StringName
var player_signatory: StringName
var term := 0
var kind := Kind.CLAIM
var status := Status.FILED
var revision := 1
var amount := 0
var opened := 0
var answer_at := 0
var deadline := 0
var closed := -1
var note := ""

func active() -> bool:
	return status in [Status.FILED,Status.COUNTERED]

func label() -> String:
	return ["移交主张","局部调停","民用通航合作","邀请提出条件"][kind]

func status_label() -> String:
	return ["待回应","还价待签","双方签署","拒绝","到期","失效"][status]

func case_ref() -> String:
	return "peer/%s/%d" % [well,id]
