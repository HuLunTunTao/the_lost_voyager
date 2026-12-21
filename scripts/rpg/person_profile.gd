class_name PersonProfile
extends RefCounted

## 人物档案的只读汇总：公开身份、能力、组织任职、持股与经手交易。

class Posting extends RefCounted:
	var job := "待聘"
	var employer := ""
	var area_label := "所在记录"
	var area := "未记录"


## 公职归属以现任名册为准；登记的任职辖区不表示人的实时位置。
static func posting(s: UniverseState, person: PersonState) -> Posting:
	var view := Posting.new()
	if not person:
		return view
	for government: GovernmentState in s.governance.governments.values():
		if String(government.leader) == person.id:
			return _government_posting(s, government, "政府首脑")
	for government: GovernmentState in s.governance.governments.values():
		for role: StringName in GovernanceService.OFFICE_ORDER:
			if String(government.offices.get(role, {}).get("holder", "")) == person.id:
				return _government_posting(s, government, String(GovernanceService.OFFICE_INFO[role].title))

	if not person.job.is_empty():
		# 不把换届后可能保留的称谓当成现任公职，也不据此推断雇主。
		view.job = "无现任公职" if _is_government_job(person.job) else person.job
	if not person.employer.is_empty() and s.equity.visible(StringName(person.employer)):
		view.employer = s.equity.title(StringName(person.employer))
	var ship := s.economy.fleet.ships.get(person.vessel) as ConvoyState
	if person.id == "player" and s.current_well():
		view.area_label = "当前区域"
		view.area = s.current_well().display_name
	elif ship:
		view.area_label = "随船记录"
		view.area = ship.route(s)
	elif person.job == "随队" and s.current_well():
		view.area_label = "随队记录"
		view.area = s.current_well().display_name
	return view


static func _government_posting(s: UniverseState, government: GovernmentState, job: String) -> Posting:
	var view := Posting.new()
	view.job = job
	view.employer = government.profile.display_name
	view.area_label = "任职辖区"
	var seat := s.get_well(government.capital)
	if seat:
		view.area = seat.display_name
	return view


static func _is_government_job(job: String) -> bool:
	if job == "政府首脑":
		return true
	for role in GovernanceService.OFFICE_ORDER:
		if job == GovernanceService.OFFICE_INFO[role].title:
			return true
	return false


static func relation_label(person: PersonState) -> String:
	if person == null:
		return ""
	if person.id == "player":
		return "本人"
	if person.willing:
		return "有意合作"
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

static func transaction_log(s: UniverseState, id: String) -> Array:
	return s.ledger.journal.actor_history(id)
