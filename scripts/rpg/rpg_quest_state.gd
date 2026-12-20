class_name RpgQuestState
extends RefCounted

## 首版轻量任务状态对象。

enum Status {
	AVAILABLE,
	ACTIVE,
	READY_TO_TURN_IN,
	COMPLETED,
}

var quest_id: StringName = &""
var title: String = ""
var description: String = ""
var giver_person_id: StringName = &""
var status: Status = Status.AVAILABLE
var progress: int = 0
var target: int = 1
var reward_credits: int = 0
var reward_note: String = ""


func status_label() -> String:
	match status:
		Status.AVAILABLE:
			return "可接取"
		Status.ACTIVE:
			return "进行中 (%d/%d)" % [progress, target]
		Status.READY_TO_TURN_IN:
			return "可交付 (%d/%d)" % [progress, target]
		Status.COMPLETED:
			return "已完成"
		_:
			return ""
