class_name PersonState
extends RefCounted

var id: String
var title: String
var ambition := 40
var risk := 50
var social := 50
## 担任政府负责人时使用的三项能力，0～100。
var military_skill := 50
var economy_skill := 50
var administration_skill := 50
var health_of_relation := 0
signal visibility_changed
var known := false:
	set(value):
		if value == known: return
		known = value
		visibility_changed.emit()
var willing := false
var job := "待聘"
var employer := ""
## 数据角色有资格参与经理遴选；在岗状态另行校验，不自动生成角色。
var can_manage_enterprise := false
signal vessel_changed(person_id: String)
var vessel := "":
	set(value):
		if vessel == value: return
		vessel = value
		vessel_changed.emit(id)
var next_review := 0
var decisions: Array[String] = []

func _init(key: String, name_text: String, preference: int) -> void:
	id = key
	title = name_text
	risk = preference

func note(reason: String) -> void:
	decisions.push_front(reason)
	if decisions.size() > 10:
		decisions.pop_back()

func location(s: UniverseState) -> String:
	if not vessel.is_empty():
		return s.economy.fleet.ships[vessel].route(s)
	if job == "随队":
		return s.current_well().display_name
	return "启明港" if employer.is_empty() else "星网 · " + s.equity.title(employer)
