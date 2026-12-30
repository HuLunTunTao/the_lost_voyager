class_name MilitaryOrganization
extends RefCounted

## 空隶属表示独立组织。任职和上级控制分别记录，不授予舰队操作权限。
## 原有五个组织沿用原 ID；类型、状态、预算、据点与补员渠道由 RpgDefense 建档并随其快照保存。
const KIND_GOVERNMENT := &"government"
const KIND_COMPANY := &"company"
const KIND_INDEPENDENT := &"independent"
const STATUS_ACTIVE := &"active"
const STATUS_WEAKENED := &"weakened"
const STATUS_COLLAPSED := &"collapsed"

var id: StringName
var title: String
var superior: StringName
var office: String
var commander: StringName
## government / company / independent；海盗与犯罪组织单独登记在 RpgDefense.orgs，不混入本表。
var kind: StringName = KIND_INDEPENDENT
var status: StringName = STATUS_ACTIVE
## 组织版本：覆灭或重建后自增，旧队列/旧事件按版本拒绝。
var version: int = 1
## 组织可用预算（Cr）。政府军由上级拨款，企业军走合同，独立部队自筹。
var budget: int = 0
## 母港/据点 ID（站 ID 或犯罪据点 ID）。
var stronghold: StringName = &""
## 补员渠道：government / contract / self / none。
var reinforcement: StringName = &"self"
var founded_tick: int = 0
var note: String = ""

func _init(key: StringName, label: String, parent: StringName, rank: String, officer: StringName = &"",
		org_kind: StringName = &"") -> void:
	id = key
	title = label
	superior = parent
	office = rank
	commander = officer
	if not org_kind.is_empty():
		kind = org_kind

func is_active() -> bool:
	return status != STATUS_COLLAPSED
