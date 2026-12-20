class_name PersonDirectory
extends RefCounted

## 人物在此统一登记，节点 ID 只是交互入口；留空不会强迫匿名场景人群具有档案。
const CATALOG: PersonCatalog = preload("res://resource/rpg/people/catalog.tres")

static func setup(s: UniverseState) -> void:
	for entry in CATALOG.people:
		if not entry or entry.person_id.is_empty() or s.people.has(entry.person_id):
			continue
		var person := PersonState.new(entry.person_id,entry.display_name,entry.ambition)
		person.military_skill = entry.government_skill
		person.economy_skill = entry.business_skill
		person.administration_skill = entry.administration_skill
		person.can_manage_enterprise = entry.enterprise_eligible
		if not entry.initial_leadership.is_empty():
			person.known = true
			person.job = "政府首脑"
		s.people[entry.person_id] = person
		if entry.opening_account and entry.person_id!="player":
			s.ledger.open(entry.person_id)

static func authored(id: StringName) -> PersonDefinition:
	for person in CATALOG.people:
		if person and person.person_id==String(id): return person
	return null

static func leader(gov: StringName) -> StringName:
	for person in CATALOG.people:
		if person and person.initial_leadership==gov: return StringName(person.person_id)
	return &""

static func for_interactable(id: StringName) -> String:
	if not id.is_empty():
		for person in CATALOG.people:
			if person and person.interaction_id==id: return person.person_id
	return ""

static func title(s: UniverseState, id: String) -> String:
	var person: PersonState = s.people.get(id)
	return person.title if person else "未知人物"

## A printed name or placement alias is not permission to view a dossier.
static func visible_person(s: UniverseState, id: String) -> PersonState:
	if not s: return null
	var person := s.people.get(id) as PersonState
	return person if person and person.id==id and (person.known or id=="player") else null

static func discover(s: UniverseState, id: String) -> bool:
	var person := s.people.get(id) as PersonState
	if not person or person.id!=id or person.known: return false
	person.known = true
	s.knowledge_changed.emit()
	return true

## Explicit contracts for authored casts; unnamed announcers need no dossier.
static func validate_cast(s: UniverseState, source: String, placed: Array[StringName],
		named: Dictionary, anonymous: Array[StringName] = []) -> PackedStringArray:
	var errors := PackedStringArray()
	var seen := {}
	for placement in placed:
		if placement.is_empty() or seen.has(placement):
			errors.append("%s/duplicate_or_empty/%s" % [source,placement])
			continue
		seen[placement] = true
		if not named.has(placement) and placement not in anonymous:
			errors.append("%s/unclassified/%s" % [source,placement])
	for placement in anonymous:
		if not seen.has(placement) or named.has(placement) or not for_interactable(placement).is_empty():
			errors.append("%s/anonymous_conflict/%s" % [source,placement])
	for raw_placement in named:
		var binding: Variant = named[raw_placement]
		if not (raw_placement is String or raw_placement is StringName) or not binding is Dictionary:
			errors.append("%s/invalid_binding" % source)
			continue
		var placement := StringName(raw_placement)
		var id := String(binding.get("person",""))
		if not seen.has(placement) or id.is_empty() or id!=for_interactable(placement) or not s.people.has(id):
			errors.append("%s/unregistered/%s → %s" % [source,placement,id])
		var quest_id := StringName(binding.get("quest",&""))
		if not quest_id.is_empty():
			var quest := s.quest_for(quest_id)
			if not quest or quest.giver_person_id!=StringName(id):
				errors.append("%s/quest/%s → %s" % [source,quest_id,id])
	return errors

static func validate(s: UniverseState) -> PackedStringArray:
	var errors := PackedStringArray()
	var ids := {}
	var interactions := {}
	var governments := {}
	for entry in CATALOG.people:
		if not entry or entry.person_id.is_empty() or entry.display_name.strip_edges().is_empty() or ids.has(entry.person_id):
			errors.append("people/catalog/duplicate_or_empty")
			continue
		ids[entry.person_id] = true
		var person := s.people.get(entry.person_id) as PersonState
		if not person or person.can_manage_enterprise!=entry.enterprise_eligible:
			errors.append("catalog/%s" % entry.person_id)
		if not entry.interaction_id.is_empty():
			if interactions.has(entry.interaction_id) or not person:
				errors.append("interactable/%s → %s" % [entry.interaction_id,entry.person_id])
			interactions[entry.interaction_id] = true
		if not entry.initial_leadership.is_empty():
			if governments.has(entry.initial_leadership) or not s.governance.governments.has(entry.initial_leadership):
				errors.append("government/catalog/%s" % entry.initial_leadership)
			governments[entry.initial_leadership] = true
	for key in s.people:
		var person := s.people[key] as PersonState
		if not person or person.id!=String(key) or person.title.strip_edges().is_empty():
			errors.append("people/%s" % key)
	for quest: RpgQuestState in s.quests.values():
		if quest.giver_person_id==&"" or not s.people.has(String(quest.giver_person_id)):
			errors.append("quest/%s → %s" % [quest.quest_id,quest.giver_person_id])
	for government: GovernmentState in s.governance.governments.values():
		if not s.people.has(String(government.leader)):
			errors.append("government/%s → %s" % [government.profile.id,government.leader])
	return errors
