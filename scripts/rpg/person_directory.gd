class_name PersonDirectory
extends RefCounted

## 互动节点 ID 是表现层定位；剧情、就职、图鉴统一只使用 person_id。
const INTERACTIVES := {
	&"npc_lingyin": "lingyin", &"npc_xingjian": "xingjian",
	&"npc_ajiu": "ajiu", &"npc_bailu": "bailu",
}

static func for_interactable(id: StringName) -> String:
	return String(INTERACTIVES.get(id,""))

static func title(s: UniverseState, id: String) -> String:
	var person: PersonState = s.people.get(id)
	return person.title if person else "未知人物"

static func validate(s: UniverseState) -> PackedStringArray:
	var errors := PackedStringArray()
	for key in s.people:
		var person := s.people[key] as PersonState
		if not person or person.id != String(key) or person.title.strip_edges().is_empty():
			errors.append("people/%s" % key)
	for node in INTERACTIVES:
		if not s.people.has(INTERACTIVES[node]):
			errors.append("interactable/%s → %s" % [node,INTERACTIVES[node]])
	for quest: RpgQuestState in s.quests.values():
		if quest.giver_person_id == &"" or not s.people.has(String(quest.giver_person_id)):
			errors.append("quest/%s → %s" % [quest.quest_id,quest.giver_person_id])
	for government: GovernmentState in s.governance.governments.values():
		if not s.people.has(String(government.leader)):
			errors.append("government/%s → %s" % [government.profile.id,government.leader])
	for id in s.enterprise.CANDIDATES:
		var person: PersonState = s.people.get(id)
		if not person or not person.can_manage_enterprise:
			errors.append("enterprise/eligible/%s" % id)
	return errors
