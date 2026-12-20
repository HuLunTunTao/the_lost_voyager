class_name PersonProfile
extends RefCounted

## 人物档案的只读汇总：公开身份、能力、组织任职、持股与经手交易。

static func employer_name(s: UniverseState, person: PersonState) -> String:
	if person == null or person.employer.is_empty():
		return ""
	if s.governance.governments.has(StringName(person.employer)):
		return s.governance.governments[StringName(person.employer)].profile.display_name
	return s.equity.title(StringName(person.employer))

static func relation_label(person: PersonState) -> String:
	if person == null:
		return ""
	if person.id == "player":
		return "本人"
	if person.willing:
		return "愿意合作"
	return "尚未确认合作意向"

static func roles(s: UniverseState, id: String) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for gov_id: StringName in s.governance.governments:
		var gov: GovernmentState = s.governance.governments[gov_id]
		if String(gov.leader) == id:
			rows.append({"title": "政府首脑", "detail": gov.profile.display_name})
		for role: StringName in GovernanceService.OFFICE_ORDER:
			if String(gov.offices.get(role, {}).get("holder", "")) == id:
				rows.append({"title": GovernanceService.OFFICE_INFO[role].title, "detail": gov.profile.display_name})
	for unit: MilitaryOrganization in s.military.values():
		if String(unit.commander) == id:
			rows.append({"title": unit.office, "detail": unit.title})
	for co: CompanyState in s.equity.companies.values():
		if not s.equity.visible(co.id):
			continue
		if co.managed and co.manager == id:
			rows.append({"title": "经理", "detail": co.title})
		var units := float(s.equity.owners.get(co.id, {}).get(id, 0.0))
		if units > 0.0:
			rows.append({"title": "持股 %.2f%%" % (units / 100.0), "detail": co.title})
	for region: RegionalState in s.governance.regions.values():
		if String(region.administrator) == id:
			var well := s.get_well(region.well)
			rows.append({"title": "区域负责人", "detail": well.display_name if well != null else String(region.well)})
	return rows

static func decision_log(s: UniverseState, id: String) -> Array[String]:
	var person: PersonState = s.people.get(id)
	if person == null:
		return []
	var result: Array[String] = []
	result.assign(person.decisions)
	return result

static func transaction_log(s: UniverseState, id: String) -> Array:
	return s.ledger.journal.actor_history(id)
